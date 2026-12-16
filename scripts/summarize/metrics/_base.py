# -*- coding: utf-8 -*-
"""
Infraestrutura compartilhada pelos módulos de métrica.

Cada métrica vive em seu próprio arquivo (mXX_nome.py) e expõe um objeto
METRIC = Metric(...). O runner (summarize.py) descobre todos os METRIC do
pacote e os aplica sobre cada rotina (grupo de execuções). O CSV é carregado
uma única vez pelo runner.

ESTATÍSTICAS (colunas do tidy):
  mean    média aritmética das execuções da rotina
  std     desvio-padrão AMOSTRAL (ddof=1); vazio se houver só 1 valor
  cv_pct  coeficiente de variação = std / mean × 100
  median  mediana
  min     menor valor
  max     maior valor

O CV só é calculado para métricas em que ele faz sentido (Metric.cv=True).
Ele exige uma escala com zero verdadeiro: 20 s é de fato o dobro de 10 s,
mas 20 °C não é "o dobro" de 10 °C. Por isso as temperaturas têm cv=False e
a célula cv_pct sai vazia nelas.

Regra de PMU por cenário. PMU é a unidade do processador que conta eventos
de hardware; P-cores e E-cores têm PMUs separadas, e o perf mede as duas.
  - s01 (linux-scheduler): AMBAS as PMUs, uma linha para P e outra para E
  - s02, s03 (p-core only/pinned): somente a PMU dos P-cores
  - s04, s05 (e-core only/pinned): somente a PMU dos E-cores
Nos cenários só de P-cores (ou só de E-cores), o programa não roda no outro
tipo de núcleo, então os contadores da outra PMU não têm significado. A
coleta já grava esses lados como N/A no raw, e aqui eles nunca são
preenchidos com outro valor.
"""

import pandas as pd

# scenario_id -> lados de PMU que geram linha no tidy.
PE_SIDES = {
    "s01": ("P", "E"),
    "s02": ("P",),
    "s03": ("P",),
    "s04": ("E",),
    "s05": ("E",),
}

# -----------------------------------------------------------------------------
# OBSERVAÇÃO (limitação registrada em nota nas tabelas de migração e cache da
# monografia; NENHUM dado é descartado):
#
# No s01 (linux-scheduler) os contadores de E-core (ipc, cache_miss e
# cache_miss_rate do lado E) podem ser estimativas EXTRAPOLADAS pelo perf
# stat: um contador da PMU de E-cores só conta enquanto a thread está em um
# E-core, e o perf estima o total da execução a partir desse tempo parcial.
# Os valores são mantidos no tidy exatamente como coletados; a interpretação
# está na monografia.
# -----------------------------------------------------------------------------


def pmu_sides(scenario_id):
    """Lados de PMU que geram linha no tidy para este cenário."""
    return PE_SIDES.get(scenario_id, ("P", "E"))


def _numeric(series):
    """Converte para float; qualquer coisa não-numérica (inclusive N/A) vira NaN."""
    return pd.to_numeric(series, errors="coerce")


def describe(values, with_cv=True):
    """Calcula as estatísticas do tidy sobre os valores de uma rotina.

    Retorna None se não houver nenhum valor numérico (a linha não é gerada).
    Campos impossíveis de calcular saem como None (célula vazia no CSV):
    std com 1 valor; cv com média 0 ou métrica sem CV.
    """
    vals = _numeric(values).dropna()
    if len(vals) == 0:
        return None
    mean = float(vals.mean())
    std = float(vals.std(ddof=1)) if len(vals) > 1 else None
    cv = None
    if with_cv and std is not None and mean != 0:
        cv = std / mean * 100.0
    return {
        "mean": mean,
        "std": std,
        "cv_pct": cv,
        "median": float(vals.median()),
        "min": float(vals.min()),
        "max": float(vals.max()),
    }


class Metric:
    """Descreve uma métrica do tidy.

    key:   identificador gravado na coluna 'metric' do tidy.
    label: nome legível (para tabelas e gráficos do analyze).
    unit:  unidade gravada na coluna 'unit' do tidy.
    kind:  "simple" = uma coluna de origem (col)
           "pe"     = par de colunas P/E (pcol, ecol), resolvido pela regra
                      de PMU do cenário
    order: posição da métrica no tidy.
    cv:    se o coeficiente de variação faz sentido para a métrica.
    """

    def __init__(self, key, label, unit, kind, order, cv=True,
                 col=None, pcol=None, ecol=None):
        self.key = key
        self.label = label
        self.unit = unit
        self.kind = kind
        self.order = order
        self.cv = cv
        self.col = col
        self.pcol = pcol
        self.ecol = ecol

    def sources(self, scenario_id):
        """Lista de (pmu, coluna do raw) que geram linhas para o cenário."""
        if self.kind == "simple":
            return [("-", self.col)]
        cols = {"P": self.pcol, "E": self.ecol}
        return [(side, cols[side]) for side in pmu_sides(scenario_id)]
