# -*- coding: utf-8 -*-
"""
Potência média.                           Objetivos 7 (principal), 4 e 1

  potencia_pkg_w   = energia_pkg média (J)   / tempo médio (s)
  potencia_cores_w = energia_cores média (J) / tempo médio (s)

Separa "gastou muita energia porque consome muito por segundo" de "gastou
muita energia porque demorou". Referência do fabricante: PL1 = 125 W e
PL2 = 253 W (limites de potência do i9-14900K, Seção 2.1.4 da monografia).

Método: razão das MÉDIAS do tidy (energia total das 30 execuções / tempo total
das 30 execuções). É exatamente a inclinação de cada ponto do gráfico G1 em
relação à origem, o que mantém tabela e gráfico coerentes. (A alternativa
seria a média das potências de cada execução, calculada no raw.)

Entrada: tidy (tempo_execucao, energia_pkg, energia_cores; coluna mean).
Saída:   metrics/potencia.csv — 1 linha por programa x cenário x governor x
         threads (360 linhas), sem arredondamento.
"""

from common import sort_rows

NAME = "potencia"

COLS = ["program", "profile", "scenario_id", "scenario_name", "governor",
        "threads", "tempo_s", "energia_pkg_j", "energia_cores_j",
        "potencia_pkg_w", "potencia_cores_w"]


def compute(tidy):
    keys = ["program", "profile", "scenario_id", "scenario_name", "governor", "threads"]
    t = tidy[tidy["metric"].isin(["tempo_execucao", "energia_pkg", "energia_cores"])]
    df = t.pivot_table(index=keys, columns="metric", values="mean").reset_index()
    df = df.rename(columns={"tempo_execucao": "tempo_s", "energia_pkg": "energia_pkg_j",
                            "energia_cores": "energia_cores_j"})
    df["potencia_pkg_w"] = df["energia_pkg_j"] / df["tempo_s"]
    df["potencia_cores_w"] = df["energia_cores_j"] / df["tempo_s"]
    return sort_rows(df)[COLS]
