/*************************************************************************
  ARQUIVO:    c_gen_file.c (o binário usado no TCC chama-se gen_file)
  PROGRAMA:   Gerador do arquivo de entrada dos programas I/O-bound
  VERSÃO:     1.0 (2025)

  FONTE
    Desenvolvido para o TCC por Luiz Eduardo Garzon de Oliveira, com apoio
    da ferramenta de inteligência artificial Claude Opus 4.7 (Anthropic),
    junto com os três programas I/O-bound (Seção 3.3 da monografia).
    Este programa não é um dos programas avaliados: ele só prepara o
    arquivo que os outros leem, e deve ser executado antes da coleta.

  O QUE O PROGRAMA FAZ
    Cria um arquivo de size_gb gigabytes, usado como entrada pelos três
    programas I/O-bound: External Merge Sort, Parallel Grep e Huffman.
    O arquivo é texto puro, formado por linhas de 80 bytes:
      - 79 caracteres sorteados entre os caracteres ASCII visíveis
        (códigos 33 a 126: letras, dígitos e símbolos, sem espaço);
      - uma quebra de linha ('\n').
    Em uma única linha, sorteada, os 10 primeiros caracteres são
    substituídos pelo padrão "TCCPATTERN", que o Parallel Grep procura.
    Cada programa I/O-bound interpreta o mesmo arquivo de um jeito:
      - o External Merge Sort lê os bytes como números inteiros de 64 bits
        (cada grupo de 8 bytes vira um número) e os ordena;
      - o Parallel Grep lê o texto e procura o padrão;
      - o Huffman lê os bytes como símbolos e conta a frequência de cada um
        (são 95 símbolos diferentes: os 94 caracteres visíveis e a quebra
        de linha).
    Os caracteres são sorteados com o gerador de números pseudoaleatórios
    xorshift64, que é rápido e simples.

  COMO GRAVA
    Monta na memória um bloco de cerca de 256 MB (o maior múltiplo de 80
    bytes que cabe em 256 MB), grava o bloco no disco e repete até atingir
    o tamanho pedido. Assim, o arquivo é gravado em sequência, sem precisar
    caber inteiro na RAM.

  PARALELISMO
    Nenhum: o programa é serial e não usa OpenMP.

  LIMITAÇÕES CONHECIDAS
    - A semente do sorteio vem do relógio do sistema (time(NULL)). Por
      isso, cada vez que o programa é executado, o conteúdo e a posição do
      padrão mudam. Para reproduzir o TCC exatamente, é preciso usar o
      mesmo arquivo gerado, e não gerar um novo.
    - O tamanho pedido (size_gb x 1024^3 bytes) não é múltiplo de 80, então
      a última linha do arquivo fica incompleta (com 4 GB, sobram 16
      bytes). Pelo mesmo motivo, o último bloco gravado é bem menor que os
      outros (com 4 GB, 256 bytes). Se o sorteio escolher esse último bloco
      para receber o padrão, a linha sorteada pode cair fora do trecho
      gravado, e o padrão não entra no arquivo. Não foi o caso no TCC:
      segundo o comentário do io_grep.sh, o padrão ficou no bloco 4.

  COMPILAÇÃO (a partir desta pasta; não depende da biblioteca OmpSCR)
    gcc -O2 -o gen_file c_gen_file.c -lm

  USO
    ./gen_file <output_path> <size_gb>
      output_path : caminho do arquivo a criar
      size_gb     : tamanho do arquivo, em gigabytes (inteiro maior que 0)
    Exemplo: ./gen_file /scratch2/TESTES_IO_TCC/input/input_data.dat 4

  SAÍDAS
    - Em disco: o arquivo gerado, com exatamente size_gb x 1024^3 bytes.
    - Na tela: tamanho total, tamanho do bloco, progresso a cada 512 MB e,
      no fim, o número do bloco em que o padrão foi inserido.

  PARÂMETROS USADOS NO TCC
    output_path = /scratch2/TESTES_IO_TCC/input/input_data.dat (em um HDD
    SATA de 2 TB) e size_gb = 4, o que gerou um arquivo de 4 GB. Segundo o
    comentário em Benchmark/scripts/programs/io_grep.sh, o padrão foi
    inserido no bloco 4.
**************************************************************************/

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <time.h>

#define CHUNK_MB     256
#define LINE_LEN     79      /* caracteres visíveis por linha, seguidos de '\n' */
#define PATTERN      "TCCPATTERN"
#define PATTERN_LEN  10

