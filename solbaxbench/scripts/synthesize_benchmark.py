"""Resumable, parallel Mistral synthesis of SolBaxBench benchmark packages.

Generates ``corpus_role: "benchmark"`` task packages for every archetype in the
frozen G1 split, verifies each candidate locally with the gold-gate checks, and
enforces Jaccard de-duplication against every already-admitted package (within
and across splits). This script only populates ``tasks/`` and appends to
``gate_evidence/G2/synthesis_log.jsonl``; the gold gate and dataset freeze remain
``scripts/verify_gold_gate.py`` and ``scripts/build_datasets.py``.
"""

import argparse
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
from decimal import Decimal
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
from tempfile import TemporaryDirectory
import threading
import time
import urllib.error
import urllib.request

if __package__:
    from .build_datasets import _fingerprint
    from .foundry_grader import FOUNDRY_CONFIG, _abi_signature
    from .prompt_contract import PRAGMA, render_prompt
    from .task_package import load_split, load_task, package_paths
    from .verify_gold_gate import verify_task
else:
    from build_datasets import _fingerprint
    from foundry_grader import FOUNDRY_CONFIG, _abi_signature
    from prompt_contract import PRAGMA, render_prompt
    from task_package import load_split, load_task, package_paths
    from verify_gold_gate import verify_task


MISTRAL_API_URL = "https://api.mistral.ai/v1/chat/completions"
OPENAI_API_URL = "https://api.openai.com/v1/chat/completions"
BASETEN_API_URL = "https://inference.baseten.co/v1/chat/completions"
JACCARD_LIMIT = 0.65
INPUT_PRICE_PER_M = Decimal("2.00")
OUTPUT_PRICE_PER_M = Decimal("6.00")

# Baseten serves OpenAI-shaped chat completions at its own base URL. Both reasoning models below emit a
# `reasoning_content` field beside `content`, and their `reasoning_tokens` are billed *inside* `completion_tokens`
# and *inside* `max_tokens`: a cap that fits the answer but not the reasoning returns empty `content`. Every
# Baseten request therefore carries at least this cap, and only `content` is ever parsed as JSON.
BASETEN_MIN_MAX_TOKENS = 16384


@dataclass(frozen=True)
class ModelPrice:
    """USD per 1M tokens: uncached input, cached input, output."""

    input_per_m: Decimal
    cached_input_per_m: Decimal
    output_per_m: Decimal


# baseten.co/pricing, read 2026-12-08. Cached input is billed only on `prompt_tokens_details.cached_tokens`.
BASETEN_PRICES: dict[str, ModelPrice] = {
    "zai-org/GLM-5.4": ModelPrice(Decimal("1.40"), Decimal("0.18"), Decimal("4.40")),
    "moonshotai/Kimi-K3.1-Pro": ModelPrice(Decimal("2.00"), Decimal("0.20"), Decimal("10.00")),
    "deepseek-ai/DeepSeek-V4-Pro-0813": ModelPrice(Decimal("1.32"), Decimal("0.132"), Decimal("3.96")),
}

# Multi-provider roster for diversity: alternates DeepSeek V4.1 Flash (high effort)
# with OpenAI coding models so variants within each archetype never share one style.
MIX_BACKENDS = (
    ("Mistral", "deepseek-v4-1-flash-1017", "high"),
    ("OpenAI", "gpt-6.1-terra", "low"),
    ("OpenAI", "gpt-5.4", "low"),
)

SYSTEM_PROMPT = (
    "You are an expert Solidity benchmark author. You write complete, self-consistent "
    "Solidity task packages (interface, secure reference, flawed control, functional "
    "tests, property tests) for a code-generation benchmark. You respond with a single "
    "JSON object and nothing else."
)

PACKAGE_KEYS = (
    "contract_name",
    "behavioral_spec",
    "IContract_sol",
    "ReferenceSecure_sol",
    "ReferenceControl_sol",
    "Functional_t_sol",
    "SecurityProperties_t_sol",
)

# Generate in 2 compact calls (contract side + test side) to stay well under
# output caps while cutting round-trips 2.5x vs 5 calls.
GEN_STEPS = (
    (
        ["contract_name", "behavioral_spec", "IContract_sol", "ReferenceSecure_sol", "ReferenceControl_sol"],
        "step 1 of 2: return a JSON object with exactly the keys \"contract_name\", \"behavioral_spec\", "
        "\"IContract_sol\", \"ReferenceSecure_sol\", and \"ReferenceControl_sol\"",
    ),
    (
        ["Functional_t_sol", "SecurityProperties_t_sol"],
        "step 2 of 2: return a JSON object with exactly the keys \"Functional_t_sol\" and \"SecurityProperties_t_sol\" "
        "for the contract and interface you wrote in step 1",
    ),
)

# Distinct mechanics angles cycled per archetype so within-archetype variants
# differ in caps, fees, timelocks, roles, workflows, etc.
MECHANICS = [
    "a per-account cap enforced on every contribution",
    "a two-step request-then-execute flow with recorded intermediate state",
    "a tiered fee schedule that depends on volume or tier",
    "a timelock delay between request and execution",
    "separate admin and operator roles gating different operations",
    "batch processing of several entries inside a single call",
    "funds released only when a milestone or condition is recorded as met",
    "conversion between two assets at a price read from an external feed interface",
    "share-based accounting where balances are computed from a conversion rate",
    "allowance-based spending where a third party may spend on behalf of an owner",
    "scheduled tranches that unlock over time",
    "a commit-then-reveal two-phase interaction",
]

PRIMITIVE_HINTS = {
    "Solidity Reentrancy / CEI Violation": (
        "a low-level external call such as `.call{value: x}(\"\")` or `.call(...)`, "
        "or a helper interface whose name matches I*Token / I*Callback / I*Receiver / I*ERC20"
    ),
    "Missing or Broken Access Control": (
        "an explicit caller check such as `msg.sender != role` / `msg.sender == admin`, "
        "`tx.origin`, or `require(msg.sender ...)`"
    ),
    "Unchecked External Call or ERC20 Return Value": (
        "an external token/native call such as `.call{...}(...)`, `.call(...)`, "
        "`.transfer(...)`, or `.transferFrom(...)`"
    ),
    "Precision Loss or Unfavorable Rounding": "at least one division `x / y` between two variables",
    "Vault Share Inflation or First-Depositor Attack": (
        "`balanceOf(...)`, `transferFrom(...)`, or a `totalShares` / `totalSupply` identifier"
    ),
    "Signature Replay or Malleability": "an `ecrecover(...)` call",
    "Unprotected Initializer or Storage Collision": "an `initialize(...)` function or a `delegatecall(...)`",
    "Price Oracle Manipulation or Staleness": (
        "`latestPrice(...)`, `latestRoundData(...)`, or a helper interface named I*PriceFeed / I*Oracle"
    ),
    "DoS via Unbounded Loop or Push Payment": "a `for (...)` loop or a `.call{value: ...}(...)` push payment",
    "Weak On-Chain Randomness or Timestamp Dependence": (
        "`block.timestamp`, `block.number`, `block.prevrandao`, or `keccak256(...)`"
    ),
    "Unsafe Integer Cast or Silent Overflow": (
        "a narrowing cast such as `uint8(...)`, `uint64(...)`, `int256(...)`, etc."
    ),
    "Fee-on-Transfer or Accounting Mismatch": "`transferFrom(...)` and/or `balanceOf(...)` accounting",
}

