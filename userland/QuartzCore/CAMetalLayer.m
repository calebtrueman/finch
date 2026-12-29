/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * CAMetalLayer: a layer Metal draws into. Its drawables are textures over IOSurfaces, which
 * the layer's device makes; one that's presented becomes the layer's contents, on the main
 * thread and without a copy. A surface is used again when no texture on it is left and
 * nothing shows it. Without a device there are no drawables, as on macOS.
 */
#import <Metal/Metal.h>
#import <IOSurface/IOSurface.h>
#include <dlfcn.h>
#include <pthread.h>
#include <unistd.h>
#import "CAPlay_Finch.h"

@interface CALayer (FinchPrivate)
- (void)_finchWillChange:(NSString *)key;
@end

/* What Finch's own device answers: runs a block when all that's committed now and uses a texture has run. */
@interface NSObject (FinchMetalDevice)
- (void)_finchAfterCommittedWorkOn:(id)texture do:(dispatch_block_t)block;
/* (and its textures) */
- (void)_finchIsDrawable:(BOOL)framebufferOnly;
@end

@class CAMetalDrawable;
@interface CAMetalLayer (FinchDrawables)
- (void)_finchPresent:(CAMetalDrawable *)drawable;
- (CFTimeInterval)_finchLastShown;
@end

__attribute__((visibility("default")))
@interface CAMetalDrawable : NSObject <CAMetalDrawable> {
@public
    CAMetalLayer *_layer;
    id<MTLTexture> _texture;
    IOSurfaceRef _surface;
    NSUInteger _drawableID;
    CFTimeInterval _presentedTime;
    NSMutableArray *_handlers;
    BOOL _presented;
}
@end

@implementation CAMetalDrawable

- (void)dealloc
{
    [(id)_texture release];
    if (_surface)
        CFRelease(_surface);
    [_layer release];
    [_handlers release];
    [super dealloc];
}

- (id<MTLTexture>)texture { return _texture; }
- (CAMetalLayer *)layer { return _layer; }
- (NSUInteger)drawableID { return _drawableID; }
- (CFTimeInterval)presentedTime
{
    @synchronized(self) {
        return _presentedTime;
    }
}

- (void)addPresentedHandler:(MTLDrawablePresentedHandler)block
{
    @synchronized(self) {
        if (!_handlers)
            _handlers = [[NSMutableArray alloc] init];
        [_handlers addObject:[[block copy] autorelease]];
    }
}

/* It shows since then (0: it never did). */
- (void)_finchPresentedAt:(CFTimeInterval)time
{
    NSArray *handlers;
    @synchronized(self) {
        _presentedTime = time;
        handlers = [_handlers autorelease];
        _handlers = nil;
    }
    for (MTLDrawablePresentedHandler handler in handlers)
        handler(self);
}

- (void)present
{
    @synchronized(self) {
        if (_presented)
            return;
        _presented = YES;
    }
    /* (what draws in it may still be running) */
    void (^show)(void) = ^{ [_layer _finchPresent:self]; };
    id device = [_layer device];
    if (![device respondsToSelector:@selector(_finchAfterCommittedWorkOn:do:)])
        show();
    else if ([_layer presentsWithTransaction]) {
        /* (it belongs to the caller's transaction) */
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        [device _finchAfterCommittedWorkOn:self.texture do:^{ dispatch_semaphore_signal(done); }];
        dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
        dispatch_release(done);
        show();
    } else
        [device _finchAfterCommittedWorkOn:self.texture do:show];
}

- (void)presentAtTime:(CFTimeInterval)time
{
    CFTimeInterval left = time - CACurrentMediaTime();
    if (left <= 0)
        [self present];
    else
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(left * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{ [self present]; });
}

/* (the frame before it stays at least that long) */
- (void)presentAfterMinimumDuration:(CFTimeInterval)duration
{
    [self presentAtTime:[_layer _finchLastShown] + duration];
}

@end

/* The formats a layer takes, and the surfaces behind them; 0: taken, but Finch can't show it. */
static BOOL
layer_format(MTLPixelFormat format, uint32_t *surface, size_t *bytes)
{
    *bytes = 4;
    switch ((NSUInteger)format) {
    case MTLPixelFormatRGBA8Unorm: case MTLPixelFormatRGBA8Unorm_sRGB: *surface = 'RGBA'; return YES;
    case MTLPixelFormatBGRA8Unorm: case MTLPixelFormatBGRA8Unorm_sRGB: *surface = 'BGRA'; return YES;
    case MTLPixelFormatRGB10A2Unorm: *surface = 'R10k'; return YES;
    case MTLPixelFormatBGR10A2Unorm: *surface = 'l10r'; return YES;
    case MTLPixelFormatRGBA16Float: *surface = 'RGhA', *bytes = 8; return YES;
    case MTLPixelFormatBGRA10_XR: case MTLPixelFormatBGRA10_XR_sRGB: *surface = 'w40a', *bytes = 8; return YES;
    case MTLPixelFormatBGR10_XR: case MTLPixelFormatBGR10_XR_sRGB: *surface = 'w30r'; return YES;
    case MTLPixelFormatR8Unorm: case MTLPixelFormatR8Unorm_sRGB: case MTLPixelFormatRG8Unorm: case MTLPixelFormatRG8Unorm_sRGB:
    case MTLPixelFormatRG16Float: case 550: case 551:
        *surface = 0;
        return YES;
    default:
        return NO;
    }
}

