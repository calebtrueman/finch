/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * NSScrollerImp and NSScrollerImpPair: a scroll bar's geometry, state and drawing without a view, and
 * the two of a scrolled area. WebKit draws its pages' scroll bars with them. The measures are Apple's
 * (scrollerimp-test); the look is NSScroller's.
 *
 * Overlay scrollers are out of sight until the content moves. The pair then asks each one's delegate to
 * animate its knob in, and out again a moment after the last movement; a pointer over the scroller brings
 * the track and widens the knob.
 */
#import "AppKit_Finch.h"
#import "FinchTheme.h"

typedef NS_ENUM(NSUInteger, OverlayState) { OverlayHidden, OverlayThumbShown, OverlayAllShown, OverlayPulse };

@class NSScrollerImp, NSScrollerImpPair;

@protocol NSScrollerImpDelegate <NSObject>
- (void)scrollerImp:(NSScrollerImp *)imp animateKnobAlphaTo:(CGFloat)alpha duration:(NSTimeInterval)duration;
- (void)scrollerImp:(NSScrollerImp *)imp animateTrackAlphaTo:(CGFloat)alpha duration:(NSTimeInterval)duration;
- (void)scrollerImp:(NSScrollerImp *)imp overlayScrollerStateChangedTo:(NSUInteger)state;
@optional
- (void)scrollerImp:(NSScrollerImp *)imp animateUIStateTransitionWithDuration:(NSTimeInterval)duration;
- (void)scrollerImp:(NSScrollerImp *)imp animateExpansionTransitionWithDuration:(NSTimeInterval)duration;
- (NSAppearance *)effectiveAppearanceForScrollerImp:(NSScrollerImp *)imp;
@end

@protocol NSScrollerImpPairDelegate <NSObject>
@optional
- (NSPoint)mouseLocationInContentAreaForScrollerImpPair:(NSScrollerImpPair *)pair;
- (NSPoint)scrollerImpPair:(NSScrollerImpPair *)pair convertContentPoint:(NSPoint)point toScrollerImp:(NSScrollerImp *)imp;
- (void)scrollerImpPair:(NSScrollerImpPair *)pair updateScrollerStyleForNewRecommendedScrollerStyle:(NSScrollerStyle)style;
@end

@interface NSScrollerImp : NSObject
@property (retain) CALayer *layer;
@property NSScrollerKnobStyle knobStyle;
@property (getter=isHorizontal) BOOL horizontal;
@property NSSize boundsSize;
@property (getter=isEnabled) BOOL enabled;
@property double doubleValue;
@property double presentationValue;
@property (getter=shouldUsePresentationValue) BOOL usePresentationValue;
@property CGFloat knobProportion;
@property CGFloat uiStateTransitionProgress;
@property CGFloat expansionTransitionProgress;
@property CGFloat trackAlpha;
@property CGFloat knobAlpha;
@property (getter=isExpanded) BOOL expanded;
@property (getter=isTracking) BOOL tracking;
@property (assign) id<NSScrollerImpDelegate> delegate;
@property NSUserInterfaceLayoutDirection userInterfaceLayoutDirection;
@property (copy) NSColor *trackColor;
@property (copy) NSColor *knobColor;
@property (readonly) NSControlSize controlSize;
@property (readonly) NSScrollerStyle style;
- (NSRect)rectForPart:(NSScrollerPart)part;
@end

@implementation NSScrollerImp {
    BOOL _overlay, _small, _inside;
}

+ (CGFloat)scrollerWidthForControlSize:(NSControlSize)controlSize scrollerStyle:(NSScrollerStyle)style
{
    if (controlSize == NSControlSizeSmall || controlSize == NSControlSizeMini)
        return style == NSScrollerStyleOverlay ? 15 : 13;
    return 17;
}

