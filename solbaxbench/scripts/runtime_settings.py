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

Each mode also pins its own **parity template** (``configs/templates/gemma4-*-offline.jinja``): the vendored upstream
file renders the generation prompt correctly but not the completed turn, so a trainer render of a rollout row used to
repeat a ``<|think|>`` block, a newline before ``<channel|>`` and a newline after the closing ``<turn|>`` that the
engine never sampled. :func:`render_conversation` is the one renderer, and :func:`assert_row_parity` the one gate:
a row that does not reproduce the engine's own sampled text byte for byte is refused, not trained on.
"""

from __future__ import annotations

from collections.abc import Mapping, Sequence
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

# Gemma 4's turn structure, spelled once. The parity templates and the checks below all read these, so a typo cannot
# quietly become a different boundary than the engine samples.
BOS = "<bos>"
THOUGHT_OPEN = "<|channel>thought"
THOUGHT_CLOSE = "<channel|>"
MODEL_TURN = "<|turn>model\n"
TURN_END = "<turn|>"
EMPTY_THOUGHT_BLOCK = f"{THOUGHT_OPEN}\n{THOUGHT_CLOSE}"

# The effort levels the vendored template knows how to phrase.
REASONING_EFFORTS: tuple[str, ...] = ("low", "medium", "high")

# Every key a mode must carry; a missing one is a config bug, not a default to fall back on.
MODE_KEYS: tuple[str, ...] = (
    "label",
    "enable_thinking",
    "chat_template",
    "halo_chat_template",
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
    "reasoning_effort",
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
    template_sha256: str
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
    reasoning_effort: str | None

    def template_variables(self) -> dict[str, Any]:
        """The variables the parity template needs beyond ``messages``, ``add_generation_prompt`` and ``bos_token``."""
        return {"enable_thinking": self.enable_thinking, "reasoning_effort": self.reasoning_effort}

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
        if self.reasoning_effort is not None:
            # vLLM's own top-level field: the served template phrases it, and the trainer's render reads it off the row.
            fields["reasoning_effort"] = self.reasoning_effort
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
    parity = settings["template"]["parity_templates"][chosen]
    return ModeSettings(
        name=chosen,
        label=mode["label"],
        enable_thinking=bool(mode["enable_thinking"]),
        chat_template=ROOT / mode["chat_template"],
        template_sha256=parity["sha256"],
        halo_chat_template=mode["halo_chat_template"],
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
        reasoning_effort=mode["reasoning_effort"],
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

    # Each mode renders with its own parity copy of that file. The pins are checked against the registry, not against
    # a wildcard: a mode silently rendering the vendored file again is exactly the drift this file exists to stop.
    parity_templates = template.get("parity_templates")
    if not isinstance(parity_templates, Mapping) or set(parity_templates) != set(MODES):
        raise RuntimeSettingsError(f"template.parity_templates must pin exactly the modes {list(MODES)}")
    for name, parity in parity_templates.items():
        for key in ("path", "sha256", "halo_chat_template"):
            if not parity.get(key):
                raise RuntimeSettingsError(f"parity template {name!r} is missing {key!r}")
        parity_path = ROOT / parity["path"]
        if not parity_path.is_file():
            raise RuntimeSettingsError(f"parity template {name!r} {parity['path']} does not exist")
        if parity_path.resolve() == vendored.resolve():
            raise RuntimeSettingsError(f"parity template {name!r} must be its own file, not the vendored one")
        parity_digest = sha256_file(parity_path)
        if parity_digest != parity["sha256"]:
            raise RuntimeSettingsError(
                f"parity template {name!r} hashes to {parity_digest}, runtime settings pins {parity['sha256']}"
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
        if mode["chat_template"] != parity_templates[name]["path"]:
            raise RuntimeSettingsError(
                f"mode {name!r}: chat_template must be the pinned parity template "
                f"{parity_templates[name]['path']}, not {mode['chat_template']}"
            )
        if mode["halo_chat_template"] != parity_templates[name]["halo_chat_template"]:
            raise RuntimeSettingsError(
                f"mode {name!r}: halo_chat_template must be {parity_templates[name]['halo_chat_template']}"
            )
        # The render-delta era is over: the parity template reproduces the engine's turn, so no mode may fall back to
        # "close enough" and train on a row the rollout did not sample.
        if bool(mode["trainer_render_exact"]) is not True:
            raise RuntimeSettingsError(
                f"mode {name!r}: trainer_render_exact must be true; the parity template reproduces the sampled turn"
            )
        effort = mode["reasoning_effort"]
        if effort is not None and effort not in REASONING_EFFORTS:
            raise RuntimeSettingsError(
                f"mode {name!r}: reasoning_effort must be null or one of {list(REASONING_EFFORTS)}"
            )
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
            f"max_prompt_length={mode['max_prompt_length']} store_reasoning_content={mode['store_reasoning_content']} "
            f"reasoning_effort={mode['reasoning_effort']} chat_template={mode['chat_template']}"
        )
    return lines


# --- One renderer, one row-parity gate ---------------------------------------------------------------


def _raise_template_exception(message: str) -> None:
    """What ``tokenizer.apply_chat_template`` hands a template as ``raise_exception``."""
    raise RuntimeSettingsError(message)


def template_source(mode: ModeSettings | str | None = None) -> str:
    """The parity template's source for a mode (its own file, never the vendored one)."""
    if isinstance(mode, str) or mode is None:
        mode = resolve_mode(mode)
    path = mode.chat_template
    if not path.is_file():
        raise RuntimeSettingsError(f"parity template for {mode.name!r} is missing at {path}")
    source = path.read_text(encoding="utf-8")
    digest = hashlib.sha256(source.encode("utf-8")).hexdigest()
    if digest != mode.template_sha256:
        raise RuntimeSettingsError(
            f"parity template for {mode.name!r} hashes to {digest}, runtime settings pins {mode.template_sha256}"
        )
    return source


