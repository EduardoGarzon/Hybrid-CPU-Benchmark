/*************************************************************************
  ARQUIVO:    c_bfs.c
  PROGRAMA:   BFS (Breadth-First Search — busca em largura em grafo)
  VERSÃO:     1.1 (2025)

  FONTE DO ALGORITMO
    Desenvolvido para o TCC por Luiz Eduardo Garzon de Oliveira, com apoio
    da ferramenta de inteligência artificial Claude Opus 4.7 (Anthropic),
    porque nenhuma implementação pública atendeu aos requisitos dos
    experimentos (Seção 3.3 da monografia). O algoritmo é a busca em
    largura clássica, na versão paralela síncrona por nível, descrita na
    literatura de computação de alto desempenho (HENNESSY; PATTERSON, 2017).
    Grafo de entrada: road_usa.mtx, da SuiteSparse Matrix Collection
    (https://sparse.tamu.edu/DIMACS10/road_usa).

  O QUE O PROGRAMA FAZ
    Um grafo é um conjunto de vértices (pontos) ligados por arestas
    (ligações). No road_usa, os vértices são cruzamentos e as arestas são
    trechos de estrada dos Estados Unidos.
    A busca em largura parte de um vértice de origem (aqui, o vértice 0) e
    visita os vértices em camadas, chamadas níveis: primeiro os vizinhos
    diretos da origem (nível 1), depois os vizinhos desses (nível 2), e
    assim por diante, até alcançar todos os vértices acessíveis. Para cada
    vértice, guarda o nível em que ele foi alcançado (vetor dist).
    O programa repete a busca completa nruns vezes e informa quantos
    vértices foram alcançados.
    Antes da busca, lê o grafo de um arquivo de texto no formato Matrix
    Market (.mtx) e o converte para o formato CSR.

  FORMATO CSR (Compressed Sparse Row)
    O grafo é guardado em dois vetores:
      row_ptr[NV+1] : posição onde começa a lista de vizinhos de cada
                      vértice. Os vizinhos do vértice u estão nas posições
                      row_ptr[u] até row_ptr[u+1]-1 de col_idx;
      col_idx[NE]   : número de cada vizinho.
    (NV = número de vértices; NE = número de arestas.)

  FORMATO DO ARQUIVO DE ENTRADA (Matrix Market, .mtx)
    Arquivo de texto com uma linha de cabeçalho, linhas de comentário
    (iniciadas por %), uma linha com as dimensões e uma linha por aresta
    ("origem destino", às vezes seguido de um valor, que é ignorado). O
    programa aceita arquivos real, integer ou pattern (só posições). Em
    grafos simétricos, o arquivo guarda cada ligação uma única vez, e o
    programa a armazena nos dois sentidos (u->v e v->u). Os índices do
    arquivo começam em 1 e são convertidos para começar em 0, como em C.

  PERFIL DE USO DE RECURSOS
    Classificado no TCC como memory-bound: o tempo de execução é limitado
    pela espera por dados da memória, e não pelos cálculos.

  NATUREZA DOS CÁLCULOS
    Operações com números inteiros e comparações, sem ponto flutuante.

  NATUREZA DO ACESSO AOS DADOS
    Acesso indireto: os vizinhos de cada vértice são encontrados pelos
    índices guardados no grafo, então as posições lidas da memória dependem
    da estrutura do grafo, e não de uma ordem fixa. Isso dificulta que o
    processador antecipe quais dados vai precisar.
    Com road_usa.mtx, o grafo e os vetores de distâncias e de fronteiras
    ocupam cerca de 677 MB, cerca de 19 vezes os 36 MB da cache L3 do
    i9-14900K (a maior memória rápida dentro do processador). Por isso,
    a maior parte dos dados precisa ser buscada na memória principal (RAM).

  TIPO DE PARALELISMO
    Paralelismo de dados com OpenMP, síncrono por nível:
      - a fronteira é a lista de vértices do nível atual. Os vértices da
        fronteira são divididos entre as threads (linhas de execução, cada
        uma rodando em um núcleo do processador) com
        schedule(dynamic,64): as threads pegam blocos de 64 vértices
        conforme vão ficando livres;
      - cada thread percorre os vizinhos dos seus vértices. Para marcar um
        vizinho como visitado, usa uma operação atômica (indivisível),
        que garante que só uma thread consiga marcá-lo, mesmo que várias
        tentem ao mesmo tempo. Assim, nenhum vértice entra duas vezes na
        próxima fronteira;
      - ao fim de cada nível há uma barreira implícita: o próximo nível só
        começa depois que todas as threads terminam o atual.
    O número de threads é definido pela variável de ambiente
    OMP_NUM_THREADS.

  COMPILAÇÃO (a partir desta pasta; usa a biblioteca OmpSCR em Benchmark/ompscr)
    gcc -O2 -fopenmp -I../../../ompscr/include -o c_bfs c_bfs.c \
        ../../../ompscr/lib/libOmpSCR.a -lm

  USO
    OMP_NUM_THREADS=<threads> ./c_bfs <graph_file> <nruns>
      graph_file : arquivo do grafo no formato Matrix Market
                   (padrão road_usa.mtx)
      nruns      : número de buscas completas (inteiro; padrão 5)
    Exemplo: OMP_NUM_THREADS=8 ./c_bfs road_usa.mtx 200

  SAÍDAS (na tela)
    - Número de vértices e de arestas do grafo lido e memória ocupada (MB).
    - Relatório da biblioteca OmpSCR (função OSCR_report), com o tempo do
      temporizador "Total_time".
    - Uma linha final com número de threads, arquivo, número de vértices
      (NV), número de arestas (NE), nruns, número de vértices alcançados
      (REACHABLE, usado para conferir o resultado) e tempo, em segundos.
    O tempo cobre só as nruns buscas. A leitura do arquivo e uma primeira
    busca de aquecimento ficam de fora. No TCC, o tempo analisado não foi
    este: os scripts mediram o tempo total do processo com o perf (coluna
    wall_time_s), que inclui a leitura do grafo.

  PARÂMETROS USADOS NO TCC
    graph_file = road_usa.mtx (23.947.347 vértices e 57.708.624 arestas,
    contando cada ligação nos dois sentidos) e nruns = 200 (definidos em
    Benchmark/scripts/programs/mem_bfs.sh).
**************************************************************************/