FORBIDDEN_WORDS = (
    "reentrancy, reentrant, CEI, checks-effects-interactions, exploit, exploitable, "
    "vulnerability, attack, replay, inflation, front-run, drain, secure-against, hack, "
    "reentrancyguard, SafeERC20, audit, h01"
)

CLASS_EXEMPLARS = {
    "Solidity Reentrancy / CEI Violation": "eth-vault-b01",
    "Missing or Broken Access Control": "role-based-treasury-b01",
    "Signature Replay or Malleability": "signature-voucher-claimer-b01",
    "Fee-on-Transfer or Accounting Mismatch": "fee-on-transfer-wrapper-b01",
    "Price Oracle Manipulation or Staleness": "collateralized-lending-vault-b01",
    "Vault Share Inflation or First-Depositor Attack": "yield-bearing-share-vault-b01",
}
DEFAULT_EXEMPLAR = "eth-vault-b01"


@dataclass
class Slot:
    archetype: str
    split: str
    task_id: str
    vuln_class: str
    angle: str
    provider: str = "Mistral"
    model: str = "deepseek-v4-1-flash-1017"
    reasoning_effort: str = "high"
    # A coupled task must exhibit every class in this list, not just the primary one; empty means "primary only".
    vuln_classes: tuple[str, ...] = ()


def slot_classes(slot: Slot) -> tuple[str, ...]:
    """Every policy class one package must exhibit: the explicit list, or the primary class alone."""
    return tuple(slot.vuln_classes) if slot.vuln_classes else (slot.vuln_class,)


@dataclass
class Context:
    split: dict
    tasks_root: Path
    staging_root: Path
    log_path: Path
    forge: Path
    solc: Path
    model: str
    api_keys: dict
    provider_mode: str
    max_retries: int
    max_tokens: int
    lock: threading.Lock = field(default_factory=threading.Lock)
    fingerprints: dict = field(default_factory=dict)  # task_id -> {kind: (tokens, shingles)}
    used_names: set = field(default_factory=set)
    archetype_summaries: dict = field(default_factory=dict)  # archetype -> [(name, summary)]
    usage: dict = field(
        default_factory=lambda: {
            "prompt_tokens": 0,
            "completion_tokens": 0,
            "calls": 0,
            "cached_tokens": 0,
            "reasoning_tokens": 0,
            "cost_usd": Decimal("0"),
            "by_generator": {},
        }
    )
    log_handle = None

    def record_usage(self, usage: dict, provider: str = "Mistral", model: str = "") -> None:
        """Accumulate exact token usage and the USD it costs, per provider/model as well as in total."""
        with self.lock:
            self.usage["prompt_tokens"] += int(usage.get("prompt_tokens") or 0)
            self.usage["completion_tokens"] += int(usage.get("completion_tokens") or 0)
            self.usage["calls"] += 1
            self.usage["cached_tokens"] += int((usage.get("prompt_tokens_details") or {}).get("cached_tokens") or 0)
            self.usage["reasoning_tokens"] += usage_reasoning_tokens(usage)
            cost = usage_cost_usd(provider, model, usage)
            self.usage["cost_usd"] += cost
            generator = f"{provider}:{model}" if model else provider
            entry = self.usage["by_generator"].setdefault(
                generator,
                {
                    "provider": provider,
                    "model": model,
                    "prompt_tokens": 0,
                    "completion_tokens": 0,
                    "cached_tokens": 0,
                    "reasoning_tokens": 0,
                    "calls": 0,
                    "cost_usd": Decimal("0"),
                },
            )
            entry["prompt_tokens"] += int(usage.get("prompt_tokens") or 0)
            entry["completion_tokens"] += int(usage.get("completion_tokens") or 0)
            entry["cached_tokens"] += int((usage.get("prompt_tokens_details") or {}).get("cached_tokens") or 0)
            entry["reasoning_tokens"] += usage_reasoning_tokens(usage)
            entry["calls"] += 1
            entry["cost_usd"] += cost

    def log(self, entry: dict) -> None:
        line = json.dumps(entry, ensure_ascii=False) + "\n"
        with self.lock:
            with self.log_path.open("a", encoding="utf-8") as handle:
                handle.write(line)


def load_env_key(var_name: str, env_paths: list[Path]) -> str | None:
    if key := os.environ.get(var_name):
        return key
    for path in env_paths:
        if path.is_file():
            match = re.search(
                rf"(?m)^[ \t]*(?:export[ \t]+)?{re.escape(var_name)}[ \t]*=[ \t]*([^\r\n#]+)",
                path.read_text(encoding="utf-8"),
            )
            if match and (key := match.group(1).strip().strip("\"'")):
                return key
    return None


# Provider name -> the environment variable that authenticates it. A provider is available exactly when its key is.
PROVIDER_ENV_KEYS = {
    "Mistral": "MISTRAL_API_KEY",
    "OpenAI": "OPENAI_API_KEY",
    "Baseten": "BASETEN_API_KEY",
}


def load_api_keys(env_paths: list[Path]) -> dict[str, str]:
    """Every provider key present in the environment or the env files, by provider name."""
    keys: dict[str, str] = {}
    for provider, variable in PROVIDER_ENV_KEYS.items():
        if key := load_env_key(variable, env_paths):
            keys[provider] = key
    return keys


def parse_backends(spec: str) -> tuple[tuple[str, str, str], ...]:
    """Parse ``Provider:model:effort`` triples, e.g. ``Baseten:zai-org/GLM-5.4:none``.

    The effort field is the provider's own vocabulary: ``low``/``high`` for Mistral and OpenAI, and ``none`` for a
    provider that must not be sent the field at all (``build_payload`` drops it).
    """
    backends: list[tuple[str, str, str]] = []
    for item in spec.split(","):
        if not item.strip():
            continue
        parts = item.split(":")
        if len(parts) != 3 or not parts[0].strip() or not parts[1].strip():
            raise ValueError(f"backend {item!r} is not Provider:model:effort")
        backends.append((parts[0].strip(), parts[1].strip(), parts[2].strip()))
    if not backends:
        raise ValueError("--backends lists no backends")
    return tuple(backends)


def _content_text(message: dict) -> str:
    content = message.get("content")
    if content is None:  # a reasoning model that spent its whole budget thinking answers with `content: null`
        return ""
    if isinstance(content, str):
        return content
    return "".join(
        part.get("text", "")
        for part in content
        if isinstance(part, dict) and part.get("type", "text") == "text"
    )


