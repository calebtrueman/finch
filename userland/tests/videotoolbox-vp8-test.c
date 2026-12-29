/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * VP8, which macOS has no decoder for: a web engine's own is asked for there. Finch's libvpx decodes it once a program registers
 * the supplemental decoder. The description is what WebKit makes from a frame's header: the size, colours, and a vpcC atom. The
 * expected pictures are FFmpeg's own decoder's of the same stream (FNV-1a over the rows of Y, then of U and V interleaved).
 */
#include <VideoToolbox/VideoToolbox.h>
#include <dlfcn.h>
#include <stdio.h>
#include "webvideo-vp8.h"

enum { kVP8 = 'vp08' }; /* (no header names it) */

static uint64_t
hash_plane(CVPixelBufferRef image, size_t plane)
{
    uint64_t hash = 14695981039346656037ull;
    size_t width = CVPixelBufferGetWidthOfPlane(image, plane) * (plane ? 2 : 1), stride = CVPixelBufferGetBytesPerRowOfPlane(image, plane);
    const uint8_t *base = CVPixelBufferGetBaseAddressOfPlane(image, plane);
    for (size_t y = 0; y < CVPixelBufferGetHeightOfPlane(image, plane); y++)
        for (size_t x = 0; x < width; x++)
            hash = (hash ^ base[y * stride + x]) * 1099511628211ull;
    return hash;
}

static void
picture(void *context, void *frame, OSStatus status, VTDecodeInfoFlags flags, CVImageBufferRef image, CMTime time, CMTime duration)
{
    (void)context, (void)frame, (void)flags, (void)duration;
    printf("  %lld: %d", time.value, (int)status);
    if (image) {
        CVPixelBufferLockBaseAddress(image, kCVPixelBufferLock_ReadOnly);
        OSType f = CVPixelBufferGetPixelFormatType(image);
        printf(" %c%c%c%c %zux%zu %016llx %016llx", f >> 24, f >> 16 & 255, f >> 8 & 255, f & 255, CVPixelBufferGetWidth(image), CVPixelBufferGetHeight(image),
               hash_plane(image, 0), hash_plane(image, 1));
        CVPixelBufferUnlockBaseAddress(image, kCVPixelBufferLock_ReadOnly);
    }
    puts("");
}

CFDictionaryRef VTCopyHEVCDecoderCapabilitiesDictionary(void);
CFDictionaryRef VTCopyDecoderCapabilitiesDictionaryForCodecTypes(CFArrayRef codecTypes);

/* What Finch's own decoders say of themselves, H.264's and AV1's; and whether HEVC's is as there as the optional module. */
static void
capabilities(void)
{
    const char *codecs[] = {"avc1", "av01"}, *profiles[2][4] = {{"66", "77", "100", "110"}, {"0", "1", "2", "3"}};
    int types[] = {'avc1', 'av01'};
    for (int c = 0; c < 2; c++) {
        CFNumberRef type = CFNumberCreate(NULL, kCFNumberIntType, &types[c]);
        CFArrayRef list = CFArrayCreate(NULL, (const void **)&type, 1, &kCFTypeArrayCallBacks);
        CFDictionaryRef all = VTCopyDecoderCapabilitiesDictionaryForCodecTypes(list), d = CFDictionaryGetValue(all, CFSTR("VTCodecSupportDict"));
        CFStringRef code = CFStringCreateWithCString(NULL, codecs[c], kCFStringEncodingASCII);
        d = CFDictionaryGetValue(CFDictionaryGetValue(d, code), CFSTR("VTPerProfileSupport"));
        for (int i = 0; i < 4; i++) {
            CFStringRef name = CFStringCreateWithCString(NULL, profiles[c][i], kCFStringEncodingASCII);
            CFDictionaryRef one = CFDictionaryGetValue(d, name);
            const CFStringRef keys[] = {CFSTR("VTMaxDecodeLevel"), CFSTR("VTMaxPlaybackLevel"), CFSTR("VTMaxHDRPlaybackLevel")};
            printf("%s profile %s:", codecs[c], profiles[c][i]);
            for (int k = 0; one && k < 3; k++) {
                int value = -1;
                CFNumberRef n = CFDictionaryGetValue(one, keys[k]);
                if (n)
                    CFNumberGetValue(n, kCFNumberIntType, &value);
                printf(" %d", value);
            }
            printf(one ? " hardware %d\n" : " none\n", one && CFDictionaryGetValue(one, CFSTR("VTIsHardwareAccelerated")) == kCFBooleanTrue);
            CFRelease(name);
        }
        CFRelease(code);
        CFRelease(all);
        CFRelease(list);
        CFRelease(type);
    }
    CFDictionaryRef hevc = VTCopyHEVCDecoderCapabilitiesDictionary();
    void *module = dlopen("/usr/lib/finch/libfinch_hevc.dylib", RTLD_LAZY);
    printf("HEVC as the module is: %d\n", (hevc != NULL) == (module != NULL));
    if (hevc)
        CFRelease(hevc);
}

