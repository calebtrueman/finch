/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * CTLineCreateJustifiedLine, by the rule macOS follows (learnt by measuring):
 *
 * - Between two glyphs, each side offers room by what it is. A space offers
 *   half an em to stretch, a letter 37/256 em; both offer 5.5/128 em to
 *   shrink. Ideographs, East Asian punctuation, emoji, Devanagari and Bengali
 *   stretch but don't shrink; Arabic letters do neither.
 * - A letter before a space (from the left) keeps its place: the space takes
 *   the room on its other side.
 * - The spaces' room is used first, then the letters', then whatever is left
 *   goes to the spaces again (to the letters when there are no spaces). Room
 *   is shared in proportion to what each place offers, so to the font size.
 * - Joined Arabic stretches by kashidas (tatweel glyphs) before all else. One
 *   place in each joined group comes first: after a medial seen, hah or heh
 *   that is followed by a letter with a tall or deep form, or the first place
 *   in the group. It takes up to 0.8 em; the other places share the rest.
 * - Whitespace at the end takes no room, and text up to the last tab is left
 *   alone.
 */
#include "CTLineInternal.h"
#include <unicode/uchar.h>
#include <unicode/uscript.h>
#include <math.h>
#include <algorithm>

enum { kStatusHasInsertedGlyphs = 1 << 3 };  /* set by macOS on runs with kashidas */

static const double kSpaceStretch = 0.5, kLetterStretch = 37.0 / 256, kShrink = 5.5 / 128, kFirstKashida = 0.8;

enum GlyphClass { Letter, Space, StretchOnly, Rigid };

static GlyphClass
classify(UChar32 c)
{
    if (c != 0x3000 && (u_isUWhiteSpace(c) || c == 0x2007))
        return Space;
    UErrorCode err = U_ZERO_ERROR;
    UScriptCode script = uscript_getScript(c, &err);
    if (script == USCRIPT_ARABIC || c == 0x640)
        return Rigid;
    if (script == USCRIPT_HAN || script == USCRIPT_DEVANAGARI || script == USCRIPT_BENGALI)
        return StretchOnly;
    int32_t width = u_getIntPropertyValue(c, UCHAR_EAST_ASIAN_WIDTH);
    if (script == USCRIPT_COMMON && (width == U_EA_WIDE || width == U_EA_FULLWIDTH))
        return StretchOnly;
    return Letter;
}

/* A cluster's glyphs, in the line's visual order. */
struct Item {
    size_t run, first, last;  /* its run, and its glyphs there */
    CFIndex index;            /* its first character, in the line */
    double em;
    GlyphClass cls;
    double extra;             /* added after it */
    double kashida;           /* of which, filled with tatweels */
};

#pragma mark - Kashidas

/* The letters macOS knows how to stretch between: those of Arabic, Persian (all but
   keheh and Farsi yeh) and Urdu code pages. */
static bool
known_letter(UniChar c)
{
    if (c >= 0x622 && c <= 0x64a)
        return !(c >= 0x63b && c <= 0x640);
    switch (c) {
    case 0x679: case 0x67e: case 0x686: case 0x688: case 0x691: case 0x698:
    case 0x6af: case 0x6ba: case 0x6c1: case 0x6d2:
        return true;
    }
    return false;
}

static bool
joins_next(UniChar c)
{
    int32_t j = u_getIntPropertyValue(c, UCHAR_JOINING_TYPE);
    if (j != U_JT_DUAL_JOINING && j != U_JT_JOIN_CAUSING)
        return false;
    return c != 0x649 && c != 0x6ba && c != 0x66e && c != 0x66f && !(c >= 0x63b && c <= 0x63f);
}

static bool
joins_previous(UniChar c)
{
    int32_t j = u_getIntPropertyValue(c, UCHAR_JOINING_TYPE);
    return j == U_JT_DUAL_JOINING || j == U_JT_JOIN_CAUSING || j == U_JT_RIGHT_JOINING;
}

/* Whether the place between `c` and `next` is a group's best one. */
static bool
best_place(UniChar c, UniChar next)
{
    switch (next) {
    case 0x62f: case 0x630: case 0x631: case 0x632: case 0x637: case 0x638: case 0x644: case 0x688: case 0x691:
        return (c >= 0x62c && c <= 0x62e) || c == 0x633 || c == 0x634 || c == 0x647;
    case 0x645:
        return c >= 0x62c && c <= 0x62e;
    case 0x628: case 0x62a: case 0x62b: case 0x649: case 0x64a: case 0x679: case 0x67e:
        return c == 0x633 || c == 0x634 || c == 0x647;
    }
    return false;
}

/*
 * The places for kashidas in the text: 1 (first choice) or 2 at each letter
 * joined to the one before it, 0 elsewhere.
 */
