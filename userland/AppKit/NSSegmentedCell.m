/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * NSSegmentedCell: the segments of an NSSegmentedControl (labels, images,
 * widths, tags, selection) and how they track and draw. Its value is the
 * selected segment, as Apple's. In nibs the segments are NSSegmentItems
 * under NSSegmentImages. Drawing is Finch's own: a flat rounded bar with
 * the selected segments in the accent colour.
 */
#import "NSControl_Finch.h"
#import "FinchLook.h"
#import "FinchTheme.h"

/* One segment (the nib's class name). */
@interface NSSegmentItem : NSObject <NSCoding, NSCopying>
@property (copy) NSString *label;
@property (retain) NSImage *image;
@property (retain) NSMenu *menu;
@property (copy) NSString *toolTip;
@property CGFloat width;
@property NSInteger tag;
@property BOOL selected, disabled, showsMenuIndicator;
@property NSImageScaling imageScaling;
@property NSTextAlignment alignment;
@end

@implementation NSSegmentItem
@synthesize label = _label, image = _image, menu = _menu, toolTip = _toolTip, width = _width, tag = _tag,
            selected = _selected, disabled = _disabled, showsMenuIndicator = _showsMenuIndicator,
            imageScaling = _imageScaling, alignment = _alignment;

- (instancetype)init
{
    self = [super init];
    if (self) {
        _imageScaling = NSImageScaleNone;
        _alignment = NSTextAlignmentCenter;
    }
    return self;
}

- (instancetype)initWithCoder:(NSCoder *)coder
{
    self = [self init];
    if (!self)
        return nil;
    id label = [coder decodeObjectForKey:@"NSSegmentItemLabel"];
    _label = [label isKindOfClass:[NSString class]] ? [label copy] : nil;
    id image = [coder decodeObjectForKey:@"NSSegmentItemImage"];
    _image = [image isKindOfClass:[NSImage class]] ? [image retain] : nil;
    id menu = [coder decodeObjectForKey:@"NSSegmentItemMenu"];
    _menu = FINCH_CLASS(NSMenu) && [menu isKindOfClass:FINCH_CLASS(NSMenu)] ? [menu retain] : nil;
    id tip = [coder decodeObjectForKey:@"NSSegmentItemTooltip"];
    _toolTip = [tip isKindOfClass:[NSString class]] ? [tip copy] : nil;
    _width = [coder decodeDoubleForKey:@"NSSegmentItemWidth"];
    _tag = [coder decodeIntegerForKey:@"NSSegmentItemTag"];
    _selected = [coder decodeBoolForKey:@"NSSegmentItemSelected"];
    _disabled = [coder decodeBoolForKey:@"NSSegmentItemDisabled"];
    _showsMenuIndicator = [coder decodeBoolForKey:@"NSSegmentItemShowsMenuIndicator"];
    if ([coder containsValueForKey:@"NSSegmentItemImageScaling"])
        _imageScaling = (NSImageScaling)[coder decodeIntegerForKey:@"NSSegmentItemImageScaling"];
    return self;
}

- (void)encodeWithCoder:(NSCoder *)coder
{
    if (_label)
        [coder encodeObject:_label forKey:@"NSSegmentItemLabel"];
    if (_image)
        [coder encodeObject:_image forKey:@"NSSegmentItemImage"];
    if (_menu)
        [coder encodeObject:_menu forKey:@"NSSegmentItemMenu"];
    if (_toolTip)
        [coder encodeObject:_toolTip forKey:@"NSSegmentItemTooltip"];
    if (_width)
        [coder encodeDouble:_width forKey:@"NSSegmentItemWidth"];
    if (_tag)
        [coder encodeInteger:_tag forKey:@"NSSegmentItemTag"];
    if (_selected)
        [coder encodeBool:YES forKey:@"NSSegmentItemSelected"];
    if (_disabled)
        [coder encodeBool:YES forKey:@"NSSegmentItemDisabled"];
    [coder encodeInteger:_imageScaling forKey:@"NSSegmentItemImageScaling"];
}