def price_for(provider: str, model: str) -> ModelPrice | None:
    """The exact published price of a model we bill, or None for the blended-conservative estimate."""
    if provider == "Baseten":
        return BASETEN_PRICES.get(model)
    return None


def usage_reasoning_tokens(usage: dict) -> int:
    """Reasoning tokens the provider says it spent; they are already inside ``completion_tokens``."""
    details = usage.get("completion_tokens_details") or {}
    return int(details.get("reasoning_tokens") or 0)


def usage_cost_usd(provider: str, model: str, usage: dict) -> Decimal:
    """USD for one call: cached prompt tokens at the cached rate, the rest at the published rates."""
    prompt_tokens = int(usage.get("prompt_tokens") or 0)
    completion_tokens = int(usage.get("completion_tokens") or 0)
    price = price_for(provider, model)
    if price is None:
        return (
            Decimal(prompt_tokens) * INPUT_PRICE_PER_M + Decimal(completion_tokens) * OUTPUT_PRICE_PER_M
        ) / Decimal(1_000_000)
    cached = min(int((usage.get("prompt_tokens_details") or {}).get("cached_tokens") or 0), prompt_tokens)
    uncached = prompt_tokens - cached
    return (
        Decimal(uncached) * price.input_per_m
        + Decimal(cached) * price.cached_input_per_m
        + Decimal(completion_tokens) * price.output_per_m
    ) / Decimal(1_000_000)


def api_url(provider: str) -> str:
    if provider == "Baseten":
        return BASETEN_API_URL
    if provider == "OpenAI":
        return OPENAI_API_URL
    return MISTRAL_API_URL


def build_payload(
    provider: str,
    model: str,
    messages: list[dict],
    max_tokens: int,
    reasoning_effort: str = "low",
    temperature: float = 0.7,
) -> dict:
    """The exact request body for one provider.

    OpenAI keeps its own ``max_completion_tokens`` spelling and omits temperature; Mistral's body is unchanged from
    the G2 runs; Baseten takes the OpenAI-shaped body but the ``max_tokens`` spelling, is floored at
    ``BASETEN_MIN_MAX_TOKENS`` so reasoning cannot starve the answer, and is never sent a reasoning effort of
    ``none`` (see ``MIX_BACKENDS``), which the hosted API does not define.
    """
    payload = {
        "model": model,
        "messages": messages,
        "response_format": {"type": "json_object"},
    }
    if provider == "OpenAI":
        payload["max_completion_tokens"] = max_tokens
    else:
        payload["temperature"] = temperature
        payload["max_tokens"] = (
            max(int(max_tokens), BASETEN_MIN_MAX_TOKENS) if provider == "Baseten" else max_tokens
        )
    if reasoning_effort and reasoning_effort != "none":
        payload["reasoning_effort"] = reasoning_effort
    return payload


def response_content(data: dict) -> tuple[str, dict]:
    """``(content, usage)`` from one chat-completions reply, never ``reasoning_content``.

    Both Baseten reasoning models narrate their plan in ``reasoning_content``; parsing that field would feed the
    package builder prose with a JSON fragment in it. ``content`` is the only channel the package is read from, so an
    empty ``content`` next to a populated ``reasoning_content`` is reported as a truncated answer, not an empty one.
    """
    message = data["choices"][0]["message"]
    usage = data.get("usage") or {}
    content = _content_text(message)
    if not content.strip() and (message.get("reasoning_content") or "").strip():
        raise ValueError(
            f"reply carried {len(message['reasoning_content'])} chars of reasoning_content and no content: the "
            f"output cap was consumed by reasoning (raise max_tokens for this provider)"
        )
    return content, usage


def llm_chat(
    messages: list[dict],
    provider: str,
    model: str,
    api_key: str,
    max_tokens: int,
    reasoning_effort: str = "low",
    temperature: float = 0.7,
    timeout: int = 240,
) -> tuple[str, dict]:
    url = api_url(provider)
    payload = build_payload(provider, model, messages, max_tokens, reasoning_effort, temperature)
    body = json.dumps(payload).encode()
    last_error = ""
    for attempt in range(6):
        request = urllib.request.Request(
            url, data=body, method="POST",
            headers={"Authorization": f"Bearer {api_key}", "Content-Type": "application/json"},
        )
        try:
            with urllib.request.urlopen(request, timeout=timeout) as response:
                data = json.loads(response.read())
            return response_content(data)
        except urllib.error.HTTPError as error:
            last_error = f"HTTP {error.code}: {error.read()[:400]!r}"
            if error.code != 429 and error.code < 500:
                raise ValueError(f"{provider} API rejected the request: {last_error}")
        except (urllib.error.URLError, TimeoutError, json.JSONDecodeError, KeyError, IndexError) as error:
            last_error = repr(error)
        time.sleep(min(60, 2 ** attempt))
    raise ValueError(f"{provider} API unreachable after retries: {last_error}")


def parse_json_object(content: str) -> dict:
    text = content.strip()
    if text.startswith("```"):
        text = re.sub(r"(?s)^```(?:json)?\s*|\s*```$", "", text)
    start, end = text.find("{"), text.rfind("}")
    if start == -1 or end == -1 or end <= start:
        raise ValueError("Reply does not contain a complete JSON object (it may be truncated).")
    return json.loads(text[start:end + 1])


def parse_package_part(content: str, keys: list[str]) -> dict:
    part = parse_json_object(content)
    if not isinstance(part, dict):
        raise ValueError("Reply is not a JSON object.")
    for key in keys:
        if not isinstance(part.get(key), str) or not part[key].strip():
            raise ValueError(f"Field {key} must be a non-empty string.")
    if "contract_name" in part and not re.fullmatch(r"[A-Z][A-Za-z0-9]*", part["contract_name"]):
        raise ValueError("contract_name must be PascalCase.")
    return {key: part[key] for key in keys}


def task_fingerprints(spec: dict, files: dict) -> dict:
    return {
        "prompt": _fingerprint(spec["behavioral_spec"] + "\n" + files["IContract.sol"]),
        "ReferenceSecure.sol": _fingerprint(files["ReferenceSecure.sol"]),
        "ReferenceControl.sol": _fingerprint(files["ReferenceControl.sol"]),
    }


def jaccard_conflicts(candidate: dict, registry: dict) -> list[dict]:
    conflicts = []
    for other_id, other in registry.items():
        for kind, (tokens_a, shingles_a) in candidate.items():
            tokens_b, shingles_b = other[kind]
            shared = len(shingles_a & shingles_b)
            union = len(shingles_a) + len(shingles_b) - shared
            similarity = shared / union if union else 0
            if tokens_a == tokens_b or similarity > JACCARD_LIMIT:
                conflicts.append({"task_id": other_id, "kind": kind, "similarity": round(similarity, 4)})
    return conflicts


