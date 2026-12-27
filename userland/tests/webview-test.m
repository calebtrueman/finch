/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * WebKit's own WebView (WebKitLegacy, in this process) loads pages kept in this file, off screen: an HTML string
 * with CSS, Latin and Hebrew text, script, images, a canvas, SVG and form controls, then a file URL. The text, the
 * layout and what script sees are printed; the picture is kept by the run on Apple's frameworks in the temporary
 * folder, and compared by the run on Finch's.
 *
 * The page's fonts come from Finch's font folder on both systems (@font-face), so the text is laid out from the
 * same outlines. Nothing is loaded from a network and nothing is shown. FINCH_WEBVIEW_PNG=folder keeps the pictures.
 */
#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>
#include <dlfcn.h>
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

#define WIDTH 640
#define HEIGHT 720

static BOOL onApple;
static NSString *folder;

@interface WebView (Private)
- (void)_setCustomBackingScaleFactor:(CGFloat)scale;
@end

@interface Delegate : NSObject <WebFrameLoadDelegate, WebUIDelegate> {
@public
    int done;
}
@end

@implementation Delegate
- (void)webView:(WebView *)s didFinishLoadForFrame:(WebFrame *)f
{
    if (f == s.mainFrame)
        done = 1;
}
- (void)webView:(WebView *)s didFailLoadWithError:(NSError *)e forFrame:(WebFrame *)f
{
    printf("failed: %s %ld\n", e.domain.UTF8String, (long)e.code);
    done = 2;
}
- (void)webView:(WebView *)s didFailProvisionalLoadWithError:(NSError *)e forFrame:(WebFrame *)f
{
    printf("failed before it began: %s %ld\n", e.domain.UTF8String, (long)e.code);
    done = 2;
}
- (void)webView:(WebView *)s runJavaScriptAlertPanelWithMessage:(NSString *)m initiatedByFrame:(WebFrame *)f
{
    printf("alert \"%s\"\n", m.UTF8String);
}
@end

static void
spin(NSTimeInterval most, int *until)
{
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:most];
    while (!(until && *until) && end.timeIntervalSinceNow > 0)
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
}

static const char *
script(WebView *v, NSString *s)
{
    return [v stringByEvaluatingJavaScriptFromString:s].UTF8String ?: "(nil)";
}

/* Every named element's box, and its text's. */
static void
boxes(WebView *v)
{
    printf("%s\n", script(v, @"[...document.querySelectorAll('[id]')].filter(e => !(e instanceof SVGElement)).map(e => {"
                             "let f = r => [r.x, r.y, r.width, r.height].map(n => +n.toFixed(2)).join(' ');"
                             "let g = document.createRange(); g.selectNodeContents(e);"
                             "let t = [...g.getClientRects()].map(f);"
                             "return e.id + ': ' + f(e.getBoundingClientRect()) + (t.length ? ' | ' + t.join(', ') : ''); }).join('\\n')"));
}

static NSBitmapImageRep *
picture(WebView *v)
{
    [v layoutSubtreeIfNeeded];
    NSRect b = v.bounds;
    NSBitmapImageRep *r = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)b.size.width
                                                                 pixelsHigh:(NSInteger)b.size.height bitsPerSample:8 samplesPerPixel:4
                                                                   hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace
                                                                bytesPerRow:(NSInteger)b.size.width * 4 bitsPerPixel:32];
    [v cacheDisplayInRect:b toBitmapImageRep:r];
    return r;
}

struct region {
    const char *what;
    int x, y, w, h;
    double mean;
    int far;
};

/* Apple's run keeps the picture; Finch's says how far its own is from it. A region is x, y, width, height, the most
   that a channel may differ on average (in 255ths) and the most pixels, in a thousand, that may differ by over 48. */
