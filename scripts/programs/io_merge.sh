#!/usr/bin/env bash
# =============================================================================
# ARQUIVO:  programs/io_merge.sh
# PROGRAMA: External Merge Sort (binário c_io_merge_sort), classe I/O-bound, Seção 3.3.7
# FUNÇÃO:   executar o External Merge Sort em todas as rotinas do arquivo de
#           cenários, N_RUNS vezes cada, e gravar as métricas de cada
#           execução em CSV
# =============================================================================
#
# ONDE ENTRA NO FLUXO
#   É chamado pelo run_benchmark.sh (modo coleta), em um processo separado. O
#   run_benchmark.sh já conferiu as dependências e os binários, aqueceu a CPU
#   e passa a configuração por variáveis de ambiente (ver PARÂMETROS).
#   Os 9 scripts desta pasta têm a mesma estrutura. Mudam o programa, os
#   argumentos dele e as colunas desses argumentos no CSV; nos I/O-bound,
#   há também a limpeza do cache de páginas antes de cada execução.
#   Rotina = cenário x número de threads x governor (Seção 3.7). No código,
#   cada rotina do arquivo de cenários é chamada de "cenário".
#
# ETAPAS
#   1. Carrega lib/capabilities.sh (o que a máquina tem: perf, turbostat,
#      leitura de energia, sensores de temperatura), lib/scenarios_runtime.sh,
#      lib/affinity.sh, lib/governor.sh e o arquivo de cenários.
#   2. Mostra a configuração e cria os dois CSVs de saída só com o cabeçalho.
#   3. Para cada rotina do arquivo de cenários, na ordem em que aparecem lá:
#        - aplica o governor da rotina a todas as CPUs (governor_ensure);
#        - executa o programa N_RUNS vezes seguidas, sem pausa (run_once).
#   4. Ao terminar, ou se for interrompido (Ctrl+C), devolve o governor que
#      estava ativo antes.
#
#   Cada execução (run_once) segue a ordem da Seção 3.8.2:
#     a. monta a afinidade da rotina (lib/affinity.sh): taskset nos
#        cenários "only", OMP_PLACES/OMP_PROC_BIND nos "pinned" e nada no
#        linux-scheduler;
#     b. esvazia o cache de páginas do sistema (drop_caches), para que o
#        programa leia o arquivo do disco, e não de uma cópia na RAM;
#     c. inicia o turbostat em segundo plano, só nas CPUs da rotina, com
#        uma amostra por segundo;
#     d. lê os contadores de energia (powercap);
#     e. executa o programa sob o perf stat;
#     f. lê de novo a energia e encerra o turbostat;
#     g. calcula frequência e temperatura a partir das amostras do
#        turbostat (com o filtro de ocupação) e lê os contadores do perf;
#     h. descarta os contadores da PMU que a rotina não avalia
#        (mask_pmu_by_scenario);
#     i. calcula IPC e taxa de cache miss e grava 1 linha no raw_merge.csv.
#
# PARÂMETROS (variáveis de ambiente; o run_benchmark.sh preenche as 5 primeiras)
#   OUTPUT_DIR          pasta onde gravar os CSVs (padrão: pasta atual)
#   N_RUNS              execuções por rotina (padrão: 1)
#   SCENARIOS_FILE      arquivo de cenários (padrão: config/scenarios_i9.sh)
#   CAPABILITIES_FILE   resultado do check_dependencies.sh
#                       (padrão: lib/capabilities.sh)
#   MERGE_BIN           caminho do binário (padrão: ver CONFIGURAÇÕES)
#   TURBOSTAT_INTERVAL  segundos entre amostras do turbostat (padrão: 1)
#   MERGE_INPUT, MERGE_OUTPUT, MERGE_TMPDIR, MERGE_CHUNK_MB
#                       trocam os argumentos (padrão: os valores do TCC)
#   Argumentos do programa (fixos em CONFIGURAÇÕES, logo abaixo):
#     input_file   arquivo a ordenar (TCC: input_data.dat)
#     output_file  arquivo ordenado gerado (TCC: sorted.dat)
#     tmp_dir      pasta dos arquivos temporários (precisa existir) (TCC: tmp/)
#     chunk_mb     tamanho de cada bloco, em MB (TCC: 512)
#
# USO (a partir da pasta scripts/)
#   Normal, pelo orquestrador:
#     sudo ./run_benchmark.sh --name <sessao> --profiles io --programs merge \
#          --scenarios scenarios_i9.sh --runs <N> --stress <segundos>
#   Sozinho, para teste (1 execução por rotina, CSVs na pasta atual):
#     bash lib/check_dependencies.sh        (gera lib/capabilities.sh)
#     sudo bash programs/io_merge.sh
#   Precisa de sudo: trocar o governor, usar o turbostat, limpar o cache de
#   páginas e ler a energia exigem permissão de administrador.
#
# SAÍDAS (em OUTPUT_DIR)
#   raw_merge.csv  1 linha por execução, com:
#     - 8 colunas que identificam a rotina: scenario_id, scenario_name, mode,
#       threads, governor, busy_filter, busy_threshold, cpu_list;
#     - run: número da execução (1 a N_RUNS);
#     - os argumentos do programa: input_file, output_file, tmp_dir, chunk_mb;
#     - as métricas: contadores do perf separados por PMU (pcore_* para
#       P-cores e ecore_* para E-cores: instruções, ciclos, IPC, acessos à
#       cache, falhas de cache e taxa de falhas), cpu_migrations,
#       wall_time_s, energy_pkg_j, energy_cores_j, freq_mean_mhz,
#       temp_mean_c e temp_max_c.
#   turbostat_raw_merge.csv  amostras brutas do turbostat, 1 linha por núcleo
#     por amostra; é delas que saem a frequência e as temperaturas do raw.
#   Significado de cada coluna: Seções 3.6 e 3.8.3 da monografia.
#
#   PMU é a unidade do processador que conta eventos de hardware. No i9
#   híbrido, o perf mostra cada contador duas vezes: cpu_core (P-cores) e
#   cpu_atom (E-cores). Por isso há colunas pcore_* e ecore_*.
#
#   Filtro de ocupação (campos busy_filter e busy_threshold da rotina):
#   quando ligado, freq_mean_mhz, temp_mean_c e temp_max_c usam só as
#   amostras de núcleos com Busy% >= busy_threshold. Se nenhum núcleo atingir
#   o limiar, o filtro é ignorado e todos entram (Seção 3.7.4).
#
# USO NO TCC
#   Sessão benchmark_io_bound_i9, com --scenarios scenarios_i9.sh --runs 30
#   (comando completo no cabeçalho do run_benchmark.sh): 40 rotinas x 30
#   execuções = 1.200 linhas no raw_merge.csv.
#   Na máquina do TCC (lib/capabilities.sh), a energia foi lida pelo powercap
#   (RAPL_METHOD=powercap) e a temperatura pelo CoreTmp do turbostat.
#
# DEPENDÊNCIAS
#   bash, perf, turbostat, awk, as bibliotecas de lib/ e o binário compilado
#   em applications/io_bound/external_merge_sort/c_io_merge_sort.
#   O arquivo de entrada input_data.dat, gerado pelo c_gen_file
#   (applications/io_bound/file_generator/).
#
# OBSERVAÇÕES
#   - Se a máquina não tiver powercap e a energia for lida pelo perf
#     (RAPL_METHOD=perf), a linha "Energia" da tela de configuração mostra
#     dois textos, por causa da ordem dos && e || naquele echo. Só afeta a
#     tela; no TCC foi usado o powercap.
#   - A leitura de temperatura por /sys/class/thermal (read_temp_sys) é só
#     uma reserva para máquinas sem temperatura no turbostat; não foi usada
#     no TCC.
# =============================================================================