- (id)copyWithZone:(NSZone *)zone
{
    NSSegmentItem *i = [[NSSegmentItem allocWithZone:zone] init];
    i.label = _label;
    i.image = _image;
    i.menu = _menu;
    i.toolTip = _toolTip;
    i.width = _width;
    i.tag = _tag;
    i.selected = _selected;
    i.disabled = _disabled;
    i.showsMenuIndicator = _showsMenuIndicator;
    i.imageScaling = _imageScaling;
    i.alignment = _alignment;
    return i;
}

- (void)dealloc
{
    [_label release];
    [_image release];
    [_menu release];
    [_toolTip release];
    [super dealloc];
}

@end

@implementation NSSegmentedCell {
    NSMutableArray<NSSegmentItem *> *_items;
    NSInteger _selected; /* the segment selectedSegment reports */
    NSInteger _pressed;  /* the segment being tracked, or -1 */
    NSInteger _keySegment;
    NSSegmentSwitchTracking _trackingMode;
    NSSegmentStyle _segmentStyle;
    NSSegmentDistribution _distribution;
}

static void
segmented_defaults(NSSegmentedCell *self)
{
    self->_items = [[NSMutableArray alloc] init];
    self->_selected = -1;
    self->_pressed = -1;
}

- (instancetype)init
{
    return [self initTextCell:@""];
}

- (instancetype)initTextCell:(NSString *)string
{
    self = [super initTextCell:@""];
    if (!self)
        return nil;
    segmented_defaults(self);
    [self setBordered:YES];
    [self setAlignment:NSTextAlignmentCenter];
    return self;
}

- (instancetype)initImageCell:(NSImage *)image
{
    return [self initTextCell:@""];
}

- (instancetype)initWithCoder:(NSCoder *)coder
{
    self = [super initWithCoder:coder];
    if (!self)
        return nil;
    segmented_defaults(self);
    for (id item in [coder decodeObjectForKey:@"NSSegmentImages"])
        if ([item isKindOfClass:[NSSegmentItem class]])
            [_items addObject:item];
    _trackingMode = (NSSegmentSwitchTracking)[coder decodeIntegerForKey:@"NSTrackingMode"];
    _segmentStyle = (NSSegmentStyle)[coder decodeIntegerForKey:@"NSSegmentStyle"];
    _distribution = (NSSegmentDistribution)[coder decodeIntegerForKey:@"NSSegmentDistribution"];
    if ([coder containsValueForKey:@"NSSelectedSegment"])
        _selected = [coder decodeIntegerForKey:@"NSSelectedSegment"];
    else
        for (NSUInteger i = 0; i < [_items count]; i++)
            if ([_items[i] selected])
                _selected = (NSInteger)i;
    if (_selected >= (NSInteger)[_items count])
        _selected = -1;
    return self;
}

- (void)encodeWithCoder:(NSCoder *)coder
{
    [super encodeWithCoder:coder];
    [coder encodeObject:_items forKey:@"NSSegmentImages"];
    [coder encodeInteger:_selected forKey:@"NSSelectedSegment"];
    [coder encodeInteger:_trackingMode forKey:@"NSTrackingMode"];
    [coder encodeInteger:_segmentStyle forKey:@"NSSegmentStyle"];
    [coder encodeInteger:_distribution forKey:@"NSSegmentDistribution"];
}

- (void)dealloc
{
    [_items release];
    [super dealloc];
}

- (id)copyWithZone:(NSZone *)zone
{
    NSSegmentedCell *c = [super copyWithZone:zone];
    c->_items = [[NSMutableArray alloc] init];
    for (NSSegmentItem *i in _items)
        [c->_items addObject:[[i copy] autorelease]];
    return c;
}

- (NSSegmentItem *)_item:(NSInteger)i
{
    return i >= 0 && i < (NSInteger)[_items count] ? _items[i] : nil;
}

#pragma mark Segments

- (NSInteger)segmentCount { return (NSInteger)[_items count]; }

- (void)setSegmentCount:(NSInteger)count
{
    if (count < 0)
        count = 0;
    while ((NSInteger)[_items count] > count)
        [_items removeLastObject];
    while ((NSInteger)[_items count] < count) {
        NSSegmentItem *i = [[NSSegmentItem alloc] init];
        [_items addObject:i];
        [i release];
    }
    if (_selected >= count)
        _selected = -1;
    [self _finchChanged];
}

