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

from scripts import halo_config_schema as schema
from scripts import modal_mg_runner as mg_modal
from scripts import run_mg4_glimmer_baselines as mg4
from scripts import run_mg4_spark_shootout as spark
from scripts import run_mg5_smoke as mg5
from scripts import runtime_settings as runtime

ROOT = Path(__file__).resolve().parents[1]
LEDGER_PATH = ROOT / "meta_gates.json"
CYCLE_ONE_PATH = ROOT / "gates.json"
FINAL_PATH = ROOT / "final_gates.json"

MUSE_TEMPLATE = ROOT.parent / "jinja-templates" / "muse-glimmer" / "muse-glimmer-reasoning-effort.jinja"
MUSE_LOW_TEMPLATE = ROOT / "configs" / "templates" / "muse-glimmer-low-offline.jinja"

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


def _function_source(function_name: str) -> str:
    """The source of one ``modal_mg_runner`` function, read off the module's AST.

    A Modal-decorated function is a ``Function`` object, which ``inspect.getsource`` refuses; the module's source is
    what a reviewer reads anyway.
    """
    import ast

    source = (ROOT / "scripts" / "modal_mg_runner.py").read_text(encoding="utf-8")
    for node in ast.parse(source).body:
        if isinstance(node, ast.FunctionDef) and node.name == function_name:
            return ast.get_source_segment(source, node) or ""
    raise AssertionError(f"{function_name} is not defined in modal_mg_runner.py")


def _modal_decorators(function_name: str) -> dict:
    """The keyword arguments of one ``@app.function(...)`` decorator, read off the module's AST.

    Modal replaces a decorated function with its own ``Function`` object, so ``inspect.getsource`` cannot see it; the
    source of the module can, and that is the thing a reviewer reads anyway.
    """
    import ast

    source = (ROOT / "scripts" / "modal_mg_runner.py").read_text(encoding="utf-8")
    tree = ast.parse(source)
    # ``cpu=TRAIN_CPU`` is a name, not a literal, so the module's own constants are resolved first: the value a reviewer
    # has to check is the number the container is sized with, not the spelling of the constant.
    constants = {
        statement.targets[0].id: statement.value.value
        for statement in tree.body
        if isinstance(statement, ast.Assign)
        and len(statement.targets) == 1
        and isinstance(statement.targets[0], ast.Name)
        and isinstance(statement.value, ast.Constant)
    }
    for node in tree.body:
        if not isinstance(node, ast.FunctionDef) or node.name != function_name:
            continue
        for decorator in node.decorator_list:
            if isinstance(decorator, ast.Call):
                resolved: dict[str, Any] = {}
                for keyword in decorator.keywords:
                    if not keyword.arg:
                        continue
                    value = keyword.value
                    if isinstance(value, ast.Constant):
                        resolved[keyword.arg] = value.value
                    elif isinstance(value, ast.Name) and value.id in constants:
                        resolved[keyword.arg] = constants[value.id]
                    else:
                        resolved[keyword.arg] = ast.unparse(value)
                return resolved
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


