/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Writes documents. Pages that came from a file are copied object by object, so their content, fonts and
 * images are saved as they were; what PDFKit changed (annotations, form values, boxes, the outline, the
 * information dictionary) is written over them. Pages without a file, and pages or annotations that draw
 * themselves, are drawn into a small PDF first and copied from there.
 *
 * Values are Foundation objects: NSNumber, NSString (a text string), NSArray, NSDictionary (keys without
 * their slash), NSNull, and the four classes below for what Foundation has no word for.
 */
#import "PDFKitInternal.h"
#import <CommonCrypto/CommonCrypto.h>
#import <CommonCrypto/CommonRandom.h>
#include <math.h>
#include <zlib.h>
#import <objc/runtime.h>

@interface FinchPDFName : NSObject { @public NSString *name; } @end
@implementation FinchPDFName - (void)dealloc { [name release]; [super dealloc]; } @end
@interface FinchPDFReference : NSObject { @public NSUInteger number; } @end
@implementation FinchPDFReference @end
@interface FinchPDFSource : NSObject { @public CGPDFObjectRef object; CGPDFDictionaryRef dictionary; } @end   /* one or the other */
@implementation FinchPDFSource @end
@interface FinchPDFStream : NSObject { @public NSDictionary *entries; NSData *data; } @end
@implementation FinchPDFStream - (void)dealloc { [entries release]; [data release]; [super dealloc]; } @end

static id PDFName(NSString *text) { FinchPDFName *name = [[FinchPDFName new] autorelease]; name->name = [PDFUnslashed(text) copy]; return name; }
static id PDFRef(NSUInteger number) { FinchPDFReference *ref = [[FinchPDFReference new] autorelease]; ref->number = number; return ref; }
static id PDFSource(CGPDFObjectRef object) { FinchPDFSource *source = [[FinchPDFSource new] autorelease]; source->object = object; return source; }
static id PDFSourceDictionary(CGPDFDictionaryRef dictionary) { FinchPDFSource *source = [[FinchPDFSource new] autorelease]; source->dictionary = dictionary; return source; }
static id PDFStreamOf(NSDictionary *entries, NSData *data) { FinchPDFStream *stream = [[FinchPDFStream new] autorelease]; stream->entries = [entries copy]; stream->data = [data copy]; return stream; }
static NSArray *PDFRectArray(CGRect r) { return @[@(CGRectGetMinX(r)), @(CGRectGetMinY(r)), @(CGRectGetMaxX(r)), @(CGRectGetMaxY(r))]; }

/* A dictionary's entries, their values left as the source's. */
static NSMutableDictionary *PDFEntries(CGPDFDictionaryRef dictionary)
{
    NSMutableDictionary *entries = [NSMutableDictionary dictionary];
    if (dictionary) CGPDFDictionaryApplyBlock(dictionary, ^bool(const char *key, CGPDFObjectRef value, void *info) {
        NSString *name = [NSString stringWithUTF8String:key] ?: [[[NSString alloc] initWithBytes:key length:strlen(key) encoding:NSISOLatin1StringEncoding] autorelease];
        entries[name] = PDFSource(value);
        return true;
    }, NULL);
    return entries;
}

static NSData *PDFDeflate(NSData *data)
{
    uLongf length = compressBound(data.length);
    NSMutableData *result = [NSMutableData dataWithLength:length];
    if (compress2(result.mutableBytes, &length, data.bytes, data.length, Z_DEFAULT_COMPRESSION) != Z_OK) return nil;
    result.length = length;
    return result;
}

#pragma mark - The standard security handler, revision 4 (AES, 128 bits)

static const uint8_t kPad[32] = { 0x28, 0xBF, 0x4E, 0x5E, 0x4E, 0x75, 0x8A, 0x41, 0x64, 0x00, 0x4E, 0x56, 0xFF, 0xFA, 0x01, 0x08,
                                  0x2E, 0x2E, 0x00, 0xB6, 0xD0, 0x68, 0x3E, 0x80, 0x2F, 0x0C, 0xA9, 0xFE, 0x64, 0x53, 0x69, 0x7A };

static void PDFPadded(NSString *password, uint8_t out[32])
{
    NSData *bytes = [password dataUsingEncoding:NSISOLatin1StringEncoding allowLossyConversion:YES];
    size_t n = MIN(bytes.length, 32);
    memcpy(out, bytes.bytes, n);
    memcpy(out + n, kPad, 32 - n);
}
static void PDFRC4(const uint8_t key[16], uint8_t turn, uint8_t *data, size_t n)
{
    uint8_t k[16]; size_t moved = 0;
    for (int i = 0; i < 16; i++) k[i] = key[i] ^ turn;
    CCCrypt(kCCEncrypt, kCCAlgorithmRC4, 0, k, 16, NULL, data, n, data, n, &moved);
}

#pragma mark - The writer

@interface FinchPDFWriter : NSObject {
@public
    NSMutableArray *_objects;          /* each object's bytes, or NSNull until written */
    CFMutableDictionaryRef _numbers;   /* a source dictionary, array or stream to its number */
    NSMutableArray *_waiting;          /* sources given a number and not written */
    NSMutableArray *_kept;             /* what the sources live in */
    CFMutableDictionaryRef _changes;   /* a source dictionary to the entries written over its own (NSNull: gone) */
    BOOL _failed;
    NSData *_key, *_id;
}
@end

@implementation FinchPDFWriter

- (instancetype)init
{
    if ((self = [super init])) {
        _objects = [NSMutableArray new]; _waiting = [NSMutableArray new]; _kept = [NSMutableArray new];
        _numbers = CFDictionaryCreateMutable(NULL, 0, NULL, NULL);
        _changes = CFDictionaryCreateMutable(NULL, 0, NULL, &kCFTypeDictionaryValueCallBacks);
        uint8_t bytes[16];
        CCRandomGenerateBytes(bytes, sizeof bytes);
        _id = [[NSData alloc] initWithBytes:bytes length:16];
    }
    return self;
}
- (void)dealloc
{
    [_objects release]; [_waiting release]; [_kept release]; [_key release]; [_id release];
    CFRelease(_numbers); CFRelease(_changes);
    [super dealloc];
}

- (NSUInteger)reserve { [_objects addObject:[NSNull null]]; return _objects.count; }
- (void)map:(const void *)source to:(NSUInteger)number { CFDictionarySetValue(_numbers, source, (const void *)number); }
- (NSUInteger)numberOf:(const void *)source { return (NSUInteger)CFDictionaryGetValue(_numbers, source); }
- (void)keep:(CGPDFDocumentRef)document { if (document && ![_kept containsObject:(id)document]) [_kept addObject:(id)document]; }

/* Entries to write over a source dictionary's. */
- (NSMutableDictionary *)changesFor:(CGPDFDictionaryRef)dictionary
{
    NSMutableDictionary *changes = (NSMutableDictionary *)CFDictionaryGetValue(_changes, dictionary);
    if (!changes) { changes = [NSMutableDictionary dictionary]; CFDictionarySetValue(_changes, dictionary, changes); }
    return changes;
}

#pragma mark Bytes

- (NSData *)encrypted:(NSData *)data in:(NSUInteger)number
{
    if (!_key || !number) return data;
    uint8_t seed[16 + 5 + 4], key[16];
    memcpy(seed, _key.bytes, 16);
    seed[16] = (uint8_t)number; seed[17] = (uint8_t)(number >> 8); seed[18] = (uint8_t)(number >> 16); seed[19] = seed[20] = 0;
    memcpy(seed + 21, "sAlT", 4);
    CC_MD5(seed, sizeof seed, key);
    NSMutableData *out = [NSMutableData dataWithLength:16 + data.length + 16];
    CCRandomGenerateBytes(out.mutableBytes, 16);
    size_t moved = 0;
    if (CCCrypt(kCCEncrypt, kCCAlgorithmAES, kCCOptionPKCS7Padding, key, 16, out.bytes, data.bytes, data.length, (uint8_t *)out.mutableBytes + 16, data.length + 16, &moved) != kCCSuccess) {
        _failed = YES;
        return nil;
    }
    out.length = 16 + moved;
    return out;
}

static void PDFAppend(NSMutableData *out, const char *text) { [out appendBytes:text length:strlen(text)]; }

static void PDFAppendNumber(NSMutableData *out, double value)
{
    char text[64];
    if (!isfinite(value)) value = 0;
    if (value == floor(value) && fabs(value) < 1e15) snprintf(text, sizeof text, "%lld", (long long)value);
    else {
        snprintf(text, sizeof text, "%.6f", value);
        char *end = text + strlen(text) - 1;
        while (*end == '0') *end-- = 0;
        if (*end == '.') *end = 0;
        if (!strcmp(text, "-0")) strcpy(text, "0");
    }
    PDFAppend(out, text);
}

