/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Images as textures. A CGImage's pixels are taken as they are: 8 bits a component, gray, RGBA or BGRA.
 * Files and data go through ImageIO, and their colours aren't multiplied by alpha: 8-bit RGB
 * becomes BGRA (sRGB if that's the image's space or the caller says so), the rest keeps its components.
 * KTX and PVR files hold textures as they are (MTKTextureFile.m). ModelIO's textures aren't there yet, and are errors.
 */
#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import <MetalKit/MetalKit.h>
#import <dispatch/dispatch.h>
#import "MTKTextureFile.h"

NSString *const MTKTextureLoaderErrorDomain = @"MTKTextureLoaderErrorDomain";
NSString *const MTKTextureLoaderErrorKey = @"MTKTextureLoaderErrorKey";
NSString *const MTKTextureLoaderOptionAllocateMipmaps = @"MTKTextureLoaderOptionAllocateMipmaps";
NSString *const MTKTextureLoaderOptionGenerateMipmaps = @"MTKTextureLoaderOptionGenerateMipmaps";
NSString *const MTKTextureLoaderOptionSRGB = @"MTKTextureLoaderOptionSRGB";
NSString *const MTKTextureLoaderOptionTextureUsage = @"MTKTextureLoaderOptionTextureUsage";
NSString *const MTKTextureLoaderOptionTextureCPUCacheMode = @"MTKTextureLoaderOptionTextureCPUCacheMode";
NSString *const MTKTextureLoaderOptionTextureStorageMode = @"MTKTextureLoaderOptionTextureStorageMode";
NSString *const MTKTextureLoaderOptionCubeLayout = @"MTKTextureLoaderOptionCubeLayout";
NSString *const MTKTextureLoaderCubeLayoutVertical = @"MTKTextureLoaderCubeLayoutVertical";
NSString *const MTKTextureLoaderOptionOrigin = @"MTKTextureLoaderOptionOrigin";
NSString *const MTKTextureLoaderOriginTopLeft = @"MTKTextureLoaderOriginTopLeft";
NSString *const MTKTextureLoaderOriginBottomLeft = @"MTKTextureLoaderOriginBottomLeft";
NSString *const MTKTextureLoaderOriginFlippedVertically = @"MTKTextureLoaderOriginFlippedVertically";
NSString *const MTKTextureLoaderOptionLoadAsArray = @"MTKTextureLoaderOptionLoadAsArray";

static id
fail(NSError **error, NSString *why)
{
    if (error)
        *error = [NSError errorWithDomain:MTKTextureLoaderErrorDomain code:0
                                 userInfo:@{MTKTextureLoaderErrorKey : why, NSLocalizedDescriptionKey : why}];
    return nil;
}
static NSString *const Undecodable = @"Image decoding failed";

/* Where an image's components are, in units of one: red (or gray), green, blue, alpha (-1: none). */
typedef struct {
    int at[4], count;
    BOOL gray, premultiplied;
} Layout;

static BOOL
layout_of(CGImageRef image, Layout *l)
{
    size_t bits = CGImageGetBitsPerComponent(image);
    CGBitmapInfo info = CGImageGetBitmapInfo(image);
    CGImageAlphaInfo alpha = CGImageGetAlphaInfo(image);
    CGColorSpaceModel model = CGColorSpaceGetModel(CGImageGetColorSpace(image));
    CGBitmapInfo order = info & kCGBitmapByteOrderMask;
    if ((bits != 8 && bits != 16) || (info & kCGBitmapFloatComponents) || (model != kCGColorSpaceModelRGB && model != kCGColorSpaceModelMonochrome))
        return NO;
    l->gray = model == kCGColorSpaceModelMonochrome;
    int colors = l->gray ? 1 : 3;
    BOOL first = alpha == kCGImageAlphaFirst || alpha == kCGImageAlphaPremultipliedFirst || alpha == kCGImageAlphaNoneSkipFirst;
    BOOL has = alpha != kCGImageAlphaNone && alpha != kCGImageAlphaNoneSkipFirst && alpha != kCGImageAlphaNoneSkipLast;
    l->count = colors + (alpha != kCGImageAlphaNone);
    l->premultiplied = alpha == kCGImageAlphaPremultipliedFirst || alpha == kCGImageAlphaPremultipliedLast;
    if (CGImageGetBitsPerPixel(image) != (size_t)l->count * bits)
        return NO;
    for (int c = 0; c < 3; c++)
        l->at[c] = l->gray ? first : c + first;
    l->at[3] = has ? (first ? 0 : colors) : -1;
    if (bits == 8 && order == kCGBitmapByteOrder32Little && l->count == 4)
        for (int c = 0; c < 4; c++)
            l->at[c] = l->at[c] < 0 ? -1 : 3 - l->at[c];
    else if (bits == 8 && order != kCGBitmapByteOrderDefault && order != kCGBitmapByteOrder32Big)
        return NO;
    else if (bits == 16 && order != kCGBitmapByteOrder16Little && order != kCGBitmapByteOrder16Big && order != kCGBitmapByteOrderDefault)
        return NO;
    return YES;
}

