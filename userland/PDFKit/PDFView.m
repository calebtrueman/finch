// SPDX-License-Identifier: MIT OR Apache-2.0
/*
 * PDFView: a document's pages in a scroll view, laid out in one of four modes.
 *
 * The document view's points are pages' points; the scale factor is the scroll view's magnification.
 * _layout gives each page its place there, and every conversion, scroll and drawing goes by those places.
 * The view handles the mouse and keys itself, so a subclass can take them.
 */
#import "PDFKitInternal.h"
#import <PDFKit/PDFThumbnailView.h>
#import <objc/runtime.h>

NSString * const PDFViewDocumentChangedNotification = @"PDFViewChangedDocument";
NSString * const PDFViewChangedHistoryNotification = @"PDFViewChangedHistory";
NSString * const PDFViewPageChangedNotification = @"PDFViewChangedPage";
NSString * const PDFViewScaleChangedNotification = @"PDFViewScaleChanged";
NSString * const PDFViewAnnotationHitNotification = @"PDFViewAnnotationHit";
NSString * const PDFViewCopyPermissionNotification = @"PDFViewCopyPermission";
NSString * const PDFViewPrintPermissionNotification = @"PDFViewPrintPermission";
NSString * const PDFViewAnnotationWillHitNotification = @"PDFViewAnnotationWillHit";
NSString * const PDFViewSelectionChangedNotification = @"PDFViewSelectionChanged";
NSString * const PDFViewDisplayModeChangedNotification = @"PDFViewDisplayModeChanged";
NSString * const PDFViewDisplayBoxChangedNotification = @"PDFViewDisplayBoxChanged";
NSString * const PDFViewVisiblePagesChangedNotification = @"PDFViewVisiblePagesChanged";

@interface PDFView ()
- (void)_drawPagesIn:(NSRect)dirty;
- (void)_scrolled;
- (void)_scaleTo:(CGFloat)scale around:(const NSPoint *)point;
- (void)_placeOverlays;
- (void)_endEditing;
@end

/* Keeps a document smaller than the view in the middle. */
PDF_PRIVATE @interface PDFViewClipView : NSClipView @end
@implementation PDFViewClipView
- (NSRect)constrainBoundsRect:(NSRect)proposed
{
    NSRect r = [super constrainBoundsRect:proposed], all = self.documentView.frame;
    if (!self.documentView) return r;
    if (NSWidth(all) < NSWidth(r)) r.origin.x = NSMidX(all) - NSWidth(r) / 2;
    if (NSHeight(all) < NSHeight(r)) r.origin.y = NSMidY(all) - NSHeight(r) / 2;
    return r;
}
@end

PDF_PRIVATE @interface PDFViewScrollView : NSScrollView { @public PDFView *_fview; } @end
@implementation PDFViewScrollView
- (void)magnifyWithEvent:(NSEvent *)event
{
    NSPoint at = [self.documentView convertPoint:event.locationInWindow fromView:nil];
    [_fview _scaleTo:self.magnification * (1 + event.magnification) around:&at];
}
- (void)smartMagnifyWithEvent:(NSEvent *)event
{
    NSPoint at = [self.documentView convertPoint:event.locationInWindow fromView:nil];
    CGFloat fit = _fview.scaleFactorForSizeToFit;
    [_fview _scaleTo:fabs(self.magnification - fit) < 0.01 ? fit * 2 : fit around:&at];
}
@end

PDF_PRIVATE @interface PDFViewPagesView : NSView { @public PDFView *_fview; } @end
@implementation PDFViewPagesView
- (void)drawRect:(NSRect)dirty { [_fview _drawPagesIn:dirty]; }
- (void)mouseDown:(NSEvent *)event { [_fview mouseDown:event]; }
- (void)mouseDragged:(NSEvent *)event { [_fview mouseDragged:event]; }
- (void)mouseUp:(NSEvent *)event { [_fview mouseUp:event]; }
- (NSMenu *)menuForEvent:(NSEvent *)event { return [_fview menuForEvent:event]; }
@end

/* A field being typed in, over its page. */
PDF_PRIVATE @interface PDFViewField : NSTextField { @public PDFAnnotation *_fannotation; } @end
@implementation PDFViewField
- (void)dealloc { [_fannotation release]; [super dealloc]; }
@end

@interface PDFView () <NSTextFieldDelegate, NSPopoverDelegate, NSUserInterfaceValidations> @end

static CGSize PDFShownSize(PDFPage *page, PDFDisplayBox box)
{
    CGSize size = [page boundsForBox:box].size;
    return page.rotation % 180 ? CGSizeMake(size.height, size.width) : size;
}

@implementation PDFView {
@public
    PDFDocument *_fdocument;
    PDFSelection *_fselection;
    NSArray *_fhighlights;
    NSColor *_fbackground;
    id _fdelegate, _foverlayProvider;           /* weak */
    PDFViewScrollView *_fscroll;
    PDFViewPagesView *_fpagesView;
    NSUInteger _fpageIndex;
    PDFDisplayMode _fmode;
    PDFDisplayDirection _fdirection;
    PDFDisplayBox _fbox;
    PDFInterpolationQuality _fquality;
    CGFloat _fscale, _fminScale, _fmaxScale, _fgreeking;
    BOOL _fautoScales, _fpageBreaks, _fbook, _frtl, _fshadows, _facceptsFiles, _fdataDetectors, _fmarkup, _fantiAlias, _flimits;       /* _flimits: the least and most scale were set */
    PDFEdgeInsets _fmargins;
    /* layout */
    CGRect *_fframes; NSUInteger _fcount;       /* where each page is, or would be */
    NSRange _fshown;                            /* the pages laid out now: a spread, or all */
    CGSize *_flaidSizes; NSArray *_flaidPages;
    BOOL _fneedsLayout, _fmoving, _fquiet;
    NSIndexSet *_fvisible;
    NSMutableArray *_fback, *_fforward;         /* PDFDestinations */
    NSMapTable *_foverlays;                     /* a page's view */
    /* the mouse */
    PDFPage *_fanchorPage; CGPoint _fanchor;
    PDFSelectionGranularity _fgranularity;
    PDFAnnotation *_fpressed;
    BOOL _fselecting;
    PDFViewField *_ffield;
    NSPopover *_fnote; PDFAnnotation *_fnoteAnnotation;
    NSTrackingArea *_ftracking;
}

#pragma mark - Making

- (void)_setUp
{
    _fmode = kPDFDisplaySinglePageContinuous; _fbox = kPDFDisplayBoxCropBox; _fquality = kPDFInterpolationQualityHigh;
    _fscale = 1; _fminScale = 0.1; _fmaxScale = 20;
    _fpageBreaks = _fshadows = _fantiAlias = YES;
    _fmargins = (PDFEdgeInsets){ 4.75, 4.0, 4.75, 4.0 };
    _fbackground = [[NSColor underPageBackgroundColor] retain];
    _fback = [NSMutableArray new]; _fforward = [NSMutableArray new]; _fvisible = [NSIndexSet new];
    _foverlays = [[NSMapTable strongToStrongObjectsMapTable] retain];
    _fscroll = [[PDFViewScrollView alloc] initWithFrame:self.bounds];
    _fscroll->_fview = self;
    PDFViewClipView *clip = [[[PDFViewClipView alloc] initWithFrame:self.bounds] autorelease];
    _fscroll.contentView = clip;
    _fscroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _fscroll.hasVerticalScroller = _fscroll.hasHorizontalScroller = YES;
    _fscroll.autohidesScrollers = YES; _fscroll.allowsMagnification = YES;
    _fscroll.borderType = NSNoBorder; _fscroll.backgroundColor = _fbackground;
    _fscroll.minMagnification = 0.001; _fscroll.maxMagnification = 1000;
    clip.postsBoundsChangedNotifications = YES;
    [self addSubview:_fscroll];
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(_boundsChanged:) name:NSViewBoundsDidChangeNotification object:clip];
}
- (instancetype)initWithFrame:(NSRect)frame
{
    if ((self = [super initWithFrame:frame])) [self _setUp];
    return self;
}
- (instancetype)initWithCoder:(NSCoder *)coder
{
    if (!(self = [super initWithCoder:coder])) return nil;
    for (NSView *old in [[self.subviews copy] autorelease]) if ([old isKindOfClass:[PDFViewScrollView class]]) [old removeFromSuperview];
    [self _setUp];
#define HAS(key) [coder containsValueForKey:key]
    if (HAS(@"DisplayMode")) _fmode = [coder decodeIntegerForKey:@"DisplayMode"];
    if (HAS(@"DisplayDirection")) _fdirection = [coder decodeIntegerForKey:@"DisplayDirection"];
    if (HAS(@"DisplaysAsBook")) _fbook = [coder decodeBoolForKey:@"DisplaysAsBook"];
    if (HAS(@"DisplaysRTL")) _frtl = [coder decodeBoolForKey:@"DisplaysRTL"];
    if (HAS(@"PageBreaks")) _fpageBreaks = [coder decodeBoolForKey:@"PageBreaks"];
    if (HAS(@"PageBreakMargins.top")) _fmargins = (PDFEdgeInsets){ [coder decodeDoubleForKey:@"PageBreakMargins.top"], [coder decodeDoubleForKey:@"PageBreakMargins.left"],
        [coder decodeDoubleForKey:@"PageBreakMargins.bottom"], [coder decodeDoubleForKey:@"PageBreakMargins.right"] };
    if (HAS(@"InterpolationQuality")) _fquality = [coder decodeIntegerForKey:@"InterpolationQuality"];
    if (HAS(@"MinScaleFactor")) { _fminScale = [coder decodeDoubleForKey:@"MinScaleFactor"]; _flimits = YES; }
    if (HAS(@"MaxScaleFactor")) _fmaxScale = [coder decodeDoubleForKey:@"MaxScaleFactor"];
    if (HAS(@"ScaleFactor")) self.scaleFactor = [coder decodeDoubleForKey:@"ScaleFactor"];
    if (HAS(@"AutoScale")) _fautoScales = [coder decodeBoolForKey:@"AutoScale"];
    if (HAS(@"AcceptsDraggedFiles")) self.acceptsDraggedFiles = [coder decodeBoolForKey:@"AcceptsDraggedFiles"];
    if (HAS(@"EnableDataDetectors")) _fdataDetectors = [coder decodeBoolForKey:@"EnableDataDetectors"];
    if (HAS(@"BackgroundColor")) { NSColor *color = [coder decodeObjectForKey:@"BackgroundColor"]; if (color) self.backgroundColor = color; }
    return self;
}
- (void)encodeWithCoder:(NSCoder *)coder
{
    /* the pages' views are made again */
    [_fscroll retain]; [_fscroll removeFromSuperviewWithoutNeedingDisplay];
    [super encodeWithCoder:coder];
    [self addSubview:_fscroll positioned:NSWindowBelow relativeTo:nil]; [_fscroll release];
    [coder encodeInteger:_fmode forKey:@"DisplayMode"]; [coder encodeInteger:_fdirection forKey:@"DisplayDirection"];
    [coder encodeBool:_fbook forKey:@"DisplaysAsBook"]; [coder encodeBool:_frtl forKey:@"DisplaysRTL"]; [coder encodeBool:_fpageBreaks forKey:@"PageBreaks"];
    [coder encodeDouble:_fmargins.top forKey:@"PageBreakMargins.top"]; [coder encodeDouble:_fmargins.left forKey:@"PageBreakMargins.left"];
    [coder encodeDouble:_fmargins.bottom forKey:@"PageBreakMargins.bottom"]; [coder encodeDouble:_fmargins.right forKey:@"PageBreakMargins.right"];
    [coder encodeInteger:_fquality forKey:@"InterpolationQuality"];
    [coder encodeDouble:_fminScale forKey:@"MinScaleFactor"]; [coder encodeDouble:_fmaxScale forKey:@"MaxScaleFactor"]; [coder encodeDouble:_fscale forKey:@"ScaleFactor"];
    [coder encodeBool:_fautoScales forKey:@"AutoScale"]; [coder encodeBool:_facceptsFiles forKey:@"AcceptsDraggedFiles"]; [coder encodeBool:_fdataDetectors forKey:@"EnableDataDetectors"];
    if (![_fbackground isEqual:[NSColor underPageBackgroundColor]]) [coder encodeObject:_fbackground forKey:@"BackgroundColor"];
    [coder encodeInteger:3 forKey:@"Version"];
}
- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    _fscroll->_fview = nil; if (_fpagesView) _fpagesView->_fview = nil;
    objc_storeWeak(&_fdelegate, nil); objc_storeWeak(&_foverlayProvider, nil);
    _fnote.delegate = nil; [_fnote close];
    [_fdocument release]; [_fselection release]; [_fhighlights release]; [_fbackground release];
    [_fscroll release]; [_fpagesView release]; [_fvisible release]; [_fback release]; [_fforward release]; [_foverlays release];
    [_fanchorPage release]; [_fpressed release]; [_ffield release]; [_fnote release]; [_fnoteAnnotation release]; [_ftracking release];
    free(_fframes); free(_flaidSizes); [_flaidPages release];
    [super dealloc];
}
- (void)_post:(NSString *)name { [[NSNotificationCenter defaultCenter] postNotificationName:name object:self]; }

