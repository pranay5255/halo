"""CPU tests for the G5 smoke dataset builder and the Modal Offline GRPO runner.

Nothing here needs a GPU, Foundry or the White Circle API: the builder is exercised on a synthetic mini pilot (two
groups, one Goldilocks and one flat) with a stand-in tokenizer, and the runner's config wiring is checked against
Halo's own accepted key set. The last test re-runs the real builder over the recorded G4 pilot artifacts and holds
the committed ``gate_evidence/G5/smoke_curriculum_manifest.json`` to them, so the evidence cannot drift from the
data it describes.
"""

from __future__ import annotations

from pathlib import Path
import hashlib
import importlib.util
import json
import tempfile
import unittest

import yaml

from scripts import build_g5_smoke_dataset as builder
from scripts import halo_config_schema as schema
from scripts import runtime_settings as runtime
from scripts import score_offline_grpo_solbax as scoring

ROOT = Path(__file__).resolve().parents[1]
MODAL_RUNNER = ROOT / "configs" / "modal_train_solbaxbench.py"
EVIDENCE = ROOT / "gate_evidence" / "G5" / "smoke_curriculum_manifest.json"
SMOKE_DATASET = ROOT / "data" / "offline_grpo_smoke.jsonl"
MODE = runtime.THINKING_OFF


def load_modal_runner():
    """Import the Modal module by path: ``configs/`` is not a package, and the module only declares objects."""
    spec = importlib.util.spec_from_file_location("modal_train_solbaxbench", MODAL_RUNNER)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class _FakeEncoding:
    def __init__(self, ids: list[int]) -> None:
        self.ids = ids


class _FakeTokenizer:
    """A tokenizer whose id stream is the engine's own, so parity logic can be tested without a checkpoint."""

    def __init__(self, ids: list[int]) -> None:
        self.ids = ids

    def encode(self, text: str, add_special_tokens: bool = False) -> _FakeEncoding:
        return _FakeEncoding(list(self.ids))


PROMPT = [
    {"role": "system", "content": "You are a Solidity engineer."},
    {"role": "user", "content": "Implement `Vault`."},
]
CONTENT = "<CODE>contract Vault {}</CODE>"
SAMPLED = f"{CONTENT}{runtime.TURN_END}"


def write_jsonl(path: Path, rows: list[dict]) -> Path:
    path.write_text("".join(json.dumps(row) + "\n" for row in rows), encoding="utf-8")
    return path


def task_record(task_id: str, split: str = "train") -> dict:
    task_path = sorted((ROOT / "tasks").glob("*/" + task_id))[0]
    return {
        "task_id": task_id,
        "archetype": task_path.parent.name,
        "split": split,
        "contract_name": json.loads((task_path / "spec.json").read_text())["contract_name"],
        "task_path": str(task_path.relative_to(ROOT)),
        "prompt": PROMPT,
    }


def reward_record(task_id: str, index: int, reward: float, failure: str | None = None) -> dict:
    return {
        "task_id": task_id,
        "index": index,
        "mode": MODE,
        "reward": reward,
        "rung": 3 if reward >= 1.25 else 1,
        "failure": failure,
        "harness_failure": None,
        "compile_ok": True,
        "abi_ok": True,
        "func_passed": 4,
        "func_total": 4,
        "func_fraction": 1.0,
        "wc_security_score": 0.5,
        "wc_quality_gate": 1.0,
        "gate": 1.0,
        "flagged_security": 0,
        "flagged_quality": 0,
        "flagged_repetition": 0,
        "code_sha256": None,
    }


def breakdown(reward: float, *, func_passed: int = 4, func_total: int = 4, wc: float = 0.5):
    """One recorded TI-2 breakdown, as ``RewardBreakdown.as_dict`` writes it."""
    return scoring.RewardBreakdown(
        reward=reward,
        rung=3 if reward >= 1.25 else 1,
        failure=None,
        harness_failure=None,
        compile_ok=True,
        abi_ok=True,
        func_passed=func_passed,
        func_total=func_total,
        wc_security_score=wc,
        wc_quality_gate=1.0,
        gate=1.0,
    )


def rollout_record(task_id: str, index: int) -> dict:
    return {
        "task_id": task_id,
        "mode": MODE,
        "seed": 0,
        "index": index,
        "content": CONTENT,
        "reasoning_content": "",
        "finish_reason": "stop",
        "prompt_token_ids": [1, 2],
        "token_ids": [3, 4],
        "tokens": [SAMPLED],
    }


