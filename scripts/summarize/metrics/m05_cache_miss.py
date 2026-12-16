# -*- coding: utf-8 -*-
"""Cache miss absoluto (LLC, o último nível de cache), separado por PMU.
Não somar nem comparar P x E em valor absoluto: as PMUs dos P-cores e dos
E-cores definem os eventos de cache de formas diferentes."""
from ._base import Metric

METRIC = Metric("cache_miss", "Cache miss", "contagem", "pe", order=5,
                pcol="pcore_cache_misses", ecol="ecore_cache_misses")
