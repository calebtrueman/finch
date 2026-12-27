/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * How Fieldwork's controls look in each state (docs/design/FIELDWORK.md,
 * "Controls"), and which part of which control the pointer is over. A
 * control's body is a plate of slate: outlined, with a highlight along its top
 * edge and a lip along its bottom one. Pressed, it sits flat in the surface; on, it
 * is a sage plate with an accent rule; the default button is a plate of the
 * accent. Sizes and tracking stay the cells' own: this only draws.
 */
#import "FinchLook.h"
#import "FinchTheme.h"

#pragma mark - The pointer

/* The part of a control the pointer is over: a control says which by _finchHoverPart: (0: none). */
static __weak NSView *hover_view;
static NSPoint hover_point; /* in the window */
static NSInteger hover_part;

@implementation NSView (FinchHover)
- (NSInteger)_finchHoverPart:(NSPoint)p { return 0; }
@end

void
FinchHoverMoved(NSWindow *window, NSView *view, NSPoint p)
{
    NSInteger part = 0;
    /* only where a click would act: the key window, and panels that never become it */
    if (view && ([window isKeyWindow] || ([window styleMask] & NSWindowStyleMaskNonactivatingPanel)))
        for (; view; view = [view superview])
            if ((part = [view _finchHoverPart:[view convertPoint:p fromView:nil]]))
                break;
    if (!part)
        view = nil;
    NSView *old = hover_view;
    hover_point = p;
    if (old == view && hover_part == part)
        return;
    hover_view = view;
    hover_part = part;
    [old setNeedsDisplay:YES];
    [view setNeedsDisplay:YES];
}

void
FinchHoverLeft(NSWindow *window)
{
    if ([hover_view window] == window)
        FinchHoverMoved(window, nil, NSZeroPoint);
}

BOOL
FinchIsHovered(NSView *view, NSRect rect)
{
    return view && hover_view == view && NSPointInRect([view convertPoint:hover_point fromView:nil], rect);
}

/* The keyboard goes to this control, and it says so with a ring. */
BOOL
FinchShowsFocus(NSView *view, NSFocusRingType type)
{
    NSWindow *w = [view window];
    return type != NSFocusRingTypeNone && [w isKeyWindow] && [w firstResponder] == view;
}

#pragma mark - Colours

static NSColor *
palette(NSString *name, NSColor *otherwise)
{
    return FinchThemePaletteColor(name) ?: otherwise;
}

static NSColor *
faded(NSColor *c, unsigned look)
{
    return FinchDisabled(c, !(look & FinchLookDisabled));
}

/* The outline of a mark that has no words to be known by (a box, a knob, a groove): 3:1 on slate and canvas. */
NSColor *
FinchIndicatorOutline(void)
{
    return palette(@"indicatorOutline", [NSColor secondaryLabelColor]);
}

static NSColor *
toward_ink(NSColor *c, CGFloat fraction)
{
    return [c blendedColorWithFraction:fraction ofColor:palette(@"ink", [NSColor labelColor])] ?: c;
}

/* Text on a plate of a colour the app chose: whichever of ink and paper reads better on it. */
NSColor *
FinchTextOnColor(NSColor *plate)
{
    NSColor *c = [plate colorUsingColorSpace:[NSColorSpace sRGBColorSpace]];
    if (!c)
        return FinchOnAccentColor();
    CGFloat v[3] = {[c redComponent], [c greenComponent], [c blueComponent]}, l[3];
    for (int i = 0; i < 3; i++)
        l[i] = v[i] <= 0.03928 ? v[i] / 12.92 : pow((v[i] + 0.055) / 1.055, 2.4);
    CGFloat lum = 0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2];
    return lum > 0.2 ? [NSColor colorWithSRGBRed:0x24 / 255. green:0x29 / 255. blue:0x25 / 255. alpha:1]
                     : [NSColor colorWithSRGBRed:0xfa / 255. green:0xf9 / 255. blue:0xf5 / 255. alpha:1];
}

#pragma mark - Plates

