/*************************************************************************
  ARQUIVO:    c_io_huffman.c
  PROGRAMA:   Huffman (compressão de arquivo pela codificação de Huffman)
  VERSÃO:     1.1 (2025)

  FONTE DO ALGORITMO
    Desenvolvido para o TCC por Luiz Eduardo Garzon de Oliveira, com apoio
    da ferramenta de inteligência artificial Claude Opus 4.7 (Anthropic),
    porque nenhuma implementação pública atendeu aos requisitos dos
    experimentos (Seção 3.3 da monografia). O algoritmo é a codificação de
    Huffman clássica, descrita na literatura (HENNESSY; PATTERSON, 2017).
    Arquivo de entrada: gerado pelo programa io_bound/file_generator
    (c_gen_file.c).
    Observação sobre o nome: a pasta se chama huffman_io_pipeline, mas o
    programa não tem paralelismo em pipeline (etapas diferentes rodando ao
    mesmo tempo em threads diferentes); as fases são executadas uma após a
    outra.

  O QUE O PROGRAMA FAZ
    A codificação de Huffman comprime dados dando códigos curtos (poucos
    bits) aos símbolos mais frequentes e códigos mais longos aos raros.
    Aqui, cada símbolo é um byte (256 valores possíveis). São três fases:
      Fase 1 — contagem de frequências (paralela):
        o arquivo é dividido em regiões, uma por thread. Cada thread lê a
        sua região em blocos de 32 MB e conta quantas vezes cada byte
        aparece, em uma tabela própria. No fim, as tabelas são somadas.
      Fase 2 — construção da árvore de Huffman (serial, rápida):
        com as 256 frequências, monta a árvore de Huffman usando um heap
        (fila de prioridade que entrega sempre o menor valor) e, a partir
        dela, a tabela com o código de bits de cada byte.
      Fase 3 — codificação e gravação (serial), repetida niter vezes:
        grava no arquivo de saída um cabeçalho com as 256 frequências (que
        permitiria decodificar o arquivo), lê a entrada em blocos de 32 MB,
        troca cada byte pelo seu código de bits e grava o resultado. A
        cada repetição, o arquivo de saída é sobrescrito.
    O programa não tem decodificador e não confere a saída.

  PERFIL DE USO DE RECURSOS
    Classificado no TCC como I/O-bound: o tempo de execução é limitado pela
    leitura e escrita no disco (E/S, entrada e saída), e não pelos cálculos
    nem pela memória.

  NATUREZA DOS CÁLCULOS
    Contagem de bytes (incrementos em uma tabela) e manipulação de bits
    (deslocamentos e operações lógicas) para montar os códigos. Não há
    ponto flutuante, exceto no cálculo do tamanho médio dos códigos.

  NATUREZA DO ACESSO AOS DADOS
    Leitura e escrita sequenciais. A entrada é lida uma vez na Fase 1 e uma
    vez em cada repetição da Fase 3 (com niter = 2, são 3 leituras de 4 GB),
    e o arquivo comprimido é gravado a cada repetição.
    Na memória, cada thread usa um buffer de 32 MB na Fase 1, e a Fase 3
    usa dois buffers de 32 MB.

  TIPO DE PARALELISMO
    Paralelismo de dados com OpenMP, só na Fase 1: uma região paralela
    (#pragma omp parallel) dá a cada thread (linha de execução que roda em
    um núcleo do processador) uma região fixa do arquivo, de mesmo tamanho.
    Cada thread conta as frequências em uma tabela própria, sem conflito
    com as outras; a soma das tabelas é feita depois, por uma única thread.
    As Fases 2 e 3 são executadas por uma única thread.
    O número de threads é definido pela variável de ambiente
    OMP_NUM_THREADS.

  COMPILAÇÃO (a partir desta pasta; usa a biblioteca OmpSCR em Benchmark/ompscr)
    gcc -O2 -fopenmp -I../../../ompscr/include -o c_io_huffman c_io_huffman.c \
        ../../../ompscr/lib/libOmpSCR.a -lm

  USO
    OMP_NUM_THREADS=<threads> ./c_io_huffman <input_file> <output_file> <niter>
      input_file  : arquivo a comprimir (padrão /mnt/hdd/input.dat)
      output_file : arquivo comprimido gerado (padrão /mnt/hdd/huffman.bin)
      niter       : número de repetições da Fase 3 (inteiro; padrão 5)
    Exemplo: OMP_NUM_THREADS=8 ./c_io_huffman input_data.dat huffman.bin 2

  SAÍDAS (na tela e em disco)
    - Na tela: tamanho do arquivo, nome da saída, número de repetições;
      tempo da Fase 1; tamanho médio dos códigos (bits por byte); tempo da
      Fase 3 e total; relatório da biblioteca OmpSCR (função OSCR_report)
      com os temporizadores "Phase1_freq", "Phase3_encode" e "Total"; e uma
      linha final com número de threads, arquivo, tamanho (GB), niter,
      tamanho médio dos códigos e tempo total, em segundos.
    - Em disco: o arquivo comprimido (output_file).
    O tempo total cobre as três fases. No TCC, o tempo analisado não foi
    este: os scripts mediram o tempo total do processo com o perf (coluna
    wall_time_s).

  PARÂMETROS USADOS NO TCC
    input_file = input_data.dat (4 GB) e output_file = huffman.bin, ambos
    em um HDD SATA de 2 TB, na pasta /scratch2/TESTES_IO_TCC/, e niter = 2
    (definidos em Benchmark/scripts/programs/io_huffman.sh).
    Antes de cada execução, os scripts esvaziaram o cache de páginas do
    sistema operacional (drop_caches), para que a leitura começasse pelo
    disco, e não por cópias guardadas na RAM.
**************************************************************************/

