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

NSString * const PDFDocumentChangedPrivately = @"FinchPDFDocumentChanged";
NSString * const PDFDocumentDidUnlockNotification = @"PDFDocumentDidUnlock";
NSString * const PDFDocumentDidBeginFindNotification = @"PDFDidBeginDocumentFind";
NSString * const PDFDocumentDidEndFindNotification = @"PDFDidEndDocumentFind";
NSString * const PDFDocumentDidBeginPageFindNotification = @"PDFDidBeginPageFind";
NSString * const PDFDocumentDidEndPageFindNotification = @"PDFDidEndPageFind";
NSString * const PDFDocumentDidFindMatchNotification = @"PDFDidFindMatch";
NSString * const PDFDocumentDidBeginWriteNotification = @"PDFDidBeginDocumentWrite";
NSString * const PDFDocumentDidEndWriteNotification = @"PDFDidEndDocumentWrite";
NSString * const PDFDocumentDidBeginPageWriteNotification = @"PDFDidBeginPageWrite";
NSString * const PDFDocumentDidEndPageWriteNotification = @"PDFDidEndPageWrite";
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
    if ((self = [self init])) { _fdocument = document; [self _setPageRef:pageRef]; }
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
- (PDFPageText *)_pageText
{
    if (!_fpageText) _fpageText = [[PDFPageText alloc] initWithPage:_fpageRef];
    return _fpageText;
}
- (NSString *)string { return [self _pageText].string.length ? [self _pageText].string : nil; }      /* none is nil, as on macOS */
- (NSAttributedString *)attributedString { return self.string ? [[self _pageText] attributedStringForRange:NSMakeRange(0, self.string.length)] : nil; }
- (NSUInteger)numberOfCharacters { return self.string.length; }
- (PDFRect)characterBoundsAtIndex:(NSInteger)index
{
    return index < 0 ? CGRectZero : [[self _pageText] inkAtIndex:(NSUInteger)index];
}
- (NSInteger)characterIndexAtPoint:(PDFPoint)point { return (NSInteger)[[self _pageText] indexAtPoint:point]; }
- (PDFSelection *)_selectionWithRange:(NSRange)range { return [[[PDFSelection alloc] _initWithDocument:_fdocument page:self range:range] autorelease]; }
- (PDFSelection *)selectionForRange:(NSRange)range
{
    NSUInteger length = self.numberOfCharacters;
    if (range.location >= length || !range.length) return nil;
    range.length = MIN(range.length, length - range.location);
    return [self _selectionWithRange:range];
}
/* These give an empty selection where there is no text. */
- (PDFSelection *)selectionForWordAtPoint:(PDFPoint)point { return [self _selectionWithRange:[[self _pageText] wordAtPoint:point]]; }
- (PDFSelection *)selectionForLineAtPoint:(PDFPoint)point { return [self _selectionWithRange:[[self _pageText] lineAtPoint:point]]; }
- (PDFSelection *)selectionFromPoint:(PDFPoint)startPoint toPoint:(PDFPoint)endPoint
{
    NSUInteger a = [[self _pageText] caretAtPoint:startPoint], b = [[self _pageText] caretAtPoint:endPoint];
    return [self _selectionWithRange:NSMakeRange(MIN(a, b), MAX(a, b) - MIN(a, b))];
}
- (PDFSelection *)selectionForRect:(PDFRect)rect
{
    PDFSelection *selection = [self _selectionWithRange:NSMakeRange(0, 0)];
    for (NSValue *range in [[self _pageText] rangesInRect:rect]) [selection _addPage:self range:range.rangeValue];
    return selection;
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
    [_fannotations release]; [_fpageText release];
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
/* Ranges are kept in the document's order, and those that touch are one. */
- (void)_addPage:(PDFPage *)page range:(NSRange)range
{
    if (!page || !range.length) return;
    for (NSUInteger i = _franges.count; i-- > 0;) {
        PDFSelectionRange *other = _franges[i];
        if (other->page != page || range.location > NSMaxRange(other->range) || other->range.location > NSMaxRange(range)) continue;
        range = NSUnionRange(range, other->range); [_franges removeObjectAtIndex:i];
    }
    NSUInteger index = [_fdocument indexForPage:page], at = _franges.count;
    while (at) {
        PDFSelectionRange *other = _franges[at - 1]; NSUInteger where = other->page == page ? index : [_fdocument indexForPage:other->page];
        if (where < index || (where == index && other->range.location < range.location)) break;
        at--;
    }
    PDFSelectionRange *entry = [PDFSelectionRange new]; entry->page = [page retain]; entry->range = range; [_franges insertObject:entry atIndex:at]; [entry release];
}
- (NSArray *)pages
{
    NSMutableArray *pages = [NSMutableArray array];
    for (PDFSelectionRange *entry in _franges) if ([pages lastObject] != entry->page) [pages addObject:entry->page];
    return pages;
}
- (NSColor *)color { return _fcolor; }
- (void)setColor:(NSColor *)color { if (_fcolor != color) { [_fcolor release]; _fcolor = [color copy]; } }
/* Each page's text, less the line break at its end, on lines of its own. */
- (NSAttributedString *)attributedString
{
    if (!_franges.count) return nil;
    NSMutableAttributedString *whole = [[NSMutableAttributedString new] autorelease];
    for (PDFPage *page in self.pages) {
        NSMutableAttributedString *text = [[NSMutableAttributedString new] autorelease];
        for (PDFSelectionRange *entry in _franges) if (entry->page == page) [text appendAttributedString:[[page _pageText] attributedStringForRange:entry->range]];
        if ([text.string hasSuffix:@"\n"]) [text deleteCharactersInRange:NSMakeRange(text.length - 1, 1)];
        if (whole.length) [whole appendAttributedString:[[[NSAttributedString alloc] initWithString:@"\n"] autorelease]];
        [whole appendAttributedString:text];
    }
    return whole;
}
- (NSString *)string { return self.attributedString.string; }
/* CGRectNull if it has nothing there. */
- (PDFRect)boundsForPage:(PDFPage *)page
{
    CGRect bounds = CGRectNull;
    for (PDFSelectionRange *entry in _franges) if (entry->page == page) for (NSValue *rect in [[page _pageText] rectsForRange:entry->range]) bounds = CGRectUnion(bounds, rect.rectValue);
    return bounds;
}
- (NSUInteger)numberOfTextRangesOnPage:(PDFPage *)page { NSUInteger n = 0; for (PDFSelectionRange *entry in _franges) if (entry->page == page) n++; return n; }
- (NSRange)rangeAtIndex:(NSUInteger)index onPage:(PDFPage *)page
{
    for (PDFSelectionRange *entry in _franges) if (entry->page == page) { if (!index--) return entry->range; }
    return NSMakeRange(NSNotFound, 0);
}
- (NSArray *)selectionsByLine
{
    NSMutableArray *result = [NSMutableArray array];
    for (PDFSelectionRange *entry in _franges)
        for (NSUInteger start = entry->range.location, end = NSMaxRange(entry->range); start < end;) {
            NSUInteger next = MIN(end, MAX(start + 1, NSMaxRange([[entry->page _pageText] lineAtIndex:start])));
            [result addObject:[[[PDFSelection alloc] _initWithDocument:_fdocument page:entry->page range:NSMakeRange(start, next - start)] autorelease]];
            start = next;
        }
    return result;
}
- (void)addSelection:(PDFSelection *)selection { for (PDFSelectionRange *entry in selection->_franges) [self _addPage:entry->page range:entry->range]; }
- (void)addSelections:(NSArray *)selections { for (PDFSelection *selection in selections) [self addSelection:selection]; }
/* On into the next pages, or back. */
- (void)extendSelectionAtEnd:(NSInteger)succeed
{
    PDFSelectionRange *last = [_franges lastObject];
    if (!last) return;
    if (succeed <= 0) { last->range.length -= MIN((NSUInteger)-succeed, last->range.length); if (!last->range.length) [_franges removeLastObject]; return; }
    NSUInteger left = (NSUInteger)succeed, index = [_fdocument indexForPage:last->page], end = NSMaxRange(last->range);
    for (PDFPage *page = last->page; page && left; page = index != NSNotFound && index + 1 < _fdocument.pageCount ? [_fdocument pageAtIndex:++index] : nil, end = 0) {
        NSUInteger some = MIN(left, page.numberOfCharacters - end);
        [self _addPage:page range:NSMakeRange(end, some)]; left -= some;
    }
}
- (void)extendSelectionAtStart:(NSInteger)precede
{
    PDFSelectionRange *first = [_franges firstObject];
    if (!first) return;
    if (precede <= 0) { NSUInteger less = MIN((NSUInteger)-precede, first->range.length); first->range.location += less; first->range.length -= less; if (!first->range.length) [_franges removeObjectAtIndex:0]; return; }
    NSUInteger left = (NSUInteger)precede, index = [_fdocument indexForPage:first->page], start = first->range.location;
    for (PDFPage *page = first->page; page && left; page = index != NSNotFound && index ? [_fdocument pageAtIndex:--index] : nil, start = page.numberOfCharacters) {
        NSUInteger some = MIN(left, start);
        [self _addPage:page range:NSMakeRange(start - some, some)]; left -= some;
    }
}
- (void)extendSelectionForLineBoundaries
{
    for (PDFSelectionRange *entry in [[_franges copy] autorelease]) {
        PDFPageText *text = [entry->page _pageText];
        [self _addPage:entry->page range:NSUnionRange([text lineAtIndex:entry->range.location], [text lineAtIndex:NSMaxRange(entry->range) - 1])];
    }
}
- (void)drawForPage:(PDFPage *)page active:(BOOL)active { [self drawForPage:page withBox:kPDFDisplayBoxCropBox active:active]; }
/* Over the page as drawWithBox: draws it, so that the text shows through. */
- (void)drawForPage:(PDFPage *)page withBox:(PDFDisplayBox)box active:(BOOL)active
{
    CGContextRef context = [[NSGraphicsContext currentContext] CGContext];
    if (!context) return;
    CGContextSaveGState(context);
    [page transformContext:context forBox:box];
    CGContextSetBlendMode(context, kCGBlendModeMultiply);
    CGContextSetFillColorWithColor(context, (_fcolor ? _fcolor : active ? [NSColor selectedTextBackgroundColor] : [NSColor unemphasizedSelectedTextBackgroundColor]).CGColor);
    for (PDFSelectionRange *entry in _franges) if (entry->page == page) for (NSValue *rect in [[page _pageText] rectsForRange:entry->range]) CGContextFillRect(context, rect.rectValue);
    CGContextRestoreGState(context);
}
- (id)copyWithZone:(NSZone *)zone
{
    PDFSelection *copy = [[[self class] allocWithZone:zone] initWithDocument:_fdocument];
    [copy addSelection:self]; copy->_fcolor = [_fcolor copy]; return copy;
}
- (void)dealloc { [_fdocument release]; [_franges release]; [_fcolor release]; [super dealloc]; }
@end

/* One of the document's pages on each sheet. */
PDF_PRIVATE @interface PDFPrintView : NSView {
    PDFDocument *_fdocument; PDFPrintScalingMode _fscaling; BOOL _frotates; NSSize _fpaper; NSRect _froom;
}
- (instancetype)initWithDocument:(PDFDocument *)document info:(NSPrintInfo *)info scaling:(PDFPrintScalingMode)scaling rotate:(BOOL)rotates;
@end
@implementation PDFPrintView
- (instancetype)initWithDocument:(PDFDocument *)document info:(NSPrintInfo *)info scaling:(PDFPrintScalingMode)scaling rotate:(BOOL)rotates
{
    NSSize paper = info.paperSize;
    if (paper.width <= 0 || paper.height <= 0) paper = NSMakeSize(612, 792);
    if (!(self = [super initWithFrame:NSMakeRect(0, 0, paper.width, paper.height * MAX(1, document.pageCount))])) return nil;
    _fdocument = [document retain]; _fscaling = scaling; _frotates = rotates; _fpaper = paper; _froom = info.imageablePageBounds;
    if (NSIsEmptyRect(_froom)) _froom = NSMakeRect(0, 0, paper.width, paper.height);
    return self;
}
- (BOOL)knowsPageRange:(NSRangePointer)range { *range = NSMakeRange(1, _fdocument.pageCount); return YES; }
- (NSRect)rectForPage:(NSInteger)page { return NSMakeRect(0, _fpaper.height * ((NSInteger)_fdocument.pageCount - page), _fpaper.width, _fpaper.height); }
- (void)drawRect:(NSRect)dirty
{
    CGContextRef context = [NSGraphicsContext currentContext].CGContext;
    for (NSUInteger i = 0; i < _fdocument.pageCount; i++) {
        NSRect sheet = [self rectForPage:(NSInteger)i + 1];
        if (!NSIntersectsRect(NSInsetRect(sheet, 0, 1), dirty)) continue;
        PDFPage *page = [_fdocument pageAtIndex:i]; CGSize size = [page boundsForBox:kPDFDisplayBoxCropBox].size;
        if (page.rotation % 180) size = CGSizeMake(size.height, size.width);
        BOOL turn = _frotates && (size.width > size.height) != (_fpaper.width > _fpaper.height) && size.width != size.height;
        CGFloat width = turn ? size.height : size.width, height = turn ? size.width : size.height, scale = 1;
        if (_fscaling != kPDFPrintPageScaleNone && width > 0 && height > 0) scale = MIN(NSWidth(_froom) / width, NSHeight(_froom) / height);
        if (_fscaling == kPDFPrintPageScaleDownToFit) scale = MIN(1, scale);
        CGContextSaveGState(context);
        CGContextClipToRect(context, sheet);
        CGContextTranslateCTM(context, sheet.origin.x + (_fscaling ? NSMidX(_froom) : _fpaper.width / 2), sheet.origin.y + (_fscaling ? NSMidY(_froom) : _fpaper.height / 2));
        if (turn) CGContextRotateCTM(context, M_PI_2);
        CGContextScaleCTM(context, scale, scale);
        CGContextTranslateCTM(context, -size.width / 2, -size.height / 2);
        [page drawWithBox:kPDFDisplayBoxCropBox toContext:context];
        CGContextRestoreGState(context);
    }
}
- (void)dealloc { [_fdocument release]; [super dealloc]; }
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
- (NSArray *)_find:(NSString *)query options:(NSStringCompareOptions)options page:(PDFPage *)page
{
    NSMutableArray *results = [NSMutableArray array];
    BOOL backwards = (options & NSBackwardsSearch) != 0;
    NSString *text = page.string;
    NSRange search = NSMakeRange(0, text.length);
    while (query.length && search.length) {
        NSRange match = [text rangeOfString:query options:options range:search];
        if (match.location == NSNotFound || !match.length) break;
        PDFSelection *selection = [page selectionForRange:match]; if (selection) [results addObject:selection];
        if (backwards) search.length = match.location;
        else search = NSMakeRange(NSMaxRange(match), text.length - NSMaxRange(match));
    }
    return results;
}
- (NSArray *)findString:(NSString *)query withOptions:(NSStringCompareOptions)options
{
    NSMutableArray *results = [NSMutableArray array];
    NSArray *pages = [self _allPages];
    for (PDFPage *page in options & NSBackwardsSearch ? [[pages reverseObjectEnumerator] allObjects] : pages) @autoreleasepool { [results addObjectsFromArray:[self _find:query options:options page:page]]; }
    return results;
}
- (void)beginFindString:(NSString *)query withOptions:(NSStringCompareOptions)options { [self beginFindStrings:query ? @[query] : @[] withOptions:options]; }
- (void)beginFindStrings:(NSArray *)queries withOptions:(NSStringCompareOptions)options
{
    _ffinding = YES; _fcancelFind = NO;
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:PDFDocumentDidBeginFindNotification object:self];
        if ([_fdelegate respondsToSelector:@selector(documentDidBeginDocumentFind:)]) [_fdelegate documentDidBeginDocumentFind:[NSNotification notificationWithName:PDFDocumentDidBeginFindNotification object:self]];
        [self _findNext:queries options:options index:0];
    });
}
/* A page at a time, so that the program goes on in between. */
- (void)_findNext:(NSArray *)queries options:(NSStringCompareOptions)options index:(NSUInteger)index
{
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    if (_fcancelFind || index >= self.pageCount) {
        _ffinding = NO;
        [center postNotificationName:PDFDocumentDidEndFindNotification object:self];
        if ([_fdelegate respondsToSelector:@selector(documentDidEndDocumentFind:)]) [_fdelegate documentDidEndDocumentFind:[NSNotification notificationWithName:PDFDocumentDidEndFindNotification object:self]];
        return;
    }
    NSDictionary *info = @{ PDFDocumentPageIndexKey: @(index) };
    [center postNotificationName:PDFDocumentDidBeginPageFindNotification object:self userInfo:info];
    for (NSString *query in queries) for (PDFSelection *selection in [self _find:query options:options page:[self pageAtIndex:index]]) {
        if (_fcancelFind) break;
        NSNotification *note = [NSNotification notificationWithName:PDFDocumentDidFindMatchNotification object:self userInfo:@{ PDFDocumentFoundSelectionKey: selection }];
        [center postNotification:note];
        if ([_fdelegate respondsToSelector:@selector(didMatchString:)]) [_fdelegate didMatchString:selection];
        if ([_fdelegate respondsToSelector:@selector(documentDidFindMatch:)]) [_fdelegate documentDidFindMatch:note];
    }
    [center postNotificationName:PDFDocumentDidEndPageFindNotification object:self userInfo:info];
    dispatch_async(dispatch_get_main_queue(), ^{ [self _findNext:queries options:options index:index + 1]; });
}
- (PDFSelection *)findString:(NSString *)query fromSelection:(PDFSelection *)selection withOptions:(NSStringCompareOptions)options
{
    NSArray *matches = [self findString:query withOptions:options];
    if (!matches.count) return nil;
    if (!selection || !selection.pages.count) return [matches firstObject];
    PDFPage *fromPage = options & NSBackwardsSearch ? [selection.pages firstObject] : [selection.pages lastObject]; NSUInteger fromIndex = [self indexForPage:fromPage]; NSRange fromRange = [selection rangeAtIndex:options & NSBackwardsSearch ? 0 : [selection numberOfTextRangesOnPage:fromPage] - 1 onPage:fromPage];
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
/* From one place between characters to another, whichever is first. */
- (PDFSelection *)_selectionFromPage:(PDFPage *)startPage caret:(NSUInteger)start toPage:(PDFPage *)endPage caret:(NSUInteger)end
{
    NSUInteger a = startPage ? [self indexForPage:startPage] : NSNotFound, b = endPage ? [self indexForPage:endPage] : NSNotFound;
    if (a == NSNotFound || b == NSNotFound) return nil;
    if (a > b || (a == b && start > end)) { NSUInteger t = a; a = b; b = t; t = start; start = end; end = t; }
    PDFSelection *selection = [[[PDFSelection alloc] initWithDocument:self] autorelease];
    for (NSUInteger i = a; i <= b; i++) {
        PDFPage *page = [self pageAtIndex:i]; NSUInteger length = page.numberOfCharacters;
        NSUInteger first = i == a ? MIN(start, length) : 0, last = i == b ? MIN(end, length) : length;
        if (last > first) [selection _addPage:page range:NSMakeRange(first, last - first)];
    }
    return selection;
}
- (PDFSelection *)selectionFromPage:(PDFPage *)startPage atCharacterIndex:(NSUInteger)start toPage:(PDFPage *)endPage atCharacterIndex:(NSUInteger)end
{
    NSUInteger a = startPage ? [self indexForPage:startPage] : NSNotFound, b = endPage ? [self indexForPage:endPage] : NSNotFound;
    BOOL backwards = a > b || (a == b && start > end);
    return [self _selectionFromPage:startPage caret:start + (backwards ? 1 : 0) toPage:endPage caret:end + (backwards ? 0 : 1)];
}
- (PDFSelection *)selectionFromPage:(PDFPage *)startPage atPoint:(PDFPoint)startPoint toPage:(PDFPage *)endPage atPoint:(PDFPoint)endPoint
{
    return [self selectionFromPage:startPage atPoint:startPoint toPage:endPage atPoint:endPoint withGranularity:PDFSelectionGranularityCharacter];
}
/* By words or lines, both ends reach out to whole ones. */
- (PDFSelection *)selectionFromPage:(PDFPage *)startPage atPoint:(PDFPoint)startPoint toPage:(PDFPage *)endPage atPoint:(PDFPoint)endPoint withGranularity:(PDFSelectionGranularity)granularity
{
    PDFSelection *selection = [self _selectionFromPage:startPage caret:[[startPage _pageText] caretAtPoint:startPoint] toPage:endPage caret:[[endPage _pageText] caretAtPoint:endPoint]];
    if (granularity == PDFSelectionGranularityCharacter || !selection) return selection;
    for (int end = 0; end < 2; end++) {
        PDFPage *page = end ? endPage : startPage; PDFPageText *text = [page _pageText];
        NSUInteger index = [text indexNearestPoint:end ? endPoint : startPoint];
        [selection _addPage:page range:granularity == PDFSelectionGranularityWord ? [text wordAtIndex:index] : [text lineAtIndex:index]];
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
    NSPrintInfo *info = [[(printInfo ?: [NSPrintInfo sharedPrintInfo]) copy] autorelease];
    PDFPrintView *view = [[[PDFPrintView alloc] initWithDocument:self info:info scaling:scaleMode rotate:doRotate] autorelease];
    /* the view places pages on the whole sheet itself */
    info.topMargin = info.bottomMargin = info.leftMargin = info.rightMargin = 0;
    info.horizontalPagination = info.verticalPagination = NSPrintingPaginationModeClip;
    info.horizontallyCentered = info.verticallyCentered = NO;
    NSPrintOperation *operation = [NSPrintOperation printOperationWithView:view printInfo:info];
    NSString *title = _fattributes[PDFDocumentTitleAttribute] ?: _furl.lastPathComponent.stringByDeletingPathExtension;
    if (title.length) operation.jobTitle = title;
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
- (void)_markDirty { _fdirty = YES; [[NSNotificationCenter defaultCenter] postNotificationName:PDFDocumentChangedPrivately object:self]; }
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