static void
compare(WebView *v, NSString *name, const struct region *regions, int count)
{
    NSBitmapImageRep *r = picture(v);
    const char *keep = getenv("FINCH_WEBVIEW_PNG");
    if (keep)
        [[r representationUsingType:NSBitmapImageFileTypePNG properties:@{}]
            writeToFile:[NSString stringWithFormat:@"%s/%@-%s.png", keep, name, onApple ? "apple" : "finch"] atomically:YES];
    NSUInteger stride = (NSUInteger)r.bytesPerRow, size = stride * (NSUInteger)r.pixelsHigh;
    NSString *file = [NSTemporaryDirectory() stringByAppendingFormat:@"finch-webview-test-%@.rgba", name];
    if (onApple)
        [[NSData dataWithBytes:r.bitmapData length:size] writeToFile:file atomically:YES];
    NSData *reference = [NSData dataWithContentsOfFile:file];
    if (reference.length != size) {
        fprintf(stderr, "%s: no picture of Apple's to compare with\n", name.UTF8String);
        reference = nil;
    }
    const unsigned char *a = r.bitmapData, *b = reference.bytes;
    for (int i = 0; i < count; i++) {
        double sum = 0;
        long far = 0, n = 0, ink = 0;
        for (int y = regions[i].y; y < regions[i].y + regions[i].h; y++)
            for (int x = regions[i].x; x < regions[i].x + regions[i].w; x++, n++) {
                const unsigned char *p = a + (NSUInteger)y * stride + x * 4, *corner = a + (NSUInteger)regions[i].y * stride + regions[i].x * 4;
                int most = 0;
                for (int c = 0; c < 3; c++) {
                    int d = b ? abs(p[c] - b[p - a + c]) : 0;
                    sum += d;
                    if (d > most)
                        most = d;
                }
                far += most > 48;
                ink += memcmp(p, corner, 3) != 0;
            }
        double mean = sum / (double)(n * 3);
        long thousandths = far * 1000 / n;
        BOOL close = mean <= regions[i].mean && thousandths <= regions[i].far;
        if (!onApple)
            fprintf(stderr, "%s, %s: mean %.2f, %ld in 1000 far\n", name.UTF8String, regions[i].what, mean, thousandths);
        printf("%s: %s, %s\n", regions[i].what, ink ? "drawn" : "blank", close ? "as Apple's" : "unlike Apple's");
    }
}

static WebView *
make_view(Delegate *d, NSRect frame)
{
    WebView *v = [[NSClassFromString(@"WebView") alloc] initWithFrame:frame frameName:nil groupName:nil];
    WebPreferences *p = [[NSClassFromString(@"WebPreferences") alloc] initWithIdentifier:@"finch-webview-test"];
    p.autosaves = NO;
    p.privateBrowsingEnabled = YES;
    p.usesPageCache = NO;
    p.cacheModel = WebCacheModelDocumentViewer;
    v.preferences = p;
    v.shouldUpdateWhileOffscreen = YES;
    v.frameLoadDelegate = d;
    v.UIDelegate = d;
    [v _setCustomBackingScaleFactor:1]; /* whatever this Mac's display has */
    return v;
}

