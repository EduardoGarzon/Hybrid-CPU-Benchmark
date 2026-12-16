#!/usr/bin/env bash
# =============================================================================
# ARQUIVO:  overhead.sh
# FUNÇÃO:   medir o overhead (custo extra de tempo) das ferramentas de coleta
# =============================================================================
#
# O QUE O SCRIPT FAZ
#   Na coleta principal (run_benchmark.sh), cada programa roda com três
#   ferramentas de medição ligadas ao mesmo tempo:
#     - turbostat : lê, a cada 1 s, a frequência, a ocupação e a temperatura
#                   dos núcleos do processador;
#     - powercap  : interface do Linux que informa a energia gasta pelo
#                   processador (lida antes e depois de cada execução);
#     - perf      : conta eventos do processador durante a execução
#                   (instruções, ciclos, acessos e falhas de cache, migrações
#                   de núcleo).
#   Toda ferramenta de medição também usa o processador e pode atrasar o
#   programa medido. Este script mede esse atraso: executa cada programa sem
#   nenhuma ferramenta e depois com cada uma delas, e compara os tempos.
#   O resultado é uma ressalva metodológica da monografia (método na Seção
#   3.10, resultados na Seção 4.1). É executado à parte, fora da coleta.
#
# COMO FUNCIONA (etapas principais, na ordem em que acontecem)
#   1. Lê e confere os parâmetros da linha de comando.
#   2. Confere o ambiente: execução como root, ferramentas pedidas
#      disponíveis, binários dos programas e arquivos de entrada presentes.
#   3. Guarda o governor atual e aplica o pedido. Governor é a política de
#      frequência do Linux: "performance" mantém a frequência alta;
#      "powersave" deixa o processador reduzi-la quando achar adequado.
#   4. Cria a pasta outputs/<name>/, com o CSV de resultados e o log.
#   5. Portão térmico inicial: só começa quando a temperatura do processador
#      está dentro de uma faixa definida pelo usuário (ver PROTOCOLO TÉRMICO).
#   6. Para cada programa e cada número de threads, executa um BLOCO por
#      condição, nesta ordem:
#        limpo      sem nenhuma ferramenta (é a referência)
#        turbostat  só o turbostat ligado
#        powercap   só as leituras do powercap
#        perf       só o perf, com os mesmos eventos da coleta
#        all        as três juntas, como na coleta principal
#      Um bloco = N execuções seguidas do programa + uma linha no CSV com
#      média, mediana, desvio-padrão e CV dos tempos e a variação percentual
#      em relação à condição 'limpo'. A partir do 2º bloco, o portão térmico
#      de teto roda antes de cada bloco.
#   7. No fim (ou se o script for interrompido), restaura o governor original
#      e apaga os arquivos temporários.
#
# -----------------------------------------------------------------------------
# AFINIDADE (em qual núcleo as threads rodam)
# -----------------------------------------------------------------------------
# Sem a flag --nucleos não há afinidade: o escalonador do Linux escolhe o
# núcleo e pode mover a thread entre P-cores e E-cores, que têm desempenho
# bem diferente. Nos testes de desenvolvimento deste script, com --threads 1,
# isso produziu variação de mais de 10% no Jacobi, muito acima do overhead
# que se quer medir.
#
# A flag --nucleos fixa as threads, uma por núcleo (via OMP_PLACES e
# OMP_PROC_BIND=close, a mesma forma usada nos cenários "pinned" da coleta).
# O custo de uma ferramenta não deveria depender do núcleo em que a thread
# roda, então fixar remove uma fonte de variação sem mudar o que se mede.
#
# O turbostat continua monitorando os 24 núcleos, qualquer que seja a
# afinidade: assim o custo medido corresponde ao pior caso da coleta, o
# cenário Linux Scheduler, em que a máquina inteira é monitorada.
#
# -----------------------------------------------------------------------------
# AS DUAS MEDIDAS DE TEMPO
# -----------------------------------------------------------------------------
#   time_externo_s — tempo de relógio medido pelo script imediatamente antes e
#                    depois de chamar o programa (incluindo o perf, quando
#                    ligado). Cobre o processo inteiro. É a mesma grandeza do
#                    wall_time_s da coleta principal, e foi a usada na
#                    monografia.
#   time_interno_s — o tempo que o próprio programa imprime no relatório da
#                    biblioteca OmpSCR, na linha "Timer <nome> <valor>". Cobre
#                    só o trecho cronometrado pelo programa: não inclui o
#                    início do processo, a preparação do OpenMP nem a leitura
#                    da entrada (por exemplo, o arquivo .mtx do SpMV e do BFS).
#
#   overhead_setup = externo - interno
#       Na condição 'limpo' é o tempo do programa fora do trecho cronometrado
#       (principalmente a leitura da entrada). Nas demais condições é isso
#       MAIS o custo fixo de iniciar e encerrar a ferramenta.
#   overhead_pct_interno = custo da ferramenta durante o trecho cronometrado.
#   overhead_pct_externo = custo total, em relação à linha 'limpo'.
#
# Na linha 'limpo' os percentuais ficam N/A (nunca 0.00), a mesma convenção
# do summarize: N/A significa "não se aplica"; zero significa "medi e deu zero".
#
# -----------------------------------------------------------------------------
# PROTOCOLO TÉRMICO
# -----------------------------------------------------------------------------
# A temperatura afeta a frequência do processador e, com ela, o tempo de
# execução. Por isso o script só executa um bloco quando a temperatura está
# controlada. A temperatura de referência é INFORMADA pelo usuário:
#
#     --cooldown <minutos>,<referencia_C>,<margem_C>
#
# Há dois portões (verificações), com critérios diferentes:
#
#   ANTES DO 1º BLOCO — faixa completa [ref - margem, ref + margem].
#       Abaixo da faixa: aquece o processador com carga total (stress).
#       Acima da faixa: espera <minutos> e lê de novo.
#       Com --stress <s>, um aquecimento é feito UMA ÚNICA VEZ antes da
#       primeira leitura; sem ela, o portão aquece sozinho, por
#       THERMAL_STRESS_DEFAULT_S, quando encontra a máquina fria demais.
#
#   ENTRE OS BLOCOS — só o TETO: T <= ref + margem.
#       Acima do teto: espera <minutos> e lê de novo. Nunca aquece.
#       Não há piso porque, entre blocos, a máquina acabou de executar um
#       programa e não está fria. Exigir piso obrigaria a reaquecer entre
#       blocos, uma variação que o protocolo quer evitar.
#
# Os dois portões abortam a sessão após COOLDOWN_MAX_TRIES tentativas sem
# sucesso.
#
# -----------------------------------------------------------------------------
# FIDELIDADE À COLETA PRINCIPAL
# -----------------------------------------------------------------------------
# Cada condição reproduz o que a função run_once dos programs/*.sh faz:
#   esvazia o cache de páginas (só Merge, Huffman e Grep) -> turbostat em
#   segundo plano (--cpu 0-23) -> leitura do powercap ANTES -> perf stat
#   <programa> -> leitura do powercap DEPOIS -> encerra o turbostat
# A condição 'all' é essa sequência completa; as condições individuais ligam
# só a ferramenta em questão.
#
# O cache de páginas é a cópia de arquivos que o Linux guarda na RAM; ele é
# esvaziado (drop_caches) em TODAS as condições, inclusive na 'limpo', porque
# faz parte do protocolo dos programas I/O-bound e não é uma ferramenta de
# coleta. Sem isso, a execução 'limpo' leria da RAM, e não do disco, e o
# overhead sairia negativo. Os valores lidos do powercap e a saída do
# turbostat são descartados: aqui só interessa o custo, em tempo, de tê-los
# ligados.
#
# -----------------------------------------------------------------------------
# PARÂMETROS
# -----------------------------------------------------------------------------
#   --name      nome da pasta de saída, criada em outputs/<name>/ (obrigatório;
#               a pasta não pode existir)
#   --programs  programas, separados por vírgula e sem espaços (obrigatório):
#               md, mandel, lu, spmv, jacobi, bfs, merge, huffman, grep
#   --threads   números de threads: 1, 2, 4 e/ou 8 (obrigatório)
#   --nucleos   núcleos onde fixar as threads, ex.: 7, 0-7, 0-3,8-11
#               (opcional; sem ela, o Linux escolhe). Para N threads usam-se
#               os N primeiros núcleos da lista. No i9-14900K: 0-7 são P-cores
#               e 8-23 são E-cores.
#   --governor  performance ou powersave (obrigatório)
#   --tool      ferramentas a medir: turbostat, powercap, perf (opcional; sem
#               ela, só a condição 'limpo' é medida; 'all' só existe com 2 ou
#               mais ferramentas)
#   --runs      número de execuções por bloco, inteiro > 0 (obrigatório)
#   --stress    segundos de aquecimento antes do 1º portão (opcional; padrão 0)
#   --cooldown  <minutos>,<referencia_C>,<margem_C> (obrigatório), ou 0 para
#               desligar os portões (só em testes rápidos)
#   A descrição completa está na função usage(), mais abaixo
#   (./overhead.sh --help).
#
# -----------------------------------------------------------------------------
# USO (requer root, por causa do drop_caches, do governor e do turbostat)
# -----------------------------------------------------------------------------
#   Direto, a partir da pasta scripts/:
#     sudo ./overhead.sh --name <pasta> --programs <p1,p2,...> --threads <lista> \
#          --governor <gov> --tool <t1,t2,...> --runs <N> --cooldown <m,ref,margem>
#   Ou pelo orquestrador, que repassa as mesmas flags:
#     sudo ./run_benchmark.sh --overhead --name <pasta> --programs ... (mesmas flags)
#
# -----------------------------------------------------------------------------
# SAÍDAS
# -----------------------------------------------------------------------------
#   outputs/<name>/overhead_results.csv — uma linha por programa x threads x
#       condição, com os tempos (média, mediana, desvio-padrão e CV, externo
#       e interno), as temperaturas no início e no fim do bloco e os
#       percentuais de overhead em relação à condição 'limpo'.
#   outputs/<name>/overhead.log — cópia, sem cores, de tudo o que aparece no
#       terminal, atualizada ao fim de cada bloco.
#   A tabela da monografia é gerada a partir do CSV pelo analyze
#   (scripts/analyze, tabela "overhead"), usando a média do tempo externo.
#
# -----------------------------------------------------------------------------
# PARÂMETROS USADOS NO TCC (conferidos nos overhead.log das sessões)
# -----------------------------------------------------------------------------
#   Quatro sessões, uma por classe de programa, todas com:
#     --threads 1 --nucleos 7 --governor performance
#     --tool turbostat,powercap,perf --runs 15 --cooldown 3,44,16
#   (núcleo 7 = P-core; faixa inicial de 28 °C a 60 °C; teto de 60 °C).
#     overhead_cpu : --programs md,mandel,lu
#     overhead_mem : --programs spmv,jacobi,bfs
#     overhead_io  : --programs merge,huffman,grep
#     overhead_md  : --programs md
#   O Molecular Dynamics foi medido de novo, sozinho, na sessão overhead_md
#   (motivo na Seção 3.10). Na análise, vale a medição da overhead_md.
#   Exemplo (sessão dos programas CPU-bound):
#     sudo ./overhead.sh --name overhead_cpu --programs md,mandel,lu \
#          --threads 1 --nucleos 7 --governor performance \
#          --tool turbostat,powercap,perf --runs 15 --cooldown 3,44,16
#
# -----------------------------------------------------------------------------
# DEPENDÊNCIAS
# -----------------------------------------------------------------------------
#   bash 4+ (5+ recomendado), awk, turbostat, perf, stress-ng ou stress, e as
#   bibliotecas do projeto em scripts/lib/ (affinity.sh, governor.sh,
#   stress_cpu.sh, check_dependencies.sh/capabilities.sh). Os binários dos
#   programas precisam estar compilados em applications/ (ver os cabeçalhos
#   dos arquivos .c).
#
# -----------------------------------------------------------------------------
# OBSERVAÇÕES
# -----------------------------------------------------------------------------
#   - Os argumentos de cada programa estão fixos em build_program_argv, mais
#     abaixo, copiados dos programs/*.sh. Se um deles mudar lá, precisa mudar
#     aqui também.
#   - A tabela PROGRAM_LABEL é declarada, mas não é usada por este script.
# =============================================================================