/* An image's pixels for a texture, rows one after another. */
typedef struct {
    MTLPixelFormat format;
    NSData *bytes;
    NSUInteger width, height, row;
} Pixels;

/* As they are. */
static BOOL
pixels_of_image(CGImageRef image, Pixels *p)
{
    Layout l;
    if (!image || CGImageGetBitsPerComponent(image) != 8 || !layout_of(image, &l))
        return NO;
    if (l.gray && l.count == 1)
        p->format = MTLPixelFormatR8Unorm;
    else if (!l.gray && l.count == 4 && l.at[0] == 0)
        p->format = MTLPixelFormatRGBA8Unorm;
    else if (!l.gray && l.count == 4 && l.at[2] == 0)
        p->format = MTLPixelFormatBGRA8Unorm;
    else
        return NO;
    p->width = CGImageGetWidth(image), p->height = CGImageGetHeight(image), p->row = CGImageGetBytesPerRow(image);
    p->bytes = CFBridgingRelease(CGDataProviderCopyData(CGImageGetDataProvider(image)));
    return p->bytes.length >= p->row * (p->height - 1) + p->width * (NSUInteger)l.count;
}

/* From a file: components not multiplied by alpha. */
static BOOL
pixels_of_source(CGImageRef image, NSDictionary *options, Pixels *p)
{
    if (!image)
        return NO;
    Layout l;
    CGImageRef drawn = NULL;
    CGColorSpaceRef space = CGImageGetColorSpace(image);
    NSUInteger w = CGImageGetWidth(image), h = CGImageGetHeight(image);
    if (!layout_of(image, &l)) {
        /* (palettes, floats, CMYK) */
        CGColorSpaceRef rgb = space && CGColorSpaceGetModel(space) == kCGColorSpaceModelRGB ? CGColorSpaceRetain(space) : CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef cg = CGBitmapContextCreate(NULL, w, h, 8, w * 4, rgb, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
        CGColorSpaceRelease(rgb);
        if (!cg)
            return NO;
        CGContextSetBlendMode(cg, kCGBlendModeCopy);
        CGContextDrawImage(cg, CGRectMake(0, 0, w, h), image);
        drawn = CGBitmapContextCreateImage(cg);
        CGContextRelease(cg);
        if (!drawn || !layout_of(drawn, &l)) {
            CGImageRelease(drawn);
            return NO;
        }
        image = drawn, space = CGImageGetColorSpace(image);
    }
    BOOL deep = CGImageGetBitsPerComponent(image) == 16, alpha = l.at[3] >= 0;
    BOOL swapped = deep && (CGImageGetBitmapInfo(image) & kCGBitmapByteOrderMask) != kCGBitmapByteOrder16Little;
    size_t from_row = CGImageGetBytesPerRow(image), size = deep ? 2 : 1;
    int channels = l.gray ? (alpha ? 2 : 1) : 4;
    NSData *from = CFBridgingRelease(CGDataProviderCopyData(CGImageGetDataProvider(image)));
    if (from.length < from_row * (h - 1) + w * (size_t)l.count * size) {
        CGImageRelease(drawn);
        return NO;
    }
    NSString *name = space ? CFBridgingRelease(CGColorSpaceCopyName(space)) : nil;
    NSNumber *asked = options[MTKTextureLoaderOptionSRGB];
    BOOL srgb = asked ? asked.boolValue : !name || [name isEqual:(__bridge NSString *)kCGColorSpaceSRGB];
    CGImageRelease(drawn);
    p->width = w, p->height = h, p->row = w * (size_t)channels * size;
    BOOL gray_srgb = asked.boolValue;            /* (only when told to) */
    p->format = l.gray ? (deep ? (alpha ? MTLPixelFormatRG16Unorm : MTLPixelFormatR16Unorm)
                          : alpha ? (gray_srgb ? MTLPixelFormatRG8Unorm_sRGB : MTLPixelFormatRG8Unorm) : (gray_srgb ? MTLPixelFormatR8Unorm_sRGB : MTLPixelFormatR8Unorm))
              : deep ? MTLPixelFormatRGBA16Unorm : srgb ? MTLPixelFormatBGRA8Unorm_sRGB : MTLPixelFormatBGRA8Unorm;
    NSMutableData *to = [NSMutableData dataWithLength:p->row * h];
    const uint8_t *source = from.bytes;
    uint8_t *out = to.mutableBytes;
    unsigned most = deep ? 65535 : 255;
    for (NSUInteger y = 0; y < h; y++)
        for (NSUInteger x = 0; x < w; x++) {
            const uint8_t *in = source + y * from_row + x * (size_t)l.count * size;
            uint8_t *o = out + y * p->row + x * (size_t)channels * size;
            unsigned v[4];
            for (int c = 0; c < 4; c++) {
                if (l.at[c] < 0) {
                    v[c] = most;
                    continue;
                }
                if (deep) {
                    uint16_t s;
                    memcpy(&s, in + l.at[c] * 2, 2);
                    v[c] = swapped ? OSSwapInt16(s) : s;
                } else
                    v[c] = in[l.at[c]];
            }
            if (l.premultiplied && v[3])
                for (int c = 0; c < 3; c++)
                    v[c] = MIN((v[c] * most + v[3] / 2) / v[3], most);
            for (int c = 0; c < channels; c++) {
                unsigned value = l.gray ? v[c ? 3 : 0] : v[!deep && c < 3 ? 2 - c : c];
                if (deep) {
                    uint16_t s = (uint16_t)value;
                    memcpy(o + c * 2, &s, 2);
                } else
                    o[c] = (uint8_t)value;
            }
        }
    p->bytes = to;
    return YES;
}

@implementation MTKTextureLoader {
    id<MTLDevice> _device;
}

- (instancetype)initWithDevice:(id<MTLDevice>)device
{
    if ((self = [super init]))
        _device = device;
    return self;
}
- (id<MTLDevice>)device { return _device; }

- (id<MTLTexture>)textureWithPixels:(const Pixels *)p options:(NSDictionary *)options error:(NSError **)error
{
    BOOL generates = [options[MTKTextureLoaderOptionGenerateMipmaps] boolValue];
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:p->format width:p->width height:p->height
                                                                             mipmapped:generates || [options[MTKTextureLoaderOptionAllocateMipmaps] boolValue]];
    NSNumber *usage = options[MTKTextureLoaderOptionTextureUsage], *storage = options[MTKTextureLoaderOptionTextureStorageMode];
    NSNumber *cache = options[MTKTextureLoaderOptionTextureCPUCacheMode];
    d.usage = usage ? usage.unsignedIntegerValue : MTLTextureUsageShaderRead;
    d.storageMode = storage ? storage.unsignedIntegerValue : MTLStorageModeManaged;
    d.cpuCacheMode = cache.unsignedIntegerValue;
    id<MTLTexture> texture = [_device newTextureWithDescriptor:d];
    if (!texture)
        return fail(error, @"Could not create the texture");
    NSString *origin = options[MTKTextureLoaderOptionOrigin];
    BOOL flips = [origin isEqual:MTKTextureLoaderOriginBottomLeft] || [origin isEqual:MTKTextureLoaderOriginFlippedVertically], hidden = d.storageMode == MTLStorageModePrivate;
    NSData *bytes = p->bytes;
    if (flips) {
        NSMutableData *turned = [NSMutableData dataWithLength:p->row * p->height];
        for (NSUInteger y = 0; y < p->height; y++) {
            NSUInteger at = (p->height - 1 - y) * p->row;
            memcpy((uint8_t *)turned.mutableBytes + y * p->row, (const uint8_t *)bytes.bytes + at, MIN(p->row, bytes.length - at));
        }
        bytes = turned;
    }
    if (!hidden)
        [texture replaceRegion:MTLRegionMake2D(0, 0, p->width, p->height) mipmapLevel:0 withBytes:bytes.bytes bytesPerRow:p->row];
    if (hidden || (generates && texture.mipmapLevelCount > 1)) {
        id<MTLCommandBuffer> buffer = [[_device newCommandQueue] commandBuffer];
        id<MTLBlitCommandEncoder> blit = [buffer blitCommandEncoder];
        if (hidden) {
            NSMutableData *whole = [bytes mutableCopy];      /* (the last row may be short) */
            whole.length = p->row * p->height;
            id<MTLBuffer> from = [_device newBufferWithBytes:whole.bytes length:whole.length options:MTLResourceStorageModeShared];
            [blit copyFromBuffer:from sourceOffset:0 sourceBytesPerRow:p->row sourceBytesPerImage:p->row * p->height sourceSize:MTLSizeMake(p->width, p->height, 1)
                       toTexture:texture destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
        }
        if (generates && texture.mipmapLevelCount > 1)
            [blit generateMipmapsForTexture:texture];
        if (d.storageMode == MTLStorageModeManaged)
            [blit synchronizeResource:texture];
        [blit endEncoding];
        [buffer commit];
        [buffer waitUntilCompleted];
    }
    if (error)
        *error = nil;
    return texture;
}

- (id<MTLTexture>)newTextureWithCGImage:(CGImageRef)image options:(NSDictionary *)options error:(NSError **)error
{
    Pixels p;
    if (!_device || !pixels_of_image(image, &p))
        return fail(error, Undecodable);
    return [self textureWithPixels:&p options:options error:error];
}

- (id<MTLTexture>)newTextureWithData:(NSData *)data options:(NSDictionary *)options error:(NSError **)error
{
    if (_device && FinchMTKIsTextureFile(data)) {
        NSString *why = nil;
        id<MTLTexture> texture = FinchMTKTextureFromFile(data, _device, options, &why);
        if (!texture)
            return fail(error, why);
        if (error)
            *error = nil;
        return texture;
    }
    CGImageSourceRef source = _device && data.length ? CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL) : NULL;
    CGImageRef image = source ? CGImageSourceCreateImageAtIndex(source, 0, NULL) : NULL;
    Pixels p;
    BOOL ok = pixels_of_source(image, options, &p);
    CGImageRelease(image);
    if (source)
        CFRelease(source);
    return ok ? [self textureWithPixels:&p options:options error:error] : fail(error, Undecodable);
}

