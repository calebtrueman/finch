/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-imagekit-views-test: ImageKit's views and panels: IKImageView's zoom, turns, flips, coordinates and images,
 * IKImageBrowserView's grid, cells, groups, selection by mouse and keys, IKFilterUIView's controls, and the defaults
 * of the slide show, the picture taker, the filter browser and the image edit panel.
 *
 * Prints everything; run it against Apple's frameworks and Finch's (DYLD_FRAMEWORK_PATH) and diff all but the first
 * line. Shows nothing on the screen: its windows are transparent and far outside it. The picture taker is never run,
 * so nothing asks for the camera. Where Finch differs on purpose (the files of userland/Quartz/ImageKit say so) or
 * macOS crashes (crop:), nothing is printed.
 */
#import <Quartz/Quartz.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <stdio.h>

static void settle(double seconds)
{
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}

static NSWindow *window(double w, double h)
{
    NSWindow *made = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, w, h)
                                                 styleMask:NSWindowStyleMaskBorderless
                                                   backing:NSBackingStoreBuffered
                                                     defer:NO];
    made.releasedWhenClosed = NO;
    made.alphaValue = 0;
    made.ignoresMouseEvents = YES;
    [made setFrameOrigin:NSMakePoint(-5000, -5000)];
    return made;
}

static double tidy(double v) { return fabs(v) < 0.005 ? 0 : v; }
static const char *point(NSPoint p) { return [NSString stringWithFormat:@"%.2f,%.2f", tidy(p.x), tidy(p.y)].UTF8String; }
static const char *rect(NSRect r)
{
    return [NSString stringWithFormat:@"{%.2f,%.2f %.2fx%.2f}", tidy(r.origin.x), tidy(r.origin.y), tidy(r.size.width), tidy(r.size.height)]
        .UTF8String;
}

#pragma mark IKImageView

/* Red, with a blue lower left and a green upper right quarter. */
static CGImageRef picture(int w, int h)
{
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, w, h, 8, 0, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    CGContextSetRGBFillColor(c, 1, 0, 0, 1);
    CGContextFillRect(c, CGRectMake(0, 0, w, h));
    CGContextSetRGBFillColor(c, 0, 0, 1, 1);
    CGContextFillRect(c, CGRectMake(0, 0, w / 2, h / 2));
    CGContextSetRGBFillColor(c, 0, 1, 0, 1);
    CGContextFillRect(c, CGRectMake(w / 2, h / 2, w / 2, h / 2));
    CGImageRef made = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    return made;
}

