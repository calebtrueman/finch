// SPDX-License-Identifier: MIT OR Apache-2.0
/*
 * PDFThumbnailView: small pictures of a PDF view's pages, in columns that scroll. A click goes to a page;
 * with multiple selection, Command and Shift add to it; with dragging, pages can be moved and taken out.
 */
#import "PDFKitInternal.h"
#import <PDFKit/PDFThumbnailView.h>
#import <objc/runtime.h>

NSString * const PDFThumbnailViewDocumentEditedNotification = @"PDFThumbnailViewDocumentEditedNotification";

@interface PDFThumbnailView () <NSDraggingSource>
- (void)_drawCells:(NSRect)dirty;
@end

PDF_PRIVATE @interface PDFThumbnailCells : NSView { @public PDFThumbnailView *_fowner; } @end
@implementation PDFThumbnailCells
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty { [_fowner _drawCells:dirty]; }
- (void)mouseDown:(NSEvent *)event { [_fowner mouseDown:event]; }
- (void)mouseDragged:(NSEvent *)event { [_fowner mouseDragged:event]; }
- (void)mouseUp:(NSEvent *)event { [_fowner mouseUp:event]; }
@end

@implementation PDFThumbnailView {
@public
    id _fview;                       /* weak */
    PDFDocument *_fdocument;
    NSColor *_fbackground;
    NSSize _fthumbnailSize;
    NSUInteger _fcolumns;
    NSFont *_ffont;
    BOOL _fdrag, _fmulti;
    NSScrollView *_fscroll;
    PDFThumbnailCells *_fcells;
    NSMutableOrderedSet *_fselected; /* pages */
    PDFPage *_fanchor;
    NSMapTable *_fimages;
    NSInteger _fdropAt;
    NSPoint _fpressedAt; BOOL _fpressed;
}
- (void)_setUp
{
    _fthumbnailSize = NSMakeSize(80, 100); _fcolumns = 1; _fdropAt = -1;
    _fbackground = [[NSColor colorWithGenericGamma22White:0 alpha:0] retain];
    _fselected = [NSMutableOrderedSet new];
    _fimages = [[NSMapTable strongToStrongObjectsMapTable] retain];
    _fscroll = [[NSScrollView alloc] initWithFrame:self.bounds];
    _fscroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _fscroll.hasVerticalScroller = YES; _fscroll.autohidesScrollers = YES; _fscroll.drawsBackground = NO; _fscroll.borderType = NSNoBorder;
    _fcells = [[PDFThumbnailCells alloc] initWithFrame:self.bounds];
    _fcells->_fowner = self;
    _fscroll.documentView = _fcells;
    [self addSubview:_fscroll];
}
- (instancetype)initWithFrame:(NSRect)frame
{
    if ((self = [super initWithFrame:frame])) [self _setUp];
    return self;
}
- (instancetype)initWithCoder:(NSCoder *)coder
{
    if (!(self = [super initWithCoder:coder])) return nil;
    for (NSView *old in [[self.subviews copy] autorelease]) [old removeFromSuperview];
    [self _setUp];
    if ([coder containsValueForKey:@"ThumbSizeWidth"]) _fthumbnailSize = NSMakeSize([coder decodeDoubleForKey:@"ThumbSizeWidth"], [coder decodeDoubleForKey:@"ThumbSizeHeight"]);
    if ([coder containsValueForKey:@"MaxColumns"]) _fcolumns = (NSUInteger)[coder decodeIntegerForKey:@"MaxColumns"];
    self.labelFont = [coder decodeObjectForKey:@"LabelFont"];
    NSColor *color = [coder decodeObjectForKey:@"BackgroundColor"];
    if (color) self.backgroundColor = color;
    self.allowsDragging = [coder decodeBoolForKey:@"AllowsDragging"];
    _fmulti = [coder decodeBoolForKey:@"AllowsMultipleSelection"];
    self.PDFView = [coder decodeObjectForKey:@"PDFView"];
    return self;
}
- (void)encodeWithCoder:(NSCoder *)coder
{
    [_fscroll removeFromSuperviewWithoutNeedingDisplay];
    [super encodeWithCoder:coder];
    [self addSubview:_fscroll];
    [coder encodeDouble:_fthumbnailSize.width forKey:@"ThumbSizeWidth"]; [coder encodeDouble:_fthumbnailSize.height forKey:@"ThumbSizeHeight"];
    [coder encodeInteger:(NSInteger)_fcolumns forKey:@"MaxColumns"];
    [coder encodeObject:_ffont forKey:@"LabelFont"]; [coder encodeObject:_fbackground forKey:@"BackgroundColor"];
    [coder encodeBool:_fdrag forKey:@"AllowsDragging"]; [coder encodeBool:_fmulti forKey:@"AllowsMultipleSelection"];
    [coder encodeConditionalObject:self.PDFView forKey:@"PDFView"];
}
- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    objc_storeWeak(&_fview, nil); _fcells->_fowner = nil;
    [_fdocument release]; [_fbackground release]; [_ffont release]; [_fscroll release]; [_fcells release]; [_fselected release]; [_fanchor release]; [_fimages release];
    [super dealloc];
}