static NSString *
page(void)
{
    /* a picture of four coloured quarters, 40 by 40, made here */
    NSBitmapImageRep *r = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:40 pixelsHigh:40 bitsPerSample:8
                                                            samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace
                                                                bytesPerRow:160 bitsPerPixel:32];
    static const unsigned char colours[4][4] = {{230, 60, 60, 255}, {60, 180, 75, 255}, {60, 90, 220, 255}, {250, 200, 40, 255}};
    for (int y = 0; y < 40; y++)
        for (int x = 0; x < 40; x++)
            memcpy(r.bitmapData + y * 160 + x * 4, colours[(y >= 20) * 2 + (x >= 20)], 4);
    NSData *png = [r representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    [png writeToFile:[folder stringByAppendingPathComponent:@"quarters.png"] atomically:YES];
    NSString *fonts = [NSURL fileURLWithPath:@"build/root/System/Library/Fonts"].absoluteString;
    if (![[NSFileManager defaultManager] fileExistsAtPath:@"build/root/System/Library/Fonts"])
        fonts = @"file:///System/Library/Fonts/";
    else if (![fonts hasSuffix:@"/"])
        fonts = [fonts stringByAppendingString:@"/"];
    NSString *html = @
        "<!DOCTYPE html><html><head><meta charset=utf-8><title>A page of Finch\u2019s</title><style>"
        "@font-face { font-family: Page; src: url(FONTS/LiberationSans-Regular.ttf); }"
        "@font-face { font-family: Page; font-weight: bold; src: url(FONTS/LiberationSans-Bold.ttf); }"
        "@font-face { font-family: PageSerif; src: url(FONTS/LiberationSerif-Regular.ttf); }"
        "body { margin: 12px; font: 16px/1.4 Page; background: #fbfbf6; color: #222; }"
        "h1 { font-size: 28px; margin: 0 0 8px; letter-spacing: 1px; }"
        "p { margin: 8px 0; } a { color: #0645ad; }"
        ".serif { font-family: PageSerif; font-size: 18px; text-align: justify; width: 300px; }"
        ".row { display: flex; gap: 10px; align-items: center; }"
        ".box { width: 60px; height: 40px; }"
        "#grid { display: grid; grid-template-columns: 1fr 2fr 80px; gap: 6px; width: 400px; } #grid div { background: #dde; padding: 4px; }"
        "input, button, select, textarea { font: 13px Page; }"
        "table { border-collapse: collapse; } td { border: 1px solid #888; padding: 3px 8px; }"
        "</style></head><body>"
        "<h1 id=h>Hello, <b>Finch</b></h1>"
        "<p id=latin>Quick <b>brown</b> <i>foxes</i> fly over 12 \u201clazy\u201d dogs \u2014 na\u00efve caf\u00e9, <a id=link href='#there'>a link</a>.</p>"
        "<p id=hebrew dir=rtl lang=he>\u05e9\u05dc\u05d5\u05dd \u05e2\u05d5\u05dc\u05dd, 25 \u05e6\u05d9\u05e4\u05d5\u05e8\u05d9\u05dd (Finch) \u05e2\u05e4\u05d5 \u05de\u05e2\u05dc.</p>"
        "<p id=mixed>Before \u05d0\u05d1\u05d2 \u05d3\u05d4 after, 3 \u05d5 4.</p>"
        "<p id=serif class=serif>A paragraph that is set in a serif, wide enough to wrap over several lines and justified between them.</p>"
        "<div id=boxes class=row>"
        "<div id=red class=box style='background: #c33'></div>"
        "<div id=gradient class=box style='background: linear-gradient(90deg, #036, #9cf)'></div>"
        "<div id=round class=box style='background: #393; border-radius: 12px'></div>"
        "<div id=border class=box style='box-sizing: border-box; border: 5px dashed #939'></div>"
        "<div id=shadow class=box style='background: white; box-shadow: 3px 4px 6px rgba(0,0,0,.5)'></div>"
        "<div id=turned class=box style='background: #e80; transform: rotate(20deg); opacity: .6'></div>"
        "<img id=image src='IMAGE'><img id=scaled src='quarters.png' width=60 height=30>"
        "</div>"
        "<div class=row style='margin-top: 14px'><canvas id=canvas width=90 height=50></canvas>"
        "<svg width=90 height=50><circle cx=25 cy=25 r=20 fill='#47c' stroke='#000' stroke-width=3 /><path d='M50 45 L70 5 L88 45 Z' fill='#c74'/></svg>"
        "<table id=table><tr><td id=c1>one</td><td id=c2>two</td></tr><tr><td id=c3>three</td><td id=c4>4</td></tr></table>"
        "<ul id=list style='margin: 0'><li id=item>first</li><li>second</li></ul></div>"
        "<div id=grid style='margin-top: 10px'><div id=g1>a</div><div id=g2>b, longer</div><div id=g3>c</div></div>"
        "<p id=made></p>"
        "<form id=form style='margin-top: 6px'><input id=text value='typed text'> <input id=check type=checkbox checked> "
        "<input id=radio type=radio checked> <button id=button type=button>Press</button> "
        "<select id=select><option>First<option>Second</select><br><textarea id=area rows=2 cols=20>some lines</textarea> "
        "<progress id=progress value=.4></progress> <input id=range type=range></form>"
        "<div id=effects class=row style='position: absolute; left: 12px; top: 520px'>"
        "<div id=blurred class=box style='background: #38c; filter: blur(3px)'></div>"
        "<div id=hue class=box style='background: #38c; filter: hue-rotate(90deg) drop-shadow(3px 3px 2px #000)'></div>"
        "<div id=conic class=box style='background: conic-gradient(red, yellow, green, blue, red)'></div>"
        "<div id=clipped class=box style='background: #38c; clip-path: circle(18px)'></div>"
        "<div id=masked class=box style='background: linear-gradient(red, blue); -webkit-mask: linear-gradient(#000, transparent)'></div>"
        "<iframe id=frame width=90 height=40 srcdoc=\"<body style='margin: 4px; background: #efe'><div style='width: 50px; height: 20px; background: #264'>\"></iframe></div>"
        "<div id=there></div>"
        "<script>"
        "let c = document.getElementById('canvas').getContext('2d'); c.fillStyle = '#ffd'; c.fillRect(0, 0, 90, 50);"
        "c.strokeStyle = '#00c'; c.lineWidth = 4; c.beginPath(); c.moveTo(5, 45); c.bezierCurveTo(30, -20, 60, 80, 85, 5); c.stroke();"
        "let words = ['made', 'by', 'script']; document.getElementById('made').textContent = words.map((w, i) => i + w).join(' ') + ' ' + /(\\d+)/.exec('in 2026')[1];"
        "</script></body></html>";
    html = [html stringByReplacingOccurrencesOfString:@"FONTS/" withString:fonts];
    return [html stringByReplacingOccurrencesOfString:@"IMAGE" withString:[@"data:image/png;base64," stringByAppendingString:[png base64EncodedStringWithOptions:0]]];
}

