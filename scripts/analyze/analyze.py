#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
ARQUIVO:  analyze/analyze.py
FUNÇÃO:   última etapa do fluxo: a partir dos tidys do summarize, calcula as
          métricas derivadas e gera as tabelas (LaTeX + CSV) e os gráficos
          (PDF + PNG) usados na monografia (Seção 3.9).

ONDE ENTRA NO FLUXO
  coleta (run_benchmark.sh) -> raw_<prog>.csv
  summarize                 -> <prog>_tidy.csv
  analyze (este arquivo)    -> outputs/<out>/metrics, tables e graphs

ETAPAS
  1) metrics: métricas derivadas (speedup, potência, correlação...), uma
     por módulo em metrics/; gravadas em metrics/<NAME>.csv.
  2) tables:  tabelas, uma por módulo em tables/; gravadas como .tex
     (pronto para \\input{} no LaTeX) e .csv com os mesmos valores.
  3) graphs:  gráficos, um por módulo em graphs/; gravados como .pdf (para o
     LaTeX) e .png (prévia).

USO (a partir da pasta scripts/)
  python3 analyze/analyze.py --benchmarks benchmark_cpu_bound_i9 \\
          benchmark_memory_bound_i9 benchmark_io_bound_i9 \\
          --etapas metrics,tables,graphs --calc speedup potencia --out resultados

  Mapeamento de threads (tabelas e gráficos 'mapeamento'):
  python3 analyze/analyze.py --benchmarks benchmark_cpu_bound_i9 \\
          benchmark_memory_bound_i9 benchmark_io_bound_i9 \\
          --threadmap cpu_thread_mapping memory_thread_mapping io_thread_mapping \\
          --calc mapeamento --out resultados

  Overhead das ferramentas (tabela 'overhead'):
  python3 analyze/analyze.py --benchmarks benchmark_cpu_bound_i9 \\
          benchmark_memory_bound_i9 benchmark_io_bound_i9 \\
          --overhead overhead_cpu overhead_mem overhead_io overhead_md \\
          --calc overhead --out resultados

PARÂMETROS
  --benchmarks  nomes das pastas de sessão em outputs/ (separados por espaço
                ou vírgula). Também aceita um caminho de pasta existente.
                Dentro de cada uma, todos os *_tidy.csv são encontrados sozinhos
                (inclusive em subpastas). Obrigatório.
  --etapas      metrics, tables, graphs (padrão: as três).
  --calc        quais itens gerar, pelo nome (espaço ou vírgula). Padrão: todos.
                Nomes disponíveis: veja --help ou rode com um nome inválido.
                Cada nome agrupa o que leva esse nome nas três etapas; ex.:
                'potencia' = metrics/potencia.csv + tables/potencia_*.
                Arquivos de outros itens já existentes na pasta NÃO são apagados.
  --threadmap   (opcional) pastas de sessão do mapeamento de threads em
                outputs/ (threadmap_<prog>/raw_map_<prog>.csv,
                raw_turbostat_map_<prog>.csv, energy_map_<prog>.csv). Sem ela,
                os itens que dependem do mapeamento são pulados.
  --overhead    (opcional) pastas de sessão da medição de overhead em
                outputs/ (overhead_results.csv). Se um programa aparece em mais
                de uma sessão, vale a sessão com MENOS programas (a reexecução
                isolada; ex.: md de overhead_md, não de overhead_cpu).
                Sem ela, os itens que dependem do overhead são pulados.
  --out         nome da pasta de saída, criada em outputs/<out>/.
                Os arquivos gerados são SOBRESCRITOS a cada execução.
  (outputs/ é a pasta ao lado de scripts/.)

USO NO TCC
  Todas as tabelas e gráficos da monografia, de uma vez:
  python3 analyze/analyze.py --benchmarks benchmark_cpu_bound_i9 \\
          benchmark_memory_bound_i9 benchmark_io_bound_i9 \\
          --threadmap cpu_thread_mapping memory_thread_mapping io_thread_mapping \\
          --overhead overhead_cpu overhead_mem overhead_io overhead_md \\
          --out resultados_final

