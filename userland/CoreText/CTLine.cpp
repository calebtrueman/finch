/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * CTLine and CTRun: an attributed string shaped into runs of positioned
 * glyphs. The string is split by attributes and by bidi level (ICU), runs
 * whose font lacks glyphs fall back to other fonts, and each run is shaped
 * by HarfBuzz with the features its attributes ask for (ligatures, kerning;
 * kCTKernAttributeName adds tracking after every glyph). Runs are laid out
 * in visual order. Caret offsets put a boundary halfway into the adjustment
 * (kerning and tracking) after the previous glyph, and split a ligature's
 * advance evenly among its characters, as Apple's do.
 */
#include "CTLineInternal.h"
#include "CTParagraphInternal.h"
#include <hb.h>
#include <unicode/ubidi.h>
#include <unicode/ubrk.h>
#include <os/lock.h>
#include <math.h>
#include <algorithm>

extern "C" Boolean CTLineIsRightToLeft(CTLineRef line);

/* CTRunStatus: some glyphs are drawn off the pen (CTRunGetBaseAdvancesAndOrigins) */
static const CTRunStatus kStatusHasOrigins = (CTRunStatus)(1 << 4);

#pragma mark - CTRun

static void
run_finalize(CFTypeRef cf)
{
    struct __CTRun *r = (struct __CTRun *)cf;
    if (r->attributes)
        CFRelease(r->attributes);
    if (r->font)
        CFRelease(r->font);
    delete r->glyphs;
    delete r->positions;
    delete r->advances;
    delete r->indices;
    delete r->origins;
}

static CFStringRef
run_desc(CFTypeRef cf)
{
    CTRunRef r = (CTRunRef)cf;
    return CFStringCreateWithFormat(NULL, NULL, CFSTR("<CTRun: %p>{string range = (%ld, %ld), glyph count = %ld}"), r,
                                    (long)r->range.location, (long)r->range.length, (long)r->glyphs->size());
}

static const CTRuntimeClass run_class = {
    0, "CTRun", NULL, NULL, run_finalize, NULL, NULL, NULL, run_desc, NULL, NULL, 0,
};
static CFTypeID run_type;

CFTypeID
CTRunGetTypeID(void)
{
    return CTTypeRegister(&run_class, &run_type);
}

static struct __CTRun *
run_new(void)
{
    struct __CTRun *r = (struct __CTRun *)CTTypeCreateInstance(CTRunGetTypeID(), sizeof(struct __CTRun));
    r->glyphs = new std::vector<CGGlyph>();
    r->positions = new std::vector<CGPoint>();
    r->advances = new std::vector<CGSize>();
    r->indices = new std::vector<CFIndex>();
    r->origins = new std::vector<CGPoint>();
    r->text_matrix = CGAffineTransformIdentity;
    return r;
}

CFIndex CTRunGetGlyphCount(CTRunRef r) { return r ? (CFIndex)r->glyphs->size() : 0; }
CFDictionaryRef CTRunGetAttributes(CTRunRef r) { return r ? r->attributes : NULL; }
CTRunStatus CTRunGetStatus(CTRunRef r) { return r ? r->status : 0; }
CFRange CTRunGetStringRange(CTRunRef r) { return r ? r->range : CFRangeMake(0, 0); }
CGAffineTransform CTRunGetTextMatrix(CTRunRef r) { return r ? r->text_matrix : CGAffineTransformIdentity; }
const CGGlyph *CTRunGetGlyphsPtr(CTRunRef r) { return r && !r->glyphs->empty() ? r->glyphs->data() : NULL; }
const CGPoint *CTRunGetPositionsPtr(CTRunRef r) { return r && !r->positions->empty() ? r->positions->data() : NULL; }
const CGSize *CTRunGetAdvancesPtr(CTRunRef r) { return r && !r->advances->empty() ? r->advances->data() : NULL; }
const CFIndex *CTRunGetStringIndicesPtr(CTRunRef r) { return r && !r->indices->empty() ? r->indices->data() : NULL; }

/* A range of a run's glyphs: length 0 means to the end. */
static CFRange
glyph_range(CTRunRef r, CFRange range)
{
    CFIndex n = (CFIndex)r->glyphs->size();
    if (range.length == 0)
        range.length = n - range.location;
    if (range.location < 0 || range.location + range.length > n)
        return CFRangeMake(0, 0);
    return range;
}

template <typename T>
static void
copy_out(CTRunRef r, const std::vector<T> &v, CFRange range, T *out)
{
    range = glyph_range(r, range);
    if (out)
        std::copy(v.begin() + range.location, v.begin() + range.location + range.length, out);
}

void CTRunGetGlyphs(CTRunRef r, CFRange range, CGGlyph *out) { if (r) copy_out(r, *r->glyphs, range, out); }
void CTRunGetPositions(CTRunRef r, CFRange range, CGPoint *out) { if (r) copy_out(r, *r->positions, range, out); }
void CTRunGetAdvances(CTRunRef r, CFRange range, CGSize *out) { if (r) copy_out(r, *r->advances, range, out); }
void CTRunGetStringIndices(CTRunRef r, CFRange range, CFIndex *out) { if (r) copy_out(r, *r->indices, range, out); }

void
CTRunGetBaseAdvancesAndOrigins(CTRunRef r, CFRange range, CGSize *advances, CGPoint *origins)
{
    if (!r)
        return;
    range = glyph_range(r, range);
    for (CFIndex i = 0; i < range.length; i++) {
        CFIndex k = range.location + i;
        CGPoint o = (*r->origins)[(size_t)k];
        /* from pen to pen, without the offsets the glyphs are drawn at */
        if (advances)
            advances[i] = CGSizeMake((*r->advances)[(size_t)k].width + o.x -
                                         ((size_t)k + 1 < r->origins->size() ? (*r->origins)[(size_t)k + 1].x : 0), 0);
        if (origins)
            origins[i] = o;
    }
}

/* From the run's start to its first glyph. */
extern "C" __attribute__((visibility("default"))) CGSize
CTRunGetInitialAdvance(CTRunRef r)
{
    if (!r || r->origins->empty())
        return CGSizeZero;
    return CGSizeMake(r->origins->front().x, r->origins->front().y);
}

CGFloat
CTRunAscent(const struct __CTRun *r)
{
    return r->delegated ? r->delegate_ascent : r->font ? CTFontGetAscent(r->font) : 0;
}

CGFloat
CTRunDescent(const struct __CTRun *r)
{
    return r->delegated ? r->delegate_descent : r->font ? CTFontGetDescent(r->font) : 0;
}

double
CTRunGetTypographicBounds(CTRunRef r, CFRange range, CGFloat *ascent, CGFloat *descent, CGFloat *leading)
{
    if (!r)
        return 0;
    range = glyph_range(r, range);
    if (ascent)
        *ascent = CTRunAscent(r);
    if (descent)
        *descent = CTRunDescent(r);
    if (leading)
        *leading = CTFontGetLeading(r->font);
    double w = 0;
    for (CFIndex i = 0; i < range.length; i++)
        w += (*r->advances)[(size_t)(range.location + i)].width;
    return w;
}

CGRect
CTRunGetImageBounds(CTRunRef r, CGContextRef context, CFRange range)
{
    if (!r)
        return CGRectNull;
    range = glyph_range(r, range);
    std::vector<CGRect> boxes((size_t)range.length);
    CTFontGetBoundingRectsForGlyphs(r->font, kCTFontOrientationHorizontal, r->glyphs->data() + range.location,
                                    boxes.data(), range.length);
    CGPoint text = context ? CGContextGetTextPosition(context) : CGPointZero;
    CGRect all = CGRectNull;
    for (CFIndex i = 0; i < range.length; i++) {
        if (CGRectIsEmpty(boxes[(size_t)i]))
            continue;
        CGPoint p = (*r->positions)[(size_t)(range.location + i)];
        all = CGRectUnion(all, CGRectOffset(boxes[(size_t)i], p.x + text.x, p.y + text.y));
    }
    return all;
}

