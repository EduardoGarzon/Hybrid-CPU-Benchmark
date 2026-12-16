# -*- coding: utf-8 -*-
"""
ARQUIVO:  analyze/common.py
FUNÇÃO:   constantes e funções usadas por todos os módulos do analyze.

Nomes exibidos (programas, cenários, classes), ordem de apresentação,
formatação de números em pt-BR, montagem de tabelas LaTeX e o estilo dos
gráficos ficam aqui, em um lugar só, para que tabelas e gráficos usem sempre
os mesmos nomes, ordem e aparência. Não é executado sozinho.
"""

import importlib
import os
import pkgutil

# ---------------------------------------------------------------------------
# Ordem e rótulos (iguais aos da monografia)
# ---------------------------------------------------------------------------
PROFILE_ORDER = ["cpu", "mem", "io"]
PROFILE_LABEL = {"cpu": "CPU-bound", "mem": "Memory-bound", "io": "I/O-bound"}
# Como a classe aparece nas legendas das tabelas (termo em inglês em itálico,
# minúsculo no meio da frase, como na monografia)
PROFILE_TEX = {"cpu": r"\textit{CPU-bound}", "mem": r"\textit{memory-bound}",
               "io": r"\textit{I/O-bound}"}

# Ordem de apresentação dentro de cada classe, a mesma das tabelas e figuras
# da monografia.
PROGRAM_ORDER = {
    "cpu": ["md", "mandel", "lu"],
    "mem": ["spmv", "jacobi", "bfs"],
    "io": ["merge", "grep", "huffman"],
}
PROGRAM_LABEL = {
    "md": "Molecular Dynamics", "mandel": "Mandelbrot", "lu": "LU Decomposition",
    "spmv": "SpMV", "jacobi": "Jacobi", "bfs": "BFS",
    "merge": "External Merge Sort", "grep": "Parallel Grep", "huffman": "Huffman",
}

SCENARIO_ORDER = ["s01", "s02", "s03", "s04", "s05"]
SCENARIO_LABEL = {
    "s01": "Linux Scheduler", "s02": "P-cores Only", "s03": "P-cores Pinned",
    "s04": "E-cores Only", "s05": "E-cores Pinned",
}
# Todas as tabelas e gráficos mostram os 5 cenários: nenhum dado é omitido
# na apresentação.

GOVERNOR_ORDER = ["performance", "powersave"]
THREADS = [1, 2, 4, 8]


# ---------------------------------------------------------------------------
# Formatação pt-BR
# ---------------------------------------------------------------------------
def fmt(x, nd=2):
    """Número com vírgula decimal (pt-BR). Vazio se não houver valor."""
    if x is None or x != x:  # None ou NaN
        return ""
    return f"{x:.{nd}f}".replace(".", ",")


def latex_escape(s):
    for a, b in (("\\", r"\textbackslash{}"), ("&", r"\&"), ("%", r"\%"),
                 ("_", r"\_"), ("#", r"\#"), ("$", r"\$")):
        s = s.replace(a, b)
    return s


def latex_table(caption, label, colspec, header_lines, body_lines,
                fonte="Elaborado pelo autor.", tabcolsep=None):
    """Tabela no estilo da monografia (abnTeX2: \\hline, \\footnotesize, [H]).

    header_lines/body_lines: linhas já no formato LaTeX, sem o '\\\\' final.
    Usa só pacotes já carregados pela monografia (nenhum novo).
    """
    out = [r"\begin{table}[H]", r"\centering",
           rf"\caption{{{caption}}}", rf"\label{{{label}}}", r"\footnotesize"]
    if tabcolsep:  # espaçamento entre colunas (só nesta tabela)
        out.append(rf"\setlength{{\tabcolsep}}{{{tabcolsep}}}")
    out += [
           rf"\begin{{tabular}}{{{colspec}}}", r"\hline"]
    out += [l + r" \\" for l in header_lines]
    out.append(r"\hline")
    for l in body_lines:
        out.append(r"\hline" if l == "HLINE" else l + r" \\")
    out += [r"\hline", r"\end{tabular}", rf"\legend{{Fonte: {fonte}}}",
            r"\end{table}", ""]
    return "\n".join(out)


def nome_bloco(texto, n_linhas, k, italico=False):
    """Rótulo em negrito centralizado na vertical num bloco de n_linhas (sem
    pacote novo: a monografia não carrega o multirow). Vai na linha
    k = n_linhas // 2 e, se o bloco tiver nº par de linhas, sobe meia linha.
    Nas demais linhas do bloco, vazio. italico=True: negrito e itálico (termos
    em inglês, como CPU-bound)."""
    if k != n_linhas // 2:
        return ""
    txt = latex_escape(texto)
    if italico:
        txt = r"\textit{" + txt + "}"
    txt = r"\textbf{" + txt + "}"
    if n_linhas % 2 == 0:
        return r"\raisebox{0.5\normalbaselineskip}[0pt][0pt]{" + txt + "}"
    return txt