#pragma mark - The view it belongs to

- (PDFView *)PDFView { return [objc_loadWeak(&_fview) self]; }
- (void)setPDFView:(PDFView *)view
{
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    PDFView *old = self.PDFView;
    if (old) { [center removeObserver:self name:PDFViewDocumentChangedNotification object:old]; [center removeObserver:self name:PDFViewPageChangedNotification object:old]; }
    objc_storeWeak(&_fview, view);
    if (view) {
        [center addObserver:self selector:@selector(_viewsDocumentChanged:) name:PDFViewDocumentChangedNotification object:view];
        [center addObserver:self selector:@selector(_viewsPageChanged:) name:PDFViewPageChangedNotification object:view];
    }
    [self _viewsDocumentChanged:nil];
}
- (void)_viewsDocumentChanged:(NSNotification *)note
{
    (void)note;
    PDFDocument *document = self.PDFView.document; NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    if (_fdocument) { [center removeObserver:self name:PDFDocumentChangedPrivately object:_fdocument]; [center removeObserver:self name:PDFDocumentDidUnlockNotification object:_fdocument]; }
    [_fdocument release]; _fdocument = [document retain];
    if (document) {
        [center addObserver:self selector:@selector(_pagesChanged:) name:PDFDocumentChangedPrivately object:document];
        [center addObserver:self selector:@selector(_pagesChanged:) name:PDFDocumentDidUnlockNotification object:document];
    }
    [_fimages removeAllObjects]; [_fselected removeAllObjects]; [_fanchor release]; _fanchor = nil;
    [self _layoutCells];
    [self _viewsPageChanged:nil];
}
- (void)_viewsPageChanged:(NSNotification *)note
{
    (void)note;
    PDFPage *page = self.PDFView.currentPage;
    if (page && ![_fselected containsObject:page]) { [_fselected removeAllObjects]; [_fselected addObject:page]; [_fanchor release]; _fanchor = [page retain]; }
    NSUInteger index = page ? [_fdocument indexForPage:page] : NSNotFound;
    if (index != NSNotFound) [_fcells scrollRectToVisible:[self _cell:index]];
    _fcells.needsDisplay = YES;
}
- (void)_pagesChanged:(NSNotification *)note
{
    (void)note;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(_takeChanges) object:nil];
    [self performSelector:@selector(_takeChanges) withObject:nil afterDelay:0 inModes:@[NSRunLoopCommonModes]];
}
- (void)_takeChanges
{
    [_fimages removeAllObjects];
    for (PDFPage *page in _fselected.array) if (page.document != _fdocument) [_fselected removeObject:page];
    [self _layoutCells];
}

#pragma mark - Layout

