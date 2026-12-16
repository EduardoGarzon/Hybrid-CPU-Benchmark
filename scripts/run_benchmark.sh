#!/usr/bin/env bash
# =============================================================================
# ARQUIVO:  run_benchmark.sh
# FUNÇÃO:   orquestrador do benchmark. É o ponto de entrada único: um comando
#           roda uma sessão inteira de coleta (ou um dos modos auxiliares).
# =============================================================================
#
# O QUE FAZ (modo coleta, o principal)
#   Executa cada programa escolhido em todas as rotinas do arquivo de
#   cenários, repetindo cada rotina --runs vezes, e grava as métricas de cada
#   execução em CSV. Rotina = cenário x número de threads x governor
#   (no TCC: 5 x 4 x 2 = 40 rotinas por programa, Tabela de rotinas da
#   Seção 3.7). Fluxo descrito na Seção 3.8 da monografia.
#
#   Este script NÃO mede nada sozinho: ele valida, prepara o ambiente e chama
#   um script por programa (pasta programs/, ex.: programs/cpu_md.sh). Quem
#   aplica o governor, fixa as threads nos núcleos, roda perf/turbostat/RAPL
#   e grava os CSVs é esse script do programa.
#
# ETAPAS (modo coleta)
#   1. Lê e valida os parâmetros (parse_args, validate_args), inclusive a
#      consistência classes x programas (ver abaixo).
#   2. Limpa a tela e mostra a configuração da sessão.
#   3. lib/check_dependencies.sh: confere perf, turbostat, stress-ng/stress,
#      powercap e Hyper-Threading, e grava o resultado em lib/capabilities.sh.
#   4. lib/show_system_info.sh: mostra processador, núcleos, cache, governor
#      e kernel.
#   5. Confere se os binários de TODOS os programas existem (validate_binaries).
#   6. Cria as pastas de saída (create_output_tree).
#   7. lib/stress_cpu.sh: aquece a CPU com carga sintética, uma única vez
#      por sessão, para começar as medições com o processador já quente.
#   8. Roda cada programa, um por vez, como um processo separado
#      (run_program). Se um programa falhar, o erro é mostrado e a sessão
#      segue para o próximo.
#
# PARÂMETROS (modo coleta: todos obrigatórios, não há valores padrão)
#   --name       nome da sessão; vira a pasta outputs/<name>/ (não pode existir)
#   --profiles   classes: cpu, mem, io (separadas por vírgula)
#   --programs   programas (separados por vírgula):
#                  cpu: md, mandel, lu
#                  mem: spmv, jacobi, bfs
#                  io : merge, huffman, grep
#   --scenarios  arquivo de cenários dentro de config/ (ex.: scenarios_i9.sh)
#   --runs       execuções por rotina (inteiro > 0)
#   --stress     segundos de aquecimento da CPU (inteiro >= 0; 0 = sem aquecimento)
#
#   Consistência classes x programas: todo programa precisa ser de uma classe
#   listada em --profiles, e toda classe listada precisa ter ao menos um
#   programa. Ex.: "--profiles cpu --programs bfs" é recusado (bfs é mem);
#   "--profiles cpu,mem --programs md" também (mem ficaria sem programa).
#   Assim não se criam pastas vazias nem se roda algo fora do declarado.
#
# USO (a partir da pasta scripts/; precisa de sudo, porque trocar o governor,
#      ler a energia (RAPL), usar o turbostat e limpar o cache de páginas
#      exigem permissão de administrador)
#   sudo ./run_benchmark.sh --name <sessao> --profiles <cpu,mem,io> \
#        --programs <p1,p2,...> --scenarios scenarios_i9.sh --runs <N> --stress <seg>
#   Ajuda: ./run_benchmark.sh --help
#
# SAÍDAS (modo coleta)
#   outputs/<name>/
#     benchmark_cpu_bound/       (se algum programa cpu for executado)
#       results_md/      raw_md.csv  e  turbostat_raw_md.csv
#       results_mandel/  ...   results_lu/ ...
#     benchmark_memory_bound/    (se algum programa mem for executado)
#       results_spmv/ ...  results_jacobi/ ...  results_bfs/ ...
#     benchmark_io_bound/        (se algum programa io for executado)
#       results_merge/ ...  results_huffman/ ...  results_grep/ ...
#   raw_<prog>.csv           1 linha por execução, com todas as métricas
#   turbostat_raw_<prog>.csv 1 linha por núcleo por amostra (1 por segundo)
#   As colunas dos dois arquivos estão descritas na Seção 3.8.3.
#
# MODOS AUXILIARES (não fazem a coleta principal; cada um chama outro script)
#   --summarize  resume uma sessão já coletada (chama summarize.sh).
#                Usa só --name, --profiles e --programs; não precisa de sudo.
#   --overhead   mede quanto perf, turbostat e powercap atrasam os programas
#                (chama overhead.sh). Tem parâmetros próprios: a linha de
#                comando inteira é repassada ao overhead.sh, que a valida.
#   --threadmap  registra em qual núcleo cada thread estava, a cada segundo
#                (chama threadmap.sh). Mesmos parâmetros da coleta, menos
#                --stress, e as mesmas 40 rotinas, para que cada figura do
#                mapeamento corresponda a uma linha das tabelas.
#   Nos modos --overhead e --threadmap, este script roda antes as etapas 3 e 4
#   (dependências e informações do sistema). Detalhes no cabeçalho de cada
#   script chamado.
#
# COMANDOS USADOS NO TCC (modo coleta: uma sessão por classe)
#   sudo ./run_benchmark.sh --name benchmark_cpu_bound_i9 --profiles cpu \
#        --programs md,mandel,lu --scenarios scenarios_i9.sh --runs 30 --stress 120
#   sudo ./run_benchmark.sh --name benchmark_memory_bound_i9 --profiles mem \
#        --programs spmv,jacobi,bfs --scenarios scenarios_i9.sh --runs 30 --stress 120
#   sudo ./run_benchmark.sh --name benchmark_io_bound_i9 --profiles io \
#        --programs merge,huffman,grep --scenarios scenarios_i9.sh --runs 30 --stress 120
#   Resultado: 9 programas x 40 rotinas x 30 execuções = 10.800 execuções.
#   Os comandos dos modos --overhead e --threadmap usados no TCC estão nos
#   cabeçalhos do overhead.sh e do threadmap.sh.
#
# DEPENDÊNCIAS
#   bash, perf, turbostat, stress-ng (ou stress), acesso ao powercap
#   (/sys/class/powercap) e os binários compilados em applications/.
#
# OBSERVAÇÕES
#   - Os exemplos do texto de ajuda (--help) usam nomes e valores
#     ilustrativos, diferentes dos usados no TCC (listados acima).
#   - O texto de ajuda e a mensagem final do --summarize falam em "tabelas";
#     hoje o summarize gera um único arquivo por programa, o <prog>_tidy.csv.
# =============================================================================