ARQUITETURA (mesma ideia do summarize: um arquivo por item, descoberta
automática, ordem pelo prefixo numérico do nome do arquivo):
  metrics/mXX_*.py  NAME + compute(tidy) -> DataFrame   -> metrics/<NAME>.csv
                    (com USES_RAW = True: compute(tidy, ctx); ctx.raw.get(prog)
                     devolve o raw_<prog>.csv, encontrado nas mesmas pastas)
  tables/tXX_*.py   NAME + REQUIRES + build(ctx)         -> [(arquivo, df, tex)]
  graphs/gXX_*.py   NAME + REQUIRES + build(ctx, outdir) -> [arquivos gerados]
  REQUIRES = métricas de que a tabela/gráfico depende.
  USES_TMAP = True: a tabela/gráfico usa o mapeamento de threads (ctx.tmap.get(prog)
                    devolve mapa, turbostat e energia; amostra 1 já descartada).
  USES_OVERHEAD = True: usa a medição de overhead (ctx.overhead = DataFrame com
                    as linhas de overhead_results.csv já consolidadas).
  Para criar um item novo basta acrescentar um arquivo na pasta certa.
  Os "Objetivos N" citados no topo de cada módulo são os objetivos
  específicos numerados da monografia (Capítulo 1).

Uma métrica é calculada em memória quando foi pedida em --calc OU quando uma
tabela/gráfico pedido depende dela; o CSV só é gravado se ela foi pedida em
--calc e 'metrics' estiver em --etapas.

