/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-appkit-fieldwork-controls-test: the controls as Fieldwork draws them
 * (docs/design/FIELDWORK.md), in each state, Day and Night. Every state is
 * reached as a user would (the pointer over it, held down on it, Tab to it),
 * and must look different from the control at rest; the focus ring must
 * change the picture by a contrast of 3:1 or more, on the default button too.
 * Then every colour pairing the controls use is checked against WCAG's
 * ratios. Finch-only: compare with the .expected file.
 *
 *   finch-appkit-fieldwork-controls-test [server, unused] [folder for the pictures]
 */
#import <AppKit/AppKit.h>

enum { REST, HOVER, PRESSED, FOCUSED, DISABLED, STATES };
static NSString *const state_names[STATES] = {@"normal", @"hover", @"pressed", @"focused", @"disabled"};

@interface Sheet : NSView
@end
@implementation Sheet
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)r { [[NSColor windowBackgroundColor] setFill]; NSRectFill(r); }
@end

static NSWindow *window;
static Sheet *sheet;
static int failures;

static NSBitmapImageRep *
picture(NSView *v)
{
    /* the control with the surface around it */
    NSRect r = NSInsetRect([v frame], -4, -4);
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)r.size.width * 2
        pixelsHigh:(NSInteger)r.size.height * 2 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
        colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    rep.size = r.size;
    [sheet cacheDisplayInRect:r toBitmapImageRep:rep];
    return rep;
}

static void
at(NSEventType type, NSPoint p)
{
    [window sendEvent:[NSEvent mouseEventWithType:type location:p modifierFlags:0 timestamp:0 windowNumber:window.windowNumber
                                          context:nil eventNumber:0 clickCount:1 pressure:0]];
}

static NSBitmapImageRep *
in_state(NSView *v, int state)
{
    NSControl *c = (NSControl *)v;
    NSRect b = v.bounds;
    NSPoint p = NSMakePoint(NSMidX(b), NSMidY(b));
    if ([v isKindOfClass:[NSStepper class]])
        p.y = NSMinY(b) + 4;
    if ([v isKindOfClass:[NSSegmentedControl class]])
        p.x = NSMaxX(b) - 10;
    if ([v isKindOfClass:[NSComboBox class]])
        p.x = NSMaxX(b) - 8;
    p = [v convertPoint:p toView:nil];
    __block NSBitmapImageRep *rep = nil;
    [window makeFirstResponder:nil];
    at(NSEventTypeMouseMoved, NSMakePoint(1, 1));
    switch (state) {
    case HOVER:
        at(NSEventTypeMouseMoved, p);
        rep = picture(v);
        at(NSEventTypeMouseMoved, NSMakePoint(1, 1));
        break;
    case PRESSED: {
        if ([v isKindOfClass:[NSPopUpButton class]] || [v isKindOfClass:[NSComboBox class]]) {
            /* (its menu would open) */
            [c.cell setHighlighted:YES];
            rep = picture(v);
            [c.cell setHighlighted:NO];
            break;
        }
        /* held down: the picture is taken while the control tracks the mouse */
        NSInteger value = [c.cell respondsToSelector:@selector(state)] ? [(NSButtonCell *)c.cell state] : 0;
        double position = [v isKindOfClass:[NSSlider class]] ? c.doubleValue : 0;
        NSTimer *t = [NSTimer timerWithTimeInterval:0.02 repeats:NO block:^(NSTimer *x) {
          rep = picture(v);
          /* off the control, then up: no click */
          for (int up = 0; up < 2; up++)
              [NSApp postEvent:[NSEvent mouseEventWithType:up ? NSEventTypeLeftMouseUp : NSEventTypeLeftMouseDragged
                                                  location:NSMakePoint(1, 1) modifierFlags:0 timestamp:0
                                              windowNumber:window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:0]
                       atStart:NO];
        }];
        [NSRunLoop.currentRunLoop addTimer:t forMode:NSEventTrackingRunLoopMode];
        at(NSEventTypeLeftMouseDown, p);
        [t invalidate];
        if ([v isKindOfClass:[NSSlider class]])
            c.doubleValue = position;
        if ([c isKindOfClass:[NSButton class]])
            [(NSButton *)c setState:value];
        break;
    }
    case FOCUSED:
        [window makeFirstResponder:v];
        rep = picture(v);
        [window makeFirstResponder:nil];
        break;
    case DISABLED:
        c.enabled = NO;
        rep = picture(v);
        c.enabled = YES;
        break;
    default:
        rep = picture(v);
    }
    return rep;
}