- (NSInteger)selectedSegment { return _selected; }

- (void)setSelectedSegment:(NSInteger)segment
{
    /* (as Apple's: -1 deselects; any other index past the segments raises) */
    if (segment != -1 && (segment < 0 || segment >= (NSInteger)[_items count]))
        [NSException raise:NSRangeException format:@"-[NSSegmentedCell _segmentsDeselectedBySegment:]: index (%ld) beyond bounds (%ld)",
                           (long)segment, (long)[_items count] - 1];
    if (segment < 0) {
        for (NSSegmentItem *i in _items)
            i.selected = NO;
        _selected = -1;
        [self _finchChanged];
        return;
    }
    [self setSelected:YES forSegment:segment];
}

- (BOOL)selectSegmentWithTag:(NSInteger)tag
{
    for (NSUInteger i = 0; i < [_items count]; i++)
        if ([_items[i] tag] == tag) {
            [self setSelected:YES forSegment:(NSInteger)i];
            return YES;
        }
    return NO;
}

- (void)makeNextSegmentKey
{
    if ([_items count])
        _keySegment = (_keySegment + 1) % (NSInteger)[_items count];
}

- (void)makePreviousSegmentKey
{
    if ([_items count])
        _keySegment = (_keySegment + (NSInteger)[_items count] - 1) % (NSInteger)[_items count];
}

- (NSSegmentSwitchTracking)trackingMode { return _trackingMode; }

- (void)setTrackingMode:(NSSegmentSwitchTracking)mode
{
    _trackingMode = mode;
    if (mode == NSSegmentSwitchTrackingSelectOne && _selected >= 0)
        for (NSUInteger i = 0; i < [_items count]; i++)
            [_items[i] setSelected:(NSInteger)i == _selected];
}

- (void)setWidth:(CGFloat)width forSegment:(NSInteger)s { [self _item:s].width = width; [self _finchChanged]; }
- (CGFloat)widthForSegment:(NSInteger)s { return [self _item:s].width; }
- (void)setImage:(NSImage *)image forSegment:(NSInteger)s { [self _item:s].image = image; [self _finchChanged]; }
- (NSImage *)imageForSegment:(NSInteger)s { return [self _item:s].image; }
- (void)setImageScaling:(NSImageScaling)v forSegment:(NSInteger)s { [self _item:s].imageScaling = v; }
- (NSImageScaling)imageScalingForSegment:(NSInteger)s { return [self _item:s] ? [self _item:s].imageScaling : NSImageScaleNone; }
- (void)setLabel:(NSString *)label forSegment:(NSInteger)s { [self _item:s].label = label; [self _finchChanged]; }
- (NSString *)labelForSegment:(NSInteger)s { return [self _item:s].label; }
- (void)setMenu:(NSMenu *)menu forSegment:(NSInteger)s { [self _item:s].menu = menu; }
- (NSMenu *)menuForSegment:(NSInteger)s { return [self _item:s].menu; }
- (void)setToolTip:(NSString *)tip forSegment:(NSInteger)s { [self _item:s].toolTip = tip; }
- (NSString *)toolTipForSegment:(NSInteger)s { return [self _item:s].toolTip; }
- (void)setTag:(NSInteger)tag forSegment:(NSInteger)s { [self _item:s].tag = tag; }
- (NSInteger)tagForSegment:(NSInteger)s { return [self _item:s] ? [self _item:s].tag : -1; }

/* (Apple's range check for a segment's selection) */
static void
check_segment(NSSegmentedCell *self, SEL cmd, NSInteger s)
{
    NSInteger n = [self segmentCount];
    if (s < 0 || s >= n)
        [NSException raise:NSRangeException format:@"-[NSSegmentedCell %s]: index (%ld) beyond bounds (%ld)", sel_getName(cmd), (long)s,
                     (long)n - 1];
}
- (void)setShowsMenuIndicator:(BOOL)f forSegment:(NSInteger)s { [self _item:s].showsMenuIndicator = f; }
- (BOOL)showsMenuIndicatorForSegment:(NSInteger)s { return [self _item:s].showsMenuIndicator; }
- (void)setAlignment:(NSTextAlignment)a forSegment:(NSInteger)s { [self _item:s].alignment = a; }
- (NSTextAlignment)alignmentForSegment:(NSInteger)s { return [self _item:s] ? [self _item:s].alignment : NSTextAlignmentCenter; }

