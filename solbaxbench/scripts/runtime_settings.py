"""The pinned runtime settings every SolBaxBench generation, scoring, evaluation and parity step reads.

``configs/runtime_settings.json`` is the single source of truth for the chat template, the two pinned generation
modes, the model revision and the sampling constants. Everything that renders a prompt, sends a vLLM request,
scores a completion or validates a Halo YAML config imports this module instead of restating a number, so the
generation budget, the trainer's ``max_completion_length`` and the evaluator can never drift apart.

Two modes are pinned for the G4 ``24x8`` A/B pilot. After the pilot, exactly one mode is locked for G5-G7 by
repointing ``default_mode`` at it.

Both mode names, and the field names sent to vLLM, are the ones Halo itself uses
(``halo/environments/rollouts/engine_wire.py``): a thinking cap is the top-level vLLM request field
``thinking_token_budget``, and the thinking switch travels nested as ``chat_template_kwargs={"enable_thinking": ...}``.
"""

from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass
import hashlib
import json
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[1]
SETTINGS_PATH = ROOT / "configs" / "runtime_settings.json"
HALO_ROOT = Path("/root/experiments/halo-private")

THINKING_ON_CAPPED = "thinking_on_capped"
THINKING_OFF = "thinking_off"
MODES: tuple[str, ...] = (THINKING_ON_CAPPED, THINKING_OFF)

# The YAML key Halo's parser reads for a pinned template, and the flag that makes it replace the checkpoint's own.
CHAT_TEMPLATE_KEY = "chat_template"
FORCE_CHAT_TEMPLATE_KEY = "force_chat_template"

# Every key a mode must carry; a missing one is a config bug, not a default to fall back on.
MODE_KEYS: tuple[str, ...] = (
    "label",
    "enable_thinking",
    "chat_template",
    "force_chat_template",
    "reasoning_parser",
    "thinking_token_budget",
    "max_answer_tokens",
    "max_tokens",
    "max_completion_length",
    "max_prompt_length",
    "store_reasoning_content",
    "halo_config",
    "trainer_render_exact",
)


class RuntimeSettingsError(ValueError):
    """A runtime settings file that cannot be used as the single source of truth."""


@dataclass(frozen=True)
class ModeSettings:
    """One pinned generation mode, resolved against the settings file it came from."""

    name: str
    label: str
    enable_thinking: bool
    chat_template: Path
    halo_chat_template: str
    force_chat_template: bool
    reasoning_parser: str
    thinking_token_budget: int | None
    max_answer_tokens: int
    max_tokens: int
    max_completion_length: int
    max_prompt_length: int
    store_reasoning_content: bool
    halo_config: Path
    trainer_render_exact: bool

    def vllm_request_fields(self, **overrides: Any) -> dict[str, Any]:
        """The mode-matched vLLM request body fields, exactly as Halo spells them.

        ``chat_template_kwargs`` always carries ``enable_thinking`` in both modes: the served template reads it,
        and leaving it off in ``thinking_on_capped`` would fall back to the template's own default instead of the
        pinned one.
        """
        fields: dict[str, Any] = {
            "max_tokens": self.max_tokens,
            "chat_template_kwargs": {"enable_thinking": self.enable_thinking},
        }
        if self.thinking_token_budget is not None:
            fields["thinking_token_budget"] = self.thinking_token_budget
        for key, value in overrides.items():
            if value is not None:
                fields[key] = value
        return fields

    def completion_message(self, content: str, reasoning_content: str | None) -> dict[str, str]:
        """The assistant message stored for this mode.

        ``store_reasoning_content`` decides whether a completion is stored as
        ``{"role": "assistant", "content": ..., "reasoning_content": ...}``. The template renders that reasoning as
        the ``<|channel>thought ... <channel|>`` block, so the trainer sees the same prompt the rollout saw. Foundry
        and White Circle only ever read ``content``.
        """
        message = {"role": "assistant", "content": content}
        if self.store_reasoning_content:
            message["reasoning_content"] = reasoning_content or ""
        return message


def load_raw(path: Path | None = None) -> dict[str, Any]:
    path = SETTINGS_PATH if path is None else path
    with open(path, encoding="utf-8") as handle:
        return json.load(handle)


