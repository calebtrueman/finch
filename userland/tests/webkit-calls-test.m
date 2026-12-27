/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Calls that WebKit makes of the smaller libraries: the font parser, text services' documents, an audio component
 * registered by the program, image types, layer commits, the data scanner's queries, a certificate's hash, names
 * looked up on this machine, and XSLT.
 */
#import <AudioToolbox/AudioToolbox.h>
#import <Carbon/Carbon.h>
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <Network/Network.h>
#import <QuartzCore/QuartzCore.h>
#include <dlfcn.h>
#include <netinet/in.h>
#include <libxslt/transform.h>
#include <libxslt/xsltutils.h>
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

@interface CATransaction (Private)
+ (void)addCommitHandler:(void (^)(void))block forPhase:(int)phase;
@end
extern CFStringRef CGImageSourceGetTypeWithData(CFDataRef data, CFStringRef hint, bool *simple);

static NSString *
fontPath(NSString *file)
{
    const char *dirs[] = {"build/root/System/Library/Fonts", "/System/Library/Fonts"};
    for (int i = 0; i < 2; i++) {
        NSString *path = [@(dirs[i]) stringByAppendingPathComponent:file];
        if ([[NSFileManager defaultManager] fileExistsAtPath:path])
            return path;
    }
    return nil;
}

static void
fonts(void)
{
    void *h = dlopen("/System/Library/PrivateFrameworks/FontServices.framework/libFontParser.dylib", RTLD_LAZY);
    CFArrayRef (*make)(CFDataRef) = dlsym(h, "FPFontCreateFontsFromData");
    CFStringRef (*name)(CFTypeRef) = dlsym(h, "FPFontCopyPostScriptName");
    CFDataRef (*sfnt)(CFTypeRef) = dlsym(h, "FPFontCopySFNTData");
    if (!make || !name || !sfnt) {
        printf("no font parser\n");
        return;
    }
    for (NSString *file in @[ @"LiberationSans-Regular.ttf", @"NotoSans-Bold.ttf" ]) {
        NSData *d = [NSData dataWithContentsOfFile:fontPath(file)];
        NSArray *all = CFBridgingRelease(make((__bridge CFDataRef)d));
        for (id f in all)
            printf("font %s, its data %s\n", [CFBridgingRelease(name((__bridge CFTypeRef)f)) UTF8String],
                   [CFBridgingRelease(sfnt((__bridge CFTypeRef)f)) isEqual:d] ? "whole" : "changed");
    }
    NSArray *none = CFBridgingRelease(make((__bridge CFDataRef)[@"not a font" dataUsingEncoding:NSUTF8StringEncoding]));
    printf("not a font: %lu fonts\n", none.count);
}

static void
documents(void)
{
    OSStatus (*set)(void *, UInt32, UInt32, const void *) = dlsym(RTLD_DEFAULT, "TSMSetDocumentProperty");
    OSStatus (*get)(void *, UInt32, UInt32, UInt32 *, void *) = dlsym(RTLD_DEFAULT, "TSMGetDocumentProperty");
    OSStatus (*drop)(void *, UInt32) = dlsym(RTLD_DEFAULT, "TSMRemoveDocumentProperty");
    uint64_t in = 5, out = 0;
    UInt32 size = 0;
    printf("document property: set %d", (int)set(NULL, 'test', 8, &in));
    printf(", get %d", (int)get(NULL, 'test', 8, &size, &out));
    printf(" %llu in %u bytes", out, (unsigned)size);
    printf(", removed %d", (int)drop(NULL, 'test'));
    printf(", get %d\n", (int)get(NULL, 'test', 8, &size, &out));
}

static OSStatus open_unit(void *s, AudioComponentInstance i) { (void)s, (void)i; printf("  opened\n"); return noErr; }
static OSStatus close_unit(void *s) { (void)s; printf("  closed\n"); return noErr; }
static OSStatus start_unit(void *s) { (void)s; printf("  initialized\n"); return noErr; }
static AudioComponentMethod
look_up(SInt16 selector)
{
    return selector == kAudioUnitInitializeSelect ? (AudioComponentMethod)(void *)start_unit : NULL;
}
static AudioComponentPlugInInterface *
make_unit(const AudioComponentDescription *d)
{
    static AudioComponentPlugInInterface i = {open_unit, close_unit, look_up, NULL};
    printf("  made for '%c'\n", (char)(d->componentSubType >> 24));
    return &i;
}