+ (NSScrollerImp *)scrollerImpWithStyle:(NSScrollerStyle)style controlSize:(NSControlSize)controlSize horizontal:(BOOL)horizontal
                   replacingScrollerImp:(NSScrollerImp *)previous
{
    NSScrollerImp *imp = [[[self alloc] init] autorelease];
    imp->_overlay = style == NSScrollerStyleOverlay;
    imp->_small = controlSize == NSControlSizeSmall || controlSize == NSControlSizeMini;
    imp->_horizontal = horizontal;
    imp->_trackAlpha = imp->_knobAlpha = imp->_uiStateTransitionProgress = imp->_overlay ? 0 : 1;
    imp->_expansionTransitionProgress = imp->_overlay ? 1 : 0;
    if (previous) {
        /* (what the one it stands in for showed) */
        imp->_knobStyle = previous->_knobStyle;
        imp->_boundsSize = previous->_boundsSize;
        imp->_enabled = previous->_enabled;
        imp->_doubleValue = previous->_doubleValue;
        imp->_presentationValue = previous->_presentationValue;
        imp->_usePresentationValue = previous->_usePresentationValue;
        imp->_knobProportion = previous->_knobProportion;
        imp->_userInterfaceLayoutDirection = previous->_userInterfaceLayoutDirection;
        imp->_delegate = previous->_delegate;
        imp.layer = previous->_layer;
        imp.trackColor = previous->_trackColor;
        imp.knobColor = previous->_knobColor;
    }
    return imp;
}

- (void)dealloc
{
    [_layer release];
    [_trackColor release];
    [_knobColor release];
    [super dealloc];
}

- (NSControlSize)controlSize { return _small ? NSControlSizeSmall : NSControlSizeRegular; }
- (NSScrollerStyle)style { return _overlay ? NSScrollerStyleOverlay : NSScrollerStyleLegacy; }
- (void)setNeedsDisplay:(BOOL)flag { if (flag) [_layer setNeedsDisplay]; }

/* MARK: Measures */

- (CGFloat)trackWidth
{
    if (_overlay && !_expanded)
        return _small ? 4 : 6;
    return _overlay ? (_small ? 9 : 11) : _small ? 7 : 11;
}
- (CGFloat)trackSideInset { return 3; }
- (CGFloat)trackEndInset { return 3; }
- (CGFloat)trackBoxWidth { return self.trackWidth + self.trackSideInset; }
- (CGFloat)knobEndInset { return 0; }
- (CGFloat)knobMinLength { return _overlay ? 26 : _small ? 16 : 20; }
- (CGFloat)knobOverlapEndInset { return 0; }
- (CGFloat)trackOverlapEndInset { return 0; }

/* The track lies along the far side of the bounds. Parts are its slot, the knob in it and what's before and after. */
- (NSRect)rectForPart:(NSScrollerPart)part
{
    CGFloat length = (_horizontal ? _boundsSize.width : _boundsSize.height) - 2 * self.trackEndInset;
    CGFloat across = (_horizontal ? _boundsSize.height : _boundsSize.width) - self.trackBoxWidth;
    CGFloat knob = MIN(length, MAX(self.knobMinLength, length * _knobProportion));
    double value = _usePresentationValue ? _presentationValue : _doubleValue;
    CGFloat before = (length - knob) * MAX(0, MIN(1, value)), start, size;
    if (length <= 0)
        return NSZeroRect;
    switch (part) {
    case NSScrollerKnobSlot: start = 0, size = length; break;
    case NSScrollerDecrementPage: start = 0, size = before; break;
    case NSScrollerKnob: start = before, size = knob; break;
    case NSScrollerIncrementPage: start = before + knob, size = length - before - knob; break;
    default: return NSZeroRect;
    }
    start += self.trackEndInset;
    return _horizontal ? NSMakeRect(start, across, size, self.trackWidth) : NSMakeRect(across, start, self.trackWidth, size);
}

/* MARK: Drawing */

- (void)drawKnobSlotInRect:(NSRect)rect highlight:(BOOL)flag { [self drawKnobSlotInRect:rect highlight:flag alpha:_trackAlpha]; }