/* Draw a run: glyphs in its font and foreground colour, then underline and strikethrough. */
static void
draw_run(CTRunRef r, CGContextRef c, CFRange range, CGPoint origin)
{
    range = glyph_range(r, range);
    if (!range.length || r->delegated)   /* a delegate's space is the client's to draw in */
        return;
    CGContextSaveGState(c);
    CFTypeRef fromContext = CFDictionaryGetValue(r->attributes, kCTForegroundColorFromContextAttributeName);
    bool use_context = fromContext && CFGetTypeID(fromContext) == CFBooleanGetTypeID() && CFBooleanGetValue((CFBooleanRef)fromContext);
    CGColorRef color = (CGColorRef)CFDictionaryGetValue(r->attributes, kCTForegroundColorAttributeName);
    if (!use_context) {
        if (color && CFGetTypeID(color) == CGColorGetTypeID()) {
            CGContextSetFillColorWithColor(c, color);
        } else {
            CGContextSetGrayFillColor(c, 0, 1);
        }
    }
    CGColorRef stroke = (CGColorRef)CFDictionaryGetValue(r->attributes, kCTStrokeColorAttributeName);
    CFNumberRef stroke_width = (CFNumberRef)CFDictionaryGetValue(r->attributes, kCTStrokeWidthAttributeName);
    double sw = 0;
    if (stroke_width)
        CFNumberGetValue(stroke_width, kCFNumberDoubleType, &sw);
    if (sw != 0) {
        /* percent of the font size: positive strokes only, negative fills and strokes */
        CGContextSetLineWidth(c, fabs(sw) * CTFontGetSize(r->font) / 100);
        if (stroke && CFGetTypeID(stroke) == CGColorGetTypeID())
            CGContextSetStrokeColorWithColor(c, stroke);
        else if (color)
            CGContextSetStrokeColorWithColor(c, color);
        CGContextSetTextDrawingMode(c, sw > 0 ? kCGTextStroke : kCGTextFillStroke);
    }
    std::vector<CGPoint> pos((size_t)range.length);
    for (CFIndex i = 0; i < range.length; i++) {
        CGPoint p = (*r->positions)[(size_t)(range.location + i)];
        pos[(size_t)i] = CGPointMake(p.x + origin.x, p.y + origin.y);
    }
    CGAffineTransform saved = CGContextGetTextMatrix(c);
    CGContextSetFont(c, r->font->cg);
    CGContextSetFontSize(c, CTFontGetSize(r->font));
    CGAffineTransform tm = CGAffineTransformConcat(r->font->matrix, saved);
    tm.tx = saved.tx, tm.ty = saved.ty;
    CGContextSetTextMatrix(c, tm);
    CGContextFinchShowGlyphsWithColor(c, r->glyphs->data() + range.location, pos.data(), (size_t)range.length);
    CGContextSetTextMatrix(c, saved);
    /* underline and strikethrough */
    CFNumberRef ul = (CFNumberRef)CFDictionaryGetValue(r->attributes, kCTUnderlineStyleAttributeName);
    int32_t style = 0;
    if (ul)
        CFNumberGetValue(ul, kCFNumberSInt32Type, &style);
    if (style & 0xff) {
        double x0 = pos[0].x, x1 = pos.back().x + (*r->advances)[(size_t)(range.location + range.length - 1)].width;
        double t = CTFontGetUnderlineThickness(r->font) * ((style & 0xff) == kCTUnderlineStyleThick ? 2 : 1);
        double y = origin.y + CTFontGetUnderlinePosition(r->font);
        CGColorRef uc = (CGColorRef)CFDictionaryGetValue(r->attributes, kCTUnderlineColorAttributeName);
        if (uc)
            CGContextSetFillColorWithColor(c, uc);
        CGPoint tp = CGContextGetTextPosition(c);
        int lines = (style & 0xff) == kCTUnderlineStyleDouble ? 2 : 1;
        for (int k = 0; k < lines; k++)
            CGContextFillRect(c, CGRectMake(tp.x + x0, tp.y + y - t / 2 - k * 2 * t, x1 - x0, t));
    }
    CGContextRestoreGState(c);
}

void
CTRunDraw(CTRunRef r, CGContextRef c, CFRange range)
{
    if (r && c)
        draw_run(r, c, range, CGPointZero);
}

#pragma mark - CTLine

static void
line_finalize(CFTypeRef cf)
{
    struct __CTLine *l = (struct __CTLine *)cf;
    if (l->runs)
        CFRelease(l->runs);
    if (l->string)
        CFRelease(l->string);
    delete l->carets;
    delete l->secondary;
}

static CFStringRef
line_desc(CFTypeRef cf)
{
    CTLineRef l = (CTLineRef)cf;
    return CFStringCreateWithFormat(NULL, NULL, CFSTR("<CTLine: %p>{run count = %ld, string range = (%ld, %ld), width = %g, A/D/L = %g/%g/%g, glyph count = %ld}"),
                                    l, (long)CFArrayGetCount(l->runs), (long)l->range.location, (long)l->range.length,
                                    l->width, l->ascent, l->descent, l->leading, (long)l->glyph_count);
}

static const CTRuntimeClass line_class = {
    0, "CTLine", NULL, NULL, line_finalize, NULL, NULL, NULL, line_desc, NULL, NULL, 0,
};
static CFTypeID line_type;

CFTypeID
CTLineGetTypeID(void)
{
    return CTTypeRegister(&line_class, &line_type);
}

/* The default font: Apple's is Helvetica 12. */
CTFontRef
CTDefaultFont(void)
{
    static CTFontRef font;
    if (!font)
        font = CTFontCreateWithName(CFSTR("Helvetica"), 12, NULL);
    return font;
}

static CTFontRef
attribute_font(CFDictionaryRef attrs)
{
    CFTypeRef f = attrs ? CFDictionaryGetValue(attrs, kCTFontAttributeName) : NULL;
    if (f && CFGetTypeID(f) == CTFontGetTypeID())
        return (CTFontRef)f;
    return CTDefaultFont();
}

static double
number_attribute(CFDictionaryRef attrs, CFStringRef key, double fallback, bool *present = NULL)
{
    CFTypeRef v = attrs ? CFDictionaryGetValue(attrs, key) : NULL;
    if (present)
        *present = v && CFGetTypeID(v) == CFNumberGetTypeID();
    double d = fallback;
    if (v && CFGetTypeID(v) == CFNumberGetTypeID())
        CFNumberGetValue((CFNumberRef)v, kCFNumberDoubleType, &d);
    return d;
}

namespace {
struct Piece {
    CFRange range;
    CFDictionaryRef attributes;  /* not retained */
    CTFontRef font;              /* retained */
    UBiDiLevel level;
};
}  // namespace