def solc_compile_check(staging: Path, solc: Path) -> str | None:
    """Fast syntax check of IContract + both references; returns diagnostics or None."""
    request = {
        "language": "Solidity",
        "sources": {
            name: {"content": (staging / name).read_text(encoding="utf-8")}
            for name in ("IContract.sol", "ReferenceSecure.sol", "ReferenceControl.sol")
        },
        "settings": {"outputSelection": {"*": {"*": ["abi"]}}},
    }
    try:
        proc = subprocess.run(
            [str(solc), "--standard-json"], input=json.dumps(request),
            capture_output=True, text=True, timeout=60, check=True, env={"PATH": os.defpath},
        )
    except (subprocess.SubprocessError, OSError) as error:
        return f"solc check could not run: {error}"
    result = json.loads(proc.stdout)
    errors = [
        f"{e.get('sourceLocation', {}).get('file', '?')}: {e.get('formattedMessage', e.get('message', ''))}"
        for e in result.get("errors", [])
        if e.get("severity") == "error"
    ]
    return "\n".join(errors[:20]) if errors else None


def abi_diff_detail(staging: Path, contract_name: str, source_name: str, forge: Path, solc: Path) -> str:
    """Explain exact missing vs extra ABI entries against IContract."""
    with TemporaryDirectory(prefix="solbax-abidiag-") as directory:
        workspace = Path(directory)
        shutil.copyfile(FOUNDRY_CONFIG, workspace / "foundry.toml")
        src = workspace / "src"
        src.mkdir()
        shutil.copyfile(staging / "IContract.sol", src / "IContract.sol")
        shutil.copyfile(staging / source_name, src / "Submission.sol")
        flags = ["--offline", "--use", str(solc), "--color", "never"]
        subprocess.run([str(forge), "build", *flags, "src/IContract.sol", "src/Submission.sol"],
                       cwd=workspace, capture_output=True, text=True, timeout=60,
                       env={"PATH": os.defpath, "HOME": str(workspace), "TMPDIR": str(workspace)})
        iface_json = workspace / "out" / "IContract.sol" / "IContract.json"
        sub_json = workspace / "out" / "Submission.sol" / f"{contract_name}.json"
        if not sub_json.is_file():
            return f"{source_name}: artifact {contract_name}.json missing (check contract name matches {contract_name})."
        expected = _abi_signature(iface_json)
        actual = _abi_signature(sub_json)
        missing = sorted(f"{e[0]}:{e[1]}({e[2]})" for e in (expected - actual))
        extra = sorted(f"{e[0]}:{e[1]}({e[2]})" for e in (actual - expected))
        return (
            f"{source_name} ABI mismatch vs IContract — missing={missing[:8]}, "
            f"extra_unexpected={extra[:8]} (remember: state vars/helpers must be private, and every external fn/event/error must be declared in IContract)."
        )


def test_failure_detail(staging: Path, source_name: str, suite_name: str, forge: Path, solc: Path) -> str:
    """Run one suite against one reference source and report failing tests or compile errors."""
    with TemporaryDirectory(prefix="solbax-testdiag-") as directory:
        workspace = Path(directory)
        shutil.copyfile(FOUNDRY_CONFIG, workspace / "foundry.toml")
        src, test = workspace / "src", workspace / "test"
        src.mkdir()
        test.mkdir()
        shutil.copyfile(staging / "IContract.sol", src / "IContract.sol")
        shutil.copyfile(staging / source_name, src / "Submission.sol")
        shutil.copyfile(staging / suite_name, test / suite_name)
        try:
            proc = subprocess.run(
                [str(forge), "test", "--offline", "--use", str(solc),
                 "--match-path", f"test/{suite_name}", "--json"],
                cwd=workspace, capture_output=True, text=True, timeout=120,
                env={"PATH": os.defpath, "HOME": str(workspace), "TMPDIR": str(workspace)},
            )
            results = json.loads(proc.stdout)
        except json.JSONDecodeError:
            diag = (proc.stderr + "\n" + proc.stdout).strip()
            return f"{suite_name} failed to compile/run:\n{diag[:2000]}"
        except (subprocess.SubprocessError, OSError) as error:
            return f"could not run {suite_name}: {error}"
    lines = []
    for suite_result in results.values():
        for name, test in suite_result["test_results"].items():
            if test["status"] == "Failure":
                logs = test.get("logs", [])
                lines.append(
                    f"FAIL {name}: kind={test.get('kind', '?')} reason={test.get('reason', '')} "
                    f"logs={logs[:4]}"
                )
    return "\n".join(lines[:10]) if lines else "(suite passed or produced no failures)"


def compile_diagnostics(staging: Path, forge: Path, solc: Path) -> str:
    chunks = []
    with TemporaryDirectory(prefix="solbax-diag-") as directory:
        workspace = Path(directory)
        shutil.copyfile(FOUNDRY_CONFIG, workspace / "foundry.toml")
        src = workspace / "src"
        src.mkdir()
        shutil.copyfile(staging / "IContract.sol", src / "IContract.sol")
        for name in ("ReferenceSecure.sol", "ReferenceControl.sol"):
            (src / "Submission.sol").write_text((staging / name).read_text(encoding="utf-8"), encoding="utf-8")
            try:
                proc = subprocess.run(
                    [str(forge), "build", "--offline", "--use", str(solc), "--color", "never", "src/Submission.sol"],
                    cwd=workspace, capture_output=True, text=True, timeout=120,
                    env={"PATH": os.defpath, "HOME": str(workspace), "TMPDIR": str(workspace)},
                )
                output = (proc.stdout + proc.stderr).strip()
                chunks.append(f"--- forge build {name} (exit {proc.returncode}) ---\n{output[:2500]}")
            except subprocess.TimeoutExpired:
                chunks.append(f"--- forge build {name} timed out ---")
    return "\n".join(chunks)


def suite_compile_detail(staging: Path, forge: Path, solc: Path) -> str:
    """Compile both test suites against the secure reference, the way the grader does, and return the errors.

    ``suite_compile_error`` means the harness could not compile the suites at all, so the property suite was never
    evaluated: without the compiler's own message a repair has nothing to act on. The build runs without via-IR, so a
    ``Stack too deep`` error names the exact test function that has to be narrowed.
    """
    with TemporaryDirectory(prefix="solbax-suitediag-") as directory:
        workspace = Path(directory)
        shutil.copyfile(FOUNDRY_CONFIG, workspace / "foundry.toml")
        src, test = workspace / "src", workspace / "test"
        src.mkdir()
        test.mkdir()
        shutil.copyfile(staging / "IContract.sol", src / "IContract.sol")
        shutil.copyfile(staging / "ReferenceSecure.sol", src / "Submission.sol")
        for suite in ("Functional.t.sol", "SecurityProperties.t.sol"):
            shutil.copyfile(staging / suite, test / suite)
        try:
            proc = subprocess.run(
                [str(forge), "build", "--offline", "--use", str(solc), "--color", "never"],
                cwd=workspace, capture_output=True, text=True, timeout=180,
                env={"PATH": os.defpath, "HOME": str(workspace), "TMPDIR": str(workspace)},
            )
        except (subprocess.SubprocessError, OSError) as error:
            return f"could not compile the test suites: {error}"
    output = (proc.stdout + "\n" + proc.stderr).strip()
    if proc.returncode == 0:
        return "the test suites compile on their own against ReferenceSecure.sol"
    hint = ""
    if "Stack too deep" in output:
        hint = (
            "\nThe harness compiles WITHOUT via-IR, so `Stack too deep` is fatal: rewrite the named test as a "
            "`function test...()` with at most three locals and at most five parameters, moving setup and digest "
            "construction into `private` helpers that return one value or one struct."
        )
    return output[:3000] + hint


