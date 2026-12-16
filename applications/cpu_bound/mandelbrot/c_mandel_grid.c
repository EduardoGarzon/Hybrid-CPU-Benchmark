/* ***********************************************************************
  This program is part of the
	OpenMP Source Code Repository

	http://www.pcg.ull.es/ompscr/
	e-mail: ompscr@etsii.ull.es

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.

  (Aviso de licença original do OmpSCR, mantido em inglês por ser texto legal.)
**************************************************************************

  ARQUIVO:    c_mandel_grid.c
  PROGRAMA:   Mandelbrot (conjunto de Mandelbrot em malha regular)
  VERSÃO:     2.0 (reescrito em 2025 para o TCC)

  FONTE DO ALGORITMO
    Repositório OmpSCR v2.0 (https://github.com/utpalbora/OmpSCR_v2.0),
    versão estendida do OpenMP Source Code Repository (DORTA et al., 2005).
    Autor original: F. de Sande.

  ALTERAÇÕES FEITAS PARA O TCC (v2.0)
    A versão original do OmpSCR (v1.x) sorteava os pontos do plano complexo
    (método de Monte Carlo), com um gerador de números aleatórios. Nesta
    versão, os pontos passaram a ser os de uma malha regular, percorrida
    linha a linha. Assim, todas as execuções calculam exatamente os mesmos
    pontos, o que torna o trabalho idêntico de uma execução para outra.

  O QUE O PROGRAMA FAZ
    O conjunto de Mandelbrot é uma figura do plano complexo. Para decidir se
    um ponto c pertence a ele, repete-se o cálculo
        z = z^2 + c,  começando com z = 0,
    até que |z| passe de 2 (o ponto "escapou" e não pertence ao conjunto)
    ou até atingir o limite de MAXITER repetições (o ponto é considerado
    parte do conjunto).
    O programa faz isso para cada ponto de uma malha de WIDTH x HEIGHT
    pontos sobre o retângulo [-2,0; 0,5] x [-1,125; 1,125] e soma o total de
    repetições feitas em todos os pontos. Esse total mede o trabalho
    realizado. Nenhuma imagem é gerada.
    O trabalho varia muito de ponto para ponto: pontos fora do conjunto
    escapam em poucas repetições, e pontos dentro dele vão até MAXITER.

  PERFIL DE USO DE RECURSOS
    Classificado no TCC como CPU-bound: o tempo de execução é dominado pelos
    cálculos feitos no processador, e não pela espera por dados da memória
    ou do disco.

  NATUREZA DOS CÁLCULOS
    Multiplicações e somas em ponto flutuante de dupla precisão (double).
    Cada repetição de z = z^2 + c depende do resultado da anterior, então
    as repetições de um mesmo ponto não podem ser feitas ao mesmo tempo.

  NATUREZA DO ACESSO AOS DADOS
    O programa quase não usa a memória: não há vetores nem matrizes. Cada
    ponto é calculado só a partir das suas coordenadas, e apenas o total de
    repetições é guardado.

  TIPO DE PARALELISMO
    Paralelismo de dados com OpenMP: o mesmo cálculo é aplicado a partes
    diferentes da malha, cada parte por uma thread (linha de execução que
    roda em um núcleo do processador).
      - As linhas da malha são divididas entre as threads com
        schedule(static): cada thread recebe uma faixa contígua de linhas,
        de mesmo tamanho, definida antes do início do laço.
      - O total de repetições é somado com reduction(+): cada thread soma
        em uma cópia própria, e o OpenMP junta as cópias no fim do laço.
    O número de threads é definido pela variável de ambiente
    OMP_NUM_THREADS.

  COMPILAÇÃO (a partir desta pasta; usa a biblioteca OmpSCR em Benchmark/ompscr)
    gcc -O2 -fopenmp -I../../../ompscr/include -o c_mandel_grid c_mandel_grid.c \
        ../../../ompscr/lib/libOmpSCR.a -lm

  USO
    OMP_NUM_THREADS=<threads> ./c_mandel_grid <WIDTH> <HEIGHT> <MAXITER>
      WIDTH   : número de colunas da malha (inteiro; padrão 3840)
      HEIGHT  : número de linhas da malha (inteiro; padrão 2160)
      MAXITER : limite de repetições por ponto (inteiro; padrão 5000).
                Quanto maior, mais longa a execução.
    Exemplo: OMP_NUM_THREADS=8 ./c_mandel_grid 3840 2160 20000

  SAÍDAS (na tela)
    - Relatório da biblioteca OmpSCR (função OSCR_report), com o tempo do
      temporizador "Total_time".
    - Uma linha final com número de threads, WIDTH, HEIGHT, MAXITER, total
      de repetições (TOTAL_ITERS) e tempo, em segundos.
    O tempo cobre só o laço que percorre a malha. No TCC, o tempo analisado
    não foi este: os scripts mediram o tempo total do processo com o perf
    (coluna wall_time_s).

  PARÂMETROS USADOS NO TCC
    WIDTH = 3840, HEIGHT = 2160 (resolução 4K, cerca de 8,3 milhões de
    pontos) e MAXITER = 20000 (definidos em
    Benchmark/scripts/programs/cpu_mandel.sh).
**************************************************************************/
#include "OmpSCR.h"
#include <stdlib.h>

