/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * MTKView: a view over a CAMetalLayer. It draws at its rate while it's in a window (or when asked, if
 * it's paused or draws by need), and makes what a frame's pass needs besides the drawable: a texture for
 * depth and stencil, and one with several samples.
 */
#import <MetalKit/MetalKit.h>

@implementation MTKView {
    __weak id<MTKViewDelegate> _delegate;
    CAMetalLayer *_metalLayer;
    MTLTextureUsage _depthStencilAttachmentTextureUsage;
    MTLTextureUsage _multisampleColorAttachmentTextureUsage;
    MTLStorageMode _depthStencilStorageMode;
    MTLPixelFormat _depthStencilPixelFormat;
    NSUInteger _sampleCount;
    MTLClearColor _clearColor;
    double _clearDepth;
    uint32_t _clearStencil;
    NSInteger _preferredFramesPerSecond;
    BOOL _enableSetNeedsDisplay;
    BOOL _autoResizeDrawable;
    BOOL _paused;
    CGSize _drawableSize;
    id<CAMetalDrawable> _drawable;               /* this frame's */
    id<MTLTexture> _depthStencil, _multisample;
    NSTimer *_timer;
    BOOL _wanted;                                /* it was asked to draw */
}

- (void)finishInitializationWithDevice:(id<MTLDevice>)device
{
    _metalLayer = [[CAMetalLayer alloc] init];
    _metalLayer.device = device;
    _metalLayer.bounds = (CGRect){CGPointZero, self.bounds.size};
    self.wantsLayer = YES;                       /* (-makeBackingLayer) */
    _depthStencilAttachmentTextureUsage = MTLTextureUsageRenderTarget;
    _multisampleColorAttachmentTextureUsage = MTLTextureUsageRenderTarget;
    _depthStencilStorageMode = MTLStorageModePrivate;
    _depthStencilPixelFormat = MTLPixelFormatInvalid;
    _sampleCount = 1;
    _clearColor = MTLClearColorMake(0.0, 0.0, 0.0, 1.0);
    _clearDepth = 1.0;
    _preferredFramesPerSecond = 60;
    _autoResizeDrawable = YES;
    [self updateDrawableSize];
}

- (instancetype)initWithFrame:(CGRect)frameRect device:(id<MTLDevice>)device
{
    if ((self = [super initWithFrame:frameRect]))
        [self finishInitializationWithDevice:device];
    return self;
}

- (instancetype)initWithFrame:(NSRect)frameRect
{
    return [self initWithFrame:frameRect device:nil];
}

- (instancetype)initWithCoder:(NSCoder *)coder
{
    if ((self = [super initWithCoder:coder]))
        [self finishInitializationWithDevice:nil];
    return self;
}

- (void)dealloc { [_timer invalidate]; }

- (CALayer *)makeBackingLayer { return _metalLayer ?: [super makeBackingLayer]; }
- (BOOL)isOpaque { return NO; }

- (void)updateDrawableSize
{
    if (_autoResizeDrawable)
        [self takeDrawableSize:[self convertSizeToBacking:self.bounds.size]];
}
- (void)takeDrawableSize:(CGSize)size
{
    if (CGSizeEqualToSize(size, _drawableSize))
        return;
    _drawableSize = size;                        /* (the layer hears of it at the next draw) */
    if ([_delegate respondsToSelector:@selector(mtkView:drawableSizeWillChange:)])
        [_delegate mtkView:self drawableSizeWillChange:size];
}

- (void)setFrameSize:(NSSize)size
{
    NSSize was = self.bounds.size;
    [super setFrameSize:size];
    NSSize is = self.bounds.size;
    _metalLayer.bounds = (CGRect){CGPointZero, is};
    _wanted = YES;
    if (!_autoResizeDrawable || NSEqualSizes(was, is))
        return;
    /* (a size the app chose grows with the view) */
    if (was.width > 0 && was.height > 0 && _drawableSize.width > 0 && _drawableSize.height > 0)
        [self takeDrawableSize:CGSizeMake(round(_drawableSize.width * is.width / was.width), round(_drawableSize.height * is.height / was.height))];
    else
        [self updateDrawableSize];
}
- (void)viewDidChangeBackingProperties
{
    [super viewDidChangeBackingProperties];
    [self updateDrawableSize];
}

/* --- when it draws --- */

