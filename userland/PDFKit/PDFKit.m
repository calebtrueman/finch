// SPDX-License-Identifier: MIT OR Apache-2.0
/* Documents, pages, outlines and selections. Annotations are in PDFAnnotation.m, saving in PDFWriter.m. */
#import "PDFKitInternal.h"
#import <CoreText/CoreText.h>
#import <dispatch/dispatch.h>
#import <CommonCrypto/CommonCrypto.h>
#import <objc/runtime.h>
#include <ctype.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

NSString * const PDFDocumentDidUnlockNotification = @"PDFDocumentDidUnlockNotification";
NSString * const PDFDocumentDidBeginFindNotification = @"PDFDocumentDidBeginFindNotification";
NSString * const PDFDocumentDidEndFindNotification = @"PDFDocumentDidEndFindNotification";
NSString * const PDFDocumentDidBeginPageFindNotification = @"PDFDocumentDidBeginPageFindNotification";
NSString * const PDFDocumentDidEndPageFindNotification = @"PDFDocumentDidEndPageFindNotification";
NSString * const PDFDocumentDidFindMatchNotification = @"PDFDocumentDidFindMatchNotification";
NSString * const PDFDocumentDidBeginWriteNotification = @"PDFDocumentDidBeginWriteNotification";
NSString * const PDFDocumentDidEndWriteNotification = @"PDFDocumentDidEndWriteNotification";
NSString * const PDFDocumentDidBeginPageWriteNotification = @"PDFDocumentDidBeginPageWriteNotification";
NSString * const PDFDocumentDidEndPageWriteNotification = @"PDFDocumentDidEndPageWriteNotification";
NSString * const PDFDocumentFoundSelectionKey = @"PDFDocumentFoundSelection";
NSString * const PDFDocumentPageIndexKey = @"PDFDocumentPageIndex";
PDFDocumentAttribute const PDFDocumentTitleAttribute = @"Title";
PDFDocumentAttribute const PDFDocumentAuthorAttribute = @"Author";
PDFDocumentAttribute const PDFDocumentSubjectAttribute = @"Subject";
PDFDocumentAttribute const PDFDocumentCreatorAttribute = @"Creator";
PDFDocumentAttribute const PDFDocumentProducerAttribute = @"Producer";
PDFDocumentAttribute const PDFDocumentCreationDateAttribute = @"CreationDate";
PDFDocumentAttribute const PDFDocumentModificationDateAttribute = @"ModDate";
PDFDocumentAttribute const PDFDocumentKeywordsAttribute = @"Keywords";
PDFDocumentWriteOption const PDFDocumentOwnerPasswordOption = @"PDFDocumentOwnerPasswordOption";
PDFDocumentWriteOption const PDFDocumentUserPasswordOption = @"PDFDocumentUserPasswordOption";
PDFDocumentWriteOption const PDFDocumentAccessPermissionsOption = @"PDFDocumentAccessPermissionsOption";
PDFDocumentWriteOption const PDFDocumentBurnInAnnotationsOption = @"PDFDocumentBurnInAnnotationsOption";
PDFDocumentWriteOption const PDFDocumentSaveTextFromOCROption = @"PDFDocumentSaveTextFromOCROption";
PDFDocumentWriteOption const PDFDocumentSaveImagesAsJPEGOption = @"PDFDocumentSaveImagesAsJPEGOption";
PDFDocumentWriteOption const PDFDocumentOptimizeImagesForScreenOption = @"PDFDocumentOptimizeImagesForScreenOption";

PDFPageImageInitializationOption const PDFPageImageInitializationOptionMediaBox = @"PDFPageImageInitializationOptionMediaBox";
PDFPageImageInitializationOption const PDFPageImageInitializationOptionRotation = @"PDFPageImageInitializationOptionRotation";
PDFPageImageInitializationOption const PDFPageImageInitializationOptionUpscaleIfSmaller = @"PDFPageImageInitializationOptionUpscaleIfSmaller";
PDFPageImageInitializationOption const PDFPageImageInitializationOptionCompressionQuality = @"PDFPageImageInitializationOptionCompressionQuality";

@interface PDFSelection (FinchPrivate)
- (instancetype)_initWithDocument:(PDFDocument *)document page:(PDFPage *)page range:(NSRange)range;
- (void)_addPage:(PDFPage *)page range:(NSRange)range;
@end

NSString *PDFStringFromPDFString(CGPDFStringRef value)
{
    if (!value)
        return nil;
    CFStringRef string = CGPDFStringCopyTextString(value);
    return string ? [(NSString *)string autorelease] : nil;
}

BOOL PDFReadRect(CGPDFArrayRef array, CGRect *rect)
{
    if (!array || CGPDFArrayGetCount(array) < 4)
        return NO;
    CGPDFReal v[4];
    for (size_t i = 0; i < 4; i++)
        if (!CGPDFArrayGetNumber(array, i, &v[i]))
            return NO;
    *rect = CGRectMake(v[0], v[1], v[2] - v[0], v[3] - v[1]);
    return YES;
}

CGPDFBox PDFBoxForDisplayBox(PDFDisplayBox box)
{
    static const CGPDFBox boxes[] = { kCGPDFMediaBox, kCGPDFCropBox, kCGPDFBleedBox, kCGPDFTrimBox, kCGPDFArtBox };
    if (box < kPDFDisplayBoxMediaBox || box > kPDFDisplayBoxArtBox)
        [NSException raise:NSRangeException format:@"Invalid PDF display box %ld", (long)box];
    return boxes[box];
}

static CGRect PDFRectForCGPDFBox(CGPDFPageRef page, PDFDisplayBox box)
{
    if (!page)
        return CGRectZero;
    return CGPDFPageGetBoxRect(page, PDFBoxForDisplayBox(box));
}

static BOOL PDFCharacterIsWord(NSString *string, NSUInteger index)
{
    if (index >= string.length)
        return NO;
    unichar c = [string characterAtIndex:index];
    return [[NSCharacterSet alphanumericCharacterSet] characterIsMember:c] || c == '_';
}

typedef struct {
    NSMutableString *text;
    NSMutableArray *rects;
    PDFPage *page;
    CGFloat x;
    CGFloat y;
    CGFloat fontSize;
    BOOL hasPosition;
    CTFontRef font;
    NSDictionary *unicodeMap;
    size_t unicodeCodeLength;
} PDFTextScan;

static void PDFTextEnsurePosition(PDFTextScan *scan, PDFPage *page)
{
    if (scan->hasPosition)
        return;
    CGRect bounds = [page boundsForBox:kPDFDisplayBoxCropBox];
    scan->x = CGRectGetMinX(bounds) + 36.0;
    scan->y = CGRectGetMaxY(bounds) - 36.0;
    scan->hasPosition = YES;
}

static void PDFTextSetFont(PDFTextScan *scan, CGFloat size)
{
    scan->fontSize = size > 0 ? size : 12.0;
    if (scan->font)
        CFRelease(scan->font);
    scan->font = CTFontCreateWithName(CFSTR("Helvetica"), scan->fontSize, NULL);
}

static BOOL PDFNextCMapHex(const char **cursor, const char *limit, char *hex, size_t capacity)
{
    const char *p = *cursor;
    while (p < limit && *p != '<') p++;
    if (p >= limit || p + 1 >= limit || p[1] == '<') return NO;
    p++;
    size_t length = 0;
    while (p < limit && isxdigit((unsigned char)*p)) {
        if (length + 1 >= capacity) return NO;
        hex[length++] = (char)toupper((unsigned char)*p++);
    }
    if (p >= limit || *p != '>' || !length || length % 2) return NO;
    hex[length] = 0;
    *cursor = p + 1;
    return YES;
}

static NSString *PDFStringForUnicodeHex(const char *hex)
{
    size_t length = strlen(hex);
    if (!length || length % 2) return nil;
    NSMutableData *bytes = [NSMutableData dataWithLength:length / 2];
    uint8_t *output = [bytes mutableBytes];
    for (size_t i = 0; i < length / 2; i++) {
        unsigned value = 0;
        if (sscanf(hex + i * 2, "%2x", &value) != 1) return nil;
        output[i] = (uint8_t)value;
    }
    CFStringRef decoded = CFStringCreateWithBytes(kCFAllocatorDefault, [bytes bytes], (CFIndex)[bytes length], kCFStringEncodingUTF16BE, false);
    return decoded ? [(NSString *)decoded autorelease] : nil;
}

static void PDFAddCMapEntry(NSMutableDictionary *map, const char *source, const char *destination, size_t *codeLength)
{
    NSString *value = PDFStringForUnicodeHex(destination);
    if (!value.length) return;
    NSString *key = [NSString stringWithUTF8String:source];
    if (key) [map setObject:value forKey:key];
    if (!*codeLength) *codeLength = strlen(source) / 2;
}

