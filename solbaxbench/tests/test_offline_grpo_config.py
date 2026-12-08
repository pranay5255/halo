"""CPU verification that both Halo Offline GRPO configs carry only declared keys and agree with runtime_settings.

No torch, no GPU, no Modal: the key set comes from Halo's own dataclass source (``scripts/halo_config_schema.py``),
so a typo like ``gradient_checkpointing_use_reentrant`` or an undeclared ``drop_degenerate_groups`` fails here instead
of after a checkpoint has been paid for.
"""

from __future__ import annotations

import hashlib
import json
from pathlib import Path
import unittest

import yaml

from scripts import halo_config_schema as schema
from scripts import runtime_settings as runtime

ROOT = Path(__file__).resolve().parents[1]
EVIDENCE = ROOT / "gate_evidence" / "G4" / "offline_grpo_config_cpu_check.json"
LORA_CONFIG = ROOT / "configs" / "gemma4-26b-a4b-solbaxbench-offline-grpo-nothink-lora.yaml"


class _NoDuplicatesLoader(yaml.SafeLoader):
    """A YAML loader that refuses a repeated key: ``safe_load`` would keep the last one silently."""


def _construct_mapping(loader, node, deep=False):
    mapping = {}
    for key_node, value_node in node.value:
        key = loader.construct_object(key_node, deep=deep)
        if key in mapping:
            raise AssertionError(f"duplicate key {key!r} in the YAML")
        mapping[key] = loader.construct_object(value_node, deep=deep)
    return mapping


_NoDuplicatesLoader.add_constructor(yaml.resolver.BaseResolver.DEFAULT_MAPPING_TAG, _construct_mapping)


def load_yaml(path: Path) -> dict:
    return yaml.load(path.read_text(encoding="utf-8"), Loader=_NoDuplicatesLoader)


class SchemaResolutionTest(unittest.TestCase):
    """What Halo's offline script accepts, read from its source instead of guessed."""

    @classmethod
    def setUpClass(cls):
        cls.resolved = schema.resolve()
        cls.accepted = set(cls.resolved["accepted_keys"]) | set(cls.resolved["external_keys"])

    def test_roots_are_the_four_dataclasses_the_script_parses(self):
        self.assertIn("halo.configs.grpo_offline.OfflineGRPOConfig", self.resolved["roots"])
        self.assertIn("halo.configs.grpo_offline.OfflineGRPOScriptArguments", self.resolved["roots"])

    def test_offline_config_fields_are_reachable(self):
        for key in (
            "max_prompt_length",
            "max_completion_length",
            "advantage_method",
            "loss_type",
            "kl_beta",
            "min_log_prob",
            "initial_min_log_prob",
            "drop_degenerate_groups",
        ):
            self.assertIn(key, self.resolved["accepted_keys"], key)
            self.assertEqual(self.resolved["accepted_keys"][key], "halo.configs.grpo_offline.OfflineGRPOConfig")

    def test_inherited_bundles_are_reachable(self):
        self.assertEqual(
            self.resolved["accepted_keys"]["use_chunked_grpo_logprobs"],
            "halo.configs.grpo.ChunkedLogprobsArguments",
        )

    def test_script_arguments_are_reachable(self):
        for key in ("chat_template", "force_chat_template", "dataset", "moe_balancing", "test_size"):
            self.assertEqual(
                self.resolved["accepted_keys"][key], "halo.configs.script_arguments.CommonScriptArguments"
            )
        self.assertEqual(
            self.resolved["accepted_keys"]["expert_parallel_size"],
            "halo.configs.parallelism_arguments.ParallelismArguments",
        )

    def test_init_false_field_is_not_a_key(self):
        self.assertNotIn("max_length", self.accepted)
        self.assertEqual(self.resolved["rejected_keys"]["max_length"]["reason"].split(":")[0], "field(init=False)")

    def test_class_vars_are_not_keys(self):
        self.assertIn("PROJECT_NAME", self.resolved["rejected_keys"])
        self.assertIn("RETIRED_CHOICES", self.resolved["rejected_keys"])

    def test_the_retired_and_on_policy_keys_are_not_on_the_offline_surface(self):
        # num_generations belongs to the on-policy rollout configs; the rollout_* knobs to the async trainers.
        self.assertNotIn("num_generations", self.accepted)
        self.assertNotIn("rollout_max_thinking_tokens", self.accepted)

    def test_the_flat_gradient_checkpointing_switch_is_not_declared(self):
        self.assertNotIn("gradient_checkpointing_use_reentrant", self.accepted)
        self.assertIn("gradient_checkpointing_kwargs", self.accepted)

    def test_every_external_base_has_a_recorded_field_list(self):
        for base in self.resolved["external_bases"]:
            self.assertIn(base, schema.EXTERNAL_FIELDS)


