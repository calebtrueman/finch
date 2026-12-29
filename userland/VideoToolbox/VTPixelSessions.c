/* SPDX-License-Identifier: MIT OR Apache-2.0 */
#include "VTInternal.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    OSType format;
    size_t width, height;
    size_t planeCount;
    uint8_t *planes[3];
    size_t strides[3];
    size_t widths[3], heights[3], bytesPerPixel[3];
    VTMatrix matrix;    /* Y'CbCr's */
    VTToRGB toRGB;
} VTPixelView;

typedef struct { uint8_t r, g, b, a; } VTRGBA;

static const VTMatrix kMatrix601 = {0.299, 0.114}, kMatrix709 = {0.2126, 0.0722};

VTMatrix
_VTMatrixNamed(CFTypeRef name, VTMatrix otherwise)
{
    if (!_VTIsCFString(name)) return otherwise;
    if (CFEqual(name, kCVImageBufferYCbCrMatrix_ITU_R_709_2)) return kMatrix709;
    if (CFEqual(name, kCVImageBufferYCbCrMatrix_ITU_R_601_4)) return kMatrix601;
    if (CFEqual(name, kCVImageBufferYCbCrMatrix_SMPTE_240M_1995)) return (VTMatrix){0.212, 0.087};
    if (CFEqual(name, kCVImageBufferYCbCrMatrix_ITU_R_2020)) return (VTMatrix){0.2627, 0.0593};
    return otherwise;
}

VTToRGB
_VTToRGBMake(VTMatrix m, Boolean fullRange)
{
    double green = 1 - m.red - m.blue, luma = fullRange ? 1 : 255.0 / 219, chroma = fullRange ? 1 : 255.0 / 224;
    double rv = 2 * (1 - m.red) * chroma, bu = 2 * (1 - m.blue) * chroma;
#define FIXED(value) (int32_t)lrint((value) * 65536)
    return (VTToRGB){fullRange ? 0 : 16, FIXED(luma), FIXED(rv), FIXED(bu * m.blue / green), FIXED(rv * m.red / green), FIXED(bu)};
#undef FIXED
}

static Boolean
is_rgb(const VTPixelView *view)
{
    return view->planeCount == 1;
}

static Boolean
is_full_range(const VTPixelView *view)
{
    return view->format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange;
}

static Boolean
pixel_view(CVPixelBufferRef buffer, VTPixelView *view)
{
    memset(view, 0, sizeof(*view));
    view->format = CVPixelBufferGetPixelFormatType(buffer);
    view->width = CVPixelBufferGetWidth(buffer);
    view->height = CVPixelBufferGetHeight(buffer);
    if (!view->width || !view->height)
        return false;
    if (view->format == kCVPixelFormatType_32BGRA || view->format == kCVPixelFormatType_32ARGB || view->format == kCVPixelFormatType_32RGBA) {
        view->planeCount = 1;
        view->widths[0] = view->width;
        view->heights[0] = view->height;
        view->bytesPerPixel[0] = 4;
        view->strides[0] = CVPixelBufferGetBytesPerRow(buffer);
        view->planes[0] = CVPixelBufferGetBaseAddress(buffer);
        return view->planes[0] != NULL;
    }
    if (view->format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
        view->format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange) {
        if (CVPixelBufferGetPlaneCount(buffer) < 2)
            return false;
        view->planeCount = 2;
        view->widths[0] = view->width; view->heights[0] = view->height; view->bytesPerPixel[0] = 1;
        view->widths[1] = (view->width + 1) / 2; view->heights[1] = (view->height + 1) / 2; view->bytesPerPixel[1] = 2;
        for (size_t i = 0; i < 2; i++) {
            view->strides[i] = CVPixelBufferGetBytesPerRowOfPlane(buffer, i);
            view->planes[i] = CVPixelBufferGetBaseAddressOfPlane(buffer, i);
        }
        return view->planes[0] && view->planes[1];
    }
    if (view->format == kCVPixelFormatType_420YpCbCr8Planar) {
        if (CVPixelBufferGetPlaneCount(buffer) < 3)
            return false;
        view->planeCount = 3;
        view->widths[0] = view->width; view->heights[0] = view->height;
        view->widths[1] = view->widths[2] = (view->width + 1) / 2;
        view->heights[1] = view->heights[2] = (view->height + 1) / 2;
        for (size_t i = 0; i < 3; i++) {
            view->bytesPerPixel[i] = 1;
            view->strides[i] = CVPixelBufferGetBytesPerRowOfPlane(buffer, i);
            view->planes[i] = CVPixelBufferGetBaseAddressOfPlane(buffer, i);
        }
        return view->planes[0] && view->planes[1] && view->planes[2];
    }
    return false;
}

