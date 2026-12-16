# -*- coding: utf-8 -*-
"""IPC (instruções por ciclo), separado por PMU conforme o cenário.
O IPC de cada execução já vem calculado no raw (instruções ÷ ciclos); aqui
as estatísticas são feitas sobre esses valores (média das razões, e não a
razão entre as somas de instruções e de ciclos)."""
from ._base import Metric

METRIC = Metric("ipc", "IPC", "instr/ciclo", "pe", order=3,
                pcol="pcore_ipc", ecol="ecore_ipc")