# =============================================================================
# CONFIGURAÇÕES — edite aqui para adaptar à máquina alvo
# =============================================================================

# --- Programa e argumentos (o que muda de um script para outro) ---
# Caminho do binário. O run_benchmark.sh passa o caminho completo em MERGE_BIN;
# o valor depois de ':-' só vale quando este script roda sozinho, e é
# relativo à pasta de onde ele é chamado (por isso, rodar a partir de scripts/).
MERGE_BIN="${MERGE_BIN:-../applications/io_bound/external_merge_sort/c_io_merge_sort}"

# Argumentos usados no TCC: <input_file> <output_file> <tmp_dir> <chunk_mb>.
# Os três caminhos são ABSOLUTOS e ficam no HDD usado pelos programas
# I/O-bound (Seção 3.1), na pasta /scratch2/TESTES_IO_TCC/. Em outra máquina,
# troque-os aqui ou pelas variáveis de ambiente MERGE_INPUT, MERGE_OUTPUT,
# MERGE_TMPDIR e MERGE_CHUNK_MB. O input_data.dat (4 GB) é gerado pelo
# c_gen_file, e a pasta tmp/ precisa existir. Com blocos de 512 MB, o arquivo
# é dividido em 8 blocos. No CSV vão só os nomes, sem o caminho.
MERGE_INPUT="${MERGE_INPUT:-/scratch2/TESTES_IO_TCC/input/input_data.dat}"
MERGE_OUTPUT="${MERGE_OUTPUT:-/scratch2/TESTES_IO_TCC/output_io_merge_sort/sorted.dat}"
MERGE_TMPDIR="${MERGE_TMPDIR:-/scratch2/TESTES_IO_TCC/tmp/}"
MERGE_CHUNK_MB="${MERGE_CHUNK_MB:-512}"
MERGE_ARGS="$MERGE_INPUT $MERGE_OUTPUT $MERGE_TMPDIR $MERGE_CHUNK_MB"

# --- Parâmetros gerais do benchmark ---
# O run_benchmark.sh passa N_RUNS e OUTPUT_DIR por variável de ambiente; os
# valores depois de ':-' só valem quando este script roda sozinho, para teste.
# TURBOSTAT_INTERVAL: segundos entre amostras do turbostat (1 no TCC).
N_RUNS="${N_RUNS:-1}"
TURBOSTAT_INTERVAL="${TURBOSTAT_INTERVAL:-1}"
OUTPUT_DIR="${OUTPUT_DIR:-.}"

# --- Arquivo de cenários ---
# O run_benchmark.sh passa o caminho completo. Sozinho, usa o padrão abaixo
# (um caminho relativo é resolvido a partir de scripts/, mais adiante).
SCENARIOS_FILE="${SCENARIOS_FILE:-../config/scenarios_i9.sh}"

# =============================================================================
# VARIÁVEIS INTERNAS (arquivos de saída, pasta temporária e cores da tela)
# =============================================================================

OUTPUT_CSV="${OUTPUT_DIR}/raw_merge.csv"
TURBOSTAT_RAW="${OUTPUT_DIR}/turbostat_raw_merge.csv"
# Pasta temporária com o número do processo ($$), para não colidir com outra
# execução; guarda a saída do turbostat de cada execução e é apagada no fim.
TMP_DIR="/tmp/benchmark_merge_$$"

RED='\033[0;31m'; YEL='\033[1;33m'; GRN='\033[0;32m'
BLU='\033[0;34m'; CYN='\033[0;36m'; NC='\033[0m'

log_info()  { echo -e "${BLU}[INFO]${NC}  $*"; }
log_ok()    { echo -e "${GRN}[OK]${NC}    $*"; }
log_warn()  { echo -e "${YEL}[WARN]${NC}  $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $*"; }
separator() { echo "────────────────────────────────────────────────────────────"; }
section()   { separator; echo -e "${CYN}  $*${NC}"; separator; }

# =============================================================================
# ETAPA 1 — carrega lib/capabilities.sh, as bibliotecas de lib/ e o arquivo
# de cenários
# =============================================================================
# Este script fica em scripts/programs/; as bibliotecas, em scripts/lib/; os
# cenários, em scripts/config/. Os caminhos são calculados a partir da pasta
# deste arquivo, e não da pasta de onde ele foi chamado.
SCRIPT_DIR_CPU_MD="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS_DIR="$(cd "${SCRIPT_DIR_CPU_MD}/.." && pwd)"
CAPABILITIES_FILE="${CAPABILITIES_FILE:-${SCRIPTS_DIR}/lib/capabilities.sh}"
SCENARIOS_RUNTIME="${SCRIPTS_DIR}/lib/scenarios_runtime.sh"
AFFINITY_LIB="${SCRIPTS_DIR}/lib/affinity.sh"
GOVERNOR_LIB="${SCRIPTS_DIR}/lib/governor.sh"

# --- capabilities.sh ---
if [[ ! -r "$CAPABILITIES_FILE" ]]; then
    log_error "Arquivo de capabilities não encontrado: $CAPABILITIES_FILE"
    log_info  "Rode primeiro: bash lib/check_dependencies.sh"
    exit 1
fi
# shellcheck disable=SC1090
source "$CAPABILITIES_FILE"