static void
audio(void)
{
    AudioComponentDescription d = {'augn', 'fnch', 'Fnch', 0, 0};
    printf("audio component\n");
    AudioComponent c = AudioComponentRegister(&d, CFSTR("Finch: a test"), 0x10203, make_unit);
    CFStringRef name = NULL;
    UInt32 version = 0;
    AudioComponentCopyName(c, &name);
    AudioComponentGetVersion(c, &version);
    printf("  found %d, \"%s\", version %x\n", AudioComponentFindNext(NULL, &d) == c, [(__bridge NSString *)name UTF8String], (unsigned)version);
    AudioComponentInstance i = NULL;
    printf("  new %d\n", (int)AudioComponentInstanceNew(c, &i));
    printf("  initialize %d\n", (int)AudioUnitInitialize(i));
    printf("  reset %d\n", (int)AudioUnitReset(i, 0, 0));
    printf("  disposed %d\n", (int)AudioComponentInstanceDispose(i));
}

static void
commits(void)
{
    NSMutableArray *order = [NSMutableArray array];
    [CATransaction begin];
    [CATransaction addCommitHandler:^{ [order addObject:@"after"]; } forPhase:2];
    [CATransaction addCommitHandler:^{ [order addObject:@"before the commit"]; } forPhase:1];
    [CATransaction addCommitHandler:^{ [order addObject:@"before layout"]; } forPhase:0];
    CALayer *l = [CALayer layer];
    l.opacity = .5;
    printf("commit handlers: %lu so far", order.count);
    [CATransaction commit];
    [CATransaction flush];
    printf(", then %s\n", [order componentsJoinedByString:@", "].UTF8String);
}

extern OSStatus CGImageSourceSetAllowableTypes(CFArrayRef types), CGImageSourceDisableHardwareDecoding(void),
    CGImageSourceEnableRestrictedDecoding(void);
extern void _CFPrefsSetReadOnly(Boolean readOnly), _CFPrefsSetDirectModeEnabled(Boolean enabled);

extern id __NSMakeSpecialForwardingCaptureBlock(const char *signature, void (^handler)(NSInvocation *invocation)) __attribute__((ns_returns_retained));

/* A block made from a signature alone, whose calls arrive as invocations: WebKit's remote objects reply through them. */
static void
captures(void)
{
    __block int calls = 0;
    @autoreleasepool {
        id made = __NSMakeSpecialForwardingCaptureBlock("v32@?0@\"NSString\"8q16d24", ^(NSInvocation *invocation) {
            __unsafe_unretained NSString *text;
            long number;
            double fraction;
            [invocation getArgument:&text atIndex:1];
            [invocation getArgument:&number atIndex:2];
            [invocation getArgument:&fraction atIndex:3];
            calls++;
            printf("captured %s %ld %g, %lu arguments, target %s\n", text.UTF8String, number, fraction,
                   (unsigned long)invocation.methodSignature.numberOfArguments, invocation.target ? "set" : "none");
        });
        void (^block)(NSString *, long, double) = made, (^copy)(NSString *, long, double) = [made copy];
        block(@"hello", 42, 1.5);
        copy(@"again", 7, -2);
    }
    printf("captured calls: %d\n", calls);
}

