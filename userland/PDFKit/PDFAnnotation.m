/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Annotations and what they're made of: their values by PDF key, the properties over them, borders,
   form-field looks, actions and destinations. Drawing is in PDFAnnotationDrawing.m. */
#import "PDFKitInternal.h"
#include <stdatomic.h>
#import <objc/runtime.h>
#include <math.h>

PDFAnnotationKey const kPDFAnnotationKey_Action = @"/A";
PDFAnnotationKey const kPDFAnnotationKey_AdditionalActions = @"/AA";
PDFAnnotationKey const kPDFAnnotationKey_AppearanceDictionary = @"/AP";
PDFAnnotationKey const kPDFAnnotationKey_AppearanceState = @"/AS";
PDFAnnotationKey const kPDFAnnotationKey_Border = @"/Border";
PDFAnnotationKey const kPDFAnnotationKey_BorderStyle = @"/BS";
PDFAnnotationKey const kPDFAnnotationKey_Color = @"/C";
PDFAnnotationKey const kPDFAnnotationKey_Contents = @"/Contents";
PDFAnnotationKey const kPDFAnnotationKey_Date = @"/M";
PDFAnnotationKey const kPDFAnnotationKey_DefaultAppearance = @"/DA";
PDFAnnotationKey const kPDFAnnotationKey_Destination = @"/Dest";
PDFAnnotationKey const kPDFAnnotationKey_Flags = @"/F";
PDFAnnotationKey const kPDFAnnotationKey_HighlightingMode = @"/H";
PDFAnnotationKey const kPDFAnnotationKey_IconName = @"/Name";
PDFAnnotationKey const kPDFAnnotationKey_Inklist = @"/Inklist";
PDFAnnotationKey const kPDFAnnotationKey_InteriorColor = @"/IC";
PDFAnnotationKey const kPDFAnnotationKey_LineEndingStyles = @"/LE";
PDFAnnotationKey const kPDFAnnotationKey_LinePoints = @"/L";
PDFAnnotationKey const kPDFAnnotationKey_Name = @"/NM";
PDFAnnotationKey const kPDFAnnotationKey_Open = @"/Open";
PDFAnnotationKey const kPDFAnnotationKey_Page = @"/P";
PDFAnnotationKey const kPDFAnnotationKey_Parent = @"/Parent";
PDFAnnotationKey const kPDFAnnotationKey_Popup = @"/Popup";
PDFAnnotationKey const kPDFAnnotationKey_Quadding = @"/Q";
PDFAnnotationKey const kPDFAnnotationKey_QuadPoints = @"/QuadPoints";
PDFAnnotationKey const kPDFAnnotationKey_Rect = @"/Rect";
PDFAnnotationKey const kPDFAnnotationKey_Subtype = @"/Subtype";
PDFAnnotationKey const kPDFAnnotationKey_TextLabel = @"/T";
PDFAnnotationKey const kPDFAnnotationKey_WidgetAppearanceDictionary = @"/MK";
PDFAnnotationKey const kPDFAnnotationKey_WidgetDefaultValue = @"/DV";
PDFAnnotationKey const kPDFAnnotationKey_WidgetFieldFlags = @"/Ff";
PDFAnnotationKey const kPDFAnnotationKey_WidgetFieldType = @"/FT";
PDFAnnotationKey const kPDFAnnotationKey_WidgetMaxLen = @"/MaxLen";
PDFAnnotationKey const kPDFAnnotationKey_WidgetOptions = @"/Opt";
PDFAnnotationKey const kPDFAnnotationKey_WidgetTextLabelUI = @"/TU";
PDFAnnotationKey const kPDFAnnotationKey_WidgetValue = @"/V";
PDFAnnotationHighlightingMode const PDFAnnotationHighlightingModeInvert = @"/I";
PDFAnnotationHighlightingMode const PDFAnnotationHighlightingModeNone = @"/N";
PDFAnnotationHighlightingMode const PDFAnnotationHighlightingModeOutline = @"/O";
PDFAnnotationHighlightingMode const PDFAnnotationHighlightingModePush = @"/P";
PDFAnnotationKey const PDFAnnotationKeyAction = @"/A";
PDFAnnotationKey const PDFAnnotationKeyAdditionalActions = @"/AA";
PDFAnnotationKey const PDFAnnotationKeyAppearanceDictionary = @"/AP";
PDFAnnotationKey const PDFAnnotationKeyAppearanceState = @"/AS";
PDFAnnotationKey const PDFAnnotationKeyBorder = @"/Border";
PDFAnnotationKey const PDFAnnotationKeyBorderStyle = @"/BS";
PDFAnnotationKey const PDFAnnotationKeyColor = @"/C";
PDFAnnotationKey const PDFAnnotationKeyContents = @"/Contents";
PDFAnnotationKey const PDFAnnotationKeyDate = @"/M";
PDFAnnotationKey const PDFAnnotationKeyDefaultAppearance = @"/DA";
PDFAnnotationKey const PDFAnnotationKeyDestination = @"/Dest";
PDFAnnotationKey const PDFAnnotationKeyFlags = @"/F";
PDFAnnotationKey const PDFAnnotationKeyHighlightingMode = @"/H";
PDFAnnotationKey const PDFAnnotationKeyIconName = @"/Name";
PDFAnnotationKey const PDFAnnotationKeyInklist = @"/InkList";
PDFAnnotationKey const PDFAnnotationKeyInteriorColor = @"/IC";
PDFAnnotationKey const PDFAnnotationKeyLineEndingStyles = @"/LE";
PDFAnnotationKey const PDFAnnotationKeyLinePoints = @"/L";
PDFAnnotationKey const PDFAnnotationKeyName = @"/NM";
PDFAnnotationKey const PDFAnnotationKeyOpen = @"/Open";
PDFAnnotationKey const PDFAnnotationKeyPage = @"/P";
PDFAnnotationKey const PDFAnnotationKeyParent = @"/Parent";
PDFAnnotationKey const PDFAnnotationKeyPopup = @"/Popup";
PDFAnnotationKey const PDFAnnotationKeyQuadding = @"/Q";
PDFAnnotationKey const PDFAnnotationKeyQuadPoints = @"/QuadPoints";
PDFAnnotationKey const PDFAnnotationKeyRect = @"/Rect";
PDFAnnotationKey const PDFAnnotationKeySubtype = @"/Subtype";
PDFAnnotationKey const PDFAnnotationKeyTextLabel = @"/T";
PDFAnnotationKey const PDFAnnotationKeyWidgetAppearanceDictionary = @"/MK";
PDFAnnotationKey const PDFAnnotationKeyWidgetBackgroundColor = @"/BG";
PDFAnnotationKey const PDFAnnotationKeyWidgetBorderColor = @"/BC";
PDFAnnotationKey const PDFAnnotationKeyWidgetCaption = @"/CA";
PDFAnnotationKey const PDFAnnotationKeyWidgetDefaultValue = @"/DV";
PDFAnnotationKey const PDFAnnotationKeyWidgetDownCaption = @"/AC";
PDFAnnotationKey const PDFAnnotationKeyWidgetFieldFlags = @"/Ff";
PDFAnnotationKey const PDFAnnotationKeyWidgetFieldType = @"/FT";
PDFAnnotationKey const PDFAnnotationKeyWidgetMaxLen = @"/MaxLen";
PDFAnnotationKey const PDFAnnotationKeyWidgetOptions = @"/Opt";
PDFAnnotationKey const PDFAnnotationKeyWidgetRolloverCaption = @"/RC";
PDFAnnotationKey const PDFAnnotationKeyWidgetRotation = @"/R";
PDFAnnotationKey const PDFAnnotationKeyWidgetTextLabelUI = @"/TU";
PDFAnnotationKey const PDFAnnotationKeyWidgetValue = @"/V";
PDFAnnotationLineEndingStyle const PDFAnnotationLineEndingStyleCircle = @"/Circle";
PDFAnnotationLineEndingStyle const PDFAnnotationLineEndingStyleClosedArrow = @"/ClosedArrow";
PDFAnnotationLineEndingStyle const PDFAnnotationLineEndingStyleDiamond = @"/Diamond";
PDFAnnotationLineEndingStyle const PDFAnnotationLineEndingStyleNone = @"/None";
PDFAnnotationLineEndingStyle const PDFAnnotationLineEndingStyleOpenArrow = @"/OpenArrow";
PDFAnnotationLineEndingStyle const PDFAnnotationLineEndingStyleSquare = @"/Square";
PDFAnnotationSubtype const PDFAnnotationSubtypeCircle = @"/Circle";
PDFAnnotationSubtype const PDFAnnotationSubtypeFreeText = @"/FreeText";
PDFAnnotationSubtype const PDFAnnotationSubtypeHighlight = @"/Highlight";
PDFAnnotationSubtype const PDFAnnotationSubtypeInk = @"/Ink";
PDFAnnotationSubtype const PDFAnnotationSubtypeLine = @"/Line";
PDFAnnotationSubtype const PDFAnnotationSubtypeLink = @"/Link";
PDFAnnotationSubtype const PDFAnnotationSubtypePopup = @"/Popup";
PDFAnnotationSubtype const PDFAnnotationSubtypeSquare = @"/Square";
PDFAnnotationSubtype const PDFAnnotationSubtypeStamp = @"/Stamp";
PDFAnnotationSubtype const PDFAnnotationSubtypeStrikeOut = @"/StrikeOut";
PDFAnnotationSubtype const PDFAnnotationSubtypeText = @"/Text";
PDFAnnotationSubtype const PDFAnnotationSubtypeUnderline = @"/Underline";
PDFAnnotationSubtype const PDFAnnotationSubtypeWidget = @"/Widget";
PDFAnnotationTextIconType const PDFAnnotationTextIconTypeComment = @"/Comment";
PDFAnnotationTextIconType const PDFAnnotationTextIconTypeHelp = @"/Help";
PDFAnnotationTextIconType const PDFAnnotationTextIconTypeInsert = @"/Insert";
PDFAnnotationTextIconType const PDFAnnotationTextIconTypeKey = @"/Key";
PDFAnnotationTextIconType const PDFAnnotationTextIconTypeNewParagraph = @"/NewParagraph";
PDFAnnotationTextIconType const PDFAnnotationTextIconTypeNote = @"/Note";
PDFAnnotationTextIconType const PDFAnnotationTextIconTypeParagraph = @"/Paragraph";
PDFAnnotationWidgetSubtype const PDFAnnotationWidgetSubtypeButton = @"/Btn";
PDFAnnotationWidgetSubtype const PDFAnnotationWidgetSubtypeChoice = @"/Ch";
PDFAnnotationWidgetSubtype const PDFAnnotationWidgetSubtypeSignature = @"/Sig";
PDFAnnotationWidgetSubtype const PDFAnnotationWidgetSubtypeText = @"/Tx";
PDFAppearanceCharacteristicsKey const PDFAppearanceCharacteristicsKeyBackgroundColor = @"BG";
PDFAppearanceCharacteristicsKey const PDFAppearanceCharacteristicsKeyBorderColor = @"BC";
PDFAppearanceCharacteristicsKey const PDFAppearanceCharacteristicsKeyCaption = @"CA";
PDFAppearanceCharacteristicsKey const PDFAppearanceCharacteristicsKeyDownCaption = @"AC";
PDFAppearanceCharacteristicsKey const PDFAppearanceCharacteristicsKeyRolloverCaption = @"RC";
PDFAppearanceCharacteristicsKey const PDFAppearanceCharacteristicsKeyRotation = @"R";
PDFBorderKey const PDFBorderKeyDashPattern = @"D";
PDFBorderKey const PDFBorderKeyLineWidth = @"W";
PDFBorderKey const PDFBorderKeyStyle = @"S";
const CGFloat kPDFDestinationUnspecifiedValue = 3.40282347e+38F;

NSString *PDFSlashed(NSString *name) { return !name || [name hasPrefix:@"/"] ? name : [@"/" stringByAppendingString:name]; }
NSString *PDFUnslashed(NSString *name) { return [name hasPrefix:@"/"] ? [name substringFromIndex:1] : name; }

NSString *PDFNameValue(CGPDFDictionaryRef dictionary, const char *key)
{
    const char *name = NULL;
    return dictionary && CGPDFDictionaryGetName(dictionary, key, &name) && name ? [NSString stringWithUTF8String:name] : nil;
}

NSString *PDFStringValue(CGPDFDictionaryRef dictionary, const char *key)
{
    CGPDFStringRef string = NULL;
    if (dictionary && CGPDFDictionaryGetString(dictionary, key, &string)) return PDFStringFromPDFString(string);
    return PDFNameValue(dictionary, key);
}

#pragma mark - Actions

/* A description is the action's kind, then what its link's tool tip says. */
static NSString *PDFActionSummary(PDFAction *action)
{
    NSString *description = action.description;
    NSRange dash = [description rangeOfString:@" - "];
    return dash.location == NSNotFound ? nil : [description substringFromIndex:NSMaxRange(dash)];
}