- (void)drawKnobSlotInRect:(NSRect)rect highlight:(BOOL)flag alpha:(CGFloat)alpha
{
    if (alpha <= 0)
        return;
    BOOL light = _knobStyle == NSScrollerKnobStyleLight;
    NSColor *fill = _trackColor ?: [NSColor colorWithWhite:light ? 0.15 : 0.98 alpha:_overlay ? 0.8 : 1];
    [[fill colorWithAlphaComponent:fill.alphaComponent * alpha] setFill];
    NSRectFillUsingOperation(rect, NSCompositingOperationSourceOver);
    if (_trackColor)
        return;
    /* a hairline towards the content */
    [[NSColor colorWithWhite:light ? 1 : 0 alpha:0.1 * alpha] setFill];
    NSRectFillUsingOperation(_horizontal ? NSMakeRect(NSMinX(rect), NSMinY(rect), NSWidth(rect), 1)
                                         : NSMakeRect(NSMinX(rect), NSMinY(rect), 1, NSHeight(rect)),
                             NSCompositingOperationSourceOver);
}

- (void)drawKnob
{
    if (!_enabled || _knobProportion >= 1 || _knobAlpha <= 0)
        return;
    NSRect knob = [self rectForPart:NSScrollerKnob];
    if (!_overlay)
        knob = _horizontal ? NSInsetRect(knob, 0, 2) : NSInsetRect(knob, 2, 0);
    if (NSIsEmptyRect(knob))
        return;
    NSColor *fill = _knobColor;
    if (!fill && !FinchThemeIsClassic() && _knobStyle != NSScrollerKnobStyleLight)
        fill = [[NSColor secondaryLabelColor] colorWithAlphaComponent:_tracking || _inside ? 0.85 : 0.6];
    if (!fill)
        fill = _knobStyle == NSScrollerKnobStyleLight ? [NSColor colorWithWhite:1 alpha:0.5]
                                                      : [NSColor colorWithWhite:0 alpha:_tracking || _inside ? 0.5 : 0.35];
    [[fill colorWithAlphaComponent:fill.alphaComponent * _knobAlpha] setFill];
    CGFloat r = MIN(NSWidth(knob), NSHeight(knob)) / 2;
    if (!FinchThemeIsClassic())
        r = MIN(r, 1.5);
    [[NSBezierPath bezierPathWithRoundedRect:knob xRadius:r yRadius:r] fill];
}

/* MARK: The pointer */

- (void)_finchPointerInside:(BOOL)inside
{
    if (_inside == inside)
        return;
    _inside = inside;
    if (!_overlay) {
        if ([_delegate respondsToSelector:@selector(scrollerImp:animateUIStateTransitionWithDuration:)])
            [_delegate scrollerImp:self animateUIStateTransitionWithDuration:0.25];
        return;
    }
    if (inside && _knobAlpha <= 0)
        return; /* (nothing shown: nothing is under the pointer) */
    if (inside && !_expanded) {
        self.expanded = YES;
        if ([_delegate respondsToSelector:@selector(scrollerImp:animateExpansionTransitionWithDuration:)])
            [_delegate scrollerImp:self animateExpansionTransitionWithDuration:0.15];
    }
    [_delegate scrollerImp:self animateTrackAlphaTo:inside ? 1 : 0 duration:0.15];
}

- (void)mouseEnteredScroller { [self _finchPointerInside:YES]; }
- (void)mouseExitedScroller { [self _finchPointerInside:NO]; }

@end

/* MARK: - The pair */

@interface NSScrollerImpPair : NSObject
@property (assign) id<NSScrollerImpPairDelegate> delegate;
@property (assign) NSScrollView *scrollView;
@property (retain, nonatomic) NSScrollerImp *verticalScrollerImp, *horizontalScrollerImp;
@property (getter=isFlipped) BOOL flipped;
@property (nonatomic) NSScrollerStyle scrollerStyle;
@property (nonatomic) NSScrollerKnobStyle scrollerKnobStyle;
@property (copy, nonatomic) NSColor *scrollerKnobColor, *scrollerTrackColor;
@property (readonly) BOOL overlayScrollersShown;
@property (readonly, getter=isInScrollGesture) BOOL inScrollGesture;
@end

@implementation NSScrollerImpPair {
    BOOL _shown, _locked, _inGesture;
    NSTimer *_fade;
}

static NSHashTable *all_pairs;

