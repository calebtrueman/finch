/* SPDX-License-Identifier: MIT OR Apache-2.0
 *
 * Private classes that apps import: NSSecurityScopedURLWrapper (a file URL sent to another
 * process with a sandbox extension for it), NSURLFileTypeMappings (extensions and MIME
 * types) and NSExtension (finding app extensions, of which Finch has none to offer yet).
 */
#import <Foundation/Foundation.h>
#include <os/log.h>
#include <xpc/xpc.h>

#include "Foundation_Finch.h"

#define FINCH_EXPORT __attribute__((visibility("default")))

extern char *sandbox_extension_issue_file(const char *extension_class, const char *path, uint32_t flags);
extern void _CFURLAttachSecurityScopeToFileURL(CFURLRef url, CFDataRef scope);

#pragma mark - NSSecurityScopedURLWrapper

FINCH_EXPORT
@interface NSSecurityScopedURLWrapper : NSObject <NSSecureCoding> {
    BOOL _readonly;
    NSData *_scope;   /* the sandbox extension's token, with its zero byte */
    NSURL *_url;
    NSString *_providerIdentifier, *_domainIdentifier, *_itemIdentifier;
}
@end

@implementation NSSecurityScopedURLWrapper

+ (BOOL)supportsSecureCoding { return YES; }

- (instancetype)initWithURL:(NSURL *)url readonly:(BOOL)readonly scope:(NSData *)scope
{
    if ((self = [super init])) {
        _url = [url retain];
        _readonly = readonly;
        _scope = [scope copy];
    }
    return self;
}

- (instancetype)initWithURL:(NSURL *)url readonly:(BOOL)readonly extensionClass:(const char *)extensionClass
{
    char *token = [url isFileURL] ? sandbox_extension_issue_file(extensionClass, [url fileSystemRepresentation], 0) : NULL;
    NSData *scope = token ? [NSData dataWithBytes:token length:strlen(token) + 1] : nil;
    free(token);
    return [self initWithURL:url readonly:readonly scope:scope];
}

- (instancetype)initWithURL:(NSURL *)url readonly:(BOOL)readonly
{
    return [self initWithURL:url readonly:readonly extensionClass:readonly ? "com.apple.app-sandbox.read" : "com.apple.app-sandbox.read-write"];
}

- (instancetype)initWithURL:(NSURL *)url { return [self initWithURL:url readonly:NO]; }

/* A file provider's item, without a URL. */
- (instancetype)initWithProviderIdentifier:(NSString *)provider domainIdentifier:(NSString *)domain itemIdentifier:(NSString *)item
{
    if ((self = [self initWithURL:nil readonly:YES scope:nil])) {
        _providerIdentifier = [provider copy];
        _domainIdentifier = [domain copy];
        _itemIdentifier = [item copy];
    }
    return self;
}

- (instancetype)initWithCoder:(NSCoder *)coder
{
    NSData *scope = [coder decodeObjectOfClass:[NSData class] forKey:@"scope"];
    self = [self initWithURL:[coder decodeObjectOfClass:[NSURL class] forKey:@"url"] readonly:[coder decodeBoolForKey:@"readonly"] scope:scope];
    if (self && scope && _url) _CFURLAttachSecurityScopeToFileURL((CFURLRef)_url, (CFDataRef)scope);
    return self;
}

- (void)encodeWithCoder:(NSCoder *)coder
{
    [coder encodeBool:_readonly forKey:@"readonly"];
    if (_url) [coder encodeObject:_url forKey:@"url"];
    if (_scope) [coder encodeObject:_scope forKey:@"scope"];
}

- (void)dealloc
{
    [_scope release];
    [_url release];
    [_providerIdentifier release];
    [_domainIdentifier release];
    [_itemIdentifier release];
    [super dealloc];
}

- (NSURL *)url { return _url; }
- (NSData *)_scope { return _scope; }
- (BOOL)isReadonly { return _readonly; }
- (BOOL)isBackedByFileProvider { return NO; }
- (NSString *)providerIdentifier { return _providerIdentifier; }
- (NSString *)domainIdentifier { return _domainIdentifier; }
- (NSString *)itemIdentifier { return _itemIdentifier; }

