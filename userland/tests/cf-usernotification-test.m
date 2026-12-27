/* SPDX-License-Identifier: MIT OR Apache-2.0
 * finch-cf-usernotification-test: CFUserNotification's messages and answers, with a stand-in
 * for the agent that shows the alerts (usernotification-stand-in.c); and a bundle's Resource
 * Manager files. For the diff between Apple's CoreFoundation and Finch's. */
#import <Foundation/Foundation.h>
#import <CoreServices/CoreServices.h>
#include <dlfcn.h>
#include "usernotification-stand-in.h"

typedef struct {
    mach_msg_header_t header;
    uint32_t zero;
    char body[16384];
} Message;

static mach_port_t last_reply;

static NSString *
flat(id value)
{
    NSData *d = value ? [NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingSortedKeys | NSJSONWritingWithoutEscapingSlashes error:NULL] : nil;
    return d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : @"(null)";
}

/* Print the messages that have come. */
static void
hear(void)
{
    static Message m;
    for (;;) {
        memset(&m, 0, sizeof m);
        if (mach_msg(&m.header, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof m, stand_in_service, 20, MACH_PORT_NULL)) return;
        NSData *data = [NSData dataWithBytes:m.body length:m.header.msgh_size - offsetof(Message, body)];
        NSMutableDictionary *d = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListMutableContainers format:NULL error:NULL];
        unsigned token = [d[@"Token"] unsignedIntValue];
        d[@"Token"] = [NSString stringWithFormat:@"%s %u", token >> 16 == ((unsigned)getpid() & 0xffff) ? "pid" : "?", token & 0xffff];
        printf("  %s: bits %x id %x word %x size %% 4 %u reply %d %s\n", stand_in_name, m.header.msgh_bits, m.header.msgh_id, m.zero, m.header.msgh_size % 4,
            m.header.msgh_remote_port != 0, flat(d).UTF8String);
        if (m.header.msgh_remote_port) last_reply = m.header.msgh_remote_port;
    }
}

static void
reply(int flags, NSDictionary *body)
{
    static Message m;
    memset(&m, 0, sizeof m);
    NSData *d = body ? [NSPropertyListSerialization dataWithPropertyList:body format:NSPropertyListXMLFormat_v1_0 options:0 error:NULL] : nil;
    memcpy(m.body, d.bytes, d.length);
    m.header.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_MOVE_SEND_ONCE, 0);
    m.header.msgh_size = d ? (mach_msg_size_t)(offsetof(Message, body) + ((d.length + 3) & ~3ul)) : sizeof m.header;
    m.header.msgh_remote_port = last_reply;
    m.header.msgh_id = flags;
    printf("  replied %x\n", mach_msg(&m.header, MACH_SEND_MSG, m.header.msgh_size, 0, MACH_PORT_NULL, 0, MACH_PORT_NULL));
}

static void
callback(CFUserNotificationRef n, CFOptionFlags flags)
{
    printf("  called back %lx %s\n", flags, flat((__bridge id)CFUserNotificationGetResponseDictionary(n)).UTF8String);
}

#define DICT(...) ((__bridge CFDictionaryRef) @{ __VA_ARGS__ })

