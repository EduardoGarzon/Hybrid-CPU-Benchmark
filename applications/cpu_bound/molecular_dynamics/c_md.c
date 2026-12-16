/* ***********************************************************************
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

  ARQUIVO:    c_md.c
  PROGRAMA:   Molecular Dynamics (dinâmica molecular)
  VERSÃO:     1.1 (original de maio de 2004; revisado em 2025 para o TCC)

  FONTE DO ALGORITMO
    Repositório OmpSCR v2.0 (https://github.com/utpalbora/OmpSCR_v2.0),
    versão estendida do OpenMP Source Code Repository (DORTA et al., 2005).
    Autor original: Bill Magro, Kuck and Associates, Inc. (KAI), 1998.
    Contato original: sande@csi.ull.es

  ALTERAÇÕES FEITAS PARA O TCC (v1.1)
    - compute(): o cálculo da energia cinética usava vel[j] com j == np,
      ou seja, lia uma posição além do fim do vetor. Corrigido para vel[i].
    - compute(): o vetor temporário rij era compartilhado entre as threads
      (ver PARALELISMO). Como cada thread escrevia nele ao mesmo tempo, uma
      podia sobrescrever o valor da outra no meio do cálculo (condição de
      corrida), corrompendo as forças. Passou a ser privado de cada thread.

  O QUE O PROGRAMA FAZ
    Simula o movimento de NPARTS partículas dentro de uma caixa
    tridimensional de lado 10. Cada par de partículas se atrai ou se repele
    conforme a distância entre elas (potencial de par). A cada passo de
    tempo, o programa:
      1. calcula a força que todas as outras partículas exercem sobre cada
         partícula (compute);
      2. atualiza posição, velocidade e aceleração de cada partícula pelo
         método de integração de Verlet com velocidades (update).
    Como todas as partículas interagem entre si, o número de pares cresce
    com o quadrado de NPARTS: com 4096 partículas, são cerca de 16,8 milhões
    de pares por passo.

  PERFIL DE USO DE RECURSOS
    Classificado no TCC como CPU-bound: o tempo de execução é dominado pelos
    cálculos feitos no processador, e não pela espera por dados da memória
    ou do disco.

  NATUREZA DOS CÁLCULOS
    Operações em ponto flutuante de dupla precisão (double): somas,
    multiplicações, divisões, raiz quadrada (sqrt) e funções
    trigonométricas (sin, cos) com potência (pow).

  NATUREZA DO ACESSO AOS DADOS
    Acesso regular a quatro vetores (posição, velocidade, força e
    aceleração), cada um com NPARTS x 3 valores double. Com NPARTS = 4096,
    os quatro somam 384 KiB, menos que a cache L2 de um P-core (2 MB).
    A cache é uma memória pequena e rápida dentro do processador; quando
    os dados cabem nela, o núcleo quase não precisa buscar dados na
    memória principal (RAM).

  TIPO DE PARALELISMO
    Paralelismo de dados com OpenMP: o mesmo cálculo é aplicado a partes
    diferentes dos dados, cada parte por uma thread (linha de execução que
    roda em um núcleo do processador).
      - compute(): o laço sobre as partículas é dividido entre as threads.
        Sem a cláusula schedule, o GCC usa a divisão estática: cada thread
        recebe um bloco contíguo de partículas de tamanho igual. As
        energias são somadas com reduction(+): cada thread soma em uma
        cópia própria, e o OpenMP junta as cópias no fim do laço.
      - update(): o laço sobre as partículas também é dividido entre as
        threads, com a mesma divisão estática.
    O número de threads é definido pela variável de ambiente
    OMP_NUM_THREADS.

  COMPILAÇÃO (a partir desta pasta; usa a biblioteca OmpSCR em Benchmark/ompscr)
    gcc -O2 -fopenmp -I../../../ompscr/include -o c_md c_md.c \
        ../../../ompscr/lib/libOmpSCR.a -lm

  USO
    OMP_NUM_THREADS=<threads> ./c_md <NPARTS> <NSTEPS>
      NPARTS : número de partículas (inteiro; padrão 4096)
      NSTEPS : número de passos de tempo da simulação (inteiro; padrão 20)
    Exemplo: OMP_NUM_THREADS=8 ./c_md 4096 1200
    As posições iniciais são sorteadas com semente fixa (4711), então todas
    as execuções simulam exatamente o mesmo sistema.

  SAÍDAS (na tela)
    - Relatório da biblioteca OmpSCR (função OSCR_report), com o tempo do
      temporizador "Total_time".
    - Uma linha final com o número de threads e o tempo, em segundos.
    O tempo cobre só a simulação (1 cálculo inicial de forças + NSTEPS
    passos); a alocação e a inicialização ficam de fora. As energias
    calculadas não são impressas. No TCC, o tempo analisado não foi este:
    os scripts mediram o tempo total do processo com o perf
    (coluna wall_time_s).

  PARÂMETROS USADOS NO TCC
    NPARTS = 4096 e NSTEPS = 1200 (definidos em
    Benchmark/scripts/programs/cpu_md.sh).
**************************************************************************/
#include "OmpSCR.h"
#include <math.h>

