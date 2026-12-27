/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The accessibility functions (NSAccessibility.h). Finch has no
 * accessibility server yet, so posting notifications goes nowhere; the
 * element-tree helpers work on the objects they're given, as Apple's do.
 */
#import "NSView_Finch.h"

void
NSAccessibilityPostNotification(id element, NSAccessibilityNotificationName notification)
{
}

void
NSAccessibilityPostNotificationWithUserInfo(id element, NSAccessibilityNotificationName notification,
                                            NSDictionary<NSAccessibilityNotificationUserInfoKey, id> *userInfo)
{
}

NSRect
NSAccessibilityFrameInView(NSView *parentView, NSRect frame)
{
    NSRect inWindow = [parentView convertRect:frame toView:nil];
    return [[parentView window] convertRectToScreen:inWindow];
}

NSPoint
NSAccessibilityPointInView(NSView *parentView, NSPoint point)
{
    NSPoint inWindow = [parentView convertPoint:point toView:nil];
    return [[parentView window] convertPointToScreen:inWindow];
}

BOOL
NSAccessibilitySetMayContainProtectedContent(BOOL flag)
{
    return YES;
}

NSString *
NSAccessibilityRoleDescription(NSAccessibilityRole role, NSAccessibilitySubrole subrole)
{
    if (!role)
        return nil;
    /* subroles with a name of their own, then roles not called by theirs */
    static NSDictionary<NSString *, NSString *> *subroles, *roles;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        subroles = [@{
            @"AXSwitch" : @"switch", @"AXToggle" : @"toggle button", @"AXTabButton" : @"tab",
            @"AXCloseButton" : @"close button", @"AXMinimizeButton" : @"minimize button",
            @"AXZoomButton" : @"zoom button", @"AXToolbarButton" : @"toolbar button",
            @"AXFullScreenButton" : @"full screen button", @"AXSortButton" : @"sort button",
            @"AXSecureTextField" : @"secure text field", @"AXSearchField" : @"search text field",
            @"AXIncrementArrow" : @"increment arrow button", @"AXDecrementArrow" : @"decrement arrow button",
            @"AXTableRow" : @"table row", @"AXOutlineRow" : @"outline row",
            @"AXStandardWindow" : @"standard window", @"AXDialog" : @"dialog",
            @"AXSystemDialog" : @"system dialog", @"AXFloatingWindow" : @"floating window",
            @"AXContentList" : @"content list", @"AXDefinitionList" : @"definition list",
            @"AXTimeline" : @"time line",
        } retain];
        roles = [@{
            @"AXStaticText" : @"text", @"AXTextArea" : @"text entry area", @"AXCheckBox" : @"checkbox",
            @"AXIncrementor" : @"stepper", @"AXSystemWide" : @"system wide element",
        } retain];
    });
    NSString *known = (subrole ? subroles[subrole] : nil) ?: roles[role];
    if (known)
        return known;
    /* "AXPopUpButton" -> "pop up button" */
    NSString *r = [role hasPrefix:@"AX"] ? [role substringFromIndex:2] : role;
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 0; i < [r length]; i++) {
        unichar c = [r characterAtIndex:i];
        if (i && c >= 'A' && c <= 'Z')
            [out appendString:@" "];
        [out appendFormat:@"%C", (unichar)tolower(c)];
    }
    return out;
}

NSString *
NSAccessibilityRoleDescriptionForUIElement(id element)
{
    return NSAccessibilityRoleDescription([element respondsToSelector:@selector(accessibilityRole)]
                                              ? [element accessibilityRole]
                                              : nil,
                                          [element respondsToSelector:@selector(accessibilitySubrole)]
                                              ? [element accessibilitySubrole]
                                              : nil);
}

NSString *
NSAccessibilityActionDescription(NSAccessibilityActionName action)
{
    return NSAccessibilityRoleDescription(action, nil);
}

void
NSAccessibilityRaiseBadArgumentException(id element, NSAccessibilityAttributeName attribute, id value)
{
    [NSException raise:NSAccessibilityException
                format:@"Bad argument for attribute %@ of %@: %@", attribute, element, value];
}

static BOOL
ignored(id element)
{
    return [element respondsToSelector:@selector(isAccessibilityElement)] && ![element isAccessibilityElement];
}

id
NSAccessibilityUnignoredAncestor(id element)
{
    while (element && ignored(element))
        element = [element respondsToSelector:@selector(accessibilityParent)] ? [element accessibilityParent] : nil;
    return element;
}

id
NSAccessibilityUnignoredDescendant(id element)
{
    while (element && ignored(element)) {
        NSArray *children = [element respondsToSelector:@selector(accessibilityChildren)] ? [element accessibilityChildren]
                                                                                           : nil;
        element = [children count] == 1 ? children[0] : nil;
    }
    return element;
}

NSArray *
NSAccessibilityUnignoredChildren(NSArray *originalChildren)
{
    NSMutableArray *out = [NSMutableArray array];
    for (id child in originalChildren) {
        if (!ignored(child))
            [out addObject:child];
        else if ([child respondsToSelector:@selector(accessibilityChildren)])
            [out addObjectsFromArray:NSAccessibilityUnignoredChildren([child accessibilityChildren])];
    }
    return out;
}

NSArray *
NSAccessibilityUnignoredChildrenForOnlyChild(id originalChild)
{
    return NSAccessibilityUnignoredChildren(originalChild ? @[ originalChild ] : @[]);
}
