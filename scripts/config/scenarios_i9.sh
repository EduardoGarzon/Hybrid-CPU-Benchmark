#!/bin/bash
# =============================================================================
# ARQUIVO:  config/scenarios_i9.sh
# FUNÇÃO:   declarar as 40 rotinas executadas no TCC, no Intel Core i9-14900K
#           (Tabela de rotinas, Seção 3.7.5 da monografia)
# =============================================================================
#
# COMO É USADO
#   Não é executado sozinho: é carregado ("source") pelos programs/*.sh e pelo
#   threadmap.sh DEPOIS de lib/scenarios_runtime.sh, que define a função
#   add_scenario. Cada linha add_scenario declara uma rotina; elas rodam na
#   ordem em que aparecem aqui. Escolhido com --scenarios scenarios_i9.sh.
#
#   add_scenario <id> <nome> <modo> <threads> <governor> <busy_filter> <busy_threshold> <cpu_list>
#
# ROTINA = cenário x número de threads x governor
#   5 cenários x 4 números de threads (1, 2, 4, 8) x 2 governors
#   (performance, powersave) = 40 rotinas por programa.
#
# OS 5 CENÁRIOS (Seção 3.7.1). O id identifica sempre o mesmo cenário, em
# qualquer número de threads e governor ("s03" é sempre P-cores Pinned):
#   s01 linux-scheduler  sem afinidade: o Linux escolhe entre os 24 núcleos
#   s02 p-core only      só P-cores, threads livres para migrar entre eles
#   s03 p-core pinned    cada thread fixa em um P-core
#   s04 e-core only      só E-cores, threads livres para migrar entre eles
#   s05 e-core pinned    cada thread fixa em um E-core
#   Como cada cenário vira um comando (taskset ou OMP_PLACES): lib/affinity.sh.
#
# NÚCLEOS DO i9-14900K (Hyper-Threading desligado; Seções 2.1.4 e 3.1)
#   P-cores: CPUs 0 a 7  (8 núcleos; turbo de até 5,6 GHz, ou 6,0 GHz com TVB)
#   E-cores: CPUs 8 a 23 (16 núcleos, em 4 grupos de 4; turbo de até 4,4 GHz)
#
# O QUE É A cpu_list EM CADA CENÁRIO
#   linux-scheduler : núcleos que o turbostat mede (o programa roda livre nos 24)
#   p-core only     : todos os P-cores, "0-7"
#   e-core only     : todos os E-cores, "8-23"
#   p-core pinned   : os N primeiros P-cores (N = threads), 1 thread por núcleo
#   e-core pinned   : os N primeiros E-cores (N = threads), 1 thread por núcleo
#
# FILTRO DE OCUPAÇÃO (busy_filter e busy_threshold; Seção 3.7.4)
#   linux-scheduler e "only": a cpu_list tem núcleos que podem ficar ociosos,
#     então o filtro fica ligado (busy_filter=1) com limiar de 50% de ocupação.
#   "pinned": cada thread tem exatamente um núcleo da cpu_list, então o filtro
#     fica desligado (busy_filter=0, busy_threshold=0).
#
# OBSERVAÇÃO
#   O modo é gravado como "2-Threads", "4-Threads" e "8-Threads" (com T
#   maiúsculo) nos CSVs; a Tabela de rotinas da monografia escreve "2-threads".
# =============================================================================

# =============================================================================
# 1 THREAD (SERIAL)
# =============================================================================
# Colunas: id  nome do cenário  modo  threads  governor  busy_filter  busy_threshold  cpu_list

# --- performance ---
add_scenario s01  "linux-scheduler"  serial  1  performance  1  50  "0-23"
add_scenario s02  "p-core only"      serial  1  performance  1  50  "0-7"
add_scenario s03  "p-core pinned"    serial  1  performance  0   0  "0"
add_scenario s04  "e-core only"      serial  1  performance  1  50  "8-23"
add_scenario s05  "e-core pinned"    serial  1  performance  0   0  "8"

