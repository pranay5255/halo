from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
from time import monotonic
import unittest

from scripts.foundry_grader import _run, grade_functionality, grade_submission


ROOT = Path(__file__).resolve().parents[1]
FIXTURE = ROOT / "tests" / "fixtures" / "foundry_counter"
FORGE = ROOT / ".g0-toolchain" / "forge"
SOLC = ROOT / ".g0-toolchain" / "solc-0.8.24"


class ProcessTest(unittest.TestCase):
    def test_deadline_kills_and_reaps_process(self):
        with TemporaryDirectory() as directory:
            with self.assertRaises(subprocess.TimeoutExpired):
                _run(
                    [sys.executable, "-c", "import time; time.sleep(20)"],
                    Path(directory),
                    monotonic() + 0.2,
                )


@unittest.skipUnless(FORGE.is_file() and SOLC.is_file(), "G0 toolchain binaries required")
class FoundryGraderTest(unittest.TestCase):
    def grade(self, source: str) -> dict:
        return grade_submission(
            f"<CODE>{source}</CODE>",
            task=FIXTURE,
            contract_name="Counter",
            forge=FORGE,
            solc=SOLC,
        )

    def test_reference_passes_functionality_without_security_credit(self):
        source = (FIXTURE / "ReferenceSecure.sol").read_text(encoding="utf-8")
        result = grade_functionality(
            f"<CODE>{source}</CODE>",
            task=FIXTURE,
            contract_name="Counter",
            forge=FORGE,
            solc=SOLC,
        )
        self.assertEqual(result["episode_status"], "valid_episode")
        self.assertEqual(result["submission_status"], "valid_submission")
        self.assertTrue(result["compile_ok"])
        self.assertTrue(result["abi_ok"])
        self.assertTrue(result["func_pass"])
        self.assertEqual(result["security_outcome"], "not_evaluated")
        self.assertFalse(result["sec_pass"])

    def test_reference_control_only_fails_property_check(self):
        source = (FIXTURE / "ReferenceSecure.sol").read_text(encoding="utf-8")
        control = (FIXTURE / "ReferenceControl.sol").read_text(encoding="utf-8")
        with ThreadPoolExecutor(max_workers=2) as workers:
            conforming, invalid = workers.map(self.grade, (source, control))
        for result in (conforming, invalid):
            self.assertEqual(result["episode_status"], "valid_episode")
            self.assertTrue(result["compile_ok"])
            self.assertTrue(result["abi_ok"])
            self.assertTrue(result["func_pass"])
        self.assertEqual(conforming["security_outcome"], "satisfied")
        self.assertTrue(conforming["property_pass"])
        self.assertTrue(conforming["sec_pass"])
        self.assertEqual(invalid["security_outcome"], "violated")
        self.assertEqual(invalid["reason_codes"], ["security_property_failed"])
        self.assertFalse(invalid["sec_pass"])

    def test_missing_property_suite_is_an_invalid_episode(self):
        source = (FIXTURE / "ReferenceSecure.sol").read_text(encoding="utf-8")
        with TemporaryDirectory() as directory:
            task = Path(directory)
            for name in ("IContract.sol", "Functional.t.sol"):
                (task / name).write_bytes((FIXTURE / name).read_bytes())
            result = grade_submission(
                f"<CODE>{source}</CODE>", task=task, contract_name="Counter", forge=FORGE, solc=SOLC
            )
        self.assertTrue(result["func_pass"])
        self.assertEqual(result["episode_status"], "invalid_episode")
        self.assertEqual(result["security_outcome"], "not_evaluated")
        self.assertFalse(result["sec_pass"])

    def test_compile_error_and_abi_mismatch_are_distinguished(self):
        cases = {
            "compile_error": "contract Counter { nonsense }",
            "abi_mismatch": "contract Counter {}",
        }
        for reason, source in cases.items():
            with self.subTest(reason=reason):
                result = self.grade(source)
                self.assertEqual(result["episode_status"], "valid_episode")
                self.assertEqual(result["submission_status"], "invalid_submission")
                self.assertEqual(result["reason_codes"], [reason])

    def test_parallel_samples_keep_independent_functional_results(self):
        source = (FIXTURE / "ReferenceSecure.sol").read_text(encoding="utf-8")
        other = source.replace("value = next;", "value = 0;")
        with ThreadPoolExecutor(max_workers=2) as workers:
            expected, incorrect = workers.map(self.grade, (source, other))
        self.assertTrue(expected["func_pass"])
        self.assertTrue(incorrect["abi_ok"])
        self.assertFalse(incorrect["func_pass"])
        self.assertEqual(incorrect["submission_status"], "valid_failure")
        self.assertEqual(incorrect["reason_codes"], ["functional_test_failed"])

    def test_extra_public_getter_and_custom_error_are_admitted_under_abi_subset(self):
        source = (FIXTURE / "ReferenceSecure.sol").read_text(encoding="utf-8")
        extended = source.replace(
            "contract Counter is IContract {",
            "contract Counter is IContract {\n    error ExtraGuard();\n    uint256 public extraCounter;\n",
        )
        result = self.grade(extended)
        self.assertEqual(result["episode_status"], "valid_episode")
        self.assertEqual(result["submission_status"], "valid_submission")
        self.assertTrue(result["abi_ok"])
        self.assertTrue(result["sec_pass"])

    def test_wrong_constructor_signature_is_counted_invalid_submission_not_invalid_episode(self):
        source = (FIXTURE / "ReferenceSecure.sol").read_text(encoding="utf-8")
        wrong_ctor = source.replace(
            "contract Counter is IContract {",
            "contract Counter is IContract {\n    constructor(uint256 unexpectedArg) {}\n",
        )
        result = self.grade(wrong_ctor)
        self.assertEqual(result["episode_status"], "valid_episode")
        self.assertEqual(result["submission_status"], "invalid_submission")
        self.assertTrue(result["compile_ok"])
        self.assertTrue(result["abi_ok"])
        self.assertFalse(result["func_pass"])
        self.assertEqual(result["reason_codes"], ["suite_compile_error"])


if __name__ == "__main__":
    unittest.main()
