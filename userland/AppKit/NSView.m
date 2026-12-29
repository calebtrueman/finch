/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * NSView: a rectangle of a window that draws and handles events, in a tree.
 *
 * Geometry is a transform from each view's bounds to its superview's
 * coordinates (frame origin, bounds origin and scale, and a flip when the
 * two disagree on isFlipped); converting to or from the window composes them
 * up to the root. Autoresizing, hit testing and alignment to the backing
 * pixels are as measured on macOS 26.4. Drawing is the window's: it walks the
 * tree, clipping each view to its bounds and the area being redrawn, and
 * calls -drawRect: with an NSGraphicsContext whose CTM is the view's.
 */
#import "AppKit_Finch.h"
#import <QuartzCore/QuartzCore.h>
#import "NSView_Finch.h"
#import "FinchPointer.h"
#import "FinchToolTips.h"
#import <objc/runtime.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>

NSNotificationName NSViewFrameDidChangeNotification = @"NSViewFrameDidChangeNotification";
NSNotificationName NSViewFocusDidChangeNotification = @"NSViewFocusDidChangeNotification";
NSNotificationName NSViewBoundsDidChangeNotification = @"NSViewBoundsDidChangeNotification";
NSNotificationName NSViewGlobalFrameDidChangeNotification = @"NSViewGlobalFrameDidChangeNotification";
NSNotificationName NSViewDidUpdateTrackingAreasNotification = @"NSViewDidUpdateTrackingAreasNotification";

void FinchViewInstallLayerHook(void);
/* The view a hosted layer belongs to (an associated object on the layer, not retained). */
static char layer_owner_key;

/* Whether a view has been in its window for a turn of the main run loop. (Until then Apple's
   has no layer, and its animator changes the view itself step by step.) */
static unsigned turns;

static void
count_turn(CFRunLoopObserverRef o, CFRunLoopActivity a, void *info)
{
    (void)o, (void)a, (void)info;
    turns++;
}

@interface NSObject (FinchViewFlipped)
- (void)_finchSetViewFlipped:(BOOL)flag;
@end
void FinchViewFlipLayer(NSView *view, CALayer *layer);

@implementation NSView {
    NSRect _frame, _bounds;
    NSView *_superview;  /* not retained */
    NSMutableArray<NSView *> *_subviews;
    NSWindow *_window;   /* not retained */
    NSAutoresizingMaskOptions _autoresizingMask;
    NSInteger _tag;
    NSRect _dirty;       /* in bounds coordinates; empty when clean */
    CGFloat _frameRotation, _boundsRotation;
    CGAffineTransform *_frameTransform;  /* setFrameTransform:'s, about the frame's origin; NULL: none */
    NSString *_toolTip;
    NSMutableArray<NSToolTip *> *_toolTips;
    __weak NSView *_nextKeyView, *_previousKeyView;
    NSMutableArray *_trackingAreas;
    NSMutableArray<FinchCursorRect *> *_cursorRects;
    NSString *_identifier;
    NSRect _arExact, _arAligned;  /* the last autoresized frame before and after pixel alignment */
    NSAppearance *_appearance;
    CALayer *_layer;
    id _finchLayout;  /* Auto Layout's state (NSViewLayout.m) */
    struct {
        unsigned hidden : 1;
        unsigned autoresizesSubviews : 1;
        unsigned postsFrame : 1;
        unsigned postsBounds : 1;
        unsigned boundsScaled : 1;
        unsigned wantsLayer : 1;
        unsigned translatesMask : 1;
        unsigned needsLayout : 1;
        unsigned needsUpdateConstraints : 1;
        unsigned drawing : 1;
        unsigned flipped : 1;         /* -setFlipped: (private, as Apple's): what -isFlipped returns */
        unsigned noClipping : 1;      /* clipsToBounds NO */
        unsigned ignoreHitTest : 1;   /* private, as Apple's: hit testing passes through the view itself */
        unsigned alphaSet : 1;
        unsigned layerBacked : 1;     /* the layer was made for the view, or given after it wanted one */
        unsigned bestResolutionGL : 1;  /* (NSOpenGL's view options: kept for when there's OpenGL) */
        unsigned extendedRangeGL : 1;
        unsigned trackingMoved : 1;   /* its tracking areas and cursor rects are to be made again, and its subviews' */
        unsigned trackingBelow : 1;   /* those of a view somewhere below it are */
    } _f;
    CGFloat _alpha;
    unsigned _windowTurn;         /* the run loop's turn when it came into its window */
    NSView *_mask;
    NSViewLayerContentsPlacement _layerContentsPlacement;
}

#pragma mark - Creating

- (instancetype)init
{
    return [self initWithFrame:NSZeroRect];
}

/* How far beyond its bounds a view that doesn't clip is taken to draw, when what to draw again is worked out: glyphs
 * taller than their line, focus rings, small shadows. */
#define DRAWS_BEYOND 8

/* Views in programs built with the macOS 14 SDK or later draw beyond their bounds unless told not to. */
static BOOL
views_clip(void)
{
    static BOOL clip;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const struct mach_header_64 *program = NULL;
        for (uint32_t i = 0; i < _dyld_image_count() && !program; i++)
            if (_dyld_get_image_header(i)->filetype == MH_EXECUTE)
                program = (const struct mach_header_64 *)_dyld_get_image_header(i);
        const struct load_command *command = (const struct load_command *)(program + 1);
        for (uint32_t i = 0; program && i < program->ncmds; i++) {
            if (command->cmd == LC_BUILD_VERSION)
                clip = ((const struct build_version_command *)command)->sdk < 14 << 16;
            else if (command->cmd == LC_VERSION_MIN_MACOSX)
                clip = YES;
            command = (const struct load_command *)((const char *)command + command->cmdsize);
        }
    });
    return clip;
}

- (instancetype)initWithFrame:(NSRect)frame
{
    self = [super init];
    if (self) {
        _frame = frame;
        _bounds = NSMakeRect(0, 0, frame.size.width, frame.size.height);
        _tag = -1;
        _f.autoresizesSubviews = YES;
        _f.postsFrame = YES;
        _f.postsBounds = YES;
        _f.translatesMask = YES;
        _f.needsLayout = YES;
        _f.needsUpdateConstraints = YES;
        _f.noClipping = !views_clip();
    }
    return self;
}

- (void)dealloc
{
    free(_frameTransform);
    FinchLayoutViewDealloc(self);
    [_finchLayout release];
    for (NSView *v in _subviews) {
        [v _finchSetSuperview:nil];
        [v setNextResponder:nil];
    }
    [_subviews release];
    if ([_toolTips count])
        [self removeAllToolTips];
    [_toolTip release];
    [_toolTips release];
    [_trackingAreas release];
    [_cursorRects release];
    [_identifier release];
    [_appearance release];
    [_mask release];
    if (_layer)
        [self _finchTakeLayer:nil]; /* (not setLayer:, whose override may need what's gone already) */
    [super dealloc];
}

- (NSString *)description
{
    return [NSString stringWithFormat:@"<%@: %p>", [self class], self];
}

#pragma mark - The tree

- (NSView *)superview { return _superview; }
- (NSWindow *)window { return _window; }
/* (the list itself, for WebKit, which puts it aside while its page view draws) */
- (NSMutableArray *)_subviewsIvar { return _subviews; }
- (void)_setSubviewsIvar:(NSMutableArray *)list { _subviews = list; }

- (NSArray<NSView *> *)subviews { return _subviews ? [[_subviews copy] autorelease] : @[]; }

- (void)_finchSetSuperview:(NSView *)superview
{
    _superview = superview;
}

- (id)_finchLayoutState { return _finchLayout; }
- (void)_finchSetLayoutState:(id)state { [_finchLayout autorelease]; _finchLayout = [state retain]; }

/* Tell a subtree it is moving to another window (or none). */
static void
will_move_to_window(NSView *view, NSWindow *window)
{
    [view viewWillMoveToWindow:window];
    for (NSView *v in view->_subviews)
        will_move_to_window(v, window);
}

static void
did_move_to_window(NSView *view, NSWindow *window)
{
    view->_window = window;
    if (!window)
        [[NSToolTipManager sharedToolTipManager] _finchViewGone:view];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CFRunLoopObserverRef o = CFRunLoopObserverCreate(NULL, kCFRunLoopBeforeWaiting, true, 0, count_turn, NULL);
        CFRunLoopAddObserver(CFRunLoopGetMain(), o, kCFRunLoopCommonModes);
        CFRelease(o);
    });
    view->_windowTurn = turns;
    for (NSView *v in view->_subviews)
        did_move_to_window(v, window);
    [view viewDidMoveToWindow];
}

static void
discard_cursor_rects(NSView *view, BOOL say)
{
    if (say)
        [view discardCursorRects];
    [view->_cursorRects removeAllObjects];
    for (NSView *v in view->_subviews)
        discard_cursor_rects(v, say);
}

BOOL
FinchViewIsSetUp(NSView *view)
{
    return [view window] && view->_windowTurn != turns;
}

/* Gives a view in a layer-backed tree the layer of its own that it has on macOS; NO outside one. */
BOOL
FinchViewNeedsLayer(NSView *view)
{
    if ([view layer])
        return YES;
    for (NSView *v = [view superview]; v; v = [v superview])
        if ([v wantsLayer]) {
            [view setWantsLayer:YES];
            return [view layer] != nil;
        }
    return NO;
}

- (void)_finchSetWindow:(NSWindow *)window
{
    if (_window == window)
        return;
    will_move_to_window(self, window);
    did_move_to_window(self, window);
    if (window)
        [self setNeedsDisplay:YES];
}

- (void)addSubview:(NSView *)view
{
    [self addSubview:view positioned:NSWindowAbove relativeTo:nil];
}

- (void)addSubview:(NSView *)view positioned:(NSWindowOrderingMode)place relativeTo:(NSView *)other
{
    if (!view)
        return;
    [view retain];
    /* As Apple's: the view hears it will move, its old superview lets it go, this one adds it, then it hears it moved. */
    [view viewWillMoveToSuperview:self];
    if (view->_window != _window)
        will_move_to_window(view, _window);
    NSView *old = view->_superview;
    if (old) {
        [old willRemoveSubview:view];
        [old->_subviews removeObjectIdenticalTo:view];
    }
    if (!_subviews)
        _subviews = [[NSMutableArray alloc] init];
    NSUInteger i = other ? [_subviews indexOfObjectIdenticalTo:other] : NSNotFound;
    if (i == NSNotFound)
        i = place == NSWindowBelow ? 0 : [_subviews count];
    else if (place != NSWindowBelow)
        i++;
    [_subviews insertObject:view atIndex:i];
    view->_superview = self;
    /* a view controller goes between its view and the superview, as on macOS */
    NSViewController *vc = FinchViewControllerOf(view);
    if (vc) {
        [vc setNextResponder:self];
        [view setNextResponder:vc];
    } else {
        [view setNextResponder:self];
    }
    [self didAddSubview:view];
    if (view->_window != _window)
        did_move_to_window(view, _window);
    [_window _finchTrackingChanged:YES];
    FinchLayoutViewDidMoveToSuperview(view);
    [view viewDidMoveToSuperview];
    FinchViewGeometryInWindowDidChange(view);
    [view setNeedsDisplay:YES];
    [view release];
}

- (void)removeFromSuperview
{
    if (_superview)
        [_superview setNeedsDisplayInRect:_frame];
    [self removeFromSuperviewWithoutNeedingDisplay];
}

- (void)removeFromSuperviewWithoutNeedingDisplay
{
    NSView *superview = _superview;
    if (!superview)
        return;
    if ([_window firstResponder] == self || ([[_window firstResponder] isKindOfClass:[NSView class]] &&
                                             [(NSView *)[_window firstResponder] isDescendantOf:self]))
        [_window _finchResetFirstResponder];
    [self retain];
    FinchLayoutViewWillLeaveSuperview(self, superview);
    [self viewWillMoveToSuperview:nil];
    if (_window)
        will_move_to_window(self, nil);
    [superview willRemoveSubview:self];
    [superview->_subviews removeObjectIdenticalTo:self];
    _superview = nil;
    [self setNextResponder:nil];
    if (_window) {
        /* (as on macOS, the views hear it at once if their window is on the screen) */
        discard_cursor_rects(self, [_window isVisible]);
        [_window _finchTrackingChanged:NO];
        did_move_to_window(self, nil);
    }
    [self viewDidMoveToSuperview];
    FinchViewGeometryInWindowDidChange(self);
    [self autorelease];
}

- (void)replaceSubview:(NSView *)oldView with:(NSView *)newView
{
    if ([_subviews indexOfObjectIdenticalTo:oldView] == NSNotFound)
        return;
    [[oldView retain] autorelease];
    [self addSubview:newView positioned:NSWindowAbove relativeTo:oldView];
    [oldView removeFromSuperview];
}