# -u: erro ao usar uma variável não definida (pega erros de digitação).
set -u

# =============================================================================
# Pastas do projeto, calculadas a partir de onde este script está (scripts/),
# para que ele funcione qualquer que seja a pasta de onde é chamado.
# =============================================================================
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB_DIR="${SCRIPT_DIR}/lib"
CONFIG_DIR="${SCRIPT_DIR}/config"
PROGRAMS_DIR="${SCRIPT_DIR}/programs"
APPLICATIONS_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)/applications"
OUTPUTS_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)/outputs"

# =============================================================================
# MENSAGENS NA TELA (cores e prefixos [INFO], [OK], [WARN], [ERROR])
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
# Para cada token aceito em --programs, define:
#   - PROGRAM_PROFILE : classe (cpu | mem | io)
#   - PROGRAM_BIN     : caminho do binário RELATIVO a applications/
#   - PROGRAM_SCRIPT  : script executor RELATIVO a programs/
#
# Para acrescentar um programa: uma entrada em cada tabela abaixo, um caso
# em program_bin_envvar e o script dele em programs/. As tabelas
# PROGRAM_PROFILE e PROFILE_DIR também existem no summarize.sh e no
# overhead.sh e precisam ser mantidas iguais.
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
declare -A PROGRAM_SCRIPT=(
    [md]="cpu_md.sh"        [mandel]="cpu_mandel.sh"  [lu]="cpu_lu.sh"
    [spmv]="mem_spmv.sh"    [jacobi]="mem_jacobi.sh"  [bfs]="mem_bfs.sh"
    [merge]="io_merge.sh"   [huffman]="io_huffman.sh" [grep]="io_grep.sh"
)
# Nome legível de cada programa (usado no título de cada programa na tela).
declare -A PROGRAM_LABEL=(
    [md]="Molecular Dynamics"   [mandel]="Mandelbrot Grid"  [lu]="LU Decomposition"
    [spmv]="SpMV"               [jacobi]="Jacobi"           [bfs]="BFS"
    [merge]="External Merge Sort" [huffman]="Huffman IO"    [grep]="Parallel Grep"
)
# Classe -> nome da pasta da classe dentro de outputs/<name>/.
declare -A PROFILE_DIR=(
    [cpu]="benchmark_cpu_bound"
    [mem]="benchmark_memory_bound"
    [io]="benchmark_io_bound"
)
# Classes aceitas em --profiles.
VALID_PROFILES="cpu mem io"