class TestMuseLowOfflineTemplate(unittest.TestCase):
    """The offline arm is the pinned template with one default changed, and renders the same bytes at ``low``."""

    PROMPT = [
        {"role": "system", "content": "You are an experienced Solidity smart contract engineer."},
        {"role": "user", "content": "Implement `Foo` to the spec."},
    ]

    def _turn(self) -> dict:
        return {
            "role": "assistant",
            "content": "<CODE>contract Foo {}</CODE>",
            "reasoning_content": "I will write a minimal contract.",
        }

    def test_the_file_is_the_pinned_template_with_one_default_changed(self):
        self.assertTrue(MUSE_LOW_TEMPLATE.is_file())
        pinned = MUSE_TEMPLATE.read_text(encoding="utf-8").splitlines()
        offline = MUSE_LOW_TEMPLATE.read_text(encoding="utf-8").splitlines()
        self.assertEqual(len(pinned), len(offline))
        differing = [
            (number, before, after)
            for number, (before, after) in enumerate(zip(pinned, offline), start=1)
            if before != after
        ]
        self.assertEqual(len(differing), 1)
        number, before, after = differing[0]
        self.assertEqual(number, 79)
        self.assertIn("else 'high'", before)
        self.assertIn("else 'low'", after)

    def test_each_rendered_row_is_byte_for_byte_the_pinned_template_at_low(self):
        cases = [[*self.PROMPT], [*self.PROMPT, self._turn()]]
        for messages in cases:
            for generation_prompt in (True, False):
                with self.subTest(turn=len(messages), generation_prompt=generation_prompt):
                    self.assertTrue(
                        mg5.check_template_parity_case(messages, self.PROMPT, effort="low")["identical"]
                    )

    def test_the_default_level_is_low_and_an_explicit_level_still_wins(self):
        offline = MUSE_LOW_TEMPLATE.read_text(encoding="utf-8")
        default = runtime.render_conversation(
            runtime.resolve_mode(), self.PROMPT, add_generation_prompt=True, source=offline, overrides={"tools": None}
        )
        self.assertIn("Reasoning strength: low.", default)
        explicit = runtime.render_conversation(
            runtime.resolve_mode(),
            self.PROMPT,
            add_generation_prompt=True,
            source=offline,
            overrides={"reasoning_effort": "medium", "tools": None},
        )
        self.assertIn("Reasoning strength: medium.", explicit)
        self.assertNotIn("Reasoning strength: low.", explicit)

    def test_the_runner_and_the_host_script_agree_on_the_template_path(self):
        self.assertTrue(mg_modal.GLIMMER_LOW_TEMPLATE.is_file())
        self.assertEqual(mg_modal.GLIMMER_LOW_TEMPLATE_REL, "jinja-templates/muse-glimmer/muse-glimmer-low-offline.jinja")
        self.assertEqual(mg_modal.REMOTE_LOW_TEMPLATE, f"/workspace/{mg_modal.GLIMMER_LOW_TEMPLATE_REL}")
        self.assertEqual(mg5.LOW_TEMPLATE_REL, mg_modal.GLIMMER_LOW_TEMPLATE_REL)
        self.assertEqual(mg5.ASSISTANT_MESSAGE_TEMPLATE, "<|start|>assistant")

    def test_both_training_images_carry_the_offline_template(self):
        import inspect

        source = inspect.getsource(mg_modal)
        # One overlay for the two training images, one explicit file for the vLLM image.
        self.assertEqual(source.count("add_local_file(str(GLIMMER_LOW_TEMPLATE), REMOTE_LOW_TEMPLATE)"), 2)
        self.assertIn("blackwell_training_image = _with_halo_overlay(", source)
        self.assertIn("training_image = _with_halo_overlay(", source)

    def test_the_trainer_flags_a_yaml_that_names_a_template_the_image_lacks(self):
        import yaml

        absent = mg_modal._missing_chat_template(
            {"runtime_config_text": yaml.safe_dump({"chat_template": "jinja-templates/absent.jinja"})}
        )
        # A relative name is resolved exactly where the container's ``torchrun`` runs, which is ``/workspace``.
        self.assertEqual(absent, f"{mg_modal.WORKSPACE}/jinja-templates/absent.jinja")
        present = mg_modal._missing_chat_template(
            {"runtime_config_text": yaml.safe_dump({"chat_template": str(mg_modal.GLIMMER_LOW_TEMPLATE)})}
        )
        self.assertIsNone(present)
        # A config that names no template at all falls back to the pinned one the images always carry.
        self.assertEqual(
            mg_modal._missing_chat_template({"runtime_config_text": yaml.safe_dump({"output_dir": "/x"})}),
            mg_modal.REMOTE_TEMPLATE,
        )


