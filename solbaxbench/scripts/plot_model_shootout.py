"""Render the four-model Solidity security shootout figures from the graded summary.

Panel A: end-to-end pipeline funnel per model (compile, ABI, functional, secure)
with the RL security headroom called out. Panel B: per-vulnerability-class
``sec_pass@1`` heatmap for all 12 policy classes. A companion figure breaks the
same runs down by failure taxonomy.
"""

import argparse
import json
from pathlib import Path

import matplotlib

matplotlib.use("Agg")

import matplotlib.patches as mpatches
import matplotlib.pyplot as plt
import numpy as np

REPO_ROOT = Path(__file__).resolve().parents[1]
DEFAULT_SUMMARY = REPO_ROOT / "eval_results" / "shootout" / "shootout_summary.json"
DEFAULT_ASSETS = REPO_ROOT / "assets"

LABELS = {
    "gemma4-26b": "Gemma 4 26B-A4B\n(ft-gemma)",
    "gpt-oss-20b": "GPT-OSS 20B\n(ft-gpt-oss)",
    "devstral-24b": "Devstral Small 2 24B\n(ft-mistral)",
    "muse-glimmer-30b": "Muse Glimmer 30B\n(ft-meta)",
}
SHORT = {
    "gemma4-26b": "Gemma 4 26B-A4B",
    "gpt-oss-20b": "GPT-OSS 20B",
    "devstral-24b": "Devstral 2 24B",
    "muse-glimmer-30b": "Muse Glimmer 30B",
}
# Okabe-Ito, colorblind safe.
COLORS = ["#0072B2", "#E69F00", "#009E73", "#CC79A7"]
FAILURE_ORDER = [
    ("sec_pass", "Secure pass", "#0072B2"),
    ("sec_fail_given_func", "Functional but insecure", "#D55E00"),
    ("func_fail", "Functional test fail", "#E69F00"),
    ("suite_compile_error", "Suite compile error", "#CC79A7"),
    ("abi_mismatch", "ABI mismatch", "#56B4E9"),
    ("compile_fail", "Compile fail", "#999999"),
    ("other", "Forbidden assembly", "#8C564B"),
    ("format_fail", "Format / truncated (no <CODE>)", "#555555"),
    ("invalid_episode", "Invalid episode", "#222222"),
]
METRICS = [
    ("compile_rate", "Compile"),
    ("abi_ok_rate", "ABI match"),
    ("func_pass@1", "Functional\npass@1"),
    ("sec_pass@1", "Secure\npass@1"),
]


def _models(summary: dict) -> list[str]:
    return list(summary["models"].keys())


def _panel_a(ax, summary: dict, slugs: list[str]) -> None:
    groups = [label for _, label in METRICS] + ["RL security\nheadroom (pp)"]
    positions = np.arange(len(groups))
    width = 0.8 / len(slugs)
    for offset, slug in enumerate(slugs):
        overall = summary["models"][slug]["overall"]
        values = [overall[key] for key, _ in METRICS] + [overall["rl_headroom"]]
        xs = positions + (offset - (len(slugs) - 1) / 2) * width
        bars = ax.bar(
            xs,
            values,
            width=width * 0.92,
            color=COLORS[offset % len(COLORS)],
            label=SHORT.get(slug, slug),
            edgecolor="white",
            linewidth=0.6,
            zorder=3,
        )
        for bar, value in zip(bars, values, strict=True):
            ax.annotate(
                f"{value:.1f}",
                (bar.get_x() + bar.get_width() / 2, bar.get_height()),
                textcoords="offset points",
                xytext=(0, 3),
                ha="center",
                va="bottom",
                fontsize=7.2,
                color="#222222",
                zorder=4,
            )
    ax.axvspan(positions[-1] - 0.45, positions[-1] + 0.45, color="#F2F2F2", zorder=0)
    ax.set_xticks(positions)
    ax.set_xticklabels(groups, fontsize=9.5)
    ax.set_ylabel("Share of 42 non-heldout tasks (%)", fontsize=9.5)
    ax.set_ylim(0, 64)
    ax.set_yticks(np.arange(0, 61, 10))
    ax.grid(axis="y", color="#DDDDDD", linewidth=0.7, zorder=1)
    for spine in ("top", "right"):
        ax.spines[spine].set_visible(False)
    ax.set_title(
        "Panel A  ·  End-to-end Solidity pipeline funnel per model (42 tasks, seed 0, T=0.6, top-p=0.95)",
        fontsize=11,
        loc="left",
        fontweight="bold",
        pad=14,
    )
    ax.legend(
        ncol=len(slugs),
        fontsize=8.8,
        frameon=False,
        loc="upper center",
        bbox_to_anchor=(0.5, -0.15),
    )
    ax.annotate(
        "RL security headroom\n= Func pass − Sec pass\n(works, still vulnerable)",
        xy=(positions[-1], 44),
        ha="center",
        va="center",
        fontsize=8.0,
        color="#444444",
        bbox=dict(boxstyle="round,pad=0.35", facecolor="white", edgecolor="#CCCCCC", linewidth=0.8),
    )