/* Split [range] of the string by attributes, bidi level and font coverage, in logical order. */
static std::vector<Piece>
itemize(CFAttributedStringRef string, CFRange range, const UniChar *chars, const std::vector<UBiDiLevel> &levels)
{
    std::vector<Piece> out;
    CFIndex i = range.location, end = range.location + range.length;
    CFStringRef s = CFAttributedStringGetString(string);
    while (i < end) {
        CFRange eff;
        CFDictionaryRef attrs = CFAttributedStringGetAttributes(string, i, &eff);
        CFIndex stop = std::min(end, eff.location + eff.length);
        CTFontRef font = attribute_font(attrs);
        CFIndex j = i;
        while (j < stop) {
            UBiDiLevel lv = levels[(size_t)(j - range.location)];
            CFIndex k = j;
            while (k < stop && levels[(size_t)(k - range.location)] == lv)
                k++;
            /* fall back, character by character, where the font has no glyph */
            CFIndex a = j;
            while (a < k) {
                CFIndex len = CFStringIsSurrogateHighCharacter(chars[a - range.location]) && a + 1 < k ? 2 : 1;
                UniChar c = chars[a - range.location];
                UniChar next = a + len < k ? chars[a + len - range.location] : 0;
                uint32_t cp = len == 2 ? CFStringGetLongCharacterForSurrogatePair(c, chars[a + 1 - range.location]) : c;
                /* marks, variation selectors, joiners, skin tones and tags go with the character before */
                CFIndex cluster = len, from = a - range.location;
                while (a + cluster < k) {
                    CFIndex at = from + cluster, step = 1;
                    uint32_t m = chars[at];
                    if (U16_IS_LEAD(m) && a + cluster + 1 < k && U16_IS_TRAIL(chars[at + 1]))
                        m = U16_GET_SUPPLEMENTARY(m, chars[at + 1]), step = 2;
                    int8_t type = u_charType((UChar32)m);
                    if (type != U_NON_SPACING_MARK && type != U_ENCLOSING_MARK && m != 0x200D &&
                        !(m >= 0x1F3FB && m <= 0x1F3FF) && !(m >= 0xE0020 && m <= 0xE007F))
                        break;
                    cluster += step;
                }
                bool joins = cp == 0x200D || (cp >= 0x1F3FB && cp <= 0x1F3FF) || (cp >= 0xE0020 && cp <= 0xE007F);
                if (joins && !out.empty() && out.back().attributes == attrs && out.back().level == lv &&
                    out.back().range.location + out.back().range.length == a) {
                    out.back().range.length += len;
                    a += len;
                    continue;
                }
                CTFontRef use = font;
                std::vector<CGGlyph> g((size_t)cluster);
                /* where the font has no glyph, or the text asks for emoji presentation (U+FE0F) */
                if (font && (next == 0xFE0F || !CTFontGetGlyphsForCharacters(font, chars + from, g.data(), cluster)) &&
                    !CFCharacterSetIsCharacterMember(CFCharacterSetGetPredefined(kCFCharacterSetWhitespaceAndNewline), c)) {
                    bool whole;
                    use = CTFontCreateForCluster(font, s, CFRangeMake(a, cluster), &whole);
                    if (whole)
                        len = cluster;
                } else if (font) {
                    CFRetain(use);
                    if (cluster > len && CTFontGetGlyphsForCharacters(font, chars + from, g.data(), cluster))
                        len = cluster;
                }
                if (!out.empty() && out.back().attributes == attrs && out.back().level == lv && use &&
                    out.back().font && CFEqual(out.back().font, use) &&
                    out.back().range.location + out.back().range.length == a) {
                    out.back().range.length += len;
                    if (use)
                        CFRelease(use);
                } else {
                    out.push_back({CFRangeMake(a, len), attrs, use, lv});
                }
                a += len;
            }
            j = k;
        }
        i = stop;
    }
    return out;
}

/* Shape one piece into a run (glyphs in visual order within the run). */
static struct __CTRun *
shape(const Piece &p, CFIndex base, const UniChar *chars, CFIndex nchars)
{
    struct __CTRun *run = run_new();
    run->range = p.range;
    CTFontRef font = p.font;
    run->font = font ? (CTFontRef)CFRetain(font) : NULL;
    /* the run's attributes, with the font actually used */
    CFMutableDictionaryRef attrs = p.attributes ? CFDictionaryCreateMutableCopy(NULL, 0, p.attributes)
                                                : CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks,
                                                                            &kCFTypeDictionaryValueCallBacks);
    if (font)
        CFDictionarySetValue(attrs, kCTFontAttributeName, font);
    run->attributes = attrs;
    if (!font)
        return run;
    bool rtl = p.level & 1;
    if (rtl)
        run->status |= kCTRunStatusRightToLeft;
    if (!CGAffineTransformIsIdentity(font->matrix)) {
        run->status |= kCTRunStatusHasNonIdentityMatrix;
        run->text_matrix = font->matrix;
    }
    CGFloat dw;
    if (p.attributes && CTRunDelegateGetMetrics(CFDictionaryGetValue(p.attributes, kCTRunDelegateAttributeName),
                                                &run->delegate_ascent, &run->delegate_descent, &dw)) {
        /* a run delegate's characters: one glyph each, of the delegate's width, not shaped */
        run->delegated = true;
        double x = 0;
        for (CFIndex i = 0; i < p.range.length; i++) {
            UniChar ch = chars[p.range.location - base + i];
            CGGlyph g = 0;
            CTFontGetGlyphsForCharacters(font, &ch, &g, 1);
            run->glyphs->push_back(g);
            run->positions->push_back(CGPointMake(x, 0));
            run->advances->push_back(CGSizeMake(dw, 0));
            run->indices->push_back(p.range.location + i);
            run->origins->push_back(CGPointZero);
            x += dw;
        }
        run->width = x;
        return run;
    }
    hb_buffer_t *buf = hb_buffer_create();
    hb_buffer_add_utf16(buf, (const uint16_t *)chars, (int)nchars, (unsigned)(p.range.location - base),
                        (int)p.range.length);
    hb_buffer_set_direction(buf, rtl ? HB_DIRECTION_RTL : HB_DIRECTION_LTR);
    hb_buffer_guess_segment_properties(buf);
    /* right-to-left text set left to right is shaped as it is read, then turned around */
    bool turned = !rtl && hb_script_get_horizontal_direction(hb_buffer_get_script(buf)) == HB_DIRECTION_RTL;
    if (turned)
        hb_buffer_set_direction(buf, HB_DIRECTION_RTL);
    std::vector<hb_feature_t> features;
    bool lig_set;
    const std::vector<hb_feature_t> *set = (const std::vector<hb_feature_t> *)font->features;
    double lig = number_attribute(p.attributes, kCTLigatureAttributeName, 1, &lig_set);
    if (lig_set && lig == 0) {
        for (const char *tag : {"liga", "clig", "dlig", "hlig", "rlig"}) {
            hb_feature_t f = {hb_tag_from_string(tag, 4), 0, HB_FEATURE_GLOBAL_START, HB_FEATURE_GLOBAL_END};
            if (strcmp(tag, "rlig"))
                features.push_back(f);
        }
    } else if (lig_set && lig >= 2) {
        features.push_back({hb_tag_from_string("dlig", 4), 1, HB_FEATURE_GLOBAL_START, HB_FEATURE_GLOBAL_END});
    }
    bool kern_set;
    double tracking = number_attribute(p.attributes, kCTKernAttributeName, 0, &kern_set);
    if (kern_set && tracking == 0)
        features.push_back({hb_tag_from_string("kern", 4), 0, HB_FEATURE_GLOBAL_START, HB_FEATURE_GLOBAL_END});
    double tracking_attr = number_attribute(p.attributes, kCTTrackingAttributeName, 0);
    if (set) /* the font's own settings stand over the text's */
        features.insert(features.end(), set->begin(), set->end());
    hb_buffer_set_flags(buf, (hb_buffer_flags_t)(HB_BUFFER_FLAG_REMOVE_DEFAULT_IGNORABLES));
    hb_shape((hb_font_t *)font->hb, buf, features.data(), (unsigned)features.size());
    if (turned)
        hb_buffer_reverse_clusters(buf);
    unsigned n;
    hb_glyph_info_t *info = hb_buffer_get_glyph_infos(buf, &n);
    hb_glyph_position_t *pos = hb_buffer_get_glyph_positions(buf, &n);
    double s = font->size / font->upem;
    double x = 0;
    CGGlyph space = 0;
    UniChar sp = ' ';
    CTFontGetGlyphsForCharacters(font, &sp, &space, 1);
    for (unsigned i = 0; i < n; i++) {
        UniChar ch = chars[info[i].cluster];
        double adv = pos[i].x_advance * s + tracking + tracking_attr;
        CGGlyph glyph = (CGGlyph)info[i].codepoint;
        /* as Apple's: line ends take no space (the space glyph unless the font maps them),
           tabs are spaces advanced to the next stop later, other controls show nothing */
        if (ch == '\n' || ch == 0x2028 || ch == 0x2029 || ch == 0x85 || ch == '\v' || ch == '\f' || ch == '\r') {
            if (!glyph)
                glyph = space;
            adv = 0;
        } else if (ch == '\t') {
            glyph = space;
        } else if (ch < 0x20 || (ch >= 0x7f && ch < 0xa0)) {
            continue;
        }
        run->glyphs->push_back(glyph);
        run->positions->push_back(CGPointMake(x + pos[i].x_offset * s, pos[i].y_offset * s));
        run->advances->push_back(CGSizeMake(adv, 0));
        run->indices->push_back((CFIndex)info[i].cluster + base);
        run->origins->push_back(CGPointMake(pos[i].x_offset * s, pos[i].y_offset * s));
        if (pos[i].x_offset || pos[i].y_offset)
            run->status |= kStatusHasOrigins;
        x += adv;
    }
    hb_buffer_destroy(buf);
    /* advances lead from glyph to glyph, marks' offsets included */
    for (size_t i = 0; i < run->glyphs->size(); i++) {
        double next = i + 1 < run->glyphs->size() ? (*run->positions)[i + 1].x : x;
        (*run->advances)[i].width = next - (*run->positions)[i].x;
    }
    run->width = x;
    run->tracking = tracking + tracking_attr;
    return run;
}