#pragma mark - Layout

- (PDFEdgeInsets)_margins { return _fpageBreaks ? _fmargins : (PDFEdgeInsets){ 0, 0, 0, 0 }; }

/* The first page of the spread a page is on, and how many it has. */
- (NSRange)_spreadOf:(NSUInteger)index
{
    if (_fmode == kPDFDisplaySinglePage) return NSMakeRange(index, 1);
    if (_fbook && !index) return NSMakeRange(0, 1);
    NSUInteger first = _fbook ? index - (index - 1) % 2 : index - index % 2;
    return NSMakeRange(first, MIN(2, _fcount - first));
}

/* Lays out a spread in modes that show one at a time. */
- (CGSize)_laySpread:(NSRange)spread into:(CGRect *)frames
{
    PDFEdgeInsets m = [self _margins];
    CGFloat side = m.left + m.right, high = m.top + m.bottom, tallest = 0, x = side;
    for (NSUInteger i = spread.location; i < NSMaxRange(spread); i++) tallest = MAX(tallest, _flaidSizes[i].height);
    for (NSUInteger k = 0; k < spread.length; k++) {
        NSUInteger i = _frtl ? NSMaxRange(spread) - 1 - k : spread.location + k;
        CGSize s = _flaidSizes[i];
        if (k) x += MAX(0, side - 1);
        frames[i] = CGRectMake(x, high + (tallest - s.height) / 2, s.width, s.height);
        x += s.width;
    }
    return CGSizeMake(x + side, tallest + 2 * high);
}

- (CGSize)_layInto:(CGRect *)frames
{
    PDFEdgeInsets m = [self _margins];
    CGFloat widest = 0, tallest = 0;
    for (NSUInteger i = 0; i < _fcount; i++) { widest = MAX(widest, _flaidSizes[i].width); tallest = MAX(tallest, _flaidSizes[i].height); }
    _fshown = NSMakeRange(0, _fcount);
    if (_fmode == kPDFDisplaySinglePage || _fmode == kPDFDisplayTwoUp) {
        for (NSUInteger i = 0; i < _fcount;) { NSRange spread = [self _spreadOf:i]; [self _laySpread:spread into:frames]; i = NSMaxRange(spread); }
        _fshown = [self _spreadOf:_fpageIndex];
        return [self _laySpread:_fshown into:frames];
    }
    if (_fmode == kPDFDisplaySinglePageContinuous && _fdirection == kPDFDisplayDirectionHorizontal) {
        CGFloat x = m.left;
        for (NSUInteger k = 0; k < _fcount; k++) {
            NSUInteger i = _frtl ? _fcount - 1 - k : k; CGSize s = _flaidSizes[i];
            frames[i] = CGRectMake(x, m.bottom + (tallest - s.height) / 2, s.width, s.height);
            x += s.width + m.left + m.right;
        }
        return CGSizeMake(x - m.left, ceil(tallest + m.top + m.bottom));
    }
    if (_fmode == kPDFDisplaySinglePageContinuous) {
        CGFloat y = 0;
        for (NSUInteger i = _fcount; i-- > 0;) {
            CGSize s = _flaidSizes[i];
            frames[i] = CGRectMake(m.left + (widest - s.width) / 2, y + m.bottom, s.width, s.height);
            y += s.height + m.top + m.bottom;
        }
        return CGSizeMake(widest + m.left + m.right, ceil(y));
    }
    /* two continuous columns, each as wide as the widest page */
    CGFloat cell = widest + m.left + m.right, y = m.top + m.bottom, right = 0;
    for (NSUInteger end = _fcount; end;) {
        NSRange spread = [self _spreadOf:end - 1]; CGFloat row = 0;
        for (NSUInteger k = 0; k < spread.length; k++) {
            NSUInteger i = spread.location + k; CGSize s = _flaidSizes[i];
            CGFloat x = spread.length == 1 ? cell - s.width / 2 : k * cell + (cell - s.width) / 2;
            frames[i] = CGRectMake(x, y, s.width, s.height);
            row = MAX(row, s.height); right = MAX(right, x + s.width);
        }
        y += row + m.top + m.bottom;
        end = spread.location;
    }
    right += m.right;
    if (_frtl) for (NSUInteger i = 0; i < _fcount; i++) frames[i].origin.x = right - CGRectGetMaxX(frames[i]);
    return CGSizeMake(right, ceil(y));
}

- (NSRect)_visibleRect { return _fscroll.contentView.bounds; }

/* Puts a point of the document view at the top left; NAN leaves a direction as it is. */
- (void)_scrollTo:(NSPoint)corner
{
    NSRect r = [self _visibleRect];
    if (!isnan(corner.x)) r.origin.x = corner.x;
    if (!isnan(corner.y)) r.origin.y = corner.y - NSHeight(r);
    _fmoving = YES;
    [_fscroll.contentView scrollToPoint:[_fscroll.contentView constrainBoundsRect:r].origin];
    [_fscroll reflectScrolledClipView:_fscroll.contentView];
    _fmoving = NO;
    [self _scrolled];
}

/* Sizes again, if a page's changed or `always`. What is at the top left stays there. */
- (void)_layout:(BOOL)always
{
    _fneedsLayout = NO;
    if (!_fpagesView) return;
    NSUInteger count = _fdocument.pageCount;
    CGSize *sizes = calloc(count + 1, sizeof *sizes);
    NSMutableArray *pages = [NSMutableArray arrayWithCapacity:count];
    for (NSUInteger i = 0; i < count; i++) { PDFPage *page = [_fdocument pageAtIndex:i]; [pages addObject:page]; sizes[i] = PDFShownSize(page, _fbox); }
    if (!always && [pages isEqualToArray:_flaidPages] && !memcmp(sizes, _flaidSizes, count * sizeof *sizes)) { free(sizes); _fpagesView.needsDisplay = YES; return; }
    CGFloat overTop = 0; NSUInteger keep = NSNotFound;
    if (_fcount && _fframes) {
        keep = [self _cornerPage];
        if (keep != NSNotFound) { overTop = NSMaxY([self _visibleRect]) - CGRectGetMaxY(_fframes[keep]); keep = [pages indexOfObjectIdenticalTo:_flaidPages[keep]]; }
        /* the current page may have moved */
        NSUInteger current = [pages indexOfObjectIdenticalTo:_flaidPages[_fpageIndex]];
        if (current != NSNotFound) _fpageIndex = current;
    }
    [_flaidPages release]; _flaidPages = [pages copy];
    free(_flaidSizes); _flaidSizes = sizes; _fcount = count;
    if (_fpageIndex >= count) _fpageIndex = count ? count - 1 : 0;
    free(_fframes); _fframes = calloc(count + 1, sizeof *_fframes);
    _fshown = NSMakeRange(0, 0);
    CGSize size = count ? [self _layInto:_fframes] : CGSizeZero;
    _fmoving = YES;
    [_fpagesView setFrameSize:size];
    if (_fautoScales) [self _setMagnification:[self _limited:self.scaleFactorForSizeToFit] around:NULL];
    _fmoving = NO;
    if (NSLocationInRange(keep, _fshown)) [self _scrollTo:NSMakePoint(NAN, CGRectGetMaxY(_fframes[keep]) + overTop)];
    else [self _scrollTo:NSMakePoint(NAN, NAN)];
    _fpagesView.needsDisplay = YES;
}
- (void)_layoutIfNeeded { if (_fneedsLayout) [self _layout:NO]; }
- (void)_layoutLater
{
    if (_fneedsLayout) return;
    _fneedsLayout = YES;
    [self performSelector:@selector(_layoutIfNeeded) withObject:nil afterDelay:0 inModes:@[NSRunLoopCommonModes]];
}
- (void)layoutDocumentView { [self _layout:YES]; }
- (void)_documentChanged:(NSNotification *)note { (void)note; [self _layoutLater]; }
- (void)setFrameSize:(NSSize)size
{
    CGFloat top = NSMaxY([self _visibleRect]);
    [super setFrameSize:size];
    if (!_fpagesView) return;
    if (_fautoScales) [self _layout:YES];
    else [self _scrollTo:NSMakePoint(NAN, top)];
}
- (NSView *)documentView { return _fpagesView; }
- (PDFSize)rowSizeForPage:(PDFPage *)page
{
    [self _layoutIfNeeded];
    NSUInteger index = page ? [_fdocument indexForPage:page] : NSNotFound;
    if (index == NSNotFound || index >= _fcount) return CGSizeZero;
    PDFEdgeInsets m = [self _margins]; CGSize size = _fpagesView.frame.size;
    if (_fmode == kPDFDisplaySinglePage || _fmode == kPDFDisplayTwoUp) {
        size = [self _laySpread:[self _spreadOf:index] into:_fframes];
    } else {
        NSRange row = _fmode == kPDFDisplayTwoUpContinuous ? [self _spreadOf:index] : NSMakeRange(index, 1);
        size.height = 0;
        for (NSUInteger i = row.location; i < NSMaxRange(row); i++) size.height = MAX(size.height, _flaidSizes[i].height);
        size.height += m.top + m.bottom;
    }
    return CGSizeMake(size.width * _fscale, size.height * _fscale);
}

