# -*- coding: utf-8 -*-
"""
Tabela de overhead das ferramentas de coleta.            Ressalva aos resultados

Fonte: overhead_results.csv das pastas de --overhead (15 execuções por
condição, 1 thread fixada no núcleo 7, governor performance; o md vem da
sessão isolada overhead_md, ver analyze.load_overhead e a Seção 3.10 da
monografia).

Uma linha por programa (agrupados por classe). Colunas:
  Tempo (s)   time_externo_s da condição 'limpo' (sem ferramentas): tempo médio
              do processo inteiro, mesma grandeza do wall_time_s da coleta
  CV (%)      cv_externo_pct da condição 'limpo': ruído do próprio programa
  turbostat, powercap, perf, todas
              overhead_pct_externo de cada condição = (média com a ferramenta /
              média sem ferramentas - 1) x 100. 'todas' = as três aninhadas como
              na coleta. Positivo = mais lento; negativo = ruído.
  Última linha: maior valor absoluto entre os programas CPU-bound e
  Memory-bound (o "no máximo x%" da ressalva). Os I/O-bound ficam fora dela
  (motivo na Seção 4.1 da monografia). Essa ressalva e a nota sobre o CV
  ficam no texto da monografia, não na tabela.

Por que a média e não a mediana: quando os tempos de um programa se dividem
em dois grupos próximos, a mediana pode pular de um grupo para o outro
conforme a contagem de execuções em cada um, e produzir percentuais
artificiais (Seção 3.10).
A versão pela mediana segue no CSV (overhead_pct_mediana) para consulta.
Por que só o tempo externo: ele é o análogo do wall_time_s da coleta
principal.

Gera tables/overhead.tex e .csv.
"""

import pandas as pd

from common import (PROFILE_LABEL, PROFILE_ORDER, PROGRAM_LABEL, PROGRAM_ORDER, fmt,
                    latex_table, nome_bloco)

NAME = "overhead"
REQUIRES = []
USES_OVERHEAD = True

CONDS = ["turbostat", "powercap", "perf", "all"]
ROTULO = {"turbostat": r"\texttt{turbostat}", "powercap": r"\texttt{powercap}",
          "perf": r"\texttt{perf}", "all": "todas"}
CLASSE_SEM_OVERHEAD = "io"      # I/O-bound: fora da linha de maior valor (Seção 4.1)

CAPTION = (r"\textit{Overhead} das ferramentas de coleta: variação percentual do tempo médio de "
           r"execução (processo inteiro) com cada ferramenta ligada, em relação à execução sem "
           r"ferramentas. 15 execuções por condição, 1 \textit{thread} fixada no núcleo 7, "
           r"\textit{governor} \texttt{performance}")


def sinal(v):
    """Percentual com sinal (ex.: +1,00 / -1,00); zero após arredondar = 0,00."""
    if v is None or v != v:
        return ""
    if round(v, 2) == 0:
        return "0,00"
    s = fmt(abs(v), 2)
    return ("+" + s) if v > 0 else ("$-$" + s)


def build(ctx):
    ov = ctx.overhead
    g = {(r["program"], r["condition"]): r for _, r in ov.iterrows()}
    disp = set(ov["program"])
    body, rows = [], []
    maxabs = {c: None for c in CONDS}
    primeiro = True
    for prof in PROFILE_ORDER:
        progs = [p for p in PROGRAM_ORDER[prof] if p in disp]
        if not progs:
            continue
        if not primeiro:
            body.append("HLINE")
        primeiro = False
        fora_do_max = prof == CLASSE_SEM_OVERHEAD
        for i, p in enumerate(progs):
            lim = g[(p, "limpo")]
            nome = PROGRAM_LABEL[p]
            cells = [nome_bloco(PROFILE_LABEL[prof], len(progs), i, italico=True), nome,
                     fmt(lim["time_externo_s"], 2), fmt(lim["cv_externo_pct"], 2)]
            for c in ["limpo"] + CONDS:
                r = g.get((p, c))
                v = None if (r is None or c == "limpo") else float(r["overhead_pct_externo"])
                if c != "limpo":
                    cells.append(sinal(v))
                    if not fora_do_max and v is not None:
                        maxabs[c] = abs(v) if maxabs[c] is None else max(maxabs[c], abs(v))
                if r is not None:
                    rows.append({
                        "classe": PROFILE_LABEL[prof], "programa": PROGRAM_LABEL[p],
                        "sessao": r["sessao"], "condicao": c, "runs": int(r["runs"]),
                        "tempo_medio_s": float(r["time_externo_s"]),
                        "cv_pct": float(r["cv_externo_pct"]),
                        "overhead_pct": v,
                        "overhead_pct_mediana": (None if c == "limpo"
                                                 else float(r["overhead_pct_externo_mediana"])),
                        "entra_no_maximo": (not fora_do_max) and c != "limpo"})
            body.append(" & ".join(cells))
    body.append("HLINE")
    body.append(r"\multicolumn{4}{l|}{\textbf{Maior valor absoluto (\textit{CPU-} e \textit{memory-bound})}} & "
                + " & ".join(r"\textbf{" + fmt(maxabs[c], 2) + "}" for c in CONDS))
    for c in CONDS:
        rows.append({"classe": "CPU-bound e Memory-bound", "programa": "maior valor absoluto",
                     "condicao": c, "overhead_pct": maxabs[c]})
    header = [r" & & \multicolumn{2}{c|}{Sem ferramentas} & "
              r"\multicolumn{4}{c}{Variação do tempo (\%)}",
              r"Classe & Programa & Tempo (s) & CV (\%) & "
              + " & ".join(ROTULO[c] for c in CONDS)]
    tex = latex_table(CAPTION, "tab:overhead", "l|l|rr|rrrr", header, body,
                      tabcolsep="4pt")
    cols = ["classe", "programa", "sessao", "condicao", "runs", "tempo_medio_s", "cv_pct",
            "overhead_pct", "overhead_pct_mediana", "entra_no_maximo"]
    df = pd.DataFrame(rows).reindex(columns=cols)
    df["runs"] = df["runs"].astype("Int64")
    return [("overhead", df, tex)]