static uint8_t
clamp_byte(int value)
{
    return (uint8_t)(value < 0 ? 0 : value > 255 ? 255 : value);
}

static VTRGBA
read_rgb(const VTPixelView *view, size_t x, size_t y)
{
    VTRGBA p = {0, 0, 0, 255};
    if (view->format == kCVPixelFormatType_32BGRA) {
        const uint8_t *s = view->planes[0] + y * view->strides[0] + 4 * x;
        p.b = s[0]; p.g = s[1]; p.r = s[2]; p.a = s[3];
        return p;
    }
    if (view->format == kCVPixelFormatType_32ARGB) {
        const uint8_t *s = view->planes[0] + y * view->strides[0] + 4 * x;
        p.a = s[0]; p.r = s[1]; p.g = s[2]; p.b = s[3];
        return p;
    }
    if (view->format == kCVPixelFormatType_32RGBA) {
        const uint8_t *s = view->planes[0] + y * view->strides[0] + 4 * x;
        p.r = s[0]; p.g = s[1]; p.b = s[2]; p.a = s[3];
        return p;
    }
    int yy = view->planes[0][y * view->strides[0] + x];
    int uu, vv;
    if (view->planeCount == 2) {
        const uint8_t *uv = view->planes[1] + (y / 2) * view->strides[1] + (x / 2) * 2;
        uu = uv[0]; vv = uv[1];
    } else {
        uu = view->planes[1][(y / 2) * view->strides[1] + x / 2];
        vv = view->planes[2][(y / 2) * view->strides[2] + x / 2];
    }
    _VTConvertToRGB(&view->toRGB, yy, uu, vv, &p.r, &p.g, &p.b);
    return p;
}

static VTRGBA
sample_rgb(const VTPixelView *view, double x, double y)
{
    if (x < 0) x = 0;
    if (y < 0) y = 0;
    if (x > (double)view->width - 1) x = (double)view->width - 1;
    if (y > (double)view->height - 1) y = (double)view->height - 1;
    size_t x0 = (size_t)x, y0 = (size_t)y;
    if (x == (double)x0 && y == (double)y0)
        return read_rgb(view, x0, y0);
    size_t x1 = x0 + 1 < view->width ? x0 + 1 : x0;
    size_t y1 = y0 + 1 < view->height ? y0 + 1 : y0;
    double fx = x - (double)x0, fy = y - (double)y0;
    VTRGBA a = read_rgb(view, x0, y0), b = read_rgb(view, x1, y0);
    VTRGBA c = read_rgb(view, x0, y1), d = read_rgb(view, x1, y1);
    VTRGBA out;
#define BLEND(field) out.field = clamp_byte((int)lrint((1 - fy) * ((1 - fx) * a.field + fx * b.field) + fy * ((1 - fx) * c.field + fx * d.field)))
    BLEND(r); BLEND(g); BLEND(b); BLEND(a);
#undef BLEND
    return out;
}

