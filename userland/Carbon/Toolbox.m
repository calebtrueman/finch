/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * HIToolbox's calls that stand by themselves: commands, the mouse's and the keys' settings, the
 * UI mode, coordinates, and what there is no menu or text document of Carbon's for. Windows, views
 * and menus of Carbon's aren't declared for 64 bits, and Finch has none.
 */
#include "CarbonEvents_Finch.h"
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>

/* --- commands --- */

OSStatus
ProcessHICommand(const HICommand *inCommand)
{
    /* one from a menu, a control or a window says which; there has to be a command otherwise */
    const UInt32 sources = kHICommandFromMenu | kHICommandFromControl | kHICommandFromWindow;
    const HICommandExtended *c = (const HICommandExtended *)inCommand;
    if (!c || c->attributes >= 0x20)
        return eventNotHandledErr;
    if (c->attributes & sources ? !c->source.control : !c->commandID)
        return eventNotHandledErr;
    if (c->attributes & kHICommandFromMenu && !c->source.menu.menuItemIndex)
        return eventNotHandledErr;
    EventRef e = NULL;
    OSStatus status = CreateEvent(NULL, kEventClassCommand, kEventCommandProcess, 0, kEventAttributeNone, &e);
    if (status)
        return status;
    SetEventParameter(e, kEventParamDirectObject, typeHICommand, sizeof *inCommand, inCommand);
    status = SendEventToEventTarget(e, GetApplicationEventTarget());
    ReleaseEvent(e);
    return status;
}

/* --- the mouse and the keys --- */

OSStatus
HIMouseTrackingGetParameters(OSType inSelector, EventTime *outTime, HISize *outDistance)
{
    EventTime time;
    CGFloat distance;
    switch (inSelector) {
    case kMouseParamsSticky:
        time = 1.0 / 3, distance = 6;
        break;
    case kMouseParamsProxyIcon:
        time = 0.125, distance = 3;
        break;
    case kMouseParamsClickAndHold:
        time = 0.25, distance = 0;
        break;
    case kMouseParamsDragInitiation:
        time = 0, distance = 4;
        break;
    default:
        return paramErr;
    }
    if (outTime)
        *outTime = time;
    if (outDistance)
        *outDistance = CGSizeMake(distance, distance);
    return noErr;
}

Boolean Button(void) { return GetCurrentButtonState() & 1; }

/* In ticks: before a held key repeats, and between repeats (AppKit's are the same; the user can't change them yet). */
SInt16 LMGetKeyThresh(void) { return 30; }
SInt16 LMGetKeyRepThresh(void) { return 5; }

/* --- the UI mode: what of the menu bar and the Dock is there, which AppKit has as presentation options --- */

static const struct {
    SystemUIOptions ui;
    NSUInteger presentation; /* NSApplicationPresentationOptions */
} ui_options[] = {
    {kUIOptionDisableAppleMenu, 1 << 4},         {kUIOptionDisableProcessSwitch, 1 << 5}, {kUIOptionDisableForceQuit, 1 << 6},
    {kUIOptionDisableSessionTerminate, 1 << 7}, {kUIOptionDisableHide, 1 << 8},          {kUIOptionDisableMenuBarTransparency, 1 << 9},
};
enum { AUTO_HIDE_DOCK = 1 << 0, HIDE_DOCK = 1 << 1, AUTO_HIDE_MENU_BAR = 1 << 2, HIDE_MENU_BAR = 1 << 3 };

static SystemUIMode ui_mode;
static SystemUIOptions ui_mode_options;

/* AppKit's application, if this process has one. */
static id
application(void)
{
    Class c = objc_getClass("NSApplication");
    id *app = c ? dlsym(RTLD_DEFAULT, "NSApp") : NULL;
    return app ? *app : nil;
}