#pragma mark - The document

- (PDFDocument *)document { return _fdocument; }
- (void)setDocument:(PDFDocument *)document
{
    if (_fdocument == document) return;
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [self _endEditing]; [_fnote close];
    if (_fdocument) { [center removeObserver:self name:PDFDocumentDidUnlockNotification object:_fdocument]; [center removeObserver:self name:PDFDocumentChangedPrivately object:_fdocument]; }
    [_fdocument release]; _fdocument = [document retain];
    _fpageIndex = 0; [_fback removeAllObjects]; [_fforward removeAllObjects];
    [_fanchorPage release]; _fanchorPage = nil; [_fpressed release]; _fpressed = nil;
    [_fhighlights release]; _fhighlights = nil;
    BOOL selected = _fselection != nil;
    [_fselection release]; _fselection = nil;
    [_fvisible release]; _fvisible = [NSIndexSet new];
    [self _dropOverlays];
    free(_fframes); _fframes = NULL; free(_flaidSizes); _flaidSizes = NULL; [_flaidPages release]; _flaidPages = nil; _fcount = 0; _fshown = NSMakeRange(0, 0);
    if (_fpagesView) { _fpagesView->_fview = nil; _fscroll.documentView = nil; [_fpagesView release]; _fpagesView = nil; }
    if (document) {
        [center addObserver:self selector:@selector(_documentChanged:) name:PDFDocumentDidUnlockNotification object:document];
        [center addObserver:self selector:@selector(_documentChanged:) name:PDFDocumentChangedPrivately object:document];
        _fpagesView = [[PDFViewPagesView alloc] initWithFrame:NSZeroRect];
        _fpagesView->_fview = self;
        _fscroll.documentView = _fpagesView;
        _fquiet = YES;
        [self _layout:YES];
        if (_fcount) [self _scrollTo:[self _topOfPage:0]];
        _fquiet = NO;
    }
    [self setNeedsDisplay:YES];
    [self _post:PDFViewDocumentChangedNotification];
    [self _post:PDFViewPageChangedNotification];
    if (selected) [self _post:PDFViewSelectionChangedNotification];
    if (document) [self _scrolled];
}
- (IBAction)takePasswordFrom:(id)sender { if ([_fdocument unlockWithPassword:[sender stringValue]]) [self _layout:YES]; else NSBeep(); }

#pragma mark - Pages

- (PDFPage *)currentPage { [self _layoutIfNeeded]; return _fpageIndex < _fcount ? [_fdocument pageAtIndex:_fpageIndex] : nil; }
- (BOOL)_spreads { return _fmode == kPDFDisplayTwoUp || _fmode == kPDFDisplayTwoUpContinuous; }
- (NSUInteger)_nextIndex { NSUInteger next = [self _spreads] ? NSMaxRange([self _spreadOf:_fpageIndex]) : _fpageIndex + 1; return next < _fcount ? next : NSNotFound; }
- (NSUInteger)_previousIndex
{
    NSUInteger first = [self _spreads] ? [self _spreadOf:_fpageIndex].location : _fpageIndex;
    return !_fcount || !first ? NSNotFound : [self _spreads] ? [self _spreadOf:first - 1].location : first - 1;
}
- (BOOL)canGoToFirstPage { [self _layoutIfNeeded]; return _fcount && _fpageIndex > 0; }
- (BOOL)canGoToLastPage { [self _layoutIfNeeded]; return _fcount && _fpageIndex + 1 < _fcount; }
- (BOOL)canGoToNextPage { [self _layoutIfNeeded]; return _fcount && [self _nextIndex] != NSNotFound; }
- (BOOL)canGoToPreviousPage { [self _layoutIfNeeded]; return [self _previousIndex] != NSNotFound; }
- (BOOL)canGoBack { return _fback.count > 0; }
- (BOOL)canGoForward { return _fforward.count > 0; }

/* Where the view's corner goes to show a page from its top. */
- (NSPoint)_topOfPage:(NSUInteger)index
{
    PDFEdgeInsets m = [self _margins]; CGRect r = _fframes[index];
    BOOL sideways = _fdirection == kPDFDisplayDirectionHorizontal && _fmode == kPDFDisplaySinglePageContinuous;
    BOOL wide = NSWidth(_fpagesView.frame) > NSWidth([self _visibleRect]);
    return NSMakePoint(sideways || (wide && _fmode == kPDFDisplayTwoUpContinuous) ? CGRectGetMinX(r) - m.left : NAN, CGRectGetMaxY(r) + m.top);
}
- (void)_makeCurrent:(NSUInteger)index
{
    if (index == _fpageIndex || index >= _fcount) return;
    BOOL paged = _fmode == kPDFDisplaySinglePage || _fmode == kPDFDisplayTwoUp;
    BOOL turned = paged && !NSLocationInRange(index, [self _spreadOf:_fpageIndex]);
    _fpageIndex = index;
    if (turned) {
        [self _endEditing];
        CGSize size = [self _layInto:_fframes];
        _fmoving = YES;
        [_fpagesView setFrameSize:size];
        if (_fautoScales) [self _setMagnification:[self _limited:self.scaleFactorForSizeToFit] around:NULL];
        _fmoving = NO;
        _fpagesView.needsDisplay = YES;
    }
    [self _post:PDFViewPageChangedNotification];
}
/* `record` keeps the place left for goBack:. */
- (void)_goTo:(NSUInteger)index corner:(NSPoint (^)(void))corner record:(BOOL)record
{
    if (index >= _fcount) return;
    PDFDestination *from = record ? [self _placeNow] : nil; NSUInteger page = _fpageIndex; NSPoint place = [self _visibleRect].origin;
    [self _makeCurrent:index];
    [self _scrollTo:corner()];
    if (!from || (page == index && NSEqualPoints(place, [self _visibleRect].origin))) return;
    [_fback addObject:from]; [_fforward removeAllObjects];
    [self _post:PDFViewChangedHistoryNotification];
}
- (void)_goToIndex:(NSUInteger)index
{
    [self _layoutIfNeeded];
    if (index >= _fcount) return;
    [self _goTo:index corner:^{ return [self _topOfPage:index]; } record:YES];
}
- (void)goToFirstPage:(id)sender { (void)sender; [self _goToIndex:0]; }
- (void)goToLastPage:(id)sender { (void)sender; [self _layoutIfNeeded]; if (_fcount) [self _goToIndex:_fcount - 1]; }
- (void)goToNextPage:(id)sender { (void)sender; if (self.canGoToNextPage) [self _goToIndex:[self _nextIndex]]; }
- (void)goToPreviousPage:(id)sender { (void)sender; if (self.canGoToPreviousPage) [self _goToIndex:[self _previousIndex]]; }
- (void)goToPage:(PDFPage *)page { if (page) [self _goToIndex:[_fdocument indexForPage:page]]; }

