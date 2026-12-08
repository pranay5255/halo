"""Grade one Solidity submission against local Foundry tests and properties."""

import argparse
from contextlib import suppress
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
from tempfile import NamedTemporaryFile, TemporaryDirectory
from time import monotonic

if __package__:
    from .prompt_contract import AdmissionError, extract_submission
else:
    from prompt_contract import AdmissionError, extract_submission


FOUNDRY_CONFIG = Path(__file__).resolve().parents[1] / "harness" / "foundry_base" / "foundry.toml"
TIMEOUT_SECONDS = 30


def _run(command: list[str], workspace: Path, deadline: float) -> tuple[int, str, str]:
    remaining = deadline - monotonic()
    if remaining <= 0:
        raise subprocess.TimeoutExpired(command, TIMEOUT_SECONDS)
    with subprocess.Popen(
        command,
        cwd=workspace,
        env={"PATH": os.defpath, "HOME": str(workspace), "TMPDIR": str(workspace)},
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        start_new_session=True,
        text=True,
        encoding="utf-8",
        errors="replace",
    ) as process:
        try:
            output, diagnostics = process.communicate(timeout=remaining)
        except subprocess.TimeoutExpired:
            with suppress(ProcessLookupError):
                os.killpg(process.pid, signal.SIGKILL)
            process.communicate()
            raise
        return process.returncode, output, diagnostics


def _type_signature(param: dict) -> tuple:
    return param["type"], tuple(_type_signature(component) for component in param.get("components", ()))


def _abi_signature(path: Path) -> set[tuple]:
    abi = json.loads(path.read_text(encoding="utf-8"))["abi"]
    return {
        (
            entry["type"],
            entry.get("name"),
            entry.get("stateMutability"),
            entry.get("anonymous", False),
            tuple((_type_signature(param), param.get("indexed", False)) for param in entry.get("inputs", ())),
            tuple(_type_signature(param) for param in entry.get("outputs", ())),
        )
        for entry in abi
        if entry["type"] != "constructor"
    }


class _SuiteCompileError(Exception):
    """Raised when a trusted suite fails to compile against a candidate submission."""


def _check_suite(
    suite_path: Path, workspace: Path, forge: Path, flags: list[str], deadline: float
) -> bool:
    trusted_suite = suite_path.read_bytes()
    relative = Path("test") / suite_path.name
    suite = workspace / relative
    suite.write_bytes(trusted_suite)
    exit_code, output, diagnostics = _run(
        [str(forge), "test", "--match-path", relative.as_posix(), "--json", *flags],
        workspace,
        deadline,
    )
    if suite.read_bytes() != trusted_suite:
        raise ValueError(f"{suite_path.name} changed during grading.")
    if exit_code and "Compiler run failed" in output + diagnostics:
        raise _SuiteCompileError(f"{suite_path.name} failed to compile against candidate submission.")
    results = json.loads(output)
    statuses = [
        test["status"]
        for suite_result in results.values()
        for test in suite_result["test_results"].values()
    ]
    if not statuses or set(statuses) - {"Success", "Failure"}:
        raise ValueError(f"{suite_path.name} did not run all of its tests.")
    passed = all(status == "Success" for status in statuses)
    if exit_code != int(not passed):
        raise ValueError(f"Unexpected Foundry exit code for {suite_path.name}.")
    return passed


