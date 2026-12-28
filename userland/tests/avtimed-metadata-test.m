/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-avtimed-metadata-test: tracks that are neither pictures nor sound. Timed metadata groups written with
 * AVAssetWriterInputMetadataAdaptor and read with AVAssetReaderOutputMetadataAdaptor, every type of value, what is
 * refused, and tracks of time codes, text, subtitles and captions, whose files are compared box by box with macOS.
 */
#import <AVFoundation/AVFoundation.h>
#include <dlfcn.h>
#include <unistd.h>

static NSString *folder;

static NSString *
clean(NSString *s)
{
    s = [s stringByReplacingOccurrencesOfString:@"0x[0-9a-f]+" withString:@"PTR" options:NSRegularExpressionSearch range:NSMakeRange(0, s.length)];
    s = [s stringByReplacingOccurrencesOfString:@"of class [A-Za-z_]+" withString:@"of class CLASS" options:NSRegularExpressionSearch range:NSMakeRange(0, s.length)];
    return [s stringByReplacingOccurrencesOfString:@"\\s+" withString:@" " options:NSRegularExpressionSearch range:NSMakeRange(0, s.length)];
}

static const char *
T(CMTime t)
{
    return CMTIME_IS_NUMERIC(t) ? [NSString stringWithFormat:@"%lld/%d", t.value, t.timescale].UTF8String : CMTIME_IS_INVALID(t) ? "invalid" : "other";
}

static void
attempt(const char *name, void (^block)(void))
{
    @try {
        printf("%s: ", name);
        block();
    } @catch (NSException *e) {
        printf("%s %s\n", e.name.UTF8String, clean(e.reason).UTF8String);
    }
}

static AVMutableMetadataItem *
item(NSString *identifier, NSString *type, id value, NSString *language)
{
    AVMutableMetadataItem *i = [AVMutableMetadataItem metadataItem];
    i.identifier = identifier;
    i.dataType = type;
    i.value = value;
    i.extendedLanguageTag = language;
    return i;
}

/* (a duration below 0: none) */
static AVTimedMetadataGroup *
group(NSArray *items, double start, double duration)
{
    return [[AVTimedMetadataGroup alloc] initWithItems:items
                                             timeRange:CMTimeRangeMake(CMTimeMake((int64_t)(start * 600), 600), duration < 0 ? kCMTimeInvalid : CMTimeMake((int64_t)(duration * 600), 600))];
}

static NSURL *
fresh(NSString *name)
{
    NSURL *url = [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:name]];
    [NSFileManager.defaultManager removeItemAtURL:url error:nil];
    return url;
}

static void
finish(AVAssetWriter *writer)
{
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    if (writer.status == AVAssetWriterStatusWriting) {
        [writer finishWritingWithCompletionHandler:^{ dispatch_semaphore_signal(done); }];
        dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC));
    }
    printf("  finished %d", (int)writer.status);
    for (NSError *e = writer.error; e; e = e.userInfo[NSUnderlyingErrorKey])
        printf(" %s %ld", e.domain.UTF8String, e.code);
    printf("\n");
}

static void
print_items(NSArray<AVMetadataItem *> *items)
{
    for (AVMetadataItem *i in items)
        printf("      %s key %s in %s common %s type %s language %s %s time %s+%s value %s string %s number %s data %d extra %s\n", i.identifier.UTF8String,
               clean([(id)i.key description]).UTF8String, i.keySpace.UTF8String, i.commonKey.UTF8String, i.dataType.UTF8String, i.extendedLanguageTag.UTF8String,
               i.locale.localeIdentifier.UTF8String, T(i.time), T(i.duration), clean([(id)i.value description]).UTF8String, i.stringValue.UTF8String,
               i.numberValue.description.UTF8String, (int)i.dataValue.length, clean(i.extraAttributes.description).UTF8String);
}

