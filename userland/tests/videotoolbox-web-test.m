/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * VP9 and AV1 in MP4, as the web has them: descriptions from sample entries (av1C, vpcC, the HDR boxes), sessions, the pictures
 * bit for bit in 8 and 10 bits, their colours and other tags, conversions, what is refused, damaged and changed streams, and
 * what AVFoundation says and does with such files. macOS's decoders are the hardware's: what only hardware has isn't printed
 * (UsingHardwareAcceleratedVideoDecoder, asynchronous delivery, odd sizes).
 */
#import <AVFoundation/AVFoundation.h>
#import <VideoToolbox/VideoToolbox.h>
#include <dlfcn.h>
#include "webvideo.h"

static NSString *dir;

static NSString *
code(uint32_t v)
{
    char s[5] = {(char)(v >> 24), (char)(v >> 16), (char)(v >> 8), (char)v, 0};
    return isprint(s[0]) && isprint(s[3]) ? @(s) : [NSString stringWithFormat:@"%u", v];
}

static NSString *
flat(id value)
{
    if ([value isKindOfClass:NSDictionary.class]) {
        NSMutableArray *parts = [NSMutableArray array];
        for (NSString *k in [[value allKeys] sortedArrayUsingSelector:@selector(compare:)])
            [parts addObject:[NSString stringWithFormat:@"%@=%@", k, flat(value[k])]];
        return [NSString stringWithFormat:@"{%@}", [parts componentsJoinedByString:@" "]];
    }
    if ([value isKindOfClass:NSArray.class]) {
        NSMutableArray *parts = [NSMutableArray array];
        for (id v in value) [parts addObject:flat(v)];
        return [NSString stringWithFormat:@"(%@)", [parts componentsJoinedByString:@" "]];
    }
    if ([value isKindOfClass:NSData.class]) {
        NSMutableString *hex = [NSMutableString string];
        for (NSUInteger i = 0; i < [value length]; i++) [hex appendFormat:@"%02x", ((const uint8_t *)[value bytes])[i]];
        return hex;
    }
    return [value description];
}

/* --- descriptions --- */

static NSData *
bytes_of(const char *hex)
{
    NSMutableData *d = [NSMutableData data];
    while (*hex) {
        if (*hex == ' ') { hex++; continue; }
        unsigned v = 0;
        sscanf(hex, "%2x", &v);
        uint8_t byte = (uint8_t)v;
        [d appendBytes:&byte length:1];
        hex += 2;
    }
    return d;
}

static NSData *
box(uint32_t type, NSData *body)
{
    uint32_t head[2] = {CFSwapInt32HostToBig((uint32_t)body.length + 8), CFSwapInt32HostToBig(type)};
    NSMutableData *d = [NSMutableData dataWithBytes:head length:8];
    [d appendData:body];
    return d;
}

static void
describe(const char *name, uint32_t codec, NSArray<NSData *> *boxes)
{
    NSMutableData *body = [NSMutableData dataWithLength:78];
    uint8_t *p = body.mutableBytes;
    p[7] = 1, p[25] = 192, p[27] = 112, p[29] = 0x48, p[33] = 0x48, p[41] = 1, p[75] = 24, p[76] = p[77] = 0xff;
    for (NSData *b in boxes) [body appendData:b];
    NSData *entry = box(codec, body);
    CMVideoFormatDescriptionRef format = NULL;
    OSStatus status = CMVideoFormatDescriptionCreateFromBigEndianImageDescriptionData(NULL, entry.bytes, entry.length, kCFStringEncodingUTF8,
                                                                                     kCMImageDescriptionFlavor_ISOFamily, &format);
    printf("%s %d", name, (int)status);
    if (format) {
        NSMutableDictionary *said = [(__bridge NSDictionary *)CMFormatDescriptionGetExtensions(format) mutableCopy];
        [said removeObjectsForKeys:@[ @"VerbatimISOSampleEntry", @"Version", @"RevisionLevel", @"TemporalQuality", @"SpatialQuality", @"Depth", @"FormatName" ]];
        printf(" %s\n", flat(said).UTF8String);
        /* and written again from what it says */
        [said removeObjectForKey:@"VerbatimISOSampleEntry"];
        CMVideoFormatDescriptionRef again = NULL;
        CMBlockBufferRef block = NULL;
        CMVideoFormatDescriptionCreate(NULL, codec, 192, 112, (__bridge CFDictionaryRef)said, &again);
        status = CMVideoFormatDescriptionCopyAsBigEndianImageDescriptionBlockBuffer(NULL, again, kCFStringEncodingUTF8, kCMImageDescriptionFlavor_ISOFamily, &block);
        printf("  written %d", (int)status);
        if (block) {
            NSMutableData *out = [NSMutableData dataWithLength:CMBlockBufferGetDataLength(block)];
            CMBlockBufferCopyDataBytes(block, 0, out.length, out.mutableBytes);
            printf(" %s", flat([out subdataWithRange:NSMakeRange(86, out.length - 86)]).UTF8String);
            CFRelease(block);
        }
        CFRelease(again);
        CFRelease(format);
    }
    puts("");
}

