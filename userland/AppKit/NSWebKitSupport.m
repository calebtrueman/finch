/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Small parts of AppKit that WebKit draws and edits with: controls drawn by CoreUI's names for them,
 * the focus ring's style, menu and list box backgrounds, and a few classes and names.
 */
#import "AppKit_Finch.h"
#import "FinchTheme.h"
#import "NSControl_Finch.h"
#import "NSMenu_Finch.h"
#import "NSView_Finch.h"

#define EXPORT __attribute__((visibility("default")))

EXPORT NSString *const NSPopUpMenuPopupButtonBounds = @"NSPopUpMenuPopupButtonBounds";
EXPORT NSString *const NSPopUpMenuPopupButtonLabelOffset = @"NSPopUpMenuPopupButtonLabelOffset";
EXPORT NSString *const NSPopUpMenuPopupButtonSize = @"NSPopUpMenuPopupButtonSize";
EXPORT NSString *const NSPopUpMenuPopupButtonWidget = @"NSPopUpMenuPopupButtonWidget";
EXPORT NSString *NSTextCheckingInsertionPointKey = @"InsertionPoint";
EXPORT NSString *const NSTextCompletionAttributeName = @"NSTextCompletion";
EXPORT NSString *const NSTextInsertionUndoableAttributeName = @"NSTextInsertionUndoable";
EXPORT NSString *const NSTouchBarDidExitCustomization = @"NSTouchBarDidExitCustomization";
EXPORT NSString *const NSTouchBarWillEnterCustomization = @"NSTouchBarWillEnterCustomization";
EXPORT NSString *const NSWindowWillOrderOffScreenNotification = @"NSWindowWillOrderOffScreenNotification";

/* A system framework's folder, by its full name ("Quartz.framework"). */
EXPORT NSString *
_NSPathForSystemFramework(NSString *framework)
{
    NSString *path = [@"/System/Library/Frameworks" stringByAppendingPathComponent:framework ?: @""];
    return framework.length && [[NSFileManager defaultManager] fileExistsAtPath:path] ? path : nil;
}

/* MARK: - Backgrounds and the focus ring */

/* A focus ring's style, for CGStyleCreateFocusRingWithColor: as it ends up, since Finch's rings don't grow in. */
typedef struct {
    unsigned int version;
    int tint, ordering;
    CGFloat alpha, radius, threshold;
    CGRect bounds;
    int accumulate;
} FocusRingStyle;

EXPORT BOOL
NSInitializeCGFocusRingStyleForTime(NSFocusRingPlacement placement, FocusRingStyle *style, NSTimeInterval time)
{
    *style = (FocusRingStyle){0, 0, (int)placement, 0.5, 3.00439, 0.15, CGRectZero, 0};
    return NO;
}

EXPORT void
NSDrawMenuBackground(NSRect bounds, NSRect clip, NSUInteger flags)
{
    [NSGraphicsContext saveGraphicsState];
    if (!NSIsEmptyRect(clip))
        NSRectClip(clip);
    [[NSColor windowBackgroundColor] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:bounds xRadius:FinchThemeIsClassic() ? 6 : 2 yRadius:FinchThemeIsClassic() ? 6 : 2] fill];
    [NSGraphicsContext restoreGraphicsState];
}

/* The field of a list box or a text area: a filled rectangle with a hairline round it. */
EXPORT void
_NSDrawCarbonThemeListBox(NSRect rect, BOOL enabled, BOOL flipped, BOOL textured)
{
    [[NSColor textBackgroundColor] setFill];
    NSRectFill(rect);
    [FinchDisabled(FinchControlStroke(), enabled) setFill];
    NSFrameRect(rect);
}

/* MARK: - Controls by CoreUI's names */

@interface NSStepperCell (FinchDrawing)
- (void)_finchSetPressed:(int)half;
@end

@interface FinchFlippedView : NSView
@end
@implementation FinchFlippedView
- (BOOL)isFlipped { return YES; }
@end

@implementation NSAppearance (FinchCoreUI)

/*
 * Draws a control in its state, by a dictionary of CoreUI's keys (their values here are the constants
 * in userland/CoreUI/CUIWidgets.c). A widget this doesn't know draws nothing.
 */
