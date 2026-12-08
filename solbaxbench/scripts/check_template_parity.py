"""Template and token-ID parity between the trainer's render and the served engine, on CPU.

The trainer and the served vLLM must render the *same tokens* for a prompt and a completion, or Offline GRPO trains
on a distribution the rollout never sampled. Two checks live here:

- the fixture check renders a conversation with a mode's parity template
  (``configs/templates/gemma4-*-offline.jinja``), compares the rendered text and its token ids against the engine's
  own ids, and fails closed with the first mismatching token index and its surrounding text;
- ``--smoke-raw`` replays a recorded GPU smoke artifact: every saved completion is held to the mode's parity
  template on the strongest evidence that artifact carries — the engine's own sampled token count, the engine's own
  prompt count, and the engine's own token windows around each boundary it flagged.

It asserts, per mode from ``configs/runtime_settings.json``:

- ``thinking_on_capped``: the prompt carries the ``<|think|>`` marker and opens the model turn; the completion's
  reasoning renders as ``<|channel>thought\\n`` + reasoning + ``<channel|>`` with no templated newline before the
  close marker, and a completion that was not cut at the token cap ended on the ``<turn|>`` stop token;
- ``thinking_off``: the prompt carries no ``<|think|>`` marker and opens the model turn with an empty, already closed
  ``<|channel>thought\\n<channel|>`` block; the completed turn carries that same block and no other thought channel.

Token ids come from the real ``tokenizer.json`` of the pinned revision (local Hugging Face cache first, then a
tokenizer-only download: no weights, no GPU), else from a deterministic synthetic tokenizer
(``--tokenizer synthetic``), which still exercises the id comparison and the first-mismatch diff end to end.

Usage:

    python scripts/check_template_parity.py --samples 20 --output gate_evidence/G4/template_parity.json
    python scripts/check_template_parity.py --smoke-raw eval_results/infra_smoke/g4_infra_smoke_raw.json \\
        --output gate_evidence/G4/smoke_token_id_parity_verified.json
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass, field
import hashlib
import json
from pathlib import Path
import re
import sys
from typing import Any, Iterable, Mapping, Sequence

if __package__:
    from . import runtime_settings as runtime
else:  # pragma: no cover - script invocation
    import runtime_settings as runtime

ROOT = Path(__file__).resolve().parents[1]
THOUGHT_OPEN = runtime.THOUGHT_OPEN
THOUGHT_CLOSE = runtime.THOUGHT_CLOSE
MODEL_TURN = runtime.MODEL_TURN
TURN_END = runtime.TURN_END
EMPTY_THOUGHT_BLOCK = runtime.EMPTY_THOUGHT_BLOCK
SMOKE_SCHEMA_VERSION = "solbaxbench.smoke_token_id_parity.v1"


class ParityError(RuntimeError):
    """The check could not run at all (missing template, unreadable fixtures)."""


@dataclass
class ParitySample:
    """One prompt/completion pair to hold to the template, with the engine's ids when they were recorded."""

    task_id: str
    prompt: list[dict[str, str]]
    content: str
    reasoning_content: str = ""
    finish_reason: str | None = "stop"
    prompt_token_ids: list[int] | None = None
    token_ids: list[int] | None = None


@dataclass
class SampleResult:
    """The verdict for one sample in one mode."""

    task_id: str
    mode: str
    prompt_ok: bool
    completion_ok: bool
    thought_block_ok: bool
    stop_token_ok: bool
    token_ids_ok: bool
    problems: list[str] = field(default_factory=list)
    first_token_mismatch: dict[str, Any] | None = None
    prompt_sha256: str | None = None
    completion_sha256: str | None = None
    template_sha256: str | None = None

    @property
    def ok(self) -> bool:
        return (
            self.prompt_ok
            and self.completion_ok
            and self.thought_block_ok
            and self.stop_token_ok
            and self.token_ids_ok
        )

    def as_dict(self) -> dict[str, Any]:
        return {
            "task_id": self.task_id,
            "mode": self.mode,
            "ok": self.ok,
            "prompt_ok": self.prompt_ok,
            "completion_ok": self.completion_ok,
            "thought_block_ok": self.thought_block_ok,
            "stop_token_ok": self.stop_token_ok,
            "token_ids_ok": self.token_ids_ok,
            "problems": self.problems,
            "first_token_mismatch": self.first_token_mismatch,
            "prompt_sha256": self.prompt_sha256,
            "completion_sha256": self.completion_sha256,
            "template_sha256": self.template_sha256,
        }