namespace {
/* One cluster of a run: glyphs [first, last], the pen before it, its own advance. */
struct Cluster {
    CTRunRef run;
    size_t first, last;
    CFIndex index;
    double pen, nominal;
    bool fixed;  /* its advance isn't an adjusted glyph's: a tab, a line end, a delegate, a kashida */
};
}  // namespace

static Cluster
cluster_at(CTRunRef r, size_t g, const int *nominal)
{
    size_t n = r->glyphs->size();
    Cluster c = {r, g, g, (*r->indices)[g], 0, 0, false};
    while (c.last + 1 < n && (*r->indices)[c.last + 1] == c.index)
        c.last++;
    /* the widest glyph is the base, which sits at the pen after those before it */
    size_t base = g;
    double before = 0;
    for (size_t k = g; k <= c.last; k++) {
        if (nominal[k] > nominal[base]) {
            base = k;
            before = c.nominal;
        }
        c.nominal += nominal[k];
    }
    double s = r->font ? r->font->size / r->font->upem : 0;
    c.nominal *= s;
    c.pen = (*r->positions)[base].x - before * s;
    return c;
}

double
CTRunClusterPen(CTRunRef r, size_t g)
{
    size_t n = r->glyphs->size();
    if (g >= n)
        return n ? (*r->positions)[n - 1].x + (*r->advances)[n - 1].width : 0;
    std::vector<int> nominal(n);
    CGFontGetGlyphAdvances(r->font->cg, r->glyphs->data(), n, nominal.data());
    return cluster_at(r, g, nominal.data()).pen;
}

std::vector<UniChar>
CTLineCopyCharacters(CTLineRef l)
{
    /* (a truncated line covers more than its string has) */
    CFIndex n = std::min(l->range.length, CFAttributedStringGetLength(l->string) - l->range.location);
    n = std::max(n, (CFIndex)0);
    std::vector<UniChar> chars((size_t)n + 1);
    CFStringGetCharacters(CFAttributedStringGetString(l->string), CFRangeMake(l->range.location, n), chars.data());
    return chars;
}

/*
 * The caret offsets of every string index in the line. Between two clusters
 * the boundary is halfway into the adjustment (kerning, tracking,
 * justification) after the one on the left. An index's offsets are the
 * trailing edge of the character before it and the leading edge of its own:
 * the lesser is the primary one, and they differ where the direction changes.
 */
void
CTLineComputeCarets(struct __CTLine *l)
{
    CFIndex n = l->range.length;
    std::vector<UniChar> chars = CTLineCopyCharacters(l);
    delete l->carets;
    delete l->secondary;
    l->carets = new std::vector<CGFloat>((size_t)n + 1, 0);
    l->secondary = NULL;
    std::vector<Cluster> clusters;
    for (CFIndex ri = 0; ri < CFArrayGetCount(l->runs); ri++) {
        CTRunRef r = (CTRunRef)CFArrayGetValueAtIndex(l->runs, ri);
        size_t count = r->glyphs->size();
        if (!count || !r->font)
            continue;
        std::vector<int> nominal(count);
        CGFontGetGlyphAdvances(r->font->cg, r->glyphs->data(), count, nominal.data());
        UniChar tatweel = 0x640;
        CGGlyph kashida = 0;
        if (r->status & (1 << 3))
            CTFontGetGlyphsForCharacters(r->font, &tatweel, &kashida, 1);
        for (size_t g = 0; g < count;) {
            Cluster c = cluster_at(r, g, nominal.data());
            CFIndex i = c.index - l->range.location;
            UniChar ch = i >= 0 && (size_t)i < chars.size() ? chars[(size_t)i] : 0;
            c.fixed = r->delegated || ch == '\t' || ch == '\n' || ch == '\r' || ch == '\v' || ch == '\f' ||
                      ch == 0x85 || ch == 0x2028 || ch == 0x2029;
            if (kashida && ch != 0x640) {
                /* kashidas follow the cluster they stretch */
                size_t k = c.first;
                while (k <= c.last && (*r->glyphs)[k] != kashida)
                    k++;
                if (k > c.first && k <= c.last) {
                    Cluster rest = c;
                    c.last = k - 1;
                    c.nominal = 0;
                    for (size_t m = c.first; m < k; m++)
                        c.nominal += nominal[m] * r->font->size / r->font->upem;
                    rest.first = k, rest.fixed = true, rest.pen = (*r->positions)[k].x;
                    clusters.push_back(c);
                    c = rest;
                }
            }
            clusters.push_back(c);
            g = c.last + 1;
        }
    }
    if (!n || clusters.empty())
        return;
    size_t count = clusters.size();
    std::vector<double> left(count), right(count);
    for (size_t k = 0; k < count; k++) {
        const Cluster &c = clusters[k];
        double end = k + 1 < count ? clusters[k + 1].pen
                                   : (*c.run->positions)[c.last].x + (*c.run->advances)[c.last].width;
        double adjust = c.fixed ? 0 : end - c.pen - c.nominal;
        left[k] = k ? right[k - 1] : c.pen;
        bool turns = k + 1 < count &&
                     ((c.run->status ^ clusters[k + 1].run->status) & kCTRunStatusRightToLeft);
        right[k] = end - (k + 1 == count ? adjust : turns ? 0 : adjust / 2);
    }
    std::vector<double> leading((size_t)n, NAN), trailing((size_t)n, NAN);
    static UBreakIterator *graphemes;
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    for (size_t k = 0; k < count; k++) {
        const Cluster &c = clusters[k];
        CFIndex start = c.index - l->range.location;
        /* the characters it covers: up to the run's next cluster */
        CFIndex next = std::min(c.run->range.location + c.run->range.length - l->range.location, n);
        for (size_t m : {k ? k - 1 : k, k + 1 < count ? k + 1 : k}) {
            CFIndex other = clusters[m].index - l->range.location;
            if (clusters[m].run == c.run && other > start && other < next)
                next = other;
        }
        if (start < 0 || start >= next)
            continue;
        bool rtl = c.run->status & kCTRunStatusRightToLeft;
        /* a ligature's advance is split among its characters (as readers see them) */
        std::vector<CFIndex> ends;
        if (next - start > 1 && (size_t)next < chars.size()) {
            os_unfair_lock_lock(&lock);
            UErrorCode err = U_ZERO_ERROR;
            if (!graphemes)
                graphemes = ubrk_open(UBRK_CHARACTER, "en", NULL, 0, &err);
            if (graphemes) {
                ubrk_setText(graphemes, (const UChar *)chars.data() + start, (int32_t)(next - start), &err);
                for (int32_t b = ubrk_next(graphemes); b != UBRK_DONE; b = ubrk_next(graphemes))
                    ends.push_back(start + b);
                ubrk_setText(graphemes, NULL, 0, &err);
            }
            os_unfair_lock_unlock(&lock);
        }
        if (ends.empty())
            ends.push_back(next);
        CFIndex from = start;
        for (size_t e = 0; e < ends.size(); e++) {
            double parts = (double)ends.size();
            double a = rtl ? (e ? c.pen + c.nominal * (parts - (double)e) / parts : right[k])
                           : (e ? c.pen + c.nominal * (double)e / parts : left[k]);
            double b = rtl ? (e + 1 < ends.size() ? c.pen + c.nominal * (parts - (double)e - 1) / parts : left[k])
                           : (e + 1 < ends.size() ? c.pen + c.nominal * (double)(e + 1) / parts : right[k]);
            for (CFIndex i = from; i < ends[e]; i++) {
                /* inside a character made of several, carets go to its end */
                double lead = i == from ? a : b;
                double &ld = leading[(size_t)i], &tr = trailing[(size_t)i];
                if (std::isnan(ld))
                    ld = lead, tr = b;
                else if (rtl)
                    ld = std::max(ld, lead), tr = std::min(tr, b);
                else
                    ld = std::min(ld, lead), tr = std::max(tr, b);
            }
            from = ends[e];
        }
    }
    double line_start = l->right_to_left ? right[count - 1] : left[0];
    double line_end = l->right_to_left ? left[0] : right[count - 1];
    for (CFIndex i = 0; i <= n; i++) {
        double before = i ? trailing[(size_t)i - 1] : line_start, after = i < n ? leading[(size_t)i] : line_end;
        if (std::isnan(before))
            before = std::isnan(after) ? 0 : after;
        if (std::isnan(after))
            after = before;
        (*l->carets)[(size_t)i] = std::min(before, after);
        if (fabs(before - after) > 1e-6) {
            if (!l->secondary)
                l->secondary = new std::vector<CGFloat>((size_t)n + 1, NAN);
            (*l->secondary)[(size_t)i] = std::max(before, after);
        }
    }
}

