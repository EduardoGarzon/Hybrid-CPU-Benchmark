#!/usr/bin/env bash
# =============================================================================
# ARQUIVO:  summarize.sh
# FUNÇÃO:   resumir os dados brutos da coleta (1 linha por execução) em
#           estatísticas por rotina (média, desvio-padrão, CV, mediana...)
# =============================================================================
#
# ONDE ENTRA NO FLUXO DO PROJETO
#   1. run_benchmark.sh  coleta: grava raw_<prog>.csv, 1 linha por execução
#   2. summarize.sh      ESTE: resume cada rotina -> <prog>_tidy.csv
#   3. analyze.py        calcula speedup, EDP etc. e gera tabelas e figuras
#   Rotina = uma combinação de cenário x número de threads x governor. Cada
#   programa tem 40 rotinas (5 cenários x 4 números de threads x 2
#   governors), e cada rotina foi executada 30 vezes.
#
# O QUE O SCRIPT FAZ
#   Este arquivo só prepara o trabalho: confere os parâmetros, monta os
#   caminhos de cada programa dentro da sessão e chama, para cada programa,
#   o summarize/summarize.py, que faz as contas (ver o cabeçalho dele).
#   Não precisa de sudo: só lê e grava arquivos CSV.
#
# PARÂMETROS (todos obrigatórios)
#   --name      pasta da sessão de coleta, em outputs/<name>/
#   --profiles  classes: cpu, mem, io (separadas por vírgula)
#   --programs  programas: md, mandel, lu, spmv, jacobi, bfs, merge, huffman,
#               grep (separados por vírgula; cada um precisa ser de uma
#               classe listada em --profiles)
#
# USO (a partir da pasta scripts/)
#   ./summarize.sh --name <sessao> --profiles <cpu,mem,io> --programs <p1,p2,...>
#   Sem bash (ex.: no Windows), o mesmo resultado, um programa por vez:
#     python3 summarize/summarize.py --raw <caminho>/results_md/raw_md.csv
#
# ENTRADA E SAÍDA (por programa)
#   lê:    outputs/<name>/benchmark_<classe>_bound/results_<prog>/raw_<prog>.csv
#   grava: .../results_<prog>/summarize_<prog>/<prog>_tidy.csv
#   O formato do tidy está descrito no cabeçalho do summarize/summarize.py.
#
# COMANDOS USADOS NO TCC (uma sessão de coleta por classe)
#   ./summarize.sh --name benchmark_cpu_bound_i9 --profiles cpu --programs md,mandel,lu
#   ./summarize.sh --name benchmark_memory_bound_i9 --profiles mem --programs spmv,jacobi,bfs
#   ./summarize.sh --name benchmark_io_bound_i9 --profiles io --programs merge,huffman,grep
#
# DEPENDÊNCIAS
#   bash, python3 e a biblioteca pandas.
# =============================================================================
# -e: para no primeiro erro; -u: erro se usar variável não definida;
# -o pipefail: um erro no meio de um '|' também conta como erro.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUTPUTS_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)/outputs"
PY_SUMMARIZE="${SCRIPT_DIR}/summarize/summarize.py"

# Tabelas copiadas do run_benchmark.sh: se um programa mudar lá, precisa
# mudar aqui também.
#   PROFILE_DIR      nome da subpasta de cada classe dentro da sessão
#   PROGRAM_PROFILE  classe de cada programa
declare -A PROFILE_DIR=(
    [cpu]="benchmark_cpu_bound"
    [mem]="benchmark_memory_bound"
    [io]="benchmark_io_bound"
)
declare -A PROGRAM_PROFILE=(
    [md]="cpu"      [mandel]="cpu"   [lu]="cpu"
    [spmv]="mem"    [jacobi]="mem"   [bfs]="mem"
    [merge]="io"    [huffman]="io"   [grep]="io"
)
VALID_PROFILES="cpu mem io"

# ---- helpers de log ---------------------------------------------------------
c_red=$'\e[31m'; c_grn=$'\e[32m'; c_yel=$'\e[33m'; c_rst=$'\e[0m'
log_info() { echo "[summarize] $*"; }
log_ok()   { echo "${c_grn}[summarize] $*${c_rst}"; }
log_warn() { echo "${c_yel}[summarize] $*${c_rst}" >&2; }
die()      { echo "${c_red}[summarize] ERRO: $*${c_rst}" >&2; exit 1; }

