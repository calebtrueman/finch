/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* CGStyle's representation, shared with the context. */
#ifndef CG_STYLE_INTERNAL_H
#define CG_STYLE_INTERNAL_H

#include "CGContextInternal.h"
#include "include/core/SkPicture.h"

enum { CG_STYLE_SHADOW = 1, CG_STYLE_FOCUS_RING, CG_STYLE_BLUR, CG_STYLE_MATRIX };

/* The styles' descriptions, laid out as Apple's callers pass them. */
typedef struct {
    unsigned int version;
    CGFloat elevation;  /* degrees, of the light */
    CGFloat azimuth;    /* degrees, the direction it comes from */
    CGFloat ambient;
    CGFloat height;     /* how far the shadow falls */
    CGFloat radius;     /* blur */
    CGFloat saturation;
} CGShadowStyle;

enum { CG_RING_ONLY, CG_RING_BELOW, CG_RING_ABOVE };

typedef struct {
    unsigned int version;
    int tint, ordering;
    CGFloat alpha, radius, threshold;
    CGRect bounds;
    int accumulate;
} CGFocusRingStyle;

typedef struct {
    unsigned int version;
    CGFloat radius;
} CGGaussianBlurStyle;

typedef struct {
    unsigned int version;
    CGFloat matrix[20]; /* rows for red, green, blue and alpha: a factor of each, and an offset */
} CGColorMatrixStyle;

struct CGStyle {
    CGRuntimeBase base;
    int type;
    CGColorRef color;
    union {
        CGShadowStyle shadow;
        CGFocusRingStyle ring;
        CGGaussianBlurStyle blur;
        CGColorMatrixStyle matrix;
    };
};

CG_PRIVATE CGStyleRef CGGStateCopyStyle(CGGState &g);
CG_PRIVATE sk_sp<SkImage> CGStyleMakeFocusRing(CGStyleRef style, const SkPicture *drawing, const SkIRect &bounds, float scale, SkColor4f color,
                                               sk_sp<SkColorSpace> space);

#endif
