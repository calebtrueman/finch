/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Captions through asset writers and readers: closed captions written into Scenarist files and movies (which codes, on
 * which frames), the captions read back from every kind of CEA-608 code, WebVTT cues with their settings and tags, and what
 * captions, regions and groups refuse. Run on Apple's framework and on Finch's.
 */
#import <AVFoundation/AVFoundation.h>
#include <dlfcn.h>
#include "avcaption-scc-cases.h"

static NSString *folder;
static id none; /* (nil, where there is to be something) */

#define FRAMES(n) ((n) * 1001 / 30000.)
#define TRY(what, ...)                                                                 \
    @try {                                                                             \
        __VA_ARGS__;                                                                   \
        printf("%s: ok\n", what);                                                      \
    } @catch (NSException * x) {                                                       \
        printf("%s: %s: %s\n", what, x.name.UTF8String, x.reason.UTF8String);          \
    }

#pragma mark Showing

static NSString *
time_text(CMTime t)
{
    return !CMTIME_IS_VALID(t) ? @"invalid" : !CMTIME_IS_NUMERIC(t) ? @"indefinite" : [NSString stringWithFormat:@"%lld/%d", t.value, t.timescale];
}

static NSString *
range_text(CMTimeRange r)
{
    return [NSString stringWithFormat:@"%@ +%@", time_text(r.start), time_text(r.duration)];
}

static NSString *
dimension(AVCaptionDimension d)
{
    return [NSString stringWithFormat:@"%g%s", d.value, d.units == AVCaptionUnitsTypeCells ? "c" : d.units == AVCaptionUnitsTypePercent ? "%" : "?"];
}

static NSString *
color_text(CGColorRef c)
{
    NSMutableString *s = [NSMutableString string];
    for (size_t i = 0; c && i < CGColorGetNumberOfComponents(c); i++)
        [s appendFormat:@"%s%.3g", i ? "," : "", CGColorGetComponents(c)[i]];
    CGColorRelease(c);
    return c ? s : @"-";
}

static void
show_caption(AVCaption *c)
{
    NSMutableString *text = [NSMutableString string];
    for (NSUInteger i = 0; i < c.text.length; i++) {
        unichar u = [c.text characterAtIndex:i];
        if (u < ' ' || u > '~')
            [text appendFormat:@"<%x>", u];
        else
            [text appendFormat:@"%c", u];
    }
    printf("    [%s] '%s' align %ld anim %ld", range_text(c.timeRange).UTF8String, text.UTF8String, (long)c.textAlignment, (long)c.animation);
    AVCaptionRegion *r = c.region;
    if (r)
        printf(" region %s %s,%s %sx%s scroll %ld display %ld writing %ld\n", r.identifier.UTF8String ?: "(none)", dimension(r.origin.x).UTF8String, dimension(r.origin.y).UTF8String,
               dimension(r.size.width).UTF8String, dimension(r.size.height).UTF8String, (long)r.scroll, (long)r.displayAlignment, (long)r.writingMode);
    else
        printf(" no region\n");
    NSInteger n = (NSInteger)c.text.length;
    for (NSInteger i = 0, end; i < n; i = end) {
        NSRange a[7];
        NSString *color = color_text([c textColorAtIndex:i range:&a[0]]), *back = color_text([c backgroundColorAtIndex:i range:&a[1]]);
        long weight = [c fontWeightAtIndex:i range:&a[2]], style = [c fontStyleAtIndex:i range:&a[3]], line = (long)[c decorationAtIndex:i range:&a[4]], combine = [c textCombineAtIndex:i range:&a[5]];
        AVCaptionRuby *ruby = [c rubyAtIndex:i range:&a[6]];
        end = n;
        for (int k = 0; k < 7; k++)
            if ((NSInteger)NSMaxRange(a[k]) > i)
                end = MIN(end, (NSInteger)NSMaxRange(a[k]));
        printf("      %ld-%ld color %s on %s weight %ld style %ld line %ld combine %ld%s%s\n", (long)i, (long)end, color.UTF8String, back.UTF8String, weight, style, line, combine,
               ruby ? " ruby " : "", ruby ? ruby.text.UTF8String : "");
    }
}

static void
show_error(NSError *e)
{
    NSError *under = e.userInfo[NSUnderlyingErrorKey];
    printf("  %s %ld %s %s %ld\n", e.domain.UTF8String, (long)e.code, [e.userInfo[@"AVErrorExceptionKey"] description].UTF8String ?: "", under.domain.UTF8String ?: "", (long)under.code);
}

/* A file's caption groups. */
static void
read_captions(NSURL *url)
{
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:url options:nil];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    NSArray<AVAssetTrack *> *tracks = asset.tracks;
#pragma clang diagnostic pop
    printf("  %lu tracks\n", tracks.count);
    for (AVAssetTrack *t in tracks) {
        FourCharCode type = t.formatDescriptions.count ? htonl(CMFormatDescriptionGetMediaSubType((__bridge CMFormatDescriptionRef)t.formatDescriptions[0])) : 0;
        printf("  track %s %.4s %s scale %d segments %lu\n", t.mediaType.UTF8String, (char *)&type, range_text(t.timeRange).UTF8String, t.naturalTimeScale, t.segments.count);
        AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:NULL];
        AVAssetReaderTrackOutput *output = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:t outputSettings:nil];
        AVAssetReaderOutputCaptionAdaptor *adaptor = [AVAssetReaderOutputCaptionAdaptor assetReaderOutputCaptionAdaptorWithAssetReaderTrackOutput:output];
        [reader addOutput:output];
        [reader startReading];
        AVCaptionGroup *g;
        while ((g = [adaptor nextCaptionGroup])) {
            printf("   group %s: %lu, %lu new\n", range_text(g.timeRange).UTF8String, g.captions.count, [adaptor captionsNotPresentInPreviousGroupsInCaptionGroup:g].count);
            for (AVCaption *c in g.captions)
                show_caption(c);
        }
        printf("   reader %ld\n", (long)reader.status);
        if (reader.error)
            show_error(reader.error);
    }
}

/* A track's samples, with their markers. */
static void
read_samples(NSURL *url)
{
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:url options:nil];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    AVAssetTrack *t = asset.tracks.firstObject;
#pragma clang diagnostic pop
    if (!t) {
        printf("  no track\n");
        return;
    }
    printf("  %s %s %s scale %d language %s %s size %g,%g enabled %d\n", time_text(asset.duration).UTF8String, t.mediaType.UTF8String, range_text(t.timeRange).UTF8String, t.naturalTimeScale,
           t.languageCode.UTF8String ?: "none", t.extendedLanguageTag.UTF8String ?: "none", t.naturalSize.width, t.naturalSize.height, t.enabled);
    for (AVAssetTrackSegment *s in t.segments)
        printf("   segment %d %s <- %s\n", s.empty, range_text(s.timeMapping.target).UTF8String, range_text(s.timeMapping.source).UTF8String);
    AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:NULL];
    AVAssetReaderTrackOutput *output = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:t outputSettings:nil];
    [reader addOutput:output];
    [reader startReading];
    CMSampleBufferRef b;
    while ((b = [output copyNextSampleBuffer])) {
        CMBlockBufferRef block = CMSampleBufferGetDataBuffer(b);
        NSMutableData *data = [NSMutableData dataWithLength:block ? CMBlockBufferGetDataLength(block) : 0];
        if (data.length)
            CMBlockBufferCopyDataBytes(block, 0, data.length, data.mutableBytes);
        printf("   %ld @%s +%s ", CMSampleBufferGetNumSamples(b), time_text(CMSampleBufferGetPresentationTimeStamp(b)).UTF8String, time_text(CMSampleBufferGetDuration(b)).UTF8String);
        for (NSUInteger i = 0; i < data.length; i++)
            printf("%02x", ((const uint8_t *)data.bytes)[i]);
        NSDictionary *notes = CFBridgingRelease(CMCopyDictionaryOfAttachments(NULL, b, kCMAttachmentMode_ShouldPropagate));
        for (NSString *key in [notes.allKeys sortedArrayUsingSelector:@selector(compare:)])
            printf(" %s", key.UTF8String);
        printf("\n");
        CFRelease(b);
    }
}

