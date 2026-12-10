"""Resolve the YAML keys Halo's offline GRPO script accepts, from Halo's own source, with no torch on the host.

``scripts/training/grpo/offline.py`` calls
``parse_script_args(OfflineGRPOScriptArguments, OfflineGRPOConfig, ModelArguments, ParallelismArguments)``, so a YAML
key is legal when one of those four dataclasses (or a base they inherit from) declares it. The GPU image would answer
this by importing the dataclasses, but the host venv has neither ``torch`` nor ``transformers``, and a config bug must
be caught before any GPU is billed. So this module parses the dataclass definitions out of the Halo checkout with
``ast`` and resolves the inheritance chain itself.

Two details the AST must get right, both of which have caught real configs:

- a field declared ``init=False`` is not a YAML key at all, only a runtime attribute the trainer writes
  (``OfflineGRPOConfig.max_length``);
- a ``ClassVar`` is not a key either (``PROJECT_NAME``, ``RETIRED_CHOICES``).

Bases outside the Halo checkout (``TrainingArguments``, TRL's ``ModelConfig``) cannot be parsed without installing
them. Their keys come from a pinned, hand-verified snapshot in ``EXTERNAL_FIELDS``; when the libraries *are*
importable, the live dataclasses are read instead and the snapshot is ignored. The report records which keys resolved
through which path, so a key that only the snapshot vouches for is visible rather than silently trusted.
"""

from __future__ import annotations

import argparse
import ast
from dataclasses import dataclass, field
import hashlib
import json
from pathlib import Path
import sys
from typing import Any, Iterable, Mapping

if __package__:
    from . import runtime_settings as runtime
else:  # pragma: no cover - script invocation
    import runtime_settings as runtime

ROOT = Path(__file__).resolve().parents[1]
HALO_ROOT = Path("/root/experiments/halo-private")

# The four dataclasses the offline script parses, by module and class name.
OFFLINE_ROOTS: tuple[tuple[str, str], ...] = (
    ("halo.configs.grpo_offline", "OfflineGRPOScriptArguments"),
    ("halo.configs.grpo_offline", "OfflineGRPOConfig"),
    ("halo.configs.script_arguments", "ModelArguments"),
    ("halo.configs.parallelism_arguments", "ParallelismArguments"),
)

# The four dataclasses ``scripts/training/distillation/self_distill.py`` hands to ``parse_script_args``: the SDPO/SDPG
# arms' YAML surface. ``trl.SFTConfig`` is TRL's, not Halo's, so it resolves through ``EXTERNAL_FIELDS`` like
# ``TrainingArguments`` does; the cross cycle's SDPO configs are audited against this set exactly as the offline GRPO
# ones are audited against the four above.
SELF_DISTILL_ROOTS: tuple[tuple[str, str], ...] = (
    ("halo.configs.distillation", "SelfDistillScriptArguments"),
    ("trl", "SFTConfig"),
    ("halo.configs.script_arguments", "ModelArguments"),
    ("halo.configs.parallelism_arguments", "ParallelismArguments"),
)

