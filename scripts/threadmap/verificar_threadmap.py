#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
ARQUIVO:  verificar_threadmap.py
FUNÇÃO:   conferir os dados de uma sessão do mapeamento de threads
          (gerada pelo threadmap.sh) antes de usá-los na análise

O QUE O SCRIPT CONFERE (para cada programa da sessão)
-----------------------------------------------------
  estrutura     os três CSVs existem e têm o cabeçalho e o nº de colunas certos
  horários      sem vírgula decimal e sempre crescentes dentro de cada rotina
  cobertura     as mesmas rotinas nos três arquivos e, se houver referência,
                todas as rotinas do arquivo de cenários
  núcleos       o turbostat monitorou exatamente os núcleos da rotina
  amostras      o observador e o turbostat têm quantidades de amostras parecidas
  lacunas       nenhuma amostra perdida na série do turbostat
  cruzamento    cada linha do observador tem uma linha do turbostat do mesmo
                núcleo com horário próximo (é o que permite juntar os dados)
  pinning       nos cenários Pinned, cada thread ficou no núcleo previsto
  threads       as threads numeradas exatamente de 0 a (threads - 1)
  energia       a energia somada da série do turbostat bate com o powercap
  exit_code     todas as execuções terminaram com código 0
  Também compara os programas entre si: todos devem ter as mesmas rotinas.
  Mostra um relatório por programa e, no fim, o resultado geral.

USO NO TCC
----------
Foi executado sobre as três sessões (cpu_thread_mapping,
memory_thread_mapping e io_thread_mapping).

DIFERENÇA PARA O summarize/tests/verificar.py
---------------------------------------------
Aquele valida a LÓGICA DE CÁLCULO do summarize: recalcula as estatísticas
de uma fixture sintética e compara com o pipeline. É teste de código, roda
sempre sobre os mesmos dados.

Este audita DADOS REAIS de uma sessão que acabou de rodar. A entrada é variável
(a pasta da sessão), o resultado depende da máquina naquele dia, e o uso
esperado é rodá-lo depois de cada uma das três sessões oficiais.

O que os dois têm em comum é a filosofia: implementação INDEPENDENTE, só com a
biblioteca padrão do Python. Nada de pandas, nada de importar código do
threadmap.sh. Se as duas implementações concordam, a concordância significa
alguma coisa. Consequência prática: roda em qualquer máquina, inclusive numa
cópia dos dados em outro computador.

Escrito para funcionar a partir do Python 3.8.

USO
---
    python3 threadmap/verificar_threadmap.py <pasta_da_sessao> [--scenarios <arquivo>]

Exemplos:
    python3 threadmap/verificar_threadmap.py ../outputs/cpu_thread_mapping
    python3 threadmap/verificar_threadmap.py ./cpu_thread_mapping --scenarios ./scenarios_i9.sh

Código de saída: 0 se tudo passou, 1 se alguma checagem falhou.

DE ONDE VEM A LISTA DE ROTINAS ESPERADAS
----------------------------------------
Duas fontes, nesta ordem:

1. A flag --scenarios, quando informada. Existe para o caso de a verificação
   ser feita em OUTRA máquina: o log guarda o caminho absoluto do arquivo de
   cenários, que não existe fora da máquina onde a sessão rodou.

2. O threadmap.log da própria sessão. É a fonte que não pode divergir dos
   dados, porque foi escrita pela mesma execução que os gerou. O log traz nome
   e caminho absoluto; se o caminho não existir, tenta o mesmo nome em
   ../config/ relativo a este script.

Se nenhuma das duas resolver, a checagem de cobertura contra o arquivo de
cenários é PULADA com aviso — as demais continuam, inclusive a comparação
cruzada entre programas, que pega o caso realista (uma rotina que falhou num
programa só) sem precisar de referência externa.

AS DUAS TOLERÂNCIAS QUE O VERIFICADOR CONHECE
---------------------------------------------
As duas vêm do modo como as ferramentas funcionam:

1. A amostra 1 do mapa não tem par no turbostat. O turbostat só emite a
   primeira linha depois de decorrido um intervalo completo, enquanto o
   observador começa imediatamente.

2. Na amostra 1 a thread 0 pode aparecer num núcleo fora da cpu_list, porque o
   campo 39 do /proc informa o ÚLTIMO núcleo em que a thread executou e o
   processo ainda não teve a máscara aplicada.