+ (NSInteger)scrollerLayoutDirection { return 0; }
+ (void)setSuppressScrollerFlash:(BOOL)suppress forDescendantsOfView:(NSView *)view {}
+ (void)setSuppressScrollerFlash:(BOOL)suppress forDecendantsOfView:(NSView *)view {}

/* A change of the recommended style (a mouse plugged in, the preference changed) goes
   to every pair's delegate. */
+ (void)_updateAllScrollerImpPairsForNewRecommendedScrollerStyle:(NSScrollerStyle)style
{
    for (NSScrollerImpPair *p in [all_pairs allObjects]) {
        if ([p.delegate respondsToSelector:@selector(scrollerImpPair:updateScrollerStyleForNewRecommendedScrollerStyle:)])
            [p.delegate scrollerImpPair:p updateScrollerStyleForNewRecommendedScrollerStyle:style];
        else
            [p setScrollerStyle:style];
    }
}

- (instancetype)init
{
    if ((self = [super init])) {
        @synchronized([NSScrollerImpPair class]) {
            if (!all_pairs)
                all_pairs = [[NSHashTable weakObjectsHashTable] retain];
            [all_pairs addObject:self];
        }
        _scrollerStyle = [NSScroller preferredScrollerStyle];
    }
    return self;
}

- (void)dealloc
{
    @synchronized([NSScrollerImpPair class]) {
        [all_pairs removeObject:self];
    }
    [_fade invalidate];
    [_fade release];
    [_verticalScrollerImp release];
    [_horizontalScrollerImp release];
    [_scrollerKnobColor release];
    [_scrollerTrackColor release];
    [super dealloc];
}

/* What the pair says goes for a scroller given to it, too. */
- (void)_finchAdopt:(NSScrollerImp *)imp
{
    if (_scrollerKnobStyle)
        imp.knobStyle = _scrollerKnobStyle;
    if (_scrollerKnobColor)
        imp.knobColor = _scrollerKnobColor;
    if (_scrollerTrackColor)
        imp.trackColor = _scrollerTrackColor;
    if (_shown && imp.style == NSScrollerStyleOverlay)
        imp.knobAlpha = 1;
}

- (void)setVerticalScrollerImp:(NSScrollerImp *)imp
{
    [_verticalScrollerImp autorelease];
    _verticalScrollerImp = [imp retain];
    [self _finchAdopt:imp];
}

- (void)setHorizontalScrollerImp:(NSScrollerImp *)imp
{
    [_horizontalScrollerImp autorelease];
    _horizontalScrollerImp = [imp retain];
    [self _finchAdopt:imp];
}

- (void)setScrollerKnobStyle:(NSScrollerKnobStyle)style
{
    _scrollerKnobStyle = style;
    _verticalScrollerImp.knobStyle = _horizontalScrollerImp.knobStyle = style;
}

- (void)setScrollerKnobColor:(NSColor *)color
{
    [_scrollerKnobColor autorelease];
    _scrollerKnobColor = [color copy];
    _verticalScrollerImp.knobColor = _horizontalScrollerImp.knobColor = color;
}

- (void)setScrollerTrackColor:(NSColor *)color
{
    [_scrollerTrackColor autorelease];
    _scrollerTrackColor = [color copy];
    _verticalScrollerImp.trackColor = _horizontalScrollerImp.trackColor = color;
}

/* MARK: Overlay scrollers come and go */

- (void)_finchShow:(BOOL)shown state:(OverlayState)state duration:(NSTimeInterval)duration
{
    if (_shown == shown)
        return;
    _shown = shown;
    for (int i = 0; i < 2; i++) {
        NSScrollerImp *imp = i ? _horizontalScrollerImp : _verticalScrollerImp;
        id<NSScrollerImpDelegate> d = imp.delegate;
        if (!d || imp.style != NSScrollerStyleOverlay)
            continue;
        [d scrollerImp:imp animateKnobAlphaTo:shown ? 1 : 0 duration:duration];
        if (!shown) {
            [d scrollerImp:imp animateTrackAlphaTo:0 duration:duration];
            imp.expanded = NO;
        }
        [d scrollerImp:imp overlayScrollerStateChangedTo:state];
    }
}