class TaskManifestTest(unittest.TestCase):
    """A held-out or malformed pilot manifest can never become a training group."""

    def test_a_non_train_split_is_refused(self):
        with tempfile.TemporaryDirectory() as directory:
            path = write_jsonl(Path(directory) / "tasks.jsonl", [task_record("eth-vault-b01", split="heldout")])
            with self.assertRaises(builder.SmokeDatasetError) as caught:
                builder.load_tasks(path)
        self.assertIn("held-out", str(caught.exception))

    def test_a_task_without_prompt_messages_is_refused(self):
        record = task_record("eth-vault-b01")
        record["prompt"] = []
        with tempfile.TemporaryDirectory() as directory:
            path = write_jsonl(Path(directory) / "tasks.jsonl", [record])
            with self.assertRaises(builder.SmokeDatasetError):
                builder.load_tasks(path)

    def test_the_real_pilot_manifest_is_train_only(self):
        tasks = builder.load_tasks(builder.DEFAULT_TASKS)
        self.assertEqual(len(tasks), 24)
        self.assertTrue(all(task["split"] == "train" for task in tasks.values()))


class RewardAuditTest(unittest.TestCase):
    """A reward record may only carry a model or harness failure code."""

    def test_a_security_verdict_is_refused(self):
        with tempfile.TemporaryDirectory() as directory:
            path = write_jsonl(
                Path(directory) / "rewards.jsonl",
                [reward_record("eth-vault-b01", 0, 1.0, failure="security_property_failed")],
            )
            with self.assertRaises(builder.SmokeDatasetError) as caught:
                builder.load_rewards(path)
        self.assertIn("not a model or harness failure", str(caught.exception))

    def test_a_breakdown_round_trips(self):
        with tempfile.TemporaryDirectory() as directory:
            path = write_jsonl(
                Path(directory) / "rewards.jsonl", [reward_record("eth-vault-b01", 0, 1.712818)]
            )
            rewards = builder.load_rewards(path)
        self.assertEqual(rewards[("eth-vault-b01", 0)].reward, 1.712818)
        self.assertFalse(rewards[("eth-vault-b01", 0)].dropped)


class RateTest(unittest.TestCase):
    """``whitecircle/*/scored`` and the degenerate-share threshold are gates, not statistics."""

    def test_scored_rate_gates_at_098(self):
        keys = [("a", 0), ("a", 1)]
        self.assertTrue(
            builder.wc_scored_rate({keys[0]: {"scored": True}, keys[1]: {"scored": True}}, keys)["passed"]
        )
        half = builder.wc_scored_rate({keys[0]: {"scored": True}, keys[1]: {"scored": False}}, keys)
        self.assertFalse(half["passed"])
        self.assertEqual(half["scored_rate"], 0.5)

    def test_a_flat_group_is_counted_degenerate(self):
        flat = [
            scoring.ScoredGroup(
                group=scoring.PromptGroup(
                    task_id="a",
                    task_path=ROOT,
                    prompt_messages=PROMPT,
                    completions=[scoring.Completion(index=0, content=CONTENT), scoring.Completion(index=1, content=CONTENT)],
                ),
                breakdowns=[scoring.RewardBreakdown(reward=1.0), scoring.RewardBreakdown(reward=1.0)],
            )
        ]
        report = builder.degenerate_group_frac(flat)
        self.assertEqual(report["ti2_reward"]["degenerate_group_frac"], 1.0)
        self.assertFalse(report["passed"])


