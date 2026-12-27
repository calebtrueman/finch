/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * PDFView: its defaults and nib keys, where every mode puts pages, scale and fitting, going to pages,
 * destinations, rectangles and selections, history, what lies under a point, named actions and the delegate,
 * drawing by a subclass, views over pages, clicks on fields and text, and the thumbnail view's settings.
 * Everything is in windows never shown. Runs on Apple's PDFKit and on Finch's; the output is compared.
 */
#import <AppKit/AppKit.h>
#import <PDFKit/PDFKit.h>
#include <dlfcn.h>
#include <float.h>
#include <stdio.h>

#define P(...) printf("%s\n", [[NSString stringWithFormat:__VA_ARGS__] UTF8String])
static void Run(double t) { [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:t]]; }
/* -0 and halves that round either way would only tell the two frameworks' arithmetic apart. */
static double N(double v) { v = round(v * 4 + 1e-6) / 4; return v == 0 ? 0 : v; }
static NSString *R(NSRect r) { return [NSString stringWithFormat:@"%g,%g %gx%g", N(r.origin.x), N(r.origin.y), N(r.size.width), N(r.size.height)]; }

static PDFDocument *Blank(const int (*sizes)[2], int count)
{
    PDFDocument *d = [PDFDocument new];
    for (int i = 0; i < count; i++) {
        PDFPage *p = [PDFPage new];
        for (int box = 0; box < 5; box++) [p setBounds:NSMakeRect(0, 0, sizes[i][0], sizes[i][1]) forBox:box];
        [d insertPage:p atIndex:i];
    }
    return d;
}
static NSWindow *Window(NSView *v)
{
    NSWindow *w = [[NSWindow alloc] initWithContentRect:v.frame styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:YES];
    w.releasedWhenClosed = NO; [w.contentView addSubview:v];
    return w;
}
static NSScrollView *Scroll(PDFView *v) { return v.documentView.enclosingScrollView; }

static void Layout(void)
{
    static const int sizes[][2] = { { 200, 300 }, { 300, 200 }, { 150, 400 }, { 250, 350 }, { 220, 260 } };
    PDFDocument *d = Blank(sizes, 5);
    [d pageAtIndex:3].rotation = 90; [[d pageAtIndex:4] setBounds:NSMakeRect(10, 20, 190, 200) forBox:kPDFDisplayBoxCropBox];
    PDFView *v = [[PDFView alloc] initWithFrame:NSMakeRect(0, 0, 400, 350)];
    P(@"mode %ld dir %ld box %ld breaks %d margins %g %g %g %g book %d rtl %d auto %d min %.2f max %g scale %g quality %ld shadows %d files %d detect %d markup %d aa %d greek %g",
      v.displayMode, v.displayDirection, v.displayBox, v.displaysPageBreaks, v.pageBreakMargins.top, v.pageBreakMargins.left, v.pageBreakMargins.bottom, v.pageBreakMargins.right,
      v.displaysAsBook, v.displaysRTL, v.autoScales, v.minScaleFactor, v.maxScaleFactor, v.scaleFactor, v.interpolationQuality, v.pageShadowsEnabled, v.acceptsDraggedFiles,
      v.enableDataDetectors, v.isInMarkupMode, v.shouldAntiAlias, v.greekingThreshold);
    P(@"empty %d %d %d %lu fit %g back %d next %d background %d", v.document == nil, v.documentView == nil, v.currentPage == nil, v.visiblePages.count, v.scaleFactorForSizeToFit, v.canGoBack, v.canGoToNextPage,
      [v.backgroundColor isEqual:NSColor.underPageBackgroundColor]);
    NSWindow *w = Window(v);
    v.document = d; Run(0.1);
    for (int k = 0; k < 14; k++) {
        v.displaysAsBook = k >= 4 && k < 8; v.displayDirection = k == 8; v.displayMode = k < 8 ? k % 4 : 1;
        v.displaysPageBreaks = k != 10; v.pageBreakMargins = k == 11 ? NSEdgeInsetsMake(10, 20, 30, 40) : NSEdgeInsetsMake(4.75, 4, 4.75, 4);
        v.displayBox = k == 12 ? kPDFDisplayBoxMediaBox : kPDFDisplayBoxCropBox;
        v.scaleFactor = k == 13 ? 2 : 1;
        [v layoutDocumentView]; Run(0.02);
        /* Apple's last rows of facing pages of unequal heights are a margin lower on one side */
        if (k == 7) continue;
        [v goToPage:[d pageAtIndex:0]]; Run(0.02);
        P(@"layout %d document %gx%g fit %.3f", k, N(v.documentView.frame.size.width), N(v.documentView.frame.size.height), v.scaleFactorForSizeToFit);
        for (int i = 0; i < 5; i++) {
            PDFPage *p = [d pageAtIndex:i];
            if (v.displayMode == 0 || v.displayMode == 2) { [v goToPage:p]; Run(0.02); }
            NSRect r = [v convertRect:[p boundsForBox:v.displayBox] fromPage:p];
            P(@"  page %d %@", i, R([v.documentView convertRect:r fromView:v]));
            if (v.displayMode == 0) P(@"    row %@", R((NSRect){ NSZeroPoint, [v rowSizeForPage:p] }));
            NSPoint q = [v convertPoint:[v convertPoint:NSMakePoint(50, 60) fromPage:p] toPage:p];
            if (fabs(q.x - 50) > 0.01 || fabs(q.y - 60) > 0.01) P(@"    conversion %@", NSStringFromPoint(q));
        }
    }
    v.scaleFactor = 1; v.displayBox = kPDFDisplayBoxCropBox; v.autoScales = YES; Run(0.05);
    P(@"auto %.3f", v.scaleFactor);
    [v zoomIn:nil]; P(@"in %.3f auto %d", v.scaleFactor, v.autoScales); [v zoomOut:nil]; P(@"out %.3f", v.scaleFactor);
    v.scaleFactor = 100; P(@"%g %d %d", v.scaleFactor, v.canZoomIn, v.canZoomOut); v.maxScaleFactor = 3; P(@"%g", v.scaleFactor);
    v.minScaleFactor = 2; v.scaleFactor = 0.1; P(@"%g %d", v.scaleFactor, v.canZoomOut);
    w.contentView = nil;
}

