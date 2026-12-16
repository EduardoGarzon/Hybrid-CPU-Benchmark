/*************************************************************************
  ARQUIVO:    c_io_grep.c
  PROGRAMA:   Parallel Grep (busca paralela de um padrão de texto em arquivo)
  VERSÃO:     1.0 (2025)

  FONTE DO ALGORITMO
    Desenvolvido para o TCC por Luiz Eduardo Garzon de Oliveira, com apoio
    da ferramenta de inteligência artificial Claude Opus 4.7 (Anthropic),
    porque nenhuma implementação pública atendeu aos requisitos dos
    experimentos (Seção 3.3 da monografia). O programa reproduz, de forma
    simplificada, a ferramenta grep dos sistemas Unix (SILBERSCHATZ et al.,
    2018).
    Arquivo de entrada: gerado pelo programa io_bound/file_generator
    (c_gen_file.c), que insere o padrão TCCPATTERN uma vez, em posição
    sorteada.

  O QUE O PROGRAMA FAZ
    Conta quantas vezes um padrão de texto (por exemplo, "TCCPATTERN")
    aparece em um arquivo grande. O arquivo é lido por inteiro niter
    vezes (varreduras), e o total de ocorrências é somado.
    A cada varredura, o arquivo é dividido em regiões de mesmo tamanho, uma
    por thread. Cada thread:
      1. abre o arquivo por conta própria;
      2. vai até o início da sua região e avança até a próxima quebra de
         linha (exceto a thread 0, que começa no início do arquivo);
      3. lê a região em blocos de 4 MB;
      4. procura o padrão em cada bloco com a função strstr da
         biblioteca C;
      5. soma as ocorrências encontradas.

  PERFIL DE USO DE RECURSOS
    Classificado no TCC como I/O-bound: o tempo de execução é limitado pela
    leitura do arquivo (E/S, entrada e saída), e não pelos cálculos.

  NATUREZA DOS CÁLCULOS
    Comparação de cadeias de bytes (strstr). Não há ponto flutuante.

  NATUREZA DO ACESSO AOS DADOS
    Somente leitura, sequencial dentro da região de cada thread. Com o
    arquivo de 4 GB e 150 varreduras, são cerca de 600 GB lidos por
    execução. Cada thread usa um buffer de 4 MB.
    Cache de páginas: o sistema operacional guarda na RAM cópias dos
    arquivos lidos recentemente (page cache). Os scripts do TCC esvaziam
    esse cache só antes de cada execução, e não entre as varreduras. Como
    o arquivo (4 GB) cabe na RAM da máquina (128 GB), é provável que só a
    primeira varredura leia o arquivo do disco e as demais o leiam da
    memória (hipótese).

  TIPO DE PARALELISMO
    Paralelismo de dados com OpenMP: a cada varredura, uma região paralela
    (#pragma omp parallel) dá a cada thread (linha de execução que roda em
    um núcleo do processador) uma região fixa do arquivo, de mesmo
    tamanho. As ocorrências são somadas com reduction(+): cada thread soma
    em uma cópia própria, e o OpenMP junta as cópias no fim da região. As
    varreduras são feitas em sequência, uma após a outra.
    O número de threads é definido pela variável de ambiente
    OMP_NUM_THREADS.

  LIMITAÇÕES CONHECIDAS
    - Ocorrências do padrão que fiquem divididas entre dois blocos de 4 MB
      não são encontradas. O buffer tem espaço para uma sobreposição entre
      blocos, mas o código não a utiliza.
    - Cada thread lê até o fim exato da sua região, e a thread seguinte
      começa após a primeira quebra de linha da região dela. O trecho de
      linha entre esses dois pontos não é examinado por nenhuma thread.
    Por isso, o número de ocorrências encontradas pode depender do número
    de threads. Não afeta a quantidade de dados lida, que é o que o TCC
    avaliou.

  COMPILAÇÃO (a partir desta pasta; usa a biblioteca OmpSCR em Benchmark/ompscr)
    gcc -O2 -fopenmp -I../../../ompscr/include -o c_io_grep c_io_grep.c \
        ../../../ompscr/lib/libOmpSCR.a -lm

  USO
    OMP_NUM_THREADS=<threads> ./c_io_grep <input_file> <pattern> <niter>
      input_file : arquivo de texto a examinar (padrão /mnt/hdd/input.dat)
      pattern    : texto a procurar (padrão TCCPATTERN)
      niter      : número de varreduras completas do arquivo
                   (inteiro; padrão 10)
    Exemplo: OMP_NUM_THREADS=8 ./c_io_grep input_data.dat TCCPATTERN 150

  SAÍDAS (na tela)
    - Tamanho do arquivo, padrão, número de varreduras e tamanho do bloco.
    - Relatório da biblioteca OmpSCR (função OSCR_report), com o tempo do
      temporizador "Total_time".
    - Uma linha final com número de threads, arquivo, tamanho (GB),
      padrão, niter, total de ocorrências (MATCHES), taxa de leitura
      (THROUGHPUT, em GB/s) e tempo, em segundos.
    O tempo cobre as niter varreduras. No TCC, o tempo analisado não foi
    este: os scripts mediram o tempo total do processo com o perf (coluna
    wall_time_s).

  PARÂMETROS USADOS NO TCC
    input_file = input_data.dat (4 GB, linhas de 80 bytes, em um HDD SATA
    de 2 TB, na pasta /scratch2/TESTES_IO_TCC/input/), pattern = TCCPATTERN
    e niter = 150 (definidos em Benchmark/scripts/programs/io_grep.sh).
    Antes de cada execução, os scripts esvaziaram o cache de páginas
    (drop_caches).
**************************************************************************/