- (void)setSubviews:(NSArray<NSView *> *)subviews
{
    for (NSView *v in [self subviews])
        if ([subviews indexOfObjectIdenticalTo:v] == NSNotFound)
            [v removeFromSuperview];
    /* Views already here keep their place in the new order without hearing about it; new ones are added. */
    NSMutableArray *kept = [NSMutableArray array];
    for (NSView *v in subviews)
        if (v->_superview == self)
            [kept addObject:v];
    [_subviews setArray:kept];
    for (NSUInteger i = 0; i < [subviews count]; i++) {
        NSView *v = subviews[i];
        if (v->_superview != self)
            [self addSubview:v positioned:NSWindowAbove relativeTo:i ? subviews[i - 1] : nil];
    }
}

- (void)sortSubviewsUsingFunction:(NSComparisonResult (*NS_NOESCAPE)(__kindof NSView *, __kindof NSView *, void *))compare
                          context:(void *)context
{
    [_subviews sortUsingComparator:^NSComparisonResult(id a, id b) {
        return compare(a, b, context);
    }];
    [self setNeedsDisplay:YES];
}

- (BOOL)isDescendantOf:(NSView *)view
{
    for (NSView *v = self; v; v = v->_superview)
        if (v == view)
            return YES;
    return NO;
}

- (NSView *)ancestorSharedWithView:(NSView *)view
{
    for (NSView *v = self; v; v = v->_superview)
        if ([view isDescendantOf:v])
            return v;
    return nil;
}

- (NSView *)opaqueAncestor
{
    for (NSView *v = self; v; v = v->_superview)
        if ([v isOpaque])
            return v;
    return nil;
}

- (__kindof NSView *)viewWithTag:(NSInteger)tag
{
    if ([self tag] == tag)
        return self;
    for (NSView *v in _subviews) {
        NSView *found = [v viewWithTag:tag];
        if (found)
            return found;
    }
    return nil;
}

- (NSScrollView *)enclosingScrollView
{
    Class scroll = NSClassFromString(@"NSScrollView");
    for (NSView *v = _superview; v; v = v->_superview)
        if (scroll && [v isKindOfClass:scroll])
            return (NSScrollView *)v;
    return nil;
}

- (void)viewWillMoveToSuperview:(NSView *)newSuperview {}
- (void)viewDidMoveToSuperview {}
- (void)viewWillMoveToWindow:(NSWindow *)newWindow {}
- (void)viewDidMoveToWindow {}
- (void)didAddSubview:(NSView *)subview {}
- (void)willRemoveSubview:(NSView *)subview {}
- (void)viewDidChangeBackingProperties {}
- (void)viewDidChangeEffectiveAppearance {}
- (void)viewWillStartLiveResize {}
- (void)viewDidEndLiveResize {}
- (BOOL)inLiveResize { return [_window inLiveResize]; }
- (BOOL)preservesContentDuringLiveResize { return NO; }

#pragma mark - Properties

- (NSInteger)tag { return _tag; }
- (void)setTag:(NSInteger)tag { _tag = tag; }
- (BOOL)isFlipped { return _f.flipped; }
- (void)setFlipped:(BOOL)flag { _f.flipped = flag; }
- (BOOL)ignoreHitTest { return _f.ignoreHitTest; }
- (void)setIgnoreHitTest:(BOOL)flag { _f.ignoreHitTest = flag; }
/* A mask view: what's drawn under its transparent parts isn't shown (draw_view). */
- (NSView *)maskView { return _mask; }
- (void)setMaskView:(NSView *)v
{
    [_mask autorelease];
    _mask = [v retain];
}
- (NSView *)mask { return _mask; }
- (void)setMask:(NSView *)v { [self setMaskView:v]; }
- (NSViewLayerContentsPlacement)layerContentsPlacement { return _layerContentsPlacement; }
- (void)setLayerContentsPlacement:(NSViewLayerContentsPlacement)p { _layerContentsPlacement = p; }
- (BOOL)isOpaque { return NO; }
- (BOOL)isHidden { return _f.hidden; }
- (NSAutoresizingMaskOptions)autoresizingMask { return _autoresizingMask; }
- (void)setAutoresizingMask:(NSAutoresizingMaskOptions)mask { _autoresizingMask = mask; }
- (BOOL)autoresizesSubviews { return _f.autoresizesSubviews; }
- (void)setAutoresizesSubviews:(BOOL)flag { _f.autoresizesSubviews = flag; }
- (BOOL)postsFrameChangedNotifications { return _f.postsFrame; }
- (void)setPostsFrameChangedNotifications:(BOOL)flag { _f.postsFrame = flag; }
- (BOOL)postsBoundsChangedNotifications { return _f.postsBounds; }
- (void)setPostsBoundsChangedNotifications:(BOOL)flag { _f.postsBounds = flag; }
- (NSString *)toolTip { return _toolTip; }
- (void)setToolTip:(NSString *)toolTip
{
    [_toolTip autorelease];
    _toolTip = [toolTip copy];
    NSToolTip *was = nil;
    for (NSToolTip *t in _toolTips)
        if (t->_whole)
            was = t;
    if (_toolTip && was) {
        [was->_owner release];
        was->_owner = [_toolTip copy];
    } else if (_toolTip) {
        [[NSToolTipManager sharedToolTipManager] _finchAddRect:_bounds owner:_toolTip data:NULL whole:YES part:NO view:self];
    } else if (was) {
        [[NSToolTipManager sharedToolTipManager] _finchRemove:was];
    }
}

- (NSMutableArray<NSToolTip *> *)_finchToolTips:(BOOL)make
{
    if (!_toolTips && make)
        _toolTips = [[NSMutableArray alloc] init];
    return _toolTips;
}

- (NSArray<NSArray *> *)_finchToolTipParts { return nil; }
- (NSUserInterfaceItemIdentifier)identifier { return _identifier; }
- (void)setIdentifier:(NSUserInterfaceItemIdentifier)identifier { [_identifier autorelease]; _identifier = [identifier copy]; }
/*
 * Layers. A view that wants a layer gets a backing layer (-makeBackingLayer) whose delegate
 * it is; a view given a layer hosts that one. Finch has no render server: when the view
 * tree draws, a view's layer is rendered (its contents, own drawing and sublayers) in the
 * view's bounds after the view draws itself and before its subviews, and layer changes
 * and the frames of their animations mark the view that shows them for display
 * (FinchCALayerDidChange).
 */
/* OpenGL surfaces (NSOpenGLView's and other GL views'): asked for, kept. */
- (BOOL)wantsBestResolutionOpenGLSurface { return _f.bestResolutionGL; }
- (void)setWantsBestResolutionOpenGLSurface:(BOOL)flag { _f.bestResolutionGL = flag; }
- (BOOL)wantsExtendedDynamicRangeOpenGLSurface { return _f.extendedRangeGL; }
- (void)setWantsExtendedDynamicRangeOpenGLSurface:(BOOL)flag { _f.extendedRangeGL = flag; }

/* As its layer's delegate: a view's own layer changes at once, but for what a group that allows
   implicit animation changes. */
- (id)actionForLayer:(CALayer *)layer forKey:(NSString *)key
{
    static NSSet *animated, *transitions;
    if (!animated) {
        animated = [[NSSet alloc] initWithObjects:@"bounds", @"position", @"zPosition", @"anchorPoint", @"transform", @"sublayerTransform", @"opacity",
                                                  @"backgroundColor", @"borderColor", @"borderWidth", @"cornerRadius", @"shadowColor", @"shadowOpacity",
                                                  @"shadowOffset", @"shadowRadius", @"contentsRect", nil];
        transitions = [[NSSet alloc] initWithObjects:@"hidden", @"onOrderIn", @"onOrderOut", nil];
    }
    if (![[NSAnimationContext currentContext] allowsImplicitAnimation] || [key isEqualToString:@"contents"])
        return [NSNull null];
    if ([transitions containsObject:key])
        return [CATransition animation];
    if (![animated containsObject:key])
        return nil;
    CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:key];
    [a setFromValue:[([layer presentationLayer] ?: layer) valueForKey:key]];
    [a setTimingFunction:[CATransaction animationTimingFunction]];
    return a;
}

- (BOOL)wantsLayer { return _f.wantsLayer; }
- (BOOL)_finchHasBackingLayer { return _layer && _f.layerBacked && [_layer delegate] == (id)self; }

- (void)setWantsLayer:(BOOL)flag
{
    _f.wantsLayer = flag;
    if (flag && !_layer) {
        CALayer *layer = [self makeBackingLayer];
        [layer setDelegate:(id)self];
        [self setLayer:layer];
    }
    _f.layerBacked = flag && _layer;
    [self setNeedsDisplay:YES];
}
- (CALayer *)layer { return _layer; }
- (void)setLayer:(CALayer *)layer
{
    if (layer != _layer)
        [self _finchTakeLayer:layer];
}

- (void)_finchTakeLayer:(CALayer *)layer
{
    FinchViewInstallLayerHook();
    if ([_layer delegate] == (id)self)
        [_layer setDelegate:nil];
    if (_layer && objc_getAssociatedObject(_layer, &layer_owner_key) == self) {
        objc_setAssociatedObject(_layer, &layer_owner_key, nil, OBJC_ASSOCIATION_ASSIGN);
        if ([_layer respondsToSelector:@selector(_finchSetViewFlipped:)])
            [(id)_layer _finchSetViewFlipped:NO];
    }
    [_layer release];
    _layer = [layer retain];
    /* a layer given to a view that already wants one backs it (it redraws with the view);
       given to one that doesn't, the view hosts it */
    _f.layerBacked = layer && _f.wantsLayer;
    if (layer) {
        _f.wantsLayer = YES;
        objc_setAssociatedObject(layer, &layer_owner_key, self, OBJC_ASSOCIATION_ASSIGN);
        FinchViewFlipLayer(self, layer);
    }
    [self setNeedsDisplay:YES];
}
/* The layer's geometry is flipped when the view is, as on macOS: pictures in it are the right way up. */
void
FinchViewFlipLayer(NSView *view, CALayer *layer)
{
    if ([layer respondsToSelector:@selector(_finchSetViewFlipped:)])
        [(id)layer _finchSetViewFlipped:[view isFlipped]];
}

/* As Apple's: a view updates its layer unless its class draws (overrides -drawRect:).
   (Apple's own controls update their layers; Finch's draw, so they answer NO.) */