static void
print_bytes(CMSampleBufferRef b)
{
    CMBlockBufferRef block = CMSampleBufferGetDataBuffer(b);
    NSMutableData *d = [NSMutableData dataWithLength:block ? CMBlockBufferGetDataLength(block) : 0];
    if (block)
        CMBlockBufferCopyDataBytes(block, 0, d.length, d.mutableBytes);
    for (NSUInteger i = 0; i < d.length; i++)
        printf("%02x", ((const uint8_t *)d.bytes)[i]);
}

static void
show(NSURL *url)
{
    AVURLAsset *asset = [AVURLAsset assetWithURL:url];
    for (AVAssetTrack *track in asset.tracks) {
        printf("  track %s %s+%s scale %d descriptions %d rate %.2f shortest %s\n", track.mediaType.UTF8String, T(track.timeRange.start), T(track.timeRange.duration),
               track.naturalTimeScale, (int)track.formatDescriptions.count, track.nominalFrameRate, T(track.minFrameDuration));
        for (int groups = [track.mediaType isEqualToString:AVMediaTypeMetadata]; groups >= 0; groups--) {
            AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:nil];
            AVAssetReaderTrackOutput *output = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:track outputSettings:nil];
            [reader addOutput:output];
            AVAssetReaderOutputMetadataAdaptor *adaptor = groups ? [AVAssetReaderOutputMetadataAdaptor assetReaderOutputMetadataAdaptorWithAssetReaderTrackOutput:output] : nil;
            [reader startReading];
            AVTimedMetadataGroup *g;
            CMSampleBufferRef b;
            while ((g = [adaptor nextTimedMetadataGroup])) {
                printf("    group %s+%s\n", T(g.timeRange.start), T(g.timeRange.duration));
                print_items(g.items);
            }
            while (!groups && (b = [output copyNextSampleBuffer])) {
                NSDictionary *marks = CFBridgingRelease(CMCopyDictionaryOfAttachments(NULL, b, kCMAttachmentMode_ShouldPropagate));
                printf("    %d at %s shown %s for %s %s ", (int)CMSampleBufferGetNumSamples(b), T(CMSampleBufferGetPresentationTimeStamp(b)),
                       T(CMSampleBufferGetOutputPresentationTimeStamp(b)), T(CMSampleBufferGetDuration(b)),
                       [[marks.allKeys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "].UTF8String);
                print_bytes(b);
                printf("\n");
                CFRelease(b);
            }
            printf("    read %d\n", (int)reader.status);
        }
    }
}

/* The file's boxes, without the dates. */
static void
boxes(const uint8_t *b, size_t n, int depth)
{
    static const char containers[] = "moov trak mdia minf stbl edts gmhd dinf tref udta ";
    while (n >= 8) {
        uint64_t size = (uint64_t)b[0] << 24 | b[1] << 16 | b[2] << 8 | b[3];
        if (size == 1 && n >= 16)
            size = (uint64_t)b[12] << 24 | b[13] << 16 | b[14] << 8 | b[15];
        if (size < 8 || size > n)
            return;
        char name[6] = {(char)b[4], (char)b[5], (char)b[6], (char)b[7], ' ', 0};
        bool container = strstr(containers, name), dated = strstr("mvhd tkhd mdhd ", name);
        if (!strstr("mdat ftyp wide free ", name)) {
            printf("  %*s%s%llu ", depth * 2, "", name, size);
            for (size_t i = 8; i < size && !container; i++)
                printf(dated && i >= 12 && i < 20 ? ".." : "%02x", b[i]);
            printf("\n");
        }
        if (container)
            boxes(b + 8, (size_t)size - 8, depth + 1);
        b += size;
        n -= (size_t)size;
    }
}

static AVAssetWriter *
writer_for(NSURL *url, AVFileType type, AVAssetWriterInput *input)
{
    AVAssetWriter *writer = [AVAssetWriter assetWriterWithURL:url fileType:type error:nil];
    [writer addInput:input];
    [writer startWriting];
    [writer startSessionAtSourceTime:kCMTimeZero];
    return writer;
}

static void
write_groups(const char *name, NSArray<AVTimedMetadataGroup *> *groups, AVFileType type, bool dump)
{
    printf("== %s\n", name);
    NSURL *url = fresh([type isEqualToString:AVFileTypeMPEG4] ? @"groups.mp4" : @"groups.mov");
    AVAssetWriterInput *input = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeMetadata outputSettings:nil sourceFormatHint:[groups[0] copyFormatDescription]];
    AVAssetWriterInputMetadataAdaptor *adaptor = [AVAssetWriterInputMetadataAdaptor assetWriterInputMetadataAdaptorWithAssetWriterInput:input];
    AVAssetWriter *writer = writer_for(url, type, input);
    for (AVTimedMetadataGroup *g in groups)
        attempt("  append", ^{ printf("%d\n", [adaptor appendTimedMetadataGroup:g]); });
    [input markAsFinished];
    finish(writer);
    if (writer.status == AVAssetWriterStatusCompleted) {
        NSData *file = [NSData dataWithContentsOfURL:url];
        if (dump)
            boxes(file.bytes, file.length, 0);
        show(url);
    }
}

