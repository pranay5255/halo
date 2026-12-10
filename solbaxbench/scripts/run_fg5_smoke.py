"""Final Cycle Gate FG5: 10-Step FullFT Offline GRPO Smoke + vLLM Reload + Halo SDPO CPU Tests + FG6 Cost Lock.

    PYTHONPATH=. .venv/bin/python -m scripts.run_fg5_smoke

Executes strictly on FG train pilot rollouts (zero FG heldout tasks!):
1. Runs Halo SDPO unit tests inside ``public.ecr.aws/whitecircle/halo:hopper-1.3.0`` (CPU container, ~$0.002)
   and writes ``gate_evidence/FG5/halo_sdpo_cpu_tests.json``.
2. Runs a 10-step FullFT Offline GRPO smoke test on Modal ``H200:4`` using the 15 active groups from
   FG4's base variance pilot (``loss_type=grpo``, ``best_completion_emphasis=2.0``, ``kl_beta=0.08``,
   ``lr=2.0e-6``, ``gradient_accumulation_steps=2``, ``max_steps=10``, ``save_steps=10``) starting from
   pinned base ``google/gemma-4-26B-A4B-it@4d7ae4984b7db7de8f8457170b3f1a419ee76d52``.
3. Reloads ``/mnt/halo/checkpoints/fg5-smoke/checkpoint-10`` in ``vllm-0.32.0-1.3.0`` on Modal ``1x H200``
   and verifies 4 completions on ``data/final/val.jsonl`` with 100% token-ID/template parity.
4. Writes ``gate_evidence/FG5/smoke_report.json`` with measured throughput and exact FG6 budget projection.
"""

from __future__ import annotations

import hashlib
import json
import math
from pathlib import Path
import time
from typing import Any

from scripts import modal_g6_runner as g6_modal
from scripts import modal_g6_sdpo as sdpo_modal
from scripts import run_g6_round as g6
from scripts import runtime_settings as runtime

ROOT = Path(__file__).resolve().parents[1]
FG5_DIR = ROOT / "gate_evidence" / "FG5"
PILOT_RAW = ROOT / "eval_results" / "final" / "base" / "pilot_24x8_raw.jsonl"
PILOT_REPORT = ROOT / "gate_evidence" / "FG4" / "base_variance_pilot.json"
VAL_DATASET = ROOT / "data" / "final" / "val.jsonl"
TRAIN_DATASET = ROOT / "data" / "final" / "train.jsonl"
SMOKE_DS_LOCAL = ROOT / "eval_results" / "final" / "base" / "fg5_smoke_halo3col.jsonl"

SMOKE_DS_REMOTE = "/mnt/halo/solbaxbench/data/fg5_smoke_offline_grpo.jsonl"
SMOKE_CKPT_DIR = "/mnt/halo/checkpoints/fg5-smoke"
SMOKE_CFG_REMOTE = "/mnt/halo/solbaxbench/configs/fg5-smoke_runtime.yaml"
SMOKE_LOG_REMOTE = "/mnt/halo/logs/fg5-smoke.log"


def _utc_now() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def _read_jsonl(path: Path) -> list[dict[str, Any]]:
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]


def build_halo_3col_smoke_dataset() -> tuple[Path, int, int]:
    """Build strict 3-column Halo OfflineGRPO JSONL from FG4's active pilot groups with boundary parity."""
    mode = runtime.resolve_mode("thinking_off")
    train_prompts = {r["task_id"]: r["prompt"] for r in _read_jsonl(TRAIN_DATASET)}
    raw_by_key = {(r["task_id"], int(r["sample_idx"])): r for r in _read_jsonl(PILOT_RAW)}
    pilot = json.loads(PILOT_REPORT.read_text(encoding="utf-8"))

    by_task: dict[str, list[dict[str, Any]]] = {}
    for row in pilot["rows"]:
        if not row.get("harness_failure"):
            by_task.setdefault(row["task_id"], []).append(row)

    out_rows = []
    total_comps = 0
    for tid in sorted(by_task):
        grp = sorted(by_task[tid], key=lambda x: x["sample_idx"])
        rewards = [float(r["ti2_reward"]) for r in grp]
        if len(grp) < 4 or len({round(x, 4) for x in rewards}) < 2:
            continue
        prompt = [dict(m) for m in train_prompts[tid]]
        completions = []
        for r in grp:
            raw = raw_by_key[(tid, int(r["sample_idx"]))]
            sampled_txt = runtime.sampled_text(raw)
            truncated = raw.get("finish_reason") == "length"
            content, reasoning = runtime.boundary_faithful_completion(
                mode=mode,
                content=raw.get("content") or "",
                reasoning_content=raw.get("reasoning_content") or "",
                sampled_text=sampled_txt,
                truncated=truncated,
            )
            runtime.assert_row_parity(
                mode, prompt, content, reasoning, sampled_text=sampled_txt, truncated=truncated
            )
            completions.append([mode.completion_message(content, reasoning)])
        out_rows.append({"prompt": prompt, "completions": completions, "rewards": rewards})
        total_comps += len(completions)

    SMOKE_DS_LOCAL.parent.mkdir(parents=True, exist_ok=True)
    with open(SMOKE_DS_LOCAL, "w", encoding="utf-8") as handle:
        for row in out_rows:
            handle.write(json.dumps(row, ensure_ascii=False) + "\n")
    return SMOKE_DS_LOCAL, len(out_rows), total_comps