static void
notifications(void)
{
    SInt32 error = 77;
    CFOptionFlags flags = 99;
    CFDictionaryRef all = DICT((id)kCFUserNotificationAlertHeaderKey : @"H", (id)kCFUserNotificationAlertMessageKey : @"M",
        (id)kCFUserNotificationIconURLKey : [NSURL fileURLWithPath:@"/a/b c.icns"], (id)kCFUserNotificationSoundURLKey : @"a string",
        (id)kCFUserNotificationLocalizationURLKey : [NSURL URLWithString:@"d" relativeToURL:[NSURL fileURLWithPath:@"/x" isDirectory:YES]],
        @"HelpBundleURL" : [NSURL URLWithString:@"http://host/path"], (id)kCFUserNotificationTextFieldTitlesKey : @[ @"A", @"B" ], @"other" : @5);
    stand_in_refuses = 1;
    CFUserNotificationRef n = CFUserNotificationCreate(NULL, 0, 0, &error, all);
    printf("refused: %d %d %s\n", n != NULL, error, stand_in_name);
    printf("refused notice %d", CFUserNotificationDisplayNotice(2, 1, NULL, NULL, NULL, CFSTR("h"), NULL, NULL));
    printf(" alert %d", CFUserNotificationDisplayAlert(2, 1, NULL, NULL, NULL, CFSTR("h"), NULL, NULL, NULL, NULL, &flags));
    printf(" %lu\n", flags);
    stand_in_refuses = 0;

    n = CFUserNotificationCreate(NULL, 3.7, kCFUserNotificationCautionAlertLevel | kCFUserNotificationNoDefaultButtonFlag, &error, all);
    printf("create: %d %d type %d\n", n != NULL, error, CFGetTypeID(n) == CFUserNotificationGetTypeID());
    hear();
    printf("too soon: %x %lu %d %d\n", CFUserNotificationReceiveResponse(n, 0.05, &flags), flags, CFUserNotificationGetResponseDictionary(n) != NULL,
        CFUserNotificationGetResponseValue(n, kCFUserNotificationTextFieldValuesKey, 0) != NULL);
    printf("update: %d\n", CFUserNotificationUpdate(n, 5, kCFUserNotificationNoteAlertLevel, DICT(@"AlertHeader" : @"N")));
    hear();
    reply(0x101, @{ @"TextFieldValues" : @[ @"one", @"two" ], @"S" : @"string", @"N" : @4 });
    printf("receive: %d", CFUserNotificationReceiveResponse(n, 1, &flags));
    printf(" %lx %s\n", flags, flat((__bridge id)CFUserNotificationGetResponseDictionary(n)).UTF8String);
    for (NSString *key in @[ @"TextFieldValues", @"S", @"N", @"none" ])
        for (CFIndex i = -1; i < 3; i++) {
            NSString *s = (__bridge id)CFUserNotificationGetResponseValue(n, (__bridge CFStringRef)key, i);
            printf(" %s %ld %s\n", key.UTF8String, i, s ? s.UTF8String : "nil");
        }
    flags = 99;
    printf("once answered: %d", CFUserNotificationReceiveResponse(n, 0.05, &flags));
    printf(" %lu update %d cancel %d source %d\n", flags, CFUserNotificationUpdate(n, 0, 0, NULL), CFUserNotificationCancel(n),
        CFUserNotificationCreateRunLoopSource(NULL, n, callback, 0) != NULL);
    hear();
    CFRelease(n);

    n = CFUserNotificationCreate(NULL, -3, 0, NULL, NULL);
    hear();
    printf("cancel: %d\n", CFUserNotificationCancel(n));
    hear();
    printf("no callback: %d\n", CFUserNotificationCreateRunLoopSource(NULL, n, NULL, 0) != NULL);
    CFRunLoopSourceRef source = CFUserNotificationCreateRunLoopSource(NULL, n, callback, 0);
    CFRunLoopAddSource(CFRunLoopGetCurrent(), source, kCFRunLoopDefaultMode);
    reply(3, nil);
    printf("run loop: %d\n", CFRunLoopRunInMode(kCFRunLoopDefaultMode, 1, true));
    printf("valid after: %d\n", CFRunLoopSourceIsValid(source));
    CFRelease(source);
    CFRelease(n);

    n = CFUserNotificationCreate(NULL, 1e12, 0, &error, DICT(@"SessionID" : @"s\u00e9ss"));
    hear();
    CFRelease(n);
    n = CFUserNotificationCreate(NULL, 1, 0, &error, DICT(@"not a value" : [NSObject new]));
    printf("not a property list: %d %x\n", n != NULL, error);

    printf("notice: %d", CFUserNotificationDisplayNotice(2, 1, NULL, NULL, (__bridge CFURLRef)[NSURL fileURLWithPath:@"/l"], CFSTR("h"), CFSTR("m"), CFSTR("b")));
    printf(" empty %d\n", CFUserNotificationDisplayNotice(0, 0, NULL, NULL, NULL, NULL, NULL, NULL));
    hear();
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        usleep(100000);
        hear();
        reply(1, nil);
        dispatch_semaphore_signal(done);
    });
    SInt32 r = CFUserNotificationDisplayAlert(5, 1, NULL, NULL, NULL, CFSTR("h"), CFSTR("m"), CFSTR("d"), CFSTR("a"), CFSTR("o"), &flags);
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    printf("alert: %d %lu\n", r, flags);
    r = CFUserNotificationDisplayAlert(0.1, 1, NULL, NULL, NULL, CFSTR("h"), NULL, NULL, NULL, NULL, &flags);
    printf("alert unanswered: %d %lu\n", r, flags);
    hear();
}

#pragma mark Resource Manager files

