# -*- coding: utf-8 -*-
"""Migrações de CPU (cpu_migrations), evento de software do perf."""
from ._base import Metric

METRIC = Metric("migracoes", "Migrações", "contagem", "simple", order=4,
                col="cpu_migrations")