/* What WebKit's processes give up before they touch a page. For good, so it comes last. */
static void
restrictions(void)
{
    printf("no hardware %d, restricted %d\n", (int)CGImageSourceDisableHardwareDecoding(), (int)CGImageSourceEnableRestrictedDecoding());
    static const unsigned char gif[] = {'G', 'I', 'F', '8', '9', 'a', 1, 0, 1, 0, 0x80, 0, 0, 0, 0, 0, 255, 255, 255, 0x2c, 0, 0, 0, 0, 1, 0, 1, 0, 0, 2, 2, 0x44, 1, 0, 0x3b};
    for (int k = 0; k < 2; k++) {
        if (k)
            printf("allow PNG: %d, then GIF: %d\n", (int)CGImageSourceSetAllowableTypes((__bridge CFArrayRef)@[ @"public.png" ]),
                   (int)CGImageSourceSetAllowableTypes((__bridge CFArrayRef)@[ @"com.compuserve.gif" ]));
        CGImageSourceRef s = CGImageSourceCreateWithData((__bridge CFDataRef)[NSData dataWithBytes:gif length:sizeof(gif)], NULL);
        printf("a GIF: type %s, %zu images, status %d\n", CGImageSourceGetType(s) ? "known" : "unknown", CGImageSourceGetCount(s), (int)CGImageSourceGetStatus(s));
        CFRelease(s);
    }
    _CFPrefsSetDirectModeEnabled(true);
    _CFPrefsSetReadOnly(true);
    CFStringRef app = CFSTR("org.finch.test.readonly");
    CFPreferencesSetAppValue(CFSTR("key"), CFSTR("value"), app);
    printf("read-only preferences: synchronize %d", CFPreferencesAppSynchronize(app));
    CFPropertyListRef value = CFPreferencesCopyAppValue(CFSTR("key"), app);
    NSString *file = [@"~/Library/Preferences/org.finch.test.readonly.plist" stringByExpandingTildeInPath];
    printf(", value kept %d, file written %d\n", value != NULL, [[NSFileManager defaultManager] fileExistsAtPath:file]);
}

extern id nw_context_create(const char *name) __attribute__((ns_returns_retained));
extern void nw_context_set_privacy_level(id context, int level);
extern void nw_parameters_set_context(nw_parameters_t parameters, id context);
extern id nw_path_create_evaluator_for_endpoint(nw_endpoint_t endpoint, nw_parameters_t parameters) __attribute__((ns_returns_retained));
extern nw_path_t nw_path_evaluator_copy_path(id evaluator) __attribute__((ns_returns_retained));
extern id nw_resolver_create_with_path(nw_path_t path) __attribute__((ns_returns_retained));
extern bool nw_resolver_set_update_handler(id resolver, dispatch_queue_t queue, void (^handler)(int status, id endpoints));
extern bool nw_resolver_cancel(id resolver);
extern size_t nw_array_get_count(id array);
extern id nw_array_get_object_at_index(id array, size_t index);

/* As WebCore looks a host up. */
static void
names(void)
{
    nw_endpoint_t host = nw_endpoint_create_host("localhost", "0");
    id context = nw_context_create("a test");
    nw_parameters_t parameters = nw_parameters_create();
    nw_context_set_privacy_level(context, 4);
    nw_parameters_set_context(parameters, context);
    id resolver = nw_resolver_create_with_path(nw_path_evaluator_copy_path(nw_path_create_evaluator_for_endpoint(host, parameters)));
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block BOOL local = NO, over = NO;
    bool set = nw_resolver_set_update_handler(resolver, dispatch_queue_create("names", NULL), ^(int status, id endpoints) {
        if (status != 2 || over) /* 2: complete */
            return;
        over = YES;
        for (size_t i = 0; endpoints && i < nw_array_get_count(endpoints); i++) {
            const struct sockaddr *a = nw_endpoint_get_address(nw_array_get_object_at_index(endpoints, i));
            local |= a && a->sa_family == AF_INET && ((const struct sockaddr_in *)a)->sin_addr.s_addr == htonl(INADDR_LOOPBACK);
        }
        dispatch_semaphore_signal(done);
    });
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC));
    printf("resolver set %d, complete %d, localhost is this machine %d\n", set, over, local);
    nw_resolver_cancel(resolver);
}

