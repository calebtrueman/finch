/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * WKWebView, whose page lives in other processes: a page kept in this file from a string and from a file, script in
 * both directions, a custom URL scheme, navigation, snapshots, clicks and typing, pages of an HTTP server, also over
 * TLS, and the end of the web process. The servers are this program's, on the loopback interface; the window
 * is never shown and nothing is kept (the data store is in memory).
 *
 *   finch-wkwebview-test [step...]    all of them without arguments:
 *       string file script colors messages scheme history dialogs snapshots input http tls downloads files find print media crash
 *   finch-wkwebview-test trusted      in the VM only (tools/vm/test-trustd.sh): the administrator trusts the
 *                                     server's root, so its pages load with nobody accepting them
 *
 * FINCH_WEBVIEW_OFF=key,key turns WebKit features off, by the names of its preferences, to draw without the GPU
 * process: UseGPUProcessForDOMRenderingEnabled,UseGPUProcessForCanvasRenderingEnabled,UseGPUProcessForMediaEnabled
 */
#import <AppKit/AppKit.h>
#import <AVFoundation/AVFoundation.h>
#import <WebKit/WebKit.h>
#include <arpa/inet.h>
#include <dlfcn.h>
#include <netinet/in.h>
#include <signal.h>
#include <sys/socket.h>

/* http2-test-server.c: TLS with a certificate of its own, HTTP/2 or 1.1 */
int http2_test_server_start(void);
void http2_test_server_offer(int h2);
void http2_test_server_add_root(const char *file);
int http2_test_server_leave_out_issuer(const char *file, const char *address);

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

@interface Page : NSObject <WKNavigationDelegate, WKScriptMessageHandler, WKURLSchemeHandler, WKUIDelegate, WKDownloadDelegate>
@property int finished, ended, saved;
@property long refused; /* error 102s, not printed when quietRefusal */
@property BOOL quietRefusal;
@property NSWindow *window;
@property (copy) NSArray<NSURL *> *chosen; /* what a file picker answers */
@property (strong) NSData *resume;
@property BOOL askedToTrust, quiet, trusts; /* trusts: accept a server's certificate, whatever it is */
@end

@implementation Page
- (void)webView:(WKWebView *)v decidePolicyForNavigationAction:(WKNavigationAction *)a decisionHandler:(void (^)(WKNavigationActionPolicy))decide
{
    BOOL refuse = [a.request.URL.fragment isEqualToString:@"refused"];
    if (!self.quiet)
        printf("  decide: type %ld, main frame %d, %s\n", (long)a.navigationType, a.targetFrame.mainFrame, refuse ? "no" : "yes");
    decide(refuse ? WKNavigationActionPolicyCancel : a.shouldPerformDownload ? WKNavigationActionPolicyDownload : WKNavigationActionPolicyAllow);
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
    /* (a load that turned into a download: the web process says so while the network process asks where to) */
    if ([e.domain isEqualToString:@"WebKitErrorDomain"] && e.code == 102 && self.quietRefusal)
        self.refused++;
    else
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
- (void)webView:(WKWebView *)v runJavaScriptAlertPanelWithMessage:(NSString *)m initiatedByFrame:(WKFrameInfo *)f completionHandler:(void (^)(void))done
{
    printf("  alert \"%s\"\n", m.UTF8String);
    done();
}
- (void)webView:(WKWebView *)v runJavaScriptConfirmPanelWithMessage:(NSString *)m initiatedByFrame:(WKFrameInfo *)f completionHandler:(void (^)(BOOL))done
{
    printf("  confirm \"%s\"\n", m.UTF8String);
    done(YES);
}
- (void)webView:(WKWebView *)v runJavaScriptTextInputPanelWithPrompt:(NSString *)m defaultText:(NSString *)text initiatedByFrame:(WKFrameInfo *)f
        completionHandler:(void (^)(NSString *))done
{
    printf("  prompt \"%s\", \"%s\"\n", m.UTF8String, text.UTF8String);
    done(@"an answer");
}
- (WKWebView *)webView:(WKWebView *)v createWebViewWithConfiguration:(WKWebViewConfiguration *)c forNavigationAction:(WKNavigationAction *)a
        windowFeatures:(WKWindowFeatures *)w
{
    printf("  a window for %s, %g wide\n", a.request.URL.absoluteString.UTF8String, w.width.doubleValue);
    return nil;
}
- (void)webView:(WKWebView *)v didReceiveServerRedirectForProvisionalNavigation:(WKNavigation *)n { printf("  redirected\n"); }
- (void)webView:(WKWebView *)v decidePolicyForNavigationResponse:(WKNavigationResponse *)r decisionHandler:(void (^)(WKNavigationResponsePolicy))decide
{
    NSHTTPURLResponse *http = [r.response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)r.response : nil;
    if (http)
        printf("  response %ld %s, shown %d\n", (long)http.statusCode, http.MIMEType.UTF8String, r.canShowMIMEType);
    decide([http.allHeaderFields[@"Content-Disposition"] hasPrefix:@"attachment"] || !r.canShowMIMEType
               ? WKNavigationResponsePolicyDownload : WKNavigationResponsePolicyAllow);
}
- (void)webView:(WKWebView *)v navigationAction:(WKNavigationAction *)a didBecomeDownload:(WKDownload *)d
{
    printf("  a link became a download\n");
    d.delegate = self;
}
- (void)webView:(WKWebView *)v navigationResponse:(WKNavigationResponse *)r didBecomeDownload:(WKDownload *)d
{
    printf("  a response became a download\n");
    d.delegate = self;
}
- (void)download:(WKDownload *)d decideDestinationUsingResponse:(NSURLResponse *)r suggestedFilename:(NSString *)name
        completionHandler:(void (^)(NSURL *))answer
{
    printf("  save \"%s\", %s, %lld bytes\n", name.UTF8String, r.MIMEType.UTF8String, r.expectedContentLength);
    answer([NSURL fileURLWithPath:[folder stringByAppendingPathComponent:name]]);
}
- (void)downloadDidFinish:(WKDownload *)d
{
    printf("  saved, %lld of %lld\n", d.progress.completedUnitCount, d.progress.totalUnitCount);
    self.saved++;
}
- (void)download:(WKDownload *)d didFailWithError:(NSError *)e resumeData:(NSData *)data
{
    printf("  not saved: %s %ld, may go on %d\n", e.domain.UTF8String, (long)e.code, data != nil);
    self.resume = data;
    self.saved++;
}
- (void)webView:(WKWebView *)v runOpenPanelWithParameters:(WKOpenPanelParameters *)o initiatedByFrame:(WKFrameInfo *)f
        completionHandler:(void (^)(NSArray<NSURL *> *))answer
{
    printf("  choose files: several %d, folders %d\n", o.allowsMultipleSelection, o.allowsDirectories);
    answer(self.chosen);
}
- (void)webView:(WKWebView *)v didReceiveAuthenticationChallenge:(NSURLAuthenticationChallenge *)c
        completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))answer
{
    if ([c.protectionSpace.authenticationMethod isEqualToString:NSURLAuthenticationMethodServerTrust]) {
        self.askedToTrust = YES; /* (how often and when depends on how many connections it opens, and how early) */
        if (self.trusts)
            answer(NSURLSessionAuthChallengeUseCredential, [NSURLCredential credentialForTrust:c.protectionSpace.serverTrust]);
        else
            answer(NSURLSessionAuthChallengePerformDefaultHandling, nil);
        return;
    }
    printf("  asked to sign in: %s, realm %s, failures %ld\n", c.protectionSpace.authenticationMethod.UTF8String, c.protectionSpace.realm.UTF8String, (long)c.previousFailureCount);
    if (c.previousFailureCount)
        answer(NSURLSessionAuthChallengeCancelAuthenticationChallenge, nil);
    else
        answer(NSURLSessionAuthChallengeUseCredential, [NSURLCredential credentialWithUser:@"user" password:@"pass" persistence:NSURLCredentialPersistenceNone]);
}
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
    v.UIDelegate = page;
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
    BOOL done = spin(120, ^{ return (BOOL)(page.finished >= count); });
    if (!done)
        printf("  no end after 120 seconds\n");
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

