# -*- coding: utf-8 -*-
"""
Speedup e eficiência paralela.                       Objetivos 6 (principal) e 1

  speedup(N)    = tempo(1 thread) / tempo(N threads)
  eficiencia(N) = speedup(N) / N

A base é SEMPRE a mesma configuração (cenário + governor) com 1 thread: o
speedup mede só o efeito de acrescentar threads. Ele inclui tudo o que muda
no processador quando mais núcleos estão ativos (ex.: queda de frequência).

Entrada: tidy (metric = tempo_execucao, coluna mean).
Saída:   metrics/speedup.csv — 1 linha por programa x cenário x governor x
         threads (as linhas de 1 thread têm speedup = 1 por definição).
         Valores sem arredondamento.
"""

import pandas as pd

from common import sort_rows

NAME = "speedup"

COLS = ["program", "profile", "scenario_id", "scenario_name", "governor",
        "threads", "tempo_1thread_s", "tempo_s", "speedup", "eficiencia"]


def compute(tidy):
    t = tidy[tidy["metric"] == "tempo_execucao"]
    keys = ["program", "profile", "scenario_id", "scenario_name", "governor"]
    base = (t[t["threads"] == 1].set_index(keys)["mean"]
            .rename("tempo_1thread_s"))
    df = t[keys + ["threads", "mean"]].rename(columns={"mean": "tempo_s"})
    df = df.join(base, on=keys)
    df["speedup"] = df["tempo_1thread_s"] / df["tempo_s"]
    df["eficiencia"] = df["speedup"] / df["threads"]
    return sort_rows(df)[COLS]
