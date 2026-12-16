# -*- coding: utf-8 -*-
"""Temperatura máxima de cada execução (temp_max_c). Não passa de 100 °C
(TjMax, o limite do processador, a partir do qual ele reduz a frequência).
Sem CV: temperatura em °C não tem zero verdadeiro."""
from ._base import Metric

METRIC = Metric("temperatura_max", "Temperatura máxima", "C", "simple", order=10, cv=False,
                col="temp_max_c")
