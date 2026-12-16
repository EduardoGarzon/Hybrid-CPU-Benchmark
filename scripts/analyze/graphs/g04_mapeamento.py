# -*- coding: utf-8 -*-
"""
G4 — Linha do tempo do mapeamento de threads (Linux Scheduler), uma figura por
rotina: 9 programas x 4 nº de threads x 2 governors = 72 figuras (apêndice).
                                                         Objetivos 3 e 4

Fonte: pastas de --threadmap (1 execução por rotina; amostra 1 descartada no
carregamento). Eixo X = segundos desde o início da execução (t_start do
energy_map), cortado no fim da execução (t_end).

Painéis (eixo X compartilhado):
  1) Núcleo de cada thread a cada amostra (cor = thread). Marcador cheio =
     estado R (executando ou pronta para executar); vazado = S/D (dormindo ou
     esperando; o núcleo é só o último em que a thread rodou). Faixa cinza =
     E-cores (8-23).
  2) Frequência do NÚCLEO associado à thread naquela amostra (bzy_mhz do
     turbostat, cruzado pelo cpu_id e pelo horário mais próximo). Não é uma
     frequência da thread: numa amostra S/D é a do núcleo onde ela está parada.
  3) Temperatura: máxima entre os núcleos que têm thread na amostra (linha
     cheia) e do pacote (tracejada). "x" = intervalo em que o turbostat
     registrou >= 1 evento de throttling térmico no núcleo da thread
     (coluna CoreThr > 0) -- é o contador do processador, não um limiar de
     temperatura. Linha pontilhada = TjMax (100 °C).
  4) Potência do pacote (pkg_watt).
  Acima dos painéis 3 e 4: máximo (▲) e mínimo (▼); no 4, também a energia
  da execução (energy_pkg_j e energy_cores_j do energy_map, RAPL).
  O mínimo ignora os primeiros 10% da execução (aquecimento inicial).

Escalas fixas: frequência 0-6,5 GHz; temperatura 20-105 °C; potência de 0 até
1,08 x a maior potência do programa no Linux Scheduler (igual nas 8 figuras do
programa, para comparar performance e powersave).

Saída: graphs/mapeamento/mapeamento_<prog>_<n>t_<governor>.pdf e .png e
graphs/mapeamento/mapeamento_apendice.tex (as 72 figuras prontas para o
apêndice, uma por página).
"""

import os

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402
import pandas as pd  # noqa: E402
from matplotlib.lines import Line2D  # noqa: E402

from common import (GOVERNOR_ORDER, PROFILE_ORDER, PROGRAM_LABEL,  # noqa: E402
                    PROGRAM_ORDER, SCENARIO_LABEL, THREADS, TINTA, TINTA_2, TJMAX_C,
                    ensure_dir, estilo_eixos, mpl_setup)

NAME = "mapeamento"
REQUIRES = []
USES_TMAP = True

CEN = "s01"
# paleta categórica de referência (ordem fixa: T0..T7)
CORES = ["#2a78d6", "#eb6834", "#1baf7a", "#eda100", "#e87ba4", "#008300", "#6250d6", "#e34948"]
FAIXA_E = "#efede8"
F_LIM, T_LIM = (0, 6.5), (20, 105)
FOLGA_POT = 1.08
INICIO_IGNORADO = 0.10        # fração inicial da execução fora da busca do mínimo


def br(x, nd=1):
    return f"{x:.{nd}f}".replace(".", ",")


def marca(ax, pts, texto):
    """Marca máx. (▲) e mín. (▼) nos pontos e escreve os valores acima do painel."""
    for (x, y), mk in zip(pts, ("^", "v")):
        ax.plot([x], [y], mk, color=TINTA, ms=5.5, zorder=6, markeredgecolor="white",
                markeredgewidth=0.6)
    ax.text(0, 1.03, texto, transform=ax.transAxes, fontsize=6.5, color=TINTA, va="bottom")


def dados_rotina(tm, n, gov):
    """Mapa cruzado com o turbostat do mesmo núcleo + séries por amostra."""
    sel = lambda d: d[(d["scenario_id"] == CEN) & (d["threads"] == n)  # noqa: E731
                      & (d["governor"] == gov)]
    m, t, en = sel(tm.mapa).copy(), sel(tm.turbo).copy(), sel(tm.energia)
    if m.empty or t.empty or en.empty:
        return None
    e = en.iloc[0]
    t0, fim = e["t_start"], e["t_end"] - e["t_start"]
    m["x"] = m["timestamp"] - t0
    t["x"] = t["timestamp"] - t0
    m = m[(m["x"] >= 0) & (m["x"] <= fim)].sort_values("timestamp")
    t = t[(t["x"] >= 0) & (t["x"] <= fim)]
    tc = t.dropna(subset=["cpu_id"]).sort_values("timestamp")
    mm = pd.merge_asof(m, tc[["timestamp", "cpu_id", "bzy_mhz", "core_temp_c", "core_thr"]],
                       on="timestamp", by="cpu_id", direction="nearest")
    pk = t.groupby("sample").agg(x=("x", "mean"), pkg_t=("temp_pkg_c", "max"),
                                 w=("pkg_watt", "max")).reset_index()
    v = mm.dropna(subset=["core_temp_c"])
    occ = v.loc[v.groupby("sample")["core_temp_c"].idxmax(),
                ["sample", "x", "core_temp_c", "cpu_id", "thread_num", "bzy_mhz"]]
    occ = occ.sort_values("x").reset_index(drop=True)
    return mm, pk, occ, e, fim