static void
write_rgb(const VTPixelView *view, size_t x, size_t y, VTRGBA p)
{
    uint8_t *d = view->planes[0] + y * view->strides[0] + 4 * x;
    if (view->format == kCVPixelFormatType_32BGRA) {
        d[0] = p.b; d[1] = p.g; d[2] = p.r; d[3] = p.a;
    } else if (view->format == kCVPixelFormatType_32ARGB) {
        d[0] = p.a; d[1] = p.r; d[2] = p.g; d[3] = p.b;
    } else {
        d[0] = p.r; d[1] = p.g; d[2] = p.b; d[3] = p.a;
    }
}

static void
rgb_to_yuv(const VTPixelView *view, VTRGBA p, int *y, int *u, int *v)
{
    VTMatrix m = view->matrix;
    Boolean fullRange = is_full_range(view);
    double luma = m.red * p.r + (1 - m.red - m.blue) * p.g + m.blue * p.b, scale = fullRange ? 1 : 224.0 / 255;
    *y = fullRange ? (int)lrint(luma) : 16 + (int)lrint(luma * 219 / 255);
    *u = 128 + (int)lrint((p.b - luma) / (2 * (1 - m.blue)) * scale);
    *v = 128 + (int)lrint((p.r - luma) / (2 * (1 - m.red)) * scale);
}

static void
copy_same_format(const VTPixelView *source, const VTPixelView *destination)
{
    for (size_t plane = 0; plane < source->planeCount; plane++) {
        size_t bytes = source->widths[plane] * source->bytesPerPixel[plane];
        if (destination->widths[plane] < source->widths[plane] || destination->heights[plane] < source->heights[plane])
            continue;
        for (size_t y = 0; y < source->heights[plane]; y++)
            memcpy(destination->planes[plane] + y * destination->strides[plane], source->planes[plane] + y * source->strides[plane], bytes);
    }
}

/* The same size and range of Y'CbCr, with the chroma in one plane or two. */
static void
copy_chroma_layout(const VTPixelView *source, const VTPixelView *destination)
{
    for (size_t y = 0; y < source->height; y++)
        memcpy(destination->planes[0] + y * destination->strides[0], source->planes[0] + y * source->strides[0], source->width);
    for (size_t y = 0; y < source->heights[1]; y++) {
        const uint8_t *u = source->planes[1] + y * source->strides[1];
        const uint8_t *v = source->planeCount == 2 ? u + 1 : source->planes[2] + y * source->strides[2];
        uint8_t *toU = destination->planes[1] + y * destination->strides[1];
        uint8_t *toV = destination->planeCount == 2 ? toU + 1 : destination->planes[2] + y * destination->strides[2];
        size_t from = source->planeCount == 2 ? 2 : 1, to = destination->planeCount == 2 ? 2 : 1;
        for (size_t x = 0; x < source->widths[1]; x++) {
            toU[x * to] = u[x * from];
            toV[x * to] = v[x * from];
        }
    }
}

/* The matrix the pixels go through: the source's own; without one 709, but 601 from Y'CbCr in a surface, as macOS does. */
static void
choose_matrix(CVPixelBufferRef buffer, VTPixelView *source, VTPixelView *destination)
{
    CFTypeRef name = CVBufferCopyAttachment(buffer, kCVImageBufferYCbCrMatrixKey, NULL);
    VTMatrix matrix = _VTMatrixNamed(name, is_rgb(source) || !CVPixelBufferGetIOSurface(buffer) ? kMatrix709 : kMatrix601);
    if (name) CFRelease(name);
    source->matrix = destination->matrix = matrix;
    source->toRGB = _VTToRGBMake(matrix, is_full_range(source));
}

static CFStringRef
scaling_mode(VTSessionBase *session)
{
    pthread_mutex_lock(&session->lock);
    CFTypeRef value = CFDictionaryGetValue(session->properties, kVTPixelTransferPropertyKey_ScalingMode);
    if (value) CFRetain(value);
    pthread_mutex_unlock(&session->lock);
    return value ? value : CFRetain(kVTScalingMode_Normal);
}

