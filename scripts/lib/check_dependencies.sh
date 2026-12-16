#!/bin/bash
# =============================================================================
# ARQUIVO:  lib/check_dependencies.sh
# FUNÇÃO:   descobrir o que a máquina oferece (ferramentas, sensores, leitura
#           de energia) e gravar o resultado em lib/capabilities.sh
# =============================================================================
#
# POR QUE EXISTE
#   Os scripts de medição precisam saber, por exemplo, se a energia será lida
#   pelo perf ou pelo powercap e se o turbostat informa temperatura. Em vez de
#   cada script descobrir isso sozinho, este faz a detecção uma vez e grava
#   tudo em lib/capabilities.sh, que os outros carregam com "source".
#
# O QUE DETECTA (uma função detect_* para cada item)
#   - perf (obrigatório), turbostat e se ele precisa de sudo;
#   - se o turbostat mostra PkgTmp (temperatura do processador) e CoreTmp
#     (temperatura por núcleo);
#   - /sys/class/thermal, reserva de temperatura;
#   - stress-ng ou stress, para o aquecimento;
#   - leitura de energia (RAPL): pelos eventos do perf, se funcionarem junto
#     com os demais contadores; senão, pelo powercap (arquivos energy_uj),
#     se puderem ser lidos;
#   - governor atual e governors disponíveis;
#   - Hyper-Threading ligado ou desligado (só avisa, não impede);
#   - modelo da CPU, núcleos, kernel e RAM.
#
# SAÍDA
#   lib/capabilities.sh (sobrescrito a cada execução). O arquivo presente na
#   pasta é o gerado na máquina do TCC.
#   Termina com erro (código 1) só se o perf não existir.
#
# QUEM USA
#   run_benchmark.sh, no início de todos os modos de coleta; overhead.sh,
#   quando o capabilities.sh não existe.
#
# USO (a partir da pasta scripts/)
#   bash lib/check_dependencies.sh       (sudo para testar turbostat e powercap)
#
# OBSERVAÇÕES
#   - detect_perf só confere se o comando perf existe. No Ubuntu, o comando
#     existe mesmo quando falta o perf do kernel em uso; nesse caso o script
#     marca o perf como disponível e grava o aviso "perf not found for
#     kernel..." no lugar da versão (aconteceu nas sessões de mapeamento,
#     visível nos threadmap.log, que não usam o perf).
# =============================================================================

set -u

# =============================================================================
# CONFIGURAÇÃO
# =============================================================================

# Arquivo de saída: capabilities.sh na mesma pasta deste script (lib/).
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CAPABILITIES_FILE="${SCRIPT_DIR}/capabilities.sh"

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
# VARIÁVEIS DE DETECÇÃO (preenchidas pelas funções detect_* e gravadas no
# capabilities.sh)
# =============================================================================

HAS_PERF=0
PERF_VERSION=""

TURBOSTAT_SUDO=""           # "" se não precisa sudo, "sudo" se precisa, "UNAVAILABLE" se ausente
TURBOSTAT_HAS_TEMP=0        # 1 = turbostat mostra PkgTmp
TURBOSTAT_HAS_CORETMP=0     # 1 = turbostat mostra CoreTmp (por núcleo)
THERMAL_SYS_AVAILABLE=0     # 1 = /sys/class/thermal existe (reserva)

RAPL_METHOD=""              # "perf" | "powercap" | "unavailable"
POWERCAP_PKG="/sys/class/powercap/intel-rapl/intel-rapl:0/energy_uj"
POWERCAP_CORES="/sys/class/powercap/intel-rapl/intel-rapl:0/intel-rapl:0:0/energy_uj"
POWERCAP_PKG_MAX="/sys/class/powercap/intel-rapl/intel-rapl:0/max_energy_range_uj"
POWERCAP_CORES_MAX="/sys/class/powercap/intel-rapl/intel-rapl:0/intel-rapl:0:0/max_energy_range_uj"

STRESS_CMD=""               # "stress-ng" | "stress" | ""

GOVERNOR_CURRENT=""
GOVERNOR_AVAILABLE=""
HT_STATUS=""                # "HABILITADO" | "DESABILITADO" | "DESCONHECIDO"

CPU_MODEL=""
PHYS_CORES=""
LOG_CPUS=""
KERNEL_VERSION=""
RAM_GB=""

# =============================================================================
# DETECÇÕES
# =============================================================================

detect_perf() {
    if command -v perf &>/dev/null; then
        HAS_PERF=1
        PERF_VERSION="$(perf --version 2>&1 | head -1)"
        log_ok "perf            : $PERF_VERSION"
    else
        log_error "perf não encontrado. Instale: sudo apt install linux-perf"
        HAS_PERF=0
    fi
}

