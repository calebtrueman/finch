/* SPDX-License-Identifier: MIT OR Apache-2.0
 * finch-foundation-private-test: private parts of Foundation that apps import: security-scoped
 * URLs, the MIME type table, the search for app extensions (for one that no machine has),
 * log and exception helpers. For the diff between Apple's Foundation and Finch's. */
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <sys/mman.h>

@interface NSObject (Private)
+ (id)sharedMappings;
- (NSString *)MIMETypeForExtension:(NSString *)extension;
- (NSArray *)extensionsForMIMEType:(NSString *)type;
- (NSString *)preferredExtensionForMIMEType:(NSString *)type;
- (id)initWithURL:(NSURL *)url readonly:(BOOL)readonly;
- (id)initWithURL:(NSURL *)url readonly:(BOOL)readonly scope:(NSData *)scope;
- (id)initWithProviderIdentifier:(NSString *)a domainIdentifier:(NSString *)b itemIdentifier:(NSString *)c;
- (BOOL)isReadonly;
- (BOOL)isBackedByFileProvider;
- (NSData *)_scope;
- (NSURL *)url;
- (NSString *)providerIdentifier;
+ (id)extensionWithIdentifier:(NSString *)identifier error:(NSError **)error;
+ (NSArray *)extensionsWithMatchingAttributes:(NSDictionary *)attributes error:(NSError **)error;
+ (void)extensionsWithMatchingAttributes:(NSDictionary *)attributes completion:(void (^)(NSArray *, NSError *))completion;
+ (id)beginMatchingExtensionsWithAttributes:(NSDictionary *)attributes completion:(void (^)(NSArray *, NSError *))completion;
+ (void)endMatchingExtensions:(id)token;
+ (NSDictionary *)extensionInfoForCurrentProcess;
+ (NSPredicate *)predicateForActivationRule:(id)rule;
+ (BOOL)evaluateActivationRule:(id)rule withExtensionItemsRepresentation:(id)items;
@end

extern NSString *_NSMethodExceptionProem(id object, SEL selector);
extern void _NSSetLogCStringFunction(void (*function)(const char *, unsigned, BOOL));
extern CFDataRef _CFURLCopySecurityScopeFromFileURL(CFURLRef url);
extern void _CFURLAttachSecurityScopeToFileURL(CFURLRef url, CFDataRef scope);
extern void (^const NSDataDeallocatorFree)(void *, NSUInteger), (^const NSDataDeallocatorUnmap)(void *, NSUInteger), (^const NSDataDeallocatorVM)(void *, NSUInteger);

#define TRY(what, ...)                                                               \
    @try {                                                                           \
        printf("%s: ", what);                                                        \
        __VA_ARGS__;                                                                 \
        printf("\n");                                                                \
    } @catch (NSException *x) {                                                      \
        printf("%s\n", x.name.UTF8String);                                           \
    }

static const char *
text(id x)
{
    return x ? [[x description] stringByReplacingOccurrencesOfString:@"\n" withString:@" "].UTF8String : "nil";
}

static NSData *
scope_of(NSURL *u)
{
    return CFBridgingRelease(_CFURLCopySecurityScopeFromFileURL((__bridge CFURLRef)u));
}

static void
mappings(void)
{
    id m = [NSClassFromString(@"NSURLFileTypeMappings") sharedMappings];
    for (NSString *e in @[ @"html", @"HTM", @"txt", @"png", @"jpg", @"jpeg", @"pdf", @"js", @"json", @"xyzzy", @"", @"mp4", @"mov", @"webarchive", @"zip", @"c", @"docx",
             @"xlsx", @"pptx", @"doc", @"heic", @"css", @"svg", @".txt", @"mp3", @"xml", @"dmg", @"app", @"md", @"csv", @"ics", @"rtf", @"tar", @"gz", @"bz2", @"gif", @"tiff",
             @"webp", @"bmp", @"wav", @"aiff", @"mid", @"mpeg", @"avi", @"xhtml", @"xls", @"ppt", @"exe" ])
        printf("%s %s\n", e.UTF8String, text([m MIMETypeForExtension:e]));
    for (NSString *t in @[ @"text/html", @"TEXT/HTML", @"text/plain", @"image/jpeg", @"image/png", @"application/pdf", @"application/json", @"text/javascript", @"application/x-none", @"",
             @"video/mp4", @"image/*", @"application/zip", @"text/css", @"image/svg+xml", @"application/octet-stream", @"application/xhtml+xml", @"audio/mpeg", @"image/tiff",
             @"image/gif", @"image/heic", @"image/webp", @"image/bmp", @"text/xml", @"text/csv", @"text/calendar", @"text/rtf", @"text/markdown", @"application/x-javascript",
             @"application/x-tar", @"application/x-gzip", @"application/x-bzip2", @"application/msword", @"application/vnd.ms-excel", @"application/vnd.ms-powerpoint",
             @"audio/x-wav", @"audio/x-aiff", @"audio/midi", @"video/quicktime", @"video/mpeg", @"video/x-msvideo", @"application/x-diskcopy" ])
        printf("%s %s, %s\n", t.UTF8String, [[m extensionsForMIMEType:t] componentsJoinedByString:@" "].UTF8String, text([m preferredExtensionForMIMEType:t]));
    printf("nil %s %s %s\n", text([m MIMETypeForExtension:(id)nil]), text([m extensionsForMIMEType:(id)nil]), text([m preferredExtensionForMIMEType:(id)nil]));
}