#define NUM_ARGS       3
#define NUM_TIMERS     1

/* Retângulo do plano complexo coberto pela malha */
#define RE_MIN  -2.0
#define RE_MAX   0.5
#define IM_MIN  -1.125
#define IM_MAX   1.125

int main(int argc, char **argv) {
    int    NUMTHREADS;
    int    WIDTH, HEIGHT, MAXITER;
    long long total_iters = 0;
    double total_time;

    char *PARAM_NAMES[NUM_ARGS]    = {"Width (columns)", "Height (rows)", "Max iterations"};
    char *TIMERS_NAMES[NUM_TIMERS] = {"Total_time"};
    char *DEFAULT_VALUES[NUM_ARGS] = {"3840", "2160", "5000"};

    NUMTHREADS = omp_get_max_threads();
    OSCR_init(NUMTHREADS,
              "Mandelbrot set (deterministic grid scan)",
              "Use: c_mandel <width> <height> <maxiter>",
              NUM_ARGS, PARAM_NAMES, DEFAULT_VALUES,
              NUM_TIMERS, NUM_TIMERS, TIMERS_NAMES,
              argc, argv);

    WIDTH   = OSCR_getarg_int(1);
    HEIGHT  = OSCR_getarg_int(2);
    MAXITER = OSCR_getarg_int(3);
    NUMTHREADS = omp_get_max_threads();

    /* Distância entre dois pontos vizinhos da malha, em cada eixo */
    double re_step = (RE_MAX - RE_MIN) / (double)(WIDTH  - 1);
    double im_step = (IM_MAX - IM_MIN) / (double)(HEIGHT - 1);

    /* ------------------------------------------------------------------ *
     * Percorre a malha em paralelo.                                       *
     *                                                                     *
     * As linhas são divididas entre as threads em faixas contíguas de     *
     * mesmo tamanho (schedule(static)). Cada linha é independente das     *
     * outras, então as threads não precisam trocar dados entre si.        *
     *                                                                     *
     * Dentro de cada linha, as colunas são percorridas em ordem, e cada   *
     * ponto é calculado do início ao fim antes de passar ao próximo.      *
     *                                                                     *
     * total_iters: soma, com reduction(+), as repetições feitas por todas *
     * as threads. É o resultado impresso e mede o trabalho realizado.     *
     * ------------------------------------------------------------------ */
    OSCR_timer_start(0);

#pragma omp parallel for schedule(static) reduction(+: total_iters) \
        shared(WIDTH, HEIGHT, MAXITER, re_step, im_step)
    for (int row = 0; row < HEIGHT; row++) {
        double im = IM_MIN + row * im_step;

        for (int col = 0; col < WIDTH; col++) {
            double re = RE_MIN + col * re_step;

            /* Repetição de Mandelbrot: z = z^2 + c, com z inicial = 0 */
            double z_re = 0.0, z_im = 0.0, z_re2, z_im2, ztemp;
            int iter = 0;

            /* Os quadrados das partes real e imaginária são guardados para
               serem usados tanto no teste |z|^2 <= 4 quanto no próximo z */
            z_re2 = z_re * z_re;
            z_im2 = z_im * z_im;

            while (iter < MAXITER && z_re2 + z_im2 <= 4.0) {
                ztemp = z_re2 - z_im2 + re;
                z_im  = 2.0 * z_re * z_im + im;
                z_re  = ztemp;
                z_re2 = z_re * z_re;
                z_im2 = z_im * z_im;
                iter++;
            }
            total_iters += iter;
        }
    }

    OSCR_timer_stop(0);
    total_time = OSCR_timer_read(0);

    OSCR_report(1, TIMERS_NAMES);
    printf("\n\t# THREADS  WIDTH   HEIGHT  MAXITER  TOTAL_ITERS         TIME (secs.)\n");
    printf("\t%d\t   %d\t%d\t%d\t %lld\t    %lf\n",
           NUMTHREADS, WIDTH, HEIGHT, MAXITER, total_iters, total_time);

    return 0;
}
