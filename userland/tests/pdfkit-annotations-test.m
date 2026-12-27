/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * PDFKit's annotations: their keys and values, the properties over them, form fields, actions, borders, how
 * each type draws, and what is left of all of it after saving and reading back. Also page boxes and turns,
 * pages made from images, page labels, pages and annotations that draw themselves, burnt-in annotations and
 * passwords. Runs on Apple's PDFKit and on Finch's; the output is compared.
 */
#import <AppKit/AppKit.h>
#import <PDFKit/PDFKit.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

#define P(...) printf("%s\n", [[NSString stringWithFormat:__VA_ARGS__] UTF8String])
#define CONSTANTS \
    C(kPDFAnnotationKey_Action) C(kPDFAnnotationKey_AdditionalActions) C(kPDFAnnotationKey_AppearanceDictionary) C(kPDFAnnotationKey_AppearanceState) \
    C(kPDFAnnotationKey_Border) C(kPDFAnnotationKey_BorderStyle) C(kPDFAnnotationKey_Color) C(kPDFAnnotationKey_Contents) C(kPDFAnnotationKey_Date) \
    C(kPDFAnnotationKey_DefaultAppearance) C(kPDFAnnotationKey_Destination) C(kPDFAnnotationKey_Flags) C(kPDFAnnotationKey_HighlightingMode) \
    C(kPDFAnnotationKey_IconName) C(kPDFAnnotationKey_Inklist) C(kPDFAnnotationKey_InteriorColor) C(kPDFAnnotationKey_LineEndingStyles) \
    C(kPDFAnnotationKey_LinePoints) C(kPDFAnnotationKey_Name) C(kPDFAnnotationKey_Open) C(kPDFAnnotationKey_Page) C(kPDFAnnotationKey_Parent) \
    C(kPDFAnnotationKey_Popup) C(kPDFAnnotationKey_Quadding) C(kPDFAnnotationKey_QuadPoints) C(kPDFAnnotationKey_Rect) C(kPDFAnnotationKey_Subtype) \
    C(kPDFAnnotationKey_TextLabel) C(kPDFAnnotationKey_WidgetAppearanceDictionary) C(kPDFAnnotationKey_WidgetDefaultValue) \
    C(kPDFAnnotationKey_WidgetFieldFlags) C(kPDFAnnotationKey_WidgetFieldType) C(kPDFAnnotationKey_WidgetMaxLen) C(kPDFAnnotationKey_WidgetOptions) \
    C(kPDFAnnotationKey_WidgetTextLabelUI) C(kPDFAnnotationKey_WidgetValue) C(PDFAnnotationHighlightingModeInvert) \
    C(PDFAnnotationHighlightingModeNone) C(PDFAnnotationHighlightingModeOutline) C(PDFAnnotationHighlightingModePush) C(PDFAnnotationKeyAction) \
    C(PDFAnnotationKeyAdditionalActions) C(PDFAnnotationKeyAppearanceDictionary) C(PDFAnnotationKeyAppearanceState) C(PDFAnnotationKeyBorder) \
    C(PDFAnnotationKeyBorderStyle) C(PDFAnnotationKeyColor) C(PDFAnnotationKeyContents) C(PDFAnnotationKeyDate) C(PDFAnnotationKeyDefaultAppearance) \
    C(PDFAnnotationKeyDestination) C(PDFAnnotationKeyFlags) C(PDFAnnotationKeyHighlightingMode) C(PDFAnnotationKeyIconName) \
    C(PDFAnnotationKeyInklist) C(PDFAnnotationKeyInteriorColor) C(PDFAnnotationKeyLineEndingStyles) C(PDFAnnotationKeyLinePoints) \
    C(PDFAnnotationKeyName) C(PDFAnnotationKeyOpen) C(PDFAnnotationKeyPage) C(PDFAnnotationKeyParent) C(PDFAnnotationKeyPopup) \
    C(PDFAnnotationKeyQuadding) C(PDFAnnotationKeyQuadPoints) C(PDFAnnotationKeyRect) C(PDFAnnotationKeySubtype) C(PDFAnnotationKeyTextLabel) \
    C(PDFAnnotationKeyWidgetAppearanceDictionary) C(PDFAnnotationKeyWidgetBackgroundColor) C(PDFAnnotationKeyWidgetBorderColor) \
    C(PDFAnnotationKeyWidgetCaption) C(PDFAnnotationKeyWidgetDefaultValue) C(PDFAnnotationKeyWidgetDownCaption) C(PDFAnnotationKeyWidgetFieldFlags) \
    C(PDFAnnotationKeyWidgetFieldType) C(PDFAnnotationKeyWidgetMaxLen) C(PDFAnnotationKeyWidgetOptions) C(PDFAnnotationKeyWidgetRolloverCaption) \
    C(PDFAnnotationKeyWidgetRotation) C(PDFAnnotationKeyWidgetTextLabelUI) C(PDFAnnotationKeyWidgetValue) C(PDFAnnotationLineEndingStyleCircle) \
    C(PDFAnnotationLineEndingStyleClosedArrow) C(PDFAnnotationLineEndingStyleDiamond) C(PDFAnnotationLineEndingStyleNone) \
    C(PDFAnnotationLineEndingStyleOpenArrow) C(PDFAnnotationLineEndingStyleSquare) C(PDFAnnotationSubtypeCircle) C(PDFAnnotationSubtypeFreeText) \
    C(PDFAnnotationSubtypeHighlight) C(PDFAnnotationSubtypeInk) C(PDFAnnotationSubtypeLine) C(PDFAnnotationSubtypeLink) C(PDFAnnotationSubtypePopup) \
    C(PDFAnnotationSubtypeSquare) C(PDFAnnotationSubtypeStamp) C(PDFAnnotationSubtypeStrikeOut) C(PDFAnnotationSubtypeText) \
    C(PDFAnnotationSubtypeUnderline) C(PDFAnnotationSubtypeWidget) C(PDFAnnotationTextIconTypeComment) C(PDFAnnotationTextIconTypeHelp) \
    C(PDFAnnotationTextIconTypeInsert) C(PDFAnnotationTextIconTypeKey) C(PDFAnnotationTextIconTypeNewParagraph) C(PDFAnnotationTextIconTypeNote) \
    C(PDFAnnotationTextIconTypeParagraph) C(PDFAnnotationWidgetSubtypeButton) C(PDFAnnotationWidgetSubtypeChoice) \
    C(PDFAnnotationWidgetSubtypeSignature) C(PDFAnnotationWidgetSubtypeText) C(PDFAppearanceCharacteristicsKeyBackgroundColor) \
    C(PDFAppearanceCharacteristicsKeyBorderColor) C(PDFAppearanceCharacteristicsKeyCaption) C(PDFAppearanceCharacteristicsKeyDownCaption) \
    C(PDFAppearanceCharacteristicsKeyRolloverCaption) C(PDFAppearanceCharacteristicsKeyRotation) C(PDFBorderKeyDashPattern) C(PDFBorderKeyLineWidth) \
    C(PDFBorderKeyStyle) C(PDFDocumentAccessPermissionsOption) C(PDFDocumentAuthorAttribute) C(PDFDocumentBurnInAnnotationsOption) \
    C(PDFDocumentCreationDateAttribute) C(PDFDocumentCreatorAttribute) C(PDFDocumentFoundSelectionKey) C(PDFDocumentKeywordsAttribute) \
    C(PDFDocumentModificationDateAttribute) C(PDFDocumentOptimizeImagesForScreenOption) C(PDFDocumentOwnerPasswordOption) C(PDFDocumentPageIndexKey) \
    C(PDFDocumentProducerAttribute) C(PDFDocumentSaveImagesAsJPEGOption) C(PDFDocumentSaveTextFromOCROption) C(PDFDocumentSubjectAttribute) \
    C(PDFDocumentTitleAttribute) C(PDFDocumentUserPasswordOption) C(PDFPageImageInitializationOptionCompressionQuality) \
    C(PDFPageImageInitializationOptionMediaBox) C(PDFPageImageInitializationOptionRotation) C(PDFPageImageInitializationOptionUpscaleIfSmaller) \
    C(PDFThumbnailViewDocumentEditedNotification)

