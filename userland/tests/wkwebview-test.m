/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * WKWebView, whose page lives in other processes: a page kept in this file from a string and from a file, script in
 * both directions, a custom URL scheme, navigation, a snapshot, and the end of the web process. Nothing is loaded
 * from a network, nothing is shown and nothing is kept (the data store is in memory).
 *
 *   finch-wkwebview-test [step...]    all of them without arguments: string file script messages scheme history crash
 *
 * FINCH_WEBVIEW_OFF=key,key turns WebKit features off, by the names of its preferences, to draw without the GPU
 * process: UseGPUProcessForDOMRenderingEnabled,UseGPUProcessForCanvasRenderingEnabled,UseGPUProcessForMediaEnabled
 */
#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>
#include <dlfcn.h>
#include <signal.h>

@interface WKWebView (Private)
- (pid_t)_webProcessIdentifier;
@end
@interface _WKFeature : NSObject
@property (nonatomic, readonly, copy) NSString *key;
@end
@interface WKPreferences (Private)
+ (NSArray<_WKFeature *> *)_features;
- (void)_setEnabled:(BOOL)value forFeature:(_WKFeature *)feature;
@end

static NSString *folder;

static BOOL
spin(double seconds, BOOL (^done)(void))
{
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (!done() && end.timeIntervalSinceNow > 0)
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
    return done();
}

@interface Page : NSObject <WKNavigationDelegate, WKScriptMessageHandler, WKURLSchemeHandler>
@property int finished, ended;
@property BOOL quiet;
@end

@implementation Page
- (void)webView:(WKWebView *)v decidePolicyForNavigationAction:(WKNavigationAction *)a decisionHandler:(void (^)(WKNavigationActionPolicy))decide
{
    BOOL refuse = [a.request.URL.fragment isEqualToString:@"refused"];
    if (!self.quiet)
        printf("  decide: type %ld, main frame %d, %s\n", (long)a.navigationType, a.targetFrame.mainFrame, refuse ? "no" : "yes");
    decide(refuse ? WKNavigationActionPolicyCancel : WKNavigationActionPolicyAllow);
}
- (void)webView:(WKWebView *)v didStartProvisionalNavigation:(WKNavigation *)n { if (!self.quiet) printf("  started\n"); }
- (void)webView:(WKWebView *)v didCommitNavigation:(WKNavigation *)n { if (!self.quiet) printf("  committed\n"); }
- (void)webView:(WKWebView *)v didFinishNavigation:(WKNavigation *)n
{
    if (!self.quiet)
        printf("  finished\n");
    self.finished++;
}
- (void)failed:(NSError *)e
{
    printf("  failed: %s %ld\n", e.domain.UTF8String, (long)e.code);
    self.finished++;
}
- (void)webView:(WKWebView *)v didFailProvisionalNavigation:(WKNavigation *)n withError:(NSError *)e { [self failed:e]; }
- (void)webView:(WKWebView *)v didFailNavigation:(WKNavigation *)n withError:(NSError *)e { [self failed:e]; }
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)v
{
    printf("  the web process ended\n");
    self.ended++;
}
- (void)userContentController:(WKUserContentController *)c didReceiveScriptMessage:(WKScriptMessage *)m
{
    NSData *json = [NSJSONSerialization dataWithJSONObject:@[ m.body ] options:NSJSONWritingSortedKeys error:NULL];
    printf("  message %s: %s\n", m.name.UTF8String, [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding].UTF8String);
}
- (void)webView:(WKWebView *)v startURLSchemeTask:(id<WKURLSchemeTask>)task
{
    NSURL *url = task.request.URL;
    printf("  asked for %s\n", url.absoluteString.UTF8String);
    if ([url.path isEqualToString:@"/missing"]) {
        [task didFailWithError:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorFileDoesNotExist userInfo:nil]];
        return;
    }
    NSString *body = [NSString stringWithFormat:@"<title>%@</title><body><p id=p>page %@</p><a id=next href='finch-test://host/two'>next</a>", url.path, url.path];
    NSData *data = [body dataUsingEncoding:NSUTF8StringEncoding];
    [task didReceiveResponse:[[NSURLResponse alloc] initWithURL:url MIMEType:@"text/html" expectedContentLength:(NSInteger)data.length textEncodingName:@"utf-8"]];
    [task didReceiveData:data];
    [task didFinish];
}
- (void)webView:(WKWebView *)v stopURLSchemeTask:(id<WKURLSchemeTask>)task { }
@end

