# -*- coding: utf-8 -*-
"""
G5 — Fronteira de Pareto (tempo x energia), uma figura por programa.   Objetivos 1 e 7

Cada figura mostra as 40 rotinas do programa: X = tempo médio (s),
Y = energia média do pacote (kJ). Cada rotina é identificada por um NÚMERO
fixo de 1 a 40, igual para todos os programas, na mesma ordem das tabelas de
resumo: threads (1, 2, 4, 8) -> governor (performance, powersave) ->
cenário (s01..s05). O nº 1 é a base (Linux Scheduler, 1 thread, performance).

Fronteira de Pareto: rotinas para as quais NENHUMA outra tem, ao mesmo tempo,
tempo menor ou igual e energia menor ou igual (com pelo menos uma das duas
estritamente menor). Os pontos da fronteira são ligados por uma linha preta,
na ordem do tempo.

Dois painéis:
  Visão completa (esquerda): as 40 rotinas; a região da fronteira aparece como
    um retângulo tracejado e as rotinas dentro dele não são rotuladas ali.
    Rotinas cujos rótulos se sobreporiam são reunidas em um único rótulo, na
    posição média do grupo. Se o retângulo ficar pequeno demais para ser visto,
    um círculo tracejado marca a sua posição.
  Ampliação (direita): o conteúdo do retângulo, com escala própria.
    - rotina da fronteira: ponto preto (borda na cor do governor) sobre a linha
      e uma SETA até um rótulo próprio, posicionado fora da linha;
    - demais rotinas: rótulos vazados, agrupados quando se sobreporiam, na
      posição do grupo; se o rótulo cobrir a linha ou outro rótulo, ele é
      deslocado e ligado à posição real por um traço fino.

Cores: laranja = performance, azul = powersave (cores do projeto);
       cinza = rótulo com rotinas dos dois governors.

Janela da ampliação: menor retângulo que contém a fronteira, com largura e
altura mínimas de 5% do menor valor de tempo/energia da fronteira e folga de
14% de cada lado. Ajustes manuais (para legibilidade, sem alterar dados):
  INCLUIR: rotinas fora da fronteira incluídas na janela (vizinhos equivalentes);
  PREF:    lado preferido para o rótulo de uma rotina da fronteira.

Entrada: tidy (tempo_execucao e energia_pkg, coluna mean) — os mesmos valores
         de metrics/resumo.csv.
Saída:   graphs/pareto_<programa>.pdf (para o LaTeX) e .png (prévia).
"""

import os

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402
from matplotlib.lines import Line2D  # noqa: E402
from matplotlib.patches import Rectangle  # noqa: E402
from matplotlib.ticker import MaxNLocator  # noqa: E402

from common import (COR, GOVERNOR_ORDER, PROFILE_ORDER, PROGRAM_ORDER,  # noqa: E402
                    SCENARIO_ORDER, THREADS, TINTA, TINTA_2, estilo_eixos,
                    mpl_setup)

NAME = "pareto"
REQUIRES = []

COR_GOV = {"performance": COR["s03"], "powersave": COR["s01"]}   # laranja e azul
COR_MISTO = TINTA_2
PRETO = TINTA
# distância (em pixels, a 100 dpi) abaixo da qual dois rótulos se sobreporiam
DX, DY = 46, 20
FONTE = 5.5

# ajustes manuais de legibilidade (não alteram os dados)
INCLUIR = {"huffman": [8]}
PREF = {"merge": {38: [(-1.3, 0), (-1, 0.8), (-1, -0.8)]}}


def numeracao():
    """(threads, governor, scenario_id) -> nº de 1 a 40."""
    num, n = {}, 1
    for t in THREADS:
        for g in GOVERNOR_ORDER:
            for s in SCENARIO_ORDER:
                num[(t, g, s)] = n
                n += 1
    return num


def fronteira(pts):
    """Pontos não dominados (tempo e energia: menor é melhor), ordenados pelo tempo."""
    f = [a for a in pts
         if not any(b["t"] <= a["t"] and b["e"] <= a["e"] and (b["t"] < a["t"] or b["e"] < a["e"])
                    for b in pts)]
    return sorted(f, key=lambda a: (a["t"], a["e"]))


