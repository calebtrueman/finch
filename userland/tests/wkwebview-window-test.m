/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * An app with a WKWebView in a window on screen, for finch-app-test to drive: its page tells of the clicks, typing
 * and scrolling that reach it through the window server. Finch-only; the steps are in tools/vm/wkwebview-window.sh.
 */
#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>

@interface Controller : NSObject <NSApplicationDelegate, WKNavigationDelegate, WKScriptMessageHandler>
@end

static NSString *const page =
    @"<!DOCTYPE html><meta charset=utf-8><title>WebKit on Finch</title><style>"
     "body { margin: 0; font: 15px system-ui; height: 1600px; } h1 { font: 600 26px system-ui; margin: 18px 24px 4px; } p { margin: 4px 24px; }"
     "button, input { position: absolute; top: 120px; height: 28px; box-sizing: border-box; } #press { left: 24px; width: 100px; } #name { left: 140px; width: 200px; }"
     "#check { left: 360px; width: 20px; } #box { position: absolute; left: 24px; top: 170px; width: 180px; height: 110px; border-radius: 16px;"
     "background: linear-gradient(135deg, #3b82f6, #a855f7); box-shadow: 0 6px 18px #0005; } #box:hover { background: #16a34a; }"
     "#words { position: absolute; left: 230px; top: 170px; width: 300px; } #low { position: absolute; left: 24px; top: 700px; width: 200px; height: 60px; background: #f97316; }"
     "canvas { position: absolute; left: 24px; top: 300px; }</style>"
     "<h1>WebKit on Finch</h1><p>A page in its own process, <a href='#low' id=link>with a link</a>.</p>"
     "<button id=press>Press</button><input id=name placeholder='Your name'><input type=checkbox id=check><div id=box></div>"
     "<div id=words>Text wraps in its column, <b>bold</b>, <i>italic</i>, and <code>code</code>; שלום and مرحبا go the other way.</div>"
     "<canvas id=c width=520 height=90></canvas><div id=low></div><script>"
     "let say = (...a) => webkit.messageHandlers.test.postMessage(a.join(' '));"
     "for (let t of ['mousedown', 'click', 'change', 'focusin']) addEventListener(t, e => say(t, e.target.id || e.target.localName, e.isTrusted), true);"
     "document.getElementById('box').onmouseenter = () => say('over the box');"
     "document.getElementById('name').oninput = e => say('typed', JSON.stringify(e.target.value));"
     "let still; onscroll = () => { clearTimeout(still); still = setTimeout(() => say('scrolled', scrollY > 0 ? 'down' : 'to the top'), 700); };"
     "let g = document.getElementById('c').getContext('2d'); for (let i = 0; i < 26; i++) { g.fillStyle = `hsl(${i * 14} 80% 55%)`; g.beginPath(); g.arc(14 + i * 19, 45 + 30 * Math.sin(i / 3), 9, 0, 7); g.fill(); }"
     "</script>";

@implementation Controller {
    NSWindow *window;
}
- (void)applicationDidFinishLaunching:(NSNotification *)n
{
    WKWebViewConfiguration *c = [WKWebViewConfiguration new];
    c.websiteDataStore = [WKWebsiteDataStore nonPersistentDataStore];
    [c.userContentController addScriptMessageHandler:self name:@"test"];
    window = [[NSWindow alloc] initWithContentRect:NSMakeRect(80, 200, 580, 420)
                                         styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable
                                           backing:NSBackingStoreBuffered defer:NO];
    window.title = @"Web page";
    WKWebView *v = [[WKWebView alloc] initWithFrame:window.contentView.bounds configuration:c];
    v.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    v.navigationDelegate = self;
    [window.contentView addSubview:v];
    [window makeKeyAndOrderFront:nil];
    [window makeFirstResponder:v];
    [NSApp activateIgnoringOtherApps:YES];
    [v loadHTMLString:page baseURL:nil];
}
- (void)webView:(WKWebView *)v didFinishNavigation:(WKNavigation *)n { printf("loaded %s\n", v.title.UTF8String); }
- (void)webView:(WKWebView *)v didFailProvisionalNavigation:(WKNavigation *)n withError:(NSError *)e { printf("failed: %s\n", e.description.UTF8String); }
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)v { printf("the web process ended\n"); }
- (void)userContentController:(WKUserContentController *)u didReceiveScriptMessage:(WKScriptMessage *)m { printf("page: %s\n", [m.body description].UTF8String); }
@end

int
main(void)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        static Controller *controller;
        controller = [Controller new];
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        NSApp.delegate = controller;
        [NSApp run];
    }
    return 0;
}