/* A strip `height` tall along the top (or the bottom) edge of a rect, as seen. */
static NSRect
edge(NSRect r, BOOL top, CGFloat height)
{
    BOOL flipped = [[NSGraphicsContext currentContext] isFlipped];
    return NSMakeRect(NSMinX(r), top == flipped ? NSMinY(r) : NSMaxY(r) - height, NSWidth(r), height);
}

void
FinchFillPart(NSRect plate, CGFloat radius, NSRect part, NSColor *color)
{
    radius = MIN(radius, MIN(NSWidth(plate), NSHeight(plate)) / 2);
    [NSGraphicsContext saveGraphicsState];
    [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(plate, 0.5, 0.5) xRadius:radius yRadius:radius] addClip];
    [color setFill];
    NSRectFillUsingOperation(part, NSCompositingOperationSourceOver);
    [NSGraphicsContext restoreGraphicsState];
}

CGFloat
FinchControlRadius(NSControlSize size)
{
    CGFloat r = FinchThemeMetric(@"controlCornerRadius", 3);
    return size == NSControlSizeMini ? MAX(1, r - 1) : r;
}

NSColor *
FinchPlateFill(unsigned look, NSColor *tint)
{
    BOOL solid = tint || (look & FinchLookPrimary);
    NSColor *fill = tint                          ? tint
                    : (look & FinchLookPrimary)   ? FinchAccentColor()
                    : (look & FinchLookOn)        ? palette(@"selection", [NSColor selectedControlColor])
                    : (look & FinchLookPressed)   ? FinchControlFill(YES)
                                                  : FinchControlFill(NO);
    if (look & FinchLookDisabled)
        return faded(fill, look);
    if (solid && (look & (FinchLookPressed | FinchLookHover)))
        return toward_ink(fill, look & FinchLookPressed ? 0.28 : 0.12);
    if ((look & FinchLookOn) && (look & FinchLookPressed))
        return toward_ink(fill, 0.1);
    return fill;
}

void
FinchDrawPlate(NSRect rect, CGFloat radius, unsigned look, NSColor *tint)
{
    NSRect r = NSInsetRect(rect, 0.5, 0.5);
    if (r.size.width <= 0 || r.size.height <= 0)
        return;
    BOOL solid = tint || (look & FinchLookPrimary);
    if (look & FinchLookDisabled)
        look &= ~(FinchLookPressed | FinchLookHover);
    radius = MIN(radius, MIN(r.size.width, r.size.height) / 2);
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius];
    [FinchPlateFill(look, tint) setFill];
    [p fill];
    NSRect in = NSInsetRect(rect, 1, 1);
    if (look & FinchLookPressed) {
        FinchFillPart(rect, radius, edge(in, YES, 1), [palette(@"controlLip", [NSColor separatorColor]) colorWithAlphaComponent:0.22]);
    } else if (!(look & FinchLookDisabled)) {
        if (!solid)
            FinchFillPart(rect, radius, edge(in, YES, 1), palette(@"edgeHighlight", [NSColor highlightColor]));
        if (!(look & FinchLookOn))
            FinchFillPart(rect, radius, edge(in, NO, 1), palette(@"controlLip", [NSColor separatorColor]));
    }
    if (look & FinchLookOn) {
        /* the rule that says "on" without colour */
        NSRect rule = edge(NSInsetRect(rect, 1, 1), NO, 2);
        FinchFillPart(rect, radius, rule, faded(FinchAccentColor(), look));
    }
    NSColor *line = solid ? toward_ink(tint ?: FinchAccentColor(), look & FinchLookHover ? 0.5 : 0.25)
                    : (look & FinchLookHover) ? palette(@"graphite", [NSColor secondaryLabelColor])
                                              : palette(@"controlOutline", FinchControlStroke());
    [faded(line, look) setStroke];
    [p setLineWidth:1];
    [p stroke];
}

/*
 * The focus ring: two points of accent around the control and a point of the
 * window's surface inside it, so it shows on the accent's own plates too. It
 * stays within `bounds`, where the control may draw.
 */
