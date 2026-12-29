/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Ending the user's session. The apps are the window server's clients, with windows or without, and
 * each is asked with the quit Apple event, whose answer says whether it does: an app with
 * unsaved work asks the user first and may stay (userCanceledErr). They're asked one at a
 * time, the frontmost first, so an app that stays leaves those behind it alone.
 * Nothing here ends an app by force: the login window does that to what is left of the session,
 * and only once every app has quit.
 */
#import "Session.h"
#import <Carbon/Carbon.h>
#import <IOKit/IOMessage.h>
#import <IOKit/pwr_mgt/IOPMLib.h>
#include <signal.h>

bool FWSGetInputState(FWSInputState *st);
void FWSRequestSession(int32_t request);
void FWSSetKeyLayout(const char *identifier);
void FWSActivateApplication(pid_t pid);
size_t FWSListClients(int32_t *pids, size_t room);

const int kSessionRequests[4] = {FWS_SESSION_LOCK, FWS_SESSION_LOG_OUT, FWS_SESSION_RESTART, FWS_SESSION_SHUT_DOWN};

BOOL
session_open(void)
{
    FWSInputState st;
    return FWSGetInputState(&st) && (st.flags & FWS_INPUT_SESSION);
}

static NSString *
session_verb(int request)
{
    return request == FWS_SESSION_LOG_OUT ? @"Log Out" : request == FWS_SESSION_RESTART ? @"Restart" : @"Shut Down";
}

NSString *
session_title(int request)
{
    return request == FWS_SESSION_LOCK ? @"Lock Screen" : [session_verb(request) stringByAppendingString:@"…"];
}

static OSStatus
key_pressed(EventHandlerCallRef next, EventRef event, void *info)
{
    EventHotKeyID key = {0, 0};
    GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, NULL, sizeof key, NULL, &key);
    /* (a question has a run loop of its own, which this event isn't to wait for) */
    dispatch_async(dispatch_get_main_queue(), ^{
      if (session_open())
          session_ask(key.id == 1 ? FWS_SESSION_LOCK : FWS_SESSION_LOG_OUT, key.id == 3);
    });
    return noErr;
}

/* The key that types a letter with Command down, in the layout there is now (some change to a Latin one for
   Command). A layout without the letter has it where a US keyboard does. */
static UInt32
key_of(UniChar letter, UInt32 otherwise)
{
    TISInputSourceRef source = TISCopyCurrentKeyboardLayoutInputSource();
    CFDataRef data = source ? TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) : NULL;
    UInt32 found = otherwise;
    for (UInt16 code = 0; data && code < 128; code++) {
        UInt32 dead = 0;
        UniCharCount n = 0;
        UniChar typed[4];
        if (UCKeyTranslate((const UCKeyboardLayout *)CFDataGetBytePtr(data), code, kUCKeyActionDown, cmdKey >> 8, LMGetKbdType(),
                           kUCKeyTranslateNoDeadKeysMask, &dead, 4, &n, typed) == noErr && n == 1 && typed[0] == letter) {
            found = code;
            break;
        }
    }
    if (source)
        CFRelease(source);
    return found;
}

static void
register_keys(void)
{
    static const UInt32 held[3] = {controlKey | cmdKey, shiftKey | cmdKey, shiftKey | optionKey | cmdKey};
    static EventHotKeyRef keys[3];
    UInt32 code = key_of('q', kVK_ANSI_Q);
    for (UInt32 i = 0; i < 3; i++) {
        if (keys[i])
            UnregisterEventHotKey(keys[i]);
        keys[i] = NULL;
        RegisterEventHotKey(code, held[i], (EventHotKeyID){'sess', i + 1}, GetApplicationEventTarget(), 0, &keys[i]);
    }
}

#define SCREENSAVER CFSTR("com.apple.screensaver")

NSInteger
session_idle(void)
{
    CFPreferencesAppSynchronize(SCREENSAVER);
    id n = CFBridgingRelease(CFPreferencesCopyAppValue(CFSTR("idleTime"), SCREENSAVER));
    return [n isKindOfClass:[NSNumber class]] && [n integerValue] >= 0 ? [n integerValue] : 20 * 60;
}

void
session_set_idle(NSInteger seconds)
{
    CFPreferencesSetAppValue(CFSTR("idleTime"), (__bridge CFNumberRef)@(seconds), SCREENSAVER);
    CFPreferencesAppSynchronize(SCREENSAVER);
}

/* A film, a call or a presentation says that the display is to stay on. */
static BOOL
display_is_held(void)
{
    CFDictionaryRef status = NULL;
    if (IOPMCopyAssertionsStatus(&status) != kIOReturnSuccess || !status)
        return NO;
    NSDictionary *d = CFBridgingRelease(status);
    return [d[(__bridge NSString *)kIOPMAssertPreventUserIdleDisplaySleep] intValue] || [d[(__bridge NSString *)kIOPMAssertionTypeNoDisplaySleep] intValue];
}

