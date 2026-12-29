/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * NSApplication: the app's connection to the window server, its event
 * queue and main loop, and the routing of actions.
 *
 * Events arrive on the main run loop (CoreGraphics' window-server client
 * reads them in a CFFileDescriptor source in the common modes) and are
 * queued as NSEvents. -nextEventMatchingMask:... runs the run loop in the
 * mode asked for until a matching event is queued; windows that need it
 * are redrawn before the run loop waits, as on macOS.
 */
#include <execinfo.h>
#include <pthread.h>
#import "FinchAppleEvents.h"
#import "NSMenu_Finch.h"
#import "NSStoryboard_Finch.h"
#import "FinchPanels.h"
#include <dlfcn.h>
#include <notify.h>

id NSApp = nil;

NSNotificationName NSApplicationDidBecomeActiveNotification = @"NSApplicationDidBecomeActiveNotification";
NSNotificationName NSApplicationDidHideNotification = @"NSApplicationDidHideNotification";
NSNotificationName NSApplicationDidFinishLaunchingNotification = @"NSApplicationDidFinishLaunchingNotification";
NSNotificationName const NSApplicationDidFinishRestoringWindowsNotification = @"NSApplicationDidFinishRestoringWindowsNotification";
NSNotificationName NSApplicationDidResignActiveNotification = @"NSApplicationDidResignActiveNotification";
NSNotificationName NSApplicationDidUnhideNotification = @"NSApplicationDidUnhideNotification";
NSNotificationName NSApplicationDidUpdateNotification = @"NSApplicationDidUpdateNotification";
NSNotificationName NSApplicationWillBecomeActiveNotification = @"NSApplicationWillBecomeActiveNotification";
NSNotificationName NSApplicationWillHideNotification = @"NSApplicationWillHideNotification";
NSNotificationName NSApplicationWillFinishLaunchingNotification = @"NSApplicationWillFinishLaunchingNotification";
NSNotificationName NSApplicationWillResignActiveNotification = @"NSApplicationWillResignActiveNotification";
NSNotificationName NSApplicationWillUnhideNotification = @"NSApplicationWillUnhideNotification";
NSNotificationName NSApplicationWillUpdateNotification = @"NSApplicationWillUpdateNotification";
NSNotificationName NSApplicationWillTerminateNotification = @"NSApplicationWillTerminateNotification";
NSNotificationName NSApplicationDidChangeScreenParametersNotification =
    @"NSApplicationDidChangeScreenParametersNotification";
NSNotificationName NSApplicationProtectedDataWillBecomeUnavailableNotification =
    @"NSApplicationProtectedDataWillBecomeUnavailableNotification";
NSNotificationName NSApplicationProtectedDataDidBecomeAvailableNotification =
    @"NSApplicationProtectedDataDidBecomeAvailableNotification";
NSNotificationName const NSApplicationDidChangeOcclusionStateNotification =
    @"NSApplicationDidChangeOcclusionStateNotification";
NSString *const NSApplicationLaunchIsDefaultLaunchKey = @"NSApplicationLaunchIsDefaultLaunchKey";
NSString *const NSApplicationLaunchUserNotificationKey = @"NSApplicationLaunchUserNotificationKey";
NSString *const NSApplicationLaunchRemoteNotificationKey = @"NSApplicationLaunchRemoteNotificationKey";
NSRunLoopMode NSModalPanelRunLoopMode = @"NSModalPanelRunLoopMode";
NSRunLoopMode NSEventTrackingRunLoopMode = @"NSEventTrackingRunLoopMode";
NSAboutPanelOptionKey const NSAboutPanelOptionCredits = @"Credits";
NSAboutPanelOptionKey const NSAboutPanelOptionApplicationName = @"ApplicationName";
NSAboutPanelOptionKey const NSAboutPanelOptionApplicationIcon = @"ApplicationIcon";
NSAboutPanelOptionKey const NSAboutPanelOptionVersion = @"Version";
NSAboutPanelOptionKey const NSAboutPanelOptionApplicationVersion = @"ApplicationVersion";

static NSMutableArray<NSEvent *> *queue;
static CFRunLoopSourceRef post_source;
static CFRunLoopObserverRef display_observer;
static BOOL needs_display;
static NSWindow *key_window, *main_window;  /* not retained */
BOOL FinchRestoringKeyWindow;

@interface NSApplication (FinchModal)
- (void)_finchServerEvent:(const FWSEvent *)e;
@end

@interface NSApplication (FinchRestoration)
- (BOOL)_finchKeepsWindows;
- (void)_finchSaveWindows;
- (void)_finchForgetWindows;
- (NSUInteger)_finchRestoreWindows;
@end

@interface NSDocument (FinchKeptAtQuit)
- (void)_finchSetKeptAtQuit:(BOOL)kept;
@end

@implementation NSApplication {
    id<NSApplicationDelegate> _delegate;  /* not retained */
    NSEvent *_currentEvent;
    NSMenu *_mainMenu, *_windowsMenu, *_servicesMenu, *_helpMenu;
    NSImage *_icon;
    NSApplicationActivationPolicy _policy;
    NSApplicationPresentationOptions _presentation;
    NSMutableArray *_modalWindows;   /* the modal session stack */
    NSInteger _modalResponse;
    NSAppearance *_appearance;
    struct {
        unsigned running : 1;
        unsigned active : 1;
        unsigned hidden : 1;
        unsigned launched : 1;
        unsigned stopModal : 1;
        unsigned terminating : 1;
        unsigned opened : 1;     /* it was launched to open something, and has */
        unsigned restored : 1;   /* windows came back from the last launch */
    } _a;
}

#pragma mark - Creating

+ (NSApplication *)sharedApplication
{
    if (!NSApp) {
        NSApp = [[self alloc] init];
    }
    return NSApp;
}

static void
server_event(const FWSEvent *e, void *info)
{
    [(NSApplication *)NSApp _finchServerEvent:e];
}

static void
post_perform(void *info)
{
    /* Nothing to do: being signalled makes the run loop return to -nextEventMatchingMask:. */
}

static void
before_waiting(CFRunLoopObserverRef observer, CFRunLoopActivity activity, void *info)
{
    if (needs_display)
        [(NSApplication *)NSApp updateWindows];
}

/* The main run loop's pools: a stack, as run loops nest (modal sessions, tracking). */
extern void *objc_autoreleasePoolPush(void);
extern void objc_autoreleasePoolPop(void *pool);
static void *run_loop_pools[64];
static int run_loop_pool_depth;

static void
pool_observer(CFRunLoopObserverRef observer, CFRunLoopActivity activity, void *info)
{
    switch (activity) {
    case kCFRunLoopEntry:
        if (run_loop_pool_depth < 64)
            run_loop_pools[run_loop_pool_depth] = objc_autoreleasePoolPush();
        run_loop_pool_depth++;
        break;
    case kCFRunLoopBeforeWaiting:
        if (run_loop_pool_depth > 0 && run_loop_pool_depth <= 64) {
            objc_autoreleasePoolPop(run_loop_pools[run_loop_pool_depth - 1]);
            run_loop_pools[run_loop_pool_depth - 1] = objc_autoreleasePoolPush();
        }
        break;
    case kCFRunLoopExit:
        if (run_loop_pool_depth > 0) {
            run_loop_pool_depth--;
            if (run_loop_pool_depth < 64)
                objc_autoreleasePoolPop(run_loop_pools[run_loop_pool_depth]);
        }
        break;
    default:
        break;
    }
}

