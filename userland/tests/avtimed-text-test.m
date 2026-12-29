/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-avtimed-text-test: iTunes Timed Text written from captions by an asset writer: looks and where they are
 * said, colours, times, regions and how they change, languages, what is refused, and captions made at random (from
 * fixed seeds). Then the regions a caption takes, and what each type of file has a place for. Compared with macOS.
 */
#import <AVFoundation/AVFoundation.h>
#include <dlfcn.h>
#include <unistd.h>

static NSURL *url;

static AVMutableCaption *
caption(NSString *text, int start, int duration) /* in 600ths */
{
    return [[AVMutableCaption alloc] initWithText:text timeRange:CMTimeRangeMake(CMTimeMake(start, 600), CMTimeMake(duration, 600))];
}

static CGColorRef
rgb(double r, double g, double b, double a)
{
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGFloat c[] = {r, g, b, a};
    CGColorRef color = CGColorCreate(space, c);
    CGColorSpaceRelease(space);
    return (CGColorRef)CFAutorelease(color);
}

static AVMutableCaptionRegion *
region(NSString *name, double x, double y, double w, double h, int align, int writing)
{
    AVMutableCaptionRegion *r = name ? [[AVMutableCaptionRegion alloc] initWithIdentifier:name] : [AVMutableCaptionRegion new];
    AVCaptionUnitsType percent = AVCaptionUnitsTypePercent;
    r.origin = AVCaptionPointMake(AVCaptionDimensionMake(x, percent), AVCaptionDimensionMake(y, percent));
    r.size = AVCaptionSizeMake(AVCaptionDimensionMake(w, percent), AVCaptionDimensionMake(h, percent));
    r.displayAlignment = align;
    r.writingMode = writing;
    return r;
}

static void
write_captions(NSString *name, NSArray *items, void (^more)(AVAssetWriter *, AVAssetWriterInput *))
{
    printf("== %s\n", name.UTF8String);
    @try {
        [NSFileManager.defaultManager removeItemAtURL:url error:NULL];
        AVAssetWriter *writer = [AVAssetWriter assetWriterWithURL:url fileType:AVFileTypeAppleiTT error:NULL];
        AVAssetWriterInput *input = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeText outputSettings:@{}];
        input.languageCode = @"eng";
        if (more)
            more(writer, input);
        [writer addInput:input];
        AVAssetWriterInputCaptionAdaptor *adaptor = [AVAssetWriterInputCaptionAdaptor assetWriterInputCaptionAdaptorWithAssetWriterInput:input];
        if (![writer startWriting]) {
            printf("  not started: %ld, %ld\n", (long)writer.error.code, (long)[writer.error.userInfo[NSUnderlyingErrorKey] code]);
            return;
        }
        [writer startSessionAtSourceTime:kCMTimeZero];
        for (id item in items) {
            for (int i = 0; i < 100000 && !input.readyForMoreMediaData; i++)
                usleep(100);
            BOOL ok = [item isKindOfClass:AVCaptionGroup.class] ? [adaptor appendCaptionGroup:item] : [adaptor appendCaption:item];
            if (!ok)
                printf("  not appended: %ld\n", (long)writer.error.code);
        }
        [input markAsFinished];
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        [writer finishWritingWithCompletionHandler:^{ dispatch_semaphore_signal(done); }];
        dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
        if (writer.error)
            printf("  status %ld: %ld, %ld %s\n", (long)writer.status, (long)writer.error.code, (long)[writer.error.userInfo[NSUnderlyingErrorKey] code],
                   [writer.error.userInfo[NSDebugDescriptionErrorKey] UTF8String]);
        else /* (what is left of a file that failed varies on macOS) */
            printf("%s", [NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:NULL].UTF8String);
    } @catch (NSException *e) {
        printf("  raised %s\n", e.reason.UTF8String);
    }
}

static void
one(NSString *name, NSString *text, void (^change)(AVMutableCaption *))
{
    AVMutableCaption *c = caption(text, 600, 1200);
    @try {
        if (change)
            change(c);
    } @catch (NSException *e) {
        printf("%s: %s\n", name.UTF8String, e.reason.UTF8String);
    }
    write_captions(name, @[ c ], nil);
}

