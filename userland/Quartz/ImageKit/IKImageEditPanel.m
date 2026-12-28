/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * IKImageEditPanel: the floating panel that adjusts an image, gives it an effect and lists what it says of itself.
 *
 * It asks its data source for the image (a thumbnail if there is one) and its properties, shows the image as the
 * controls would make it, and hands the finished image back with setImage:imageProperties: when Apply is pressed.
 * filterArray holds the Core Image filters that make it so, in their order: none when nothing is changed. The data
 * source can leave out a tab with hasAdjustMode, hasEffectsMode and hasDetailsMode.
 *
 * Title, floating level and the empty filterArray are macOS's. The controls are Finch's own choice, and the panel has
 * a normal utility title bar where macOS draws its own frame.
 */
#import "ImageKit_Finch.h"
#import <CoreImage/CoreImage.h>

typedef struct {
    const char *title, *filter, *key;
    double low, high, neutral;
} Adjustment;

/* Those of one filter stand together. */
static const Adjustment kAdjustments[] = {
    {"Exposure", "CIExposureAdjust", "inputEV", -3, 3, 0},
    {"Gamma", "CIGammaAdjust", "inputPower", 0.3, 3, 1},
    {"Brightness", "CIColorControls", "inputBrightness", -0.5, 0.5, 0},
    {"Contrast", "CIColorControls", "inputContrast", 0.5, 1.5, 1},
    {"Saturation", "CIColorControls", "inputSaturation", 0, 2, 1},
    {"Hue", "CIHueAdjust", "inputAngle", -M_PI, M_PI, 0},
    {"Sharpness", "CISharpenLuminance", "inputSharpness", 0, 2, 0},
};
enum { kAdjustmentCount = sizeof kAdjustments / sizeof *kAdjustments };

typedef struct {
    const char *title, *filter;
} Effect;
static const Effect kEffects[] = {
    {"None", NULL},          {"Black & White", "CIPhotoEffectMono"}, {"Noir", "CIPhotoEffectNoir"}, {"Sepia", "CISepiaTone"},
    {"Fade", "CIPhotoEffectFade"}, {"Chrome", "CIPhotoEffectChrome"}, {"Instant", "CIPhotoEffectInstant"},
    {"Invert", "CIColorInvert"}, {"Edges", "CIVignetteEffect"},
};
enum { kEffectCount = sizeof kEffects / sizeof *kEffects };

@interface IKImageEditPanel () <NSTableViewDataSource, NSTabViewDelegate>
@end

@implementation IKImageEditPanel {
    id<IKImageEditPanelDataSource> _source;
    NSImageView *_preview;
    NSTabView *_tabs;
    NSTabViewItem *_adjustTab, *_effectsTab, *_detailsTab;
    NSSlider *_sliders[kAdjustmentCount];
    NSPopUpButton *_effect;
    NSTableView *_table;
    NSMutableArray *_details; /* of [name, value] */
    CGImageRef _small;
}

static IKImageEditPanel *sShared;

+ (IKImageEditPanel *)sharedImageEditPanel
{
    if (!sShared)
        sShared = [[IKImageEditPanel alloc] initWithContentRect:NSMakeRect(0, 0, 320, 417)
                                                      styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                                                NSWindowStyleMaskUtilityWindow
                                                        backing:NSBackingStoreBuffered
                                                          defer:YES];
    return sShared;
}

- (instancetype)initWithContentRect:(NSRect)rect
                          styleMask:(NSWindowStyleMask)mask
                            backing:(NSBackingStoreType)backing
                              defer:(BOOL)flag
{
    if ((self = [super initWithContentRect:rect styleMask:mask backing:backing defer:flag])) {
        self.title = @"Image Edit";
        self.floatingPanel = YES;
        self.hidesOnDeactivate = YES;
        self.releasedWhenClosed = NO;
        _details = [NSMutableArray new];
        [self build];
    }
    return self;
}

- (void)dealloc
{
    CGImageRelease(_small);
    [_adjustTab release];
    [_effectsTab release];
    [_detailsTab release];
    [_details release];
    [super dealloc];
}

- (BOOL)canBecomeKeyWindow { return YES; }

static NSTextField *label(NSString *text, NSRect frame, NSTextAlignment alignment)
{
    NSTextField *field = [NSTextField labelWithString:text];
    field.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    field.alignment = alignment;
    field.frame = frame;
    return field;
}

