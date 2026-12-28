/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * IKFilterUIView and CIFilter's -viewForUIConfiguration:excludedKeys:: controls for a filter's inputs, bound to them.
 *
 * One row for each input that isn't excluded, by the class and type its attributes give, in the order of inputKeys
 * from the bottom of the view up (as macOS has them): a slider with a field for a number, a round slider for an
 * angle, a check box for a boolean, a colour well, an image well, fields for a vector and for a transform. Data and
 * strings have no control. The rows' heights are macOS's for the three sizes; the widths in them follow the font.
 *
 * A transform's angles are in degrees in their fields and in radians in their sliders, its rows from Scale at the
 * bottom up to Offset. Different: they end at the view's right edge, where macOS's go past it.
 *
 * Everything is bound through an NSObjectController whose content is the filter. A filter that has
 * provideViewForUIConfiguration:excludedKeys: (IKFilterCustomUIProvider) makes its own view.
 *
 * As on macOS a vector shows its first four values, and kCIUIParameterSet leaves nothing out: filters no longer say
 * which set an input is of.
 */
#import "ImageKit_Finch.h"
#import <CoreImage/CoreImage.h>

typedef struct {
    NSControlSize size;
    CGFloat font, row, slider, sliderHeight, field, labelUp, angle, vector, knob, check, box;
} Look;
/* what a row takes, the slider's and the label's place in it and so on */
static const Look kLooks[] = {
    {NSControlSizeMini, 9, 32, 5, 16, 15, 21, 15, 19, 18, 10, 15},
    {NSControlSizeSmall, 11, 32, 2, 16, 19, 21, 15, 22, 18, 11, 16},
    {NSControlSizeRegular, 13, 42, 5, 21, 22, 26, 25, 24, 28, 13, 18},
    {NSControlSizeRegular, 13, 42, 5, 21, 19, 26, 15, 24, 18, 11, 18}, /* when no size is asked for */
};

@implementation IKFilterUIView {
    CIFilter *_filter;
    NSObjectController *_controller;
}

+ (id)viewWithFrame:(NSRect)frame filter:(CIFilter *)filter { return [[[self alloc] initWithFrame:frame filter:filter] autorelease]; }

- (id)initWithFrame:(NSRect)frame filter:(CIFilter *)filter
{
    if ((self = [super initWithFrame:frame])) {
        _filter = [filter retain];
        _controller = [[NSObjectController alloc] initWithContent:filter];
    }
    return self;
}

- (void)dealloc
{
    for (NSView *view in [[self.subviews copy] autorelease]) {
        for (NSString *binding in @[ NSValueBinding, NSMaxValueBinding ])
            if ([view infoForBinding:binding])
                [view unbind:binding];
    }
    [_controller release];
    [_filter release];
    [super dealloc];
}

- (CIFilter *)filter { return _filter; }
- (NSObjectController *)objectController { return _controller; }

@end

#pragma mark Between inputs and controls

/* A colour well's colour and the filter's. */
@interface IKFinchColorTransformer : NSValueTransformer
@end
@implementation IKFinchColorTransformer
+ (Class)transformedValueClass { return NSColor.class; }
+ (BOOL)allowsReverseTransformation { return YES; }
- (id)transformedValue:(id)value { return value ? [NSColor colorWithCIColor:value] : nil; }
- (id)reverseTransformedValue:(id)value { return value ? [[[CIColor alloc] initWithColor:value] autorelease] : nil; }
@end

/* An image well's image and the filter's. */
@interface IKFinchImageTransformer : NSValueTransformer
@end
@implementation IKFinchImageTransformer
+ (Class)transformedValueClass { return NSImage.class; }
+ (BOOL)allowsReverseTransformation { return YES; }
- (id)transformedValue:(id)value
{
    CGRect extent = value ? [value extent] : CGRectNull;
    if (CGRectIsEmpty(extent) || CGRectIsInfinite(extent))
        return nil;
    NSImage *image = [[[NSImage alloc] initWithSize:extent.size] autorelease];
    [image addRepresentation:[NSCIImageRep imageRepWithCIImage:value]];
    return image;
}
- (id)reverseTransformedValue:(id)value
{
    CGImageRef image = [value CGImageForProposedRect:NULL context:nil hints:nil];
    return image ? [CIImage imageWithCGImage:image] : nil;
}
@end

/* The numbers of a vector or a transform, one key for each: vectors and transforms can't be changed in place. */
@interface IKFinchParts : NSObject
@end
@implementation IKFinchParts {
    CIFilter *_filter; /* not retained: the view that holds this holds it */
    NSString *_key;
}

