/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * NSPopoverColorWell: a colour well that opens a popover of swatches
 * (NSColorPopoverController), with a button for the colour panel. The
 * swatches are NSColorPickerMatrixView's: a colour list in a grid. WebKit's
 * colour input is a subclass of the well and fills the top row itself.
 * The palette and the drawing are Finch's own.
 */
#import "NSControl_Finch.h"

@interface NSColorWell (FinchPopover)
+ (id)_exclusiveColorPanelOwner;
@end

__attribute__((visibility("default")))
@interface NSColorPickerMatrixView : NSView
@property (nonatomic) NSUInteger numberOfColumns;
@property (readonly) NSUInteger numberOfRows;
@property (nonatomic) NSSize swatchSize;
@property (nonatomic, retain) NSColorList *colorList;
@property (nonatomic, assign) id delegate;
- (NSColor *)colorAtIndex:(NSUInteger)index;
- (NSRect)rectForColorAtIndex:(NSUInteger)index;
- (uint32_t)colorIndexAtPoint:(NSPoint)point;
- (void)selectColorAtIndex:(NSUInteger)index;
@end

@interface NSObject (FinchMatrixColorPickerDelegate)
- (void)matrixColorPicker:(NSColorPickerMatrixView *)picker selectedColor:(NSColor *)color;
@end

#define SPACING 1

@implementation NSColorPickerMatrixView {
    uint32_t _hovered;
}

- (instancetype)initWithFrame:(NSRect)frame
{
    if ((self = [super initWithFrame:frame])) {
        _numberOfColumns = 12;
        _swatchSize = NSMakeSize(13, 13);
        _hovered = UINT32_MAX;
    }
    return self;
}

- (void)dealloc { [_colorList release]; [super dealloc]; }
- (BOOL)isFlipped { return YES; }

- (NSUInteger)numberOfRows
{
    NSUInteger n = _colorList.allKeys.count;
    return _numberOfColumns ? (n + _numberOfColumns - 1) / _numberOfColumns : 0;
}

- (void)_finchResize
{
    [self invalidateIntrinsicContentSize];
    [self setNeedsDisplay:YES];
}

- (void)setNumberOfColumns:(NSUInteger)n { _numberOfColumns = n; [self _finchResize]; }
- (void)setSwatchSize:(NSSize)size { _swatchSize = size; [self _finchResize]; }

- (void)setColorList:(NSColorList *)list
{
    if (list == _colorList)
        return;
    [_colorList release];
    _colorList = [list retain];
    _hovered = UINT32_MAX;
    [self _finchResize];
}

- (NSSize)intrinsicContentSize
{
    return NSMakeSize(_numberOfColumns * (_swatchSize.width + SPACING) + SPACING,
                      self.numberOfRows * (_swatchSize.height + SPACING) + SPACING);
}

- (NSColor *)colorAtIndex:(NSUInteger)index
{
    NSArray *keys = _colorList.allKeys;
    return index < keys.count ? [_colorList colorWithKey:keys[index]] : nil;
}

- (NSRect)rectForColorAtIndex:(NSUInteger)index
{
    if (!_numberOfColumns)
        return NSZeroRect;
    return NSMakeRect(SPACING + (index % _numberOfColumns) * (_swatchSize.width + SPACING),
                      SPACING + (index / _numberOfColumns) * (_swatchSize.height + SPACING), _swatchSize.width, _swatchSize.height);
}

- (uint32_t)colorIndexAtPoint:(NSPoint)p
{
    NSUInteger n = _colorList.allKeys.count;
    for (NSUInteger i = 0; i < n; i++)
        if (NSPointInRect(p, NSInsetRect([self rectForColorAtIndex:i], -SPACING, -SPACING)))
            return (uint32_t)i;
    return UINT32_MAX;
}

- (void)selectColorAtIndex:(NSUInteger)index
{
    NSColor *color = [self colorAtIndex:index];
    if (color && [_delegate respondsToSelector:@selector(matrixColorPicker:selectedColor:)])
        [_delegate matrixColorPicker:self selectedColor:color];
}

- (void)_finchHover:(uint32_t)index
{
    if (index == _hovered)
        return;
    _hovered = index;
    [self setNeedsDisplay:YES];
}

/* The swatch under the pointer when the button comes up is the one chosen. */
- (void)mouseDown:(NSEvent *)event
{
    for (NSEvent *e = event; e; e = [self.window nextEventMatchingMask:NSEventMaskLeftMouseUp | NSEventMaskLeftMouseDragged]) {
        uint32_t index = [self colorIndexAtPoint:[self convertPoint:e.locationInWindow fromView:nil]];
        [self _finchHover:index];
        if (e.type == NSEventTypeLeftMouseUp) {
            if (index != UINT32_MAX)
                [self selectColorAtIndex:index];
            return;
        }
    }
}

- (void)mouseMoved:(NSEvent *)event { [self _finchHover:[self colorIndexAtPoint:[self convertPoint:event.locationInWindow fromView:nil]]]; }
- (void)mouseExited:(NSEvent *)event { [self _finchHover:UINT32_MAX]; }