@implementation PDFAction {
@public
    NSString *_factionType;
}
- (instancetype)_initWithType:(NSString *)type { if ((self = [super init])) _factionType = [type copy]; return self; }
- (NSString *)type { return _factionType; }
- (NSString *)description { return _factionType ? [NSString stringWithFormat:@"%@ Action", _factionType] : nil; }
- (id)copyWithZone:(NSZone *)zone { return [[[self class] allocWithZone:zone] _initWithType:_factionType]; }
- (void)dealloc { [_factionType release]; [super dealloc]; }
@end

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wnonnull"

@implementation PDFActionURL {
    NSURL *_furl;
}
- (instancetype)init { return [self initWithURL:nil]; }
- (instancetype)initWithURL:(NSURL *)url { if ((self = [super _initWithType:@"URI"])) _furl = [url copy]; return self; }
- (NSURL *)URL { return _furl; }
- (void)setURL:(NSURL *)url { if (_furl != url) { [_furl release]; _furl = [url copy]; } }
- (NSString *)description { return [NSString stringWithFormat:@"URL Action - %@", _furl.isFileURL ? _furl.lastPathComponent : _furl.absoluteString]; }
- (id)copyWithZone:(NSZone *)zone { return [[[self class] allocWithZone:zone] initWithURL:_furl]; }
- (void)dealloc { [_furl release]; [super dealloc]; }
@end

@implementation PDFActionGoTo {
    PDFDestination *_fdestination;
}
- (instancetype)init { return [self initWithDestination:nil]; }
- (instancetype)initWithDestination:(PDFDestination *)destination { if ((self = [super _initWithType:@"GoTo"])) _fdestination = [destination retain]; return self; }
- (PDFDestination *)destination { return _fdestination; }
- (void)setDestination:(PDFDestination *)destination { if (_fdestination != destination) { [_fdestination release]; _fdestination = [destination retain]; } }
- (NSString *)description { return [NSString stringWithFormat:@"GoTo Action - Go to page %@", _fdestination.page.label]; }
- (id)copyWithZone:(NSZone *)zone { return [[[self class] allocWithZone:zone] initWithDestination:_fdestination]; }
- (void)dealloc { [_fdestination release]; [super dealloc]; }
@end

@implementation PDFActionNamed {
    PDFActionNamedName _fname;
}
static NSString * const kNamedNames[] = { nil, @"NextPage", @"PrevPage", @"FirstPage", @"LastPage", @"GoBack", @"GoForward",
                                          @"GoToPage", @"Find", @"Print", @"ZoomIn", @"ZoomOut" };
+ (PDFActionNamedName)_nameFromPDFName:(NSString *)name
{
    for (NSInteger i = 1; i < 12; i++) if ([name isEqualToString:kNamedNames[i]]) return i;
    return kPDFActionNamedNone;
}
- (NSString *)_pdfName { return _fname > 0 && _fname < 12 ? kNamedNames[_fname] : nil; }
- (instancetype)init { return [self initWithName:kPDFActionNamedNone]; }
- (instancetype)initWithName:(PDFActionNamedName)name { if ((self = [super _initWithType:@"Named"])) _fname = name; return self; }
- (PDFActionNamedName)name { return _fname; }
- (void)setName:(PDFActionNamedName)name { _fname = name; }
- (NSString *)description
{
    static NSString * const says[] = { nil, @"Go to next page", @"Go to previous page", @"Go to first page", @"Go to last page",
                                       @"Go back", @"Go forward", nil, @"Find", @"Print", nil, nil };
    return [NSString stringWithFormat:@"Named Action - %@", _fname > 0 && _fname < 12 ? says[_fname] : nil];
}
- (id)copyWithZone:(NSZone *)zone { return [(PDFActionNamed *)[[self class] allocWithZone:zone] initWithName:_fname]; }
@end

@implementation PDFActionRemoteGoTo {
    NSUInteger _fpageIndex;
    PDFPoint _fpoint;
    NSURL *_furl;
}
- (instancetype)init { return [self initWithPageIndex:0 atPoint:CGPointZero fileURL:nil]; }
- (instancetype)initWithPageIndex:(NSUInteger)index atPoint:(PDFPoint)point fileURL:(NSURL *)url
{
    if ((self = [super _initWithType:@"GoToR"])) { _fpageIndex = index; _fpoint = point; _furl = [url copy]; }
    return self;
}
- (NSUInteger)pageIndex { return _fpageIndex; }
- (void)setPageIndex:(NSUInteger)index { _fpageIndex = index; }
- (PDFPoint)point { return _fpoint; }
- (void)setPoint:(PDFPoint)point { _fpoint = point; }
- (NSURL *)URL { return _furl; }
- (void)setURL:(NSURL *)url { if (_furl != url) { [_furl release]; _furl = [url copy]; } }
- (NSString *)description
{
    if (!_furl) return @"GoToR Action - Broken link";
    return [NSString stringWithFormat:@"GoToR Action - Go to file %@, page %lu", _furl.lastPathComponent, (unsigned long)_fpageIndex + 1];
}
- (id)copyWithZone:(NSZone *)zone { return [[[self class] allocWithZone:zone] initWithPageIndex:_fpageIndex atPoint:_fpoint fileURL:_furl]; }
- (void)dealloc { [_furl release]; [super dealloc]; }
@end

@implementation PDFActionResetForm {
    NSArray *_ffields;
    BOOL _fcleared;
}
- (instancetype)init { if ((self = [super _initWithType:@"ResetForm"])) _fcleared = YES; return self; }
- (NSArray *)fields { return _ffields; }
- (void)setFields:(NSArray *)fields { if (_ffields != fields) { [_ffields release]; _ffields = [fields copy]; } }
- (BOOL)fieldsIncludedAreCleared { return _fcleared; }
- (void)setFieldsIncludedAreCleared:(BOOL)value { _fcleared = value; }
- (NSString *)description { return @"ResetForm Action - Reset forms"; }
- (id)copyWithZone:(NSZone *)zone
{
    PDFActionResetForm *copy = [[[self class] allocWithZone:zone] init];
    copy.fields = _ffields; copy.fieldsIncludedAreCleared = _fcleared;
    return copy;
}
- (void)dealloc { [_ffields release]; [super dealloc]; }
@end

#pragma mark - Destinations

@implementation PDFDestination
- (instancetype)init { return [self initWithPage:nil atPoint:CGPointZero]; }
#pragma clang diagnostic pop
- (instancetype)initWithPage:(PDFPage *)page atPoint:(PDFPoint)point
{
    if ((self = [super init])) { _fpage = page; _fpoint = point; _fzoom = kPDFDestinationUnspecifiedValue; _ffit = [@"XYZ" retain]; }
    return self;
}
- (PDFPage *)page { return _fpage; }
- (PDFPoint)point { return _fpoint; }
- (CGFloat)zoom { return _fzoom; }
- (void)setZoom:(CGFloat)zoom { _fzoom = zoom; }
- (NSComparisonResult)compare:(PDFDestination *)other
{
    if (!other || !_fpage || !other->_fpage)
        [NSException raise:NSInvalidArgumentException format:@"PDF destinations need pages"];
    PDFDocument *document = _fpage.document;
    if (document != other->_fpage.document)
        [NSException raise:NSInvalidArgumentException format:@"PDF destinations must belong to the same document"];
    NSUInteger a = [document indexForPage:_fpage], b = [document indexForPage:other->_fpage];
    if (a != b) return a < b ? NSOrderedAscending : NSOrderedDescending;
    if (_fpoint.y != other->_fpoint.y) return _fpoint.y > other->_fpoint.y ? NSOrderedAscending : NSOrderedDescending;
    return NSOrderedSame;
}
static NSString *PDFDestinationNumber(CGFloat value)
{
    return value == kPDFDestinationUnspecifiedValue ? @"N/A" : [NSString stringWithFormat:@"%.1f", value];
}
- (NSString *)description
{
    if (!_fpage) return nil;
    NSMutableString *text = [NSMutableString stringWithFormat:@"%@, page = %ld", _ffit, (long)(NSInteger)[_fpage.document indexForPage:_fpage]];
    if ([_ffit isEqualToString:@"XYZ"]) {
        [text appendFormat:@", left = %@, top = %@, zoom = %@\n", PDFDestinationNumber(_fpoint.x), PDFDestinationNumber(_fpoint.y), PDFDestinationNumber(_fzoom)];
        return text;
    }
    static NSString * const four[] = { @"l", @"b", @"r", @"t" };
    BOOL vertical = [_ffit hasSuffix:@"V"];
    for (NSUInteger i = 0; i < _fargCount; i++)
        [text appendFormat:@", %@ = %@", _fargCount == 4 ? four[i] : (vertical ? @"l" : @"t"), PDFDestinationNumber(_fargs[i])];
    [text appendString:@"\n"];
    return text;
}
- (NSArray *)_arrayWithPage:(id)page
{
    NSMutableArray *array = [NSMutableArray arrayWithObjects:page, PDFSlashed(_ffit), nil];
    if ([_ffit isEqualToString:@"XYZ"]) {
        CGFloat values[3] = { _fpoint.x, _fpoint.y, _fzoom };
        for (int i = 0; i < 3; i++) [array addObject:values[i] == kPDFDestinationUnspecifiedValue ? (id)[NSNull null] : @(values[i])];
    } else {
        for (NSUInteger i = 0; i < _fargCount; i++) [array addObject:_fargs[i] == kPDFDestinationUnspecifiedValue ? (id)[NSNull null] : @(_fargs[i])];
    }
    return array;
}
- (id)copyWithZone:(NSZone *)zone
{
    PDFDestination *copy = [[[self class] allocWithZone:zone] initWithPage:_fpage atPoint:_fpoint];
    copy->_fzoom = _fzoom; [copy->_ffit release]; copy->_ffit = [_ffit copy];
    memcpy(copy->_fargs, _fargs, sizeof _fargs); copy->_fargCount = _fargCount;
    return copy;
}
- (void)dealloc { [_ffit release]; [super dealloc]; }
@end

/* A leaf of a name tree, by its key's bytes. */
static CGPDFObjectRef PDFFindInNameTree(CGPDFDictionaryRef node, NSString *name, int depth)
{
    CGPDFArrayRef names = NULL, kids = NULL;
    if (!node || depth > 32) return NULL;
    if (CGPDFDictionaryGetArray(node, "Names", &names)) {
        for (size_t i = 0; i + 1 < CGPDFArrayGetCount(names); i += 2) {
            CGPDFStringRef key = NULL; CGPDFObjectRef value = NULL;
            if (CGPDFArrayGetString(names, i, &key) && [PDFStringFromPDFString(key) isEqualToString:name] && CGPDFArrayGetObject(names, i + 1, &value)) return value;
        }
    }
    if (CGPDFDictionaryGetArray(node, "Kids", &kids)) {
        for (size_t i = 0; i < CGPDFArrayGetCount(kids); i++) {
            CGPDFDictionaryRef kid = NULL;
            CGPDFObjectRef found = CGPDFArrayGetDictionary(kids, i, &kid) ? PDFFindInNameTree(kid, name, depth + 1) : NULL;
            if (found) return found;
        }
    }
    return NULL;
}

CGPDFArrayRef PDFResolveDestination(CGPDFObjectRef object, CGPDFDocumentRef document)
{
    for (int turn = 0; object && turn < 4; turn++) {
        CGPDFArrayRef array = NULL; CGPDFDictionaryRef dictionary = NULL; CGPDFStringRef string = NULL; const char *name = NULL;
        CGPDFDictionaryRef catalog = document ? CGPDFDocumentGetCatalog(document) : NULL, tree = NULL;
        switch (CGPDFObjectGetType(object)) {
        case kCGPDFObjectTypeArray: return CGPDFObjectGetValue(object, kCGPDFObjectTypeArray, &array) ? array : NULL;
        case kCGPDFObjectTypeDictionary:
            if (!CGPDFObjectGetValue(object, kCGPDFObjectTypeDictionary, &dictionary) || !CGPDFDictionaryGetObject(dictionary, "D", &object)) return NULL;
            break;
        case kCGPDFObjectTypeName:
            if (!CGPDFObjectGetValue(object, kCGPDFObjectTypeName, &name) || !catalog || !CGPDFDictionaryGetDictionary(catalog, "Dests", &tree) ||
                !CGPDFDictionaryGetObject(tree, name, &object)) return NULL;
            break;
        case kCGPDFObjectTypeString:
            if (!CGPDFObjectGetValue(object, kCGPDFObjectTypeString, &string) || !catalog || !CGPDFDictionaryGetDictionary(catalog, "Names", &tree) ||
                !CGPDFDictionaryGetDictionary(tree, "Dests", &tree)) return NULL;
            object = PDFFindInNameTree(tree, PDFStringFromPDFString(string), 0);
            break;
        default: return NULL;
        }
    }
    return NULL;
}