# Field names of the external bases, hand-verified against transformers' ``TrainingArguments`` and TRL's
# ``ModelConfig`` (the versions the pinned Halo images ship). Only keys SolBaxBench configs use, or a Halo recipe in
# this checkout uses, are listed: the snapshot exists to refuse unknown keys, not to widen what may be written.
EXTERNAL_FIELDS: dict[str, tuple[str, ...]] = {
    "TrainingArguments": (
        "adam_beta1",
        "adam_beta2",
        "adam_epsilon",
        "auto_find_batch_size",
        "average_tokens_across_devices",
        "batch_eval_metrics",
        "bf16",
        "bf16_full_eval",
        "dataloader_drop_last",
        "dataloader_num_workers",
        "dataloader_persistent_workers",
        "dataloader_pin_memory",
        "dataloader_prefetch_factor",
        "ddp_backend",
        "ddp_find_unused_parameters",
        "ddp_timeout",
        "debug",
        "deepspeed",
        "disable_tqdm",
        "do_eval",
        "do_train",
        "eval_accumulation_steps",
        "eval_delay",
        "eval_do_concat_batches",
        "eval_on_start",
        "eval_steps",
        "eval_strategy",
        "fp16",
        "fp16_backend",
        "fp16_full_eval",
        "fsdp",
        "fsdp_config",
        "full_determinism",
        "gradient_accumulation_steps",
        "gradient_checkpointing",
        "gradient_checkpointing_kwargs",
        "greater_is_better",
        "hub_always_push",
        "hub_model_id",
        "hub_private_repo",
        "hub_strategy",
        "hub_token",
        "ignore_data_skip",
        "include_for_metrics",
        "include_inputs_for_metrics",
        "include_num_input_tokens_seen",
        "include_tokens_per_second",
        "label_names",
        "learning_rate",
        "length_column_name",
        "load_best_model_at_end",
        "log_level",
        "logging_dir",
        "logging_first_step",
        "logging_nan_inf_filter",
        "logging_steps",
        "logging_strategy",
        "lr_scheduler_kwargs",
        "lr_scheduler_type",
        "max_grad_norm",
        "max_steps",
        "metric_for_best_model",
        "neftune_noise_alpha",
        "num_train_epochs",
        "optim",
        "optim_args",
        "optim_target_modules",
        "output_dir",
        "overwrite_output_dir",
        "past_index",
        "per_device_eval_batch_size",
        "per_device_train_batch_size",
        "prediction_loss_only",
        "push_to_hub",
        "ray_scope",
        "remove_unused_columns",
        "report_to",
        "resume_from_checkpoint",
        "run_name",
        "save_on_each_node",
        "save_only_model",
        "save_safetensors",
        "save_steps",
        "save_strategy",
        "save_total_limit",
        "seed",
        "skip_memory_metrics",
        "tf32",
        "torch_compile",
        "torch_compile_backend",
        "torch_compile_mode",
        "use_cpu",
        "use_liger_kernel",
        "warmup_ratio",
        "warmup_steps",
        "weight_decay",
    ),
    "ModelConfig": (
        "attn_implementation",
        "lora_alpha",
        "lora_bias",
        "lora_dropout",
        # lora_r is TRL's own rank field (default 16); Halo reads it as model_config.lora_r when it builds the
        # LoraConfig and the ExpertLoraSpec, and never declares it itself. Added for the G5 Option 2 LoRA config,
        # which is the first SolBaxBench config to name a rank.
        "lora_r",
        "lora_task_type",
        "lora_target_modules",
        "model_name_or_path",
        "model_revision",
        "torch_dtype",
        "trust_remote_code",
        "use_dora",
        "use_peft",
        "use_rslora",
    ),
    # ``self_distill.py`` parses ``trl.SFTConfig``, so an SDPO/SDPG YAML's training keys are SFTConfig's, which is
    # TrainingArguments plus the SFT-only fields listed here. Only the SFT-specific keys a SolBaxBench config names are
    # snapshotted; a key this tuple does not carry is refused, which is the point of a snapshot.
    "SFTConfig": (
        "completion_only_loss",
        "dataset_kwargs",
        "dataset_text_field",
        "max_length",
        "packing",
        "padding_free",
    ),
}

# ``SFTConfig`` subclasses ``TrainingArguments``, so its surface is both. With TRL unimportable on the host the
# inheritance is spelled out here rather than walked, and the union is what an SDPO YAML is audited against.
EXTERNAL_FIELDS["SFTConfig"] = EXTERNAL_FIELDS["SFTConfig"] + EXTERNAL_FIELDS["TrainingArguments"]


class HaloSchemaError(RuntimeError):
    """The Halo checkout could not be read, or a root class was not found."""


@dataclass(frozen=True)
class FieldSpec:
    """One declared dataclass attribute."""

    name: str
    annotation: str
    declared_in: str
    init: bool
    is_class_var: bool

    @property
    def is_key(self) -> bool:
        return self.init and not self.is_class_var


@dataclass
class ClassSpec:
    """One dataclass parsed from source."""

    name: str
    module: str
    bases: tuple[str, ...]
    fields: dict[str, FieldSpec] = field(default_factory=dict)


def _annotation_text(node: ast.expr | None) -> str:
    if node is None:
        return ""
    return ast.unparse(node)


def _is_class_var(node: ast.expr | None) -> bool:
    if node is None:
        return False
    text = ast.unparse(node)
    return text.startswith("ClassVar") or text.startswith("typing.ClassVar")


def _field_kwargs(value: ast.expr | None) -> dict[str, ast.expr] | None:
    """The keyword arguments of a ``field(...)`` call, or ``None`` for a plain default."""
    if not isinstance(value, ast.Call):
        return None
    name = value.func
    called = name.id if isinstance(name, ast.Name) else getattr(name, "attr", "")
    if called != "field":
        return None
    return {keyword.arg: keyword.value for keyword in value.keywords if keyword.arg}


