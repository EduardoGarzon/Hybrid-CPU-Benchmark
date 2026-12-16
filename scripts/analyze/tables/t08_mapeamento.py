# -*- coding: utf-8 -*-
"""
Tabelas do mapeamento de threads.                       Objetivos 3 e 4

Fonte: raw_map_<prog>.csv das pastas de --threadmap (1 execução por rotina;
1 amostra por segundo com o núcleo e o estado de cada thread; amostra 1
descartada no carregamento). Os percentuais são percentuais das AMOSTRAS
observadas, não uma medição contínua do tempo em cada núcleo.

Estados (ps): R = executando ou pronta para executar; S = dormindo;
D = espera não interrompível (em geral E/S). Numa amostra S/D o núcleo
registrado é só o último em que a thread rodou, por isso as tabelas de
localização (1 a 3) usam apenas as amostras em R.

  mapeamento_pe            Linux Scheduler: % das amostras R em P-cores e E-cores
                           (linhas: programa; colunas: governor x threads)
  mapeamento_pcores        P-cores Only: % das amostras R por P-core; aparecem os
                           núcleos com >= 10% das amostras, os demais somados em "out."
                           (linhas: programa -> governor; colunas: threads)
  mapeamento_ecores        E-cores Only: % das amostras R por grupo de E-cores
                           (G1 = 8-11, G2 = 12-15, G3 = 16-19, G4 = 20-23; cada grupo
                           compartilha um L2)
  mapeamento_estados_<cen> distribuição das amostras nos estados R, S e D (todas as
                           amostras), uma tabela por cenário: s01, s02 e s04

Os CSVs trazem os percentuais sem arredondamento e o nº de amostras usadas
(denominador) em cada célula.
"""

import pandas as pd

from common import (GOVERNOR_ORDER, PROFILE_ORDER, PROGRAM_LABEL, PROGRAM_ORDER,
                    SCENARIO_LABEL, THREADS, latex_escape, latex_table)

NAME = "mapeamento"
REQUIRES = []
USES_TMAP = True

LIMIAR_NUCLEO = 10.0     # % mínima para um P-core aparecer na célula (Tabela 2)
PAD = 0.28               # respiro em cima/embaixo das células (em \normalbaselineskip)
SEM_DADOS = "--"         # configuração sem nenhuma amostra em R
CENARIOS_ESTADOS = ["s01", "s02", "s04"]
ESTADOS = ["R", "S", "D"]

R_TXT = (r" (estado R: \textit{thread} executando ou pronta para executar; "
         r"1 amostra por segundo, 1 execução por configuração)")
CAPTION = {
    "pe": (r"Linux Scheduler: distribuição percentual das amostras em estado R observadas "
           r"em P-cores (P) e E-cores (E), por \textit{governor} e número de \textit{threads}" + R_TXT),
    "pcores": (r"P-cores Only: distribuição percentual das amostras em estado R por P-core, "
               r"destacando os núcleos com pelo menos 10\% das observações (P$n$ = núcleo $n$; "
               r"out. = demais núcleos somados)" + R_TXT),
    "ecores": (r"E-cores Only: distribuição percentual das amostras em estado R entre os "
               r"quatro grupos de E-cores (G1 = núcleos 8--11, G2 = 12--15, G3 = 16--19, "
               r"G4 = 20--23; cada grupo compartilha um cache L2)" + R_TXT),
    "estados": (r"{cen}: distribuição percentual das amostras do mapeamento nos estados R "
                r"(executando ou pronta para executar), S (dormindo) e D (espera não "
                r"interrompível, em geral E/S), por \textit{{governor}} e número de \textit{{threads}} "
                r"(1 amostra por segundo, 1 execução por configuração)"),
}


