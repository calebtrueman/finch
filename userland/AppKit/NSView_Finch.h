/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* What NSView, NSWindow and the drawing of view trees share (NSView.m, NSWindow.m). */
#ifndef NSVIEW_FINCH_H
#define NSVIEW_FINCH_H

#import "AppKit_Finch.h"

@interface NSView (Finch)
- (BOOL)_finchHasBackingLayer; /* a layer made by -makeBackingLayer, its delegate the view */
- (void)_finchDeliverGestureEvent:(NSEvent *)event selector:(SEL)selector;
- (void)_finchSetSuperview:(NSView *)superview;
- (void)_finchSetWindow:(NSWindow *)window;
- (id)_finchLayoutState;
- (void)_finchSetLayoutState:(id)state;
@end

@interface NSWindow (Finch)
- (void)_finchInvalidateRect:(NSRect)rectInWindow;
- (CGContextRef)_finchCGContext;
- (NSRect)_finchDirtyRect; /* what is to be drawn again */
- (void)_finchFlushDrawing;
- (void)_finchResetFirstResponder;
@end

@interface NSWindow (FinchToolbar)
- (void)_finchToolbarChanged;
- (NSString *)_finchToolbarTitle; /* what a unified toolbar shows of the title, or nil */
- (NSString *)_finchToolbarSubtitle; /* and under it */
- (CGFloat)_finchTitlebarLeft; /* the room between the buttons and accessories */
- (CGFloat)_finchTitlebarRight;
- (void)_finchPlaceButtons;
- (void)_finchPlaceAccessories;
- (void)_finchAccessoriesChanged;
@end

@interface NSToolbar (Finch)
- (void)_finchSetWindow:(NSWindow *)window;
- (NSView *)_finchView;
- (void)_finchChanged;
@end

@interface NSToolbarItem (Finch)
- (void)_finchSetToolbar:(NSToolbar *)toolbar;
- (NSRect)_finchFrame;
- (void)_finchSetFrame:(NSRect)frame;
- (void)_finchPerform;
@end

@interface NSTrackingArea (Finch)
- (void)_finchSetView:(NSView *)view;
- (BOOL)_finchInside;
- (void)_finchSetInside:(BOOL)inside;
- (NSView *)_finchView;
@end

@interface NSEvent (FinchTracking)
/* The pointer has come into an area, left it, or is to have its cursor; `event` is what moved it, or nil. */
+ (NSEvent *)_finchEventWithType:(NSEventType)type area:(NSTrackingArea *)area location:(NSPoint)location of:(NSEvent *)event
                          window:(NSWindow *)window;
@end

FINCH_PRIVATE CGFloat FinchDefaultBackingScale(void);
FINCH_PRIVATE NSViewController *FinchViewControllerOf(NSView *view);
FINCH_PRIVATE CGFloat FinchViewBackingScale(NSView *view);
FINCH_PRIVATE CGAffineTransform FinchViewToBase(NSView *view);
FINCH_PRIVATE NSRect FinchViewRectBeingDrawn(NSView *view);
FINCH_PRIVATE void FinchViewDrawTree(NSView *view, CGContextRef cg, NSRect rect, BOOL inViewSpace);
/* Tell a view and its subviews (but for those with an appearance of their own) that their
   effective appearance changed: viewDidChangeEffectiveAppearance, and drawing again. */
FINCH_PRIVATE void FinchViewAppearanceDidChange(NSView *view, BOOL top);
FINCH_PRIVATE void FinchWindowAppearanceDidChange(NSWindow *window);

/* Auto Layout's hooks in NSView (NSViewLayout.m). */
FINCH_PRIVATE void FinchLayoutViewFrameDidChange(NSView *view);
FINCH_PRIVATE void FinchLayoutViewDidMoveToSuperview(NSView *view);
FINCH_PRIVATE void FinchLayoutViewWillLeaveSuperview(NSView *view, NSView *superview);
FINCH_PRIVATE void FinchLayoutViewDealloc(NSView *view);
FINCH_PRIVATE void FinchLayoutDecodeView(NSView *view, NSCoder *coder);

/* A class Finch's AppKit doesn't have yet, by name, so the build doesn't need it. */
#define FINCH_CLASS(name) ((Class)objc_getClass(#name))

/* A view's frame changed: geometry-in-window observers on it or above it are told (AppKitPrivate.m). */
FINCH_PRIVATE void FinchViewGeometryInWindowDidChange(NSView *view);


/* What a view shows with (frameOrigin, frameSize, alphaValue, hidden) while its animator takes
   it there; nil: its own. */
id FinchViewShown(NSView *view, NSString *key);
void FinchViewSetShown(NSView *view, NSString *key, id value);
/* In its window since an earlier turn of the run loop. */
BOOL FinchViewIsSetUp(NSView *view);
BOOL FinchViewNeedsLayer(NSView *view);
@interface NSView (FinchDrawingPass)
- (void)_recursiveDisplayRectIfNeededIgnoringOpacity:(NSRect)rect isVisibleRect:(BOOL)isVisibleRect
                            rectIsVisibleRectForView:(NSView *)visibleView topView:(BOOL)topView;
@end

/* (NSWebKitSupport.m) told to every view of a window that gains or loses the keys */
@interface NSView (FinchWebKit)
- (void)_windowChangedKeyState;
@end

#endif
