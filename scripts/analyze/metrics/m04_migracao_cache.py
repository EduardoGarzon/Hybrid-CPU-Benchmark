# -*- coding: utf-8 -*-
"""
Migração, cache e IPC por cenário.                   Objetivos 3 (principal) e 2

Reúne, por rotina, o que é preciso para comparar os 5 cenários de afinidade.
Tudo vem do tidy (NÃO recalculado), exceto migracoes_por_s.

  tempo_media_s, tempo_cv_pct           tempo_execucao   mean, cv_pct
  migracoes_media, migracoes_mediana,   migracoes        mean, median, cv_pct
  migracoes_cv_pct
  migracoes_por_s                       migracoes mean / tempo_execucao mean
  ipc_p_media, ipc_p_cv_pct             ipc  (pmu P)     mean, cv_pct
  ipc_e_media, ipc_e_cv_pct             ipc  (pmu E)     mean, cv_pct
  miss_p_media_pct, miss_p_cv_pct       cache_miss_rate (pmu P) mean, cv_pct
  miss_e_media_pct, miss_e_cv_pct       cache_miss_rate (pmu E) mean, cv_pct

Colunas P ficam vazias nos cenários só de E-core (s04, s05) e vice-versa,
porque a coleta não mede a outra PMU ali. O s01 tem P e E.
OBSERVAÇÃO (não é filtro): no s01 os contadores da PMU de E-core podem ser
extrapolados pelo perf: um contador de E-core só conta enquanto a thread está
em um E-core, e o perf estima o total da execução a partir desse tempo
parcial. As tabelas de migração e cache registram isso em nota.

Saída: metrics/migracao_cache.csv — 360 linhas (9 programas x 5 cenários x
2 governors x 4 threads), sem arredondamento.
"""

from common import sort_rows

NAME = "migracao_cache"

KEYS = ["program", "profile", "scenario_id", "scenario_name", "governor", "threads"]
COPIA = [  # (coluna de saída, métrica do tidy, pmu, estatística)
    ("tempo_media_s", "tempo_execucao", "-", "mean"),
    ("tempo_cv_pct", "tempo_execucao", "-", "cv_pct"),
    ("migracoes_media", "migracoes", "-", "mean"),
    ("migracoes_mediana", "migracoes", "-", "median"),
    ("migracoes_cv_pct", "migracoes", "-", "cv_pct"),
    ("ipc_p_media", "ipc", "P", "mean"),
    ("ipc_p_cv_pct", "ipc", "P", "cv_pct"),
    ("ipc_e_media", "ipc", "E", "mean"),
    ("ipc_e_cv_pct", "ipc", "E", "cv_pct"),
    ("miss_p_media_pct", "cache_miss_rate", "P", "mean"),
    ("miss_p_cv_pct", "cache_miss_rate", "P", "cv_pct"),
    ("miss_e_media_pct", "cache_miss_rate", "E", "mean"),
    ("miss_e_cv_pct", "cache_miss_rate", "E", "cv_pct"),
]
COLS = KEYS + [c for c, _, _, _ in COPIA[:5]] + ["migracoes_por_s"] + [c for c, _, _, _ in COPIA[5:]]


def compute(tidy):
    df = None
    for col, metric, pmu, stat in COPIA:
        part = tidy[(tidy["metric"] == metric) & (tidy["pmu"] == pmu)]
        part = part.set_index(KEYS)[stat].rename(col)
        df = part.to_frame() if df is None else df.join(part, how="outer")
    df = df.reset_index()
    df["migracoes_por_s"] = df["migracoes_media"] / df["tempo_media_s"]
    return sort_rows(df)[COLS]
