"""Redact and export all SolBaxBench coding-agent trajectories into per-harness folders.

Covers all five coding-agent harnesses used on SolBaxBench:
  - opencode    (/root/.local/share/opencode/opencode.db — Gemini 4 Neon via OpenRouter & Google AI Plan)
  - vibe        (/root/.vibe/logs/session/unified — Mistral Large 4 & DeepSeek V4.1 Flash)
  - codex       (/root/.codex/sessions — GPT-6.2-Sol & GPT-6.2-Astra)
  - antigravity (/root/.gemini/antigravity-cli — Gemini 4 Neon / Hydrogen)
  - claude-code (/root/.claude/projects/-root-experiments-erogat-short — Claude Opus 5.5)

Only sessions whose workspace is SolBaxBench (/root/experiments/erogat-short or
/root/experiments/halo-private[/solbaxbench]) are exported. Unrelated projects
(ethpredict, Olmo-RewardHacking, recoverable-probes, EVMbench-plus-plus, hermes)
are strictly excluded.

Usage:
  python3 solbaxbench/scripts/export_all_trajectories.py
  REDACT_TERMS='email@example.com,name' python3 solbaxbench/scripts/export_all_trajectories.py
  python3 solbaxbench/scripts/export_all_trajectories.py --harnesses opencode,claude-code

This script contains no personal identifiers or secrets; all secret values and
personal git author terms are harvested dynamically at runtime and never printed.
"""

from __future__ import annotations

import argparse
import collections
import datetime
import glob
import json
import os
import re
import shutil
import sqlite3
import subprocess
from pathlib import Path
from typing import Any

OUT_ROOT = Path("/root/experiments/halo-private/trajectories")
OPENCODE_DB = Path("/root/.local/share/opencode/opencode.db")
VIBE_ROOT = Path("/root/.vibe/logs/session/unified")
CODEX_ROOT = Path("/root/.codex/sessions")
ANTIGRAVITY_CLI_ROOT = Path("/root/.gemini/antigravity-cli")
CLAUDE_SRC = Path("/root/.claude/projects/-root-experiments-erogat-short")
CLAUDE_JOB_TIMELINE = Path("/root/.claude/jobs/01327c68/timeline.jsonl")

SOLBAX_DIR_PREFIXES = (
    "/root/experiments/erogat-short",
    "/root/experiments/halo-private",
)

PUBLIC_HANDLE = "pranay5255"

SAFE_EMAIL_DOMAINS = {
    "example.com",
    "test.com",
    "localhost",
    "users.noreply.github.com",
    "github.com",
    "whitecircle.ai",
    "whitecircle.com",
    "anthropic.com",
    "openai.com",
    "huggingface.co",
    "modal.com",
    "baseten.co",
    "openrouter.ai",
    "5zbm.l.time4vps.cloud",
    "app.local",
}

PERSONAL_EMAIL_DOMAINS = {
    "gmail.com",
    "googlemail.com",
    "erogat.ai",
    "outlook.com",
    "hotmail.com",
    "protonmail.com",
    "proton.me",
    "icloud.com",
    "yahoo.com",
}


def is_solbax_dir(path_str: str | None) -> bool:
    if not path_str:
        return False
    p = path_str.replace("file://", "").rstrip("/")
    return any(p == pref or p.startswith(pref + "/") for pref in SOLBAX_DIR_PREFIXES)


def ms_to_iso(ms: int | float | None) -> str:
    if not ms:
        return ""
    return datetime.datetime.fromtimestamp(ms / 1000.0, datetime.timezone.utc).strftime(
        "%Y-%m-%dT%H:%M:%S.%f"
    )[:-3] + "Z"


def clip(val: Any, limit: int) -> str:
    s = val if isinstance(val, str) else json.dumps(val, ensure_ascii=False)
    if len(s) <= limit:
        return s
    return s[:limit] + f"\n… [{len(s) - limit} more chars]"


def _harvest_json_secrets(obj: Any, sink: dict[str, str], prefix: str) -> None:
    secret_key_rx = re.compile(
        r"(token|secret|key|password|cookie|bearer|auth|credential|refresh|access|jwt)", re.I
    )
    if isinstance(obj, dict):
        for k, v in obj.items():
            if isinstance(v, str) and len(v) >= 16 and secret_key_rx.search(str(k)):
                if not v.startswith(("http://", "https://", "/")):
                    sink[v] = f"{prefix}_{re.sub(r'[^A-Z0-9]+', '_', str(k).upper()).strip('_')}"
            else:
                _harvest_json_secrets(v, sink, prefix)
    elif isinstance(obj, list):
        for item in obj:
            _harvest_json_secrets(item, sink, prefix)