static void
descriptions(void)
{
    puts("-- descriptions");
#define BOX(type, hex) box(type, bytes_of(hex))
#define RECORD "0a0b020000055daff7805f0008"
    NSData *hd = BOX('colr', "6e636c78 0001 0001 0001 00"), *pq = BOX('colr', "6e636c78 0009 0010 0009 00"), *full = BOX('colr', "6e636c78 0001 0001 0001 80"),
           *unsaid = BOX('colr', "6e636c78 0002 0002 0002 00"), *mdcv = BOX('mdcv', "33c2 86c4 1d4c 0bb8 84d0 3e80 3d13 4042 02625a00 00000005"),
           *clli = BOX('clli', "03e8 0190"), *hlgRecord = BOX('av1C', "81004c000a0e020000055daff7805f0a12241208");
    describe("av01", 'av01', @[]);
    const char *records[] = {"81000c00", "81000d00", "81000e00", "81000f00", "81001c00", "81004c00", "81006c00", "81200000", "81400800", "81000800", "81008c00",
                             "81000c1f", "01000c00"};
    for (size_t i = 0; i < sizeof records / sizeof *records; i++) {
        char hex[64];
        snprintf(hex, sizeof hex, "%s" RECORD, records[i]);
        describe(records[i], 'av01', @[ BOX('av1C', hex) ]);
    }
    describe("short", 'av01', @[ BOX('av1C', "81") ]);
    describe("empty", 'av01', @[ BOX('av1C', "") ]);
    describe("no header", 'av01', @[ BOX('av1C', "81000c00") ]);
    describe("header's colours", 'av01', @[ hlgRecord ]);
    describe("header's range", 'av01', @[ BOX('av1C', "81000c000a0e020000055daff7805f0202020308") ]);
    describe("both colours", 'av01', @[ hlgRecord, hd ]);
    describe("colr says nothing", 'av01', @[ hlgRecord, unsaid ]);
    describe("colr's range", 'av01', @[ BOX('av1C', "81000c00" RECORD), full ]);
    describe("another OBU first", 'av01', @[ BOX('av1C', "81004c0012000a0e020000055daff7805f0a12241208") ]);
    describe("cut", 'av01', @[ BOX('av1C', "81004c000a0e020000055d") ]);
    describe("no size", 'av01', @[ BOX('av1C', "81004c0008020000055daff7805f0a12241208") ]);
    describe("twice", 'av01', @[ BOX('av1C', "81004c00"), BOX('av1C', "81000c00") ]);
    describe("HDR", 'av01', @[ BOX('av1C', "81004c00" RECORD), clli, mdcv, BOX('clap', "00000060 00000001 00000030 00000001 00000000 00000001 00000000 00000001"),
                               BOX('pasp', "00000004 00000003"), pq, BOX('cclv', "00000000"), BOX('amve', "0000c350 3d13 4042") ]);
    describe("vp09", 'vp09', @[]);
    describe("vpcC", 'vp09', @[ BOX('vpcC', "01000000 02 0a a3 09 10 09 0000") ]);
    describe("vpcC and colr", 'vp09', @[ BOX('vpcC', "01000000 02 0a a2 09 10 09 0000"), hd ]);
    describe("vpcC and HDR", 'vp09', @[ BOX('vpcC', "01000000 02 0a a2 09 10 09 0000"), pq, mdcv, clli ]);
    describe("avc1", 'avc1', @[ mdcv, clli, pq ]);
    describe("bad HDR", 'avc1', @[ BOX('mdcv', "33c2 86c4"), BOX('clli', "03"), pq ]);
    const uint32_t codecs[] = {'vp08', 'vp09', 'av01', 'avc1', 'avc3', 'hvc1', 'hev1', 'mp4v', 'jpeg', 'ap4h', 'dvh1', 'zzzz'};
    for (size_t i = 0; i < sizeof codecs / sizeof *codecs; i++) {
        CMVideoFormatDescriptionRef format = NULL;
        CMVideoFormatDescriptionCreate(NULL, codecs[i], 64, 64, NULL, &format);
        CFStringRef flavors[] = {NULL, kCMImageDescriptionFlavor_ISOFamily, kCMImageDescriptionFlavor_3GPFamily, kCMImageDescriptionFlavor_ISOFamilyWithAppleExtensions};
        printf("%s written", code(codecs[i]).UTF8String);
        for (int f = 0; f < 4; f++) {
            CMBlockBufferRef block = NULL;
            printf(" %d", (int)CMVideoFormatDescriptionCopyAsBigEndianImageDescriptionBlockBuffer(NULL, format, kCFStringEncodingUTF8, flavors[f], &block));
            if (block) CFRelease(block);
        }
        puts("");
        CFRelease(format);
    }
}

/* --- decoding --- */

typedef struct { CMFormatDescriptionRef format; NSArray *samples; } Clip;

static Clip
clip(NSString *name)
{
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:[dir stringByAppendingPathComponent:name]] options:nil];
    AVAssetTrack *track = [asset tracksWithMediaType:AVMediaTypeVideo].firstObject;
    AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:NULL];
    AVAssetReaderTrackOutput *output = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:track outputSettings:nil];
    [reader addOutput:output];
    [reader startReading];
    NSMutableArray *samples = [NSMutableArray array];
    for (CMSampleBufferRef b; (b = [output copyNextSampleBuffer]);) {
        if (CMSampleBufferGetNumSamples(b)) [samples addObject:(__bridge id)b];
        CFRelease(b);
    }
    return (Clip){(CMFormatDescriptionRef)CFRetain((__bridge CFTypeRef)track.formatDescriptions[0]), samples};
}