# =============================================================================
# usage — texto de ajuda (--help e mensagens de erro)
# =============================================================================
usage() {
    cat <<USAGE
Uso (todas as flags obrigatórias):
  sudo ./run_benchmark.sh --name <nome> --profiles <p1,p2,...> \\
       --programs <prog1,prog2,...> --scenarios <arquivo.sh> \\
       --runs <N> --stress <segundos>

Flags:
  --name       Nome da pasta raiz do benchmark (em outputs/<nome>/).
  --profiles   Perfis: cpu, mem, io (separados por vírgula).
  --programs   Programas (separados por vírgula). Tokens válidos:
               cpu: md, mandel, lu
               mem: spmv, jacobi, bfs
               io : merge, huffman, grep
  --scenarios  Arquivo de cenários em config/ (ex: scenarios_i9.sh).
  --runs       Inteiro > 0: execuções por cenário.
  --stress     Inteiro >= 0: segundos de aquecimento da CPU.

Exemplo (coleta):
  sudo ./run_benchmark.sh --name b1_cpu_i9 --profiles cpu \\
       --programs md,mandel,lu --scenarios scenarios_i9.sh --runs 30 --stress 60

Modo pós-processamento (--summarize):
  Processa CSVs de uma sessão já coletada; NÃO precisa de sudo e ignora
  --scenarios/--runs/--stress. Só exige --name, --profiles e --programs.
  Gera em cada results_<prog>/ a pasta summarize_<prog>/ com as tabelas.

  ./run_benchmark.sh --summarize --name b1_cpu_i9 --profiles cpu --programs md

Modo overhead (--overhead):
  Mede quanto turbostat/powercap/perf encarecem o tempo de execução. NÃO usa
  --profiles/--scenarios; exige sudo. As flags são as do overhead.sh e a linha
  de comando inteira é repassada a ele.

  sudo ./run_benchmark.sh --overhead --name overhead_programas \\
       --programs md,mandel,lu --threads 1 --nucleos 0 --governor performance \\
       --tool turbostat,powercap,perf --runs 15 --cooldown 5,40,10

  --nucleos é opcional: sem ela vale linux-scheduler. Fixar as threads reduz
  bastante a variação entre execuções em programas CPU e memory-bound.

  Gera outputs/<nome>/overhead_results.csv. Detalhes: ./overhead.sh --help

Modo mapeamento de threads (--threadmap):
  Registra, a cada segundo, em qual núcleo cada thread estava executando, junto
  com frequência, temperatura e potência daquele instante. Exige sudo. Usa as
  mesmas flags da coleta MENOS --stress (não há protocolo térmico nesta etapa).

  sudo ./run_benchmark.sh --threadmap --name cpu_thread_mapping --profiles cpu \\
       --programs md,mandel,lu --scenarios scenarios_i9.sh --runs 1

  Gera outputs/<nome>/threadmap_<prog>/. Detalhes: ./threadmap.sh --help
USAGE
}

# =============================================================================
# die <msg> — erro fatal: mostra mensagem, uso e sai.
# =============================================================================
die() {
    log_error "$*"
    echo ""
    usage
    exit 1
}

# =============================================================================
# PARSE DAS FLAGS NOMEADAS
# Não há valores padrão: cada parâmetro começa vazio, e quem confere se os
# obrigatórios foram passados é o validate_args.
# =============================================================================
ARG_NAME=""
ARG_PROFILES=""
ARG_PROGRAMS=""
ARG_SCENARIOS=""
ARG_RUNS=""
ARG_STRESS=""
ARG_SUMMARIZE=0   # 1 = modo pós-processamento (não coleta)
ARG_THREADMAP=0   # 1 = modo mapeamento thread->núcleo (não coleta métricas)

# Lê os parâmetros um a um. Recusa parâmetro desconhecido ou sem valor (ex.:
# "--name --runs 30"). Se um parâmetro aparecer duas vezes, vale o último.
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
            --stress)
                [[ $# -ge 2 && "${2:0:2}" != "--" ]] || die "Flag --stress requer um valor."
                ARG_STRESS="$2"; shift 2 ;;
            --summarize)
                ARG_SUMMARIZE=1; shift ;;
            --threadmap)
                ARG_THREADMAP=1; shift ;;
            -h|--help)
                usage; exit 0 ;;
            *)
                die "Flag desconhecida: '$1'." ;;
        esac
    done
}

