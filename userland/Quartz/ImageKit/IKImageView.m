/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * IKImageView: one image, zoomed, turned, flipped, selected in and cropped.
 *
 * Three spaces: the image's own pixels (the "image coordinates" of the API, which stay the same however the image
 * is shown), what is displayed (the image after its Orientation, the turns and flips made since, its pixels' aspect
 * and the free angle, with its bounds' lower left at 0) and the view. -displayTransform goes from the first to the second,
 * and scale and origin from there to the view.
 *
 * As on macOS 26:
 * - An image that is set, fitted or turned freely has pixels for its unit of zoom (zoomFactor 1 shows one pixel of
 *   the image on one of the display); after zoomFactor =, zoomIn:, zoomOut: or zoomImageToActualSize: it is points.
 *   They are the same but on Retina displays.
 * - zoomIn: and zoomOut: go by the square root of 2; a zoom is held between 0.01 and 1000 pixels.
 * - An image smaller than the view is centred in it, a larger one begins at its lower left. scrollToPoint: and
 *   scrollToRect: do nothing (macOS's are empty as well).
 * - The scroller properties are the enclosing scroll view's; without one they stay NO.
 * - image is the very image that was set, whatever its orientation, unless it is turned freely or corrected.
 * - The ellipse, lasso and crop tools are the rectangular selection.
 *
 * Different: in a scroll view, the view grows with the zoomed image, so that the scroll view scrolls it (macOS's
 * keeps its size and scrolls layers inside it); zoomImageToRect: shows the rectangle in a view without a scroll view
 * too; points convert as the image is drawn when its DPI differ across and down (macOS's leave that out);
 * a fitted image stays centred when the view changes its size or the image is turned by a quarter (macOS measures it
 * in the wrong space then: it slides up and to the right, often out of the view, where nothing is drawn);
 * imageCorrection holds before the view was ever shown; crop: works on a view that has not been drawn (macOS's
 * crashes). The annotation tool is only a mode: nothing is drawn with it.
 */
#import "ImageKit_Finch.h"
#import <CoreImage/CoreImage.h>

static const CGFloat kZoomStep = M_SQRT2, kMinZoom = 0.01, kMaxZoom = 1000, kKnob = 6;

@interface IKImageView () <IKImageEditPanelDataSource, NSDraggingDestination>
- (NSRect)selectionRect;
- (void)setSelectionRect:(NSRect)rect;
@end

@implementation IKImageView {
    CGImageRef _image, _rendered; /* as set, and turned or corrected (made when asked for) */
    NSDictionary *_properties;
    BOOL _hadImage;
    CGAffineTransform _orientation; /* quarter turns and flips */
    NSSize _aspect;                 /* of a pixel, from the DPI */
    CGFloat _angle, _zoom, _scale;
    NSPoint _origin; /* of the displayed bounds, in the view */
    BOOL _panned;
    id _delegate;
    NSString *_mode;
    BOOL _autoresizes, _dragAndDrop, _editable, _opensPanel;
    CIFilter *_correction;
    NSColor *_background;
    CALayer *_imageOverlay, *_backgroundOverlay, *_imageHolder;
    NSRect _selection; /* in displayed coordinates */
    NSClipView *_clip;
    BOOL _placing;
}

#pragma mark Making

- (void)commonInit
{
    _mode = [IKToolModeNone copy];
    _background = [[NSColor colorWithGenericGamma22White:0.5 alpha:1] retain];
    _orientation = CGAffineTransformIdentity;
    _aspect = NSMakeSize(1, 1);
}

- (instancetype)initWithFrame:(NSRect)frame
{
    if ((self = [super initWithFrame:frame]))
        [self commonInit];
    return self;
}

- (instancetype)initWithCoder:(NSCoder *)coder
{
    if (!(self = [super initWithCoder:coder]))
        return nil;
    [self commonInit];
    if (![coder allowsKeyedCoding])
        return self;
    NSString *mode = [coder decodeObjectForKey:@"currentToolMode"];
    if (mode)
        self.currentToolMode = mode;
    NSColor *color = [coder decodeObjectForKey:@"backgroundColor"];
    if (color)
        self.backgroundColor = color;
    _autoresizes = [coder decodeBoolForKey:@"autoresizes"];
    _editable = [coder decodeBoolForKey:@"editable"];
    _opensPanel = [coder decodeBoolForKey:@"doubleClickOpensImageEditPanel"];
    self.supportsDragAndDrop = [coder decodeBoolForKey:@"supportsDragAndDrop"];
    return self;
}

- (void)encodeWithCoder:(NSCoder *)coder
{
    [super encodeWithCoder:coder];
    if (![coder allowsKeyedCoding])
        return;
    [coder encodeObject:_mode forKey:@"currentToolMode"];
    [coder encodeObject:_background forKey:@"backgroundColor"];
    [coder encodeBool:_autoresizes forKey:@"autoresizes"];
    [coder encodeBool:_editable forKey:@"editable"];
    [coder encodeBool:_opensPanel forKey:@"doubleClickOpensImageEditPanel"];
    [coder encodeBool:_dragAndDrop forKey:@"supportsDragAndDrop"];
    [coder encodeBool:self.hasHorizontalScroller forKey:@"hasHorizontalScroller"];
    [coder encodeBool:self.hasVerticalScroller forKey:@"hasVerticalScroller"];
    [coder encodeBool:self.autohidesScrollers forKey:@"autohidesScrollers"];
    [coder encodeDouble:_angle forKey:@"rotationAngle"];
    [coder encodeDouble:_zoom forKey:@"zoomFactor"];
}

- (void)dealloc
{
    [NSNotificationCenter.defaultCenter removeObserver:self];
    CGImageRelease(_image);
    CGImageRelease(_rendered);
    [_properties release];
    [_mode release];
    [_correction release];
    [_background release];
    [_imageOverlay release];
    [_backgroundOverlay release];
    [_imageHolder release];
    [super dealloc];
}

#pragma mark Geometry

- (BOOL)isOpaque { return YES; }
- (BOOL)isFlipped { return NO; }
- (BOOL)acceptsFirstResponder { return YES; }

/* Pixels in a point: the zoom's unit when an image is set or fitted. */
- (CGFloat)pixelScale
{
    CGFloat scale = self.window ? self.window.backingScaleFactor : NSScreen.mainScreen.backingScaleFactor;
    return scale > 0 ? scale : 1;
}

static CGRect rawBounds(CGImageRef image) { return CGRectMake(0, 0, CGImageGetWidth(image), CGImageGetHeight(image)); }

/* From the image's pixels to what is displayed. */
- (CGAffineTransform)displayTransform
{
    if (!_image)
        return CGAffineTransformIdentity;
    CGAffineTransform t = CGAffineTransformMakeScale(_aspect.width, _aspect.height);
    t = CGAffineTransformConcat(t, _orientation);
    if (_angle)
        t = CGAffineTransformConcat(t, CGAffineTransformMakeRotation(_angle));
    CGRect box = CGRectApplyAffineTransform(rawBounds(_image), t);
    return CGAffineTransformConcat(t, CGAffineTransformMakeTranslation(-box.origin.x, -box.origin.y));
}

- (NSSize)imageSize { return _image ? CGRectApplyAffineTransform(rawBounds(_image), [self displayTransform]).size : NSZeroSize; }

/* From the image's pixels to the view. */
- (CGAffineTransform)imageToView
{
    if (!_image) /* nothing at all before the first image, and nothing changed after the last */
        return _hadImage ? CGAffineTransformIdentity : CGAffineTransformMakeScale(0, 0);
    CGAffineTransform t = CGAffineTransformConcat([self displayTransform], CGAffineTransformMakeScale(_scale, _scale));
    return CGAffineTransformConcat(t, CGAffineTransformMakeTranslation(_origin.x, _origin.y));
}

- (NSPoint)convertViewPointToImagePoint:(NSPoint)point
{
    CGAffineTransform t = [self imageToView];
    if (t.a * t.d - t.b * t.c == 0)
        return NSZeroPoint;
    return CGPointApplyAffineTransform(point, CGAffineTransformInvert(t));
}

- (NSPoint)convertImagePointToViewPoint:(NSPoint)point { return CGPointApplyAffineTransform(point, [self imageToView]); }

- (NSRect)convertViewRectToImageRect:(NSRect)rect
{
    CGAffineTransform t = [self imageToView];
    if (t.a * t.d - t.b * t.c == 0)
        return NSZeroRect;
    return CGRectApplyAffineTransform(rect, CGAffineTransformInvert(t));
}

- (NSRect)convertImageRectToViewRect:(NSRect)rect { return CGRectApplyAffineTransform(rect, [self imageToView]); }

- (NSRect)displayedRectInView:(NSRect)rect
{
    return NSMakeRect(_origin.x + rect.origin.x * _scale, _origin.y + rect.origin.y * _scale, rect.size.width * _scale,
                      rect.size.height * _scale);
}

- (NSPoint)displayedPoint:(NSPoint)point
{
    return _scale > 0 ? NSMakePoint((point.x - _origin.x) / _scale, (point.y - _origin.y) / _scale) : NSZeroPoint;
}

/* The room there is for the image. */
- (NSSize)room
{
    NSScrollView *scroll = self.enclosingScrollView;
    return scroll && scroll.documentView == self ? scroll.contentView.bounds.size : self.bounds.size;
}

static CGFloat placed(CGFloat at, CGFloat content, CGFloat room)
{
    if (content <= room)
        return (room - content) / 2;
    return MIN(0, MAX(room - content, at));
}

/* Puts the image where it belongs after any change, with the displayed point `anchor` at `at` of the visible part if
   it can be (anchor.x NAN: where it was if it was dragged, else at the lower left). */
- (void)placeAnchor:(NSPoint)anchor at:(NSPoint)at
{
    NSSize size = [self imageSize], room = [self room];
    size.width *= _scale;
    size.height *= _scale;
    NSScrollView *scroll = self.enclosingScrollView;
    BOOL anchored = !isnan(anchor.x);
    _placing = YES;
    if (scroll && scroll.documentView == self) {
        NSSize whole = NSMakeSize(MAX(room.width, ceil(size.width)), MAX(room.height, ceil(size.height)));
        if (!NSEqualSizes(whole, self.frame.size))
            [super setFrameSize:whole];
        _origin = NSMakePoint((whole.width - size.width) / 2, (whole.height - size.height) / 2);
        if (anchored) {
            NSPoint to = NSMakePoint(_origin.x + anchor.x * _scale - at.x, _origin.y + anchor.y * _scale - at.y);
            to.x = MAX(0, MIN(to.x, whole.width - room.width));
            to.y = MAX(0, MIN(to.y, whole.height - room.height));
            [scroll.contentView scrollToPoint:to];
            [scroll reflectScrolledClipView:scroll.contentView];
        }
    } else {
        NSPoint to = anchored ? NSMakePoint(at.x - anchor.x * _scale, at.y - anchor.y * _scale) : _panned ? _origin : NSZeroPoint;
        _origin = NSMakePoint(placed(to.x, size.width, room.width), placed(to.y, size.height, room.height));
    }
    _placing = NO;
    [self updateOverlays];
    [self.window invalidateCursorRectsForView:self];
    self.needsDisplay = YES;
}

- (void)place { [self placeAnchor:NSMakePoint(NAN, 0) at:NSZeroPoint]; }

/* The middle of what is seen, displayed and in the visible part. */
- (void)getMiddle:(NSPoint *)middle at:(NSPoint *)at
{
    NSSize room = [self room];
    NSRect seen = self.enclosingScrollView ? self.visibleRect : self.bounds;
    *at = NSMakePoint(room.width / 2, room.height / 2);
    *middle = [self displayedPoint:NSMakePoint(NSMidX(seen), NSMidY(seen))];
}

- (void)fitAllowingEnlarging:(BOOL)enlarge
{
    if (!_image)
        return;
    NSSize size = [self imageSize], room = [self room];
    CGFloat zoom = MIN(floor(room.width) / size.width, floor(room.height) / size.height) * [self pixelScale];
    if (!(zoom > 0))
        return;
    _zoom = zoom > 1 && !enlarge ? 1 : zoom;
    _scale = _zoom / [self pixelScale];
    _panned = NO;
    [self place];
}

- (void)setFrameSize:(NSSize)size
{
    [super setFrameSize:size];
    if (_placing || !_image)
        return;
    if (_autoresizes)
        [self fitAllowingEnlarging:NO];
    else
        [self place];
}

- (void)roomChanged:(NSNotification *)note
{
    if (_placing || !_image)
        return;
    if (_autoresizes)
        [self fitAllowingEnlarging:NO];
    else
        [self place];
}

- (void)viewDidMoveToSuperview
{
    [super viewDidMoveToSuperview];
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    if (_clip)
        [center removeObserver:self name:NSViewFrameDidChangeNotification object:_clip];
    _clip = [self.superview isKindOfClass:NSClipView.class] ? (NSClipView *)self.superview : nil;
    if (_clip) {
        _clip.postsFrameChangedNotifications = YES;
        [center addObserver:self selector:@selector(roomChanged:) name:NSViewFrameDidChangeNotification object:_clip];
        [self roomChanged:nil];
    }
}

- (void)viewWillMoveToSuperview:(NSView *)view
{
    if (_clip && view != _clip) {
        [NSNotificationCenter.defaultCenter removeObserver:self name:NSViewFrameDidChangeNotification object:_clip];
        _clip = nil;
    }
    [super viewWillMoveToSuperview:view];
}

#pragma mark The image

- (void)changed
{
    CGImageRelease(_rendered);
    _rendered = NULL;
}

/* EXIF's eight, as turns and flips with y upwards. */
static CGAffineTransform orientationOf(NSDictionary *properties)
{
    static const signed char k[9][4] = {{1, 0, 0, 1},  {1, 0, 0, 1},   {-1, 0, 0, 1}, {-1, 0, 0, -1}, {1, 0, 0, -1},
                                        {0, -1, -1, 0}, {0, -1, 1, 0}, {0, 1, 1, 0},  {0, 1, -1, 0}};
    id value = properties[(id)kCGImagePropertyOrientation];
    NSInteger n = [value respondsToSelector:@selector(integerValue)] ? [value integerValue] : 1;
    if (n < 1 || n > 8)
        n = 1;
    return CGAffineTransformMake(k[n][0], k[n][1], k[n][2], k[n][3], 0, 0);
}

static NSSize aspectOf(NSDictionary *properties)
{
    id w = properties[(id)kCGImagePropertyDPIWidth], h = properties[(id)kCGImagePropertyDPIHeight];
    double x = [w respondsToSelector:@selector(doubleValue)] ? [w doubleValue] : 0;
    double y = [h respondsToSelector:@selector(doubleValue)] ? [h doubleValue] : 0;
    if (!(x > 0) || !(y > 0) || x == y)
        return NSMakeSize(1, 1);
    return x < y ? NSMakeSize(y / x, 1) : NSMakeSize(1, x / y);
}

- (void)takeImage:(CGImageRef)image properties:(NSDictionary *)properties
{
    CGImageRetain(image);
    CGImageRelease(_image);
    _image = image;
    NSDictionary *old = _properties;
    _properties = [properties copy];
    [old release];
    [self changed];
    _selection = NSZeroRect;
}

- (void)setImage:(CGImageRef)image imageProperties:(NSDictionary *)metaData
{
    if (image)
        _hadImage = YES;
    [self takeImage:image properties:metaData];
    _orientation = orientationOf(metaData);
    _aspect = aspectOf(metaData);
    _angle = 0;
    _panned = NO;
    _zoom = image ? 1 : 0;
    _scale = _zoom / [self pixelScale];
    if (image && _autoresizes)
        [self fitAllowingEnlarging:NO];
    else
        [self place];
}

- (void)setImageWithURL:(NSURL *)url
{
    CGImageSourceRef source = url ? CGImageSourceCreateWithURL((CFURLRef)url, NULL) : NULL;
    CGImageRef image = source ? CGImageSourceCreateImageAtIndex(source, 0, NULL) : NULL;
    NSDictionary *properties = source ? (NSDictionary *)CGImageSourceCopyPropertiesAtIndex(source, 0, NULL) : nil;
    [self setImage:image imageProperties:properties];
    [properties release];
    CGImageRelease(image);
    if (source)
        CFRelease(source);
}

- (CGImageRef)corrected
{
    if (!_image || !_correction)
        return CGImageRetain(_image);
    CIImage *input = [CIImage imageWithCGImage:_image];
    CIFilter *filter = [[_correction copy] autorelease];
    [filter setValue:input forKey:kCIInputImageKey];
    CIImage *output = filter.outputImage;
    CGImageRef made = output ? [[CIContext contextWithOptions:nil] createCGImage:output fromRect:rawBounds(_image)] : NULL;
    return made ?: CGImageRetain(_image);
}

- (CGImageRef)image
{
    if (!_image || (!_angle && !_correction))
        return _image;
    if (_rendered)
        return _rendered;
    CGImageRef from = [self corrected];
    if (!_angle)
        return _rendered = from;
    NSSize size = [self imageSize];
    CGColorSpaceRef space = CGImageGetColorSpace(from);
    BOOL rgb = space && CGColorSpaceGetModel(space) == kCGColorSpaceModelRGB;
    space = rgb ? CGColorSpaceRetain(space) : CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, MAX(1, (size_t)size.width), MAX(1, (size_t)size.height), 8, 0, space,
                                           (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (c) {
        CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
        CGContextConcatCTM(c, [self displayTransform]);
        CGContextDrawImage(c, rawBounds(from), from);
        _rendered = CGBitmapContextCreateImage(c);
        CGContextRelease(c);
    }
    CGImageRelease(from);
    return _rendered;
}

- (NSDictionary *)imageProperties { return _properties; }

- (CGImageRef)thumbnailWithMaximumSize:(NSSize)size
{
    CGImageRef image = self.image;
    if (!image)
        return NULL;
    CGRect box = rawBounds(image);
    CGAffineTransform t = _angle ? CGAffineTransformIdentity : _orientation;
    box = CGRectApplyAffineTransform(box, t);
    CGFloat s = MIN(1, MIN(size.width / box.size.width, size.height / box.size.height));
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, MAX(1, (size_t)(box.size.width * s)), MAX(1, (size_t)(box.size.height * s)), 8, 0,
                                           space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (!c)
        return NULL;
    CGContextScaleCTM(c, s, s);
    CGContextTranslateCTM(c, -box.origin.x, -box.origin.y);
    CGContextConcatCTM(c, t);
    CGContextDrawImage(c, rawBounds(image), image);
    CGImageRef made = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    return (CGImageRef)[(id)made autorelease];
}

#pragma mark Properties

- (id)delegate { return _delegate; }
- (void)setDelegate:(id)delegate { _delegate = delegate; }

- (NSString *)currentToolMode { return _mode; }
- (void)setCurrentToolMode:(NSString *)mode
{
    NSString *kept = mode;
    if ([mode isEqual:IKToolModeSelectRect] || [mode isEqual:IKToolModeSelectEllipse] || [mode isEqual:IKToolModeSelectLasso] ||
        [mode isEqual:IKToolModeCrop])
        kept = IKToolModeSelect;
    else if (![@[ IKToolModeNone, IKToolModeMove, IKToolModeSelect, IKToolModeRotate, IKToolModeAnnotate ] containsObject:mode ?: @""])
        kept = IKToolModeMove;
    if ([kept isEqual:_mode])
        return;
    [_mode release];
    _mode = [kept copy];
    self.selectionRect = NSZeroRect;
    [self.window invalidateCursorRectsForView:self];
}

- (BOOL)autoresizes { return _autoresizes; }
- (void)setAutoresizes:(BOOL)flag
{
    _autoresizes = flag;
    if (flag)
        [self fitAllowingEnlarging:NO];
}

- (BOOL)hasHorizontalScroller { return self.enclosingScrollView.hasHorizontalScroller; }
- (void)setHasHorizontalScroller:(BOOL)flag { self.enclosingScrollView.hasHorizontalScroller = flag; }
- (BOOL)hasVerticalScroller { return self.enclosingScrollView.hasVerticalScroller; }
- (void)setHasVerticalScroller:(BOOL)flag { self.enclosingScrollView.hasVerticalScroller = flag; }
- (BOOL)autohidesScrollers { return self.enclosingScrollView.autohidesScrollers; }
- (void)setAutohidesScrollers:(BOOL)flag { self.enclosingScrollView.autohidesScrollers = flag; }

- (BOOL)supportsDragAndDrop { return _dragAndDrop; }
- (void)setSupportsDragAndDrop:(BOOL)flag
{
    _dragAndDrop = flag;
    if (flag)
        [self registerForDraggedTypes:[@[ NSPasteboardTypeFileURL ] arrayByAddingObjectsFromArray:NSImage.imageTypes]];
    else
        [self unregisterDraggedTypes];
}

- (BOOL)editable { return _editable; }
- (void)setEditable:(BOOL)flag { _editable = flag; }
- (BOOL)doubleClickOpensImageEditPanel { return _opensPanel; }
- (void)setDoubleClickOpensImageEditPanel:(BOOL)flag { _opensPanel = flag; }

- (CIFilter *)imageCorrection { return _correction; }
- (void)setImageCorrection:(CIFilter *)filter
{
    [filter retain];
    [_correction release];
    _correction = filter;
    [self changed];
    self.needsDisplay = YES;
}

- (NSColor *)backgroundColor { return _background; }
- (void)setBackgroundColor:(NSColor *)color
{
    [color retain];
    [_background release];
    _background = color;
    self.needsDisplay = YES;
}

#pragma mark Zooming

- (CGFloat)zoomFactor { return _zoom; }

- (void)zoomTo:(CGFloat)zoom anchor:(NSPoint)anchor at:(NSPoint)at
{
    if (!_image)
        return;
    _autoresizes = NO;
    _zoom = _scale = MIN(kMaxZoom * [self pixelScale], MAX(kMinZoom, zoom));
    [self placeAnchor:anchor at:at];
}

/* Around the middle of what is seen in a scroll view. */
- (void)zoomTo:(CGFloat)zoom
{
    NSPoint middle = NSMakePoint(NAN, 0), at = NSZeroPoint;
    if (_clip || _panned)
        [self getMiddle:&middle at:&at];
    [self zoomTo:zoom anchor:middle at:at];
}

- (void)setZoomFactor:(CGFloat)zoom { [self zoomTo:zoom]; }

- (void)setImageZoomFactor:(CGFloat)zoom centerPoint:(NSPoint)point
{
    if (!_clip) {
        [self zoomTo:zoom];
        return;
    }
    NSPoint anchor = CGPointApplyAffineTransform(point, [self displayTransform]);
    NSRect seen = self.visibleRect;
    NSPoint at = NSMakePoint(_origin.x + anchor.x * _scale - seen.origin.x, _origin.y + anchor.y * _scale - seen.origin.y);
    [self zoomTo:zoom anchor:anchor at:at];
}

- (void)zoomImageToRect:(NSRect)rect
{
    if (!_image || !(rect.size.width > 0) || !(rect.size.height > 0))
        return;
    NSSize room = [self room];
    _autoresizes = NO;
    _zoom = (float)MIN(room.width / rect.size.width, room.height / rect.size.height);
    _scale = _zoom / [self pixelScale];
    _panned = YES;
    NSRect shown = CGRectApplyAffineTransform(rect, [self displayTransform]);
    [self placeAnchor:shown.origin at:NSZeroPoint];
}

- (IBAction)zoomImageToFit:(id)sender
{
    _autoresizes = NO;
    [self fitAllowingEnlarging:YES];
}

- (IBAction)zoomImageToActualSize:(id)sender
{
    _panned = NO;
    [self zoomTo:1];
}
- (IBAction)zoomIn:(id)sender { [self zoomTo:_zoom * kZoomStep]; }
- (IBAction)zoomOut:(id)sender { [self zoomTo:_zoom / kZoomStep]; }

- (void)scrollToPoint:(NSPoint)point {}
- (void)scrollToRect:(NSRect)rect {}

#pragma mark Turning and flipping

/* Changes what is displayed, and keeps the image's point in the middle there. */
- (void)turn:(void (^)(void))change
{
    if (!_image)
        return;
    NSPoint middle, at;
    [self getMiddle:&middle at:&at];
    CGPoint kept = CGPointApplyAffineTransform(middle, CGAffineTransformInvert([self displayTransform]));
    _selection = NSZeroRect;
    change();
    [self changed];
    if (_autoresizes)
        [self fitAllowingEnlarging:NO];
    else if (_clip || _panned)
        [self placeAnchor:CGPointApplyAffineTransform(kept, [self displayTransform]) at:at];
    else
        [self place];
}

- (CGFloat)rotationAngle { return _angle; }

- (void)setRotationAngle:(CGFloat)angle
{
    if (!_image)
        return;
    NSPoint middle, at;
    [self getMiddle:&middle at:&at];
    CGPoint kept = CGPointApplyAffineTransform(middle, CGAffineTransformInvert([self displayTransform]));
    [self turn:^{
        self->_angle = angle;
        self->_scale = self->_zoom / [self pixelScale];
    }];
    if (_autoresizes || _clip)
        return;
    /* around what is in the middle, even if that leaves room at a side */
    kept = CGPointApplyAffineTransform(kept, [self displayTransform]);
    _origin = NSMakePoint(at.x - kept.x * _scale, at.y - kept.y * _scale);
    [self updateOverlays];
}

- (void)setRotationAngle:(CGFloat)angle centerPoint:(NSPoint)point
{
    if (!_image)
        return;
    NSPoint before = [self convertImagePointToViewPoint:point];
    [self setRotationAngle:angle];
    NSRect seen = _clip ? self.visibleRect : self.bounds;
    [self placeAnchor:CGPointApplyAffineTransform(point, [self displayTransform])
                   at:NSMakePoint(before.x - seen.origin.x, before.y - seen.origin.y)];
}

- (void)orient:(CGAffineTransform)by
{
    [self turn:^{
        self->_orientation = CGAffineTransformConcat(self->_orientation, by);
    }];
}

- (IBAction)rotateImageLeft:(id)sender { [self orient:CGAffineTransformMake(0, 1, -1, 0, 0, 0)]; }
- (IBAction)rotateImageRight:(id)sender { [self orient:CGAffineTransformMake(0, -1, 1, 0, 0, 0)]; }
- (IBAction)flipImageHorizontal:(id)sender { [self orient:CGAffineTransformMakeScale(-1, 1)]; }
- (IBAction)flipImageVertical:(id)sender { [self orient:CGAffineTransformMakeScale(1, -1)]; }

#pragma mark Selecting and cropping

- (NSRect)selectionRect { return _selection; }
- (void)setSelectionRect:(NSRect)rect
{
    NSRect all = {NSZeroPoint, [self imageSize]};
    _selection = NSIntersectionRect(rect, all);
    self.needsDisplay = YES;
    [self.window invalidateCursorRectsForView:self];
}

/* The part of the displayed image `shown`, in the state it leaves the view in. */
- (CGImageRef)newImageInDisplayedRect:(NSRect)shown baked:(BOOL *)baked
{
    CGRect part = shown;
    CGImageRef from = _image;
    *baked = _angle != 0;
    if (*baked)
        from = self.image;
    else
        part = CGRectApplyAffineTransform(shown, CGAffineTransformInvert([self displayTransform]));
    part = CGRectIntersection(CGRectIntegral(part), rawBounds(from));
    if (CGRectIsEmpty(part))
        return NULL;
    part.origin.y = CGImageGetHeight(from) - CGRectGetMaxY(part);
    return CGImageCreateWithImageInRect(from, part);
}

- (void)restore:(NSDictionary *)state
{
    [[self.undoManager prepareWithInvocationTarget:self] restore:[self state]];
    [self takeImage:(CGImageRef)state[@"image"] properties:state[@"properties"]];
    [state[@"orientation"] getValue:&_orientation size:sizeof _orientation];
    _aspect = [state[@"aspect"] sizeValue];
    _angle = [state[@"angle"] doubleValue];
    [self place];
}

- (NSDictionary *)state
{
    NSMutableDictionary *state = [NSMutableDictionary dictionary];
    if (_image)
        state[@"image"] = (id)_image;
    if (_properties)
        state[@"properties"] = _properties;
    state[@"orientation"] = [NSValue valueWithBytes:&_orientation objCType:@encode(CGAffineTransform)];
    state[@"aspect"] = [NSValue valueWithSize:_aspect];
    state[@"angle"] = @(_angle);
    return state;
}

- (IBAction)crop:(id)sender
{
    if (!_image || NSIsEmptyRect(_selection))
        return;
    BOOL baked;
    CGImageRef part = [self newImageInDisplayedRect:_selection baked:&baked];
    if (!part)
        return;
    [[self.undoManager prepareWithInvocationTarget:self] restore:[self state]];
    if (baked) {
        [_correction release];
        _correction = nil;
        _orientation = CGAffineTransformIdentity;
        _aspect = NSMakeSize(1, 1);
        _angle = 0;
    }
    NSDictionary *properties = [_properties retain];
    [self takeImage:part properties:properties];
    [properties release];
    CGImageRelease(part);
    _panned = NO;
    [self place];
}

- (void)selectAll:(id)sender
{
    if ([_mode isEqual:IKToolModeSelect])
        self.selectionRect = (NSRect){NSZeroPoint, [self imageSize]};
}

- (void)copy:(id)sender
{
    if (!_image)
        return;
    NSRect part = NSIsEmptyRect(_selection) ? (NSRect){NSZeroPoint, [self imageSize]} : _selection;
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, MAX(1, (size_t)part.size.width), MAX(1, (size_t)part.size.height), 8, 0, space,
                                           (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (!c)
        return;
    CGImageRef from = [self corrected];
    CGContextTranslateCTM(c, -part.origin.x, -part.origin.y);
    CGContextConcatCTM(c, [self displayTransform]);
    CGContextDrawImage(c, rawBounds(from), from);
    CGImageRelease(from);
    CGImageRef made = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    NSImage *image = [[NSImage alloc] initWithCGImage:made size:NSZeroSize];
    CGImageRelease(made);
    NSPasteboard *board = NSPasteboard.generalPasteboard;
    [board clearContents];
    [board writeObjects:@[ image ]];
    [image release];
}

- (BOOL)readFrom:(NSPasteboard *)board
{
    NSURL *url = [board readObjectsForClasses:@[ NSURL.class ] options:@{NSPasteboardURLReadingFileURLsOnlyKey : @YES}].firstObject;
    CGImageSourceRef source = url ? CGImageSourceCreateWithURL((CFURLRef)url, NULL) : NULL;
    BOOL file = source && CGImageSourceGetCount(source) > 0;
    if (source)
        CFRelease(source);
    if (file) {
        [self setImageWithURL:url];
        return YES;
    }
    NSImage *image = [[[NSImage alloc] initWithPasteboard:board] autorelease];
    CGImageRef made = [image CGImageForProposedRect:NULL context:nil hints:nil];
    if (!made)
        return NO;
    [self setImage:made imageProperties:nil];
    return YES;
}

- (void)paste:(id)sender
{
    if (_editable)
        [self readFrom:NSPasteboard.generalPasteboard];
}

- (BOOL)validateMenuItem:(NSMenuItem *)item
{
    SEL action = item.action;
    if (action == @selector(paste:))
        return _editable && [NSImage canInitWithPasteboard:NSPasteboard.generalPasteboard];
    if (action == @selector(crop:))
        return !NSIsEmptyRect(_selection);
    if (action == @selector(selectAll:))
        return _image && [_mode isEqual:IKToolModeSelect];
    return _image != NULL;
}

#pragma mark Dropping

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info
{
    return _dragAndDrop && _editable && info.draggingSource != self ? NSDragOperationCopy : NSDragOperationNone;
}

- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)info { return [self draggingEntered:info]; }
- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)info { return YES; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)info { return [self readFrom:info.draggingPasteboard]; }

#pragma mark Events

- (NSEvent *)nextDrag
{
    return [self.window nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp];
}

- (void)panFrom:(NSEvent *)event
{
    NSPoint from = event.locationInWindow, origin = _origin;
    NSPoint seen = _clip.bounds.origin;
    [NSCursor.closedHandCursor push];
    while ((event = [self nextDrag]).type == NSEventTypeLeftMouseDragged) {
        NSPoint to = event.locationInWindow;
        if (_clip) {
            NSSize room = [self room], all = self.frame.size;
            NSPoint at = NSMakePoint(MAX(0, MIN(all.width - room.width, seen.x + from.x - to.x)),
                                     MAX(0, MIN(all.height - room.height, seen.y + from.y - to.y)));
            [_clip scrollToPoint:at];
            [self.enclosingScrollView reflectScrolledClipView:_clip];
        } else {
            _panned = YES;
            _origin = NSMakePoint(origin.x + to.x - from.x, origin.y + to.y - from.y);
            [self place];
        }
    }
    [NSCursor pop];
}

/* 0 to 7 anticlockwise from the lower left, or -1. */
- (NSInteger)knobAt:(NSPoint)point
{
    if (NSIsEmptyRect(_selection))
        return -1;
    for (NSInteger i = 0; i < 8; i++)
        if (NSPointInRect(point, NSInsetRect([self knob:i], -2, -2)))
            return i;
    return -1;
}

static const signed char kKnobs[8][2] = {{0, 0}, {1, 0}, {2, 0}, {2, 1}, {2, 2}, {1, 2}, {0, 2}, {0, 1}};

- (NSRect)knob:(NSInteger)i
{
    NSRect box = [self displayedRectInView:_selection];
    return NSMakeRect(box.origin.x + box.size.width * kKnobs[i][0] / 2 - kKnob / 2,
                      box.origin.y + box.size.height * kKnobs[i][1] / 2 - kKnob / 2, kKnob, kKnob);
}

- (void)selectFrom:(NSEvent *)event
{
    NSPoint down = [self convertPoint:event.locationInWindow fromView:nil], from = [self displayedPoint:down];
    NSRect was = _selection;
    NSInteger knob = [self knobAt:down];
    BOOL move = knob < 0 && NSPointInRect(from, was);
    NSSize all = [self imageSize];
    if (knob < 0 && !move)
        self.selectionRect = NSZeroRect;
    while ((event = [self nextDrag]).type == NSEventTypeLeftMouseDragged) {
        [self autoscroll:event];
        NSPoint to = [self displayedPoint:[self convertPoint:event.locationInWindow fromView:nil]];
        CGFloat x0 = from.x, y0 = from.y, x1 = to.x, y1 = to.y;
        if (move) {
            CGFloat x = MAX(0, MIN(all.width - was.size.width, was.origin.x + to.x - from.x));
            CGFloat y = MAX(0, MIN(all.height - was.size.height, was.origin.y + to.y - from.y));
            self.selectionRect = NSMakeRect(x, y, was.size.width, was.size.height);
            continue;
        }
        if (knob >= 0) {
            int h = kKnobs[knob][0], v = kKnobs[knob][1];
            x0 = h == 0 ? NSMaxX(was) : NSMinX(was);
            x1 = h == 1 ? NSMaxX(was) : to.x;
            y0 = v == 0 ? NSMaxY(was) : NSMinY(was);
            y1 = v == 1 ? NSMaxY(was) : to.y;
        }
        x0 = round(x0), x1 = round(x1), y0 = round(y0), y1 = round(y1);
        self.selectionRect = NSMakeRect(MIN(x0, x1), MIN(y0, y1), fabs(x1 - x0), fabs(y1 - y0));
    }
}

- (void)rotateFrom:(NSEvent *)event
{
    NSRect box = [self displayedRectInView:(NSRect){NSZeroPoint, [self imageSize]}];
    NSPoint middle = NSMakePoint(NSMidX(box), NSMidY(box));
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    CGFloat from = atan2(p.y - middle.y, p.x - middle.x), angle = _angle;
    while ((event = [self nextDrag]).type == NSEventTypeLeftMouseDragged) {
        p = [self convertPoint:event.locationInWindow fromView:nil];
        self.rotationAngle = angle + atan2(p.y - middle.y, p.x - middle.x) - from;
    }
}

- (void)mouseDown:(NSEvent *)event
{
    if (!_image) {
        [super mouseDown:event];
        return;
    }
    if (event.clickCount == 2 && _opensPanel) {
        IKImageEditPanel *panel = IKImageEditPanel.sharedImageEditPanel;
        panel.dataSource = self;
        [panel makeKeyAndOrderFront:self];
    } else if ([_mode isEqual:IKToolModeMove]) {
        [self panFrom:event];
    } else if ([_mode isEqual:IKToolModeSelect]) {
        [self selectFrom:event];
    } else if ([_mode isEqual:IKToolModeRotate]) {
        [self rotateFrom:event];
    } else {
        [super mouseDown:event];
    }
}

- (void)magnifyWithEvent:(NSEvent *)event { [self zoomTo:_zoom * (1 + event.magnification)]; }
- (void)rotateWithEvent:(NSEvent *)event
{
    if (_editable)
        self.rotationAngle = _angle + event.rotation * M_PI / 180;
}

- (void)resetCursorRects
{
    if (!_image)
        return;
    if ([_mode isEqual:IKToolModeMove])
        [self addCursorRect:self.visibleRect cursor:NSCursor.openHandCursor];
    else if ([_mode isEqual:IKToolModeSelect])
        [self addCursorRect:self.visibleRect cursor:NSCursor.crosshairCursor];
}

#pragma mark Drawing

- (void)drawRect:(NSRect)dirty
{
    [_background set];
    NSRectFill(dirty);
    if (!_image)
        return;
    CGContextRef c = NSGraphicsContext.currentContext.CGContext;
    CGContextSaveGState(c);
    CGFloat pixels = _scale * [self pixelScale];
    CGContextSetInterpolationQuality(c, pixels >= 2 && !_angle ? kCGInterpolationNone : kCGInterpolationHigh);
    CGContextConcatCTM(c, [self imageToView]);
    CGImageRef from = !_angle ? CGImageRetain(self.image) : [self corrected];
    CGContextDrawImage(c, rawBounds(_image), from);
    CGImageRelease(from);
    CGContextRestoreGState(c);
    if (NSIsEmptyRect(_selection))
        return;
    NSRect box = [self displayedRectInView:_selection];
    NSBezierPath *outside = [NSBezierPath bezierPathWithRect:[self displayedRectInView:(NSRect){NSZeroPoint, [self imageSize]}]];
    [outside appendBezierPathWithRect:box];
    outside.windingRule = NSWindingRuleEvenOdd;
    [[NSColor colorWithCalibratedWhite:0 alpha:0.5] set];
    [outside fill];
    [NSColor.whiteColor set];
    NSFrameRectWithWidth(box, 1);
    for (NSInteger i = 0; i < 8; i++) {
        NSRect knob = [self knob:i];
        [NSColor.whiteColor set];
        NSRectFill(knob);
        [NSColor.darkGrayColor set];
        NSFrameRect(knob);
    }
}

#pragma mark Overlays

- (void)setOverlay:(CALayer *)layer forType:(NSString *)type
{
    CALayer **slot = [type isEqual:IKOverlayTypeImage] ? &_imageOverlay : [type isEqual:IKOverlayTypeBackground] ? &_backgroundOverlay : NULL;
    if (!slot)
        return;
    [*slot removeFromSuperlayer];
    [layer retain];
    [*slot release];
    *slot = layer;
    [self updateOverlays];
}

- (CALayer *)overlayForType:(NSString *)type
{
    return [type isEqual:IKOverlayTypeImage] ? _imageOverlay : [type isEqual:IKOverlayTypeBackground] ? _backgroundOverlay : nil;
}

/* The background's covers the view; the image's is in the image's own coordinates, and turns and zooms with it. */
- (void)updateOverlays
{
    if (!_imageOverlay && !_backgroundOverlay)
        return;
    self.wantsLayer = YES;
    CALayer *root = self.layer;
    if (!root)
        return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (_backgroundOverlay) {
        if (_backgroundOverlay.superlayer != root)
            [root insertSublayer:_backgroundOverlay atIndex:0];
        _backgroundOverlay.frame = root.bounds;
    }
    if (_imageOverlay) {
        if (!_imageHolder) {
            _imageHolder = [CALayer new];
            _imageHolder.anchorPoint = CGPointZero;
        }
        if (_imageHolder.superlayer != root)
            [root addSublayer:_imageHolder];
        if (_imageOverlay.superlayer != _imageHolder)
            [_imageHolder addSublayer:_imageOverlay];
        _imageHolder.hidden = !_image;
        if (_image) {
            _imageHolder.bounds = rawBounds(_image);
            _imageHolder.position = CGPointZero;
            _imageHolder.affineTransform = [self imageToView];
        }
    }
    [CATransaction commit];
}

- (void)viewDidMoveToWindow
{
    [super viewDidMoveToWindow];
    [self updateOverlays];
}

@end