class Redactor:
    def __init__(self) -> None:
        self.literals: dict[str, str] = {}
        self.patterns: list[tuple[re.Pattern[str], str]] = []
        self.counts: collections.Counter[str] = collections.Counter()
        self._load_secrets()
        self._load_patterns()
        # Sort longest literal first so full values match before any substring
        self.sorted_literals = sorted(self.literals.items(), key=lambda kv: -len(kv[0]))

    def _add_literal(self, value: str, label: str, min_len: int = 12) -> None:
        v = (value or "").strip().strip("\"'")
        if len(v) < min_len:
            return
        if v.lower() == PUBLIC_HANDLE:
            return
        self.literals[v] = label

    def _load_secrets(self) -> None:
        # 1. .env files
        for envf in (
            "/root/experiments/halo-private/solbaxbench/.env",
            "/root/experiments/halo-private/.env",
            "/root/experiments/erogat-short/.env",
            "/root/.vibe/.env",
        ):
            if os.path.exists(envf):
                with open(envf, errors="ignore") as f:
                    for line in f:
                        m = re.match(r"\s*(?:export\s+)?([A-Z0-9_]+)\s*=\s*(.+)", line)
                        if m:
                            self._add_literal(m.group(2), m.group(1), min_len=10)

        # 2. HF token
        hf_tok = Path("/root/.cache/huggingface/token")
        if hf_tok.exists():
            self._add_literal(hf_tok.read_text(errors="ignore"), "HF_TOKEN")

        # 3. Modal config
        modal_toml = Path("/root/.modal.toml")
        if modal_toml.exists():
            for line in modal_toml.read_text(errors="ignore").splitlines():
                m = re.match(r'\s*(token_id|token_secret)\s*=\s*"([^"]+)"', line)
                if m:
                    self._add_literal(m.group(2), "MODAL_" + m.group(1).upper())

        # 4. Baseten / Truss config
        trussrc = Path("/root/.trussrc")
        if trussrc.exists():
            for line in trussrc.read_text(errors="ignore").splitlines():
                m = re.match(r"\s*api_key\s*[:=]\s*(.+)", line, re.I)
                if m:
                    self._add_literal(m.group(1), "BASETEN_API_KEY")

        # 5. GitHub CLI token
        try:
            t = subprocess.run(
                ["gh", "auth", "token"], capture_output=True, text=True, timeout=5
            ).stdout.strip()
            self._add_literal(t, "GH_TOKEN")
        except Exception:
            pass

        # 6. JSON credential stores (Codex, Claude, OpenCode service, Gemini OAuth)
        for path_str, prefix in (
            ("/root/.codex/auth.json", "CODEX"),
            ("/root/.claude/.credentials.json", "CLAUDE"),
            ("/root/.config/opencode/service.json", "OPENCODE"),
            ("/root/.gemini/jetski-standalone-oauth-token", "GEMINI_OAUTH"),
            ("/root/.gemini/antigravity-cli/antigravity-oauth-token", "ANTIGRAVITY_OAUTH"),
        ):
            p = Path(path_str)
            if p.exists():
                try:
                    raw = p.read_text(errors="ignore").strip()
                    obj = json.loads(raw)
                    _harvest_json_secrets(obj, self.literals, prefix)
                except Exception:
                    if len(raw) >= 20 and "\n" not in raw:
                        self._add_literal(raw, prefix)

        # 7. OpenCode credential table in opencode.db
        if OPENCODE_DB.exists():
            try:
                con = sqlite3.connect(f"file:{OPENCODE_DB}?mode=ro", uri=True, timeout=15)
                for (val,) in con.execute("SELECT value FROM credential").fetchall():
                    if not val:
                        continue
                    try:
                        obj = json.loads(val)
                        _harvest_json_secrets(obj, self.literals, "OPENCODE_CRED")
                    except Exception:
                        self._add_literal(str(val), "OPENCODE_CRED", min_len=16)
                con.close()
            except Exception:
                pass

        # 8. Sensitive process env vars
        sens_rx = re.compile(
            r"(API_KEY|TOKEN|SECRET|PASSWORD|PRIVATE_KEY|ENVIRONMENT_ID)", re.I
        )
        for k, v in os.environ.items():
            if sens_rx.search(k) and len(v) >= 12:
                self._add_literal(v, k)

    def _load_patterns(self) -> None:
        self.patterns.extend(
            [
                (re.compile(r"hf_[A-Za-z0-9]{25,}"), "HF_TOKEN"),
                (re.compile(r"sk-[A-Za-z0-9_\-]{20,}"), "API_KEY"),
                (
                    re.compile(
                        r"(?:ghp|gho|ghs|ghu)_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{35,}"
                    ),
                    "GH_TOKEN",
                ),
                (re.compile(r"AKIA[0-9A-Z]{16}"), "AWS_KEY"),
                (re.compile(r"AIza[0-9A-Za-z\-_]{35}"), "GOOGLE_API_KEY"),
                (re.compile(r"ya29\.[0-9A-Za-z\-_]{20,}"), "GOOGLE_OAUTH_TOKEN"),
                (
                    re.compile(
                        r"eyJ[A-Za-z0-9_\-]{15,}\.eyJ[A-Za-z0-9_\-]{15,}\.[A-Za-z0-9_\-]{15,}"
                    ),
                    "JWT",
                ),
                (
                    re.compile(
                        r"-----BEGIN [A-Z ]*PRIVATE KEY-----.*?-----END [A-Z ]*PRIVATE KEY-----",
                        re.S,
                    ),
                    "PRIVATE_KEY",
                ),
                (re.compile(r"(?:ak|as)-[A-Za-z0-9]{20,}"), "MODAL_TOKEN"),
                (re.compile(r"(?i)(Bearer\s+)[A-Za-z0-9_\-\.]{24,}"), "BEARER_TOKEN"),
                (
                    re.compile(
                        r"(?i)(Env\s*id\s*=\s*)[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"
                    ),
                    "WHITECIRCLE_ENVIRONMENT_ID",
                ),
            ]
        )

        # Personal email domains (linear-time bounded quantifiers, no backtracking)
        dom_alt = "|".join(re.escape(d) for d in sorted(PERSONAL_EMAIL_DOMAINS))
        self.patterns.append(
            (
                re.compile(
                    rf"(?<![A-Za-z0-9._%+-])[A-Za-z0-9._%+-]{{1,64}}@(?:{dom_alt})(?![A-Za-z0-9.-])",
                    re.I,
                ),
                "EMAIL",
            )
        )

        # Harvest personal git author name/email from local erogat-short history (runtime only)
        personal_terms: list[str] = []
        for repo in ("/root/experiments/erogat-short", "/root/experiments/halo-private"):
            if not os.path.isdir(os.path.join(repo, ".git")):
                continue
            for fmt in ("%ae", "%an"):
                try:
                    out = subprocess.run(
                        ["git", "-C", repo, "log", "-n", "10", f"--format={fmt}"],
                        capture_output=True,
                        text=True,
                        timeout=5,
                    ).stdout
                    for item in set(x.strip() for x in out.splitlines() if x.strip()):
                        low = item.lower()
                        if low in ("root", PUBLIC_HANDLE):
                            continue
                        if "@" in item:
                            dom = item.split("@", 1)[1].lower()
                            if dom not in SAFE_EMAIL_DOMAINS:
                                personal_terms.append(item)
                        elif len(item) >= 4:
                            personal_terms.append(item)
                except Exception:
                    pass

        # Extra REDACT_TERMS from environment (same convention as export_claude_sessions.py)
        for term in filter(
            None, (t.strip() for t in os.environ.get("REDACT_TERMS", "").split(","))
        ):
            personal_terms.append(term)

        # Emails first, then longest names first; use word boundaries for non-emails so pranay5255 stays intact
        seen: set[str] = set()
        emails = [t for t in personal_terms if "@" in t]
        names = [t for t in personal_terms if "@" not in t]
        for term in sorted(emails, key=len, reverse=True) + sorted(
            names, key=len, reverse=True
        ):
            low = term.lower()
            if low in seen or low == PUBLIC_HANDLE:
                continue
            seen.add(low)
            if "@" in term:
                self.patterns.append((re.compile(re.escape(term), re.I), "EMAIL"))
            else:
                self.patterns.append(
                    (
                        re.compile(
                            rf"(?<![A-Za-z0-9_]){re.escape(term)}(?![A-Za-z0-9_])", re.I
                        ),
                        "USER",
                    )
                )

    def redact(self, text: str) -> str:
        if not text:
            return text
        s = text
        for val, label in self.sorted_literals:
            if val in s:
                self.counts[label] += s.count(val)
                s = s.replace(val, f"[REDACTED:{label}]")
        for rx, label in self.patterns:
            if label in ("BEARER_TOKEN", "WHITECIRCLE_ENVIRONMENT_ID") and rx.groups == 1:
                s, n = rx.subn(rf"\1[REDACTED:{label}]", s)
            else:
                s, n = rx.subn(f"[REDACTED:{label}]", s)
            if n:
                self.counts[label] += n
        return s

    def redact_obj(self, obj: Any) -> Any:
        if isinstance(obj, str):
            return self.redact(obj)
        if isinstance(obj, list):
            return [self.redact_obj(x) for x in obj]
        if isinstance(obj, dict):
            return {k: self.redact_obj(v) for k, v in obj.items()}
        return obj


# ---------------------------------------------------------------------------
# 1. OpenCode exporter (SQLite: opencode.db)
# ---------------------------------------------------------------------------