PDFDestination *PDFDestinationFromObject(CGPDFObjectRef object, PDFDocument *document)
{
    CGPDFArrayRef array = PDFResolveDestination(object, document->_fdocumentRef);
    CGPDFDictionaryRef pageDictionary = NULL; CGPDFInteger number = 0;
    if (!array) return nil;
    PDFPage *page = nil;
    if (CGPDFArrayGetDictionary(array, 0, &pageDictionary)) page = [document _pageForDictionary:pageDictionary];
    else if (CGPDFArrayGetInteger(array, 0, &number) && number >= 0) page = [document pageAtIndex:(NSUInteger)number];
    if (!page) return nil;
    const char *fit = "XYZ";
    CGPDFArrayGetName(array, 1, &fit);
    CGFloat values[4];
    size_t count = 0;
    for (; count < 4 && count + 2 < CGPDFArrayGetCount(array); count++) {
        CGPDFReal value = 0;
        values[count] = CGPDFArrayGetNumber(array, count + 2, &value) ? value : kPDFDestinationUnspecifiedValue;
    }
    for (size_t i = count; i < 4; i++) values[i] = kPDFDestinationUnspecifiedValue;
    BOOL xyz = !strcmp(fit, "XYZ");
    CGPoint point = CGPointMake(kPDFDestinationUnspecifiedValue, kPDFDestinationUnspecifiedValue);
    if (xyz) point = CGPointMake(values[0], values[1]);
    else if (!strcmp(fit, "FitH") || !strcmp(fit, "FitBH")) point.y = values[0];
    else if (!strcmp(fit, "FitV") || !strcmp(fit, "FitBV")) point.x = values[0];
    else if (!strcmp(fit, "FitR")) point = CGPointMake(values[0], values[3]);
    PDFDestination *destination = [[[PDFDestination alloc] initWithPage:page atPoint:point] autorelease];
    if (xyz && values[2] != 0) destination->_fzoom = values[2];
    if (!xyz) {
        [destination->_ffit release]; destination->_ffit = [[NSString alloc] initWithUTF8String:fit];
        destination->_fargCount = count;
        for (size_t i = 0; i < count; i++) destination->_fargs[i] = values[i];
    }
    return destination;
}

/* A file specification: a string, or a dictionary's UF or F. Relative ones are beside the document. */
static NSURL *PDFFileURL(CGPDFDictionaryRef dictionary, PDFDocument *document)
{
    CGPDFDictionaryRef spec = NULL;
    NSString *path = CGPDFDictionaryGetDictionary(dictionary, "F", &spec) ? (PDFStringValue(spec, "UF") ?: PDFStringValue(spec, "F")) : PDFStringValue(dictionary, "F");
    if (!path.length) return nil;
    if ([path hasPrefix:@"file:"]) return [NSURL URLWithString:path];
    if ([path hasPrefix:@"/"]) return [NSURL fileURLWithPath:path];
    NSURL *base = document.documentURL.URLByDeletingLastPathComponent;
    return base ? [NSURL fileURLWithPath:path relativeToURL:base].absoluteURL : [NSURL fileURLWithPath:path];
}

PDFAction *PDFActionFromDictionary(CGPDFDictionaryRef dictionary, PDFDocument *document)
{
    NSString *kind = PDFNameValue(dictionary, "S");
    CGPDFObjectRef object = NULL;
    if ([kind isEqualToString:@"URI"]) {
        NSString *text = PDFStringValue(dictionary, "URI");
        NSURL *url = text ? [NSURL URLWithString:text] : nil;
        return [[[PDFActionURL alloc] initWithURL:url] autorelease];
    }
    if ([kind isEqualToString:@"GoTo"]) {
        PDFDestination *destination = CGPDFDictionaryGetObject(dictionary, "D", &object) ? PDFDestinationFromObject(object, document) : nil;
        return destination ? [[[PDFActionGoTo alloc] initWithDestination:destination] autorelease] : nil;
    }
    if ([kind isEqualToString:@"GoToR"]) {
        CGPDFArrayRef array = NULL; CGPDFInteger page = 0; CGPDFReal x = 0, y = 0;
        if (CGPDFDictionaryGetArray(dictionary, "D", &array)) {
            CGPDFArrayGetInteger(array, 0, &page); CGPDFArrayGetNumber(array, 2, &x); CGPDFArrayGetNumber(array, 3, &y);
        }
        return [[[PDFActionRemoteGoTo alloc] initWithPageIndex:(NSUInteger)MAX(page, 0) atPoint:CGPointMake(x, y) fileURL:PDFFileURL(dictionary, document)] autorelease];
    }
    if ([kind isEqualToString:@"Launch"]) return [[[PDFActionURL alloc] initWithURL:PDFFileURL(dictionary, document)] autorelease];
    if ([kind isEqualToString:@"Named"])
        return [[(PDFActionNamed *)[PDFActionNamed alloc] initWithName:[PDFActionNamed _nameFromPDFName:PDFNameValue(dictionary, "N")]] autorelease];
    if ([kind isEqualToString:@"ResetForm"]) {
        PDFActionResetForm *action = [[[PDFActionResetForm alloc] init] autorelease];
        CGPDFArrayRef fields = NULL; CGPDFInteger flags = 0;
        CGPDFDictionaryGetInteger(dictionary, "Flags", &flags);
        action.fieldsIncludedAreCleared = !(flags & 1);
        if (CGPDFDictionaryGetArray(dictionary, "Fields", &fields)) {
            NSMutableArray *names = [NSMutableArray array];
            for (size_t i = 0; i < CGPDFArrayGetCount(fields); i++) {
                CGPDFStringRef name = NULL; CGPDFDictionaryRef field = NULL;
                NSString *text = CGPDFArrayGetString(fields, i, &name) ? PDFStringFromPDFString(name) :
                                 CGPDFArrayGetDictionary(fields, i, &field) ? PDFStringValue(field, "T") : nil;
                if (text) [names addObject:text];
            }
            action.fields = names;
        }
        return action;
    }
    /* JavaScript, movies and the rest: there, but nothing PDFKit runs */
    return kind ? [[[PDFAction alloc] init] autorelease] : nil;
}

#pragma mark - Borders

@implementation PDFBorder {
    PDFBorderStyle _fstyle;
    CGFloat _fwidth;
    NSArray *_fdash;
}
- (instancetype)init { if ((self = [super init])) { _fstyle = kPDFBorderStyleSolid; _fwidth = 1; } return self; }
- (PDFBorderStyle)style { return _fstyle; }
- (void)setStyle:(PDFBorderStyle)style { _fstyle = style; }
- (CGFloat)lineWidth { return _fwidth; }
- (void)setLineWidth:(CGFloat)width { _fwidth = width; }
- (NSArray *)dashPattern { return _fdash; }
- (void)setDashPattern:(NSArray *)pattern { if (_fdash != pattern) { [_fdash release]; _fdash = [pattern copy]; } }
- (NSDictionary *)borderKeyValues
{
    NSMutableDictionary *values = [NSMutableDictionary dictionaryWithObjectsAndKeys:@(_fwidth), PDFBorderKeyLineWidth, @(_fstyle), PDFBorderKeyStyle, nil];
    if (_fdash) values[PDFBorderKeyDashPattern] = _fdash;
    return values;
}
- (NSString *)description
{
    static NSString * const names[] = { @"solid", @"dashed", @"beveled", @"inset", @"underline" };
    return [NSString stringWithFormat:@"PDFBorder: {%@ lineWidth:%.1f hCorner:0.0 vCorner:0.0 dashCount:%lu dashPattern:%@}",
            _fstyle >= 0 && _fstyle < 5 ? names[_fstyle] : @"solid", _fwidth, (unsigned long)_fdash.count, _fdash];
}
- (void)drawInRect:(PDFRect)rect
{
    CGContextRef context = [[NSGraphicsContext currentContext] CGContext];
    if (!context || _fwidth <= 0) return;
    CGContextSaveGState(context);
    CGContextSetLineWidth(context, _fwidth);
    if (_fstyle == kPDFBorderStyleDashed) {
        CGFloat pattern[16]; size_t count = MIN(_fdash.count, 16);
        for (size_t i = 0; i < count; i++) pattern[i] = [_fdash[i] doubleValue];
        if (count) CGContextSetLineDash(context, 0, pattern, count);
    }
    CGContextStrokeRect(context, CGRectInset(rect, _fwidth / 2, _fwidth / 2));
    CGContextRestoreGState(context);
}
- (id)copyWithZone:(NSZone *)zone
{
    PDFBorder *copy = [[[self class] allocWithZone:zone] init];
    copy->_fstyle = _fstyle; copy->_fwidth = _fwidth; copy->_fdash = [_fdash copy];
    return copy;
}
- (void)encodeWithCoder:(NSCoder *)coder
{
    [coder encodeInteger:_fstyle forKey:@"style"]; [coder encodeDouble:_fwidth forKey:@"lineWidth"]; [coder encodeObject:_fdash forKey:@"dashPattern"];
}
- (instancetype)initWithCoder:(NSCoder *)coder
{
    if ((self = [super init])) {
        _fstyle = [coder decodeIntegerForKey:@"style"]; _fwidth = [coder decodeDoubleForKey:@"lineWidth"]; _fdash = [[coder decodeObjectForKey:@"dashPattern"] copy];
    }
    return self;
}
- (void)dealloc { [_fdash release]; [super dealloc]; }
@end

#pragma mark - A form field's looks

@implementation PDFAppearanceCharacteristics {
    PDFWidgetControlType _ftype;
    NSColor *_fbackground, *_fborder;
    NSInteger _frotation;
    NSString *_fcaption, *_frollover, *_fdown;
}
- (instancetype)init { if ((self = [super init])) _ftype = kPDFWidgetUnknownControl; return self; }
#define COPIED(type, getter, setter, ivar) \
    - (type *)getter { return ivar; } \
    - (void)setter:(type *)value { if (ivar != value) { [ivar release]; ivar = [value copy]; } }
COPIED(NSColor, backgroundColor, setBackgroundColor, _fbackground)
COPIED(NSColor, borderColor, setBorderColor, _fborder)
COPIED(NSString, caption, setCaption, _fcaption)
COPIED(NSString, rolloverCaption, setRolloverCaption, _frollover)
COPIED(NSString, downCaption, setDownCaption, _fdown)
- (PDFWidgetControlType)controlType { return _ftype; }
- (void)setControlType:(PDFWidgetControlType)type { _ftype = type; }
- (NSInteger)rotation { return _frotation; }
- (void)setRotation:(NSInteger)rotation { _frotation = rotation; }
- (NSDictionary *)appearanceCharacteristicsKeyValues
{
    NSMutableDictionary *values = [NSMutableDictionary dictionaryWithObject:@(_frotation) forKey:PDFAppearanceCharacteristicsKeyRotation];
    if (_fbackground) values[PDFAppearanceCharacteristicsKeyBackgroundColor] = _fbackground;
    if (_fborder) values[PDFAppearanceCharacteristicsKeyBorderColor] = _fborder;
    if (_fcaption) values[PDFAppearanceCharacteristicsKeyCaption] = _fcaption;
    if (_frollover) values[PDFAppearanceCharacteristicsKeyRolloverCaption] = _frollover;
    if (_fdown) values[PDFAppearanceCharacteristicsKeyDownCaption] = _fdown;
    return values;
}
- (id)copyWithZone:(NSZone *)zone
{
    PDFAppearanceCharacteristics *copy = [[[self class] allocWithZone:zone] init];
    copy->_ftype = _ftype; copy->_frotation = _frotation;
    copy->_fbackground = [_fbackground copy]; copy->_fborder = [_fborder copy];
    copy->_fcaption = [_fcaption copy]; copy->_frollover = [_frollover copy]; copy->_fdown = [_fdown copy];
    return copy;
}
- (void)dealloc { [_fbackground release]; [_fborder release]; [_fcaption release]; [_frollover release]; [_fdown release]; [super dealloc]; }
@end

#pragma mark - Values

/* The colour a PDF array of 0, 1, 3 or 4 numbers names. */
static NSColor *PDFColorFromNumbers(NSArray *numbers)
{
    CGFloat v[4] = { 0 };
    if (numbers.count > 4) return nil;
    for (NSUInteger i = 0; i < numbers.count; i++) {
        if (![numbers[i] isKindOfClass:[NSNumber class]]) return nil;
        v[i] = [numbers[i] doubleValue];
    }
    switch (numbers.count) {
    case 0: return [NSColor colorWithDeviceWhite:0 alpha:0];
    case 1: return [NSColor colorWithDeviceWhite:v[0] alpha:1];
    case 3: return [NSColor colorWithDeviceRed:v[0] green:v[1] blue:v[2] alpha:1];
    case 4: return [NSColor colorWithDeviceCyan:v[0] magenta:v[1] yellow:v[2] black:v[3] alpha:1];
    }
    return nil;
}

static BOOL PDFAllAre(NSArray *array, Class class)
{
    if (![array isKindOfClass:[NSArray class]]) return NO;
    for (id item in array) if (![item isKindOfClass:class]) return NO;
    return YES;
}