#pragma mark Making

static CMTime
seconds(double s)
{
    return CMTimeMake(llround(s * 30000), 30000);
}

static AVMutableCaption *
caption(NSString *text, double start, double duration)
{
    return [[AVMutableCaption alloc] initWithText:text timeRange:CMTimeRangeMake(seconds(start), seconds(duration))];
}

static AVMutableCaption *
placed(NSString *text, double start, double duration, AVCaptionRegion *region)
{
    AVMutableCaption *c = caption(text, start, duration);
    if (region)
        c.region = region;
    return c;
}

static AVMutableCaption *
painted(NSString *text, double start, double duration)
{
    AVMutableCaption *c = caption(text, start, duration);
    c.animation = AVCaptionAnimationCharacterReveal;
    return c;
}

static AVCaptionRegion *
region(double x, double y, double width, double height, AVCaptionUnitsType units, AVCaptionRegionScroll scroll)
{
    AVMutableCaptionRegion *r = [AVMutableCaptionRegion new];
    r.origin = AVCaptionPointMake(AVCaptionDimensionMake(x, units), AVCaptionDimensionMake(y, units));
    r.size = AVCaptionSizeMake(AVCaptionDimensionMake(width, width ? units : 0), AVCaptionDimensionMake(height, height ? units : 0));
    r.scroll = scroll;
    return r;
}

static AVCaptionRegion *
cell(double x, double y)
{
    return region(x, y, 0, 1, AVCaptionUnitsTypeCells, AVCaptionRegionScrollNone);
}

static AVCaptionGroup *
group(NSArray<AVCaption *> *captions, double start, double duration)
{
    return [[AVCaptionGroup alloc] initWithCaptions:captions timeRange:CMTimeRangeMake(seconds(start), seconds(duration))];
}

static CGColorRef
rgb(double r, double g, double b, double a)
{
    static CGColorSpaceRef space;
    if (!space)
        space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    return (CGColorRef)CFAutorelease(CGColorCreate(space, (CGFloat[]){r, g, b, a}));
}

/* A caption whose parts are styled: r red, k black, i italic, u underlined, b on blue, for each character. */
static AVMutableCaption *
styled(NSString *text, NSArray<NSString *> *styles)
{
    AVMutableCaption *c = caption(text, 1, 1);
    NSUInteger each = text.length / styles.count;
    for (NSUInteger k = 0; k < styles.count; k++) {
        NSRange r = NSMakeRange(k * each, each);
        for (const char *s = styles[k].UTF8String; *s; s++) {
            if (*s == 'r')
                [c setTextColor:rgb(1, 0, 0, 1) inRange:r];
            if (*s == 'k')
                [c setTextColor:rgb(0, 0, 0, 1) inRange:r];
            if (*s == 'i')
                [c setFontStyle:AVCaptionFontStyleItalic inRange:r];
            if (*s == 'u')
                [c setDecoration:AVCaptionDecorationUnderline inRange:r];
            if (*s == 'b')
                [c setBackgroundColor:rgb(0, 0, 1, 1) inRange:r];
        }
    }
    return c;
}

#pragma mark Writing

static NSURL *
new_file(NSString *name)
{
    NSURL *url = [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:name]];
    [NSFileManager.defaultManager removeItemAtURL:url error:NULL];
    return url;
}

static void
finish(AVAssetWriter *writer)
{
    if (writer.status == AVAssetWriterStatusWriting) {
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        [writer finishWritingWithCompletionHandler:^{ dispatch_semaphore_signal(done); }];
        dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    }
}

/* Captions and groups written; whether there is a file. */
static BOOL
write_captions(NSURL *url, AVFileType type, NSArray *captions, double session)
{
    AVAssetWriter *writer = [AVAssetWriter assetWriterWithURL:url fileType:type error:NULL];
    CMFormatDescriptionRef format = NULL;
    CMFormatDescriptionCreate(NULL, kCMMediaType_ClosedCaption, kCMClosedCaptionFormatType_CEA608, NULL, &format);
    AVAssetWriterInput *input = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeClosedCaption outputSettings:nil sourceFormatHint:format];
    CFRelease(format);
    AVAssetWriterInputCaptionAdaptor *adaptor = [AVAssetWriterInputCaptionAdaptor assetWriterInputCaptionAdaptorWithAssetWriterInput:input];
    [writer addInput:input];
    [writer startWriting];
    [writer startSessionAtSourceTime:seconds(session)];
    for (id c in captions) {
        while (!input.readyForMoreMediaData && writer.status == AVAssetWriterStatusWriting)
            usleep(200);
        @try {
            if ([c isKindOfClass:AVCaptionGroup.class])
                [adaptor appendCaptionGroup:c];
            else
                [adaptor appendCaption:c];
        } @catch (NSException *x) {
            printf("  %s: %s\n", x.name.UTF8String, x.reason.UTF8String);
        }
    }
    [input markAsFinished];
    finish(writer);
    if (writer.status == AVAssetWriterStatusCompleted)
        return YES;
    printf("  writer %ld\n", (long)writer.status);
    show_error(writer.error);
    return NO;
}

static void
write_scenarist(NSString *name, NSArray *captions)
{
    @autoreleasepool {
        printf("== %s\n", name.UTF8String);
        NSURL *url = new_file(@"w.scc");
        if (!write_captions(url, AVFileTypeSCC, captions, 0))
            return;
        NSString *text = [NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:NULL];
        for (NSString *line in [text componentsSeparatedByString:@"\r\n"])
            if (line.length)
                printf("  %s\n", line.UTF8String);
    }
}

static void
test_text(void)
{
    for (NSString *t in @[ @"abc", @"abcd", @"", @"The quick brown fox jumps over the lazy dog again", @"one\ntwo", @"a\r\nb", @" !\"#$%&'()*+,-./0123456789:;<=>?@AZ[\\]^_`az{|}~", @"a\u266Ab",
                           @"ab\u266Ab", @"a\u00E0b", @"\u266A\u266A", @"\u65E5", @"a\U0001F600b", @"e\u0301", @"a\tb", @"\u2013", @"\u2026", @"\u20AC" ])
        write_scenarist([@"text " stringByAppendingString:t], @[ caption(t, 2, 1) ]);
    NSString *others = @"\u00E9\u00E1\u00ED\u00F3\u00FA\u00E7\u00D1\u00F1\u00F7\u2588\u00AE\u00B0\u00BD\u00BF\u2122\u00A2\u00A3\u266A\u00E0\u00A0\u00E8\u00E2\u00EA\u00EE\u00F4\u00FB\u00C1\u00C9\u00D3\u00DA"
                        "\u00DC\u00FC\u2018\u00A1\u2019\u2014\u00A9\u2120\u2022\u201C\u201D\u00C0\u00C2\u00C7\u00C8\u00CA\u00CB\u00EB\u00CE\u00CF\u00EF\u00D4\u00D9\u00F9\u00DB\u00AB\u00BB\u00C3\u00E3\u00CD\u00CC"
                        "\u00EC\u00D2\u00F2\u00D5\u00F5\u00C4\u00E4\u00D6\u00F6\u00DF\u00A5\u00A4\u00A6\u00C5\u00E5\u00D8\u00F8\u250C\u2510\u2514\u2518";
    for (NSUInteger i = 0; i < others.length; i++)
        write_scenarist([@"character " stringByAppendingString:[others substringWithRange:NSMakeRange(i, 1)]], @[ caption([others substringWithRange:NSMakeRange(i, 1)], 1, 1) ]);
}

