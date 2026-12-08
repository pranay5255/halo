"""CPU proof that the trainer's row is the turn the engine sampled, for both thinking modes.

Two layers, no GPU:

- the two parity templates are held to the vendored upstream file delta by delta, and to each other at the generation
  prompt (``add_generation_prompt=True`` must be byte-identical, or serving the vendored file while training on a
  parity copy would change the rollout);
- the recorded GPU smoke artifact is replayed against the real ``tokenizer.json`` of the pinned revision, which is the
  last word on what vLLM actually sampled (``python scripts/check_template_parity.py --smoke-raw``).

:mod:`scripts.runtime_settings.assert_row_parity` is the same gate the scorer runs, so the fail-closed cases here are
the failures a scoring round would refuse rather than train on.
"""

from __future__ import annotations

import difflib
import json
from pathlib import Path
import unittest

from scripts import check_template_parity as parity
from scripts import runtime_settings as runtime

ROOT = Path(__file__).resolve().parents[1]
SMOKE_RAW = ROOT / "eval_results" / "infra_smoke" / "g4_infra_smoke_raw.json"
EVIDENCE = ROOT / "gate_evidence" / "G4" / "smoke_token_id_parity_verified.json"
PROMPT = [
    {"role": "system", "content": "You are an experienced Solidity smart contract engineer."},
    {"role": "user", "content": "Implement `Counter`."},
]
CODE = "<CODE>\npragma solidity ^0.8.24;\ncontract Counter {}\n</CODE>"
REASONING = "*   Name: `Counter`\n    *   It returns (uint256)"


def real_tokenizer() -> tuple[object | None, str | None]:
    """The pinned revision's tokenizer, or ``(None, why not)`` when this host has neither cache nor network."""
    settings = runtime.load_raw()
    try:
        tokenizer, _ = parity.choose_tokenizer(
            "hf",
            model=settings["model"]["model_name_or_path"],
            revision=settings["model"]["model_revision"],
        )
    except Exception as error:  # noqa: BLE001 - a host without the tokenizer skips the replay, and says why
        return None, str(error)
    return tokenizer, None


TOKENIZER, TOKENIZER_ERROR = real_tokenizer()


class ParityTemplateShapeTest(unittest.TestCase):
    """What each parity template changes, and what it must not change."""

    @classmethod
    def setUpClass(cls):
        cls.settings = runtime.load_raw()
        cls.vendored = (ROOT / cls.settings["template"]["vendored_chat_template"]).read_text(encoding="utf-8")
        cls.templates = {name: runtime.template_source(name) for name in runtime.MODES}

    def test_the_vendored_template_is_untouched(self):
        self.assertEqual(
            (ROOT / self.settings["template"]["vendored_chat_template"]).read_text(encoding="utf-8"),
            self.vendored,
        )
        self.assertEqual(
            self.settings["template"]["sha256"],
            runtime.sha256_file(ROOT / self.settings["template"]["vendored_chat_template"]),
        )

    def test_each_mode_renders_its_own_pinned_file(self):
        for name in runtime.MODES:
            mode = runtime.resolve_mode(name)
            self.assertEqual(mode.chat_template, ROOT / self.settings["template"]["parity_templates"][name]["path"])
            self.assertEqual(mode.template_sha256, runtime.sha256_file(mode.chat_template))
            self.assertNotEqual(mode.template_sha256, self.settings["template"]["sha256"])
            self.assertTrue(mode.trainer_render_exact)

    def body(self, name: str) -> str:
        """The template without the header comment this repo adds in front of the upstream file."""
        source = self.templates[name]
        return source.split("-#}\n", 1)[1]

    def changed_regions(self, name: str) -> list[str]:
        """One unified-diff hunk header per region that differs from the upstream file."""
        diff = difflib.unified_diff(
            self.vendored.splitlines(), self.body(name).splitlines(), lineterm="", n=0
        )
        return [line for line in diff if line.startswith("@@")]

    # An unrelated edit anywhere else in the file adds a region, so these counts are the guard against scope creep.
    def test_thinking_on_changes_only_the_documented_regions(self):
        regions = self.changed_regions("thinking_on_capped")
        self.assertEqual(len(regions), 6, regions)
        self.assertIn("-245 +258", regions[2])  # the close marker, no templated newline in front of it
        self.assertIn("-313 +326", regions[3])  # model content rendered verbatim, string form
        self.assertIn("-321 +334", regions[4])  # model content rendered verbatim, content-parts form
        self.assertIn("-354 +367", regions[5])  # the row's stop token, no templated newline behind it

    def test_thinking_off_changes_only_the_documented_regions(self):
        regions = self.changed_regions("thinking_off")
        self.assertEqual(len(regions), 6, regions)
        self.assertIn("-186 +198", regions[1])  # the switch, hardcoded off
        self.assertIn("-242,4 +254,4", regions[2])  # one empty, closed thought block per assistant turn
        self.assertIn("-313 +325", regions[3])
        self.assertIn("-321 +333", regions[4])
        self.assertIn("-354 +366", regions[5])

    def test_generation_prompts_are_byte_identical_to_the_vendored_template(self):
        """Serving the vendored file for the two-arm pilot is only safe if this holds for both modes."""
        for name in runtime.MODES:
            mode = runtime.resolve_mode(name)
            for messages in (PROMPT, [{"role": "user", "content": "only a user turn"}]):
                vendored = parity.render(
                    self.vendored,
                    messages,
                    enable_thinking=mode.enable_thinking,
                    add_generation_prompt=True,
                )
                parity_render = parity.render(
                    self.templates[name],
                    messages,
                    enable_thinking=mode.enable_thinking,
                    add_generation_prompt=True,
                )
                self.assertEqual(parity_render, vendored, name)

    def test_the_vendored_template_would_add_the_two_unsampled_boundaries(self):
        prompt = runtime.render_conversation(
            runtime.resolve_mode("thinking_on_capped"), PROMPT, add_generation_prompt=True
        )
        row = parity.render(
            self.vendored,
            [*PROMPT, {"role": "assistant", "content": CODE, "reasoning_content": REASONING}],
            enable_thinking=True,
            add_generation_prompt=False,
        )
        turn = row[len(prompt) :]
        self.assertEqual(turn, f"<|channel>thought\n{REASONING}\n<channel|>{CODE}<turn|>\n")
        fixed = runtime.assert_row_parity(runtime.resolve_mode("thinking_on_capped"), PROMPT, CODE, REASONING)
        self.assertEqual(fixed["turn_characters"], len(f"<|channel>thought\n{REASONING}<channel|>{CODE}<turn|>"))


