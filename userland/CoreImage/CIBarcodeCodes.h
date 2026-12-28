/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Barcodes as modules: what CIBarcodeCodes.c makes of messages and of the codewords a
 * CIBarcodeDescriptor holds. Written from the symbologies' standards (ISO/IEC 18004, 24778,
 * 15438 and 15417).
 */
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* Rows from the top, 1 where it's dark; free m. m is NULL when there's no such code. */
typedef struct {
    int w, h;
    uint8_t *m;
} Modules;

/* QR: level 0-3 for L, M, Q, H. The codewords are the ones before error correction. */
int qr_data_codewords(int version, int level);
uint8_t *qr_codewords(const uint8_t *message, size_t n, int level, int *version);
Modules qr_modules(const uint8_t *codewords, int version, int level, int mask); /* mask -1: the best one */

/* Aztec: codewords are of 6 to 12 bits by the number of layers. */
typedef struct {
    bool compact;
    int layers, words;
    uint8_t *payload; /* the words' bits, one after the other */
    size_t size;
} Aztec;
int aztec_word_bits(int layers);
int aztec_capacity(bool compact, int layers); /* in words */
Aztec aztec_codewords(const uint8_t *message, size_t n, int percent, int layers, int compact); /* layers 0, compact -1: any */
Modules aztec_modules(const uint8_t *payload, size_t size, bool compact, int layers, int words);

/* PDF417: its margin and its rows' height, in modules. The codewords begin with their count and exclude error correction. */
enum { PDF417_MARGIN = 2, PDF417_ROW = 3 };
typedef struct {
    int min_columns, max_columns, min_rows, max_rows;
    double aspect; /* of the picture, whose width is 17 a column and this much more */
    int beside;
    int compaction, level; /* 0: any; -1: by the size */
    bool compact, say_compaction;
} PDF417Options;
uint16_t *pdf417_codewords(const uint8_t *message, size_t n, const PDF417Options *options, int *columns, int *rows);
Modules pdf417_modules(const uint16_t *codewords, int columns, int rows, bool compact);

/* Code 128, one row high. */
Modules code128_modules(const uint8_t *message, size_t n);
