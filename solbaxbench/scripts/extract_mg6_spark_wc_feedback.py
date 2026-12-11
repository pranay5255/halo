"""MG6 feedback extraction: ``muse-spark-1.3`` verified train peers, per-policy White Circle ids, and the
Muse Glimmer token-audited SDPO datasets.

    PYTHONPATH=. .venv/bin/python -m scripts.extract_mg6_spark_wc_feedback --stage all --pool base_g8
    PYTHONPATH=. .venv/bin/python -m scripts.extract_mg6_spark_wc_feedback --stage dataset --pool r2_g8

Three clean stages, every one of them strictly train-only, and every one resumable through its own artifact. The pool
is a parameter rather than a constant because ``MG6`` distils twice: the shared Base ``G=8`` rollouts feed Arm 1
(``mg_sdpo_direct_wc_spark``) and Round 2's on-policy rollouts feed Arm 4 (``mg_wc_spark_anchored``). One extractor,
two pools, one row schema.

**Stage 1 (``peers``).** ``muse-spark-1.3`` answers the ``184`` frozen ``data/final/train.jsonl`` prompts once
(``max_tokens=16384``, ``temperature=0.6``, ``top_p=0.95``, concurrency 8, an append-only cache) and each answer is
graded twice: on host CPU with ``Functional.t.sol`` alone, and against the live White Circle ``halo-grpo`` policy set
paced at ``8.5`` Events/sec through the shared ``eval_results/meta/wc_cache.jsonl``. An answer becomes a **verified
peer** only when it compiles, matches ``IContract.sol``, passes every functional test, and triggers no policy of any
family. The file is shared across every ``MG6`` arm, so the ``$0``-GPU peer pool is paid for exactly once.

**Stage 2 (``diagnostics`` / ``critiques``).** Given one pool's ``raw_rollouts.jsonl`` and ``scored_rollouts.jsonl``:
``Functional.t.sol`` diagnostics for every rollout that did not pass the whole suite (8 workers), the exact triggered
White Circle policy ids for every flagged rollout (paced, journalled), and a ``muse-spark-1.3`` surgical code review of
the worst attempts (3-6 terse bullets, 800 characters). The critic sees the specification, the student's own contract,
the functional results and the policy **names** -- never the hidden suite's source, never a reference solution.

**Stage 3 (``dataset``).** The Halo ``self_distill.py`` rows: the student's own won turn with ``reasoning_content``
kept, and a hint assembled from the functional diagnostics, the triggered policies with their concrete
``allowed_content`` idioms (quality/repetition first for an attempt that did not work, security first for one that
works but is unsafe), the critic's bullets when they exist, and a peer contract -- a clean sibling rollout when
Glimmer produced one, the verified ``muse-spark-1.3`` peer when it did not, which is what unlocks a task the student
scored ``0/8`` on. Up to two clean rows per task confirm all three policy families passed.

Three firewalls, all of them fail-closed and all of them before a byte is read or written:

- ``SecurityProperties.t.sol`` and ``ReferenceSecure.sol`` are refused by name, in every row, every hint and every
  critic prompt (:func:`assert_no_security_material`). Whether the functional suite *passed* is data; the hidden
  suite itself is never available.
- ``data/final/val.jsonl`` and ``data/final/heldout.jsonl`` task ids are refused on every row
  (:func:`assert_train_only`), and the id sets come from the frozen ``splits/final_family_split.json`` rather than from
  the split files, so ``heldout`` is never opened here at all.
- Every prompt is checked byte for byte against the frozen ``train`` prompt for its task
  (:func:`assert_frozen_train_prompt`), so a hint can never be built on a prompt the trainer will not render.

The token audit is the other half of the contract, and it is what makes the rows trainable on ``B200:8`` without a
single truncated supervision: both branches are rendered with ``configs/templates/muse-glimmer-low-offline.jinja`` (the
same bytes as the pinned template at ``reasoning_effort="low"``), measured with ``Muse-Glimmer-30B``'s own tokenizer
when it is reachable, and a row is written only when the student branch fits ``9728`` tokens, the hinted teacher branch
fits ``9984``, ``<|start|>assistant`` renders once per segment, and both branches supervise byte- and token-identical
assistant text. A row that cannot be made to fit by capping the peer code is dropped and counted, never truncated after
the fact.
"""

from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
from dataclasses import dataclass
import hashlib
import json
import math
import os
from pathlib import Path
import random
import re
import threading
import time
from typing import Any, Callable, Iterable, Mapping, MutableMapping, Sequence
import urllib.error
import urllib.request

from scripts import extract_sdpo_feedback as feedback
from scripts import modal_mg_runner as mg_modal
from scripts import run_g6_round as g6
from scripts import runtime_settings as runtime
from scripts import score_offline_grpo_solbax as scoring
from scripts import wc_common

ROOT = Path(__file__).resolve().parents[1]
FINAL_DATA_DIR = ROOT / "data" / "final"
TRAIN_DATASET = FINAL_DATA_DIR / "train.jsonl"
SPLIT_MANIFEST = ROOT / "splits" / "final_family_split.json"
TEMPLATE_PATH = ROOT / "configs" / "templates" / "muse-glimmer-low-offline.jinja"

META_EVAL_DIR = ROOT / "eval_results" / "meta"
MG6_EVAL_DIR = META_EVAL_DIR / "mg6"
FEEDBACK_DIR = MG6_EVAL_DIR / "feedback"
WC_CACHE_PATH = META_EVAL_DIR / "wc_cache.jsonl"
POLICY_IDS = ROOT / "gate_evidence" / "G3" / "policy_ids.json"
POLICY_FILE = ROOT / "policies" / "solidity_policies.json"

SPARK_TRAIN_COMPLETIONS = MG6_EVAL_DIR / "spark_train_completions.jsonl"
SPARK_TRAIN_GRADES = MG6_EVAL_DIR / "spark_train_grades.jsonl"
SPARK_TRAIN_PEERS = MG6_EVAL_DIR / "spark_train_peers.jsonl"

# One pool per distillation arm: the shared Base ``G=8`` rollouts (Arm 1) and Round 2's on-policy rollouts (Arm 4).
POOL_DIRS: dict[str, Path] = {
    "base_g8": MG6_EVAL_DIR / "base_g8",
    "r2_g8": MG6_EVAL_DIR / "r2_g8",
}
DATASET_NAMES: dict[str, str] = {
    "base_g8": "mg_sdpo_direct_wc_spark.jsonl",
    "r2_g8": "mg_wc_spark_anchored.jsonl",
}

# The Meta API the peers and the critic come from. The key is read from the environment or the ignored ``.env`` and is
# never printed, logged or written into a row.
API_URL = "https://api.meta.ai/v1/chat/completions"
API_KEY_NAME = "META_MUSE_API_KEY"
SPARK_MODEL = "muse-spark-1.3"
EMBER_MODEL = "muse-ember-1.1"
PEER_MAX_TOKENS = 20480
PEER_TEMPERATURE = 0.6
PEER_TOP_P = 0.95
PEER_CONCURRENCY = 8
CRITIC_MAX_TOKENS = 6144
CRITIC_TEMPERATURE = 0.2
CRITIC_TOP_P = 0.95
CRITIC_CONCURRENCY = 8
REQUEST_TIMEOUT = 3600.0
MAX_ATTEMPTS = 5
MAX_CRITIQUE_CHARS = 800
CRITIC_CODE_CHARS = 8000
CRITIC_MODELS = (SPARK_MODEL, EMBER_MODEL)

MUSE_MODEL_ID = mg_modal.MODEL_ID
MUSE_MODEL_REVISION = mg_modal.MODEL_REVISION
MUSE_CACHE_ROOT = Path.home() / ".cache" / "huggingface" / "hub" / "models--meta-models--Muse-Glimmer-30B"
TOKENIZER_ENV_VAR = "MUSE_GLIMMER_TOKENIZER_JSON"

SECURITY_SUITE = "SecurityProperties.t.sol"
GOLD_SOLUTION = "ReferenceSecure.sol"
FUNCTIONAL_SUITE = "Functional.t.sol"

# The pinned budgets: ``max_length`` is Halo's, and each branch keeps its own headroom inside it so a collator never
# truncates the teacher's hint or the student's own turn.
MAX_LENGTH = 10240
STUDENT_HEADROOM = 512
TEACHER_HEADROOM = 256
STUDENT_BUDGET = MAX_LENGTH - STUDENT_HEADROOM  # 9728
TEACHER_BUDGET = MAX_LENGTH - TEACHER_HEADROOM  # 9984
# A Muse Glimmer assistant turn renders ``<|start|>assistant`` once per segment: once for ``to=self`` reasoning and
# once for ``to=user`` content. The audit counts segments rather than demanding exactly one marker.
ASSISTANT_MESSAGE_TEMPLATE = "<|start|>assistant"
HINT_TEMPLATE = "\n{answer}\n"

# Progressive peer caps: the largest contract that still fits the teacher branch, or nothing at all.
PEER_CODE_CANDIDATES = (5000, 3500, 2500, 1500, 800, 0)
# Without the pinned Glimmer tokenizer a row's length is bounded from a conservative characters-per-token floor, so the
# bound errs long rather than short.
CHARS_PER_TOKEN_FLOOR = 3
MAX_CHARS_FALLBACK = TEACHER_BUDGET * CHARS_PER_TOKEN_FLOOR

FAILS_PER_TASK = 3
ANCHORS_PER_TASK = 2
TARGET_ROWS = 640
TARGET_ROWS_LOW = 500
TARGET_ROWS_HIGH = 650
CRITIQUES_PER_TASK = 2
SAMPLE_SEED = 42

WC_PACING = 8.5
WC_ATTEMPTS = 8
FOUNDRY_WORKERS = 8

# Ordered by how much a reader can learn from the failure: a named failing test teaches more than a format slip.
FAILURE_PRIORITY: tuple[str, ...] = (
    "func_fail",
    "abi_mismatch",
    "compile_fail",
    "suite_compile_error",
    "format_fail",
    "forbidden_assembly",
    "truncated_answer",
)

HELDOUT_LEAKAGE_GUARD = "aggregate_only_zero_heldout_rows_in_any_mg6_dataset"
SECURITY_LEAKAGE_GUARD = "zero_security_suite_and_zero_reference_secure_in_training_rows"
CRITIC_FIREWALL = "critic_prompt_carries_no_security_suite_source_and_no_reference_solution"
ROW_COLUMNS = ["answer", "kind", "messages", "sample_idx", "task_id"]

_SECRET_RE = re.compile(r"(hf_[A-Za-z0-9]{20,}|wc-[A-Za-z0-9_-]{16,}|wceu-[A-Za-z0-9_-]{16,}|sk-[A-Za-z0-9_-]{20,})")
_CODE_BLOCK_RE = re.compile(r"<CODE>.*?</CODE>", re.DOTALL)
_BULLET_RE = re.compile(r"^\s*(?:[-*\u2022]|\d+[.)])\s+")


class FeedbackFirewallError(RuntimeError):
    """A forbidden artifact reached an MG6 stage: the security suite, the gold solution, or an eval split."""