static id
changed(id sample, CMFormatDescriptionRef format, void (^change)(NSMutableData *))
{
    CMSampleBufferRef from = (__bridge CMSampleBufferRef)sample, out = NULL;
    CMBlockBufferRef data = CMSampleBufferGetDataBuffer(from), block = NULL;
    NSMutableData *d = [NSMutableData dataWithLength:CMBlockBufferGetDataLength(data)];
    CMBlockBufferCopyDataBytes(data, 0, d.length, d.mutableBytes);
    if (change) change(d);
    CMBlockBufferCreateWithMemoryBlock(NULL, NULL, d.length, NULL, NULL, 0, d.length, kCMBlockBufferAssureMemoryNowFlag, &block);
    CMBlockBufferReplaceDataBytes(d.bytes, block, 0, d.length);
    CMSampleTimingInfo timing;
    CMSampleBufferGetSampleTimingInfo(from, 0, &timing);
    size_t size = d.length;
    CMSampleBufferCreate(NULL, block, true, NULL, NULL, format, 1, 1, &timing, 1, &size, &out);
    CFRelease(block);
    return CFBridgingRelease(out);
}

/* A picture's rows, without what is beside them. */
static void
say_pixels(CVImageBufferRef image)
{
    OSType format = CVPixelBufferGetPixelFormatType(image);
    printf(" %s %zux%zu", code(format).UTF8String, CVPixelBufferGetWidth(image), CVPixelBufferGetHeight(image));
    CVPixelBufferLockBaseAddress(image, kCVPixelBufferLock_ReadOnly);
    size_t planes = CVPixelBufferGetPlaneCount(image);
    BOOL packed = format == 'p420' || format == 'pf20', words = format == 'x420' || format == 'xf20' || format == 'L010';
    for (size_t p = 0; p < MAX(planes, 1); p++) {
        const uint8_t *base = planes ? CVPixelBufferGetBaseAddressOfPlane(image, p) : CVPixelBufferGetBaseAddress(image);
        size_t stride = planes ? CVPixelBufferGetBytesPerRowOfPlane(image, p) : CVPixelBufferGetBytesPerRow(image);
        size_t samples = (planes ? CVPixelBufferGetWidthOfPlane(image, p) : CVPixelBufferGetWidth(image)) * (planes == 2 && p ? 2 : 1);
        size_t rows = planes ? CVPixelBufferGetHeightOfPlane(image, p) : CVPixelBufferGetHeight(image);
        uint64_t hash = 14695981039346656037ull;
        for (size_t y = 0; y < rows; y++)
            for (size_t x = 0; x < samples; x++) {
                const uint8_t *row = base + y * stride;
                unsigned v = packed ? ((const uint32_t *)row)[x / 3] >> (x % 3 * 10) & 1023 : words ? ((const uint16_t *)row)[x] : row[x];
                hash = (hash ^ v) * 1099511628211ull;
            }
        printf(" %016llx", hash);
    }
    CVPixelBufferUnlockBaseAddress(image, kCVPixelBufferLock_ReadOnly);
}

static void
say_tags(CVImageBufferRef image)
{
    NSMutableDictionary *tags = [CFBridgingRelease(CVBufferCopyAttachments(image, kCVAttachmentMode_ShouldPropagate)) mutableCopy];
    [tags removeObjectsForKeys:@[ @"CGColorSpace", @"HorizontalDisparityAdjustment" ]];
    printf("  surface %d %s\n", CVPixelBufferGetIOSurface(image) != NULL, flat(tags).UTF8String);
}

static void
decode(const char *name, CMFormatDescriptionRef format, NSArray *samples, NSDictionary *attributes, VTDecodeFrameFlags flags, BOOL tags)
{
    VTDecompressionSessionRef session = NULL;
    OSStatus status = VTDecompressionSessionCreate(NULL, format, NULL, (__bridge CFDictionaryRef)attributes, NULL, &session);
    printf("%s %d", name, (int)status);
    __block BOOL first = tags;
    for (id sample in session ? samples : @[]) {
        __block BOOL told = NO;
        status = VTDecompressionSessionDecodeFrameWithOutputHandler(session, (__bridge CMSampleBufferRef)sample, flags, NULL,
            ^(OSStatus error, VTDecodeInfoFlags info, CVImageBufferRef image, CMTime time, CMTime duration) {
                told = YES;
                printf(" [%lld", (long long)round(CMTimeGetSeconds(time) * 30));
                if (image) say_pixels(image);
                else printf(" %s", error ? "failed" : "nothing");
                printf("]");
                if (image && first) {
                    first = NO;
                    puts("");
                    say_tags(image);
                }
            });
        VTDecompressionSessionWaitForAsynchronousFrames(session);
        if (status || !told) printf(" (%d%s)", (int)status, told ? "" : ", not told");
    }
    puts("");
    if (session) {
        VTDecompressionSessionInvalidate(session);
        CFRelease(session);
    }
}

