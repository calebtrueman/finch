/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * A text field's suggestions (NSTextSuggestionsDelegate, in AppKitOverlayModern.swift): the list under the field
 * while it is edited, what the arrow keys, Return, Escape and clicks do, and the completion shown after what was
 * typed. The delegate is generic, so the overlay hands over blocks that speak of items by number.
 */
#import "NSControl_Finch.h"
#import "NSView_Finch.h"

/* A row, from the overlay: "header" (a section's title), "separator", or an item's "title", "secondary", "image"
 * and "toolTip". */
@interface _FinchSuggestions : NSObject {
@public
    NSTextField *_field; /* not retained: it owns this */
    void (^_ask)(void);
    NSString * (^_complete)(NSInteger);
    void (^_select)(NSInteger);
    NSPanel *_window;
    NSScrollView *_scroller;
    NSMutableArray<NSView *> *_itemViews;
    NSInteger _highlighted; /* -1: none */
    NSString *_typed;       /* what was typed, while a completion is shown after it; else nil */
    BOOL _deleting, _changing;
    NSArray<NSDictionary *> *_rows; /* what was last suggested */
    BOOL _picking;          /* an item was highlighted when the text changed: the first is again */
    BOOL _ending;           /* the field may select its text again: that asks for nothing */
}
- (void)close;
- (void)highlight:(NSInteger)item completing:(BOOL)completing;
- (void)choose:(NSInteger)item;
@end

@interface _FinchSuggestionRow : NSView {
@public
    _FinchSuggestions *_owner;
    NSInteger _item;
}
@end

@implementation _FinchSuggestionRow
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (NSView *)hitTest:(NSPoint)point { return NSPointInRect(point, [self frame]) ? self : nil; }
- (void)drawRect:(NSRect)rect
{
    if (_owner->_highlighted != _item)
        return;
    [[NSColor selectedContentBackgroundColor] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect([self bounds], 5, 0) xRadius:5 yRadius:5] fill];
}
- (void)_finchHighlighted:(BOOL)on
{
    for (NSView *v in [self subviews])
        if ([v isKindOfClass:[NSTextField class]])
            [(NSTextField *)v setTextColor:on ? [NSColor alternateSelectedControlTextColor]
                                             : [v tag] ? [NSColor secondaryLabelColor] : [NSColor labelColor]];
    [self setNeedsDisplay:YES];
}
- (void)mouseDown:(NSEvent *)event
{
    while ([event type] != NSEventTypeLeftMouseUp)
        event = [[self window] nextEventMatchingMask:NSEventMaskLeftMouseUp | NSEventMaskLeftMouseDragged];
    if (NSPointInRect([self convertPoint:[event locationInWindow] fromView:nil], [self bounds]))
        [_owner choose:_item];
}
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityMenuItemRole; }
- (BOOL)isAccessibilityElement { return YES; }
- (NSString *)accessibilityLabel
{
    for (NSView *v in [self subviews])
        if ([v isKindOfClass:[NSTextField class]] && ![v tag])
            return [(NSTextField *)v stringValue];
    return nil;
}
- (BOOL)accessibilityPerformPress
{
    [_owner choose:_item];
    return YES;
}
@end

@interface _FinchSuggestionList : NSView
@end
@implementation _FinchSuggestionList
- (BOOL)isFlipped { return YES; }
@end

@interface _FinchSuggestionsWindow : NSPanel
@end
@implementation _FinchSuggestionsWindow
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

@implementation _FinchSuggestions

- (void)dealloc
{
    [self close];
    [_ask release];
    [_rows release];
    [_complete release];
    [_select release];
    [super dealloc];
}

- (void)close
{
    [[_window parentWindow] removeChildWindow:_window];
    [_window orderOut:nil];
    [_window release];
    _window = nil;
    [_scroller release];
    _scroller = nil;
    [_itemViews release];
    _itemViews = nil;
    [_typed release];
    _typed = nil;
    _highlighted = -1;
}

static NSTextField *
row_label(id text, CGFloat size, NSColor *color)
{
    NSTextField *l = [NSTextField labelWithString:@""];
    [l setFont:[NSFont systemFontOfSize:size]];
    [l setTextColor:color];
    [l setLineBreakMode:NSLineBreakByTruncatingTail];
    if ([text isKindOfClass:[NSAttributedString class]])
        [l setAttributedStringValue:text];
    else
        [l setStringValue:text ?: @""];
    [l sizeToFit];
    return l;
}

/* The rows' places are Apple's: seven points above and below, headers 21 tall, items 22 or, with a second line, 36,
 * separators 9, and the window nine points wider than the field on each side, three below it. */
