/*************************************************************************
  ARQUIVO:    io_merge_sort.c (o binário usado pelos scripts chama-se
              c_io_merge_sort)
  PROGRAMA:   External Merge Sort (ordenação externa por intercalação)
  VERSÃO:     1.0 (2025)

  FONTE DO ALGORITMO
    Desenvolvido para o TCC por Luiz Eduardo Garzon de Oliveira, com apoio
    da ferramenta de inteligência artificial Claude Opus 4.7 (Anthropic),
    porque nenhuma implementação pública atendeu aos requisitos dos
    experimentos (Seção 3.3 da monografia). O algoritmo é a ordenação
    externa por intercalação, descrita na literatura (HENNESSY; PATTERSON,
    2017).
    Arquivo de entrada: gerado pelo programa io_bound/file_generator
    (c_gen_file.c).

  O QUE O PROGRAMA FAZ
    Ordena um arquivo binário de números inteiros de 64 bits (int64_t). A
    ordenação externa é usada quando os dados não cabem de uma só vez na
    memória: o arquivo é ordenado aos pedaços, e os pedaços são juntados no
    final. São duas fases:
      Fase 1 — ordenação dos blocos (paralela):
        o arquivo é dividido em blocos de chunk_mb megabytes. Cada bloco é
        lido do disco para a memória, ordenado com a função qsort da
        biblioteca C e gravado no disco como um arquivo temporário
        (run_0000.tmp, run_0001.tmp, ...).
      Fase 2 — intercalação (serial):
        todos os arquivos temporários são abertos ao mesmo tempo. Uma
        estrutura chamada heap (fila de prioridade) indica, a cada passo,
        qual arquivo tem o menor valor ainda não usado. Esse valor é
        escrito na saída, e o processo se repete até esgotar todos os
        arquivos. No fim, os temporários são apagados.
    O programa não confere se o arquivo de saída ficou ordenado.

  PERFIL DE USO DE RECURSOS
    Classificado no TCC como I/O-bound: o tempo de execução é limitado pela
    leitura e escrita no disco (E/S, entrada e saída), e não pelos cálculos
    nem pela memória.

  NATUREZA DOS CÁLCULOS
    Comparações entre números inteiros, na ordenação de cada bloco (qsort)
    e na intercalação (heap). Não há ponto flutuante.

  NATUREZA DO ACESSO AOS DADOS
    Leitura e escrita sequenciais em disco. Com o arquivo de 4 GB do TCC,
    cada execução lê a entrada (4 GB), grava os temporários (4 GB), lê os
    temporários (4 GB) e grava a saída (4 GB): cerca de 16 GB de E/S.
    Na memória, cada thread usa um buffer do tamanho de um bloco
    (512 MB no TCC); com 8 threads, são 4 GB de buffers.

  TIPO DE PARALELISMO
    Paralelismo de dados com OpenMP, só na Fase 1:
      - os blocos são divididos entre as threads (linhas de execução, cada
        uma rodando em um núcleo do processador) com schedule(dynamic,1):
        cada thread pega um bloco por vez, conforme fica livre. Cada thread
        lê, ordena e grava o seu bloco sem depender das outras;
      - com o arquivo de 4 GB e blocos de 512 MB, há 8 blocos, então no
        máximo 8 threads têm trabalho na Fase 1.
    A Fase 2 (intercalação) é executada por uma única thread.
    O número de threads é definido pela variável de ambiente
    OMP_NUM_THREADS.

  LIMITAÇÃO CONHECIDA (condição de corrida)
    Na Fase 1, a variável run_path, que guarda o nome do arquivo
    temporário, é declarada fora do laço paralelo e, por isso, é
    compartilhada por todas as threads. Duas threads podem escrever nela ao
    mesmo tempo, e uma delas pode acabar abrindo o arquivo com o nome
    montado pela outra (condição de corrida). Nesse caso, um temporário
    pode ser sobrescrito e outro pode faltar na Fase 2. O código não foi
    alterado, para manter o programa exatamente como foi medido no TCC, e
    não se sabe se isso ocorreu nas execuções. A correção seria declarar
    run_path dentro do laço. A Fase 1 também não verifica se fopen e fread
    tiveram sucesso.

  COMPILAÇÃO (a partir desta pasta; usa a biblioteca OmpSCR em Benchmark/ompscr)
    gcc -O2 -fopenmp -I../../../ompscr/include -o c_io_merge_sort io_merge_sort.c \
        ../../../ompscr/lib/libOmpSCR.a -lm

  USO
    OMP_NUM_THREADS=<threads> ./c_io_merge_sort <input> <output> <tmp_dir> <chunk_mb>
      input    : arquivo binário a ordenar (padrão /mnt/hdd/input.dat)
      output   : arquivo ordenado gerado (padrão /mnt/hdd/sorted.dat)
      tmp_dir  : pasta dos arquivos temporários, que precisa existir
                 (padrão /mnt/hdd/tmp)
      chunk_mb : tamanho de cada bloco, em MB (inteiro; padrão 512). O
                 número de blocos não pode passar de 4096 (MAX_RUNS).
    Exemplo: OMP_NUM_THREADS=8 ./c_io_merge_sort input_data.dat sorted.dat tmp 512

  SAÍDAS (na tela e em disco)
    - Na tela: tamanho do arquivo, tamanho e número de blocos; tempo da
      Fase 1, da Fase 2 e total; relatório da biblioteca OmpSCR (função
      OSCR_report) com os temporizadores "Phase1_sort", "Phase2_merge" e
      "Total"; e uma linha final com número de threads, arquivo, tamanho
      (GB), tamanho do bloco, número de blocos e tempo total, em segundos.
    - Em disco: o arquivo ordenado (output). Os temporários são apagados.
    O tempo total cobre as duas fases. No TCC, o tempo analisado não foi
    este: os scripts mediram o tempo total do processo com o perf (coluna
    wall_time_s).

  PARÂMETROS USADOS NO TCC
    input = input_data.dat (4 GB, 536.870.912 valores de 64 bits),
    output = sorted.dat, tmp_dir = tmp/ (os três em um HDD SATA de 2 TB,
    na pasta /scratch2/TESTES_IO_TCC/) e chunk_mb = 512, ou seja, 8 blocos
    (definidos em Benchmark/scripts/programs/io_merge.sh). Antes de cada
    execução, os scripts esvaziaram o cache de páginas do sistema
    operacional (drop_caches), para que a leitura começasse pelo disco, e
    não por cópias guardadas na RAM.
**************************************************************************/

