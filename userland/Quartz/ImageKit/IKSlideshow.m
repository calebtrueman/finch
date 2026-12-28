/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * IKSlideshow: the items of a data source, one after another over the whole screen.
 *
 * An item is a file (NSURL or path), an NSImage, CGImage, CIImage, NSData, or a PDF document or page; a document
 * shows page by page in any mode. Space plays and pauses, the arrows go on and back, Home and End to the ends,
 * Escape and q stop; moving the mouse shows the controls for a moment.
 *
 * As on macOS there is one slide show, its index is 0 and reloadData only a complaint while it isn't running, and
 * nothing can be exported but to iPhoto, Aperture, Mail and Photos, where they are installed. Different: a delay set
 * before the show begins is kept (macOS forgets it).
 *
 * Open: items that are neither pictures nor PDF show their icon; IKSlideshowAudioFile plays once;
 * IKSlideshowPDFDisplayMode and IKSlideshowPDFDisplaysAsBook are not looked at (one page at a time).
 */
#import "ImageKit_Finch.h"
#import <CoreImage/CoreImage.h>

@interface IKFinchSlideWindow : NSWindow
@end
@implementation IKFinchSlideWindow
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }
@end

@interface IKFinchSlide : NSView {
@public
    IKSlideshow *_show; /* not retained */
    id _item;           /* a CGImage or a PDFPage */
    PDFDisplayBox _box;
    NSString *_name;
    BOOL _playing;
    BOOL _controls;
    NSTrackingArea *_area;
}
- (void)endControls;
@end

@interface IKSlideshow ()
- (void)step:(NSInteger)by;
- (void)goTo:(NSInteger)index;
- (void)jump:(BOOL)end;
- (void)togglePlaying;
- (void)wait;
@end

@implementation IKSlideshow {
    id<IKSlideshowDataSource> _source;
    NSWindow *_window;
    IKFinchSlide *_slide;
    NSInteger _index, _page;
    NSUInteger _count;
    PDFDocument *_document;
    BOOL _wraps, _playing;
    NSTimeInterval _delay;
    NSTimer *_timer;
    NSSound *_sound;
    PDFDisplayBox _box;
}

+ (IKSlideshow *)sharedSlideshow
{
    static IKSlideshow *shared;
    if (!shared)
        shared = [IKSlideshow new];
    return shared;
}

- (NSTimeInterval)autoPlayDelay { return _delay; }
- (void)setAutoPlayDelay:(NSTimeInterval)delay
{
    _delay = delay;
    if (_window)
        [self wait];
}

- (NSUInteger)indexOfCurrentSlideshowItem { return _window ? _index : 0; }

- (void)runSlideshowWithDataSource:(id<IKSlideshowDataSource>)source inMode:(NSString *)mode options:(NSDictionary *)options
{
    if (_window || !source || !(_count = [source numberOfSlideshowItems]))
        return;
    _source = [(id)source retain];
    _wraps = [options[IKSlideshowWrapAround] boolValue];
    _playing = ![options[IKSlideshowStartPaused] boolValue];
    _box = options[IKSlideshowPDFDisplayBox] ? [options[IKSlideshowPDFDisplayBox] integerValue] : kPDFDisplayBoxCropBox;
    NSScreen *screen = options[IKSlideshowScreen];
    if (![screen isKindOfClass:NSScreen.class])
        screen = NSScreen.mainScreen;
    _window = [[IKFinchSlideWindow alloc] initWithContentRect:screen.frame
                                                    styleMask:NSWindowStyleMaskBorderless
                                                      backing:NSBackingStoreBuffered
                                                        defer:NO];
    _window.releasedWhenClosed = NO;
    _window.level = NSScreenSaverWindowLevel - 1;
    _window.backgroundColor = NSColor.blackColor;
    _slide = [[IKFinchSlide alloc] initWithFrame:(NSRect){NSZeroPoint, screen.frame.size}];
    _slide->_show = self;
    _slide->_box = _box;
    _window.contentView = _slide;
    if ([(id)_source respondsToSelector:@selector(slideshowWillStart)])
        [_source slideshowWillStart];
    [_window makeKeyAndOrderFront:nil];
    [_window makeFirstResponder:_slide];
    [NSCursor setHiddenUntilMouseMoves:YES];
    id audio = options[IKSlideshowAudioFile];
    if (audio) {
        NSURL *url = [audio isKindOfClass:NSString.class] ? [NSURL fileURLWithPath:audio] : audio;
        _sound = [[NSSound alloc] initWithContentsOfURL:url byReference:YES];
        [_sound play];
    }
    _index = -1;
    _page = 0;
    [self goTo:MIN([options[IKSlideshowStartIndex] unsignedIntegerValue], _count - 1)];
}