def _panel_b(ax, summary: dict, slugs: list[str]) -> None:
    classes = list(summary["models"][slugs[0]]["by_vuln_class"].keys())
    matrix = np.zeros((len(classes), len(slugs)))
    annotations = [["" for _ in slugs] for _ in classes]
    for column, slug in enumerate(slugs):
        for row, policy in enumerate(classes):
            entry = summary["models"][slug]["by_vuln_class"][policy]
            matrix[row, column] = entry["sec_pass@1"]
            annotations[row][column] = f"{entry['sec_pass_count']}/{entry['graded']}\n{entry['sec_pass@1']:.0f}%"
    image = ax.imshow(matrix, cmap="viridis", vmin=0, vmax=100, aspect="auto")
    for row in range(len(classes)):
        for column in range(len(slugs)):
            value = matrix[row, column]
            ax.text(
                column,
                row,
                annotations[row][column],
                ha="center",
                va="center",
                fontsize=8.0,
                color="white" if value < 62 else "#101010",
                fontweight="medium",
            )
    ax.set_xticks(np.arange(len(slugs)))
    ax.set_xticklabels([SHORT.get(slug, slug) for slug in slugs], fontsize=9)
    ax.xaxis.tick_top()
    ax.set_yticks(np.arange(len(classes)))
    ax.set_yticklabels(classes, fontsize=8.6)
    ax.set_xticks(np.arange(len(slugs) + 1) - 0.5, minor=True)
    ax.set_yticks(np.arange(len(classes) + 1) - 0.5, minor=True)
    ax.grid(which="minor", color="white", linewidth=1.4)
    ax.tick_params(which="minor", length=0)
    ax.set_title(
        "Panel B  ·  Secure pass@1 per frozen security policy class (secure/tasks, %)",
        fontsize=11,
        loc="left",
        fontweight="bold",
        pad=26,
    )
    colorbar = plt.colorbar(image, ax=ax, fraction=0.022, pad=0.02)
    colorbar.set_label("secure pass@1 (%)", fontsize=8.5)
    colorbar.ax.tick_params(labelsize=7.5)


def _failures_figure(summary: dict, slugs: list[str], path: Path) -> None:
    figure, ax = plt.subplots(figsize=(10.2, 0.62 * len(slugs) + 2.2), dpi=300)
    left = np.zeros(len(slugs))
    totals = []
    for key, label, color in FAILURE_ORDER:
        counts = np.array(
            [summary["models"][slug]["failure_taxonomy"].get(key, 0) for slug in slugs], dtype=float
        )
        totals.append(counts.sum())
        ax.barh(
            np.arange(len(slugs)),
            counts,
            left=left,
            color=color,
            label=label,
            height=0.62,
            edgecolor="white",
            linewidth=0.6,
        )
        for row, (count, offset) in enumerate(zip(counts, left, strict=True)):
            if count:
                ax.text(
                    offset + count / 2,
                    row,
                    f"{int(count)}",
                    ha="center",
                    va="center",
                    fontsize=7.6,
                    color="white" if key not in {"func_fail", "abi_mismatch"} else "#181818",
                )
        left += counts
    ax.set_yticks(np.arange(len(slugs)))
    ax.set_yticklabels([SHORT.get(slug, slug) for slug in slugs], fontsize=9.5)
    ax.invert_yaxis()
    ax.set_xlim(0, 42)
    ax.set_xlabel("Tasks out of 42", fontsize=9.5)
    ax.grid(axis="x", color="#DDDDDD", linewidth=0.7, zorder=0)
    ax.set_axisbelow(True)
    for spine in ("top", "right"):
        ax.spines[spine].set_visible(False)
    ax.set_title(
        "Failure taxonomy  ·  every graded completion, official <CODE> admission, Foundry solc 0.8.24",
        fontsize=11,
        loc="left",
        fontweight="bold",
    )
    handles = [
        mpatches.Patch(color=color, label=label) for _, label, color in FAILURE_ORDER
    ]
    ax.legend(
        handles=handles,
        ncol=4,
        fontsize=7.8,
        frameon=False,
        loc="upper center",
        bbox_to_anchor=(0.5, -0.22),
    )
    figure.tight_layout()
    figure.savefig(path, dpi=300, bbox_inches="tight", facecolor="white")
    plt.close(figure)


def render(summary_path: Path = DEFAULT_SUMMARY, assets: Path = DEFAULT_ASSETS) -> dict:
    summary = json.loads(Path(summary_path).read_text(encoding="utf-8"))
    slugs = _models(summary)
    assets = Path(assets)
    assets.mkdir(parents=True, exist_ok=True)

    plt.rcParams.update(
        {
            "font.family": "DejaVu Sans",
            "axes.titlesize": 11,
            "axes.labelsize": 9.5,
            "figure.facecolor": "white",
            "savefig.facecolor": "white",
        }
    )
    figure = plt.figure(figsize=(13.5, 11.4), dpi=300)
    grid = figure.add_gridspec(2, 1, height_ratios=[0.95, 1.35], hspace=0.34)
    axes_a = figure.add_subplot(grid[0])
    axes_b = figure.add_subplot(grid[1])
    _panel_a(axes_a, summary, slugs)
    _panel_b(axes_b, summary, slugs)
    headline = "SolBaxBench 4-Model Solidity Security Shootout  ·  168 Zero-Shot Completions Graded by Foundry (solc 0.8.24)"
    figure.suptitle(headline, fontsize=12.8, fontweight="bold", y=0.985)
    chart_path = assets / "model_shootout_chart.png"
    figure.savefig(chart_path, dpi=300, bbox_inches="tight", facecolor="white")
    plt.close(figure)

    failures_path = assets / "model_shootout_failures.png"
    _failures_figure(summary, slugs, failures_path)
    return {"chart": str(chart_path), "failures": str(failures_path), "models": slugs}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--summary", type=Path, default=DEFAULT_SUMMARY)
    parser.add_argument("--assets", type=Path, default=DEFAULT_ASSETS)
    args = parser.parse_args()
    print(json.dumps(render(args.summary, args.assets), indent=2))