detect_turbostat() {
    if ! command -v turbostat &>/dev/null; then
        TURBOSTAT_SUDO="UNAVAILABLE"
        log_warn "turbostat       : não encontrado. Instale: sudo apt install linux-tools-common"
        return
    fi

    # Testa o turbostat sem sudo e, se falhar, com sudo sem senha (sudo -n).
    local ts_cmd="turbostat --quiet --show Bzy_MHz --num_iterations 1 --cpu 0"
    if $ts_cmd &>/dev/null 2>&1; then
        TURBOSTAT_SUDO=""
    elif sudo -n $ts_cmd &>/dev/null 2>&1; then
        TURBOSTAT_SUDO="sudo"
    else
        TURBOSTAT_SUDO="UNAVAILABLE"
        log_warn "turbostat       : sem permissão. Adicione ao sudoers ou rode como root."
        return
    fi

    # --- Auxiliar: roda o turbostat pedindo uma coluna e confere se aparece um
    # número plausível (> 0 e < 200) em alguma linha de dados.
    # Motivo: o turbostat NÃO dá erro quando o hardware não tem a coluna; só a
    # deixa vazia, com '-' ou '0'. Por isso é preciso olhar a saída real.
    # Detalhes do formato (turbostat 2025.09.09 no i9):
    #   - O cabeçalho com --show "Bzy_MHz,PkgTmp" é literalmente "Bzy_MHz PkgTmp"
    #     (NÃO começa com Core/CPU). Por isso identificamos o cabeçalho como a
    #     primeira linha que CONTÉM o nome da coluna alvo.
    #   - Métricas de package (PkgTmp) só aparecem na 1ª linha de dados; as demais
    #     ficam vazias. Basta achar um único valor válido para confirmar suporte.
    _turbostat_col_has_data() {
        local col="$1"
        local out
        out=$($TURBOSTAT_SUDO turbostat \
            --quiet --show "Bzy_MHz,${col}" \
            --num_iterations 2 2>&1)
        echo "$out" | awk -v target="$col" '
        BEGIN { col_idx=-1; found_valid=0 }
        # Cabeçalho: primeira linha que contém o nome exato da coluna alvo
        # em algum campo. (Funciona tanto para "Core CPU ... PkgTmp" quanto
        # para "Bzy_MHz PkgTmp".)
        col_idx<0 {
            for (i=1; i<=NF; i++) if ($i == target) { col_idx=i }
            if (col_idx>0) next   # era o cabeçalho; próxima linha já é dado
        }
        # Linhas de dado: verifica se o campo na posição da coluna é número
        # válido. Linhas onde a coluna está vazia têm menos campos — o teste
        # col_idx>NF já as descarta sem erro.
        {
            if (col_idx<1 || col_idx>NF) next
            v = $col_idx
            if (v ~ /^[0-9]+(\.[0-9]+)?$/ && v+0 > 0 && v+0 < 200) {
                found_valid=1; exit
            }
        }
        END { exit (found_valid==1 ? 0 : 1) }
        '
    }

    # Detecta PkgTmp (temperatura do processador) e CoreTmp (por núcleo),
    # nomes usados pelo turbostat 2025.09.09 no i9.
    _turbostat_col_has_data "PkgTmp"  && TURBOSTAT_HAS_TEMP=1     || TURBOSTAT_HAS_TEMP=0
    _turbostat_col_has_data "CoreTmp" && TURBOSTAT_HAS_CORETMP=1  || TURBOSTAT_HAS_CORETMP=0

    local cols="Bzy_MHz, Busy%"
    [[ $TURBOSTAT_HAS_TEMP    -eq 1 ]] && cols="$cols, PkgTmp"
    [[ $TURBOSTAT_HAS_CORETMP -eq 1 ]] && cols="$cols, CoreTmp"
    log_ok "turbostat       : disponível ($cols)."
    [[ $TURBOSTAT_HAS_TEMP    -eq 0 ]] && log_warn "turbostat       : PkgTmp não suportado (output vazio/inválido)."
    [[ $TURBOSTAT_HAS_CORETMP -eq 0 ]] && log_warn "turbostat       : CoreTmp não suportado (output vazio/inválido)."
}

detect_thermal_sys() {
    # /sys/class/thermal é a reserva quando o turbostat não tem NEM CoreTmp NEM
    # PkgTmp; nesse caso, avisa se também não houver essa reserva.
    if [[ "$TURBOSTAT_HAS_TEMP" -eq 0 && "$TURBOSTAT_HAS_CORETMP" -eq 0 ]]; then
        if ls /sys/class/thermal/thermal_zone*/temp &>/dev/null 2>&1; then
            THERMAL_SYS_AVAILABLE=1
            log_ok "Temperatura     : /sys/class/thermal disponível (fallback)."
        else
            THERMAL_SYS_AVAILABLE=0
            log_warn "Temperatura     : indisponível."
        fi
    else
        if ls /sys/class/thermal/thermal_zone*/temp &>/dev/null 2>&1; then
            THERMAL_SYS_AVAILABLE=1
        fi
    fi
}

