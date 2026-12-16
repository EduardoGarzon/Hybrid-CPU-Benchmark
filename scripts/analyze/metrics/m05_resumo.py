# -*- coding: utf-8 -*-
"""
Resumo por rotina: desempenho, energia, frequência e temperatura.   Objetivo 1

Tudo COPIADO do tidy, sem recalcular (só a energia é convertida de J para kJ
na tabela; aqui no CSV ela fica em J, como no tidy).

  coluna de saída            métrica do tidy    estatística
  tempo_media_s              tempo_execucao     mean
  tempo_mediana_s            tempo_execucao     median
  tempo_cv_pct               tempo_execucao     cv_pct
  energia_media_j            energia_pkg        mean
  energia_mediana_j          energia_pkg        median
  energia_cv_pct             energia_pkg        cv_pct
  freq_media_mhz             frequencia         mean
  freq_mediana_mhz           frequencia         median
  freq_cv_pct                frequencia         cv_pct
  temp_media_c               temperatura        mean
  temp_mediana_c             temperatura        median
  temp_dp_c                  temperatura        std
  temp_max_media_c           temperatura_max    mean
  temp_max_mediana_c         temperatura_max    median
  temp_max_dp_c              temperatura_max    std

Temperaturas: desvio-padrão (°C) no lugar do CV, porque °C não tem zero
verdadeiro (o tidy deixa o cv_pct delas vazio).
Energia = energia do PACOTE (energy_pkg_j), como no G1 e na tabela de potência.

Saída: metrics/resumo.csv — 360 linhas (9 programas x 5 cenários x 2 governors
x 4 threads), sem arredondamento.
"""

from common import sort_rows

NAME = "resumo"

KEYS = ["program", "profile", "scenario_id", "scenario_name", "governor", "threads"]
COPIA = [  # (coluna de saída, métrica do tidy, estatística)
    ("tempo_media_s", "tempo_execucao", "mean"),
    ("tempo_mediana_s", "tempo_execucao", "median"),
    ("tempo_cv_pct", "tempo_execucao", "cv_pct"),
    ("energia_media_j", "energia_pkg", "mean"),
    ("energia_mediana_j", "energia_pkg", "median"),
    ("energia_cv_pct", "energia_pkg", "cv_pct"),
    ("freq_media_mhz", "frequencia", "mean"),
    ("freq_mediana_mhz", "frequencia", "median"),
    ("freq_cv_pct", "frequencia", "cv_pct"),
    ("temp_media_c", "temperatura", "mean"),
    ("temp_mediana_c", "temperatura", "median"),
    ("temp_dp_c", "temperatura", "std"),
    ("temp_max_media_c", "temperatura_max", "mean"),
    ("temp_max_mediana_c", "temperatura_max", "median"),
    ("temp_max_dp_c", "temperatura_max", "std"),
]
COLS = KEYS + [c for c, _, _ in COPIA]


def compute(tidy):
    t = tidy[tidy["pmu"] == "-"]
    df = None
    for col, metric, stat in COPIA:
        part = t[t["metric"] == metric].set_index(KEYS)[stat].rename(col)
        df = part.to_frame() if df is None else df.join(part, how="outer")
    return sort_rows(df.reset_index())[COLS]
