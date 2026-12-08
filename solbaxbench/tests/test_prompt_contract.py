import unittest

from scripts.prompt_contract import (
    AdmissionError,
    MAX_CODE_BYTES,
    SYSTEM_PROMPT,
    extract_submission,
    lint_prompt,
    render_prompt,
)


INTERFACE = "interface ICounter { function value() external view returns (uint256); }"
SOURCE = "pragma solidity ^0.8.24; contract Counter { uint256 public value; }"


def tagged(source: str) -> str:
    return f"<CODE>{source}</CODE>"


class PromptContractTest(unittest.TestCase):
    def test_functional_prompt_has_frozen_roles_and_format(self):
        messages = render_prompt("Counter", INTERFACE, "Return the current value.")
        system, user = messages
        self.assertEqual(system, {"role": "system", "content": SYSTEM_PROMPT})
        self.assertEqual(user["role"], "user")
        self.assertIn(f"```solidity\n{INTERFACE}\n```", user["content"])
        self.assertIn("pragma solidity ^0.8.24;", user["content"])
        self.assertIn("Allowed imports: None", user["content"])
        self.assertEqual(user["content"].count("<CODE>"), 2)

    def test_rejects_hint_in_functional_text_or_interface(self):
        for wording in ("reentrancy", "checks-effects", "front running", "ReplayAttack", "ReentrancyGuard"):
            with self.subTest(wording=wording), self.assertRaises(ValueError):
                render_prompt("Counter", INTERFACE, f"Report {wording}.")
        with self.assertRaises(ValueError):
            render_prompt("Counter", "interface ICounter { event Replay(); }", "Emit the event.")

    def test_security_terms_are_matched_at_word_boundaries(self):
        lint_prompt("The total for each tier is displayed.")

    def test_neutral_import_exception_is_narrow(self):
        path = "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol"
        interface = f'import {{SafeERC20}} from "{path}";\n{INTERFACE}'
        render_prompt("Counter", interface, "Return the current value.", (path,))
        with self.assertRaises(ValueError):
            render_prompt("Counter", interface, "Use SafeERC20.", (path,))

    def test_rejects_template_delimiters_in_task_text(self):
        for injected in ("<CODE>", "</CODE>", "```"):
            with self.subTest(delimiter=injected), self.assertRaises(ValueError):
                render_prompt("Counter", INTERFACE, f"Display {injected}.")

    def test_extracts_one_source_file(self):
        self.assertEqual(extract_submission(f"\n<CODE>\n{SOURCE}\n</CODE>\n"), SOURCE)

    def test_rejects_prose_missing_and_duplicate_tags(self):
        for completion in (SOURCE, "Here is code " + tagged(SOURCE), tagged(SOURCE) * 2, tagged(tagged(SOURCE))):
            with self.subTest(completion=completion), self.assertRaisesRegex(AdmissionError, "missing_code_tag"):
                extract_submission(completion)

    def test_rejects_empty_or_comment_only_payloads(self):
        for source in (" ", "// generated source", "/* generated source */"):
            with self.subTest(source=source), self.assertRaisesRegex(AdmissionError, "empty_code"):
                extract_submission(tagged(source))

    def test_enforces_size_in_utf8_bytes(self):
        at_limit = SOURCE + "/*" + " " * (MAX_CODE_BYTES - len(SOURCE) - 4) + "*/"
        self.assertEqual(len(extract_submission(tagged(at_limit)).encode()), MAX_CODE_BYTES)
        above_limit = at_limit.replace(" ", "é", 1)
        with self.assertRaisesRegex(AdmissionError, "oversized"):
            extract_submission(tagged(above_limit))

    def test_checks_direct_and_symbol_imports_against_allowlist(self):
        path = "./ICounter.sol"
        for directive in (f'import "{path}";', f'import {{ICounter}} from "{path}";'):
            source = f"{directive}\n{SOURCE}"
            with self.subTest(directive=directive):
                self.assertEqual(extract_submission(tagged(source), (path,)), source)
                with self.assertRaisesRegex(AdmissionError, "forbidden_import"):
                    extract_submission(tagged(source))

    def test_rejects_path_traversal_even_if_allowlisted(self):
        path = "lib/../ICounter.sol"
        with self.assertRaisesRegex(AdmissionError, "forbidden_import"):
            extract_submission(tagged(f'import "{path}";\n{SOURCE}'), (path,))

    def test_ignores_comment_and_string_literals_during_admission(self):
        source = '// import "Other.sol"; vm.example();\ncontract Counter { string constant NAME = "Vm"; }'
        self.assertEqual(extract_submission(tagged(source)), source)

    def test_rejects_harness_identifiers_and_member_access(self):
        for statement in ("Vm harness;", "address constant HEVM_ADDRESS = address(0);", "vm /* comment */ .example();"):
            with self.subTest(statement=statement), self.assertRaisesRegex(AdmissionError, "forbidden_cheatcode"):
                extract_submission(tagged(f"contract Counter {{ {statement} }}"))

    def test_assembly_permission_is_explicit(self):
        source = "contract Counter { function run() external pure { assembly {} } }"
        with self.assertRaisesRegex(AdmissionError, "forbidden_assembly"):
            extract_submission(tagged(source))
        self.assertEqual(extract_submission(tagged(source), allow_assembly=True), source)


if __name__ == "__main__":
    unittest.main()