static void
copy_attachments(CVPixelBufferRef source, CVPixelBufferRef destination)
{
    CVBufferRemoveAllAttachments(destination);
    CVBufferPropagateAttachments(source, destination);
    if (CVPixelBufferIsPlanar(destination) && !CVPixelBufferIsPlanar(source)) {
        CFTypeRef name = CVBufferCopyAttachment(source, kCVImageBufferYCbCrMatrixKey, NULL);
        if (name) CFRelease(name);
        else CVBufferSetAttachment(destination, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2,
                                   kCVAttachmentMode_ShouldPropagate);
    }
}

/* Which part of the source goes to which part of the destination. */
static void
place(CFStringRef mode, double sourceWidth, double sourceHeight, double width, double height, CGRect *source, CGRect *destination)
{
    *source = CGRectMake(0, 0, sourceWidth, sourceHeight);
    *destination = CGRectMake(0, 0, width, height);
    double from = sourceWidth / sourceHeight, to = width / height;
    if (from == to) return;
    if (CFEqual(mode, kVTScalingMode_Trim) || CFEqual(mode, kVTScalingMode_CropSourceToCleanAperture)) {
        double w = from > to ? sourceHeight * to : sourceWidth, h = from > to ? sourceHeight : sourceWidth / to;
        *source = CGRectMake((sourceWidth - w) / 2, (sourceHeight - h) / 2, w, h);
    } else if (CFEqual(mode, kVTScalingMode_Letterbox)) {
        double w = from > to ? width : height * from, h = from > to ? width / from : height;
        *destination = CGRectMake((width - w) / 2, (height - h) / 2, w, h);
    }
}

static void
transfer_pixels(const VTPixelView *source, const VTPixelView *destination, CFStringRef mode, CFStringRef downsamplingMode)
{
    CGRect from, to;
    place(mode, (double)source->width, (double)source->height, (double)destination->width, (double)destination->height, &from, &to);
    double srcX = from.origin.x, srcY = from.origin.y, srcW = from.size.width, srcH = from.size.height;
    double dstX = to.origin.x, dstY = to.origin.y, dstW = to.size.width, dstH = to.size.height;
    if (CFEqual(mode, kVTScalingMode_Letterbox)) {
        uint8_t y = destination->format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ? 0 : 16;
        for (size_t plane = 0; plane < destination->planeCount; plane++) {
            uint8_t fill = plane == 0 ? y : 128;
            for (size_t row = 0; row < destination->heights[plane]; row++)
                memset(destination->planes[plane] + row * destination->strides[plane], fill,
                       destination->widths[plane] * destination->bytesPerPixel[plane]);
        }
    }
    for (size_t y = 0; y < destination->height; y++) {
        for (size_t x = 0; x < destination->width; x++) {
            if ((double)x < dstX || (double)x >= dstX + dstW || (double)y < dstY || (double)y >= dstY + dstH) {
                if (destination->planeCount == 1) {
                    VTRGBA black = {0, 0, 0, 255};
                    write_rgb(destination, x, y, black);
                }
                continue;
            }
            double sx = srcX + (((double)x + 0.5 - dstX) * srcW / dstW) - 0.5;
            double sy = srcY + (((double)y + 0.5 - dstY) * srcH / dstH) - 0.5;
            VTRGBA pixel = sample_rgb(source, sx, sy);
            if (destination->format == kCVPixelFormatType_32BGRA || destination->format == kCVPixelFormatType_32ARGB ||
                destination->format == kCVPixelFormatType_32RGBA) {
                write_rgb(destination, x, y, pixel);
            } else {
                int yy, uu, vv;
                rgb_to_yuv(destination, pixel, &yy, &uu, &vv);
                destination->planes[0][y * destination->strides[0] + x] = clamp_byte(yy);
            }
        }
    }
    if (destination->planeCount > 1) {
        for (size_t y = 0; y < destination->heights[1]; y++) {
            for (size_t x = 0; x < destination->widths[1]; x++) {
                int totalU = 0, totalV = 0, count = 0;
                size_t samples = CFEqual(downsamplingMode, kVTDownsamplingMode_Decimate) ? 1 : 4;
                for (size_t sample = 0; sample < samples; sample++) {
                    size_t dy = samples == 1 ? 0 : sample / 2;
                    size_t dx = samples == 1 ? 0 : sample % 2;
                    size_t px = x * 2 + dx, py = y * 2 + dy;
                    if (px >= destination->width || py >= destination->height) continue;
                    double sx = srcX + (((double)px + 0.5 - dstX) * srcW / dstW) - 0.5;
                    double sy = srcY + (((double)py + 0.5 - dstY) * srcH / dstH) - 0.5;
                    VTRGBA pixel = sample_rgb(source, sx, sy);
                    int yy, uu, vv;
                    rgb_to_yuv(destination, pixel, &yy, &uu, &vv);
                    totalU += uu; totalV += vv; count++;
                }
                int u = (totalU + count / 2) / count, v = (totalV + count / 2) / count;
                if (destination->planeCount == 2) {
                    uint8_t *uv = destination->planes[1] + y * destination->strides[1] + 2 * x;
                    uv[0] = clamp_byte(u); uv[1] = clamp_byte(v);
                } else {
                    destination->planes[1][y * destination->strides[1] + x] = clamp_byte(u);
                    destination->planes[2][y * destination->strides[2] + x] = clamp_byte(v);
                }
            }
        }
    }
}

