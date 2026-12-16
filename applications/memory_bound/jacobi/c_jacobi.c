/* ***********************************************************************
  This program is part of the
        OpenMP Source Code Repository

        http://www.pcg.ull.es/ompscr/
        e-mail: ompscr@etsii.ull.es

   Copyright (c) 2004, OmpSCR Group
   All rights reserved.

   Redistribution and use in source and binary forms, with or without modification,
   are permitted provided that the following conditions are met:
     * Redistributions of source code must retain the above copyright notice,
       this list of conditions and the following disclaimer.
     * Redistributions in binary form must reproduce the above copyright notice,
       this list of conditions and the following disclaimer in the documentation
       and/or other materials provided with the distribution.
     * Neither the name of the University of La Laguna nor the names of its contributors
       may be used to endorse or promote products derived from this software without
       specific prior written permission.

   THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
   AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
   WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED.
   IN NO EVENT SHALL THE COPYRIGHT OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT,
   INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING,
   BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA,
   OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY,
   WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
   ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY
   OF SUCH DAMAGE.

  (Aviso de licença original do OmpSCR, mantido em inglês por ser texto legal.)
**************************************************************************

  ARQUIVO:    c_jacobi.c (no OmpSCR: c_jacobi02.c, versão 2 do Jacobi)
  PROGRAMA:   Jacobi (solução da equação de Helmholtz pelo método de Jacobi)
  VERSÃO:     1.2 (original de outubro de 2004; revisado em 2025 para o TCC)

  FONTE DO ALGORITMO
    Repositório OmpSCR v2.0 (https://github.com/utpalbora/OmpSCR_v2.0),
    versão estendida do OpenMP Source Code Repository (DORTA et al., 2005).
    Autores originais:
      Joseph Robicheaux, Kuck and Associates, Inc. (KAI), 1998 (autor);
      Sanjiv Shah, Kuck and Associates, Inc. (KAI), 1998 (modificações);
      Dieter an Mey, Aachen University (RWTH), 1999-2003 (esta versão).
    Contato original: ompscr@etsii.ull.es

  ALTERAÇÕES FEITAS PARA O TCC (v1.2)
    - initialize(): as coordenadas xx e yy eram do tipo int e perdiam a
      parte fracionária, o que corrompia o termo f. Passaram a double.
    - error_check(): o espaçamento dy era calculado com (n-2) em vez de
      (m-1). Corrigido para (m-1).
    - A tolerância padrão passou a 0,0, para que o programa sempre execute
      exatamente mits iterações, sem parar antes por convergência. Assim, o
      trabalho é o mesmo em todas as execuções.

  O QUE O PROGRAMA FAZ
    Resolve numericamente a equação de Helmholtz em duas dimensões:
        d2u/dx2 + d2u/dy2 - alpha * u = f(x, y)
    sobre uma grade de n x m pontos. O método de Jacobi começa com u = 0 e
    melhora a solução aos poucos: a cada iteração, o novo valor de cada
    ponto é calculado a partir do valor anterior do próprio ponto e dos
    seus quatro vizinhos (norte, sul, leste e oeste). Esse padrão de cálculo
    é chamado de estêncil de cinco pontos.
    O termo f é escolhido de modo que a solução exata seja conhecida,
    u(x,y) = (1 - x^2)(1 - y^2). Ao final, o programa compara a solução
    obtida com a exata (error_check).

  PERFIL DE USO DE RECURSOS
    Classificado no TCC como memory-bound: o tempo de execução é limitado
    pela velocidade com que os dados chegam da memória, e não pelos
    cálculos.

  NATUREZA DOS CÁLCULOS
    Estêncil de cinco pontos em ponto flutuante de dupla precisão (double):
    cerca de 13 operações por ponto, para seis valores lidos e um escrito.
    São poucas operações para cada byte lido da memória (baixa intensidade
    aritmética).

  NATUREZA DO ACESSO AOS DADOS
    Acesso regular, linha a linha, a três grades de n x m valores double:
    u (solução atual), uold (cópia da solução anterior) e f (termo da
    equação). Com n = m = 8192, cada grade ocupa 512 MB, e as três somam
    1,5 GB, mais de 40 vezes os 36 MB da cache L3 do i9-14900K (a maior
    memória rápida dentro do processador). Por isso, a cada iteração, as
    grades precisam ser lidas de novo da memória principal (RAM).

  TIPO DE PARALELISMO
    Paralelismo de dados com OpenMP. As iterações são feitas em sequência;
    dentro de cada uma, uma região paralela executa dois laços, cada um
    dividido entre as threads (linhas de execução, cada uma rodando em um
    núcleo do processador). Sem a cláusula schedule, o GCC usa a divisão
    estática: cada thread recebe um bloco contíguo de linhas da grade.
      1. cópia de u para uold;
      2. aplicação do estêncil, com o resíduo (medida do quanto a solução
         ainda muda) somado por reduction(+): cada thread soma em uma cópia
         própria, e o OpenMP junta as cópias no fim do laço.
    Ao fim de cada laço há uma barreira implícita: nenhuma thread começa o
    estêncil antes de a cópia inteira terminar, e o resíduo só é lido
    depois que todas terminaram o estêncil.
    O número de threads é definido pela variável de ambiente
    OMP_NUM_THREADS.

  LIMITAÇÕES CONHECIDAS
    - O programa só funciona corretamente com n = m. As funções
      initialize() e error_check() posicionam os pontos com o índice
      j*n + i, e a função jacobi() com i + m*j; os dois só coincidem quando
      n = m. O TCC usou n = m = 8192.
    - A mensagem impressa "Working set (u + uold)" considera só duas das
      três grades (1024 MB). O total real, incluindo f, é 1,5 GB.

  COMPILAÇÃO (a partir desta pasta; usa a biblioteca OmpSCR em Benchmark/ompscr)
    gcc -O2 -fopenmp -I../../../ompscr/include -o c_jacobi c_jacobi.c \
        ../../../ompscr/lib/libOmpSCR.a -lm

  USO
    OMP_NUM_THREADS=<threads> ./c_jacobi <n> <m> <alpha> <relax> <tol> <mits>
      n     : número de pontos da grade na direção X (inteiro; padrão 8192)
      m     : número de pontos da grade na direção Y (inteiro; padrão 8192)
      alpha : constante da equação de Helmholtz, maior que 0 (padrão 0.8)
      relax : fator de relaxação; 1.0 corresponde ao método de Jacobi puro
              (padrão 1.0)
      tol   : tolerância de erro; 0.0 faz executar todas as mits iterações
              (padrão 0.0)
      mits  : número máximo de iterações (inteiro; padrão 100)
    Exemplo: OMP_NUM_THREADS=8 ./c_jacobi 8192 8192 0.8 1.0 0.0 1000

  SAÍDAS (na tela)
    - Parâmetros recebidos e memória ocupada por u e uold (MB).
    - Número de iterações executadas e resíduo final.
    - Tempo decorrido (s) e desempenho em MFlops (milhões de operações de
      ponto flutuante por segundo, considerando 13 operações por ponto).
    - Erro da solução em relação à solução exata.
    - Relatório da biblioteca OmpSCR (função OSCR_report), com o tempo do
      temporizador "Total_time".
    O tempo cobre a função jacobi(), incluindo a alocação da grade uold; a
    alocação e a inicialização de u e f ficam de fora. No TCC, o tempo
    analisado não foi este: os scripts mediram o tempo total do processo
    com o perf (coluna wall_time_s).

  PARÂMETROS USADOS NO TCC
    n = 8192, m = 8192, alpha = 0.8, relax = 1.0, tol = 0.0 e mits = 1000
    (definidos em Benchmark/scripts/programs/mem_jacobi.sh).
**************************************************************************/