static NSDictionary *PDFUnicodeMapForFont(CGPDFScannerRef scanner, const char *fontName, size_t *codeLength)
{
    CGPDFObjectRef fontObject = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), "Font", fontName);
    CGPDFDictionaryRef font = NULL;
    CGPDFStreamRef stream = NULL;
    if (!fontObject || !CGPDFObjectGetValue(fontObject, kCGPDFObjectTypeDictionary, &font) ||
        !CGPDFDictionaryGetStream(font, "ToUnicode", &stream)) return nil;
    CFDataRef data = CGPDFStreamCopyData(stream, NULL);
    if (!data) return nil;
    size_t dataLength = (size_t)CFDataGetLength(data);
    char *bytes = malloc(dataLength + 1);
    if (!bytes) { CFRelease(data); return nil; }
    memcpy(bytes, CFDataGetBytePtr(data), dataLength);
    bytes[dataLength] = 0;
    const char *end = bytes + dataLength;
    NSMutableDictionary *map = [NSMutableDictionary dictionary];

    for (const char *block = strstr(bytes, "beginbfchar"); block && block < end;) {
        const char *limit = strstr(block, "endbfchar");
        if (!limit || limit > end) break;
        const char *cursor = block + strlen("beginbfchar");
        while (cursor < limit) {
            char source[64], destination[128];
            if (!PDFNextCMapHex(&cursor, limit, source, sizeof(source)) ||
                !PDFNextCMapHex(&cursor, limit, destination, sizeof(destination))) break;
            PDFAddCMapEntry(map, source, destination, codeLength);
        }
        block = strstr(limit + strlen("endbfchar"), "beginbfchar");
    }

    for (const char *block = strstr(bytes, "beginbfrange"); block && block < end;) {
        const char *limit = strstr(block, "endbfrange");
        if (!limit || limit > end) break;
        const char *cursor = block + strlen("beginbfrange");
        while (cursor < limit) {
            char first[64], last[64], destination[128];
            if (!PDFNextCMapHex(&cursor, limit, first, sizeof(first)) ||
                !PDFNextCMapHex(&cursor, limit, last, sizeof(last))) break;
            unsigned long start = strtoul(first, NULL, 16), finish = strtoul(last, NULL, 16);
            if (finish < start || finish - start > 4096) break;
            while (cursor < limit && isspace((unsigned char)*cursor)) cursor++;
            if (cursor < limit && *cursor == '[') {
                cursor++;
                for (unsigned long code = start; code <= finish && cursor < limit; code++) {
                    if (!PDFNextCMapHex(&cursor, limit, destination, sizeof(destination))) break;
                    char key[64]; snprintf(key, sizeof(key), "%0*lX", (int)strlen(first), code);
                    PDFAddCMapEntry(map, key, destination, codeLength);
                }
                while (cursor < limit && *cursor != ']') cursor++;
                if (cursor < limit) cursor++;
            } else if (PDFNextCMapHex(&cursor, limit, destination, sizeof(destination))) {
                unsigned long base = strtoul(destination, NULL, 16);
                for (unsigned long code = start; code <= finish; code++) {
                    char key[64], value[128];
                    snprintf(key, sizeof(key), "%0*lX", (int)strlen(first), code);
                    snprintf(value, sizeof(value), "%0*lX", (int)strlen(destination), base + code - start);
                    PDFAddCMapEntry(map, key, value, codeLength);
                }
            }
        }
        block = strstr(limit + strlen("endbfrange"), "beginbfrange");
    }
    CFRelease(data);
    free(bytes);
    return map.count ? map : nil;
}

static NSString *PDFTextString(PDFTextScan *scan, CGPDFStringRef pdfString)
{
    if (scan->unicodeMap.count && scan->unicodeCodeLength) {
        const unsigned char *bytes = CGPDFStringGetBytePtr(pdfString);
        size_t length = CGPDFStringGetLength(pdfString), width = scan->unicodeCodeLength;
        if (bytes && length >= width) {
            NSMutableString *decoded = [NSMutableString string];
            for (size_t offset = 0; offset + width <= length; offset += width) {
                NSMutableString *key = [NSMutableString stringWithCapacity:width * 2];
                for (size_t i = 0; i < width; i++) [key appendFormat:@"%02X", bytes[offset + i]];
                NSString *character = [scan->unicodeMap objectForKey:key];
                if (character) [decoded appendString:character];
            }
            if (decoded.length) return decoded;
        }
    }
    return PDFStringFromPDFString(pdfString);
}


static void PDFTextAppendString(PDFTextScan *scan, PDFPage *page, CGPDFStringRef pdfString, BOOL newLine)
{
    NSString *string = PDFTextString(scan, pdfString);
    if (!string.length)
        return;
    PDFTextEnsurePosition(scan, page);
    if (newLine && scan->text.length && [scan->text characterAtIndex:scan->text.length - 1] != '\n') {
        [scan->text appendString:@"\n"];
        [scan->rects addObject:[NSValue valueWithRect:NSZeroRect]];
        scan->x = CGRectGetMinX([page boundsForBox:kPDFDisplayBoxCropBox]) + 36.0;
        scan->y -= scan->fontSize * 1.2;
    }
    for (NSUInteger i = 0; i < string.length;) {
        NSRange range = [string rangeOfComposedCharacterSequenceAtIndex:i];
        NSString *part = [string substringWithRange:range];
        [scan->text appendString:part];
        UniChar character = [part characterAtIndex:0];
        CGGlyph glyph = 0;
        CGSize advance = CGSizeMake(scan->fontSize * 0.5, 0);
        if (scan->font && CTFontGetGlyphsForCharacters(scan->font, &character, &glyph, 1))
            CTFontGetAdvancesForGlyphs(scan->font, kCTFontOrientationHorizontal, &glyph, &advance, 1);
        CGFloat ascent = scan->font ? CTFontGetAscent(scan->font) : scan->fontSize * 0.8;
        CGFloat descent = scan->font ? CTFontGetDescent(scan->font) : scan->fontSize * 0.2;
        CGRect bounds = CGRectMake(scan->x, scan->y - descent, MAX(advance.width, 0.1), ascent + descent);
        for (NSUInteger j = 0; j < range.length; j++)
            [scan->rects addObject:[NSValue valueWithRect:(j == 0 ? bounds : CGRectZero)]];
        scan->x += advance.width;
        i = NSMaxRange(range);
    }
}

static void PDFTextDrawString(CGPDFScannerRef scanner, void *info)
{
    PDFTextScan *scan = (PDFTextScan *)info;
    CGPDFStringRef string = NULL;
    if (CGPDFScannerPopString(scanner, &string))
        PDFTextAppendString(scan, scan->page, string, NO);
}

static void PDFTextDrawArray(CGPDFScannerRef scanner, void *info)
{
    PDFTextScan *scan = (PDFTextScan *)info;
    CGPDFArrayRef array = NULL;
    if (!CGPDFScannerPopArray(scanner, &array) || !array)
        return;
    for (size_t i = 0; i < CGPDFArrayGetCount(array); i++) {
        CGPDFStringRef string = NULL;
        CGPDFReal adjustment = 0;
        if (CGPDFArrayGetString(array, i, &string))
            PDFTextAppendString(scan, scan->page, string, NO);
        else if (CGPDFArrayGetNumber(array, i, &adjustment))
            scan->x -= adjustment * scan->fontSize / 1000.0;
    }
}

static void PDFTextMoveLine(CGPDFScannerRef scanner, void *info)
{
    PDFTextScan *scan = (PDFTextScan *)info;
    CGPDFReal ty = 0, tx = 0;
    if (CGPDFScannerPopNumber(scanner, &ty) && CGPDFScannerPopNumber(scanner, &tx)) {
        if (scan->text.length && [scan->text characterAtIndex:scan->text.length - 1] != '\n') {
            [scan->text appendString:@"\n"];
            [scan->rects addObject:[NSValue valueWithRect:NSZeroRect]];
        }
        scan->x += tx;
        scan->y += ty;
        scan->hasPosition = YES;
    }
}

static void PDFTextNextLine(CGPDFScannerRef scanner, void *info)
{
    (void)scanner;
    PDFTextScan *scan = (PDFTextScan *)info;
    if (scan->text.length && [scan->text characterAtIndex:scan->text.length - 1] != '\n') {
        [scan->text appendString:@"\n"];
        [scan->rects addObject:[NSValue valueWithRect:NSZeroRect]];
    }
    scan->x = 0;
    scan->y -= scan->fontSize * 1.2;
}

static void PDFTextSetMatrix(CGPDFScannerRef scanner, void *info)
{
    PDFTextScan *scan = (PDFTextScan *)info;
    CGPDFReal v[6];
    for (int i = 5; i >= 0; i--)
        if (!CGPDFScannerPopNumber(scanner, &v[i]))
            return;
    scan->x = v[4];
    scan->y = v[5];
    scan->hasPosition = YES;
}

static void PDFTextSetFontSize(CGPDFScannerRef scanner, void *info)
{
    PDFTextScan *scan = (PDFTextScan *)info;
    CGPDFReal size = 0;
    const char *name = NULL;
    if (CGPDFScannerPopNumber(scanner, &size) && CGPDFScannerPopName(scanner, &name)) {
        PDFTextSetFont(scan, size);
        [scan->unicodeMap release];
        scan->unicodeCodeLength = 0;
        scan->unicodeMap = [PDFUnicodeMapForFont(scanner, name, &scan->unicodeCodeLength) retain];
    }
}

static void PDFTextQuote(CGPDFScannerRef scanner, void *info)
{
    PDFTextNextLine(scanner, info);
    PDFTextDrawString(scanner, info);
}