# --- powersave ---
add_scenario s01  "linux-scheduler"  serial  1  powersave    1  50  "0-23"
add_scenario s02  "p-core only"      serial  1  powersave    1  50  "0-7"
add_scenario s03  "p-core pinned"    serial  1  powersave    0   0  "0"
add_scenario s04  "e-core only"      serial  1  powersave    1  50  "8-23"
add_scenario s05  "e-core pinned"    serial  1  powersave    0   0  "8"

# =============================================================================
# 2 THREADS
# =============================================================================

# --- performance ---
add_scenario s01  "linux-scheduler"  2-Threads  2  performance  1  50  "0-23"
add_scenario s02  "p-core only"      2-Threads  2  performance  1  50  "0-7"
add_scenario s03  "p-core pinned"    2-Threads  2  performance  0   0  "0,1"
add_scenario s04  "e-core only"      2-Threads  2  performance  1  50  "8-23"
add_scenario s05  "e-core pinned"    2-Threads  2  performance  0   0  "8,9"

# --- powersave ---
add_scenario s01  "linux-scheduler"  2-Threads  2  powersave    1  50  "0-23"
add_scenario s02  "p-core only"      2-Threads  2  powersave    1  50  "0-7"
add_scenario s03  "p-core pinned"    2-Threads  2  powersave    0   0  "0,1"
add_scenario s04  "e-core only"      2-Threads  2  powersave    1  50  "8-23"
add_scenario s05  "e-core pinned"    2-Threads  2  powersave    0   0  "8,9"

# =============================================================================
# 4 THREADS
# =============================================================================

# --- performance ---
add_scenario s01  "linux-scheduler"  4-Threads  4  performance  1  50  "0-23"
add_scenario s02  "p-core only"      4-Threads  4  performance  1  50  "0-7"
add_scenario s03  "p-core pinned"    4-Threads  4  performance  0   0  "0,1,2,3"
add_scenario s04  "e-core only"      4-Threads  4  performance  1  50  "8-23"
add_scenario s05  "e-core pinned"    4-Threads  4  performance  0   0  "8,9,10,11"

# --- powersave ---
add_scenario s01  "linux-scheduler"  4-Threads  4  powersave    1  50  "0-23"
add_scenario s02  "p-core only"      4-Threads  4  powersave    1  50  "0-7"
add_scenario s03  "p-core pinned"    4-Threads  4  powersave    0   0  "0,1,2,3"
add_scenario s04  "e-core only"      4-Threads  4  powersave    1  50  "8-23"
add_scenario s05  "e-core pinned"    4-Threads  4  powersave    0   0  "8,9,10,11"

# =============================================================================
# 8 THREADS
# =============================================================================

# --- performance ---
add_scenario s01  "linux-scheduler"  8-Threads  8  performance  1  50  "0-23"
add_scenario s02  "p-core only"      8-Threads  8  performance  1  50  "0-7"
add_scenario s03  "p-core pinned"    8-Threads  8  performance  0   0  "0,1,2,3,4,5,6,7"
add_scenario s04  "e-core only"      8-Threads  8  performance  1  50  "8-23"
add_scenario s05  "e-core pinned"    8-Threads  8  performance  0   0  "8,9,10,11,12,13,14,15"

# --- powersave ---
add_scenario s01  "linux-scheduler"  8-Threads  8  powersave    1  50  "0-23"
add_scenario s02  "p-core only"      8-Threads  8  powersave    1  50  "0-7"
add_scenario s03  "p-core pinned"    8-Threads  8  powersave    0   0  "0,1,2,3,4,5,6,7"
add_scenario s04  "e-core only"      8-Threads  8  powersave    1  50  "8-23"
add_scenario s05  "e-core pinned"    8-Threads  8  powersave    0   0  "8,9,10,11,12,13,14,15"
