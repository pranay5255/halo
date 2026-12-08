"""Build an ABI-compatible, always-reverting functional-test control."""

from functools import lru_cache
import json
import os
from pathlib import Path
import subprocess


def _parameters(entries: list[dict], location: str) -> str:
    declarations = []
    for entry in entries:
        kind = entry["type"]
        declared = entry.get("internalType", kind).removeprefix("struct ").removeprefix("enum ").removeprefix("contract ")
        if kind.startswith("tuple") or "[" in kind or kind in {"bytes", "string"}:
            declared += f" {location}"
        declarations.append(declared)
    return ", ".join(declarations)


@lru_cache(maxsize=512)
def source_for_revert_probe(solc: Path, contract_name: str, interface: str, reference: str) -> str:
    request = {
        "language": "Solidity",
        "sources": {
            "IContract.sol": {"content": interface},
            "ReferenceSecure.sol": {"content": reference},
        },
        "settings": {"outputSelection": {"*": {"*": ["abi"]}}},
    }
    build = subprocess.run(
        [str(solc.resolve()), "--standard-json"],
        input=json.dumps(request), capture_output=True, text=True, timeout=30, check=True,
        env={"PATH": os.defpath},
    )
    compiled = json.loads(build.stdout)
    interfaces = compiled["contracts"]["IContract.sol"]["IContract"]["abi"]
    reference_abi = compiled["contracts"]["ReferenceSecure.sol"][contract_name]["abi"]
    declarations = []
    for entry in reference_abi:
        if entry["type"] == "constructor":
            payable = " payable" if entry["stateMutability"] == "payable" else ""
            declarations.append(f"constructor({_parameters(entry['inputs'], 'memory')}){payable} {{}}")
    for entry in interfaces:
        kind = entry["type"]
        if kind == "function":
            inputs = _parameters(entry["inputs"], "calldata")
            outputs = _parameters(entry["outputs"], "memory")
            returns = f" returns ({outputs})" if outputs else ""
            mutability = entry["stateMutability"]
            suffix = "" if mutability == "nonpayable" else f" {mutability}"
            declarations.append(f"function {entry['name']}({inputs}) external{suffix} override{returns} {{ revert(); }}")
        elif kind in {"fallback", "receive"}:
            payable = " payable" if entry["stateMutability"] == "payable" else ""
            declarations.append(f"{kind}() external{payable} override {{ revert(); }}")
    body = "\n".join(f"    {declaration}" for declaration in declarations)
    return (
        'pragma solidity ^0.8.24;\nimport "./IContract.sol";\n'
        f"contract {contract_name} is IContract {{\n{body}\n}}\n"
    )