static void
show(WebView *v)
{
    printf("text:\n%s\n", script(v, @"document.body.innerText"));
    boxes(v);
    printf("fonts %s\n", script(v, @"[...document.fonts].map(f => f.family + ' ' + f.weight + ' ' + f.status).join(', ')"));
    printf("styles %s\n", script(v, @"['h', 'link', 'red', 'button'].map(i => { let s = getComputedStyle(document.getElementById(i));"
                                     "return i + ' ' + s.color + ' ' + s.display + ' ' + s.fontSize; }).join(', ')"));
    printf("images %s\n", script(v, @"[...document.images].map(i => i.naturalWidth + 'x' + i.naturalHeight + ' ' + i.complete).join(', ')"));
    printf("canvas %s\n", script(v, @"c.getImageData(2, 2, 1, 1).data.join(' ')"));
}

/* To the view under the point: Apple's windows pass no mouse events on until they are on screen. */
static void
mouse(NSWindow *w, NSEventType type, NSPoint p)
{
    static NSInteger number;
    NSEvent *e = [NSEvent mouseEventWithType:type location:p modifierFlags:0 timestamp:[NSProcessInfo processInfo].systemUptime
                                windowNumber:w.windowNumber context:nil eventNumber:++number clickCount:1 pressure:type == NSEventTypeLeftMouseDown];
    NSView *under = [w.contentView hitTest:[w.contentView.superview convertPoint:p fromView:nil]];
    if (type == NSEventTypeLeftMouseDown) {
        if (under.acceptsFirstResponder)
            [w makeFirstResponder:under];
        [under mouseDown:e];
    } else {
        [under mouseUp:e];
    }
}

/* The middle of an element, in the window. */
static NSPoint
middle(WebView *v, NSString *element)
{
    NSArray *a = [@(script(v, [NSString stringWithFormat:@"{ let r = document.getElementById('%@').getBoundingClientRect(); (r.x + r.width / 2) + ' ' + (r.y + r.height / 2) }",
                                                         element])) componentsSeparatedByString:@" "];
    return [v convertPoint:NSMakePoint([a[0] doubleValue], v.isFlipped ? [a[1] doubleValue] : NSHeight(v.bounds) - [a[1] doubleValue]) toView:nil];
}

static void
click(WebView *v, NSString *element)
{
    NSPoint p = middle(v, element);
    /* (the button comes up before the page can ask for the next event, should it track the mouse) */
    mouse(v.window, NSEventTypeLeftMouseDown, p);
    mouse(v.window, NSEventTypeLeftMouseUp, p);
    spin(0.1, NULL);
}

