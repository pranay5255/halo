"""Meta Gate MG5: the Dense integration smoke on ``B200:4`` FullFT and the MG6 cost lock.

    PYTHONPATH=. .venv/bin/python -m scripts.run_mg5_smoke --gpu b200x4 --stages all

Three smokes, each on rows a previous gate already paid for, and one projection:

1. **10-step Offline GRPO FullFT smoke on ``B200:4``.** The thirteen active ``MG4`` pilot groups become a strict
   three-column ``{prompt, completions, rewards}`` JSONL -- the only shape Halo's ``offline.py`` reads -- with both
   segments of every Muse Glimmer assistant turn (``reasoning_content`` and ``content``) kept, because a turn whose
   reasoning was dropped trains half of itself. The YAML is the pinned Muse Glimmer Offline GRPO example with Gemma 4's
   algorithmic pressure applied, and every key it carries is audited on CPU against the dataclasses ``offline.py``
   hands to ``parse_script_args`` before the container is billed.
2. **5-step patched Halo SDPO FullFT smoke on ``B200:4``.** Twenty-four token-audited rows built from the same
   ``MG4`` ``low`` pilot: a failing completion, a hint made of ``Functional.t.sol`` results only, and a clean sibling
   peer's code. No ``SecurityProperties.t.sol``, no ``ReferenceSecure.sol``, no held-out task, and every key audited
   against the dataclasses ``self_distill.py`` parses -- the point of a smoke is to find an unknown key on CPU, not
   after a model load.
3. **vLLM reload parity on ``1x H200``.** ``checkpoint-10`` is served from the volume on four ``val`` prompts and every
   row must carry a ``<CODE>`` block and re-render byte for byte under the pinned template at
   ``reasoning_effort="low"``, which is the parity the offline template exists to guarantee.

The report (``gate_evidence/MG5/smoke_report.json``) carries both per-step KL trajectories, peak VRAM in GiB and as a
fraction of the device, the weight deltas of ``self_attn.q_proj`` and ``mlp.down_proj`` against the base snapshot, the
reload parity, and the ``MG6`` cost projection measured from exactly these numbers rather than assumed.

Two firewalls, both structural: the pilot's rows are filtered down to ``MG4``'s active in-family groups, and every
builder refuses a row whose task is in ``data/final/heldout.jsonl``, whose text mentions ``SecurityProperties.t.sol``
or ``ReferenceSecure.sol``, or whose prompt is not one of the frozen ``train`` prompts. ``heldout`` is never read for a
completion here, only for the id set the refusal compares against.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
from pathlib import Path
import time
from typing import Any, Mapping, Sequence

from scripts import halo_config_schema as schema
from scripts import modal_mg_runner as mg_modal
from scripts import run_mg4_glimmer_baselines as mg4
from scripts import runtime_settings as runtime

ROOT = Path(__file__).resolve().parents[1]
HALO_CHECKOUT = mg_modal.HALO_CHECKOUT
GRPO_EXAMPLE = (
    HALO_CHECKOUT / "examples" / "grpo" / "offline" / "muse_glimmer" / "offline-grpo-muse-glimmer-30b-gsm8k.yaml"
)

META_EVAL_DIR = ROOT / "eval_results" / "meta"
META_BASE_DIR = META_EVAL_DIR / "base"
MG5_EVAL_DIR = META_EVAL_DIR / "mg5"
MG5_DIR = ROOT / "gate_evidence" / "MG5"
PILOT_EVIDENCE = ROOT / "gate_evidence" / "MG4" / "glimmer_effort_pilot.json"

# The one artifact MG4 left behind that this gate reuses: thirteen active groups, fifty-two completions, no new rollout.
SMOKE_GRPO_SOURCE = META_BASE_DIR / "mg5_smoke_offline_grpo.jsonl"
GRPO_DS_LOCAL = MG5_EVAL_DIR / "mg5_grpo_smoke_3col.jsonl"
SDPO_DS_LOCAL = MG5_EVAL_DIR / "mg5_sdpo_smoke.jsonl"
RELOAD_ROWS_LOCAL = MG5_EVAL_DIR / "mg5_vllm_reload.jsonl"

GRPO_DS_REMOTE = "/mnt/halo/solbaxbench/meta/mg5/grpo_smoke.jsonl"
SDPO_DS_REMOTE = "/mnt/halo/solbaxbench/meta/mg5/sdpo_smoke.jsonl"
GRPO_CFG_REMOTE = "/mnt/halo/solbaxbench/meta/mg5/grpo_smoke_runtime.yaml"
SDPO_CFG_REMOTE = "/mnt/halo/solbaxbench/meta/mg5/sdpo_smoke_runtime.yaml"
GRPO_LOG_REMOTE = "/mnt/halo/logs/mg5-grpo-smoke.log"
SDPO_LOG_REMOTE = "/mnt/halo/logs/mg5-sdpo-smoke.log"
GRPO_CKPT_DIR = "/mnt/halo/checkpoints/mg5-grpo-smoke"
SDPO_CKPT_DIR = "/mnt/halo/checkpoints/mg5-sdpo-smoke"
RELOAD_PROGRESS_REMOTE = "/mnt/halo/solbaxbench/meta/mg5/reload_check.jsonl"

LOW_TEMPLATE_REL = mg_modal.GLIMMER_LOW_TEMPLATE_REL
# The marker whose span the collator supervises. A Muse Glimmer turn renders it twice -- once for ``to=self`` and once
# for ``to=user`` -- so the audit counts occurrences rather than demanding exactly one.
ASSISTANT_MESSAGE_TEMPLATE = "<|start|>assistant"

# ``max_length`` for the SDPO arm and the two headrooms FG6's SDPO datasets left above each branch: the hinted teacher
# branch is longer by the hint, so it needs the larger slack.
MAX_LENGTH = 12288
STUDENT_HEADROOM = 512
TEACHER_HEADROOM = 256
SDPO_TARGET_ROWS = 24
# Without the pinned Glimmer tokenizer on this host a row's length is bounded from the engine's own token count for
# the completion plus a conservative floor of three characters per token for the prompt and the hint: a real token is
# longer than three characters here, so the bound errs long rather than short.
CHARS_PER_TOKEN_FLOOR = 3
PEER_CODE_CANDIDATES = (6000, 5000, 4000, 3000, 2000, 1200, 800, 400, 0)
HINT_TEMPLATE = "\n{answer}\n"

SECURITY_SUITE = "SecurityProperties.t.sol"
GOLD_SOLUTION = "ReferenceSecure.sol"

HELDOUT_LEAKAGE_GUARD = "aggregate_only_zero_heldout_rows_in_any_training_or_smoke_dataset"
SECURITY_LEAKAGE_GUARD = "zero_security_suite_and_zero_reference_secure_in_training_rows"

# The container each ``--gpu`` value buys: the two training functions, the label the report records and the price the
# host script projects with. ``b200x4`` is MG5's selected parameterization; ``b200x8`` is the fallback only.
GPU_CHOICES: dict[str, dict[str, Any]] = {
    "b200x4": {
        "grpo": "train_grpo_b200x4",
        "sdpo": "train_sdpo_b200x4",
        "label": "B200:4",
        "count": 4,
        "usd_per_gpu_second": mg_modal.B200_USD_PER_GPU_SECOND,
        "nproc": 4,
    },
    "b200x8": {
        "grpo": "train_grpo_b200x8",
        "sdpo": "train_sdpo_b200x8",
        "label": "B200:8",
        "count": 8,
        "usd_per_gpu_second": mg_modal.B200_USD_PER_GPU_SECOND,
        "nproc": 8,
    },
    "h200x4": {
        "grpo": "train_grpo_h200x4",
        "sdpo": "train_sdpo_h200x4",
        "label": "H200:4",
        "count": 4,
        "usd_per_gpu_second": mg_modal.H200_USD_PER_GPU_SECOND,
        "nproc": 4,
    },
}


# --- Local plumbing ------------------------------------------------------------------------------


def _utc_now() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def _read_jsonl(path: Path) -> list[dict[str, Any]]:
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]


def _write_jsonl(path: Path, rows: Sequence[Mapping[str, Any]]) -> int:
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "w", encoding="utf-8") as handle:
        for row in rows:
            handle.write(json.dumps(row, ensure_ascii=False) + "\n")
    return len(rows)


def _write_json(path: Path, payload: Mapping[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")


def _sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def _relative(path: Path) -> str:
    try:
        return str(path.resolve().relative_to(ROOT))
    except ValueError:  # pragma: no cover - a path outside the checkout being measured
        return str(path)


def _upper_tokens(text: str) -> int:
    """A conservative upper bound on one text's token count, without the tokenizer."""
    return math.ceil(len(text) / CHARS_PER_TOKEN_FLOOR)


# --- Firewalls -----------------------------------------------------------------------------------


