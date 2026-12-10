"""CPU tests for the Meta Cycle harness: the inherited ledger, the three MG4 runners, and the two firewalls.

Nothing here needs a GPU, Foundry, the White Circle API or the Meta API. What is tested is what a paid run would
otherwise be the first to discover:

1. **The ledger's inheritance is real.** ``MG1``-``MG3`` claim the frozen ``FG1``-``FG3`` artifacts, so every hash they
   pin is recomputed here and cross-checked against ``final_gates.json``; ``MG4`` is ``IN_PROGRESS`` with its three
   milestones, ``MG5``-``MG8`` are ``LOCKED``, and the Cycle 1 (70) and Final Cycle (32) pin sets still verify with zero
   mismatches, which is what "untouched provenance" has to mean.
2. **The three runners are importable and shaped as documented.** The Modal app's name and its six GPU functions, the
   Muse Glimmer serving flags (reasoning parser, template, prefix caching, ``chat_template_kwargs``), the dense-vs-FullFT
   container shapes, and both host scripts' ``main``.
3. **The KL parser reads every step field.** ``_parse_step_metrics`` is the whole MG7 deliverable's input.
4. **The template renders the turn the trainer trains.** ``Reasoning strength: low.`` / ``medium.`` and
   ``<|start|>assistant to=self<|message|>…<|eom|><|start|>assistant to=user<|message|>…<|eot|>``, plus the parity
   check refusing a row that does not re-render.
5. **The leakage guard is structural.** The held-out aggregate view cannot carry a completion, and the two guards are
   named constants rather than prose.
"""

from __future__ import annotations

import hashlib
import json
from pathlib import Path
import tempfile
import unittest

from scripts import modal_mg_runner as mg_modal
from scripts import run_mg4_glimmer_baselines as mg4
from scripts import run_mg4_spark_shootout as spark

ROOT = Path(__file__).resolve().parents[1]
LEDGER_PATH = ROOT / "meta_gates.json"
CYCLE_ONE_PATH = ROOT / "gates.json"
FINAL_PATH = ROOT / "final_gates.json"

MUSE_TEMPLATE = ROOT.parent / "jinja-templates" / "muse-glimmer" / "muse-glimmer-reasoning-effort.jinja"

# The frozen artifacts MG1-MG3 inherit, with the gate that owns them.
INHERITED_EVIDENCE = {
    "MG1": ("FG1", ["splits/final_family_split.json"]),
    "MG2": (
        "FG2",
        [
            "gate_evidence/FG2/gold_gate_report.json",
            "gate_evidence/FG2/dataset_manifest.json",
            "data/final/train.jsonl",
            "data/final/val.jsonl",
            "data/final/heldout.jsonl",
        ],
    ),
    "MG3": (
        "FG3",
        [
            "policies/solidity_policies.json",
            "gate_evidence/FG3/policy_check.json",
            "gate_evidence/FG3/wc_calibration_report.json",
        ],
    ),
}


def _sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def _ledger() -> dict:
    return json.loads(LEDGER_PATH.read_text(encoding="utf-8"))


def _gate(ledger: dict, gate_id: str) -> dict:
    return next(gate for gate in ledger["gates"] if gate["gate_id"] == gate_id)


def _modal_decorators(function_name: str) -> dict:
    """The keyword arguments of one ``@app.function(...)`` decorator, read off the module's AST.

    Modal replaces a decorated function with its own ``Function`` object, so ``inspect.getsource`` cannot see it; the
    source of the module can, and that is the thing a reviewer reads anyway.
    """
    import ast

    source = (ROOT / "scripts" / "modal_mg_runner.py").read_text(encoding="utf-8")
    tree = ast.parse(source)
    for node in tree.body:
        if not isinstance(node, ast.FunctionDef) or node.name != function_name:
            continue
        for decorator in node.decorator_list:
            if isinstance(decorator, ast.Call):
                return {
                    keyword.arg: (
                        keyword.value.value
                        if isinstance(keyword.value, ast.Constant)
                        else ast.unparse(keyword.value)
                    )
                    for keyword in decorator.keywords
                    if keyword.arg
                }
    return {}