static void pixels(const char *what, CGImageRef image)
{
    if (!image) {
        printf("  %s: no image\n", what);
        return;
    }
    size_t w = CGImageGetWidth(image), h = CGImageGetHeight(image);
    unsigned char *data = calloc(4, w * h);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(data, w, h, 8, w * 4, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    CGContextDrawImage(c, CGRectMake(0, 0, w, h), image);
    printf("  %s %zux%zu:", what, w, h);
    static const double at[4][2] = {{.25, .25}, {.75, .25}, {.25, .75}, {.75, .75}};
    for (int i = 0; i < 4; i++) {
        unsigned char *p = data + 4 * ((size_t)(at[i][1] * h) * w + (size_t)(at[i][0] * w));
        printf(" %s", p[3] < 128 ? "clear" : p[0] > 200 ? "red" : p[1] > 200 ? "green" : p[2] > 200 ? "blue" : "other");
    }
    printf("\n");
    CGContextRelease(c);
    free(data);
}

static void state(const char *what, IKImageView *v)
{
    [v.window displayIfNeeded];
    settle(0.3);
    NSSize size = v.imageSize;
    printf("%s: zoom %.4f angle %.3f size %.3f x %.3f\n", what, v.zoomFactor, v.rotationAngle, size.width, size.height);
}

static void places(const char *what, IKImageView *v)
{
    state(what, v);
    printf("  view 0,0 -> %s", point([v convertViewPointToImagePoint:NSZeroPoint]));
    printf("  200,100 -> %s", point([v convertViewPointToImagePoint:NSMakePoint(200, 100)]));
    printf("  image 0,0 -> %s", point([v convertImagePointToViewPoint:NSZeroPoint]));
    printf("  50,30 -> %s", point([v convertImagePointToViewPoint:NSMakePoint(50, 30)]));
    printf("  rect -> %s", rect([v convertViewRectToImageRect:NSMakeRect(10, 20, 30, 40)]));
    printf(" %s\n", rect([v convertImageRectToViewRect:NSMakeRect(10, 20, 30, 40)]));
}

static void image_view(void)
{
    printf("== IKImageView\n");
    IKImageView *v = [[IKImageView alloc] initWithFrame:NSMakeRect(0, 0, 200, 150)];
    NSColor *gray = [v.backgroundColor colorUsingColorSpace:NSColorSpace.genericGamma22GrayColorSpace];
    printf("delegate %d mode %s autoresizes %d scrollers %d %d %d drags %d editable %d opens %d correction %d gray %.2f\n", v.delegate != nil,
           v.currentToolMode.UTF8String, v.autoresizes, v.hasHorizontalScroller, v.hasVerticalScroller, v.autohidesScrollers,
           v.supportsDragAndDrop, v.editable, v.doubleClickOpensImageEditPanel, v.imageCorrection != nil, gray.whiteComponent);
    printf("image %d properties %d flipped %d opaque %d first responder %d\n", v.image != NULL, v.imageProperties != nil, v.isFlipped,
           v.isOpaque, v.acceptsFirstResponder);
    places("empty", v);
    NSWindow *w = window(200, 150);
    [w.contentView addSubview:v];

    CGImageRef big = picture(400, 200), small = picture(100, 50);
    [v setImage:big imageProperties:@{@"a" : @1}];
    printf("the same image %d, properties %s\n", v.image == big, [[v.imageProperties description] UTF8String]);
    state("set", v);
    [v zoomImageToFit:nil];
    places("fit", v);
    [v zoomImageToActualSize:nil];
    places("actual size", v);
    for (int i = 0; i < 4; i++) {
        [v zoomIn:nil];
        state("in", v);
    }
    for (int i = 0; i < 7; i++) {
        [v zoomOut:nil];
        state("out", v);
    }
    static const double zooms[] = {2, .5, .25, .001, 1000, 5000, 0, -1};
    for (size_t i = 0; i < sizeof zooms / sizeof *zooms; i++) {
        char what[40];
        snprintf(what, sizeof what, "zoom %g", zooms[i]);
        v.zoomFactor = zooms[i];
        places(what, v);
    }
    [v setImageZoomFactor:2 centerPoint:NSMakePoint(50, 30)];
    places("zoom 2 at 50,30", v);
    [v scrollToPoint:NSMakePoint(10, 20)];
    [v scrollToRect:NSMakeRect(300, 100, 50, 50)];
    places("scrolled", v);
    [v zoomImageToRect:NSMakeRect(100, 50, 100, 50)];
    state("to rect", v);
    [v zoomImageToRect:NSMakeRect(300, 150, 100, 20)];
    state("to wide rect", v);

    [v zoomImageToActualSize:nil];
    v.rotationAngle = .5;
    state("turned .5", v);
    v.rotationAngle = 7;
    state("turned 7", v);
    [v setRotationAngle:-1 centerPoint:NSMakePoint(20, 20)];
    state("turned -1", v);
    v.rotationAngle = 0;
    [v zoomImageToActualSize:nil];
    places("not turned", v);
    [v rotateImageLeft:nil];
    places("left", v);
    [v rotateImageRight:nil];
    places("right", v);
    [v rotateImageRight:nil];
    places("right", v);
    [v rotateImageLeft:nil];
    [v flipImageHorizontal:nil];
    places("flipped", v);
    [v rotateImageLeft:nil];
    places("and left", v);
    [v rotateImageRight:nil];
    [v flipImageHorizontal:nil];
    [v flipImageVertical:nil];
    places("flipped vertically", v);

    [v setImage:small imageProperties:nil];
    places("small", v);
    printf("properties %d\n", v.imageProperties != nil);
    [v zoomImageToFit:nil];
    places("small fit", v);
    v.autoresizes = YES;
    places("autoresizes", v);
    [v setFrameSize:NSMakeSize(300, 300)];
    places("bigger", v);
    v.autoresizes = NO;
    [v setFrameSize:NSMakeSize(200, 150)];
    places("as before", v);

    for (int o = 0; o <= 9; o++) {
        char what[40];
        snprintf(what, sizeof what, "orientation %d", o);
        [v setImage:small imageProperties:@{@"Orientation" : @(o), @"DPIWidth" : @72, @"DPIHeight" : @(o == 9 ? 144 : 72)}];
        state(what, v);
        [v zoomImageToActualSize:nil];
        if (o < 9)
            places(what, v);
        pixels("image", v.image);
        [v rotateImageLeft:nil];
        state("  left", v);
    }
    [v setImage:small imageProperties:@{}];
    v.rotationAngle = M_PI_2;
    pixels("quarter turn", v.image);
    v.rotationAngle = 0;
    pixels("none", v.image);
    [v setImage:small imageProperties:@{}];
    [v flipImageHorizontal:nil];
    pixels("flipped", v.image);

    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"finch-imagekit-views-test.png"];
    NSURL *url = [NSURL fileURLWithPath:path];
    CGImageDestinationRef file = CGImageDestinationCreateWithURL((__bridge CFURLRef)url, CFSTR("public.png"), 1, NULL);
    CGImageDestinationAddImage(file, big, NULL);
    CGImageDestinationFinalize(file);
    CFRelease(file);
    [v setImageWithURL:url];
    state("from a file", v);
    printf("  width %s model %s\n", [[v.imageProperties[@"PixelWidth"] description] UTF8String], [v.imageProperties[@"ColorModel"] UTF8String]);
    [NSFileManager.defaultManager removeItemAtPath:path error:NULL];
    [v setImage:NULL imageProperties:nil];
    places("none", v);

    for (NSString *mode in @[
             IKToolModeNone, IKToolModeMove, IKToolModeSelect, IKToolModeSelectRect, IKToolModeSelectEllipse, IKToolModeSelectLasso,
             IKToolModeCrop, IKToolModeRotate, IKToolModeAnnotate, @"foo"
         ]) {
        v.currentToolMode = mode;
        printf("mode %s: %s\n", mode.UTF8String, v.currentToolMode.UTF8String);
    }
    v.hasHorizontalScroller = v.hasVerticalScroller = v.autohidesScrollers = YES;
    v.editable = v.supportsDragAndDrop = v.doubleClickOpensImageEditPanel = YES;
    v.backgroundColor = NSColor.redColor;
    printf("set: scrollers %d %d %d editable %d drags %d opens %d red %d\n", v.hasHorizontalScroller, v.hasVerticalScroller,
           v.autohidesScrollers, v.editable, v.supportsDragAndDrop, v.doubleClickOpensImageEditPanel,
           [v.backgroundColor isEqual:NSColor.redColor]);
    CALayer *overlay = [CALayer layer];
    [v setOverlay:overlay forType:IKOverlayTypeImage];
    printf("overlays %d %d\n", [v overlayForType:IKOverlayTypeImage] == overlay, [v overlayForType:IKOverlayTypeBackground] != nil);
    [v setOverlay:nil forType:IKOverlayTypeImage];
    printf("overlay %d\n", [v overlayForType:IKOverlayTypeImage] != nil);

    [v removeFromSuperview];
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 200, 150)];
    scroll.documentView = v;
    [w.contentView addSubview:scroll];
    printf("in a scroll view: %d %d %d\n", v.hasHorizontalScroller, v.hasVerticalScroller, v.autohidesScrollers);
    v.hasHorizontalScroller = v.hasVerticalScroller = v.autohidesScrollers = YES;
    printf("set: %d %d %d, its %d %d %d\n", v.hasHorizontalScroller, v.hasVerticalScroller, v.autohidesScrollers,
           scroll.hasHorizontalScroller, scroll.hasVerticalScroller, scroll.autohidesScrollers);

    NSKeyedArchiver *archiver = [[NSKeyedArchiver alloc] initRequiringSecureCoding:NO];
    [archiver encodeObject:v forKey:@"root"];
    NSKeyedUnarchiver *reader = [[NSKeyedUnarchiver alloc] initForReadingFromData:archiver.encodedData error:NULL];
    reader.requiresSecureCoding = NO;
    v.currentToolMode = IKToolModeMove;
    IKImageView *read = [reader decodeObjectForKey:@"root"];
    printf("read: mode %s editable %d drags %d opens %d red %d\n", read.currentToolMode.UTF8String, read.editable, read.supportsDragAndDrop,
           read.doubleClickOpensImageEditPanel,
           [[read.backgroundColor colorUsingColorSpace:NSColorSpace.sRGBColorSpace] redComponent] > .9);
    CGImageRelease(big);
    CGImageRelease(small);
}

