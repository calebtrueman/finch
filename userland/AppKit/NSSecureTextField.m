/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * NSSecureTextField: a text field that shows bullets. Its cell's background
 * and input sources are Apple's defaults. While it's edited the window gives it a
 * field editor of its own kind, FinchSecureTextView, which shows bullets too, gives
 * its text to no pasteboard, drag, service, speech or accessibility client, and turns
 * secure event input on for as long as it has the keyboard, as on macOS.
 */
#import "NSControl_Finch.h"

CGError CGSSetSecureEventInput(int connection, bool enabled); /* CoreGraphics: counted */

@interface NSLayoutManager (UIFBullets)
- (void)_uifSetBullets:(BOOL)bullets;
@end

@interface FinchSecureTextView : NSTextView
@end

@implementation FinchSecureTextView {
    BOOL _secure;
}

- (instancetype)initWithFrame:(NSRect)frame textContainer:(NSTextContainer *)container
{
    if ((self = [super initWithFrame:frame textContainer:container])) {
        [[self layoutManager] _uifSetBullets:YES];
        [self setAllowsUndo:NO]; /* (what was typed stays nowhere else) */
        [self setContinuousSpellCheckingEnabled:NO];
        [self setAutomaticSpellingCorrectionEnabled:NO];
        [self setAutomaticTextReplacementEnabled:NO];
        [self setAutomaticQuoteSubstitutionEnabled:NO];
        [self setAutomaticDashSubstitutionEnabled:NO];
    }
    return self;
}

- (void)_finchSecure:(BOOL)on
{
    if (on == _secure)
        return;
    _secure = on;
    CGSSetSecureEventInput(0, on);
}

- (void)dealloc
{
    [self _finchSecure:NO];
    [super dealloc];
}

- (BOOL)becomeFirstResponder
{
    if (![super becomeFirstResponder])
        return NO;
    [self _finchSecure:YES];
    return YES;
}

- (BOOL)resignFirstResponder
{
    if (![super resignFirstResponder])
        return NO;
    [self _finchSecure:NO];
    return YES;
}

/* (the field takes its editor away without asking it to resign) */
- (void)viewWillMoveToWindow:(NSWindow *)window
{
    if (!window)
        [self _finchSecure:NO];
    [super viewWillMoveToWindow:window];
}

/* All of it or none: where its words are is nobody's business. */
- (NSRange)selectionRangeForProposedRange:(NSRange)range granularity:(NSSelectionGranularity)granularity
{
    if (granularity == NSSelectByCharacter)
        return [super selectionRangeForProposedRange:range granularity:granularity];
    return NSMakeRange(0, [[self string] length]);
}

- (NSArray<NSPasteboardType> *)writablePasteboardTypes { return @[]; }
- (BOOL)writeSelectionToPasteboard:(NSPasteboard *)pboard type:(NSPasteboardType)type { return NO; }
- (BOOL)writeSelectionToPasteboard:(NSPasteboard *)pboard types:(NSArray<NSPasteboardType> *)types { return NO; }
- (void)copy:(id)sender { NSBeep(); }
- (void)cut:(id)sender { NSBeep(); }
- (BOOL)dragSelectionWithEvent:(NSEvent *)event offset:(NSSize)offset slideBack:(BOOL)slideBack { return NO; }
- (void)startSpeaking:(id)sender {}
- (id)validRequestorForSendType:(NSPasteboardType)send returnType:(NSPasteboardType)type { return nil; }

- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item
{
    SEL a = [item action];
    if (a == @selector(copy:) || a == @selector(cut:) || a == @selector(startSpeaking:) || a == @selector(checkSpelling:) ||
        a == @selector(showGuessPanel:))
        return NO;
    return [super validateUserInterfaceItem:item];
}

- (id)accessibilityValue { return [NSCell _bulletStringForString:[self string] bulletCharacter:0x2022]; }

@end

@implementation NSSecureTextFieldCell {
    BOOL _plain;
}

- (instancetype)initTextCell:(NSString *)string
{
    self = [super initTextCell:string];
    if (self) {
        [self setBackgroundColor:[NSColor controlBackgroundColor]];
        [self setAllowedInputSourceLocales:@[ NSAllRomanInputSourcesLocaleIdentifier ]];
    }
    return self;
}

- (NSString *)accessibilityLabel { return nil; }
- (id)accessibilityValue { return [NSCell _bulletStringForString:[self stringValue] ?: @"" bulletCharacter:0x2022]; }

- (BOOL)echosBullets { return !_plain; }
- (void)setEchosBullets:(BOOL)flag { _plain = !flag; }

- (void)drawInteriorWithFrame:(NSRect)frame inView:(NSView *)controlView
{
    if ([self _finchIsEditing])
        return;
    NSString *s = [self stringValue];
    if (![s length]) {
        [super drawInteriorWithFrame:frame inView:controlView];
        return;
    }
    NSString *shown = _plain ? @"" : [NSCell _bulletStringForString:s bulletCharacter:0x2022];
    NSAttributedString *a = [[[NSAttributedString alloc] initWithString:shown attributes:[self _finchTextAttributes]]
        autorelease];
    FinchDrawCellText(a, NSInsetRect([self titleRectForBounds:frame], 2, 0), [controlView isFlipped]);
}

@end

@implementation NSSecureTextField

+ (Class)cellClass
{
    return [super cellClass] == [NSTextFieldCell class] || ![super cellClass] ? [NSSecureTextFieldCell class]
                                                                              : [super cellClass];
}

@end