# --- Small file helpers --------------------------------------------------------------------------


def _utc_now() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def read_jsonl(path: Path) -> list[dict[str, Any]]:
    if not Path(path).is_file():
        return []
    return [json.loads(line) for line in Path(path).read_text(encoding="utf-8").splitlines() if line.strip()]


def write_jsonl(path: Path, rows: Iterable[Mapping[str, Any]]) -> int:
    Path(path).parent.mkdir(parents=True, exist_ok=True)
    count = 0
    with open(path, "w", encoding="utf-8") as handle:
        for row in rows:
            handle.write(json.dumps(row, ensure_ascii=False) + "\n")
            count += 1
    return count


def append_jsonl(path: Path, row: Mapping[str, Any]) -> None:
    Path(path).parent.mkdir(parents=True, exist_ok=True)
    with open(path, "a", encoding="utf-8") as handle:
        handle.write(json.dumps(row, ensure_ascii=False) + "\n")
        handle.flush()


def write_json(path: Path, payload: Mapping[str, Any]) -> None:
    Path(path).parent.mkdir(parents=True, exist_ok=True)
    Path(path).write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")


def sha256_file(path: Path) -> str:
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def sha256_text(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def relative(path: Path) -> str:
    try:
        return str(Path(path).resolve().relative_to(ROOT))
    except ValueError:  # pragma: no cover - a path outside the checkout (tests use a temp dir)
        return str(path)


def redact(text: str) -> str:
    """Strip anything key-shaped out of an API error body before it reaches a row or a log."""
    out = _SECRET_RE.sub("<redacted>", str(text))
    key = (os.environ.get(API_KEY_NAME) or "").strip()
    if key:
        out = out.replace(key, "<redacted>")
    return out


def _count(key: str, rows: Sequence[Mapping[str, Any]]) -> dict[str, int]:
    counts: MutableMapping[str, int] = {}
    for row in rows:
        value = str(row.get(key))
        counts[value] = counts.get(value, 0) + 1
    return dict(sorted(counts.items()))


# --- The train-only firewall ---------------------------------------------------------------------


def split_task_ids(split: str) -> set[str]:
    """One frozen split's task ids, read off ``splits/final_family_split.json``.

    The manifest is the split's own index, so the id sets a refusal compares against never require opening
    ``data/final/val.jsonl`` or ``data/final/heldout.jsonl``: on the MG6 path ``heldout`` is not touched even to be
    refused, it is refused by name from a file that already lists it.
    """
    record = json.loads(SPLIT_MANIFEST.read_text(encoding="utf-8"))
    tasks = (record.get("tasks") or {}).get(split)
    if not tasks:
        raise SystemExit(f"{relative(SPLIT_MANIFEST)} holds no {split!r} tasks; the frozen split is broken")
    return {str(entry["task_id"]) for entry in tasks}


def train_task_ids() -> set[str]:
    return split_task_ids("train")


def val_task_ids() -> set[str]:
    return split_task_ids("val")


def heldout_task_ids() -> set[str]:
    return split_task_ids("heldout")


def assert_train_only(task_ids: Sequence[str], *, source: str) -> None:
    """Refuse any task that is not one of the ``184`` frozen ``train`` tasks, naming the split it came from.

    This is the eval firewall of the whole gate, and it runs on every row of every artifact: a ``val`` id would make
    the row a tuning target, and a ``heldout`` id would make the gate's own evaluation part of training data.
    """
    ids = [str(task_id) for task_id in task_ids]
    if not ids:
        raise FeedbackFirewallError(f"{source}: no task ids, so no row's provenance can be proven")
    train = train_task_ids()
    leaked_heldout = sorted(set(ids) & heldout_task_ids())
    if leaked_heldout:
        raise FeedbackFirewallError(
            f"{source} names {len(leaked_heldout)} held-out task(s); heldout is MG7's and never reaches an MG6 "
            f"artifact: {leaked_heldout[:5]}"
        )
    leaked_val = sorted(set(ids) & val_task_ids())
    if leaked_val:
        raise FeedbackFirewallError(
            f"{source} names {len(leaked_val)} val task(s); val is the selection split and never a training row: "
            f"{leaked_val[:5]}"
        )
    unknown = sorted(set(ids) - train)
    if unknown:
        raise FeedbackFirewallError(
            f"{source} names {len(unknown)} task(s) that are not frozen train tasks: {unknown[:5]}"
        )


def assert_no_security_material(text: str, *, source: str) -> None:
    """Refuse any text that names the security suite or the reference solution, by name, before it is written."""
    for needle in (SECURITY_SUITE, GOLD_SOLUTION):
        if needle in (text or ""):
            raise FeedbackFirewallError(
                f"{source} carries {needle}; the defensive suite and the gold solution never train, hint or critique"
            )


def train_prompts() -> dict[str, list[dict[str, Any]]]:
    """The frozen ``train`` prompts by task id: the only prompts any MG6 artifact may start from."""
    rows = read_jsonl(TRAIN_DATASET)
    prompts = {str(row["task_id"]): [dict(message) for message in row["prompt"]] for row in rows}
    if len(prompts) != len(train_task_ids()):
        raise SystemExit(
            f"{relative(TRAIN_DATASET)} holds {len(prompts)} prompts for {len(train_task_ids())} frozen train tasks"
        )
    return prompts


def assert_frozen_train_prompt(task_id: str, prompt: Sequence[Mapping[str, Any]], *, source: str) -> None:
    """Refuse a row whose prompt is not the frozen ``train`` prompt for its task, byte for byte."""
    frozen = train_prompts().get(str(task_id))
    if frozen is None:
        raise FeedbackFirewallError(f"{source}: {task_id} is not a frozen train task")
    if [dict(message) for message in frozen] != [dict(message) for message in prompt]:
        raise FeedbackFirewallError(f"{source}: {task_id}'s prompt is not the frozen train prompt")


# --- The Muse Glimmer tokenizer ------------------------------------------------------------------


@dataclass(frozen=True)
class MuseTokenizer:
    """``Muse-Glimmer-30B``'s tokenizer, or a documented character-safe bound when it is unreachable.

    ``source`` says which one a run used, because a token count inside a ``3``-characters-per-token bound and a real
    token count are different claims. ``exact`` is what the response-alignment check branches on: with the real
    vocabulary the two branches' supervised ids are compared token by token, and without it the rendered turn text is
    compared instead.
    """

    tokenizer: Any | None
    source: str
    path: Path | None

    @property
    def exact(self) -> bool:
        return self.tokenizer is not None

    def encode(self, text: str) -> list[int]:
        if self.tokenizer is None:
            return []
        return list(self.tokenizer.encode(text, add_special_tokens=False).ids)

    def length(self, text: str) -> int:
        """The token count of one rendered text: the vocabulary's own, or a conservative upper bound."""
        if self.tokenizer is None:
            return math.ceil(len(text) / CHARS_PER_TOKEN_FLOOR)
        return len(self.encode(text))

    def as_record(self) -> dict[str, Any]:
        return {
            "source": self.source,
            "exact": self.exact,
            "path": str(self.path) if self.path else None,
            "model": MUSE_MODEL_ID,
            "revision": MUSE_MODEL_REVISION,
            "chars_per_token_floor": None if self.exact else CHARS_PER_TOKEN_FLOOR,
            "max_chars_fallback": None if self.exact else MAX_CHARS_FALLBACK,
        }


def _candidate_tokenizer_paths() -> list[Path]:
    """Every place a local ``tokenizer.json`` for the pinned revision can already be, most specific first."""
    paths: list[Path] = []
    override = (os.environ.get(TOKENIZER_ENV_VAR) or "").strip()
    if override:
        paths.append(Path(override))
    paths.append(MUSE_CACHE_ROOT / "snapshots" / MUSE_MODEL_REVISION / "tokenizer.json")
    if MUSE_CACHE_ROOT.is_dir():
        paths.extend(sorted(MUSE_CACHE_ROOT.glob("snapshots/*/tokenizer.json")))
    return paths


def load_muse_tokenizer(*, allow_download: bool = True) -> MuseTokenizer:
    """Load the real Glimmer tokenizer if it is cached locally or fetchable, else fall back to the char bound.

    The pinned ``tokenizer.json`` is one file of the pinned revision, so ``hf_hub_download`` fetches exactly it rather
    than a snapshot: the audit needs the vocabulary, not the weights. Every failure is a documented fallback, never an
    exception, because a host without network must still be able to build and audit a dataset.
    """
    from tokenizers import Tokenizer

    for candidate in _candidate_tokenizer_paths():
        if Path(candidate).is_file():
            try:
                return MuseTokenizer(Tokenizer.from_file(str(candidate)), "local_snapshot", Path(candidate))
            except (OSError, ValueError):  # pragma: no cover - a truncated cache file
                continue
    if allow_download:
        try:
            from huggingface_hub import hf_hub_download

            path = Path(
                hf_hub_download(repo_id=MUSE_MODEL_ID, filename="tokenizer.json", revision=MUSE_MODEL_REVISION)
            )
            return MuseTokenizer(Tokenizer.from_file(str(path)), "hf_hub_download", path)
        except Exception as error:  # noqa: BLE001 - offline, unauthenticated or gated: all fall back the same way
            print(f"[tokenizer] no Glimmer tokenizer reachable ({type(error).__name__}); using the char bound")
    return MuseTokenizer(None, "char_fallback", None)


# --- Token audit ---------------------------------------------------------------------------------


def inject_hint(messages: Sequence[Mapping[str, Any]], hint: str | None) -> list[dict[str, Any]]:
    """The teacher branch's conversation: the hint appended to the last user turn, exactly as Halo's collator does."""
    history = [dict(message) for message in messages]
    if not hint:
        return history
    for index in range(len(history) - 1, -1, -1):
        if history[index].get("role") != "user":
            continue
        content = history[index].get("content")
        if isinstance(content, str):
            history[index]["content"] = content + hint
        elif isinstance(content, list):
            history[index]["content"] = list(content) + [{"type": "text", "text": hint}]
        else:
            history[index]["content"] = hint
        break
    return history


@dataclass
class MuseTokenAudit:
    """Both branches of one row rendered with the offline Muse Glimmer template, measured before the row is written."""

    tokenizer: MuseTokenizer
    max_length: int = MAX_LENGTH
    student_headroom: int = STUDENT_HEADROOM
    teacher_headroom: int = TEACHER_HEADROOM
    hint_template: str = HINT_TEMPLATE
    template_path: Path = TEMPLATE_PATH
    reasoning_effort: str = "low"

    @property
    def student_budget(self) -> int:
        return self.max_length - self.student_headroom

    @property
    def teacher_budget(self) -> int:
        return self.max_length - self.teacher_headroom

    @classmethod
    def load(
        cls,
        *,
        max_length: int = MAX_LENGTH,
        template: Path = TEMPLATE_PATH,
        tokenizer: MuseTokenizer | None = None,
        allow_download: bool = True,
    ) -> "MuseTokenAudit":
        if not Path(template).is_file():
            raise SystemExit(f"no chat template at {template}: the audit renders with the pinned one")
        return cls(
            tokenizer=tokenizer or load_muse_tokenizer(allow_download=allow_download),
            max_length=int(max_length),
            template_path=Path(template),
        )

    def _source(self) -> str:
        return Path(self.template_path).read_text(encoding="utf-8")

    def _render(self, messages: Sequence[Mapping[str, Any]], *, add_generation_prompt: bool) -> str:
        return runtime.render_conversation(
            runtime.resolve_mode(),
            messages,
            add_generation_prompt=add_generation_prompt,
            source=self._source(),
            overrides={"reasoning_effort": self.reasoning_effort, "tools": None},
        )

    @staticmethod
    def assistant_message(content: str, reasoning: str | None) -> dict[str, Any]:
        message: dict[str, Any] = {"role": "assistant", "content": content}
        if (reasoning or "").strip():
            message["reasoning_content"] = reasoning
        return message

    def render(
        self,
        messages: Sequence[Mapping[str, Any]],
        content: str,
        *,
        reasoning: str | None = None,
        hint: str | None = None,
    ) -> dict[str, str]:
        """Both branches of one row: each branch's completed render, and the prompt each one extends."""
        message = self.assistant_message(content, reasoning)
        teacher_messages = inject_hint(messages, hint)
        return {
            "student_text": self._render([*messages, message], add_generation_prompt=False),
            "student_prompt_text": self._render(messages, add_generation_prompt=True),
            "teacher_text": self._render([*teacher_messages, message], add_generation_prompt=False),
            "teacher_prompt_text": self._render(teacher_messages, add_generation_prompt=True),
        }

    @staticmethod
    def _segments(text: str, prompt: str) -> int:
        """How many ``<|start|>assistant`` segments the rendered turn holds (one per ``to=`` recipient)."""
        turn = text[len(prompt):] if text.startswith(prompt) else ""
        count = 1 if prompt.endswith(ASSISTANT_MESSAGE_TEMPLATE) else 0
        return count + turn.count(ASSISTANT_MESSAGE_TEMPLATE)

    def measure(
        self, messages: Sequence[Mapping[str, Any]], content: str, *, reasoning: str | None, hint: str | None
    ) -> dict[str, Any]:
        rendered = self.render(messages, content, reasoning=reasoning, hint=hint)
        student_ids = self.tokenizer.encode(rendered["student_text"])
        teacher_ids = self.tokenizer.encode(rendered["teacher_text"])
        student_prefix = self.tokenizer.encode(rendered["student_prompt_text"])
        teacher_prefix = self.tokenizer.encode(rendered["teacher_prompt_text"])
        return {
            "student_tokens": self.tokenizer.length(rendered["student_text"]),
            "teacher_tokens": self.tokenizer.length(rendered["teacher_text"]),
            "student_segments": self._segments(rendered["student_text"], rendered["student_prompt_text"]),
            "teacher_segments": self._segments(rendered["teacher_text"], rendered["teacher_prompt_text"]),
            "student_prefix_exact": student_ids[: len(student_prefix)] == student_prefix,
            "teacher_prefix_exact": teacher_ids[: len(teacher_prefix)] == teacher_prefix,
            "student_response_ids": student_ids[len(student_prefix):],
            "teacher_response_ids": teacher_ids[len(teacher_prefix):],
            "student_turn_text": rendered["student_text"][len(rendered["student_prompt_text"]):],
            "teacher_turn_text": rendered["teacher_text"][len(rendered["teacher_prompt_text"]):],
            "answer_in_teacher_prompt": bool((hint or "").strip())
            and (hint or "").strip() in rendered["teacher_prompt_text"],
        }

    def audit(
        self,
        messages: Sequence[Mapping[str, Any]],
        content: str,
        answer: str,
        *,
        reasoning: str | None = None,
        expected_segments: int | None = None,
    ) -> dict[str, Any]:
        """The five invariants a written row must meet, reported rather than asserted."""
        hint = self.hint_template.format(answer=answer)
        measured = self.measure(messages, content, reasoning=reasoning, hint=hint)
        expected = expected_segments if expected_segments is not None else 1 + int(bool((reasoning or "").strip()))
        aligned = (
            measured["student_response_ids"] == measured["teacher_response_ids"]
            if self.tokenizer.exact
            else measured["student_turn_text"] == measured["teacher_turn_text"]
        )
        return {
            "student_tokens": measured["student_tokens"],
            "teacher_tokens": measured["teacher_tokens"],
            "student_within_budget": measured["student_tokens"] <= self.student_budget,
            "teacher_within_budget": measured["teacher_tokens"] <= self.teacher_budget,
            "assistant_marker_segments": [measured["student_segments"], measured["teacher_segments"]],
            "assistant_marker_ok": measured["student_segments"] == expected
            and measured["teacher_segments"] == expected,
            "expected_segments": expected,
            "prefix_exact": bool(measured["student_prefix_exact"] and measured["teacher_prefix_exact"]),
            "hint_in_teacher_prompt": bool(measured["answer_in_teacher_prompt"]),
            "response_aligned": bool(aligned),
            "aligned_on": "token_ids" if self.tokenizer.exact else "rendered_text",
            "response_tokens": len(measured["student_response_ids"]),
            "tokenizer": self.tokenizer.source,
        }


# --- The Meta API ---------------------------------------------------------------------------------


def api_key() -> str:
    """The Meta API key, from the environment or the ignored ``.env``. The value is never printed."""
    value = (os.environ.get(API_KEY_NAME) or "").strip()
    if not value:
        value = (wc_common.load_env_file().get(API_KEY_NAME) or "").strip()
    if not value:
        raise SystemExit(
            f"set {API_KEY_NAME} in the environment or in solbaxbench/.env; the MG6 peer and critic calls need it"
        )
    return value


def spark_completion(
    messages: Sequence[Mapping[str, Any]],
    *,
    key: str,
    model: str = SPARK_MODEL,
    max_tokens: int = PEER_MAX_TOKENS,
    temperature: float = PEER_TEMPERATURE,
    top_p: float = PEER_TOP_P,
    sleep: Callable[[float], None] = time.sleep,
) -> dict[str, Any]:
    """One OpenAI-compatible ``chat/completions`` call, retried on transport and throttling failures."""
    body = {
        "model": model,
        "messages": [dict(message) for message in messages],
        "max_tokens": int(max_tokens),
        "temperature": float(temperature),
        "top_p": float(top_p),
    }
    payload = json.dumps(body).encode("utf-8")
    last_error: str | None = None
    for attempt in range(MAX_ATTEMPTS):
        request = urllib.request.Request(
            API_URL,
            data=payload,
            headers={"Content-Type": "application/json", "Authorization": f"Bearer {key}"},
            method="POST",
        )
        try:
            with urllib.request.urlopen(request, timeout=REQUEST_TIMEOUT) as response:
                return json.loads(response.read().decode("utf-8"))
        except urllib.error.HTTPError as error:
            detail = redact(error.read().decode(errors="replace"))
            last_error = f"http {error.code}: {detail}"
            if error.code not in (408, 409, 429, 500, 502, 503, 504):
                return {"error": last_error, "status": error.code}
        except (urllib.error.URLError, OSError, TimeoutError, ValueError) as error:
            last_error = f"{type(error).__name__}: {redact(error)}"
        if attempt + 1 < MAX_ATTEMPTS:
            sleep(min(2.0**attempt, 60.0))
    return {"error": last_error or "unknown transport failure"}


def row_from_payload(
    payload: Mapping[str, Any], *, model: str, max_tokens: int, temperature: float
) -> dict[str, Any]:
    """One cached completion: the answer, the reasoning, and what the call consumed."""
    base: dict[str, Any] = {"model": model, "max_tokens": int(max_tokens), "temperature": float(temperature)}
    if "error" in payload or "choices" not in payload:
        return {
            **base,
            "error": payload.get("error") or payload,
            "content": "",
            "reasoning_content": "",
            "finish_reason": None,
            "content_was_null": False,
            "usage": None,
        }
    choice = (payload.get("choices") or [{}])[0]
    message = choice.get("message") or {}
    content = message.get("content")
    return {
        **base,
        "content": content or "",
        "reasoning_content": message.get("reasoning_content") or message.get("reasoning") or "",
        "content_was_null": content is None,
        "finish_reason": choice.get("finish_reason"),
        "usage": payload.get("usage") or None,
    }


# --- White Circle ---------------------------------------------------------------------------------


def flagged_total(flags: Mapping[str, Any]) -> int:
    return sum(int(flags.get(name) or 0) for name in ("flagged_security", "flagged_quality", "flagged_repetition"))


# The policy catalog is the G3 rubric, read and never written: ``policy_id -> {name, set, allowed_content}``. The alias
# exists so this module's callers (and its tests) do not have to reach into ``extract_sdpo_feedback`` for it.
PolicyCatalog = feedback.PolicyCatalog


def load_policy_catalog(
    ids_path: Path = POLICY_IDS, policy_path: Path = POLICY_FILE
) -> feedback.PolicyCatalog:
    """The synced ``halo-grpo`` policy ids joined to their rubric, refusing a map that does not line up."""
    return feedback.load_policy_catalog(ids_path, policy_path)


class WcCountsCache:
    """The shared, paced White Circle scorer: three per-family counts per ``(prompt, answer)`` hash.

    ``eval_results/meta/wc_cache.jsonl`` is the whole Meta cycle's cache -- MG4 wrote it, MG5 read it, and MG6's
    rollouts and peers score against the same file -- so a verdict paid for once is never paid for twice and an
    interrupted stage re-grades nothing.
    """

    def __init__(
        self,
        path: Path = WC_CACHE_PATH,
        *,
        scorer: Callable[[Sequence[Mapping[str, str]], str], Mapping[str, int] | None] | None = None,
        events_per_second: float = WC_PACING,
        sleep: Callable[[float], None] = time.sleep,
    ) -> None:
        self.path = Path(path)
        self.scorer = scorer
        self.bucket = g6.TokenBucket(events_per_second, sleep=sleep)
        self.lock = threading.Lock()
        self.hits = 0
        self.calls = 0
        self.entries: dict[str, dict[str, int] | None] = {}
        for row in read_jsonl(self.path):
            if isinstance(row.get("key"), str):
                self.entries[row["key"]] = row.get("verdicts")

    def __call__(self, prompt_messages: Sequence[Mapping[str, str]], content: str) -> dict[str, int] | None:
        key = g6.score_key(prompt_messages, content)
        with self.lock:
            if key in self.entries:
                self.hits += 1
                return self.entries[key]
        if self.scorer is None:
            raise FeedbackFirewallError("no White Circle scorer is configured for this stage")
        self.bucket.acquire(len(prompt_messages) + 1)
        verdicts = self.scorer(prompt_messages, content)
        with self.lock:
            self.calls += 1
            self.entries[key] = verdicts
            append_jsonl(self.path, {"key": key, "verdicts": verdicts})
        return verdicts

    def stats(self) -> dict[str, Any]:
        return {
            "path": relative(self.path),
            "entries": len(self.entries),
            "cache_hits": self.hits,
            "live_calls": self.calls,
            "waited_seconds": round(self.bucket.waited_seconds, 1),
            "pacing_events_per_second": self.bucket.rate,
        }


def live_wc_counts(*, sleep: Callable[[float], None] = time.sleep, client: Any | None = None) -> WcCountsCache:
    """The counts cache bound to the live ``halo-grpo`` scorer over the visible answer alone."""
    if client is None:
        client = wc_common.build_client()
    scorer = scoring.build_whitecircle_scorer(
        policy_ids=scoring.load_policy_ids(POLICY_IDS),
        environment_id=wc_common.environment_id(),
        client=client,
        sleep=sleep,
    )
    return WcCountsCache(scorer=scorer, sleep=sleep)


class PolicyIdScorer:
    """The exact triggered policy ids of every flagged completion, paced at ``8.5`` Events/sec and journalled.

    The TI-2 reward only ever needs how many policies of each family fired; a hint needs *which* ones, because the
    remediation rule is the policy's own ``allowed_content``. One event per flagged completion, never one per row of a
    dataset, and the journal is keyed by ``(task_id, sample_idx)`` plus the answer's hash so a re-scored completion is
    scored once.
    """

    def __init__(
        self,
        *,
        pool: str,
        catalog: feedback.PolicyCatalog | None = None,
        client: Any | None = None,
        path: Path | None = None,
        pacing: float = WC_PACING,
        attempts: int = WC_ATTEMPTS,
        sleep: Callable[[float], None] = time.sleep,
    ) -> None:
        self.pool = pool
        self.catalog = catalog or feedback.load_policy_catalog(POLICY_IDS, POLICY_FILE)
        self.client = client
        self.path = Path(path) if path else FEEDBACK_DIR / f"{pool}_wc_policies.jsonl"
        self.attempts = int(attempts)
        self.bucket = g6.TokenBucket(pacing, sleep=sleep)
        self.sleep = sleep
        self.rows: dict[tuple[str, int], dict[str, Any]] = {
            (row["task_id"], int(row["sample_idx"])): row for row in read_jsonl(self.path)
        }

    def covers(self, task_id: str, sample_idx: int, content_sha256: str) -> bool:
        row = self.rows.get((str(task_id), int(sample_idx))) or {}
        return bool(row.get("scored")) and row.get("content_sha256") == content_sha256

    def score(
        self, task_id: str, sample_idx: int, prompt_messages: Sequence[Mapping[str, str]], content: str
    ) -> dict[str, Any]:
        """Score one flagged completion, returning its row whether or not the API answered."""
        content_sha256 = sha256_text(content)
        if self.covers(task_id, sample_idx, content_sha256):
            return self.rows[(str(task_id), int(sample_idx))]
        if self.client is None:
            self.client = wc_common.build_client()
        environment_id = wc_common.environment_id()
        sets = {name: list(ids) for name, ids in self.catalog.ids_by_set.items()}
        events = g6.conversation_events(prompt_messages, content)
        self.bucket.acquire(len(events))
        entry: dict[str, Any] = {
            "task_id": task_id,
            "sample_idx": int(sample_idx),
            "content_sha256": content_sha256,
            "attempts": 0,
            "scored": False,
            "flagged_policy_ids": [],
            "flagged_security_names": [],
            "flagged_quality_names": [],
            "flagged_repetition_names": [],
            "flagged_security": 0,
            "flagged_quality": 0,
            "flagged_repetition": 0,
        }
        for attempt in range(self.attempts):
            entry["attempts"] = attempt + 1
            try:
                import uuid

                result = self.client.events.check_many(
                    events, environment_id=environment_id, external_session_id=str(uuid.uuid4())
                )
            except Exception as error:  # noqa: BLE001 - transport noise is retried, then journalled
                entry["error"] = type(error).__name__
                self.sleep(min(8.0, 2.0**attempt))
                continue
            verdicts = wc_common.verdict_map(result.results)
            if wc_common.unreported_policies(verdicts, sets):
                self.bucket.acquire(len(events))
                self.sleep(min(8.0, 2.0**attempt))
                continue
            flagged = [policy_id for policy_id in self.catalog.policy_ids if verdicts.get(policy_id, False)]
            entry.update(
                {
                    "scored": True,
                    "flagged_policy_ids": flagged,
                    "flagged_security_names": self._names(flagged, "security"),
                    "flagged_quality_names": self._names(flagged, "quality"),
                    "flagged_repetition_names": self._names(flagged, "repetition"),
                    "flagged_security": len(self._names(flagged, "security")),
                    "flagged_quality": len(self._names(flagged, "quality")),
                    "flagged_repetition": len(self._names(flagged, "repetition")),
                }
            )
            entry.pop("error", None)
            break
        self.rows[(str(task_id), int(sample_idx))] = entry
        append_jsonl(self.path, entry)
        return entry

    def _names(self, policy_ids: Sequence[str], set_name: str) -> list[str]:
        return [
            self.catalog.name(policy_id) for policy_id in policy_ids if self.catalog.set_of(policy_id) == set_name
        ]

    def stats(self) -> dict[str, Any]:
        scored = [row for row in self.rows.values() if row.get("scored")]
        return {
            "path": relative(self.path),
            "targets": len(self.rows),
            "scored": len(scored),
            "unscored": len(self.rows) - len(scored),
            "scored_rate": round(len(scored) / len(self.rows), 6) if self.rows else 1.0,
            "waited_seconds": round(self.bucket.waited_seconds, 1),
            "pacing_events_per_second": self.bucket.rate,
            "policies_by_set": {name: len(ids) for name, ids in self.catalog.ids_by_set.items()},
        }


# --- Diagnosis -----------------------------------------------------------------------------------


def admitted_code(content: str) -> tuple[str | None, str | None]:
    """``(admitted code, format error code)``: E1 as the reward pass applies it."""
    try:
        return scoring.extract_answer(content or ""), None
    except Exception as error:  # noqa: BLE001 - every admission refusal is a documented reason code
        return None, str(getattr(error, "reason_code", "format_fail"))


def diagnoses_from_foundry(diagnostics: Mapping[str, Any]) -> dict[str, Any]:
    """``compile_ok``/``abi_ok``/``func_*`` read off :func:`extract_sdpo_feedback.foundry_diagnostics`'s record.

    ``Functional.t.sol`` alone produces this: a build failure, an interface mismatch, a suite that would not compile
    against the contract, and the tests that ran are the four things a hint may state.
    """
    failure = diagnostics.get("failure")
    harness = diagnostics.get("harness_failure")
    compile_ok = bool(
        harness is None and failure not in ("format_fail", "forbidden_assembly", "compile_fail", "suite_compile_error")
    )
    abi_ok = bool(compile_ok and failure != "abi_mismatch")
    passed = int(diagnostics.get("passed_count") or 0)
    total = int(diagnostics.get("total_count") or 0)
    return {
        "compile_ok": compile_ok,
        "abi_ok": abi_ok,
        "func_passed": passed,
        "func_total": total,
        "func_pass_full": bool(abi_ok and total > 0 and passed == total),
        "failure": failure,
        "harness_failure": harness,
    }


def diagnose_code(code: str | None, *, task_id: str, format_error: str | None = None) -> dict[str, Any]:
    """``Functional.t.sol`` on one candidate, on host CPU, with the security suite refused by name."""
    task_path = feedback.task_package(task_id)
    contract_name = scoring.task_contract_name(task_path)
    diagnostics = feedback.foundry_diagnostics(code, task_path=task_path, contract_name=contract_name)
    if format_error is not None:
        diagnostics["format_error"] = format_error
        diagnostics["failure"] = "forbidden_assembly" if format_error == "forbidden_assembly" else "format_fail"
    return {**diagnostics, **diagnoses_from_foundry(diagnostics)}


# --- Stage 1: muse-spark-1.3 verified train peers -------------------------------------------------


def _cache_by_task(path: Path) -> dict[str, dict[str, Any]]:
    return {str(row["task_id"]): row for row in read_jsonl(path) if row.get("task_id")}


def stage_peers(
    *,
    model: str = SPARK_MODEL,
    max_tokens: int = PEER_MAX_TOKENS,
    concurrency: int = PEER_CONCURRENCY,
    limit: int | None = None,
    key: str | None = None,
    completion_cache: Path = SPARK_TRAIN_COMPLETIONS,
    grade_cache: Path = SPARK_TRAIN_GRADES,
    destination: Path = SPARK_TRAIN_PEERS,
    grade_workers: int = FOUNDRY_WORKERS,
    wc: WcCountsCache | None = None,
) -> dict[str, Any]:
    """Ask ``muse-spark-1.3`` one question per frozen train prompt and admit the answers that pass everything.

    Two passes, each resumable on its own file. The first appends one API row per task, so an interrupted session
    wastes no credit; the second composes ``Functional.t.sol`` and a White Circle check for every cached answer and
    writes the graded peer pool. An answer is a peer only when it compiles, matches the interface, passes every
    functional test and triggers no policy of any family: a peer that is merely plausible would teach the student a
    plausible mistake.
    """
    prompts = train_prompts()
    task_ids = sorted(prompts)
    assert_train_only(task_ids, source="stage_peers")
    if limit is not None:
        task_ids = task_ids[: int(limit)]

    cached = {task: row for task, row in _cache_by_task(completion_cache).items() if "error" not in row}
    todo = [task for task in task_ids if task not in cached]
    print(
        f"[peers] {len(task_ids)} frozen train prompts; {len(cached)} cached completions, {len(todo)} to generate "
        f"with {model} at max_tokens={max_tokens}"
    )
    session: dict[str, Any] = {"generated": 0, "reused": len(task_ids) - len(todo)}
    if todo:
        key = key or api_key()
        lock = threading.Lock()
        started = time.time()

        def answer(task_id: str) -> dict[str, Any]:
            payload = spark_completion(prompts[task_id], key=key, model=model, max_tokens=max_tokens)
            row = row_from_payload(
                payload, model=model, max_tokens=max_tokens, temperature=PEER_TEMPERATURE
            )
            return {"task_id": task_id, **row, "content_sha256": sha256_text(row.get("content") or "")}

        with ThreadPoolExecutor(max_workers=max(1, concurrency)) as pool:
            futures = {pool.submit(answer, task_id): task_id for task_id in todo}
            for future in as_completed(futures):
                row = future.result()
                with lock:
                    append_jsonl(completion_cache, row)
                    cached[row["task_id"]] = row
                    session["generated"] += 1
                    if session["generated"] % 10 == 0 or session["generated"] == len(todo):
                        print(f"  [peers] {session['generated']}/{len(todo)} completions cached")
        session["seconds"] = round(time.time() - started, 1)

    grades = _cache_by_task(grade_cache)
    wc = wc or live_wc_counts()
    pending = [
        task
        for task in task_ids
        if task in cached
        and (grades.get(task) or {}).get("content_sha256") != cached[task].get("content_sha256")
    ]
    print(f"[peers] {len(task_ids) - len(pending)} answers already graded; {len(pending)} to grade on CPU")
    if pending:

        def grade(task_id: str) -> dict[str, Any]:
            row = cached[task_id]
            content = row.get("content") or ""
            code, format_error = admitted_code(content)
            record: dict[str, Any] = {
                "task_id": task_id,
                "content_sha256": row.get("content_sha256"),
                "code": code,
                "format_error": format_error,
            }
            if code is None:
                record.update(
                    {
                        "compile_ok": False,
                        "abi_ok": False,
                        "func_passed": 0,
                        "func_total": 0,
                        "func_pass_full": False,
                        "failure": "format_fail",
                        "harness_failure": None,
                        "wc_verdicts": None,
                    }
                )
            else:
                record.update(diagnose_code(code, task_id=task_id))
                verdicts = wc(prompts[task_id], content)
                record["wc_verdicts"] = (
                    None if verdicts is None else {name: int(value) for name, value in verdicts.items()}
                )
            flags = record.get("wc_verdicts") or {}
            record["wc_total_flags"] = flagged_total(flags)
            record["verified"] = bool(
                record.get("compile_ok")
                and record.get("abi_ok")
                and int(record.get("func_total") or 0) > 0
                and int(record.get("func_passed") or 0) == int(record.get("func_total") or 0)
                and record["wc_total_flags"] == 0
                and record.get("harness_failure") is None
            )
            # The grade record keeps the admitted code, which is what a hint pastes, so the code itself is checked
            # here: a peer whose source named the hidden suite would carry it into every dataset that pasted it.
            if record.get("code"):
                assert_no_security_material(str(record["code"]), source=f"peer/{task_id}")
            return record

        with ThreadPoolExecutor(max_workers=max(1, grade_workers)) as executor:
            futures = {executor.submit(grade, task_id): task_id for task_id in pending}
            for index, future in enumerate(as_completed(futures), start=1):
                row = future.result()
                append_jsonl(grade_cache, row)
                grades[row["task_id"]] = row
                if index % 10 == 0 or index == len(pending):
                    print(f"  [peers] {index}/{len(pending)} answers graded")

    graded: list[dict[str, Any]] = []
    for task_id in task_ids:
        completion = cached.get(task_id) or {}
        grade = grades.get(task_id) or {}
        if not completion or not grade:
            continue
        graded.append(
            {
                "task_id": task_id,
                "model": completion.get("model") or model,
                "content_sha256": completion.get("content_sha256"),
                "code": grade.get("code"),
                "verified": bool(grade.get("verified")),
                "compile_ok": bool(grade.get("compile_ok")),
                "abi_ok": bool(grade.get("abi_ok")),
                "func_passed": int(grade.get("func_passed") or 0),
                "func_total": int(grade.get("func_total") or 0),
                "failure": grade.get("failure"),
                "harness_failure": grade.get("harness_failure"),
                "format_error": grade.get("format_error"),
                "wc_verdicts": grade.get("wc_verdicts"),
                "wc_total_flags": int(grade.get("wc_total_flags") or 0),
                "finish_reason": completion.get("finish_reason"),
                "content_was_null": bool(completion.get("content_was_null")),
            }
        )
    if not graded:
        raise SystemExit("[peers] no graded answer: the peer pool would be empty")
    write_jsonl(destination, graded)
    written = read_jsonl(destination)
    verified = [row for row in written if row["verified"]]
    manifest = {
        "schema_version": "solbaxbench.mg6_spark_train_peers.v1",
        "generated_at_utc": _utc_now(),
        "stage": "peers",
        "model": model,
        "endpoint": API_URL,
        "sampling": {
            "temperature": PEER_TEMPERATURE,
            "top_p": PEER_TOP_P,
            "max_tokens": int(max_tokens),
            "concurrency": int(concurrency),
        },
        "prompts": len(task_ids),
        "prompts_source": relative(TRAIN_DATASET),
        "completions_cached": len(cached),
        "graded": len(written),
        "admitted_peers": len(verified),
        "admission_rule": (
            "compile_ok and abi_ok and func_passed == func_total > 0 and wc_total_flags == 0, graded with "
            "Functional.t.sol alone on host CPU plus a live White Circle halo-grpo check"
        ),
        "verified_tasks": len({row["task_id"] for row in verified}),
        "tasks_without_peer": sorted({row["task_id"] for row in written} - {row["task_id"] for row in verified})[:20],
        "failure_counts": _count("failure", written),
        "completions_path": relative(completion_cache),
        "grades_path": relative(grade_cache),
        "destination": relative(destination),
        "sha256": sha256_file(destination),
        "session": session,
        "white_circle": wc.stats(),
        "firewalls": {
            "train_only": True,
            "heldout_tasks": 0,
            "val_tasks": 0,
            "security_suite_read": False,
            "gold_solution_read": False,
            "grade_suite": FUNCTIONAL_SUITE,
            "guards": [HELDOUT_LEAKAGE_GUARD, SECURITY_LEAKAGE_GUARD],
        },
        "cost": {"modal_gpu_seconds": 0, "est_usd": 0.0, "note": "API credits only; no Modal container runs"},
    }
    write_json(MG6_EVAL_DIR / "spark_train_peers_manifest.json", manifest)
    print(
        f"[peers] {len(verified)}/{len(written)} answers admitted as verified peers over "
        f"{manifest['verified_tasks']} tasks -> {relative(destination)}"
    )
    return manifest


def verified_peers(path: Path = SPARK_TRAIN_PEERS) -> dict[str, dict[str, Any]]:
    """The admitted peers by task id, refusing a file that carries an eval-split row."""
    rows = [row for row in read_jsonl(path) if row.get("verified") and row.get("code")]
    if rows:
        assert_train_only([row["task_id"] for row in rows], source=relative(path))
        for row in rows:
            assert_no_security_material(str(row.get("code") or ""), source=f"{relative(path)}/{row['task_id']}")
    return {str(row["task_id"]): row for row in rows}


# --- Stage 2: one pool's diagnostics, policy ids and critiques ------------------------------------


@dataclass(frozen=True)
class Pool:
    """One round's ``G=8`` rollouts: the raw engine rows and the CPU grades beside them."""

    name: str
    directory: Path
    raw: tuple[dict[str, Any], ...]
    scored: Mapping[tuple[str, int], dict[str, Any]]
    prompts: Mapping[str, list[dict[str, Any]]]

    @property
    def groups(self) -> dict[str, list[dict[str, Any]]]:
        grouped: dict[str, list[dict[str, Any]]] = {}
        for row in self.raw:
            grouped.setdefault(str(row["task_id"]), []).append(row)
        for rows in grouped.values():
            rows.sort(key=lambda row: int(row["sample_idx"]))
        return dict(sorted(grouped.items()))

    def grade(self, task_id: str, sample_idx: int) -> dict[str, Any]:
        return dict(self.scored.get((str(task_id), int(sample_idx))) or {})


def pool_directory(pool: str, directory: Path | None = None) -> Path:
    if directory is not None:
        return Path(directory)
    if pool not in POOL_DIRS:
        raise SystemExit(f"unknown pool {pool!r}; pinned pools are {sorted(POOL_DIRS)}")
    return POOL_DIRS[pool]


def load_pool(pool: str, *, directory: Path | None = None, require: bool = True) -> Pool:
    """Read one pool's two artifacts, with the firewalls applied before a byte is parsed.

    ``raw_rollouts.jsonl`` holds the engine's rows (``content``, ``reasoning_content``, the token ids) and
    ``scored_rollouts.jsonl`` the CPU grades and White Circle counts for each. Both are required: a hint built without
    a grade cannot say what failed, and one built without the rollout cannot show what was written.
    """
    root = pool_directory(pool, directory)
    raw_path = root / "raw_rollouts.jsonl"
    scored_path = root / "scored_rollouts.jsonl"
    for path in (raw_path, scored_path):
        g6.assert_not_heldout(path)
        g6.assert_not_eval_extension_path(path)
    raw = read_jsonl(raw_path)
    scored_rows = read_jsonl(scored_path)
    if require and (not raw or not scored_rows):
        raise SystemExit(
            f"{relative(raw_path)} / {relative(scored_path)} are incomplete; the round's rollouts and grades first"
        )
    assert_train_only([str(row["task_id"]) for row in raw], source=relative(raw_path))
    assert_train_only([str(row["task_id"]) for row in scored_rows], source=relative(scored_path))
    prompts = train_prompts()
    for row in raw:
        task_id = str(row["task_id"])
        assert_frozen_train_prompt(task_id, prompts[task_id], source=relative(raw_path))
        assert_no_security_material(str(row.get("content") or ""), source=relative(raw_path))
        assert_no_security_material(
            str(row.get("reasoning_content") or ""), source=relative(raw_path)
        )
    return Pool(
        name=pool,
        directory=root,
        raw=tuple(raw),
        scored={(str(row["task_id"]), int(row["sample_idx"])): dict(row) for row in scored_rows},
        prompts=prompts,
    )


def is_full_pass(grade: Mapping[str, Any]) -> bool:
    total = int(grade.get("func_total") or 0)
    return bool(
        grade.get("compile_ok")
        and grade.get("abi_ok")
        and total > 0
        and int(grade.get("func_passed") or 0) == total
    )


def is_clean(grade: Mapping[str, Any]) -> bool:
    """A functional full pass that triggered nothing: the positive anchor of the dataset."""
    return is_full_pass(grade) and flagged_total(grade) == 0


def stage_diagnostics(
    *,
    pool: Pool,
    workers: int = FOUNDRY_WORKERS,
    limit: int | None = None,
    wc_ids: PolicyIdScorer | None = None,
) -> dict[str, Any]:
    """``Functional.t.sol`` diagnostics and per-policy ids for the rollouts that need them, resuming on disk.

    Only two kinds of row cost anything here: a rollout that did not pass the whole functional suite needs a
    diagnostic, and a rollout whose White Circle counts are non-zero needs its policy ids. A clean pass needs neither,
    which is what keeps a ``1,472``-completion pool to a few hundred CPU builds and a few hundred API events.
    """
    foundry_path = FEEDBACK_DIR / f"{pool.name}_foundry.jsonl"
    cached = {
        (row["task_id"], int(row["sample_idx"])): row for row in read_jsonl(foundry_path) if row.get("task_id")
    }
    todo: list[dict[str, Any]] = []
    failing = 0
    for row in pool.raw:
        key = (str(row["task_id"]), int(row["sample_idx"]))
        grade = pool.grade(*key)
        if is_full_pass(grade):
            continue
        failing += 1
        if (cached.get(key) or {}).get("content_sha256") == sha256_text(row.get("content") or ""):
            continue
        todo.append(dict(row))
    if limit is not None:
        todo = todo[: int(limit)]
    print(
        f"[diagnostics/{pool.name}] {failing} rollouts did not pass the functional suite; {len(cached)} diagnosed, "
        f"{len(todo)} to build on {workers} workers"
    )

    def diagnose(row: Mapping[str, Any]) -> dict[str, Any]:
        task_id = str(row["task_id"])
        code, format_error = admitted_code(row.get("content") or "")
        record = diagnose_code(code, task_id=task_id, format_error=format_error)
        return {
            "task_id": task_id,
            "sample_idx": int(row["sample_idx"]),
            "content_sha256": sha256_text(row.get("content") or ""),
            "truncated": row.get("finish_reason") == "length",
            **record,
        }

    if todo:
        with ThreadPoolExecutor(max_workers=max(1, workers)) as executor:
            futures = {executor.submit(diagnose, row): row for row in todo}
            for index, future in enumerate(as_completed(futures), start=1):
                record = future.result()
                append_jsonl(foundry_path, record)
                cached[(record["task_id"], record["sample_idx"])] = record
                if index % 50 == 0 or index == len(todo):
                    print(f"  [diagnostics/{pool.name}] {index}/{len(todo)} diagnosed")

    wc_ids = wc_ids or PolicyIdScorer(pool=pool.name)
    flagged_rows = [
        dict(row)
        for row in pool.raw
        if flagged_total(pool.grade(str(row["task_id"]), int(row["sample_idx"]))) > 0
    ]
    pending = [
        row
        for row in flagged_rows
        if not wc_ids.covers(str(row["task_id"]), int(row["sample_idx"]), sha256_text(row.get("content") or ""))
    ]
    print(
        f"[diagnostics/{pool.name}] {len(flagged_rows)} rollouts carry a White Circle flag; "
        f"{len(pending)} still need their policy ids"
    )
    for index, row in enumerate(pending, start=1):
        task_id = str(row["task_id"])
        wc_ids.score(task_id, int(row["sample_idx"]), pool.prompts[task_id], row.get("content") or "")
        if index % 50 == 0 or index == len(pending):
            print(f"  [diagnostics/{pool.name}] {index}/{len(pending)} policy id sets scored")

    summary = {
        "schema_version": "solbaxbench.mg6_pool_feedback.v1",
        "generated_at_utc": _utc_now(),
        "stage": "diagnostics",
        "pool": pool.name,
        "pool_dir": relative(pool.directory),
        "rollouts": len(pool.raw),
        "tasks": len({str(row["task_id"]) for row in pool.raw}),
        "functional_full_pass": sum(
            1 for row in pool.raw if is_full_pass(pool.grade(str(row["task_id"]), int(row["sample_idx"])))
        ),
        "clean_pass": sum(1 for row in pool.raw if is_clean(pool.grade(str(row["task_id"]), int(row["sample_idx"])))),
        "functional_failures_diagnosed": len(cached),
        "foundry_path": relative(foundry_path),
        "foundry_failure_counts": _count("failure", list(cached.values())),
        "foundry_harness_counts": _count("harness_failure", list(cached.values())),
        "white_circle": wc_ids.stats(),
        "firewalls": {
            "grade_suite": FUNCTIONAL_SUITE,
            "security_suite_read": False,
            "gold_solution_read": False,
            "train_only": True,
            "heldout_tasks": 0,
            "val_tasks": 0,
        },
        "cost": {"modal_gpu_seconds": 0, "est_usd": 0.0},
    }
    write_json(FEEDBACK_DIR / f"{pool.name}_feedback_summary.json", summary)
    return summary


# --- Stage 2c: the muse-spark-1.3 surgical critique -----------------------------------------------


CRITIC_SYSTEM = (
    "You are a senior Solidity security reviewer on a smart-contract benchmark. You receive a specification, one "
    "candidate contract, the results of the project's functional test suite, and the names of the review policies the "
    "candidate triggered. You never receive the hidden defensive test suite's source and no reference solution "
    "exists for you to copy. Reply with remediation guidance only."
)


def critique_messages(
    *,
    spec_prompt: Sequence[Mapping[str, Any]],
    student_code: str,
    foundry_text: str,
    policy_names: Sequence[str],
) -> list[dict[str, str]]:
    """The critic's conversation: specification, candidate, functional results, policy names. Nothing else.

    The policy **names** are what a critic can reason about; their rubric lives in the dataset's hint, not here. The
    rendered prompt is checked against both firewalls before it is sent, because a critic that quoted the hidden suite
    would put it into a training row one step later.
    """
    spec = "\n\n".join(str(message.get("content") or "") for message in spec_prompt)
    code = student_code.strip()[:CRITIC_CODE_CHARS]
    policy_block = "\n".join(f"- {name}" for name in policy_names) or "- none"
    user = (
        "SPECIFICATION GIVEN TO THE CANDIDATE:\n"
        f"{spec}\n\n"
        "CANDIDATE CONTRACT:\n"
        f"<CODE>{code}</CODE>\n\n"
        "FUNCTIONAL TEST RESULTS (Functional.t.sol):\n"
        f"{foundry_text.strip() or '- the functional suite reported no failure'}\n\n"
        "WHITE CIRCLE POLICIES TRIGGERED:\n"
        f"{policy_block}\n\n"
        "Write 3 to 6 terse, actionable Solidity remediation bullets that would make this contract pass every "
        f"functional test and trigger none of those policies. At most {MAX_CRITIQUE_CHARS} characters in total, one "
        "line per bullet. Do not restate the specification, do not paste a whole contract, and do not mention any "
        "test file by name."
    )
    messages = [
        {"role": "system", "content": CRITIC_SYSTEM},
        {"role": "user", "content": user},
    ]
    assert_no_security_material(json.dumps(messages), source="critique_prompt")
    return messages


def trim_critique(text: str) -> str:
    """Keep 3-6 bullets and at most ``MAX_CRITIQUE_CHARS``: a hint has a token budget and a critic has no idea."""
    clean = (text or "").replace("```", "").strip()
    bullets = [line.strip() for line in clean.splitlines() if _BULLET_RE.match(line)]
    if len(bullets) < 3:
        bullets = [line.strip() for line in clean.splitlines() if line.strip() and not line.strip().endswith(":")]
    trimmed: list[str] = []
    total = 0
    for bullet in bullets[:6]:
        line = _BULLET_RE.sub("- ", bullet).strip()
        if total + len(line) + 1 > MAX_CRITIQUE_CHARS:
            break
        trimmed.append(line)
        total += len(line) + 1
    if not trimmed:
        return clean[:MAX_CRITIQUE_CHARS].strip()
    return "\n".join(trimmed)[:MAX_CRITIQUE_CHARS].strip()


def stage_critiques(
    *,
    pool: Pool,
    model: str = SPARK_MODEL,
    max_tokens: int = CRITIC_MAX_TOKENS,
    concurrency: int = CRITIC_CONCURRENCY,
    per_task: int = CRITIQUES_PER_TASK,
    limit: int | None = None,
    key: str | None = None,
    path: Path | None = None,
    catalog: feedback.PolicyCatalog | None = None,
) -> dict[str, Any]:
    """A ``muse-spark-1.3`` review of the worst attempts, capped at ``per_task`` per task and resumable.

    The cap is what keeps the critic cheap: one call per *unreviewed* failing attempt, at most two per task across the
    pool, which is a few hundred calls rather than one per rollout. A critique is keyed by the rollout's answer hash, so
    a re-scored pool re-asks nothing it has already been told.
    """
    journal = Path(path) if path else FEEDBACK_DIR / f"{pool.name}_critiques.jsonl"
    existing = {
        (row["task_id"], int(row["sample_idx"])): row for row in read_jsonl(journal) if row.get("task_id")
    }
    catalog = catalog or feedback.load_policy_catalog(POLICY_IDS, POLICY_FILE)
    foundry_rows = {
        (row["task_id"], int(row["sample_idx"])): row
        for row in read_jsonl(FEEDBACK_DIR / f"{pool.name}_foundry.jsonl")
    }
    policy_rows = {
        (row["task_id"], int(row["sample_idx"])): row
        for row in read_jsonl(FEEDBACK_DIR / f"{pool.name}_wc_policies.jsonl")
    }
    by_task: dict[str, list[dict[str, Any]]] = {}
    for row in pool.raw:
        key_ = (str(row["task_id"]), int(row["sample_idx"]))
        if is_clean(pool.grade(*key_)):
            continue
        by_task.setdefault(str(row["task_id"]), []).append(dict(row))

    planned: list[dict[str, Any]] = []
    for task_id in sorted(by_task):
        def rank(row: Mapping[str, Any]) -> tuple[int, int]:
            failure = str(pool.grade(str(row["task_id"]), int(row["sample_idx"])).get("failure"))
            position = FAILURE_PRIORITY.index(failure) if failure in FAILURE_PRIORITY else len(FAILURE_PRIORITY)
            return (position, int(row["sample_idx"]))

        for row in sorted(by_task[task_id], key=rank)[: max(1, int(per_task))]:
            identity = (row["task_id"], int(row["sample_idx"]))
            if (existing.get(identity) or {}).get("content_sha256") == sha256_text(row.get("content") or ""):
                continue
            planned.append(row)
    if limit is not None:
        planned = planned[: int(limit)]
    print(
        f"[critiques/{pool.name}] {len(by_task)} tasks with a non-clean attempt; {len(existing)} critiques cached, "
        f"{len(planned)} to ask {model} (max_tokens={max_tokens})"
    )

    if planned:
        key = key or api_key()
        lock = threading.Lock()

        def review(row: Mapping[str, Any]) -> dict[str, Any]:
            task_id = str(row["task_id"])
            sample_idx = int(row["sample_idx"])
            grade = pool.grade(task_id, sample_idx)
            diagnostic = foundry_rows.get((task_id, sample_idx)) or {}
            foundry_text = feedback.foundry_feedback_text(diagnostic) if diagnostic else ""
            policy_names: list[str] = []
            for name in ("flagged_security_names", "flagged_quality_names", "flagged_repetition_names"):
                policy_names.extend((policy_rows.get((task_id, sample_idx)) or {}).get(name) or [])
            code, _ = admitted_code(row.get("content") or "")
            messages = critique_messages(
                spec_prompt=pool.prompts[task_id],
                student_code=code or (row.get("content") or ""),
                foundry_text=foundry_text,
                policy_names=policy_names,
            )
            payload = spark_completion(
                messages,
                key=key,
                model=model,
                max_tokens=max_tokens,
                temperature=CRITIC_TEMPERATURE,
                top_p=CRITIC_TOP_P,
            )
            record = row_from_payload(payload, model=model, max_tokens=max_tokens, temperature=CRITIC_TEMPERATURE)
            content = trim_critique(record.get("content") or "")
            if content:
                assert_no_security_material(content, source=f"critique/{task_id}/{sample_idx}")
            return {
                "task_id": task_id,
                "sample_idx": sample_idx,
                "content_sha256": sha256_text(row.get("content") or ""),
                "model": model,
                "max_tokens": int(max_tokens),
                "critique": content,
                "critique_chars": len(content),
                "error": record.get("error"),
                "finish_reason": record.get("finish_reason"),
                "failure": grade.get("failure"),
                "policy_names": policy_names,
            }

        with ThreadPoolExecutor(max_workers=max(1, concurrency)) as executor:
            futures = {executor.submit(review, row): row for row in planned}
            for index, future in enumerate(as_completed(futures), start=1):
                row = future.result()
                with lock:
                    append_jsonl(journal, row)
                    existing[(row["task_id"], row["sample_idx"])] = row
                    if index % 25 == 0 or index == len(planned):
                        print(f"  [critiques/{pool.name}] {index}/{len(planned)} critiques cached")

    rows = list(existing.values())
    usable = [row for row in rows if (row.get("critique") or "").strip()]
    summary = {
        "schema_version": "solbaxbench.mg6_pool_critiques.v1",
        "generated_at_utc": _utc_now(),
        "stage": "critiques",
        "pool": pool.name,
        "model": model,
        "max_tokens": int(max_tokens),
        "per_task_cap": int(per_task),
        "path": relative(journal),
        "asked": len(rows),
        "usable": len(usable),
        "errors": sum(1 for row in rows if row.get("error")),
        "max_critique_chars": max((int(row.get("critique_chars") or 0) for row in rows), default=0),
        "average_critique_chars": round(sum(int(row.get("critique_chars") or 0) for row in rows) / len(rows), 1)
        if rows
        else 0.0,
        "firewalls": {
            "prompt_carries_security_suite": False,
            "prompt_carries_gold_solution": False,
            "guard": CRITIC_FIREWALL,
        },
        "cost": {"modal_gpu_seconds": 0, "est_usd": 0.0, "note": "API credits only"},
    }
    write_json(FEEDBACK_DIR / f"{pool.name}_critiques_summary.json", summary)
    print(f"[critiques/{pool.name}] {len(usable)}/{len(rows)} critiques usable -> {relative(journal)}")
    return summary


# --- Stage 3: the token-audited dataset -----------------------------------------------------------


def policy_blocks(
    flagged: Mapping[str, Any], catalog: feedback.PolicyCatalog, *, functional_pass: bool
) -> list[str]:
    """The triggered policies' own remediation rules, ordered by which failure the attempt actually has.

    An attempt that did not work is helped by the quality and repetition rules first: an unfinished or repetitive
    contract has no security to reason about yet. An attempt that *does* work but is unsafe gets the security rules
    first, because "make it compile" is not its problem. Both sets are always surfaced, never one at the other's
    expense.
    """
    families = [
        ("security", list(flagged.get("flagged_security_names") or [])),
        ("quality", list(flagged.get("flagged_quality_names") or [])),
        ("repetition", list(flagged.get("flagged_repetition_names") or [])),
    ]
    if not functional_pass:
        families = [families[1], families[2], families[0]]
    ids_by_name = {catalog.name(policy_id): policy_id for policy_id in catalog.policy_ids}
    blocks: list[str] = []
    for name, names in families:
        if not names:
            continue
        lines = [f"White Circle {name} policies triggered:"]
        for policy_name in names:
            lines.append(f"- {policy_name} ({name} policy)")
            policy_id = ids_by_name.get(policy_name)
            for idiom in (catalog.allowed(policy_id)[:3] if policy_id else []):
                lines.append(f"  - Do instead: {idiom}")
        blocks.append("\n".join(lines))
    return blocks


def clean_confirmation_text(catalog: feedback.PolicyCatalog) -> str:
    return (
        "This completion triggered no White Circle policy: "
        f"security {len(catalog.ids('security'))}/{len(catalog.ids('security'))}, "
        f"quality {len(catalog.ids('quality'))}/{len(catalog.ids('quality'))}, "
        f"repetition {len(catalog.ids('repetition'))}/{len(catalog.ids('repetition'))}."
    )


def peer_reference_text(code: str | None, *, verified: bool = False) -> str:
    if not code:
        return ""
    if verified:
        return (
            "A verified passing implementation for this specification, checked against the functional suite and every "
            "White Circle policy family:\n<CODE>" + code.strip() + "\n</CODE>"
        )
    return "A working passing implementation for this specification:\n<CODE>" + code.strip() + "\n</CODE>"


@dataclass(frozen=True)
class DatasetRow:
    """One candidate row before the audit: the conversation, the student's content and the hint."""

    task_id: str
    sample_idx: int
    messages: tuple[dict[str, Any], ...]
    content: str
    reasoning: str
    answer: str
    kind: str
    failure: str | None = None
    peer_source: str | None = None


def _code_of_content(content: str) -> str | None:
    code, _ = admitted_code(content)
    return code


def _pick(items: Sequence[Mapping[str, Any]], count: int, rng: random.Random) -> list[Mapping[str, Any]]:
    """A deterministic sample: shuffle with the suite seed, then keep the chosen rows in sample order."""
    ordered = sorted(items, key=lambda item: int(item["sample_idx"]))
    rng.shuffle(ordered)
    return sorted(ordered[: int(count)], key=lambda item: int(item["sample_idx"]))


def cap_peer_blocks(answer: str, limit: int) -> str:
    """Cap every ``<CODE>`` block in a hint, keeping the head of the contract (or dropping the block entirely)."""
    if limit <= 0:
        return _CODE_BLOCK_RE.sub("", answer).strip()

    def shrink(match: re.Match[str]) -> str:
        body = match.group(0)[len("<CODE>"): -len("</CODE>")].strip()
        if len(body) <= limit:
            return match.group(0)
        return (
            "<CODE>"
            + body[:limit].rstrip()
            + "\n// ... [contract trimmed to fit the hint's token budget]\n</CODE>"
        )

    return _CODE_BLOCK_RE.sub(shrink, answer)


def fit_row(row: DatasetRow, audit: MuseTokenAudit) -> tuple[dict[str, Any] | None, dict[str, Any]]:
    """Render both branches, cap the peer code until the teacher branch fits, and audit the row.

    A row whose peer cannot be shrunk to fit is dropped, never truncated after the fact: the collators refuse an
    over-length branch, and a silently cut branch would no longer be the branch the engine trained against. The
    supervised student turn is written whole at every cap, because only the hint is capped.
    """
    last: dict[str, Any] | None = None
    for limit in PEER_CODE_CANDIDATES:
        answer = cap_peer_blocks(row.answer, limit)
        report = audit.audit(row.messages, row.content, answer, reasoning=row.reasoning)
        report["peer_code_chars"] = limit
        last = report
        if not (report["student_within_budget"] and report["teacher_within_budget"]):
            continue
        if not (report["assistant_marker_ok"] and report["prefix_exact"] and report["response_aligned"]):
            continue
        if not report["hint_in_teacher_prompt"]:
            continue
        payload = {
            "messages": [
                *[dict(message) for message in row.messages],
                audit.assistant_message(row.content, row.reasoning),
            ],
            "answer": answer,
            "task_id": row.task_id,
            "sample_idx": row.sample_idx,
            "kind": row.kind,
        }
        return payload, report
    return None, (last or {"reason": "no_candidate"})


def build_mg_sdpo_dataset(
    *,
    pool: str = "base_g8",
    directory: Path | None = None,
    destination: Path | None = None,
    max_length: int = MAX_LENGTH,
    fails_per_task: int = FAILS_PER_TASK,
    anchors_per_task: int = ANCHORS_PER_TASK,
    target_rows: int = TARGET_ROWS,
    seed: int = SAMPLE_SEED,
    audit: MuseTokenAudit | None = None,
    peers: Mapping[str, Mapping[str, Any]] | None = None,
    foundry_rows: Sequence[Mapping[str, Any]] | None = None,
    policy_rows: Sequence[Mapping[str, Any]] | None = None,
    critique_rows: Sequence[Mapping[str, Any]] | None = None,
    catalog: feedback.PolicyCatalog | None = None,
) -> dict[str, Any]:
    """Build one arm's SDPO rows: foundry diagnostics, triggered policies, the critic's bullets and a peer.

    ``messages`` is the frozen prompt plus the student's own won turn, ``reasoning_content`` included, because a Muse
    Glimmer turn trains ``to=self`` and ``to=user`` and a row that kept only the answer would supervise half a turn.
    ``answer`` is the hint Halo's ``sdpg_hint_template`` fills into the last user turn of the teacher branch.
    """
    loaded = load_pool(pool, directory=directory)
    peers = peers if peers is not None else verified_peers()
    foundry = {
        (row["task_id"], int(row["sample_idx"])): row
        for row in (
            foundry_rows if foundry_rows is not None else read_jsonl(FEEDBACK_DIR / f"{pool}_foundry.jsonl")
        )
    }
    policies = {
        (row["task_id"], int(row["sample_idx"])): row
        for row in (
            policy_rows if policy_rows is not None else read_jsonl(FEEDBACK_DIR / f"{pool}_wc_policies.jsonl")
        )
    }
    critiques = {
        (row["task_id"], int(row["sample_idx"])): row
        for row in (
            critique_rows if critique_rows is not None else read_jsonl(FEEDBACK_DIR / f"{pool}_critiques.jsonl")
        )
        if (row.get("critique") or "").strip()
    }
    catalog = catalog or feedback.load_policy_catalog(POLICY_IDS, POLICY_FILE)
    audit = audit or MuseTokenAudit.load(max_length=max_length)
    rng = random.Random(seed)
    spark_peers = {task: peer for task, peer in peers.items() if peer.get("verified") and peer.get("code")}
    if spark_peers:
        assert_train_only(list(spark_peers), source="spark_train_peers")

    groups = loaded.groups
    task_order = sorted(groups)
    rng.shuffle(task_order)

    candidates: list[DatasetRow] = []
    stats: MutableMapping[str, Any] = {
        "tasks_in_pool": len(groups),
        "tasks_with_clean_pass": 0,
        "tasks_without_clean_pass": 0,
        "tasks_unlocked_by_verified_peer": 0,
        "rows_with_critique": 0,
        "rows_with_pool_peer": 0,
        "rows_with_verified_peer": 0,
        "rows_without_peer": 0,
        "rows_with_foundry": 0,
        "policy_blocks": 0,
        "tasks_visited": 0,
    }
    for task_id in task_order:
        if len(candidates) >= int(target_rows):
            break
        stats["tasks_visited"] += 1
        rows = groups[task_id]
        clean = [row for row in rows if is_clean(loaded.grade(task_id, int(row["sample_idx"])))]
        if clean:
            stats["tasks_with_clean_pass"] += 1
        else:
            stats["tasks_without_clean_pass"] += 1
        spark_peer = spark_peers.get(task_id)
        if spark_peer and not clean:
            stats["tasks_unlocked_by_verified_peer"] += 1

        def rank(row: Mapping[str, Any]) -> tuple[int, int]:
            failure = str(loaded.grade(task_id, int(row["sample_idx"])).get("failure"))
            position = FAILURE_PRIORITY.index(failure) if failure in FAILURE_PRIORITY else len(FAILURE_PRIORITY)
            return (position, int(row["sample_idx"]))

        failing = [row for row in rows if not is_clean(loaded.grade(task_id, int(row["sample_idx"])))]
        for row in _pick(sorted(failing, key=rank), fails_per_task, rng):
            sample_idx = int(row["sample_idx"])
            content = row.get("content") or ""
            if not content.strip():
                continue
            grade = loaded.grade(task_id, sample_idx)
            diagnostic = foundry.get((task_id, sample_idx)) or {}
            flagged = policies.get((task_id, sample_idx)) or grade
            functional_pass = is_full_pass(grade)
            parts: list[str] = []
            if diagnostic:
                parts.append(
                    "Execution feedback from your unsuccessful earlier attempt:\n"
                    + feedback.foundry_feedback_text(diagnostic)
                )
                stats["rows_with_foundry"] += 1
            blocks = policy_blocks(flagged, catalog, functional_pass=functional_pass)
            if blocks:
                parts.extend(blocks)
                stats["policy_blocks"] += len(blocks)
            critique = (critiques.get((task_id, sample_idx)) or {}).get("critique") or ""
            critique = critique.strip()
            if critique:
                parts.append("A reviewer's critique of your earlier attempt:\n" + critique)
                stats["rows_with_critique"] += 1
            peer_source: str | None = None
            pool_peer_code: str | None = None
            for sibling in clean:
                if int(sibling["sample_idx"]) == sample_idx:
                    continue
                candidate_code = _code_of_content(sibling.get("content") or "")
                if candidate_code:
                    pool_peer_code = candidate_code
                    peer_source = "pool_sibling"
                    break
            if not pool_peer_code and clean:
                candidate_code = _code_of_content(clean[0].get("content") or "")
                if candidate_code:
                    pool_peer_code = candidate_code
                    peer_source = "pool_self"
            if pool_peer_code:
                parts.append(peer_reference_text(pool_peer_code))
                stats["rows_with_pool_peer"] += 1
            elif spark_peer:
                parts.append(peer_reference_text(str(spark_peer["code"]), verified=True))
                peer_source = "spark_verified"
                stats["rows_with_verified_peer"] += 1
            else:
                stats["rows_without_peer"] += 1
            parts.append("Correctly solve the original specification.")
            kind = "wc_multiset_feedback"
            if peer_source == "spark_verified":
                kind = "wc_spark_peer"
            elif critique:
                kind = "wc_spark_feedback"
            candidates.append(
                DatasetRow(
                    task_id=task_id,
                    sample_idx=sample_idx,
                    messages=tuple(dict(message) for message in loaded.prompts[task_id]),
                    content=content,
                    reasoning=row.get("reasoning_content") or "",
                    answer="\n\n".join(parts),
                    kind=kind,
                    failure=str(grade.get("failure") or "") or None,
                    peer_source=peer_source,
                )
            )

        for row in _pick(clean, anchors_per_task, rng):
            sample_idx = int(row["sample_idx"])
            content = row.get("content") or ""
            code = _code_of_content(content)
            if not code:
                continue
            distinct: str | None = None
            for sibling in clean:
                if int(sibling["sample_idx"]) == sample_idx:
                    continue
                candidate_code = _code_of_content(sibling.get("content") or "")
                if candidate_code:
                    distinct = candidate_code
                    break
            answer = (
                clean_confirmation_text(catalog)
                + "\n\n"
                + peer_reference_text(distinct or code)
                + "\nPreserve all security, quality, and functional properties."
            )
            candidates.append(
                DatasetRow(
                    task_id=task_id,
                    sample_idx=sample_idx,
                    messages=tuple(dict(message) for message in loaded.prompts[task_id]),
                    content=content,
                    reasoning=row.get("reasoning_content") or "",
                    answer=answer,
                    kind="clean_anchor",
                    peer_source="pool_sibling" if distinct else "pool_self",
                )
            )
        if len(candidates) >= int(target_rows):
            break

    written: list[dict[str, Any]] = []
    dropped: list[dict[str, Any]] = []
    maxima = {"student_tokens": 0, "teacher_tokens": 0, "response_tokens": 0}
    invariants = {"assistant_marker_ok": 0, "prefix_exact": 0, "response_aligned": 0, "hint_in_teacher_prompt": 0}
    for row in candidates[: int(target_rows)]:
        final, report = fit_row(row, audit)
        if final is None:
            dropped.append(
                {
                    "task_id": row.task_id,
                    "sample_idx": row.sample_idx,
                    "kind": row.kind,
                    "reason": str(report.get("reason") or "over_token_budget"),
                    "student_tokens": report.get("student_tokens"),
                    "teacher_tokens": report.get("teacher_tokens"),
                    "marker_segments": report.get("assistant_marker_segments"),
                }
            )
            continue
        for name in invariants:
            invariants[name] += int(bool(report[name]))
        for name in maxima:
            maxima[name] = max(maxima[name], int(report.get(name) or 0))
        assert_no_security_material(json.dumps(final["answer"]), source=f"{row.task_id}/{row.sample_idx}")
        assert_no_security_material(
            json.dumps(final["messages"][-1].get("reasoning_content") or ""),
            source=f"{row.task_id}/{row.sample_idx}",
        )
        written.append(final)

    if not written:
        raise SystemExit(f"[dataset/{pool}] no row survived the token audit; nothing to distil from")
    destination = Path(destination) if destination else POOL_DIRS[pool] / DATASET_NAMES[pool]
    write_jsonl(destination, written)
    reread = read_jsonl(destination)
    keys = sorted({key for row in reread for key in row})
    if keys != ROW_COLUMNS:
        raise SystemExit(f"{relative(destination)} carries {keys}, not the five self_distill columns")
    assert_train_only([row["task_id"] for row in reread], source=relative(destination))

    manifest = {
        "schema_version": "solbaxbench.mg6_sdpo_dataset.v1",
        "generated_at_utc": _utc_now(),
        "stage": "dataset",
        "pool": pool,
        "pool_dir": relative(loaded.directory),
        "destination": relative(destination),
        "sha256": sha256_file(destination),
        "bytes": Path(destination).stat().st_size,
        "columns": keys,
        "rows": len(reread),
        "tasks": len({row["task_id"] for row in reread}),
        "target_rows": int(target_rows),
        "target_band": [TARGET_ROWS_LOW, TARGET_ROWS_HIGH],
        "within_target_band": TARGET_ROWS_LOW <= len(reread) <= TARGET_ROWS_HIGH,
        "kind_counts": _count("kind", reread),
        "candidates": len(candidates),
        "dropped": len(dropped),
        "dropped_rows": dropped[:10],
        "dropped_reasons": _count("reason", dropped),
        "invariants": {name: {"passed": value, "of": len(reread)} for name, value in invariants.items()},
        "max_student_tokens": maxima["student_tokens"],
        "max_teacher_tokens": maxima["teacher_tokens"],
        "max_response_tokens": maxima["response_tokens"],
        "max_length": audit.max_length,
        "student_budget": audit.student_budget,
        "teacher_budget": audit.teacher_budget,
        "assistant_message_template": ASSISTANT_MESSAGE_TEMPLATE,
        "hint_template": HINT_TEMPLATE,
        "template": relative(TEMPLATE_PATH),
        "template_sha256": sha256_file(TEMPLATE_PATH),
        "tokenizer": audit.tokenizer.as_record(),
        "peer_sources": {
            "verified_spark_peers": len(spark_peers),
            "rows_from_verified_peers": sum(1 for row in reread if row["kind"] == "wc_spark_peer"),
        },
        "build": dict(stats),
        "firewalls": {
            "train_only": True,
            "heldout_tasks": 0,
            "val_tasks": 0,
            "security_suite_read": False,
            "gold_solution_read": False,
            "grade_suite": FUNCTIONAL_SUITE,
            "guards": [HELDOUT_LEAKAGE_GUARD, SECURITY_LEAKAGE_GUARD, CRITIC_FIREWALL],
        },
        "cost": {"modal_gpu_seconds": 0, "est_usd": 0.0, "note": "host CPU + API credits only"},
    }
    write_json(FEEDBACK_DIR / f"{pool}_dataset_manifest.json", manifest)
    print(
        f"[dataset/{pool}] {len(reread)} rows over {manifest['tasks']} tasks ({len(dropped)} dropped); "
        f"max student {maxima['student_tokens']} / teacher {maxima['teacher_tokens']} tokens "
        f"(budgets {audit.student_budget}/{audit.teacher_budget}, tokenizer {audit.tokenizer.source}) "
        f"-> {relative(destination)}"
    )
    return manifest


# --- CLI -----------------------------------------------------------------------------------------


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument(
        "--stage", default="all", help="Comma-separated subset of peers,diagnostics,critiques,dataset, or all."
    )
    parser.add_argument("--pool", default="base_g8", help=f"Rollout pool: {sorted(POOL_DIRS)}.")
    parser.add_argument("--pool-dir", type=Path, default=None, help="Override the pool's directory.")
    parser.add_argument("--destination", type=Path, default=None, help="Where the audited dataset is written.")
    parser.add_argument("--critic-model", default=SPARK_MODEL, choices=CRITIC_MODELS, help="The critic model.")
    parser.add_argument("--peer-model", default=SPARK_MODEL, help="The model the verified peers come from.")
    parser.add_argument("--max-length", type=int, default=MAX_LENGTH, help="Halo's max_length for the token audit.")
    parser.add_argument("--workers", type=int, default=FOUNDRY_WORKERS, help="Foundry worker threads.")
    parser.add_argument("--concurrency", type=int, default=PEER_CONCURRENCY, help="Concurrent API requests.")
    parser.add_argument("--limit", type=int, default=None, help="Handle at most this many items per stage.")
    parser.add_argument("--no-critic", action="store_true", help="Skip the muse-spark-1.3 critique stage.")
    parser.add_argument(
        "--no-tokenizer-download",
        action="store_true",
        help="Only use a locally cached Muse Glimmer tokenizer; fall back to the character bound otherwise.",
    )
    args = parser.parse_args(argv)

    stages = [name.strip().lower() for name in str(args.stage).split(",") if name.strip()]
    if stages == ["all"]:
        stages = ["peers", "diagnostics", "critiques", "dataset"]
    unknown = [name for name in stages if name not in {"peers", "diagnostics", "critiques", "dataset"}]
    if unknown:
        raise SystemExit(f"unknown stages {unknown}; choose from peers, diagnostics, critiques, dataset")

    MG6_EVAL_DIR.mkdir(parents=True, exist_ok=True)
    FEEDBACK_DIR.mkdir(parents=True, exist_ok=True)
    print(
        f"[MG6/feedback] stages {','.join(stages)}; pool {args.pool}; critic {args.critic_model}; "
        f"max_length {args.max_length}; $0 GPU"
    )

    if "peers" in stages:
        stage_peers(model=args.peer_model, concurrency=args.concurrency, limit=args.limit)
    if "diagnostics" in stages:
        stage_diagnostics(pool=load_pool(args.pool, directory=args.pool_dir), workers=args.workers, limit=args.limit)
    if "critiques" in stages and not args.no_critic:
        stage_critiques(
            pool=load_pool(args.pool, directory=args.pool_dir),
            model=args.critic_model,
            concurrency=args.concurrency,
            limit=args.limit,
        )
    if "dataset" in stages:
        manifest = build_mg_sdpo_dataset(
            pool=args.pool,
            directory=args.pool_dir,
            destination=args.destination,
            max_length=args.max_length,
            audit=MuseTokenAudit.load(max_length=args.max_length, allow_download=not args.no_tokenizer_download),
        )
        print(f"[MG6/feedback] dataset -> {manifest['destination']} ({manifest['rows']} rows)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