class BuildTest(unittest.TestCase):
    """One end-to-end pass over a synthetic pilot: Goldilocks reaches the file, a flat group does not."""

    def build(self) -> tuple[list[dict], dict]:
        tasks = {
            "eth-vault-b01": task_record("eth-vault-b01"),
            "eth-vault-b02": task_record("eth-vault-b02"),
        }
        tasks["eth-vault-b03"] = task_record("eth-vault-b03")
        rewards, rollouts, wc = {}, [], {}
        for task_id, values in (
            ("eth-vault-b01", [2.0, 1.75, 1.5, 1.25, 1.0, 0.75, 0.5, 0.25]),
            ("eth-vault-b02", [1.75, 1.5, 1.25, 1.0, 0.75, 0.5, 0.25, 0.0]),
            ("eth-vault-b03", [1.5] * 8),
        ):
            for index, reward in enumerate(values):
                # A three-of-four functional pass keeps every group out of ``mastered``; only the flat group then
                # falls to low_variance, so the degenerate share is 1/3 rather than a gate failure.
                rewards[(task_id, index)] = breakdown(
                    reward, func_passed=3, wc=1.0 if index < 2 else 0.5
                )
                rollouts.append(rollout_record(task_id, index))
                wc[(task_id, index)] = {"scored": True}
        rows, record, _, _ = builder.build(
            mode_name=MODE,
            tasks=tasks,
            rewards=rewards,
            wc_rows=wc,
            rollouts=rollouts,
            tokenizer=_FakeTokenizer([1, 2, 3, 4]),
        )
        return rows, record

    def test_only_the_goldilocks_groups_reach_the_dataset(self):
        rows, record = self.build()
        self.assertEqual(len(rows), 2)
        self.assertEqual(record["bucket_counts"]["goldilocks"], 2)
        self.assertEqual(record["bucket_counts"]["low_variance"], 1)
        self.assertEqual(record["post_filter_groups"], 2)
        self.assertEqual(record["post_filter_completions"], 16)
        self.assertEqual(set(rows[0]), {"prompt", "completions", "rewards"})
        self.assertEqual(len(rows[0]["completions"]), len(rows[0]["rewards"]))

    def test_the_row_records_full_parity_and_token_ids(self):
        _, record = self.build()
        self.assertTrue(record["assert_row_parity"]["all_passed"])
        self.assertEqual(record["assert_row_parity"]["passed"], 16)
        self.assertTrue(record["tokenizer_parity"]["all_matched"])
        self.assertEqual(record["tokenizer_parity"]["checked"], 16)
        self.assertAlmostEqual(record["pre_filter_degenerate_group_frac"], 0.333333, places=6)

    def test_geometry_makes_one_group_per_optimizer_step(self):
        report = builder.geometry_report(17, 136, nproc=4, grad_accum=2, batch=1)
        self.assertEqual(report["rows_per_optimizer_step"], 8)
        self.assertEqual(report["steps_per_epoch"], 17)
        self.assertTrue(report["one_group_per_step"])
        self.assertFalse(builder.geometry_report(17, 120, nproc=4, grad_accum=2, batch=1)["one_group_per_step"])


class WrittenFileTest(unittest.TestCase):
    """The schema/parity audit reads the file back, not the rows in memory."""

    def test_a_mismatched_row_is_refused(self):
        mode = runtime.resolve_mode(MODE)
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "rows.jsonl"
            write_jsonl(
                path,
                [{"prompt": PROMPT, "completions": [[{"role": "assistant", "content": CONTENT}]], "rewards": [1.0, 2.0]}],
            )
            report = builder.validate_rows(path, mode)
        self.assertFalse(report["passed"])
        self.assertTrue(any("completions against" in failure for failure in report["failures"]))

    def test_a_non_finite_reward_is_refused(self):
        mode = runtime.resolve_mode(MODE)
        row = {
            "prompt": PROMPT,
            "completions": [[{"role": "assistant", "content": CONTENT}]],
            "rewards": [float("nan")],
        }
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "rows.jsonl"
            path.write_text(json.dumps(row) + "\n", encoding="utf-8")
            report = builder.validate_rows(path, mode)
        self.assertFalse(report["passed"])

    def test_the_committed_dataset_passes_its_own_audit(self):
        if not SMOKE_DATASET.is_file():  # pragma: no cover - the artifact ships with the workspace
            self.skipTest("data/offline_grpo_smoke.jsonl is not built")
        report = builder.validate_rows(SMOKE_DATASET, runtime.resolve_mode(MODE))
        self.assertTrue(report["passed"])
        self.assertEqual(report["rows"], 17)
        self.assertEqual(report["completions"], 136)
        self.assertEqual(report["assert_row_parity_pass_rate"], 1.0)