#define LOOK(name, ...) one(name, @"Hello", ^(AVMutableCaption *c) { __VA_ARGS__; })

static void
test_looks(void)
{
    for (NSString *text in @[ @"Hello", @"", @"a<b>&\"' ]]> \u00e9\u4e2d\U0001F600", @"a\nb", @"  a  b ", @"a\r\nb\u2028c\td", @"a\n", @"\n\n", @"a\rb\n\rc" ])
        one(text, text, nil);
    NSRange all = NSMakeRange(0, 5), some = NSMakeRange(0, 3), middle = NSMakeRange(1, 2);
    LOOK(@"white", [c setTextColor:rgb(1, 1, 1, 1) inRange:all]);
    LOOK(@"half clear", [c setTextColor:rgb(.2, .5, .7, .5) inRange:all]);
    LOOK(@"background", [c setBackgroundColor:rgb(0, 0, 1, 1) inRange:some]);
    LOOK(@"bold", [c setFontWeight:AVCaptionFontWeightBold inRange:some]);
    LOOK(@"not bold", [c setFontWeight:AVCaptionFontWeightNormal inRange:some]);
    LOOK(@"italic", [c setFontStyle:AVCaptionFontStyleItalic inRange:some]);
    LOOK(@"not italic", [c setFontStyle:AVCaptionFontStyleNormal inRange:some]);
    for (int i = 0; i < 8; i++)
        LOOK(([NSString stringWithFormat:@"decoration %d", i]), [c setDecoration:(AVCaptionDecoration)i inRange:some]);
    for (int i = -1; i < 5; i++)
        LOOK(([NSString stringWithFormat:@"combined %d", i]), [c setTextCombine:i inRange:some]);
    for (int i = 0; i < 4; i++) {
        LOOK(([NSString stringWithFormat:@"ruby %d", i]), [c setRuby:[[AVCaptionRuby alloc] initWithText:@"r<" position:i & 1 alignment:i] inRange:middle]);
        LOOK(([NSString stringWithFormat:@"ruby of all %d", i]), [c setRuby:[[AVCaptionRuby alloc] initWithText:@"r" position:0 alignment:i] inRange:all]);
    }
    for (int i = 0; i < 5; i++)
        LOOK(([NSString stringWithFormat:@"alignment %d", i]), c.textAlignment = i);
    LOOK(@"rolled up", c.animation = AVCaptionAnimationCharacterReveal);
    LOOK(@"everything", [c setTextCombine:AVCaptionTextCombineAll inRange:some]; [c setTextColor:rgb(1, 0, 0, 1) inRange:some]; [c setFontWeight:2 inRange:some]; [c setFontStyle:2 inRange:some];
         [c setDecoration:3 inRange:some]; [c setRuby:[[AVCaptionRuby alloc] initWithText:@"r"] inRange:some]; c.textAlignment = AVCaptionTextAlignmentEnd);
    static const double colors[][4] = {
        {0, 0, 0, 1}, {0, 0, 0, 0}, {1, 1, 1, 0}, {1, 0, 0, 0}, {1, 0, 0, 1}, {0, 1, 0, 1}, {0, 0, 1, 1}, {1, 1, 0, 1}, {0, 1, 1, 1}, {1, 0, 1, 1}, {.5, .5, .5, 1},
        {128 / 255., 128 / 255., 128 / 255., 1}, {192 / 255., 192 / 255., 192 / 255., 1}, {128 / 255., 0, 0, 1}, {0, 128 / 255., 0, 1}, {0, 0, 128 / 255., 1},
        {128 / 255., 128 / 255., 0, 1}, {128 / 255., 0, 128 / 255., 1}, {0, 128 / 255., 128 / 255., 1}, {1, 165 / 255., 0, 1}, {.1, .2, .3, 1}, {1.5, -.2, .3, 1}, {.999, 0, 0, 1}, {1, 0, 0, .999},
    };
    for (size_t i = 0; i < sizeof colors / sizeof *colors; i++) {
        const double *v = colors[i];
        LOOK(([NSString stringWithFormat:@"color %g %g %g %g", v[0], v[1], v[2], v[3]]), [c setTextColor:rgb(v[0], v[1], v[2], v[3]) inRange:some]);
    }
}