#include "OmpSCR.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>

#define NUM_ARGS   2
#define NUM_TIMERS 1

/* ----------------------------------------------------------------------- */
/* Estrutura do grafo no formato CSR                                        */
/* row_ptr usa long porque as posições acumuladas das arestas podem passar  */
/* do maior valor de um int. col_idx continua int, pois os números dos      */
/* vértices do road_usa cabem em um int.                                    */
/* ----------------------------------------------------------------------- */
typedef struct {
  int   nv;       /* número de vértices                       */
  long  ne;       /* número de arestas, contando cada sentido   */
  long *row_ptr;  /* row_ptr[nv+1]: início da lista de vizinhos */
  int  *col_idx;  /* col_idx[ne]:   número de cada vizinho      */
} CSRGraph;

/* ----------------------------------------------------------------------- */
/* Lê um arquivo Matrix Market e monta o grafo no formato CSR.              */
/* Em grafos simétricos, cada ligação é guardada nos dois sentidos          */
/* (u->v e v->u).                                                           */
/* A leitura é feita em duas etapas: primeiro as arestas são guardadas em   */
/* formato COO (uma lista de pares origem, destino) e depois convertidas    */
/* para CSR.                                                                */
/* ----------------------------------------------------------------------- */
static CSRGraph* read_graph_mm(const char *filename) {
  FILE *f = fopen(filename, "r");
  if (!f) {
    fprintf(stderr, "Error: cannot open '%s'\n", filename);
    exit(1);
  }

  char banner[1024];
  if (!fgets(banner, sizeof(banner), f)) {
    fprintf(stderr, "Error: empty file\n"); exit(1);
  }
  int is_symmetric = (strstr(banner, "symmetric") != NULL ||
                      strstr(banner, "Symmetric") != NULL);
  int is_pattern   = (strstr(banner, "pattern")   != NULL ||
                      strstr(banner, "Pattern")    != NULL);

  /* Pula as linhas de comentário */
  char line[1024];
  do {
    if (!fgets(line, sizeof(line), f)) {
      fprintf(stderr, "Error: unexpected EOF in header\n"); exit(1);
    }
  } while (line[0] == '%');

  int  nv, nc;
  long ne_file;
  if (sscanf(line, "%d %d %ld", &nv, &nc, &ne_file) != 3) {
    fprintf(stderr, "Error: bad dimension line\n"); exit(1);
  }

  /* Reserva espaço para o pior caso: o dobro das arestas, se simétrico */
  long ne_alloc = is_symmetric ? ne_file * 2L : ne_file;
  int *src = (int *)malloc(ne_alloc * sizeof(int));
  int *dst = (int *)malloc(ne_alloc * sizeof(int));
  if (!src || !dst) {
    fprintf(stderr, "Error: COO allocation failed (%ld entries)\n", ne_alloc);
    exit(1);
  }

  long ne_read = 0;
  for (long k = 0; k < ne_file; k++) {
    int u, v;
    if (is_pattern) {
      if (fscanf(f, "%d %d", &u, &v) != 2) {
        fprintf(stderr, "Error: bad entry %ld\n", k); exit(1);
      }
    } else {
      double w;
      if (fscanf(f, "%d %d %lf", &u, &v, &w) != 3) {
        fprintf(stderr, "Error: bad entry %ld\n", k); exit(1);
      }
    }
    u--; v--;  /* índices do arquivo começam em 1; em C, começam em 0 */

    src[ne_read] = u; dst[ne_read] = v; ne_read++;
    if (is_symmetric && u != v) {
      src[ne_read] = v; dst[ne_read] = u; ne_read++;
    }
  }
  fclose(f);

  /* Converte de COO para CSR */
  CSRGraph *g  = (CSRGraph *)malloc(sizeof(CSRGraph));
  g->nv        = nv;
  g->ne        = ne_read;
  g->row_ptr   = (long *)calloc(nv + 1, sizeof(long));
  g->col_idx   = (int  *)malloc(ne_read * sizeof(int));
  if (!g->row_ptr || !g->col_idx) {
    fprintf(stderr, "Error: CSR allocation failed\n"); exit(1);
  }

  /* Conta os vizinhos de cada vértice */
  for (long k = 0; k < ne_read; k++)
    g->row_ptr[src[k] + 1]++;

  /* Soma acumulada das contagens: dá a posição de início de cada lista */
  for (int i = 0; i < nv; i++)
    g->row_ptr[i + 1] += g->row_ptr[i];

  /* Preenche col_idx; cursor guarda a próxima posição livre de cada vértice */
  long *cursor = (long *)malloc(nv * sizeof(long));
  memcpy(cursor, g->row_ptr, nv * sizeof(long));
  for (long k = 0; k < ne_read; k++)
    g->col_idx[cursor[src[k]]++] = dst[k];

  free(cursor); free(src); free(dst);
  return g;
}

