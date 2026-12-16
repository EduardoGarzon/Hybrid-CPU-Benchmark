#!/usr/bin/env bash
# =============================================================================
# ARQUIVO:  threadmap.sh
# FUNÇÃO:   mapeamento temporal de threads (em qual núcleo cada thread estava,
#           segundo a segundo, junto com frequência, temperatura e potência)
# =============================================================================
#
# O QUE O SCRIPT FAZ
#   A coleta principal (run_benchmark.sh) resume cada execução em um único
#   número por métrica (tempo total, energia total, frequência média...). Ela
#   não mostra em qual núcleo cada thread rodou nem como a frequência e a
#   temperatura mudaram ao longo da execução. Este script registra isso: a
#   cada 1 s, anota o núcleo e o estado de cada thread do programa e, em
#   paralelo, a frequência, a ocupação, a temperatura e a potência medidas
#   pelo turbostat. Com isso dá para dizer, a cada segundo, em qual núcleo
#   estava cada thread, com que frequência e temperatura, e quanto o pacote
#   consumia. Esses dados geram as figuras e tabelas de mapeamento da
#   monografia (método na Seção 3.11, resultados na Seção 4.3).
#   É executado à parte, depois da coleta principal.
#
# COMO FUNCIONA (etapas principais, na ordem em que acontecem)
#   1. Lê e confere os parâmetros da linha de comando.
#   2. Carrega as bibliotecas de scripts/lib/ e o arquivo de cenários (o mesmo
#      da coleta: são as mesmas 40 rotinas por programa).
#   3. Confere o ambiente: root, binários compilados e pastas de saída dos
#      programas I/O-bound.
#   4. Descobre como pedir ao turbostat desta máquina o horário de cada
#      amostra (detect_turbostat_mode).
#   5. Cria a pasta outputs/<name>/ e guarda o governor atual.
#   6. Para cada programa, para cada rotina (cenário x threads x governor),
#      para cada execução (run_once):
#        a. aplica o governor e a afinidade da rotina;
#        b. esvazia o cache de páginas (só Merge, Huffman e Grep);
#        c. liga o turbostat em segundo plano;
#        d. lê a energia (powercap) ANTES;
#        e. inicia o programa em segundo plano e, junto, o observador de
#           threads (observe_threads), fixado no núcleo 23;
#        f. espera o programa terminar; o observador para sozinho;
#        g. encerra o turbostat e lê a energia DEPOIS;
#        h. converte a saída do turbostat em CSV e grava a linha de energia.
#   7. No fim (ou se for interrompido), restaura o governor original e apaga
#      os arquivos temporários.
#
# -----------------------------------------------------------------------------
# AS TRÊS PEÇAS QUE RODAM JUNTAS
# -----------------------------------------------------------------------------
#   1. turbostat   — 1 linha por núcleo por amostra: frequência efetiva,
#                    ocupação, temperatura do núcleo, contador de throttling
#                    (redução de frequência por temperatura), temperatura e
#                    potência do pacote.
#   2. observador  — laço em bash que lê, no sistema de arquivos /proc, o
#                    arquivo /proc/<pid>/task/<tid>/stat de cada thread e
#                    registra o núcleo e o estado dela (R = executando ou
#                    pronta para executar, S = dormindo, D = esperando, em
#                    geral, uma operação de disco).
#   3. powercap    — leitura da energia antes e depois da execução, como na
#                    coleta principal.
#
# As peças 1 e 2 gravam em cada linha o horário real (segundos desde
# 01/01/1970, com fração). É esse horário, e não o número da amostra, que
# permite juntar os dois arquivos depois. Os dois laços não começam juntos e
# não avançam exatamente 1,000 s por volta; sem o horário, a diferença entre
# eles se acumularia ao longo da execução.
#
# -----------------------------------------------------------------------------
# POR QUE AMOSTRAR A CADA 1 s, E NÃO REGISTRAR CADA TROCA DE NÚCLEO
# -----------------------------------------------------------------------------
# Seria possível registrar cada troca de núcleo com precisão de microssegundos
# (perf record sobre o evento sched:sched_switch). Isso não foi feito porque
# temperatura, frequência e potência vêm do turbostat, que lê os sensores uma
# vez por segundo: saber o instante exato da troca de núcleo não ajuda se as
# outras grandezas só existem a cada segundo. A amostragem deixa todas as
# medidas no mesmo ritmo e mantém o volume de dados em milhares de linhas por
# execução, em vez de milhões.
#
# Limitação: trocas de núcleo que começam e terminam dentro do mesmo segundo
# não aparecem. A contagem exata de migrações vem do perf stat (métrica
# cpu-migrations), medida nas 10.800 execuções da coleta principal; as duas
# informações se complementam.
#
# -----------------------------------------------------------------------------
# POWERCAP E TURBOSTAT MEDEM A MESMA ENERGIA, DE PROPÓSITO
# -----------------------------------------------------------------------------
# PkgWatt/CorWatt (turbostat) e POWERCAP_PKG/POWERCAP_CORES vêm do MESMO
# contador de energia do processador (RAPL), lido por dois caminhos. O
# turbostat dá a potência a cada amostra, que é o que as figuras usam; o
# powercap dá o total da execução, como descrito na Seção 3.5.3 da monografia.
#
# Ter os dois permite uma conferência: a energia somada a partir da série do
# turbostat deve bater com a diferença do powercap. O verificador
# (threadmap/verificar_threadmap.py) faz essa conta.
#
# -----------------------------------------------------------------------------
# SEM PROTOCOLO TÉRMICO
# -----------------------------------------------------------------------------
# Não há aquecimento (stress), espera de resfriamento nem portão térmico. O
# objetivo é observar o processador reagindo à carga real, e aqui não se
# calcula média nem percentual contra uma referência, que é o que motivou os
# portões no overhead.sh.
# A temperatura inicial e final de cada rotina são a primeira e a última
# amostra daquela rotina no arquivo do turbostat.
#
# -----------------------------------------------------------------------------
# PARÂMETROS (todos obrigatórios)
# -----------------------------------------------------------------------------
#   --name       nome da pasta da sessão, criada em outputs/<name>/ (não pode
#                existir)
#   --profiles   classes: cpu, mem, io (separadas por vírgula)
#   --programs   programas: md, mandel, lu, spmv, jacobi, bfs, merge, huffman,
#                grep (separados por vírgula; cada um precisa ser de uma
#                classe listada em --profiles, e vice-versa)
#   --scenarios  arquivo de cenários em scripts/config/ (ex.: scenarios_i9.sh)
#   --runs       execuções por rotina, inteiro > 0
#   Duas variáveis de ambiente opcionais: SAMPLE_INTERVAL (padrão 1 s) e
#   OBSERVER_CORE (padrão 23).
#
# -----------------------------------------------------------------------------
# USO (requer root, por causa do drop_caches, do governor e do turbostat)
# -----------------------------------------------------------------------------
#   Direto, a partir da pasta scripts/:
#     sudo ./threadmap.sh --name <pasta> --profiles <p1,...> --programs <p1,...> \
#          --scenarios scenarios_i9.sh --runs 1
#   Ou pelo orquestrador, que repassa as mesmas flags:
#     sudo ./run_benchmark.sh --threadmap --name <pasta> ... (mesmas flags)
#   Depois de cada sessão, conferir os dados com:
#     python3 threadmap/verificar_threadmap.py ../outputs/<pasta>
#
# -----------------------------------------------------------------------------
# SAÍDAS — outputs/<name>/threadmap_<prog>/
# -----------------------------------------------------------------------------
#   raw_map_<prog>.csv            1 linha por thread por amostra (observador)
#   raw_turbostat_map_<prog>.csv  1 linha por núcleo por amostra (turbostat)
#   energy_map_<prog>.csv         1 linha por execução: energia total do
#                                 powercap, horário de início e fim (origem do
#                                 eixo do tempo nas figuras) e código de saída
#                                 do programa
#   e, na raiz da sessão, outputs/<name>/threadmap.log (cópia do terminal).
#   A saída normal dos programas é descartada (/dev/null).
#   Esses CSVs são lidos pelo analyze (opção --threadmap), que gera as figuras
#   e tabelas de mapeamento.
#
# -----------------------------------------------------------------------------
# PARÂMETROS USADOS NO TCC (conferidos nos threadmap.log das sessões)
# -----------------------------------------------------------------------------
#   Três sessões, uma por classe, todas com --scenarios scenarios_i9.sh,
#   --runs 1, amostragem de 1 s e observador no núcleo 23:
#     sudo ./threadmap.sh --name cpu_thread_mapping --profiles cpu \
#          --programs md,mandel,lu --scenarios scenarios_i9.sh --runs 1
#     sudo ./threadmap.sh --name memory_thread_mapping --profiles mem \
#          --programs spmv,jacobi,bfs --scenarios scenarios_i9.sh --runs 1
#     sudo ./threadmap.sh --name io_thread_mapping --profiles io \
#          --programs merge,huffman,grep --scenarios scenarios_i9.sh --runs 1
#   Total: 9 programas x 40 rotinas x 1 execução = 360 execuções.
#
# -----------------------------------------------------------------------------
# DEPENDÊNCIAS
# -----------------------------------------------------------------------------
#   bash 5+ (usa $EPOCHREALTIME), awk, turbostat, taskset, as bibliotecas de
#   scripts/lib/ (capabilities.sh gerado pelo check_dependencies.sh,
#   scenarios_runtime.sh, affinity.sh, governor.sh) e os binários compilados
#   em applications/.
# =============================================================================

