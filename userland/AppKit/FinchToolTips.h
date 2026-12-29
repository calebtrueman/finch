/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Tool tips (FinchToolTips.m). */
#import <AppKit/AppKit.h>

/* One tip of a view: a tracking area whose owner is the manager. */
@interface NSToolTip : NSObject {
@public
    NSView *_view;       /* not retained: the view holds the tip */
    id _owner;           /* not retained, as Apple's, unless it is a string */
    void *_data;
    NSTrackingArea *_area;
    NSRect _rect;
    BOOL _string;        /* the owner is a string */
    BOOL _whole, _part;  /* the view's own toolTip; one of the parts its control has made */
}
@end

@interface NSToolTipManager : NSObject
+ (NSToolTipManager *)sharedToolTipManager;
- (NSToolTipTag)_finchAddRect:(NSRect)rect owner:(id)owner data:(void *)data whole:(BOOL)whole part:(BOOL)part view:(NSView *)view;
/* The view is told no more of this tip, or of all it has. */
- (void)_finchRemove:(NSToolTip *)tip;
/* The view's geometry has changed: its own tip covers it, and its parts are asked for anew. */
- (void)_finchRecompute:(NSView *)view;
/* Text with a tip under the pointer (nil: none any more); the same key is the same tip. */
- (void)_finchPointerOver:(NSString *)string key:(id)key inView:(NSView *)view;
/* The view has left its window. */
- (void)_finchViewGone:(NSView *)view;
/* Whatever is shown goes, and what was to come doesn't. */
- (void)orderOutToolTips;
@end

@interface NSView (FinchToolTips)
- (NSMutableArray<NSToolTip *> *)_finchToolTips:(BOOL)make; /* NSView.m */
/* A control's parts with tips of their own: [rect, string] each. */
- (NSArray<NSArray *> *)_finchToolTipParts;
@end