def export_opencode(redactor: Redactor) -> list[dict[str, Any]]:
    out_dir = OUT_ROOT / "opencode"
    out_dir.mkdir(parents=True, exist_ok=True)
    if not OPENCODE_DB.exists():
        return []

    con = sqlite3.connect(f"file:{OPENCODE_DB}?mode=ro", uri=True, timeout=30)
    cur = con.cursor()
    sessions = cur.execute(
        """
        SELECT id, parent_id, directory, title, agent, model, version,
               cost, tokens_input, tokens_output, tokens_reasoning,
               tokens_cache_read, tokens_cache_write,
               time_created, time_updated, time_busy, time_idle, idle_outcome
        FROM session_v2
        ORDER BY time_created ASC
        """
    ).fetchall()

    index: list[dict[str, Any]] = []
    for row in sessions:
        (
            sid,
            parent_id,
            directory,
            title,
            agent,
            model_json,
            version,
            cost,
            tok_in,
            tok_out,
            tok_reas,
            tok_cr,
            tok_cw,
            tc,
            tu,
            tb,
            ti,
            idle_outcome,
        ) = row
        if not is_solbax_dir(directory):
            continue

        msgs = cur.execute(
            """
            SELECT id, type, seq, time_created, time_updated, data
            FROM session_message
            WHERE session_id = ?
            ORDER BY seq ASC
            """,
            (sid,),
        ).fetchall()

        parts_by_msg: dict[str, list[dict[str, Any]]] = collections.defaultdict(list)
        for mid, ordinal, ptype, call_id, ptc, ptu, pdata in cur.execute(
            """
            SELECT message_id, ordinal, type, call_id, time_created, time_updated, data
            FROM session_part
            WHERE session_id = ?
            ORDER BY message_id ASC, ordinal ASC
            """,
            (sid,),
        ).fetchall():
            try:
                parsed_p = json.loads(pdata) if pdata else {}
            except Exception:
                parsed_p = {"raw": pdata}
            parts_by_msg[mid].append(
                {
                    "ordinal": ordinal,
                    "type": ptype,
                    "call_id": call_id,
                    "time_created": ms_to_iso(ptc),
                    "time_updated": ms_to_iso(ptu),
                    "data": parsed_p,
                }
            )

        models_counter: collections.Counter[str] = collections.Counter()
        user_prompts = 0
        assistant_turns = 0
        tool_calls = 0
        records: list[dict[str, Any]] = []
        md_lines: list[str] = []

        for mid, mtype, seq, mtc, mtu, mdata in msgs:
            try:
                d = json.loads(mdata) if mdata else {}
            except Exception:
                d = {"raw": mdata}
            ps = parts_by_msg.get(mid, [])
            ts = ms_to_iso(mtc)
            ts_short = ts[:19].replace("T", " ")

            if mtype == "user":
                user_prompts += 1
                md_lines.append(f"\n---\n### USER [{ts_short}]\n\n{d.get('text', '')}\n")
            elif mtype == "assistant":
                assistant_turns += 1
                m = d.get("model") or {}
                prov = m.get("providerID") or ""
                mod = m.get("id") or ""
                var = m.get("variant") or ""
                m_label = f"{prov}/{mod}" + (f" ({var})" if var else "") if mod else "unknown"
                models_counter[m_label] += 1
                hdr_emitted = False
                for p in ps:
                    pt = p["type"]
                    pd = p["data"] if isinstance(p["data"], dict) else {}
                    if pt == "reasoning" and (pd.get("text") or "").strip():
                        if not hdr_emitted:
                            md_lines.append(f"\n**ASSISTANT [{ts_short}]** `{m_label}`\n")
                            hdr_emitted = True
                        md_lines.append(
                            f"<details><summary>reasoning</summary>\n\n{clip(pd['text'].strip(), 1500)}\n</details>\n"
                        )
                    elif pt == "text" and (pd.get("text") or "").strip():
                        if not hdr_emitted:
                            md_lines.append(f"\n**ASSISTANT [{ts_short}]** `{m_label}`\n")
                            hdr_emitted = True
                        md_lines.append(f"\n{pd['text']}\n")
                    elif pt == "tool":
                        tool_calls += 1
                        if not hdr_emitted:
                            md_lines.append(f"\n**ASSISTANT [{ts_short}]** `{m_label}`\n")
                            hdr_emitted = True
                        tname = pd.get("name", "tool")
                        st = pd.get("state") or {}
                        inp = st.get("input") or {}
                        desc = inp.get("description") or inp.get("path") or inp.get("url") or ""
                        body = (
                            inp.get("command")
                            or inp.get("code")
                            or inp.get("prompt")
                            or inp.get("path")
                            or json.dumps(inp, ensure_ascii=False)
                        )
                        md_lines.append(
                            f"\n`{tname}` — {desc}\n```\n{clip(body, 1500)}\n```\n"
                        )
                        status = st.get("status", "")
                        if status == "error":
                            md_lines.append(
                                f"<details><summary>tool error</summary>\n\n```\n{clip(st.get('error', ''), 2500)}\n```\n</details>\n"
                            )
                        else:
                            content = st.get("content")
                            if isinstance(content, list):
                                out_txt = "\n".join(
                                    x.get("text", "")
                                    for x in content
                                    if isinstance(x, dict) and x.get("text")
                                )
                            else:
                                out_txt = str(content or "")
                            if out_txt.strip():
                                md_lines.append(
                                    f"<details><summary>tool result ({status})</summary>\n\n```\n{clip(out_txt, 2500)}\n```\n</details>\n"
                                )
            elif mtype == "model-switched":
                md_lines.append(
                    f"\n> **Model switched [{ts_short}]:** `{json.dumps(d.get('previous'))}` → `{json.dumps(d.get('model'))}`\n"
                )
            elif mtype == "location-switched":
                md_lines.append(
                    f"\n> **Location switched [{ts_short}]:** `{(d.get('previous') or {}).get('location')}` → `{d.get('location')}`\n"
                )
            elif mtype == "compaction":
                md_lines.append(
                    f"\n> **Compaction summary [{ts_short}]:** {clip(d.get('summary', ''), 1200)}\n"
                )
            elif mtype == "synthetic":
                txt = (d.get("text") or "").strip()
                if txt:
                    md_lines.append(
                        f"\n<details><summary>system/background event [{ts_short}]</summary>\n\n```\n{clip(txt, 1500)}\n```\n</details>\n"
                    )

            records.append(
                {
                    "record_type": "message",
                    "session_id": sid,
                    "message_id": mid,
                    "seq": seq,
                    "type": mtype,
                    "time_created": ts,
                    "time_updated": ms_to_iso(mtu),
                    "data": d,
                    "parts": ps,
                }
            )

        start_iso = ms_to_iso(tc)
        end_iso = ms_to_iso(tu)
        folder_name = f"{start_iso[:10]}_{sid[:12]}"
        folder = out_dir / folder_name
        folder.mkdir(parents=True, exist_ok=True)

        meta_record = {
            "record_type": "session_meta",
            "harness": "opencode",
            "session_id": sid,
            "parent_id": parent_id,
            "directory": directory,
            "title": title,
            "agent": agent,
            "final_model": json.loads(model_json) if model_json else None,
            "models_used_assistant_turns": dict(models_counter),
            "version": version,
            "start": start_iso,
            "end": end_iso,
            "active_at_export": bool(tb and (not ti or tb > ti)),
            "cost_usd_metered": round(float(cost or 0.0), 6),
            "tokens": {
                "input": tok_in,
                "output": tok_out,
                "reasoning": tok_reas,
                "cache_read": tok_cr,
                "cache_write": tok_cw,
            },
            "counts": {
                "messages": len(records),
                "user_prompts": user_prompts,
                "assistant_turns": assistant_turns,
                "tool_calls": tool_calls,
            },
        }

        all_recs = [meta_record] + records
        with open(folder / "session.jsonl", "w", encoding="utf-8") as f:
            for rec in all_recs:
                clean_rec = redactor.redact_obj(rec)
                f.write(json.dumps(clean_rec, ensure_ascii=False) + "\n")

        models_md = ", ".join(f"`{k}` ×{v}" for k, v in models_counter.most_common()) or "none"
        header = (
            f"# OpenCode session `{sid}`\n\n"
            f"- Title: {title}\n"
            f"- Directory: `{directory}`\n"
            f"- Start: `{start_iso}`\n"
            f"- End: `{end_iso}`"
            + (" *(active at export time)*" if meta_record["active_at_export"] else "")
            + "\n"
            f"- Models (assistant turns): {models_md}\n"
            f"- Messages: {len(records)}; user prompts: {user_prompts}; assistant turns: {assistant_turns}; tool calls: {tool_calls}\n"
            f"- Tokens: input={tok_in:,}, output={tok_out:,}, reasoning={tok_reas:,}; metered OpenRouter cost=${float(cost or 0):.2f} (Google AI Plan metered at $0.00)\n"
            f"- Secrets and personal identifiers redacted as `[REDACTED:…]`. Tool results clipped to 2,500 chars; full structured records in `session.jsonl`.\n"
        )
        (folder / "transcript.md").write_text(
            redactor.redact(header + "".join(md_lines)), encoding="utf-8"
        )

        index.append(
            {
                "harness": "opencode",
                "session": sid,
                "folder": folder_name,
                "title": title,
                "directory": directory,
                "start": start_iso,
                "end": end_iso,
                "active_at_export": meta_record["active_at_export"],
                "models": dict(models_counter),
                "records": len(all_recs),
                "user_prompts": user_prompts,
                "assistant_turns": assistant_turns,
                "tool_calls": tool_calls,
                "cost_usd_metered": meta_record["cost_usd_metered"],
            }
        )

    con.close()
    (out_dir / "index.json").write_text(json.dumps(index, indent=2) + "\n", encoding="utf-8")
    return index


