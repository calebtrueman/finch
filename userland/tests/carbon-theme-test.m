// SPDX-License-Identifier: MIT OR Apache-2.0
/*
 * HITheme.h and Appearance.h: colours, areas, parts, hits and text are printed as they are; of what is drawn only
 * whether anything is, as the look is the system's own. The text's widths are compared with Core Text's (the fonts
 * differ), and a colour is rounded a little (two roundings on its way to sRGB).
 */
#import <Carbon/Carbon.h>
#import <AppKit/AppKit.h>
#include <dlfcn.h>
/* (exported, though the headers have them for 32 bits only) */
extern OSStatus GetThemeBrushAsColor(ThemeBrush, SInt16, Boolean, RGBColor *),
    GetThemeTextColor(ThemeTextColor, SInt16, Boolean, RGBColor *), GetThemeMenuBarHeight(SInt16 *),
    TruncateThemeText(CFMutableStringRef, ThemeFontID, ThemeDrawState, SInt16, TruncCode, Boolean *);
enum { W = 260, H = 160 };
static uint8_t px[W * H * 4];
static CGContextRef cg;
static CGColorSpaceRef srgb;
static void
clear(BOOL flipped)
{
    if (cg)
        CGContextRelease(cg);
    memset(px, 0, sizeof px);
    cg = CGBitmapContextCreate(px, W, H, 8, W * 4, srgb, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    if (flipped) {
        CGContextTranslateCTM(cg, 0, H);
        CGContextScaleCTM(cg, 1, -1);
    }
}

static const char *
ink(void)
{
    for (int i = 0; i < W * H; i++)
        if (px[4 * i + 3] > 2)
            return "drawn";
    return "nothing";
}

static const char *
R(CGRect r)
{
    static char s[6][80];
    static int n;
    char *o = s[n++ % 6];
    snprintf(o, 80, "%g,%g %gx%g", r.origin.x, r.origin.y, r.size.width, r.size.height);
    return o;
}

static OSStatus
rects(int m, HIShapeRef s, const CGRect *r, void *c)
{
    if (m == kHIShapeEnumerateRect)
        (*(int *)c)++;
    return 0;
}

static const char *
shape(HIShapeRef s)
{
    static char o[120];
    if (!s)
        return "none";
    CGRect b;
    HIShapeGetBounds(s, &b);
    int n = 0;
    HIShapeEnumerate(s, kHIShapeParseFromTop, rects, &n);
    snprintf(o, 120, "%s %s", R(b), HIShapeIsRectangular(s) ? "rect" : "shape");
    CFRelease(s);
    return o;
}

static const char *
color(CGColorRef c)
{
    static char o[160];
    if (!c)
        return "none";
    char *p = o;
    CFStringRef n = CGColorSpaceCopyName(CGColorGetColorSpace(c));
    char b[80] = "?";
    if (n)
        CFStringGetCString(n, b, 80, kCFStringEncodingUTF8);
    p += sprintf(p, "%s", b);
    for (int i = 0; i < (int)CGColorGetNumberOfComponents(c); i++)
        p += sprintf(p, " %.3f", CGColorGetComponents(c)[i]);
    if (CGColorGetPattern(c))
        sprintf(p, " pattern");
    return o;
}

static void
soften(uint8_t *p)
{
    for (int i = 0; i < 4; i++)
        p[i] = (p[i] + 4) >> 3;
}

static void
colours(void)
{
    for (int b = -6; b < 62; b++) {
        CGColorRef c = NULL;
        OSStatus e = HIThemeBrushCreateCGColor(b, &c);
        RGBColor q = {0};
        OSStatus f = GetThemeBrushAsColor(b, 32, true, &q);
        ThemeTextColor t = -99, u = -99;
        OSStatus g = HIThemeGetTextColorForThemeBrush(b, true, &t), h = HIThemeGetTextColorForThemeBrush(b, false, &u);
        clear(NO);
        OSStatus i = HIThemeSetFill(b, NULL, cg, 0);
        CGContextFillRect(cg, CGRectMake(0, 0, W, H));
        uint8_t p[4];
        memcpy(p, px + 4 * (40 * W + 40), 4);
        clear(NO);
        OSStatus j = HIThemeSetStroke(b, NULL, cg, 0);
        CGContextStrokeRectWithWidth(cg, CGRectMake(20, 20, 50, 50), 20);
        uint8_t s[4];
        memcpy(s, px + 4 * ((H - 20) * W + 40), 4);
        soften(p);
        soften(s);
        printf("brush %d: %d %s | %d %04x %04x %04x | text %d %d, %d %d | fill %d %02x%02x%02x%02x stroke %d %02x%02x%02x%02x\n", b, e,
               color(c), f, q.red, q.green, q.blue, g, t, h, u, i, p[0], p[1], p[2], p[3], j, s[0], s[1], s[2], s[3]);
    }
    for (int b = -4; b < 54; b++) {
        RGBColor q = {0};
        OSStatus f = GetThemeTextColor(b, 32, true, &q);
        clear(NO);
        OSStatus i = HIThemeSetTextFill(b, NULL, cg, 0);
        CGContextFillRect(cg, CGRectMake(0, 0, W, H));
        uint8_t *p = px + 4 * (40 * W + 40);
        soften(p);
        printf("text %d: %d %04x %04x %04x | %d %02x%02x%02x%02x\n", b, f, q.red, q.green, q.blue, i, p[0], p[1], p[2], p[3]);
    }
}

static void
buttons(void)
{
    CGRect sizes[] = {{{40, 40}, {120, 24}}, {{40, 40}, {60, 60}}, {{40, 40}, {14, 14}}};
    for (int k = 0; k < 35; k++)
        for (int z = 0; z < 3; z++)
            for (int a = 0; a < 6; a++) {
                static const int ad[] = {0, 1, 4, 16, 32, 1 << 10};
                if (z && a > 0 && a != 5)
                    continue;
                if (z == 2 && (k == kThemePopupButton || k == kThemeListHeaderButton || k == kThemePushButtonTextured))
                    continue; /* (less than their arrows need) */
                if (k == 6 && ad[a] == 4)
                    continue; /* (macOS throws) */
                for (int v = 0; v < (a || z ? 1 : 3); v++) {
                    HIThemeButtonDrawInfo i = {0, kThemeStateActive, k, v, ad[a], {{0, 0}}};
                    CGRect c = {{-1}}, b = {{-1}}, l = {{-1}};
                    HIShapeRef s = NULL;
                    OSStatus e = HIThemeGetButtonContentBounds(&sizes[z], &i, &c), f = HIThemeGetButtonBackgroundBounds(&sizes[z], &i, &b),
                             g = k == kThemeBevelButtonInset ? -1 /* (macOS crashes) */ : HIThemeGetButtonShape(&sizes[z], &i, &s);
                    clear(YES);
                    OSStatus h = HIThemeDrawButton(&sizes[z], &i, cg, 0, &l);
                    printf("button %d size %d adornment %x value %d: %d %s | %d %s | %d %s | %d %s ink %s\n", k, z, ad[a], v, e, R(c), f,
                           R(b), g, shape(s), h, R(l), ink());
                }
            }
}

static void
segments(void)
{
    CGRect r = {{40, 40}, {60, 24}};
    for (int s = 0; s < 4; s++)
        for (int k = 0; k < 2; k++)
            for (int p = 0; p < 4; p++)
                for (int a = 0; a < 2; a++) {
                    HIThemeSegmentDrawInfo i = {1, 1, a, s, k, p, a ? 24 : 0};
                    clear(YES);
                    OSStatus e = HIThemeDrawSegment(&r, &i, cg, 0);
                    printf("segment %d %d %d %d: %d %s\n", s, k, p, a, e, ink());
                }
    CGRect t = {{40, 40}, {70, 23}}, u = {{40, 40}, {23, 70}};
    for (int s = 0; s < 4; s++)
        for (int d = 0; d < 4; d++)
            for (int p = 0; p < 4; p++)
                for (int st = 0; st < 7; st += 3) {
                    HIThemeTabDrawInfo i = {1, st, d, s, 0, 0, p};
                    CGRect *b = d < 2 ? &t : &u, l = {{-1}};
                    HIShapeRef x = NULL, y = NULL;
                    OSStatus e = HIThemeGetTabDrawShape(b, &i, &x), f = HIThemeGetTabShape(b, &i, &y);
                    clear(YES);
                    OSStatus g = HIThemeDrawTab(b, &i, cg, 0, &l);
                    printf("tab size %d direction %d position %d style %d: %d %s", s, d, p, st, e, shape(x));
                    printf(" | %d %s | %d %s ink %s\n", f, shape(y), g, R(l), ink());
                }
    CGRect pane = {{20, 20}, {200, 120}};
    for (int s = 0; s < 4; s++)
        for (int d = 0; d < 4; d++) {
            HIShapeRef x = NULL, y = NULL;
            OSStatus e = HIThemeGetTabPaneDrawShape(&pane, d, s, &x), f = HIThemeGetTabPaneContentShape(&pane, d, s, &y);
            HIThemeTabPaneDrawInfo i = {1, 1, d, s, 0, 0};
            clear(YES);
            OSStatus g = HIThemeDrawTabPane(&pane, &i, cg, 0);
            printf("pane size %d direction %d: %d %s", s, d, e, shape(x));
            printf(" | %d %s | %d ink %s\n", f, shape(y), g, ink());
        }
}

static void
tracks(void)
{
    for (int k = 0; k < 13; k++)
        for (int horizontal = 0; horizontal < 2; horizontal++)
            for (int c = 0; c < 6; c++) {
                HIThemeTrackDrawInfo t = {0,
                                          k,
                                          horizontal ? CGRectMake(20, 40, 200, 22) : CGRectMake(40, 20, 22, 130),
                                          0,
                                          100,
                                          c == 1 ? 100 : 30,
                                          0,
                                          kThemeTrackShowThumb | (horizontal ? kThemeTrackHorizontal : 0)};
                BOOL bar = k == 0 || k == 1 || k == 9, slider = k == 2 || k == 6 || k == 10;
                if (bar)
                    t.trackInfo.scrollbar.viewsize = 40;
                if (c == 2) {
                    if (slider)
                        t.trackInfo.slider.thumbDir = kThemeThumbDownward;
                    else
                        t.attributes |= kThemeTrackNoScrollBarArrows;
                }
                if (c == 3)
                    t.attributes |= kThemeTrackRightToLeft;
                if (c == 4)
                    t.enableState = kThemeTrackNothingToScroll;
                if (c == 5) {
                    if (slider)
                        t.trackInfo.slider.thumbDir = kThemeThumbUpward;
                    else
                        t.max = 100000, t.value = 5000;
                }
                CGRect b = {{-1}}, d = {{-1}};
                HIShapeRef s = NULL;
                OSStatus e = HIThemeGetTrackBounds(&t, &b), f = HIThemeGetTrackDragRect(&t, &d), g = HIThemeGetTrackThumbShape(&t, &s);
                printf("track %d %s case %d: %d %s | drag %d %s | thumb %d %s\n", k, horizontal ? "across" : "down", c, e, R(b), f, R(d), g,
                       shape(s));
                UInt32 n = 0;
                ControlPartCode parts[20] = {0};
                OSStatus h = HIThemeGetTrackParts(&t, &n, 20, parts);
                printf("  parts %d:", h);
                for (int i = 0; i < (int)n && i < 20; i++)
                    printf(" %d", parts[i]);
                for (int p = 0; p < 256; p++) {
                    CGRect q = {{-1}};
                    OSStatus x = HIThemeGetTrackPartBounds(&t, p, &q);
                    if (!x)
                        printf(" | %d %s", p, R(q));
                }
                printf("\n  hits:");
                ControlPartCode last = -5;
                for (int i = -2; i < (horizontal ? 204 : 134); i++) {
                    CGPoint pt = horizontal ? CGPointMake(20 + i, 51) : CGPointMake(51, 20 + i);
                    ControlPartCode hit = 0;
                    if (!HIThemeHitTestTrack(&t, &pt, &hit))
                        hit = -1;
                    if (hit != last)
                        printf(" %d:%d", i, hit);
                    last = hit;
                }
                printf("\n  positions:");
                for (int i = -40; i <= 160; i += 40) {
                    CGPoint o = {i, i};
                    CGFloat rel = -9;
                    SInt32 v = -9;
                    OSStatus x = HIThemeGetTrackThumbPositionFromOffset(&t, &o, &rel);
                    OSStatus y = HIThemeGetTrackLiveValue(&t, rel, &v);
                    CGRect tb = {{40 + i, 40 + i}, {15, 15}};
                    CGFloat r2 = -9;
                    OSStatus z = HIThemeGetTrackThumbPositionFromBounds(&t, &tb, &r2);
                    printf(" %d %.4g %d %d %d %.4g", x, rel, y, v, z, r2);
                }
                clear(YES);
                OSStatus dr = HIThemeDrawTrack(&t, NULL, cg, 0);
                printf("\n  drawn %d %s", dr, ink());
                clear(YES);
                dr = HIThemeDrawTrackTickMarks(&t, 5, cg, 0);
                printf(" ticks %d %s\n", dr, ink());
            }
    for (int hz = 0; hz < 2; hz++)
        for (int s = 0; s < 3; s++) {
            CGRect b = hz ? CGRectMake(20, 40, 200, 15) : CGRectMake(40, 20, 15, 130), o = {{-1}};
            HIScrollBarTrackInfo i = {0, s, 0, 40};
            OSStatus e = HIThemeGetScrollBarTrackRect(&b, &i, hz, &o);
            printf("bar track %d %d: %d %s hits", hz, s, e, R(o));
            int last = -5;
            for (int k = -2; k < (hz ? 204 : 134); k++) {
                CGPoint p = hz ? CGPointMake(20 + k, 45) : CGPointMake(45, 20 + k);
                CGRect t2 = {{-1}};
                ControlPartCode c = 0;
                Boolean y = HIThemeHitTestScrollBarArrows(&b, &i, hz, &p, &t2, &c);
                int now = y ? c : -1;
                if (now != last)
                    printf(" %d:%d (%s)", k, now, R(t2));
                last = now;
            }
            printf("\n");
        }
}

static void
windows(void)
{
    CGRect c = {{40, 60}, {180, 60}};
    for (int t = 0; t < 12; t++)
        for (int a = 0; a < 3; a++) {
            HIThemeWindowDrawInfo i = {0, 1, t, a == 0 ? 0 : a == 1 ? 0xF9 : 0xAF9, 16, 60};
            CGRect l = {{-1}};
            clear(YES);
            OSStatus e = HIThemeDrawWindowFrame(&c, &i, cg, 0, &l);
            BOOL untold = t == 1 || (t >= 5 && t <= 7) || ((t == 3 || t == 10) && !(i.attributes & 0x80)); /* (left as it was, or worse) */
            printf("window %d attributes %x: %d %s ink %s\n ", t, i.attributes, e, untold ? "-" : R(l), ink());
            static const int rg[] = {0, 1, 2, 3, 4, 5, 6, 7, 8, 32, 33, 34, 40, 41};
            for (int r = 0; r < 14; r++) {
                HIShapeRef s = NULL;
                OSStatus x = HIThemeGetWindowShape(&c, &i, rg[r], &s);
                printf(" | %d: %d %s", rg[r], x, shape(s));
            }
            printf("\n  hits");
            int last = -5;
            for (int y = 10; y < 160; y += 3)
                for (int x = 10; x < 250; x += 3) {
                    WindowRegionCode w = 0;
                    CGPoint p = {x, y};
                    Boolean h = HIThemeGetWindowRegionHit(&c, &i, &p, &w);
                    int now = h ? w : -1;
                    if (now != last)
                        printf(" %d,%d:%d", x, y, now);
                    last = now;
                }
            printf("\n  widgets");
            for (int w = 0; w < 8; w++) {
                HIThemeWindowWidgetDrawInfo d = {0, 1, w, 1, t, i.attributes, 16, 60};
                clear(YES);
                OSStatus x = HIThemeDrawTitleBarWidget(&c, &d, cg, 0);
                printf(" %d: %d %s", w, x, ink());
            }
            printf("\n");
        }
    for (int k = 0; k < 2; k++)
        for (int s = 0; s < 2; s++)
            for (int d = 0; d < 16; d++) {
                HIThemeGrowBoxDrawInfo i = {0, 1, k, d, s};
                CGPoint o = {50, 50};
                CGRect b = {{-1}};
                OSStatus e = HIThemeGetGrowBoxBounds(&o, &i, &b);
                clear(YES);
                OSStatus f = HIThemeDrawGrowBox(&o, &i, cg, 0);
                printf("grow %d %d %d: %d %s | %d %s\n", k, s, d, e, R(b), f, ink());
            }
}

static void
rest(void)
{
    CGRect r = {{40, 40}, {100, 40}};
    OSStatus e;
#define D(name, call)                                                                                                                      \
    clear(YES);                                                                                                                            \
    e = call;                                                                                                                              \
    printf("%s: %d %s\n", name, e, ink());
    HIThemeFrameDrawInfo f = {0, 0, 1, 0};
    for (int k = 0; k < 2; k++)
        for (int q = 0; q < 2; q++) {
            f.kind = k, f.isFocused = q;
            char n[40];
            sprintf(n, "frame %d focus %d", k, q);
            D(n, HIThemeDrawFrame(&r, &f, cg, 0));
        }
    CGRect rr = {{40, 40}, {100, 22}};
    for (int k = 1000; k < 1003; k++) {
        f.kind = k;
        f.isFocused = 0;
        D("round frame", HIThemeDrawFrame(&rr, &f, cg, 0));
    }
    for (int k = 0; k < 6; k++) {
        HIThemeGroupBoxDrawInfo i = {0, 1, k};
        D("group box", HIThemeDrawGroupBox(&r, &i, cg, 0));
    }
    HIThemeButtonDrawInfo b = {0, 1, 0, 0, 0};
    D("well", HIThemeDrawGenericWell(&r, &b, cg, 0));
    b.adornment = 1;
    D("well filled", HIThemeDrawGenericWell(&r, &b, cg, 0));
    HIThemeSplitterDrawInfo sp = {0, 1, 0};
    D("splitter", HIThemeDrawPaneSplitter(&r, &sp, cg, 0));
    CGRect tall = {{40, 40}, {8, 80}};
    D("splitter tall", HIThemeDrawPaneSplitter(&tall, &sp, cg, 0));
    HIThemeGrabberDrawInfo gr = {0, 1};
    D("grabber", HIThemeDrawGrabber(&r, &gr, cg, 0));
    HIThemePlacardDrawInfo pl = {0, 1};
    D("placard", HIThemeDrawPlacard(&r, &pl, cg, 0));
    for (int k = 0; k < 3; k++) {
        HIThemeHeaderDrawInfo h = {0, 1, k};
        D("header", HIThemeDrawHeader(&r, &h, cg, 0));
    }
    D("focus rect", HIThemeDrawFocusRect(&r, true, cg, 0));
    D("focus rect off", HIThemeDrawFocusRect(&r, false, cg, 0));
    clear(YES);
    for (int k = 0; k < 3; k++) {
        clear(YES);
        OSStatus a = HIThemeBeginFocus(cg, k, NULL);
        CGContextFillRect(cg, r);
        OSStatus c = HIThemeEndFocus(cg);
        printf("focus %d: %d %d %s\n", k, a, c, ink());
    }
    HIThemeSeparatorDrawInfo se = {0, 1};
    D("separator", HIThemeDrawSeparator(&r, &se, cg, 0));
    D("separator tall", HIThemeDrawSeparator(&tall, &se, cg, 0));
    for (int k = 0; k < 8; k++) {
        HIThemeBackgroundDrawInfo i = {0, 1, k};
        D("background", HIThemeDrawBackground(&r, &i, cg, 0));
        clear(YES);
        e = HIThemeApplyBackground(&r, &i, cg, 0);
        CGContextFillRect(cg, r);
        printf("  applied %d %s %02x%02x%02x%02x\n", e, ink(), px[4 * (60 * W + 60)], px[4 * (60 * W + 60) + 1], px[4 * (60 * W + 60) + 2],
               px[4 * (60 * W + 60) + 3]);
    }
    for (int k = 0; k < 4; k++)
        for (int o = 0; o < 5; o++) {
            HIThemePopupArrowDrawInfo i = {0, 1, o, k};
            char n[40];
            sprintf(n, "arrow %d %d", k, o);
            D(n, HIThemeDrawPopupArrow(&r, &i, cg, 0));
        }
    HIThemeChasingArrowsDrawInfo ch = {0, 1, 3};
    D("chasing", HIThemeDrawChasingArrows(&r, &ch, cg, 0));
    CGRect sq = {{40, 40}, {16, 16}};
    D("chasing 16", HIThemeDrawChasingArrows(&sq, &ch, cg, 0));
    HIThemeTickMarkDrawInfo tm = {0, 1};
    D("tick", HIThemeDrawTickMark(&r, &tm, cg, 0));
    CGRect tk = {{40, 40}, {3, 8}};
    D("tick 3x8", HIThemeDrawTickMark(&tk, &tm, cg, 0));
    HIThemeScrollBarDelimitersDrawInfo sd = {0, 1, 0, 0};
    D("delimiters", HIThemeDrawScrollBarDelimiters(&r, &sd, cg, 0));
    CGRect menu = {{20, 20}, {160, 100}}, item = {{20, 40}, {160, 18}}, l;
    for (int k = 0; k < 4; k++) {
        HIThemeMenuDrawInfo i = {0, k == 3 ? 0x100 : k};
        HIShapeRef s = NULL;
        e = HIThemeGetMenuBackgroundShape(&menu, &i, &s);
        printf("menu %d: %d %s ", k, e, shape(s));
        D("drawn", HIThemeDrawMenuBackground(&menu, &i, cg, 0));
    }
    for (int st = 0; st < 4; st++)
        for (int k = 0; k < 15; k++) {
            static const int ty[] = {0, 1, 2, 3, 4, 0x100, 0x200, 0x400, 0x800, 0x8000, 0x4000, 0x2000, 0x8001, 0x2001, 0xA000};
            HIThemeMenuItemDrawInfo i = {0, ty[k], st};
            l = CGRectMake(-1, 0, 0, 0);
            char n[40];
            sprintf(n, "item %d %x", st, ty[k]);
            clear(YES);
            e = HIThemeDrawMenuItem(&menu, &item, &i, cg, 0, &l);
            printf("%s: %d %s %s\n", n, e, ink(), R(l));
        }
    HIThemeMenuItemDrawInfo mi = {0, 0, 0};
    CGRect si = {{20, 40}, {160, 11}};
    D("menu separator", HIThemeDrawMenuSeparator(&menu, &si, &mi, cg, 0));
    CGRect bar = {{0, 10}, {260, 22}}, title = {{40, 10}, {60, 22}};
    for (int st = 0; st < 3; st++) {
        HIThemeMenuBarDrawInfo i = {0, st, 0};
        D("menu bar", HIThemeDrawMenuBarBackground(&bar, &i, cg, 0));
    }
    for (int st = 0; st < 4; st++)
        for (int q = 0; q < 2; q++) {
            HIThemeMenuTitleDrawInfo i = {0, st, q, 10};
            l = CGRectMake(-1, 0, 0, 0);
            clear(YES);
            e = HIThemeDrawMenuTitle(&bar, &title, &i, cg, 0, &l);
            printf("menu title %d %d: %d %s %s\n", st, q, e, ink(), R(l));
        }
    SInt16 h = -1;
    e = GetThemeMenuBarHeight(&h);
    printf("menu bar height %d %d\n", e, h);
    for (int k = 0; k < 8; k++) {
        static const int fo[] = {0, 1, 2, 3, 4, 100, 109, 200};
        for (int st = 0; st < 2; st++) {
            Rect ou;
            memset(&ou, 0xff, sizeof ou);
            e = ((OSStatus (*)(ThemeFontID, ThemeDrawState, Rect *))dlsym(RTLD_DEFAULT, "GetThemeTextShadowOutset"))(fo[k], st, &ou);
            printf("shadow outset %d %d: %d %d %d %d %d\n", fo[k], st, e, ou.top, ou.left, ou.bottom, ou.right);
        }
    }
}

static double
set_width(CFStringRef s, CTFontRef f)
{
    CFAttributedStringRef a =
        CFAttributedStringCreate(NULL, s, (__bridge CFDictionaryRef) @{(__bridge id)kCTFontAttributeName : (__bridge id)f});
    CTLineRef l = CTLineCreateWithAttributedString(a);
    double w = CTLineGetTypographicBounds(l, NULL, NULL, NULL);
    CFRelease(l);
    CFRelease(a);
    return w;
}

static void
texts(void)
{
    for (int k = 0; k < 14; k++)
        printf("font %d type %d\n", k, HIThemeGetUIFontType(k));
    for (int k = 98; k < 112; k++)
        printf("font %d type %d\n", k, HIThemeGetUIFontType(k));
    printf("font 200 type %d 201 %d\n", HIThemeGetUIFontType(200), HIThemeGetUIFontType(201));
    CFStringRef s = CFSTR("The quick brown fox jumps over the lazy dog and runs away");
    for (int v = 0; v < 2; v++)
        for (int fn = 0; fn < 23; fn++)
            for (int w = 0; w < 3; w++)
                for (int tr = 0; tr < (w == 1 ? 4 : 1); tr++)
                    for (int ml = 0; ml < (w == 1 ? 3 : 1); ml++) {
                        int id = fn < 9 ? fn : fn < 19 ? 91 + fn : fn == 19 ? 200 : 201;
                        if (fn > 20)
                            id = 300;
                        if (v == 0 && tr > 1)
                            continue;
                        HIThemeTextInfo i = {v,
                                             1,
                                             id,
                                             0,
                                             0,
                                             0,
                                             tr,
                                             ml,
                                             7,
                                             0,
                                             id == 201 ? (__bridge CTFontRef)[NSFont fontWithName:@"Helvetica" size:18] : NULL};
                        CGFloat a = -1, b = -1, c = -1;
                        OSStatus e = HIThemeGetTextDimensions(s, w == 0 ? 0 : w == 1 ? 120 : 1000, &i, &a, &b, &c);
                        printf("dimensions v%d font %d width %d truncation %d lines %d: %d %.4g %.4g %d", v, id, w, tr, ml, e, b, c,
                               i.truncationHappened);
                        if (id == 201)
                            printf(", %.4g wide", a); /* (Helvetica is the same in both) */
                        else if (e == noErr && w == 0) {
                            CTFontRef f = CTFontCreateUIFontForLanguage(HIThemeGetUIFontType(id), 0, NULL);
                            printf(", %s", fabs(a - set_width(s, f)) <= 1 ? "as set" : "not as set");
                            CFRelease(f);
                        }
                        printf("\n");
                    }
    static const char *names[] = {"Helvetica", "Times New Roman", "Arial", "Menlo", "Courier New"};
    for (int k = 0; k < 5; k++)
        for (int size = 9; size < 40; size += 10) {
            CTFontRef f = CTFontCreateWithName((__bridge CFStringRef) @(names[k]), size, NULL);
            CGFloat a = -1, b = -1, c = -1;
            HIThemeTextInfo i = {1, 1, kThemeSpecifiedFont, 0, 0, 0, 0, 0, 7, 0, f};
            OSStatus e = HIThemeGetTextDimensions(CFSTR("Hxg"), 0, &i, &a, &b, &c);
            printf("%s %d: %d %.4g %.4g %.4g\n", names[k], size, e, a, b, c);
            CFRelease(f);
        }
    CGRect r = {{30, 30}, {180, 80}};
    for (int hf = 0; hf < 4; hf++)
        for (int vf = 0; vf < 4; vf++)
            for (int o = 0; o < 4; o++) {
                static const int op[] = {0, 2, 4, 1 << 18};
                if (o && (hf || vf))
                    continue;
                HIThemeTextInfo i = {1, 1, 0, hf, vf, op[o], 0, 0, 7};
                clear(YES);
                OSStatus e = HIThemeDrawTextBox(CFSTR("Hxxg"), &r, &i, cg, 0);
                printf("text box %d %d %x: %d %s\n", hf, vf, op[o], e, ink());
            }
    for (int inv = 0; inv < 2; inv++) {
        HIThemeTextInfo i = {1, 1, 0, 0, 0, 0, 0, 0, 7};
        clear(!inv);
        OSStatus e = HIThemeDrawTextBox(CFSTR("Hxxg"), &r, &i, cg, inv);
        printf("text box orientation %d: %d %s\n", inv, e, ink());
    }
    for (int tw = 0; tw < 4; tw++)
        for (int w = 0; w < 200; w += 45) {
            CFMutableStringRef m = CFStringCreateMutableCopy(NULL, 0, s);
            Boolean t = 7;
            OSStatus e = TruncateThemeText(m, 0, 1, w, tw == 0 ? 0 : tw == 1 ? 0x4000 : tw == 2 ? 1 : 0x4001, &t);
            CTFontRef f = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, 0, NULL);
            NSString *left = (__bridge NSString *)m;
            printf("truncate %d %d: %d %d, %s, ellipsis %s\n", tw, w, e, t, set_width(m, f) <= w + 1 ? "fits" : "doesn't fit",
                   [left hasSuffix:@"\u2026"]        ? "last"
                   : [left containsString:@"\u2026"] ? "inside"
                                                     : "none");
            CFRelease(f);
        }
}

