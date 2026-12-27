/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* What Mesa's block decoders in this folder use from the rest of Mesa. Finch's own. */
#pragma once
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef uint8_t GLubyte;
typedef uint16_t GLushort;
typedef int16_t GLshort;
typedef int8_t GLbyte;
typedef int32_t GLint;
typedef uint32_t GLuint;
typedef bool GLboolean;

#define MIN2(a, b) ((a) < (b) ? (a) : (b))
#define MAX2(a, b) ((a) > (b) ? (a) : (b))
#define CLAMP(v, low, high) ((v) < (low) ? (low) : (v) > (high) ? (high) : (v))
#define ARRAY_SIZE(a) (sizeof(a) / sizeof *(a))
#define unreachable(why) __builtin_unreachable()

static inline int64_t
util_sign_extend(uint64_t value, unsigned bits)
{
    return (int64_t)(value << (64 - bits)) >> (64 - bits);
}

static inline float
_mesa_half_to_float(uint16_t bits)
{
    __fp16 half;
    memcpy(&half, &bits, 2);
    return half;
}