/* The user's name is what new markup is signed with: it's compared, never printed. */
static NSString *Text(NSString *s)
{
    NSString *user = NSFullUserName();
    if (user.length) s = [s stringByReplacingOccurrencesOfString:user withString:@"USER"];
    return [s stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
}

static NSString *Colour(NSColor *c)
{
    if (!c) return @"none";
    if (c.colorSpace.colorSpaceModel == NSColorSpaceModelCMYK) return [NSString stringWithFormat:@"cmyk %.1f %.1f %.1f %.1f", c.cyanComponent, c.magentaComponent, c.yellowComponent, c.blackComponent];
    NSColor *rgb = [c colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    return [NSString stringWithFormat:@"%@%ld a%.1f", c.colorSpace.colorSpaceModel == NSColorSpaceModelGray ? @"gray" : @"rgb",
            (long)lround(rgb.redComponent * 9) * 100 + lround(rgb.greenComponent * 9) * 10 + lround(rgb.blueComponent * 9), c.alphaComponent];
}

static NSString *Show(id o)
{
    if (!o) return @"nil";
    if ([o isKindOfClass:NSDictionary.class]) {
        NSMutableArray *a = [NSMutableArray array];
        for (id k in [[o allKeys] sortedArrayUsingSelector:@selector(compare:)]) [a addObject:[NSString stringWithFormat:@"%@=%@", k, Show(o[k])]];
        return [NSString stringWithFormat:@"{%@}", [a componentsJoinedByString:@"; "]];
    }
    if ([o isKindOfClass:NSArray.class]) {
        NSMutableArray *a = [NSMutableArray array];
        for (id v in o) [a addObject:Show(v)];
        return [NSString stringWithFormat:@"[%@]", [a componentsJoinedByString:@", "]];
    }
    if ([o isKindOfClass:NSColor.class]) return Colour(o);
    if ([o isKindOfClass:NSDate.class]) return fabs([o timeIntervalSinceNow]) < 600 ? @"now" : [NSString stringWithFormat:@"date %.0f", [o timeIntervalSince1970]];
    if ([o isKindOfClass:NSUUID.class]) return @"uuid";
    if ([o isKindOfClass:PDFBorder.class]) return Show([o borderKeyValues]);
    if ([o isKindOfClass:PDFAppearanceCharacteristics.class]) return Show([o appearanceCharacteristicsKeyValues]);
    if ([o isKindOfClass:NSFont.class]) {
        NSDictionary *own = @{ @"LiberationSans": @"Helvetica", @"LiberationSerif": @"Times-Roman", @"LiberationMono": @"Courier" }; /* Finch's */
        return [NSString stringWithFormat:@"%@ %g", own[[o fontName]] ?: [o fontName], [o pointSize]];
    }
    if ([o isKindOfClass:PDFAnnotation.class]) return [NSString stringWithFormat:@"<%@>", [(PDFAnnotation *)o type]];
    if ([o isKindOfClass:NSBezierPath.class]) return [NSString stringWithFormat:@"path %ld %@", (long)[o elementCount], NSStringFromRect([o controlPointBounds])];
    if ([o isKindOfClass:NSValue.class] && ![o isKindOfClass:NSNumber.class]) return !strcmp([o objCType], @encode(NSRect)) ? NSStringFromRect([o rectValue]) : NSStringFromPoint([o pointValue]);
    return Text([o description]);
}

/* The keys of an annotation, but for what the two disagree about on purpose (see docs/design/PDFKIT.md). */
static void Keys(NSString *what, PDFAnnotation *a) { P(@"%@: %@", what, Show(a.annotationKeyValues)); }

static PDFAnnotation *Make(NSString *type) { return [[PDFAnnotation alloc] initWithBounds:NSMakeRect(10, 20, 30, 40) forType:type withProperties:nil]; }
static PDFAnnotation *Sized(NSString *type, CGFloat w, CGFloat h) { return [[PDFAnnotation alloc] initWithBounds:NSMakeRect(0, 0, w, h) forType:type withProperties:nil]; }
static PDFAnnotation *Field(NSString *kind, CGFloat w, CGFloat h) { PDFAnnotation *a = Sized(@"Widget", w, h); a.widgetFieldType = kind; return a; }

#pragma mark Drawing, summed up

/* Where ink is, how much and what colour on average: coarse enough for two rasterisers. */
static BOOL coarse;
static void Drawn(NSString *what, int w, int h, void (^draw)(CGContextRef))
{
    enum { S = 4 };
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, w * S, h * S, 8, w * S * 4, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    CGContextSetRGBFillColor(c, 1, 1, 1, 1); CGContextFillRect(c, CGRectMake(0, 0, w * S, h * S));
    CGContextScaleCTM(c, S, S);
    draw(c);
    const unsigned char *d = CGBitmapContextGetData(c);
    int x0 = w * S, y0 = h * S, x1 = -1, y1 = -1; double sum[3] = { 0 }, ink = 0;
    for (int y = 0; y < h * S; y++) for (int x = 0; x < w * S; x++) {
        const unsigned char *q = d + (h * S - 1 - y) * w * S * 4 + x * 4;
        if (q[0] > 200 && q[1] > 200 && q[2] > 200) continue;
        x0 = MIN(x0, x); x1 = MAX(x1, x); y0 = MIN(y0, y); y1 = MAX(y1, y); ink++;
        for (int i = 0; i < 3; i++) sum[i] += q[i];
    }
    CGContextRelease(c);
    if (!ink) { P(@"%@: nothing", what); return; }
    if (coarse) { P(@"%@: %ld,%ld to %ld,%ld", what, (long)(x0 / 48.0), lround(y0 / 32.0), lround((x1 + 1) / 32.0), lround((y1 + 1) / 32.0)); return; }
    P(@"%@: %.0f,%.0f to %.0f,%.0f, %ld0%% of it, colour %ld%ld%ld", what, x0 / (double)S, y0 / (double)S, (x1 + 1) / (double)S, (y1 + 1) / (double)S,
      lround(10 * ink / ((x1 + 1 - x0) * (y1 + 1 - y0))), lround(sum[0] / ink / 85), lround(sum[1] / ink / 85), lround(sum[2] / ink / 85));
}
static void DrawnAnnotation(NSString *what, PDFAnnotation *a)
{
    NSRect b = a.bounds;
    Drawn(what, (int)NSMaxX(b) + 10, (int)NSMaxY(b) + 10, ^(CGContextRef c) { [a drawWithBox:kPDFDisplayBoxMediaBox inContext:c]; });
}
/* Text: about where it is, as the fonts aren't the same. */
static void DrawnText(NSString *what, PDFAnnotation *a) { coarse = YES; DrawnAnnotation(what, a); coarse = NO; }
static void DrawnPage(NSString *what, PDFPage *p, PDFDisplayBox box) { Drawn(what, 300, 300, ^(CGContextRef c) { [p drawWithBox:box toContext:c]; }); }

#pragma mark Files

/* A page 200 by 300 with a blue rectangle, and maybe a crop box. */
static PDFDocument *Document(CGRect crop, int pages)
{
    NSMutableData *data = [NSMutableData data];
    CGRect media = CGRectMake(0, 0, 200, 300);
    CGDataConsumerRef consumer = CGDataConsumerCreateWithCFData((__bridge CFMutableDataRef)data);
    CGContextRef c = CGPDFContextCreate(consumer, &media, NULL);
    CGDataConsumerRelease(consumer);
    NSDictionary *info = CGRectIsEmpty(crop) ? nil : @{ (id)kCGPDFContextCropBox: [NSData dataWithBytes:&crop length:sizeof crop] };
    for (int i = 0; i < pages; i++) {
        CGPDFContextBeginPage(c, (__bridge CFDictionaryRef)info);
        CGContextSetRGBFillColor(c, 0, 0, 1, 1); CGContextFillRect(c, CGRectMake(30, 60, 10, 20));
        CGPDFContextEndPage(c);
    }
    CGPDFContextClose(c); CGContextRelease(c);
    return [[PDFDocument alloc] initWithData:data];
}
static PDFDocument *Saved(PDFDocument *d, NSDictionary *options)
{
    NSData *data = options ? [d dataRepresentationWithOptions:options] : d.dataRepresentation;
    return data ? [[PDFDocument alloc] initWithData:data] : nil;
}

/* A file written by hand, with what other programs put in theirs. */
static NSData *ByHand(void)
{
    NSArray *annotations = @[
        @"/Subtype/Square/Rect[10 10 40 40]",
        @"/Subtype/Square/Rect[90 40 50 10]/Border[0 0 2 [3 1]]/C[0 0 0 1]/F 2/IC[1 0 0]/Contents(sq)/NM(id1)/M(D:20200102030405+01'00')",
        @"/Subtype/Circle/Rect[100 10 140 40]/BS<</W 4/S/D/D[2]>>/C[0.5]/T(Someone)/Subj(Subject)",
        @"/Subtype/Line/Rect[150 10 190 40]/L[155 15 185 35]/LE[/Butt/ClosedArrow]",
        @"/Subtype/Highlight/Rect[10 50 40 60]/C[]",
        @"/Subtype/Highlight/Rect[50 50 90 60]/QuadPoints[50 60 90 60 50 50 90 50 50 50 60 50 50 40 60 40]/C[1 .9 0]",
        @"/Subtype/Ink/Rect[100 50 140 60]/InkList[[100 50 120 60 140 50][101 51 102 52]]",
        @"/Subtype/Text/Rect[10 70 40 100]/Name/Key/Open true/Contents(t)/Popup 28 0 R",
        @"/Subtype/Popup/Rect[50 70 90 100]/Parent 27 0 R/Open true",
        @"/Subtype/Text/Rect[100 70 120 90]/Name/Star",
        @"/Subtype/FreeText/Rect[10 110 60 140]/DA(0 0 1 rg /Helv 9 Tf)/Q 2/Contents(\\376\\377\\000h\\000\\351)",
        @"/Subtype/Stamp/Rect[70 110 100 140]/Name/Draft/AP<</N 10 0 R>>",
        @"/Subtype/Link/Rect[10 150 40 160]/A<</S/URI/URI(http://e.x/)>>/H/P",
        @"/Subtype/Link/Rect[50 150 80 160]/Dest[2 0 R/XYZ 5 6 2]",
        @"/Subtype/Link/Rect[90 150 120 160]/Dest[2 0 R/FitH 77]",
        @"/Subtype/Link/Rect[130 150 160 160]/A<</S/GoTo/D(nd)>>",
        @"/Subtype/Link/Rect[10 165 40 175]/A<</S/GoTo/D[2 0 R/Fit]>>",
        @"/Subtype/Link/Rect[130 165 160 175]/A<</S/Named/N/NextPage>>",
        @"/Subtype/Widget/Rect[10 180 60 195]/FT/Tx/T(plain)/V(hello)/DA(/Helv 0 Tf 0 g)/MK<</BC[1 0 0]/BG[1 1 0]/R 90>>",
        @"/Subtype/Widget/Rect[70 180 100 195]/Parent 11 0 R/AP<</N<</On 10 0 R/Off 13 0 R>>>>/AS/On",
        @"/Subtype/Widget/Rect[110 180 140 195]/Parent 11 0 R/AP<</N<</Two 10 0 R/Off 13 0 R>>>>/AS/Off",
        @"/Subtype/Widget/Rect[150 180 190 195]/FT/Ch/T(combo)/Ff 131072/Opt[(a)(b)]/V(b)/DV(a)",
        @"/Subtype/Widget/Rect[150 200 190 215]/FT/Sig/T(sig)",
        @"/Subtype/Widget/Rect[10 200 60 215]/Parent 12 0 R/T(child)",
        @"/Subtype/Polygon/Rect[10 220 60 235]/Vertices[10 220 20 230 30 220]/C[1 0 0]",
        @"/Rect[100 220 120 235]",
        @"/Subtype/Widget/Rect[70 200 90 215]/FT/Btn/T(cb)/V/Yes/AS/Yes/AP<</N<</Yes 10 0 R>>>>",
        @"/Subtype/Widget/Rect[100 200 140 215]/FT/Btn/Ff 65536/T(pb)/MK<</CA(Press)>>/A<</S/ResetForm/Fields[(plain)]/Flags 1>>" ];
    NSMutableDictionary *objects = [NSMutableDictionary dictionary];
    NSMutableString *list = [NSMutableString string];
    for (NSUInteger i = 0; i < annotations.count; i++) {
        objects[@(20 + i)] = [NSString stringWithFormat:@"<</Type/Annot%@>>", annotations[i]];
        [list appendFormat:@"%lu 0 R ", 20 + i];
    }
    objects[@1] = @"<</Type/Catalog/Pages 3 0 R/AcroForm<</Fields[38 0 R 11 0 R 41 0 R 42 0 R 12 0 R 46 0 R 47 0 R]>>/Names<</Dests<</Names[(nd)[2 0 R/XYZ 9 8 0]]>>>>/PageLabels<</Nums[0<</S/r/St 3/P(p-)>>]>>/Outlines 5 0 R>>";
    objects[@2] = [NSString stringWithFormat:@"<</Type/Page/Parent 3 0 R/Annots[%@]/Contents 4 0 R/Resources<<>>>>", list];
    objects[@3] = @"<</Type/Pages/Kids[2 0 R]/Count 1/MediaBox[0 0 200 250]>>";
    objects[@4] = @"<</Length 27>>\nstream\n0 0 1 rg 0 0 5 5 re f     \nendstream";
    objects[@5] = @"<</Type/Outlines/First 6 0 R/Last 7 0 R/Count 3>>";
    objects[@6] = @"<</Title(One)/Parent 5 0 R/Next 7 0 R/Dest[2 0 R/XYZ 1 2 0]/First 8 0 R/Last 8 0 R/Count 1>>";
    objects[@7] = @"<</Title(Two)/Parent 5 0 R/Prev 6 0 R/A<</S/URI/URI(http://two/)>>/First 9 0 R/Last 9 0 R/Count -1>>";
    objects[@8] = @"<</Title(One one)/Parent 6 0 R/A<</S/Named/N/LastPage>>>>";
    objects[@9] = @"<</Title(Two one)/Parent 7 0 R/Dest(nd)>>";
    NSString *form = @"0 1 0 rg 0 0 10 10 re f 1 0 0 rg 0 0 5 5 re f";
    objects[@10] = [NSString stringWithFormat:@"<</Type/XObject/Subtype/Form/BBox[0 0 10 10]/Length %lu>>\nstream\n%@\nendstream", form.length, form];
    objects[@11] = @"<</FT/Btn/Ff 49152/T(group)/V/On/Kids[39 0 R 40 0 R]>>";
    objects[@12] = @"<</FT/Tx/T(parent)/V(inh)/Ff 4096/MaxLen 7/Kids[43 0 R]>>";
    objects[@13] = @"<</Type/XObject/Subtype/Form/BBox[0 0 10 10]/Length 21>>\nstream\n0 0 1 rg 0 0 5 5 re f\nendstream";
    NSMutableData *file = [NSMutableData dataWithBytes:"%PDF-1.7\n" length:9];
    NSMutableString *table = [NSMutableString string];
    NSUInteger count = 20 + annotations.count;
    for (NSUInteger i = 1; i < count; i++) {
        if (!objects[@(i)]) { [table appendString:@"0000000000 00000 f \n"]; continue; }
        [table appendFormat:@"%010lu 00000 n \n", file.length];
        [file appendData:[[NSString stringWithFormat:@"%lu 0 obj\n%@\nendobj\n", i, objects[@(i)]] dataUsingEncoding:NSISOLatin1StringEncoding]];
    }
    [file appendData:[[NSString stringWithFormat:@"xref\n0 %lu\n0000000000 65535 f \n%@trailer\n<</Size %lu/Root 1 0 R>>\nstartxref\n%lu\n%%%%EOF\n", count, table, count, file.length]
        dataUsingEncoding:NSISOLatin1StringEncoding]];
    return file;
}

#pragma mark Pages and annotations that draw themselves

@interface DrawnPageClass : PDFPage @end
@implementation DrawnPageClass
- (void)drawWithBox:(PDFDisplayBox)box toContext:(CGContextRef)c
{
    [super drawWithBox:box toContext:c];
    CGContextSaveGState(c); CGContextSetRGBFillColor(c, 1, 0, 0, 1); CGContextFillRect(c, CGRectMake(50, 50, 20, 20)); CGContextRestoreGState(c);
}
@end
@interface DrawnAnnotationClass : PDFAnnotation @end
@implementation DrawnAnnotationClass
- (void)drawWithBox:(PDFDisplayBox)box inContext:(CGContextRef)c { CGContextSetRGBFillColor(c, 0, 1, 0, 1); CGContextFillRect(c, self.bounds); }
@end
@interface Delegate : NSObject <PDFDocumentDelegate> @end
@implementation Delegate
- (Class)classForPage { return DrawnPageClass.class; }
- (Class)classForAnnotationType:(NSString *)type { P(@"class for %@", type); return DrawnAnnotationClass.class; }
@end

/* Apple's forgets the pages' labels when it saves: the actions name them. */
static void Outline(PDFOutline *o, int depth, BOOL labels)
{
    for (NSUInteger i = 0; i < o.numberOfChildren; i++) {
        PDFOutline *item = [o childAtIndex:i];
        P(@"%*s%@: open %d index %lu, %@, %@", depth * 2, "", item.label, item.isOpen, item.index, Show(item.destination), labels || !item.destination ? Show(item.action) : @"");
        Outline(item, depth + 1, labels);
    }
}

static void Properties(PDFAnnotation *a)
{
    P(@"  %d%d stream %d; %@; %@; %@; font %@ %@; %@ %ld %@ state %ld %@; %@ %@; %@ %@; tip %@; quads %lu paths %lu; popup %@", a.shouldDisplay, a.shouldPrint, a.hasAppearanceStream, Show(a.action),
      Show(a.destination), a.URL, Show(a.font), Colour(a.fontColor), a.widgetFieldType, (long)a.widgetControlType, Show(a.widgetStringValue), (long)a.buttonWidgetState, a.buttonWidgetStateString,
      Show(a.choices), Show(a.values), a.caption, Colour(a.backgroundColor), Show([a performSelector:@selector(toolTip)]), a.quadrilateralPoints.count, a.paths.count, Show(a.popup));
}

int main(void)
{
    setvbuf(stdout, NULL, _IONBF, 0);
    @autoreleasepool {
        Dl_info info;
        dladdr((__bridge void *)PDFAnnotation.class, &info);
        fprintf(stderr, "PDFKit from %s\n", info.dli_fname);

        puts("== constants");
#define C(name) P(@"%s %@", #name, name);
        CONSTANTS
        P(@"%d", kPDFDestinationUnspecifiedValue == FLT_MAX);

        puts("== new annotations");
        for (NSString *type in @[@"Text", @"Link", @"FreeText", @"Line", @"Square", @"Circle", @"Highlight", @"Underline", @"StrikeOut", @"Ink", @"Stamp", @"Popup", @"Widget", @"Bogus"]) {
            PDFAnnotation *a = Make(type);
            P(@"%@ | %@", a.type, a);
            Keys(@" ", a); Properties(a);
        }
        P(@"%@ %@", Show(Make(PDFAnnotationSubtypeSquare)), Make(@"Text").popup);
        Keys(@"plain", [PDFAnnotation new]);
        Keys(@"with", [[PDFAnnotation alloc] initWithBounds:NSMakeRect(1, 2, 3, 4) forType:@"Square" withProperties:@{ @"/Contents": @"c", @"C": NSColor.redColor, @"/Rect": [NSValue valueWithRect:NSMakeRect(5, 6, 7, 8)] }]);

        puts("== older classes");
        for (NSString *name in @[@"Square", @"Circle", @"Line", @"Ink", @"FreeText", @"Markup", @"Text", @"Link", @"Stamp", @"Popup", @"ButtonWidget", @"ChoiceWidget", @"TextWidget"]) {
            Class class = NSClassFromString([@"PDFAnnotation" stringByAppendingString:name]);
            PDFAnnotation *a = [[class alloc] initWithBounds:NSMakeRect(1, 2, 30, 40)];
            P(@"%@ is a %@", class, [class superclass]); Keys(@" ", a);
        }

        puts("== properties");
        PDFAnnotation *a = Make(@"FreeText");
        a.font = [NSFont fontWithName:@"Times-Roman" size:18]; a.alignment = NSTextAlignmentCenter; a.fontColor = [NSColor colorWithCalibratedRed:1 green:0 blue:0 alpha:1]; Keys(@"text", a);
        a.fontColor = nil; a.font = nil; a.alignment = NSTextAlignmentJustified; Keys(@"none", a);
        a.contents = @"héllo"; a.userName = nil; a.modificationDate = [NSDate dateWithTimeIntervalSince1970:1e9]; a.shouldPrint = NO; a.shouldDisplay = NO; Keys(@"more", a);
        a = Make(@"Line");
        a.startPoint = NSMakePoint(1, 2); a.endPoint = NSMakePoint(20, 30); a.startLineStyle = kPDFLineStyleCircle; a.endLineStyle = kPDFLineStyleOpenArrow; a.interiorColor = NSColor.greenColor; Keys(@"line", a);
        a.bounds = NSMakeRect(100, 200, 50, 60); Keys(@"moved", a); P(@"%@ %@", NSStringFromPoint(a.startPoint), NSStringFromPoint(a.endPoint));
        a.interiorColor = nil; a.border = (PDFBorder *_Nonnull)nil; a.color = (NSColor *_Nonnull)nil; Keys(@"bare", a);
        for (int i = -1; i < 8; i++) P(@"line style %d is %@", i, [PDFAnnotation nameForLineStyle:i]);
        P(@"%ld %ld", (long)[PDFAnnotation lineStyleFromName:@"/Diamond"], (long)[PDFAnnotation lineStyleFromName:@"Diamond"]);
        a = Make(@"Highlight");
        a.bounds = NSMakeRect(20, 20, 10, 10); P(@"quads %@ %@", Show(a.quadrilateralPoints), Show([a valueForAnnotationKey:PDFAnnotationKeyQuadPoints]));
        a.quadrilateralPoints = @[@(NSMakePoint(0, 5)), @(NSMakePoint(5, 5)), @(NSMakePoint(0, 0)), @(NSMakePoint(5, 0))]; P(@"%@", Show([a valueForAnnotationKey:PDFAnnotationKeyQuadPoints]));
        a.markupType = kPDFMarkupTypeUnderline; P(@"%@ %ld", a.type, (long)a.markupType); a.markupType = kPDFMarkupTypeStrikeOut; P(@"%@ %ld", a.type, (long)a.markupType);
        a.quadrilateralPoints = nil; Keys(@"no quads", a);
        a = Make(@"Text");
        for (int i = 0; i < 7; i++) { a.iconType = i; P(@"icon %@ %ld", [a valueForAnnotationKey:PDFAnnotationKeyIconName], (long)a.iconType); }
        @try { a.iconType = 7; puts("7"); } @catch (NSException *e) { P(@"%@", e.name); }
        a.open = YES; a.contents = @"note"; P(@"popup %@ %@", NSStringFromRect(a.popup.bounds), a.popup.type); a.popup = nil; Keys(@"no popup", a);
        a = Make(@"Ink");
        NSBezierPath *path = [NSBezierPath bezierPath]; [path moveToPoint:NSMakePoint(1, 1)]; [path lineToPoint:NSMakePoint(10, 20)];
        [a addBezierPath:path]; P(@"%@ same %d", Show(a.paths), a.paths.firstObject == path); [a removeBezierPath:path]; P(@"%@", Show(a.paths));
        a = Make(@"Stamp"); a.stampName = @"Approved"; P(@"%@", Show([a valueForAnnotationKey:@"Name"]));

        puts("== links and actions");
        PDFDocument *document = Document(CGRectZero, 3);
        PDFPage *page = [document pageAtIndex:1];
        a = Make(@"Link"); [page addAnnotation:a];
        a.URL = [NSURL URLWithString:@"http://a.b/"]; Keys(@"url", a); a.URL = nil; P(@"%@", Show(a.action));
        a.destination = [[PDFDestination alloc] initWithPage:page atPoint:NSMakePoint(3, 4)]; P(@"%@ %@ %@", Show(a.destination), Show(a.action), a.URL); a.destination = nil;
        PDFDestination *there = [[PDFDestination alloc] initWithPage:page atPoint:NSMakePoint(kPDFDestinationUnspecifiedValue, 4)]; there.zoom = 1.5;
        for (PDFAction *action in @[[[PDFActionURL alloc] initWithURL:[NSURL URLWithString:@"http://x"]], [[PDFActionURL alloc] initWithURL:[NSURL fileURLWithPath:@"/a b/x.pdf"]],
                                    [[PDFActionGoTo alloc] initWithDestination:there], [PDFActionResetForm new],
                                    [[PDFActionRemoteGoTo alloc] initWithPageIndex:2 atPoint:NSMakePoint(1, 2) fileURL:[NSURL fileURLWithPath:@"/a/x.pdf"]]]) {
            a.action = action; P(@"%@ | %@ | %@", action.type, Show(a.action), Show([action copy]));
        }
        for (int i = 0; i < 12; i++) if (i != 7 && i < 10) P(@"%@", [[PDFActionNamed alloc] initWithName:i]);
        PDFActionResetForm *reset = [PDFActionResetForm new]; P(@"%@ %d", reset.fields, reset.fieldsIncludedAreCleared);

        puts("== fields");
        a = Make(@"Widget"); a.widgetFieldType = PDFAnnotationWidgetSubtypeText; Keys(@"text", a);
        a.multiline = YES; a.comb = YES; a.readOnly = YES; a.maximumLength = 5; a.widgetStringValue = @"v"; a.widgetDefaultStringValue = @"d"; a.fieldName = @"f"; Keys(@"set", a);
        P(@"%d%d%d%d%d %ld", a.isMultiline, a.hasComb, a.isReadOnly, a.isActivatableTextField, a.isPasswordField, (long)a.maximumLength);
        [a setValue:@8192 forAnnotationKey:PDFAnnotationKeyWidgetFieldFlags]; P(@"password %d", a.isPasswordField);
        a = Make(@"Widget"); a.widgetFieldType = @"Btn"; Keys(@"button", a); a.buttonWidgetState = kPDFWidgetOnState; P(@"%ld %@", (long)a.buttonWidgetState, a.widgetStringValue);
        a.buttonWidgetStateString = @"Choice1"; a.buttonWidgetState = kPDFWidgetOnState; P(@"%ld %@", (long)a.buttonWidgetState, a.widgetStringValue); a.buttonWidgetState = kPDFWidgetOffState; P(@"%ld %@", (long)a.buttonWidgetState, a.widgetStringValue);
        a.widgetControlType = kPDFWidgetRadioButtonControl; a.allowsToggleToOff = NO; a.radiosInUnison = YES; P(@"%ld %d %d %@", (long)a.widgetControlType, a.allowsToggleToOff, a.radiosInUnison, [a valueForAnnotationKey:@"/Ff"]);
        a.widgetControlType = kPDFWidgetPushButtonControl; a.caption = @"Push"; a.backgroundColor = NSColor.redColor; Keys(@"push", a);
        a = Make(@"Widget"); a.widgetFieldType = @"Ch"; a.choices = @[@"One", @"Two"]; P(@"%@ %@ %d", Show(a.choices), Show(a.values), a.isListChoice);
        a.values = @[@"1", @"2"]; a.listChoice = NO; P(@"%@ %@ %d", Show(a.choices), Show(a.values), a.isListChoice); Keys(@"choice", a);
        PDFAppearanceCharacteristics *looks = [PDFAppearanceCharacteristics new]; P(@"%ld %@", (long)looks.controlType, Show(looks));
        looks.backgroundColor = NSColor.redColor; looks.borderColor = NSColor.blueColor; looks.rotation = 45; looks.caption = @"c"; looks.rolloverCaption = @"r"; looks.downCaption = @"d"; P(@"%@", Show([looks copy]));

        puts("== by key");
        NSArray *tries = @[ @[@"/C", @[@1, @0, @0]], @[@"C", @[@0.5]], @[@"/C", @[@1, @2]], @[@"/C", @"red"], @[@"/C", @[]], @[@"/C", @[@0, @1, @0, @0]], @[@"/Contents", @5], @[@"/Contents", @"text"], @[@"/F", @"x"], @[@"/F", @6],
                            @[@"/Rect", @[@1, @2, @3, @4]], @[@"/H", @"/P"], @[@"/H", @"bogus"], @[@"/Q", @"x"], @[@"/Q", @2], @[@"/FT", @"bogus"], @[@"/LE", @[@"Circle", @"/None"]], @[@"/Mine", @"m"], @[@"/Mine", @7],
                            @[@"/Mine", [NSDate date]], @[@"/M", @5], @[@"/M", [NSDate dateWithTimeIntervalSince1970:1e9]], @[@"/T", @"me"], @[@"/T", @3] ];
        a = Make(@"Square");
        for (NSArray *t in tries) { BOOL ok = [a setValue:t[1] forAnnotationKey:t[0]]; NSString *was = Show([a valueForAnnotationKey:t[0]]); P(@"%@ = %@: %d, %@", t[0], Show(t[1]), ok, was); }
        P(@"%d %d %d", [a setBoolean:YES forAnnotationKey:@"/Open"], a.isOpen, [a setRect:NSMakeRect(1, 2, 3, 4) forAnnotationKey:@"/Rect"]);
        [a removeValueForAnnotationKey:@"/C"]; [a removeValueForAnnotationKey:@"Contents"]; P(@"%@ %@", a.color, a.contents); [a removeValueForAnnotationKey:@"/Rect"]; P(@"%@", NSStringFromRect(a.bounds));
        PDFBorder *border = [PDFBorder new]; P(@"%@ %@", border, Show(border)); border.lineWidth = -2; border.style = kPDFBorderStyleDashed; border.dashPattern = @[@3, @2]; P(@"%@ %@", Show(border), Show([border copy]));

        puts("== on pages");
        PDFAnnotation *note = Make(@"Text"); [page addAnnotation:note]; [page addAnnotation:note]; P(@"%@", Show(page.annotations));
        P(@"%@ %@", Show([page annotationAtPoint:NSMakePoint(12, 22)]), Show([page annotationAtPoint:NSMakePoint(190, 290)]));
        note.shouldDisplay = NO; P(@"%@", Show([page annotationAtPoint:NSMakePoint(12, 22)])); [page removeAnnotation:note]; P(@"%@ %d", Show(page.annotations), note.page == nil);
        PDFAnnotation *twin = [[[PDFAnnotationText alloc] initWithBounds:NSMakeRect(0, 0, 9, 9)] copy]; P(@"%@ %@ %d", twin.class, twin.type, twin.popup != nil);
        note.contents = @"kept"; twin = [NSUnarchiver unarchiveObjectWithData:[NSArchiver archivedDataWithRootObject:@1]] ? [NSKeyedUnarchiver unarchiveTopLevelObjectWithData:[NSKeyedArchiver archivedDataWithRootObject:note requiringSecureCoding:NO error:nil] error:nil] : nil;
        P(@"%@ %@ %@", twin.type, twin.contents, NSStringFromRect(twin.bounds));

        puts("== drawing");
        for (NSString *type in @[@"Square", @"Circle"]) {
            a = Make(type); DrawnAnnotation(type, a); a.interiorColor = NSColor.greenColor; a.color = NSColor.redColor; border = [PDFBorder new]; border.lineWidth = 5; a.border = border; DrawnAnnotation(@"thick", a);
            border.style = kPDFBorderStyleDashed; border.dashPattern = @[@6, @6]; DrawnAnnotation(@"dashed", a); a.border = nil; DrawnAnnotation(@"no border", a);
        }
        for (NSString *type in @[@"Highlight", @"Underline", @"StrikeOut", @"Stamp", @"Link", @"Popup", @"Text", @"FreeText"]) { a = Make(type); a.color = NSColor.blueColor; DrawnAnnotation(type, a); }
        for (int i = 0; i < 7; i++) { a = Sized(@"Text", 24, 24); a.iconType = i; a.color = NSColor.yellowColor; DrawnAnnotation([NSString stringWithFormat:@"icon %d", i], a); }
        for (int i = 0; i < 6; i++) { a = [[PDFAnnotation alloc] initWithBounds:NSMakeRect(0, 0, 100, 30) forType:@"Line" withProperties:nil]; border = [PDFBorder new]; border.lineWidth = 3; a.border = border;
            a.startPoint = NSMakePoint(20, 15); a.endPoint = NSMakePoint(80, 15); a.endLineStyle = i; a.startLineStyle = i; DrawnAnnotation([NSString stringWithFormat:@"line end %d", i], a); }
        a = Make(@"Ink"); path = [NSBezierPath bezierPath]; [path moveToPoint:NSMakePoint(5, 5)]; [path lineToPoint:NSMakePoint(25, 35)]; [a addBezierPath:path]; border = [PDFBorder new]; border.lineWidth = 4; a.border = border; DrawnAnnotation(@"ink", a);
        a = Sized(@"FreeText", 120, 40); a.color = NSColor.clearColor; a.font = [NSFont fontWithName:@"Helvetica" size:12]; a.contents = @"HHHHHH HHHHHH HHHHHH HHHHH";
        for (int i = 0; i < 3; i++) { a.alignment = (NSTextAlignment[]){ NSTextAlignmentLeft, NSTextAlignmentCenter, NSTextAlignmentRight }[i]; DrawnText(@"text", a); }
        a = Field(@"Tx", 120, 24); a.font = [NSFont fontWithName:@"Helvetica" size:12]; a.widgetStringValue = @"HHHHH"; DrawnText(@"field", a); a.alignment = NSTextAlignmentRight; DrawnText(@"right", a);
        looks = [PDFAppearanceCharacteristics new]; looks.backgroundColor = NSColor.yellowColor; looks.borderColor = NSColor.redColor; [a setValue:looks forAnnotationKey:@"/MK"]; DrawnText(@"framed", a);
        a = Field(@"Tx", 60, 60); a.font = [NSFont fontWithName:@"Helvetica" size:12]; a.multiline = YES; a.widgetStringValue = @"HHHHH HHHHH"; DrawnText(@"lines", a);
        for (int i = 0; i < 3; i++) for (int on = 0; on < 2; on++) { a = Field(@"Btn", 30, 40); a.widgetControlType = i; a.buttonWidgetState = on; DrawnAnnotation([NSString stringWithFormat:@"button %d %d", i, on], a); }
        a = Field(@"Btn", 60, 20); a.font = [NSFont fontWithName:@"Helvetica" size:12]; a.widgetControlType = kPDFWidgetPushButtonControl; a.caption = @"HHH"; a.backgroundColor = nil; DrawnText(@"caption", a); a.highlighted = YES; DrawnText(@"pressed", a);
        a = Field(@"Ch", 100, 50); a.font = [NSFont fontWithName:@"Helvetica" size:12]; a.choices = @[@"HHH", @"HHH"]; a.widgetStringValue = @"HHH"; DrawnText(@"list", a); a.listChoice = NO; DrawnText(@"menu", a);

        puts("== boxes and turns");
        document = Document(CGRectMake(20, 40, 100, 150), 1); page = [document pageAtIndex:0];
        a = [[PDFAnnotation alloc] initWithBounds:NSMakeRect(60, 80, 30, 30) forType:@"Square" withProperties:nil]; a.interiorColor = NSColor.redColor; [page addAnnotation:a];
        for (int turn = 0; turn < 360; turn += 90) {
            page.rotation = turn;
            for (int box = 0; box < 2; box++) { CGAffineTransform t = [page transformForBox:box]; P(@"%d box %d: %.0f %.0f %.0f %.0f %.0f %.0f", turn, box, t.a + 0, t.b + 0, t.c + 0, t.d + 0, t.tx + 0, t.ty + 0); DrawnPage(@"page", page, box); }
            P(@"thumbnail %@", NSStringFromSize([page thumbnailOfSize:NSMakeSize(50, 50) forBox:kPDFDisplayBoxCropBox].size));
        }
        page.rotation = 90; DrawnPage(@"turned, saved", [Saved(document, nil) pageAtIndex:0], 1);
        [page setBounds:NSMakeRect(0, 0, 50, 50) forBox:kPDFDisplayBoxTrimBox]; P(@"%@ %@ %@", NSStringFromRect([page boundsForBox:0]), NSStringFromRect([page boundsForBox:3]), NSStringFromRect([page boundsForBox:4]));
        page.displaysAnnotations = NO; DrawnPage(@"without annotations", page, 0);
        NSBitmapImageRep *bits = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:200 pixelsHigh:100 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
        for (int i = 0; i < 200 * 100; i++) memcpy(bits.bitmapData + i * 4, "\xff\0\0\xff", 4);
        NSImage *image = [[NSImage alloc] initWithSize:NSMakeSize(100, 50)]; bits.size = image.size; [image addRepresentation:bits];
        NSValue *large = [NSValue valueWithRect:NSMakeRect(0, 0, 250, 250)], *small = [NSValue valueWithRect:NSMakeRect(0, 0, 50, 60)];
        for (NSDictionary *o in @[@{}, @{ PDFPageImageInitializationOptionMediaBox: large }, @{ PDFPageImageInitializationOptionMediaBox: large, PDFPageImageInitializationOptionUpscaleIfSmaller: @YES },
                                  @{ PDFPageImageInitializationOptionMediaBox: small }, @{ PDFPageImageInitializationOptionRotation: @90 }]) {
            page = [[PDFPage alloc] initWithImage:image options:o]; P(@"%@ %ld %d", NSStringFromRect([page boundsForBox:0]), (long)page.rotation, page.pageRef != NULL); DrawnPage(@"image", page, 0);
        }
        @try { page = [[PDFPage alloc] initWithImage:image options:@{ PDFPageImageInitializationOptionRotation: @45 }]; puts("45"); } @catch (NSException *e) { P(@"%@", e.name); }

        puts("== saved");
        document = Document(CGRectZero, 2); page = [document pageAtIndex:0];
        NSDate *then = [NSDate dateWithTimeIntervalSince1970:1e9];
        int n = 0;
        for (NSString *type in @[@"Text", @"FreeText", @"Square", @"Circle", @"Highlight", @"Underline", @"StrikeOut", @"Ink", @"Stamp", @"Link", @"Widget", @"Widget", @"Widget", @"Widget", @"Widget", @"Widget"]) {
            a = [[PDFAnnotation alloc] initWithBounds:NSMakeRect(5 + n % 4 * 45, 10 + n / 4 * 60, 40, 50) forType:type withProperties:nil]; a.modificationDate = then;
            if (n == 0) { a.contents = @"note"; a.popup.modificationDate = then; }
            if (n == 1) { a.contents = @"free"; a.font = [NSFont fontWithName:@"Times-Roman" size:18]; a.alignment = NSTextAlignmentRight; }
            if (n == 2) { border = [PDFBorder new]; border.lineWidth = 3; border.style = kPDFBorderStyleDashed; border.dashPattern = @[@3, @2]; a.border = border; a.interiorColor = NSColor.blueColor; [a setValue:@"mine" forAnnotationKey:@"/Mine"]; }
            if (n == 7) [a addBezierPath:path];
            if (n == 8) a.stampName = @"Approved";
            if (n == 9) a.URL = [NSURL URLWithString:@"https://example.com/x"];
            if (n >= 10) a.widgetFieldType = n == 10 ? @"Tx" : n == 15 ? @"Ch" : @"Btn";
            if (n == 10) { a.fieldName = @"name"; a.widgetStringValue = @"val"; a.maximumLength = 12; a.font = [NSFont fontWithName:@"Courier" size:10]; a.backgroundColor = NSColor.yellowColor; }
            if (n == 11) { a.fieldName = @"check"; a.buttonWidgetState = kPDFWidgetOnState; }
            if (n == 12 || n == 13) { a.widgetControlType = kPDFWidgetRadioButtonControl; a.fieldName = @"radio"; a.buttonWidgetStateString = n == 12 ? @"A" : @"B"; }
            if (n == 14) { a.widgetControlType = kPDFWidgetPushButtonControl; a.fieldName = @"push"; reset = [PDFActionResetForm new]; reset.fields = @[@"name"]; reset.fieldsIncludedAreCleared = NO; a.action = reset; }
            if (n == 15) { a.fieldName = @"choice"; a.choices = @[@"One", @"Two"]; a.widgetStringValue = @"Two"; }
            [page addAnnotation:a]; n++;
            if (n == 14) a.buttonWidgetState = kPDFWidgetOnState;
        }
        a = Make(@"Link"); a.modificationDate = then; a.bounds = NSMakeRect(5, 250, 20, 20); there = [[PDFDestination alloc] initWithPage:[document pageAtIndex:1] atPoint:NSMakePoint(3, 4)]; a.action = [[PDFActionGoTo alloc] initWithDestination:there]; [page addAnnotation:a];
        a = Make(@"Link"); a.modificationDate = then; a.bounds = NSMakeRect(35, 250, 20, 20); a.action = [[PDFActionNamed alloc] initWithName:kPDFActionNamedFirstPage]; [page addAnnotation:a];
        PDFOutline *root = [PDFOutline new], *item = [PDFOutline new]; item.label = @"Second"; item.destination = there; [root insertChild:item atIndex:0]; document.outlineRoot = root;
        PDFOutline *below = [PDFOutline new]; below.label = @"Web"; below.action = [[PDFActionURL alloc] initWithURL:[NSURL URLWithString:@"http://w/"]]; [item insertChild:below atIndex:0]; item.isOpen = NO;
        document.documentAttributes = @{ PDFDocumentTitleAttribute: @"Títle", PDFDocumentAuthorAttribute: @"Someone", PDFDocumentKeywordsAttribute: @[@"a", @"b"] };
        PDFDocument *again = Saved(document, nil);
        for (PDFAnnotation *b in [again pageAtIndex:0].annotations) {
            NSMutableDictionary *values = [b.annotationKeyValues mutableCopy];
            [values removeObjectForKey:@"/M"];
            if ([b.type isEqualToString:@"Link"]) [values removeObjectsForKeys:@[@"/Dest", @"/A"]];
            P(@"%@: %@", b.type, Show(values)); Properties(b);
        }
        DrawnPage(@"saved page", [again pageAtIndex:0], 0);
        Outline(again.outlineRoot, 1, YES);
        P(@"%@ %@ %@", again.documentAttributes[PDFDocumentTitleAttribute], again.documentAttributes[PDFDocumentAuthorAttribute], Show(again.documentAttributes[PDFDocumentKeywordsAttribute]));
        P(@"%@", Show(again.documentAttributes[PDFDocumentCreationDateAttribute]));

        puts("== another program's file");
        document = [[PDFDocument alloc] initWithData:ByHand()]; page = [document pageAtIndex:0];
        P(@"%@ %lu", page.label, page.annotations.count);
        for (int turn = 0; turn < 2; turn++) {
            for (PDFAnnotation *b in page.annotations) {
                NSMutableDictionary *values = [b.annotationKeyValues mutableCopy];
                if (turn) [values removeObjectsForKeys:@[@"/Border", @"/DA", @"/M", @"/H", @"/Open", @"/C", @"/NM"]]; /* Apple's fills these in when it saves, and loses NM */
                if ([b.type isEqualToString:@"Link"]) [values removeObjectsForKeys:@[@"/Dest", @"/A"]];
                P(@"%@: %@", b.type, Show(values));
                if (!turn) Properties(b);
                coarse = [@[@"Popup", @"FreeText"] containsObject:b.type] || ([b.type isEqualToString:@"Widget"] && (![b.widgetFieldType isEqualToString:@"/Btn"] || b.widgetControlType == kPDFWidgetPushButtonControl));
                DrawnAnnotation(@"  drawn", b); coarse = NO;
            }
            DrawnPage(@"page", page, 0);
            Outline(document.outlineRoot, 1, !turn);
            if (turn) break;
            /* one more annotation, one form value and the other radio button, then around again */
            a = [[PDFAnnotation alloc] initWithBounds:NSMakeRect(180, 235, 10, 10) forType:@"Square" withProperties:nil]; a.modificationDate = then; [page addAnnotation:a];
            for (PDFAnnotation *b in page.annotations) {
                if ([b.fieldName isEqualToString:@"plain"]) b.widgetStringValue = @"changed";
                if ([b.fieldName isEqualToString:@"group"]) b.buttonWidgetState = [b.buttonWidgetStateString isEqualToString:@"Two"];
            }
            document = Saved(document, nil); page = [document pageAtIndex:0]; puts("-- again");
        }

        puts("== pages moved about");
        document = [[PDFDocument alloc] initWithData:ByHand()]; again = Document(CGRectZero, 2); page = [again pageAtIndex:1]; a = Make(@"Square"); [page addAnnotation:a];
        [document insertPage:page atIndex:0]; P(@"%lu %lu same %d", document.pageCount, again.pageCount, [document pageAtIndex:0] == page && page.document == document);
        [document insertPage:[PDFPage new] atIndex:2]; P(@"%@ %@ %@", [document pageAtIndex:0].label, [document pageAtIndex:1].label, [document pageAtIndex:2].label);
        /* Apple's raises when either page was inserted */
        PDFDocument *pair = Document(CGRectZero, 2); PDFPage *first = [pair pageAtIndex:0], *second = [pair pageAtIndex:1]; [pair exchangePageAtIndex:0 withPageAtIndex:1]; P(@"exchanged %d", [pair pageAtIndex:0] == second && [pair pageAtIndex:1] == first);
        again = Saved(document, nil); P(@"%lu: %@ %lu, %@ %@, %@ %@", again.pageCount, [again pageAtIndex:0].label, [again pageAtIndex:0].annotations.count, [again pageAtIndex:1].label, Show([again pageAtIndex:1].annotations), [again pageAtIndex:2].label, NSStringFromRect([[again pageAtIndex:2] boundsForBox:0]));
        P(@"%lu", [again indexForPage:[again.outlineRoot childAtIndex:0].destination.page]);
        [document removePageAtIndex:9]; P(@"%@", [document pageAtIndex:9]); [document removePageAtIndex:0]; P(@"%lu", document.pageCount);
        @try { [document insertPage:[PDFPage new] atIndex:9]; puts("9"); } @catch (NSException *e) { P(@"%@", e.name); }
        document = [PDFDocument new]; P(@"%lu %@ %@ %d", document.pageCount, Show(document.documentAttributes), document.outlineRoot, document.dataRepresentation != nil);

        puts("== drawn by the program");
        document = Document(CGRectZero, 1); a = Make(@"Square"); [[document pageAtIndex:0] addAnnotation:a]; again = Saved(document, nil); Delegate *delegate = [Delegate new]; again.delegate = delegate;
        page = [again pageAtIndex:0]; P(@"%@ %@", page.class, [page.annotations.firstObject class]);
        [page addAnnotation:[[DrawnAnnotationClass alloc] initWithBounds:NSMakeRect(100, 100, 10, 10) forType:@"Stamp" withProperties:nil]];
        again = Saved(again, nil); DrawnPage(@"saved", [again pageAtIndex:0], 0); for (PDFAnnotation *b in [again pageAtIndex:0].annotations) DrawnAnnotation(b.type, b);
        document = Document(CGRectZero, 1); a = Make(@"Square"); a.interiorColor = NSColor.redColor; [[document pageAtIndex:0] addAnnotation:a]; again = Saved(document, @{ PDFDocumentBurnInAnnotationsOption: @YES });
        P(@"burnt in: %lu", [again pageAtIndex:0].annotations.count); DrawnPage(@"burnt", [again pageAtIndex:0], 0);

        puts("== passwords");
        NSDictionary *both = @{ PDFDocumentOwnerPasswordOption: @"own", PDFDocumentUserPasswordOption: @"usr", PDFDocumentAccessPermissionsOption: @(PDFAllowsLowQualityPrinting) };
        for (NSDictionary *o in @[both, @{ PDFDocumentOwnerPasswordOption: @"own" }, @{ PDFDocumentUserPasswordOption: @"usr" }, @{ PDFDocumentAccessPermissionsOption: @1 }]) {
            again = Saved(document, o); P(@"%d%d %lu, %lu pages", again.isEncrypted, again.isLocked, (unsigned long)again.accessPermissions, again.pageCount);
        }
        again = Saved(document, both); P(@"%d", [again unlockWithPassword:@"no"]); P(@"%d %ld %lu", [again unlockWithPassword:@"usr"], (long)again.permissionsStatus, (unsigned long)again.accessPermissions);
        P(@"%d %ld %lu", [again unlockWithPassword:@"own"], (long)again.permissionsStatus, (unsigned long)again.accessPermissions); DrawnPage(@"unlocked", [again pageAtIndex:0], 0);
        [again pageAtIndex:0].rotation = 90; again = Saved(again, nil); P(@"%d%d %d %lu", again.isEncrypted, again.isLocked, [again unlockWithPassword:@"usr"], (unsigned long)again.accessPermissions); DrawnPage(@"again", [again pageAtIndex:0], 0);
    }
    return 0;
}
