#!/bin/bash
# =============================================================================
# ARQUIVO:  lib/governor.sh
# FUNÇÃO:   aplicar, conferir e restaurar o governor em TODAS as CPUs
# =============================================================================
#
# O QUE É O GOVERNOR
#   O governor é a política do Linux que escolhe a frequência de cada núcleo
#   (subsistema cpufreq). O TCC usou dois (Seção 3.7.3):
#   - performance: prioriza o desempenho, pedindo as frequências mais altas
#     independentemente da carga;
#   - powersave: prioriza a eficiência energética, permitindo frequências
#     menores e elevando-as conforme a demanda.
#   Ele é trocado escrevendo o nome no arquivo
#   /sys/devices/system/cpu/cpu<N>/cpufreq/scaling_governor de cada CPU, o
#   que exige root. Ler o governor não exige.
#
# FUNÇÕES
#   governor_get_current       mostra o governor atual (lido da cpu0)
#   governor_available         mostra os governors disponíveis (da cpu0)
#   governor_save_original     guarda o governor atual em GOVERNOR_ORIGINAL
#   governor_apply <gov>       aplica <gov> em todas as CPUs e relê cada uma
#                              para confirmar; retorna 0 (ok) ou 1 (falha)
#   governor_ensure <gov>      só chama governor_apply se alguma CPU ainda não
#                              estiver em <gov> (evita reaplicar entre rotinas
#                              do mesmo governor)
#   governor_restore_original  devolve o governor guardado a todas as CPUs
#
# QUEM USA
#   programs/*.sh, threadmap.sh e overhead.sh, com "source". É uma
#   biblioteca: não é executada sozinha.
#
# EXEMPLO (o padrão usado nos programs/*.sh)
#   source lib/governor.sh
#   governor_save_original
#   trap governor_restore_original EXIT    # devolve o original ao sair
#   governor_ensure performance || pula_rotina
#   ... executa a rotina ...
# =============================================================================

# Governor que estava ativo antes do script (preenchido por governor_save_original).
GOVERNOR_ORIGINAL=""

# Pasta base dos arquivos de cpufreq de cada CPU.
_GOV_BASE="/sys/devices/system/cpu"

# =============================================================================
# governor_get_current
# Imprime (stdout) o governor atual lido da cpu0. "desconhecido" se não legível.
# =============================================================================
governor_get_current() {
    local f="${_GOV_BASE}/cpu0/cpufreq/scaling_governor"
    [[ -r "$f" ]] && cat "$f" 2>/dev/null || echo "desconhecido"
}

# =============================================================================
# governor_available
# Imprime (stdout) os governors disponíveis na cpu0. Vazio se não legível.
# =============================================================================
governor_available() {
    local f="${_GOV_BASE}/cpu0/cpufreq/scaling_available_governors"
    [[ -r "$f" ]] && cat "$f" 2>/dev/null || echo ""
}

# =============================================================================
# governor_save_original
# Guarda o governor atual em GOVERNOR_ORIGINAL (para restauração posterior).
# =============================================================================
governor_save_original() {
    GOVERNOR_ORIGINAL="$(governor_get_current)"
    echo "[governor] original salvo: $GOVERNOR_ORIGINAL"
}

# =============================================================================
# governor_apply <gov>
# Aplica <gov> em TODAS as CPUs e relê cada uma para confirmar.
# Retorna 0 em sucesso, 1 em falha (governor indisponível, sem permissão de
# escrita, ou alguma CPU não ficou no governor pedido).
# =============================================================================
governor_apply() {
    local target="$1"
    if [[ -z "$target" ]]; then
        echo "ERRO[governor]: governor alvo vazio." >&2
        return 1
    fi

    # Verifica se o governor alvo está entre os disponíveis.
    local avail; avail="$(governor_available)"
    if [[ -n "$avail" && " $avail " != *" $target "* ]]; then
        echo "ERRO[governor]: '$target' não está disponível. Disponíveis: $avail" >&2
        return 1
    fi

    # Aplica em todas as CPUs.
    local cpu_gov_file applied=0 failed=0
    for cpu_gov_file in "${_GOV_BASE}"/cpu[0-9]*/cpufreq/scaling_governor; do
        [[ -w "$cpu_gov_file" ]] || {
            echo "ERRO[governor]: sem permissão de escrita em $cpu_gov_file (precisa root)." >&2
            return 1
        }
        echo "$target" > "$cpu_gov_file" 2>/dev/null && applied=$((applied+1)) || failed=$((failed+1))
    done

    if [[ $failed -gt 0 ]]; then
        echo "ERRO[governor]: falha ao aplicar em $failed CPU(s)." >&2
        return 1
    fi

    # Verificação: relê e confirma que TODAS as CPUs ficaram no governor alvo.
    local mismatch=0
    for cpu_gov_file in "${_GOV_BASE}"/cpu[0-9]*/cpufreq/scaling_governor; do
        local cur; cur="$(cat "$cpu_gov_file" 2>/dev/null)"
        [[ "$cur" != "$target" ]] && mismatch=$((mismatch+1))
    done

    if [[ $mismatch -gt 0 ]]; then
        echo "ERRO[governor]: verificação falhou — $mismatch CPU(s) não ficaram em '$target'." >&2
        return 1
    fi

    echo "[governor] aplicado e verificado: '$target' em $applied CPU(s)."
    return 0
}

# =============================================================================
# governor_ensure <gov>
# Garante que o governor ativo é <gov>. Se TODAS as CPUs já estão em <gov>,
# não reaplica (as rotinas seguidas do mesmo governor não trocam nada).
# Caso contrário, chama governor_apply.
# Retorna 0 em sucesso, 1 em falha.
# =============================================================================
governor_ensure() {
    local target="$1"
    if [[ -z "$target" ]]; then
        echo "ERRO[governor]: governor alvo vazio." >&2
        return 1
    fi
    # Verifica se TODAS as CPUs já estão no governor alvo.
    local cpu_gov_file all_match=1
    for cpu_gov_file in "${_GOV_BASE}"/cpu[0-9]*/cpufreq/scaling_governor; do
        local cur; cur="$(cat "$cpu_gov_file" 2>/dev/null)"
        [[ "$cur" != "$target" ]] && { all_match=0; break; }
    done

    if [[ $all_match -eq 1 ]]; then
        echo "[governor] já ativo: '$target' (sem reaplicar)."
        return 0
    fi

    governor_apply "$target"
}

# =============================================================================
# governor_restore_original
# Devolve a todas as CPUs o governor guardado em GOVERNOR_ORIGINAL. Pode ser
# chamada mais de uma vez sem problema e serve para trap: não interrompe o
# script se uma CPU não puder ser escrita.
# =============================================================================
governor_restore_original() {
    [[ -z "$GOVERNOR_ORIGINAL" || "$GOVERNOR_ORIGINAL" == "desconhecido" ]] && return 0
    local cpu_gov_file
    for cpu_gov_file in "${_GOV_BASE}"/cpu[0-9]*/cpufreq/scaling_governor; do
        [[ -w "$cpu_gov_file" ]] && echo "$GOVERNOR_ORIGINAL" > "$cpu_gov_file" 2>/dev/null
    done
    echo "[governor] restaurado para: $GOVERNOR_ORIGINAL"
}