#include <stdio.h>
#include <math.h>
#include <stdlib.h>
#include "OmpSCR.h"

#define U(i,j) u[(i)*n+(j)]
#define F(i,j) f[(i)*n+(j)]
#define NUM_ARGS   6
#define NUM_TIMERS 1

int n, m, mits;
double tol, relax, alpha;

void jacobi(int n, int m, double dx, double dy,
            double alpha, double omega,
            double *u, double *f,
            double tol, int maxit);

/* ----------------------------------------------------------------------- */
/*
 * Inicializa a grade u com zeros e calcula o termo f, escolhido para que a
 * solução exata seja u(x,y) = (1 - x^2)(1 - y^2).
 *
 * xx e yy são double porque as coordenadas (-1.0 + dx*(i-1)) têm parte
 * fracionária, que seria descartada em um int e deixaria F(j,i) errado.
 * (Difere do OmpSCR original; ver ALTERAÇÕES no cabeçalho.)
 */
void initialize(int n, int m, double alpha,
                double *dx, double *dy,
                double *u, double *f)
{
  int i, j;
  double xx, yy;   /* double: coordenadas com parte fracionária */

  *dx = 2.0 / (n - 1);
  *dy = 2.0 / (m - 1);

  for (j = 0; j < m; j++) {
    for (i = 0; i < n; i++) {
      xx = -1.0 + *dx * (i - 1);
      yy = -1.0 + *dy * (j - 1);
      U(j, i) = 0.0;
      F(j, i) = -alpha * (1.0 - xx*xx) * (1.0 - yy*yy)
                - 2.0  * (1.0 - xx*xx)
                - 2.0  * (1.0 - yy*yy);
    }
  }
}