class TestMg5ConfigSurface(unittest.TestCase):
    """Both smoke YAMLs carry only keys the trainer's own script parses, audited on CPU before any container exists."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.grpo_text, cls.grpo_record, cls.grpo_audit = mg5.render_grpo_config()
        cls.sdpo_text, cls.sdpo_record, cls.sdpo_audit = mg5.render_sdpo_config()
        cls.grpo_keys = schema.resolve(schema.OFFLINE_ROOTS)
        cls.sdpo_keys = schema.resolve(schema.SELF_DISTILL_ROOTS)

    def _yaml(self, text: str) -> dict:
        import yaml

        return yaml.safe_load(text)

    def test_both_configs_carry_zero_unknown_keys(self):
        self.assertEqual(self.grpo_audit["unknown_keys"], [])
        self.assertEqual(self.grpo_audit["verdict"], "PASS")
        self.assertEqual(self.sdpo_audit["unknown_keys"], [])
        self.assertEqual(self.sdpo_audit["verdict"], "PASS")

    def test_every_grpo_key_is_a_declared_field_of_the_config_the_script_parses(self):
        accepted = set(self.grpo_keys["accepted_keys"]) | set(self.grpo_keys["external_keys"])
        for key in self._yaml(self.grpo_text):
            with self.subTest(key=key):
                self.assertIn(key, accepted)
        self.assertIn("halo.configs.grpo_offline.OfflineGRPOConfig", self.grpo_keys["reachable_classes"])
        self.assertIn("halo.configs.grpo_offline.OfflineGRPOScriptArguments", self.grpo_keys["reachable_classes"])

    def test_every_sdpo_key_is_a_declared_field_of_the_config_the_script_parses(self):
        accepted = set(self.sdpo_keys["accepted_keys"]) | set(self.sdpo_keys["external_keys"])
        for key in self._yaml(self.sdpo_text):
            with self.subTest(key=key):
                self.assertIn(key, accepted)
        self.assertIn("halo.configs.distillation.SelfDistillScriptArguments", self.sdpo_keys["reachable_classes"])
        # ``self_distill.py`` parses TRL's ``SFTConfig``, so it is a root, and its TrainingArguments keys come with it.
        self.assertEqual(self.sdpo_keys["external_bases"], ["ModelConfig", "SFTConfig"])
        self.assertIn("output_dir", self.sdpo_keys["external_keys"])
        self.assertIn("max_length", self.sdpo_keys["external_keys"])

    def test_the_grpo_arm_carries_gemma_fours_pressure_and_not_the_sft_marker(self):
        config = self._yaml(self.grpo_text)
        self.assertEqual(config["model_name_or_path"], "meta-models/Muse-Glimmer-30B")
        self.assertEqual(config["model_revision"], "1297fd7dfeac4598948a5d15886968435c81c2b7")
        self.assertIs(config["use_peft"], False)
        self.assertIs(config["use_liger_kernel"], False)
        self.assertEqual(config["loss_type"], "grpo")
        self.assertEqual(config["best_completion_emphasis"], 2.0)
        self.assertEqual(config["kl_beta"], 0.08)
        self.assertEqual(config["learning_rate"], 2.0e-6)
        self.assertEqual(config["gradient_accumulation_steps"], 2)
        self.assertEqual(config["num_train_epochs"], 2.0)
        self.assertEqual(config["max_steps"], 10)
        self.assertEqual(config["save_strategy"], "steps")
        self.assertEqual(config["save_steps"], 10)
        self.assertEqual(config["test_size"], 0.05)
        self.assertEqual(config["warmup_steps"], 1)
        self.assertEqual(config["max_grad_norm"], 1.0)
        self.assertEqual(config["logging_steps"], 1)
        self.assertEqual(config["report_to"], "none")
        self.assertEqual(config["max_prompt_length"], 2560)
        self.assertEqual(config["max_completion_length"], 8192)
        self.assertEqual(config["chat_template"], "jinja-templates/muse-glimmer/muse-glimmer-low-offline.jinja")
        self.assertIs(config["force_chat_template"], True)
        self.assertEqual(config["output_dir"], "/mnt/halo/checkpoints/mg5-grpo-smoke")
        self.assertEqual(config["dataset"], ["/mnt/halo/solbaxbench/meta/mg5/grpo_smoke.jsonl"])
        # ``OfflineGRPOConfig`` declares no assistant marker; a GRPO YAML that carried one would be refused.
        self.assertNotIn("assistant_message_template", config)
        self.assertNotIn("assistant_message_template", self.grpo_keys["accepted_keys"])

    def test_the_sdpo_arm_is_anchored_jsd_against_the_frozen_reference(self):
        config = self._yaml(self.sdpo_text)
        self.assertEqual(config["sft_loss_weight"], 0.0)
        self.assertEqual(config["sdpg_teacher_source"], "reference")
        self.assertEqual(config["sdpg_loss"], "jensen_shannon")
        self.assertEqual(config["sdpg_jsd_beta"], 0.5)
        self.assertEqual(config["reference_kl_coef"], 0.05)
        self.assertEqual(config["reference_kl_loss"], "unnormalized_kl")
        self.assertIs(config["use_chunked_distillation_loss"], True)
        self.assertIs(config["use_liger_kernel"], False)
        self.assertEqual(config["chat_template"], "jinja-templates/muse-glimmer/muse-glimmer-low-offline.jinja")
        self.assertIs(config["force_chat_template"], True)
        self.assertEqual(config["assistant_message_template"], "<|start|>assistant")
        self.assertIs(config["train_on_completions_only"], True)
        self.assertEqual(config["learning_rate"], 1.0e-6)
        self.assertEqual(config["gradient_accumulation_steps"], 1)
        self.assertEqual(config["max_steps"], 5)
        self.assertEqual(config["save_strategy"], "steps")
        self.assertEqual(config["save_steps"], 5)
        self.assertEqual(config["test_size"], 0.05)
        self.assertEqual(config["max_grad_norm"], 1.0)
        self.assertEqual(config["logging_steps"], 1)
        self.assertEqual(config["report_to"], "none")
        self.assertEqual(config["max_length"], 12288)
        self.assertEqual(config["output_dir"], "/mnt/halo/checkpoints/mg5-sdpo-smoke")
        # The marker and the completion-only switch belong to this surface, and to the SFT dataclasses it inherits.
        self.assertEqual(
            self.sdpo_keys["accepted_keys"]["assistant_message_template"],
            "halo.configs.sft.ConversationRenderArguments",
        )

    def test_both_configs_pin_the_offline_template_the_images_carry(self):
        for text in (self.grpo_text, self.sdpo_text):
            with self.subTest(config=text[:40]):
                self.assertEqual(self._yaml(text)["chat_template"], mg5.LOW_TEMPLATE_REL)

    def test_the_grpo_config_is_the_pinned_example_and_the_sdpo_config_is_built(self):
        self.assertEqual(
            self.grpo_record["pinned_source"]["path"],
            "examples/grpo/offline/muse_glimmer/offline-grpo-muse-glimmer-30b-gsm8k.yaml",
        )
        self.assertEqual(self.grpo_record["pinned_source"]["sha256"], hashlib.sha256(mg5.GRPO_EXAMPLE.read_bytes()).hexdigest())
        # The pinned example's own values survive where the arm does not override them.
        pinned = self._yaml(mg5.GRPO_EXAMPLE.read_text(encoding="utf-8"))
        effective = self._yaml(self.grpo_text)
        self.assertEqual(effective["initial_min_log_prob"], pinned["initial_min_log_prob"])
        self.assertEqual(effective["dataloader_drop_last"], pinned["dataloader_drop_last"])
        self.assertNotIn("pinned_source", self.sdpo_record)


class TestMg5Datasets(unittest.TestCase):
    """The two smoke datasets build from MG4's own artifacts, leak nothing, and keep every turn's reasoning."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.temporary = tempfile.TemporaryDirectory()
        cls.grpo_path = Path(cls.temporary.name) / "grpo_3col.jsonl"
        cls.sdpo_path = Path(cls.temporary.name) / "sdpo.jsonl"
        cls.grpo = mg5.build_grpo_smoke_dataset(destination=cls.grpo_path)
        cls.sdpo = mg5.build_sdpo_smoke_dataset(destination=cls.sdpo_path)
        cls.grpo_rows = [json.loads(line) for line in cls.grpo_path.read_text(encoding="utf-8").splitlines()]
        cls.sdpo_rows = [json.loads(line) for line in cls.sdpo_path.read_text(encoding="utf-8").splitlines()]

    @classmethod
    def tearDownClass(cls) -> None:
        cls.temporary.cleanup()

    def test_the_grpo_dataset_is_mg4s_thirteen_groups_in_three_columns(self):
        self.assertEqual(self.grpo["groups"], 13)
        self.assertEqual(self.grpo["completions"], 52)
        self.assertEqual(self.grpo["columns"], ["completions", "prompt", "rewards"])
        self.assertEqual(len(self.grpo_rows), 13)
        for row in self.grpo_rows:
            with self.subTest(task=row["prompt"][1]["content"][:40]):
                self.assertEqual(sorted(row), ["completions", "prompt", "rewards"])
                self.assertEqual(len(row["completions"]), len(row["rewards"]))
                self.assertGreaterEqual(len({round(value, 4) for value in row["rewards"]}), 2)

    def test_the_grpo_dataset_keeps_the_reasoning_segment_of_every_turn(self):
        kept = [
            message
            for row in self.grpo_rows
            for completion in row["completions"]
            for message in completion
            if (message.get("reasoning_content") or "").strip()
        ]
        self.assertEqual(len(kept), self.grpo["completions_with_reasoning_content"])
        self.assertGreater(len(kept), 0)
        for message in kept:
            with self.subTest(task=message["content"][:40]):
                self.assertEqual(message["role"], "assistant")
                self.assertIn("<CODE>", message["content"])

    def test_the_grpo_dataset_agrees_with_the_source_rewards_in_order(self):
        source = [json.loads(line) for line in mg5.SMOKE_GRPO_SOURCE.read_text(encoding="utf-8").splitlines()]
        self.assertEqual([row["rewards"] for row in self.grpo_rows], [row["rewards"] for row in source])
        self.assertEqual([row["prompt"] for row in self.grpo_rows], [row["prompt"] for row in source])

    def test_the_sdpo_dataset_is_the_target_row_count_with_auditable_hints(self):
        self.assertEqual(self.sdpo["rows"], mg5.SDPO_TARGET_ROWS)
        self.assertEqual(len(self.sdpo_rows), mg5.SDPO_TARGET_ROWS)
        for row in self.sdpo_rows:
            with self.subTest(task=row["task_id"], sample=row["sample_idx"]):
                self.assertEqual(sorted(row), ["answer", "kind", "messages", "sample_idx", "task_id"])
                self.assertIn("[Functional.t.sol]", row["answer"])
                self.assertEqual(row["messages"][-1]["role"], "assistant")
                self.assertNotIn("SecurityProperties", json.dumps(row))
                self.assertNotIn("ReferenceSecure", json.dumps(row))

    def test_every_sdpo_row_fits_max_length_with_its_marker_rendering(self):
        self.assertLessEqual(self.sdpo["max_student_tokens_upper"], self.sdpo["student_budget"])
        self.assertLessEqual(self.sdpo["max_teacher_tokens_upper"], self.sdpo["teacher_budget"])
        self.assertEqual(self.sdpo["max_length"], 12288)
        for row in self.sdpo_rows:
            audit = mg5.audit_sdpo_row(
                row["messages"],
                [message for message in row["messages"] if message["role"] != "assistant"],
                row["answer"],
                completion_tokens=0,
            )
            with self.subTest(task=row["task_id"], sample=row["sample_idx"]):
                self.assertTrue(audit["row_fits"])
                self.assertTrue(audit["marker_renders"])
                self.assertTrue(audit["turn_starts_with_marker"])
                self.assertTrue(audit["hint_in_teacher_prompt"])
                self.assertTrue(audit["response_aligned"])
                self.assertEqual(audit["marker_occurrences"], 2)
                self.assertTrue(audit["answer_segment_closed"])

    def test_the_sdpo_rows_come_from_completions_the_functional_suite_did_not_pass(self):
        aligned = mg5.smoke_groups()
        for row in self.sdpo_rows:
            with self.subTest(task=row["task_id"], sample=row["sample_idx"]):
                grade = next(
                    entry for entry in aligned[row["task_id"]] if int(entry["sample_idx"]) == int(row["sample_idx"])
                )
                self.assertFalse(grade["func_pass_full"])

    def test_the_smoke_groups_are_the_pilot_and_are_never_held_out(self):
        aligned = mg5.smoke_groups()
        source = [json.loads(line) for line in mg5.SMOKE_GRPO_SOURCE.read_text(encoding="utf-8").splitlines()]
        self.assertEqual(sorted(aligned), sorted(row["task_id"] for row in source))
        self.assertEqual(len(aligned), self.grpo["groups"])
        self.assertEqual(set(aligned) & mg5.heldout_task_ids(), set())

    def test_a_prompt_that_is_not_the_frozen_train_prompt_is_refused(self):
        task_id = next(iter(mg5.smoke_groups()))
        frozen = mg5.frozen_train_prompts()[task_id]
        # The positive path: the built dataset's own prompt is the frozen train prompt, byte for byte.
        mg5.assert_frozen_train_prompt(task_id, frozen, source="a test")
        with self.assertRaises(SystemExit):
            mg5.assert_frozen_train_prompt(
                task_id, [{"role": "user", "content": "Implement something else."}], source="a test"
            )
        with self.assertRaises(SystemExit):
            mg5.assert_frozen_train_prompt("not-a-frozen-task", frozen, source="a test")

    def test_both_firewalls_refuse_the_rows_they_name(self):
        heldout = sorted(mg5.heldout_task_ids())[0]
        with self.assertRaises(SystemExit):
            mg5.assert_train_only([heldout], source="a test")
        for needle in ("SecurityProperties.t.sol", "ReferenceSecure.sol"):
            with self.subTest(needle=needle):
                with self.assertRaises(SystemExit):
                    mg5.assert_no_security_material(f"see {needle} for the answer", source="a test")
        mg5.assert_train_only(sorted(next(iter(mg5.smoke_groups())))[:1], source="a test")

    def test_a_misaligned_reward_vector_is_refused_rather_than_mislabelled(self):
        rows = mg5._read_jsonl(mg5.SMOKE_GRPO_SOURCE)
        broken = [dict(rows[0])]
        broken[0]["rewards"] = [0.123, 0.456, 0.789, 0.321]
        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary) / "broken.jsonl"
            mg5._write_jsonl(path, broken)
            original = mg5.SMOKE_GRPO_SOURCE
            mg5.SMOKE_GRPO_SOURCE = path
            try:
                with self.assertRaises(SystemExit):
                    mg5.smoke_groups()
            finally:
                mg5.SMOKE_GRPO_SOURCE = original


