# -*- coding: utf-8 -*-
"""
Comparação P-core x E-core: pipeline (IPC) e relógio (frequência).   Objetivo 2

Para cada programa, governor e nº de threads, compara o cenário de P-cores
com o equivalente de E-cores, em dois pares:
  pinned:  P-cores Pinned (s03)  x  E-cores Pinned (s05)
  only:    P-cores Only   (s02)  x  E-cores Only   (s04)
(O Linux Scheduler não entra: nele as threads se misturam entre P e E, então
não há "o P" contra "o E"; além disso o lado E dele é extrapolado pelo perf.)

  razao_tempo_e_p  = tempo E / tempo P      (quantas vezes o E-core é mais lento)
  razao_ipc_p_e    = IPC P / IPC E          (quantas vezes o P-core faz mais por ciclo)
  razao_freq_p_e   = freq P / freq E        (quantas vezes o relógio do P-core é mais rápido)

Como P e E executam o mesmo trabalho (mesmo nº de instruções),
  tempo E / tempo P ~= (IPC P / IPC E) x (freq P / freq E)
quando o tempo é dominado pelo processador.

Valores de origem copiados do tidy (mean): tempo_execucao, ipc (pmu P no
cenário de P-core, pmu E no de E-core), frequencia.

Saída: metrics/pipeline_pe.csv — 144 linhas (9 programas x 2 governors x
4 threads x 2 pares), sem arredondamento.
"""

import pandas as pd

from common import GOVERNOR_ORDER, PROFILE_ORDER, PROGRAM_ORDER, THREADS

NAME = "pipeline_pe"

PARES = [("pinned", "s03", "s05"), ("only", "s02", "s04")]   # (par, cenário P, cenário E)
COLS = ["program", "profile", "par", "cenario_p", "cenario_e", "governor", "threads",
        "tempo_p_s", "tempo_e_s", "ipc_p", "ipc_e", "freq_p_mhz", "freq_e_mhz",
        "razao_tempo_e_p", "razao_ipc_p_e", "razao_freq_p_e"]


def compute(tidy):
    s = tidy.set_index(["program", "threads", "scenario_id", "governor", "metric", "pmu"])["mean"]
    prof_de = dict(zip(tidy["program"], tidy["profile"]))
    linhas = []
    for prof in PROFILE_ORDER:
        for prog in PROGRAM_ORDER[prof]:
            if prog not in prof_de:
                continue
            for par, sp, se in PARES:
                for gov in GOVERNOR_ORDER:
                    for n in THREADS:
                        tp = s[(prog, n, sp, gov, "tempo_execucao", "-")]
                        te = s[(prog, n, se, gov, "tempo_execucao", "-")]
                        ip = s[(prog, n, sp, gov, "ipc", "P")]
                        ie = s[(prog, n, se, gov, "ipc", "E")]
                        fp = s[(prog, n, sp, gov, "frequencia", "-")]
                        fe = s[(prog, n, se, gov, "frequencia", "-")]
                        linhas.append({
                            "program": prog, "profile": prof_de[prog], "par": par,
                            "cenario_p": sp, "cenario_e": se, "governor": gov, "threads": n,
                            "tempo_p_s": tp, "tempo_e_s": te, "ipc_p": ip, "ipc_e": ie,
                            "freq_p_mhz": fp, "freq_e_mhz": fe,
                            "razao_tempo_e_p": te / tp, "razao_ipc_p_e": ip / ie,
                            "razao_freq_p_e": fp / fe})
    return pd.DataFrame(linhas)[COLS]