static PDFBorder *PDFBorderFromValue(id value)
{
    if ([value isKindOfClass:[PDFBorder class]]) return value;
    PDFBorder *border = [[[PDFBorder alloc] init] autorelease];
    if ([value isKindOfClass:[NSDictionary class]]) {
        id width = value[@"W"] ?: value[@"/W"], style = value[@"S"] ?: value[@"/S"], dash = value[@"D"] ?: value[@"/D"];
        if (width) border.lineWidth = [width doubleValue];
        if ([style isKindOfClass:[NSString class]]) {
            NSUInteger index = [@[@"S", @"D", @"B", @"I", @"U"] indexOfObject:PDFUnslashed(style)];
            if (index != NSNotFound) border.style = (PDFBorderStyle)index;
        } else if (style) border.style = [style integerValue];
        if (PDFAllAre(dash, [NSNumber class])) border.dashPattern = dash;
        return border;
    }
    if (![value isKindOfClass:[NSArray class]] || [value count] < 3) return nil;
    border.lineWidth = [value[2] doubleValue];
    if ([value count] > 3 && PDFAllAre(value[3], [NSNumber class]) && [value[3] count]) { border.style = kPDFBorderStyleDashed; border.dashPattern = value[3]; }
    return border;
}

static PDFAppearanceCharacteristics *PDFCharacteristicsFromDictionary(NSDictionary *values)
{
    PDFAppearanceCharacteristics *looks = [[[PDFAppearanceCharacteristics alloc] init] autorelease];
    for (NSString *key in values) {
        id value = values[key]; NSString *name = PDFUnslashed(key);
        if ([value isKindOfClass:[NSArray class]]) value = PDFColorFromNumbers(value);
        BOOL color = [value isKindOfClass:[NSColor class]], text = [value isKindOfClass:[NSString class]];
        if (color && [name isEqualToString:@"BG"]) looks.backgroundColor = value;
        else if (color && [name isEqualToString:@"BC"]) looks.borderColor = value;
        else if (text && [name isEqualToString:@"CA"]) looks.caption = value;
        else if (text && [name isEqualToString:@"RC"]) looks.rolloverCaption = value;
        else if (text && [name isEqualToString:@"AC"]) looks.downCaption = value;
        else if ([name isEqualToString:@"R"] && [value isKindOfClass:[NSNumber class]]) looks.rotation = [value integerValue];
    }
    return looks;
}

/* A path of one ink stroke's x, y pairs, moved by `origin`. */
static NSBezierPath *PDFPathFromNumbers(NSArray *numbers, CGPoint origin)
{
    NSBezierPath *path = [NSBezierPath bezierPath];
    for (NSUInteger i = 0; i + 1 < numbers.count; i += 2) {
        NSPoint point = NSMakePoint([numbers[i] doubleValue] - origin.x, [numbers[i + 1] doubleValue] - origin.y);
        if (i) [path lineToPoint:point]; else [path moveToPoint:point];
    }
    return path;
}

/* "D:20200102030405+01'00'", or as much of it as there is. */
static NSDate *PDFDateFromText(NSString *text)
{
    int n[6] = { 0, 1, 1, 0, 0, 0 }, hours = 0, minutes = 0; char sign = 'Z';
    const char *c = [text hasPrefix:@"D:"] ? text.UTF8String + 2 : text.UTF8String;
    if (sscanf(c, "%4d%2d%2d%2d%2d%2d%c%2d'%2d", &n[0], &n[1], &n[2], &n[3], &n[4], &n[5], &sign, &hours, &minutes) < 1) return nil;
    NSDateComponents *parts = [[NSDateComponents new] autorelease];
    parts.year = n[0]; parts.month = n[1]; parts.day = n[2]; parts.hour = n[3]; parts.minute = n[4]; parts.second = n[5];
    NSInteger offset = (hours * 60 + minutes) * 60;
    parts.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:sign == '-' ? -offset : sign == '+' ? offset : 0];
    return [[[[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian] autorelease] dateFromComponents:parts];
}

/* An action given as its PDF dictionary. */
static PDFAction *PDFActionFromValue(id value)
{
    if (![value isKindOfClass:[NSDictionary class]]) return nil;
    NSString *kind = PDFUnslashed(value[@"/S"] ?: value[@"S"]);
    id url = value[@"/URI"] ?: value[@"URI"], name = value[@"/N"] ?: value[@"N"];
    if ([kind isEqualToString:@"URI"] && [url isKindOfClass:[NSString class]] && [NSURL URLWithString:url]) return [[[PDFActionURL alloc] initWithURL:[NSURL URLWithString:url]] autorelease];
    if ([kind isEqualToString:@"Named"] && [name isKindOfClass:[NSString class]]) return [[(PDFActionNamed *)[PDFActionNamed alloc] initWithName:[PDFActionNamed _nameFromPDFName:PDFUnslashed(name)]] autorelease];
    return nil;
}

/* `value` as `key` keeps it, or nil where the key's type is another. */
static id PDFValueForKey(NSString *key, id value, CGPoint origin)
{
    static NSDictionary *kinds;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        kinds = [@{ @"/C": @"color", @"/IC": @"color", @"/Contents": @"text", @"/T": @"text", @"/TU": @"text", @"/NM": @"text", @"/DA": @"text",
                    @"/Subj": @"text", @"/F": @"number", @"/Q": @"number", @"/Ff": @"number", @"/MaxLen": @"number", @"/Open": @"number",
                    @"/M": @"date", @"/Rect": @"rect", @"/H": @"highlight", @"/FT": @"field", @"/LE": @"names", @"/L": @"line", @"/Border": @"border",
                    @"/Subtype": @"name", @"/Name": @"text", @"/AS": @"text", @"/A": @"action", @"/Dest": @"destination", @"/MK": @"looks",
                    @"/Popup": @"popup", @"/InkList": @"ink", @"/QuadPoints": @"quads", @"/Opt": @"options", @"/V": @"field value", @"/DV": @"field value",
                    @"/P": @"page", @"/Parent": @"page" } retain];
    });
    NSString *kind = kinds[key];
    BOOL text = [value isKindOfClass:[NSString class]], array = [value isKindOfClass:[NSArray class]];
    BOOL number = [value isKindOfClass:[NSNumber class]];
    if (!kind) return text || array || number || [value isKindOfClass:[NSDictionary class]] ? value : nil;
    if ([kind isEqualToString:@"color"]) return [value isKindOfClass:[NSColor class]] ? value : (array ? PDFColorFromNumbers(value) : nil);
    if ([kind isEqualToString:@"text"]) return text ? value : nil;
    if ([kind isEqualToString:@"number"]) return number ? value : nil;
    if ([kind isEqualToString:@"date"]) return [value isKindOfClass:[NSDate class]] ? value : text ? PDFDateFromText(value) : nil;
    if ([kind isEqualToString:@"rect"]) return [value isKindOfClass:[NSValue class]] && !number && !strcmp([value objCType], @encode(NSRect)) ? value : nil;
    if ([kind isEqualToString:@"name"]) return text ? PDFSlashed(value) : nil;
    if ([kind isEqualToString:@"highlight"]) return text && [@[@"/N", @"/I", @"/O", @"/P"] containsObject:PDFSlashed(value)] ? PDFSlashed(value) : nil;
    if ([kind isEqualToString:@"field"]) return text && [@[@"/Btn", @"/Tx", @"/Ch", @"/Sig"] containsObject:PDFSlashed(value)] ? PDFSlashed(value) : nil;
    if ([kind isEqualToString:@"names"]) {
        if (!PDFAllAre(value, [NSString class])) return nil;
        NSMutableArray *names = [NSMutableArray array];
        for (NSString *name in value) [names addObject:PDFSlashed(name)];
        return names;
    }
    if ([kind isEqualToString:@"line"]) return PDFAllAre(value, [NSNumber class]) && [value count] == 4 ? value : nil;
    if ([kind isEqualToString:@"border"]) return PDFBorderFromValue(value);
    if ([kind isEqualToString:@"action"]) return [value isKindOfClass:[PDFAction class]] ? value : PDFActionFromValue(value);
    if ([kind isEqualToString:@"destination"]) return [value isKindOfClass:[PDFDestination class]] ? value : nil;
    if ([kind isEqualToString:@"looks"])
        return [value isKindOfClass:[PDFAppearanceCharacteristics class]] ? value : [value isKindOfClass:[NSDictionary class]] ? PDFCharacteristicsFromDictionary(value) : nil;
    if ([kind isEqualToString:@"popup"]) return [value isKindOfClass:[PDFAnnotation class]] ? value : nil;
    if ([kind isEqualToString:@"field value"]) return text || array || number ? value : nil;
    if ([kind isEqualToString:@"options"]) return array ? value : nil;
    if ([kind isEqualToString:@"ink"]) {
        if (!array) return nil;
        NSMutableArray *paths = [NSMutableArray array];
        for (id item in value) {
            if ([item isKindOfClass:[NSBezierPath class]]) [paths addObject:item];
            else if (PDFAllAre(item, [NSNumber class])) [paths addObject:PDFPathFromNumbers(item, origin)];
            else return nil;
        }
        return paths;
    }
    if ([kind isEqualToString:@"quads"]) {
        if (PDFAllAre(value, [NSNumber class])) {
            NSMutableArray *points = [NSMutableArray array];
            for (NSUInteger i = 0; i + 1 < [value count]; i += 2) [points addObject:[NSValue valueWithPoint:NSMakePoint([value[i] doubleValue], [value[i + 1] doubleValue])]];
            return points;
        }
        return PDFAllAre(value, [NSValue class]) ? value : nil;
    }
    return nil;
}

/* The key an annotation keeps a value by. */
static NSString *PDFValueKey(NSString *key)
{
    key = PDFSlashed(key);
    if ([key isEqualToString:@"/BS"]) return @"/Border";
    if ([key isEqualToString:@"/Inklist"]) return @"/InkList";
    return key;
}

#pragma mark Default appearance strings: "/Helvetica 12 Tf 0 g"

static NSFont *PDFFontNamed(NSString *name, CGFloat size)
{
    static NSDictionary *standard;
    static dispatch_once_t once;
    /* the names Acrobat gives the standard fonts in a form's resources */
    dispatch_once(&once, ^{
        standard = [@{ @"Helv": @"Helvetica", @"HeBo": @"Helvetica-Bold", @"HeOb": @"Helvetica-Oblique", @"HeBO": @"Helvetica-BoldOblique",
                       @"TiRo": @"Times-Roman", @"TiBo": @"Times-Bold", @"TiIt": @"Times-Italic", @"TiBI": @"Times-BoldItalic",
                       @"Cour": @"Courier", @"CoBo": @"Courier-Bold", @"CoOb": @"Courier-Oblique", @"CoBO": @"Courier-BoldOblique",
                       @"ZaDb": @"ZapfDingbats", @"Symb": @"Symbol" } retain];
    });
    if (size <= 0) size = 12;
    if ([name hasPrefix:@".AppleSystem"] || [name hasPrefix:@".SF"]) return [NSFont systemFontOfSize:size];
    return [NSFont fontWithName:standard[name] ?: name size:size] ?: [NSFont fontWithName:@"Helvetica" size:size];
}

static NSString *PDFNumberString(double value)
{
    NSString *text = [NSString stringWithFormat:@"%.3f", value];
    while ([text hasSuffix:@"0"]) text = [text substringToIndex:text.length - 1];
    return [text hasSuffix:@"."] ? [text substringToIndex:text.length - 1] : text;
}

/* The font and the colour operator's words of a default appearance. */
static void PDFParseAppearance(NSString *string, NSFont **font, NSArray **color)
{
    NSMutableArray *stack = [NSMutableArray array];
    *font = nil; *color = nil;
    for (NSString *word in [string componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]) {
        if (!word.length) continue;
        if ([word isEqualToString:@"Tf"]) {
            if (stack.count >= 2) *font = PDFFontNamed(PDFUnslashed(stack[stack.count - 2]), [stack.lastObject doubleValue]);
            [stack removeAllObjects];
        } else if ([word isEqualToString:@"g"] || [word isEqualToString:@"rg"] || [word isEqualToString:@"k"]) {
            NSUInteger need = word.length == 2 ? 3 : [word isEqualToString:@"k"] ? 4 : 1;
            if (stack.count >= need) *color = [[stack subarrayWithRange:NSMakeRange(stack.count - need, need)] arrayByAddingObject:word];
            [stack removeAllObjects];
        } else {
            [stack addObject:word];
        }
    }
}

/* The fonts every PDF reader has, under their own names when Liberation's stand in for them. */
static NSString *PDFFontName(NSFont *font)
{
    static NSString * const names[][2] = {
        { @"LiberationSans", @"Helvetica" }, { @"LiberationSans-Bold", @"Helvetica-Bold" }, { @"LiberationSans-Italic", @"Helvetica-Oblique" }, { @"LiberationSans-BoldItalic", @"Helvetica-BoldOblique" },
        { @"LiberationSerif", @"Times-Roman" }, { @"LiberationSerif-Bold", @"Times-Bold" }, { @"LiberationSerif-Italic", @"Times-Italic" }, { @"LiberationSerif-BoldItalic", @"Times-BoldItalic" },
        { @"LiberationMono", @"Courier" }, { @"LiberationMono-Bold", @"Courier-Bold" }, { @"LiberationMono-Italic", @"Courier-Oblique" }, { @"LiberationMono-BoldItalic", @"Courier-BoldOblique" } };
    for (size_t i = 0; i < sizeof names / sizeof *names; i++) if ([font.fontName isEqualToString:names[i][0]]) return names[i][1];
    return font.fontName;
}
static NSString *PDFAppearanceString(NSFont *font, NSArray *color)
{
    font = font ?: [NSFont fontWithName:@"Helvetica" size:12];
    return [NSString stringWithFormat:@"/%@ %@ Tf %@", PDFFontName(font), PDFNumberString(font.pointSize), color ? [color componentsJoinedByString:@" "] : @"0 g"];
}