/* What several captions say alike is said once; of values as frequent, one is. */
static void
test_common(void)
{
    for (int first = 0; first < 5; first++)
        for (int second = 0; second < 5; second++) {
            AVMutableCaption *a = caption(@"a", 600, 600), *b = caption(@"b", 1200, 600);
            double colors[][3] = {{1, 0, 0}, {0, 1, 0}, {0, 0, 1}, {1, 1, 0}, {.1, .2, .3}};
            a.textAlignment = first, b.textAlignment = second;
            [a setTextColor:rgb(colors[first][0], colors[first][1], colors[first][2], 1) inRange:NSMakeRange(0, 1)];
            [b setTextColor:rgb(colors[second][0], colors[second][1], colors[second][2], 1) inRange:NSMakeRange(0, 1)];
            [a setDecoration:(AVCaptionDecoration)(first + 1) inRange:NSMakeRange(0, 1)];
            [b setDecoration:(AVCaptionDecoration)(second + 1) inRange:NSMakeRange(0, 1)];
            write_captions([NSString stringWithFormat:@"values %d and %d", first, second], @[ a, b ], nil);
        }
}

static void
test_times(void)
{
    AVCaption *(^at)(int64_t, int64_t, int32_t) = ^(int64_t start, int64_t duration, int32_t scale) {
        return [[AVCaption alloc] initWithText:@"x" timeRange:CMTimeRangeMake(CMTimeMake(start, scale), CMTimeMake(duration, scale))];
    };
    NSArray *cases = @[ @[], @[ at(1, 1, 1), at(2, 1, 1) ], @[ at(1, 3, 1), at(2, 3, 1) ], @[ at(3, 1, 1), at(1, 1, 1) ], @[ at(1, 0, 1) ], @[ at(1, 0, 1), at(1, 1, 1), at(2, 0, 1) ], @[ at(0, 1, 1) ],
                        @[ at(36615, 1000000, 10) ], @[ at(1, 1, 3) ], @[ at(1234, 1111, 1000) ], @[ at(7007, 20020, 30000) ], @[ at(25, 49, 24) ], @[ at(26, 51, 25) ] ];
    for (NSUInteger i = 0; i < cases.count; i++)
        write_captions([NSString stringWithFormat:@"times %lu", (unsigned long)i], cases[i], nil);
    CMTimeRange second = CMTimeRangeMake(CMTimeMake(1, 1), CMTimeMake(2, 1));
    AVCaptionGroup *group = [[AVCaptionGroup alloc] initWithCaptions:@[ caption(@"a", 600, 1200), caption(@"b", 600, 1200) ] timeRange:second];
    AVCaptionGroup *none = [[AVCaptionGroup alloc] initWithTimeRange:CMTimeRangeMake(kCMTimeZero, CMTimeMake(1, 1))];
    write_captions(@"groups", @[ none, group ], nil);
}