static void
versions(void)
{ /* (nothing that is NULL: macOS doesn't look) */
    CGRect r = {{40, 40}, {100, 40}}, o;
    HIShapeRef s = NULL;
    clear(YES);
    HIThemeButtonDrawInfo b = {5, 1, 0};
    printf("version 5: %d %d %d\n", HIThemeDrawButton(&r, &b, cg, 0, &o), HIThemeGetButtonContentBounds(&r, &b, &o),
           HIThemeGetButtonShape(&r, &b, &s));
    b.version = 0;
    printf("orientation 5: %d\n", HIThemeDrawButton(&r, &b, cg, 5, &o));
}

int
main(int c, char **v)
{
    @autoreleasepool {
        setvbuf(stdout, 0, _IOLBF, 0);
        Dl_info i;
        dladdr((void *)HIThemeDrawButton, &i);
        fprintf(stderr, "HIToolbox: %s\n", i.dli_fname);
        srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        void (*all[])(void) = {colours, buttons, segments, tracks, windows, rest, texts, versions};
        static const char *n[] = {"colours", "buttons", "segments", "tracks", "windows", "rest", "texts", "versions"};
        for (int k = 0; k < 8; k++)
            if (c < 2 || !strcmp(v[1], n[k]))
                all[k]();
    }
}
