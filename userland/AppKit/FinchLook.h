/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Fieldwork's controls, state by state (FinchLook.m, docs/design/FIELDWORK.md). Classic draws in the cells. */
#ifndef FINCH_LOOK_H
#define FINCH_LOOK_H

#import "NSControl_Finch.h"

enum {
    FinchLookHover = 1 << 0,
    FinchLookPressed = 1 << 1,
    FinchLookDisabled = 1 << 2,
    FinchLookOn = 1 << 3,
    FinchLookPrimary = 1 << 4, /* the default button */
};

/* The pointer moved over view (or nil) at a point of the window, or left the window. */
FINCH_PRIVATE void FinchHoverMoved(NSWindow *window, NSView *view, NSPoint p);
FINCH_PRIVATE void FinchHoverLeft(NSWindow *window);
/* Whether the pointer is over a rect of a control. */
FINCH_PRIVATE BOOL FinchIsHovered(NSView *view, NSRect rect);
/* Whether a control shows that it has the keyboard. */
FINCH_PRIVATE BOOL FinchShowsFocus(NSView *view, NSFocusRingType type);

@interface NSView (FinchHover)
/* The part of a control at a point (not 0), or 0 where nothing answers the pointer. */
- (NSInteger)_finchHoverPart:(NSPoint)p;
@end

FINCH_PRIVATE CGFloat FinchControlRadius(NSControlSize size);
FINCH_PRIVATE NSColor *FinchIndicatorOutline(void);
FINCH_PRIVATE NSColor *FinchTextOnColor(NSColor *plate);
FINCH_PRIVATE NSColor *FinchPlateFill(unsigned look, NSColor *tint);
FINCH_PRIVATE void FinchDrawPlate(NSRect rect, CGFloat radius, unsigned look, NSColor *tint);
/* Fill part of a plate, within its corners. */
FINCH_PRIVATE void FinchFillPart(NSRect plate, CGFloat radius, NSRect part, NSColor *color);
FINCH_PRIVATE void FinchDrawFocus(NSRect rect, CGFloat radius, NSRect bounds);
FINCH_PRIVATE void FinchDrawDivider(CGFloat x, NSRect plate, unsigned look);
FINCH_PRIVATE void FinchDrawPointer(NSPoint c, CGFloat width, BOOL up, NSColor *color);
/* A check box's or a radio button's mark, centred in box; returns where it is. */
FINCH_PRIVATE NSRect FinchDrawCheckMark(NSRect box, NSControlSize size, NSControlStateValue state, unsigned look);
FINCH_PRIVATE NSRect FinchDrawRadioMark(NSRect box, NSControlSize size, NSControlStateValue state, unsigned look);
FINCH_PRIVATE void FinchDrawKnob(NSRect rect, BOOL horizontal, unsigned look);
FINCH_PRIVATE void FinchDrawGroove(NSRect rect, unsigned look);

#endif