def _perto(da, db):
    return abs(da[0] - db[0]) < DX and abs(da[1] - db[1]) < DY


def agrupar(pts, disp):
    """Reúne (fechamento transitivo) os pontos cujos rótulos se sobreporiam.
    Devolve [(membros, x médio, y médio)]."""
    ordem = sorted(pts, key=lambda a: a["n"])
    pai = {a["n"]: a["n"] for a in ordem}

    def raiz(k):
        while pai[k] != k:
            k = pai[k]
        return k
    for i, a in enumerate(ordem):
        for b in ordem[:i]:
            if _perto(disp[a["n"]], disp[b["n"]]):
                pai[raiz(a["n"])] = raiz(b["n"])
    grupos = {}
    for a in ordem:
        grupos.setdefault(raiz(a["n"]), []).append(a)
    return [(g, sum(a["t"] for a in g) / len(g), sum(a["e"] for a in g) / len(g))
            for g in grupos.values()]


def _cor(g):
    govs = {a["g"] for a in g}
    return COR_GOV[govs.pop()] if len(govs) == 1 else COR_MISTO


def _texto(g):
    nums = [str(a["n"]) for a in sorted(g, key=lambda a: a["n"])]
    return "\n".join(",".join(nums[i:i + 3]) for i in range(0, len(nums), 3))


def _kw_vazado(g, cor):
    return dict(ha="center", va="center", fontsize=FONTE, fontweight="bold", linespacing=1.0,
                color=cor, zorder=5,
                bbox=dict(boxstyle="circle,pad=0.2" if len(g) == 1 else "round,pad=0.2",
                          fc="white", ec=cor, lw=0.8))


def rotulos_completa(ax, fig, pts):
    """Visão completa: rótulos agrupados na posição média de cada grupo."""
    fig.canvas.draw()
    disp = {a["n"]: ax.transData.transform((a["t"], a["e"])) for a in pts}
    for g, x, y in agrupar(pts, disp):
        ax.text(x, y, _texto(g), **_kw_vazado(g, _cor(g)))