# set -u: interrompe o script se ele usar uma variável que não foi definida.
set -u

# LC_ALL=C em toda a sessão, pelo mesmo motivo do overhead.sh: $EPOCHREALTIME
# (o horário atual, com fração) usa o separador decimal do idioma do sistema.
# Numa máquina em pt_BR ele devolve "1789092900,114813" — a vírgula vira um
# separador de campo e desloca todas as colunas do CSV à direita do timestamp.
# O mesmo vale para o formato numérico do awk.
export LC_ALL=C

# =============================================================================
# Resolução de diretórios (este script vive em scripts/, como summarize.sh e
# overhead.sh — a raiz guarda os pontos de entrada executáveis)
# =============================================================================
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB_DIR="${SCRIPT_DIR}/lib"
CONFIG_DIR="${SCRIPT_DIR}/config"
APPLICATIONS_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)/applications"
OUTPUTS_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)/outputs"

# =============================================================================
# LOGGING
# =============================================================================
RED='\033[0;31m'; YEL='\033[1;33m'; GRN='\033[0;32m'
BLU='\033[0;34m'; CYN='\033[0;36m'; NC='\033[0m'
log_info()  { echo -e "${BLU}[INFO]${NC}  $*"; }
log_ok()    { echo -e "${GRN}[OK]${NC}    $*"; }
log_warn()  { echo -e "${YEL}[WARN]${NC}  $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $*"; }
separator() { echo "────────────────────────────────────────────────────────────"; }
section()   { separator; echo -e "${CYN}  $*${NC}"; separator; }

# =============================================================================
# TABELAS DE METADADOS DOS PROGRAMAS
#
# Copiadas do run_benchmark.sh, como no summarize.sh e no overhead.sh. Se um
# programa mudar lá, precisa mudar aqui também (as tabelas não ficam num
# arquivo único compartilhado).
#   PROGRAM_PROFILE  classe de cada programa (cpu, mem, io)
#   PROGRAM_BIN      caminho do binário, a partir de applications/
#   PROGRAM_LABEL    nome por extenso, usado no título de cada programa no log
#   PROGRAM_DROP     1 = esvaziar o cache de páginas antes de cada execução
# =============================================================================
declare -A PROGRAM_PROFILE=(
    [md]="cpu"      [mandel]="cpu"   [lu]="cpu"
    [spmv]="mem"    [jacobi]="mem"   [bfs]="mem"
    [merge]="io"    [huffman]="io"   [grep]="io"
)
declare -A PROGRAM_BIN=(
    [md]="cpu_bound/molecular_dynamics/c_md"
    [mandel]="cpu_bound/mandelbrot/c_mandel_grid"
    [lu]="cpu_bound/lu_decomposition/c_lu"
    [spmv]="memory_bound/spmv/c_spmv"
    [jacobi]="memory_bound/jacobi/c_jacobi"
    [bfs]="memory_bound/bfs/c_bfs"
    [merge]="io_bound/external_merge_sort/c_io_merge_sort"
    [huffman]="io_bound/huffman_io_pipeline/c_io_huffman"
    [grep]="io_bound/parallel_grep/c_io_grep"
)
declare -A PROGRAM_LABEL=(
    [md]="Molecular Dynamics"     [mandel]="Mandelbrot Grid"  [lu]="LU Decomposition"
    [spmv]="SpMV"                 [jacobi]="Jacobi"           [bfs]="BFS"
    [merge]="External Merge Sort" [huffman]="Huffman IO"      [grep]="Parallel Grep"
)
# Programas que exigem drop_caches antes de cada execução.
declare -A PROGRAM_DROP=(
    [md]=0      [mandel]=0   [lu]=0
    [spmv]=0    [jacobi]=0   [bfs]=0
    [merge]=1   [huffman]=1  [grep]=1
)
VALID_PROFILES="cpu mem io"