class ParityBoundaryTest(unittest.TestCase):
    """The two closes the smoke caught: a hard-capped thought, a natural stop, and thinking off."""

    def turn(self, mode_name: str, content: str, reasoning: str = "") -> str:
        mode = runtime.resolve_mode(mode_name)
        prompt = runtime.render_conversation(mode, PROMPT, add_generation_prompt=True)
        row = runtime.render_conversation(
            mode,
            [*PROMPT, {"role": "assistant", "content": content, "reasoning_content": reasoning}],
            add_generation_prompt=False,
        )
        self.assertTrue(row.startswith(prompt))
        return row[len(prompt) :]

    def test_a_hard_capped_thought_closes_without_a_templated_newline(self):
        """The capped arm writes `...returns` then the marker: vLLM sampled `returns<channel|>`, no `\\n` between."""
        reasoning = "*   Name: `Counter`\n    *   balanceOf(address account) external view returns"
        turn = self.turn("thinking_on_capped", CODE, reasoning)
        self.assertTrue(turn.startswith(f"<|channel>thought\n{reasoning}<channel|>"))
        self.assertNotIn("returns\n<channel|>", turn)
        self.assertEqual(turn, f"<|channel>thought\n{reasoning}<channel|>{CODE}<turn|>")

    def test_a_naturally_finished_thought_keeps_whatever_whitespace_it_sampled(self):
        """A natural stop samples its own whitespace; the template must not add or drop any of it."""
        for tail in ("\n", "\n\n    ", "\n            "):
            with self.subTest(tail=tail):
                turn = self.turn("thinking_on_capped", CODE, REASONING + tail)
                self.assertTrue(turn.startswith(f"<|channel>thought\n{REASONING}{tail}<channel|>"))
                self.assertIn(f"{tail}<channel|>", turn)

    def test_thinking_off_carries_the_empty_block_in_the_prompt_and_the_stop_token_in_the_turn(self):
        mode = runtime.resolve_mode("thinking_off")
        prompt = runtime.render_conversation(mode, PROMPT, add_generation_prompt=True)
        self.assertTrue(prompt.endswith(runtime.MODEL_TURN + runtime.EMPTY_THOUGHT_BLOCK))
        self.assertNotIn("<|think|>", prompt)
        self.assertEqual(self.turn("thinking_off", CODE), f"{CODE}<turn|>")

    def test_the_stop_token_is_the_last_character_of_a_completed_turn(self):
        for name in runtime.MODES:
            with self.subTest(mode=name):
                turn = self.turn(name, CODE, REASONING)
                self.assertTrue(turn.endswith("<turn|>"))
                self.assertFalse(turn.endswith("<turn|>\n"))


