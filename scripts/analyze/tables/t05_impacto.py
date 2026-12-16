# -*- coding: utf-8 -*-
"""
Tabela de impacto — uma por CLASSE.                   Objetivo 1 (apoia o 7)

Para cada programa da classe (título em negrito), 4 linhas:
  Base           Linux Scheduler, 1 thread, performance (referência dos Δ)
  Menor tempo    rotina de menor tempo médio
  Menor energia  rotina de menor energia média do pacote
  Menor EDP      rotina de menor EDP (energia média x tempo médio)
As três aparecem sempre, mesmo quando coincidem na mesma rotina.

Colunas: Cenário, Threads, Governor;
         Tempo (s) e Energia (kJ): "média (CV %)";
         ΔT e ΔE (%): diferença em relação à Base ("--" na própria Base);
         EDP (kJ·s): energia média x tempo médio.
Casas:   tempo 1; energia 2; Δ 1; EDP 2; CV 1.

Fonte: metrics/impacto.csv (cálculo m06_impacto).

Gera tables/impacto_<classe>.tex (pronto para \\input{}) e .csv (precisão
completa; energia em kJ, EDP em kJ·s). O CSV traz também a frequência e a
temperatura máxima de cada rotina, que não aparecem na tabela da monografia.
"""

import pandas as pd

from common import (PROFILE_TEX, PROFILE_ORDER, PROGRAM_LABEL, PROGRAM_ORDER,
                    SCENARIO_LABEL, fmt, latex_escape, latex_table)

NAME = "impacto"
REQUIRES = ["impacto"]

CRITERIO_LABEL = {"base": "Base", "rapida": "Menor tempo", "economica": "Menor energia",
                  "equilibrada": "Menor EDP"}
N_COLS = 9


def _md(m, d, div, nd):
    if m != m:
        return ""
    return fmt(m / div, nd) + (f" ({fmt(d, 1)})" if d == d else "")


def build(ctx):
    imp = ctx.metrics["impacto"]
    out = []
    for prof in PROFILE_ORDER:
        d = imp[imp["profile"] == prof]
        if d.empty:
            continue
        body, rows_csv = [], []
        progs = [p for p in PROGRAM_ORDER[prof] if p in set(d["program"])]
        for i, prog in enumerate(progs):
            if i > 0:
                body.append("HLINE")
            body.append(rf"\multicolumn{{{N_COLS}}}{{l}}{{\textbf{{"
                        f"{latex_escape(PROGRAM_LABEL[prog])}}}}}")
            for _, r in d[d["program"] == prog].iterrows():
                base = r["criterio"] == "base"
                dt = "--" if base else fmt(r["delta_tempo_pct"], 1)
                de = "--" if base else fmt(r["delta_energia_pct"], 1)
                body.append(" & ".join([
                    CRITERIO_LABEL[r["criterio"]], latex_escape(SCENARIO_LABEL[r["scenario_id"]]),
                    str(int(r["threads"])), r["governor"],
                    _md(r["tempo_media_s"], r["tempo_cv_pct"], 1.0, 1),
                    _md(r["energia_media_j"], r["energia_cv_pct"], 1000.0, 2),
                    dt, de, fmt(r["edp_js"] / 1000.0, 2)]))
                rows_csv.append({
                    "programa": PROGRAM_LABEL[prog], "criterio": CRITERIO_LABEL[r["criterio"]],
                    "cenario": SCENARIO_LABEL[r["scenario_id"]], "threads": int(r["threads"]),
                    "governor": r["governor"],
                    "tempo_s": r["tempo_media_s"], "tempo_cv_pct": r["tempo_cv_pct"],
                    "energia_kj": r["energia_media_j"] / 1000.0,
                    "energia_cv_pct": r["energia_cv_pct"],
                    "delta_tempo_pct": r["delta_tempo_pct"],
                    "delta_energia_pct": r["delta_energia_pct"],
                    "freq_ghz": r["freq_media_mhz"] / 1000.0, "freq_cv_pct": r["freq_cv_pct"],
                    "temp_max_c": r["temp_max_media_c"], "temp_max_dp_c": r["temp_max_dp_c"],
                    "edp_kjs": r["edp_js"] / 1000.0})
        header = [r"Critério & Cenário & \textit{Thr.} & \textit{Governor} & Tempo & Energia"
                  r" & $\Delta$T & $\Delta$E & EDP",
                  r" & & & & (s) & (kJ) & (\%) & (\%) & (kJ$\cdot$s)"]
        caption = (r"Configurações de menor tempo, de menor energia e de menor EDP dos "
                   rf"programas {PROFILE_TEX[prof]}; $\Delta$T e $\Delta$E em relação à base "
                   r"serial (Linux Scheduler, 1 \textit{thread}, \texttt{performance}). "
                   r"Tempo e energia: média (CV em \%); EDP: energia média $\times$ tempo "
                   r"médio, em kJ$\cdot$s")
        tex = latex_table(caption, f"tab:impacto-{prof}", "llll|rr|rr|r", header, body,
                          tabcolsep="5pt")
        out.append((f"impacto_{prof}", pd.DataFrame(rows_csv), tex))
    return out
