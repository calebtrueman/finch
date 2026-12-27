/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The optional HEVC decoder: /usr/lib/finch/libfinch_hevc.dylib, Finch's small
 * interface over libhevc. A system need not have it: HEVC is covered by
 * patents, so it is only built when asked for (docs/LICENSING.md). Its users
 * open it with finch_hevc() (FinchHEVCClient.h) and do without when that gives
 * NULL.
 *
 * A decoder is for one thread at a time. All input is treated as hostile.
 */
#ifndef FINCH_HEVC_H
#define FINCH_HEVC_H

#include <stddef.h>
#include <stdint.h>

#define FINCH_HEVC_PATH "/usr/lib/finch/libfinch_hevc.dylib"
#define FINCH_HEVC_VERSION 1

typedef struct FinchHEVCDecoder FinchHEVCDecoder;

typedef enum {
    kFinchHEVCOK = 0,
    kFinchHEVCBadData = 1,      /* damaged, or not all there */
    kFinchHEVCUnsupported = 2,  /* a size, depth or profile the decoder doesn't do */
    kFinchHEVCNoMemory = 3,
} FinchHEVCStatus;

/* A picture, cropped as its stream says: 8 bits a sample in bytes, 10 in the low bits of a uint16_t. */
typedef struct {
    uint32_t width, height;
    int depth;                 /* 8 or 10 */
    int chroma;                /* 0: luma only, 1: 4:2:0, 2: 4:2:2, 3: 4:4:4 */
    const void *plane[3];      /* Y, Cb, Cr: the decoder's, until its next call */
    size_t stride[3];          /* in bytes */
    int matrix;                /* its code in ISO/IEC 23091-2; 2 when the stream doesn't say */
    int full_range;            /* 1, or 0 for the video range or when the stream doesn't say */
} FinchHEVCPicture;

typedef struct {
    int version;               /* FINCH_HEVC_VERSION */

    /*
     * A decoder for the streams of an hvcC box or sample description extension
     * (HEVCDecoderConfigurationRecord), of pictures up to `width` by `height`.
     * For stills each picture must decode by itself, and any number can follow
     * (a grid's tiles); otherwise they may refer to those before.
     */
    FinchHEVCStatus (*create)(const uint8_t *config, size_t size, uint32_t width, uint32_t height, int stills,
                              FinchHEVCDecoder **out);

    /* One picture's NAL units, each after its length. */
    FinchHEVCStatus (*decode)(FinchHEVCDecoder *decoder, const uint8_t *data, size_t size, FinchHEVCPicture *out);

    void (*destroy)(FinchHEVCDecoder *decoder);
} FinchHEVCInterface;

/* The library's one symbol. */
const FinchHEVCInterface *finch_hevc_interface(void);

#endif