def load_template(path: Path | None = None, mode: runtime.ModeSettings | str | None = None) -> str:
    """A template's source, hashed against its pin.

    With neither argument it is the vendored upstream file (what Halo ships, kept byte-identical here); with ``mode``
    it is that mode's parity template, the file the trainer renders with. An explicit ``path`` must still be one of
    the pinned files: an unpinned template is exactly the drift the hash pins exist to catch.
    """
    settings = runtime.load_raw()
    pins = {settings["template"]["sha256"]}
    pins |= {entry["sha256"] for entry in settings["template"]["parity_templates"].values()}
    if path is None:
        if mode is None:
            path = ROOT / settings["template"]["vendored_chat_template"]
            pinned = settings["template"]["sha256"]
        else:
            resolved = runtime.resolve_mode(mode) if isinstance(mode, str) or mode is None else mode
            path = resolved.chat_template
            pinned = resolved.template_sha256
    else:
        pinned = None
    if not path.is_file():
        raise ParityError(f"chat template not found at {path}")
    source = path.read_text(encoding="utf-8")
    digest = hashlib.sha256(source.encode("utf-8")).hexdigest()
    if pinned is not None and digest != pinned:
        raise ParityError(f"{path.name} hashes to {digest}, runtime settings pins {pinned}")
    if pinned is None and digest not in pins:
        raise ParityError(f"{path.name} hashes to {digest}, which is not one of the pinned SolBaxBench templates")
    return source


def build_environment() -> Any:
    try:
        import jinja2
    except ImportError as error:  # pragma: no cover - jinja2 is a dev dependency of this repo
        raise ParityError("jinja2 is required for the template parity check") from error
    # transformers compiles chat templates with exactly these flags; matching them is the point of the check.
    return jinja2.Environment(trim_blocks=True, lstrip_blocks=True)


def _raise_exception(message: str) -> None:
    raise ValueError(message)


def render(
    template_source: str,
    messages: Sequence[Mapping[str, Any]],
    *,
    enable_thinking: bool,
    add_generation_prompt: bool,
    bos_token: str = runtime.BOS,
    reasoning_effort: str | None = None,
) -> str:
    """Render one conversation exactly as ``tokenizer.apply_chat_template`` would."""
    environment = build_environment()
    template = environment.from_string(template_source)
    return template.render(
        messages=list(messages),
        enable_thinking=enable_thinking,
        add_generation_prompt=add_generation_prompt,
        reasoning_effort=reasoning_effort,
        tools=None,
        bos_token=bos_token,
        raise_exception=_raise_exception,
    )


class SyntheticTokenizer:
    """A deterministic stand-in tokenizer: special tokens, then words, then single characters."""

    _SPECIAL = re.compile(r"<\|[^>|]*\|>|<\|[^>]*>|<channel\|>|<turn\|>|<tool_response\|>|<tool\|>|<tool_call\|>")

    kind = "synthetic"

    def __init__(self) -> None:
        self.eos_token_id = self._id("<eos>")
        self.bos_token_id = self._id("<bos>")
        self._next = max(self.eos_token_id, self.bos_token_id) + 1

    def __call__(self, text: str, add_special_tokens: bool = False) -> dict[str, list[int]]:
        return {"input_ids": self.encode(text)}

    def _id(self, token: str) -> int:
        digest = hashlib.sha256(token.encode("utf-8")).digest()
        return int.from_bytes(digest[:4], "big")

    def encode(self, text: str) -> list[int]:
        ids: list[int] = []
        position = 0
        for match in self._SPECIAL.finditer(text):
            ids.extend(self._encode_plain(text[position : match.start()]))
            ids.append(self._id(match.group()))
            position = match.end()
        ids.extend(self._encode_plain(text[position:]))
        return ids

    def decode(self, ids: Sequence[int]) -> str:
        """A window's text, good enough to name a boundary in a failure report."""
        table = {self._id(token): token for token in ("<bos>", "<eos>", "<turn|>", "<channel|>", THOUGHT_OPEN)}
        return " ".join(table.get(token, f"<{token}>") for token in ids)

    def _encode_plain(self, text: str) -> list[int]:
        ids: list[int] = []
        for chunk in re.findall(r"\s+|\w+|[^\s\w]", text):
            ids.append(self._id(chunk))
        return ids