- (void)setSelected:(BOOL)selected forSegment:(NSInteger)s
{
    check_segment(self, _cmd, s);
    NSSegmentItem *item = [self _item:s];
    if (!item)
        return;
    if (_trackingMode == NSSegmentSwitchTrackingMomentary || _trackingMode == NSSegmentSwitchTrackingMomentaryAccelerator) {
        /* nothing stays selected */
        [self _finchChanged];
        return;
    }
    if (_trackingMode == NSSegmentSwitchTrackingSelectOne) {
        if (selected) {
            for (NSSegmentItem *i in _items)
                i.selected = i == item;
            _selected = s;
        } else {
            item.selected = NO;
            if (_selected == s)
                _selected = -1;
        }
    } else {
        /* select any: the selected segment is the last one changed */
        item.selected = selected;
        _selected = s;
    }
    [self _finchChanged];
}

- (BOOL)isSelectedForSegment:(NSInteger)s
{
    check_segment(self, _cmd, s);
    return [self _item:s].selected;
}

- (void)setEnabled:(BOOL)enabled forSegment:(NSInteger)s
{
    [self _item:s].disabled = !enabled;
    [self _finchChanged];
}

- (BOOL)isEnabledForSegment:(NSInteger)s
{
    NSSegmentItem *i = [self _item:s];
    return i ? !i.disabled : NO;
}

- (NSSegmentStyle)segmentStyle { return _segmentStyle; }

- (void)setSegmentStyle:(NSSegmentStyle)style
{
    _segmentStyle = style;
    [self _finchChanged];
}

- (NSSegmentDistribution)_finchDistribution { return _distribution; }
- (void)_finchSetDistribution:(NSSegmentDistribution)d { _distribution = d; [self _finchChanged]; }
- (NSBackgroundStyle)interiorBackgroundStyleForSegment:(NSInteger)s
{
    return [self isSelectedForSegment:s] ? NSBackgroundStyleEmphasized : NSBackgroundStyleNormal;
}

#pragma mark Value: the selected segment

- (id)objectValue { return @(_selected); }

- (void)setObjectValue:(id)value
{
    if ([value respondsToSelector:@selector(integerValue)]) {
        NSInteger i = [value integerValue];
        [self setSelectedSegment:i >= 0 && i < (NSInteger)[_items count] ? i : -1];
    }
}

- (NSString *)stringValue { return @""; }
- (void)setStringValue:(NSString *)string {}
- (BOOL)_finchClickChangesState { return NO; }
- (BOOL)acceptsFirstResponder { return [_items count] > 0 && [super acceptsFirstResponder]; }

#pragma mark Geometry

- (CGFloat)_finchHeight
{
    switch ([self controlSize]) {
    case NSControlSizeSmall: return 20;
    case NSControlSizeMini: return 16;
    case NSControlSizeLarge: return 28;
    case NSControlSizeExtraLarge: return 36;
    default: return 24;
    }
}

- (BOOL)_finchFillsEqually
{
    return [_items count] > 1 && _distribution == NSSegmentDistributionFillEqually;
}

- (NSDictionary *)_finchLabelAttributes:(NSInteger)s selected:(BOOL)selected
{
    NSMutableParagraphStyle *p = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [p setAlignment:[self alignmentForSegment:s]];
    [p setLineBreakMode:NSLineBreakByTruncatingTail];
    BOOL enabled = [self isEnabled] && [self isEnabledForSegment:s];
    /* (Fieldwork's selected segment is a sage plate, its text ink) */
    NSColor *c = selected && _trackingMode == NSSegmentSwitchTrackingSelectOne && FinchThemeIsClassic()
                     ? FinchOnAccentColor()
                     : [NSColor controlTextColor];
    if (selected && !FinchThemeIsClassic() && [self _finchSelectedTint])
        c = FinchTextOnColor([self _finchSelectedTint]);
    return @{
        NSFontAttributeName : [self font] ?: [NSFont systemFontOfSize:0],
        NSForegroundColorAttributeName : FinchDisabled(c, enabled),
        NSParagraphStyleAttributeName : p,
    };
}