# Conferência: o capabilities.sh precisa definir estas variáveis. Se faltar
# alguma, ele está incompleto (gere de novo com lib/check_dependencies.sh)
# e o script para com erro.
: "${HAS_PERF:?capabilities corrompido: HAS_PERF ausente}"
: "${TURBOSTAT_SUDO?capabilities corrompido: TURBOSTAT_SUDO ausente}"
: "${TURBOSTAT_HAS_TEMP:?capabilities corrompido: TURBOSTAT_HAS_TEMP ausente}"
: "${TURBOSTAT_HAS_CORETMP:?capabilities corrompido: TURBOSTAT_HAS_CORETMP ausente}"
: "${RAPL_METHOD:?capabilities corrompido: RAPL_METHOD ausente}"
: "${STRESS_CMD?capabilities corrompido: STRESS_CMD ausente}"

# --- scenarios_runtime.sh ---
if [[ ! -r "$SCENARIOS_RUNTIME" ]]; then
    log_error "scenarios_runtime não encontrado: $SCENARIOS_RUNTIME"
    exit 1
fi
# shellcheck disable=SC1090
source "$SCENARIOS_RUNTIME"

# --- affinity.sh ---
if [[ ! -r "$AFFINITY_LIB" ]]; then
    log_error "affinity.sh não encontrado: $AFFINITY_LIB"
    exit 1
fi
# shellcheck disable=SC1090
source "$AFFINITY_LIB"

# --- governor.sh ---
if [[ ! -r "$GOVERNOR_LIB" ]]; then
    log_error "governor.sh não encontrado: $GOVERNOR_LIB"
    exit 1
fi
# shellcheck disable=SC1090
source "$GOVERNOR_LIB"

# --- arquivo de cenários ---
# Se SCENARIOS_FILE for caminho relativo, resolver a partir de scripts/.
case "$SCENARIOS_FILE" in
    /*) ;;                                              # já absoluto
    *)  SCENARIOS_FILE="${SCRIPTS_DIR}/${SCENARIOS_FILE#../}" ;;
esac
if [[ ! -r "$SCENARIOS_FILE" ]]; then
    log_error "Arquivo de cenários não encontrado: $SCENARIOS_FILE"
    exit 1
fi
# shellcheck disable=SC1090
source "$SCENARIOS_FILE"

if [[ ${#SCENARIOS[@]} -eq 0 ]]; then
    log_error "Nenhum cenário foi carregado de $SCENARIOS_FILE."
    log_info  "Verifique se add_scenario foi chamado lá dentro."
    exit 1
fi

# O perf é obrigatório: sem ele não há tempo, IPC, cache nem migrações.
if [[ $HAS_PERF -eq 0 ]]; then
    log_error "perf é dependência crítica e não está disponível neste sistema."
    log_info  "Re-rode lib/check_dependencies.sh após instalar perf."
    exit 1
fi

# =============================================================================
# print_benchmark_config — ETAPA 2: mostra na tela a configuração desta
# execução. As informações de hardware e software são mostradas pelo
# lib/show_system_info.sh, chamado antes pelo run_benchmark.sh.
# =============================================================================
print_benchmark_config() {
    section "1/2  Configuração do benchmark"
    echo "  Algoritmo         : External Merge Sort (c_io_merge_sort) — I/O-bound"
    echo "  Binário           : $MERGE_BIN"
    echo "  Argumentos        : $MERGE_ARGS"
    echo "  Runs por cenário  : $N_RUNS"
    echo "  Arquivo cenários  : $SCENARIOS_FILE"
    echo ""
    echo "  Cenários a executar:"
    scenarios_print
    echo ""
    echo "  Coleta de métricas:"
    echo "    Tempo execução : perf stat (time elapsed) — process-wide"
    echo "    IPC            : perf stat (instructions / cycles) — process-wide"
    echo "    Cache refs/miss: perf stat (cache-references, cache-misses) — process-wide"
    echo "    Migrations     : perf stat (cpu-migrations) — software event, process-wide"
    # Com RAPL_METHOD=perf, a linha abaixo mostra dois textos (ver
    # OBSERVAÇÕES no cabeçalho).
    echo "    Energia        : $RAPL_METHOD — $([ "$RAPL_METHOD" == "perf" ] && echo 'perf RAPL events (process-wide interval)' || [ "$RAPL_METHOD" == "powercap" ] && echo '/sys/class/powercap antes e depois da execução' || echo 'indisponível')"
    echo "    Frequência     : turbostat Bzy_MHz — por núcleo (filtrado por cpu_list do cenário)"
    # Fonte da temperatura gravada no raw_merge.csv, nesta ordem de preferência:
    # CoreTmp (por núcleo) > PkgTmp (do processador) > /sys/class/thermal
    local temp_source
    if   [[ $TURBOSTAT_HAS_CORETMP -eq 1 ]]; then temp_source="turbostat CoreTmp — por núcleo"
    elif [[ $TURBOSTAT_HAS_TEMP    -eq 1 ]]; then temp_source="turbostat PkgTmp — package (mesmo valor p/ todos os núcleos)"
    else                                          temp_source="/sys/class/thermal — leitura pontual pós-execução"
    fi
    echo "    Temperatura    : $temp_source"
    echo "    Filtro Busy%   : controlado pelos campos do cenário (busy_filter / busy_threshold)"
    echo ""
    echo "  Saídas:"
    echo "    CSV principal  : $OUTPUT_CSV"
    echo "    CSV turbostat  : $TURBOSTAT_RAW"
}

# O aquecimento da CPU não é feito aqui: o run_benchmark.sh roda o
# lib/stress_cpu.sh uma única vez por sessão, antes do primeiro programa.

# =============================================================================
# init_csvs — cria os dois CSVs de saída só com a linha de cabeçalho
# (se já existirem, são sobrescritos).
# =============================================================================
init_csvs() {
    # Cada linha do CSV começa com 8 colunas de identificação do cenário
    # (scenario_id, scenario_name, mode, threads, governor, busy_filter,
    #  busy_threshold, cpu_list), seguidas pelas colunas específicas do run.
    # cpu_list vai entre aspas duplas porque pode conter vírgulas (ex.: "0,1").
    cat > "$OUTPUT_CSV" << 'EOF'
scenario_id,scenario_name,mode,threads,governor,busy_filter,busy_threshold,cpu_list,run,input_file,output_file,tmp_dir,chunk_mb,pcore_instructions,ecore_instructions,pcore_cycles,ecore_cycles,pcore_ipc,ecore_ipc,pcore_cache_refs,ecore_cache_refs,pcore_cache_misses,ecore_cache_misses,pcore_cache_miss_rate_pct,ecore_cache_miss_rate_pct,cpu_migrations,wall_time_s,energy_pkg_j,energy_cores_j,freq_mean_mhz,temp_mean_c,temp_max_c
EOF
    cat > "$TURBOSTAT_RAW" << 'EOF'
scenario_id,scenario_name,mode,threads,governor,busy_filter,busy_threshold,cpu_list,run,sample,cpu_id,bzy_mhz,busy_pct,temp_pkg_c,core_temp_c
EOF
}

# =============================================================================
# Leitura de energia pelo powercap (RAPL)
# Os arquivos energy_uj guardam a energia acumulada, em microjoules, do
# domínio package (processador inteiro) e do domínio cores (só os núcleos).
# A energia de uma execução é a diferença entre as leituras feitas depois e
# antes dela (Seção 3.5.3).
# =============================================================================
POWERCAP_PKG="/sys/class/powercap/intel-rapl/intel-rapl:0/energy_uj"
POWERCAP_CORES="/sys/class/powercap/intel-rapl/intel-rapl:0/intel-rapl:0:0/energy_uj"
POWERCAP_PKG_MAX="/sys/class/powercap/intel-rapl/intel-rapl:0/max_energy_range_uj"
POWERCAP_CORES_MAX="/sys/class/powercap/intel-rapl/intel-rapl:0/intel-rapl:0:0/max_energy_range_uj"

# read_powercap <arquivo> — lê um contador; N/A se não for possível ler.
read_powercap() {
    local file="$1"
    [[ -r "$file" ]] && cat "$file" 2>/dev/null || echo "N/A"
}

# uj_to_joules <antes> <depois> <arquivo do máximo> — diferença em joules.
# O contador volta a zero ao passar do valor máximo (max_energy_range_uj); se
# a diferença der negativa, a volta é somada.
uj_to_joules() {
    local before="$1" after="$2" max_file="$3"
    [[ "$before" == "N/A" || "$after" == "N/A" ]] && { echo "N/A"; return; }
    local diff=$(( after - before ))
    if [[ $diff -lt 0 ]]; then
        local max_uj; max_uj=$(cat "$max_file" 2>/dev/null || echo "0")
        [[ "$max_uj" -gt 0 ]] && diff=$(( max_uj - before + after )) || { echo "N/A"; return; }
    fi
    awk "BEGIN {printf \"%.4f\", $diff / 1000000}"
}

# =============================================================================
# Turbostat: início em segundo plano, leitura das amostras e temperatura
# reserva (/sys/class/thermal)
# =============================================================================
start_turbostat() {
    # Uso: start_turbostat <arquivo de saída> <cpu_list>
    # cpu_list vem da rotina (ex.: "0-7"). Devolve o número do processo
    # (PID) do turbostat, ou vazio se o turbostat não estiver disponível.
    local outfile="$1"
    local cpu_list="$2"
    [[ "$TURBOSTAT_SUDO" == "UNAVAILABLE" ]] && { echo ""; return; }
    # Monta a lista de colunas (--show) conforme o que o hardware oferece.
    # Base sempre presente: Core, CPU (identificação) + Bzy_MHz, Busy% (métricas core).
    # PkgTmp e CoreTmp são opcionais.
    local show_cols="Core,CPU,Bzy_MHz,Busy%"
    [[ "$TURBOSTAT_HAS_TEMP" -eq 1 ]]    && show_cols="${show_cols},PkgTmp"
    [[ "$TURBOSTAT_HAS_CORETMP" -eq 1 ]] && show_cols="${show_cols},CoreTmp"
    LC_ALL=C $TURBOSTAT_SUDO turbostat \
        --quiet --show "$show_cols" \
        --cpu  "$cpu_list" \
        --interval "$TURBOSTAT_INTERVAL" \
        > "$outfile" 2>&1 &
    echo $!
}

# read_temp_sys — maior temperatura entre as zonas de /sys/class/thermal.
# Reserva para máquinas sem temperatura no turbostat (não usada no TCC).
read_temp_sys() {
    local max=0 found=0
    for zone in /sys/class/thermal/thermal_zone*/temp; do
        local raw; raw=$(cat "$zone" 2>/dev/null)
        if [[ "$raw" =~ ^[0-9]+$ ]]; then
            local t=$(( raw / 1000 ))
            (( t > max )) && { max=$t; found=1; }
        fi
    done
    [[ $found -eq 1 ]] && echo "$max" || echo "N/A"
}