- (instancetype)initWithFilter:(CIFilter *)filter key:(NSString *)key
{
    if ((self = [super init])) {
        _filter = filter;
        _key = [key copy];
    }
    return self;
}

- (void)dealloc
{
    [_key release];
    [super dealloc];
}

/* Its tags: for a vector the value's place, for a transform one of these. */
enum { kScale = 100, kStretch, kRotate, kSkew, kOffsetX, kOffsetY };

/* A slider turns by radians, the field beside it shows degrees. */
static double unitOf(NSControl *control)
{
    return (control.tag == kRotate || control.tag == kSkew) && [control isKindOfClass:NSTextField.class] ? 180 / M_PI : 1;
}

/* transform = stretch and scale, then skew, turn and move. */
static void take(NSAffineTransformStruct t, double part[6])
{
    double sx = hypot(t.m11, t.m12), angle = atan2(t.m12, t.m11), c = cos(angle), s = sin(angle);
    double shear = t.m21 * c + t.m22 * s, sy = t.m22 * c - t.m21 * s;
    part[0] = sy;
    part[1] = sy ? sx / sy : 1;
    part[2] = angle < -1e-12 ? angle + 2 * M_PI : fabs(angle);
    part[3] = sy ? atan(shear / sy) : 0;
    if (fabs(part[3]) < 1e-12)
        part[3] = 0;
    else if (part[3] < 0)
        part[3] += 2 * M_PI;
    part[4] = t.tX;
    part[5] = t.tY;
}

static NSAffineTransformStruct join(const double part[6])
{
    double sy = part[0], sx = part[0] * part[1], shear = tan(part[3]) * sy, c = cos(part[2]), s = sin(part[2]);
    return (NSAffineTransformStruct){sx * c, sx * s, shear * c - sy * s, shear * s + sy * c, part[4], part[5]};
}

- (double)valueOf:(NSInteger)tag
{
    id value = [_filter valueForKey:_key];
    if (tag < kScale)
        return tag < (NSInteger)[value count] ? [(CIVector *)value valueAtIndex:tag] : 0;
    double part[6];
    take(value ? [value transformStruct] : [NSAffineTransform transform].transformStruct, part);
    return part[tag - kScale];
}

- (void)changed:(NSControl *)sender
{
    NSInteger tag = sender.tag;
    id value = [_filter valueForKey:_key];
    if (tag >= kScale) {
        double part[6];
        take(value ? [value transformStruct] : [NSAffineTransform transform].transformStruct, part);
        part[tag - kScale] = sender.doubleValue / unitOf(sender);
        NSAffineTransform *made = [NSAffineTransform transform];
        made.transformStruct = join(part);
        [_filter setValue:made forKey:_key];
    } else {
        size_t count = MAX([(CIVector *)value count], (size_t)tag + 1);
        CGFloat *all = calloc(count, sizeof *all);
        for (size_t i = 0; i < [(CIVector *)value count]; i++)
            all[i] = [(CIVector *)value valueAtIndex:i];
        all[tag] = sender.doubleValue;
        [_filter setValue:[CIVector vectorWithValues:all count:count] forKey:_key];
        free(all);
    }
    for (NSControl *other in sender.superview.subviews) /* the field beside a slider */
        if (other != sender && [other isKindOfClass:NSControl.class] && other.tag == tag && other.action == _cmd)
            other.doubleValue = [self valueOf:tag] * unitOf(other);
}

@end

/* Holds the parts it shows. */
@interface IKFinchPartsView : NSView
@property(retain) IKFinchParts *parts;
@end
@implementation IKFinchPartsView
- (BOOL)isFlipped { return YES; }
- (void)dealloc
{
    [_parts release];
    [super dealloc];
}
@end

#pragma mark Making the rows

static NSTextField *label(NSString *text, const Look *look)
{
    NSTextField *made = [NSTextField labelWithString:text ?: @""];
    made.controlSize = look->size;
    made.font = [NSFont systemFontOfSize:look->font];
    [made sizeToFit];
    return made;
}

static NSNumberFormatter *numbers(void)
{
    static NSNumberFormatter *made;
    if (!made) {
        made = [NSNumberFormatter new];
        made.numberStyle = NSNumberFormatterDecimalStyle;
        made.usesGroupingSeparator = NO;
        made.maximumFractionDigits = 3;
    }
    return made;
}

