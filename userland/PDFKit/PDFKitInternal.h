/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* What PDFKit's own files share: the objects' state, reading PDF values, and the writer. */
#import <PDFKit/PDFKit.h>
#import <PDFKit/PDFAnnotationUtilities.h>
#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>

#define PDF_PRIVATE __attribute__((visibility("hidden")))

#pragma mark - Reading PDF values

PDF_PRIVATE NSString *PDFStringFromPDFString(CGPDFStringRef value);
PDF_PRIVATE NSString *PDFNameValue(CGPDFDictionaryRef dictionary, const char *key);     /* without the slash */
PDF_PRIVATE NSString *PDFStringValue(CGPDFDictionaryRef dictionary, const char *key);   /* a string or a name */
PDF_PRIVATE BOOL PDFReadRect(CGPDFArrayRef array, CGRect *rect);
/* "/X" for "X" and "/X". */
PDF_PRIVATE NSString *PDFSlashed(NSString *name);
PDF_PRIVATE NSString *PDFUnslashed(NSString *name);
/* The array a destination stands for: itself, or what a name or string names in the document. */
PDF_PRIVATE CGPDFArrayRef PDFResolveDestination(CGPDFObjectRef object, CGPDFDocumentRef document);
PDF_PRIVATE PDFDestination *PDFDestinationFromObject(CGPDFObjectRef object, PDFDocument *document);
PDF_PRIVATE PDFAction *PDFActionFromDictionary(CGPDFDictionaryRef dictionary, PDFDocument *document);
PDF_PRIVATE CGPDFBox PDFBoxForDisplayBox(PDFDisplayBox box);

#pragma mark - State

@interface PDFDestination () {
@public
    PDFPage *_fpage;
    PDFPoint _fpoint;
    CGFloat _fzoom;
    NSString *_ffit;      /* "XYZ", "Fit", "FitH"… */
    CGPDFReal _fargs[4];  /* the numbers of a fit other than XYZ */
    NSUInteger _fargCount;
}
/* [page /XYZ left top zoom], for the writer. */
- (NSArray *)_arrayWithPage:(id)page;
@end

@interface PDFActionNamed ()
- (NSString *)_pdfName;
+ (PDFActionNamedName)_nameFromPDFName:(NSString *)name;
@end

@interface PDFAnnotation () {
@public
    PDFPage *_fpage;                  /* not retained: a page owns its annotations */
    NSMutableDictionary *_fvalues;    /* by keys with their slash */
    PDFAnnotation *_fpopup;
    PDFAnnotation *_fparent;          /* a popup's, not retained */
    NSUUID *_fidentifier;
    NSString *_fstateString;          /* a button's name for "on" */
    BOOL _fhighlighted;
    /* An annotation from a file keeps its dictionary: what PDFKit has no word for is saved again. */
    CGPDFDocumentRef _fsourceDocument;
    CGPDFDictionaryRef _fsource;
    NSMutableSet *_ftouched;          /* keys changed since */
    BOOL _fdroppedAppearance, _fnoValue;
    CGPDFDocumentRef _fappearance;    /* a one-page document that draws the appearance stream */
    NSString *_fappearanceState;
    CGSize _fappearanceSize;
}
- (instancetype)_initWithDictionary:(CGPDFDictionaryRef)dictionary page:(PDFPage *)page document:(CGPDFDocumentRef)document;
- (void)_touch:(NSString *)key;
- (void)_addPopup;
- (NSString *)_subtype;               /* without the slash */
- (BOOL)_isWidget:(NSString *)fieldType;
@end

@interface PDFAnnotation (Drawing)
/* Draws in the annotation's own space, bounds.origin at 0,0. `state` chooses a button's face. */
- (void)_drawInContext:(CGContextRef)context state:(BOOL)on;
- (CGRect)_drawnBounds;               /* the bounds, and a line's ends that reach outside them */
- (BOOL)_hasCustomDrawing;
- (BOOL)_drawAppearanceInContext:(CGContextRef)context;
- (void)_drawOnBox:(PDFDisplayBox)box inContext:(CGContextRef)context;
@end