- (instancetype)init
{
    if (NSApp && NSApp != self) {
        [self release];
        return [NSApp retain];
    }
    self = [super init];
    if (!self)
        return nil;
    NSApp = self;
    if (!queue)
        queue = [[NSMutableArray alloc] init];
    CFRunLoopRef main = CFRunLoopGetMain();
    CFRunLoopAddCommonMode(main, (CFStringRef)NSEventTrackingRunLoopMode);
    CFRunLoopAddCommonMode(main, (CFStringRef)NSModalPanelRunLoopMode);
    CFRunLoopSourceContext ctx = {0};
    ctx.perform = post_perform;
    post_source = CFRunLoopSourceCreate(NULL, 0, &ctx);
    CFRunLoopAddSource(main, post_source, kCFRunLoopCommonModes);
    display_observer = CFRunLoopObserverCreate(NULL, kCFRunLoopBeforeWaiting, true, 2000000, before_waiting, NULL);
    CFRunLoopAddObserver(main, display_observer, kCFRunLoopCommonModes);
    /* an autorelease pool for each pass of the main run loop, as Apple's: pushed on entry,
       drained and pushed again before waiting, drained on exit. Without it, what a pass
       autoreleases (drawing, layout, timers) piles up until the next event's pool goes. */
    CFRunLoopObserverRef enter = CFRunLoopObserverCreate(NULL, kCFRunLoopEntry, true, -2147483647, pool_observer, NULL);
    CFRunLoopObserverRef leave = CFRunLoopObserverCreate(NULL, kCFRunLoopBeforeWaiting | kCFRunLoopExit, true, 2147483647,
                                                         pool_observer, NULL);
    CFRunLoopAddObserver(main, enter, kCFRunLoopCommonModes);
    CFRunLoopAddObserver(main, leave, kCFRunLoopCommonModes);
    FWSSetEventHandler(server_event, NULL);
    _policy = NSApplicationActivationPolicyRegular;
    return self;
}

- (NSString *)description
{
    return [NSString stringWithFormat:@"<%@: %p>", [self class], self];
}

#pragma mark - Delegate

- (id<NSApplicationDelegate>)delegate { return _delegate; }

- (void)setDelegate:(id<NSApplicationDelegate>)delegate
{
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    if (_delegate)
        [nc removeObserver:_delegate name:nil object:self];
    _delegate = delegate;
    if (!delegate)
        return;
    static const struct {
        const char *selector;
        NSNotificationName const *name;
    } hooks[] = {
        {"applicationWillFinishLaunching:", &NSApplicationWillFinishLaunchingNotification},
        {"applicationDidFinishLaunching:", &NSApplicationDidFinishLaunchingNotification},
        {"applicationWillBecomeActive:", &NSApplicationWillBecomeActiveNotification},
        {"applicationDidBecomeActive:", &NSApplicationDidBecomeActiveNotification},
        {"applicationWillResignActive:", &NSApplicationWillResignActiveNotification},
        {"applicationDidResignActive:", &NSApplicationDidResignActiveNotification},
        {"applicationWillHide:", &NSApplicationWillHideNotification},
        {"applicationDidHide:", &NSApplicationDidHideNotification},
        {"applicationWillUnhide:", &NSApplicationWillUnhideNotification},
        {"applicationDidUnhide:", &NSApplicationDidUnhideNotification},
        {"applicationWillUpdate:", &NSApplicationWillUpdateNotification},
        {"applicationDidUpdate:", &NSApplicationDidUpdateNotification},
        {"applicationWillTerminate:", &NSApplicationWillTerminateNotification},
        {"applicationDidChangeScreenParameters:", &NSApplicationDidChangeScreenParametersNotification},
        {"applicationDidChangeOcclusionState:", &NSApplicationDidChangeOcclusionStateNotification},
    };
    for (size_t i = 0; i < sizeof hooks / sizeof *hooks; i++) {
        SEL sel = sel_registerName(hooks[i].selector);
        if ([(id)delegate respondsToSelector:sel])
            [nc addObserver:delegate selector:sel name:*hooks[i].name object:self];
    }
}

#pragma mark - Windows

- (NSArray<NSWindow *> *)windows { return FinchAllWindows(); }
- (NSWindow *)keyWindow { return key_window; }
- (NSWindow *)mainWindow { return main_window; }
- (NSWindow *)modalWindow { return [_modalWindows lastObject]; }

void
FinchApplicationSetKeyWindow(NSWindow *window)
{
    key_window = window;
}

void
FinchApplicationSetMainWindow(NSWindow *window)
{
    main_window = window;
}

void
FinchApplicationNeedsDisplay(void)
{
    if (needs_display)
        return;
    needs_display = YES;
    CFRunLoopWakeUp(CFRunLoopGetMain());
}

void
FinchApplicationWindowOrderedOut(NSWindow *window)
{
    NSApplication *app = NSApp;
    if (!app || app->_a.terminating || ![app->_delegate respondsToSelector:
                                                            @selector(applicationShouldTerminateAfterLastWindowClosed:)])
        return;
    for (NSWindow *w in FinchAllWindows())
        if (w != window && [w isVisible] && ![w isKindOfClass:[NSPanel class]])
            return;
    if ([app->_delegate applicationShouldTerminateAfterLastWindowClosed:app])
        [app performSelector:@selector(terminate:) withObject:app afterDelay:0];
}

- (NSWindow *)windowWithWindowNumber:(NSInteger)number
{
    return FinchWindowForNumber(number);
}

- (void)enumerateWindowsWithOptions:(NSWindowListOptions)options
                         usingBlock:(void (NS_NOESCAPE ^)(NSWindow *, BOOL *))block
{
    BOOL stop = NO;
    for (NSWindow *w in FinchAllWindows()) {
        block(w, &stop);
        if (stop)
            break;
    }
}

/* As Apple's: the visible windows, front to back. */
- (NSArray *)orderedWindows { return FinchOrderedWindows(); }

- (void)updateWindows
{
    needs_display = NO;
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc postNotificationName:NSApplicationWillUpdateNotification object:self];
    for (NSWindow *w in FinchAllWindows())
        if ([w isVisible] && [w isAutodisplay])
            [w displayIfNeeded];
    [nc postNotificationName:NSApplicationDidUpdateNotification object:self];
}

- (void)setWindowsNeedUpdate:(BOOL)flag
{
    if (flag)
        FinchApplicationNeedsDisplay();
}

- (NSWindow *)makeWindowsPerform:(SEL)selector inOrder:(BOOL)inOrder
{
    for (NSWindow *w in FinchAllWindows())
        if (((BOOL(*)(id, SEL))objc_msgSend)(w, selector))
            return w;
    return nil;
}

- (void)miniaturizeAll:(id)sender
{
    for (NSWindow *w in FinchAllWindows())
        if ([w isVisible])
            [w miniaturize:sender];
}

- (void)arrangeInFront:(id)sender
{
    for (NSWindow *w in FinchAllWindows())
        if ([w isVisible])
            [w orderFront:sender];
}

#pragma mark - Events

static void set_current(NSApplication *app, NSEvent *e);
extern void FinchSetAccentColor(NSColor *color); /* NSColor.m */

- (NSEvent *)currentEvent { return _currentEvent; }
/* (WebKit sends a key event again, once a page has not used it) */
- (void)_setCurrentEvent:(NSEvent *)event { set_current(self, event); }

/*
 * For WebKit's processes, which have an application object but no windows: it is there for accessibility, wants
 * nothing from the Dock (Finch's applications ask it for nothing until they have a tile), and has the accent colour
 * of the app that shows the page.
 */
+ (void)_accessibilityInitialize { [self sharedApplication]; }
+ (void)_preventDockConnections {}
- (NSColor *)_effectiveAccentColor { return [NSColor controlAccentColor]; }
- (void)_setAccentColor:(NSColor *)color { FinchSetAccentColor(color); }

static void
set_current(NSApplication *app, NSEvent *e)
{
    [e retain];
    [app->_currentEvent release];
    app->_currentEvent = e;
}