- (void)showRows:(NSArray<NSDictionary *> *)rows highlight:(BOOL)highlight
{
    [_rows autorelease];
    _rows = [rows copy];
    NSWindow *parent = [_field window];
    if (![rows count] || !parent || ![_field currentEditor]) {
        NSString *typed = [_typed copy];
        [self close];
        [typed release];
        return;
    }
    NSRect field = [parent convertRectToScreen:[_field convertRect:[_field bounds] toView:nil]];
    CGFloat width = field.size.width + 18, y = 7;
    _FinchSuggestionList *list = [[[_FinchSuggestionList alloc] initWithFrame:NSMakeRect(0, 0, width, 10)] autorelease];
    [_itemViews release];
    _itemViews = [[NSMutableArray alloc] init];
    for (NSDictionary *row in rows) {
        if (row[@"separator"] || row[@"header"]) {
            CGFloat h = row[@"header"] ? 21 : 9;
            NSBox *line = [[[NSBox alloc] initWithFrame:NSMakeRect(14, y + (row[@"header"] ? 20 : 4), width - 28, 1)] autorelease];
            [line setBoxType:NSBoxSeparator];
            [list addSubview:line];
            if (row[@"header"]) {
                NSTextField *l = row_label(row[@"header"], 11, [NSColor secondaryLabelColor]);
                [l setFrameOrigin:NSMakePoint(11, y + 3)];
                [list addSubview:l];
            }
            y += h;
            continue;
        }
        CGFloat h = row[@"secondary"] ? 36 : 22, x = 11;
        _FinchSuggestionRow *r = [[[_FinchSuggestionRow alloc] initWithFrame:NSMakeRect(0, y, width, h)] autorelease];
        r->_owner = self;
        r->_item = (NSInteger)[_itemViews count];
        [r setToolTip:row[@"toolTip"]];
        if (row[@"image"]) {
            NSImageView *image = [[[NSImageView alloc] initWithFrame:NSMakeRect(13, (h - 16) / 2, 16, 16)] autorelease];
            [image setImage:row[@"image"]];
            [r addSubview:image];
            x += 21;
        }
        NSTextField *title = row_label(row[@"title"], 13, [NSColor labelColor]);
        [title setFrame:NSMakeRect(x, 3, width - x - 13, 16)];
        [r addSubview:title];
        if (row[@"secondary"]) {
            NSTextField *second = row_label(row[@"secondary"], 11, [NSColor secondaryLabelColor]);
            [second setTag:1];
            [second setFrame:NSMakeRect(x, 19, width - x - 13, 14)];
            [r addSubview:second];
        }
        [list addSubview:r];
        [_itemViews addObject:r];
        y += h;
    }
    CGFloat height = y + 7;
    [list setFrameSize:NSMakeSize(width, height)];
    NSRect screen = [([parent screen] ?: [NSScreen mainScreen]) visibleFrame];
    CGFloat top = NSMinY(field) - 3, shown = height;
    if (!NSIsEmptyRect(screen) && top - NSMinY(screen) >= 44)
        shown = MIN(height, top - NSMinY(screen));
    NSRect frame = NSMakeRect(NSMinX(field) - 9, top - shown, width, shown);
    if (!_window) {
        _window = [[_FinchSuggestionsWindow alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                                               backing:NSBackingStoreBuffered defer:YES];
        [_window setReleasedWhenClosed:NO];
        [_window setHasShadow:YES];
        [_window setOpaque:NO];
        [_window setBackgroundColor:[NSColor clearColor]];
        [_window setBecomesKeyOnlyIfNeeded:YES];
        NSVisualEffectView *back = [[[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, width, shown)] autorelease];
        [back setMaterial:NSVisualEffectMaterialMenu];
        [back setState:NSVisualEffectStateActive];
        [_window setContentView:back];
        _scroller = [[NSScrollView alloc] initWithFrame:[back bounds]];
        [_scroller setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
        [_scroller setDrawsBackground:NO];
        [_scroller setAutohidesScrollers:YES];
        [_scroller setHasVerticalScroller:YES];
        [back addSubview:_scroller];
    }
    [_window setAppearance:[_field effectiveAppearance]];
    [_window setFrame:frame display:NO];
    [_scroller setDocumentView:list];
    if ([_window parentWindow] != parent)
        [parent addChildWindow:_window ordered:NSWindowAbove];
    _highlighted = -1;
    if ((highlight || _picking) && [_itemViews count])
        [self highlight:0 completing:!_deleting];
    [_window display];
}

/* The field's text: what was typed, and after it, selected, what the highlighted item would make of it. */
- (void)showCompletion:(NSString *)completion
{
    NSTextView *editor = (NSTextView *)[_field currentEditor];
    if (!editor)
        return;
    NSString *typed = [[(_typed ?: [editor string]) copy] autorelease], *text = typed;
    if ([completion length]) {
        if ([completion length] >= [typed length] &&
            [completion rangeOfString:typed options:NSCaseInsensitiveSearch | NSAnchoredSearch].location != NSNotFound)
            text = [typed stringByAppendingString:[completion substringFromIndex:[typed length]]];
        else
            text = [typed length] ? [NSString stringWithFormat:@"%@ — %@", typed, completion] : completion;
    }
    [_typed release];
    _typed = text == typed ? nil : [typed copy];
    if (![[editor string] isEqualToString:text]) {
        _changing = YES;
        [editor setString:text];
        _changing = NO;
    }
    [editor setSelectedRange:NSMakeRange([typed length], [text length] - [typed length])];
}

- (void)highlight:(NSInteger)item completing:(BOOL)completing
{
    NSInteger old = _highlighted;
    _highlighted = item;
    if (completing && item >= 0 && item == old) /* (down again on the last one) */
        [self showCompletion:nil];
    if (old >= 0 && old < (NSInteger)[_itemViews count] && old != item)
        [(_FinchSuggestionRow *)_itemViews[(NSUInteger)old] _finchHighlighted:NO];
    if (item >= 0) {
        _FinchSuggestionRow *row = (_FinchSuggestionRow *)_itemViews[(NSUInteger)item];
        [row _finchHighlighted:YES];
        [row scrollRectToVisible:[row bounds]];
    }
    if (completing)
        [self showCompletion:item >= 0 ? _complete(item) : nil];
}

- (void)choose:(NSInteger)item
{
    [self retain];
    if (item != _highlighted)
        [self highlight:item completing:YES];
    void (^select)(NSInteger) = [[_select retain] autorelease];
    [self close];
    select(item);
    [self release];
}

- (BOOL)doCommandBySelector:(SEL)selector editor:(NSTextView *)editor
{
    _deleting = selector == @selector(deleteBackward:) || selector == @selector(deleteForward:) || selector == @selector(delete:) ||
                selector == @selector(deleteWordBackward:) || selector == @selector(deleteWordForward:) ||
                selector == @selector(deleteToBeginningOfLine:) || selector == @selector(deleteToEndOfLine:);
    if (!_window && selector == @selector(cancelOperation:) && [_rows count]) { /* (brings back what there was) */
        _picking = NO;
        [self showRows:[[_rows retain] autorelease] highlight:NO];
        return YES;
    }
    if (!_window)
        return NO;
    NSInteger count = (NSInteger)[_itemViews count];
    if (selector == @selector(moveDown:)) {
        if (count)
            [self highlight:MIN(_highlighted + 1, count - 1) completing:YES];
        return YES;
    }
    if (selector == @selector(moveUp:)) {
        [self highlight:MAX(_highlighted - 1, -1) completing:YES];
        return YES;
    }
    if (selector == @selector(cancelOperation:)) {
        if (_typed)
            [self showCompletion:nil];
        [self close];
        return YES;
    }
    if (_highlighted >= 0 && (selector == @selector(insertNewline:) || selector == @selector(moveRight:))) {
        [self choose:_highlighted];
        if (selector == @selector(moveRight:))
            [editor setSelectedRange:NSMakeRange([[editor string] length], 0)];
        return YES;
    }
    return NO;
}

@end

static const char suggestions_key;

static _FinchSuggestions *
suggestions_of(NSTextField *field)
{
    return objc_getAssociatedObject(field, &suggestions_key);
}

/* For the overlay. */
FINCH_PRIVATE void FinchAppKitSwiftAttachSuggestions(NSTextField *field, void (^ask)(void), NSString * (^complete)(NSInteger), void (^select)(NSInteger));
FINCH_PRIVATE void FinchAppKitSwiftDetachSuggestions(NSTextField *field);
FINCH_PRIVATE void FinchAppKitSwiftShowSuggestions(NSTextField *field, NSArray *rows, BOOL highlight);

void
FinchAppKitSwiftDetachSuggestions(NSTextField *field)
{
    [suggestions_of(field) close];
    objc_setAssociatedObject(field, &suggestions_key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

void
FinchAppKitSwiftAttachSuggestions(NSTextField *field, void (^ask)(void), NSString * (^complete)(NSInteger), void (^select)(NSInteger))
{
    FinchAppKitSwiftDetachSuggestions(field);
    _FinchSuggestions *s = [[_FinchSuggestions alloc] init];
    s->_field = field;
    s->_ask = [ask copy];
    s->_complete = [complete copy];
    s->_select = [select copy];
    s->_highlighted = -1;
    objc_setAssociatedObject(field, &suggestions_key, s, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [s release];
}

void
FinchAppKitSwiftShowSuggestions(NSTextField *field, NSArray *rows, BOOL highlight)
{
    [suggestions_of(field) showRows:rows highlight:highlight];
}

/* For NSTextField. */
void
FinchSuggestionsEditingBegan(NSTextField *field)
{
    _FinchSuggestions *s = suggestions_of(field);
    if (s && !s->_ending)
        s->_ask();
}

void
FinchSuggestionsTextChanged(NSTextField *field)
{
    _FinchSuggestions *s = suggestions_of(field);
    if (!s || s->_changing)
        return;
    [s->_typed release]; /* typing replaced the completion */
    s->_typed = nil;
    s->_picking = s->_highlighted >= 0 && !s->_deleting;
    s->_ask();
    s->_deleting = NO;
}

void
FinchSuggestionsEditingEnded(NSTextField *field, BOOL done)
{
    _FinchSuggestions *s = suggestions_of(field);
    if (!s)
        return;
    s->_ending = !done;
    s->_picking = NO;
    [s close];
}

BOOL
FinchSuggestionsDoCommand(NSTextField *field, NSTextView *editor, SEL selector)
{
    return [suggestions_of(field) doCommandBySelector:selector editor:editor];
}
