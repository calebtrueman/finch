// SPDX-License-Identifier: MIT OR Apache-2.0
/*
 * HIShape: areas on the screen. One made from a rectangle is that rectangle, fractions and all. What comes of
 * combining shapes is made of whole points: bands from top to bottom, each with its rectangles from left to right,
 * the rectangles' edges rounded outwards first. (As measured on macOS 26; finch-hishape-test compares the two.)
 */
#include <ApplicationServices/ApplicationServices.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

/* CoreFoundation's runtime (swift-corelibs' CFRuntime.h): CF types of our own. */
typedef struct {
    uintptr_t isa;
    _Atomic(uint64_t) info;
} CFRuntimeBase;

typedef struct {
    CFIndex version;
    const char *className;
    void (*init)(CFTypeRef);
    CFTypeRef (*copy)(CFAllocatorRef, CFTypeRef);
    void (*finalize)(CFTypeRef);
    Boolean (*equal)(CFTypeRef, CFTypeRef);
    CFHashCode (*hash)(CFTypeRef);
    CFStringRef (*copyFormattingDesc)(CFTypeRef, CFDictionaryRef);
    CFStringRef (*copyDebugDesc)(CFTypeRef);
    void (*reclaim)(CFTypeRef);
    uint32_t (*refcount)(intptr_t, CFTypeRef);
    uintptr_t requiredAlignment;
} CFRuntimeClass;

extern CFTypeID _CFRuntimeRegisterClass(const CFRuntimeClass *cls);
extern CFTypeRef _CFRuntimeCreateInstance(CFAllocatorRef allocator, CFTypeID typeID, CFIndex extraBytes,
                                          unsigned char *category);

typedef struct {
    int32_t left, top, right, bottom;
} Box;

typedef struct {
    Box *boxes;
    size_t count, room;
} Region;

struct __HIShape {
    CFRuntimeBase base;
    Boolean changes;
    Boolean plain;  /* `rect` and nothing else */
    Boolean hollow; /* a region of which nothing is left: no rectangle to tell of */
    CGRect rect;    /* (a hollow one: where it was) */
    Region region;
};

static void
add_box(Region *r, Box b)
{
    if (r->count == r->room) {
        r->room = r->room ? r->room * 2 : 8;
        r->boxes = reallocf(r->boxes, r->room * sizeof *r->boxes);
        if (!r->boxes)
            abort();
    }
    r->boxes[r->count++] = b;
}

static int
by_number(const void *a, const void *b)
{
    int32_t x = *(const int32_t *)a, y = *(const int32_t *)b;
    return x < y ? -1 : x > y;
}

static Boolean
covers(const Region *r, int32_t x, int32_t y)
{
    for (size_t i = 0; i < r->count; i++)
        if (x >= r->boxes[i].left && x < r->boxes[i].right && y >= r->boxes[i].top && y < r->boxes[i].bottom)
            return true;
    return false;
}

static size_t
distinct(int32_t *n, size_t count)
{
    qsort(n, count, sizeof *n, by_number);
    size_t kept = 0;
    for (size_t i = 0; i < count; i++)
        if (!kept || n[kept - 1] != n[i])
            n[kept++] = n[i];
    return kept;
}

/* What is in a, b or both, by a bit for each: 1 for only a, 2 for only b, 4 for both. */
enum { kIntersect = 4, kDifference = 1, kUnion = 7, kXor = 3 };