/* Whether a transfer goes through ten-bit planes: from Y'CbCr, when either side is deeper than eight bits or the range changes. */
static Boolean
goes_through_planes(OSType from, OSType to)
{
    if (!_VTPlanesRead(from) || !_VTPlanesWrite(to)) return false;
    return _VTIsDeepFormat(from) || _VTIsDeepFormat(to) || (_VTPlanesRead(to) && _VTIsFullRangeFormat(from) != _VTIsFullRangeFormat(to)) ||
        to == kCVPixelFormatType_OneComponent8 || from == kCVPixelFormatType_420YpCbCr8PlanarFullRange || to == kCVPixelFormatType_420YpCbCr8PlanarFullRange;
}

static OSStatus
transfer_planes(CVPixelBufferRef source, CVPixelBufferRef destination, CFStringRef mode)
{
    VTPlanes planes, scaled;
    if (!_VTPlanesFromBuffer(source, &planes))
        return kVTAllocationFailedErr;
    size_t width = CVPixelBufferGetWidth(destination), height = CVPixelBufferGetHeight(destination);
    if (width != planes.width || height != planes.height) {
        CGRect from, to;
        place(mode, (double)planes.width, (double)planes.height, (double)width, (double)height, &from, &to);
        Boolean good = _VTPlanesAllocate(&scaled, width, height, planes.full);
        if (good) _VTPlanesScale(&planes, from, &scaled, to);
        _VTPlanesFree(&planes);
        if (!good) return kVTAllocationFailedErr;
        planes = scaled;
    }
    CFTypeRef name = CVBufferCopyAttachment(source, kCVImageBufferYCbCrMatrixKey, NULL);
    VTMatrix matrix = _VTMatrixNamed(name, CVPixelBufferGetIOSurface(source) ? kMatrix601 : kMatrix709);
    if (name) CFRelease(name);
    Boolean good = _VTPlanesToBuffer(&planes, matrix, destination);
    _VTPlanesFree(&planes);
    return good ? noErr : kVTPixelTransferNotSupportedErr;
}