#include "OmpSCR.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

#define NUM_ARGS    3
#define NUM_TIMERS  1
#define CHUNK_KB    4096L    /* tamanho do bloco lido por vez por cada thread: 4 MB */

int main(int argc, char **argv) {
  int    nthreads, niter;
  char  *input_file, *pattern;
  double total_time;

  char *PARAM_NAMES[NUM_ARGS]    = {"input_file", "pattern", "niter"};
  char *TIMERS_NAMES[NUM_TIMERS] = {"Total_time"};
  char *DEFAULT_VALUES[NUM_ARGS] = {"/mnt/hdd/input.dat", "TCCPATTERN", "10"};

  nthreads = omp_get_max_threads();
  OSCR_init(nthreads,
            "Parallel grep — sequential read I/O-bound (HDD)",
            "Use: io_grep <input_file> <pattern> <niter>",
            NUM_ARGS, PARAM_NAMES, DEFAULT_VALUES,
            NUM_TIMERS, NUM_TIMERS, TIMERS_NAMES,
            argc, argv);

  input_file = OSCR_getarg_string(1);
  pattern    = OSCR_getarg_string(2);
  niter      = OSCR_getarg_int(3);

  /* Obtém o tamanho do arquivo */
  FILE *ft = fopen(input_file, "rb");
  if (!ft) {
    fprintf(stderr, "Error: cannot open '%s'\n", input_file);
    return 1;
  }
  fseek(ft, 0, SEEK_END);
  long long file_size = ftell(ft);
  fclose(ft);

  int    pat_len    = (int)strlen(pattern);
  long   chunk_bytes = CHUNK_KB * 1024L;

  printf("Input file  : %s (%.2f GB)\n", input_file,
         (double)file_size / (1024.0*1024.0*1024.0));
  printf("Pattern     : '%s' (%d bytes)\n", pattern, pat_len);
  printf("Iterations  : %d\n", niter);
  printf("Read chunk  : %ld KB per thread\n\n", CHUNK_KB);

  /* Divide o arquivo em regiões de mesmo tamanho, uma por thread */
  long long region_size = (file_size + nthreads - 1) / nthreads;

  long long total_matches = 0;

  OSCR_timer_start(0);

  for (int iter = 0; iter < niter; iter++) {
    long long iter_matches = 0;

#pragma omp parallel reduction(+:iter_matches)
    {
      int       tid        = omp_get_thread_num();
      long long reg_start  = (long long)tid * region_size;
      long long reg_end    = reg_start + region_size;
      if (reg_end > file_size) reg_end = file_size;
      if (reg_start >= file_size) goto done;

      FILE *f = fopen(input_file, "rb");
      if (!f) goto done;

      /* Avança até a próxima quebra de linha (exceto a thread 0) */
      if (tid > 0) {
        fseek(f, reg_start, SEEK_SET);
        int c;
        while ((c = fgetc(f)) != EOF && c != '\n');
        reg_start = ftell(f);
      } else {
        fseek(f, 0, SEEK_SET);
      }

      /* Buffer de leitura. Tem pat_len bytes a mais, reservados para uma
         sobreposição entre blocos que o código não chega a usar (ver
         LIMITAÇÕES CONHECIDAS no cabeçalho) */
      long   buf_size = chunk_bytes + pat_len;
      char  *buf      = (char *)malloc(buf_size + 1);
      if (!buf) { fclose(f); goto done; }

      long long pos    = reg_start;
      long long matches = 0;

      while (pos < reg_end) {
        long to_read = chunk_bytes;
        if (pos + to_read > reg_end) to_read = (long)(reg_end - pos);

        long nr = (long)fread(buf, 1, to_read, f);
        if (nr <= 0) break;
        buf[nr] = '\0';

        /* Procura o padrão neste bloco */
        char *p = buf;
        while ((p = strstr(p, pattern)) != NULL) {
          matches++;
          p += pat_len;
        }

        pos += nr;
      }

      iter_matches += matches;
      free(buf);
      fclose(f);
      done:;
    }

    total_matches += iter_matches;
  }

  OSCR_timer_stop(0);
  total_time = OSCR_timer_read(0);

  double gb_read = (double)file_size * niter / (1024.0*1024.0*1024.0);
  double throughput = gb_read / total_time;

  OSCR_report(1, TIMERS_NAMES);
  printf("\n\t# THREADS  FILE           SIZE_GB  PATTERN       NITER  MATCHES  THROUGHPUT  TIME (secs.)\n");
  printf("\t%d\t   %-15s%.2f\t %-12s  %d\t  %lld\t %.2f GB/s  %.3f\n",
         nthreads, input_file,
         (double)file_size / (1024.0*1024.0*1024.0),
         pattern, niter, total_matches, throughput, total_time);

  return 0;
}