class ConfigFileTest(unittest.TestCase):
    """Both pinned YAML configs, key by key."""

    @classmethod
    def setUpClass(cls):
        cls.resolved = schema.resolve()
        cls.accepted = set(cls.resolved["accepted_keys"]) | set(cls.resolved["external_keys"])
        cls.settings = runtime.load_raw()

    def config(self, mode_name: str) -> dict:
        mode = self.settings["modes"][mode_name]
        return load_yaml(ROOT / mode["halo_config"])

    def test_zero_unknown_keys_in_the_thinking_on_config(self):
        data = self.config("thinking_on_capped")
        self.assertEqual(sorted(set(data) - self.accepted), [])

    def test_zero_unknown_keys_in_the_thinking_off_config(self):
        data = self.config("thinking_off")
        self.assertEqual(sorted(set(data) - self.accepted), [])

    def test_no_config_carries_the_flat_reentrant_switch(self):
        for mode_name in runtime.MODES:
            self.assertNotIn("gradient_checkpointing_use_reentrant", self.config(mode_name))

    def test_reentrant_gradient_checkpointing_is_the_nested_dict(self):
        for mode_name in runtime.MODES:
            data = self.config(mode_name)
            self.assertIs(data["gradient_checkpointing"], True)
            self.assertEqual(data["gradient_checkpointing_kwargs"], {"use_reentrant": True})

    def test_each_config_matches_the_shared_runtime_settings(self):
        for mode_name in runtime.MODES:
            mode = runtime.resolve_mode(mode_name)
            data = self.config(mode_name)
            expected = runtime.halo_yaml_expectations(mode)
            for key, value in expected.items():
                self.assertEqual(data[key], value, f"{mode_name}: {key}")

    def test_completion_budget_divides_between_thinking_and_answer(self):
        on = self.config("thinking_on_capped")
        off = self.config("thinking_off")
        self.assertEqual(on["max_completion_length"], 8192)
        self.assertEqual(off["max_completion_length"], 6144)
        self.assertEqual(on["max_prompt_length"], off["max_prompt_length"])

    def test_thinking_off_declares_no_enable_thinking_key(self):
        off = self.config("thinking_off")
        self.assertNotIn("enable_thinking", off)
        self.assertNotIn("thinking_token_budget", off)

    def test_the_training_pins_the_runbook_requires(self):
        for mode_name in runtime.MODES:
            data = self.config(mode_name)
            self.assertEqual(data["advantage_method"], "z_norm")
            self.assertEqual(data["loss_type"], "dapo")
            self.assertAlmostEqual(data["kl_beta"], 0.04)
            self.assertAlmostEqual(data["initial_min_log_prob"], -0.5)
            self.assertAlmostEqual(data["min_log_prob"], -3.0)
            self.assertIs(data["drop_degenerate_groups"], True)
            self.assertIs(data["use_chunked_grpo_logprobs"], True)
            self.assertEqual(data["attn_implementation"], "sdpa")
            self.assertEqual(data["moe_balancing"], "none")
            self.assertEqual(data["expert_parallel_size"], 4)
            self.assertAlmostEqual(data["learning_rate"], 5.0e-06)
            self.assertIs(data["save_only_model"], True)
            self.assertEqual(data["report_to"], "none")

    def test_each_config_pins_its_own_parity_template(self):
        """The trainer must render the file the parity replay proved, not the vendored upstream one."""
        parity_templates = self.settings["template"]["parity_templates"]
        for mode_name in runtime.MODES:
            with self.subTest(mode=mode_name):
                data = self.config(mode_name)
                self.assertEqual(data["chat_template"], parity_templates[mode_name]["halo_chat_template"])
                self.assertIs(data["force_chat_template"], True)
                self.assertNotEqual(data["chat_template"], self.settings["template"]["halo_chat_template"])
                # The deployed file keeps the name the sha256 pin in runtime_settings identifies.
                self.assertEqual(
                    Path(data["chat_template"]).name,
                    Path(parity_templates[mode_name]["path"]).name,
                )

    def test_the_model_revision_is_pinned_in_both_configs(self):
        for mode_name in runtime.MODES:
            data = self.config(mode_name)
            self.assertEqual(data["model_revision"], self.settings["model"]["model_revision"])
            self.assertEqual(len(data["model_revision"]), 40)