- (void)updateTrackingAreas
{
    [super updateTrackingAreas];
    for (NSTrackingArea *area in [[self.trackingAreas copy] autorelease])
        if (area.owner == self)
            [self removeTrackingArea:area];
    [self addTrackingArea:[[[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited
        | NSTrackingActiveAlways | NSTrackingInVisibleRect owner:self userInfo:nil] autorelease]];
}

- (void)drawRect:(NSRect)dirty
{
    NSUInteger n = _colorList.allKeys.count;
    for (NSUInteger i = 0; i < n; i++) {
        NSRect r = [self rectForColorAtIndex:i];
        [[self colorAtIndex:i] setFill];
        NSRectFill(r);
        [[NSColor colorWithWhite:0 alpha:0.15] setFill];
        NSFrameRectWithWidthUsingOperation(r, 1, NSCompositingOperationSourceOver);
    }
    if (_hovered < n) {
        NSRect r = NSInsetRect([self rectForColorAtIndex:_hovered], -SPACING, -SPACING);
        [[NSColor whiteColor] setFill];
        NSFrameRectWithWidth(r, 2);
    }
}

@end

#pragma mark - The popover

/* The colours by name, then a grid of greys and of twelve hues from pale to dark. */
static NSColorList *
basic_colors(void)
{
    static const struct { const char *name; uint32_t rgb; } colors[] = {
        {"Red", 0xff0000}, {"Orange", 0xff8000}, {"Yellow", 0xffff00}, {"Green", 0x00ff00}, {"Cyan", 0x00ffff}, {"Blue", 0x0000ff},
        {"Magenta", 0xff00ff}, {"Purple", 0x800080}, {"Brown", 0x996633}, {"White", 0xffffff}, {"Grey", 0x808080}, {"Black", 0x000000},
    };
    NSColorList *list = [[[NSColorList alloc] init] autorelease];
    for (NSUInteger i = 0; i < sizeof colors / sizeof *colors; i++)
        [list insertColor:[NSColor colorWithSRGBRed:(colors[i].rgb >> 16) / 255.0 green:(colors[i].rgb >> 8 & 0xff) / 255.0
                                              blue:(colors[i].rgb & 0xff) / 255.0 alpha:1] key:@(colors[i].name) atIndex:i];
    return list;
}

static NSColorList *
grid_colors(void)
{
    static const double steps[9][2] = { /* saturation, brightness */
        {0.2, 1}, {0.4, 1}, {0.6, 1}, {0.8, 1}, {1, 1}, {1, 0.8}, {1, 0.6}, {1, 0.45}, {1, 0.3},
    };
    NSColorList *list = [[[NSColorList alloc] init] autorelease];
    for (NSUInteger i = 0; i < 12; i++)
        [list insertColor:[NSColor colorWithSRGBRed:1 - i / 11.0 green:1 - i / 11.0 blue:1 - i / 11.0 alpha:1]
                      key:[NSString stringWithFormat:@"%lu", (unsigned long)i] atIndex:i];
    for (NSUInteger row = 0; row < 9; row++)
        for (NSUInteger i = 0; i < 12; i++) {
            NSUInteger at = 12 + row * 12 + i;
            [list insertColor:[NSColor colorWithColorSpace:[NSColorSpace sRGBColorSpace] hue:i / 12.0 saturation:steps[row][0]
                                                brightness:steps[row][1] alpha:1] key:[NSString stringWithFormat:@"%lu", (unsigned long)at] atIndex:at];
        }
    return list;
}

__attribute__((visibility("default")))
@interface NSColorPopoverController : NSViewController
@property (assign) id delegate;
@property (assign) NSPopover *popover;
@property (assign) NSColorPickerMatrixView *topBarMatrixView, *colorMatrixView;
@property (assign) NSButton *colorPanelButton;
@property (nonatomic) BOOL showsColorPanelButton;
+ (NSColorList *)defaultTopBarColorList;
@end

@implementation NSColorPopoverController

+ (NSColorList *)defaultTopBarColorList { return basic_colors(); }

- (instancetype)init
{
    if ((self = [super initWithNibName:nil bundle:nil]))
        _showsColorPanelButton = YES;
    return self;
}

#define MARGIN 15
#define GAP 6
#define BUTTON_HEIGHT 24

- (void)loadView
{
    NSView *view = [[[NSView alloc] initWithFrame:NSMakeRect(0, 0, 199, 220)] autorelease];
    _topBarMatrixView = [[[NSColorPickerMatrixView alloc] initWithFrame:NSZeroRect] autorelease];
    _topBarMatrixView.colorList = basic_colors();
    _topBarMatrixView.delegate = self;
    _colorMatrixView = [[[NSColorPickerMatrixView alloc] initWithFrame:NSZeroRect] autorelease];
    _colorMatrixView.colorList = grid_colors();
    _colorMatrixView.delegate = self;
    _colorPanelButton = [NSButton buttonWithTitle:@"Show Colors…" target:self action:@selector(_showColorPanel:)];
    [view addSubview:_topBarMatrixView];
    [view addSubview:_colorMatrixView];
    [view addSubview:_colorPanelButton];
    [self setView:view];
    [self _finchLayOut];
}

/* The row at the top, the grid under it, the button at the bottom; the view is as big as they need. */
- (void)_finchLayOut
{
    NSSize top = _topBarMatrixView.intrinsicContentSize, grid = _colorMatrixView.intrinsicContentSize;
    CGFloat width = MAX(top.width, grid.width), y = MARGIN;
    _colorPanelButton.hidden = !_showsColorPanelButton;
    if (_showsColorPanelButton) {
        _colorPanelButton.frame = NSMakeRect(MARGIN, y, width, BUTTON_HEIGHT);
        y += BUTTON_HEIGHT + GAP;
    }
    _colorMatrixView.frame = NSMakeRect(MARGIN, y, grid.width, grid.height);
    y += grid.height + GAP;
    _topBarMatrixView.frame = NSMakeRect(MARGIN, y, top.width, top.height);
    NSSize size = NSMakeSize(width + 2 * MARGIN, y + top.height + MARGIN);
    [self.view setFrameSize:size];
    self.preferredContentSize = size;
}

- (void)viewWillAppear
{
    [super viewWillAppear];
    [self _finchLayOut];
}

- (void)setShowsColorPanelButton:(BOOL)shows
{
    _showsColorPanelButton = shows;
    if (self.isViewLoaded)
        [self _finchLayOut];
}

- (void)matrixColorPicker:(NSColorPickerMatrixView *)picker selectedColor:(NSColor *)color
{
    if ([_delegate respondsToSelector:_cmd])
        [_delegate matrixColorPicker:picker selectedColor:color];
    [_popover performClose:self];
}

/* The panel follows the well, which is active while the popover shows. */
- (void)_showColorPanel:(id)sender
{
    [_popover performClose:self];
    [[NSColorPanel sharedColorPanel] orderFront:self];
}

@end

#pragma mark - The well

__attribute__((visibility("default")))
@interface NSPopoverColorWell : NSColorWell <NSPopoverDelegate>
+ (NSPopover *)_colorPopoverCreateIfNecessary:(BOOL)create;
- (void)_showPopover;
- (void)setTopBarMatrixColorList:(NSColorList *)list;
- (void)setColorMatrixColorList:(NSColorList *)list;
@end

@implementation NSPopoverColorWell {
    NSColorList *_topBarColors, *_matrixColors;
}

- (void)dealloc
{
    NSPopover *popover = [[self class] _colorPopoverCreateIfNecessary:NO];
    if ((id)popover.delegate == self) {
        popover.delegate = nil;
        ((NSColorPopoverController *)popover.contentViewController).delegate = nil;
        [popover close];
    }
    [_topBarColors release];
    [_matrixColors release];
    [super dealloc];
}

/* One popover for all wells. */
+ (NSPopover *)_colorPopoverCreateIfNecessary:(BOOL)create
{
    static NSPopover *shared;
    if (!shared && create) {
        shared = [[NSPopover alloc] init];
        shared.behavior = NSPopoverBehaviorTransient;
        NSColorPopoverController *controller = [[[NSColorPopoverController alloc] init] autorelease];
        shared.contentViewController = controller;
        controller.popover = shared;
    }
    return shared;
}

- (void)setTopBarMatrixColorList:(NSColorList *)list { [_topBarColors autorelease]; _topBarColors = [list retain]; }
- (void)setColorMatrixColorList:(NSColorList *)list { [_matrixColors autorelease]; _matrixColors = [list retain]; }

- (void)_showPopover
{
    NSPopover *popover = [[self class] _colorPopoverCreateIfNecessary:YES];
    NSColorPopoverController *controller = (NSColorPopoverController *)popover.contentViewController;
    [controller view];
    popover.delegate = self;
    controller.delegate = self;
    controller.topBarMatrixView.colorList = _topBarColors ?: basic_colors();
    controller.colorMatrixView.colorList = _matrixColors ?: grid_colors();
    [self activate:YES];
    [popover showRelativeToRect:self.bounds ofView:self preferredEdge:NSMinYEdge];
}

/* The panel stays away until the popover's button asks for it. */
- (BOOL)_shouldOrderFront { return NO; }

- (void)matrixColorPicker:(NSColorPickerMatrixView *)picker selectedColor:(NSColor *)color
{
    NSColorPanel *panel = [NSColorPanel sharedColorPanel];
    if (self.isActive && ![panel.color isEqual:color]) {
        panel.color = color; /* the active well follows it, and sends its action */
        return;
    }
    [self setColor:color];
    [self sendAction:self.action to:self.target];
}

- (void)popoverWillClose:(NSNotification *)notification { }

- (void)performClick:(id)sender
{
    if (self.isEnabled)
        [self _showPopover];
}

- (void)mouseDown:(NSEvent *)event
{
    [self performClick:self];
}

@end