static WKWebView *
make(Page *page)
{
    WKWebViewConfiguration *c = [WKWebViewConfiguration new];
    c.websiteDataStore = [WKWebsiteDataStore nonPersistentDataStore];
    [c setURLSchemeHandler:page forURLScheme:@"finch-test"];
    [c.userContentController addScriptMessageHandler:page name:@"test"];
    [c.userContentController addUserScript:[[WKUserScript alloc] initWithSource:@"window.early = document.body === null ? 'before the body' : 'after it';"
                                                                  injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES]];
    [c.userContentController addUserScript:[[WKUserScript alloc] initWithSource:@"window.late = document.querySelectorAll('*').length;"
                                                                  injectionTime:WKUserScriptInjectionTimeAtDocumentEnd forMainFrameOnly:YES]];
    NSArray *off = [[NSProcessInfo processInfo].environment[@"FINCH_WEBVIEW_OFF"] componentsSeparatedByString:@","];
    for (_WKFeature *feature in off ? [WKPreferences _features] : nil)
        if ([off containsObject:feature.key])
            [c.preferences _setEnabled:NO forFeature:feature];
    WKWebView *v = [[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, 640, 480) configuration:c];
    v.navigationDelegate = page;
    return v;
}

static id
script(WKWebView *v, NSString *source)
{
    __block BOOL done = NO;
    __block id value;
    [v evaluateJavaScript:source completionHandler:^(id result, NSError *error) {
        value = error ? [NSString stringWithFormat:@"error %ld: %@", (long)error.code, error.userInfo[@"WKJavaScriptExceptionMessage"]] : result ?: @"nothing";
        done = YES;
    }];
    return spin(15, ^{ return done; }) ? value : @"no answer";
}

static void
say(WKWebView *v, NSString *source)
{
    id value = script(v, source);
    printf("  %s\n", [value description].UTF8String);
}

static BOOL
wait_for(Page *page, int count)
{
    BOOL done = spin(30, ^{ return (BOOL)(page.finished >= count); });
    if (!done)
        printf("  no end after 30 seconds\n");
    return done;
}

static NSString *
html(void)
{
    NSString *fonts = [NSProcessInfo processInfo].environment[@"FINCH_FONT_DIR"] ?: @"build/root/System/Library/Fonts";
    if (![[NSFileManager defaultManager] fileExistsAtPath:fonts])
        fonts = @"/System/Library/Fonts";
    NSData *font = [NSData dataWithContentsOfFile:[fonts stringByAppendingPathComponent:@"LiberationSans-Regular.ttf"]];
    NSString *face = [NSString stringWithFormat:@"@font-face { font-family: Page; src: url(data:font/ttf;base64,%@); }", [font base64EncodedStringWithOptions:0]];
    NSString *page =
        @"<!DOCTYPE html><html><head><meta charset=utf-8><title>Processes</title><style>FACE"
         "body { margin: 10px; font: 16px/1.5 Page; background: #fbfbf6; } .box { width: 60px; height: 40px; display: inline-block; }"
         "#grid { display: grid; grid-template-columns: 1fr 2fr; gap: 6px; width: 300px; }</style></head><body>"
         "<h1 id=h>Another process</h1><p id=latin>Quick brown foxes.</p>"
         "<p id=hebrew dir=rtl>\u05e9\u05dc\u05d5\u05dd \u05e2\u05d5\u05dc\u05dd</p>"
         "<div class=box id=red style='background: rgb(204, 51, 51)'></div> <div class=box id=blue style='background: rgb(0, 51, 204)'></div>"
         "<div id=grid><div id=a>a</div><div id=b>b</div></div><input id=field value=text>"
         "<div style='height: 1500px'></div><p id=end>The end</p></body></html>";
    return [page stringByReplacingOccurrencesOfString:@"FACE" withString:face];
}

