# -*- coding: utf-8 -*-
"""
G2 — Frequência e temperatura x threads, uma figura por classe.
                                                     Objetivos 4 (principal) e 1

Painéis: 4 linhas x 3 colunas (uma coluna por programa), X = nº de threads.
  linha 1: performance — frequência efetiva média (GHz)
  linha 2: performance — temperatura máxima média (°C)
  linha 3: powersave   — frequência efetiva média (GHz)
  linha 4: powersave   — temperatura máxima média (°C)
  Os 5 cenários em todos os painéis. Linhas da mesma grandeza usam a mesma
  escala Y em toda a figura, para comparar programas e governors.
  Nos painéis de temperatura, linha pontilhada em TjMax = 100 °C. Onde alguma
  execução atingiu TjMax, aparece acima do ponto o símbolo do cenário + % de
  execuções no teto (empilhados quando há mais de um cenário).

Codificação igual à do G3: cor = tipo de núcleo; linha cheia =
Pinned/Linux Scheduler, pontilhada = Only; formato do marcador = cenário.

Leitura: throttling térmico = frequência caindo NO MESMO ponto em que a
temperatura encosta em 100 °C.

Entrada: metrics/termico.csv (cálculo m03_termico): freq_media_mhz,
         temp_max_media_c, pct_execucoes_tjmax.
Saída:   graphs/frequencia_temperatura_<classe>.pdf e .png.
"""

import os

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402
from matplotlib.lines import Line2D  # noqa: E402

from common import (COR, GOVERNOR_ORDER, LINHA_AFINIDADE, MARCADOR,  # noqa: E402
                    PROFILE_ORDER, PROGRAM_LABEL, PROGRAM_ORDER,
                    SCENARIO_LABEL, SCENARIO_ORDER, THREADS, TINTA, TINTA_2,
                    TJMAX_C, estilo_eixos, mpl_setup)

NAME = "frequencia_temperatura"
REQUIRES = ["termico"]

XPOS = {n: i for i, n in enumerate(THREADS)}       # 1,2,4,8 igualmente espaçados
# símbolo de cada cenário nos rótulos de % no teto (mesmo formato do marcador)
GLIFO = {"s01": "●", "s02": "◆", "s03": "■", "s04": "◆", "s05": "▲"}
# (governor, coluna, rótulo do eixo Y)
LINHAS = [(g, col, rot) for g in GOVERNOR_ORDER
          for col, rot in (("freq_ghz", "Frequência (GHz)"),
                           ("temp_max_media_c", "Temp. máxima (°C)"))]


def _rotulos_tjmax(ax, dp):
    """Empilha, acima dos pontos no teto, um rótulo por cenário: símbolo + %."""
    hit = dp[dp["pct_execucoes_tjmax"] > 0]
    ordem = {s: i for i, s in enumerate(SCENARIO_ORDER)}
    for n, grp in hit.groupby("threads"):
        y = max(grp["temp_max_media_c"].max(), TJMAX_C)   # sempre acima do teto
        grp = grp.assign(o=grp["scenario_id"].map(ordem)).sort_values("o")
        dx = 9 if XPOS[n] == 0 else 0     # 1º ponto: empurra p/ dentro do painel
        for k, (_, r) in enumerate(grp.iterrows()):
            dy = 6 + 9 * k
            ax.annotate(GLIFO[r["scenario_id"]], (XPOS[n], y),
                        textcoords="offset points", xytext=(-4 + dx, dy), ha="right",
                        va="bottom", fontsize=6.5, color=COR[r["scenario_id"]])
            ax.annotate(f"{r['pct_execucoes_tjmax']:.0f}%", (XPOS[n], y),
                        textcoords="offset points", xytext=(-3 + dx, dy), ha="left",
                        va="bottom", fontsize=6, color=TINTA)
    return hit.groupby("threads").size().max() if not hit.empty else 0