#include "OmpSCR.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <math.h>

#define NUM_ARGS    4
#define NUM_TIMERS  3      /* fase 1, fase 2 e total */
#define MAX_RUNS    4096

/* ----------------------------------------------------------------------- */
/* Função de comparação usada pelo qsort (ordem crescente)                  */
/* ----------------------------------------------------------------------- */
static int cmp_int64(const void *a, const void *b) {
  int64_t x = *(const int64_t *)a;
  int64_t y = *(const int64_t *)b;
  return (x > y) - (x < y);
}

/* ----------------------------------------------------------------------- */
/* Nó do heap usado na intercalação: um valor e o número do bloco de onde   */
/* ele veio                                                                 */
/* ----------------------------------------------------------------------- */
typedef struct {
  int64_t value;
  int     run_id;
} HeapNode;

/* Insere um nó no heap, mantendo o menor valor na raiz (posição 0) */
static void heap_push(HeapNode *h, int *sz, HeapNode node) {
  int i = (*sz)++;
  h[i] = node;
  while (i > 0) {
    int parent = (i - 1) / 2;
    if (h[parent].value > h[i].value) {
      HeapNode tmp = h[parent]; h[parent] = h[i]; h[i] = tmp;
      i = parent;
    } else break;
  }
}

/* Remove e devolve o nó de menor valor, reorganizando o heap */
static HeapNode heap_pop(HeapNode *h, int *sz) {
  HeapNode top = h[0];
  h[0] = h[--(*sz)];
  int i = 0;
  while (1) {
    int l = 2*i+1, r = 2*i+2, smallest = i;
    if (l < *sz && h[l].value < h[smallest].value) smallest = l;
    if (r < *sz && h[r].value < h[smallest].value) smallest = r;
    if (smallest == i) break;
    HeapNode tmp = h[i]; h[i] = h[smallest]; h[smallest] = tmp;
    i = smallest;
  }
  return top;
}