- (void)stopSlideshow:(id)sender
{
    if (!_window)
        return;
    [_timer invalidate];
    _timer = nil;
    [_sound stop];
    [_sound release];
    _sound = nil;
    [_slide endControls];
    [_window orderOut:nil];
    [_window autorelease];
    _window = nil;
    [_slide autorelease]; /* it may be the one that asked */
    _slide = nil;
    [_document release];
    _document = nil;
    id source = [(id)_source autorelease];
    _source = nil;
    if ([source respondsToSelector:@selector(slideshowDidStop)])
        [source slideshowDidStop];
}

/* What can be drawn of an item. */
- (id)pictureOf:(id)item
{
    if (!item)
        return nil;
    if (CFGetTypeID((CFTypeRef)item) == CGImageGetTypeID() || [item isKindOfClass:PDFPage.class] || [item isKindOfClass:PDFDocument.class])
        return item;
    if ([item isKindOfClass:NSImage.class])
        return (id)[item CGImageForProposedRect:NULL context:nil hints:nil];
    if ([item isKindOfClass:CIImage.class]) {
        CGRect extent = [(CIImage *)item extent];
        if (CGRectIsEmpty(extent) || CGRectIsInfinite(extent))
            return nil;
        return [(id)[[CIContext contextWithOptions:nil] createCGImage:item fromRect:extent] autorelease];
    }
    NSURL *url = [item isKindOfClass:NSString.class] ? [NSURL fileURLWithPath:item] : [item isKindOfClass:NSURL.class] ? item : nil;
    if ([url.pathExtension.lowercaseString isEqual:@"pdf"])
        return [[[PDFDocument alloc] initWithURL:url] autorelease];
    CGImageSourceRef source = url ? CGImageSourceCreateWithURL((CFURLRef)url, NULL)
                                  : [item isKindOfClass:NSData.class] ? CGImageSourceCreateWithData((CFDataRef)item, NULL) : NULL;
    CGImageRef image = NULL;
    if (source) {
        NSSize size = _window.frame.size;
        CGFloat most = MAX(size.width, size.height) * _window.backingScaleFactor;
        image = CGImageSourceCreateThumbnailAtIndex(source, 0, (CFDictionaryRef) @{
            (id)kCGImageSourceCreateThumbnailFromImageAlways : @YES,
            (id)kCGImageSourceCreateThumbnailWithTransform : @YES,
            (id)kCGImageSourceThumbnailMaxPixelSize : @(most),
        });
        CFRelease(source);
    }
    if (image)
        return [(id)image autorelease];
    return url ? (id)[[NSWorkspace.sharedWorkspace iconForFile:url.path] CGImageForProposedRect:NULL context:nil hints:nil] : nil;
}

- (void)show
{
    id picture = [self pictureOf:[_source slideshowItemAtIndex:_index]];
    [_document release];
    _document = nil;
    if ([picture isKindOfClass:PDFDocument.class]) {
        _document = [picture retain];
        _page = MAX(0, MIN(_page, (NSInteger)_document.pageCount - 1));
        picture = [_document pageAtIndex:_page];
    }
    [picture retain];
    [_slide->_item release];
    _slide->_item = picture;
    [_slide->_name release];
    _slide->_name = [(id)_source respondsToSelector:@selector(nameOfSlideshowItemAtIndex:)] ? [[_source nameOfSlideshowItemAtIndex:_index] copy] : nil;
    _slide->_playing = _playing;
    _slide.needsDisplay = YES;
    [self wait];
}

- (void)wait
{
    [_timer invalidate];
    _timer = nil;
    if (_playing)
        _timer = [NSTimer scheduledTimerWithTimeInterval:_delay > 0 ? _delay : 5
                                                  target:self
                                                selector:@selector(next:)
                                                userInfo:nil
                                                 repeats:NO];
}

- (void)next:(NSTimer *)timer
{
    _timer = nil;
    [self step:1];
}