- (void)build
{
    NSView *content = self.contentView;
    NSSize size = content.bounds.size;
    _preview = [[[NSImageView alloc] initWithFrame:NSMakeRect(12, size.height - 152, size.width - 24, 140)] autorelease];
    _preview.imageScaling = NSImageScaleProportionallyDown;
    [content addSubview:_preview];

    _tabs = [[[NSTabView alloc] initWithFrame:NSMakeRect(8, 44, size.width - 16, size.height - 204)] autorelease];
    _tabs.controlSize = NSControlSizeSmall;
    _tabs.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    [content addSubview:_tabs];

    _adjustTab = [[NSTabViewItem alloc] initWithIdentifier:@"adjust"];
    _adjustTab.label = @"Adjust";
    _effectsTab = [[NSTabViewItem alloc] initWithIdentifier:@"effects"];
    _effectsTab.label = @"Effects";
    _detailsTab = [[NSTabViewItem alloc] initWithIdentifier:@"details"];
    _detailsTab.label = @"Details";
    for (NSTabViewItem *item in @[ _adjustTab, _effectsTab, _detailsTab ])
        [_tabs addTabViewItem:item];
    NSRect room = _tabs.contentRect;

    NSView *adjust = [[[NSView alloc] initWithFrame:room] autorelease];
    for (int i = 0; i < kAdjustmentCount; i++) {
        CGFloat y = room.size.height - 26 - 23 * i;
        [adjust addSubview:label(@(kAdjustments[i].title), NSMakeRect(4, y, 74, 14), NSTextAlignmentRight)];
        NSSlider *slider = [NSSlider sliderWithValue:kAdjustments[i].neutral
                                            minValue:kAdjustments[i].low
                                            maxValue:kAdjustments[i].high
                                              target:self
                                              action:@selector(adjusted:)];
        slider.controlSize = NSControlSizeSmall;
        slider.frame = NSMakeRect(84, y - 2, room.size.width - 96, 18);
        [adjust addSubview:_sliders[i] = slider];
    }
    _adjustTab.view = adjust;

    NSView *effects = [[[NSView alloc] initWithFrame:room] autorelease];
    [effects addSubview:label(@"Effect", NSMakeRect(4, room.size.height - 34, 74, 14), NSTextAlignmentRight)];
    _effect = [[[NSPopUpButton alloc] initWithFrame:NSMakeRect(82, room.size.height - 40, room.size.width - 94, 22) pullsDown:NO] autorelease];
    _effect.controlSize = NSControlSizeSmall;
    _effect.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    for (int i = 0; i < kEffectCount; i++)
        [_effect addItemWithTitle:@(kEffects[i].title)];
    _effect.target = self;
    _effect.action = @selector(adjusted:);
    [effects addSubview:_effect];
    _effectsTab.view = effects;

    NSScrollView *scroll = [[[NSScrollView alloc] initWithFrame:room] autorelease];
    scroll.hasVerticalScroller = YES;
    _table = [[[NSTableView alloc] initWithFrame:room] autorelease];
    _table.headerView = nil;
    _table.usesAlternatingRowBackgroundColors = YES;
    _table.rowHeight = 16;
    for (int i = 0; i < 2; i++) {
        NSTableColumn *column = [[[NSTableColumn alloc] initWithIdentifier:@(i).stringValue] autorelease];
        column.width = room.size.width / 2 - 12;
        column.editable = NO;
        [column.dataCell setFont:[NSFont systemFontOfSize:NSFont.smallSystemFontSize]];
        [_table addTableColumn:column];
    }
    _table.dataSource = self;
    scroll.documentView = _table;
    _detailsTab.view = scroll;

    NSButton *reset = [NSButton buttonWithTitle:@"Reset" target:self action:@selector(reset:)];
    reset.frame = NSMakeRect(12, 8, 90, 28);
    NSButton *apply = [NSButton buttonWithTitle:@"Apply" target:self action:@selector(apply:)];
    apply.frame = NSMakeRect(size.width - 102, 8, 90, 28);
    apply.keyEquivalent = @"\r";
    [content addSubview:reset];
    [content addSubview:apply];
}

#pragma mark The data source

- (id<IKImageEditPanelDataSource>)dataSource { return _source; }
- (void)setDataSource:(id<IKImageEditPanelDataSource>)source
{
    _source = source;
    [self reloadData];
}

/* The tabs the data source wants; it has them all unless it says no. */
- (void)showTabs
{
    NSObject *source = (NSObject *)_source;
    BOOL adjust = ![source respondsToSelector:@selector(hasAdjustMode)] || [_source hasAdjustMode];
    BOOL effects = ![source respondsToSelector:@selector(hasEffectsMode)] || [_source hasEffectsMode];
    BOOL details = ![source respondsToSelector:@selector(hasDetailsMode)] || [_source hasDetailsMode];
    NSMutableArray *wanted = [NSMutableArray array];
    if (adjust)
        [wanted addObject:_adjustTab];
    if (effects)
        [wanted addObject:_effectsTab];
    if (details)
        [wanted addObject:_detailsTab];
    if ([_tabs.tabViewItems isEqual:wanted])
        return;
    for (NSTabViewItem *item in [[_tabs.tabViewItems copy] autorelease])
        [_tabs removeTabViewItem:item];
    for (NSTabViewItem *item in wanted)
        [_tabs addTabViewItem:item];
}