/* A page's text and where it is, in the page's space (PDFText.m). */
PDF_PRIVATE
@interface PDFPageText : NSObject
- (instancetype)initWithPage:(CGPDFPageRef)page;
- (NSString *)string;
- (NSAttributedString *)attributedStringForRange:(NSRange)range;
- (CGRect)inkAtIndex:(NSUInteger)index;
- (NSUInteger)indexAtPoint:(CGPoint)point;      /* NSNotFound off the text */
- (NSUInteger)caretAtPoint:(CGPoint)point;      /* the nearest place between characters */
- (NSUInteger)indexNearestPoint:(CGPoint)point;
- (NSRange)wordAtIndex:(NSUInteger)index;
- (NSRange)wordAtPoint:(CGPoint)point;          /* empty beside the lines */
- (NSRange)lineAtIndex:(NSUInteger)index;
- (NSRange)lineAtPoint:(CGPoint)point;
- (NSArray *)rangesInRect:(CGRect)rect;
- (NSArray *)rectsForRange:(NSRange)range;      /* one for each line */
@end

@interface PDFPage () {
@public
    PDFDocument *_fdocument;          /* not retained */
    CGPDFPageRef _fpageRef;
    NSInteger _frotation;
    CGRect _fboxes[5];
    BOOL _fboxSet[5];
    BOOL _fdisplaysAnnotations;
    NSMutableArray *_fannotations;    /* nil until asked for */
    PDFPageText *_fpageText;          /* nil until asked for */
}
- (instancetype)_initWithDocument:(PDFDocument *)document pageRef:(CGPDFPageRef)pageRef;
- (NSMutableArray *)_annotationList;
- (PDFPageText *)_pageText;
- (BOOL)_hasCustomDrawing;
- (void)_markDirty;
@end

@interface PDFDocument () {
@public
    CGPDFDocumentRef _fdocumentRef;
    NSData *_fdata;
    NSURL *_furl;
    NSMutableArray *_fpages;          /* a PDFPage, or an NSNumber: the file's page not made yet */
    NSMutableDictionary *_fattributes;
    PDFOutline *_foutline;
    BOOL _foutlineLoaded, _foutlineChanged, _fpagesChanged, _fattributesChanged;
    id<PDFDocumentDelegate> _fdelegate;
    BOOL _fdirty, _ffinding, _fcancelFind;
    NSInteger _fmajor, _fminor;
    NSString *_fuserPassword, *_fownerPassword; CGPDFAccessPermissions _fuserPermissions;
}
- (void)_markDirty;
- (PDFPage *)_pageForDictionary:(CGPDFDictionaryRef)dictionary;
- (Class)_classForAnnotationType:(NSString *)type;
- (NSArray *)_allPages;
@end

@interface PDFOutline () {
@public
    PDFDocument *_fdocument;
    PDFOutline *_fparent;
    NSMutableArray *_fchildren;
    NSString *_flabel;
    PDFDestination *_fdestination;
    PDFAction *_faction;
    BOOL _fopen;
    BOOL _froot;
}
- (void)_setDocument:(PDFDocument *)document parent:(PDFOutline *)parent root:(BOOL)root;
@end

/* Pages, boxes, turns or annotations changed: views lay out again. */
PDF_PRIVATE extern NSString * const PDFDocumentChangedPrivately;

#pragma mark - Writing (PDFWriter.m)

/* A whole document or, with `document` nil, pages alone. nil if it can't be written. */
PDF_PRIVATE NSData *PDFWritePages(NSArray *pages, PDFDocument *document, NSDictionary *options);
/* A document whose one page, `size` large, shows a form XObject fitted to it as an annotation's
   appearance is (ISO 32000-1, 12.5.5). */
PDF_PRIVATE CGPDFDocumentRef PDFCreateAppearanceDocument(CGPDFStreamRef form, CGSize size);
/* A one-page PDF of what the block draws. */
PDF_PRIVATE CGPDFDocumentRef PDFCreateDrawn(CGRect box, void (^draw)(CGContextRef context));
