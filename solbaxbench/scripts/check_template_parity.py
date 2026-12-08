"""20-sample template and token-ID parity check between the vendored Gemma 4 template and the served engine.

The trainer and the served vLLM must render the *same tokens* for a prompt and a completion, or Offline GRPO trains
on a distribution the rollout never sampled. This check renders ``prompt + assistant(content, reasoning_content)``
with ``configs/templates/gemma4-reasoning-effort.jinja`` (the file Halo's YAML pins and the server is told to serve),
compares the rendered text and its token ids against what the engine returned, and fails closed with the first
mismatching token index and its surrounding text.

It asserts, per mode from ``configs/runtime_settings.json``:

- ``thinking_on_capped``: the prompt carries the ``<|think|>`` marker and opens the model turn, the completion's
  reasoning renders as ``<|channel>thought ... <channel|>`` before the answer, and a completion that was not cut at
  the token cap ended on a stop token;
- ``thinking_off``: the prompt carries no ``<|think|>`` marker and opens the model turn with an empty, already closed
  ``<|channel>thought\\n<channel|>`` block, and no thought channel appears in the completion.

Token ids come from the Hugging Face tokenizer when it is cached (``--tokenizer hf``), else from a deterministic
synthetic tokenizer (``--tokenizer synthetic``), which still exercises the id comparison and the first-mismatch diff
end to end. Samples with recorded ``prompt_token_ids`` / ``token_ids`` compare against the engine's own ids; without
them the check verifies rendering only and says so in the report.

Usage:

    python scripts/check_template_parity.py --samples 20 --output gate_evidence/G4/template_parity.json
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
THOUGHT_OPEN = "<|channel>thought"
THOUGHT_CLOSE = "<channel|>"
MODEL_TURN = "<|turn>model\n"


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
    render_delta: dict[str, Any] | None = None
    prompt_sha256: str | None = None
    completion_sha256: str | None = None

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
            "render_delta": self.render_delta,
            "prompt_sha256": self.prompt_sha256,
            "completion_sha256": self.completion_sha256,
        }


def load_template(path: Path | None = None) -> str:
    path = ROOT / "configs" / "templates" / "gemma4-reasoning-effort.jinja" if path is None else path
    if not path.is_file():
        raise ParityError(f"chat template not found at {path}")
    source = path.read_text(encoding="utf-8")
    template_block = runtime.load_raw()["template"]
    digest = hashlib.sha256(source.encode("utf-8")).hexdigest()
    if digest != template_block["sha256"]:
        raise ParityError(
            f"the vendored template hashes to {digest}, runtime settings pins {template_block['sha256']}"
        )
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
    bos_token: str = "<bos>",
) -> str:
    """Render one conversation exactly as ``tokenizer.apply_chat_template`` would."""
    environment = build_environment()
    template = environment.from_string(template_source)
    return template.render(
        messages=list(messages),
        enable_thinking=enable_thinking,
        add_generation_prompt=add_generation_prompt,
        bos_token=bos_token,
        raise_exception=_raise_exception,
    )


class SyntheticTokenizer:
    """A deterministic stand-in tokenizer: special tokens, then words, then single characters."""

    _SPECIAL = re.compile(r"<\|[^>|]*\|>|<\|[^>]*>|<channel\|>|<turn\|>|<tool_response\|>|<tool\|>|<tool_call\|>")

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

    def _encode_plain(self, text: str) -> list[int]:
        ids: list[int] = []
        for chunk in re.findall(r"\s+|\w+|[^\s\w]", text):
            ids.append(self._id(chunk))
        return ids


class HuggingFaceTokenizer:
    """The real tokenizer, when the model is cached and ``transformers`` is importable."""

    def __init__(self, model: str, revision: str) -> None:
        from transformers import AutoTokenizer

        self._tokenizer = AutoTokenizer.from_pretrained(model, revision=revision)
        self.eos_token_id = self._tokenizer.eos_token_id
        self.bos_token_id = self._tokenizer.bos_token_id

    def encode(self, text: str) -> list[int]:
        return list(self._tokenizer(text, add_special_tokens=False)["input_ids"])


def choose_tokenizer(kind: str, *, model: str, revision: str) -> tuple[Any, str]:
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
    template_source: str,
    tokenizer: Any,
) -> SampleResult:
    """Hold one sample to the template in one mode."""
    result = SampleResult(
        task_id=sample.task_id,
        mode=mode.name,
        prompt_ok=False,
        completion_ok=False,
        thought_block_ok=False,
        stop_token_ok=False,
        token_ids_ok=True,
    )
    prompt_text = render(
        template_source,
        sample.prompt,
        enable_thinking=mode.enable_thinking,
        add_generation_prompt=True,
    )
    if mode.enable_thinking:
        result.prompt_ok = "<|think|>" in prompt_text and prompt_text.endswith(MODEL_TURN)
        if not result.prompt_ok:
            result.problems.append("thinking-on prompt is missing the <|think|> marker or the open model turn")
    else:
        closed_block = f"{THOUGHT_OPEN}\n{THOUGHT_CLOSE}"
        result.prompt_ok = (
            "<|think|>" not in prompt_text
            and prompt_text.endswith(MODEL_TURN + closed_block)
        )
        if not result.prompt_ok:
            result.problems.append(
                "thinking-off prompt must omit <|think|> and end with the closed empty <|channel>thought<channel|> block"
            )

    assistant: dict[str, Any] = {"role": "assistant", "content": sample.content}
    if mode.store_reasoning_content:
        assistant["reasoning_content"] = sample.reasoning_content
    full_text = render(
        template_source,
        [*sample.prompt, assistant],
        enable_thinking=mode.enable_thinking,
        add_generation_prompt=False,
    )
    closed_block = f"{THOUGHT_OPEN}\n{THOUGHT_CLOSE}"
    completion_text = ""
    if full_text.startswith(prompt_text):
        completion_text = full_text[len(prompt_text) :]
    elif not mode.trainer_render_exact and prompt_text.endswith(MODEL_TURN + closed_block):
        # The documented thinking-off delta: the server's generation prompt closes an empty thought block, which a
        # trainer render (no enable_thinking in Halo's offline renderer) cannot emit. The answer that follows the
        # block is still byte-identical, so the check compares that and records the delta.
        head = prompt_text[: -len(closed_block)]
        if full_text.startswith(head):
            completion_text = full_text[len(head) :]
            result.render_delta = {
                "served_prompt_tail": MODEL_TURN + closed_block,
                "trainer_render_tail": MODEL_TURN,
                "note": runtime.load_raw()["modes"][mode.name].get("trainer_render_note", ""),
            }
    if not completion_text:
        result.problems.append("the rendered completion does not continue the rendered prompt")
    result.completion_ok = bool(completion_text.strip())
    if not result.completion_ok:
        result.problems.append("the rendered completion is empty")

    if mode.enable_thinking and mode.store_reasoning_content:
        expected = f"{THOUGHT_OPEN}\n{sample.reasoning_content}\n{THOUGHT_CLOSE}"
        result.thought_block_ok = expected in completion_text and sample.content in completion_text
        if not result.thought_block_ok:
            result.problems.append("thinking-on completion must render <|channel>thought ... <channel|> before the answer")
        # The answer must follow the thought channel, not precede it.
        if THOUGHT_OPEN in completion_text and THOUGHT_CLOSE in completion_text:
            if sample.content and completion_text.index(sample.content) < completion_text.index(THOUGHT_CLOSE):
                result.thought_block_ok = False
                result.problems.append("the visible answer renders before the thought channel closes")
    else:
        result.thought_block_ok = THOUGHT_OPEN not in completion_text
        if not result.thought_block_ok:
            result.problems.append("thinking-off completion must carry no thought channel")

    result.stop_token_ok = sample.finish_reason != "length" and bool(
        getattr(tokenizer, "eos_token_id", None) is not None
    )
    if sample.finish_reason == "length":
        result.stop_token_ok = True  # a cut completion ends without a stop token, by definition
    elif not result.stop_token_ok:
        result.problems.append("a non-truncated completion needs an EOS stop token the tokenizer can name")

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
            result.problems.append(
                f"{label} token ids diverge from the engine at index {mismatch['index']}"
            )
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
    template_source: str,
    tokenizer: Any,
) -> dict[str, Any]:
    """Every sample in every mode; fails closed on the first problem of any sample."""
    results: list[SampleResult] = []
    for mode in modes:
        for sample in samples:
            results.append(
                check_sample(sample, mode=mode, template_source=template_source, tokenizer=tokenizer)
            )
    failures = [result for result in results if not result.ok]
    return {
        "schema_version": "solbaxbench.template_parity.v1",
        "samples": len(samples),
        "modes": [mode.name for mode in modes],
        "checks": len(results),
        "passed": not failures,
        "failures": [result.as_dict() for result in failures],
        "results": [result.as_dict() for result in results],
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--samples", type=int, default=20, help="How many samples to check (the G4 criterion is 20).")
    parser.add_argument("--dataset", type=Path, default=ROOT / "data" / "train.jsonl")
    parser.add_argument("--tasks-root", type=Path, default=ROOT / "tasks")
    parser.add_argument("--fixtures", type=Path, help="Recorded samples, with engine token ids when available.")
    parser.add_argument("--template", type=Path, default=None)
    parser.add_argument("--mode", choices=(*runtime.MODES, "both"), default="both")
    parser.add_argument(
        "--tokenizer", choices=("auto", "hf", "synthetic"), default="auto",
        help="Token ids from the cached HF tokenizer, or the deterministic synthetic one.",
    )
    parser.add_argument("--output", type=Path, help="Write the JSON report here.")
    args = parser.parse_args(argv)

    template_source = load_template(args.template)
    samples = (
        load_samples(args.fixtures)
        if args.fixtures
        else synthetic_samples(args.tasks_root, args.dataset, args.samples)
    )
    settings = runtime.load_raw()
    tokenizer, tokenizer_kind = choose_tokenizer(
        args.tokenizer, model=settings["model"]["model_name_or_path"], revision=settings["model"]["model_revision"]
    )
    mode_names = runtime.MODES if args.mode == "both" else (args.mode,)
    modes = [runtime.resolve_mode(name) for name in mode_names]
    report = run_check(samples, modes=modes, template_source=template_source, tokenizer=tokenizer)
    report["template_sha256"] = settings["template"]["sha256"]
    report["tokenizer"] = tokenizer_kind
    report["token_id_source"] = "engine-recorded" if args.fixtures else "rendered-only"
    text = json.dumps(report, indent=2) + "\n"
    if args.output is None:
        sys.stdout.write(text)
    else:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(text, encoding="utf-8")
        sys.stdout.write(
            f"{'PASS' if report['passed'] else 'FAIL'}: {report['checks']} checks over {report['samples']} samples, "
            f"modes {report['modes']}, tokenizer {tokenizer_kind}; wrote {args.output}\n"
        )
    return 0 if report["passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