static NSTextField *field(const Look *look, CGFloat width)
{
    NSTextField *made = [[[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, width, look->field)] autorelease];
    made.controlSize = look->size;
    made.font = [NSFont systemFontOfSize:look->font];
    made.formatter = numbers();
    return made;
}

static NSSlider *slider(const Look *look, NSSliderType type, NSDictionary *about)
{
    NSSlider *made = [[[NSSlider alloc] initWithFrame:NSZeroRect] autorelease];
    made.sliderType = type;
    made.controlSize = look->size == NSControlSizeMini && type == NSSliderTypeCircular ? NSControlSizeSmall : look->size;
    id low = about[kCIAttributeSliderMin] ?: about[kCIAttributeMin], high = about[kCIAttributeSliderMax] ?: about[kCIAttributeMax];
    made.minValue = low ? [low doubleValue] : 0;
    made.maxValue = high ? [high doubleValue] : type == NSSliderTypeCircular ? 2 * M_PI : 1;
    made.continuous = YES;
    return made;
}

static CGFloat partsRow(IKFinchPartsView *box, IKFinchParts *parts, NSString *title, NSInteger tag, CGFloat x, CGFloat y, const Look *look,
                        CGFloat indent, BOOL round)
{
    NSTextField *name = label(title, look);
    [name setFrameOrigin:NSMakePoint(x, y + (look->field - name.frame.size.height) / 2)];
    [box addSubview:name];
    x += indent;
    if (round) {
        NSSlider *knob = slider(look, NSSliderTypeCircular, nil);
        knob.frame = NSMakeRect(x, y, look->knob, look->knob);
        knob.tag = tag;
        knob.target = parts;
        knob.action = @selector(changed:);
        knob.doubleValue = [parts valueOf:tag];
        [box addSubview:knob];
        x += look->knob + 5;
    }
    CGFloat width = 23 + look->font;
    NSTextField *value = field(look, width);
    [value setFrameOrigin:NSMakePoint(x, y)];
    value.tag = tag;
    value.target = parts;
    value.action = @selector(changed:);
    value.doubleValue = [parts valueOf:tag] * unitOf(value);
    [box addSubview:value];
    return x + width;
}

@implementation CIFilter (IKFilterUIAddition)

