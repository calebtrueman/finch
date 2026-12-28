/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The parts of a window: the lists and their keys, an item of the icon view, the path, the line for work. */
#import "Files.h"
#import <QuickLookThumbnailing/QuickLookThumbnailing.h>

NSFont *
technical_font(CGFloat size)
{
    return [NSFont monospacedSystemFontOfSize:size weight:NSFontWeightRegular];
}

NSTextField *
plain_label(NSString *text)
{
    NSTextField *f = [NSTextField labelWithString:text];
    f.lineBreakMode = NSLineBreakByTruncatingMiddle;
    return f;
}

#pragma mark - Lists

/* The keys both lists have beyond the arrows; NO: not one of them. */
static BOOL
file_key(id<FileKeys> keys, NSEvent *e)
{
    NSEventModifierFlags held = e.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagOption | NSEventModifierFlagControl | NSEventModifierFlagShift);
    if (held)
        return NO;
    switch (e.keyCode) {
    case 49:
        [keys previewSelected:nil];
        return YES;
    case 36:
    case 76:
        [keys renameSelected:nil];
        return YES;
    }
    return NO;
}

/* The key view loop, whatever the list makes of a tab. */
static BOOL
tab_key(NSView *v, NSEvent *e)
{
    if (e.keyCode != 48 || (e.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagOption | NSEventModifierFlagControl)))
        return NO;
    if (e.modifierFlags & NSEventModifierFlagShift)
        [v.window selectKeyViewPrecedingView:v];
    else
        [v.window selectKeyViewFollowingView:v];
    return YES;
}

static void
focus_changed(NSView *list)
{
    /* (the window makes it the first responder after this returns) */
    dispatch_async(dispatch_get_main_queue(), ^{
        for (NSView *v = list; v; v = v.superview)
            if ([v isKindOfClass:FocusFrame.class])
                v.needsDisplay = YES;
    });
}

@implementation FileTable
- (void)keyDown:(NSEvent *)e
{
    if (!file_key(self.keys, e) && !tab_key(self, e))
        [super keyDown:e];
}
- (NSMenu *)menuForEvent:(NSEvent *)e { return [self.keys menuForItem:[self rowAtPoint:[self convertPoint:e.locationInWindow fromView:nil]]]; }
- (BOOL)becomeFirstResponder { focus_changed(self); return [super becomeFirstResponder]; }
- (BOOL)resignFirstResponder { focus_changed(self); return [super resignFirstResponder]; }
@end

@implementation PlaceTable
- (NSMenu *)menuForEvent:(NSEvent *)e { return self.menuOfRow ? self.menuOfRow([self rowAtPoint:[self convertPoint:e.locationInWindow fromView:nil]]) : nil; }
- (void)keyDown:(NSEvent *)e
{
    if (!tab_key(self, e))
        [super keyDown:e];
}
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)becomeFirstResponder { focus_changed(self); return [super becomeFirstResponder]; }
- (BOOL)resignFirstResponder { focus_changed(self); return [super resignFirstResponder]; }
@end

@implementation FileGrid
- (void)keyDown:(NSEvent *)e
{
    if (!file_key(self.keys, e) && !tab_key(self, e))
        [super keyDown:e];
}
- (NSMenu *)menuForEvent:(NSEvent *)e
{
    NSIndexPath *p = [self indexPathForItemAtPoint:[self convertPoint:e.locationInWindow fromView:nil]];
    return [self.keys menuForItem:p ? p.item : -1];
}
- (void)mouseDown:(NSEvent *)e
{
    NSIndexPath *at = [self indexPathForItemAtPoint:[self convertPoint:e.locationInWindow fromView:nil]];
    _held = at ? at.item : -1;
    if (e.clickCount == 2 && at)
        [self.keys openSelected:nil];
    else
        [super mouseDown:e];
}
- (BOOL)becomeFirstResponder { focus_changed(self); return [super becomeFirstResponder]; }
- (BOOL)resignFirstResponder { focus_changed(self); return [super resignFirstResponder]; }
@end

@implementation FocusFrame {
    __weak NSView *_list;
}

