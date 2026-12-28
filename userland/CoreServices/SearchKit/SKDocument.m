/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* SearchKit's documents: a scheme, a name and the document they're in; a URL is such a chain of its path's parts. */
#import "SearchKit_Finch.h"

struct document {
    CFRuntimeBase base;
    CFStringRef scheme, name;
    SKDocumentRef parent;
};

static void
document_finalize(CFTypeRef value)
{
    struct document *document = (struct document *)value;
    CFRelease(document->scheme);
    if (document->name)
        CFRelease(document->name);
    if (document->parent)
        CFRelease(document->parent);
}

static Boolean
same(CFTypeRef a, CFTypeRef b)
{
    return a == b || (a && b && CFEqual(a, b));
}

static Boolean
document_equal(CFTypeRef one, CFTypeRef other)
{
    const struct document *a = one, *b = other;
    return same(a->scheme, b->scheme) && same(a->name, b->name) && same(a->parent, b->parent);
}

static CFHashCode
document_hash(CFTypeRef value)
{
    const struct document *document = value;
    return CFHash(document->scheme) ^ (document->name ? CFHash(document->name) : 0) ^ (document->parent ? CFHash(document->parent) * 31 : 0);
}

static CFStringRef
document_describe(CFTypeRef value)
{
    CFURLRef url = SKDocumentCopyURL(value);
    CFStringRef text = CFStringCreateWithFormat(NULL, NULL, CFSTR("<SKDocument %p>{%@}"), value, url ? CFURLGetString(url) : CFSTR(""));
    if (url)
        CFRelease(url);
    return text;
}

static const CFRuntimeClass document_class = {.className = "SKDocument", .finalize = document_finalize, .equal = document_equal, .hash = document_hash, .copyDebugDesc = document_describe};

CFTypeID
SKDocumentGetTypeID(void)
{
    static CFTypeID type;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        type = _CFRuntimeRegisterClass(&document_class);
    });
    return type;
}

static const struct document *
document_of(SKDocumentRef document)
{
    return document && CFGetTypeID(document) == SKDocumentGetTypeID() ? document : NULL;
}

SKDocumentRef
SKDocumentCreate(CFStringRef scheme, SKDocumentRef parent, CFStringRef name)
{
    if (!scheme && document_of(parent))
        scheme = document_of(parent)->scheme;
    if (!scheme || !name)
        return NULL;
    struct document *document = (struct document *)_CFRuntimeCreateInstance(NULL, SKDocumentGetTypeID(), sizeof *document - sizeof(CFRuntimeBase), NULL);
    if (!document)
        return NULL;
    document->scheme = CFStringCreateCopy(NULL, scheme);
    document->name = CFStringCreateCopy(NULL, name);
    document->parent = document_of(parent) ? CFRetain(parent) : NULL;
    return document;
}

SKDocumentRef
SKDocumentCreateWithURL(CFURLRef url)
{
    if (!url)
        return NULL;
    @autoreleasepool {
        NSURL *whole = [(NSURL *)url absoluteURL];
        NSString *scheme = whole.scheme;
        NSArray<NSString *> *parts;
        if (whole.isFileURL) {
            parts = [whole.path componentsSeparatedByString:@"/"];
        } else {
            NSString *rest = whole.absoluteString; /* (a query is divided like the path) */
            parts = [[rest substringFromIndex:MIN(scheme.length + 1, rest.length)] componentsSeparatedByString:@"/"];
        }
        NSUInteger all = 0;
        for (NSString *part in parts)
            all += part.length > 0;
        if (whole.isFileURL ? !all : all == 1 && [whole.path isEqualToString:@"/"]) /* nothing but a disk or a server */
            return SKDocumentCreate((CFStringRef)scheme, NULL, all ? (CFStringRef)[[parts componentsJoinedByString:@""] stringByAppendingString:@"/"] : CFSTR(""));
        SKDocumentRef document = NULL;
        for (NSString *part in parts) {
            if (!part.length)
                continue;
            SKDocumentRef next = SKDocumentCreate((CFStringRef)scheme, document, (CFStringRef)part);
            if (document)
                CFRelease(document);
            document = next;
        }
        return document;
    }
}

CFURLRef
SKDocumentCopyURL(SKDocumentRef reference)
{
    const struct document *document = document_of(reference);
    if (!document)
        return NULL;
    @autoreleasepool {
        NSMutableArray *parts = [NSMutableArray array];
        for (const struct document *each = document; each; each = document_of(each->parent))
            [parts insertObject:(NSString *)each->name atIndex:0];
        NSString *path = [parts componentsJoinedByString:@"/"], *scheme = (NSString *)document->scheme;
        if ([scheme isEqualToString:@"file"])
            return (CFURLRef)[[NSURL fileURLWithPath:[@"/" stringByAppendingString:path] isDirectory:NO] retain];
        NSString *text = [NSString stringWithFormat:@"%@://%@", scheme, path];
        NSURL *url = [NSURL URLWithString:text];
        if (!url) {
            CFStringRef escaped = CFURLCreateStringByAddingPercentEscapes(NULL, (CFStringRef)text, CFSTR("%#"), NULL, kCFStringEncodingUTF8);
            url = [NSURL URLWithString:(NSString *)escaped];
            CFRelease(escaped);
        }
        return (CFURLRef)[url retain];
    }
}

CFStringRef SKDocumentGetSchemeName(SKDocumentRef document) { return document_of(document) ? document_of(document)->scheme : NULL; }
CFStringRef SKDocumentGetName(SKDocumentRef document) { return document_of(document) ? document_of(document)->name : NULL; }
SKDocumentRef SKDocumentGetParent(SKDocumentRef document) { return document_of(document) ? document_of(document)->parent : NULL; }