# ---------------------------------------------------------------------------
# Descoberta de módulos (mesmo padrão do summarize/metrics)
# ---------------------------------------------------------------------------
def load_modules(package):
    """Importa todos os módulos do pacote (exceto os que começam com '_'),
    em ordem alfabética do nome do arquivo (prefixo numérico define a ordem)."""
    mods = []
    for info in sorted(pkgutil.iter_modules(package.__path__), key=lambda m: m.name):
        if info.name.startswith("_"):
            continue
        mods.append(importlib.import_module(f"{package.__name__}.{info.name}"))
    return mods


def sort_rows(df):
    """Ordena por classe, programa, governor, cenário e threads (ordem da
    monografia), para os CSVs ficarem legíveis."""
    order = {
        "profile": {p: i for i, p in enumerate(PROFILE_ORDER)},
        "program": {p: i for i, p in enumerate(sum(PROGRAM_ORDER.values(), []))},
        "governor": {g: i for i, g in enumerate(GOVERNOR_ORDER)},
        "scenario_id": {s: i for i, s in enumerate(SCENARIO_ORDER)},
    }
    cols = [c for c in ("profile", "program", "governor", "scenario_id", "threads")
            if c in df.columns]
    key = lambda s: s.map(order[s.name]) if s.name in order else s  # noqa: E731
    return df.sort_values(cols, key=key).reset_index(drop=True)


def mpl_setup():
    """Fixa a aparência dos gráficos para sair igual em qualquer máquina:
    fonte DejaVu Sans (vem junto com o matplotlib) e fontes TrueType (42)
    embutidas no PDF, mais adequadas para inclusão no LaTeX."""
    import matplotlib
    matplotlib.rcParams["font.family"] = "DejaVu Sans"
    matplotlib.rcParams["pdf.fonttype"] = 42
    matplotlib.rcParams["svg.fonttype"] = "none"


def ensure_dir(path):
    os.makedirs(path, exist_ok=True)
    return path


# Temperatura-teto do i9-14900K (TjMax): ao atingi-la o processador é obrigado
# a reduzir a frequência (throttling térmico).
TJMAX_C = 100


# ---------------------------------------------------------------------------
# Estilo comum dos gráficos (mesma codificação em todas as figuras)
# ---------------------------------------------------------------------------
# Cor de cada cenário. Só 3 cores: azul (Linux Scheduler), laranja
# (P-cores) e verde-água (E-cores), escolhidas para se distinguirem bem entre
# si em fundo branco.
COR = {"s01": "#2a78d6", "s03": "#eb6834", "s05": "#1baf7a",
       # Os cenários Only usam a cor do seu tipo de núcleo; Only e Pinned são
       # diferenciados pelo estilo da linha (LINHA_AFINIDADE) e pelo marcador.
       "s02": "#eb6834", "s04": "#1baf7a"}
MARCADOR = {"s01": "o", "s03": "s", "s05": "^", "s02": "D", "s04": "D"}
# Estilo de linha por afinidade (gráficos com os 5 cenários): cheia para
# Linux Scheduler e Pinned, pontilhada para Only.
LINHA_AFINIDADE = {"s01": "-", "s02": (0, (1, 1.6)), "s03": "-",
                   "s04": (0, (1, 1.6)), "s05": "-"}
LINHA = {"performance": "-", "powersave": (0, (4, 2))}
TINTA, TINTA_2, GRADE = "#1f1f1f", "#55534e", "#e4e2dd"


def _fmt_br(x, _pos):
    """Rótulo de eixo com vírgula decimal."""
    s = f"{x:g}"
    return s.replace(".", ",")


def estilo_eixos(ax):
    """Eixos discretos, grade clara e números com vírgula decimal."""
    from matplotlib.ticker import FuncFormatter
    for lado in ("top", "right"):
        ax.spines[lado].set_visible(False)
    for lado in ("left", "bottom"):
        ax.spines[lado].set_color(TINTA_2)
        ax.spines[lado].set_linewidth(0.6)
    ax.tick_params(colors=TINTA_2, labelsize=7, width=0.6, length=3)
    ax.grid(True, color=GRADE, linewidth=0.5)
    ax.set_axisbelow(True)
    ax.xaxis.set_major_formatter(FuncFormatter(_fmt_br))
    ax.yaxis.set_major_formatter(FuncFormatter(_fmt_br))
