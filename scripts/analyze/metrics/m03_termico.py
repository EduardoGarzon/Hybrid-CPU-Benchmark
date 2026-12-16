# -*- coding: utf-8 -*-
"""
Comportamento térmico e de frequência.               Objetivos 4 (principal) e 1

Reúne, por rotina, o que é preciso para caracterizar throttling térmico.

Copiado do tidy (NÃO recalculado; coluna -> métrica do tidy):
  freq_media_mhz      frequencia       mean
  freq_mediana_mhz    frequencia       median
  temp_media_c        temperatura      mean    (temperatura média da execução)
  temp_max_media_c    temperatura_max  mean    (pico da execução, média das 30)
  temp_max_mediana_c  temperatura_max  median
  temp_max_max_c      temperatura_max  max     (maior pico entre as 30)

Calculado aqui:
  pct_execucoes_tjmax  % das execuções em que temp_max_c >= TjMax (100 °C).
                       Único campo que precisa do RAW (conta execução por
                       execução; o tidy só tem estatísticas agregadas).
  queda_freq_pct       (1 - freq_media(N) / freq_media(1 thread)) x 100, na
                       mesma configuração (cenário + governor). Positivo =
                       frequência caiu ao acrescentar threads.

Leitura: queda de frequência JUNTO com pct_execucoes_tjmax > 0 é a assinatura
de throttling térmico. Queda sem atingir o teto vem das regras de turbo
(menos frequência com mais núcleos ativos) ou de limite de potência — ver a
tabela de potência.

Saída: metrics/termico.csv — 360 linhas (9 programas x 5 cenários x 2
governors x 4 threads), sem arredondamento.
"""

import pandas as pd

from common import TJMAX_C, sort_rows

NAME = "termico"
USES_RAW = True

KEYS = ["program", "profile", "scenario_id", "scenario_name", "governor", "threads"]
COPIA = [  # (coluna de saída, métrica do tidy, estatística do tidy)
    ("freq_media_mhz", "frequencia", "mean"),
    ("freq_mediana_mhz", "frequencia", "median"),
    ("temp_media_c", "temperatura", "mean"),
    ("temp_max_media_c", "temperatura_max", "mean"),
    ("temp_max_mediana_c", "temperatura_max", "median"),
    ("temp_max_max_c", "temperatura_max", "max"),
]
COLS = KEYS + [c for c, _, _ in COPIA] + ["pct_execucoes_tjmax", "queda_freq_pct"]


def compute(tidy, ctx):
    t = tidy[tidy["pmu"] == "-"]
    df = None
    for col, metric, stat in COPIA:
        part = (t[t["metric"] == metric].set_index(KEYS)[stat].rename(col))
        df = part.to_frame() if df is None else df.join(part, how="outer")
    df = df.reset_index()

    # % de execuções que atingiram TjMax (raw, execução por execução)
    pcts = []
    for prog in df["program"].unique():
        raw = ctx.raw.get(prog)
        hit = (raw["temp_max_c"] >= TJMAX_C)
        g = hit.groupby([raw["scenario_id"], raw["governor"], raw["threads"]]).mean() * 100
        g = g.rename("pct_execucoes_tjmax").reset_index()
        g["program"] = prog
        pcts.append(g)
    df = df.merge(pd.concat(pcts, ignore_index=True),
                  on=["program", "scenario_id", "governor", "threads"], how="left")

    # queda de frequência em relação a 1 thread, mesma configuração
    base = df[df["threads"] == 1].set_index(
        ["program", "scenario_id", "governor"])["freq_media_mhz"]
    f1 = [base[(p, s, g)] for p, s, g in zip(df["program"], df["scenario_id"], df["governor"])]
    df["queda_freq_pct"] = (1 - df["freq_media_mhz"] / pd.Series(f1, index=df.index)) * 100
    return sort_rows(df)[COLS]