# ---------------------------------------------------------------------------
# 2. Mistral Vibe exporter (/root/.vibe/logs/session/unified)
# ---------------------------------------------------------------------------


def _load_vibe_messages(session_dir: Path) -> tuple[list[dict[str, Any]], dict[str, Any], list[str]]:
    meta = (
        json.loads((session_dir / "meta.json").read_text(errors="ignore"))
        if (session_dir / "meta.json").exists()
        else {}
    )
    cur = (
        json.loads((session_dir / "CURRENT").read_text(errors="ignore"))
        if (session_dir / "CURRENT").exists()
        else {}
    )
    gen = cur.get("generation")
    gen_seq = cur.get("snapshot_sequence", 0)
    children: list[str] = []
    model = (meta.get("config") or {}).get("active_model") or (meta.get("config") or {}).get(
        "model_name"
    )
    messages: list[dict[str, Any]] = []

    if gen:
        rs_p = session_dir / "generations" / gen / "runtime-state.json"
        if rs_p.exists():
            rs = json.loads(rs_p.read_text(errors="ignore"))
            children = rs.get("children") or []
            if not model:
                model = (rs.get("core_settings") or {}).get("model_name") or ""
        man_p = session_dir / "generations" / gen / "manifest.json"
        if man_p.exists():
            man = json.loads(man_p.read_text(errors="ignore"))
            for cid in (man.get("checkpoint") or {}).get("chunks") or []:
                cp = session_dir / "chunks" / f"{cid}.json"
                if cp.exists():
                    chunk = json.loads(cp.read_text(errors="ignore"))
                    if isinstance(chunk, list):
                        messages.extend(chunk)

    # Also capture journal events if no checkpoint chunks were persisted (e.g. interrupted mid-run)
    if not messages:
        for jf in sorted(glob.glob(str(session_dir / "journal" / "*.jsonl"))):
            if os.path.getsize(jf) == 0:
                continue
            with open(jf, errors="ignore") as f:
                for line in f:
                    try:
                        ev = json.loads(line)
                    except Exception:
                        continue
                    t = ev.get("type")
                    if t in ("core_input", "action_result", "action_intent"):
                        messages.append({"source": "journal", "event_type": t, "payload": ev.get("payload")})

    meta_out = {
        "session_id": session_dir.name,
        "start": meta.get("start_time", ""),
        "end": meta.get("end_time", ""),
        "directory": meta.get("origin_directory", ""),
        "model": model or "",
        "snapshot_sequence": gen_seq,
        "children": children,
    }
    return messages, meta_out, children


def _vibe_text(val: Any) -> str:
    if isinstance(val, str):
        return val
    if isinstance(val, list):
        parts = []
        for x in val:
            if isinstance(x, str):
                parts.append(x)
            elif isinstance(x, dict):
                parts.append(str(x.get("text") or x.get("content") or ""))
        return "\n".join(p for p in parts if p)
    if isinstance(val, dict):
        return str(val.get("text") or val.get("content") or "")
    return str(val or "")


def _render_vibe_md(messages: list[dict[str, Any]]) -> tuple[str, int, int]:
    md: list[str] = []
    user_prompts = 0
    tool_calls = 0
    for item in messages:
        if item.get("source") == "journal":
            et = item.get("event_type", "journal")
            pl = item.get("payload") or {}
            if et == "core_input":
                inp = pl.get("input") or pl
                if isinstance(inp, dict) and inp.get("content"):
                    md.append(
                        f"\n---\n### USER (journal)\n\n{clip(_vibe_text(inp['content']), 2500)}\n"
                    )
                    user_prompts += 1
            elif et == "action_result":
                res = (pl.get("result") or {}).get("result") or {}
                parts = res.get("parts") or []
                for b in parts:
                    if not isinstance(b, dict):
                        continue
                    bt = b.get("type")
                    if bt == "text":
                        t = _vibe_text(b.get("text")).strip()
                        if t:
                            md.append(f"\n**ASSISTANT (journal)**\n\n{t}\n")
                    elif bt == "tool_call":
                        tool_calls += 1
                        md.append(
                            f"\n`{b.get('name', 'tool')}`\n```\n{clip(b.get('arguments', ''), 1500)}\n```\n"
                        )
            continue

        m = item.get("message") or {}
        role = m.get("role", "")
        content = m.get("content")
        if role == "user":
            user_prompts += 1
            txt = _vibe_text(content)
            md.append(f"\n---\n### USER\n\n{txt}\n")
        elif role == "assistant":
            if isinstance(content, list):
                for b in content:
                    if not isinstance(b, dict):
                        continue
                    bt = b.get("type")
                    if bt == "reasoning":
                        rt = _vibe_text(b.get("content")).strip()
                        if rt:
                            md.append(
                                f"<details><summary>reasoning</summary>\n\n{clip(rt, 1200)}\n</details>\n"
                            )
                    elif bt == "text":
                        tt = _vibe_text(b.get("text")).strip()
                        if tt:
                            md.append(f"\n**ASSISTANT**\n\n{tt}\n")
                    elif bt == "tool_call":
                        tool_calls += 1
                        args = b.get("arguments")
                        if isinstance(args, dict) and "raw" in args:
                            args = args["raw"]
                        md.append(
                            f"\n`{b.get('name', 'tool')}`\n```\n{clip(args or '', 1500)}\n```\n"
                        )
            elif isinstance(content, str) and content.strip():
                md.append(f"\n**ASSISTANT**\n\n{content}\n")
        elif role == "tool":
            tname = m.get("name", "tool")
            txt = _vibe_text(content)
            md.append(
                f"<details><summary>tool result ({tname})</summary>\n\n```\n{clip(txt, 2500)}\n```\n</details>\n"
            )
    return "".join(md), user_prompts, tool_calls