detect_stress() {
    if command -v stress-ng &>/dev/null; then
        STRESS_CMD="stress-ng"
        log_ok "stress-ng       : disponível para aquecimento."
    elif command -v stress &>/dev/null; then
        STRESS_CMD="stress"
        log_ok "stress          : disponível para aquecimento."
    else
        STRESS_CMD=""
        log_warn "stress/stress-ng: não encontrado. Aquecimento será pulado."
    fi
}

detect_rapl() {
    [[ $HAS_PERF -eq 0 ]] && { RAPL_METHOD="unavailable"; return; }

    # --- RAPL ---
    # Testa os eventos de energia do perf JUNTO com todos os outros eventos
    # usados nas execuções reais. Motivo: em processadores com poucos
    # contadores, o perf pode responder <not supported> para a energia quando
    # há muitos eventos ao mesmo tempo; testar a energia sozinha daria um falso
    # "funciona". cpu-migrations é evento de software e não ocupa contador,
    # mas entra para o teste ser igual à execução real.
    # Se não funcionar, usa o powercap: lê os mesmos contadores RAPL pelos
    # arquivos de /sys/class/powercap, sem depender dos contadores do perf.
    log_info "Detectando suporte a RAPL (energia)..."
    local rapl_test
    rapl_test=$(perf stat \
        -e instructions,cycles,cache-references,cache-misses,cpu-migrations,power/energy-pkg/,power/energy-cores/ \
        sleep 2 2>&1)

    local pkg_ok=0 cores_ok=0
    echo "$rapl_test" | grep -qE 'power/energy-pkg/'   && \
        ! echo "$rapl_test" | grep -E 'energy-pkg' | grep -q 'not supported' && pkg_ok=1
    echo "$rapl_test" | grep -qE 'power/energy-cores/' && \
        ! echo "$rapl_test" | grep -E 'energy-cores' | grep -q 'not supported' && cores_ok=1

    if [[ $pkg_ok -eq 1 && $cores_ok -eq 1 ]]; then
        RAPL_METHOD="perf"
        log_ok "Energia (RAPL)  : perf RAPL events disponíveis (power/energy-pkg/ e power/energy-cores/)."
        return
    fi

    # --- Fallback: powercap ---
    if [[ -r "$POWERCAP_PKG" && -r "$POWERCAP_CORES" ]]; then
        RAPL_METHOD="powercap"
        log_ok "Energia (RAPL)  : powercap disponível ($POWERCAP_PKG)."
    else
        RAPL_METHOD="unavailable"
        log_warn "Energia (RAPL)  : indisponível. Permissões de powercap?"
        log_warn "                  Tente: sudo chmod 644 /sys/class/powercap/intel-rapl/intel-rapl:0/energy_uj"
        log_warn "                         sudo chmod 644 /sys/class/powercap/intel-rapl/intel-rapl:0/intel-rapl:0:0/energy_uj"
    fi
}

detect_governor() {
    local gov_file="/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor"
    local avail_file="/sys/devices/system/cpu/cpu0/cpufreq/scaling_available_governors"

    if [[ -r "$gov_file" ]]; then
        GOVERNOR_CURRENT=$(cat "$gov_file" 2>/dev/null)
        log_ok "Governor atual  : $GOVERNOR_CURRENT"
    else
        GOVERNOR_CURRENT="desconhecido"
        log_warn "Governor        : não foi possível ler $gov_file."
    fi

    if [[ -r "$avail_file" ]]; then
        GOVERNOR_AVAILABLE=$(cat "$avail_file" 2>/dev/null)
        log_ok "Governors disp. : $GOVERNOR_AVAILABLE"
    else
        GOVERNOR_AVAILABLE=""
    fi
}

detect_hyperthreading() {
    # Conta núcleos físicos e CPUs lógicas com lscpu -p (saída que não muda
    # com o idioma do sistema). Mais CPUs lógicas que núcleos = HT ligado.
    local phys log_cpus
    phys=$(lscpu -p=CORE 2>/dev/null | grep -v '^#' | sort -u | wc -l)
    log_cpus=$(lscpu -p=CPU 2>/dev/null | grep -v '^#' | wc -l)

    if [[ -z "$phys" || "$phys" -eq 0 ]]; then
        HT_STATUS="DESCONHECIDO"
    elif [[ "$log_cpus" -gt "$phys" ]]; then
        HT_STATUS="HABILITADO"
    else
        HT_STATUS="DESABILITADO"
    fi

    case "$HT_STATUS" in
        HABILITADO)   log_warn "Hyperthreading  : HABILITADO — recomenda-se desabilitar para benchmarks reprodutíveis." ;;
        DESABILITADO) log_ok   "Hyperthreading  : DESABILITADO." ;;
        *)            log_warn "Hyperthreading  : não foi possível determinar." ;;
    esac
}