/* A window-server event: activation is handled here; input is queued. */
- (void)_finchServerEvent:(const FWSEvent *)e
{
    if (e->type == FWS_EVENT_APP_ACTIVATED || e->type == FWS_EVENT_APP_DEACTIVATED) {
        /* Late news: since then a window of this app was made key, which made it the active one again.
           (Taken as said, that window would stop being key here and stay so, deaf to the keyboard.) */
        FWSInputState now;
        if (e->type == FWS_EVENT_APP_DEACTIVATED && FWSGetInputState(&now) && now.active_pid == getpid())
            return;
        [self _finchSetActive:e->type == FWS_EVENT_APP_ACTIVATED];
        /* brought forward by the Rail or another app: as on macOS, its key window is key again */
        if (e->type == FWS_EVENT_APP_ACTIVATED && e->button) {
            FinchRestoringKeyWindow = YES;
            [self _finchRestoreKeyWindow];
            FinchRestoringKeyWindow = NO;
        }
        return;
    }
    if (e->type == FWS_EVENT_WINDOW_MOVED || e->type == FWS_EVENT_RESIZE) {
        FinchWindowServerEvent(e);
        return;
    }
    if (e->type == FWS_EVENT_POINTER_LEFT) {
        [FinchWindowForNumber(e->window) _finchPointerLeft];
        return;
    }
    if (e->type == FWS_EVENT_DOWN_OUTSIDE) {
        FinchMenuCancelTracking(NO);
        [[NSNotificationCenter defaultCenter] postNotificationName:@"FinchMouseDownOutsideNotification" object:self];
        return;
    }
    if (e->type == FWS_EVENT_INSTRUMENTS_CHANGED) {
        FinchMenuBarInstrumentsChanged();
        return;
    }
    if (e->type == FWS_EVENT_WINDOWS_CHANGED) {
        /* (to the desktop's own processes, which asked with FWSWatchWindows) */
        [[NSNotificationCenter defaultCenter] postNotificationName:@"FinchWindowsChangedNotification" object:self];
        return;
    }
    if (e->type == FWS_EVENT_SCREEN_LOCKED) {
        [[NSNotificationCenter defaultCenter] postNotificationName:@"FinchScreenLockedNotification" object:self
                                                          userInfo:@{@"locked" : @(e->button != 0)}];
        return;
    }
    if (e->type == FWS_EVENT_KEY_LAYOUT_CHANGED) {
        [[NSNotificationCenter defaultCenter] postNotificationName:NSTextInputContextKeyboardSelectionDidChangeNotification
                                                            object:[NSTextInputContext currentInputContext]];
        return;
    }
    if (e->type == FWS_EVENT_DRAG || e->type == FWS_EVENT_DRAG_REPLY) {
        /* a drag from another app over one of ours, or another app's answer to ours */
        extern void FinchDragMessage(const FWSEvent *e); /* (NSDraggingSession.m) */
        FinchDragMessage(e);
        return;
    }
    if (e->type == FWS_EVENT_HOTKEY_DOWN || e->type == FWS_EVENT_HOTKEY_UP) {
        /* a Carbon hot key (RegisterEventHotKey): to HIToolbox's handlers */
        static void (*carbon_hotkey)(uint32_t, bool);
        static dispatch_once_t once;
        dispatch_once(&once, ^{ carbon_hotkey = dlsym(RTLD_DEFAULT, "FinchHIToolboxHotKey"); });
        if (carbon_hotkey)
            carbon_hotkey(e->button, e->type == FWS_EVENT_HOTKEY_DOWN);
        return;
    }
    NSWindow *window = FinchWindowForNumber(e->window);
    if ((e->type == FWS_EVENT_KEY_DOWN || e->type == FWS_EVENT_KEY_UP || e->type == FWS_EVENT_FLAGS_CHANGED) &&
        !window)
        window = key_window;
    NSEvent *event = FinchEventFromServer(e, window);
    if (!event)
        return;
    NSRect screen = [[NSScreen mainScreen] frame];
    NSUInteger buttons = [NSEvent pressedMouseButtons];
    switch (e->type) {
    case FWS_EVENT_LEFT_DOWN: buttons |= 1; break;
    case FWS_EVENT_LEFT_UP: buttons &= ~1u; break;
    case FWS_EVENT_RIGHT_DOWN: buttons |= 2; break;
    case FWS_EVENT_RIGHT_UP: buttons &= ~2u; break;
    case FWS_EVENT_OTHER_DOWN: buttons |= 1u << e->button; break;
    case FWS_EVENT_OTHER_UP: buttons &= ~(1u << e->button); break;
    }
    FinchEventNoteModifiers([event modifierFlags], NSMakePoint(e->screen_x, NSMaxY(screen) - e->screen_y), buttons);
    /* Coalesce moves and drags, as macOS does. */
    NSEventType type = [event type];
    if ((type == NSEventTypeMouseMoved || type == NSEventTypeLeftMouseDragged) && [queue count] &&
        [[queue lastObject] type] == type && [[queue lastObject] window] == window)
        [queue removeLastObject];
    [queue addObject:event];
}

static __weak NSWindow *last_key; /* the key window when the app was last active */

- (void)_finchRestoreKeyWindow
{
    if ([key_window isVisible])
        return;
    NSWindow *front = [last_key isVisible] ? last_key : nil;
    if (front) {
        [front makeKeyWindow];
        return;
    }
    for (NSWindow *w in [self orderedWindows])
        if ([w isVisible] && [w canBecomeKeyWindow] && [w level] == NSNormalWindowLevel) {
            front = w;
            break;
        }
    [front makeKeyWindow];
}

- (void)_finchSetActive:(BOOL)active
{
    if (_a.active == (unsigned)active)
        return;
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc postNotificationName:active ? NSApplicationWillBecomeActiveNotification : NSApplicationWillResignActiveNotification
                      object:self];
    _a.active = active;
    if (!active && key_window) {
        /* (no window of an app that isn't active is key) */
        last_key = key_window;
        [key_window resignKeyWindow];
    }
    if (!active)
        for (NSWindow *w in FinchAllWindows())
            if ([w hidesOnDeactivate] && [w isVisible])
                [w orderOut:self];
    [nc postNotificationName:active ? NSApplicationDidBecomeActiveNotification : NSApplicationDidResignActiveNotification
                      object:self];
}

static NSEvent *
take_matching(NSEventMask mask, BOOL dequeue)
{
    for (NSUInteger i = 0; i < [queue count]; i++) {
        NSEvent *e = queue[i];
        if (mask & NSEventMaskFromType([e type])) {
            [[e retain] autorelease];
            if (dequeue)
                [queue removeObjectAtIndex:i];
            return e;
        }
    }
    return nil;
}

- (NSEvent *)nextEventMatchingMask:(NSEventMask)mask untilDate:(NSDate *)expiration inMode:(NSRunLoopMode)mode
                           dequeue:(BOOL)deqFlag
{
    if (!mode)
        mode = NSDefaultRunLoopMode;
    for (;;) {
        NSEvent *e = take_matching(mask, deqFlag);
        if (e && deqFlag) {
            e = FinchEventApplyLocalMonitors(e);
            if (!e)
                continue;
        }
        if (e) {
            if (deqFlag)
                set_current(self, e);
            return e;
        }
        NSTimeInterval wait = expiration ? [expiration timeIntervalSinceNow] : 0;
        if (wait <= 0) {
            /* one pass, to pick up what is pending */
            CFRunLoopRunInMode((CFStringRef)mode, 0, true);
            e = take_matching(mask, deqFlag);
            if (e && deqFlag)
                e = FinchEventApplyLocalMonitors(e);
            if (e && deqFlag)
                set_current(self, e);
            return e;
        }
        if (needs_display) {
            /* (while a program animates and nothing happens, this doesn't return for its caller's pool to drain) */
            @autoreleasepool {
                [self updateWindows];
            }
        }
        CFRunLoopRunResult r = CFRunLoopRunInMode((CFStringRef)mode, MIN(wait, 1e10), true);
        if (r == kCFRunLoopRunFinished)
            [NSThread sleepForTimeInterval:MIN(wait, 0.01)];  /* nothing to wait on in this mode */
    }
}