/* Snapshots of a part of the page and of another width: their sizes and a few of their colours. */
static void
snapshot(WKWebView *v, CGRect rect, NSNumber *width)
{
    WKSnapshotConfiguration *c = [WKSnapshotConfiguration new];
    c.rect = rect;
    c.snapshotWidth = width;
    __block BOOL done = NO;
    __block NSImage *image;
    [v takeSnapshotWithConfiguration:c completionHandler:^(NSImage *i, NSError *e) { image = i; done = YES; }];
    if (!spin(20, ^{ return done; }) || !image) {
        printf("  no snapshot\n");
        return;
    }
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:40 pixelsHigh:20 bitsPerSample:8 samplesPerPixel:4
                                                                      hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:32];
    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithBitmapImageRep:rep]];
    [image drawInRect:NSMakeRect(0, 0, 40, 20)];
    [NSGraphicsContext restoreGraphicsState];
    printf("  %s:", NSStringFromSize(image.size).UTF8String);
    for (int x = 5; x < 40; x += 10) {
        const unsigned char *p = rep.bitmapData + 10 * rep.bytesPerRow + x * 4;
        printf(" %s%s%s", p[0] > 150 ? "r" : "-", p[1] > 150 ? "g" : "-", p[2] > 150 ? "b" : "-");
    }
    printf("\n");
}

/* To the view itself: Apple's windows pass no mouse events on until they are on screen. */
static void
mouse(WKWebView *v, NSEventType type, NSPoint p, NSInteger clicks)
{
    static NSInteger number;
    NSEvent *e = [NSEvent mouseEventWithType:type location:p modifierFlags:0 timestamp:[NSProcessInfo processInfo].systemUptime
                                windowNumber:v.window.windowNumber context:nil eventNumber:++number clickCount:clicks pressure:type == NSEventTypeLeftMouseDown];
    if (type == NSEventTypeLeftMouseDown)
        [v mouseDown:e];
    else if (type == NSEventTypeLeftMouseDragged)
        [v mouseDragged:e];
    else
        [v mouseUp:e];
}

/* A point of an element (0 to 1 across it), in the window. */
static NSPoint
point_in(WKWebView *v, NSString *element, double across)
{
    NSArray *a = script(v, [NSString stringWithFormat:@"(() => { let r = document.getElementById('%@').getBoundingClientRect(); return [r.x + r.width * %g, r.y + r.height / 2]; })()",
                                                      element, across]);
    if (![a isKindOfClass:[NSArray class]])
        return NSZeroPoint;
    return [v convertPoint:NSMakePoint([a[0] doubleValue], v.isFlipped ? [a[1] doubleValue] : NSHeight(v.bounds) - [a[1] doubleValue]) toView:nil];
}

/* Until the page has seen the end of each click and key given to it: it may be seconds behind on a slow machine, and
   WebKit queues clicks and keys apart, so a key could overtake a click. A page that counts them in `ends` can say. */
static NSInteger ends;
static void
settle(WKWebView *v, NSInteger more)
{
    ends += more;
    NSDate *late = [NSDate dateWithTimeIntervalSinceNow:60];
    while (late.timeIntervalSinceNow > 0) {
        id seen = script(v, @"typeof ends == 'number' ? ends : -1");
        if (![seen isKindOfClass:[NSNumber class]] || [seen integerValue] < 0 || [seen integerValue] >= ends)
            return;
        spin(.05, ^{ return NO; });
    }
    printf("  the page didn't get its events within 60 seconds\n");
}

static void
click(WKWebView *v, NSString *element, NSInteger clicks)
{
    NSPoint p = point_in(v, element, .5);
    for (NSInteger i = 1; i <= clicks; i++) {
        mouse(v, NSEventTypeLeftMouseDown, p, i);
        mouse(v, NSEventTypeLeftMouseUp, p, i);
    }
    settle(v, clicks);
    spin(.3, ^{ return NO; });
}

static void
key(WKWebView *v, NSString *characters, unsigned short code)
{
    for (int up = 0; up < 2; up++) {
        NSEvent *e = [NSEvent keyEventWithType:up ? NSEventTypeKeyUp : NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
                                     timestamp:[NSProcessInfo processInfo].systemUptime windowNumber:v.window.windowNumber context:nil
                                    characters:characters charactersIgnoringModifiers:characters isARepeat:NO keyCode:code];
        if (up)
            [v keyUp:e];
        else
            [v keyDown:e];
    }
    settle(v, 1);
    spin(.1, ^{ return NO; });
}

