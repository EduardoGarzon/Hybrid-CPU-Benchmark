# -*- coding: utf-8 -*-
"""
Tabela de numeração das configurações nas figuras de Pareto.     Objetivo 1

As figuras da fronteira de Pareto (graphs/g05_pareto.py) identificam cada uma
das 40 configurações de um programa por um número de 1 a 40. Esta tabela é a
legenda desses números: diz a que governor, cenário e número de threads cada
um corresponde. A numeração vem da própria função numeracao() do gráfico, então
tabela e figuras sempre usam os mesmos números.

Linhas:  governor -> cenário (5 cenários por governor).
Colunas: 1, 2, 4 e 8 threads.
Não depende dos dados medidos: é igual para todos os programas.

Tem o mesmo NAME do gráfico ("pareto"): --calc pareto gera as figuras e esta
tabela juntas.

Gera tables/pareto_numeracao.tex (pronto para \\input{}) e .csv.
"""

import pandas as pd

from common import (GOVERNOR_ORDER, SCENARIO_LABEL, SCENARIO_ORDER, THREADS,
                    latex_escape, latex_table)
from graphs.g05_pareto import numeracao

NAME = "pareto"
REQUIRES = []


def build(ctx):
    num = numeracao()
    body, rows = [], []
    for j, gov in enumerate(GOVERNOR_ORDER):
        if j > 0:
            body.append("HLINE")
        for i, sid in enumerate(SCENARIO_ORDER):
            nums = [num[(n, gov, sid)] for n in THREADS]
            body.append(" & ".join([gov if i == 0 else "",
                                    latex_escape(SCENARIO_LABEL[sid])]
                                   + [str(x) for x in nums]))
            for n, x in zip(THREADS, nums):
                rows.append({"numero": x, "governor": gov,
                             "cenario": SCENARIO_LABEL[sid], "threads": n})
    header = [r"\textit{Governor} & Cenário & "
              + " & ".join(rf"{n} \textit{{thread{'s' if n > 1 else ''}}}" for n in THREADS)]
    caption = (r"Numeração das 40 configurações nas figuras da fronteira de Pareto, por "
               r"\textit{governor}, cenário e número de \textit{threads}. A configuração 1 é a "
               r"base (Linux Scheduler, 1 \textit{thread}, \texttt{performance})")
    tex = latex_table(caption, "tab:pareto-numeracao", "ll|cccc", header, body)
    df = pd.DataFrame(rows).sort_values("numero")
    return [("pareto_numeracao", df, tex)]