static double
luminance(const CGFloat *c)
{
    double l[3];
    for (int i = 0; i < 3; i++)
        l[i] = c[i] <= 0.03928 ? c[i] / 12.92 : pow((c[i] + 0.055) / 1.055, 2.4);
    return 0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2];
}

static double
contrast(const CGFloat *a, const CGFloat *b)
{
    double x = luminance(a), y = luminance(b);
    return (MAX(x, y) + 0.05) / (MIN(x, y) + 0.05);
}

/* Pixels that differ, and those that differ by 3:1. */
static void
compare(NSBitmapImageRep *a, NSBitmapImageRep *b, long *differ, long *strongly)
{
    *differ = *strongly = 0;
    for (NSInteger y = 0; y < a.pixelsHigh; y++) {
        const uint8_t *p = a.bitmapData + y * a.bytesPerRow, *q = b.bitmapData + y * b.bytesPerRow;
        for (NSInteger x = 0; x < a.pixelsWide; x++, p += 4, q += 4) {
            if (abs(p[0] - q[0]) + abs(p[1] - q[1]) + abs(p[2] - q[2]) < 6)
                continue;
            ++*differ;
            CGFloat c[3] = {p[0] / 255., p[1] / 255., p[2] / 255.}, d[3] = {q[0] / 255., q[1] / 255., q[2] / 255.};
            if (contrast(c, d) >= 3)
                ++*strongly;
        }
    }
}

static NSMutableArray *names, *controls;

static void
add(NSString *name, NSView *v, NSSize size)
{
    [names addObject:name];
    [controls addObject:v];
    [v setFrame:NSMakeRect(20, 20, size.width, size.height)];
}

static NSButton *
button(NSString *title, NSControlSize size)
{
    NSButton *b = [NSButton buttonWithTitle:title target:nil action:NULL];
    b.controlSize = size;
    b.font = [NSFont systemFontOfSize:[NSFont systemFontSizeForControlSize:size]];
    return b;
}

static NSSegmentedControl *
segments(NSControlSize size, NSSegmentSwitchTracking mode)
{
    NSSegmentedControl *s = [NSSegmentedControl segmentedControlWithLabels:@[ @"Day", @"Week", @"Month" ] trackingMode:mode
                                                                    target:nil action:NULL];
    s.controlSize = size;
    s.font = [NSFont systemFontOfSize:[NSFont systemFontSizeForControlSize:size]];
    [s setSelected:YES forSegment:0];
    if (mode == NSSegmentSwitchTrackingSelectAny)
        [s setSelected:YES forSegment:1];
    return s;
}

static NSPopUpButton *
popup(NSControlSize size, BOOL down)
{
    NSPopUpButton *p = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:down];
    [p addItemsWithTitles:@[ down ? @"Actions" : @"Letter", @"A4", @"Legal" ]];
    p.controlSize = size;
    p.font = [NSFont systemFontOfSize:[NSFont systemFontSizeForControlSize:size]];
    return p;
}