def _has_dataclass_decorator(node: ast.ClassDef) -> bool:
    for decorator in node.decorator_list:
        target = decorator.func if isinstance(decorator, ast.Call) else decorator
        name = target.id if isinstance(target, ast.Name) else getattr(target, "attr", "")
        if name == "dataclass":
            return True
    return False


def _module_name(path: Path, halo_root: Path) -> str:
    relative = path.relative_to(halo_root).with_suffix("")
    parts = list(relative.parts)
    if parts and parts[-1] == "__init__":
        parts = parts[:-1]
    return ".".join(parts)


def collect_classes(halo_root: Path = HALO_ROOT) -> dict[str, ClassSpec]:
    """Every ``@dataclass`` in the Halo package, keyed by its unique name and by module-qualified name."""
    if not halo_root.is_dir():
        raise HaloSchemaError(f"Halo checkout not found at {halo_root}")
    classes: dict[str, ClassSpec] = {}
    by_module: dict[str, str] = {}
    for path in sorted((halo_root / "halo").rglob("*.py")):
        module = _module_name(path, halo_root)
        try:
            tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
        except SyntaxError as error:  # pragma: no cover - a broken checkout is not a config bug
            raise HaloSchemaError(f"cannot parse {path}: {error}") from error
        for node in tree.body:
            if not isinstance(node, ast.ClassDef):
                continue
            if not _has_dataclass_decorator(node):
                # A plain class still resolves as a base (ValidatedConfig carries methods, no fields), so it is
                # registered under its bare name without ever overriding a dataclass of the same name.
                classes.setdefault(node.name, ClassSpec(name=node.name, module=module, bases=()))
                continue
            spec = ClassSpec(
                name=node.name,
                module=module,
                bases=tuple(
                    base.id if isinstance(base, ast.Name) else getattr(base, "attr", "")
                    for base in node.bases
                    if isinstance(base, (ast.Name, ast.Attribute))
                ),
            )
            for statement in node.body:
                if not isinstance(statement, ast.AnnAssign) or not isinstance(statement.target, ast.Name):
                    continue
                name = statement.target.id
                kwargs = _field_kwargs(statement.value)
                init = True
                if kwargs and "init" in kwargs:
                    init = ast.literal_eval(kwargs["init"]) is not False
                spec.fields[name] = FieldSpec(
                    name=name,
                    annotation=_annotation_text(statement.annotation),
                    declared_in=f"{module}.{node.name}",
                    init=init,
                    is_class_var=_is_class_var(statement.annotation),
                )
            qualified = f"{module}.{node.name}"
            classes[qualified] = spec
            classes[node.name] = spec
            by_module[qualified] = node.name
    if not classes:
        raise HaloSchemaError(f"no dataclasses found under {halo_root / 'halo'}")
    return classes


def _lookup(classes: dict[str, ClassSpec], base: str, module: str) -> ClassSpec | None:
    """Resolve a base name, preferring a class in the same module over a same-named one elsewhere."""
    same_module = classes.get(f"{module}.{base}")
    if same_module is not None:
        return same_module
    return classes.get(base)