# =============================================================================
# split_csv <string> — ecoa tokens separados por vírgula, um por linha,
# removendo espaços em volta e tokens vazios.
# =============================================================================
split_csv() {
    local IFS=','
    local tok
    for tok in $1; do
        tok="${tok#"${tok%%[![:space:]]*}"}"   # ltrim
        tok="${tok%"${tok##*[![:space:]]}"}"    # rtrim
        [[ -n "$tok" ]] && echo "$tok"
    done
}

# Arrays preenchidos pela validação.
PROFILES=()
PROGRAMS=()

# =============================================================================
# validate_args — valida presença, formato e consistência de TODAS as flags.
# =============================================================================
validate_args() {
    # --- Obrigatórios em todos os modos (coleta, --summarize, --threadmap) ---
    [[ -n "$ARG_NAME"      ]] || die "Flag --name é obrigatória."
    [[ -n "$ARG_PROFILES"  ]] || die "Flag --profiles é obrigatória."
    [[ -n "$ARG_PROGRAMS"  ]] || die "Flag --programs é obrigatória."

    # --- --name: sem barras nem espaços (é nome de pasta, não caminho) ---
    if [[ "$ARG_NAME" == *"/"* || "$ARG_NAME" =~ [[:space:]] ]]; then
        die "Valor de --name inválido: '$ARG_NAME' (sem barras ou espaços)."
    fi

    # --- Modos são mutuamente exclusivos ---
    if [[ "$ARG_SUMMARIZE" -eq 1 && "$ARG_THREADMAP" -eq 1 ]]; then
        die "--summarize e --threadmap são mutuamente exclusivos."
    fi

    # --- Validações que dependem do modo ---
    # Coleta  : --scenarios, --runs e --stress obrigatórias.
    # Threadmap: --scenarios e --runs obrigatórias; --stress não se aplica
    #            (esta etapa não tem protocolo térmico — quer-se o processador
    #            reagindo à carga real, não a um estado preparado).
    # Summarize: nenhuma das três.
    if [[ "$ARG_SUMMARIZE" -eq 1 ]]; then
        if [[ -n "$ARG_SCENARIOS" || -n "$ARG_RUNS" || -n "$ARG_STRESS" ]]; then
            log_warn "Modo --summarize: --scenarios/--runs/--stress são ignoradas."
        fi
    else
        [[ -n "$ARG_SCENARIOS" ]] || die "Flag --scenarios é obrigatória."
        [[ -n "$ARG_RUNS"      ]] || die "Flag --runs é obrigatória."

        # --runs: inteiro > 0
        if ! [[ "$ARG_RUNS" =~ ^[0-9]+$ ]] || [[ "$ARG_RUNS" -le 0 ]]; then
            die "Valor de --runs inválido: '$ARG_RUNS' (esperado inteiro > 0)."
        fi

        if [[ "$ARG_THREADMAP" -eq 1 ]]; then
            # --stress é aceita e ignorada. O aviso NÃO sai aqui: esta função
            # roda antes do 'clear' e do início da captura de log, então a
            # mensagem seria apagada da tela e ficaria de fora do threadmap.log.
            # Quem avisa é run_threadmap_flow, já dentro do log.
            :
        else
            [[ -n "$ARG_STRESS" ]] || die "Flag --stress é obrigatória."
            # --stress: inteiro >= 0
            if ! [[ "$ARG_STRESS" =~ ^[0-9]+$ ]]; then
                die "Valor de --stress inválido: '$ARG_STRESS' (esperado inteiro >= 0)."
            fi
        fi

        # --scenarios: arquivo deve existir em config/
        local scen_base; scen_base="$(basename "$ARG_SCENARIOS")"
        SCENARIOS_PATH="${CONFIG_DIR}/${scen_base}"
        if [[ ! -r "$SCENARIOS_PATH" ]]; then
            die "Arquivo de cenários não encontrado em config/: '$scen_base' (procurado em $SCENARIOS_PATH)."
        fi
    fi

    # --- --profiles: tokens válidos, sem duplicatas ---
    local p
    while IFS= read -r p; do
        [[ -z "$p" ]] && continue
        if [[ " $VALID_PROFILES " != *" $p "* ]]; then
            die "Perfil inválido em --profiles: '$p' (válidos: cpu, mem, io)."
        fi
        # duplicata?
        local existing
        for existing in "${PROFILES[@]:-}"; do
            [[ "$existing" == "$p" ]] && die "Perfil duplicado em --profiles: '$p'."
        done
        PROFILES+=("$p")
    done < <(split_csv "$ARG_PROFILES")
    [[ ${#PROFILES[@]} -gt 0 ]] || die "Nenhum perfil válido em --profiles."

    # --- --programs: tokens válidos, sem duplicatas ---
    local prog
    while IFS= read -r prog; do
        [[ -z "$prog" ]] && continue
        if [[ -z "${PROGRAM_PROFILE[$prog]:-}" ]]; then
            die "Programa desconhecido em --programs: '$prog' (válidos: md, mandel, lu, spmv, jacobi, bfs, merge, huffman, grep)."
        fi
        local existing
        for existing in "${PROGRAMS[@]:-}"; do
            [[ "$existing" == "$prog" ]] && die "Programa duplicado em --programs: '$prog'."
        done
        PROGRAMS+=("$prog")
    done < <(split_csv "$ARG_PROGRAMS")
    [[ ${#PROGRAMS[@]} -gt 0 ]] || die "Nenhum programa válido em --programs."

    # --- Consistência profiles × programs (ambos os sentidos) ---
    # (1) Todo programa deve pertencer a um perfil presente em --profiles.
    for prog in "${PROGRAMS[@]}"; do
        local prof="${PROGRAM_PROFILE[$prog]}"
        if [[ " ${PROFILES[*]} " != *" $prof "* ]]; then
            die "Inconsistência: programa '$prog' é do perfil '$prof', que não está em --profiles ($ARG_PROFILES)."
        fi
    done
    # (2) Todo perfil declarado deve ter ao menos um programa correspondente.
    for p in "${PROFILES[@]}"; do
        local found=0
        for prog in "${PROGRAMS[@]}"; do
            [[ "${PROGRAM_PROFILE[$prog]}" == "$p" ]] && { found=1; break; }
        done
        [[ $found -eq 1 ]] || die "Inconsistência: perfil '$p' está em --profiles mas nenhum programa de --programs pertence a ele."
    done
}

# =============================================================================
# validate_binaries — confere que o binário de CADA programa selecionado existe
# e é executável, ANTES de aquecer/rodar. Falha-rápido aqui (antes do stress)
# evita desperdiçar o aquecimento se faltar um binário.
# =============================================================================
validate_binaries() {
    section "Validação de binários (applications/)"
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
    if [[ $missing -eq 1 ]]; then
        separator
        die "Um ou mais binários ausentes. Compile-os em applications/ antes de rodar."
    fi
    separator
}

# =============================================================================
# create_output_tree — cria outputs/<name>/ e as pastas de perfil necessárias.
# Recusa-se a usar uma pasta que já existe, para nunca misturar nem
# sobrescrever os dados de uma sessão anterior (não há opção para forçar).
# =============================================================================
BENCH_ROOT=""
create_output_tree() {
    BENCH_ROOT="${OUTPUTS_ROOT}/${ARG_NAME}"
    if [[ -e "$BENCH_ROOT" ]]; then
        die "A pasta de benchmark já existe: $BENCH_ROOT (escolha outro --name ou remova a pasta)."
    fi
    mkdir -p "$BENCH_ROOT" || die "Não foi possível criar $BENCH_ROOT."

    # Cria a pasta de cada perfil que será usado.
    local p
    for p in "${PROFILES[@]}"; do
        mkdir -p "${BENCH_ROOT}/${PROFILE_DIR[$p]}" \
            || die "Não foi possível criar ${BENCH_ROOT}/${PROFILE_DIR[$p]}."
    done
    log_ok "Estrutura criada em: $BENCH_ROOT"
}

# =============================================================================
# run_program <token> — executa o script de um programa como subprocesso isolado.
# Cria a pasta results_<token>/ e injeta a config por env var.
# Retorna 0 em sucesso; >0 em falha (quem chama registra e segue para o próximo).
# =============================================================================
run_program() {
    local prog="$1"
    local prof="${PROGRAM_PROFILE[$prog]}"
    local script="${PROGRAMS_DIR}/${PROGRAM_SCRIPT[$prog]}"
    local results_dir="${BENCH_ROOT}/${PROFILE_DIR[$prof]}/results_${prog}"
    local bin="${APPLICATIONS_DIR}/${PROGRAM_BIN[$prog]}"

    section "Programa: ${PROGRAM_LABEL[$prog]} ($prog) — perfil $prof"

    # Se o script do programa não existir em programs/, mostra o erro, pula
    # este programa e segue para o próximo.
    if [[ ! -r "$script" ]]; then
        log_error "Script executor não encontrado: programs/${PROGRAM_SCRIPT[$prog]}"
        log_warn  "Pulando '$prog' e seguindo para o próximo programa."
        return 1
    fi

    mkdir -p "$results_dir" || { log_error "Falha ao criar $results_dir."; return 1; }
    log_info "Saída em: $results_dir"

    # Processo separado: o script do programa roda em um novo bash e carrega
    # as próprias bibliotecas de lib/; assim, uma falha nele não derruba a
    # sessão. A configuração é passada por variáveis de ambiente (os scripts
    # de programs/ esperam exatamente estes nomes):
    #   OUTPUT_DIR     -> onde gravar os CSVs
    #   N_RUNS         -> execuções por cenário
    #   SCENARIOS_FILE -> arquivo de cenários (absoluto)
    #   MD_BIN/...     -> caminho do binário validado (absoluto)
    #   CAPABILITIES_FILE -> capabilities recém-gerado
    local bin_envvar
    bin_envvar="$(program_bin_envvar "$prog")"

    if OUTPUT_DIR="$results_dir" \
       N_RUNS="$ARG_RUNS" \
       SCENARIOS_FILE="$SCENARIOS_PATH" \
       CAPABILITIES_FILE="${LIB_DIR}/capabilities.sh" \
       env "${bin_envvar}=${bin}" \
           bash "$script"; then
        log_ok "Programa '$prog' concluído."
        return 0
    else
        local rc=$?
        log_error "Programa '$prog' falhou (exit $rc)."
        log_warn  "Pulando '$prog' e seguindo para o próximo programa."
        return "$rc"
    fi
}

# =============================================================================
# program_bin_envvar <token> — nome da env var de binário esperada por cada
# script de programs/ (ex.: cpu_md.sh espera MD_BIN).
# =============================================================================
program_bin_envvar() {
    case "$1" in
        md)      echo "MD_BIN" ;;
        mandel)  echo "MANDEL_BIN" ;;
        lu)      echo "LU_BIN" ;;
        spmv)    echo "SPMV_BIN" ;;
        jacobi)  echo "JACOBI_BIN" ;;
        bfs)     echo "BFS_BIN" ;;
        merge)   echo "MERGE_BIN" ;;
        huffman) echo "HUFFMAN_BIN" ;;
        grep)    echo "GREP_BIN" ;;
        *)       echo "PROG_BIN" ;;
    esac
}