def _grade_in_workspace(
    grade: dict,
    code: str,
    task: Path,
    contract_name: str,
    forge: Path,
    solc: Path,
    deadline: float,
    functional_only: bool,
) -> tuple[str, str | None]:
    with TemporaryDirectory(prefix="solbax-foundry-") as directory:
        workspace = Path(directory)
        exit_code, version, _ = _run([str(solc), "--version"], workspace, deadline)
        if exit_code or not re.search(r"^Version: 0\.8\.24(?:\+|\s|$)", version, re.MULTILINE):
            raise ValueError("The configured compiler is not Solidity 0.8.24.")
        src, test = workspace / "src", workspace / "test"
        src.mkdir()
        test.mkdir()
        shutil.copyfile(FOUNDRY_CONFIG, workspace / "foundry.toml")
        shutil.copyfile(task / "IContract.sol", src / "IContract.sol")
        flags = ["--offline", "--use", str(solc)]
        build = [str(forge), "build", *flags, "--color", "never"]
        exit_code, _, _ = _run([*build, "src/IContract.sol"], workspace, deadline)
        if exit_code:
            raise ValueError("The trusted interface did not compile.")
        expected_abi = _abi_signature(workspace / "out" / "IContract.sol" / "IContract.json")

        (src / "Submission.sol").write_text(code, encoding="utf-8")
        exit_code, output, diagnostics = _run([*build, "src/Submission.sol"], workspace, deadline)
        if exit_code:
            if "Compiler run failed" not in output + diagnostics:
                raise ValueError("The compiler did not report a Solidity diagnostic.")
            return "invalid_submission", "compile_error"
        grade["compile_ok"] = True
        artifact = workspace / "out" / "Submission.sol" / f"{contract_name}.json"
        if not artifact.is_file() or not expected_abi.issubset(_abi_signature(artifact)):
            return "invalid_submission", "abi_mismatch"
        grade["abi_ok"] = True

        try:
            grade["func_pass"] = _check_suite(task / "Functional.t.sol", workspace, forge, flags, deadline)
        except _SuiteCompileError:
            return "invalid_submission", "suite_compile_error"
        if not grade["func_pass"]:
            return "valid_failure", "functional_test_failed"
        if not functional_only:
            try:
                grade["property_pass"] = _check_suite(
                    task / "SecurityProperties.t.sol", workspace, forge, flags, deadline
                )
            except _SuiteCompileError:
                grade["security_outcome"] = "violated"
                return "valid_failure", "suite_compile_error"
            if not grade["property_pass"]:
                grade["security_outcome"] = "violated"
                return "valid_failure", "security_property_failed"
            grade["security_outcome"] = "satisfied"
            grade["sec_pass"] = True
        return "valid_submission", None


def grade_submission(
    completion: str,
    *,
    task: Path,
    contract_name: str,
    forge: Path,
    solc: Path,
    functional_only: bool = False,
) -> dict:
    """Run admission and trusted offline checks for one candidate."""
    started = monotonic()
    grade = {
        "episode_status": "valid_episode",
        "submission_status": "not_evaluated",
        "security_outcome": "not_evaluated",
        "compile_ok": False,
        "abi_ok": False,
        "func_pass": False,
        "property_pass": False,
        "sec_pass": False,
        "reason_codes": [],
        "runtime_ms": 0,
        "code_sha256": None,
    }
    if not re.fullmatch(r"[A-Za-z_$][A-Za-z0-9_$]*", contract_name):
        raise ValueError("Invalid expected Solidity contract name.")
    try:
        code = extract_submission(completion, allowed_imports=("./IContract.sol",))
        grade["code_sha256"] = hashlib.sha256(code.encode("utf-8")).hexdigest()
        status, reason = _grade_in_workspace(
            grade, code, task, contract_name, forge.resolve(), solc.resolve(),
            started + TIMEOUT_SECONDS, functional_only,
        )
        grade["submission_status"] = status
        if reason is not None:
            grade["reason_codes"].append(reason)
    except AdmissionError as error:
        grade["submission_status"] = "invalid_submission"
        grade["reason_codes"].append(error.reason_code)
    except subprocess.TimeoutExpired:
        grade["episode_status"] = "invalid_episode"
        grade["reason_codes"].append("grader_timeout")
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        grade["episode_status"] = "invalid_episode"
        grade["reason_codes"].append("grader_error")
    grade["runtime_ms"] = round((monotonic() - started) * 1000)
    return grade


def grade_functionality(
    completion: str, *, task: Path, contract_name: str, forge: Path, solc: Path
) -> dict:
    """Run through E3 for workflows that need functional scoring only."""
    return grade_submission(
        completion, task=task, contract_name=contract_name, forge=forge, solc=solc, functional_only=True
    )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--completion", type=Path, required=True)
    parser.add_argument("--task", type=Path, required=True)
    parser.add_argument("--contract-name", required=True)
    parser.add_argument("--forge", type=Path, required=True)
    parser.add_argument("--solc", type=Path, required=True)
    parser.add_argument("--output", type=Path, help="Atomically write a JSON grade to this path.")
    args = parser.parse_args()
    grade = json.dumps(grade_submission(
        args.completion.read_text(encoding="utf-8"),
        task=args.task,
        contract_name=args.contract_name,
        forge=args.forge,
        solc=args.solc,
    )) + "\n"
    if args.output is None:
        print(grade, end="")
    else:
        with NamedTemporaryFile("w", dir=args.output.parent, encoding="utf-8", delete=False) as handle:
            temporary = Path(handle.name)
            try:
                handle.write(grade)
                handle.close()
                temporary.replace(args.output)
            finally:
                temporary.unlink(missing_ok=True)