#pragma mark IKImageBrowserView

@interface Item : NSObject
@property(copy) NSString *uid, *title;
@property(strong) id picture;
@end
@implementation Item
- (NSString *)imageUID { return _uid; }
- (NSString *)imageRepresentationType { return IKImageBrowserNSImageRepresentationType; }
- (id)imageRepresentation { return _picture; }
- (NSString *)imageTitle { return _title; }
- (NSString *)imageSubtitle { return @"Sub"; }
@end

@interface Source : NSObject
@property(strong) NSArray *items;
@property int groups, style;
@end
static const char *indexes(NSIndexSet *set)
{
    NSMutableString *text = [NSMutableString stringWithString:@"{"];
    [set enumerateRangesUsingBlock:^(NSRange r, BOOL *stop) {
        [text appendFormat:r.length > 1 ? @" %lu-%lu" : @" %lu", (unsigned long)r.location, (unsigned long)NSMaxRange(r) - 1];
    }];
    return [text stringByAppendingString:@" }"].UTF8String;
}
@implementation Source
- (NSUInteger)numberOfItemsInImageBrowser:(IKImageBrowserView *)browser { return _items.count; }
- (id)imageBrowser:(IKImageBrowserView *)browser itemAtIndex:(NSUInteger)i { return _items[i]; }
- (NSUInteger)numberOfGroupsInImageBrowser:(IKImageBrowserView *)browser { return _groups; }
- (NSDictionary *)imageBrowser:(IKImageBrowserView *)browser groupAtIndex:(NSUInteger)i
{
    return @{
        IKImageBrowserGroupRangeKey : [NSValue valueWithRange:NSMakeRange(i * 3, 3)],
        IKImageBrowserGroupTitleKey : @"Group",
        IKImageBrowserGroupStyleKey : @(_style)
    };
}
- (void)imageBrowserSelectionDidChange:(IKImageBrowserView *)browser
{
    printf("  selection changed: %s\n", indexes(browser.selectionIndexes));
}
- (void)imageBrowser:(IKImageBrowserView *)browser cellWasDoubleClickedAtIndex:(NSUInteger)i { printf("  double click %lu\n", (unsigned long)i); }
- (void)imageBrowser:(IKImageBrowserView *)browser cellWasRightClickedAtIndex:(NSUInteger)i withEvent:(NSEvent *)event
{
    printf("  right click %lu\n", (unsigned long)i);
}
- (void)imageBrowser:(IKImageBrowserView *)browser backgroundWasRightClickedWithEvent:(NSEvent *)event { printf("  right click outside\n"); }
- (void)imageBrowser:(IKImageBrowserView *)browser removeItemsAtIndexes:(NSIndexSet *)set { printf("  remove %s\n", indexes(set)); }
@end

static NSArray *items(int count, NSSize size)
{
    NSMutableArray *made = [NSMutableArray array];
    for (int i = 0; i < count; i++) {
        Item *item = [Item new];
        item.uid = [NSString stringWithFormat:@"item %d", i];
        item.title = @"Title";
        item.picture = [NSImage imageWithSize:i == 1 ? NSMakeSize(200, 80) : size
                                      flipped:NO
                               drawingHandler:^BOOL(NSRect r) {
                                   [NSColor.redColor set];
                                   NSRectFill(r);
                                   return YES;
                               }];
        [made addObject:item];
    }
    return made;
}

