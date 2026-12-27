/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * NSKeyboardShortcut (a key and its modifiers, how they are shown and how the preferences
 * write them: "@~^$a") and NSTextPlaceholder (text an input method promises and sets later):
 * private classes of AppKit that WebKit uses.
 */
#import <AppKit/AppKit.h>

__attribute__((visibility("default")))
@interface NSKeyboardShortcut : NSObject <NSCopying>
+ (instancetype)emptyShortcut;
+ (instancetype)shortcutWithKeyEquivalent:(NSString *)key modifierMask:(NSUInteger)mask;
+ (instancetype)shortcutWithPreferencesEncoding:(NSString *)encoding;
- (instancetype)initWithKeyEquivalent:(NSString *)key modifierMask:(NSUInteger)mask;
@property (readonly, copy) NSString *keyEquivalent;
@property (readonly) NSUInteger modifierMask;
@property (readonly) BOOL isEmpty, isFunctionKey;
@property (readonly) NSString *localizedDisplayName, *localizedKeyEquivalentDisplayName, *localizedModifierMaskDisplayName;
@property (readonly) NSString *preferencesEncoding;
@end

@implementation NSKeyboardShortcut {
    NSString *_key;
    NSUInteger _mask;
}

+ (instancetype)emptyShortcut { return [self shortcutWithKeyEquivalent:@"" modifierMask:0]; }

+ (instancetype)shortcutWithKeyEquivalent:(NSString *)key modifierMask:(NSUInteger)mask
{
    return [[[self alloc] initWithKeyEquivalent:key modifierMask:mask] autorelease];
}

- (instancetype)initWithKeyEquivalent:(NSString *)key modifierMask:(NSUInteger)mask
{
    if (!key)
        [NSException raise:NSInternalInconsistencyException format:@"Invalid parameter not satisfying: key != nil"];
    if ((self = [super init])) {
        _key = [key copy];
        _mask = mask;
    }
    return self;
}

- (void)dealloc { [_key release]; [super dealloc]; }
- (id)copyWithZone:(NSZone *)zone { return [self retain]; }
- (NSString *)keyEquivalent { return _key; }
- (NSUInteger)modifierMask { return _mask; }
- (BOOL)isEmpty { return _key.length == 0; }
- (NSUInteger)hash { return _key.hash ^ _mask; }

- (BOOL)isEqual:(id)other
{
    return other == self || ([other isKindOfClass:[NSKeyboardShortcut class]] && ((NSKeyboardShortcut *)other)->_mask == _mask
        && [((NSKeyboardShortcut *)other)->_key isEqualToString:_key]);
}

- (BOOL)isFunctionKey
{
    unichar c = _key.length == 1 ? [_key characterAtIndex:0] : 0;
    return c >= NSF1FunctionKey && c <= NSF35FunctionKey;
}

/* An upper-case letter means Shift. */
- (BOOL)_keyEquivalentIsUpperCase
{
    return _key.length == 1 && ![_key isEqualToString:_key.lowercaseString];
}

- (NSString *)localizedKeyEquivalentDisplayName
{
    if (_key.length != 1)
        return _key;
    unichar c = [_key characterAtIndex:0];
    if (self.isFunctionKey)
        return [NSString stringWithFormat:@"F%d", c - NSF1FunctionKey + 1];
    switch (c) {
    case ' ': return @"Space";
    case '\r': return @"↩";
    case 3: return @"⌤";
    case '\t': case 0x19: return @"⇥";
    case '\b': return @"⌫";
    case 0x7f: case NSDeleteFunctionKey: return @"⌦";
    case 0x1b: return @"⎋";
    case NSUpArrowFunctionKey: return @"↑";
    case NSDownArrowFunctionKey: return @"↓";
    case NSLeftArrowFunctionKey: return @"←";
    case NSRightArrowFunctionKey: return @"→";
    case NSPageUpFunctionKey: return @"⇞";
    case NSPageDownFunctionKey: return @"⇟";
    case NSHomeFunctionKey: return @"↖";
    case NSEndFunctionKey: return @"↘";
    case NSInsertFunctionKey: return @"Ins";
    case NSHelpFunctionKey: return @"Help";
    }
    NSString *upper = _key.uppercaseString;
    return upper.length == 1 ? upper : _key;
}

- (NSString *)localizedModifierMaskDisplayName
{
    NSMutableString *s = [NSMutableString string];
    if (self.isEmpty)
        return s;
    if (_mask & NSEventModifierFlagControl)
        [s appendString:@"⌃"];
    if (_mask & NSEventModifierFlagOption)
        [s appendString:@"⌥"];
    if ((_mask & NSEventModifierFlagShift) || [self _keyEquivalentIsUpperCase])
        [s appendString:@"⇧"];
    if (_mask & NSEventModifierFlagCommand)
        [s appendString:@"⌘"];
    if (_mask & NSEventModifierFlagFunction)
        [s appendString:@"\U0001F310\uFE0E"];
    return s;
}