#include "OmpSCR.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <math.h>

#define NUM_ARGS    3
#define NUM_TIMERS  3
#define NSYMBOLS    256
#define CHUNK_MB    32L

/* ----------------------------------------------------------------------- */
/* Nó da árvore de Huffman: folhas guardam um símbolo (byte); nós internos  */
/* têm symbol = -1 e dois filhos                                            */
/* ----------------------------------------------------------------------- */
typedef struct HNode {
  uint64_t     freq;
  int          symbol;
  struct HNode *left, *right;
} HNode;

/* Código de Huffman de um símbolo: os bits e a quantidade de bits */
typedef struct {
  uint32_t bits;
  int      len;
} HCode;

/* ----------------------------------------------------------------------- */
/* Heap mínimo (fila de prioridade que entrega sempre o nó de menor         */
/* frequência)                                                              */
/* ----------------------------------------------------------------------- */
typedef struct { HNode **data; int size, cap; } MinHeap;

static MinHeap* heap_new(int cap) {
  MinHeap *h = malloc(sizeof(MinHeap));
  h->data = malloc(cap * sizeof(HNode *));
  h->size = 0; h->cap = cap;
  return h;
}

/* Insere um nó, mantendo o de menor frequência na raiz */
static void heap_insert(MinHeap *h, HNode *n) {
  int i = h->size++;
  h->data[i] = n;
  while (i > 0) {
    int p = (i-1)/2;
    if (h->data[p]->freq > h->data[i]->freq) {
      HNode *t = h->data[p]; h->data[p] = h->data[i]; h->data[i] = t;
      i = p;
    } else break;
  }
}

/* Remove e devolve o nó de menor frequência */
static HNode* heap_pop(MinHeap *h) {
  HNode *top = h->data[0];
  h->data[0] = h->data[--(h->size)];
  int i = 0;
  while (1) {
    int l=2*i+1, r=2*i+2, s=i;
    if (l < h->size && h->data[l]->freq < h->data[s]->freq) s=l;
    if (r < h->size && h->data[r]->freq < h->data[s]->freq) s=r;
    if (s==i) break;
    HNode *t=h->data[i]; h->data[i]=h->data[s]; h->data[s]=t;
    i=s;
  }
  return top;
}

/* Percorre a árvore e monta o código de cada símbolo: ir para a esquerda
   acrescenta um bit 0, ir para a direita acrescenta um bit 1 */
static void assign_codes(HNode *nd, uint32_t code, int depth,
                         HCode table[NSYMBOLS]) {
  if (!nd) return;
  if (nd->symbol >= 0) {
    table[nd->symbol].bits = code;
    table[nd->symbol].len  = depth == 0 ? 1 : depth;
    return;
  }
  assign_codes(nd->left,  (code<<1)|0, depth+1, table);
  assign_codes(nd->right, (code<<1)|1, depth+1, table);
}

/* Libera a memória da árvore */
static void free_tree(HNode *n) {
  if (!n) return;
  free_tree(n->left); free_tree(n->right); free(n);
}