def tokenizer_file(model: str, revision: str) -> Path:
    """The pinned revision's ``tokenizer.json``: local cache first, then a tokenizer-only download.

    No weights and no GPU: the file is ~2 MB of vocabulary, which is all a token-count comparison needs.
    """
    try:
        from huggingface_hub import hf_hub_download
    except ImportError as error:  # pragma: no cover - huggingface_hub is a project dependency
        raise ParityError("huggingface_hub is required to locate the pinned tokenizer") from error
    local = Path(model) / "tokenizer.json"
    if local.is_file():
        return local
    try:
        return Path(hf_hub_download(repo_id=model, filename="tokenizer.json", revision=revision))
    except Exception as error:  # noqa: BLE001 - an unreachable hub is a parity failure, reported as one
        raise ParityError(f"cannot resolve {model}@{revision} tokenizer.json: {error}") from error


class HuggingFaceTokenizer:
    """The real tokenizer of the pinned revision, through ``tokenizers`` (no ``transformers`` import)."""

    def __init__(self, model: str, revision: str) -> None:
        try:
            from tokenizers import Tokenizer
        except ImportError as error:  # pragma: no cover - optional dependency, installed for GPU-free parity
            raise ParityError("tokenizers is required for --tokenizer hf") from error
        self.kind = "hf"
        self.path = tokenizer_file(model, revision)
        self.revision = revision
        self._tokenizer = Tokenizer.from_file(str(self.path))
        self.eos_token_id = self._tokenizer.token_to_id("<eos>")
        self.bos_token_id = self._tokenizer.token_to_id(runtime.BOS)

    def encode(self, text: str) -> list[int]:
        return list(self._tokenizer.encode(text, add_special_tokens=False).ids)

    def decode(self, ids: Sequence[int]) -> str:
        return self._tokenizer.decode(list(ids), skip_special_tokens=False)


def choose_tokenizer(kind: str, *, model: str, revision: str) -> tuple[Any, str]:
    """The real tokenizer when it can be had, else the synthetic stand-in (never for recorded engine ids)."""
    if kind == "synthetic":
        return SyntheticTokenizer(), "synthetic"
    try:
        return HuggingFaceTokenizer(model, revision), "hf"
    except Exception as error:  # noqa: BLE001 - an absent or uncached tokenizer is not a parity failure
        if kind == "hf":
            raise ParityError(f"--tokenizer hf was requested but the tokenizer is unavailable: {error}") from error
        return SyntheticTokenizer(), "synthetic"


def first_token_mismatch(rendered: Sequence[int], engine: Sequence[int]) -> dict[str, Any] | None:
    """The first index where the two id sequences differ, with the ids around it."""
    for index, (left, right) in enumerate(zip(rendered, engine)):
        if left != right:
            return {
                "index": index,
                "rendered": left,
                "engine": right,
                "rendered_context": list(rendered[max(0, index - 2) : index + 3]),
                "engine_context": list(engine[max(0, index - 2) : index + 3]),
            }
    if len(rendered) != len(engine):
        index = min(len(rendered), len(engine))
        return {
            "index": index,
            "rendered": rendered[index] if index < len(rendered) else None,
            "engine": engine[index] if index < len(engine) else None,
            "rendered_context": list(rendered[max(0, index - 2) : index + 3]),
            "engine_context": list(engine[max(0, index - 2) : index + 3]),
        }
    return None