def export_vibe(redactor: Redactor) -> list[dict[str, Any]]:
    out_dir = OUT_ROOT / "vibe"
    out_dir.mkdir(parents=True, exist_ok=True)
    if not VIBE_ROOT.exists():
        return []

    index: list[dict[str, Any]] = []
    # Main sessions first (child-* sessions are exported inside their parent's subagents/ folder)
    dirs = sorted(
        d for d in VIBE_ROOT.iterdir() if d.is_dir() and not d.name.startswith("child-")
    )
    for d in dirs:
        msgs, meta, children = _load_vibe_messages(d)
        if not is_solbax_dir(meta.get("directory")):
            continue
        start = meta.get("start") or ""
        date_pfx = start[:10] if len(start) >= 10 else "unknown"
        folder_name = f"{date_pfx}_{d.name[:8]}"
        folder = out_dir / folder_name
        folder.mkdir(parents=True, exist_ok=True)

        meta_rec = {"record_type": "session_meta", "harness": "vibe", **meta}
        with open(folder / "session.jsonl", "w", encoding="utf-8") as f:
            f.write(json.dumps(redactor.redact_obj(meta_rec), ensure_ascii=False) + "\n")
            for m in msgs:
                f.write(json.dumps(redactor.redact_obj(m), ensure_ascii=False) + "\n")

        body_md, user_prompts, tool_calls = _render_vibe_md(msgs)

        sub_md = ""
        sub_count = 0
        if children:
            (folder / "subagents").mkdir(exist_ok=True)
            for ch in children:
                cid = ch if isinstance(ch, str) else (ch.get("session_id") or ch.get("id") or "")
                cdir = VIBE_ROOT / cid
                if not cid or not cdir.is_dir():
                    continue
                sub_count += 1
                cmsgs, cmeta, _ = _load_vibe_messages(cdir)
                cmeta_rec = {
                    "record_type": "session_meta",
                    "harness": "vibe-subagent",
                    "parent_session_id": d.name,
                    **cmeta,
                }
                with open(folder / "subagents" / f"{cid}.jsonl", "w", encoding="utf-8") as sf:
                    sf.write(json.dumps(redactor.redact_obj(cmeta_rec), ensure_ascii=False) + "\n")
                    for cm in cmsgs:
                        sf.write(json.dumps(redactor.redact_obj(cm), ensure_ascii=False) + "\n")
                cmd, _, _ = _render_vibe_md(cmsgs)
                sub_md += f"\n\n## Subagent `{cid}`\n" + cmd

        # Extract concise title from first user message
        title = ""
        for m in msgs[:5]:
            mm = m.get("message") or {}
            if mm.get("role") == "user":
                c = mm.get("content")
                if isinstance(c, list):
                    title = " ".join(b.get("text", "") for b in c if isinstance(b, dict)).strip()
                else:
                    title = str(c or "").strip()
                title = title.splitlines()[0][:120] if title else ""
                break

        header = (
            f"# Mistral Vibe session `{d.name}`\n\n"
            f"- Start: `{meta['start']}`\n"
            f"- End: `{meta['end']}`\n"
            f"- Directory: `{meta['directory']}`\n"
            f"- Model: `{meta['model']}`\n"
            f"- Messages/events: {len(msgs)}; user prompts: {user_prompts}; tool calls: {tool_calls}; subagents: {sub_count}\n"
            f"- Secrets and personal identifiers redacted as `[REDACTED:…]`. Tool results clipped to 2,500 chars; full records in `session.jsonl`.\n"
        )
        (folder / "transcript.md").write_text(
            redactor.redact(header + body_md + sub_md), encoding="utf-8"
        )

        index.append(
            {
                "harness": "vibe",
                "session": d.name,
                "folder": folder_name,
                "title": redactor.redact(title),
                "directory": meta["directory"],
                "start": meta["start"],
                "end": meta["end"],
                "model": meta["model"],
                "records": len(msgs) + 1,
                "user_prompts": user_prompts,
                "tool_calls": tool_calls,
                "subagents": sub_count,
            }
        )

    index.sort(key=lambda x: x["start"])
    (out_dir / "index.json").write_text(json.dumps(index, indent=2) + "\n", encoding="utf-8")
    return index


# ---------------------------------------------------------------------------
# 3. Codex exporter (/root/.codex/sessions)
# ---------------------------------------------------------------------------