# =============================================================================
# build_program_argv <token> — args canônicos, espelhando os programs/*.sh.
#
# Os argumentos são os mesmos da coleta principal (ver programs/*.sh).
# Ficam em ARRAY, não em string: os caminhos ficam sob APPLICATIONS_DIR, que
# na máquina do TCC contém espaços ("~/Área de trabalho/..."). Uma string sem
# aspas seria quebrada pelo bash nos espaços, e o programa receberia
# "/home/user/Área" como nome da matriz.
# =============================================================================
PROG_ARGV=()
build_program_argv() {
    local prog="$1"
    PROG_ARGV=()
    case "$prog" in
        md)      PROG_ARGV=(4096 1200) ;;
        mandel)  PROG_ARGV=(3840 2160 20000) ;;
        lu)      PROG_ARGV=(6144) ;;
        spmv)    PROG_ARGV=("${APPLICATIONS_DIR}/memory_bound/spmv/cant.mtx" 80000) ;;
        jacobi)  PROG_ARGV=(8192 8192 0.8 1.0 0.0 1000) ;;
        bfs)     PROG_ARGV=("${APPLICATIONS_DIR}/memory_bound/bfs/road_usa.mtx" 200) ;;
        merge)   PROG_ARGV=(/scratch2/TESTES_IO_TCC/input/input_data.dat
                            /scratch2/TESTES_IO_TCC/output_io_merge_sort/sorted.dat
                            /scratch2/TESTES_IO_TCC/tmp/
                            512) ;;
        huffman) PROG_ARGV=(/scratch2/TESTES_IO_TCC/input/input_data.dat
                            /scratch2/TESTES_IO_TCC/output_huffman_io_pipeline/huffman.bin
                            2) ;;
        grep)    PROG_ARGV=(/scratch2/TESTES_IO_TCC/input/input_data.dat
                            TCCPATTERN
                            150) ;;
        *)       return 1 ;;
    esac
    return 0
}

# =============================================================================
# CONFIGURAÇÕES DA ETAPA
# =============================================================================
# Intervalo de amostragem, em segundos, das DUAS peças (turbostat e observador).
# Fixado em 1 s para casar com o intervalo já usado na coleta principal e com a
# resolução real dos sensores. Reduzi-lo dá mais detalhe de migração, mas não
# mais detalhe térmico: frequência e temperatura continuariam em 1 s.
SAMPLE_INTERVAL="${SAMPLE_INTERVAL:-1}"

# Núcleo onde o observador de threads é fixado. Escolha do usuário: o último
# E-core, uniforme em todos os cenários, para que a interferência do observador
# seja previsível e rastreável em vez de espalhada.
#
# Em 3 dos 5 cenários (p-core only, p-core pinned, e-core pinned até 8 threads)
# o núcleo 23 está fora do conjunto do programa: isolamento perfeito. Em
# linux-scheduler (0-23) e e-core only (8-23) ele pertence ao conjunto e pode
# haver disputa. O próprio dado mostra quando isso acontece: basta procurar
# linhas com cpu_id=23 no raw_map. O núcleo do observador está declarado na
# Seção 3.11 da monografia.
OBSERVER_CORE="${OBSERVER_CORE:-23}"

# =============================================================================
# usage
# =============================================================================
usage() {
    cat <<USAGE
Uso (todas as flags obrigatórias):
  sudo ./threadmap.sh --name <nome> --profiles <p1,p2,...> \\
       --programs <prog1,prog2,...> --scenarios <arquivo.sh> --runs <N>

Flags:
  --name       Nome da pasta raiz da sessão (em outputs/<nome>/).
  --profiles   Perfis: cpu, mem, io (separados por vírgula).
  --programs   Programas (separados por vírgula). Tokens válidos:
               cpu: md, mandel, lu
               mem: spmv, jacobi, bfs
               io : merge, huffman, grep
  --scenarios  Arquivo de cenários em config/ (ex: scenarios_i9.sh).
               É a fonte de verdade das 40 rotinas — as mesmas da coleta.
  --runs       Inteiro > 0: execuções por rotina. Use 1 para a rodada oficial.

Exemplo (uma classe por vez, como na coleta):
  sudo ./threadmap.sh --name cpu_thread_mapping --profiles cpu \\
       --programs md,mandel,lu --scenarios scenarios_i9.sh --runs 1

Saída, por programa, em outputs/<nome>/threadmap_<prog>/:
  raw_map_<prog>.csv            1 linha por thread por amostra
  raw_turbostat_map_<prog>.csv  1 linha por núcleo por amostra
  energy_map_<prog>.csv         1 linha por execução

Não usa stress, cooldown nem portão térmico: a temperatura inicial e final de
cada rotina são a primeira e a última amostra do arquivo do turbostat.
USAGE
}

die() {
    log_error "$*"
    echo ""
    usage
    exit 1
}

# =============================================================================
# PARSE DAS FLAGS
# Mesmo conjunto do modo COLETA (menos --stress). A etapa lê as rotinas do
# scenarios_i9.sh justamente para que coleta e mapeamento nunca divirjam: cada
# figura corresponde a uma linha das tabelas já geradas, pela mesma chave
# (threads, scenario_id, governor).
# =============================================================================
ARG_NAME=""
ARG_PROFILES=""
ARG_PROGRAMS=""
ARG_SCENARIOS=""
ARG_RUNS=""
SCENARIOS_PATH=""

parse_args() {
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
            --scenarios)
                [[ $# -ge 2 && "${2:0:2}" != "--" ]] || die "Flag --scenarios requer um valor."
                ARG_SCENARIOS="$2"; shift 2 ;;
            --runs)
                [[ $# -ge 2 && "${2:0:2}" != "--" ]] || die "Flag --runs requer um valor."
                ARG_RUNS="$2"; shift 2 ;;
            --threadmap)
                # Aceita e ignora: o orquestrador repassa a linha de comando
                # inteira, incluindo a flag que o fez desviar para cá.
                shift ;;
            -h|--help)
                usage; exit 0 ;;
            *)
                die "Flag desconhecida: '$1'." ;;
        esac
    done
}