static BOOL
is_locked(void)
{
    FWSInputState st;
    return FWSGetInputState(&st) && (st.flags & FWS_INPUT_LOCKED);
}

static void
look_for_idleness(void)
{
    NSInteger limit = session_idle();
    if (limit > 0 && !is_locked() && CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateCombinedSessionState, kCGAnyInputEventType) >= limit &&
        !display_is_held())
        FWSRequestSession(FWS_SESSION_LOCK);
}

static io_connect_t power;

/* Sleep waits for the answer, which is given once the screen is covered. */
static void
power_changed(void *info, io_service_t service, natural_t message, void *argument)
{
    if (message == kIOMessageSystemWillSleep) {
        FWSRequestSession(FWS_SESSION_LOCK);
        is_locked(); /* (its reply comes after the server has done that) */
    }
    if (message == kIOMessageSystemWillSleep || message == kIOMessageCanSystemSleep)
        IOAllowPowerChange(power, (intptr_t)argument);
}

/* The user's own layout, else the computer's, which the login window has (their preferences fall back to it). */
static void
use_layout(void)
{
    char identifier[64];
    id saved = CFBridgingRelease(CFPreferencesCopyAppValue(CFSTR("AppleCurrentKeyboardLayoutInputSourceID"), CFSTR("com.apple.HIToolbox")));
    if ([saved isKindOfClass:[NSString class]] && [saved getCString:identifier maxLength:sizeof identifier encoding:NSUTF8StringEncoding])
        FWSSetKeyLayout(identifier);
}

/* All there are; those the user has chosen from (in Settings), when there's more than one, come first. */
NSMenu *
session_layouts(id target, SEL action)
{
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Keyboard"];
    NSArray *all = CFBridgingRelease(TISCreateInputSourceList(NULL, true)), *own = CFBridgingRelease(TISCreateInputSourceList(NULL, false));
    if (own.count < 2)
        own = @[];
    NSMutableArray *sources = [own mutableCopy];
    for (id source in all)
        if (![own containsObject:source])
            [sources addObject:source];
    for (id source in sources) {
        if (own.count && menu.numberOfItems == (NSInteger)own.count)
            [menu addItem:[NSMenuItem separatorItem]];
        TISInputSourceRef s = (__bridge TISInputSourceRef)source;
        NSMenuItem *i = [menu addItemWithTitle:(__bridge NSString *)TISGetInputSourceProperty(s, kTISPropertyLocalizedName) action:action keyEquivalent:@""];
        i.target = target;
        i.representedObject = source;
        i.state = CFBooleanGetValue(TISGetInputSourceProperty(s, kTISPropertyInputSourceIsSelected)) ? NSControlStateValueOn : NSControlStateValueOff;
    }
    return menu;
}

void
session_set_layout(id source)
{
    TISInputSourceRef s = (__bridge TISInputSourceRef)source;
    if (TISEnableInputSource(s) != noErr || TISSelectInputSource(s) != noErr)
        NSBeep();
}

void
session_begin(void)
{
    use_layout();
    EventTypeSpec pressed = {kEventClassKeyboard, kEventHotKeyPressed};
    InstallApplicationEventHandler(NewEventHandlerUPP(key_pressed), 1, &pressed, NULL, NULL);
    register_keys();
    /* (from the window server: whoever changed the layout) */
    [[NSNotificationCenter defaultCenter] addObserverForName:NSTextInputContextKeyboardSelectionDidChangeNotification object:nil
                                                       queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) { register_keys(); }];
    NSTimer *idle = [NSTimer timerWithTimeInterval:5 repeats:YES block:^(NSTimer *t) { look_for_idleness(); }];
    idle.tolerance = 2;
    [[NSRunLoop mainRunLoop] addTimer:idle forMode:NSRunLoopCommonModes];
    IONotificationPortRef port = NULL;
    io_object_t notifier;
    power = IORegisterForSystemPower(NULL, &port, power_changed, &notifier);
    if (power)
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port), kCFRunLoopCommonModes);
}

/* The apps here: those with windows, shown or not, front to back, then those without. */
static NSArray<NSRunningApplication *> *
session_apps(void)
{
    NSMutableArray *apps = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet setWithObject:@(getpid())];
    NSArray *list = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionAll | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
    int32_t clients[1024];
    size_t n = FWSListClients(clients, 1024);
    NSMutableArray<NSNumber *> *pids = [NSMutableArray arrayWithArray:[list valueForKey:(id)kCGWindowOwnerPID]];
    for (size_t i = 0; i < MIN(n, 1024); i++)
        [pids addObject:@(clients[i])];
    for (NSNumber *pid in pids) {
        if ([seen containsObject:pid])
            continue;
        [seen addObject:pid];
        NSRunningApplication *a = [NSRunningApplication runningApplicationWithProcessIdentifier:pid.intValue];
        if (a && !a.terminated && a.activationPolicy == NSApplicationActivationPolicyRegular)
            [apps addObject:a];
    }
    return apps;
}

