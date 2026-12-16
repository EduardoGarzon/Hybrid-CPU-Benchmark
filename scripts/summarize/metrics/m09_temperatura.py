# -*- coding: utf-8 -*-
"""Temperatura média (temp_mean_c): média do CoreTmp filtrado por Busy%.
Sem CV: temperatura em °C não tem zero verdadeiro."""
from ._base import Metric

METRIC = Metric("temperatura", "Temperatura média", "C", "simple", order=9, cv=False,
                col="temp_mean_c")
