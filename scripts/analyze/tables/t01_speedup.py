# -*- coding: utf-8 -*-
"""
Tabela de speedup e eficiência — uma por classe.     Objetivos 6 e 1

Linhas:  programa x cenário (os 5 cenários).
Colunas: para cada governor -> T1 (tempo médio com 1 thread, em s: a base do
         speedup daquela linha), S2, S4, S8 (speedup com 2, 4, 8 threads) e
         E8 (eficiência com 8 threads).
Fonte:   metrics/speedup.csv (cálculo m01_speedup): tempo_s (threads = 1),
         speedup, eficiencia.

Gera tables/speedup_<classe>.tex (pronto para \\input{}) e .csv (os mesmos
valores exibidos: T1 com 1 casa, S e E com 2 casas).
"""

import pandas as pd

from common import (GOVERNOR_ORDER, PROFILE_TEX, PROFILE_ORDER,
                    PROGRAM_LABEL, PROGRAM_ORDER, SCENARIO_LABEL,
                    SCENARIO_ORDER, fmt, latex_escape, latex_table)

NAME = "speedup"
REQUIRES = ["speedup"]
ND = 2      # casas de S e E
ND_T = 1    # casas de T1 (s)


def build(ctx):
    sp = ctx.metrics["speedup"]
    out = []
    for prof in PROFILE_ORDER:
        d = sp[sp["profile"] == prof]
        if d.empty:
            continue
        rows_csv, body = [], []
        progs = [p for p in PROGRAM_ORDER[prof] if p in set(d["program"])]
        for i, prog in enumerate(progs):
            if i > 0:
                body.append("HLINE")
            for j, sid in enumerate(SCENARIO_ORDER):
                row = {"programa": PROGRAM_LABEL[prog], "cenario": SCENARIO_LABEL[sid]}
                cells = []
                for gov in GOVERNOR_ORDER:
                    g = d[(d["program"] == prog) & (d["scenario_id"] == sid)
                          & (d["governor"] == gov)].set_index("threads")
                    t1 = g["tempo_s"].get(1)      # base do speedup (1 thread)
                    row[f"{gov}_T1_s"] = round(t1, ND_T) if t1 is not None else None
                    cells.append(fmt(t1, ND_T))
                    for n in (2, 4, 8):
                        v = g["speedup"].get(n)
                        row[f"{gov}_S{n}"] = round(v, ND) if v is not None else None
                        cells.append(fmt(v, ND))
                    v = g["eficiencia"].get(8)
                    row[f"{gov}_E8"] = round(v, ND) if v is not None else None
                    cells.append(fmt(v, ND))
                rows_csv.append(row)
                nome = latex_escape(PROGRAM_LABEL[prog]) if j == 0 else ""
                body.append(" & ".join([nome, latex_escape(SCENARIO_LABEL[sid])] + cells))

        header = [
            r" & & \multicolumn{5}{c}{performance} & \multicolumn{5}{c}{powersave}",
            r"Programa & Cenário & $T_1$ (s) & $S_2$ & $S_4$ & $S_8$ & $E_8$ "
            r"& $T_1$ (s) & $S_2$ & $S_4$ & $S_8$ & $E_8$",
        ]
        caption = (f"Tempo com 1 \\textit{{thread}} ($T_1$, base do \\textit{{speedup}}), "
                   f"\\textit{{speedup}} ($S_n$) e eficiência com 8 \\textit{{threads}} ($E_8$) "
                   f"dos programas {PROFILE_TEX[prof]}")
        tex = latex_table(caption, f"tab:speedup-{prof}", "llccccc|ccccc",
                          header, body, tabcolsep="4pt")
        out.append((f"speedup_{prof}", pd.DataFrame(rows_csv), tex))
    return out