- (void)addDetails:(NSDictionary *)properties under:(NSString *)group
{
    for (NSString *key in [properties.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        id value = properties[key];
        NSString *name = [key stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"{}"]];
        if ([value isKindOfClass:NSDictionary.class])
            [self addDetails:value under:name];
        else if ([value isKindOfClass:NSArray.class])
            [_details addObject:@[ group ? [NSString stringWithFormat:@"%@ %@", group, name] : name, [value componentsJoinedByString:@", "] ]];
        else
            [_details addObject:@[ group ? [NSString stringWithFormat:@"%@ %@", group, name] : name, [value description] ]];
    }
}

- (void)reloadData
{
    [self showTabs];
    CGImageRelease(_small);
    _small = NULL;
    NSObject *source = (NSObject *)_source;
    if ([source respondsToSelector:@selector(thumbnailWithMaximumSize:)])
        _small = CGImageRetain([_source thumbnailWithMaximumSize:NSMakeSize(600, 280)]);
    if (!_small)
        _small = CGImageRetain(_source.image);
    [_details removeAllObjects];
    if ([source respondsToSelector:@selector(imageProperties)])
        [self addDetails:_source.imageProperties under:nil];
    [_table reloadData];
    [self reset:nil];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)table { return _details.count; }
- (id)tableView:(NSTableView *)table objectValueForTableColumn:(NSTableColumn *)column row:(NSInteger)row
{
    return _details[row][column.identifier.intValue];
}

#pragma mark Changing the image

- (NSArray *)filterArray
{
    NSMutableArray *filters = [NSMutableArray array];
    CIFilter *last = nil;
    const char *name = NULL;
    for (int i = 0; i < kAdjustmentCount; i++) {
        double value = _sliders[i].doubleValue;
        if (fabs(value - kAdjustments[i].neutral) < (kAdjustments[i].high - kAdjustments[i].low) / 1000)
            continue;
        if (!name || strcmp(name, kAdjustments[i].filter)) {
            name = kAdjustments[i].filter;
            if (!(last = [CIFilter filterWithName:@(name)]))
                continue;
            [last setDefaults];
            [filters addObject:last];
        }
        [last setValue:@(value) forKey:@(kAdjustments[i].key)];
    }
    NSInteger effect = _effect.indexOfSelectedItem;
    if (effect > 0 && effect < kEffectCount) {
        CIFilter *filter = [CIFilter filterWithName:@(kEffects[effect].filter)];
        [filter setDefaults];
        if (filter)
            [filters addObject:filter];
    }
    return filters;
}

- (CGImageRef)newImageFrom:(CGImageRef)image
{
    NSArray *filters = self.filterArray;
    if (!image || !filters.count)
        return CGImageRetain(image);
    CIImage *made = [CIImage imageWithCGImage:image];
    CGRect all = made.extent;
    for (CIFilter *filter in filters) {
        [filter setValue:made forKey:kCIInputImageKey];
        if ([filter.name isEqual:@"CIVignetteEffect"]) { /* made for a size */
            [filter setValue:[CIVector vectorWithX:CGRectGetMidX(all) Y:CGRectGetMidY(all)] forKey:kCIInputCenterKey];
            [filter setValue:@(MAX(all.size.width, all.size.height) / 2) forKey:kCIInputRadiusKey];
        }
        made = filter.outputImage ?: made;
    }
    return [[CIContext contextWithOptions:nil] createCGImage:made fromRect:all] ?: CGImageRetain(image);
}

- (void)adjusted:(id)sender
{
    CGImageRef shown = [self newImageFrom:_small];
    _preview.image = shown ? [[[NSImage alloc] initWithCGImage:shown size:NSZeroSize] autorelease] : nil;
    CGImageRelease(shown);
}

- (void)reset:(id)sender
{
    for (int i = 0; i < kAdjustmentCount; i++)
        _sliders[i].doubleValue = kAdjustments[i].neutral;
    [_effect selectItemAtIndex:0];
    [self adjusted:nil];
}

- (void)apply:(id)sender
{
    CGImageRef image = _source.image;
    if (!image || !self.filterArray.count)
        return;
    CGImageRef made = [self newImageFrom:image];
    NSObject *source = (NSObject *)_source;
    NSDictionary *properties = [source respondsToSelector:@selector(imageProperties)] ? _source.imageProperties : nil;
    [_source setImage:made imageProperties:properties];
    CGImageRelease(made);
    [self reloadData];
}

@end