/* The page nearest the view's top left corner. */
- (NSUInteger)_cornerPage
{
    NSRect r = [self _visibleRect];
    return [self _pageNear:NSMakePoint(NSMinX(r), NSMaxY(r))];
}
- (NSUInteger)_pageNear:(NSPoint)p
{
    NSUInteger best = NSNotFound; CGFloat least = CGFLOAT_MAX;
    for (NSUInteger i = _fshown.location; i < NSMaxRange(_fshown); i++) {
        CGRect f = _fframes[i];
        CGFloat away = hypot(MAX(MAX(CGRectGetMinX(f) - p.x, p.x - CGRectGetMaxX(f)), 0), MAX(MAX(CGRectGetMinY(f) - p.y, p.y - CGRectGetMaxY(f)), 0));
        if (away <= least) { least = away; best = i; }
    }
    return best;
}
- (CGAffineTransform)_fromPage:(PDFPage *)page index:(NSUInteger)index
{
    CGRect f = index < _fcount ? _fframes[index] : CGRectZero;
    return CGAffineTransformConcat([page transformForBox:_fbox], CGAffineTransformMakeTranslation(f.origin.x, f.origin.y));
}
- (PDFDestination *)currentDestination
{
    [self _layoutIfNeeded];
    NSUInteger index = _fcount ? [self _cornerPage] : NSNotFound;
    if (index == NSNotFound) return nil;
    PDFPage *page = [_fdocument pageAtIndex:index]; NSRect r = [self _visibleRect];
    CGPoint p = CGPointApplyAffineTransform(CGPointMake(NSMinX(r), NSMaxY(r)), CGAffineTransformInvert([self _fromPage:page index:index]));
    return [[[PDFDestination alloc] initWithPage:page atPoint:p] autorelease];
}
/* The current page, and the view's corner in its space, though it lies off the page. */
- (PDFDestination *)_placeNow
{
    PDFPage *page = [_fdocument pageAtIndex:_fpageIndex]; NSRect r = [self _visibleRect];
    CGPoint p = CGPointApplyAffineTransform(CGPointMake(NSMinX(r), NSMaxY(r)), CGAffineTransformInvert([self _fromPage:page index:_fpageIndex]));
    return [[[PDFDestination alloc] initWithPage:page atPoint:p] autorelease];
}
- (void)_goAlong:(NSMutableArray *)from saving:(NSMutableArray *)to
{
    [self _layoutIfNeeded];
    if (!from.count || !_fcount) return;
    PDFDestination *there = [[[from lastObject] retain] autorelease]; [from removeLastObject];
    [to addObject:[self _placeNow]];
    PDFPage *page = there.page; NSUInteger index = page ? [_fdocument indexForPage:page] : NSNotFound; CGPoint point = there.point;
    if (index != NSNotFound) [self _goTo:index corner:^{ return NSPointFromCGPoint(CGPointApplyAffineTransform(point, [self _fromPage:page index:index])); } record:NO];
    [self _post:PDFViewChangedHistoryNotification];
}
- (void)goBack:(id)sender { (void)sender; [self _goAlong:_fback saving:_fforward]; }
- (void)goForward:(id)sender { (void)sender; [self _goAlong:_fforward saving:_fback]; }

- (void)goToDestination:(PDFDestination *)destination
{
    [self _layoutIfNeeded];
    PDFPage *page = destination.page; NSUInteger index = page ? [_fdocument indexForPage:page] : NSNotFound;
    if (index == NSNotFound) return;
    CGPoint p = destination.point;
    BOOL anyX = p.x == kPDFDestinationUnspecifiedValue, anyY = p.y == kPDFDestinationUnspecifiedValue;
    if (anyX && anyY && index == _fpageIndex) return;
    CGRect box = [page boundsForBox:_fbox];
    p.x = anyX ? CGRectGetMinX(box) : MIN(MAX(p.x, CGRectGetMinX(box)), CGRectGetMaxX(box));
    p.y = anyY ? CGRectGetMaxY(box) : MIN(MAX(p.y, CGRectGetMinY(box)), CGRectGetMaxY(box));
    [self _goTo:index corner:^{
        CGPoint at = CGPointApplyAffineTransform(p, [self _fromPage:page index:index]);
        NSRect now = [self _visibleRect];
        /* sideways only if it isn't to be seen */
        BOOL seen = at.x >= NSMinX(now) && at.x < NSMaxX(now) - 1;
        CGFloat dense = _fscale * (self.window ? self.window.backingScaleFactor : 1);
        return NSMakePoint(anyX || seen ? NAN : at.x, floor((at.y - NSHeight(now)) * dense) / dense + NSHeight(now));
    } record:YES];
}
/* Nothing moves if it is all in view. */
- (void)goToRect:(PDFRect)rect onPage:(PDFPage *)page
{
    [self _layoutIfNeeded];
    NSUInteger index = page ? [_fdocument indexForPage:page] : NSNotFound;
    if (NSLocationInRange(index, _fshown) && CGRectContainsRect([self _visibleRect], CGRectApplyAffineTransform(rect, [self _fromPage:page index:index]))) return;
    if (page) [self goToDestination:[[[PDFDestination alloc] initWithPage:page atPoint:CGPointMake(CGRectGetMinX(rect), CGRectGetMaxY(rect))] autorelease]];
}
- (void)goToSelection:(PDFSelection *)selection
{
    PDFPage *page = [selection.pages firstObject];
    if (page) [self goToRect:[selection boundsForPage:page] onPage:page];
}
- (NSArray *)visiblePages
{
    [self _layoutIfNeeded];
    NSMutableArray *pages = [NSMutableArray array]; NSRect r = [self _visibleRect];
    for (NSUInteger i = _fshown.location; i < NSMaxRange(_fshown); i++) if (CGRectIntersectsRect(_fframes[i], r)) [pages addObject:[_fdocument pageAtIndex:i]];
    return pages;
}
- (void)_boundsChanged:(NSNotification *)note
{
    (void)note;
    if (_fmoving || !_fpagesView) return;
    [self _layoutIfNeeded];
    /* scrolled by hand: the page in the middle is the current one */
    if (_fmode == kPDFDisplaySinglePageContinuous || _fmode == kPDFDisplayTwoUpContinuous) {
        NSRect r = [self _visibleRect]; NSUInteger index = [self _pageNear:NSMakePoint(NSMidX(r), NSMidY(r))];
        if (index != NSNotFound && !([self _spreads] && NSLocationInRange(_fpageIndex, [self _spreadOf:index]))) [self _makeCurrent:index];
    }
    [self _scrolled];
}
- (void)_scrolled
{
    if (_fquiet) return;
    NSMutableIndexSet *now = [NSMutableIndexSet indexSet]; NSRect r = [self _visibleRect];
    for (NSUInteger i = _fshown.location; i < NSMaxRange(_fshown); i++) if (CGRectIntersectsRect(_fframes[i], r)) [now addIndex:i];
    BOOL same = [now isEqualToIndexSet:_fvisible];
    if (!same) { [_fvisible release]; _fvisible = [now copy]; }
    [self _placeOverlays];
    if (!same) [self _post:PDFViewVisiblePagesChangedNotification];
}

#pragma mark - How they are shown

/* The current page stays in view. */
- (void)_layoutForMode
{
    if (_fpagesView) {
        [self _endEditing];
        [self _layout:YES];
        if (_fcount) { NSPoint top = [self _topOfPage:_fpageIndex]; [self _scrollTo:NSMakePoint(_fdirection == kPDFDisplayDirectionHorizontal ? top.x : 0, top.y)]; }
    }
}
- (PDFDisplayMode)displayMode { return _fmode; }
- (void)setDisplayMode:(PDFDisplayMode)mode { if (mode < kPDFDisplaySinglePage || mode > kPDFDisplayTwoUpContinuous || _fmode == mode) return; _fmode = mode; [self _layoutForMode]; [self _post:PDFViewDisplayModeChangedNotification]; }
- (PDFDisplayDirection)displayDirection { return _fdirection; }
- (void)setDisplayDirection:(PDFDisplayDirection)direction { if (_fdirection == direction) return; _fdirection = direction; [self _layoutForMode]; }
- (BOOL)displaysAsBook { return _fbook; }
- (void)setDisplaysAsBook:(BOOL)value { if (_fbook == value) return; _fbook = value; [self _layoutForMode]; }
- (BOOL)displaysRTL { return _frtl; }
- (void)setDisplaysRTL:(BOOL)value { if (_frtl == value) return; _frtl = value; if (_fpagesView) [self _layout:YES]; }
- (BOOL)displaysPageBreaks { return _fpageBreaks; }
- (void)setDisplaysPageBreaks:(BOOL)value { if (_fpageBreaks == value) return; _fpageBreaks = value; if (_fpagesView) [self _layout:YES]; }
- (PDFEdgeInsets)pageBreakMargins { return [self _margins]; }
- (void)setPageBreakMargins:(PDFEdgeInsets)m { _fmargins = (PDFEdgeInsets){ MAX(0, m.top), MAX(0, m.left), MAX(0, m.bottom), MAX(0, m.right) }; if (_fpagesView) [self _layout:YES]; }
- (PDFDisplayBox)displayBox { return _fbox; }
- (void)setDisplayBox:(PDFDisplayBox)box
{
    if (box < kPDFDisplayBoxMediaBox || box > kPDFDisplayBoxArtBox || _fbox == box) return;
    _fbox = box; if (_fpagesView) [self _layout:YES];
    [self _post:PDFViewDisplayBoxChangedNotification];
}
- (NSColor *)backgroundColor { return _fbackground; }
- (void)setBackgroundColor:(NSColor *)color { if (_fbackground == color) return; [_fbackground release]; _fbackground = [color copy]; _fscroll.drawsBackground = color != nil; if (color) _fscroll.backgroundColor = color; _fpagesView.needsDisplay = YES; }
- (IBAction)takeBackgroundColorFrom:(id)sender { self.backgroundColor = [sender color]; }
- (void)_redraw { _fpagesView.needsDisplay = YES; }
- (PDFInterpolationQuality)interpolationQuality { return _fquality; }
- (void)setInterpolationQuality:(PDFInterpolationQuality)quality { _fquality = quality; [self _redraw]; }
- (BOOL)pageShadowsEnabled { return _fshadows; }
- (void)enablePageShadows:(BOOL)enabled { _fshadows = enabled; [self _redraw]; }
- (BOOL)shouldAntiAlias { return _fantiAlias; }
- (void)setShouldAntiAlias:(BOOL)value { _fantiAlias = value; [self _redraw]; }
- (CGFloat)greekingThreshold { return _fgreeking; }
- (void)setGreekingThreshold:(CGFloat)value { _fgreeking = value; }
- (BOOL)enableDataDetectors { return _fdataDetectors; }
- (void)setEnableDataDetectors:(BOOL)value { _fdataDetectors = value; }
- (BOOL)isInMarkupMode { return _fmarkup; }
- (void)setInMarkupMode:(BOOL)value { _fmarkup = value; }
- (id<PDFViewDelegate>)delegate { return [objc_loadWeak(&_fdelegate) self]; }
- (void)setDelegate:(id<PDFViewDelegate>)delegate { objc_storeWeak(&_fdelegate, delegate); }

#pragma mark - Scale