- (instancetype)initWithFrame:(NSRect)frame list:(NSView *)list
{
    if ((self = [super initWithFrame:frame])) {
        _list = list;
        NSScrollView *s = [[NSScrollView alloc] initWithFrame:NSInsetRect(self.bounds, 2, 2)];
        s.documentView = list;
        s.hasVerticalScroller = YES;
        s.autohidesScrollers = YES;
        s.borderType = NSNoBorder;
        s.drawsBackground = NO;
        s.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [self addSubview:s];
    }
    return self;
}

- (void)viewDidMoveToWindow
{
    [NSNotificationCenter.defaultCenter removeObserver:self];
    for (NSNotificationName n in @[ NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification ])
        if (self.window)
            [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(keyChanged:) name:n object:self.window];
}

- (void)keyChanged:(NSNotification *)n { self.needsDisplay = YES; }

- (void)drawRect:(NSRect)dirty
{
    NSColor *back = [_list isKindOfClass:PlaceTable.class] ? NSColor.windowBackgroundColor : NSColor.controlBackgroundColor;
    [back setFill];
    NSRectFill(self.bounds);
    if (self.window.isKeyWindow && self.window.firstResponder == _list) {
        [NSColor.controlAccentColor setFill];
        NSFrameRectWithWidth(self.bounds, 2);
    }
}

@end

#pragma mark - A name in the list

@implementation NameCell {
    NSImageView *_dots;
}

- (void)setTags:(NSArray<NSString *> *)tags
{
    _tags = tags;
    if (!_dots && tags.count) {
        _dots = [[NSImageView alloc] initWithFrame:NSZeroRect];
        _dots.imageScaling = NSImageScaleNone;
        _dots.autoresizingMask = NSViewMinXMargin;
        [_dots unregisterDraggedTypes];
        [self addSubview:_dots];
    }
    NSImage *i = tag_dots(tags);
    _dots.image = i;
    _dots.toolTip = [tags componentsJoinedByString:@", "];
    [_dots setAccessibilityLabel:i.accessibilityDescription];
    CGFloat w = NSWidth(self.bounds), room = i ? i.size.width + 6 : 0, x = NSMinX(self.textField.frame);
    _dots.frame = NSMakeRect(w - i.size.width, 7, i.size.width, 10);
    NSRect f = self.textField.frame;
    f.size.width = MAX(0, w - x - room);
    self.textField.frame = f;
}

@end

#pragma mark - An item among the icons

@interface GridItemView : NSView
@property (weak) GridItem *owner;
@end

@implementation GridItem {
    NSImageView *_picture, *_dots;
}

- (void)loadView
{
    GridItemView *v = [[GridItemView alloc] initWithFrame:NSMakeRect(0, 0, 116, 116)];
    v.owner = self;
    _picture = [[NSImageView alloc] initWithFrame:NSMakeRect(26, 44, 64, 64)];
    _picture.imageScaling = NSImageScaleProportionallyUpOrDown;
    [_picture unregisterDraggedTypes];
    _nameField = [NSTextField wrappingLabelWithString:@""];
    _nameField.frame = NSMakeRect(4, 6, 108, 34);
    _nameField.alignment = NSTextAlignmentCenter;
    _nameField.font = [NSFont systemFontOfSize:12];
    _nameField.maximumNumberOfLines = 2;
    _nameField.selectable = NO;
    _nameField.cell.truncatesLastVisibleLine = YES;
    _dots = [[NSImageView alloc] initWithFrame:NSMakeRect(82, 98, 28, 10)];
    _dots.imageAlignment = NSImageAlignRight;
    _dots.imageScaling = NSImageScaleNone;
    [_dots unregisterDraggedTypes];
    for (NSView *p in @[ _picture, _nameField, _dots ])
        [v addSubview:p];
    self.view = v;
    self.textField = _nameField;
    self.imageView = _picture;
}

- (void)setSelected:(BOOL)selected
{
    [super setSelected:selected];
    self.view.needsDisplay = YES;
}

- (void)setItem:(FileItem *)item
{
    _item = item;
    _nameField.stringValue = item.name;
    _picture.image = item.icon;
    _nameField.toolTip = item.name;
    _dots.image = tag_dots(item.tags);
    _dots.toolTip = [item.tags componentsJoinedByString:@", "];
    [_dots setAccessibilityLabel:_dots.image.accessibilityDescription];
    [self preview];
}