parse_turbostat_file() {
    # Uso:
    #   parse_turbostat_file <infile> <run_id> <scenario_prefix> <raw_csv> <busy_filter> <busy_threshold>
    # scenario_prefix é uma string CSV com os 8 campos identificadores do cenário:
    #   "scenario_id,scenario_name,mode,threads,governor,busy_filter,busy_threshold,\"cpu_list\""
    # já pronto para concatenar à esquerda de cada linha de dado.
    local infile="$1" run="$2" scenario_prefix="$3" raw_csv="$4"
    local busy_filter="$5" busy_threshold="$6"
    [[ "$TURBOSTAT_SUDO" == "UNAVAILABLE" || ! -s "$infile" ]] && { echo "N/A N/A N/A"; return; }
    # Estratégia:
    #   1. Detecta posição das colunas no cabeçalho (linha que começa com "Core").
    #   2. Para cada sample, grava linha no turbostat_raw_merge.csv com prefixo de
    #      cenário + run + sample + cpu_id + bzy_mhz + busy_pct + temp_pkg_c + core_temp_c.
    #   3. Calcula agregados de freq/temp considerando o filtro Busy%:
    #        - Se busy_filter==1 e há cores acima do limiar: usa só esses.
    #        - Senão: usa todos os cores (fallback).
    #        - Temperatura: CoreTmp > PkgTmp > nada (N/A).
    #   4. Devolve "freq_media temp_media temp_max" (N/A no que faltar).
    awk -v run="$run" -v sp="$scenario_prefix" -v raw_csv="$raw_csv" \
        -v has_pkg_temp="$TURBOSTAT_HAS_TEMP" \
        -v has_core_temp="$TURBOSTAT_HAS_CORETMP" \
        -v busy_filter="$busy_filter" \
        -v busy_thresh="$busy_threshold" '
    BEGIN {
        sample=0
        col_cpu=-1; col_bzy=-1; col_busy=-1; col_pkg=-1; col_core=-1
        n=0
    }
    # Cabeçalho do turbostat: começa com "Core" e contém os nomes das colunas.
    # Pode aparecer múltiplas vezes (turbostat repete a cada sample).
    /^Core[[:space:]]+CPU/ {
        for (i=1; i<=NF; i++) {
            if ($i == "CPU")            col_cpu=i
            else if ($i == "Bzy_MHz")   col_bzy=i
            else if ($i == "Busy%")     col_busy=i
            else if ($i == "PkgTmp") col_pkg=i
            else if ($i == "CoreTmp")   col_core=i
        }
        sample++
        next
    }
    /^[[:space:]]*$/ { next }
    # Linha de dado: começa com dígito (Core ID numérico).
    /^[[:space:]]*[0-9]/ {
        if (col_cpu<1 || col_bzy<1) next
        cpu_id   = $col_cpu
        bzy      = $col_bzy
        busy_pct = (col_busy>0) ? $col_busy : "N/A"
        pkg_t    = (col_pkg >0) ? $col_pkg  : "N/A"
        core_t   = (col_core>0) ? $col_core : "N/A"
        # Linha do CSV: prefixo do cenário + run + sample + dados do core
        print sp","run","sample","cpu_id","bzy","busy_pct","pkg_t","core_t >> raw_csv
        n++
        a_bzy[n]   = bzy
        a_busy[n]  = (busy_pct=="N/A") ? -1 : busy_pct + 0
        a_pkg[n]   = (pkg_t  =="N/A") ? -1 : pkg_t  + 0
        a_core[n]  = (core_t =="N/A") ? -1 : core_t + 0
    }
    END {
        if (n==0) { print "N/A N/A N/A"; exit }

        use_filter = 0
        if (busy_filter==1 && col_busy>0) {
            passed = 0
            for (i=1; i<=n; i++) if (a_busy[i] >= busy_thresh) passed++
            if (passed > 0) use_filter = 1
        }

        freq_sum=0; freq_count=0
        temp_sum=0; temp_count=0; temp_max=-1
        for (i=1; i<=n; i++) {
            if (use_filter && a_busy[i] < busy_thresh) continue
            freq_sum += a_bzy[i]; freq_count++
            t = -1
            if (a_core[i] >= 0) t = a_core[i]
            else if (a_pkg[i] >= 0) t = a_pkg[i]
            if (t >= 0) {
                temp_sum += t; temp_count++
                if (t > temp_max) temp_max = t
            }
        }

        if (freq_count==0) { print "N/A N/A N/A"; exit }
        freq_mean = freq_sum/freq_count
        if (temp_count > 0)
            printf "%.1f %.1f %.0f\n", freq_mean, temp_sum/temp_count, temp_max
        else
            printf "%.1f N/A N/A\n", freq_mean
    }' "$infile"
}