/* (`out` is another region than the two) */
static void
combine(const Region *a, const Region *b, int which, Region *out)
{
    size_t boxes = a->count + b->count, ys = 0, xs;
    out->count = 0;
    if (!boxes)
        return;
    int32_t *y = malloc(2 * boxes * sizeof *y), *x = malloc(2 * boxes * sizeof *x);
    if (!x || !y)
        abort();
    const Region *both[2] = {a, b};
    for (int k = 0; k < 2; k++)
        for (size_t i = 0; i < both[k]->count; i++)
            y[ys++] = both[k]->boxes[i].top, y[ys++] = both[k]->boxes[i].bottom;
    ys = distinct(y, ys);
    size_t above = 0, above_count = 0;
    for (size_t band = 0; band + 1 < ys; band++) {
        xs = 0;
        for (int k = 0; k < 2; k++)
            for (size_t i = 0; i < both[k]->count; i++) {
                Box c = both[k]->boxes[i];
                if (c.top <= y[band] && c.bottom > y[band])
                    x[xs++] = c.left, x[xs++] = c.right;
            }
        xs = distinct(x, xs);
        size_t start = out->count;
        for (size_t i = 0; i + 1 < xs; i++) {
            Boolean in_a = covers(a, x[i], y[band]), in_b = covers(b, x[i], y[band]);
            if (!((in_a && in_b ? 4 : in_a ? 1 : in_b ? 2 : 0) & which))
                continue;
            if (out->count > start && out->boxes[out->count - 1].right == x[i])
                out->boxes[out->count - 1].right = x[i + 1];
            else
                add_box(out, (Box){x[i], y[band], x[i + 1], y[band + 1]});
        }
        /* the same as the band above: one */
        size_t count = out->count - start;
        Boolean same = count && count == above_count && out->boxes[above].bottom == y[band];
        for (size_t i = 0; same && i < count; i++)
            same = out->boxes[above + i].left == out->boxes[start + i].left && out->boxes[above + i].right == out->boxes[start + i].right;
        if (same) {
            for (size_t i = 0; i < count; i++)
                out->boxes[above + i].bottom = y[band + 1];
            out->count = start;
        } else {
            above = start;
            above_count = count;
        }
    }
    free(x);
    free(y);
}

static int32_t
whole(double v)
{
    return v <= INT32_MIN / 2 ? INT32_MIN / 2 : v >= INT32_MAX / 2 ? INT32_MAX / 2 : (int32_t)v;
}

/* A shape as a region: its own, or `made` from its rectangle (with a box to be freed). */
static Region
as_region(HIShapeRef s, Region *made)
{
    if (!s->plain)
        return s->region;
    *made = (Region){0};
    if (!CGRectIsEmpty(s->rect) && !CGRectIsNull(s->rect)) {
        CGRect r = CGRectStandardize(s->rect);
        add_box(made, (Box){whole(floor(r.origin.x)), whole(floor(r.origin.y)), whole(ceil(CGRectGetMaxX(r))), whole(ceil(CGRectGetMaxY(r)))});
    }
    return *made;
}

static CGRect
box_rect(Box b)
{
    return CGRectMake(b.left, b.top, (double)b.right - b.left, (double)b.bottom - b.top);
}

static Box
extent(const Region *r)
{
    Box e = r->count ? r->boxes[0] : (Box){0};
    for (size_t i = 1; i < r->count; i++) {
        Box b = r->boxes[i];
        e = (Box){MIN(e.left, b.left), MIN(e.top, b.top), MAX(e.right, b.right), MAX(e.bottom, b.bottom)};
    }
    return e;
}

/* Puts a region in a shape, which then has its boxes. */
static void
take(HIMutableShapeRef shape, Region r)
{
    struct __HIShape *s = (struct __HIShape *)shape;
    free(s->region.boxes);
    s->region = (Region){0};
    s->hollow = false;
    if (r.count > 1) {
        s->plain = false;
        s->region = r;
        s->rect = box_rect(extent(&r));
        return;
    }
    s->plain = true;
    s->rect = r.count ? box_rect(r.boxes[0]) : CGRectZero;
    free(r.boxes);
}

static void
gone(CFTypeRef cf)
{
    free(((struct __HIShape *)cf)->region.boxes);
}

static Boolean
same(CFTypeRef a, CFTypeRef b)
{
    HIShapeRef x = a, y = b;
    if (x->plain != y->plain)
        return false;
    if (x->plain)
        return CGRectEqualToRect(x->rect, y->rect);
    return x->region.count == y->region.count && !memcmp(x->region.boxes, y->region.boxes, x->region.count * sizeof(Box));
}