/* A segment's natural width: its set width, or its contents plus padding, no narrower than high.
   The line after each segment but the last is counted apart. */
- (CGFloat)_finchNaturalWidth:(NSInteger)s
{
    NSSegmentItem *i = [self _item:s];
    if (i.width > 0)
        return i.width;
    CGFloat text, image, w = 0; /* the room on each side of them */
    switch ([self controlSize]) {
    case NSControlSizeMini: text = 7, image = 1; break;
    case NSControlSizeSmall: text = 9, image = 3; break;
    case NSControlSizeLarge: text = 12, image = 6; break;
    case NSControlSizeExtraLarge: text = 16, image = 10; break;
    default: text = 10, image = 4; break;
    }
    if (i.image)
        w += [i.image size].width + 2 * image;
    if ([i.label length]) {
        NSSize ts = [i.label sizeWithAttributes:[self _finchLabelAttributes:s selected:NO]];
        w = (i.image ? [i.image size].width + 2 : 0) + ceil(ts.width) + 2 * text;
    }
    return MAX(w, [self _finchHeight]);
}

- (NSArray<NSValue *> *)_finchSegmentRects:(NSRect)frame
{
    NSInteger n = (NSInteger)[_items count];
    NSMutableArray *rects = [NSMutableArray arrayWithCapacity:(NSUInteger)n];
    if (!n)
        return rects;
    CGFloat total = 0;
    NSInteger autos = 0;
    CGFloat widths[n];
    for (NSInteger s = 0; s < n; s++) {
        /* (with the line after it) */
        widths[s] = [self _finchFillsEqually] ? frame.size.width / n : [self _finchNaturalWidth:s] + (s < n - 1);
        total += widths[s];
        if (_items[s].width <= 0)
            autos++;
    }
    CGFloat extra = frame.size.width - total;
    if (extra > 0 && autos)
        for (NSInteger s = 0; s < n; s++)
            if (_items[s].width <= 0)
                widths[s] += extra / autos;
    CGFloat x = frame.origin.x;
    for (NSInteger s = 0; s < n; s++) {
        CGFloat w = s == n - 1 && extra > 0 && autos ? NSMaxX(frame) - x : widths[s];
        [rects addObject:[NSValue valueWithRect:NSMakeRect(round(x), frame.origin.y, round(w), frame.size.height)]];
        x += widths[s];
    }
    return rects;
}

- (NSInteger)_finchSegmentAtPoint:(NSPoint)p inFrame:(NSRect)frame
{
    NSArray *rects = [self _finchSegmentRects:frame];
    for (NSUInteger i = 0; i < [rects count]; i++) {
        NSRect r = [rects[i] rectValue];
        if (p.x >= NSMinX(r) && p.x < NSMaxX(r))
            return (NSInteger)i;
    }
    return -1;
}

- (NSSize)cellSizeForBounds:(NSRect)rect
{
    CGFloat w = 0, widest = 0;
    NSInteger n = (NSInteger)[_items count];
    for (NSInteger s = 0; s < n; s++) {
        CGFloat width = [self _finchNaturalWidth:s];
        w += width;
        widest = MAX(widest, width);
    }
    w = [self _finchFillsEqually] ? n * (widest + 1) : w + MAX(0, n - 1);
    return NSMakeSize(ceil(w), [self _finchHeight]);
}

#pragma mark Tracking

- (void)_finchSetPressed:(NSInteger)s
{
    _pressed = s;
    [self _finchChanged];
}

/* A click on segment s: select (or toggle) it as the tracking mode says. */
- (void)_finchClickSegment:(NSInteger)s
{
    NSSegmentItem *item = [self _item:s];
    if (!item || item.disabled)
        return;
    switch (_trackingMode) {
    case NSSegmentSwitchTrackingSelectOne:
        [self setSelected:YES forSegment:s];
        break;
    case NSSegmentSwitchTrackingSelectAny:
        [self setSelected:!item.selected forSegment:s];
        break;
    default:
        _selected = s; /* for the action; cleared after it */
        break;
    }
}