# =============================================================================
# print_run_config — resumo da execução solicitada (antes de criar a árvore).
# =============================================================================
print_run_config() {
    section "Configuração da sessão de benchmark"
    echo "  Nome (raiz)     : $ARG_NAME"
    echo "  Perfis          : ${PROFILES[*]}"
    echo "  Programas       : ${PROGRAMS[*]}"
    echo "  Cenários        : $(basename "$SCENARIOS_PATH")  ($SCENARIOS_PATH)"
    echo "  Runs por cenário: $ARG_RUNS"
    echo "  Stress (warmup) : ${ARG_STRESS}s"
    separator
}

# =============================================================================
# print_run_config_paths — mostra os caminhos de saída (após criar a árvore).
# =============================================================================
print_run_config_paths() {
    local p
    log_info "Raiz do benchmark: $BENCH_ROOT"
    for p in "${PROFILES[@]}"; do
        log_info "  Perfil $p -> ${BENCH_ROOT}/${PROFILE_DIR[$p]}/"
    done
    separator
}

# =============================================================================
# run_summarize_flow — modo pós-processamento.
# Não coleta nada: os parâmetros já foram validados em validate_args; aqui só
# chama o summarize.sh, que por sua vez chama o Python. Quem cria as pastas
# summarize_<prog>/ e grava os CSVs é o summarize/summarize.py.
# =============================================================================
run_summarize_flow() {
    clear
    separator
    echo -e "${BLU}        Benchmark Orchestrator — modo --summarize${NC}"
    echo -e "${BLU}        $(date)${NC}"
    separator

    section "Pós-processamento (summarize)"
    echo "  Nome (sessão) : $ARG_NAME"
    echo "  Perfis        : ${PROFILES[*]}"
    echo "  Programas     : ${PROGRAMS[*]}"
    separator

    local summ="${SCRIPT_DIR}/summarize.sh"
    [[ -r "$summ" ]] || die "summarize.sh não encontrado em $summ."

    if bash "$summ" --name "$ARG_NAME" \
                    --profiles "$ARG_PROFILES" \
                    --programs "$ARG_PROGRAMS"; then
        section "Sessão de pós-processamento concluída"
        log_ok "Tabelas geradas para: ${PROGRAMS[*]}"
        return 0
    else
        local rc=$?
        log_error "Pós-processamento retornou erro (exit $rc)."
        return "$rc"
    fi
}