- (void)discardEventsMatchingMask:(NSEventMask)mask beforeEvent:(NSEvent *)lastEvent
{
    NSUInteger end = lastEvent ? [queue indexOfObjectIdenticalTo:lastEvent] : [queue count];
    if (end == NSNotFound)
        end = [queue count];
    for (NSInteger i = (NSInteger)end - 1; i >= 0; i--)
        if (mask & NSEventMaskFromType([queue[(NSUInteger)i] type]))
            [queue removeObjectAtIndex:(NSUInteger)i];
}

- (void)postEvent:(NSEvent *)event atStart:(BOOL)flag
{
    if (!event)
        return;
    if (flag)
        [queue insertObject:event atIndex:0];
    else
        [queue addObject:event];
    CFRunLoopSourceSignal(post_source);
    CFRunLoopWakeUp(CFRunLoopGetMain());
}

/* A drag begun while an event was handled runs as soon as that event is done, before
   any later event is read (NSDraggingSession.m), as Apple's takes over the mouse. */
- (void)sendEvent:(NSEvent *)event
{
    extern void FinchRunPendingDrag(void);
    [self _finchDispatchEvent:event];
    FinchRunPendingDrag();
}

- (void)_finchDispatchEvent:(NSEvent *)event
{
    NSEventType type = [event type];
    switch (type) {
    case NSEventTypeKeyDown:
        if ([event modifierFlags] & (NSEventModifierFlagCommand | NSEventModifierFlagControl)) {
            if ([[self keyWindow] performKeyEquivalent:event])
                return;
            if ([_mainMenu performKeyEquivalent:event])
                return;
        }
        [[self keyWindow] sendEvent:event];
        break;
    case NSEventTypeKeyUp:
    case NSEventTypeFlagsChanged:
        [[self keyWindow] sendEvent:event];
        break;
    case NSEventTypeAppKitDefined:
        if ([event subtype] == FinchEventSubtypeLiveResize)
            [[event window] _finchRunLiveResize];
        break;
    case NSEventTypeSystemDefined:
    case NSEventTypeApplicationDefined:
    case NSEventTypePeriodic:
        break;
    default: {
        NSWindow *w = [event window];
        if (_modalWindows.count && w && w != [_modalWindows lastObject] && ![w worksWhenModal]) {
            if (type == NSEventTypeLeftMouseDown)
                NSBeep();
            return;
        }
        [w sendEvent:event];
        break;
    }
    }
}

- (void)preventWindowOrdering {}

#pragma mark - Running

- (BOOL)isRunning { return _a.running; }
/* SPI SwiftUI calls as an app starts (through its private-API shims): launch is complete
   when the app finishes launching, and the rest change nothing in Finch's AppKit. */
- (void)markAppLaunchComplete {}
- (void)_setAlwaysCallDelegateBeforeSidebandUpdaters:(BOOL)flag {}
- (void)_setAlwaysInstallWindowTabItems:(BOOL)flag {}
- (void)_setUsingModernDocuments:(BOOL)flag {}

- (BOOL)isActive { return _a.active; }

/* FINCH_DUMP_VIEWS=SECONDS prints every window's views once, that long after launch (to see
   why an app's window looks wrong) */
static void
dump_view(NSView *v, int depth)
{
    NSRect f = [v frame], b = [v bounds];
    NSRect inWindow = [v convertRect:b toView:nil];
    fprintf(stderr, "%*s%s frame %s bounds %s in window %s%s%s%s%s\n", depth * 2, "", object_getClassName(v),
            NSStringFromRect(f).UTF8String, NSStringFromRect(b).UTF8String, NSStringFromRect(inWindow).UTF8String,
            [v isHidden] ? " hidden" : "", [v isOpaque] ? " opaque" : "", [v isFlipped] ? " flipped" : "",
            [v wantsLayer] ? " layer" : "");
    if ([v isKindOfClass:[NSButton class]]) {
        NSButton *b = (NSButton *)v;
        fprintf(stderr, "%*s  title \"%s\" image %s position %ld bezel %ld action %s\n", depth * 2, "", [[b title] UTF8String],
                [b image] ? NSStringFromSize([[b image] size]).UTF8String : "none", (long)[b imagePosition], (long)[b bezelStyle],
                [b action] ? sel_getName([b action]) : "-");
    }
    for (NSView *sub in [v subviews])
        dump_view(sub, depth + 1);
}

/* FINCH_DUMP_THREADS=SECONDS prints every thread's stack once, that long after launch (to
   see what an app is waiting on): each thread's frame-pointer chain, named with dladdr. */
static void
dump_threads(void)
{
    thread_act_array_t threads;
    mach_msg_type_number_t count;
    if (task_threads(mach_task_self(), &threads, &count) != KERN_SUCCESS)
        return;
    thread_t me = mach_thread_self();
    for (mach_msg_type_number_t i = 0; i < count; i++) {
        fprintf(stderr, "thread %u%s\n", i, threads[i] == me ? " (dumping)" : "");
        if (threads[i] == me)
            continue;
        thread_suspend(threads[i]);
        arm_thread_state64_t st;
        mach_msg_type_number_t n = ARM_THREAD_STATE64_COUNT;
        if (thread_get_state(threads[i], ARM_THREAD_STATE64, (thread_state_t)&st, &n) == KERN_SUCCESS) {
            uintptr_t pcs[40];
            int depth = 0;
            pcs[depth++] = (uintptr_t)__darwin_arm_thread_state64_get_pc(st);
            pcs[depth++] = (uintptr_t)__darwin_arm_thread_state64_get_lr(st);
            uintptr_t fp = (uintptr_t)__darwin_arm_thread_state64_get_fp(st);
            while (fp && depth < 40 && !(fp & 7)) {
                uintptr_t *frame = (uintptr_t *)fp;
                uintptr_t next = frame[0], lr = frame[1] & 0x0000000fffffffffULL;
                if (!lr || next <= fp)
                    break;
                pcs[depth++] = lr;
                fp = next;
            }
            for (int k = 0; k < depth; k++) {
                Dl_info info;
                uintptr_t pc = pcs[k] & 0x0000000fffffffffULL;
                if (dladdr((void *)pc, &info) && info.dli_sname)
                    fprintf(stderr, "  %2d %s %s + %lu\n", k, strrchr(info.dli_fname, '/') ? strrchr(info.dli_fname, '/') + 1 : info.dli_fname,
                            info.dli_sname, (unsigned long)(pc - (uintptr_t)info.dli_saddr));
                else if (dladdr((void *)pc, &info))
                    fprintf(stderr, "  %2d %s + 0x%lx\n", k, strrchr(info.dli_fname, '/') ? strrchr(info.dli_fname, '/') + 1 : info.dli_fname,
                            (unsigned long)(pc - (uintptr_t)info.dli_fbase));
                else
                    fprintf(stderr, "  %2d 0x%lx\n", k, (unsigned long)pc);
            }
        }
        thread_resume(threads[i]);
    }
}

/* FINCH_PROFILE_MAIN=SECONDS[,COUNT] samples the main thread's stack COUNT times (100 by
   default), 20 ms apart, starting that long after launch, and prints the functions seen,
   the most often first: where a busy main thread spends its time. */