def rotulos_ampliacao(ax, fig, pts, front, pref):
    """Ampliação: fronteira com seta até rótulo próprio (fora da linha);
    demais rótulos agrupados na posição do grupo, deslocados só se necessário."""
    fig.canvas.draw()
    rend = fig.canvas.get_renderer()
    T = ax.transData
    Ti = T.inverted()
    pt = fig.dpi / 72.0
    nf = {a["n"] for a in front}
    disp = {a["n"]: T.transform((a["t"], a["e"])) for a in pts}
    axbb = ax.get_window_extent(renderer=rend)

    # amostras (em pixels) da linha da fronteira e dos seus pontos
    lin = []
    for a, b in zip(front, front[1:]):
        pa, pb = disp[a["n"]], disp[b["n"]]
        lin += [(pa[0] + (pb[0] - pa[0]) * k / 60, pa[1] + (pb[1] - pa[1]) * k / 60)
                for k in range(61)]
    lin += [tuple(disp[a["n"]]) for a in front]
    colocados = []

    def livre(bb):
        return (bb.x0 >= axbb.x0 and bb.x1 <= axbb.x1 and bb.y0 >= axbb.y0 and bb.y1 <= axbb.y1
                and not any(bb.overlaps(o) for o in colocados)
                and not any(bb.x0 <= x <= bb.x1 and bb.y0 <= y <= bb.y1 for x, y in lin))

    raios = (16, 24, 34, 46, 60, 76)
    cands_front = [(dx * r, dy * r) for r in raios
                   for dx, dy in ((1, 0.8), (-1, -0.8), (1, -0.8), (-1, 0.8),
                                  (1.3, 0), (-1.3, 0), (0, 1.2), (0, -1.2))]
    cands_fora = [(dx * r, dy * r) for r in raios
                  for dx, dy in ((1.3, 0), (1, -0.8), (0, -1.2), (1, 0.8),
                                 (0, 1.2), (-1.3, 0), (-1, -0.8), (-1, 0.8))]

    def colocar(txt, ancora, kw, seta, da_fronteira, preferidas=None):
        """Posiciona o rótulo; devolve (caixa ocupada, se foi deslocado)."""
        cx, cy = ancora
        cands = list(cands_front if da_fronteira else cands_fora)
        if preferidas:
            cands = [(dx * r, dy * r) for r in raios[:4] for dx, dy in preferidas] + cands
        if not da_fronteira:                       # 1ª tentativa: na própria posição
            t = ax.text(*Ti.transform((cx, cy)), txt, **kw)
            bb = t.get_window_extent(renderer=rend).padded(2)
            if livre(bb):
                return bb, False
            t.remove()
        for dx, dy in cands:
            px, py = cx + dx * pt, cy + dy * pt
            t = ax.text(*Ti.transform((px, py)), txt, **kw)
            bb = t.get_window_extent(renderer=rend).padded(2)
            if livre(bb):
                ax.annotate("", xy=Ti.transform((cx, cy)), xytext=Ti.transform((px, py)),
                            arrowprops=seta, zorder=4)
                return bb, True
            t.remove()
        px, py = cx + cands[0][0] * pt, cy + cands[0][1] * pt   # sem espaço livre
        t = ax.text(*Ti.transform((px, py)), txt, **kw)
        ax.annotate("", xy=Ti.transform((cx, cy)), xytext=Ti.transform((px, py)),
                    arrowprops=seta, zorder=4)
        return t.get_window_extent(renderer=rend), True

    # 1) fronteira: ponto preto sobre a linha + seta até o rótulo
    for a in front:
        ax.scatter(a["t"], a["e"], s=24, color=PRETO, edgecolors=COR_GOV[a["g"]],
                   linewidths=1.2, zorder=6)
    for a in front:
        cor = COR_GOV[a["g"]]
        kw = dict(ha="center", va="center", fontsize=FONTE, fontweight="bold",
                  color="white", zorder=7,
                  bbox=dict(boxstyle="circle,pad=0.2", fc=cor, ec=cor, lw=0.8))
        seta = dict(arrowstyle="-|>", mutation_scale=6, color=PRETO, lw=0.6,
                    shrinkA=6, shrinkB=2.5)
        bb, _ = colocar(str(a["n"]), tuple(disp[a["n"]]), kw, seta, True, pref.get(a["n"]))
        colocados.append(bb)

    # 2) demais rotinas: rótulos agrupados
    fora = [a for a in pts if a["n"] not in nf]
    for g, x, y in agrupar(fora, disp):
        cor = _cor(g)
        seta = dict(arrowstyle="-", color=cor, lw=0.5, shrinkA=6, shrinkB=0)
        bb, moveu = colocar(_texto(g), tuple(T.transform((x, y))), _kw_vazado(g, cor), seta, False)
        if moveu:
            ax.scatter(x, y, s=8, color=cor, zorder=5)
        colocados.append(bb)


def _legenda(fig):
    h = [Line2D([], [], marker="o", linestyle="none", markerfacecolor="white",
                markeredgecolor=COR_GOV["performance"], markersize=6, label="performance"),
         Line2D([], [], marker="o", linestyle="none", markerfacecolor="white",
                markeredgecolor=COR_GOV["powersave"], markersize=6, label="powersave"),
         Line2D([], [], marker="o", linestyle="none", markerfacecolor="white",
                markeredgecolor=COR_MISTO, markersize=6, label="os dois governors"),
         Line2D([], [], color=PRETO, linewidth=1.0, marker="o", markersize=5,
                markerfacecolor=PRETO, label="fronteira de Pareto")]
    fig.legend(handles=h, loc="lower center", ncol=4, frameon=False, fontsize=6.5)