# =============================================================================
# run_threadmap_flow — modo mapeamento thread->núcleo.
#
# Não coleta as métricas das tabelas: registra, a cada segundo, onde cada thread
# estava e o estado térmico/energético daquele instante. Prepara o ambiente
# (dependências + system info) e delega ao threadmap.sh, que tem parser e
# validação próprios — mesmo padrão do --overhead.
#
# Diferente do --overhead, os parâmetros aqui são os MESMOS do modo coleta;
# por isso este modo é desviado só depois de parse_args e validate_args.
# =============================================================================
run_threadmap_flow() {
    clear

    # Captura a saída do modo inteiro, incluindo check_dependencies e
    # show_system_info, que rodam antes do threadmap.sh. Ao ver
    # THREADMAP_LOG_TMP, o threadmap.sh NÃO redireciona de novo (evita duplicar
    # cada linha) e, ao criar a pasta de saída, espelha este arquivo em
    # outputs/<name>/threadmap.log já sem os códigos de cor.
    THREADMAP_LOG_TMP="$(mktemp -t threadmap_log.XXXXXX)" || THREADMAP_LOG_TMP=""
    if [[ -n "$THREADMAP_LOG_TMP" ]]; then
        export THREADMAP_LOG_TMP
        exec > >(tee -a "$THREADMAP_LOG_TMP") 2>&1
    fi

    separator
    echo -e "${BLU}        Benchmark Orchestrator — modo --threadmap${NC}"
    echo -e "${BLU}        $(date)${NC}"
    separator

    # Avisado aqui, e não em validate_args, para que a mensagem sobreviva ao
    # 'clear' acima e entre no threadmap.log.
    if [[ -n "$ARG_STRESS" ]]; then
        log_warn "Modo --threadmap: --stress é ignorada (etapa sem protocolo térmico)."
    fi

    local tmap="${SCRIPT_DIR}/threadmap.sh"
    [[ -r "$tmap" ]] || die "threadmap.sh não encontrado em $tmap."

    # --- check_dependencies: regenera lib/capabilities.sh, que o threadmap lê ---
    section "1/3  Verificando dependências (check_dependencies.sh)"
    if ! bash "${LIB_DIR}/check_dependencies.sh"; then
        die "check_dependencies falhou (dependência crítica ausente). Abortando."
    fi

    section "2/3  Informações do sistema (show_system_info.sh)"
    bash "${LIB_DIR}/show_system_info.sh" || log_warn "show_system_info retornou erro (não crítico)."

    section "3/3  Mapeamento de threads (threadmap.sh)"
    local rc=0
    bash "$tmap" --name "$ARG_NAME" \
                 --profiles "$ARG_PROFILES" \
                 --programs "$ARG_PROGRAMS" \
                 --scenarios "$ARG_SCENARIOS" \
                 --runs "$ARG_RUNS" || rc=$?

    # O threadmap.sh já copiou o log para outputs/<name>/threadmap.log.
    [[ -n "${THREADMAP_LOG_TMP:-}" && -f "$THREADMAP_LOG_TMP" ]] && rm -f "$THREADMAP_LOG_TMP"

    if [[ $rc -ne 0 ]]; then
        log_error "threadmap.sh retornou erro (exit $rc)."
    fi
    return "$rc"
}