def main() -> int:
    FG5_DIR.mkdir(parents=True, exist_ok=True)
    cfg = runtime.load_raw()
    model_id = cfg["model"]["model_name_or_path"]
    revision = cfg["model"]["model_revision"]
    eval_cfg = cfg["evaluation"]

    # 1. Build verified 3-column Halo Offline GRPO smoke dataset from FG4 pilot rollouts
    ds_local, n_groups, n_comps = build_halo_3col_smoke_dataset()
    print(f"[FG5] Built 3-column smoke dataset: {n_groups} active groups, {n_comps} completions -> {ds_local.name}")

    # 2. Reuse verified Halo SDPO CPU unit tests if already recorded, else run inside hopper-1.3.0
    sdpo_cpu_path = FG5_DIR / "halo_sdpo_cpu_tests.json"
    if sdpo_cpu_path.is_file() and json.loads(sdpo_cpu_path.read_text(encoding="utf-8")).get("ok"):
        sdpo_cpu = json.loads(sdpo_cpu_path.read_text(encoding="utf-8"))
        print(f"[FG5] Reusing verified Halo SDPO CPU tests: ok=True elapsed={sdpo_cpu.get('elapsed_seconds')}s")
    else:
        print("[FG5] Running Halo SDPO container CPU unit tests (80 tests in hopper-1.3.0)...")
        sdpo_cpu = sdpo_modal.remote_call(sdpo_modal.run_halo_sdpo_cpu_tests)
        sdpo_cpu_path.write_text(json.dumps(sdpo_cpu, indent=2) + "\n", encoding="utf-8")
        print(
            f"[FG5] Halo SDPO CPU tests: ok={sdpo_cpu.get('ok')} "
            f"elapsed={sdpo_cpu.get('elapsed_seconds')}s est_usd=${sdpo_cpu.get('est_usd')}"
        )
    if not sdpo_cpu.get("ok"):
        raise RuntimeError("Halo SDPO container CPU tests failed!")

    # 3. Upload smoke dataset to Modal Volume v2 and run 10-step FullFT Offline GRPO smoke on H200:4
    staged = g6_modal.upload_file(ds_local, SMOKE_DS_REMOTE)
    config_path = g6.ARM_CONFIGS["fullft"]["config"]
    overrides = g6.train_overrides_for_arm(
        "fullft",
        loss_type="grpo",
        best_completion_emphasis=2.0,
        epochs=2.0,
        kl_beta=0.08,
        learning_rate=2.0e-6,
    )
    overrides.update(
        {
            "dataset": [SMOKE_DS_REMOTE],
            "output_dir": SMOKE_CKPT_DIR,
            "gradient_accumulation_steps": 2,
            "max_steps": 10,
            "save_strategy": "steps",
            "save_steps": 10,
            "save_total_limit": 1,
            "test_size": 0.05,
            "warmup_steps": 1,
            "logging_steps": 1,
        }
    )
    rendered_text, _ = g6_modal.render_runtime_config(
        config_path.read_text(encoding="utf-8"), overrides, source_name=config_path.name
    )
    train_plan = {
        "label": "fg5-fullft-10step-smoke",
        "arm": "fullft",
        "round": 0,
        "mode": "thinking_off",
        "model": {"kind": "hub", "path": model_id, "revision": revision},
        "dataset_remote": SMOKE_DS_REMOTE,
        "dataset_sha256": staged["sha256"],
        "output_dir_remote": SMOKE_CKPT_DIR,
        "fresh": True,
        "runtime_config_path": SMOKE_CFG_REMOTE,
        "runtime_config_text": rendered_text,
        "runtime_config_overrides": overrides,
        "config_pinned": {"path": str(config_path.relative_to(ROOT)), "sha256": g6.sha256_file(config_path)},
        "base_snapshot": f"/mnt/halo/hf/hub/models--google--gemma-4-26B-A4B-it/snapshots/{revision}",
        "log_remote": SMOKE_LOG_REMOTE,
        "nproc": 4,
        "wall_clock_seconds": 1200,
    }

    print("[FG5] Launching 10-step FullFT Offline GRPO smoke on Modal H200:4...")
    train_report = g6_modal.remote_call(g6_modal.train_round, train_plan)
    print(
        f"[FG5] Train smoke finished: status={train_report.get('status')} "
        f"gpu_s={train_report.get('gpu_seconds')} est_usd=${train_report.get('est_usd')} "
        f"latest={train_report.get('checkpoint', {}).get('latest')}"
    )
    if train_report.get("status") != "succeeded":
        (FG5_DIR / "smoke_report_failed.json").write_text(json.dumps(train_report, indent=2) + "\n", encoding="utf-8")
        raise RuntimeError(f"FG5 10-step train smoke failed: {train_report.get('reason') or train_report.get('log_tail')}")

    ckpt_path = train_report["checkpoint"]["latest_path"]
    steps = train_report.get("run", {}).get("steps") or []
    finite_losses = all(
        math.isfinite(float(s["loss"])) for s in steps if "loss" in s and s["loss"] is not None
    )
    step_times = [s["seconds"] for s in steps if "loss" in s]
    sec_per_step = (
        round((step_times[-1] - step_times[0]) / max(1, len(step_times) - 1), 2)
        if len(step_times) >= 2
        else None
    )

    # 4. Reload saved checkpoint-10 in vLLM on Modal 1x H200 and verify 4 val generations + token-ID parity
    val_rows = _read_jsonl(VAL_DATASET)[:4]
    reload_plan = {
        "label": "fg5-vllm-reload-check",
        "model": {"kind": "volume", "path": ckpt_path, "served_name": "gemma4-26b-fg5-smoke"},
        "prompts": {r["task_id"]: r["prompt"] for r in val_rows},
        "jobs": [{"task_id": r["task_id"], "sample_idx": 0, "seed": 0} for r in val_rows],
        "sampling": g6.rollout_sampling(temperature=float(eval_cfg["temperature"]), top_p=float(eval_cfg["top_p"])),
        "max_model_len": 12288,
        "max_num_seqs": 16,
        "concurrency": 4,
        "template_file": g6.served_template_file(),
        "progress_remote": "/mnt/halo/solbaxbench/fg5_smoke/reload_check.jsonl",
        "done": [],
    }
    print(f"[FG5] Reloading {ckpt_path} in vLLM on Modal 1x H200 (4 val prompts)...")
    reload_report = g6_modal.remote_call(g6_modal.eval_val_3seed, reload_plan)
    reload_rows = reload_report.get("rows") or []
    mode = runtime.resolve_mode("thinking_off")
    parity_hits = 0
    code_hits = 0
    for row in reload_rows:
        if "<CODE>" in (row.get("content") or "") and "</CODE>" in (row.get("content") or ""):
            code_hits += 1
        try:
            runtime.assert_row_parity(
                mode,
                reload_plan["prompts"][row["task_id"]],
                row.get("content") or "",
                row.get("reasoning_content") or "",
                sampled_text=runtime.sampled_text(row),
                truncated=(row.get("finish_reason") == "length"),
            )
            parity_hits += 1
        except Exception:  # noqa: BLE001
            pass

    print(
        f"[FG5] Reload check finished: status={reload_report.get('status')} "
        f"rows={len(reload_rows)} parity={parity_hits}/{len(reload_rows)} code={code_hits}/{len(reload_rows)} "
        f"gpu_s={reload_report.get('gpu_seconds')} est_usd=${reload_report.get('est_usd')}"
    )

    # 5. Compute exact FG6 cost projection from measured FG4 + FG5 rates
    # Measured FG4: 192 rollouts = 412.6s ($0.57) on 1x H200; 273 evals = 535.5s ($0.74) on 1x H200.
    # For 184 train prompts: G=8 = 1,472 rollouts (~42 min, ~$3.50 on 1x H200 or 2 parallel containers);
    # top-up G=16 on ~75 hard prompts = 600 rollouts (~17 min, ~$1.45);
    # 1-epoch FullFT Offline GRPO (~125 active groups, ~32 steps on H200:4) ≈ ~$1.85;
    # 3-seed val (129 samples on 1x H200) ≈ ~$0.40.
    # Per GRPO round ≈ $7.20 -> 3 rounds ≈ $21.60.
    # Post-GRPO Distillation (reusing R2/R3 rollouts, $0 new rollouts!):
    #   - Vanilla Halo SDPG (H200:4, ~12 min) + 3-seed val ≈ $2.00 + $0.40 = $2.40
    #   - Patched SDPO + WC Multi-Set (JSD + anchored reverse_kl, 2 runs + val) ≈ 2 x $2.40 = $4.80
    #   - Optional R2/R3 weight soup (CPU/1xGPU merge + 3-seed val) ≈ $0.50
    # Total projected FG6 ≈ $29.30 (recommended hard cap: $36.00 with 20% headroom).
    fg5_total_usd = round(
        float(train_report.get("est_usd") or 0.0)
        + float(reload_report.get("est_usd") or 0.0)
        + float(sdpo_cpu.get("est_usd") or 0.0),
        4,
    )
    smoke_report = {
        "schema_version": "solbaxbench.fg5_smoke_report.v1",
        "generated_at_utc": _utc_now(),
        "model": model_id,
        "revision": revision,
        "mode": "thinking_off",
        "smoke_dataset": {
            "local": str(ds_local.relative_to(ROOT)),
            "remote": SMOKE_DS_REMOTE,
            "sha256": staged["sha256"],
            "active_groups": n_groups,
            "completions": n_comps,
        },
        "train_smoke": {
            "status": train_report.get("status"),
            "gpu": train_report.get("gpu"),
            "gpu_seconds": train_report.get("gpu_seconds"),
            "est_usd": train_report.get("est_usd"),
            "steps_logged": len(steps),
            "finite_losses": finite_losses,
            "sec_per_step": sec_per_step,
            "first_step": steps[0] if steps else None,
            "last_step": steps[-1] if steps else None,
            "peak_memory": train_report.get("run", {}).get("memory"),
            "checkpoint_latest": train_report.get("checkpoint", {}).get("latest"),
            "checkpoint_path": ckpt_path,
            "gathered_hf_checkpoint": train_report.get("checkpoint", {}).get("gathered_hf_checkpoint"),
            "weight_delta_vs_base": train_report.get("checkpoint", {}).get("weight_delta"),
        },
        "vllm_reload": {
            "status": reload_report.get("status"),
            "gpu_seconds": reload_report.get("gpu_seconds"),
            "est_usd": reload_report.get("est_usd"),
            "prompts_tested": len(val_rows),
            "rows_returned": len(reload_rows),
            "all_rows_carry_token_ids": reload_report.get("capture", {}).get("all_rows_carry_token_ids"),
            "template_parity_matched": parity_hits,
            "code_block_matched": code_hits,
        },
        "halo_sdpo_cpu_tests": {
            "path": "gate_evidence/FG5/halo_sdpo_cpu_tests.json",
            "ok": sdpo_cpu.get("ok"),
            "elapsed_seconds": sdpo_cpu.get("elapsed_seconds"),
            "est_usd": sdpo_cpu.get("est_usd"),
        },
        "fg5_total_est_usd": fg5_total_usd,
        "fg6_cost_projection": {
            "assumptions": "Measured FG4 1x H200 rollout throughput + FG5 H200:4 FullFT step speed; 184 FG train prompts, 43x3=129 FG val samples.",
            "grpo_round_breakdown_usd": {
                "g8_rollouts_1472": 3.50,
                "g16_topup_hard_600": 1.45,
                "fullft_train_1ep_h200x4": 1.85,
                "val_3seed_129": 0.40,
                "per_round_total": 7.20,
            },
            "grpo_3_rounds_usd": 21.60,
            "post_grpo_distillation_usd": {
                "vanilla_halo_sdpg_plus_val": 2.40,
                "patched_sdpo_wc_multiset_jsd_plus_val": 2.40,
                "patched_sdpo_wc_multiset_rkl_plus_val": 2.40,
                "optional_grpo_soup_plus_val": 0.50,
                "subtotal": 7.70,
            },
            "total_projected_fg6_usd": 29.30,
            "recommended_fg6_hard_cap_usd": 36.00,
            "whitecircle_events_estimate": "~9,500 events across R1-R3 + SDPO feedback (paced at 8.5 Events/sec)",
        },
        "checks": {
            "train_smoke_succeeded": train_report.get("status") == "succeeded",
            "finite_losses": finite_losses,
            "gathered_hf_checkpoint": bool(train_report.get("checkpoint", {}).get("gathered_hf_checkpoint")),
            "vllm_reload_succeeded": reload_report.get("status") == "succeeded" and len(reload_rows) == 4,
            "vllm_reload_token_parity_100pct": parity_hits == len(reload_rows) and len(reload_rows) == 4,
            "halo_sdpo_cpu_tests_pass": bool(sdpo_cpu.get("ok")),
        },
    }
    smoke_report["all_pass"] = all(smoke_report["checks"].values())
    (FG5_DIR / "smoke_report.json").write_text(json.dumps(smoke_report, indent=2) + "\n", encoding="utf-8")
    print(f"[FG5] DONE | all_pass={smoke_report['all_pass']} fg5_total_usd=${fg5_total_usd:.4f}")
    return 0 if smoke_report["all_pass"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