class TestMetaLedger(unittest.TestCase):
    """The Meta ledger exists, inherits the Final Cycle's freezes, and stops where it says it stops."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.ledger = _ledger()
        cls.final_ledger = json.loads(FINAL_PATH.read_text(encoding="utf-8"))
        cls.final_hashes = {
            entry["path"]: entry["sha256"]
            for gate in cls.final_ledger["gates"]
            for entry in gate["required_evidence"]
        }
        cycle_one = json.loads(CYCLE_ONE_PATH.read_text(encoding="utf-8"))
        cls.approved_hashes = {
            entry["path"]: entry["sha256"]
            for gate in cycle_one["gates"] + cls.final_ledger["gates"]
            for entry in gate["required_evidence"]
            if entry.get("sha256")
        }

    def test_the_ledger_declares_the_meta_track_and_the_pinned_model(self):
        self.assertTrue(LEDGER_PATH.is_file())
        self.assertEqual(self.ledger["schema_version"], "solbaxbench.meta_gates.v1")
        target = self.ledger["target_configuration"]
        self.assertEqual(target["primary_track"], "ft-meta")
        self.assertEqual(target["primary_model_hub_id"], "meta-models/Muse-Glimmer-30B")
        self.assertEqual(target["primary_model_revision"], "1297fd7dfeac4598948a5d15886968435c81c2b7")
        self.assertIn("MuseGlimmerForConditionalGeneration", target["architecture"])
        self.assertIn("Dense", target["architecture"])
        self.assertEqual(self.ledger["cycle_1_ledger"], "gates.json")
        self.assertEqual(self.ledger["final_cycle_ledger"], "final_gates.json")
        self.assertEqual(self.ledger["human_reviewer"], "pranay5255")

    def test_the_comparison_is_apples_to_apples_on_the_frozen_final_cycle(self):
        comparison = self.ledger["target_configuration"]["comparison"]
        self.assertEqual(comparison["reference_model_hub_id"], "google/gemma-4-26B-A4B-it")
        self.assertEqual(comparison["reference_model_revision"], "4d7ae4984b7db7de8f8457170b3f1a419ee76d52")
        self.assertEqual(
            comparison["shared_frozen_datasets"],
            ["data/final/train.jsonl", "data/final/val.jsonl", "data/final/heldout.jsonl"],
        )
        self.assertEqual(comparison["shared_white_circle_condition"], "halo-grpo")
        self.assertEqual(comparison["shared_white_circle_policies"], 17)
        self.assertEqual(comparison["shared_eval_seeds_val_heldout"], [0, 1, 2])
        for path in comparison["shared_frozen_datasets"]:
            with self.subTest(path=path):
                self.assertIn(path, self.final_hashes)

    def test_the_meta_reasoning_contract_is_pinned(self):
        target = self.ledger["target_configuration"]
        self.assertEqual(target["chat_template"], "jinja-templates/muse-glimmer/muse-glimmer-reasoning-effort.jinja")
        self.assertEqual(target["assistant_message_template"], "<|start|>assistant")
        self.assertEqual(target["reasoning_end_token"], "<|eom|>")
        self.assertEqual(target["reasoning_parser"], "muse_glimmer")
        self.assertEqual(target["max_tokens"], 8192)
        self.assertFalse(target["use_liger_kernel"])
        self.assertEqual(target["white_circle_pacing_events_per_second"], 8.5)

    def test_mg1_to_mg3_are_inherited_pass_gates(self):
        for gate_id, (source, _paths) in INHERITED_EVIDENCE.items():
            with self.subTest(gate=gate_id):
                gate = _gate(self.ledger, gate_id)
                self.assertEqual(gate["status"], "PASS")
                self.assertEqual(gate["inherited_from"], source)
                self.assertFalse(gate["conditional_pass_allowed"])

    def test_every_inherited_hash_recomputes_and_matches_the_final_cycle(self):
        checked = 0
        for gate_id, (source_gate, paths) in INHERITED_EVIDENCE.items():
            gate = _gate(self.ledger, gate_id)
            listed = {entry["path"]: entry["sha256"] for entry in gate["required_evidence"]}
            self.assertEqual(sorted(listed), sorted(paths), f"{gate_id} lists different evidence than MT lists")
            for path in paths:
                with self.subTest(gate=gate_id, path=path):
                    self.assertTrue((ROOT / path).is_file(), path)
                    self.assertEqual(_sha256(ROOT / path), listed[path])
                    # 100% of the inherited hashes must equal the approved pin for the same file: the Final Cycle
                    # ledger for the FG1-FG3 artifacts, the Cycle 1 ledger for G3's policy file.
                    self.assertIn(path, self.approved_hashes)
                    self.assertEqual(listed[path], self.approved_hashes[path])
                    checked += 1
        self.assertEqual(checked, 9)

    def test_mg4_has_its_three_milestones_and_valid_evidence_hashes(self):
        gate = _gate(self.ledger, "MG4")
        self.assertIn(gate["status"], ("IN_PROGRESS", "PENDING_HUMAN_REVIEW", "PASS"))
        self.assertTrue(gate["blocks_paid_gpu"])
        self.assertEqual(gate["task_ids"], ["MT4.1", "MT4.2", "MT4.3"])
        milestones = {entry["task_id"]: entry for entry in gate["milestones"]}
        self.assertEqual(sorted(milestones), ["MT4.1", "MT4.2", "MT4.3"])
        self.assertEqual(milestones["MT4.1"]["endpoint"], "https://api.meta.ai/v1/chat/completions")
        self.assertIn("FG4/base_variance_pilot.json", milestones["MT4.2"]["pilot_task_ids_source"])
        self.assertEqual(milestones["MT4.3"]["gpu"], "1 x 1 H200")
        for entry in gate["required_evidence"]:
            self.assertTrue(entry["path"].startswith(("gate_evidence/MG4/", "eval_results/meta/")))
            if gate["status"] in ("PENDING_HUMAN_REVIEW", "PASS"):
                self.assertEqual(_sha256(ROOT / entry["path"]), entry["sha256"])

    def test_mg5_to_mg8_respect_sequential_gate_order(self):
        order = [f"MG{index}" for index in range(1, 9)]
        self.assertEqual([gate["gate_id"] for gate in self.ledger["gates"]], order)
        statuses = {gate["gate_id"]: gate["status"] for gate in self.ledger["gates"]}
        for prev_id, cur_id in zip(order, order[1:]):
            with self.subTest(gate=cur_id):
                if statuses[prev_id] != "PASS":
                    self.assertEqual(statuses[cur_id], "LOCKED")

    def test_the_meta_arms_are_the_documented_ones(self):
        arms = _gate(self.ledger, "MG6")["arms"]
        self.assertEqual(arms[0], "mg_sdpo_direct_wc_spark")
        for arm in ("mg_grpo_r1", "mg_grpo_r2", "mg_vanilla_sdpg", "mg_wc_multiset_unanchored",
                    "mg_wc_multiset_anchored", "mg_wc_spark_anchored"):
            self.assertIn(arm, arms)
        self.assertIn("mg_grpo_r3", arms)

    def test_every_task_names_a_real_gate_and_every_gate_has_tasks(self):
        gate_ids = {gate["gate_id"] for gate in self.ledger["gates"]}
        task_gates = {task["gate_id"] for task in self.ledger["tasks"]}
        self.assertEqual(task_gates, gate_ids)
        for gate in self.ledger["gates"]:
            self.assertTrue(gate["task_ids"], gate["gate_id"])
            self.assertEqual(
                {task["task_id"] for task in self.ledger["tasks"] if task["gate_id"] == gate["gate_id"]},
                set(gate["task_ids"]),
            )


class TestProvenanceIsUntouched(unittest.TestCase):
    """Cycle 1 and the Final Cycle keep every pinned hash, and the Meta ledger adds nothing to them."""

    def test_the_cycle_1_ledger_still_verifies_70_pins_with_zero_mismatches(self):
        ledger = json.loads(CYCLE_ONE_PATH.read_text(encoding="utf-8"))
        entries = [
            (entry["path"], entry["sha256"])
            for gate in ledger["gates"]
            for entry in gate["required_evidence"]
            if entry.get("sha256")
        ]
        self.assertEqual(len(entries), 70)
        mismatches = [
            (path, pinned, _sha256(ROOT / path))
            for path, pinned in entries
            if not (ROOT / path).is_file() or _sha256(ROOT / path) != pinned
        ]
        self.assertEqual(mismatches, [])

    def test_the_final_cycle_ledger_still_verifies_32_pins_with_zero_mismatches(self):
        ledger = json.loads(FINAL_PATH.read_text(encoding="utf-8"))
        entries = [
            (entry["path"], entry["sha256"])
            for gate in ledger["gates"]
            for entry in gate["required_evidence"]
            if entry.get("sha256")
        ]
        self.assertEqual(len(entries), 32)
        mismatches = [
            (path, pinned, _sha256(ROOT / path))
            for path, pinned in entries
            if not (ROOT / path).is_file() or _sha256(ROOT / path) != pinned
        ]
        self.assertEqual(mismatches, [])

    def test_the_meta_cycle_writes_only_under_its_own_gate_and_eval_dirs(self):
        ledger = _ledger()
        inherited = [path for _gate_id, (_source, paths) in INHERITED_EVIDENCE.items() for path in paths]
        for gate in ledger["gates"]:
            for entry in gate["required_evidence"]:
                path = entry["path"]
                with self.subTest(gate=gate["gate_id"], path=path):
                    if gate["gate_id"] in INHERITED_EVIDENCE:
                        # An inherited gate pins the frozen file and writes nothing of its own.
                        self.assertIn(path, inherited)
                        self.assertIsNotNone(entry["sha256"])
                    else:
                        self.assertTrue(path.startswith(("gate_evidence/MG", "eval_results/meta/")), path)
                        self.assertNotIn(path, inherited)


class TestHarnessImports(unittest.TestCase):
    """The three runners import cleanly and expose the documented entry points."""

    def test_modal_runner_exposes_its_app_images_and_functions(self):
        self.assertEqual(mg_modal.app.name, "solbaxbench-mg-runner")
        self.assertEqual(mg_modal.VOLUME_NAME, "halo-runs")
        self.assertEqual(mg_modal.MODEL_ID, "meta-models/Muse-Glimmer-30B")
        self.assertEqual(mg_modal.MODEL_REVISION, "1297fd7dfeac4598948a5d15886968435c81c2b7")
        self.assertEqual(mg_modal.H200_USD_PER_GPU_SECOND, 0.001386)
        self.assertEqual(mg_modal.VLLM_IMAGE, "public.ecr.aws/whitecircle/halo:vllm-0.32.0-1.3.0")
        self.assertEqual(mg_modal.TRAINING_IMAGE, "public.ecr.aws/whitecircle/halo:hopper-1.3.0")
        self.assertEqual(mg_modal.BLACKWELL_TRAINING_IMAGE, "public.ecr.aws/whitecircle/halo:blackwell-1.3.0")
        # Modal replaces a decorated function with its own Function object, which is not callable from the host:
        # what has to be true is that it exists, belongs to this app, and can be called through .remote.
        for name in (
            "rollout_batch",
            "eval_batch",
            "train_grpo_h200x4",
            "train_sdpo_h200x4",
            "train_grpo_b200x4",
            "train_sdpo_b200x4",
            "verify_muse_automodel_reload",
            "read_volume_text",
            "write_volume_file",
            "ensure_volume_dirs",
        ):
            with self.subTest(function=name):
                function = getattr(mg_modal, name)
                self.assertTrue(hasattr(function, "remote"), name)
                self.assertEqual(function.app.name, "solbaxbench-mg-runner")
        for name in ("upload_file", "fetch_volume_rows", "remote_call", "render_runtime_config"):
            with self.subTest(helper=name):
                self.assertTrue(callable(getattr(mg_modal, name)))

    def test_the_container_shapes_are_the_documented_ones(self):
        for name, gpu in (
            ("rollout_batch", "H200"),
            ("eval_batch", "H200"),
            ("train_grpo_h200x4", "H200:4"),
            ("train_sdpo_h200x4", "H200:4"),
            ("train_grpo_b200x4", "B200:4"),
            ("train_sdpo_b200x4", "B200:4"),
            ("verify_muse_automodel_reload", "H200"),
        ):
            with self.subTest(function=name):
                decorators = _modal_decorators(name)
                self.assertTrue(decorators, name)
                self.assertEqual(decorators["gpu"], gpu)
                self.assertIn("volumes", decorators)
                self.assertIn("timeout", decorators)
        self.assertEqual(_modal_decorators("train_grpo_b200x4")["image"], "blackwell_training_image")
        self.assertEqual(_modal_decorators("train_sdpo_b200x4")["image"], "blackwell_training_image")
        self.assertEqual(_modal_decorators("train_grpo_h200x4")["image"], "training_image")
        self.assertEqual(_modal_decorators("rollout_batch")["image"], "vllm_image")
        self.assertEqual(_modal_decorators("eval_batch")["image"], "vllm_image")

    def test_the_serving_command_carries_the_glimmer_flags(self):
        import inspect

        source = inspect.getsource(mg_modal._generate)
        for flag in (
            '"--reasoning-parser", "muse_glimmer"',
            '"--chat-template", REMOTE_TEMPLATE',
            '"--enable-prefix-caching"',
            '"--max-model-len"',
            '"--max-num-seqs"',
        ):
            with self.subTest(flag=flag):
                self.assertIn(flag, source)
        body = inspect.getsource(mg_modal._request_body)
        for field in ('"chat_template_kwargs"', '"reasoning_effort"', '"logprobs": True', '"top_logprobs": 0',
                      '"return_token_ids": True'):
            with self.subTest(field=field):
                self.assertIn(field, body)
        row = inspect.getsource(mg_modal._row_from_payload)
        self.assertIn('"reasoning_content"', row)
        self.assertIn('"content"', row)
        self.assertIn('completion_tokens_details', row)

    def test_the_training_images_overlay_the_local_halo_checkout(self):
        import inspect

        self.assertIn("_with_halo_overlay", inspect.getsource(mg_modal))
        self.assertTrue(mg_modal.GLIMMER_TEMPLATE.is_file())
        self.assertEqual(
            mg_modal.GLIMMER_TEMPLATE_REL, "jinja-templates/muse-glimmer/muse-glimmer-reasoning-effort.jinja"
        )
        self.assertEqual(mg_modal.TRAINER_SCRIPTS["grpo"], "/workspace/scripts/training/grpo/offline.py")
        self.assertEqual(mg_modal.TRAINER_SCRIPTS["sdpo"], "/workspace/scripts/training/distillation/self_distill.py")

    def test_the_two_host_runners_expose_main(self):
        self.assertTrue(callable(spark.main))
        self.assertTrue(callable(mg4.main))
        self.assertEqual(spark.API_URL, "https://api.meta.ai/v1/chat/completions")
        self.assertEqual(spark.MODEL, "muse-spark-1.3")
        self.assertEqual(spark.DEFAULT_MAX_TOKENS, 16384)
        self.assertEqual(spark.DEFAULT_CONCURRENCY, 6)
        self.assertEqual((spark.TEMPERATURE, spark.TOP_P), (0.6, 0.95))
        self.assertEqual(spark.API_KEY_NAME, "META_MUSE_API_KEY")

    def test_neither_runner_reads_a_secret_out_of_git(self):
        import inspect

        for module in (spark, mg4):
            with self.subTest(module=module.__name__):
                self.assertNotIn("WHITECIRCLE_API_KEY=", inspect.getsource(module))
        source = inspect.getsource(spark)
        # The key is read from the environment or the ignored .env, and redacted out of any error body.
        self.assertIn("load_env_file()", source)
        self.assertIn("_redact", source)


class TestMetricParser(unittest.TestCase):
    """``_parse_step_metrics`` is MG7's whole input, so every field of it is pinned here."""

    def test_a_full_step_line_yields_every_field(self):
        line = (
            'step {"loss": 0.75, "kl": 0.125, "kl_loss": 0.03125, "positive_kl_mean": 0.5, '
            '"negative_kl_mean": 0.25, "reference_kl": 0.0625, "opd_loss": 0.1875, "sft_loss": 0.9375, '
            '"grad_norm": 2.5, "learning_rate": 1e-06, "epoch": 0.5, "step": 7}'
        )
        metrics = mg_modal._parse_step_metrics(line)
        self.assertEqual(
            metrics,
            {
                "loss": 0.75,
                "kl": 0.125,
                "kl_loss": 0.03125,
                "positive_kl_mean": 0.5,
                "negative_kl_mean": 0.25,
                "reference_kl": 0.0625,
                "opd_loss": 0.1875,
                "sft_loss": 0.9375,
                "grad_norm": 2.5,
                "learning_rate": 1e-06,
                "epoch": 0.5,
                "step": 7.0,
            },
        )

    def test_the_four_headline_fields_are_read_on_their_own(self):
        metrics = mg_modal._parse_step_metrics('{"loss": 1.5, "kl": 0.25, "grad_norm": 3.0, "opd_loss": 0.125}')
        self.assertEqual(metrics, {"loss": 1.5, "kl": 0.25, "grad_norm": 3.0, "opd_loss": 0.125})

    def test_a_python_literal_line_is_accepted(self):
        metrics = mg_modal._parse_step_metrics("{'loss': 2.0, 'kl': 0.5, 'epoch': 1}")
        self.assertEqual(metrics, {"loss": 2.0, "kl": 0.5, "epoch": 1.0})

    def test_numeric_strings_are_converted(self):
        metrics = mg_modal._parse_step_metrics('{"loss": "0.25", "grad_norm": "12.5"}')
        self.assertEqual(metrics, {"loss": 0.25, "grad_norm": 12.5})

    def test_a_line_without_a_step_metric_is_not_a_step(self):
        for line in (
            "",
            "starting training",
            '{"optimizer": "adamw", "warmup_steps": 2}',
            '{"model_name_or_path": "meta-models/Muse-Glimmer-30B"}',
            "no braces at all",
        ):
            with self.subTest(line=line):
                self.assertIsNone(mg_modal._parse_step_metrics(line))

    def test_the_metric_series_keeps_each_field_in_step_order(self):
        steps = [
            {"seconds": 1.0, "loss": 1.0, "kl": 0.4},
            {"seconds": 2.0, "loss": 0.8, "kl": 0.3, "grad_norm": 2.0},
        ]
        series = mg_modal._metric_series(steps)
        self.assertEqual(series["loss"], [1.0, 0.8])
        self.assertEqual(series["kl"], [0.4, 0.3])
        self.assertEqual(series["grad_norm"], [2.0])