static void
sample_main_thread(thread_t main, int samples)
{
    NSCountedSet *seen = [NSCountedSet set];
    NSCountedSet *leaves = [NSCountedSet set];
    for (int s = 0; s < samples; s++) {
        usleep(20000);
        thread_suspend(main);
        arm_thread_state64_t st;
        mach_msg_type_number_t n = ARM_THREAD_STATE64_COUNT;
        uintptr_t pcs[64];
        int depth = 0;
        if (thread_get_state(main, ARM_THREAD_STATE64, (thread_state_t)&st, &n) == KERN_SUCCESS) {
            pcs[depth++] = (uintptr_t)__darwin_arm_thread_state64_get_pc(st);
            uintptr_t fp = (uintptr_t)__darwin_arm_thread_state64_get_fp(st);
            while (fp && depth < 64 && !(fp & 7)) {
                uintptr_t *frame = (uintptr_t *)fp;
                uintptr_t next = frame[0], lr = frame[1] & 0x0000000fffffffffULL;
                if (!lr || next <= fp)
                    break;
                pcs[depth++] = lr;
                fp = next;
            }
        }
        thread_resume(main);
        NSMutableSet *once = [NSMutableSet set];
        for (int k = 0; k < depth; k++) {
            Dl_info info;
            uintptr_t pc = pcs[k] & 0x0000000fffffffffULL;
            NSString *name;
            if (dladdr((void *)pc, &info) && info.dli_sname)
                name = [NSString stringWithFormat:@"%s %s", strrchr(info.dli_fname, '/') ? strrchr(info.dli_fname, '/') + 1 : info.dli_fname, info.dli_sname];
            else if (dladdr((void *)pc, &info))
                name = [NSString stringWithFormat:@"%s + 0x%lx", strrchr(info.dli_fname, '/') ? strrchr(info.dli_fname, '/') + 1 : info.dli_fname,
                                                  (unsigned long)(pc - (uintptr_t)info.dli_fbase)];
            else
                name = [NSString stringWithFormat:@"0x%lx", (unsigned long)pc];
            if (k == 0)
                [leaves addObject:name];
            if (![once containsObject:name]) {
                [once addObject:name];
                [seen addObject:name];
            }
        }
    }
    for (NSCountedSet *set in @[ seen, leaves ]) {
        fprintf(stderr, set == seen ? "main thread, %d samples (inclusive):\n" : "leaf functions:\n", samples);
        NSArray *sorted = [[set allObjects] sortedArrayUsingComparator:^NSComparisonResult(id a, id b) {
            NSUInteger x = [set countForObject:a], y = [set countForObject:b];
            return x > y ? NSOrderedAscending : x < y ? NSOrderedDescending : NSOrderedSame;
        }];
        for (NSUInteger i = 0; i < sorted.count && i < 60; i++)
            fprintf(stderr, "  %4lu %s\n", (unsigned long)[set countForObject:sorted[i]], [sorted[i] UTF8String]);
    }
    /* then how long a block sent to the main queue waits */
    for (int i = 0; i < 3; i++) {
        uint64_t sent = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        __block uint64_t ran = 0;
        dispatch_async(dispatch_get_main_queue(), ^{
            ran = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            dispatch_semaphore_signal(done);
        });
        if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)))
            fprintf(stderr, "main queue: no answer in 5 s\n");
        else
            fprintf(stderr, "main queue: %.1f ms\n", (ran - sent) / 1e6);
    }
}

/* FINCH_TRACE_EXIT=1: the stack of whatever ends the process with exit(), on stderr. */
static void
trace_exit(void)
{
    void *frames[64];
    int n = backtrace(frames, 64);
    fprintf(stderr, "exit, from:\n");
    for (int i = 1; i < n; i++) {
        Dl_info info;
        if (dladdr(frames[i], &info) && info.dli_fname)
            fprintf(stderr, "  %2d %s %s + %ld\n", i, strrchr(info.dli_fname, '/') ? strrchr(info.dli_fname, '/') + 1 : info.dli_fname,
                    info.dli_sname ?: "?", (long)((char *)frames[i] - (char *)(info.dli_saddr ?: info.dli_fbase)));
        else
            fprintf(stderr, "  %2d %p\n", i, frames[i]);
    }
}

/* The thread and main-thread sampling switches start as AppKit loads (on the main thread),
   so they see an app that never gets as far as launching. */
static thread_t sampledMainThread;

/* On a thread of their own, not dispatch's: they still run when every dispatch worker is
   blocked (a deadlock is what they're often for). */
static void *
thread_sampling(void *arg)
{
    const char *sampleEnv = getenv("FINCH_PROFILE_MAIN");
    const char *threadsEnv = getenv("FINCH_DUMP_THREADS");
    double sampleAt = sampleEnv ? atof(sampleEnv) : -1, dumpAt = threadsEnv ? atof(threadsEnv) : -1;
    double now = 0;
    for (int step = 0; step < 2; step++) {
        double next = sampleAt >= 0 && (dumpAt < 0 || sampleAt <= dumpAt) ? sampleAt : dumpAt;
        if (next < 0)
            break;
        if (next > now)
            usleep((useconds_t)((next - now) * 1e6));
        now = next;
        if (next == sampleAt) {
            const char *comma = strchr(sampleEnv, ',');
            int samples = comma ? atoi(comma + 1) : 100;
            @autoreleasepool {
                sample_main_thread(sampledMainThread, samples > 0 ? samples : 100);
            }
            sampleAt = -1;
        } else {
            dump_threads();
            dumpAt = -1;
        }
    }
    return NULL;
}

__attribute__((constructor)) static void
schedule_thread_sampling(void)
{
    if (getenv("FINCH_PROFILE_MAIN") || getenv("FINCH_DUMP_THREADS")) {
        sampledMainThread = mach_thread_self();
        pthread_t t;
        pthread_create(&t, NULL, thread_sampling, NULL);
        pthread_detach(t);
    }
    if (getenv("FINCH_TRACE_EXIT"))
        atexit(trace_exit);
}

static void
schedule_view_dump(void)
{
    const char *env = getenv("FINCH_DUMP_VIEWS");
    if (!env)
        return;
    [NSTimer scheduledTimerWithTimeInterval:atof(env) repeats:NO block:^(NSTimer *t) {
        for (NSWindow *w in [NSApp windows]) {
            fprintf(stderr, "window \"%s\" %s%s\n", [[w title] UTF8String], NSStringFromRect([w frame]).UTF8String,
                    [w isVisible] ? "" : " (not visible)");
            NSView *top = [[w contentView] superview] ?: [w contentView];
            if (top)
                dump_view(top, 1);
        }
    }];
}

- (void)finishLaunching
{
    if (_a.launched)
        return;
    _a.launched = YES;
    schedule_view_dump();
    [self _finchFollowAppearance];
    [self _finchInstallAppleEventHandlers];
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc postNotificationName:NSApplicationWillFinishLaunchingNotification object:self];
    if (_policy == NSApplicationActivationPolicyRegular)
        [self activateIgnoringOtherApps:YES];
    FinchMenuBarDidLaunch();  /* the menu bar shows from now on (FinchMenuWindow.m) */
    /* the windows kept when the app last quit (NSWindowRestoration.m) */
    _a.restored = [self _finchRestoreWindows] > 0;
    [nc postNotificationName:NSApplicationDidFinishRestoringWindowsNotification object:self];
    /* What Launch Services launched it to open (FinchAppleEvents.m), before it has finished */
    _a.opened = [self _finchHandleLaunchEvents];
    [nc postNotificationName:NSApplicationDidFinishLaunchingNotification
                      object:self
                    userInfo:@{NSApplicationLaunchIsDefaultLaunchKey : @(!_a.opened)}];
    /* Then what its command line names, or an untitled document. */
    [self performSelector:@selector(_finchOpenLaunchDocuments) withObject:nil afterDelay:0];
}

/* As Apple's: a document app is one whose document types name a document class it has
   (an app can declare types it only views or exports, with no NSDocument behind them). */
