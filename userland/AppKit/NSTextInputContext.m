/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * NSTextInputContext: a text input client's link to the system's input sources, which are
 * keyboard layouts (HIToolbox's TextInputSources.c). There are no input methods yet, so a key
 * event goes straight through the client's key bindings (-interpretKeyEvents:, which inserts
 * text, combines dead keys or runs commands), as Apple's context does when no input method
 * takes the event. A view that adopts NSTextInputClient gets one
 * from -inputContext, as on macOS.
 */
#import "AppKit_Finch.h"
#include <dlfcn.h>
#include <objc/runtime.h>

NSNotificationName NSTextInputContextKeyboardSelectionDidChangeNotification =
    @"NSTextInputContextKeyboardSelectionDidChangeNotification";

/* HIToolbox's input sources (it's loaded with AppKit in an app that uses Carbon; AppKit asks for it when needed). */
static struct {
    CFArrayRef (*list)(CFDictionaryRef, Boolean);
    void *(*property)(void *, CFStringRef);
    OSStatus (*select)(void *);
    CFStringRef identifier;
} tis;

static BOOL
load_tis(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      void *h = dlopen("/System/Library/Frameworks/Carbon.framework/Frameworks/HIToolbox.framework/HIToolbox", RTLD_LAZY);
      CFStringRef *identifier = h ? dlsym(h, "kTISPropertyInputSourceID") : NULL;
      tis.list = h ? dlsym(h, "TISCreateInputSourceList") : NULL;
      tis.property = h ? dlsym(h, "TISGetInputSourceProperty") : NULL;
      tis.select = h ? dlsym(h, "TISSelectInputSource") : NULL;
      tis.identifier = identifier ? *identifier : NULL;
    });
    return tis.list && tis.property && tis.select && tis.identifier;
}

extern bool FWSCopyKeyLayout(char identifier[64]);

@implementation NSTextInputContext {
    __unsafe_unretained id<NSTextInputClient> _client;
    BOOL _acceptsGlyphInfo;
    NSArray *_allowedLocales;
    BOOL _showsCursorAccessories;
}
/* (marks beside the cursor, as for Caps Lock or dictation: kept, Finch shows none) */
- (BOOL)showsCursorAccessories { return _showsCursorAccessories; }
- (void)setShowsCursorAccessories:(BOOL)flag { _showsCursorAccessories = flag; }

static NSTextInputContext *active_context;

+ (NSTextInputContext *)currentInputContext
{
    NSResponder *r = [[NSApp keyWindow] firstResponder];
    return [r respondsToSelector:@selector(inputContext)] ? [(NSView *)r inputContext] : nil;
}

/* Apple's answers nil for a keyboard layout's identifier, as here. */
+ (NSString *)localizedNameForInputSource:(NSTextInputSourceIdentifier)inputSourceIdentifier
{
    return nil;
}

- (instancetype)initWithClient:(id<NSTextInputClient>)client
{
    if ((self = [super init])) {
        _client = client;
    }
    return self;
}

- (instancetype)init
{
    [self release];
    return nil; /* NS_UNAVAILABLE: a context needs a client */
}

- (void)dealloc
{
    if (active_context == self)
        active_context = nil;
    [_allowedLocales release];
    [super dealloc];
}

- (id<NSTextInputClient>)client { return _client; }
- (BOOL)acceptsGlyphInfo { return _acceptsGlyphInfo; }
- (void)setAcceptsGlyphInfo:(BOOL)flag { _acceptsGlyphInfo = flag; }
- (NSArray<NSString *> *)allowedInputSourceLocales { return _allowedLocales; }
- (void)setAllowedInputSourceLocales:(NSArray<NSString *> *)locales
{
    [_allowedLocales autorelease];
    _allowedLocales = [locales copy];
}

- (void)activate { active_context = self; }
- (void)deactivate
{
    if (active_context == self)
        active_context = nil;
}

/* Key presses go through the client's key bindings; anything else (mouse events, modifier
   changes) is left to the caller, as no input method wants it. */
- (BOOL)handleEvent:(NSEvent *)event
{
    if ([event type] != NSEventTypeKeyDown)
        return NO;
    if ([(id)_client respondsToSelector:@selector(interpretKeyEvents:)]) {
        [(NSResponder *)_client interpretKeyEvents:@[ event ]];
        return YES;
    }
    return NO;
}

/*
 * The same in WebKit's steps, which let an input method answer later: the event itself, what an input method makes of
 * it (nothing: there is none), and then what the keyboard layout does.
 */
- (void)handleEvent:(NSEvent *)event completionHandler:(void (^)(BOOL handled))completionHandler
{
    completionHandler([self handleEvent:event]);
}

- (void)handleEventByInputMethod:(NSEvent *)event completionHandler:(void (^)(BOOL handled))completionHandler
{
    completionHandler(NO);
}

- (BOOL)handleEventByKeyboardLayout:(NSEvent *)event { return [self handleEvent:event]; }

- (void)discardMarkedText
{
    if ([(id)_client respondsToSelector:@selector(hasMarkedText)] && [_client hasMarkedText] &&
        [(id)_client respondsToSelector:@selector(unmarkText)])
        [_client unmarkText];
}

- (void)invalidateCharacterCoordinates {}
- (void)textInputClientWillStartScrollingOrZooming {}
- (void)textInputClientDidEndScrollingOrZooming {}
- (void)textInputClientDidUpdateSelection {}
- (void)textInputClientDidScroll {}

- (NSArray<NSTextInputSourceIdentifier> *)keyboardInputSources
{
    NSMutableArray *all = [NSMutableArray array];
    NSArray *sources = load_tis() ? [(NSArray *)tis.list(NULL, false) autorelease] : nil;
    for (id source in sources)
        [all addObject:(NSString *)tis.property((void *)source, tis.identifier)];
    return all;
}

- (NSTextInputSourceIdentifier)selectedKeyboardInputSource
{
    char identifier[64];
    return FWSCopyKeyLayout(identifier) ? @(identifier) : @"com.apple.keylayout.US";
}

- (void)setSelectedKeyboardInputSource:(NSTextInputSourceIdentifier)wanted
{
    NSArray *sources = wanted && load_tis() ? [(NSArray *)tis.list(NULL, false) autorelease] : nil;
    for (id source in sources)
        if ([(NSString *)tis.property((void *)source, tis.identifier) isEqualToString:wanted])
            tis.select((void *)source); /* (the notification comes from the window server, to every app) */
}

@end

static char input_context_key;

@implementation NSView (FinchTextInputContext)

/* A view that adopts NSTextInputClient has a context of its own; others have none. */
- (NSTextInputContext *)inputContext
{
    if (![self conformsToProtocol:@protocol(NSTextInputClient)])
        return nil;
    NSTextInputContext *c = objc_getAssociatedObject(self, &input_context_key);
    if (!c) {
        c = [[[NSTextInputContext alloc] initWithClient:(id<NSTextInputClient>)self] autorelease];
        objc_setAssociatedObject(self, &input_context_key, c, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return c;
}

@end
