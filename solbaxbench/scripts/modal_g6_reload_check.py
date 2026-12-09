"""Verify that the selected G6 FullFT checkpoint reloads cleanly in AutoModelForImageTextToText.

Stage G of ``scripts/run_g6_round.py`` already proves the checkpoint loads and serves 54 validation
completions inside ``public.ecr.aws/whitecircle/halo:vllm-0.32.0-1.3.0``. This tiny one-shot Modal
``1x H200`` check (~60-90s, ~$0.15) completes the other half of G6's pass criterion: loading the
gathered standalone Hugging Face checkpoint directly through ``transformers.AutoModelForImageTextToText``
with zero missing/unexpected keys and running a short forward + generate smoke test.
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import time
from typing import Any

import modal

VOLUME_NAME = "halo-runs"
VOLUME_PATH = "/mnt/halo"
TRAINING_IMAGE = "public.ecr.aws/whitecircle/halo:hopper-1.3.0"
H200_USD_PER_GPU_SECOND = 0.001386
RELOAD_TIMEOUT_SECONDS = 600

app = modal.App("solbaxbench-g6-reload-check")

reload_image = (
    modal.Image.from_registry(TRAINING_IMAGE)
    .entrypoint([])
    .run_commands("pip install --upgrade 'typing_extensions>=4.14' 'aiohttp>=3.12' 'whitehalo==1.3.0'")
    .env(
        {
            "HF_HOME": f"{VOLUME_PATH}/hf",
            "HF_HUB_CACHE": f"{VOLUME_PATH}/hf/hub",
            "TMPDIR": f"{VOLUME_PATH}/tmp",
        }
    )
)

volume = modal.Volume.from_name(VOLUME_NAME, create_if_missing=True, version=2)
hf_secret = modal.Secret.from_name("solbaxbench-hf")


@app.function(
    image=reload_image,
    gpu="H200",
    volumes={VOLUME_PATH: volume},
    secrets=[hf_secret],
    timeout=RELOAD_TIMEOUT_SECONDS,
    cpu=8,
)
def verify_automodel_reload(checkpoint_path: str) -> str:
    import torch
    import transformers
    from transformers import AutoModelForImageTextToText, AutoTokenizer

    started = time.monotonic()
    try:
        volume.reload()
        ckpt = Path(checkpoint_path)
        if not ckpt.is_dir():
            elapsed = round(time.monotonic() - started, 1)
            return json.dumps(
                {
                    "ok": False,
                    "error": f"checkpoint directory missing: {checkpoint_path}",
                    "gpu_seconds": elapsed,
                    "est_usd": round(elapsed * H200_USD_PER_GPU_SECOND, 4),
                }
            )

        shards = sorted(p.name for p in ckpt.glob("*.safetensors"))
        total_bytes = sum(p.stat().st_size for p in ckpt.iterdir() if p.is_file())

        tok = AutoTokenizer.from_pretrained(str(ckpt), local_files_only=True)
        model, loading_info = AutoModelForImageTextToText.from_pretrained(
            str(ckpt),
            dtype=torch.bfloat16,
            device_map="auto",
            local_files_only=True,
            output_loading_info=True,
        )
        model.eval()

        missing = [str(x) for x in (loading_info.get("missing_keys") or [])]
        unexpected = [str(x) for x in (loading_info.get("unexpected_keys") or [])]
        mismatched = [str(x) for x in (loading_info.get("mismatched_keys") or [])]

        prompt = (
            "Write a minimal Solidity 0.8.24 contract `SafeCounter` with `increment()` "
            "wrapped in `<CODE>` and `</CODE>`."
        )
        messages = [{"role": "user", "content": prompt}]
        rendered = tok.apply_chat_template(
            messages,
            tokenize=False,
            add_generation_prompt=True,
            enable_thinking=False,
        )
        inputs = tok(rendered, return_tensors="pt").to(model.device)
        with torch.no_grad():
            out = model(**inputs)
            logits_finite = bool(torch.isfinite(out.logits).all().item())
            gen_ids = model.generate(
                **inputs,
                max_new_tokens=96,
                do_sample=False,
            )
        new_tokens = gen_ids[0][inputs["input_ids"].shape[1] :]
        sample_text = tok.decode(new_tokens, skip_special_tokens=False)

        param_count = int(sum(p.numel() for p in model.parameters()))
        peak_vram_mib = int(torch.cuda.max_memory_allocated() / (1024 * 1024))
        elapsed = round(time.monotonic() - started, 1)
        est_usd = round(elapsed * H200_USD_PER_GPU_SECOND, 4)

        ok = (
            len(shards) > 0
            and len(missing) == 0
            and len(unexpected) == 0
            and len(mismatched) == 0
            and logits_finite
            and len(sample_text.strip()) > 0
        )
        return json.dumps(
            {
                "schema_version": "solbaxbench.g6_automodel_reload.v1",
                "ok": ok,
                "checkpoint_path": checkpoint_path,
                "model_class": type(model).__name__,
                "transformers_version": str(transformers.__version__),
                "torch_version": str(torch.__version__),
                "dtype": str(next(model.parameters()).dtype),
                "parameter_count": param_count,
                "safetensors_shards": len(shards),
                "checkpoint_size_gb": round(total_bytes / (1024**3), 2),
                "missing_keys": missing,
                "unexpected_keys": unexpected,
                "mismatched_keys": mismatched,
                "logits_finite": logits_finite,
                "generated_tokens": int(new_tokens.numel()),
                "sample_output_preview": sample_text[:400],
                "peak_vram_mib": peak_vram_mib,
                "gpu": "H200",
                "image": TRAINING_IMAGE,
                "gpu_seconds": elapsed,
                "est_usd": est_usd,
                "verified_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            }
        )
    except Exception as exc:
        elapsed = round(time.monotonic() - started, 1)
        return json.dumps(
            {
                "schema_version": "solbaxbench.g6_automodel_reload.v1",
                "ok": False,
                "checkpoint_path": checkpoint_path,
                "error": f"{type(exc).__name__}: {exc}",
                "gpu_seconds": elapsed,
                "est_usd": round(elapsed * H200_USD_PER_GPU_SECOND, 4),
            }
        )


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--checkpoint", required=True, help="Volume path to winning HF checkpoint")
    parser.add_argument("--output", required=True, help="Local JSON receipt path")
    parser.add_argument("--record-budget", action="store_true", help="Append GPU cost to G6 budget.json")
    args = parser.parse_args()

    with modal.enable_output(), app.run():
        report = json.loads(verify_automodel_reload.remote(args.checkpoint))

    out_path = Path(args.output)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")

    if args.record_budget and report.get("est_usd") is not None:
        from scripts.run_g6_round import BudgetLedger

        ledger = BudgetLedger()
        ledger.record(
            round_index=3,
            stage="G",
            label="g6-selected-automodel-reload",
            est_usd=float(report["est_usd"]),
            gpu_seconds=float(report.get("gpu_seconds") or 0.0),
        )

    print(
        f"AutoModelForImageTextToText reload ok={report['ok']} "
        f"class={report.get('model_class')} params={report.get('parameter_count')} "
        f"missing={len(report.get('missing_keys', []))} unexpected={len(report.get('unexpected_keys', []))} "
        f"usd=${report.get('est_usd')}"
    )
    if not report["ok"]:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
