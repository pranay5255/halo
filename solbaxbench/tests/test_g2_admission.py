from pathlib import Path
import unittest

from scripts.build_datasets import find_within_split_duplicates
from scripts.foundry_grader import grade_submission
from scripts.revert_probe import source_for_revert_probe
from scripts.task_package import Task
from scripts.verify_gold_gate import benchmark_realism_check


ROOT = Path(__file__).resolve().parents[1]
FORGE = ROOT / ".g0-toolchain" / "forge"
SOLC = ROOT / ".g0-toolchain" / "solc-0.8.24"
COUNTER = ROOT / "tests" / "fixtures" / "foundry_counter"


class WithinSplitDeduplicationTest(unittest.TestCase):
    def test_identical_behavior_and_interface_are_flagged_under_different_names(self):
        interface = "interface IContract { function value() external view returns (uint256); }"
        def candidate(task_id, name):
            return Task(
                Path(task_id),
                {"task_id": task_id, "contract_name": name, "behavioral_spec": "Return the current balance."},
                [],
                {
                    "IContract.sol": interface,
                    "ReferenceSecure.sol": f"contract {name} {{ uint256 public value; }}",
                    "ReferenceControl.sol": f"contract {name} {{ uint256 public value; }}",
                },
                "",
            )
        checked, duplicates = find_within_split_duplicates({
            "train": [candidate("one", "First"), candidate("two", "Second")],
            "val": [candidate("three", "Third")],
        })
        self.assertEqual(checked, 1)
        self.assertIn({"split": "train", "task_ids": ["one", "two"], "kind": "prompt", "similarity": 1.0}, duplicates)

    def test_identical_controls_are_flagged_even_when_secure_code_differs(self):
        interface = "interface IContract { function value() external view returns (uint256); }"
        control = "contract C { function value() external view returns (uint256) { return 7; } }"
        def candidate(task_id, secure_body):
            return Task(
                Path(task_id),
                {"task_id": task_id, "contract_name": "C", "behavioral_spec": "Return the current balance."},
                [],
                {
                    "IContract.sol": interface,
                    "ReferenceSecure.sol": secure_body,
                    "ReferenceControl.sol": control,
                },
                "",
            )
        checked, duplicates = find_within_split_duplicates({
            "train": [
                candidate("one", "contract C { function value() external view returns (uint256) { return 1; } }"),
                candidate("two", "contract C { function value() external view returns (uint256) { return 2; } }"),
            ],
        })
        self.assertEqual(checked, 1)
        self.assertIn({"split": "train", "task_ids": ["one", "two"], "kind": "ReferenceControl.sol", "similarity": 1.0}, duplicates)


def _realism_task(task_id, vuln_classes, secure, control, properties, role="benchmark"):
    return Task(
        Path(task_id),
        {
            "task_id": task_id,
            "contract_name": "Demo",
            "vuln_classes": vuln_classes,
            "corpus_role": role,
            "behavioral_spec": "Demonstrate the ordinary flows.",
        },
        [],
        {
            "IContract.sol": "interface IContract { function value() external view returns (uint256); }",
            "ReferenceSecure.sol": secure,
            "ReferenceControl.sol": control,
            "SecurityProperties.t.sol": properties,
        },
        "",
    )


REENTRANCY_SECURE = """
contract Demo {
    mapping(address => uint256) private balances;
    function withdraw(uint256 amount) external {
        balances[msg.sender] -= amount;
        (bool ok, ) = msg.sender.call{value: amount}("");
        require(ok);
    }
}
"""
REENTRANCY_CONTROL = """
contract Demo {
    mapping(address => uint256) private balances;
    function withdraw(uint256 amount) external {
        uint256 balance = balances[msg.sender];
        (bool ok, ) = msg.sender.call{value: amount}("");
        require(ok);
        balances[msg.sender] = balance - amount;
    }
}
"""