# =============================================================================
# parse_perf_output <texto> — lê o relatório do perf stat e separa os
# contadores por PMU no i9 híbrido.
#
# O perf no i9 mostra cada contador de hardware DUAS vezes quando o processo
# pode rodar em P-cores e E-cores:
#   cpu_core/instructions/   <- P-cores (Golden Cove)
#   cpu_atom/instructions/   <- E-cores (Gracemont)
# Quando o processo fica restrito a um tipo de núcleo, pode aparecer só uma
# PMU. Eventos de software (cpu-migrations), tempo e energia aparecem uma vez
# só, sem prefixo de PMU.
#
# Convenção de nomes:
#   "core" = cpu_core = P-cores  -> saída pcore_*
#   "atom" = cpu_atom = E-cores  -> saída ecore_*
#
# Retorna 13 linhas, nesta ordem:
#   [0]  pcore_instructions   [1]  ecore_instructions
#   [2]  pcore_cycles         [3]  ecore_cycles
#   [4]  pcore_cache_refs     [5]  ecore_cache_refs
#   [6]  pcore_cache_misses   [7]  ecore_cache_misses
#   [8]  migrations           [9]  energy_pkg
#   [10] energy_cores         [11] wall_time
#   [12] (reservado, sempre vazio; não é usado)
#
# Métrica não presente => "N/A".
# =============================================================================
parse_perf_output() {
    echo "$1" | awk '
    BEGIN {
        p_inst="N/A"; e_inst="N/A"
        p_cyc="N/A";  e_cyc="N/A"
        p_cref="N/A"; e_cref="N/A"
        p_cmis="N/A"; e_cmis="N/A"
        migr="N/A"; pkg="N/A"; cores="N/A"; wtime="N/A"
    }
    # "<not supported>" para eventos opcionais
    /not supported/ && /energy-pkg/     { pkg="N/A";   next }
    /not supported/ && /energy-cores/   { cores="N/A"; next }
    /not supported/ && /cpu-migrations/ { migr="N/A";  next }

    # Linhas de dado: começam com número (com ou sem separador de milhar).
    /^[[:space:]]*[0-9,]+[[:space:]]/ {
        val=$1; gsub(/,/,"",val)

        # A PMU sai do nome do evento: cpu_atom/ = E-cores; cpu_core/ ou
        # nenhum prefixo = P-cores (colunas pcore_*).
        is_core = ($0 ~ /cpu_core\//)
        is_atom = ($0 ~ /cpu_atom\//)

        if ($0 ~ /instructions/) {
            if      (is_atom) e_inst=val
            else              p_inst=val   # cpu_core/ OU sem prefixo
            next
        }
        if ($0 ~ /cycles/) {
            if      (is_atom) e_cyc=val
            else              p_cyc=val
            next
        }
        if ($0 ~ /cache-references/) {
            if      (is_atom) e_cref=val
            else              p_cref=val
            next
        }
        if ($0 ~ /cache-misses/) {
            if      (is_atom) e_cmis=val
            else              p_cmis=val
            next
        }
        if ($0 ~ /cpu-migrations/) { migr=val;  next }
        if ($0 ~ /energy-pkg/)     { pkg=val;   next }
        if ($0 ~ /energy-cores/)   { cores=val; next }
    }
    /seconds time elapsed/ { val=$1; gsub(/,/,"",val); wtime=val }
    END {
        print p_inst; print e_inst
        print p_cyc;  print e_cyc
        print p_cref; print e_cref
        print p_cmis; print e_cmis
        print migr;   print pkg
        print cores;  print wtime
        print ""
    }
    '
}

# =============================================================================
# mask_pmu_by_scenario <scenario_name> <8 contadores>
#
# Mantém só os contadores da(s) PMU(s) que a rotina avalia; os da outra PMU
# viram N/A. A regra usa o nome do cenário:
#   - "linux-scheduler": pode usar os 24 núcleos -> mantém P e E.
#   - "p-core ..." (only e pinned): só P-cores    -> ecore_* = N/A.
#   - "e-core ..." (only e pinned): só E-cores    -> pcore_* = N/A.
#
# Por quê: nos cenários "only" o taskset restringe o processo e o perf mostra
# só a PMU permitida; nos "pinned" não há taskset, e o perf pode mostrar
# valores residuais na outra PMU. Sem esta regra, alguns cenários de um só
# tipo de núcleo teriam colunas da outra PMU preenchidas e outros não.
#
# Não altera a medição: só decide, depois do perf, quais valores gravar. Como
# IPC e taxa de cache miss são calculados depois, também saem N/A no lado
# descartado. Para voltar a gravar os residuais, basta mudar o case abaixo.
#
# Entrada: o nome do cenário e os 8 contadores. Saída (echo, um por linha, na
# mesma ordem, P-core primeiro):
#   p_inst e_inst p_cyc e_cyc p_cref e_cref p_cmis e_cmis
# =============================================================================
mask_pmu_by_scenario() {
    local sname="$1"
    local p_inst="$2" e_inst="$3" p_cyc="$4" e_cyc="$5"
    local p_cref="$6" e_cref="$7" p_cmis="$8" e_cmis="$9"

    case "$sname" in
        *p-core*)
            # Avalia só P-cores: descarta qualquer valor de E-core.
            e_inst="N/A"; e_cyc="N/A"; e_cref="N/A"; e_cmis="N/A"
            ;;
        *e-core*)
            # Avalia só E-cores: descarta qualquer valor de P-core.
            p_inst="N/A"; p_cyc="N/A"; p_cref="N/A"; p_cmis="N/A"
            ;;
        *)
            # linux-scheduler (e quaisquer outros): mantém ambas as PMUs.
            :
            ;;
    esac

    printf '%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n' \
        "$p_inst" "$e_inst" "$p_cyc" "$e_cyc" \
        "$p_cref" "$e_cref" "$p_cmis" "$e_cmis"
}