#pragma mark - Annotations

static BOOL PDFIsOneOf(NSString *type, NSString * const *types, size_t count)
{
    for (size_t i = 0; i < count; i++) if ([type isEqualToString:types[i]]) return YES;
    return NO;
}

@implementation PDFAnnotation

/* Of no type yet: only the older initialisers make these. */
- (instancetype)init { return [self initWithBounds:NSZeroRect forType:@"" withProperties:nil]; }

/* What every new annotation of a type starts with. */
- (void)_setDefaultsForType:(NSString *)type bounds:(CGRect)bounds
{
    static NSString * const black[] = { @"Text", @"Line", @"Square", @"Circle", @"Ink", @"Stamp" };
    static NSString * const yellow[] = { @"FreeText", @"Highlight", @"Underline", @"StrikeOut" };
    static NSString * const framed[] = { @"Line", @"Square", @"Circle", @"Ink" };
    BOOL isBlack = PDFIsOneOf(type, black, 6), isYellow = PDFIsOneOf(type, yellow, 4);
    if (isBlack || isYellow) {
        NSString *user = NSFullUserName();
        if (user) _fvalues[@"/T"] = user;
        _fvalues[@"/C"] = isBlack ? [NSColor colorWithGenericGamma22White:0 alpha:1] : [NSColor colorWithSRGBRed:1 green:1 blue:0 alpha:1];
    }
    if (PDFIsOneOf(type, framed, 4)) {
        _fvalues[@"/Border"] = [[[PDFBorder alloc] init] autorelease];
    }
    if ([type isEqualToString:@"FreeText"]) _fvalues[@"/DA"] = PDFAppearanceString([NSFont systemFontOfSize:13], nil);
    if ([type isEqualToString:@"Line"]) {
        _fvalues[@"/L"] = @[@(CGRectGetMinX(bounds) + 0.5), @(CGRectGetMinY(bounds) + 0.5), @(CGRectGetMaxX(bounds) - 0.5), @(CGRectGetMaxY(bounds) - 0.5)];
        _fvalues[@"/LE"] = @[@"/None", @"/None"];
    }
    if (isYellow && ![type isEqualToString:@"FreeText"]) {
        CGFloat l = CGRectGetMinX(bounds), r = CGRectGetMaxX(bounds), b = CGRectGetMinY(bounds), t = CGRectGetMaxY(bounds);
        _fvalues[@"/QuadPoints"] = @[[NSValue valueWithPoint:NSMakePoint(l, t)], [NSValue valueWithPoint:NSMakePoint(r, t)],
                                     [NSValue valueWithPoint:NSMakePoint(l, b)], [NSValue valueWithPoint:NSMakePoint(r, b)]];
    }
    if ([type isEqualToString:@"Text"]) [self _addPopup];
}
/* A note's window, beside it. */
- (void)_addPopup
{
    CGRect bounds = self.bounds;
    PDFAnnotation *popup = [[PDFAnnotation alloc] initWithBounds:CGRectMake(CGRectGetMaxX(bounds) + 4, CGRectGetMaxY(bounds) + 4, 72, 36) forType:@"Popup" withProperties:nil];
    popup->_fparent = self; popup->_fpage = _fpage;
    if (self.color) popup->_fvalues[@"/C"] = self.color;
    [_fpopup release]; _fpopup = popup;
}

- (instancetype)initWithBounds:(PDFRect)bounds forType:(PDFAnnotationSubtype)type withProperties:(NSDictionary *)properties
{
    if (!(self = [super init])) return nil;
    NSString *name = PDFUnslashed(type);
    if (!name) { [self release]; return nil; }
    _fvalues = [NSMutableDictionary new]; _ftouched = [NSMutableSet new]; _fidentifier = [NSUUID new]; _fstateString = [@"Yes" retain];
    _fvalues[@"/F"] = @4;
    _fvalues[@"/M"] = [NSDate date];
    _fvalues[@"/Rect"] = [NSValue valueWithRect:bounds];
    if (name.length) {
        _fvalues[@"/Subtype"] = PDFSlashed(name);
        [self _setDefaultsForType:name bounds:bounds];
    }
    for (NSString *key in properties) [self setValue:properties[key] forAnnotationKey:key];
    [_ftouched removeAllObjects];
    return self;
}
- (instancetype)initWithBounds:(PDFRect)bounds { return [self initWithBounds:bounds forType:@"" withProperties:nil]; }
- (instancetype)_initEmpty
{
    if ((self = [self initWithBounds:NSZeroRect forType:@"" withProperties:nil])) [_fvalues removeAllObjects];
    return self;
}
- (instancetype)initWithDictionary:(NSDictionary *)dictionary forPage:(PDFPage *)page
{
    if (!(self = [self _initEmpty])) return nil;
    _fpage = page;
    _fvalues[@"/F"] = @4;
    for (NSString *key in dictionary) [self setValue:dictionary[key] forAnnotationKey:key];
    [_ftouched removeAllObjects];
    return self;
}

#pragma mark Reading a file's

static id PDFFoundationValue(CGPDFObjectRef object, int depth)
{
    CGPDFBoolean b; CGPDFInteger i; CGPDFReal r; const char *name; CGPDFStringRef string; CGPDFArrayRef array; CGPDFDictionaryRef dictionary;
    switch (CGPDFObjectGetType(object)) {
    case kCGPDFObjectTypeBoolean: return CGPDFObjectGetValue(object, kCGPDFObjectTypeBoolean, &b) ? @(b) : nil;
    case kCGPDFObjectTypeInteger: return CGPDFObjectGetValue(object, kCGPDFObjectTypeInteger, &i) ? @(i) : nil;
    case kCGPDFObjectTypeReal: return CGPDFObjectGetValue(object, kCGPDFObjectTypeReal, &r) ? @(r) : nil;
    case kCGPDFObjectTypeName: return CGPDFObjectGetValue(object, kCGPDFObjectTypeName, &name) ? PDFSlashed([NSString stringWithUTF8String:name]) : nil;
    case kCGPDFObjectTypeString: return CGPDFObjectGetValue(object, kCGPDFObjectTypeString, &string) ? PDFStringFromPDFString(string) : nil;
    case kCGPDFObjectTypeArray: {
        if (depth > 8 || !CGPDFObjectGetValue(object, kCGPDFObjectTypeArray, &array)) return nil;
        NSMutableArray *result = [NSMutableArray array];
        for (size_t n = 0; n < CGPDFArrayGetCount(array); n++) {
            CGPDFObjectRef item = NULL;
            id value = CGPDFArrayGetObject(array, n, &item) ? PDFFoundationValue(item, depth + 1) : nil;
            if (value) [result addObject:value];
        }
        return result;
    }
    case kCGPDFObjectTypeDictionary: {
        if (depth > 8 || !CGPDFObjectGetValue(object, kCGPDFObjectTypeDictionary, &dictionary)) return nil;
        NSMutableDictionary *result = [NSMutableDictionary dictionary];
        CGPDFDictionaryApplyBlock(dictionary, ^bool(const char *key, CGPDFObjectRef item, void *info) {
            id value = strcmp(key, "Parent") && strcmp(key, "P") ? PDFFoundationValue(item, depth + 1) : nil;
            NSString *word = [NSString stringWithUTF8String:key];
            if (value && word) result[word] = value;
            return true;
        }, NULL);
        return result;
    }
    default: return nil;
    }
}

/* A field's value may be kept by the fields over it. */
static CGPDFObjectRef PDFInherited(CGPDFDictionaryRef dictionary, const char *key)
{
    CGPDFObjectRef object = NULL;
    for (int depth = 0; dictionary && depth < 32; depth++) {
        if (CGPDFDictionaryGetObject(dictionary, key, &object)) return object;
        if (!CGPDFDictionaryGetDictionary(dictionary, "Parent", &dictionary)) break;
    }
    return NULL;
}

static NSDate *PDFDateValue(CGPDFDictionaryRef dictionary, const char *key)
{
    CGPDFStringRef string = NULL;
    if (!CGPDFDictionaryGetString(dictionary, key, &string)) return nil;
    return [(NSDate *)CGPDFStringCopyDate(string) autorelease];
}

- (void)_readField:(CGPDFDictionaryRef)dictionary
{
    NSMutableArray *names = [NSMutableArray array];
    CGPDFDictionaryRef node = dictionary;
    for (int depth = 0; node && depth < 32; depth++) {
        CGPDFStringRef name = NULL;
        if (CGPDFDictionaryGetString(node, "T", &name)) [names insertObject:PDFStringFromPDFString(name) ?: @"" atIndex:0];
        if (!CGPDFDictionaryGetDictionary(node, "Parent", &node)) break;
    }
    if (names.count) _fvalues[@"/T"] = [names componentsJoinedByString:@"."];
    CGPDFObjectRef object = PDFInherited(dictionary, "FT");
    NSString *type = object ? PDFFoundationValue(object, 0) : nil;
    type = PDFValueForKey(@"/FT", type, CGPointZero);
    if (type) _fvalues[@"/FT"] = type;
    object = PDFInherited(dictionary, "Ff");
    id flags = object ? PDFFoundationValue(object, 0) : nil;
    _fvalues[@"/Ff"] = [flags isKindOfClass:[NSNumber class]] ? flags : @0;
    for (NSString *key in @[@"V", @"DV", @"MaxLen", @"Opt"]) {
        object = PDFInherited(dictionary, key.UTF8String);
        id value = object ? PDFFoundationValue(object, 0) : nil;
        if ([value isKindOfClass:[NSString class]] && CGPDFObjectGetType(object) == kCGPDFObjectTypeName) value = PDFUnslashed(value);
        value = value ? PDFValueForKey(PDFSlashed(key), value, CGPointZero) : nil;
        if (value) _fvalues[PDFSlashed(key)] = value;
    }
    if ([type isEqualToString:@"/Btn"]) {
        CGPDFDictionaryRef appearance = NULL, normal = NULL;
        __block NSString *on = nil;
        if (CGPDFDictionaryGetDictionary(dictionary, "AP", &appearance) && CGPDFDictionaryGetDictionary(appearance, "N", &normal))
            CGPDFDictionaryApplyBlock(normal, ^bool(const char *key, CGPDFObjectRef value, void *info) {
                if (strcmp(key, "Off")) on = [NSString stringWithUTF8String:key];
                return on == nil;
            }, NULL);
        if (on) { [_fstateString release]; _fstateString = [on copy]; }
        if (!_fvalues[@"/V"]) { _fvalues[@"/V"] = @"Off"; _fnoValue = YES; }
    }
    if ([type isEqualToString:@"/Tx"] || [type isEqualToString:@"/Ch"]) {
        if (!_fvalues[@"/DV"] && _fvalues[@"/V"]) _fvalues[@"/DV"] = _fvalues[@"/V"];
        if (!_fvalues[@"/MK"]) _fvalues[@"/MK"] = [[[PDFAppearanceCharacteristics alloc] init] autorelease];
    }
}