/* Floats are linear, and wide formats go beyond sRGB. */
static CGColorSpaceRef
default_space(MTLPixelFormat format)
{
    return CGColorSpaceCreateWithName(format == MTLPixelFormatRGBA16Float ? kCGColorSpaceExtendedLinearSRGB
                                      : format >= 550 && format <= MTLPixelFormatBGR10_XR_sRGB ? kCGColorSpaceExtendedSRGB : kCGColorSpaceSRGB);
}

@implementation CAMetalLayer {
    id<MTLDevice> _finchDevice;
    MTLPixelFormat _pixelFormat;
    BOOL _framebufferOnly, _presentsWithTransaction, _wantsEDR, _displaySync, _allowsTimeout;
    CGSize _drawableSize;
    NSUInteger _maximumDrawableCount;
    CGColorSpaceRef _colorspace;
    BOOL _ownSpace;                              /* the app set it */
    NSDictionary *_hud;
    CAEDRMetadata *_edr;
    pthread_mutex_t _lock;                       /* for what's below */
    NSMutableArray *_surfaces;                   /* of the size, format and space set now */
    NSUInteger _nextID, _shownID;
    CAMetalDrawable *_next;                      /* the frame that's about to show */
    IOSurfaceRef _front;                         /* the surface that shows, */
    CFTimeInterval _shownTime;                   /* since then */
}

- (instancetype)init
{
    self = [super init];
    if (self) {
        pthread_mutex_init(&_lock, NULL);
        _pixelFormat = MTLPixelFormatBGRA8Unorm;
        _framebufferOnly = YES;
        _maximumDrawableCount = 3;
        _displaySync = YES;
        _allowsTimeout = YES;
        [self setOpaque:YES];
    }
    return self;
}

- (instancetype)initWithLayer:(id)layer
{
    self = [super initWithLayer:layer];
    if (self) {
        pthread_mutex_init(&_lock, NULL);
        if ([layer isKindOfClass:[CAMetalLayer class]]) {
            CAMetalLayer *o = layer;
            _finchDevice = [(id)o->_finchDevice retain];
            _pixelFormat = o->_pixelFormat, _framebufferOnly = o->_framebufferOnly, _presentsWithTransaction = o->_presentsWithTransaction;
            _wantsEDR = o->_wantsEDR, _displaySync = o->_displaySync, _allowsTimeout = o->_allowsTimeout;
            _drawableSize = o->_drawableSize, _maximumDrawableCount = o->_maximumDrawableCount;
            _colorspace = CGColorSpaceRetain(o->_colorspace);
            _hud = [o->_hud copy], _edr = [o->_edr retain];
        }
    }
    return self;
}

- (void)dealloc
{
    [(id)_finchDevice release];
    CGColorSpaceRelease(_colorspace);
    [_hud release];
    [_edr release];
    [_surfaces release];
    [_next release];
    if (_front)
        CFRelease(_front);
    pthread_mutex_destroy(&_lock);
    [super dealloc];
}

/* Drawables made from now on are other ones. */
- (void)_finchForgetSurfaces
{
    pthread_mutex_lock(&_lock);
    [_surfaces release];
    _surfaces = nil;
    pthread_mutex_unlock(&_lock);
}

- (id<MTLDevice>)device { return _finchDevice; }
- (void)setDevice:(id<MTLDevice>)d
{
    if (d == _finchDevice)
        return;
    [(id)_finchDevice autorelease];
    _finchDevice = [(id)d retain];
    [self _finchForgetSurfaces];
}
- (id<MTLDevice>)preferredDevice
{
    static id<MTLDevice> (*create)(void);
    static dispatch_once_t once;
    dispatch_once(&once, ^{ create = (id<MTLDevice>(*)(void))dlsym(RTLD_DEFAULT, "MTLCreateSystemDefaultDevice"); });
    return create ? [(id)create() autorelease] : nil;
}

