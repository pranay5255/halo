"""Load and validate reviewed task packages against the frozen G1 split."""

from dataclasses import dataclass
import hashlib
import json
from pathlib import Path

if __package__:
    from .prompt_contract import PRAGMA, render_prompt
    from .validate_archetype_split import validate_split
else:
    from prompt_contract import PRAGMA, render_prompt
    from validate_archetype_split import validate_split


FILES = (
    "spec.json",
    "prompt.txt",
    "IContract.sol",
    "ReferenceSecure.sol",
    "ReferenceControl.sol",
    "Functional.t.sol",
    "SecurityProperties.t.sol",
)


@dataclass(frozen=True)
class Task:
    path: Path
    spec: dict
    prompt: list[dict[str, str]]
    files: dict[str, str]
    sha256: str


def load_split(path: Path) -> dict[str, dict]:
    validate_split(path)
    split = json.loads(path.read_text(encoding="utf-8"))
    return {entry["archetype_id"]: entry for entry in split["archetypes"]}


def _read_package_file(path: Path) -> str:
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"Expected a local package file: {path}")
    return path.read_text(encoding="utf-8")


def load_task(path: Path, split: dict[str, dict], *, render: bool = False) -> Task:
    if path.is_symlink() or path.parent.is_symlink():
        raise ValueError(f"Expected a local package directory: {path}")
    files = {name: _read_package_file(path / name) for name in FILES if name != "prompt.txt"}
    spec = json.loads(files["spec.json"])
    archetype = spec["archetype"]
    if archetype != path.parent.name or spec["task_id"] != path.name:
        raise ValueError(f"Package location does not match task metadata: {path}")
    if spec["split"] != split[archetype]["split"] or spec["pragma"] != PRAGMA:
        raise ValueError(f"Package split or pragma does not match the G1 contract: {path}")
    classes = spec["vuln_classes"]
    if not classes or set(classes) - set(split[archetype]["primary_vuln_classes"]):
        raise ValueError(f"Policy classes fall outside the archetype coverage: {path}")
    if not spec["source_lineage"].strip() or not spec["generator_model"].strip():
        raise ValueError(f"Missing package provenance: {path}")
    if spec.get("corpus_role", "smoke") not in {"smoke", "benchmark"}:
        raise ValueError(f"Unknown corpus role: {path}")
    if spec["allowed_imports"] != ["./IContract.sol"]:
        raise ValueError(f"Current harness supports the local interface import: {path}")
    prompt = render_prompt(
        spec["contract_name"], files["IContract.sol"], spec["behavioral_spec"], spec["allowed_imports"]
    )
    expected = prompt[1]["content"] + "\n"
    prompt_path = path / "prompt.txt"
    if render and not prompt_path.exists() and not prompt_path.is_symlink():
        prompt_path.write_text(expected, encoding="utf-8")
    files["prompt.txt"] = _read_package_file(prompt_path)
    if files["prompt.txt"] != expected:
        raise ValueError(f"Prompt differs from the frozen renderer: {path}")
    checksums = {
        name: hashlib.sha256((path / name).read_bytes()).hexdigest()
        for name in FILES
    }
    digest = hashlib.sha256(json.dumps(checksums, sort_keys=True).encode()).hexdigest()
    return Task(path, spec, prompt, files, digest)


def package_paths(root: Path) -> list[Path]:
    return sorted(
        entry
        for family in root.iterdir()
        if family.is_dir() and not family.is_symlink()
        for entry in family.iterdir()
        if entry.is_dir() and not entry.is_symlink()
    )