- (instancetype)_initWithDictionary:(CGPDFDictionaryRef)dictionary page:(PDFPage *)page document:(CGPDFDocumentRef)document
{
    if (!(self = [self _initEmpty])) return nil;
    _fpage = page; _fsource = dictionary; _fsourceDocument = CGPDFDocumentRetain(document);
    CGPDFArrayRef array = NULL;
    CGRect bounds = CGRectZero;
    if (CGPDFDictionaryGetArray(dictionary, "Rect", &array) && PDFReadRect(array, &bounds)) bounds = CGRectStandardize(bounds);
    NSString *type = PDFNameValue(dictionary, "Subtype");
    /* a note is its icon, hung from the top left corner */
    if ([type isEqualToString:@"Text"]) bounds = CGRectMake(bounds.origin.x, CGRectGetMaxY(bounds) - 24, 24, 24);
    BOOL widget = [type isEqualToString:@"Widget"];
    CGPoint origin = bounds.origin;
    _fvalues[@"/F"] = @4;
    CGPDFDictionaryApplyBlock(dictionary, ^bool(const char *name, CGPDFObjectRef object, void *info) {
        static const char * const others[] = { "Type", "Rect", "A", "Dest", "AP", "P", "Parent", "Popup", "M", "BS", "Border", "AA", "Kids", "StructParent",
                                               "V", "DV", "Ff", "FT", "Opt", "MaxLen", "AS", "DA", "CA", "RC" };
        for (size_t i = 0; i < sizeof others / sizeof *others; i++) if (!strcmp(name, others[i])) return true;
        if (widget && !strcmp(name, "T")) return true;
        NSString *key = [NSString stringWithUTF8String:name];
        id value = key ? PDFFoundationValue(object, 0) : nil;
        if (value) value = PDFValueForKey(PDFSlashed(key), value, origin);
        if (!strcmp(name, "LE")) value = @[[PDFAnnotation nameForLineStyle:[PDFAnnotation lineStyleFromName:[value firstObject]]],
                                           [PDFAnnotation nameForLineStyle:[PDFAnnotation lineStyleFromName:[value lastObject]]]];
        if (value) self->_fvalues[PDFSlashed(key)] = value;
        return true;
    }, NULL);
    _fvalues[@"/Rect"] = [NSValue valueWithRect:bounds];
    NSDate *date = PDFDateValue(dictionary, "M");
    if (date) _fvalues[@"/M"] = date;
    CGPDFObjectRef object = NULL;

    /* the border: a style dictionary over the older array, and a plain one for what is drawn as a line */
    CGPDFDictionaryRef style = NULL;
    static NSString * const framed[] = { @"Line", @"Square", @"Circle", @"Ink", @"FreeText" };
    PDFBorder *border = nil;
    if (CGPDFDictionaryGetObject(dictionary, "Border", &object)) border = PDFBorderFromValue(PDFFoundationValue(object, 0));
    if (CGPDFDictionaryGetDictionary(dictionary, "BS", &style) && CGPDFDictionaryGetObject(dictionary, "BS", &object)) border = PDFBorderFromValue(PDFFoundationValue(object, 0));
    if (!border && PDFIsOneOf(type, framed, 5)) border = [[[PDFBorder alloc] init] autorelease];
    if (!border && widget && [[_fvalues[@"/MK"] appearanceCharacteristicsKeyValues] objectForKey:@"BC"]) border = [[[PDFBorder alloc] init] autorelease];
    if (border) _fvalues[@"/Border"] = border;

    NSString *appearance = PDFStringValue(dictionary, "DA");
    if (appearance) {
        NSFont *font; NSArray *color;
        PDFParseAppearance(appearance, &font, &color);
        _fvalues[@"/DA"] = PDFAppearanceString(font, color);
    }
    if (!appearance && [type isEqualToString:@"Popup"]) _fvalues[@"/DA"] = PDFAppearanceString([NSFont systemFontOfSize:11], nil);
    CGPDFDictionaryRef action = NULL;
    PDFDocument *owner = page->_fdocument;
    if (CGPDFDictionaryGetObject(dictionary, "Dest", &object)) {
        PDFDestination *destination = owner ? PDFDestinationFromObject(object, owner) : nil;
        if (destination) _fvalues[@"/Dest"] = destination;
    }
    if (CGPDFDictionaryGetDictionary(dictionary, "A", &action)) {
        PDFAction *made = PDFActionFromDictionary(action, owner);
        if (made) _fvalues[@"/A"] = made;
        if ([made isKindOfClass:[PDFActionGoTo class]]) _fvalues[@"/Dest"] = [(PDFActionGoTo *)made destination];
    }
    if ([type isEqualToString:@"Link"] && !_fvalues[@"/H"]) _fvalues[@"/H"] = @"/I";
    if ([type isEqualToString:@"Text"] && !_fvalues[@"/Name"]) _fvalues[@"/Name"] = @"/Note";
    if (widget) [self _readField:dictionary];
    return self;
}

- (void)_touch:(NSString *)key
{
    [_ftouched addObject:key];
    /* what a file's appearance stream shows is out of date, where PDFKit can draw the new look itself */
    static NSString * const silent[] = { @"/A", @"/Dest", @"/F", @"/NM", @"/M", @"/P", @"/Popup", @"/Parent", @"/TU", @"/Subj", @"/Open", @"/T", @"/H", @"/Rect" };
    static NSString * const drawn[] = { @"Text", @"FreeText", @"Line", @"Square", @"Circle", @"Highlight", @"Underline", @"StrikeOut", @"Ink", @"Widget" };
    BOOL state = [self _isWidget:@"/Btn"] && ([key isEqualToString:@"/V"] || [key isEqualToString:@"/AS"]);
    if (!state && !PDFIsOneOf(key, silent, 14) && PDFIsOneOf([self _subtype], drawn, 10)) _fdroppedAppearance = YES;
    [_fpage _markDirty];
}
- (void)_set:(id)value for:(NSString *)key
{
    if (value) _fvalues[key] = value; else [_fvalues removeObjectForKey:key];
    [self _touch:key];
}

- (NSString *)_subtype { return PDFUnslashed(_fvalues[@"/Subtype"]); }
- (BOOL)_isWidget:(NSString *)fieldType { return [_fvalues[@"/FT"] isEqualToString:fieldType]; }

#pragma mark Properties

- (PDFPage *)page { return _fpage; }
- (void)setPage:(PDFPage *)page { _fpage = page; if (_fpopup) _fpopup->_fpage = page; }
- (NSString *)type { return [self _subtype]; }
- (void)setType:(NSString *)type { [self _set:PDFSlashed(type) for:@"/Subtype"]; }
- (PDFRect)bounds { return [_fvalues[@"/Rect"] rectValue]; }
- (void)setBounds:(PDFRect)bounds
{
    CGRect old = self.bounds;
    CGFloat dx = bounds.origin.x - old.origin.x, dy = bounds.origin.y - old.origin.y;
    NSArray *line = _fvalues[@"/L"], *quads = _fvalues[@"/QuadPoints"];
    if (line && (dx || dy)) [self _set:@[@([line[0] doubleValue] + dx), @([line[1] doubleValue] + dy), @([line[2] doubleValue] + dx), @([line[3] doubleValue] + dy)] for:@"/L"];
    if (quads && (dx || dy)) {
        NSMutableArray *moved = [NSMutableArray array];
        for (NSValue *value in quads) { NSPoint p = value.pointValue; [moved addObject:[NSValue valueWithPoint:NSMakePoint(p.x + dx, p.y + dy)]]; }
        [self _set:moved for:@"/QuadPoints"];
    }
    if (_fvalues[@"/InkList"] && (dx || dy)) [self _touch:@"/InkList"];  /* kept from the corner, written from the page's */
    if (!CGSizeEqualToSize(old.size, bounds.size) && ![[self _subtype] isEqualToString:@"Stamp"] && ![self _isWidget:@"/Btn"]) [self _touch:@"size"];
    [self _set:[NSValue valueWithRect:bounds] for:@"/Rect"];
}
- (NSUInteger)_flags { return [_fvalues[@"/F"] unsignedIntegerValue]; }
- (void)_setFlag:(NSUInteger)flag to:(BOOL)value { [self _set:@(value ? [self _flags] | flag : [self _flags] & ~flag) for:@"/F"]; }
- (BOOL)shouldDisplay { return !([self _flags] & 32); }
- (void)setShouldDisplay:(BOOL)value { [self _setFlag:32 to:!value]; }
- (BOOL)shouldPrint { return ([self _flags] & 4) != 0 && !(_fsource && [[self _subtype] isEqualToString:@"Popup"]); }
- (void)setShouldPrint:(BOOL)value { [self _setFlag:4 to:value]; }
- (NSDate *)modificationDate { return _fvalues[@"/M"]; }
- (void)setModificationDate:(NSDate *)date { [self _set:[[date copy] autorelease] for:@"/M"]; }
- (NSString *)userName { return [[self _subtype] isEqualToString:@"Widget"] ? nil : _fvalues[@"/T"]; }
- (void)setUserName:(NSString *)name { [self _set:[[name copy] autorelease] for:@"/T"]; }
- (PDFAnnotation *)popup { return _fpopup; }
- (void)setPopup:(PDFAnnotation *)popup
{
    if (_fpopup == popup) return;
    if (_fpopup) _fpopup->_fparent = nil;
    [popup retain]; [_fpopup release]; _fpopup = popup;
    if (popup) popup->_fparent = self;
    else [self _set:nil for:@"/Contents"];   /* the note goes with its window */
    [self _touch:@"/Popup"];
}
- (PDFBorder *)border { return _fvalues[@"/Border"]; }
- (void)setBorder:(PDFBorder *)border { [self _set:border for:@"/Border"]; }
- (NSColor *)color { return _fvalues[@"/C"]; }
- (void)setColor:(NSColor *)color
{
    [self _set:color ? [[color copy] autorelease] : [NSColor colorWithGenericGamma22White:0 alpha:1] for:@"/C"];
    if (_fpopup) _fpopup.color = self.color;
}
- (NSString *)contents
{
    if (!_fvalues[@"/Contents"] && _fparent) return _fparent.contents;
    return _fvalues[@"/Contents"];
}
- (void)setContents:(NSString *)contents { [self _set:[[contents copy] autorelease] for:@"/Contents"]; }
- (PDFAction *)action
{
    PDFAction *action = _fvalues[@"/A"];
    PDFDestination *destination = _fvalues[@"/Dest"];
    if (action || !destination) return action;
    return [[[PDFActionGoTo alloc] initWithDestination:destination] autorelease];
}
- (void)setAction:(PDFAction *)action
{ [self _set:action for:@"/A"]; }
- (PDFAction *)mouseUpAction { return self.action; }
- (void)setMouseUpAction:(PDFAction *)action { self.action = action; }
- (NSString *)toolTip { return self.contents ?: PDFActionSummary(self.action); }
- (BOOL)hasAppearanceStream
{
    CGPDFDictionaryRef appearance = NULL; CGPDFObjectRef normal = NULL;
    return _fsource && !_fdroppedAppearance && CGPDFDictionaryGetDictionary(_fsource, "AP", &appearance) && CGPDFDictionaryGetObject(appearance, "N", &normal);
}
- (void)removeAllAppearanceStreams { _fdroppedAppearance = YES; [_ftouched addObject:@"/AP"]; [_fpage _markDirty]; }
- (BOOL)isHighlighted { return _fhighlighted; }
- (void)setHighlighted:(BOOL)value { _fhighlighted = value; }
- (NSString *)description
{
    CGRect b = self.bounds;
    NSString *text = [NSString stringWithFormat:@"Type: '%@', Bounds: (%.0f, %.0f) [%.0f, %.0f]", _fvalues[@"/Subtype"], b.origin.x, b.origin.y, b.size.width, b.size.height];
    return [[self _subtype] isEqualToString:@"FreeText"] ? [text stringByAppendingFormat:@", Contents: %@", self.contents] : text;
}

- (void)drawWithBox:(PDFDisplayBox)box inContext:(CGContextRef)context { [self _drawOnBox:box inContext:context]; }
- (void)drawWithBox:(PDFDisplayBox)box { [self drawWithBox:box inContext:[[NSGraphicsContext currentContext] CGContext]]; }

#pragma mark By key

- (BOOL)setValue:(id)value forAnnotationKey:(PDFAnnotationKey)key
{
    NSString *name = [key isKindOfClass:[NSString class]] ? PDFValueKey(key) : nil;
    id kept = name && value ? PDFValueForKey(name, value, self.bounds.origin) : nil;
    if (!kept) {
        NSLog(@"PDFAnnotation: %@ can't be set to a value of class %@", name, [value class]);
        return NO;
    }
    if ([name isEqualToString:@"/Rect"]) self.bounds = [kept rectValue];
    else if ([name isEqualToString:@"/Popup"]) self.popup = kept;
    else if ([name isEqualToString:@"/FT"]) self.widgetFieldType = kept;
    else [self _set:[kept isKindOfClass:[NSString class]] || [kept isKindOfClass:[NSArray class]] ? [[kept copy] autorelease] : kept for:name];
    return YES;
}
- (BOOL)setBoolean:(BOOL)value forAnnotationKey:(PDFAnnotationKey)key { return [self setValue:@(value) forAnnotationKey:key]; }
- (BOOL)setRect:(PDFRect)value forAnnotationKey:(PDFAnnotationKey)key { return [self setValue:[NSValue valueWithRect:value] forAnnotationKey:key]; }
- (NSDictionary *)annotationKeyValues
{
    NSMutableDictionary *values = [[_fvalues mutableCopy] autorelease];
    PDFBorder *border = values[@"/Border"];
    if (border && !border.dashPattern) {
        border = [[border copy] autorelease];
        border.dashPattern = @[];
        values[@"/Border"] = border;
    }
    if (_fpopup) values[@"/Popup"] = _fpopup->_fidentifier;
    if (_fparent && _fsource && self.contents) values[@"/Contents"] = self.contents;
    if (_fpage && !_fsource) values[@"/P"] = [NSNull null];   /* as Apple's */
    return values;
}
- (id)valueForAnnotationKey:(PDFAnnotationKey)key
{
    NSString *name = PDFValueKey(key);
    if ([name isEqualToString:@"/Popup"]) return _fpopup;
    if ([name isEqualToString:@"/Contents"]) return self.contents;
    return name ? _fvalues[name] : nil;
}
- (void)removeValueForAnnotationKey:(PDFAnnotationKey)key
{
    NSString *name = PDFValueKey(key);
    if (!name) return;
    if ([name isEqualToString:@"/Popup"]) self.popup = nil;
    else [self _set:nil for:name];
}