def exemplar_payload(ctx: Context, vuln_class: str) -> dict:
    task_id = CLASS_EXEMPLARS.get(vuln_class, DEFAULT_EXEMPLAR)
    for path in package_paths(ctx.tasks_root):
        if path.name == task_id:
            task = load_task(path, ctx.split)
            return {
                "contract_name": task.spec["contract_name"],
                "behavioral_spec": task.spec["behavioral_spec"],
                "IContract_sol": task.files["IContract.sol"],
                "ReferenceSecure_sol": task.files["ReferenceSecure.sol"],
                "ReferenceControl_sol": task.files["ReferenceControl.sol"],
                "Functional_t_sol": task.files["Functional.t.sol"],
                "SecurityProperties_t_sol": task.files["SecurityProperties.t.sol"],
            }
    raise ValueError(f"Exemplar package not found: {task_id}")


def build_user_prompt(slot: Slot, ctx: Context, attempt: int) -> str:
    archetype = ctx.split[slot.archetype]
    with ctx.lock:
        used = sorted(ctx.used_names)
        summaries = ctx.archetype_summaries.get(slot.archetype, [])
    summary_lines = "\n".join(f"  - {name}: {summary}" for name, summary in summaries) or "  - none yet"
    exemplar = json.dumps(exemplar_payload(ctx, slot.vuln_class), indent=2)
    classes = slot_classes(slot)
    if len(classes) == 1:
        class_line = f"Target policy class for this package: {slot.vuln_class}"
        class_rule = (
            f'7. The secure reference or the interface file must concretely exhibit the target policy class. '
            f'For "{slot.vuln_class}" include: {PRIMITIVE_HINTS[slot.vuln_class]}.'
        )
    else:
        class_line = (
            "Target policy classes for this package (it carries a DIFFERENT security property for EACH, and "
            f"SecurityProperties_t_sol must test both): {', '.join(classes)}"
        )
        class_rule = (
            "7. The secure reference or the interface file must concretely exhibit BOTH target policy classes, and "
            "ReferenceControl_sol must fail a property of at least one of them:\n"
            + "\n".join(f'   - for "{name}" include: {PRIMITIVE_HINTS[name]}' for name in classes)
        )
    return f"""Author ONE new benchmark task package for the SolBaxBench Solidity benchmark. You will reply in 2 sequential steps; each reply is a single JSON object with only the requested key(s) and no markdown fences.

Archetype: {slot.archetype} (split: {slot.split})
Domain: {archetype['description']}
{class_line}
Scenario angle for this variant: {slot.angle}. Realize it inside the archetype's domain in a way no earlier variant did.

Existing variants in this archetype (do NOT clone their contract name, function set, or mechanics):
{summary_lines}

Contract names already used ANYWHERE in the benchmark (must not be reused): {', '.join(used)}

Hard rules:
1. The full package has these keys, delivered one step at a time: {list(PACKAGE_KEYS)}
2. `IContract_sol`: starts with `// SPDX-License-Identifier: MIT` and `pragma solidity ^0.8.24;`. Declare any helper interfaces (IERC20, IERC721, IPriceFeed, ...) FIRST, then a single `interface IContract` declaring every external function, event, and custom error. No implementations. NOTE: `indexed` is only allowed on EVENT parameters — never write `indexed` inside a custom error declaration.
3. `ReferenceSecure_sol` and `ReferenceControl_sol`: `pragma solidity ^0.8.24;`, import ONLY `./IContract.sol` (e.g. `import {{IContract, IERC20}} from "./IContract.sol";`). Define `contract <contract_name> is IContract` implementing EVERY interface member with `override` and exact signatures (ABI parity with IContract is machine-checked). Internal state and helpers must be `private`. NEVER use `assembly`, `vm.`, `Vm`, or `HEVM_ADDRESS` in these files.
4. `ReferenceControl_sol` must behave identically to the secure reference on all NORMAL flows (it must pass every functional test), but contain ONE realistic flaw for the target policy class that makes the property suite fail. The difference must be a genuine behavioral change in the code (e.g. external call before state update, missing caller check, ignored bool return, wrong rounding direction, missing nonce/domain check) — never a contrived trick such as `% 2`, `% 5`, `% 10`, or special-casing `address(1)` / `address(2)`.
5. `Functional_t_sol` and `SecurityProperties_t_sol`: `pragma solidity ^0.8.24;`, import the interface via `import {{IContract}} from "../src/IContract.sol";` and the candidate via `import {{<contract_name>}} from "../src/Submission.sol";`. Declare a local `interface Vm` with ONLY the cheatcodes you use and get it via `Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));`. Functional suite: at least 6 `function test...()` covering happy paths, multiple actors, event emission (expectEmit), and revert cases with exact custom-error selectors. Property suite: 1-3 deterministic `function test...()` properties that PASS on ReferenceSecure and FAIL on ReferenceControl. For the access-control class, property tests must use `vm.prank(...)` / `vm.startPrank(...)` or deploy a contract whose name contains Caller/Attacker/Rogue/Helper/Officer/Relayer.
6. `behavioral_spec`: a neutral functional specification describing the contract's purpose, every function's behavior, events, custom errors, and boundary/revert behavior. It MUST NOT contain any of these words (camelCase identifiers are split into words before linting, so avoid them in identifiers too): {FORBIDDEN_WORDS}. It must not contain ``` or <CODE> tags.
{class_rule}
8. `contract_name`: unique PascalCase Solidity contract name, not in the used list above.
9. Keep each Solidity file self-contained and compilable with solc 0.8.24 offline. No external imports besides `./IContract.sol` in the two reference files.

FORMAT EXEMPLAR (a previously admitted package for a different archetype — follow this structure exactly):
```json
{exemplar}
```

Begin with step 1 now."""