# =============================================================================
# run_overhead_flow <args originais...> — modo medição de overhead.
#
# Não coleta métricas e não usa as tabelas de cenário. Prepara o ambiente
# (dependências + system info) e delega a linha de comando INTEIRA ao
# overhead.sh, que tem parser e validação próprios. Repassar tudo evita
# duplicar aqui a validação de --tool/--threads/--governor/--cooldown; o
# overhead.sh aceita e ignora a própria flag --overhead.
# =============================================================================
run_overhead_flow() {
    clear

    # Captura a saída do modo --overhead inteiro, incluindo o check_dependencies
    # e o show_system_info, que rodam antes do overhead.sh. O caminho é passado
    # adiante por OVERHEAD_LOG_TMP: ao vê-lo, o overhead.sh NÃO redireciona de
    # novo (evita duplicar cada linha) e, ao criar a pasta de saída, espelha
    # este arquivo em outputs/<name>/overhead.log já sem os códigos de cor.
    OVERHEAD_LOG_TMP="$(mktemp -t overhead_log.XXXXXX)" || OVERHEAD_LOG_TMP=""
    if [[ -n "$OVERHEAD_LOG_TMP" ]]; then
        export OVERHEAD_LOG_TMP
        exec > >(tee -a "$OVERHEAD_LOG_TMP") 2>&1
    fi

    separator
    echo -e "${BLU}        Benchmark Orchestrator — modo --overhead${NC}"
    echo -e "${BLU}        $(date)${NC}"
    separator

    local ovh="${SCRIPT_DIR}/overhead.sh"
    [[ -r "$ovh" ]] || die "overhead.sh não encontrado em $ovh."

    # --- check_dependencies: regenera lib/capabilities.sh, que o overhead.sh lê ---
    section "1/3  Verificando dependências (check_dependencies.sh)"
    if ! bash "${LIB_DIR}/check_dependencies.sh"; then
        die "check_dependencies falhou (dependência crítica ausente). Abortando."
    fi

    section "2/3  Informações do sistema (show_system_info.sh)"
    bash "${LIB_DIR}/show_system_info.sh" || log_warn "show_system_info retornou erro (não crítico)."

    section "3/3  Medição de overhead (overhead.sh)"
    # O overhead.sh já imprime seu próprio resumo final; aqui só propagamos o
    # resultado, sem repetir o cabeçalho de conclusão.
    local rc=0
    bash "$ovh" "$@" || rc=$?

    # O overhead.sh já copiou o log para outputs/<name>/overhead.log; o
    # temporário não serve mais.
    [[ -n "${OVERHEAD_LOG_TMP:-}" && -f "$OVERHEAD_LOG_TMP" ]] && rm -f "$OVERHEAD_LOG_TMP"

    if [[ $rc -ne 0 ]]; then
        log_error "overhead.sh retornou erro (exit $rc)."
    fi
    return "$rc"
}

