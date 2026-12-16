# -*- coding: utf-8 -*-
"""Energia do pacote (energy_pkg_j), RAPL domínio package, via powercap."""
from ._base import Metric

METRIC = Metric("energia_pkg", "Energia do pacote", "J", "simple", order=7,
                col="energy_pkg_j")