static void PDFTextDoubleQuote(CGPDFScannerRef scanner, void *info)
{
    PDFTextScan *scan = (PDFTextScan *)info;
    CGPDFReal wordSpacing = 0, charSpacing = 0;
    CGPDFStringRef string = NULL;
    if (CGPDFScannerPopString(scanner, &string)) {
        CGPDFScannerPopNumber(scanner, &charSpacing);
        CGPDFScannerPopNumber(scanner, &wordSpacing);
        (void)charSpacing;
        (void)wordSpacing;
        PDFTextNextLine(scanner, info);
        PDFTextAppendString(scan, scan->page, string, NO);
    }
}

static NSString *PDFExtractText(PDFPage *page, CGPDFPageRef pageRef, NSMutableArray *rects)
{
    NSMutableString *text = [NSMutableString string];
    PDFTextScan scan = { text, rects, page, 0, 0, 12.0, NO, NULL, nil, 0 };
    PDFTextSetFont(&scan, 12.0);
    CGPDFOperatorTableRef table = CGPDFOperatorTableCreate();
    CGPDFOperatorTableSetCallback(table, "Tj", PDFTextDrawString);
    CGPDFOperatorTableSetCallback(table, "TJ", PDFTextDrawArray);
    CGPDFOperatorTableSetCallback(table, "Td", PDFTextMoveLine);
    CGPDFOperatorTableSetCallback(table, "TD", PDFTextMoveLine);
    CGPDFOperatorTableSetCallback(table, "Tm", PDFTextSetMatrix);
    CGPDFOperatorTableSetCallback(table, "Tf", PDFTextSetFontSize);
    CGPDFOperatorTableSetCallback(table, "T*", PDFTextNextLine);
    CGPDFOperatorTableSetCallback(table, "'", PDFTextQuote);
    CGPDFOperatorTableSetCallback(table, "\"", PDFTextDoubleQuote);
    CGPDFContentStreamRef stream = CGPDFContentStreamCreateWithPage(pageRef);
    CGPDFScannerRef scanner = stream ? CGPDFScannerCreate(stream, table, &scan) : NULL;
    if (scanner)
        CGPDFScannerScan(scanner);
    if (scanner)
        CGPDFScannerRelease(scanner);
    if (stream)
        CGPDFContentStreamRelease(stream);
    CGPDFOperatorTableRelease(table);
    if (scan.font)
        CFRelease(scan.font);
    [scan.unicodeMap release];
    while (rects.count < text.length)
        [rects addObject:[NSValue valueWithRect:NSZeroRect]];
    (void)page;
    return text;
}

/* An outline item and those under it, from the file's linked dictionaries. */
static void PDFReadOutline(PDFOutline *parent, CGPDFDictionaryRef node, PDFDocument *document, NSUInteger *left, int depth)
{
    CGPDFDictionaryRef item = NULL;
    if (depth > 64 || !CGPDFDictionaryGetDictionary(node, "First", &item)) return;
    for (; item && *left; (*left)--) {
        PDFOutline *outline = [[PDFOutline alloc] init];
        CGPDFObjectRef object = NULL; CGPDFDictionaryRef action = NULL; CGPDFInteger count = 0;
        outline->_fparent = parent; outline->_fdocument = document;
        outline->_flabel = [PDFStringValue(item, "Title") copy];
        if (CGPDFDictionaryGetObject(item, "Dest", &object)) outline->_fdestination = [PDFDestinationFromObject(object, document) retain];
        else if (CGPDFDictionaryGetDictionary(item, "A", &action)) {
            outline->_faction = [PDFActionFromDictionary(action, document) retain];
            if ([outline->_faction isKindOfClass:[PDFActionGoTo class]]) outline->_fdestination = [[(PDFActionGoTo *)outline->_faction destination] retain];
        }
        CGPDFDictionaryGetInteger(item, "Count", &count);
        outline->_fopen = count > 0;
        [parent->_fchildren addObject:outline]; [outline release];
        PDFReadOutline(outline, item, document, left, depth + 1);
        if (!CGPDFDictionaryGetDictionary(item, "Next", &item)) break;
    }
}

/* The value for a page in a number tree of labels: the last one at or before it. */
static CGPDFDictionaryRef PDFLabelRange(CGPDFDictionaryRef node, CGPDFInteger page, CGPDFInteger *start, int depth)
{
    CGPDFArrayRef array = NULL; CGPDFDictionaryRef best = NULL, found = NULL; CGPDFInteger at = 0;
    if (depth > 32) return NULL;
    if (CGPDFDictionaryGetArray(node, "Nums", &array))
        for (size_t i = 0; i + 1 < CGPDFArrayGetCount(array); i += 2)
            if (CGPDFArrayGetInteger(array, i, &at) && at <= page && (!best || at >= *start) && CGPDFArrayGetDictionary(array, i + 1, &found)) { best = found; *start = at; }
    if (CGPDFDictionaryGetArray(node, "Kids", &array))
        for (size_t i = 0; i < CGPDFArrayGetCount(array); i++) {
            CGPDFDictionaryRef kid = NULL; CGPDFInteger from = 0;
            if (CGPDFArrayGetDictionary(array, i, &kid) && (found = PDFLabelRange(kid, page, &from, depth + 1)) && (!best || from >= *start)) { best = found; *start = from; }
        }
    return best;
}

static NSString *PDFRoman(NSInteger value)
{
    static const struct { NSInteger value; NSString *text; } parts[] = { {1000, @"m"}, {900, @"cm"}, {500, @"d"}, {400, @"cd"}, {100, @"c"}, {90, @"xc"},
        {50, @"l"}, {40, @"xl"}, {10, @"x"}, {9, @"ix"}, {5, @"v"}, {4, @"iv"}, {1, @"i"} };
    NSMutableString *text = [NSMutableString string];
    for (size_t i = 0; i < 13; i++) for (; value >= parts[i].value; value -= parts[i].value) [text appendString:parts[i].text];
    return text;
}

/* A page's label in its own file: a prefix, then a number written one of five ways. */
static NSString *PDFLabelForPage(CGPDFPageRef page)
{
    CGPDFDocumentRef document = CGPDFPageGetDocument(page);
    CGPDFInteger index = (CGPDFInteger)CGPDFPageGetPageNumber(page) - 1, start = 0, first = 1;
    CGPDFDictionaryRef tree = NULL, range = NULL, catalog = document ? CGPDFDocumentGetCatalog(document) : NULL;
    if (catalog && CGPDFDictionaryGetDictionary(catalog, "PageLabels", &tree)) range = PDFLabelRange(tree, index, &start, 0);
    if (!range) return [NSString stringWithFormat:@"%ld", (long)index + 1];
    CGPDFDictionaryGetInteger(range, "St", &first);
    NSInteger number = index - start + first;
    NSString *style = PDFNameValue(range, "S"), *text = @"";
    if ([style isEqualToString:@"D"]) text = [NSString stringWithFormat:@"%ld", (long)number];
    else if ([style.lowercaseString isEqualToString:@"r"]) text = PDFRoman(number);
    else if ([style.lowercaseString isEqualToString:@"a"] && number > 0)
        text = [@"" stringByPaddingToLength:(NSUInteger)(number - 1) / 26 + 1 withString:[NSString stringWithFormat:@"%c", (char)('a' + (number - 1) % 26)] startingAtIndex:0];
    if ([style isEqualToString:@"R"] || [style isEqualToString:@"A"]) text = text.uppercaseString;
    return [PDFStringValue(range, "P") ?: @"" stringByAppendingString:text];
}

@implementation PDFOutline
- (instancetype)init
{
    if ((self = [super init])) { _fchildren = [NSMutableArray new]; _fopen = YES; }
    return self;
}
- (PDFDocument *)document { return _fdocument; }
- (PDFOutline *)parent { return _fparent; }
- (NSUInteger)numberOfChildren { return _fchildren.count; }
- (NSUInteger)index { return _fparent ? [_fparent->_fchildren indexOfObjectIdenticalTo:self] : 0; }
- (PDFOutline *)childAtIndex:(NSUInteger)index
{
    if (index >= _fchildren.count) [NSException raise:NSRangeException format:@"PDF outline child index out of range"];
    return [_fchildren objectAtIndex:index];
}
- (void)insertChild:(PDFOutline *)child atIndex:(NSUInteger)index
{
    if (!child || index > _fchildren.count) [NSException raise:NSRangeException format:@"PDF outline child index out of range"];
    [child retain]; [child removeFromParent];
    [_fchildren insertObject:child atIndex:index]; [child _setDocument:_fdocument parent:self root:NO]; [child release];
    [self _changed];
}
- (void)removeFromParent
{
    if (!_fparent) return;
    PDFOutline *parent = _fparent;
    [self retain]; [parent->_fchildren removeObjectIdenticalTo:self]; _fparent = nil;
    PDFDocument *document = _fdocument; [self _setDocument:nil parent:nil root:NO]; if (document) { document->_foutlineChanged = YES; [document _markDirty]; } [self release];
}
- (NSString *)label { return _flabel; }
- (void)setLabel:(NSString *)label { if (_flabel != label) { [_flabel release]; _flabel = [label copy]; } [self _changed]; }
- (BOOL)isOpen { return _froot ? YES : (_fchildren.count ? _fopen : NO); }
- (void)setIsOpen:(BOOL)value { if (!_froot && _fchildren.count) { _fopen = value; [self _changed]; } }
- (PDFDestination *)destination { return _fdestination; }
- (void)setDestination:(PDFDestination *)destination { if (_fdestination != destination) { [_fdestination release]; _fdestination = [destination retain]; } if (destination) { [_faction release]; _faction = nil; } [self _changed]; }
- (PDFAction *)action { return _faction ? _faction : (_fdestination ? [[[PDFActionGoTo alloc] initWithDestination:_fdestination] autorelease] : nil); }
- (void)setAction:(PDFAction *)action { if (_faction != action) { [_faction release]; _faction = [action retain]; } if (action) { [_fdestination release]; _fdestination = nil; } [self _changed]; }
- (void)_changed { if (_fdocument) { _fdocument->_foutlineChanged = YES; [_fdocument _markDirty]; } }
- (void)_setDocument:(PDFDocument *)document parent:(PDFOutline *)parent root:(BOOL)root
{
    _fdocument = document; _fparent = parent; _froot = root;
    for (PDFOutline *child in _fchildren) [child _setDocument:document parent:self root:NO];
}
- (void)dealloc { [_fchildren release]; [_flabel release]; [_fdestination release]; [_faction release]; [super dealloc]; }
@end