#pragma mark Text

- (void)_font:(NSFont **)font color:(NSArray **)color { PDFParseAppearance(_fvalues[@"/DA"], font, color); }
- (NSFont *)font
{
    NSFont *font; NSArray *color;
    [self _font:&font color:&color];
    return font ?: [NSFont fontWithName:@"Helvetica" size:12];
}
- (void)setFont:(NSFont *)font
{
    if (!font) return;
    NSFont *old; NSArray *color;
    [self _font:&old color:&color];
    [self _set:PDFAppearanceString(font, color) for:@"/DA"];
}
- (NSColor *)fontColor
{
    NSFont *font; NSArray *color;
    [self _font:&font color:&color];
    CGFloat v[4] = { 0 };
    for (NSUInteger i = 0; i + 1 < color.count; i++) v[i] = [color[i] doubleValue];
    if (color.count == 4) return [NSColor colorWithCalibratedRed:v[0] green:v[1] blue:v[2] alpha:1];
    if (color.count == 5) return [NSColor colorWithDeviceCyan:v[0] magenta:v[1] yellow:v[2] black:v[3] alpha:1];
    if (!color) return [NSColor colorWithGenericGamma22White:0 alpha:1];
    return [NSColor colorWithCalibratedWhite:v[0] alpha:1];
}
- (void)setFontColor:(NSColor *)color
{
    NSFont *font; NSArray *old, *words = nil;
    [self _font:&font color:&old];
    NSColor *rgb = [color colorUsingColorSpace:[NSColorSpace genericRGBColorSpace]];
    if (rgb) {
        /* to thousandths, or as few places as say the same */
        long v[3] = { lround(rgb.redComponent * 1000), lround(rgb.greenComponent * 1000), lround(rgb.blueComponent * 1000) };
        int places = 3;
        for (long unit = 10; places > 0 && v[0] % unit == 0 && v[1] % unit == 0 && v[2] % unit == 0; unit *= 10) places--;
        NSString *(^text)(long) = ^(long n) { return [NSString stringWithFormat:@"%.*f", places, n / 1000.0]; };
        words = v[0] == v[1] && v[1] == v[2] ? @[text(v[0]), @"g"] : @[text(v[0]), text(v[1]), text(v[2]), @"rg"];
    }
    [self _set:PDFAppearanceString(font, words) for:@"/DA"];
}
- (NSTextAlignment)alignment
{
    switch ([_fvalues[@"/Q"] integerValue]) {
    case 1: return NSTextAlignmentCenter;
    case 2: return NSTextAlignmentRight;
    default: return NSTextAlignmentLeft;
    }
}
- (void)setAlignment:(NSTextAlignment)alignment
{
    [self _set:alignment == NSTextAlignmentRight ? @2 : alignment == NSTextAlignmentCenter || alignment == NSTextAlignmentJustified ? @1 : @0 for:@"/Q"];
}
- (NSColor *)interiorColor { return _fvalues[@"/IC"]; }
- (void)setInteriorColor:(NSColor *)color { [self _set:[[color copy] autorelease] for:@"/IC"]; }

#pragma mark Lines

static NSString * const kLineStyles[] = { @"/None", @"/Square", @"/Circle", @"/Diamond", @"/OpenArrow", @"/ClosedArrow" };
+ (PDFLineStyle)lineStyleFromName:(NSString *)name
{
    for (NSInteger i = 0; i < 6; i++) if ([name isEqualToString:kLineStyles[i]]) return i;
    return kPDFLineStyleNone;
}
+ (NSString *)nameForLineStyle:(PDFLineStyle)style { return style >= 0 && style < 6 ? kLineStyles[style] : kLineStyles[0]; }
- (PDFPoint)_linePoint:(NSUInteger)index
{
    NSArray *line = _fvalues[@"/L"]; CGPoint origin = self.bounds.origin;
    return CGPointMake([line[index * 2] doubleValue] - origin.x, [line[index * 2 + 1] doubleValue] - origin.y);
}
- (void)_setLinePoint:(PDFPoint)point at:(NSUInteger)index
{
    NSMutableArray *line = [[_fvalues[@"/L"] mutableCopy] autorelease] ?: [NSMutableArray arrayWithObjects:@0, @0, @0, @0, nil];
    CGPoint origin = self.bounds.origin;
    line[index * 2] = @(point.x + origin.x); line[index * 2 + 1] = @(point.y + origin.y);
    [self _set:line for:@"/L"];
}
- (PDFPoint)startPoint { return [self _linePoint:0]; }
- (void)setStartPoint:(PDFPoint)point { [self _setLinePoint:point at:0]; }
- (PDFPoint)endPoint { return [self _linePoint:1]; }
- (void)setEndPoint:(PDFPoint)point { [self _setLinePoint:point at:1]; }
- (PDFLineStyle)_lineStyle:(NSUInteger)index
{
    NSArray *styles = _fvalues[@"/LE"];
    return index < styles.count ? [PDFAnnotation lineStyleFromName:styles[index]] : kPDFLineStyleNone;
}
- (void)_setLineStyle:(PDFLineStyle)style at:(NSUInteger)index
{
    NSMutableArray *styles = [NSMutableArray arrayWithObjects:[PDFAnnotation nameForLineStyle:[self _lineStyle:0]], [PDFAnnotation nameForLineStyle:[self _lineStyle:1]], nil];
    styles[index] = [PDFAnnotation nameForLineStyle:style];
    [self _set:styles for:@"/LE"];
}
- (PDFLineStyle)startLineStyle { return [self _lineStyle:0]; }
- (void)setStartLineStyle:(PDFLineStyle)style { [self _setLineStyle:style at:0]; }
- (PDFLineStyle)endLineStyle { return [self _lineStyle:1]; }
- (void)setEndLineStyle:(PDFLineStyle)style { [self _setLineStyle:style at:1]; }

#pragma mark Notes and markup

static NSString * const kIcons[] = { @"/Comment", @"/Key", @"/Note", @"/Help", @"/NewParagraph", @"/Paragraph", @"/Insert" };
- (PDFTextAnnotationIconType)iconType
{
    for (NSInteger i = 0; i < 7; i++) if ([PDFSlashed(_fvalues[@"/Name"]) isEqualToString:kIcons[i]]) return i;
    return kPDFTextAnnotationIconNote;
}
- (void)setIconType:(PDFTextAnnotationIconType)type
{
    if (type < 0 || type > 6) [NSException raise:NSRangeException format:@"setIconType: %ld out of range", (long)type];
    [self _set:kIcons[type] for:@"/Name"];
}
- (NSArray *)_quads:(NSArray *)points by:(CGFloat)sign
{
    NSMutableArray *moved = [NSMutableArray array]; CGPoint origin = self.bounds.origin;
    for (NSValue *value in points) { NSPoint p = value.pointValue; [moved addObject:[NSValue valueWithPoint:NSMakePoint(p.x + sign * origin.x, p.y + sign * origin.y)]]; }
    return moved;
}
- (NSArray *)quadrilateralPoints { return [self _quads:_fvalues[@"/QuadPoints"] by:-1]; }
- (void)setQuadrilateralPoints:(NSArray *)points { [self _set:[self _quads:points by:1] for:@"/QuadPoints"]; }
- (PDFMarkupType)markupType
{
    NSString *type = [self _subtype];
    return [type isEqualToString:@"StrikeOut"] ? kPDFMarkupTypeStrikeOut : [type isEqualToString:@"Underline"] ? kPDFMarkupTypeUnderline : kPDFMarkupTypeHighlight;
}
- (void)setMarkupType:(PDFMarkupType)type
{
    if (type >= 0 && type < 3) self.type = (NSString *[]){ @"Highlight", @"StrikeOut", @"Underline" }[type];
}
- (BOOL)isOpen { return [_fvalues[@"/Open"] boolValue]; }
- (void)setOpen:(BOOL)open { [self _set:@(open) for:@"/Open"]; }
- (NSArray *)paths { return _fvalues[@"/InkList"]; }
- (void)addBezierPath:(NSBezierPath *)path
{
    if (path) [self _set:[_fvalues[@"/InkList"] ?: @[] arrayByAddingObject:path] for:@"/InkList"];
}
- (void)removeBezierPath:(NSBezierPath *)path
{
    NSMutableArray *paths = [[_fvalues[@"/InkList"] mutableCopy] autorelease];
    if (!path || !paths) return;
    [paths removeObjectIdenticalTo:path];
    [self _set:paths for:@"/InkList"];
}
- (NSString *)stampName { return _fvalues[@"/Name"]; }
- (void)setStampName:(NSString *)name { [self _set:[[name copy] autorelease] for:@"/Name"]; }

#pragma mark Links

- (PDFDestination *)destination
{
    PDFDestination *destination = _fvalues[@"/Dest"]; PDFAction *action = _fvalues[@"/A"];
    return destination ?: ([action isKindOfClass:[PDFActionGoTo class]] ? [(PDFActionGoTo *)action destination] : nil);
}
- (void)setDestination:(PDFDestination *)destination
{
    if (_fvalues[@"/A"]) [self _set:nil for:@"/A"];
    [self _set:destination for:@"/Dest"];
}
- (NSURL *)URL
{
    PDFAction *action = _fvalues[@"/A"];
    return [action isKindOfClass:[PDFActionURL class]] ? [(PDFActionURL *)action URL] : nil;
}
- (void)setURL:(NSURL *)url
{
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wnonnull"
    if (_fvalues[@"/Dest"]) [self _set:nil for:@"/Dest"];
    self.action = [[[PDFActionURL alloc] initWithURL:url] autorelease];
#pragma clang diagnostic pop
}

#pragma mark Forms

- (NSString *)widgetFieldType { return _fvalues[@"/FT"]; }
- (void)setWidgetFieldType:(NSString *)type
{
    type = PDFSlashed(type);
    [self _set:type for:@"/FT"];
    BOOL button = [type isEqualToString:@"/Btn"];
    if (button || [type isEqualToString:@"/Tx"]) {
        if (!_fvalues[@"/DA"]) [self _set:PDFAppearanceString([NSFont systemFontOfSize:13], nil) for:@"/DA"];
    }
    /* a field needs a name: these count up through the program's life */
    static atomic_int buttons, choices, texts;
    if (!_fvalues[@"/T"] && !_fsource) {
        if (button) [self _set:[NSString stringWithFormat:@"button%d", atomic_fetch_add(&buttons, 1)] for:@"/T"];
        else if ([type isEqualToString:@"/Ch"]) [self _set:[NSString stringWithFormat:@"choice%d", atomic_fetch_add(&choices, 1)] for:@"/T"];
        else if ([type isEqualToString:@"/Tx"]) [self _set:[NSString stringWithFormat:@"text%d", atomic_fetch_add(&texts, 1)] for:@"/T"];
    }
    if (button) {
        if (!_fvalues[@"/C"]) [self _set:[NSColor colorWithGenericGamma22White:0 alpha:1] for:@"/C"];
        if (!_fvalues[@"/MK"]) self.backgroundColor = [NSColor colorWithDeviceWhite:0.75 alpha:1];
        if (!_fvalues[@"/V"]) [self _set:@"Off" for:@"/V"];
    }
}
- (BOOL)_fieldFlag:(NSUInteger)flag { return ([_fvalues[@"/Ff"] unsignedIntegerValue] & flag) != 0; }
- (void)_setFieldFlag:(NSUInteger)flag to:(BOOL)value
{
    NSUInteger flags = [_fvalues[@"/Ff"] unsignedIntegerValue];
    [self _set:@(value ? flags | flag : flags & ~flag) for:@"/Ff"];
}
- (PDFWidgetControlType)widgetControlType
{
    return [self _fieldFlag:1 << 16] ? kPDFWidgetPushButtonControl : [self _fieldFlag:1 << 15] ? kPDFWidgetRadioButtonControl : kPDFWidgetCheckBoxControl;
}
- (void)setWidgetControlType:(PDFWidgetControlType)type
{
    [self _setFieldFlag:1 << 16 to:type == kPDFWidgetPushButtonControl];
    [self _setFieldFlag:1 << 15 to:type == kPDFWidgetRadioButtonControl];
}
#define FIELD_FLAG(getter, setter, bit) \
    - (BOOL)getter { return [self _fieldFlag:1 << bit]; } \
    - (void)setter:(BOOL)value { [self _setFieldFlag:1 << bit to:value]; }
