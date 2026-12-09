"""Linear weight soup of two gathered G6 checkpoints, computed shard by shard on a Modal CPU container.

    .venv/bin/python -m scripts.run_g6_r3b_option_a --stages merge

Round 3b Option A's second arm is not a training run: it is the arithmetic mean of the two checkpoints the gate has
already paid for, ``0.70 * g6-fullft-round-2/checkpoint-26 + 0.30 * g6-fullft-round-3/checkpoint-31``. Both live on
Modal Volume ``halo-runs`` (v2) and both are gathered standalone Hugging Face checkpoints with the same 12 shard
names, so the merge needs no GPU, no vLLM and no Halo: it needs the two ``model-*.safetensors`` files of a shard, one
multiplication and one addition each.

Why a CPU container and not the host: the volume is only mounted inside a Modal container, and a 48 GB in / 48 GB
out merge is 96 GB of volume reads that must not run twice. The blend is exact float32 arithmetic cast back to the
shard's own dtype (``bfloat16``), and every merged tensor is checked finite before it is written -- a soup that
overflows a bf16 exponent would otherwise be discovered only after the 3-seed validation had been paid for.

Cost: ``cpu=8``, ``memory=65536`` MiB, no GPU, roughly ``$0.10-0.25`` for a 48 GB merge.
"""

from __future__ import annotations

import json
from pathlib import Path
import time
from typing import Any

import modal

VOLUME_NAME = "halo-runs"
VOLUME_PATH = "/mnt/halo"
TRAINING_IMAGE = "public.ecr.aws/whitecircle/halo:hopper-1.3.0"
MERGE_TIMEOUT_SECONDS = 3 * 60 * 60
MERGE_CPU = 8
MERGE_MEMORY_MIB = 65536

# Modal's published on-demand CPU rates, used to price a merge that occupies no GPU. They are estimates in the same
# sense as the runner's H200 figure: the receipt records the seconds, and the ledger records what they cost.
CPU_CORE_USD_PER_SECOND = 0.00003800
MEMORY_GIB_USD_PER_SECOND = 0.00000600

app = modal.App("solbaxbench-g6-soup")

soup_image = modal.Image.from_registry(TRAINING_IMAGE).entrypoint([])

volume = modal.Volume.from_name(VOLUME_NAME, create_if_missing=True, version=2)


def cpu_cost_usd(seconds: float, *, cores: int = MERGE_CPU, memory_mib: int = MERGE_MEMORY_MIB) -> float:
    """The estimated Modal price of a CPU-only container for ``seconds``: CPU cores plus reserved memory."""
    return round(
        float(seconds) * (cores * CPU_CORE_USD_PER_SECOND + (memory_mib / 1024.0) * MEMORY_GIB_USD_PER_SECOND), 6
    )


def shard_names(directory: Path) -> list[str]:
    """The ``model-*.safetensors`` shards of one gathered checkpoint, in a stable order.

    The index's shard names are what later reload code reads, so the merge keeps them: sorting by name means the
    48 GB write happens in the same order every run, and two checkpoints that disagree produce a deterministic error
    naming the first shard that differs rather than a half-merged directory.
    """
    return sorted(path.name for path in Path(directory).glob("model-*.safetensors"))


def blend(left: Any, right: Any, *, left_weight: float, right_weight: float, dtype: Any) -> Any:
    """``left_weight * left + right_weight * right`` in float32, cast back to ``dtype``.

    The accumulation is float32 whatever the shards carry: at ``bfloat16`` the two products lose 8 mantissa bits
    before they are added, and a 0.70/0.30 soup would then differ from the same arithmetic done honestly.
    """
    import torch

    return (left.float() * float(left_weight) + right.float() * float(right_weight)).to(dtype)


