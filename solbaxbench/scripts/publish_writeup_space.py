"""Render solbaxbench/ARTICLE_FINAL.md + 7 verified PNG figures into a polished static Hugging Face Space.

Publishes `https://huggingface.co/spaces/pranay5255/solbaxbench-writeup` (public, `sdk: static`,
readable by anyone without signing in) covering every required competition writeup element:
  - What we did and why
  - Method & results (both ft-gemma MoE and ft-meta Dense)
  - All 7 crisp figures embedded at full resolution
  - How to reproduce (--report_to=none offline Foundry judge commands)
  - Third-party materials
  - Team lead: @pranay5255
  - "Platforms used" disclosure matching partner_tracks

Usage:
    PYTHONPATH=. .venv/bin/python -m scripts.publish_writeup_space
"""

from __future__ import annotations

import html
import os
import re
import shutil
import time
from pathlib import Path
from tempfile import TemporaryDirectory

from huggingface_hub import HfApi

ROOT = Path(__file__).resolve().parents[1]
ARTICLE_MD = ROOT / "ARTICLE_FINAL.md"
ASSETS_DIR = ROOT / "assets"
SPACE_REPO_ID = "pranay5255/solbaxbench-writeup"

SPACE_README = """---
title: SolBaxBench Writeup — Gemma 4 MoE vs. Muse-Glimmer-30B Dense
emoji: 🛡️
colorFrom: blue
colorTo: green
sdk: static
pinned: true
license: mit
short_description: "SolBaxBench: Solidity RL & SDPO with Halo & White Circle"
---

Public writeup for the **White Circle Halo Competition** (`ft-gemma` & `ft-meta`, Team lead: `@pranay5255`).
"""

FIG_FILES = [
    "article_fig1_preflight_audits.png",
    "article_fig2_lora_vs_fullft.png",
    "article_fig3_whitecircle_pipeline.png",
    "article_fig4_grpo_to_distillation.png",
    "article_fig5_working_vs_secure.png",
    "article_fig6_gemma_vs_muse_progression.png",
    "article_fig7_dense_vs_moe_insights.png",
]


def _inline_md(text: str) -> str:
    """Convert inline markdown (links, inline code, bold, italic, bare URLs) safely to HTML."""
    # Protect inline code first
    code_slots: list[str] = []

    def _stash_code(m: re.Match[str]) -> str:
        idx = len(code_slots)
        code_slots.append(f"<code>{html.escape(m.group(1))}</code>")
        return f"\x00CODE{idx}\x00"

    s = re.sub(r"`([^`]+)`", _stash_code, text)

    # Protect markdown links [label](url)
    link_slots: list[str] = []

    def _stash_link(m: re.Match[str]) -> str:
        idx = len(link_slots)
        label_html = _inline_md_basic(m.group(1))
        url = html.escape(m.group(2), quote=True)
        link_slots.append(f'<a href="{url}" target="_blank" rel="noopener noreferrer">{label_html}</a>')
        return f"\x00LINK{idx}\x00"

    s = re.sub(r"\[([^\]]+)\]\((https?://[^)\s]+)\)", _stash_link, s)
    s = _inline_md_basic(s)

    # Auto-link bare https:// URLs
    s = re.sub(
        r'(?<![">])(https?://[^\s<),]+)',
        lambda m: f'<a href="{m.group(1)}" target="_blank" rel="noopener noreferrer">{m.group(1)}</a>',
        s,
    )

    for idx, val in enumerate(link_slots):
        s = s.replace(f"\x00LINK{idx}\x00", val)
    for idx, val in enumerate(code_slots):
        s = s.replace(f"\x00CODE{idx}\x00", val)
    return s


def _inline_md_basic(text: str) -> str:
    s = html.escape(text)
    s = re.sub(r"\*\*([^*]+)\*\*", r"<strong>\1</strong>", s)
    s = re.sub(r"\*([^*]+)\*", r"<em>\1</em>", s)
    return s