def figura(prog, n, gov, dados, pmax, outdir):
    mm, pk, occ, e, fim = dados
    thr = mm[mm["core_thr"].fillna(0) > 0]
    fig, ax = plt.subplots(4, 1, figsize=(6.3, 8.7), sharex=True,
                           gridspec_kw={"height_ratios": [2.4, 1.3, 1.3, 1.1]})
    # 1) núcleo de cada thread
    a = ax[0]
    a.axhspan(7.5, 23.5, color=FAIXA_E, zorder=0)
    for tn, g in mm.groupby("thread_num"):
        cor = CORES[int(tn) % len(CORES)]
        r, o = g[g["state"] == "R"], g[g["state"] != "R"]
        a.plot(r["x"], r["cpu_id"], "o", color=cor, ms=3.4, zorder=4,
               markeredgecolor="white", markeredgewidth=0.4)
        a.plot(o["x"], o["cpu_id"], "o", ms=3.2, zorder=4, markerfacecolor="white",
               markeredgecolor=cor, markeredgewidth=0.8)
    a.set_ylim(-0.7, 23.7)
    a.set_yticks([0, 4, 7, 8, 12, 16, 20, 23])
    a.set_ylabel("Núcleo", fontsize=7.5, color=TINTA_2)
    a.text(1.005, 3.5 / 24.4 + 0.02, "P-cores", transform=a.transAxes, fontsize=7,
           color=TINTA_2, rotation=90, va="center")
    a.text(1.005, 15.5 / 24.4 + 0.03, "E-cores", transform=a.transAxes, fontsize=7,
           color=TINTA_2, rotation=90, va="center")
    # 2) frequência do núcleo associado a cada thread
    a = ax[1]
    for tn, g in mm.groupby("thread_num"):
        g = g.sort_values("x")
        a.plot(g["x"], g["bzy_mhz"] / 1000, color=CORES[int(tn) % len(CORES)], lw=1.1)
    a.set_ylabel("Freq. do núcleo\nda thread (GHz)", fontsize=7.5, color=TINTA_2)
    # 3) temperatura
    a = ax[2]
    a.plot(occ["x"], occ["core_temp_c"], color=TINTA, lw=1.4)
    a.plot(pk["x"], pk["pkg_t"], color=TINTA_2, lw=1.0, ls=(0, (3, 2)))
    if len(thr):
        a.plot(thr["x"], thr["core_temp_c"], "x", color=TINTA, ms=4)
    occ_min = occ[occ["x"] >= INICIO_IGNORADO * fim]
    pk_min = pk[pk["x"] >= INICIO_IGNORADO * fim]
    if occ_min.empty:
        occ_min = occ
    if pk_min.empty:
        pk_min = pk
    rmax = occ.loc[occ["core_temp_c"].idxmax()]
    rmin = occ_min.loc[occ_min["core_temp_c"].idxmin()]

    def desc(r):
        return (f"{r['core_temp_c']:.0f} °C (núcleo {int(r['cpu_id'])}, "
                f"T{int(r['thread_num'])}, {br(r['bzy_mhz'] / 1000, 2)} GHz)")
    marca(a, [(rmax["x"], rmax["core_temp_c"]), (rmin["x"], rmin["core_temp_c"])],
          f"▲ máx. {desc(rmax)}     ▼ mín. {desc(rmin)}")
    a.set_ylabel("Temperatura\n(°C)", fontsize=7.5, color=TINTA_2)
    # 4) potência do pacote
    a = ax[3]
    a.plot(pk["x"], pk["w"], color=TINTA, lw=1.3)
    rmax, rmin = pk.loc[pk["w"].idxmax()], pk_min.loc[pk_min["w"].idxmin()]
    marca(a, [(rmax["x"], rmax["w"]), (rmin["x"], rmin["w"])],
          f"▲ máx. {br(rmax['w'])} W     ▼ mín. {br(rmin['w'])} W     "
          f"energia: pacote {br(e['energy_pkg_j'] / 1000, 2)} kJ · núcleos "
          f"{br(e['energy_cores_j'] / 1000, 2)} kJ")
    a.set_ylabel("Potência do\npacote (W)", fontsize=7.5, color=TINTA_2)
    a.set_xlabel("Tempo desde o início da execução (s)", fontsize=7.5, color=TINTA_2)
    for a in ax:
        estilo_eixos(a)
        a.margins(x=0.01)
    ax[1].set_ylim(*F_LIM)
    ax[2].set_ylim(*T_LIM)
    ax[2].axhline(TJMAX_C, color=TINTA_2, lw=0.8, ls=(0, (1.5, 1.5)), zorder=1)
    ax[2].text(1.005, TJMAX_C, "TjMax", transform=ax[2].get_yaxis_transform(),
               fontsize=6.5, color=TINTA_2, va="center")
    ax[3].set_ylim(0, pmax)
    # legendas
    leg = [Line2D([], [], color=CORES[k % len(CORES)], lw=0, marker="o", ms=5,
                  label=f"T{k}") for k in range(n)]
    fig.legend(handles=leg, loc="lower center", ncol=min(n, 8), frameon=False, fontsize=7,
               title="Thread", title_fontsize=7, bbox_to_anchor=(0.5, 0.042))
    leg2 = [Line2D([], [], color=TINTA_2, lw=0, marker="o", ms=4.5,
                   label="thread executando (R)"),
            Line2D([], [], lw=0, marker="o", ms=4.5, markerfacecolor="white",
                   markeredgecolor=TINTA_2, markeredgewidth=0.9,
                   label="thread dormindo/esperando (S/D)"),
            Line2D([], [], color=TINTA, lw=1.4, label="temp. máx. dos núcleos com thread"),
            Line2D([], [], color=TINTA_2, lw=1.0, ls=(0, (3, 2)), label="temp. do pacote")]
    if len(thr):
        leg2.append(Line2D([], [], color=TINTA, lw=0, marker="x", ms=4,
                           label="throttling registrado (CoreThr > 0)"))
    fig.legend(handles=leg2, loc="lower center", ncol=3, columnspacing=1.6,
               handlelength=2.2, frameon=False, fontsize=6.5, bbox_to_anchor=(0.5, 0.0))
    plural = "s" if n > 1 else ""
    fig.suptitle(f"{PROGRAM_LABEL[prog]} — {SCENARIO_LABEL[CEN]}, {n} thread{plural}, {gov}\n"
                 f"tempo {br(e['wall_time_s'])} s (1 execução)", fontsize=8.5, color=TINTA)
    fig.tight_layout(rect=(0, 0.09, 0.98, 1), h_pad=0.9)
    nome = os.path.join(outdir, f"mapeamento_{prog}_{n}t_{gov}")
    fig.savefig(nome + ".pdf")
    fig.savefig(nome + ".png", dpi=170)
    plt.close(fig)
    return [nome + ".pdf", nome + ".png"]