@implementation PDFPage
- (instancetype)initWithImage:(NSImage *)image options:(NSDictionary *)options
{
    NSInteger turn = [options[PDFPageImageInitializationOptionRotation] integerValue];
    if (turn % 90) [NSException raise:NSInvalidArgumentException format:@"PDFPageImageInitializationOptionRotation must be a multiple of 90"];
    if (!(self = [super init])) return nil;
    CGImageRef pixels = [image CGImageForProposedRect:NULL context:nil hints:nil];
    if (!pixels) { [self release]; return nil; }
    turn = (turn % 360 + 360) % 360;
    BOOL side = turn == 90 || turn == 270;
    CGFloat width = CGImageGetWidth(pixels), height = CGImageGetHeight(pixels);
    CGSize size = side ? CGSizeMake(height, width) : CGSizeMake(width, height);
    NSValue *given = options[PDFPageImageInitializationOptionMediaBox];
    CGRect box = given ? given.rectValue : CGRectMake(0, 0, size.width, size.height);
    CGFloat fit = MIN(box.size.width / size.width, box.size.height / size.height);
    if (fit > 1 && ![options[PDFPageImageInitializationOptionUpscaleIfSmaller] boolValue]) fit = 1;
    CGPDFDocumentRef made = PDFCreateDrawn(box, ^(CGContextRef context) {
        CGContextTranslateCTM(context, CGRectGetMidX(box), CGRectGetMidY(box));
        CGContextRotateCTM(context, -turn * M_PI / 180);
        CGContextDrawImage(context, CGRectMake(-width * fit / 2, -height * fit / 2, width * fit, height * fit), pixels);
    });
    CGPDFPageRef page = made ? CGPDFDocumentGetPage(made, 1) : NULL;
    if (!page) { CGPDFDocumentRelease(made); [self release]; return nil; }
    [self _setPageRef:page];
    CGPDFDocumentRelease(made);
    return self;
}
- (instancetype)initWithImage:(NSImage *)image { return [self initWithImage:image options:@{}]; }
- (void)_setPageRef:(CGPDFPageRef)page
{
    _fcharacterRects = [NSMutableArray new];
    _fdisplaysAnnotations = YES;
    _fboxes[0] = CGRectMake(0, 0, 612, 792);
    _fpageRef = CGPDFPageRetain(page);
    if (page) _frotation = CGPDFPageGetRotationAngle(page);
}
- (instancetype)init
{
    if ((self = [super init])) [self _setPageRef:NULL];
    return self;
}
- (instancetype)_initWithDocument:(PDFDocument *)document pageRef:(CGPDFPageRef)pageRef
{
    if ((self = [self init])) { _fdocument = document; [_fcharacterRects release]; [self _setPageRef:pageRef]; }
    return self;
}
- (NSMutableArray *)_annotationList
{
    if (_fannotations) return _fannotations;
    _fannotations = [NSMutableArray new];
    CGPDFArrayRef array = NULL;
    if (!_fpageRef || !CGPDFDictionaryGetArray(CGPDFPageGetDictionary(_fpageRef), "Annots", &array)) return _fannotations;
    size_t count = CGPDFArrayGetCount(array);
    NSMapTable *made = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsOpaqueMemory | NSPointerFunctionsOpaquePersonality valueOptions:NSPointerFunctionsStrongMemory];
    for (size_t i = 0; i < count; i++) {
        CGPDFDictionaryRef dictionary = NULL;
        if (!CGPDFArrayGetDictionary(array, i, &dictionary) || !PDFNameValue(dictionary, "Subtype") || [(id)NSMapGet(made, dictionary) isKindOfClass:[PDFAnnotation class]]) continue;
        Class class = _fdocument ? [_fdocument _classForAnnotationType:PDFNameValue(dictionary, "Subtype")] : [PDFAnnotation class];
        PDFAnnotation *annotation = [[class alloc] _initWithDictionary:dictionary page:self document:CGPDFPageGetDocument(_fpageRef)];
        if (!annotation) continue;
        [_fannotations addObject:annotation];
        NSMapInsert(made, dictionary, annotation);
        [annotation release];
    }
    /* notes and their windows; a note without one gets one */
    for (PDFAnnotation *annotation in _fannotations) {
        CGPDFDictionaryRef popup = NULL;
        if ([[annotation _subtype] isEqualToString:@"Popup"] || !annotation->_fsource) continue;
        if (CGPDFDictionaryGetDictionary(annotation->_fsource, "Popup", &popup)) {
            PDFAnnotation *window = (id)NSMapGet(made, popup);
            if ([[window _subtype] isEqualToString:@"Popup"] && !window->_fparent) { annotation->_fpopup = [window retain]; window->_fparent = annotation; }
        }
        if (!annotation->_fpopup && [[annotation _subtype] isEqualToString:@"Text"]) [annotation _addPopup];
    }
    return _fannotations;
}
- (PDFDocument *)document { return _fdocument; }
- (CGPDFPageRef)pageRef { return _fpageRef; }
- (NSString *)description { return [NSString stringWithFormat:@"<%@: %p> page index %lu", [self class], self, (unsigned long)(_fdocument ? [_fdocument indexForPage:self] : 0)]; }
- (NSString *)label { return _fpageRef ? PDFLabelForPage(_fpageRef) : nil; }
- (PDFRect)boundsForBox:(PDFDisplayBox)box
{
    if (box < kPDFDisplayBoxMediaBox || box > kPDFDisplayBoxArtBox) [NSException raise:NSRangeException format:@"Invalid PDF display box %ld", (long)box];
    CGRect media = _fboxSet[0] || !_fpageRef ? _fboxes[0] : PDFRectForCGPDFBox(_fpageRef, kPDFDisplayBoxMediaBox);
    if (box == kPDFDisplayBoxMediaBox) return media;
    CGRect rect = media;
    if (_fboxSet[box]) rect = _fboxes[box];
    else if (box != kPDFDisplayBoxCropBox && _fboxSet[1]) rect = _fboxes[1];
    else if (_fpageRef) rect = PDFRectForCGPDFBox(_fpageRef, box);
    CGRect inside = CGRectIntersection(rect, media);
    return CGRectIsEmpty(inside) ? media : inside;
}
- (void)setBounds:(PDFRect)bounds forBox:(PDFDisplayBox)box
{
    if (box < kPDFDisplayBoxMediaBox || box > kPDFDisplayBoxArtBox) [NSException raise:NSRangeException format:@"Invalid PDF display box %ld", (long)box];
    if (CGRectIsEmpty(bounds)) {
        /* takes the box away, but a page always has a media box */
        if (box == kPDFDisplayBoxMediaBox) return;
        bounds = [self boundsForBox:kPDFDisplayBoxMediaBox];
    }
    _fboxes[box] = bounds; _fboxSet[box] = YES; [self _markDirty];
}
- (NSInteger)rotation { return _frotation; }
- (void)setRotation:(NSInteger)rotation
{
    NSInteger normalized = (rotation % 360 + 360) % 360;
    normalized = ((normalized + 45) / 90 * 90) % 360;
    if (_frotation != normalized) { _frotation = normalized; [self _markDirty]; }
}
- (NSArray *)annotations { return [[[self _annotationList] copy] autorelease]; }
- (BOOL)displaysAnnotations { return _fdisplaysAnnotations; }
- (void)setDisplaysAnnotations:(BOOL)value { _fdisplaysAnnotations = value; }
- (void)addAnnotation:(PDFAnnotation *)annotation
{
    NSMutableArray *list = [self _annotationList];
    if (!annotation || [list indexOfObjectIdenticalTo:annotation] != NSNotFound) return;
    [[annotation retain] autorelease];
    if (annotation->_fpage) [annotation->_fpage removeAnnotation:annotation];
    [list addObject:annotation]; annotation.page = self;
    PDFAnnotation *popup = annotation->_fpopup;
    if (popup && [list indexOfObjectIdenticalTo:popup] == NSNotFound) [list addObject:popup];
    [self _markDirty];
}
- (void)removeAnnotation:(PDFAnnotation *)annotation
{
    NSMutableArray *list = [self _annotationList];
    if (!annotation || [list indexOfObjectIdenticalTo:annotation] == NSNotFound) return;
    [[annotation retain] autorelease];
    annotation.page = nil;
    if (annotation->_fpopup) [list removeObjectIdenticalTo:annotation->_fpopup];
    [list removeObjectIdenticalTo:annotation];
    [self _markDirty];
}
- (PDFAnnotation *)annotationAtPoint:(PDFPoint)point
{
    for (PDFAnnotation *annotation in [[self _annotationList] reverseObjectEnumerator])
        if (annotation.shouldDisplay && CGRectContainsPoint(annotation.bounds, point)) return annotation;
    return nil;
}
/* From the page's space to one where the box, turned, has its corner at 0,0. */
- (CGAffineTransform)transformForBox:(PDFDisplayBox)box
{
    CGRect r = [self boundsForBox:box];
    CGFloat x = r.origin.x, y = r.origin.y, w = r.size.width, h = r.size.height;
    switch (_frotation) {
    case 90: return CGAffineTransformMake(0, -1, 1, 0, -y, x + w);
    case 180: return CGAffineTransformMake(-1, 0, 0, -1, x + w, y + h);
    case 270: return CGAffineTransformMake(0, 1, -1, 0, y + h, -x);
    default: return CGAffineTransformMake(1, 0, 0, 1, -x, -y);
    }
}
- (void)transformContext:(CGContextRef)context forBox:(PDFDisplayBox)box
{
    if (context) CGContextConcatCTM(context, [self transformForBox:box]);
}
- (void)transformContextForBox:(PDFDisplayBox)box { [self transformContext:[[NSGraphicsContext currentContext] CGContext] forBox:box]; }
- (void)drawWithBox:(PDFDisplayBox)box { [self drawWithBox:box toContext:[[NSGraphicsContext currentContext] CGContext]]; }
- (void)drawWithBox:(PDFDisplayBox)box toContext:(CGContextRef)context
{
    if (!context) return;
    CGContextSaveGState(context);
    if (_fpageRef) {
        CGContextSaveGState(context);
        [self transformContext:context forBox:box];
        CGContextClipToRect(context, [self boundsForBox:box]);
        CGContextDrawPDFPage(context, _fpageRef);
        CGContextRestoreGState(context);
    }
    if (_fdisplaysAnnotations)
        for (PDFAnnotation *annotation in [self _annotationList])
            if (annotation.shouldDisplay && !([annotation->_fvalues[@"/F"] unsignedIntegerValue] & 2)) [annotation drawWithBox:box inContext:context];
    CGContextRestoreGState(context);
}
- (BOOL)_hasCustomDrawing
{
    SEL now = @selector(drawWithBox:toContext:), older = @selector(drawWithBox:);
    return class_getMethodImplementation([self class], now) != class_getMethodImplementation([PDFPage class], now) ||
           class_getMethodImplementation([self class], older) != class_getMethodImplementation([PDFPage class], older);
}
- (NSImage *)thumbnailOfSize:(PDFSize)size forBox:(PDFDisplayBox)box
{
    if (size.width <= 0 || size.height <= 0) return nil;
    CGSize bounds = [self boundsForBox:box].size;
    if (_frotation % 180) bounds = CGSizeMake(bounds.height, bounds.width);
    CGFloat scale = MIN(size.width / MAX(bounds.width, 1), size.height / MAX(bounds.height, 1));
    size_t width = MAX(1, (size_t)(bounds.width * scale + 1e-6)), height = MAX(1, (size_t)(bounds.height * scale + 1e-6));
    CGColorSpaceRef colorSpace = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef context = CGBitmapContextCreate(NULL, width, height, 8, width * 4, colorSpace, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(colorSpace);
    if (!context) return nil;
    CGContextSetRGBFillColor(context, 1, 1, 1, 1); CGContextFillRect(context, CGRectMake(0, 0, width, height));
    CGContextScaleCTM(context, scale, scale);
    [self drawWithBox:box toContext:context];
    CGImageRef image = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    NSImage *result = image ? [[[NSImage alloc] initWithCGImage:image size:NSMakeSize(width, height)] autorelease] : nil;
    CGImageRelease(image);
    return result;
}
- (NSString *)string
{
    if (!_ftextLoaded) {
        [_ftext release]; _ftext = [PDFExtractText(self, _fpageRef, _fcharacterRects) mutableCopy];
        _ftextLoaded = YES;
    }
    return _ftext;
}
- (NSAttributedString *)attributedString
{
    NSString *string = self.string;
    if (!string) return nil;
    CTFontRef font = CTFontCreateWithName(CFSTR("Helvetica"), 12, NULL);
    NSDictionary *attributes = font ? [NSDictionary dictionaryWithObject:(id)font forKey:(id)kCTFontAttributeName] : [NSDictionary dictionary];
    NSAttributedString *result = [[[NSAttributedString alloc] initWithString:string attributes:attributes] autorelease];
    if (font) CFRelease(font);
    return result;
}
- (NSUInteger)numberOfCharacters { return self.string.length; }
- (PDFRect)characterBoundsAtIndex:(NSInteger)index
{
    NSString *string = self.string;
    if (index < 0 || (NSUInteger)index >= string.length) [NSException raise:NSRangeException format:@"PDF character index out of range"];
    return [_fcharacterRects[(NSUInteger)index] rectValue];
}
- (NSInteger)characterIndexAtPoint:(PDFPoint)point
{
    [self string];
    for (NSUInteger i = 0; i < _fcharacterRects.count; i++)
        if (CGRectContainsPoint([_fcharacterRects[i] rectValue], point)) return (NSInteger)i;
    return NSNotFound;
}
- (PDFSelection *)selectionForRange:(NSRange)range
{
    NSUInteger length = self.string.length;
    if (range.location >= length || !range.length) return nil;
    range.length = MIN(range.length, length - range.location);
    return [[[PDFSelection alloc] _initWithDocument:_fdocument page:self range:range] autorelease];
}
- (PDFSelection *)selectionForWordAtPoint:(PDFPoint)point
{
    NSInteger index = [self characterIndexAtPoint:point];
    if (index == NSNotFound) return nil;
    NSString *string = self.string; NSUInteger start = (NSUInteger)index, end = start + 1;
    while (start && PDFCharacterIsWord(string, start - 1)) start--;
    while (end < string.length && PDFCharacterIsWord(string, end)) end++;
    return [self selectionForRange:NSMakeRange(start, end - start)];
}
- (PDFSelection *)selectionForLineAtPoint:(PDFPoint)point
{
    NSInteger index = [self characterIndexAtPoint:point];
    if (index == NSNotFound) return nil;
    NSString *string = self.string; NSUInteger start = (NSUInteger)index, end = start;
    while (start && [string characterAtIndex:start - 1] != '\n') start--;
    while (end < string.length && [string characterAtIndex:end] != '\n') end++;
    return [self selectionForRange:NSMakeRange(start, end - start)];
}
- (PDFSelection *)selectionFromPoint:(PDFPoint)startPoint toPoint:(PDFPoint)endPoint
{
    NSInteger a = [self characterIndexAtPoint:startPoint], b = [self characterIndexAtPoint:endPoint];
    if (a == NSNotFound || b == NSNotFound) return nil;
    NSUInteger start = MIN((NSUInteger)a, (NSUInteger)b), end = MAX((NSUInteger)a, (NSUInteger)b) + 1;
    return [self selectionForRange:NSMakeRange(start, end - start)];
}
- (PDFSelection *)selectionForRect:(PDFRect)rect
{
    [self string]; NSUInteger start = NSNotFound, end = 0;
    for (NSUInteger i = 0; i < _fcharacterRects.count; i++) {
        if (CGRectIntersectsRect([_fcharacterRects[i] rectValue], rect)) { if (start == NSNotFound) start = i; end = i + 1; }
    }
    return start == NSNotFound ? nil : [self selectionForRange:NSMakeRange(start, end - start)];
}
- (CGRect)_boundsForRange:(NSRange)range
{
    [self string]; CGRect result = CGRectNull;
    NSUInteger end = MIN(NSMaxRange(range), _fcharacterRects.count);
    for (NSUInteger i = range.location; i < end; i++) {
        CGRect rect = [_fcharacterRects[i] rectValue];
        if (CGRectIsEmpty(rect)) continue;
        result = CGRectIsNull(result) ? rect : CGRectUnion(result, rect);
    }
    return CGRectIsNull(result) ? CGRectZero : result;
}
- (NSString *)_stringForRange:(NSRange)range
{
    NSString *string = self.string;
    if (range.location >= string.length) return @"";
    return [string substringWithRange:NSMakeRange(range.location, MIN(range.length, string.length - range.location))];
}
- (NSData *)dataRepresentation { return PDFWritePages(@[self], nil, nil); }
- (void)_markDirty { [_fdocument _markDirty]; }
- (id)copyWithZone:(NSZone *)zone
{
    PDFPage *copy = [[[self class] allocWithZone:zone] _initWithDocument:nil pageRef:_fpageRef];
    copy->_frotation = _frotation; memcpy(copy->_fboxes, _fboxes, sizeof _fboxes); memcpy(copy->_fboxSet, _fboxSet, sizeof _fboxSet);
    copy->_fdisplaysAnnotations = _fdisplaysAnnotations;
    copy->_fannotations = [NSMutableArray new];
    for (PDFAnnotation *annotation in [self _annotationList]) if (!annotation->_fparent) [copy addAnnotation:[[annotation copy] autorelease]];
    return copy;
}
- (void)dealloc
{
    for (PDFAnnotation *annotation in _fannotations) annotation->_fpage = nil;
    CGPDFPageRelease(_fpageRef);
    [_fannotations release]; [_ftext release]; [_fcharacterRects release];
    [super dealloc];
}
@end

@interface PDFSelectionRange : NSObject {
@public PDFPage *page; NSRange range;
}
@end
@implementation PDFSelectionRange
- (void)dealloc { [page release]; [super dealloc]; }
@end

@implementation PDFSelection {
@public
    PDFDocument *_fdocument;
    NSMutableArray *_franges;
    NSColor *_fcolor;
}
- (instancetype)init
{
    PDFDocument *document = [[PDFDocument alloc] init];
    PDFSelection *selection = [self initWithDocument:document];
    [document release];
    return selection;
}
- (instancetype)initWithDocument:(PDFDocument *)document
{
    if ((self = [super init])) { _fdocument = [document retain]; _franges = [NSMutableArray new]; }
    return self;
}
- (instancetype)_initWithDocument:(PDFDocument *)document page:(PDFPage *)page range:(NSRange)range
{
    if ((self = [self initWithDocument:document])) [self _addPage:page range:range];
    return self;
}
- (void)_addPage:(PDFPage *)page range:(NSRange)range
{
    if (!page || !range.length) return;
    PDFSelectionRange *entry = [PDFSelectionRange new]; entry->page = [page retain]; entry->range = range; [_franges addObject:entry]; [entry release];
}
- (NSArray *)pages
{
    NSMutableArray *pages = [NSMutableArray array];
    for (PDFSelectionRange *entry in _franges) if (![pages containsObject:entry->page]) [pages addObject:entry->page];
    [pages sortUsingComparator:^NSComparisonResult(PDFPage *a, PDFPage *b) { NSUInteger x = [_fdocument indexForPage:a], y = [_fdocument indexForPage:b]; return x < y ? NSOrderedAscending : (x > y ? NSOrderedDescending : NSOrderedSame); }];
    return pages;
}
- (NSColor *)color { return _fcolor; }
- (void)setColor:(NSColor *)color { if (_fcolor != color) { [_fcolor release]; _fcolor = [color copy]; } }
- (NSString *)string
{
    NSMutableArray *parts = [NSMutableArray array];
    PDFPage *lastPage = nil;
    for (PDFSelectionRange *entry in _franges) {
        if (lastPage && lastPage != entry->page) [parts addObject:@"\n"];
        [parts addObject:[entry->page _stringForRange:entry->range]]; lastPage = entry->page;
    }
    return [parts componentsJoinedByString:@""];
}
- (NSAttributedString *)attributedString { return [[[NSAttributedString alloc] initWithString:self.string ?: @""] autorelease]; }
- (PDFRect)boundsForPage:(PDFPage *)page
{
    CGRect bounds = CGRectNull;
    for (PDFSelectionRange *entry in _franges) if (entry->page == page) { CGRect part = [page _boundsForRange:entry->range]; if (!CGRectIsEmpty(part)) bounds = CGRectIsNull(bounds) ? part : CGRectUnion(bounds, part); }
    return CGRectIsNull(bounds) ? CGRectZero : bounds;
}
- (NSUInteger)numberOfTextRangesOnPage:(PDFPage *)page { NSUInteger n = 0; for (PDFSelectionRange *entry in _franges) if (entry->page == page) n++; return n; }
- (NSRange)rangeAtIndex:(NSUInteger)index onPage:(PDFPage *)page
{
    for (PDFSelectionRange *entry in _franges) if (entry->page == page) { if (!index--) return entry->range; }
    [NSException raise:NSRangeException format:@"PDF selection range index out of range"];
    return NSMakeRange(NSNotFound, 0);
}
- (NSArray *)selectionsByLine
{
    NSMutableArray *result = [NSMutableArray array];
    for (PDFSelectionRange *entry in _franges) {
        NSString *text = entry->page.string; NSUInteger end = NSMaxRange(entry->range), start = entry->range.location;
        while (start < end) {
            NSUInteger lineEnd = start;
            while (lineEnd < end && [text characterAtIndex:lineEnd] != '\n') lineEnd++;
            PDFSelection *line = [[[PDFSelection alloc] _initWithDocument:_fdocument page:entry->page range:NSMakeRange(start, lineEnd - start)] autorelease];
            if (line.string.length) [result addObject:line];
            start = lineEnd + 1;
        }
    }
    return result;
}
- (void)addSelection:(PDFSelection *)selection { for (PDFSelectionRange *entry in selection->_franges) [self _addPage:entry->page range:entry->range]; }
- (void)addSelections:(NSArray *)selections { for (PDFSelection *selection in selections) [self addSelection:selection]; }
- (void)extendSelectionAtEnd:(NSInteger)succeed
{
    if (!_franges.count || !succeed) return;
    PDFSelectionRange *last = [_franges lastObject]; NSUInteger length = last->page.string.length;
    NSInteger target = (NSInteger)NSMaxRange(last->range) + succeed;
    target = MAX((NSInteger)last->range.location, MIN(target, (NSInteger)length));
    last->range.length = (NSUInteger)target - last->range.location;
}
- (void)extendSelectionAtStart:(NSInteger)precede
{
    if (!_franges.count || !precede) return;
    PDFSelectionRange *first = [_franges objectAtIndex:0]; NSInteger start = (NSInteger)first->range.location - precede;
    start = MAX(0, MIN(start, (NSInteger)NSMaxRange(first->range)));
    first->range.length += first->range.location - (NSUInteger)start; first->range.location = (NSUInteger)start;
}
- (void)extendSelectionForLineBoundaries
{
    for (PDFSelectionRange *entry in _franges) {
        NSString *text = entry->page.string; NSUInteger start = entry->range.location, end = NSMaxRange(entry->range);
        while (start && [text characterAtIndex:start - 1] != '\n') start--;
        while (end < text.length && [text characterAtIndex:end] != '\n') end++;
        entry->range = NSMakeRange(start, end - start);
    }
}
- (void)drawForPage:(PDFPage *)page active:(BOOL)active { [self drawForPage:page withBox:kPDFDisplayBoxCropBox active:active]; }
- (void)drawForPage:(PDFPage *)page withBox:(PDFDisplayBox)box active:(BOOL)active
{
    NSColor *color = _fcolor ?: (active ? [NSColor selectedTextBackgroundColor] : [NSColor secondarySelectedControlColor]);
    [color set];
    for (PDFSelectionRange *entry in _franges) if (entry->page == page) {
        NSUInteger end = MIN(NSMaxRange(entry->range), page.numberOfCharacters);
        for (NSUInteger i = entry->range.location; i < end; i++) NSRectFill([page characterBoundsAtIndex:(NSInteger)i]);
    }
    (void)box;
}
- (id)copyWithZone:(NSZone *)zone
{
    PDFSelection *copy = [[[self class] allocWithZone:zone] initWithDocument:_fdocument];
    [copy addSelection:self]; copy->_fcolor = [_fcolor copy]; return copy;
}
- (void)dealloc { [_fdocument release]; [_franges release]; [_fcolor release]; [super dealloc]; }
@end

@implementation PDFDocument
- (void)_start { _fpages = [NSMutableArray new]; _fattributes = [NSMutableDictionary new]; _fdirty = YES; }
- (instancetype)init
{
    if ((self = [super init])) [self _start];
    return self;
}
- (instancetype)initWithURL:(NSURL *)url
{
    if (!(self = [super init])) return nil;
    [self _start];
    NSData *data = [NSData dataWithContentsOfURL:url];
    if (!data || ![self _loadData:data]) { [self release]; return nil; }
    _furl = [url copy];
    return self;
}
- (instancetype)initWithData:(NSData *)data
{
    if (!(self = [super init])) return nil;
    [self _start];
    if (![self _loadData:data]) { [self release]; return nil; }
    return self;
}
- (BOOL)_loadData:(NSData *)data
{
    CGDataProviderRef provider = data.length ? CGDataProviderCreateWithCFData((CFDataRef)data) : NULL;
    _fdocumentRef = provider ? CGPDFDocumentCreateWithProvider(provider) : NULL;
    CGDataProviderRelease(provider);
    if (!_fdocumentRef) return NO;
    _fdata = [data copy]; _fdirty = NO;
    int major = 0, minor = 0;
    CGPDFDocumentGetVersion(_fdocumentRef, &major, &minor);
    _fmajor = major; _fminor = minor;
    if (CGPDFDocumentIsUnlocked(_fdocumentRef)) [self _loadContents];
    else [_fpages addObject:@0];
    return self.isLocked || _fpages.count;
}
/* What can be read once the document is unlocked. Pages themselves are made when asked for, by which time
   there may be a delegate with a class for them. */
- (void)_loadContents
{
    CGPDFDictionaryRef info = CGPDFDocumentGetInfo(_fdocumentRef);
    [_fpages removeAllObjects]; [_fattributes removeAllObjects];
    for (size_t i = 0; i < CGPDFDocumentGetNumberOfPages(_fdocumentRef); i++) [_fpages addObject:@(i)];
    if (!info) return;
    for (NSString *key in @[PDFDocumentTitleAttribute, PDFDocumentAuthorAttribute, PDFDocumentSubjectAttribute, PDFDocumentCreatorAttribute, PDFDocumentProducerAttribute]) {
        NSString *value = PDFStringValue(info, key.UTF8String);
        if (value) _fattributes[key] = value;
    }
    for (NSString *key in @[PDFDocumentCreationDateAttribute, PDFDocumentModificationDateAttribute]) {
        CGPDFStringRef string = NULL;
        NSDate *date = CGPDFDictionaryGetString(info, key.UTF8String, &string) ? [(NSDate *)CGPDFStringCopyDate(string) autorelease] : nil;
        if (date) _fattributes[key] = date;
    }
    NSString *words = PDFStringValue(info, "Keywords");
    if (words) {
        NSMutableArray *list = [NSMutableArray array];
        for (NSString *word in [words componentsSeparatedByString:@","]) [list addObject:[word stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]]];
        _fattributes[PDFDocumentKeywordsAttribute] = list;
    }
}
- (NSURL *)documentURL { return _furl; }
- (CGPDFDocumentRef)documentRef { return _fdocumentRef; }
- (NSDictionary *)documentAttributes { return [[_fattributes copy] autorelease]; }
- (void)setDocumentAttributes:(NSDictionary *)attributes { [_fattributes setDictionary:attributes ?: @{}]; _fattributesChanged = YES; [self _markDirty]; }
- (NSInteger)majorVersion { return _fmajor; }
- (NSInteger)minorVersion { return _fminor; }
- (BOOL)isEncrypted { return _fdocumentRef && CGPDFDocumentIsEncrypted(_fdocumentRef); }
- (BOOL)isLocked { return _fdocumentRef && !CGPDFDocumentIsUnlocked(_fdocumentRef); }
- (BOOL)unlockWithPassword:(NSString *)password
{
    if (!_fdocumentRef) return NO;
    BOOL locked = self.isLocked;
    if (!CGPDFDocumentUnlockWithPassword(_fdocumentRef, password.UTF8String ?: "")) return NO;
    /* Kept to protect the document the same way when it's saved. Everything allowed is what an owner gets. */
    if ((CGPDFDocumentGetAccessPermissions(_fdocumentRef) & 0xff) == 0xff) { [_fownerPassword release]; _fownerPassword = [password copy]; }
    else { [_fuserPassword release]; _fuserPassword = [password copy]; _fuserPermissions = CGPDFDocumentGetAccessPermissions(_fdocumentRef); }
    if (locked) { [self _loadContents]; [[NSNotificationCenter defaultCenter] postNotificationName:PDFDocumentDidUnlockNotification object:self]; }
    return YES;
}
- (BOOL)allowsPrinting { return !_fdocumentRef || CGPDFDocumentAllowsPrinting(_fdocumentRef); }
- (BOOL)allowsCopying { return !_fdocumentRef || CGPDFDocumentAllowsCopying(_fdocumentRef); }
- (BOOL)allowsDocumentChanges { return !_fdocumentRef || (CGPDFDocumentGetAccessPermissions(_fdocumentRef) & kCGPDFAllowsDocumentChanges); }
- (BOOL)allowsDocumentAssembly { return !_fdocumentRef || (CGPDFDocumentGetAccessPermissions(_fdocumentRef) & kCGPDFAllowsDocumentAssembly); }
- (BOOL)allowsContentAccessibility { return !_fdocumentRef || (CGPDFDocumentGetAccessPermissions(_fdocumentRef) & kCGPDFAllowsContentAccessibility); }
- (BOOL)allowsCommenting { return !_fdocumentRef || (CGPDFDocumentGetAccessPermissions(_fdocumentRef) & kCGPDFAllowsCommenting); }
- (BOOL)allowsFormFieldEntry { return !_fdocumentRef || (CGPDFDocumentGetAccessPermissions(_fdocumentRef) & kCGPDFAllowsFormFieldEntry); }
- (PDFAccessPermissions)accessPermissions { return _fdocumentRef ? (PDFAccessPermissions)CGPDFDocumentGetAccessPermissions(_fdocumentRef) : (PDFAllowsLowQualityPrinting | PDFAllowsHighQualityPrinting | PDFAllowsDocumentChanges | PDFAllowsDocumentAssembly | PDFAllowsContentCopying | PDFAllowsContentAccessibility | PDFAllowsCommenting | PDFAllowsFormFieldEntry); }
- (PDFDocumentPermissions)permissionsStatus { return self.isLocked ? kPDFDocumentPermissionsNone : (self.isEncrypted && !_fownerPassword ? kPDFDocumentPermissionsUser : kPDFDocumentPermissionsOwner); }
- (NSString *)string
{
    NSMutableArray *strings = [NSMutableArray array];
    for (PDFPage *page in [self _allPages]) if (page.string) [strings addObject:page.string];
    return [strings componentsJoinedByString:@"\n"];
}
- (id<PDFDocumentDelegate>)delegate { return _fdelegate; }
- (void)setDelegate:(id<PDFDocumentDelegate>)delegate { _fdelegate = delegate; }
- (PDFOutline *)outlineRoot
{
    if (!_foutlineLoaded && _fdocumentRef && !self.isLocked) {
        _foutlineLoaded = YES;
        CGPDFDictionaryRef catalog = CGPDFDocumentGetCatalog(_fdocumentRef), source = NULL, first = NULL;
        if (catalog && CGPDFDictionaryGetDictionary(catalog, "Outlines", &source) && CGPDFDictionaryGetDictionary(source, "First", &first)) {
            _foutline = [PDFOutline new];
            _foutline->_froot = YES; _foutline->_fdocument = self;
            NSUInteger left = 100000;  /* a loop of items ends somewhere */
            PDFReadOutline(_foutline, source, self, &left, 0);
        }
    }
    return _foutline;
}
- (void)setOutlineRoot:(PDFOutline *)outline
{
    if (_foutline != outline) { [_foutline release]; _foutline = [outline retain]; }
    _foutlineLoaded = _foutlineChanged = YES;
    [_foutline _setDocument:self parent:nil root:YES]; [self _markDirty];
}
- (NSUInteger)pageCount { return _fpages.count; }
- (PDFPage *)pageAtIndex:(NSUInteger)index
{
    if (index >= _fpages.count) return nil;
    PDFPage *page = _fpages[index];
    if ([page isKindOfClass:[NSNumber class]]) {
        CGPDFPageRef source = CGPDFDocumentGetPage(_fdocumentRef, [(NSNumber *)page unsignedIntegerValue] + 1);
        page = [[[self pageClass] alloc] _initWithDocument:self pageRef:source];
        if (!page) return nil;
        _fpages[index] = page; [page release];
    }
    return page;
}
- (NSArray *)_allPages
{
    for (NSUInteger i = 0; i < _fpages.count; i++) [self pageAtIndex:i];
    return [[_fpages copy] autorelease];
}
- (PDFPage *)_pageForDictionary:(CGPDFDictionaryRef)dictionary
{
    for (NSUInteger i = 0; i < _fpages.count; i++) {
        PDFPage *page = _fpages[i];
        CGPDFPageRef source = [page isKindOfClass:[NSNumber class]] ? CGPDFDocumentGetPage(_fdocumentRef, [(NSNumber *)page unsignedIntegerValue] + 1) : page->_fpageRef;
        if (source && CGPDFPageGetDictionary(source) == dictionary) return [self pageAtIndex:i];
    }
    return nil;
}
- (NSUInteger)indexForPage:(PDFPage *)page { return [_fpages indexOfObjectIdenticalTo:page]; }
- (void)insertPage:(PDFPage *)page atIndex:(NSUInteger)index
{
    if (!page || index > _fpages.count) [NSException raise:NSRangeException format:@"PDF page index out of range"];
    /* a page of another document's is this one's from now on */
    page->_fdocument = self; [_fpages insertObject:page atIndex:index];
    _fpagesChanged = YES; [self _markDirty];
}
- (void)removePageAtIndex:(NSUInteger)index
{
    if (index >= _fpages.count) return;
    PDFPage *page = _fpages[index];
    if ([page isKindOfClass:[PDFPage class]] && page->_fdocument == self) page->_fdocument = nil;
    [_fpages removeObjectAtIndex:index];
    _fpagesChanged = YES; [self _markDirty];
}
- (void)exchangePageAtIndex:(NSUInteger)a withPageAtIndex:(NSUInteger)b
{
    if (a >= _fpages.count || b >= _fpages.count) [NSException raise:NSRangeException format:@"PDF page index out of range"];
    if (a != b) { [_fpages exchangeObjectAtIndex:a withObjectAtIndex:b]; _fpagesChanged = YES; [self _markDirty]; }
}
- (Class)_classForAnnotationType:(NSString *)type
{
    Class class = type && [_fdelegate respondsToSelector:@selector(classForAnnotationType:)] ? [_fdelegate classForAnnotationType:type] : Nil;
    return [class isSubclassOfClass:[PDFAnnotation class]] ? class : [PDFAnnotation class];
}
- (Class)pageClass { return [_fdelegate respondsToSelector:@selector(classForPage)] ? [_fdelegate classForPage] : [PDFPage class]; }
- (NSArray *)findString:(NSString *)query withOptions:(NSStringCompareOptions)options
{
    if (!query.length) return @[];
    NSMutableArray *results = [NSMutableArray array];
    BOOL backwards = (options & NSBackwardsSearch) != 0;
    NSStringCompareOptions compareOptions = options & ~NSBackwardsSearch;
    for (PDFPage *page in (backwards ? [[[self _allPages] reverseObjectEnumerator] allObjects] : [self _allPages])) {
        NSString *text = page.string; NSRange search = NSMakeRange(0, text.length);
        while (search.length) {
            NSRange match = [text rangeOfString:query options:compareOptions range:search];
            if (match.location == NSNotFound) break;
            PDFSelection *selection = [page selectionForRange:match]; if (selection) [results addObject:selection];
            if (backwards) { if (!match.location) break; search.length = match.location; }
            else { NSUInteger end = NSMaxRange(match); if (end >= text.length) break; search = NSMakeRange(end, text.length - end); }
        }
    }
    return results;
}
- (void)beginFindString:(NSString *)query withOptions:(NSStringCompareOptions)options { [self beginFindStrings:query ? @[query] : @[] withOptions:options]; }
- (void)beginFindStrings:(NSArray *)queries withOptions:(NSStringCompareOptions)options
{
    _ffinding = YES; _fcancelFind = NO;
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:PDFDocumentDidBeginFindNotification object:self];
        for (PDFPage *page in [self _allPages]) {
            if (_fcancelFind) break;
            NSUInteger index = [self indexForPage:page];
            NSDictionary *info = @{ PDFDocumentPageIndexKey: @(index) };
            [[NSNotificationCenter defaultCenter] postNotificationName:PDFDocumentDidBeginPageFindNotification object:self userInfo:info];
            for (NSString *query in queries) for (PDFSelection *selection in [self findString:query withOptions:options]) {
                if (_fcancelFind) break;
                if ([selection.pages containsObject:page]) {
                    NSDictionary *match = @{ PDFDocumentFoundSelectionKey: selection };
                    [[NSNotificationCenter defaultCenter] postNotificationName:PDFDocumentDidFindMatchNotification object:self userInfo:match];
                    if ([_fdelegate respondsToSelector:@selector(didMatchString:)]) [_fdelegate didMatchString:selection];
                }
            }
            [[NSNotificationCenter defaultCenter] postNotificationName:PDFDocumentDidEndPageFindNotification object:self userInfo:info];
        }
        _ffinding = NO;
        [[NSNotificationCenter defaultCenter] postNotificationName:PDFDocumentDidEndFindNotification object:self];
    });
}
- (PDFSelection *)findString:(NSString *)query fromSelection:(PDFSelection *)selection withOptions:(NSStringCompareOptions)options
{
    NSArray *matches = [self findString:query withOptions:options];
    if (!matches.count) return nil;
    if (!selection || !selection.pages.count) return (options & NSBackwardsSearch) ? [matches lastObject] : [matches firstObject];
    PDFPage *fromPage = [selection.pages lastObject]; NSUInteger fromIndex = [self indexForPage:fromPage]; NSRange fromRange = [selection rangeAtIndex:[selection numberOfTextRangesOnPage:fromPage] - 1 onPage:fromPage];
    for (PDFSelection *candidate in matches) {
        PDFPage *candidatePage = [candidate.pages firstObject]; NSUInteger index = [self indexForPage:candidatePage];
        NSRange range = [candidate rangeAtIndex:0 onPage:candidatePage];
        if (options & NSBackwardsSearch) { if (index < fromIndex || (index == fromIndex && NSMaxRange(range) <= fromRange.location)) return candidate; }
        else if (index > fromIndex || (index == fromIndex && range.location >= NSMaxRange(fromRange))) return candidate;
    }
    return nil;
}
- (BOOL)isFinding { return _ffinding; }
- (void)cancelFindString { _fcancelFind = YES; }
- (PDFSelection *)selectionForEntireDocument
{
    PDFSelection *selection = [[[PDFSelection alloc] initWithDocument:self] autorelease];
    for (PDFPage *page in [self _allPages]) if (page.numberOfCharacters) [selection _addPage:page range:NSMakeRange(0, page.numberOfCharacters)];
    return selection;
}
- (PDFSelection *)selectionFromPage:(PDFPage *)startPage atCharacterIndex:(NSUInteger)start toPage:(PDFPage *)endPage atCharacterIndex:(NSUInteger)end
{
    NSUInteger a = [self indexForPage:startPage], b = [self indexForPage:endPage];
    if (a == NSNotFound || b == NSNotFound) return nil;
    if (a > b || (a == b && start > end)) { NSUInteger t = a; a = b; b = t; t = start; start = end; end = t; }
    PDFSelection *selection = [[[PDFSelection alloc] initWithDocument:self] autorelease];
    for (NSUInteger i = a; i <= b; i++) {
        PDFPage *page = [self pageAtIndex:i]; NSUInteger length = page.numberOfCharacters;
        NSUInteger first = i == a ? MIN(start, length) : 0, last = i == b ? MIN(end + 1, length) : length;
        if (last > first) [selection _addPage:page range:NSMakeRange(first, last - first)];
    }
    return selection;
}
- (PDFSelection *)selectionFromPage:(PDFPage *)startPage atPoint:(PDFPoint)startPoint toPage:(PDFPage *)endPage atPoint:(PDFPoint)endPoint
{
    NSInteger a = [startPage characterIndexAtPoint:startPoint], b = [endPage characterIndexAtPoint:endPoint];
    if (a == NSNotFound || b == NSNotFound) return nil;
    return [self selectionFromPage:startPage atCharacterIndex:(NSUInteger)a toPage:endPage atCharacterIndex:(NSUInteger)b];
}
- (PDFSelection *)selectionFromPage:(PDFPage *)startPage atPoint:(PDFPoint)startPoint toPage:(PDFPage *)endPage atPoint:(PDFPoint)endPoint withGranularity:(PDFSelectionGranularity)granularity
{
    PDFSelection *selection = [self selectionFromPage:startPage atPoint:startPoint toPage:endPage atPoint:endPoint];
    if (granularity == PDFSelectionGranularityWord && selection) {
        PDFSelection *first = [startPage selectionForWordAtPoint:startPoint], *last = [endPage selectionForWordAtPoint:endPoint];
        if (first && last && startPage == endPage) { selection = [[[PDFSelection alloc] initWithDocument:self] autorelease]; [selection addSelection:first]; [selection addSelection:last]; }
    }
    return selection;
}
- (NSData *)dataRepresentation { return [self dataRepresentationWithOptions:@{}]; }
- (NSData *)dataRepresentationWithOptions:(NSDictionary *)options
{
    if (self.isLocked) return [[_fdata copy] autorelease];
    if (!_fdirty && _fdata && !options.count) return [[_fdata copy] autorelease];
    return PDFWritePages([self _allPages], self, options);
}
- (BOOL)writeToFile:(NSString *)path { return [self writeToFile:path withOptions:nil]; }
- (BOOL)writeToFile:(NSString *)path withOptions:(NSDictionary *)options { return [self writeToURL:[NSURL fileURLWithPath:path] withOptions:options]; }
- (BOOL)writeToURL:(NSURL *)url { return [self writeToURL:url withOptions:nil]; }
- (BOOL)writeToURL:(NSURL *)url withOptions:(NSDictionary *)options
{
    [[NSNotificationCenter defaultCenter] postNotificationName:PDFDocumentDidBeginWriteNotification object:self];
    NSData *data = [self dataRepresentationWithOptions:options];
    BOOL result = data && [data writeToURL:url atomically:YES];
    [[NSNotificationCenter defaultCenter] postNotificationName:PDFDocumentDidEndWriteNotification object:self];
    if (result) { [_furl release]; _furl = [url copy]; }
    return result;
}
- (NSPrintOperation *)printOperationForPrintInfo:(NSPrintInfo *)printInfo scalingMode:(PDFPrintScalingMode)scaleMode autoRotate:(BOOL)doRotate
{
    if (!_fpages.count) return nil;
    PDFView *view = [[PDFView alloc] initWithFrame:NSMakeRect(0, 0, 612, 792)];
    view.document = self;
    NSPrintOperation *operation = [NSPrintOperation printOperationWithView:view printInfo:printInfo ?: [NSPrintInfo sharedPrintInfo]];
    [view release];
    (void)scaleMode; (void)doRotate;
    return operation;
}
- (PDFSelection *)outlineItemForSelection:(PDFSelection *)selection
{
    if (!selection.pages.count) return nil;
    PDFPage *page = [selection.pages firstObject]; NSUInteger index = [self indexForPage:page];
    PDFOutline *root = self.outlineRoot;
    NSMutableArray *stack = [NSMutableArray arrayWithArray:root ? root->_fchildren : @[]];
    while (stack.count) {
        PDFOutline *item = [stack firstObject]; [stack removeObjectAtIndex:0];
        if (item.destination.page == page) return selection;
        [stack addObjectsFromArray:item->_fchildren];
    }
    (void)index;
    return nil;
}
- (void)_markDirty { _fdirty = YES; }
- (id)copyWithZone:(NSZone *)zone
{
    NSData *data = self.dataRepresentation;
    if (!data) return nil;
    return [[[self class] allocWithZone:zone] initWithData:data];
}
- (void)dealloc
{
    for (PDFPage *page in _fpages) if ([page isKindOfClass:[PDFPage class]] && page->_fdocument == self) page->_fdocument = nil;
    [_foutline _setDocument:nil parent:nil root:YES];
    [_fuserPassword release]; [_fownerPassword release];
    CGPDFDocumentRelease(_fdocumentRef);
    [_fdata release]; [_furl release]; [_fpages release]; [_fattributes release]; [_foutline release];
    [super dealloc];
}
@end