static CMFormatDescriptionRef
with(CMFormatDescriptionRef format, NSDictionary *changes)
{
    NSMutableDictionary *e = [(__bridge NSDictionary *)CMFormatDescriptionGetExtensions(format) mutableCopy];
    [e removeObjectForKey:@"VerbatimISOSampleEntry"];
    for (NSString *k in changes)
        e[k] = changes[k] == NSNull.null ? nil : changes[k];
    CMVideoDimensions size = CMVideoFormatDescriptionGetDimensions(format);
    CMVideoFormatDescriptionRef out = NULL;
    CMVideoFormatDescriptionCreate(NULL, CMFormatDescriptionGetMediaSubType(format), size.width, size.height, (__bridge CFDictionaryRef)e, &out);
    return out;
}

static CMFormatDescriptionRef
with_record(CMFormatDescriptionRef format, NSUInteger at, uint8_t value)
{
    BOOL vp9 = CMFormatDescriptionGetMediaSubType(format) == 'vp09';
    NSString *name = vp9 ? @"vpcC" : @"av1C";
    NSMutableData *record = [((__bridge NSDictionary *)CMFormatDescriptionGetExtension(format, kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms))[name] mutableCopy];
    ((uint8_t *)record.mutableBytes)[at] = value;
    return with(format, @{@"SampleDescriptionExtensionAtoms" : @{name : record}});
}

/* A picture's samples as R'G'B' in 0…1, from any format asked for here; ours, so that conversions are held against it. */
static void
rgb_at(CVPixelBufferRef image, size_t x, size_t y, double out[3])
{
    OSType format = CVPixelBufferGetPixelFormatType(image);
    if (!CVPixelBufferGetPlaneCount(image)) {
        const uint8_t *row = (const uint8_t *)CVPixelBufferGetBaseAddress(image) + y * CVPixelBufferGetBytesPerRow(image);
        if (format == 'RGhA')
            for (int c = 0; c < 3; c++) out[c] = ((const _Float16 *)row)[4 * x + (size_t)c];
        else if (format == 'l10r')
            for (int c = 0; c < 3; c++) out[c] = (((const uint32_t *)row)[x] >> (20 - 10 * c) & 1023) / 1023.0;
        else
            for (int c = 0; c < 3; c++) out[c] = row[4 * x + (format == 'BGRA' ? 2 - (size_t)c : 1 + (size_t)c)] / 255.0;
        return;
    }
    const uint8_t *rows[3];
    size_t planes = CVPixelBufferGetPlaneCount(image);
    for (size_t p = 0; p < planes; p++)
        rows[p] = (const uint8_t *)CVPixelBufferGetBaseAddressOfPlane(image, p) + (p ? y / 2 : y) * CVPixelBufferGetBytesPerRowOfPlane(image, p);
    double luma, cb, cr;
    if (format == 'x420' || format == 'xf20') {
        luma = (((const uint16_t *)rows[0])[x] >> 6) / 4.0;
        cb = (((const uint16_t *)rows[1])[x / 2 * 2] >> 6) / 4.0;
        cr = (((const uint16_t *)rows[1])[x / 2 * 2 + 1] >> 6) / 4.0;
    } else {
        luma = rows[0][x];
        cb = planes == 2 ? rows[1][x / 2 * 2] : rows[1][x / 2];
        cr = planes == 2 ? rows[1][x / 2 * 2 + 1] : rows[2][x / 2];
    }
    BOOL full = format == '420f' || format == 'xf20' || format == 'f420';
    CFTypeRef name = CVBufferCopyAttachment(image, kCVImageBufferYCbCrMatrixKey, NULL);
    BOOL wide = name && CFEqual(name, kCVImageBufferYCbCrMatrix_ITU_R_2020);
    if (name) CFRelease(name);
    double red = wide ? 0.2627 : 0.2126, blue = wide ? 0.0593 : 0.0722, size = full ? (format == 'xf20' ? 255.75 : 255) : 224;
    luma = full ? luma / size : (luma - 16) / 219;
    cb = (cb - 128) / size, cr = (cr - 128) / size;
    out[0] = luma + 2 * (1 - red) * cr;
    out[2] = luma + 2 * (1 - blue) * cb;
    out[1] = (luma - red * out[0] - blue * out[2]) / (1 - red - blue);
}

static CVPixelBufferRef
first_picture(Clip c, NSDictionary *attributes)
{
    VTDecompressionSessionRef session = NULL;
    __block CVPixelBufferRef out = NULL;
    if (VTDecompressionSessionCreate(NULL, c.format, NULL, (__bridge CFDictionaryRef)attributes, NULL, &session))
        return NULL;
    VTDecompressionSessionDecodeFrameWithOutputHandler(session, (__bridge CMSampleBufferRef)c.samples[0], 0, NULL,
        ^(OSStatus error, VTDecodeInfoFlags info, CVImageBufferRef image, CMTime time, CMTime duration) { out = CVPixelBufferRetain(image); });
    VTDecompressionSessionWaitForAsynchronousFrames(session);
    CFRelease(session);
    return out;
}