class RuntimeSettingsTest(unittest.TestCase):
    """The shared settings file is the single source of truth, and it validates."""

    def test_settings_validate(self):
        runtime.validate_settings(runtime.load_raw())

    def test_two_pinned_modes_with_their_arithmetic(self):
        on = runtime.resolve_mode("thinking_on_capped")
        off = runtime.resolve_mode("thinking_off")
        self.assertIs(on.enable_thinking, True)
        self.assertEqual(on.thinking_token_budget, 4096)
        self.assertEqual(on.max_answer_tokens, 4096)
        self.assertEqual(on.max_tokens, on.max_completion_length)
        self.assertIs(off.enable_thinking, False)
        self.assertIsNone(off.thinking_token_budget)
        self.assertEqual(off.max_tokens, off.max_completion_length)
        self.assertTrue(on.store_reasoning_content)
        self.assertFalse(off.store_reasoning_content)

    def test_vllm_field_names_are_halos(self):
        on = runtime.resolve_mode("thinking_on_capped")
        off = runtime.resolve_mode("thinking_off")
        self.assertEqual(on.vllm_request_fields()["chat_template_kwargs"], {"enable_thinking": True})
        self.assertEqual(on.vllm_request_fields()["thinking_token_budget"], 4096)
        self.assertNotIn("thinking_token_budget", off.vllm_request_fields())
        self.assertEqual(off.vllm_request_fields()["chat_template_kwargs"], {"enable_thinking": False})
        capture = runtime.request_fields(on, temperature=0.6, top_p=0.95, seed=0, capture_token_ids=True)
        # Halo's spelling for the server's own ids, not a client-side re-render.
        self.assertIs(capture["return_token_ids"], True)
        self.assertIs(capture["logprobs"], True)
        self.assertEqual(capture["top_logprobs"], 0)

    def test_vendored_template_is_byte_identical_to_halos(self):
        settings = runtime.load_raw()
        vendored = ROOT / settings["template"]["vendored_chat_template"]
        digest = hashlib.sha256(vendored.read_bytes()).hexdigest()
        self.assertEqual(digest, settings["template"]["sha256"])
        halo_template = runtime.HALO_ROOT / settings["template"]["halo_chat_template"]
        if halo_template.is_file():
            self.assertEqual(hashlib.sha256(halo_template.read_bytes()).hexdigest(), digest)

    def test_a_broken_completion_budget_is_refused(self):
        settings = json.loads(json.dumps(runtime.load_raw()))
        settings["modes"]["thinking_on_capped"]["max_completion_length"] = 6144
        with self.assertRaises(runtime.RuntimeSettingsError):
            runtime.validate_settings(settings)

    def test_a_thinking_budget_without_thinking_is_refused(self):
        settings = json.loads(json.dumps(runtime.load_raw()))
        settings["modes"]["thinking_off"]["thinking_token_budget"] = 512
        with self.assertRaises(runtime.RuntimeSettingsError):
            runtime.validate_settings(settings)

    def test_an_unknown_mode_is_refused(self):
        with self.assertRaises(runtime.RuntimeSettingsError):
            runtime.resolve_mode("thinking_maybe")

    def test_every_mode_pins_a_parity_template_of_its_own(self):
        settings = runtime.load_raw()
        parity_templates = settings["template"]["parity_templates"]
        self.assertEqual(sorted(parity_templates), sorted(runtime.MODES))
        hashes = set()
        for mode_name, entry in parity_templates.items():
            path = ROOT / entry["path"]
            self.assertTrue(path.is_file(), entry["path"])
            self.assertEqual(hashlib.sha256(path.read_bytes()).hexdigest(), entry["sha256"], mode_name)
            self.assertNotEqual(entry["sha256"], settings["template"]["sha256"], mode_name)
            hashes.add(entry["sha256"])
            self.assertNotEqual(entry["path"], settings["template"]["vendored_chat_template"], mode_name)
        self.assertEqual(len(hashes), len(runtime.MODES), "each mode needs its own file")

    def test_the_render_delta_workaround_is_gone(self):
        """No mode may train on a row it only claims is close enough."""
        for mode_name in runtime.MODES:
            mode = runtime.resolve_mode(mode_name)
            self.assertIs(mode.trainer_render_exact, True, mode_name)
            self.assertNotIn("trainer_render_note", runtime.load_raw()["modes"][mode_name])

    def test_a_mode_that_keeps_the_vendored_template_is_refused(self):
        settings = json.loads(json.dumps(runtime.load_raw()))
        settings["modes"]["thinking_off"]["chat_template"] = settings["template"]["vendored_chat_template"]
        with self.assertRaises(runtime.RuntimeSettingsError):
            runtime.validate_settings(settings)

    def test_a_mode_that_admits_a_render_delta_is_refused(self):
        settings = json.loads(json.dumps(runtime.load_raw()))
        settings["modes"]["thinking_off"]["trainer_render_exact"] = False
        with self.assertRaises(runtime.RuntimeSettingsError):
            runtime.validate_settings(settings)

    def test_a_tampered_parity_template_is_refused_by_its_hash(self):
        settings = json.loads(json.dumps(runtime.load_raw()))
        settings["template"]["parity_templates"]["thinking_on_capped"]["sha256"] = "0" * 64
        with self.assertRaises(runtime.RuntimeSettingsError) as caught:
            runtime.validate_settings(settings)
        self.assertIn("parity template", str(caught.exception))

    def test_a_reasoning_effort_outside_the_known_levels_is_refused(self):
        settings = json.loads(json.dumps(runtime.load_raw()))
        settings["modes"]["thinking_on_capped"]["reasoning_effort"] = "maximal"
        with self.assertRaises(runtime.RuntimeSettingsError):
            runtime.validate_settings(settings)

    def test_reasoning_effort_reaches_the_request_when_a_mode_pins_it(self):
        mode = runtime.resolve_mode("thinking_on_capped")
        self.assertIsNone(mode.reasoning_effort)
        self.assertNotIn("reasoning_effort", mode.vllm_request_fields())
        settings = json.loads(json.dumps(runtime.load_raw()))
        settings["modes"]["thinking_on_capped"]["reasoning_effort"] = "low"
        pinned = runtime.resolve_mode("thinking_on_capped", settings=settings)
        self.assertEqual(pinned.vllm_request_fields()["reasoning_effort"], "low")
        self.assertEqual(pinned.template_variables()["reasoning_effort"], "low")

    def test_the_parity_verdict_matches_its_evidence_artifact(self):
        settings = runtime.load_raw()
        recorded = json.loads((ROOT / settings["template"]["parity_verified"]["evidence"]).read_text(encoding="utf-8"))
        pinned = settings["template"]["parity_verified"]
        self.assertEqual(pinned["total"], recorded["total"])
        self.assertEqual(pinned["matched"], recorded["total_matched"])
        self.assertEqual(pinned["off"], recorded["off"])
        self.assertEqual(pinned["on_4096"], recorded["on_4096"])
        self.assertEqual(recorded["smoke_raw"], pinned["smoke_raw"])