static BOOL
is_document_app(void)
{
    for (NSDictionary *t in [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleDocumentTypes"]) {
        NSString *cls = [t isKindOfClass:[NSDictionary class]] ? t[@"NSDocumentClass"] : nil;
        if ([cls isKindOfClass:[NSString class]] && NSClassFromString(cls))
            return YES;
    }
    return NO;
}

/*
 * The files named on the command line (a program started by hand, or by
 * Launch Services without an Apple event server), else an untitled document.
 */
- (void)_finchOpenLaunchDocuments
{
    NSMutableArray<NSURL *> *urls = [NSMutableArray array];
    NSArray *args = [[NSProcessInfo processInfo] arguments];
    for (NSUInteger i = 1; i < [args count]; i++) {
        NSString *a = args[i];
        if ([a hasPrefix:@"-"]) {
            i++;  /* -Key value: a defaults argument */
            continue;
        }
        if ([[NSFileManager defaultManager] fileExistsAtPath:a])
            [urls addObject:[NSURL fileURLWithPath:a]];
    }
    if ([urls count])
        [self _finchOpenURLs:urls];
    else if (!_a.opened && !_a.restored) /* as Apple's: none when windows were restored */
        [self _finchOpenUntitled];
}

/*
 * Opens URLs the app was sent: the delegate does (application:openURLs:,
 * application:openFiles:, application:openFile:), else the shared document
 * controller, for apps that declare document types.
 */
- (FinchOpenResult)_finchOpenURLs:(NSArray<NSURL *> *)urls
{
    id d = _delegate;
    if ([d respondsToSelector:@selector(application:openURLs:)]) {
        [d application:self openURLs:urls];
        return FinchOpenDone;
    }
    for (NSURL *u in urls)
        if (![u isFileURL])
            return FinchOpenUnhandled;
    if ([d respondsToSelector:@selector(application:openFiles:)]) {
        [d application:self openFiles:[urls valueForKey:@"path"]];
        return FinchOpenReplies;
    }
    if ([d respondsToSelector:@selector(application:openFile:)]) {
        BOOL all = YES;
        for (NSURL *u in urls)
            all &= [d application:self openFile:[u path]];
        return all ? FinchOpenDone : FinchOpenFailed;
    }
    if (is_document_app()) {
        for (NSURL *u in urls)
            [[NSDocumentController sharedDocumentController]
                openDocumentWithContentsOfURL:u
                                      display:YES
                            completionHandler:^(NSDocument *doc, BOOL already, NSError *error) {
                                if (error) {
                                    NSLog(@"Couldn't open %@: %@", [u path], error);
                                    [self presentError:error];
                                }
                            }];
        return FinchOpenDone;
    }
    NSLog(@"Nothing opens %@: the app has no document class and its delegate opens no files", urls);
    return FinchOpenUnhandled;
}

/* applicationShouldOpenUntitledFile:, then applicationOpenUntitledFile: or the document controller */
- (void)_finchOpenUntitled
{
    id d = _delegate;
    if ([d respondsToSelector:@selector(applicationShouldOpenUntitledFile:)] && ![d applicationShouldOpenUntitledFile:self])
        return;
    if ([d respondsToSelector:@selector(applicationOpenUntitledFile:)]) {
        [d applicationOpenUntitledFile:self];
    } else if (is_document_app()) {
        NSError *error = nil;
        if (![[NSDocumentController sharedDocumentController] openUntitledDocumentAndDisplay:YES error:&error] && error)
            [self presentError:error];
    }
}

- (void)run
{
    [self finishLaunching];
    _a.running = YES;
    while (_a.running) {
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        NSEvent *e = [self nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate distantFuture]
                                          inMode:NSDefaultRunLoopMode dequeue:YES];
        if (e)
            [self sendEvent:e];
        [pool drain];
    }
}

static NSEvent *
wake_event(void)
{
    return [NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint modifierFlags:0
                             timestamp:0 windowNumber:0 context:nil subtype:0 data1:0 data2:0];
}

- (void)stop:(id)sender
{
    if (_modalWindows.count) {
        [self stopModal];
        return;
    }
    _a.running = NO;
    [self postEvent:wake_event() atStart:NO];
}

- (void)terminate:(id)sender
{
    /* as Apple's: documents that autosave in place are saved before quitting; when the
       app's windows are kept, untitled ones too, to Autosave Information, to come back
       with their windows at the next launch, edited still */
    Class dc = FINCH_CLASS(NSDocumentController);
    BOOL keep = [self _finchKeepsWindows];
    if (dc)
        for (NSDocument *doc in [[[[dc sharedDocumentController] documents] copy] autorelease]) {
            if (![[doc class] autosavesInPlace] || (![doc fileURL] && !keep))
                continue;
            if ([doc hasUnautosavedChanges])
                [doc autosaveWithImplicitCancellability:NO completionHandler:^(NSError *error) {}];
            if (keep && ([doc fileURL] || [doc autosavedContentsFileURL]))
                [doc _finchSetKeptAtQuit:YES];
        }
    /* the rest (those that don't autosave, and untitled ones when windows aren't kept) are
       asked about, as Apple's are, before the app's delegate is */
    if (dc && [[dc sharedDocumentController] hasEditedDocuments]) {
        [[dc sharedDocumentController] reviewUnsavedDocumentsWithAlertTitle:nil cancellable:YES delegate:self
                                                         didReviewAllSelector:@selector(_finchDocumentController:didReviewAll:contextInfo:)
                                                                  contextInfo:NULL];
        return;
    }
    [self _finchAskDelegateToTerminate];
}

- (void)_finchDocumentController:(id)dc didReviewAll:(BOOL)all contextInfo:(void *)contextInfo
{
    if (all)
        [self _finchAskDelegateToTerminate];
    else {
        for (NSDocument *doc in [dc documents])
            [doc _finchSetKeptAtQuit:NO];
        [self _finchAnswerQuit:NO];
    }
}

- (void)_finchAskDelegateToTerminate
{
    NSApplicationTerminateReply reply = NSTerminateNow;
    if ([(id)_delegate respondsToSelector:@selector(applicationShouldTerminate:)])
        reply = [_delegate applicationShouldTerminate:self];
    if (reply == NSTerminateNow)
        [self _finchTerminateNow];
    else if (reply == NSTerminateCancel)
        [self _finchAnswerQuit:NO];
}

- (void)replyToApplicationShouldTerminate:(BOOL)shouldTerminate
{
    if (shouldTerminate)
        [self _finchTerminateNow];
    else
        [self _finchAnswerQuit:NO];
}

- (void)_finchTerminateNow
{
    _a.terminating = YES;
    if ([self _finchKeepsWindows])
        [self _finchSaveWindows];
    else
        [self _finchForgetWindows];
    [[NSNotificationCenter defaultCenter] postNotificationName:NSApplicationWillTerminateNotification object:self];
    [[NSUserDefaults standardUserDefaults] synchronize];
    [self _finchAnswerQuit:YES];
    exit(0);
}

- (void)activateIgnoringOtherApps:(BOOL)flag
{
    [self _finchSetActive:YES];
}

- (void)activate
{
    [self activateIgnoringOtherApps:YES];
}

- (void)yieldActivationToApplication:(NSRunningApplication *)application {}
- (void)yieldActivationToApplicationWithBundleIdentifier:(NSString *)bundleIdentifier {}

- (void)deactivate
{
    [self _finchSetActive:NO];
}

- (void)hide:(id)sender
{
    if (_a.hidden)
        return;
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc postNotificationName:NSApplicationWillHideNotification object:self];
    for (NSWindow *w in FinchAllWindows())
        if ([w isVisible] && [w canHide])
            [w orderOut:sender];
    _a.hidden = YES;
    [nc postNotificationName:NSApplicationDidHideNotification object:self];
}

- (void)unhide:(id)sender
{
    [self unhideWithoutActivation];
    [self activateIgnoringOtherApps:YES];
}

- (void)unhideWithoutActivation
{
    if (!_a.hidden)
        return;
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc postNotificationName:NSApplicationWillUnhideNotification object:self];
    _a.hidden = NO;
    [nc postNotificationName:NSApplicationDidUnhideNotification object:self];
}

- (BOOL)isHidden { return _a.hidden; }
- (void)hideOtherApplications:(id)sender {}
- (void)unhideAllApplications:(id)sender {}

- (NSApplicationActivationPolicy)activationPolicy { return _policy; }

- (BOOL)setActivationPolicy:(NSApplicationActivationPolicy)policy
{
    _policy = policy;
    return YES;
}