- (CGFloat)_limited:(CGFloat)scale { return !_flimits ? MAX(0.001, scale) : MAX(_fminScale, MIN(_fmaxScale, scale)); }
- (void)_setMagnification:(CGFloat)scale around:(const NSPoint *)point
{
    if (scale == _fscale || !(scale > 0)) return;
    _fscale = scale;
    BOOL moving = _fmoving; _fmoving = YES;
    if (point) [_fscroll setMagnification:scale centeredAtPoint:*point];
    else _fscroll.magnification = scale;
    _fmoving = moving;
    [self _post:PDFViewScaleChangedNotification];
}
- (void)_scaleTo:(CGFloat)scale around:(const NSPoint *)point
{
    id delegate = self.delegate;
    if (scale != _fscale && [delegate respondsToSelector:@selector(PDFViewWillChangeScaleFactor:toScale:)]) scale = [delegate PDFViewWillChangeScaleFactor:self toScale:scale];
    _fautoScales = NO;
    [self _setMagnification:[self _limited:scale] around:point];
    if (_fpagesView) [self _scrolled];
}
- (CGFloat)scaleFactor { return _fscale; }
- (void)setScaleFactor:(CGFloat)scale { [self _scaleTo:scale around:NULL]; }
- (CGFloat)minScaleFactor { return _fminScale; }
- (void)setMinScaleFactor:(CGFloat)value { _flimits = YES; _fminScale = MAX(0.01, value); _fmaxScale = MAX(_fminScale, _fmaxScale); _fautoScales = NO; [self _setMagnification:[self _limited:_fscale] around:NULL]; }
- (CGFloat)maxScaleFactor { return _fmaxScale; }
- (void)setMaxScaleFactor:(CGFloat)value { _flimits = YES; _fmaxScale = MAX(0.01, value); _fminScale = MIN(_fminScale, _fmaxScale); _fautoScales = NO; [self _setMagnification:[self _limited:_fscale] around:NULL]; }
- (BOOL)autoScales { return _fautoScales; }
- (void)setAutoScales:(BOOL)value { if (_fautoScales == value) return; _fautoScales = value; if (value && _fpagesView) [self _layout:YES]; }
- (CGFloat)scaleFactorForSizeToFit
{
    [self _layoutIfNeeded];
    CGSize all = _fpagesView.frame.size, room = _fscroll.contentView.frame.size;
    if (!_fcount || all.width <= 0 || all.height <= 0 || room.width <= 0 || room.height <= 0) return 1;
    CGFloat wide = room.width / all.width, high = room.height / all.height;
    if (_fmode == kPDFDisplaySinglePage || _fmode == kPDFDisplayTwoUp) return MIN(wide, high);
    return _fmode == kPDFDisplaySinglePageContinuous && _fdirection == kPDFDisplayDirectionHorizontal ? high : wide;
}
- (BOOL)canZoomIn { return _fpagesView && _fscale < _fmaxScale - 1e-6; }
- (BOOL)canZoomOut { return _fpagesView && _fscale > _fminScale + 1e-6; }
- (void)zoomIn:(id)sender { (void)sender; if (self.canZoomIn) self.scaleFactor = _fscale * pow(2, 0.25); }
- (void)zoomOut:(id)sender { (void)sender; if (self.canZoomOut) self.scaleFactor = _fscale / pow(2, 0.25); }

#pragma mark - Places

- (PDFPage *)pageForPoint:(PDFPoint)point nearest:(BOOL)nearest
{
    [self _layoutIfNeeded];
    if (!_fcount) return nil;
    NSPoint p = [_fpagesView convertPoint:point fromView:self];
    NSUInteger index = [self _pageNear:p];
    return index != NSNotFound && (nearest || NSPointInRect(p, _fframes[index])) ? [_fdocument pageAtIndex:index] : nil;
}
/* From the page's space to the document view's. */
- (CGAffineTransform)_transformOf:(PDFPage *)page { [self _layoutIfNeeded]; return [self _fromPage:page index:[_fdocument indexForPage:page]]; }
- (PDFPoint)convertPoint:(PDFPoint)point toPage:(PDFPage *)page
{
    if (!page || !_fpagesView) return point;
    CGAffineTransform t = [self _transformOf:page];
    return CGPointApplyAffineTransform([_fpagesView convertPoint:point fromView:self], CGAffineTransformInvert(t));
}
- (PDFRect)convertRect:(PDFRect)rect toPage:(PDFPage *)page
{
    if (!page || !_fpagesView) return rect;
    CGAffineTransform t = [self _transformOf:page];
    return CGRectApplyAffineTransform([_fpagesView convertRect:rect fromView:self], CGAffineTransformInvert(t));
}
- (PDFPoint)convertPoint:(PDFPoint)point fromPage:(PDFPage *)page
{
    if (!page || !_fpagesView) return point;
    CGAffineTransform t = [self _transformOf:page];
    return [_fpagesView convertPoint:CGPointApplyAffineTransform(point, t) toView:self];
}
- (PDFRect)convertRect:(PDFRect)rect fromPage:(PDFPage *)page
{
    if (!page || !_fpagesView) return rect;
    CGAffineTransform t = [self _transformOf:page];
    return [_fpagesView convertRect:CGRectApplyAffineTransform(rect, t) toView:self];
}
- (PDFAreaOfInterest)areaOfInterestForPoint:(PDFPoint)point
{
    PDFPage *page = [self pageForPoint:point nearest:NO];
    if (!page) return kPDFNoArea;
    PDFAreaOfInterest area = kPDFPageArea; CGPoint p = [self convertPoint:point toPage:page];
    if ([page characterIndexAtPoint:p] != NSNotFound) area |= kPDFTextArea;
    PDFAnnotation *annotation = [page annotationAtPoint:p]; NSString *type = [annotation _subtype];
    if (!annotation) return area;
    area |= kPDFAnnotationArea;
    if ([type isEqualToString:@"Link"]) area |= kPDFLinkArea;
    else if ([type isEqualToString:@"Text"]) area |= kPDFIconArea;
    else if ([type isEqualToString:@"Popup"]) area |= kPDFPopupArea;
    else if ([type isEqualToString:@"Widget"]) area |= [annotation _isWidget:@"/Tx"] ? kPDFTextFieldArea : kPDFControlArea;
    return area;
}
- (PDFAreaOfInterest)areaOfInterestForMouse:(NSEvent *)event { return [self areaOfInterestForPoint:[self convertPoint:event.locationInWindow fromView:nil]]; }
- (void)setCursorForAreaOfInterest:(PDFAreaOfInterest)area
{
    if (area & (kPDFLinkArea | kPDFControlArea | kPDFIconArea)) [[NSCursor pointingHandCursor] set];
    else if (area & (kPDFTextArea | kPDFTextFieldArea)) [[NSCursor IBeamCursor] set];
    else [[NSCursor arrowCursor] set];
}

#pragma mark - Drawing

- (void)_drawPagesIn:(NSRect)dirty
{
    CGContextRef context = [NSGraphicsContext currentContext].CGContext;
    if (!context) return;
    [self _layoutIfNeeded];
    /* a subclass may still use the older drawing methods */
    BOOL older = [self methodForSelector:@selector(drawPage:)] != [PDFView instanceMethodForSelector:@selector(drawPage:)];
    BOOL olderPost = [self methodForSelector:@selector(drawPagePost:)] != [PDFView instanceMethodForSelector:@selector(drawPagePost:)];
    BOOL active = self.window.keyWindow && [self.window.firstResponder isKindOfClass:[NSView class]] && [(NSView *)self.window.firstResponder isDescendantOf:self];
    static const CGInterpolationQuality qualities[] = { kCGInterpolationNone, kCGInterpolationLow, kCGInterpolationHigh };
    for (NSUInteger i = _fshown.location; i < NSMaxRange(_fshown); i++) {
        CGRect f = _fframes[i];
        if (!CGRectIntersectsRect(CGRectInset(f, -6, -6), dirty)) continue;
        PDFPage *page = [_fdocument pageAtIndex:i];
        CGContextSaveGState(context);
        if (_fshadows && _fpageBreaks) CGContextSetShadow(context, CGSizeMake(0, -1), 3);
        CGContextSetGrayFillColor(context, 1, 1); CGContextFillRect(context, f);
        CGContextRestoreGState(context);
        for (int post = 0; post < 2; post++) {
            CGContextSaveGState(context);
            CGContextTranslateCTM(context, f.origin.x, f.origin.y);
            CGContextClipToRect(context, CGRectMake(0, 0, f.size.width, f.size.height));
            CGContextSetInterpolationQuality(context, qualities[MIN(2, MAX(0, _fquality))]);
            CGContextSetShouldAntialias(context, _fantiAlias);
            if (!post) { if (older) [self drawPage:page]; else [self drawPage:page toContext:context]; }
            else if (olderPost) [self drawPagePost:page];
            else [self drawPagePost:page toContext:context];
            CGContextRestoreGState(context);
            if (post) break;
            CGContextSaveGState(context);
            CGContextTranslateCTM(context, f.origin.x, f.origin.y);
            CGContextClipToRect(context, CGRectMake(0, 0, f.size.width, f.size.height));
            for (PDFSelection *selection in _fhighlights) [selection drawForPage:page withBox:_fbox active:YES];
            [_fselection drawForPage:page withBox:_fbox active:active];
            if (_fpressed.page == page) {
                [page transformContext:context forBox:_fbox];
                CGContextSetGrayFillColor(context, 0, 0.15); CGContextFillRect(context, _fpressed.bounds);
            }
            CGContextRestoreGState(context);
        }
    }
}
/* The box's corner is at 0,0; the paper is already there. */
- (void)drawPage:(PDFPage *)page toContext:(CGContextRef)context { if (page && context) [page drawWithBox:_fbox toContext:context]; }
- (void)drawPagePost:(PDFPage *)page toContext:(CGContextRef)context { (void)page; (void)context; }
- (void)drawPage:(PDFPage *)page { [self drawPage:page toContext:[NSGraphicsContext currentContext].CGContext]; }
- (void)drawPagePost:(PDFPage *)page { [self drawPagePost:page toContext:[NSGraphicsContext currentContext].CGContext]; }
- (void)annotationsChangedOnPage:(PDFPage *)page
{
    NSUInteger index = page ? [_fdocument indexForPage:page] : NSNotFound;
    if (index < _fcount) [_fpagesView setNeedsDisplayInRect:_fframes[index]];
}

#pragma mark - Views over pages