# =============================================================================
# run_once — faz UMA execução do programa e grava 1 linha no raw (passos
# descritos no cabeçalho). Recebe tudo o que precisa por parâmetro:
#
#   run_once <run_id> <input_path> <output_path> <tmp_path> <chunk_mb> \
#            <scenario_id> <scenario_name> <mode> <threads> <governor> \
#            <busy_filter> <busy_threshold> <cpu_list>
#
# Os três caminhos (input_path, output_path, tmp_path) são usados na CHAMADA
# do binário; no CSV gravamos apenas o basename de cada um (input_file,
# output_file, tmp_dir). As 8 variáveis de cenário são as colunas de
# identificação gravadas em CADA linha de CSV (long format).
# =============================================================================
run_once() {
    local run_id="$1" input_path="$2" output_path="$3" tmp_path="$4" chunk_mb="$5"
    local scenario_id="$6" scenario_name="$7" mode="$8" threads="$9" governor="${10}"
    local busy_filter="${11}" busy_threshold="${12}" cpu_list="${13}"
    # No CSV gravam-se apenas os nomes, não os caminhos completos.
    local input_file output_file tmp_dir
    input_file="$(basename "$input_path")"
    output_file="$(basename "$output_path")"
    tmp_dir="$(basename "$tmp_path")"

    local ts_out="$TMP_DIR/turbostat_${scenario_id}_${run_id}.txt"

    # Prefixo CSV: 8 colunas de identificação do cenário, já prontas para
    # concatenar à esquerda de cada linha de dado. cpu_list em aspas porque
    # contém vírgulas.
    local sp="${scenario_id},${scenario_name},${mode},${threads},${governor},${busy_filter},${busy_threshold},\"${cpu_list}\""

    log_info "[$scenario_id|$scenario_name|$mode] - Execução $run_id/$N_RUNS"

    # --- (a) Afinidade da rotina ---
    # build_affinity (lib/affinity.sh) preenche AFF_TASKSET_PREFIX,
    # AFF_OMP_PLACES e AFF_OMP_PROC_BIND.
    if ! build_affinity "$scenario_name" "$threads" "$cpu_list"; then
        log_error "Falha ao montar afinidade do cenário $scenario_id. Pulando run."
        return 1
    fi

    # --- (b) Esvazia o cache de páginas (só nos programas I/O-bound) ---
    # O Linux guarda na RAM cópias dos arquivos lidos (cache de páginas). Sem
    # esta limpeza, a partir da 2ª execução o arquivo de 4 GB seria lido da RAM
    # (a máquina tem 128 GB), e não do disco, e o I/O deixaria de ser medido.
    # 'sync' grava no disco o que estiver pendente; 'echo 3 > drop_caches'
    # descarta o cache. É feito ANTES de iniciar turbostat e perf, para que esse
    # trabalho não entre nas métricas do programa. Exige root; se falhar, só
    # avisa e a execução segue (com risco de parte da leitura vir da RAM).
    sync
    if ! echo 3 > /proc/sys/vm/drop_caches 2>/dev/null; then
        log_warn "[run $run_id] drop_caches falhou (precisa root). Cache pode contaminar I/O."
    fi

    # --- (c) Inicia o turbostat em segundo plano ---
    local ts_pid; ts_pid=$(start_turbostat "$ts_out" "$cpu_list")

    # --- (d) Energia ANTES (powercap) ---
    local e_pkg_before e_cores_before
    if [[ "$RAPL_METHOD" == "powercap" ]]; then
        e_pkg_before=$(read_powercap "$POWERCAP_PKG")
        e_cores_before=$(read_powercap "$POWERCAP_CORES")
    fi

    # --- (e) Execução do programa sob o perf stat ---
    # O perf stat roda o programa e, no fim, escreve o relatório dos contadores
    # na saída de erro (stderr). "2>&1 >/dev/null" guarda esse relatório em
    # perf_output e descarta o que o próprio programa imprime (stdout).
    # NÃO usa 2>arquivo: durante o desenvolvimento, redirecionar o stderr para
    # um arquivo fez a leitura de energia (RAPL) falhar no perf 6.17.
    # Os eventos de energia do perf só entram com RAPL_METHOD=perf. Com
    # powercap (o caso do TCC) é usado o segundo ramo (else), sem eles.
    # cpu-migrations é um evento de software do kernel e não ocupa contador da PMU.
    #
    # Afinidade aplicada conforme o cenário:
    #   - AFF_TASKSET_PREFIX: "taskset -c <lista> " nos cenários *-only, ou vazio.
    #   - AFF_OMP_PLACES / AFF_OMP_PROC_BIND: fixam cada thread em um núcleo nos
    #     cenários *-pinned, ou ficam vazios (vazios não têm efeito no OpenMP).
    # LC_ALL=C faz o perf escrever números no formato inglês (ponto decimal e
    # vírgula separando milhares). Com o sistema em português, o perf usaria
    # vírgula decimal (ex.: "88,42 seconds") e a leitura dos valores sairia errada.
    local perf_output
    if [[ "$RAPL_METHOD" == "perf" ]]; then
        perf_output=$(LC_ALL=C OMP_NUM_THREADS="$threads" \
            OMP_PLACES="$AFF_OMP_PLACES" OMP_PROC_BIND="$AFF_OMP_PROC_BIND" \
            ${AFF_TASKSET_PREFIX}perf stat \
            -e instructions,cycles,cache-references,cache-misses,cpu-migrations,power/energy-pkg/,power/energy-cores/ \
            "$MERGE_BIN" $input_path $output_path $tmp_path $chunk_mb \
            2>&1 >/dev/null)
    else
        perf_output=$(LC_ALL=C OMP_NUM_THREADS="$threads" \
            OMP_PLACES="$AFF_OMP_PLACES" OMP_PROC_BIND="$AFF_OMP_PROC_BIND" \
            ${AFF_TASKSET_PREFIX}perf stat \
            -e instructions,cycles,cache-references,cache-misses,cpu-migrations \
            "$MERGE_BIN" $input_path $output_path $tmp_path $chunk_mb \
            2>&1 >/dev/null)
    fi

    # --- (f) Energia DEPOIS: diferença entre as leituras, em joules ---
    local energy_pkg energy_cores
    if [[ "$RAPL_METHOD" == "powercap" ]]; then
        local e_pkg_after; e_pkg_after=$(read_powercap "$POWERCAP_PKG")
        local e_cores_after; e_cores_after=$(read_powercap "$POWERCAP_CORES")
        energy_pkg=$(uj_to_joules "$e_pkg_before" "$e_pkg_after" "$POWERCAP_PKG_MAX")
        energy_cores=$(uj_to_joules "$e_cores_before" "$e_cores_after" "$POWERCAP_CORES_MAX")
    else
        energy_pkg="N/A"; energy_cores="N/A"
    fi

    # --- (f) Encerra o turbostat ---
    if [[ -n "$ts_pid" ]]; then
        sleep 0.3; kill "$ts_pid" 2>/dev/null; wait "$ts_pid" 2>/dev/null
    fi

    # --- (g) Frequência e temperatura a partir das amostras do turbostat ---
    local ts_vals freq_mean temp_mean temp_max
    ts_vals=$(parse_turbostat_file "$ts_out" "$run_id" "$sp" "$TURBOSTAT_RAW" \
                                    "$busy_filter" "$busy_threshold")
    freq_mean=$(echo "$ts_vals" | awk '{print $1}')
    temp_mean=$(echo "$ts_vals" | awk '{print $2}')
    temp_max=$(echo  "$ts_vals" | awk '{print $3}')
    # Reserva: se o turbostat não tem NEM CoreTmp NEM PkgTmp, lê uma única vez
    # /sys/class/thermal, depois da execução (média = máxima). Não usado no TCC.
    if [[ "$TURBOSTAT_HAS_TEMP" -eq 0 && "$TURBOSTAT_HAS_CORETMP" -eq 0 ]]; then
        temp_max=$(read_temp_sys); temp_mean="$temp_max"
    fi

    # --- (g) Contadores do perf ---
    # Ordem retornada por parse_perf_output (13 itens):
    # [0] pcore_instructions  [1] ecore_instructions
    # [2] pcore_cycles        [3] ecore_cycles
    # [4] pcore_cache_refs    [5] ecore_cache_refs
    # [6] pcore_cache_misses  [7] ecore_cache_misses
    # [8] migrations          [9] energy_pkg
    # [10] energy_cores       [11] wall_time
    # [12] reservado
    local perf_vals
    mapfile -t perf_vals < <(parse_perf_output "$perf_output")
    local p_inst="${perf_vals[0]:-N/A}"  e_inst="${perf_vals[1]:-N/A}"
    local p_cyc="${perf_vals[2]:-N/A}"   e_cyc="${perf_vals[3]:-N/A}"
    local p_cref="${perf_vals[4]:-N/A}"  e_cref="${perf_vals[5]:-N/A}"
    local p_cmis="${perf_vals[6]:-N/A}"  e_cmis="${perf_vals[7]:-N/A}"
    local migrations="${perf_vals[8]:-N/A}"
    local wall_time="${perf_vals[11]:-N/A}"

    # Energia pelo perf (só com RAPL_METHOD=perf); com powercap, já foi calculada acima.
    if [[ "$RAPL_METHOD" == "perf" ]]; then
        energy_pkg="${perf_vals[9]:-N/A}"
        energy_cores="${perf_vals[10]:-N/A}"
    fi

    # --- (h) Descarta a PMU que a rotina não avalia ---
    # Mantém só a(s) PMU(s) que o cenário de fato avalia (ver mask_pmu_by_scenario).
    # Feito ANTES dos cálculos seguintes, para que IPC e taxa de miss herdem o N/A.
    local masked_vals
    mapfile -t masked_vals < <(mask_pmu_by_scenario "$scenario_name" \
        "$p_inst" "$e_inst" "$p_cyc" "$e_cyc" \
        "$p_cref" "$e_cref" "$p_cmis" "$e_cmis")
    p_inst="${masked_vals[0]}"; e_inst="${masked_vals[1]}"
    p_cyc="${masked_vals[2]}";  e_cyc="${masked_vals[3]}"
    p_cref="${masked_vals[4]}"; e_cref="${masked_vals[5]}"
    p_cmis="${masked_vals[6]}"; e_cmis="${masked_vals[7]}"

    # --- (i) IPC e taxa de cache miss, por PMU ---
    # IPC = instruções / ciclos, se ambos forem números e ciclos > 0; senão N/A.
    local p_ipc="N/A" e_ipc="N/A"
    if [[ "$p_inst" =~ ^[0-9]+$ && "$p_cyc" =~ ^[0-9]+$ && "$p_cyc" != "0" ]]; then
        p_ipc=$(awk "BEGIN {printf \"%.4f\", $p_inst/$p_cyc}")
    fi
    if [[ "$e_inst" =~ ^[0-9]+$ && "$e_cyc" =~ ^[0-9]+$ && "$e_cyc" != "0" ]]; then
        e_ipc=$(awk "BEGIN {printf \"%.4f\", $e_inst/$e_cyc}")
    fi

    # Taxa de cache miss = falhas / acessos x 100, com a mesma condição.
    local p_cmr="N/A" e_cmr="N/A"
    if [[ "$p_cmis" =~ ^[0-9]+$ && "$p_cref" =~ ^[0-9]+$ && "$p_cref" != "0" ]]; then
        p_cmr=$(awk "BEGIN {printf \"%.2f\", ($p_cmis/$p_cref)*100}")
    fi
    if [[ "$e_cmis" =~ ^[0-9]+$ && "$e_cref" =~ ^[0-9]+$ && "$e_cref" != "0" ]]; then
        e_cmr=$(awk "BEGIN {printf \"%.2f\", ($e_cmis/$e_cref)*100}")
    fi

    # --- (i) Grava 1 linha no raw ---
    # Layout (após prefixo do cenário sp + run + input_file + output_file + tmp_dir + chunk_mb):
    #   pcore_instructions, ecore_instructions, pcore_cycles, ecore_cycles,
    #   pcore_ipc, ecore_ipc, pcore_cache_refs, ecore_cache_refs,
    #   pcore_cache_misses, ecore_cache_misses, pcore_cache_miss_rate_pct,
    #   ecore_cache_miss_rate_pct, cpu_migrations, wall_time_s,
    #   energy_pkg_j, energy_cores_j, freq_mean_mhz, temp_mean_c, temp_max_c
    echo "${sp},${run_id},${input_file},${output_file},${tmp_dir},${chunk_mb},${p_inst},${e_inst},${p_cyc},${e_cyc},${p_ipc},${e_ipc},${p_cref},${e_cref},${p_cmis},${e_cmis},${p_cmr},${e_cmr},${migrations},${wall_time},${energy_pkg},${energy_cores},${freq_mean},${temp_mean},${temp_max}" \
        >> "$OUTPUT_CSV"

    log_ok "[$scenario_id|$scenario_name|$mode] Run $run_id — time=${wall_time}s | P-IPC=${p_ipc} | E-IPC=${e_ipc} | migrations=${migrations} | energy_pkg=${energy_pkg}J | freq=${freq_mean}MHz | temp_max=${temp_max}°C"
}