static void
test_looks(void)
{
    NSArray<NSString *> *all = @[ @"", @"i", @"u", @"iu", @"r", @"ri", @"ru", @"riu", @"k", @"ki", @"ku", @"kiu" ];
    for (NSString *a in all) {
        for (NSString *b in all)
            write_scenarist([NSString stringWithFormat:@"look '%@' to '%@'", a, b], @[ styled(@"abcdef", @[ a, b ]) ]);
        for (int x = 1; x < 8; x += 5) {
            AVMutableCaption *c = styled(@"abc", @[ a ]), *d = styled(@"abc", @[ [a stringByAppendingString:@"b"] ]);
            c.region = d.region = cell(x, 3);
            write_scenarist([NSString stringWithFormat:@"look '%@' at %d", a, x], @[ c ]);
            write_scenarist([NSString stringWithFormat:@"look '%@' on blue at %d", a, x], @[ d ]);
        }
    }
    write_scenarist(@"on blue later", @[ styled(@"abcdefghi", @[ @"", @"b", @"" ]) ]);
    for (int i = 0; i < 27; i++) {
        AVMutableCaption *c = caption(@"abc", 1, 1);
        [c setTextColor:rgb(i / 9 * .45, i / 3 % 3 * .45, i % 3 * .45, 1) inRange:NSMakeRange(0, 3)];
        write_scenarist([NSString stringWithFormat:@"color %d%d%d", i / 9, i / 3 % 3, i % 3], @[ c ]);
    }
    for (int i = 0; i < 10; i++) {
        double alpha = (double[]){0, .2, .25, .26, .5, .75, .8, .84, .86, 1}[i];
        AVMutableCaption *c = caption(@"abc", 1, 1);
        [c setBackgroundColor:rgb(0, 0, 1, alpha) inRange:NSMakeRange(0, 3)];
        write_scenarist([NSString stringWithFormat:@"alpha %g", alpha], @[ c ]);
    }
    for (int i = 0; i < 5; i++) {
        AVMutableCaption *c = placed(@"abc", 1, 1, cell(5, 10));
        c.textAlignment = i;
        write_scenarist([NSString stringWithFormat:@"alignment %d", i], @[ c ]);
    }
    for (int x = 1; x <= 32; x += 3)
        write_scenarist([NSString stringWithFormat:@"column %d", x], @[ placed(@"abc", 1, 1, cell(x, x % 15 + 1)) ]);
    write_scenarist(@"percent", @[ placed(@"abc", 1, 1, region(10, 20, 50, 10, AVCaptionUnitsTypePercent, 0)) ]);
    write_scenarist(@"bottom", @[ placed(@"abc", 1, 1, AVCaptionRegion.appleITTBottomRegion), caption(@"def", 3, 1) ]);
    write_scenarist(@"SubRip's", @[ placed(@"abc", 1, 1, AVCaptionRegion.subRipTextBottomRegion) ]);
}

static void
test_times(void)
{
    AVCaptionRegion *rolls = region(1, 14, 32, 2, AVCaptionUnitsTypeCells, AVCaptionRegionScrollRollUp), *three = region(1, 14, 32, 3, AVCaptionUnitsTypeCells, AVCaptionRegionScrollRollUp);
    write_scenarist(@"nothing", @[]);
    write_scenarist(@"no time", @[ caption(@"abc", 1, 0) ]);
    write_scenarist(@"no time between", @[ caption(@"abc", 1, 1), caption(@"def", 2, 0), caption(@"ghi", 3, 1) ]);
    write_scenarist(@"adjacent", @[ caption(@"abc", 1, 1), caption(@"def", 2, 1), caption(@"ghi", 3, 1), caption(@"jkl", 5, 1) ]);
    for (int gap = 1; gap < 10; gap++)
        write_scenarist([NSString stringWithFormat:@"%d seconds apart", gap], @[ caption(@"abc", 1, 1), caption(@"def", 2 + gap, 1) ]);
    for (int d = 1; d < 9; d++)
        for (NSNumber *gap in @[ @1, @2, @3, @5, @6, @10, @20, @40, @88, @92 ])
            write_scenarist([NSString stringWithFormat:@"%d frames, %@ apart", d, gap], @[ caption(@"abc", FRAMES(30), FRAMES(d)), caption(@"defghi", FRAMES(30 + d + gap.intValue), 1) ]);
    for (NSNumber *n in @[ @10, @30, @60, @120 ])
        write_scenarist([NSString stringWithFormat:@"%@ characters", n], @[ caption(@"abc", 1, 1), caption([@"" stringByPaddingToLength:n.unsignedIntegerValue withString:@"defg" startingAtIndex:0], 3, 1) ]);
    for (int f = 0; f < 6; f++)
        write_scenarist([NSString stringWithFormat:@"at frame %d", f], @[ caption(@"abc", FRAMES(f), 1) ]);
    for (NSNumber *t in @[ @100, @3600, @90000 ])
        write_scenarist([NSString stringWithFormat:@"at %@ s", t], @[ caption(@"abc", t.doubleValue, 1) ]);
    write_scenarist(@"too late", @[ caption(@"abcdefghijklmnop", FRAMES(0), FRAMES(3)), caption(@"def", FRAMES(5), FRAMES(20)) ]);
    write_scenarist(@"same time", @[ caption(@"abc", 1, 2), placed(@"def", 1, 2, cell(1, 5)) ]);
    write_scenarist(@"overlapping", @[ caption(@"abc", 1, 2), placed(@"def", 2, 2, cell(1, 5)) ]);
    write_scenarist(@"one inside", @[ caption(@"abc", 1, 5), placed(@"def", 2, 1, cell(1, 5)), caption(@"ghi", 7, 1) ]);
    write_scenarist(@"backwards", @[ caption(@"abc", 3, 1), caption(@"def", 1, 1) ]);
    write_scenarist(@"rolling", @[ placed(@"abc", 1, 1, rolls), placed(@"def", 2, 1, rolls), placed(@"ghi", 4, 1, rolls) ]);
    write_scenarist(@"rolling more", @[ placed(@"abc", 1, 1, rolls), placed(@"def", 2, 1, three), caption(@"ghi", 3, 1) ]);
    write_scenarist(@"rolling over", @[ placed(@"abc", 1, 2, rolls), placed(@"def", 2, 2, rolls) ]);
    write_scenarist(@"painted", @[ painted(@"abc", 1, 1), painted(@"defghi", 2, 1), painted(@"jkl", 4, 1) ]);
    write_scenarist(@"every kind", @[ caption(@"abc", 1, 1), painted(@"def", 2, 1), painted(@"ghi", 3, 1), placed(@"jkl", 4, 1, rolls), caption(@"mno", 5, 1) ]);
    write_scenarist(@"two kinds at once", @[ placed(@"abc", 1, 1, rolls), caption(@"def", 1, 1) ]);
    for (int k = 0; k < 4; k++)
        for (int d = 1; d < 9; d += 3)
            for (NSNumber *gap in @[ @0, @1, @2, @3, @4, @5, @7, @40 ]) {
                AVMutableCaption *a = placed(@"abc", FRAMES(30), FRAMES(d), k == 2 ? rolls : nil), *b = placed(@"def", FRAMES(30 + d + gap.intValue), 1, k % 2 ? nil : rolls);
                a.animation = k == 3;
                b.animation = k % 2;
                write_scenarist([NSString stringWithFormat:@"%s, %d frames, %@ apart", (const char *[]){"pop, roll", "pop, paint", "roll, roll", "paint, paint"}[k], d, gap], @[ a, b ]);
            }
}