/* Conversions round in their own ways, macOS's in hardware (up to 2.2 percent off its own ten bits
   on pictures this small, and 7.6 in 'f420', left out): they have to be within 2.5 percent on the mean. */
static void
conversions(const char *name, Clip c)
{
    OSType own = CMFormatDescriptionGetExtension(c.format, CFSTR("FullRangeVideo")) == kCFBooleanTrue ? 'xf20' : 'x420';
    CVPixelBufferRef reference = first_picture(c, @{(id)kCVPixelBufferPixelFormatTypeKey : @(own)});
    const OSType formats[] = {'420v', '420f', 'x420', 'xf20', 'y420', 'BGRA', kCVPixelFormatType_32ARGB, 'RGhA', 'l10r'};
    for (size_t i = 0; i < sizeof formats / sizeof *formats; i++) {
        CVPixelBufferRef image = first_picture(c, @{(id)kCVPixelBufferPixelFormatTypeKey : @(formats[i])});
        printf("%s as %s", name, code(formats[i]).UTF8String);
        if (!image || !reference) {
            puts(" none");
            continue;
        }
        double sum = 0;
        size_t w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image), n = 0;
        CVPixelBufferLockBaseAddress(image, kCVPixelBufferLock_ReadOnly);
        CVPixelBufferLockBaseAddress(reference, kCVPixelBufferLock_ReadOnly);
        for (size_t y = 0; y < h; y++)
            for (size_t x = 0; x < w; x += 2) {
                double a[3], b[3];
                rgb_at(image, x, y, a);
                rgb_at(reference, x, y, b);
                for (int k = 0; k < 3; k++, n++)
                    sum += fabs(fmin(fmax(a[k], 0), 1) - fmin(fmax(b[k], 0), 1));
            }
        CVPixelBufferUnlockBaseAddress(reference, kCVPixelBufferLock_ReadOnly);
        CVPixelBufferUnlockBaseAddress(image, kCVPixelBufferLock_ReadOnly);
        double mean = sum / (double)n;
        printf(" %s %zux%zu %s\n", code(CVPixelBufferGetPixelFormatType(image)).UTF8String, w, h, mean < 0.025 ? "close" : [NSString stringWithFormat:@"off by %.4f", mean].UTF8String);
        CVPixelBufferRelease(image);
    }
    CVPixelBufferRelease(reference);
}

