/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * TranslationServices.h: data of one type made into another. As on macOS, there are
 * translations between the encodings of plain text (the Mac's own ends of lines go with its
 * encoding and with UTF-16 in the processor's order), and
 * from pictures to every type ImageIO writes. No translation is of files.
 */
#import <ApplicationServices/ApplicationServices.h>
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>

/* CF's runtime class interface (CFRuntime.h, private to CF). */
typedef struct {
    CFIndex version;
    const char *className;
    void (*init)(CFTypeRef);
    CFTypeRef (*copy)(CFAllocatorRef, CFTypeRef);
    void (*finalize)(CFTypeRef);
    Boolean (*equal)(CFTypeRef, CFTypeRef);
    CFHashCode (*hash)(CFTypeRef);
    CFStringRef (*copyFormattingDesc)(CFTypeRef, CFDictionaryRef);
    CFStringRef (*copyDebugDesc)(CFTypeRef);
    void (*reclaim)(CFTypeRef);
    uint32_t (*refcount)(intptr_t, CFTypeRef);
    uintptr_t requiredAlignment;
} RuntimeClass;
extern CFTypeID _CFRuntimeRegisterClass(const RuntimeClass *cls);
extern CFTypeRef _CFRuntimeCreateInstance(CFAllocatorRef allocator, CFTypeID typeID, CFIndex extraBytes, unsigned char *category);

struct OpaqueTranslationRef {
    uintptr_t isa;
    uint64_t info;
    CFStringRef source, destination;
    TranslationFlags flags;
};

static struct OpaqueTranslationRef *of(CFTypeRef translation) { return (struct OpaqueTranslationRef *)translation; }

static void
finalize(CFTypeRef translation)
{
    CFRelease(of(translation)->source);
    CFRelease(of(translation)->destination);
}

static CFStringRef
describe(CFTypeRef translation)
{
    return CFStringCreateWithFormat(NULL, NULL, CFSTR("%@ to %@"), of(translation)->source, of(translation)->destination);
}

static const RuntimeClass translation_class = {.className = "Translation", .finalize = finalize, .copyDebugDesc = describe};

CFTypeID
TranslationGetTypeID(void)
{
    static CFTypeID type;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        type = _CFRuntimeRegisterClass(&translation_class);
    });
    return type;
}

#define UTF8 @"public.utf8-plain-text"
#define UTF16 @"public.utf16-plain-text"
#define UTF16_EXTERNAL @"public.utf16-external-plain-text"
#define MAC @"com.apple.traditional-mac-plain-text"

static NSArray *
destinations(NSString *source)
{
    NSArray *texts = [@{UTF8 : @[ UTF16_EXTERNAL, MAC, UTF16 ], UTF16 : @[ UTF16_EXTERNAL, MAC ], UTF16_EXTERNAL : @[ UTF16 ]} objectForKey:source];
    if (texts)
        return texts;
    if (![[(NSArray *)CGImageSourceCopyTypeIdentifiers() autorelease] containsObject:source] || [source isEqualToString:@"com.adobe.pdf"])
        return @[];
    NSMutableArray *pictures = [[(NSArray *)CGImageDestinationCopyTypeIdentifiers() autorelease] mutableCopy];
    [pictures removeObject:source];
    [pictures removeObject:@"com.adobe.pdf"];
    return [pictures autorelease];
}

static TranslationRef
make(NSString *source, NSString *destination, TranslationFlags flags)
{
    struct OpaqueTranslationRef *made = of(_CFRuntimeCreateInstance(NULL, TranslationGetTypeID(), sizeof(struct OpaqueTranslationRef) - 16, NULL));
    made->source = CFStringCreateCopy(NULL, (CFStringRef)source);
    made->destination = CFStringCreateCopy(NULL, (CFStringRef)destination);
    made->flags = flags;
    return made;
}

OSStatus
TranslationCreate(CFStringRef inSourceType, CFStringRef inDestinationType, TranslationFlags inTranslationFlags, TranslationRef *outTranslation)
{
    if (!inSourceType || !inDestinationType || !inTranslationFlags || !outTranslation)
        return paramErr;
    @autoreleasepool {
        if (inTranslationFlags != kTranslationDataTranslation || ![destinations((NSString *)inSourceType) containsObject:(id)inDestinationType])
            return noTranslationPathErr;
        *outTranslation = make((NSString *)inSourceType, (NSString *)inDestinationType, inTranslationFlags);
    }
    return noErr;
}

/* Every type that one of the sources, which are in the order of preference, can be made into. */
OSStatus
TranslationCreateWithSourceArray(CFArrayRef inSourceTypes, TranslationFlags inTranslationFlags, CFArrayRef *outDestinationTypes, CFDictionaryRef *outTranslations)
{
    if (!inSourceTypes || !inTranslationFlags || !outDestinationTypes || !outTranslations)
        return paramErr;
    @autoreleasepool {
        NSMutableArray *types = [NSMutableArray array];
        NSMutableDictionary *translations = [NSMutableDictionary dictionary];
        for (NSString *source in (NSArray *)inSourceTypes) {
            for (NSString *type in inTranslationFlags == kTranslationDataTranslation ? destinations(source) : @[]) {
                if (translations[type] || CFArrayContainsValue(inSourceTypes, CFRangeMake(0, CFArrayGetCount(inSourceTypes)), type))
                    continue;
                TranslationRef translation = make(source, type, inTranslationFlags);
                translations[type] = (id)translation;
                [types addObject:type];
                CFRelease(translation);
            }
        }
        if (!types.count)
            return noTranslationPathErr;
        *outDestinationTypes = (CFArrayRef)[types copy];
        *outTranslations = (CFDictionaryRef)[translations copy];
    }
    return noErr;
}