/* ----------------------------------------------------------------------- */
/* Busca em largura paralela, síncrona por nível.                           */
/* Devolve o número de vértices alcançados (usado para conferir o           */
/* resultado).                                                              */
/*                                                                         */
/* Operações atômicas usadas (funções embutidas do GCC):                    */
/*   __sync_bool_compare_and_swap(&dist[v], -1, level)                      */
/*     -> troca dist[v] de -1 (não visitado) para o nível atual, mas só se  */
/*        ainda for -1. Só a primeira thread a tentar consegue; as demais   */
/*        recebem "falso" e ignoram o vértice.                              */
/*   __sync_fetch_and_add(&nn, 1)                                           */
/*     -> soma 1 ao tamanho da próxima fronteira e devolve o valor          */
/*        anterior, dando a cada thread uma posição exclusiva em next[].    */
/* Não são usados locks nem omp critical.                                   */
/* ----------------------------------------------------------------------- */
static int bfs(const CSRGraph *g, int source,
               int *dist, int *frontier, int *next) {
  const int   nv = g->nv;
  const long *rp = g->row_ptr;
  const int  *ci = g->col_idx;

  memset(dist, -1, nv * sizeof(int));
  dist[source] = 0;
  frontier[0]  = source;
  int nf    = 1;
  int nn    = 0;
  int level = 1;

  while (nf > 0) {
    nn = 0;

    /* Expande o nível atual em paralelo; ao fim do laço há uma barreira
       implícita, então o próximo nível só começa quando este termina */
#pragma omp parallel for schedule(dynamic, 64)
    for (int fi = 0; fi < nf; fi++) {
      int u = frontier[fi];
      for (long k = rp[u]; k < rp[u + 1]; k++) {
        int v = ci[k];
        if (__sync_bool_compare_and_swap(&dist[v], -1, level)) {
          int pos = __sync_fetch_and_add(&nn, 1);
          next[pos] = v;
        }
      }
    }

    /* A próxima fronteira passa a ser a atual */
    memcpy(frontier, next, nn * sizeof(int));
    nf = nn;
    level++;
  }

  int reachable = 0;
  for (int i = 0; i < nv; i++)
    if (dist[i] >= 0) reachable++;
  return reachable;
}

