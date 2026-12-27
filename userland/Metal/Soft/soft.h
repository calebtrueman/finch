/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Finch's software Metal device, the C interface of its engine (docs/design/METAL.md):
 * pixel formats and textures as they lie in memory, what shaders may reach, AIR
 * modules and the programs made from them, and running those over a grid of threads.
 * The Objective-C objects apps see (../MTLSoft*.m) sit on top of it.
 */
#ifndef FINCH_METAL_SOFT_H
#define FINCH_METAL_SOFT_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

/* --- pixel formats (formats.cpp) --- */

enum { SOFT_KIND_NONE, SOFT_KIND_FLOAT, SOFT_KIND_UINT, SOFT_KIND_SINT, SOFT_KIND_DEPTH, SOFT_KIND_STENCIL, SOFT_KIND_DEPTH_STENCIL };

/* A texel in the four 32-bit channels shaders see: floats, or integers for the integer kinds. */
typedef union { float f[4]; uint32_t u[4]; int32_t i[4]; } SoftTexel;

typedef struct {
    uint16_t format;             /* MTLPixelFormat */
    uint8_t kind, bytes, srgb;   /* bytes a texel */
    void (*load)(const uint8_t *from, SoftTexel *to);
    void (*store)(uint8_t *to, const SoftTexel *from);
} SoftFormat;

/* NULL for a format the software device doesn't have. */
const SoftFormat *soft_format(unsigned format);

/* --- textures --- */

#define SOFT_MAX_LEVELS 15
typedef struct {
    uint64_t offset;             /* from the start of a slice */
    uint64_t row_bytes, image_bytes;
    uint32_t width, height, depth;
} SoftLevel;

typedef struct {
    uint8_t *base;               /* the first slice; NULL has nothing behind it */
    const SoftFormat *format;
    uint8_t type, samples;       /* MTLTextureType */
    uint8_t swizzle[4];          /* MTLTextureSwizzle */
    bool swizzled;
    uint32_t levels, slices;     /* slices: faces counted, for cubes */
    uint64_t slice_bytes;
    SoftLevel level[SOFT_MAX_LEVELS];
} SoftTexture;

/* Lays out the levels a texture has (type, samples, levels, slices and format set) from the size of
   its first; answers its bytes. */
uint64_t soft_texture_layout(SoftTexture *t, uint32_t width, uint32_t height, uint32_t depth);

static inline uint8_t *
soft_texel(const SoftTexture *t, uint32_t level, uint32_t slice, uint32_t x, uint32_t y, uint32_t z, uint32_t sample)
{
    const SoftLevel *l = &t->level[level];
    return t->base + slice * t->slice_bytes + l->offset + z * l->image_bytes + y * l->row_bytes +
           ((uint64_t)x * t->samples + sample) * t->format->bytes;
}

/* Each level after the first from the one before it, filtered. */
void soft_generate_mipmaps(const SoftTexture *t);

/* --- samplers --- */

typedef struct {
    uint8_t min, mag, mip;       /* MTLSamplerMinMagFilter, MTLSamplerMipFilter */
    uint8_t s, t, r;             /* MTLSamplerAddressMode */
    uint8_t border, compare, reduction, anisotropy;
    bool normalized, compares;
    float lod_min, lod_max, lod_bias;
} SoftSampler;

/* --- what shaders reach --- */

/* Handles, for textures, samplers and other objects: what an argument buffer stores
   and gpuResourceID answers. Never 0; one that isn't live is nothing (NULL). */
enum { SOFT_HANDLE_TEXTURE = 1, SOFT_HANDLE_SAMPLER = 2, SOFT_HANDLE_DEPTH_STENCIL = 3 };
uint64_t soft_handle_new(int kind, const void *object);
void soft_handle_free(uint64_t handle);
const void *soft_handle_get(uint64_t handle, int kind);

/* What an encoder has set for a shader's stage, by index: addresses of buffers, handles
   of textures and samplers, lengths of threadgroup memory. */
typedef struct {
    uint64_t buffers[31], textures[128], samplers[16];
    uint32_t strides[31];        /* a vertex buffer's own stride, or ~0 for its layout's */
    uint32_t threadgroup[31];
} SoftArguments;

/* The memory shaders may read and write through pointers (buffers' addresses are their
   GPU addresses). Outside of it, reads give 0 and writes do nothing. */
void soft_memory_add(const void *start, size_t length);
void soft_memory_remove(const void *start);

#ifdef __cplusplus
}
#endif
#endif