static IKImageBrowserView *browser(Source *source, int count, NSSize picture, double w, double h, BOOL scrolls)
{
    NSWindow *made = window(w, h);
    IKImageBrowserView *b = [[IKImageBrowserView alloc] initWithFrame:NSMakeRect(0, 0, w, h)];
    if (scrolls) {
        NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, w, h)];
        scroll.hasVerticalScroller = YES;
        scroll.scrollerStyle = NSScrollerStyleOverlay;
        scroll.documentView = b;
        [made.contentView addSubview:scroll];
    } else {
        [made.contentView addSubview:b];
    }
    [made orderBack:nil];
    source.items = items(count, picture);
    b.dataSource = source;
    b.delegate = source;
    return b;
}

static void grid(const char *what, IKImageBrowserView *b)
{
    [b.window displayIfNeeded];
    settle(0.2);
    printf("%s: view %s cell %s gap %.2f x %.2f zoom %.3f, %lu rows %lu columns\n", what, rect(b.frame), NSStringFromSize(b.cellSize).UTF8String,
           b.intercellSpacing.width, b.intercellSpacing.height, b.zoomValue, (unsigned long)b.numberOfRows, (unsigned long)b.numberOfColumns);
    NSUInteger count = [(Source *)b.dataSource items].count;
    printf("  items");
    for (NSUInteger i = 0; i < MIN(count, 10); i++)
        printf(" %s", rect([b itemFrameAtIndex:i]));
    printf("\n");
    if (strncmp(what, "zoom", 4)) /* macOS leaves some other part in view */
        printf("  seen %s", indexes(b.visibleItemIndexes));
    if (count > 1) {
        NSRect frame = [b itemFrameAtIndex:1];
        printf(" at 1 %ld column 1 %s", (long)[b indexOfItemAtPoint:NSMakePoint(NSMidX(frame), NSMidY(frame))], rect([b rectOfColumn:1]));
    }
    printf("\n");
}

static void cell(const char *what, IKImageBrowserView *b, NSUInteger i, BOOL text)
{
    IKImageBrowserCell *c = [b cellForItemAtIndex:i];
    printf("  %s: cell %s container %s image %s selection %s\n", what, rect(c.frame), rect(c.imageContainerFrame), rect(c.imageFrame),
           rect(c.selectionFrame));
    /* the title's own size is the font's */
    if (text)
        printf("  title %.1f above, %.1f from the middle, subtitle %s; alignment %d state %d opacity %.1f selected %d index %lu\n",
               NSMinY(c.selectionFrame) - NSMaxY(c.titleFrame), tidy(round(NSMidX(c.titleFrame) - NSMidX(c.selectionFrame))),
               rect(c.subtitleFrame), (int)c.imageAlignment, (int)c.cellState, c.opacity, c.isSelected,
               (unsigned long)c.indexOfRepresentedItem);
}

static void press(IKImageBrowserView *b, unichar c, NSUInteger flags)
{
    NSString *text = [NSString stringWithCharacters:&c length:1];
    printf("key %04x %lx\n", c, (unsigned long)flags >> 16);
    [b keyDown:[NSEvent keyEventWithType:NSEventTypeKeyDown
                                      location:NSZeroPoint
                                 modifierFlags:flags
                                     timestamp:0
                                  windowNumber:b.window.windowNumber
                                       context:nil
                                    characters:text
                   charactersIgnoringModifiers:text
                                     isARepeat:NO
                                       keyCode:0]];
}

static NSEvent *mouse(IKImageBrowserView *b, NSEventType type, NSPoint at, NSUInteger flags, int clicks)
{
    return [NSEvent mouseEventWithType:type
                              location:[b convertPoint:at toView:nil]
                         modifierFlags:flags
                             timestamp:0
                          windowNumber:b.window.windowNumber
                               context:nil
                           eventNumber:0
                            clickCount:clicks
                              pressure:type == NSEventTypeLeftMouseDown];
}

static NSPoint middle(IKImageBrowserView *b, int i)
{
    NSRect r = i < 0 ? NSMakeRect(0, 0, 4, 4) : [b itemFrameAtIndex:i];
    return NSMakePoint(NSMidX(r), NSMidY(r));
}

static void click(IKImageBrowserView *b, int i, NSUInteger flags, int clicks)
{
    printf("click %d %lx x%d\n", i, (unsigned long)flags >> 16, clicks);
    NSEvent *up = mouse(b, NSEventTypeLeftMouseUp, middle(b, i), flags, clicks);
    [NSApp postEvent:up atStart:NO];
    [b mouseDown:mouse(b, NSEventTypeLeftMouseDown, middle(b, i), flags, clicks)];
    [b mouseUp:up];
    [NSApp discardEventsMatchingMask:NSEventMaskAny beforeEvent:nil];
}

/* Turning an image that was zoomed keeps what is in the middle of the view there. */
static void image_turned(void)
{
    puts("turned");
    for (int i = 0; i < 2; i++) {
        NSWindow *w = window(260, 200);
        IKImageView *v = [[IKImageView alloc] initWithFrame:NSMakeRect(0, 0, 260, 200)];
        [w.contentView addSubview:v];
        [w orderBack:nil];
        CGImageRef image = picture(180, 168);
        [v setImage:image imageProperties:nil];
        CGImageRelease(image);
        if (i)
            v.zoomFactor = w.backingScaleFactor;
        else
            [v zoomImageToFit:nil];
        settle(0.2);
        NSPoint before = [v convertViewPointToImagePoint:NSMakePoint(130, 100)];
        v.rotationAngle = 0.3;
        settle(0.2);
        NSPoint after = [v convertViewPointToImagePoint:NSMakePoint(130, 100)];
        printf("  the middle stays %d\n", hypot(before.x - after.x, before.y - after.y) < 2);
        [w orderOut:nil];
    }
}