- (void)_finchFade:(NSTimer *)timer
{
    [_fade autorelease];
    _fade = nil;
    if (_locked || _inGesture)
        return;
    if (_verticalScrollerImp.tracking || _horizontalScrollerImp.tracking) {
        [self _finchFadeLater];
        return;
    }
    [self _finchShow:NO state:OverlayHidden duration:0.25];
}

- (void)_finchFadeLater
{
    [_fade invalidate];
    [_fade release];
    _fade = nil;
    if (_locked || _inGesture)
        return;
    /* (the timer must not keep the pair) */
    __block NSScrollerImpPair *pair = self;
    _fade = [[NSTimer timerWithTimeInterval:0.5 repeats:NO block:^(NSTimer *t) { [pair _finchFade:t]; }] retain];
    [[NSRunLoop mainRunLoop] addTimer:_fade forMode:NSRunLoopCommonModes];
}

- (void)flashScrollers
{
    if (_scrollerStyle != NSScrollerStyleOverlay || _locked)
        return;
    [self _finchShow:YES state:OverlayThumbShown duration:0];
    [self _finchFadeLater];
}

- (void)hideOverlayScrollers
{
    [_fade invalidate];
    [_fade release];
    _fade = nil;
    if (!_locked)
        [self _finchShow:NO state:OverlayHidden duration:0.25];
}

- (void)lockOverlayScrollerState:(NSUInteger)state
{
    [self _finchShow:state != OverlayHidden state:state duration:0];
    _locked = YES;
}

- (void)unlockOverlayScrollerState
{
    if (!_locked)
        return;
    _locked = NO;
    if (_shown)
        [self _finchFadeLater];
}

- (BOOL)overlayScrollerStateIsLocked { return _locked; }
- (BOOL)overlayScrollersShown { return _shown && _scrollerStyle == NSScrollerStyleOverlay; }
- (BOOL)isInScrollGesture { return _inGesture; }

- (void)beginScrollGesture
{
    _inGesture = YES;
    [_fade invalidate];
}

- (void)endScrollGesture
{
    _inGesture = NO;
    if (_shown)
        [self _finchFadeLater];
}

- (void)cancelScrollGesture { [self endScrollGesture]; }
- (void)contentAreaScrolled { [self flashScrollers]; }

- (void)contentAreaScrolledInDirection:(NSPoint)direction
{
    if (direction.x != 0 || direction.y != 0)
        [self flashScrollers];
}

- (void)contentAreaWillDraw {}
- (void)contentAreaDidResize {}
- (void)contentAreaDidHide {}
- (void)contentAreaDidUnhide {}
- (void)mouseEnteredContentArea {}
- (void)mouseExitedContentArea {}

/* A pointer moving over a shown scroller keeps it. */
- (void)mouseMovedInContentArea
{
    if (!_shown || _locked ||
        ![_delegate respondsToSelector:@selector(mouseLocationInContentAreaForScrollerImpPair:)] ||
        ![_delegate respondsToSelector:@selector(scrollerImpPair:convertContentPoint:toScrollerImp:)])
        return;
    NSPoint p = [_delegate mouseLocationInContentAreaForScrollerImpPair:self];
    for (int i = 0; i < 2; i++) {
        NSScrollerImp *imp = i ? _horizontalScrollerImp : _verticalScrollerImp;
        NSPoint q = imp ? [_delegate scrollerImpPair:self convertContentPoint:p toScrollerImp:imp] : NSZeroPoint;
        if (imp && NSPointInRect(q, NSMakeRect(0, 0, imp.boundsSize.width, imp.boundsSize.height)))
            [self _finchFadeLater];
    }
}

- (void)startLiveResize {}
- (void)endLiveResize {}
- (void)windowOrderedIn {}
- (void)windowOrderedOut { [self hideOverlayScrollers]; }
- (void)movedToNewWindow {}
- (void)removedFromSuperview {}
- (void)updateTrackingAreas {}
- (void)endTrackingInScrollerImp:(id)imp { if (_shown) [self _finchFadeLater]; }

@end