- (void)viewDidMoveToWindow
{
    [super viewDidMoveToWindow];
    _wanted = YES;
    [self updateDrawableSize];
    [self updateTimer];
}
- (void)updateTimer
{
    [_timer invalidate];
    _timer = nil;
    if (_paused || _enableSetNeedsDisplay || !self.window)
        return;
    __weak MTKView *view = self;
    _timer = [NSTimer timerWithTimeInterval:1.0 / (_preferredFramesPerSecond > 0 ? (double)_preferredFramesPerSecond : 60) repeats:YES block:^(NSTimer *t) {
        if (view.window.visible && !view.hiddenOrHasHiddenAncestor)
            [view drawFrame];
    }];
    [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];
}

/* (its layer's new contents are shown by a redraw of the window, which mustn't ask for the next frame) */
- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer
{
    if (!_enableSetNeedsDisplay || !_wanted)
        return;
    _wanted = NO;
    [self drawFrame];
}
- (void)setNeedsDisplay:(BOOL)flag
{
    _wanted = _wanted || flag;
    [super setNeedsDisplay:flag];
}
- (void)setNeedsDisplayInRect:(NSRect)rect
{
    _wanted = YES;
    [super setNeedsDisplayInRect:rect];
}
- (void)_finchLayerChanged { [super setNeedsDisplayInRect:self.bounds]; }

- (void)draw
{
    /* (one that draws at its rate doesn't outside a window) */
    if (_paused || _enableSetNeedsDisplay || self.window)
        [self drawFrame];
}
- (void)drawFrame
{
    static IMP base;
    if (!base)
        base = [MTKView instanceMethodForSelector:@selector(drawRect:)];
    @autoreleasepool {
        _metalLayer.drawableSize = _drawableSize;
        if ([self methodForSelector:@selector(drawRect:)] != base)
            [self drawRect:self.bounds];
        else
            [_delegate drawInMTKView:self];
        _drawable = nil;
    }
}
- (void)drawRect:(NSRect)rect {}

/* --- what a frame draws on --- */

- (id<CAMetalDrawable>)currentDrawable
{
    if (!_drawable)
        _drawable = [_metalLayer nextDrawable];
    return _drawable;
}

- (id<MTLTexture>)texture:(id<MTLTexture>)had format:(MTLPixelFormat)format usage:(MTLTextureUsage)usage storage:(MTLStorageMode)storage
{
    CGSize size = _drawableSize;
    NSUInteger w = (NSUInteger)size.width, h = (NSUInteger)size.height;
    if (format == MTLPixelFormatInvalid || !w || !h || !self.device)
        return nil;
    if (had && had.device == self.device && had.width == w && had.height == h && had.pixelFormat == format && had.sampleCount == _sampleCount && had.usage == usage &&
        had.storageMode == storage)
        return had;
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:w height:h mipmapped:NO];
    d.textureType = _sampleCount > 1 ? MTLTextureType2DMultisample : MTLTextureType2D;
    d.sampleCount = _sampleCount, d.usage = usage, d.storageMode = storage;
    return [self.device newTextureWithDescriptor:d];
}
- (id<MTLTexture>)depthStencilTexture
{
    return _depthStencil = [self texture:_depthStencil format:_depthStencilPixelFormat usage:_depthStencilAttachmentTextureUsage storage:_depthStencilStorageMode];
}
- (id<MTLTexture>)multisampleColorTexture
{
    if (_sampleCount > 1)
        _multisample = [self texture:_multisample format:self.colorPixelFormat usage:_multisampleColorAttachmentTextureUsage storage:MTLStorageModePrivate];
    return _multisample;
}

- (MTLRenderPassDescriptor *)currentRenderPassDescriptor
{
    id<CAMetalDrawable> drawable = self.currentDrawable;
    if (!drawable)
        return nil;
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
    MTLRenderPassColorAttachmentDescriptor *color = d.colorAttachments[0];
    color.loadAction = MTLLoadActionClear, color.clearColor = _clearColor;
    if (_sampleCount > 1) {
        color.texture = self.multisampleColorTexture, color.resolveTexture = drawable.texture;
        color.storeAction = MTLStoreActionMultisampleResolve;
    } else
        color.texture = drawable.texture, color.storeAction = MTLStoreActionStore;
    id<MTLTexture> ds = self.depthStencilTexture;
    switch (_depthStencilPixelFormat) {
    case MTLPixelFormatDepth32Float: case MTLPixelFormatDepth16Unorm: case MTLPixelFormatDepth32Float_Stencil8: case MTLPixelFormatDepth24Unorm_Stencil8:
        d.depthAttachment.texture = ds, d.depthAttachment.clearDepth = _clearDepth;
        break;
    default: break;
    }
    d.depthAttachment.loadAction = d.stencilAttachment.loadAction = MTLLoadActionClear;
    d.depthAttachment.storeAction = d.stencilAttachment.storeAction = MTLStoreActionDontCare;
    switch (_depthStencilPixelFormat) {
    case MTLPixelFormatStencil8: case MTLPixelFormatDepth32Float_Stencil8: case MTLPixelFormatDepth24Unorm_Stencil8: case MTLPixelFormatX32_Stencil8: case MTLPixelFormatX24_Stencil8:
        d.stencilAttachment.texture = ds, d.stencilAttachment.clearStencil = _clearStencil;
        break;
    default: break;
    }
    return d;
}