split_csv() {
    local IFS=','
    local tok
    for tok in $1; do
        tok="${tok#"${tok%%[![:space:]]*}"}"
        tok="${tok%"${tok##*[![:space:]]}"}"
        [[ -n "$tok" ]] && echo "$tok"
    done
}

PROFILES=()
PROGRAMS=()

validate_args() {
    [[ -n "$ARG_NAME"      ]] || die "Flag --name é obrigatória."
    [[ -n "$ARG_PROFILES"  ]] || die "Flag --profiles é obrigatória."
    [[ -n "$ARG_PROGRAMS"  ]] || die "Flag --programs é obrigatória."
    [[ -n "$ARG_SCENARIOS" ]] || die "Flag --scenarios é obrigatória."
    [[ -n "$ARG_RUNS"      ]] || die "Flag --runs é obrigatória."

    if [[ "$ARG_NAME" == *"/"* || "$ARG_NAME" =~ [[:space:]] ]]; then
        die "Valor de --name inválido: '$ARG_NAME' (sem barras ou espaços)."
    fi
    if ! [[ "$ARG_RUNS" =~ ^[0-9]+$ ]] || [[ "$ARG_RUNS" -le 0 ]]; then
        die "Valor de --runs inválido: '$ARG_RUNS' (esperado inteiro > 0)."
    fi

    local scen_base; scen_base="$(basename "$ARG_SCENARIOS")"
    SCENARIOS_PATH="${CONFIG_DIR}/${scen_base}"
    [[ -r "$SCENARIOS_PATH" ]] \
        || die "Arquivo de cenários não encontrado em config/: '$scen_base' (procurado em $SCENARIOS_PATH)."

    local p
    while IFS= read -r p; do
        [[ -z "$p" ]] && continue
        [[ " $VALID_PROFILES " == *" $p "* ]] \
            || die "Perfil inválido em --profiles: '$p' (válidos: cpu, mem, io)."
        local existing
        for existing in "${PROFILES[@]:-}"; do
            [[ "$existing" == "$p" ]] && die "Perfil duplicado em --profiles: '$p'."
        done
        PROFILES+=("$p")
    done < <(split_csv "$ARG_PROFILES")
    [[ ${#PROFILES[@]} -gt 0 ]] || die "Nenhum perfil válido em --profiles."

    local prog
    while IFS= read -r prog; do
        [[ -z "$prog" ]] && continue
        [[ -n "${PROGRAM_PROFILE[$prog]:-}" ]] \
            || die "Programa desconhecido em --programs: '$prog' (válidos: md, mandel, lu, spmv, jacobi, bfs, merge, huffman, grep)."
        local existing
        for existing in "${PROGRAMS[@]:-}"; do
            [[ "$existing" == "$prog" ]] && die "Programa duplicado em --programs: '$prog'."
        done
        PROGRAMS+=("$prog")
    done < <(split_csv "$ARG_PROGRAMS")
    [[ ${#PROGRAMS[@]} -gt 0 ]] || die "Nenhum programa válido em --programs."

    # Consistência nos dois sentidos, idêntica à do modo coleta.
    for prog in "${PROGRAMS[@]}"; do
        local prof="${PROGRAM_PROFILE[$prog]}"
        [[ " ${PROFILES[*]} " == *" $prof "* ]] \
            || die "Inconsistência: programa '$prog' é do perfil '$prof', que não está em --profiles ($ARG_PROFILES)."
    done
    for p in "${PROFILES[@]}"; do
        local found=0
        for prog in "${PROGRAMS[@]}"; do
            [[ "${PROGRAM_PROFILE[$prog]}" == "$p" ]] && { found=1; break; }
        done
        [[ $found -eq 1 ]] \
            || die "Inconsistência: perfil '$p' está em --profiles mas nenhum programa de --programs pertence a ele."
    done
}

# =============================================================================
# Carrega capabilities + libs + arquivo de cenários
# =============================================================================
load_libs() {
    CAPABILITIES_FILE="${CAPABILITIES_FILE:-${LIB_DIR}/capabilities.sh}"

    if [[ ! -r "$CAPABILITIES_FILE" ]]; then
        log_error "Arquivo de capabilities não encontrado: $CAPABILITIES_FILE"
        log_info  "Rode primeiro: bash lib/check_dependencies.sh"
        exit 1
    fi
    # shellcheck disable=SC1090
    source "$CAPABILITIES_FILE"

    : "${TURBOSTAT_SUDO?capabilities corrompido: TURBOSTAT_SUDO ausente}"
    : "${TURBOSTAT_HAS_TEMP:?capabilities corrompido: TURBOSTAT_HAS_TEMP ausente}"
    : "${TURBOSTAT_HAS_CORETMP:?capabilities corrompido: TURBOSTAT_HAS_CORETMP ausente}"
    : "${RAPL_METHOD:?capabilities corrompido: RAPL_METHOD ausente}"

    local lib
    for lib in scenarios_runtime.sh affinity.sh governor.sh; do
        if [[ ! -r "${LIB_DIR}/${lib}" ]]; then
            log_error "${lib} não encontrado em ${LIB_DIR}."
            exit 1
        fi
        # shellcheck disable=SC1090
        source "${LIB_DIR}/${lib}"
    done

    # shellcheck disable=SC1090
    source "$SCENARIOS_PATH"
    if [[ ${#SCENARIOS[@]} -eq 0 ]]; then
        log_error "Nenhum cenário foi carregado de $SCENARIOS_PATH."
        log_info  "Verifique se add_scenario foi chamado lá dentro."
        exit 1
    fi
}

# =============================================================================
# check_environment
#
# Verifica o que faria a sessão falhar no meio: root, binários e as pastas de
# saída dos programas de I/O. Os programas I/O-bound abrem o arquivo de saída
# direto (fopen), sem criar a pasta: se ela faltar, dezenas de execuções
# falhariam no meio de uma sessão de horas. Mesmo tratamento do overhead.sh.
# =============================================================================
check_environment() {
    section "Validação do ambiente"

    if [[ "$(id -u)" -ne 0 ]]; then
        die "Este modo requer root (drop_caches, governor, turbostat). Use sudo."
    fi
    log_ok "Executando como root."

    local prog missing=0
    for prog in "${PROGRAMS[@]}"; do
        local bin="${APPLICATIONS_DIR}/${PROGRAM_BIN[$prog]}"
        if [[ -x "$bin" ]]; then
            log_ok "[$prog] binário encontrado: ${PROGRAM_BIN[$prog]}"
        elif [[ -f "$bin" ]]; then
            log_error "[$prog] binário existe mas não é executável: ${PROGRAM_BIN[$prog]}"
            missing=1
        else
            log_error "[$prog] binário NÃO encontrado: ${PROGRAM_BIN[$prog]}"
            missing=1
        fi
    done
    [[ $missing -eq 0 ]] || die "Um ou mais binários ausentes. Compile-os em applications/ antes de rodar."

    # Pastas de saída dos programas de I/O selecionados.
    for prog in "${PROGRAMS[@]}"; do
        local outdir=""
        case "$prog" in
            merge)   outdir="/scratch2/TESTES_IO_TCC/output_io_merge_sort" ;;
            huffman) outdir="/scratch2/TESTES_IO_TCC/output_huffman_io_pipeline" ;;
            *)       continue ;;
        esac
        if [[ ! -d "$outdir" ]]; then
            mkdir -p "$outdir" || die "Não foi possível criar o diretório de saída de '$prog': $outdir"
            log_ok "[$prog] diretório de saída criado: $outdir"
        else
            log_ok "[$prog] diretório de saída existe: $outdir"
        fi
    done
    # O merge também precisa da pasta temporária.
    for prog in "${PROGRAMS[@]}"; do
        if [[ "$prog" == "merge" && ! -d "/scratch2/TESTES_IO_TCC/tmp" ]]; then
            mkdir -p "/scratch2/TESTES_IO_TCC/tmp" || die "Não foi possível criar /scratch2/TESTES_IO_TCC/tmp"
            log_ok "[merge] diretório temporário criado: /scratch2/TESTES_IO_TCC/tmp"
        fi
    done
    separator
}

# =============================================================================
# detect_turbostat_mode
#
# Descobre COMO pedir o carimbo de tempo ao turbostat desta máquina, testando
# as formas possíveis em vez de assumir uma (a opção muda entre versões do
# turbostat). Cada teste roda o turbostat por 1 amostra, uma vez por sessão;
# a alternativa seria descobrir o erro só depois de horas de execução.
# Nas sessões do TCC funcionou a Forma 1 (--show Time_Of_Day_Seconds).
#
# Preenche TS_OPTS (array de opções, sem --cpu/--interval) e TS_HAS_TIME.
# =============================================================================
TS_OPTS=()
TS_HAS_TIME=0
TS_SHOW_COLS="Core,CPU,Bzy_MHz,Busy%,CoreTmp,CoreThr,PkgTmp,PkgWatt,CorWatt"

_turbostat_probe_header() {
    # Roda turbostat por 1 amostra e devolve a linha de cabeçalho (a que contém
    # Bzy_MHz). Silencia erro: quem chama decide pelo conteúdo devolvido.
    LC_ALL=C $TURBOSTAT_SUDO turbostat "$@" \
        --quiet --interval 1 --num_iterations 1 2>/dev/null \
        | grep -m1 "Bzy_MHz" || true
}

detect_turbostat_mode() {
    section "Detecção do modo do turbostat"

    if [[ "$TURBOSTAT_SUDO" == "UNAVAILABLE" ]]; then
        die "turbostat indisponível — é dependência crítica desta etapa."
    fi

    local hdr

    # Forma 1: o carimbo pedido dentro do próprio --show.
    hdr="$(_turbostat_probe_header --show "Time_Of_Day_Seconds,${TS_SHOW_COLS}")"
    if [[ "$hdr" == *"Time_Of_Day_Seconds"* ]]; then
        TS_OPTS=(--show "Time_Of_Day_Seconds,${TS_SHOW_COLS}")
        TS_HAS_TIME=1
        log_ok "Carimbo de tempo via --show Time_Of_Day_Seconds."
    else
        # Forma 2: --enable para ligar a coluna + --show para as demais.
        hdr="$(_turbostat_probe_header --enable Time_Of_Day_Seconds --show "$TS_SHOW_COLS")"
        if [[ "$hdr" == *"Time_Of_Day_Seconds"* ]]; then
            TS_OPTS=(--enable Time_Of_Day_Seconds --show "$TS_SHOW_COLS")
            TS_HAS_TIME=1
            log_ok "Carimbo de tempo via --enable Time_Of_Day_Seconds."
        else
            # Forma 3: sem carimbo. Funciona, mas o cruzamento com o observador
            # passa a depender do índice da amostra, que acumula desvio.
            hdr="$(_turbostat_probe_header --show "$TS_SHOW_COLS")"
            TS_OPTS=(--show "$TS_SHOW_COLS")
            TS_HAS_TIME=0
            log_warn "turbostat não expôs Time_Of_Day_Seconds nesta máquina."
            log_warn "A coluna timestamp do CSV do turbostat sairá como N/A."
            log_warn "O cruzamento com o raw_map dependerá do índice da amostra."
        fi
    fi

    [[ -n "$hdr" ]] || die "turbostat não produziu cabeçalho utilizável. Verifique a instalação."

    # Avisa sobre colunas pedidas que esta versão não entrega. Não é fatal: o
    # parser grava N/A no lugar. Melhor saber agora do que descobrir no gráfico.
    local col
    for col in Bzy_MHz Busy% CoreTmp CoreThr PkgTmp PkgWatt CorWatt; do
        [[ "$hdr" == *"$col"* ]] || log_warn "Coluna ausente no turbostat: $col (sairá como N/A)."
    done

    log_info "Cabeçalho detectado: $(echo "$hdr" | tr '\t' ' ' | tr -s ' ')"
    separator
}

# =============================================================================
# Powercap — idêntico ao dos programs/*.sh, inclusive no wrap-around.
# =============================================================================
read_powercap() {
    local file="$1"
    [[ -r "$file" ]] && cat "$file" 2>/dev/null || echo "N/A"
}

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
# start_turbostat <outfile> <cpu_list>
# =============================================================================
start_turbostat() {
    local outfile="$1" cpu_list="$2"
    LC_ALL=C $TURBOSTAT_SUDO turbostat \
        "${TS_OPTS[@]}" \
        --quiet \
        --cpu "$cpu_list" \
        --interval "$SAMPLE_INTERVAL" \
        > "$outfile" 2>&1 &
    echo $!
}

# =============================================================================
# observe_threads <pid> <outfile> <scenario_prefix> <run> <interval>
#
# O observador. Roda em background, em bash PURO: EPOCHREALTIME, `read` e
# expansão de parâmetro são builtins, então em regime não há nenhum fork por
# amostra além do `sleep`. Isso importa: o observador roda em paralelo à carga
# que está sendo medida.
#
# De onde vem o dado: /proc/<pid>/task/<tid>/stat é uma janela para o kernel —
# ao ler o arquivo, o kernel responde com o estado atual daquela thread. Os
# campos de interesse são o 3 (estado) e o 39 (último núcleo em que executou).
#
# O campo 2 é o nome do programa entre parênteses e PODE conter espaços, o que
# quebraria a contagem por posição. Por isso descartamos tudo até o ')': o
# resto começa no campo 3, então estado = índice 0 e núcleo = índice 36.
#
# NUMERAÇÃO DAS THREADS
# O gráfico precisa dizer "thread 3", não "TID 48213". O OpenMP cria as threads
# em sequência e o Linux atribui TIDs crescentes, então a ordem de aparição
# reproduz a numeração. A atribuição é feita UMA VEZ por execução e congelada:
# se uma thread sumir de uma amostra, as outras mantêm seus números (reordenar
# a cada amostra faria uma thread "pular de faixa" no gráfico, um fenômeno que
# nunca aconteceu).
#
# A thread 0 tem âncora garantida pelo kernel: a thread principal tem TID igual
# ao PID do processo. Por isso ela é pré-registrada como 0 antes do laço.
#
# ANOMALIA ESPERADA NA PRIMEIRA AMOSTRA (não é defeito):
# na amostra 1 a thread 0 pode aparecer num núcleo FORA da lista do cenário —
# por exemplo no 19 num cenário restrito a 0-7. O motivo é que o campo 39 do
# /proc informa o ÚLTIMO núcleo em que a thread executou, e no primeiro instante
# de vida o processo ainda é uma cópia do shell, antes de o taskset aplicar a
# máscara ou de o runtime OpenMP honrar o OMP_PLACES. Por isso a amostra 1 é
# descartada pelo verificador e pela análise.
#
# Gravamos TID e thread_num lado a lado: o primeiro é o fato bruto, o segundo é
# a interpretação. Se a interpretação se revelar errada, corrige-se no
# pós-processamento sem reexecutar nada. Os cenários *pinned* conferem isso de
# graça — neles sabe-se de antemão qual núcleo cada thread deveria ocupar.
# =============================================================================
observe_threads() {
    local prog_pid="$1" outfile="$2" sp="$3" run="$4" interval="$5"

    local -A tid_num=()
    local next_num=1
    local sample=0

    # Âncora: a thread principal é a thread 0 do OpenMP.
    tid_num[$prog_pid]=0

    exec 3>>"$outfile" || return 1

    while kill -0 "$prog_pid" 2>/dev/null; do
        sample=$((sample + 1))
        # A troca ,->. é redundante com o LC_ALL=C do topo, mas custa zero
        # (expansão de parâmetro, sem fork) e garante que uma vírgula
        # decimal jamais vire separador de campo no CSV.
        local ts="${EPOCHREALTIME/,/.}"

        # --- 1ª passada: registra TIDs ainda não numerados ---
        # Só ordena quando há novidade; em regime esta parte não faz nada.
        local new_tids=() d tid
        for d in /proc/"$prog_pid"/task/*; do
            tid="${d##*/}"
            [[ "$tid" == "*" ]] && break
            [[ -n "${tid_num[$tid]:-}" ]] && continue
            new_tids+=("$tid")
        done
        if [[ ${#new_tids[@]} -gt 0 ]]; then
            local t
            while IFS= read -r t; do
                [[ -z "$t" ]] && continue
                tid_num[$t]=$next_num
                next_num=$((next_num + 1))
            done < <(printf '%s\n' "${new_tids[@]}" | sort -n)
        fi

        # --- 2ª passada: lê estado e núcleo de cada thread ---
        for d in /proc/"$prog_pid"/task/*; do
            tid="${d##*/}"
            [[ "$tid" == "*" ]] && break
            local line=""
            read -r line < "$d/stat" 2>/dev/null || continue
            [[ -z "$line" ]] && continue

            # Descarta "pid (comm) " — o comm pode conter espaços e parênteses.
            local rest="${line##*) }"
            local -a f=($rest)

            local st="${f[0]:-N/A}"       # campo 3 do stat: estado
            local cpu="${f[36]:-N/A}"     # campo 39 do stat: último núcleo

            echo "${sp},${run},${sample},${ts},${tid},${tid_num[$tid]:-N/A},${cpu},${st}" >&3
        done

        sleep "$interval"
    done

    exec 3>&-
    return 0
}

# =============================================================================
# parse_turbostat_map <infile> <run> <scenario_prefix> <outcsv>
#
# Converte a saída do turbostat no CSV long da etapa.
#
# Duas particularidades desta máquina, confirmadas por inspeção da saída real:
#
#  (a) As colunas do PACOTE (PkgTmp, PkgWatt, CorWatt) aparecem em UMA linha por
#      amostra — a de resumo (Core e CPU = "-") e a do primeiro núcleo da lista.
#      As demais linhas terminam em CoreThr. Por isso lemos os valores do pacote
#      da LINHA DE RESUMO, que existe sempre, e não da linha do primeiro núcleo:
#      nos cenários de E-core o turbostat roda com --cpu 8-23 e a CPU 0 não
#      aparece. Lê-los da primeira linha faria a potência sumir em 16 das 40
#      rotinas.
#
#  (b) A linha de resumo é o marcador de início de cada amostra. Contamos as
#      amostras por ela, e não pelo cabeçalho, porque a repetição do cabeçalho
#      depende da versão e do destino da saída.
#
# Colunas ausentes viram N/A, nunca zero nem vazio: zero significaria "medi e
# deu zero", e N/A significa "não há medida" (mesma convenção do summarize).
# =============================================================================
parse_turbostat_map() {
    local infile="$1" run="$2" sp="$3" outcsv="$4"
    [[ -s "$infile" ]] || { log_warn "turbostat não produziu saída utilizável."; return 1; }

    awk -v run="$run" -v sp="$sp" '
    BEGIN {
        sample = 0
        c_ts=0; c_core=0; c_cpu=0; c_bzy=0; c_busy=0
        c_ctmp=0; c_cthr=0; c_ptmp=0; c_pw=0; c_cw=0
        s_ptmp="N/A"; s_pw="N/A"; s_cw="N/A"
    }
    # Cabeçalho: única linha que contém o nome literal Bzy_MHz.
    /Bzy_MHz/ {
        for (i = 1; i <= NF; i++) {
            if      ($i == "Time_Of_Day_Seconds") c_ts   = i
            else if ($i == "Core")                c_core = i
            else if ($i == "CPU")                 c_cpu  = i
            else if ($i == "Bzy_MHz")             c_bzy  = i
            else if ($i == "Busy%")               c_busy = i
            else if ($i == "CoreTmp")             c_ctmp = i
            else if ($i == "CoreThr")             c_cthr = i
            else if ($i == "PkgTmp")              c_ptmp = i
            else if ($i == "PkgWatt")             c_pw   = i
            else if ($i == "CorWatt")             c_cw   = i
        }
        next
    }
    /^[[:space:]]*$/ { next }

    {
        # Linha de resumo: abre uma amostra e carrega os valores do pacote.
        if (c_core > 0 && $c_core == "-") {
            sample++
            s_ptmp = (c_ptmp > 0 && c_ptmp <= NF) ? $c_ptmp : "N/A"
            s_pw   = (c_pw   > 0 && c_pw   <= NF) ? $c_pw   : "N/A"
            s_cw   = (c_cw   > 0 && c_cw   <= NF) ? $c_cw   : "N/A"
            next
        }

        # Linha de núcleo: CPU tem de ser numérica.
        if (c_cpu < 1 || c_cpu > NF || $c_cpu !~ /^[0-9]+$/) next
        if (sample == 0) sample = 1

        ts   = (c_ts   > 0 && c_ts   <= NF) ? $c_ts   : "N/A"
        bzy  = (c_bzy  > 0 && c_bzy  <= NF) ? $c_bzy  : "N/A"
        busy = (c_busy > 0 && c_busy <= NF) ? $c_busy : "N/A"
        ctmp = (c_ctmp > 0 && c_ctmp <= NF) ? $c_ctmp : "N/A"
        cthr = (c_cthr > 0 && c_cthr <= NF) ? $c_cthr : "N/A"

        print sp "," run "," sample "," ts "," $c_cpu "," bzy "," busy "," \
              ctmp "," cthr "," s_ptmp "," s_pw "," s_cw
    }' "$infile" >> "$outcsv"
    return 0
}

# =============================================================================
# init_csvs <prog> <dir>
# =============================================================================
init_csvs() {
    local prog="$1" dir="$2"

    MAP_CSV="${dir}/raw_map_${prog}.csv"
    TSMAP_CSV="${dir}/raw_turbostat_map_${prog}.csv"
    ENERGY_CSV="${dir}/energy_map_${prog}.csv"

    cat > "$MAP_CSV" << 'EOF'
scenario_id,scenario_name,mode,threads,governor,cpu_list,run,sample,timestamp,tid,thread_num,cpu_id,state
EOF
    cat > "$TSMAP_CSV" << 'EOF'
scenario_id,scenario_name,mode,threads,governor,cpu_list,run,sample,timestamp,cpu_id,bzy_mhz,busy_pct,core_temp_c,core_thr,temp_pkg_c,pkg_watt,cor_watt
EOF
    cat > "$ENERGY_CSV" << 'EOF'
scenario_id,scenario_name,mode,threads,governor,cpu_list,run,t_start,t_end,wall_time_s,energy_pkg_j,energy_cores_j,exit_code
EOF
}

# =============================================================================
# run_once <prog> <run_id> <scenario fields...>
#
# Uma execução mapeada (etapas a-h do cabeçalho). A ordem é a mesma do run_once
# dos programs/*.sh, mas sem o perf stat: no lugar dele, o programa roda em
# segundo plano e o observador de threads roda ao lado.
# =============================================================================
PROG_PID=""
OBS_PID=""
TS_PID=""

run_once() {
    local prog="$1" run_id="$2"
    local scenario_id="$3" scenario_name="$4" mode="$5" threads="$6" governor="$7"
    local cpu_list="$8"

    local bin="${APPLICATIONS_DIR}/${PROGRAM_BIN[$prog]}"
    local ts_out="${TMP_DIR}/turbostat_${prog}_${scenario_id}_${threads}_${governor}_${run_id}.txt"

    # Prefixo CSV com as 6 colunas de identificação da rotina. cpu_list entre
    # aspas porque contém vírgulas nos cenários pinned multi-thread.
    local sp="${scenario_id},${scenario_name},${mode},${threads},${governor},\"${cpu_list}\""

    # --- Afinidade do cenário ---
    if ! build_affinity "$scenario_name" "$threads" "$cpu_list"; then
        log_error "[$scenario_id|$mode|$governor] falha ao montar afinidade. Pulando."
        return 1
    fi

    # --- Comando em ARRAY (APPLICATIONS_DIR pode conter espaços; ver
    #     build_program_argv). Nos cenários "only", o taskset restringe o
    #     programa ao conjunto de núcleos do cenário. ---
    local -a cmd=()
    if [[ -n "$AFF_TASKSET_PREFIX" ]]; then
        cmd=(taskset -c "$cpu_list")
    fi
    if ! build_program_argv "$prog"; then
        log_error "[$scenario_id] args desconhecidos para '$prog'. Pulando."
        return 1
    fi
    cmd+=("$bin" "${PROG_ARGV[@]}")

    # --- drop_caches (programas de I/O), antes de subir o turbostat ---
    # Mesma posição da coleta: depois da afinidade e antes do turbostat, para
    # que o I/O do sync não contamine a janela de medição.
    # LIMITAÇÃO: o cache é esvaziado uma vez por execução, mas o Grep (150
    # varreduras) e o Huffman (1 + niter leituras) leem o arquivo várias vezes
    # dentro da mesma execução. As leituras seguintes podem vir da cópia que
    # ficou na RAM, e não do disco (hipótese). O mesmo vale para a coleta
    # principal.
    if [[ "${PROGRAM_DROP[$prog]}" -eq 1 ]]; then
        sync
        if ! echo 3 > /proc/sys/vm/drop_caches 2>/dev/null; then
            log_warn "[$scenario_id] drop_caches falhou (precisa root). Cache pode contaminar o I/O."
        fi
    fi

    # --- Turbostat em background ---
    TS_PID="$(start_turbostat "$ts_out" "$cpu_list")"

    # --- Energia ANTES (powercap) ---
    local e_pkg_before="N/A" e_cores_before="N/A"
    if [[ "$RAPL_METHOD" == "powercap" ]]; then
        e_pkg_before=$(read_powercap "$POWERCAP_PKG")
        e_cores_before=$(read_powercap "$POWERCAP_CORES")
    fi

    # --- Programa em background + observador ---
    local t_start="${EPOCHREALTIME/,/.}"
    OMP_NUM_THREADS="$threads" \
    OMP_PLACES="$AFF_OMP_PLACES" \
    OMP_PROC_BIND="$AFF_OMP_PROC_BIND" \
        "${cmd[@]}" > /dev/null 2>&1 &
    PROG_PID=$!

    observe_threads "$PROG_PID" "$MAP_CSV" "$sp" "$run_id" "$SAMPLE_INTERVAL" &
    OBS_PID=$!
    # Fixa o observador para que sua interferência seja previsível e rastreável.
    taskset -cp "$OBSERVER_CORE" "$OBS_PID" > /dev/null 2>&1 \
        || log_warn "[$scenario_id] não foi possível fixar o observador no núcleo $OBSERVER_CORE."

    local rc=0
    wait "$PROG_PID" || rc=$?
    local t_end="${EPOCHREALTIME/,/.}"
    PROG_PID=""

    # --- Encerra observador e turbostat ---
    if [[ -n "$OBS_PID" ]]; then
        wait "$OBS_PID" 2>/dev/null || true   # o laço sai sozinho ao fim do programa
        OBS_PID=""
    fi
    if [[ -n "$TS_PID" ]]; then
        sleep 0.3
        kill "$TS_PID" 2>/dev/null
        wait "$TS_PID" 2>/dev/null || true
        TS_PID=""
    fi

    # --- Energia DEPOIS (powercap) ---
    local energy_pkg="N/A" energy_cores="N/A"
    if [[ "$RAPL_METHOD" == "powercap" ]]; then
        local e_pkg_after e_cores_after
        e_pkg_after=$(read_powercap "$POWERCAP_PKG")
        e_cores_after=$(read_powercap "$POWERCAP_CORES")
        energy_pkg=$(uj_to_joules "$e_pkg_before" "$e_pkg_after" "$POWERCAP_PKG_MAX")
        energy_cores=$(uj_to_joules "$e_cores_before" "$e_cores_after" "$POWERCAP_CORES_MAX")
    fi

    # --- Converte a saída do turbostat ---
    parse_turbostat_map "$ts_out" "$run_id" "$sp" "$TSMAP_CSV" || true
    rm -f "$ts_out"

    # --- Linha do energy_map ---
    local wall; wall=$(awk "BEGIN {printf \"%.4f\", $t_end - $t_start}")
    echo "${sp},${run_id},${t_start},${t_end},${wall},${energy_pkg},${energy_cores},${rc}" >> "$ENERGY_CSV"

    return "$rc"
}

# =============================================================================
# run_program <token>
# =============================================================================
run_program() {
    local prog="$1"
    local outdir="${SESSION_ROOT}/threadmap_${prog}"

    section "Programa: ${PROGRAM_LABEL[$prog]} ($prog) — perfil ${PROGRAM_PROFILE[$prog]}"

    mkdir -p "$outdir" || { log_error "Falha ao criar $outdir."; return 1; }
    init_csvs "$prog" "$outdir"
    log_info "Saída em: $outdir"
    separator

    local n_scen=${#SCENARIOS[@]}
    local sc_idx=0 ok=0 fail=0
    local sc
    for sc in "${SCENARIOS[@]}"; do
        sc_idx=$((sc_idx + 1))
        scenario_parse "$sc"

        # Governor da rotina. Se não aplicar, pular: não queremos mapeamento
        # rotulado com um governor que não estava ativo.
        if ! governor_ensure "$GOVERNOR" > /dev/null 2>&1; then
            log_error "[Rotina $sc_idx/$n_scen] $SCENARIO_ID | $SCENARIO_NAME | $MODE | $GOVERNOR — governor não aplicado. PULADA."
            fail=$((fail + 1))
            continue
        fi

        local r
        for ((r = 1; r <= ARG_RUNS; r++)); do
            local label="[Rotina $sc_idx/$n_scen] $SCENARIO_ID | $SCENARIO_NAME | $MODE | threads=$N_THREADS | $GOVERNOR | cpu_list=\"$CPU_LIST\""
            [[ "$ARG_RUNS" -gt 1 ]] && label="${label} | run $r/$ARG_RUNS"

            log_info "Executando ${label}"
            if run_once "$prog" "$r" \
                        "$SCENARIO_ID" "$SCENARIO_NAME" "$MODE" "$N_THREADS" \
                        "$GOVERNOR" "$CPU_LIST"; then
                log_ok "Concluída."
                ok=$((ok + 1))
            else
                log_error "FALHOU (o mapeamento parcial foi preservado nos CSVs)."
                fail=$((fail + 1))
            fi
        done
        log_mirror
    done

    separator
    log_ok "[$prog] rotinas mapeadas com sucesso: $ok"
    [[ $fail -gt 0 ]] && log_warn "[$prog] rotinas com falha: $fail"
    log_ok "[$prog] mapa      : $MAP_CSV"
    log_ok "[$prog] turbostat : $TSMAP_CSV"
    log_ok "[$prog] energia   : $ENERGY_CSV"
    separator

    [[ $ok -gt 0 ]]
}

# =============================================================================
# print_run_config
# =============================================================================
print_run_config() {
    section "Configuração da sessão de mapeamento de threads"
    echo "  Nome (raiz)        : $ARG_NAME"
    echo "  Perfis             : ${PROFILES[*]}"
    echo "  Programas          : ${PROGRAMS[*]}"
    echo "  Arquivo cenários   : $(basename "$SCENARIOS_PATH")  ($SCENARIOS_PATH)"
    echo "  Rotinas por programa: ${#SCENARIOS[@]}"
    echo "  Runs por rotina    : $ARG_RUNS"
    echo "  Intervalo amostra  : ${SAMPLE_INTERVAL}s (turbostat e observador)"
    echo "  Núcleo do observador: $OBSERVER_CORE"
    echo "  Protocolo térmico  : nenhum (sem stress, cooldown ou portão)"
    echo "  Total de execuções : $(( ${#SCENARIOS[@]} * ARG_RUNS * ${#PROGRAMS[@]} ))"
    separator
}

# =============================================================================
# LOG DA SESSÃO — mesmo mecanismo do overhead.sh.
#
# A saída é duplicada com tee: a tela continua igual e uma cópia vai para /tmp
# desde a primeira linha (a pasta de saída ainda não existe nesse ponto). O
# espelhamento em outputs/<name>/threadmap.log acontece assim que a pasta
# existe e se repete ao fim de cada rotina, para que o arquivo esteja sempre
# atualizado mesmo se a sessão for interrompida.
# =============================================================================
LOG_TMP=""
LOG_FINAL=""
LOG_OWNED=0

log_start() {
    if [[ -n "${THREADMAP_LOG_TMP:-}" ]]; then
        LOG_TMP="$THREADMAP_LOG_TMP"
        LOG_OWNED=0
    else
        LOG_TMP="$(mktemp -t threadmap_log.XXXXXX)" || return 1
        LOG_OWNED=1
        exec > >(tee -a "$LOG_TMP") 2>&1
    fi
    return 0
}

log_mirror() {
    [[ -z "$LOG_TMP" || -z "$LOG_FINAL" ]] && return 0
    [[ -r "$LOG_TMP" ]] || return 0
    sed 's/\x1b\[[0-9;]*m//g' "$LOG_TMP" > "$LOG_FINAL" 2>/dev/null
}

# =============================================================================
# Limpeza e restauração
# =============================================================================
TMP_DIR=""
SESSION_ROOT=""
MAP_CSV=""
TSMAP_CSV=""
ENERGY_CSV=""
_CLEANUP_DONE=0

cleanup() {
    [[ "$_CLEANUP_DONE" -eq 1 ]] && return
    _CLEANUP_DONE=1

    # Derruba o que estiver em background antes de qualquer outra coisa: uma
    # interrupção no meio de uma rotina deixaria turbostat e observador vivos.
    [[ -n "$PROG_PID" ]] && kill "$PROG_PID" 2>/dev/null
    [[ -n "$OBS_PID"  ]] && kill "$OBS_PID"  2>/dev/null
    [[ -n "$TS_PID"   ]] && kill "$TS_PID"   2>/dev/null

    # A restauração do governor vem antes do espelhamento porque ela imprime.
    if declare -F governor_restore_original > /dev/null 2>&1; then
        governor_restore_original
    fi

    [[ -n "$LOG_TMP" ]] && sleep 0.3
    log_mirror

    [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]] && rm -rf "$TMP_DIR"
    [[ "$LOG_OWNED" -eq 1 && -n "$LOG_TMP" && -f "$LOG_TMP" ]] && rm -f "$LOG_TMP"
}

on_interrupt() {
    echo ""
    log_warn "Interrompido pelo usuário. Encerrando processos em background..."
    cleanup
    log_warn "Limpeza concluída."
    exit 1
}

# =============================================================================
# MAIN
# =============================================================================
main() {
    # ETAPA 1 — leitura e conferência dos parâmetros
    parse_args "$@"
    validate_args

    log_start || log_warn "Não foi possível criar o log temporário da sessão."

    # ETAPA 7 (no fim) — garante a limpeza mesmo se o script parar no meio:
    # Ctrl+C ou kill chamam on_interrupt; o fim normal chama cleanup.
    trap on_interrupt SIGINT SIGTERM
    trap cleanup EXIT

    separator
    echo -e "${BLU}        Thread Mapping — threadmap.sh${NC}"
    echo -e "${BLU}        $(date)${NC}"
    separator

    load_libs               # ETAPA 2 — bibliotecas e arquivo de cenários
    print_run_config
    check_environment       # ETAPA 3 — root, binários, pastas de saída
    detect_turbostat_mode   # ETAPA 4 — como obter o horário do turbostat

    # ETAPA 5 — pasta de saída e governor original
    SESSION_ROOT="${OUTPUTS_ROOT}/${ARG_NAME}"
    [[ -e "$SESSION_ROOT" ]] \
        && die "A pasta da sessão já existe: $SESSION_ROOT (escolha outro --name ou remova a pasta)."
    mkdir -p "$SESSION_ROOT" || die "Não foi possível criar $SESSION_ROOT."
    LOG_FINAL="${SESSION_ROOT}/threadmap.log"
    log_mirror
    log_ok "Estrutura criada em: $SESSION_ROOT"

    TMP_DIR="$(mktemp -d -t threadmap.XXXXXX)" || die "Não foi possível criar diretório temporário."

    # Salva o governor original; o trap EXIT restaura.
    governor_save_original

    # ETAPA 6 — mapeamento: programa -> rotina -> execução
    section "Execução do mapeamento"
    local prog total=${#PROGRAMS[@]} idx=0 ok=0 fail=0
    for prog in "${PROGRAMS[@]}"; do
        idx=$((idx + 1))
        log_info "[Programa $idx/$total] $prog"
        if run_program "$prog"; then
            ok=$((ok + 1))
        else
            log_error "Programa '$prog' não produziu nenhuma rotina válida."
            fail=$((fail + 1))
        fi
        log_mirror
    done

    section "Sessão de mapeamento concluída"
    log_ok "Programas concluídos: $ok/$total"
    [[ $fail -gt 0 ]] && log_warn "Programas sem resultado: $fail/$total"
    log_ok "Resultados em: $SESSION_ROOT"
    log_ok "Log da sessão: $LOG_FINAL"
    separator
}

main "$@"