static PDFDocument *Written(int count)
{
    NSMutableArray *o = [@[ @"<</Type/Catalog/Pages 2 0 R>>", @"", @"<</Type/Font/Subtype/Type1/BaseFont/Helvetica/Encoding/WinAnsiEncoding>>" ] mutableCopy];
    NSString *text = @"BT /F 20 Tf 20 200 Td (Hello there) Tj ET"; NSMutableString *kids = [NSMutableString string];
    [o addObject:[NSString stringWithFormat:@"<</Length %lu>>stream\n%@\nendstream", text.length, text]];
    for (int i = 0; i < count; i++) {
        [kids appendFormat:@"%lu 0 R ", o.count + 1];
        [o addObject:@"<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 300]/Contents 4 0 R/Resources<</Font<</F 3 0 R>>>>>>"];
    }
    o[1] = [NSString stringWithFormat:@"<</Type/Pages/Count %d/Kids[%@]>>", count, kids];
    NSMutableString *f = [@"%PDF-1.7\n" mutableCopy], *t = [NSMutableString string];
    for (NSUInteger i = 0; i < o.count; i++) { [t appendFormat:@"%010lu 00000 n \n", f.length]; [f appendFormat:@"%lu 0 obj\n%@\nendobj\n", i + 1, o[i]]; }
    NSUInteger start = f.length;
    [f appendFormat:@"xref\n0 %lu\n0000000000 65535 f \n%@trailer<</Size %lu/Root 1 0 R>>\nstartxref\n%lu\n%%%%EOF\n", o.count + 1, t, o.count + 1, start];
    return [[PDFDocument alloc] initWithData:[f dataUsingEncoding:NSISOLatin1StringEncoding]];
}
static PDFAnnotation *Add(PDFPage *p, NSString *type, NSRect r)
{
    PDFAnnotation *a = [[PDFAnnotation alloc] initWithBounds:r forType:type withProperties:nil];
    [p addAnnotation:a];
    return a;
}