- (void)goTo:(NSInteger)index
{
    BOOL other = index != _index;
    _index = index;
    [self show];
    if (other && [(id)_source respondsToSelector:@selector(slideshowDidChangeCurrentIndex:)])
        [_source slideshowDidChangeCurrentIndex:_index];
}

- (void)step:(NSInteger)by
{
    NSInteger page = _page + by, to = _index + by;
    if (_document && page >= 0 && page < (NSInteger)_document.pageCount) {
        _page = page;
        [self show];
        return;
    }
    if (to < 0 || to >= (NSInteger)_count) {
        if (!_wraps) {
            if (_playing)
                [self togglePlaying];
            return;
        }
        to = to < 0 ? (NSInteger)_count - 1 : 0;
    }
    _page = by < 0 ? NSIntegerMax : 0;
    [self goTo:to];
}

- (void)jump:(BOOL)end
{
    _page = 0;
    [self goTo:end ? (NSInteger)_count - 1 : 0];
}

- (void)togglePlaying
{
    _playing = !_playing;
    _slide->_playing = _playing;
    _slide.needsDisplay = YES;
    [self wait];
}

- (void)reloadData
{
    if (!_window) {
        NSLog(@"ImageKit ERROR: -[IKSlideshow reloadData:] was called when the slideshow is not running");
        return;
    }
    _count = [_source numberOfSlideshowItems];
    if (!_count)
        [self stopSlideshow:nil];
    else
        [self goTo:MIN(_index, (NSInteger)_count - 1)];
}

- (void)reloadSlideshowItemAtIndex:(NSUInteger)index
{
    if (_window && (NSInteger)index == _index)
        [self show];
}

#pragma mark Exporting

static NSURL *application(NSString *identifier)
{
    if (![@[ IK_iPhotoBundleIdentifier, IK_ApertureBundleIdentifier, IK_MailBundleIdentifier, IK_PhotosBundleIdentifier ]
            containsObject:identifier ?: @""])
        return nil;
    return [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:identifier];
}

+ (BOOL)canExportToApplication:(NSString *)identifier { return application(identifier) != nil; }

+ (void)exportSlideshowItem:(id)item toApplication:(NSString *)identifier
{
    NSURL *with = application(identifier);
    NSURL *url = [item isKindOfClass:NSString.class] ? [NSURL fileURLWithPath:item] : [item isKindOfClass:NSURL.class] ? item : nil;
    if (with && url)
        [NSWorkspace.sharedWorkspace openURLs:@[ url ]
                         withApplicationAtURL:with
                                configuration:[NSWorkspaceOpenConfiguration configuration]
                            completionHandler:nil];
}

@end

@implementation IKFinchSlide

- (void)dealloc
{
    [_item release];
    [_name release];
    [_area release];
    [super dealloc];
}

- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }

- (void)updateTrackingAreas
{
    [super updateTrackingAreas];
    if (_area)
        [self removeTrackingArea:_area];
    [_area release];
    _area = [[NSTrackingArea alloc] initWithRect:self.bounds
                                         options:NSTrackingMouseMoved | NSTrackingActiveAlways
                                           owner:self
                                        userInfo:nil];
    [self addTrackingArea:_area];
}

- (void)endControls { [NSObject cancelPreviousPerformRequestsWithTarget:self]; }

- (void)showControls
{
    [self endControls];
    if (!_controls)
        self.needsDisplay = YES;
    _controls = YES;
    [self performSelector:@selector(hideControls) withObject:nil afterDelay:3];
}

- (void)hideControls
{
    _controls = NO;
    self.needsDisplay = YES;
    [NSCursor setHiddenUntilMouseMoves:YES];
}

/* Back, play, on and stop. */
- (NSRect)button:(int)i
{
    NSRect all = self.bounds;
    return NSMakeRect(NSMidX(all) - 112 + 56 * i, 60, 56, 48);
}

