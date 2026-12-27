// SPDX-License-Identifier: MIT OR Apache-2.0
// Feature values made from image files and CGImages.
#import "CoreMLInternal.h"
#import <ImageIO/ImageIO.h>

MLFeatureValueImageOption const MLFeatureValueImageOptionCropRect = @"MLFeatureValueImageOptionCropRect";
MLFeatureValueImageOption const MLFeatureValueImageOptionCropAndScale = @"MLFeatureValueImageOptionCropAndScale";

// The values of VNImageCropAndScaleOption
enum { CenterCrop = 0, ScaleFit = 1, ScaleFill = 2, Rotated = 0x100 };

// Where a wide x high image goes so that its orientation is undone, within (0, 0, width, height)
static CGAffineTransform upright(CGImagePropertyOrientation o, CGFloat w, CGFloat h) {
    // w, h: of the result
    switch (o) {
    case kCGImagePropertyOrientationUpMirrored: return CGAffineTransformMake(-1, 0, 0, 1, w, 0);
    case kCGImagePropertyOrientationDown: return CGAffineTransformMake(-1, 0, 0, -1, w, h);
    case kCGImagePropertyOrientationDownMirrored: return CGAffineTransformMake(1, 0, 0, -1, 0, h);
    case kCGImagePropertyOrientationLeftMirrored: return CGAffineTransformMake(0, -1, -1, 0, w, h);
    case kCGImagePropertyOrientationRight: return CGAffineTransformMake(0, -1, 1, 0, 0, h);
    case kCGImagePropertyOrientationRightMirrored: return CGAffineTransformMake(0, 1, 1, 0, 0, 0);
    case kCGImagePropertyOrientationLeft: return CGAffineTransformMake(0, 1, -1, 0, w, 0);
    default: return CGAffineTransformIdentity;
    }
}

// Of source (w x h, n bytes a pixel), the part from (x, y), dw/sx x dh/sy large, over the dw x dh
// pixels at to: each result pixel's centre between the four pixels around it, as Apple's does
// (reducing doesn't average more of them)
static void scale(const uint8_t *source, size_t sourceRow, size_t w, size_t h, size_t n, double x, double y, double sx, double sy,
                  uint8_t *to, size_t toRow, size_t dw, size_t dh) {
    for (size_t j = 0; j < dh; j++) {
        double v = MIN(MAX(y + ((double)j + .5) / sy - .5, 0), (double)(h - 1));
        size_t v0 = (size_t)v, v1 = MIN(v0 + 1, h - 1);
        const uint8_t *a = source + v0 * sourceRow, *b = source + v1 * sourceRow;
        double fv = v - (double)v0;
        for (size_t i = 0; i < dw; i++) {
            double u = MIN(MAX(x + ((double)i + .5) / sx - .5, 0), (double)(w - 1));
            size_t u0 = (size_t)u, u1 = MIN(u0 + 1, w - 1);
            double fu = u - (double)u0;
            for (size_t c = 0; c < n; c++) {
                double top = a[u0 * n + c] * (1 - fu) + a[u1 * n + c] * fu, low = b[u0 * n + c] * (1 - fu) + b[u1 * n + c] * fu;
                to[j * toRow + i * n + c] = (uint8_t)(top * (1 - fv) + low * fv + .5);
            }
        }
    }
}