@interface Delegate : NSObject <PDFViewDelegate> @end
@implementation Delegate
- (void)PDFViewWillClickOnLink:(PDFView *)v withURL:(NSURL *)url { P(@"  delegate link %@", url); (void)v; }
- (CGFloat)PDFViewWillChangeScaleFactor:(PDFView *)v toScale:(CGFloat)scale { (void)v; return scale * 2; }
- (void)PDFViewPerformFind:(PDFView *)v { P(@"  delegate find"); (void)v; }
- (void)PDFViewPerformGoToPage:(PDFView *)v { P(@"  delegate go to page"); (void)v; }
- (void)PDFViewPerformPrint:(PDFView *)v { P(@"  delegate print"); (void)v; }
- (void)PDFViewOpenPDF:(PDFView *)v forRemoteGoToAction:(PDFActionRemoteGoTo *)a { P(@"  delegate remote %@ %lu", a.URL.lastPathComponent, a.pageIndex); (void)v; }
@end

static void State(PDFView *v, NSString *what)
{
    Run(0.05);
    PDFDestination *d = v.currentDestination;
    P(@"%@: page %lu corner %lu %g,%g clip %g back %d forward %d", what, [v.document indexForPage:v.currentPage], [v.document indexForPage:d.page], N(d.point.x), N(d.point.y),
      N(Scroll(v).contentView.bounds.origin.y), v.canGoBack, v.canGoForward);
}