void
FinchDrawFocus(NSRect rect, CGFloat radius, NSRect bounds)
{
    NSRect outer = NSIntersectionRect(NSInsetRect(rect, -2, -2), bounds);
    if (outer.size.width <= 6 || outer.size.height <= 6)
        return;
    NSRect gap = NSInsetRect(outer, 2.5, 2.5);
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:gap xRadius:MAX(0, radius - 0.5) yRadius:MAX(0, radius - 0.5)];
    [[NSColor windowBackgroundColor] setStroke];
    [p setLineWidth:1];
    [p stroke];
    p = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(outer, 1, 1) xRadius:radius + 1 yRadius:radius + 1];
    [[NSColor keyboardFocusIndicatorColor] setStroke];
    [p setLineWidth:2];
    [p stroke];
}

#pragma mark - Marks

/* A rule between a control's parts. */
void
FinchDrawDivider(CGFloat x, NSRect plate, unsigned look)
{
    CGFloat inset = plate.size.height > 18 ? 5 : 4;
    [faded(palette(@"controlOutline", FinchControlStroke()), look) setFill];
    NSRectFillUsingOperation(NSMakeRect(round(x), NSMinY(plate) + inset, 1, NSHeight(plate) - 2 * inset),
                             NSCompositingOperationSourceOver);
}

/* A solid pointer, as on an instrument's scale; up as seen. */
void
FinchDrawPointer(NSPoint c, CGFloat width, BOOL up, NSColor *color)
{
    BOOL flipped = [[NSGraphicsContext currentContext] isFlipped];
    CGFloat h = width * 0.6, dir = up != flipped ? 1 : -1;
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p moveToPoint:NSMakePoint(c.x - width / 2, c.y - dir * h / 2)];
    [p lineToPoint:NSMakePoint(c.x + width / 2, c.y - dir * h / 2)];
    [p lineToPoint:NSMakePoint(c.x, c.y + dir * h / 2)];
    [p closePath];
    [color setFill];
    [p fill];
}

static NSRect
mark_box(NSRect box, NSControlSize size)
{
    CGFloat s = size == NSControlSizeMini ? 10 : size == NSControlSizeSmall ? 12 : 14;
    s = MIN(s, MIN(NSWidth(box), NSHeight(box)));
    return NSMakeRect(floor(NSMidX(box) - s / 2), floor(NSMidY(box) - s / 2), s, s);
}

/* An empty box or ring, or its fill while pressed. */
static void
draw_mark_body(NSBezierPath *p, unsigned look, BOOL accent)
{
    BOOL off = look & FinchLookDisabled;
    NSColor *fill = accent ? FinchAccentColor() : FinchControlFill((look & FinchLookPressed) && !off);
    if (accent && !off && (look & (FinchLookPressed | FinchLookHover)))
        fill = toward_ink(fill, look & FinchLookPressed ? 0.28 : 0.12);
    [faded(fill, look) setFill];
    [p fill];
    if (accent)
        return;
    BOOL lit = !off && (look & (FinchLookHover | FinchLookOn));
    NSColor *line = (look & FinchLookOn) ? (off || !(look & FinchLookHover) ? FinchAccentColor() : toward_ink(FinchAccentColor(), 0.6)) : lit ? [NSColor labelColor] : FinchIndicatorOutline();
    [faded(line, look) setStroke];
    [p stroke];
}