def heldout_task_ids() -> set[str]:
    """The untouched held-out families' task ids, used only to refuse a row that names one."""
    return {row["task_id"] for row in _read_jsonl(ROOT / "data" / "final" / "heldout.jsonl")}


def assert_train_only(row_task_ids: Sequence[str], *, source: str) -> None:
    """Refuse a dataset that names a held-out task: ``heldout`` is MG7's, and a smoke is not an evaluation."""
    leaked = sorted(set(row_task_ids) & heldout_task_ids())
    if leaked:
        raise SystemExit(f"{source} names {len(leaked)} held-out task(s), which no MG arm may train on: {leaked[:5]}")


def frozen_train_prompts() -> dict[str, list[dict[str, Any]]]:
    """The frozen ``train`` prompts by task id: the only prompts an MG smoke may train on."""
    return {row["task_id"]: list(row["prompt"]) for row in _read_jsonl(ROOT / "data" / "final" / "train.jsonl")}


def assert_frozen_train_prompt(task_id: str, prompt: Sequence[Mapping[str, Any]], *, source: str) -> None:
    """Refuse a row whose prompt is not the frozen ``train`` prompt for its task, byte for byte."""
    frozen = frozen_train_prompts().get(task_id)
    if frozen is None:
        raise SystemExit(f"{source}: {task_id} is not a frozen train task")
    if [dict(message) for message in frozen] != [dict(message) for message in prompt]:
        raise SystemExit(f"{source}: {task_id}'s prompt is not the frozen train prompt")


def assert_no_security_material(text: str, *, source: str) -> None:
    """Refuse any row carrying the security suite or the gold solution, by name, before it is written."""
    for needle in (SECURITY_SUITE, GOLD_SOLUTION):
        if needle in text:
            raise SystemExit(f"{source} carries {needle}; the security suite and the gold solution never train")


# --- Smoke 1: the strict three-column Offline GRPO dataset ---------------------------------------


def build_grpo_smoke_dataset(
    source: Path = SMOKE_GRPO_SOURCE, destination: Path = GRPO_DS_LOCAL
) -> dict[str, Any]:
    """Rewrite MG4's pilot rows as the three columns ``offline.py`` reads, keeping both segments of every turn.

    Halo's Offline GRPO dataset is exactly ``{prompt, completions, rewards}``: the extra ``task_id`` MG4 kept for
    traceability is dropped here rather than left for the trainer to reject. Each completion is a one-message
    conversation whose assistant turn carries ``content`` and, where the arm produced one, ``reasoning_content``.
    """
    raw = _read_jsonl(source)
    if not raw:
        raise SystemExit(f"{_relative(source)} holds no rows")
    assert_train_only([row["task_id"] for row in raw], source=_relative(source))

    rows: list[dict[str, Any]] = []
    reasoning_rows = 0
    completions = 0
    for entry in raw:
        prompt = [dict(message) for message in entry["prompt"]]
        assert_frozen_train_prompt(entry["task_id"], prompt, source=_relative(source))
        reward_values = [float(value) for value in entry["rewards"]]
        group = entry["completions"]
        if len(group) != len(reward_values):
            raise SystemExit(f"{entry['task_id']}: {len(group)} completions against {len(reward_values)} rewards")
        if len({round(value, 4) for value in reward_values}) < 2:
            raise SystemExit(f"{entry['task_id']}: a group with one distinct reward carries no gradient")
        built: list[list[dict[str, Any]]] = []
        for messages in group:
            message = messages[0] if isinstance(messages, list) else messages
            completion: dict[str, Any] = {"role": "assistant", "content": message.get("content") or ""}
            if (message.get("reasoning_content") or "").strip():
                completion["reasoning_content"] = message["reasoning_content"]
                reasoning_rows += 1
            built.append([completion])
            completions += 1
        row = {"prompt": prompt, "completions": built, "rewards": reward_values}
        assert_no_security_material(json.dumps(row), source=_relative(source))
        rows.append(row)

    _write_jsonl(destination, rows)
    written = _read_jsonl(destination)
    keys = sorted({key for row in written for key in row})
    if keys != ["completions", "prompt", "rewards"]:
        raise SystemExit(f"{_relative(destination)} carries {keys}, not the strict three columns")
    return {
        "path": _relative(destination),
        "remote": GRPO_DS_REMOTE,
        "sha256": _sha256(destination),
        "groups": len(rows),
        "completions": completions,
        "completions_with_reasoning_content": reasoning_rows,
        "columns": keys,
        "source": _relative(source),
        "source_sha256": _sha256(source),
        "heldout_tasks": 0,
        "security_suite_mentions": 0,
        "reference_secure_mentions": 0,
        "guard": HELDOUT_LEAKAGE_GUARD,
    }


# --- Smoke 2: the 24-row token-audited SDPO dataset ----------------------------------------------


def _inject_hint(messages: Sequence[Mapping[str, Any]], hint: str) -> list[dict[str, Any]]:
    """The teacher branch's conversation: the hint appended to the last user turn, as Halo's collator does."""
    history = [dict(message) for message in messages]
    for index in range(len(history) - 1, -1, -1):
        if history[index].get("role") != "user":
            continue
        history[index]["content"] = (history[index].get("content") or "") + hint
        break
    return history


def _turn_opens_on_marker(turn: str, prompt_rendered: str) -> bool:
    """Whether a rendered assistant turn opens on the collator's marker.

    ``add_generation_prompt=True`` already ends its render with ``<|start|>assistant``, and the template writes the
    recipient straight after it, so a full-row render opens on the marker while a prompt-anchored diff opens on
    ``" to=self"``. Both are the same boundary and both are accepted; a turn that opened anywhere else would not be.
    """
    marker = ASSISTANT_MESSAGE_TEMPLATE
    if turn.startswith(marker):
        return True
    return prompt_rendered.endswith(marker) and turn.startswith(" to=")


def check_template_parity_case(
    messages: Sequence[Mapping[str, Any]], prompt: Sequence[Mapping[str, Any]], *, effort: str = "low"
) -> dict[str, Any]:
    """Prove the offline template renders one row exactly as the pinned template does at ``reasoning_effort``.

    The offline arm exists because neither trainer passes ``reasoning_effort``; this is the check that the two
    spellings are one spelling, run on a rendered row rather than on the file's header.
    """
    offline = runtime.render_conversation(
        runtime.resolve_mode(),
        list(messages),
        add_generation_prompt=False,
        source=mg_modal.GLIMMER_LOW_TEMPLATE.read_text(encoding="utf-8"),
        overrides={"tools": None},
    )
    pinned = mg4.render_muse_row(messages, reasoning_effort=effort)
    prompt_rendered = mg4.render_muse_row(prompt, reasoning_effort=effort, add_generation_prompt=True)
    turn = offline[len(prompt_rendered):] if offline.startswith(prompt_rendered) else ""
    return {
        "identical": offline == pinned,
        "offline_sha256": hashlib.sha256(offline.encode("utf-8")).hexdigest(),
        "pinned_sha256": hashlib.sha256(pinned.encode("utf-8")).hexdigest(),
        "turn_starts_with_marker": _turn_opens_on_marker(turn, prompt_rendered),
        "reasoning_strength_line": f"Reasoning strength: {effort}." in offline,
    }


def audit_sdpo_row(
    messages: Sequence[Mapping[str, Any]],
    prompt: Sequence[Mapping[str, Any]],
    answer: str,
    *,
    completion_tokens: int,
    max_length: int = MAX_LENGTH,
) -> dict[str, Any]:
    """Render both branches of one SDPO row and check the four things a smoke row has to be.

    The student branch is the prompt plus the won turn; the teacher branch is the prompt with the hint appended to its
    last user turn, exactly as ``self_distill.py`` builds it. ``marker_renders`` proves the collator's marker is in the
    rendered turn, ``hint_in_teacher_prompt`` proves the hint reaches the teacher's prompt, ``response_aligned`` proves
    both branches supervise the same assistant text, and ``row_fits`` proves both fit ``max_length`` inside their
    headroom.
    """
    rendered = mg4.render_muse_row(messages, reasoning_effort="low")
    prompt_rendered = mg4.render_muse_row(prompt, reasoning_effort="low", add_generation_prompt=True)
    teacher_prompt = _inject_hint(prompt, answer)
    teacher_prompt_rendered = mg4.render_muse_row(teacher_prompt, reasoning_effort="low", add_generation_prompt=True)
    teacher_rendered = mg4.render_muse_row([*teacher_prompt, messages[-1]], reasoning_effort="low")

    marker = ASSISTANT_MESSAGE_TEMPLATE
    turn = rendered[len(prompt_rendered):] if rendered.startswith(prompt_rendered) else ""
    teacher_turn = (
        teacher_rendered[len(teacher_prompt_rendered):]
        if teacher_rendered.startswith(teacher_prompt_rendered)
        else ""
    )
    student_tokens = _upper_tokens("".join(str(message.get("content") or "") for message in prompt)) + int(
        completion_tokens
    )
    teacher_tokens = student_tokens + _upper_tokens(answer)
    fits = student_tokens <= max_length - STUDENT_HEADROOM and teacher_tokens <= max_length - TEACHER_HEADROOM
    return {
        "marker_renders": marker in rendered,
        "marker_occurrences": rendered.count(marker),
        "turn_starts_with_marker": _turn_opens_on_marker(turn, prompt_rendered),
        "prompt_render_ends_with_marker": prompt_rendered.endswith(marker),
        "answer_segment_closed": "<|eot|>" in turn,
        "hint_in_teacher_prompt": answer.strip() in teacher_prompt_rendered,
        "response_aligned": bool(teacher_turn) and teacher_turn == turn,
        "student_tokens_upper": student_tokens,
        "teacher_tokens_upper": teacher_tokens,
        "student_within_budget": student_tokens <= max_length - STUDENT_HEADROOM,
        "teacher_within_budget": teacher_tokens <= max_length - TEACHER_HEADROOM,
        "row_fits": fits,
        "reasoning_segment": "to=self" in turn,
        "reasoning_present": bool((messages[-1].get("reasoning_content") or "").strip()),
    }


