/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* CGContext's representation, shared by the context types (bitmap, PDF, layers). */
#ifndef CG_CONTEXT_INTERNAL_H
#define CG_CONTEXT_INTERNAL_H

#include "CGColorInternal.h"
#include "CGPixels.h"
#include "CGSkia.h"
#include "include/core/SkBitmap.h"
#include "include/core/SkCanvas.h"
#include "include/core/SkColorFilter.h"
#include "include/core/SkFont.h"
#include "include/core/SkSurface.h"
#include <vector>

typedef struct CGStyle *CGStyleRef;
typedef struct CGContextDelegate *CGContextDelegateRef;

struct CGGState {
    CGAffineTransform ctm;        /* user space to the context's default user space */
    CGColorRef fill, stroke;      /* retained */
    CGColorSpaceRef fill_pattern_space, stroke_pattern_space;  /* set by a pattern colour space, until the pattern */
    CGFloat line_width, miter_limit, flatness;
    CGLineCap cap;
    CGLineJoin join;
    CGFloat dash_phase;
    std::vector<CGFloat> dashes;
    CGFloat alpha;
    CGBlendMode blend;
    CGSize shadow_offset;
    CGFloat shadow_blur;
    CGColorRef shadow_color;      /* NULL: no shadow */
    CGStyleRef style;             /* another style than a shadow, or NULL (retained; CGStyle.cpp) */
    CGInterpolationQuality interpolation;
    bool antialias, allows_antialias, antialias_fonts;
    bool smooth_fonts, allows_smoothing, subpixel_position, allows_subpixel_position;
    int font_smoothing_style; /* Apple's private style; 48 by default, as Apple's */
    bool subpixel_quantize, allows_subpixel_quantize;
    CGColorRenderingIntent intent;
    CGRect clip;                  /* clip bounds, in the default user space */
    CGFontRef font;               /* retained */
    CGFloat font_size, char_spacing;
    CGTextDrawingMode text_mode;
    CGSize pattern_phase;
    CGContentToneMappingInfo tone_mapping; /* its options retained */
    float edr_headroom;           /* CGContextSetEDRTargetHeadroom's; negative: the space's own */
    bool layer;                   /* this level began a transparency layer */
};

enum { CG_CONTEXT_BITMAP, CG_CONTEXT_PDF, CG_CONTEXT_LAYER, CG_CONTEXT_ADAPTIVE, CG_CONTEXT_DELEGATE };

struct CGAdaptiveState;

struct CGContext {
    CGRuntimeBase base;
    int type;
    /* bitmap */
    void *data;
    bool owns_data;
    CGBitmapContextReleaseDataCallback release;
    void *release_info;
    size_t width, height, bpc, bpp, bpr;
    CGColorSpaceRef space;        /* NULL for alpha-only */
    CGBitmapInfo info;
    /* Skia */
    sk_sp<SkSurface> *surface;
    SkCanvas *canvas;
    struct CGRingLayer *ring_layer; /* the innermost transparency layer with a focus ring (`canvas` records it), or NULL */
    SkBitmap *work;               /* drawing buffer when Skia can't draw the client's layout */
    sk_sp<SkColorSpace> *skspace;
    CGColorSpaceRef draw_space;   /* the space paint colours are converted to */
    /* state */
    std::vector<CGGState> *stack;
    CGAffineTransform base_ctm;   /* default user space to device (the flip) */
    CGAffineTransform private_base_ctm; /* CGContextSetBaseCTM's, over that: what shadows, styles and patterns are measured in */
    CGMutablePathRef path;        /* in default user space */
    CGAffineTransform text_matrix;
    void *pdf;                    /* PDF context state */
    sk_sp<SkColorFilter> *filter; /* every drawing's colours pass through it (Quartz filters), or NULL */
    int interpolation_min, interpolation_max; /* CGContextSetInterpolationQualityRange's (kept) */
    bool for_layer;               /* a CGLayer's (a bitmap context underneath) */
    CGAdaptiveState *adaptive;    /* an adaptive bitmap context's */
    CGContextDelegateRef delegate; /* what's drawn goes to its callbacks (retained; CGContextDelegate.cpp) */
    int delegate_type;            /* the type such a context was made as */
    void *io_surface;             /* the IOSurface a bitmap context draws in (CGIOSurfaceContext.cpp), or NULL */
    uint32_t display_mask;
    mach_port_t owner;            /* CGContextSetOwnerIdentity's (a task's token, not retained) */
};