- (BOOL)wantsUpdateLayer
{
    static IMP base;
    if (!base)
        base = [NSView instanceMethodForSelector:@selector(drawRect:)];
    return [[self class] instanceMethodForSelector:@selector(drawRect:)] == base;
}
- (CALayer *)makeBackingLayer { return [FINCH_CLASS(CALayer) layer]; }
- (NSViewLayerContentsRedrawPolicy)layerContentsRedrawPolicy { return NSViewLayerContentsRedrawDuringViewResize; }
- (void)setLayerContentsRedrawPolicy:(NSViewLayerContentsRedrawPolicy)policy {}
- (BOOL)canDrawConcurrently { return NO; }
- (void)setCanDrawConcurrently:(BOOL)flag {}
- (BOOL)canDrawSubviewsIntoLayer { return NO; }
- (void)setCanDrawSubviewsIntoLayer:(BOOL)flag {}
- (CGFloat)alphaValue { return _f.alphaSet ? _alpha : 1; }
- (void)setAlphaValue:(CGFloat)alpha
{
    _alpha = alpha;
    _f.alphaSet = YES;
    [self setNeedsDisplay:YES];
}
static char layout_direction_key;
- (NSUserInterfaceLayoutDirection)userInterfaceLayoutDirection
{
    NSNumber *v = objc_getAssociatedObject(self, &layout_direction_key);
    return v ? (NSUserInterfaceLayoutDirection)[v integerValue] : NSUserInterfaceLayoutDirectionLeftToRight;
}
- (void)setUserInterfaceLayoutDirection:(NSUserInterfaceLayoutDirection)direction
{
    objc_setAssociatedObject(self, &layout_direction_key, @(direction), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
/* Auto Layout is NSViewLayout.m's; the flags live here. */
- (BOOL)translatesAutoresizingMaskIntoConstraints { return _f.translatesMask; }
- (void)setTranslatesAutoresizingMaskIntoConstraints:(BOOL)flag
{
    if (_f.translatesMask == (unsigned)flag)
        return;
    _f.translatesMask = flag;
    FinchLayoutViewFrameDidChange(self);
}
- (BOOL)needsLayout { return _f.needsLayout; }
/* a view needing layout gets an update pass, as one needing display does */
- (void)setNeedsLayout:(BOOL)flag
{
    _f.needsLayout = flag;
    if (flag && _window)
        FinchApplicationNeedsDisplay();
}
- (BOOL)needsUpdateConstraints { return _f.needsUpdateConstraints; }
- (void)setNeedsUpdateConstraints:(BOOL)flag { _f.needsUpdateConstraints = flag; }
- (NSAppearance *)appearance { return _appearance; }
- (void)setAppearance:(NSAppearance *)appearance
{
    NSAppearanceName before = [[self effectiveAppearance] name];
    [_appearance autorelease];
    _appearance = [appearance retain];
    if (![[[self effectiveAppearance] name] isEqualToString:before])
        FinchViewAppearanceDidChange(self, YES);
}
/* As Apple's: a view whose effective appearance changes hears it (viewDidChangeEffectiveAppearance)
   and draws again, and so do its subviews, but for those with an appearance of their own. */
void
FinchViewAppearanceDidChange(NSView *view, BOOL top)
{
    if (!top && view->_appearance)
        return;
    [view viewDidChangeEffectiveAppearance];
    [view setNeedsDisplay:YES];
    for (NSView *sub in [[view->_subviews copy] autorelease])
        FinchViewAppearanceDidChange(sub, NO);
}

- (NSAppearance *)effectiveAppearance
{
    for (NSView *v = self; v; v = v->_superview)
        if (v->_appearance)
            return v->_appearance;
    if (_window)
        return [_window effectiveAppearance];
    return [NSApp effectiveAppearance];
}

- (void)setHidden:(BOOL)hidden
{
    if (_f.hidden == (unsigned)hidden)
        return;
    _f.hidden = hidden;
    FinchLayoutViewFrameDidChange(self);  /* stack views drop hidden views */
    if (hidden) {
        NSResponder *first = [_window firstResponder];
        if ([first isKindOfClass:[NSView class]] && [(NSView *)first isDescendantOf:self])
            [_window makeFirstResponder:nil];
        [self viewDidHide];
    } else {
        [self viewDidUnhide];
    }
    if (_superview)
        [_superview setNeedsDisplayInRect:_frame];
}

- (BOOL)isHiddenOrHasHiddenAncestor
{
    for (NSView *v = self; v; v = v->_superview)
        if (v->_f.hidden)
            return YES;
    return NO;
}

- (void)viewDidHide {}
- (void)viewDidUnhide {}

#pragma mark - Frame and bounds

- (NSRect)frame { return _frame; }
- (NSRect)bounds { return _bounds; }
- (CGFloat)frameRotation { return _frameRotation; }
- (void)setFrameRotation:(CGFloat)angle { _frameRotation = angle; FinchViewTrackingChanged(self); }
/* Private, as Apple's (SwiftUI's display list sets it): a transform of the view's frame,
   about its origin, in drawing, hit testing and coordinate conversion. */
- (CGAffineTransform)frameTransform { return _frameTransform ? *_frameTransform : CGAffineTransformIdentity; }
- (void)setFrameTransform:(CGAffineTransform)transform
{
    if (CGAffineTransformIsIdentity(transform)) {
        free(_frameTransform);
        _frameTransform = NULL;
    } else {
        if (!_frameTransform)
            _frameTransform = malloc(sizeof *_frameTransform);
        *_frameTransform = transform;
    }
    FinchViewTrackingChanged(self);
    [[self superview] setNeedsDisplayInRect:[self frame]];
    [self setNeedsDisplay:YES];
}
- (CGFloat)frameCenterRotation { return _frameRotation; }
- (void)setFrameCenterRotation:(CGFloat)angle { _frameRotation = angle; FinchViewTrackingChanged(self); }
- (CGFloat)boundsRotation { return _boundsRotation; }
- (void)setBoundsRotation:(CGFloat)angle { _boundsRotation = angle; FinchViewTrackingChanged(self); }
- (void)rotateByAngle:(CGFloat)angle { [self setBoundsRotation:_boundsRotation + angle]; }

/* (a view whose size changes next: its geometry changes once) */
static NSView *resized_next;

- (void)setFrame:(NSRect)frame
{
    if (NSEqualRects(frame, _frame))
        return;
    BOOL posts = _f.postsFrame;
    _f.postsFrame = NO;
    NSView *outer = resized_next;
    resized_next = NSEqualSizes(frame.size, _frame.size) ? nil : self;
    [self setFrameOrigin:frame.origin];
    resized_next = outer;
    [self setFrameSize:frame.size];
    _f.postsFrame = posts;
    if (posts)
        [[NSNotificationCenter defaultCenter] postNotificationName:NSViewFrameDidChangeNotification object:self];
}

- (void)setFrameOrigin:(NSPoint)origin
{
    if (NSEqualPoints(origin, _frame.origin))
        return;
    if (_superview)
        [_superview setNeedsDisplayInRect:_frame];
    _frame.origin = origin;
    if (_superview)
        [_superview setNeedsDisplayInRect:_frame];
    FinchLayoutViewFrameDidChange(self);
    if (resized_next != self)
        FinchViewGeometryInWindowDidChange(self);
    if (_f.postsFrame)
        [[NSNotificationCenter defaultCenter] postNotificationName:NSViewFrameDidChangeNotification object:self];
}

- (void)setFrameSize:(NSSize)size
{
    if (NSEqualSizes(size, _frame.size))
        return;
    NSSize old = _frame.size;
    if (_superview)
        [_superview setNeedsDisplayInRect:_frame];
    if (_f.boundsScaled && old.width != 0 && old.height != 0) {
        _bounds.size.width = size.width * (_bounds.size.width / old.width);
        _bounds.size.height = size.height * (_bounds.size.height / old.height);
    } else {
        _bounds.size = size;
    }
    _frame.size = size;
    if (_f.autoresizesSubviews)
        [self resizeSubviewsWithOldSize:old];
    FinchLayoutViewFrameDidChange(self);
    FinchViewGeometryInWindowDidChange(self);
    [self setNeedsDisplay:YES];
    if (_f.postsFrame)
        [[NSNotificationCenter defaultCenter] postNotificationName:NSViewFrameDidChangeNotification object:self];
}

- (void)setBounds:(NSRect)bounds
{
    [self setBoundsOrigin:bounds.origin];
    [self setBoundsSize:bounds.size];
}

- (void)setBoundsOrigin:(NSPoint)origin
{
    if (NSEqualPoints(origin, _bounds.origin))
        return;
    _bounds.origin = origin;
    FinchViewTrackingChanged(self);
    [self setNeedsDisplay:YES];
    if (_f.postsBounds)
        [[NSNotificationCenter defaultCenter] postNotificationName:NSViewBoundsDidChangeNotification object:self];
}

- (void)setBoundsSize:(NSSize)size
{
    if (NSEqualSizes(size, _bounds.size))
        return;
    _bounds.size = size;
    _f.boundsScaled = !NSEqualSizes(size, _frame.size);
    FinchViewTrackingChanged(self);
    [self setNeedsDisplay:YES];
    if (_f.postsBounds)
        [[NSNotificationCenter defaultCenter] postNotificationName:NSViewBoundsDidChangeNotification object:self];
}

- (void)translateOriginToPoint:(NSPoint)point
{
    [self setBoundsOrigin:NSMakePoint(_bounds.origin.x - point.x, _bounds.origin.y - point.y)];
}

- (void)scaleUnitSquareToSize:(NSSize)size
{
    if (size.width == 0 || size.height == 0)
        return;
    [self setBoundsSize:NSMakeSize(_bounds.size.width / size.width, _bounds.size.height / size.height)];
}

#pragma mark - Autoresizing

/* The backing scale views align to: the window's, else the main screen's. */
CGFloat
FinchViewBackingScale(NSView *view)
{
    NSWindow *w = view ? view->_window : nil;
    if (w)
        return [w backingScaleFactor];
    return FinchDefaultBackingScale();
}

/*
 * One axis: the flexible parts (margin before, size, margin after) share the
 * change. One flexible part takes it all (a size stops at zero); several
 * share it in proportion to their sizes, each stopping at zero.
 */
static void
resize_axis(CGFloat *origin, CGFloat *length, CGFloat oldSuper, CGFloat newSuper, BOOL flexMin, BOOL flexSize,
            BOOL flexMax)
{
    CGFloat delta = newSuper - oldSuper;
    int count = flexMin + flexSize + flexMax;
    if (count == 0 || delta == 0)
        return;
    CGFloat before = *origin, size = *length, after = oldSuper - (*origin + *length);
    if (count == 1) {
        if (flexMin)
            *origin += delta;
        else if (flexSize)
            *length = MAX(0, size + delta);
        return;
    }
    CGFloat total = (flexMin ? before : 0) + (flexSize ? size : 0) + (flexMax ? after : 0);
    CGFloat dMin, dSize;
    if (total == 0) {
        dMin = flexMin ? delta / count : 0;
        dSize = flexSize ? delta / count : 0;
    } else {
        dMin = flexMin ? delta * before / total : 0;
        dSize = flexSize ? delta * size / total : 0;
    }
    CGFloat newOrigin = before + dMin, newSize = size + dSize;
    if (flexMin && newOrigin < 0)
        newOrigin = 0;
    if (newSize < 0)
        newSize = 0;
    *origin = newOrigin;
    *length = newSize;
}

/* Both edges down to the backing pixel grid. */
static void
floor_to_pixels(CGFloat *origin, CGFloat *length, CGFloat scale)
{
    CGFloat lo = floor(*origin * scale + 1e-9) / scale;
    CGFloat hi = floor((*origin + *length) * scale + 1e-9) / scale;
    *origin = lo;
    *length = MAX(0, hi - lo);
}

- (void)resizeWithOldSuperviewSize:(NSSize)oldSize
{
    NSAutoresizingMaskOptions m = _autoresizingMask;
    if (!m || !_superview)
        return;
    NSSize newSize = _superview->_bounds.size;
    newSize.width = MAX(0, newSize.width);
    newSize.height = MAX(0, newSize.height);
    oldSize.width = MAX(0, oldSize.width);
    oldSize.height = MAX(0, oldSize.height);
    /* Apple's keeps the unaligned result, and starts from it while the frame is still the aligned one. */
    NSRect r = NSEqualRects(_frame, _arAligned) && !NSIsEmptyRect(_arAligned) ? _arExact : _frame;
    BOOL changedX = (m & (NSViewMinXMargin | NSViewWidthSizable | NSViewMaxXMargin)) && newSize.width != oldSize.width;
    BOOL changedY = (m & (NSViewMinYMargin | NSViewHeightSizable | NSViewMaxYMargin)) && newSize.height != oldSize.height;
    if (!changedX && !changedY)
        return;
    CGFloat scale = FinchViewBackingScale(self);
    if (changedX)
        resize_axis(&r.origin.x, &r.size.width, oldSize.width, newSize.width, (m & NSViewMinXMargin) != 0,
                    (m & NSViewWidthSizable) != 0, (m & NSViewMaxXMargin) != 0);
    if (changedY)
        resize_axis(&r.origin.y, &r.size.height, oldSize.height, newSize.height, (m & NSViewMinYMargin) != 0,
                    (m & NSViewHeightSizable) != 0, (m & NSViewMaxYMargin) != 0);
    NSRect aligned = r;
    if (changedX)
        floor_to_pixels(&aligned.origin.x, &aligned.size.width, scale);
    if (changedY)
        floor_to_pixels(&aligned.origin.y, &aligned.size.height, scale);
    [self setFrame:aligned];
    _arExact = r;
    _arAligned = _frame;
}

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize
{
    for (NSView *v in [[_subviews copy] autorelease])
        [v resizeWithOldSuperviewSize:oldSize];
}

#pragma mark - Coordinates

/* From this view's bounds to its superview's coordinates (or the window's, at the root). */
static CGAffineTransform
to_superview(NSView *v)
{
    CGFloat sx = v->_bounds.size.width != 0 ? v->_frame.size.width / v->_bounds.size.width : 1;
    CGFloat sy = v->_bounds.size.height != 0 ? v->_frame.size.height / v->_bounds.size.height : 1;
    BOOL superFlipped = v->_superview ? [v->_superview isFlipped] : NO;
    CGAffineTransform t;
    if ([v isFlipped] == superFlipped)
        t = CGAffineTransformMake(sx, 0, 0, sy, v->_frame.origin.x - v->_bounds.origin.x * sx,
                                  v->_frame.origin.y - v->_bounds.origin.y * sy);
    else
        t = CGAffineTransformMake(sx, 0, 0, -sy, v->_frame.origin.x - v->_bounds.origin.x * sx,
                                  v->_frame.origin.y + v->_frame.size.height + v->_bounds.origin.y * sy);
    if (v->_frameTransform) {
        /* the frame transform, about the frame's origin */
        CGPoint o = v->_frame.origin;
        t = CGAffineTransformConcat(t, CGAffineTransformMakeTranslation(-o.x, -o.y));
        t = CGAffineTransformConcat(t, *v->_frameTransform);
        t = CGAffineTransformConcat(t, CGAffineTransformMakeTranslation(o.x, o.y));
    }
    return t;
}

/* From this view's bounds to window coordinates (the root's superview space). */
CGAffineTransform
FinchViewToBase(NSView *view)
{
    CGAffineTransform t = CGAffineTransformIdentity;
    for (NSView *v = view; v; v = v->_superview)
        t = CGAffineTransformConcat(t, to_superview(v));
    return t;
}

static CGAffineTransform
between(NSView *from, NSView *to)
{
    CGAffineTransform t = from ? FinchViewToBase(from) : CGAffineTransformIdentity;
    if (to)
        t = CGAffineTransformConcat(t, CGAffineTransformInvert(FinchViewToBase(to)));
    return t;
}

- (NSPoint)convertPoint:(NSPoint)point fromView:(NSView *)view
{
    return NSPointFromCGPoint(CGPointApplyAffineTransform(NSPointToCGPoint(point), between(view, self)));
}

- (NSPoint)convertPoint:(NSPoint)point toView:(NSView *)view
{
    return NSPointFromCGPoint(CGPointApplyAffineTransform(NSPointToCGPoint(point), between(self, view)));
}

static NSSize
convert_size(NSSize size, CGAffineTransform t)
{
    CGSize s = CGSizeApplyAffineTransform(NSSizeToCGSize(size), t);
    return NSMakeSize(fabs(s.width), fabs(s.height));
}

- (NSSize)convertSize:(NSSize)size fromView:(NSView *)view
{
    return convert_size(size, between(view, self));
}

- (NSSize)convertSize:(NSSize)size toView:(NSView *)view
{
    return convert_size(size, between(self, view));
}

- (NSRect)convertRect:(NSRect)rect fromView:(NSView *)view
{
    return NSRectFromCGRect(CGRectApplyAffineTransform(NSRectToCGRect(rect), between(view, self)));
}

- (NSRect)convertRect:(NSRect)rect toView:(NSView *)view
{
    return NSRectFromCGRect(CGRectApplyAffineTransform(NSRectToCGRect(rect), between(self, view)));
}

/* Backing coordinates, as Apple's: the view's own coordinates scaled to the backing's
   pixels (its bounds' scale and the backing scale, y running up even in a flipped
   view), with no translation; sizes come out positive. */
static CGAffineTransform
to_backing(NSView *self)
{
    CGFloat s = FinchViewBackingScale(self);
    CGAffineTransform t = self.window ? between(self, nil) : CGAffineTransformIdentity;
    t.tx = t.ty = 0;
    return CGAffineTransformConcat(t, CGAffineTransformMakeScale(s, s));
}

- (NSPoint)convertPointToBacking:(NSPoint)p
{
    return NSPointFromCGPoint(CGPointApplyAffineTransform(NSPointToCGPoint(p), to_backing(self)));
}

- (NSPoint)convertPointFromBacking:(NSPoint)p
{
    return NSPointFromCGPoint(CGPointApplyAffineTransform(NSPointToCGPoint(p), CGAffineTransformInvert(to_backing(self))));
}

- (NSSize)convertSizeToBacking:(NSSize)size
{
    CGSize z = CGSizeApplyAffineTransform(NSSizeToCGSize(size), to_backing(self));
    return NSMakeSize(fabs(z.width), fabs(z.height));
}

- (NSSize)convertSizeFromBacking:(NSSize)size
{
    CGSize z = CGSizeApplyAffineTransform(NSSizeToCGSize(size), CGAffineTransformInvert(to_backing(self)));
    return NSMakeSize(fabs(z.width), fabs(z.height));
}

- (NSRect)convertRectToBacking:(NSRect)r
{
    return NSRectFromCGRect(CGRectApplyAffineTransform(NSRectToCGRect(r), to_backing(self)));
}

- (NSRect)convertRectFromBacking:(NSRect)r
{
    return NSRectFromCGRect(CGRectApplyAffineTransform(NSRectToCGRect(r), CGAffineTransformInvert(to_backing(self))));
}

- (NSPoint)convertPointToLayer:(NSPoint)p { return p; }
- (NSPoint)convertPointFromLayer:(NSPoint)p { return p; }
- (NSSize)convertSizeToLayer:(NSSize)s { return s; }
- (NSSize)convertSizeFromLayer:(NSSize)s { return s; }
- (NSRect)convertRectToLayer:(NSRect)r { return r; }
- (NSRect)convertRectFromLayer:(NSRect)r { return r; }
/* The old "base" coordinates: window coordinates times the backing scale. */
- (NSPoint)convertPointToBase:(NSPoint)p
{
    CGFloat s = FinchViewBackingScale(self);
    p = _window ? [self convertPoint:p toView:nil] : p;
    return NSMakePoint(p.x * s, p.y * s);
}

- (NSPoint)convertPointFromBase:(NSPoint)p
{
    CGFloat s = FinchViewBackingScale(self);
    p = NSMakePoint(p.x / s, p.y / s);
    return _window ? [self convertPoint:p fromView:nil] : p;
}

- (NSSize)convertSizeToBase:(NSSize)size
{
    CGFloat s = FinchViewBackingScale(self);
    size = _window ? [self convertSize:size toView:nil] : size;
    return NSMakeSize(fabs(size.width * s), fabs(size.height * s));
}

- (NSSize)convertSizeFromBase:(NSSize)size
{
    CGFloat s = FinchViewBackingScale(self);
    size = NSMakeSize(size.width / s, size.height / s);
    size = _window ? [self convertSize:size fromView:nil] : size;
    return NSMakeSize(fabs(size.width), fabs(size.height));
}

- (NSRect)convertRectToBase:(NSRect)r
{
    CGFloat s = FinchViewBackingScale(self);
    r = _window ? [self convertRect:r toView:nil] : r;
    return NSMakeRect(r.origin.x * s, r.origin.y * s, r.size.width * s, r.size.height * s);
}

- (NSRect)convertRectFromBase:(NSRect)r
{
    CGFloat s = FinchViewBackingScale(self);
    r = NSMakeRect(r.origin.x / s, r.origin.y / s, r.size.width / s, r.size.height / s);
    return _window ? [self convertRect:r fromView:nil] : r;
}

- (NSRect)backingAlignedRect:(NSRect)rect options:(NSAlignmentOptions)options
{
    NSRect r = [self convertRectToBacking:rect];
    r = NSIntegralRectWithOptions(r, options);
    return [self convertRectFromBacking:r];
}

/* The origin and the size each to the nearest backing pixel. */
- (NSRect)centerScanRect:(NSRect)rect
{
    NSRect r = [self convertRectToBacking:rect];
    r.origin.x = round(r.origin.x);
    r.origin.y = round(r.origin.y);
    r.size.width = round(r.size.width);
    r.size.height = round(r.size.height);
    return [self convertRectFromBacking:r];
}

- (NSRect)visibleRect
{
    if (!_window)
        return NSMakeRect(-DBL_MAX / 2, -DBL_MAX / 2, DBL_MAX, DBL_MAX);
    NSRect r = _bounds;
    for (NSView *v = self; v->_superview; v = v->_superview) {
        NSRect inSuper = [v convertRect:r toView:v->_superview];
        inSuper = NSIntersectionRect(inSuper, v->_superview->_bounds);
        r = [v convertRect:inSuper fromView:v->_superview];
        if (NSIsEmptyRect(r))
            return NSZeroRect;
    }
    return NSIntersectionRect(r, _bounds);
}

#pragma mark - Hit testing

- (NSView *)hitTest:(NSPoint)point
{
    if (_f.hidden)
        return nil;
    BOOL superFlipped = _superview ? [_superview isFlipped] : NO;
    if (!NSMouseInRect(point, _frame, superFlipped))
        return nil;
    NSPoint local = _superview ? [self convertPoint:point fromView:_superview]
                               : NSPointFromCGPoint(CGPointApplyAffineTransform(
                                     NSPointToCGPoint(point), CGAffineTransformInvert(to_superview(self))));
    for (NSView *v in [_subviews reverseObjectEnumerator]) {
        NSView *hit = [v hitTest:local];
        if (hit)
            return hit;
    }
    return _f.ignoreHitTest ? nil : self;
}

- (BOOL)mouse:(NSPoint)point inRect:(NSRect)rect
{
    return NSMouseInRect(point, rect, [self isFlipped]);
}

- (BOOL)acceptsFirstMouse:(NSEvent *)event { return NO; }
- (BOOL)shouldDelayWindowOrderingForEvent:(NSEvent *)event { return NO; }
- (BOOL)needsPanelToBecomeKey { return NO; }
- (BOOL)mouseDownCanMoveWindow { return [self isOpaque] ? NO : YES; }
- (BOOL)acceptsTouchEvents { return NO; }
- (void)setAcceptsTouchEvents:(BOOL)flag {}
- (BOOL)wantsRestingTouches { return NO; }
- (void)setWantsRestingTouches:(BOOL)flag {}

- (BOOL)performKeyEquivalent:(NSEvent *)event
{
    for (NSView *v in [[_subviews copy] autorelease])
        if (![v isHidden] && [v performKeyEquivalent:event])
            return YES;
    return NO;
}

- (BOOL)performMnemonic:(NSString *)string
{
    for (NSView *v in [[_subviews copy] autorelease])
        if ([v performMnemonic:string])
            return YES;
    return NO;
}

- (NSMenu *)menuForEvent:(NSEvent *)event
{
    return [self menu] ?: [[self class] defaultMenu];
}

+ (NSMenu *)defaultMenu
{
    return nil;
}

- (void)willOpenMenu:(NSMenu *)menu withEvent:(NSEvent *)event {}
- (void)didCloseMenu:(NSMenu *)menu withEvent:(NSEvent *)event {}

- (void)rightMouseDown:(NSEvent *)event
{
    NSMenu *menu = [self menuForEvent:event];
    if (menu)
        [(id)FINCH_CLASS(NSMenu) popUpContextMenu:menu withEvent:event forView:self];
    else
        [super rightMouseDown:event];
}

#pragma mark - The key view loop

- (NSView *)nextKeyView { return _nextKeyView; }
- (NSView *)previousKeyView { return _previousKeyView; }

- (void)setNextKeyView:(NSView *)next
{
    _nextKeyView = next;
    if (next)
        next->_previousKeyView = self;
}

/* For a window's key view loop: this view and those in it, each container's from the top down
   and in a row from the left. */
- (void)_finchAddKeyViewsTo:(NSMutableArray<NSView *> *)views
{
    [views addObject:self];
    NSArray<NSView *> *inside = [self subviews];
    if ([inside count] > 1) {
        BOOL flipped = [self isFlipped];
        inside = [inside sortedArrayWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSView *a, NSView *b) {
            NSRect r = [a frame], s = [b frame];
            CGFloat ra = flipped ? NSMinY(r) : -NSMaxY(r), rb = flipped ? NSMinY(s) : -NSMaxY(s);
            if (ra == rb) ra = NSMinX(r), rb = NSMinX(s);
            return ra < rb ? NSOrderedAscending : ra > rb ? NSOrderedDescending : NSOrderedSame;
        }];
    }
    for (NSView *v in inside)
        [v _finchAddKeyViewsTo:views];
}

- (BOOL)canBecomeKeyView
{
    return [self window] && [self acceptsFirstResponder] && ![self isHiddenOrHasHiddenAncestor];
}

- (NSView *)nextValidKeyView
{
    for (NSView *v = _nextKeyView; v && v != self; v = v->_nextKeyView)
        if ([v canBecomeKeyView])
            return v;
    return nil;
}

- (NSView *)previousValidKeyView
{
    for (NSView *v = _previousKeyView; v && v != self; v = v->_previousKeyView)
        if ([v canBecomeKeyView])
            return v;
    return nil;
}

#pragma mark - Drawing

- (BOOL)needsDisplay { return !NSIsEmptyRect(_dirty); }

- (void)setNeedsDisplay:(BOOL)flag
{
    /* a layer-backed view's layer redraws with it (once: the layer's change comes back here) */
    if (flag && _layer && _f.layerBacked && ![_layer needsDisplay])
        [_layer setNeedsDisplay];
    if (flag)
        [self setNeedsDisplayInRect:_bounds];
    else
        _dirty = NSZeroRect;
}

- (void)setNeedsDisplayInRect:(NSRect)rect
{
    rect = NSIntersectionRect(rect, _bounds);
    if (NSIsEmptyRect(rect) || !_window)
        return;
    _dirty = NSIsEmptyRect(_dirty) ? rect : NSUnionRect(_dirty, rect);
    if (_window && !_f.hidden)
        [_window _finchInvalidateRect:[self convertRect:_f.noClipping ? NSInsetRect(rect, -DRAWS_BEYOND, -DRAWS_BEYOND) : rect toView:nil]];
}

- (void)drawRect:(NSRect)dirtyRect {}

- (BOOL)needsToDrawRect:(NSRect)rect
{
    NSRect drawing = [NSGraphicsContext currentContext] ? FinchViewRectBeingDrawn(self) : _bounds;
    return NSIntersectsRect(rect, drawing);
}

- (void)getRectsBeingDrawn:(const NSRect **)rects count:(NSInteger *)count
{
    static NSRect one;
    one = FinchViewRectBeingDrawn(self);
    if (rects)
        *rects = &one;
    if (count)
        *count = 1;
}

- (void)getRectsExposedDuringLiveResize:(NSRect[4])exposedRects count:(NSInteger *)count
{
    exposedRects[0] = _bounds;
    *count = 1;
}

- (BOOL)wantsDefaultClipping { return YES; }
- (BOOL)clipsToBounds { return !_f.noClipping; }
- (void)setClipsToBounds:(BOOL)flag
{
    _f.noClipping = !flag;
    [self setNeedsDisplay:YES];
}

- (void)display { [self displayRect:_bounds]; }
- (void)displayIfNeeded
{
    if (_window)
        [_window displayIfNeeded];
}
- (void)displayIfNeededIgnoringOpacity { [self displayIfNeeded]; }
- (void)displayRect:(NSRect)rect
{
    if (_window) {
        [self setNeedsDisplayInRect:rect];
        [_window displayIfNeeded];
    }
}
- (void)displayIfNeededInRect:(NSRect)rect { [self displayIfNeeded]; }
- (void)displayRectIgnoringOpacity:(NSRect)rect { [self displayRect:rect]; }
- (void)displayIfNeededInRectIgnoringOpacity:(NSRect)rect { [self displayIfNeeded]; }

- (void)displayRectIgnoringOpacity:(NSRect)rect inContext:(NSGraphicsContext *)context
{
    /* As Apple's: in the view's own space, wherever it is in its window, and for a flipped view upside down within `rect`. */
    CGContextRef cg = [context CGContext];
    CGContextSaveGState(cg);
    if ([self isFlipped])
        CGContextConcatCTM(cg, CGAffineTransformMake(1, 0, 0, -1, 0, NSMinY(rect) + NSMaxY(rect)));
    FinchViewDrawTree(self, cg, rect, YES);
    CGContextRestoreGState(cg);
}

- (void)viewWillDraw
{
}

- (void)lockFocus
{
    [self lockFocusIfCanDraw];
}

- (BOOL)lockFocusIfCanDraw
{
    CGContextRef cg = [_window _finchCGContext];
    if (!cg)
        return NO;
    [NSGraphicsContext saveGraphicsState];
    CGContextSaveGState(cg);
    CGContextConcatCTM(cg, FinchViewToBase(self));
    [NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithCGContext:cg flipped:[self isFlipped]]];
    return YES;
}