static void
input(Page *page)
{
    ends = 0;
    page.quiet = YES;
    page.finished = 0;
    WKWebView *v = make(page);
    [v setFrame:NSMakeRect(0, 0, 400, 300)];
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 400, 300) styleMask:NSWindowStyleMaskTitled
                                                backing:NSBackingStoreBuffered defer:NO];
    w.releasedWhenClosed = NO;
    [w.contentView addSubview:v];
    [w makeFirstResponder:v];
    [v loadHTMLString:@"<!DOCTYPE html><style>body { margin: 10px; font: 16px Page; height: 1500px; } #far { position: absolute; top: 1200px; }</style>"
        "<p><a id=link href='#far'>down</a> <a id=script href='javascript:void(log.push(\"link\"))'>script</a></p>"
        "<p><button id=button>Press</button> <input id=check type=checkbox> <input id=field size=12> <textarea id=area rows=2></textarea></p>"
        "<p><span id=words>several plain words</span></p><p id=far>far down</p><script>var log = [], ends = 0;"
        "for (let t of ['mouseup', 'keyup']) addEventListener(t, () => ends++, true);"
        "for (let t of ['mousedown', 'mouseup', 'click', 'dblclick', 'keydown', 'input', 'change', 'focus', 'blur'])"
        "document.addEventListener(t, e => { if (e.target.id) log.push(t + ' ' + e.target.id + (e.key ? ' ' + e.key : '')); }, true);"
        "addEventListener('scroll', e => log.push('scroll'));</script>" baseURL:nil];
    wait_for(page, 1);
    NSString *said = @"log.splice(0).join(', ')";
    click(v, @"button", 1);
    say(v, said);
    click(v, @"script", 1);
    say(v, said);
    click(v, @"check", 1);
    say(v, @"document.getElementById('check').checked");
    say(v, said);
    click(v, @"field", 1);
    say(v, @"document.activeElement.id");
    say(v, said);
    key(v, @"h", 4);
    key(v, @"i", 34);
    key(v, @"!", 18);
    key(v, @"\x7f", 51);
    say(v, @"document.getElementById('field').value");
    say(v, said);
    key(v, @"\t", 48);
    key(v, @"o", 31);
    key(v, @"\r", 36);
    key(v, @"k", 40);
    say(v, @"document.getElementById('area').value.replace('\\n', '|')");
    say(v, said);
    click(v, @"words", 2);
    say(v, @"getSelection().toString()");
    say(v, said);
    mouse(v, NSEventTypeLeftMouseDown, point_in(v, @"words", 0), 1);
    mouse(v, NSEventTypeLeftMouseDragged, point_in(v, @"words", .5), 1);
    mouse(v, NSEventTypeLeftMouseDragged, point_in(v, @"words", 1), 1);
    mouse(v, NSEventTypeLeftMouseUp, point_in(v, @"words", 1), 1);
    settle(v, 1);
    spin(.3, ^{ return NO; });
    say(v, @"getSelection().toString().length > 0 ? 'dragged over text' : 'nothing selected'");
    say(v, said);
    CGEventRef wheel = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitPixel, 1, -120);
    [v scrollWheel:[NSEvent eventWithCGEvent:wheel]];
    CFRelease(wheel);
    spin(.5, ^{ return NO; });
    say(v, @"scrollY > 0 ? 'scrolled by the wheel' : 'not scrolled'");
    say(v, @"scrollTo(0, 50), 1");
    spin(.3, ^{ return NO; });
    say(v, @"scrollY");
    say(v, @"scrollTo(0, 0), log.length = 0, 1");
    spin(.3, ^{ return NO; });
    click(v, @"link", 1);
    say(v, @"location.hash + ' ' + (scrollY > 100)");
    [w close];
    page.quiet = NO;
}

/* The server: a request's head, and an answer by its path. */
static int port;