#define UTF8 (__bridge NSString *)kCMMetadataBaseDataType_UTF8
#define TYPE(t) (__bridge NSString *)kCMMetadataBaseDataType_##t
#define N(v) item(@"mdta/n", UTF8, v, nil)

static void
test_groups(void)
{
    write_groups("groups with a gap", @[group(@[N(@"one")], 0, .5), group(@[N(@"two")], 1, .5)], AVFileTypeQuickTimeMovie, true);
    write_groups("in MP4", @[group(@[N(@"one")], 0, .5), group(@[N(@"two")], 1, .5)], AVFileTypeMPEG4, true);
    write_groups("one over another", @[group(@[N(@"one")], 0, 2), group(@[N(@"two")], 1, .5)], AVFileTypeQuickTimeMovie, false);
    write_groups("without durations", @[group(@[N(@"one")], 0, -1), group(@[N(@"two")], 1, -1), group(@[N(@"three")], 3, -1)], AVFileTypeQuickTimeMovie, false);
    write_groups("an empty one", @[group(@[N(@"one")], 0, 1), group(@[], 1, 1), group(@[N(@"two"), N(@"twice")], 2, 1)], AVFileTypeQuickTimeMovie, false);
    write_groups("one that's late", @[group(@[N(@"one")], 2, 1)], AVFileTypeQuickTimeMovie, true);
    write_groups("out of order", @[group(@[N(@"one")], 2, 1), group(@[N(@"two")], 1, 1)], AVFileTypeQuickTimeMovie, false);
    write_groups("another key, type and language", @[group(@[N(@"one")], 0, 1), group(@[item(@"mdta/m", UTF8, @"x", nil)], 1, 1), group(@[item(@"mdta/n", TYPE(SInt32), @3, nil)], 1, 1),
                                                     group(@[item(@"mdta/n", UTF8, @"x", @"fr")], 1, 1)], AVFileTypeQuickTimeMovie, false);
    write_groups("key spaces", @[group(@[item(@"udta/%A9nam", UTF8, @"title", nil), item(@"id3/TIT2", UTF8, @"título", @"pt-BR"), item(@"mdta/com.apple.quicktime.title", UTF8, @"x", @"fr"),
                                         item(@"itsk/%A9ART", UTF8, @"artist", nil)], 0, 1)], AVFileTypeQuickTimeMovie, false);
}

static NSValue *
point(double x, double y)
{
    return [NSValue valueWithBytes:&(CGPoint){x, y} objCType:@encode(CGPoint)];
}