- (void)drawButton:(int)i
{
    NSRect box = [self button:i];
    CGFloat x = NSMidX(box), y = NSMidY(box);
    NSBezierPath *path = [NSBezierPath bezierPath];
    if (i == 0 || i == 2 || (i == 1 && !_playing)) {
        CGFloat to = i == 0 ? -9 : 9;
        [path moveToPoint:NSMakePoint(x + to, y)];
        [path lineToPoint:NSMakePoint(x - to, y + 10)];
        [path lineToPoint:NSMakePoint(x - to, y - 10)];
        [path closePath];
        if (i != 1)
            [path appendBezierPathWithRect:NSMakeRect(x + to - (i == 0 ? 3 : 0), y - 10, 3, 20)];
    } else if (i == 1) {
        [path appendBezierPathWithRect:NSMakeRect(x - 8, y - 10, 6, 20)];
        [path appendBezierPathWithRect:NSMakeRect(x + 2, y - 10, 6, 20)];
    } else {
        path.lineWidth = 4;
        [path moveToPoint:NSMakePoint(x - 8, y - 8)];
        [path lineToPoint:NSMakePoint(x + 8, y + 8)];
        [path moveToPoint:NSMakePoint(x - 8, y + 8)];
        [path lineToPoint:NSMakePoint(x + 8, y - 8)];
    }
    [NSColor.whiteColor set];
    if (i == 3)
        [path stroke];
    else
        [path fill];
}

- (void)drawRect:(NSRect)dirty
{
    NSRect all = self.bounds;
    [NSColor.blackColor set];
    NSRectFill(all);
    CGContextRef c = NSGraphicsContext.currentContext.CGContext;
    if ([_item isKindOfClass:PDFPage.class]) {
        NSRect box = [(PDFPage *)_item boundsForBox:_box];
        if ([(PDFPage *)_item rotation] % 180)
            box.size = NSMakeSize(box.size.height, box.size.width);
        CGFloat scale = MIN(all.size.width / box.size.width, all.size.height / box.size.height);
        CGContextSaveGState(c);
        CGContextTranslateCTM(c, (all.size.width - box.size.width * scale) / 2, (all.size.height - box.size.height * scale) / 2);
        CGContextScaleCTM(c, scale, scale);
        CGContextSetGrayFillColor(c, 1, 1);
        CGContextFillRect(c, CGRectMake(0, 0, box.size.width, box.size.height));
        [(PDFPage *)_item drawWithBox:_box toContext:c];
        CGContextRestoreGState(c);
    } else if (_item) {
        CGImageRef image = (CGImageRef)_item;
        CGFloat w = CGImageGetWidth(image), h = CGImageGetHeight(image);
        CGFloat scale = MIN(all.size.width / w, all.size.height / h);
        CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
        CGContextDrawImage(c, CGRectMake((all.size.width - w * scale) / 2, (all.size.height - h * scale) / 2, w * scale, h * scale), image);
    }
    if (!_controls)
        return;
    NSRect box = NSUnionRect([self button:0], [self button:3]);
    [[NSColor colorWithCalibratedWhite:0.15 alpha:0.8] set];
    [[NSBezierPath bezierPathWithRoundedRect:box xRadius:12 yRadius:12] fill];
    for (int i = 0; i < 4; i++)
        [self drawButton:i];
    if (_name) {
        NSDictionary *look = @{NSFontAttributeName : [NSFont systemFontOfSize:15], NSForegroundColorAttributeName : NSColor.whiteColor};
        NSSize size = [_name sizeWithAttributes:look];
        [_name drawAtPoint:NSMakePoint(NSMidX(all) - size.width / 2, NSMaxY(box) + 10) withAttributes:look];
    }
}

- (void)mouseMoved:(NSEvent *)event { [self showControls]; }

- (void)mouseDown:(NSEvent *)event
{
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    int hit = -1;
    for (int i = 0; i < 4 && _controls; i++)
        if (NSPointInRect(point, [self button:i]))
            hit = i;
    if (hit == 1)
        [_show togglePlaying];
    else if (hit == 3)
        [_show stopSlideshow:self];
    else
        [_show step:hit == 0 ? -1 : 1];
}

- (void)keyDown:(NSEvent *)event
{
    NSString *keys = event.charactersIgnoringModifiers;
    switch (keys.length ? [keys characterAtIndex:0] : 0) {
    case 033:
    case 'q':
        [_show stopSlideshow:self];
        break;
    case ' ':
        [_show togglePlaying];
        break;
    case NSRightArrowFunctionKey:
    case NSDownArrowFunctionKey:
        [_show step:1];
        break;
    case NSLeftArrowFunctionKey:
    case NSUpArrowFunctionKey:
        [_show step:-1];
        break;
    case NSHomeFunctionKey:
        [_show jump:NO];
        break;
    case NSEndFunctionKey:
        [_show jump:YES];
        break;
    default:
        [super keyDown:event];
    }
}

@end
