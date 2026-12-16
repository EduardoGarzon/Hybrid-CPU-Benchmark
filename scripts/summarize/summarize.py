#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
ARQUIVO:  summarize.py
FUNÇÃO:   transformar o raw_<prog>.csv (1 linha por execução) no
          <prog>_tidy.csv (estatísticas de cada métrica em cada rotina)

COMO FUNCIONA
  1. Lê o raw_<prog>.csv de um programa e confere se tem as colunas
     necessárias (load_raw).
  2. Confere se as 40 rotinas estão presentes e com o mesmo número de
     execuções (check_raw). Problemas geram aviso, mas não interrompem.
  3. Carrega as métricas da pasta metrics/: cada arquivo mXX_*.py descreve
     uma métrica (de qual coluna do raw ela vem, unidade, se tem CV).
  4. Para cada rotina e cada métrica, calcula média, desvio-padrão, CV,
     mediana, mínimo e máximo das execuções (build_tidy, usando a função
     describe de metrics/_base.py).
  5. Grava o resultado em summarize_<prog>/<prog>_tidy.csv.

ROTINA = combinação (threads, scenario_id, governor) -> 40 rotinas por programa,
         30 execuções cada no TCC.

TIDY ("formato longo": em vez de uma coluna por métrica, uma linha por
rotina x métrica x PMU). Colunas:
  program, profile, threads, scenario_id, scenario_name, governor,
  metric, pmu, unit, mean, std, cv_pct, median, min, max
    pmu = "P" ou "E" nas métricas de contador de hardware (ipc, cache_miss,
          cache_miss_rate); "-" nas demais. PMU é a unidade do processador
          que conta eventos (instruções, ciclos, falhas de cache); P-cores
          e E-cores têm PMUs separadas.
    mean, std, cv_pct, median, min, max = média, desvio-padrão amostral,
          coeficiente de variação (%), mediana, mínimo e máximo.
    Células vazias = estatística que não se aplica (ex.: cv_pct das
    temperaturas) — nunca zero.
    Valores gravados com a precisão COMPLETA do cálculo (sem arredondar,
    truncar ou limitar casas); arredondar é papel da apresentação.

Este script NÃO precisa de sudo (só lê CSV) e roda em qualquer SO.

Uso direto (Windows, Linux, macOS):
  python3 summarize/summarize.py --raw <caminho>/results_md/raw_md.csv
  -> grava <caminho>/results_md/summarize_md/md_tidy.csv

Opcionais: --program (padrão: extraído de raw_<X>.csv),
           --outdir  (padrão: <pasta do raw>/summarize_<program>).
Normalmente é chamado pelo summarize.sh, que passa os três parâmetros.

Teste dos cálculos: python3 summarize/tests/verificar.py

