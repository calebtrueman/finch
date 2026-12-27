/* SPDX-License-Identifier: MIT OR Apache-2.0
 * finch-foundation-values-test: errors of file handles, the null device's handle, the
 * collections a keyed unarchiver decodes, what makes two URL requests equal and what their
 * archives keep. For the diff between Apple's Foundation and Finch's. */
#import <Foundation/Foundation.h>
#include <objc/runtime.h>

/* Run `code`, then print what it left in `e`, or the exception it raised. */
#define TRY(what, stmt)                                                              \
    @try {                                                                           \
        NSError *e = nil;                                                            \
        printf("%s ", what);                                                         \
        stmt;                                                                        \
        NSError *u = e.userInfo[NSUnderlyingErrorKey];                               \
        printf(" %s %ld under %s %ld keys %s\n", e.domain.UTF8String, (long)e.code,  \
            u.domain.UTF8String, (long)u.code, [[[e.userInfo allKeys]                \
            sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@","].UTF8String); \
    } @catch (NSException *x) {                                                      \
        printf(" %s\n", x.name.UTF8String);                                          \
    }

static const char *text(NSData *d) { return d ? [d description].UTF8String : "nil"; }

static void
use_handle(NSFileHandle *h)
{
    NSData *x = [@"x" dataUsingEncoding:NSUTF8StringEncoding];
    unsigned long long o = 9;
    printf("%s\n", object_getClassName(h));
    TRY("offset", printf("%d %llu", [h getOffset:&o error:&e], o));
    TRY("to end", printf("%d %llu", [h seekToEndReturningOffset:&o error:&e], o));
    TRY("seek", printf("%d", [h seekToOffset:1 error:&e]));
    TRY("truncate", printf("%d", [h truncateAtOffset:1 error:&e]));
    TRY("sync", printf("%d", [h synchronizeAndReturnError:&e]));
    TRY("write", printf("%d", [h writeData:x error:&e]));
    TRY("read", printf("%s", text([h readDataUpToLength:3 error:&e])));
    TRY("read to end", printf("%s", text([h readDataToEndOfFileAndReturnError:&e])));
    TRY("close", printf("%d", [h closeAndReturnError:&e]));
    TRY("close again", printf("%d", [h closeAndReturnError:&e]));
}

static void
handles(void)
{
    NSString *f = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-values-%d", getpid()]];
    [@"abc" writeToFile:f atomically:NO encoding:NSUTF8StringEncoding error:NULL];
    use_handle([NSFileHandle fileHandleForReadingAtPath:f]);
    NSPipe *pipe = [NSPipe pipe];
    [pipe.fileHandleForWriting closeFile];
    use_handle(pipe.fileHandleForReading);
    NSFileHandle *h = [NSFileHandle fileHandleForReadingAtPath:f];
    close(h.fileDescriptor);
    use_handle(h);
    unlink(f.UTF8String);

    h = [NSFileHandle fileHandleWithNullDevice];
    use_handle(h);
    printf("one %d descriptor %d\n", h == [NSFileHandle fileHandleWithNullDevice], h.fileDescriptor);
    TRY("available", printf("%s", text(h.availableData)));
    TRY("old read", printf("%s %s", text([h readDataOfLength:4]), text([h readDataToEndOfFile])));
    [h seekToFileOffset:3];
    TRY("old offsets", printf("%llu %llu", h.offsetInFile, [h seekToEndOfFile]));
    TRY("old write", [h writeData:[NSData data]]);
    void (^nothing)(NSFileHandle *) = ^(NSFileHandle *x) { (void)x; };
    h.readabilityHandler = nothing;
    h.writeabilityHandler = nothing;
    printf("handlers %d %d\n", h.readabilityHandler != nil, h.writeabilityHandler != nil);
}

static NSData *
archive(id o)
{
    return [NSKeyedArchiver archivedDataWithRootObject:o requiringSecureCoding:YES error:NULL];
}

static void
collections(void)
{
    NSURL *url = [NSURL URLWithString:@"x:y"];
    NSArray *archives = @[ archive(@{ @"k": @1, @"l": @2 }), archive(@{ @"k": @[ @"a" ] }), archive(@{ @"k": url }) ];
    NSArray *sets = @[ @[ NSString.class ], @[ NSNumber.class ], @[ NSArray.class ], @[ NSURL.class ], @[ NSString.class, NSNumber.class ],
        @[ NSString.class, NSArray.class ], @[ NSDate.class ], @[ NSObject.class ] ];
    for (NSData *d in archives)
        for (NSArray *k in sets)
            for (NSArray *v in sets) {
                NSError *e = nil;
                id r = [NSKeyedUnarchiver unarchivedDictionaryWithKeysOfClasses:[NSSet setWithArray:k]
                    objectsOfClasses:[NSSet setWithArray:v] fromData:d error:&e];
                printf("%lu keys %s values %s: %d %s %ld\n", (unsigned long)[archives indexOfObject:d], [k componentsJoinedByString:@"+"].UTF8String,
                    [v componentsJoinedByString:@"+"].UTF8String, r != nil, e.domain.UTF8String, (long)e.code);
            }
    NSData *mixed = archive(@[ @"a", @1, url ]);
    for (NSArray *k in sets) {
        NSError *e = nil;
        id r = [NSKeyedUnarchiver unarchivedArrayOfObjectsOfClasses:[NSSet setWithArray:k] fromData:mixed error:&e];
        printf("array of %s: %d %ld\n", [k componentsJoinedByString:@"+"].UTF8String, r != nil, (long)e.code);
    }

    NSError *e = nil;
    for (NSArray *one in @[ @[ @[ @1 ] ], @[ @{} ], @[ [NSSet set] ], @[ [NSIndexSet indexSet] ] ]) {
        e = nil;
        id r = [NSKeyedUnarchiver unarchivedArrayOfObjectsOfClasses:[NSSet setWithObject:[NSObject class]] fromData:archive(one) error:&e];
        printf("array of objects with %s: %d %ld\n", r ? "a flat one" : "a nested one", r != nil, (long)e.code);
    }

    /* Which classes count as nested collections. */
    NSData *flat = archive(@[ @"k" ]);
    for (NSString *n in @[ @"NSArray", @"NSMutableArray", @"NSDictionary", @"NSMutableDictionary", @"NSSet", @"NSMutableSet", @"NSCountedSet",
             @"NSOrderedSet", @"NSHashTable", @"NSMapTable", @"NSPointerArray", @"NSData", @"NSNull", @"NSValue", @"NSIndexSet", @"NSProxy", @"NSError" ]) {
        NSError *e = nil;
        id r = [NSKeyedUnarchiver unarchivedArrayOfObjectsOfClasses:[NSSet setWithObject:NSClassFromString(n)] fromData:flat error:&e];
        printf("%s: %d %ld %d\n", n.UTF8String, r != nil, (long)e.code, [[e.userInfo[NSDebugDescriptionErrorKey] description] containsString:n]);
    }
}

static void
request(const char *what, void (^change)(NSMutableURLRequest *))
{
    NSURL *url = [NSURL URLWithString:@"http://a"];
    NSURLRequest *plain = [NSURLRequest requestWithURL:url];
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:url];
    change(r);
    NSURLRequest *z = [NSKeyedUnarchiver unarchivedObjectOfClass:[NSURLRequest class] fromData:archive(r) error:NULL];
    printf("%s: equal %d hash %d back %d %d copy %d\n", what, [plain isEqual:r], plain.hash == r.hash, [r isEqual:z], [plain isEqual:z],
        [r isEqual:[[r copy] autorelease]]);
    printf("  expensive %d constrained %d ultra %d cellular %d http3 %d cookies %d dnssec %d service %ld timeout %g by %ld main %s %s %s\n",
        z.allowsExpensiveNetworkAccess, z.allowsConstrainedNetworkAccess, z.allowsUltraConstrainedNetworkAccess, z.allowsCellularAccess,
        z.assumesHTTP3Capable, z.HTTPShouldHandleCookies, z.requiresDNSSECValidation, (long)z.networkServiceType, z.timeoutInterval,
        (long)z.attribution, z.mainDocumentURL.absoluteString.UTF8String, z.HTTPMethod.UTF8String, [z valueForHTTPHeaderField:@"y"].UTF8String);
}