static void
test_groups(void)
{
    AVCaption *a = caption(@"abc", 1, 3), *b = placed(@"def", 2, 2, cell(1, 5));
    write_scenarist(@"groups", @[ group(@[ caption(@"abc", 1, 1) ], 1, 1), group(@[], 2, 1), group(@[ placed(@"def", 3, 1, cell(1, 1)), placed(@"ghi", 3, 1, cell(1, 3)) ], 3, 1) ]);
    write_scenarist(@"groups that go on", @[ group(@[ a ], 1, 1), group(@[ a, b ], 2, 1), group(@[ a, b ], 3, 1) ]);
    write_scenarist(@"groups with a gap", @[ group(@[ caption(@"abc", 1, 1) ], 1, 1), group(@[ caption(@"def", 3, 1) ], 3, 1) ]);
    write_scenarist(@"a group and a caption", @[ group(@[ caption(@"abc", 1, 1) ], 1, 1), caption(@"def", 2, 1) ]);
    write_scenarist(@"a group and a caption in it", @[ group(@[ caption(@"abc", 1, 1) ], 1, 1), caption(@"def", 1.5, 1) ]);
    write_scenarist(@"a caption and a group in it", @[ caption(@"abc", 1, 3), group(@[ caption(@"def", 2, 1) ], 2, 1) ]);
    write_scenarist(@"a group after its caption's start", @[ group(@[ caption(@"def", 1, 2) ], 2, 1) ]);
}

#pragma mark Other files

static void
test_files(void)
{
    AVCaptionRegion *rolls = region(1, 14, 32, 2, AVCaptionUnitsTypeCells, AVCaptionRegionScrollRollUp);
    NSDictionary<NSString *, NSArray *> *cases = @{
        @"0 one" : @[ @0, @[ caption(@"abc", 1, 1) ] ],
        @"1 adjacent" : @[ @0, @[ caption(@"abc", 1, 1), caption(@"def", 2, 1), caption(@"ghi", 3, 1) ] ],
        @"2 at 0" : @[ @0, @[ caption(@"abc", 0, 1) ] ],
        @"3 session at 1" : @[ @1, @[ caption(@"abc", 2, 1) ] ],
        @"4 before the session" : @[ @1, @[ caption(@"abc", .5, 1) ] ],
        @"5 rolling" : @[ @0, @[ placed(@"abc", FRAMES(30), FRAMES(30), rolls), placed(@"def", FRAMES(60), FRAMES(30), rolls) ] ],
    };
    for (NSString *name in [cases.allKeys sortedArrayUsingSelector:@selector(compare:)])
        for (AVFileType type in @[ AVFileTypeQuickTimeMovie, AVFileTypeSCC ]) {
            printf("== %s %s\n", type.UTF8String, name.UTF8String);
            NSURL *url = new_file(type == AVFileTypeSCC ? @"f.scc" : @"f.mov");
            if (!write_captions(url, type, cases[name][1], [cases[name][0] doubleValue]))
                continue;
            read_samples(url);
            read_captions(url);
        }

    for (AVMediaType media in @[ AVMediaTypeAudio, AVMediaTypeVideo, AVMediaTypeText, AVMediaTypeClosedCaption, AVMediaTypeSubtitle, AVMediaTypeMetadata ])
        TRY([@"writer's for " stringByAppendingString:media].UTF8String,
            [AVAssetWriterInputCaptionAdaptor assetWriterInputCaptionAdaptorWithAssetWriterInput:[AVAssetWriterInput assetWriterInputWithMediaType:media outputSettings:nil]]);
    AVAssetWriter *writer = [AVAssetWriter assetWriterWithURL:new_file(@"t.scc") fileType:AVFileTypeSCC error:NULL];
    printf("Scenarist media: %s\n", [writer.availableMediaTypes componentsJoinedByString:@" "].UTF8String);
    struct { AVMediaType media; CMMediaType type; FourCharCode sub; } inputs[] = {
        {AVMediaTypeClosedCaption, 'clcp', 'c608'}, {AVMediaTypeClosedCaption, 'clcp', 'c708'}, {AVMediaTypeClosedCaption, 0, 0}, {AVMediaTypeText, 'text', 'wvtt'}, {AVMediaTypeText, 0, 0},
    };
    for (size_t i = 0; i < sizeof inputs / sizeof *inputs; i++) {
        CMFormatDescriptionRef format = NULL;
        if (inputs[i].type)
            CMFormatDescriptionCreate(NULL, inputs[i].type, inputs[i].sub, NULL, &format);
        printf("Scenarist takes %zu: %d\n", i, [writer canAddInput:[AVAssetWriterInput assetWriterInputWithMediaType:inputs[i].media outputSettings:nil sourceFormatHint:format]]);
        if (format)
            CFRelease(format);
    }
}

static void
test_reading(void)
{
    for (size_t i = 0; i < sizeof SccCases / sizeof *SccCases; i++)
        @autoreleasepool {
            printf("== Scenarist %s\n", SccCases[i].name);
            NSURL *url = new_file([NSString stringWithFormat:@"r%zu.scc", i]);
            [[NSData dataWithBytes:SccCases[i].text length:strlen(SccCases[i].text)] writeToURL:url atomically:NO];
            read_captions(url);
        }
}

static NSData *
box(const char *type, NSData *data)
{
    uint32_t size = htonl(8 + data.length);
    NSMutableData *b = [NSMutableData dataWithBytes:&size length:4];
    [b appendBytes:type length:4];
    [b appendData:data];
    return b;
}

static NSData *
joined(NSArray<NSData *> *parts)
{
    NSMutableData *all = [NSMutableData data];
    for (NSData *d in parts)
        [all appendData:d];
    return all;
}

static NSData *
cue(NSString *identifier, NSString *settings, NSString *payload)
{
    NSMutableArray *parts = [NSMutableArray array];
    if (identifier)
        [parts addObject:box("iden", [identifier dataUsingEncoding:NSUTF8StringEncoding])];
    if (settings)
        [parts addObject:box("sttg", [settings dataUsingEncoding:NSUTF8StringEncoding])];
    if (payload)
        [parts addObject:box("payl", [payload dataUsingEncoding:NSUTF8StringEncoding])];
    return box("vttc", joined(parts));
}

static NSString *header = @"WEBVTT";

/* Samples of a second each. */
static void
read_cues(NSString *name, NSArray<NSData *> *samples)
{
    @autoreleasepool {
        printf("== WebVTT %s\n", name.UTF8String);
        NSURL *url = new_file(@"v.mp4");
        CMFormatDescriptionRef format = NULL;
        NSDictionary *atoms = @{@"SampleDescriptionExtensionAtoms" : @{@"vttC" : [header dataUsingEncoding:NSUTF8StringEncoding]}};
        CMFormatDescriptionCreate(NULL, kCMMediaType_Text, kCMSubtitleFormatType_WebVTT, (__bridge CFDictionaryRef)atoms, &format);
        AVAssetWriter *writer = [AVAssetWriter assetWriterWithURL:url fileType:AVFileTypeMPEG4 error:NULL];
        AVAssetWriterInput *input = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeText outputSettings:nil sourceFormatHint:format];
        [writer addInput:input];
        [writer startWriting];
        [writer startSessionAtSourceTime:kCMTimeZero];
        int64_t at = 0;
        for (NSData *d in samples) {
            CMBlockBufferRef block = NULL;
            CMSampleBufferRef sample = NULL;
            CMSampleTimingInfo timing = {CMTimeMake(600, 600), CMTimeMake(600 * at++, 600), kCMTimeInvalid};
            size_t size = d.length;
            if (size)
                CMBlockBufferCreateWithMemoryBlock(NULL, NULL, size, NULL, NULL, 0, size, kCMBlockBufferAssureMemoryNowFlag, &block);
            else
                CMBlockBufferCreateEmpty(NULL, 1, 0, &block);
            if (size)
                CMBlockBufferReplaceDataBytes(d.bytes, block, 0, size);
            CMSampleBufferCreate(NULL, block, true, NULL, NULL, format, 1, 1, &timing, 1, &size, &sample);
            while (!input.readyForMoreMediaData && writer.status == AVAssetWriterStatusWriting)
                usleep(200);
            [input appendSampleBuffer:sample];
            CFRelease(sample);
            CFRelease(block);
        }
        CFRelease(format);
        [input markAsFinished];
        finish(writer);
        if (writer.error)
            show_error(writer.error);
        else
            read_captions(url);
    }
}