detect_system_info() {
    # CPU model: /proc/cpuinfo (campo "model name" sempre em inglês no kernel).
    CPU_MODEL=$(awk -F: '/model name/ {gsub(/^[ \t]+/,"",$2); print $2; exit}' /proc/cpuinfo)
    [[ -z "$CPU_MODEL" ]] && CPU_MODEL="(desconhecido)"

    # Cores físicos: cores únicos via lscpu -p (independente de idioma).
    PHYS_CORES=$(lscpu -p=CORE 2>/dev/null | grep -v '^#' | sort -u | wc -l)
    [[ -z "$PHYS_CORES" || "$PHYS_CORES" -eq 0 ]] && PHYS_CORES="N/A"

    LOG_CPUS=$(nproc)
    KERNEL_VERSION=$(uname -r)
    local ram_kb; ram_kb=$(grep MemTotal /proc/meminfo | awk '{print $2}')
    RAM_GB=$(awk -v kb="$ram_kb" 'BEGIN { printf "%.1f", kb/1048576 }')
}

# =============================================================================
# Gravação do capabilities.sh (o texto entre <<EOF e EOF vai para o arquivo)
# =============================================================================

write_capabilities() {
    local out="$1"
    mkdir -p "$(dirname "$out")"
    cat > "$out" <<EOF
# =============================================================================
# capabilities.sh — gerado automaticamente por check_dependencies.sh
# Gerado em: $(date '+%Y-%m-%d %H:%M:%S')
# NÃO EDITE MANUALMENTE. Re-rode check_dependencies.sh para regenerar.
# =============================================================================

# --- perf ---
HAS_PERF=$HAS_PERF
PERF_VERSION="$PERF_VERSION"

# --- turbostat ---
TURBOSTAT_SUDO="$TURBOSTAT_SUDO"
TURBOSTAT_HAS_TEMP=$TURBOSTAT_HAS_TEMP
TURBOSTAT_HAS_CORETMP=$TURBOSTAT_HAS_CORETMP

# --- Temperatura fallback ---
THERMAL_SYS_AVAILABLE=$THERMAL_SYS_AVAILABLE

# --- RAPL (energia) ---
RAPL_METHOD="$RAPL_METHOD"
POWERCAP_PKG="$POWERCAP_PKG"
POWERCAP_CORES="$POWERCAP_CORES"
POWERCAP_PKG_MAX="$POWERCAP_PKG_MAX"
POWERCAP_CORES_MAX="$POWERCAP_CORES_MAX"

# --- Aquecimento ---
STRESS_CMD="$STRESS_CMD"

# --- Governor ---
GOVERNOR_CURRENT="$GOVERNOR_CURRENT"
GOVERNOR_AVAILABLE="$GOVERNOR_AVAILABLE"

# --- Hyperthreading ---
HT_STATUS="$HT_STATUS"

# --- Sistema ---
CPU_MODEL="$CPU_MODEL"
PHYS_CORES="$PHYS_CORES"
LOG_CPUS="$LOG_CPUS"
KERNEL_VERSION="$KERNEL_VERSION"
RAM_GB="$RAM_GB"
EOF
}

# =============================================================================
# MAIN
# =============================================================================

main() {
    separator
    echo -e "${BLU}        Check Dependencies — Benchmark${NC}"
    echo -e "${BLU}        $(date)${NC}"
    separator

    section "1/2  Verificando dependências e capacidades"
    detect_perf
    detect_turbostat
    detect_thermal_sys
    detect_stress
    detect_rapl
    detect_governor
    detect_hyperthreading
    detect_system_info
    separator

    section "2/2  Salvando capabilities"
    write_capabilities "$CAPABILITIES_FILE"
    log_ok "Capabilities salvas em: $CAPABILITIES_FILE"

    # Só a falta do perf interrompe; sem energia, apenas avisa.
    local critical_fail=0
    if [[ $HAS_PERF -eq 0 ]]; then
        log_error "perf é dependência crítica e não está disponível."
        critical_fail=1
    fi
    if [[ "$RAPL_METHOD" == "unavailable" ]]; then
        log_warn "RAPL indisponível — energia não será coletada nos runs."
    fi

    if [[ $critical_fail -eq 1 ]]; then
        separator
        log_error "Dependências críticas ausentes. Resolva antes de rodar o benchmark."
        exit 1
    fi
    # Veredito junto do resultado da etapa, sem um traço separando os dois.
    log_ok "Detecção concluída com sucesso."
    separator
}

main