static void
make_controls(void)
{
    names = [NSMutableArray array];
    controls = [NSMutableArray array];
    static const NSControlSize sizes[4] = {NSControlSizeLarge, NSControlSizeRegular, NSControlSizeSmall, NSControlSizeMini};
    static NSString *const sized[4] = {@"large", @"regular", @"small", @"mini"};
    static const CGFloat heights[4] = {30, 24, 20, 16};
    for (int i = 0; i < 4; i++)
        add([NSString stringWithFormat:@"button, %@", sized[i]], button(@"Revert", sizes[i]), NSMakeSize(90, heights[i]));
    NSButton *b = button(@"Save", NSControlSizeRegular);
    b.keyEquivalent = @"\r";
    add(@"button, default", b, NSMakeSize(90, 24));
    b = button(@"Grid", NSControlSizeRegular);
    b.buttonType = NSButtonTypePushOnPushOff;
    b.state = NSControlStateValueOn;
    add(@"button, on", b, NSMakeSize(90, 24));
    b = button(@"Delete", NSControlSizeRegular);
    b.bezelColor = NSColor.systemRedColor;
    add(@"button, its own colour", b, NSMakeSize(90, 24));
    b = button(@"", NSControlSizeRegular);
    b.bezelStyle = NSBezelStyleHelpButton;
    add(@"button, help", b, NSMakeSize(24, 24));
    for (int i = 1; i < 4; i++)
        add([NSString stringWithFormat:@"pop-up, %@", sized[i]], popup(sizes[i], NO), NSMakeSize(100, heights[i] + 2));
    add(@"pull-down", popup(NSControlSizeRegular, YES), NSMakeSize(100, 26));
    for (int i = 1; i < 4; i++)
        add([NSString stringWithFormat:@"segments, %@", sized[i]], segments(sizes[i], NSSegmentSwitchTrackingSelectOne),
            NSMakeSize(i == 3 ? 130 : 160, heights[i]));
    add(@"segments, any", segments(NSControlSizeRegular, NSSegmentSwitchTrackingSelectAny), NSMakeSize(160, 24));
    static const NSControlStateValue states[3] = {NSControlStateValueOff, NSControlStateValueOn, NSControlStateValueMixed};
    static NSString *const valued[3] = {@"off", @"on", @"mixed"};
    for (int i = 0; i < 3; i++) {
        b = [NSButton checkboxWithTitle:@"Snap to grid" target:nil action:NULL];
        b.allowsMixedState = YES;
        b.state = states[i];
        add([NSString stringWithFormat:@"check box, %@", valued[i]], b, NSMakeSize(120, 20));
    }
    for (int i = 0; i < 2; i++) {
        b = [NSButton radioButtonWithTitle:@"Portrait" target:nil action:NULL];
        b.state = states[i];
        add([NSString stringWithFormat:@"radio button, %@", valued[i]], b, NSMakeSize(120, 20));
    }
    for (int i = 2; i < 4; i++) {
        b = [NSButton checkboxWithTitle:@"Snap" target:nil action:NULL];
        b.controlSize = sizes[i];
        b.font = [NSFont systemFontOfSize:[NSFont systemFontSizeForControlSize:sizes[i]]];
        b.state = NSControlStateValueOn;
        add([NSString stringWithFormat:@"check box, %@", sized[i]], b, NSMakeSize(80, 18));
    }
    for (int i = 1; i < 4; i++) {
        NSSlider *s = [NSSlider sliderWithValue:0.4 minValue:0 maxValue:1 target:nil action:NULL];
        s.controlSize = sizes[i];
        add([NSString stringWithFormat:@"slider, %@", sized[i]], s, NSMakeSize(120, 20));
    }
    NSSlider *s = [NSSlider sliderWithValue:0.5 minValue:0 maxValue:1 target:nil action:NULL];
    s.numberOfTickMarks = 5;
    add(@"slider, marked", s, NSMakeSize(120, 28));
    s = [NSSlider sliderWithValue:0.3 minValue:0 maxValue:1 target:nil action:NULL];
    s.vertical = YES;
    add(@"slider, vertical", s, NSMakeSize(24, 70));
    s = [NSSlider sliderWithValue:0.3 minValue:0 maxValue:1 target:nil action:NULL];
    s.sliderType = NSSliderTypeCircular;
    add(@"slider, dial", s, NSMakeSize(32, 32));
    NSStepper *st = [[NSStepper alloc] initWithFrame:NSZeroRect];
    add(@"stepper", st, NSMakeSize(20, 28));
    NSSwitch *sw = [[NSSwitch alloc] initWithFrame:NSZeroRect];
    add(@"switch, off", sw, NSMakeSize(54, 24));
    sw = [[NSSwitch alloc] initWithFrame:NSZeroRect];
    sw.state = NSControlStateValueOn;
    add(@"switch, on", sw, NSMakeSize(54, 24));
    NSComboBox *combo = [[NSComboBox alloc] initWithFrame:NSZeroRect];
    [combo addItemsWithObjectValues:@[ @"Inter", @"Fragment Mono" ]];
    [combo selectItemAtIndex:0];
    add(@"combo box", combo, NSMakeSize(120, 24));
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@""];
    [menu addItemWithTitle:@"Export" action:NULL keyEquivalent:@""];
    NSComboButton *cb = [NSComboButton comboButtonWithTitle:@"Share" menu:menu target:NSApp action:@selector(description)];
    add(@"combo button", cb, NSMakeSize(100, 24));
}

