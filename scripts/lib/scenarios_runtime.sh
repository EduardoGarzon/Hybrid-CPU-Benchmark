#!/bin/bash
# =============================================================================
# ARQUIVO:  lib/scenarios_runtime.sh
# FUNÇÃO:   guardar e ler as rotinas declaradas nos arquivos de cenários
#           (no TCC, config/scenarios_i9.sh)
# =============================================================================
#
# COMO FUNCIONA
#   Os arquivos de config/ chamam add_scenario uma vez para cada rotina (no
#   TCC, 40 chamadas: Tabela de rotinas da Seção 3.7.5). Cada chamada guarda a
#   rotina no vetor SCENARIOS, na ordem em que foi declarada. Depois, quem
#   executa percorre SCENARIOS e usa scenario_parse para separar os campos.
#   No código, cada rotina é chamada de "cenário" (por isso os nomes).
#
# FUNÇÕES
#   add_scenario <id> <name> <mode> <threads> <governor> <busy_filter> <busy_threshold> <cpu_list>
#     Acrescenta uma rotina a SCENARIOS, depois de conferir os 8 campos:
#       id              identificador do cenário (s01 a s05)
#       name            tipo de afinidade: linux-scheduler, p-core only,
#                       p-core pinned, e-core only, e-core pinned
#       mode            rótulo do número de threads (serial, 2-threads...)
#       threads         número de threads OpenMP (inteiro >= 1)
#       governor        governor da rotina (performance ou powersave)
#       busy_filter     1 = liga o filtro de ocupação; 0 = desliga
#       busy_threshold  limiar do filtro, em % de ocupação (0 a 100)
#       cpu_list        núcleos que o turbostat mede (e, nos cenários "only"
#                       e "pinned", onde o programa pode rodar)
#   scenario_parse <texto da rotina>
#     Separa os 8 campos e os exporta como SCENARIO_ID, SCENARIO_NAME, MODE,
#     N_THREADS, GOVERNOR, BUSY_FILTER, BUSY_THRESHOLD e CPU_LIST.
#   scenarios_print
#     Mostra todas as rotinas carregadas em forma de tabela.
#
# QUEM USA
#   programs/*.sh e threadmap.sh (com "source"), antes de carregar o arquivo
#   de cenários. É uma biblioteca: não é executada sozinha.
#
# EXEMPLO
#   source lib/scenarios_runtime.sh
#   source config/scenarios_i9.sh          # preenche SCENARIOS
#   for sc in "${SCENARIOS[@]}"; do
#       scenario_parse "$sc"                # SCENARIO_ID, N_THREADS, ...
#       ...                                 # executa a rotina
#   done
# =============================================================================

# Vetor global com as rotinas, na ordem de declaração. Cada elemento é um
# texto com os 8 campos separados por '|'. O separador é '|', e não vírgula,
# porque a cpu_list pode conter vírgulas (ex.: "0,1,2,3").
SCENARIOS=()

# =============================================================================
# add_scenario <id> <name> <mode> <threads> <governor> <busy_filter> <busy_threshold> <cpu_list>
# Acrescenta uma rotina a SCENARIOS. Confere se recebeu os 8 campos e se
# threads, busy_filter e busy_threshold são valores válidos.
# =============================================================================
add_scenario() {
    if [[ $# -ne 8 ]]; then
        echo "ERRO: add_scenario espera 8 argumentos, recebeu $#" >&2
        echo "      uso: add_scenario <id> <name> <mode> <threads> <governor> <busy_filter> <busy_threshold> <cpu_list>" >&2
        echo "      argumentos recebidos: $*" >&2
        return 1
    fi
    local id="$1" name="$2" mode="$3" threads="$4" governor="$5"
    local busy_filter="$6" busy_threshold="$7" cpu_list="$8"

    # Conferências simples de tipo e de faixa de valores.
    if ! [[ "$threads" =~ ^[0-9]+$ ]] || (( threads < 1 )); then
        echo "ERRO: cenário '$id' tem threads inválido: '$threads'" >&2
        return 1
    fi
    if [[ "$busy_filter" != "0" && "$busy_filter" != "1" ]]; then
        echo "ERRO: cenário '$id' tem busy_filter inválido: '$busy_filter' (esperado 0 ou 1)" >&2
        return 1
    fi
    if ! [[ "$busy_threshold" =~ ^[0-9]+$ ]] || (( busy_threshold < 0 || busy_threshold > 100 )); then
        echo "ERRO: cenário '$id' tem busy_threshold inválido: '$busy_threshold' (esperado 0–100)" >&2
        return 1
    fi

    SCENARIOS+=("${id}|${name}|${mode}|${threads}|${governor}|${busy_filter}|${busy_threshold}|${cpu_list}")
}

# =============================================================================
# scenario_parse <scenario_string>
# Recebe um elemento de SCENARIOS e exporta os 8 campos como variáveis de
# ambiente, para uso pelo script que executa a rotina.
#
# Variáveis exportadas:
#   SCENARIO_ID, SCENARIO_NAME, MODE, N_THREADS, GOVERNOR,
#   BUSY_FILTER, BUSY_THRESHOLD, CPU_LIST
# =============================================================================
scenario_parse() {
    local sc="$1"
    # Separa os campos por '|' (IFS local, só dentro desta função).
    local IFS='|'
    local fields=($sc)
    if [[ ${#fields[@]} -ne 8 ]]; then
        echo "ERRO: cenário malformado (${#fields[@]} campos, esperado 8): $sc" >&2
        return 1
    fi
    export SCENARIO_ID="${fields[0]}"
    export SCENARIO_NAME="${fields[1]}"
    export MODE="${fields[2]}"
    export N_THREADS="${fields[3]}"
    export GOVERNOR="${fields[4]}"
    export BUSY_FILTER="${fields[5]}"
    export BUSY_THRESHOLD="${fields[6]}"
    export CPU_LIST="${fields[7]}"
}

# =============================================================================
# scenarios_print
# Mostra todas as rotinas carregadas em forma de tabela. É chamada pelos
# programs/*.sh na tela de configuração, antes das execuções.
# =============================================================================
scenarios_print() {
    if [[ ${#SCENARIOS[@]} -eq 0 ]]; then
        echo "  (nenhum cenário carregado)"
        return
    fi
    printf "  %-5s %-18s %-10s %-8s %-12s %-7s %-7s %-20s\n" \
        "ID" "NAME" "MODE" "THREADS" "GOVERNOR" "BFILTER" "BTHRESH" "CPU_LIST"
    printf "  %-5s %-18s %-10s %-8s %-12s %-7s %-7s %-20s\n" \
        "-----" "------------------" "----------" "--------" "------------" "-------" "-------" "--------------------"
    local sc prev_mode=""
    for sc in "${SCENARIOS[@]}"; do
        local IFS='|'
        local fields=($sc)
        # Pula uma linha quando o MODE (campo 3) muda em relação ao anterior,
        # separando visualmente os blocos serial / 2-Threads / 4-Threads / 8-Threads.
        if [[ -n "$prev_mode" && "${fields[2]}" != "$prev_mode" ]]; then
            echo ""
        fi
        prev_mode="${fields[2]}"
        printf "  %-5s %-18s %-10s %-8s %-12s %-7s %-7s %-20s\n" \
            "${fields[0]}" "${fields[1]}" "${fields[2]}" "${fields[3]}" \
            "${fields[4]}" "${fields[5]}" "${fields[6]}" "${fields[7]}"
    done
}