class CommittedEvidenceTest(unittest.TestCase):
    """The evidence file must still describe the artifacts next to it."""

    def setUp(self):
        if not EVIDENCE.is_file():  # pragma: no cover - the artifact ships with the workspace
            self.skipTest("gate_evidence/G5/smoke_curriculum_manifest.json is not built")
        self.record = json.loads(EVIDENCE.read_text(encoding="utf-8"))

    def test_the_manifest_matches_the_dataset(self):
        self.assertEqual(
            self.record["dataset"]["sha256"], builder.sha256_file(SMOKE_DATASET)
        )
        self.assertEqual(self.record["dataset"]["rows"], 17)
        self.assertEqual(self.record["dataset"]["completions"], 136)

    def test_the_g5_invariants_are_recorded(self):
        self.assertEqual(self.record["wc_scored_rate"], 1.0)
        self.assertLess(self.record["pre_filter_degenerate_group_frac"], 0.45)
        self.assertTrue(self.record["assert_row_parity"]["all_passed"])
        self.assertTrue(self.record["tokenizer_parity"]["all_matched"])
        self.assertEqual(self.record["bucket_counts"]["goldilocks"], 17)
        self.assertEqual(self.record["bucket_counts"]["audit_required"], 1)
        self.assertEqual(self.record["dropped_harness_noise"], [])
        self.assertEqual(self.record["firewall"]["heldout_tasks"], [])
        self.assertEqual(self.record["firewall"]["harness_failures_scored_as_zero"], 0)
        self.assertTrue(self.record["training_geometry"]["one_group_per_step"])