- (id<MTKViewDelegate>)delegate { return _delegate; }
- (void)setDelegate:(id<MTKViewDelegate>)delegate { _delegate = delegate; }

- (id<MTLDevice>)device { return _metalLayer.device; }
- (void)setDevice:(id<MTLDevice>)device
{
    _metalLayer.device = device;
    [self releaseDrawables];
}

- (MTL4RenderPassDescriptor *)currentMTL4RenderPassDescriptor { return nil; }
- (id<MTLResidencySet>)residencySet { return nil; }
- (id<MTLDevice>)preferredDevice { return _metalLayer.preferredDevice; }
- (CGSize)preferredDrawableSize { return [self convertSizeToBacking:self.bounds.size]; }
- (void)releaseDrawables { _drawable = nil, _depthStencil = nil, _multisample = nil; }

- (BOOL)framebufferOnly { return _metalLayer.framebufferOnly; }
- (void)setFramebufferOnly:(BOOL)value { _metalLayer.framebufferOnly = value; }
- (BOOL)presentsWithTransaction { return _metalLayer.presentsWithTransaction; }
- (void)setPresentsWithTransaction:(BOOL)value { _metalLayer.presentsWithTransaction = value; }
- (MTLPixelFormat)colorPixelFormat { return _metalLayer.pixelFormat; }
- (void)setColorPixelFormat:(MTLPixelFormat)value { _metalLayer.pixelFormat = value; }
- (CGColorSpaceRef)colorspace { return _metalLayer.colorspace; }
- (void)setColorspace:(CGColorSpaceRef)value { _metalLayer.colorspace = value; }
- (CGSize)drawableSize { return _drawableSize; }
- (void)setDrawableSize:(CGSize)value { [self takeDrawableSize:value]; }

- (MTLTextureUsage)depthStencilAttachmentTextureUsage { return _depthStencilAttachmentTextureUsage; }
- (void)setDepthStencilAttachmentTextureUsage:(MTLTextureUsage)value { _depthStencilAttachmentTextureUsage = value; }
- (MTLTextureUsage)multisampleColorAttachmentTextureUsage { return _multisampleColorAttachmentTextureUsage; }
- (void)setMultisampleColorAttachmentTextureUsage:(MTLTextureUsage)value { _multisampleColorAttachmentTextureUsage = value; }
- (MTLStorageMode)depthStencilStorageMode { return _depthStencilStorageMode; }
- (void)setDepthStencilStorageMode:(MTLStorageMode)value { _depthStencilStorageMode = value; }
- (MTLPixelFormat)depthStencilPixelFormat { return _depthStencilPixelFormat; }
- (void)setDepthStencilPixelFormat:(MTLPixelFormat)value { _depthStencilPixelFormat = value; }
- (NSUInteger)sampleCount { return _sampleCount; }
- (void)setSampleCount:(NSUInteger)value { _sampleCount = value; }
- (MTLClearColor)clearColor { return _clearColor; }
- (void)setClearColor:(MTLClearColor)value { _clearColor = value; }
- (double)clearDepth { return _clearDepth; }
- (void)setClearDepth:(double)value { _clearDepth = value; }
- (uint32_t)clearStencil { return _clearStencil; }
- (void)setClearStencil:(uint32_t)value { _clearStencil = value; }
- (NSInteger)preferredFramesPerSecond { return _preferredFramesPerSecond; }
- (void)setPreferredFramesPerSecond:(NSInteger)value { _preferredFramesPerSecond = value, [self updateTimer]; }
- (BOOL)enableSetNeedsDisplay { return _enableSetNeedsDisplay; }
- (void)setEnableSetNeedsDisplay:(BOOL)value { _enableSetNeedsDisplay = value, [self updateTimer]; }
- (BOOL)autoResizeDrawable { return _autoResizeDrawable; }
- (void)setAutoResizeDrawable:(BOOL)value { _autoResizeDrawable = value; }
- (BOOL)isPaused { return _paused; }
- (void)setPaused:(BOOL)value { _paused = value, [self updateTimer]; }

@end