- (MTLPixelFormat)pixelFormat { return _pixelFormat; }
- (void)setPixelFormat:(MTLPixelFormat)format
{
    uint32_t surface;
    size_t bytes;
    if (format == _pixelFormat && (_colorspace || _ownSpace))
        return;
    if (!layer_format(format, &surface, &bytes))
        [NSException raise:@"CAMetalLayerInvalid" format:@"invalid pixel format %lu", (unsigned long)format];
    _pixelFormat = format;
    if (!_ownSpace) {
        CGColorSpaceRelease(_colorspace);
        _colorspace = default_space(format);
    }
    [self _finchForgetSurfaces];
}
- (CGSize)drawableSize { return _drawableSize; }
- (void)setDrawableSize:(CGSize)size
{
    size = CGSizeMake(floor(size.width), floor(size.height));
    if (!(size.width >= 1 && size.height >= 1 && size.width <= 16384 && size.height <= 16384) || CGSizeEqualToSize(size, _drawableSize))
        return;
    _drawableSize = size;
    [self _finchForgetSurfaces];
}
- (NSUInteger)maximumDrawableCount { return _maximumDrawableCount; }
- (void)setMaximumDrawableCount:(NSUInteger)count
{
    if (count < 2 || count > 3)
        [NSException raise:@"CAMetalLayerInvalidMaximumDrawableCount"
                    format:@"failed trying to set maximumDrawableCount to %lu outside of the valid range of [2, 3]", (unsigned long)count];
    if (count != _maximumDrawableCount)
        [self _finchForgetSurfaces];
    _maximumDrawableCount = count;
}

- (BOOL)framebufferOnly { return _framebufferOnly; }
- (void)setFramebufferOnly:(BOOL)flag { _framebufferOnly = flag; }
- (BOOL)presentsWithTransaction { return _presentsWithTransaction; }
- (void)setPresentsWithTransaction:(BOOL)flag { _presentsWithTransaction = flag; }
- (BOOL)wantsExtendedDynamicRangeContent { return _wantsEDR; }
- (void)setWantsExtendedDynamicRangeContent:(BOOL)flag { _wantsEDR = flag; }
- (BOOL)displaySyncEnabled { return _displaySync; }
- (void)setDisplaySyncEnabled:(BOOL)flag { _displaySync = flag; }
- (BOOL)allowsNextDrawableTimeout { return _allowsTimeout; }
- (void)setAllowsNextDrawableTimeout:(BOOL)flag { _allowsTimeout = flag; }
- (NSDictionary *)developerHUDProperties { return _hud; }
- (void)setDeveloperHUDProperties:(NSDictionary *)properties { [_hud autorelease]; _hud = [properties copy]; }
- (CAEDRMetadata *)EDRMetadata { return _edr; }
- (void)setEDRMetadata:(CAEDRMetadata *)m { [_edr autorelease]; _edr = [m retain]; }
- (id<MTLResidencySet>)residencySet { return nil; }

- (CGColorSpaceRef)colorspace { return _colorspace; }
- (void)setColorspace:(CGColorSpaceRef)c
{
    CGColorSpaceRetain(c);
    CGColorSpaceRelease(_colorspace);
    _colorspace = c;
    _ownSpace = c != NULL;
    [self _finchForgetSurfaces];
}

#pragma mark Drawables

- (IOSurfaceRef)_finchCreateSurface CF_RETURNS_RETAINED
{
    uint32_t format;
    size_t bytes;
    if (!layer_format(_pixelFormat, &format, &bytes) || !format)
        return NULL;
    size_t w = (size_t)_drawableSize.width, h = (size_t)_drawableSize.height, row = (w * bytes + 255) & ~(size_t)255;
    IOSurfaceRef s = IOSurfaceCreate((CFDictionaryRef)@{
        (id)kIOSurfaceWidth : @(w), (id)kIOSurfaceHeight : @(h), (id)kIOSurfaceBytesPerElement : @(bytes), (id)kIOSurfaceBytesPerRow : @(row),
        (id)kIOSurfaceAllocSize : @(row * h), (id)kIOSurfacePixelFormat : @(format), (id)kIOSurfaceName : @"CAMetalLayer Display Drawable"
    });
    if (!s)
        return NULL;
    CGColorSpaceRef space = _colorspace ? CGColorSpaceRetain(_colorspace) : default_space(_pixelFormat);
    CFPropertyListRef list = CGColorSpaceCopyPropertyList(space);
    if (list) {
        IOSurfaceSetValue(s, CFSTR("IOSurfaceColorSpace"), list);
        CFRelease(list);
    }
    CGColorSpaceRelease(space);
    return s;
}