# =============================================================================
# MAIN
# =============================================================================
main() {
    # Desvio ANTES de ler os parâmetros: o modo --overhead tem parâmetros
    # próprios (--tool, --threads, --governor, --cooldown) que parse_args
    # recusaria como desconhecidos. Por isso procura --overhead direto na
    # linha de comando.
    local a
    for a in "$@"; do
        if [[ "$a" == "--overhead" ]]; then
            run_overhead_flow "$@"
            exit $?
        fi
    done

    parse_args "$@"
    validate_args        # ETAPA 1: valida tudo antes de mexer em qualquer coisa

    # Desvio de fluxo: pós-processamento não coleta nada.
    if [[ "$ARG_SUMMARIZE" -eq 1 ]]; then
        run_summarize_flow
        exit $?
    fi

    # Desvio de fluxo: mapeamento de threads tem seu próprio runner.
    if [[ "$ARG_THREADMAP" -eq 1 ]]; then
        run_threadmap_flow
        exit $?
    fi

    # ETAPA 2 — o único 'clear' do modo coleta: os scripts chamados depois
    # não limpam a tela, para não apagar as mensagens anteriores.
    clear
    separator
    echo -e "${BLU}        Benchmark Orchestrator — run_benchmark.sh${NC}"
    echo -e "${BLU}        $(date)${NC}"
    separator

    print_run_config

    # --- ETAPA 3: check_dependencies ANTES de criar qualquer pasta ---
    # É uma verificação de ambiente; se falhar (ex: perf ausente), abortamos sem
    # deixar pasta de saída órfã.
    section "1/4  Verificando dependências (check_dependencies.sh)"
    if ! bash "${LIB_DIR}/check_dependencies.sh"; then
        die "check_dependencies falhou (dependência crítica ausente). Abortando."
    fi

    # --- ETAPA 4: informações do sistema ---
    section "2/4  Informações do sistema (show_system_info.sh)"
    bash "${LIB_DIR}/show_system_info.sh" || log_warn "show_system_info retornou erro (não crítico)."

    # --- ETAPA 5: binários (antes do aquecimento, para não desperdiçá-lo) ---
    section "3/4  Validação de binários"
    validate_binaries

    # --- ETAPA 6: só agora cria as pastas de saída (ambiente e binários OK) ---
    create_output_tree
    print_run_config_paths

    # --- ETAPA 7: aquecimento (uma única vez por sessão) ---
    section "4/4  Aquecimento da CPU (stress_cpu.sh)"
    # shellcheck disable=SC1090
    source "${LIB_DIR}/stress_cpu.sh"
    stress_cpu_run "$ARG_STRESS" || log_warn "Aquecimento retornou erro (não crítico)."

    # --- ETAPA 8: executa cada programa, um por vez ---
    section "Execução dos programas"
    local prog total=${#PROGRAMS[@]} idx=0 ok=0 fail=0
    for prog in "${PROGRAMS[@]}"; do
        idx=$((idx + 1))
        log_info "[Programa $idx/$total] $prog"
        if run_program "$prog"; then
            ok=$((ok + 1))
        else
            fail=$((fail + 1))   # já logado em run_program; segue para o próximo
        fi
        separator
    done

    # --- Resumo final ---
    section "Sessão concluída"
    log_ok   "Programas concluídos com sucesso: $ok/$total"
    [[ $fail -gt 0 ]] && log_warn "Programas pulados/falhos: $fail/$total"
    log_ok   "Resultados em: $BENCH_ROOT"
    separator
}

main "$@"