- (id<PDFPageOverlayViewProvider>)pageOverlayViewProvider { return [objc_loadWeak(&_foverlayProvider) self]; }
- (void)setPageOverlayViewProvider:(id<PDFPageOverlayViewProvider>)provider { [self _dropOverlays]; objc_storeWeak(&_foverlayProvider, provider); [self _placeOverlays]; }
- (void)_dropOverlay:(PDFPage *)page
{
    NSView *view = [[[_foverlays objectForKey:page] retain] autorelease]; id provider = self.pageOverlayViewProvider;
    if ([provider respondsToSelector:@selector(pdfView:willEndDisplayingOverlayView:forPage:)]) [provider pdfView:self willEndDisplayingOverlayView:view forPage:page];
    [view removeFromSuperview]; [_foverlays removeObjectForKey:page];
}
- (void)_dropOverlays { for (PDFPage *page in [[_foverlays keyEnumerator] allObjects]) [self _dropOverlay:page]; }
- (void)_placeOverlays
{
    id provider = self.pageOverlayViewProvider;
    if (!provider || !_fpagesView) return;
    for (PDFPage *page in [[_foverlays keyEnumerator] allObjects]) if (![_fvisible containsIndex:[_fdocument indexForPage:page]]) [self _dropOverlay:page];
    [_fvisible enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) {
        (void)stop;
        if (i >= _fcount) return;
        PDFPage *page = [_fdocument pageAtIndex:i]; NSView *view = [_foverlays objectForKey:page];
        if (view) { view.frame = _fframes[i]; return; }
        view = [provider pdfView:self overlayViewForPage:page];
        if (!view) return;
        [_foverlays setObject:view forKey:page];
        view.frame = _fframes[i];
        if ([provider respondsToSelector:@selector(pdfView:willDisplayOverlayView:forPage:)]) [provider pdfView:self willDisplayOverlayView:view forPage:page];
        [_fpagesView addSubview:view];
    }];
}

#pragma mark - Selection

- (PDFSelection *)currentSelection { return _fselection; }
- (void)setCurrentSelection:(PDFSelection *)selection
{
    if (_fselection == selection) return;
    [_fselection release]; _fselection = [selection retain]; [self _redraw];
    [self _post:PDFViewSelectionChangedNotification];
}
/* Shows where it is for a moment. */
- (void)_point:(CGRect)rect
{
    NSBox *mark = [[[NSBox alloc] initWithFrame:CGRectInset(rect, -3, -2)] autorelease];
    mark.boxType = NSBoxCustom; mark.titlePosition = NSNoTitle; mark.borderWidth = 0; mark.cornerRadius = 3;
    mark.fillColor = [[NSColor findHighlightColor] colorWithAlphaComponent:0.5];
    [_fpagesView addSubview:mark];
    [mark performSelector:@selector(removeFromSuperview) withObject:nil afterDelay:0.5];
}
- (void)setCurrentSelection:(PDFSelection *)selection animate:(BOOL)animate
{
    self.currentSelection = selection;
    PDFPage *page = [selection.pages firstObject]; NSUInteger index = page ? [_fdocument indexForPage:page] : NSNotFound;
    if (!animate || index >= _fcount) return;
    CGRect r = CGRectApplyAffineTransform([selection boundsForPage:page], [self _transformOf:page]);
    if (!CGRectIsNull(r)) [self _point:r];
}
- (void)clearSelection { self.currentSelection = nil; }
- (void)selectAll:(id)sender { (void)sender; self.currentSelection = _fdocument.selectionForEntireDocument; }
- (void)scrollSelectionToVisible:(id)sender
{
    (void)sender;
    PDFPage *page = [_fselection.pages firstObject]; NSUInteger index = page ? [_fdocument indexForPage:page] : NSNotFound;
    [self _layoutIfNeeded];
    if (index >= _fcount) return;
    CGRect box = [_fselection boundsForPage:page];
    [self _goTo:index corner:^{
        CGRect r = CGRectApplyAffineTransform(box, [self _fromPage:page index:index]); NSRect now = [self _visibleRect];
        BOOL seen = CGRectGetMinX(r) >= NSMinX(now) && CGRectGetMaxX(r) <= NSMaxX(now);
        return NSMakePoint(seen ? NAN : CGRectGetMinX(r) - 4, CGRectGetMaxY(r) + 4);
    } record:YES];
}
- (NSArray *)highlightedSelections { return _fhighlights; }
- (void)setHighlightedSelections:(NSArray *)selections { if (_fhighlights == selections) return; [_fhighlights release]; _fhighlights = [selections copy]; [self _redraw]; }
- (void)copy:(id)sender
{
    (void)sender;
    if (!_fselection.string.length) return;
    if (!_fdocument.allowsCopying) { [self _post:PDFViewCopyPermissionNotification]; return; }
    NSPasteboard *pasteboard = [NSPasteboard generalPasteboard];
    [pasteboard clearContents]; [pasteboard writeObjects:@[_fselection.attributedString]];
}

#pragma mark - Actions

- (void)performAction:(PDFAction *)action
{
    id delegate = self.delegate;
#define TELL(name, call) if ([delegate respondsToSelector:@selector(name)]) [delegate call]
    if ([action isKindOfClass:[PDFActionGoTo class]]) [self goToDestination:[(PDFActionGoTo *)action destination]];
    else if ([action isKindOfClass:[PDFActionURL class]]) {
        NSURL *url = [(PDFActionURL *)action URL];
        if ([delegate respondsToSelector:@selector(PDFViewWillClickOnLink:withURL:)]) [delegate PDFViewWillClickOnLink:self withURL:url];
        else if (url) [[NSWorkspace sharedWorkspace] openURL:url];
    } else if ([action isKindOfClass:[PDFActionRemoteGoTo class]]) {
        if ([delegate respondsToSelector:@selector(PDFViewOpenPDF:forRemoteGoToAction:)]) [delegate PDFViewOpenPDF:self forRemoteGoToAction:(PDFActionRemoteGoTo *)action];
        else if ([(PDFActionRemoteGoTo *)action URL]) [[NSWorkspace sharedWorkspace] openURL:[(PDFActionRemoteGoTo *)action URL]];
    } else if ([action isKindOfClass:[PDFActionResetForm class]]) [self _reset:(PDFActionResetForm *)action];
    else if ([action isKindOfClass:[PDFActionNamed class]]) {
        switch ([(PDFActionNamed *)action name]) {
        case kPDFActionNamedNextPage: [self goToNextPage:nil]; break;
        case kPDFActionNamedPreviousPage: [self goToPreviousPage:nil]; break;
        case kPDFActionNamedFirstPage: [self goToFirstPage:nil]; break;
        case kPDFActionNamedLastPage: [self goToLastPage:nil]; break;
        case kPDFActionNamedGoBack: [self goBack:nil]; break;
        case kPDFActionNamedGoForward: [self goForward:nil]; break;
        case kPDFActionNamedGoToPage: TELL(PDFViewPerformGoToPage:, PDFViewPerformGoToPage:self); break;
        case kPDFActionNamedFind: TELL(PDFViewPerformFind:, PDFViewPerformFind:self); break;
        case kPDFActionNamedPrint: TELL(PDFViewPerformPrint:, PDFViewPerformPrint:self); break;
        case kPDFActionNamedZoomIn: [self zoomIn:nil]; break;
        case kPDFActionNamedZoomOut: [self zoomOut:nil]; break;
        default: break;
        }
    }
}
/* The fields named, or all but them, go back to their defaults. */
- (void)_reset:(PDFActionResetForm *)action
{
    NSArray *names = action.fields; BOOL listed = action.fieldsIncludedAreCleared;
    for (PDFPage *page in [_fdocument _allPages]) {
        for (PDFAnnotation *a in page.annotations) {
            if (![[a _subtype] isEqualToString:@"Widget"]) continue;
            if (names.count && [names containsObject:a.fieldName ?: @""] != listed) continue;
            NSString *value = a.widgetDefaultStringValue;
            if ([a _isWidget:@"/Btn"]) { if (a.widgetControlType != kPDFWidgetPushButtonControl) a.buttonWidgetState = value && [value isEqualToString:a.buttonWidgetStateString] ? kPDFWidgetOnState : kPDFWidgetOffState; }
            else a.widgetStringValue = value ?: @"";
        }
        [self annotationsChangedOnPage:page];
    }
}
- (void)_print:(NSPrintInfo *)info scaling:(PDFPrintScalingMode)scale rotate:(BOOL)rotate
{
    if (!_fdocument.allowsPrinting) { [self _post:PDFViewPrintPermissionNotification]; return; }
    NSPrintOperation *operation = [_fdocument printOperationForPrintInfo:info scalingMode:scale autoRotate:rotate]; id delegate = self.delegate;
    NSString *title = [delegate respondsToSelector:@selector(PDFViewPrintJobTitle:)] ? [delegate PDFViewPrintJobTitle:self] : nil;
    if (title) operation.jobTitle = title;
    if (self.window) [operation runOperationModalForWindow:self.window delegate:nil didRunSelector:NULL contextInfo:NULL];
    else [operation runOperation];
}
- (void)printWithInfo:(NSPrintInfo *)info autoRotate:(BOOL)rotate { [self _print:info scaling:kPDFPrintPageScaleNone rotate:rotate]; }
- (void)printWithInfo:(NSPrintInfo *)info autoRotate:(BOOL)rotate pageScaling:(PDFPrintScalingMode)scale { [self _print:info scaling:scale rotate:rotate]; }
- (void)print:(id)sender { (void)sender; [self _print:[NSPrintInfo sharedPrintInfo] scaling:kPDFPrintPageScaleDownToFit rotate:YES]; }

#pragma mark - Form fields and notes

