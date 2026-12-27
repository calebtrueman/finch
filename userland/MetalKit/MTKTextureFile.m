/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * KTX (version 1) and PVR (version 3) files: a header, then every level's slices and faces. Compressed blocks
 * go to the texture as they are. Written from the formats' public specifications (Khronos, Imagination).
 */
#import "MTKTextureFile.h"

typedef struct {
    MTLPixelFormat format;
    uint32_t width, height, depth, layers, faces, levels;
    BOOL array, up, sizes;                       /* its first row is the bottom one; each level's size comes before it */
    NSUInteger start, align;                     /* rows' alignment */
} File;

/* The blocks of a format: how wide and high, and their bytes. */
static BOOL
block_of(MTLPixelFormat f, uint32_t *w, uint32_t *h, uint32_t *bytes)
{
    static const uint8_t astc[15][2] = {{4, 4}, {5, 4}, {5, 5}, {6, 5}, {6, 6}, {0, 0}, {8, 5}, {8, 6}, {8, 8}, {10, 5}, {10, 6}, {10, 8}, {10, 10}, {12, 10}, {12, 12}};
    *w = *h = 1;
    if ((f >= 186 && f <= 200) || (f >= 204 && f <= 218)) {
        const uint8_t *size = astc[f >= 204 ? f - 204 : f - 186];
        *w = size[0], *h = size[1], *bytes = 16;
        return YES;
    }
    if (f >= 130 && f <= 183) {
        *w = *h = 4;
        *bytes = f == 130 || f == 131 || f == 140 || f == 141 || f == 170 || f == 172 || (f >= 180 && f <= 183) ? 8 : 16;
        return YES;
    }
    switch (f) {
    case MTLPixelFormatR8Unorm: *bytes = 1; break;
    case MTLPixelFormatRG8Unorm: case MTLPixelFormatR16Float: *bytes = 2; break;
    case MTLPixelFormatRG32Float: case MTLPixelFormatRGBA16Float: *bytes = 8; break;
    case MTLPixelFormatRGBA32Float: *bytes = 16; break;
    default: *bytes = 4; break;
    }
    return NO;
}

/* The one that's sRGB, or isn't; the same if there's none. */
static MTLPixelFormat
as_srgb(MTLPixelFormat f, BOOL srgb)
{
    if (f >= 204 && f <= 218)
        return srgb ? f - 18 : f;
    if (f >= 186 && f <= 200)
        return srgb ? f : f + 18;
    BOOL pair = f == 10 || f == 11 || f == 30 || f == 31 || f == 70 || f == 71 || (f >= 130 && f <= 135) || f == 152 || f == 153 || (f >= 178 && f <= 183);
    return pair ? (srgb ? f | 1 : f & ~1ul) : f;
}

static MTLPixelFormat
gl_format(uint32_t internal)
{
    if (internal >= 0x93b0 && internal <= 0x93bd)
        return 204 + (internal - 0x93b0) + (internal >= 0x93b5);
    if (internal >= 0x93d0 && internal <= 0x93dd)
        return 186 + (internal - 0x93d0) + (internal >= 0x93d5);
    static const struct { uint32_t gl; uint16_t metal; } formats[] = {
        {0x83f1, 130}, {0x83f2, 132}, {0x83f3, 134}, {0x8c4d, 131}, {0x8c4e, 133}, {0x8c4f, 135}, {0x8dbb, 140}, {0x8dbc, 141}, {0x8dbd, 142}, {0x8dbe, 143},
        {0x8e8c, 152}, {0x8e8d, 153}, {0x8e8e, 150}, {0x8e8f, 151}, {0x9270, 170}, {0x9271, 172}, {0x9272, 174}, {0x9273, 176}, {0x9274, 180}, {0x9275, 181},
        {0x9276, 182}, {0x9277, 183}, {0x9278, 178}, {0x9279, 179}, {0x8229, 10}, {0x822b, 30}, {0x8058, 70}, {0x8c43, 71}, {0x822d, 25}, {0x822f, 65},
        {0x881a, 115}, {0x822e, 55}, {0x8230, 105}, {0x8814, 125}, {0x8059, 90}, {0x8c3a, 92}, {0x8c3d, 93}};
    for (size_t i = 0; i < sizeof formats / sizeof *formats; i++)
        if (formats[i].gl == internal)
            return formats[i].metal;
    return MTLPixelFormatInvalid;
}
static MTLPixelFormat
pvr_format(uint64_t code, BOOL srgb)
{
    static const uint8_t formats[] = {[7] = 130, [9] = 132, [11] = 134, [12] = 140, [13] = 142, [14] = 151, [15] = 152, [22] = 180, [23] = 178, [24] = 182, [25] = 170, [26] = 174};
    MTLPixelFormat f = code >= 27 && code <= 40 ? 204 + (code - 27) + (code >= 32) : code < sizeof formats ? formats[code] : 0;
    return as_srgb(f, srgb && f);
}

