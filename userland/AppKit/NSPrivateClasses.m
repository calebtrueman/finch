/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * AppKit's private classes and functions that apps use directly (Terminal among them),
 * with Apple's interfaces, read from its binary:
 *   - NSFindIndicator: the yellow highlight that bounces over found text, drawn as
 *     borderless windows over the view's rects, then faded;
 *   - NSImmediateActionGestureRecognizer: force-click actions (Finch has no
 *     force-click input, so it never begins);
 *   - NSFunctionRow: the Touch Bar's, which Finch's Macs don't have;
 *   - NSInputManager: the pre-10.6 input manager, of which there's no current one, as
 *     on macOS today;
 *   - NSSolariumEnabled() (whether AppKit draws macOS 26's design: Finch draws its own
 *     theme) and NSShowSystemInfoPanel().
 */
#import "AppKit_Finch.h"
#include <objc/message.h>
#include <objc/runtime.h>

BOOL NSSolariumEnabled(void);
void NSShowSystemInfoPanel(NSDictionary *options);

BOOL
NSSolariumEnabled(void)
{
    return NO;
}

void
NSShowSystemInfoPanel(NSDictionary *options)
{
    NSMutableDictionary *d = [[NSMutableDictionary alloc] initWithDictionary:options ?: @{}];
    [d setObject:@"YES" forKey:@"AppleInternal"];
    [NSApp orderFrontStandardAboutPanelWithOptions:d];
    [d release];
}

#pragma mark - NSFindIndicator

@protocol NSFindIndicatorDelegate;

@interface NSFindIndicator : NSObject
@property (copy) NSArray *rects;
@property (assign) NSView *view;
@property (assign) NSWindow *parentWindow;
@property (assign) id delegate;
@property (assign) NSTextFinder *textFinder;
@property (copy) id contentDrawer;
@property (copy) id imageProvider;
@property (copy) id completionHandler;
@property BOOL usesThreadedAnimation;
@property (getter=isVisible) BOOL visible;
@end

/* One highlight: a yellow rounded rectangle with the view's content drawn inside. */
@interface _FinchFindIndicatorView : NSView {
  @public
    NSImage *_content;
}
@end

@implementation _FinchFindIndicatorView
- (void)dealloc
{
    [_content release];
    [super dealloc];
}
- (void)drawRect:(NSRect)dirty
{
    NSRect b = NSInsetRect([self bounds], 1, 1);
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:b xRadius:4 yRadius:4];
    [[NSColor colorWithSRGBRed:1 green:0.92 blue:0.2 alpha:1] setFill];
    [p fill];
    [_content drawInRect:NSInsetRect([self bounds], 4, 2) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
                fraction:1];
    [[NSColor colorWithSRGBRed:0.85 green:0.65 blue:0 alpha:1] setStroke];
    [p stroke];
}
@end

static int find_indicator_drawing;

@implementation NSFindIndicator {
    NSMutableArray<NSWindow *> *_windows;
}

+ (void)beginDrawing { find_indicator_drawing++; }
+ (void)endDrawing { find_indicator_drawing--; }
+ (BOOL)isDrawing { return find_indicator_drawing > 0; }

- (void)dealloc
{
    [self _cancel];
    [_rects release];
    [_contentDrawer release];
    [_imageProvider release];
    [_completionHandler release];
    [super dealloc];
}

- (NSWindow *)_effectiveParentWindow { return _parentWindow ?: [_view window]; }

- (void)_cancel
{
    for (NSWindow *w in _windows) {
        [[w parentWindow] removeChildWindow:w];
        [w orderOut:nil];
    }
    [_windows release];
    _windows = nil;
    _visible = NO;
}

