# -*- coding: utf-8 -*-
"""Tempo de execução (wall_time_s), medido pelo perf stat."""
from ._base import Metric

METRIC = Metric("tempo_execucao", "Tempo de execução", "s", "simple", order=1,
                col="wall_time_s")
