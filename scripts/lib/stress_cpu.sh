#!/bin/bash
# =============================================================================
# ARQUIVO:  lib/stress_cpu.sh
# FUNÇÃO:   aquecer a CPU antes das medições e ler a temperatura do processador
# =============================================================================
#
# POR QUE AQUECER
#   O aquecimento põe a CPU em carga total por um tempo fixo, para que as
#   medições comecem com o processador já em regime térmico estável, e não
#   frio (Seção 3.8.2). A temperatura é mostrada antes e
#   depois, para confirmar que o aquecimento aconteceu.
#
# COMO FUNCIONA
#   stress_cpu_run [segundos] roda "stress-ng --cpu <N>" ou "stress --cpu <N>"
#   (N = número de CPUs, ou seja, uma carga por núcleo) pelo tempo pedido.
#   Duração 0 desliga o aquecimento. Roda UMA vez por sessão, antes do
#   primeiro programa, e não a cada programa.
#
# FUNÇÕES
#   stress_cpu_run [segundos]   faz o aquecimento (padrão: STRESS_DURATION)
#   read_temp_sys               temperatura atual da CPU, em °C (ou N/A)
#   read_temp_reference         mediana de 5 leituras espaçadas de 2 s
#   temp_detect_source          escolhe o sensor de temperatura (chamada
#                               automaticamente ao carregar o arquivo)
#
# QUEM USA
#   run_benchmark.sh, para o aquecimento (com o valor de --stress), e
#   overhead.sh, que usa as leituras de temperatura no protocolo térmico.
#
# USO
#   Como biblioteca (o normal):
#     source lib/stress_cpu.sh
#     stress_cpu_run 120
#   Sozinho, para teste (a partir de scripts/):
#     sudo bash lib/stress_cpu.sh            # STRESS_DURATION (padrão 60 s)
#     sudo bash lib/stress_cpu.sh 30         # 30 segundos
#     STRESS_DURATION=120 sudo bash lib/stress_cpu.sh
#   Como biblioteca, reaproveita as funções de mensagem e o STRESS_CMD de quem
#   a carregou; sozinho, define as próprias e procura a ferramenta de stress.
#
# USO NO TCC
#   --stress 120 nas três sessões de coleta; a ferramenta detectada na máquina
#   foi o stress (STRESS_CMD em lib/capabilities.sh).
# =============================================================================

set -u

# -----------------------------------------------------------------------------
# Duração padrão do aquecimento, em segundos: 60. Pode ser trocada pela
# variável de ambiente STRESS_DURATION (ou WARMUP_DURATION, mesmo efeito) ou
# pelo argumento de stress_cpu_run. O run_benchmark.sh sempre passa o valor
# de --stress como argumento.
# -----------------------------------------------------------------------------
: "${STRESS_DURATION:=${WARMUP_DURATION:-60}}"

# -----------------------------------------------------------------------------
# Funções de mensagem — definidas só se ainda não existirem, para não
# substituir as de quem carregou esta biblioteca.
# -----------------------------------------------------------------------------
if ! declare -F log_info >/dev/null 2>&1; then
    RED='\033[0;31m'; YEL='\033[1;33m'; GRN='\033[0;32m'
    BLU='\033[0;34m'; CYN='\033[0;36m'; NC='\033[0m'
    log_info()  { echo -e "${BLU}[INFO]${NC}  $*"; }
    log_ok()    { echo -e "${GRN}[OK]${NC}    $*"; }
    log_warn()  { echo -e "${YEL}[WARN]${NC}  $*"; }
    log_error() { echo -e "${RED}[ERROR]${NC} $*"; }
fi
if ! declare -F separator >/dev/null 2>&1; then
    separator() { echo "────────────────────────────────────────────────────────────"; }
fi
if ! declare -F section >/dev/null 2>&1; then
    section()   { separator; echo -e "${CYN:-}  $*${NC:-}"; separator; }
fi