/* Gerador de números pseudoaleatórios xorshift64: embaralha os bits do
   estado com deslocamentos e "ou exclusivo" e devolve o novo estado */
static uint64_t xorshift64(uint64_t *state) {
  uint64_t x = *state;
  x ^= x << 13;
  x ^= x >> 7;
  x ^= x << 17;
  *state = x;
  return x;
}

int main(int argc, char **argv) {
  if (argc != 3) {
    fprintf(stderr, "Usage: %s <output_path> <size_gb>\n", argv[0]);
    fprintf(stderr, "  output_path : destination file (e.g. /mnt/hdd/input.dat)\n");
    fprintf(stderr, "  size_gb     : file size in gigabytes (e.g. 4)\n");
    return 1;
  }

  const char *path    = argv[1];
  long        size_gb = atol(argv[2]);

  if (size_gb <= 0) {
    fprintf(stderr, "Error: size_gb must be > 0\n");
    return 1;
  }

  long long total_bytes = (long long)size_gb * 1024LL * 1024LL * 1024LL;
  long      chunk_bytes = (long)CHUNK_MB * 1024L * 1024L;

  /* O tamanho do bloco precisa ser múltiplo do tamanho da linha (80 bytes) */
  long line_size   = LINE_LEN + 1;
  long lines_chunk = chunk_bytes / line_size;
  long buf_size    = lines_chunk * line_size;

  char *buf = (char *)malloc(buf_size);
  if (!buf) {
    fprintf(stderr, "Error: cannot allocate %d MB buffer\n", CHUNK_MB);
    return 1;
  }

  FILE *f = fopen(path, "wb");
  if (!f) {
    fprintf(stderr, "Error: cannot open '%s' for writing\n", path);
    free(buf);
    return 1;
  }

  printf("Generating %ld GB -> '%s'\n", size_gb, path);
  printf("Total bytes : %lld\n", total_bytes);
  printf("Chunk size  : %d MB (%ld lines/chunk)\n", CHUNK_MB, lines_chunk);

  /* Semente do sorteio: depende do relógio, então muda a cada execução */
  uint64_t rng   = (uint64_t)time(NULL) ^ 0xdeadbeefcafeULL;
  long long written = 0;

  /* Sorteia o bloco que vai receber o padrão do Grep */
  long long total_chunks = (total_bytes + buf_size - 1) / buf_size;
  long long pattern_chunk = (long long)(xorshift64(&rng) % (uint64_t)total_chunks);
  int       pattern_done  = 0;

  long long chunk_idx = 0;
  while (written < total_bytes) {
    /* Preenche o bloco com linhas de caracteres visíveis sorteados */
    for (long i = 0; i < lines_chunk; i++) {
      for (long j = 0; j < LINE_LEN; j++) {
        buf[i * line_size + j] = 33 + (char)(xorshift64(&rng) % 94);
      }
      buf[i * line_size + LINE_LEN] = '\n';
    }

    /* Insere o padrão do Grep em uma linha sorteada do bloco escolhido */
    if (chunk_idx == pattern_chunk && !pattern_done) {
      long target_line = (long)(xorshift64(&rng) % lines_chunk);
      memcpy(buf + target_line * line_size, PATTERN, PATTERN_LEN);
      pattern_done = 1;
    }

    /* Grava o bloco (ou só o que falta, no último bloco) */
    long long remaining  = total_bytes - written;
    long      to_write   = (remaining < buf_size) ? (long)remaining : buf_size;
    long long nw         = fwrite(buf, 1, to_write, f);
    if (nw != to_write) {
      fprintf(stderr, "Error: write failed at offset %lld\n", written);
      fclose(f); free(buf);
      return 1;
    }

    written += nw;
    chunk_idx++;

    /* Mostra o progresso a cada 512 MB */
    if (chunk_idx % (512 / CHUNK_MB) == 0) {
      printf("  %.1f GB / %ld GB written\r",
             (double)written / (1024.0*1024.0*1024.0), size_gb);
      fflush(stdout);
    }
  }

  fclose(f);
  free(buf);

  printf("\nDone. File size: %.3f GB\n",
         (double)written / (1024.0*1024.0*1024.0));
  printf("Grep pattern '%s' embedded at chunk %lld\n", PATTERN, pattern_chunk);

  return 0;
}