def export_codex(redactor: Redactor) -> list[dict[str, Any]]:
    out_dir = OUT_ROOT / "codex"
    out_dir.mkdir(parents=True, exist_ok=True)
    if not CODEX_ROOT.exists():
        return []

    index: list[dict[str, Any]] = []
    for path_str in sorted(glob.glob(str(CODEX_ROOT / "**" / "*.jsonl"), recursive=True)):
        p = Path(path_str)
        cwd = ""
        sid = ""
        models: collections.Counter[str] = collections.Counter()
        first_ts = ""
        last_ts = ""
        raw_lines = p.read_text(errors="ignore").splitlines()
        parsed: list[dict[str, Any]] = []
        for line in raw_lines:
            try:
                d = json.loads(line)
            except Exception:
                continue
            ts = d.get("timestamp") or ""
            if ts:
                if not first_ts:
                    first_ts = ts
                last_ts = ts
            t = d.get("type")
            pl = d.get("payload") or {}
            if t == "session_meta":
                cwd = pl.get("cwd", "")
                sid = pl.get("id", p.stem)
            elif t == "turn_context" and pl.get("model"):
                models[pl["model"]] += 1
            parsed.append(d)

        if not is_solbax_dir(cwd):
            continue

        date_pfx = first_ts[:10] if len(first_ts) >= 10 else "unknown"
        folder_name = f"{date_pfx}_{sid[:8]}"
        folder = out_dir / folder_name
        folder.mkdir(parents=True, exist_ok=True)

        redacted_lines: list[str] = []
        for line in raw_lines:
            rl = redactor.redact(line)
            # Validate JSON integrity; fall back to object-level redaction if needed
            try:
                json.loads(rl)
                redacted_lines.append(rl)
            except Exception:
                try:
                    obj = json.loads(line)
                    redacted_lines.append(
                        json.dumps(redactor.redact_obj(obj), ensure_ascii=False)
                    )
                except Exception:
                    continue

        (folder / "session.jsonl").write_text(
            "\n".join(redacted_lines) + "\n", encoding="utf-8"
        )

        md: list[str] = []
        user_prompts = 0
        tool_calls = 0
        title = ""
        for d in parsed:
            if d.get("type") != "response_item":
                continue
            ts = (d.get("timestamp") or "")[:19].replace("T", " ")
            pl = d.get("payload") or {}
            pt = pl.get("type")
            role = pl.get("role")
            if pt == "message" and role == "user":
                c = pl.get("content") or []
                txt = "\n".join(
                    x.get("text", "") for x in c if isinstance(x, dict) and x.get("text")
                ).strip()
                if (
                    not txt
                    or txt.startswith("<environment_context>")
                    or txt.startswith("# AGENTS.md")
                    or txt.startswith("<permissions")
                ):
                    continue
                user_prompts += 1
                if not title and not txt.startswith("<"):
                    title = txt.splitlines()[0][:120]
                md.append(f"\n---\n### USER [{ts}]\n\n{txt}\n")
            elif pt == "message" and role == "assistant":
                c = pl.get("content") or []
                txt = "\n".join(
                    x.get("text", "") for x in c if isinstance(x, dict) and x.get("text")
                ).strip()
                if txt:
                    md.append(f"\n**ASSISTANT [{ts}]**\n\n{txt}\n")
            elif pt in ("function_call", "custom_tool_call"):
                tool_calls += 1
                name = pl.get("name", pt)
                args = pl.get("arguments") or pl.get("input") or ""
                md.append(f"\n`{name}` [{ts}]\n```\n{clip(args, 1500)}\n```\n")
            elif pt in ("function_call_output", "custom_tool_call_output"):
                out = pl.get("output") or ""
                md.append(
                    f"<details><summary>tool result</summary>\n\n```\n{clip(out, 2500)}\n```\n</details>\n"
                )
            elif pt == "reasoning":
                summ = pl.get("summary") or []
                stxt = "\n".join(
                    x.get("text", "") for x in summ if isinstance(x, dict) and x.get("text")
                ).strip()
                if stxt:
                    md.append(
                        f"<details><summary>reasoning summary</summary>\n\n{clip(stxt, 1200)}\n</details>\n"
                    )

        models_md = ", ".join(f"`{k}` ×{v}" for k, v in models.most_common()) or "unknown"
        header = (
            f"# Codex session `{sid}`\n\n"
            f"- Start: `{first_ts}`\n"
            f"- End: `{last_ts}`\n"
            f"- Directory: `{cwd}`\n"
            f"- Models (turn contexts): {models_md}\n"
            f"- Records: {len(redacted_lines)}; user prompts: {user_prompts}; tool calls: {tool_calls}\n"
            f"- Secrets and personal identifiers redacted as `[REDACTED:…]`. Tool results clipped to 2,500 chars; full records in `session.jsonl`.\n"
        )
        (folder / "transcript.md").write_text(
            redactor.redact(header + "".join(md)), encoding="utf-8"
        )

        index.append(
            {
                "harness": "codex",
                "session": sid,
                "folder": folder_name,
                "title": redactor.redact(title),
                "directory": cwd,
                "start": first_ts,
                "end": last_ts,
                "models": dict(models),
                "records": len(redacted_lines),
                "user_prompts": user_prompts,
                "tool_calls": tool_calls,
            }
        )

    index.sort(key=lambda x: x["start"])
    (out_dir / "index.json").write_text(json.dumps(index, indent=2) + "\n", encoding="utf-8")
    return index


# ---------------------------------------------------------------------------
# 4. Antigravity CLI exporter (/root/.gemini/antigravity-cli)
# ---------------------------------------------------------------------------


def _decode_pb_strings(buf: bytes, depth: int = 0) -> list[str]:
    """Extract clean UTF-8 strings from protobuf wire-format blobs without requiring .proto."""
    if not buf or depth > 6:
        return []
    i, n = 0, len(buf)
    out: list[str] = []
    while i < n:
        shift = 0
        key = 0
        while i < n:
            b = buf[i]
            i += 1
            key |= (b & 0x7F) << shift
            if not (b & 0x80):
                break
            shift += 7
            if shift > 63:
                return out
        wtype = key & 7
        if wtype == 0:
            while i < n:
                b = buf[i]
                i += 1
                if not (b & 0x80):
                    break
        elif wtype == 1:
            i += 8
        elif wtype == 5:
            i += 4
        elif wtype == 2:
            shift = 0
            ln = 0
            while i < n:
                b = buf[i]
                i += 1
                ln |= (b & 0x7F) << shift
                if not (b & 0x80):
                    break
                shift += 7
                if shift > 35:
                    return out
            if ln < 0 or i + ln > n:
                break
            chunk = buf[i : i + ln]
            i += ln
            # Prefer clean printable UTF-8 text; otherwise recurse as nested protobuf message
            is_clean_text = False
            try:
                s = chunk.decode("utf-8")
                bad_ctrl = sum(1 for ch in s if ord(ch) < 32 and ch not in "\n\r\t")
                if bad_ctrl == 0 and len(s.strip()) >= 2:
                    out.append(s)
                    is_clean_text = True
            except Exception:
                pass
            if not is_clean_text:
                out.extend(_decode_pb_strings(chunk, depth + 1))
        else:
            break
    return out


