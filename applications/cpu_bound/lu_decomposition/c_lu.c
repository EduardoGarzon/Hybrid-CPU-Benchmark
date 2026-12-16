/*************************************************************************
  This program is part of the
	OpenMP Source Code Repository

	http://www.pcg.ull.es/ompscr/
	e-mail: ompscr@etsii.ull.es

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  (LICENSE file) along with this program; if not, write to
  the Free Software Foundation, Inc., 59 Temple Place, Suite 330,
  Boston, MA  02111-1307  USA

  (Aviso de licença original do OmpSCR, mantido em inglês por ser texto legal.)
**************************************************************************

  ARQUIVO:    c_lu.c
  PROGRAMA:   LU Decomposition (etapa de eliminação da decomposição LU)
  VERSÃO:     1.1 (revisado em 2025 para o TCC)

  FONTE DO ALGORITMO
    Repositório OmpSCR v2.0 (https://github.com/utpalbora/OmpSCR_v2.0),
    versão estendida do OpenMP Source Code Repository (DORTA et al., 2005).
    Autor original: Arturo Gonzalez-Escribano.
    Contato original: arturo@infor.uva.es

  ALTERAÇÕES FEITAS PARA O TCC (v1.1)
    - Tamanho padrão da matriz alterado de 500 para 2048.
    - Comentários explicativos acrescentados. O algoritmo não foi alterado.

  O QUE O PROGRAMA FAZ
    A decomposição LU escreve uma matriz M como o produto de uma matriz
    triangular inferior (L) por uma triangular superior (U). Ela é usada,
    por exemplo, para resolver sistemas de equações lineares.
    Este programa executa a etapa de eliminação, sem pivoteamento (sem
    trocar linhas de lugar). Para cada linha k da matriz (a linha pivô):
      1. calcula, para cada linha i abaixo dela, o multiplicador
         L[i][k] = M[i][k] / M[k][k];
      2. subtrai de cada linha i a linha k multiplicada por L[i][k],
         zerando os elementos abaixo da diagonal na coluna k.
    Ao final, M contém a parte triangular superior (U) e L os
    multiplicadores. A cada linha pivô, a parte da matriz que ainda precisa
    ser atualizada fica uma linha e uma coluna menor.
    A matriz inicial tem 1 na diagonal e 1 + i*N + j fora dela.

  PERFIL DE USO DE RECURSOS
    Classificado no TCC como CPU-bound: o tempo de execução é dominado pelos
    cálculos feitos no processador. O tamanho da matriz foi escolhido para
    que os dados não coubessem na cache do processador e o programa também
    usasse a memória principal (RAM), complementando os outros dois
    programas CPU-bound.

  NATUREZA DOS CÁLCULOS
    Álgebra linear densa: divisões, multiplicações e subtrações em ponto
    flutuante de dupla precisão (double). O número de operações cresce com
    o cubo do tamanho da matriz (O(N^3)).

  NATUREZA DO ACESSO AOS DADOS
    Duas matrizes de N x N valores double: M (a matriz em decomposição) e L
    (os multiplicadores). Cada linha é alocada separadamente, e as linhas
    são percorridas em ordem, elemento a elemento (acesso regular).
    Com N = 6144, cada matriz ocupa cerca de 288 MB, cerca de oito vezes a
    capacidade da cache L3 do i9-14900K (36 MB). A cache L3, ou LLC (Last
    Level Cache), é a maior e mais lenta das memórias rápidas dentro do
    processador; o que não cabe nela precisa ser buscado na RAM.

  TIPO DE PARALELISMO
    Paralelismo de dados com OpenMP dentro de um laço sequencial: as linhas
    pivô são tratadas uma de cada vez, em ordem. Para cada linha pivô:
      - um laço paralelo divide as linhas abaixo dela entre as threads
        (linhas de execução, cada uma rodando em um núcleo do processador)
        de forma cíclica, com schedule(static,1): a thread 0 fica com a
        1ª, a (n+1)ª, a (2n+1)ª linha, e assim por diante, sendo n o número
        de threads. Isso reparte por igual o trabalho, que diminui a cada
        linha pivô;
      - ao fim do laço, uma barreira implícita faz todas as threads
        esperarem umas pelas outras antes de passar à próxima linha pivô.
    Com N = 6144, isso significa 6143 laços paralelos e 6143 barreiras.
    O número de threads é definido pela variável de ambiente
    OMP_NUM_THREADS.

  LIMITAÇÃO CONHECIDA
    Compilar com -DDEBUG inclui o arquivo "debug_ML.c" (que imprime as
    matrizes), mas esse arquivo não faz parte do projeto. O TCC não usou
    essa opção.

  COMPILAÇÃO (a partir desta pasta; usa a biblioteca OmpSCR em Benchmark/ompscr)
    gcc -O2 -fopenmp -I../../../ompscr/include -o c_lu c_lu.c \
        ../../../ompscr/lib/libOmpSCR.a -lm

  USO
    OMP_NUM_THREADS=<threads> ./c_lu <SIZE>
      SIZE : dimensão N da matriz quadrada N x N (inteiro; padrão 2048)
    Exemplo: OMP_NUM_THREADS=8 ./c_lu 6144

  SAÍDAS (na tela)
    Relatório da biblioteca OmpSCR (função OSCR_report), com o tempo do
    temporizador "EXE_TIME". O tempo cobre só a etapa de eliminação; a
    alocação e a inicialização das matrizes ficam de fora. No TCC, o tempo
    analisado não foi este: os scripts mediram o tempo total do processo
    com o perf (coluna wall_time_s).

  PARÂMETROS USADOS NO TCC
    SIZE = 6144 (definido em Benchmark/scripts/programs/cpu_lu.sh).
**************************************************************************/

