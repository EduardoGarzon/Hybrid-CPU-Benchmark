# -*- coding: utf-8 -*-
"""Energia dos núcleos (energy_cores_j), RAPL domínio PP0 (só os núcleos, sem
o restante do pacote). É o total de todos os núcleos: não separa P de E."""
from ._base import Metric

METRIC = Metric("energia_cores", "Energia dos núcleos", "J", "simple", order=8,
                col="energy_cores_j")