static void Navigate(void)
{
    PDFView *v = [[PDFView alloc] initWithFrame:NSMakeRect(0, 0, 400, 350)]; NSWindow *w = Window(v);
    NSMutableArray *seen = [NSMutableArray array];
    id token = [NSNotificationCenter.defaultCenter addObserverForName:nil object:v queue:nil usingBlock:^(NSNotification *n) {
        if ([n.name hasPrefix:@"PDFView"] && ![n.name isEqual:PDFViewVisiblePagesChangedNotification] && ![n.name isEqual:@"PDFViewDidLayoutDocumentView"]) [seen addObject:n.name]; }];
#define SEEN(what) do { Run(0.05); P(@"%@ posts %@", what, [seen componentsJoinedByString:@" "]); [seen removeAllObjects]; } while (0)
    PDFDocument *d = Written(6); PDFPage *first = [d pageAtIndex:0];
    PDFAnnotation *link = Add(first, PDFAnnotationSubtypeLink, NSMakeRect(20, 20, 50, 20));
    link.action = [[PDFActionGoTo alloc] initWithDestination:[[PDFDestination alloc] initWithPage:[d pageAtIndex:3] atPoint:NSMakePoint(30, 150)]];
    PDFAnnotation *field = Add(first, PDFAnnotationSubtypeWidget, NSMakeRect(20, 60, 50, 20)); field.widgetFieldType = PDFAnnotationWidgetSubtypeText; field.fieldName = @"t";
    PDFAnnotation *note = Add(first, PDFAnnotationSubtypeText, NSMakeRect(80, 20, 20, 20)); note.contents = @"n";
    PDFAnnotation *square = Add(first, PDFAnnotationSubtypeSquare, NSMakeRect(80, 60, 50, 20)); (void)square;
    PDFAnnotation *check = Add(first, PDFAnnotationSubtypeWidget, NSMakeRect(20, 100, 20, 20)); check.widgetFieldType = PDFAnnotationWidgetSubtypeButton;
    check.widgetControlType = kPDFWidgetCheckBoxControl; check.fieldName = @"b";
    v.document = d; SEEN(@"document"); State(v, @"start");
    [v goToNextPage:nil]; SEEN(@"next"); State(v, @"next");
    [v goToPage:v.currentPage]; SEEN(@"same page");
    [v goToPage:[d pageAtIndex:3]]; State(v, @"page 3");
    /* Apple's goes back to a page's top edge, without the margin above it that was there */
    [v goBack:nil]; Run(0.05); P(@"back on %lu %d %d", [d indexForPage:v.currentPage], v.canGoBack, v.canGoForward);
    [v goForward:nil]; Run(0.05); P(@"forward on %lu %d %d", [d indexForPage:v.currentPage], v.canGoBack, v.canGoForward);
    PDFPage *p2 = [d pageAtIndex:2];
    [v goToDestination:[[PDFDestination alloc] initWithPage:p2 atPoint:NSMakePoint(50, 150)]]; State(v, @"destination");
    [v goToDestination:[[PDFDestination alloc] initWithPage:p2 atPoint:NSMakePoint(kPDFDestinationUnspecifiedValue, kPDFDestinationUnspecifiedValue)]]; State(v, @"unspecified");
    PDFDestination *zoomed = [[PDFDestination alloc] initWithPage:p2 atPoint:NSMakePoint(50, 220)]; zoomed.zoom = 2;
    [v goToDestination:zoomed]; State(v, @"zoomed"); P(@"scale %g", v.scaleFactor);
    [v goToRect:NSMakeRect(20, 20, 50, 50) onPage:p2]; State(v, @"rect"); [v goToRect:NSMakeRect(20, 120, 50, 50) onPage:p2]; State(v, @"rect in view");
    [v goToSelection:[[d pageAtIndex:1] selectionForRange:NSMakeRange(0, 4)]]; State(v, @"selection"); P(@"selected %@", v.currentSelection.string);
    [seen removeAllObjects];
    v.currentSelection = [[d pageAtIndex:4] selectionForRange:NSMakeRange(0, 5)]; SEEN(@"select"); P(@"selected %@", v.currentSelection.string);
    [v selectAll:nil]; P(@"all %lu", v.currentSelection.pages.count); [v clearSelection]; P(@"cleared %d", v.currentSelection == nil);
    [seen removeAllObjects]; v.displayMode = kPDFDisplaySinglePage; SEEN(@"mode"); v.displayMode = kPDFDisplaySinglePageContinuous; [seen removeAllObjects];
    v.displayBox = kPDFDisplayBoxMediaBox; SEEN(@"box"); v.displayBox = kPDFDisplayBoxCropBox;

    [v goToFirstPage:nil]; Run(0.1);
    static const int at[][2] = { { 200, 200 }, { 5, 5 }, { 395, 345 }, { 130, 70 }, { 105, 145 }, { 190, 70 }, { 190, 105 }, { 250, 340 } };
    for (int i = 0; i < 8; i++) {
        NSPoint q = NSMakePoint(at[i][0], at[i][1]);
        PDFPage *in = [v pageForPoint:q nearest:NO], *near = [v pageForPoint:q nearest:YES];
        P(@"point %d,%d page %ld nearest %lu area %lx on %@", at[i][0], at[i][1], in ? (long)[d indexForPage:in] : -1, [d indexForPage:near], (long)[v areaOfInterestForPoint:q],
          R((NSRect){ [v convertPoint:q toPage:first], NSZeroSize }));
    }

    Delegate *delegate = [Delegate new];
    v.delegate = delegate; P(@"delegate %d", v.delegate == delegate); v.scaleFactor = 1.5; P(@"scale %g", v.scaleFactor); v.delegate = nil; v.scaleFactor = 1; v.delegate = delegate;
    [v goToFirstPage:nil];
    static const PDFActionNamedName names[] = { kPDFActionNamedNextPage, kPDFActionNamedPreviousPage, kPDFActionNamedLastPage, kPDFActionNamedFirstPage, kPDFActionNamedGoToPage, kPDFActionNamedFind, kPDFActionNamedPrint };
    for (int i = 0; i < 7; i++) {
        P(@"named %ld", names[i]); [v performAction:[[PDFActionNamed alloc] initWithName:names[i]]]; Run(0.05);
        if (names[i] != kPDFActionNamedLastPage) P(@"  page %lu", [d indexForPage:v.currentPage]);
    }
    [v performAction:[[PDFActionURL alloc] initWithURL:[NSURL URLWithString:@"https://example.com/"]]];
    [v performAction:[[PDFActionRemoteGoTo alloc] initWithPageIndex:2 atPoint:NSMakePoint(3, 4) fileURL:[NSURL fileURLWithPath:@"/nonexistent.pdf"]]];
    v.delegate = nil;

    /* clicks */
    [v goToFirstPage:nil]; Run(0.1);
    for (PDFAnnotation *a in @[ check, check, square, link ]) {
        [seen removeAllObjects];
        NSRect r = [v convertRect:a.bounds fromPage:first]; NSPoint c = [v convertPoint:NSMakePoint(NSMidX(r), NSMidY(r)) toView:nil];
        NSEvent *(^E)(NSEventType) = ^(NSEventType t) { return [NSEvent mouseEventWithType:t location:c modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber
                                                                                 context:nil eventNumber:1 clickCount:1 pressure:1]; };
        [NSApp postEvent:E(NSEventTypeLeftMouseUp) atStart:NO];
        [v mouseDown:E(NSEventTypeLeftMouseDown)]; [v mouseUp:E(NSEventTypeLeftMouseUp)];
        while ([NSApp nextEventMatchingMask:NSEventMaskLeftMouseUp untilDate:nil inMode:NSDefaultRunLoopMode dequeue:YES]) ;
        Run(0.05);
        NSMutableArray *hits = [NSMutableArray array]; for (NSString *n in seen) if ([n hasSuffix:@"Hit"]) [hits addObject:n];
        P(@"click %@ %@ check %ld page %lu", a.type, [hits componentsJoinedByString:@" "], check.buttonWidgetState, [d indexForPage:v.currentPage]);
    }
    [NSNotificationCenter.defaultCenter removeObserver:token];
    [d removePageAtIndex:5]; Run(0.1); P(@"removed %@", R(v.documentView.frame));
    v.document = nil; Run(0.05); P(@"none %d %d %lu", v.currentPage == nil, v.documentView == nil, v.visiblePages.count);
}