/* ----------------------------------------------------------------------- */
int main(int argc, char **argv) {
  int     nthreads;
  char   *input_file, *output_file, *tmp_dir;
  long    chunk_mb;
  double  t_phase1, t_phase2, t_total;

  char *PARAM_NAMES[NUM_ARGS]    = {"input_file", "output_file",
                                    "tmp_dir", "chunk_mb"};
  char *TIMERS_NAMES[NUM_TIMERS] = {"Phase1_sort", "Phase2_merge", "Total"};
  char *DEFAULT_VALUES[NUM_ARGS] = {"/mnt/hdd/input.dat",
                                    "/mnt/hdd/sorted.dat",
                                    "/mnt/hdd/tmp", "512"};

  nthreads = omp_get_max_threads();
  OSCR_init(nthreads,
            "External Merge Sort (I/O-bound, HDD)",
            "Use: io_merge_sort <input> <output> <tmp_dir> <chunk_mb>",
            NUM_ARGS, PARAM_NAMES, DEFAULT_VALUES,
            NUM_TIMERS, NUM_TIMERS, TIMERS_NAMES,
            argc, argv);

  input_file  = OSCR_getarg_string(1);
  output_file = OSCR_getarg_string(2);
  tmp_dir     = OSCR_getarg_string(3);
  chunk_mb    = OSCR_getarg_int(4);

  long chunk_bytes   = chunk_mb * 1024L * 1024L;
  long chunk_n       = chunk_bytes / sizeof(int64_t);

  /* Obtém o tamanho do arquivo de entrada */
  FILE *fin = fopen(input_file, "rb");
  if (!fin) {
    fprintf(stderr, "Error: cannot open input '%s'\n", input_file);
    return 1;
  }
  fseek(fin, 0, SEEK_END);
  long long file_size = ftell(fin);
  fclose(fin);

  long long total_n   = file_size / sizeof(int64_t);
  int       n_runs    = (int)((total_n + chunk_n - 1) / chunk_n);

  printf("Input file  : %s (%.2f GB)\n", input_file,
         (double)file_size / (1024.0*1024.0*1024.0));
  printf("Chunk size  : %ld MB (%ld values)\n", chunk_mb, chunk_n);
  printf("Sorted runs : %d\n", n_runs);
  printf("Output file : %s\n\n", output_file);

  if (n_runs > MAX_RUNS) {
    fprintf(stderr, "Error: too many runs (%d > %d). Increase chunk_mb.\n",
            n_runs, MAX_RUNS);
    return 1;
  }

  /* Aloca um buffer do tamanho de um bloco para cada thread (Fase 1) */
  int64_t **bufs = (int64_t **)malloc(nthreads * sizeof(int64_t *));
  for (int t = 0; t < nthreads; t++) {
    bufs[t] = (int64_t *)malloc(chunk_bytes);
    if (!bufs[t]) {
      fprintf(stderr, "Error: cannot allocate chunk buffer for thread %d\n", t);
      return 1;
    }
  }

  /* Nome dos arquivos temporários. ATENÇÃO: por estar declarada aqui, fora
     do laço paralelo, esta variável é compartilhada pelas threads na
     Fase 1 (ver LIMITAÇÃO CONHECIDA no cabeçalho). */
  char run_path[4096];

  /* =================================================================== */
  /* FASE 1: lê cada bloco, ordena na memória e grava no disco           */
  /* =================================================================== */
  OSCR_timer_start(0);
  OSCR_timer_start(2);

#pragma omp parallel for schedule(dynamic, 1)
  for (int run = 0; run < n_runs; run++) {
    int      tid   = omp_get_thread_num();
    int64_t *buf   = bufs[tid];
    long long off  = (long long)run * chunk_bytes;
    long long rem  = file_size - off;
    long      rbytes = (rem < chunk_bytes) ? (long)rem : chunk_bytes;
    long      rn     = rbytes / sizeof(int64_t);

    /* Lê o bloco do arquivo de entrada */
    FILE *fr = fopen(input_file, "rb");
    fseek(fr, off, SEEK_SET);
    fread(buf, sizeof(int64_t), rn, fr);
    fclose(fr);

    /* Ordena o bloco na memória */
    qsort(buf, rn, sizeof(int64_t), cmp_int64);

    /* Grava o bloco ordenado em um arquivo temporário */
    snprintf(run_path, sizeof(run_path), "%s/run_%04d.tmp", tmp_dir, run);
    FILE *fw = fopen(run_path, "wb");
    fwrite(buf, sizeof(int64_t), rn, fw);
    fclose(fw);
  }

  OSCR_timer_stop(0);
  t_phase1 = OSCR_timer_read(0);
  printf("Phase 1 (sort runs) : %.3f s\n", t_phase1);

  /* =================================================================== */
  /* FASE 2: intercala todos os blocos ordenados no arquivo de saída     */
  /* =================================================================== */
  OSCR_timer_start(1);

  /* Abre todos os arquivos temporários */
  FILE **run_files = (FILE **)malloc(n_runs * sizeof(FILE *));
  for (int r = 0; r < n_runs; r++) {
    snprintf(run_path, sizeof(run_path), "%s/run_%04d.tmp", tmp_dir, r);
    run_files[r] = fopen(run_path, "rb");
    if (!run_files[r]) {
      fprintf(stderr, "Error: cannot open run file %d\n", r);
      return 1;
    }
  }

  FILE *fout = fopen(output_file, "wb");
  if (!fout) {
    fprintf(stderr, "Error: cannot open output '%s'\n", output_file);
    return 1;
  }

  /* Buffer de saída: acumula valores para gravar vários de uma vez e
     reduzir o número de chamadas de escrita */
  long      out_buf_n = 65536L;
  int64_t  *out_buf   = (int64_t *)malloc(out_buf_n * sizeof(int64_t));
  long      out_pos   = 0;

  /* Coloca no heap o primeiro valor de cada bloco */
  HeapNode *heap = (HeapNode *)malloc(n_runs * sizeof(HeapNode));
  int       heap_sz = 0;

  for (int r = 0; r < n_runs; r++) {
    int64_t val;
    if (fread(&val, sizeof(int64_t), 1, run_files[r]) == 1) {
      HeapNode node = {val, r};
      heap_push(heap, &heap_sz, node);
    }
  }

  /* Laço da intercalação: retira o menor valor, escreve na saída e coloca
     no heap o próximo valor do mesmo bloco */
  while (heap_sz > 0) {
    HeapNode min = heap_pop(heap, &heap_sz);
    out_buf[out_pos++] = min.value;
    if (out_pos == out_buf_n) {
      fwrite(out_buf, sizeof(int64_t), out_buf_n, fout);
      out_pos = 0;
    }
    int64_t next_val;
    if (fread(&next_val, sizeof(int64_t), 1, run_files[min.run_id]) == 1) {
      HeapNode node = {next_val, min.run_id};
      heap_push(heap, &heap_sz, node);
    }
  }

  /* Grava o que restou no buffer de saída */
  if (out_pos > 0)
    fwrite(out_buf, sizeof(int64_t), out_pos, fout);

  /* Fecha e apaga os arquivos temporários */
  fclose(fout);
  for (int r = 0; r < n_runs; r++) {
    fclose(run_files[r]);
    snprintf(run_path, sizeof(run_path), "%s/run_%04d.tmp", tmp_dir, r);
    remove(run_path);
  }

  OSCR_timer_stop(1);
  OSCR_timer_stop(2);
  t_phase2 = OSCR_timer_read(1);
  t_total  = OSCR_timer_read(2);

  printf("Phase 2 (k-way merge): %.3f s\n", t_phase2);
  printf("Total                : %.3f s\n\n", t_total);

  OSCR_report(3, TIMERS_NAMES);
  printf("\n\t# THREADS  INPUT          SIZE_GB  CHUNK_MB  RUNS  TIME (secs.)\n");
  printf("\t%d\t   %-15s%.2f\t %ld\t   %d\t  %.3f\n",
         nthreads, input_file,
         (double)file_size / (1024.0*1024.0*1024.0),
         chunk_mb, n_runs, t_total);

  for (int t = 0; t < nthreads; t++) free(bufs[t]);
  free(bufs); free(run_files); free(heap); free(out_buf);

  return 0;
}