static void
test_webvtt(void)
{
    NSData *nothing = box("vtte", NSData.data);
    read_cues(@"plain", @[ cue(nil, nil, @"abc") ]);
    read_cues(@"empty settings", @[ cue(@"x", @"", @"abc") ]);
    read_cues(@"no payload", @[ cue(@"x", nil, nil) ]);
    read_cues(@"nothing", @[ nothing ]);
    /* (vertical text's region raises when it is asked for its writing mode on macOS) */
    for (NSString *s in @[ @"line:0", @"line:-3", @"line:10%", @"line:50%,center", @"line:84.66%", @"line:120%", @"position:20%", @"position:20%,line-left", @"position:80%,line-right align:left", @"size:50%",
                           @"align:start", @"align:center", @"align:end", @"align:left", @"align:right", @"align:middle", @"line:80% size:40% position:30% align:start", @"line:80% size:40% position:90% align:end",
                           @"region:fred", @"bogus:1" ])
        read_cues(s, @[ cue(nil, s, @"abc") ]);
    for (NSString *t in @[ @"a<b>b</b>c", @"<b><i>x</i>y</b>z", @"<i>x", @"</b>x", @"<c>x</c>", @"<c.red>x</c>", @"<c.white>x</c>", @"<c.lime>x</c>", @"<c.cyan>x</c>", @"<c.yellow>x</c>", @"<c.magenta>x</c>",
                           @"<c.blue>x</c>", @"<c.black>x</c>", @"<c.green>x</c>", @"<c.bg_red>x</c>", @"<c.yellow.bg_blue.other>x</c>y", @"<b.red>x</b>", @"<v Fred>hi</v>", @"<v.loud Fred>hi",
                           @"<lang en>x</lang>", @"<ruby>base<rt>top</rt></ruby>z", @"<ruby>a<rt>1</rt>b<rt>2</rt></ruby>", @"a<00:00:00.500>b", @"&amp;&lt;&gt;&nbsp;&lrm;&rlm;&quot;&#65;&bogus; &",
                           @"a<x>b</x>c", @"a < b", @"a\r\nb", @"a\n\nb", @"  a  ", @"<u>a</u>", @"<b></b>", @"<c.red>a<c.blue>b</c>c</c>" ])
        read_cues(t, @[ cue(nil, nil, t) ]);
    read_cues(@"two cues", @[ joined(@[ cue(@"1", nil, @"abc"), cue(@"2", @"line:0", @"def") ]), nothing ]);
    read_cues(@"one twice", @[ cue(@"1", nil, @"abc"), cue(@"1", nil, @"abc"), nothing ]);
    read_cues(@"overlapping", @[ cue(@"1", nil, @"abc"), joined(@[ cue(@"1", nil, @"abc"), cue(@"2", nil, @"def") ]), cue(@"2", nil, @"def"), nothing ]);
    read_cues(@"an empty sample", @[ cue(nil, nil, @"a"), NSData.data, cue(nil, nil, @"b") ]);
}

/* Style sheets in the file's header, and a cue's text: what each character looks like. (macOS doesn't take
 * lines that end in CR LF, nor beige for what it is.) */