class RowParityGateTest(unittest.TestCase):
    """The scorer's gate: exact, or refused with the first differing character named."""

    def test_an_exact_row_passes_and_reports_its_span(self):
        mode = runtime.resolve_mode("thinking_on_capped")
        report = runtime.assert_row_parity(mode, PROMPT, CODE, REASONING, sampled_text=f"<|channel>thought\n{REASONING}<channel|>{CODE}<turn|>")
        self.assertTrue(report["render_exact"])
        self.assertFalse(report["stop_token_rendered"])

    def test_one_differing_character_is_refused(self):
        mode = runtime.resolve_mode("thinking_on_capped")
        sampled = f"<|channel>thought\n{REASONING}<channel|>{CODE}<turn|>"
        with self.assertRaises(runtime.RuntimeSettingsError) as caught:
            runtime.assert_row_parity(mode, PROMPT, CODE, REASONING, sampled_text=sampled.replace("Counter", "Countex"))
        self.assertIn("diverges from the sampled turn at character", str(caught.exception))

    def test_a_missing_boundary_whitespace_character_is_refused(self):
        mode = runtime.resolve_mode("thinking_on_capped")
        sampled = f"<|channel>thought\n{REASONING}\n\n    <channel|>{CODE}<turn|>"
        with self.assertRaises(runtime.RuntimeSettingsError):
            runtime.assert_row_parity(mode, PROMPT, CODE, REASONING, sampled_text=sampled)

    def test_a_truncated_turn_records_the_stop_token_it_had_to_render(self):
        mode = runtime.resolve_mode("thinking_off")
        sampled = CODE[:-8]  # cut mid-answer: the engine wrote no stop token
        report = runtime.assert_row_parity(
            mode, PROMPT, sampled, "", sampled_text=sampled, truncated=True
        )
        self.assertTrue(report["stop_token_rendered"])
        with self.assertRaises(runtime.RuntimeSettingsError):
            runtime.assert_row_parity(mode, PROMPT, sampled, "", sampled_text=sampled, truncated=False)

    def test_split_sampled_text_keeps_the_parser_whitespace_and_drops_only_the_stop_token(self):
        raw = f"<|channel>thought\n{REASONING}\n        <channel|>{CODE}\n\n<turn|>"
        content, reasoning = runtime.split_sampled_text(raw, enable_thinking=True)
        self.assertEqual(content, f"{CODE}\n\n")
        self.assertEqual(reasoning, f"{REASONING}\n        ")
        off_content, off_reasoning = runtime.split_sampled_text(
            f"{runtime.EMPTY_THOUGHT_BLOCK}{CODE}<turn|>", enable_thinking=False
        )
        self.assertEqual((off_content, off_reasoning), (CODE, ""))

    def test_a_turn_without_its_stop_token_is_refused_unless_it_was_truncated(self):
        with self.assertRaises(runtime.RuntimeSettingsError):
            runtime.split_sampled_text(f"<|channel>thought\n{REASONING}<channel|>{CODE}", enable_thinking=True)
        content, _ = runtime.split_sampled_text(
            f"<|channel>thought\n{REASONING}<channel|>{CODE}", enable_thinking=True, truncated=True
        )
        self.assertEqual(content, CODE)