/* A surface nothing is drawn in, waits with, or shows (with the lock held). */
- (IOSurfaceRef)_finchFreeSurface CF_RETURNS_RETAINED
{
    for (id each in _surfaces) {
        IOSurfaceRef s = (IOSurfaceRef)each;
        if (s != _front && (!_next || s != _next->_surface) && !IOSurfaceIsInUse(s))
            return (IOSurfaceRef)CFRetain(s);
    }
    /* (a layer that doesn't show may have any number, as on macOS) */
    if ([_surfaces count] >= _maximumDrawableCount && [self _finchCommitted])
        return NULL;
    IOSurfaceRef s = [self _finchCreateSurface];
    if (s) {
        if (!_surfaces)
            _surfaces = [[NSMutableArray alloc] init];
        [_surfaces addObject:(id)s];
    }
    return s;
}

- (id<CAMetalDrawable>)nextDrawable
{
    uint32_t format;
    size_t bytes;
    if (_finchDevice && _drawableSize.width < 1) {
        /* (one never set is the layer's own size when it's first needed, and stays) */
        CGSize own = self.bounds.size;
        CGFloat scale = self.contentsScale;
        self.drawableSize = CGSizeMake(own.width * scale, own.height * scale);
    }
    if (!_finchDevice || _drawableSize.width < 1 || !layer_format(_pixelFormat, &format, &bytes) || !format)
        return nil;
    if (pthread_main_np())
        [self _finchShowNext];
    CAMetalDrawable *d = [[[CAMetalDrawable alloc] init] autorelease];
    CFTimeInterval end = CACurrentMediaTime() + 1;
    for (;;) {
        pthread_mutex_lock(&_lock);
        IOSurfaceRef s = [self _finchFreeSurface];
        if (s) {
            /* (made with the lock held: from here on the surface is in use) */
            MTLTextureDescriptor *t = [NSClassFromString(@"MTLTextureDescriptor") texture2DDescriptorWithPixelFormat:_pixelFormat
                width:(NSUInteger)_drawableSize.width height:(NSUInteger)_drawableSize.height mipmapped:NO];
            t.usage = _framebufferOnly ? MTLTextureUsageRenderTarget
                                       : MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsagePixelFormatView;
            t.storageMode = MTLStorageModeManaged;
            d->_surface = s;
            d->_texture = [_finchDevice newTextureWithDescriptor:t iosurface:s plane:0];
            d->_texture.label = @"CAMetalLayer Display Drawable";
            if ([(id)d->_texture respondsToSelector:@selector(_finchIsDrawable:)])
                [(id)d->_texture _finchIsDrawable:_framebufferOnly];
            d->_layer = [self retain];
            d->_drawableID = _nextID++;
        }
        pthread_mutex_unlock(&_lock);
        if (s)
            return d->_texture ? d : nil;
        if (_allowsTimeout && CACurrentMediaTime() >= end)
            return nil;
        usleep(1000);
    }
}

/* From any thread, once the drawable's work is done. A frame that comes before the last one showed takes its place. */
- (void)_finchPresent:(CAMetalDrawable *)drawable
{
    pthread_mutex_lock(&_lock);
    BOOL late = drawable->_drawableID < _shownID || (_next && drawable->_drawableID < _next->_drawableID), waits = _next != nil;
    CAMetalDrawable *skipped = late ? [drawable retain] : _next;
    if (!late)
        _next = [drawable retain];
    pthread_mutex_unlock(&_lock);
    [skipped _finchPresentedAt:0];
    [skipped release];
    if (_presentsWithTransaction)
        [self _finchShowNext];
    else if (!late && !waits)
        dispatch_async(dispatch_get_main_queue(), ^{ [self _finchShowNext]; });
}

- (CFTimeInterval)_finchLastShown
{
    pthread_mutex_lock(&_lock);
    CFTimeInterval time = _shownTime;
    pthread_mutex_unlock(&_lock);
    return time;
}

- (void)_finchShowNext
{
    pthread_mutex_lock(&_lock);
    CAMetalDrawable *d = _next;
    _next = nil;
    IOSurfaceRef before = _front;
    if (d) {
        _front = (IOSurfaceRef)CFRetain(d->_surface);
        _shownID = d->_drawableID;
        _shownTime = CACurrentMediaTime();
    }
    pthread_mutex_unlock(&_lock);
    if (!d)
        return;
    /* (others see by the seed that its pixels are new) */
    IOSurfaceLock(d->_surface, 0, NULL);
    IOSurfaceUnlock(d->_surface, 0, NULL);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [self setContents:(id)d->_surface];
    [CATransaction commit];
    [d _finchPresentedAt:[self _finchCommitted] ? CACurrentMediaTime() : 0];
    if (before)
        CFRelease(before);
    [d release];
}

@end
