#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Validação dos cálculos do summarize.

Estratégia: recalcular cada valor do tidy de forma INDEPENDENTE, só com a
biblioteca padrão do Python (csv + statistics), sem pandas e sem importar o
código de cálculo do pipeline, e comparar com o tidy que o summarize grava.
Se as duas implementações concordam em todas as células, ganhamos confiança
de que a lógica está correta: média, desvio ddof=1, CV, mediana, mín., máx.,
mascaramento N/A, regra P/E (s01 com P e E separados) e CV vazio nas
temperaturas.

O que este teste conhece por conta própria (de propósito, sem importar):
  - quais colunas do raw alimentam cada métrica (TABELA abaixo);
  - quais métricas não têm CV;
  - a regra P/E por cenário.
Se alguém mudar essas regras no pipeline sem mudar aqui, o teste acusa.

Os dados de teste estão em fixture_mini.csv: um raw pequeno e inventado
(3 cenários, s01, s03 e s04, com 5 execuções cada, como se fossem do md), com valores escolhidos para que as contas
possam ser conferidas à mão (exemplos no fim da execução).

Roda em qualquer SO (a partir da pasta scripts/):
  python3 summarize/tests/verificar.py
Termina com "VALIDAÇÃO OK" (código 0) ou com a lista de divergências
(código 1).
"""
import csv
import math
import os
import statistics
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
PKG = os.path.dirname(HERE)                         # .../summarize
FIXTURE = os.path.join(HERE, "fixture_mini.csv")
TOL = 1e-6

# metric -> (pmu, coluna do raw, tem CV)
TABELA = {
    "tempo_execucao":  [("-", "wall_time_s", True)],
    "frequencia":      [("-", "freq_mean_mhz", True)],
    "ipc":             [("P", "pcore_ipc", True), ("E", "ecore_ipc", True)],
    "migracoes":       [("-", "cpu_migrations", True)],
    "cache_miss":      [("P", "pcore_cache_misses", True), ("E", "ecore_cache_misses", True)],
    "cache_miss_rate": [("P", "pcore_cache_miss_rate_pct", True),
                        ("E", "ecore_cache_miss_rate_pct", True)],
    "energia_pkg":     [("-", "energy_pkg_j", True)],
    "energia_cores":   [("-", "energy_cores_j", True)],
    "temperatura":     [("-", "temp_mean_c", False)],
    "temperatura_max": [("-", "temp_max_c", False)],
}
LADOS = {"s01": {"P", "E"}, "s02": {"P"}, "s03": {"P"}, "s04": {"E"}, "s05": {"E"}}


def ler_csv(path):
    with open(path, newline="", encoding="utf-8") as f:
        return [{k: v.strip() for k, v in r.items()} for r in csv.DictReader(f)]


def floats(rows, col):
    out = []
    for r in rows:
        v = r.get(col, "")
        if v not in ("", "N/A"):
            out.append(float(v))
    return out


def esperado(vals, com_cv):
    """Estatísticas calculadas à mão, com a stdlib."""
    media = statistics.mean(vals)
    desvio = statistics.stdev(vals) if len(vals) > 1 else None
    cv = desvio / media * 100 if (com_cv and desvio is not None and media != 0) else None
    return {"mean": media, "std": desvio, "cv_pct": cv,
            "median": statistics.median(vals), "min": min(vals), "max": max(vals)}


def igual(obtido, esp):
    if esp is None:
        return obtido == ""
    if obtido == "":
        return False
    return math.isclose(float(obtido), esp, rel_tol=1e-12, abs_tol=TOL)


def main():
    # 1) roda o pipeline de verdade sobre o fixture, numa pasta temporária
    with tempfile.TemporaryDirectory() as tmp:
        cmd = [sys.executable, os.path.join(PKG, "summarize.py"),
               "--raw", FIXTURE, "--program", "md", "--outdir", tmp]
        res = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                             universal_newlines=True)
        if res.returncode != 0:
            sys.exit("summarize.py falhou:\n" + res.stderr)
        tidy = ler_csv(os.path.join(tmp, "md_tidy.csv"))

    raw = ler_csv(FIXTURE)
    falhas, total = 0, 0

    # 2) cada linha esperada existe e cada estatística confere
    chaves_esperadas = set()
    for sid in sorted({r["scenario_id"] for r in raw}):
        grupo = [r for r in raw if r["scenario_id"] == sid]
        for metric, fontes in TABELA.items():
            for pmu, col, com_cv in fontes:
                if pmu != "-" and pmu not in LADOS[sid]:
                    continue
                chaves_esperadas.add((sid, metric, pmu))
                linha = [t for t in tidy if t["scenario_id"] == sid
                         and t["metric"] == metric and t["pmu"] == pmu]
                total += 1
                if len(linha) != 1:
                    falhas += 1
                    print(f"  FALHA {sid} {metric}/{pmu}: {len(linha)} linha(s) no tidy")
                    continue
                esp = esperado(floats(grupo, col), com_cv)
                for st, v in esp.items():
                    total += 1
                    if not igual(linha[0][st], v):
                        falhas += 1
                        print(f"  FALHA {sid} {metric}/{pmu} {st}: "
                              f"pipeline={linha[0][st]!r} esperado={v!r}")

    # 3) nenhuma linha a mais (ex.: lado E no s01, lado E em p-core)
    for t in tidy:
        total += 1
        if (t["scenario_id"], t["metric"], t["pmu"]) not in chaves_esperadas:
            falhas += 1
            print(f"  FALHA linha inesperada: {t['scenario_id']} {t['metric']}/{t['pmu']}")

    print(f"Fixture: {FIXTURE}")
    print(f"{total - falhas}/{total} verificações conferem "
          f"({len(chaves_esperadas)} linhas do tidy x 6 estatísticas + existência).")

    print("\n--- Exemplos conferíveis na mão ---")
    print("tempo s01 = [100,110,120,130,140] -> média 120, mediana 120, "
          "desvio 15,8114, CV 13,18%, mín 100, máx 140")
    print("migrações s03 = [20,21,22,23,90] -> média 35,2 mas mediana 22 "
          "(um valor extremo puxa a média, não a mediana)")
    print("temperatura s04 = [50,51,52,53,60] -> média 53,2, mediana 52, CV vazio")
    print("ipc s01: linha P = média [0.30..0.38] = 0.34 ; linha E = média [2.0..2.4] = 2.2")

    if falhas:
        sys.exit(f"\nVALIDAÇÃO FALHOU: {falhas} verificação(ões) divergente(s).")
    print("\nVALIDAÇÃO OK: pipeline e cálculo independente concordam.")


if __name__ == "__main__":
    main()