static void
reply(int fd, NSString *status, NSString *headers, NSData *body)
{
    NSMutableData *all = [[[NSString stringWithFormat:@"HTTP/1.1 %@\r\n%@Content-Length: %lu\r\nCache-Control: no-store\r\n\r\n", status, headers,
                                                      (unsigned long)body.length] dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    [all appendData:body];
    for (size_t at = 0; at < all.length;) {
        ssize_t n = write(fd, (const char *)all.bytes + at, all.length - at);
        if (n <= 0)
            return;
        at += (size_t)n;
    }
}

static NSString *
header(NSString *head, NSString *name)
{
    for (NSString *line in [head componentsSeparatedByString:@"\r\n"])
        if ([line.lowercaseString hasPrefix:[name.lowercaseString stringByAppendingString:@": "]])
            return [line substringFromIndex:name.length + 2];
    return nil;
}

static BOOL
answer(int fd)
{
    NSMutableData *in = [NSMutableData data];
    NSRange end;
    char buffer[4096];
    while ((end = [in rangeOfData:[NSData dataWithBytes:"\r\n\r\n" length:4] options:0 range:NSMakeRange(0, in.length)]).length == 0) {
        ssize_t n = read(fd, buffer, sizeof buffer);
        if (n <= 0)
            return NO;
        [in appendBytes:buffer length:(size_t)n];
    }
    NSString *head = [[NSString alloc] initWithData:[in subdataWithRange:NSMakeRange(0, end.location)] encoding:NSUTF8StringEncoding];
    NSUInteger want = NSMaxRange(end) + (NSUInteger)header(head, @"Content-Length").integerValue;
    while (in.length < want) {
        ssize_t n = read(fd, buffer, sizeof buffer);
        if (n <= 0)
            return NO;
        [in appendBytes:buffer length:(size_t)n];
    }
    NSString *body = [[NSString alloc] initWithData:[in subdataWithRange:NSMakeRange(NSMaxRange(end), want - NSMaxRange(end))] encoding:NSUTF8StringEncoding];
    NSArray *words = [head componentsSeparatedByString:@" "];
    NSString *path = words[1], *html = @"Content-Type: text/html; charset=utf-8\r\n", *cookie = header(head, @"Cookie") ?: @"none";
    NSData *(^text)(NSString *) = ^(NSString *t) { return [t dataUsingEncoding:NSUTF8StringEncoding]; };
    if ([path isEqualToString:@"/page"])
        reply(fd, @"200 OK", [html stringByAppendingString:@"Set-Cookie: plain=1; Path=/\r\nSet-Cookie: hidden=2; Path=/; HttpOnly\r\n"],
              text(@"<!DOCTYPE html><title>Served</title><link rel=stylesheet href=/style.css><p id=p>served</p><img id=i src=/image.png><script src=/script.js></script>"));
    else if ([path isEqualToString:@"/style.css"])
        reply(fd, @"200 OK", @"Content-Type: text/css\r\n", text(@"#p { color: rgb(1, 2, 3); }"));
    else if ([path isEqualToString:@"/script.js"])
        reply(fd, @"200 OK", @"Content-Type: text/javascript\r\n", text(@"var served = 'script ran';"));
    else if ([path isEqualToString:@"/image.png"]) {
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:3 pixelsHigh:2 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES
                                                                          isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:32];
        reply(fd, @"200 OK", @"Content-Type: image/png\r\n", [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}]);
    } else if ([path isEqualToString:@"/moved"])
        reply(fd, @"302 Found", @"Location: /page\r\n", [NSData data]);
    else if ([path isEqualToString:@"/issuer.der"])
        reply(fd, @"200 OK", @"Content-Type: application/pkix-cert\r\n", [NSData dataWithContentsOfFile:[folder stringByAppendingPathComponent:@"issuer.der"]]);
    else if ([path isEqualToString:@"/cookies"])
        reply(fd, @"200 OK", html, text([NSString stringWithFormat:@"<p id=p>%@", [[[cookie componentsSeparatedByString:@"; "] sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@"; "]]));
    else if ([path isEqualToString:@"/form"])
        reply(fd, @"200 OK", html, text([NSString stringWithFormat:@"<p id=p>%@ %@ %@", words[0], header(head, @"Content-Type"), body]));
    else if ([path isEqualToString:@"/secret"] && ![header(head, @"Authorization") isEqualToString:@"Basic dXNlcjpwYXNz"])
        reply(fd, @"401 Unauthorized", [html stringByAppendingString:@"WWW-Authenticate: Basic realm=\"here\"\r\n"], text(@"<p id=p>no"));
    else if ([path isEqualToString:@"/secret"])
        reply(fd, @"200 OK", html, text(@"<p id=p>signed in"));
    else if ([path isEqualToString:@"/json"])
        reply(fd, @"200 OK", @"Content-Type: application/json\r\nX-Said: yes\r\n", text(@"{\"a\": [1, 2]}"));
    else if ([path isEqualToString:@"/saved"])
        reply(fd, @"200 OK", @"Content-Type: application/octet-stream\r\nContent-Disposition: attachment; filename=\"a file.bin\"\r\n", text(@"what was saved"));
    else if ([path isEqualToString:@"/slow"]) { /* half, then the rest once asked for it */
        NSMutableData *all = [NSMutableData dataWithLength:200000];
        memset(all.mutableBytes, 'x', all.length);
        NSString *range = header(head, @"Range");
        long from = range ? [[range componentsSeparatedByString:@"="][1] integerValue] : 0;
        NSString *kind = @"Content-Type: application/octet-stream\r\nAccept-Ranges: bytes\r\nETag: \"one\"\r\nLast-Modified: Thu, 01 Jan 2026 00:00:00 GMT\r\n";
        if (range)
            reply(fd, @"206 Partial Content", [kind stringByAppendingFormat:@"Content-Range: bytes %ld-199999/200000\r\n", from],
                  [all subdataWithRange:NSMakeRange((NSUInteger)from, 200000 - (NSUInteger)from)]);
        else {
            NSData *start = text([NSString stringWithFormat:@"HTTP/1.1 200 OK\r\n%@Content-Length: 200000\r\n\r\n", kind]);
            write(fd, start.bytes, start.length);
            write(fd, all.bytes, 100000);
            read(fd, buffer, 1); /* until the client goes */
            return NO;
        }
    } else if ([path isEqualToString:@"/upload"])
        reply(fd, @"200 OK", html, text([NSString stringWithFormat:@"<p id=p>%d parts, a file's text %d, its name %d, its type %d",
            (int)[body componentsSeparatedByString:@"Content-Disposition: form-data"].count - 1, [body containsString:@"\r\n\r\nin the first\r\n"],
            [body containsString:@"filename=\"first.txt\""], [body containsString:@"Content-Type: text/plain"]]));
    else if ([path hasPrefix:@"/media/"]) {
        NSData *all = [NSData dataWithContentsOfFile:[folder stringByAppendingPathComponent:path.lastPathComponent]];
        NSString *range = header(head, @"Range"), *kind = [path hasSuffix:@".wav"] ? @"audio/wav" : @"video/mp4";
        kind = [NSString stringWithFormat:@"Content-Type: %@\r\nAccept-Ranges: bytes\r\n", kind];
        NSArray *ends = [[range componentsSeparatedByString:@"="].lastObject componentsSeparatedByString:@"-"];
        NSUInteger from = (NSUInteger)[ends[0] integerValue], to = [ends.lastObject length] ? (NSUInteger)[ends.lastObject integerValue] : all.length - 1;
        to = MIN(to, all.length - 1);
        if (range && from <= to)
            reply(fd, @"206 Partial Content", [kind stringByAppendingFormat:@"Content-Range: bytes %lu-%lu/%lu\r\n", from, to, all.length],
                  [all subdataWithRange:NSMakeRange(from, to - from + 1)]);
        else
            reply(fd, @"200 OK", kind, all);
    } else
        reply(fd, @"404 Not Found", html, text(@"<p id=p>not here"));
    return YES;
}

static void
serve(void)
{
    int s = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in a = {.sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    socklen_t n = sizeof a;
    if (bind(s, (struct sockaddr *)&a, sizeof a) || listen(s, 50) || getsockname(s, (struct sockaddr *)&a, &n))
        printf("  no server\n");
    port = ntohs(a.sin_port);
    [NSThread detachNewThreadWithBlock:^{
        for (;;) {
            int fd = accept(s, NULL, NULL), on = 1;
            if (fd < 0)
                continue;
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
            [NSThread detachNewThreadWithBlock:^{
                for (BOOL more = YES; more;)
                    @autoreleasepool { more = answer(fd); }
                close(fd);
            }];
        }
    }];
}

static void
load(WKWebView *v, Page *page, NSString *path)
{
    printf(" %s\n", path.UTF8String);
    page.finished = 0;
    [v loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d%@", port, path]]]];
    wait_for(page, 1);
}

static void
http(Page *page)
{
    serve();
    WKWebView *v = make(page);
    NSString *said = @"document.getElementById('p').textContent";
    load(v, page, @"/page");
    say(v, @"let i = document.getElementById('i'); [document.title, served, getComputedStyle(document.getElementById('p')).color, i.naturalWidth + 'x' + i.naturalHeight, document.cookie].join(' / ')");
    load(v, page, @"/cookies");
    say(v, said);
    __block BOOL done = NO;
    [v.configuration.websiteDataStore.httpCookieStore getAllCookies:^(NSArray<NSHTTPCookie *> *all) {
        for (NSHTTPCookie *c in [all sortedArrayUsingDescriptors:@[ [NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES] ]])
            printf("  kept: %s=%s, script may %s\n", c.name.UTF8String, c.value.UTF8String, c.HTTPOnly ? "not see it" : "see it");
        done = YES;
    }];
    spin(10, ^{ return done; });
    load(v, page, @"/moved");
    printf("  at %s\n", v.URL.path.UTF8String);
    load(v, page, @"/missing");
    say(v, said);
    load(v, page, @"/secret");
    say(v, said);
    load(v, page, @"/page");
    done = NO;
    [v callAsyncJavaScript:@"let r = await fetch('/json'), j = await r.json(), x = new XMLHttpRequest(); x.open('GET', '/missing', false); x.send();"
                            "return [r.status, r.headers.get('X-Said'), j.a[1], x.status].join(' ')"
                 arguments:@{} inFrame:nil inContentWorld:WKContentWorld.pageWorld
         completionHandler:^(id r, NSError *e) { printf("  fetched %s\n", [r ?: e description].UTF8String); done = YES; }];
    spin(15, ^{ return done; });
    page.finished = 0;
    say(v, @"let f = document.createElement('form'); f.method = 'post'; f.action = '/form'; f.innerHTML = '<input name=n value=\"a b&\u00e9\">'; document.body.append(f); f.submit(), 1");
    wait_for(page, 1);
    say(v, said);
    int was = port;
    port = 1; /* (a port browsers refuse to open) */
    load(v, page, @"/refused");
    port = was;
}

/* One view, so one network session: its page, what it says of the connection, and more requests on it. */
static void
tls_page(Page *page, int at, NSString *host, NSString *path, BOOL more)
{
    WKWebView *v = make(page);
    page.finished = 0;
    page.askedToTrust = NO;
    [v loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"https://%@:%d%@", host, at, path]]]];
    wait_for(page, 1);
    printf("  asked about the certificate %d, secure only %d, trust %d\n", page.askedToTrust, v.hasOnlySecureContent, v.serverTrust != NULL);
    if (!more)
        return;
    say(v, @"document.body.textContent.trim()");
    say(v, @"performance.getEntriesByType('navigation')[0].nextHopProtocol + ', secure ' + isSecureContext");
    __block BOOL done = NO;
    [v callAsyncJavaScript:@"let all = await Promise.all(['/big', '/hello', '/missing', '/empty'].map(async p => { let r = await fetch(p); return r.status + ' ' + (await r.arrayBuffer()).byteLength; }));"
                            "return all.join(', ')"
                 arguments:@{} inFrame:nil inContentWorld:WKContentWorld.pageWorld
         completionHandler:^(id r, NSError *e) { printf("  fetched %s\n", [r ?: e.userInfo[@"WKJavaScriptExceptionMessage"] description].UTF8String); done = YES; }];
    if (!spin(60, ^{ return done; }))
        printf("  no answer after 60 seconds\n");
}