#ifndef RAND_MAX
#define RAND_MAX 0x7fff
#endif

#ifndef M_PI_2
#define M_PI_2   1.57079632679489661923  /* pi/2 */
#endif

#define NUM_ARGS        2
#define NUM_TIMERS      1
#define DEFAULT_NPARTS  4096
#define DEFAULT_NSTEPS  20
#define USAGE_STR       "NPARTS NSTEPS"
#define NDIM            3

int NPARTS;       /* Número de partículas */
int NSTEPS;       /* Número de passos da simulação */

typedef double vnd_t[NDIM];

/* -----------------------------------------------------------------------
                          PROTÓTIPOS
 * ----------------------------------------------------------------------- */
double v(double x);
double dv(double x);
void initialize(int np, int nd, vnd_t box, vnd_t *pos, vnd_t *vel, vnd_t *acc);
double dist(int nd, vnd_t r1, vnd_t r2, vnd_t dr);
double dot_prod(int n, vnd_t x, vnd_t y);
void compute(int np, int nd, vnd_t *pos, vnd_t *vel, double mass, vnd_t *f,
             double *pot_p, double *kin_p);
void update(int np, int nd, vnd_t *pos, vnd_t *vel, vnd_t *f, vnd_t *a,
            double mass, double dt);
int main(int argc, char **argv);

/* -----------------------------------------------------------------------
                          IMPLEMENTAÇÃO
 * ----------------------------------------------------------------------- */

/*
 * Potencial de par: energia de interação entre duas partículas a uma
 * distância x. Vale sin(x)^2 até x = pi/2 e fica constante em 1 a partir daí.
 */
double v(double x) {
  if (x < M_PI_2)
    return pow(sin(x), 2.0);
  else
    return 1.0;
}

/*
 * Derivada do potencial de par (usada para obter a força).
 */
double dv(double x) {
  if (x < M_PI_2)
    return 2.0 * sin(x) * cos(x);
  else
    return 0.0;
}

/*
 * Inicializa as partículas: posições sorteadas dentro da caixa (semente fixa),
 * velocidades e acelerações iguais a zero.
 */
void initialize(int np, int nd, vnd_t box, vnd_t *pos, vnd_t *vel, vnd_t *acc) {
  int i, j;
  double x;

  srand(4711L);
  for (i = 0; i < np; i++) {
    for (j = 0; j < nd; j++) {
      x = rand() % 10000 / (double)10000.0;
      pos[i][j] = box[j] * x;
      vel[i][j] = 0.0;
      acc[i][j] = 0.0;
    }
  }
}

/*
 * Calcula o vetor deslocamento entre duas partículas (em dr) e devolve a
 * distância entre elas.
 */
double dist(int nd, vnd_t r1, vnd_t r2, vnd_t dr) {
  int i;
  double d = 0.0;

  for (i = 0; i < nd; i++) {
    dr[i] = r1[i] - r2[i];
    d += dr[i] * dr[i];
  }
  return sqrt(d);
}

/*
 * Produto escalar de dois vetores de nd dimensões.
 */
double dot_prod(int n, vnd_t x, vnd_t y) {
  int i;
  double t = 0.0;

  for (i = 0; i < n; i++)
    t += x[i] * y[i];
  return t;
}

/*
 * Calcula a força sobre cada partícula, somando a contribuição de todas as
 * outras (todos os pares), e as energias potencial e cinética do sistema.
 *
 * rij guarda o deslocamento entre duas partículas durante o cálculo. Ele é
 * declarado dentro do laço paralelo, para que cada thread tenha a sua cópia:
 * se fosse compartilhado, as threads sobrescreveriam o valor umas das outras
 * (condição de corrida) e as forças sairiam erradas.
 *
 * A energia cinética é a soma de |vel[i]|^2, isto é,
 * dot_prod(vel[i], vel[i]).
 *
 * Esses dois pontos diferem do OmpSCR original (ver ALTERAÇÕES no
 * cabeçalho).
 */
