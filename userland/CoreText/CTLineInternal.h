/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* CTLine's and CTRun's representations, shared with the typesetter and frames. */
#ifndef CT_LINE_INTERNAL_H
#define CT_LINE_INTERNAL_H

#include "CTInternal.h"

struct __CTRun {
    CTRuntimeBase base;
    CFDictionaryRef attributes;
    CTFontRef font;
    CFRange range;
    CTRunStatus status;
    CGAffineTransform text_matrix;
    std::vector<CGGlyph> *glyphs;
    std::vector<CGPoint> *positions;   /* from the line's origin */
    std::vector<CGSize> *advances;
    std::vector<CFIndex> *indices;     /* into the attributed string */
    std::vector<CGPoint> *origins;     /* each glyph's offset from the pen (a mark's, mostly) */
    double width;
    double tracking;                   /* added after each glyph */
    bool delegated;                    /* a run delegate's: its metrics, and nothing drawn */
    CGFloat delegate_ascent, delegate_descent;
};

struct __CTLine {
    CTRuntimeBase base;
    CFAttributedStringRef string;
    CFRange range;
    CFArrayRef runs;                   /* visual order */
    CFIndex glyph_count;
    double width, trailing_whitespace;
    CGFloat ascent, descent, leading;
    std::vector<CGFloat> *carets;      /* offset of each string index, and of the end */
    std::vector<CGFloat> *secondary;   /* the other one, where the direction changes */
    bool right_to_left;                /* the paragraph's direction */
    int8_t forced_level;               /* 1 + the embedding level given for all of it, or 0: the text decides */
};

CT_PRIVATE CTFontRef CTDefaultFont(void);
CT_PRIVATE CTLineRef CTLineCreateWithAttributedSubstring(CFAttributedStringRef string, CFRange range, int8_t forced_level = 0, double tab_offset = 0);
CT_PRIVATE CTLineRef CTLineCreateSlice(CTLineRef whole, CFRange range, double tab_offset = -1);
CT_PRIVATE bool CTLineHasRightToLeft(CTLineRef l);
CT_PRIVATE struct __CTLine *CTLineCreateCopy(CTLineRef l);
CT_PRIVATE bool CTParagraphIsRightToLeft(CFAttributedStringRef string, CFIndex index);
/* The line's characters, and a zero after them. */
CT_PRIVATE std::vector<UniChar> CTLineCopyCharacters(CTLineRef l);
CT_PRIVATE void CTLineComputeCarets(struct __CTLine *l);
/* Where the pen was before the cluster at glyph `g` (its marks may be ahead of or behind it). */
CT_PRIVATE double CTRunClusterPen(CTRunRef r, size_t g);
/* A CTRunDelegate's ascent, descent and width (false if `d` isn't one). */
CT_PRIVATE bool CTRunDelegateGetMetrics(CFTypeRef d, CGFloat *ascent, CGFloat *descent, CGFloat *width);
/* A run's ascent and descent: its delegate's, else its font's. */
CT_PRIVATE CGFloat CTRunAscent(const struct __CTRun *r);
CT_PRIVATE CGFloat CTRunDescent(const struct __CTRun *r);

#endif