# ---------------------------------------------------------------------------
# Células (tabular aninhado com respiro em cima e embaixo)
# ---------------------------------------------------------------------------
def celula(linhas):
    """Célula com várias linhas e respiro em cima/embaixo -> (tex, nº de linhas)."""
    topo = r"\rule{0pt}{\dimexpr0.7\normalbaselineskip+%.2f\normalbaselineskip\relax}" % PAD
    base = r"\rule[-\dimexpr0.3\normalbaselineskip+%.2f\normalbaselineskip\relax]{0pt}{0pt}" % PAD
    linhas = list(linhas)
    linhas[0] = topo + linhas[0]
    linhas[-1] = linhas[-1] + base
    return (r"\begin{tabular}[c]{@{}c@{}}" + r" \\ ".join(linhas) + r"\end{tabular}",
            len(linhas))


def empilha(itens, por_linha, primeira=None):
    """Itens em linhas de 'por_linha'; a 1ª linha pode ter 'primeira' itens."""
    primeira = primeira or por_linha
    resto = itens[primeira:]
    return ([" ".join(itens[:primeira])]
            + [" ".join(resto[i:i + por_linha]) for i in range(0, len(resto), por_linha)])


def nome_empilhado(texto, k, linhas_1a):
    """Nome em negrito, uma palavra por linha, centralizado no bloco de 2 linhas
    (programa -> governor). Vai na 2ª linha, erguido em meia altura da 1ª."""
    if k != 1:
        return ""
    meia = (linhas_1a + 2 * PAD) / 2
    partes = r" \\ ".join(r"\textbf{" + latex_escape(w) + "}" for w in texto.split())
    return (r"\raisebox{%.2f\normalbaselineskip}[0pt][0pt]{\begin{tabular}[c]{@{}l@{}}" % meia
            + partes + r"\end{tabular}}")


def f0(x):
    return f"{x:.0f}"


def pct(serie):
    return serie.value_counts(normalize=True) * 100


def rotina(mapa, cen, gov, n, so_r):
    g = mapa[(mapa["scenario_id"] == cen) & (mapa["governor"] == gov) & (mapa["threads"] == n)]
    return g[g["state"] == "R"] if so_r else g


# ---------------------------------------------------------------------------
# Conteúdo de cada tabela: devolve (linhas da célula, itens para o CSV)
# ---------------------------------------------------------------------------
def cel_pe(mapa, gov, n):
    g = rotina(mapa, "s01", gov, n, True)
    if g.empty:
        return [SEM_DADOS], [], 0
    e = float((g["cpu_id"] >= 8).mean() * 100)
    return [f"P {f0(100 - e)}", f"E {f0(e)}"], [("P-cores", 100 - e), ("E-cores", e)], len(g)


def cel_pcores(mapa, gov, n):
    g = rotina(mapa, "s02", gov, n, True)
    if g.empty:
        return [SEM_DADOS], [], 0
    p = pct(g["cpu_id"]).sort_values(ascending=False)
    top = p[p >= LIMIAR_NUCLEO]
    itens = [f"P{int(c)} {f0(v)}" for c, v in top.items()]
    resto = float(100 - top.sum())
    if resto >= 0.5:
        itens.append(f"out. {f0(resto)}")
    if n in (2, 4):
        linhas = empilha(itens, 3, primeira=2)
    else:
        linhas = empilha(itens, 4 if n == 8 else 2)
    csv = [(f"P{int(c)}", float(v)) for c, v in p.items()]
    return linhas, csv, len(g)