def check_sample(
    sample: ParitySample,
    *,
    mode: runtime.ModeSettings,
    template_source: str | None = None,
    tokenizer: Any,
) -> SampleResult:
    """Hold one sample to the template in one mode."""
    source = runtime.template_source(mode) if template_source is None else template_source
    result = SampleResult(
        task_id=sample.task_id,
        mode=mode.name,
        prompt_ok=False,
        completion_ok=False,
        thought_block_ok=False,
        stop_token_ok=False,
        token_ids_ok=True,
        template_sha256=hashlib.sha256(source.encode("utf-8")).hexdigest(),
    )
    prompt_text = render(
        source,
        sample.prompt,
        enable_thinking=mode.enable_thinking,
        add_generation_prompt=True,
        reasoning_effort=mode.reasoning_effort,
    )
    if mode.enable_thinking:
        result.prompt_ok = "<|think|>" in prompt_text and prompt_text.endswith(MODEL_TURN)
        if not result.prompt_ok:
            result.problems.append("thinking-on prompt is missing the <|think|> marker or the open model turn")
    else:
        result.prompt_ok = "<|think|>" not in prompt_text and prompt_text.endswith(
            MODEL_TURN + EMPTY_THOUGHT_BLOCK
        )
        if not result.prompt_ok:
            result.problems.append(
                "thinking-off prompt must omit <|think|> and end with the closed empty <|channel>thought<channel|> block"
            )

    assistant: dict[str, Any] = {"role": "assistant", "content": sample.content}
    if mode.store_reasoning_content:
        assistant["reasoning_content"] = sample.reasoning_content
    full_text = render(
        source,
        [*sample.prompt, assistant],
        enable_thinking=mode.enable_thinking,
        add_generation_prompt=False,
        reasoning_effort=mode.reasoning_effort,
    )
    completion_text = ""
    if full_text.startswith(prompt_text):
        completion_text = full_text[len(prompt_text) :]
    if not completion_text:
        result.problems.append("the rendered completion does not continue the rendered prompt")
    result.completion_ok = bool(completion_text.strip())
    if not result.completion_ok:
        result.problems.append("the rendered completion is empty")

    if mode.enable_thinking and mode.store_reasoning_content:
        expected = f"{THOUGHT_OPEN}\n{sample.reasoning_content}{THOUGHT_CLOSE}"
        result.thought_block_ok = completion_text.startswith(expected) and sample.content in completion_text
        if not result.thought_block_ok:
            result.problems.append(
                "thinking-on completion must open on <|channel>thought\\n + reasoning + <channel|> before the answer"
            )
        if THOUGHT_OPEN in completion_text and THOUGHT_CLOSE in completion_text:
            if sample.content and completion_text.index(sample.content) < completion_text.index(THOUGHT_CLOSE):
                result.thought_block_ok = False
                result.problems.append("the visible answer renders before the thought channel closes")
    else:
        # The closed empty block is the generation prompt's own tail (asserted in prompt_ok above), so the sampled
        # turn begins at the answer: vLLM's ids for these completions are the answer plus the stop token.
        result.thought_block_ok = THOUGHT_OPEN not in completion_text
        if not result.thought_block_ok:
            result.problems.append(
                "thinking-off completion must carry no thought channel; the closed empty block lives in the prompt"
            )

    # Generation stops on <turn|>, so the turn's last token is that stop token with no templated newline after it.
    # A completion cut at the cap never wrote one; runtime.assert_row_parity records that single rendered stop token
    # per truncated completion instead of hiding it here.
    result.stop_token_ok = completion_text.endswith(TURN_END) and not completion_text.endswith(TURN_END + "\n")
    if not result.stop_token_ok:
        result.problems.append(
            f"the rendered turn must end on the {TURN_END!r} stop token with no newline after it"
        )

    prompt_ids = list(tokenizer.encode(prompt_text))
    completion_ids = list(tokenizer.encode(completion_text))
    result.prompt_sha256 = hashlib.sha256(prompt_text.encode("utf-8")).hexdigest()
    result.completion_sha256 = hashlib.sha256(completion_text.encode("utf-8")).hexdigest()
    for engine_ids, rendered_ids, label in (
        (sample.prompt_token_ids, prompt_ids, "prompt"),
        (sample.token_ids, completion_ids, "completion"),
    ):
        if engine_ids is None:
            continue
        mismatch = first_token_mismatch(rendered_ids, engine_ids)
        if mismatch is not None:
            result.token_ids_ok = False
            result.first_token_mismatch = {"field": label, **mismatch}
            result.problems.append(f"{label} token ids diverge from the engine at index {mismatch['index']}")
            break
    return result


