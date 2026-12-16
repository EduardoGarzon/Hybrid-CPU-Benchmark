# -*- coding: utf-8 -*-
"""
Melhores configurações por programa.                 Objetivo 1 (apoia o 7)

Para cada programa, entre as suas 40 rotinas (5 cenários x 2 governors x
4 threads), escolhe:
  rapida       menor tempo médio                (tempo_execucao mean)
  economica    menor energia média do pacote    (energia_pkg mean)
  equilibrada  menor EDP = energia média x tempo médio (Energy-Delay Product)
e compara cada uma com a BASE serial:
  base         Linux Scheduler (s01), 1 thread, governor performance

  delta_tempo_pct   = (tempo / tempo_base   - 1) x 100   (negativo = mais rápida)
  delta_energia_pct = (energia / energia_base - 1) x 100 (negativo = gastou menos)

As três escolhas são feitas de forma independente; quando duas coincidem na
mesma rotina, as duas linhas aparecem (com os mesmos valores).
Empate exato (mesmo valor nas duas rotinas) escolhe a primeira na ordem
threads -> governor -> cenário.

Os valores de cada linha são os do tidy (mean, cv_pct, std), sem recalcular.

Saída: metrics/impacto.csv — 4 linhas por programa (base, rapida, economica,
equilibrada) = 36 linhas, sem arredondamento.
"""

import pandas as pd

from common import GOVERNOR_ORDER, PROFILE_ORDER, PROGRAM_ORDER, SCENARIO_ORDER, THREADS

NAME = "impacto"

BASE = ("s01", 1, "performance")          # (cenário, threads, governor)
CRITERIOS = [("rapida", "tempo_media_s"), ("economica", "energia_media_j"),
             ("equilibrada", "edp_js")]
COPIA = [  # (coluna de saída, métrica do tidy, estatística)
    ("tempo_media_s", "tempo_execucao", "mean"),
    ("tempo_cv_pct", "tempo_execucao", "cv_pct"),
    ("energia_media_j", "energia_pkg", "mean"),
    ("energia_cv_pct", "energia_pkg", "cv_pct"),
    ("freq_media_mhz", "frequencia", "mean"),
    ("freq_cv_pct", "frequencia", "cv_pct"),
    ("temp_max_media_c", "temperatura_max", "mean"),
    ("temp_max_dp_c", "temperatura_max", "std"),
]
KEYS = ["program", "profile", "scenario_id", "scenario_name", "governor", "threads"]
COLS = (["program", "profile", "criterio"] + KEYS[2:] + [c for c, _, _ in COPIA]
        + ["edp_js", "delta_tempo_pct", "delta_energia_pct"])


def compute(tidy):
    t = tidy[tidy["pmu"] == "-"]
    df = None
    for col, metric, stat in COPIA:
        part = t[t["metric"] == metric].set_index(KEYS)[stat].rename(col)
        df = part.to_frame() if df is None else df.join(part, how="outer")
    df = df.reset_index()
    df["edp_js"] = df["energia_media_j"] * df["tempo_media_s"]

    # ordem fixa threads -> governor -> cenário (desempate determinístico)
    ordem = {(n, g, s): i for i, (n, g, s) in enumerate(
        (n, g, s) for n in THREADS for g in GOVERNOR_ORDER for s in SCENARIO_ORDER)}
    df["_ord"] = [ordem[(n, g, s)] for n, g, s in
                  zip(df["threads"], df["governor"], df["scenario_id"])]
    df = df.sort_values("_ord", kind="mergesort")

    linhas = []
    for prof in PROFILE_ORDER:
        for prog in PROGRAM_ORDER[prof]:
            d = df[df["program"] == prog]
            if d.empty:
                continue
            b = d[(d["scenario_id"] == BASE[0]) & (d["threads"] == BASE[1])
                  & (d["governor"] == BASE[2])].iloc[0]
            escolhidas = [("base", b)]
            for nome, col in CRITERIOS:
                escolhidas.append((nome, d.loc[d[col].idxmin()]))
            for nome, r in escolhidas:
                row = r.drop("_ord").to_dict()
                row["criterio"] = nome
                row["delta_tempo_pct"] = (r["tempo_media_s"] / b["tempo_media_s"] - 1) * 100
                row["delta_energia_pct"] = (r["energia_media_j"] / b["energia_media_j"] - 1) * 100
                linhas.append(row)
    return pd.DataFrame(linhas)[COLS]