def sha256_file(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def resolve_mode(name: str | None = None, settings: Mapping[str, Any] | None = None) -> ModeSettings:
    """Resolve one mode to absolute paths, validating the settings file first."""
    settings = load_raw() if settings is None else settings
    validate_settings(settings)
    modes = settings["modes"]
    chosen = settings["default_mode"] if name is None else name
    if chosen not in modes:
        raise RuntimeSettingsError(f"unknown mode {chosen!r}; pinned modes are {sorted(modes)}")
    mode = modes[chosen]
    return ModeSettings(
        name=chosen,
        label=mode["label"],
        enable_thinking=bool(mode["enable_thinking"]),
        chat_template=ROOT / mode["chat_template"],
        halo_chat_template=settings["template"]["halo_chat_template"],
        force_chat_template=bool(mode["force_chat_template"]),
        reasoning_parser=mode["reasoning_parser"],
        thinking_token_budget=mode["thinking_token_budget"],
        max_answer_tokens=int(mode["max_answer_tokens"]),
        max_tokens=int(mode["max_tokens"]),
        max_completion_length=int(mode["max_completion_length"]),
        max_prompt_length=int(mode["max_prompt_length"]),
        store_reasoning_content=bool(mode["store_reasoning_content"]),
        halo_config=ROOT / mode["halo_config"],
        trainer_render_exact=bool(mode["trainer_render_exact"]),
    )


def _is_int(value: Any) -> bool:
    return isinstance(value, int) and not isinstance(value, bool)


def validate_settings(settings: Mapping[str, Any]) -> None:
    """Every invariant the rest of the toolchain relies on. Raises ``RuntimeSettingsError`` on the first breach."""
    for key in ("schema_version", "model", "evaluation", "rollout", "template", "modes", "default_mode", "reward"):
        if key not in settings:
            raise RuntimeSettingsError(f"runtime settings is missing {key!r}")
    modes = settings["modes"]
    if set(modes) != set(MODES):
        raise RuntimeSettingsError(f"runtime settings must pin exactly the modes {list(MODES)}, got {sorted(modes)}")
    if settings["default_mode"] not in modes:
        raise RuntimeSettingsError(f"default_mode {settings['default_mode']!r} is not a pinned mode")

    model = settings["model"]
    revision = model.get("model_revision", "")
    if len(revision) != 40 or any(character not in "0123456789abcdef" for character in revision):
        raise RuntimeSettingsError("model_revision must be a 40-character lowercase hex commit SHA")
    if model.get("model_name_or_path") != "google/gemma-4-26B-A4B-it":
        raise RuntimeSettingsError("model_name_or_path must stay the pinned google/gemma-4-26B-A4B-it")
    for image in ("vllm_image", "trainer_image"):
        if not str(model.get(image, "")).startswith("public.ecr.aws/whitecircle/halo:"):
            raise RuntimeSettingsError(f"{image} must be a pinned public.ecr.aws/whitecircle/halo image")

    evaluation = settings["evaluation"]
    if list(evaluation["seeds"]) != [0, 1, 2]:
        raise RuntimeSettingsError("evaluation seeds must be the frozen [0, 1, 2]")
    for key in ("temperature", "top_p"):
        if not 0.0 < float(evaluation[key]) <= 1.0:
            raise RuntimeSettingsError(f"evaluation {key} must sit in (0, 1]")
    if int(settings["rollout"]["num_generations"]) != 8:
        raise RuntimeSettingsError("rollout num_generations must be the pinned 8")

    template = settings["template"]
    vendored = ROOT / template["vendored_chat_template"]
    if not vendored.is_file():
        raise RuntimeSettingsError(f"vendored chat template {template['vendored_chat_template']} does not exist")
    digest = sha256_file(vendored)
    if digest != template["sha256"]:
        raise RuntimeSettingsError(
            f"vendored chat template sha256 is {digest}, runtime settings pins {template['sha256']}"
        )
    halo_template = HALO_ROOT / template["halo_chat_template"]
    if halo_template.is_file() and sha256_file(halo_template) != digest:
        raise RuntimeSettingsError(
            f"vendored chat template no longer matches Halo's {halo_template} byte for byte"
        )

    for name, mode in modes.items():
        missing = [key for key in MODE_KEYS if key not in mode]
        if missing:
            raise RuntimeSettingsError(f"mode {name!r} is missing {missing}")
        for key in ("max_answer_tokens", "max_tokens", "max_completion_length", "max_prompt_length"):
            if not _is_int(mode[key]) or mode[key] < 1:
                raise RuntimeSettingsError(f"mode {name!r}: {key} must be a positive int")
        budget = mode["thinking_token_budget"]
        if budget is not None and (not _is_int(budget) or budget < 1):
            raise RuntimeSettingsError(f"mode {name!r}: thinking_token_budget must be a positive int or null")
        # One completion budget: generation, the trainer's max_completion_length and the evaluator all read this.
        if mode["max_tokens"] != mode["max_completion_length"]:
            raise RuntimeSettingsError(
                f"mode {name!r}: max_tokens ({mode['max_tokens']}) must equal max_completion_length "
                f"({mode['max_completion_length']}); generation and the trainer cannot disagree"
            )
        # The thinking cap plus the answer room is the whole turn.
        room = (budget or 0) + mode["max_answer_tokens"]
        if room != mode["max_tokens"]:
            raise RuntimeSettingsError(
                f"mode {name!r}: thinking_token_budget + max_answer_tokens ({room}) must equal max_tokens "
                f"({mode['max_tokens']})"
            )
        if mode["enable_thinking"] and budget is None:
            raise RuntimeSettingsError(f"mode {name!r}: thinking is on, so thinking_token_budget must be pinned")
        if not mode["enable_thinking"] and budget is not None:
            raise RuntimeSettingsError(
                f"mode {name!r}: thinking is off, so thinking_token_budget must be null (nothing reasons to cap)"
            )
        if bool(mode["force_chat_template"]) is not True:
            raise RuntimeSettingsError(f"mode {name!r}: force_chat_template must be true to pin the served template")
        if Path(mode["chat_template"]).name != Path(template["vendored_chat_template"]).name:
            raise RuntimeSettingsError(f"mode {name!r}: chat_template must be the vendored gemma4 effort template")
        yaml_path = ROOT / mode["halo_config"]
        if not yaml_path.is_file():
            raise RuntimeSettingsError(f"mode {name!r}: Halo config {mode['halo_config']} does not exist")
        if mode["reasoning_parser"] != "gemma4":
            raise RuntimeSettingsError(f"mode {name!r}: reasoning_parser must be the gemma4 parser")

    reward = settings["reward"]
    for key in ("unflagged_security_policies", "unflagged_quality_policies", "unflagged_repetition_policies"):
        if not _is_int(reward[key]) or reward[key] < 1:
            raise RuntimeSettingsError(f"reward {key} must be a positive int")
    if (reward["unflagged_security_policies"], reward["unflagged_quality_policies"], reward["unflagged_repetition_policies"]) != (
        12,
        4,
        1,
    ):
        raise RuntimeSettingsError("the G3 policy counts are 12 security, 4 quality and 1 repetition policy")
    if int(reward["min_group_size"]) < 2:
        raise RuntimeSettingsError("min_group_size must leave a GRPO advantage something to separate")


def halo_yaml_expectations(mode: ModeSettings) -> dict[str, Any]:
    """The YAML values a Halo Offline GRPO config must carry for this mode, keyed by Halo's own key names."""
    return {
        "model_name_or_path": load_raw()["model"]["model_name_or_path"],
        "max_prompt_length": mode.max_prompt_length,
        "max_completion_length": mode.max_completion_length,
        CHAT_TEMPLATE_KEY: mode.halo_chat_template,
        FORCE_CHAT_TEMPLATE_KEY: mode.force_chat_template,
    }


def mode_seeds(settings: Mapping[str, Any] | None = None) -> list[int]:
    settings = load_raw() if settings is None else settings
    return [int(seed) for seed in settings["evaluation"]["seeds"]]


def request_fields(
    mode: ModeSettings,
    *,
    temperature: float,
    top_p: float,
    seed: int | None = None,
    capture_token_ids: bool = False,
) -> dict[str, Any]:
    """The complete generation request body, one owner for the evaluator and the rollout generator.

    ``capture_token_ids`` asks for the server's own token ids in vLLM's spelling
    (``capture_request_fields`` in ``halo/environments/rollouts/engine_wire.py``): ``logprobs`` true with
    ``top_logprobs`` 0 recovers the sampled ids, and ``return_token_ids`` returns the server-rendered prompt and
    completion ids that the template-parity check compares against its own render.
    """
    fields = mode.vllm_request_fields(temperature=temperature, top_p=top_p, seed=seed)
    if capture_token_ids:
        fields["logprobs"] = True
        fields["top_logprobs"] = 0
        fields["return_token_ids"] = True
    return fields


def describe_modes(settings: Mapping[str, Any] | None = None) -> list[str]:
    """One line per pinned mode, for ``--help`` output and gate evidence."""
    settings = load_raw() if settings is None else settings
    lines: list[str] = []
    for name in MODES:
        mode = settings["modes"][name]
        budget = mode["thinking_token_budget"]
        lines.append(
            f"{name}: enable_thinking={mode['enable_thinking']} thinking_token_budget={budget} "
            f"max_tokens={mode['max_tokens']} max_completion_length={mode['max_completion_length']} "
            f"max_prompt_length={mode['max_prompt_length']} store_reasoning_content={mode['store_reasoning_content']}"
        )
    return lines