static void
tls(Page *page)
{
    int at = http2_test_server_start();
    printf(" refused\n");
    page.trusts = NO;
    tls_page(page, at, @"localhost", @"/hello", NO);
    tls_page(page, at, @"127.0.0.1", @"/hello", NO);
    printf(" HTTP/2\n");
    page.trusts = YES;
    tls_page(page, at, @"localhost", @"/hello", YES);
    printf(" HTTP/1.1\n");
    http2_test_server_offer(0);
    tls_page(page, at, @"localhost", @"/hello", YES);
    page.trusts = NO;
}

static void
saved(Page *page, NSString *name)
{
    if (!spin(60, ^{ return (BOOL)(page.saved > 0); }))
        printf("  no end of the download\n");
    page.saved = 0;
    NSData *d = [NSData dataWithContentsOfFile:[folder stringByAppendingPathComponent:name]];
    printf("  %s: %ld bytes, %s\n", name.UTF8String, d ? (long)d.length : -1L,
           d.length < 50 ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding].UTF8String : "many");
}

static void
downloads(Page *page)
{
    if (!port)
        serve();
    WKWebView *v = make(page);
    load(v, page, @"/page");
    printf(" a response to keep\n");
    page.quietRefusal = YES;
    page.finished = 0;
    [v loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/saved", port]]]];
    saved(page, @"a file.bin");
    spin(15, ^{ return (BOOL)(page.refused > 0); });
    printf("  the navigation was refused %ld time\n", page.refused);
    printf(" a link that says so\n");
    say(v, @"document.body.insertAdjacentHTML('beforeend', '<a id=a download=\"named.json\" href=/json>json</a>'), setTimeout(() => document.getElementById('a').click(), 300), 1");
    saved(page, @"named.json");
    printf(" made by the page\n");
    say(v, @"let a = document.createElement('a'); a.download = 'made.txt'; a.href = URL.createObjectURL(new Blob(['from a blob'], {type: 'text/plain'})); setTimeout(() => a.click(), 300), 1");
    saved(page, @"made.txt");
    printf(" by the app\n");
    [v startDownloadUsingRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/json", port]]]
               completionHandler:^(WKDownload *d) { d.delegate = page; }];
    saved(page, @"json.json");
    printf(" stopped half way, and gone on with\n");
    __block WKDownload *slow;
    [v startDownloadUsingRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/slow", port]]]
               completionHandler:^(WKDownload *d) { d.delegate = page; slow = d; }];
    spin(30, ^{ return (BOOL)(slow.progress.completedUnitCount >= 100000); });
    printf("  %lld of %lld\n", slow.progress.completedUnitCount, slow.progress.totalUnitCount);
    __block BOOL done = NO;
    [slow cancel:^(NSData *data) { page.resume = data; done = YES; }];
    spin(15, ^{ return done; });
    printf("  may go on %d\n", page.resume != nil);
    page.saved = 0;
    if (page.resume) {
        [v resumeDownloadFromResumeData:page.resume completionHandler:^(WKDownload *d) { d.delegate = page; }];
        saved(page, @"slow");
    }
}

/* a view in a window that is never shown, for clicks */
static WKWebView *
windowed(Page *page, NSString *path, NSString *source)
{
    ends = 0;
    page.finished = 0;
    WKWebView *v = make(page);
    [v setFrame:NSMakeRect(0, 0, 400, 300)];
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 400, 300) styleMask:NSWindowStyleMaskTitled
                                                backing:NSBackingStoreBuffered defer:NO];
    w.releasedWhenClosed = NO;
    page.window = w; /* (a view doesn't keep its window) */
    [w.contentView addSubview:v];
    [w makeFirstResponder:v];
    if (!port)
        serve();
    [v loadHTMLString:source baseURL:[NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d%@", port, path]]];
    wait_for(page, 1);
    return v;
}

static void
files(Page *page)
{
    NSURL *first = [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:@"first.txt"]], *second = [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:@"second.png"]];
    [@"in the first" writeToURL:first atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    [@"12345" writeToURL:second atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    page.quiet = YES;
    WKWebView *v = windowed(page, @"/", @"<!DOCTYPE html><meta charset=utf-8><form method=post enctype=multipart/form-data action=/upload><p><input id=one name=one type=file></p>"
        "<p><input id=many name=many type=file multiple></p></form><script>for (let i of document.querySelectorAll('input')) {"
        "i.onchange = () => i.did = 'changed'; i.addEventListener('cancel', () => i.did = 'cancelled') }"
        "async function told(id) { let i = document.getElementById(id), s = []; for (let f of i.files) s.push(f.name + ' ' + f.type + ' ' + f.size + ' ' + (await f.text()).slice(0, 5));"
        "return i.did + ': ' + s.join(', ') }</script>");
    NSString *const ids[] = {@"one", @"one", @"many"};
    NSArray *const answers[] = {@[], @[ first ], @[ first, second ]};
    for (int i = 0; i < 3; i++) {
        NSString *name = ids[i];
        page.chosen = i ? answers[i] : nil;
        click(v, name, 1);
        __block BOOL done = NO;
        spin(5, ^{ return (BOOL)![script(v, [NSString stringWithFormat:@"String(document.getElementById('%@').did)", name]) isEqual:@"undefined"]; });
        [v callAsyncJavaScript:@"let t = await told(id); delete document.getElementById(id).did; return t" arguments:@{ @"id" : name } inFrame:nil
                inContentWorld:WKContentWorld.pageWorld completionHandler:^(id r, NSError *e) { printf("  %s\n", [r ?: e description].UTF8String); done = YES; }];
        spin(15, ^{ return done; });
    }
    page.finished = 0;
    say(v, @"document.forms[0].submit(), 1");
    wait_for(page, 1);
    say(v, @"document.getElementById('p').textContent");
    page.quiet = NO;
}

static void
find(Page *page)
{
    page.finished = 0;
    page.quiet = YES;
    WKWebView *v = make(page);
    [v loadHTMLString:@"<!DOCTYPE html><p id=a>Red green red</p><p id=b>blue <b>r</b>ed, caf\u00e9 \u05e9\u05dc\u05d5\u05dd</p><p style='display: none'>hidden</p>" baseURL:nil];
    wait_for(page, 1);
    const struct { __unsafe_unretained NSString *text; BOOL back, cased, wraps; } looks[] = {
        {@"red", 0, 0, 1}, {@"red", 0, 0, 1}, {@"red", 0, 0, 1}, {@"red", 0, 0, 1}, {@"red", 1, 0, 1}, {@"Red", 0, 1, 0}, {@"blue", 0, 0, 0},
        {@"Red", 0, 1, 0}, {@"cafe", 0, 0, 1}, {@"\u05e9\u05dc\u05d5\u05dd", 0, 0, 1}, {@"hidden", 0, 0, 1}, {@"purple", 0, 0, 1}};
    for (size_t i = 0; i < sizeof looks / sizeof *looks; i++) {
        WKFindConfiguration *c = [WKFindConfiguration new];
        c.backwards = looks[i].back;
        c.caseSensitive = looks[i].cased;
        c.wraps = looks[i].wraps;
        __block BOOL done = NO, found = NO;
        [v findString:looks[i].text withConfiguration:c completionHandler:^(WKFindResult *r) { found = r.matchFound; done = YES; }];
        spin(15, ^{ return done; });
        printf("  \"%s\"%s%s%s: %d, ", looks[i].text.UTF8String, looks[i].back ? " back" : "", looks[i].cased ? " cased" : "", looks[i].wraps ? " round" : "", found);
        say(v, @"var g = getSelection(), n = g.rangeCount ? g.getRangeAt(0) : null; n ? JSON.stringify(g.toString()) + ' in ' + "
               "(n.startContainer.nodeType == 3 ? n.startContainer.parentElement : n.startContainer).closest('p')?.id + ' at ' + n.startOffset : 'no selection'");
    }
    page.quiet = NO;
}

/* the pages of a PDF, and which of four parts of the first are dark */
static void
pages(NSData *data)
{
    CGDataProviderRef from = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
    CGPDFDocumentRef pdf = data ? CGPDFDocumentCreateWithProvider(from) : NULL;
    size_t n = pdf ? CGPDFDocumentGetNumberOfPages(pdf) : 0;
    printf("  %zu pages\n", n);
    for (size_t i = 1; i <= n && i <= 3; i++) {
        CGPDFPageRef one = CGPDFDocumentGetPage(pdf, i);
        CGRect box = CGPDFPageGetBoxRect(one, kCGPDFMediaBox);
        size_t w = 60, h = 80;
        unsigned char pixels[60 * 80];
        memset(pixels, 255, sizeof pixels);
        CGColorSpaceRef gray = CGColorSpaceCreateDeviceGray();
        CGContextRef c = CGBitmapContextCreate(pixels, w, h, 8, w, gray, (CGBitmapInfo)kCGImageAlphaNone);
        CGContextSetGrayFillColor(c, 1, 1);
        CGContextFillRect(c, CGRectMake(0, 0, w, h));
        CGContextScaleCTM(c, w / box.size.width, h / box.size.height);
        CGContextTranslateCTM(c, -box.origin.x, -box.origin.y);
        CGContextDrawPDFPage(c, one);
        CGContextRelease(c);
        CGColorSpaceRelease(gray);
        printf("  page %zu, %gx%g:\n", i, box.size.width, box.size.height);
        for (size_t y = 0; y < h; y += 10) {
            printf("    ");
            for (size_t x = 0; x < w; x += 10) {
                int sum = 0;
                for (size_t k = 0; k < 100; k++)
                    sum += pixels[(y + k / 10) * w + x + k % 10];
                printf("%c", sum < 6000 ? '#' : sum < 20000 ? '+' : '.');
            }
            printf("\n");
        }
    }
    CGPDFDocumentRelease(pdf);
    CGDataProviderRelease(from);
}

@interface Printed : NSObject
@property int result;
@end
@implementation Printed
- (void)printOperation:(NSPrintOperation *)o ran:(BOOL)ok info:(void *)info { self.result = ok ? 1 : -1; }
@end

static void
print(Page *page)
{
    page.quiet = YES;
    WKWebView *v = windowed(page, @"/", @"<!DOCTYPE html><style>@media print { .screen { display: none } } @page { margin: 0 } body { margin: 0 }"
        "div { break-inside: avoid; print-color-adjust: exact }</style>"
        "<div class=screen style='height: 200px; background: red'></div><div style='height: 300px; background: black'></div>"
        "<div style='break-before: page; margin-left: 50%; height: 200px; background: black'></div>");
    printf(" as a PDF\n");
    __block BOOL done = NO;
    [v createPDFWithConfiguration:nil completionHandler:^(NSData *d, NSError *e) {
        if (e)
            printf("  %s\n", e.description.UTF8String);
        pages(d);
        done = YES;
    }];
    if (!spin(30, ^{ return done; }))
        printf("  no PDF\n");
    printf(" printed to a file\n");
    NSURL *file = [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:@"printed.pdf"]];
    NSPrintInfo *info = [[NSPrintInfo alloc] initWithDictionary:@{ NSPrintJobDisposition : NSPrintSaveJob, NSPrintJobSavingURL : file }];
    info.paperSize = NSMakeSize(600, 800);
    info.leftMargin = info.rightMargin = info.topMargin = info.bottomMargin = 0;
    NSPrintOperation *o = [v printOperationWithPrintInfo:info];
    o.showsPrintPanel = o.showsProgressPanel = NO;
    o.view.frame = NSMakeRect(0, 0, 600, 800);
    Printed *told = [Printed new];
    [o runOperationModalForWindow:v.window delegate:told didRunSelector:@selector(printOperation:ran:info:) contextInfo:NULL];
    spin(60, ^{ return (BOOL)(told.result != 0); });
    printf("  ran %d\n", told.result);
    pages([NSData dataWithContentsOfURL:file]);
    page.quiet = NO;
}

