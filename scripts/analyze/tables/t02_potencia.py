# -*- coding: utf-8 -*-
"""
Tabela de potência média do pacote — uma por classe.   Objetivos 7, 4 e 1

Mesmo formato da tabela de speedup:
Linhas:  programa x cenário (os 5 cenários).
Colunas: para cada governor -> P1, P2, P4, P8 = potência média do pacote (W)
         com 1, 2, 4 e 8 threads.
Fonte:   metrics/potencia.csv (cálculo m02_potencia), coluna potencia_pkg_w.

Gera tables/potencia_<classe>.tex (pronto para \\input{}) e .csv (os mesmos
valores exibidos, arredondados a 1 casa).
"""

import pandas as pd

from common import (GOVERNOR_ORDER, PROFILE_TEX, PROFILE_ORDER,
                    PROGRAM_LABEL, PROGRAM_ORDER, SCENARIO_LABEL,
                    SCENARIO_ORDER, THREADS, fmt, latex_escape, latex_table)

NAME = "potencia"
REQUIRES = ["potencia"]
ND = 1


def build(ctx):
    pw = ctx.metrics["potencia"]
    out = []
    for prof in PROFILE_ORDER:
        d = pw[pw["profile"] == prof]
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
                    for n in THREADS:
                        v = g["potencia_pkg_w"].get(n)
                        row[f"{gov}_P{n}"] = round(v, ND) if v is not None else None
                        cells.append(fmt(v, ND))
                rows_csv.append(row)
                nome = latex_escape(PROGRAM_LABEL[prog]) if j == 0 else ""
                body.append(" & ".join([nome, latex_escape(SCENARIO_LABEL[sid])] + cells))

        header = [
            r" & & \multicolumn{4}{c}{performance} & \multicolumn{4}{c}{powersave}",
            r"Programa & Cenário & $P_1$ & $P_2$ & $P_4$ & $P_8$ "
            r"& $P_1$ & $P_2$ & $P_4$ & $P_8$",
        ]
        caption = (f"Potência média do pacote ($P_n$, em W, com $n$ \\textit{{threads}}) "
                   f"dos programas {PROFILE_TEX[prof]}")
        tex = latex_table(caption, f"tab:potencia-{prof}", "llcccc|cccc",
                          header, body)
        out.append((f"potencia_{prof}", pd.DataFrame(rows_csv), tex))
    return out