/* ----------------------------------------------------------------------- */
/*
 * Compara a solução calculada com a solução exata u(x,y) = (1-x^2)(1-y^2)
 * e imprime o erro.
 *
 * O espaçamento dy é 2/(m-1), o mesmo usado em initialize().
 * (Difere do OmpSCR original; ver ALTERAÇÕES no cabeçalho.)
 */
void error_check(int n, int m, double alpha,
                 double dx, double dy,
                 double *u, double *f)
{
  int i, j;
  double xx, yy, temp, error;

  dx = 2.0 / (n - 1);
  dy = 2.0 / (m - 1);   /* mesmo espaçamento de initialize() */
  error = 0.0;

  for (j = 0; j < m; j++) {
    for (i = 0; i < n; i++) {
      xx = -1.0 + dx * (i - 1);
      yy = -1.0 + dy * (j - 1);
      temp = U(j, i) - (1.0 - xx*xx) * (1.0 - yy*yy);
      error += temp * temp;
    }
  }

  error = sqrt(error) / (n * m);
  printf("Solution Error : %g\n", error);
}

/* ----------------------------------------------------------------------- */
int main(int argc, char **argv) {
  double *u, *f, dx, dy;
  double dt, mflops;
  int NUMTHREADS;

  char *PARAM_NAMES[NUM_ARGS] = {
    "Grid dimension X =", "Grid dimension Y =",
    "Helmholtz constant =", "Relaxation parameter =",
    "Error tolerance =", "Max iterations ="
  };
  char *TIMERS_NAMES[NUM_TIMERS] = {"Total_time"};
  char *DEFAULT_VALUES[NUM_ARGS] = {"8192", "8192", "0.8", "1.0", "0.0", "100"};

  NUMTHREADS = omp_get_max_threads();
  OSCR_init(NUMTHREADS,
            "Jacobi solver v2 — Helmholtz 2D stencil",
            "Use: c_jacobi02 <n> <m> <alpha> <relax> <tol> <mits>",
            NUM_ARGS, PARAM_NAMES, DEFAULT_VALUES,
            NUM_TIMERS, NUM_TIMERS, TIMERS_NAMES,
            argc, argv);

  n     = OSCR_getarg_int(1);
  m     = OSCR_getarg_int(2);
  alpha = OSCR_getarg_double(3);
  relax = OSCR_getarg_double(4);
  tol   = OSCR_getarg_double(5);
  mits  = OSCR_getarg_int(6);

  printf("-> n=%d m=%d alpha=%g relax=%g tol=%g mits=%d\n",
         n, m, alpha, relax, tol, mits);

  double footprint_mb = 2.0 * n * m * sizeof(double) / (1024.0 * 1024.0);
  printf("Working set (u + uold): %.1f MB\n\n", footprint_mb);

  u = (double *)OSCR_calloc(n * m, sizeof(double));
  f = (double *)OSCR_calloc(n * m, sizeof(double));

  initialize(n, m, alpha, &dx, &dy, u, f);

  OSCR_timer_start(0);
  jacobi(n, m, dx, dy, alpha, relax, u, f, tol, mits);
  OSCR_timer_stop(0);

  dt = OSCR_timer_read(0);
  printf("Elapsed time  : %12.6f s\n", dt);
  mflops = (0.000001 * mits * (m - 2) * (n - 2) * 13) / dt;
  printf("MFlops        : %12.6g (%d iters, %dx%d grid)\n", mflops, mits, m, n);

  error_check(n, m, alpha, dx, dy, u, f);
  OSCR_report(1, TIMERS_NAMES);

  return 0;
}