static void
xslt(void)
{
    static const char sheet[] =
        "<xsl:stylesheet version='1.0' xmlns:xsl='http://www.w3.org/1999/XSL/Transform'><xsl:output method='html'/>"
        "<xsl:param name='greeting'>hi</xsl:param>"
        "<xsl:template match='/people'><ul title='{$greeting}'><xsl:for-each select='p'><xsl:sort select='@age' data-type='number'/>"
        "<li><xsl:value-of select='position()'/>. <xsl:value-of select='.'/></li></xsl:for-each></ul></xsl:template></xsl:stylesheet>";
    static const char data[] = "<people><p age='31'>Dana &amp; co</p><p age='4'>Noa</p><p age='12'>\xd7\x92\xd7\x99\xd7\x9c</p></people>";
    xsltStylesheetPtr s = xsltParseStylesheetDoc(xmlReadMemory(sheet, sizeof(sheet) - 1, "s", NULL, 0));
    xmlDocPtr doc = xmlReadMemory(data, sizeof(data) - 1, "d", NULL, 0);
    const char *params[] = {"greeting", "'hello'", NULL};
    xmlDocPtr out = s ? xsltApplyStylesheet(s, doc, params) : NULL;
    xmlChar *text = NULL;
    int n = 0;
    printf("xslt %s, %d: ", xsltEngineVersion, out ? xsltSaveResultToString(&text, &n, out, s) : -2);
    printf("%.*s\n", n, text ? (char *)text : "");
    xmlFreeDoc(out);
    xmlFreeDoc(doc);
    xsltFreeStylesheet(s);
    xmlFree(text);
}

/* Requests, credentials and protection spaces as property lists, and made again from them: what they say, by name. */
@interface NSObject (WebKitPropertyLists)
- (NSDictionary *)_webKitPropertyListData;
- (id)_initWithWebKitPropertyListData:(NSDictionary *)list;
@end

static void
as_property_list(const char *what, id object, NSArray<NSString *> *keys)
{
    NSDictionary *d = [object _webKitPropertyListData];
    printf("%s:", what);
    for (NSString *key in keys) {
        id v = d[key];
        if ([v isKindOfClass:[NSDictionary class]]) {
            NSMutableArray *all = [NSMutableArray array];
            for (NSString *k in [[v allKeys] sortedArrayUsingSelector:@selector(compare:)])
                [all addObject:[NSString stringWithFormat:@"%@=%@", k, [v[k] isKindOfClass:[NSArray class]] ? [v[k] componentsJoinedByString:@"|"] : v[k]]];
            v = [NSString stringWithFormat:@"{%@}", [all componentsJoinedByString:@" "]];
        } else if ([v isKindOfClass:[NSData class]])
            v = [[NSString alloc] initWithData:v encoding:NSUTF8StringEncoding];
        printf(" %s=%s", key.UTF8String, [v description].UTF8String ?: "-");
    }
    Class cls = [object isKindOfClass:[NSURLRequest class]] ? [NSURLRequest class] : [object class];
    id again = [[cls alloc] _initWithWebKitPropertyListData:d];
    printf("; again %d\n", [again isEqual:object]);
}