/* R'G'B' of eight bits to a deeper format: by way of 4:2:0 in eight. */
static OSStatus
transfer_by_eight_bits(VTPixelTransferSessionRef session, CVPixelBufferRef source, CVPixelBufferRef destination)
{
    CVPixelBufferRef middle = NULL;
    OSType format = _VTIsFullRangeFormat(CVPixelBufferGetPixelFormatType(destination)) ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange :
                                                                                         kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
    if (CVPixelBufferCreate(NULL, CVPixelBufferGetWidth(destination), CVPixelBufferGetHeight(destination), format, NULL, &middle) != kCVReturnSuccess)
        return kVTAllocationFailedErr;
    OSStatus status = VTPixelTransferSessionTransferImage(session, source, middle);
    if (status == noErr)
        status = VTPixelTransferSessionTransferImage(session, middle, destination);
    CFRelease(middle);
    return status;
}

OSStatus
VTPixelTransferSessionCreate(CFAllocatorRef allocator, VTPixelTransferSessionRef *sessionOut)
{
    if (!sessionOut)
        return kVTParameterErr;
    *sessionOut = NULL;
    *sessionOut = (VTPixelTransferSessionRef)_VTCreateSession(allocator, VTKindPixelTransfer, 0, sizeof(struct OpaqueVTPixelTransferSession));
    return *sessionOut ? noErr : kVTAllocationFailedErr;
}

void
VTPixelTransferSessionInvalidate(VTPixelTransferSessionRef sessionRef)
{
    VTSessionBase *session = _VTGetSession(sessionRef);
    if (!session || session->kind != VTKindPixelTransfer) return;
    pthread_mutex_lock(&session->lock);
    session->invalidated = true;
    pthread_mutex_unlock(&session->lock);
}

