/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The list of panes, and the form a pane is laid out in. */
#import "Settings.h"

enum { kMargin = 28, kNames = 150, kGap = 14 }; /* a row: a name, right-aligned to its control */

NSFont *
technical_font(CGFloat size)
{
    return [NSFont monospacedSystemFontOfSize:size weight:NSFontWeightRegular];
}

NSPopUpButton *
popup(NSString *says, id target, SEL action)
{
    NSPopUpButton *p = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, 260, 26) pullsDown:NO];
    p.target = target;
    p.action = action;
    [p setAccessibilityLabel:says];
    return p;
}

NSTextField *
field(NSString *says, id delegate)
{
    NSTextField *f = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 260, 24)];
    f.delegate = delegate;
    f.cell.scrollable = YES;
    f.cell.wraps = NO;
    [f setAccessibilityLabel:says];
    return f;
}

#pragma mark - Pane

@implementation Pane {
    Form *_form;
}

- (NSString *)key { return @""; }
- (NSString *)name { return @""; }
- (NSString *)symbol { return @""; }
- (void)fill:(Form *)form {}
- (void)refresh {}
- (NSView *)foot { return nil; }

- (Form *)form
{
    if (!_form) {
        _form = [[Form alloc] initWithFrame:NSMakeRect(0, 0, 480, 100)];
        _form.autoresizingMask = NSViewWidthSizable;
        [self fill:_form];
        [self refresh];
        [_form settle];
    }
    return _form;
}

@end

#pragma mark - Form

@implementation Form {
    NSMutableArray<NSDictionary *> *_rows;
}

- (BOOL)isFlipped { return YES; }

- (void)add:(NSString *)kind name:(NSTextField *)name view:(NSView *)view wide:(BOOL)wide
{
    _rows = _rows ?: [NSMutableArray array];
    NSMutableDictionary *d = [@{@"kind" : kind, @"wide" : @(wide)} mutableCopy];
    d[@"name"] = name;
    d[@"view"] = view;
    [_rows addObject:d];
    if (name)
        [self addSubview:name];
    [self addSubview:view];
}

- (void)heading:(NSString *)text
{
    NSTextField *f = [NSTextField labelWithString:text.uppercaseString];
    f.font = technical_font(10);
    f.textColor = NSColor.secondaryLabelColor;
    [f setAccessibilityLabel:text];
    [self add:@"heading" name:nil view:f wide:YES];
}

- (void)row:(NSString *)name control:(NSView *)control wide:(BOOL)wide
{
    NSTextField *f = name.length ? [NSTextField labelWithString:name] : nil;
    f.alignment = NSTextAlignmentRight;
    [self add:@"row" name:f view:control wide:wide];
}

- (NSTextField *)note:(NSString *)text
{
    NSTextField *f = [NSTextField wrappingLabelWithString:text];
    f.font = [NSFont systemFontOfSize:11];
    f.textColor = NSColor.secondaryLabelColor;
    f.selectable = NO;
    [self add:@"note" name:nil view:f wide:YES];
    return f;
}

- (void)settle
{
    CGFloat width = NSWidth(self.frame), y = 20, x = kMargin + kNames + kGap, room = width - x - kMargin;
    BOOL first = YES;
    for (NSDictionary *r in _rows) {
        NSView *v = r[@"view"];
        NSString *kind = r[@"kind"];
        if ([kind isEqualToString:@"heading"]) {
            y += first ? 0 : 18;
            v.frame = NSMakeRect(kMargin, y, width - 2 * kMargin, 15);
            y += 27;
        } else if ([kind isEqualToString:@"note"]) {
            NSTextField *f = (NSTextField *)v;
            if (!f.stringValue.length) {
                f.frame = NSZeroRect;
                continue;
            }
            CGFloat h = ceil([f.cell cellSizeForBounds:NSMakeRect(0, 0, room, 1000)].height);
            f.frame = NSMakeRect(x, y - 4, room, h);
            y += h + 8;
        } else {
            NSSize s = v.frame.size;
            v.frame = NSMakeRect(x, y, [r[@"wide"] boolValue] ? room : MIN(s.width, room), s.height);
            CGFloat middle = MIN(s.height, 26);
            ((NSView *)r[@"name"]).frame = NSMakeRect(kMargin, y + (middle - 17) / 2, kNames, 17);
            y += s.height + 10;
        }
        first = NO;
    }
    [super setFrameSize:NSMakeSize(width, y + 16)];
    self.needsDisplay = YES;
}

- (void)setFrameSize:(NSSize)size
{
    BOOL other = size.width != NSWidth(self.frame);
    [super setFrameSize:size];
    if (other && _rows)
        [self settle];
}

- (void)drawRect:(NSRect)dirty
{
    [NSColor.separatorColor set];
    for (NSDictionary *r in _rows)
        if ([r[@"kind"] isEqualToString:@"heading"])
            NSRectFillUsingOperation(NSMakeRect(kMargin, NSMaxY([r[@"view"] frame]) + 2, NSWidth(self.bounds) - 2 * kMargin, 1), NSCompositingOperationSourceOver);
}

@end

#pragma mark - Lists

@implementation PaneTable

/* The frame draws the ring; it's asked again once the window knows who has the keyboard. */
- (void)focusChanged
{
    NSView *frame = self.enclosingScrollView.superview;
    dispatch_async(dispatch_get_main_queue(), ^{ frame.needsDisplay = YES; });
}
- (BOOL)becomeFirstResponder { [self focusChanged]; return [super becomeFirstResponder]; }
- (BOOL)resignFirstResponder { [self focusChanged]; return [super resignFirstResponder]; }

- (void)keyDown:(NSEvent *)e
{
    if (e.keyCode == 48 && !(e.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagOption | NSEventModifierFlagControl))) {
        if (e.modifierFlags & NSEventModifierFlagShift)
            [self.window selectPreviousKeyView:self];
        else
            [self.window selectNextKeyView:self];
    } else if (e.keyCode == 49 && self.selectedRow >= 0 && [self.target respondsToSelector:@selector(toggleSelected:)])
        [self.target performSelector:@selector(toggleSelected:) withObject:self];
    else
        [super keyDown:e];
}
- (void)toggleSelected:(id)sender {}

@end

@implementation ListFrame {
    __weak NSTableView *_list;
    NSColor *_back;
    BOOL _border;
}

- (instancetype)initWithFrame:(NSRect)frame list:(NSTableView *)list back:(NSColor *)back border:(BOOL)border
{
    if ((self = [super initWithFrame:frame])) {
        _list = list, _back = back, _border = border;
        NSScrollView *s = [[NSScrollView alloc] initWithFrame:NSInsetRect(self.bounds, 2, 2)];
        s.documentView = list;
        s.hasVerticalScroller = YES;
        s.autohidesScrollers = YES;
        s.borderType = NSNoBorder;
        s.drawsBackground = NO;
        s.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        if (!border) { /* (rows don't touch the title bar) */
            NSRect r = s.frame;
            r.size.height -= 8;
            s.frame = r;
        }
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
    [_back set];
    NSRectFill(self.bounds);
    BOOL here = self.window.keyWindow && self.window.firstResponder == _list;
    if (!here && !_border)
        return;
    [here ? NSColor.controlAccentColor : NSColor.separatorColor set];
    NSFrameRectWithWidthUsingOperation(self.bounds, here ? 2 : 1, NSCompositingOperationSourceOver);
}

@end