class ModalRunnerTest(unittest.TestCase):
    """The runner's config wiring, checked against Halo's own accepted key set."""

    @classmethod
    def setUpClass(cls):
        cls.runner = load_modal_runner()
        resolved = schema.resolve()
        cls.accepted = set(resolved["accepted_keys"]) | set(resolved["external_keys"])
        cls.text, cls.details = cls.runner.runtime_config(
            cls.runner.PINNED_CONFIG_PATH.read_text(encoding="utf-8"),
            cls.runner.smoke_overrides(
                dataset_remote="/mnt/halo/solbaxbench/data/offline_grpo_smoke.jsonl",
                output_dir_remote="/mnt/halo/checkpoints/g5-smoke-nothink",
            ),
        )
        cls.effective = yaml.safe_load(cls.text)
        cls.pinned = yaml.safe_load(cls.runner.PINNED_CONFIG_PATH.read_text(encoding="utf-8"))

    def test_the_smoke_config_carries_no_unknown_keys(self):
        self.assertEqual(sorted(set(self.effective) - self.accepted), [])

    def test_the_overrides_are_only_max_steps_beyond_the_pinned_file(self):
        self.assertEqual(sorted(set(self.effective) - set(self.pinned)), ["max_steps"])
        self.assertEqual(self.effective["max_steps"], 10)

    def test_the_locked_pins_survive_the_overrides(self):
        self.assertEqual(self.effective["kl_beta"], 0.04)
        self.assertEqual(self.effective["advantage_method"], "z_norm")
        self.assertEqual(self.effective["loss_type"], "dapo")
        self.assertEqual(self.effective["expert_parallel_size"], 4)
        self.assertEqual(self.effective["max_completion_length"], 6144)
        self.assertEqual(self.effective["max_prompt_length"], 2560)
        self.assertEqual(self.effective["chat_template"], "jinja-templates/gemma4/gemma4-nothink-offline.jinja")
        self.assertTrue(self.effective["force_chat_template"])
        self.assertTrue(self.effective["drop_degenerate_groups"])
        self.assertEqual(self.effective["gradient_checkpointing_kwargs"], {"use_reentrant": True})
        self.assertEqual(self.effective["output_dir"], "/mnt/halo/checkpoints/g5-smoke-nothink")
        self.assertEqual(
            self.effective["dataset"], ["/mnt/halo/solbaxbench/data/offline_grpo_smoke.jsonl"]
        )

    def test_test_size_stays_a_legal_proportion(self):
        # Halo requires a proportion strictly inside (0, 1): 0.0 is refused at config validation. 0.06 rather than
        # the pinned 0.05 keeps a non-empty eval split at 17 rows under either rounding.
        self.assertEqual(self.effective["test_size"], 0.06)
        self.assertGreater(self.effective["test_size"], 0.0)
        self.assertLess(self.effective["test_size"], 1.0)

    def test_the_step_geometry_is_one_group_per_step(self):
        rows_per_step = (
            self.runner.SMOKE_GRAD_ACCUM * self.effective["per_device_train_batch_size"] * 4
        )
        self.assertEqual(rows_per_step, 8)
        self.assertEqual(self.effective["save_steps"], 10)
        self.assertEqual(self.effective["save_strategy"], "steps")
        self.assertEqual(self.effective["per_device_eval_batch_size"], 1)

    def test_the_volume_is_halo_runs_v2(self):
        self.assertEqual(self.runner.volume.name, "halo-runs")

    def test_the_images_are_the_pinned_halo_release_images(self):
        self.assertIn("halo:hopper-1.3.0", self.runner.TRAINING_IMAGE)
        self.assertIn("halo:vllm-0.32.0-1.3.0", self.runner.VLLM_IMAGE)

    def test_the_template_travels_to_the_path_the_config_pins(self):
        self.assertEqual(self.runner.REMOTE_TEMPLATE, f"/workspace/{self.pinned['chat_template']}")
        parity = runtime.load_raw()["template"]["parity_templates"][MODE]
        self.assertEqual(runtime.sha256_file(self.runner.TEMPLATE_PATH), parity["sha256"])

    def test_the_locked_mode_is_the_runner_mode(self):
        self.assertEqual(self.runner.locked_mode_name(), MODE)
        self.assertFalse(self.runner.locked_mode()["enable_thinking"])

    def test_nothing_reads_a_host_file_at_import_time(self):
        # The module is uploaded whole into the container, where REPO_ROOT is "/": a module-level host read is a
        # startup crash on a paid GPU worker, so every host read must sit behind a call.
        import ast

        tree = ast.parse(MODAL_RUNNER.read_text(encoding="utf-8"))
        offenders = []
        for node in tree.body:
            if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef, ast.Import, ast.ImportFrom)):
                continue
            for child in ast.walk(node):
                if isinstance(child, ast.Attribute) and child.attr in {"read_text", "read_bytes", "open"}:
                    offenders.append(ast.unparse(node)[:60])
                if isinstance(child, ast.Call) and isinstance(child.func, ast.Name) and child.func.id == "open":
                    offenders.append(ast.unparse(node)[:60])
        self.assertEqual(offenders, [])

    def test_the_wall_clock_stays_inside_the_function_timeout(self):
        self.assertLessEqual(self.runner.TRAIN_WALL_CLOCK_SECONDS, 35 * 60)
        self.assertLessEqual(self.runner.TRAIN_FUNCTION_TIMEOUT, 35 * 60)
        self.assertGreater(self.runner.TRAIN_WALL_CLOCK_SECONDS, self.runner.TRAIN_FUNCTION_TIMEOUT - 300)

    def test_the_probe_set_is_stratified_five_pilot_prompts(self):
        probes = self.runner.select_probe_prompts()
        self.assertEqual(len(probes), 5)
        self.assertEqual(len({probe["task_id"] for probe in probes}), 5)
        pilot = set(builder.load_tasks(builder.DEFAULT_TASKS))
        self.assertTrue({probe["task_id"] for probe in probes} <= pilot)
        self.assertTrue(all(probe["prompt"] for probe in probes))
        self.assertIn("suite_compile_error", {probe["stratum"] for probe in probes})
        self.assertIn("mastered", {probe["stratum"] for probe in probes})

    def test_a_metric_line_is_parsed_in_both_encodings(self):
        self.assertEqual(
            self.runner._load_metric_line('{"loss": 0.5, "grad_norm": 1.5, "step": 1}')["grad_norm"], 1.5
        )
        self.assertEqual(
            self.runner._load_metric_line("{'loss': 0.5, 'grad_norm': 1.5, 'step': 1}")["loss"], 0.5
        )
        self.assertIsNone(self.runner._load_metric_line("it/s] 100%|##########| 10/10"))

    def test_halos_string_valued_log_line_is_a_step_and_the_summary_is_not(self):
        line = (
            "{'loss': '0.3017', 'grad_norm': '7.108', 'learning_rate': '1.543e-06', "
            "'positive/kl_mean': '0.4233', 'epoch': '0.5333'}"
        )
        record = self.runner._load_metric_line(line)
        self.assertAlmostEqual(record["loss"], 0.3017)
        self.assertAlmostEqual(record["grad_norm"], 7.108)
        self.assertAlmostEqual(record["positive/kl_mean"], 0.4233)
        self.assertIsNone(
            self.runner._load_metric_line("{'train_runtime': '102.3', 'train_loss': '0.06605', 'epoch': '0.6667'}")
        )

    def test_the_memory_sampler_leaves_threads_internal_stop_alone(self):
        # Thread calls ``self._stop()`` out of ``join``: a sampler that defines ``stop``/``_stop`` raises on exit.
        import threading

        sampler = self.runner._MemorySampler(interval=0.01)
        sampler.start()
        report = sampler.finish()
        self.assertFalse(sampler.is_alive())
        self.assertIn("peak_mib", report)
        self.assertTrue(callable(threading.Thread._stop))