def figura(prog, pts):
    """Monta a figura de um programa a partir dos pontos {t, e, g, n}."""
    front = fronteira(pts)
    extra = [a for a in pts if a["n"] in INCLUIR.get(prog, [])]
    tf = [a["t"] for a in front]
    ef = [a["e"] for a in front]
    wt = tf + [a["t"] for a in extra]
    we = ef + [a["e"] for a in extra]
    st = max(max(wt) - min(wt), 0.05 * min(wt))
    se = max(max(we) - min(we), 0.05 * min(we))
    ct, ce = (min(wt) + max(wt)) / 2, (min(we) + max(we)) / 2
    x0, x1 = ct - st / 2 - 0.14 * st, ct + st / 2 + 0.14 * st
    y0, y1 = ce - se / 2 - 0.14 * se, ce + se / 2 + 0.14 * se

    fig, (a1, a2) = plt.subplots(1, 2, figsize=(6.3, 3.5),
                                 gridspec_kw={"width_ratios": [1.15, 1]})
    xs = [a["t"] for a in pts]
    ys = [a["e"] for a in pts]
    a1.set_xlim(min(xs) - 0.07 * (max(xs) - min(xs)), max(xs) + 0.07 * (max(xs) - min(xs)))
    a1.set_ylim(min(ys) - 0.10 * (max(ys) - min(ys)), max(ys) + 0.08 * (max(ys) - min(ys)))
    mx, my = 0.06 * (x1 - x0), 0.06 * (y1 - y0)
    a2.set_xlim(x0 - mx, x1 + mx)
    a2.set_ylim(y0 - my, y1 + my)
    a2.xaxis.set_major_locator(MaxNLocator(nbins=5))
    a2.yaxis.set_major_locator(MaxNLocator(nbins=6))
    for ax in (a1, a2):
        estilo_eixos(ax)
        ax.set_xlabel("Tempo (s)", fontsize=7, color=TINTA_2)
        ax.plot(tf, ef, color=PRETO, linewidth=1.0, zorder=3)
    a1.add_patch(Rectangle((x0, y0), x1 - x0, y1 - y0, fill=False, ec=TINTA, lw=0.7,
                           ls="--", zorder=3.5))
    a1.set_ylabel("Energia do pacote (kJ)", fontsize=7, color=TINTA_2)
    a1.set_title("Visão completa", fontsize=7, color=TINTA_2)
    a2.set_title("Ampliação da região tracejada", fontsize=7, color=TINTA_2)
    fig.tight_layout(rect=(0, 0.08, 1, 1))

    # retângulo pequeno demais para ser visto: marca a posição com um círculo
    fig.canvas.draw()
    p0 = a1.transData.transform((x0, y0))
    p1 = a1.transData.transform((x1, y1))
    if abs(p1[0] - p0[0]) < 10 and abs(p1[1] - p0[1]) < 10:
        a1.scatter((x0 + x1) / 2, (y0 + y1) / 2, s=260, facecolors="none", edgecolors=TINTA,
                   linewidths=0.7, linestyles="--", zorder=3.5)

    dentro = [a for a in pts if x0 <= a["t"] <= x1 and y0 <= a["e"] <= y1]
    rotulos_completa(a1, fig, [a for a in pts if a not in dentro])
    rotulos_ampliacao(a2, fig, dentro, [a for a in front if a in dentro], PREF.get(prog, {}))
    _legenda(fig)
    return fig


def build(ctx, outdir):
    mpl_setup()
    num = numeracao()
    t = ctx.tidy
    m = t[t["metric"].isin(["tempo_execucao", "energia_pkg"])]
    m = m.pivot_table(index=["profile", "program", "scenario_id", "governor", "threads"],
                      columns="metric", values="mean").reset_index()
    files = []
    for prof in PROFILE_ORDER:
        for prog in PROGRAM_ORDER[prof]:
            d = m[m["program"] == prog]
            if d.empty:
                continue
            pts = [{"t": r.tempo_execucao, "e": r.energia_pkg / 1000.0, "g": r.governor,
                    "n": num[(int(r.threads), r.governor, r.scenario_id)]}
                   for r in d.itertuples()]
            fig = figura(prog, pts)
            base = os.path.join(outdir, f"pareto_{prog}")
            fig.savefig(base + ".pdf")
            fig.savefig(base + ".png", dpi=200)
            plt.close(fig)
            files += [base + ".pdf", base + ".png"]
    return files