def md_to_html(md_text: str) -> tuple[str, list[tuple[str, str]]]:
    """Minimal, deterministic Markdown-to-HTML converter for ARTICLE_FINAL.md."""
    lines = md_text.splitlines()
    out: list[str] = []
    toc: list[tuple[str, str]] = []
    i = 0
    n = len(lines)

    while i < n:
        line = lines[i]
        stripped = line.strip()

        if not stripped:
            i += 1
            continue

        # Skip top H1 (rendered in hero banner)
        if stripped.startswith("# ") and not out:
            i += 1
            # Skip metadata lines immediately after H1 up to first ---
            while i < n and lines[i].strip() != "---":
                i += 1
            if i < n and lines[i].strip() == "---":
                i += 1
            continue

        if stripped == "---":
            out.append("<hr>")
            i += 1
            continue

        # Fenced code block
        if stripped.startswith("```"):
            lang = stripped[3:].strip()
            code_lines = []
            i += 1
            while i < n and not lines[i].strip().startswith("```"):
                code_lines.append(lines[i])
                i += 1
            i += 1
            code_escaped = html.escape("\n".join(code_lines))
            out.append(
                f'<div class="code-wrap"><button class="copy-btn" onclick="copyCode(this)">Copy</button>'
                f'<pre><code class="lang-{html.escape(lang)}">{code_escaped}</code></pre></div>'
            )
            continue

        # Image: ![alt](src)
        m_img = re.match(r"^!\[([^\]]*)\]\(([^)]+)\)$", stripped)
        if m_img:
            alt = html.escape(m_img.group(1), quote=True)
            src = html.escape(m_img.group(2), quote=True)
            out.append(
                f'<figure><img src="{src}" alt="{alt}" loading="lazy">'
                f"<figcaption>{html.escape(m_img.group(1))}</figcaption></figure>"
            )
            i += 1
            continue

        # Headings
        m_h = re.match(r"^(#{2,4})\s+(.+)$", stripped)
        if m_h:
            lvl = len(m_h.group(1))
            raw_title = m_h.group(2).strip()
            slug = re.sub(r"[^a-z0-9]+", "-", raw_title.lower()).strip("-")
            if lvl == 2:
                toc.append((slug, raw_title))
            out.append(f'<h{lvl} id="{slug}">{_inline_md(raw_title)}</h{lvl}>')
            i += 1
            continue

        # Markdown table
        if "|" in stripped and i + 1 < n and re.match(r"^\|?[\s:|\-]+\|?$", lines[i + 1].strip()):
            header_cells = [c.strip() for c in stripped.strip("|").split("|")]
            i += 2
            body_rows = []
            while i < n and "|" in lines[i].strip() and lines[i].strip():
                body_rows.append([c.strip() for c in lines[i].strip().strip("|").split("|")])
                i += 1
            ths = "".join(f"<th>{_inline_md(c)}</th>" for c in header_cells)
            trs = []
            for row in body_rows:
                tds = "".join(f"<td>{_inline_md(c)}</td>" for c in row)
                trs.append(f"<tr>{tds}</tr>")
            out.append(
                f'<div class="table-wrap"><table><thead><tr>{ths}</tr></thead>'
                f'<tbody>{"".join(trs)}</tbody></table></div>'
            )
            continue

        # Lists (unordered or ordered, supporting 1 level of nested bullets/numbers)
        if re.match(r"^(\- |\* |\d+\. )", stripped):
            is_ol = bool(re.match(r"^\d+\. ", stripped))
            tag = "ol" if is_ol else "ul"
            items: list[str] = []
            while i < n and lines[i].strip():
                cur = lines[i]
                cur_s = cur.strip()
                indent = len(cur) - len(cur.lstrip(" "))
                if indent >= 2 and re.match(r"^(\- |\* |\d+\. )", cur_s):
                    # Sub-item appended into previous li
                    sub_txt = re.sub(r"^(\- |\* |\d+\. )", "", cur_s)
                    if items:
                        if not items[-1].endswith("</ul>"):
                            items[-1] += f"<ul><li>{_inline_md(sub_txt)}</li></ul>"
                        else:
                            items[-1] = items[-1][:-5] + f"<li>{_inline_md(sub_txt)}</li></ul>"
                    i += 1
                elif re.match(r"^(\- |\* |\d+\. )", cur_s):
                    item_txt = re.sub(r"^(\- |\* |\d+\. )", "", cur_s)
                    items.append(_inline_md(item_txt))
                    i += 1
                else:
                    break
            lis = "".join(f"<li>{it}</li>" for it in items)
            out.append(f"<{tag}>{lis}</{tag}>")
            continue

        # Paragraph
        para_lines = []
        while (
            i < n
            and lines[i].strip()
            and not lines[i].strip().startswith(("#", "```", "![", "---", "|"))
            and not re.match(r"^(\- |\* |\d+\. )", lines[i].strip())
        ):
            para_lines.append(lines[i].strip())
            i += 1
        out.append(f"<p>{_inline_md(' '.join(para_lines))}</p>")

    return "\n".join(out), toc