static void image_browser(void)
{
    printf("== IKImageBrowserView\n");
    IKImageBrowserView *b = [[IKImageBrowserView alloc] initWithFrame:NSMakeRect(0, 0, 600, 400)];
    printf("style %lu original size %d resizing %lu several %d none %d reorders %d animates %d drops on %d at %lu %d quick look %d\n",
           (unsigned long)b.cellsStyleMask, b.constrainsToOriginalSize, (unsigned long)b.contentResizingMask, b.allowsMultipleSelection,
           b.allowsEmptySelection, b.allowsReordering, b.animates, b.allowsDroppingOnItems, (unsigned long)b.indexAtLocationOfDroppedItem,
           b.dropOperation, b.canControlQuickLookPanel);
    printf("flipped %d opaque %d first responder %d layers %d %d drop delegate %d zoom %.2f cell %s gap %s\n", b.isFlipped, b.isOpaque,
           b.acceptsFirstResponder, b.backgroundLayer != nil, b.foregroundLayer != nil, b.draggingDestinationDelegate != nil, b.zoomValue,
           NSStringFromSize(b.cellSize).UTF8String, NSStringFromSize(b.intercellSpacing).UTF8String);
    for (NSString *key in @[ IKImageBrowserBackgroundColorKey, IKImageBrowserSelectionColorKey, IKImageBrowserCellsOutlineColorKey ]) {
        NSColor *color = [[b valueForKey:key] colorUsingColorSpace:NSColorSpace.deviceRGBColorSpace];
        printf("%s %.2f %.2f %.2f %.2f\n", key.UTF8String, color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent);
    }
    for (NSString *key in @[
             IKImageBrowserCellsTitleAttributesKey, IKImageBrowserCellsHighlightedTitleAttributesKey, IKImageBrowserCellsSubtitleAttributesKey
         ]) {
        NSDictionary *look = [b valueForKey:key];
        NSColor *color = look[NSForegroundColorAttributeName];
        NSParagraphStyle *style = look[NSParagraphStyleAttributeName];
        printf("%s %g points, red %.2f, alignment %d breaks %d\n", key.UTF8String, [look[NSFontAttributeName] pointSize], color.redComponent,
               (int)style.alignment, (int)style.lineBreakMode);
    }
    for (NSString *name in [b.exposedBindings sortedArrayUsingSelector:@selector(compare:)])
        if ([b respondsToSelector:NSSelectorFromString(name)] || [name isEqual:NSContentBinding] || [name hasPrefix:@"cells"])
            printf("binding %s %s\n", name.UTF8String, class_getName([b valueClassForBinding:name]));

    Source *source = [Source new];
    NSSize square = NSMakeSize(80, 80);
    b = browser(source, 10, square, 600, 400, YES);
    [b reloadData];
    grid("ten", b);
    cell("1", b, 1, YES);
    for (double z = 0; z <= 1.01; z += 0.25) {
        char what[40];
        snprintf(what, sizeof what, "zoom %.3f", z);
        b.zoomValue = z;
        grid(what, b);
        cell("1", b, 1, NO);
    }
    for (int style = 0; style < 16; style++) {
        source = [Source new];
        b = browser(source, 10, square, 400, 300, YES);
        b.cellSize = NSMakeSize(70, 50);
        b.cellsStyleMask = style;
        [b reloadData];
        char what[40];
        snprintf(what, sizeof what, "style %d", style);
        grid(what, b);
        cell("1", b, 1, YES);
    }
    b.intercellSpacing = NSMakeSize(7, 9);
    grid("gaps", b);
    b.contentResizingMask = NSViewWidthSizable;
    printf("resizing %lu\n", (unsigned long)b.contentResizingMask);
    b.contentResizingMask = 0;

    source = [Source new];
    b = browser(source, 10, square, 400, 300, YES);
    b.cellsStyleMask = IKCellsStyleTitled;
    NSMutableDictionary *look = [[b valueForKey:IKImageBrowserCellsTitleAttributesKey] mutableCopy];
    look[NSFontAttributeName] = [NSFont systemFontOfSize:20];
    [b setValue:look forKey:IKImageBrowserCellsTitleAttributesKey];
    [b reloadData];
    grid("a bigger title", b);

    for (int n = 0; n < 6; n++) {
        source = [Source new];
        b = browser(source, n, square, 400, 300, YES);
        [b reloadData];
        char what[40];
        snprintf(what, sizeof what, "%d items", n);
        grid(what, b);
    }
    static const NSSize sizes[] = {{80, 80}, {50, 100}, {100, 50}, {10, 10}, {1000, 30}, {30, 1000}};
    for (size_t i = 0; i < sizeof sizes / sizeof *sizes; i++)
        for (int original = 0; original < 2; original++) {
            source = [Source new];
            b = browser(source, 2, sizes[i], 400, 300, YES);
            b.cellSize = NSMakeSize(70, 50);
            b.constrainsToOriginalSize = original;
            [b reloadData];
            [b.window displayIfNeeded];
            settle(0.2);
            char what[40];
            snprintf(what, sizeof what, "%g x %g%s", sizes[i].width, sizes[i].height, original ? " at most" : "");
            cell(what, b, 0, NO);
        }
    source = [Source new];
    b = browser(source, 10, square, 400, 300, NO);
    b.cellSize = NSMakeSize(130, 130);
    [b reloadData];
    grid("without a scroll view", b);

    for (int style = 0; style < 2; style++)
        for (int gap = 10; gap <= 20; gap += 10) {
            source = [Source new];
            b = browser(source, 10, square, 400, 300, YES);
            b.cellSize = NSMakeSize(60, 60);
            b.intercellSpacing = NSMakeSize(gap, gap);
            source.groups = 3;
            source.style = style;
            [b reloadData];
            char what[40];
            snprintf(what, sizeof what, "groups %d gap %d", style, gap);
            grid(what, b);
            printf("expanded %d %d\n", [b isGroupExpandedAtIndex:0], [b isGroupExpandedAtIndex:1]);
            [b collapseGroupAtIndex:1];
            printf("expanded %d %d\n", [b isGroupExpandedAtIndex:0], [b isGroupExpandedAtIndex:1]);
            grid("collapsed", b);
            [b expandGroupAtIndex:1];
            grid("expanded", b);
        }

    source = [Source new];
    b = browser(source, 40, square, 400, 300, YES);
    [b reloadData];
    grid("forty", b);
    NSClipView *clip = (NSClipView *)b.superview;
    printf("at %g", clip.bounds.origin.y);
    for (NSNumber *i in @[ @39, @20, @0 ]) {
        [b scrollIndexToVisible:i.intValue];
        settle(0.8);
        printf(", %d at %g", i.intValue, clip.bounds.origin.y);
    }
    printf("\n");

    source = [Source new];
    b = browser(source, 10, square, 400, 300, YES);
    b.cellSize = NSMakeSize(60, 60);
    [b reloadData];
    grid("sixty", b);
    for (double y = 0; y < 300; y += 37)
        printf("rows at %g: %s\n", y, indexes([b rowIndexesInRect:NSMakeRect(0, y, 400, 1)]));
    printf("rows %s row 1 %s\n", indexes([b rowIndexesInRect:b.bounds]), rect([b rectOfRow:1]));

    [b.window makeFirstResponder:b];
    const NSUInteger shift = NSEventModifierFlagShift, command = NSEventModifierFlagCommand;
    press(b, NSRightArrowFunctionKey, 0);
    press(b, NSRightArrowFunctionKey, 0);
    press(b, NSDownArrowFunctionKey, 0);
    press(b, NSRightArrowFunctionKey, shift);
    press(b, NSDownArrowFunctionKey, shift);
    press(b, NSLeftArrowFunctionKey, 0);
    press(b, NSUpArrowFunctionKey, 0);
    press(b, NSUpArrowFunctionKey, 0);
    press(b, NSHomeFunctionKey, 0);
    press(b, NSEndFunctionKey, 0);
    press(b, ' ', 0);
    press(b, 0x7f, 0);
    press(b, NSDeleteFunctionKey, 0);
    click(b, 3, 0, 1);
    click(b, 5, command, 1);
    click(b, 5, command, 1);
    click(b, 7, shift, 1);
    click(b, 1, shift, 1);
    click(b, 2, 0, 2);
    printf("right clicks\n");
    [b rightMouseDown:mouse(b, NSEventTypeRightMouseDown, middle(b, 4), 0, 1)];
    [b rightMouseDown:mouse(b, NSEventTypeRightMouseDown, middle(b, -1), 0, 1)];
    click(b, -1, 0, 1);
    printf("select all\n");
    [b selectAll:nil];
    printf("one at most\n");
    b.allowsMultipleSelection = NO;
    click(b, 3, 0, 1);
    click(b, 5, command, 1);
    [b selectAll:nil];
    b.allowsEmptySelection = NO;
    click(b, 3, 0, 1);
    click(b, -1, 0, 1);
    click(b, 3, command, 1);
    printf("set\n");
    [b setSelectionIndexes:[NSIndexSet indexSetWithIndex:2] byExtendingSelection:NO];
    [b setSelectionIndexes:[NSIndexSet indexSetWithIndex:4] byExtendingSelection:YES];
    [b setSelectionIndexes:[NSIndexSet indexSetWithIndex:4] byExtendingSelection:YES];
    [b setSelectionIndexes:[NSIndexSet indexSetWithIndex:40] byExtendingSelection:NO];
    [b setSelectionIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(1, 3)] byExtendingSelection:NO];
    IKImageBrowserCell *third = [b cellForItemAtIndex:3];
    printf("cell selected %d item %d browser %d layers %d\n", third.isSelected, third.representedItem == source.items[3],
           third.imageBrowserView == b, [third layerForType:IKImageBrowserCellSelectionLayer] != nil);
    printf("reloads\n");
    [b reloadData];
    printf("same cell %d\n", third == [b cellForItemAtIndex:3]);
    source.items = [source.items subarrayWithRange:NSMakeRange(1, 9)];
    [b reloadData];
    printf("same cell %d\n", third == [b cellForItemAtIndex:2]);
    source.items = [source.items subarrayWithRange:NSMakeRange(4, 2)];
    [b reloadData];
    @try {
        printf("beyond: %d\n", [b cellForItemAtIndex:9] != nil);
    } @catch (NSException *e) {
        printf("beyond: %s\n", e.name.UTF8String);
    }
    [b setDropIndex:3 dropOperation:IKImageBrowserDropOn];
    printf("drop %lu %d", (unsigned long)b.indexAtLocationOfDroppedItem, b.dropOperation);
    [b setDropIndex:4 dropOperation:IKImageBrowserDropBefore];
    b.draggingDestinationDelegate = source;
    printf(", %lu %d, delegate %d\n", (unsigned long)b.indexAtLocationOfDroppedItem, b.dropOperation, b.draggingDestinationDelegate == source);

    b = [[IKImageBrowserView alloc] initWithFrame:NSMakeRect(0, 0, 100, 80)];
    b.cellsStyleMask = IKCellsStyleShadowed | IKCellsStyleTitled;
    b.allowsMultipleSelection = NO;
    b.animates = b.constrainsToOriginalSize = b.allowsReordering = YES;
    b.cellSize = NSMakeSize(50, 60);
    NSKeyedArchiver *archiver = [[NSKeyedArchiver alloc] initRequiringSecureCoding:NO];
    [archiver encodeObject:b forKey:@"root"];
    NSKeyedUnarchiver *reader = [[NSKeyedUnarchiver alloc] initForReadingFromData:archiver.encodedData error:NULL];
    reader.requiresSecureCoding = NO;
    b = [reader decodeObjectForKey:@"root"];
    printf("read: style %lu several %d none %d animates %d original size %d reorders %d cell %s\n", (unsigned long)b.cellsStyleMask,
           b.allowsMultipleSelection, b.allowsEmptySelection, b.animates, b.constrainsToOriginalSize, b.allowsReordering,
           NSStringFromSize(b.cellSize).UTF8String);
}