/* A control's states that show nothing of their own: a combo box takes the keyboard in its field. */
static BOOL
applies(NSString *name, NSView *v, int state)
{
    if ([v isKindOfClass:[NSComboBox class]])
        return state != PRESSED && state != FOCUSED;
    return YES;
}

static void
save(NSString *folder, NSString *file, NSArray<NSArray *> *rows, NSAppearance *look)
{
    CGFloat height = 40, room[STATES + 1] = {150}, *widths = room;
    for (NSArray *row in rows)
        for (int s = 0; s < STATES; s++)
            if (row[s] != NSNull.null)
                widths[s + 1] = MAX(widths[s + 1], [row[s] size].width + 14);
    CGFloat width = 20;
    for (int s = 0; s <= STATES; s++)
        width += widths[s];
    for (NSArray *row in rows)
        height += [row[0] size].height + 4;
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)width * 2
        pixelsHigh:(NSInteger)height * 2 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
        colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    rep.size = NSMakeSize(width, height);
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    [look performAsCurrentDrawingAppearance:^{
      [NSColor.windowBackgroundColor setFill];
      NSRectFill(NSMakeRect(0, 0, width, height));
      NSDictionary *a = @{NSFontAttributeName : [NSFont monospacedSystemFontOfSize:9 weight:NSFontWeightRegular],
                          NSForegroundColorAttributeName : NSColor.secondaryLabelColor};
      CGFloat x = 10 + widths[0], y = height - 24;
      for (int s = 0; s < STATES; x += widths[++s])
          [state_names[s].uppercaseString drawAtPoint:NSMakePoint(x + 4, y) withAttributes:a];
      for (NSUInteger i = 0; i < rows.count; i++) {
          CGFloat h = [rows[i][0] size].height;
          y -= h + 4;
          [names[i] drawAtPoint:NSMakePoint(10, y + h / 2 - 6) withAttributes:a];
          x = 10 + widths[0];
          for (int s = 0; s < STATES; x += widths[++s])
              if (rows[i][s] != NSNull.null)
                  [(NSBitmapImageRep *)rows[i][s] drawInRect:NSMakeRect(x, y, [rows[i][s] size].width, h)];
      }
    }];
    [NSGraphicsContext restoreGraphicsState];
    [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}]
        writeToFile:[folder stringByAppendingPathComponent:file] atomically:YES];
}