static void
property_lists(void)
{
    NSURL *url = [NSURL URLWithString:@"http://localhost/a?b"];
    NSArray *keys = @[ @"URL", @"mainDocumentURL", @"timeout", @"cachePolicy", @"shouldHandleHTTPCookies", @"allowCellular", @"networkServiceType",
                       @"attribution", @"assumesHTTP3Capable", @"allowsExpensiveNetworkAccess", @"allowsConstrainedNetworkAccess",
                       @"requiresDNSSECValidation", @"isMutable", @"body", @"protocolProperties", @"useEnhancedPrivacyMode", @"blockTrackers" ];
    as_property_list("request", [NSURLRequest requestWithURL:url], keys);
    as_property_list("no URL", [[NSURLRequest alloc] init], keys);
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:url];
    r.HTTPMethod = @"POST";
    [r setValue:@"b" forHTTPHeaderField:@"X-A"];
    [r addValue:@"c" forHTTPHeaderField:@"X-A"];
    r.HTTPBody = [@"hello" dataUsingEncoding:NSUTF8StringEncoding];
    r.mainDocumentURL = url;
    r.timeoutInterval = 9;
    r.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    r.HTTPShouldHandleCookies = NO;
    r.allowsCellularAccess = r.allowsExpensiveNetworkAccess = r.allowsConstrainedNetworkAccess = NO;
    r.networkServiceType = NSURLNetworkServiceTypeVideo;
    r.assumesHTTP3Capable = r.requiresDNSSECValidation = YES;
    r.attribution = NSURLRequestAttributionUser;
    [NSURLProtocol setProperty:@"v" forKey:@"k" inRequest:r];
    as_property_list("changed request", r, [keys arrayByAddingObjectsFromArray:@[ @"isHTTP", @"httpMethod", @"headerFields" ]]);
    keys = @[ @"persistence", @"type", @"user", @"password" ];
    as_property_list("password", [NSURLCredential credentialWithUser:@"u" password:@"p" persistence:NSURLCredentialPersistenceNone], keys);
    as_property_list("permanent", [NSURLCredential credentialWithUser:@"u" password:@"p" persistence:NSURLCredentialPersistencePermanent], keys);
    keys = @[ @"host", @"port", @"realm", @"scheme", @"type" ];
    for (NSString *method in @[ NSURLAuthenticationMethodDefault, NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest,
                                NSURLAuthenticationMethodHTMLForm, NSURLAuthenticationMethodNTLM, NSURLAuthenticationMethodNegotiate,
                                NSURLAuthenticationMethodClientCertificate, NSURLAuthenticationMethodServerTrust ])
        as_property_list(method.UTF8String, [[NSURLProtectionSpace alloc] initWithHost:@"h" port:80 protocol:@"http" realm:@"r" authenticationMethod:method], keys);
    for (NSString *protocol in @[ @"https", @"ftp" ])
        as_property_list(protocol.UTF8String, [[NSURLProtectionSpace alloc] initWithHost:@"h" port:80 protocol:protocol realm:nil authenticationMethod:nil], keys);
    for (NSString *type in @[ NSURLProtectionSpaceHTTPProxy, NSURLProtectionSpaceHTTPSProxy, NSURLProtectionSpaceFTPProxy, NSURLProtectionSpaceSOCKSProxy ])
        as_property_list([@"proxy " stringByAppendingString:type].UTF8String,
                         [[NSURLProtectionSpace alloc] initWithProxyHost:@"h" port:80 type:type realm:nil authenticationMethod:nil], keys);
}

int
main(void)
{
    @autoreleasepool {
        Dl_info a, b;
        dladdr((__bridge void *)[CALayer class], &a);
        dladdr((void *)xsltApplyStylesheet, &b);
        printf("%s, %s\n", a.dli_fname, b.dli_fname);
        fonts();
        documents();
        audio();
        static const unsigned char gif[] = {'G', 'I', 'F', '8', '9', 'a', 1, 0, 1, 0, 0x80, 0, 0, 0, 0, 0, 255, 255, 255, 0x2c, 0, 0, 0, 0, 1, 0, 1, 0, 0,
                                            2, 2, 0x44, 1, 0, 0x3b},
                                   png[] = {0x89, 'P', 'N', 'G', 13, 10, 26, 10, 0, 0, 0, 13, 'I', 'H', 'D', 'R', 0, 0, 0, 1, 0, 0, 0, 1, 8, 0, 0, 0, 0,
                                            0x3a, 0x7e, 0x9b, 0x55},
                                   junk[] = "nothing at all, whatever is looked for in it";
        struct { const void *bytes; size_t size; } images[] = {{gif, sizeof(gif)}, {png, sizeof(png)}, {junk, sizeof(junk)}};
        for (int i = 0; i < 3; i++)
            printf("image %d: %s\n", i, [(__bridge NSString *)CGImageSourceGetTypeWithData((__bridge CFDataRef)[NSData dataWithBytes:images[i].bytes length:images[i].size], NULL, NULL) UTF8String]);
        commits();
        names();
        xslt();
        captures();
        restrictions();
        property_lists();
    }
    return 0;
}
