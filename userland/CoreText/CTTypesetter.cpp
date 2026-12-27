/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * CTTypesetter, CTFramesetter and CTFrame: breaking an attributed string
 * into lines (at ICU line-break opportunities, or between clusters when a
 * word doesn't fit; line ends always end a line) and stacking them in a
 * frame, with Apple's rounding: each line takes its rounded ascent, descent
 * and leading; origins are relative to the frame's box; a line shows only
 * when its descent stays inside the box.
 */
#include "CTLineInternal.h"
#include "CTParagraphInternal.h"
#include <unicode/ubrk.h>
#include <math.h>
#include <algorithm>

#pragma mark - CTTypesetter

struct __CTTypesetter {
    CTRuntimeBase base;
    CFAttributedStringRef string;
    std::vector<UniChar> *chars;
    UBreakIterator *lines;
    UBreakIterator *clusters;
    CTLineRef whole;   /* the text shaped once; lines are cut from it */
    bool reshape;      /* bidi text: lines are shaped on their own */
    int8_t forced_level;
};

static void
ts_finalize(CFTypeRef cf)
{
    struct __CTTypesetter *t = (struct __CTTypesetter *)cf;
    if (t->lines)
        ubrk_close(t->lines);
    if (t->clusters)
        ubrk_close(t->clusters);
    if (t->string)
        CFRelease(t->string);
    if (t->whole)
        CFRelease(t->whole);
    delete t->chars;
}

static const CTRuntimeClass ts_class = {
    0, "CTTypesetter", NULL, NULL, ts_finalize, NULL, NULL, NULL, NULL, NULL, NULL, 0,
};
static CFTypeID ts_type;

CFTypeID
CTTypesetterGetTypeID(void)
{
    return CTTypeRegister(&ts_class, &ts_type);
}

CTTypesetterRef
CTTypesetterCreateWithAttributedStringAndOptions(CFAttributedStringRef string, CFDictionaryRef options)
{
    if (!string)
        return NULL;
    struct __CTTypesetter *t = (struct __CTTypesetter *)CTTypeCreateInstance(CTTypesetterGetTypeID(), sizeof(struct __CTTypesetter));
    t->string = CFAttributedStringCreateCopy(NULL, string);
    CFIndex n = CFAttributedStringGetLength(string);
    t->chars = new std::vector<UniChar>((size_t)n + 1, 0);
    CFStringGetCharacters(CFAttributedStringGetString(string), CFRangeMake(0, n), t->chars->data());
    UErrorCode err = U_ZERO_ERROR;
    t->lines = ubrk_open(UBRK_LINE, "en", (const UChar *)t->chars->data(), (int32_t)n, &err);
    err = U_ZERO_ERROR;
    t->clusters = ubrk_open(UBRK_CHARACTER, "en", (const UChar *)t->chars->data(), (int32_t)n, &err);
    CFTypeRef level = options ? CFDictionaryGetValue(options, kCTTypesetterOptionForcedEmbeddingLevel) : NULL;
    int forced;
    if (level && CFGetTypeID(level) == CFNumberGetTypeID() && CFNumberGetValue((CFNumberRef)level, kCFNumberIntType, &forced) &&
        forced >= 0 && forced < 126)
        t->forced_level = (int8_t)(forced + 1);
    t->whole = CTLineCreateWithAttributedSubstring(t->string, CFRangeMake(0, n), t->forced_level);
    t->reshape = CTLineHasRightToLeft(t->whole);
    /* (left-to-right text in a paragraph set right to left, too) */
    for (CFIndex i = 0; i < n && !t->reshape;) {
        CFRange run;
        CFTypeRef style = CFAttributedStringGetAttribute(t->string, i, kCTParagraphStyleAttributeName, &run);
        if (CTParagraphStyleRef own = CTParagraphStyleCopyFromAttribute(style)) {
            t->reshape = own->values.direction == kCTWritingDirectionRightToLeft;
            CFRelease(own);
        }
        i = run.location + run.length;
    }
    return t;
}

CTTypesetterRef
CTTypesetterCreateWithAttributedString(CFAttributedStringRef string)
{
    return CTTypesetterCreateWithAttributedStringAndOptions(string, NULL);
}

typedef const UniChar *(*UniCharProvider)(CFIndex index, CFIndex *count, CFDictionaryRef *attributes, void *info);
typedef void (*UniCharDispose)(const UniChar *chars, void *info);

/* The text a provider gives, asked for piece by piece until it has no more. */
static CFAttributedStringRef
provided_string(UniCharProvider provide, UniCharDispose dispose, void *info)
{
    CFMutableAttributedStringRef s = CFAttributedStringCreateMutable(NULL, 0);
    CFAttributedStringBeginEditing(s);
    for (CFIndex at = 0;;) {
        CFIndex count = 0;
        CFDictionaryRef attributes = NULL;
        const UniChar *chars = provide(at, &count, &attributes, info);
        if (!chars)
            break;
        if (count > 0) {
            CFStringRef piece = CFStringCreateWithCharacters(NULL, chars, count);
            CFAttributedStringReplaceString(s, CFRangeMake(at, 0), piece);
            CFAttributedStringSetAttributes(s, CFRangeMake(at, count), attributes, true);
            CFRelease(piece);
        }
        if (dispose)
            dispose(chars, info);
        if (count <= 0)
            break;
        at += count;
    }
    CFAttributedStringEndEditing(s);
    return s;
}

extern "C" __attribute__((visibility("default"))) CTTypesetterRef
CTTypesetterCreateWithUniCharProviderAndOptions(UniCharProvider provide, UniCharDispose dispose, void *info, CFDictionaryRef options)
{
    if (!provide)
        return NULL;
    CFAttributedStringRef s = provided_string(provide, dispose, info);
    CTTypesetterRef t = CTTypesetterCreateWithAttributedStringAndOptions(s, options);
    CFRelease(s);
    return t;
}

extern "C" __attribute__((visibility("default"))) CTLineRef
CTLineCreateWithUniCharProvider(UniCharProvider provide, UniCharDispose dispose, void *info)
{
    if (!provide)
        return NULL;
    CFAttributedStringRef s = provided_string(provide, dispose, info);
    CTLineRef l = CTLineCreateWithAttributedString(s);
    CFRelease(s);
    return l;
}

static bool
is_line_end(UniChar c)
{
    return c == '\n' || c == '\r' || c == 0x2028 || c == 0x2029 || c == 0x85 || c == '\v' || c == '\f';
}

/* Where the line starting at `start` must end at the latest (after a line end character). */
static CFIndex
hard_end(CTTypesetterRef t, CFIndex start)
{
    CFIndex n = (CFIndex)t->chars->size() - 1;
    for (CFIndex i = start; i < n; i++) {
        UniChar c = (*t->chars)[(size_t)i];
        if (is_line_end(c)) {
            if (c == '\r' && i + 1 < n && (*t->chars)[(size_t)i + 1] == '\n')
                return i + 2;
            return i + 1;
        }
    }
    return n;
}

static CTLineRef
make_line(CTTypesetterRef t, CFRange range, double offset = 0)
{
    return t->reshape ? CTLineCreateWithAttributedSubstring(t->string, range, t->forced_level, offset)
                      : CTLineCreateSlice(t->whole, range, std::max(0.0, offset));
}

/* The width of [start, end): less trailing whitespace for line breaks, all of it for cluster breaks. */
static double
used_width(CTTypesetterRef t, CFIndex start, CFIndex end, double offset, bool with_trailing = false)
{
    CTLineRef l = make_line(t, CFRangeMake(start, end - start), offset);
    double w = with_trailing ? l->width : l->width - l->trailing_whitespace;
    CFRelease(l);
    return w;
}

CFIndex
CTTypesetterSuggestClusterBreakWithOffset(CTTypesetterRef t, CFIndex start, double width, double offset)
{
    if (!t)
        return 0;
    CFIndex limit = hard_end(t, start), best = 0;
    for (int32_t b = ubrk_following(t->clusters, (int32_t)start); b != UBRK_DONE && b <= limit;
         b = ubrk_next(t->clusters)) {
        if (best && used_width(t, start, b, offset, true) > width)
            break;
        best = b - start;
        if (b == limit)
            break;
    }
    return best ? best : (limit > start ? 1 : 0);
}

CFIndex
CTTypesetterSuggestClusterBreak(CTTypesetterRef t, CFIndex start, double width)
{
    return CTTypesetterSuggestClusterBreakWithOffset(t, start, width, 0);
}

/* A tab that reaches past the width ends the line, whatever white space follows it. */
static CFIndex
break_after_wide_tab(CTTypesetterRef t, CFIndex start, CFIndex length, double width, double offset)
{
    for (CFIndex i = start; i + 1 < start + length; i++)
        if ((*t->chars)[(size_t)i] == '\t' && (*t->chars)[(size_t)i + 1] == '\t' &&
            used_width(t, start, i + 1, offset, true) > width)
            return i + 1 - start;
    return length;
}

CFIndex
CTTypesetterSuggestLineBreakWithOffset(CTTypesetterRef t, CFIndex start, double width, double offset)
{
    if (!t)
        return 0;
    CFIndex limit = hard_end(t, start), best = 0;
    if (used_width(t, start, limit, offset) <= width)
        return break_after_wide_tab(t, start, limit - start, width, offset);
    for (int32_t b = ubrk_following(t->lines, (int32_t)start); b != UBRK_DONE && b <= limit; b = ubrk_next(t->lines)) {
        if (used_width(t, start, b, offset) > width)
            break;
        best = b - start;
    }
    return best ? break_after_wide_tab(t, start, best, width, offset) : CTTypesetterSuggestClusterBreakWithOffset(t, start, width, offset);
}

CFIndex
CTTypesetterSuggestLineBreak(CTTypesetterRef t, CFIndex start, double width)
{
    return CTTypesetterSuggestLineBreakWithOffset(t, start, width, 0);
}

CTLineRef
CTTypesetterCreateLineWithOffset(CTTypesetterRef t, CFRange range, double offset)
{
    if (!t)
        return NULL;
    if (range.length == 0)
        range.length = (CFIndex)t->chars->size() - 1 - range.location;
    return make_line(t, range, offset);
}

CTLineRef
CTTypesetterCreateLine(CTTypesetterRef t, CFRange range)
{
    return CTTypesetterCreateLineWithOffset(t, range, 0);
}

#pragma mark - CTFrame

struct __CTFrame {
    CTRuntimeBase base;
    CGPathRef path;
    CFRange range, visible;
    CFArrayRef lines;
    std::vector<CGPoint> *origins;
    CFDictionaryRef attributes;
    CGRect box;
};

static void
frame_finalize(CFTypeRef cf)
{
    struct __CTFrame *f = (struct __CTFrame *)cf;
    if (f->path)
        CFRelease(f->path);
    if (f->lines)
        CFRelease(f->lines);
    if (f->attributes)
        CFRelease(f->attributes);
    delete f->origins;
}

static const CTRuntimeClass frame_class = {
    0, "CTFrame", NULL, NULL, frame_finalize, NULL, NULL, NULL, NULL, NULL, NULL, 0,
};
static CFTypeID frame_type;

CFTypeID
CTFrameGetTypeID(void)
{
    return CTTypeRegister(&frame_class, &frame_type);
}

CFRange CTFrameGetStringRange(CTFrameRef f) { return f ? f->range : CFRangeMake(0, 0); }
CFRange CTFrameGetVisibleStringRange(CTFrameRef f) { return f ? f->visible : CFRangeMake(0, 0); }
CGPathRef CTFrameGetPath(CTFrameRef f) { return f ? f->path : NULL; }
CFDictionaryRef CTFrameGetFrameAttributes(CTFrameRef f) { return f ? f->attributes : NULL; }
CFArrayRef CTFrameGetLines(CTFrameRef f) { return f ? f->lines : NULL; }

void
CTFrameGetLineOrigins(CTFrameRef f, CFRange range, CGPoint origins[])
{
    if (!f || !origins)
        return;
    if (range.length == 0)
        range.length = (CFIndex)f->origins->size() - range.location;
    for (CFIndex i = 0; i < range.length && (size_t)(range.location + i) < f->origins->size(); i++)
        origins[i] = (*f->origins)[(size_t)(range.location + i)];
}

void
CTFrameDraw(CTFrameRef f, CGContextRef c)
{
    if (!f || !c)
        return;
    for (CFIndex i = 0; i < CFArrayGetCount(f->lines); i++) {
        CGPoint o = (*f->origins)[(size_t)i];
        CGContextSetTextPosition(c, f->box.origin.x + o.x, f->box.origin.y + o.y);
        CTLineDraw((CTLineRef)CFArrayGetValueAtIndex(f->lines, i), c);
    }
}

#pragma mark - Layout

namespace {
struct Layout {
    std::vector<CTLineRef> lines;  /* retained */
    std::vector<CGPoint> origins;  /* relative to the box */
    CFIndex end;                   /* string index after the last line that fits */
    double width_needed, height_needed;
};
}  // namespace

/* The paragraph style of the text at `i`, or NULL; the caller releases it. */
static CTParagraphStyleRef
copy_style_at(CFAttributedStringRef s, CFIndex i)
{
    CFDictionaryRef a = CFAttributedStringGetAttributes(s, i, NULL);
    CFTypeRef p = a ? CFDictionaryGetValue(a, kCTParagraphStyleAttributeName) : NULL;
    return CTParagraphStyleCopyFromAttribute(p);
}

/* An ellipsis with the attributes of the text at `i`. */
static CTLineRef
ellipsis(CFAttributedStringRef s, CFIndex i)
{
    CFAttributedStringRef e = CFAttributedStringCreate(NULL, CFSTR("\u2026"), CFAttributedStringGetAttributes(s, i, NULL));
    CTLineRef l = CTLineCreateWithAttributedString(e);
    CFRelease(e);
    return l;
}

/*
 * A line's heights in a frame. Helvetica, Times and Courier get a fifth of
 * their two heights more above, as on macOS; Liberation's fonts, which stand
 * in for them, count as they do.
 */
static void
frame_line_heights(CTLineRef line, double *ascent, double *descent, double *leading)
{
    static const struct { CFStringRef family, stand_in; double descent; } printers[] = {
        {CFSTR("Helvetica"), CFSTR("Liberation Sans"), 0.229980},
        {CFSTR("Times"), CFSTR("Liberation Serif"), 0.25},
        {CFSTR("Courier"), CFSTR("Liberation Mono"), 0.246094},
    };
    double a = 0, d = 0, l = -INFINITY;
    CFIndex count = line->runs ? CFArrayGetCount(line->runs) : 0;
    bool any = false;
    for (CFIndex i = 0; i < count; i++) {
        CTRunRef run = (CTRunRef)CFArrayGetValueAtIndex(line->runs, i);
        double ra = CTRunAscent(run), rd = CTRunDescent(run), rl = 0;
        if (!run->delegated && run->font) {
            rl = CTFontGetLeading(run->font);
            CFStringRef family = CTFontCopyFamilyName(run->font);
            for (size_t k = 0; family && k < sizeof printers / sizeof *printers; k++) {
                bool stand_in = CFEqual(family, printers[k].stand_in) && !run->font->heights &&
                                CTFontRegistryIsInstalledFont(run->font->cg);
                if (!stand_in && !CFEqual(family, printers[k].family))
                    continue;
                if (stand_in) {
                    rd = printers[k].descent * CTFontGetSize(run->font);
                    ra = CTFontGetSize(run->font) - rd;
                    rl = 0;
                }
                ra += 0.2 * (ra + rd);
                any = true;
                break;
            }
            if (family)
                CFRelease(family);
        }
        a = std::max(a, ra), d = std::max(d, rd), l = std::max(l, rl);
    }
    *ascent = any ? a : line->ascent;
    *descent = any ? d : line->descent;
    *leading = any && l > -INFINITY ? l : line->leading;
}

/*
 * Lay out [range] in a box of `width` x `height` (height may be unbounded).
 * Lines past the bottom are not kept when `clip`.
 */
static Layout
layout(CTTypesetterRef ts, CFRange range, double width, double height, bool clip)
{
    Layout out = {};
    CFAttributedStringRef s = ts->string;
    CFIndex i = range.location, end = range.location + range.length;
    double y = height;  /* the top of the next line */
    bool para_start = true;
    out.end = i;
    while (i < end) {
        CTParagraphStyleRef ps = copy_style_at(s, i);
        CTParagraphValues v = {};
        v.alignment = kCTTextAlignmentNatural;
        v.max_line_spacing = 1e30;
        if (ps) {
            v = ps->values;
            CFRelease(ps);
        }
        double head = para_start ? v.first_indent : v.head_indent;
        double right = v.tail_indent > 0 ? v.tail_indent : width + v.tail_indent;
        double avail = right - head;
        bool truncate = v.line_break == kCTLineBreakByTruncatingHead || v.line_break == kCTLineBreakByTruncatingTail ||
                        v.line_break == kCTLineBreakByTruncatingMiddle;
        CFIndex len;
        if (truncate || v.line_break == kCTLineBreakByClipping)
            len = hard_end(ts, i) - i;
        else if (v.line_break == kCTLineBreakByCharWrapping)
            len = CTTypesetterSuggestClusterBreakWithOffset(ts, i, avail, head);
        else
            len = CTTypesetterSuggestLineBreakWithOffset(ts, i, avail, head);
        if (len <= 0)
            break;
        if (i + len > end)
            len = end - i;
        UniChar last = (*ts->chars)[(size_t)(i + len - 1)];
        bool para_end = is_line_end(last) && last != 0x2028 && last != '\v';
        bool text_end = i + len >= end;
        CTLineRef line = make_line(ts, CFRangeMake(i, len), head);
        if (truncate && line->width - line->trailing_whitespace > avail) {
            CTLineRef token = ellipsis(s, i);
            CTLineRef t = CTLineCreateTruncatedLine(line, avail,
                                                    v.line_break == kCTLineBreakByTruncatingHead   ? kCTLineTruncationStart
                                                    : v.line_break == kCTLineBreakByTruncatingTail ? kCTLineTruncationEnd
                                                                                                   : kCTLineTruncationMiddle,
                                                    token);
            CFRelease(token);
            if (t) {
                CFRelease(line);
                line = t;
            }
        }
        if (v.alignment == kCTTextAlignmentJustified && !para_end && !text_end) {
            CTLineRef j = CTLineCreateJustifiedLine(line, 1.0, avail);
            if (j) {
                CFRelease(line);
                line = j;
            }
        }
        double used = line->width - line->trailing_whitespace;
        /* a right-to-left paragraph's head is on the right */
        bool rtl = CTParagraphIsRightToLeft(s, i);
        double flush = v.alignment == kCTTextAlignmentRight    ? 1
                       : v.alignment == kCTTextAlignmentCenter ? 0.5
                       : v.alignment == kCTTextAlignmentLeft   ? 0
                       : rtl                                   ? 1
                                                               : 0;
        double x = (rtl ? v.tail_indent : head) + (avail - used) * flush;
        double ascent, descent, leading;
        frame_line_heights(line, &ascent, &descent, &leading);
        double below = descent;
        ascent = round(ascent), descent = round(descent);
        if (leading > 0) /* (one below zero counts as it is) */
            leading = round(leading);
        if (v.line_height_multiple > 0)
            ascent += (ascent + descent) * (v.line_height_multiple - 1);
        double line_height = ascent + descent, wanted = line_height;
        if (v.max_line_height > 0)
            wanted = std::min(wanted, (double)v.max_line_height);
        if (v.min_line_height > 0)
            wanted = std::max(wanted, (double)v.min_line_height);
        if (wanted != line_height) {
            /* half above and half below */
            double above = ceil((wanted - line_height) / 2 - 0.5);
            ascent += above;
            descent += wanted - line_height - above;
            below += wanted - line_height - above;
        }
        /* (macOS ignores the minimum line spacing; the old line spacing is what acts as one) */
        double spacing = leading + v.line_spacing_adjustment;
        if (v.line_spacing > 0)
            spacing = std::max(spacing, (double)v.line_spacing);
        spacing = std::min(spacing, (double)v.max_line_spacing);
        if (para_start && !out.lines.empty() && v.paragraph_spacing_before > 0)
            y -= v.paragraph_spacing_before;
        double origin = y - ascent;
        if (clip && origin - below < -0.001) {
            CFRelease(line);
            break;
        }
        out.lines.push_back(line);
        out.origins.push_back(CGPointMake(x, origin));
        out.width_needed = std::max(out.width_needed, head + used + (v.tail_indent <= 0 ? -v.tail_indent : 0));
        out.height_needed = height - (origin - below);
        y = origin - descent - spacing;
        if (para_end && v.paragraph_spacing > 0)
            y -= v.paragraph_spacing;
        out.end = i + len;
        i += len;
        para_start = para_end;
    }
    return out;
}

#pragma mark - CTFramesetter

struct __CTFramesetter {
    CTRuntimeBase base;
    CTTypesetterRef typesetter;
};

static void
fs_finalize(CFTypeRef cf)
{
    struct __CTFramesetter *f = (struct __CTFramesetter *)cf;
    if (f->typesetter)
        CFRelease(f->typesetter);
}

static const CTRuntimeClass fs_class = {
    0, "CTFramesetter", NULL, NULL, fs_finalize, NULL, NULL, NULL, NULL, NULL, NULL, 0,
};
static CFTypeID fs_type;

CFTypeID
CTFramesetterGetTypeID(void)
{
    return CTTypeRegister(&fs_class, &fs_type);
}

CTFramesetterRef
CTFramesetterCreateWithTypesetter(CTTypesetterRef typesetter)
{
    if (!typesetter)
        return NULL;
    struct __CTFramesetter *f = (struct __CTFramesetter *)CTTypeCreateInstance(CTFramesetterGetTypeID(), sizeof(struct __CTFramesetter));
    f->typesetter = (CTTypesetterRef)CFRetain(typesetter);
    return f;
}

CTFramesetterRef
CTFramesetterCreateWithAttributedString(CFAttributedStringRef string)
{
    CTTypesetterRef t = CTTypesetterCreateWithAttributedString(string);
    if (!t)
        return NULL;
    CTFramesetterRef f = CTFramesetterCreateWithTypesetter(t);
    CFRelease(t);
    return f;
}

CTTypesetterRef
CTFramesetterGetTypesetter(CTFramesetterRef f)
{
    return f ? f->typesetter : NULL;
}

static CFRange
full(CTFramesetterRef f, CFRange range)
{
    CFIndex n = (CFIndex)f->typesetter->chars->size() - 1;
    if (range.length == 0)
        range.length = n - range.location;
    return range;
}

CTFrameRef
CTFramesetterCreateFrame(CTFramesetterRef fs, CFRange range, CGPathRef path, CFDictionaryRef attributes)
{
    if (!fs || !path)
        return NULL;
    range = full(fs, range);
    CGRect box = CGPathGetBoundingBox(path);
    Layout l = layout(fs->typesetter, range, box.size.width, box.size.height, true);
    struct __CTFrame *f = (struct __CTFrame *)CTTypeCreateInstance(CTFrameGetTypeID(), sizeof(struct __CTFrame));
    f->path = CGPathCreateCopy(path);
    f->box = box;
    f->range = range;
    f->visible = CFRangeMake(range.location, l.end - range.location);
    CFMutableArrayRef lines = CFArrayCreateMutable(NULL, (CFIndex)l.lines.size(), &kCFTypeArrayCallBacks);
    for (CTLineRef line : l.lines) {
        CFArrayAppendValue(lines, line);
        CFRelease(line);
    }
    f->lines = lines;
    f->origins = new std::vector<CGPoint>(l.origins);
    f->attributes = attributes ? CFDictionaryCreateCopy(NULL, attributes) : NULL;
    return f;
}

CGSize
CTFramesetterSuggestFrameSizeWithConstraints(CTFramesetterRef fs, CFRange range, CFDictionaryRef attributes,
                                             CGSize constraints, CFRange *fitRange)
{
    if (!fs)
        return CGSizeZero;
    range = full(fs, range);
    double height = constraints.height >= CGFLOAT_MAX / 2 ? 1e7 : constraints.height;
    double width = constraints.width >= CGFLOAT_MAX / 2 ? 1e7 : constraints.width;
    Layout l = layout(fs->typesetter, range, width, height, true);
    for (CTLineRef line : l.lines)
        CFRelease(line);
    if (fitRange)
        *fitRange = CFRangeMake(range.location, l.end - range.location);
    return CGSizeMake(l.width_needed, ceil(l.height_needed));
}