static void
wrappers(NSString *file)
{
    Class wrapper = NSClassFromString(@"NSSecurityScopedURLWrapper");
    for (NSURL *u in @[ [NSURL fileURLWithPath:file], [NSURL fileURLWithPath:@"/nonexistent/q"], [NSURL URLWithString:@"http://a/b"] ])
        for (int readonly = 0; readonly < 2; readonly++) {
            id w = [[wrapper alloc] initWithURL:u readonly:readonly];
            NSString *token = [[NSString alloc] initWithData:[w _scope] ?: [NSData data] encoding:NSUTF8StringEncoding];
            printf("wrapper %d %d %d scope %d %d %d\n", [w isReadonly], [w isBackedByFileProvider], [w url] == u, [w _scope] != nil,
                [token containsString:@"com.apple.app-sandbox.read-write"], [token hasSuffix:@"\0"]);
            NSString *d = [w description];
            printf("%s", [[d substringFromIndex:[d rangeOfString:@"URL:"].location] stringByReplacingOccurrencesOfString:file.lastPathComponent withString:@"FILE"].UTF8String);
            NSError *e = nil;
            NSData *archive = [NSKeyedArchiver archivedDataWithRootObject:w requiringSecureCoding:YES error:&e];
            NSDictionary *o = [NSPropertyListSerialization propertyListWithData:archive options:0 format:NULL error:NULL][@"$objects"][1];
            id back = [NSKeyedUnarchiver unarchivedObjectOfClass:wrapper fromData:archive error:&e];
            printf("archive %s back %d %d %d attached %d start %d %s\n", [[o.allKeys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@","].UTF8String,
                [[back url] isEqual:u], [back isReadonly], [back _scope] == [w _scope] || [[back _scope] isEqual:[w _scope]], [scope_of([back url]) isEqual:[w _scope]],
                [[back url] startAccessingSecurityScopedResource], text(e));
            [[back url] stopAccessingSecurityScopedResource];
            [[back url] stopAccessingSecurityScopedResource];
        }
    NSURL *u = [NSURL fileURLWithPath:file];
    id w = [[wrapper alloc] initWithURL:u readonly:YES scope:[@"abc" dataUsingEncoding:NSUTF8StringEncoding]];
    printf("given %s attached %s\n", text([w _scope]), text(scope_of(u)));
    w = [[wrapper alloc] initWithProviderIdentifier:@"p" domainIdentifier:@"d" itemIdentifier:@"i"];
    printf("provider %s %s %d %d\n", text([w url]), text([w providerIdentifier]), [w isReadonly], [w isBackedByFileProvider]);

    for (NSString *token in @[ @"abc", @"defg", @"z\0" ]) {
        _CFURLAttachSecurityScopeToFileURL((__bridge CFURLRef)u, (__bridge CFDataRef)[token dataUsingEncoding:NSUTF8StringEncoding]);
        printf("attached %s start %d\n", text(scope_of(u)), [u startAccessingSecurityScopedResource]);
        [u stopAccessingSecurityScopedResource];
    }
    _CFURLAttachSecurityScopeToFileURL((__bridge CFURLRef)u, NULL);
    NSURL *web = [NSURL URLWithString:@"http://a/b"];
    _CFURLAttachSecurityScopeToFileURL((__bridge CFURLRef)web, (__bridge CFDataRef)[@"abc" dataUsingEncoding:NSUTF8StringEncoding]);
    printf("nil %d web %s start %d equal %d child %s\n", scope_of(u) != nil, text(scope_of(web)), [web startAccessingSecurityScopedResource], [u isEqual:[NSURL fileURLWithPath:file]],
        text(scope_of([u URLByAppendingPathComponent:@"x"])));
}

static void
extensions(void)
{
    Class extension = NSClassFromString(@"NSExtension");
    NSDictionary *none = @{ @"NSExtensionPointName" : @"org.finch.none" };
    NSError *e = nil;
    printf("identifier %s", text([extension extensionWithIdentifier:@"org.finch.none" error:&e]));
    printf(" %s %ld %s\n", text(e.domain), (long)e.code, text(e.userInfo));
    TRY("nil identifier", [extension extensionWithIdentifier:(id)nil error:&e]);
    TRY("init", (void)[[extension alloc] init]);
    e = nil;
    printf("matching %s", text([extension extensionsWithMatchingAttributes:none error:&e]));
    printf(" %s info %s\n", text(e), text([extension extensionInfoForCurrentProcess]));
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [extension extensionsWithMatchingAttributes:none completion:^(NSArray *found, NSError *error) {
        printf("completion %s %s main %d\n", text(found), text(error), [NSThread isMainThread]);
        dispatch_semaphore_signal(done);
    }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    id token = [extension beginMatchingExtensionsWithAttributes:none completion:^(NSArray *found, NSError *error) {
        printf("begun %s %s\n", text(found), text(error));
        dispatch_semaphore_signal(done);
    }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    printf("token %d\n", token != nil);
    [extension endMatchingExtensions:token];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    NSDictionary *items = @{ @"extensionItems" : @[ @{ @"attachments" : @[ @{ @"registeredTypeIdentifiers" : @[ @"public.jpeg" ] }, @{ @"registeredTypeIdentifiers" : @[ @"public.url" ] } ] } ] };
    for (NSString *rule in @[ @"TRUEPREDICATE", @"FALSEPREDICATE", @"bad (",
             @"SUBQUERY(extensionItems,$e,SUBQUERY($e.attachments,$a,ANY $a.registeredTypeIdentifiers UTI-CONFORMS-TO \"public.image\").@count==1).@count==1",
             @"SUBQUERY(extensionItems,$e,SUBQUERY($e.attachments,$a,ANY $a.registeredTypeIdentifiers UTI-CONFORMS-TO \"public.movie\").@count==1).@count==1" ])
        printf("rule %s: %d %s\n", rule.UTF8String, [extension evaluateActivationRule:rule withExtensionItemsRepresentation:items], text([extension predicateForActivationRule:rule]));
}

static void
types(void)
{
    NSDictionary *v = @{ @"s" : @"public.jpeg", @"n" : [NSNull null], @"num" : @4, @"m" : @[ @"public.jpeg", @"public.url" ], @"u" : @"public.zzz", @"e" : @"" };
    for (NSString *f in @[ @"s UTI-CONFORMS-TO 'public.image'", @"s UTI-CONFORMS-TO 'Public.Image'", @"s UTI-EQUALS 'PUBLIC.JPEG'", @"s UTI-EQUALS 'public.image'", @"s UTI-CONFORMS-TO 'none.such'",
             @"ANY m UTI-CONFORMS-TO 'public.image'", @"ALL m UTI-CONFORMS-TO 'public.data'", @"NONE m UTI-CONFORMS-TO 'public.movie'", @"missing UTI-CONFORMS-TO 'public.image'",
             @"n UTI-CONFORMS-TO 'public.image'", @"num UTI-CONFORMS-TO 'public.image'", @"m UTI-EQUALS 'public.image'", @"u UTI-EQUALS 'public.zzz'", @"u UTI-CONFORMS-TO 'PUBLIC.ZZZ'",
             @"u UTI-CONFORMS-TO 'public.data'", @"e UTI-EQUALS ''", @"e UTI-CONFORMS-TO ''", @"missing UTI-EQUALS missing", @"s uti-conforms-to 'public.image'", @"s UTI-CONFORMS-TO nil",
             @"s UTI-CONFORMS-TO[c] 'public.image'", @"'public.image' UTI-CONFORMS-TO s" ])
        TRY(f.UTF8String, NSPredicate *p = [NSPredicate predicateWithFormat:f]; if ([p isKindOfClass:[NSComparisonPredicate class]])
            printf("%lu ", (unsigned long)[(NSComparisonPredicate *)p predicateOperatorType]); printf("%d", [p evaluateWithObject:v]));
}

static void
log_line(const char *message, unsigned length, BOOL banner)
{
    printf("log %u %d %s\n", length, banner, message);
}

static void
helpers(void)
{
    printf("%s | %s | %s | %s\n", _NSMethodExceptionProem([NSObject new], @selector(description)).UTF8String, _NSMethodExceptionProem([NSData class], @selector(data)).UTF8String,
        _NSMethodExceptionProem(nil, @selector(length)).UTF8String, _NSMethodExceptionProem([NSObject new], NULL).UTF8String);
    _NSSetLogCStringFunction(log_line);
    NSLog(@"hello %d \u00e9", 3);
    NSLog(@"a line\n");
    NSLog(@"");
    _NSSetLogCStringFunction(NULL);
    @autoreleasepool {
        char *bytes = strdup("bytes");
        printf("%s\n", text([[NSData alloc] initWithBytesNoCopy:bytes length:5 deallocator:NSDataDeallocatorFree]));
        void *page = mmap(NULL, 16384, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
        printf("%lu\n", (unsigned long)[[NSData alloc] initWithBytesNoCopy:page length:16384 deallocator:NSDataDeallocatorUnmap].length);
        page = mmap(NULL, 16384, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
        printf("%lu\n", (unsigned long)[[NSData alloc] initWithBytesNoCopy:page length:16384 deallocator:NSDataDeallocatorVM].length);
    }
}

int
main(void)
{
    @autoreleasepool {
        NSString *file = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-private-%d", getpid()]];
        [@"a" writeToFile:file atomically:NO encoding:NSUTF8StringEncoding error:NULL];
        mappings();
        wrappers(file);
        [[NSFileManager defaultManager] removeItemAtPath:file error:NULL];
        extensions();
        types();
        helpers();
    }
    return 0;
}