/* A resource file of 'TEST' resources: @{ id : text }. */
static NSData *
resources(NSDictionary<NSNumber *, NSString *> *texts)
{
    NSMutableData *data = [NSMutableData data], *refs = [NSMutableData data];
    void (^add)(NSMutableData *, uint32_t, int) = ^(NSMutableData *to, uint32_t v, int bytes) {
        v = CFSwapInt32HostToBig(v << (32 - 8 * bytes));
        [to appendBytes:&v length:(NSUInteger)bytes];
    };
    for (NSNumber *n in [texts.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        add(refs, n.unsignedIntValue, 2);
        add(refs, 0xffff, 2);
        add(refs, (uint32_t)data.length, 4);
        add(refs, 0, 4);
        const char *text = texts[n].UTF8String;
        add(data, (uint32_t)strlen(text) + 1, 4);
        [data appendBytes:text length:strlen(text) + 1];
    }
    NSMutableData *file = [NSMutableData data];
    uint32_t map = (uint32_t)(28 + 10 + refs.length);
    add(file, 256, 4), add(file, 256 + (uint32_t)data.length, 4), add(file, (uint32_t)data.length, 4), add(file, map, 4);
    file.length = 256;
    [file appendData:data];
    [file increaseLengthBy:24];
    add(file, 28, 2), add(file, map, 2), add(file, 0, 2), add(file, 'TEST', 4), add(file, (uint32_t)texts.count - 1, 2), add(file, 10, 2);
    [file appendData:refs];
    return file;
}

static void
resource_files(void)
{
    Handle (*get)(ResType, short) = dlsym(RTLD_DEFAULT, "GetResource"), (*get1)(ResType, short) = dlsym(RTLD_DEFAULT, "Get1Resource");
    Handle (*indexed)(ResType, short) = dlsym(RTLD_DEFAULT, "Get1IndResource");
    short (*home)(Handle) = dlsym(RTLD_DEFAULT, "HomeResFile"), (*current)(void) = dlsym(RTLD_DEFAULT, "CurResFile"), (*count)(ResType) = dlsym(RTLD_DEFAULT, "Count1Resources");
    short (*types)(void) = dlsym(RTLD_DEFAULT, "Count1Types");
    void (*use)(short) = dlsym(RTLD_DEFAULT, "UseResFile");
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-rsrc-%d", getpid()]];
    NSData *plain = resources(@{ @128 : @"plain", @129 : @"plain 129" }), *localized = resources(@{ @128 : @"localized", @130 : @"localized 130" });
    NSData *junk = [@"junk" dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *bundles = @{
        @"both" : @{ @"Rb.rsrc" : plain, @"en.lproj/Localized.rsrc" : localized }, @"plain" : @{ @"Rb.rsrc" : plain },
        @"localized" : @{ @"en.lproj/Localized.rsrc" : localized }, @"unlocalized" : @{ @"Rb.rsrc" : plain, @"Localized.rsrc" : localized },
        @"byname" : @{ @"byname.rsrc" : plain }, @"junk" : @{ @"Rb.rsrc" : junk }, @"empty" : @{ @"Rb.rsrc" : [NSData data] },
        @"halfjunk" : @{ @"Rb.rsrc" : plain, @"en.lproj/Localized.rsrc" : junk }, @"none" : @{},
    };
    for (NSString *name in [bundles.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NSString *path = [root stringByAppendingPathComponent:[name stringByAppendingString:@".bundle"]], *contents = [path stringByAppendingPathComponent:@"Contents"];
        NSFileManager *f = [NSFileManager defaultManager];
        [f createDirectoryAtPath:[contents stringByAppendingPathComponent:@"Resources"] withIntermediateDirectories:YES attributes:nil error:NULL];
        [@{ @"CFBundleExecutable" : @"Rb", @"CFBundleIdentifier" : name } writeToFile:[contents stringByAppendingPathComponent:@"Info.plist"] atomically:NO];
        [bundles[name] enumerateKeysAndObjectsUsingBlock:^(NSString *file, NSData *data, BOOL *stop) {
            (void)stop;
            NSString *to = [[contents stringByAppendingPathComponent:@"Resources"] stringByAppendingPathComponent:file];
            [f createDirectoryAtPath:to.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:NULL];
            [data writeToFile:to atomically:NO];
        }];
        CFBundleRef b = CFBundleCreate(NULL, (__bridge CFURLRef)[NSURL fileURLWithPath:path]);
        short before = current();
        CFBundleRefNum map = CFBundleOpenBundleResourceMap(b);
        printf("%s: map %d current %d\n", name.UTF8String, map != -1, current() == map);
        if (map != -1) {
            for (short i = 128; i < 131; i++) {
                Handle h = get1('TEST', i);
                printf("  %d %s, %s\n", i, h ? *h : "nil", !h ? "-" : home(h) == map ? "the map" : "over it");
            }
            printf("  count %d types %d fourth %d\n", count('TEST'), types(), indexed('TEST', 4) != NULL);
            CFBundleCloseBundleResourceMap(b, map);
        }
        printf("  closed %d, found %d\n", current() == before, get('TEST', 128) != NULL);
        CFBundleRefNum file = 77, over = 78;
        SInt32 error = CFBundleOpenBundleResourceFiles(b, &file, &over);
        printf("  files %d %d %d\n", error, file != -1, over != -1);
        for (int k = 0; k < 2; k++) {
            if ((k ? over : file) == -1) continue;
            use(k ? over : file);
            for (short i = 128; i < 131; i++) {
                Handle h = get1('TEST', i);
                printf("  %s %d %s\n", k ? "localized" : "plain", i, h ? *h : "nil");
            }
        }
        CFBundleCloseBundleResourceMap(b, over);
        CFBundleCloseBundleResourceMap(b, file);
        CFBundleCloseBundleResourceMap(b, -1);
        CFRelease(b);
    }
    [[NSFileManager defaultManager] removeItemAtPath:root error:NULL];
}

int
main(void)
{
    @autoreleasepool {
        if (!stand_in()) {
            printf("CoreFoundation's lookups don't reach the stand-in\n");
            return 1;
        }
        notifications();
        resource_files();
    }
    return 0;
}
