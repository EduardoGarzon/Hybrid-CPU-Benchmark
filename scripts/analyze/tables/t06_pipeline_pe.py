# -*- coding: utf-8 -*-
"""
Tabela P-core x E-core — uma por classe.              Objetivo 2

Linhas: programa -> governor -> threads (1, 2, 4, 8). O nome do programa fica
na 1ª coluna, em negrito, centralizado verticalmente no seu bloco de 8 linhas
(common.nome_bloco).
Colunas, para os pares Pinned (P-cores Pinned x E-cores Pinned) e Only
(P-cores Only x E-cores Only):
  Tempo E ÷ P   quantas vezes o E-core é mais lento
  IPC P ÷ E     quantas vezes o P-core faz mais trabalho por ciclo (pipeline)
  Freq. P ÷ E   quantas vezes o relógio do P-core é mais rápido
Casas: 2.

Fonte: metrics/pipeline_pe.csv (cálculo m07_pipeline_pe).

Gera tables/pipeline_pe_<classe>.tex (pronto para \\input{}) e .csv (razões
em precisão completa).
"""

import pandas as pd

from common import (GOVERNOR_ORDER, PROFILE_TEX, PROFILE_ORDER, PROGRAM_LABEL,
                    PROGRAM_ORDER, THREADS, fmt, latex_table, nome_bloco)

NAME = "pipeline_pe"
REQUIRES = ["pipeline_pe"]

PARES = ["pinned", "only"]
RAZOES = ["razao_tempo_e_p", "razao_ipc_p_e", "razao_freq_p_e"]
N_LINHAS = len(GOVERNOR_ORDER) * len(THREADS)     # 8 linhas por programa


def build(ctx):
    d_all = ctx.metrics["pipeline_pe"]
    out = []
    for prof in PROFILE_ORDER:
        d = d_all[d_all["profile"] == prof]
        if d.empty:
            continue
        body, rows_csv = [], []
        progs = [p for p in PROGRAM_ORDER[prof] if p in set(d["program"])]
        for i, prog in enumerate(progs):
            if i > 0:
                body.append("HLINE")
            k = 0  # posição da linha dentro do bloco do programa
            for gov in GOVERNOR_ORDER:
                for j, n in enumerate(THREADS):
                    cells = []
                    row = {"programa": PROGRAM_LABEL[prog], "governor": gov, "threads": n}
                    for par in PARES:
                        r = d[(d["program"] == prog) & (d["governor"] == gov)
                              & (d["threads"] == n) & (d["par"] == par)]
                        for col in RAZOES:
                            v = r[col].iloc[0] if not r.empty else None
                            cells.append(fmt(v, 2))
                            row[f"{par}_{col}"] = v
                    nome = nome_bloco(PROGRAM_LABEL[prog], N_LINHAS, k)
                    body.append(" & ".join([nome, gov if j == 0 else "", str(n)] + cells))
                    k += 1
                    rows_csv.append(row)
        header = [r" & & & \multicolumn{3}{c|}{Pinned (P $\times$ E)}"
                  r" & \multicolumn{3}{c}{Only (P $\times$ E)}",
                  r"Programa & \textit{Governor} & \textit{Threads} & Tempo & IPC & Freq. & Tempo & IPC & Freq.",
                  r" & & & E $\div$ P & P $\div$ E & P $\div$ E & E $\div$ P & P $\div$ E & P $\div$ E"]
        caption = (f"Comparação entre P-cores e E-cores dos programas {PROFILE_TEX[prof]}: "
                   r"razões de tempo (E $\div$ P), de IPC (P $\div$ E) e de frequência "
                   r"(P $\div$ E)")
        tex = latex_table(caption, f"tab:pipeline-pe-{prof}", "l|ll|rrr|rrr", header, body)
        out.append((f"pipeline_pe_{prof}", pd.DataFrame(rows_csv), tex))
    return out