static const uint8_t KTX[12] = {0xab, 'K', 'T', 'X', ' ', '1', '1', 0xbb, '\r', '\n', 0x1a, '\n'};
static const uint8_t PVR[4] = {'P', 'V', 'R', 3};

BOOL
FinchMTKIsTextureFile(NSData *data)
{
    return (data.length >= sizeof KTX && !memcmp(data.bytes, KTX, sizeof KTX)) || (data.length >= sizeof PVR && !memcmp(data.bytes, PVR, sizeof PVR));
}

static NSString *
read_header(NSData *data, File *f)
{
    const uint8_t *p = data.bytes;
    uint32_t h[13];
    if (!memcmp(p, PVR, sizeof PVR)) {
        if (data.length < 52)
            return @"Texture malformed.";
        memcpy(h, p, 52);
        *f = (File){.format = pvr_format(h[2] | (uint64_t)h[3] << 32, h[4] == 1), .height = h[6], .width = h[7], .depth = h[8], .layers = h[9], .faces = h[10], .levels = h[11],
                    .array = h[9] > 1, .start = 52 + (NSUInteger)h[12], .align = 1};
        return f->format ? nil : @"Could not determine format from PVR header";
    }
    if (data.length < 64)
        return @"Texture malformed.";
    memcpy(h, p + 12, 52);
    if (h[0] != 0x04030201)                      /* (written the other way round) */
        return @"Texture malformed.";
    *f = (File){.format = gl_format(h[4]), .width = h[6], .height = MAX(h[7], 1u), .depth = MAX(h[8], 1u), .layers = MAX(h[9], 1u), .faces = h[10], .levels = MAX(h[11], 1u),
                .array = h[9] > 1, .start = 64 + (NSUInteger)h[12], .align = 4, .sizes = YES};
    if (!f->format)
        return @"Could not determine format from KTX header";
    if (f->start > data.length)
        return @"Texture malformed.";
    static const char key[] = "KTXorientation";
    const uint8_t *orientation = memmem(p + 64, h[12], key, sizeof key);
    if (orientation) {
        const char *value = (const char *)orientation + sizeof key;
        size_t left = (size_t)((const char *)p + f->start - value);
        f->up = memmem(value, MIN(left, 8ul), "T=u", 3) != NULL;
    }
    return nil;
}