/* ----------------------------------------------------------------------- */
/*
 * Resolve a equação de Helmholtz 2D pelo método de Jacobi.
 *
 * Estratégia OpenMP (versão 2 do OmpSCR):
 *   - Uma única região paralela (#pragma omp parallel) por iteração
 *     envolve os dois laços: a cópia de u para uold e o estêncil.
 *   - A barreira implícita ao fim de cada #pragma omp for garante que a
 *     cópia inteira termine antes de qualquer thread começar o estêncil, e
 *     que o estêncil inteiro termine antes de o resíduo ser lido.
 *   - reduction(+:error) soma com segurança as parcelas do resíduo
 *     calculadas por cada thread.
 *
 * Uso da memória:
 *   - Cada iteração lê uold (o ponto e seus 4 vizinhos) e f, e escreve u.
 *   - Com n = m = 8192, as três grades somam 1,5 GB, muito mais que a
 *     cache L3, então os dados vêm da memória principal a cada iteração.
 *   - Cerca de 13 operações de ponto flutuante por ponto, para seis
 *     valores lidos e um escrito: poucas operações por byte lido.
 */
void jacobi(const int n, const int m, double dx, double dy,
            double alpha, double omega,
            double *u, double *f,
            double tol, int maxit)
{
  int i, j, k;
  double error, resid, ax, ay, b;
  double *uold;

  uold = (double *)OSCR_calloc(n * m, sizeof(double));

  ax = 1.0 / (dx * dx);                          /* coeficiente na direção X */
  ay = 1.0 / (dy * dy);                          /* coeficiente na direção Y */
  b  = -2.0/(dx*dx) - 2.0/(dy*dy) - alpha;       /* coeficiente do centro    */

  error = 10.0 * tol + 1.0;   /* garante ao menos uma iteração quando tol = 0 */
  k = 1;

  while (k <= maxit && error > tol) {

    error = 0.0;

#pragma omp parallel private(resid, i)
    {
      /* --- copia a solução atual para uold ------------------------------ */
#pragma omp for
      for (j = 0; j < m; j++)
        for (i = 0; i < n; i++)
          uold[i + m*j] = u[i + m*j];
      /* barreira implícita: todas as threads terminam a cópia antes do estêncil */

      /* --- aplica o estêncil de 5 pontos e acumula o resíduo ------------- */
#pragma omp for reduction(+:error)
      for (j = 1; j < m-1; j++)
        for (i = 1; i < n-1; i++) {
          resid = (
              ax * (uold[i-1 + m*j] + uold[i+1 + m*j])
            + ay * (uold[i + m*(j-1)] + uold[i + m*(j+1)])
            + b  *  uold[i + m*j]
            - f[i + m*j]
          ) / b;

          u[i + m*j] = uold[i + m*j] - omega * resid;
          error += resid * resid;
        }
      /* barreira implícita: a soma do resíduo está completa antes de ser lida */

    } /* fim da região paralela */

    k++;
    error = sqrt(error) / (n * m);

  } /* while */

  printf("Total iterations : %d\n", k - 1);
  printf("Residual         : %.15f\n\n", error);

  free(uold);
}
