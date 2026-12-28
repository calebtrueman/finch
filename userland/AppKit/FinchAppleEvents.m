/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The Apple events every app handles, as AppKit's does on macOS (docs/design/CORESERVICES.md):
 *
 *   oapp   opened with nothing: an untitled document (at launch, NSApplication's own)
 *   rapp   opened again: applicationShouldHandleReopen:hasVisibleWindows:
 *   odoc   files: application:openURLs:, openFiles: or openFile:, or documents
 *   pdoc   files to print: application:printFiles:..., printFile:
 *   GURL   a URL: application:openURLs:
 *   quit   terminate:; the reply says if the app or its user refused (userCanceledErr)
 *
 * An app's own handler, if it installed one first, stays. Launch Services says in an
 * attribute of its events whether the app is to come to the front.
 */
#import "AppKit_Finch.h"
#import "FinchAppleEvents.h"
#include <dlfcn.h>

#define ACTIVATE_ATTRIBUTE 'FNac' /* kFinchAEActivateAttr (CoreServices/AE/AE_Finch.h) */

static BOOL launching, openedAtLaunch;
static NSAppleEventManagerSuspensionID quitEvent;
static NSMutableArray<NSValue *> *openEvents; /* suspended until replyToOpenOrPrint:, the oldest first */

static void
set_error(NSAppleEventDescriptor *reply, OSStatus error)
{
    if (error && [reply descriptorType] == typeAppleEvent)
        [reply setParamDescriptor:[NSAppleEventDescriptor descriptorWithInt32:error] forKeyword:keyErrorNumber];
}

static NSArray<NSURL *> *
file_urls(NSAppleEventDescriptor *event)
{
    NSAppleEventDescriptor *list = [[event paramDescriptorForKeyword:keyDirectObject] coerceToDescriptorType:typeAEList];
    NSMutableArray *urls = [NSMutableArray array];
    for (NSInteger i = 1; i <= [list numberOfItems]; i++) {
        NSURL *u = [[[list descriptorAtIndex:i] coerceToDescriptorType:typeFileURL] fileURLValue];
        if (u)
            [urls addObject:u];
    }
    return urls;
}

@implementation NSApplication (FinchAppleEvents)

- (void)_finchInstallAppleEventHandlers
{
    static const struct {
        AEEventClass cls;
        AEEventID eid;
        const char *action;
    } events[] = {
        {kCoreEventClass, kAEOpenApplication, "_finchHandleOpen:reply:"},
        {kCoreEventClass, kAEReopenApplication, "_finchHandleReopen:reply:"},
        {kCoreEventClass, kAEOpenDocuments, "_finchHandleOpenDocuments:reply:"},
        {kCoreEventClass, kAEPrintDocuments, "_finchHandlePrintDocuments:reply:"},
        {kCoreEventClass, kAEQuitApplication, "_finchHandleQuit:reply:"},
        {kAEMiscStandards, kAEActivate, "_finchHandleActivate:reply:"},
        {kInternetEventClass, kAEGetURL, "_finchHandleGetURL:reply:"},
    };
    for (size_t i = 0; i < sizeof events / sizeof *events; i++) {
        AEEventHandlerUPP handler;
        SRefCon refcon;
        if (AEGetEventHandler(events[i].cls, events[i].eid, &handler, &refcon, false))
            [[NSAppleEventManager sharedAppleEventManager] setEventHandler:self
                                                               andSelector:sel_registerName(events[i].action)
                                                             forEventClass:events[i].cls
                                                                andEventID:events[i].eid];
    }
}

- (BOOL)_finchHandleLaunchEvents
{
    long (*process)(void) = (long (*)(void))dlsym(RTLD_DEFAULT, "_FinchAEProcessPending"); /* AE's own */
    launching = YES;
    if (process)
        process();
    launching = NO;
    return openedAtLaunch;
}

static void
activate_if_asked(NSAppleEventDescriptor *event)
{
    if (!launching && [event attributeDescriptorForKeyword:ACTIVATE_ATTRIBUTE])
        [NSApp activateIgnoringOtherApps:YES];
}

- (void)_finchHandleOpen:(NSAppleEventDescriptor *)event reply:(NSAppleEventDescriptor *)reply
{
    activate_if_asked(event);
    if (!launching)
        [self _finchOpenUntitled];
}

- (void)_finchHandleReopen:(NSAppleEventDescriptor *)event reply:(NSAppleEventDescriptor *)reply
{
    activate_if_asked(event);
    BOOL visible = NO;
    NSWindow *miniaturized = nil;
    for (NSWindow *w in [self windows]) {
        if (![w canBecomeMainWindow])
            continue;
        visible |= [w isVisible] && ![w isMiniaturized];
        if (!miniaturized && [w isMiniaturized])
            miniaturized = w;
    }
    id d = [self delegate];
    if ([d respondsToSelector:@selector(applicationShouldHandleReopen:hasVisibleWindows:)] &&
        ![d applicationShouldHandleReopen:self hasVisibleWindows:visible])
        return;
    if (visible)
        return;
    if (miniaturized)
        [miniaturized deminiaturize:nil];
    else
        [self _finchOpenUntitled];
}

/* Keeps an event whose sender wants an answer until the delegate gives it. */
- (void)_finchAwaitReply:(NSAppleEventDescriptor *)reply
{
    if ([reply descriptorType] != typeAppleEvent)
        return;
    NSAppleEventManagerSuspensionID s = [[NSAppleEventManager sharedAppleEventManager] suspendCurrentAppleEvent];
    if (!s)
        return;
    if (!openEvents)
        openEvents = [[NSMutableArray alloc] init];
    [openEvents addObject:[NSValue valueWithPointer:s]];
}

- (void)replyToOpenOrPrint:(NSApplicationDelegateReply)reply
{
    if (![openEvents count])
        return; /* (nobody waits to hear) */
    NSAppleEventManager *m = [NSAppleEventManager sharedAppleEventManager];
    NSAppleEventManagerSuspensionID s = [openEvents[0] pointerValue];
    [openEvents removeObjectAtIndex:0];
    set_error([m replyAppleEventForSuspensionID:s], reply == NSApplicationDelegateReplySuccess ? noErr
                                                    : reply == NSApplicationDelegateReplyCancel ? userCanceledErr
                                                                                                : errAEEventFailed);
    [m resumeWithSuspensionID:s];
}

- (void)_finchOpen:(NSArray<NSURL *> *)urls event:(NSAppleEventDescriptor *)event reply:(NSAppleEventDescriptor *)reply
{
    activate_if_asked(event);
    if (![urls count]) {
        set_error(reply, errAEDescNotFound);
        return;
    }
    openedAtLaunch |= launching;
    /* application:openFiles: is answered by replyToOpenOrPrint:, maybe before it returns */
    id d = [self delegate];
    BOOL files = YES;
    for (NSURL *u in urls)
        files &= [u isFileURL];
    if (files && ![d respondsToSelector:@selector(application:openURLs:)] && [d respondsToSelector:@selector(application:openFiles:)])
        [self _finchAwaitReply:reply];
    FinchOpenResult r = [self _finchOpenURLs:urls];
    if (r == FinchOpenUnhandled || r == FinchOpenFailed)
        set_error(reply, r == FinchOpenUnhandled ? errAEEventNotHandled : errAEEventFailed);
}

- (void)_finchHandleOpenDocuments:(NSAppleEventDescriptor *)event reply:(NSAppleEventDescriptor *)reply
{
    [self _finchOpen:file_urls(event) event:event reply:reply];
}

- (void)_finchHandleGetURL:(NSAppleEventDescriptor *)event reply:(NSAppleEventDescriptor *)reply
{
    NSString *text = [[event paramDescriptorForKeyword:keyDirectObject] stringValue];
    NSURL *u = text ? [NSURL URLWithString:text] : nil;
    [self _finchOpen:u ? @[ u ] : @[] event:event reply:reply];
}

- (void)_finchHandlePrintDocuments:(NSAppleEventDescriptor *)event reply:(NSAppleEventDescriptor *)reply
{
    activate_if_asked(event);
    openedAtLaunch |= launching;
    NSArray *files = [file_urls(event) valueForKey:@"path"];
    id d = [self delegate];
    if ([d respondsToSelector:@selector(application:printFiles:withSettings:showPrintPanels:)]) {
        NSApplicationPrintReply r = [d application:self printFiles:files withSettings:@{} showPrintPanels:YES];
        if (r == NSPrintingReplyLater)
            [self _finchAwaitReply:reply];
        else
            set_error(reply, r == NSPrintingSuccess ? noErr : r == NSPrintingCancelled ? userCanceledErr : errAEEventFailed);
    } else if ([d respondsToSelector:@selector(application:printFile:)]) {
        for (NSString *f in files)
            if (![d application:self printFile:f])
                set_error(reply, errAEEventFailed);
    } else {
        set_error(reply, errAEEventNotHandled);
    }
}

/* A script's "activate". */
- (void)_finchHandleActivate:(NSAppleEventDescriptor *)event reply:(NSAppleEventDescriptor *)reply
{
    FWSActivateApplication(getpid()); /* (its windows come forward with it) */
    [self activateIgnoringOtherApps:YES];
}

- (void)_finchHandleQuit:(NSAppleEventDescriptor *)event reply:(NSAppleEventDescriptor *)reply
{
    if (quitEvent) {
        set_error(reply, errAEEventFailed); /* it's being asked already */
        return;
    }
    if ([reply descriptorType] == typeAppleEvent)
        quitEvent = [[NSAppleEventManager sharedAppleEventManager] suspendCurrentAppleEvent];
    [self terminate:nil];
}

/* Answers the event that asked the app to quit, if one did. */
- (void)_finchAnswerQuit:(BOOL)quits
{
    if (!quitEvent)
        return;
    NSAppleEventManager *m = [NSAppleEventManager sharedAppleEventManager];
    NSAppleEventManagerSuspensionID s = quitEvent;
    quitEvent = NULL;
    set_error([m replyAppleEventForSuspensionID:s], quits ? noErr : userCanceledErr);
    [m resumeWithSuspensionID:s];
}

@end