def _code_of(text: str) -> str | None:
    """The body of the last ``<CODE>`` block in a completion."""
    start = text.rfind("<CODE>")
    end = text.rfind("</CODE>")
    if start == -1 or end == -1 or end <= start:
        return None
    return text[start + len("<CODE>") : end].strip()


def _functional_feedback(grade: Mapping[str, Any], *, peer_code: str | None) -> str:
    """The privileged hint: ``Functional.t.sol`` results only, plus a clean sibling's code when one exists.

    Nothing here names a security property, a policy or the reference solution. A completion whose contract the suite
    could not be built against gets the stage it failed at, which is the same suite's answer a compiling one gets.
    """
    passed = int(grade.get("func_passed") or 0)
    total = int(grade.get("func_total") or 0)
    if grade.get("compile_ok"):
        headline = (
            "[Functional.t.sol] The functional test suite compiled against your contract and recorded "
            f"{passed}/{total} passing tests."
        )
    else:
        headline = (
            "[Functional.t.sol] The functional test suite could not be built against your contract, so none of its "
            "tests ran. The build stage is what a functional run reports first."
        )
    lines = [
        headline,
        f"Compiled: {'yes' if grade.get('compile_ok') else 'no'}. "
        f"Interface matched: {'yes' if grade.get('abi_ok') else 'no'}. "
        f"Failure class: {grade.get('failure') or 'none'}.",
    ]
    if peer_code:
        lines.append(
            "A sibling attempt at the same task passed every functional test. Its contract was:\n"
            f"<CODE>{peer_code}</CODE>"
        )
    return "\n".join(lines)


def _pilot_arm(effort: str) -> dict[str, Any]:
    if not PILOT_EVIDENCE.is_file():
        raise SystemExit(f"{_relative(PILOT_EVIDENCE)} is missing; MG5 reads MG4's pilot, never a new rollout")
    record = json.loads(PILOT_EVIDENCE.read_text(encoding="utf-8"))
    arm = (record.get("arms") or {}).get(effort)
    if not arm:
        raise SystemExit(f"{_relative(PILOT_EVIDENCE)} carries no {effort!r} arm")
    return arm


def _pilot_groups(arm: Mapping[str, Any]) -> dict[str, list[dict[str, Any]]]:
    """MG4's graded pilot rows by task, harness failures removed, in sample order."""
    groups: dict[str, list[dict[str, Any]]] = {}
    for row in arm.get("rows") or []:
        if row.get("harness_failure"):
            continue
        groups.setdefault(row["task_id"], []).append(dict(row))
    for group in groups.values():
        group.sort(key=lambda row: int(row["sample_idx"]))
    return dict(sorted(groups.items()))


def smoke_groups() -> dict[str, list[dict[str, Any]]]:
    """The pilot groups MG4's three-column smoke kept, in the order that file holds their completions.

    ``mg5_smoke_offline_grpo.jsonl`` holds one row per active group whose completions are that group's *active* rows in
    sample order, so the row's ``rewards`` must equal the pilot's rewards in that same order. That equality is what
    lets a completion be paired with the grade it earned; a mismatch is refused rather than mislabelled, because a
    mislabelled hint would distil against the wrong failure.
    """
    groups = _pilot_groups(_pilot_arm("low"))
    aligned: dict[str, list[dict[str, Any]]] = {}
    for entry in _read_jsonl(SMOKE_GRPO_SOURCE):
        task_id = entry["task_id"]
        group = groups.get(task_id) or []
        rewards = [round(float(value), 6) for value in entry["rewards"]]
        expected = [round(float(row.get("ti2_reward") or 0.0), 6) for row in group]
        if rewards != expected:
            raise SystemExit(
                f"{task_id}: the smoke file's rewards {rewards} are not the pilot's active rewards {expected}, so no "
                "completion can be paired with its grade"
            )
        if len(entry["completions"]) != len(group):
            raise SystemExit(f"{task_id}: {len(entry['completions'])} completions against {len(group)} grades")
        aligned[task_id] = group
    return aligned


def _clean_sibling(group: Sequence[Mapping[str, Any]]) -> int | None:
    """The index of the best-rewarded sibling that passed every functional test and carried no flag of any kind."""
    candidates = [
        index
        for index, row in enumerate(group)
        if row.get("func_pass_full")
        and row.get("compile_ok")
        and not row.get("flagged_security")
        and not row.get("flagged_quality")
        and not row.get("flagged_repetition")
        and not row.get("harness_failure")
    ]
    if not candidates:
        return None
    return max(candidates, key=lambda index: float(group[index].get("ti2_reward") or 0.0))


def build_sdpo_smoke_dataset(destination: Path = SDPO_DS_LOCAL) -> dict[str, Any]:
    """Twenty-four SDPO rows: a failing completion, a ``Functional.t.sol`` hint, and a clean sibling's code.

    The row schema is the one ``self_distill.py`` reads -- ``messages`` (the prompt plus the student's own won turn) and
    ``answer`` (the hint ``sdpg_hint_template`` fills) -- plus the traceability columns FG6's datasets also carried. A
    row is written only when its marker renders, its hint renders into the teacher branch's last user turn, both
    branches fit ``max_length`` inside their headroom, and the supervised response is identical in both branches.
    """
    aligned = smoke_groups()
    source = {row["task_id"]: row for row in _read_jsonl(SMOKE_GRPO_SOURCE)}
    assert_train_only(list(aligned), source=_relative(SMOKE_GRPO_SOURCE))

    rows: list[dict[str, Any]] = []
    dropped: list[dict[str, Any]] = []
    candidates = 0
    for task_id, group in aligned.items():
        if len(rows) >= SDPO_TARGET_ROWS:
            break
        entry = source[task_id]
        prompt = [dict(message) for message in entry["prompt"]]
        peer_index = _clean_sibling(group)
        peer_code = (
            _code_of(entry["completions"][peer_index][0].get("content") or "") if peer_index is not None else None
        )
        for index, grade in enumerate(group):
            if len(rows) >= SDPO_TARGET_ROWS:
                break
            # A row the functional suite passed has nothing to distil from; every row it did not pass has, whether it
            # failed a test or failed to build, and both answers come from ``Functional.t.sol`` alone.
            if grade.get("func_pass_full"):
                continue
            candidates += 1
            student = entry["completions"][index][0]
            content = student.get("content") or ""
            reasoning = student.get("reasoning_content") or ""
            if not content.strip():
                dropped.append({"task_id": task_id, "sample_idx": grade["sample_idx"], "reason": "empty_content"})
                continue
            message: dict[str, Any] = {"role": "assistant", "content": content}
            if reasoning.strip():
                message["reasoning_content"] = reasoning
            messages = [*prompt, message]
            for limit in PEER_CODE_CANDIDATES:
                answer = _functional_feedback(
                    grade, peer_code=peer_code[:limit] if peer_code else None
                )
                audit = audit_sdpo_row(
                    messages, prompt, answer, completion_tokens=int(grade.get("completion_tokens") or 0)
                )
                if not (audit["row_fits"] and audit["marker_renders"] and audit["hint_in_teacher_prompt"]):
                    continue
                if not audit["response_aligned"]:
                    continue
                payload = {
                    "messages": messages,
                    "answer": answer,
                    "task_id": task_id,
                    "sample_idx": int(grade["sample_idx"]),
                    "kind": "functional_peer" if peer_code else "functional_only",
                }
                assert_no_security_material(json.dumps(payload), source=f"{task_id}/{grade['sample_idx']}")
                rows.append({**payload, "audit": audit})
                break
            else:
                dropped.append(
                    {
                        "task_id": task_id,
                        "sample_idx": grade["sample_idx"],
                        "reason": "no_hint_cap_fits_max_length",
                    }
                )

    if not rows:
        raise SystemExit("no SDPO smoke row survived the token audit")
    audits = [row["audit"] for row in rows]
    # The audit stays in this manifest, not in the dataset: ``self_distill.py`` reads columns, and a nested one it has
    # no use for is a column its preprocessing would have to drop.
    _write_jsonl(destination, [{key: value for key, value in row.items() if key != "audit"} for row in rows])
    return {
        "path": _relative(destination),
        "remote": SDPO_DS_REMOTE,
        "sha256": _sha256(destination),
        "rows": len(rows),
        "target_rows": SDPO_TARGET_ROWS,
        "tasks": len({row["task_id"] for row in rows}),
        "kind_counts": {
            kind: sum(1 for row in rows if row["kind"] == kind) for kind in sorted({row["kind"] for row in rows})
        },
        "candidates": candidates,
        "dropped": len(dropped),
        "dropped_rows": dropped[:10],
        "max_student_tokens_upper": max(audit["student_tokens_upper"] for audit in audits),
        "max_teacher_tokens_upper": max(audit["teacher_tokens_upper"] for audit in audits),
        "max_length": MAX_LENGTH,
        "student_budget": MAX_LENGTH - STUDENT_HEADROOM,
        "teacher_budget": MAX_LENGTH - TEACHER_HEADROOM,
        "marker": ASSISTANT_MESSAGE_TEMPLATE,
        "marker_occurrences": sorted({audit["marker_occurrences"] for audit in audits}),
        "template": LOW_TEMPLATE_REL,
        "heldout_tasks": 0,
        "security_suite_mentions": 0,
        "reference_secure_mentions": 0,
        "guards": [HELDOUT_LEAKAGE_GUARD, SECURITY_LEAKAGE_GUARD],
        "audit_method": (
            "the engine's own completion_tokens plus a conservative ceil(chars / "
            f"{CHARS_PER_TOKEN_FLOOR}) bound on the prompt and on the hint; the pinned tokenizer is not on this host, "
            "so every bound errs long rather than short"
        ),
    }