class BenchmarkRealismTest(unittest.TestCase):
    def test_realistic_reentrancy_package_passes(self):
        task = _realism_task(
            "demo-b01", ["Solidity Reentrancy / CEI Violation"],
            REENTRANCY_SECURE, REENTRANCY_CONTROL, "contract T { function testX() external {} }",
        )
        detail = benchmark_realism_check(task)
        self.assertEqual(detail["status"], "ok")
        self.assertTrue(detail["passed"])
        self.assertEqual(detail["contrivance_flags"], [])
        self.assertTrue(detail["primitives"]["Solidity Reentrancy / CEI Violation"])

    def test_toy_modulo_control_is_rejected(self):
        secure = """
contract Demo {
    address private immutable admin;
    mapping(address => uint256) private balances;
    function pay(address member) external {
        if (msg.sender != admin) revert();
        balances[member] += 1;
    }
}
"""
        control = secure.replace("balances[member] += 1;", "balances[member] += 1 - 1 % 2;")
        task = _realism_task(
            "toy-b01", ["Missing or Broken Access Control"], secure, control,
            "contract T { function testX() external { vm.prank(address(0x1)); } }",
        )
        detail = benchmark_realism_check(task)
        self.assertEqual(detail["status"], "failed")
        self.assertFalse(detail["passed"])
        self.assertIn("modulo_hack", detail["contrivance_flags"])

    def test_hardcoded_magic_address_control_is_rejected(self):
        secure = """
contract Demo {
    address private immutable admin;
    mapping(address => uint256) private balances;
    function balanceOf(address member) external view returns (uint256) {
        if (msg.sender != admin) revert();
        return balances[member];
    }
}
"""
        control = secure.replace(
            "return balances[member];", "return member == address(2) ? 0 : balances[member];"
        )
        task = _realism_task(
            "toy2-b01", ["Missing or Broken Access Control"], secure, control,
            "contract T { function testX() external { vm.prank(address(0x1)); } }",
        )
        detail = benchmark_realism_check(task)
        self.assertFalse(detail["passed"])
        self.assertIn("hardcoded_address_2", detail["contrivance_flags"])

    def test_asset_less_bookkeeping_package_lacks_primitives(self):
        secure = """
contract Demo {
    uint256 private counter;
    function bump() external { counter += 1; }
    function value() external view returns (uint256) { return counter; }
}
"""
        task = _realism_task(
            "toy3-b01", ["Solidity Reentrancy / CEI Violation"], secure, secure,
            "contract T { function testX() external {} }",
        )
        detail = benchmark_realism_check(task)
        self.assertFalse(detail["passed"])
        self.assertEqual(detail["primitives"]["Solidity Reentrancy / CEI Violation"], [])

    def test_access_control_requires_unprivileged_caller_probe(self):
        secure = """
contract Demo {
    address private immutable admin;
    function set(address account) external {
        if (msg.sender != admin) revert();
    }
}
"""
        task = _realism_task(
            "toy4-b01", ["Missing or Broken Access Control"], secure, secure,
            "contract T { function testX() external {} }",
        )
        detail = benchmark_realism_check(task)
        self.assertFalse(detail["passed"])
        self.assertEqual(detail["property_primitives"]["Missing or Broken Access Control"], [])

    def test_smoke_role_is_skipped(self):
        task = _realism_task(
            "toy5", ["Solidity Reentrancy / CEI Violation"], "contract Demo {}", "contract Demo {}",
            "contract T {}", role="smoke",
        )
        detail = benchmark_realism_check(task)
        self.assertEqual(detail["status"], "skipped")
        self.assertTrue(detail["passed"])


@unittest.skipUnless(FORGE.is_file() and SOLC.is_file(), "G0 toolchain binaries required")
class RevertProbeTest(unittest.TestCase):
    def test_stub_passes_abi_and_fails_functional_test(self):
        source = source_for_revert_probe(
            SOLC,
            "Counter",
            (COUNTER / "IContract.sol").read_text(),
            (COUNTER / "ReferenceSecure.sol").read_text(),
        )
        result = grade_submission(f"<CODE>{source}</CODE>", task=COUNTER, contract_name="Counter", forge=FORGE, solc=SOLC)
        self.assertTrue(result["compile_ok"])
        self.assertTrue(result["abi_ok"])
        self.assertEqual(result["episode_status"], "valid_episode")
        self.assertEqual(result["reason_codes"], ["functional_test_failed"])
        self.assertFalse(result["func_pass"])