def _legenda(fig):
    hs = [Line2D([], [], color=COR[s], marker=MARCADOR[s], markersize=4.5,
                 linestyle=LINHA_AFINIDADE[s], linewidth=1.2, label=SCENARIO_LABEL[s])
          for s in SCENARIO_ORDER]
    hs.append(Line2D([], [], color=TINTA_2, linestyle=(0, (1.5, 1.5)), linewidth=0.9,
                     label=f"TjMax ({TJMAX_C} °C)"))
    # 2 linhas (preenche por coluna): LS, P Only, P Pinned / E Only, E Pinned, TjMax
    hs = [hs[0], hs[3], hs[1], hs[4], hs[2], hs[5]]
    fig.legend(handles=hs, loc="lower center", bbox_to_anchor=(0.5, 0.0), ncol=3,
               frameon=False, fontsize=7, handlelength=2.6, columnspacing=1.2,
               handletextpad=0.4)


def build(ctx, outdir):
    mpl_setup()
    d = ctx.metrics["termico"].copy()
    d["freq_ghz"] = d["freq_media_mhz"] / 1000.0
    files = []
    for prof in PROFILE_ORDER:
        progs = [p for p in PROGRAM_ORDER[prof] if p in set(d["program"])]
        if not progs:
            continue
        dc = d[d["profile"] == prof]
        fig, axes = plt.subplots(len(LINHAS), len(progs), figsize=(6.3, 8.2),
                                 squeeze=False, sharex=True)
        n_rot = 0
        for c, prog in enumerate(progs):
            for li, (gov, col, _) in enumerate(LINHAS):
                ax = axes[li][c]
                dp = dc[(dc["program"] == prog) & (dc["governor"] == gov)]
                for sid in SCENARIO_ORDER:
                    g = dp[dp["scenario_id"] == sid].sort_values("threads")
                    if g.empty:
                        continue
                    ax.plot([XPOS[n] for n in g["threads"]], g[col], color=COR[sid],
                            linestyle=LINHA_AFINIDADE[sid], linewidth=1.0,
                            marker=MARCADOR[sid], markersize=4.0, zorder=3)
                if col == "temp_max_media_c":
                    ax.axhline(TJMAX_C, color=TINTA_2, linestyle=(0, (1.5, 1.5)),
                               linewidth=0.9, zorder=1)
                    n_rot = max(n_rot, _rotulos_tjmax(ax, dp))
                estilo_eixos(ax)
                ax.set_xticks(range(len(THREADS)))
                ax.set_xticklabels([str(n) for n in THREADS])
            axes[0][c].set_title(PROGRAM_LABEL[prog], fontsize=8, color=TINTA)
            axes[-1][c].set_xlabel("Threads", fontsize=7, color=TINTA_2)
        for li, (gov, _, rot) in enumerate(LINHAS):
            axes[li][0].set_ylabel(f"{gov}\n{rot}", fontsize=7, color=TINTA_2)

        # mesma escala Y para todas as linhas da mesma grandeza na figura
        fmin, fmax = dc["freq_ghz"].min(), dc["freq_ghz"].max()
        tmin = dc["temp_max_media_c"].min()
        for li, (_, col, _) in enumerate(LINHAS):
            for ax in axes[li]:
                if col == "freq_ghz":
                    pad = 0.06 * (fmax - fmin)
                    ax.set_ylim(fmin - pad, fmax + pad)
                else:
                    ax.set_ylim(max(0, tmin - 6), TJMAX_C + 6 + 7 * n_rot)
                    ax.set_yticks([t for t in range(0, TJMAX_C + 1, 20) if t >= tmin - 6])
            for ax in axes[li][1:]:
                ax.tick_params(labelleft=False)
        fig.tight_layout(rect=(0, 0.06, 1, 1), h_pad=0.7, w_pad=0.8)
        _legenda(fig)
        base = os.path.join(outdir, f"frequencia_temperatura_{prof}")
        fig.savefig(base + ".pdf")
        fig.savefig(base + ".png", dpi=200)
        plt.close(fig)
        files += [base + ".pdf", base + ".png"]
    return files
