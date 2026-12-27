/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The spell checker's correction indicator: the bubble under a word that proposes a correction, offers the word as
 * it was typed, or lists guesses. A view has one at a time. Its handler is told once what was accepted: a proposed
 * correction also when the view takes it away (typing on accepts it), nothing when a reversion or guesses go.
 */
#import "NSControl_Finch.h"

static const char indicator_key;

@interface _FinchCorrectionIndicator : NSObject {
@public
    NSPanel *_window;
    NSView *_view; /* not retained: it owns this */
    NSString *_primary;
    NSCorrectionIndicatorType _type;
    void (^_done)(NSString *);
}
@end

@implementation _FinchCorrectionIndicator

- (void)dealloc
{
    [_window release];
    [_primary release];
    [_done release];
    [super dealloc];
}

- (void)finish:(NSString *)accepted
{
    void (^done)(NSString *) = _done;
    _done = nil;
    [[self retain] autorelease];
    [[_window parentWindow] removeChildWindow:_window];
    [_window orderOut:nil];
    if (objc_getAssociatedObject(_view, &indicator_key) == self)
        objc_setAssociatedObject(_view, &indicator_key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (done)
        done(accepted);
    [done release];
}

- (void)accept:(NSButton *)sender { [self finish:[sender title]]; }
- (void)reject:(NSButton *)sender { [self finish:nil]; }

- (void)showStrings:(NSArray<NSString *> *)strings under:(NSRect)rect
{
    NSWindow *parent = [_view window];
    if (!parent)
        return;
    NSMutableArray *buttons = [NSMutableArray array];
    for (NSString *s in strings) {
        NSButton *b = [NSButton buttonWithTitle:s target:self action:@selector(accept:)];
        [buttons addObject:b];
        if (_type == NSCorrectionIndicatorTypeReversion && [buttons count] == 1) {
            [b setImage:[NSImage imageWithSystemSymbolName:@"arrow.uturn.backward" accessibilityDescription:nil]];
            [b setImagePosition:NSImageLeading];
        }
    }
    if (_type == NSCorrectionIndicatorTypeDefault) {
        NSButton *no = [NSButton buttonWithTitle:@"" target:self action:@selector(reject:)];
        [no setImage:[NSImage imageWithSystemSymbolName:@"xmark" accessibilityDescription:@"Reject"]];
        [no setImagePosition:NSImageOnly];
        [buttons addObject:no];
    }
    CGFloat x = 6, h = 0;
    for (NSButton *b in buttons) {
        [b setBordered:NO];
        [b setFont:[NSFont systemFontOfSize:13]];
        [b setRefusesFirstResponder:YES];
        NSSize s = [[b cell] cellSize];
        s.width = MAX(ceil(s.width), 14) + 4;
        s.height = MAX(ceil(s.height), 16);
        [b setFrame:NSMakeRect(x, 4, s.width, s.height)];
        x += s.width + 4;
        h = MAX(h, s.height);
    }
    NSRect word = [parent convertRectToScreen:[_view convertRect:rect toView:nil]];
    NSRect frame = NSMakeRect(NSMinX(word) - 8, NSMinY(word) - 2 - (h + 8), x + 2, h + 8);
    NSRect screen = [([parent screen] ?: [NSScreen mainScreen]) visibleFrame];
    if (!NSIsEmptyRect(screen) && NSMinY(frame) < NSMinY(screen))
        frame.origin.y = NSMaxY(word) + 2;
    _window = [[NSPanel alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                           backing:NSBackingStoreBuffered defer:YES];
    [_window setReleasedWhenClosed:NO];
    [_window setBecomesKeyOnlyIfNeeded:YES];
    [_window setHasShadow:YES];
    [_window setOpaque:NO];
    [_window setBackgroundColor:[NSColor clearColor]];
    [_window setAppearance:[_view effectiveAppearance]];
    NSVisualEffectView *back = [[[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, frame.size.width, frame.size.height)] autorelease];
    [back setMaterial:NSVisualEffectMaterialMenu];
    [back setState:NSVisualEffectStateActive];
    for (NSButton *b in buttons)
        [back addSubview:b];
    [_window setContentView:back];
    [parent addChildWindow:_window ordered:NSWindowAbove];
}

@end

@implementation NSSpellChecker (NSCorrectionIndicator)

- (void)showCorrectionIndicatorOfType:(NSCorrectionIndicatorType)type primaryString:(NSString *)primaryString
                   alternativeStrings:(NSArray<NSString *> *)alternativeStrings forStringInRect:(NSRect)rectOfTypedString
                                 view:(NSView *)view completionHandler:(void (^)(NSString *acceptedString))completionBlock
{
    [self dismissCorrectionIndicatorForView:view];
    if (!view || ![primaryString length])
        return;
    _FinchCorrectionIndicator *i = [[[_FinchCorrectionIndicator alloc] init] autorelease];
    i->_view = view;
    i->_type = type;
    i->_primary = [primaryString copy];
    i->_done = [completionBlock copy];
    objc_setAssociatedObject(view, &indicator_key, i, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [i showStrings:[@[primaryString] arrayByAddingObjectsFromArray:alternativeStrings ?: @[]] under:rectOfTypedString];
}

- (void)dismissCorrectionIndicatorForView:(NSView *)view
{
    _FinchCorrectionIndicator *i = view ? objc_getAssociatedObject(view, &indicator_key) : nil;
    if (i)
        [i finish:i->_type == NSCorrectionIndicatorTypeDefault ? i->_primary : nil];
}

@end