static void PDFAppendName(NSMutableData *out, const char *name)
{
    PDFAppend(out, "/");
    for (const unsigned char *p = (const unsigned char *)name; *p; p++) {
        char text[4];
        if (*p <= ' ' || *p > '~' || strchr("#()<>[]{}/%", *p)) snprintf(text, sizeof text, "#%02X", *p);
        else { text[0] = (char)*p; text[1] = 0; }
        PDFAppend(out, text);
    }
}

- (void)appendBytes:(NSData *)data to:(NSMutableData *)out in:(NSUInteger)number
{
    data = [self encrypted:data in:number];
    const uint8_t *bytes = data.bytes; NSUInteger length = data.length;
    BOOL plain = YES;
    for (NSUInteger i = 0; i < length && plain; i++) plain = bytes[i] >= 32 && bytes[i] < 127;
    PDFAppend(out, plain ? "(" : "<");
    for (NSUInteger i = 0; i < length; i++) {
        char text[4];
        if (!plain) snprintf(text, sizeof text, "%02X", bytes[i]);
        else if (strchr("()\\", bytes[i])) { text[0] = '\\'; text[1] = (char)bytes[i]; text[2] = 0; }
        else { text[0] = (char)bytes[i]; text[1] = 0; }
        PDFAppend(out, text);
    }
    PDFAppend(out, plain ? ")" : ">");
}

- (void)appendText:(NSString *)text to:(NSMutableData *)out in:(NSUInteger)number
{
    NSData *data = [text dataUsingEncoding:NSASCIIStringEncoding];
    if (!data) {
        NSMutableData *wide = [NSMutableData dataWithBytes:"\xFE\xFF" length:2];
        [wide appendData:[text dataUsingEncoding:NSUTF16BigEndianStringEncoding]];
        data = wide;
    }
    [self appendBytes:data to:out in:number];
}

- (void)appendReference:(NSUInteger)number to:(NSMutableData *)out
{
    char text[32];
    snprintf(text, sizeof text, "%lu 0 R", (unsigned long)number);
    PDFAppend(out, text);
}

- (void)appendStream:(NSDictionary *)entries data:(NSData *)data to:(NSMutableData *)out in:(NSUInteger)number
{
    data = [self encrypted:data in:number];
    NSMutableDictionary *all = [[entries mutableCopy] autorelease];
    all[@"Length"] = @(data.length);
    [self append:all to:out in:number depth:1];
    PDFAppend(out, "\nstream\n");
    if (data) [out appendData:data];
    PDFAppend(out, "\nendstream");
}

#pragma mark Values