static void
key(WebView *v, NSString *characters, unsigned short code)
{
    for (int up = 0; up < 2; up++)
        [v.window sendEvent:[NSEvent keyEventWithType:up ? NSEventTypeKeyUp : NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
                                            timestamp:[NSProcessInfo processInfo].systemUptime windowNumber:v.window.windowNumber context:nil
                                           characters:characters charactersIgnoringModifiers:characters isARepeat:NO keyCode:code]];
}

/* A WebView in a window (which is never shown): scrolling, clicks, typing. */
static void
in_window(NSURL *base)
{
    Delegate *d = [Delegate new];
    WebView *v = make_view(d, NSMakeRect(0, 0, 400, 300));
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 400, 300) styleMask:NSWindowStyleMaskTitled
                                                backing:NSBackingStoreBuffered defer:NO];
    w.releasedWhenClosed = NO;
    [w.contentView addSubview:v];
    NSString *fonts = [NSURL fileURLWithPath:@"build/root/System/Library/Fonts/LiberationSans-Regular.ttf"].absoluteString;
    [v.mainFrame loadHTMLString:[NSString stringWithFormat:@"<!DOCTYPE html><style>@font-face { font-family: Page; src: url(%@); }"
        "body { margin: 10px; font: 16px Page; height: 1500px; } input, textarea { font: 14px Page; } #far { position: absolute; top: 1200px; }</style>"
        "<p><a id=link href='#far'>down</a> <a id=script href='javascript:void(log.push(\"link\"))'>script</a></p>"
        "<p><button id=button>Press</button> <input id=check type=checkbox> <input id=field size=12> <textarea id=area rows=2></textarea></p>"
        "<p id=far>far down</p><script>var log = []; for (let t of ['mousedown', 'mouseup', 'click', 'keydown', 'input', 'change', 'focus', 'blur'])"
        "document.addEventListener(t, e => { if (e.target.id) log.push(t + ' ' + e.target.id + (e.key ? ' ' + e.key : '')); }, true);"
        "addEventListener('scroll', e => log.push('scroll'));</script>", fonts] baseURL:base];
    spin(20, &d->done);
    printf("loaded %d\n", d->done);
    NSString *said = @"{ let l = log.join(', '); log.length = 0; l }";
    NSScrollView *s = v.mainFrame.frameView.documentView.enclosingScrollView;
    printf("the page is %s, scrollers %d %d, room %s\n", script(v, @"document.documentElement.scrollHeight + ' high, ' + innerWidth + ' wide'"),
           s.hasVerticalScroller, s.hasHorizontalScroller, s.documentView.frame.size.height > 1000 ? "to scroll" : "none");
    [w makeFirstResponder:v.mainFrame.frameView.documentView];
    [v.mainFrame.frameView.documentView scrollPoint:NSMakePoint(0, 200)];
    spin(0.2, NULL);
    printf("scrolled: %s, %s\n", script(v, @"scrollY"), NSStringFromPoint(s.contentView.bounds.origin).UTF8String);
    [v stringByEvaluatingJavaScriptFromString:@"scrollTo(0, 50)"];
    spin(0.2, NULL);
    printf("scrolled by script: %s, %s; %s\n", script(v, @"scrollY"), NSStringFromPoint(s.contentView.bounds.origin).UTF8String, script(v, said));
    [v stringByEvaluatingJavaScriptFromString:@"scrollTo(0, 0)"];
    spin(0.2, NULL);
    script(v, said);
    click(v, @"script");
    printf("script link: %s\n", script(v, said));
    click(v, @"check");
    printf("checkbox: %s; %s\n", script(v, @"document.getElementById('check').checked"), script(v, said));
    click(v, @"field");
    printf("field: %s; %s\n", script(v, @"document.activeElement.id"), script(v, said));
    key(v, @"h", 4);
    key(v, @"i", 34);
    key(v, @"!", 18);
    key(v, @"\x7f", 51);
    spin(0.1, NULL);
    printf("typed \"%s\": %s\n", script(v, @"document.getElementById('field').value"), script(v, said));
    key(v, @"\t", 48);
    key(v, @"o", 31);
    key(v, @"\r", 36);
    key(v, @"k", 40);
    spin(0.1, NULL);
    printf("tab, then \"%s\": %s\n", script(v, @"document.getElementById('area').value.replace('\\n', '|')"), script(v, said));
    [v stringByEvaluatingJavaScriptFromString:@"document.getElementById('area').select()"];
    printf("selected \"%s\"\n", v.selectedDOMRange ? "a range" : script(v, @"getSelection().toString().replace('\\n', '|')"));
    click(v, @"link");
    spin(0.2, NULL);
    printf("link: %s, %s; %s\n", script(v, @"location.hash"), script(v, @"scrollY"), script(v, said));
    [v close];
    [w close];
}

