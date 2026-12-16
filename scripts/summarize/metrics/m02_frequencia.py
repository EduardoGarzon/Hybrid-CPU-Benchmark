# -*- coding: utf-8 -*-
"""Frequência efetiva média (freq_mean_mhz): média das amostras Bzy_MHz do
turbostat já filtradas por Busy% na coleta."""
from ._base import Metric

METRIC = Metric("frequencia", "Frequência efetiva", "MHz", "simple", order=2,
                col="freq_mean_mhz")