static void
test_values(void)
{
    CGRect r = {{1, 2}, {3, 4}};
    CGSize s = {3, 4};
    NSData *data = [NSData dataWithBytes:"\1\2\3" length:3];
    NSDictionary<NSString *, NSArray *> *values = @{
        TYPE(UTF8): @[@"h\u00e9llo", @7, data], TYPE(UTF16): @[@"w\u00eede \U0001F426"], TYPE(RawData): @[data, @"x"], TYPE(GIF): @[data], TYPE(JPEG): @[data], TYPE(PNG): @[data], TYPE(BMP): @[data],
        TYPE(SInt8): @[@-5, @300, @2.6, @"4"], TYPE(SInt16): @[@-500], TYPE(SInt32): @[@-70000], TYPE(SInt64): @[@-7000000000], TYPE(UInt8): @[@200], TYPE(UInt16): @[@60000],
        TYPE(UInt32): @[@4000000000], TYPE(UInt64): @[@7000000000, @(UINT64_MAX)], TYPE(Float32): @[@1.5, @0.1, @3], TYPE(Float64): @[@2.25, @0.1],
        TYPE(PointF32): @[point(1, 2)], TYPE(DimensionsF32): @[[NSValue valueWithBytes:&s objCType:@encode(CGSize)]], TYPE(RectF32): @[[NSValue valueWithBytes:&r objCType:@encode(CGRect)]],
        TYPE(PolygonF32): @[@[point(1, 2), point(3, 4), point(5, 6)], @[point(1, 2), point(3, 4)]], TYPE(PolylineF32): @[@[point(1, 2), point(3, 4)], @[point(1, 2)]],
        TYPE(AffineTransformF64): @[@[@1, @2, @3, @4, @5, @6, @7, @8, @9], @[@1, @2]], TYPE(PerspectiveTransformF64): @[@[@1, @2, @3, @4, @5, @6, @7, @8, @9]],
        TYPE(JSON): @[@{@"a": @1}, @[@1, @"two"], @"text"],
        TYPE(RasterRectangleValue): @[@[@1, @2, @3, @4, @5, @6], @[@1, @2, @3, @4, @5]],
        TYPE(ExtendedRasterRectangleValue): @[@[@1, @2, @3, @4, @5, @6], @[@1, @2, @3, @4, @5, @6, @7], @[@1, @2, @3, @4, @5, @6, @7, @8], @[@1, @2, @3, @4, @5, @6, @7, @8, @9],
                                              @[@1, @2, @3, @4, @5, @6, @7, @8, @9, @10], @[@1, @2, @3, @4, @5, @6, @7, @8, @9, @10, @11, @12]],
    };
    printf("== values\n");
    for (NSString *type in [values.allKeys sortedArrayUsingSelector:@selector(compare:)])
        for (id value in values[type]) {
            AVTimedMetadataGroup *g = group(@[item(@"mdta/x", type, value, nil)], 0, 1);
            AVAssetWriterInput *input = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeMetadata outputSettings:nil sourceFormatHint:[g copyFormatDescription]];
            AVAssetWriterInputMetadataAdaptor *adaptor = [AVAssetWriterInputMetadataAdaptor assetWriterInputMetadataAdaptorWithAssetWriterInput:input];
            NSURL *url = fresh(@"value.mov");
            AVAssetWriter *writer = writer_for(url, AVFileTypeQuickTimeMovie, input);
            attempt(type.UTF8String, ^{ printf("%d\n", [adaptor appendTimedMetadataGroup:g]); });
            [input markAsFinished];
            finish(writer);
            AVURLAsset *asset = [AVURLAsset assetWithURL:url];
            if (!asset.tracks.count)
                continue;
            AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:nil];
            AVAssetReaderTrackOutput *output = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:asset.tracks[0] outputSettings:nil];
            [reader addOutput:output];
            [reader startReading];
            CMSampleBufferRef b;
            while ((b = [output copyNextSampleBuffer])) {
                if (CMSampleBufferGetNumSamples(b)) {
                    printf("    ");
                    print_bytes(b);
                    printf("\n");
                    print_items([[AVTimedMetadataGroup alloc] initWithSampleBuffer:b].items);
                }
                CFRelease(b);
            }
        }
}

