#!/bin/bash
# =============================================================================
# ARQUIVO:  lib/show_system_info.sh
# FUNÇÃO:   mostrar na tela o hardware e o software da máquina (CPU, núcleos,
#           Hyper-Threading, kernel, RAM, caches, discos e governor)
# =============================================================================
#
# COMO FUNCIONA
#   Só lê e mostra; não grava nada. Não depende de outros scripts: busca cada
#   informação direto no sistema (lscpu, lsblk, /proc/meminfo,
#   /sys/devices/system/cpu, uname e lshw ou dmidecode para o tipo da RAM).
#
# QUEM USA
#   run_benchmark.sh, no início de todos os modos de coleta. Assim, cada log
#   de sessão registra em que máquina e com que configuração ela rodou.
#
# USO (a partir da pasta scripts/)
#   bash lib/show_system_info.sh
#
# LIMITAÇÃO (hipótese, não conferida)
#   detect_ram_details trata o clock informado pelo lshw como Hz e divide por
#   1.000.000. Se o lshw mostrar o valor já em MHz (ex.: "3600MHz"), a conta
#   dá 0 MT/s. Na máquina do TCC esse trecho não chegou à conta: a linha da
#   RAM saiu como "(tipo não detectável sem sudo)".
# =============================================================================

set -u

# =============================================================================
# MENSAGENS NA TELA
# =============================================================================

CYN='\033[0;36m'; NC='\033[0m'
separator() { echo "────────────────────────────────────────────────────────────"; }
section()   { separator; echo -e "${CYN}  $*${NC}"; separator; }

# =============================================================================
# DETECÇÕES (cada função lê uma informação e a ecoa)
# =============================================================================

detect_cpu_model() {
    # /proc/cpuinfo: o campo "model name" vem sempre em inglês.
    local m; m=$(awk -F: '/model name/ {gsub(/^[ \t]+/,"",$2); print $2; exit}' /proc/cpuinfo)
    [[ -z "$m" ]] && m="(desconhecido)"
    echo "$m"
}

detect_phys_cores() {
    # Núcleos físicos distintos, pelo lscpu -p (saída que não muda com o idioma).
    local p; p=$(lscpu -p=CORE 2>/dev/null | grep -v '^#' | sort -u | wc -l)
    [[ -z "$p" || "$p" -eq 0 ]] && p="N/A"
    echo "$p"
}

detect_log_cpus() { nproc; }

detect_kernel()   { uname -r; }

detect_ram_gb() {
    local ram_kb; ram_kb=$(grep MemTotal /proc/meminfo 2>/dev/null | awk '{print $2}')
    [[ -z "$ram_kb" ]] && { echo "N/A"; return; }
    awk -v kb="$ram_kb" 'BEGIN { printf "%.1f", kb/1048576 }'
}

detect_ht_status() {
    # Mais CPUs lógicas que núcleos físicos = Hyper-Threading ligado.
    local phys log_cpus
    phys=$(lscpu -p=CORE 2>/dev/null | grep -v '^#' | sort -u | wc -l)
    log_cpus=$(lscpu -p=CPU 2>/dev/null | grep -v '^#' | wc -l)
    if   [[ -z "$phys" || "$phys" -eq 0 ]]; then echo "DESCONHECIDO"
    elif [[ "$log_cpus" -gt "$phys" ]];     then echo "HABILITADO"
    else                                         echo "DESABILITADO"
    fi
}

detect_governor_current() {
    local gov_file="/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor"
    [[ -r "$gov_file" ]] && cat "$gov_file" 2>/dev/null || echo "desconhecido"
}

detect_governor_available() {
    local avail_file="/sys/devices/system/cpu/cpu0/cpufreq/scaling_available_governors"
    [[ -r "$avail_file" ]] && cat "$avail_file" 2>/dev/null || echo ""
}