def resolve(roots: tuple[tuple[str, str], ...] = OFFLINE_ROOTS, halo_root: Path = HALO_ROOT) -> dict[str, Any]:
    """Resolve the full key set of a trainer script's YAML surface.

    A root the checkout does not declare but ``EXTERNAL_FIELDS`` records is an external root -- TRL's ``SFTConfig`` in
    the self-distillation set -- and contributes its snapshot exactly as an external base does.
    """
    classes = collect_classes(halo_root)
    fields: dict[str, FieldSpec] = {}
    reachable_classes: list[str] = []
    external_bases: set[str] = set()
    unresolved: set[str] = set()
    visited: set[str] = set()
    queue: list[tuple[str, str]] = list(roots)
    while queue:
        module, name = queue.pop()
        qualified = f"{module}.{name}"
        spec = classes.get(qualified) or classes.get(name)
        if spec is None:
            if name in EXTERNAL_FIELDS:
                external_bases.add(name)
                continue
            unresolved.add(qualified)
            continue
        # Keyed on the resolved class, not the module: one module declares many of the bases below.
        key = f"{spec.module}.{spec.name}"
        if key in visited:
            continue
        visited.add(key)
        reachable_classes.append(key)
        for field_spec in spec.fields.values():
            existing = fields.get(field_spec.name)
            # A subclass re-declaring a base field wins: it is the default the parser builds.
            if existing is None or existing.declared_in != field_spec.declared_in:
                fields[field_spec.name] = field_spec
        for base in spec.bases:
            if _lookup(classes, base, spec.module) is None:
                external_bases.add(base)
            else:
                queue.append((spec.module, base))
    if unresolved:
        raise HaloSchemaError(f"root classes not found in the checkout: {sorted(unresolved)}")

    accepted_halo = {name for name, spec in fields.items() if spec.is_key}
    rejected = {
        name: {
            "declared_in": spec.declared_in,
            "annotation": spec.annotation,
            "reason": "ClassVar, not a field" if spec.is_class_var else "field(init=False): a runtime attribute, not a YAML key",
        }
        for name, spec in fields.items()
        if not spec.is_key
    }
    snapshot_keys: set[str] = set()
    live_external = False
    for base in sorted(external_bases):
        recorded = EXTERNAL_FIELDS.get(base)
        if recorded is None:
            raise HaloSchemaError(
                f"base {base!r} is outside the Halo checkout and has no recorded field list; add it to EXTERNAL_FIELDS"
            )
        snapshot_keys.update(recorded)
    live = _installed_external_fields(external_bases)
    if live:
        live_external = True
        external_keys = set(live)
    else:
        external_keys = snapshot_keys

    return {
        "halo_root": str(halo_root),
        "roots": [f"{module}.{name}" for module, name in roots],
        "reachable_classes": sorted(reachable_classes),
        "external_bases": sorted(external_bases),
        "external_source": "installed libraries" if live_external else "EXTERNAL_FIELDS snapshot",
        "accepted_keys": {name: fields[name].declared_in for name in sorted(accepted_halo)},
        "external_keys": sorted(external_keys),
        "rejected_keys": rejected,
        "accepted_key_count": len(accepted_halo) + len(external_keys),
    }


def _installed_external_fields(bases: set[str]) -> dict[str, set[str]] | None:
    """The live dataclass fields when ``transformers``/``trl`` are importable, else ``None``."""
    resolved: dict[str, set[str]] = {}
    try:
        from dataclasses import fields as dataclass_fields

        from transformers import TrainingArguments
    except Exception:  # noqa: BLE001 - any import failure means the CPU host cannot read the live dataclasses
        return None
    resolved["TrainingArguments"] = {spec.name for spec in dataclass_fields(TrainingArguments)}
    if "ModelConfig" in bases:
        try:
            from trl import ModelConfig
        except Exception:  # noqa: BLE001 - TRL absent while transformers present: fall back to the snapshot
            return None
        resolved["ModelConfig"] = {spec.name for spec in dataclass_fields(ModelConfig)}
    return resolved


def declared_but_unreachable(halo_root: Path = HALO_ROOT) -> dict[str, str]:
    """Halo keys declared somewhere in the package but outside the offline script's surface."""
    classes = collect_classes(halo_root)
    reachable = resolve(halo_root=halo_root)["accepted_keys"]
    unreachable: dict[str, str] = {}
    for spec in {id(spec): spec for spec in classes.values()}.values():
        for name, field_spec in spec.fields.items():
            if name in reachable or not field_spec.is_key:
                continue
            unreachable.setdefault(name, field_spec.declared_in)
    return dict(sorted(unreachable.items()))


def _config_audit(accepted_halo: Mapping[str, str], external_keys: Iterable[str]) -> dict[str, Any]:
    """Per config file: every key's provenance, and any key Halo would refuse."""
    import yaml

    accepted_external = set(external_keys)
    audit: dict[str, Any] = {}
    for mode_name, mode in runtime.load_raw()["modes"].items():
        path = ROOT / mode["halo_config"]
        data = yaml.safe_load(path.read_text(encoding="utf-8")) or {}
        keys: dict[str, Any] = {}
        unknown: list[str] = []
        for key in sorted(data):
            if key in accepted_halo:
                keys[key] = {"source": "halo", "declared_in": accepted_halo[key]}
            elif key in accepted_external:
                keys[key] = {"source": "external", "declared_in": "TrainingArguments/ModelConfig"}
            else:
                unknown.append(key)
                keys[key] = {"source": "undeclared", "declared_in": None}
        audit[mode_name] = {
            "path": mode["halo_config"],
            "key_count": len(data),
            "unknown_keys": unknown,
            "keys": keys,
        }
    return audit