- (void)_drawInRect:(NSRect)rect context:(CGContextRef)context options:(NSDictionary *)options
{
    NSString *widget = options[@"widget"], *state = options[@"state"], *size = options[@"size"];
    BOOL enabled = ![state isEqual:@"disabled"], pressed = [state isEqual:@"pressed"];
    double value = [options[@"value"] doubleValue];
    BOOL rtl = [options[@"kCUIUserInterfaceLayoutDirectionKey"] isEqual:@"kCUIUserInterfaceLayoutDirectionRightToLeft"];
    BOOL inactive = [options[@"kCUIPresentationStateKey"] isEqual:@"kCUIPresentationStateInactive"];
    BOOL small = [size isEqual:@"small"] || [size isEqual:@"mini"];
    if (!widget || !context || NSIsEmptyRect(rect))
        return;
    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithCGContext:context flipped:YES]];
    CGContextSaveGState(context);
    [self performAsCurrentDrawingAppearance:^{
        NSColor *accent = inactive ? [NSColor colorWithWhite:0.6 alpha:1] : FinchAccentColor();
        CGFloat h = NSHeight(rect);
        if ([widget isEqual:@"kCUIWidgetProgressBar"] || [widget isEqual:@"kCUIWidgetIndeterminateBar"]) {
            CGFloat thick = MIN(h, small ? 4 : 6);
            NSRect track = NSMakeRect(NSMinX(rect), floor(NSMidY(rect) - thick / 2), NSWidth(rect), thick), fill = track;
            FinchDrawBezel(track, thick / 2, [NSColor colorWithSRGBRed:0.86 green:0.87 blue:0.89 alpha:1], nil);
            if ([widget isEqual:@"kCUIWidgetIndeterminateBar"]) {
                /* a band a third of the track, there and back every two seconds */
                double t = fmod([options[@"animend"] doubleValue] - [options[@"animstart"] doubleValue], 2);
                fill.size.width /= 3;
                fill.origin.x += (NSWidth(track) - NSWidth(fill)) * (t < 1 ? t : 2 - t);
            } else {
                fill.size.width = round(NSWidth(track) * MAX(0, MIN(1, value)));
                if (rtl)
                    fill.origin.x = NSMaxX(track) - NSWidth(fill);
            }
            if (NSWidth(fill) > 0)
                FinchDrawBezel(fill, thick / 2, accent, nil);
        } else if ([widget isEqual:@"littlearrows"]) {
            NSStepperCell *cell = [[[NSStepperCell alloc] init] autorelease];
            FinchFlippedView *view = [[[FinchFlippedView alloc] initWithFrame:NSZeroRect] autorelease];
            cell.controlSize = [size isEqual:@"mini"] ? NSControlSizeMini : small ? NSControlSizeSmall : NSControlSizeRegular;
            cell.enabled = enabled;
            [cell _finchSetPressed:pressed ? (value > 0 ? 1 : -1) : 0];
            [cell drawWithFrame:rect inView:view];
        } else if ([widget isEqual:@"combobox"]) {
            /* the button at the end, with an arrow down */
            NSRect button = NSMakeRect(rtl ? NSMinX(rect) + 3 : NSMaxX(rect) - h, NSMinY(rect) + 1, h - 3, h - 3);
            FinchDrawBezel(button, 4, FinchDisabled(pressed ? [accent shadowWithLevel:0.2] : accent, enabled), nil);
            NSBezierPath *arrow = [NSBezierPath bezierPath];
            CGFloat w = NSWidth(button) * 0.4;
            [arrow moveToPoint:NSMakePoint(NSMidX(button) - w / 2, NSMidY(button) + w / 4)];
            [arrow lineToPoint:NSMakePoint(NSMidX(button), NSMidY(button) - w / 4)];
            [arrow lineToPoint:NSMakePoint(NSMidX(button) + w / 2, NSMidY(button) + w / 4)];
            arrow.lineWidth = 1.5;
            [[NSColor whiteColor] setStroke];
            [arrow stroke];
        } else if ([widget isEqual:@"kCUIWidgetSwitchFill"]) {
            NSColor *fill = value > 0 ? accent : [NSColor colorWithWhite:0.68 alpha:1];
            FinchDrawBezel(rect, h / 2, FinchDisabled(pressed ? [fill shadowWithLevel:0.15] : fill, enabled), nil);
        } else if ([widget isEqual:@"kCUIWidgetSwitchFillMask"]) {
            FinchDrawBezel(rect, h / 2, [NSColor blackColor], nil);
        } else if ([widget isEqual:@"kCUIWidgetSwitchKnob"]) {
            NSRect knob = NSInsetRect(rect, 2, 2);
            CGFloat d = MIN(NSWidth(knob), NSHeight(knob));
            knob = NSMakeRect(NSMidX(rect) - d / 2, NSMidY(rect) - d / 2, d, d);
            [[NSColor whiteColor] setFill];
            [[NSBezierPath bezierPathWithOvalInRect:knob] fill];
        } else if ([widget isEqual:@"kCUIWidgetScrollBarTrackCorner"]) {
            [[NSColor colorWithWhite:0.98 alpha:1] setFill];
            NSRectFill(rect);
        }
        /* (Finch's switches have no border or labels of their own) */
    }];
    CGContextRestoreGState(context);
    [NSGraphicsContext restoreGraphicsState];
}