static void
test_refusals(void)
{
    printf("== what is refused\n");
    int k = 0;
    for (id value in @[@"x", @3, @7000000000, @3.5, [NSData data], @{@"a": @1}, NSNull.null]) {
        AVTimedMetadataGroup *g = group(@[item(@"mdta/a", nil, value == NSNull.null ? nil : value, nil)], 0, 1);
        attempt([NSString stringWithFormat:@"no type %d", k++].UTF8String, ^{
            CMFormatDescriptionRef f = [g copyFormatDescription];
            puts(clean([(__bridge NSDictionary *)CMFormatDescriptionGetExtensions(f) description]).UTF8String);
        });
    }
    attempt("no identifier", ^{ printf("%d\n", [group(@[item(nil, UTF8, @"x", nil)], 0, 1) copyFormatDescription] != NULL); });
    attempt("a bad identifier", ^{ item(@"nothing", UTF8, @"x", nil); });
    attempt("a strange type", ^{ [group(@[item(@"mdta/a", @"strange", @"x", nil)], 0, 1) copyFormatDescription]; });
    attempt("no items", ^{ printf("%d\n", [group(@[], 0, 1) copyFormatDescription] != NULL); });

    AVTimedMetadataGroup *g = group(@[N(@"x")], 0, 1);
    CMMetadataFormatDescriptionRef f = [g copyFormatDescription];
    AVAssetWriterInput *input = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeMetadata outputSettings:nil sourceFormatHint:f];
    AVAssetWriterInputMetadataAdaptor *(^adapt)(AVAssetWriterInput *) = ^(AVAssetWriterInput *i) {
        return [AVAssetWriterInputMetadataAdaptor assetWriterInputMetadataAdaptorWithAssetWriterInput:i];
    };
    attempt("no input", ^{ adapt((id)nil); });
    attempt("sound", ^{ adapt([AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeAudio outputSettings:nil]); });
    attempt("no hint", ^{ adapt([AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeMetadata outputSettings:nil]); });
    AVAssetWriterInputMetadataAdaptor *adaptor = adapt(input);
    printf("its input %d\n", adaptor.assetWriterInput == input);
    attempt("a second", ^{ adapt(input); });
    attempt("no writer", ^{ printf("%d\n", [adaptor appendTimedMetadataGroup:g]); });
    AVAssetWriter *writer = [AVAssetWriter assetWriterWithURL:fresh(@"refused.mov") fileType:AVFileTypeQuickTimeMovie error:nil];
    [writer addInput:input];
    attempt("not started", ^{ printf("%d\n", [adaptor appendTimedMetadataGroup:g]); });
    [writer startWriting];
    attempt("no session", ^{ printf("%d\n", [adaptor appendTimedMetadataGroup:g]); });
    [writer startSessionAtSourceTime:kCMTimeZero];
    attempt("no group", ^{ printf("%d\n", [adaptor appendTimedMetadataGroup:(id _Nonnull)(id)nil]); });
    attempt("no time", ^{ printf("%d\n", [adaptor appendTimedMetadataGroup:[[AVTimedMetadataGroup alloc] initWithItems:@[N(@"x")] timeRange:kCMTimeRangeInvalid]]); });
    attempt("good", ^{ printf("%d\n", [adaptor appendTimedMetadataGroup:g]); });
    [input markAsFinished];
    attempt("finished", ^{ printf("%d\n", [adaptor appendTimedMetadataGroup:g]); });
    [writer cancelWriting];
    attempt("cancelled", ^{ printf("%d\n", [adaptor appendTimedMetadataGroup:g]); });

    attempt("no output", ^{ (void)[AVAssetReaderOutputMetadataAdaptor assetReaderOutputMetadataAdaptorWithAssetReaderTrackOutput:(id _Nonnull)(id)nil]; });

    /* samples that aren't as they should be */
    CMSampleBufferRef b;
    CMSampleBufferCreate(NULL, NULL, true, NULL, NULL, f, 0, 0, NULL, 0, NULL, &b);
    printf("no sample buffer %d, a marker %d\n", [[AVTimedMetadataGroup alloc] initWithSampleBuffer:(CMSampleBufferRef _Nonnull)NULL] != nil, [[AVTimedMetadataGroup alloc] initWithSampleBuffer:b] != nil);
    static const struct {
        const char *name, *bytes;
        size_t size;
    } raw[] = {{"an unknown key", "\0\0\0\x9\0\0\0\7x\0\0\0\xa\0\0\0\1yz", 19}, {"too long", "\0\0\0\x99\0\0\0\1x", 9}, {"the second too long", "\0\0\0\xa\0\0\0\1yz\0\0\0\x99\0\0\0\1x", 19},
               {"short", "\0\0\0", 3}, {"no value", "\0\0\0\x8\0\0\0\1", 8}, {"no size", "\0\0\0\0\0\0\0\1x", 9}, {"not text", "\0\0\0\x9\0\0\0\1\xff", 9},
               {"something after", "\0\0\0\xa\0\0\0\1yz\0\0", 12}, {"a bad one between", "\0\0\0\x8\0\0\0\1\0\0\0\x9\0\0\0\1\xff\0\0\0\xa\0\0\0\1yz", 27}};
    for (size_t i = 0; i < sizeof raw / sizeof *raw; i++) {
        CMBlockBufferRef block;
        CMSampleTimingInfo timing = {CMTimeMake(1, 1), CMTimeMake(5, 1), kCMTimeInvalid};
        CMBlockBufferCreateWithMemoryBlock(NULL, NULL, raw[i].size, NULL, NULL, 0, raw[i].size, kCMBlockBufferAssureMemoryNowFlag, &block);
        CMBlockBufferReplaceDataBytes(raw[i].bytes, block, 0, raw[i].size);
        CMSampleBufferCreate(NULL, block, true, NULL, NULL, f, 1, 1, &timing, 1, &raw[i].size, &b);
        AVTimedMetadataGroup *read = [[AVTimedMetadataGroup alloc] initWithSampleBuffer:b];
        printf("%s: %d at %s\n", raw[i].name, read != nil, T(read.timeRange.start));
        print_items(read.items);
    }
}