static void
sessions(void)
{
    puts("-- registering");
    const uint32_t codecs[] = {'vp08', 'vp09', 'av01', 'zzzz'};
    for (int pass = 0; pass < 2; pass++) {
        for (size_t i = 0; i < 4; i++) {
            CMVideoFormatDescriptionRef bare = NULL;
            VTDecompressionSessionRef session = NULL;
            CMVideoFormatDescriptionCreate(NULL, codecs[i], 128, 72, NULL, &bare);
            printf("%s %d\n", code(codecs[i]).UTF8String, (int)VTDecompressionSessionCreate(NULL, bare, NULL, NULL, NULL, &session));
            CFRelease(bare);
        }
        NSURL *url = [NSURL fileURLWithPath:[dir stringByAppendingPathComponent:@"vp9.mp4"]];
        AVURLAsset *asset = [AVURLAsset URLAssetWithURL:url options:nil];
        AVAssetTrack *track = asset.tracks.firstObject;
        AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:NULL];
        [reader addOutput:[AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:track outputSettings:@{(id)kCVPixelBufferPixelFormatTypeKey : @((OSType)'BGRA')}]];
        printf("VP9 file: playable %d readable %d exportable %d composable %d, track %d %d", asset.playable, asset.readable, asset.exportable, asset.composable,
               track.playable, track.decodable);
        printf(", type %d %d", [AVURLAsset isPlayableExtendedMIMEType:@"video/mp4; codecs=\"vp09.00.10.08\""], [AVURLAsset isPlayableExtendedMIMEType:@"video/mp4; codecs=\"vp09\""]);
        BOOL started = [reader startReading];
        NSError *e = reader.error;
        printf(", reading %d %ld %ld\n", started, (long)e.code, (long)[e.userInfo[NSUnderlyingErrorKey] code]);
        VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_VP9);
    }

    for (NSString *name in @[ @"vp9", @"vp9full", @"vp9pq", @"av1", @"av1full", @"av1hlg", @"av1gray" ]) {
        printf("-- %s\n", name.UTF8String);
        Clip c = clip([name stringByAppendingPathExtension:@"mp4"]);
        decode("whole", c.format, c.samples, nil, 0, YES);
        VTDecompressionSessionRef session = NULL;
        VTDecompressionSessionCreate(NULL, c.format, NULL, NULL, NULL, &session);
        for (NSString *key in @[ @"RealTime", @"NumberOfFramesBeingDecoded", @"MinOutputPresentationTimeStampOfFramesBeingDecoded",
                                 @"MaxOutputPresentationTimeStampOfFramesBeingDecoded", @"OutputPoolRequestedMinimumBufferCount",
                                 @"AllowBitstreamToChangeFrameDimensions", @"ContentHasInterframeDependencies" ]) {
            CFTypeRef value = NULL;
            OSStatus status = VTSessionCopyProperty(session, (__bridge CFStringRef)key, NULL, &value);
            printf("  %s %d %s\n", key.UTF8String, (int)status, value ? flat((__bridge id)value).UTF8String : "nil");
            if (value) CFRelease(value);
        }
        CVPixelBufferPoolRef pool = NULL;
        VTSessionCopyProperty(session, kVTDecompressionPropertyKey_PixelBufferPool, NULL, &pool);
        NSDictionary *a = pool ? (__bridge NSDictionary *)CVPixelBufferPoolGetPixelBufferAttributes(pool) : nil;
        id format = a[(id)kCVPixelBufferPixelFormatTypeKey];
        format = [format isKindOfClass:NSArray.class] ? [format firstObject] : format;
        printf("  pool %s %s %s surfaces %d\n", code([format unsignedIntValue]).UTF8String, flat(a[@"Width"]).UTF8String, flat(a[@"Height"]).UTF8String, a[@"IOSurfaceProperties"] != nil);
        if (pool) CFRelease(pool);
        CFRelease(session);
        if (![name isEqualToString:@"av1gray"]) conversions(name.UTF8String, c);
    }

    puts("-- tags");
    Clip pq = clip(@"vp9pq.mp4"), hd = clip(@"av1.mp4");
    NSArray *first = @[ pq.samples[0] ];
    NSDictionary *changes = @{
        @"MasteringDisplayColorVolume" : bytes_of("33c2 86c4 1d4c 0bb8 84d0 3e80 3d13 4042 02625a00 00000005"), @"ContentLightLevelInfo" : bytes_of("03e8 0190"),
        @"AmbientViewingEnvironment" : bytes_of("0000c350 3d13 4042"), @"CVPixelAspectRatio" : @{@"HorizontalSpacing" : @4, @"VerticalSpacing" : @3},
        @"CVCleanAperture" : @{@"Width" : @96, @"Height" : @64, @"HorizontalOffset" : @0, @"VerticalOffset" : @0},
    };
    for (NSString *key in [changes.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        CMFormatDescriptionRef f = with(pq.format, @{key : changes[key]});
        decode(key.UTF8String, f, @[ changed(first[0], f, nil) ], nil, 0, YES);
    }
    NSString *primaries = @"CVImageBufferColorPrimaries", *transfer = @"CVImageBufferTransferFunction", *matrix = @"CVImageBufferYCbCrMatrix";
    for (NSArray *without in @[ @[ primaries ], @[ transfer ], @[ matrix ], @[ primaries, transfer ], @[ primaries, transfer, matrix ] ]) {
        NSMutableDictionary *gone = [NSMutableDictionary dictionary];
        for (NSString *k in without) gone[k] = NSNull.null;
        CMFormatDescriptionRef f = with(pq.format, gone), g = with(hd.format, gone);
        decode([without componentsJoinedByString:@" "].UTF8String, f, @[ changed(first[0], f, nil) ], nil, 0, YES);
        decode("  and HD's", g, @[ changed(hd.samples[0], g, nil) ], nil, 0, YES);
    }

    puts("-- refused");
    for (NSString *name in @[ @"vp9", @"av1" ]) {
        BOOL vp9 = [name isEqualToString:@"vp9"];
        Clip c = clip([name stringByAppendingPathExtension:@"mp4"]);
        NSArray *some = [c.samples subarrayWithRange:NSMakeRange(0, 3)];
        printf("%s\n", name.UTF8String);
        /* 4:4:4, 4:2:2 and 12 bits */
        decode("4:4:4", with_record(c.format, vp9 ? 6 : 2, vp9 ? 0x86 : 0x00), some, nil, 0, NO);
        decode("4:2:2", with_record(c.format, vp9 ? 6 : 2, vp9 ? 0x84 : 0x08), some, nil, 0, NO);
        decode("12 bits", with_record(c.format, vp9 ? 6 : 2, vp9 ? 0xc2 : 0x6c), some, nil, 0, NO);
        decode("no record", with(c.format, @{@"SampleDescriptionExtensionAtoms" : NSNull.null}), some, nil, 0, NO);
        decode("not asked for", c.format, some, nil, kVTDecodeFrame_DoNotOutputFrame, NO);
        decode("no key frame", c.format, [c.samples subarrayWithRange:NSMakeRange(1, 2)], nil, 0, NO);
        decode("garbage", c.format, @[ changed(some[0], c.format, ^(NSMutableData *d) { memset(d.mutableBytes, 0xa5, d.length); }), some[1], some[0], some[1] ], nil, 0, NO);
        decode("cut", c.format, @[ changed(some[0], c.format, ^(NSMutableData *d) { d.length /= 2; }), some[1] ], nil, 0, NO);
        decode("damaged later", c.format, @[ some[0], changed(some[1], c.format, ^(NSMutableData *d) { memset(d.mutableBytes, 0xff, d.length); }), some[2], some[0] ], nil, 0, NO);
        Clip small = clip([name stringByAppendingString:@"small.mp4"]);
        decode("another format", c.format, @[ some[0], small.samples[0], some[1] ], nil, 0, NO);
        decode("another size", c.format, @[ some[0], changed(small.samples[0], c.format, nil) ], nil, 0, NO);
        VTDecompressionSessionRef session = NULL;
        VTDecompressionSessionCreate(NULL, c.format, NULL, NULL, NULL, &session);
        for (NSString *other in @[ @"vp9", @"vp9full", @"vp9pq", @"vp9small", @"av1", @"av1full", @"av1hlg", @"av1small" ])
            printf(" %s %d", other.UTF8String, VTDecompressionSessionCanAcceptFormatDescription(session, clip([other stringByAppendingPathExtension:@"mp4"]).format));
        puts("");
        CFRelease(session);
    }
}