/* two seconds of silence at 8000 Hz */
static void
write_sound(void)
{
    const uint32_t head[] = {'FFIR', 36 + 32000, 'EVAW', ' tmf', 16, 1 << 16 | 1, 8000, 16000, 16 << 16 | 2, 'atad', 32000};
    NSMutableData *d = [NSMutableData dataWithBytes:head length:sizeof head];
    [d increaseLengthBy:32000];
    [d writeToFile:[folder stringByAppendingPathComponent:@"two.wav"] atomically:YES];
}

/* two seconds of video, red and then blue, 160 by 90 */
static BOOL
write_video(void)
{
    NSURL *to = [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:@"two.mp4"]];
    AVAssetWriter *w = [AVAssetWriter assetWriterWithURL:to fileType:AVFileTypeMPEG4 error:NULL];
    AVAssetWriterInput *in = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo
        outputSettings:@{ AVVideoCodecKey : AVVideoCodecTypeH264, AVVideoWidthKey : @160, AVVideoHeightKey : @96 }];
    AVAssetWriterInputPixelBufferAdaptor *frames = [AVAssetWriterInputPixelBufferAdaptor assetWriterInputPixelBufferAdaptorWithAssetWriterInput:in
        sourcePixelBufferAttributes:@{ (id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA) }];
    w.shouldOptimizeForNetworkUse = YES;
    [w addInput:in];
    [w startWriting];
    [w startSessionAtSourceTime:kCMTimeZero];
    for (int i = 0; i < 20; i++) {
        spin(10, ^{ return in.readyForMoreMediaData; });
        CVPixelBufferRef frame = NULL;
        CVPixelBufferCreate(NULL, 160, 96, kCVPixelFormatType_32BGRA, (__bridge CFDictionaryRef)@{ (id)kCVPixelBufferIOSurfacePropertiesKey : @{} }, &frame);
        CVPixelBufferLockBaseAddress(frame, 0);
        for (size_t y = 0; y < 96; y++) {
            uint32_t *row = (uint32_t *)((char *)CVPixelBufferGetBaseAddress(frame) + y * CVPixelBufferGetBytesPerRow(frame));
            for (size_t x = 0; x < 160; x++)
                row[x] = i < 10 ? 0xffff0000 : 0xff0000ff;
        }
        CVPixelBufferUnlockBaseAddress(frame, 0);
        [frames appendPixelBuffer:frame withPresentationTime:CMTimeMake(i, 10)];
        CVPixelBufferRelease(frame);
    }
    [in markAsFinished];
    [w endSessionAtSourceTime:CMTimeMake(2, 1)];
    __block BOOL done = NO;
    [w finishWritingWithCompletionHandler:^{ done = YES; }];
    spin(20, ^{ return done; });
    return w.status == AVAssetWriterStatusCompleted;
}