static void
test_files(void)
{
    NSArray *some = @[ caption(@"a", 600, 600) ];
    for (NSString *tag in @[ @"en-US", @"zh-Hant-TW", @"fr", @"a<b" ])
        write_captions(tag, some, ^(AVAssetWriter *w, AVAssetWriterInput *i) { (void)w; i.extendedLanguageTag = tag; });
    write_captions(@"no language", some, ^(AVAssetWriter *w, AVAssetWriterInput *i) { (void)w; i.languageCode = nil; });
    write_captions(@"no language, no captions", @[], ^(AVAssetWriter *w, AVAssetWriterInput *i) { (void)w; i.languageCode = nil; });
    write_captions(@"two inputs", some, ^(AVAssetWriter *w, AVAssetWriterInput *i) {
        (void)i;
        [w addInput:[AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeText outputSettings:@{}]];
    });
    write_captions(@"other scales", some, ^(AVAssetWriter *w, AVAssetWriterInput *i) { w.movieTimeScale = 25; i.mediaTimeScale = 30; });

    for (NSString *type in @[ AVFileTypeQuickTimeMovie, AVFileTypeMPEG4, AVFileTypeAppleM4V, AVFileTypeAppleM4A, AVFileType3GPP, AVFileTypeWAVE, AVFileTypeCoreAudioFormat, AVFileTypeSCC, AVFileTypeAppleiTT ]) {
        AVAssetWriter *w = [AVAssetWriter assetWriterWithURL:url fileType:type error:NULL];
        printf("%s: %s; as it comes", type.UTF8String, [[w.availableMediaTypes sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "].UTF8String);
        for (NSString *media in @[ @"vide", @"soun", @"text", @"sbtl", @"clcp", @"meta", @"tmcd" ])
            printf(" %s %d", media.UTF8String, [w canApplyOutputSettings:nil forMediaType:media]);
        printf("; captions");
        for (NSString *media in @[ @"text", @"clcp" ]) {
            AVAssetWriterInput *input = [AVAssetWriterInput assetWriterInputWithMediaType:media outputSettings:@{}];
            printf(" %s %d %d", media.UTF8String, [w canApplyOutputSettings:@{} forMediaType:media], [w canAddInput:input]);
        }
        printf("\n");
        CMFormatDescriptionRef format = NULL;
        CMFormatDescriptionCreate(NULL, kCMMediaType_TimeCode, kCMTimeCodeFormatType_TimeCode32, NULL, &format);
        @try {
            [w addInput:[AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeTimecode outputSettings:nil sourceFormatHint:format]];
        } @catch (NSException *e) {
            printf("  %s\n", e.reason.UTF8String);
        }
        CFRelease(format);
    }
    for (NSString *media in @[ @"sbtl", @"vide", @"soun", @"meta" ])
        @try {
            (void)[AVAssetWriterInput assetWriterInputWithMediaType:media outputSettings:@{}];
        } @catch (NSException *e) {
            printf("%s: %s\n", media.UTF8String, e.reason.UTF8String);
        }
}

static void
test_regions(void)
{
    NSArray *presets = @[ AVCaptionRegion.appleITTTopRegion, AVCaptionRegion.appleITTBottomRegion, AVCaptionRegion.appleITTLeftRegion, AVCaptionRegion.appleITTRightRegion, AVCaptionRegion.subRipTextBottomRegion ];
    for (AVCaptionRegion *r in presets)
        LOOK(r.identifier, c.region = r);
    for (NSString *name in @[ @"mine", @"top", @"a b", @"1x", @"\u00e9<" ])
        LOOK(name, c.region = region(name, 10.123456, 20, 30, 99.5, AVCaptionRegionDisplayAlignmentCenter, 0));
    LOOK(@"no name", c.region = region(nil, 10, 20, 30, 40, 0, 0));
    LOOK(@"nothing said", c.region = [AVMutableCaptionRegion new]);
    LOOK(@"a name", c.region = [[AVMutableCaptionRegion alloc] initWithIdentifier:@"r"]);

    /* (units and values, said or not) */
    static const double sizes[][2] = {{5, 6}, {0, 5}, {5, 0}, {-1, 5}, {1, 1}};
    for (int place = -1; place < 3; place++)
        for (int wide = -1; wide < 3; wide++)
            for (int high = 0; high < 3; high++)
                for (int k = 0; k < 10; k++) {
                    if ((wide < 0 && (high || k)))
                        continue;
                    AVMutableCaptionRegion *r = [[AVMutableCaptionRegion alloc] initWithIdentifier:@"r"];
                    if (place >= 0)
                        r.origin = AVCaptionPointMake(AVCaptionDimensionMake(k == 9 ? 33 : 3, place), AVCaptionDimensionMake(k == 8 ? 0 : 4, place));
                    if (wide >= 0)
                        r.size = AVCaptionSizeMake(AVCaptionDimensionMake(sizes[k % 5][0], wide), AVCaptionDimensionMake(sizes[k % 5][1], high));
                    r.scroll = k < 5 ? AVCaptionRegionScrollRollUp : AVCaptionRegionScrollNone;
                    NSString *name = [NSString stringWithFormat:@"units %d, %d %d, size %d", place, wide, high, k];
                    AVMutableCaption *c = caption(@"x", 600, 600);
                    @try {
                        c.region = r;
                        if (k % 5 == 4 || k == 0)
                            write_captions(name, @[ c ], nil);
                    } @catch (NSException *e) {
                        printf("%s: %s %s\n", name.UTF8String, e.name.UTF8String, e.reason.UTF8String);
                    }
                }
    AVCaptionRegion *top = presets[0], *left = presets[2];
    struct { AVCaptionTextAlignment align; AVCaptionRegion *__unsafe_unretained first, *__unsafe_unretained then; } orders[] = {
        {1, nil, top}, {0, nil, top}, {-1, left, top}, {-1, top, left}, {-1, nil, top}};
    for (size_t i = 0; i < sizeof orders / sizeof *orders; i++) {
        AVMutableCaption *c = caption(@"x", 600, 600);
        if (orders[i].align >= 0)
            c.textAlignment = orders[i].align;
        if (orders[i].first)
            c.region = orders[i].first;
        c.region = orders[i].then;
        printf("aligned %ld, copied %ld\n", (long)c.textAlignment, (long)[[c copy] textAlignment]);
        write_captions(@"of a copy", @[ [c copy] ], nil);
    }
}

static int
below(int n)
{
    return (int)(drand48() * n);
}

static void
test_random(void)
{
    for (int seed = 0; seed < 150; seed++) {
        srand48(seed);
        int time = 0, count = 1 + below(6), kind = below(4);
        NSMutableArray *all = [NSMutableArray array];
        for (int i = 0; i < count; i++) {
            if (below(3))
                time += below(7) * 210;
            AVMutableCaption *c = caption([@"abcdefgh" substringToIndex:below(30) ? 1 + (NSUInteger)below(4) : 0], time, 240 + below(4) * 270);
            int length = (int)c.text.length;
            /* (each once in a caption: macOS cuts a run where the same was said twice, and loses the alignment of a second ruby) */
            int did = 0;
            for (int k = below(5); kind && length && k > 0; k--) {
                int from = below(5) < 3 ? 0 : below(length), n = below(5) < 3 ? length - from : 1 + below(length - from), v = below(3);
                NSRange r = NSMakeRange((NSUInteger)from, (NSUInteger)n);
                int what = below(6);
                if (did & 1 << what)
                    continue;
                did |= 1 << what;
                switch (what) {
                case 0: [c setTextColor:rgb(v == 0, v == 1, v == 2, 1) inRange:r]; break;
                case 1: [c setFontWeight:1 + (v & 1) inRange:r]; break;
                case 2: [c setFontStyle:1 + (v & 1) inRange:r]; break;
                case 3: [c setDecoration:(AVCaptionDecoration)(v + 1) inRange:r]; break;
                case 4: [c setTextCombine:AVCaptionTextCombineAll inRange:r]; break;
                case 5: [c setRuby:[[AVCaptionRuby alloc] initWithText:v ? @"r" : @"q" position:v & 1 alignment:v] inRange:r]; break;
                }
            }
            int place = kind == 1 ? 9 : below(11);
            NSString *names[] = {@"r", @"r", @"r", @"q", @"zed"};
            if (place < 3)
                c.region = @[ AVCaptionRegion.appleITTTopRegion, AVCaptionRegion.appleITTBottomRegion, AVCaptionRegion.appleITTLeftRegion ][(NSUInteger)place];
            else if (place < 8)
                c.region = region(names[place - 3], below(2) * 7.5, below(2), 50 + below(2), 20, below(2), below(5) ? 0 : 2);
            else if (place == 8)
                c.region = region(nil, 1, 2, 50 + below(2), 20, below(3), 0);
            if (!below(3))
                c.textAlignment = below(4);
            [all addObject:c];
        }
        write_captions([NSString stringWithFormat:@"random %d", seed], all, nil);
    }
}

int
main(void)
{
    @autoreleasepool {
        Dl_info info;
        if (dladdr((__bridge void *)AVAssetWriter.class, &info))
            fprintf(stderr, "AVFoundation: %s\n", info.dli_fname);
        url = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"avtimed-text-%d.itt", getpid()]]];
        test_looks();
        test_common();
        test_times();
        test_files();
        test_regions();
        test_random();
        [NSFileManager.defaultManager removeItemAtURL:url error:NULL];
    }
    return 0;
}