OSStatus
VTPixelTransferSessionTransferImage(VTPixelTransferSessionRef sessionRef, CVPixelBufferRef sourceBuffer, CVPixelBufferRef destinationBuffer)
{
    VTSessionBase *session = _VTGetSession(sessionRef);
    if (!session || session->kind != VTKindPixelTransfer || !sourceBuffer || !destinationBuffer)
        return kVTParameterErr;
    pthread_mutex_lock(&session->lock);
    Boolean invalidated = session->invalidated;
    pthread_mutex_unlock(&session->lock);
    if (invalidated)
        return kVTInvalidSessionErr;
    if (sourceBuffer == destinationBuffer)
        return kVTParameterErr;
    OSType from = CVPixelBufferGetPixelFormatType(sourceBuffer), to = CVPixelBufferGetPixelFormatType(destinationBuffer);
    Boolean throughPlanes = goes_through_planes(from, to);
    if (!throughPlanes && (from == kCVPixelFormatType_32BGRA || from == kCVPixelFormatType_32ARGB || from == kCVPixelFormatType_32RGBA) &&
        _VTPlanesRead(to) && (_VTIsDeepFormat(to) || to == kCVPixelFormatType_420YpCbCr8PlanarFullRange))
        return transfer_by_eight_bits(sessionRef, sourceBuffer, destinationBuffer);
    if (CVPixelBufferLockBaseAddress(sourceBuffer, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess)
        return kVTPixelTransferNotSupportedErr;
    if (CVPixelBufferLockBaseAddress(destinationBuffer, 0) != kCVReturnSuccess) {
        CVPixelBufferUnlockBaseAddress(sourceBuffer, kCVPixelBufferLock_ReadOnly);
        return kVTPixelTransferNotSupportedErr;
    }
    if (throughPlanes) {
        CFStringRef mode = scaling_mode(session);
        OSStatus status = transfer_planes(sourceBuffer, destinationBuffer, mode);
        CFRelease(mode);
        CVPixelBufferUnlockBaseAddress(destinationBuffer, 0);
        CVPixelBufferUnlockBaseAddress(sourceBuffer, kCVPixelBufferLock_ReadOnly);
        if (status == noErr) copy_attachments(sourceBuffer, destinationBuffer);
        return status;
    }
    VTPixelView source, destination;
    if (!pixel_view(sourceBuffer, &source) || !pixel_view(destinationBuffer, &destination)) {
        CVPixelBufferUnlockBaseAddress(destinationBuffer, 0);
        CVPixelBufferUnlockBaseAddress(sourceBuffer, kCVPixelBufferLock_ReadOnly);
        return kVTPixelTransferNotSupportedErr;
    }
    CFStringRef mode = scaling_mode(session);
    pthread_mutex_lock(&session->lock);
    CFTypeRef downsampling = CFDictionaryGetValue(session->properties, kVTPixelTransferPropertyKey_DownsamplingMode);
    if (downsampling) CFRetain(downsampling);
    pthread_mutex_unlock(&session->lock);
    if (!downsampling) downsampling = CFRetain(kVTDownsamplingMode_Average);
    choose_matrix(sourceBuffer, &source, &destination);
    Boolean sameSize = source.width == destination.width && source.height == destination.height;
    if (source.format == destination.format && sameSize && CFEqual(mode, kVTScalingMode_Normal))
        copy_same_format(&source, &destination);
    else if (sameSize && !is_rgb(&source) && !is_rgb(&destination) && is_full_range(&source) == is_full_range(&destination))
        copy_chroma_layout(&source, &destination);
    else
        transfer_pixels(&source, &destination, mode, downsampling);
    CFRelease(mode);
    CFRelease(downsampling);
    CVPixelBufferUnlockBaseAddress(destinationBuffer, 0);
    CVPixelBufferUnlockBaseAddress(sourceBuffer, kCVPixelBufferLock_ReadOnly);
    copy_attachments(sourceBuffer, destinationBuffer);
    return noErr;
}

__attribute__((visibility("default")))
OSStatus
VTPixelTransferSessionSetProperty(VTPixelTransferSessionRef sessionRef, CFStringRef key, CFTypeRef value)
{
    return VTSessionSetProperty(sessionRef, key, value);
}

OSStatus
VTPixelRotationSessionCreate(CFAllocatorRef allocator, VTPixelRotationSessionRef *sessionOut)
{
    if (!sessionOut)
        return kVTParameterErr;
    *sessionOut = NULL;
    *sessionOut = (VTPixelRotationSessionRef)_VTCreateSession(allocator, VTKindPixelRotation, 0, sizeof(struct OpaqueVTPixelRotationSession));
    return *sessionOut ? noErr : kVTAllocationFailedErr;
}

void
VTPixelRotationSessionInvalidate(VTPixelRotationSessionRef sessionRef)
{
    VTSessionBase *session = _VTGetSession(sessionRef);
    if (!session || session->kind != VTKindPixelRotation) return;
    pthread_mutex_lock(&session->lock);
    session->invalidated = true;
    pthread_mutex_unlock(&session->lock);
}

static size_t
rotation_degrees(CFStringRef value)
{
    if (CFEqual(value, kVTRotation_CW90)) return 90;
    if (CFEqual(value, kVTRotation_180)) return 180;
    if (CFEqual(value, kVTRotation_CCW90)) return 270;
    return 0;
}

OSStatus
VTPixelRotationSessionRotateImage(VTPixelRotationSessionRef sessionRef, CVPixelBufferRef sourceBuffer, CVPixelBufferRef destinationBuffer)
{
    VTSessionBase *session = _VTGetSession(sessionRef);
    if (!session || session->kind != VTKindPixelRotation || !sourceBuffer || !destinationBuffer)
        return kVTParameterErr;
    pthread_mutex_lock(&session->lock);
    Boolean invalidated = session->invalidated;
    CFTypeRef rotation = CFDictionaryGetValue(session->properties, kVTPixelRotationPropertyKey_Rotation);
    if (rotation) CFRetain(rotation);
    CFTypeRef flipH = CFDictionaryGetValue(session->properties, kVTPixelRotationPropertyKey_FlipHorizontalOrientation);
    if (flipH) CFRetain(flipH);
    CFTypeRef flipV = CFDictionaryGetValue(session->properties, kVTPixelRotationPropertyKey_FlipVerticalOrientation);
    if (flipV) CFRetain(flipV);
    pthread_mutex_unlock(&session->lock);
    if (invalidated) {
        if (rotation) CFRelease(rotation); if (flipH) CFRelease(flipH); if (flipV) CFRelease(flipV);
        return kVTInvalidSessionErr;
    }
    if (!rotation) rotation = CFRetain(kVTRotation_0);
    size_t degrees = rotation_degrees(rotation);
    if (rotation) CFRelease(rotation);
    Boolean horizontal = flipH && CFEqual(flipH, kCFBooleanTrue);
    Boolean vertical = flipV && CFEqual(flipV, kCFBooleanTrue);
    if (flipH) CFRelease(flipH); if (flipV) CFRelease(flipV);
    if (sourceBuffer == destinationBuffer)
        return kVTParameterErr;
    if (CVPixelBufferLockBaseAddress(sourceBuffer, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess)
        return kVTPixelRotationNotSupportedErr;
    if (CVPixelBufferLockBaseAddress(destinationBuffer, 0) != kCVReturnSuccess) {
        CVPixelBufferUnlockBaseAddress(sourceBuffer, kCVPixelBufferLock_ReadOnly);
        return kVTPixelRotationNotSupportedErr;
    }
    VTPixelView source, destination;
    if (!pixel_view(sourceBuffer, &source) || !pixel_view(destinationBuffer, &destination) || source.format != destination.format) {
        CVPixelBufferUnlockBaseAddress(destinationBuffer, 0);
        CVPixelBufferUnlockBaseAddress(sourceBuffer, kCVPixelBufferLock_ReadOnly);
        return kVTPixelRotationNotSupportedErr;
    }
    size_t requiredWidth = (degrees == 90 || degrees == 270) ? source.height : source.width;
    size_t requiredHeight = (degrees == 90 || degrees == 270) ? source.width : source.height;
    if (destination.width != requiredWidth || destination.height != requiredHeight) {
        CVPixelBufferUnlockBaseAddress(destinationBuffer, 0);
        CVPixelBufferUnlockBaseAddress(sourceBuffer, kCVPixelBufferLock_ReadOnly);
        return kVTParameterErr;
    }
    for (size_t plane = 0; plane < source.planeCount; plane++) {
        size_t sourceWidth = source.widths[plane], sourceHeight = source.heights[plane];
        size_t destinationWidth = destination.widths[plane], destinationHeight = destination.heights[plane];
        size_t pixelSize = source.bytesPerPixel[plane];
        if (destinationWidth != ((degrees == 90 || degrees == 270) ? sourceHeight : sourceWidth) ||
            destinationHeight != ((degrees == 90 || degrees == 270) ? sourceWidth : sourceHeight)) {
            CVPixelBufferUnlockBaseAddress(destinationBuffer, 0);
            CVPixelBufferUnlockBaseAddress(sourceBuffer, kCVPixelBufferLock_ReadOnly);
            return kVTParameterErr;
        }
        for (size_t y = 0; y < sourceHeight; y++) for (size_t x = 0; x < sourceWidth; x++) {
            size_t dx, dy;
            if (degrees == 90) { dx = sourceHeight - 1 - y; dy = x; }
            else if (degrees == 180) { dx = sourceWidth - 1 - x; dy = sourceHeight - 1 - y; }
            else if (degrees == 270) { dx = y; dy = sourceWidth - 1 - x; }
            else { dx = x; dy = y; }
            if (horizontal) dx = destinationWidth - 1 - dx;
            if (vertical) dy = destinationHeight - 1 - dy;
            memcpy(destination.planes[plane] + dy * destination.strides[plane] + dx * pixelSize,
                   source.planes[plane] + y * source.strides[plane] + x * pixelSize, pixelSize);
        }
    }
    CVPixelBufferUnlockBaseAddress(destinationBuffer, 0);
    CVPixelBufferUnlockBaseAddress(sourceBuffer, kCVPixelBufferLock_ReadOnly);
    copy_attachments(sourceBuffer, destinationBuffer);
    return noErr;
}
