/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The pointer in a window: cursor rects and tracking areas (FinchPointer.m, NSView.m). */
#import <AppKit/AppKit.h>

/* A view's cursor rect, in its coordinates. */
@interface FinchCursorRect : NSObject {
@public
    NSRect _rect;
    NSCursor *_cursor;
}
@end

@interface NSView (FinchPointer)
- (NSArray<FinchCursorRect *> *)_finchCursorRects;
/* This view's and its subviews' tracking areas and cursor rects, where geometry changed: here (`moved`) or below. */
- (void)_finchUpdateTracking:(BOOL)moved cursorRects:(BOOL)all enabled:(BOOL)enabled;
@end

@interface NSWindow (FinchPointer)
- (void)_finchPointerAt:(NSPoint)point inside:(BOOL)inside event:(NSEvent *)event;
- (void)_finchPointerButton:(BOOL)down event:(NSEvent *)event;
- (void)_finchPointerKeyChanged;
- (void)_finchTrackingChanged:(BOOL)all;
- (void)_finchUpdateTracking;
@end

FINCH_PRIVATE BOOL FinchTrackingAreaIsActive(NSTrackingArea *area, NSWindow *window);
/* A view has moved, changed size or scrolled (NSView.m). */
FINCH_PRIVATE void FinchViewTrackingChanged(NSView *view);