static void
media(Page *page)
{
    page.quiet = YES;
    write_sound();
    printf("  a video was made: %d\n", write_video());
    WKWebView *v = windowed(page, @"/", @"<!DOCTYPE html><body style='margin: 0'><video id=video width=160 height=96 muted playsinline></video><audio id=audio></audio><script>"
        "function until(e, name) { return new Promise((yes, no) => { e.addEventListener(name, yes, {once: true}); e.addEventListener('error', () => no(new Error("
        "'error ' + e.error?.code + ' waiting for ' + name)), {once: true}); setTimeout(() => no(new Error('no ' + name + ', ready ' + e.readyState + ', network ' + e.networkState)), 20000) }) }"
        "async function open(e, src) { e.src = src; e.load(); await until(e, 'loadeddata'); return e.duration.toFixed(1) + ' s, ' + e.videoWidth + 'x' + e.videoHeight }"
        "function middle(e) { let c = document.createElement('canvas'); c.width = 160; c.height = 96; let x = c.getContext('2d'); x.drawImage(e, 0, 0);"
        "let d = x.getImageData(80, 48, 1, 1).data; return d[0] > 150 && d[2] < 100 ? 'red' : d[2] > 150 && d[0] < 100 ? 'blue' : [...d].join() }"
        "async function seek(e, t) { let w = until(e, 'seeked'); e.currentTime = t; await w; return e.currentTime.toFixed(1) }"
        "async function play(e) { let w = until(e, 'ended'); await e.play(); let p = e.paused; await w; return 'paused ' + p + ', then ended ' + e.ended + ' at ' + e.currentTime.toFixed(1) }"
        "</script>");
    say(v, @"['video/mp4; codecs=\"avc1.42E01E, mp4a.40.2\"', 'audio/mpeg', 'audio/wav', 'video/nothing'].map(t => t.split(';')[0] + ' ' + (document.createElement('video').canPlayType(t) || 'no')).join(', ')");
    for (NSString *s in @[ @"await open(audio, '/media/two.wav')", @"await seek(audio, 1.5)", @"(audio.volume = 0, await play(audio))", @"await open(video, '/media/two.mp4')",
                           @"middle(video)", @"await seek(video, 1.5) + ' ' + middle(video)", @"await seek(video, .5) + ' ' + middle(video)", @"await play(video)",
                           @"await open(document.createElement('video'), '/media/none.mp4')" ]) {
        __block BOOL done = NO;
        printf("  %s: ", s.UTF8String);
        [v callAsyncJavaScript:[@"return " stringByAppendingString:s] arguments:@{} inFrame:nil inContentWorld:WKContentWorld.pageWorld
             completionHandler:^(id r, NSError *e) { printf("%s\n", [r ?: e.userInfo[@"WKJavaScriptExceptionMessage"] ?: e description].UTF8String); done = YES; }];
        if (!spin(60, ^{ return done; }))
            printf("no answer\n");
    }
    page.quiet = NO;
}

