/*************************************************************************
  ARQUIVO:    c_spmv.c
  PROGRAMA:   SpMV (Sparse Matrix-Vector Multiplication — multiplicação de
              matriz esparsa por vetor)
  VERSÃO:     1.0 (2025)

  FONTE DO ALGORITMO
    Desenvolvido para o TCC por Luiz Eduardo Garzon de Oliveira, com apoio
    da ferramenta de inteligência artificial Claude Opus 4.7 (Anthropic),
    porque nenhuma implementação pública atendeu aos requisitos dos
    experimentos (Seção 3.3 da monografia). O algoritmo é o produto
    matriz-vetor no formato CSR, descrito na literatura de computação de
    alto desempenho (HENNESSY; PATTERSON, 2017).
    Matriz de entrada: cant.mtx, da SuiteSparse Matrix Collection
    (https://sparse.tamu.edu/Williams/cant).

  O QUE O PROGRAMA FAZ
    Calcula repetidamente y = A * x, em que:
      - A é uma matriz esparsa, isto é, uma matriz em que quase todos os
        elementos são zero. Para economizar memória, só os elementos
        diferentes de zero (não nulos) são guardados;
      - x é um vetor com todos os valores iguais a 1,0;
      - y é o vetor resultado.
    Esse produto aparece, por exemplo, na solução de sistemas de equações
    lineares e em simulações por elementos finitos.
    Antes do cálculo, o programa lê a matriz de um arquivo de texto no
    formato Matrix Market (.mtx) e a converte para o formato CSR.

  FORMATO CSR (Compressed Sparse Row)
    A matriz é guardada em três vetores:
      row_ptr[N+1] : posição onde começa cada linha nos dois vetores abaixo.
                     Os elementos da linha i estão nas posições
                     row_ptr[i] até row_ptr[i+1]-1;
      col_idx[NNZ] : número da coluna de cada elemento não nulo;
      values[NNZ]  : valor de cada elemento não nulo (double).
    (N = número de linhas; NNZ = número de elementos não nulos.)

  FORMATO DO ARQUIVO DE ENTRADA (Matrix Market, .mtx)
    Arquivo de texto com uma linha de cabeçalho, linhas de comentário
    (iniciadas por %), uma linha com as dimensões e uma linha por elemento
    não nulo ("linha coluna valor"). O programa aceita valores reais (real)
    ou arquivos só com as posições (pattern, em que todos os valores valem
    1,0). Em matrizes simétricas, o arquivo guarda só metade dos elementos,
    e o programa reconstrói a outra metade. Os índices do arquivo começam
    em 1 e são convertidos para começar em 0, como em C.

  PERFIL DE USO DE RECURSOS
    Classificado no TCC como memory-bound: o tempo de execução é limitado
    pela velocidade com que os dados chegam da memória, e não pelos
    cálculos.

  NATUREZA DOS CÁLCULOS
    Álgebra linear esparsa: para cada elemento não nulo, uma multiplicação
    e uma soma em ponto flutuante de dupla precisão (double). São poucas
    operações para cada byte lido da memória (baixa intensidade
    aritmética).

  NATUREZA DO ACESSO AOS DADOS
    - row_ptr, col_idx e values são lidos em sequência (acesso regular);
    - x é lido de forma indireta, nas posições indicadas por col_idx, que
      não seguem uma ordem fixa (acesso irregular).
    Com cant.mtx, matriz e vetores ocupam cerca de 47 MB, mais que os 36 MB
    da cache L3 do i9-14900K (a maior memória rápida dentro do
    processador). Por isso, a cada repetição do produto, parte dos dados
    precisa ser buscada de novo na memória principal (RAM).

  TIPO DE PARALELISMO
    Paralelismo de dados com OpenMP: o laço sobre as linhas da matriz é
    dividido entre as threads (linhas de execução, cada uma rodando em um
    núcleo do processador) com schedule(static): cada thread recebe um
    bloco contíguo de linhas, de mesmo tamanho. Cada thread calcula sozinha
    os elementos de y das suas linhas, então não há troca de dados nem
    sincronização dentro do produto. As repetições do produto são feitas em
    sequência, uma após a outra.
    O número de threads é definido pela variável de ambiente
    OMP_NUM_THREADS.

  COMPILAÇÃO (a partir desta pasta; usa a biblioteca OmpSCR em Benchmark/ompscr)
    gcc -O2 -fopenmp -I../../../ompscr/include -o c_spmv c_spmv.c \
        ../../../ompscr/lib/libOmpSCR.a -lm

  USO
    OMP_NUM_THREADS=<threads> ./c_spmv <matrix_file> <niter>
      matrix_file : arquivo da matriz no formato Matrix Market
                    (padrão cant.mtx)
      niter       : número de repetições do produto y = A * x
                    (inteiro; padrão 500)
    Exemplo: OMP_NUM_THREADS=8 ./c_spmv cant.mtx 80000

  SAÍDAS (na tela)
    - Dimensões da matriz lida e memória ocupada (MB).
    - Relatório da biblioteca OmpSCR (função OSCR_report), com o tempo do
      temporizador "Total_time".
    - Uma linha final com número de threads, arquivo, número de linhas,
      número de não nulos, niter, soma dos elementos de y (CHECKSUM) e
      tempo, em segundos. O CHECKSUM serve para conferir o resultado e
      para impedir que o compilador elimine o cálculo por achar que o
      resultado não é usado.
    O tempo cobre só as niter repetições do produto. A leitura do arquivo
    e uma primeira execução de aquecimento ficam de fora. No TCC, o tempo
    analisado não foi este: os scripts mediram o tempo total do processo
    com o perf (coluna wall_time_s), que inclui a leitura da matriz.

  PARÂMETROS USADOS NO TCC
    matrix_file = cant.mtx (62.451 linhas e 4.007.383 elementos não nulos
    após a reconstrução da metade simétrica) e niter = 80000 (definidos em
    Benchmark/scripts/programs/mem_spmv.sh).
**************************************************************************/