@interface Drawn : PDFView { @public NSMutableSet *_seen; } @end
@implementation Drawn
- (void)drawPage:(PDFPage *)page toContext:(CGContextRef)context
{
    CGAffineTransform m = CGContextGetCTM(context);
    @synchronized (self) { [_seen addObject:[NSString stringWithFormat:@"page %lu upright %d", [self.document indexForPage:page], m.b == 0 && m.c == 0 && m.a > 0 && m.d > 0]]; }
    [super drawPage:page toContext:context];
}
- (void)drawPagePost:(PDFPage *)page toContext:(CGContextRef)context
{
    @synchronized (self) { [_seen addObject:[NSString stringWithFormat:@"post %lu", [self.document indexForPage:page]]]; }
    [super drawPagePost:page toContext:context];
}
@end
@interface Overlays : NSObject <PDFPageOverlayViewProvider> { @public NSMutableArray *_calls; } @end
@implementation Overlays
- (NSView *)pdfView:(PDFView *)v overlayViewForPage:(PDFPage *)p { [_calls addObject:[NSString stringWithFormat:@"view %lu", [v.document indexForPage:p]]]; return [NSView new]; }
- (void)pdfView:(PDFView *)v willDisplayOverlayView:(NSView *)o forPage:(PDFPage *)p { [_calls addObject:[NSString stringWithFormat:@"will %lu", [v.document indexForPage:p]]]; (void)o; }
@end