class ConfigCheckEvidenceTest(unittest.TestCase):
    """The CPU audit artifact stays in sync with the resolver's own answer."""

    def test_evidence_file_agrees_with_the_schema(self):
        """The G4 artifact is hash-pinned in the ledger, so it is compared, never rewritten.

        It was generated before the G5 Option 2 LoRA config existed, and the one key that config added to the pinned
        external snapshot is TRL's own ``lora_r``. Everything the artifact recorded for the halo surface must still
        match exactly; the external surface may only have grown, by that one documented key.
        """
        self.assertTrue(EVIDENCE.is_file(), f"missing {EVIDENCE}; run scripts/halo_config_schema.py --output")
        recorded = json.loads(EVIDENCE.read_text(encoding="utf-8"))
        current = schema.build_report()
        self.assertEqual(recorded["accepted_halo_keys"], current["accepted_halo_keys"])
        self.assertEqual(recorded["rejected_keys"], current["rejected_keys"])
        self.assertEqual(
            set(current["accepted_external_keys"]) - set(recorded["accepted_external_keys"]), {"lora_r"}
        )
        self.assertEqual(
            set(recorded["accepted_external_keys"]) - set(current["accepted_external_keys"]), set()
        )
        self.assertEqual(current["accepted_key_count"], recorded["accepted_key_count"] + 1)
        self.assertIn("max_length", recorded["rejected_keys"])
        self.assertIn("accepted_external_keys", recorded)

    def test_evidence_records_both_configs(self):
        recorded = json.loads(EVIDENCE.read_text(encoding="utf-8"))
        configs = recorded.get("configs")
        self.assertIsInstance(configs, dict)
        self.assertEqual(sorted(configs), sorted(runtime.MODES))
        for mode_name, entry in configs.items():
            self.assertEqual(entry["unknown_keys"], [], mode_name)