@end

/* MARK: - Accessibility */

extern AXUIElementRef _AXUIElementCreateWithRemoteToken(CFDataRef token);

/*
 * An element of this process as another would refer to it: the process, "coco" and the element's number,
 * the token Apple's have. Numbers last as long as the element.
 */
EXPORT AXUIElementRef
NSAccessibilityCreateAXUIElementRef(id element)
{
    static char key;
    static _Atomic(uint64_t) next = 1;
    if (!element)
        return NULL;
    NSNumber *number;
    @synchronized(element) {
        number = objc_getAssociatedObject(element, &key);
        if (!number) {
            number = @(next++);
            objc_setAssociatedObject(element, &key, number, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    struct {
        int32_t pid, zero, magic;
        uint32_t number[2];
    } __attribute__((packed)) token = {getpid(), 0, 'coco', {(uint32_t)number.unsignedLongLongValue, (uint32_t)(number.unsignedLongLongValue >> 32)}};
    return _AXUIElementCreateWithRemoteToken((CFDataRef)[NSData dataWithBytes:&token length:sizeof token]);
}

/* MARK: - Classes */

/* The button that appears over a picture or a selection to offer services on it. */
@interface NSServicesRolloverButtonCell : NSButtonCell
@end

@implementation NSServicesRolloverButtonCell

+ (NSServicesRolloverButtonCell *)serviceRolloverButtonCellForStyle:(NSInteger)style
{
    NSServicesRolloverButtonCell *cell = [[[self alloc] initImageCell:nil] autorelease];
    cell.bordered = NO;
    cell.image = [NSImage imageNamed:NSImageNameActionTemplate];
    cell.imagePosition = NSImageOnly;
    return cell;
}

/* At the top corner of what it's for, away from the given edge's opposite. */
- (NSRect)rectForBounds:(NSRect)bounds preferredEdge:(NSRectEdge)edge
{
    NSSize size = NSMakeSize(MIN(26, NSWidth(bounds)), MIN(26, NSHeight(bounds)));
    return NSMakeRect(edge == NSRectEdgeMinX ? NSMinX(bounds) : NSMaxX(bounds) - size.width, NSMinY(bounds), size.width, size.height);
}

@end

/* The Touch Bar items for text, for a view that edits it: the colour, the style and the alignment. */
@interface NSTextTouchBarItemController : NSObject
@property (nullable, retain) NSViewController *textListViewController;
@property BOOL usesNarrowTextStyleItem;
@end

@implementation NSTextTouchBarItemController {
    NSColorPickerTouchBarItem *_color;
    NSSegmentedControl *_style, *_alignments;
    NSMutableDictionary<NSString *, NSTouchBarItem *> *_items;
}

- (void)dealloc
{
    [_color release];
    [_style release];
    [_alignments release];
    [_items release];
    [_textListViewController release];
    [super dealloc];
}

- (NSColorPickerTouchBarItem *)colorPickerItem
{
    if (!_color)
        _color = [[NSColorPickerTouchBarItem textColorPickerWithIdentifier:NSTouchBarItemIdentifierTextColorPicker] retain];
    return _color;
}

- (NSSegmentedControl *)textStyle
{
    if (!_style)
        _style = [[NSSegmentedControl segmentedControlWithImages:@[ [NSImage imageNamed:NSImageNameTouchBarTextBoldTemplate],
                                                                    [NSImage imageNamed:NSImageNameTouchBarTextItalicTemplate],
                                                                    [NSImage imageNamed:NSImageNameTouchBarTextUnderlineTemplate] ]
                                                    trackingMode:NSSegmentSwitchTrackingSelectAny
                                                          target:nil action:NULL] retain];
    return _style;
}

- (NSSegmentedControl *)textAlignments
{
    if (!_alignments)
        _alignments = [[NSSegmentedControl segmentedControlWithImages:@[ [NSImage imageNamed:NSImageNameTouchBarTextLeftAlignTemplate],
                                                                         [NSImage imageNamed:NSImageNameTouchBarTextCenterAlignTemplate],
                                                                         [NSImage imageNamed:NSImageNameTouchBarTextRightAlignTemplate],
                                                                         [NSImage imageNamed:NSImageNameTouchBarTextJustifiedAlignTemplate] ]
                                                         trackingMode:NSSegmentSwitchTrackingSelectOne
                                                               target:nil action:NULL] retain];
    return _alignments;
}

- (NSTouchBarItem *)itemForIdentifier:(NSString *)identifier
{
    if ([identifier isEqualToString:NSTouchBarItemIdentifierTextColorPicker])
        return self.colorPickerItem;
    NSView *view = [identifier isEqualToString:NSTouchBarItemIdentifierTextStyle]       ? self.textStyle
                   : [identifier isEqualToString:NSTouchBarItemIdentifierTextAlignment] ? self.textAlignments
                   : [identifier isEqualToString:NSTouchBarItemIdentifierTextList]      ? _textListViewController.view
                                                                                        : nil;
    if (!view)
        return nil;
    if (!_items)
        _items = [NSMutableDictionary new];
    NSCustomTouchBarItem *item = (NSCustomTouchBarItem *)_items[identifier];
    if (!item) {
        item = [[[NSCustomTouchBarItem alloc] initWithIdentifier:identifier] autorelease];
        item.view = view;
        _items[identifier] = item;
    }
    return item;
}

@end

/* MARK: - Views and windows */

@implementation NSView (FinchWebKit)

static const char draws_descendants;

/* Whether the view draws the views in it itself. */
- (void)_setDrawsOwnDescendants:(BOOL)flag
{
    objc_setAssociatedObject(self, &draws_descendants, flag ? @YES : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

- (BOOL)_drawnByAncestor
{
    for (NSView *v = [self superview]; v; v = [v superview])
        if (objc_getAssociatedObject(v, &draws_descendants))
            return YES;
    return NO;
}

/* The deepest view at a point (in the superview's coordinates) that takes one of these types, or is in one that does. */
- (NSView *)_hitTest:(NSPoint *)point dragTypes:(NSSet *)types
{
    for (NSView *v = [self hitTest:*point]; v; v = [v superview]) {
        if ([types intersectsSet:[NSSet setWithArray:[v registeredDraggedTypes]]])
            return v;
        if (v == self)
            break;
    }
    return nil;
}

- (void)_windowChangedKeyState
{
    for (NSView *v in [self subviews])
        [v _windowChangedKeyState];
}

- (NSView *)_findLastViewInKeyViewLoop
{
    NSView *last = self;
    for (NSView *v = [self nextKeyView]; v && v != self && [v isDescendantOfView:self]; v = [v nextKeyView])
        last = v;
    return last;
}

/* (Finch's views have no graphics states of their own to go stale) */
- (void)_invalidateGStatesForTree {}

- (NSTrackingRectTag)_addTrackingRect:(NSRect)rect owner:(id)owner userData:(void *)data assumeInside:(BOOL)inside
                       useTrackingNum:(NSTrackingRectTag)tag
{
    return [self addTrackingRect:rect owner:owner userData:data assumeInside:inside];
}

@end

@implementation NSResponder (FinchWebKit)
/* (mouse and flag events reach their views whether or not anyone hears of them by notification) */
- (void)_setShouldPostEventNotifications:(BOOL)flag {}
/* Whether a key that is a command is wanted as a key press all the same. */
- (BOOL)_wantsKeyDownForEvent:(NSEvent *)event { return NO; }
@end

@implementation NSWindow (FinchWebKit)
- (BOOL)_hasKeyAppearance { return [self isKeyWindow]; }
- (BOOL)hasKeyAppearance { return [self _hasKeyAppearance]; }
/* (Finch's views have no cursor rects yet: a view sets the cursor as the pointer moves over it) */
- (void)_setCursorForMouseLocation:(NSPoint)point {}
/* (drawing waits for the display's turn either way) */
- (void)_disableDelayedWindowDisplay {}
- (void)_enableDelayedWindowDisplay {}
- (void)_enableScreenUpdatesIfNeeded {}
- (NSInteger)_childWindowOrderingPriority { return 0; }

static const char force_active;
- (void)_setForceActiveControls:(BOOL)flag
{
    objc_setAssociatedObject(self, &force_active, @(flag), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
@end

@implementation NSApplication (FinchWebKit)

- (NSCursor *)_cursorRectCursor { return nil; }

/* The next window of the app takes the keys, or the one before. */
- (void)_cycleWindowsReversed:(BOOL)reversed
{
    NSMutableArray<NSWindow *> *windows = [NSMutableArray array];
    for (NSWindow *w in [self windows])
        if ([w isVisible] && [w canBecomeKeyWindow])
            [windows addObject:w];
    NSUInteger n = [windows count], i = [self keyWindow] ? [windows indexOfObjectIdenticalTo:[self keyWindow]] : NSNotFound;
    if (n)
        [windows[i == NSNotFound ? 0 : (i + (reversed ? n - 1 : 1)) % n] makeKeyAndOrderFront:nil];
}

- (void)speakString:(NSString *)string
{
    static NSSpeechSynthesizer *voice;
    if (!voice)
        voice = [[NSSpeechSynthesizer alloc] initWithVoice:nil];
    [voice startSpeakingString:string];
}

@end

@implementation NSClipView (FinchWebKit)

- (void)_immediateScrollToPoint:(NSPoint)point { [self scrollToPoint:point]; }

/* (scrolling draws again rather than copying) */
- (BOOL)_canCopyOnScrollForDeltaX:(CGFloat)x deltaY:(CGFloat)y { return NO; }

/* Scrolls as far as the document lets it; whether that is anywhere else. (Not animated yet.) */
- (BOOL)_scrollTo:(const NSPoint *)point animate:(BOOL)animate
{
    NSPoint to = [self constrainScrollPoint:*point];
    if (NSEqualPoints(to, [self bounds].origin))
        return NO;
    [self scrollToPoint:to];
    [[self enclosingScrollView] reflectScrolledClipView:self];
    return YES;
}

@end

@implementation NSScrollView (FinchWebKit)
+ (Class)_horizontalScrollerClass { return [NSScroller class]; }
+ (Class)_verticalScrollerClass { return [NSScroller class]; }
@end

/* MARK: - Cells, menus and services */

@implementation NSButtonCell (FinchWebKit)
/* (Finch's buttons change at once) */
- (void)_setState:(NSInteger)state animated:(BOOL)animated { [self setState:state]; }
- (void)_setHighlighted:(BOOL)flag animated:(BOOL)animated { [self setHighlighted:flag]; }
- (BOOL)_stateAnimationRunning { return NO; }
- (void)_renderCurrentAnimationFrameInContext:(CGContextRef)context atLocation:(NSPoint)point {}
@end

@implementation NSSearchFieldCell (FinchWebKit)
static const char centered_look;
/* Whether an empty field's icon and placeholder sit in its middle: Finch's are always at its start. */
- (BOOL)isCenteredLook { return [objc_getAssociatedObject(self, &centered_look) boolValue]; }
- (void)setCenteredLook:(BOOL)flag { objc_setAssociatedObject(self, &centered_look, @(flag), OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
@end

/* What pops a menu up for a control that isn't AppKit's. */
@interface FinchMenuImpl : NSObject
@end

@implementation FinchMenuImpl
- (void)popUpMenu:(NSMenu *)menu atLocation:(NSPoint)location width:(CGFloat)width forView:(NSView *)view
    withSelectedItem:(NSInteger)selected withFont:(NSFont *)font withFlags:(NSUInteger)flags withOptions:(NSDictionary *)options
{
    NSMenuItem *item = selected >= 0 && selected < [menu numberOfItems] ? [menu itemAtIndex:selected] : nil;
    NSPoint p = [[view window] convertPointToScreen:[view convertPoint:location toView:nil]];
    FinchMenuPopUp(menu, item, p, view, [NSApp currentEvent], width, font, YES);
}
@end

@implementation NSMenu (FinchWebKit)

- (id)_menuImpl { return [[[FinchMenuImpl alloc] init] autorelease]; }

/* What an event opens: a context menu (1) for a right click or a Control-click, nothing (0) for another. */
+ (NSInteger)menuTypeForEvent:(NSEvent *)event
{
    NSEventType type = [event type];
    return type == NSEventTypeRightMouseDown ||
           (type == NSEventTypeLeftMouseDown && ([event modifierFlags] & NSEventModifierFlagControl)) ? 1 : 0;
}

- (BOOL)_containsItemMatchingEvent:(NSEvent *)event includingDisabledItems:(BOOL)disabled
{
    NSString *key = [event charactersIgnoringModifiers];
    NSEventModifierFlags all = NSEventModifierFlagCommand | NSEventModifierFlagOption | NSEventModifierFlagControl | NSEventModifierFlagShift;
    NSEventModifierFlags flags = [event modifierFlags] & all;
    for (NSMenuItem *item in [self itemArray]) {
        if ([[item submenu] _containsItemMatchingEvent:event includingDisabledItems:disabled])
            return YES;
        NSString *own = [item keyEquivalent];
        if (![own length] || !(disabled || [item isEnabled]))
            continue;
        /* (a capital letter is the letter with Shift) */
        BOOL capital = ![[own lowercaseString] isEqualToString:own];
        NSEventModifierFlags mask = ([item keyEquivalentModifierMask] & all) | (capital ? NSEventModifierFlagShift : 0);
        if (mask == flags && [[own lowercaseString] isEqualToString:[key lowercaseString]])
            return YES;
    }
    return NO;
}

@end

@implementation NSPasteboard (FinchWebKit)

- (NSData *)_dataWithoutConversionForType:(NSString *)type securityScoped:(BOOL)securityScoped
{
    return [[self types] containsObject:type] ? [self dataForType:type] : nil;
}

/* Clears what's there now when its time comes, if this process still runs and nothing newer replaced it. */
- (void)_setExpirationDate:(NSDate *)date
{
    NSInteger count = [self changeCount];
    NSTimeInterval wait = MAX(0, [date timeIntervalSinceNow]);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if ([self changeCount] == count)
            [self clearContents];
    });
}

@end

@implementation NSEvent (FinchWebKit)
/* (Finch's events aren't made of Carbon's) */
- (void *)_eventRef { return NULL; }
@end

@implementation NSView (FinchWebKitContext)
/* What a view is part of, such as a form (8), as far as it changes how controls look. Finch's look the same in all. */
- (NSInteger)_semanticContext { return 0; }
@end

@implementation NSAppearance (FinchWebKit)
/* Whether controls have the sizes that came with macOS 26: Finch's are the older ones. */
- (BOOL)_usesMetricsAppearance { return NO; }
@end

@implementation NSSpellChecker (FinchWebKit)
+ (BOOL)grammarCheckingEnabled { return NO; }
+ (NSColor *)correctionIndicatorUnderlineColor { return [NSColor systemBlueColor]; }
/* (nor words suggested as one types) */
+ (BOOL)isAutomaticInlineCompletionEnabled { return NO; }
- (NSTextCheckingResult *)completionCandidateFromCandidates:(NSArray<NSTextCheckingResult *> *)candidates { return nil; }
/* (there's no spell server to start) */
- (void)_preflightChosenSpellServer {}
/* Grammar isn't checked: no results, right away. */
- (NSInteger)requestGrammarCheckingOfString:(NSString *)string range:(NSRange)range language:(NSString *)language
                                    options:(NSDictionary *)options
                          completionHandler:(void (^)(NSInteger sequence, NSArray<NSTextCheckingResult *> *results))completionHandler
{
    NSInteger sequence = [NSSpellChecker uniqueSpellDocumentTag];
    if (completionHandler)
        completionHandler(sequence, @[]);
    return sequence;
}
- (BOOL)deletesAutospaceBeforeString:(NSString *)string language:(NSString *)language { return NO; }
@end

@implementation NSColor (FinchWebKit)
+ (NSColor *)containerBorderColor { return [self separatorColor]; }
@end

@implementation NSImage (FinchWebKit)
+ (NSImage *)imageWithImageRep:(NSImageRep *)rep
{
    NSImage *image = [[[self alloc] initWithSize:rep.size] autorelease];
    [image addRepresentation:rep];
    return image;
}

+ (NSImage *)imageWithPrivateSystemSymbolName:(NSString *)name accessibilityDescription:(NSString *)description
{
    return [self imageWithSystemSymbolName:name accessibilityDescription:description];
}

/* Drawing into the image at the size of a rectangle, through the hint's transform. */
- (void)lockFocusWithRect:(NSRect)rect context:(NSGraphicsContext *)context hints:(NSDictionary *)hints flipped:(BOOL)flipped
{
    [self lockFocusFlipped:flipped];
    NSAffineTransform *t = hints[NSImageHintCTM];
    if ([t isKindOfClass:[NSAffineTransform class]])
        [t concat];
}
@end

/* The bar of text styles under a window's title: Finch's text views have none yet, so no window has one. */
@interface NSWindow (FinchInspectorBar)
- (id)inspectorBar;
@end
@implementation NSWindow (FinchInspectorBar)
- (id)inspectorBar { return nil; }
@end