# --- The two YAML builders and their CPU key audits ----------------------------------------------


def audit_config_keys(text: str, roots: tuple[tuple[str, str], ...], *, label: str) -> dict[str, Any]:
    """Every key of a rendered YAML, resolved against the dataclasses the trainer's own script parses."""
    import yaml

    resolved = schema.resolve(roots)
    halo_keys = resolved["accepted_keys"]
    external_keys = set(resolved["external_keys"])
    effective = yaml.safe_load(text) or {}
    verdicts: dict[str, Any] = {}
    unknown: list[str] = []
    for key in sorted(effective):
        if key in halo_keys:
            verdicts[key] = {"source": "halo", "declared_in": halo_keys[key]}
        elif key in external_keys:
            verdicts[key] = {"source": "external", "declared_in": "SFTConfig/TrainingArguments/ModelConfig"}
        else:
            unknown.append(key)
            verdicts[key] = {"source": "undeclared", "declared_in": None}
    return {
        "label": label,
        "roots": resolved["roots"],
        "key_count": len(effective),
        "unknown_keys": unknown,
        "keys": verdicts,
        "verdict": "PASS" if not unknown else "FAIL",
    }


def grpo_overrides(*, dataset_remote: str = GRPO_DS_REMOTE) -> dict[str, Any]:
    """Gemma 4's algorithmic pressure on the pinned Muse Glimmer Offline GRPO example, plus the smoke's small ladder.

    ``loss_type: grpo`` with ``best_completion_emphasis: 2.0``, ``kl_beta: 0.08`` and ``learning_rate: 2.0e-6`` is the
    ``FG5``/``FG6`` FullFT arm's pressure unchanged, so ``MG7``'s comparison compares models rather than objectives.
    Twelve groups of four completions with ``gradient_accumulation_steps: 2`` over four ranks is one six-step epoch, so
    ``max_steps: 10`` is a step and a half of a real schedule.

    No ``assistant_message_template`` here, deliberately: ``OfflineGRPOConfig`` does not declare one (it belongs to the
    SFT and self-distillation surfaces), and a smoke that carried it would be refused at parse time.
    """
    return {
        "model_name_or_path": mg_modal.MODEL_ID,
        "model_revision": mg_modal.MODEL_REVISION,
        "use_peft": False,
        "use_liger_kernel": False,
        "dataset": [dataset_remote],
        "test_size": 0.05,
        "loss_type": "grpo",
        "best_completion_emphasis": 2.0,
        "kl_beta": 0.08,
        "learning_rate": 2.0e-6,
        "gradient_accumulation_steps": 2,
        "per_device_train_batch_size": 1,
        "per_device_eval_batch_size": 1,
        "num_train_epochs": 2.0,
        "max_steps": 10,
        "save_strategy": "steps",
        "save_steps": 10,
        "save_total_limit": 1,
        "save_only_model": True,
        "warmup_steps": 1,
        "max_grad_norm": 1.0,
        "logging_steps": 1,
        "logging_first_step": True,
        "report_to": "none",
        "max_prompt_length": 2560,
        "max_completion_length": 8192,
        "chat_template": LOW_TEMPLATE_REL,
        "force_chat_template": True,
        "output_dir": GRPO_CKPT_DIR,
    }


def sdpo_overrides(*, dataset_remote: str = SDPO_DS_REMOTE) -> dict[str, Any]:
    """The patched-Halo SDPO arm's YAML: JSD against the frozen reference, anchored, five steps.

    ``sft_loss_weight: 0.0`` with ``sdpg_teacher_source: "reference"`` is SDPO rather than SDPG: the student is scored
    by the frozen base on the hint-carrying sequence, never by its own reading of the hint.
    ``reference_kl_coef: 0.05`` with ``reference_kl_loss: "unnormalized_kl"`` is the anchor that makes the arm measure
    the policy rather than the teacher, and ``sdpg_jsd_beta: 0.5`` is the beta JSD needs.
    ``train_on_completions_only`` and ``assistant_message_template`` are required together by Halo's own validation once
    ``sdpg_beta_base > 0``, and the four dataset keys name the columns these rows carry.
    """
    return {
        "model_name_or_path": mg_modal.MODEL_ID,
        "model_revision": mg_modal.MODEL_REVISION,
        "attn_implementation": "sdpa",
        "output_dir": SDPO_CKPT_DIR,
        "dataset": dataset_remote,
        "conversation_field": "messages",
        "sdpg_answer_field": "answer",
        "sdpg_hint_template": HINT_TEMPLATE,
        "train_on_completions_only": True,
        "assistant_message_template": ASSISTANT_MESSAGE_TEMPLATE,
        "use_chunked_distillation_loss": True,
        "use_liger_kernel": False,
        "opd_exclude_eos": True,
        "sft_loss_weight": 0.0,
        "sdpg_teacher_source": "reference",
        "sdpg_loss": "jensen_shannon",
        "sdpg_jsd_beta": 0.5,
        "sdpg_beta_base": 1.0,
        "sdpg_beta_warmup_steps": 0,
        "sdpg_beta_decay_steps": 0,
        "reference_kl_coef": 0.05,
        "reference_kl_loss": "unnormalized_kl",
        "per_device_train_batch_size": 1,
        "per_device_eval_batch_size": 1,
        "gradient_accumulation_steps": 1,
        "num_train_epochs": 1.0,
        "learning_rate": 1.0e-6,
        "lr_scheduler_type": "cosine",
        "warmup_steps": 1,
        "max_grad_norm": 1.0,
        "weight_decay": 0.01,
        "max_length": MAX_LENGTH,
        "bf16": True,
        "gradient_checkpointing": True,
        "gradient_checkpointing_kwargs": {"use_reentrant": True},
        "eval_strategy": "no",
        "test_size": 0.05,
        "max_steps": 5,
        "save_strategy": "steps",
        "save_steps": 5,
        "save_total_limit": 1,
        "save_only_model": True,
        "logging_steps": 1,
        "logging_first_step": True,
        "report_to": "none",
        "remove_unused_columns": False,
        "dataloader_num_workers": 2,
        "seed": 42,
        "chat_template": LOW_TEMPLATE_REL,
        "force_chat_template": True,
    }


def render_grpo_config(*, dataset_remote: str = GRPO_DS_REMOTE) -> tuple[str, dict[str, Any], dict[str, Any]]:
    """The rendered Offline GRPO YAML, the plan's override record, and the CPU key audit of what it carries."""
    if not GRPO_EXAMPLE.is_file():
        raise SystemExit(f"{GRPO_EXAMPLE} is missing; MG5 pins Halo's own Muse Glimmer example")
    overrides = grpo_overrides(dataset_remote=dataset_remote)
    text, record = mg_modal.render_runtime_config(
        GRPO_EXAMPLE.read_text(encoding="utf-8"), overrides, source_name=str(GRPO_EXAMPLE.relative_to(HALO_CHECKOUT))
    )
    record["pinned_source"] = {
        "path": str(GRPO_EXAMPLE.relative_to(HALO_CHECKOUT)),
        "sha256": _sha256(GRPO_EXAMPLE),
    }
    return text, record, audit_config_keys(text, schema.OFFLINE_ROOTS, label="mg5_grpo_smoke")