def render_conversation(
    mode: ModeSettings,
    messages: Sequence[Mapping[str, Any]],
    *,
    add_generation_prompt: bool,
    bos_token: str = BOS,
    source: str | None = None,
    overrides: Mapping[str, Any] | None = None,
) -> str:
    """Render one conversation with a mode's parity template, exactly as ``tokenizer.apply_chat_template`` would.

    transformers compiles chat templates with ``trim_blocks`` and ``lstrip_blocks`` on, so matching those flags is the
    point: the same source, the same variables and the same flags as the trainer and the served engine.
    """
    try:
        import jinja2
    except ImportError as error:  # pragma: no cover - jinja2 is a dev dependency of this repo
        raise RuntimeSettingsError("jinja2 is required to render the chat template") from error
    environment = jinja2.Environment(trim_blocks=True, lstrip_blocks=True)
    template = environment.from_string(template_source(mode) if source is None else source)
    variables: dict[str, Any] = {"tools": None, **mode.template_variables()}
    if overrides:
        variables.update(overrides)
    return template.render(
        messages=list(messages),
        add_generation_prompt=add_generation_prompt,
        bos_token=bos_token,
        raise_exception=_raise_template_exception,
        **variables,
    )


def sampled_text(record: Mapping[str, Any]) -> str | None:
    """The engine's own sampled text, token by token, when the rollout recorded it.

    ``capture_token_ids`` asks vLLM for ``logprobs``, and ``choice.logprobs.content[*].token`` carries every sampled
    token's string in order: concatenated, it is the exact turn the policy wrote, before any reasoning parser cleaned
    it. ``tokens`` is the same list under the name a saved rollout row uses.
    """
    tokens = record.get("tokens")
    if isinstance(tokens, Sequence) and not isinstance(tokens, (str, bytes)) and tokens:
        return "".join(str(token) for token in tokens)
    logprobs = record.get("logprobs")
    if isinstance(logprobs, Mapping):
        entries = logprobs.get("content")
        if isinstance(entries, Sequence) and entries:
            return "".join(str(entry.get("token", "")) for entry in entries if isinstance(entry, Mapping))
    return None


def split_sampled_text(text: str, *, enable_thinking: bool, truncated: bool = False) -> tuple[str, str]:
    """``(answer, reasoning)`` out of one sampled turn, keeping every character the engine wrote.

    A reasoning parser strips the whitespace it finds at the channel and answer boundaries, so a row rebuilt from
    ``content``/``reasoning_content`` loses tokens. Splitting the raw turn at the structural markers instead keeps
    them, which is what makes the trainer's render byte-identical to the rollout.

    ``truncated`` is for a turn the engine cut at its token cap: it carries no stop token to remove, because the model
    never got to write one.
    """
    body = text[len(BOS) :] if text.startswith(BOS) else text
    if enable_thinking:
        opened = f"{THOUGHT_OPEN}\n"
        if not body.startswith(opened):
            raise RuntimeSettingsError(
                f"a thinking-on turn must open on {opened!r}, got {body[:48]!r}"
            )
        closed = body.rfind(THOUGHT_CLOSE)
        if closed < 0:
            raise RuntimeSettingsError(f"a thinking-on turn carries no {THOUGHT_CLOSE!r} close marker")
        reasoning = body[len(opened) : closed]
        answer = body[closed + len(THOUGHT_CLOSE) :]
    else:
        answer = body[len(EMPTY_THOUGHT_BLOCK) :] if body.startswith(EMPTY_THOUGHT_BLOCK) else body
        if THOUGHT_OPEN in answer:
            raise RuntimeSettingsError("a thinking-off turn must carry no open thought channel")
        reasoning = ""
    for suffix in (TURN_END + "\n", TURN_END):
        if answer.endswith(suffix):
            return answer[: -len(suffix)], reasoning
    if truncated:
        return answer, reasoning
    raise RuntimeSettingsError(f"a sampled turn must end on the {TURN_END!r} stop token")