def audit_config_file(path: Path, *, halo_root: Path = HALO_ROOT) -> dict[str, Any]:
    """The same per-key audit for one YAML file outside the ``configs/runtime_settings.json`` modes registry.

    The G5 Option 2 LoRA config is a second arm, not a serving mode, so it is not in that registry and the pinned G4
    artifact (``gate_evidence/G4/offline_grpo_config_cpu_check.json``, hash-pinned in the ledger) cannot carry it.
    This function gives it the identical verdict on the identical key set.
    """
    import yaml

    resolved = resolve(halo_root=halo_root)
    accepted_halo = resolved["accepted_keys"]
    accepted_external = set(resolved["external_keys"])
    data = yaml.safe_load(path.read_text(encoding="utf-8")) or {}
    keys: dict[str, Any] = {}
    unknown: list[str] = []
    for key in sorted(data):
        if key in accepted_halo:
            keys[key] = {"source": "halo", "declared_in": accepted_halo[key]}
        elif key in accepted_external:
            keys[key] = {"source": "external", "declared_in": "TrainingArguments/ModelConfig"}
        else:
            unknown.append(key)
            keys[key] = {"source": "undeclared", "declared_in": None}
    try:
        display = str(path.resolve().relative_to(ROOT))
    except ValueError:  # pragma: no cover - an absolute path outside the workspace
        display = str(path)
    return {
        "path": display,
        "sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
        "key_count": len(data),
        "unknown_keys": unknown,
        "keys": keys,
        "accepted_key_count": resolved["accepted_key_count"],
    }


def build_report(halo_root: Path = HALO_ROOT) -> dict[str, Any]:
    """The audit artifact: every key the offline YAML may carry, the ones it may not, and both configs' verdicts."""
    resolved = resolve(halo_root=halo_root)
    return {
        "schema_version": "solbaxbench.halo_offline_config_check.v1",
        "method": (
            "ast parse of the Halo checkout's @dataclass declarations, resolving the inheritance chain of the four "
            "dataclasses scripts/training/grpo/offline.py hands to parse_script_args; no torch, transformers or GPU "
            "needed on the host"
        ),
        "halo_root": resolved["halo_root"],
        "roots": resolved["roots"],
        "reachable_classes": resolved["reachable_classes"],
        "external_bases": resolved["external_bases"],
        "external_key_source": resolved["external_source"],
        "accepted_key_count": resolved["accepted_key_count"],
        "accepted_halo_keys": resolved["accepted_keys"],
        "accepted_external_keys": resolved["external_keys"],
        "rejected_keys": resolved["rejected_keys"],
        "configs": _config_audit(resolved["accepted_keys"], resolved["external_keys"]),
        "declared_but_unreachable_example": {
            key: declared
            for key, declared in declared_but_unreachable(halo_root).items()
            if key.startswith("rollout_") or key in {"packed_microbatch_tokens", "balance_rank_tokens", "rlrr_mode"}
        },
        "notes": [
            "OfflineGRPOConfig.max_length is field(init=False): the trainer writes pipeline parallelism's row length "
            "there, so it must never appear in a YAML.",
            "PROJECT_NAME and RETIRED_CHOICES are ClassVars, not keys.",
            "gradient_checkpointing_use_reentrant is NOT a key; the reentrant switch is the nested "
            "gradient_checkpointing_kwargs: {use_reentrant: true}.",
            "num_generations, use_chunked_grpo_logprobs, moe_balancing and expert_parallel_size are declared by Halo "
            "(num_generations only by the on-policy rollout configs), so only the first, a harness setting, stays in "
            "configs/runtime_settings.json rather than a YAML.",
        ],
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--halo-root", type=Path, default=HALO_ROOT)
    parser.add_argument("--output", type=Path, help="Write the JSON report atomically to this path.")
    args = parser.parse_args(argv)
    report = build_report(args.halo_root)
    text = json.dumps(report, indent=2) + "\n"
    if args.output is None:
        sys.stdout.write(text)
        return 0
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(text, encoding="utf-8")
    sys.stdout.write(f"wrote {args.output} ({report['accepted_key_count']} accepted keys)\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