- (NSUInteger)_columns
{
    NSUInteger room = MAX(1, (NSUInteger)(NSWidth(_fscroll.contentView.bounds) / MAX(1, _fthumbnailSize.width)));
    return _fcolumns ? MIN(room, _fcolumns) : room;
}
/* Cells are as large as a thumbnail with its label, spread over the width. */
- (NSRect)_cell:(NSUInteger)index
{
    NSUInteger columns = [self _columns]; CGFloat width = NSWidth(_fcells.bounds) / columns;
    return NSMakeRect(floor(index % columns * width + (width - _fthumbnailSize.width) / 2), index / columns * _fthumbnailSize.height, _fthumbnailSize.width, _fthumbnailSize.height);
}
- (void)_layoutCells
{
    NSSize room = _fscroll.contentSize; NSUInteger columns = [self _columns], count = _fdocument.pageCount;
    [_fcells setFrameSize:NSMakeSize(room.width, MAX(room.height, (count + columns - 1) / columns * _fthumbnailSize.height))];
    _fcells.needsDisplay = YES;
}
- (void)setFrameSize:(NSSize)size { [super setFrameSize:size]; if (_fcells) [self _layoutCells]; }
- (NSInteger)_indexAt:(NSPoint)p
{
    for (NSUInteger i = 0; i < _fdocument.pageCount; i++) if (NSPointInRect(p, [self _cell:i])) return (NSInteger)i;
    return -1;
}
- (void)drawRect:(NSRect)dirty { if (_fbackground.alphaComponent > 0) { [_fbackground set]; NSRectFillUsingOperation(dirty, NSCompositingOperationSourceOver); } }
- (void)_drawCells:(NSRect)dirty
{
    NSFont *font = _ffont ?: [NSFont systemFontOfSize:[NSFont smallSystemFontSize]];
    NSMutableParagraphStyle *centred = [[NSMutableParagraphStyle new] autorelease]; centred.alignment = NSTextAlignmentCenter; centred.lineBreakMode = NSLineBreakByTruncatingMiddle;
    CGFloat label = ceil(font.ascender - font.descender) + 4;
    PDFDisplayBox box = self.PDFView ? self.PDFView.displayBox : kPDFDisplayBoxCropBox;
    for (NSUInteger i = 0; i < _fdocument.pageCount; i++) {
        NSRect cell = [self _cell:i];
        if (!NSIntersectsRect(cell, dirty)) continue;
        PDFPage *page = [_fdocument pageAtIndex:i]; BOOL selected = [_fselected containsObject:page];
        NSRect room = NSMakeRect(NSMinX(cell) + 6, NSMinY(cell) + 6, NSWidth(cell) - 12, NSHeight(cell) - label - 10);
        if (room.size.width <= 0 || room.size.height <= 0) continue;
        NSImage *image = [_fimages objectForKey:page];
        if (!image) {
            CGFloat dense = self.window ? self.window.backingScaleFactor : 1;
            image = [page thumbnailOfSize:NSMakeSize(room.size.width * dense, room.size.height * dense) forBox:box];
            if (image) [_fimages setObject:image forKey:page];
        }
        CGFloat fit = image.size.width > 0 && image.size.height > 0 ? MIN(room.size.width / image.size.width, room.size.height / image.size.height) : 0;
        NSSize size = NSMakeSize(image.size.width * fit, image.size.height * fit);
        NSRect at = NSMakeRect(NSMidX(room) - size.width / 2, NSMidY(room) - size.height / 2, size.width, size.height);
        if (selected) { [[NSColor selectedContentBackgroundColor] set]; [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(at, -4, -4) xRadius:4 yRadius:4] fill]; }
        [[NSColor whiteColor] set]; NSRectFill(at);
        [image drawInRect:at fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
        [[NSColor separatorColor] set]; NSFrameRectWithWidthUsingOperation(at, 0.5, NSCompositingOperationSourceOver);
        NSString *name = page.label ?: [NSString stringWithFormat:@"%lu", (unsigned long)i + 1];
        [name drawInRect:NSMakeRect(NSMinX(cell), NSMaxY(cell) - label, NSWidth(cell), label)
          withAttributes:@{ NSFontAttributeName: font, NSForegroundColorAttributeName: [NSColor labelColor], NSParagraphStyleAttributeName: centred }];
    }
    if (_fdropAt >= 0 && _fdocument.pageCount) {
        BOOL end = (NSUInteger)_fdropAt >= _fdocument.pageCount; NSRect cell = [self _cell:end ? _fdocument.pageCount - 1 : (NSUInteger)_fdropAt];
        [[NSColor controlAccentColor] set];
        if ([self _columns] > 1) NSRectFill(NSMakeRect(end ? NSMaxX(cell) - 1 : NSMinX(cell) - 1, NSMinY(cell) + 4, 2, NSHeight(cell) - 8));
        else NSRectFill(NSMakeRect(NSMinX(cell) + 4, end ? NSMaxY(cell) - 2 : NSMinY(cell), NSWidth(cell) - 8, 2));
    }
}

#pragma mark - Settings