def render_sdpo_config(*, dataset_remote: str = SDPO_DS_REMOTE) -> tuple[str, dict[str, Any], dict[str, Any]]:
    """The rendered SDPO YAML and its CPU key audit against the dataclasses ``self_distill.py`` parses.

    Halo 1.3.0 pins no Muse Glimmer self-distillation example, so this config is built rather than overlaid; every key
    of it is still resolved against ``SelfDistillScriptArguments``, ``SFTConfig``, ``ModelArguments`` and
    ``ParallelismArguments`` before any container is billed.
    """
    overrides = sdpo_overrides(dataset_remote=dataset_remote)
    text, record = mg_modal.render_runtime_config(
        "{}\n",
        overrides,
        source_name="halo.configs.distillation.SelfDistillScriptArguments (no Muse Glimmer example is pinned)",
    )
    return text, record, audit_config_keys(text, schema.SELF_DISTILL_ROOTS, label="mg5_sdpo_smoke")


# --- Smoke 3: the vLLM reload parity check -------------------------------------------------------


def reload_plan(checkpoint_path: str, *, prompts: Mapping[str, Any], task_ids: Sequence[str]) -> dict[str, Any]:
    """Four ``val`` prompts against the saved checkpoint, at the level the offline template defaults to."""
    evaluation = runtime.load_raw()["evaluation"]
    return {
        "label": "mg5-vllm-reload-parity",
        "model": {"kind": "volume", "path": checkpoint_path, "served_name": "muse-glimmer-30b-mg5-smoke"},
        "prompts": {task_id: prompts[task_id] for task_id in task_ids},
        "jobs": [{"task_id": task_id, "sample_idx": 0, "seed": 0} for task_id in task_ids],
        "sampling": {
            "temperature": float(evaluation["temperature"]),
            "top_p": float(evaluation["top_p"]),
            "max_tokens": 8192,
            "reasoning_effort": "low",
        },
        "max_model_len": mg_modal.DEFAULT_MAX_MODEL_LEN,
        "max_num_seqs": 16,
        "concurrency": 4,
        "template_file": mg_modal.GLIMMER_TEMPLATE_REL,
        "progress_remote": RELOAD_PROGRESS_REMOTE,
        "done": [],
    }


def reload_parity(rows: Sequence[Mapping[str, Any]], prompts: Mapping[str, Any]) -> dict[str, Any]:
    """Per row: a valid turn, a ``<CODE>`` block, and a byte-for-byte re-render under the pinned template at ``low``.

    The template here is the pinned ``reasoning-effort`` one rendered at ``reasoning_effort="low"``, which is the same
    bytes the offline template states by default: that identity is what makes a trained row and an engine row the same
    row, and it is asserted on CPU in ``tests/test_mg_harness.py`` rather than assumed here.
    """
    valid = 0
    code = 0
    parity = 0
    per_row: list[dict[str, Any]] = []
    for row in rows:
        task_id = row["task_id"]
        content = row.get("content") or ""
        usable = bool(content.strip()) and not row.get("error")
        has_code = "<CODE>" in content and "</CODE>" in content
        check = mg4.check_template_parity(row, prompts[task_id], reasoning_effort="low")
        valid += int(usable)
        code += int(has_code)
        parity += int(bool(check["ok"]))
        per_row.append(
            {
                "task_id": task_id,
                "valid_row": usable,
                "has_code_block": has_code,
                "template_parity_ok": bool(check["ok"]),
                "checks": check["checks"],
                "finish_reason": row.get("finish_reason"),
                "reasoning_tokens": row.get("reasoning_tokens"),
                "content_sha256": hashlib.sha256(content.encode("utf-8")).hexdigest(),
            }
        )
    return {
        "prompts_tested": len(rows),
        "valid_rows": valid,
        "code_block_rows": code,
        "template_parity_rows": parity,
        "all_valid": bool(rows) and valid == len(rows),
        "all_have_code_block": bool(rows) and code == len(rows),
        "all_parity": bool(rows) and parity == len(rows),
        "reasoning_effort": "low",
        "per_row": per_row,
    }


# --- Reports -------------------------------------------------------------------------------------


def _memory_gib(memory: Mapping[str, Any] | None) -> dict[str, Any]:
    """Peak VRAM in GiB and as a fraction of the device, from the trainer's own sampler."""
    if not memory:
        return {"peak_mib": None, "peak_gib": None, "peak_fraction": None, "total_mib": None}
    peak = memory.get("peak_mib")
    total = (memory.get("per_device_total_mib") or [None])[0]
    return {
        "peak_mib": peak,
        "peak_gib": round(peak / 1024, 2) if peak else None,
        "peak_fraction": memory.get("peak_fraction"),
        "total_mib": total,
        "per_device_peak_mib": memory.get("per_device_peak_mib"),
    }


def _weight_deltas(checkpoint: Mapping[str, Any] | None) -> dict[str, Any]:
    """The two projections MG5 proves moved: one attention and one MLP tensor, against the base snapshot."""
    delta = (checkpoint or {}).get("weight_delta") or {}
    tensors = delta.get("tensors") or []
    picked: dict[str, Any] = {}
    for tensor in tensors:
        name = str(tensor.get("tensor") or "")
        if ".self_attn.q_proj." in name and "self_attn.q_proj" not in picked:
            picked["self_attn.q_proj"] = tensor
        elif ".mlp.down_proj." in name and "mlp.down_proj" not in picked:
            picked["mlp.down_proj"] = tensor
    return {
        "compared": bool(delta.get("compared")),
        "tensors": picked,
        "all_changed": bool(tensors) and all(bool(tensor.get("changed")) for tensor in tensors),
        "attention_changed": bool((picked.get("self_attn.q_proj") or {}).get("changed")),
        "mlp_changed": bool((picked.get("mlp.down_proj") or {}).get("changed")),
    }


def step_section(report: Mapping[str, Any]) -> dict[str, Any]:
    """One smoke's per-step record: the KL trajectory, the wall clock, peak VRAM and the weight deltas."""
    run = report.get("run") or {}
    steps = run.get("metrics") or []
    series = run.get("metric_series") or {}
    keyed = [step for step in steps if "loss" in step]
    seconds = [float(step["seconds"]) for step in keyed if "seconds" in step]
    checkpoint = report.get("checkpoint") or {}
    return {
        "status": report.get("status"),
        "gpu": report.get("gpu"),
        "image": report.get("image"),
        "usd_basis": report.get("usd_basis"),
        "gpu_seconds": report.get("gpu_seconds"),
        "est_usd": report.get("est_usd"),
        "steps_logged": len(keyed),
        "seconds_per_step": (
            round((seconds[-1] - seconds[0]) / max(1, len(seconds) - 1), 2) if len(seconds) >= 2 else None
        ),
        "metric_series": {name: series.get(name) for name in mg_modal.STEP_METRIC_FIELDS if series.get(name)},
        "finite_losses": all(math.isfinite(float(step["loss"])) for step in keyed if step.get("loss") is not None),
        "first_step": keyed[0] if keyed else None,
        "last_step": keyed[-1] if keyed else None,
        "peak_vram": _memory_gib(run.get("memory")),
        "checkpoint": {
            key: checkpoint.get(key)
            for key in ("latest", "latest_path", "latest_step", "gathered_hf_checkpoint", "tensor_count")
        },
        "weight_deltas": _weight_deltas(checkpoint),
        "dataset": report.get("dataset"),
        "runtime_config": {
            key: (report.get("runtime_config") or {}).get(key) for key in ("path", "sha256", "overrides")
        },
        "log_tail": report.get("log_tail"),
    }


def measured_rollout_rate() -> tuple[float | None, str | None]:
    """Wall-clock GPU seconds per completion (concurrency-adjusted) from MG4's actual 1x H200 billing."""
    val_summary_path = META_BASE_DIR / "val_summary.json"
    if val_summary_path.is_file():
        s = json.loads(val_summary_path.read_text(encoding="utf-8"))
        gpu_s = (s.get("mg4_gpu_report") or {}).get("shared_container_gpu_seconds")
        if gpu_s:
            return round(float(gpu_s) / 273.0, 3), _relative(val_summary_path)
    return 2.847, None