id<MTLTexture>
FinchMTKTextureFromFile(NSData *data, id<MTLDevice> device, NSDictionary *options, NSString **why)
{
    File f;
    if ((*why = read_header(data, &f)))
        return nil;
    uint32_t bw, bh, bytes;
    BOOL blocks = block_of(f.format, &bw, &bh, &bytes);
    *why = @"Texture malformed.";
    if (!f.width || !f.height || !f.depth || !f.layers || !f.levels || f.levels > 15 || (f.faces != 1 && f.faces != 6) || MAX(f.width, f.height) > 16384 || f.depth > 2048 ||
        f.layers > 2048)
        return nil;
    NSString *origin = options[MTKTextureLoaderOptionOrigin];
    BOOL flips = [origin isEqual:MTKTextureLoaderOriginFlippedVertically] || ([origin isEqual:MTKTextureLoaderOriginTopLeft] && f.up) ||
                 ([origin isEqual:MTKTextureLoaderOriginBottomLeft] && !f.up);
    if (flips && blocks) {
        *why = @"Vertical flip is not supported for block texture formats";
        return nil;
    }
    BOOL generates = [options[MTKTextureLoaderOptionGenerateMipmaps] boolValue];
    if (generates && blocks) {
        *why = @"MTKTextureLoaderOptionGenerateMipmaps is only supported for color renderable and filterable pixel formats";
        return nil;
    }
    NSNumber *srgb = options[MTKTextureLoaderOptionSRGB], *usage = options[MTKTextureLoaderOptionTextureUsage], *storage = options[MTKTextureLoaderOptionTextureStorageMode];
    MTLTextureDescriptor *d = [MTLTextureDescriptor new];
    d.pixelFormat = srgb ? as_srgb(f.format, srgb.boolValue) : f.format;
    d.textureType = f.faces == 6 ? (f.array ? MTLTextureTypeCubeArray : MTLTextureTypeCube) : f.depth > 1 ? MTLTextureType3D : f.array ? MTLTextureType2DArray : MTLTextureType2D;
    d.width = f.width, d.height = f.height, d.depth = f.depth, d.arrayLength = f.layers, d.mipmapLevelCount = f.levels;
    if (f.levels == 1 && (generates || [options[MTKTextureLoaderOptionAllocateMipmaps] boolValue]))
        for (uint32_t most = MAX(MAX(f.width, f.height), f.depth); most > 1; most >>= 1)
            d.mipmapLevelCount++;
    d.usage = usage ? usage.unsignedIntegerValue : MTLTextureUsageShaderRead;
    d.storageMode = storage ? storage.unsignedIntegerValue : MTLStorageModeManaged;
    d.cpuCacheMode = [options[MTKTextureLoaderOptionTextureCPUCacheMode] unsignedIntegerValue];

    /* Everything has to be there before anything is made. */
    NSUInteger at = f.start, places[15] = {0};
    for (uint32_t l = 0; l < f.levels; l++) {
        NSUInteger w = MAX(f.width >> l, 1u), h = MAX(f.height >> l, 1u), n = MAX(f.depth >> l, 1u);
        NSUInteger row = ((w + bw - 1) / bw * bytes + f.align - 1) / f.align * f.align, size = row * ((h + bh - 1) / bh) * n * f.layers * f.faces;
        at += f.sizes ? 4 : 0;
        if (at > data.length || size > data.length - at)
            return nil;
        places[l] = at, at += size;
    }
    id<MTLTexture> texture = [device newTextureWithDescriptor:d];
    if (!texture) {
        *why = @"Could not create the texture";
        return nil;
    }
    BOOL hidden = d.storageMode == MTLStorageModePrivate;
    id<MTLCommandBuffer> buffer = hidden || generates ? [[device newCommandQueue] commandBuffer] : nil;
    id<MTLBlitCommandEncoder> blit = [buffer blitCommandEncoder];
    for (uint32_t l = 0; l < f.levels; l++) {
        NSUInteger w = MAX(f.width >> l, 1u), h = MAX(f.height >> l, 1u), n = MAX(f.depth >> l, 1u), rows = (h + bh - 1) / bh;
        NSUInteger row = ((w + bw - 1) / bw * bytes + f.align - 1) / f.align * f.align, image = row * rows;
        for (NSUInteger slice = 0; slice < (NSUInteger)f.layers * f.faces; slice++) {
            const uint8_t *from = (const uint8_t *)data.bytes + places[l] + slice * image * n;
            NSMutableData *turned = flips ? [NSMutableData dataWithLength:image * n] : nil;
            for (NSUInteger y = 0; flips && y < rows * n; y++)
                memcpy((uint8_t *)turned.mutableBytes + y * row, from + (y / rows * rows + rows - 1 - y % rows) * row, row);
            from = turned ? turned.bytes : from;
            if (hidden)
                [blit copyFromBuffer:[device newBufferWithBytes:from length:image * n options:MTLResourceStorageModeShared] sourceOffset:0 sourceBytesPerRow:row
                    sourceBytesPerImage:image sourceSize:MTLSizeMake(w, h, n) toTexture:texture destinationSlice:slice destinationLevel:l
                    destinationOrigin:MTLOriginMake(0, 0, 0)];
            else
                [texture replaceRegion:MTLRegionMake3D(0, 0, 0, w, h, n) mipmapLevel:l slice:slice withBytes:from bytesPerRow:row bytesPerImage:image];
        }
    }
    if (generates && texture.mipmapLevelCount > 1) {
        [blit generateMipmapsForTexture:texture];
        if (d.storageMode == MTLStorageModeManaged)
            [blit synchronizeResource:texture];
    }
    [blit endEncoding], [buffer commit], [buffer waitUntilCompleted];
    *why = nil;
    return texture;
}