static CFHashCode
hash(CFTypeRef cf)
{
    HIShapeRef s = cf;
    return (CFHashCode)(int64_t)(CGRectIsNull(s->rect) || CGRectIsInfinite(s->rect) ? 1 : s->rect.origin.x + 31 * s->rect.origin.y + 961 * s->rect.size.width);
}

static CFStringRef
describe(CFTypeRef cf)
{
    HIShapeRef s = cf;
    return CFStringCreateWithFormat(NULL, NULL, CFSTR("<HIShape %p {{%g, %g}, {%g, %g}}%s>"), s, s->rect.origin.x, s->rect.origin.y, s->rect.size.width,
        s->rect.size.height, s->plain ? "" : " (a region)");
}

CFTypeID
HIShapeGetTypeID(void)
{
    static const CFRuntimeClass type = {.className = "HIShape", .finalize = gone, .equal = same, .hash = hash, .copyDebugDesc = describe};
    static CFTypeID id;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ id = _CFRuntimeRegisterClass(&type); });
    return id;
}

static struct __HIShape *
make(CGRect rect, Boolean changes)
{
    struct __HIShape *s = (struct __HIShape *)_CFRuntimeCreateInstance(NULL, HIShapeGetTypeID(), sizeof *s - sizeof(CFRuntimeBase), NULL);
    if (s) {
        s->changes = changes;
        s->plain = true;
        s->rect = rect;
        s->region = (Region){0};
    }
    return s;
}

static struct __HIShape *
copy_of(HIShapeRef of, Boolean changes)
{
    struct __HIShape *s = of ? make(of->rect, changes) : NULL;
    if (s && !of->plain) {
        s->plain = false;
        for (size_t i = 0; i < of->region.count; i++)
            add_box(&s->region, of->region.boxes[i]);
    }
    return s;
}

HIShapeRef HIShapeCreateEmpty(void) { return make(CGRectZero, false); }
HIShapeRef HIShapeCreateWithRect(const CGRect *rect) { return rect ? make(*rect, false) : NULL; }
HIShapeRef HIShapeCreateCopy(HIShapeRef shape) { return copy_of(shape, false); }
HIMutableShapeRef HIShapeCreateMutable(void) { return make(CGRectZero, true); }
HIMutableShapeRef HIShapeCreateMutableCopy(HIShapeRef shape) { return copy_of(shape, true); }
HIMutableShapeRef HIShapeCreateMutableWithRect(const CGRect *rect) { return rect ? make(*rect, true) : NULL; }

static Region
combined(HIShapeRef a, HIShapeRef b, int which)
{
    Region made[2] = {{0}}, out = {0};
    Region x = as_region(a, &made[0]), y = as_region(b, &made[1]);
    combine(&x, &y, which, &out);
    free(made[0].boxes);
    free(made[1].boxes);
    return out;
}

static HIShapeRef
create_combined(HIShapeRef a, HIShapeRef b, int which)
{
    if (!a || !b)
        return NULL;
    struct __HIShape *s = make(CGRectZero, false);
    if (s)
        take(s, combined(a, b, which));
    return s;
}

static OSStatus
combine_into(HIShapeRef a, HIShapeRef b, int which, HIMutableShapeRef out)
{
    if (!a || !b || !out || !out->changes)
        return paramErr;
    take(out, combined(a, b, which));
    return noErr;
}