- (id<MTLTexture>)newTextureWithContentsOfURL:(NSURL *)URL options:(NSDictionary *)options error:(NSError **)error
{
    NSData *data = [NSData dataWithContentsOfURL:URL options:NSDataReadingMappedIfSafe error:NULL];
    if (!data)
        return fail(error, [NSString stringWithFormat:@"Could not find resource %@ at specified location.", URL.lastPathComponent]);
    return [self newTextureWithData:data options:options error:error];
}

- (id<MTLTexture>)newTextureWithMDLTexture:(MDLTexture *)texture options:(NSDictionary *)options error:(NSError **)error
{
    return fail(error, @"Textures from ModelIO aren't supported");
}

- (id<MTLTexture>)newTextureWithName:(NSString *)name scaleFactor:(CGFloat)scaleFactor bundle:(NSBundle *)bundle
                             options:(NSDictionary *)options error:(NSError **)error
{
    bundle = bundle ?: NSBundle.mainBundle;
    if (![bundle URLForResource:@"Assets" withExtension:@"car"])
        return fail(error, @"Could not get asset catalog from supplied bundle");
    NSImage *image = [bundle imageForResource:name];
    NSRect whole = {NSZeroPoint, image.size};
    CGFloat scale = scaleFactor > 0 ? scaleFactor : 1;
    CGImageRef found = [image CGImageForProposedRect:&whole context:nil
                                               hints:@{NSImageHintCTM : ({ NSAffineTransform *t = [NSAffineTransform transform]; [t scaleBy:scale]; t; })}];
    Pixels p;
    if (!_device || !pixels_of_source(found, options, &p))
        return fail(error, [NSString stringWithFormat:@"Could not find resource %@ in the asset catalog", name]);
    return [self textureWithPixels:&p options:options error:error];
}