# =============================================================================
# TEMPERATURA — leitura térmica usada pelo aquecimento e pelo overhead.sh
#
# Por que não usar só o MÁXIMO entre todas as thermal zones do sysfs: elas
# incluem sensores que não são da CPU (NVMe, chipset, acpitz, wifi); se o
# disco estiver mais quente que o processador, a leitura daria a temperatura
# do disco. Por isso a leitura prefere, nesta ordem:
#   1. a zona de tipo 'x86_pkg_temp'  — temperatura do pacote da CPU;
#   2. a zona de tipo 'coretemp*'     — sensor de núcleo;
#   3. o máximo entre todas as zonas  — só como reserva.
#
# As temperaturas gravadas na coleta NÃO vêm daqui: vêm do turbostat. Os 9
# programs/*.sh têm a própria cópia de read_temp_sys (máximo entre todas as
# zonas), usada só quando o turbostat não informa temperatura, o que não
# ocorreu na máquina do TCC. Aqui, a função serve à mensagem do aquecimento e
# ao protocolo térmico do overhead.sh.
# =============================================================================
TEMP_ZONE_FILE=""
TEMP_ZONE_LABEL=""

# -----------------------------------------------------------------------------
# temp_detect_source — escolhe a zona térmica a usar e guarda o caminho em
# TEMP_ZONE_FILE. Chamada automaticamente ao carregar este arquivo.
# -----------------------------------------------------------------------------
temp_detect_source() {
    local type_file zone_type zone_name
    for type_file in /sys/class/thermal/thermal_zone*/type; do
        zone_type=$(cat "$type_file" 2>/dev/null)
        if [[ "$zone_type" == "x86_pkg_temp" ]]; then
            zone_name="$(basename "$(dirname "$type_file")")"
            TEMP_ZONE_FILE="${type_file%/type}/temp"
            TEMP_ZONE_LABEL="x86_pkg_temp — pacote da CPU (${zone_name})"
            return 0
        fi
    done
    for type_file in /sys/class/thermal/thermal_zone*/type; do
        zone_type=$(cat "$type_file" 2>/dev/null)
        if [[ "$zone_type" == coretemp* ]]; then
            zone_name="$(basename "$(dirname "$type_file")")"
            TEMP_ZONE_FILE="${type_file%/type}/temp"
            TEMP_ZONE_LABEL="${zone_type} — sensor de núcleo (${zone_name})"
            return 0
        fi
    done
    TEMP_ZONE_FILE=""
    TEMP_ZONE_LABEL="máximo entre as thermal zones (x86_pkg_temp não encontrada)"
    return 0
}
temp_detect_source

# -----------------------------------------------------------------------------
# read_temp_sys — temperatura atual em °C (inteiro), ou "N/A".
# Definida só se ainda não existir: se quem carregou este arquivo já tem uma
# read_temp_sys própria, a dele continua valendo.
# -----------------------------------------------------------------------------
if ! declare -F read_temp_sys >/dev/null 2>&1; then
    read_temp_sys() {
        # Caminho preferencial: a zona detectada (pacote ou núcleo).
        if [[ -n "$TEMP_ZONE_FILE" && -r "$TEMP_ZONE_FILE" ]]; then
            local raw; raw=$(cat "$TEMP_ZONE_FILE" 2>/dev/null)
            if [[ "$raw" =~ ^[0-9]+$ ]]; then
                echo $(( raw / 1000 )); return
            fi
        fi
        # Reserva: máximo entre todas as zonas (ver o comentário TEMPERATURA).
        local max=0 found=0
        for zone in /sys/class/thermal/thermal_zone*/temp; do
            local raw2; raw2=$(cat "$zone" 2>/dev/null)
            if [[ "$raw2" =~ ^[0-9]+$ ]]; then
                local t=$(( raw2 / 1000 ))
                (( t > max )) && { max=$t; found=1; }
            fi
        done
        [[ $found -eq 1 ]] && echo "$max" || echo "N/A"
    }
fi