int
main(void)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        if (!dlopen("/System/Library/Frameworks/WebKit.framework/Versions/A/Frameworks/WebKitLegacy.framework/Versions/A/WebKitLegacy", RTLD_LAZY)) {
            printf("no WebKitLegacy: %s\n", dlerror());
            return 1;
        }
        Dl_info web, view;
        dladdr((__bridge void *)NSClassFromString(@"WebView"), &web);
        dladdr((__bridge void *)[NSView class], &view);
        printf("%s, %s\n", web.dli_fname, view.dli_fname);
        onApple = !strncmp(web.dli_fname, "/System/", 8) && !getenv("FINCH_WEBVIEW_NOT_APPLE");
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        [NSURLCache setSharedURLCache:[[NSURLCache alloc] initWithMemoryCapacity:1 << 20 diskCapacity:0 directoryURL:nil]];
        folder = [NSTemporaryDirectory() stringByAppendingFormat:@"finch-webview-test-%d", getpid()];
        [[NSFileManager defaultManager] createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
        NSURL *base = [NSURL fileURLWithPath:folder isDirectory:YES];
        NSString *html = page();

        Delegate *d = [Delegate new];
        WebView *v = make_view(d, NSMakeRect(0, 0, WIDTH, HEIGHT));
        printf("an HTML string\n");
        [v.mainFrame loadHTMLString:html baseURL:base];
        spin(20, &d->done);
        printf("done %d, title \"%s\"\n", d->done, v.mainFrameTitle.UTF8String);
        show(v);
        static const struct region regions[] = {
            {"the heading", 0, 0, 640, 50, 2, 12}, {"Latin text", 0, 50, 640, 36, 4, 35}, {"Hebrew text", 0, 86, 640, 60, 3, 20},
            {"boxes and pictures", 0, 222, 640, 60, 1, 5}, {"canvas, SVG, table and list", 0, 285, 640, 65, 2, 12},
            {"a grid and script's text", 0, 350, 640, 70, 2, 12}, {"form controls", 0, 420, 640, 80, 3, 25},
            {"filters, gradients, masks and a frame", 0, 505, 640, 75, 2, 12},
        };
        compare(v, @"string", regions, (int)(sizeof(regions) / sizeof(*regions)));

        printf("a file\n");
        NSString *file = [folder stringByAppendingPathComponent:@"page.html"];
        [html writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        d->done = 0;
        [v.mainFrame loadRequest:[NSURLRequest requestWithURL:[NSURL fileURLWithPath:file]]];
        spin(20, &d->done);
        printf("done %d, %s\n", d->done, script(v, @"location.protocol + ' ' + document.readyState + ' ' + document.querySelectorAll('*').length"));
        compare(v, @"file", regions, (int)(sizeof(regions) / sizeof(*regions)));

        printf("a file that isn't there\n");
        d->done = 0;
        [v.mainFrame loadRequest:[NSURLRequest requestWithURL:[NSURL fileURLWithPath:@"/nonexistent/finch.html"]]];
        spin(20, &d->done);
        printf("done %d\n", d->done);
        [v close];

        printf("in a window\n");
        in_window(base);
        [[NSFileManager defaultManager] removeItemAtPath:folder error:NULL];
    }
    return 0;
}