- (NSString *)localizedDisplayName
{
    return [self.localizedModifierMaskDisplayName stringByAppendingString:self.localizedKeyEquivalentDisplayName];
}

static const struct { unichar mark; NSUInteger flag; } encoded_modifiers[] = {
    {'@', NSEventModifierFlagCommand}, {'~', NSEventModifierFlagOption}, {'^', NSEventModifierFlagControl},
    {'$', NSEventModifierFlagShift}, {'#', NSEventModifierFlagFunction},
};

- (NSString *)preferencesEncoding
{
    NSMutableString *s = [NSMutableString string];
    if (self.isEmpty)
        return s;
    for (size_t i = 0; i < sizeof encoded_modifiers / sizeof *encoded_modifiers; i++)
        if (_mask & encoded_modifiers[i].flag)
            [s appendFormat:@"%C", encoded_modifiers[i].mark];
    [s appendString:[_key isEqualToString:@" "] ? @"Space" : _key];
    return s;
}

/* (without a key it is Command alone, and the key is in lower case, as Apple's) */
+ (instancetype)shortcutWithPreferencesEncoding:(NSString *)encoding
{
    NSUInteger at = 0, mask = 0;
    for (; at + 1 < encoding.length; at++) {
        NSUInteger flag = 0;
        for (size_t i = 0; i < sizeof encoded_modifiers / sizeof *encoded_modifiers; i++)
            if ([encoding characterAtIndex:at] == encoded_modifiers[i].mark)
                flag = encoded_modifiers[i].flag;
        if (!flag)
            break;
        mask |= flag;
    }
    NSString *key = [encoding substringFromIndex:at] ?: @"";
    if (!key.length || [encoding isEqualToString:@"@"])
        return [self shortcutWithKeyEquivalent:@"" modifierMask:NSEventModifierFlagCommand];
    return [self shortcutWithKeyEquivalent:[key isEqualToString:@"Space"] ? @" " : key.lowercaseString modifierMask:mask];
}

- (NSString *)description
{
    return [NSString stringWithFormat:@"<%@: %p (%@)>", self.class, (void *)self, self.localizedDisplayName];
}

@end

#pragma mark - Text placeholders

@interface _NSTextPlaceholderAttachment : NSTextAttachment
@end
@implementation _NSTextPlaceholderAttachment
@end

__attribute__((visibility("default")))
@interface NSTextPlaceholder : NSObject
- (instancetype)initWithIdentifier:(NSString *)identifier text:(NSAttributedString *)text doCommit:(BOOL)commit;
- (void)setText:(NSAttributedString *)text doCommit:(BOOL)commit;
- (void)commit;
@property (readonly) NSString *identifier;
@property (readonly) NSAttributedString *attributedStringValue;
@property (readonly) BOOL committed;
@property (copy) NSArray *rects;
@property NSRange placeholderRange;
@property (retain) NSTextAttachment *attachment;
@property (assign) id owner;
@end

@implementation NSTextPlaceholder {
    NSString *_identifier;
    NSAttributedString *_text;
}

- (instancetype)init
{
    if ((self = [super init]))
        _attachment = [[_NSTextPlaceholderAttachment alloc] init];
    return self;
}

- (instancetype)initWithIdentifier:(NSString *)identifier text:(NSAttributedString *)text doCommit:(BOOL)commit
{
    if ((self = [self init])) {
        _identifier = [identifier copy];
        [self setText:text doCommit:commit];
    }
    return self;
}

- (void)dealloc
{
    [_identifier release];
    [_text release];
    [_rects release];
    [_attachment release];
    [super dealloc];
}

- (NSString *)identifier { return _identifier; }
- (NSAttributedString *)attributedStringValue { return _text; }

- (void)setText:(NSAttributedString *)text doCommit:(BOOL)commit
{
    NSAttributedString *old = _text;
    _text = [text copy];
    [old release];
    if (commit)
        [self commit];
}

- (void)commit
{
    if (_committed)
        return;
    _committed = YES;
    [[NSNotificationCenter defaultCenter] postNotificationName:@"NSTextPlaceholderWasCommittedNotification" object:self
        userInfo:_identifier ? @{@"IMKTextPlaceholderIdentifier": _identifier} : @{}];
}

@end

/* A text checking option (NSSpellChecker): no capital at the start of the text. */
__attribute__((visibility("default"))) NSString *const NSTextCheckingSuppressInitialCapitalizationKey = @"SuppressInitialCapitalization";
/* A window's contents went over to a layer surface or back. (Finch's windows don't change over.) */
__attribute__((visibility("default"))) NSNotificationName const _NSWindowDidChangeContentsHostedInLayerSurfaceNotification =
    @"_NSWindowDidChangeContentsHostedInLayerSurfaceNotification";