def export_antigravity(redactor: Redactor) -> list[dict[str, Any]]:
    out_dir = OUT_ROOT / "antigravity"
    out_dir.mkdir(parents=True, exist_ok=True)
    sum_db = ANTIGRAVITY_CLI_ROOT / "conversation_summaries.db"
    if not sum_db.exists():
        return []

    con = sqlite3.connect(f"file:{sum_db}?mode=ro", uri=True, timeout=15)
    rows = con.execute(
        """
        SELECT conversation_id, title, step_count, last_modified_time, workspace_uris
        FROM conversation_summaries
        ORDER BY last_modified_time ASC
        """
    ).fetchall()
    con.close()

    # Load history.jsonl for exact user prompt timestamps
    hist_by_cid: dict[str, list[dict[str, Any]]] = collections.defaultdict(list)
    hist_p = ANTIGRAVITY_CLI_ROOT / "history.jsonl"
    if hist_p.exists():
        for line in hist_p.read_text(errors="ignore").splitlines():
            try:
                h = json.loads(line)
                cid = h.get("conversationId")
                if cid:
                    hist_by_cid[cid].append(h)
            except Exception:
                pass

    step_type_names = {14: "user_input", 15: "assistant_turn", 101: "checkpoint", 132: "tool_call"}
    uuid_rx = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")

    index: list[dict[str, Any]] = []
    for cid, title, step_count, last_mod, ws_uris in rows:
        try:
            uris = json.loads(ws_uris) if ws_uris else []
        except Exception:
            uris = [ws_uris or ""]
        if not any(is_solbax_dir(u) for u in uris):
            continue

        conv_db = ANTIGRAVITY_CLI_ROOT / "conversations" / f"{cid}.db"
        if not conv_db.exists():
            continue

        c2 = sqlite3.connect(f"file:{conv_db}?mode=ro", uri=True, timeout=15)
        steps = c2.execute(
            "SELECT idx, step_type, status, step_payload, metadata FROM steps ORDER BY idx ASC"
        ).fetchall()
        models_found: set[str] = set()
        for (blob,) in c2.execute("SELECT data FROM gen_metadata").fetchall():
            if not blob:
                continue
            for m in re.findall(rb"(?:gemini-[0-9a-zA-Z._\-]+)", blob):
                s = m.decode("utf-8", "ignore")
                if not s.startswith("gemini/"):
                    models_found.add(s)
        c2.close()

        hist = sorted(hist_by_cid.get(cid, []), key=lambda x: x.get("timestamp", 0))
        start_iso = ms_to_iso(hist[0]["timestamp"]) if hist else str(last_mod)[:19] + "Z"
        end_iso = str(last_mod).replace(" ", "T").replace("+00:00", "Z")
        folder_name = f"{start_iso[:10]}_{cid[:8]}"
        folder = out_dir / folder_name
        folder.mkdir(parents=True, exist_ok=True)

        meta_rec = {
            "record_type": "session_meta",
            "harness": "antigravity-cli",
            "session_id": cid,
            "title": title,
            "workspace_uris": uris,
            "start": start_iso,
            "end": end_iso,
            "models_observed": sorted(models_found),
            "step_count": len(steps),
            "history_entries": hist,
        }

        md: list[str] = []
        user_prompts = 0
        tool_calls = 0
        records: list[dict[str, Any]] = [meta_rec]

        for idx, stype, status, payload, meta in steps:
            sname = step_type_names.get(stype, f"step_{stype}")
            raw_strs = _decode_pb_strings(payload) if payload else []
            # Filter out bare UUIDs / short hex hashes
            clean_strs: list[str] = []
            seen_s: set[str] = set()
            for s in raw_strs:
                st = s.strip()
                if (
                    len(st) < 3
                    or uuid_rx.match(st)
                    or re.fullmatch(r"[0-9a-f]{24,64}", st)
                    or st in seen_s
                ):
                    continue
                seen_s.add(st)
                clean_strs.append(st)

            rec = {
                "record_type": "step",
                "idx": idx,
                "step_type": stype,
                "step_name": sname,
                "status": status,
                "strings": clean_strs,
            }
            records.append(rec)

            if sname == "user_input":
                user_prompts += 1
                # Longest string in user_input step is typically the user prompt
                prompt_cand = [s for s in clean_strs if not s.startswith(("file://", "/root/"))]
                body = max(prompt_cand, key=len) if prompt_cand else "\n".join(clean_strs[:3])
                md.append(f"\n---\n### USER [step {idx}]\n\n{body}\n")
            elif sname == "assistant_turn":
                # Keep substantive text blocks (exclude tiny ids/tokens)
                text_blocks = [
                    s for s in clean_strs if len(s) >= 25 and not s.startswith(("LYA", "Ev4", "call_"))
                ]
                if text_blocks:
                    md.append(
                        f"\n**ASSISTANT [step {idx}]**\n\n"
                        + "\n\n".join(clip(b, 2500) for b in text_blocks[:4])
                        + "\n"
                    )
            elif sname == "tool_call":
                tool_calls += 1
                md.append(
                    f"\n`tool_call` [step {idx}]\n```\n{clip(' | '.join(clean_strs[:5]), 1500)}\n```\n"
                )

        with open(folder / "session.jsonl", "w", encoding="utf-8") as f:
            for rec in records:
                f.write(json.dumps(redactor.redact_obj(rec), ensure_ascii=False) + "\n")

        header = (
            f"# Antigravity CLI session `{cid}`\n\n"
            f"- Title: {title}\n"
            f"- Workspaces: `{uris}`\n"
            f"- Start: `{start_iso}`\n"
            f"- End: `{end_iso}`\n"
            f"- Models observed in generation metadata: {', '.join(f'`{m}`' for m in sorted(models_found))}\n"
            f"- Steps: {len(steps)}; user inputs: {user_prompts}; tool calls: {tool_calls}\n"
            f"- Decoded from protobuf conversation SQLite store (`{cid}.db`); secrets and personal identifiers redacted as `[REDACTED:…]`.\n"
        )
        (folder / "transcript.md").write_text(
            redactor.redact(header + "".join(md)), encoding="utf-8"
        )

        index.append(
            {
                "harness": "antigravity",
                "session": cid,
                "folder": folder_name,
                "title": title,
                "directory": uris[0].replace("file://", "") if uris else "",
                "start": start_iso,
                "end": end_iso,
                "models": sorted(models_found),
                "records": len(records),
                "user_prompts": user_prompts,
                "tool_calls": tool_calls,
            }
        )

    (out_dir / "index.json").write_text(json.dumps(index, indent=2) + "\n", encoding="utf-8")
    return index


# ---------------------------------------------------------------------------
# 5. Claude Code exporter (refreshes claude-code/ with full S6 + unified redactor)
# ---------------------------------------------------------------------------


def _render_claude_md(lines: list[dict[str, Any]]) -> str:
    md: list[str] = []
    for d in lines:
        t = d.get("type")
        ts = (d.get("timestamp") or "")[:19].replace("T", " ")
        msg = d.get("message") or {}
        c = msg.get("content")
        if t == "user":
            if isinstance(c, str):
                if c.startswith("<") and not c.startswith("<pasted"):
                    if "<command-name>" in c:
                        md.append(f"\n**[{ts}] command:** {clip(c, 300)}\n")
                    continue
                md.append(f"\n---\n### USER [{ts}]\n\n{c}\n")
            elif isinstance(c, list):
                for b in c:
                    if not isinstance(b, dict):
                        continue
                    if b.get("type") == "tool_result":
                        r = b.get("content")
                        if isinstance(r, list):
                            r = "\n".join(x.get("text", "") for x in r if isinstance(x, dict))
                        md.append(
                            f"<details><summary>tool result</summary>\n\n```\n{clip(r or '', 2500)}\n```\n</details>\n"
                        )
                    elif b.get("type") == "text" and not (b.get("text") or "").startswith("<"):
                        md.append(f"\n---\n### USER [{ts}]\n\n{b['text']}\n")
        elif t == "assistant" and isinstance(c, list):
            for b in c:
                if not isinstance(b, dict):
                    continue
                if b.get("type") == "text" and (b.get("text") or "").strip():
                    md.append(f"\n**ASSISTANT [{ts}]**\n\n{b['text']}\n")
                elif b.get("type") == "tool_use":
                    inp = b.get("input") or {}
                    desc = inp.get("description") or ""
                    body = (
                        inp.get("command")
                        or inp.get("prompt")
                        or inp.get("file_path")
                        or json.dumps(inp, ensure_ascii=False)
                    )
                    md.append(
                        f"\n`{b.get('name', 'tool')}` — {desc}\n```\n{clip(body, 1500)}\n```\n"
                    )
        elif t == "summary":
            md.append(f"\n> **Compaction summary:** {clip(d.get('summary', ''), 500)}\n")
    return "".join(md)