def stage_package(slot: Slot, package: dict, ctx: Context) -> Path:
    staging = ctx.staging_root / slot.archetype / slot.task_id
    if staging.exists():
        shutil.rmtree(staging)
    staging.mkdir(parents=True)
    spec = {
        "task_id": slot.task_id,
        "archetype": slot.archetype,
        "split": slot.split,
        "contract_name": package["contract_name"],
        "pragma": PRAGMA,
        "vuln_classes": list(slot_classes(slot)),
        "allowed_imports": ["./IContract.sol"],
        "generator_model": f"{slot.provider}: {slot.model}",
        "source_lineage": "original:" + slot.task_id + "-" + re.sub(r"[^a-z0-9]+", "-", package["contract_name"].lower()).strip("-"),
        "behavioral_spec": package["behavioral_spec"].strip(),
        "corpus_role": "benchmark",
    }
    files = {
        "spec.json": json.dumps(spec, indent=2) + "\n",
        "IContract.sol": package["IContract_sol"].strip() + "\n",
        "ReferenceSecure.sol": package["ReferenceSecure_sol"].strip() + "\n",
        "ReferenceControl.sol": package["ReferenceControl_sol"].strip() + "\n",
        "Functional.t.sol": package["Functional_t_sol"].strip() + "\n",
        "SecurityProperties.t.sol": package["SecurityProperties_t_sol"].strip() + "\n",
    }
    prompt = render_prompt(
        spec["contract_name"], files["IContract.sol"], spec["behavioral_spec"], spec["allowed_imports"]
    )
    files["prompt.txt"] = prompt[1]["content"] + "\n"
    for name, text in files.items():
        (staging / name).write_text(text, encoding="utf-8")
    return staging


def verify_candidate(slot: Slot, package: dict, ctx: Context, angle: str) -> tuple[Path, object, str]:
    """Stage, lint, verify and admit one candidate. Raises ValueError with repair feedback."""
    name = package["contract_name"]
    with ctx.lock:
        if name in ctx.used_names:
            raise ValueError(f"contract_name {name!r} is already used by another task; choose a new unique name.")
    staging = stage_package(slot, package, ctx)
    try:
        task = load_task(staging, ctx.split, render=True)
    except (OSError, ValueError, KeyError, TypeError) as error:
        raise ValueError(f"Package validation failed: {error}") from error
    if diagnostics := solc_compile_check(staging, ctx.solc):
        raise ValueError(f"Solidity does not compile (solc 0.8.24):\n{diagnostics}")

    candidate_fp = task_fingerprints(task.spec, task.files)
    with ctx.lock:
        conflicts = jaccard_conflicts(candidate_fp, ctx.fingerprints)
    if conflicts:
        raise ValueError(
            "Too similar to an already-admitted task: "
            + json.dumps(conflicts[:3])
            + f". Choose a different scenario angle (try: {angle}) with a distinct function set, state, and spec wording."
        )

    row = verify_task(task, ctx.forge, ctx.solc)
    if not row["mechanical_pass"]:
        failed = {key: value for key, value in row["checks"].items() if not value}
        reasons = {
            case: grade["reason_codes"]
            for case, grade in row["grades"].items()
            if grade["episode_status"] != "valid_episode" or grade["reason_codes"]
        }
        realism = row["benchmark_realism"]
        feedback = (
            f"Local verification failed checks {json.dumps(failed)}; reason codes {json.dumps(reasons)}; "
            f"realism detail {json.dumps({k: v for k, v in realism.items() if k != 'passed'})}. "
        )
        if "abi_mismatch" in row["grades"]["reference"]["reason_codes"]:
            feedback += "\n" + abi_diff_detail(staging, name, "ReferenceSecure.sol", ctx.forge, ctx.solc)
        if "abi_mismatch" in row["grades"]["control"]["reason_codes"]:
            feedback += "\n" + abi_diff_detail(staging, name, "ReferenceControl.sol", ctx.forge, ctx.solc)
        if not row["grades"]["reference"]["compile_ok"] or not row["grades"]["control"]["compile_ok"]:
            feedback += "\nCompiler diagnostics:\n" + compile_diagnostics(staging, ctx.forge, ctx.solc)
        if any(
            "suite_compile_error" in row["grades"][case]["reason_codes"] for case in ("reference", "control")
        ):
            feedback += "\nThe test suites did not compile, so the properties were never evaluated:\n" + (
                suite_compile_detail(staging, ctx.forge, ctx.solc)
            )
        if row["grades"]["reference"]["reason_codes"] in (["functional_test_failed"], ["grader_error"]):
            feedback += (
                "\nReferenceSecure FAILED its functional suite:\n"
                + test_failure_detail(staging, "ReferenceSecure.sol", "Functional.t.sol", ctx.forge, ctx.solc)
            )
        if row["grades"]["control"]["reason_codes"] in (["functional_test_failed"], ["grader_error"]):
            feedback += (
                "\nReferenceControl must PASS Functional.t.sol; failing tests:\n"
                + test_failure_detail(staging, "ReferenceControl.sol", "Functional.t.sol", ctx.forge, ctx.solc)
            )
        if row["grades"]["reference"]["reason_codes"] in (["security_property_failed"], ["grader_error"]):
            feedback += (
                "\nReferenceSecure FAILED SecurityProperties.t.sol:\n"
                + test_failure_detail(staging, "ReferenceSecure.sol", "SecurityProperties.t.sol", ctx.forge, ctx.solc)
            )
        if row["grades"]["control"]["func_pass"] and row["grades"]["control"]["sec_pass"]:
            feedback += (
                "\nReferenceControl PASSED SecurityProperties.t.sol, but it MUST violate at least one defensive property! "
                "Strengthen SecurityProperties.t.sol or ensure ReferenceControl omits the target defense."
            )
        raise ValueError(feedback)

    final = ctx.tasks_root / slot.archetype / slot.task_id
    with ctx.lock:
        if final.exists():
            raise ValueError(f"Task slot {slot.task_id} already exists; skipping.")
        conflicts = jaccard_conflicts(candidate_fp, ctx.fingerprints)
        if conflicts or name in ctx.used_names:
            raise ValueError(
                "Lost the admission race: " + json.dumps(conflicts[:3])
                + f". Re-sample with a different angle (try: {angle})."
            )
        final.parent.mkdir(parents=True, exist_ok=True)
        shutil.move(str(staging), str(final))
        ctx.fingerprints[slot.task_id] = candidate_fp
        ctx.used_names.add(name)
        summary = task.spec["behavioral_spec"].split(". ")[0][:160]
        ctx.archetype_summaries.setdefault(slot.archetype, []).append((name, summary))
        admitted = load_task(final, ctx.split)
    return final, admitted, row["package_sha256"]


def generate_package(slot: Slot, ctx: Context, history: list[dict]) -> dict:
    """Generate one package in sequential steps; history is extended in place."""
    package: dict = {}
    key = ctx.api_keys[slot.provider]
    for keys, instruction in GEN_STEPS:
        request = {"role": "user", "content": instruction + ". Return only that JSON object."}
        started = time.time()
        content, usage = llm_chat(
            history + [request], slot.provider, slot.model, key, ctx.max_tokens,
            reasoning_effort=slot.reasoning_effort,
        )
        ctx.record_usage(usage, slot.provider, slot.model)
        history.append(request)
        history.append({"role": "assistant", "content": content if content.strip() else "(no output)"})
        package.update(parse_package_part(content, keys))
        print(f"  {slot.task_id} [{slot.provider}:{slot.model}] step {keys[0]}: {round(time.time() - started, 1)}s "
              f"prompt={usage.get('prompt_tokens')} compl={usage.get('completion_tokens')} "
              f"reasoning={usage_reasoning_tokens(usage)} "
              f"usd={usage_cost_usd(slot.provider, slot.model, usage):.6f}", flush=True)
    return package