static std::vector<char>
kashida_places(const std::vector<UniChar> &chars, CFIndex n)
{
    std::vector<char> places((size_t)n, 0);
    CFIndex i = 0;
    while (i < n) {
        /* a group of letters joined to each other, with the marks among them left out */
        std::vector<CFIndex> group = {i};
        CFIndex next = i + 1;
        for (;;) {
            while (next < n && u_getIntPropertyValue(chars[(size_t)next], UCHAR_JOINING_TYPE) == U_JT_TRANSPARENT)
                next++;
            if (next >= n || !joins_next(chars[(size_t)group.back()]) || !joins_previous(chars[(size_t)next]))
                break;
            group.push_back(next++);
        }
        i = next;
        bool all_known = true;
        CFIndex first = -1, best = -1;
        for (size_t k = 0; k < group.size(); k++) {
            UniChar c = chars[(size_t)group[k]], prev = k ? chars[(size_t)group[k - 1]] : 0;
            if (c != 0x640 && !known_letter(c))
                all_known = false;
            if (!k || !known_letter(c) || (prev == 0x644 && (c == 0x622 || c == 0x623 || c == 0x625 || c == 0x627)))
                continue;
            places[(size_t)group[k]] = 2;
            if (first < 0)
                first = group[k];
            if (best < 0 && best_place(prev, c))
                best = group[k];
        }
        if (all_known && first >= 0)
            places[(size_t)(best >= 0 ? best : first)] = 1;
    }
    return places;
}

/* Fill `extra` with kashidas; false if the line has no place for them. */
static bool
add_kashidas(std::vector<Item> &items, const std::vector<UniChar> &chars, CFIndex n, CTLineRef l, double extra)
{
    std::vector<char> places = kashida_places(chars, n);
    std::vector<size_t> level[2];
    double em[2] = {};
    for (size_t k = 0; k + 1 < items.size(); k++) {
        /* right to left: the letter on the right comes before this one */
        const Item &a = items[k], &b = items[k + 1];
        CTRunRef r = (CTRunRef)CFArrayGetValueAtIndex(l->runs, (CFIndex)a.run);
        UniChar tatweel = 0x640;
        CGGlyph g;
        if (a.run != b.run || !(r->status & kCTRunStatusRightToLeft) || a.index <= b.index ||
            !places[(size_t)a.index] || !CTFontGetGlyphsForCharacters(r->font, &tatweel, &g, 1))
            continue;
        int which = places[(size_t)a.index] - 1;
        level[which].push_back(k);
        em[which] += a.em;
    }
    if (em[0] + em[1] <= 0)
        return false;
    double first = em[1] > 0 ? std::min(extra, em[0] * kFirstKashida) : extra;
    double amounts[2] = {first, extra - first};
    for (int w = 0; w < 2; w++)
        for (size_t k : level[w])
            items[k].extra = items[k].kashida = amounts[w] * items[k].em / em[w];
    return true;
}

#pragma mark - Spaces and letters

/* How much room `c` offers on one side, at the spaces' level or the letters'. */
static double
side(const Item &c, bool spaces, bool stretch)
{
    if ((c.cls == Space) != spaces || c.cls == Rigid || (!stretch && c.cls == StretchOnly))
        return 0;
    return c.em * (!stretch ? kShrink : spaces ? kSpaceStretch : kLetterStretch);
}

/* Spread `extra` (negative to shrink) over the gaps; false if there is nowhere to put it. */
static bool
spread(std::vector<Item> &items, double extra)
{
    bool stretch = extra > 0;
    double amount = fabs(extra), totals[2] = {};
    std::vector<double> room[2];
    for (size_t k = 0; k + 1 < items.size(); k++) {
        const Item &a = items[k], &b = items[k + 1];
        /* a letter keeps its place before a space */
        bool attached = b.cls == Space && a.cls != Space && side(a, false, stretch) > 0;
        for (int w = 0; w < 2; w++) {
            double r = attached ? 0 : side(a, w == 0, stretch) + side(b, w == 0, stretch);
            room[w].push_back(r);
            totals[w] += r;
        }
    }
    if (totals[0] + totals[1] <= 0)
        return false;
    double used[2];
    used[0] = std::min(amount, totals[0]);
    used[1] = std::min(amount - used[0], totals[1]);
    used[totals[0] > 0 ? 0 : 1] += amount - used[0] - used[1];
    for (size_t k = 0; k + 1 < items.size(); k++)
        for (int w = 0; w < 2; w++)
            if (totals[w] > 0)
                items[k].extra += (stretch ? 1 : -1) * used[w] * room[w][k] / totals[w];
    return true;
}

#pragma mark - The line