static void
requests(void)
{
    request("same", ^(NSMutableURLRequest *r) { (void)r; });
    request("expensive", ^(NSMutableURLRequest *r) { r.allowsExpensiveNetworkAccess = NO; });
    request("constrained", ^(NSMutableURLRequest *r) { r.allowsConstrainedNetworkAccess = NO; });
    request("ultra", ^(NSMutableURLRequest *r) { r.allowsUltraConstrainedNetworkAccess = YES; });
    request("cellular", ^(NSMutableURLRequest *r) { r.allowsCellularAccess = NO; });
    request("http3", ^(NSMutableURLRequest *r) { r.assumesHTTP3Capable = YES; });
    request("cookies", ^(NSMutableURLRequest *r) { r.HTTPShouldHandleCookies = NO; });
    request("dnssec", ^(NSMutableURLRequest *r) { r.requiresDNSSECValidation = YES; });
    request("pipelining", ^(NSMutableURLRequest *r) { r.HTTPShouldUsePipelining = YES; });
    request("service", ^(NSMutableURLRequest *r) { r.networkServiceType = NSURLNetworkServiceTypeVideo; });
    request("timeout", ^(NSMutableURLRequest *r) { r.timeoutInterval = 3; });
    request("attribution", ^(NSMutableURLRequest *r) { r.attribution = NSURLRequestAttributionUser; });
    request("method", ^(NSMutableURLRequest *r) { r.HTTPMethod = @"POST"; });
    request("header", ^(NSMutableURLRequest *r) { [r setValue:@"x" forHTTPHeaderField:@"Y"]; });
    request("body", ^(NSMutableURLRequest *r) { r.HTTPBody = [NSData dataWithBytes:"x" length:1]; });
    request("policy", ^(NSMutableURLRequest *r) { r.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData; });
    request("main document", ^(NSMutableURLRequest *r) { r.mainDocumentURL = [NSURL URLWithString:@"http://b"]; });
}

int
main(void)
{
    @autoreleasepool {
        handles();
        collections();
        requests();
    }
    return 0;
}