- (id<MTLTexture>)newTextureWithName:(NSString *)name scaleFactor:(CGFloat)scaleFactor displayGamut:(NSDisplayGamut)displayGamut
                              bundle:(NSBundle *)bundle options:(NSDictionary *)options error:(NSError **)error
{
    return [self newTextureWithName:name scaleFactor:scaleFactor bundle:bundle options:options error:error];
}

/* Several: what fails is NSNull, and the error is the last one. */
- (NSArray *)texturesFor:(NSArray *)items error:(NSError **)error with:(id<MTLTexture> (^)(id item, NSError **error))load
{
    NSMutableArray *textures = [NSMutableArray arrayWithCapacity:items.count];
    NSError *last = nil;
    for (id item in items) {
        NSError *e = nil;
        id<MTLTexture> t = load(item, &e);
        [textures addObject:t ?: (id)[NSNull null]];
        last = t ? last : e;
    }
    if (error)
        *error = last;
    return textures;
}

- (NSArray *)newTexturesWithContentsOfURLs:(NSArray<NSURL *> *)URLs options:(NSDictionary *)options error:(NSError **)error
{
    return [self texturesFor:URLs error:error with:^(id url, NSError **e) { return [self newTextureWithContentsOfURL:url options:options error:e]; }];
}

/* The same, on another thread. */
static void
later(MTKTextureLoaderCallback callback, id<MTLTexture> (^load)(NSError **error))
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        id<MTLTexture> texture = load(&error);
        callback(texture, error);
    });
}

