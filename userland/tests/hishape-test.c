// SPDX-License-Identifier: MIT OR Apache-2.0
/* HIShape: how fractions, empties, directions and errors come out. */
#include <ApplicationServices/ApplicationServices.h>
#include <dlfcn.h>
#include <stdio.h>

static OSStatus
en(int m, HIShapeRef s, const CGRect *r, void *c)
{
    (void)s;
    int *n = c;
    const char *names[] = {"?", "init", "rect", "?", "end"};
    if (r)
        printf(" %s[%g %g %g %g]", m >= 1 && m <= 4 ? names[m] : "?", r->origin.x, r->origin.y, r->size.width, r->size.height);
    else
        printf(" %d", m);
    return --*n == 0 ? 77 : 0;
}
static void
show(const char *n, HIShapeRef s)
{
    CGRect b = CGRectMake(-1, 0, 0, 0);
    CGRect *ret = s ? HIShapeGetBounds(s, &b) : NULL;
    int left = 1000;
    printf("%s: %s", n, s ? "" : "NULL\n");
    if (!s)
        return;
    printf("%g %g %g %g ret %d empty %d rect %d |", b.origin.x, b.origin.y, b.size.width, b.size.height, ret == &b, HIShapeIsEmpty(s),
           HIShapeIsRectangular(s));
    printf(" -> %d\n", HIShapeEnumerate(s, kHIShapeParseFromTop, en, &left));
}
int
main(void)
{
    Dl_info info;
    dladdr((void *)HIShapeCreateEmpty, &info);
    printf("%s\n", info.dli_fname);
    CGRect a = {{10, 10}, {40, 30}}, b = {{30, 20}, {40, 30}}, f = {{10.4, 10.6}, {5.3, 5.5}}, z = {{5, 5}, {0, 10}},
           neg = {{50, 50}, {-20, -10}};
    HIShapeRef A = HIShapeCreateWithRect(&a), B = HIShapeCreateWithRect(&b), E = HIShapeCreateEmpty();
    show("a", A);
    show("empty", E);
    show("fraction", HIShapeCreateWithRect(&f));
    show("no width", HIShapeCreateWithRect(&z));
    show("negative", HIShapeCreateWithRect(&neg));
    show("null", HIShapeCreateWithRect(&CGRectNull));
    show("infinite", HIShapeCreateWithRect(&CGRectInfinite));
    HIShapeRef U = HIShapeCreateUnion(A, B), X = HIShapeCreateXor(A, B);
    show("union", U);
    show("both", HIShapeCreateIntersection(A, B));
    show("difference", HIShapeCreateDifference(A, B));
    show("xor", X);
    show("copy", HIShapeCreateCopy(U));
    show("with empty", HIShapeCreateUnion(A, E));
    static const OptionBits o[] = {0, 1, 2, 3, 4, 8};
    for (int i = 0; i < 6; i++) {
        int left = 1000;
        printf("option %u:", o[i]);
        printf(" -> %d\n", HIShapeEnumerate(X, o[i], en, &left));
    }
    for (int k = 1; k < 4; k++) {
        int left = k;
        printf("stopped after %d:", k);
        printf(" -> %d\n", HIShapeEnumerate(X, 0, en, &left));
    }
    {
        int left = 9;
        printf("empty:");
        printf(" -> %d\n", HIShapeEnumerate(E, 0, en, &left));
    }
    double p[][2] = {{10, 10}, {9.9, 10}, {49.9, 39.9}, {50, 30}, {50, 15}, {69.9, 49.9}, {70, 50}, {30, 40}, {30, 39.5}};
    for (int i = 0; i < 9; i++) {
        CGPoint q = {p[i][0], p[i][1]};
        printf("%d", HIShapeContainsPoint(U, &q));
    }
    printf("\n");
    CGRect rs[] = {{{0, 0}, {10, 10}}, {{0, 0}, {10.5, 10.5}}, {{0, 0}, {11, 11}},
                   {{50, 10}, {5, 5}}, {{50, 10}, {5, 10.5}},  {{20, 20}, {0, 0}}};
    for (int i = 0; i < 6; i++)
        printf("%d", HIShapeIntersectsRect(U, &rs[i]));
    printf("\n");
    HIMutableShapeRef m = HIShapeCreateMutable();
    show("mutable", m);
    printf("%d\n", HIShapeSetWithShape(m, U));
    show("set", m);
    printf("%d\n", HIShapeOffset(m, 3, -4));
    show("offset", m);
    printf("%d\n", HIShapeOffset(m, .5, .5));
    show("offset half", m);
    printf("%d\n", HIShapeInset(m, 2, 3));
    show("inset", m);
    printf("%d\n", HIShapeInset(m, -5, -1));
    show("outset", m);
    printf("%d\n", HIShapeInset(m, 100, 0));
    show("inset away", m);
    printf("%d\n", HIShapeUnionWithRect(m, &a));
    show("with rect", m);
    printf("%d\n", HIShapeUnionWithRect(m, &z));
    show("with no rect", m);
    printf("%d %d %d %d\n", HIShapeIntersect(A, B, m), HIShapeUnion(A, B, m), HIShapeDifference(A, B, m), HIShapeXor(A, B, m));
    show("result", m);
    printf("%d\n", HIShapeSetEmpty(m));
    show("emptied", m);
    CGRect f2 = {{20.5, 10.4}, {5.5, 5.6}}, f3 = {{-3.5, -2.5}, {5, 5}};
    HIShapeRef F = HIShapeCreateWithRect(&f), F2 = HIShapeCreateWithRect(&f2), F3 = HIShapeCreateWithRect(&f3);
    show("fractions together", HIShapeCreateUnion(F, F2));
    show("fraction with empty", HIShapeCreateUnion(F, E));
    show("fraction with itself", HIShapeCreateIntersection(F, F));
    show("below nought", HIShapeCreateUnion(F3, F));
    show("fraction less nothing", HIShapeCreateDifference(F, E));
    show("negative with a", HIShapeCreateUnion(HIShapeCreateWithRect(&neg), A));
    HIMutableShapeRef r = HIShapeCreateMutableWithRect(&f);
    HIShapeOffset(r, .5, .25);
    show("rect offset", r);
    HIShapeInset(r, .5, 1);
    show("rect inset", r);
    HIShapeInset(r, 50, 0);
    show("rect inset away", r);
    HIShapeUnionWithRect(r, &f);
    show("empty and rect", r);
    HIShapeUnionWithRect(r, &f);
    show("the same rect", r);
    HIShapeSetWithShape(m, U);
    HIShapeOffset(m, 1.7, -1.7);
    show("offset 1.7", m);
    HIShapeInset(m, 1.5, .5);
    show("inset 1.5", m);
    HIShapeSetWithShape(m, X);
    HIShapeInset(m, 2, 2);
    show("xor inset", m);
    HIShapeSetWithShape(m, X);
    HIShapeInset(m, -2, -2);
    show("xor outset", m);
    show("mutable copy", HIShapeCreateMutableCopy(U));
    show("mutable rect", HIShapeCreateMutableWithRect(&a));
    CFTypeRef d = CFCopyTypeIDDescription(HIShapeGetTypeID());
    char t[80] = "";
    CFStringGetCString(d, t, 80, kCFStringEncodingUTF8);
    printf("type %s equal %d %d\n", t, CFEqual(A, HIShapeCreateWithRect(&a)), CFGetTypeID(m) == HIShapeGetTypeID());
    printf("immutable: %d %d\n", HIShapeSetEmpty((HIMutableShapeRef)A), HIShapeOffset((HIMutableShapeRef)A, 1, 1));
    show("a after", A);
    CGColorSpaceRef s = CGColorSpaceCreateDeviceRGB();
    CGContextRef g = CGBitmapContextCreate(NULL, 100, 100, 8, 400, s, 1);
    CGContextAddRect(g, b);
    printf("%d ", HIShapeReplacePathInCGContext(U, g));
    CGRect pb = CGContextGetPathBoundingBox(g);
    printf("%g %g %g %g\n", pb.origin.x, pb.origin.y, pb.size.width, pb.size.height);
    printf("empty path %d", HIShapeReplacePathInCGContext(E, g));
    printf(" %d\n", CGContextIsPathEmpty(g));
}