def cel_ecores(mapa, gov, n):
    g = rotina(mapa, "s04", gov, n, True)
    if g.empty:
        return [SEM_DADOS], [], 0
    p = pct((g["cpu_id"] - 8) // 4 + 1).reindex([1, 2, 3, 4], fill_value=0)
    itens = [f"G{k} {f0(v)}" for k, v in p.items()]
    return empilha(itens, 2), [(f"G{k}", float(v)) for k, v in p.items()], len(g)


def cel_estados(cen):
    def fn(mapa, gov, n):
        g = rotina(mapa, cen, gov, n, False)
        if g.empty:
            return [SEM_DADOS], [], 0
        v = pct(g["state"])
        csv = [(e, float(v.get(e, 0))) for e in ESTADOS]
        outros = float(100 - sum(x for _, x in csv))
        if outros > 0:
            csv.append(("outros", outros))
        return empilha([f"{e} {f0(v.get(e, 0))}" for e in ESTADOS], 1), csv, len(g)
    return fn


# ---------------------------------------------------------------------------
# Montagem
# ---------------------------------------------------------------------------
def _programas(ctx):
    disp = set(ctx.tmap.programas())
    return [(prof, p) for prof in PROFILE_ORDER for p in PROGRAM_ORDER[prof] if p in disp]


def _csv_rows(rows, prog, cen, gov, n, itens, n_amostras):
    for item, v in itens:
        rows.append({"programa": PROGRAM_LABEL[prog], "cenario": SCENARIO_LABEL[cen],
                     "governor": gov, "threads": n, "item": item, "pct_amostras": v,
                     "n_amostras": n_amostras})


def tabela_larga(ctx, fn, cen, caption, label, tabcolsep):
    """Linhas: programa; colunas: governor x threads (Tabelas 1 e 4)."""
    body, rows = [], []
    for i, (prof, prog) in enumerate(_programas(ctx)):
        if i:
            body.append("HLINE")
        mapa = ctx.tmap.get(prog).mapa
        cells = []
        for gov in GOVERNOR_ORDER:
            for n in THREADS:
                linhas, itens, na = fn(mapa, gov, n)
                cells.append(celula(linhas)[0])
                _csv_rows(rows, prog, cen, gov, n, itens, na)
        body.append(" & ".join([latex_escape(PROGRAM_LABEL[prog])] + cells))
    header = [r" & \multicolumn{4}{c|}{performance} & \multicolumn{4}{c}{powersave}",
              r"Programa & " + " & ".join(["1", "2", "4", "8"] * 2)]
    tex = latex_table(caption, label, "l|cccc|cccc", header, body, tabcolsep=tabcolsep)
    return pd.DataFrame(rows), tex


def tabela_gov(ctx, fn, cen, caption, label, tabcolsep):
    """Linhas: programa -> governor; colunas: threads (Tabelas 2 e 3)."""
    body, rows = [], []
    for i, (prof, prog) in enumerate(_programas(ctx)):
        if i:
            body.append("HLINE")
        mapa = ctx.tmap.get(prog).mapa
        n_1a = 1
        for j, gov in enumerate(GOVERNOR_ORDER):
            cels = []
            for n in THREADS:
                linhas, itens, na = fn(mapa, gov, n)
                cels.append(celula(linhas))
                _csv_rows(rows, prog, cen, gov, n, itens, na)
            if j == 0:
                n_1a = max(c[1] for c in cels)
            linha = " & ".join([nome_empilhado(PROGRAM_LABEL[prog], j, n_1a), gov]
                               + [c[0] for c in cels])
            body.append((r"\cline{2-6} " if j > 0 else "") + linha)
    header = [r"Programa & \textit{Governor} & 1 \textit{thread} & 2 \textit{threads} & "
              r"4 \textit{threads} & 8 \textit{threads}"]
    tex = latex_table(caption, label, "l|l|cccc", header, body, tabcolsep=tabcolsep)
    return pd.DataFrame(rows), tex


def build(ctx):
    out = []
    df, tex = tabela_larga(ctx, cel_pe, "s01", CAPTION["pe"], "tab:mapeamento-pe", "5pt")
    out.append(("mapeamento_pe", df, tex))
    df, tex = tabela_gov(ctx, cel_pcores, "s02", CAPTION["pcores"], "tab:mapeamento-pcores",
                         "2.5pt")
    out.append(("mapeamento_pcores", df, tex))
    df, tex = tabela_gov(ctx, cel_ecores, "s04", CAPTION["ecores"], "tab:mapeamento-ecores",
                         "4pt")
    out.append(("mapeamento_ecores", df, tex))
    for cen in CENARIOS_ESTADOS:
        df, tex = tabela_larga(ctx, cel_estados(cen), cen,
                               CAPTION["estados"].format(cen=SCENARIO_LABEL[cen]),
                               f"tab:mapeamento-estados-{cen}", "5pt")
        out.append((f"mapeamento_estados_{cen}", df, tex))
    return out