def export_claude(redactor: Redactor) -> list[dict[str, Any]]:
    out_dir = OUT_ROOT / "claude-code"
    out_dir.mkdir(parents=True, exist_ok=True)
    if not CLAUDE_SRC.exists():
        return []

    index: list[dict[str, Any]] = []
    for fpath in sorted(CLAUDE_SRC.glob("*.jsonl")):
        sid = fpath.stem
        raw = [redactor.redact(line) for line in fpath.open(errors="ignore")]
        parsed: list[dict[str, Any]] = []
        models: collections.Counter[str] = collections.Counter()
        for line in raw:
            try:
                obj = json.loads(line)
                parsed.append(obj)
                m = (obj.get("message") or {}).get("model")
                if m and m != "<synthetic>":
                    models[m] += 1
            except Exception:
                pass
        ts = sorted(d["timestamp"] for d in parsed if d.get("timestamp"))
        if not ts:
            continue
        folder_name = f"{ts[0][:10]}_{sid[:8]}"
        folder = out_dir / folder_name
        folder.mkdir(parents=True, exist_ok=True)
        (folder / "session.jsonl").write_text("".join(raw), encoding="utf-8")

        subs = sorted(glob.glob(str(CLAUDE_SRC / sid / "subagents" / "*.jsonl")))
        sub_md = ""
        if subs:
            (folder / "subagents").mkdir(exist_ok=True)
            for s in subs:
                sraw = [redactor.redact(line) for line in open(s, errors="ignore")]
                (folder / "subagents" / os.path.basename(s)).write_text(
                    "".join(sraw), encoding="utf-8"
                )
                sp = []
                for line in sraw:
                    try:
                        sp.append(json.loads(line))
                    except Exception:
                        pass
                sub_md += f"\n\n## Subagent {os.path.basename(s)[:-6]}\n" + _render_claude_md(sp)

        users = sum(
            1
            for d in parsed
            if d.get("type") == "user"
            and isinstance((d.get("message") or {}).get("content"), str)
            and not d["message"]["content"].startswith("<")
        )
        head = (
            f"# Claude Code session `{sid}`\n\n"
            f"- Start: `{ts[0]}`\n"
            f"- End: `{ts[-1]}`\n"
            f"- Models: {', '.join(f'`{k}` ×{v}' for k, v in models.most_common()) or 'none'}\n"
            f"- Records: {len(parsed)}; user prompts: {users}; subagents: {len(subs)}\n"
            f"- Secrets and personal identifiers redacted as `[REDACTED:…]`. Tool results clipped to 2,500 chars; full records in `session.jsonl`.\n"
        )
        (folder / "transcript.md").write_text(
            redactor.redact(head + _render_claude_md(parsed) + sub_md), encoding="utf-8"
        )
        index.append(
            {
                "harness": "claude-code",
                "session": sid,
                "folder": folder_name,
                "start": ts[0],
                "end": ts[-1],
                "models": dict(models),
                "records": len(parsed),
                "user_prompts": users,
                "subagents": len(subs),
            }
        )

    if CLAUDE_JOB_TIMELINE.exists():
        (out_dir / "job_01327c68_timeline.jsonl").write_text(
            "".join(redactor.redact(l) for l in CLAUDE_JOB_TIMELINE.open(errors="ignore")),
            encoding="utf-8",
        )

    index.sort(key=lambda x: x["start"])
    (out_dir / "index.json").write_text(json.dumps(index, indent=2) + "\n", encoding="utf-8")
    return index


# ---------------------------------------------------------------------------
# Verification: JSONL parsing + zero-leak audit
# ---------------------------------------------------------------------------


def verify_exports(redactor: Redactor) -> dict[str, Any]:
    jsonl_files = 0
    jsonl_lines = 0
    parse_errors = 0
    leaks: list[dict[str, Any]] = []

    for root, _, files in os.walk(OUT_ROOT):
        for fn in files:
            p = Path(root) / fn
            txt = p.read_text(errors="ignore")
            rel = str(p.relative_to(OUT_ROOT))
            if fn.endswith(".jsonl"):
                jsonl_files += 1
                for idx, line in enumerate(txt.splitlines(), 1):
                    if not line.strip():
                        continue
                    jsonl_lines += 1
                    try:
                        json.loads(line)
                    except Exception:
                        parse_errors += 1
            for val, label in redactor.sorted_literals:
                if val in txt:
                    leaks.append({"file": rel, "kind": f"literal:{label}"})
            for rx, label in redactor.patterns:
                if rx.search(txt):
                    # Ignore lines where the match is already inside [REDACTED:...]
                    cleaned = re.sub(r"\[REDACTED:[A-Z0-9_]+\]", "", txt)
                    if rx.search(cleaned):
                        leaks.append({"file": rel, "kind": f"pattern:{label}"})

    return {
        "jsonl_files": jsonl_files,
        "jsonl_lines": jsonl_lines,
        "json_parse_errors": parse_errors,
        "residual_leaks": leaks,
    }


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument(
        "--harnesses",
        default="opencode,vibe,codex,antigravity,claude-code",
        help="Comma-separated list of harnesses to export",
    )
    args = ap.parse_args()
    selected = {h.strip() for h in args.harnesses.split(",") if h.strip()}

    redactor = Redactor()
    OUT_ROOT.mkdir(parents=True, exist_ok=True)

    exporters = {
        "opencode": export_opencode,
        "vibe": export_vibe,
        "codex": export_codex,
        "antigravity": export_antigravity,
        "claude-code": export_claude,
    }

    by_harness: dict[str, list[dict[str, Any]]] = {}
    for name in ("opencode", "vibe", "codex", "antigravity", "claude-code"):
        if name in selected:
            by_harness[name] = exporters[name](redactor)
        else:
            idx_p = OUT_ROOT / name / "index.json"
            if idx_p.exists():
                by_harness[name] = json.loads(idx_p.read_text())

    # Compute per-harness disk sizes
    sizes_mb: dict[str, float] = {}
    for name in by_harness:
        d = OUT_ROOT / name
        if d.exists():
            total_b = sum(
                os.path.getsize(os.path.join(dp, fn))
                for dp, _, fns in os.walk(d)
                for fn in fns
            )
            sizes_mb[name] = round(total_b / (1024 * 1024), 2)

    verify = verify_exports(redactor)

    master = {
        "exported_at_utc": datetime.datetime.now(datetime.timezone.utc).strftime(
            "%Y-%m-%dT%H:%M:%SZ"
        ),
        "project": "SolBaxBench",
        "harnesses": {
            name: {
                "sessions": len(items),
                "size_mb": sizes_mb.get(name, 0.0),
                "index_file": f"{name}/index.json",
                "entries": items,
            }
            for name, items in by_harness.items()
        },
        "summary": {
            "total_harnesses": len(by_harness),
            "total_sessions": sum(len(v) for v in by_harness.values()),
            "total_size_mb": round(sum(sizes_mb.values()), 2),
            "secret_values_checked": len(redactor.literals),
            "redactions_by_kind": dict(redactor.counts),
            "verification": verify,
        },
    }
    (OUT_ROOT / "index.json").write_text(json.dumps(master, indent=2) + "\n", encoding="utf-8")

    print(json.dumps(master["summary"], indent=2))
    for name, items in by_harness.items():
        print(f"  {name:<12}: {len(items):2d} sessions, {sizes_mb.get(name, 0.0):6.2f} MB")
    if verify["json_parse_errors"] or verify["residual_leaks"]:
        raise SystemExit(
            f"VERIFICATION FAILED: parse_errors={verify['json_parse_errors']}, leaks={verify['residual_leaks'][:10]}"
        )


if __name__ == "__main__":
    main()