/* ----------------------------------------------------------------------- */
int main(int argc, char **argv) {
  int    nthreads, niter;
  char  *input_file, *output_file;
  double total_time;

  char *PARAM_NAMES[NUM_ARGS]    = {"input_file", "output_file", "niter"};
  char *TIMERS_NAMES[NUM_TIMERS] = {"Phase1_freq", "Phase3_encode", "Total"};
  char *DEFAULT_VALUES[NUM_ARGS] = {"/mnt/hdd/input.dat",
                                    "/mnt/hdd/huffman.bin", "5"};

  nthreads = omp_get_max_threads();
  OSCR_init(nthreads,
            "Huffman encoding with I/O pipeline (HDD)",
            "Use: io_huffman <input> <output> <niter>",
            NUM_ARGS, PARAM_NAMES, DEFAULT_VALUES,
            NUM_TIMERS, NUM_TIMERS, TIMERS_NAMES,
            argc, argv);

  input_file  = OSCR_getarg_string(1);
  output_file = OSCR_getarg_string(2);
  niter       = OSCR_getarg_int(3);

  FILE *ft = fopen(input_file, "rb");
  if (!ft) { fprintf(stderr, "Error: cannot open '%s'\n", input_file); return 1; }
  fseek(ft, 0, SEEK_END);
  long long file_size = ftell(ft);
  fclose(ft);

  printf("Input file  : %s (%.2f GB)\n", input_file,
         (double)file_size/(1024.0*1024.0*1024.0));
  printf("Output file : %s\n", output_file);
  printf("Iterations  : %d\n\n", niter);

  long      chunk_bytes = CHUNK_MB * 1024L * 1024L;
  long long region_size = (file_size + nthreads - 1) / nthreads;

  /* =================================================================== */
  /* FASE 1 — contagem de frequências em paralelo                        */
  /* =================================================================== */
  OSCR_timer_start(0);
  OSCR_timer_start(2);

  /* Uma tabela de 256 contadores para cada thread */
  uint64_t (*tfreq)[NSYMBOLS] = calloc(nthreads, NSYMBOLS * sizeof(uint64_t));
  if (!tfreq) { fprintf(stderr, "Error: freq alloc\n"); return 1; }

#pragma omp parallel
  {
    int       tid       = omp_get_thread_num();
    long long reg_start = (long long)tid * region_size;
    long long reg_end   = reg_start + region_size;
    if (reg_end > file_size) reg_end = file_size;
    if (reg_start >= file_size) goto p1done;

    FILE *f = fopen(input_file, "rb");
    if (!f) goto p1done;
    fseek(f, reg_start, SEEK_SET);

    unsigned char *buf = malloc(chunk_bytes);
    if (!buf) { fclose(f); goto p1done; }

    long long pos = reg_start;
    while (pos < reg_end) {
      long to_read = chunk_bytes;
      if (pos + to_read > reg_end) to_read = (long)(reg_end - pos);
      long nr = (long)fread(buf, 1, to_read, f);
      if (nr <= 0) break;
      for (long i = 0; i < nr; i++) tfreq[tid][buf[i]]++;
      pos += nr;
    }
    free(buf);
    fclose(f);
    p1done:;
  }

  /* Soma as tabelas de todas as threads (feito por uma única thread) */
  uint64_t freq[NSYMBOLS] = {0};
  for (int t = 0; t < nthreads; t++)
    for (int s = 0; s < NSYMBOLS; s++)
      freq[s] += tfreq[t][s];
  free(tfreq);

  OSCR_timer_stop(0);
  printf("Phase 1 (freq count) : %.3f s\n", OSCR_timer_read(0));

  /* =================================================================== */
  /* FASE 2 — construção da árvore de Huffman (serial, rápida)           */
  /* =================================================================== */
  /* Cria uma folha para cada byte que apareceu no arquivo */
  MinHeap *heap = heap_new(NSYMBOLS * 2);
  for (int s = 0; s < NSYMBOLS; s++) {
    if (freq[s] > 0) {
      HNode *n = malloc(sizeof(HNode));
      n->freq = freq[s]; n->symbol = s; n->left = n->right = NULL;
      heap_insert(heap, n);
    }
  }
  /* Caso especial: arquivo com um único tipo de byte */
  if (heap->size == 1) {
    HNode *only = heap_pop(heap);
    HNode *root = malloc(sizeof(HNode));
    root->freq = only->freq; root->symbol = -1;
    root->left = only; root->right = NULL;
    heap_insert(heap, root);
  }
  /* Junta repetidamente os dois nós de menor frequência em um novo nó,
     até restar só a raiz da árvore */
  while (heap->size > 1) {
    HNode *a = heap_pop(heap), *b = heap_pop(heap);
    HNode *p = malloc(sizeof(HNode));
    p->freq = a->freq + b->freq; p->symbol = -1;
    p->left = a; p->right = b;
    heap_insert(heap, p);
  }
  HNode *tree = heap_pop(heap);
  free(heap->data); free(heap);

  HCode table[NSYMBOLS] = {{0,0}};
  assign_codes(tree, 0, 0, table);
  free_tree(tree);

  /* Tamanho médio dos códigos, em bits por byte da entrada */
  double avg_bits = 0.0;
  uint64_t total_syms = 0;
  for (int s = 0; s < NSYMBOLS; s++) {
    avg_bits   += freq[s] * table[s].len;
    total_syms += freq[s];
  }
  avg_bits /= (total_syms > 0 ? total_syms : 1);
  printf("Phase 2 (tree build) : done (avg code len %.2f bits/byte)\n", avg_bits);

  /* =================================================================== */
  /* FASE 3 — codificação e gravação bloco a bloco (niter vezes)         */
  /* =================================================================== */
  OSCR_timer_start(1);

  /*
   * A codificação é feita por uma única thread, um bloco de CHUNK_MB por
   * vez: cada bloco é lido do disco, convertido em bits e gravado logo em
   * seguida. Assim, a memória usada não depende do tamanho do arquivo.
   */
  long    ibuf_size = chunk_bytes;
  long    obuf_size = chunk_bytes + 1024; /* saída <= entrada, com folga */
  uint8_t *ibuf = malloc(ibuf_size);
  uint8_t *obuf = malloc(obuf_size);
  if (!ibuf || !obuf) {
    fprintf(stderr, "Error: encode buffer alloc failed (%ld MB each)\n",
            CHUNK_MB);
    return 1;
  }

  for (int iter = 0; iter < niter; iter++) {
    FILE *fout = fopen(output_file, "wb");
    if (!fout) {
      fprintf(stderr, "Error: cannot open output '%s'\n", output_file);
      return 1;
    }

    /* Cabeçalho: as 256 frequências (uint64_t), que permitiriam decodificar */
    fwrite(freq, sizeof(uint64_t), NSYMBOLS, fout);

    FILE *fenc = fopen(input_file, "rb");
    if (!fenc) {
      fprintf(stderr, "Error: cannot reopen input\n"); return 1;
    }

    long long pos   = 0;
    long      obyte = 0;   /* byte atual do buffer de saída       */
    int       obit  = 7;   /* próximo bit livre nesse byte (7..0) */
    obuf[0] = 0;

    while (pos < file_size) {
      long to_read = ibuf_size;
      if (pos + to_read > file_size) to_read = (long)(file_size - pos);
      long nr = (long)fread(ibuf, 1, to_read, fenc);
      if (nr <= 0) break;

      /* Codifica o bloco: troca cada byte pela sua sequência de bits */
      for (long i = 0; i < nr; i++) {
        uint32_t code = table[ibuf[i]].bits;
        int      len  = table[ibuf[i]].len;
        for (int b = len - 1; b >= 0; b--) {
          if ((code >> b) & 1) obuf[obyte] |=  (1u << obit);
          else                 obuf[obyte] &= ~(1u << obit);
          if (--obit < 0) {
            obit = 7;
            obyte++;
            if (obyte >= obuf_size - 1) {
              fwrite(obuf, 1, obyte, fout);
              obuf[0] = 0;
              obyte   = 0;
            }
            obuf[obyte] = 0;
          }
        }
      }

      /* Grava os bytes completos acumulados neste bloco */
      if (obyte > 0) {
        fwrite(obuf, 1, obyte, fout);
        uint8_t carry = obuf[obyte]; /* guarda o byte incompleto */
        obuf[0] = carry;
        obyte   = 0;
      }

      pos += nr;
    }

    /* Grava o último byte, se tiver bits pendentes */
    if (obit < 7)
      fwrite(obuf, 1, 1, fout);

    fclose(fenc);
    fclose(fout);
  }

  free(ibuf); free(obuf);

  OSCR_timer_stop(1);
  OSCR_timer_stop(2);

  double t_encode = OSCR_timer_read(1);
  total_time      = OSCR_timer_read(2);

  printf("Phase 3 (encode+write): %.3f s\n", t_encode);
  printf("Total                 : %.3f s\n\n", total_time);

  OSCR_report(3, TIMERS_NAMES);
  printf("\n\t# THREADS  INPUT          SIZE_GB  NITER  AVG_BITS  TIME (secs.)\n");
  printf("\t%d\t   %-15s%.2f\t %d\t  %.2f\t   %.3f\n",
         nthreads, input_file,
         (double)file_size/(1024.0*1024.0*1024.0),
         niter, avg_bits, total_time);

  return 0;
}