- (NSColor *)backgroundColor { return _fbackground; }
- (void)setBackgroundColor:(NSColor *)color { if (_fbackground == color) return; [_fbackground release]; _fbackground = [color copy]; self.needsDisplay = YES; }
- (NSSize)thumbnailSize { return _fthumbnailSize; }
- (void)setThumbnailSize:(NSSize)size { _fthumbnailSize = NSMakeSize(MAX(1, size.width), MAX(1, size.height)); [_fimages removeAllObjects]; [self _layoutCells]; }
- (NSUInteger)maximumNumberOfColumns { return _fcolumns; }
- (void)setMaximumNumberOfColumns:(NSUInteger)columns { _fcolumns = columns; [self _layoutCells]; }
- (NSFont *)labelFont { return _ffont; }
- (void)setLabelFont:(NSFont *)font { if (_ffont == font) return; [_ffont release]; _ffont = [font copy]; _fcells.needsDisplay = YES; }
- (BOOL)allowsDragging { return _fdrag; }
- (void)setAllowsDragging:(BOOL)value { _fdrag = value; if (value) [self registerForDraggedTypes:@[NSPasteboardTypePDF, NSPasteboardTypeFileURL]]; else [self unregisterDraggedTypes]; }
- (BOOL)allowsMultipleSelection { return _fmulti; }
- (void)setAllowsMultipleSelection:(BOOL)value { _fmulti = value; }

#pragma mark - Selecting

/* In the document's order; nil without one. */
- (NSArray *)selectedPages
{
    if (!_fdocument) return nil;
    return [_fselected.array sortedArrayUsingComparator:^NSComparisonResult(PDFPage *a, PDFPage *b) {
        NSUInteger i = [_fdocument indexForPage:a], j = [_fdocument indexForPage:b]; return i < j ? NSOrderedAscending : i > j ? NSOrderedDescending : NSOrderedSame;
    }];
}
- (BOOL)acceptsFirstResponder { return YES; }
- (void)_select:(PDFPage *)page flags:(NSEventModifierFlags)flags
{
    if (_fmulti && flags & NSEventModifierFlagShift && _fanchor) {
        NSUInteger a = [_fdocument indexForPage:_fanchor], b = [_fdocument indexForPage:page];
        [_fselected removeAllObjects];
        if (a != NSNotFound) for (NSUInteger i = MIN(a, b); i <= MAX(a, b); i++) [_fselected addObject:[_fdocument pageAtIndex:i]];
    } else if (_fmulti && flags & NSEventModifierFlagCommand) {
        if ([_fselected containsObject:page] && _fselected.count > 1) { [_fselected removeObject:page]; _fcells.needsDisplay = YES; return; }
        [_fselected addObject:page];
    } else { [_fselected removeAllObjects]; [_fselected addObject:page]; }
    if (!(flags & NSEventModifierFlagShift) || !_fanchor) { [_fanchor release]; _fanchor = [page retain]; }
    _fcells.needsDisplay = YES;
    [self.PDFView goToPage:page];
}
- (void)mouseDown:(NSEvent *)event
{
    [self.window makeFirstResponder:self];
    _fpressedAt = [_fcells convertPoint:event.locationInWindow fromView:nil];
    NSInteger index = [self _indexAt:_fpressedAt];
    _fpressed = index >= 0;
    if (index < 0) return;
    PDFPage *page = [_fdocument pageAtIndex:(NSUInteger)index];
    /* one of several stays with them, as they may be dragged */
    if (_fdrag && [_fselected containsObject:page] && _fselected.count > 1 && !(event.modifierFlags & (NSEventModifierFlagShift | NSEventModifierFlagCommand))) return;
    [self _select:page flags:event.modifierFlags];
}
- (void)mouseUp:(NSEvent *)event
{
    if (!_fpressed) return;
    _fpressed = NO;
    NSInteger index = [self _indexAt:[_fcells convertPoint:event.locationInWindow fromView:nil]];
    if (index >= 0 && _fselected.count > 1 && !(event.modifierFlags & (NSEventModifierFlagShift | NSEventModifierFlagCommand))) [self _select:[_fdocument pageAtIndex:(NSUInteger)index] flags:0];
}
- (void)keyDown:(NSEvent *)event
{
    NSString *keys = event.charactersIgnoringModifiers; unichar key = keys.length ? [keys characterAtIndex:0] : 0;
    PDFPage *last = self.PDFView.currentPage; NSInteger count = (NSInteger)_fdocument.pageCount, columns = (NSInteger)[self _columns];
    NSInteger to = last ? (NSInteger)[_fdocument indexForPage:last] : 0;
    switch (key) {
    case NSUpArrowFunctionKey: to -= columns; break;
    case NSDownArrowFunctionKey: to += columns; break;
    case NSLeftArrowFunctionKey: to--; break;
    case NSRightArrowFunctionKey: to++; break;
    case NSHomeFunctionKey: to = 0; break;
    case NSEndFunctionKey: to = count - 1; break;
    default: [super keyDown:event]; return;
    }
    if (to >= 0 && to < count) [self _select:[_fdocument pageAtIndex:(NSUInteger)to] flags:event.modifierFlags & NSEventModifierFlagShift];
}