static NSData *
translate(NSString *from, NSString *to, NSData *data)
{
    NSStringEncoding encoding = [from isEqualToString:UTF8] ? NSUTF8StringEncoding : [from isEqualToString:UTF16] ? NSUTF16LittleEndianStringEncoding :
                                [from isEqualToString:UTF16_EXTERNAL] ? NSUTF16BigEndianStringEncoding : 0;
    if (encoding) {
        const UInt8 *p = data.bytes;
        if (encoding == NSUTF16BigEndianStringEncoding && data.length >= 2 && ((p[0] == 0xfe && p[1] == 0xff) || (p[0] == 0xff && p[1] == 0xfe))) {
            if (p[0] == 0xff)
                encoding = NSUTF16LittleEndianStringEncoding;
            data = [data subdataWithRange:NSMakeRange(2, data.length - 2)];
        }
        NSString *text = [[[NSString alloc] initWithData:data encoding:encoding] autorelease];
        if (![to isEqualToString:UTF16_EXTERNAL])
            text = [text stringByReplacingOccurrencesOfString:@"\n" withString:@"\r"];
        if (!text || [to isEqualToString:UTF16])
            return [text dataUsingEncoding:NSUTF16LittleEndianStringEncoding];
        if ([to isEqualToString:MAC])
            return [text dataUsingEncoding:NSMacOSRomanStringEncoding allowLossyConversion:YES];
        NSMutableData *external = [NSMutableData dataWithBytes:"\xff\xfe" length:2];
        [external appendData:[text dataUsingEncoding:NSUTF16LittleEndianStringEncoding]];
        return external;
    }
    CGImageSourceRef source = CGImageSourceCreateWithData((CFDataRef)data, (CFDictionaryRef) @{(id)kCGImageSourceTypeIdentifierHint : from});
    NSMutableData *made = [NSMutableData data];
    bool done = false;
    if (source && CGImageSourceGetCount(source)) {
        CGImageDestinationRef file = CGImageDestinationCreateWithData((CFMutableDataRef)made, (CFStringRef)to, 1, NULL);
        if (file) {
            CGImageDestinationAddImageFromSource(file, source, 0, NULL);
            done = CGImageDestinationFinalize(file);
            CFRelease(file);
        }
    }
    if (source)
        CFRelease(source);
    return done ? made : nil;
}

OSStatus
TranslationPerformForData(TranslationRef inTranslation, CFDataRef inSourceData, CFDataRef *outDestinationData)
{
    if (!inTranslation)
        return badTranslationRefErr;
    if (!inSourceData || !outDestinationData)
        return paramErr;
    @autoreleasepool {
        NSData *made = translate((NSString *)of(inTranslation)->source, (NSString *)of(inTranslation)->destination, (NSData *)inSourceData);
        if (!made)
            return coreFoundationUnknownErr; /* -4960 */
        *outDestinationData = (CFDataRef)[made retain];
    }
    return noErr;
}

OSStatus
TranslationPerformForFile(TranslationRef inTranslation, const FSRef *inSourceFile, const FSRef *inDestinationDirectory, CFStringRef inDestinationName, FSRef *outTranslatedFile)
{
    (void)inDestinationDirectory, (void)inDestinationName;
    return !inTranslation ? badTranslationRefErr : !inSourceFile || !outTranslatedFile ? paramErr : badTranslationRefErr;
}

OSStatus
TranslationPerformForURL(TranslationRef inTranslation, CFURLRef inSourceURL, CFURLRef inDestinationURL, CFURLRef *outTranslatedURL)
{
    (void)inDestinationURL, (void)outTranslatedURL;
    return !inTranslation ? badTranslationRefErr : !inSourceURL ? paramErr : badTranslationRefErr;
}

OSStatus
TranslationCopySourceType(TranslationRef inTranslation, CFStringRef *outSourceType)
{
    if (!inTranslation || !outSourceType)
        return inTranslation ? paramErr : badTranslationRefErr;
    *outSourceType = CFRetain(of(inTranslation)->source);
    return noErr;
}

OSStatus
TranslationCopyDestinationType(TranslationRef inTranslation, CFStringRef *outDestinationType)
{
    if (!inTranslation || !outDestinationType)
        return inTranslation ? paramErr : badTranslationRefErr;
    *outDestinationType = CFRetain(of(inTranslation)->destination);
    return noErr;
}

OSStatus
TranslationGetTranslationFlags(TranslationRef inTranslation, TranslationFlags *outTranslationFlags)
{
    if (!inTranslation || !outTranslationFlags)
        return inTranslation ? paramErr : badTranslationRefErr;
    *outTranslationFlags = of(inTranslation)->flags;
    return noErr;
}