class LoraConfigTest(unittest.TestCase):
    """G5 Option 2: attention PEFT plus native grouped expert LoRA, key by key against Halo's own surface.

    The LoRA arm is a second training arm, not a serving mode, so it is not in ``configs/runtime_settings.json`` and
    the pinned G4 artifact cannot carry it: ``gate_evidence/G5/lora_config_cpu_check.json`` does, by the same
    resolver, and this class holds that artifact and the file it describes together.
    """

    EVIDENCE = ROOT / "gate_evidence" / "G5" / "lora_config_cpu_check.json"

    @classmethod
    def setUpClass(cls):
        cls.resolved = schema.resolve()
        cls.accepted = set(cls.resolved["accepted_keys"]) | set(cls.resolved["external_keys"])
        cls.lora = load_yaml(LORA_CONFIG)
        cls.fullft = load_yaml(ROOT / runtime.load_raw()["modes"][runtime.THINKING_OFF]["halo_config"])

    def test_zero_unknown_keys(self):
        self.assertEqual(sorted(set(self.lora) - self.accepted), [])

    def test_the_evidence_artifact_matches_the_file(self):
        self.assertTrue(self.EVIDENCE.is_file(), "run scripts/g5_lora_report.py --stage config")
        recorded = json.loads(self.EVIDENCE.read_text(encoding="utf-8"))
        self.assertEqual(recorded["config"]["unknown_keys"], [])
        self.assertEqual(recorded["config"]["sha256"], hashlib.sha256(LORA_CONFIG.read_bytes()).hexdigest())
        self.assertEqual(recorded["verdict"], "PASS")

    def test_the_review_fixes_are_pinned(self):
        self.assertAlmostEqual(self.lora["kl_beta"], 0.05)
        self.assertEqual(self.lora["warmup_steps"], 2)
        self.assertEqual(self.lora["gradient_accumulation_steps"], 8)
        self.assertAlmostEqual(self.lora["learning_rate"], 2.0e-05)

    def test_the_model_template_and_objective_pins_match_the_full_ft_arm(self):
        for key in (
            "model_name_or_path",
            "model_revision",
            "attn_implementation",
            "moe_balancing",
            "chat_template",
            "force_chat_template",
            "expert_parallel_size",
            "max_prompt_length",
            "max_completion_length",
            "advantage_method",
            "loss_type",
            "initial_min_log_prob",
            "min_log_prob",
            "drop_degenerate_groups",
            "use_chunked_grpo_logprobs",
            "per_device_train_batch_size",
            "per_device_eval_batch_size",
            "save_only_model",
            "report_to",
            "seed",
        ):
            self.assertEqual(self.lora[key], self.fullft[key], key)
        self.assertEqual(self.lora["model_revision"], runtime.load_raw()["model"]["model_revision"])

    def test_the_lora_block_is_the_review_verified_one(self):
        self.assertIs(self.lora["use_peft"], True)
        self.assertEqual(self.lora["lora_r"], 64)
        self.assertEqual(self.lora["lora_r"] % 8, 0, "the grouped expert GEMM needs a rank that is a multiple of 8")
        self.assertEqual(self.lora["lora_alpha"], self.lora["lora_r"], "alpha = rank is the conservative choice")
        self.assertIs(self.lora["use_rslora"], True)
        self.assertEqual(self.lora["lora_dropout"], 0.0)
        self.assertNotIn("use_dora", self.lora, "DoRA is refused beside expert projections")
        self.assertAlmostEqual(self.lora["lora_alpha"] / self.lora["lora_r"] ** 0.5, 8.0)

    def test_the_targets_cover_both_halves(self):
        targets = set(self.lora["lora_target_modules"])
        self.assertEqual(targets, {"q_proj", "k_proj", "v_proj", "o_proj", "gate_proj", "up_proj", "down_proj"})
        self.assertEqual(targets & {"gate_proj", "up_proj", "down_proj"}, {"gate_proj", "up_proj", "down_proj"})

    def test_merge_on_save_is_on_so_the_checkpoint_is_directly_servable(self):
        self.assertIs(self.lora["merge_expert_lora_on_save"], True)
        self.assertEqual(
            self.resolved["accepted_keys"]["merge_expert_lora_on_save"],
            "halo.configs.parallelism_arguments.ParallelismArguments",
        )

    def test_the_g6_geometry_is_four_groups_per_optimizer_step(self):
        rows_per_step = (
            4 * self.lora["gradient_accumulation_steps"] * self.lora["per_device_train_batch_size"]
        )
        self.assertEqual(rows_per_step, 32)
        self.assertEqual(rows_per_step // 8, 4)

    def test_the_smoke_overrides_keep_one_group_per_step(self):
        import importlib.util

        spec = importlib.util.spec_from_file_location(
            "modal_train_solbaxbench", ROOT / "configs" / "modal_train_solbaxbench.py"
        )
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        text, _ = module.runtime_config(
            LORA_CONFIG.read_text(encoding="utf-8"),
            module.smoke_overrides(
                dataset_remote="/mnt/halo/solbaxbench/data/offline_grpo_smoke.jsonl",
                output_dir_remote="/mnt/halo/checkpoints/g5-smoke-nothink-lora",
                kl_beta=0.05,
            ),
            source_name=LORA_CONFIG.name,
        )
        effective = yaml.safe_load(text)
        self.assertEqual(sorted(set(effective) - self.accepted), [])
        self.assertEqual(sorted(set(effective) - set(self.lora)), ["max_steps"])
        self.assertEqual(effective["gradient_accumulation_steps"], 2)
        self.assertEqual(effective["max_steps"], 10)
        self.assertAlmostEqual(effective["kl_beta"], 0.05)
        self.assertIs(effective["use_peft"], True)
        self.assertEqual(effective["lora_r"], 64)
        self.assertEqual(effective["lora_target_modules"], self.lora["lora_target_modules"])


class G4InferenceReconciliationTest(unittest.TestCase):
    """``configs/g4_inference.json`` describes serving; every pin it shares must match the single source of truth."""

    @classmethod
    def setUpClass(cls):
        cls.settings = runtime.load_raw()
        cls.serving = json.loads((ROOT / "configs" / "g4_inference.json").read_text(encoding="utf-8"))

    def test_it_defers_to_the_shared_runtime_settings(self):
        self.assertEqual(self.serving["single_source_of_truth"], "configs/runtime_settings.json")

    def test_model_pins_agree(self):
        self.assertEqual(self.serving["model"]["hf_id"], self.settings["model"]["model_name_or_path"])
        self.assertEqual(self.serving["model"]["revision"], self.settings["model"]["model_revision"])
        self.assertEqual(self.serving["server"]["image"], self.settings["model"]["vllm_image"])

    def test_chat_template_agrees(self):
        self.assertEqual(
            self.serving["server"]["chat_template"], self.settings["template"]["vendored_chat_template"]
        )
        self.assertEqual(self.serving["server"]["chat_template_sha256"], self.settings["template"]["sha256"])

    def test_each_serving_mode_names_its_parity_template(self):
        parity_templates = self.settings["template"]["parity_templates"]
        served = self.serving["server"]["mode_chat_templates"]
        self.assertEqual(sorted(served), sorted(self.serving["mode_names"]))
        for serving_name, mode_name in self.serving["mode_names"].items():
            with self.subTest(mode=mode_name):
                entry = served[serving_name]
                self.assertEqual(entry["chat_template"], parity_templates[mode_name]["path"])
                self.assertEqual(entry["chat_template_sha256"], parity_templates[mode_name]["sha256"])
                self.assertEqual(entry["halo_chat_template"], parity_templates[mode_name]["halo_chat_template"])
                self.assertEqual(self.serving["thinking_modes"][serving_name]["chat_template"], entry["chat_template"])

    def test_two_arm_serving_file_is_the_vendored_one_by_rule(self):
        """Only the vendored file reads enable_thinking, so a two-arm server cannot serve the nothink copy."""
        self.assertIn("chat_template_rule", self.serving["server"])
        self.assertIn("two", self.serving["server"]["chat_template_rule"].lower())

    def test_thinking_modes_agree_on_budget_and_switch(self):
        mapped = self.serving["mode_names"]
        self.assertEqual(mapped, {"off": "thinking_off", "on_4096": "thinking_on_capped"})
        for serving_name, mode_name in mapped.items():
            mode = self.settings["modes"][mode_name]
            served = self.serving["thinking_modes"][serving_name]
            self.assertEqual(served["max_tokens"], mode["max_completion_length"], serving_name)
            self.assertEqual(served["thinking_token_budget"], mode["thinking_token_budget"], serving_name)
            self.assertEqual(
                served["chat_template_kwargs"], {"enable_thinking": mode["enable_thinking"]}, serving_name
            )

    def test_sampling_agrees(self):
        self.assertEqual(self.serving["sampling"]["pilot"]["top_p"], self.settings["rollout"]["top_p"])
        self.assertEqual(self.serving["sampling"]["pilot"]["temperature"], self.settings["rollout"]["temperature"])
        self.assertEqual(self.serving["sampling"]["pilot"]["n"], self.settings["rollout"]["num_generations"])
        self.assertEqual(self.serving["sampling"]["eval"]["top_p"], self.settings["evaluation"]["top_p"])
        self.assertEqual(
            self.serving["sampling"]["eval"]["temperature"], self.settings["evaluation"]["temperature"]
        )
        self.assertEqual(self.serving["sampling"]["eval"]["seeds"], self.settings["evaluation"]["seeds"])


if __name__ == "__main__":
    unittest.main()