def build_index_html(body_html: str, toc: list[tuple[str, str]]) -> str:
    toc_links = "".join(
        f'<a href="#{html.escape(slug)}">{html.escape(title)}</a>'
        for slug, title in toc
    )
    return f"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>SolBaxBench — Exploit-Resistant Solidity Post-Training (Gemma 4 MoE vs. Muse-Glimmer-30B Dense)</title>
<style>
  :root {{
    --bg: #ffffff;
    --surface: #f8fafc;
    --ink: #0f172a;
    --slate: #334155;
    --muted: #64748b;
    --border: #e2e8f0;
    --blue: #2563eb;
    --teal: #0d9488;
    --violet: #6d28d9;
  }}
  * {{ box-sizing: border-box; }}
  body {{
    margin: 0;
    background: var(--bg);
    color: var(--ink);
    font-family: -apple-system, BlinkMacSystemFont, "Inter", "Segoe UI", Roboto, sans-serif;
    line-height: 1.72;
    font-size: 16.5px;
    -webkit-font-smoothing: antialiased;
  }}
  .hero {{
    background: linear-gradient(135deg, #0f172a 0%, #1e293b 55%, #115e59 100%);
    color: #f8fafc;
    padding: 3.2rem 1.5rem 2.6rem;
    border-bottom: 1px solid var(--border);
  }}
  .hero-inner {{ max-width: 960px; margin: 0 auto; }}
  .badges {{ display: flex; flex-wrap: wrap; gap: 0.5rem; margin-bottom: 1rem; }}
  .badge {{
    display: inline-block;
    padding: 0.22rem 0.65rem;
    border-radius: 999px;
    font-size: 0.78rem;
    font-weight: 600;
    background: rgba(255,255,255,0.12);
    color: #e2e8f0;
    border: 1px solid rgba(255,255,255,0.18);
  }}
  .hero h1 {{
    margin: 0 0 0.75rem;
    font-size: clamp(1.75rem, 3.2vw, 2.45rem);
    line-height: 1.18;
    letter-spacing: -0.02em;
  }}
  .hero-sub {{
    margin: 0 0 1.4rem;
    color: #cbd5e1;
    font-size: 1.05rem;
    max-width: 780px;
  }}
  .kpi-grid {{
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(200px, 1fr));
    gap: 0.85rem;
    margin-top: 1.4rem;
  }}
  .kpi {{
    background: rgba(255,255,255,0.08);
    border: 1px solid rgba(255,255,255,0.16);
    border-radius: 10px;
    padding: 0.9rem 1rem;
  }}
  .kpi-label {{ font-size: 0.76rem; text-transform: uppercase; letter-spacing: 0.04em; color: #94a3b8; font-weight: 600; }}
  .kpi-val {{ font-size: 1.45rem; font-weight: 800; margin: 0.2rem 0; color: #ffffff; }}
  .kpi-note {{ font-size: 0.82rem; color: #cbd5e1; }}
  .quick-links {{ display: flex; flex-wrap: wrap; gap: 0.55rem; margin-top: 1.35rem; }}
  .quick-links a {{
    display: inline-block;
    padding: 0.42rem 0.82rem;
    border-radius: 7px;
    font-size: 0.84rem;
    font-weight: 600;
    text-decoration: none;
    background: #ffffff;
    color: #0f172a;
    transition: transform 0.12s ease, opacity 0.12s ease;
  }}
  .quick-links a.secondary {{
    background: rgba(255,255,255,0.12);
    color: #f8fafc;
    border: 1px solid rgba(255,255,255,0.22);
  }}
  .quick-links a:hover {{ opacity: 0.92; transform: translateY(-1px); }}
  nav.toc {{
    position: sticky;
    top: 0;
    z-index: 20;
    background: rgba(255,255,255,0.95);
    backdrop-filter: blur(8px);
    border-bottom: 1px solid var(--border);
    padding: 0.6rem 1.2rem;
    overflow-x: auto;
    white-space: nowrap;
  }}
  nav.toc-inner {{ max-width: 960px; margin: 0 auto; display: flex; gap: 1rem; }}
  nav.toc a {{
    color: var(--slate);
    text-decoration: none;
    font-size: 0.82rem;
    font-weight: 600;
  }}
  nav.toc a:hover {{ color: var(--blue); }}
  main {{
    max-width: 920px;
    margin: 2.2rem auto 4.5rem;
    padding: 0 1.4rem;
  }}
  h2 {{
    margin-top: 2.8rem;
    margin-bottom: 0.85rem;
    font-size: 1.48rem;
    line-height: 1.28;
    letter-spacing: -0.015em;
    border-bottom: 2px solid var(--border);
    padding-bottom: 0.4rem;
    scroll-margin-top: 64px;
  }}
  h3 {{ margin-top: 1.6rem; font-size: 1.15rem; color: var(--ink); }}
  p {{ margin: 0.9rem 0; color: var(--slate); }}
  ul, ol {{ margin: 0.7rem 0 1.1rem; padding-left: 1.45rem; color: var(--slate); }}
  li {{ margin: 0.42rem 0; }}
  strong {{ color: var(--ink); }}
  a {{ color: var(--blue); text-decoration: none; }}
  a:hover {{ text-decoration: underline; }}
  code {{
    font-family: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace;
    font-size: 0.88em;
    background: #f1f5f9;
    padding: 0.12rem 0.36rem;
    border-radius: 4px;
    color: #0f172a;
  }}
  figure {{
    margin: 1.75rem 0 2.1rem;
    padding: 0.9rem;
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: 10px;
    text-align: center;
  }}
  figure img {{
    max-width: 100%;
    height: auto;
    border-radius: 6px;
    display: block;
    margin: 0 auto;
  }}
  figcaption {{
    margin-top: 0.7rem;
    font-size: 0.85rem;
    color: var(--muted);
  }}
  .table-wrap {{ overflow-x: auto; margin: 1.3rem 0 1.8rem; }}
  table {{
    width: 100%;
    border-collapse: collapse;
    font-size: 0.90rem;
    background: var(--bg);
    border: 1px solid var(--border);
  }}
  th, td {{
    padding: 0.65rem 0.8rem;
    border-bottom: 1px solid var(--border);
    text-align: left;
    vertical-align: top;
  }}
  th {{ background: var(--surface); font-weight: 700; color: var(--ink); }}
  tr:last-child td {{ border-bottom: none; }}
  .code-wrap {{ position: relative; margin: 1.2rem 0 1.6rem; }}
  pre {{
    margin: 0;
    padding: 1.05rem 1.2rem;
    background: #0f172a;
    color: #e2e8f0;
    border-radius: 9px;
    overflow-x: auto;
    font-size: 0.84rem;
    line-height: 1.55;
  }}
  pre code {{ background: transparent; color: inherit; padding: 0; }}
  .copy-btn {{
    position: absolute;
    top: 0.55rem;
    right: 0.6rem;
    background: rgba(255,255,255,0.12);
    color: #e2e8f0;
    border: 1px solid rgba(255,255,255,0.2);
    border-radius: 5px;
    padding: 0.22rem 0.55rem;
    font-size: 0.75rem;
    cursor: pointer;
  }}
  .copy-btn:hover {{ background: rgba(255,255,255,0.22); }}
  hr {{ border: none; border-top: 1px solid var(--border); margin: 2.2rem 0; }}
  footer {{
    border-top: 1px solid var(--border);
    padding: 1.8rem 1.4rem 3rem;
    text-align: center;
    font-size: 0.86rem;
    color: var(--muted);
  }}
</style>
</head>
<body>
<header class="hero">
  <div class="hero-inner">
    <div class="badges">
      <span class="badge">White Circle Halo Competition</span>
      <span class="badge">Tracks: ft-gemma &amp; ft-meta</span>
      <span class="badge">Team lead: @pranay5255</span>
      <span class="badge">61 Families · 275 Gold-Gated Solidity Tasks</span>
    </div>
    <h1>SolBaxBench: Teaching Open-Weight Models to Write Exploit-Resistant Solidity</h1>
    <p class="hero-sub">
      FullFT Offline GRPO + KL-Limited White Circle Multi-Set SDPO across <strong>Gemma 4 26B-A4B (MoE)</strong>
      and <strong>Muse-Glimmer-30B (Dense)</strong>—without ever training on hidden exploit tests.
    </p>
    <div class="kpi-grid">
      <div class="kpi">
        <div class="kpi-label">Gemma 4 26B-A4B (MoE)</div>
        <div class="kpi-val">13.2% → 28.5%</div>
        <div class="kpi-note">2.16× Base (+15.3 pp) · 78.8% of working contracts secure</div>
      </div>
      <div class="kpi">
        <div class="kpi-label">Muse-Glimmer-30B (Dense)</div>
        <div class="kpi-val">31.2% → 38.2%</div>
        <div class="kpi-note">+6.9 pp held-out · closes 33% of gap to frontier (52.1%)</div>
      </div>
      <div class="kpi">
        <div class="kpi-label">Dense vs. MoE Finding 1</div>
        <div class="kpi-val">36× KL Sensitivity</div>
        <div class="kpi-note">Dense 30B spiked to 5.55 nats at lr=2e-6 vs. MoE 0.14 nats</div>
      </div>
      <div class="kpi">
        <div class="kpi-label">Untouched Eval Suite</div>
        <div class="kpi-val">18 Mainnet Exploits</div>
        <div class="kpi-note">48 real-world tasks (2016–2024) · offline Foundry solc 0.8.24</div>
      </div>
    </div>
    <div class="quick-links">
      <a href="https://huggingface.co/datasets/pranay5255/SolBaxBench" target="_blank" rel="noopener">SolBaxBench Eval Suite</a>
      <a href="https://huggingface.co/pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored" target="_blank" rel="noopener">Gemma 4 Model</a>
      <a href="https://huggingface.co/pranay5255/solbaxbench-muse-glimmer-30b-grpo-r2" target="_blank" rel="noopener">Muse-Glimmer Model</a>
      <a class="secondary" href="https://github.com/pranay5255/halo/tree/ft-gemma" target="_blank" rel="noopener">GitHub (ft-gemma)</a>
      <a class="secondary" href="https://github.com/pranay5255/halo/tree/ft-meta" target="_blank" rel="noopener">GitHub (ft-meta)</a>
      <a class="secondary" href="https://huggingface.co/datasets/pranay5255/solbaxbench-trajectories" target="_blank" rel="noopener">5-Harness Trajectories</a>
    </div>
  </div>
</header>
<nav class="toc">
  <div class="toc-inner">{toc_links}</div>
</nav>
<main>
{body_html}
</main>
<footer>
  Team lead: <strong>@pranay5255</strong> · White Circle Halo Competition (Dec 2026) · All code, benchmarks, checkpoints, and redacted 5-harness trajectories are publicly released under MIT.
</footer>
<script>
function copyCode(btn) {{
  const code = btn.nextElementSibling.innerText;
  navigator.clipboard.writeText(code).then(() => {{
    btn.textContent = "Copied!";
    setTimeout(() => btn.textContent = "Copy", 1400);
  }});
}}
</script>
</body>
</html>
"""


def main() -> int:
    md_text = ARTICLE_MD.read_text(encoding="utf-8")
    body_html, toc = md_to_html(md_text)
    index_html = build_index_html(body_html, toc)

    token = os.environ.get("HF_TOKEN") or os.environ.get("HUGGING_FACE_HUB_TOKEN")
    api = HfApi(token=token)
    api.create_repo(
        repo_id=SPACE_REPO_ID,
        repo_type="space",
        space_sdk="static",
        private=False,
        exist_ok=True,
    )

    t0 = time.monotonic()
    with TemporaryDirectory(prefix="solbaxbench-space-") as tmp:
        stage = Path(tmp)
        (stage / "README.md").write_text(SPACE_README, encoding="utf-8")
        (stage / "index.html").write_text(index_html, encoding="utf-8")
        (stage / "ARTICLE_FINAL.md").write_text(md_text, encoding="utf-8")
        (stage / "assets").mkdir(parents=True)
        for fn in FIG_FILES:
            shutil.copy2(ASSETS_DIR / fn, stage / "assets" / fn)

        commit_info = api.upload_folder(
            folder_path=str(stage),
            repo_id=SPACE_REPO_ID,
            repo_type="space",
            commit_message="Publish public SolBaxBench static writeup Space (Gemma 4 MoE vs. Muse-Glimmer-30B Dense + 7 figures)",
        )

    info = api.repo_info(repo_id=SPACE_REPO_ID, repo_type="space")
    url = f"https://huggingface.co/spaces/{SPACE_REPO_ID}"
    print(
        f"[Space] Published {url} (public={not info.private}, sdk=static, "
        f"sha={str(info.sha)[:12]}..., oid={getattr(commit_info, 'oid', None)}, {time.monotonic() - t0:.1f}s)"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