Por isso a amostra 1 é descartada das checagens de cruzamento, pinning e
núcleos. Órfã ou desvio grande em QUALQUER outra amostra é defeito.
"""
import bisect
import csv
import os
import re
import sys
from collections import defaultdict

# --- Tolerâncias --------------------------------------------------------------
# O casamento é por VIZINHO MAIS PRÓXIMO, então o desvio tem um teto estrutural
# de intervalo/2: assim que a deriva entre os dois laços passa de meio intervalo,
# o vizinho mais próximo deixa de ser a amostra anterior e passa a ser a
# seguinte, e o desvio volta a diminuir. Ele oscila em dente de serra entre 0 e
# intervalo/2 — nunca cresce sem limite.
#
# Por isso o limiar NÃO pode ser intervalo/2: seria o teto do comportamento
# correto, e qualquer rotina longa o bastante para a deriva acumular meio
# intervalo geraria falso positivo. Com deriva medida de 0,3 a 4,4 ms por
# amostra, isso acontece por volta da amostra 115 no pior caso.
#
# O limiar fica em 0,75 do intervalo: acima do teto estrutural (0,50) e abaixo
# do que uma amostra perdida no turbostat produziria (1,00).
FATOR_DESVIO = 0.75     # múltiplo do intervalo de amostragem medido
FATOR_LACUNA = 1.75     # buraco na série do turbostat = amostra perdida
DIF_ENERGIA_PCT = 2.0   # diferença aceitável turbostat x powercap, em %
DIF_AMOSTRAS = 2        # diferença aceitável na contagem de amostras

COLS_MAP = ["scenario_id", "scenario_name", "mode", "threads", "governor",
            "cpu_list", "run", "sample", "timestamp", "tid", "thread_num",
            "cpu_id", "state"]
COLS_TS = ["scenario_id", "scenario_name", "mode", "threads", "governor",
           "cpu_list", "run", "sample", "timestamp", "cpu_id", "bzy_mhz",
           "busy_pct", "core_temp_c", "core_thr", "temp_pkg_c", "pkg_watt",
           "cor_watt"]
COLS_EN = ["scenario_id", "scenario_name", "mode", "threads", "governor",
           "cpu_list", "run", "t_start", "t_end", "wall_time_s",
           "energy_pkg_j", "energy_cores_j", "exit_code"]


# =============================================================================
# Leitura
# =============================================================================
def ler_csv(caminho, cols_esperadas):
    """Devolve (linhas, problemas). Valida o cabeçalho e o nº de campos."""
    problemas = []
    if not os.path.isfile(caminho):
        return None, ["arquivo ausente: %s" % os.path.basename(caminho)]
    with open(caminho, newline="", encoding="utf-8", errors="replace") as f:
        bruto = list(csv.reader(f))
    if not bruto:
        return None, ["arquivo vazio: %s" % os.path.basename(caminho)]

    hdr = [c.strip() for c in bruto[0]]
    if hdr != cols_esperadas:
        problemas.append("cabeçalho inesperado em %s" % os.path.basename(caminho))
        problemas.append("  esperado: %s" % ",".join(cols_esperadas))
        problemas.append("  obtido  : %s" % ",".join(hdr))
        return None, problemas

    linhas = []
    for i, r in enumerate(bruto[1:], start=2):
        if not r:
            continue
        if len(r) != len(hdr):
            problemas.append("linha %d de %s tem %d campos (esperado %d)"
                             % (i, os.path.basename(caminho), len(r), len(hdr)))
            continue
        linhas.append(dict(zip(hdr, r)))
    return linhas, problemas


def achar_arquivo_cenarios(pasta_sessao):
    """
    Lê o threadmap.log da sessão e resolve o arquivo de cenários usado.

    O log traz nome e caminho absoluto. Tenta o caminho absoluto primeiro; se
    não existir (dados copiados para outra máquina), tenta o mesmo nome em
    ../config/ relativo a este script. Devolve (caminho, aviso).
    """
    log = os.path.join(pasta_sessao, "threadmap.log")
    if not os.path.isfile(log):
        return None, "threadmap.log não encontrado na pasta da sessão"

    alvo = None
    padrao = re.compile(r"Arquivo cen[aá]rios\s*:\s*(\S+)\s*\((.+?)\)\s*$")
    with open(log, encoding="utf-8", errors="replace") as f:
        for linha in f:
            m = padrao.search(linha.rstrip())
            if m:
                alvo = (m.group(1), m.group(2))
                break
    if alvo is None:
        return None, "threadmap.log não registra o arquivo de cenários"

    nome, caminho = alvo
    if os.path.isfile(caminho):
        return caminho, None

    aqui = os.path.dirname(os.path.abspath(__file__))
    alt = os.path.join(os.path.dirname(aqui), "config", nome)
    if os.path.isfile(alt):
        return alt, None
    return None, ("o log aponta para '%s', que não existe nesta máquina "
                  "(use --scenarios para indicar o arquivo)" % caminho)


def ler_cenarios(caminho):
    """
    Extrai as rotinas das chamadas add_scenario do arquivo .sh.

    Não interpreta bash: casa a linha por regex e separa os argumentos
    respeitando aspas, que é o suficiente para a assinatura fixa
    add_scenario <id> <nome> <mode> <threads> <governor> <bf> <bt> <cpu_list>.
    """
    rotinas = []
    tok = re.compile(r'"([^"]*)"|(\S+)')
    with open(caminho, encoding="utf-8", errors="replace") as f:
        for linha in f:
            linha = linha.strip()
            if not linha.startswith("add_scenario"):
                continue
            args = [a or b for a, b in tok.findall(linha)][1:]
            if len(args) < 8:
                continue
            rotinas.append((args[0], args[3], args[4]))  # id, threads, governor
    return rotinas


def expandir_cpu_list(txt):
    """'0-7' -> {0..7}; '8,9,10' -> {8,9,10}; '0' -> {0}."""
    out = set()
    for parte in txt.split(","):
        parte = parte.strip()
        if not parte:
            continue
        if "-" in parte:
            a, b = parte.split("-", 1)
            out.update(range(int(a), int(b) + 1))
        else:
            out.add(int(parte))
    return out


def num(v):
    """float ou None para N/A e vazio."""
    if v is None:
        return None
    v = v.strip()
    if v in ("", "N/A"):
        return None
    try:
        return float(v)
    except ValueError:
        return None


def chave(r):
    return (r["scenario_id"], r["threads"], r["governor"], r["run"])


def rotulo(k):
    return "%s | %s thr | %s | run %s" % (k[0], k[1], k[2], k[3])


# =============================================================================
# Checagens
# =============================================================================
def chk_timestamps(mapa, ts):
    """Sem vírgula decimal (aparece se o idioma do sistema usar vírgula) e
    sempre crescentes dentro da rotina."""
    falhas = []
    for nome, linhas in (("raw_map", mapa), ("raw_turbostat_map", ts)):
        virg = [r for r in linhas if "," in r["timestamp"]]
        if virg:
            falhas.append("%s: %d timestamps com vírgula decimal "
                          "(locale não aplicado)" % (nome, len(virg)))
        por_rotina = defaultdict(list)
        for r in linhas:
            t = num(r["timestamp"])
            if t is not None:
                por_rotina[chave(r)].append(t)
        for k, v in por_rotina.items():
            if v != sorted(v):
                falhas.append("%s: timestamps não monotônicos em %s "
                              "(relógio ajustado durante a sessão?)" % (nome, rotulo(k)))
    return falhas


def chk_cobertura(mapa, ts, en, esperadas):
    """Rotinas presentes nos três arquivos e, se houver referência, contra ela."""
    falhas = []
    k_map = set(chave(r) for r in mapa)
    k_ts = set(chave(r) for r in ts)
    k_en = set(chave(r) for r in en)

    for a, b, na, nb in ((k_map, k_ts, "raw_map", "raw_turbostat_map"),
                         (k_map, k_en, "raw_map", "energy_map")):
        for k in sorted(a - b):
            falhas.append("rotina em %s mas ausente em %s: %s" % (na, nb, rotulo(k)))
        for k in sorted(b - a):
            falhas.append("rotina em %s mas ausente em %s: %s" % (nb, na, rotulo(k)))

    if esperadas is not None:
        vistas = set((k[0], k[1], k[2]) for k in k_en)
        for e in esperadas:
            if e not in vistas:
                falhas.append("rotina do arquivo de cenários ausente nos dados: "
                              "%s | %s thr | %s" % e)
    return falhas, len(k_en)


def chk_nucleos(ts):
    """O turbostat monitorou exatamente os núcleos da cpu_list da rotina."""
    falhas = []
    por = defaultdict(set)
    cpul = {}
    for r in ts:
        if int(r["sample"]) == 1:
            continue
        k = chave(r)
        por[k].add(int(r["cpu_id"]))
        cpul[k] = r["cpu_list"]
    for k, vistos in sorted(por.items()):
        esperado = expandir_cpu_list(cpul[k])
        if vistos != esperado:
            falhas.append("%s: turbostat mediu %s, cpu_list é %s"
                          % (rotulo(k), sorted(vistos), sorted(esperado)))
    return falhas


def chk_amostras(mapa, ts):
    """Contagem de amostras dos dois laços não pode divergir muito."""
    falhas = []
    a = defaultdict(set)
    b = defaultdict(set)
    for r in mapa:
        a[chave(r)].add(int(r["sample"]))
    for r in ts:
        b[chave(r)].add(int(r["sample"]))
    for k in sorted(set(a) & set(b)):
        d = abs(len(a[k]) - len(b[k]))
        if d > DIF_AMOSTRAS:
            falhas.append("%s: observador %d amostras, turbostat %d (diferença %d)"
                          % (rotulo(k), len(a[k]), len(b[k]), d))
    return falhas


def _intervalo_por_rotina(ts):
    """
    Intervalo de amostragem real de cada rotina, pela mediana das diferenças
    entre amostras consecutivas do turbostat. Medido em vez de assumido: se um
    dia o SAMPLE_INTERVAL mudar, as tolerâncias acompanham sozinhas.
    """
    marcos = defaultdict(dict)
    for r in ts:
        t = num(r["timestamp"])
        if t is None:
            continue
        s = int(r["sample"])
        k = chave(r)
        if s not in marcos[k]:
            marcos[k][s] = t

    out = {}
    for k, d in marcos.items():
        pontos = [d[s] for s in sorted(d)]
        deltas = sorted(pontos[i + 1] - pontos[i] for i in range(len(pontos) - 1))
        out[k] = deltas[len(deltas) // 2] if deltas else 1.0
    return out


def chk_lacunas(ts, intervalos):
    """
    Buracos na série do turbostat: duas amostras consecutivas separadas por
    mais de FATOR_LACUNA intervalos significam amostra perdida.

    É a checagem DIRETA daquilo que o desvio do cruzamento tentava detectar de
    forma indireta. Como o desvio tem teto estrutural, ele nunca conseguiria
    denunciar uma lacuna sozinho — este teste sim.
    """
    falhas = []
    marcos = defaultdict(dict)
    for r in ts:
        t = num(r["timestamp"])
        if t is None:
            continue
        s = int(r["sample"])
        k = chave(r)
        if s not in marcos[k]:
            marcos[k][s] = t

    for k, d in sorted(marcos.items()):
        iv = intervalos.get(k, 1.0)
        amostras = sorted(d)
        for i in range(len(amostras) - 1):
            dt = d[amostras[i + 1]] - d[amostras[i]]
            if dt > FATOR_LACUNA * iv:
                falhas.append("%s: lacuna de %.2f s entre as amostras %d e %d "
                              "(intervalo é %.2f s)"
                              % (rotulo(k), dt, amostras[i], amostras[i + 1], iv))
    return falhas


def chk_cruzamento(mapa, ts, intervalos):
    """
    O coração: cada linha do mapa tem linha de turbostat da mesma rotina e
    mesmo núcleo, com desvio temporal dentro da tolerância.

    A amostra 1 é excluída: por construção não há dado térmico contemporâneo
    a ela (ver docstring do módulo).

    O limiar é FATOR_DESVIO vezes o intervalo daquela rotina, e não um valor
    absoluto. Ver o comentário das tolerâncias, no topo: o desvio tem teto
    estrutural em metade do intervalo, então reprovar nesse teto seria reprovar
    o comportamento correto.
    """
    idx = defaultdict(list)
    for r in ts:
        t = num(r["timestamp"])
        if t is not None:
            idx[chave(r) + (r["cpu_id"],)].append(t)
    for k in idx:
        idx[k].sort()

    falhas = []
    casadas = 0
    total = 0
    orfas_s1 = 0
    pior = 0.0
    pior_rel = 0.0
    for r in mapa:
        if int(r["sample"]) == 1:
            continue
        total += 1
        k = chave(r)
        t = num(r["timestamp"])
        arr = idx.get(k + (r["cpu_id"],))
        if t is None:
            falhas.append("%s: timestamp inválido no raw_map" % rotulo(k))
            continue
        if not arr:
            falhas.append("%s: amostra %s, thread %s no núcleo %s sem dado de "
                          "turbostat" % (rotulo(k), r["sample"],
                                         r["thread_num"], r["cpu_id"]))
            continue
        i = bisect.bisect_left(arr, t)
        cand = [arr[j] for j in (i - 1, i) if 0 <= j < len(arr)]
        d = min(abs(c - t) for c in cand)
        iv = intervalos.get(k, 1.0)
        pior = max(pior, d)
        pior_rel = max(pior_rel, d / (iv / 2.0) if iv else 0.0)
        if d > FATOR_DESVIO * iv:
            falhas.append("%s: amostra %s, núcleo %s com desvio de %.3f s "
                          "(limite %.3f s)"
                          % (rotulo(k), r["sample"], r["cpu_id"],
                             d, FATOR_DESVIO * iv))
        else:
            casadas += 1

    for r in mapa:
        if int(r["sample"]) == 1 and not idx.get(chave(r) + (r["cpu_id"],)):
            orfas_s1 += 1
    return falhas, casadas, total, pior, pior_rel, orfas_s1


def chk_pinning(mapa):
    """
    Conferência automática do método.

    Nos cenários pinados sabemos de antemão onde cada thread tem de estar: a
    thread N ocupa o N-ésimo núcleo da cpu_list. Se a numeração das threads ou
    a afinidade quebrarem em qualquer ponto de qualquer programa, aparece aqui.
    """
    falhas = []
    rotinas = 0
    por = defaultdict(list)
    for r in mapa:
        if "pinned" in r["scenario_name"].lower() and int(r["sample"]) != 1:
            por[chave(r)].append(r)

    for k, linhas in sorted(por.items()):
        rotinas += 1
        ordem = [x.strip() for x in linhas[0]["cpu_list"].split(",") if x.strip()]
        alvo = []
        for parte in ordem:
            if "-" in parte:
                a, b = parte.split("-", 1)
                alvo.extend(range(int(a), int(b) + 1))
            else:
                alvo.append(int(parte))
        vistos = defaultdict(set)
        for r in linhas:
            vistos[int(r["thread_num"])].add(int(r["cpu_id"]))
        for n in sorted(vistos):
            if n >= len(alvo):
                falhas.append("%s: thread %d além da cpu_list (%d núcleos)"
                              % (rotulo(k), n, len(alvo)))
                continue
            if vistos[n] != {alvo[n]}:
                falhas.append("%s: thread %d apareceu em %s, esperado apenas %d"
                              % (rotulo(k), n, sorted(vistos[n]), alvo[n]))
    return falhas, rotinas


def chk_threads(mapa):
    """
    O conjunto de thread_num tem de ser exatamente {0, 1, ..., threads-1}.

    Checar só a CONTAGEM não basta: um conjunto {0,1,2,3,4,5,6,9} tem oito
    elementos e passaria, embora indique numeração furada. Nos cenários pinados
    o chk_pinning pegaria isso, mas nos demais (linux-scheduler, *-only) não
    haveria nada olhando — daí a comparação por conjunto.
    """
    falhas = []
    por = defaultdict(set)
    esperado = {}
    for r in mapa:
        if int(r["sample"]) == 1:
            continue
        k = chave(r)
        por[k].add(int(r["thread_num"]))
        esperado[k] = int(r["threads"])
    for k in sorted(por):
        alvo = set(range(esperado[k]))
        if por[k] == alvo:
            continue
        faltando = sorted(alvo - por[k])
        sobrando = sorted(por[k] - alvo)
        det = []
        if faltando:
            det.append("não apareceram: %s" % faltando)
        if sobrando:
            det.append("inesperadas: %s" % sobrando)
        falhas.append("%s: esperado thread_num 0..%d, %s"
                      % (rotulo(k), esperado[k] - 1, "; ".join(det)))
    return falhas


def chk_energia(ts, en):
    """
    Validação cruzada: a integral da potência do turbostat contra o total do
    powercap. São o MESMO contador RAPL lido por dois caminhos, então têm de
    concordar.
    """
    falhas = []
    amostras = {}
    for r in ts:
        k = chave(r) + (int(r["sample"]),)
        if k not in amostras:
            amostras[k] = r
    por = defaultdict(list)
    for k, r in amostras.items():
        por[k[:4]].append((num(r["timestamp"]), num(r["pkg_watt"])))

    pior = 0.0
    for e in en:
        k = chave(e)
        pontos = sorted(p for p in por.get(k, []) if p[0] is not None and p[1] is not None)
        pc = num(e["energy_pkg_j"])
        if pc is None or pc <= 0 or len(pontos) < 2:
            continue
        dts = [pontos[i + 1][0] - pontos[i][0] for i in range(len(pontos) - 1)]
        dts.sort()
        dt_tipico = dts[len(dts) // 2]
        integral = 0.0
        for i, (t, w) in enumerate(pontos):
            dt = pontos[i + 1][0] - t if i + 1 < len(pontos) else dt_tipico
            integral += w * dt
        dif = (integral - pc) / pc * 100.0
        pior = max(pior, abs(dif))
        if abs(dif) > DIF_ENERGIA_PCT:
            falhas.append("%s: turbostat %.1f J x powercap %.1f J (%+.1f %%)"
                          % (rotulo(k), integral, pc, dif))
    return falhas, pior


def chk_exit(en):
    return ["%s: exit_code %s" % (rotulo(chave(e)), e["exit_code"])
            for e in en if e["exit_code"].strip() not in ("0",)]


# =============================================================================
# Programa
# =============================================================================
def verificar_programa(pasta, prog, esperadas):
    base = os.path.join(pasta, "threadmap_%s" % prog)
    mapa, p1 = ler_csv(os.path.join(base, "raw_map_%s.csv" % prog), COLS_MAP)
    ts, p2 = ler_csv(os.path.join(base, "raw_turbostat_map_%s.csv" % prog), COLS_TS)
    en, p3 = ler_csv(os.path.join(base, "energy_map_%s.csv" % prog), COLS_EN)

    estrut = p1 + p2 + p3
    if mapa is None or ts is None or en is None:
        return {"prog": prog, "fatal": True, "falhas": {"estrutura": estrut}}

    falhas = {}
    if estrut:
        falhas["estrutura"] = estrut

    f = chk_timestamps(mapa, ts)
    if f:
        falhas["timestamps"] = f

    f, n_rot = chk_cobertura(mapa, ts, en, esperadas)
    if f:
        falhas["cobertura"] = f

    f = chk_nucleos(ts)
    if f:
        falhas["núcleos"] = f

    f = chk_amostras(mapa, ts)
    if f:
        falhas["amostras"] = f

    intervalos = _intervalo_por_rotina(ts)

    f = chk_lacunas(ts, intervalos)
    if f:
        falhas["lacunas"] = f

    f, casadas, total, pior_d, pior_rel, orfas_s1 = chk_cruzamento(mapa, ts, intervalos)
    if f:
        falhas["cruzamento"] = f

    f, n_pin = chk_pinning(mapa)
    if f:
        falhas["pinning"] = f

    f = chk_threads(mapa)
    if f:
        falhas["threads"] = f

    f, pior_e = chk_energia(ts, en)
    if f:
        falhas["energia"] = f

    f = chk_exit(en)
    if f:
        falhas["exit_code"] = f

    return {"prog": prog, "fatal": False, "falhas": falhas,
            "rotinas": n_rot, "casadas": casadas, "total": total,
            "pinadas": n_pin, "pior_desvio": pior_d, "pior_rel": pior_rel,
            "pior_energia": pior_e,
            "orfas_s1": orfas_s1, "linhas_map": len(mapa), "linhas_ts": len(ts)}


def parse_args(argv):
    """
    Parser manual, e não argparse, para que as mensagens de erro saiam em
    português junto com o resto da saída. Devolve (pasta, cenarios, erro).
    """
    pasta = None
    cen = None
    i = 1
    while i < len(argv):
        a = argv[i]
        if a in ("-h", "--help"):
            return None, None, "help"
        if a == "--scenarios":
            if i + 1 >= len(argv) or argv[i + 1].startswith("--"):
                return None, None, "a flag --scenarios exige o caminho de um arquivo"
            cen = argv[i + 1]
            i += 2
            continue
        if a.startswith("-"):
            return None, None, "flag desconhecida: %s" % a
        if pasta is not None:
            return None, None, "informe apenas uma pasta de sessão"
        pasta = a
        i += 1
    if pasta is None:
        return None, None, "informe a pasta da sessão"
    return pasta, cen, None


def main():
    pasta, cen_arg, erro = parse_args(sys.argv)
    if erro == "help":
        print(__doc__.strip())
        return 0
    if erro:
        print("ERRO: %s" % erro)
        print("")
        print("Uso: python3 verificar_threadmap.py <pasta_da_sessao> "
              "[--scenarios <arquivo>]")
        return 2

    pasta = os.path.abspath(pasta)
    if not os.path.isdir(pasta):
        print("ERRO: pasta não encontrada: %s" % pasta)
        return 2

    progs = sorted(d[len("threadmap_"):] for d in os.listdir(pasta)
                   if d.startswith("threadmap_") and
                   os.path.isdir(os.path.join(pasta, d)))
    if not progs:
        print("ERRO: nenhuma pasta threadmap_<prog>/ em %s" % pasta)
        return 2

    # --- Resolução do arquivo de cenários: --scenarios vence o log ---
    # Validado antes do cabeçalho: um caminho errado é erro de uso, e não faz
    # sentido abrir o relatório da sessão para depois abortar.
    if cen_arg is not None:
        caminho_cen = os.path.abspath(cen_arg)
        if not os.path.isfile(caminho_cen):
            print("ERRO: arquivo de cenários não encontrado: %s" % caminho_cen)
            return 2
        origem = "--scenarios"
        aviso = None

    print("=" * 78)
    print("Verificação de sessão de mapeamento de threads")
    print("=" * 78)
    print("Sessão   : %s" % pasta)
    print("Programas: %s" % ", ".join(progs))

    if cen_arg is None:
        caminho_cen, aviso = achar_arquivo_cenarios(pasta)
        origem = "threadmap.log"

    esperadas = None
    if caminho_cen:
        esperadas = ler_cenarios(caminho_cen)
        if not esperadas:
            print("Cenários : %s" % caminho_cen)
            print("           AVISO: nenhuma chamada add_scenario encontrada "
                  "no arquivo.")
            print("           A cobertura contra o arquivo será pulada.")
            esperadas = None
        else:
            print("Cenários : %s" % caminho_cen)
            print("           %d rotinas, via %s" % (len(esperadas), origem))
    else:
        print("Cenários : INDISPONÍVEL — %s" % aviso)
        print("           A cobertura contra o arquivo de cenários será pulada.")
        print("           As demais checagens seguem, inclusive a comparação")
        print("           entre programas, que pega o caso realista.")
    print("-" * 78)

    resultados = [verificar_programa(pasta, p, esperadas) for p in progs]

    # Comparação cruzada: todos os programas rodam as mesmas rotinas.
    conjuntos = {}
    for r in resultados:
        if not r["fatal"]:
            conjuntos[r["prog"]] = r.get("rotinas", 0)
    if len(set(conjuntos.values())) > 1:
        print("ALERTA: os programas não têm o mesmo número de rotinas -> %s"
              % conjuntos)
        print("-" * 78)

    houve_falha = False
    for r in resultados:
        if r["fatal"]:
            houve_falha = True
            print("  %-8s FALHA (arquivos ilegíveis)" % r["prog"])
            for d in r["falhas"]["estrutura"]:
                print("     %s" % d)
            continue
        ok = not r["falhas"]
        houve_falha = houve_falha or not ok
        print("  %-8s rotinas %-3d | cruzamento %d/%d | pinadas %-3d | "
              "desvio máx %.3fs (%.0f%% do teto) | energia máx %.1f%%   %s"
              % (r["prog"], r["rotinas"], r["casadas"], r["total"],
                 r["pinadas"], r["pior_desvio"], 100.0 * r["pior_rel"],
                 r["pior_energia"], "OK" if ok else "FALHA"))
        print("           linhas: %d no mapa, %d no turbostat | "
              "órfãs na amostra 1 (esperado): %d"
              % (r["linhas_map"], r["linhas_ts"], r["orfas_s1"]))
        for nome, ds in r["falhas"].items():
            print("     [%s] %d ocorrência(s):" % (nome, len(ds)))
            for d in ds[:10]:
                print("        %s" % d)
            if len(ds) > 10:
                print("        ... e mais %d" % (len(ds) - 10))

    print("=" * 78)
    if houve_falha:
        print("RESULTADO: há falhas. Os dados NÃO estão prontos para os gráficos.")
        return 1
    print("RESULTADO: sessão íntegra. Mapa e turbostat sincronizados em todas")
    print("as rotinas; numeração de threads e afinidade confirmadas nos")
    print("cenários pinados; energia coerente entre turbostat e powercap.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