def boundary_faithful_completion(
    *,
    mode: ModeSettings,
    content: str,
    reasoning_content: str = "",
    sampled_text: str | None = None,
    truncated: bool = False,
) -> tuple[str, str]:
    """``(content, reasoning_content)`` for one rollout, exact at both parser boundaries.

    The engine's sampled text wins whenever it was recorded; a record without it falls back to the parser's own
    fields, and :func:`assert_row_parity` then holds those to the row instead. ``store_reasoning_content`` decides
    whether reasoning travels to the trainer at all.
    """
    if sampled_text is not None:
        content, reasoning = split_sampled_text(
            sampled_text, enable_thinking=mode.enable_thinking, truncated=truncated
        )
        if mode.enable_thinking:
            reasoning_content = reasoning
        elif reasoning:
            raise RuntimeSettingsError("a thinking-off turn reported reasoning; the mode stores none")
    if not mode.store_reasoning_content:
        reasoning_content = ""
    return content, reasoning_content


def assert_row_parity(
    mode: ModeSettings,
    prompt_messages: Sequence[Mapping[str, Any]],
    content: str,
    reasoning_content: str = "",
    *,
    sampled_text: str | None = None,
    truncated: bool = False,
) -> dict[str, Any]:
    """Fail closed unless the trainer's row is the rollout's prompt plus exactly the tokens the engine sampled.

    The row is rendered with the mode's parity template; its completion half must open on the thought boundary the
    engine generated from and end on the stop token, with no templated character the engine never wrote. When the
    sampled text is known, one differing character is enough to refuse the row.

    ``truncated`` covers the one turn a template cannot reproduce on its own: a completion cut at the token cap
    stopped mid-answer, so its row renders the sampled text plus the stop token the model never got to write. That is
    recorded in the answer, not silently accepted.
    """
    message = mode.completion_message(content, reasoning_content)
    prompt_text = render_conversation(mode, prompt_messages, add_generation_prompt=True)
    row_text = render_conversation(mode, [*prompt_messages, message], add_generation_prompt=False)
    if not row_text.startswith(prompt_text):
        raise RuntimeSettingsError(
            f"mode {mode.name!r}: the trainer row does not extend the prompt it was sampled from"
        )
    turn = row_text[len(prompt_text) :]
    if mode.enable_thinking:
        if not turn.startswith(f"{THOUGHT_OPEN}\n"):
            raise RuntimeSettingsError(
                f"mode {mode.name!r}: the row's turn must open on {THOUGHT_OPEN + chr(10)!r}, got {turn[:48]!r}"
            )
        if THOUGHT_CLOSE not in turn:
            raise RuntimeSettingsError(
                f"mode {mode.name!r}: the row's turn must close the thought channel before the answer"
            )
    elif THOUGHT_OPEN in turn:
        # The closed empty block is the generation prompt's own tail, which row_text.startswith(prompt_text) just
        # proved; a further thought channel in the turn is a channel the engine never sampled.
        raise RuntimeSettingsError(
            f"mode {mode.name!r}: a thinking-off turn must carry no thought channel, got {turn[:48]!r}"
        )
    if not turn.endswith(TURN_END):
        raise RuntimeSettingsError(
            f"mode {mode.name!r}: the row's turn must end on the {TURN_END!r} stop token it was sampled with"
        )
    stop_token_rendered = False
    if sampled_text is not None:
        expected = sampled_text
        if truncated and not sampled_text.endswith(TURN_END):
            expected = sampled_text + TURN_END
            stop_token_rendered = True
        if turn != expected:
            index = next(
                (position for position, (left, right) in enumerate(zip(turn, expected)) if left != right),
                min(len(turn), len(expected)),
            )
            raise RuntimeSettingsError(
                f"mode {mode.name!r}: the row's turn diverges from the sampled turn at character {index}: "
                f"{turn[index:index + 40]!r} against {expected[index:index + 40]!r}"
            )
    return {
        "prompt_characters": len(prompt_text),
        "turn_characters": len(turn),
        "render_exact": sampled_text is not None,
        "stop_token_rendered": stop_token_rendered,
    }