# set -u: interrompe o script se ele usar uma variável que não foi definida
# (evita que um erro de digitação passe despercebido).
set -u

# LC_ALL=C em toda a sessão. Dois motivos: (1) $EPOCHREALTIME usa o separador
# decimal do locale — em pt_BR sairia "1756..,123456" e quebraria o CSV;
# (2) o perf emite números em formato inglês, como já é feito nos programs/*.sh.
export LC_ALL=C

# =============================================================================
# Resolução de diretórios (este script vive em scripts/, ao lado do orquestrador)
# =============================================================================
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB_DIR="${SCRIPT_DIR}/lib"
APPLICATIONS_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)/applications"
OUTPUTS_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)/outputs"

# =============================================================================
# CONSTANTES DO PROTOCOLO
# Ajustáveis aqui; não expostas como flag por ora, para manter a CLI enxuta.
# =============================================================================
COOLDOWN_MAX_TRIES=6        # tentativas do portão térmico antes de abortar
THERMAL_STRESS_DEFAULT_S=180  # aquecimento que o portão dispara quando a
                              # temperatura está ABAIXO da banda (3 min)
TURBOSTAT_INTERVAL=1        # segundos entre amostras (igual à coleta real)
OVERHEAD_CPU_LIST="0-23"    # cpu_list do s01 (linux-scheduler) — só monitoração

# =============================================================================
# LOGGING (mesmas cores e prefixos do run_benchmark.sh)
# =============================================================================
RED='\033[0;31m'; YEL='\033[1;33m'; GRN='\033[0;32m'
BLU='\033[0;34m'; CYN='\033[0;36m'; NC='\033[0m'
log_info()  { echo -e "${BLU}[INFO]${NC}  $*"; }
log_ok()    { echo -e "${GRN}[OK]${NC}    $*"; }
log_warn()  { echo -e "${YEL}[WARN]${NC}  $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $*"; }
separator() { echo "────────────────────────────────────────────────────────────"; }
# step_sep: separador de PASSO, dentro de um bloco. Traço simples para não se
# confundir com o separator() de seção, que delimita blocos e etapas maiores.
step_sep()  { echo "------------------------------------------------------------"; }
section()   { separator; echo -e "${CYN}  $*${NC}"; separator; }

# =============================================================================
# TABELAS DE METADADOS DOS PROGRAMAS
#
# PROGRAM_PROFILE e PROGRAM_BIN são réplicas das tabelas do run_benchmark.sh —
# mesma convenção já adotada pelo summarize.sh. MANTIDAS EM SINCRONIA.
#
# build_program_argv e PROGRAM_TIMER são novos e específicos deste script:
#   build_program_argv — argumentos canônicos, COPIADOS dos defaults dos programs/*.sh.
#                   Se um default mudar lá, tem que mudar aqui, senão o overhead
#                   medido não corresponde à carga que foi coletada.
#   PROGRAM_TIMER — nome do timer no OSCR_report de cada programa. Não é
#                   uniforme: a maioria usa "Total_time", o lu usa "EXE_TIME",
#                   e merge/huffman têm 3 timers, sendo o total chamado "Total".
#   PROGRAM_DROP  — 1 quando o programa exige drop_caches antes de cada run.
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
# Args canônicos — espelham os defaults dos programs/*.sh.
#
# Ficam num ARRAY, não numa string. Motivo concreto: os caminhos das matrizes
# ficam sob APPLICATIONS_DIR, e esse diretório pode conter espaços (numa
# instalação em "~/Área de trabalho/...", por exemplo). Uma string expandida
# sem aspas seria quebrada pelo bash em várias palavras, e o programa receberia
# "/home/user/Área" como nome da matriz, falhando em toda execução. Os
# programs/*.sh escapam disso por usarem caminho relativo; aqui o caminho é
# absoluto, então o array é obrigatório.
#
# Preenche o global PROG_ARGV. Uso:
#   build_program_argv spmv  &&  "$bin" "${PROG_ARGV[@]}"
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

# Nome do timer total no OSCR_report de cada programa.
declare -A PROGRAM_TIMER=(
    [md]="Total_time"   [mandel]="Total_time"  [lu]="EXE_TIME"
    [spmv]="Total_time" [jacobi]="Total_time"  [bfs]="Total_time"
    [merge]="Total"     [huffman]="Total"      [grep]="Total_time"
)
# Programas que exigem drop_caches antes de cada execução.
declare -A PROGRAM_DROP=(
    [md]=0    [mandel]=0   [lu]=0
    [spmv]=0  [jacobi]=0   [bfs]=0
    [merge]=1 [huffman]=1  [grep]=1
)

VALID_TOOLS="turbostat powercap perf"
VALID_THREADS="1 2 4 8"

