/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The text in a file, for queries about kMDItemTextContent. macOS has importers write it into Spotlight's
 * index; Finch reads the file when it's asked for: plain text, source, HTML and XML itself, formatted
 * documents through the attributed strings' readers (UIFoundation), PDFs through PDFKit. Both are loaded when first
 * needed, as they are above this framework. Runs of blanks are one space, so that a phrase is found over a line's end.
 */
#import "Metadata_Finch.h"
#include <dlfcn.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

enum { MOST_TEXT = 8 << 20, MOST_DOCUMENT = 64 << 20 };

@interface NSAttributedString (Documents)
- (instancetype)initWithURL:(NSURL *)url options:(NSDictionary *)options documentAttributes:(NSDictionary **)attrs error:(NSError **)error;
@end
@interface NSObject (PDF)
- (instancetype)initWithURL:(NSURL *)url;
- (NSString *)string;
@end

static NSString *
one_space(NSString *s)
{
    NSUInteger n = s.length, out = 0;
    unichar *c = n ? malloc(n * sizeof *c) : NULL;
    if (!c)
        return @"";
    [s getCharacters:c range:NSMakeRange(0, n)];
    BOOL blank = YES;
    for (NSUInteger i = 0; i < n; i++) {
        BOOL b = c[i] <= ' ' || c[i] == 0xa0 || c[i] == 0x2028 || c[i] == 0x2029;
        if (!b)
            c[out++] = c[i];
        else if (!blank)
            c[out++] = ' ';
        blank = b;
    }
    return [[[NSString alloc] initWithCharactersNoCopy:c length:out freeWhenDone:YES] autorelease];
}

/* As text, or nil when it's something else after all. */
static NSString *
decoded(NSData *d)
{
    const unsigned char *b = d.bytes;
    NSUInteger n = d.length;
    if (n >= 2 && ((b[0] == 0xff && b[1] == 0xfe) || (b[0] == 0xfe && b[1] == 0xff)))
        return [[[NSString alloc] initWithData:d encoding:NSUTF16StringEncoding] autorelease];
    if (memchr(b, 0, MIN(n, (NSUInteger)8192)))
        return nil;
    /* (a character may have been cut in two at the end of what was read) */
    for (NSUInteger cut = 0; cut < 4 && cut < n; cut++) {
        NSString *s = [[[NSString alloc] initWithBytes:b length:n - cut encoding:NSUTF8StringEncoding] autorelease];
        if (s)
            return s;
    }
    return [[[NSString alloc] initWithData:d encoding:NSWindowsCP1252StringEncoding] autorelease]
               ?: [[[NSString alloc] initWithData:d encoding:NSISOLatin1StringEncoding] autorelease];
}

/* What is between a page's tags. */
static NSString *
without_tags(NSString *s)
{
    NSMutableString *out = [NSMutableString stringWithCapacity:s.length / 2];
    NSScanner *in = [NSScanner scannerWithString:s];
    in.charactersToBeSkipped = nil;
    NSSet *inside = [NSSet setWithObjects:@"a", @"abbr", @"b", @"big", @"cite", @"code", @"em", @"font", @"i", @"mark", @"s", @"small", @"span", @"strong", @"sub", @"sup", @"u", @"wbr", nil];
    while (!in.atEnd) {
        NSString *text = nil;
        if ([in scanUpToString:@"<" intoString:&text])
            [out appendString:text];
        if (![in scanString:@"<" intoString:NULL])
            break;
        NSString *skipped = nil, *tag = nil;
        NSUInteger at = in.scanLocation;
        [in scanString:@"/" intoString:NULL];
        [in scanCharactersFromSet:NSCharacterSet.alphanumericCharacterSet intoString:&tag];
        in.scanLocation = at;
        for (NSString *t in @[ @"!--", @"script", @"style" ])
            if ([in scanString:t intoString:NULL]) {
                skipped = [t isEqualToString:@"!--"] ? @"-->" : [@"</" stringByAppendingString:t];
                break;
            }
        if (skipped)
            [in scanUpToString:skipped intoString:NULL];
        [in scanUpToString:@">" intoString:NULL];
        [in scanString:@">" intoString:NULL];
        if (![inside containsObject:tag.lowercaseString ?: @""]) /* (these may be in the middle of a word) */
            [out appendString:@" "];
    }
    NSDictionary *named = @{@"nbsp" : @" ", @"mdash" : @"\u2014", @"ndash" : @"\u2013", @"hellip" : @"\u2026", @"rsquo" : @"\u2019",
                            @"lsquo" : @"\u2018", @"ldquo" : @"\u201c", @"rdquo" : @"\u201d"};
    return [(NSString *)CFXMLCreateStringByUnescapingEntities(NULL, (CFStringRef)out, (CFDictionaryRef)named) autorelease] ?: out;
}

static NSString *
document(NSString *path)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{ dlopen("/System/Library/PrivateFrameworks/UIFoundation.framework/UIFoundation", RTLD_LAZY); });
    if (![NSAttributedString instancesRespondToSelector:@selector(initWithURL:options:documentAttributes:error:)])
        return nil;
    return [[[NSAttributedString alloc] initWithURL:[NSURL fileURLWithPath:path] options:@{} documentAttributes:NULL error:NULL] autorelease].string;
}

static NSString *
pdf(NSString *path)
{
    static Class reader;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dlopen("/System/Library/Frameworks/PDFKit.framework/PDFKit", RTLD_LAZY);
        reader = NSClassFromString(@"PDFDocument");
    });
    return [[[[reader alloc] initWithURL:[NSURL fileURLWithPath:path]] autorelease] string];
}

CFStringRef
_FinchMDCopyTextContent(CFStringRef where)
{
    if (!where)
        return NULL;
    @autoreleasepool {
        NSString *path = (NSString *)where, *text = nil;
        struct stat st;
        if (stat(path.fileSystemRepresentation, &st) != 0 || (st.st_flags & SF_DATALESS)) /* (reading would fetch it) */
            return NULL;
        NSSet *types = [NSSet setWithArray:FinchMDAttribute(path, (id)kMDItemContentTypeTree) ?: @[]];
        static NSSet *formatted;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            formatted = [[NSSet alloc] initWithObjects:@"public.rtf", @"com.apple.rtfd", @"com.microsoft.word.doc", @"org.openxmlformats.wordprocessingml.document",
                                                       @"org.oasis-open.opendocument.text", @"com.apple.webarchive", nil];
        });
        @try {
            if ([types containsObject:@"com.adobe.pdf"]) {
                text = st.st_size <= MOST_DOCUMENT ? pdf(path) : nil;
            } else if ([types intersectsSet:formatted]) {
                text = st.st_size <= MOST_DOCUMENT ? document(path) : nil;
            } else if (S_ISREG(st.st_mode) && [types containsObject:@"public.text"]) {
                int fd = open(path.fileSystemRepresentation, O_RDONLY | O_NONBLOCK);
                NSMutableData *d = [NSMutableData dataWithLength:(NSUInteger)MIN(st.st_size, (off_t)MOST_TEXT)];
                ssize_t n = fd >= 0 ? read(fd, d.mutableBytes, d.length) : -1;
                if (fd >= 0)
                    close(fd);
                if (n > 0) {
                    d.length = (NSUInteger)n;
                    text = decoded(d);
                    if (text && ([types containsObject:@"public.html"] || [types containsObject:@"public.xml"]))
                        text = without_tags(text);
                }
            }
        } @catch (NSException *e) {
            text = nil; /* (a broken document has no text) */
        }
        text = text.length ? one_space(text) : nil;
        return text.length ? (CFStringRef)[text copy] : NULL;
    }
}