/* ----------------------------------------------------------------------- */
int main(int argc, char **argv) {
  int    nthreads, nruns;
  char  *graph_file;
  double total_time;

  char *PARAM_NAMES[NUM_ARGS]    = {"graph_file", "nruns"};
  char *TIMERS_NAMES[NUM_TIMERS] = {"Total_time"};
  char *DEFAULT_VALUES[NUM_ARGS] = {"road_usa.mtx", "5"};

  nthreads = omp_get_max_threads();
  OSCR_init(nthreads,
            "Breadth-First Search - level-synchronous parallel BFS (CSR)",
            "Use: bfs <graph_file> <nruns>",
            NUM_ARGS, PARAM_NAMES, DEFAULT_VALUES,
            NUM_TIMERS, NUM_TIMERS, TIMERS_NAMES,
            argc, argv);

  graph_file = OSCR_getarg_string(1);
  nruns      = OSCR_getarg_int(2);

  printf("Reading graph from '%s'...\n", graph_file);
  CSRGraph *g = read_graph_mm(graph_file);
  printf("Graph loaded: %d vertices, %ld directed edges\n", g->nv, g->ne);

  double fp_mb = (double)(
      (long)(g->nv + 1) * sizeof(long) +
      g->ne             * sizeof(int)  +
      (long)g->nv       * sizeof(int)  * 3   /* dist + frontier + next */
  ) / (1024.0 * 1024.0);
  printf("Memory footprint: %.1f MB\n\n", fp_mb);

  int *dist     = (int *)malloc(g->nv * sizeof(int));
  int *frontier = (int *)malloc(g->nv * sizeof(int));
  int *next     = (int *)malloc(g->nv * sizeof(int));
  if (!dist || !frontier || !next) {
    fprintf(stderr, "Error: working array allocation failed\n"); exit(1);
  }

  /* Aquecimento: uma busca fora da medição de tempo, para que o sistema
     operacional já tenha reservado todas as páginas de memória */
  bfs(g, 0, dist, frontier, next);

  int checksum = 0;
  OSCR_timer_start(0);
  for (int r = 0; r < nruns; r++)
    checksum = bfs(g, 0, dist, frontier, next);
  OSCR_timer_stop(0);

  total_time = OSCR_timer_read(0);

  OSCR_report(1, TIMERS_NAMES);
  printf("\n\t# THREADS  GRAPH                    NV           NE            NRUNS  REACHABLE    TIME (secs.)\n");
  printf("\t%d\t   %-25s%d\t%ld\t%d\t%d\t%.6lf\n",
         nthreads, graph_file, g->nv, g->ne, nruns, checksum, total_time);

  free(g->row_ptr); free(g->col_idx); free(g);
  free(dist); free(frontier); free(next);

  return 0;
}
