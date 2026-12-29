/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Y'CbCr 4:2:0 pictures in ten bits, whatever they came in: the way between pixel formats when either
 * side is deeper than eight bits, or the range changes. Luma and chroma keep their places, so nothing
 * goes through R'G'B' unless that is what is wanted.
 */
#include "VTInternal.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

enum { FloatRGBA = kCVPixelFormatType_64RGBAHalf, Packed10RGB = kCVPixelFormatType_ARGB2101010LEPacked };

typedef enum { LayoutNone, LayoutBiplanar8, LayoutPlanar8, LayoutBiplanar10, LayoutPacked10, LayoutGray8, LayoutGray10, LayoutRGB } Layout;

static Layout
layout_of(OSType format, Boolean *full)
{
    *full = false;
    switch (format) {
    case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange: *full = true; return LayoutBiplanar8;
    case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange: return LayoutBiplanar8;
    case kCVPixelFormatType_420YpCbCr8PlanarFullRange: *full = true; return LayoutPlanar8;
    case kCVPixelFormatType_420YpCbCr8Planar: return LayoutPlanar8;
    case kCVPixelFormatType_420YpCbCr10BiPlanarFullRange: *full = true; return LayoutBiplanar10;
    case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange: return LayoutBiplanar10;
    case VTPixelFormatPacked10Full: *full = true; return LayoutPacked10;
    case VTPixelFormatPacked10Video: return LayoutPacked10;
    case kCVPixelFormatType_OneComponent8: return LayoutGray8;
    case kCVPixelFormatType_OneComponent10: return LayoutGray10;
    case kCVPixelFormatType_32BGRA: case kCVPixelFormatType_32ARGB: case kCVPixelFormatType_32RGBA:
    case FloatRGBA: case Packed10RGB: *full = true; return LayoutRGB;
    default: return LayoutNone;
    }
}

Boolean
_VTPlanesRead(OSType format)
{
    Boolean full;
    Layout layout = layout_of(format, &full);
    return layout != LayoutNone && layout != LayoutRGB && layout != LayoutGray8 && layout != LayoutGray10;
}

Boolean
_VTPlanesWrite(OSType format)
{
    Boolean full;
    return layout_of(format, &full) != LayoutNone;
}

Boolean
_VTIsDeepFormat(OSType format)
{
    Boolean full;
    Layout layout = layout_of(format, &full);
    return layout == LayoutBiplanar10 || layout == LayoutPacked10 || layout == LayoutGray10 || format == FloatRGBA || format == Packed10RGB;
}

Boolean
_VTIsFullRangeFormat(OSType format)
{
    Boolean full;
    return layout_of(format, &full) != LayoutNone && full;
}

Boolean
_VTPlanesAllocate(VTPlanes *p, size_t width, size_t height, Boolean full)
{
    *p = (VTPlanes){.width = width, .height = height, .chromaWidth = (width + 1) / 2, .chromaHeight = (height + 1) / 2, .full = full};
    size_t luma = width * height, chroma = p->chromaWidth * p->chromaHeight;
    if (!luma || !(p->y = malloc((luma + 2 * chroma) * sizeof(uint16_t))))
        return false;
    p->u = p->y + luma;
    p->v = p->u + chroma;
    return true;
}

void
_VTPlanesFree(VTPlanes *p)
{
    free(p->y);
    p->y = p->u = p->v = NULL;
}

/* Eight bits as ten: four times as much in the video range, up to white in the full one. */
static inline uint16_t
ten_bits(unsigned v, Boolean full)
{
    return (uint16_t)(full ? (v * 1023 + 127) / 255 : v << 2);
}