static void
files(void)
{
    puts("-- files");
    for (NSString *name in @[ @"vp9", @"vp9full", @"vp9pq", @"av1", @"av1full", @"av1hlg" ]) {
        AVURLAsset *asset = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:[dir stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"mp4"]]] options:nil];
        AVAssetTrack *track = asset.tracks.firstObject;
        printf("%s playable %d, track %d %d, HDR %d wide %d\n", name.UTF8String, asset.playable, track.playable, track.decodable,
               [track hasMediaCharacteristic:AVMediaCharacteristicContainsHDRVideo], [track hasMediaCharacteristic:AVMediaCharacteristicUsesWideGamutColorSpace]);
        for (id wanted in @[ @((OSType)'420v'), @((OSType)'x420') ]) {
            AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:NULL];
            AVAssetReaderTrackOutput *output = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:track outputSettings:@{(id)kCVPixelBufferPixelFormatTypeKey : wanted}];
            [reader addOutput:output];
            int n = 0;
            OSType got = 0;
            if ([reader startReading])
                for (CMSampleBufferRef b; (b = [output copyNextSampleBuffer]); CFRelease(b), n++)
                    got = CVPixelBufferGetPixelFormatType(CMSampleBufferGetImageBuffer(b));
            printf("  read %d %s %ld\n", n, code(got).UTF8String, (long)reader.status);
        }
        /* into another file, as it is */
        NSURL *copy = [NSURL fileURLWithPath:[dir stringByAppendingPathComponent:@"copy.mp4"]];
        [NSFileManager.defaultManager removeItemAtURL:copy error:NULL];
        Clip c = clip([name stringByAppendingPathExtension:@"mp4"]);
        AVAssetWriter *writer = [AVAssetWriter assetWriterWithURL:copy fileType:AVFileTypeMPEG4 error:NULL];
        AVAssetWriterInput *input = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo outputSettings:nil sourceFormatHint:c.format];
        [writer addInput:input];
        [writer startWriting];
        [writer startSessionAtSourceTime:kCMTimeZero];
        for (id s in c.samples) [input appendSampleBuffer:(__bridge CMSampleBufferRef)s];
        [input markAsFinished];
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        [writer finishWritingWithCompletionHandler:^{ dispatch_semaphore_signal(done); }];
        dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
        Clip again = clip(@"copy.mp4");
        NSMutableDictionary *e = [(__bridge NSDictionary *)CMFormatDescriptionGetExtensions(again.format) mutableCopy];
        NSDictionary *atoms = e[@"SampleDescriptionExtensionAtoms"];
        printf("  written %ld, %s %lu samples of %lu, record %s, colours %s %s %s, full range %s\n", (long)writer.status, code(CMFormatDescriptionGetMediaSubType(again.format)).UTF8String,
               (unsigned long)again.samples.count, (unsigned long)c.samples.count, flat(atoms[@"vpcC"] ?: atoms[@"av1C"]).UTF8String,
               flat(e[@"CVImageBufferColorPrimaries"]).UTF8String, flat(e[@"CVImageBufferTransferFunction"]).UTF8String, flat(e[@"CVImageBufferYCbCrMatrix"]).UTF8String,
               flat(e[@"FullRangeVideo"]).UTF8String);
        decode("  copy", again.format, again.samples, nil, 0, NO);
    }
    puts("-- types");
    for (NSString *codecs in @[ @"av01", @"av01.", @"av01.0.05M", @"av01.0.05M.08", @"av01.0.05M.10", @"av01.0.05M.12", @"av01.0.05M.09", @"av01.1.05M.08", @"av01.2.05M.12", @"av01.3.05M.08",
                                @"av01.0.17H.10", @"av01.0.18M.10", @"av01.0.05X.08", @"av01.x.05M.08", @"AV01.0.05M.08", @"av02.0.05M.08", @"av01.0.08M.10.0.110.09.16.09.0",
                                @"av01.0.08M.10.0.000.09.16.09.0", @"av01.0.05M.08,mp4a.40.2", @"vp09", @"vp09.", @"vp09.00", @"vp09.00.10", @"vp09.00.10.08", @"vp09.02.10.10.01.09.16.09.00",
                                @"vp09.01.10.08", @"VP09.00.10.08", @"vp9", @"vp8", @"vp08.00.10.08", @"vp09.00.10.08,mp4a.40.2" ])
        printf("%s %d\n", codecs.UTF8String, [AVURLAsset isPlayableExtendedMIMEType:[NSString stringWithFormat:@"video/mp4; codecs=\"%@\"", codecs]]);
}

