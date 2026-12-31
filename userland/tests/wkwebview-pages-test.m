/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What ordinary sites use, with JavaScript on: wkwebview-pages-test.js has the checks, which run one at a time in a page
 * from a server on the loopback interface, in a view of an unshown window, and their answers are printed. The data store
 * is in memory. Nothing is asked of the user, and nothing leaves the Mac.
 *
 *   finch-wkwebview-pages-test wkwebview-pages-test.js FONT.ttf [CHECK...]
 */
#import <AVFoundation/AVFoundation.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <AppKit/AppKit.h>
#import <CommonCrypto/CommonDigest.h>
#import <WebKit/WebKit.h>
#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>
#include <zlib.h>

@interface _WKFeature : NSObject
@property (nonatomic, readonly, copy) NSString *key;
@end
@interface WKPreferences (Private)
+ (NSArray<_WKFeature *> *)_features;
- (void)_setEnabled:(BOOL)value forFeature:(_WKFeature *)feature;
@end

static int ports[2];
static NSData *font;
static NSString *checks;
static _Atomic int counted;
static NSString *beacon;

/* --- the server --- */

static BOOL
all(int fd, NSData *d)
{
    const char *p = d.bytes;
    size_t left = d.length;
    for (ssize_t w; left && (w = write(fd, p, left)) > 0; p += w)
        left -= (size_t)w;
    return !left;
}

static NSData *utf8(NSString *s) { return [s dataUsingEncoding:NSUTF8StringEncoding]; }

static NSData *
picture(void)
{
    NSBitmapImageRep *b = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:4 pixelsHigh:4 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
                                                              colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:16 bitsPerPixel:32];
    for (int i = 0; i < 64; i++)
        b.bitmapData[i] = (unsigned char[]){0, 255, 0, 255}[i % 4];
    return [b representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
}

/* half a second, 8000 a second, 16 bits */
static NSData *
tone(void)
{
    enum { N = 4000 };
    NSMutableData *d = [NSMutableData dataWithBytes:"RIFF" length:4];
    uint32_t head[] = {36 + N * 2, 0x45564157, 0x20746d66, 16, 1 | 1 << 16, 8000, 16000, 2 | 16 << 16, 0x61746164, N * 2};
    [d appendBytes:head length:sizeof head];
    for (int i = 0; i < N; i++) {
        int16_t v = (int16_t)(8000 * sin(i * 2 * M_PI * 440 / 8000));
        [d appendBytes:&v length:2];
    }
    return d;
}

static NSData *
gzipped(NSData *d)
{
    NSMutableData *out = [NSMutableData dataWithLength:d.length + 100];
    z_stream z = {.next_in = (Bytef *)d.bytes, .avail_in = (uInt)d.length, .next_out = out.mutableBytes, .avail_out = (uInt)out.length};
    deflateInit2(&z, 9, Z_DEFLATED, 31, 8, Z_DEFAULT_STRATEGY);
    deflate(&z, Z_FINISH);
    out.length = z.total_out;
    deflateEnd(&z);
    return out;
}

/* RFC 6455, as much of it as an echo needs */
static void
web_socket(int fd, NSString *key)
{
    unsigned char digest[CC_SHA1_DIGEST_LENGTH];
    NSData *k = utf8([key stringByAppendingString:@"258EAFA5-E914-47DA-95CA-C5AB0DC85B11"]);
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    CC_SHA1(k.bytes, (CC_LONG)k.length, digest);
#pragma clang diagnostic pop
    all(fd, utf8([NSString stringWithFormat:@"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Protocol: chat\r\nSec-WebSocket-Accept: %@\r\n\r\n",
                                            [[NSData dataWithBytes:digest length:sizeof digest] base64EncodedStringWithOptions:0]]));
    BOOL (^take)(void *, size_t) = ^(void *to, size_t n) {
        for (ssize_t r; n && (r = read(fd, to, n)) > 0; to = (char *)to + r)
            n -= (size_t)r;
        return (BOOL)!n;
    };
    NSMutableData *message = [NSMutableData data];
    for (unsigned char h[2], kind = 0; take(h, 2);) {
        uint64_t n = h[1] & 127;
        unsigned char more[8], mask[4];
        if (n > 125) {
            size_t size = n == 126 ? 2 : 8;
            take(more, size);
            n = 0;
            for (size_t i = 0; i < size; i++)
                n = n << 8 | more[i];
        }
        take(mask, 4);
        NSMutableData *part = [NSMutableData dataWithLength:n];
        take(part.mutableBytes, n);
        for (uint64_t i = 0; i < n; i++)
            ((unsigned char *)part.mutableBytes)[i] ^= mask[i % 4];
        if (h[0] & 15)
            kind = h[0] & 15;
        [message appendData:part];
        if (!(h[0] & 128))
            continue;
        NSMutableData *out = [NSMutableData data];
        n = message.length;
        unsigned char head[10] = {(unsigned char)(128 | kind), (unsigned char)(n < 126 ? n : n < 65536 ? 126 : 127)};
        int size = n < 126 ? 0 : n < 65536 ? 2 : 8;
        for (int i = 0; i < size; i++)
            head[2 + i] = (unsigned char)(n >> 8 * (size - 1 - i));
        [out appendBytes:head length:(NSUInteger)(2 + size)];
        [out appendData:message];
        all(fd, out);
        [message setLength:0];
        if (kind == 8)
            return;
    }
}