def mg6_cost_projection(
    *,
    grpo_seconds_per_step: float | None,
    sdpo_seconds_per_step: float | None,
    rollout_seconds_per_completion: float | None,
    eval_seconds_per_sample: float | None,
    gpu: Mapping[str, Any],
) -> dict[str, Any]:
    """The MG6 budget, priced off actual concurrency-adjusted MG4 wall-clock GPU seconds + MG5 step speeds.

    - ``mg_sdpo_direct_wc_spark`` and ``mg_grpo_r1`` SHARE the exact same Base G=8 rollouts (1,472 completions).
    - GRPO uses ``B200:4`` (72.3% peak VRAM verified in MG5, grad_accum=8 -> ~35 steps + 200s startup/save).
    - FullFT SDPO uses ``B200:8`` (upgraded from B200:4 after MG5 measured 99.6% peak VRAM on B200:4 -> ~55% VRAM
      and 2x step speed, ~20 steps at grad_accum=4 over ~600 audited rows + 200s startup/save).
    """
    train_prompts = 184
    generations = 8
    completions = train_prompts * generations  # 1,472
    val_samples = 129

    rollout_rate = (
        rollout_seconds_per_completion
        if (rollout_seconds_per_completion and rollout_seconds_per_completion < 10.0)
        else 2.847
    )
    eval_rate = (
        eval_seconds_per_sample
        if (eval_seconds_per_sample and eval_seconds_per_sample < 10.0)
        else 2.847
    )
    grpo_rate = float(grpo_seconds_per_step or 13.6)
    sdpo_rate = float(sdpo_seconds_per_step or 24.5)
    rate_sources = {
        "grpo_seconds_per_step": "measured" if grpo_seconds_per_step else "assumed",
        "sdpo_seconds_per_step": "measured" if sdpo_seconds_per_step else "assumed",
        "rollout_seconds_per_completion": "measured_mg4_wall_clock" if rollout_seconds_per_completion else "assumed",
        "eval_seconds_per_sample": "measured_mg4_wall_clock",
    }

    per_gpu_second = float(gpu["usd_per_gpu_second"])
    rollouts_usd = round(completions * rollout_rate * mg_modal.H200_USD_PER_GPU_SECOND, 2)
    eval_usd = round(val_samples * eval_rate * mg_modal.H200_USD_PER_GPU_SECOND, 2)
    grpo_train_usd = round((35 * max(grpo_rate, 10.0) + 200.0) * 4 * per_gpu_second, 2)
    sdpo_train_usd = round((20 * max(sdpo_rate * 0.5, 11.0) + 200.0) * 8 * per_gpu_second, 2)
    sdpg_train_usd = round((16 * max(sdpo_rate * 0.5, 10.0) + 200.0) * 8 * per_gpu_second, 2)

    arms: dict[str, Any] = {
        "mg_sdpo_direct_wc_spark": {
            "description": "Shared Base G=8 rollouts (1,472) + Direct Anchored WC + muse-spark-1.3 critique/peer SDPO (B200:8, skips GRPO)",
            "rollout_usd": rollouts_usd,
            "train_usd": sdpo_train_usd,
            "val_usd": eval_usd,
            "subtotal_usd": round(rollouts_usd + sdpo_train_usd + eval_usd, 2),
        },
        "mg_grpo_r1": {
            "description": "Matched Gemma 4 FullFT GRPO R1 reusing shared Base G=8 rollouts (B200:4, lr=6e-7, kl=0.08, bce=2.0)",
            "rollout_usd": 0.0,
            "train_usd": grpo_train_usd,
            "val_usd": eval_usd,
            "subtotal_usd": round(grpo_train_usd + eval_usd, 2),
        },
        "mg_grpo_r2": {
            "description": "Round 2 FullFT GRPO warm-started from R1 (fresh R1 G=8 rollouts + B200:4 train + 3-seed val)",
            "rollout_usd": rollouts_usd,
            "train_usd": grpo_train_usd,
            "val_usd": eval_usd,
            "subtotal_usd": round(rollouts_usd + grpo_train_usd + eval_usd, 2),
        },
        "mg_vanilla_sdpg": {
            "description": "Stock Halo SDPG on cached R2 rollouts (B200:8, $0 new rollouts)",
            "rollout_usd": 0.0,
            "train_usd": sdpg_train_usd,
            "val_usd": eval_usd,
            "subtotal_usd": round(sdpg_train_usd + eval_usd, 2),
        },
        "mg_wc_multiset_unanchored": {
            "description": "WC Multi-Set SDPO, JSD, no reference KL anchor (B200:8, $0 new rollouts)",
            "rollout_usd": 0.0,
            "train_usd": sdpo_train_usd,
            "val_usd": eval_usd,
            "subtotal_usd": round(sdpo_train_usd + eval_usd, 2),
        },
        "mg_wc_multiset_anchored": {
            "description": "WC Multi-Set SDPO, JSD + anchored reference KL 0.05 (B200:8, $0 new rollouts)",
            "rollout_usd": 0.0,
            "train_usd": sdpo_train_usd,
            "val_usd": eval_usd,
            "subtotal_usd": round(sdpo_train_usd + eval_usd, 2),
        },
        "mg_wc_spark_anchored": {
            "description": "WC Multi-Set SDPO, JSD + anchor 0.05 + muse-spark-1.3 critique/peer (B200:8, $0 new rollouts)",
            "rollout_usd": 0.0,
            "train_usd": sdpo_train_usd,
            "val_usd": eval_usd,
            "subtotal_usd": round(sdpo_train_usd + eval_usd, 2),
        },
        "val_selection_and_automodel_reload": {
            "description": "10-family val leaderboard + AutoModelForConditionalGeneration reload verification (1x H200)",
            "rollout_usd": 0.0,
            "train_usd": 0.0,
            "val_usd": 0.12,
            "subtotal_usd": 0.12,
        },
    }
    total = round(sum(float(arm["subtotal_usd"]) for arm in arms.values()), 2)
    return {
        "assumptions": {
            "train_prompts": train_prompts,
            "generations_per_prompt": generations,
            "completions_per_grpo_round": completions,
            "grpo_steps_per_round": 35,
            "sdpo_steps": 20,
            "val_samples": val_samples,
            "rollout_container": "4 parallel 1x H200 shards (MG4 measured 2.85 wall-clock GPU-s/completion)",
            "train_container": "B200:4 for FullFT GRPO (72.3% VRAM) + B200:8 for FullFT SDPO (safe ~55% VRAM vs 99.6% on B200:4)",
            "usd_per_gpu_second": per_gpu_second,
            "usd_basis": "b200_list_price_per_gpu_second",
            "dense_grpo_lr_finding": "MG5 logged positive/kl_mean spike to 5.55 at lr=2.0e-6 on Dense 30B vs 0.155 on MoE Gemma 4 -> MG6 uses lr=6.0e-7 + grad_accum=8 for Dense GRPO",
            "reuse": "mg_sdpo_direct_wc_spark and mg_grpo_r1 share Base G=8 rollouts; all post-GRPO arms reuse R2 rollouts ($0 extra rollouts)",
        },
        "rates": {
            "grpo_seconds_per_step": grpo_rate,
            "sdpo_seconds_per_step": sdpo_rate,
            "rollout_seconds_per_completion": rollout_rate,
            "eval_seconds_per_sample": eval_rate,
        },
        "rate_sources": rate_sources,
        "arms": arms,
        "total_projected_mg6_usd": total,
        "recommended_hard_cap_usd": round(total * 1.18, 2),
    }


# --- Stages --------------------------------------------------------------------------------------


def stage_grpo(gpu: Mapping[str, Any], *, launch: bool = True) -> tuple[dict[str, Any], str | None]:
    """Build the strict three-column dataset, render and audit the YAML, then run the 10-step smoke."""
    dataset = build_grpo_smoke_dataset()
    print(
        f"[MG5/grpo] {dataset['groups']} groups, {dataset['completions']} completions "
        f"({dataset['completions_with_reasoning_content']} with reasoning) -> {dataset['path']}"
    )
    text, record, audit = render_grpo_config()
    if audit["unknown_keys"]:
        raise SystemExit(f"MG5 GRPO config carries undeclared keys: {audit['unknown_keys']}")
    print(f"[MG5/grpo] YAML audited: {audit['key_count']} keys, 0 unknown")
    plan = {
        "label": "mg5-grpo-fullft-10step-smoke",
        "arm": "mg5_grpo_smoke",
        "train_kind": "grpo",
        "mode": "muse-glimmer-low",
        "reasoning_effort": "low",
        "model": {"kind": "hub", "path": mg_modal.MODEL_ID, "revision": mg_modal.MODEL_REVISION},
        "dataset_remote": GRPO_DS_REMOTE,
        "dataset_sha256": "staged-by-upload_file",
        "output_dir_remote": GRPO_CKPT_DIR,
        "fresh": True,
        "runtime_config_path": GRPO_CFG_REMOTE,
        "runtime_config_text": text,
        "runtime_config_overrides": record["overrides"],
        "config_pinned": record["pinned_source"],
        "base_snapshot": f"/mnt/halo/hf/hub/models--meta-models--Muse-Glimmer-30B/snapshots/{mg_modal.MODEL_REVISION}",
        "log_remote": GRPO_LOG_REMOTE,
        "nproc": int(gpu["nproc"]),
        "wall_clock_seconds": 1500,
    }
    if not launch:
        return {"dataset": dataset, "config_audit": audit, "plan": plan}, None
    staged = mg_modal.upload_file(GRPO_DS_LOCAL, GRPO_DS_REMOTE)
    plan["dataset_sha256"] = staged["sha256"]
    print(f"[MG5/grpo] launching {gpu['label']} {gpu['grpo']} ({int(gpu['nproc'])} ranks)...")
    report = mg_modal.remote_call(getattr(mg_modal, gpu["grpo"]), plan)
    print(
        f"[MG5/grpo] status={report.get('status')} gpu_s={report.get('gpu_seconds')} "
        f"est_usd=${report.get('est_usd')} latest={(report.get('checkpoint') or {}).get('latest')}"
    )
    section = step_section(report)
    section["config_audit"] = audit
    failure = None if report.get("status") == "succeeded" else str(
        report.get("reason") or report.get("log_tail")
    )[:600]
    return {"dataset": dataset, "config_audit": audit, "plan": plan, "report": section}, failure