- (NSString *)description
{
    return [NSString stringWithFormat:@"%@URL: %@\nReadonly: %d\nHas security scope: %d\n", [super description], _url, _readonly, _scope != nil];
}
@end

#pragma mark - NSURLFileTypeMappings

FINCH_EXPORT
@interface NSURLFileTypeMappings : NSObject
@end

/* Types of files the web serves and their extensions, the preferred one first. */
static NSString *const mappings =
    @"text/html html,htm,shtml,jhtml|text/plain txt,asc,text|text/css css|text/javascript js|text/xml xml,xsl|text/markdown md|text/csv csv|text/calendar ics|"
    @"text/rtf rtf|application/json json|application/pdf pdf|application/zip zip|application/x-javascript js|application/xhtml+xml xhtml,xhtm|"
    @"application/x-webarchive webarchive|application/x-diskcopy smi,dmg|application/x-tar tar|application/x-gzip gz,tgz,cpgz|application/x-bzip2 bz2|"
    @"application/msword doc|application/vnd.ms-excel xls|application/vnd.ms-powerpoint ppt|"
    @"application/vnd.openxmlformats-officedocument.wordprocessingml.document docx|application/vnd.openxmlformats-officedocument.spreadsheetml.sheet xlsx|"
    @"application/vnd.openxmlformats-officedocument.presentationml.presentation pptx|application/octet-stream dms,lha,lzh,exe,class,so,dll,iso,fla|"
    @"image/png png|image/jpeg jpg,jpeg,jpe|image/gif gif|image/tiff tiff,tif|image/svg+xml svg,svgz|image/heic heic|image/webp webp|image/bmp bmp|"
    @"audio/mpeg mp3,mpga,mp2|audio/x-wav wav|audio/x-aiff aif,aiff,aifc|audio/midi mid,midi,kar|"
    @"video/mp4 mp4|video/quicktime qt,mov|video/mpeg mpeg,mpg,mpe|video/x-msvideo avi";

static NSDictionary *extensions_of_type, *type_of_extension;

@implementation NSURLFileTypeMappings

+ (NSURLFileTypeMappings *)sharedMappings
{
    static NSURLFileTypeMappings *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableDictionary *extensions = [[NSMutableDictionary alloc] init], *types = [[NSMutableDictionary alloc] init];
        for (NSString *line in [mappings componentsSeparatedByString:@"|"]) {
            NSArray *parts = [line componentsSeparatedByString:@" "], *all = [parts[1] componentsSeparatedByString:@","];
            extensions[parts[0]] = all;
            for (NSString *extension in all) types[extension] = parts[0];
        }
        extensions_of_type = extensions;
        type_of_extension = types;
        shared = [[self alloc] init];
    });
    return shared;
}

- (NSString *)MIMETypeForExtension:(NSString *)extension { return extension ? type_of_extension[[extension lowercaseString]] : nil; }
- (NSArray *)extensionsForMIMEType:(NSString *)type { return type ? extensions_of_type[[type lowercaseString]] : nil; }
- (NSString *)preferredExtensionForMIMEType:(NSString *)type { return [[self extensionsForMIMEType:type] firstObject]; }
@end

#pragma mark - NSExtension

/* Finch doesn't find or start app extensions, so every search ends without one, as
   macOS's does where none is installed. */
FINCH_EXPORT
@interface NSExtension : NSObject
@end

@interface FinchExtensionSearch : NSObject
@property (copy) void (^completion)(NSArray *, NSError *);
@end
@implementation FinchExtensionSearch
- (void)dealloc
{
    [_completion release];
    [super dealloc];
}
@end

static NSError *
no_plug_in(void)
{
    return [NSError errorWithDomain:@"PlugInKit" code:15 userInfo:@{ NSLocalizedDescriptionKey : @"Cannot locate PlugIn" }];
}

static void
answer(void (^completion)(id, NSError *), id found, NSError *error)
{
    if (completion) dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{ completion(found, error); });
}