/* What the decoders say they can do. The levels, and which profiles beyond the first, are the machine's (a Mac without an AV1
 * decoder in hardware says nothing about it); the names, the form and the first profile's chroma and depths are the same. */
CFDictionaryRef VTCopyAV1DecoderCapabilitiesDictionary(void);
CFDictionaryRef VTCopyVP9DecoderCapabilitiesDictionary(void);
CFDictionaryRef VTCopyHEVCDecoderCapabilitiesDictionary(void);
CFDictionaryRef VTCopyDecoderCapabilitiesDictionaryForCodecTypes(CFArrayRef codecTypes);

static void
capabilities(void)
{
    const char *names[] = {"kVTDecoderCapability_ChromaSubsampling", "kVTDecoderCapability_CodecSupportDict", "kVTDecoderCapability_ColorDepth",
        "kVTDecoderCapability_IsHDRAllowedOnDevice", "kVTDecoderCodecCapability_PerProfileSupport", "kVTDecoderCodecCapability_SupportedProfiles",
        "kVTDecoderProfileCapability_IsHardwareAccelerated", "kVTDecoderProfileCapability_MaxDecodeLevel", "kVTDecoderProfileCapability_MaxHDRPlaybackLevel",
        "kVTDecoderProfileCapability_MaxPlaybackLevel", "kVTDolbyVisionDecoderCapability_IsHardwareAccelerated", "kVTDolbyVisionDecoderCapability_SupportedLevels",
        "kVTDolbyVisionDecoderCapability_SupportedProfiles", "kVTHEVCDecoderCapability_PerProfileSupport", "kVTHEVCDecoderCapability_SupportedProfiles",
        "kVTHEVCDecoderProfileCapability_IsHardwareAccelerated", "kVTHEVCDecoderProfileCapability_MaxDecodeLevel", "kVTHEVCDecoderProfileCapability_MaxPlaybackLevel"};
    for (size_t i = 0; i < sizeof names / sizeof *names; i++) {
        CFStringRef *name = (CFStringRef *)dlsym(RTLD_DEFAULT, names[i]);
        printf("%s %s\n", names[i], name ? [(__bridge NSString *)*name UTF8String] : "missing");
    }
    NSDictionary *av1 = (__bridge_transfer NSDictionary *)VTCopyAV1DecoderCapabilitiesDictionary();
    printf("av1: %s\n", [[av1.allKeys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "].UTF8String);
    NSDictionary *first = av1[@"VTPerProfileSupport"][@"0"];
    printf("  profile 0 %d: %s\n", [av1[@"VTSupportedProfiles"] containsObject:@0], [[first.allKeys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "].UTF8String);
    printf("  chroma %s depths %s hardware %d\n", [first[@"VTChromaSubsampling"] componentsJoinedByString:@" "].UTF8String, [first[@"VTColorDepth"] componentsJoinedByString:@" "].UTF8String,
           [first[@"VTIsHardwareAccelerated"] boolValue] == VTIsHardwareDecodeSupported('av01'));
    printf("  a level for each profile: %d\n", [av1[@"VTPerProfileSupport"] count] == [av1[@"VTSupportedProfiles"] count] && [first[@"VTMaxDecodeLevel"] intValue] >= [first[@"VTMaxPlaybackLevel"] intValue]);
    printf("vp9: %d\n", VTCopyVP9DecoderCapabilitiesDictionary() != NULL);
    NSArray *lists[] = {@[], @[ @((uint32_t)'zzzz') ], @[ @((uint32_t)'vp09') ], @[ @((uint32_t)'av01'), @((uint32_t)'avc1'), @((uint32_t)'zzzz') ]};
    for (int i = 0; i < 4; i++) {
        NSDictionary *all = (__bridge_transfer NSDictionary *)VTCopyDecoderCapabilitiesDictionaryForCodecTypes((__bridge CFArrayRef)lists[i]);
        NSDictionary *codecs = all[@"VTCodecSupportDict"];
        printf("for %lu: %s, %s\n", lists[i].count, [[all.allKeys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "].UTF8String,
               [[codecs.allKeys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "].UTF8String);
        if (codecs[@"av01"])
            printf("  the same as alone %d, h264 high %d\n", [codecs[@"av01"] isEqual:av1], codecs[@"avc1"][@"VTPerProfileSupport"][@"100"] != nil);
    }
}

int
main(void)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        Dl_info info;
        dladdr((void *)VTDecompressionSessionCreate, &info);
        fprintf(stderr, "VideoToolbox: %s\n", info.dli_fname);
        dir = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-webvideo-%d", getpid()]];
        [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
#define CLIP(name) [[NSData dataWithBytesNoCopy:(void *)k_##name length:sizeof k_##name freeWhenDone:NO] writeToFile:[dir stringByAppendingPathComponent:@#name ".mp4"] atomically:NO]
        CLIP(vp9); CLIP(vp9full); CLIP(vp9pq); CLIP(vp9small); CLIP(av1); CLIP(av1full); CLIP(av1hlg); CLIP(av1gray); CLIP(av1small);
        descriptions();
        sessions();
        files();
        capabilities();
        [NSFileManager.defaultManager removeItemAtPath:dir error:NULL];
    }
    return 0;
}