/* A picture of what is in the file, when it has one worth showing. */
- (void)preview
{
    static NSCache<NSString *, NSImage *> *kept;
    if (!kept) {
        kept = [NSCache new];
        kept.countLimit = 500;
    }
    FileItem *item = _item;
    UTType *t = [UTType typeWithFilenameExtension:item.url.pathExtension];
    if (item.folder || item.app || !([t conformsToType:UTTypeImage] || [t conformsToType:UTTypePDF]))
        return;
    NSString *key = [NSString stringWithFormat:@"%@ %f", item.url.path, item.modified.timeIntervalSince1970];
    NSImage *had = [kept objectForKey:key];
    if (had) {
        _picture.image = had;
        return;
    }
    QLThumbnailGenerationRequest *r = [[QLThumbnailGenerationRequest alloc] initWithFileAtURL:item.url size:NSMakeSize(64, 64)
                                                                                        scale:NSScreen.mainScreen.backingScaleFactor ?: 2
                                                                          representationTypes:QLThumbnailGenerationRequestRepresentationTypeThumbnail];
    __weak GridItem *me = self;
    [QLThumbnailGenerator.sharedGenerator generateBestRepresentationForRequest:r
                                                             completionHandler:^(QLThumbnailRepresentation *rep, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            NSImage *image = rep.NSImage;
            if (!image)
                return;
            [kept setObject:image forKey:key];
            GridItem *g = me;
            if (g && g->_item == item)
                g->_picture.image = image;
        });
    }];
}

@end

@implementation GridItemView
/* Selected as a control is: a plate, with a rule below so that colour isn't all there is to see. */
- (void)drawRect:(NSRect)dirty
{
    if (!self.owner.selected)
        return;
    BOOL focused = self.window.isKeyWindow && self.window.firstResponder == self.owner.collectionView;
    NSRect r = NSInsetRect(self.bounds, 2, 2);
    [(focused ? NSColor.selectedControlColor : NSColor.unemphasizedSelectedContentBackgroundColor) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:3 yRadius:3] fill];
    [(focused ? NSColor.controlAccentColor : NSColor.secondaryLabelColor) setFill];
    NSRectFill(NSMakeRect(NSMinX(r), NSMinY(r), NSWidth(r), 2));
}
@end

#pragma mark - The path

@interface PathStep : NSButton
@property (copy) NSURL *folder;
@property (weak) PathBar *bar;
@end

@implementation PathStep {
    BOOL _over;
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info
{
    NSDragOperation op = self.bar.dragged ? self.bar.dragged(info, _folder, NO) : NSDragOperationNone;
    _over = op != NSDragOperationNone;
    self.needsDisplay = YES;
    return op;
}
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)info { return [self draggingEntered:info]; }
- (void)draggingExited:(id<NSDraggingInfo>)info
{
    _over = NO;
    self.needsDisplay = YES;
}
- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)info { return YES; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)info
{
    [self draggingExited:info];
    return self.bar.dragged(info, _folder, YES) != NSDragOperationNone;
}
- (void)drawRect:(NSRect)dirty
{
    if (_over) {
        [NSColor.selectedControlColor setFill];
        [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:3 yRadius:3] fill];
    }
    [super drawRect:dirty];
}
@end

@implementation PathBar

- (void)setFolder:(NSURL *)folder
{
    _folder = [folder copy];
    [self arrange];
}

- (void)setFrameSize:(NSSize)size
{
    BOOL wider = size.width != self.frame.size.width;
    [super setFrameSize:size];
    if (wider)
        [self arrange];
}

- (void)step:(PathStep *)s
{
    if (self.go)
        self.go(s.folder);
}