- (void)unlockFocus
{
    CGContextRef cg = [[NSGraphicsContext currentContext] CGContext];
    if (cg)
        CGContextRestoreGState(cg);
    [NSGraphicsContext restoreGraphicsState];
    [_window _finchFlushDrawing];
}

+ (NSView *)focusView
{
    return nil;
}

- (BOOL)canDraw
{
    return _window != nil && ![self isHiddenOrHasHiddenAncestor];
}

- (NSBitmapImageRep *)bitmapImageRepForCachingDisplayInRect:(NSRect)rect
{
    CGFloat scale = FinchViewBackingScale(self);
    NSInteger w = (NSInteger)ceil(rect.size.width * scale), h = (NSInteger)ceil(rect.size.height * scale);
    NSBitmapImageRep *rep = [(NSBitmapImageRep *)[FINCH_CLASS(NSBitmapImageRep) alloc]
        initWithBitmapDataPlanes:NULL pixelsWide:w pixelsHigh:h bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES
                        isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    [rep setSize:rect.size];
    return [rep autorelease];
}

- (void)cacheDisplayInRect:(NSRect)rect toBitmapImageRep:(NSBitmapImageRep *)rep
{
    NSGraphicsContext *gc = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    CGContextRef cg = [gc CGContext];
    if (!cg)
        return;
    CGContextSaveGState(cg);
    NSSize size = [rep size];
    CGFloat sx = size.width ? [rep pixelsWide] / size.width : 1, sy = size.height ? [rep pixelsHigh] / size.height : 1;
    /* The rep's own CTM is in pixels; draw in points, with rect's origin at the rep's. */
    CGContextScaleCTM(cg, sx / (CGContextGetCTM(cg).a ?: 1), sy / (CGContextGetCTM(cg).d ?: 1));
    CGContextClearRect(cg, CGRectMake(0, 0, rect.size.width, rect.size.height));
    NSRect inRoot = rect;
    if ([self isFlipped])
        CGContextConcatCTM(cg, CGAffineTransformMake(1, 0, 0, -1, -inRoot.origin.x, inRoot.origin.y + inRoot.size.height));
    else
        CGContextTranslateCTM(cg, -inRoot.origin.x, -inRoot.origin.y);
    FinchViewDrawTree(self, cg, rect, YES);
    CGContextRestoreGState(cg);
    CGContextFlush(cg);
}

#pragma mark - Tracking areas and cursor rects

- (NSArray<NSTrackingArea *> *)trackingAreas
{
    return _trackingAreas ? [[_trackingAreas copy] autorelease] : @[];
}

- (void)addTrackingArea:(NSTrackingArea *)area
{
    if (!_trackingAreas)
        _trackingAreas = [[NSMutableArray alloc] init];
    [_trackingAreas addObject:area];
    [area _finchSetView:self];
}

- (void)removeTrackingArea:(NSTrackingArea *)area
{
    [area _finchSetView:nil];
    [_trackingAreas removeObjectIdenticalTo:area];
}

- (void)updateTrackingAreas
{
}

void
FinchViewTrackingChanged(NSView *view)
{
    if (!view->_window)
        return;
    view->_f.trackingMoved = YES;
    for (NSView *v = view->_superview; v && !v->_f.trackingBelow; v = v->_superview)
        v->_f.trackingBelow = YES;
    [view->_window _finchTrackingChanged:NO];
}

- (void)_finchUpdateTracking:(BOOL)moved cursorRects:(BOOL)all enabled:(BOOL)enabled
{
    moved |= _f.trackingMoved;
    if (!moved && !all && !_f.trackingBelow)
        return;
    _f.trackingMoved = _f.trackingBelow = NO;
    if (moved) {
        [[NSToolTipManager sharedToolTipManager] _finchRecompute:self];
        [self updateTrackingAreas];
    }
    if ((moved || all) && enabled) {
        [self discardCursorRects];
        [self resetCursorRects];
    }
    for (NSView *v in [[_subviews copy] autorelease])
        [v _finchUpdateTracking:moved cursorRects:all enabled:enabled];
}

- (NSArray<FinchCursorRect *> *)_finchCursorRects { return _cursorRects; }

- (NSTrackingRectTag)addTrackingRect:(NSRect)rect owner:(id)owner userData:(void *)data assumeInside:(BOOL)flag
{
    NSTrackingArea *area = [(NSTrackingArea *)[FINCH_CLASS(NSTrackingArea) alloc]
        initWithRect:rect
             options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | (flag ? NSTrackingAssumeInside : 0) |
                     0x1000 /* (private: an area made this way) */
               owner:owner userInfo:nil];
    [self addTrackingArea:area];
    [area release];
    return (NSTrackingRectTag)area;
}

- (void)removeTrackingRect:(NSTrackingRectTag)tag
{
    for (NSTrackingArea *a in [[_trackingAreas copy] autorelease])
        if ((NSTrackingRectTag)a == tag)
            [self removeTrackingArea:a];
}

- (void)addCursorRect:(NSRect)rect cursor:(NSCursor *)cursor
{
    if (!cursor || NSIsEmptyRect(rect))
        return;
    FinchCursorRect *r = [[FinchCursorRect alloc] init];
    r->_rect = rect;
    r->_cursor = [cursor retain];
    if (!_cursorRects)
        _cursorRects = [[NSMutableArray alloc] init];
    [_cursorRects addObject:r];
    [r release];
}

- (void)removeCursorRect:(NSRect)rect cursor:(NSCursor *)cursor
{
    for (NSUInteger i = [_cursorRects count]; i-- > 0;) {
        FinchCursorRect *r = _cursorRects[i];
        if (NSEqualRects(r->_rect, rect) && r->_cursor == cursor) {
            [_cursorRects removeObjectAtIndex:i];
            break;
        }
    }
}

- (void)discardCursorRects { [_cursorRects removeAllObjects]; }

/* The cursor of the view's own cursor rects, or its superview's say. */
- (void)cursorUpdate:(NSEvent *)event
{
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    for (FinchCursorRect *r in [_cursorRects reverseObjectEnumerator])
        if (NSMouseInRect(p, r->_rect, [self isFlipped])) {
            [r->_cursor set];
            return;
        }
    [super cursorUpdate:event];
}
- (void)resetCursorRects {}

- (NSToolTipTag)addToolTipRect:(NSRect)rect owner:(id)owner userData:(void *)data
{
    return [[NSToolTipManager sharedToolTipManager] _finchAddRect:rect owner:owner data:data whole:NO part:NO view:self];
}

- (void)removeToolTip:(NSToolTipTag)tag
{
    for (NSToolTip *t in _toolTips)
        if ((NSToolTipTag)t == tag) {
            [[NSToolTipManager sharedToolTipManager] _finchRemove:t];
            return;
        }
}

/* (the view's own goes as well, as on macOS) */
- (void)removeAllToolTips
{
    for (NSToolTip *t in [[_toolTips copy] autorelease])
        [[NSToolTipManager sharedToolTipManager] _finchRemove:t];
    [_toolTip release];
    _toolTip = nil;
}

#pragma mark - Scrolling

- (BOOL)autoscroll:(NSEvent *)event
{
    return [_superview autoscroll:event];
}

- (NSRect)adjustScroll:(NSRect)newVisible
{
    return newVisible;
}

- (void)scrollPoint:(NSPoint)point
{
    Class clip = NSClassFromString(@"NSClipView");
    NSView *s = _superview;
    if (clip && [s isKindOfClass:clip]) {
        NSPoint p = [self convertPoint:point toView:s];
        [(NSClipView *)s scrollToPoint:[s convertPoint:p fromView:s]];
    }
}

- (BOOL)scrollRectToVisible:(NSRect)rect
{
    Class clip = NSClassFromString(@"NSClipView");
    NSView *s = _superview;
    if (!clip || ![s isKindOfClass:clip])
        return [s scrollRectToVisible:[self convertRect:rect toView:s]];
    NSRect visible = [s bounds];
    NSRect r = [self convertRect:rect toView:s];
    NSPoint origin = visible.origin;
    if (NSMinX(r) < NSMinX(visible))
        origin.x = NSMinX(r);
    else if (NSMaxX(r) > NSMaxX(visible))
        origin.x = MIN(NSMinX(r), NSMaxX(r) - visible.size.width);
    if (NSMinY(r) < NSMinY(visible))
        origin.y = NSMinY(r);
    else if (NSMaxY(r) > NSMaxY(visible))
        origin.y = MIN(NSMinY(r), NSMaxY(r) - visible.size.height);
    if (NSEqualPoints(origin, visible.origin))
        return NO;
    [(NSClipView *)s scrollToPoint:origin];
    return YES;
}

- (void)scrollRect:(NSRect)rect by:(NSSize)delta
{
    [self setNeedsDisplay:YES];
}

- (void)reflectScrolledClipView:(NSClipView *)clipView
{
}

#pragma mark - Archiving (nibs)

enum {
    VFLAGS_AUTORESIZE_MASK = 0x3f,
    VFLAGS_AUTORESIZES_SUBVIEWS = 1 << 8,
    VFLAGS_HIDDEN = 1u << 31,
};

- (instancetype)initWithCoder:(NSCoder *)coder
{
    self = [super initWithCoder:coder];
    if (!self)
        return nil;
    _tag = -1;
    _f.postsFrame = YES;
    _f.postsBounds = YES;
    _f.translatesMask = YES;
    _f.needsLayout = YES;
    _f.needsUpdateConstraints = YES;
    _f.noClipping = !views_clip() && ![coder decodeBoolForKey:@"NSViewClipsToBoundsKeyName"];
    if ([coder containsValueForKey:@"NSFrame"])
        _frame = [coder decodeRectForKey:@"NSFrame"];
    else if ([coder containsValueForKey:@"NSFrameSize"])
        _frame.size = [coder decodeSizeForKey:@"NSFrameSize"];
    _bounds = NSMakeRect(0, 0, _frame.size.width, _frame.size.height);
    if ([coder containsValueForKey:@"NSBounds"])
        [self setBounds:[coder decodeRectForKey:@"NSBounds"]];
    unsigned flags = [coder containsValueForKey:@"NSvFlags"] ? (unsigned)[coder decodeIntForKey:@"NSvFlags"]
                                                              : VFLAGS_AUTORESIZES_SUBVIEWS;
    _autoresizingMask = flags & VFLAGS_AUTORESIZE_MASK;
    _f.autoresizesSubviews = (flags & VFLAGS_AUTORESIZES_SUBVIEWS) != 0;
    _f.hidden = (flags & VFLAGS_HIDDEN) != 0;
    if ([coder containsValueForKey:@"NSTag"])
        _tag = [coder decodeIntegerForKey:@"NSTag"];
    if ([coder containsValueForKey:@"NSDoNotTranslateAutoresizingMask"])
        _f.translatesMask = ![coder decodeBoolForKey:@"NSDoNotTranslateAutoresizingMask"];
    _identifier = [[coder decodeObjectForKey:@"NSReuseIdentifierKey"] copy];
    _toolTip = [[coder decodeObjectForKey:@"NSToolTip"] copy];
    _appearance = [[coder decodeObjectForKey:@"NSAppearance"] retain];
    _superview = [coder decodeObjectForKey:@"NSSuperview"];
    /* in the archived order, even for subviews that joined while they decoded (a view
       swapped for the app's class while this one was decoding) */
    NSArray *archived = [coder decodeObjectForKey:@"NSSubviews"];
    if ([archived count]) {
        NSMutableArray *ordered = [NSMutableArray arrayWithCapacity:[archived count] + [_subviews count]];
        for (NSView *v in archived)
            if ([ordered indexOfObjectIdenticalTo:v] == NSNotFound)
                [ordered addObject:v];
        for (NSView *v in _subviews)
            if ([ordered indexOfObjectIdenticalTo:v] == NSNotFound)
                [ordered addObject:v];
        if (!_subviews)
            _subviews = [[NSMutableArray alloc] init];
        [_subviews setArray:ordered];
        for (NSView *v in archived) {
            v->_superview = self;
            [v setNextResponder:self];
        }
    }
    NSView *next = [coder decodeObjectForKey:@"NSNextKeyView"];
    if (next)
        [self setNextKeyView:next];
    if ([coder containsValueForKey:@"NSViewWantsLayer"])
        _f.wantsLayer = [coder decodeBoolForKey:@"NSViewWantsLayer"];
    FinchLayoutDecodeView(self, coder);
    return self;
}

- (void)encodeWithCoder:(NSCoder *)coder
{
    [super encodeWithCoder:coder];
    [coder encodeRect:_frame forKey:@"NSFrame"];
    if (!NSEqualRects(_bounds, NSMakeRect(0, 0, _frame.size.width, _frame.size.height)))
        [coder encodeRect:_bounds forKey:@"NSBounds"];
    unsigned flags = (unsigned)_autoresizingMask | (_f.autoresizesSubviews ? VFLAGS_AUTORESIZES_SUBVIEWS : 0) |
                     (_f.hidden ? VFLAGS_HIDDEN : 0);
    [coder encodeInt:(int)flags forKey:@"NSvFlags"];
    if (_tag != -1)
        [coder encodeInteger:_tag forKey:@"NSTag"];
    if (!_f.noClipping)
        [coder encodeBool:YES forKey:@"NSViewClipsToBoundsKeyName"];
    if (_superview)
        [coder encodeConditionalObject:_superview forKey:@"NSSuperview"];
    if ([_subviews count])
        [coder encodeObject:_subviews forKey:@"NSSubviews"];
    if (_nextKeyView)
        [coder encodeConditionalObject:_nextKeyView forKey:@"NSNextKeyView"];
    if (_toolTip)
        [coder encodeObject:_toolTip forKey:@"NSToolTip"];
}

@end

#pragma mark - Drawing a tree

/* What a view shows with while its animator takes it to its values, which it has at once:
   frameOrigin, frameSize, alphaValue, and hidden (the alpha it fades with). */
static char shown_key;

id
FinchViewShown(NSView *view, NSString *key)
{
    return [(NSDictionary *)objc_getAssociatedObject(view, &shown_key) objectForKey:key];
}

static NSRect
shown_frame(NSView *view)
{
    NSRect f = [view frame];
    NSValue *origin = FinchViewShown(view, @"frameOrigin"), *size = FinchViewShown(view, @"frameSize");
    if (origin) f.origin = [origin pointValue];
    if (size) f.size = [size sizeValue];
    return f;
}

void
FinchViewSetShown(NSView *view, NSString *key, id value)
{
    NSMutableDictionary *all = objc_getAssociatedObject(view, &shown_key);
    if (!value && ![all objectForKey:key])
        return;
    NSRect was = NSUnionRect(shown_frame(view), [view frame]);
    if (!all) {
        all = [NSMutableDictionary dictionary];
        objc_setAssociatedObject(view, &shown_key, all, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (value) [all setObject:value forKey:key];
    else [all removeObjectForKey:key];
    if (![all count]) objc_setAssociatedObject(view, &shown_key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [[view superview] setNeedsDisplayInRect:NSUnionRect(was, shown_frame(view))];
    [view setNeedsDisplay:YES];
}

/* The rect being drawn in each view while the tree draws, in its bounds. */
static NSMapTable *being_drawn;

NSRect
FinchViewRectBeingDrawn(NSView *view)
{
    NSValue *v = being_drawn ? [being_drawn objectForKey:view] : nil;
    return v ? [v rectValue] : [view bounds];
}

/* A view's layer, in the view's bounds. */
static void
render_layer(NSView *view, CGContextRef cg, NSRect r, CGAffineTransform base)
{
    CALayer *layer = [view layer];
    if (!layer)
        return;
    NSRect bounds = [view bounds];
    if (!CGRectEqualToRect([layer bounds], NSRectToCGRect(bounds)))
        [layer setBounds:NSRectToCGRect(bounds)];
    CGFloat scale = [[view window] backingScaleFactor];
    if (scale > 0 && [layer contentsScale] != scale)
        [layer setContentsScale:scale];
    FinchViewFlipLayer(view, layer);
    CGContextSaveGState(cg);
    CGContextConcatCTM(cg, base);
    CGContextClipToRect(cg, NSRectToCGRect(r));
    /* in the view's own space, as a window shows it: the layer of a flipped view knows that y is down */
    [layer layoutIfNeeded];
    extern void FinchCALayerDraw(CALayer *, CGContextRef, CFTimeInterval) __attribute__((weak_import));
    if (FinchCALayerDraw)
        FinchCALayerDraw(layer, cg, CACurrentMediaTime());   /* (as it is animated now) */
    else
        [layer renderInContext:cg];
    CGContextRestoreGState(cg);
}

/*
 * A view whose own layer is in a transition (an app's, or -animator's for its subviews). Windows draw views, so what the
 * view and its subviews showed is a picture, made when the transition is added, and what they are now is drawn as ever;
 * QuartzCore says how far each is moved and faded.
 *
 * If nothing has changed since the window was drawn, the view draws the picture. If something has, that is too late: the
 * picture is out of the window then, without what shows there with the view left out. (Where the view is translucent,
 * and at its smooth edges, what is behind it stays in.)
 */
static void draw_view_changed(NSView *view, CGContextRef cg, NSRect rect, CGAffineTransform base);

static char in_transition_key;
static NSView *left_out;  /* not drawn */
static BOOL picturing;    /* the drawing isn't the window's: what needs display still does */

static CGImageRef
layer_picture(CALayer *layer, CGRect *place)
{
    NSView *view = objc_getAssociatedObject(layer, &layer_owner_key), *top = view;
    NSWindow *window = [view window];
    if (![NSThread isMainThread] || picturing || [view layer] != layer || ![window isVisible] || [view isHiddenOrHasHiddenAncestor])
        return NULL;
    CGContextRef cg = [window _finchCGContext];
    CGImageRef all = cg ? CGBitmapContextCreateImage(cg) : NULL;
    if (!all)
        return NULL;
    CGFloat scale = [window backingScaleFactor], height = CGImageGetHeight(all);
    NSRect r = [view convertRect:[view visibleRect] toView:nil];
    CGRect pixels = CGRectIntegral(CGRectMake(r.origin.x * scale, r.origin.y * scale, r.size.width * scale, r.size.height * scale));
    pixels = CGRectIntersection(pixels, CGRectMake(0, 0, CGImageGetWidth(all), height));
    size_t w = CGRectIsEmpty(pixels) ? 0 : (size_t)pixels.size.width, h = w ? (size_t)pixels.size.height : 0;
    CGContextRef drawn = w ? CGBitmapContextCreate(NULL, w, h, CGBitmapContextGetBitsPerComponent(cg), 0, CGBitmapContextGetColorSpace(cg),
                                                   CGBitmapContextGetBitmapInfo(cg))
                           : NULL;
    if (!drawn) {
        CGImageRelease(all);
        return NULL;
    }
    *place = CGRectMake(pixels.origin.x / scale, pixels.origin.y / scale, pixels.size.width / scale, pixels.size.height / scale);
    while ([top superview])
        top = [top superview];
    BOOL same = !NSIntersectsRect([window _finchDirtyRect], r) && !objc_getAssociatedObject(view, &in_transition_key);

    CGContextScaleCTM(drawn, scale, scale);
    CGContextTranslateCTM(drawn, -place->origin.x, -place->origin.y);
    NSRect area = NSRectFromCGRect(*place);
    picturing = YES;
    left_out = same ? nil : view;
    @try {
        if (same)
            draw_view_changed(view, drawn, [view convertRect:area fromView:nil], FinchViewToBase(view));
        else
            FinchViewDrawTree(top, drawn, area, NO);
    } @finally {
        picturing = NO;
        left_out = nil;
    }
    CGImageRef picture = CGBitmapContextCreateImage(drawn);
    if (!same && picture) {
        /* (what is behind, and then what was shown over it: of that, only what differs) */
        CGImageRef part = CGImageCreateWithImageInRect(all, CGRectMake(pixels.origin.x, height - CGRectGetMaxY(pixels), w, h));
        CGImageRef behind = picture;
        picture = NULL;
        if (part && CGBitmapContextGetBitsPerPixel(drawn) == 32) {
            CFDataRef under = CGDataProviderCopyData(CGImageGetDataProvider(behind));
            CGContextSetBlendMode(drawn, kCGBlendModeCopy);
            CGContextDrawImage(drawn, *place, part);
            CGContextFlush(drawn);
            size_t row = CGBitmapContextGetBytesPerRow(drawn), its = CGImageGetBytesPerRow(behind);
            char *over = CGBitmapContextGetData(drawn);
            for (size_t y = 0; under && over && y < h; y++) {
                uint32_t *now = (uint32_t *)(void *)(over + y * row);
                const uint32_t *before = (const uint32_t *)(const void *)(CFDataGetBytePtr(under) + y * its);
                for (size_t x = 0; x < w; x++)
                    if (now[x] == before[x])
                        now[x] = 0;
            }
            if (under)
                CFRelease(under);
            picture = CGBitmapContextCreateImage(drawn);
        } else {
            picture = CGImageRetain(part);
        }
        CGImageRelease(behind);
        CGImageRelease(part);
    }
    CGContextRelease(drawn);
    CGImageRelease(all);
    return picture;
}

/* What a view draws in, on the way: what comes in and goes out does so past its bounds. */
static void
transition_changed(NSView *view)
{
    NSRect f = [view frame];
    NSView *above = [view superview];
    if (above)
        [above setNeedsDisplayInRect:NSInsetRect(f, -f.size.width, -f.size.height)];
}

static BOOL
draw_view_in_transition(NSView *view, CGContextRef cg, NSRect rect, CGAffineTransform base)
{
    extern BOOL FinchCADrawTransition(CALayer *, CGContextRef, CFTimeInterval, void (^)(CGImageRef, CGRect, CGSize), void (^)(CGSize))
        __attribute__((weak_import));
    if (![view layer] || !FinchCADrawTransition)
        return NO;
    /* (the way it goes is along the superview's axes) */
    CGFloat up = [view superview] && [[view superview] isFlipped] ? -1 : 1, own = [view isFlipped] ? -1 : 1;
    CGAffineTransform window = CGAffineTransformConcat(CGAffineTransformInvert(FinchViewToBase(view)), base);
    BOOL did = FinchCADrawTransition([view layer], cg, CACurrentMediaTime(),
        ^(CGImageRef picture, CGRect place, CGSize by) {
            CGContextConcatCTM(cg, window);
            CGContextDrawImage(cg, CGRectOffset(place, by.width, by.height * up), picture);
        },
        ^(CGSize by) {
            CGSize d = CGSizeMake(by.width, by.height * up * own);
            draw_view_changed(view, cg, NSOffsetRect(rect, -d.width, -d.height), CGAffineTransformTranslate(base, d.width, d.height));
        });
    if (did != (objc_getAssociatedObject(view, &in_transition_key) != nil))
        objc_setAssociatedObject(view, &in_transition_key, did ? @YES : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return did;
}

/* A layer changed: the view whose layer it is (or is under) is redisplayed. */
static void
layer_changed(CALayer *layer)
{
    /* the view that shows it is recorded on the root of its tree; the view is redrawn, and its
       layer, which changed itself, isn't told again */
    CALayer *root = layer;
    while ([root superlayer])
        root = [root superlayer];
    NSView *owner = objc_getAssociatedObject(root, &layer_owner_key);
    if (owner && [owner layer] == root) {
        /* (MetalKit's view takes being asked to display for a frame wanted; a frame shown isn't that) */
        if ([owner respondsToSelector:@selector(_finchLayerChanged)])
            [(id)owner _finchLayerChanged];
        else
            [owner setNeedsDisplayInRect:[owner bounds]];
        if (objc_getAssociatedObject(owner, &in_transition_key) || [root animationForKey:kCATransition])
            transition_changed(owner);
    } else if (getenv("FINCH_TRACE_DISPLAY"))
        fprintf(stderr, "display: layer %p changed outside a view's tree (root %p, owner %p)\n", layer, root, owner);
}

/* Whether a tree of layers is on the screen, where its animations play. */
static BOOL
layer_is_shown(CALayer *root)
{
    NSView *owner = objc_getAssociatedObject(root, &layer_owner_key);
    return owner && [owner layer] == root && [[owner window] isVisible];
}

void
FinchViewInstallLayerHook(void)
{
    extern BOOL (*FinchCALayerIsShown)(CALayer *) __attribute__((weak_import));
    if (&FinchCALayerIsShown && !FinchCALayerIsShown)
        FinchCALayerIsShown = layer_is_shown;
    extern void (*FinchCALayerDidChange)(CALayer *) __attribute__((weak_import));
    if (&FinchCALayerDidChange && !FinchCALayerDidChange)
        FinchCALayerDidChange = layer_changed;
    extern CGImageRef (*FinchCALayerPicture)(CALayer *, CGRect *) __attribute__((weak_import));
    if (&FinchCALayerPicture && !FinchCALayerPicture)
        FinchCALayerPicture = layer_picture;
}

/* An OpenGL context's last flushed frame for a view (NSOpenGL.m), or NULL. */
static char gl_image_key;

CGImageRef
FinchViewOpenGLImage(NSView *view)
{
    return (CGImageRef)objc_getAssociatedObject(view, &gl_image_key);
}

/* (whether a view is in the middle of drawing: an OpenGL flush then needs no redisplay) */
BOOL
FinchViewIsBeingDrawn(NSView *view)
{
    return being_drawn && [being_drawn objectForKey:view] != nil;
}

void
FinchViewSetOpenGLImage(NSView *view, CGImageRef image)
{
    objc_setAssociatedObject(view, &gl_image_key, (id)image, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

/* Whether the context's surface is ordered below the window's drawing (its surface order
   -1); otherwise, as on macOS, it shows above everything else in the window. */
static char gl_below_key;

void
FinchViewSetOpenGLBelow(NSView *view, BOOL below)
{
    objc_setAssociatedObject(view, &gl_below_key, below ? @YES : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

/* A view's GL frame where it shows (in the view's coordinates, clipped to what's visible
   of it), drawn once the rest of the tree is. */
typedef struct {
    NSView *view;
    CGAffineTransform base;
    NSRect visible;
} GLSurface;

static NSMutableData *gl_pending;  /* GLSurface, for the tree being drawn */

static void
draw_gl_image(NSView *view, CGContextRef cg, CGAffineTransform base, NSRect visible, BOOL inline_)
{
    CGImageRef gl = FinchViewOpenGLImage(view);
    if (!gl)
        return;
    NSRect bounds = [view bounds];
    CGContextSaveGState(cg);
    if (!inline_) {
        CGContextConcatCTM(cg, base);
        CGContextClipToRect(cg, NSRectToCGRect(visible));
    }
    if ([view isFlipped]) {
        CGContextTranslateCTM(cg, 0, NSMinY(bounds) + NSMaxY(bounds));
        CGContextScaleCTM(cg, 1, -1);
    }
    /* an opaque frame replaces what's under it; one with alpha shows it through */
    CGImageAlphaInfo a = CGImageGetAlphaInfo(gl);
    BOOL opaque = a == kCGImageAlphaNone || a == kCGImageAlphaNoneSkipFirst || a == kCGImageAlphaNoneSkipLast;
    CGContextSetBlendMode(cg, opaque ? kCGBlendModeCopy : kCGBlendModeNormal);
    CGContextDrawImage(cg, NSRectToCGRect(bounds), gl);
    CGContextRestoreGState(cg);
}

static void draw_view_now(NSView *view, CGContextRef cg, NSRect rect, CGAffineTransform base);

/* A class that overrides AppKit's own drawing pass (WebKit's page view, which draws its subviews itself) is
   asked by it, and comes back to draw here. */
static struct {
    NSView *view;
    CGContextRef cg;
    CGAffineTransform base;
} drawing_pass;

static void
draw_view(NSView *view, CGContextRef cg, NSRect rect, CGAffineTransform base)
{
    if (view == left_out)
        return;
    static IMP own;
    SEL pass = @selector(_recursiveDisplayRectIfNeededIgnoringOpacity:isVisibleRect:rectIsVisibleRectForView:topView:);
    if (!own)
        own = class_getMethodImplementation([NSView class], pass);
    if (class_getMethodImplementation(object_getClass(view), pass) == own) {
        draw_view_now(view, cg, rect, base);
        return;
    }
    [view viewWillDraw];
    drawing_pass.view = view, drawing_pass.cg = cg, drawing_pass.base = base;
    [view _recursiveDisplayRectIfNeededIgnoringOpacity:rect isVisibleRect:YES rectIsVisibleRectForView:view topView:NO];
    drawing_pass.view = nil;
}

@implementation NSView (FinchDrawingPass)

- (void)_recursiveDisplayRectIfNeededIgnoringOpacity:(NSRect)rect isVisibleRect:(BOOL)isVisibleRect
                            rectIsVisibleRectForView:(NSView *)visibleView topView:(BOOL)topView
{
    if (drawing_pass.view != self) {
        [self displayRectIgnoringOpacity:rect];
        return;
    }
    drawing_pass.view = nil;
    draw_view_now(self, drawing_pass.cg, rect, drawing_pass.base);
}

- (void)_recursiveDisplayAllDirtyWithLockFocus:(BOOL)needsLockFocus visRect:(NSRect)rect { [self displayRectIgnoringOpacity:rect]; }

- (void)_recursive:(BOOL)recursive displayRectIgnoringOpacity:(NSRect)rect inContext:(NSGraphicsContext *)context
    stopAtLayerBackedViews:(BOOL)stop
{
    [self displayRectIgnoringOpacity:rect inContext:context];
}

@end

static void draw_view_plainly(NSView *view, CGContextRef cg, NSRect rect, CGAffineTransform base);

/* (QuartzCore's CAFilterDrawing.m) */
extern void FinchCADrawFiltered(CGContextRef cg, NSArray *filters, id compositing, CGFloat alpha,
                                void (^draw)(CGContextRef)) __attribute__((weak_import));
extern CGFloat FinchCAFiltersOutset(NSArray *filters) __attribute__((weak_import));

static char content_filters_key, background_filters_key, compositing_filter_key, shadow_key;

static void
draw_view_now(NSView *view, CGContextRef cg, NSRect rect, CGAffineTransform base)
{
    if (!draw_view_in_transition(view, cg, rect, base))
        draw_view_changed(view, cg, rect, base);
}

/* A view and its subviews: as one picture, when the view has content filters, a compositing
   filter or a shadow. */
static void
draw_view_changed(NSView *view, CGContextRef cg, NSRect rect, CGAffineTransform base)
{
    NSArray *filters = objc_getAssociatedObject(view, &content_filters_key);
    id compositing = objc_getAssociatedObject(view, &compositing_filter_key);
    NSShadow *shadow = objc_getAssociatedObject(view, &shadow_key);
    if ([view isHidden] && !FinchViewShown(view, @"hidden"))
        return;
    if (shadow) {
        CGSize offset = [shadow shadowOffset];
        CGColorRef color = [[shadow shadowColor] CGColor];
        /* a shadow is given in device space, whatever the matrix; the superview's axes place it */
        CGAffineTransform toDevice = CGContextGetUserSpaceToDeviceSpaceTransform(cg), ctm = CGContextGetCTM(cg);
        CGAffineTransform t = CGAffineTransformConcat(base, toDevice);
        CGFloat scale = sqrt(fabs(t.a * t.d - t.b * t.c));
        if ([view isFlipped] != [[view superview] isFlipped])
            offset.height = -offset.height;
        CGSize device = CGSizeApplyAffineTransform(offset, t);
        /* (a bitmap's device space runs down here, a shadow's offset up) */
        if ((toDevice.a * toDevice.d - toDevice.b * toDevice.c) * (ctm.a * ctm.d - ctm.b * ctm.c) < 0)
            device.height = -device.height;
        CGContextSaveGState(cg);
        CGContextSetShadowWithColor(cg, device, [shadow shadowBlurRadius] * 2 * scale, color);
        CGContextBeginTransparencyLayer(cg, NULL);
    }
    if (([filters count] || compositing) && &FinchCADrawFiltered) {
        CGFloat reach = FinchCAFiltersOutset(filters);
        NSRect wider = NSInsetRect(rect, -reach, -reach);
        FinchCADrawFiltered(cg, filters, compositing, 1, ^(CGContextRef c) { draw_view_plainly(view, c, wider, base); });
    } else {
        draw_view_plainly(view, cg, rect, base);
    }
    if (shadow) {
        CGContextEndTransparencyLayer(cg);
        CGContextRestoreGState(cg);
    }
}

/* A view's own drawing, without its subviews: `asked` of it, showing in `shown`. */
static void
draw_view_itself(NSView *view, CGContextRef cg, NSRect asked, NSRect shown, BOOL clips, CGAffineTransform own)
{
    [view viewWillDraw];
    CGContextSaveGState(cg);
    CGContextConcatCTM(cg, own);
    if (clips)
        CGContextClipToRect(cg, NSRectToCGRect([view bounds]));
    CGContextClipToRect(cg, NSRectToCGRect(shown));
    NSGraphicsContext *gc = [NSGraphicsContext graphicsContextWithCGContext:cg flipped:[view isFlipped]];
    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext:gc];
    if (!being_drawn)
        being_drawn = [[NSMapTable mapTableWithKeyOptions:NSPointerFunctionsOpaqueMemory |
                                                          NSPointerFunctionsOpaquePersonality
                                             valueOptions:NSPointerFunctionsStrongMemory] retain];
    [being_drawn setObject:[NSValue valueWithRect:asked] forKey:view];
    /* as Apple's, a view draws in its effective appearance (system colours resolve in it) */
    Class appearanceClass = FINCH_CLASS(NSAppearance);
    NSAppearance *savedAppearance = [[appearanceClass currentDrawingAppearance] retain];
    [appearanceClass setCurrentAppearance:[view effectiveAppearance]];
    @try {
        /* (an OpenGL view makes its context current first: NSOpenGL.m) */
        if ([view respondsToSelector:@selector(_finchPrepareToDraw)])
            [(id)view _finchPrepareToDraw];
        /* (a layer-backed view that updates its layer does that instead of drawing, as Apple's) */
        if ([view layer] && [view wantsUpdateLayer])
            [view updateLayer];
        else
            [view drawRect:asked];
        /* what an OpenGL context last flushed for the view: over the whole window's drawing
           (after the tree), or over just its own when ordered below */
        if (FinchViewOpenGLImage(view)) {
            if (objc_getAssociatedObject(view, &gl_below_key) || !gl_pending) {
                draw_gl_image(view, cg, own, shown, YES);
            } else {
                GLSurface g = {view, own, shown};
                [view retain];
                [gl_pending appendBytes:&g length:sizeof g];
            }
        }
    } @finally {
        [appearanceClass setCurrentAppearance:savedAppearance];
        [savedAppearance release];
        [being_drawn removeObjectForKey:view];
        [NSGraphicsContext restoreGraphicsState];
        CGContextRestoreGState(cg);
    }
    if (!picturing)
        [view setNeedsDisplay:NO];
    render_layer(view, cg, shown, own);
}

static void
draw_view_plainly(NSView *view, CGContextRef cg, NSRect rect, CGAffineTransform base)
{
    NSNumber *shownAlpha = FinchViewShown(view, @"alphaValue"), *fade = FinchViewShown(view, @"hidden");
    if ([view isHidden] && !fade)
        return;
    CGFloat alpha = (shownAlpha ? [shownAlpha doubleValue] : [view alphaValue]) * (fade ? [fade doubleValue] : 1);
    if (alpha <= 0)
        return;
    NSRect bounds = [view bounds];
    /* a view that doesn't clip to its bounds draws its subviews (and itself) beyond them */
    BOOL clips = [view clipsToBounds];
    /* on its way to another size, its own drawing is stretched, and its subviews' isn't */
    NSRect extent = bounds;
    CGAffineTransform own = base;
    NSValue *size = FinchViewShown(view, @"frameSize");
    NSSize full = [view frame].size;
    if (size && full.width > 0 && full.height > 0) {
        CGFloat sx = [size sizeValue].width / full.width, sy = [size sizeValue].height / full.height;
        extent.size.width *= sx, extent.size.height *= sy;
        own = CGAffineTransformTranslate(own, bounds.origin.x, bounds.origin.y);
        own = CGAffineTransformScale(own, sx, sy);
        own = CGAffineTransformTranslate(own, -bounds.origin.x, -bounds.origin.y);
    }
    if (size)
        clips = YES;
    NSRect inner = clips ? NSIntersectionRect(rect, extent) : rect;
    if (NSIsEmptyRect(inner) && clips)
        return;
    NSRect r = size ? bounds : inner;
    /* what the view is asked to draw: some of its bounds, though what it draws beyond them shows. (macOS passes the
       whole area, so that a view that fills it paints over its neighbours.) */
    NSRect asked = clips ? r : NSIntersectionRect(r, bounds);
    BOOL draws = clips || !NSIsEmptyRect(asked);
    if (!draws && !NSIsEmptyRect(bounds) && ([view layer] || NSIntersectsRect(r, NSInsetRect(bounds, -DRAWS_BEYOND, -DRAWS_BEYOND)))) {
        asked = bounds;
        draws = YES;
    }
    /* a view with a mask (its maskView) is drawn apart, then the mask's alpha is applied */
    NSView *mask = [view maskView];
    BOOL layered = alpha < 1 || mask;
    if (layered) {
        CGContextSaveGState(cg);
        CGContextSetAlpha(cg, alpha);
        CGContextBeginTransparencyLayer(cg, NULL);
    }
    if (draws)
        draw_view_itself(view, cg, asked, r, clips, own);
    for (NSView *sub in [view subviews]) {
        NSRect inSub = [sub convertRect:inner fromView:view];
        CGAffineTransform t = CGAffineTransformConcat(FinchViewToBase(sub), CGAffineTransformInvert(FinchViewToBase(view)));
        if (FinchViewShown(sub, @"frameOrigin") || FinchViewShown(sub, @"frameSize")) {
            /* by where the corner that its bounds' origin is at shows */
            NSRect f = [sub frame], now = shown_frame(sub);
            CGFloat dy = [sub isFlipped] == [view isFlipped] ? NSMinY(now) - NSMinY(f) : NSMaxY(now) - NSMaxY(f);
            t = CGAffineTransformConcat(t, CGAffineTransformMakeTranslation(NSMinX(now) - NSMinX(f), dy));
            inSub = NSRectFromCGRect(CGRectApplyAffineTransform(NSRectToCGRect(inner), CGAffineTransformInvert(t)));
        }
        t = CGAffineTransformConcat(t, base);
        draw_view(sub, cg, inSub, t);
    }
    if (mask) {
        /* the mask in the view's space (its frame in the view's bounds), kept where it's opaque */
        NSRect frame = [mask frame], mb = [mask bounds];
        CGAffineTransform local = CGAffineTransformMakeTranslation(frame.origin.x - bounds.origin.x,
                                                                   frame.origin.y - bounds.origin.y);
        if ([mask isFlipped] != [view isFlipped])
            local = CGAffineTransformConcat(CGAffineTransformConcat(CGAffineTransformMakeScale(1, -1),
                                                                    CGAffineTransformMakeTranslation(0, frame.size.height)),
                                            local);
        local = CGAffineTransformConcat(CGAffineTransformMakeTranslation(-mb.origin.x, -mb.origin.y), local);
        CGContextSaveGState(cg);
        CGContextSetBlendMode(cg, kCGBlendModeDestinationIn);
        CGContextBeginTransparencyLayer(cg, NULL);
        draw_view(mask, cg, mb, CGAffineTransformConcat(local, base));
        CGContextEndTransparencyLayer(cg);
        CGContextRestoreGState(cg);
    }
    if (layered) {
        CGContextEndTransparencyLayer(cg);
        CGContextRestoreGState(cg);
    }
}

/*
 * Draw a view and its subviews into cg, whose CTM maps the view's
 * coordinates (or, with inViewSpace NO, the window's) to the device.
 */
void
FinchViewDrawTree(NSView *view, CGContextRef cg, NSRect rect, BOOL inViewSpace)
{
    if (!cg)
        return;
    CGAffineTransform base = inViewSpace ? CGAffineTransformIdentity : FinchViewToBase(view);
    NSMutableData *outer = gl_pending;
    gl_pending = [[NSMutableData alloc] init];
    @try {
        draw_view(view, cg, rect, base);
        const GLSurface *g = gl_pending.bytes;
        for (NSUInteger i = 0; i < gl_pending.length / sizeof *g; i++)
            draw_gl_image(g[i].view, cg, g[i].base, g[i].visible, NO);
    } @finally {
        const GLSurface *g = gl_pending.bytes;
        for (NSUInteger i = 0; i < gl_pending.length / sizeof *g; i++)
            [g[i].view release];
        [gl_pending release];
        gl_pending = outer;
    }
}

const CGFloat NSViewNoIntrinsicMetric = -1;

#pragma mark - Drag types

/* The pasteboard types a view (or window) accepts in a drag. Finch has no drag and drop
   between apps yet; within an app, NSDraggingSession.m finds destinations by these. */
static char dragged_types_key;

@implementation NSView (FinchDraggedTypes)

- (void)registerForDraggedTypes:(NSArray<NSPasteboardType> *)newTypes
{
    NSMutableArray *types = [NSMutableArray arrayWithArray:[self registeredDraggedTypes]];
    for (NSPasteboardType t in newTypes)
        if (![types containsObject:t])
            [types addObject:t];
    objc_setAssociatedObject(self, &dragged_types_key, types, OBJC_ASSOCIATION_COPY_NONATOMIC);
}

- (void)unregisterDraggedTypes
{
    objc_setAssociatedObject(self, &dragged_types_key, nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
}

- (NSArray<NSPasteboardType> *)registeredDraggedTypes
{
    return objc_getAssociatedObject(self, &dragged_types_key) ?: @[];
}

/* What a destination answers unless it says otherwise: nothing is taken. */
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info { return NSDragOperationNone; }
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)info { return NSDragOperationNone; }
- (void)draggingExited:(id<NSDraggingInfo>)info {}
- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)info { return YES; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)info { return NO; }
- (void)concludeDragOperation:(id<NSDraggingInfo>)info {}

@end

@implementation NSWindow (FinchDraggedTypes)

- (void)registerForDraggedTypes:(NSArray<NSPasteboardType> *)newTypes
{
    NSMutableArray *types = [NSMutableArray arrayWithArray:objc_getAssociatedObject(self, &dragged_types_key) ?: @[]];
    for (NSPasteboardType t in newTypes)
        if (![types containsObject:t])
            [types addObject:t];
    objc_setAssociatedObject(self, &dragged_types_key, types, OBJC_ASSOCIATION_COPY_NONATOMIC);
}

- (void)unregisterDraggedTypes
{
    objc_setAssociatedObject(self, &dragged_types_key, nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
}

- (NSArray<NSPasteboardType> *)_finchRegisteredDraggedTypes
{
    return objc_getAssociatedObject(self, &dragged_types_key) ?: @[];
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info { return NSDragOperationNone; }
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)info { return NSDragOperationNone; }
- (void)draggingExited:(id<NSDraggingInfo>)info {}
- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)info { return YES; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)info { return NO; }
- (void)concludeDragOperation:(id<NSDraggingInfo>)info {}
- (void)draggingEnded:(id<NSDraggingInfo>)info {}
- (BOOL)wantsPeriodicDraggingUpdates { return YES; }
- (void)updateDraggingItemsForDrag:(id<NSDraggingInfo>)info {}

@end

#pragma mark - More of what apps call

@implementation NSView (FinchMoreCalls)

/* Whether the find indicator is drawing the view's content into itself just now. */
- (BOOL)isDrawingFindIndicator
{
    Class indicator = NSClassFromString(@"NSFindIndicator");
    return [indicator respondsToSelector:@selector(isDrawing)] && ((BOOL(*)(id, SEL))objc_msgSend)(indicator, @selector(isDrawing));
}

/* Rects that needed display move with content scrolled by delta. */
- (void)translateRectsNeedingDisplayInRect:(NSRect)clipRect by:(NSSize)delta
{
    [self setNeedsDisplayInRect:NSOffsetRect(clipRect, delta.width, delta.height)];
}

/* Look Up: Finch has no dictionary panel yet. */
- (void)showDefinitionForAttributedString:(NSAttributedString *)attrString atPoint:(NSPoint)textBaselineOrigin {}
- (void)showDefinitionForAttributedString:(NSAttributedString *)attrString range:(NSRange)targetRange
                                  options:(NSDictionary *)options
                   baselineOriginProvider:(NSPoint (^)(NSRange adjustedRange))originProvider {}

/* (dragging: NSDraggingSession.m) */

@end

#pragma mark - Focus ring, touches, compositing

static char focus_ring_key, touch_types_key, compositing_key;

@implementation NSView (FinchViewProperties)

/* (as Apple's: views draw exterior rings by default, and a view's own type is the
   default until set) */
+ (NSFocusRingType)defaultFocusRingType { return NSFocusRingTypeExterior; }

- (NSFocusRingType)focusRingType
{
    NSNumber *v = objc_getAssociatedObject(self, &focus_ring_key);
    return v ? (NSFocusRingType)[v unsignedIntegerValue] : NSFocusRingTypeDefault;
}

- (void)setFocusRingType:(NSFocusRingType)type
{
    objc_setAssociatedObject(self, &focus_ring_key, @(type), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

/* Touch types the view takes from a trackpad (Finch has no direct touch: indirect only). */
- (NSTouchTypeMask)allowedTouchTypes
{
    NSNumber *v = objc_getAssociatedObject(self, &touch_types_key);
    return v ? (NSTouchTypeMask)[v unsignedIntegerValue] : NSTouchTypeMaskIndirect;
}

- (void)setAllowedTouchTypes:(NSTouchTypeMask)types
{
    objc_setAssociatedObject(self, &touch_types_key, @(types), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

/* How the view's drawing combines with what's under it (private): kept, drawn source-over. */
- (NSCompositingOperation)compositingOperation
{
    NSNumber *v = objc_getAssociatedObject(self, &compositing_key);
    return v ? (NSCompositingOperation)[v unsignedIntegerValue] : NSCompositingOperationSourceOver;
}

- (void)setCompositingOperation:(NSCompositingOperation)op
{
    objc_setAssociatedObject(self, &compositing_key, @(op), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

/* Filters over the view and its subviews, how the result combines with what's under it, and
   its shadow: applied where the tree is drawn (draw_view). Filters of what's behind the view
   are kept, and change nothing. */
- (NSArray *)contentFilters { return objc_getAssociatedObject(self, &content_filters_key) ?: @[]; }
- (void)setContentFilters:(NSArray *)filters
{
    if (![filters count] && !objc_getAssociatedObject(self, &content_filters_key))
        return;
    objc_setAssociatedObject(self, &content_filters_key, [filters count] ? filters : nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
    [self setNeedsDisplay:YES];
}

- (NSArray *)backgroundFilters { return objc_getAssociatedObject(self, &background_filters_key) ?: @[]; }
- (void)setBackgroundFilters:(NSArray *)filters
{
    objc_setAssociatedObject(self, &background_filters_key, filters, OBJC_ASSOCIATION_COPY_NONATOMIC);
}

- (id)compositingFilter { return objc_getAssociatedObject(self, &compositing_filter_key); }
- (void)setCompositingFilter:(id)filter
{
    if (filter == [self compositingFilter])
        return;
    objc_setAssociatedObject(self, &compositing_filter_key, filter, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [self setNeedsDisplay:YES];
}

- (NSShadow *)shadow { return objc_getAssociatedObject(self, &shadow_key); }
- (void)setShadow:(NSShadow *)shadow
{
    if (shadow == [self shadow])
        return;
    objc_setAssociatedObject(self, &shadow_key, shadow, OBJC_ASSOCIATION_COPY_NONATOMIC);
    [self setNeedsDisplay:YES];
}

- (CGFloat)backingScaleFactor { return [self window] ? [[self window] backingScaleFactor] : [[NSScreen mainScreen] backingScaleFactor]; }


@end