- (NSApplicationPresentationOptions)presentationOptions { return _presentation; }
- (void)setPresentationOptions:(NSApplicationPresentationOptions)options { _presentation = options; }
- (NSApplicationPresentationOptions)currentSystemPresentationOptions { return _presentation; }
- (NSApplicationOcclusionState)occlusionState { return NSApplicationOcclusionStateVisible; }
- (NSInteger)requestUserAttention:(NSRequestUserAttentionType)type { return 0; }
- (void)cancelUserAttentionRequest:(NSInteger)request {}
- (BOOL)isProtectedDataAvailable { return YES; }
- (NSUserInterfaceLayoutDirection)userInterfaceLayoutDirection { return NSUserInterfaceLayoutDirectionLeftToRight; }
- (void)registerForRemoteNotifications {}
- (void)unregisterForRemoteNotifications {}
- (BOOL)isRegisteredForRemoteNotifications { return NO; }
- (void)registerServicesMenuSendTypes:(NSArray *)send returnTypes:(NSArray *)ret {}
- (void)disableRelaunchOnLogin {}
- (void)enableRelaunchOnLogin {}
- (BOOL)isAutomaticCustomizeTouchBarMenuItemEnabled { return NO; }
- (void)setAutomaticCustomizeTouchBarMenuItemEnabled:(BOOL)flag {}

- (NSAppearance *)appearance { return _appearance; }
- (void)setAppearance:(NSAppearance *)appearance
{
    [self _finchChangeAppearance:^{
        [_appearance autorelease];
        _appearance = [appearance retain];
    }];
}
static NSAppearance *system_appearance;
/*
 * As Apple's: the system's appearance (AppleInterfaceStyle Dark in the global domain) unless the
 * app sets its own or asks for Aqua (NSRequiresAquaSystemAppearance). Fieldwork draws Night for it.
 */
- (NSAppearance *)effectiveAppearance
{
    if (_appearance)
        return _appearance;
    if (!system_appearance) {
        NSString *style = [[NSUserDefaults standardUserDefaults] stringForKey:@"AppleInterfaceStyle"];
        BOOL dark = style && [style caseInsensitiveCompare:@"Dark"] == NSOrderedSame;
        if ([[[NSBundle mainBundle] objectForInfoDictionaryKey:@"NSRequiresAquaSystemAppearance"] boolValue])
            dark = NO;
        system_appearance = [[NSAppearance appearanceNamed:dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua] retain];
    }
    return system_appearance;
}

/* When the app's appearance is another one after that, observers of effectiveAppearance hear it, and every window
   without one of its own draws again. */
- (void)_finchChangeAppearance:(void (NS_NOESCAPE ^)(void))change
{
    NSAppearanceName before = [[[self effectiveAppearance] name] retain];
    [self willChangeValueForKey:@"effectiveAppearance"];
    change();
    [self didChangeValueForKey:@"effectiveAppearance"];
    if (![[[self effectiveAppearance] name] isEqualToString:before])
        for (NSWindow *w in [self windows])
            if (![w appearance])
                FinchWindowAppearanceDidChange(w);
    [before release];
}

/* The user chose Day or Night (SkyLight's SLSSetAppearanceThemeLegacy, which Settings calls). */
- (void)_finchFollowAppearance
{
    int token;
    notify_register_dispatch("org.finch.appearance", &token, dispatch_get_main_queue(), ^(int t) {
        CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
        [self _finchChangeAppearance:^{
            [system_appearance release];
            system_appearance = nil;
        }];
    });
}

#pragma mark - Modal sessions

struct _NSModalSession {
    NSWindow *window;
    NSInteger response;
    BOOL done;
};

- (NSModalSession)beginModalSessionForWindow:(NSWindow *)window
{
    if (!_modalWindows)
        _modalWindows = [[NSMutableArray alloc] init];
    [_modalWindows addObject:window];
    NSModalSession s = calloc(1, sizeof *s);
    s->window = window;
    s->response = NSModalResponseContinue;
    if (![window isVisible])
        [window center];
    [window makeKeyAndOrderFront:self];
    _a.stopModal = NO;
    return s;
}

- (NSModalResponse)runModalSession:(NSModalSession)session
{
    NSEvent *e;
    while (!_a.stopModal &&
           (e = [self nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate distantPast] inMode:NSModalPanelRunLoopMode
                                    dequeue:YES]))
        [self sendEvent:e];
    if (_a.stopModal) {
        _a.stopModal = NO;
        return _modalResponse;
    }
    return NSModalResponseContinue;
}

- (void)endModalSession:(NSModalSession)session
{
    [_modalWindows removeObjectIdenticalTo:session->window];
    free(session);
}

- (NSModalResponse)runModalForWindow:(NSWindow *)window
{
    NSModalSession s = [self beginModalSessionForWindow:window];
    NSModalResponse r;
    for (;;) {
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        NSEvent *e = [self nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate distantFuture]
                                          inMode:NSModalPanelRunLoopMode dequeue:YES];
        if (e && !_a.stopModal)
            [self sendEvent:e];
        [pool drain];
        if (_a.stopModal) {
            _a.stopModal = NO;
            r = _modalResponse;
            break;
        }
    }
    [self endModalSession:s];
    return r;
}

- (void)stopModal
{
    [self stopModalWithCode:NSModalResponseStop];
}

- (void)stopModalWithCode:(NSModalResponse)code
{
    _modalResponse = code;
    _a.stopModal = YES;
    [self postEvent:wake_event() atStart:NO];
}

- (void)abortModal
{
    [self stopModalWithCode:NSModalResponseAbort];
}

- (NSInteger)runModalForWindow:(NSWindow *)window relativeToWindow:(NSWindow *)docWindow
{
    return [self runModalForWindow:window];
}

- (void)beginSheet:(NSWindow *)sheet modalForWindow:(NSWindow *)docWindow modalDelegate:(id)modalDelegate
    didEndSelector:(SEL)didEndSelector contextInfo:(void *)contextInfo
{
    [docWindow beginSheet:sheet completionHandler:nil];
}

- (void)endSheet:(NSWindow *)sheet
{
    [[sheet sheetParent] endSheet:sheet];
}

- (void)endSheet:(NSWindow *)sheet returnCode:(NSInteger)returnCode
{
    [[sheet sheetParent] endSheet:sheet returnCode:returnCode];
}

#pragma mark - Actions

/* Where an action with no target goes: the key window's responder chain, the key window and its delegate,
 * the same for the main window, then the app and its delegate. */
- (id)targetForAction:(SEL)action
{
    return [self targetForAction:action to:nil from:nil];
}

static id
responds(id object, SEL action)
{
    return object && [object respondsToSelector:action] ? object : nil;
}

static id
search_window(NSWindow *w, SEL action)
{
    if (!w)
        return nil;
    for (NSResponder *r = [w firstResponder]; r; r = [r nextResponder])
        if ([r respondsToSelector:action])
            return r;
    id t = responds(w, action) ?: responds([w delegate], action);
    if (!t && [[w windowController] document])
        t = responds([[w windowController] document], action);
    return t;
}

/* As Apple's, an explicit target is returned as it is; -sendAction:to:from: resolves without calling the
 * (overridable) -targetForAction:to:from:. */
static id
resolve_target(NSApplication *self, SEL action, id target)
{
    if (!action)
        return nil;
    if (target)
        return target;
    id t = search_window([self keyWindow], action);
    if (!t && [self mainWindow] != [self keyWindow])
        t = search_window([self mainWindow], action);
    if (!t)
        t = responds(self, action) ?: responds(self->_delegate, action);
    if (!t) {
        Class dc = FINCH_CLASS(NSDocumentController);
        id shared = dc ? [dc sharedDocumentController] : nil;
        t = responds(shared, action);
    }
    return t;
}

- (id)targetForAction:(SEL)action to:(id)target from:(id)sender
{
    return resolve_target(self, action, target);
}

- (BOOL)sendAction:(SEL)action to:(id)target from:(id)sender
{
    id t = resolve_target(self, action, target);
    if (!t || ![t respondsToSelector:action])
        return NO;
    ((void (*)(id, SEL, id))objc_msgSend)(t, action, sender);
    return YES;
}

- (BOOL)tryToPerform:(SEL)action with:(id)object
{
    if ([super tryToPerform:action with:object])
        return YES;
    if (_delegate && [(id)_delegate respondsToSelector:action]) {
        ((void (*)(id, SEL, id))objc_msgSend)(_delegate, action, object);
        return YES;
    }
    return NO;
}