static void Draw(void)
{
    static const int sizes[][2] = { { 200, 300 }, { 200, 300 }, { 200, 300 } };
    PDFDocument *d = Blank(sizes, 3);
    [[d pageAtIndex:1] setBounds:NSMakeRect(20, 30, 100, 150) forBox:kPDFDisplayBoxCropBox]; [d pageAtIndex:2].rotation = 90;
    Drawn *v = [[Drawn alloc] initWithFrame:NSMakeRect(0, 0, 400, 900)]; v->_seen = [NSMutableSet set];
    NSWindow *w = Window(v); v.document = d;
    for (int i = 0; i < 3; i++) { Run(0.2); NSBitmapImageRep *r = [v bitmapImageRepForCachingDisplayInRect:v.bounds]; [v cacheDisplayInRect:v.bounds toBitmapImageRep:r]; }
    @synchronized (v) { P(@"%@", [[v->_seen.allObjects sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@", "]); }
    PDFView *q = [[PDFView alloc] initWithFrame:NSMakeRect(0, 0, 400, 900)]; NSWindow *x = Window(q);
    Overlays *overlays = [Overlays new]; overlays->_calls = [NSMutableArray array];
    q.pageOverlayViewProvider = overlays; q.document = d; Run(0.3);
    P(@"overlays %@", [[overlays->_calls sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@", "]);
    (void)w; (void)x;
}

static void Archive(void)
{
    PDFView *v = [[PDFView alloc] initWithFrame:NSMakeRect(0, 0, 400, 350)];
    v.displayMode = kPDFDisplayTwoUp; v.displaysAsBook = YES; v.maxScaleFactor = 5; v.scaleFactor = 1.5; v.pageBreakMargins = NSEdgeInsetsMake(1, 2, 3, 4);
    PDFThumbnailView *t = [[PDFThumbnailView alloc] initWithFrame:NSMakeRect(0, 0, 300, 300)];
    P(@"thumbnails %@ columns %lu font %d drag %d several %d selected %d", NSStringFromSize(t.thumbnailSize), t.maximumNumberOfColumns, t.labelFont != nil, t.allowsDragging, t.allowsMultipleSelection, t.selectedPages != nil);
    t.maximumNumberOfColumns = 3; t.thumbnailSize = NSMakeSize(50, 60); t.allowsMultipleSelection = YES;
    for (NSView *view in @[ v, t ]) {
        NSKeyedArchiver *a = [[NSKeyedArchiver alloc] initRequiringSecureCoding:NO]; a.outputFormat = NSPropertyListXMLFormat_v1_0;
        [a encodeObject:view forKey:@"root"];
        NSDictionary *own = [[NSPropertyListSerialization propertyListWithData:a.encodedData options:0 format:NULL error:NULL] objectForKey:@"$objects"][1];
        NSMutableArray *keys = [NSMutableArray array];
        for (NSString *k in [own.allKeys sortedArrayUsingSelector:@selector(compare:)]) if (![k hasPrefix:@"NS"] && ![k hasPrefix:@"$"]) [keys addObject:[NSString stringWithFormat:@"%@%@", k, [own[k] isKindOfClass:NSNumber.class] ? [NSString stringWithFormat:@"=%.2f", [own[k] doubleValue]] : @""]];
        P(@"%@ %@", view.className, [keys componentsJoinedByString:@" "]);
        NSKeyedUnarchiver *u = [[NSKeyedUnarchiver alloc] initForReadingFromData:a.encodedData error:NULL]; u.requiresSecureCoding = NO;
        id back = [u decodeObjectForKey:@"root"];
        if (view == v) P(@"back mode %ld book %d max %g scale %g margin %g", [back displayMode], [back displaysAsBook], [(PDFView *)back maxScaleFactor], [(PDFView *)back scaleFactor], [back pageBreakMargins].bottom);
        else P(@"back %lu %@ %d", [back maximumNumberOfColumns], NSStringFromSize([(PDFThumbnailView *)back thumbnailSize]), [back allowsMultipleSelection]);
    }
    PDFDocument *d = Written(8); PDFView *shown = [[PDFView alloc] initWithFrame:NSMakeRect(0, 0, 400, 350)]; shown.document = d;
    PDFThumbnailView *u = [[PDFThumbnailView alloc] initWithFrame:NSMakeRect(0, 0, 300, 300)]; u.PDFView = shown;
    NSWindow *w = Window(shown), *x = Window(u); Run(0.2);
    [shown goToPage:[d pageAtIndex:3]]; Run(0.3);
    P(@"selected %lu %lu", u.selectedPages.count, [d indexForPage:u.selectedPages.firstObject]);
    NSMenu *menu = [shown menuForEvent:[NSEvent mouseEventWithType:NSEventTypeRightMouseDown location:NSMakePoint(200, 200) modifierFlags:0 timestamp:0 windowNumber:w.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1]];
    for (NSMenuItem *i in menu.itemArray) if (i.action && [i.title rangeOfString:@"\u201c"].location == NSNotFound && ![i.title hasPrefix:@"Search"] && i.action != @selector(copy:)) P(@"menu %@ %ld", i.title, i.state);
    NSPrintInfo *info = [NSPrintInfo new];
    NSPrintOperation *op = [d printOperationForPrintInfo:info scalingMode:kPDFPrintPageScaleToFit autoRotate:YES]; NSRange pages = NSMakeRange(0, 0);
    BOOL knows = [op.view knowsPageRange:&pages]; P(@"print %d %@", knows, NSStringFromRange(pages));
    (void)x;
}

int main(void)
{
    @autoreleasepool {
        Dl_info info;
        dladdr((__bridge const void *)[PDFView class], &info);
        fprintf(stderr, "PDFKit from %s\n", info.dli_fname);
        [NSApplication sharedApplication];
        Layout(); Navigate(); Draw(); Archive();
    }
    return 0;
}
