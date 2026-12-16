#!/bin/bash
# =============================================================================
# ARQUIVO:  lib/affinity.sh
# FUNÇÃO:   transformar o cenário de uma rotina (nome do cenário, número de
#           threads e cpu_list) nos comandos de afinidade usados para rodar o
#           programa: taskset ou OMP_PLACES/OMP_PROC_BIND
# =============================================================================
#
# O QUE É AFINIDADE
#   Afinidade é dizer ao sistema em quais núcleos um programa (ou cada thread
#   dele) pode rodar. Há dois jeitos, usados em cenários diferentes:
#   - taskset -c <lista>: o processo inteiro só pode rodar nos núcleos da
#     lista, mas as threads continuam livres para migrar entre eles;
#   - OMP_PLACES + OMP_PROC_BIND: variáveis do OpenMP que prendem cada thread
#     a um núcleo específico (a thread 0 no 1º núcleo da lista, a 1 no 2º...).
#
# REGRAS POR CENÁRIO (Seção 3.7.1 da monografia; Hyper-Threading desligado,
# então 1 thread por núcleo)
#   linux-scheduler : sem afinidade; o escalonador do Linux escolhe entre os
#                     24 núcleos. A cpu_list só diz ao turbostat o que medir.
#   p-core only     : taskset -c <cpu_list> (só os P-cores, migração livre
#   e-core only       entre eles; só os E-cores, idem). A cpu_list deve
#                     conter todos os núcleos daquele tipo.
#   p-core pinned   : OMP_PLACES="{c1},{c2},..." e OMP_PROC_BIND=close: cada
#   e-core pinned     thread fica fixa em um núcleo da cpu_list. A cpu_list
#                     precisa ter exatamente tantos núcleos quanto threads.
#
# FUNÇÕES
#   build_affinity <scenario_name> <threads> <cpu_list>
#     Preenche 3 variáveis globais (não imprime nada) e retorna 0 (ok) ou 1
#     (cenário desconhecido ou cpu_list incoerente):
#       AFF_TASKSET_PREFIX  prefixo do comando (ex.: "taskset -c 0-7 ") ou ""
#       AFF_OMP_PLACES      valor de OMP_PLACES (ex.: "{0},{1},{2},{3}") ou ""
#       AFF_OMP_PROC_BIND   valor de OMP_PROC_BIND ("close") ou ""
#   affinity_describe
#     Texto legível da afinidade montada, para mensagens na tela.
#   _affinity_count_cores / _affinity_expand_cores
#     Auxiliares: contam e expandem uma cpu_list ("0-3,8" -> "0 1 2 3 8").
#
# QUEM USA
#   programs/*.sh, threadmap.sh e overhead.sh, com "source lib/affinity.sh".
#   É uma biblioteca: não é executada sozinha.
#
# EXEMPLO
#   source lib/affinity.sh
#   build_affinity "p-core pinned" 4 "0,1,2,3" || exit 1
#   OMP_NUM_THREADS=4 OMP_PLACES="$AFF_OMP_PLACES" OMP_PROC_BIND="$AFF_OMP_PROC_BIND" \
#       ${AFF_TASKSET_PREFIX}perf stat ... ./programa
# =============================================================================

# =============================================================================
# _affinity_count_cores <cpu_list> — conta quantos núcleos há na lista.
# Aceita "0,1,2,3", "0-7" ou misturas como "0-3,8,9". Ecoa -1 se a lista
# tiver um trecho inválido.
# =============================================================================
_affinity_count_cores() {
    local cpu_list="$1"
    local count=0
    local part
    local IFS=','
    for part in $cpu_list; do
        part="${part// /}"  # remove espaços
        [[ -z "$part" ]] && continue
        if [[ "$part" == *-* ]]; then
            # Intervalo "a-b"
            local a="${part%-*}" b="${part#*-}"
            if [[ "$a" =~ ^[0-9]+$ && "$b" =~ ^[0-9]+$ && "$b" -ge "$a" ]]; then
                count=$(( count + (b - a + 1) ))
            else
                echo "-1"; return  # formato inválido
            fi
        elif [[ "$part" =~ ^[0-9]+$ ]]; then
            count=$(( count + 1 ))
        else
            echo "-1"; return  # token inválido
        fi
    done
    echo "$count"
}