- (id)validRequestorForSendType:(NSPasteboardType)sendType returnType:(NSPasteboardType)returnType
{
    return nil;
}

#pragma mark - Menus and the icon

- (NSMenu *)mainMenu { return _mainMenu; }
- (void)setMainMenu:(NSMenu *)menu
{
    [_mainMenu autorelease];
    _mainMenu = [menu retain];
    FinchMenuBarUpdate();  /* redraws the menu bar, once launched (FinchMenuWindow.m) */
}
- (NSMenu *)windowsMenu { return _windowsMenu; }
- (void)setWindowsMenu:(NSMenu *)menu
{
    [_windowsMenu autorelease];
    _windowsMenu = [menu retain];
    FinchWindowsMenuChanged();
}
- (NSMenu *)servicesMenu { return _servicesMenu; }
- (void)setServicesMenu:(NSMenu *)menu { [_servicesMenu autorelease]; _servicesMenu = [menu retain]; }
- (NSMenu *)helpMenu { return _helpMenu; }
- (void)setHelpMenu:(NSMenu *)menu { [_helpMenu autorelease]; _helpMenu = [menu retain]; }
/* One the app set, or its bundle's. */
- (NSImage *)applicationIconImage
{
    return _icon ?: FinchMainBundleIcon();
}
- (void)setApplicationIconImage:(NSImage *)image { [_icon autorelease]; _icon = [image retain]; }
- (NSDockTile *)dockTile { return FinchApplicationDockTile(self); }
- (void)orderFrontStandardAboutPanel:(id)sender {}
- (void)orderFrontStandardAboutPanelWithOptions:(NSDictionary *)options {}
- (void)orderFrontCharacterPalette:(id)sender {}
- (void)orderFrontColorPanel:(id)sender {}
- (void)runPageLayout:(id)sender {}
- (void)showHelp:(id)sender {}
- (void)activateContextHelpMode:(id)sender {}

#pragma mark - Errors

/* The error's recovery attempter, given the alert button chosen (NSAlert.m's buttons are the options). */
static BOOL
attempt_recovery(NSError *error, NSModalResponse response)
{
    id attempter = [error recoveryAttempter];
    NSInteger option = response - NSAlertFirstButtonReturn;
    if (!attempter || option < 0 || option >= (NSInteger)[[error localizedRecoveryOptions] count] ||
        ![attempter respondsToSelector:@selector(attemptRecoveryFromError:optionIndex:)])
        return NO;
    return [attempter attemptRecoveryFromError:error optionIndex:(NSUInteger)option];
}

- (BOOL)presentError:(NSError *)error
{
    if ([(id)_delegate respondsToSelector:@selector(application:willPresentError:)])
        error = [_delegate application:self willPresentError:error];
    return attempt_recovery(error, [[NSAlert alertWithError:error] runModal]);
}

- (void)presentError:(NSError *)error modalForWindow:(NSWindow *)window delegate:(id)delegate
    didPresentSelector:(SEL)didPresentSelector contextInfo:(void *)contextInfo
{
    if ([(id)_delegate respondsToSelector:@selector(application:willPresentError:)])
        error = [_delegate application:self willPresentError:error];
    [[NSAlert alertWithError:error] beginSheetModalForWindow:window
                                           completionHandler:^(NSModalResponse r) {
                                               BOOL recovered = attempt_recovery(error, r);
                                               if (delegate && didPresentSelector)
                                                   ((void (*)(id, SEL, BOOL, void *))objc_msgSend)(
                                                       delegate, didPresentSelector, recovered, contextInfo);
                                           }];
}

@end

#pragma mark - NSApplicationMain

int
NSApplicationMain(int argc, const char *argv[])
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSBundle *bundle = [NSBundle mainBundle];
    NSDictionary *info = [bundle infoDictionary];
    Class principal = NSClassFromString(info[@"NSPrincipalClass"]);
    if (!principal || ![principal isSubclassOfClass:[NSApplication class]])
        principal = [NSApplication class];
    NSApplication *app = [principal sharedApplication];
    NSString *nib = info[@"NSMainNibFile"];
    if ([nib length]) {
        Class nibClass = FINCH_CLASS(NSNib);
        id loaded = nibClass ? [[[nibClass alloc] initWithNibNamed:nib bundle:bundle] autorelease] : nil;
        if (![loaded instantiateWithOwner:app topLevelObjects:NULL])
            NSLog(@"Unable to load nib file: %@, exiting", nib);
    } else if ([info[@"NSMainStoryboardFile"] length]) {
        FinchStoryboardLaunch(app, bundle);  /* NSStoryboard.m */
    }
    [pool drain];
    [app run];
    return 0;
}

BOOL
NSShowsServicesMenuItem(NSString *itemName)
{
    return YES;
}

NSInteger
NSSetShowsServicesMenuItem(NSString *itemName, BOOL enabled)
{
    return 0;
}

BOOL
NSPerformService(NSString *itemName, NSPasteboard *pboard)
{
    return NO;
}

void
NSUpdateDynamicServices(void)
{
}

/*
 * Services providers. Finch has no services daemon (pbs) yet, so other apps
 * can't call a provider; the app's own provider is kept, as Apple's API keeps it.
 */
static NSMutableDictionary *service_providers;

void
NSRegisterServicesProvider(id provider, NSServiceProviderName name)
{
    if (!name)
        return;
    if (!service_providers)
        service_providers = [[NSMutableDictionary alloc] init];
    if (provider)
        service_providers[name] = provider;
    else
        [service_providers removeObjectForKey:name];
}

void
NSUnregisterServicesProvider(NSServiceProviderName name)
{
    if (name)
        [service_providers removeObjectForKey:name];
}

@implementation NSApplication (NSServicesHandling)

static id services_provider;

- (id)servicesProvider { return services_provider; }

- (void)setServicesProvider:(id)provider
{
    [provider retain];
    [services_provider release];
    services_provider = provider;
}

@end

/* The Dock menu a nib connects (the dockMenu outlet). Finch has no Dock yet; it's kept. */
@implementation NSApplication (FinchDockMenu)
static NSMenu *dock_menu;
- (NSMenu *)dockMenu { return dock_menu; }
- (void)setDockMenu:(NSMenu *)menu
{
    [menu retain];
    [dock_menu release];
    dock_menu = menu;
}
@end

@implementation NSApplication (FinchMore)
- (IBAction)orderFrontFontPanel:(id)sender { [[NSFontManager sharedFontManager] orderFrontFontPanel:sender]; }
/* Window restoration isn't kept between launches yet. */
- (BOOL)restoreWindowWithIdentifier:(NSUserInterfaceItemIdentifier)identifier state:(NSCoder *)state
                  completionHandler:(void (^)(NSWindow *, NSError *))completionHandler
{
    return NO;
}
- (void)invalidateRestorableState {}
/* Apple's performance-test hooks. */
- (void)startedTest:(NSString *)name {}
- (void)finishedTest:(NSString *)name {}
@end

#pragma mark - Help menu search

static NSMutableArray *search_handlers;
static BOOL help_book_search = YES;

@implementation NSApplication (FinchHelpSearch)

/* Handlers the Help menu's search field asks for matching items (Finch's Help menu has
   no search field yet; the handlers are kept for it). */
- (void)registerUserInterfaceItemSearchHandler:(id<NSUserInterfaceItemSearching>)handler
{
    if (!search_handlers)
        search_handlers = [[NSMutableArray alloc] init];
    if (handler && ![search_handlers containsObject:handler])
        [search_handlers addObject:handler];
}

- (void)unregisterUserInterfaceItemSearchHandler:(id<NSUserInterfaceItemSearching>)handler
{
    [search_handlers removeObject:handler];
}

- (BOOL)defaultHelpBookSearchEnabled { return help_book_search; }
- (void)setDefaultHelpBookSearchEnabled:(BOOL)flag { help_book_search = flag; }

@end
