# -*- coding: utf-8 -*-
"""
Correlação de Spearman entre o tempo e as demais métricas.     Objetivo 5

Para cada programa e cada CONFIGURAÇÃO (cenário x threads x governor), calcula
o coeficiente de Spearman (rho) entre o tempo de execução e outra métrica,
usando as 30 execuções daquela configuração (sem misturar configurações).

  rho = correlação de Pearson entre as POSIÇÕES (postos) das execuções nas
        duas métricas; empates recebem o posto médio. Vai de -1 a +1.

Pares (tempo = wall_time_s do raw):
  energia   energy_pkg_j
  ipc_p     pcore_instructions / pcore_cycles             (por execução)
  ipc_e     ecore_instructions / ecore_cycles             (por execução)
  miss_p    pcore_cache_misses / pcore_cache_refs x 100   (por execução)
  miss_e    ecore_cache_misses / ecore_cache_refs x 100   (por execução)
  freq      freq_mean_mhz
  migr      cpu_migrations

IPC e taxa de miss são recalculados aqui a partir dos contadores brutos de cada
execução, em precisão completa: as colunas pcore_ipc / *_cache_miss_rate_pct do
raw são as mesmas razões, mas gravadas com 4 e 2 casas, o que cria empates
artificiais entre execuções e altera os postos.

status de cada linha:
  calculado          rho calculado
  pmu_nao_medida     a PMU daquele lado não é medida no cenário (ex.: IPC E
                     nos cenários de P-core); não entra no denominador
  metrica_constante  uma das métricas tem o mesmo valor nas execuções (ex.:
                     migrações nos cenários Pinned): rho indefinido
  dados_insuficientes menos de 3 execuções com as duas métricas
Nada é substituído por zero.

Saída: metrics/correlacao.csv — 9 programas x 40 configurações x 7 pares =
2.520 linhas, rho sem arredondamento.
"""

import pandas as pd

from common import GOVERNOR_ORDER, PROFILE_ORDER, PROGRAM_ORDER, SCENARIO_ORDER

NAME = "correlacao"
USES_RAW = True

PARES = ["energia", "ipc_p", "ipc_e", "miss_p", "miss_e", "freq", "migr"]
KEYS = ["threads", "scenario_id", "governor"]
COLS = ["program", "profile", "scenario_id", "scenario_name", "governor", "threads",
        "par", "n_execucoes", "rho", "status"]


def _series(raw):
    """Métricas por execução usadas nos pares (IPC e miss em precisão completa)."""
    return {
        "energia": raw["energy_pkg_j"],
        "ipc_p": raw["pcore_instructions"] / raw["pcore_cycles"],
        "ipc_e": raw["ecore_instructions"] / raw["ecore_cycles"],
        "miss_p": raw["pcore_cache_misses"] / raw["pcore_cache_refs"] * 100,
        "miss_e": raw["ecore_cache_misses"] / raw["ecore_cache_refs"] * 100,
        "freq": raw["freq_mean_mhz"],
        "migr": raw["cpu_migrations"],
    }


def spearman(x, y):
    """rho de Spearman: Pearson sobre os postos (empates = posto médio)."""
    return x.rank().corr(y.rank())


def compute(tidy, ctx):
    prof_de = dict(zip(tidy["program"], tidy["profile"]))
    linhas = []
    for prof in PROFILE_ORDER:
        for prog in PROGRAM_ORDER[prof]:
            if prog not in prof_de:
                continue
            raw = ctx.raw.get(prog)
            met = _series(raw)
            for (n, sid, gov), g in raw.groupby(KEYS):
                base = {"program": prog, "profile": prof_de[prog], "scenario_id": sid,
                        "scenario_name": str(g["scenario_name"].iloc[0]).strip(),
                        "governor": gov, "threads": int(n)}
                for par in PARES:
                    y = met[par].loc[g.index]
                    row = dict(base, par=par, rho=None)
                    if y.notna().sum() == 0:
                        row.update(n_execucoes=0, status="pmu_nao_medida")
                    else:
                        d = pd.DataFrame({"t": g["wall_time_s"], "y": y}).dropna()
                        row["n_execucoes"] = len(d)
                        if len(d) < 3:
                            row["status"] = "dados_insuficientes"
                        elif d["t"].nunique() < 2 or d["y"].nunique() < 2:
                            row["status"] = "metrica_constante"
                        else:
                            row.update(rho=spearman(d["t"], d["y"]), status="calculado")
                    linhas.append(row)
    # ordem: programa -> par -> threads -> governor -> cenário
    o_prog = {p: i for i, p in enumerate(sum(PROGRAM_ORDER.values(), []))}
    o_par = {p: i for i, p in enumerate(PARES)}
    o_gov = {g: i for i, g in enumerate(GOVERNOR_ORDER)}
    o_sid = {c: i for i, c in enumerate(SCENARIO_ORDER)}
    linhas.sort(key=lambda r: (o_prog[r["program"]], o_par[r["par"]], r["threads"],
                               o_gov[r["governor"]], o_sid[r["scenario_id"]]))
    return pd.DataFrame(linhas)[COLS]