# =============================================================================
# MAIN
# =============================================================================
main() {
    separator
    echo -e "${BLU}        I/O Benchmark — External Merge Sort (c_io_merge_sort)${NC}"
    echo -e "${BLU}        $(date)${NC}"
    echo -e "${BLU}        Capabilities : $CAPABILITIES_FILE${NC}"
    echo -e "${BLU}        Cenários     : $SCENARIOS_FILE${NC}"
    separator

    # ETAPA 2 — mostra a configuração.
    print_benchmark_config

    # Guarda o governor atual e registra (trap EXIT) a devolução dele quando o
    # script terminar, normalmente ou por erro (ETAPA 4). No Ctrl+C, cleanup()
    # chama exit, o que também dispara este trap.
    governor_save_original
    trap governor_restore_original EXIT

    # ETAPA 2 (continuação) — pasta temporária e CSVs só com o cabeçalho.
    mkdir -p "$TMP_DIR"
    init_csvs

    local input_path output_path tmp_path chunk_mb
    input_path=$(echo $MERGE_ARGS | awk '{print $1}')
    output_path=$(echo $MERGE_ARGS | awk '{print $2}')
    tmp_path=$(echo $MERGE_ARGS | awk '{print $3}')
    chunk_mb=$(echo $MERGE_ARGS | awk '{print $4}')

    section "2/2  Execuções"

    # ETAPA 3 — percorre as rotinas de SCENARIOS_FILE, na ordem do arquivo.
    # scenario_parse (lib/scenarios_runtime.sh) preenche SCENARIO_ID,
    # SCENARIO_NAME, MODE, N_THREADS, GOVERNOR, BUSY_FILTER, BUSY_THRESHOLD e
    # CPU_LIST com os campos da rotina.
    local n_scenarios=${#SCENARIOS[@]}
    local sc_idx=0
    local sc
    for sc in "${SCENARIOS[@]}"; do
        sc_idx=$((sc_idx + 1))
        scenario_parse "$sc"

        separator
        log_info "[Cenário $sc_idx/$n_scenarios] - $SCENARIO_NAME | mode=$MODE | threads=$N_THREADS | governor=$GOVERNOR"
        log_info "  busy_filter=$BUSY_FILTER | busy_threshold=$BUSY_THRESHOLD | cpu_list=\"$CPU_LIST\""

        # Aplica o governor da rotina (não reaplica se já estiver ativo). Se
        # falhar, pula a rotina, para não gravar dados com o governor errado.
        if ! governor_ensure "$GOVERNOR"; then
            log_error "Não foi possível aplicar governor '$GOVERNOR'. Pulando cenário $SCENARIO_ID."
            separator
            continue
        fi
        separator

        # N_RUNS execuções seguidas da mesma rotina, sem pausa entre elas.
        local i
        for ((i=1; i<=N_RUNS; i++)); do
            run_once "$i" "$input_path" "$output_path" "$tmp_path" "$chunk_mb" \
                     "$SCENARIO_ID" "$SCENARIO_NAME" "$MODE" "$N_THREADS" "$GOVERNOR" \
                     "$BUSY_FILTER" "$BUSY_THRESHOLD" "$CPU_LIST"
        done
        log_ok "Cenário $SCENARIO_ID concluído."
    done

    rm -rf "$TMP_DIR"
    separator
    log_ok "Benchmark concluído!"
    log_ok "CSV principal    : $OUTPUT_CSV"
    log_ok "CSV turbostat raw: $TURBOSTAT_RAW"
    separator

    echo ""
    log_info "Prévia do CSV principal (primeiras 3 linhas, raw):"
    head -4 "$OUTPUT_CSV"
    echo ""
    log_info "Prévia do CSV turbostat raw (primeiras 9 linhas):"
    head -9 "$TURBOSTAT_RAW"
    echo ""
    log_info "Para análise, prefira ferramentas que respeitam CSV quoting (pandas, csv.reader, R, Excel)."
    log_info "Visualização tabular alinhada: 'csvlook $OUTPUT_CSV' (apt install csvkit)."
}

# =============================================================================
# cleanup — chamado no Ctrl+C (SIGINT) ou no SIGTERM: encerra os processos em
# segundo plano (ex.: turbostat), apaga a pasta temporária e sai com erro. O
# governor original é devolvido pelo trap EXIT registrado no main.
# =============================================================================
_CLEANUP_DONE=0
cleanup() {
    [[ "$_CLEANUP_DONE" -eq 1 ]] && return
    _CLEANUP_DONE=1
    echo ""
    log_warn "Interrompido pelo usuário. Encerrando processos em background..."
    # Encerra só os processos filhos deste script (não o próprio script).
    local child
    for child in $(jobs -p 2>/dev/null); do
        kill "$child" 2>/dev/null
        wait "$child" 2>/dev/null
    done
    # O governor é devolvido pelo trap EXIT (governor_restore_original),
    # disparado pelo 'exit 1' abaixo; não é chamado aqui para não rodar duas vezes.
    rm -rf "$TMP_DIR"
    log_warn "Limpeza concluída."
    exit 1
}
trap cleanup SIGINT SIGTERM

main "$@"