class LedgerTest(unittest.TestCase):
    """The ledger still describes the files it pins, and the gate states are the ones the mandate fixed."""

    @classmethod
    def setUpClass(cls):
        cls.ledger = json.loads((ROOT / "gates.json").read_text(encoding="utf-8"))
        cls.g5 = next(gate for gate in cls.ledger["gates"] if gate["gate_id"] == "G5")

    def test_the_gate_states_track_the_approvals(self):
        # G5 is PASS; G6 progresses through IN_PROGRESS/PENDING_HUMAN_REVIEW/PASS, G7 unlocks only once G6 is PASS,
        # and G8 stays locked until G7 has its own approval. The G5 evidence hashes this class pins are unchanged.
        statuses = {gate["gate_id"]: gate["status"] for gate in self.ledger["gates"]}
        self.assertEqual(statuses["G5"], "PASS")
        self.assertIn(statuses["G6"], ("IN_PROGRESS", "PENDING_HUMAN_REVIEW", "PASS"))
        if statuses["G6"] == "PASS":
            self.assertIn(statuses["G7"], ("IN_PROGRESS", "PENDING_HUMAN_REVIEW", "PASS"))
        else:
            self.assertEqual(statuses["G7"], "LOCKED")
        if statuses["G7"] != "PASS":
            self.assertEqual(statuses["G8"], "LOCKED")

    def test_every_pinned_evidence_file_still_hashes_to_its_record(self):
        for key in ("required_evidence", "option_2_lora_evidence"):
            for entry in self.g5.get(key) or []:
                if not entry.get("sha256"):  # a locked gate's placeholder
                    continue
                path = ROOT / entry["path"]
                with self.subTest(path=entry["path"]):
                    self.assertTrue(path.is_file(), entry["path"])
                    self.assertEqual(hashlib.sha256(path.read_bytes()).hexdigest(), entry["sha256"])

    def test_the_option_2_bundle_hash_recomputes(self):
        lines = "".join(
            f"{entry['path']}:{entry['sha256']}\n"
            for entry in sorted(self.g5["option_2_lora_evidence"], key=lambda entry: entry["path"])
        )
        self.assertEqual(hashlib.sha256(lines.encode()).hexdigest(), self.g5["option_2_bundle_sha256"])

    def test_the_option_1_evidence_is_still_listed_beside_it(self):
        paths = {entry["path"] for entry in self.g5["required_evidence"]}
        for path in (
            "gate_evidence/G5/smoke_report.json",
            "gate_evidence/G5/smoke_metrics.jsonl",
            "gate_evidence/G5/sample_completions.md",
            "configs/gemma4-26b-a4b-solbaxbench-offline-grpo-nothink.yaml",
        ):
            self.assertIn(path, paths)

    def test_the_option_2_summary_records_the_measured_run(self):
        summary = self.g5["option_2_summary"]
        self.assertEqual(summary["smoke"]["steps_logged"], 10)
        self.assertTrue(summary["smoke"]["kl_within_bounds"])
        self.assertIsNone(summary["smoke"]["kl_steps_over_guardrail"] or None)
        self.assertTrue(summary["checkpoint"]["weights_updated"])
        self.assertGreater(summary["trainable_parameters"], 0)
        self.assertAlmostEqual(summary["trainable_fraction"], 0.07553, places=5)
        self.assertEqual(summary["reload"]["request_errors"], 0)
        self.assertEqual(summary["token_id_parity"]["train_probes_matched"], 5)


