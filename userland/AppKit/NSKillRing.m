/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The text that killing commands take and yanking gives back, shared by NSTextView and WebKit. Kills in
 * a row in one direction add to it; anything between them starts it afresh.
 */
#import <AppKit/AppKit.h>

#define EXPORT __attribute__((visibility("default")))

static NSMutableString *ring;
static enum { NOTHING, APPENDED, PREPENDED, YANKED } last;

EXPORT void
_NSInitializeKillRing(void)
{
    if (!ring)
        ring = [[NSMutableString alloc] init];
}

EXPORT void
_NSNewKillRingSequence(void)
{
    _NSInitializeKillRing();
    [ring setString:@""];
    last = NOTHING;
}

EXPORT void
_NSAppendToKillRing(NSString *text)
{
    if (last != NOTHING && last != APPENDED)
        _NSNewKillRingSequence();
    _NSInitializeKillRing();
    [ring appendString:text ?: @""];
    last = APPENDED;
}

EXPORT void
_NSPrependToKillRing(NSString *text)
{
    if (last != NOTHING && last != PREPENDED)
        _NSNewKillRingSequence();
    _NSInitializeKillRing();
    [ring insertString:text ?: @"" atIndex:0];
    last = PREPENDED;
}

EXPORT void _NSSetKillRingToYankedState(void) { last = YANKED; }
EXPORT void _NSResetKillRingOperationFlag(void) { last = NOTHING; }

EXPORT NSString *
_NSYankFromKillRing(void)
{
    last = YANKED;
    return ring ? [[ring copy] autorelease] : @"";
}