/* From the home (or the volume) down; what doesn't fit is left out at the beginning. */
- (void)arrange
{
    for (NSView *v in self.subviews.copy)
        [v removeFromSuperview];
    if (!_folder)
        return;
    NSURL *home = [NSURL fileURLWithPath:NSHomeDirectory() isDirectory:YES];
    NSMutableArray<NSURL *> *way = [NSMutableArray array];
    for (NSURL *u = _folder;; u = u.URLByDeletingLastPathComponent) {
        [way insertObject:u atIndex:0];
        if (u.path.length <= 1 || same_file(u, home))
            break;
    }
    NSDictionary *look = @{NSFontAttributeName : [NSFont systemFontOfSize:11]};
    CGFloat gap = 14, dots = 16, x = 0, total = 0;
    NSMutableArray<NSNumber *> *widths = [NSMutableArray array];
    for (NSURL *u in way) {
        CGFloat w = MIN(180, ceil([(same_file(u, home) ? @"Home" : shown_name(u)) sizeWithAttributes:look].width) + 4);
        [widths addObject:@(w)];
        total += w + gap;
    }
    NSUInteger first = 0;
    for (; total - gap > NSWidth(self.bounds) && first + 1 < way.count; first++)
        total -= widths[first].doubleValue + gap - (first == 0 ? dots : 0);
    void (^mark)(NSString *, CGFloat) = ^(NSString *text, CGFloat at) {
        NSTextField *l = [NSTextField labelWithString:text];
        l.font = [NSFont systemFontOfSize:11];
        l.textColor = NSColor.secondaryLabelColor;
        l.frame = NSMakeRect(at, 3, 16, 15);
        [self addSubview:l];
    };
    if (first) {
        mark(@"…", 0);
        x = dots;
    }
    for (NSUInteger i = first; i < way.count; i++) {
        PathStep *b = [[PathStep alloc] initWithFrame:NSMakeRect(x, 0, MIN(widths[i].doubleValue, MAX(20, NSWidth(self.bounds) - x)), 20)];
        BOOL here = i + 1 == way.count;
        b.bordered = NO;
        b.attributedTitle = [[NSAttributedString alloc] initWithString:same_file(way[i], home) ? @"Home" : shown_name(way[i])
                                                            attributes:@{NSFontAttributeName : [NSFont systemFontOfSize:11 weight:here ? NSFontWeightMedium : NSFontWeightRegular],
                                                                         NSForegroundColorAttributeName : here ? NSColor.labelColor : NSColor.secondaryLabelColor}];
        b.lineBreakMode = NSLineBreakByTruncatingMiddle;
        b.folder = way[i];
        b.bar = self;
        b.target = self;
        b.action = @selector(step:);
        [b registerForDraggedTypes:@[ NSPasteboardTypeFileURL ]];
        [self addSubview:b];
        x = NSMaxX(b.frame);
        if (!here)
            mark(@"/", x + 2);
        x += gap;
    }
}

@end

#pragma mark - The line for work

@implementation WorkLine {
    NSTextField *_title, *_detail;
    NSProgressIndicator *_bar;
    NSButton *_stop;
}

- (instancetype)initWithFrame:(NSRect)f
{
    if ((self = [super initWithFrame:f])) {
        _title = plain_label(@"");
        _title.font = [NSFont systemFontOfSize:12];
        _title.frame = NSMakeRect(12, 9, 200, 17);
        _bar = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(220, 8, NSWidth(f) - 460, 18)];
        _bar.maxValue = 1;
        _bar.autoresizingMask = NSViewWidthSizable;
        _detail = plain_label(@"");
        _detail.font = technical_font(10);
        _detail.textColor = NSColor.secondaryLabelColor;
        _detail.frame = NSMakeRect(NSWidth(f) - 230, 10, 150, 15);
        _detail.autoresizingMask = NSViewMinXMargin;
        _stop = [NSButton buttonWithTitle:@"Stop" target:self action:@selector(stop:)];
        _stop.frame = NSMakeRect(NSWidth(f) - 76, 4, 68, 26);
        _stop.autoresizingMask = NSViewMinXMargin;
        for (NSView *v in @[ _title, _bar, _detail, _stop ])
            [self addSubview:v];
    }
    return self;
}

- (void)stop:(id)sender
{
    [_work stop];
    _stop.enabled = NO;
}

- (void)refresh
{
    if (!_work) /* (it is shown only if it takes a while) */
        return;
    double f = _work.fraction;
    _title.stringValue = _work.title;
    _detail.stringValue = _work.detail;
    _bar.indeterminate = f < 0;
    _bar.doubleValue = MAX(0, f);
    _stop.enabled = !_work.stopped;
}

- (void)drawRect:(NSRect)dirty
{
    [NSColor.separatorColor setFill];
    NSRectFillUsingOperation(NSMakeRect(0, NSMaxY(self.bounds) - 1, NSWidth(self.bounds), 1), NSCompositingOperationSourceOver);
}

@end