/* Four seconds of pictures (a second each of red, green, blue and white) and of sound, in segments of a second as video
   sites have them: the header first. */
static NSMutableArray<NSData *> *stream_pictures, *stream_sound;

@interface Segments : NSObject <AVAssetWriterDelegate> {
@public
    NSMutableArray<NSData *> *parts;
}
@end
@implementation Segments
- (void)assetWriter:(AVAssetWriter *)w didOutputSegmentData:(NSData *)d segmentType:(AVAssetSegmentType)type { [parts addObject:d]; }
@end

static CMSampleBufferRef
quiet(int k)
{
    AudioStreamBasicDescription a = {44100, kAudioFormatLinearPCM, kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, 4, 1, 4, 2, 16, 0};
    static CMFormatDescriptionRef f;
    if (!f)
        CMAudioFormatDescriptionCreate(NULL, &a, 0, NULL, 0, NULL, NULL, &f);
    CMBlockBufferRef b = NULL;
    CMSampleBufferRef s = NULL;
    CMBlockBufferCreateWithMemoryBlock(NULL, NULL, 4410 * 4, NULL, NULL, 0, 4410 * 4, kCMBlockBufferAssureMemoryNowFlag, &b);
    CMBlockBufferFillDataBytes(0, b, 0, 4410 * 4);
    CMAudioSampleBufferCreateReadyWithPacketDescriptions(NULL, b, f, 4410, CMTimeMake(4410 * k, 44100), NULL, &s);
    CFRelease(b);
    return s;
}

static void
make_stream(BOOL sound)
{
    Segments *to = [Segments new];
    to->parts = [NSMutableArray array];
    AVAssetWriter *w = [[AVAssetWriter alloc] initWithContentType:UTTypeMPEG4Movie];
    w.outputFileTypeProfile = AVFileTypeProfileMPEG4AppleHLS;
    w.preferredOutputSegmentInterval = CMTimeMake(1, 1);
    w.initialSegmentStartTime = kCMTimeZero;
    w.delegate = to;
    AVAssetWriterInput *in = sound
        ? [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeAudio
                                             outputSettings:@{ AVFormatIDKey : @(kAudioFormatMPEG4AAC), AVSampleRateKey : @44100, AVNumberOfChannelsKey : @2, AVEncoderBitRateKey : @64000 }]
        : [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo
                                             outputSettings:@{ AVVideoCodecKey : AVVideoCodecTypeH264, AVVideoWidthKey : @160, AVVideoHeightKey : @96,
                                                               AVVideoCompressionPropertiesKey : @{ AVVideoMaxKeyFrameIntervalKey : @10, AVVideoAllowFrameReorderingKey : @NO } }];
    AVAssetWriterInputPixelBufferAdaptor *frames = sound ? nil : [AVAssetWriterInputPixelBufferAdaptor assetWriterInputPixelBufferAdaptorWithAssetWriterInput:in
        sourcePixelBufferAttributes:@{ (id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA) }];
    [w addInput:in];
    [w startWriting];
    [w startSessionAtSourceTime:kCMTimeZero];
    for (int i = 0; i < 40; i++) {
        for (int tries = 0; tries < 1000 && !in.readyForMoreMediaData; tries++)
            usleep(10000);
        if (sound) {
            CMSampleBufferRef s = quiet(i);
            [in appendSampleBuffer:s];
            CFRelease(s);
            continue;
        }
        static const uint32_t colors[] = {0xffff0000, 0xff00ff00, 0xff0000ff, 0xffffffff};
        CVPixelBufferRef frame = NULL;
        CVPixelBufferCreate(NULL, 160, 96, kCVPixelFormatType_32BGRA, (__bridge CFDictionaryRef)@{ (id)kCVPixelBufferIOSurfacePropertiesKey : @{} }, &frame);
        CVPixelBufferLockBaseAddress(frame, 0);
        for (size_t y = 0; y < 96; y++)
            memset_pattern4((char *)CVPixelBufferGetBaseAddress(frame) + y * CVPixelBufferGetBytesPerRow(frame), &colors[i / 10], 640);
        CVPixelBufferUnlockBaseAddress(frame, 0);
        [frames appendPixelBuffer:frame withPresentationTime:CMTimeMake(i, 10)];
        CVPixelBufferRelease(frame);
    }
    [in markAsFinished];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [w finishWritingWithCompletionHandler:^{ dispatch_semaphore_signal(done); }];
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC));
    printf("%s in %lu parts\n", sound ? "sound" : "pictures", (unsigned long)to->parts.count);
    if (sound)
        stream_sound = to->parts;
    else
        stream_pictures = to->parts;
}