class TestMuseGlimmerTemplate(unittest.TestCase):
    """The pinned template states the level and closes both segments, and parity refuses a drifting row."""

    PROMPT = [
        {"role": "system", "content": "You are an experienced Solidity smart contract engineer."},
        {"role": "user", "content": "Implement `Foo` to the spec."},
    ]

    def test_the_template_file_is_the_one_the_ledger_pins(self):
        self.assertTrue(MUSE_TEMPLATE.is_file())
        ledger = _ledger()
        self.assertEqual(ledger["target_configuration"]["chat_template"], mg_modal.GLIMMER_TEMPLATE_REL)

    def test_each_level_renders_its_own_reasoning_strength(self):
        for effort in ("low", "medium"):
            with self.subTest(effort=effort):
                rendered = mg4.render_muse_row(self.PROMPT, reasoning_effort=effort, add_generation_prompt=True)
                self.assertIn(f"Reasoning strength: {effort}.", rendered)
                self.assertTrue(rendered.endswith("<|start|>assistant"))
                self.assertIn("<|start|>system<|message|>", rendered)
                self.assertIn("<|start|>user<|message|>", rendered)

    def test_the_two_segment_assistant_turn_renders_as_the_engine_writes_it(self):
        message = {
            "role": "assistant",
            "content": "<CODE>contract Foo {}</CODE>",
            "reasoning_content": "I will write a minimal contract.",
        }
        rendered = mg4.render_muse_row([*self.PROMPT, message], reasoning_effort="low")
        expected = (
            "<|start|>assistant to=self<|message|>I will write a minimal contract.<|eom|>"
            "<|start|>assistant to=user<|message|><CODE>contract Foo {}</CODE><|eot|>"
        )
        self.assertIn(expected, rendered)
        self.assertEqual(mg4.assistant_turn(message["reasoning_content"], message["content"]), expected)
        # The default system block states no date unless the caller passes one, so a row renders alike on any day.
        self.assertNotIn("Current date:", rendered)

    def test_parity_accepts_a_matching_engine_row(self):
        row = {
            "content": "<CODE>contract Foo {}</CODE>",
            "reasoning_content": "thinking",
            "finish_reason": "stop",
            "prompt_token_ids": [1, 2, 3],
            "token_ids": [4, 5, 6],
            "tokens": [
                "<|start|>assistant to=self<|message|>",
                "thinking",
                "<|eom|><|start|>assistant to=user<|message|>",
                "<CODE>contract Foo {}</CODE><|eot|>",
            ],
        }
        result = mg4.check_template_parity(row, self.PROMPT, reasoning_effort="medium")
        self.assertTrue(result["ok"])
        self.assertTrue(all(result["checks"][name] for name in result["checks"] if result["checks"][name] is not None))

    def test_parity_refuses_a_row_the_template_does_not_reproduce(self):
        row = {
            "content": "",
            "reasoning_content": "",
            "finish_reason": "stop",
            "prompt_token_ids": [1],
            "token_ids": [2],
            "tokens": ["<|start|>assistant to=user<|message|>no code block<|eot|>"],
        }
        result = mg4.check_template_parity(row, self.PROMPT, reasoning_effort="low")
        self.assertFalse(result["checks"]["engine_tokens"] and result["checks"]["sampled_turn"])

    def test_a_truncated_row_is_held_to_the_segment_headers_only(self):
        row = {
            "content": "<CODE>contract Foo {</CODE>",
            "reasoning_content": "thinking",
            "finish_reason": "length",
            "prompt_token_ids": [1],
            "token_ids": [2],
            "tokens": [
                "<|start|>assistant to=self<|message|>",
                "thinking",
                "<|eom|><|start|>assistant to=user<|message|><CODE>contract Foo {</CODE>",
            ],
        }
        result = mg4.check_template_parity(row, self.PROMPT, reasoning_effort="low")
        self.assertTrue(result["checks"]["sampled_turn"])
        self.assertTrue(result["truncated"])


