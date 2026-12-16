# -*- coding: utf-8 -*-
"""
Tabela resumo — uma por PROGRAMA (9 ao todo).         Objetivo 1

Retrato completo de cada programa: as 40 rotinas, sem omitir nada.
Linhas:  threads -> governor -> cenário (1, 2, 4, 8 threads; performance,
         powersave; os 5 cenários).
Colunas: Tempo (s), Energia do pacote (kJ), Frequência (GHz): "média (CV %)"
         Temp. média (°C), Temp. máx. (°C): "média (desvio-padrão em °C)"
         (temperatura não tem CV: °C não tem zero verdadeiro).
Casas:   tempo 1; energia 2; frequência 2; temperaturas 1; CV e DP 1.

Fonte: metrics/resumo.csv (cálculo m05_resumo), que copia o tidy.

Gera tables/resumo_<programa>.tex (pronto para \\input{}) e .csv (média e
CV/DP em precisão completa; energia em kJ e frequência em GHz, como exibidas).
"""

import pandas as pd

from common import (GOVERNOR_ORDER, PROFILE_ORDER, PROGRAM_LABEL, PROGRAM_ORDER,
                    SCENARIO_LABEL, SCENARIO_ORDER, THREADS, fmt, latex_escape,
                    latex_table)

NAME = "resumo"
REQUIRES = ["resumo"]

# (rótulo CSV, coluna média, coluna dispersão, divisor, casas da média)
COLUNAS = [
    ("tempo_s", "tempo_media_s", "tempo_cv_pct", 1.0, 1),
    ("energia_kj", "energia_media_j", "energia_cv_pct", 1000.0, 2),
    ("freq_ghz", "freq_media_mhz", "freq_cv_pct", 1000.0, 2),
    ("temp_media_c", "temp_media_c", "temp_dp_c", 1.0, 1),
    ("temp_max_c", "temp_max_media_c", "temp_max_dp_c", 1.0, 1),
]


def celula(r, col_m, col_d, div, nd):
    """'média (dispersão)'; vazio se não houver média."""
    m, d = r[col_m], r[col_d]
    if m != m:
        return ""
    return fmt(m / div, nd) + (f" ({fmt(d, 1)})" if d == d else "")


def build(ctx):
    rs = ctx.metrics["resumo"]
    out = []
    for prof in PROFILE_ORDER:
        for prog in PROGRAM_ORDER[prof]:
            d = rs[rs["program"] == prog]
            if d.empty:
                continue
            body, rows_csv = [], []
            for i, n in enumerate(THREADS):
                if i > 0:
                    body.append("HLINE")
                first_n = True
                for gov in GOVERNOR_ORDER:
                    first_g = True
                    for sid in SCENARIO_ORDER:
                        g = d[(d["threads"] == n) & (d["governor"] == gov)
                              & (d["scenario_id"] == sid)]
                        row = {"programa": PROGRAM_LABEL[prog], "threads": n,
                               "governor": gov, "cenario": SCENARIO_LABEL[sid]}
                        cells = []
                        for rot, cm, cd, div, nd in COLUNAS:
                            if g.empty:
                                cells.append("")
                                row[rot] = row[rot + "_disp"] = None
                                continue
                            r = g.iloc[0]
                            cells.append(celula(r, cm, cd, div, nd))
                            row[rot] = r[cm] / div
                            row[rot + "_disp"] = r[cd]
                        body.append(" & ".join([str(n) if first_n else "",
                                                gov if first_g else "",
                                                latex_escape(SCENARIO_LABEL[sid])] + cells))
                        rows_csv.append(row)
                        first_n = first_g = False
            header = [r"\textit{Threads} & \textit{Governor} & Cenário & Tempo & Energia & Frequência"
                      r" & Temp. média & Temp. máx.",
                      r" & & & (s) & (kJ) & (GHz) & (°C) & (°C)"]
            caption = (f"Resumo das métricas de desempenho e energia do "
                       f"{latex_escape(PROGRAM_LABEL[prog])} por número de \\textit{{threads}}, "
                       f"\\textit{{governor}} e cenário. Células: média (CV em \\%); nas temperaturas, "
                       f"média (desvio-padrão em °C)")
            tex = latex_table(caption, f"tab:resumo-{prog}", "lll|rrrrr", header, body,
                              tabcolsep="3pt")
            out.append((f"resumo_{prog}", pd.DataFrame(rows_csv), tex))
    return out