/* A copy whose glyphs can be changed. */
struct __CTLine *
CTLineCreateCopy(CTLineRef l)
{
    struct __CTLine *c = (struct __CTLine *)CTTypeCreateInstance(CTLineGetTypeID(), sizeof(struct __CTLine));
    CTRuntimeBase base = c->base;
    *c = *l;
    c->base = base;
    CFRetain(c->string);
    c->carets = l->carets ? new std::vector<CGFloat>(*l->carets) : NULL;
    c->secondary = l->secondary ? new std::vector<CGFloat>(*l->secondary) : NULL;
    CFMutableArrayRef runs = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    for (CFIndex i = 0; i < CFArrayGetCount(l->runs); i++) {
        CTRunRef r = (CTRunRef)CFArrayGetValueAtIndex(l->runs, i);
        struct __CTRun *n = (struct __CTRun *)CTTypeCreateInstance(CTRunGetTypeID(), sizeof(struct __CTRun));
        base = n->base;
        *n = *r;
        n->base = base;
        if (n->attributes)
            CFRetain(n->attributes);
        if (n->font)
            CFRetain(n->font);
        n->glyphs = new std::vector<CGGlyph>(*r->glyphs);
        n->positions = new std::vector<CGPoint>(*r->positions);
        n->advances = new std::vector<CGSize>(*r->advances);
        n->indices = new std::vector<CFIndex>(*r->indices);
        n->origins = new std::vector<CGPoint>(*r->origins);
        CFArrayAppendValue(runs, n);
        CFRelease(n);
    }
    c->runs = runs;
    return c;
}

/* The direction of the paragraph around `index`: its style's, else its first strong character's. */
bool
CTParagraphIsRightToLeft(CFAttributedStringRef string, CFIndex index)
{
    CFTypeRef style = CFAttributedStringGetAttribute(string, index, kCTParagraphStyleAttributeName, NULL);
    if (CTParagraphStyleRef own = CTParagraphStyleCopyFromAttribute(style)) {
        CTWritingDirection d = own->values.direction;
        CFRelease(own);
        if (d != kCTWritingDirectionNatural)
            return d == kCTWritingDirectionRightToLeft;
    }
    CFStringRef s = CFAttributedStringGetString(string);
    CFIndex start, end;
    CFStringGetParagraphBounds(s, CFRangeMake(index, 0), &start, NULL, &end);
    CFStringInlineBuffer buffer;
    CFStringInitInlineBuffer(s, &buffer, CFRangeMake(start, end - start));
    for (CFIndex i = 0; i < end - start; i++) {
        UChar32 c = CFStringGetCharacterFromInlineBuffer(&buffer, i);
        if (U16_IS_LEAD(c) && i + 1 < end - start) {
            UniChar low = CFStringGetCharacterFromInlineBuffer(&buffer, i + 1);
            if (U16_IS_TRAIL(low))
                c = U16_GET_SUPPLEMENTARY(c, low), i++;
        }
        UCharDirection d = u_charDirection(c);
        if (d == U_LEFT_TO_RIGHT)
            return false;
        if (d == U_RIGHT_TO_LEFT || d == U_RIGHT_TO_LEFT_ARABIC)
            return true;
    }
    return false;
}

/*
 * Tabs advance to the paragraph style's next tab stop, counted from the
 * paragraph's edge, `offset` before the line's start; past the last one they
 * take no room. What it adds to the line's width.
 */
static double
set_tabs(CFAttributedStringRef string, CFRange range, const std::vector<UniChar> &chars, CFArrayRef runs, double offset)
{
    if (!range.length || std::find(chars.begin(), chars.end(), '\t') == chars.end())
        return 0;
    CTParagraphStyleRef style = CTParagraphStyleCopyFromAttribute(
        CFAttributedStringGetAttribute(string, range.location, kCTParagraphStyleAttributeName, NULL));
    if (!style)
        style = CTParagraphStyleCreate(NULL, 0);
    double shift = 0, interval = style->values.tab_interval;
    for (CFIndex ri = 0; ri < CFArrayGetCount(runs); ri++) {
        struct __CTRun *r = (struct __CTRun *)CFArrayGetValueAtIndex(runs, ri);
        for (size_t k = 0; k < r->glyphs->size(); k++) {
            (*r->positions)[k].x += shift;
            if (chars[(size_t)((*r->indices)[k] - range.location)] != '\t')
                continue;
            double pen = (*r->positions)[k].x + offset, stop = -1;
            for (CFIndex t = 0; t < CFArrayGetCount(style->tabs) && stop < 0; t++) {
                double loc = CTTextTabGetLocation((CTTextTabRef)CFArrayGetValueAtIndex(style->tabs, t));
                if (loc > pen + 0.001)
                    stop = loc;
            }
            if (stop < 0 && interval > 0)
                stop = (floor(pen / interval) + 1) * interval;
            double adv = stop >= 0 ? stop - pen : 0;
            shift += adv - (*r->advances)[k].width;
            r->width += adv - (*r->advances)[k].width;
            (*r->advances)[k].width = adv;
        }
    }
    CFRelease(style);
    return shift;
}