typedef NS_ENUM(NSInteger, Answer) { AnswerQuit, AnswerStays, AnswerNothing };

static BOOL
gone_within(NSRunningApplication *a, NSTimeInterval seconds)
{
    for (NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds]; !a.terminated; usleep(50000))
        if (end.timeIntervalSinceNow < 0)
            return NO;
    return YES;
}

/* (off the main thread) */
static Answer
ask_to_quit(NSRunningApplication *a, NSTimeInterval patience)
{
    pid_t pid = a.processIdentifier;
    __block BOOL answered = NO;
    /* one that takes a while is asking the user something: it comes forward */
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      if (!answered && !a.terminated)
          FWSActivateApplication(pid);
    });
    NSAppleEventDescriptor *quit =
        [NSAppleEventDescriptor appleEventWithEventClass:kCoreEventClass eventID:kAEQuitApplication
                                        targetDescriptor:[NSAppleEventDescriptor descriptorWithProcessIdentifier:pid]
                                                returnID:kAutoGenerateReturnID transactionID:kAnyTransactionID];
    NSError *error = nil;
    [quit sendEventWithOptions:NSAppleEventSendWaitForReply | NSAppleEventSendCanInteract timeout:patience error:&error];
    dispatch_sync(dispatch_get_main_queue(), ^{ answered = YES; });
    if (error.code == userCanceledErr)
        return AnswerStays;
    if (error.code == errAETimeout)
        return a.terminated ? AnswerQuit : AnswerNothing;
    /* (a signal is for one that handles no such events, as with NSRunningApplication's terminate) */
    if (error && !a.terminated)
        kill(pid, SIGTERM);
    return gone_within(a, MIN(patience, 20)) ? AnswerQuit : AnswerNothing;
}

static NSModalResponse
say(NSString *title, NSString *text, NSImage *icon, NSString *button, BOOL cancel)
{
    NSAlert *alert = [NSAlert new];
    alert.icon = icon;
    alert.messageText = title;
    alert.informativeText = text;
    [alert addButtonWithTitle:button];
    if (cancel)
        [alert addButtonWithTitle:@"Cancel"];
    [NSApp activateIgnoringOtherApps:YES];
    return [alert runModal];
}

void
session_ask(int request, BOOL sure)
{
    if (request == FWS_SESSION_LOCK) {
        FWSRequestSession(request);
        return;
    }
    static BOOL busy;
    if (busy)
        return;
    busy = YES;
    FWSInputState st = {0};
    FWSGetInputState(&st);
    pid_t front = st.active_pid;
    NSArray<NSRunningApplication *> *apps = session_apps(); /* (in the order they're in before the question) */
    NSString *verb = session_verb(request);
    NSString *title = request == FWS_SESSION_LOG_OUT ? @"Log out now?" : request == FWS_SESSION_RESTART ? @"Restart now?" : @"Shut down now?";
    if (!sure && say(title, @"Your apps will be asked to quit first.", [[NSBundle mainBundle] imageForResource:@"symbol"], verb, YES) != NSAlertFirstButtonReturn) {
        busy = NO;
        if (front > 0 && front != getpid())
            FWSActivateApplication(front);
        return;
    }
    NSTimeInterval patience = [[NSUserDefaults standardUserDefaults] doubleForKey:@"QuitTimeout"] ?: 60;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      __block NSArray<NSRunningApplication *> *left = apps;
      NSRunningApplication *stopped = nil;
      Answer answer = AnswerQuit;
      /* (and those that were opened meanwhile) */
      while (left.count && !stopped) {
          for (NSRunningApplication *a in left) {
              answer = a.terminated ? AnswerQuit : ask_to_quit(a, patience);
              if (answer != AnswerQuit) {
                  stopped = a;
                  break;
              }
          }
          if (!stopped)
              dispatch_sync(dispatch_get_main_queue(), ^{ left = session_apps(); });
      }
      dispatch_async(dispatch_get_main_queue(), ^{
        if (!stopped) {
            FWSRequestSession(request); /* the login window ends the session, and this process */
            busy = NO;
            return;
        }
        NSString *name = stopped.localizedName ?: @"An app";
        NSString *what = request == FWS_SESSION_LOG_OUT ? @"You haven’t been logged out."
                       : request == FWS_SESSION_RESTART ? @"The computer hasn’t been restarted." : @"The computer hasn’t been shut down.";
        say([NSString stringWithFormat:answer == AnswerStays ? @"“%@” is staying open" : @"“%@” hasn’t quit", name],
            [NSString stringWithFormat:@"%@ %@", what,
                                       answer == AnswerStays ? @"Finish there, then try again." : @"It isn’t answering, or is waiting for you."],
            stopped.icon, @"OK", NO);
        busy = NO;
        if (!stopped.terminated)
            FWSActivateApplication(stopped.processIdentifier);
      });
    });
}