/* Move a line's glyphs apart by what follows each item, adding the kashidas' glyphs. */
static void
apply(struct __CTLine *l, const std::vector<Item> &items, CFIndex text_end)
{
    double shift = 0;
    size_t item = 0;
    l->glyph_count = 0;
    for (CFIndex ri = 0; ri < CFArrayGetCount(l->runs); ri++) {
        struct __CTRun *r = (struct __CTRun *)CFArrayGetValueAtIndex(l->runs, ri);
        std::vector<CGGlyph> glyphs;
        std::vector<CGPoint> positions;
        std::vector<CGSize> advances;
        std::vector<CFIndex> indices;
        std::vector<CGPoint> origins;
        double before = shift, dropped = 0;
        for (size_t g = 0; g < r->glyphs->size(); g++) {
            CGPoint p = (*r->positions)[g];
            CGSize a = (*r->advances)[g];
            CFIndex index = (*r->indices)[g];
            p.x += shift;
            if (index - l->range.location >= text_end) {
                if (p.x < 0)  /* hanging before a right-to-left line */
                    p.x = 0, dropped += a.width;
                else
                    shift -= a.width;
                a.width = 0;
            }
            glyphs.push_back((*r->glyphs)[g]);
            positions.push_back(p);
            advances.push_back(a);
            indices.push_back(index);
            origins.push_back((*r->origins)[g]);
            while (item < items.size() && (items[item].run < (size_t)ri ||
                                           (items[item].run == (size_t)ri && items[item].last < g)))
                item++;
            if (item < items.size() && items[item].run == (size_t)ri && items[item].last == g) {
                const Item &it = items[item];
                if (it.kashida > 0) {
                    UniChar tatweel = 0x640;
                    CGGlyph kg = 0;
                    CGSize size;
                    CTFontGetGlyphsForCharacters(r->font, &tatweel, &kg, 1);
                    CTFontGetAdvancesForGlyphs(r->font, kCTFontOrientationHorizontal, &kg, &size, 1);
                    double count = size.width > 0 ? ceil(it.kashida / size.width) : 1;
                    count = std::min(std::max(count, 1.0), 10000.0);
                    /* they start at the pen, which the next cluster's marks may be ahead of */
                    double pen = CTRunClusterPen(r, g + 1) + shift, each = it.kashida / count;
                    double next = p.x + a.width + it.kashida;
                    advances.back().width = pen - p.x;
                    for (int k = 0; k < (int)count; k++) {
                        glyphs.push_back(kg);
                        positions.push_back(CGPointMake(pen + k * each, 0));
                        advances.push_back(CGSizeMake(each, 0));
                        indices.push_back(index);
                        origins.push_back(CGPointZero);
                    }
                    advances.back().width = next - positions.back().x;
                    r->status |= kStatusHasInsertedGlyphs;
                } else {
                    advances.back().width += it.extra;
                }
                shift += it.extra;
            }
        }
        *r->glyphs = glyphs, *r->positions = positions, *r->advances = advances, *r->indices = indices;
        *r->origins = origins;
        r->width += shift - before - dropped;
        l->glyph_count += (CFIndex)glyphs.size();
    }
}

CTLineRef
CTLineCreateJustifiedLine(CTLineRef l, CGFloat factor, double width)
{
    if (!l || !(width >= 0))
        return NULL;
    struct __CTLine *j = CTLineCreateCopy(l);
    std::vector<UniChar> chars = CTLineCopyCharacters(l);
    CFIndex n = (CFIndex)chars.size() - 1;
    CFCharacterSetRef ws = CFCharacterSetGetPredefined(kCFCharacterSetWhitespaceAndNewline);
    CFIndex text_end = n, start = 0;
    while (text_end > 0 && CFCharacterSetIsCharacterMember(ws, chars[(size_t)text_end - 1]))
        text_end--;
    for (CFIndex i = 0; i < text_end; i++)
        if (chars[(size_t)i] == '\t')
            start = i + 1;
    double used = l->width - l->trailing_whitespace;
    double extra = (width - used) * fmin(1, fmax(0, factor));
    if (!(factor > 0) || extra == 0)
        return j;

    std::vector<Item> items;
    for (CFIndex ri = 0; ri < CFArrayGetCount(l->runs); ri++) {
        CTRunRef r = (CTRunRef)CFArrayGetValueAtIndex(l->runs, ri);
        for (size_t g = 0; g < r->glyphs->size(); g++) {
            CFIndex index = (*r->indices)[g] - l->range.location;
            if (index < start || index >= text_end)
                continue;
            if (!items.empty() && items.back().run == (size_t)ri && items.back().index == index) {
                items.back().last = g;
                continue;
            }
            UChar32 c = chars[(size_t)index];
            if (U16_IS_LEAD(c) && index + 1 < n && U16_IS_TRAIL(chars[(size_t)index + 1]))
                c = U16_GET_SUPPLEMENTARY(c, chars[(size_t)index + 1]);
            items.push_back({(size_t)ri, g, g, index, r->font ? CTFontGetSize(r->font) : 0, classify(c), 0, 0});
        }
    }
    bool done = extra > 0 && add_kashidas(items, chars, n, l, extra);
    if (!done)
        done = spread(items, extra);
    if (!done && extra < 0) {
        CFRelease(j);
        return NULL;
    }
    apply(j, items, text_end);
    j->width = done ? used + extra : used;
    j->trailing_whitespace = 0;
    CTLineComputeCarets(j);
    return j;
}