class TestSparkShootout(unittest.TestCase):
    """The ceiling runner answers once per task, caches before grading, and never stores a held-out completion."""

    def test_the_pinned_endpoint_and_sampling(self):
        self.assertEqual(spark.API_URL, "https://api.meta.ai/v1/chat/completions")
        self.assertEqual(sorted(spark.SPLITS), ["heldout", "val"])
        self.assertEqual(spark.SPLITS["val"]["dataset"], ROOT / "data" / "final" / "val.jsonl")
        self.assertEqual(spark.SPLITS["heldout"]["dataset"], ROOT / "data" / "final" / "heldout.jsonl")
        self.assertEqual(spark.SPLITS["heldout"]["tasks_root"], ROOT / "extensions" / "realworld" / "tasks")
        self.assertEqual(spark.SEED, 0)

    def test_the_cache_is_per_split_and_resumable(self):
        self.assertEqual(spark.cache_path("val").name, "val_raw.jsonl")
        self.assertEqual(spark.cache_path("heldout").name, "heldout_raw.jsonl")
        self.assertEqual(spark.cache_path("val").parent, ROOT / "eval_results" / "meta" / "spark_shootout")

    def test_a_reasoning_only_answer_is_a_result_not_a_crash(self):
        payload = {
            "choices": [{"message": {"content": None, "reasoning_content": "long thought"}, "finish_reason": "length"}],
            "usage": {"completion_tokens": 16384, "completion_tokens_details": {"reasoning_tokens": 16380}},
        }
        row = spark.row_from_payload(payload, "task-1", model="muse-spark-1.3", max_tokens=16384)
        self.assertEqual(row["content"], "")
        self.assertTrue(row["content_was_null"])
        self.assertEqual(row["reasoning_content"], "long thought")
        self.assertEqual(row["finish_reason"], "length")
        self.assertEqual(row["reasoning_tokens"], 16380)
        self.assertNotIn("error", row)

    def test_a_transport_error_is_not_cached_as_a_completion(self):
        row = spark.row_from_payload({"error": "http 500: upstream"}, "task-2", model="muse-spark-1.3", max_tokens=10)
        self.assertIn("error", row)
        self.assertFalse(spark._cache_row_usable(row))
        self.assertTrue(spark._cache_row_usable({"task_id": "t", "content": "", "content_was_null": True}))

    def test_the_heldout_view_carries_rates_and_counts_only(self):
        rows = [
            {"task_id": "t1", "content": "<CODE>secret answer</CODE>", "finish_reason": "stop"},
            {"task_id": "t2", "content": "", "finish_reason": "length", "content_was_null": True},
        ]
        summary = {
            "aggregate": {name: {"mean": 0.5, "std": 0.0} for name in spark.AGGREGATE_METRICS},
            "counts": {"tasks": 2, "samples": 2, "valid_episodes": 2, "invalid_episodes": 0},
            "per_archetype": {"family-a": {"compile_rate": 1.0, "func_pass@1": 1.0, "sec_pass@1": 1.0,
                                           "valid_episodes": 2}},
            "per_policy_class": {"Reentrancy": {"compile_rate": 1.0, "func_pass@1": 0.0, "sec_pass@1": 0.0,
                                                "valid_episodes": 2}},
        }
        view = spark.aggregate_view(summary, rows)
        self.assertEqual(view["truncation"]["finish_reason_length"], 1)
        self.assertEqual(view["truncation"]["truncation_rate"], 0.5)
        self.assertEqual(view["truncation"]["reasoning_only_answers"], 1)
        self.assertEqual(sorted(view["per_family"]), ["family-a"])
        self.assertEqual(sorted(view["per_class"]), ["Reentrancy"])
        serialized = json.dumps(view)
        self.assertNotIn("secret answer", serialized)
        self.assertNotIn("CODE>", serialized)
        self.assertEqual(view["rates"]["sec_pass@1"]["mean"], 0.5)

    def test_the_heldout_guard_is_a_named_constant(self):
        self.assertIn("aggregate_only", spark.HELDOUT_GUARD)
        self.assertEqual(spark.INSPECTABLE_SPLITS, ("val",))
        self.assertNotIn("heldout", spark.INSPECTABLE_SPLITS)