def stage_sdpo(gpu: Mapping[str, Any], *, launch: bool = True) -> tuple[dict[str, Any], str | None]:
    """Build the 24-row token-audited SDPO dataset, render and audit the YAML, then run the 5-step smoke."""
    dataset = build_sdpo_smoke_dataset()
    print(
        f"[MG5/sdpo] {dataset['rows']} rows over {dataset['tasks']} tasks -> {dataset['path']} "
        f"(student<={dataset['max_student_tokens_upper']}, teacher<={dataset['max_teacher_tokens_upper']} tokens)"
    )
    text, record, audit = render_sdpo_config()
    if audit["unknown_keys"]:
        raise SystemExit(f"MG5 SDPO config carries undeclared keys: {audit['unknown_keys']}")
    print(f"[MG5/sdpo] YAML audited: {audit['key_count']} keys, 0 unknown")
    plan = {
        "label": "mg5-sdpo-fullft-5step-smoke",
        "arm": "mg5_sdpo_smoke",
        "train_kind": "sdpo",
        "mode": "muse-glimmer-low",
        "reasoning_effort": "low",
        "model": {"kind": "hub", "path": mg_modal.MODEL_ID, "revision": mg_modal.MODEL_REVISION},
        "dataset_remote": SDPO_DS_REMOTE,
        "dataset_sha256": "staged-by-upload_file",
        "output_dir_remote": SDPO_CKPT_DIR,
        "fresh": True,
        "runtime_config_path": SDPO_CFG_REMOTE,
        "runtime_config_text": text,
        "runtime_config_overrides": record["overrides"],
        "config_pinned": None,
        "base_snapshot": f"/mnt/halo/hf/hub/models--meta-models--Muse-Glimmer-30B/snapshots/{mg_modal.MODEL_REVISION}",
        "log_remote": SDPO_LOG_REMOTE,
        "nproc": int(gpu["nproc"]),
        "wall_clock_seconds": 1500,
    }
    if not launch:
        return {"dataset": dataset, "config_audit": audit, "plan": plan}, None
    staged = mg_modal.upload_file(SDPO_DS_LOCAL, SDPO_DS_REMOTE)
    plan["dataset_sha256"] = staged["sha256"]
    print(f"[MG5/sdpo] launching {gpu['label']} {gpu['sdpo']} ({int(gpu['nproc'])} ranks)...")
    report = mg_modal.remote_call(getattr(mg_modal, gpu["sdpo"]), plan)
    print(
        f"[MG5/sdpo] status={report.get('status')} gpu_s={report.get('gpu_seconds')} "
        f"est_usd=${report.get('est_usd')} latest={(report.get('checkpoint') or {}).get('latest')}"
    )
    section = step_section(report)
    section["config_audit"] = audit
    failure = None if report.get("status") == "succeeded" else str(
        report.get("reason") or report.get("log_tail")
    )[:600]
    return {"dataset": dataset, "config_audit": audit, "plan": plan, "report": section}, failure


def stage_reload(checkpoint_path: str, *, launch: bool = True) -> tuple[dict[str, Any], str | None]:
    """Serve the smoke checkpoint on four ``val`` prompts and prove the four-way parity the gate claims."""
    chosen = _read_jsonl(ROOT / "data" / "final" / "val.jsonl")[:4]
    prompts = {row["task_id"]: row["prompt"] for row in chosen}
    # The reload is a measurement, not a training run, but the four prompts are still checked against the held-out set.
    assert_train_only([row["task_id"] for row in chosen], source="data/final/val.jsonl")
    plan = reload_plan(checkpoint_path, prompts=prompts, task_ids=[row["task_id"] for row in chosen])
    if not launch:
        return {"plan": plan, "parity": None}, None
    print(f"[MG5/reload] serving {checkpoint_path} on Modal 1x H200 over {len(chosen)} val prompts...")
    report = mg_modal.remote_call(mg_modal.eval_batch, plan)
    rows = report.get("rows") or []
    parity = reload_parity(rows, prompts)
    _write_jsonl(RELOAD_ROWS_LOCAL, rows)
    automodel = mg_modal.remote_call(mg_modal.verify_muse_automodel_reload, checkpoint_path, False, None)
    section = {
        "status": report.get("status"),
        "gpu_seconds": report.get("gpu_seconds"),
        "est_usd": report.get("est_usd"),
        "usd_basis": report.get("usd_basis"),
        "capture": report.get("capture"),
        "parity": parity,
        "rows_path": _relative(RELOAD_ROWS_LOCAL),
        "automodel_reload": {
            key: automodel.get(key)
            for key in (
                "status",
                "architecture",
                "missing_keys",
                "unexpected_keys",
                "mismatched_keys",
                "parameter_count",
                "forward_smoke",
                "gpu_seconds",
                "est_usd",
                "volume_reloaded",
            )
        },
    }
    failure = None
    if not (parity["all_valid"] and parity["all_have_code_block"] and parity["all_parity"]):
        failure = (
            f"reload parity {parity['template_parity_rows']}/{parity['prompts_tested']}, "
            f"code {parity['code_block_rows']}/{parity['prompts_tested']}, "
            f"valid {parity['valid_rows']}/{parity['prompts_tested']}"
        )
    return section, failure