- (void)_finchEndMomentary
{
    if (_trackingMode == NSSegmentSwitchTrackingMomentary || _trackingMode == NSSegmentSwitchTrackingMomentaryAccelerator)
        _selected = -1;
}

#pragma mark Drawing

- (NSColor *)_finchSelectedTint
{
    NSView *v = [self controlView];
    return [v respondsToSelector:@selector(selectedSegmentBezelColor)] ? [(NSSegmentedControl *)v selectedSegmentBezelColor] : nil;
}

/* Fieldwork: one plate, ruled into segments; the selected ones are sage with an accent rule. */
- (void)_finchDrawPlates:(NSRect)body inFrame:(NSRect)frame view:(NSView *)view
{
    unsigned base = [self isEnabled] ? 0 : FinchLookDisabled;
    CGFloat radius = FinchControlRadius([self controlSize]);
    NSArray *rects = [self _finchSegmentRects:body];
    FinchDrawPlate(body, radius, base, nil);
    NSColor *tint = [self _finchSelectedTint];
    for (NSUInteger s = 0; s < [rects count]; s++) {
        NSRect r = [rects[s] rectValue];
        NSSegmentItem *item = _items[s];
        unsigned look = base | (item.disabled ? FinchLookDisabled : 0) | (item.selected ? FinchLookOn : 0) |
                        ((NSInteger)s == _pressed ? FinchLookPressed : 0);
        NSRect whole = NSMakeRect(NSMinX(r), NSMinY(frame), NSWidth(r), NSHeight(frame));
        if (!(look & FinchLookDisabled) && FinchIsHovered(view, whole))
            look |= FinchLookHover;
        /* (inside the plate's outline) */
        NSRect in = NSIntersectionRect(r, NSInsetRect(body, 1, 1));
        if (look & (FinchLookOn | FinchLookPressed))
            FinchFillPart(body, radius, in, FinchPlateFill(look, item.selected ? tint : nil));
        else if (look & FinchLookHover)
            FinchFillPart(body, radius, in, [NSColor quaternarySystemFillColor]);
        BOOL flipped = [view isFlipped];
        CGFloat thick = NSHeight(body) > 15 ? 2 : 1;
        if (thick == 1)
            in = NSIntersectionRect(r, body); /* (mini: on the outline, clear of the letters' tails) */
        NSRect rule = NSMakeRect(NSMinX(in), flipped ? NSMaxY(in) - thick : NSMinY(in), NSWidth(in), thick);
        if (look & FinchLookOn)
            FinchFillPart(body, radius, rule, FinchDisabled(FinchAccentColor(), !(look & FinchLookDisabled)));
        else if ((look & FinchLookHover) && !(look & FinchLookPressed))
            FinchFillPart(body, radius, NSMakeRect(NSMinX(rule), flipped ? NSMaxY(rule) - 1 : NSMinY(rule), NSWidth(rule), 1),
                          FinchIndicatorOutline());
    }
    for (NSUInteger s = 1; s < [rects count]; s++)
        FinchDrawDivider(NSMinX([rects[s] rectValue]), _items[s].selected || _items[s - 1].selected
                                                           ? NSInsetRect(body, 0, body.size.height > 18 ? -4 : -3) : body, base);
}