static NSString *const sheets[][2] = {
    {@"::cue { color: red; }", @"ab<b>c</b>"},
    {@"::cue{color:red}", @"ab"},
    {@"::cue { color: #0f0 }", @"ab"},
    {@"::cue { color: #00ff7f }", @"ab"},
    {@"::cue { color: #00ff7f80 }", @"ab"},
    {@"::cue { color: rgb(255,0,127) }", @"ab"},
    {@"::cue { color: rgba(255,0,0,0.5) }", @"ab"},
    {@"::cue { color: rgb(100%,0%,50%) }", @"ab"},
    {@"::cue { color: hsl(120,100%,50%) }", @"ab"},
    {@"::cue { color: papayawhip }", @"ab"},
    {@"::cue { color: green }", @"ab"},
    {@"::cue { color: RED }", @"ab"},
    {@"::cue { COLOR: red }", @"ab"},
    {@"::cue { color: transparent }", @"ab"},
    {@"::cue { background-color: blue }", @"ab"},
    {@"::cue { background: blue }", @"ab"},
    {@"::cue { background: url(x) blue }", @"ab"},
    {@"::cue { font-weight: bold }", @"ab"},
    {@"::cue { font-weight: 700 }", @"ab"},
    {@"::cue { font-weight: 600 }", @"ab"},
    {@"::cue { font-weight: normal }", @"<b>ab</b>"},
    {@"::cue { font-style: italic }", @"ab"},
    {@"::cue { font-style: oblique }", @"ab"},
    {@"::cue { text-decoration: underline }", @"ab"},
    {@"::cue { text-decoration: line-through }", @"ab"},
    {@"::cue { text-decoration-line: underline }", @"ab"},
    {@"::cue { font: italic bold 12px serif }", @"ab"},
    {@"::cue { color: red !important; color: blue }", @"ab"},
    {@"::cue { color: red; color: blue }", @"ab"},
    {@"::cue { color: red } ::cue { color: blue }", @"ab"},
    {@"::cue { color: red }\n::cue { background-color: blue }", @"ab"},
    {@"::cue { color: red;; background-color: blue }", @"ab"},
    {@"::cue { bogus; color: red }", @"ab"},
    {@"::cue { bogus: 1; color: red }", @"ab"},
    {@"::cue { color: bogus }", @"ab"},
    {@"/* c */ ::cue { /* d */ color: red /* e */ }", @"ab"},
    {@"::cue(b) { color: red }", @"a<b>b</b>c"},
    {@"::cue(i) { color: red }", @"a<i>b</i>c"},
    {@"::cue(u) { color: red }", @"a<u>b</u>c"},
    {@"::cue(c) { color: red }", @"a<c>b</c>c"},
    {@"::cue(v) { color: red }", @"a<v Fred>b</v>c"},
    {@"::cue(v[voice=\"Fred\"]) { color: red }", @"a<v Fred>b</v>c<v Joe>d</v>"},
    {@"::cue(v[voice=Fred]) { color: red }", @"a<v Fred>b</v>c"},
    {@"::cue([voice=\"Fred\"]) { color: red }", @"a<v Fred>b</v>c"},
    {@"::cue(lang) { color: red }", @"a<lang en>b</lang>c"},
    {@"::cue([lang=\"en\"]) { color: red }", @"a<lang en>b</lang>c"},
    {@"::cue(:lang(en)) { color: red }", @"a<lang en>b</lang>c"},
    {@"::cue(ruby) { color: red }", @"a<ruby>b<rt>x</rt></ruby>c"},
    {@"::cue(rt) { color: red }", @"a<ruby>b<rt>x</rt></ruby>c"},
    {@"::cue(.x) { color: red }", @"a<c.x>b</c>c<b.x>d</b>"},
    {@"::cue(c.x) { color: red }", @"a<c.x>b</c>c<b.x>d</b>"},
    {@"::cue(.x.y) { color: red }", @"a<c.x>b</c>c<b.y.x>d</b>"},
    {@"::cue(#one) { color: red }", @"ab"},
    {@"::cue(#two) { color: red }", @"ab"},
    {@"::cue(b, i) { color: red }", @"a<b>b</b>c<i>d</i>"},
    {@"::cue(b), ::cue(i) { color: red }", @"a<b>b</b>c<i>d</i>"},
    {@"::cue(b i) { color: red }", @"a<b>b<i>d</i></b>c<i>e</i>"},
    {@"::cue(b > i) { color: red }", @"a<b>b<i>d</i></b>c<i>e</i>"},
    {@"::cue(*) { color: red }", @"a<b>b</b>c"},
    {@"::cue(B) { color: red }", @"a<b>b</b>c"},
    {@"::cue( b ) { color: red }", @"a<b>b</b>c"},
    {@"::cue() { color: red }", @"a<b>b</b>c"},
    {@"::cue(b) { color: red } ::cue(.x) { color: blue }", @"<b.x>ab</b>"},
    {@"::cue(.x) { color: blue } ::cue(b) { color: red }", @"<b.x>ab</b>"},
    {@"::cue(b) { color: red } ::cue(i) { color: blue }", @"<b>a<i>b</i></b><i>c<b>d</b></i>"},
    {@"::cue(b) { font-weight: normal }", @"a<b>b</b>"},
    {@"::cue(b) { font-style: italic }", @"a<b>b</b>"},
    {@"::cue(.red) { color: blue }", @"a<c.red>b</c>"},
    {@"::cue { color: blue }", @"a<c.red>b</c>"},
    {@"::cue(c) { color: blue }", @"a<c.red>b</c>"},
    {@"video::cue { color: red }", @"ab"},
    {@"*::cue { color: red }", @"ab"},
    {@"p { color: red }", @"ab"},
    {@"::cue-region { color: red }", @"ab"},
    {@"::cue(b)::x { color: red }", @"<b>ab</b>"},
    {@"@import \"x\"; ::cue { color: red }", @"ab"},
    {@"::cue { color: red", @"ab"},
    {@"::cue { text-align: left }", @"ab"},
    {@"::cue { opacity: 0.5 }", @"ab"},
    {@"::cue { visibility: hidden }", @"ab"},
    {@"::cue { line-height: 2; white-space: pre }", @"ab"},
    {@"::cue { text-shadow: 1px 1px red; outline: 1px red }", @"ab"},
    {@"::cue { text-combine-upright: all }", @"ab"},
    {@"::cue { font-size: 200%; font-family: serif }", @"ab"},
    {@"WEBVTT\nSTYLE\n::cue { color: red }\n", @"ab"},
    {@"WEBVTT\n\nSTYLE\n::cue { color: red }\n\nSTYLE\n::cue(b) { color: blue }\n", @"a<b>b</b>"},
    {@"WEBVTT\n\nSTYLE\n\n::cue { color: red }\n", @"ab"},
    {@"WEBVTT\n\nNOTE x\n\nSTYLE\n::cue { color: red }\n", @"ab"},
    {@"WEBVTT - title\nx: y\n\nSTYLE \n::cue { color: red }\n", @"ab"},
    {@"WEBVTT\n\nSTYLE x\n::cue { color: red }\n", @"ab"},
    {@"WEBVTT\n\nstyle\n::cue { color: red }\n", @"ab"},
    {@"WEBVTT\n\nREGION\nid:a\n\nSTYLE\n::cue { color: red }\n", @"ab"},
    {@"WEBVTT\n\nSTYLE\n::cue {\n color: red;\n background-color: rgba(0,0,0,0.5);\n}\n::cue(b) {\n color: blue;\n}\n", @"a<b>b</b>"},
    {@"::cue { color: red !important }", @"ab"},
    {@"::cue(b) { background-color: blue }", @"a<b>b</b>"},
    {@"::cue(b) { background: blue }", @"a<b>b</b>"},
    {@"::cue(.x) { background-color: rgba(0,0,255,0.5) }", @"a<c.x>b</c>"},
    {@"::cue(.x) { background-color: lime; color: red }", @"a<c.x>b</c>"},
    {@"::cue(.bg_red) { background-color: lime }", @"a<c.bg_red>b</c>"},
    {@"::cue(b) { color: red } ::cue(b) { color: blue; font-style: italic }", @"a<b>b</b>"},
    {@"::cue(b) { color: red }\n::cue(b) { font-style: italic }", @"a<b>b</b>"},
    {@"::cue { font-weight: normal }", @"ab"},
    {@"::cue { font-style: normal }", @"ab<i>c</i>"},
    {@"::cue { font-weight: bolder }", @"ab"},
    {@"::cue { font-weight: lighter }", @"ab"},
    {@"::cue { font-weight: BOLD }", @"ab"},
    {@"::cue(i) { font-style: normal }", @"ab<i>c</i>"},
    {@"::cue(u) { text-decoration: none }", @"ab<u>c</u>"},
    {@"::cue { text-decoration: none }", @"ab"},
    {@"::cue { text-decoration: overline }", @"ab"},
    {@"::cue { text-decoration: underline overline }", @"ab"},
    {@"::cue(b) { text-decoration: underline }", @"a<b>b</b>"},
    {@"::cue(b) { color: red }", @"<b>a<c.lime>b</c></b><c.lime>c<b>d</b></c>"},
    {@"::cue(.x) { color: red }", @"<b>a<c.x>b</c></b><c.x>c<b>d</b></c>"},
    {@"::cue(.x) { color: red } ::cue(b) { color: blue }", @"<b>a<c.x>b</c></b><c.x>c<b>d</b></c>"},
    {@"::cue(.x) { color: red } ::cue(.y) { color: blue }", @"<c.x.y>a</c><c.y.x>b</c><c.x><c.y>c</c></c>"},
    {@"::cue(.X) { color: red }", @"<c.x>a</c>"},
    {@"::cue(:lang(en)) { color: red }", @"a<lang en-US>b</lang>c<lang fr>d</lang>"},
    {@"::cue(:lang(en-US)) { color: red }", @"a<lang en-US>b</lang>c<lang en>d</lang>"},
    {@"::cue(:lang(EN)) { color: red }", @"a<lang en>b</lang>c"},
    {@"::cue(:lang(\"en\")) { color: red }", @"a<lang en>b</lang>c"},
    {@"::cue(:past) { color: red }", @"a<00:00:01.000>b"},
    {@"::cue(:future) { color: red }", @"a<00:00:01.000>b"},
    {@"::cue(v) { color: red }", @"a<v.loud Fred>b</v>c<v>d</v>"},
    {@"::cue(.loud) { color: red }", @"a<v.loud Fred>b</v>c"},
    {@"::cue(.x) { color: red }", @"a<i.x>b</i><u.x>c</u><lang.x en>d</lang><v.x F>e</v>"},
    {@"::cue(b){color:red}", @"a<b.z>b</b>"},
    {@"::cue { color:red } junk ::cue(b) { color: blue }", @"a<b>b</b>"},
    {@"junk ::cue { color:red }", @"a"},
    {@"::cue { color:red }}  ::cue(b) { color: blue }", @"a<b>b</b>"},
    {@"::cue { color: { red } } ::cue(b) { color: blue }", @"a<b>b</b>"},
    {@"::cue { color red; font-style: italic }", @"ab"},
    {@"::cue { font-style: italic; color red }", @"ab"},
    {@"::cue { font-style: italic; color red; font-weight: bold }", @"ab"},
    {@"::cue { : red; font-style: italic }", @"ab"},
    {@"::cue { color: ; font-style: italic }", @"ab"},
    {@"::cue { color: rgb( 255 , 0 , 0 ) }", @"ab"},
    {@"::cue { color: rgb(255 0 0) }", @"ab"},
    {@"::cue { color: rgb(300,-1,0) }", @"ab"},
    {@"::cue { color: rgb(255,0,0,0.5) }", @"ab"},
    {@"::cue { color: rgba(255,0,0) }", @"ab"},
    {@"::cue { color: rgba(255,0,0,50%) }", @"ab"},
    {@"::cue { color: rgba(255,0,0,2) }", @"ab"},
    {@"::cue { color: RGB(255,0,0) }", @"ab"},
    {@"::cue { color: rgb(1.5,2.7,100) }", @"ab"},
    {@"::cue { color: #00FF7F }", @"ab"},
    {@"::cue { color: #00ff7 }", @"ab"},
    {@"::cue { color: #00ff7g }", @"ab"},
    {@"::cue { color: 00ff7f }", @"ab"},
    {@"::cue { color: \"red\" }", @"ab"},
    {@"::cue { color: red blue }", @"ab"},
    {@"::cue { color: grey }", @"ab"},
    {@"::cue { color: gray }", @"ab"},
    {@"::cue { color: rebeccapurple }", @"ab"},
    {@"::cue { color: orange }", @"ab"},
    {@"::cue { color: currentcolor }", @"ab"},
    {@"::cue\n{\ncolor\n:\nred\n}", @"ab"},
    {@"::cue /* x */ { color: red }", @"ab"},
    {@"::cue { color: /* x */ red }", @"ab"},
    {@"::cue(/**/b) { color: red }", @"<b>ab</b>"},
    {@":cue { color: red }", @"ab"},
    {@"::CUE { color: red }", @"ab"},
    {@"::cue (b) { color: red }", @"<b>ab</b>"},
    {@":: cue { color: red }", @"ab"},
    {@"WEBVTT\n\n STYLE\n::cue { color: red }\n", @"ab"},
    {@"WEBVTT\n\nSTYLE\t\n::cue { color: red }\n", @"ab"},
    {@"WEBVTT\n\nNOTE\nSTYLE\n::cue { color: red }\n", @"ab"},
    {@"WEBVTT\n\nREGION\nSTYLE\n::cue { color: red }\n", @"ab"},
    {@"WEBVTT\n\nSTYLE\n::cue { color: red;\n\nfont-style: italic }\n", @"ab"},
    {@"WEBVTT\n\nSTYLE\nSTYLE\n::cue { color: red }\n", @"ab"},
    {@"WEBVTT\n\nSTYLE\n::cue { color: red }\n\nSTYLE\n::cue { color: blue; font-style: italic }\n", @"ab"},
    {@"WEBVTT STYLE\n::cue { color: red }\n", @"ab"},
    {@"STYLE\n::cue { color: red }\n", @"ab"},
    {@"WEBVTT\n\nx\n00:00.000 --> 00:01.000\nabc\n\nSTYLE\n::cue { color: red }\n", @"ab"},
    {@"WEBVTT\n\nSTYLE\n::cue { color: red } -->\n", @"ab"},
    {@"WEBVTT\n\nSTYLE\n::cue { color: red }", @"ab"},
    {@"WEBVTT\n\nSTYLE\n::cue { color: red }::cue(b) { color:blue }::cue(i){color:lime}", @"a<b>b</b><i>c</i>"},
    {@"::cue( b) { color: red }", @"<b>ab</b>"},
    {@"::cue(b ) { color: red }", @"<b>ab</b>"},
    {@"::cue { color red } ::cue(b) { color: blue }", @"a<b>b</b>"},
    {@"::cue(.x) { color: blue }", @"<b.red>a</b><v.red F>b</v><lang.bg_red en>c</lang><i.x>d</i>"},
    {@"::cue(.x) { color: blue }", @"<c.x.red>a</c><c.red.x>b</c>"},
    {@"::cue { color: rgb( 1 , 2 , 3 ) }", @"a"},
    {@"::cue { color: rgb (1,2,3) }", @"a"},
    {@"::cue { color: rgba(1,2,3,.5) }", @"a"},
    {@"::cue { color: rgba(1,2,3,1) }", @"a"},
    {@"::cue { color: rgba(1,2,3,1.0) }", @"a"},
    {@"::cue { color: rgba(1,2,3,0) }", @"a"},
    {@"::cue { color: rgba( 1 , 2 , 3 , 0.25 ) }", @"a"},
    {@"::cue { color: rgba(1,2,3,-0.5) }", @"a"},
    {@"::cue { color: rgba(1,2,3,1e-1) }", @"a"},
    {@"::cue { color: rgb(1,2,) }", @"a"},
    {@"::cue { color: rgb(1,2,3 }", @"a"},
    {@"::cue { color: rgb(+1,02,3) }", @"a"},
    {@"::cue { color: #123456 ; }", @"a"},
    {@"::cue { color: # 123456 }", @"a"},
    {@"::cue { font-weight : bold }", @"a"},
    {@"::cue { font-weight: \"bold\" }", @"a"},
    {@"::cue { color: red; color: bogus }", @"a"},
    {@"::cue(b) { color: bogus }::cue(b) { color: red }", @"<b>a</b>"},
    {@"::cue{}::cue(b){color:red}", @"<b>a</b>"},
    {@"::cue(.a-b_1) { color: red }", @"<c.a-b_1>a</c>"},
    {@"::cue(.é) { color: red }", @"<c.é>a</c>"},
    {@"::cue(.) { color: red }", @"<c>a</c>"},
    {@"::cue(c) { color: red }", @"<c>a</c>"},
    {@"::cue(:lang()) { color: red }", @"<lang>a</lang>"},
    {@"::cue(:lang( en )) { color: red }", @"<lang en>a</lang>"},
    {@"::cue(.x) { font-weight: bold; font-style: italic; text-decoration: underline }", @"<c.x>a</c>b"},
    {@"::cue(.x) { font-weight: normal }", @"<b><c.x>b</c></b>"},
    {@"::cue(b) { text-combine-upright: digits 2 }", @"a<b>12</b>"},
    {@"::cue { text-combine-upright: digits }", @"12"},
    {@"::cue { text-decoration: UNDERLINE }", @"a"},
    {@"::cue { color: red; } /* x", @"a"},
    {@"::cue { /* ; color: red */ font-style: italic }", @"a"},
    {@"/* ::cue { color: red } */ ::cue { font-style: italic }", @"a"},
    {@"::cue { color: re/**/d }", @"a"},
    {@"::cue { color: red } <!-- x --> ::cue(b) { color: blue }", @"<b>a</b>"},
    {@"::cue { color: red\\;blue }", @"a"},
    {@"::cue { font-family: \"a;b\"; color: red }", @"a"},
    {@"::cue { font-family: \"a}b\"; color: red }", @"a"},
    {@"::cue { a: b: c; color: red }", @"a"},
    {@"::cue { color: { red }; font-style: italic }", @"a"},
    {@"WEBVTT\n\nSTYLE\t\n::cue{color:red}\n", @"ab"},
    {@"::cue{}", @"a<lang.red en>b</lang><i.red>c</i><u.red>d</u><ruby.red>e<rt>f</rt></ruby><lang.bg_red en>g</lang><b.bg_red>h</b><v.bg_red x>i</v><i.bg_red>j</i><x.red>k</x>"},
    {@"::cue(){color:red}", @"a<b>b</b>c<c>d</c><c.>e</c><c.x>f</c><lang>g</lang><lang en>h</lang>"},
};
static const char named[] =
    "aliceblue antiquewhite aqua aquamarine azure bisque black blanchedalmond blue blueviolet brown burlywood cadetblue "
    "chartreuse chocolate coral cornflowerblue cornsilk crimson cyan darkblue darkcyan darkgoldenrod darkgray darkgreen "
    "darkgrey darkkhaki darkmagenta darkolivegreen darkorange darkorchid darkred darksalmon darkseagreen darkslateblue "
    "darkslategray darkslategrey darkturquoise darkviolet deeppink deepskyblue dimgray dimgrey dodgerblue firebrick "
    "floralwhite forestgreen fuchsia gainsboro ghostwhite gold goldenrod gray green greenyellow grey honeydew hotpink "
    "indianred indigo ivory khaki lavender lavenderblush lawngreen lemonchiffon lightblue lightcoral lightcyan "
    "lightgoldenrodyellow lightgray lightgreen lightgrey lightpink lightsalmon lightseagreen lightskyblue lightslategray "
    "lightslategrey lightsteelblue lightyellow lime limegreen linen magenta maroon mediumaquamarine mediumblue mediumorchid "
    "mediumpurple mediumseagreen mediumslateblue mediumspringgreen mediumturquoise mediumvioletred midnightblue mintcream "
    "mistyrose moccasin navajowhite navy oldlace olive olivedrab orange orangered orchid palegoldenrod palegreen "
    "paleturquoise palevioletred papayawhip peachpuff peru pink plum powderblue purple rebeccapurple red rosybrown royalblue "
    "saddlebrown salmon sandybrown seagreen seashell sienna silver skyblue slateblue slategray slategrey snow springgreen "
    "steelblue tan teal thistle tomato turquoise violet wheat white whitesmoke yellow yellowgreen";