HIShapeRef HIShapeCreateIntersection(HIShapeRef a, HIShapeRef b) { return create_combined(a, b, kIntersect); }
HIShapeRef HIShapeCreateDifference(HIShapeRef a, HIShapeRef b) { return create_combined(a, b, kDifference); }
HIShapeRef HIShapeCreateUnion(HIShapeRef a, HIShapeRef b) { return create_combined(a, b, kUnion); }
HIShapeRef HIShapeCreateXor(HIShapeRef a, HIShapeRef b) { return create_combined(a, b, kXor); }
OSStatus HIShapeIntersect(HIShapeRef a, HIShapeRef b, HIMutableShapeRef out) { return combine_into(a, b, kIntersect, out); }
OSStatus HIShapeDifference(HIShapeRef a, HIShapeRef b, HIMutableShapeRef out) { return combine_into(a, b, kDifference, out); }
OSStatus HIShapeUnion(HIShapeRef a, HIShapeRef b, HIMutableShapeRef out) { return combine_into(a, b, kUnion, out); }
OSStatus HIShapeXor(HIShapeRef a, HIShapeRef b, HIMutableShapeRef out) { return combine_into(a, b, kXor, out); }

OSStatus
HIShapeUnionWithRect(HIMutableShapeRef shape, const CGRect *rect)
{
    if (!shape || !shape->changes || !rect)
        return paramErr;
    HIShapeRef other = make(*rect, false);
    if (!other)
        return memFullErr;
    OSStatus status = HIShapeUnion(shape, other, shape);
    CFRelease(other);
    return status;
}

Boolean HIShapeIsEmpty(HIShapeRef s) { return !s || (s->plain && CGRectIsEmpty(s->rect)); }
Boolean HIShapeIsRectangular(HIShapeRef s) { return s && s->plain; }

Boolean
HIShapeContainsPoint(HIShapeRef s, const CGPoint *point)
{
    if (!s || !point)
        return false;
    if (s->plain)
        return CGRectContainsPoint(s->rect, *point);
    return covers(&s->region, whole(floor(point->x)), whole(floor(point->y)));
}

Boolean
HIShapeIntersectsRect(HIShapeRef s, const CGRect *rect)
{
    if (!s || !rect || CGRectIsNull(*rect))
        return false;
    if (s->plain)
        return CGRectIntersectsRect(s->rect, *rect);
    for (size_t i = 0; i < s->region.count; i++)
        if (CGRectIntersectsRect(box_rect(s->region.boxes[i]), *rect))
            return true;
    return false;
}

CGRect *
HIShapeGetBounds(HIShapeRef s, CGRect *out)
{
    if (s && out)
        *out = s->rect;
    return out;
}

OSStatus
HIShapeReplacePathInCGContext(HIShapeRef s, CGContextRef cg)
{
    if (!s || !cg)
        return paramErr;
    CGContextBeginPath(cg);
    if (s->plain) {
        if (!CGRectIsEmpty(s->rect))
            CGContextAddRect(cg, s->rect);
        return noErr;
    }
    for (size_t i = 0; i < s->region.count; i++)
        CGContextAddRect(cg, box_rect(s->region.boxes[i]));
    return noErr;
}

/* The rectangles, from the sides asked for; a callback's error ends it, with a last call to say so (unless the first
 * call was the one that failed). */
OSStatus
HIShapeEnumerate(HIShapeRef s, OptionBits options, HIShapeEnumerateProcPtr proc, void *refcon)
{
    if (!s || !proc || options & ~(OptionBits)kHIShapeParseFromBottomRight)
        return paramErr;
    OSStatus status = proc(kHIShapeEnumerateInit, s, NULL, refcon);
    if (status != noErr)
        return status;
    if (s->plain && !s->hollow)
        status = proc(kHIShapeEnumerateRect, s, &s->rect, refcon);
    Boolean up = (options & kHIShapeParseFromBottom) != 0, back = (options & kHIShapeParseFromRight) != 0;
    const Region *r = &s->region;
    size_t done = 0;
    while (!s->plain && status == noErr && done < r->count) {
        /* the next band */
        size_t first = up ? r->count - 1 - done : done, last = first;
        while (up ? first > 0 && r->boxes[first - 1].top == r->boxes[last].top : last + 1 < r->count && r->boxes[last + 1].top == r->boxes[first].top)
            up ? first-- : last++;
        for (size_t i = 0; status == noErr && i <= last - first; i++) {
            CGRect rect = box_rect(r->boxes[back ? last - i : first + i]);
            status = proc(kHIShapeEnumerateRect, s, &rect, refcon);
        }
        done += last - first + 1;
    }
    OSStatus ended = proc(kHIShapeEnumerateTerminate, s, NULL, refcon);
    return status != noErr ? status : ended;
}