Boolean
_VTPlanesFromBuffer(CVPixelBufferRef buffer, VTPlanes *p)
{
    Boolean full;
    Layout layout = layout_of(CVPixelBufferGetPixelFormatType(buffer), &full);
    if (layout == LayoutNone || layout >= LayoutGray8 ||
        !_VTPlanesAllocate(p, CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer), full))
        return false;
    const uint8_t *base[3] = {NULL};
    size_t stride[3] = {0}, planes = layout == LayoutPlanar8 ? 3 : 2;
    for (size_t i = 0; i < planes; i++) {
        base[i] = CVPixelBufferGetBaseAddressOfPlane(buffer, i);
        stride[i] = CVPixelBufferGetBytesPerRowOfPlane(buffer, i);
        if (!base[i]) {
            _VTPlanesFree(p);
            return false;
        }
    }
    for (size_t row = 0; row < p->height; row++) {
        const uint8_t *from = base[0] + row * stride[0];
        uint16_t *to = p->y + row * p->width;
        if (layout == LayoutBiplanar10)
            for (size_t x = 0; x < p->width; x++) to[x] = ((const uint16_t *)from)[x] >> 6;
        else if (layout == LayoutPacked10)
            for (size_t x = 0; x < p->width; x++) to[x] = ((const uint32_t *)from)[x / 3] >> (x % 3 * 10) & 1023;
        else
            for (size_t x = 0; x < p->width; x++) to[x] = ten_bits(from[x], full);
    }
    for (size_t row = 0; row < p->chromaHeight; row++) {
        const uint8_t *from = base[1] + row * stride[1];
        uint16_t *u = p->u + row * p->chromaWidth, *v = p->v + row * p->chromaWidth;
        for (size_t x = 0; x < p->chromaWidth; x++)
            switch (layout) {
            case LayoutBiplanar10:
                u[x] = ((const uint16_t *)from)[2 * x] >> 6;
                v[x] = ((const uint16_t *)from)[2 * x + 1] >> 6;
                break;
            case LayoutPacked10:
                u[x] = ((const uint32_t *)from)[2 * x / 3] >> (2 * x % 3 * 10) & 1023;
                v[x] = ((const uint32_t *)from)[(2 * x + 1) / 3] >> ((2 * x + 1) % 3 * 10) & 1023;
                break;
            case LayoutPlanar8:
                u[x] = ten_bits(from[x], full);
                v[x] = ten_bits((base[2] + row * stride[2])[x], full);
                break;
            default:
                u[x] = ten_bits(from[2 * x], full);
                v[x] = ten_bits(from[2 * x + 1], full);
            }
    }
    return true;
}

static uint16_t
between(const uint16_t *plane, size_t width, size_t height, double x, double y)
{
    x = x < 0 ? 0 : x > (double)width - 1 ? (double)width - 1 : x;
    y = y < 0 ? 0 : y > (double)height - 1 ? (double)height - 1 : y;
    size_t x0 = (size_t)x, y0 = (size_t)y, x1 = x0 + 1 < width ? x0 + 1 : x0, y1 = y0 + 1 < height ? y0 + 1 : y0;
    double fx = x - (double)x0, fy = y - (double)y0;
    return (uint16_t)lrint((1 - fy) * ((1 - fx) * plane[y0 * width + x0] + fx * plane[y0 * width + x1]) +
                           fy * ((1 - fx) * plane[y1 * width + x0] + fx * plane[y1 * width + x1]));
}

static void
scale_plane(const uint16_t *from, size_t fromWidth, size_t fromHeight, CGRect source, uint16_t *to, size_t width, size_t height,
            CGRect destination, uint16_t outside)
{
    for (size_t y = 0; y < height; y++)
        for (size_t x = 0; x < width; x++) {
            double px = (double)x + 0.5 - destination.origin.x, py = (double)y + 0.5 - destination.origin.y;
            Boolean inside = px >= 0 && py >= 0 && px < destination.size.width && py < destination.size.height;
            to[y * width + x] = !inside ? outside :
                between(from, fromWidth, fromHeight, source.origin.x + px * source.size.width / destination.size.width - 0.5,
                        source.origin.y + py * source.size.height / destination.size.height - 0.5);
        }
}