- (IKFilterUIView *)viewForUIConfiguration:(NSDictionary *)configuration excludedKeys:(NSArray *)excluded
{
    if ([self respondsToSelector:@selector(provideViewForUIConfiguration:excludedKeys:)])
        return [(id<IKFilterCustomUIProvider>)self provideViewForUIConfiguration:configuration excludedKeys:excluded];

    NSString *flavor = configuration[IKUISizeFlavor];
    const Look *look = &kLooks[[flavor isEqual:IKUISizeMini] ? 0 : [flavor isEqual:IKUISizeSmall] ? 1 : flavor ? 2 : 3];
    CGFloat width = 250;
    id most = configuration[IKUImaxSize];
    if ([most isKindOfClass:NSString.class])
        most = [NSValue valueWithSize:NSSizeFromString(most)];
    if ([most isKindOfClass:NSValue.class] && !strcmp([most objCType], @encode(NSSize)) && [most sizeValue].width > 0)
        width = MIN(width, [most sizeValue].width);
    else if ([most isKindOfClass:NSNumber.class] && [most doubleValue] > 0)
        width = MIN(width, [most doubleValue]);

    IKFilterUIView *view = [IKFilterUIView viewWithFrame:NSMakeRect(0, 0, width, 10) filter:self];
    NSObjectController *controller = view.objectController;
    CGFloat y = 10, inside = width - 10;
    for (NSString *key in self.inputKeys) {
        if ([excluded containsObject:key])
            continue;
        NSDictionary *about = self.attributes[key];
        NSString *kind = about[kCIAttributeClass], *type = about[kCIAttributeType];
        NSTextField *name = label(about[kCIAttributeDisplayName] ?: key, look);
        NSString *path = [@"selection." stringByAppendingString:key];
        CGFloat row = 0;
        if ([kind isEqual:@"NSNumber"] && [type isEqual:kCIAttributeTypeBoolean]) {
            NSButton *box = [NSButton checkboxWithTitle:@"" target:nil action:NULL];
            box.controlSize = look->size;
            [box sizeToFit];
            box.frame = NSMakeRect(width - box.frame.size.width, y, box.frame.size.width, look->box);
            [box bind:NSValueBinding toObject:controller withKeyPath:path options:nil];
            [view addSubview:box];
            row = look->check;
        } else if ([kind isEqual:@"NSNumber"]) {
            BOOL round = [type isEqual:kCIAttributeTypeAngle];
            CGFloat fieldWidth = 33 + look->font;
            NSTextField *value = field(look, fieldWidth);
            NSSlider *slide = slider(look, round ? NSSliderTypeCircular : NSSliderTypeLinear, about);
            if (round) {
                value.frame = NSMakeRect(width - fieldWidth, y, fieldWidth, look->field);
                slide.frame = NSMakeRect(value.frame.origin.x - 5 - look->knob, y, look->knob, look->knob + 2);
                row = look->angle;
            } else {
                value.frame = NSMakeRect(width - fieldWidth, y + look->slider, fieldWidth, look->field);
                slide.frame = NSMakeRect(10, y + look->slider, value.frame.origin.x - 15, look->sliderHeight);
                [name setFrameOrigin:NSMakePoint(10, y + look->labelUp)];
                row = look->row;
            }
            [slide bind:NSValueBinding toObject:controller withKeyPath:path options:nil];
            [value bind:NSValueBinding toObject:controller withKeyPath:path options:nil];
            [view addSubview:value];
            [view addSubview:slide];
        } else if ([kind isEqual:@"CIColor"]) {
            NSColorWell *well = [[[NSColorWell alloc] initWithFrame:NSMakeRect(width - 36, y, 36, 24)] autorelease];
            [well bind:NSValueBinding
                   toObject:controller
                withKeyPath:path
                    options:@{NSValueTransformerBindingOption : [[IKFinchColorTransformer new] autorelease]}];
            [view addSubview:well];
            row = 24;
        } else if ([kind isEqual:@"CIImage"]) {
            NSImageView *well = [[[NSImageView alloc] initWithFrame:NSMakeRect(width - 48, y, 48, 48)] autorelease];
            well.imageFrameStyle = NSImageFrameGrayBezel;
            well.editable = YES;
            [well bind:NSValueBinding
                   toObject:controller
                withKeyPath:path
                    options:@{NSValueTransformerBindingOption : [[IKFinchImageTransformer new] autorelease]}];
            [view addSubview:well];
            row = 48;
        } else if ([kind isEqual:@"CIVector"] || [kind isEqual:@"NSAffineTransform"]) {
            IKFinchPartsView *box = [[[IKFinchPartsView alloc] initWithFrame:NSZeroRect] autorelease];
            IKFinchParts *parts = [[[IKFinchParts alloc] initWithFilter:self key:key] autorelease];
            box.parts = parts;
            CGFloat across = 0;
            if ([kind isEqual:@"CIVector"]) {
                static NSString *const kNames[4] = {@"X", @"Y", @"Z", @"W"};
                size_t count = MIN([(CIVector *)([self valueForKey:key] ?: about[kCIAttributeDefault]) count] ?: 2, 4);
                for (size_t i = 0; i < count; i++) {
                    CGFloat end = partsRow(box, parts, kNames[i], i, i % 2 ? 43 + look->font : 0, i / 2 * look->vector, look, 15, NO);
                    across = MAX(across, end);
                }
                row = (count + 1) / 2 * look->vector;
            } else {
                CGFloat indent = 62, up = 5; /* (from the top of the box) */
                CGFloat x = partsRow(box, parts, @"Offset X", kOffsetX, 0, up, look, indent, NO);
                across = partsRow(box, parts, @"Y", kOffsetY, x + 5, up, look, 15, NO);
                partsRow(box, parts, @"Skew", kSkew, 0, up += look->vector, look, indent, YES);
                partsRow(box, parts, @"Rotate", kRotate, 0, up += look->vector, look, indent, YES);
                partsRow(box, parts, @"Stretch", kStretch, 0, up += look->vector, look, indent, NO);
                partsRow(box, parts, @"Scale", kScale, 0, up += look->vector, look, indent, NO);
                row = 5 * look->vector;
            }
            box.frame = NSMakeRect(width - across, y, across, row + 5);
            [view addSubview:box];
        } else {
            NSLog(@"No view can be created for this class %@", kind);
            continue;
        }
        if (!name.frame.origin.x)
            [name setFrameOrigin:NSMakePoint(10, y)];
        if (NSMaxX(name.frame) > inside)
            [name setFrameSize:NSMakeSize(inside - 10, name.frame.size.height)];
        [view addSubview:name];
        y += row + 10;
    }
    [view setFrameSize:NSMakeSize(width, y)];
    return view;
}

@end