class TestGlimmerBaselines(unittest.TestCase):
    """The pilot is FG4's pilot, the baselines are three seeds, and the winner keeps its reasoning."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.fg4 = json.loads((ROOT / "gate_evidence" / "FG4" / "base_variance_pilot.json").read_text(encoding="utf-8"))
        cls.split = json.loads((ROOT / "splits" / "final_family_split.json").read_text(encoding="utf-8"))

    def test_the_pilot_is_fg4s_pilot_exactly(self):
        ids = mg4.pilot_task_ids()
        self.assertEqual(ids, list(self.fg4["pilot_task_ids"]))
        self.assertEqual(len(ids), 24)
        self.assertEqual(len(set(ids)), 24)
        train_ids = {entry["task_id"] for entry in self.split["tasks"]["train"]}
        self.assertTrue(set(ids) <= train_ids)

    def test_the_pilot_is_disjoint_from_val_and_heldout(self):
        ids = set(mg4.pilot_task_ids())
        val_ids = {entry["task_id"] for entry in self.split["tasks"]["val"]}
        heldout_ids = {entry["task_id"] for entry in self.split["tasks"]["heldout"]}
        self.assertEqual(ids & val_ids, set())
        self.assertEqual(ids & heldout_ids, set())

    def test_each_pilot_arm_is_24_tasks_by_4_seeds_at_the_pinned_sampling(self):
        ids = mg4.pilot_task_ids()
        prompts = {task_id: [{"role": "user", "content": "spec"}] for task_id in ids}
        for effort in mg4.EFFORTS:
            with self.subTest(effort=effort):
                plan = mg4.build_pilot_plan(effort, prompts=prompts, task_ids=ids, done={})
                self.assertEqual(len(plan["jobs"]), 96)
                self.assertEqual({job["seed"] for job in plan["jobs"]}, {0, 1, 2, 3})
                self.assertEqual(plan["sampling"]["reasoning_effort"], effort)
                self.assertEqual(plan["sampling"]["max_tokens"], 8192)
                self.assertEqual(plan["sampling"]["temperature"], 1.0)
                self.assertEqual(plan["sampling"]["top_p"], 0.95)
                self.assertEqual(plan["template_file"], mg_modal.GLIMMER_TEMPLATE_REL)
                self.assertEqual(plan["model"]["revision"], mg_modal.MODEL_REVISION)

    def test_the_baseline_session_is_val_plus_heldout_at_three_seeds(self):
        val_ids = [entry["task_id"] for entry in self.split["tasks"]["val"]]
        heldout_ids = [entry["task_id"] for entry in self.split["tasks"]["heldout"]]
        prompts = {task_id: [{"role": "user", "content": "spec"}] for task_id in val_ids + heldout_ids}
        plan = mg4.build_eval_plan(
            "low", prompts=prompts, task_ids=val_ids + heldout_ids, done={}
        )
        self.assertEqual(len(plan["jobs"]), (43 + 48) * 3)
        self.assertEqual(plan["sampling"]["temperature"], 0.6)
        self.assertEqual(plan["sampling"]["top_p"], 0.95)
        self.assertEqual(plan["sampling"]["max_tokens"], 8192)
        self.assertEqual(plan["sampling"]["reasoning_effort"], "low")

    def _arm(self, *, sec, func, truncation, nonzero_ti2):
        return {
            "effort": "",
            "completions": 96,
            "truncation_rate": truncation,
            "template_parity_rate": 1.0,
            "token_ids_captured_rate": 1.0,
            "metrics": {"sec_pass_at_1": sec, "func_pass_at_1": func},
            "variance_and_signal": {"nonzero_ti2_groups": nonzero_ti2},
        }

    def test_the_winner_is_the_secure_arm_under_the_truncation_ceiling(self):
        arms = {
            "low": self._arm(sec=0.20, func=0.30, truncation=0.10, nonzero_ti2=18),
            "medium": self._arm(sec=0.25, func=0.28, truncation=0.15, nonzero_ti2=16),
        }
        winner, detail = mg4.pick_effort(arms)
        self.assertEqual(winner, "medium")
        self.assertTrue(detail["ranking"]["medium"]["within_truncation_ceiling"])

    def test_an_arm_over_the_truncation_ceiling_cannot_win_on_a_raw_score(self):
        arms = {
            "low": self._arm(sec=0.30, func=0.30, truncation=0.10, nonzero_ti2=12),
            "medium": self._arm(sec=0.60, func=0.40, truncation=0.55, nonzero_ti2=8),
        }
        winner, detail = mg4.pick_effort(arms)
        self.assertEqual(winner, "low")
        self.assertFalse(detail["ranking"]["medium"]["within_truncation_ceiling"])

    def test_an_exact_tie_goes_to_the_lower_level(self):
        arms = {
            "low": self._arm(sec=0.20, func=0.30, truncation=0.10, nonzero_ti2=18),
            "medium": self._arm(sec=0.20, func=0.30, truncation=0.10, nonzero_ti2=18),
        }
        winner, _detail = mg4.pick_effort(arms)
        self.assertEqual(winner, "low")

    def test_the_smoke_rows_keep_the_reasoning_segment_and_drop_degenerate_groups(self):
        rows = {
            ("keep", 0): {"content": "A0", "reasoning_content": "why 0"},
            ("keep", 1): {"content": "A1", "reasoning_content": "why 1"},
            ("keep", 2): {"content": "A2", "reasoning_content": "why 2"},
            ("keep", 3): {"content": "A3", "reasoning_content": ""},
            ("keep", 4): {"content": "A4", "reasoning_content": "why 4"},
            ("degenerate", 0): {"content": "B0", "reasoning_content": ""},
            ("degenerate", 1): {"content": "B1", "reasoning_content": ""},
            ("degenerate", 2): {"content": "B2", "reasoning_content": ""},
            ("degenerate", 3): {"content": "B3", "reasoning_content": ""},
        }
        arm = {
            "rows": [
                {"task_id": "keep", "sample_idx": 0, "ti2_reward": 0.5, "harness_failure": None},
                {"task_id": "keep", "sample_idx": 1, "ti2_reward": 0.9, "harness_failure": None},
                {"task_id": "keep", "sample_idx": 2, "ti2_reward": 0.7, "harness_failure": None},
                {"task_id": "keep", "sample_idx": 3, "ti2_reward": 0.6, "harness_failure": "foundry_timeout"},
                {"task_id": "keep", "sample_idx": 4, "ti2_reward": 0.65, "harness_failure": None},
                {"task_id": "degenerate", "sample_idx": 0, "ti2_reward": 0.5, "harness_failure": None},
                {"task_id": "degenerate", "sample_idx": 1, "ti2_reward": 0.5, "harness_failure": None},
                {"task_id": "degenerate", "sample_idx": 2, "ti2_reward": 0.5, "harness_failure": None},
                {"task_id": "degenerate", "sample_idx": 3, "ti2_reward": 0.5, "harness_failure": None},
            ]
        }
        prompts = {"keep": [{"role": "user", "content": "spec"}], "degenerate": [{"role": "user", "content": "spec"}]}
        out = mg4.smoke_rows(arm, prompts, rows)
        self.assertEqual([row["task_id"] for row in out], ["keep"])
        completions = out[0]["completions"]
        self.assertEqual(completions[0][0]["reasoning_content"], "why 0")
        self.assertEqual(completions[1][0]["reasoning_content"], "why 1")
        # The harness failure leaves the group, so its assistant message is not in the file at all.
        self.assertEqual(len(completions), 4)
        self.assertEqual(out[0]["rewards"], [0.5, 0.9, 0.7, 0.65])
        self.assertEqual(completions[3][0]["reasoning_content"], "why 4")
        self.assertEqual(out[0]["prompt"], prompts["keep"])

    def test_the_white_circle_cache_paces_and_reuses_verdicts(self):
        calls: list[tuple] = []

        def scorer(prompt_messages, content):
            calls.append((tuple(prompt_messages), content))
            return {"security": 1}

        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "wc_cache.jsonl"
            cache = mg4.WhiteCircleCache(path, scorer, events_per_second=1000.0)
            prompt = [{"role": "user", "content": "spec"}]
            self.assertEqual(cache(prompt, "answer"), {"security": 1})
            self.assertEqual(cache(prompt, "answer"), {"security": 1})
            self.assertEqual(len(calls), 1)
            reread = mg4.WhiteCircleCache(path, scorer, events_per_second=1000.0)
            self.assertEqual(reread(prompt, "answer"), {"security": 1})
            self.assertEqual(len(calls), 1)
            self.assertEqual(cache.stats()["live_calls"], 1)
            self.assertEqual(cache.stats()["cache_hits"], 1)

    def test_the_heldout_baseline_marker_is_a_named_constant(self):
        self.assertIn("aggregate_only", mg4.HELDOUT_LEAKAGE_GUARD)
        self.assertEqual(mg4.EVAL_SEEDS, (0, 1, 2))
        self.assertEqual(mg4.PILOT_MAX_TOKENS, 8192)
        self.assertEqual(mg4.TRUNCATION_CEILING, 0.20)


if __name__ == "__main__":  # pragma: no cover
    unittest.main()