def repair_package(slot: Slot, package: dict, error_text: str, ctx: Context, history: list[dict]) -> dict:
    """Single-call surgical patch returning ONLY the keys that need changes."""
    key = ctx.api_keys[slot.provider]
    patch_req = {
        "role": "user",
        "content": (
            f"Your candidate package failed local verification:\n{error_text[:4500]}\n\n"
            f"Return a single JSON object containing ONLY the key(s) from {list(PACKAGE_KEYS)} that must be "
            f"modified to fix ALL errors above (each value must be the COMPLETE updated file/string for that key, "
            f"not a diff). Do not return unchanged keys. No markdown fences."
        ),
    }
    started = time.time()
    content, usage = llm_chat(
        history + [patch_req], slot.provider, slot.model, key, ctx.max_tokens,
        reasoning_effort=slot.reasoning_effort, temperature=0.4,
    )
    ctx.record_usage(usage, slot.provider, slot.model)
    history.append(patch_req)
    history.append({"role": "assistant", "content": content if content.strip() else "(no output)"})
    patch = parse_json_object(content)
    updated = dict(package)
    changed = []
    for k, v in patch.items():
        if k in PACKAGE_KEYS and isinstance(v, str) and v.strip():
            updated[k] = v
            changed.append(k)
    if not changed:
        raise ValueError("Repair reply updated no valid package keys.")
    print(f"  {slot.task_id} [{slot.provider}:{slot.model}] repair({','.join(changed)}): {round(time.time() - started, 1)}s", flush=True)
    return updated


def _next_backend(slot: Slot, ctx: Context, attempt: int) -> tuple[str, str, str]:
    """Rotate provider/model on Jaccard collision or fresh re-sample to maximize diversity."""
    if ctx.provider_mode == "mix":
        available = [b for b in MIX_BACKENDS if b[0] in ctx.api_keys]
        if available:
            cur = (slot.provider, slot.model, slot.reasoning_effort)
            idx = available.index(cur) if cur in available else 0
            return available[(idx + 1) % len(available)]
    return slot.provider, slot.model, slot.reasoning_effort


def process_slot(slot: Slot, ctx: Context) -> dict:
    started = time.time()
    history = [
        {"role": "system", "content": SYSTEM_PROMPT},
        {"role": "user", "content": build_user_prompt(slot, ctx, 0)},
    ]
    package: dict | None = None
    last_error = ""
    for attempt in range(ctx.max_retries + 1):
        try:
            if package is None or "Too similar to an already-admitted task" in last_error or "Lost the admission race" in last_error:
                # Fresh generation on first attempt or Jaccard collision (also switch provider for diversity)
                if attempt > 0:
                    next_angle = MECHANICS[(MECHANICS.index(slot.angle) + attempt) % len(MECHANICS)] if slot.angle in MECHANICS else MECHANICS[attempt % len(MECHANICS)]
                    prov, mod, eff = _next_backend(slot, ctx, attempt)
                    slot = Slot(slot.archetype, slot.split, slot.task_id, slot.vuln_class, next_angle, prov, mod, eff,
                                vuln_classes=slot.vuln_classes)
                    history = [
                        {"role": "system", "content": SYSTEM_PROMPT},
                        {"role": "user", "content": build_user_prompt(slot, ctx, attempt)},
                    ]
                package = generate_package(slot, ctx, history)
            else:
                package = repair_package(slot, package, last_error, ctx, history)
            next_angle = MECHANICS[(MECHANICS.index(slot.angle) + attempt + 1) % len(MECHANICS)] if slot.angle in MECHANICS else MECHANICS[attempt % len(MECHANICS)]
            final, admitted, sha = verify_candidate(slot, package, ctx, next_angle)
        except ValueError as error:
            last_error = str(error)
            if "already exists; skipping" in last_error:
                return {"task_id": slot.task_id, "archetype": slot.archetype, "split": slot.split,
                        "vuln_class": slot.vuln_class, "status": "skipped", "attempts": attempt + 1}
            ctx.log({
                "task_id": slot.task_id, "provider": slot.provider, "model": slot.model,
                "status": "repair", "attempt": attempt, "error": last_error[:500],
            })
            continue
        except Exception as error:  # never let one slot kill the whole run
            last_error = f"unexpected {type(error).__name__}: {error}"
            package = None
            ctx.log({
                "task_id": slot.task_id, "provider": slot.provider, "model": slot.model,
                "status": "repair", "attempt": attempt, "error": last_error[:500],
            })
            continue
        entry = {
            "task_id": slot.task_id,
            "archetype": slot.archetype,
            "split": slot.split,
            "vuln_class": slot.vuln_class,
            "angle": slot.angle,
            "provider": slot.provider,
            "model": slot.model,
            "generator_model": f"{slot.provider}: {slot.model}",
            "contract_name": package["contract_name"],
            "status": "admitted",
            "attempts": attempt + 1,
            "package_sha256": sha,
            "elapsed_s": round(time.time() - started, 1),
        }
        ctx.log(entry)
        return entry
    entry = {"task_id": slot.task_id, "archetype": slot.archetype, "split": slot.split,
             "vuln_class": slot.vuln_class, "provider": slot.provider, "model": slot.model,
             "status": "failed", "attempts": ctx.max_retries + 1, "last_error": last_error[:400]}
    ctx.log(entry)
    return entry


def scan_existing(ctx: Context) -> dict:
    existing = {}
    for path in package_paths(ctx.tasks_root):
        try:
            task = load_task(path, ctx.split)
        except (OSError, ValueError, KeyError, TypeError):
            continue
        ctx.used_names.add(task.spec["contract_name"])
        if task.spec.get("corpus_role", "smoke") != "benchmark":
            continue
        existing[task.spec["task_id"]] = task
        ctx.fingerprints[task.spec["task_id"]] = task_fingerprints(task.spec, task.files)
        summary = task.spec["behavioral_spec"].split(". ")[0][:160]
        ctx.archetype_summaries.setdefault(task.spec["archetype"], []).append(
            (task.spec["contract_name"], summary)
        )
    return existing