static void
trusted(Page *page)
{
    if (![[NSFileManager defaultManager] fileExistsAtPath:@"/System/Library/Finch"]) {
        printf(" not on macOS: it changes whom the computer trusts\n");
        return;
    }
    NSString *root = [folder stringByAppendingPathComponent:@"root.pem"];
    http2_test_server_add_root(root.fileSystemRepresentation);
    int at = http2_test_server_start();
    printf(" not trusted yet\n");
    tls_page(page, at, @"localhost", @"/hello", NO);
    NSTask *security = [NSTask launchedTaskWithLaunchPath:@"/usr/bin/security" arguments:@[ @"add-trusted-cert", @"-d", @"-r", @"trustRoot", root ]];
    [security waitUntilExit];
    if (at < 0 || security.terminationStatus) {
        printf(" can't trust the server's root\n");
        return;
    }
    page.trusts = NO;
    printf(" its name\n");
    tls_page(page, at, @"localhost", @"/hello", YES);
    printf(" not its name\n");
    tls_page(page, at, @"127.0.0.1", @"/hello", NO);
    printf(" without its issuer's certificate\n");
    if (!port)
        serve();
    if (!http2_test_server_leave_out_issuer([folder stringByAppendingPathComponent:@"issuer.der"].fileSystemRepresentation,
                                            [NSString stringWithFormat:@"http://127.0.0.1:%d/issuer.der", port].UTF8String))
        printf("  no such certificate\n");
    tls_page(page, at, @"localhost", @"/hello", YES);
    printf(" and nowhere to get it\n");
    if (!http2_test_server_leave_out_issuer([folder stringByAppendingPathComponent:@"issuer.der"].fileSystemRepresentation, "http://127.0.0.1:9/none"))
        printf("  no such certificate\n");
    tls_page(page, at, @"localhost", @"/hello", NO);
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
        if (wanted(@"colors")) {
            /* a page that sets none: the standard ones, whatever theme Finch draws in */
            page.finished = 0;
            [v loadHTMLString:@"<p id=p>text<input id=i><button id=b>b</button>" baseURL:nil];
            wait_for(page, 1);
            say(v, @"getComputedStyle(p).color + ' field ' + getComputedStyle(i).color + ' on ' + getComputedStyle(i).backgroundColor + ' button ' + "
                   "getComputedStyle(b).color");
            say(v, @"['Canvas', 'CanvasText', 'Field', 'FieldText', 'ButtonText', 'GrayText', 'HighlightText'].map(c => "
                   "{ p.style.color = c; return c + ' ' + getComputedStyle(p).color }).join(', ')");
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
            /* the click comes well after the result: which is first otherwise is chance */
            say(v, @"setTimeout(() => document.getElementById('next').click(), 500), 1");
            wait_for(page, 2);
            printf("  at %s, back %d, forward %d\n", v.URL.path.UTF8String, v.canGoBack, v.canGoForward);
            [v goBack];
            wait_for(page, 3);
            printf("  at %s, back %d, forward %d\n", v.URL.path.UTF8String, v.canGoBack, v.canGoForward);
            say(v, @"location.hash = 'refused', location.hash");
        }
        if (wanted(@"dialogs")) {
            page.finished = 0;
            [v loadHTMLString:@"<p>dialogs" baseURL:nil];
            wait_for(page, 1);
            say(v, @"alert('look'), confirm('sure?') + ' ' + prompt('name', 'nobody')");
            say(v, @"window.open('finch-test://host/new', '', 'width=300') === null");
        }
        if (wanted(@"snapshots")) {
            page.quiet = YES;
            page.finished = 0;
            [v loadHTMLString:@"<!DOCTYPE html><body style='margin: 0; background: white'><div style='display: flex; height: 100px'>"
                               "<div style='width: 100px; background: red'></div><div style='width: 100px; background: blue'></div></div>"
                               "<div style='width: 200px; height: 100px; background: linear-gradient(90deg, lime 50%, black 50%)'></div>"
                      baseURL:nil];
            wait_for(page, 1);
            snapshot(v, CGRectMake(0, 0, 200, 100), nil);
            snapshot(v, CGRectMake(0, 100, 200, 100), nil);
            snapshot(v, CGRectMake(100, 0, 200, 100), @50);
            snapshot(v, CGRectNull, nil);
            page.quiet = NO;
        }
        if (wanted(@"input"))
            input(page);
        if (wanted(@"http"))
            http(page);
        if (wanted(@"tls"))
            tls(page);
        if (wanted(@"downloads"))
            downloads(page);
        if (wanted(@"files"))
            files(page);
        if (wanted(@"find"))
            find(page);
        if (wanted(@"print"))
            print(page);
        if (wanted(@"media"))
            media(page);
        if ([steps containsObject:@"trusted"]) {
            printf("trusted\n");
            trusted(page);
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