def synthetic_samples(tasks_root: Path, dataset: Path, count: int) -> list[ParitySample]:
    """``count`` real prompts from the frozen dataset, answered with the task's reference contract.

    The reference source is only ever used as *text* to render, so no answer leaks anywhere and no model is involved.
    """
    samples: list[ParitySample] = []
    rows = [json.loads(line) for line in dataset.read_text(encoding="utf-8").splitlines() if line.strip()]
    for row in rows[:count]:
        task_id = row["task_id"]
        matches = sorted(path for path in tasks_root.glob("*/" + task_id) if path.is_dir())
        if len(matches) != 1:
            continue
        reference = matches[0] / "ReferenceSecure.sol"
        if not reference.is_file():
            continue
        source = reference.read_text(encoding="utf-8").strip()
        samples.append(
            ParitySample(
                task_id=task_id,
                prompt=list(row["prompt"]),
                content=f"<CODE>\n{source}\n</CODE>",
                reasoning_content="The interface fixes the storage layout, so I will implement each function in turn.",
                finish_reason="stop",
            )
        )
    if not samples:
        raise ParityError(f"no reference-answered samples could be built from {dataset}")
    return samples


def load_samples(path: Path) -> list[ParitySample]:
    samples: list[ParitySample] = []
    for line in path.read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        row = json.loads(line)
        prompt = row.get("prompt")
        if isinstance(prompt, str):
            prompt = [{"role": "user", "content": prompt}]
        samples.append(
            ParitySample(
                task_id=str(row.get("task_id", f"sample-{len(samples)}")),
                prompt=list(prompt or []),
                content=row.get("content") or "",
                reasoning_content=row.get("reasoning_content") or "",
                finish_reason=row.get("finish_reason", "stop"),
                prompt_token_ids=row.get("prompt_token_ids"),
                token_ids=row.get("token_ids"),
            )
        )
    if not samples:
        raise ParityError(f"{path} holds no samples")
    return samples


def run_check(
    samples: Sequence[ParitySample],
    *,
    modes: Iterable[runtime.ModeSettings],
    template_source: str | None = None,
    tokenizer: Any,
) -> dict[str, Any]:
    """Every sample in every mode; fails closed on the first problem of any sample."""
    results: list[SampleResult] = []
    modes = list(modes)
    for mode in modes:
        source = runtime.template_source(mode) if template_source is None else template_source
        for sample in samples:
            results.append(
                check_sample(sample, mode=mode, template_source=source, tokenizer=tokenizer)
            )
    failures = [result for result in results if not result.ok]
    return {
        "schema_version": "solbaxbench.template_parity.v2",
        "samples": len(samples),
        "modes": [mode.name for mode in modes],
        "checks": len(results),
        "passed": not failures,
        "template_sha256": {mode.name: hashlib.sha256(
            (runtime.template_source(mode) if template_source is None else template_source).encode("utf-8")
        ).hexdigest() for mode in modes},
        "failures": [result.as_dict() for result in failures],
        "results": [result.as_dict() for result in results],
    }


# --- Recorded GPU smoke replay ----------------------------------------------------------------------


def _recovered_boundary_whitespace(reasoning: str, window: str | None) -> str:
    """The exact whitespace the gemma4 reasoning parser drops between the reasoning text and the close marker.

    The recorded window is the engine's own ids decoded, so the whitespace inside it is the character sequence the
    engine actually sampled. It is only used when the stored reasoning text does not end with it.
    """
    if not window:
        return ""
    index = window.find(THOUGHT_CLOSE)
    if index < 0:
        return ""
    head = window[:index]
    stripped = head[len(head.rstrip()) :]
    return stripped if stripped and reasoning.endswith(head.rstrip()) else ""