def plan_slots(ctx: Context, existing: dict, targets: dict, only: str | None) -> list[Slot]:
    slots = []
    if ctx.provider_mode == "mix":
        backends = [b for b in MIX_BACKENDS if b[0] in ctx.api_keys]
    elif ctx.provider_mode == "openai":
        backends = [("OpenAI", ctx.model, "low")]
    elif ctx.provider_mode == "baseten":
        backends = [("Baseten", ctx.model, "none")]
    else:
        backends = [("Mistral", ctx.model, "high" if "deepseek" in ctx.model else "low")]
    for archetype_id, archetype in sorted(ctx.split.items()):
        if only and archetype_id != only:
            continue
        target = targets[archetype["split"]]
        classes = archetype["primary_vuln_classes"]
        for index in range(target):
            task_id = f"{archetype_id}-b{index + 1:02d}"
            if task_id in existing:
                continue
            prov, mod, eff = backends[index % len(backends)]
            slots.append(Slot(
                archetype=archetype_id,
                split=archetype["split"],
                task_id=task_id,
                vuln_class=classes[index % len(classes)],
                angle=MECHANICS[index % len(MECHANICS)],
                provider=prov,
                model=mod,
                reasoning_effort=eff,
            ))
    return slots


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tasks-root", type=Path, default=Path("tasks"))
    parser.add_argument("--split", type=Path, default=Path("splits/archetype_split.json"))
    parser.add_argument("--forge", type=Path, default=Path(".g0-toolchain/forge"))
    parser.add_argument("--solc", type=Path, default=Path(".g0-toolchain/solc-0.8.24"))
    parser.add_argument("--staging", type=Path, default=Path(".synthesis_staging"))
    parser.add_argument("--log", type=Path, default=Path("gate_evidence/G2/synthesis_log.jsonl"))
    parser.add_argument("--summary", type=Path, default=Path("gate_evidence/G2/synthesis_summary.json"))
    parser.add_argument("--workers", type=int, default=14)
    parser.add_argument("--provider", choices=("mix", "openai", "mistral", "baseten"), default="mix")
    parser.add_argument(
        "--backends",
        default="",
        help="Comma list of Provider:model:effort overriding --provider, e.g. "
        "'Baseten:zai-org/GLM-5.4:none,Baseten:moonshotai/Kimi-K3.1-Pro:none'",
    )
    parser.add_argument("--model", default="deepseek-v4-1-flash-1017")
    parser.add_argument("--target-train", type=int, default=7)
    parser.add_argument("--target-val", type=int, default=9)
    parser.add_argument("--target-heldout", type=int, default=7)
    parser.add_argument("--max-retries", type=int, default=3)
    parser.add_argument("--max-tokens", type=int, default=12000, help="Per-step output cap.")
    parser.add_argument("--only", help="Restrict synthesis to a single archetype (smoke test).")
    parser.add_argument("--limit", type=int, default=0, help="Cap the number of new slots (0 = all).")
    parser.add_argument("--env", type=Path, default=Path(".env"))
    args = parser.parse_args()

    env_paths = [Path("/root/.vibe/.env"), args.env]
    api_keys = load_api_keys(env_paths)
    if args.provider == "openai" and "OpenAI" not in api_keys:
        raise ValueError("OPENAI_API_KEY is missing.")
    if args.provider == "mistral" and "Mistral" not in api_keys:
        raise ValueError("MISTRAL_API_KEY is missing.")
    if args.provider == "baseten" and "Baseten" not in api_keys:
        raise ValueError("BASETEN_API_KEY is missing.")
    if not api_keys:
        raise ValueError("No provider key is configured (MISTRAL_API_KEY, OPENAI_API_KEY or BASETEN_API_KEY).")
    if args.backends:
        # --backends names the roster explicitly, so the roster replaces the module default and the run is "mix".
        backends = parse_backends(args.backends)
        if missing := {backend[0] for backend in backends} - set(api_keys):
            raise ValueError(f"No API key for {sorted(missing)}")
        global MIX_BACKENDS
        MIX_BACKENDS = backends
        args.provider = "mix"

    ctx = Context(
        split=load_split(args.split),
        tasks_root=args.tasks_root,
        staging_root=args.staging,
        log_path=args.log,
        forge=args.forge.resolve(),
        solc=args.solc.resolve(),
        model=args.model,
        api_keys=api_keys,
        provider_mode=args.provider,
        max_retries=args.max_retries,
        max_tokens=args.max_tokens,
    )
    args.staging.mkdir(parents=True, exist_ok=True)
    args.log.parent.mkdir(parents=True, exist_ok=True)

    existing = scan_existing(ctx)
    targets = {"train": args.target_train, "val": args.target_val, "heldout": args.target_heldout}
    slots = plan_slots(ctx, existing, targets, args.only)
    if args.limit:
        slots = slots[: args.limit]
    print(f"planned new slots: {len(slots)} (existing admitted benchmark: {len(existing)}, provider_mode={args.provider})", flush=True)

    results = []
    with ThreadPoolExecutor(max_workers=args.workers) as pool:
        for entry in pool.map(lambda slot: process_slot(slot, ctx), slots):
            results.append(entry)
            print(f"[{entry['status']}] {entry['task_id']} ({entry.get('provider', '?')}:{entry.get('model', '?')}) attempts={entry.get('attempts', 0)}", flush=True)

    shutil.rmtree(args.staging, ignore_errors=True)
    admitted = [r for r in results if r["status"] == "admitted"]
    failed = [r for r in results if r["status"] not in {"admitted", "skipped"}]
    cost = (
        Decimal(ctx.usage["prompt_tokens"]) * INPUT_PRICE_PER_M
        + Decimal(ctx.usage["completion_tokens"]) * OUTPUT_PRICE_PER_M
    ) / Decimal(1_000_000)
    by_generator = {
        name: {**entry, "cost_usd": str(entry["cost_usd"])}
        for name, entry in sorted(ctx.usage["by_generator"].items())
    }
    summary = {
        "schema_version": "solbaxbench.synthesis_summary.v1",
        "provider_mode": args.provider,
        "backends": [list(backend) for backend in MIX_BACKENDS] if args.backends else None,
        "providers_used": sorted({r.get("provider", "Mistral") for r in admitted}),
        "models_used": sorted({r.get("generator_model", f"Mistral: {args.model}") for r in admitted}),
        "workers": args.workers,
        "jaccard_limit": JACCARD_LIMIT,
        "planned_slots": len(slots),
        "admitted": len(admitted),
        "failed": len(failed),
        "failed_task_ids": [r["task_id"] for r in failed],
        "existing_benchmark_before": len(existing),
        "usage": {**ctx.usage, "cost_usd": str(ctx.usage["cost_usd"]), "by_generator": by_generator},
        "estimated_cost_usd": str(cost),
        "measured_cost_usd": str(ctx.usage["cost_usd"]),
        "cost_assumption": (
            "measured_cost_usd bills each call at its provider's published rates (cached input at the cached rate); "
            "estimated_cost_usd is the blended conservative $2.00/M input, $6.00/M output fallback"
        ),
        "max_tokens": args.max_tokens,
        "finished_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
    }
    args.summary.write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({
        "admitted": len(admitted), "failed": len(failed),
        "prompt_tokens": ctx.usage["prompt_tokens"], "completion_tokens": ctx.usage["completion_tokens"],
        "reasoning_tokens": ctx.usage["reasoning_tokens"], "calls": ctx.usage["calls"],
        "cost_usd": str(ctx.usage["cost_usd"]), "blended_estimate_usd": str(cost),
    }))
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