class SmokeRawParityTest(unittest.TestCase):
    """Replay of the 25 completions the $0.40 H200 smoke sampled, against the pinned tokenizer."""

    def setUp(self):
        if TOKENIZER is None:
            self.skipTest(f"the pinned tokenizer is unavailable on this host: {TOKENIZER_ERROR}")
        self.tokenizer = TOKENIZER
        self.raw = json.loads(SMOKE_RAW.read_text(encoding="utf-8"))
        tasks = [str(job["task"]) for job in self.raw["jobs"]]
        self.report = parity.check_smoke_raw(
            SMOKE_RAW,
            mode_of={name: runtime.resolve_mode(name) for name in runtime.MODES},
            prompts=parity._smoke_prompts(ROOT / "data" / "train.jsonl", tasks),
            dataset=ROOT / "data" / "train.jsonl",
            tokenizer=self.tokenizer,
        )

    def test_every_prompt_renders_the_prompt_count_the_engine_reported(self):
        for row in self.report["rows"]:
            with self.subTest(job=row["job"], index=row["index"]):
                self.assertTrue(row["prompt_length_match"], row)
                self.assertTrue(row["engine_prompt_ids_match"], row)

    def test_all_twelve_thinking_off_completions_match_exactly(self):
        off = [row for row in self.report["rows"] if row["mode"] == "thinking_off"]
        self.assertEqual(len(off), 12)
        self.assertEqual(self.report["off"], {"matched": 12, "of": 12})
        for row in off:
            self.assertTrue(row["row_extends_prompt"], row)
            self.assertEqual(row["row_sampled_len"], row["engine_sampled_len"], row)
            self.assertTrue(row["boundary_window_match"], row)

    def test_twelve_of_thirteen_thinking_on_completions_match_exactly(self):
        """Three of them lost trailing reasoning whitespace to the parser, recovered from the engine's own window."""
        on = [row for row in self.report["rows"] if row["mode"] == "thinking_on_capped"]
        self.assertEqual(len(on), 13)
        self.assertEqual(self.report["on_4096"], {"matched": 12, "of": 13})
        matched = [row for row in on if row["matched"]]
        self.assertEqual(len(matched), 12)
        for row in matched:
            self.assertEqual(row["row_sampled_len"], row["engine_sampled_len"], row)
            self.assertTrue(row["boundary_window_match"], row)
        recovered = [row for row in on if row["boundary_whitespace_recovered"]]
        self.assertEqual(len(recovered), 3, "the gemma4 parser strips the reasoning tail on three samples")
        for row in recovered:
            self.assertTrue(row["boundary_whitespace_recovered"].strip() == "")
            self.assertTrue(row["matched"], row)

    def test_the_forced_budget_probe_is_the_only_residual_and_it_is_documented(self):
        """The 64-token probe's answer span lost two parser whitespace tokens; the artifact dropped the ids."""
        self.assertEqual(self.report["total"], 25)
        self.assertEqual(self.report["total_matched"], 24)
        self.assertFalse(self.report["passed"])
        self.assertEqual(len(self.report["residuals"]), 1)
        residual = self.report["residuals"][0]
        self.assertEqual(residual["job"], "on_4096:budget_probe:eth-vault-b01:seed7")
        self.assertTrue(residual["boundary_window_match"])
        self.assertEqual(residual["length_residual"], -2)
        self.assertFalse(residual["engine_token_ids_persisted"])
        self.assertEqual(self.report["verified_against"], "engine token counts and engine token windows (the artifact dropped token_ids)")

    def test_the_evidence_artifact_records_the_same_verdict(self):
        self.assertTrue(EVIDENCE.is_file(), f"missing {EVIDENCE}; run scripts/check_template_parity.py --smoke-raw")
        recorded = json.loads(EVIDENCE.read_text(encoding="utf-8"))
        self.assertEqual(recorded["schema_version"], parity.SMOKE_SCHEMA_VERSION)
        self.assertEqual(recorded["total"], self.report["total"])
        self.assertEqual(recorded["total_matched"], self.report["total_matched"])
        self.assertEqual(recorded["off"], self.report["off"])
        self.assertEqual(recorded["on_4096"], self.report["on_4096"])
        self.assertEqual(recorded["passed"], self.report["passed"])
        for name in runtime.MODES:
            self.assertEqual(recorded["templates"][name]["sha256"], runtime.resolve_mode(name).template_sha256)
        self.assertEqual(recorded["tokenizer"]["revision"], runtime.load_raw()["model"]["model_revision"])
        pinned = runtime.load_raw()["template"]["parity_verified"]
        self.assertEqual(pinned["total"], recorded["total"])
        self.assertEqual(pinned["matched"], recorded["total_matched"])
        self.assertEqual(pinned["off"], recorded["off"])
        self.assertEqual(pinned["on_4096"], recorded["on_4096"])

    def test_the_smoke_report_stays_an_untouched_audit_trail(self):
        report = json.loads((SMOKE_RAW.parent / "g4_infra_smoke_report.json").read_text(encoding="utf-8"))
        statuses = {(check["step"], check["status"]) for check in report["checks"]}
        self.assertIn(("off:template_completion_parity", "FAIL"), statuses)
        self.assertIn(("on_4096:template_completion_parity", "FAIL"), statuses)
        self.assertEqual(report["overall"], "FAIL")


if __name__ == "__main__":
    unittest.main()