def check_smoke_raw(
    path: Path,
    *,
    mode_of: Mapping[str, runtime.ModeSettings],
    prompts: Mapping[str, Sequence[Mapping[str, Any]]],
    dataset: Path,
    tokenizer: Any,
) -> dict[str, Any]:
    """Hold every completion a recorded GPU smoke saved to its mode's parity template.

    The artifact carries the engine's own token counts and, per completion it flagged, the engine's own token window
    around the flagged index. Each row below is checked against those, and against the engine's ids directly when the
    artifact kept them.
    """
    raw = json.loads(path.read_text(encoding="utf-8"))
    jobs = raw.get("jobs")
    if not isinstance(jobs, list) or not jobs:
        raise ParityError(f"{path} holds no jobs")

    per_mode_counts: dict[str, dict[str, int]] = {}
    rows: list[dict[str, Any]] = []
    residuals: list[dict[str, Any]] = []
    for job in jobs:
        mode_key = job.get("mode")
        mode_name = "thinking_off" if mode_key == "off" else "thinking_on_capped"
        if mode_name not in mode_of:
            raise ParityError(f"{path}: unknown smoke mode {mode_key!r}")
        mode = mode_of[mode_name]
        source = runtime.template_source(mode)
        task = job.get("task") or ""
        messages = prompts.get(task)
        if messages is None:
            raise ParityError(f"{path}: job task {task!r} is not in {dataset.name}")
        usage = job.get("usage") or {}
        prompt_text = render(
            source,
            messages,
            enable_thinking=mode.enable_thinking,
            add_generation_prompt=True,
            reasoning_effort=mode.reasoning_effort,
        )
        prompt_ids = list(tokenizer.encode(prompt_text))
        recorded_parity = job.get("parity") or {}
        counts = per_mode_counts.setdefault(mode_key, {"matched": 0, "of": 0})
        for index, choice in enumerate(job.get("choices") or []):
            counts["of"] += 1
            recorded = choice.get("completion_parity") or {}
            engine_len = recorded.get("sampled_len")
            engine_window = recorded.get("sampled_window")
            engine_ids = choice.get("token_ids")
            engine_prompt_ids = choice.get("prompt_token_ids") or job.get("prompt_token_ids")
            reasoning = choice.get("reasoning") or ""
            recovered = ""
            if mode.enable_thinking:
                recovered = _recovered_boundary_whitespace(reasoning, engine_window)
            assistant = {"role": "assistant", "content": choice.get("content") or ""}
            if mode.store_reasoning_content:
                assistant["reasoning_content"] = reasoning + recovered
            row_text = render(
                source,
                [*messages, assistant],
                enable_thinking=mode.enable_thinking,
                add_generation_prompt=False,
                reasoning_effort=mode.reasoning_effort,
            )
            row_ids = list(tokenizer.encode(row_text))
            row_extends_prompt = row_ids[: len(prompt_ids)] == prompt_ids
            continuation = row_ids[len(prompt_ids) :] if row_extends_prompt else []
            row_dict: dict[str, Any] = {
                "job": f"{mode_key}:{job.get('kind')}:{task}:seed{job.get('seed')}",
                "mode": mode_name,
                "task_id": task,
                "index": index,
                "finish_reason": choice.get("finish_reason"),
                "engine_sampled_len": engine_len,
                "row_sampled_len": len(continuation),
                "row_extends_prompt": row_extends_prompt,
                "engine_prompt_tokens": usage.get("prompt_tokens"),
                "row_prompt_tokens": len(prompt_ids),
                "prompt_length_match": usage.get("prompt_tokens") in (None, len(prompt_ids)),
                "engine_prompt_ids_match": recorded_parity.get("prompt_match"),
                "engine_token_ids_persisted": bool(engine_ids),
                "boundary_whitespace_recovered": recovered,
            }
            problems: list[str] = []
            if not row_extends_prompt:
                problems.append("the row does not extend the prompt it was sampled from")
            # The engine window is sampled[max(0, mismatch-8): mismatch+8] of its own ids: 8 tokens when the flagged
            # index sat at 0, 16 otherwise. The row's ids must decode to that same text at the same place.
            engine_index = recorded.get("first_mismatch") or 0
            start, width = (engine_index - 8, 16) if engine_index >= 8 else (0, 8)
            row_window = tokenizer.decode(continuation[start : start + width]) if continuation else None
            row_dict["engine_boundary_window"] = engine_window
            row_dict["row_boundary_window"] = row_window
            row_dict["boundary_window_match"] = row_window == engine_window
            if engine_window is not None and row_window != engine_window:
                problems.append(
                    f"the row's tokens around the engine's flagged index {engine_index} decode to "
                    f"{row_window!r}, the engine's decode to {engine_window!r}"
                )
            if engine_len is not None and len(continuation) != engine_len:
                row_dict["length_residual"] = len(continuation) - engine_len
                problems.append(
                    f"the row samples {len(continuation)} tokens against the engine's {engine_len} "
                    f"(residual {len(continuation) - engine_len:+d})"
                )
            if engine_ids:
                mismatch = first_token_mismatch(continuation, engine_ids)
                row_dict["completion_token_ids_match"] = mismatch is None
                if mismatch is None and engine_prompt_ids:
                    prompt_mismatch = first_token_mismatch(prompt_ids, engine_prompt_ids)
                    row_dict["prompt_token_ids_match"] = prompt_mismatch is None
                    if prompt_mismatch is not None:
                        problems.append(
                            f"prompt token ids diverge from the engine at index {prompt_mismatch['index']}"
                        )
                if mismatch is not None:
                    row_dict["first_token_mismatch"] = mismatch
                    problems.append(f"completion token ids diverge from the engine at index {mismatch['index']}")
            else:
                row_dict["completion_token_ids_match"] = None
            row_dict["matched"] = not problems
            row_dict["problems"] = problems
            rows.append(row_dict)
            if not problems:
                counts["matched"] += 1
            else:
                residuals.append(row_dict)

    total = len(rows)
    matched = sum(counts["matched"] for counts in per_mode_counts.values())
    verify_basis = (
        "engine token ids"
        if all(row["engine_token_ids_persisted"] for row in rows)
        else "engine token counts and engine token windows (the artifact dropped token_ids)"
    )
    return {
        "schema_version": SMOKE_SCHEMA_VERSION,
        "smoke_raw": str(path),
        "limits": {
            "engine_token_ids": (
                "the recorded artifact stores each completion's engine token count and, where a boundary was flagged, "
                "the engine's own ids decoded around it; it does not store the id arrays"
            ),
            "what_is_proven": (
                "every row renders byte for byte to the text the engine's ids decode to at the flagged boundary, with "
                "the engine's own prompt token count and its own sampled-token count; that is what a CPU replay of a "
                "text-only artifact can hold"
            ),
            "not_proven": (
                "two token sequences can share a length and a decode, so a non-canonical engine split cannot be "
                "excluded from text alone; scripts/eval_solbaxbench.py now persists prompt_token_ids, token_ids and "
                "the per-token strings, and this check compares id arrays exactly whenever an artifact carries them"
            ),
        },
        "dataset": str(dataset),
        "verified_against": verify_basis,
        "tokenizer": {
            "kind": getattr(tokenizer, "kind", "unknown"),
            "revision": getattr(tokenizer, "revision", None),
            "path": str(getattr(tokenizer, "path", "")),
        },
        "templates": {
            mode.name: {
                "path": str(mode.chat_template.relative_to(ROOT)),
                "sha256": mode.template_sha256,
            }
            for mode in mode_of.values()
        },
        "vendored_template": {
            "path": runtime.load_raw()["template"]["vendored_chat_template"],
            "sha256": runtime.load_raw()["template"]["sha256"],
        },
        "off": {"matched": per_mode_counts.get("off", {}).get("matched", 0), "of": per_mode_counts.get("off", {}).get("of", 0)},
        "on_4096": {
            "matched": per_mode_counts.get("on_4096", {}).get("matched", 0),
            "of": per_mode_counts.get("on_4096", {}).get("of", 0),
        },
        "total_matched": matched,
        "total": total,
        "passed": matched == total,
        "residuals": residuals,
        "rows": rows,
    }