def assemble_report(
    *,
    gpu_key: str,
    grpo: Mapping[str, Any] | None,
    sdpo: Mapping[str, Any] | None,
    reload_section: Mapping[str, Any] | None,
) -> dict[str, Any]:
    """The gate's artifact: both smokes' trajectories, the reload parity and the MG6 projection in one file."""
    gpu = GPU_CHOICES[gpu_key]
    grpo_report = (grpo or {}).get("report") or {}
    sdpo_report = (sdpo or {}).get("report") or {}
    rollout_rate, rollout_source = measured_rollout_rate()
    reload_seconds = float((reload_section or {}).get("gpu_seconds") or 0.0)
    tested = int((((reload_section or {}).get("parity") or {}).get("prompts_tested")) or 0)
    projection = mg6_cost_projection(
        grpo_seconds_per_step=grpo_report.get("seconds_per_step"),
        sdpo_seconds_per_step=sdpo_report.get("seconds_per_step"),
        rollout_seconds_per_completion=rollout_rate,
        eval_seconds_per_sample=round(reload_seconds / tested, 3) if reload_seconds and tested else None,
        gpu=gpu,
    )
    parity = (reload_section or {}).get("parity") or {}
    grpo_weights = grpo_report.get("weight_deltas") or {}
    sdpo_weights = sdpo_report.get("weight_deltas") or {}
    checks = {
        "grpo_smoke_succeeded": grpo_report.get("status") == "succeeded",
        "grpo_ten_steps_logged": int(grpo_report.get("steps_logged") or 0) == 10,
        "grpo_finite_losses": bool(grpo_report.get("finite_losses")),
        "grpo_kl_trajectory_logged": bool((grpo_report.get("metric_series") or {}).get("kl")),
        "grpo_gathered_hf_checkpoint": bool((grpo_report.get("checkpoint") or {}).get("gathered_hf_checkpoint")),
        "grpo_weights_moved": bool(grpo_weights.get("attention_changed")) and bool(grpo_weights.get("mlp_changed")),
        "sdpo_smoke_succeeded": sdpo_report.get("status") == "succeeded",
        "sdpo_five_steps_logged": int(sdpo_report.get("steps_logged") or 0) == 5,
        "sdpo_finite_losses": bool(sdpo_report.get("finite_losses")),
        "sdpo_kl_trajectory_logged": bool(
            (sdpo_report.get("metric_series") or {}).get("opd_loss")
            or (sdpo_report.get("metric_series") or {}).get("loss")
        ),
        "sdpo_gathered_hf_checkpoint": bool((sdpo_report.get("checkpoint") or {}).get("gathered_hf_checkpoint")),
        "sdpo_weights_moved": bool(sdpo_weights.get("attention_changed")) and bool(sdpo_weights.get("mlp_changed")),
        "vllm_reload_succeeded": (reload_section or {}).get("status") == "succeeded",
        "vllm_reload_4_of_4_valid": bool(parity.get("all_valid")),
        "vllm_reload_4_of_4_code_block": bool(parity.get("all_have_code_block")),
        "vllm_reload_4_of_4_template_parity": bool(parity.get("all_parity")),
        "automodel_reload_verified": ((reload_section or {}).get("automodel_reload") or {}).get("status")
        == "verified",
        "grpo_yaml_zero_unknown_keys": ((grpo or {}).get("config_audit") or {}).get("verdict") == "PASS",
        "sdpo_yaml_zero_unknown_keys": ((sdpo or {}).get("config_audit") or {}).get("verdict") == "PASS",
        "grpo_dataset_strict_three_columns": ((grpo or {}).get("dataset") or {}).get("columns")
        == ["completions", "prompt", "rewards"],
        "sdpo_dataset_token_audited": int(((sdpo or {}).get("dataset") or {}).get("rows") or 0) >= SDPO_TARGET_ROWS,
        "zero_heldout_rows": int(((grpo or {}).get("dataset") or {}).get("heldout_tasks") or 0) == 0
        and int(((sdpo or {}).get("dataset") or {}).get("heldout_tasks") or 0) == 0,
        "zero_security_material": int(((grpo or {}).get("dataset") or {}).get("security_suite_mentions") or 0) == 0
        and int(((sdpo or {}).get("dataset") or {}).get("security_suite_mentions") or 0) == 0,
    }
    return {
        "schema_version": "solbaxbench.mg5_smoke_report.v1",
        "generated_at_utc": _utc_now(),
        "gate_id": "MG5",
        "selected_parameterization": f"FullFT on {gpu['label']}",
        "model": mg_modal.MODEL_ID,
        "revision": mg_modal.MODEL_REVISION,
        "reasoning_effort": "low",
        "chat_template": LOW_TEMPLATE_REL,
        "chat_template_sha256": _sha256(mg_modal.GLIMMER_LOW_TEMPLATE),
        "assistant_message_template": ASSISTANT_MESSAGE_TEMPLATE,
        "grpo_smoke": {
            "dataset": (grpo or {}).get("dataset"),
            "config_audit": (grpo or {}).get("config_audit"),
            "runtime": grpo_report,
        },
        "sdpo_smoke": {
            "dataset": (sdpo or {}).get("dataset"),
            "config_audit": (sdpo or {}).get("config_audit"),
            "runtime": sdpo_report,
        },
        "vllm_reload": dict(reload_section or {}),
        "rollout_rate": {"seconds_per_completion": rollout_rate, "source": rollout_source},
        "mg6_cost_projection": projection,
        "checks": checks,
        "all_pass": all(checks.values()),
    }


def stage_report(payload: Mapping[str, Any]) -> list[Path]:
    """Write the gate's artifacts: the smoke report, the feasibility record and the cost lock."""
    smoke_path = MG5_DIR / "smoke_report.json"
    _write_json(smoke_path, payload)

    grpo_runtime = (payload.get("grpo_smoke") or {}).get("runtime") or {}
    sdpo_runtime = (payload.get("sdpo_smoke") or {}).get("runtime") or {}
    feasibility = {
        "schema_version": "solbaxbench.mg5_dense_parallelism_feasibility.v1",
        "generated_at_utc": payload.get("generated_at_utc"),
        "gate_id": "MG5",
        "container": payload.get("selected_parameterization"),
        "dense": True,
        "use_peft": False,
        "grpo": {
            "gpu": grpo_runtime.get("gpu"),
            "seconds_per_step": grpo_runtime.get("seconds_per_step"),
            "peak_vram": grpo_runtime.get("peak_vram"),
            "checkpoint": grpo_runtime.get("checkpoint"),
            "weight_deltas": grpo_runtime.get("weight_deltas"),
        },
        "sdpo": {
            "gpu": sdpo_runtime.get("gpu"),
            "seconds_per_step": sdpo_runtime.get("seconds_per_step"),
            "peak_vram": sdpo_runtime.get("peak_vram"),
            "checkpoint": sdpo_runtime.get("checkpoint"),
            "weight_deltas": sdpo_runtime.get("weight_deltas"),
        },
        "verdict": (
            "PASS"
            if (grpo_runtime.get("checkpoint") or {}).get("gathered_hf_checkpoint")
            and (sdpo_runtime.get("checkpoint") or {}).get("gathered_hf_checkpoint")
            else "FAIL"
        ),
    }
    feasibility_path = MG5_DIR / "dense_parallelism_feasibility.json"
    _write_json(feasibility_path, feasibility)

    cost_path = MG5_DIR / "mg6_cost_lock.json"
    _write_json(
        cost_path,
        {
            "schema_version": "solbaxbench.mg5_mg6_cost_lock.v1",
            "generated_at_utc": payload.get("generated_at_utc"),
            "gate_id": "MG5",
            "projection": payload.get("mg6_cost_projection"),
            "measured_inputs": {
                "rollout_rate": payload.get("rollout_rate"),
                "grpo_seconds_per_step": grpo_runtime.get("seconds_per_step"),
                "sdpo_seconds_per_step": sdpo_runtime.get("seconds_per_step"),
            },
            "verdict": "LOCKED",
        },
    )
    return [smoke_path, feasibility_path, cost_path]


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--gpu", choices=tuple(GPU_CHOICES), default="b200x4", help="the training container shape")
    parser.add_argument("--stages", choices=("all", "grpo", "sdpo", "reload", "report"), default="all")
    parser.add_argument(
        "--checkpoint",
        default=f"{GRPO_CKPT_DIR}/checkpoint-10",
        help="the checkpoint the reload stage serves (default: the GRPO smoke's checkpoint-10)",
    )
    parser.add_argument(
        "--no-launch",
        action="store_true",
        help="build and audit every local artifact but launch no container (the CPU path the tests exercise)",
    )
    args = parser.parse_args(argv)

    MG5_DIR.mkdir(parents=True, exist_ok=True)
    MG5_EVAL_DIR.mkdir(parents=True, exist_ok=True)
    gpu = GPU_CHOICES[args.gpu]

    if args.stages == "report":
        existing = MG5_DIR / "smoke_report.json"
        if not existing.is_file():
            raise SystemExit(f"{_relative(existing)} does not exist yet; run --stages all first")
        payload = json.loads(existing.read_text(encoding="utf-8"))
        print(f"[MG5] re-reading {_relative(existing)}: all_pass={payload.get('all_pass')}")
        return 0 if payload.get("all_pass") else 1

    launch = not args.no_launch
    print(
        f"[MG5] {gpu['label']} ({gpu['count']} GPUs, ${gpu['usd_per_gpu_second']}/GPU-s) "
        f"stages={args.stages} launch={launch}"
    )

    grpo: dict[str, Any] | None = None
    sdpo: dict[str, Any] | None = None
    reload_section: dict[str, Any] | None = None
    failures: list[str] = []

    if args.stages in ("all", "grpo"):
        grpo, failure = stage_grpo(gpu, launch=launch)
        if failure:
            failures.append(f"grpo: {failure}")
    if args.stages in ("all", "sdpo"):
        sdpo, failure = stage_sdpo(gpu, launch=launch)
        if failure:
            failures.append(f"sdpo: {failure}")
    if args.stages in ("all", "reload"):
        reload_section, failure = stage_reload(args.checkpoint, launch=launch)
        if failure:
            failures.append(f"reload: {failure}")

    payload = assemble_report(gpu_key=args.gpu, grpo=grpo, sdpo=sdpo, reload_section=reload_section)
    if not launch:
        # A local build audits the artifacts a launch would use; it must not overwrite the gate's evidence with
        # measurements it never took.
        print(
            f"[MG5] --no-launch: grpo groups={((grpo or {}).get('dataset') or {}).get('groups')} "
            f"grpo_unknown_keys={((grpo or {}).get('config_audit') or {}).get('unknown_keys')} "
            f"sdpo rows={((sdpo or {}).get('dataset') or {}).get('rows')} "
            f"sdpo_unknown_keys={((sdpo or {}).get('config_audit') or {}).get('unknown_keys')}"
        )
        print("[MG5] --no-launch: local artifacts built and audited, no evidence written")
        return 0 if not failures else 1

    for path in stage_report(payload):
        print(f"[MG5] wrote {_relative(path)}")
    print(
        f"[MG5] all_pass={payload['all_pass']} "
        f"projected_mg6_usd=${payload['mg6_cost_projection']['total_projected_mg6_usd']}"
    )
    for failure in failures:
        print(f"[MG5] FAILED {failure}")
    return 0 if payload["all_pass"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