Boolean FinchApplicationIsThere(void) { return application() != nil; }
Boolean FinchApplicationIsActive(void) { return ((BOOL(*)(id, SEL))objc_msgSend)(application(), sel_registerName("isActive")); }
void FinchApplicationActivate(void) { ((void (*)(id, SEL, BOOL))objc_msgSend)(application(), sel_registerName("activateIgnoringOtherApps:"), YES); }

OSStatus
SetSystemUIMode(SystemUIMode inMode, SystemUIOptions inOptions)
{
    static const NSUInteger modes[] = {
        [kUIModeNormal] = 0,
        [kUIModeContentSuppressed] = AUTO_HIDE_DOCK,
        [kUIModeContentHidden] = HIDE_DOCK,
        [kUIModeAllHidden] = HIDE_DOCK | HIDE_MENU_BAR,
        [kUIModeAllSuppressed] = AUTO_HIDE_DOCK | AUTO_HIDE_MENU_BAR,
    };
    if (inMode > kUIModeAllSuppressed || inOptions >> 15)
        return paramErr;
    ui_mode = inMode;
    ui_mode_options = inOptions;
    id app = application();
    if (app) {
        NSUInteger p = modes[inMode];
        if (inMode == kUIModeAllHidden && inOptions & kUIOptionAutoShowMenuBar)
            p = HIDE_DOCK | AUTO_HIDE_MENU_BAR;
        for (size_t i = 0; i < sizeof ui_options / sizeof ui_options[0]; i++)
            if (inOptions & ui_options[i].ui)
                p |= ui_options[i].presentation;
        ((void (*)(id, SEL, NSUInteger))objc_msgSend)(app, sel_registerName("setPresentationOptions:"), p);
    }
    return noErr;
}

void
GetSystemUIMode(SystemUIMode *outMode, SystemUIOptions *outOptions)
{
    SystemUIMode mode = ui_mode;
    SystemUIOptions options = ui_mode_options;
    id app = application();
    if (app) {
        NSUInteger p = ((NSUInteger(*)(id, SEL))objc_msgSend)(app, sel_registerName("presentationOptions"));
        mode = p & HIDE_MENU_BAR ? kUIModeAllHidden : p & AUTO_HIDE_MENU_BAR ? (p & HIDE_DOCK ? kUIModeAllHidden : kUIModeAllSuppressed) :
               p & HIDE_DOCK ? kUIModeContentHidden : p & AUTO_HIDE_DOCK ? kUIModeContentSuppressed : kUIModeNormal;
        options &= kUIOptionAnimateMenuBar;
        if (mode == kUIModeAllHidden && p & AUTO_HIDE_MENU_BAR)
            options |= kUIOptionAutoShowMenuBar;
        for (size_t i = 0; i < sizeof ui_options / sizeof ui_options[0]; i++)
            if (p & ui_options[i].presentation)
                options |= ui_options[i].ui;
    }
    if (outMode)
        *outMode = mode;
    if (outOptions)
        *outOptions = options;
}

TextEncoding GetApplicationTextEncoding(void) { return CFStringGetSystemEncoding(); }

/* --- coordinates: the two spaces of the screen are the same (an HIPoint is in points in either); the
   others are a Carbon window's and a view's, which nothing here has --- */

void HIPointConvert(HIPoint *ioPoint, HICoordinateSpace inSource, void *inSourceObject, HICoordinateSpace inDestination, void *inDestinationObject) {}
void HISizeConvert(HISize *ioSize, HICoordinateSpace inSource, void *inSourceObject, HICoordinateSpace inDestination, void *inDestinationObject) {}
void HIRectConvert(HIRect *ioRect, HICoordinateSpace inSource, void *inSourceObject, HICoordinateSpace inDestination, void *inDestinationObject) {}

/* No Carbon menu is ever being tracked, and AppKit's text isn't a document of the Text Services Manager's. */
OSStatus GetMenuTrackingData(MenuRef theMenu, MenuTrackingData *outData) { return menuNotFoundErr; }
TSMDocumentID TSMGetActiveDocument(void) { return NULL; }
