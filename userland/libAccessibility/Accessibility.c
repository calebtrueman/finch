/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * /usr/lib/libAccessibility.dylib: the accessibility settings, for code below the
 * frameworks. Just what WebKit asks for: whether text is to be easier to read
 * (heavier system fonts), and the notification that says it changed. Everything else
 * Apple's library has is missing here, not pretended.
 */
#include <CoreFoundation/CoreFoundation.h>

__attribute__((visibility("default"))) CFStringRef kAXSEnhanceTextLegibilityChangedNotification =
    CFSTR("com.apple.accessibility.text.legibility.status");

__attribute__((visibility("default"))) Boolean
_AXSEnhanceTextLegibilityEnabled(void)
{
    Boolean there = false;
    Boolean on = CFPreferencesGetAppBooleanValue(CFSTR("EnhancedTextLegibilityEnabled"), CFSTR("com.apple.Accessibility"), &there);
    return there && on;
}
