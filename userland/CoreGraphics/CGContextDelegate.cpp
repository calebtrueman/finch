/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Contexts that hand what is drawn in them to a delegate's callbacks (WebKit
 * records text as CoreText draws it that way), and the graphics state the
 * callbacks read. The callbacks are numbered as Apple's; paths come in the
 * context's default user space, images and glyphs in the user space of the
 * state's CTM.
 */
#include "CGStyleInternal.h"
#include <map>

#define CG_EXTERN_C extern "C" __attribute__((visibility("default")))

typedef void (*Callback)(void);
typedef CGError (*DrawPath)(CGContextDelegateRef, void *, CGGState *, CGPathDrawingMode, CGPathRef);
typedef CGError (*DrawImage)(CGContextDelegateRef, void *, CGGState *, CGRect, CGImageRef);
typedef CGError (*DrawGlyphs)(CGContextDelegateRef, void *, CGGState *, const CGAffineTransform *, const CGGlyph *,
                              const CGPoint *, size_t);
typedef CGContextDelegateRef (*BeginLayer)(CGContextDelegateRef, void *, CGGState *, CGRect, CFDictionaryRef, CGContextDelegateRef);
typedef CGContextDelegateRef (*EndLayer)(CGContextDelegateRef, void *, CGGState *);

enum { kDrawPath = 6, kDrawImage = 7, kDrawGlyphs = 8, kBeginLayer = 17, kEndLayer = 18 };

struct CGContextDelegate {
    CGRuntimeBase base;
    void *info;
    std::map<int32_t, Callback> *callbacks;
};

static void
delegate_finalize(CFTypeRef cf)
{
    delete ((CGContextDelegateRef)cf)->callbacks;
}

static const CGRuntimeClass delegate_class = {
    0, "CGContextDelegate", NULL, NULL, delegate_finalize, NULL, NULL, NULL, NULL, NULL, NULL, 0,
};
static CFTypeID delegate_type;

CG_EXTERN_C CGContextDelegateRef
CGContextDelegateCreate(void *info)
{
    CGContextDelegateRef d =
        (CGContextDelegateRef)CGTypeCreateInstance(CGTypeRegister(&delegate_class, &delegate_type), sizeof(struct CGContextDelegate));
    d->info = info;
    d->callbacks = new std::map<int32_t, Callback>();
    return d;
}

CG_EXTERN_C void
CGContextDelegateSetCallback(CGContextDelegateRef d, int32_t name, Callback callback)
{
    if (d)
        (*d->callbacks)[name] = callback;
}

CG_EXTERN_C void *CGContextDelegateGetInfo(CGContextDelegateRef d) { return d ? d->info : NULL; }
CG_EXTERN_C void CGContextDelegateRelease(CGContextDelegateRef d) { if (d) CFRelease(d); }

/* (a rendering state and a graphics state to start from aren't taken: WebKit gives none) */
CG_EXTERN_C CGContextRef
CGContextCreateWithDelegate(CGContextDelegateRef d, int type, void *rstate, CGGState *gstate)
{
    if (!d || rstate || gstate)
        return NULL;
    struct CGContext *c = CGContextCreateBase(CG_CONTEXT_DELEGATE, 0, 0);
    c->delegate = (CGContextDelegateRef)CFRetain(d);
    c->delegate_type = type;
    CGContextState(c).clip = CGRectInfinite;
    return c;
}

template <typename T>
static T
callback(CGContextRef c, int32_t name)
{
    auto it = c->delegate->callbacks->find(name);
    return it == c->delegate->callbacks->end() ? NULL : (T)it->second;
}

void
CGContextDelegateDrawPath(CGContextRef c, CGPathDrawingMode mode, CGPathRef path)
{
    if (DrawPath f = callback<DrawPath>(c, kDrawPath))
        f(c->delegate, NULL, &CGContextState(c), mode, path);
}

void
CGContextDelegateDrawImage(CGContextRef c, CGRect rect, CGImageRef image)
{
    if (DrawImage f = callback<DrawImage>(c, kDrawImage))
        f(c->delegate, NULL, &CGContextState(c), rect, image);
}

void
CGContextDelegateDrawGlyphs(CGContextRef c, const CGGlyph *glyphs, const CGPoint *positions, size_t count)
{
    if (DrawGlyphs f = callback<DrawGlyphs>(c, kDrawGlyphs))
        f(c->delegate, NULL, &CGContextState(c), &c->text_matrix, glyphs, positions, count);
}

void
CGContextDelegateBeginLayer(CGContextRef c, CGRect rect, CFDictionaryRef aux)
{
    if (BeginLayer f = callback<BeginLayer>(c, kBeginLayer))
        f(c->delegate, NULL, &CGContextState(c), CGRectIsNull(rect) ? CGRectInfinite : rect, aux, NULL);
}

void
CGContextDelegateEndLayer(CGContextRef c)
{
    if (EndLayer f = callback<EndLayer>(c, kEndLayer))
        f(c->delegate, NULL, &CGContextState(c));
}

/* MARK: - The graphics state */

CG_EXTERN_C CGFloat CGGStateGetAlpha(CGGState *g) { return g ? g->alpha : 1; }
CG_EXTERN_C CGFontRef CGGStateGetFont(CGGState *g) { return g ? g->font : NULL; }
CG_EXTERN_C CGFloat CGGStateGetFontSize(CGGState *g) { return g ? g->font_size : 0; }
CG_EXTERN_C const CGAffineTransform *CGGStateGetCTM(CGGState *g) { return g ? &g->ctm : NULL; }
CG_EXTERN_C CGColorRef CGGStateGetFillColor(CGGState *g) { return g ? g->fill : NULL; }
CG_EXTERN_C CGColorRef CGGStateGetStrokeColor(CGGState *g) { return g ? g->stroke : NULL; }

CG_EXTERN_C CGStyleRef
CGGStateGetStyle(CGGState *g)
{
    if (!g)
        return NULL;
    CGStyleRef style = CGGStateCopyStyle(*g);
    if (g->style)
        CFRelease(g->style);
    return g->style = style; /* the state's own from here */
}

CG_EXTERN_C CGColorRef CGContextGetFillColorAsColor(CGContextRef c) { return c ? CGContextState(c).fill : NULL; }
CG_EXTERN_C CGColorRef CGContextGetStrokeColorAsColor(CGContextRef c) { return c ? CGContextState(c).stroke : NULL; }
CG_EXTERN_C bool CGContextGetAllowsFontSubpixelPositioning(CGContextRef c) { return c && CGContextState(c).allows_subpixel_position; }
CG_EXTERN_C bool CGContextGetAllowsFontSubpixelQuantization(CGContextRef c) { return c && CGContextState(c).allows_subpixel_quantize; }
CG_EXTERN_C void CGContextSetShouldAntialiasFonts(CGContextRef c, bool v) { if (c) CGContextState(c).antialias_fonts = v; }

/* A path drawn without touching the current one. */
CG_EXTERN_C void
CGContextDrawPathDirect(CGContextRef c, CGPathDrawingMode mode, CGPathRef path, const CGRect *bounds)
{
    if (c && path)
        CGContextDrawUserPath(c, path, mode);
}