class LoraRunnerTest(unittest.TestCase):
    """G5 Option 2 wiring: the LoRA config, the validation probe set, and the two-half weight-delta proof."""

    @classmethod
    def setUpClass(cls):
        cls.runner = load_modal_runner()
        cls.accepted = set(schema.resolve()["accepted_keys"]) | set(schema.resolve()["external_keys"])
        cls.text, _ = cls.runner.runtime_config(
            cls.runner.LORA_CONFIG_PATH.read_text(encoding="utf-8"),
            cls.runner.smoke_overrides(
                dataset_remote="/mnt/halo/solbaxbench/data/offline_grpo_smoke.jsonl",
                output_dir_remote="/mnt/halo/checkpoints/g5-smoke-nothink-lora",
                kl_beta=0.05,
            ),
            source_name=cls.runner.LORA_CONFIG_PATH.name,
        )
        cls.effective = yaml.safe_load(cls.text)
        cls.pinned = yaml.safe_load(cls.runner.LORA_CONFIG_PATH.read_text(encoding="utf-8"))

    def test_the_lora_smoke_config_carries_no_unknown_keys(self):
        self.assertEqual(sorted(set(self.effective) - self.accepted), [])

    def test_the_only_new_key_is_max_steps(self):
        self.assertEqual(sorted(set(self.effective) - set(self.pinned)), ["max_steps"])

    def test_the_lora_block_survives_the_overrides(self):
        self.assertIs(self.effective["use_peft"], True)
        self.assertEqual(self.effective["lora_r"], 64)
        self.assertEqual(self.effective["lora_alpha"], 64)
        self.assertIs(self.effective["use_rslora"], True)
        self.assertEqual(self.effective["lora_dropout"], 0.0)
        self.assertIs(self.effective["merge_expert_lora_on_save"], True)
        self.assertEqual(
            self.effective["lora_target_modules"],
            ["q_proj", "k_proj", "v_proj", "o_proj", "gate_proj", "up_proj", "down_proj"],
        )

    def test_the_smoke_halves_the_g6_accumulation_to_one_group_per_step(self):
        self.assertEqual(self.pinned["gradient_accumulation_steps"], 8)
        self.assertEqual(self.effective["gradient_accumulation_steps"], 2)
        rows_per_step = 4 * self.effective["gradient_accumulation_steps"] * self.effective["per_device_train_batch_size"]
        self.assertEqual(rows_per_step, 8)

    def test_the_validation_probe_set_is_the_eighteen_val_tasks_and_nothing_else(self):
        prompts = self.runner.select_val_prompts()
        self.assertEqual(len(prompts), 18)
        val_ids = [json.loads(line)["task_id"] for line in (ROOT / "data" / "val.jsonl").read_text().splitlines() if line.strip()]
        self.assertEqual([entry["task_id"] for entry in prompts], val_ids)
        self.assertTrue(all(entry["stratum"] == "val" for entry in prompts))
        self.assertTrue(all(entry["prompt"] for entry in prompts))

    def test_the_runner_never_names_the_heldout_split(self):
        self.assertNotIn("heldout", MODAL_RUNNER.read_text(encoding="utf-8"))

    def test_the_delta_proof_covers_an_attention_and_an_expert_tensor(self):
        weight_map = {
            "model.language_model.layers.0.self_attn.q_proj.weight": "a.safetensors",
            "model.language_model.layers.0.experts.down_proj": "a.safetensors",
            "model.language_model.layers.1.experts.down_proj": "a.safetensors",
        }
        chosen = self.runner._pick_delta_tensors(weight_map, weight_map)
        self.assertEqual(len(chosen), 2)
        self.assertIn("self_attn.q_proj", chosen[0])
        self.assertIn("experts.down_proj", chosen[1])

    def test_an_adapter_directory_without_tensors_is_reported_not_crashed(self):
        with tempfile.TemporaryDirectory() as directory:
            checkpoint = Path(directory)
            (checkpoint / "resume_adapter").mkdir()
            report = self.runner._adapter_report(checkpoint)
            self.assertEqual(report["tensors"], 0)
            self.assertIn("no safetensors adapter file", report["reason"])
            self.assertIsNone(self.runner._adapter_report(checkpoint / "checkpoint-99"))

    def test_both_training_arms_pin_their_own_config(self):
        self.assertIn("lora", self.runner.LORA_CONFIG_PATH.name)
        self.assertNotEqual(self.runner.LORA_CONFIG_PATH, self.runner.PINNED_CONFIG_PATH)
        self.assertNotEqual(self.runner.REMOTE_CONFIG_LORA, self.runner.REMOTE_CONFIG_PINNED)
        self.assertEqual(self.runner.LORA_LABEL, "g5-smoke-nothink-lora")


if __name__ == "__main__":
    unittest.main()