int
main(void)
{
    capabilities();
    Dl_info info;
    dladdr((void *)VTDecompressionSessionCreate, &info);
    fprintf(stderr, "VideoToolbox: %s\n", info.dli_fname);
    /* the header: a key frame says its size */
    const uint8_t *first = k_vp8 + 32 + 12;
    int32_t width = (first[6] | first[7] << 8) & 0x3fff, height = (first[8] | first[9] << 8) & 0x3fff;
    const uint8_t record[] = {1, 0, 0, 0, 0, 0, 8 << 4 | 1 << 1, 2, 2, 2, 0, 0};
    CFDataRef data = CFDataCreate(NULL, record, sizeof record);
    CFStringRef vpcC = CFSTR("vpcC");
    CFDictionaryRef atoms = CFDictionaryCreate(NULL, (const void **)&vpcC, (const void **)&data, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    int bits = 8;
    CFNumberRef depth = CFNumberCreate(NULL, kCFNumberIntType, &bits);
    const void *keys[] = {kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms, kCMFormatDescriptionExtension_BitsPerComponent,
                          kCMFormatDescriptionExtension_ColorPrimaries, kCMFormatDescriptionExtension_TransferFunction, kCMFormatDescriptionExtension_YCbCrMatrix};
    const void *values[] = {atoms, depth, kCMFormatDescriptionColorPrimaries_ITU_R_709_2, kCMFormatDescriptionTransferFunction_ITU_R_709_2, kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2};
    CFDictionaryRef extensions = CFDictionaryCreate(NULL, keys, values, 5, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CMVideoFormatDescriptionRef format[2];
    CMVideoFormatDescriptionCreate(NULL, kVP8, width, height, extensions, &format[0]);
    CMVideoFormatDescriptionCreate(NULL, kVP8, width, height, NULL, &format[1]);

    VTDecompressionOutputCallbackRecord callback = {picture, NULL};
    VTDecompressionSessionRef session = NULL;
    printf("not registered: %d\n", (int)VTDecompressionSessionCreate(NULL, format[0], NULL, NULL, &callback, &session));
    VTRegisterSupplementalVideoDecoderIfAvailable(kVP8);
    printf("hardware: %d\n", VTIsHardwareDecodeSupported(kVP8));
    for (int bare = 0; bare < 2; bare++) {
        printf("%s: %d\n", bare ? "size alone" : "with a vpcC", (int)VTDecompressionSessionCreate(NULL, format[bare], NULL, NULL, &callback, &session));
        if (!session)
            return 1;
        size_t at = 32;
        for (int n = 0; at + 12 <= sizeof k_vp8; n++) {
            size_t size = k_vp8[at] | (size_t)k_vp8[at + 1] << 8 | (size_t)k_vp8[at + 2] << 16;
            CMBlockBufferRef block = NULL;
            CMSampleBufferRef sample = NULL;
            CMSampleTimingInfo timing = {CMTimeMake(1, 30), CMTimeMake(n, 30), kCMTimeInvalid};
            CMBlockBufferCreateWithMemoryBlock(NULL, (void *)(k_vp8 + at + 12), size, kCFAllocatorNull, NULL, 0, size, 0, &block);
            CMSampleBufferCreateReady(NULL, block, format[bare], 1, 1, &timing, 1, &size, &sample);
            OSStatus status = VTDecompressionSessionDecodeFrame(session, sample, 0, NULL, NULL);
            if (status) printf("  decode %d\n", (int)status);
            CFRelease(sample);
            CFRelease(block);
            at += 12 + size;
        }
        VTDecompressionSessionInvalidate(session);
        CFRelease(session);
        session = NULL;
    }
    return 0;
}