#include "OmpSCR.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>

#define NUM_ARGS       2
#define NUM_TIMERS     1

/* ----------------------------------------------------------------------- */
/* Estrutura da matriz no formato CSR                                       */
/* ----------------------------------------------------------------------- */
typedef struct {
  int     nrows;    /* número de linhas                          */
  int     ncols;    /* número de colunas                         */
  int     nnz;      /* número de elementos não nulos             */
  int    *row_ptr;  /* row_ptr[nrows+1]: início de cada linha    */
  int    *col_idx;  /* col_idx[nnz]:     coluna de cada elemento */
  double *values;   /* values[nnz]:      valor de cada elemento  */
} CSRMatrix;

/* ----------------------------------------------------------------------- */
/* Lê um arquivo Matrix Market e guarda a matriz no formato CSR.            */
/* Aceita valores reais (real) ou só posições (pattern), em matrizes        */
/* gerais ou simétricas.                                                    */
/* A leitura é feita em duas etapas: primeiro os elementos são guardados    */
/* em formato COO (uma lista de triplas linha, coluna, valor) e depois     */
/* convertidos para CSR.                                                    */
/* ----------------------------------------------------------------------- */
static CSRMatrix* read_matrix_market(const char *filename) {
  FILE *f = fopen(filename, "r");
  if (!f) {
    fprintf(stderr, "Error: cannot open file '%s'\n", filename);
    exit(1);
  }

  /* --- lê a linha de cabeçalho --------------------------------------- */
  char banner[1024];
  if (!fgets(banner, sizeof(banner), f)) {
    fprintf(stderr, "Error: empty file '%s'\n", filename);
    exit(1);
  }

  /* Verifica se a matriz é simétrica e se o arquivo traz os valores */
  int is_symmetric = (strstr(banner, "symmetric") != NULL ||
                      strstr(banner, "Symmetric") != NULL);
  int is_pattern   = (strstr(banner, "pattern")   != NULL ||
                      strstr(banner, "Pattern")    != NULL);

  /* --- pula as linhas de comentário ---------------------------------- */
  char line[1024];
  do {
    if (!fgets(line, sizeof(line), f)) {
      fprintf(stderr, "Error: unexpected end of file in '%s'\n", filename);
      exit(1);
    }
  } while (line[0] == '%');

  /* --- lê as dimensões ------------------------------------------------ */
  int nrows, ncols, nnz_file;
  if (sscanf(line, "%d %d %d", &nrows, &ncols, &nnz_file) != 3) {
    fprintf(stderr, "Error: cannot read matrix dimensions from '%s'\n", filename);
    exit(1);
  }

  /* Em matrizes simétricas, guarda tanto (i,j) quanto (j,i) para i != j,
     então reserva espaço para até o dobro de elementos */
  int nnz_alloc = is_symmetric ? nnz_file * 2 : nnz_file;

  int    *coo_row = (int    *)malloc(nnz_alloc * sizeof(int));
  int    *coo_col = (int    *)malloc(nnz_alloc * sizeof(int));
  double *coo_val = (double *)malloc(nnz_alloc * sizeof(double));
  if (!coo_row || !coo_col || !coo_val) {
    fprintf(stderr, "Error: cannot allocate COO buffers (%d entries)\n", nnz_alloc);
    exit(1);
  }

  /* --- lê os elementos ------------------------------------------------ */
  int nnz_read = 0;
  for (int k = 0; k < nnz_file; k++) {
    int    ri, ci;
    double v = 1.0;

    if (is_pattern) {
      if (fscanf(f, "%d %d", &ri, &ci) != 2) {
        fprintf(stderr, "Error: cannot read entry %d from '%s'\n", k, filename);
        exit(1);
      }
    } else {
      if (fscanf(f, "%d %d %lf", &ri, &ci, &v) != 3) {
        fprintf(stderr, "Error: cannot read entry %d from '%s'\n", k, filename);
        exit(1);
      }
    }

    /* Converte os índices, que no arquivo começam em 1, para começar em 0 */
    ri--; ci--;

    coo_row[nnz_read] = ri;
    coo_col[nnz_read] = ci;
    coo_val[nnz_read] = v;
    nnz_read++;

    /* Reconstrói o elemento simétrico (j,i); os da diagonal não se repetem */
    if (is_symmetric && ri != ci) {
      coo_row[nnz_read] = ci;
      coo_col[nnz_read] = ri;
      coo_val[nnz_read] = v;
      nnz_read++;
    }
  }
  fclose(f);

  /* --- converte de COO para CSR -------------------------------------- */
  CSRMatrix *mat = (CSRMatrix *)malloc(sizeof(CSRMatrix));
  mat->nrows   = nrows;
  mat->ncols   = ncols;
  mat->nnz     = nnz_read;
  mat->row_ptr = (int    *)calloc(nrows + 1, sizeof(int));
  mat->col_idx = (int    *)malloc(nnz_read  * sizeof(int));
  mat->values  = (double *)malloc(nnz_read  * sizeof(double));
  if (!mat->row_ptr || !mat->col_idx || !mat->values) {
    fprintf(stderr, "Error: cannot allocate CSR arrays\n");
    exit(1);
  }

  /* Conta os elementos não nulos de cada linha */
  for (int k = 0; k < nnz_read; k++)
    mat->row_ptr[coo_row[k] + 1]++;

  /* Soma acumulada das contagens: dá a posição de início de cada linha */
  for (int i = 0; i < nrows; i++)
    mat->row_ptr[i + 1] += mat->row_ptr[i];

  /* Preenche col_idx e values; cursor guarda a próxima posição livre de
     cada linha */
  int *cursor = (int *)malloc(nrows * sizeof(int));
  memcpy(cursor, mat->row_ptr, nrows * sizeof(int));
  for (int k = 0; k < nnz_read; k++) {
    int pos = cursor[coo_row[k]]++;
    mat->col_idx[pos] = coo_col[k];
    mat->values[pos]  = coo_val[k];
  }

  free(cursor);
  free(coo_row);
  free(coo_col);
  free(coo_val);

  return mat;
}

