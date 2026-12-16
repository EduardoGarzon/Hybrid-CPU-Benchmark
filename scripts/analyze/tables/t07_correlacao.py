# -*- coding: utf-8 -*-
"""
Tabela de correlação (Spearman) — uma por classe.      Objetivo 5

Resume, por programa, os rho calculados nas configurações (cada rho usa as 30
execuções de UMA configuração; ver m08_correlacao).
Linhas: 2 por programa (nome em negrito, centralizado no bloco):
  Mediana de rho      mediana dos rho calculados nas configurações
  |rho| >= 0,60       nº de configurações com |rho| >= 0,60 / nº de
                      configurações em que rho pôde ser calculado
Colunas: Tempo x Energia, IPC P, IPC E, Miss P, Miss E, Freq., Migr.
  Denominador: configurações com status "calculado". Ficam fora as de PMU não
  medida no cenário (base de 24 nas colunas P e E) e as de métrica constante
  (ex.: migrações nos cenários Pinned).
Limiar 0,60 = início da faixa "forte" (0,60–0,79) na classificação de
Evans (1996), usada na Seção 3.9 da monografia. É um indicador descritivo,
não teste de significância.

Fonte: metrics/correlacao.csv.
Gera tables/correlacao_<classe>.tex e .csv (mediana em precisão completa e as
contagens: fortes, calculadas, base com PMU medida, indefinidas).
"""

import numpy as np
import pandas as pd

from common import (PROFILE_TEX, PROFILE_ORDER, PROGRAM_LABEL, PROGRAM_ORDER, fmt,
                    latex_table, nome_bloco)

NAME = "correlacao"
REQUIRES = ["correlacao"]

LIMIAR = 0.60
PARES = [("energia", "Energia"), ("ipc_p", "IPC P"), ("ipc_e", "IPC E"),
         ("miss_p", r"\textit{Miss} P"), ("miss_e", r"\textit{Miss} E"), ("freq", "Freq."), ("migr", "Migr.")]


def resumo(d):
    """Mediana, nº de fortes, nº calculadas, base (PMU medida) e indefinidas."""
    calc = d[d["status"] == "calculado"]["rho"].astype(float).values
    base = int((d["status"] != "pmu_nao_medida").sum())
    med = float(np.median(calc)) if len(calc) else None
    fortes = int((np.abs(calc) >= LIMIAR).sum())
    return med, fortes, len(calc), base, base - len(calc)


def build(ctx):
    co = ctx.metrics["correlacao"]
    out = []
    for prof in PROFILE_ORDER:
        d = co[co["profile"] == prof]
        if d.empty:
            continue
        body, rows_csv = [], []
        progs = [p for p in PROGRAM_ORDER[prof] if p in set(d["program"])]
        for i, prog in enumerate(progs):
            if i > 0:
                body.append("HLINE")
            meds, conts = [], []
            for par, rot in PARES:
                med, fortes, n, base, indef = resumo(d[(d["program"] == prog) & (d["par"] == par)])
                meds.append(fmt(med, 2))
                conts.append(f"{fortes}/{n}" if n else "")
                rows_csv.append({"programa": PROGRAM_LABEL[prog], "par": f"Tempo x {rot}",
                                 "mediana_rho": med, "n_fortes": fortes, "n_calculadas": n,
                                 "n_base": base, "n_indefinidas": indef})
            body.append(" & ".join([nome_bloco(PROGRAM_LABEL[prog], 2, 0),
                                    r"Mediana de $\rho$"] + meds))
            body.append(" & ".join([nome_bloco(PROGRAM_LABEL[prog], 2, 1),
                                    r"$|\rho| \geq 0{,}60$"] + conts))
        header = [r" & & \multicolumn{7}{c}{Tempo de execução $\times$}",
                  r"Programa & & " + " & ".join(rot for _, rot in PARES)]
        caption = (r"Correlação de Spearman ($\rho$) entre o tempo de execução e as demais "
                   r"métricas, calculada com as 30 execuções de cada configuração dos programas "
                   f"{PROFILE_TEX[prof]}. "
                   r"Para cada programa: mediana de $\rho$ entre as configurações e número de "
                   r"configurações com $|\rho| \geq 0{,}60$ / número de configurações em que "
                   r"$\rho$ pôde ser calculado")
        tex = latex_table(caption, f"tab:correlacao-{prof}", "l|l|rrrrrrr", header, body,
                          tabcolsep="4pt")
        out.append((f"correlacao_{prof}", pd.DataFrame(rows_csv), tex))
    return out