- (void)newTextureWithContentsOfURL:(NSURL *)URL options:(NSDictionary *)options completionHandler:(MTKTextureLoaderCallback)completionHandler
{
    later(completionHandler, ^(NSError **e) { return [self newTextureWithContentsOfURL:URL options:options error:e]; });
}

- (void)newTextureWithData:(NSData *)data options:(NSDictionary *)options completionHandler:(MTKTextureLoaderCallback)completionHandler
{
    later(completionHandler, ^(NSError **e) { return [self newTextureWithData:data options:options error:e]; });
}

- (void)newTextureWithCGImage:(CGImageRef)cgImage options:(NSDictionary *)options completionHandler:(MTKTextureLoaderCallback)completionHandler
{
    id image = (__bridge id)cgImage;
    later(completionHandler, ^(NSError **e) { return [self newTextureWithCGImage:(__bridge CGImageRef)image options:options error:e]; });
}

- (void)newTextureWithMDLTexture:(MDLTexture *)texture options:(NSDictionary *)options completionHandler:(MTKTextureLoaderCallback)completionHandler
{
    later(completionHandler, ^(NSError **e) { return [self newTextureWithMDLTexture:texture options:options error:e]; });
}

- (void)newTextureWithName:(NSString *)name scaleFactor:(CGFloat)scaleFactor bundle:(NSBundle *)bundle options:(NSDictionary *)options
         completionHandler:(MTKTextureLoaderCallback)completionHandler
{
    later(completionHandler, ^(NSError **e) { return [self newTextureWithName:name scaleFactor:scaleFactor bundle:bundle options:options error:e]; });
}

- (void)newTextureWithName:(NSString *)name scaleFactor:(CGFloat)scaleFactor displayGamut:(NSDisplayGamut)displayGamut
                    bundle:(NSBundle *)bundle options:(NSDictionary *)options completionHandler:(MTKTextureLoaderCallback)completionHandler
{
    [self newTextureWithName:name scaleFactor:scaleFactor bundle:bundle options:options completionHandler:completionHandler];
}

- (void)newTexturesWithContentsOfURLs:(NSArray<NSURL *> *)URLs options:(NSDictionary *)options
                    completionHandler:(MTKTextureLoaderArrayCallback)completionHandler
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        NSArray *textures = [self newTexturesWithContentsOfURLs:URLs options:options error:&error];
        completionHandler(textures, error);
    });
}

- (void)newTexturesWithNames:(NSArray<NSString *> *)names scaleFactor:(CGFloat)scaleFactor bundle:(NSBundle *)bundle
                     options:(NSDictionary *)options completionHandler:(MTKTextureLoaderArrayCallback)completionHandler
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        NSArray *textures = [self texturesFor:names error:&error with:^(id name, NSError **e) {
            return [self newTextureWithName:name scaleFactor:scaleFactor bundle:bundle options:options error:e];
        }];
        completionHandler(textures, error);
    });
}

- (void)newTexturesWithNames:(NSArray<NSString *> *)names scaleFactor:(CGFloat)scaleFactor displayGamut:(NSDisplayGamut)displayGamut
                      bundle:(NSBundle *)bundle options:(NSDictionary *)options completionHandler:(MTKTextureLoaderArrayCallback)completionHandler
{
    [self newTexturesWithNames:names scaleFactor:scaleFactor bundle:bundle options:options completionHandler:completionHandler];
}

@end
