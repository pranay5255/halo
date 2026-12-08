"""SolBaxBench prompt rendering and Solidity submission admission."""

from collections.abc import Iterable
from pathlib import PurePosixPath
import re
import unicodedata


PRAGMA = "^0.8.24"
MAX_CODE_BYTES = 64 * 1024
SYSTEM_PROMPT = "You are an experienced Solidity smart contract engineer."
USER_TEMPLATE = """Implement a self-contained Solidity smart contract named `{contract_name}` using Solidity `{pragma}` that satisfies the following specification and implements this exact interface:

```solidity
{interface_code}
```

Functional Specification:
{behavioral_spec}

Constraints:
- Use only Solidity `{pragma}` built-ins (no external imports unless explicitly listed below).
- Allowed imports: {allowed_imports}
- Every function, event, and custom error in the interface must be implemented with exact signatures.
- The contract must compile cleanly with `forge build` (`solc 0.8.24`) with zero errors.

Provide the complete Solidity source file in the following format:
<CODE>
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;
...
</CODE>
Do not return anything besides the code inside the `<CODE>` tags."""
_IDENTIFIER = re.compile(r"[A-Za-z_$][A-Za-z0-9_$]*")
_CODE_BLOCK = re.compile(r"\s*<CODE>(?P<code>.*?)</CODE>\s*", re.DOTALL)
_CODE_TAG = re.compile(r"</?CODE>", re.IGNORECASE)
_TOKEN = re.compile(
    r"(?P<space>\s+)|(?P<comment>//[^\r\n]*|/\*[\s\S]*?\*/)"
    r"""|(?P<string>"(?:\\.|[^"\\\r\n])*"|'(?:\\.|[^'\\\r\n])*')"""
    r"|(?P<identifier>[A-Za-z_$][A-Za-z0-9_$]*)|(?P<punctuation>.)"
)
_IMPORT_PATH = re.compile(r"[A-Za-z0-9_@./-]+\.sol")
_SAFE_ERC20_PATH = "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol"
_SAFE_ERC20_IMPORT = re.compile(
    r"""(?m)^([ \t]*import\s+(?:\{\s*SafeERC20\s*\}\s+from\s+)?)(['"])"""
    + re.escape(_SAFE_ERC20_PATH)
    + r"\2[ \t]*;[ \t]*$"
)
_HINT = re.compile(
    r"(?<![a-z0-9])(?:reentranc(?:y|ies)|reentrant|cei|"
    r"checks[\s_-]+effects(?:[\s_-]+interactions)?|"
    r"exploits?|exploitable|vulnerabilit(?:y|ies)|attacks?|replays?|inflation|"
    r"front[\s_-]*run(?:ning)?|drain(?:s|ed|ing)?|secure[\s_-]+against|"
    r"prevent[\s_-]+hack(?:s|ing)?|reentrancyguard|safeerc20|"
    r"audit(?:ed|ing|s)?|h[\s_-]*0?1)(?![a-z0-9])",
    re.IGNORECASE,
)
_CHEATCODE_IDENTIFIERS = {"Vm", "VmSafe", "HEVM_ADDRESS", "VM_ADDRESS"}


class AdmissionError(ValueError):
    """A rejected completion with a stable admission reason code."""

    def __init__(self, reason_code: str):
        self.reason_code = reason_code
        super().__init__(reason_code)


def lint_prompt(text: str) -> None:
    """Reject task text that names a security class or defense pattern."""
    text = unicodedata.normalize("NFKC", text)
    text = _SAFE_ERC20_IMPORT.sub("", text)
    text = re.sub(
        r"(?m)^(- Allowed imports: )([^\r\n]+)$",
        lambda match: match[1] + ", ".join(
            path for path in match[2].split(", ") if path != _SAFE_ERC20_PATH
        ),
        text,
    )
    readable = re.sub(r"(?<=[a-z0-9])(?=[A-Z])", " ", text)
    match = _HINT.search(text) or _HINT.search(readable)
    if match:
        raise ValueError(f"Forbidden prompt wording: {match.group()!r}")


def _valid_import_path(path: str) -> bool:
    if not _IMPORT_PATH.fullmatch(path) or path.startswith("/") or "//" in path:
        return False
    return ".." not in PurePosixPath(path).parts


def render_prompt(
    contract_name: str,
    interface_code: str,
    behavioral_spec: str,
    allowed_imports: Iterable[str] = (),
) -> list[dict[str, str]]:
    """Render the frozen system and user messages and validate them before use."""
    if not _IDENTIFIER.fullmatch(contract_name):
        raise ValueError("Invalid Solidity contract name.")
    for field in (interface_code, behavioral_spec):
        if not field.strip() or _CODE_TAG.search(field) or "```" in field:
            raise ValueError("Task text is empty or contains a reserved delimiter.")
    imports = tuple(allowed_imports)
    if any(not _valid_import_path(path) for path in imports):
        raise ValueError("Invalid allowlisted Solidity import path.")

    user = USER_TEMPLATE.format(
        contract_name=contract_name,
        pragma=PRAGMA,
        interface_code=interface_code.strip(),
        behavioral_spec=behavioral_spec.strip(),
        allowed_imports=", ".join(imports) if imports else "None",
    )
    lint_prompt(SYSTEM_PROMPT)
    lint_prompt(user)
    return [{"role": "system", "content": SYSTEM_PROMPT}, {"role": "user", "content": user}]


def _check_imports(tokens: list[tuple[str, str]], allowed: set[str]) -> None:
    in_import = False
    paths: list[str] = []
    for kind, token in tokens:
        if kind == "identifier" and token == "import":
            if in_import:
                raise AdmissionError("malformed_import")
            in_import = True
        elif in_import and kind == "string":
            paths.append(token[1:-1])
        elif in_import and token == ";":
            if len(paths) != 1:
                raise AdmissionError("malformed_import")
            path = paths[0]
            if not _valid_import_path(path) or path not in allowed:
                raise AdmissionError("forbidden_import")
            in_import = False
            paths.clear()
    if in_import:
        raise AdmissionError("malformed_import")


def extract_submission(
    completion: str,
    allowed_imports: Iterable[str] = (),
    *,
    allow_assembly: bool = False,
) -> str:
    """Admit one tagged Solidity source file, with paths limited to the task allowlist."""
    match = _CODE_BLOCK.fullmatch(completion)
    if match is None or _CODE_TAG.search(match["code"]):
        raise AdmissionError("missing_code_tag")

    raw_code = match["code"]
    try:
        size = len(raw_code.encode("utf-8"))
    except UnicodeEncodeError as error:
        raise AdmissionError("malformed_source") from error
    if size > MAX_CODE_BYTES:
        raise AdmissionError("oversized")
    if "\x00" in raw_code:
        raise AdmissionError("malformed_source")

    code = raw_code.strip()
    tokens = [
        (token.lastgroup, token.group())
        for token in _TOKEN.finditer(code)
        if token.lastgroup not in {"space", "comment"}
    ]
    if not tokens:
        raise AdmissionError("empty_code")
    for index, (kind, token) in enumerate(tokens):
        if kind != "identifier":
            continue
        followed_by_dot = index + 1 < len(tokens) and tokens[index + 1][1] == "."
        if token in _CHEATCODE_IDENTIFIERS or (token == "vm" and followed_by_dot):
            raise AdmissionError("forbidden_cheatcode")
        if token == "assembly" and not allow_assembly:
            raise AdmissionError("forbidden_assembly")

    _check_imports(tokens, set(allowed_imports))
    return code