# --- RAM (tipo e velocidade) pelo lshw ou, se não houver, pelo dmidecode ---
detect_ram_details() {
    local ram_info=""
    if command -v lshw &>/dev/null && lshw -C memory &>/dev/null 2>&1; then
        local ram_type ram_speed
        ram_type=$(lshw -C memory 2>/dev/null \
            | grep -i "description\|product" \
            | grep -oiE "DDR[0-9]+" | head -1)
        ram_speed=$(lshw -C memory 2>/dev/null \
            | grep "clock" \
            | grep -oE "[0-9]+" | head -1)
        if [[ -n "$ram_type" && -n "$ram_speed" ]]; then
            # Supõe o clock em Hz e converte para MT/s (ver LIMITAÇÃO no cabeçalho)
            local mts=$(( ram_speed / 1000000 ))
            ram_info="${ram_type} @ ${mts} MT/s"
        elif [[ -n "$ram_type" ]]; then
            ram_info="$ram_type"
        else
            ram_info="(tipo não detectável sem sudo)"
        fi
    elif sudo -n dmidecode -t memory &>/dev/null 2>&1; then
        local ram_type ram_speed
        ram_type=$(sudo -n dmidecode -t memory 2>/dev/null \
            | grep -E "^\s+Type:" \
            | grep -v "Unknown\|None\|Error\|ECC" \
            | awk '{print $2}' | sort -u | head -1)
        ram_speed=$(sudo -n dmidecode -t memory 2>/dev/null \
            | grep -E "^\s+Speed:" \
            | grep -v "Unknown\|Configured" \
            | awk '$2 ~ /^[0-9]+$/ {print $2" "$3}' \
            | sort -u | head -1)
        if [[ -n "$ram_type" && -n "$ram_speed" ]]; then
            ram_info="${ram_type} @ ${ram_speed}"
        elif [[ -n "$ram_type" ]]; then
            ram_info="$ram_type"
        else
            ram_info="(não detectado)"
        fi
    else
        ram_info="(tipo não detectável — instale lshw: sudo apt install lshw)"
    fi
    echo "$ram_info"
}

# --- Caches pelo lscpu -C (tabela que não muda com o idioma) ---
# Saída do lscpu -C:
#   NAME ONE-SIZE ALL-SIZE WAYS TYPE LEVEL ...
#   L1d  48K      896K     12   Data 1    ...
# Para um nível (L1d, L1i, L2, L3) devolve "<ONE-SIZE> por instância (total
# <ALL-SIZE>)": o tamanho de uma cache e a soma de todas as caches do nível.
detect_cache() {
    local level="$1"
    lscpu -C 2>/dev/null | awk -v lvl="$level" '
        $1 == lvl {
            one=$2; all=$3
            printf "%s por instância (total %s)", one, all
            found=1; exit
        }
        END { if (!found) print "N/A" }
    '
}

# =============================================================================
# MAIN
# =============================================================================

main() {
    local cpu_model phys_cores log_cpus kernel ram_gb ram_info ht_status
    local gov_current gov_available
    local l1d l1i l2 l3 disks

    cpu_model=$(detect_cpu_model)
    phys_cores=$(detect_phys_cores)
    log_cpus=$(detect_log_cpus)
    kernel=$(detect_kernel)
    ram_gb=$(detect_ram_gb)
    ram_info=$(detect_ram_details)
    ht_status=$(detect_ht_status)
    gov_current=$(detect_governor_current)
    gov_available=$(detect_governor_available)

    l1d=$(detect_cache "L1d")
    l1i=$(detect_cache "L1i")
    l2=$(detect_cache  "L2")
    l3=$(detect_cache  "L3")

    disks=$(lsblk -d -o NAME,SIZE,TYPE 2>/dev/null \
        | grep disk | awk '{print $1"("$2")"}' | tr '\n' ' ')

    section "Informações do sistema"
    echo "  Hostname        : $(hostname)"
    echo "  Data/hora       : $(date '+%Y-%m-%d %H:%M:%S')"
    echo "  CPU             : $cpu_model"
    echo "  Núcleos físicos : $phys_cores"
    echo "  CPUs lógicas    : $log_cpus"
    echo "  Hyperthreading  : $ht_status"
    echo "  Kernel          : $kernel"
    echo "  RAM             : ${ram_gb} GB ${ram_info}"
    echo "  Cache L1d       : ${l1d:-N/A}"
    echo "  Cache L1i       : ${l1i:-N/A}"
    echo "  Cache L2        : ${l2:-N/A}"
    echo "  Cache L3        : ${l3:-N/A}"
    echo "  Discos          : ${disks:-N/A}"
    echo "  Governor atual  : $gov_current"
    echo "  Governors disp. : $gov_available"
    separator
}

main