OSStatus
HIShapeSetEmpty(HIMutableShapeRef s)
{
    if (!s || !s->changes)
        return paramErr;
    take(s, (Region){0});
    return noErr;
}

OSStatus
HIShapeSetWithShape(HIMutableShapeRef to, HIShapeRef from)
{
    if (!to || !to->changes || !from)
        return paramErr;
    if (to == from)
        return noErr;
    Region copy = {0};
    for (size_t i = 0; i < from->region.count; i++)
        add_box(&copy, from->region.boxes[i]);
    take(to, copy);
    if (from->plain) {
        ((struct __HIShape *)to)->rect = from->rect;
        ((struct __HIShape *)to)->hollow = from->hollow;
    }
    return noErr;
}

/* (both go by whole points) */
OSStatus
HIShapeOffset(HIMutableShapeRef shape, CGFloat x, CGFloat y)
{
    struct __HIShape *s = (struct __HIShape *)shape;
    if (!s || !s->changes)
        return paramErr;
    int32_t dx = whole(x), dy = whole(y);
    if (!CGRectIsNull(s->rect))
        s->rect = CGRectOffset(s->rect, dx, dy);
    for (size_t i = 0; i < s->region.count; i++) {
        Box *b = &s->region.boxes[i];
        *b = (Box){b->left + dx, b->top + dy, b->right + dx, b->bottom + dy};
    }
    return noErr;
}

OSStatus
HIShapeInset(HIMutableShapeRef shape, CGFloat x, CGFloat y)
{
    struct __HIShape *s = (struct __HIShape *)shape;
    if (!s || !s->changes)
        return paramErr;
    int32_t dx = whole(x), dy = whole(y);
    if (s->plain) {
        s->rect = CGRectInset(s->rect, dx, dy);
        return noErr;
    }
    /* smaller by what is outside made as much larger, along each axis by itself */
    CGRect was = s->rect;
    for (int axis = 0; axis < 2; axis++) {
        int32_t in_x = axis ? 0 : dx, in_y = axis ? dy : 0, by_x = abs(in_x), by_y = abs(in_y);
        if (!by_x && !by_y)
            continue;
        Region now, made, all = {0}, from = {0}, grown = {0}, out = {0}, none = {0};
        now = as_region(s, &made);
        Boolean own = s->plain;
        Box e = extent(&now);
        add_box(&all, (Box){e.left - 2 * by_x - 1, e.top - 2 * by_y - 1, e.right + 2 * by_x + 1, e.bottom + 2 * by_y + 1});
        Boolean smaller = in_x > 0 || in_y > 0;
        combine(smaller ? &all : &now, smaller ? &now : &none, kDifference, &from);
        for (size_t i = 0; i < from.count; i++) {
            Box b = from.boxes[i];
            Region one = {&(Box){b.left - by_x, b.top - by_y, b.right + by_x, b.bottom + by_y}, 1, 1}, sum = {0};
            combine(&grown, &one, kUnion, &sum);
            free(grown.boxes);
            grown = sum;
        }
        combine(smaller ? &now : &grown, smaller ? &grown : &none, kDifference, &out);
        if (own)
            free(made.boxes);
        free(all.boxes);
        free(from.boxes);
        free(grown.boxes);
        take(s, out);
    }
    if (CGRectIsEmpty(s->rect)) {
        s->rect = CGRectMake(floor(CGRectGetMidX(was)), floor(CGRectGetMidY(was)), 0, 0);
        s->hollow = true;
    }
    return noErr;
}