#pragma mark Running

#pragma mark IKFilterUIView

/* A filter with the kinds of input that built-in filters seldom have, and one with a view of its own. */
@interface TestFilter : CIFilter
@property(strong) NSNumber *inputFlag, *inputAngle;
@property(strong) NSAffineTransform *inputTransform;
@property(strong) NSString *inputText;
@end
@implementation TestFilter
+ (NSDictionary *)customAttributes
{
    return @{
        @"inputFlag" : @{kCIAttributeClass : @"NSNumber", kCIAttributeType : kCIAttributeTypeBoolean, kCIAttributeDefault : @NO},
        @"inputAngle" : @{kCIAttributeClass : @"NSNumber", kCIAttributeType : kCIAttributeTypeAngle, kCIAttributeDefault : @1},
        @"inputTransform" : @{kCIAttributeClass : @"NSAffineTransform", kCIAttributeDefault : NSAffineTransform.transform},
        @"inputText" : @{kCIAttributeClass : @"NSString", kCIAttributeDefault : @""},
    };
}
- (CIImage *)outputImage { return nil; }
@end

@interface OwnView : TestFilter <IKFilterCustomUIProvider>
@end
@implementation OwnView
- (IKFilterUIView *)provideViewForUIConfiguration:(NSDictionary *)configuration excludedKeys:(NSArray *)keys
{
    printf("  asked with %lu options, without %s\n", configuration.count, [keys componentsJoinedByString:@","].UTF8String);
    return [IKFilterUIView viewWithFrame:NSMakeRect(0, 0, 12, 34) filter:self];
}
@end