static void
answer(int fd, BOOL other)
{
    NSMutableData *in = [NSMutableData data];
    NSData *end = utf8(@"\r\n\r\n");
    char b[16384];
    NSRange head = {NSNotFound, 0};
    for (ssize_t n; head.location == NSNotFound && (n = read(fd, b, sizeof b)) > 0;) {
        [in appendBytes:b length:(NSUInteger)n];
        head = [in rangeOfData:end options:0 range:NSMakeRange(0, in.length)];
    }
    if (head.location == NSNotFound)
        return;
    NSArray *lines = [[[NSString alloc] initWithData:[in subdataWithRange:NSMakeRange(0, head.location)] encoding:NSISOLatin1StringEncoding] componentsSeparatedByString:@"\r\n"];
    NSArray *first = [lines[0] componentsSeparatedByString:@" "];
    NSMutableDictionary *said = [NSMutableDictionary dictionary];
    for (NSString *line in lines) {
        NSRange colon = [line rangeOfString:@": "];
        if (colon.length)
            said[[line substringToIndex:colon.location].lowercaseString] = [line substringFromIndex:NSMaxRange(colon)];
    }
    NSMutableData *body = [[in subdataWithRange:NSMakeRange(NSMaxRange(head), in.length - NSMaxRange(head))] mutableCopy];
    for (ssize_t n; (NSInteger)body.length < [said[@"content-length"] integerValue] && (n = read(fd, b, sizeof b)) > 0;)
        [body appendBytes:b length:(NSUInteger)n];
    NSString *method = first[0], *path = [first[1] componentsSeparatedByString:@"?"][0], *type = @"text/plain", *extra = @"", *status = @"200 OK";
    NSData *out = nil;
    NSString *own = [NSString stringWithFormat:@"http://localhost:%d", ports[0]];
    if ([path isEqualToString:@"/socket"]) {
        web_socket(fd, said[@"sec-websocket-key"]);
        return;
    }
    if ([path isEqualToString:@"/never"]) {
        read(fd, b, 1);
        return;
    }
    if ([path isEqualToString:@"/slow"]) {
        all(fd, utf8(@"HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=x-user-defined\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n4\r\nslow\r\n"));
        usleep(300000);
        all(fd, utf8(@"3\r\nly.\r\n0\r\n\r\n"));
        return;
    }
    if ([path isEqualToString:@"/events"]) {
        all(fd, utf8(@"HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\ndata: one\n\n: a comment\nevent: named\nid: 7\ndata: two\ndata: lines\n\n"));
        usleep(100000);
        all(fd, utf8(@"data: three\n\n"));
        read(fd, b, 1);
        return;
    }
    NSDictionary *plain = @{
        @"/" : @[ @"text/html; charset=utf-8", @"<!DOCTYPE html><html lang=en><head><meta name=viewport content='width=device-width'><title>Pages</title><link rel=icon href='data:,'></head><body style='font:16px sans-serif'><h1>What pages use</h1></body></html>" ],
        @"/blank" : @[ @"text/html", @"<!DOCTYPE html><p>blank" ],
        @"/text" : @[ @"text/plain; charset=utf-8", @"plain text \u00e4" ],
        @"/json" : @[ @"application/json", @"{\"a\":\"\u00e4\",\"b\":[1,2.5,null,true]}" ],
        @"/end" : @[ @"text/plain", @"the end" ],
        @"/module.mjs" : @[ @"text/javascript", @"export const twice = n => n * 2; export const where = import.meta.url; export default 'by default';" ],
        @"/order1.js" : @[ @"text/javascript", @"(window.order = window.order || []).push('one');" ],
        @"/order2.js" : @[ @"text/javascript", @"window.order.push('two');" ],
        @"/worker.js" : @[ @"text/javascript", @"importScripts('/helper.js'); onmessage = async e => postMessage({ fib: fib(e.data.n), text: await (await fetch('/end')).text(), where: location.pathname, db: typeof indexedDB });" ],
        @"/helper.js" : @[ @"text/javascript", @"function fib(n) { return n < 2 ? n : fib(n - 1) + fib(n - 2); }" ],
        @"/worker.mjs" : @[ @"text/javascript", @"import { twice } from '/module.mjs'; onmessage = e => postMessage(twice(e.data));" ],
        @"/shared.js" : @[ @"text/javascript", @"onconnect = e => { const p = e.ports[0]; p.onmessage = m => p.postMessage('shared ' + m.data); };" ],
        @"/service.js" : @[ @"text/javascript", @"addEventListener('fetch', () => {});" ],
        @"/frame" : @[ @"text/html", @"<script>onmessage = e => parent.postMessage('got ' + e.data, '*'); parent.postMessage('ready', '*');</script>" ],
        @"/policy" : @[ @"text/html", @"<body><script nonce=yes>let l = []; addEventListener('securitypolicyviolation', e => { l.push(e.effectiveDirective); }); setTimeout(() => parent.postMessage(l.sort().join() + ' ' + window.ran, '*'), 300);</script><script>window.ran = 'inline';</script><script nonce=yes>try { eval('window.ran = 1') } catch (e) {} new Image().src = 'data:image/gif;base64,R0lGODlhAQABAAAAACw=';</script>" ],
    };
    if (plain[path]) {
        type = plain[path][0];
        out = utf8(plain[path][1]);
        if ([path isEqualToString:@"/policy"])
            extra = @"Content-Security-Policy: default-src 'self'; script-src 'nonce-yes'; img-src 'self'\r\n";
    } else if ([path isEqualToString:@"/checks.js"]) {
        type = @"text/javascript";
        out = utf8(checks);
    } else if ([path isEqualToString:@"/add.wasm"]) {
        static const unsigned char add[] = {0, 97, 115, 109, 1, 0, 0, 0, 1, 7, 1, 96, 2, 127, 127, 1, 127, 3, 2, 1, 0, 7, 7, 1, 3, 97, 100, 100, 0, 0, 10, 9, 1, 7, 0, 32, 0, 32, 1, 106, 11};
        type = @"application/wasm";
        out = [NSData dataWithBytes:add length:sizeof add];
    } else if ([path isEqualToString:@"/font.ttf"]) {
        type = @"font/ttf";
        out = font;
    } else if ([path isEqualToString:@"/pixel.png"]) {
        type = @"image/png";
        out = picture();
    } else if ([path isEqualToString:@"/tone.wav"]) {
        type = @"audio/wav";
        out = tone();
        extra = @"Accept-Ranges: bytes\r\n";
        int from = 0, to = (int)out.length - 1;
        if (sscanf([said[@"range"] UTF8String] ?: "", "bytes=%d-%d", &from, &to) >= 1) {
            status = @"206 Partial Content";
            extra = [NSString stringWithFormat:@"Accept-Ranges: bytes\r\nContent-Range: bytes %d-%d/%lu\r\n", from, to, out.length];
            out = [out subdataWithRange:NSMakeRange((NSUInteger)from, (NSUInteger)(to - from + 1))];
        }
    } else if ([path hasPrefix:@"/stream/"]) {
        NSArray<NSData *> *parts = [path containsString:@"sound"] ? stream_sound : stream_pictures;
        NSUInteger n = (NSUInteger)path.lastPathComponent.integerValue;
        out = n < parts.count ? parts[n] : nil;
        type = @"video/mp4";
    } else if ([path isEqualToString:@"/gzip"]) {
        extra = @"Content-Encoding: gzip\r\n";
        out = gzipped(utf8(@"unpacked"));
    } else if ([path isEqualToString:@"/echo"]) {
        out = [utf8([NSString stringWithFormat:@"%@ %@ %@ ", method, said[@"content-type"] ?: @"-", said[@"x-own"] ?: @"-"]) mutableCopy];
        [(NSMutableData *)out appendData:body];
    } else if ([path isEqualToString:@"/redirect"]) {
        status = @"302 Found";
        extra = @"Location: /end\r\n";
    } else if ([path isEqualToString:@"/counted"]) {
        extra = @"Cache-Control: max-age=600\r\n";
        out = utf8([NSString stringWithFormat:@"%d", ++counted]);
    } else if ([path isEqualToString:@"/beacon"]) {
        beacon = [[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding];
        status = @"204 No Content";
    } else if ([path isEqualToString:@"/beacons"]) {
        out = utf8(beacon ?: @"none");
    } else if ([path isEqualToString:@"/setcookie"]) {
        extra = @"Set-Cookie: server=3; Path=/\r\nSet-Cookie: hidden=4; HttpOnly; Path=/\r\n";
        out = utf8(@"set");
    } else if ([path isEqualToString:@"/cookies"]) {
        out = utf8(said[@"cookie"] ?: @"none");
    } else if ([path isEqualToString:@"/open"]) {
        out = utf8([method stringByAppendingString:@" allowed"]);
    } else {
        status = @"404 Not Found";
        out = utf8(@"not there");
    }
    if (other && ![path isEqualToString:@"/text"] && ![path isEqualToString:@"/pixel.png"])
        extra = [extra stringByAppendingFormat:@"Access-Control-Allow-Origin: %@\r\nAccess-Control-Allow-Credentials: true\r\nAccess-Control-Allow-Methods: PUT\r\nAccess-Control-Allow-Headers: X-Own\r\n", own];
    NSMutableData *all_of_it = [utf8([NSString stringWithFormat:@"HTTP/1.1 %@\r\nContent-Type: %@\r\n%@Content-Length: %lu\r\nConnection: close\r\n\r\n", status, type, extra, out.length]) mutableCopy];
    if (out && ![method isEqualToString:@"HEAD"])
        [all_of_it appendData:out];
    all(fd, all_of_it);
}

static void
serve(int which)
{
    int s = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in a = {.sin_len = sizeof a, .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    socklen_t n = sizeof a;
    if (bind(s, (struct sockaddr *)&a, sizeof a) || listen(s, 64) || getsockname(s, (struct sockaddr *)&a, &n))
        exit(2);
    ports[which] = ntohs(a.sin_port);
    [NSThread detachNewThreadWithBlock:^{
        for (int fd; (fd = accept(s, NULL, NULL)) >= 0;)
            [NSThread detachNewThreadWithBlock:^{
                @autoreleasepool {
                    answer(fd, which == 1);
                    shutdown(fd, SHUT_WR);
                    usleep(20000);
                    close(fd);
                }
            }];
    }];
}

/* --- the page --- */

static BOOL
spin(double seconds, BOOL (^done)(void))
{
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (!done() && end.timeIntervalSinceNow > 0)
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
    return done();
}

@interface Watcher : NSObject <WKNavigationDelegate>
@property int finished;
@property BOOL ended;
@end
@implementation Watcher
- (void)webView:(WKWebView *)v didFinishNavigation:(WKNavigation *)n { self.finished++; }
- (void)webView:(WKWebView *)v didFailProvisionalNavigation:(WKNavigation *)n withError:(NSError *)e { printf("failed: %s %ld\n", e.domain.UTF8String, (long)e.code); self.finished++; }
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)v { self.ended = YES; }
@end

int
main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        signal(SIGPIPE, SIG_IGN);
        checks = argc > 2 ? [NSString stringWithContentsOfFile:@(argv[1]) encoding:NSUTF8StringEncoding error:NULL] : nil;
        font = argc > 2 ? [NSData dataWithContentsOfFile:@(argv[2])] : nil;
        if (!checks || !font)
            return 2;
        printf("%s\n", [NSBundle bundleForClass:[WKWebView class]].bundlePath.UTF8String);
        make_stream(NO), make_stream(YES);
        serve(0);
        serve(1);
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        WKWebViewConfiguration *c = [WKWebViewConfiguration new];
        c.websiteDataStore = [WKWebsiteDataStore nonPersistentDataStore];
        NSArray *off = [[NSProcessInfo processInfo].environment[@"FINCH_WEBVIEW_OFF"] componentsSeparatedByString:@","];
        for (_WKFeature *feature in off ? [WKPreferences _features] : nil)
            if ([off containsObject:feature.key])
                [c.preferences _setEnabled:NO forFeature:feature];
        WKWebView *v = [[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, 800, 600) configuration:c];
        Watcher *watcher = [Watcher new];
        v.navigationDelegate = watcher;
        NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 800, 600) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
        w.releasedWhenClosed = NO;
        [w.contentView addSubview:v];
        /* (a page that isn't seen doesn't animate; in the VM it may be) */
        if (getenv("FINCH_PAGES_SHOWN"))
            [w orderFrontRegardless];
        BOOL (^open)(void) = ^{
            watcher.finished = 0;
            watcher.ended = NO;
            [v loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"http://localhost:%d/", ports[0]]]]];
            if (!spin(60, ^{ return (BOOL)(watcher.finished > 0 || watcher.ended); }) || watcher.ended)
                return NO;
            __block BOOL ready = NO;
            NSString *source = [NSString stringWithFormat:@"window.OTHER = 'http://127.0.0.1:%d';\n%@\nwindow.checks = checks; Object.keys(checks).join()", ports[1], checks];
            [v evaluateJavaScript:source completionHandler:^(id value, NSError *error) {
                if (error)
                    printf("the checks: %s, line %ld\n", [error.userInfo[@"WKJavaScriptExceptionMessage"] UTF8String], [error.userInfo[@"WKJavaScriptExceptionLineNumber"] integerValue]);
                ready = value != nil;
            }];
            return spin(20, ^{ return ready; });
        };
        if (!open()) {
            printf("the page didn't load\n");
            return 1;
        }
        NSMutableArray *names = [NSMutableArray array];
        for (int i = 3; i < argc; i++)
            [names addObject:@(argv[i])];
        if (!names.count) {
            NSRegularExpression *r = [NSRegularExpression regularExpressionWithPattern:@"^    async (\\w+)\\(\\)" options:NSRegularExpressionAnchorsMatchLines error:NULL];
            for (NSTextCheckingResult *m in [r matchesInString:checks options:0 range:NSMakeRange(0, checks.length)])
                [names addObject:[checks substringWithRange:[m rangeAtIndex:1]]];
            /* (those that sound are run by name: macOS's would be heard) */
            for (NSString *list in @[ @"const missing = [", @"const sounding = [" ]) {
                NSUInteger from = NSMaxRange([checks rangeOfString:list]);
                NSUInteger to = [checks rangeOfString:@"];" options:0 range:NSMakeRange(from, checks.length - from)].location;
                for (NSString *name in [[checks substringWithRange:NSMakeRange(from, to - from)] componentsSeparatedByString:@", "])
                    [names removeObject:[name stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"'"]]];
            }
        }
        double patience = getenv("FINCH_TEST_TICK") ? 40 : 5; /* (the VM is slow) */
        for (NSString *name in names) {
            __block NSString *said = nil;
            [v callAsyncJavaScript:@"try { return String(await Promise.race([checks[name](), new Promise((y, n) => setTimeout(() => n(new Error('no answer')), patience * 1000))])); } catch (e) { return 'threw ' + e; }"
                         arguments:@{ @"name" : name, @"patience" : @(patience) } inFrame:nil inContentWorld:WKContentWorld.pageWorld completionHandler:^(id value, NSError *error) {
                said = value ? [value description] : [NSString stringWithFormat:@"error %ld %@", (long)error.code, error.userInfo[@"WKJavaScriptExceptionMessage"] ?: @""];
            }];
            spin(patience + 15, ^{ return (BOOL)(said || watcher.ended); });
            printf("%s: %s\n", name.UTF8String, watcher.ended ? "the web process ended" : (said ?: @"nothing").UTF8String);
            /* a page that ended, hangs or went somewhere is opened again */
            if ((watcher.ended || !said || ![v.URL.path isEqualToString:@"/"]) && !open()) {
                printf("the page didn't load again\n");
                return 1;
            }
        }
    }
    return 0;
}