DEPENDÊNCIAS: python3 (3.8+), pandas, matplotlib. Não precisa de sudo.
"""

import argparse
import glob
import os
import sys
from types import SimpleNamespace

import pandas as pd

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import graphs  # noqa: E402
import metrics  # noqa: E402
import tables  # noqa: E402
from common import ensure_dir, load_modules  # noqa: E402

OUTPUTS_ROOT = os.path.normpath(os.path.join(HERE, "..", "..", "outputs"))
ETAPAS_VALIDAS = ["metrics", "tables", "graphs"]


def log(msg):
    print(f"[analyze] {msg}")


def split_list(values):
    out = []
    for v in values:
        out += [x.strip() for x in v.split(",") if x.strip()]
    return out


def find_tidys(benchmarks):
    files = []
    for b in benchmarks:
        root = b if os.path.isdir(b) else os.path.join(OUTPUTS_ROOT, b)
        if not os.path.isdir(root):
            sys.exit(f"[analyze] ERRO: pasta do benchmark não encontrada: {root}")
        found = sorted(glob.glob(os.path.join(root, "**", "*_tidy.csv"), recursive=True))
        if not found:
            sys.exit(f"[analyze] ERRO: nenhum *_tidy.csv dentro de {root}")
        log(f"{b}: {len(found)} tidy(s) -> "
            + ", ".join(os.path.basename(f) for f in found))
        files += found
    return files


def find_raws(benchmarks):
    """raw_<prog>.csv dentro das pastas de benchmark (ignora turbostat_raw_*)."""
    out = {}
    for b in benchmarks:
        root = b if os.path.isdir(b) else os.path.join(OUTPUTS_ROOT, b)
        for f in sorted(glob.glob(os.path.join(root, "**", "raw_*.csv"), recursive=True)):
            name = os.path.basename(f)
            if name.startswith("raw_") and not name.startswith("turbostat_"):
                out[name[len("raw_"):-len(".csv")]] = f
    return out


class RawLoader:
    """Carrega o raw de um programa só quando algum cálculo pede (lazy)."""

    def __init__(self, paths):
        self.paths, self._cache = paths, {}

    def get(self, program):
        if program not in self._cache:
            if program not in self.paths:
                sys.exit(f"[analyze] ERRO: raw_{program}.csv não encontrado nas pastas "
                         "de benchmark informadas.")
            df = pd.read_csv(self.paths[program], na_values=["N/A"],
                             float_precision="round_trip")
            df["scenario_id"] = df["scenario_id"].astype(str).str.strip()
            df["governor"] = df["governor"].astype(str).str.strip()
            self._cache[program] = df
        return self._cache[program]


def find_tmaps(sessoes):
    """threadmap_<prog>/ dentro das pastas de sessão do mapeamento de threads."""
    out = {}
    for b in sessoes:
        root = b if os.path.isdir(b) else os.path.join(OUTPUTS_ROOT, b)
        if not os.path.isdir(root):
            sys.exit(f"[analyze] ERRO: pasta do mapeamento não encontrada: {root}")
        for f in sorted(glob.glob(os.path.join(root, "**", "raw_map_*.csv"), recursive=True)):
            out[os.path.basename(f)[len("raw_map_"):-len(".csv")]] = os.path.dirname(f)
    if not out:
        sys.exit("[analyze] ERRO: nenhum raw_map_<prog>.csv dentro das pastas de --threadmap.")
    return out


class TmapLoader:
    """Mapeamento de threads de um programa (lazy). A amostra 1 de cada rotina é
    descartada aqui: ela é coletada antes de as threads se estabilizarem e não tem
    amostra correspondente do turbostat (Seção 3.11 da monografia)."""

    def __init__(self, dirs):
        self.dirs, self._cache = dirs, {}

    def programas(self):
        return list(self.dirs)

    def get(self, program):
        if program not in self._cache:
            if program not in self.dirs:
                sys.exit(f"[analyze] ERRO: mapeamento de '{program}' não encontrado nas "
                         "pastas de --threadmap.")
            d = self.dirs[program]

            def ler(nome):
                df = pd.read_csv(os.path.join(d, f"{nome}_{program}.csv"),
                                 float_precision="round_trip")
                df["scenario_id"] = df["scenario_id"].astype(str).str.strip()
                df["governor"] = df["governor"].astype(str).str.strip()
                return df
            mapa, turbo = ler("raw_map"), ler("raw_turbostat_map")
            mapa["state"] = mapa["state"].astype(str).str.strip()
            self._cache[program] = SimpleNamespace(
                mapa=mapa[mapa["sample"] > 1].copy(),
                turbo=turbo[turbo["sample"] > 1].copy(),
                energia=ler("energy_map"))
        return self._cache[program]


def load_overhead(sessoes):
    """Junta os overhead_results.csv. Programa repetido em mais de uma sessão:
    fica o da sessão com menos programas, que é a reexecução isolada. No TCC, o MD
    foi medido de novo na sessão overhead_md (motivo na Seção 3.10 da monografia)."""
    partes = []
    for b in sessoes:
        root = b if os.path.isdir(b) else os.path.join(OUTPUTS_ROOT, b)
        f = os.path.join(root, "overhead_results.csv")
        if not os.path.isfile(f):
            sys.exit(f"[analyze] ERRO: overhead_results.csv não encontrado em {root}")
        df = pd.read_csv(f, na_values=["N/A"], float_precision="round_trip")
        df["program"] = df["program"].astype(str).str.strip()
        df["condition"] = df["condition"].astype(str).str.strip()
        df["sessao"] = os.path.basename(os.path.normpath(root))
        df["n_programas_sessao"] = df["program"].nunique()
        partes.append(df)
    df = pd.concat(partes, ignore_index=True)
    escolha = (df.groupby(["program", "sessao"])["n_programas_sessao"].first().reset_index()
               .sort_values(["program", "n_programas_sessao", "sessao"])
               .drop_duplicates("program"))
    for _, r in escolha.iterrows():
        outras = sorted(set(df.loc[df["program"] == r["program"], "sessao"]) - {r["sessao"]})
        if outras:
            log(f"overhead: '{r['program']}' de {r['sessao']} (ignorado em {', '.join(outras)})")
    df = df.merge(escolha[["program", "sessao"]], on=["program", "sessao"])
    return df.drop(columns="n_programas_sessao")


def load_tidy(files):
    # float_precision="round_trip": lê exatamente o número gravado no tidy
    # (o leitor rápido padrão pode alterar a 16ª casa).
    df = pd.concat([pd.read_csv(f, float_precision="round_trip") for f in files],
                   ignore_index=True)
    dup = df.duplicated(["program", "threads", "scenario_id", "governor", "metric", "pmu"])
    if dup.any():
        sys.exit("[analyze] ERRO: o mesmo programa aparece em mais de um tidy "
                 f"({sorted(set(df.loc[dup, 'program']))}). Informe cada benchmark uma vez.")
    return df


def main():
    ap = argparse.ArgumentParser(description="Etapa de análise: métricas derivadas, "
                                             "tabelas e gráficos a partir dos tidys.")
    ap.add_argument("--benchmarks", nargs="+", required=True,
                    help="pastas de sessão em outputs/ (espaço ou vírgula)")
    ap.add_argument("--etapas", default="metrics,tables,graphs",
                    help="subconjunto de: metrics,tables,graphs")
    ap.add_argument("--calc", nargs="+", default=None,
                    help="itens a gerar (padrão: todos). Ex.: --calc speedup potencia")
    ap.add_argument("--threadmap", nargs="+", default=None,
                    help="pastas de sessão do mapeamento de threads em outputs/ (opcional)")
    ap.add_argument("--overhead", nargs="+", default=None,
                    help="pastas de sessão da medição de overhead em outputs/ (opcional)")
    ap.add_argument("--out", required=True, help="pasta de saída em outputs/")
    args = ap.parse_args()

    etapas = split_list([args.etapas])
    bad = [e for e in etapas if e not in ETAPAS_VALIDAS]
    if bad:
        sys.exit(f"[analyze] ERRO: etapa(s) inválida(s): {bad}. Válidas: {ETAPAS_VALIDAS}")
    if os.sep in args.out or "/" in args.out:
        sys.exit("[analyze] ERRO: --out é só o nome da pasta (ela é criada em outputs/).")

    mods = {"metrics": load_modules(metrics), "tables": load_modules(tables),
            "graphs": load_modules(graphs)}
    disponiveis = []
    for lst in mods.values():
        for m in lst:
            if m.NAME not in disponiveis:
                disponiveis.append(m.NAME)
    calc = split_list(args.calc) if args.calc else list(disponiveis)
    bad = [c for c in calc if c not in disponiveis]
    if bad:
        sys.exit(f"[analyze] ERRO: --calc inválido: {bad}. Disponíveis: {disponiveis}")

    sel_tables = [m for m in mods["tables"] if m.NAME in calc] if "tables" in etapas else []
    sel_graphs = [m for m in mods["graphs"] if m.NAME in calc] if "graphs" in etapas else []
    tmap = None
    if args.threadmap:
        tmap = TmapLoader(find_tmaps(split_list(args.threadmap)))
        log(f"mapeamento de threads: {', '.join(tmap.programas())}")
    overhead = load_overhead(split_list(args.overhead)) if args.overhead else None
    # itens que dependem de dados opcionais (--threadmap, --overhead) não
    # informados são pulados, com aviso na tela
    faltam = []
    if tmap is None:
        faltam.append(("USES_TMAP", "--threadmap"))
    if overhead is None:
        faltam.append(("USES_OVERHEAD", "--overhead"))
    for attr, flag in faltam:
        pulados = [m for m in sel_tables + sel_graphs if getattr(m, attr, False)]
        if pulados:
            log(f"sem {flag}: pulando " + ", ".join(sorted(set(
                f"{m.__name__.split('.')[0]}/{m.NAME}" for m in pulados))))
        sel_tables = [m for m in sel_tables if m not in pulados]
        sel_graphs = [m for m in sel_graphs if m not in pulados]
    needed = set(c for c in calc)
    for m in sel_tables + sel_graphs:
        needed |= set(getattr(m, "REQUIRES", []))

    tidy = load_tidy(find_tidys(split_list(args.benchmarks)))
    out_root = ensure_dir(os.path.join(OUTPUTS_ROOT, args.out))
    log(f"{tidy['program'].nunique()} programa(s) carregado(s); saída em {out_root}")
    log(f"itens: {', '.join(calc)} | etapas: {', '.join(etapas)}")

    ctx = SimpleNamespace(tidy=tidy, metrics={}, tmap=tmap, overhead=overhead,
                          raw=RawLoader(find_raws(split_list(args.benchmarks))))

    # 1) métricas derivadas (em memória quando pedidas ou exigidas)
    for mod in mods["metrics"]:
        if mod.NAME not in needed:
            continue
        # métricas que precisam do raw declaram USES_RAW = True e recebem ctx
        if getattr(mod, "USES_RAW", False):
            ctx.metrics[mod.NAME] = mod.compute(tidy, ctx)
        else:
            ctx.metrics[mod.NAME] = mod.compute(tidy)
        if "metrics" in etapas and mod.NAME in calc:
            path = os.path.join(ensure_dir(os.path.join(out_root, "metrics")), f"{mod.NAME}.csv")
            ctx.metrics[mod.NAME].to_csv(path, index=False, encoding="utf-8")
            log(f"metrics/{mod.NAME}.csv ({len(ctx.metrics[mod.NAME])} linhas)")

    # 2) tabelas
    if sel_tables:
        tdir = ensure_dir(os.path.join(out_root, "tables"))
        for mod in sel_tables:
            for fname, df, tex in mod.build(ctx):
                df.to_csv(os.path.join(tdir, fname + ".csv"), index=False, encoding="utf-8")
                with open(os.path.join(tdir, fname + ".tex"), "w", encoding="utf-8") as f:
                    f.write(tex)
                log(f"tables/{fname}.tex + .csv")

    # 3) gráficos
    if sel_graphs:
        gdir = ensure_dir(os.path.join(out_root, "graphs"))
        for mod in sel_graphs:
            for f in mod.build(ctx, gdir):
                log(f"graphs/{os.path.basename(f)}")

    log("concluído.")


if __name__ == "__main__":
    main()