static void
over(NSColor *top, const CGFloat *under, CGFloat *out)
{
    NSColor *c = [top colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    CGFloat a = c.alphaComponent, v[3] = {c.redComponent, c.greenComponent, c.blueComponent};
    for (int i = 0; i < 3; i++)
        out[i] = v[i] * a + (under ? under[i] * (1 - a) : 0);
}

static void
pairing(NSString *name, NSColor *a, NSColor *b, double least)
{
    CGFloat under[3], c[3];
    over(b, NULL, under);
    over(a, under, c);
    double r = contrast(c, under);
    if (r < least)
        failures++;
    printf("  %s: %s\n", name.UTF8String, r >= least ? [NSString stringWithFormat:@"at least %.1f", least].UTF8String
                                                     : [NSString stringWithFormat:@"FAILED, %.2f, needs %.1f", r, least].UTF8String);
}

int
main(int argc, char **argv)
{
    setenv("FINCH_THEME", "Fieldwork", 1);
    @autoreleasepool {
        NSString *folder = argc > 2 ? @(argv[2]) : nil;
        [NSApplication sharedApplication];
        window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 220, 120) styleMask:NSWindowStyleMaskTitled
                                               backing:NSBackingStoreBuffered defer:YES];
        sheet = [[Sheet alloc] initWithFrame:NSMakeRect(0, 0, 220, 120)];
        window.contentView = sheet;
        [window makeKeyWindow];
        printf("key window: %d\n", window.isKeyWindow);
        for (int night = 0; night < 2; night++) {
            NSAppearance *look = [NSAppearance appearanceNamed:night ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
            window.appearance = look;
            printf("%s\n", night ? "Night" : "Day");
            make_controls();
            NSMutableArray *rows = [NSMutableArray array];
            for (NSUInteger i = 0; i < controls.count; i++) {
                NSView *v = controls[i];
                [sheet addSubview:v];
                NSMutableArray *row = [NSMutableArray array];
                NSMutableString *line = [NSMutableString string];
                for (int s = 0; s < STATES; s++) {
                    if (!applies(names[i], v, s)) {
                        [row addObject:NSNull.null];
                        continue;
                    }
                    NSBitmapImageRep *rep = in_state(v, s);
                    [row addObject:rep ?: (id)NSNull.null];
                    if (!rep) {
                        [line appendFormat:@" %@ NO PICTURE", state_names[s]];
                        failures++;
                    } else if (s != REST) {
                        long differ, strongly;
                        compare(row[0], rep, &differ, &strongly);
                        BOOL ok = s == FOCUSED ? strongly >= 60 : differ >= 20;
                        [line appendFormat:@" %@%@", state_names[s],
                                           ok ? @"" : [NSString stringWithFormat:@" NOT SHOWN (%ld, %ld)", differ, strongly]];
                        failures += !ok;
                    }
                }
                printf("  %s:%s\n", [names[i] UTF8String], line.UTF8String);
                [v removeFromSuperview];
                [rows addObject:row];
            }
            if (folder)
                save(folder, [NSString stringWithFormat:@"2026-12-27-fieldwork-controls-%s.png", night ? "night" : "day"], rows, look);
            [look performAsCurrentDrawingAppearance:^{
              NSColor *slate = NSColor.controlColor, *canvas = NSColor.windowBackgroundColor;
              pairing(@"text on a control", NSColor.controlTextColor, slate, 4.5);
              pairing(@"text on a selected part", NSColor.controlTextColor, NSColor.selectedControlColor, 4.5);
              pairing(@"glyphs on a control", NSColor.secondaryLabelColor, slate, 3);
              pairing(@"accent on a control", NSColor.controlAccentColor, slate, 3);
              pairing(@"accent rule on a selected part", NSColor.controlAccentColor, NSColor.selectedControlColor, 3);
              pairing(@"focus ring on the window", NSColor.keyboardFocusIndicatorColor, canvas, 3);
              pairing(@"focus ring on a control", NSColor.keyboardFocusIndicatorColor, slate, 3);
            }];
        }
        printf("%s\n", failures ? "FAILED" : "every state shows");
    }
    return failures != 0;
}