- (void)_edit:(PDFAnnotation *)a
{
    [self _endEditing];
    PDFPage *page = a.page; NSUInteger index = [_fdocument indexForPage:page];
    if (index >= _fcount) return;
    PDFViewField *field = [[PDFViewField alloc] initWithFrame:CGRectApplyAffineTransform(a.bounds, [self _transformOf:page])];
    field->_fannotation = [a retain];
    field.stringValue = a.widgetStringValue ?: @""; field.font = a.font; field.textColor = a.fontColor; field.alignment = a.alignment;
    field.bezeled = NO; field.bordered = NO; field.drawsBackground = YES; field.backgroundColor = a.backgroundColor ?: [NSColor whiteColor];
    field.usesSingleLineMode = !a.isMultiline; field.cell.wraps = a.isMultiline; field.cell.scrollable = !a.isMultiline;
    field.delegate = self;
    _ffield = field;
    [_fpagesView addSubview:field];
    [self.window makeFirstResponder:field];
}
- (void)controlTextDidChange:(NSNotification *)note
{
    if (note.object != _ffield) return;
    NSInteger most = _ffield->_fannotation.maximumLength; NSText *editor = _ffield.currentEditor;
    if (most > 0 && editor.string.length > (NSUInteger)most) { editor.string = [editor.string substringToIndex:(NSUInteger)most]; NSBeep(); }
}
- (void)controlTextDidEndEditing:(NSNotification *)note
{
    if (note.object != _ffield) return;
    NSInteger movement = [note.userInfo[@"NSTextMovement"] integerValue];
    PDFAnnotation *a = [[_ffield->_fannotation retain] autorelease];
    [self _endEditing];
    if (movement != NSTextMovementTab && movement != NSTextMovementBacktab) return;
    NSMutableArray *fields = [NSMutableArray array];
    for (PDFAnnotation *other in a.page.annotations) if ([other _isWidget:@"/Tx"] && !other.isReadOnly) [fields addObject:other];
    NSUInteger at = [fields indexOfObjectIdenticalTo:a], count = fields.count;
    if (at != NSNotFound && count > 1) [self performSelector:@selector(_edit:) withObject:fields[(at + (movement == NSTextMovementTab ? 1 : count - 1)) % count] afterDelay:0];
}
/* Takes what was typed. */
- (void)_endEditing
{
    if (!_ffield) return;
    PDFViewField *field = _ffield; _ffield = nil;
    PDFAnnotation *a = field->_fannotation; NSString *text = field.stringValue;
    if (![text isEqualToString:a.widgetStringValue ?: @""]) {
        a.widgetStringValue = text;
        for (PDFPage *page in [_fdocument _allPages]) for (PDFAnnotation *other in page.annotations) if (other != a && [other _isWidget:@"/Tx"] && a.fieldName && [other.fieldName isEqualToString:a.fieldName]) { other.widgetStringValue = text; [self annotationsChangedOnPage:page]; }
    }
    [self annotationsChangedOnPage:a.page];
    if (field.currentEditor && self.window.firstResponder == field.currentEditor) [self.window makeFirstResponder:self];
    [field removeFromSuperview]; [field autorelease];
}
- (void)_pressButton:(PDFAnnotation *)a
{
    PDFWidgetControlType type = a.widgetControlType;
    if (type == kPDFWidgetCheckBoxControl) a.buttonWidgetState = a.buttonWidgetState == kPDFWidgetOnState ? kPDFWidgetOffState : kPDFWidgetOnState;
    else if (type == kPDFWidgetRadioButtonControl) {
        BOOL on = a.buttonWidgetState != kPDFWidgetOnState || !a.allowsToggleToOff;
        for (PDFPage *page in [_fdocument _allPages])
            for (PDFAnnotation *other in page.annotations) {
                if (other == a || ![other _isWidget:@"/Btn"] || !a.fieldName || ![other.fieldName isEqualToString:a.fieldName]) continue;
                other.buttonWidgetState = a.radiosInUnison && [other.buttonWidgetStateString isEqualToString:a.buttonWidgetStateString] && on ? kPDFWidgetOnState : kPDFWidgetOffState;
                [self annotationsChangedOnPage:page];
            }
        a.buttonWidgetState = on ? kPDFWidgetOnState : kPDFWidgetOffState;
    }
    [self annotationsChangedOnPage:a.page];
}
- (void)_choose:(NSMenuItem *)item
{
    PDFAnnotation *a = [item.representedObject retain]; NSArray *values = a.values; NSUInteger i = (NSUInteger)item.tag;
    a.widgetStringValue = i < values.count ? values[i] : item.title;
    [self annotationsChangedOnPage:a.page]; [a release];
}
- (void)_offerChoices:(PDFAnnotation *)a at:(CGPoint)point
{
    NSArray *choices = a.choices;
    if (!choices.count) return;
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    NSArray *values = a.values; NSMenuItem *chosen = nil; NSString *now = a.widgetStringValue;
    for (NSUInteger i = 0; i < choices.count; i++) {
        NSMenuItem *item = [menu addItemWithTitle:choices[i] action:@selector(_choose:) keyEquivalent:@""];
        item.target = self; item.tag = (NSInteger)i; item.representedObject = a;
        if (now && ([now isEqualToString:choices[i]] || (i < values.count && [now isEqualToString:values[i]]))) { item.state = NSControlStateValueOn; chosen = item; }
    }
    if (a.isListChoice) {
        NSLayoutManager *metrics = [[NSLayoutManager new] autorelease];
        NSInteger row = (NSInteger)((CGRectGetMaxY(a.bounds) - point.y) / [metrics defaultLineHeightForFont:a.font]);
        if (row >= 0 && row < (NSInteger)choices.count) [self _choose:menu.itemArray[(NSUInteger)row]];
        return;
    }
    CGRect r = CGRectApplyAffineTransform(a.bounds, [self _transformOf:a.page]);
    [menu popUpMenuPositioningItem:chosen atLocation:NSMakePoint(CGRectGetMinX(r), chosen ? CGRectGetMaxY(r) : CGRectGetMinY(r)) inView:_fpagesView];
}
- (void)_openNote:(PDFAnnotation *)a
{
    [_fnote close];
    NSTextView *text = [[[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 220, 140)] autorelease];
    text.string = a.contents ?: @""; text.font = [NSFont systemFontOfSize:[NSFont smallSystemFontSize]]; text.textContainerInset = NSMakeSize(4, 6);
    text.editable = !a.isReadOnly;
    NSScrollView *scroll = [[[NSScrollView alloc] initWithFrame:text.frame] autorelease];
    scroll.hasVerticalScroller = YES; scroll.documentView = text;
    NSViewController *controller = [[[NSViewController alloc] initWithNibName:nil bundle:nil] autorelease]; controller.view = scroll;
    [_fnote release]; _fnote = [NSPopover new]; _fnote.contentViewController = controller; _fnote.behavior = NSPopoverBehaviorTransient; _fnote.delegate = self;
    [_fnoteAnnotation release]; _fnoteAnnotation = [a retain];
    [_fnote showRelativeToRect:CGRectApplyAffineTransform(a.bounds, [self _transformOf:a.page]) ofView:_fpagesView preferredEdge:NSRectEdgeMaxX];
}
- (void)popoverWillClose:(NSNotification *)note
{
    if (note.object != _fnote || !_fnoteAnnotation) return;
    NSString *text = [[(NSTextView *)[(NSScrollView *)_fnote.contentViewController.view documentView] string] copy];
    if (![text isEqualToString:_fnoteAnnotation.contents ?: @""]) { _fnoteAnnotation.contents = text; [self annotationsChangedOnPage:_fnoteAnnotation.page]; }
    [text release]; [_fnoteAnnotation release]; _fnoteAnnotation = nil;
}

#pragma mark - The mouse

- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)becomeFirstResponder { [self _redraw]; return [super becomeFirstResponder]; }
- (BOOL)resignFirstResponder { [self _redraw]; return [super resignFirstResponder]; }
- (BOOL)_reacts:(PDFAnnotation *)a
{
    NSString *type = [a _subtype];
    if ([type isEqualToString:@"Widget"]) return !a.isReadOnly && ![a _isWidget:@"/Sig"];
    return [type isEqualToString:@"Link"] || [type isEqualToString:@"Text"] || a.action != nil;
}
- (void)_hit:(PDFAnnotation *)a will:(BOOL)will
{
    [[NSNotificationCenter defaultCenter] postNotificationName:will ? PDFViewAnnotationWillHitNotification : PDFViewAnnotationHitNotification object:self
                                                      userInfo:@{ will ? @"PDFAnnotationWillHit" : @"PDFAnnotationHit": a }];
}
- (PDFAnnotation *)_annotationAt:(NSEvent *)event point:(CGPoint *)at
{
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil]; PDFPage *page = [self pageForPoint:p nearest:NO];
    if (!page) return nil;
    *at = [self convertPoint:p toPage:page];
    return [page annotationAtPoint:*at];
}
- (void)mouseDown:(NSEvent *)event
{
    [self _layoutIfNeeded]; [self _endEditing];
    if (!_fcount) { [super mouseDown:event]; return; }
    if (self.window.firstResponder != self) [self.window makeFirstResponder:self];
    CGPoint at = CGPointZero; PDFAnnotation *a = [self _annotationAt:event point:&at];
    if (a && [self _reacts:a]) {
        [self _hit:a will:YES];
        [_fpressed release]; _fpressed = [a retain]; [self annotationsChangedOnPage:a.page];
        return;
    }
    if (a) [self _hit:a will:NO];
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil]; PDFPage *page = [self pageForPoint:p nearest:YES];
    at = [self convertPoint:p toPage:page];
    [self _post:@"PDFViewWillBeginChangingSelection"];
    _fselecting = YES;
    if (event.modifierFlags & NSEventModifierFlagShift && _fanchorPage) { [self _selectTo:at on:page]; return; }
    [_fanchorPage release]; _fanchorPage = [page retain]; _fanchor = at;
    _fgranularity = event.clickCount == 2 ? PDFSelectionGranularityWord : event.clickCount >= 3 ? PDFSelectionGranularityLine : PDFSelectionGranularityCharacter;
    if (_fgranularity == PDFSelectionGranularityCharacter) self.currentSelection = nil;
    else self.currentSelection = _fgranularity == PDFSelectionGranularityWord ? [page selectionForWordAtPoint:at] : [page selectionForLineAtPoint:at];
}
- (void)_selectTo:(CGPoint)at on:(PDFPage *)page
{
    PDFSelection *selection = nil;
    if (NSApp.currentEvent.modifierFlags & NSEventModifierFlagOption && page == _fanchorPage)
        selection = [page selectionForRect:CGRectMake(MIN(at.x, _fanchor.x), MIN(at.y, _fanchor.y), fabs(at.x - _fanchor.x), fabs(at.y - _fanchor.y))];
    else selection = [_fdocument selectionFromPage:_fanchorPage atPoint:_fanchor toPage:page atPoint:at withGranularity:_fgranularity];
    self.currentSelection = selection.pages.count ? selection : nil;
}
- (void)mouseDragged:(NSEvent *)event
{
    if (_fpressed || !_fselecting || !_fanchorPage) return;
    [_fpagesView autoscroll:event];
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil]; PDFPage *page = [self pageForPoint:p nearest:YES];
    [self _selectTo:[self convertPoint:p toPage:page] on:page];
}
- (void)mouseUp:(NSEvent *)event
{
    if (_fselecting) { _fselecting = NO; [self _post:@"PDFViewDidEndChangingSelection"]; }
    if (!_fpressed) return;
    PDFAnnotation *a = [_fpressed autorelease]; _fpressed = nil;
    [self annotationsChangedOnPage:a.page];
    CGPoint at = CGPointZero;
    if ([self _annotationAt:event point:&at] != a) return;
    if ([a _isWidget:@"/Tx"]) [self _edit:a];
    else if ([a _isWidget:@"/Ch"]) [self _offerChoices:a at:at];
    else if ([a _isWidget:@"/Btn"]) [self _pressButton:a];
    else if ([[a _subtype] isEqualToString:@"Text"]) [self _openNote:a];
    PDFAction *action = a.action;
    if (!action && a.destination) action = [[[PDFActionGoTo alloc] initWithDestination:a.destination] autorelease];
    if (!action && a.URL) action = [[[PDFActionURL alloc] initWithURL:a.URL] autorelease];
    [self _hit:a will:NO];
    if (action) [self performAction:action];
}
- (void)updateTrackingAreas
{
    [super updateTrackingAreas];
    if (_ftracking) { [self removeTrackingArea:_ftracking]; [_ftracking release]; }
    _ftracking = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseMoved | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil];
    [self addTrackingArea:_ftracking];
}
- (void)mouseMoved:(NSEvent *)event
{
    NSView *over = [self hitTest:[self.superview convertPoint:event.locationInWindow fromView:nil]];
    if (over == _fpagesView || over == _fscroll.contentView) [self setCursorForAreaOfInterest:[self areaOfInterestForMouse:event]];
}

