# -*- coding: utf-8 -*-
"""
G1 — Tempo x Energia, uma figura por classe.        Objetivos 7 (principal) e 1

Painéis: 2 linhas x 3 colunas (uma coluna por programa).
  linha de cima:  governor performance — os 5 cenários
  linha de baixo: governor powersave   — os 5 cenários
  Os dois painéis de um mesmo programa compartilham as escalas X e Y, para a
  comparação entre governors ser direta.

Cada ponto é uma rotina (configuração), e não um instante da execução:
  X = tempo médio de execução (s), Y = energia média do pacote por execução
  (kJ), ambos sobre as 30 execuções.
  cor     = nº de threads (uma cor fixa por contagem, paleta Okabe-Ito:
            laranja 1, verde 2, azul 4, rosa 8)
  formato = cenário (círculo vazado Linux Scheduler, losango P-cores Only,
            quadrado P-cores Pinned, "+" E-cores Only, triângulo E-cores Pinned)
  Os pontos não são ligados por linhas, para não sugerir uma evolução no tempo.

Leitura: canto inferior esquerdo = rápido e econômico; superior direito =
lento e de maior consumo.

Entrada: tidy (tempo_execucao e energia_pkg, coluna mean).
Saída:   graphs/tempo_energia_<classe>.pdf (para o LaTeX) e .png (prévia).
"""

import os

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402
from matplotlib.lines import Line2D  # noqa: E402

from common import (GOVERNOR_ORDER, PROFILE_ORDER, PROGRAM_LABEL,  # noqa: E402
                    PROGRAM_ORDER, SCENARIO_LABEL, SCENARIO_ORDER, THREADS,
                    TINTA, TINTA_2, estilo_eixos, mpl_setup)

NAME = "tempo_energia"
REQUIRES = []

COR_THREADS = {1: "#E69F00", 2: "#009E73", 4: "#0072B2", 8: "#CC79A7"}  # Okabe-Ito
FORMATO = {"s01": "o", "s02": "D", "s03": "s", "s04": "P", "s05": "^"}
TAMANHO = 30                                      # área do marcador (pt^2)


def _legenda(fig):
    """Linha 1 = formato (cenário); linha 2 = cor (nº de threads)."""
    cen = [Line2D([], [], color=TINTA_2, marker=FORMATO[s], linestyle="none", markersize=6,
                  markerfacecolor=("none" if s == "s01" else TINTA_2), label=SCENARIO_LABEL[s])
           for s in SCENARIO_ORDER]
    thr = [Line2D([], [], color=COR_THREADS[n], marker="s", linestyle="none", markersize=7,
                  label=f"{n} thread" + ("s" if n > 1 else "")) for n in THREADS]
    fig.legend(handles=cen, loc="lower center", bbox_to_anchor=(0.5, 0.045), ncol=5,
               frameon=False, fontsize=6.5, columnspacing=1.2)
    fig.legend(handles=thr, loc="lower center", bbox_to_anchor=(0.5, 0.0), ncol=4,
               frameon=False, fontsize=6.5, columnspacing=1.6)


def build(ctx, outdir):
    mpl_setup()
    t = ctx.tidy
    m = t[t["metric"].isin(["tempo_execucao", "energia_pkg"])]
    m = m.pivot_table(index=["profile", "program", "scenario_id", "governor", "threads"],
                      columns="metric", values="mean").reset_index()
    files = []
    for prof in PROFILE_ORDER:
        progs = [p for p in PROGRAM_ORDER[prof] if p in set(m["program"])]
        if not progs:
            continue
        fig, axes = plt.subplots(len(GOVERNOR_ORDER), len(progs), figsize=(6.3, 5.4),
                                 squeeze=False, sharex="col", sharey="col")
        for c, prog in enumerate(progs):
            for li, gov in enumerate(GOVERNOR_ORDER):
                ax = axes[li][c]
                d = m[(m["program"] == prog) & (m["governor"] == gov)]
                for sid in SCENARIO_ORDER:
                    g = d[d["scenario_id"] == sid]
                    for r in g.itertuples():
                        cor = COR_THREADS[int(r.threads)]
                        x, y = r.tempo_execucao, r.energia_pkg / 1000.0
                        if sid == "s01":      # Linux Scheduler vazado, para não esconder os P-cores
                            ax.scatter(x, y, s=TAMANHO + 6, marker=FORMATO[sid], facecolors="none",
                                       edgecolors=cor, linewidths=1.2, zorder=4)
                        else:
                            ax.scatter(x, y, s=TAMANHO, marker=FORMATO[sid], color=cor,
                                       edgecolors="white", linewidths=0.4, zorder=3)
                estilo_eixos(ax)
                if li == 0:
                    ax.set_title(PROGRAM_LABEL[prog], fontsize=8, color=TINTA)
                if li == len(GOVERNOR_ORDER) - 1:
                    ax.set_xlabel("Tempo médio (s)", fontsize=7, color=TINTA_2)
            for li, gov in enumerate(GOVERNOR_ORDER):
                axes[li][0].set_ylabel(f"{gov}\nEnergia média por execução (kJ)",
                                       fontsize=7, color=TINTA_2)
        fig.tight_layout(rect=(0, 0.11, 1, 1), h_pad=0.9, w_pad=1.0)
        _legenda(fig)
        base = os.path.join(outdir, f"tempo_energia_{prof}")
        fig.savefig(base + ".pdf")
        fig.savefig(base + ".png", dpi=200)
        plt.close(fig)
        files += [base + ".pdf", base + ".png"]
    return files