# =============================================================================
# _affinity_expand_cores <cpu_list> — lista os núcleos um a um, separados por
# espaço. Ex.: "0-3,8" -> "0 1 2 3 8". Usado para montar o OMP_PLACES.
# =============================================================================
_affinity_expand_cores() {
    local cpu_list="$1"
    local out=""
    local part
    local IFS=','
    for part in $cpu_list; do
        part="${part// /}"
        [[ -z "$part" ]] && continue
        if [[ "$part" == *-* ]]; then
            local a="${part%-*}" b="${part#*-}"
            local c
            for ((c=a; c<=b; c++)); do out="$out $c"; done
        else
            out="$out $part"
        fi
    done
    echo "${out# }"  # remove espaço inicial
}

# =============================================================================
# build_affinity <scenario_name> <threads> <cpu_list>
# Preenche AFF_TASKSET_PREFIX, AFF_OMP_PLACES e AFF_OMP_PROC_BIND conforme as
# regras do cabeçalho.
# =============================================================================
build_affinity() {
    local name="$1" threads="$2" cpu_list="$3"

    # Começa com as três variáveis vazias (nenhuma afinidade).
    AFF_TASKSET_PREFIX=""
    AFF_OMP_PLACES=""
    AFF_OMP_PROC_BIND=""

    case "$name" in
        "linux-scheduler")
            # Sem afinidade: o escalonador do Linux decide. Nada a configurar.
            # A cpu_list é usada só pelo turbostat, não aqui.
            return 0
            ;;

        "p-core only"|"e-core only")
            # Restringe o programa aos núcleos da lista (as threads migram
            # livremente entre eles). Usa o taskset com a lista exata do cenário.
            if [[ -z "$cpu_list" ]]; then
                echo "ERRO[affinity]: '$name' requer cpu_list não-vazio." >&2
                return 1
            fi
            local n; n=$(_affinity_count_cores "$cpu_list")
            if [[ "$n" -lt 1 ]]; then
                echo "ERRO[affinity]: cpu_list inválido para '$name': '$cpu_list'" >&2
                return 1
            fi
            AFF_TASKSET_PREFIX="taskset -c ${cpu_list} "
            return 0
            ;;

        "p-core pinned"|"e-core pinned")
            # Fixa cada thread em 1 núcleo. Exige coerência: o número de núcleos
            # da cpu_list deve ser igual ao de threads (Hyper-Threading desligado).
            if [[ -z "$cpu_list" ]]; then
                echo "ERRO[affinity]: '$name' requer cpu_list não-vazio." >&2
                return 1
            fi
            local n; n=$(_affinity_count_cores "$cpu_list")
            if [[ "$n" -lt 1 ]]; then
                echo "ERRO[affinity]: cpu_list inválido para '$name': '$cpu_list'" >&2
                return 1
            fi
            if [[ "$n" -ne "$threads" ]]; then
                echo "ERRO[affinity]: '$name' exige nº de cores == threads." >&2
                echo "                threads=$threads, cpu_list=\"$cpu_list\" ($n cores)." >&2
                echo "                No contexto do TCC (HT desabilitado) deve haver 1 thread por core." >&2
                return 1
            fi
            # Monta OMP_PLACES="{c1},{c2},..." na ordem da lista. Com
            # OMP_PROC_BIND=close, a thread 0 vai para {c1}, a 1 para {c2} etc.
            local cores; cores=$(_affinity_expand_cores "$cpu_list")
            local places="" c
            for c in $cores; do
                places="${places}{${c}},"
            done
            AFF_OMP_PLACES="${places%,}"   # remove vírgula final
            AFF_OMP_PROC_BIND="close"
            return 0
            ;;

        *)
            echo "ERRO[affinity]: scenario_name desconhecido: '$name'" >&2
            echo "                válidos: linux-scheduler | p-core only | e-core only | p-core pinned | e-core pinned" >&2
            return 1
            ;;
    esac
}

# =============================================================================
# affinity_describe — devolve uma descrição legível da afinidade montada,
# para mensagens na tela. Deve ser chamada DEPOIS de build_affinity.
# =============================================================================
affinity_describe() {
    if [[ -n "$AFF_TASKSET_PREFIX" ]]; then
        echo "taskset: ${AFF_TASKSET_PREFIX% }"
    elif [[ -n "$AFF_OMP_PLACES" ]]; then
        echo "OMP_PLACES=$AFF_OMP_PLACES OMP_PROC_BIND=$AFF_OMP_PROC_BIND"
    else
        echo "sem afinidade (scheduler livre)"
    fi
}