static NSString *kind(NSView *v)
{
    if ([v isKindOfClass:NSSlider.class])
        return [(NSSlider *)v sliderType] == NSSliderTypeCircular ? @"knob" : @"slider";
    if ([v isKindOfClass:NSTextField.class])
        return [(NSTextField *)v isEditable] ? @"field" : [NSString stringWithFormat:@"'%@'", [(NSTextField *)v stringValue]];
    if ([v isKindOfClass:NSButton.class])
        return @"box";
    if ([v isKindOfClass:NSColorWell.class])
        return @"colour";
    if ([v isKindOfClass:NSImageView.class])
        return @"image";
    return @"parts";
}

static void controls(const char *what, CIFilter *f, NSString *flavor, NSArray *without)
{
    IKFilterUIView *v = [f viewForUIConfiguration:flavor ? @{IKUISizeFlavor : flavor} : nil excludedKeys:without];
    printf("%s %s: %s filter %d controller %d\n", what, flavor.UTF8String ?: "-", rect(v.frame), v.filter == f,
           v.objectController.content == f);
    NSMutableArray *lines = [NSMutableArray array];
    for (NSView *each in v.subviews)
        [lines addObject:[NSString stringWithFormat:@"  %@ y %.0f height %.0f", kind(each), each.frame.origin.y, each.frame.size.height]];
    [lines sortUsingSelector:@selector(compare:)];
    for (NSString *line in lines)
        printf("%s\n", line.UTF8String);
}

static id first(NSView *v, NSString *what)
{
    for (NSView *each in v.subviews)
        if ([kind(each) isEqual:what])
            return each;
    return nil;
}