@implementation NSExtension

- (instancetype)init
{
    [self release];
    [NSException raise:NSInternalInconsistencyException format:@"Unable to create null NSExtensions!"];
    return nil;
}

+ (NSExtension *)extensionWithIdentifier:(NSString *)identifier excludingDisabledExtensions:(BOOL)enabledOnly error:(NSError **)error
{
    (void)enabledOnly;
    /* (not finding it isn't an error; a nil identifier raises) */
    return [[self extensionsWithMatchingAttributes:[NSDictionary dictionaryWithObject:identifier forKey:@"NSExtensionIdentifier"] error:error] firstObject];
}

+ (NSExtension *)extensionWithIdentifier:(NSString *)identifier error:(NSError **)error
{
    return [self extensionWithIdentifier:identifier excludingDisabledExtensions:YES error:error];
}

+ (void)extensionWithURL:(NSURL *)url completion:(void (^)(NSExtension *, NSError *))completion
{
    (void)url;
    answer(completion, nil, no_plug_in());
}

+ (void)extensionWithUUID:(NSUUID *)uuid completion:(void (^)(NSExtension *, NSError *))completion
{
    (void)uuid;
    answer(completion, nil, no_plug_in());
}

+ (NSArray *)extensionsWithMatchingAttributes:(NSDictionary *)attributes error:(NSError **)error
{
    (void)attributes;
    if (error) *error = nil;
    return @[];
}

+ (void)extensionsWithMatchingAttributes:(NSDictionary *)attributes completion:(void (^)(NSArray *, NSError *))completion
{
    (void)attributes;
    answer(completion, @[], nil);
}

/* The token is a search that goes on, though nothing new ever turns up: its completion is
   called at once and again when it's ended. */
+ (id)beginMatchingExtensionsWithAttributes:(NSDictionary *)attributes completion:(void (^)(NSArray *, NSError *))completion
{
    (void)attributes;
    answer(completion, @[], nil);
    FinchExtensionSearch *search = [[[FinchExtensionSearch alloc] init] autorelease];
    search.completion = completion;
    return search;
}

+ (void)endMatchingExtensions:(id)token
{
    if (![token isKindOfClass:[FinchExtensionSearch class]]) return;
    answer([token completion], nil, [NSError errorWithDomain:@"PlugInKit" code:13 userInfo:@{ NSLocalizedDescriptionKey : @"query cancelled" }]);
    [token setCompletion:nil];
}
+ (NSDictionary *)extensionInfoForCurrentProcess { return nil; }

/* An extension's rule for what it takes, when written as a predicate. (Rules written as a
   dictionary aren't read: nothing matches them.) */
+ (NSPredicate *)predicateForActivationRule:(id)rule
{
    if (![rule isKindOfClass:[NSString class]]) return nil;
    @try {
        return [NSPredicate predicateWithFormat:rule argumentArray:nil];
    } @catch (NSException *malformed) {
        return nil;
    }
}

+ (BOOL)evaluateActivationRule:(id)rule withExtensionItemsRepresentation:(id)items error:(NSError **)error
{
    if (error) *error = nil;
    return [[self predicateForActivationRule:rule] evaluateWithObject:items];
}

+ (BOOL)evaluateActivationRule:(id)rule withExtensionItemsRepresentation:(id)items
{
    return [self evaluateActivationRule:rule withExtensionItemsRepresentation:items error:NULL];
}
@end

static void
refuse(xpc_connection_t peer)
{
    os_log_error(OS_LOG_DEFAULT, "app extensions aren't supported yet: refusing a connection");
    xpc_connection_set_event_handler(peer, ^(xpc_object_t event) { (void)event; });
    xpc_connection_resume(peer);
    xpc_connection_cancel(peer);
}

/* An app extension's main function: it serves its host over XPC, so run by hand it ends as
   any XPC service does. No host of Finch's starts one yet, so connections are refused. */
FINCH_EXPORT int
NSExtensionMain(int argc, char *argv[])
{
    (void)argc, (void)argv;
    xpc_main(refuse);
}