- (void)append:(id)value to:(NSMutableData *)out in:(NSUInteger)number depth:(int)depth
{
    if ([value isKindOfClass:[FinchPDFName class]]) PDFAppendName(out, ((FinchPDFName *)value)->name.UTF8String);
    else if ([value isKindOfClass:[FinchPDFReference class]]) [self appendReference:((FinchPDFReference *)value)->number to:out];
    else if ([value isKindOfClass:[FinchPDFSource class]]) {
        FinchPDFSource *source = value;
        if (source->dictionary) [self appendSourceDictionary:source->dictionary to:out in:number depth:depth];
        else [self appendSource:source->object to:out in:number depth:depth];
    }
    else if ([value isKindOfClass:[FinchPDFStream class]]) {
        /* a stream is always its own object */
        NSUInteger own = [self reserve];
        [self setObject:value at:own];
        [self appendReference:own to:out];
    }
    else if ([value isKindOfClass:[NSNumber class]]) {
        if (CFGetTypeID((CFTypeRef)value) == CFBooleanGetTypeID()) PDFAppend(out, [value boolValue] ? "true" : "false");
        else PDFAppendNumber(out, [value doubleValue]);
    }
    else if ([value isKindOfClass:[NSString class]]) [self appendText:value to:out in:number];
    else if ([value isKindOfClass:[NSData class]]) [self appendBytes:value to:out in:number];
    else if ([value isKindOfClass:[NSArray class]]) {
        PDFAppend(out, "[");
        BOOL first = YES;
        for (id item in value) { if (!first) PDFAppend(out, " "); first = NO; [self append:item to:out in:number depth:depth + 1]; }
        PDFAppend(out, "]");
    }
    else if ([value isKindOfClass:[NSDictionary class]]) {
        PDFAppend(out, "<<");
        for (NSString *key in [[value allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
            if ([value[key] isKindOfClass:[NSNull class]]) continue;
            PDFAppend(out, " "); PDFAppendName(out, key.UTF8String); PDFAppend(out, " ");
            [self append:value[key] to:out in:number depth:depth + 1];
        }
        PDFAppend(out, " >>");
    }
    else PDFAppend(out, "null");
}

- (void)setObject:(id)value at:(NSUInteger)number
{
    NSMutableData *out = [NSMutableData data];
    if ([value isKindOfClass:[FinchPDFStream class]]) {
        FinchPDFStream *stream = value;
        NSData *packed = stream->entries[@"Filter"] ? nil : PDFDeflate(stream->data);
        NSMutableDictionary *entries = [[stream->entries mutableCopy] autorelease];
        if (packed) entries[@"Filter"] = PDFName(@"FlateDecode");
        [self appendStream:entries data:packed ?: stream->data to:out in:number];
    } else {
        [self append:value to:out in:number depth:0];
    }
    _objects[number - 1] = out;
}
- (NSUInteger)add:(id)value { NSUInteger number = [self reserve]; [self setObject:value at:number]; return number; }

#pragma mark Copying

/* A page or field that isn't part of what is being written. */
- (BOOL)isDropped:(CGPDFObjectRef)object
{
    CGPDFDictionaryRef dictionary = NULL;
    if (CGPDFObjectGetType(object) != kCGPDFObjectTypeDictionary || !CGPDFObjectGetValue(object, kCGPDFObjectTypeDictionary, &dictionary) || [self numberOf:dictionary]) return NO;
    NSString *type = PDFNameValue(dictionary, "Type");
    CGPDFObjectRef rect = NULL;
    return [type isEqualToString:@"Page"] || [type isEqualToString:@"Pages"] ||
           ([PDFNameValue(dictionary, "Subtype") isEqualToString:@"Widget"] && CGPDFDictionaryGetObject(dictionary, "Rect", &rect));
}

- (NSUInteger)numberForSource:(const void *)source object:(id)object
{
    NSUInteger number = [self numberOf:source];
    if (!number) { number = [self reserve]; [self map:source to:number]; [_waiting addObject:@[@(number), object]]; }
    return number;
}

- (void)appendEntries:(CGPDFDictionaryRef)dictionary to:(NSMutableData *)out in:(NSUInteger)number depth:(int)depth
{
    NSDictionary *changes = (NSDictionary *)CFDictionaryGetValue(_changes, dictionary);
    if (changes) {
        NSMutableDictionary *entries = PDFEntries(dictionary);
        [entries addEntriesFromDictionary:changes];
        [self append:entries to:out in:number depth:depth];
        return;
    }
    PDFAppend(out, "<<");
    CGPDFDictionaryApplyBlock(dictionary, ^bool(const char *key, CGPDFObjectRef value, void *info) {
        PDFAppend(out, " "); PDFAppendName(out, key); PDFAppend(out, " ");
        [self appendSource:value to:out in:number depth:depth + 1];
        return true;
    }, NULL);
    PDFAppend(out, " >>");
}

- (void)appendSourceDictionary:(CGPDFDictionaryRef)dictionary to:(NSMutableData *)out in:(NSUInteger)number depth:(int)depth
{
    /* anything a second place might name goes by number; so does what is nested deep, which also ends every loop */
    NSUInteger known = [self numberOf:dictionary];
    if (known || depth > 12 || CGPDFDictionaryGetCount(dictionary) > 4 || PDFNameValue(dictionary, "Type") || CFDictionaryGetValue(_changes, dictionary)) {
        [self appendReference:known ?: [self numberForSource:dictionary object:PDFSourceDictionary(dictionary)] to:out];
        return;
    }
    [self appendEntries:dictionary to:out in:number depth:depth];
}

- (void)appendSource:(CGPDFObjectRef)object to:(NSMutableData *)out in:(NSUInteger)number depth:(int)depth
{
    CGPDFBoolean b; CGPDFInteger i; CGPDFReal r; const char *name; CGPDFStringRef string; CGPDFArrayRef array; CGPDFDictionaryRef dictionary; CGPDFStreamRef stream;
    CGPDFObjectType type = CGPDFObjectGetType(object);
    switch (type) {
    case kCGPDFObjectTypeBoolean: CGPDFObjectGetValue(object, type, &b); PDFAppend(out, b ? "true" : "false"); break;
    case kCGPDFObjectTypeInteger: CGPDFObjectGetValue(object, type, &i); PDFAppendNumber(out, (double)i); break;
    case kCGPDFObjectTypeReal: CGPDFObjectGetValue(object, type, &r); PDFAppendNumber(out, r); break;
    case kCGPDFObjectTypeName: CGPDFObjectGetValue(object, type, &name); PDFAppendName(out, name); break;
    case kCGPDFObjectTypeString:
        CGPDFObjectGetValue(object, type, &string);
        [self appendBytes:[NSData dataWithBytes:CGPDFStringGetBytePtr(string) length:CGPDFStringGetLength(string)] to:out in:number];
        break;
    case kCGPDFObjectTypeArray: {
        CGPDFObjectGetValue(object, type, &array);
        NSUInteger known = [self numberOf:array];
        if (depth > 0 && (known || depth > 12 || CGPDFArrayGetCount(array) > 32)) {
            [self appendReference:known ?: [self numberForSource:array object:PDFSource(object)] to:out];
            break;
        }
        PDFAppend(out, "[");
        for (size_t n = 0; n < CGPDFArrayGetCount(array); n++) {
            CGPDFObjectRef item = NULL;
            if (!CGPDFArrayGetObject(array, n, &item)) { PDFAppend(out, "null "); continue; }
            /* gone from a list of fields or kids, but a destination keeps its place */
            if ([self isDropped:item]) { if (!n && CGPDFArrayGetCount(array) > 1) { const char *fit; if (CGPDFArrayGetName(array, 1, &fit)) PDFAppend(out, "null "); } continue; }
            [self appendSource:item to:out in:number depth:depth + 1];
            PDFAppend(out, " ");
        }
        PDFAppend(out, "]");
        break;
    }
    case kCGPDFObjectTypeDictionary:
        CGPDFObjectGetValue(object, type, &dictionary);
        if ([self isDropped:object]) PDFAppend(out, "null");
        else [self appendSourceDictionary:dictionary to:out in:number depth:depth];
        break;
    case kCGPDFObjectTypeStream:
        CGPDFObjectGetValue(object, type, &stream);
        [self appendReference:[self numberForSource:stream object:PDFSource(object)] to:out];
        break;
    default: PDFAppend(out, "null");
    }
}

- (NSArray *)lastOf:(CGPDFDictionaryRef)dictionary key:(const char *)key
{
    /* the last filter, or its parameters, of a stream left encoded by it */
    CGPDFObjectRef object = NULL; CGPDFArrayRef array = NULL;
    if (!CGPDFDictionaryGetObject(dictionary, key, &object)) return nil;
    if (CGPDFObjectGetType(object) != kCGPDFObjectTypeArray) return @[PDFSource(object)];
    CGPDFObjectGetValue(object, kCGPDFObjectTypeArray, &array);
    size_t count = CGPDFArrayGetCount(array);
    return count && CGPDFArrayGetObject(array, count - 1, &object) ? @[PDFSource(object)] : nil;
}

/* Everything given a number and not written yet. */
- (void)flush
{
    while (_waiting.count && !_failed) {
        NSArray *next = [[_waiting.lastObject retain] autorelease];
        [_waiting removeLastObject];
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        NSUInteger number = [next[0] unsignedIntegerValue];
        FinchPDFSource *source = next[1];
        NSMutableData *out = [NSMutableData data];
        CGPDFStreamRef stream = NULL;
        if (source->dictionary) [self appendEntries:source->dictionary to:out in:number depth:0];
        else if (CGPDFObjectGetType(source->object) == kCGPDFObjectTypeStream && CGPDFObjectGetValue(source->object, kCGPDFObjectTypeStream, &stream)) {
            CGPDFDataFormat format = CGPDFDataFormatRaw;
            CGPDFDictionaryRef dictionary = CGPDFStreamGetDictionary(stream);
            NSData *data = [(NSData *)CGPDFStreamCopyData(stream, &format) autorelease];
            NSMutableDictionary *entries = PDFEntries(dictionary);
            [entries removeObjectsForKeys:@[@"Length", @"Filter", @"DecodeParms", @"F", @"DL"]];
            if (!data) _failed = YES;
            else if (format == CGPDFDataFormatRaw) {
                NSData *packed = PDFDeflate(data);
                if (packed) { data = packed; entries[@"Filter"] = PDFName(@"FlateDecode"); }
            } else {
                NSArray *filter = [self lastOf:dictionary key:"Filter"], *parameters = [self lastOf:dictionary key:"DecodeParms"];
                if (filter) entries[@"Filter"] = filter[0];
                if (parameters) entries[@"DecodeParms"] = parameters[0];
            }
            if (data) [self appendStream:entries data:data to:out in:number];
        } else [self appendSource:source->object to:out in:number depth:0];
        _objects[number - 1] = out;
        [pool drain];
    }
}

#pragma mark Security

/* The encryption dictionary; from here on, strings and streams are encrypted. */
- (NSDictionary *)encryptWithOwner:(NSString *)owner user:(NSString *)user permissions:(NSNumber *)allowed
{
    uint32_t P = 0xFFFFFFFC;
    if (allowed) {
        NSUInteger a = allowed.unsignedIntegerValue;
        if (a & PDFAllowsHighQualityPrinting) a |= PDFAllowsLowQualityPrinting;
        if (a & PDFAllowsDocumentChanges) a |= PDFAllowsCommenting | PDFAllowsFormFieldEntry;
        if (a & PDFAllowsContentCopying) a |= PDFAllowsContentAccessibility;
        if (a & PDFAllowsCommenting) a |= PDFAllowsFormFieldEntry;
        static const struct { NSUInteger allows; uint32_t bit; } bits[] = {
            { PDFAllowsLowQualityPrinting, 4 }, { PDFAllowsHighQualityPrinting, 2048 }, { PDFAllowsDocumentChanges, 8 }, { PDFAllowsDocumentAssembly, 1024 },
            { PDFAllowsContentCopying, 16 }, { PDFAllowsContentAccessibility, 512 }, { PDFAllowsCommenting, 32 }, { PDFAllowsFormFieldEntry, 256 } };
        P = 0xFFFFF0C0;
        for (size_t i = 0; i < 8; i++) if (a & bits[i].allows) P |= bits[i].bit;
    }
    uint8_t pad[32], hash[16], O[32], U[32] = { 0 };
    PDFPadded(owner, pad);
    CC_MD5(pad, 32, hash);
    for (int i = 0; i < 50; i++) CC_MD5(hash, 16, hash);
    PDFPadded(user, O);
    for (uint8_t i = 0; i < 20; i++) PDFRC4(hash, i, O, 32);
    /* the file's key, then the user entry made with it */
    uint8_t key[16], bits[4] = { (uint8_t)P, (uint8_t)(P >> 8), (uint8_t)(P >> 16), (uint8_t)(P >> 24) };
    CC_MD5_CTX md5;
    PDFPadded(user, pad);
    CC_MD5_Init(&md5); CC_MD5_Update(&md5, pad, 32); CC_MD5_Update(&md5, O, 32); CC_MD5_Update(&md5, bits, 4); CC_MD5_Update(&md5, _id.bytes, 16);
    CC_MD5_Final(key, &md5);
    for (int i = 0; i < 50; i++) CC_MD5(key, 16, key);
    CC_MD5_Init(&md5); CC_MD5_Update(&md5, kPad, 32); CC_MD5_Update(&md5, _id.bytes, 16); CC_MD5_Final(U, &md5);
    for (uint8_t i = 0; i < 20; i++) PDFRC4(key, i, U, 16);
    _key = [[NSData alloc] initWithBytes:key length:16];
    NSDictionary *filter = @{ @"AuthEvent": PDFName(@"DocOpen"), @"CFM": PDFName(@"AESV2"), @"Length": @16 };
    return @{ @"Filter": PDFName(@"Standard"), @"V": @4, @"R": @4, @"Length": @128, @"CF": @{ @"StdCF": filter }, @"StmF": PDFName(@"StdCF"),
              @"StrF": PDFName(@"StdCF"), @"EncryptMetadata": @YES, @"P": @((int32_t)P),
              @"O": [NSData dataWithBytes:O length:32], @"U": [NSData dataWithBytes:U length:32] };
}

#pragma mark The file

- (NSData *)fileWithRoot:(NSUInteger)root info:(NSUInteger)info security:(NSDictionary *)security
{
    [self flush];
    NSUInteger encrypt = 0;
    if (security) {
        /* the one object that isn't itself encrypted */
        NSMutableData *out = [NSMutableData data];
        encrypt = [self reserve];
        [self append:security to:out in:0 depth:0];
        _objects[encrypt - 1] = out;
    }
    if (_failed) return nil;
    NSMutableData *file = [NSMutableData data];
    PDFAppend(file, security ? "%PDF-1.6\n%\xE2\xE3\xCF\xD3\n" : "%PDF-1.4\n%\xE2\xE3\xCF\xD3\n");
    NSMutableData *table = [NSMutableData data];
    char text[64];
    for (NSUInteger i = 0; i < _objects.count; i++) {
        snprintf(text, sizeof text, "%010lu 00000 n \n", (unsigned long)file.length);
        PDFAppend(table, text);
        snprintf(text, sizeof text, "%lu 0 obj\n", (unsigned long)i + 1);
        PDFAppend(file, text);
        if ([_objects[i] isKindOfClass:[NSData class]]) [file appendData:_objects[i]]; else PDFAppend(file, "null");
        PDFAppend(file, "\nendobj\n");
    }
    NSUInteger start = file.length;
    snprintf(text, sizeof text, "xref\n0 %lu\n0000000000 65535 f \n", (unsigned long)_objects.count + 1);
    PDFAppend(file, text);
    [file appendData:table];
    NSMutableDictionary *trailer = [NSMutableDictionary dictionaryWithObjectsAndKeys:@(_objects.count + 1), @"Size", PDFRef(root), @"Root", @[_id, _id], @"ID", nil];
    if (info) trailer[@"Info"] = PDFRef(info);
    if (encrypt) trailer[@"Encrypt"] = PDFRef(encrypt);
    PDFAppend(file, "trailer\n");
    [self append:trailer to:file in:0 depth:0];
    snprintf(text, sizeof text, "\nstartxref\n%lu\n%%%%EOF\n", (unsigned long)start);
    PDFAppend(file, text);
    return file;
}

@end

#pragma mark - Drawing into a PDF

CGPDFDocumentRef PDFCreateDrawn(CGRect box, void (^draw)(CGContextRef))
{
    NSMutableData *data = [NSMutableData data];
    CGDataConsumerRef consumer = CGDataConsumerCreateWithCFData((CFMutableDataRef)data);
    CGContextRef context = CGPDFContextCreate(consumer, &box, NULL);
    CGDataConsumerRelease(consumer);
    if (!context) return NULL;
    CGPDFContextBeginPage(context, NULL);
    draw(context);
    CGPDFContextEndPage(context);
    CGPDFContextClose(context);
    CGContextRelease(context);
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((CFDataRef)data);
    CGPDFDocumentRef document = CGPDFDocumentCreateWithProvider(provider);
    CGDataProviderRelease(provider);
    return document;
}

/* A page's content, its parts joined. */
static NSData *PDFPageContent(CGPDFDictionaryRef page)
{
    NSMutableData *content = [NSMutableData data];
    CGPDFStreamRef stream = NULL; CGPDFArrayRef array = NULL;
    if (CGPDFDictionaryGetStream(page, "Contents", &stream)) return [(NSData *)CGPDFStreamCopyData(stream, NULL) autorelease];
    if (CGPDFDictionaryGetArray(page, "Contents", &array))
        for (size_t i = 0; i < CGPDFArrayGetCount(array); i++) {
            if (!CGPDFArrayGetStream(array, i, &stream)) continue;
            NSData *part = [(NSData *)CGPDFStreamCopyData(stream, NULL) autorelease];
            if (part) [content appendData:part];
            PDFAppend(content, "\n");
        }
    return content;
}

static CGPDFObjectRef PDFInheritedPageValue(CGPDFDictionaryRef page, const char *key)
{
    CGPDFObjectRef object = NULL;
    for (int depth = 0; page && depth < 64; depth++) {
        if (CGPDFDictionaryGetObject(page, key, &object)) return object;
        if (!CGPDFDictionaryGetDictionary(page, "Parent", &page)) break;
    }
    return NULL;
}

/* A form XObject of what the block draws in `box`. */
static id PDFFormOf(FinchPDFWriter *writer, CGRect box, void (^draw)(CGContextRef))
{
    CGPDFDocumentRef document = PDFCreateDrawn(box, draw);
    CGPDFPageRef page = document ? CGPDFDocumentGetPage(document, 1) : NULL;
    if (!page) { CGPDFDocumentRelease(document); return nil; }
    [writer keep:document];
    CGPDFDictionaryRef dictionary = CGPDFPageGetDictionary(page);
    CGPDFObjectRef resources = PDFInheritedPageValue(dictionary, "Resources");
    id form = PDFStreamOf(@{ @"Type": PDFName(@"XObject"), @"Subtype": PDFName(@"Form"), @"BBox": PDFRectArray(box),
                             @"Resources": resources ? PDFSource(resources) : @{} }, PDFPageContent(dictionary));
    CGPDFDocumentRelease(document);
    return form;
}

/* The matrix that fits a form's box, turned by its own matrix, to a rectangle at 0,0. */
static CGAffineTransform PDFFormFit(CGPDFStreamRef form, CGSize size)
{
    CGPDFDictionaryRef dictionary = CGPDFStreamGetDictionary(form);
    CGPDFArrayRef array = NULL;
    CGRect box = CGRectZero;
    CGAffineTransform matrix = CGAffineTransformIdentity;
    if (CGPDFDictionaryGetArray(dictionary, "BBox", &array)) PDFReadRect(array, &box);
    if (CGPDFDictionaryGetArray(dictionary, "Matrix", &array) && CGPDFArrayGetCount(array) == 6) {
        CGPDFReal m[6] = { 1, 0, 0, 1, 0, 0 };
        for (size_t i = 0; i < 6; i++) CGPDFArrayGetNumber(array, i, &m[i]);
        matrix = CGAffineTransformMake(m[0], m[1], m[2], m[3], m[4], m[5]);
    }
    box = CGRectApplyAffineTransform(CGRectStandardize(box), matrix);
    CGFloat sx = box.size.width > 0 ? size.width / box.size.width : 1, sy = box.size.height > 0 ? size.height / box.size.height : 1;
    return CGAffineTransformMake(sx, 0, 0, sy, -box.origin.x * sx, -box.origin.y * sy);
}

static NSString *PDFMatrixText(CGAffineTransform t)
{
    NSMutableData *text = [NSMutableData data];
    CGFloat v[6] = { t.a, t.b, t.c, t.d, t.tx, t.ty };
    for (int i = 0; i < 6; i++) { PDFAppendNumber(text, v[i]); PDFAppend(text, " "); }
    return [[[NSString alloc] initWithData:text encoding:NSASCIIStringEncoding] autorelease];
}

CGPDFDocumentRef PDFCreateAppearanceDocument(CGPDFStreamRef form, CGSize size)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    FinchPDFWriter *writer = [[FinchPDFWriter new] autorelease];
    /* the form goes in as itself, under the name the page draws it by */
    NSUInteger root = [writer reserve], pages = [writer reserve], page = [writer reserve], number = [writer reserve];
    CGPDFDictionaryRef dictionary = CGPDFStreamGetDictionary(form);
    NSMutableDictionary *entries = PDFEntries(dictionary);
    CGPDFDataFormat format = CGPDFDataFormatRaw;
    NSData *data = [(NSData *)CGPDFStreamCopyData(form, &format) autorelease];
    CGPDFDocumentRef document = NULL;
    if (data && format == CGPDFDataFormatRaw) {
        [entries removeObjectsForKeys:@[@"Length", @"Filter", @"DecodeParms"]];
        [writer setObject:PDFStreamOf(entries, data) at:number];
        NSString *content = [NSString stringWithFormat:@"q %@cm /Form Do Q", PDFMatrixText(PDFFormFit(form, size))];
        [writer setObject:@{ @"Type": PDFName(@"Page"), @"Parent": PDFRef(pages), @"MediaBox": PDFRectArray(CGRectMake(0, 0, size.width, size.height)),
                             @"Resources": @{ @"XObject": @{ @"Form": PDFRef(number) } }, @"Contents": PDFStreamOf(@{}, [content dataUsingEncoding:NSASCIIStringEncoding]) } at:page];
        [writer setObject:@{ @"Type": PDFName(@"Pages"), @"Count": @1, @"Kids": @[PDFRef(page)] } at:pages];
        [writer setObject:@{ @"Type": PDFName(@"Catalog"), @"Pages": PDFRef(pages) } at:root];
        NSData *file = [writer fileWithRoot:root info:0 security:nil];
        CGDataProviderRef provider = file ? CGDataProviderCreateWithCFData((CFDataRef)file) : NULL;
        document = provider ? CGPDFDocumentCreateWithProvider(provider) : NULL;
        CGDataProviderRelease(provider);
    }
    [pool drain];
    return document;
}

#pragma mark - Documents

static NSString *PDFDateText(NSDate *date)
{
    NSDateFormatter *formatter = [[NSDateFormatter new] autorelease];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
    formatter.dateFormat = @"'D:'yyyyMMddHHmmss'Z00''00'''";
    return [formatter stringFromDate:date];
}

/* A colour as the numbers of a PDF array: grey, RGB or CMYK. */
static NSArray *PDFColorNumbers(NSColor *color)
{
    CGColorRef cg = color.CGColor;
    CGColorSpaceModel model = cg ? CGColorSpaceGetModel(CGColorGetColorSpace(cg)) : kCGColorSpaceModelUnknown;
    if (!cg || CGColorGetAlpha(cg) == 0) return @[];
    const CGFloat *v = CGColorGetComponents(cg);
    if (model == kCGColorSpaceModelMonochrome) return @[@(v[0])];
    if (model == kCGColorSpaceModelRGB) return @[@(v[0]), @(v[1]), @(v[2])];
    if (model == kCGColorSpaceModelCMYK) return @[@(v[0]), @(v[1]), @(v[2]), @(v[3])];
    NSColor *rgb = [color colorUsingColorSpace:[NSColorSpace sRGBColorSpace]];
    return rgb ? @[@(rgb.redComponent), @(rgb.greenComponent), @(rgb.blueComponent)] : @[];
}

/* A document being written: which page and annotation has which number. */
@interface FinchPDFSaving : NSObject {
@public
    FinchPDFWriter *writer;
    PDFDocument *document;
    NSArray *pages;
    NSMapTable *pageNumbers, *annotationNumbers;
    NSMutableArray *fieldRoots;           /* references, in order */
    NSMutableDictionary *radioGroups;     /* a name to { "number", "entries" } of new radio buttons' parent */
    NSMutableArray *formSources;          /* AcroForm dictionaries of the files the fields came from */
}
@end

@implementation FinchPDFSaving

- (void)dealloc
{
    [writer release]; [pages release]; [pageNumbers release]; [annotationNumbers release]; [fieldRoots release]; [radioGroups release]; [formSources release];
    [super dealloc];
}

- (id)pageReference:(PDFPage *)page
{
    NSUInteger number = page ? [[pageNumbers objectForKey:page] unsignedIntegerValue] : 0;
    return number ? PDFRef(number) : nil;
}
- (id)destination:(PDFDestination *)destination
{
    id page = [self pageReference:destination.page];
    return page ? [self named:[destination _arrayWithPage:page]] : nil;
}
/* The strings of an array that start with a slash, as names. */
- (NSArray *)named:(NSArray *)array
{
    NSMutableArray *result = [NSMutableArray array];
    for (id item in array) [result addObject:[item isKindOfClass:[NSString class]] && [item hasPrefix:@"/"] ? PDFName(item) : item];
    return result;
}

- (NSDictionary *)action:(PDFAction *)action
{
    if ([action isKindOfClass:[PDFActionURL class]]) {
        NSString *url = [(PDFActionURL *)action URL].absoluteString;
        return @{ @"S": PDFName(@"URI"), @"URI": url ?: @"" };
    }
    if ([action isKindOfClass:[PDFActionGoTo class]]) {
        NSArray *destination = [self destination:[(PDFActionGoTo *)action destination]];
        return destination ? @{ @"S": PDFName(@"GoTo"), @"D": destination } : nil;
    }
    if ([action isKindOfClass:[PDFActionNamed class]]) {
        NSString *name = [(PDFActionNamed *)action _pdfName];
        return name ? @{ @"S": PDFName(@"Named"), @"N": PDFName(name) } : nil;
    }
    if ([action isKindOfClass:[PDFActionRemoteGoTo class]]) {
        PDFActionRemoteGoTo *remote = (PDFActionRemoteGoTo *)action;
        NSURL *url = remote.URL;
        NSString *path = url.baseURL ? url.relativePath : url.path;
        return @{ @"S": PDFName(@"GoToR"), @"F": path ?: @"", @"D": @[@(remote.pageIndex), PDFName(@"XYZ"), @(remote.point.x), @(remote.point.y), [NSNull null]] };
    }
    if ([action isKindOfClass:[PDFActionResetForm class]]) {
        PDFActionResetForm *reset = (PDFActionResetForm *)action;
        NSMutableDictionary *entries = [NSMutableDictionary dictionaryWithObject:PDFName(@"ResetForm") forKey:@"S"];
        if (reset.fields) entries[@"Fields"] = reset.fields;
        if (!reset.fieldsIncludedAreCleared) entries[@"Flags"] = @1;
        return entries;
    }
    return nil;
}

- (NSArray *)strokes:(NSArray *)paths from:(CGPoint)origin
{
    NSMutableArray *strokes = [NSMutableArray array];
    for (NSBezierPath *path in paths) {
        NSMutableArray *numbers = nil;
        NSPoint p[3];
        NSBezierPath *flat = path.bezierPathByFlatteningPath;
        for (NSInteger i = 0; i < flat.elementCount; i++) {
            NSBezierPathElement element = [flat elementAtIndex:i associatedPoints:p];
            if (element == NSBezierPathElementMoveTo) { numbers = [NSMutableArray array]; [strokes addObject:numbers]; }
            if (element == NSBezierPathElementMoveTo || element == NSBezierPathElementLineTo) { [numbers addObject:@(p[0].x + origin.x)]; [numbers addObject:@(p[0].y + origin.y)]; }
        }
    }
    return strokes;
}

/* One value as the PDF has it, or nil for nothing. */
- (id)valueOf:(id)value forKey:(NSString *)key annotation:(PDFAnnotation *)annotation
{
    static NSString * const names[] = { @"/Subtype", @"/Name", @"/AS", @"/H", @"/FT" };
    for (int i = 0; i < 5; i++) if ([key isEqualToString:names[i]]) return [value length] > 0 ? PDFName(value) : nil;
    if ([value isKindOfClass:[NSColor class]]) return PDFColorNumbers(value);
    if ([value isKindOfClass:[NSDate class]]) return PDFDateText(value);
    if ([key isEqualToString:@"/Rect"]) return PDFRectArray([annotation _drawnBounds]);
    if ([key isEqualToString:@"/LE"]) return [self named:value];
    if ([key isEqualToString:@"/Open"]) return [value boolValue] ? @YES : @NO;
    if ([key isEqualToString:@"/QuadPoints"]) {
        NSMutableArray *numbers = [NSMutableArray array];
        for (NSValue *point in value) { [numbers addObject:@(point.pointValue.x)]; [numbers addObject:@(point.pointValue.y)]; }
        return numbers;
    }
    if ([key isEqualToString:@"/InkList"]) return [self strokes:value from:annotation.bounds.origin];
    if ([value isKindOfClass:[PDFAction class]]) return [self action:value];
    if ([value isKindOfClass:[PDFDestination class]]) return [self destination:value];
    if ([value isKindOfClass:[PDFAppearanceCharacteristics class]]) {
        NSMutableDictionary *looks = [[[value appearanceCharacteristicsKeyValues] mutableCopy] autorelease];
        for (NSString *color in @[@"BG", @"BC"]) if (looks[color]) looks[color] = PDFColorNumbers(looks[color]);
        if (![looks[@"R"] integerValue]) [looks removeObjectForKey:@"R"];
        return looks;
    }
    if ([key isEqualToString:@"/V"] && [annotation _isWidget:@"/Btn"]) return [value isKindOfClass:[NSString class]] ? PDFName(value) : nil;
    if ([value isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *entries = [NSMutableDictionary dictionary];
        for (NSString *name in value) entries[PDFUnslashed(name)] = [self valueOf:value[name] forKey:@"" annotation:annotation];
        return entries;
    }
    return value;
}

/* The faces of an annotation, drawn. */
- (id)appearanceOf:(PDFAnnotation *)annotation
{
    CGRect bounds = [annotation _drawnBounds], own = annotation.bounds;
    CGRect box = CGRectMake(0, 0, bounds.size.width, bounds.size.height);
    if (CGRectIsEmpty(box)) return nil;
    BOOL custom = [annotation _hasCustomDrawing];
    id (^face)(BOOL) = ^id(BOOL on) {
        return PDFFormOf(writer, box, ^(CGContextRef context) {
            if (custom) {
                /* it draws on its page */
                CGContextTranslateCTM(context, -bounds.origin.x, -bounds.origin.y);
                if (annotation->_fpage) CGContextConcatCTM(context, CGAffineTransformInvert([annotation->_fpage transformForBox:kPDFDisplayBoxMediaBox]));
                [annotation drawWithBox:kPDFDisplayBoxMediaBox inContext:context];
            } else {
                CGContextTranslateCTM(context, own.origin.x - bounds.origin.x, own.origin.y - bounds.origin.y);
                [annotation _drawInContext:context state:on];
            }
        });
    };
    if (![annotation _isWidget:@"/Btn"] || annotation.widgetControlType == kPDFWidgetPushButtonControl) {
        id form = face(NO);
        return form ? @{ @"N": form } : nil;
    }
    id on = face(YES), off = face(NO);
    return on && off ? @{ @"N": @{ annotation->_fstateString: on, @"Off": off } } : nil;
}

/* Highlights and lines on text are left to the reader, as Apple's leaves them: they mix with the page. */
- (BOOL)hasLook:(PDFAnnotation *)annotation
{
    static NSString * const drawn[] = { @"Text", @"FreeText", @"Line", @"Square", @"Circle", @"Ink", @"Stamp", @"Widget", @"Link" };
    if ([annotation _hasCustomDrawing]) return YES;
    if ([annotation _isWidget:@"/Sig"]) return NO;
    for (int i = 0; i < 9; i++) if ([[annotation _subtype] isEqualToString:drawn[i]]) return YES;
    return NO;
}

/* The field over a widget that keeps `key` for it. */
static CGPDFDictionaryRef PDFFieldKeeping(CGPDFDictionaryRef widget, const char *key)
{
    CGPDFObjectRef object = NULL;
    CGPDFDictionaryRef node = widget;
    if (CGPDFDictionaryGetObject(widget, key, &object)) return NULL;
    for (int depth = 0; depth < 32 && CGPDFDictionaryGetDictionary(node, "Parent", &node); depth++)
        if (CGPDFDictionaryGetObject(node, key, &object)) return node;
    return NULL;
}

/* The entries to write over an annotation's own from its file, or all of a new one's. */
- (NSMutableDictionary *)entriesOf:(PDFAnnotation *)annotation page:(NSUInteger)page
{
    NSMutableDictionary *entries = [NSMutableDictionary dictionary];
    CGPDFDictionaryRef source = annotation->_fsource;
    BOOL widget = [[annotation _subtype] isEqualToString:@"Widget"], button = [annotation _isWidget:@"/Btn"];
    entries[@"P"] = PDFRef(page);
    for (NSString *key in source ? (id<NSFastEnumeration>)annotation->_ftouched : (id<NSFastEnumeration>)annotation->_fvalues) {
        if (![key hasPrefix:@"/"] || [key isEqualToString:@"/Popup"] || [key isEqualToString:@"/P"] || [key isEqualToString:@"/Parent"] || [key isEqualToString:@"/AP"]) continue;
        id value = annotation->_fvalues[key];
        NSString *name = PDFUnslashed(key);
        id written = value ? ([self valueOf:value forKey:key annotation:annotation] ?: [NSNull null]) : [NSNull null];
        if ([key isEqualToString:@"/Border"]) {
            PDFBorder *border = value;
            entries[@"BS"] = [NSNull null];
            if (border && border.style != kPDFBorderStyleSolid) {
                NSMutableDictionary *style = [NSMutableDictionary dictionaryWithObjectsAndKeys:@(border.lineWidth), @"W", PDFName(@[@"S", @"D", @"B", @"I", @"U"][(NSUInteger)border.style % 5]), @"S", nil];
                if (border.dashPattern.count) style[@"D"] = border.dashPattern;
                entries[@"BS"] = style;
            }
            /* none is a border one point wide, by PDF's rules */
            entries[@"Border"] = @[@0, @0, @(border.lineWidth)];
            continue;
        }
        if (widget && source) {
            CGPDFDictionaryRef keeper = PDFFieldKeeping(source, name.UTF8String);
            if (keeper) {
                NSMutableDictionary *changes = [writer changesFor:keeper];
                BOOL off = button && [value isEqual:@"Off"];
                if (![name isEqualToString:@"T"] && !(off && changes[name])) changes[name] = written;
                continue;
            }
        }
        entries[name] = written;
    }
    if (!source && !annotation->_fvalues[@"/Border"]) entries[@"Border"] = @[@0, @0, @0];
    if (button && (!source || [annotation->_ftouched containsObject:@"/V"] || annotation->_fdroppedAppearance))
        entries[@"AS"] = PDFName(annotation.buttonWidgetState == kPDFWidgetOnState ? annotation->_fstateString : @"Off");
    if (!source) {
        entries[@"Type"] = PDFName(@"Annot");
        if (!entries[@"DA"]) entries[@"DA"] = @"/Helvetica 12 Tf 0 g";
        if (!entries[@"Open"] && [[annotation _subtype] isEqualToString:@"Popup"]) entries[@"Open"] = @NO;
    }
    if (!annotation.hasAppearanceStream || [annotation _hasCustomDrawing]) {
        BOOL drawn = [self hasLook:annotation] && (!source || annotation->_fdroppedAppearance || [annotation _hasCustomDrawing]);
        id appearance = drawn ? [self appearanceOf:annotation] : nil;
        if (appearance) entries[@"AP"] = appearance;
        else if (annotation->_fdroppedAppearance) entries[@"AP"] = [NSNull null];
    }
    PDFAnnotation *popup = annotation->_fpopup;
    if (popup) {
        NSNumber *number = [annotationNumbers objectForKey:popup];
        entries[@"Popup"] = number ? PDFRef(number.unsignedIntegerValue) : [NSNull null];
    } else if (source) entries[@"Popup"] = [NSNull null];
    if (annotation->_fparent) {
        NSNumber *number = [annotationNumbers objectForKey:annotation->_fparent];
        entries[@"Parent"] = number ? PDFRef(number.unsignedIntegerValue) : [NSNull null];
    }
    return entries;
}

/* Where a widget hangs in the form: its topmost field, or itself. */
- (void)addField:(PDFAnnotation *)annotation number:(NSUInteger)number entries:(NSMutableDictionary *)entries
{
    CGPDFDictionaryRef source = annotation->_fsource, parent = NULL;
    if (source) {
        CGPDFDictionaryRef top = source;
        for (int depth = 0; depth < 32 && CGPDFDictionaryGetDictionary(top, "Parent", &parent); depth++) top = parent;
        NSUInteger root = top == source ? number : [writer numberForSource:top object:PDFSourceDictionary(top)];
        [self addRoot:root];
        CGPDFDictionaryRef form = NULL;
        CGPDFDictionaryRef catalog = CGPDFDocumentGetCatalog(annotation->_fsourceDocument);
        if (catalog && CGPDFDictionaryGetDictionary(catalog, "AcroForm", &form)) {
            for (FinchPDFSource *known in formSources) if (known->dictionary == form) return;
            [formSources addObject:PDFSourceDictionary(form)];
        }
        return;
    }
    NSString *name = annotation.fieldName;
    if (![annotation _isWidget:@"/Btn"] || annotation.widgetControlType != kPDFWidgetRadioButtonControl || !name) { [self addRoot:number]; return; }
    /* radio buttons of one name are one field */
    NSMutableDictionary *group = radioGroups[name];
    if (!group) {
        NSUInteger own = [writer reserve];
        group = [NSMutableDictionary dictionaryWithObjectsAndKeys:@(own), @"number", [NSMutableDictionary dictionaryWithObjectsAndKeys:
                    PDFName(@"Btn"), @"FT", name, @"T", entries[@"Ff"] ?: @(1 << 15), @"Ff", PDFName(@"Off"), @"V", [NSMutableArray array], @"Kids", nil], @"entries", nil];
        radioGroups[name] = group;
        [self addRoot:own];
    }
    [group[@"entries"][@"Kids"] addObject:PDFRef(number)];
    if (annotation.buttonWidgetState == kPDFWidgetOnState) group[@"entries"][@"V"] = PDFName(annotation->_fstateString);
    entries[@"Parent"] = PDFRef([group[@"number"] unsignedIntegerValue]);
    [entries removeObjectsForKeys:@[@"T", @"V", @"FT", @"Ff"]];
}
- (void)addRoot:(NSUInteger)number
{
    for (FinchPDFReference *known in fieldRoots) if (known->number == number) return;
    [fieldRoots addObject:PDFRef(number)];
}

/* A page's own entries: the source's, then what was changed. */
- (NSMutableDictionary *)entriesOfPage:(PDFPage *)page annotations:(NSArray *)references burned:(NSArray *)burned
{
    NSMutableDictionary *entries;
    static const char * const boxes[] = { "MediaBox", "CropBox", "BleedBox", "TrimBox", "ArtBox" };
    CGPDFDictionaryRef source = page->_fpageRef ? CGPDFPageGetDictionary(page->_fpageRef) : NULL;
    CGPDFObjectRef object = NULL;
    BOOL custom = [page _hasCustomDrawing];
    CGRect media = [page boundsForBox:kPDFDisplayBoxMediaBox];
    if (source) [writer keep:CGPDFPageGetDocument(page->_fpageRef)];
    if (!source || custom) {
        /* drawn in the page's own space, whatever its turn and corner */
        BOOL shows = page->_fdisplaysAnnotations;
        page->_fdisplaysAnnotations = NO;
        CGPDFDocumentRef drawn = PDFCreateDrawn(media, ^(CGContextRef context) {
            CGContextConcatCTM(context, CGAffineTransformInvert([page transformForBox:kPDFDisplayBoxMediaBox]));
            [page drawWithBox:kPDFDisplayBoxMediaBox toContext:context];
        });
        page->_fdisplaysAnnotations = shows;
        CGPDFPageRef made = drawn ? CGPDFDocumentGetPage(drawn, 1) : NULL;
        if (!made) { CGPDFDocumentRelease(drawn); writer->_failed = YES; return nil; }
        [writer keep:drawn];
        CGPDFDictionaryRef dictionary = CGPDFPageGetDictionary(made);
        entries = [NSMutableDictionary dictionary];
        if (CGPDFDictionaryGetObject(dictionary, "Contents", &object)) entries[@"Contents"] = PDFSource(object);
        object = PDFInheritedPageValue(dictionary, "Resources");
        entries[@"Resources"] = object ? PDFSource(object) : @{};
        CGPDFDocumentRelease(drawn);
    } else {
        entries = PDFEntries(source);
        [entries removeObjectsForKeys:@[@"Parent", @"Annots", @"Rotate"]];
        object = PDFInheritedPageValue(source, "Resources");
        entries[@"Resources"] = object ? PDFSource(object) : @{};
    }
    entries[@"Type"] = PDFName(@"Page");
    for (int i = 0; i < 5; i++) {
        object = source ? PDFInheritedPageValue(source, boxes[i]) : NULL;
        if (i == 0) entries[@"MediaBox"] = PDFRectArray(media);
        else if (page->_fboxSet[i]) entries[[NSString stringWithUTF8String:boxes[i]]] = PDFRectArray(page->_fboxes[i]);
        else if (object) entries[[NSString stringWithUTF8String:boxes[i]]] = PDFSource(object);
    }
    if (page->_frotation) entries[@"Rotate"] = @(page->_frotation);
    if (references.count) entries[@"Annots"] = references;
    if (burned.count) [self burn:burned into:entries];
    return entries;
}

/* Annotations drawn on the page itself, after its content. */
- (void)burn:(NSArray *)annotations into:(NSMutableDictionary *)entries
{
    NSMutableString *content = [NSMutableString stringWithString:@"\nQ\n"];
    NSMutableDictionary *forms = [NSMutableDictionary dictionary];
    for (PDFAnnotation *annotation in annotations) {
        CGRect bounds = [annotation _drawnBounds], own = annotation.bounds;
        if (CGRectIsEmpty(bounds)) continue;
        id form = PDFFormOf(writer, CGRectMake(0, 0, bounds.size.width, bounds.size.height), ^(CGContextRef context) {
            CGContextTranslateCTM(context, -bounds.origin.x, -bounds.origin.y);
            if ([annotation _hasCustomDrawing]) {
                if (annotation->_fpage) CGContextConcatCTM(context, CGAffineTransformInvert([annotation->_fpage transformForBox:kPDFDisplayBoxMediaBox]));
                [annotation drawWithBox:kPDFDisplayBoxMediaBox inContext:context];
                return;
            }
            CGContextTranslateCTM(context, own.origin.x, own.origin.y);
            if (![annotation _drawAppearanceInContext:context]) [annotation _drawInContext:context state:annotation.buttonWidgetState == kPDFWidgetOnState];
        });
        if (!form) continue;
        NSString *name = [NSString stringWithFormat:@"FinchAnnot%lu", (unsigned long)forms.count];
        forms[name] = form;
        BOOL multiply = [[annotation _subtype] isEqualToString:@"Highlight"];
        [content appendFormat:@"q %@%@cm /%@ Do Q\n", multiply ? @"/FinchMultiply gs " : @"", PDFMatrixText(CGAffineTransformMakeTranslation(bounds.origin.x, bounds.origin.y)), name];
    }
    NSMutableDictionary *resources = [NSMutableDictionary dictionary];
    void (^merge)(NSString *, NSDictionary *) = ^(NSString *kind, NSDictionary *more) {
        FinchPDFSource *had = resources[kind];
        CGPDFDictionaryRef old = NULL;
        if ([had isKindOfClass:[FinchPDFSource class]] && had->object) CGPDFObjectGetValue(had->object, kCGPDFObjectTypeDictionary, &old);
        NSMutableDictionary *all = PDFEntries(old);
        [all addEntriesFromDictionary:more];
        resources[kind] = all;
    };
    FinchPDFSource *source = entries[@"Resources"];
    CGPDFDictionaryRef dictionary = NULL;
    if ([source isKindOfClass:[FinchPDFSource class]] && CGPDFObjectGetValue(source->object, kCGPDFObjectTypeDictionary, &dictionary)) [resources addEntriesFromDictionary:PDFEntries(dictionary)];
    merge(@"XObject", forms);
    merge(@"ExtGState", @{ @"FinchMultiply": @{ @"Type": PDFName(@"ExtGState"), @"BM": PDFName(@"Multiply") } });
    entries[@"Resources"] = resources;
    NSMutableArray *contents = [NSMutableArray arrayWithObject:PDFStreamOf(@{}, [@"q\n" dataUsingEncoding:NSASCIIStringEncoding])];
    FinchPDFSource *old = entries[@"Contents"];
    CGPDFArrayRef parts = NULL; CGPDFObjectRef part = NULL;
    if (old && CGPDFObjectGetType(old->object) == kCGPDFObjectTypeArray && CGPDFObjectGetValue(old->object, kCGPDFObjectTypeArray, &parts)) {
        for (size_t i = 0; i < CGPDFArrayGetCount(parts); i++) if (CGPDFArrayGetObject(parts, i, &part)) [contents addObject:PDFSource(part)];
    } else if (old) [contents addObject:old];
    [contents addObject:PDFStreamOf(@{}, [content dataUsingEncoding:NSASCIIStringEncoding])];
    entries[@"Contents"] = contents;
}

#pragma mark The outline

/* Writes an item's children; how many of them show. */
- (NSInteger)outline:(PDFOutline *)parent number:(NSUInteger)number first:(NSUInteger *)first last:(NSUInteger *)last
{
    NSUInteger count = parent.numberOfChildren;
    NSInteger shown = 0;
    if (!count) return 0;
    NSMutableArray *numbers = [NSMutableArray array];
    for (NSUInteger i = 0; i < count; i++) [numbers addObject:@([writer reserve])];
    for (NSUInteger i = 0; i < count; i++) {
        PDFOutline *item = [parent childAtIndex:i];
        NSUInteger own = [numbers[i] unsignedIntegerValue], a = 0, b = 0;
        NSMutableDictionary *entries = [NSMutableDictionary dictionaryWithObjectsAndKeys:item.label ?: @"", @"Title", PDFRef(number), @"Parent", nil];
        if (i) entries[@"Prev"] = PDFRef([numbers[i - 1] unsignedIntegerValue]);
        if (i + 1 < count) entries[@"Next"] = PDFRef([numbers[i + 1] unsignedIntegerValue]);
        id destination = item->_fdestination ? [self destination:item->_fdestination] : nil, action = item->_faction ? [self action:item->_faction] : nil;
        if (destination) entries[@"Dest"] = destination; else if (action) entries[@"A"] = action;
        NSInteger below = [self outline:item number:own first:&a last:&b];
        if (a) { entries[@"First"] = PDFRef(a); entries[@"Last"] = PDFRef(b); entries[@"Count"] = @(item.isOpen ? below : -below); }
        shown += 1 + (item.isOpen ? below : 0);
        [writer setObject:entries at:own];
    }
    *first = [numbers.firstObject unsignedIntegerValue]; *last = [numbers.lastObject unsignedIntegerValue];
    return shown;
}

@end

/* The information dictionary; its producer is whatever CoreGraphics calls itself. */
static NSDictionary *PDFInformation(NSDictionary *attributes, CGPDFDocumentRef source)
{
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    NSString *now = PDFDateText([NSDate date]);
    CGPDFDictionaryRef old = source ? CGPDFDocumentGetInfo(source) : NULL;
    if (old) info = PDFEntries(old);
    for (NSString *key in attributes) {
        id value = attributes[key];
        if ([value isKindOfClass:[NSDate class]]) value = PDFDateText(value);
        else if ([value isKindOfClass:[NSArray class]]) value = [value componentsJoinedByString:@", "];
        if ([value isKindOfClass:[NSString class]]) info[key] = value;
    }
    if (attributes) for (NSString *key in @[@"Title", @"Author", @"Subject", @"Creator", @"Keywords"]) if (!attributes[key]) [info removeObjectForKey:key];
    CGPDFDocumentRef drawn = PDFCreateDrawn(CGRectMake(0, 0, 1, 1), ^(CGContextRef context) { (void)context; });
    CGPDFDictionaryRef made = drawn ? CGPDFDocumentGetInfo(drawn) : NULL;
    NSString *producer = made ? PDFStringValue(made, "Producer") : nil;
    if (producer) info[@"Producer"] = producer;
    CGPDFDocumentRelease(drawn);
    if (!info[@"CreationDate"]) info[@"CreationDate"] = now;
    info[@"ModDate"] = now;
    return info;
}

NSData *PDFWritePages(NSArray *pages, PDFDocument *document, NSDictionary *options)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    FinchPDFSaving *saving = [[FinchPDFSaving new] autorelease];
    FinchPDFWriter *writer = saving->writer = [FinchPDFWriter new];
    saving->document = document; saving->pages = [pages copy];
    saving->pageNumbers = [[NSMapTable mapTableWithKeyOptions:NSPointerFunctionsObjectPointerPersonality valueOptions:NSPointerFunctionsStrongMemory] retain];
    saving->annotationNumbers = [[NSMapTable mapTableWithKeyOptions:NSPointerFunctionsObjectPointerPersonality valueOptions:NSPointerFunctionsStrongMemory] retain];
    saving->fieldRoots = [NSMutableArray new]; saving->radioGroups = [NSMutableDictionary new]; saving->formSources = [NSMutableArray new];
    BOOL burn = [options[PDFDocumentBurnInAnnotationsOption] boolValue];

    NSString *owner = options[PDFDocumentOwnerPasswordOption], *user = options[PDFDocumentUserPasswordOption];
    NSNumber *allowed = options[PDFDocumentAccessPermissionsOption];
    if (!owner.length && document && document->_fdocumentRef && CGPDFDocumentIsEncrypted(document->_fdocumentRef)) {
        /* a protected document stays so */
        owner = document->_fownerPassword; user = document->_fuserPassword;
        allowed = document->_fuserPassword ? @(document->_fuserPermissions) : @(CGPDFDocumentGetAccessPermissions(document->_fdocumentRef));
        if (!owner.length) owner = [NSUUID UUID].UUIDString;
        if (!user && document->_fownerPassword) user = document->_fownerPassword;
    }
    NSDictionary *security = owner.length ? [writer encryptWithOwner:owner user:user ?: @"" permissions:allowed] : nil;

    /* numbers first, so that anything may name any page or annotation */
    NSUInteger root = [writer reserve], tree = [writer reserve];
    NSMutableArray *kids = [NSMutableArray array];
    for (PDFPage *page in pages) {
        NSUInteger number = [writer reserve];
        CGPDFDictionaryRef source = page->_fpageRef ? CGPDFPageGetDictionary(page->_fpageRef) : NULL;
        [saving->pageNumbers setObject:@(number) forKey:page];
        if (source && ![writer numberOf:source]) [writer map:source to:number];
        [kids addObject:PDFRef(number)];
        if (burn) continue;
        for (PDFAnnotation *annotation in [page _annotationList]) {
            NSUInteger own = [writer reserve];
            [saving->annotationNumbers setObject:@(own) forKey:annotation];
            if (annotation->_fsource && ![writer numberOf:annotation->_fsource]) [writer map:annotation->_fsource to:own];
            [writer keep:annotation->_fsourceDocument];
        }
    }

    /* what each annotation changes, before anything is written: a field's value may be its parent's */
    NSMutableArray *entries = [NSMutableArray array];
    if (!burn) for (PDFPage *page in pages) {
        NSUInteger number = [[saving->pageNumbers objectForKey:page] unsignedIntegerValue];
        for (PDFAnnotation *annotation in [page _annotationList]) {
            NSUInteger own = [[saving->annotationNumbers objectForKey:annotation] unsignedIntegerValue];
            NSMutableDictionary *mine = [saving entriesOf:annotation page:number];
            if ([[annotation _subtype] isEqualToString:@"Widget"]) [saving addField:annotation number:own entries:mine];
            [entries addObject:@[annotation, @(own), mine]];
        }
    }
    for (NSArray *item in entries) {
        PDFAnnotation *annotation = item[0]; NSMutableDictionary *mine = item[2];
        if (annotation->_fsource) {
            /* a radio button whose group's value another set shows it */
            CGPDFDictionaryRef keeper = [annotation _isWidget:@"/Btn"] ? PDFFieldKeeping(annotation->_fsource, "V") : NULL;
            FinchPDFName *value = keeper ? [writer changesFor:keeper][@"V"] : nil;
            if ([value isKindOfClass:[FinchPDFName class]]) mine[@"AS"] = PDFName([value->name isEqualToString:annotation->_fstateString] ? annotation->_fstateString : @"Off");
            NSMutableDictionary *all = PDFEntries(annotation->_fsource);
            [all addEntriesFromDictionary:mine];
            mine = all;
        }
        [writer setObject:mine at:[item[1] unsignedIntegerValue]];
    }
    for (NSString *name in saving->radioGroups) [writer setObject:saving->radioGroups[name][@"entries"] at:[saving->radioGroups[name][@"number"] unsignedIntegerValue]];

    for (PDFPage *page in pages) {
        if (document) [[NSNotificationCenter defaultCenter] postNotificationName:PDFDocumentDidBeginPageWriteNotification object:document
                                                                        userInfo:@{ PDFDocumentPageIndexKey: @([pages indexOfObjectIdenticalTo:page]) }];
        NSUInteger number = [[saving->pageNumbers objectForKey:page] unsignedIntegerValue];
        NSMutableArray *references = [NSMutableArray array], *burned = [NSMutableArray array];
        for (PDFAnnotation *annotation in [page _annotationList]) {
            NSNumber *own = [saving->annotationNumbers objectForKey:annotation];
            if (own) [references addObject:PDFRef(own.unsignedIntegerValue)];
            else if (!([annotation->_fvalues[@"/F"] unsignedIntegerValue] & (2 | 32)) && ![[annotation _subtype] isEqualToString:@"Popup"]) [burned addObject:annotation];
        }
        NSMutableDictionary *mine = [saving entriesOfPage:page annotations:references burned:burned];
        if (!mine) break;
        mine[@"Parent"] = PDFRef(tree);
        [writer setObject:mine at:number];
        if (document) [[NSNotificationCenter defaultCenter] postNotificationName:PDFDocumentDidEndPageWriteNotification object:document
                                                                        userInfo:@{ PDFDocumentPageIndexKey: @([pages indexOfObjectIdenticalTo:page]) }];
    }
    [writer setObject:@{ @"Type": PDFName(@"Pages"), @"Count": @(pages.count), @"Kids": kids } at:tree];

    /* the catalog: the file's own, but for what the page order or the outline changed */
    NSMutableDictionary *catalog = [NSMutableDictionary dictionary];
    CGPDFDocumentRef source = document ? document->_fdocumentRef : NULL;
    if (source) {
        [writer keep:source];
        catalog = PDFEntries(CGPDFDocumentGetCatalog(source));
        [catalog removeObjectsForKeys:@[@"Pages", @"AcroForm", @"Version", @"Extensions", @"Perms"]];
        if (document->_fpagesChanged) [catalog removeObjectForKey:@"PageLabels"];
    }
    catalog[@"Type"] = PDFName(@"Catalog"); catalog[@"Pages"] = PDFRef(tree);
    if (saving->fieldRoots.count) {
        FinchPDFSource *old = saving->formSources.firstObject;
        NSMutableDictionary *form = old ? PDFEntries(old->dictionary) : [NSMutableDictionary dictionaryWithObject:@YES forKey:@"NeedAppearances"];
        [form removeObjectForKey:@"XFA"];
        form[@"Fields"] = saving->fieldRoots;
        catalog[@"AcroForm"] = PDFRef([writer add:form]);
    }
    if (document && document->_foutlineChanged) {
        NSUInteger number = [writer reserve], first = 0, last = 0;
        [catalog removeObjectForKey:@"Outlines"];
        NSInteger shown = document->_foutline ? [saving outline:document->_foutline number:number first:&first last:&last] : 0;
        if (first) {
            [writer setObject:@{ @"Type": PDFName(@"Outlines"), @"First": PDFRef(first), @"Last": PDFRef(last), @"Count": @(shown) } at:number];
            catalog[@"Outlines"] = PDFRef(number);
        }
    }
    [writer setObject:catalog at:root];
    NSUInteger info = [writer add:PDFInformation(document && document->_fattributesChanged ? document->_fattributes : nil, source)];
    NSData *file = [[writer fileWithRoot:root info:info security:security] retain];
    [pool drain];
    return [file autorelease];
}