/* ----------------------------------------------------------------------- */
/* Núcleo do SpMV: y = A * x                                                */
/*                                                                         */
/* Cada linha i de y depende só da linha i de A, então as linhas podem ser  */
/* calculadas em paralelo, sem conflito entre as threads.                   */
/* Padrão de acesso à memória:                                              */
/*   - row_ptr[i], row_ptr[i+1] : em sequência                              */
/*   - col_idx[row_ptr[i]..]    : em sequência dentro da linha              */
/*   - values[row_ptr[i]..]     : em sequência dentro da linha              */
/*   - x[col_idx[k]]            : IRREGULAR, nas posições indicadas por     */
/*                                col_idx, o que dificulta o              */
/*                                aproveitamento da cache                   */
/* ----------------------------------------------------------------------- */
static void spmv(const CSRMatrix *A, const double * restrict x,
                 double * restrict y) {
  const int    nrows   = A->nrows;
  const int   *row_ptr = A->row_ptr;
  const int   *col_idx = A->col_idx;
  const double *values = A->values;

#pragma omp parallel for schedule(static)
  for (int i = 0; i < nrows; i++) {
    double sum = 0.0;
    const int row_start = row_ptr[i];
    const int row_end   = row_ptr[i + 1];
    for (int k = row_start; k < row_end; k++)
      sum += values[k] * x[col_idx[k]];
    y[i] = sum;
  }
}