Dependências: python3 e pandas.
"""

import argparse
import os
import sys

import pandas as pd

# Permite rodar tanto como módulo quanto como script solto.
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from metrics import load_metrics  # noqa: E402
from metrics._base import describe  # noqa: E402

# Ordem canônica das 40 rotinas.
THREAD_BLOCKS = [1, 2, 4, 8]
GOVERNORS = ["performance", "powersave"]
SCENARIOS = ["s01", "s02", "s03", "s04", "s05"]

# programa -> classe. Mesma tabela do run_benchmark.sh, summarize.sh e
# overhead.sh: se um programa mudar lá, precisa mudar aqui também.
PROGRAM_PROFILE = {
    "md": "cpu", "mandel": "cpu", "lu": "cpu",
    "spmv": "mem", "jacobi": "mem", "bfs": "mem",
    "merge": "io", "huffman": "io", "grep": "io",
}

TIDY_COLS = ["program", "profile", "threads", "scenario_id", "scenario_name",
             "governor", "metric", "pmu", "unit",
             "mean", "std", "cv_pct", "median", "min", "max"]

# Colunas mínimas que o parser precisa encontrar no raw.
REQUIRED = [
    "scenario_id", "scenario_name", "governor", "threads", "run",
    "wall_time_s", "freq_mean_mhz", "pcore_ipc", "ecore_ipc",
    "cpu_migrations", "pcore_cache_misses", "ecore_cache_misses",
    "pcore_cache_miss_rate_pct", "ecore_cache_miss_rate_pct",
    "energy_pkg_j", "energy_cores_j", "temp_mean_c", "temp_max_c",
]


def warn(msg):
    print(f"[summarize] aviso: {msg}", file=sys.stderr)


def load_raw(path):
    if not os.path.isfile(path):
        sys.exit(f"[summarize] ERRO: raw CSV não encontrado: {path}")
    # na_values garante que 'N/A' vire NaN; CRLF é tratado pelo pandas.
    df = pd.read_csv(path, na_values=["N/A"], skipinitialspace=True)
    df.columns = [c.strip() for c in df.columns]
    missing = [c for c in REQUIRED if c not in df.columns]
    if missing:
        sys.exit(f"[summarize] ERRO: colunas ausentes no raw: {missing}")
    for c in ("scenario_id", "scenario_name", "governor"):
        df[c] = df[c].astype(str).str.strip()
    df["threads"] = pd.to_numeric(df["threads"], errors="coerce")
    return df


def check_raw(df):
    """Conferências de sanidade: só avisam, nunca interrompem."""
    sizes = df.groupby(["threads", "scenario_id", "governor"]).size()
    expected = {(t, s, g) for t in THREAD_BLOCKS for s in SCENARIOS for g in GOVERNORS}
    missing = sorted(expected - set(sizes.index))
    for t, s, g in missing:
        warn(f"rotina ausente no raw: threads={t} {s}/{g}")
    if sizes.nunique() > 1:
        warn("rotinas com número de execuções diferente: "
             + ", ".join(f"{k}={v}" for k, v in sizes.value_counts().items()))
    return len(sizes), len(expected), int(sizes.max()) if len(sizes) else 0


def build_tidy(df, metrics, program, profile):
    rows = []
    for threads in THREAD_BLOCKS:
        for governor in GOVERNORS:
            for sid in SCENARIOS:
                g = df[(df["threads"] == threads) & (df["governor"] == governor)
                       & (df["scenario_id"] == sid)]
                if g.empty:
                    continue
                base = {
                    "program": program,
                    "profile": profile,
                    "threads": threads,
                    "scenario_id": sid,
                    "scenario_name": g["scenario_name"].iloc[0],
                    "governor": governor,
                }
                for m in metrics:
                    for pmu, col in m.sources(sid):
                        st = describe(g[col], with_cv=m.cv)
                        if st is None:
                            warn(f"sem valores numéricos: {m.key}/{pmu} em "
                                 f"threads={threads} {sid}/{governor}")
                            continue
                        n_nan = int(pd.to_numeric(g[col], errors="coerce").isna().sum())
                        if n_nan:
                            warn(f"{n_nan} valor(es) N/A em {col} "
                                 f"(threads={threads} {sid}/{governor})")
                        row = dict(base)
                        row.update(metric=m.key, pmu=pmu, unit=m.unit)
                        row.update(st)
                        rows.append(row)
    return pd.DataFrame(rows, columns=TIDY_COLS)


def main():
    ap = argparse.ArgumentParser(
        description="Pós-processa raw_<prog>.csv no tidy (formato longo). "
                    "Roda isolado em qualquer SO (só precisa de python3 + pandas).")
    ap.add_argument("--raw", required=True, help="caminho do raw_<prog>.csv")
    ap.add_argument("--program", default=None,
                    help="nome do programa (ex: md). Padrão: extraído de raw_<X>.csv")
    ap.add_argument("--outdir", default=None,
                    help="pasta de saída. Padrão: <pasta do raw>/summarize_<program>")
    args = ap.parse_args()

    program = args.program
    if program is None:
        base = os.path.basename(args.raw)
        if base.startswith("raw_") and base.endswith(".csv"):
            program = base[len("raw_"):-len(".csv")]
        else:
            sys.exit("[summarize] ERRO: não consegui inferir --program do nome "
                     f"'{base}'. Passe --program explicitamente.")
    profile = PROGRAM_PROFILE.get(program)
    if profile is None:
        sys.exit(f"[summarize] ERRO: programa desconhecido '{program}'. "
                 f"Válidos: {', '.join(PROGRAM_PROFILE)}")
    outdir = args.outdir or os.path.join(
        os.path.dirname(os.path.abspath(args.raw)), f"summarize_{program}")

    df = load_raw(args.raw)
    metrics = load_metrics()
    n_found, n_expected, n_runs = check_raw(df)
    print(f"[summarize] {program} ({profile}): {len(df)} execuções, "
          f"{n_found}/{n_expected} rotinas, até {n_runs} execuções por rotina.")

    tidy = build_tidy(df, metrics, program, profile)
    os.makedirs(outdir, exist_ok=True)
    tidy_path = os.path.join(outdir, f"{program}_tidy.csv")
    tidy.to_csv(tidy_path, index=False, encoding="utf-8")
    print(f"[summarize] {len(tidy)} linhas gravadas em {tidy_path}")


if __name__ == "__main__":
    main()