# -----------------------------------------------------------------------------
# read_temp_reference — temperatura de referência com a máquina parada.
# Uma leitura única pode pegar um pico passageiro (um script que acabou de
# rodar, o governor recém-trocado). Por isso tira 5 leituras espaçadas de 2 s
# e devolve a MEDIANA, que ignora picos isolados para cima ou para baixo.
# Ecoa "N/A" se nenhuma leitura for válida.
# -----------------------------------------------------------------------------
read_temp_reference() {
    local samples=() i t
    for (( i = 1; i <= 5; i++ )); do
        t=$(read_temp_sys)
        [[ "$t" != "N/A" ]] && samples+=("$t")
        [[ $i -lt 5 ]] && sleep 2
    done
    if [[ ${#samples[@]} -eq 0 ]]; then
        echo "N/A"; return
    fi
    printf '%s\n' "${samples[@]}" | sort -n | awk '{ a[NR] = $1 } END { print a[int((NR + 1) / 2)] }'
}

# -----------------------------------------------------------------------------
# _stress_cpu_resolve_tool — determina qual ferramenta de stress usar.
# Prioridade:
#   1. $STRESS_CMD de quem carregou o arquivo (vem do capabilities.sh).
#   2. stress-ng se disponível no PATH.
#   3. stress se disponível no PATH.
# Ecoa o nome da ferramenta, ou vazio se nenhuma existir.
# -----------------------------------------------------------------------------
_stress_cpu_resolve_tool() {
    if [[ -n "${STRESS_CMD:-}" ]] && command -v "$STRESS_CMD" >/dev/null 2>&1; then
        echo "$STRESS_CMD"; return
    fi
    if command -v stress-ng >/dev/null 2>&1; then echo "stress-ng"; return; fi
    if command -v stress    >/dev/null 2>&1; then echo "stress";    return; fi
    echo ""
}

# =============================================================================
# stress_cpu_run [duração_segundos]
# Executa o aquecimento. Retorna 0 em sucesso; >0 se a ferramenta de stress não
# existir ou se a duração for inválida.
# =============================================================================
stress_cpu_run() {
    local duration="${1:-$STRESS_DURATION}"

    # Duração 0 desliga o aquecimento; valor não numérico é erro.
    if ! [[ "$duration" =~ ^[0-9]+$ ]]; then
        log_error "Duração de stress inválida: '$duration' (esperado inteiro de segundos)."
        return 2
    fi
    if [[ "$duration" -le 0 ]]; then
        log_info "Aquecimento desabilitado (duração=${duration}s)."
        return 0
    fi

    local tool; tool=$(_stress_cpu_resolve_tool)
    if [[ -z "$tool" ]]; then
        log_error "Nenhuma ferramenta de stress encontrada (stress-ng/stress). Aquecimento ignorado."
        return 1
    fi

    local ncpus; ncpus=$(nproc)
    local temp_before temp_after

    # Sem separator() aqui: quem chama já imprimiu o cabeçalho da sua etapa, e
    # a linha extra duplicava o traço logo abaixo dele.
    temp_before=$(read_temp_sys)
    log_info "Aquecendo CPU por ${duration}s (${ncpus} cores, ferramenta: ${tool})..."

    if [[ "$tool" == "stress-ng" ]]; then
        stress-ng --cpu "$ncpus" --timeout "${duration}s" --quiet
    else
        stress --cpu "$ncpus" --timeout "${duration}s"
    fi
    local rc=$?

    temp_after=$(read_temp_sys)

    if [[ $rc -ne 0 ]]; then
        log_warn "Ferramenta de stress retornou código $rc."
    fi
    log_ok "Aquecimento concluído."
    log_info "Temperatura inicial: ${temp_before}°C | Temperatura final: ${temp_after}°C"

    # Pequena pausa (2 s) antes de começar as medições.
    sleep 2
    return 0
}

# =============================================================================
# main — usado apenas no modo standalone.
# =============================================================================
_stress_cpu_main() {
    local duration="${1:-$STRESS_DURATION}"
    section "Aquecimento da CPU (stress)"
    stress_cpu_run "$duration"
    local rc=$?
    separator
    return $rc
}

# -----------------------------------------------------------------------------
# Carregado com "source" ou executado sozinho?
#   - Executado direto (bash lib/stress_cpu.sh): roda _stress_cpu_main.
#   - Carregado com source: só deixa as funções disponíveis para quem carregou.
# -----------------------------------------------------------------------------
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    _stress_cpu_main "$@"
fi