static void
look(WKWebView *v)
{
    printf("  title \"%s\", loading %d, progress %.0f\n", v.title.UTF8String, v.loading, v.estimatedProgress);
    say(v, @"document.body.innerText.trim().split('\\n').filter(l => l).join(' / ')");
    say(v, @"document.fonts.ready.then(() => 1), ['h', 'latin', 'hebrew', 'red', 'blue', 'a', 'b', 'end'].map(i => { let r ="
            "document.getElementById(i).getBoundingClientRect(); return i + ' ' + [r.x, r.y, r.width, r.height].map(n => +n.toFixed(2)).join(' '); }).join(', ')");
    WKSnapshotConfiguration *c = [WKSnapshotConfiguration new];
    c.rect = NSMakeRect(0, 0, 640, 480);
    __block BOOL done = NO;
    __block NSImage *image;
    [v takeSnapshotWithConfiguration:c completionHandler:^(NSImage *i, NSError *e) {
        image = i;
        if (e)
            printf("  snapshot: %s %ld\n", e.domain.UTF8String, (long)e.code);
        done = YES;
    }];
    if (!spin(20, ^{ return done; })) {
        printf("  no snapshot\n");
        return;
    }
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:640 pixelsHigh:480 bitsPerSample:8 samplesPerPixel:4
                                                                      hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:32];
    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithBitmapImageRep:rep]];
    [image drawInRect:NSMakeRect(0, 0, 640, 480)];
    [NSGraphicsContext restoreGraphicsState];
    const char *keep = getenv("FINCH_WEBVIEW_PNG");
    if (keep)
        [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[@(keep) stringByAppendingPathComponent:@"wkwebview.png"] atomically:YES];
    /* the boxes' colours, to the nearest 16 (each system's display profile moves them a little) */
    for (NSString *box in @[ @"red", @"blue" ]) {
        NSArray *at = script(v, [NSString stringWithFormat:@"(() => { let r = document.getElementById('%@').getBoundingClientRect(); return [r.x + 30, r.y + 20]; })()", box]);
        if (![at isKindOfClass:[NSArray class]])
            continue;
        const unsigned char *p = rep.bitmapData + [at[1] integerValue] * rep.bytesPerRow + [at[0] integerValue] * 4;
        printf("  %s is drawn %s\n", box.UTF8String, p[box.length == 3 ? 0 : 2] > 150 && p[box.length == 3 ? 2 : 0] < 100 ? "in its colour" : "wrongly");
    }
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        Dl_info web, view;
        dladdr((__bridge void *)[WKWebView class], &web);
        dladdr((__bridge void *)[NSView class], &view);
        printf("%s, %s\n", web.dli_fname, view.dli_fname);
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        NSMutableArray *steps = [NSMutableArray array];
        for (int i = 1; i < argc; i++)
            [steps addObject:@(argv[i])];
        BOOL (^wanted)(NSString *) = ^(NSString *step) {
            BOOL yes = steps.count == 0 || [steps containsObject:step];
            if (yes)
                printf("%s\n", step.UTF8String);
            return yes;
        };
        folder = [NSTemporaryDirectory() stringByAppendingFormat:@"finch-wkwebview-test-%d", getpid()];
        [[NSFileManager defaultManager] createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];

        Page *page = [Page new];
        WKWebView *v = make(page);
        if (wanted(@"string")) {
            [v loadHTMLString:html() baseURL:nil];
            wait_for(page, 1);
            printf("  a web process of its own: %d\n", v._webProcessIdentifier > 0 && v._webProcessIdentifier != getpid());
            look(v);
        }
        if (wanted(@"file")) {
            NSURL *file = [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:@"page.html"]];
            [html() writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:NULL];
            page.finished = 0;
            [v loadFileURL:file allowingReadAccessToURL:[NSURL fileURLWithPath:folder isDirectory:YES]];
            wait_for(page, 1);
            say(v, @"location.protocol + ' ' + document.readyState");
            look(v);
        }
        if (wanted(@"script")) {
            page.finished = 0;
            [v loadHTMLString:@"<p>one<p>two" baseURL:nil];
            wait_for(page, 1);
            for (NSString *s in @[ @"6 * 7", @"'a' + 'b'", @"[1, 'two', null, {three: 3}]", @"undefined", @"new Date(0)", @"nowhere.at.all", @"early + ', ' + late" ])
                say(v, s);
            __block BOOL done = NO;
            [v callAsyncJavaScript:@"await new Promise(r => setTimeout(r, 10)); return a + b" arguments:@{ @"a" : @2, @"b" : @3 } inFrame:nil
                    inContentWorld:WKContentWorld.pageWorld completionHandler:^(id r, NSError *e) { printf("  async %s\n", [r description].UTF8String); done = YES; }];
            spin(10, ^{ return done; });
        }
        if (wanted(@"messages")) {
            say(v, @"webkit.messageHandlers.test.postMessage({n: 1.5, s: '\u05d0', list: [true, null]}), 'sent'");
            spin(.3, ^{ return NO; });
        }
        if (wanted(@"scheme")) {
            page.finished = 0;
            [v loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"finch-test://host/one"]]];
            wait_for(page, 1);
            say(v, @"document.getElementById('p').textContent + ' ' + location.href");
            page.finished = 0;
            [v loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"finch-test://host/missing"]]];
            wait_for(page, 1);
        }
        if (wanted(@"history")) {
            page.finished = 0;
            [v loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"finch-test://host/one"]]];
            wait_for(page, 1);
            say(v, @"document.getElementById('next').click(), 1");
            wait_for(page, 2);
            printf("  at %s, back %d, forward %d\n", v.URL.path.UTF8String, v.canGoBack, v.canGoForward);
            [v goBack];
            wait_for(page, 3);
            printf("  at %s, back %d, forward %d\n", v.URL.path.UTF8String, v.canGoBack, v.canGoForward);
            say(v, @"location.hash = 'refused', location.hash");
        }
        if (wanted(@"crash")) {
            page.finished = page.ended = 0;
            pid_t web = v._webProcessIdentifier; /* this view's own, never another program's */
            if (web > 1 && web != getpid())
                kill(web, SIGKILL);
            spin(15, ^{ return (BOOL)(page.ended > 0); });
            [v loadHTMLString:@"<p id=p>again" baseURL:nil];
            wait_for(page, 1);
            say(v, @"document.getElementById('p').textContent");
        }
        [[NSFileManager defaultManager] removeItemAtPath:folder error:NULL];
        printf("done\n");
    }
    return 0;
}