- (NSArray *)_buildFindIndicatorWindows
{
    [self _cancel];
    NSWindow *parent = [self _effectiveParentWindow];
    if (!_view || !parent)
        return @[];
    _windows = [[NSMutableArray alloc] init];
    for (NSValue *v in _rects) {
        NSRect r = NSInsetRect([v rectValue], -4, -2);
        NSRect inWindow = [_view convertRect:r toView:nil];
        NSRect onScreen = [parent convertRectToScreen:inWindow];
        NSWindow *w = [[NSWindow alloc] initWithContentRect:onScreen styleMask:NSWindowStyleMaskBorderless
                                                    backing:NSBackingStoreBuffered defer:NO];
        [w setOpaque:NO];
        [w setBackgroundColor:[NSColor clearColor]];
        [w setIgnoresMouseEvents:YES];
        [w setReleasedWhenClosed:NO];
        _FinchFindIndicatorView *iv = [[_FinchFindIndicatorView alloc] initWithFrame:NSMakeRect(0, 0, NSWidth(r), NSHeight(r))];
        NSRect content = [v rectValue];
        NSBitmapImageRep *rep = [_view bitmapImageRepForCachingDisplayInRect:content];
        if (rep) {
            [NSFindIndicator beginDrawing];
            [_view cacheDisplayInRect:content toBitmapImageRep:rep];
            [NSFindIndicator endDrawing];
            NSImage *img = [[NSImage alloc] initWithSize:content.size];
            [img addRepresentation:rep];
            iv->_content = img;
        }
        [w setContentView:iv];
        [iv release];
        [parent addChildWindow:w ordered:NSWindowAbove];
        [_windows addObject:w];
        [w release];
    }
    return _windows;
}

- (void)setVisible:(BOOL)visible
{
    if (visible == _visible)
        return;
    if (visible) {
        for (NSWindow *w in [self _buildFindIndicatorWindows])
            [w orderFront:nil];
        _visible = YES;
    } else {
        [self _cancel];
    }
}

- (void)updateWithRects:(NSArray *)rects
{
    [self setRects:rects];
    if (_visible) {
        _visible = NO;
        [self setVisible:YES];
    }
}

- (void)_redrawReusingWindows { [self updateWithRects:_rects]; }

- (void)_finish
{
    [self _cancel];
    void (^done)(void) = [[_completionHandler retain] autorelease];
    if (done)
        done();
}

/* Shows the highlight; with fade, it goes after a moment, as Apple's does. */
- (void)pulseWithFade:(BOOL)fade andDissolve:(BOOL)dissolve
{
    [self setVisible:YES];
    if (fade || dissolve)
        [self performSelector:@selector(_finish) withObject:nil afterDelay:fade ? 1.0 : 0.5];
}

- (void)pulseAndFade:(BOOL)fade { [self pulseWithFade:fade andDissolve:NO]; }
- (void)dissolve { [self _finish]; }
- (void)_fade:(double)duration { [self performSelector:@selector(_finish) withObject:nil afterDelay:duration]; }
- (void)_pulse:(double)duration { [self setVisible:YES]; }
- (void)focusUAZoom {}

@end

#pragma mark - NSImmediateActionGestureRecognizer

@interface NSImmediateActionGestureRecognizer : NSGestureRecognizer
@property (retain) id animationController;
@property (retain) NSViewController *viewController;
@end

@implementation NSImmediateActionGestureRecognizer
- (void)dealloc
{
    [_animationController release];
    [_viewController release];
    [super dealloc];
}
@end

#pragma mark - NSFunctionRow

@interface NSFunctionRow : NSObject
@end

@implementation NSFunctionRow
+ (BOOL)isDynamicFunctionRowAvailable { return NO; }
+ (NSArray *)activeFunctionRows { return @[]; }
+ (void)markActiveFunctionRowsAsDimmed:(BOOL)dimmed {}
+ (int)associatedDisplay { return 0; }
@end

#pragma mark - NSInputManager

@implementation NSInputManager
+ (NSInputManager *)currentInputManager { return nil; }
+ (void)cycleToNextInputLanguage:(id)sender {}
+ (void)cycleToNextInputServerInLanguage:(id)sender {}
- (NSInputManager *)initWithName:(NSString *)inputServerName host:(NSString *)hostName
{
    [self release];
    return nil;
}
- (NSString *)localizedInputManagerName { return nil; }
- (void)markedTextAbandoned:(id)cli {}
- (void)markedTextSelectionChanged:(NSRange)newSel client:(id)cli {}
- (BOOL)wantsToInterpretAllKeystrokes { return NO; }
- (NSString *)language { return nil; }
- (NSImage *)image { return nil; }
- (NSInputServer *)server { return nil; }
- (BOOL)wantsToHandleMouseEvents { return NO; }
- (BOOL)handleMouseEvent:(NSEvent *)mouseEvent { return NO; }
- (BOOL)wantsToDelayTextChangeNotifications { return NO; }
@end