#pragma mark - Dragging

- (NSDragOperation)draggingSession:(NSDraggingSession *)session sourceOperationMaskForDraggingContext:(NSDraggingContext)context
{
    (void)session;
    return context == NSDraggingContextWithinApplication ? NSDragOperationMove | NSDragOperationCopy : NSDragOperationCopy;
}
- (void)mouseDragged:(NSEvent *)event
{
    NSPoint p = [_fcells convertPoint:event.locationInWindow fromView:nil];
    if (!_fdrag || !_fpressed || hypot(p.x - _fpressedAt.x, p.y - _fpressedAt.y) < 4) return;
    _fpressed = NO;
    NSArray *pages = self.selectedPages; NSData *data = PDFWritePages(pages, nil, @{});
    if (!pages.count || !data) return;
    NSPasteboardItem *item = [[NSPasteboardItem new] autorelease]; [item setData:data forType:NSPasteboardTypePDF];
    NSDraggingItem *dragged = [[[NSDraggingItem alloc] initWithPasteboardWriter:item] autorelease];
    PDFPage *first = pages[0]; NSImage *image = [_fimages objectForKey:first] ?: [first thumbnailOfSize:_fthumbnailSize forBox:kPDFDisplayBoxCropBox];
    NSRect cell = [self convertRect:[self _cell:[_fdocument indexForPage:first]] fromView:_fcells];
    [dragged setDraggingFrame:cell contents:image];
    [self beginDraggingSessionWithItems:@[dragged] event:event source:self];
}
- (NSInteger)_dropFor:(id<NSDraggingInfo>)info
{
    NSPoint p = [_fcells convertPoint:info.draggingLocation fromView:nil]; NSUInteger count = _fdocument.pageCount; BOOL across = [self _columns] > 1;
    for (NSUInteger i = 0; i < count; i++) {
        NSRect cell = [self _cell:i];
        if (across ? (p.y < NSMaxY(cell) && p.x < NSMidX(cell)) : p.y < NSMidY(cell)) return (NSInteger)i;
    }
    return (NSInteger)count;
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info
{
    if (!_fdrag || !_fdocument) return NSDragOperationNone;
    NSInteger at = [self _dropFor:info];
    if (at != _fdropAt) { _fdropAt = at; _fcells.needsDisplay = YES; }
    return info.draggingSource == self ? NSDragOperationMove : NSDragOperationCopy;
}
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)info { return [self draggingEntered:info]; }
- (void)draggingExited:(id<NSDraggingInfo>)info { (void)info; _fdropAt = -1; _fcells.needsDisplay = YES; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)info
{
    NSInteger at = [self _dropFor:info]; _fdropAt = -1;
    NSMutableArray *pages = [NSMutableArray array];
    if (info.draggingSource == self) {
        /* they leave their places first */
        for (PDFPage *page in self.selectedPages) {
            NSUInteger from = [_fdocument indexForPage:page];
            if (from == NSNotFound) continue;
            [pages addObject:page]; [_fdocument removePageAtIndex:from];
            if ((NSInteger)from < at) at--;
        }
    } else {
        NSURL *url = [[info.draggingPasteboard readObjectsForClasses:@[[NSURL class]] options:@{ NSPasteboardURLReadingFileURLsOnlyKey: @YES }] firstObject];
        NSData *data = url ? nil : [info.draggingPasteboard dataForType:NSPasteboardTypePDF];
        PDFDocument *other = url ? [[[PDFDocument alloc] initWithURL:url] autorelease] : data ? [[[PDFDocument alloc] initWithData:data] autorelease] : nil;
        for (NSUInteger i = 0; i < other.pageCount; i++) [pages addObject:[[[other pageAtIndex:i] copy] autorelease]];
    }
    if (!pages.count) return NO;
    for (PDFPage *page in pages) [_fdocument insertPage:page atIndex:(NSUInteger)at++];
    [_fselected removeAllObjects]; [_fselected addObjectsFromArray:pages];
    [[NSNotificationCenter defaultCenter] postNotificationName:PDFThumbnailViewDocumentEditedNotification object:self];
    [self _takeChanges];
    return YES;
}
@end