- (void)drawSegment:(NSInteger)s inFrame:(NSRect)frame withView:(NSView *)controlView
{
    NSSegmentItem *item = [self _item:s];
    if (!item)
        return;
    BOOL selected = item.selected || s == _pressed;
    NSRect r = NSInsetRect(frame, 6, 0);
    NSImage *image = item.image;
    NSString *label = item.label;
    CGFloat iw = image ? MIN([image size].width, r.size.width) : 0;
    NSDictionary *attrs = [self _finchLabelAttributes:s selected:selected];
    CGFloat tw = [label length] ? ceil([label sizeWithAttributes:attrs].width) : 0;
    CGFloat content = iw + (iw && tw ? 4 : 0) + tw;
    CGFloat x = r.origin.x + MAX(0, (r.size.width - content) / 2);
    if (image) {
        NSRect ir = NSMakeRect(x, r.origin.y + 2, iw, r.size.height - 4);
        NSColor *tint = [self isEnabled] && !item.disabled ? attrs[NSForegroundColorAttributeName] : nil;
        FinchDrawImageInRect(FinchTintedImage(image, tint ?: [NSColor controlTextColor]), ir, item.imageScaling, NSImageAlignCenter, [controlView isFlipped],
                             [self isEnabled] && !item.disabled ? 1 : 0.4);
        x += iw + 4;
    }
    if ([label length]) {
        NSAttributedString *t = [[[NSAttributedString alloc] initWithString:label attributes:attrs] autorelease];
        NSRect tr = NSMakeRect(x, r.origin.y, MIN(tw, NSMaxX(r) - x), r.size.height);
        FinchDrawCellText(t, tr, [controlView isFlipped]);
    }
}

- (void)drawWithFrame:(NSRect)frame inView:(NSView *)controlView
{
    NSRect body = frame;
    CGFloat h = MIN(frame.size.height, [self _finchHeight] - 2);
    body.origin.y += floor((frame.size.height - h) / 2);
    body.size.height = h;
    body = NSInsetRect(body, 1, 0);
    BOOL enabled = [self isEnabled];
    if (!FinchThemeIsClassic()) {
        [self _finchDrawPlates:body inFrame:frame view:controlView];
        NSArray *rects = [self _finchSegmentRects:body];
        for (NSUInteger s = 0; s < [rects count]; s++)
            [self drawSegment:(NSInteger)s inFrame:[rects[s] rectValue] withView:controlView];
        if (FinchShowsFocus(controlView, [self focusRingType]))
            FinchDrawFocus(body, FinchControlRadius([self controlSize]), frame);
        return;
    }
    CGFloat radius = _segmentStyle == NSSegmentStyleCapsule ? h / 2 : 6;
    if (_segmentStyle == NSSegmentStyleSmallSquare || _segmentStyle == NSSegmentStyleTexturedSquare)
        radius = 2;
    FinchDrawBezel(body, radius, FinchDisabled(FinchControlFill(NO), enabled), FinchDisabled(FinchControlStroke(), enabled));
    NSArray *rects = [self _finchSegmentRects:body];
    NSBezierPath *clip = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(body, 0.5, 0.5) xRadius:radius yRadius:radius];
    for (NSUInteger s = 0; s < [rects count]; s++) {
        NSRect r = [rects[s] rectValue];
        NSSegmentItem *item = _items[s];
        BOOL pressed = (NSInteger)s == _pressed;
        if (item.selected || pressed) {
            NSColor *fill = item.selected && _trackingMode == NSSegmentSwitchTrackingSelectOne
                                ? FinchAccentColor()
                                : [NSColor colorWithSRGBRed:0.80 green:0.82 blue:0.86 alpha:1];
            if (pressed && item.selected)
                fill = [fill blendedColorWithFraction:0.15 ofColor:[NSColor blackColor]];
            else if (pressed)
                fill = FinchControlFill(YES);
            [NSGraphicsContext saveGraphicsState];
            [clip addClip];
            [FinchDisabled(fill, enabled) setFill];
            NSRectFill(r);
            [NSGraphicsContext restoreGraphicsState];
        }
        if (s > 0) {
            [FinchDisabled(FinchControlStroke(), enabled) setFill];
            NSRectFillUsingOperation(NSMakeRect(NSMinX(r), NSMinY(body) + 4, 1, body.size.height - 8), NSCompositingOperationSourceOver);
        }
    }
    for (NSUInteger s = 0; s < [rects count]; s++)
        [self drawSegment:(NSInteger)s inFrame:[rects[s] rectValue] withView:controlView];
}

- (void)drawInteriorWithFrame:(NSRect)frame inView:(NSView *)controlView
{
    NSArray *rects = [self _finchSegmentRects:frame];
    for (NSUInteger s = 0; s < [rects count]; s++)
        [self drawSegment:(NSInteger)s inFrame:[rects[s] rectValue] withView:controlView];
}

@end