/* One part of a picture scaled to a part of another; what is around that is black. */
void
_VTPlanesScale(const VTPlanes *from, CGRect source, VTPlanes *to, CGRect destination)
{
    CGAffineTransform half = CGAffineTransformMakeScale(0.5, 0.5);
    scale_plane(from->y, from->width, from->height, source, to->y, to->width, to->height, destination, from->full ? 0 : 64);
    scale_plane(from->u, from->chromaWidth, from->chromaHeight, CGRectApplyAffineTransform(source, half), to->u, to->chromaWidth,
                to->chromaHeight, CGRectApplyAffineTransform(destination, half), 512);
    scale_plane(from->v, from->chromaWidth, from->chromaHeight, CGRectApplyAffineTransform(source, half), to->v, to->chromaWidth,
                to->chromaHeight, CGRectApplyAffineTransform(destination, half), 512);
}

/* A table from ten bits in one range to a depth in another. */
static void
make_table(uint16_t table[1024], Boolean chroma, Boolean fromFull, Boolean toFull, unsigned bits)
{
    int top = (1 << bits) - 1, step = 1 << (bits - 8);
    for (int v = 0; v < 1024; v++) {
        int out;
        if (fromFull == toFull)
            out = bits == 10 ? v : fromFull ? (v * top + 511) / 1023 : (v + 2) >> 2;
        else if (chroma) {
            double size = toFull ? (double)top / 896 : 224.0 * step / 1023;
            out = 128 * step + (int)lrint((v - 512) * size);
        } else
            out = toFull ? (int)lrint((v - 64) * (double)top / 876) : 16 * step + (int)lrint(v * 219.0 * step / 1023);
        table[v] = (uint16_t)(out < 0 ? 0 : out > top ? top : out);
    }
}

static void
write_rgb_row(const VTPlanes *p, VTMatrix m, OSType format, size_t row, uint8_t *to)
{
    const uint16_t *luma = p->y + row * p->width, *cb = p->u + row / 2 * p->chromaWidth, *cr = p->v + row / 2 * p->chromaWidth;
    float black = p->full ? 0 : 64, lumaSize = p->full ? 1.0f / 1023 : 1.0f / 876, chromaSize = p->full ? 1.0f / 1023 : 1.0f / 896;
    float green = (float)(1 - m.red - m.blue), rv = (float)(2 * (1 - m.red)), bu = (float)(2 * (1 - m.blue));
    float gu = bu * (float)m.blue / green, gv = rv * (float)m.red / green;
    for (size_t x = 0; x < p->width; x++) {
        float y = (luma[x] - black) * lumaSize, u = ((float)cb[x / 2] - 512) * chromaSize, v = ((float)cr[x / 2] - 512) * chromaSize;
        float r = y + rv * v, g = y - gu * u - gv * v, b = y + bu * u;
        if (format == FloatRGBA) {
            _Float16 *half = (_Float16 *)to + 4 * x;
            half[0] = (_Float16)r; half[1] = (_Float16)g; half[2] = (_Float16)b; half[3] = 1;
            continue;
        }
        r = fminf(fmaxf(r, 0), 1); g = fminf(fmaxf(g, 0), 1); b = fminf(fmaxf(b, 0), 1);
        if (format == Packed10RGB) {
            ((uint32_t *)to)[x] = 3u << 30 | (uint32_t)(r * 1023 + 0.5f) << 20 | (uint32_t)(g * 1023 + 0.5f) << 10 | (uint32_t)(b * 1023 + 0.5f);
            continue;
        }
        uint8_t R = (uint8_t)(r * 255 + 0.5f), G = (uint8_t)(g * 255 + 0.5f), B = (uint8_t)(b * 255 + 0.5f), *pixel = to + 4 * x;
        if (format == kCVPixelFormatType_32BGRA) { pixel[0] = B; pixel[1] = G; pixel[2] = R; pixel[3] = 255; }
        else if (format == kCVPixelFormatType_32ARGB) { pixel[0] = 255; pixel[1] = R; pixel[2] = G; pixel[3] = B; }
        else { pixel[0] = R; pixel[1] = G; pixel[2] = B; pixel[3] = 255; }
    }
}