def apendice_tex(figs):
    """Inclusão das figuras no apêndice (uma por página, no estilo da monografia)."""
    out = ["% Gerado pelo analyze (graphs/g04_mapeamento.py). Uma figura por página.", ""]
    for prog, n, gov in figs:
        plural = "s" if n > 1 else ""
        base = f"mapeamento_{prog}_{n}t_{gov}"
        out += [r"\begin{figure}[H]", r"\centering",
                rf"\caption{{Mapeamento de \textit{{threads}}: {PROGRAM_LABEL[prog]}, "
                rf"{SCENARIO_LABEL[CEN]}, {n} \textit{{thread{plural}}}, {gov}}}",
                rf"\label{{fig:mapeamento-{prog}-{n}t-{gov}}}",
                rf"\includegraphics[width=0.95\textwidth]{{Resultados/graphs/mapeamento/{base}.pdf}}",
                r"\legend{Fonte: Elaborado pelo autor.}", r"\end{figure}", r"\clearpage", ""]
    return "\n".join(out)


def build(ctx, outdir):
    mpl_setup()
    odir = ensure_dir(os.path.join(outdir, "mapeamento"))
    disp = set(ctx.tmap.programas())
    files, feitas = [], []
    for prof in PROFILE_ORDER:
        for prog in PROGRAM_ORDER[prof]:
            if prog not in disp:
                continue
            tm = ctx.tmap.get(prog)
            ts = tm.turbo[tm.turbo["scenario_id"] == CEN]
            pmax = float(ts["pkg_watt"].max()) * FOLGA_POT
            for n in THREADS:
                for gov in GOVERNOR_ORDER:
                    dados = dados_rotina(tm, n, gov)
                    if dados is None:
                        continue
                    files += figura(prog, n, gov, dados, pmax, odir)
                    feitas.append((prog, n, gov))
    tex = os.path.join(odir, "mapeamento_apendice.tex")
    with open(tex, "w", encoding="utf-8") as f:
        f.write(apendice_tex(feitas))
    return files + [tex]