usage() {
    cat <<EOF
Uso: ./summarize.sh --name <sessao> --profiles <lista> --programs <lista>

  --name       Nome da pasta da sessão em outputs/<nome>/.
  --profiles   Perfis a processar: cpu, mem, io (separados por vírgula).
  --programs   Programas a processar (separados por vírgula).
               md,mandel,lu (cpu) | spmv,jacobi,bfs (mem) | merge,huffman,grep (io)

Exemplo:
  ./summarize.sh --name benchmark_cpu_bound_i9 --profiles cpu --programs md,mandel,lu
EOF
}

# ---- parsing de flags -------------------------------------------------------
ARG_NAME=""; ARG_PROFILES=""; ARG_PROGRAMS=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --name)
            [[ $# -ge 2 && "${2:0:2}" != "--" ]] || die "Flag --name requer um valor."
            ARG_NAME="$2"; shift 2 ;;
        --profiles)
            [[ $# -ge 2 && "${2:0:2}" != "--" ]] || die "Flag --profiles requer um valor."
            ARG_PROFILES="$2"; shift 2 ;;
        --programs)
            [[ $# -ge 2 && "${2:0:2}" != "--" ]] || die "Flag --programs requer um valor."
            ARG_PROGRAMS="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) die "Flag desconhecida: '$1' (use --help)." ;;
    esac
done

[[ -n "$ARG_NAME"     ]] || die "Flag --name é obrigatória."
[[ -n "$ARG_PROFILES" ]] || die "Flag --profiles é obrigatória."
[[ -n "$ARG_PROGRAMS" ]] || die "Flag --programs é obrigatória."

# ---- validações -------------------------------------------------------------
command -v python3 >/dev/null 2>&1 || die "python3 não encontrado no PATH."
python3 -c "import pandas" 2>/dev/null || die "módulo Python 'pandas' ausente (pip install pandas)."
[[ -f "$PY_SUMMARIZE" ]] || die "não encontrei $PY_SUMMARIZE."

BENCH_ROOT="${OUTPUTS_ROOT}/${ARG_NAME}"
[[ -d "$BENCH_ROOT" ]] || die "sessão não encontrada: $BENCH_ROOT"

IFS=',' read -r -a PROFILES <<< "$ARG_PROFILES"
IFS=',' read -r -a PROGRAMS <<< "$ARG_PROGRAMS"

for p in "${PROFILES[@]}"; do
    [[ " $VALID_PROFILES " == *" $p "* ]] || die "perfil inválido: '$p' (válidos: cpu, mem, io)."
done

# Coerência programa<->perfil (mesma regra do orquestrador).
for prog in "${PROGRAMS[@]}"; do
    prof="${PROGRAM_PROFILE[$prog]:-}"
    [[ -n "$prof" ]] || die "programa desconhecido: '$prog'."
    in_list=0
    for p in "${PROFILES[@]}"; do [[ "$p" == "$prof" ]] && in_list=1; done
    [[ $in_list -eq 1 ]] || die "programa '$prog' é do perfil '$prof', ausente de --profiles ($ARG_PROFILES)."
done

# ---- execução: 1 chamada Python por programa --------------------------------
n_ok=0; n_fail=0
for prog in "${PROGRAMS[@]}"; do
    prof="${PROGRAM_PROFILE[$prog]}"
    results_dir="${BENCH_ROOT}/${PROFILE_DIR[$prof]}/results_${prog}"
    raw_csv="${results_dir}/raw_${prog}.csv"
    out_dir="${results_dir}/summarize_${prog}"

    if [[ ! -f "$raw_csv" ]]; then
        log_warn "pulei '$prog': raw não encontrado ($raw_csv)."
        n_fail=$((n_fail+1)); continue
    fi

    log_info "processando '$prog' -> ${out_dir}"
    if python3 "$PY_SUMMARIZE" --raw "$raw_csv" --outdir "$out_dir" --program "$prog"; then
        n_ok=$((n_ok+1))
    else
        log_warn "falha ao processar '$prog'."
        n_fail=$((n_fail+1))
    fi
done

echo
log_ok "concluído: $n_ok programa(s) processado(s), $n_fail com problema."
[[ $n_fail -eq 0 ]] || exit 1