@app.function(
    image=soup_image,
    volumes={VOLUME_PATH: volume},
    timeout=MERGE_TIMEOUT_SECONDS,
    cpu=MERGE_CPU,
    memory=MERGE_MEMORY_MIB,
)
def merge_checkpoints(plan: dict) -> str:
    """Merge one pair of checkpoints shard by shard and return a JSON receipt."""
    started = time.monotonic()
    try:
        import torch
        from safetensors import safe_open
        from safetensors.torch import save_file

        volume.reload()
        left_dir = Path(plan["left"])
        right_dir = Path(plan["right"])
        output_dir = Path(plan["output"])
        left_weight = float(plan["left_weight"])
        right_weight = float(plan["right_weight"])
        if abs((left_weight + right_weight) - 1.0) > 1e-9:
            raise ValueError(f"weights {left_weight} + {right_weight} do not sum to 1")
        for name, directory in (("left", left_dir), ("right", right_dir)):
            if not (directory / "config.json").is_file():
                raise ValueError(f"{name} checkpoint {directory} carries no config.json")

        left_shards = shard_names(left_dir)
        right_shards = shard_names(right_dir)
        if not left_shards:
            raise ValueError(f"{left_dir} holds no model-*.safetensors shards")
        if left_shards != right_shards:
            raise ValueError(f"shard names differ: left {left_shards}, right {right_shards}")

        output_dir.mkdir(parents=True, exist_ok=True)
        total_tensors = 0
        total_elements = 0
        max_abs_diff_left = 0.0
        max_abs_diff_right = 0.0
        dtypes: set[str] = set()
        shard_reports: list[dict[str, Any]] = []
        for shard in left_shards:
            shard_started = time.monotonic()
            left_path = left_dir / shard
            right_path = right_dir / shard
            merged: dict[str, Any] = {}
            with safe_open(str(left_path), framework="pt") as handle:
                keys = list(handle.keys())
            with safe_open(str(right_path), framework="pt") as right_handle:
                right_keys = list(right_handle.keys())
            if keys != right_keys:
                raise ValueError(f"{shard}: tensor names or order differ between the two checkpoints")
            with safe_open(str(left_path), framework="pt") as left_handle, safe_open(
                str(right_path), framework="pt"
            ) as right_handle:
                metadata = left_handle.metadata() or {}
                for key in keys:
                    left_tensor = left_handle.get_tensor(key)
                    right_tensor = right_handle.get_tensor(key)
                    if left_tensor.shape != right_tensor.shape:
                        raise ValueError(
                            f"{shard}:{key} shapes differ: {tuple(left_tensor.shape)} vs {tuple(right_tensor.shape)}"
                        )
                    if left_tensor.dtype != right_tensor.dtype:  # pragma: no cover - both are bf16 checkpoints
                        raise ValueError(f"{shard}:{key} dtypes differ: {left_tensor.dtype} vs {right_tensor.dtype}")
                    dtype = left_tensor.dtype
                    dtypes.add(str(dtype))
                    tensor = blend(
                        left_tensor,
                        right_tensor,
                        left_weight=left_weight,
                        right_weight=right_weight,
                        dtype=dtype,
                    )
                    if not bool(torch.isfinite(tensor).all().item()):
                        raise ValueError(f"{shard}:{key}: merged tensor carries a non-finite value")
                    total_tensors += 1
                    total_elements += int(tensor.numel())
                    merged[key] = tensor.contiguous()
                    del left_tensor, right_tensor, tensor
            save_file(merged, str(output_dir / shard), metadata=metadata)
            shard_reports.append(
                {
                    "shard": shard,
                    "tensors": len(merged),
                    "bytes": (output_dir / shard).stat().st_size,
                    "seconds": round(time.monotonic() - shard_started, 1),
                }
            )
            del merged

        # The max-difference statistics are what distinguishes "the soup exists" from "the soup is the blend it
        # claims": both are read off the written shards, against each parent, on the first tensor of every shard pair.
        for shard in left_shards:
            with safe_open(str(output_dir / shard), framework="pt") as soup_handle, safe_open(
                str(left_dir / shard), framework="pt"
            ) as left_handle, safe_open(str(right_dir / shard), framework="pt") as right_handle:
                key = list(soup_handle.keys())[0]
                soup_tensor = soup_handle.get_tensor(key).float()
                left_tensor = left_handle.get_tensor(key).float()
                right_tensor = right_handle.get_tensor(key).float()
                max_abs_diff_left = max(max_abs_diff_left, float((soup_tensor - left_tensor).abs().max().item()))
                max_abs_diff_right = max(max_abs_diff_right, float((soup_tensor - right_tensor).abs().max().item()))

        copied: list[str] = []
        for path in sorted(left_dir.iterdir()):
            if not path.is_file() or path.suffix == ".safetensors":
                continue
            (output_dir / path.name).write_bytes(path.read_bytes())
            copied.append(path.name)

        index = left_dir / "model.safetensors.index.json"
        index_tensors = None
        if index.is_file():
            weight_map = json.loads(index.read_text(encoding="utf-8")).get("weight_map") or {}
            index_tensors = len(weight_map)
            if index_tensors != total_tensors:
                raise ValueError(
                    f"the copied index lists {index_tensors} tensors, the merge wrote {total_tensors}: a reload "
                    "would report missing or unexpected keys"
                )

        total_bytes = sum(path.stat().st_size for path in output_dir.iterdir() if path.is_file())
        elapsed = round(time.monotonic() - started, 1)
        return json.dumps(
            {
                "schema_version": "solbaxbench.g6_soup_merge.v1",
                "ok": True,
                "left": str(left_dir),
                "right": str(right_dir),
                "left_weight": left_weight,
                "right_weight": right_weight,
                "output": str(output_dir),
                "tensors": total_tensors,
                "index_tensors": index_tensors,
                "elements": total_elements,
                "shards": shard_reports,
                "metadata_files_copied": copied,
                "dtypes": sorted(dtypes),
                "max_abs_diff_vs_left": max_abs_diff_left,
                "max_abs_diff_vs_right": max_abs_diff_right,
                "output_bytes": total_bytes,
                "output_gib": round(total_bytes / (1024**3), 2),
                "container": {"cpu": MERGE_CPU, "memory_mib": MERGE_MEMORY_MIB, "gpu": None, "image": TRAINING_IMAGE},
                "elapsed_seconds": elapsed,
                "est_usd": cpu_cost_usd(elapsed),
                "merged_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            }
        )
    except Exception as error:  # noqa: BLE001 - the receipt is the only channel back to the host
        elapsed = round(time.monotonic() - started, 1)
        return json.dumps(
            {
                "schema_version": "solbaxbench.g6_soup_merge.v1",
                "ok": False,
                "left": plan.get("left"),
                "right": plan.get("right"),
                "output": plan.get("output"),
                "error": f"{type(error).__name__}: {error}"[:2000],
                "elapsed_seconds": elapsed,
                "est_usd": cpu_cost_usd(elapsed),
            }
        )
    finally:
        volume.commit()


def remote_merge(plan: dict) -> dict[str, Any]:
    """Run the merge from a host script and return the parsed receipt."""
    with app.run():
        return json.loads(merge_checkpoints.remote(plan))


def volume_entries(path: str) -> list[Any]:
    """List one volume directory from the host, or nothing when it does not exist."""
    rel = str(path).strip()
    prefix = f"{VOLUME_PATH}/"
    while rel.startswith(prefix):
        rel = rel[len(prefix):]
    rel = rel.strip("/")
    try:
        return list(volume.listdir(rel, recursive=False))
    except Exception as error:  # noqa: BLE001 - an absent directory holds nothing
        if type(error).__name__ in {"NotFoundError", "FileNotFoundError"}:
            return []
        raise


if __name__ == "__main__":  # pragma: no cover - the CLI is `scripts/run_g6_r3b_option_a.py`
    raise SystemExit("this module is called by scripts/run_g6_r3b_option_a.py, not run directly")
