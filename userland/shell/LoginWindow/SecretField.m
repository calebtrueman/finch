/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The login window's password field. AppKit's NSSecureTextField keeps its text in strings, whose
 * storage is freed and not cleared; this one keeps the bytes in one buffer that isn't paged
 * out and is cleared after use. It looks like Fieldwork's text field and shows a dot for each character,
 * never which. There's nothing to copy, drag or read by accessibility but the dots, and secure
 * event input is on while it has the keyboard.
 */
#define __STDC_WANT_LIB_EXT1__ 1 /* memset_s */
#import "SecretField.h"
#include <string.h>
#include <sys/mman.h>

CGError CGSSetSecureEventInput(int connection, bool enabled);
NSString *FinchTypeAfterDeadKey(NSEvent *event, uint32_t *dead); /* (AppKit's NSKeyBindings.m) */

@implementation SecretField {
    char _bytes[kSecretMax + 1];
    size_t _length;
    uint32_t _dead; /* a dead key that waits for its letter */
    NSTextFieldCell *_look;
    BOOL _secure, _capsLock;
}

- (instancetype)initWithFrame:(NSRect)frame
{
    if ((self = [super initWithFrame:frame])) {
        mlock(_bytes, sizeof _bytes);
        _enabled = YES;
        _look = [[NSTextFieldCell alloc] initTextCell:@""];
        _look.bezeled = YES;
        _look.editable = YES;
        _look.drawsBackground = YES;
        _look.backgroundColor = [NSColor textBackgroundColor];
    }
    return self;
}

- (void)dealloc
{
    [self clear];
    munlock(_bytes, sizeof _bytes);
    [self secure:NO];
}

- (const char *)bytes { return _bytes; }
- (BOOL)isEmpty { return _length == 0; }
- (BOOL)isSameAs:(SecretField *)other { return _length == other->_length && !timingsafe_bcmp(_bytes, other->_bytes, _length); }

- (void)clear
{
    memset_s(_bytes, sizeof _bytes, 0, sizeof _bytes);
    _length = 0;
    _dead = 0;
    [self setNeedsDisplay:YES];
}

- (NSUInteger)characters
{
    NSUInteger n = 0;
    for (size_t i = 0; i < _length; i++)
        n += ((unsigned char)_bytes[i] & 0xc0) != 0x80;
    return n;
}

- (void)secure:(BOOL)on
{
    if (on == _secure)
        return;
    _secure = on;
    CGSSetSecureEventInput(0, on);
}

- (void)setEnabled:(BOOL)on
{
    _enabled = on;
    _look.enabled = on;
    [self setNeedsDisplay:YES];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return _enabled; }
- (BOOL)canBecomeKeyView { return _enabled && ![self isHiddenOrHasHiddenAncestor]; }

- (BOOL)becomeFirstResponder
{
    [self secure:YES];
    [self noteFlags:[NSEvent modifierFlags]];
    [self setNeedsDisplay:YES];
    return YES;
}

- (BOOL)resignFirstResponder
{
    [self secure:NO];
    [self setNeedsDisplay:YES];
    return YES;
}

- (void)noteFlags:(NSEventModifierFlags)flags
{
    BOOL caps = (flags & NSEventModifierFlagCapsLock) != 0;
    if (caps == _capsLock)
        return;
    _capsLock = caps;
    if (_capsLockChanged)
        _capsLockChanged(caps);
}

- (void)flagsChanged:(NSEvent *)event { [self noteFlags:[event modifierFlags]]; }
- (void)mouseDown:(NSEvent *)event
{
    if (_enabled)
        [[self window] makeFirstResponder:self];
}

- (void)keyDown:(NSEvent *)event
{
    [self noteFlags:[event modifierFlags]];
    /* A dead key types nothing, and then an accented letter; anything that isn't text ends it, and its accent with it. */
    uint32_t dead = _dead;
    NSString *combined = FinchTypeAfterDeadKey(event, &dead);
    BOOL waited = _dead != 0;
    _dead = combined ? dead : 0;
    if (combined && ![combined length])
        return;
    if (waited && [event keyCode] == 51)
        return; /* Delete: only the accent goes */
    NSString *typed = combined ?: [event characters];
    unichar key = [typed length] ? [typed characterAtIndex:0] : 0;
    NSEventModifierFlags held = [event modifierFlags] & (NSEventModifierFlagCommand | NSEventModifierFlagControl);
    switch (key) {
    case '\r': case 3: /* Return, Enter */
        if (_entered)
            _entered();
        return;
    case '\t':
        [[self window] selectNextKeyView:self];
        return;
    case 0x19: /* Shift-Tab */
        [[self window] selectPreviousKeyView:self];
        return;
    case 0x1b: case 0x15: /* Escape, Control-U */
        [self clear];
        return;
    case NSUpArrowFunctionKey: case NSDownArrowFunctionKey:
        if (_moved)
            _moved(key == NSUpArrowFunctionKey ? -1 : 1);
        return;
    case 0x7f: case 8: /* Delete: a character, with Command or Option all of it */
        if ([event modifierFlags] & (NSEventModifierFlagCommand | NSEventModifierFlagOption)) {
            [self clear];
            return;
        }
        while (_length && ((unsigned char)_bytes[--_length] & 0xc0) == 0x80)
            _bytes[_length] = 0;
        _bytes[_length] = 0;
        [self setNeedsDisplay:YES];
        return;
    }
    if (held || !key || key < 0x20 || (key >= 0xF700 && key <= 0xF8FF)) {
        [super keyDown:event];
        return;
    }
    NSUInteger used = 0;
    if (_length < kSecretMax &&
        [typed getBytes:_bytes + _length maxLength:kSecretMax - _length usedLength:&used encoding:NSUTF8StringEncoding options:0
                  range:NSMakeRange(0, [typed length]) remainingRange:NULL])
        _length += used;
    _bytes[_length] = 0;
    if (_changed)
        _changed();
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    BOOL focused = [[self window] firstResponder] == self && [[self window] isKeyWindow];
    _look.placeholderString = _length ? nil : _placeholder;
    [_look drawWithFrame:b inView:self];
    if (focused) {
        [[NSColor controlAccentColor] setStroke];
        NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 1, 1) xRadius:3 yRadius:3];
        ring.lineWidth = 2;
        [ring stroke];
    }
    const CGFloat dot = 6, step = 10, left = 9;
    NSUInteger room = (NSUInteger)MAX(1, floor((NSWidth(b) - 2 * left - 4) / step)), n = MIN(room, [self characters]);
    [(_enabled ? [NSColor textColor] : [NSColor disabledControlTextColor]) setFill];
    for (NSUInteger i = 0; i < n; i++)
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(left + i * step, floor(NSMidY(b) - dot / 2), dot, dot)] fill];
    if (focused) {
        [[NSColor controlAccentColor] setFill];
        NSRectFill(NSMakeRect(n ? left + n * step - 1 : left - 4, NSMidY(b) - 8, 1.5, 16));
    }
}

- (BOOL)isAccessibilityElement { return YES; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityTextFieldRole; }
- (NSAccessibilitySubrole)accessibilitySubrole { return NSAccessibilitySecureTextFieldSubrole; }
- (NSString *)accessibilityLabel { return _label; }
- (id)accessibilityValue { return [@"" stringByPaddingToLength:[self characters] withString:@"•" startingAtIndex:0]; }

@end