static NSDictionary *
colour(int v, bool alpha)
{
    NSMutableDictionary *d = [@{@"Red": @(v), @"Green": @(v), @"Blue": @(v)} mutableCopy];
    if (alpha)
        d[@"Alpha"] = @(v);
    return d;
}

static void
test_tracks(void)
{
    NSDictionary *mobile = @{@"DisplayFlags": @0, @"HorizontalJustification": @1, @"VerticalJustification": @-1, @"BackgroundColor": colour(-1, true),
                             @"DefaultTextBox": @{@"Top": @0, @"Left": @0, @"Bottom": @40, @"Right": @300},
                             @"DefaultStyle": @{@"StartChar": @0, @"EndChar": @0, @"Font": @1, @"FontFace": @0, @"FontSize": @18, @"ForegroundColor": colour(-1, true)},
                             @"FontTable": @{@"1": @"Sans-Serif"}};
    NSDictionary *quick = @{@"DisplayFlags": @0, @"TextJustification": @0, @"BackgroundColor": colour(0, false), @"DefaultTextBox": @{@"Top": @0, @"Left": @0, @"Bottom": @0, @"Right": @0},
                            @"DefaultStyle": @{@"StartChar": @0, @"Height": @0, @"Ascent": @0, @"Font": @0, @"FontFace": @0, @"FontSize": @0, @"ForegroundColor": colour(0, false)},
                            @"DefaultFontName": @"Geneva"};
    struct {
        const char *name;
        FourCharCode media, format;
        const char *data;
        size_t size;
        NSDictionary *__unsafe_unretained extensions;
    } kinds[] = {{"32-bit time codes", 'tmcd', 'tmcd', "\0\0\0\7", 4, nil}, {"64-bit time codes", 'tmcd', 'tc64', "\0\0\0\0\0\0\0\7", 8, nil}, {"32-bit counters", 'tmcd', 'cn32', "\0\0\0\7", 4, nil},
                 {"64-bit counters", 'tmcd', 'cn64', "\0\0\0\0\0\0\0\7", 8, nil}, {"mobile subtitles", 'sbtl', 'tx3g', "\0\2hi", 4, mobile}, {"mobile text", 'text', 'tx3g', "\0\2hi", 4, mobile},
                 {"QuickTime's text", 'text', 'text', "\0\2hi", 4, quick}, {"WebVTT", 'sbtl', 'wvtt', "\0\0\0\10vtte", 8, nil}, {"captions", 'clcp', 'c608', "\0\0\0\12cdat\x14\x20", 10, nil},
                 {"metadata without keys", 'meta', 'mebx', "\0\0\0\10\0\0\0\0", 8, nil}};
    AVFileType types[] = {AVFileTypeQuickTimeMovie, AVFileTypeMPEG4, AVFileTypeAppleM4V, AVFileTypeAppleM4A, AVFileType3GPP};
    for (size_t i = 0; i < sizeof kinds / sizeof *kinds; i++) {
        CMFormatDescriptionRef f = NULL;
        if (kinds[i].media == 'tmcd')
            CMTimeCodeFormatDescriptionCreate(NULL, kinds[i].format, CMTimeMake(1001, 30000), 30, i ? 2 : 3, NULL, &f);
        else
            CMFormatDescriptionCreate(NULL, kinds[i].media, kinds[i].format, (__bridge CFDictionaryRef)kinds[i].extensions, &f);
        FourCharCode m = CFSwapInt32HostToBig(kinds[i].media);
        AVMediaType media = [[NSString alloc] initWithBytes:&m length:4 encoding:NSASCIIStringEncoding];
        for (int t = 0; t < 5; t++) {
            NSURL *url = fresh(t == 1 ? @"track.mp4" : @"track.mov");
            AVAssetWriter *writer = [AVAssetWriter assetWriterWithURL:url fileType:types[t] error:nil];
            AVAssetWriterInput *input = [AVAssetWriterInput assetWriterInputWithMediaType:media outputSettings:nil sourceFormatHint:f];
            printf("== %s in %s: %d, without a hint %d\n", kinds[i].name, types[t].UTF8String, [writer canAddInput:input],
                   [writer canAddInput:[AVAssetWriterInput assetWriterInputWithMediaType:media outputSettings:nil]]);
            /* (why is told in other words for some) */
            if (![writer canAddInput:input] && kinds[i].media == 'tmcd')
                attempt("added all the same", ^{ [writer addInput:input]; });
            if (![writer canAddInput:input] || t > 1 || kinds[i].media == 'meta')
                continue;
            [writer addInput:input];
            [writer startWriting];
            [writer startSessionAtSourceTime:kCMTimeZero];
            for (int k = 0; k < 2; k++) {
                CMBlockBufferRef block;
                CMSampleBufferRef b;
                CMSampleTimingInfo timing = {CMTimeMake(600, 600), CMTimeMake(600 * k, 600), kCMTimeInvalid};
                CMBlockBufferCreateWithMemoryBlock(NULL, NULL, kinds[i].size, NULL, NULL, 0, kinds[i].size, kCMBlockBufferAssureMemoryNowFlag, &block);
                CMBlockBufferReplaceDataBytes(kinds[i].data, block, 0, kinds[i].size);
                CMSampleBufferCreate(NULL, block, true, NULL, NULL, f, 1, 1, &timing, 1, &kinds[i].size, &b);
                printf("  append %d\n", [input appendSampleBuffer:b]);
                CFRelease(b);
                CFRelease(block);
            }
            [input markAsFinished];
            finish(writer);
            NSData *file = [NSData dataWithContentsOfURL:url];
            boxes(file.bytes, file.length, 0);
            show(url);
            id back = [AVURLAsset assetWithURL:url].tracks.firstObject.formatDescriptions.firstObject;
            printf("  its description is %s\n", back && CMFormatDescriptionEqual((__bridge CMFormatDescriptionRef)back, f) ? "the same" : "another");
        }
    }
}

int
main(void)
{
    @autoreleasepool {
        Dl_info where;
        if (dladdr((__bridge void *)AVAssetWriterInputMetadataAdaptor.class, &where))
            printf("%s\n", where.dli_fname);
        folder = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-avtimed-metadata-%d", getpid()]];
        [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
        test_groups();
        test_values();
        test_refusals();
        test_tracks();
        [NSFileManager.defaultManager removeItemAtPath:folder error:nil];
    }
    return 0;
}