/* To a locked buffer of the same size. */
Boolean
_VTPlanesToBuffer(const VTPlanes *p, VTMatrix matrix, CVPixelBufferRef buffer)
{
    OSType format = CVPixelBufferGetPixelFormatType(buffer);
    Boolean full;
    Layout layout = layout_of(format, &full);
    if (layout == LayoutNone || CVPixelBufferGetWidth(buffer) != p->width || CVPixelBufferGetHeight(buffer) != p->height)
        return false;
    if (layout == LayoutRGB || layout == LayoutGray8 || layout == LayoutGray10) {
        uint8_t *base = CVPixelBufferGetBaseAddress(buffer);
        size_t stride = CVPixelBufferGetBytesPerRow(buffer);
        if (!base)
            return false;
        for (size_t row = 0; row < p->height; row++) {
            const uint16_t *luma = p->y + row * p->width;
            uint8_t *to = base + row * stride;
            if (layout == LayoutRGB)
                write_rgb_row(p, matrix, format, row, to);
            else if (layout == LayoutGray10)
                for (size_t x = 0; x < p->width; x++) ((uint16_t *)to)[x] = (uint16_t)(luma[x] << 6);
            else
                for (size_t x = 0; x < p->width; x++) to[x] = (uint8_t)(luma[x] >= 1021 ? 255 : (luma[x] + 2) >> 2);
        }
        return true;
    }
    Boolean deep = layout == LayoutBiplanar10 || layout == LayoutPacked10;
    uint16_t lumaTable[1024], chromaTable[1024];
    make_table(lumaTable, false, p->full, full, deep ? 10 : 8);
    make_table(chromaTable, true, p->full, full, deep ? 10 : 8);
    uint8_t *base[3] = {NULL};
    size_t stride[3] = {0}, planes = layout == LayoutPlanar8 ? 3 : 2;
    for (size_t i = 0; i < planes; i++) {
        base[i] = CVPixelBufferGetBaseAddressOfPlane(buffer, i);
        stride[i] = CVPixelBufferGetBytesPerRowOfPlane(buffer, i);
        if (!base[i])
            return false;
    }
    for (size_t row = 0; row < p->height; row++) {
        const uint16_t *from = p->y + row * p->width;
        uint8_t *to = base[0] + row * stride[0];
        if (layout == LayoutPacked10) {
            memset(to, 0, (p->width + 2) / 3 * 4);
            for (size_t x = 0; x < p->width; x++) ((uint32_t *)to)[x / 3] |= (uint32_t)lumaTable[from[x]] << (x % 3 * 10);
        } else if (deep)
            for (size_t x = 0; x < p->width; x++) ((uint16_t *)to)[x] = (uint16_t)(lumaTable[from[x]] << 6);
        else
            for (size_t x = 0; x < p->width; x++) to[x] = (uint8_t)lumaTable[from[x]];
    }
    for (size_t row = 0; row < p->chromaHeight; row++) {
        const uint16_t *u = p->u + row * p->chromaWidth, *v = p->v + row * p->chromaWidth;
        uint8_t *to = base[1] + row * stride[1];
        if (layout == LayoutPacked10)
            memset(to, 0, (2 * p->chromaWidth + 2) / 3 * 4);
        for (size_t x = 0; x < p->chromaWidth; x++) {
            uint16_t cb = chromaTable[u[x]], cr = chromaTable[v[x]];
            switch (layout) {
            case LayoutPacked10:
                ((uint32_t *)to)[2 * x / 3] |= (uint32_t)cb << (2 * x % 3 * 10);
                ((uint32_t *)to)[(2 * x + 1) / 3] |= (uint32_t)cr << ((2 * x + 1) % 3 * 10);
                break;
            case LayoutBiplanar10:
                ((uint16_t *)to)[2 * x] = (uint16_t)(cb << 6);
                ((uint16_t *)to)[2 * x + 1] = (uint16_t)(cr << 6);
                break;
            case LayoutPlanar8:
                to[x] = (uint8_t)cb;
                (base[2] + row * stride[2])[x] = (uint8_t)cr;
                break;
            default:
                to[2 * x] = (uint8_t)cb;
                to[2 * x + 1] = (uint8_t)cr;
            }
        }
    }
    return true;
}