NSRect
FinchDrawCheckMark(NSRect box, NSControlSize size, NSControlStateValue state, unsigned look)
{
    NSRect g = mark_box(box, size);
    BOOL on = state != NSControlStateValueOff;
    CGFloat s = NSWidth(g), x = NSMinX(g), y = NSMinY(g);
    NSBezierPath *body = [NSBezierPath bezierPathWithRoundedRect:on ? g : NSInsetRect(g, 0.5, 0.5) xRadius:2 yRadius:2];
    draw_mark_body(body, look & ~FinchLookOn, on);
    if (!on)
        return g;
    [faded(FinchOnAccentColor(), look) set];
    if (state == NSControlStateValueMixed) {
        NSRectFillUsingOperation(NSMakeRect(x + 3, y + s / 2 - 1, s - 6, 2), NSCompositingOperationSourceOver);
        return g;
    }
    BOOL flipped = [[NSGraphicsContext currentContext] isFlipped];
    CGFloat (^Y)(CGFloat) = ^CGFloat(CGFloat f) { return flipped ? y + s * (1 - f) : y + s * f; };
    NSBezierPath *mark = [NSBezierPath bezierPath];
    [mark setLineWidth:s < 12 ? 1.5 : 2];
    [mark setLineCapStyle:NSLineCapStyleButt];
    [mark setLineJoinStyle:NSLineJoinStyleMiter];
    [mark moveToPoint:NSMakePoint(x + s * 0.2, Y(0.54))];
    [mark lineToPoint:NSMakePoint(x + s * 0.42, Y(0.3))];
    [mark lineToPoint:NSMakePoint(x + s * 0.8, Y(0.75))];
    [mark stroke];
    return g;
}

NSRect
FinchDrawRadioMark(NSRect box, NSControlSize size, NSControlStateValue state, unsigned look)
{
    NSRect g = mark_box(box, size);
    BOOL on = state != NSControlStateValueOff;
    /* on: a ring and its dial's pointer, in accent */
    CGFloat w = on ? 1.5 : 1;
    NSBezierPath *ring = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect(g, w / 2, w / 2)];
    [ring setLineWidth:w];
    draw_mark_body(ring, on ? look | FinchLookOn : look & ~FinchLookOn, NO);
    if (on) {
        CGFloat d = round(NSWidth(g) * 0.43 / 2) * 2;
        BOOL lit = (look & FinchLookHover) && !(look & FinchLookDisabled);
        [faded(lit ? toward_ink(FinchAccentColor(), 0.6) : FinchAccentColor(), look) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMidX(g) - d / 2, NSMidY(g) - d / 2, d, d)] fill];
    }
    return g;
}

/* A slider's or a switch's plate, with the line it is read by. */
void
FinchDrawKnob(NSRect rect, BOOL horizontal, unsigned look)
{
    BOOL off = look & FinchLookDisabled;
    CGFloat radius = MIN(2, MIN(NSWidth(rect), NSHeight(rect)) / 4);
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(rect, 0.5, 0.5) xRadius:radius yRadius:radius];
    /* (opaque even when disabled: the groove runs under it) */
    NSColor *body = !off && (look & FinchLookPressed) ? FinchControlFill(YES) : FinchKnobColor();
    [(off ? [NSColor windowBackgroundColor] : body) setFill];
    [p fill];
    if (!off && !(look & FinchLookPressed))
        FinchFillPart(rect, radius, edge(NSInsetRect(rect, 1, 1), YES, 1), palette(@"edgeHighlight", [NSColor highlightColor]));
    NSColor *line = !off && (look & (FinchLookHover | FinchLookPressed)) ? [NSColor labelColor] : FinchIndicatorOutline();
    [faded(line, look) setStroke];
    [p stroke];
    NSRect index = horizontal ? NSMakeRect(NSMidX(rect) - 1, NSMinY(rect) + 3, 2, NSHeight(rect) - 6)
                              : NSMakeRect(NSMinX(rect) + 3, NSMidY(rect) - 1, NSWidth(rect) - 6, 2);
    [faded((look & FinchLookOn) ? FinchAccentColor() : FinchIndicatorOutline(), look) setFill];
    NSRectFillUsingOperation(index, NSCompositingOperationSourceOver);
}

/* A groove a knob or an indicator runs in. */
void
FinchDrawGroove(NSRect rect, unsigned look)
{
    CGFloat radius = MIN(1, MIN(NSWidth(rect), NSHeight(rect)) / 2);
    [faded(FinchIndicatorOutline(), look) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius] fill];
}