static void filter_ui(void)
{
    for (NSString *name in @[ @"CIColorControls", @"CIColorMonochrome", @"CIHueAdjust", @"CIFalseColor", @"CICrop", @"CIColorMatrix", @"CIConvolution3X3" ]) {
        CIFilter *f = [CIFilter filterWithName:name];
        [f setDefaults];
        for (NSString *flavor in @[ IKUISizeMini, IKUISizeSmall, IKUISizeRegular ])
            controls(name.UTF8String, f, flavor, nil);
        controls(name.UTF8String, f, nil, @[ kCIInputImageKey ]);
    }
    TestFilter *own = [TestFilter new];
    own.inputFlag = @YES;
    own.inputAngle = @1;
    own.inputTransform = NSAffineTransform.transform;
    for (NSString *flavor in @[ IKUISizeMini, IKUISizeSmall, IKUISizeRegular ])
        for (NSString *key in @[ @"inputFlag", @"inputAngle", @"inputTransform", @"inputText" ]) {
            NSMutableArray *others = [own.inputKeys mutableCopy];
            [others removeObject:key];
            controls(key.UTF8String, own, flavor, others);
        }
    puts("own view");
    IKFilterUIView *given = [[OwnView new] viewForUIConfiguration:@{@"a" : @1, @"b" : @2} excludedKeys:@[ @"x", @"y" ]];
    printf("  %s\n", rect(given.frame));

    puts("bound");
    CIFilter *f = [CIFilter filterWithName:@"CIColorControls"];
    [f setDefaults];
    IKFilterUIView *v = [f viewForUIConfiguration:nil excludedKeys:@[ kCIInputImageKey, @"inputBrightness", @"inputContrast" ]];
    NSSlider *slider = first(v, @"slider");
    NSTextField *field = first(v, @"field");
    printf("  slider %g of %g...%g, field %s\n", slider.doubleValue, slider.minValue, slider.maxValue, field.stringValue.UTF8String);
    [f setValue:@1.5 forKey:@"inputSaturation"];
    printf("  set to 1.5: slider %g, field %s\n", slider.doubleValue, field.stringValue.UTF8String);
    [f setDefaults];
    printf("  defaults: slider %g, field %s\n", slider.doubleValue, field.stringValue.UTF8String);
    printf("  bindings %s to %s\n", [slider.exposedBindings containsObject:NSValueBinding] ? "value" : "-",
           [[slider infoForBinding:NSValueBinding][NSObservedKeyPathKey] UTF8String]);
    IKFilterUIView *plain = [IKFilterUIView viewWithFrame:NSMakeRect(1, 2, 30, 40) filter:f];
    printf("  plain %s, %lu subviews, controller %d\n", rect(plain.frame), plain.subviews.count, plain.objectController.content == f);
}

#pragma mark Panels

static const char *text(id value) { return value ? [value description].UTF8String : "(null)"; }

static void panels(void)
{
    IKSlideshow *show = IKSlideshow.sharedSlideshow;
    printf("slide show: one %d, delay %g, index %lu\n", show == IKSlideshow.sharedSlideshow, show.autoPlayDelay, show.indexOfCurrentSlideshowItem);
    [show reloadData];
    [show reloadSlideshowItemAtIndex:3];
    [show stopSlideshow:nil];
    printf("export to something else %d, to none %d\n", [IKSlideshow canExportToApplication:@"com.example.none"],
           [IKSlideshow canExportToApplication:@""]);

    IKPictureTaker *taker = IKPictureTaker.pictureTaker;
    printf("picture taker: one %d, %.0fx%.0f mask %lx '%s' mirroring %d input %s output %s\n", taker == IKPictureTaker.pictureTaker,
           taker.frame.size.width, taker.frame.size.height, (unsigned long)taker.styleMask, taker.title.UTF8String, taker.mirroring,
           text(taker.inputImage), text(taker.outputImage));
    for (NSString *key in @[
             IKPictureTakerAllowsVideoCaptureKey, IKPictureTakerAllowsFileChoosingKey, IKPictureTakerShowRecentPictureKey,
             IKPictureTakerUpdateRecentPictureKey, IKPictureTakerAllowsEditingKey, IKPictureTakerShowEffectsKey,
             IKPictureTakerInformationalTextKey, IKPictureTakerImageTransformsKey, IKPictureTakerOutputImageMaxSizeKey,
             IKPictureTakerShowAddressBookPictureKey, IKPictureTakerShowEmptyPictureKey, IKPictureTakerRemainOpenAfterValidateKey
         ])
        printf("  %s %s\n", key.UTF8String, text([taker valueForKey:key]));
    [taker setValue:@YES forKey:IKPictureTakerShowEffectsKey];
    [taker setValue:@"other" forKey:@"something"];
    [taker setValue:nil forKey:IKPictureTakerInformationalTextKey];
    printf("  set: %s %s %s\n", text([taker valueForKey:IKPictureTakerShowEffectsKey]), text([taker valueForKey:@"something"]),
           text([taker valueForKey:IKPictureTakerInformationalTextKey]));
    CGImageRef drawn = picture(80, 60);
    NSImage *image = [[NSImage alloc] initWithCGImage:drawn size:NSZeroSize];
    CGImageRelease(drawn);
    taker.inputImage = image;
    taker.mirroring = YES;
    printf("  input the same %d, output there %d, mirroring %d\n", taker.inputImage == image, taker.outputImage != nil, taker.mirroring);
    taker.mirroring = NO;
    taker.inputImage = nil;
    printf("  none: input %s\n", text(taker.inputImage));

    IKFilterBrowserPanel *browser = [IKFilterBrowserPanel filterBrowserPanelWithStyleMask:0];
    printf("filter browser: %s mask %lx '%s' filter %s\n", rect(browser.frame), (unsigned long)browser.styleMask, browser.title.UTF8String,
           text(browser.filterName));
    IKFilterBrowserView *view = [browser filterBrowserViewWithOptions:@{IKFilterBrowserShowPreview : @NO}];
    printf("  view %s filter %s, again the same %d\n", rect(view.frame), text(view.filterName),
           view == [browser filterBrowserViewWithOptions:nil]);

    IKImageEditPanel *edit = IKImageEditPanel.sharedImageEditPanel;
    printf("edit panel: one %d, '%s' source %s filters %lu level %ld\n", edit == IKImageEditPanel.sharedImageEditPanel,
           edit.title.UTF8String, text(edit.dataSource), edit.filterArray.count, (long)edit.level);
}

int main(void)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        Dl_info info;
        printf("ImageKit: %s\n", dladdr((__bridge void *)IKImageView.class, &info) ? info.dli_fname : "?");
        [NSApplication sharedApplication];
        image_view();
        image_turned();
        image_browser();
        filter_ui();
        panels();
    }
    return 0;
}