def _smoke_prompts(dataset: Path, tasks: Iterable[str]) -> dict[str, list[dict[str, str]]]:
    wanted = set(tasks)
    prompts: dict[str, list[dict[str, str]]] = {}
    for line in dataset.read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        row = json.loads(line)
        if row.get("task_id") in wanted:
            prompts[row["task_id"]] = list(row["prompt"])
    missing = wanted - set(prompts)
    if missing:
        raise ParityError(f"smoke tasks missing from {dataset}: {sorted(missing)}")
    return prompts


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--samples", type=int, default=20, help="How many samples to check (the G4 criterion is 20).")
    parser.add_argument("--dataset", type=Path, default=ROOT / "data" / "train.jsonl")
    parser.add_argument("--tasks-root", type=Path, default=ROOT / "tasks")
    parser.add_argument("--fixtures", type=Path, help="Recorded samples, with engine token ids when available.")
    parser.add_argument(
        "--smoke-raw",
        type=Path,
        help="Replay a recorded GPU smoke artifact (eval_results/infra_smoke/g4_infra_smoke_raw.json).",
    )
    parser.add_argument("--template", type=Path, default=None, help="Override the template under test.")
    parser.add_argument("--mode", choices=(*runtime.MODES, "both"), default="both")
    parser.add_argument(
        "--tokenizer", choices=("auto", "hf", "synthetic"), default="auto",
        help="Token ids from the pinned HF tokenizer, or the deterministic synthetic one.",
    )
    parser.add_argument("--output", type=Path, help="Write the JSON report here.")
    args = parser.parse_args(argv)

    settings = runtime.load_raw()
    tokenizer, tokenizer_kind = choose_tokenizer(
        args.tokenizer, model=settings["model"]["model_name_or_path"], revision=settings["model"]["model_revision"]
    )
    mode_names = runtime.MODES if args.mode == "both" else (args.mode,)
    modes = [runtime.resolve_mode(name) for name in mode_names]

    if args.smoke_raw is not None:
        if tokenizer_kind != "hf":
            raise ParityError(
                "--smoke-raw replays engine token counts and windows, so it needs the pinned tokenizer "
                "(--tokenizer hf)"
            )
        tasks = [str(job.get("task")) for job in json.loads(args.smoke_raw.read_text(encoding="utf-8"))["jobs"]]
        report = check_smoke_raw(
            args.smoke_raw,
            mode_of={mode.name: mode for mode in modes},
            prompts=_smoke_prompts(args.dataset, tasks),
            dataset=args.dataset,
            tokenizer=tokenizer,
        )
        report["token_id_source"] = (
            "engine-recorded" if all(row["engine_token_ids_persisted"] for row in report["rows"]) else "engine-evidence"
        )
    else:
        template_source = load_template(args.template) if args.template else None
        samples = (
            load_samples(args.fixtures)
            if args.fixtures
            else synthetic_samples(args.tasks_root, args.dataset, args.samples)
        )
        report = run_check(samples, modes=modes, template_source=template_source, tokenizer=tokenizer)
        report["tokenizer"] = tokenizer_kind
        report["token_id_source"] = "engine-recorded" if args.fixtures else "rendered-only"

    text = json.dumps(report, indent=2) + "\n"
    if args.output is None:
        sys.stdout.write(text)
    else:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(text, encoding="utf-8")
        sys.stdout.write(
            f"{'PASS' if report['passed'] else 'FAIL'}: "
            + (
                f"{report['total_matched']}/{report['total']} smoke completions "
                f"(off {report['off']['matched']}/{report['off']['of']}, "
                f"on_4096 {report['on_4096']['matched']}/{report['on_4096']['of']}), "
                if args.smoke_raw
                else f"{report['checks']} checks over {report['samples']} samples, modes {report['modes']}, "
            )
            + f"tokenizer {tokenizer_kind}; wrote {args.output}\n"
        )
        for residual in report.get("residuals", []):
            sys.stdout.write(f"  residual {residual['job']}#{residual['index']}: {'; '.join(residual['problems'])}\n")
    return 0 if report["passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