#pragma mark - Keys and the menu

- (void)_scrollBy:(CGFloat)amount sideways:(BOOL)sideways
{
    NSRect r = [self _visibleRect];
    if (sideways) r.origin.x += amount; else r.origin.y += amount;
    [_fscroll.contentView scrollToPoint:[_fscroll.contentView constrainBoundsRect:r].origin]; [_fscroll reflectScrolledClipView:_fscroll.contentView];
}
/* On a view's height; from the end of a page shown by itself, to the next one. */
- (void)_turn:(BOOL)forward
{
    NSRect r = [self _visibleRect]; CGFloat before = r.origin.y, step = MAX(NSHeight(r) - 30 / _fscale, NSHeight(r) / 2);
    [self _scrollBy:forward ? -step : step sideways:NO];
    if ([self _visibleRect].origin.y != before || _fmode == kPDFDisplaySinglePageContinuous || _fmode == kPDFDisplayTwoUpContinuous) return;
    if (forward) [self goToNextPage:nil]; else [self goToPreviousPage:nil];
}
- (void)scrollPageDown:(id)sender { (void)sender; [self _turn:YES]; }
- (void)scrollPageUp:(id)sender { (void)sender; [self _turn:NO]; }
- (void)scrollToBeginningOfDocument:(id)sender { [self goToFirstPage:sender]; }
- (void)scrollToEndOfDocument:(id)sender { [self goToLastPage:sender]; }
- (void)keyDown:(NSEvent *)event
{
    NSString *keys = event.charactersIgnoringModifiers; unichar key = keys.length ? [keys characterAtIndex:0] : 0;
    NSEventModifierFlags flags = event.modifierFlags; CGFloat line = 24 / _fscale;
    BOOL wide = NSWidth(_fpagesView.frame) > NSWidth([self _visibleRect]) + 1;
    if (!_fcount || flags & (NSEventModifierFlagControl | NSEventModifierFlagCommand)) { [super keyDown:event]; return; }
    switch (key) {
    case ' ': [self _turn:!(flags & NSEventModifierFlagShift)]; break;
    case NSPageDownFunctionKey: [self _turn:YES]; break;
    case NSPageUpFunctionKey: [self _turn:NO]; break;
    case NSHomeFunctionKey: [self goToFirstPage:nil]; break;
    case NSEndFunctionKey: [self goToLastPage:nil]; break;
    case NSDownArrowFunctionKey: if (flags & NSEventModifierFlagOption) [self goToNextPage:nil]; else [self _scrollBy:-line sideways:NO]; break;
    case NSUpArrowFunctionKey: if (flags & NSEventModifierFlagOption) [self goToPreviousPage:nil]; else [self _scrollBy:line sideways:NO]; break;
    case NSRightArrowFunctionKey: if (wide) [self _scrollBy:line sideways:YES]; else [self goToNextPage:nil]; break;
    case NSLeftArrowFunctionKey: if (wide) [self _scrollBy:-line sideways:YES]; else [self goToPreviousPage:nil]; break;
    default: [super keyDown:event];
    }
}
- (void)_setAutoSize:(id)sender { (void)sender; self.autoScales = YES; }
- (void)_setActualSize:(id)sender { (void)sender; self.scaleFactor = 1; }
- (void)_setSinglePage:(id)sender { (void)sender; self.displayMode = kPDFDisplaySinglePage; }
- (void)_setSinglePageScrolling:(id)sender { (void)sender; self.displayMode = kPDFDisplaySinglePageContinuous; }
- (void)_setDoublePage:(id)sender { (void)sender; self.displayMode = kPDFDisplayTwoUp; }
- (void)_setDoublePageScrolling:(id)sender { (void)sender; self.displayMode = kPDFDisplayTwoUpContinuous; }
- (NSMenu *)menuForEvent:(NSEvent *)event
{
    if (self.menu) return self.menu;
    if (!_fcount) return nil;
    /* the word under it, unless it is in the selection */
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil]; PDFPage *page = [self pageForPoint:p nearest:NO];
    if (page && [self areaOfInterestForPoint:p] & kPDFTextArea) {
        CGPoint at = [self convertPoint:p toPage:page]; BOOL inside = NO;
        for (PDFSelection *line in _fselection.selectionsByLine) if (CGRectContainsPoint([line boundsForPage:page], at)) inside = YES;
        if (!inside) self.currentSelection = [page selectionForWordAtPoint:at];
    }
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    const struct { NSString *title; SEL action; BOOL on; } items[] = {
        { @"Copy", @selector(copy:), NO }, { nil, NULL, NO },
        { @"Automatically Resize", @selector(_setAutoSize:), _fautoScales }, { @"Zoom In", @selector(zoomIn:), NO }, { @"Zoom Out", @selector(zoomOut:), NO },
        { @"Actual Size", @selector(_setActualSize:), !_fautoScales && _fscale == 1 }, { nil, NULL, NO },
        { @"Single Page", @selector(_setSinglePage:), _fmode == kPDFDisplaySinglePage }, { @"Single Page Continuous", @selector(_setSinglePageScrolling:), _fmode == kPDFDisplaySinglePageContinuous },
        { @"Two Pages", @selector(_setDoublePage:), _fmode == kPDFDisplayTwoUp }, { @"Two Pages Continuous", @selector(_setDoublePageScrolling:), _fmode == kPDFDisplayTwoUpContinuous }, { nil, NULL, NO },
        { @"Next Page", @selector(goToNextPage:), NO }, { @"Previous Page", @selector(goToPreviousPage:), NO } };
    for (size_t i = _fselection.string.length ? 0 : 2; i < sizeof items / sizeof *items; i++) {
        if (!items[i].title) { [menu addItem:[NSMenuItem separatorItem]]; continue; }
        NSMenuItem *item = [menu addItemWithTitle:items[i].title action:items[i].action keyEquivalent:@""];
        item.target = self; item.state = items[i].on ? NSControlStateValueOn : NSControlStateValueOff;
    }
    return menu;
}
- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item
{
    SEL action = item.action;
    if (action == @selector(copy:)) return _fselection.string.length > 0;
    if (action == @selector(goToNextPage:)) return self.canGoToNextPage;
    if (action == @selector(goToPreviousPage:)) return self.canGoToPreviousPage;
    if (action == @selector(goToFirstPage:)) return self.canGoToFirstPage;
    if (action == @selector(goToLastPage:)) return self.canGoToLastPage;
    if (action == @selector(goBack:)) return self.canGoBack;
    if (action == @selector(goForward:)) return self.canGoForward;
    if (action == @selector(zoomIn:)) return self.canZoomIn;
    if (action == @selector(zoomOut:)) return self.canZoomOut;
    if (action == @selector(selectAll:) || action == @selector(print:)) return _fcount > 0;
    return YES;
}

#pragma mark - Dropped files

- (BOOL)acceptsDraggedFiles { return _facceptsFiles; }
- (void)setAcceptsDraggedFiles:(BOOL)value
{
    _facceptsFiles = value;
    if (value) [self registerForDraggedTypes:@[NSPasteboardTypeFileURL]]; else [self unregisterDraggedTypes];
}
- (BOOL)allowsDragging { return self.acceptsDraggedFiles; }
- (void)setAllowsDragging:(BOOL)value { self.acceptsDraggedFiles = value; }
- (NSURL *)_droppedFile:(id<NSDraggingInfo>)info
{
    NSURL *url = [[info.draggingPasteboard readObjectsForClasses:@[[NSURL class]] options:@{ NSPasteboardURLReadingFileURLsOnlyKey: @YES }] firstObject];
    return _facceptsFiles && [url.pathExtension.lowercaseString isEqualToString:@"pdf"] ? url : nil;
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info { return [self _droppedFile:info] ? NSDragOperationCopy : NSDragOperationNone; }
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)info { return [self draggingEntered:info]; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)info
{
    NSURL *url = [self _droppedFile:info];
    PDFDocument *document = url ? [[[PDFDocument alloc] initWithURL:url] autorelease] : nil;
    if (document) self.document = document;
    return document != nil;
}
@end