CTLineRef
CTLineCreateWithAttributedSubstring(CFAttributedStringRef string, CFRange range, int8_t forced_level, double tab_offset)
{
    struct __CTLine *l = (struct __CTLine *)CTTypeCreateInstance(CTLineGetTypeID(), sizeof(struct __CTLine));
    l->string = (CFAttributedStringRef)CFRetain(string);
    l->range = range;
    l->forced_level = forced_level;
    CFMutableArrayRef runs = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    l->runs = runs;
    CFStringRef s = CFAttributedStringGetString(string);
    std::vector<UniChar> chars((size_t)range.length + 1);
    CFStringGetCharacters(s, range, chars.data());
    /* bidi levels */
    std::vector<UBiDiLevel> levels((size_t)range.length, 0);
    UErrorCode err = U_ZERO_ERROR;
    UBiDi *bidi = ubidi_openSized((int32_t)range.length, 0, &err);
    bool has_rtl = false;
    for (CFIndex i = 0; i < range.length && !has_rtl; i++) {
        UCharDirection d = u_charDirection(chars[(size_t)i]);
        has_rtl = d == U_RIGHT_TO_LEFT || d == U_RIGHT_TO_LEFT_ARABIC || d == U_RIGHT_TO_LEFT_EMBEDDING ||
                  d == U_RIGHT_TO_LEFT_OVERRIDE || d == U_RIGHT_TO_LEFT_ISOLATE;
    }
    bool rtl_paragraph = range.length && CTParagraphIsRightToLeft(string, range.location);
    has_rtl = has_rtl || rtl_paragraph;
    if (forced_level) {
        /* one direction for all of it, whatever its characters are */
        std::fill(levels.begin(), levels.end(), (UBiDiLevel)(forced_level - 1));
        has_rtl = l->right_to_left = (forced_level - 1) & 1;
    } else if (has_rtl && U_SUCCESS(err)) {
        ubidi_setPara(bidi, (const UChar *)chars.data(), (int32_t)range.length, rtl_paragraph ? 1 : 0, NULL, &err);
        if (U_SUCCESS(err)) {
            for (CFIndex i = 0; i < range.length; i++)
                levels[(size_t)i] = ubidi_getLevelAt(bidi, (int32_t)i);
            l->right_to_left = rtl_paragraph;
        }
    }
    if (bidi)
        ubidi_close(bidi);
    CFCharacterSetRef ws = CFCharacterSetGetPredefined(kCFCharacterSetWhitespaceAndNewline);
    CFIndex t = range.length;
    while (t > 0 && CFCharacterSetIsCharacterMember(ws, chars[(size_t)t - 1]))
        t--;
    std::vector<Piece> pieces = itemize(string, CFRangeMake(range.location, t), chars.data(), levels);
    if (t < range.length) {
        /* whitespace at the end is a run of its own in a right-to-left line, and hangs before it */
        std::vector<UBiDiLevel> rest(levels.begin() + t, levels.end());
        for (auto &p : itemize(string, CFRangeMake(range.location + t, range.length - t), chars.data() + t, rest)) {
            if (!l->right_to_left && !pieces.empty() && pieces.back().attributes == p.attributes &&
                pieces.back().level == p.level && pieces.back().font && p.font &&
                CFEqual(pieces.back().font, p.font)) {
                pieces.back().range.length += p.range.length;
                CFRelease(p.font);
            } else {
                pieces.push_back(p);
            }
        }
    }
    /* visual order of pieces: reverse runs of odd level (simple reordering by levels) */
    std::vector<size_t> order(pieces.size());
    for (size_t i = 0; i < order.size(); i++)
        order[i] = i;
    if (has_rtl) {
        std::vector<UBiDiLevel> plevels;
        for (auto &p : pieces)
            plevels.push_back(p.level);
        std::vector<int32_t> visual(pieces.size());
        ubidi_reorderVisual(plevels.data(), (int32_t)plevels.size(), visual.data());
        for (size_t i = 0; i < order.size(); i++)
            order[i] = (size_t)visual[i];
    }
    double x = 0;
    CGFloat ascent = 0, descent = 0, leading = -CGFLOAT_MAX;
    for (size_t oi : order) {
        struct __CTRun *run = shape(pieces[oi], range.location, chars.data(), range.length);
        for (auto &p : *run->positions)
            p.x += x;
        x += run->width;
        if (run->font) {
            ascent = std::max(ascent, CTRunAscent(run));
            descent = std::max(descent, CTRunDescent(run));
            leading = std::max(leading, CTFontGetLeading(run->font));
        }
        l->glyph_count += (CFIndex)run->glyphs->size();
        CFArrayAppendValue(runs, run);
        CFRelease(run);
    }
    for (auto &p : pieces)
        if (p.font)
            CFRelease(p.font);
    x += set_tabs(string, range, chars, runs, tab_offset);
    l->width = x;
    l->ascent = ascent, l->descent = descent, l->leading = leading > -CGFLOAT_MAX ? leading : 0;
    double trailing = 0;
    for (CFIndex ri = 0; ri < CFArrayGetCount(runs); ri++) {
        CTRunRef r = (CTRunRef)CFArrayGetValueAtIndex(runs, ri);
        for (size_t k = 0; k < r->glyphs->size(); k++)
            if ((*r->indices)[k] - range.location >= t)
                trailing += (*r->advances)[k].width;
    }
    l->trailing_whitespace = trailing;
    if (l->right_to_left && trailing > 0)
        for (CFIndex ri = 0; ri < CFArrayGetCount(runs); ri++)
            for (auto &p : *((CTRunRef)CFArrayGetValueAtIndex(runs, ri))->positions)
                p.x -= trailing;
    CTLineComputeCarets(l);
    return l;
}

/*
 * A line cut from a line shaped over more text, as Apple's typesetter makes
 * lines: glyphs keep the advances (and kerning) they had in context.
 * Left-to-right lines only; the caller reshapes when the text has bidi.
 * Tabs are set again for a line that starts `tab_offset` from the paragraph's
 * edge, unless that is negative.
 */
