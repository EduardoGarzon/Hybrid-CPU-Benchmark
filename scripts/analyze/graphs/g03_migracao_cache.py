# -*- coding: utf-8 -*-
"""
G3 — Migrações e cache miss x threads, nos 5 cenários.   Objetivos 3 e 2

Uma figura por classe e por governor: migracao_cache_<classe>_<governor>.
Painéis: 3 linhas x 3 colunas (uma coluna por programa), X = nº de threads.
  linha 1: migrações por segundo (escala logarítmica: cada marca = 10x a
           anterior, porque os valores podem variar em várias ordens de
           grandeza entre cenários)
  linha 2: taxa de cache miss da PMU de P-cores (%) — Linux Scheduler,
           P-cores Only, P-cores Pinned
  linha 3: taxa de cache miss da PMU de E-cores (%) — Linux Scheduler,
           E-cores Only, E-cores Pinned
P e E ficam em linhas separadas porque as duas PMUs definem os eventos de
cache de forma diferente: os valores não devem ser comparados no mesmo eixo
nem somados. No Linux Scheduler da linha 3 os contadores de E-core podem
ser extrapolados pelo perf (ver m04_migracao_cache); as tabelas de migração e
cache registram isso em nota.

Codificação: cor = tipo de núcleo (laranja P, verde-água E, azul Linux
Scheduler); linha cheia = Pinned, pontilhada = Only; formato do marcador =
cenário.

Entrada: metrics/migracao_cache.csv (migracoes_por_s, miss_p_media_pct,
         miss_e_media_pct).
"""

import os

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402
from matplotlib.lines import Line2D  # noqa: E402
from matplotlib.ticker import LogLocator, NullFormatter  # noqa: E402

from common import (COR, GOVERNOR_ORDER, LINHA_AFINIDADE, MARCADOR,  # noqa: E402
                    PROFILE_ORDER, PROGRAM_LABEL, PROGRAM_ORDER, SCENARIO_LABEL,
                    SCENARIO_ORDER, THREADS, TINTA, TINTA_2, estilo_eixos,
                    mpl_setup)

NAME = "migracao_cache"
REQUIRES = ["migracao_cache"]

XPOS = {n: i for i, n in enumerate(THREADS)}
LINHAS = [  # (coluna, cenários, rótulo do eixo Y)
    ("migracoes_por_s", SCENARIO_ORDER, "Migrações por segundo"),
    ("miss_p_media_pct", ["s01", "s02", "s03"], "Cache miss P-cores (%)"),
    ("miss_e_media_pct", ["s01", "s04", "s05"], "Cache miss E-cores (%)"),
]


def _fmt_log(x, _pos):
    if x >= 1:
        return f"{x:,.0f}".replace(",", ".")
    return f"{x:g}".replace(".", ",")


def _legenda(fig):
    hs = [Line2D([], [], color=COR[s], marker=MARCADOR[s], markersize=4.5,
                 linestyle=LINHA_AFINIDADE[s], linewidth=1.2, label=SCENARIO_LABEL[s])
          for s in SCENARIO_ORDER]
    fig.legend(handles=hs, loc="lower center", bbox_to_anchor=(0.5, 0.0), ncol=5,
               frameon=False, fontsize=7, handlelength=2.6, columnspacing=1.0,
               handletextpad=0.4)


def build(ctx, outdir):
    from matplotlib.ticker import FuncFormatter
    mpl_setup()
    d = ctx.metrics["migracao_cache"]
    files = []
    for prof in PROFILE_ORDER:
        progs = [p for p in PROGRAM_ORDER[prof] if p in set(d["program"])]
        if not progs:
            continue
        for gov in GOVERNOR_ORDER:
            fig, axes = plt.subplots(len(LINHAS), len(progs), figsize=(6.3, 6.6),
                                     squeeze=False, sharex=True)
            for c, prog in enumerate(progs):
                dp = d[(d["program"] == prog) & (d["governor"] == gov)]
                for li, (col, cenarios, _) in enumerate(LINHAS):
                    ax = axes[li][c]
                    for sid in cenarios:
                        g = dp[dp["scenario_id"] == sid].sort_values("threads")
                        g = g[g[col].notna()]
                        if g.empty:
                            continue
                        ax.plot([XPOS[n] for n in g["threads"]], g[col], color=COR[sid],
                                linestyle=LINHA_AFINIDADE[sid], linewidth=1.1,
                                marker=MARCADOR[sid], markersize=4.2, zorder=3)
                    estilo_eixos(ax)
                    if li == 0:
                        ax.set_yscale("log")
                        ax.yaxis.set_major_locator(LogLocator(base=10))
                        ax.yaxis.set_minor_formatter(NullFormatter())
                        ax.yaxis.set_major_formatter(FuncFormatter(_fmt_log))
                    ax.set_xticks(range(len(THREADS)))
                    ax.set_xticklabels([str(n) for n in THREADS])
                axes[0][c].set_title(PROGRAM_LABEL[prog], fontsize=8, color=TINTA)
                axes[-1][c].set_xlabel("Threads", fontsize=7, color=TINTA_2)
            for li, (_, _, rot) in enumerate(LINHAS):
                axes[li][0].set_ylabel(rot, fontsize=7, color=TINTA_2)
            fig.tight_layout(rect=(0, 0.04, 1, 1), h_pad=0.8, w_pad=0.9)
            _legenda(fig)
            base = os.path.join(outdir, f"migracao_cache_{prof}_{gov}")
            fig.savefig(base + ".pdf")
            fig.savefig(base + ".png", dpi=200)
            plt.close(fig)
            files += [base + ".pdf", base + ".png"]
    return files