static void
test_styles(void)
{
    for (size_t i = 0; i < sizeof sheets / sizeof *sheets; i++) {
        NSString *sheet = sheets[i][0];
        header = [sheet hasPrefix:@"WEBVTT"] || [sheet hasPrefix:@"STYLE"] ? sheet : [NSString stringWithFormat:@"WEBVTT\n\nSTYLE\n%@\n", sheet];
        read_cues([NSString stringWithFormat:@"%@ | %@", sheet, sheets[i][1]], @[ cue(@"one", nil, sheets[i][1]) ]);
    }
    for (NSString *name in [@(named) componentsSeparatedByString:@" "]) {
        header = [NSString stringWithFormat:@"WEBVTT\n\nSTYLE\n::cue { color: %@ }\n", name];
        read_cues(name, @[ cue(nil, nil, @"a") ]);
    }
    header = @"WEBVTT";
}

#pragma mark What is refused

static void
test_values(void)
{
    struct { const char *name; AVCaptionRegion *__unsafe_unretained region; } regions[] = {
        {"top", AVCaptionRegion.appleITTTopRegion}, {"bottom", AVCaptionRegion.appleITTBottomRegion}, {"left", AVCaptionRegion.appleITTLeftRegion},
        {"right", AVCaptionRegion.appleITTRightRegion}, {"SubRip's", AVCaptionRegion.subRipTextBottomRegion},
    };
    for (size_t i = 0; i < sizeof regions / sizeof *regions; i++) {
        AVMutableCaption *c = caption(@"abc", 1, 1);
        TRY(regions[i].name, c.region = regions[i].region);
        show_caption(c);
    }
    AVMutableCaption *c = caption(@"abc", 1, 1);
    show_caption(c);
    TRY("new region", c.region = [AVMutableCaptionRegion new]);
    show_caption(c);
    TRY("no region", c.region = none);
    TRY("no text", c.text = none);
    [c setTextColor:rgb(1, 0, 0, 1) inRange:NSMakeRange(1, 2)];
    TRY("other text", c.text = @"wxyz");
    show_caption(c);
    TRY("invalid time", c.timeRange = kCMTimeRangeInvalid);
    TRY("no end", c.timeRange = CMTimeRangeMake(kCMTimeZero, kCMTimePositiveInfinity));
    TRY("new without text", (void)[[AVCaption alloc] initWithText:none timeRange:kCMTimeRangeZero]);
    TRY("new without time", (void)[[AVCaption alloc] initWithText:@"a" timeRange:kCMTimeRangeInvalid]);
    TRY("new mutable without time", (void)[[AVMutableCaption alloc] initWithText:@"a" timeRange:kCMTimeRangeInvalid]);
    TRY("alignment", c.textAlignment = 9);
    TRY("beyond the text", [c setTextColor:rgb(1, 0, 0, 1) inRange:NSMakeRange(3, 9)]);
    show_caption(c);
    TRY("all and beyond", [c setTextColor:rgb(1, 0, 0, 1) inRange:NSMakeRange(0, 9)]);
    show_caption(c);
    TRY("after the end", [c setFontStyle:AVCaptionFontStyleItalic inRange:NSMakeRange(9, 2)]);
    [c setDecoration:AVCaptionDecorationUnderline inRange:NSMakeRange(0, 3)];
    TRY("removed beyond", [c removeDecorationInRange:NSMakeRange(1, 9)]);
    show_caption(c);
    TRY("weight", [c setFontWeight:9 inRange:NSMakeRange(0, 1)]);
    double places[][6] = {{0, 0, 0, 0, 1, 0}, {1, 1, 0, 0, 1, 0}, {33, 1, 0, 1, 1, 0}, {1, 16, 0, 1, 1, 0}, {32, 15, 0, 1, 1, 0}, {1, 1, 32, 2, 1, 0}, {1, 1, 33, 1, 1, 0}, {1, 14, 32, 2, 1, 1},
                          {1, 15, 32, 5, 1, 1}, {1, 14, 32, 0, 1, 1}, {0, 0, 100, 100, 2, 0}, {-1, 0, 10, 10, 2, 0}, {101, 0, 10, 10, 2, 0}, {0, 0, 10, 10, 2, 1}, {0, 0, 10, 10, 2, 2}};
    for (size_t i = 0; i < sizeof places / sizeof *places; i++) {
        double *p = places[i];
        TRY(([NSString stringWithFormat:@"%g,%g %gx%g in %g scroll %g", p[0], p[1], p[2], p[3], p[4], p[5]].UTF8String), placed(@"abc", 1, 1, region(p[0], p[1], p[2], p[3], (AVCaptionUnitsType)p[4], (AVCaptionRegionScroll)p[5])));
    }
    AVCaption *q = caption(@"q", 1, 2);
    TRY("group of its time", group(@[ q ], 1, 2));
    TRY("group in its time", group(@[ q ], 1, 1));
    TRY("group beyond", group(@[ q ], 0, 5));
    TRY("group without time", (void)[[AVCaptionGroup alloc] initWithCaptions:@[] timeRange:kCMTimeRangeInvalid]);
    TRY("empty group without time", (void)[[AVCaptionGroup alloc] initWithTimeRange:kCMTimeRangeInvalid]);
    TRY("group without end", (void)[[AVCaptionGroup alloc] initWithTimeRange:CMTimeRangeMake(kCMTimeZero, kCMTimePositiveInfinity)]);
    TRY("group of nil", (void)[[AVCaptionGroup alloc] initWithCaptions:none timeRange:kCMTimeRangeZero]);
}

int
main(void)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        Dl_info image;
        dladdr((__bridge void *)[AVAssetWriterInputCaptionAdaptor class], &image);
        printf("%s\n", image.dli_fname);
        folder = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"avcaption-adaptor-%d", getpid()]];
        [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
        test_values();
        test_text();
        test_looks();
        test_times();
        test_groups();
        test_files();
        test_reading();
        test_webvtt();
        test_styles();
        [NSFileManager.defaultManager removeItemAtPath:folder error:NULL];
    }
    return 0;
}
