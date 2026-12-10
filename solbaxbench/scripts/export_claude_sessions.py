"""Redact and export SolBaxBench Claude Code sessions into per-session folders.

Usage: REDACT_TERMS='<username>,<email>' python3 solbaxbench/scripts/export_claude_sessions.py
List the email before the bare username so the full address is replaced first."""
import json, re, os, glob, subprocess, shutil, collections
SRC = '/root/.claude/projects/-root-experiments-erogat-short'
OUT = '/root/experiments/halo-private/trajectories/claude-code'
# --- secret values (never printed) ---
vals = {}
for envf in ['/root/experiments/halo-private/solbaxbench/.env', '/root/.vibe/.env', '/root/experiments/erogat-short/.env']:
    if os.path.exists(envf):
        for l in open(envf):
            m = re.match(r'\s*([A-Z0-9_]+)\s*=\s*(.+)', l)
            if m:
                v = m.group(2).strip().strip('"\'')
                if len(v) >= 12: vals[v] = m.group(1)
for path, name in [('/root/.cache/huggingface/token', 'HF_TOKEN')]:
    v = open(path).read().strip()
    if len(v) >= 12: vals[v] = name
for l in open('/root/.modal.toml'):
    m = re.match(r'\s*(token_id|token_secret)\s*=\s*"([^"]+)"', l)
    if m: vals[m.group(2)] = 'MODAL_' + m.group(1).upper()
try:
    t = subprocess.run(['gh', 'auth', 'token'], capture_output=True, text=True).stdout.strip()
    if len(t) >= 12: vals[t] = 'GH_TOKEN'
except Exception: pass
PATTERNS = [
    (re.compile(r'hf_[A-Za-z0-9]{30,}'), 'HF_TOKEN'),
    (re.compile(r'sk-[A-Za-z0-9_\-]{20,}'), 'API_KEY'),
    (re.compile(r'(?:ghp|gho|ghs|ghu)_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{40,}'), 'GH_TOKEN'),
    (re.compile(r'AKIA[0-9A-Z]{16}'), 'AWS_KEY'),
    (re.compile(r'-----BEGIN [A-Z ]*PRIVATE KEY-----.*?-----END [A-Z ]*PRIVATE KEY-----', re.S), 'PRIVATE_KEY'),
    (re.compile(r'(?:ak|as)-[A-Za-z0-9]{20,}'), 'MODAL_TOKEN'),
]
# Personal identifiers come from the environment so the script itself holds none:
#   REDACT_TERMS='name@example.com,name' python3 export_claude_sessions.py   (email first)
for term in filter(None, (t.strip() for t in os.environ.get('REDACT_TERMS', '').split(','))):
    PATTERNS.append((re.compile(re.escape(term), re.I), 'EMAIL' if '@' in term else 'USER'))
counts = collections.Counter()
def redact(s):
    for v, n in vals.items():
        if v in s:
            counts[n] += s.count(v); s = s.replace(v, f'[REDACTED:{n}]')
    for rx, n in PATTERNS:
        s, k = rx.subn(f'[REDACTED:{n}]', s)
        counts[n] += k
    return s

def clip(s, n):
    s = s if isinstance(s, str) else json.dumps(s, ensure_ascii=False)
    return s if len(s) <= n else s[:n] + f'\n… [{len(s)-n} more chars]'

def render(lines):
    md = []
    for d in lines:
        t = d.get('type'); ts = (d.get('timestamp') or '')[:19].replace('T', ' ')
        msg = d.get('message') or {}
        c = msg.get('content')
        if t == 'user':
            if isinstance(c, str):
                if c.startswith('<') and not c.startswith('<pasted'):
                    if '<command-name>' in c: md.append(f'\n**[{ts}] command:** {clip(c,300)}\n')
                    continue
                md.append(f'\n---\n### USER [{ts}]\n\n{c}\n')
            elif isinstance(c, list):
                for b in c:
                    if b.get('type') == 'tool_result':
                        r = b.get('content')
                        if isinstance(r, list): r = '\n'.join(x.get('text', '') for x in r if isinstance(x, dict))
                        md.append(f'<details><summary>tool result</summary>\n\n```\n{clip(r or "",2500)}\n```\n</details>\n')
                    elif b.get('type') == 'text' and not b['text'].startswith('<'):
                        md.append(f'\n---\n### USER [{ts}]\n\n{b["text"]}\n')
        elif t == 'assistant' and isinstance(c, list):
            for b in c:
                if b.get('type') == 'text' and b['text'].strip():
                    md.append(f'\n**ASSISTANT [{ts}]**\n\n{b["text"]}\n')
                elif b.get('type') == 'tool_use':
                    inp = b.get('input', {})
                    desc = inp.get('description') or ''
                    body = inp.get('command') or inp.get('prompt') or inp.get('file_path') or json.dumps(inp, ensure_ascii=False)
                    md.append(f'\n`{b["name"]}` — {desc}\n```\n{clip(body,1500)}\n```\n')
        elif t == 'summary':
            md.append(f'\n> **Compaction summary:** {clip(d.get("summary",""),500)}\n')
    return ''.join(md)

index = []
for f in sorted(glob.glob(f'{SRC}/*.jsonl')):
    sid = os.path.basename(f)[:-6]
    raw = [redact(l) for l in open(f)]
    parsed = []
    for l in raw:
        try: parsed.append(json.loads(l))
        except Exception: pass
    ts = sorted(d['timestamp'] for d in parsed if d.get('timestamp'))
    if not ts: continue
    folder = f'{OUT}/{ts[0][:10]}_{sid[:8]}'
    os.makedirs(folder, exist_ok=True)
    open(f'{folder}/session.jsonl', 'w').writelines(raw)
    subs = sorted(glob.glob(f'{SRC}/{sid}/subagents/*.jsonl'))
    sub_md = ''
    if subs:
        os.makedirs(f'{folder}/subagents', exist_ok=True)
        for s in subs:
            sraw = [redact(l) for l in open(s)]
            open(f'{folder}/subagents/{os.path.basename(s)}', 'w').writelines(sraw)
            sp = []
            for l in sraw:
                try: sp.append(json.loads(l))
                except Exception: pass
            sub_md += f'\n\n## Subagent {os.path.basename(s)[:-6]}\n' + render(sp)
    users = sum(1 for d in parsed if d.get('type') == 'user' and isinstance((d.get('message') or {}).get('content'), str) and not d['message']['content'].startswith('<'))
    head = f'# Claude Code session {sid}\n\n- Start: {ts[0]}\n- End: {ts[-1]}\n- Records: {len(parsed)}; user prompts: {users}; subagents: {len(subs)}\n- Secrets and personal email redacted as `[REDACTED:…]`. Tool results clipped to 2,500 chars; full records in `session.jsonl`.\n'
    open(f'{folder}/transcript.md', 'w').write(redact(head + render(parsed) + sub_md))
    index.append({'session': sid, 'folder': os.path.basename(folder), 'start': ts[0], 'end': ts[-1], 'records': len(parsed), 'user_prompts': users, 'subagents': len(subs)})
jf = '/root/.claude/jobs/01327c68/timeline.jsonl'
if os.path.exists(jf):
    open(f'{OUT}/job_01327c68_timeline.jsonl', 'w').writelines(redact(l) for l in open(jf))
json.dump(index, open(f'{OUT}/index.json', 'w'), indent=1)
print(json.dumps(index, indent=1)); print('redactions by kind:', dict(counts)); print('secret values loaded:', len(vals))