CTLineRef
CTLineCreateSlice(CTLineRef whole, CFRange range, double tab_offset)
{
    struct __CTLine *l = (struct __CTLine *)CTTypeCreateInstance(CTLineGetTypeID(), sizeof(struct __CTLine));
    l->string = (CFAttributedStringRef)CFRetain(whole->string);
    l->range = range;
    CFMutableArrayRef runs = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    l->runs = runs;
    double start_x = -1, x = 0;
    CGFloat ascent = 0, descent = 0, leading = -CGFLOAT_MAX;
    for (CFIndex ri = 0; ri < CFArrayGetCount(whole->runs); ri++) {
        CTRunRef r = (CTRunRef)CFArrayGetValueAtIndex(whole->runs, ri);
        if (r->range.location >= range.location + range.length || r->range.location + r->range.length <= range.location)
            continue;
        struct __CTRun *n = run_new();
        n->attributes = (CFDictionaryRef)CFRetain(r->attributes);
        n->font = (CTFontRef)CFRetain(r->font);
        n->status = r->status;
        n->delegated = r->delegated;
        n->delegate_ascent = r->delegate_ascent, n->delegate_descent = r->delegate_descent;
        n->text_matrix = r->text_matrix;
        n->tracking = r->tracking;
        CFIndex lo = std::max(range.location, r->range.location);
        CFIndex hi = std::min(range.location + range.length, r->range.location + r->range.length);
        n->range = CFRangeMake(lo, hi - lo);
        for (size_t k = 0; k < r->glyphs->size(); k++) {
            CFIndex idx = (*r->indices)[k];
            if (idx < range.location || idx >= range.location + range.length)
                continue;
            if (start_x < 0)
                start_x = CTRunClusterPen(r, k);
            if (n->glyphs->empty())
                n->width = (*r->positions)[k].x - CTRunClusterPen(r, k);
            n->glyphs->push_back((*r->glyphs)[k]);
            CGPoint p = (*r->positions)[k];
            n->positions->push_back(CGPointMake(p.x - start_x, p.y));
            n->advances->push_back((*r->advances)[k]);
            n->indices->push_back(idx);
            n->origins->push_back((*r->origins)[k]);
            n->width += (*r->advances)[k].width;
        }
        x += n->width;
        ascent = std::max(ascent, CTRunAscent(n));
        descent = std::max(descent, CTRunDescent(n));
        leading = std::max(leading, CTFontGetLeading(n->font));
        l->glyph_count += (CFIndex)n->glyphs->size();
        CFArrayAppendValue(runs, n);
        CFRelease(n);
    }
    l->ascent = ascent, l->descent = descent, l->leading = leading > -CGFLOAT_MAX ? leading : 0;
    std::vector<UniChar> chars((size_t)range.length + 1);
    CFStringGetCharacters(CFAttributedStringGetString(l->string), range, chars.data());
    if (tab_offset >= 0)
        x += set_tabs(l->string, range, chars, runs, tab_offset);
    l->width = x;
    CFCharacterSetRef ws = CFCharacterSetGetPredefined(kCFCharacterSetWhitespaceAndNewline);
    CFIndex t = range.length;
    while (t > 0 && CFCharacterSetIsCharacterMember(ws, chars[(size_t)t - 1]))
        t--;
    double trailing = 0;
    for (CFIndex ri = 0; ri < CFArrayGetCount(runs); ri++) {
        CTRunRef r = (CTRunRef)CFArrayGetValueAtIndex(runs, ri);
        for (size_t k = 0; k < r->glyphs->size(); k++)
            if ((*r->indices)[k] - range.location >= t)
                trailing += (*r->advances)[k].width;
    }
    l->trailing_whitespace = trailing;
    CTLineComputeCarets(l);
    return l;
}

bool
CTLineHasRightToLeft(CTLineRef l)
{
    for (CFIndex ri = 0; ri < CFArrayGetCount(l->runs); ri++)
        if (((CTRunRef)CFArrayGetValueAtIndex(l->runs, ri))->status & kCTRunStatusRightToLeft)
            return true;
    return false;
}

CTLineRef
CTLineCreateWithAttributedString(CFAttributedStringRef string)
{
    if (!string)
        return NULL;
    return CTLineCreateWithAttributedSubstring(string, CFRangeMake(0, CFAttributedStringGetLength(string)));
}

CFIndex CTLineGetGlyphCount(CTLineRef l) { return l ? l->glyph_count : 0; }
CFArrayRef CTLineGetGlyphRuns(CTLineRef l) { return l ? l->runs : NULL; }
CFRange CTLineGetStringRange(CTLineRef l) { return l ? l->range : CFRangeMake(0, 0); }
extern "C" Boolean CTLineIsRightToLeft(CTLineRef l)
{
    if (!l || !l->runs || CFArrayGetCount(l->runs) == 0)
        return false;
    CTRunRef first = (CTRunRef)CFArrayGetValueAtIndex(l->runs, 0);
    return (CTRunGetStatus(first) & kCTRunStatusRightToLeft) != 0;
}
double CTLineGetTrailingWhitespaceWidth(CTLineRef l) { return l ? l->trailing_whitespace : 0; }

double
CTLineGetTypographicBounds(CTLineRef l, CGFloat *ascent, CGFloat *descent, CGFloat *leading)
{
    if (!l)
        return 0;
    if (ascent)
        *ascent = l->ascent;
    if (descent)
        *descent = l->descent;
    if (leading)
        *leading = l->leading;
    return l->width;
}

CGRect
CTLineGetBoundsWithOptions(CTLineRef l, CTLineBoundsOptions options)
{
    if (!l)
        return CGRectZero;
    double w = l->width;
    if (options & kCTLineBoundsExcludeTypographicShifts)
        (void)0;
    if (options & kCTLineBoundsUseGlyphPathBounds)
    {
        CGRect ink = CTLineGetImageBounds(l, NULL);
        if (!CGRectIsNull(ink))
            return ink;
        /* nothing but spaces: an empty rectangle where the last one stands */
        CFIndex runs = CFArrayGetCount(l->runs);
        CGPoint last = CGPointZero;
        if (runs > 0) {
            CTRunRef run = (CTRunRef)CFArrayGetValueAtIndex(l->runs, runs - 1);
            CFIndex n = CTRunGetGlyphCount(run);
            if (n > 0)
                CTRunGetPositions(run, CFRangeMake(n - 1, 1), &last);
        }
        return CGRectMake(last.x, last.y, 0, 0);
    }
    if (options & kCTLineBoundsUseHangingPunctuation)
        (void)0;
    if (!(options & kCTLineBoundsExcludeTypographicLeading))
    {
        CGFloat leading = std::max(l->leading, (CGFloat)0);
        return CGRectMake(0, -l->descent - leading, w, l->ascent + l->descent + leading);
    }
    return CGRectMake(0, -l->descent, w, l->ascent + l->descent);
}

CGRect
CTLineGetImageBounds(CTLineRef l, CGContextRef context)
{
    if (!l)
        return CGRectNull;
    CGRect all = CGRectNull;
    for (CFIndex i = 0; i < CFArrayGetCount(l->runs); i++)
        all = CGRectUnion(all, CTRunGetImageBounds((CTRunRef)CFArrayGetValueAtIndex(l->runs, i), context, CFRangeMake(0, 0)));
    return all;
}

double
CTLineGetPenOffsetForFlush(CTLineRef l, CGFloat flushFactor, double flushWidth)
{
    if (!l)
        return 0;
    double used = l->width - l->trailing_whitespace;
    double off = (flushWidth - used) * fmin(1, fmax(0, flushFactor));
    return off > 0 ? off : 0;
}

CGFloat
CTLineGetOffsetForStringIndex(CTLineRef l, CFIndex index, CGFloat *secondary)
{
    if (!l)
        return 0;
    CFIndex i = index - l->range.location;
    if (i < 0)
        i = 0;
    if (i > l->range.length)
        i = l->range.length;
    CGFloat off = (*l->carets)[(size_t)i];
    if (secondary)
        *secondary = l->secondary && !isnan((*l->secondary)[(size_t)i]) ? (*l->secondary)[(size_t)i] : off;
    return off;
}

CFIndex
CTLineGetStringIndexForPosition(CTLineRef l, CGPoint position)
{
    if (!l || l->range.length == 0)
        return kCFNotFound;
    const std::vector<CGFloat> &c = *l->carets;
    CFIndex best = 0;
    double dist = INFINITY;
    if (position.x >= c.back())
        return l->range.location + l->range.length;
    for (size_t i = 0; i < c.size(); i++) {
        if (i > 0 && i < c.size() - 1 && c[i] == 0 && c[i - 1] > 0)
            continue;  /* characters truncated away */
        double d = fabs(position.x - c[i]);
        if (d < dist)
            dist = d, best = (CFIndex)i;
    }
    return l->range.location + best;
}

