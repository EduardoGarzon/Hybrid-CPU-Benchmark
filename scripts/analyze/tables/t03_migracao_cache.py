# -*- coding: utf-8 -*-
"""
Tabelas do Objetivo 3 (e apoio ao 2) — 4 por classe, uma por métrica.

  migracao_cache_<classe>_tempo      Tempo de execução (s)
  migracao_cache_<classe>_migracoes  Migrações por segundo
  migracao_cache_<classe>_cache_miss Taxa de cache miss (%)
  migracao_cache_<classe>_ipc        IPC

Formato (igual às tabelas de speedup e potência):
  Linhas:  programa -> governor -> cenário
           tempo e migrações: os 5 cenários
           cache miss e IPC:  Linux Scheduler (P), P-cores Only, P-cores Pinned,
                              Linux Scheduler (E)*, E-cores Only, E-cores Pinned
                              (P e E em linhas separadas: são PMUs diferentes)
  Colunas: 1, 2, 4 e 8 threads.
  Célula:  média (CV %) das 30 execuções.
           Nas migrações, a média é migrações por segundo e o CV é o da
           contagem de migrações por execução.

Nada é omitido: todas as threads, governors e cenários aparecem. As linhas
'(E)*' do Linux Scheduler usam a PMU de E-core, que nesse cenário é
extrapolada pelo perf — a nota abaixo da tabela registra isso.

Fonte: metrics/migracao_cache.csv (cálculo m04_migracao_cache).
"""

import pandas as pd

from common import (GOVERNOR_ORDER, PROFILE_TEX, PROFILE_ORDER,
                    PROGRAM_LABEL, PROGRAM_ORDER, SCENARIO_LABEL, SCENARIO_ORDER,
                    THREADS, fmt, latex_escape, latex_table)

NAME = "migracao_cache"
REQUIRES = ["migracao_cache"]

NOTA_E = (r"* Linux Scheduler (E): contadores da PMU de E-cores, estimados pelo "
          r"\texttt{perf} por extrapolação a partir do curto tempo que as \textit{threads} "
          r"passam em E-cores.")

CEN_5 = [(s, SCENARIO_LABEL[s]) for s in SCENARIO_ORDER]
CEN_PMU = [("s01", "Linux Scheduler (P)", "p"), ("s02", SCENARIO_LABEL["s02"], "p"),
           ("s03", SCENARIO_LABEL["s03"], "p"), ("s01", "Linux Scheduler (E)*", "e"),
           ("s04", SCENARIO_LABEL["s04"], "e"), ("s05", SCENARIO_LABEL["s05"], "e")]


def _nd_migr(v):
    return 0 if v >= 100 else (1 if v >= 1 else 2)


# id -> (título, linhas [(sid, rótulo, pmu|None)], col_media, col_cv, casas, nota)
TABELAS = {
    "tempo": ("Tempo de execução (s)", [(s, l, None) for s, l in CEN_5],
              "tempo_media_s", "tempo_cv_pct", lambda v: 1, None),
    "migracoes": ("Migrações por segundo", [(s, l, None) for s, l in CEN_5],
                  "migracoes_por_s", "migracoes_cv_pct", _nd_migr, None),
    "cache_miss": ("Taxa de \\textit{cache miss} (\\%)", CEN_PMU,
                   "miss_{pmu}_media_pct", "miss_{pmu}_cv_pct", lambda v: 2, NOTA_E),
    "ipc": ("IPC", CEN_PMU, "ipc_{pmu}_media", "ipc_{pmu}_cv_pct", lambda v: 2, NOTA_E),
}


def _celula(r, col_m, col_cv, nd):
    if r is None:
        return "", None, None
    m, cv = r[col_m], r[col_cv]
    if m != m:  # NaN
        return "", None, None
    txt = fmt(m, nd(m)) + (f" ({fmt(cv, 1)})" if cv == cv else "")
    return txt, m, cv


def build(ctx):
    mc = ctx.metrics["migracao_cache"]
    out = []
    for prof in PROFILE_ORDER:
        d = mc[mc["profile"] == prof]
        if d.empty:
            continue
        progs = [p for p in PROGRAM_ORDER[prof] if p in set(d["program"])]
        for tid, (titulo, linhas, cm, ccv, nd, nota) in TABELAS.items():
            body, rows_csv = [], []
            for i, prog in enumerate(progs):
                if i > 0:
                    body.append("HLINE")
                first_prog = True
                for gov in GOVERNOR_ORDER:
                    first_gov = True
                    for sid, rotulo, pmu in linhas:
                        col_m = cm.format(pmu=pmu) if pmu else cm
                        col_cv = ccv.format(pmu=pmu) if pmu else ccv
                        g = d[(d["program"] == prog) & (d["governor"] == gov)
                              & (d["scenario_id"] == sid)].set_index("threads")
                        cells, row = [], {"programa": PROGRAM_LABEL[prog],
                                          "governor": gov, "cenario": rotulo}
                        for n in THREADS:
                            r = g.loc[n] if n in g.index else None
                            txt, m, cv = _celula(r, col_m, col_cv, nd)
                            cells.append(txt)
                            row[f"media_{n}t"] = m
                            row[f"cv_{n}t"] = cv
                        body.append(" & ".join([
                            latex_escape(PROGRAM_LABEL[prog]) if first_prog else "",
                            gov if first_gov else "", latex_escape(rotulo)] + cells))
                        rows_csv.append(row)
                        first_prog = first_gov = False
            header = [r"Programa & \textit{Governor} & Cenário & 1 \textit{thread} & 2 \textit{threads}"
                      r" & 4 \textit{threads} & 8 \textit{threads}"]
            caption = (f"{titulo} por cenário e número de \\textit{{threads}} "
                       f"dos programas {PROFILE_TEX[prof]}: média (CV em \\%)")
            fonte = "Elaborado pelo autor." + (" " + nota if nota else "")
            tex = latex_table(caption, f"tab:{tid}-{prof}".replace("_", "-"),
                              "lll|rrrr", header, body, fonte=fonte, tabcolsep="2.5pt")
            out.append((f"migracao_cache_{prof}_{tid}", pd.DataFrame(rows_csv), tex))
    return out
