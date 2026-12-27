/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * VideoToolbox decoding HEVC. macOS's VideoToolbox encodes the pictures when
 * the test runs, and decodes them; the framework being tested must give the
 * same frames in the same order, exactly from 8-bit video and within two
 * levels where the range or depth is changed. Without the HEVC module there
 * must be no such decoder.
 *
 *   finch-videotoolbox-hevc-test [--without]
 */
#include "hevc-test.h"
#include <CoreMedia/CoreMedia.h>
#include <VideoToolbox/VideoToolbox.h>

typedef struct {
    const char *name;
    int w, h, frames, reorder;
    OSType from;
    int limit;
} Case;

static const Case cases[] = {
    {"in-order", 320, 192, 12, 0, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, 0},
    {"reordered", 640, 360, 16, 1, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, 0},
    {"full-range", 320, 192, 6, 0, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, 2},
    {"ten-bits", 320, 192, 8, 1, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, 2},
};
enum { kCases = sizeof cases / sizeof cases[0] };

typedef struct {
    uint32_t config, w, h;    /* then the hvcC record */
} Header;

static void
encoded(void *file, void *frame, OSStatus status, VTEncodeInfoFlags flags, CMSampleBufferRef sample)
{
    (void)frame, (void)flags;
    if (status || !sample)
        exit(1);
    if (!ftell(file)) {
        CMFormatDescriptionRef format = CMSampleBufferGetFormatDescription(sample);
        CFDictionaryRef atoms = CMFormatDescriptionGetExtension(format, kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms);
        CFDataRef config = CFDictionaryGetValue(atoms, CFSTR("hvcC"));
        CMVideoDimensions size = CMVideoFormatDescriptionGetDimensions(format);
        Header h = {(uint32_t)CFDataGetLength(config), (uint32_t)size.width, (uint32_t)size.height};
        fwrite(&h, sizeof h, 1, file);
        fwrite(CFDataGetBytePtr(config), 1, h.config, file);
    }
    CMBlockBufferRef block = CMSampleBufferGetDataBuffer(sample);
    uint32_t head[2] = {(uint32_t)CMBlockBufferGetDataLength(block), (uint32_t)CMSampleBufferGetPresentationTimeStamp(sample).value};
    void *p = malloc(head[0]);
    CMBlockBufferCopyDataBytes(block, 0, head[0], p);
    fwrite(head, sizeof head, 1, file);
    fwrite(p, 1, head[0], file);
    free(p);
}

static void
encode(const Case *c, FILE *f)
{
    VTCompressionSessionRef s;
    if (VTCompressionSessionCreate(NULL, c->w, c->h, kCMVideoCodecType_HEVC, NULL, NULL, NULL, encoded, f, &s))
        exit(1);
    bool ten = c->from == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange;
    VTSessionSetProperty(s, kVTCompressionPropertyKey_ProfileLevel, ten ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel);
    VTSessionSetProperty(s, kVTCompressionPropertyKey_AllowFrameReordering, c->reorder ? kCFBooleanTrue : kCFBooleanFalse);
    for (int i = 0; i < c->frames; i++) {
        CVPixelBufferRef b;
        if (CVPixelBufferCreate(NULL, (size_t)c->w, (size_t)c->h, c->from, NULL, &b))
            exit(1);
        CVPixelBufferLockBaseAddress(b, 0);
        for (size_t k = 0; k < 2; k++)
            for (size_t y = 0; y < CVPixelBufferGetHeightOfPlane(b, k); y++) {
                uint8_t *row = (uint8_t *)CVPixelBufferGetBaseAddressOfPlane(b, k) + y * CVPixelBufferGetBytesPerRowOfPlane(b, k);
                for (int x = 0; x < c->w; x++) {
                    int Y = (int)y, v = k ? 64 + (x / 2 + Y * 2 + i * 3 + (x & 1) * 40) % 128
                                          : 16 + (x * 3 + Y * 2 + i * 7 + ((x / 9 + Y / 7) & 1) * 50) % 220;
                    if (ten)
                        ((uint16_t *)row)[x] = (uint16_t)((v << 2 | (x & 3)) << 6);
                    else
                        row[x] = (uint8_t)v;
                }
            }
        CVPixelBufferUnlockBaseAddress(b, 0);
        if (VTCompressionSessionEncodeFrame(s, b, CMTimeMake(i, 30), kCMTimeInvalid, NULL, NULL, NULL))
            exit(1);
        CFRelease(b);
    }
    VTCompressionSessionCompleteFrames(s, kCMTimeInvalid);
}

typedef struct {
    int times[64], count, failed;
    CFMutableDataRef pixels;
} Decoded;

static void
decoded(void *context, void *frame, OSStatus status, VTDecodeInfoFlags flags, CVImageBufferRef b, CMTime time, CMTime duration)
{
    (void)frame, (void)flags, (void)duration;
    Decoded *d = context;
    if (status || !b || d->count == 64) {
        d->failed++;
        return;
    }
    d->times[d->count++] = (int)time.value;
    CVPixelBufferLockBaseAddress(b, kCVPixelBufferLock_ReadOnly);
    for (size_t k = 0; k < 2; k++)
        for (size_t y = 0; y < CVPixelBufferGetHeightOfPlane(b, k); y++)
            CFDataAppendBytes(d->pixels, (uint8_t *)CVPixelBufferGetBaseAddressOfPlane(b, k) + y * CVPixelBufferGetBytesPerRowOfPlane(b, k),
                              (CFIndex)(CVPixelBufferGetWidthOfPlane(b, k) * (k + 1)));
    CVPixelBufferUnlockBaseAddress(b, kCVPixelBufferLock_ReadOnly);
}

