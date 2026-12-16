# -*- coding: utf-8 -*-
"""Taxa de cache miss (%): falhas de cache ÷ acessos ao cache x 100, já
calculada por execução no raw; aqui, média das razões, separada por PMU.
Mesmo cuidado do m05: comparar P x E só com cautela."""
from ._base import Metric

METRIC = Metric("cache_miss_rate", "Taxa de cache miss", "%", "pe", order=6,
                pcol="pcore_cache_miss_rate_pct", ecol="ecore_cache_miss_rate_pct")