#include <stdio.h>
#include <stdlib.h>
#include <OmpSCR.h>

/* PROTÓTIPOS */
void lu(int nthreads, int size);

/* ----------------------------------------------------------------------- */
int main(int argc, char *argv[]) {
  int   nthreads, size;
  char *argNames[1]      = { "size" };
  char *defaultValues[1] = { "2048" };   /* padrão alterado de 500 para 2048 */
  char *timerNames[1]    = { "EXE_TIME" };

  nthreads = omp_get_max_threads();
  OSCR_init(nthreads,
            "LU reduction of a dense matrix",
            NULL,
            1, argNames, defaultValues,
            1, 1, timerNames,
            argc, argv);

  size = OSCR_getarg_int(1);
  lu(nthreads, size);
  OSCR_report();

  return 0;
}

/* ----------------------------------------------------------------------- */
/*
 * ETAPA DE ELIMINAÇÃO DA DECOMPOSIÇÃO LU (sem pivoteamento)
 *
 * Para cada linha pivô k, e para cada linha i abaixo dela:
 *   L[i][k] = M[i][k] / M[k][k]            (multiplicador da linha i)
 *   M[i][j] = M[i][j] - L[i][k] * M[k][j]  (subtrai da linha i a linha k
 *                                           multiplicada por L[i][k])
 *
 * Paralelismo: as linhas i abaixo do pivô não dependem umas das outras e
 * são divididas entre as threads de forma cíclica (schedule(static,1)),
 * o que reparte por igual o trabalho à medida que a parte restante da
 * matriz diminui.
 */
void lu(int nthreads, int size) {
  double **M;
  double **L;
  int i, j, k;

  /* Aloca as matrizes, uma linha de cada vez */
  M = (double **)OSCR_calloc(size, sizeof(double *));
  L = (double **)OSCR_calloc(size, sizeof(double *));
  for (i = 0; i < size; i++) {
    M[i] = (double *)OSCR_calloc(size, sizeof(double));
    L[i] = (double *)OSCR_calloc(size, sizeof(double));
  }

  /* Inicializa: diagonal = 1, fora da diagonal = 1 + i*N + j */
  for (i = 0; i < size; i++) {
    for (j = 0; j < size; j++) {
      M[i][j] = (i == j) ? 1.0 : 1.0 + (i * size) + j;
      L[i][j] = 0.0;
    }
  }

  OSCR_timer_start(0);

  for (k = 0; k < size - 1; k++) {
    /*
     * Divide entre as threads as linhas abaixo do pivô k.
     * schedule(static,1): a thread t fica com as linhas t, t+nthreads,
     * t+2*nthreads... Esse intercalamento reparte por igual o trabalho,
     * que diminui à medida que k aumenta.
     * Ao fim do laço há uma barreira implícita: nenhuma thread passa ao
     * próximo pivô antes de todas terminarem.
     */
#pragma omp parallel for default(none) shared(M, L, size, k) \
        private(i, j) schedule(static, 1)
    for (i = k + 1; i < size; i++) {
      L[i][k] = M[i][k] / M[k][k];
      for (j = k + 1; j < size; j++)
        M[i][j] = M[i][j] - L[i][k] * M[k][j];
    }
  }

  OSCR_timer_stop(0);

  /* Saída de depuração: só é ativada compilando com -DDEBUG.
   * ATENÇÃO: não ativar durante as medições (perf/RAPL). A impressão das
   * matrizes, com O(N^2) chamadas a fprintf, dominaria o tempo de execução
   * e distorceria todas as métricas. O arquivo debug_ML.c não faz parte do
   * projeto. */
#ifdef DEBUG
#include "debug_ML.c"
#endif
}