static CFDictionaryRef
one(CFStringRef key, CFTypeRef value)
{
    return CFDictionaryCreate(NULL, (const void **)&key, &value, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
}

/* Every sample at `path`, into 8-bit buffers of the video range. */
static OSStatus
decode(const char *path, Decoded *d)
{
    memset(d, 0, sizeof *d);
    d->pixels = CFDataCreateMutable(NULL, 0);
    FILE *f = fopen(path, "rb");
    Header h;
    if (!f || fread(&h, sizeof h, 1, f) != 1)
        return -1;
    UInt8 *p = malloc(h.config);
    fread(p, 1, h.config, f);
    CMVideoFormatDescriptionRef format;
    CMVideoFormatDescriptionCreate(NULL, kCMVideoCodecType_HEVC, (int32_t)h.w, (int32_t)h.h,
                                   one(kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms, one(CFSTR("hvcC"), CFDataCreate(NULL, p, h.config))),
                                   &format);
    int32_t wanted = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
    VTDecompressionOutputCallbackRecord callback = {decoded, d};
    VTDecompressionSessionRef s = NULL;
    OSStatus status = VTDecompressionSessionCreate(NULL, format, NULL, one(kCVPixelBufferPixelFormatTypeKey, CFNumberCreate(NULL, kCFNumberSInt32Type, &wanted)),
                                                   &callback, &s);
    uint32_t head[2];
    while (!status && fread(head, sizeof head, 1, f) == 1) {
        void *bytes = malloc(head[0]);
        fread(bytes, 1, head[0], f);
        CMBlockBufferRef block;
        CMBlockBufferCreateWithMemoryBlock(NULL, bytes, head[0], kCFAllocatorMalloc, NULL, 0, head[0], 0, &block);
        CMSampleTimingInfo time = {kCMTimeInvalid, CMTimeMake(head[1], 30), kCMTimeInvalid};
        size_t size = head[0];
        CMSampleBufferRef sample;
        CMSampleBufferCreate(NULL, block, true, NULL, NULL, format, 1, 1, &time, 1, &size, &sample);
        status = VTDecompressionSessionDecodeFrame(s, sample, 0, NULL, NULL);
    }
    if (!status)
        VTDecompressionSessionWaitForAsynchronousFrames(s);
    fclose(f);
    return status;
}

static void
check(const Case *c, const char *path, bool decodes)
{
    run_macos("make", c->name, path);
    char px[80];
    snprintf(px, sizeof px, "%s.px", path);
    static Decoded mine, theirs;
    OSStatus status = decode(path, &mine);
    FILE *f = fopen(px, "rb");
    if (!f || fread(&theirs, sizeof theirs, 1, f) != 1) {
        printf("%s: no file\n", c->name);
        return;
    }
    size_t n = (size_t)c->w * (size_t)c->h * 3 / 2 * (size_t)theirs.count;
    uint8_t *p = malloc(n);
    n = fread(p, 1, n, f);
    fclose(f);
    if (!decodes) {
        if (status != kVTCouldNotFindVideoDecoderErr)
            printf("%s: status %d without a decoder\n", c->name, status);
    } else if (status || mine.failed || mine.count != theirs.count || (size_t)CFDataGetLength(mine.pixels) != n) {
        printf("%s: status %d, %d frames, %d failed\n", c->name, status, mine.count, mine.failed);
    } else {
        int worst = 0;
        const uint8_t *q = CFDataGetBytePtr(mine.pixels);
        for (size_t k = 0; k < n; k++)
            worst = abs(p[k] - q[k]) > worst ? abs(p[k] - q[k]) : worst;
        if (worst > c->limit || memcmp(mine.times, theirs.times, sizeof mine.times))
            printf("%s: off by %d\n", c->name, worst);
        fprintf(stderr, "%s: furthest from macOS's %d\n", c->name, worst);
    }
    /* (which frames macOS reorders differs from run to run) */
    bool moved = false;
    for (int i = 1; i < theirs.count; i++)
        moved |= theirs.times[i] < theirs.times[i - 1];
    printf("%s: %d frames of %dx%d, %s\n", c->name, theirs.count, c->w, c->h, moved ? "reordered" : "in order");
}

int
main(int argc, char **argv)
{
    if (argc == 4 && !strcmp(argv[1], "make")) {
        for (int i = 0; i < kCases; i++)
            if (!strcmp(cases[i].name, argv[2])) {
                FILE *f = fopen(argv[3], "wb");
                encode(&cases[i], f);
                fclose(f);
                static Decoded d;
                if (decode(argv[3], &d))
                    return 1;
                char px[80];
                snprintf(px, sizeof px, "%s.px", argv[3]);
                f = fopen(px, "wb");
                fwrite(&d, sizeof d, 1, f);
                fwrite(CFDataGetBytePtr(d.pixels), 1, (size_t)CFDataGetLength(d.pixels), f);
                fclose(f);
            }
        return 0;
    }
    drop_module(argc, argv);
    Dl_info info;
    dladdr((void *)VTDecompressionSessionCreate, &info);
    printf("VideoToolbox: %s\n", info.dli_fname);
    bool decodes = can_decode((void *)VTDecompressionSessionCreate);
    char folder[] = "/tmp/finch-hevc-XXXXXX", path[64], px[80];
    if (!mkdtemp(folder))
        return 1;
    snprintf(path, sizeof path, "%s/file", folder);
    snprintf(px, sizeof px, "%s.px", path);
    for (int i = 0; i < kCases; i++) {
        check(&cases[i], path, decodes);
        unlink(path), unlink(px);
    }
    rmdir(folder);
    return 0;
}