FIELD_FLAG(isReadOnly, setReadOnly, 0)
FIELD_FLAG(isMultiline, setMultiline, 12)
FIELD_FLAG(hasComb, setComb, 24)
FIELD_FLAG(radiosInUnison, setRadiosInUnison, 25)
- (BOOL)isPasswordField { return [self _fieldFlag:1 << 13]; }
- (BOOL)isActivatableTextField { return [self _isWidget:@"/Tx"] && !self.isReadOnly; }
- (BOOL)allowsToggleToOff { return ![self _fieldFlag:1 << 14]; }
- (void)setAllowsToggleToOff:(BOOL)value { [self _setFieldFlag:1 << 14 to:!value]; }
- (BOOL)isListChoice { return ![self _fieldFlag:1 << 17]; }
- (void)setListChoice:(BOOL)value { [self _setFieldFlag:1 << 17 to:!value]; }
- (NSInteger)maximumLength { return [_fvalues[@"/MaxLen"] integerValue]; }
- (void)setMaximumLength:(NSInteger)length { [self _set:@(length) for:@"/MaxLen"]; }
- (NSString *)widgetStringValue
{
    if ([self _isWidget:@"/Sig"] || (_fnoValue && ![_ftouched containsObject:@"/V"] && [self _isWidget:@"/Btn"] && self.widgetControlType == kPDFWidgetPushButtonControl)) return @"";
    id value = _fvalues[@"/V"];
    if ([value isKindOfClass:[NSArray class]]) value = [value firstObject];
    return [value isKindOfClass:[NSNumber class]] ? [value stringValue] : value;
}
- (void)setWidgetStringValue:(NSString *)value
{
    /* the value a file came with stays the one to go back to */
    if (_fsource && _fvalues[@"/DV"]) [self _touch:@"/DV"];
    [self _set:[[value copy] autorelease] for:@"/V"];
}
- (NSString *)widgetDefaultStringValue { id value = _fvalues[@"/DV"]; return [value isKindOfClass:[NSArray class]] ? [value firstObject] : value; }
- (void)setWidgetDefaultStringValue:(NSString *)value { [self _set:[[value copy] autorelease] for:@"/DV"]; }

/* An option is a string, or a value and what stands for it. */
- (NSArray *)choices
{
    NSMutableArray *choices = [NSMutableArray array];
    for (id option in _fvalues[@"/Opt"]) {
        id shown = [option isKindOfClass:[NSArray class]] ? [option lastObject] : option;
        if ([shown isKindOfClass:[NSString class]]) [choices addObject:shown];
    }
    return choices;
}
- (void)setChoices:(NSArray *)choices { [self _set:[[choices copy] autorelease] for:@"/Opt"]; }
- (NSArray *)values
{
    NSMutableArray *values = [NSMutableArray array];
    for (id option in _fvalues[@"/Opt"]) if ([option isKindOfClass:[NSArray class]] && [option count] > 1) [values addObject:[option firstObject]];
    return values;
}
- (void)setValues:(NSArray *)values
{
    NSArray *choices = self.choices; NSMutableArray *options = [NSMutableArray array];
    for (NSUInteger i = 0; i < MAX(choices.count, values.count); i++) {
        if (i >= values.count) [options addObject:choices[i]];
        else [options addObject:@[values[i], i < choices.count ? choices[i] : values[i]]];
    }
    [self _set:options for:@"/Opt"];
}
- (PDFWidgetCellState)buttonWidgetState
{
    id value = _fvalues[@"/V"];
    if (![self _isWidget:@"/Btn"] || !value) return kPDFWidgetMixedState;
    return [value isEqual:_fstateString] ? kPDFWidgetOnState : kPDFWidgetOffState;
}
- (void)setButtonWidgetState:(PDFWidgetCellState)state { [self _set:state == kPDFWidgetOffState ? @"Off" : _fstateString for:@"/V"]; }
- (NSString *)buttonWidgetStateString { return _fstateString; }
- (void)setButtonWidgetStateString:(NSString *)string
{
    if (!string || [string isEqualToString:_fstateString]) return;
    BOOL on = self.buttonWidgetState == kPDFWidgetOnState;
    [_fstateString release]; _fstateString = [PDFUnslashed(string) copy];
    if (on) [self _set:_fstateString for:@"/V"];
    _fdroppedAppearance = YES; [self _touch:@"/AS"];
}
- (NSString *)fieldName { return _fvalues[@"/T"]; }
- (void)setFieldName:(NSString *)name { [self _set:[[name copy] autorelease] for:@"/T"]; }
- (PDFAppearanceCharacteristics *)_looks
{
    PDFAppearanceCharacteristics *looks = _fvalues[@"/MK"];
    if (!looks) { looks = [[[PDFAppearanceCharacteristics alloc] init] autorelease]; _fvalues[@"/MK"] = looks; }
    return looks;
}
- (NSString *)caption { return [_fvalues[@"/MK"] caption]; }
- (void)setCaption:(NSString *)caption { [self _looks].caption = caption; [self _touch:@"/MK"]; }
- (NSColor *)backgroundColor { return [_fvalues[@"/MK"] backgroundColor]; }
- (void)setBackgroundColor:(NSColor *)color { [self _looks].backgroundColor = color; [self _touch:@"/MK"]; }

#pragma mark Copies

/* Objects other annotations may not share. */
static id PDFCopiedValue(id value)
{
    if ([value isKindOfClass:[PDFBorder class]] || [value isKindOfClass:[PDFAppearanceCharacteristics class]] || [value isKindOfClass:[PDFAction class]]) return [[value copy] autorelease];
    return value;
}
- (id)copyWithZone:(NSZone *)zone
{
    PDFAnnotation *copy = [[[self class] allocWithZone:zone] _initEmpty];
    for (NSString *key in _fvalues) copy->_fvalues[key] = PDFCopiedValue(_fvalues[key]);
    [copy->_ftouched unionSet:_ftouched];
    copy->_fsource = _fsource; copy->_fsourceDocument = CGPDFDocumentRetain(_fsourceDocument); copy->_fdroppedAppearance = _fdroppedAppearance;
    [copy->_fstateString release]; copy->_fstateString = [_fstateString copy];
    if (_fpopup) { copy->_fpopup = [_fpopup copy]; copy->_fpopup->_fparent = copy; }
    return copy;
}
- (void)encodeWithCoder:(NSCoder *)coder
{
    NSMutableDictionary *values = [NSMutableDictionary dictionary];
    for (NSString *key in _fvalues) if ([_fvalues[key] respondsToSelector:@selector(encodeWithCoder:)]) values[key] = _fvalues[key];
    PDFAppearanceCharacteristics *looks = _fvalues[@"/MK"];
    if (looks) values[@"/MK"] = looks.appearanceCharacteristicsKeyValues;
    [coder encodeObject:values forKey:@"values"];
    [coder encodeObject:_fstateString forKey:@"state"];
    [coder encodeObject:_fpopup forKey:@"popup"];
    PDFAction *action = _fvalues[@"/A"];
    if ([action isKindOfClass:[PDFActionURL class]]) [coder encodeObject:[(PDFActionURL *)action URL] forKey:@"url"];
    else if ([action isKindOfClass:[PDFActionNamed class]]) [coder encodeInteger:[(PDFActionNamed *)action name] forKey:@"named"];
}
- (instancetype)initWithCoder:(NSCoder *)coder
{
    if (!(self = [self _initEmpty])) return nil;
    [_fvalues addEntriesFromDictionary:[coder decodeObjectForKey:@"values"]];
    if (_fvalues[@"/MK"]) _fvalues[@"/MK"] = PDFCharacteristicsFromDictionary(_fvalues[@"/MK"]);
    NSString *state = [coder decodeObjectForKey:@"state"];
    if (state) { [_fstateString release]; _fstateString = [state copy]; }
    _fpopup = [[coder decodeObjectForKey:@"popup"] retain];
    if (_fpopup) _fpopup->_fparent = self;
    if ([coder containsValueForKey:@"url"]) _fvalues[@"/A"] = [[[PDFActionURL alloc] initWithURL:[coder decodeObjectForKey:@"url"]] autorelease];
    else if ([coder containsValueForKey:@"named"]) _fvalues[@"/A"] = [[(PDFActionNamed *)[PDFActionNamed alloc] initWithName:[coder decodeIntegerForKey:@"named"]] autorelease];
    return self;
}
- (void)dealloc
{
    if (_fpopup) _fpopup->_fparent = nil;
    [_fvalues release]; [_fpopup release]; [_fidentifier release]; [_fstateString release]; [_ftouched release]; [_fappearanceState release];
    CGPDFDocumentRelease(_fsourceDocument); CGPDFDocumentRelease(_fappearance);
    [super dealloc];
}
@end

#pragma mark - The older class for each type

@interface PDFAnnotation (Typed)
- (instancetype)_initTyped:(NSString *)type bounds:(PDFRect)bounds;
@end
@implementation PDFAnnotation (Typed)
- (instancetype)_initTyped:(NSString *)type bounds:(PDFRect)bounds
{
    return [self initWithBounds:bounds forType:type withProperties:nil];
}
@end

#define TYPED(class, type) \
    @implementation class \
    - (instancetype)initWithBounds:(PDFRect)bounds { return [self _initTyped:type bounds:bounds]; }

TYPED(PDFAnnotationSquare, @"Square") @end
TYPED(PDFAnnotationCircle, @"Circle") @end
TYPED(PDFAnnotationLine, @"Line") @end
TYPED(PDFAnnotationInk, @"Ink") @end
TYPED(PDFAnnotationFreeText, @"FreeText") @end
TYPED(PDFAnnotationMarkup, @"Highlight") @end

@implementation PDFAnnotationText
- (instancetype)initWithBounds:(PDFRect)bounds
{
    if ((self = [self _initTyped:@"Text" bounds:bounds])) [self setValue:@"/Note" forAnnotationKey:@"/Name"];
    return self;
}
@end

@implementation PDFAnnotationLink
- (instancetype)initWithBounds:(PDFRect)bounds
{
    if ((self = [self _initTyped:@"Link" bounds:bounds])) [self setValue:@"/I" forAnnotationKey:@"/H"];
    return self;
}
@end

@implementation PDFAnnotationStamp
- (instancetype)initWithBounds:(PDFRect)bounds
{
    if ((self = [self _initTyped:@"Stamp" bounds:bounds])) self.stampName = @"";
    return self;
}
- (NSString *)name { return self.stampName; }
- (void)setName:(NSString *)name { self.stampName = name; }
@end

@implementation PDFAnnotationPopup
- (instancetype)initWithBounds:(PDFRect)bounds
{
    if ((self = [self _initTyped:@"Popup" bounds:bounds])) { self.font = [NSFont systemFontOfSize:11]; self.open = NO; }
    return self;
}
- (void)setIsOpen:(BOOL)open { self.open = open; }
@end

@implementation PDFAnnotationButtonWidget
- (instancetype)initWithBounds:(PDFRect)bounds
{
    if ((self = [self _initTyped:@"Widget" bounds:bounds])) { self.widgetFieldType = @"/Btn"; [self setValue:@0 forAnnotationKey:@"/Ff"]; }
    return self;
}
- (PDFWidgetControlType)controlType { return self.widgetControlType; }
- (void)setControlType:(PDFWidgetControlType)type { self.widgetControlType = type; }
- (NSInteger)state { return self.buttonWidgetState; }
- (void)setState:(NSInteger)state { self.buttonWidgetState = state; }
- (NSString *)onStateValue { return self.buttonWidgetStateString; }
- (void)setOnStateValue:(NSString *)value { self.buttonWidgetStateString = value; }
@end

@implementation PDFAnnotationChoiceWidget
- (instancetype)initWithBounds:(PDFRect)bounds
{
    if ((self = [self _initTyped:@"Widget" bounds:bounds])) {
        self.widgetFieldType = @"/Ch";
        [self setValue:@0 forAnnotationKey:@"/Ff"];
        [self setValue:[[[PDFAppearanceCharacteristics alloc] init] autorelease] forAnnotationKey:@"/MK"];
    }
    return self;
}
- (NSString *)stringValue { return self.widgetStringValue; }
- (void)setStringValue:(NSString *)value { self.widgetStringValue = value; }
- (void)setIsListChoice:(BOOL)list { self.listChoice = list; }
@end

@implementation PDFAnnotationTextWidget
- (instancetype)initWithBounds:(PDFRect)bounds
{
    if ((self = [self _initTyped:@"Widget" bounds:bounds])) {
        self.widgetFieldType = @"/Tx";
        [self setValue:@0 forAnnotationKey:@"/Ff"];
        [self setValue:[[[PDFAppearanceCharacteristics alloc] init] autorelease] forAnnotationKey:@"/MK"];
    }
    return self;
}
- (NSString *)stringValue { return self.widgetStringValue; }
- (void)setStringValue:(NSString *)value { self.widgetStringValue = value; }
- (NSAttributedString *)attributedStringValue
{
    NSString *value = self.widgetStringValue;
    return value ? [[[NSAttributedString alloc] initWithString:value attributes:@{ NSFontAttributeName: self.font, NSForegroundColorAttributeName: self.fontColor }] autorelease] : nil;
}
- (void)setAttributedStringValue:(NSAttributedString *)value { self.widgetStringValue = value.string; }
- (NSInteger)rotation { return [(PDFAppearanceCharacteristics *)[self valueForAnnotationKey:@"/MK"] rotation]; }
- (void)setRotation:(int)rotation { [(PDFAppearanceCharacteristics *)[self valueForAnnotationKey:@"/MK"] setRotation:rotation]; [self _touch:@"/MK"]; }
- (void)setIsMultiline:(BOOL)multiline { self.multiline = multiline; }
@end