void
CTLineEnumerateCaretOffsets(CTLineRef l, void (^block)(double offset, CFIndex charIndex, bool leadingEdge, bool *stop))
{
    if (!l || !block)
        return;
    bool stop = false;
    for (CFIndex i = 0; i < l->range.length && !stop; i++) {
        block((*l->carets)[(size_t)i], l->range.location + i, true, &stop);
        if (!stop)
            block((*l->carets)[(size_t)i + 1], l->range.location + i, false, &stop);
    }
}

void
CTLineDraw(CTLineRef l, CGContextRef c)
{
    if (!l || !c)
        return;
    for (CFIndex i = 0; i < CFArrayGetCount(l->runs); i++)
        CTRunDraw((CTRunRef)CFArrayGetValueAtIndex(l->runs, i), c, CFRangeMake(0, 0));
}

#pragma mark - Truncation

/* The advances of the glyphs outside the hole [a, b). */
static double
width_around(CTLineRef l, CFIndex a, CFIndex b)
{
    double w = 0;
    for (CFIndex ri = 0; ri < CFArrayGetCount(l->runs); ri++) {
        CTRunRef r = (CTRunRef)CFArrayGetValueAtIndex(l->runs, ri);
        for (size_t k = 0; k < r->glyphs->size(); k++) {
            CFIndex i = (*r->indices)[k] - l->range.location;
            if (i < a || i >= b)
                w += (*r->advances)[k].width;
        }
    }
    return w;
}

/*
 * A line with a hole filled by the token, as macOS cuts it: at the end, at
 * the start, or in the middle with as much room on either side; the hole
 * takes in whitespace next to it. The token's run stands for the
 * characters left out. Whitespace at the line's end may stick out.
 */
CTLineRef
CTLineCreateTruncatedLine(CTLineRef l, double width, CTLineTruncationType type, CTLineRef token)
{
    if (!l)
        return NULL;
    if (l->width - l->trailing_whitespace <= width)
        return (CTLineRef)CFRetain(l);
    double token_width = token ? token->width : 0;
    if (token_width > width)
        return NULL;
    std::vector<UniChar> chars = CTLineCopyCharacters(l);
    CFIndex n = (CFIndex)chars.size() - 1;
    double room = width + l->trailing_whitespace - token_width;
    /* where the line can be cut: between characters as readers see them */
    std::vector<bool> cut((size_t)n + 1, false);
    UErrorCode err = U_ZERO_ERROR;
    UBreakIterator *graphemes = ubrk_open(UBRK_CHARACTER, "en", (const UChar *)chars.data(), (int32_t)n, &err);
    for (int32_t b = graphemes ? ubrk_first(graphemes) : UBRK_DONE; b != UBRK_DONE; b = ubrk_next(graphemes))
        cut[(size_t)b] = true;
    if (graphemes)
        ubrk_close(graphemes);
    cut[0] = cut[(size_t)n] = true;
    CFCharacterSetRef ws = CFCharacterSetGetPredefined(kCFCharacterSetWhitespaceAndNewline);
    /* what is kept before the hole and after it: all the room for one of them, or half each */
    CFIndex a = 0, b = n;
    double part = type == kCTLineTruncationMiddle ? room / 2 : room;
    double hanging = type == kCTLineTruncationMiddle ? l->trailing_whitespace : 0;
    if (type != kCTLineTruncationStart)
        for (CFIndex i = 1; i < n && width_around(l, i, n) <= part; i++)
            if (cut[(size_t)i])
                a = i;
    if (type != kCTLineTruncationEnd)
        for (CFIndex i = n - 1; i > a && width_around(l, 0, i) <= part + hanging; i--)
            if (cut[(size_t)i])
                b = i;
    while (a > 0 && CFCharacterSetIsCharacterMember(ws, chars[(size_t)a - 1]))
        a--;
    while (b < n && CFCharacterSetIsCharacterMember(ws, chars[(size_t)b]))
        b++;

    struct __CTLine *t = (struct __CTLine *)CTTypeCreateInstance(CTLineGetTypeID(), sizeof(struct __CTLine));
    t->string = (CFAttributedStringRef)CFRetain(l->string);
    t->range = l->range;
    t->right_to_left = l->right_to_left;
    t->forced_level = l->forced_level;
    CFMutableArrayRef runs = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    t->runs = runs;
    bool reshape = CTLineHasRightToLeft(l) || l->right_to_left;
    CTLineRef parts[3] = {NULL, token, NULL};
    CFRange before = CFRangeMake(l->range.location, a), after = CFRangeMake(l->range.location + b, n - b);
    if (before.length)
        parts[0] = reshape ? CTLineCreateWithAttributedSubstring(l->string, before, l->forced_level) : CTLineCreateSlice(l, before);
    if (after.length)
        parts[2] = reshape ? CTLineCreateWithAttributedSubstring(l->string, after, l->forced_level) : CTLineCreateSlice(l, after);
    double x = 0;
    for (int k = 0; k < 3; k++) {
        int which = t->right_to_left ? 2 - k : k;
        if (!parts[which])
            continue;
        struct __CTLine *part = CTLineCreateCopy(parts[which]);
        CFIndex count = CFArrayGetCount(part->runs);
        double start = part->right_to_left ? part->trailing_whitespace : 0;
        for (CFIndex ri = 0; ri < count; ri++) {
            struct __CTRun *r = (struct __CTRun *)CFArrayGetValueAtIndex(part->runs, ri);
            for (auto &p : *r->positions)
                p.x += x + start;
            if (which == 1) {
                /* the token's characters count from the hole's start; its last run takes the rest */
                CFIndex shift = l->range.location + a - token->range.location;
                for (auto &i : *r->indices)
                    i = std::min(i + shift, l->range.location + n - 1);
                r->range.location += shift;
                if (r->range.location + r->range.length >= shift + token->range.location + token->range.length)
                    r->range.length = l->range.location + b - r->range.location;
            }
            /* without a token the run before the hole stands for it */
            if (which == 0 && !token && r->range.location + r->range.length == l->range.location + a)
                r->range.length += b - a;
            CFArrayAppendValue(runs, r);
        }
        x += part->width;
        t->glyph_count += part->glyph_count;
        t->ascent = std::max(t->ascent, part->ascent);
        t->descent = std::max(t->descent, part->descent);
        t->leading = std::max(t->leading, part->leading);
        if (which == 2)
            t->trailing_whitespace = part->trailing_whitespace;
        CFRelease(part);
    }
    if (parts[0])
        CFRelease(parts[0]);
    if (parts[2])
        CFRelease(parts[2]);
    t->width = x;
    if (t->right_to_left && t->trailing_whitespace > 0)
        for (CFIndex ri = 0; ri < CFArrayGetCount(runs); ri++)
            for (auto &p : *((CTRunRef)CFArrayGetValueAtIndex(runs, ri))->positions)
                p.x -= t->trailing_whitespace;
    CTLineComputeCarets(t);
    if (t->right_to_left && a == 0)
        (*t->carets)[0] = t->width - t->trailing_whitespace;
    if (b == n && t->right_to_left) {
        (*t->carets)[(size_t)a] = token_width;
        for (CFIndex i = a + 1; i < n; i++)
            (*t->carets)[(size_t)i] = 0;
    } else if (b == n) {
        /* cut off at the end: characters past the token's have no place, the end is the line's */
        CFIndex shown = a + (token ? token->range.length : 0);
        for (CFIndex i = std::max(shown, (CFIndex)0); i < n; i++)
            (*t->carets)[(size_t)i] = 0;
        (*t->carets)[(size_t)n] = t->width;
    } else if (token && token->range.length && b > a) {
        /* and those the token stands for are at its far side */
        CFIndex shown = a + token->range.length;
        for (CFIndex i = shown; i < b && b < n; i++)
            (*t->carets)[(size_t)i] = (*t->carets)[(size_t)b];
    }
    return t;
}