# =============================================================================
# usage
# =============================================================================
usage() {
    cat <<USAGE
Uso (modo overhead — requer sudo):
  sudo ./overhead.sh --name <nome> --programs <p1,p2,...> --threads <lista> \\
       --governor <gov> --tool <t1,t2,...> --runs <N> --stress <seg> --cooldown <min>

Flags:
  --name       Nome da pasta de saída (em outputs/<nome>/). Obrigatória.
  --programs   Programas (separados por vírgula, SEM espaços). Obrigatória.
               cpu: md, mandel, lu | mem: spmv, jacobi, bfs | io: merge, huffman, grep
  --threads    Configurações de thread (1, 2, 4, 8 — lista separada por vírgula).
               Obrigatória. Cada valor vira uma linha por condição.
  --nucleos    Núcleos onde fixar as threads, no mesmo formato do cpu_list de
               config/scenarios_i9.sh: "0", "0-7", "0,1,2,3", "0-3,8-11".
               OPCIONAL. Sem ela, vale linux-scheduler (sem afinidade), e o
               escalonador pode migrar a thread entre P-cores e E-cores — o que
               em programas memory-bound produz variação de mais de 10 %, bem
               maior que o overhead que se quer medir.
               Com ela, o pinning é 1 thread por núcleo (OMP_PLACES +
               OMP_PROC_BIND=close), mesma convenção dos cenários "pinned".
               A lista precisa ter pelo menos tantos núcleos quanto o maior
               valor de --threads; para cada valor N, usam-se os N primeiros.
               No i9-14900K com HT desabilitado: 0-7 são P-cores, 8-23 E-cores.
  --governor   performance | powersave. Obrigatória.
  --tool       Ferramentas a medir: turbostat, powercap, perf (lista, SEM espaços).
               OPCIONAL: se omitida, só a condição 'limpo' é medida.
  --runs       Inteiro > 0: execuções por condição. Obrigatória.
  --stress     Inteiro >= 0: segundos de aquecimento aplicados UMA ÚNICA VEZ,
               antes do primeiro bloco e antes da primeira verificação de
               temperatura. OPCIONAL (default 0). Use quando souber que a
               máquina está fria e quiser aquecer de saída, em vez de deixar o
               portão inicial descobrir isso pela leitura. Não roda entre blocos.
  --cooldown   Obrigatória. Formato: <minutos>,<referencia_C>,<margem_C>
                 minutos      espera por tentativa quando está quente demais
                 referencia_C temperatura alvo, em graus Celsius
                 margem_C     tolerância aceita para os dois lados
               A banda aceitável é [referencia - margem, referencia + margem].
               Exemplo: --cooldown 5,45,3  ->  banda de 42 a 48 °C, esperas de
               5 minutos. Use --cooldown 0 (valor único) para dispensar o
               portão em testes rápidos — nunca em medição real.

Condições geradas: 'limpo' + uma por ferramenta em --tool + 'all'
(a condição 'all' só existe quando --tool traz 2 ou mais ferramentas).

Exemplo:
  sudo ./overhead.sh --name overhead_programas --programs md,mandel,lu \\
       --threads 1 --governor performance --tool turbostat,powercap,perf \\
       --runs 10 --cooldown 5,45,3

Saída: outputs/<nome>/overhead_results.csv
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
# =============================================================================
ARG_NAME=""
ARG_PROGRAMS=""
ARG_THREADS=""
ARG_NUCLEOS=""
ARG_GOVERNOR=""
ARG_TOOL=""
ARG_RUNS=""
ARG_STRESS=""
ARG_COOLDOWN=""

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --name)
                [[ $# -ge 2 && "${2:0:2}" != "--" ]] || die "Flag --name requer um valor."
                ARG_NAME="$2"; shift 2 ;;
            --programs)
                [[ $# -ge 2 && "${2:0:2}" != "--" ]] || die "Flag --programs requer um valor."
                ARG_PROGRAMS="$2"; shift 2 ;;
            --threads)
                [[ $# -ge 2 && "${2:0:2}" != "--" ]] || die "Flag --threads requer um valor."
                ARG_THREADS="$2"; shift 2 ;;
            --nucleos)
                [[ $# -ge 2 && "${2:0:2}" != "--" ]] || die "Flag --nucleos requer um valor."
                ARG_NUCLEOS="$2"; shift 2 ;;
            --governor)
                [[ $# -ge 2 && "${2:0:2}" != "--" ]] || die "Flag --governor requer um valor."
                ARG_GOVERNOR="$2"; shift 2 ;;
            --tool)
                [[ $# -ge 2 && "${2:0:2}" != "--" ]] || die "Flag --tool requer um valor."
                ARG_TOOL="$2"; shift 2 ;;
            --runs)
                [[ $# -ge 2 && "${2:0:2}" != "--" ]] || die "Flag --runs requer um valor."
                ARG_RUNS="$2"; shift 2 ;;
            --stress)
                [[ $# -ge 2 && "${2:0:2}" != "--" ]] || die "Flag --stress requer um valor."
                ARG_STRESS="$2"; shift 2 ;;
            --cooldown)
                [[ $# -ge 2 && "${2:0:2}" != "--" ]] || die "Flag --cooldown requer um valor."
                ARG_COOLDOWN="$2"; shift 2 ;;
            --overhead)
                # Aceita e ignora: permite repassar a linha de comando do
                # orquestrador sem filtrar a flag de modo.
                shift ;;
            -h|--help)
                usage; exit 0 ;;
            *)
                die "Flag desconhecida: '$1'. (Listas usam vírgula SEM espaços: md,mandel,lu)" ;;
        esac
    done
}

# =============================================================================
# split_csv — idêntico ao do run_benchmark.sh (tokens por linha, sem espaços).
# =============================================================================
split_csv() {
    local IFS=','
    local tok
    for tok in $1; do
        tok="${tok#"${tok%%[![:space:]]*}"}"
        tok="${tok%"${tok##*[![:space:]]}"}"
        [[ -n "$tok" ]] && echo "$tok"
    done
}

PROGRAMS=()
THREADS_LIST=()
NUCLEOS_EXPANDED=()
TOOLS=()
CONDITIONS=()

# =============================================================================
# validate_args
# =============================================================================
validate_args() {
    [[ -n "$ARG_NAME"     ]] || die "Flag --name é obrigatória."
    [[ -n "$ARG_PROGRAMS" ]] || die "Flag --programs é obrigatória."
    [[ -n "$ARG_THREADS"  ]] || die "Flag --threads é obrigatória."
    [[ -n "$ARG_GOVERNOR" ]] || die "Flag --governor é obrigatória."
    [[ -n "$ARG_RUNS"     ]] || die "Flag --runs é obrigatória."
    [[ -n "$ARG_COOLDOWN" ]] || die "Flag --cooldown é obrigatória."
    # --stress é opcional: sem ela, nenhum aquecimento (comportamento recomendado).
    [[ -n "$ARG_STRESS"   ]] || ARG_STRESS=0

    if [[ "$ARG_NAME" == *"/"* || "$ARG_NAME" =~ [[:space:]] ]]; then
        die "Valor de --name inválido: '$ARG_NAME' (sem barras ou espaços)."
    fi
    if ! [[ "$ARG_RUNS" =~ ^[0-9]+$ ]] || [[ "$ARG_RUNS" -le 0 ]]; then
        die "Valor de --runs inválido: '$ARG_RUNS' (esperado inteiro > 0)."
    fi
    if ! [[ "$ARG_STRESS" =~ ^[0-9]+$ ]]; then
        die "Valor de --stress inválido: '$ARG_STRESS' (esperado inteiro >= 0)."
    fi
    # --- --cooldown: <minutos>,<referencia_C>,<margem_C>, ou "0" para desligar ---
    if [[ "$ARG_COOLDOWN" == "0" ]]; then
        COOLDOWN_MIN=0; TEMP_REF=0; TEMP_MARGIN=0; GATE_ENABLED=0
    else
        local cd_fields=()
        local f
        while IFS= read -r f; do
            [[ -n "$f" ]] && cd_fields+=("$f")
        done < <(split_csv "$ARG_COOLDOWN")
        if [[ ${#cd_fields[@]} -ne 3 ]]; then
            die "Valor de --cooldown inválido: '$ARG_COOLDOWN'. Esperado <minutos>,<referencia_C>,<margem_C> (ex: 5,45,3) ou 0 para desligar."
        fi
        for f in "${cd_fields[@]}"; do
            [[ "$f" =~ ^[0-9]+$ ]] \
                || die "Campo não numérico em --cooldown: '$f' (formato: <minutos>,<referencia_C>,<margem_C>)."
        done
        COOLDOWN_MIN="${cd_fields[0]}"
        TEMP_REF="${cd_fields[1]}"
        TEMP_MARGIN="${cd_fields[2]}"
        GATE_ENABLED=1
        [[ "$COOLDOWN_MIN" -gt 0 ]] \
            || die "Minutos em --cooldown deve ser > 0 (use --cooldown 0 para desligar o portão)."
        [[ "$TEMP_REF" -gt 0 ]] \
            || die "Temperatura de referência em --cooldown deve ser > 0."
    fi
    if [[ "$ARG_GOVERNOR" != "performance" && "$ARG_GOVERNOR" != "powersave" ]]; then
        die "Valor de --governor inválido: '$ARG_GOVERNOR' (performance | powersave)."
    fi

    # --- --programs ---
    local prog existing
    while IFS= read -r prog; do
        [[ -z "$prog" ]] && continue
        [[ -n "${PROGRAM_PROFILE[$prog]:-}" ]] \
            || die "Programa desconhecido em --programs: '$prog'."
        for existing in "${PROGRAMS[@]:-}"; do
            [[ "$existing" == "$prog" ]] && die "Programa duplicado em --programs: '$prog'."
        done
        PROGRAMS+=("$prog")
    done < <(split_csv "$ARG_PROGRAMS")
    [[ ${#PROGRAMS[@]} -gt 0 ]] || die "Nenhum programa válido em --programs."

    # --- --threads ---
    local t
    while IFS= read -r t; do
        [[ -z "$t" ]] && continue
        if [[ " $VALID_THREADS " != *" $t "* ]]; then
            die "Valor inválido em --threads: '$t' (válidos: 1, 2, 4, 8)."
        fi
        for existing in "${THREADS_LIST[@]:-}"; do
            [[ "$existing" == "$t" ]] && die "Valor duplicado em --threads: '$t'."
        done
        THREADS_LIST+=("$t")
    done < <(split_csv "$ARG_THREADS")
    [[ ${#THREADS_LIST[@]} -gt 0 ]] || die "Nenhum valor válido em --threads."

    # --- --nucleos (opcional) ---
    # Expande a lista, valida os índices contra o nº de CPUs da máquina e
    # confere a coerência com --threads. A expansão usa a mesma rotina do
    # lib/affinity.sh, então "0-3,8-11" é interpretado exatamente como nos
    # cenários da coleta.
    if [[ -n "$ARG_NUCLEOS" ]]; then
        if [[ ! "$ARG_NUCLEOS" =~ ^[0-9]+([,-][0-9]+)*$ ]]; then
            die "Formato inválido em --nucleos: '$ARG_NUCLEOS' (esperado algo como 0, 0-7, 0,1,2 ou 0-3,8-11)."
        fi
        NUCLEOS_EXPANDED=($(_affinity_expand_cores "$ARG_NUCLEOS")) \
            || die "Não foi possível expandir --nucleos: '$ARG_NUCLEOS'."
        [[ ${#NUCLEOS_EXPANDED[@]} -gt 0 ]] \
            || die "Nenhum núcleo válido em --nucleos: '$ARG_NUCLEOS'."

        local ncpus; ncpus=$(nproc)
        local c seen=""
        for c in "${NUCLEOS_EXPANDED[@]}"; do
            [[ "$c" -lt "$ncpus" ]] \
                || die "Núcleo fora do intervalo em --nucleos: '$c' (a máquina tem $ncpus CPUs: 0 a $(( ncpus - 1 )))."
            [[ " $seen " == *" $c "* ]] \
                && die "Núcleo repetido em --nucleos: '$c'."
            seen="$seen $c"
        done

        # Coerência com --threads: precisa haver núcleo para cada thread.
        local t max_t=0
        for t in "${THREADS_LIST[@]}"; do
            [[ "$t" -gt "$max_t" ]] && max_t="$t"
        done
        if [[ ${#NUCLEOS_EXPANDED[@]} -lt $max_t ]]; then
            die "--nucleos tem ${#NUCLEOS_EXPANDED[@]} núcleo(s), mas --threads pede até ${max_t}. O pinning é 1 thread por núcleo."
        fi
    fi

    # --- --tool (opcional) ---
    if [[ -n "$ARG_TOOL" ]]; then
        local tool
        while IFS= read -r tool; do
            [[ -z "$tool" ]] && continue
            if [[ " $VALID_TOOLS " != *" $tool "* ]]; then
                die "Ferramenta inválida em --tool: '$tool' (válidas: turbostat, powercap, perf)."
            fi
            for existing in "${TOOLS[@]:-}"; do
                [[ "$existing" == "$tool" ]] && die "Ferramenta duplicada em --tool: '$tool'."
            done
            TOOLS+=("$tool")
        done < <(split_csv "$ARG_TOOL")
    fi

    # --- Monta a lista de condições ---
    # Ordem canônica fixa (turbostat, powercap, perf), independente da ordem em
    # que o usuário escreveu --tool: o CSV sai sempre na mesma sequência.
    CONDITIONS=("limpo")
    local canon
    for canon in turbostat powercap perf; do
        for existing in "${TOOLS[@]:-}"; do
            [[ "$existing" == "$canon" ]] && CONDITIONS+=("$canon")
        done
    done
    # 'all' só faz sentido com 2+ ferramentas (com 1 seria idêntica a ela).
    if [[ ${#TOOLS[@]} -ge 2 ]]; then
        CONDITIONS+=("all")
    fi
}

# =============================================================================
# check_environment — root, capabilities, binários, ferramentas pedidas.
# =============================================================================
check_environment() {
    section "Verificação de ambiente"

    # --- root ---
    # Necessário para drop_caches (io_*), governor e turbostat.
    if [[ "$(id -u)" -ne 0 ]]; then
        die "Este modo requer root (drop_caches, governor, turbostat). Use sudo."
    fi
    log_ok "Executando como root."

    # --- capabilities ---
    # Se o orquestrador já rodou check_dependencies, o arquivo existe. Em modo
    # standalone, geramos agora.
    local cap="${LIB_DIR}/capabilities.sh"
    if [[ ! -r "$cap" ]]; then
        log_warn "capabilities.sh não encontrado. Rodando check_dependencies.sh..."
        bash "${LIB_DIR}/check_dependencies.sh" \
            || die "check_dependencies falhou. Abortando."
    fi
    # shellcheck disable=SC1090
    source "$cap" || die "Falha ao carregar $cap."
    log_ok "capabilities.sh carregado."

    # --- ferramentas pedidas em --tool realmente disponíveis ---
    local tool
    for tool in "${TOOLS[@]:-}"; do
        case "$tool" in
            perf)
                [[ "${HAS_PERF:-0}" -eq 1 ]] \
                    || die "--tool inclui 'perf', mas o perf não está disponível." ;;
            turbostat)
                [[ "${TURBOSTAT_SUDO-UNAVAILABLE}" != "UNAVAILABLE" ]] \
                    || die "--tool inclui 'turbostat', mas ele não está disponível." ;;
            powercap)
                [[ -r "${POWERCAP_PKG:-/dev/null}" ]] \
                    || die "--tool inclui 'powercap', mas $POWERCAP_PKG não é legível." ;;
        esac
        log_ok "Ferramenta disponível: $tool"
    done

    # --- governor pedido disponível ---
    if [[ -n "${GOVERNOR_AVAILABLE:-}" && " $GOVERNOR_AVAILABLE " != *" $ARG_GOVERNOR "* ]]; then
        die "Governor '$ARG_GOVERNOR' não disponível. Disponíveis: $GOVERNOR_AVAILABLE"
    fi

    # --- binários e entradas ---
    local prog missing=0
    for prog in "${PROGRAMS[@]}"; do
        build_program_argv "$prog" || die "Sem argumentos definidos para '$prog'."
        local bin="${APPLICATIONS_DIR}/${PROGRAM_BIN[$prog]}"
        if [[ -x "$bin" ]]; then
            log_ok "[$prog] binário: ${PROGRAM_BIN[$prog]}"
        else
            log_error "[$prog] binário ausente ou não executável: ${PROGRAM_BIN[$prog]}"
            missing=1
        fi
        # Primeiro argumento dos programas que leem arquivo de entrada: checa
        # existência aqui para falhar antes do primeiro aquecimento, e não no
        # meio de uma sessão de horas.
        case "$prog" in
            spmv|bfs|merge|huffman|grep)
                local first_arg; first_arg="${PROG_ARGV[0]}"
                if [[ -r "$first_arg" ]]; then
                    log_ok "[$prog] entrada: $first_arg"
                else
                    log_error "[$prog] entrada NÃO encontrada: $first_arg"
                    missing=1
                fi ;;
        esac

        # Diretórios de SAÍDA dos programas de I/O.
        # Os programas em C não criam o diretório do arquivo de saída: se ele
        # não existir, o fopen falha e TODAS as execuções do bloco morrem. Numa
        # sessão de horas isso só apareceria no meio do caminho, com o tempo já
        # gasto. Criamos aqui, antes de qualquer execução, e registramos no log.
        local outdirs=() od
        case "$prog" in
            merge)
                # args: <input> <output> <tmpdir> <chunk_mb>
                outdirs+=("$(dirname "${PROG_ARGV[1]}")")
                outdirs+=("${PROG_ARGV[2]}") ;;
            huffman)
                # args: <input> <output> <niter>
                outdirs+=("$(dirname "${PROG_ARGV[1]}")") ;;
        esac
        for od in "${outdirs[@]:-}"; do
            [[ -z "$od" ]] && continue
            if [[ -d "$od" ]]; then
                if [[ -w "$od" ]]; then
                    log_ok "[$prog] diretório de saída: $od"
                else
                    log_error "[$prog] diretório de saída SEM permissão de escrita: $od"
                    missing=1
                fi
            elif mkdir -p "$od" 2>/dev/null; then
                log_warn "[$prog] diretório de saída não existia e foi criado: $od"
            else
                log_error "[$prog] não foi possível criar o diretório de saída: $od"
                missing=1
            fi
        done
    done
    [[ $missing -eq 0 ]] || die "Binário ou arquivo de entrada ausente. Abortando."

    separator
}

# =============================================================================
# Helpers de coleta — cópias fiéis dos programs/*.sh, para que o custo medido
# seja o mesmo custo que a coleta real paga.
# =============================================================================
read_powercap() {
    local file="$1"
    [[ -r "$file" ]] && cat "$file" 2>/dev/null || echo "N/A"
}

start_turbostat() {
    # Assinatura: start_turbostat <outfile>. cpu_list é fixo (linux-scheduler).
    local outfile="$1"
    [[ "${TURBOSTAT_SUDO-UNAVAILABLE}" == "UNAVAILABLE" ]] && { echo ""; return; }
    local show_cols="Core,CPU,Bzy_MHz,Busy%"
    [[ "${TURBOSTAT_HAS_TEMP:-0}"    -eq 1 ]] && show_cols="${show_cols},PkgTmp"
    [[ "${TURBOSTAT_HAS_CORETMP:-0}" -eq 1 ]] && show_cols="${show_cols},CoreTmp"
    LC_ALL=C $TURBOSTAT_SUDO turbostat \
        --quiet --show "$show_cols" \
        --cpu "$OVERHEAD_CPU_LIST" \
        --interval "$TURBOSTAT_INTERVAL" \
        > "$outfile" 2>&1 &
    echo $!
}

# =============================================================================
# TEMPERATURA
#
# A leitura térmica vive em lib/stress_cpu.sh, fonte única do projeto:
#   temp_detect_source()  — escolhe a zona (x86_pkg_temp > coretemp > máximo)
#   read_temp_sys()       — temperatura corrente em °C, ou "N/A"
#   read_temp_reference() — mediana de 5 amostras, para a referência ociosa
#   TEMP_ZONE_LABEL       — rótulo da fonte em uso, para o log
# Nada é redefinido aqui: manter uma segunda implementação neste arquivo faria
# o overhead e o restante do benchmark medirem temperatura de formas diferentes.
# =============================================================================

# =============================================================================
# now_seconds — instante atual com precisão de microssegundo.
# Usa $EPOCHREALTIME (bash 5+, sem fork). Cai para 'date' se indisponível —
# o fork do date custa ~1 ms, desprezível frente a execuções de 100 s, mas o
# EPOCHREALTIME é preferível por não perturbar nada.
# =============================================================================
now_seconds() {
    if [[ -n "${EPOCHREALTIME:-}" ]]; then
        echo "$EPOCHREALTIME"
    else
        date +%s.%N
    fi
}

# =============================================================================
# parse_internal_time <arquivo_stdout> <nome_do_timer>
# Extrai o tempo interno da linha "Timer <nome> <valor>" emitida pelo
# OSCR_report. Ecoa o valor ou "N/A" se a linha não existir.
# =============================================================================
parse_internal_time() {
    local file="$1" timer="$2"
    [[ -r "$file" ]] || { echo "N/A"; return; }
    awk -v want="$timer" '
        $1 == "Timer" && $2 == want { val = $3 }
        END { if (val == "") print "N/A"; else printf "%.6f", val }
    ' "$file"
}

# =============================================================================
# AFINIDADE
#
# Sem --nucleos: linux-scheduler, nenhuma variável de ambiente de afinidade.
# Com --nucleos: pinning de 1 thread por núcleo, via OMP_PLACES e
# OMP_PROC_BIND=close — a mesma convenção dos cenários "*-pinned" da coleta,
# montada pelo build_affinity() do lib/affinity.sh.
#
# Para um valor N de --threads usam-se os N PRIMEIROS núcleos da lista. Assim
# uma única flag serve a --threads 1,2,4,8: com --nucleos 0-7, o modo serial
# roda no núcleo 0, o de 2 threads em 0 e 1, e assim por diante.
# =============================================================================
CURRENT_CPU_LIST=""     # sublista efetiva do bloco atual (ou "" = sem afinidade)

# nucleos_for_threads <threads> — ecoa a sublista de núcleos, ou "" se não há
# --nucleos (linux-scheduler).
nucleos_for_threads() {
    local threads="$1"
    [[ ${#NUCLEOS_EXPANDED[@]} -eq 0 ]] && { echo ""; return; }
    local i out=""
    for (( i = 0; i < threads; i++ )); do
        out="${out},${NUCLEOS_EXPANDED[$i]}"
    done
    echo "${out#,}"
}

# apply_affinity <threads> — prepara AFF_OMP_PLACES / AFF_OMP_PROC_BIND para o
# bloco atual e preenche CURRENT_CPU_LIST. Retorna 1 em caso de erro.
apply_affinity() {
    local threads="$1"
    AFF_TASKSET_PREFIX=""; AFF_OMP_PLACES=""; AFF_OMP_PROC_BIND=""
    CURRENT_CPU_LIST="$(nucleos_for_threads "$threads")"

    [[ -z "$CURRENT_CPU_LIST" ]] && return 0   # linux-scheduler

    # Os dois nomes "pinned" produzem exatamente o mesmo resultado no
    # build_affinity; escolhemos pelo tipo de núcleo só para o erro sair legível.
    local name="p-core pinned" c
    for c in ${CURRENT_CPU_LIST//,/ }; do
        [[ "$c" -ge 8 ]] && name="e-core pinned"
    done
    build_affinity "$name" "$threads" "$CURRENT_CPU_LIST" || return 1
    return 0
}

# =============================================================================
# run_once <prog> <threads> <condition>
# Executa o programa UMA vez sob a condição pedida e ecoa "<externo> <interno>".
# Ecoa "N/A N/A" se a execução falhar.
#
# CONTRATO DE SAÍDA: o retorno desta função é capturado por $( ), então o
# ÚNICO conteúdo permitido em stdout é a linha "<externo> <interno>". Todo log
# emitido aqui dentro vai obrigatoriamente para stderr (>&2) — sem isso, o
# texto do log entra no valor e contamina as médias.
# =============================================================================
run_once() {
    local prog="$1" threads="$2" cond="$3"

    local bin="${APPLICATIONS_DIR}/${PROGRAM_BIN[$prog]}"
    build_program_argv "$prog" \
        || { log_error "Sem argumentos para '$prog'." >&2; echo "N/A N/A"; return 1; }
    local timer="${PROGRAM_TIMER[$prog]}"

    # Quais ferramentas ficam ligadas nesta condição.
    local use_ts=0 use_pc=0 use_perf=0
    case "$cond" in
        limpo)     ;;
        turbostat) use_ts=1 ;;
        powercap)  use_pc=1 ;;
        perf)      use_perf=1 ;;
        all)       use_ts=1; use_pc=1; use_perf=1 ;;
    esac

    local out_file="${TMP_DIR}/stdout_${prog}_${cond}.txt"
    local err_file="${TMP_DIR}/stderr_${prog}_${cond}.txt"
    local ts_out="${TMP_DIR}/turbostat_${prog}_${cond}.txt"

    # --- drop_caches (todas as condições, só nos programas de I/O) ---
    if [[ "${PROGRAM_DROP[$prog]}" -eq 1 ]]; then
        sync
        if ! echo 3 > /proc/sys/vm/drop_caches 2>/dev/null; then
            log_warn "drop_caches falhou (precisa root). Cache pode contaminar o I/O." >&2
        fi
    fi

    # --- turbostat em background ---
    local ts_pid=""
    [[ $use_ts -eq 1 ]] && ts_pid=$(start_turbostat "$ts_out")

    # --- powercap ANTES (valores descartados; só o custo da leitura importa) ---
    local e_pkg_before e_cores_before
    if [[ $use_pc -eq 1 ]]; then
        e_pkg_before=$(read_powercap "$POWERCAP_PKG")
        e_cores_before=$(read_powercap "$POWERCAP_CORES")
    fi

    # --- Execução cronometrada ---
    # O relógio é lido logo antes (t0) e logo depois (t1) da chamada do
    # programa; a diferença é o time_externo_s.
    # Afinidade: com --nucleos, OMP_PLACES/OMP_PROC_BIND fixam as threads nos
    # núcleos do bloco (preparados por apply_affinity). Sem --nucleos, as duas
    # variáveis ficam vazias, o que para o OpenMP é o mesmo que não existirem:
    # o Linux escolhe os núcleos (cenário Linux Scheduler).
    # A saída normal do programa vai para arquivo (dela sai a linha do
    # OSCR_report, com o tempo interno); a saída de erros, que inclui o
    # relatório do perf, vai para outro arquivo e não é usada. Mandar essa
    # saída para arquivo é seguro aqui porque o perf não mede eventos de
    # energia (RAPL): a ressalva dos programs/*.sh, de que isso quebra a
    # leitura de energia no perf 6.17, só vale para os eventos power/energy-*.
    local rc t0 t1
    t0=$(now_seconds)
    if [[ $use_perf -eq 1 ]]; then
        OMP_NUM_THREADS="$threads" \
            OMP_PLACES="${AFF_OMP_PLACES}" \
            OMP_PROC_BIND="${AFF_OMP_PROC_BIND}" \
            perf stat \
            -e instructions,cycles,cache-references,cache-misses,cpu-migrations \
            "$bin" "${PROG_ARGV[@]}" \
            > "$out_file" 2> "$err_file"
        rc=$?
    else
        OMP_NUM_THREADS="$threads" \
            OMP_PLACES="${AFF_OMP_PLACES}" \
            OMP_PROC_BIND="${AFF_OMP_PROC_BIND}" \
            "$bin" "${PROG_ARGV[@]}" \
            > "$out_file" 2> "$err_file"
        rc=$?
    fi
    t1=$(now_seconds)

    # --- powercap DEPOIS ---
    if [[ $use_pc -eq 1 ]]; then
        read_powercap "$POWERCAP_PKG"   > /dev/null
        read_powercap "$POWERCAP_CORES" > /dev/null
    fi

    # --- para o turbostat ---
    if [[ -n "$ts_pid" ]]; then
        sleep 0.3; kill "$ts_pid" 2>/dev/null; wait "$ts_pid" 2>/dev/null
    fi

    if [[ $rc -ne 0 ]]; then
        log_warn "Execução retornou código $rc (descartada)." >&2
        echo "N/A N/A"
        return 1
    fi

    local externo interno
    externo=$(awk -v a="$t0" -v b="$t1" 'BEGIN { printf "%.6f", b - a }')
    interno=$(parse_internal_time "$out_file" "$timer")

    if [[ "$interno" == "N/A" ]]; then
        log_warn "Timer '$timer' não encontrado na saída de '$prog' (interno = N/A)." >&2
    fi

    echo "$externo $interno"
    return 0
}

# =============================================================================
# mean_of <lista de valores separados por espaço>
# Média aritmética, ignorando "N/A". Ecoa "N/A" se não sobrar nenhum valor.
# =============================================================================
mean_of() {
    # Acumula em TODOS os registros e imprime uma única vez no END. Sem o END,
    # uma entrada com mais de uma linha geraria vários números concatenados.
    awk '
        { for (i = 1; i <= NF; i++) if ($i != "N/A") { s += $i; n++ } }
        END { if (n == 0) print "N/A"; else printf "%.3f", s / n }
    ' <<< "$*"
}

# =============================================================================
# stdev_of <lista de valores separados por espaço>
# Desvio-padrão AMOSTRAL (ddof=1), ignorando "N/A" — mesma convenção do
# summarize. Ecoa "N/A" com menos de 2 valores válidos: com uma amostra só o
# desvio não existe, e reportar 0.000 sugeriria falsamente ausência de variação.
# =============================================================================
stdev_of() {
    awk '
        { for (i = 1; i <= NF; i++) if ($i != "N/A") { n++; v[n] = $i; s += $i } }
        END {
            if (n < 2) { print "N/A"; exit }
            m = s / n
            for (j = 1; j <= n; j++) d += (v[j] - m) * (v[j] - m)
            printf "%.3f", sqrt(d / (n - 1))
        }
    ' <<< "$*"
}

# =============================================================================
# pct_vs_base <valor> <baseline>
# Variação percentual do valor em relação à linha 'limpo'. Ecoa "N/A" quando
# qualquer um dos dois não existe — nunca 0.00, que significaria "medi e deu
# zero" em vez de "não se aplica".
# =============================================================================
pct_vs_base() {
    local val="$1" base="$2"
    if [[ "$val" == "N/A" || "$base" == "N/A" ]]; then echo "N/A"; return; fi
    awk -v c="$val" -v b="$base" \
        'BEGIN { if (b > 0) printf "%.2f", (c - b) / b * 100; else print "N/A" }'
}

# =============================================================================
# median_of <lista de valores separados por espaço>
# Valor central das amostras válidas (média dos dois centrais quando N é par).
#
# Existe ao lado da média porque a média é sensível a valores extremos: se,
# em 10 execuções, nove ficam próximas e uma é bem mais lenta, a média sobe
# junto com essa execução e a mediana quase não se move. Isso interessa nos
# programas I/O-bound, em que o disco pode produzir execuções isoladas fora
# da curva.
# Na monografia foi usada a MÉDIA, e não a mediana: quando os tempos de um
# programa se dividem em dois grupos próximos, a mediana pode pular de um
# grupo para o outro (Seção 3.10; ver também analyze/tables/t09_overhead.py).
#
# Ecoa "N/A" se não houver nenhum valor válido.
# =============================================================================
median_of() {
    awk '
        { for (i = 1; i <= NF; i++) if ($i != "N/A") v[++n] = $i + 0 }
        END {
            if (n == 0) { print "N/A"; exit }
            # ordenação por inserção: n é pequeno (dezenas), não compensa nada mais elaborado
            for (i = 2; i <= n; i++) {
                x = v[i]; j = i - 1
                while (j > 0 && v[j] > x) { v[j+1] = v[j]; j-- }
                v[j+1] = x
            }
            if (n % 2) printf "%.3f", v[(n+1)/2]
            else       printf "%.3f", (v[n/2] + v[n/2+1]) / 2
        }
    ' <<< "$*"
}

# =============================================================================
# cv_of <media> <desvio>
# Coeficiente de variação: o desvio expresso como porcentagem da média.
#
# Serve para julgar o overhead_pct da mesma linha sem conta nenhuma: os dois
# estão na mesma unidade. Por exemplo (valores ilustrativos), um overhead de
# 0,3 % numa linha cujo CV é 1,2 % está abaixo do ruído do próprio programa e
# não sustenta conclusão.
# =============================================================================
cv_of() {
    local media="$1" desvio="$2"
    if [[ "$media" == "N/A" || "$desvio" == "N/A" ]]; then echo "N/A"; return; fi
    awk -v m="$media" -v d="$desvio" \
        'BEGIN { if (m > 0) printf "%.2f", d / m * 100; else print "N/A" }'
}

# =============================================================================
# PORTÕES TÉRMICOS
#
# São dois, com critérios diferentes:
#
#   thermal_gate_initial  — roda UMA vez, antes do primeiro bloco. Exige a
#       banda completa [ref - margem, ref + margem]. Ter um piso importa aqui:
#       começar a sessão com a máquina fria faria as primeiras execuções pegarem
#       a rampa de subida de frequência.
#
#   thermal_gate_between  — roda antes de cada bloco seguinte. Exige apenas o
#       TETO: T <= ref + margem. Sem piso, porque entre blocos a máquina só pode
#       estar mais quente que o desejado, nunca fria demais: ela acabou de rodar
#       um programa. Exigir piso aqui obrigaria a reaquecer entre blocos, que é
#       justamente o transiente descontrolado que este protocolo elimina.
#
# Ambos abortam a sessão após COOLDOWN_MAX_TRIES tentativas sem sucesso.
# =============================================================================

# -----------------------------------------------------------------------------
# _gate_band — ecoa "low high" da banda configurada.
# -----------------------------------------------------------------------------
_gate_band() {
    echo "$(( TEMP_REF - TEMP_MARGIN )) $(( TEMP_REF + TEMP_MARGIN ))"
}

# -----------------------------------------------------------------------------
# thermal_gate_initial — portão de banda, só antes do primeiro bloco.
# Retorna 0 se liberou, 1 se esgotou as tentativas.
# -----------------------------------------------------------------------------
thermal_gate_initial() {
    if [[ "$GATE_ENABLED" -eq 0 ]]; then
        log_warn "Portão térmico desabilitado (--cooldown 0). A sessão começa no estado atual."
        return 0
    fi

    local band low high
    band=$(_gate_band); low=${band% *}; high=${band#* }

    # --stress, quando informado, é aplicado UMA ÚNICA VEZ e antes de qualquer
    # verificação: é a forma de o usuário dizer "sei que a máquina está fria,
    # aqueça de saída em vez de descobrir isso pela leitura".
    if [[ "$ARG_STRESS" -gt 0 ]]; then
        log_info "Aquecimento inicial de ${ARG_STRESS}s (--stress), uma única vez..."
        stress_cpu_run "$ARG_STRESS" || log_warn "Aquecimento retornou erro (não crítico)."
    fi

    local temp try
    for (( try = 0; try <= COOLDOWN_MAX_TRIES; try++ )); do
        temp=$(read_temp_sys)

        if [[ "$temp" == "N/A" ]]; then
            log_warn "Leitura de temperatura indisponível. Portão inicial liberado sem verificação."
            return 0
        fi

        if [[ "$temp" -ge "$low" && "$temp" -le "$high" ]]; then
            if [[ $try -eq 0 ]]; then
                log_ok "Portão inicial: ${temp}°C dentro da banda [${low}, ${high}]. Liberado."
            else
                log_ok "Portão inicial: ${temp}°C dentro da banda [${low}, ${high}] após ${try} intervenção(ões). Liberado."
            fi
            return 0
        fi

        [[ $try -eq COOLDOWN_MAX_TRIES ]] && break

        if [[ "$temp" -lt "$low" ]]; then
            log_info "Portão inicial: ${temp}°C abaixo da banda [${low}, ${high}]. Aquecendo ${THERMAL_STRESS_DEFAULT_S}s (tentativa $(( try + 1 ))/${COOLDOWN_MAX_TRIES})..."
            stress_cpu_run "$THERMAL_STRESS_DEFAULT_S" \
                || log_warn "Aquecimento retornou erro (não crítico)."
        else
            log_info "Portão inicial: ${temp}°C acima da banda [${low}, ${high}]. Aguardando ${COOLDOWN_MIN} min (tentativa $(( try + 1 ))/${COOLDOWN_MAX_TRIES})..."
            sleep $(( COOLDOWN_MIN * 60 ))
        fi
    done

    log_error "Temperatura não entrou na banda [${low}, ${high}] após ${COOLDOWN_MAX_TRIES} tentativas (última leitura: ${temp}°C)."
    return 1
}

# -----------------------------------------------------------------------------
# thermal_gate_between — portão de teto, antes de cada bloco a partir do 2o.
# Só espera; nunca aquece. Retorna 0 se liberou, 1 se esgotou as tentativas.
# -----------------------------------------------------------------------------
thermal_gate_between() {
    if [[ "$GATE_ENABLED" -eq 0 ]]; then
        return 0
    fi

    local band high
    band=$(_gate_band); high=${band#* }

    local temp try
    for (( try = 0; try <= COOLDOWN_MAX_TRIES; try++ )); do
        temp=$(read_temp_sys)

        if [[ "$temp" == "N/A" ]]; then
            log_warn "Leitura de temperatura indisponível. Portão liberado sem verificação."
            return 0
        fi

        if [[ "$temp" -le "$high" ]]; then
            if [[ $try -eq 0 ]]; then
                log_ok "Portão térmico: ${temp}°C <= ${high}°C. Liberado sem espera."
            else
                log_ok "Portão térmico: ${temp}°C <= ${high}°C após ${try} espera(s). Liberado."
            fi
            return 0
        fi

        [[ $try -eq COOLDOWN_MAX_TRIES ]] && break

        log_info "Portão térmico: ${temp}°C > ${high}°C. Aguardando ${COOLDOWN_MIN} min (tentativa $(( try + 1 ))/${COOLDOWN_MAX_TRIES})..."
        sleep $(( COOLDOWN_MIN * 60 ))
    done

    log_error "Temperatura não caiu para ${high}°C após ${COOLDOWN_MAX_TRIES} tentativas (última leitura: ${temp}°C)."
    return 1
}

# =============================================================================
# run_block <prog> <threads> <condition> <idx> <total>
# Um bloco = aquecimento + N execuções + gravação de UMA linha no CSV.
# Retorna 0 sempre que conseguiu gravar a linha (mesmo com runs descartadas).
# =============================================================================
run_block() {
    local prog="$1" threads="$2" cond="$3" idx="$4" total="$5"

    apply_affinity "$threads" || { log_error "Falha ao montar a afinidade."; return 1; }

    # Cabeçalho do bloco, com índice e identificação. A linha em branco que
    # separa os blocos é impressa pelo portão térmico, que roda logo antes
    # daqui.
    section "Bloco ${idx}/${total} - [$prog | ${threads} thread(s) | $cond] — ${ARG_RUNS} execuções"

    # Sem aquecimento aqui: o estado térmico de entrada é responsabilidade do
    # portão, que já rodou antes desta função. O --stress do usuário roda uma
    # única vez, no início da sessão.
    if [[ -n "$CURRENT_CPU_LIST" ]]; then
        log_info "Afinidade: núcleo(s) ${CURRENT_CPU_LIST} (OMP_PLACES=${AFF_OMP_PLACES}, OMP_PROC_BIND=${AFF_OMP_PROC_BIND})"
    else
        log_info "Afinidade: nenhuma (linux-scheduler)"
    fi
    local temp_inicial; temp_inicial=$(read_temp_sys)
    log_info "Temperatura no início do bloco: ${temp_inicial}°C"
    step_sep

    # --- execuções ---
    local ext_vals="" int_vals="" valid=0
    local r result e i
    for (( r = 1; r <= ARG_RUNS; r++ )); do
        log_info "[$prog|$cond|${threads}t] execução ${r}/${ARG_RUNS}"
        result=$(run_once "$prog" "$threads" "$cond")
        # NR==1: defesa extra. O contrato do run_once é uma linha só em stdout;
        # se algum dia algo escapar para lá, a média não se contamina.
        e=$(awk 'NR==1 {print $1}' <<< "$result")
        i=$(awk 'NR==1 {print $2}' <<< "$result")
        if [[ -n "$e" && "$e" != "N/A" ]]; then
            ext_vals="${ext_vals} ${e}"
            int_vals="${int_vals} ${i}"
            valid=$(( valid + 1 ))
            log_ok "Tempo Externo=${e}s | Tempo Interno=${i}s"
        fi
        step_sep
    done

    local temp_final; temp_final=$(read_temp_sys)
    log_info "Temperatura no fim do bloco: ${temp_final}°C"

    if [[ $valid -eq 0 ]]; then
        log_error "Nenhuma execução válida em [$prog|$cond|${threads}t]. Linha gravada com N/A."
    elif [[ $valid -lt $ARG_RUNS ]]; then
        log_warn "Apenas ${valid}/${ARG_RUNS} execuções válidas. A média usa as válidas."
    fi

    local media_ext media_int desvio_ext desvio_int med_ext med_int cv_ext cv_int
    media_ext=$(mean_of   "$ext_vals")
    media_int=$(mean_of   "$int_vals")
    med_ext=$(median_of   "$ext_vals")
    med_int=$(median_of   "$int_vals")
    desvio_ext=$(stdev_of "$ext_vals")
    desvio_int=$(stdev_of "$int_vals")
    cv_ext=$(cv_of "$media_ext" "$desvio_ext")
    cv_int=$(cv_of "$media_int" "$desvio_int")

    # --- overhead_setup = externo - interno ---
    local setup="N/A"
    if [[ "$media_ext" != "N/A" && "$media_int" != "N/A" ]]; then
        setup=$(awk -v a="$media_ext" -v b="$media_int" 'BEGIN { printf "%.3f", a - b }')
    fi

    # --- percentuais vs. a linha 'limpo' do mesmo programa × threads ---
    # Na própria linha 'limpo' ficam N/A: ela É a referência, não tem overhead
    # a reportar. N/A nunca vira 0.00 (mesma convenção do summarize).
    # Dois pares de percentuais: um sobre as médias (o usado na monografia) e
    # outro sobre as medianas (menos afetado por execuções atípicas, como as
    # que o disco pode causar nos programas I/O-bound). Na monografia, os
    # valores dos programas I/O-bound não são interpretados como overhead
    # (motivo na Seção 4.1).
    local pct_ext="N/A" pct_int="N/A" pctm_ext="N/A" pctm_int="N/A"
    if [[ "$cond" == "limpo" ]]; then
        BASE_EXT="$media_ext";   BASE_INT="$media_int"
        BASE_MED_EXT="$med_ext"; BASE_MED_INT="$med_int"
    else
        pct_ext=$(pct_vs_base  "$media_ext" "$BASE_EXT")
        pct_int=$(pct_vs_base  "$media_int" "$BASE_INT")
        pctm_ext=$(pct_vs_base "$med_ext"   "$BASE_MED_EXT")
        pctm_int=$(pct_vs_base "$med_int"   "$BASE_MED_INT")
    fi

    # --- grava a linha ANTES do cooldown ---
    # Com o portão desligado não existe referência: grava N/A, nunca 0.
    local ref_col="$TEMP_REF"
    [[ "$GATE_ENABLED" -eq 0 ]] && ref_col="N/A"

    local nuc_col="${CURRENT_CPU_LIST:-linux-scheduler}"

    echo "${prog},${cond},${valid},${threads},\"${nuc_col}\",${ARG_GOVERNOR},${ref_col},${temp_inicial},${temp_final},${media_ext},${med_ext},${desvio_ext},${cv_ext},${media_int},${med_int},${desvio_int},${cv_int},${setup},${pct_ext},${pct_int},${pctm_ext},${pctm_int}" \
        >> "$OUTPUT_CSV"

    log_ok "Linha gravada: externo=${media_ext}s (mediana ${med_ext}, dp ${desvio_ext}, CV ${cv_ext}%)"
    log_ok "               interno=${media_int}s (mediana ${med_int}, dp ${desvio_int}, CV ${cv_int}%)"
    log_ok "               setup=${setup}s | pct sobre a média: ext=${pct_ext} int=${pct_int} | sobre a mediana: ext=${pctm_ext} int=${pctm_int}"
    step_sep
    log_mirror
    return 0
}

# =============================================================================
# print_run_config
# =============================================================================
print_run_config() {
    section "Configuração da sessão de overhead"
    echo "  Nome (saída)    : $ARG_NAME"
    echo "  Programas       : ${PROGRAMS[*]}"
    echo "  Threads         : ${THREADS_LIST[*]}"
    echo "  Governor        : $ARG_GOVERNOR"
    echo "  Ferramentas     : ${TOOLS[*]:-<nenhuma>}"
    echo "  Condições       : ${CONDITIONS[*]}"
    echo "  Runs por bloco  : $ARG_RUNS"
    if [[ "$ARG_STRESS" -gt 0 ]]; then
        echo "  Stress inicial  : ${ARG_STRESS}s, uma vez, antes do primeiro portão"
    else
        echo "  Stress inicial  : nenhum (o portão aquece sozinho se precisar)"
    fi
    if [[ "$GATE_ENABLED" -eq 1 ]]; then
        echo "  Portão inicial  : banda [$(( TEMP_REF - TEMP_MARGIN )), $(( TEMP_REF + TEMP_MARGIN ))]°C  (referência ${TEMP_REF} ± ${TEMP_MARGIN})"
        echo "                    Vale só antes do 1o bloco."
        echo "                    Abaixo da banda : aquece ${THERMAL_STRESS_DEFAULT_S}s e reavalia"
        echo "                    Acima da banda  : espera ${COOLDOWN_MIN} min e reavalia"
        echo "  Portão seguinte : T <= $(( TEMP_REF + TEMP_MARGIN ))°C (só o teto, nunca aquece)"
        echo "                    Acima do teto   : espera ${COOLDOWN_MIN} min e reavalia"
        echo "  Tentativas      : até ${COOLDOWN_MAX_TRIES} por portão; esgotadas, aborta a sessão"
    else
        echo "  Portões térmicos: DESABILITADOS (--cooldown 0) — só para teste rápido"
    fi
    echo "  Sensor de temp. : ${TEMP_ZONE_LABEL:-<indeterminado>}"
    if [[ ${#NUCLEOS_EXPANDED[@]} -gt 0 ]]; then
        echo "  Afinidade       : pinning em ${ARG_NUCLEOS} -> núcleos ${NUCLEOS_EXPANDED[*]}"
        echo "                    1 thread por núcleo (OMP_PLACES + OMP_PROC_BIND=close)"
        local t
        for t in "${THREADS_LIST[@]}"; do
            echo "                    ${t} thread(s) -> núcleo(s) $(nucleos_for_threads "$t")"
        done
        local tem_p=0 tem_e=0 c
        for c in "${NUCLEOS_EXPANDED[@]}"; do
            [[ "$c" -le 7 ]] && tem_p=1 || tem_e=1
        done
        if [[ $tem_p -eq 1 && $tem_e -eq 1 ]]; then
            echo "                    ATENÇÃO: a lista mistura P-cores (0-7) e E-cores (8+)."
            echo "                    Threads em núcleos de tipos diferentes têm desempenho"
            echo "                    distinto, o que reintroduz variação entre execuções."
        fi
    else
        echo "  Afinidade       : nenhuma — linux-scheduler (sem --nucleos)"
        echo "                    O escalonador pode migrar entre P-cores e E-cores,"
        echo "                    o que aumenta a variação entre execuções."
    fi
    echo "  cpu_list (turbo): $OVERHEAD_CPU_LIST (apenas monitoração — mantido em"
    echo "                    todos os 24 núcleos para que o custo medido do"
    echo "                    turbostat corresponda ao pior caso da coleta)"
    local total=$(( ${#PROGRAMS[@]} * ${#THREADS_LIST[@]} * ${#CONDITIONS[@]} ))
    echo "  Total de blocos : $total  (${total} linhas no CSV, $(( total * ARG_RUNS )) execuções)"
    separator
    section "O que está sendo medido"
    echo "  Cada execução é cronometrada de duas formas independentes:"
    echo ""
    echo "  time_externo_s  Relógio de parede em volta da invocação do programa,"
    echo "                  incluindo o wrapper (perf stat) quando presente. Cobre"
    echo "                  o processo INTEIRO: startup, init do OpenMP, leitura do"
    echo "                  arquivo de entrada, a computação e a finalização. É a"
    echo "                  grandeza análoga ao wall_time_s das tabelas de coleta."
    echo ""
    echo "  time_interno_s  Tempo que o PRÓPRIO programa imprime, via OSCR_report,"
    echo "                  na linha 'Timer <nome> <valor>'. Cobre só a região"
    echo "                  cronometrada entre OSCR_timer_start e OSCR_timer_stop:"
    echo "                  EXCLUI startup, init do OpenMP e carga da entrada."
    echo ""
    echo "  De cada uma saem quatro colunas, sobre as ${ARG_RUNS} execuções do bloco:"
    echo "    media      soma dividida por N. Sensível a execuções atípicas."
    echo "    mediana    valor central. Um extremo isolado não a desloca — é ela"
    echo "               que representa o comportamento típico quando o disco"
    echo "               produz uma execução muito fora da curva."
    echo "    desvio     espalhamento (amostral, ddof=1) em segundos."
    echo "    cv_pct     o desvio como % da média. Está na mesma unidade do"
    echo "               overhead_pct, então basta comparar os dois: overhead"
    echo "               menor que o CV está abaixo do ruído do programa."
    echo ""
    echo "  Derivadas gravadas no CSV:"
    echo "    overhead_setup        externo - interno. Na condição 'limpo' é o custo"
    echo "                          do programa fora do laço (ex: ler o .mtx do spmv);"
    echo "                          nas demais, isso MAIS o custo fixo de attach da"
    echo "                          ferramenta."
    echo "    overhead_pct_interno  Custo da ferramenta DURANTE a computação."
    echo "    overhead_pct_externo  Custo total (computação + attach)."
    echo "    ..._mediana           Os mesmos dois, calculados sobre as medianas"
    echo "                          em vez das médias: a versão robusta a outliers."
    echo "                          Todos comparados à condição 'limpo' do mesmo"
    echo "                          programa e mesmo nº de threads; na própria linha"
    echo "                          'limpo' ficam N/A, pois ela é a referência."
    separator
}

# =============================================================================
# LOG DA SESSÃO
#
# Grava exatamente o que aparece no terminal. A captura é feita com
#   exec > >(tee -a "$LOG_TMP") 2>&1
# que duplica stdout e stderr: a tela continua igual e uma cópia vai para o
# arquivo. Inclui a saída dos scripts-filho (stress, turbostat, governor),
# porque eles herdam os descritores.
#
# Por que um arquivo temporário e não direto em outputs/: o resumo de
# configuração é impresso ANTES de a pasta de saída existir (ela só é criada
# depois de o governor ser aplicado, para não deixar pasta órfã num aborto).
# Gravamos em /tmp desde a primeira linha e espelhamos em outputs/ assim que a
# pasta existe, repetindo o espelhamento ao fim de cada bloco — assim o arquivo
# final está sempre atualizado, mesmo que a sessão seja interrompida.
#
# NOTA SOBRE OVERHEAD: nada disso acontece durante a janela cronometrada. O
# relógio é lido imediatamente antes e depois da invocação do programa, e nesse
# intervalo o script está bloqueado esperando o filho, sem imprimir nada. Além
# disso, qualquer custo fixo apareceria igualmente nas cinco condições e se
# cancelaria na diferença contra a linha 'limpo'.
# =============================================================================
log_start() {
    if [[ -n "${OVERHEAD_LOG_TMP:-}" ]]; then
        # O orquestrador já redirecionou a saída para este arquivo.
        LOG_TMP="$OVERHEAD_LOG_TMP"
        LOG_OWNED=0
    else
        LOG_TMP="$(mktemp -t overhead_log.XXXXXX)" || return 1
        LOG_OWNED=1
        exec > >(tee -a "$LOG_TMP") 2>&1
    fi
    return 0
}

# log_mirror — espelha o log em outputs/<name>/overhead.log, sem cores.
log_mirror() {
    [[ -z "$LOG_TMP" || -z "$LOG_FINAL" ]] && return 0
    [[ -r "$LOG_TMP" ]] || return 0
    sed 's/\x1b\[[0-9;]*m//g' "$LOG_TMP" > "$LOG_FINAL" 2>/dev/null
}

# =============================================================================
# Limpeza e restauração
# =============================================================================
TMP_DIR=""
cleanup() {
    # A restauração do governor vem PRIMEIRO porque ela imprime — se o
    # espelhamento acontecesse antes, essa linha ficaria de fora do arquivo.
    if declare -F governor_restore_original >/dev/null 2>&1; then
        governor_restore_original
    fi

    # Pequena pausa para o processo do 'tee' escoar o que ainda está em buffer
    # antes de tirarmos a cópia final.
    [[ -n "$LOG_TMP" ]] && sleep 0.3
    log_mirror

    [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]] && rm -rf "$TMP_DIR"
    [[ "$LOG_OWNED" -eq 1 && -n "$LOG_TMP" && -f "$LOG_TMP" ]] && rm -f "$LOG_TMP"
}

# =============================================================================
# MAIN
# =============================================================================
# --- log da sessão ---
# LOG_TMP  : arquivo em /tmp que recebe a saída ao vivo (com cores).
# LOG_FINAL: cópia sem códigos de cor em outputs/<name>/overhead.log.
# LOG_OWNED: 1 quando ESTE script criou o LOG_TMP (execução standalone); 0
#            quando o run_benchmark.sh já redirecionou e nos passou o caminho
#            por OVERHEAD_LOG_TMP — nesse caso NÃO redirecionamos de novo, sob
#            pena de cada linha aparecer duplicada.
LOG_TMP=""
LOG_FINAL=""
LOG_OWNED=0

# Preenchidos por validate_args a partir de --cooldown.
TEMP_REF=0
TEMP_MARGIN=0
COOLDOWN_MIN=0
GATE_ENABLED=0
BASE_EXT="N/A"
BASE_INT="N/A"
BASE_MED_EXT="N/A"
BASE_MED_INT="N/A"
OUTPUT_CSV=""

main() {
    # ETAPA 1 — leitura e conferência dos parâmetros
    parse_args "$@"

    # affinity.sh antes da validação: _affinity_expand_cores é usada para
    # expandir e conferir a lista de --nucleos.
    # shellcheck disable=SC1090
    source "${LIB_DIR}/affinity.sh" || die "Falha ao carregar lib/affinity.sh."

    validate_args

    # Captura da saída desde a PRIMEIRA linha impressa.
    log_start || die "Não foi possível criar o arquivo temporário de log."

    separator
    echo -e "${BLU}        Overhead das ferramentas de coleta — overhead.sh${NC}"
    echo -e "${BLU}        $(date)${NC}"
    separator

    # --- libs ---
    # Carregadas antes do resumo: stress_cpu.sh detecta a zona térmica ao ser
    # carregada e define TEMP_ZONE_LABEL, que o resumo exibe.
    # shellcheck disable=SC1090
    source "${LIB_DIR}/governor.sh"   || die "Falha ao carregar lib/governor.sh."
    # shellcheck disable=SC1090
    source "${LIB_DIR}/stress_cpu.sh" || die "Falha ao carregar lib/stress_cpu.sh."

    # As funções de temperatura ficam em lib/stress_cpu.sh. Se alguma faltar,
    # o script pararia adiante com um erro "unbound variable" difícil de
    # entender; por isso confere aqui e, se faltar, para com uma mensagem
    # clara.
    local fn
    for fn in temp_detect_source read_temp_sys read_temp_reference; do
        declare -F "$fn" >/dev/null 2>&1 \
            || die "lib/stress_cpu.sh desatualizado: falta a função ${fn}(). Copie a versão nova de stress_cpu.sh para ${LIB_DIR}/."
    done

    print_run_config
    # ETAPA 2 — conferência do ambiente (root, ferramentas, binários, entradas)
    check_environment

    TMP_DIR="/tmp/overhead_$$"
    mkdir -p "$TMP_DIR" || die "Não foi possível criar $TMP_DIR."
    # ETAPA 7 (no fim) — 'trap ... EXIT' faz o bash chamar cleanup quando o
    # script termina, mesmo por erro ou Ctrl+C: restaura o governor original
    # e apaga os temporários.
    trap cleanup EXIT

    # --- pasta de saída: só checa a colisão de nome agora ---
    # A criação em si fica para depois do governor, para que um aborto na
    # preparação do ambiente não deixe pasta órfã em outputs/ (mesma filosofia
    # do run_benchmark.sh, que roda check_dependencies antes de criar a árvore).
    local out_dir="${OUTPUTS_ROOT}/${ARG_NAME}"
    if [[ -e "$out_dir" ]]; then
        die "A pasta já existe: $out_dir (escolha outro --name ou remova a pasta)."
    fi

    # ETAPA 3 — governor: salva o original e aplica o pedido
    section "Governor"
    governor_save_original
    governor_ensure "$ARG_GOVERNOR" || die "Falha ao aplicar governor '$ARG_GOVERNOR'."

    separator

    # ETAPA 4 — agora sim, a pasta de saída e o cabeçalho do CSV
    section "Saída gerada"
    mkdir -p "$out_dir" || die "Não foi possível criar $out_dir."
    OUTPUT_CSV="${out_dir}/overhead_results.csv"
    echo "program,condition,runs,threads,nucleos,governor,temp_ref_c,temp_inicial,temp_final,time_externo_s,mediana_externo_s,desvio_externo_s,cv_externo_pct,time_interno_s,mediana_interno_s,desvio_interno_s,cv_interno_pct,overhead_setup,overhead_pct_externo,overhead_pct_interno,overhead_pct_externo_mediana,overhead_pct_interno_mediana" \
        > "$OUTPUT_CSV"
    log_ok "CSV criado: $OUTPUT_CSV"

    LOG_FINAL="${out_dir}/overhead.log"
    log_mirror
    log_ok "Log da sessão: $LOG_FINAL"
    log_info "Atualizado ao fim de cada bloco. Para acompanhar: tail -f '$LOG_FINAL'"
    separator

    # ETAPA 5 — estado térmico inicial (portão de faixa)
    section "Referência térmica"
    log_info "Sensor: ${TEMP_ZONE_LABEL:-<indeterminado>}"
    if [[ "$GATE_ENABLED" -eq 1 ]]; then
        log_info "Banda do portão inicial: [$(( TEMP_REF - TEMP_MARGIN )), $(( TEMP_REF + TEMP_MARGIN ))]°C (referência ${TEMP_REF} ± ${TEMP_MARGIN}, informada em --cooldown)"
        log_info "Teto dos portões seguintes: $(( TEMP_REF + TEMP_MARGIN ))°C"
    else
        log_warn "Portão térmico desabilitado (--cooldown 0)."
    fi

    # A temperatura ociosa medida é apenas INFORMATIVA — quem manda é a
    # referência passada em --cooldown. Serve para o usuário calibrar o valor:
    # rodar uma vez, ler este número, e usá-lo nas sessões seguintes.
    log_info "Amostrando a temperatura atual (5 leituras, 2s de intervalo)..."
    local temp_now; temp_now=$(read_temp_reference)
    log_ok "Temperatura atual da máquina (mediana): ${temp_now}°C"

    # O --stress é aplicado dentro do thermal_gate_initial, junto do resto do
    # protocolo de entrada, para que toda a lógica de partida fique num lugar só.
    # O portão inicial roda AQUI, ainda dentro desta seção: ele é parte do
    # preparo da máquina, não do primeiro bloco.
    if ! thermal_gate_initial; then
        log_error "ABORTANDO a sessão: a máquina não atingiu o estado térmico exigido."
        exit 2
    fi
    separator

    section "Execuções"

    # ETAPA 6 — laço principal: programa -> threads -> condição.
    # Cada volta interna é um bloco (run_block): N execuções + 1 linha no CSV.
    local total=$(( ${#PROGRAMS[@]} * ${#THREADS_LIST[@]} * ${#CONDITIONS[@]} ))
    local idx=0
    local prog threads cond

    for prog in "${PROGRAMS[@]}"; do
        for threads in "${THREADS_LIST[@]}"; do
            # Baseline é por (programa × threads): reinicia a cada combinação.
            BASE_EXT="N/A"; BASE_INT="N/A"
            BASE_MED_EXT="N/A"; BASE_MED_INT="N/A"
            for cond in "${CONDITIONS[@]}"; do
                idx=$(( idx + 1 ))

                # Portão de teto entre blocos. O primeiro bloco não passa por
                # aqui: o portão inicial (de banda) já rodou na preparação.
                if [[ $idx -gt 1 ]]; then
                    echo ""
                    if ! thermal_gate_between; then
                        log_error "ABORTANDO a sessão por falha de estabilização térmica."
                        log_warn  "Os $(( idx - 1 )) blocos já medidos estão preservados em: $OUTPUT_CSV"
                        exit 2
                    fi
                fi

                run_block "$prog" "$threads" "$cond" "$idx" "$total"
            done
        done
    done

    section "Sessão de overhead concluída"
    log_ok "Blocos medidos: ${idx}/${total}"
    log_ok "Resultado: $OUTPUT_CSV"
    [[ -n "$LOG_FINAL" ]] && log_ok "Log da sessão: $LOG_FINAL"
    separator
}

main "$@"