CG_PRIVATE struct CGContext *CGContextCreateBase(int type, size_t width, size_t height);
/* `image` (NULL: none) says how `sk`, its pixels, is drawn. */
CG_PRIVATE void CGContextDrawSkImage(CGContextRef c, CGRect rect, CGImageRef image, sk_sp<SkImage> sk, bool tiled);
/* A delegate's context (CGContextDelegate.cpp). */
CG_PRIVATE void CGContextDelegateDrawPath(CGContextRef c, CGPathDrawingMode mode, CGPathRef path);
CG_PRIVATE void CGContextDelegateDrawImage(CGContextRef c, CGRect rect, CGImageRef image);
CG_PRIVATE void CGContextDelegateDrawGlyphs(CGContextRef c, const CGGlyph *glyphs, const CGPoint *positions, size_t count);
CG_PRIVATE void CGContextDelegateBeginLayer(CGContextRef c, CGRect rect, CFDictionaryRef aux);
CG_PRIVATE void CGContextDelegateEndLayer(CGContextRef c);
CG_PRIVATE void CGIOSurfaceContextFlush(CGContextRef c);
CG_PRIVATE CGImageRef CGBitmapContextCopyImage(CGContextRef c);
/* Adaptive bitmap contexts (CGAdaptiveContext.cpp). */
CG_PRIVATE void CGAdaptiveContextFinalize(CGContextRef c);
CG_PRIVATE void CGAdaptiveContextNoteColor(CGContextRef c, CGColorSpaceRef space, CGFloat alpha, float headroom);
CG_PRIVATE void CGAdaptiveContextNoteImage(CGContextRef c, CGImageRef image);
CG_PRIVATE CGImageRef CGAdaptiveContextCreateImage(CGContextRef c);
CG_PRIVATE void CGAdaptiveContextFlush(CGContextRef c);
/* A work buffer's pixels to the client's memory (CGBitmapContext.cpp). */
CG_PRIVATE void CGContextSyncToClient(CGContextRef c, const SkIRect &r);
/* A shadow's offset on the device (y down), and what a radius (blur, focus ring) is multiplied by there. */
CG_PRIVATE SkVector CGContextShadowOffset(CGContextRef c);
CG_PRIVATE float CGContextBaseScale(CGContextRef c);
/* Fill the clip with a shader given in user space, with the state's alpha, blend mode and shadow. */
CG_PRIVATE void CGContextPaintShader(CGContextRef c, sk_sp<SkShader> shader);
/* A colour's components converted to the context's drawing space, as Skia takes them. */
CG_PRIVATE SkColor4f CGContextConvertComponents(CGContextRef c, CGColorSpaceRef space, const CGFloat *components);
CG_PRIVATE CGAffineTransform CGContextUserToDevice(CGContextRef c);
/* How images are sampled at the state's interpolation quality. */
CG_PRIVATE SkSamplingOptions CGContextSampling(CGContextRef c);
/* Paint, or clip to, a path given in user space, leaving the current path alone. */
CG_PRIVATE void CGContextDrawUserPath(CGContextRef c, CGPathRef path, CGPathDrawingMode mode);
CG_PRIVATE void CGContextClipToUserPath(CGContextRef c, CGPathRef path, bool evenOdd);
/* Draw glyphs in their colour forms, `m` mapping Skia's glyph space (y down) to the device (CGContext.cpp). */
CG_PRIVATE void CGContextDrawColorGlyphs(CGContextRef c, const SkFont &font, const SkGlyphID *glyphs,
                                         const SkPoint *positions, size_t count, const SkMatrix &m);

static inline CGGState &
CGContextState(CGContextRef c)
{
    return c->stack->back();
}

#endif