static CVPixelBufferRef draw(CGImageRef image, CGImagePropertyOrientation orientation, NSInteger wide, NSInteger high, OSType format, NSDictionary *options, NSError **error) {
    if (!image) return (void)FCMFail(error, MLModelErrorGeneric, @"There is no image."), NULL;
    if (wide <= 0 || high <= 0 || wide > 1 << 16 || high > 1 << 16) return (void)FCMFail(error, MLModelErrorGeneric, @"The size %ld x %ld isn't valid.", (long)wide, (long)high), NULL;
    BOOL gray = format == kCVPixelFormatType_OneComponent8;
    const size_t bits = 8, n = gray ? 1 : 4;
    CGBitmapInfo info = gray ? (CGBitmapInfo)kCGImageAlphaNone
                             : (CGBitmapInfo)kCGImageAlphaPremultipliedFirst | (format == kCVPixelFormatType_32ARGB ? 0 : kCGBitmapByteOrder32Little);
    if (!gray && format != kCVPixelFormatType_32BGRA && format != kCVPixelFormatType_32ARGB)
        return (void)FCMFail(error, MLModelErrorGeneric, @"The pixel format type %u isn't supported.", (unsigned)format), NULL;

    CGFloat w = CGImageGetWidth(image), h = CGImageGetHeight(image);
    BOOL turned = orientation >= kCGImagePropertyOrientationLeftMirrored;
    CGFloat uw = turned ? h : w, uh = turned ? w : h;
    // The part to show, normalized from the lower left as Vision's rectangles are
    CGRect crop = CGRectMake(0, 0, 1, 1);
    NSValue *rect = options[MLFeatureValueImageOptionCropRect];
    if ([rect isKindOfClass:NSValue.class] && !strcmp(rect.objCType, @encode(CGRect))) [rect getValue:&crop size:sizeof crop];
    CGRect part = CGRectMake(crop.origin.x * uw, crop.origin.y * uh, crop.size.width * uw, crop.size.height * uh);
    NSUInteger how = options[MLFeatureValueImageOptionCropAndScale] ? [options[MLFeatureValueImageOptionCropAndScale] unsignedIntegerValue] : ScaleFill;
    CVPixelBufferRef buffer = NULL;
    NSDictionary *attributes = @{(__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey: @{}, (__bridge NSString *)kCVPixelBufferCGBitmapContextCompatibilityKey: @YES};
    if (part.size.width <= 0 || part.size.height <= 0 || how > ScaleFill
        || CVPixelBufferCreate(NULL, (size_t)wide, (size_t)high, format, (__bridge CFDictionaryRef)attributes, &buffer))
        return (void)FCMFail(error, MLModelErrorGeneric, @"The image can't be cropped or scaled as asked for."), NULL;
    // The whole image, upright, in the format asked for; then the part of it, scaled
    CGColorSpaceRef space = CGColorSpaceCreateWithName(gray ? kCGColorSpaceGenericGrayGamma2_2 : kCGColorSpaceSRGB);
    size_t row = (size_t)uw * n;
    uint8_t *whole = calloc((size_t)uh, row);
    CGContextRef c = whole ? CGBitmapContextCreate(whole, (size_t)uw, (size_t)uh, bits, row, space, info) : NULL;
    CGColorSpaceRelease(space);
    if (!c) {
        free(whole);
        CVPixelBufferRelease(buffer);
        return (void)FCMFail(error, MLModelErrorGeneric, @"The image can't be drawn."), NULL;
    }
    CGContextSetInterpolationQuality(c, kCGInterpolationNone);
    CGContextConcatCTM(c, upright(orientation, uw, uh));
    CGContextDrawImage(c, CGRectMake(0, 0, w, h), image);
    CGContextRelease(c);

    double sx = (double)wide / part.size.width, sy = (double)high / part.size.height;
    double left = part.origin.x, top = uh - CGRectGetMaxY(part);
    size_t dw = (size_t)wide, dh = (size_t)high, dx = 0, dy = 0;
    if (how == CenterCrop) {
        sx = sy = MAX(sx, sy);
        left += (part.size.width - (double)wide / sx) / 2;
        top += (part.size.height - (double)high / sy) / 2;
    } else if (how == ScaleFit) {
        double s = MIN(sx, sy);
        dw = MIN(dw, MAX((size_t)(part.size.width * s + 1e-6), 1));
        dh = MIN(dh, MAX((size_t)(part.size.height * s + 1e-6), 1));
        dx = ((size_t)wide - dw) / 2;
        dy = ((size_t)high - dh) / 2;
        sx = (double)dw / part.size.width;
        sy = (double)dh / part.size.height;
    }
    CVPixelBufferLockBaseAddress(buffer, 0);
    uint8_t *base = CVPixelBufferGetBaseAddress(buffer);
    size_t baseRow = CVPixelBufferGetBytesPerRow(buffer);
    memset(base, 0, baseRow * (size_t)high);
    scale(whole, row, (size_t)uw, (size_t)uh, n, left, top, sx, sy, base + dy * baseRow + dx * n, baseRow, dw, dh);
    CVPixelBufferUnlockBaseAddress(buffer, 0);
    free(whole);
    return buffer;
}

@implementation MLFeatureValue (MLImageConversion)
+ (instancetype)featureValueWithCGImage:(CGImageRef)cgImage orientation:(CGImagePropertyOrientation)orientation pixelsWide:(NSInteger)pixelsWide pixelsHigh:(NSInteger)pixelsHigh
                        pixelFormatType:(OSType)pixelFormatType options:(NSDictionary<MLFeatureValueImageOption, id> *)options error:(NSError **)error {
    CVPixelBufferRef buffer = draw(cgImage, orientation, pixelsWide, pixelsHigh, pixelFormatType, options, error);
    if (!buffer) return nil;
    MLFeatureValue *v = [self featureValueWithPixelBuffer:buffer];
    CVPixelBufferRelease(buffer);
    return v;
}
+ (instancetype)featureValueWithCGImage:(CGImageRef)cgImage pixelsWide:(NSInteger)pixelsWide pixelsHigh:(NSInteger)pixelsHigh pixelFormatType:(OSType)pixelFormatType
                                options:(NSDictionary<MLFeatureValueImageOption, id> *)options error:(NSError **)error {
    return [self featureValueWithCGImage:cgImage orientation:kCGImagePropertyOrientationUp pixelsWide:pixelsWide pixelsHigh:pixelsHigh pixelFormatType:pixelFormatType
                                 options:options error:error];
}
+ (instancetype)featureValueWithCGImage:(CGImageRef)cgImage orientation:(CGImagePropertyOrientation)orientation constraint:(MLImageConstraint *)constraint
                                options:(NSDictionary<MLFeatureValueImageOption, id> *)options error:(NSError **)error {
    return [self featureValueWithCGImage:cgImage orientation:orientation pixelsWide:constraint.pixelsWide pixelsHigh:constraint.pixelsHigh
                         pixelFormatType:constraint.pixelFormatType options:options error:error];
}
+ (instancetype)featureValueWithCGImage:(CGImageRef)cgImage constraint:(MLImageConstraint *)constraint options:(NSDictionary<MLFeatureValueImageOption, id> *)options error:(NSError **)error {
    return [self featureValueWithCGImage:cgImage orientation:kCGImagePropertyOrientationUp constraint:constraint options:options error:error];
}
+ (instancetype)featureValueWithImageAtURL:(NSURL *)url orientation:(CGImagePropertyOrientation)orientation pixelsWide:(NSInteger)pixelsWide pixelsHigh:(NSInteger)pixelsHigh
                           pixelFormatType:(OSType)pixelFormatType options:(NSDictionary<MLFeatureValueImageOption, id> *)options error:(NSError **)error {
    CGImageSourceRef source = url ? CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL) : NULL;
    CGImageRef image = source ? CGImageSourceCreateImageAtIndex(source, 0, NULL) : NULL;
    if (source) CFRelease(source);
    if (!image) return FCMFail(error, MLModelErrorIO, @"Failed to form pixel buffer from %@", url);
    MLFeatureValue *v = [self featureValueWithCGImage:image orientation:orientation pixelsWide:pixelsWide pixelsHigh:pixelsHigh pixelFormatType:pixelFormatType
                                              options:options error:error];
    CGImageRelease(image);
    return v;
}
// Without an orientation: the file's own
static CGImagePropertyOrientation orientationOf(NSURL *url) {
    CGImageSourceRef source = url ? CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL) : NULL;
    NSDictionary *p = source ? CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL)) : nil;
    if (source) CFRelease(source);
    NSNumber *o = p[(__bridge NSString *)kCGImagePropertyOrientation];
    return o.intValue >= 1 && o.intValue <= 8 ? o.unsignedIntValue : kCGImagePropertyOrientationUp;
}
+ (instancetype)featureValueWithImageAtURL:(NSURL *)url pixelsWide:(NSInteger)pixelsWide pixelsHigh:(NSInteger)pixelsHigh pixelFormatType:(OSType)pixelFormatType
                                   options:(NSDictionary<MLFeatureValueImageOption, id> *)options error:(NSError **)error {
    return [self featureValueWithImageAtURL:url orientation:orientationOf(url) pixelsWide:pixelsWide pixelsHigh:pixelsHigh pixelFormatType:pixelFormatType options:options error:error];
}
+ (instancetype)featureValueWithImageAtURL:(NSURL *)url orientation:(CGImagePropertyOrientation)orientation constraint:(MLImageConstraint *)constraint
                                   options:(NSDictionary<MLFeatureValueImageOption, id> *)options error:(NSError **)error {
    return [self featureValueWithImageAtURL:url orientation:orientation pixelsWide:constraint.pixelsWide pixelsHigh:constraint.pixelsHigh
                            pixelFormatType:constraint.pixelFormatType options:options error:error];
}
+ (instancetype)featureValueWithImageAtURL:(NSURL *)url constraint:(MLImageConstraint *)constraint options:(NSDictionary<MLFeatureValueImageOption, id> *)options error:(NSError **)error {
    return [self featureValueWithImageAtURL:url orientation:orientationOf(url) constraint:constraint options:options error:error];
}
@end