/* ----------------------------------------------------------------------- */
int main(int argc, char **argv) {
  int    nthreads;
  int    niter;
  char  *matrix_file;
  double total_time;

  char *PARAM_NAMES[NUM_ARGS]    = {"matrix_file", "niter"};
  char *TIMERS_NAMES[NUM_TIMERS] = {"Total_time"};
  char *DEFAULT_VALUES[NUM_ARGS] = {"cant.mtx", "500"};

  nthreads = omp_get_max_threads();
  OSCR_init(nthreads,
            "Sparse Matrix-Vector Multiplication (CSR format)",
            "Use: spmv <matrix_file> <niter>",
            NUM_ARGS, PARAM_NAMES, DEFAULT_VALUES,
            NUM_TIMERS, NUM_TIMERS, TIMERS_NAMES,
            argc, argv);

  matrix_file = OSCR_getarg_string(1);
  niter       = OSCR_getarg_int(2);

  /* --- lê a matriz ---------------------------------------------------- */
  printf("Reading matrix from '%s'...\n", matrix_file);
  CSRMatrix *A = read_matrix_market(matrix_file);
  printf("Matrix loaded: %d x %d, %d non-zeros\n",
         A->nrows, A->ncols, A->nnz);

  double footprint_mb = (double)(
      (A->nrows + 1) * sizeof(int) +
      A->nnz * sizeof(int) +
      A->nnz * sizeof(double) +
      A->ncols * sizeof(double) +   /* x */
      A->nrows * sizeof(double)     /* y */
  ) / (1024.0 * 1024.0);
  printf("Memory footprint: %.1f MB\n\n", footprint_mb);

  /* --- aloca os vetores ----------------------------------------------- */
  double *x = (double *)malloc(A->ncols * sizeof(double));
  double *y = (double *)malloc(A->nrows * sizeof(double));
  if (!x || !y) {
    fprintf(stderr, "Error: cannot allocate vectors\n");
    exit(1);
  }

  /* Inicializa x = 1,0 e y = 0,0 */
  for (int i = 0; i < A->ncols; i++) x[i] = 1.0;
  for (int i = 0; i < A->nrows; i++) y[i] = 0.0;

  /* --- aquecimento (fora da medição de tempo) ------------------------- */
  spmv(A, x, y);

  /* --- repetições medidas --------------------------------------------- */
  OSCR_timer_start(0);
  for (int iter = 0; iter < niter; iter++)
    spmv(A, x, y);
  OSCR_timer_stop(0);

  total_time = OSCR_timer_read(0);

  /* --- soma de conferência (CHECKSUM): também impede que o compilador -- */
  /* --- elimine o cálculo por achar que o resultado não é usado ---------- */
  double checksum = 0.0;
  for (int i = 0; i < A->nrows; i++) checksum += y[i];

  /* --- relatório ------------------------------------------------------ */
  OSCR_report(1, TIMERS_NAMES);
  printf("\n\t# THREADS  MATRIX              NROWS   NNZ        NITER  CHECKSUM        TIME (secs.)\n");
  printf("\t%d\t   %-20s%d\t%d\t%d\t%.6e\t%.6lf\n",
         nthreads, matrix_file, A->nrows, A->nnz, niter, checksum, total_time);

  /* --- libera a memória ----------------------------------------------- */
  free(A->row_ptr); free(A->col_idx); free(A->values);
  free(A); free(x); free(y);

  return 0;
}