void compute(int np, int nd, vnd_t *pos, vnd_t *vel,
             double mass, vnd_t *f, double *pot_p, double *kin_p) {
  int i, j, k;
  double pot, kin;

  pot = 0.0;
  kin = 0.0;

#pragma omp parallel for default(shared) \
        private(i, j, k) \
        reduction(+: pot, kin)
  for (i = 0; i < np; i++) {
    vnd_t rij;   /* declarado dentro da região paralela: cada thread tem a
                    sua cópia e não há condição de corrida */
    double d;

    /* Zera a força sobre a partícula i antes de acumular */
    for (j = 0; j < nd; j++)
      f[i][j] = 0.0;

    /* Acumula a força exercida por todas as outras partículas */
    for (j = 0; j < np; j++) {
      if (i != j) {
        d = dist(nd, pos[i], pos[j], rij);
        pot += 0.5 * v(d);
        for (k = 0; k < nd; k++)
          f[i][k] -= rij[k] * dv(d) / d;
      }
    }

    /* Contribuição da partícula i para a energia cinética: |vel[i]|^2 */
    kin += dot_prod(nd, vel[i], vel[i]);
  }

  kin  = kin * 0.5 * mass;
  *pot_p = pot;
  *kin_p = kin;
}

/*
 * Um passo de integração no tempo pelo método de Verlet com velocidades:
 * atualiza posição, velocidade e aceleração de cada partícula a partir da
 * força calculada em compute().
 */
void update(int np, int nd, vnd_t *pos, vnd_t *vel, vnd_t *f, vnd_t *a,
            double mass, double dt) {
  int i, j;
  double rmass = 1.0 / mass;

#pragma omp parallel for default(shared) private(i, j) firstprivate(rmass, dt)
  for (i = 0; i < np; i++) {
    for (j = 0; j < nd; j++) {
      pos[i][j] = pos[i][j] + vel[i][j] * dt + 0.5 * dt * dt * a[i][j];
      vel[i][j] = vel[i][j] + 0.5 * dt * (f[i][j] * rmass + a[i][j]);
      a[i][j]   = f[i][j] * rmass;
    }
  }
}

/* ----------------------------------------------------------------------- */
int main(int argc, char **argv) {
  double mass = 1.0;
  double dt   = 1.0e-4;
  vnd_t  box;
  vnd_t *position;
  vnd_t *velocity;
  vnd_t *force;
  vnd_t *accel;
  double potential, kinetic, E0;
  int    i;
  int    NUMTHREADS;
  double total_time;

  char *PARAM_NAMES[NUM_ARGS]    = {"Nparts", "Nsteps"};
  char *TIMERS_NAMES[NUM_TIMERS] = {"Total_time"};
  char *DEFAULT_VALUES[NUM_ARGS] = {"4096", "20"};

  NUMTHREADS = omp_get_max_threads();
  OSCR_init(NUMTHREADS,
            "Molecular dynamics simulation (velocity Verlet)",
            "Use: c_md <Nparts> <Nsteps>",
            NUM_ARGS, PARAM_NAMES, DEFAULT_VALUES,
            NUM_TIMERS, NUM_TIMERS, TIMERS_NAMES,
            argc, argv);

  NPARTS = OSCR_getarg_int(1);
  NSTEPS = OSCR_getarg_int(2);

  position = OSCR_calloc(NPARTS, sizeof(vnd_t));
  velocity = OSCR_calloc(NPARTS, sizeof(vnd_t));
  force    = OSCR_calloc(NPARTS, sizeof(vnd_t));
  accel    = OSCR_calloc(NPARTS, sizeof(vnd_t));

  NUMTHREADS = omp_get_max_threads();
  for (i = 0; i < NDIM; i++)
    box[i] = 10.0;

  initialize(NPARTS, NDIM, box, position, velocity, accel);

  OSCR_timer_start(0);

  /* Cálculo inicial das forças e das energias */
  compute(NPARTS, NDIM, position, velocity, mass, force, &potential, &kinetic);
  E0 = potential + kinetic;

  /* Laço principal: NSTEPS passos de tempo */
  for (i = 0; i < NSTEPS; i++) {
    compute(NPARTS, NDIM, position, velocity, mass, force, &potential, &kinetic);
    update(NPARTS, NDIM, position, velocity, force, accel, mass, dt);
  }

  OSCR_timer_stop(0);
  total_time = OSCR_timer_read(0);

  OSCR_report(1, TIMERS_NAMES);
  printf("\n\t# THREADS\tTIME (secs.)\n");
  printf("\t%d\t\t%14.6lf\n", NUMTHREADS, total_time);

  return 0;
}