class TestMg5RunnerShapes(unittest.TestCase):
    """The FullFT containers are sized for a 30B policy plus its frozen reference, and the report keeps the evidence."""

    def test_a_b200_fullft_container_is_sized_for_two_30b_models(self):
        self.assertEqual(mg_modal.B200_USD_PER_GPU_SECOND, 0.001736)
        self.assertEqual(mg_modal.TRAIN_FUNCTION_TIMEOUT, 1800)
        for name in ("train_grpo_h200x4", "train_sdpo_h200x4", "train_grpo_b200x4", "train_sdpo_b200x4"):
            with self.subTest(function=name):
                decorators = _modal_decorators(name)
                self.assertEqual(decorators["cpu"], 32)
                self.assertEqual(decorators["memory"], 327680)
                self.assertEqual(decorators["timeout"], 1800)

    def test_the_b200x8_fallback_exists_and_is_wider(self):
        for name in ("train_grpo_b200x8", "train_sdpo_b200x8"):
            with self.subTest(function=name):
                decorators = _modal_decorators(name)
                self.assertEqual(decorators["gpu"], "B200:8")
                self.assertEqual(decorators["cpu"], 48)
                self.assertEqual(decorators["memory"], 491520)
                self.assertEqual(decorators["image"], "blackwell_training_image")
                function = getattr(mg_modal, name)
                self.assertTrue(hasattr(function, "remote"))
                self.assertEqual(function.app.name, "solbaxbench-mg-runner")
        self.assertEqual(mg5.GPU_CHOICES["b200x8"]["grpo"], "train_grpo_b200x8")
        self.assertEqual(mg5.GPU_CHOICES["b200x4"]["label"], "B200:4")
        self.assertEqual(tuple(mg5.GPU_CHOICES), ("b200x4", "b200x8", "h200x4"))

    def test_a_fresh_container_reloads_the_volume_before_it_looks_for_the_dataset(self):
        import inspect

        body = inspect.getsource(mg_modal._train)
        self.assertIn("volume.reload()", body)
        self.assertLess(body.index("volume.reload()"), body.index("dataset_remote.is_file()"))
        self.assertIn("volume.reload()", _function_source("verify_muse_automodel_reload"))
        decorators = _modal_decorators("verify_muse_automodel_reload")
        self.assertEqual(decorators["gpu"], "H200")
        self.assertEqual(decorators["memory"], 131072)

    def test_the_b200_arms_bill_at_the_b200_rate(self):
        for name in ("train_grpo_b200x4", "train_sdpo_b200x4", "train_grpo_b200x8", "train_sdpo_b200x8"):
            with self.subTest(function=name):
                body = _function_source(name)
                self.assertIn("usd_per_second=B200_USD_PER_GPU_SECOND", body)
                self.assertIn('usd_basis="b200_list_price_per_gpu_second"', body)
        for name in ("train_grpo_h200x4", "train_sdpo_h200x4"):
            with self.subTest(function=name):
                self.assertIn("usd_per_second=H200_USD_PER_GPU_SECOND", _function_source(name))

    def test_the_report_keeps_both_trajectories_the_vram_the_deltas_and_the_reload(self):
        def runtime_report(status: str, steps: int) -> dict:
            step_rows = [
                {"seconds": float(index), "loss": 1.0 - index / 20, "kl": 0.1 * index, "grad_norm": 1.5}
                for index in range(steps)
            ]
            return {
                "status": status,
                "gpu": "B200:4",
                "usd_basis": "b200_list_price_per_gpu_second",
                "gpu_seconds": 600.0,
                "est_usd": 4.17,
                "run": {
                    "metrics": step_rows,
                    "metric_series": {"loss": [row["loss"] for row in step_rows], "kl": [row["kl"] for row in step_rows]},
                    "memory": {"peak_mib": 163840, "peak_fraction": 0.78, "per_device_total_mib": [209715]},
                },
                "checkpoint": {
                    "latest": "checkpoint-10",
                    "latest_path": "/mnt/halo/checkpoints/mg5-grpo-smoke/checkpoint-10",
                    "latest_step": 10,
                    "gathered_hf_checkpoint": True,
                    "tensor_count": 512,
                    "weight_delta": {
                        "compared": True,
                        "tensors": [
                            {"tensor": "model.layers.0.self_attn.q_proj.weight", "changed": True, "delta_norm": 0.5},
                            {"tensor": "model.layers.0.mlp.down_proj.weight", "changed": True, "delta_norm": 0.75},
                        ],
                    },
                },
                "dataset": {"rows": 13},
                "runtime_config": {"path": "/x.yaml", "sha256": "0" * 64, "overrides": {}},
                "log_tail": "",
            }

        grpo = {"dataset": {"columns": ["completions", "prompt", "rewards"], "heldout_tasks": 0,
                            "security_suite_mentions": 0},
                "config_audit": {"verdict": "PASS"}, "report": mg5.step_section(runtime_report("succeeded", 10))}
        sdpo = {"dataset": {"rows": 24, "heldout_tasks": 0, "security_suite_mentions": 0},
                "config_audit": {"verdict": "PASS"}, "report": mg5.step_section(runtime_report("succeeded", 5))}
        reload_section = {
            "status": "succeeded",
            "gpu_seconds": 240.0,
            "est_usd": 0.33,
            "parity": {"prompts_tested": 4, "valid_rows": 4, "code_block_rows": 4, "template_parity_rows": 4,
                       "all_valid": True, "all_have_code_block": True, "all_parity": True},
            "automodel_reload": {"status": "verified", "missing_keys": 0, "unexpected_keys": 0},
        }
        payload = mg5.assemble_report(gpu_key="b200x4", grpo=grpo, sdpo=sdpo, reload_section=reload_section)
        self.assertTrue(payload["all_pass"], payload["checks"])
        self.assertEqual(payload["chat_template"], mg5.LOW_TEMPLATE_REL)
        grpo_runtime = payload["grpo_smoke"]["runtime"]
        self.assertEqual(len(grpo_runtime["metric_series"]["kl"]), 10)
        self.assertEqual(grpo_runtime["peak_vram"]["peak_gib"], 160.0)
        self.assertEqual(grpo_runtime["peak_vram"]["peak_fraction"], 0.78)
        self.assertTrue(grpo_runtime["weight_deltas"]["attention_changed"])
        self.assertTrue(grpo_runtime["weight_deltas"]["mlp_changed"])
        self.assertEqual(payload["vllm_reload"]["parity"]["template_parity_rows"], 4)
        projection = payload["mg6_cost_projection"]
        for arm in (
            "mg_sdpo_direct_wc_spark",
            "mg_grpo_r1",
            "mg_grpo_r2",
            "mg_vanilla_sdpg",
            "mg_wc_multiset_unanchored",
            "mg_wc_multiset_anchored",
            "mg_wc_spark_anchored",
        ):
            with self.subTest(arm=arm):
                self.assertIn(arm, projection["arms"])
        self.assertEqual(projection["assumptions"]["usd_basis"], "b200_list_price_per_gpu_second")
        self.assertGreater(projection["total_projected_mg6_usd"], 0.0)
        self.assertGreater(projection["recommended_hard_cap_usd"], projection["total_projected_mg6_usd"])

    def test_a_failed_smoke_keeps_the_artifact_from_passing(self):
        payload = mg5.assemble_report(gpu_key="b200x4", grpo=None, sdpo=None, reload_section=None)
        self.assertFalse(payload["all_pass"])
        self.assertFalse(payload["checks"]["grpo_smoke_succeeded"])
        self.assertEqual(payload["mg6_cost_projection"]["rate_sources"]["grpo_seconds_per_step"], "assumed")

    def test_the_cost_projection_prices_a_measured_step_and_reuses_rollouts(self):
        gpu = mg5.GPU_CHOICES["b200x4"]
        projection = mg5.mg6_cost_projection(
            grpo_seconds_per_step=4.0,
            sdpo_seconds_per_step=8.0,
            rollout_seconds_per_completion=2.0,
            eval_seconds_per_sample=1.5,
            gpu=gpu,
        )
        self.assertEqual(projection["rate_sources"]["grpo_seconds_per_step"], "measured")
        self.assertEqual(projection["assumptions"]["completions_per_grpo_round"], 184 * 8)
        self.assertEqual(projection["assumptions"]["grpo_steps_per_round"], 35)
        # mg_grpo_r1 reuses shared base rollouts, and every post-GRPO distillation arm reuses R2 rollouts.
        for arm in ("mg_grpo_r1", "mg_vanilla_sdpg", "mg_wc_multiset_anchored", "mg_wc_spark_anchored"):
            with self.subTest(arm=arm):
                self.assertEqual(projection["arms"][arm]["rollout_usd"], 0.0)
        self.assertGreater(projection["total_projected_mg6_usd"], 20.0)
        self.assertLess(projection["total_projected_mg6_usd"], 80.0)

if __name__ == "__main__":  # pragma: no cover
    unittest.main()
