# -*- coding: utf-8 -*-
"""Descoberta automática de métricas: cada arquivo mXX_*.py desta pasta que
define um objeto METRIC vira uma métrica do tidy, na ordem do campo order.
Para acrescentar uma métrica, basta criar um novo arquivo; arquivos que
começam com "_" (como _base.py) são ignorados."""
import importlib, pkgutil
from ._base import Metric

def load_metrics():
    metrics = []
    for mod in pkgutil.iter_modules(__path__):
        if mod.name.startswith("_"):
            continue
        m = importlib.import_module(f"{__name__}.{mod.name}")
        obj = getattr(m, "METRIC", None)
        if isinstance(obj, Metric):
            metrics.append(obj)
    metrics.sort(key=lambda x: x.order)
    return metrics
