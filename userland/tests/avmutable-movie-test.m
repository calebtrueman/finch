/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-avmutable-movie-test: AVMutableMovie and AVMutableMovieTrack. Movies are made and edited,
 * their headers written and read back, and what they answer is printed, with the boxes of the
 * headers. The source is avmovie.h's; both systems read the same bytes.
 */
#import <AVFoundation/AVFoundation.h>
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include "avmovie.h"

static NSURL *folder;

static const char *
t(CMTime v)
{
    static char b[16][48];
    static int n;
    char *s = b[n++ & 15];
    if (!CMTIME_IS_NUMERIC(v))
        return CMTIME_IS_INVALID(v) ? "invalid" : CMTIME_IS_INDEFINITE(v) ? "indefinite" : "infinite";
    long long a = llabs(v.value), d = v.timescale; /* (in lowest terms: the scales differ in ways that mean nothing) */
    while (d) {
        long long x = a % d;
        a = d, d = x;
    }
    if (v.timescale == a)
        snprintf(s, 48, "%lld", v.value / a);
    else
        snprintf(s, 48, "%lld/%lld", v.value / a, v.timescale / a);
    return s;
}

static const char *
range(CMTimeRange r)
{
    static char b[8][100];
    static int n;
    char *s = b[n++ & 7];
    snprintf(s, 100, "[%s +%s]", t(r.start), t(r.duration));
    return s;
}

static void
show_track(const char *what, AVMovieTrack *k)
{
    if (!k) {
        printf("  %s: none\n", what);
        return;
    }
    printf("  %s: %s id %d %s enabled %d scale %d time %s media %s decode %s\n", what, NSStringFromClass(k.class).UTF8String, k.trackID,
           k.mediaType.UTF8String, k.enabled, k.naturalTimeScale, range(k.timeRange), range(k.mediaPresentationTimeRange),
           range(k.mediaDecodeTimeRange));
    CGAffineTransform m = k.preferredTransform;
    printf("    size %g %g volume %g layer %ld group %ld bytes %lld own %d formats %lu lang %s %s rate %.2f matrix %g %g %g %g %g %g\n",
           k.naturalSize.width, k.naturalSize.height, k.preferredVolume,
           [k isKindOfClass:AVMutableMovieTrack.class] ? (long)((AVMutableMovieTrack *)k).layer : 0, (long)k.alternateGroupID,
           k.totalSampleDataLength, k.selfContained, (unsigned long)k.formatDescriptions.count, k.languageCode.UTF8String,
           k.extendedLanguageTag.UTF8String, k.nominalFrameRate, m.a, m.b, m.c, m.d, m.tx, m.ty);
    for (AVAssetTrackSegment *s in k.segments)
        printf("    %s %s -> %s\n", s.empty ? "empty" : "media", range(s.timeMapping.source), range(s.timeMapping.target));
}

static void
show(const char *what, AVMovie *m)
{
    printf("%s: %s duration %s rate %g volume %g tracks %lu\n", what, NSStringFromClass(m.class).UTF8String, t(m.duration), m.preferredRate,
           m.preferredVolume, (unsigned long)m.tracks.count);
    if ([m isKindOfClass:AVMutableMovie.class]) {
        AVMutableMovie *u = (AVMutableMovie *)m;
        printf("  scale %d modified %d storage %d interleaving %s metadata %lu\n", u.timescale, u.modified, u.defaultMediaDataStorage != nil,
               t(u.interleavingPeriod), (unsigned long)u.metadata.count);
    }
    for (AVMovieTrack *k in m.tracks)
        show_track("track", k);
}

static void
error(const char *what, BOOL ok, NSError *e)
{
    printf("%s: %d", what, ok);
    if (e)
        printf(" %s %ld", e.domain.UTF8String, (long)e.code);
    printf("\n");
}

static void
throws(const char *what, void (^block)(void))
{
    @try {
        block();
        printf("%s: no exception\n", what);
    } @catch (NSException *e) {
        printf("%s: %s\n", what, e.name.UTF8String);
    }
}

static uint32_t rd32(const uint8_t *p) { return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3]; }

/* The boxes of a movie: sizes, and what the small tables hold (times of writing left out). */
static void
dump(const uint8_t *p, size_t n, int depth, BOOL bytes)
{
    while (n >= 8) {
        uint32_t size = rd32(p);
        char type[5] = {(char)p[4], (char)p[5], (char)p[6], (char)p[7], 0};
        for (int i = 0; i < 4; i++)
            if ((uint8_t)type[i] < 32 || (uint8_t)type[i] > 126)
                type[i] = '?';
        if (size < 8 || size > n)
            return;
        const uint8_t *body = p + 8;
        size_t length = size - 8;
        if (!strcmp(type, "mdat") && !bytes) /* (macOS writes a little sound that no sample is of) */
            printf("%*smdat", depth * 2 + 2, "");
        else
            printf("%*s%s %u", depth * 2 + 2, "", type, size);
        BOOL inside = strstr("moov trak mdia minf dinf stbl edts tapt tref", type) != NULL;
        if (!inside && bytes && strcmp(type, "mdat")) {
            size_t from = !strcmp(type, "mvhd") || !strcmp(type, "tkhd") || !strcmp(type, "mdhd") ? 12 : 0;
            printf(":");
            for (size_t i = from; i < length && i < 160; i++)
                printf("%s%02x", (i - from) % 4 ? "" : " ", body[i]);
        }
        printf("\n");
        if (inside)
            dump(body, length, depth + 1, bytes);
        p += size, n -= size;
    }
}

static void
show_header(const char *what, NSData *d, NSError *e, BOOL bytes)
{
    error(what, d != nil, e);
    if (d)
        dump(d.bytes, d.length, 0, bytes);
}

static NSURL *in_folder(NSString *name) { return [folder URLByAppendingPathComponent:name]; }

static uint32_t
sum(AVAsset *a, AVMediaType type, int *samples)
{
    AVAssetTrack *k = [a tracksWithMediaType:type].firstObject;
    NSError *e = nil;
    AVAssetReader *r = k ? [AVAssetReader assetReaderWithAsset:a error:&e] : nil;
    *samples = 0;
    if (!r)
        return 0;
    AVAssetReaderTrackOutput *o = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:k outputSettings:nil];
    [r addOutput:o];
    [r startReading];
    uint32_t h = 2166136261u;
    CMSampleBufferRef b;
    while ((b = [o copyNextSampleBuffer])) {
        CMBlockBufferRef d = CMSampleBufferGetDataBuffer(b);
        size_t n = d ? CMBlockBufferGetDataLength(d) : 0;
        uint8_t *p = malloc(n + 1);
        if (d)
            CMBlockBufferCopyDataBytes(d, 0, n, p);
        for (size_t i = 0; i < n; i++)
            h = (h ^ p[i]) * 16777619u;
        free(p);
        *samples += (int)CMSampleBufferGetNumSamples(b);
        CFRelease(b);
    }
    return h;
}

static void
reads(const char *what, AVAsset *a)
{
    int v, s;
    uint32_t hv = sum(a, AVMediaTypeVideo, &v), hs = sum(a, AVMediaTypeAudio, &s);
    printf("%s reads: video %d %08x, sound %d %08x\n", what, v, hv, s, hs);
}

#define SEC(a, b) CMTimeRangeMake(CMTimeMake(a, 600), CMTimeMake(b, 600))

int
main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IONBF, 0);
        BOOL bytes = argc > 1 && !strcmp(argv[1], "bytes");
        folder = [NSURL fileURLWithPath:[@(getenv("TMPDIR") ?: "/tmp") stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-mutable-%05d", getpid()]]];
        [NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:NULL];
        Dl_info info;
        dladdr((__bridge void *)AVMutableMovie.class, &info);
        fprintf(stderr, "%s\n", info.dli_fname);
        NSMutableArray *frames = [NSMutableArray array];
        for (int i = 0; i < 6; i++) {
            NSMutableData *f = [NSMutableData dataWithLength:(NSUInteger)(20 + i * 4)];
            memset(f.mutableBytes, i + 1, f.length);
            [frames addObject:f];
        }
        NSURL *source = in_folder(@"source.mov");
        NSData *original = build_movie_with_frames(frames);
        [original writeToURL:source atomically:YES];
        NSError *e = nil;
        AVURLAsset *asset = [AVURLAsset URLAssetWithURL:source options:nil];
        AVAssetTrack *video = [asset tracksWithMediaType:AVMediaTypeVideo].firstObject, *sound = [asset tracksWithMediaType:AVMediaTypeAudio].firstObject;

        /* --- made --- */
        AVMutableMovie *m = [AVMutableMovie movieWithURL:source options:nil error:&e];
        show("from a file", m);
        printf("url %d data %d lookup %d, by type %lu, sees %lu; user data %lu\n", [m.URL isEqual:source], m.data != nil,
               [m trackWithTrackID:1] == m.tracks[0], (unsigned long)[m tracksWithMediaType:AVMediaTypeAudio].count,
               (unsigned long)[m tracksWithMediaCharacteristic:AVMediaCharacteristicVisual].count, (unsigned long)m.metadata.count);
        reads("from a file", m);
        AVMutableMovie *d = [AVMutableMovie movieWithData:original options:nil error:&e];
        show("from data", d);
        printf("url %d data %d\n", d.URL != nil, d.data != nil);
        AVMutableMovie *n = [AVMutableMovie movieWithSettingsFromMovie:nil options:nil error:&e];
        show("new", n);
        AVMutableMovie *like = [AVMutableMovie movieWithSettingsFromMovie:m options:nil error:&e];
        show("with settings", like);
        AVMovie *plain = [AVMovie movieWithURL:source options:nil];
        id copy = [plain mutableCopy];
        show("a mutable copy", copy);
        e = nil;
        AVMutableMovie *none = [AVMutableMovie movieWithURL:in_folder(@"nothing.mov") options:nil error:&e];
        error("a missing file", none != nil, e);
        e = nil;
        none = [AVMutableMovie movieWithData:[@"not a movie at all" dataUsingEncoding:NSUTF8StringEncoding] options:nil error:&e];
        error("not a movie", none != nil, e);
        printf("formats: mov %d mp4 %d m4a %d wav %d\n", [m isCompatibleWithFileType:AVFileTypeQuickTimeMovie],
               [m isCompatibleWithFileType:AVFileTypeMPEG4], [m isCompatibleWithFileType:AVFileTypeAppleM4A],
               [m isCompatibleWithFileType:AVFileTypeWAVE]);

        printf("its tracks take video: %d, sound: %d\n", [m mutableTrackCompatibleWithTrack:video].trackID, [m mutableTrackCompatibleWithTrack:sound].trackID);

        /* --- editing a movie --- */
        [m removeTimeRange:SEC(150, 200)];
        show("a range removed", m);
        reads("a range removed", m);
        [m insertEmptyTimeRange:SEC(100, 60)];
        show("empty time inserted", m);
        [m scaleTimeRange:SEC(200, 100) toDuration:CMTimeMake(200, 600)];
        show("a range scaled", m);
        m.modified = NO;
        [m removeTimeRange:SEC(5000, 10)];
        printf("removed past the end: modified %d %s\n", m.modified, t(m.duration));
        [m insertEmptyTimeRange:SEC(5000, 10)];
        printf("empty past the end: modified %d %s\n", m.modified, t(m.duration));

        /* --- inserting, by reference --- */
        e = nil;
        BOOL ok = [n insertTimeRange:SEC(100, 300) ofAsset:asset atTime:kCMTimeZero copySampleData:NO error:&e];
        error("inserted by reference", ok, e);
        show("referring", n);
        reads("referring", n);
        /* (macOS takes sound by the quarter of a second, and leaves out of the edit what it didn't need) */
        ok = [n insertTimeRange:SEC(0, 150) ofAsset:asset atTime:CMTimeMake(150, 600) copySampleData:NO error:&e];
        error("inserted in the middle", ok, e);
        show("twice", n);
        reads("twice", n);
        e = nil;
        ok = [n insertTimeRange:SEC(0, 100) ofAsset:asset atTime:kCMTimeZero copySampleData:YES error:&e];
        printf("copied without storage: %d\n", ok);

        /* --- headers --- */
        e = nil;
        NSData *h = [n movieHeaderWithFileType:AVFileTypeQuickTimeMovie error:&e];
        show_header("a header", h, e, bytes);
        e = nil;
        if (h) {
            AVMutableMovie *again = [AVMutableMovie movieWithData:h options:nil error:&e];
            show("the header read", again);
            reads("the header read", again);
        }
        e = nil;
        NSURL *reference = in_folder(@"reference.mov");
        ok = [n writeMovieHeaderToURL:reference fileType:AVFileTypeQuickTimeMovie options:AVMovieWritingAddMovieHeaderToDestination error:&e];
        error("a reference movie written", ok, e);
        printf("modified after writing %d\n", n.modified);
        NSURL *all = in_folder(@"all.mov");
        AVMutableMovie *g = [AVMutableMovie movieWithSettingsFromMovie:nil options:nil error:&e];
        g.defaultMediaDataStorage = [[AVMediaDataStorage alloc] initWithURL:all options:nil];
        ok = [g insertTimeRange:SEC(0, 600) ofAsset:asset atTime:kCMTimeZero copySampleData:YES error:&e];
        ok = ok && [g insertTimeRange:SEC(0, 600) ofAsset:asset atTime:CMTimeMake(600, 600) copySampleData:YES error:&e];
        error("copied twice", ok, e);
        ok = [g writeMovieHeaderToURL:all fileType:AVFileTypeQuickTimeMovie options:0 error:&e];
        show_header("the file", [NSData dataWithContentsOfURL:all], nil, YES);
        reads("the file", [AVURLAsset URLAssetWithURL:all options:nil]);
        ok = [g insertTimeRange:SEC(150, 300) ofAsset:asset atTime:CMTimeMake(1300, 600) copySampleData:YES error:&e];
        error("more after the header, from the middle of a frame", ok, e);
        show("with more", g);
        ok = [g writeMovieHeaderToURL:all fileType:AVFileTypeQuickTimeMovie options:0 error:&e];
        show_header("the file", [NSData dataWithContentsOfURL:all], nil, NO);
        reads("the file", [AVURLAsset URLAssetWithURL:all options:nil]);
        e = nil;
        error("as mp4", [g movieHeaderWithFileType:AVFileTypeMPEG4 error:&e] != nil, e);
        e = nil;
        ok = [g writeMovieHeaderToURL:all fileType:AVFileTypeMPEG4 options:0 error:&e];
        error("written as mp4", ok, e);
        show_header("the file", [NSData dataWithContentsOfURL:all], nil, NO);
        show_header("its file", [NSData dataWithContentsOfURL:reference], nil, NO);
        AVURLAsset *back = [AVURLAsset URLAssetWithURL:reference options:nil];
        printf("read back: %s, own %d\n", t(back.duration), [back tracksWithMediaType:AVMediaTypeVideo].firstObject.selfContained);
        reads("read back", back);
        e = nil;
        h = [n movieHeaderWithFileType:AVFileTypeMPEG4 error:&e];
        error("a header as mp4", h != nil, e);
        e = nil;
        h = [n movieHeaderWithFileType:AVFileTypeWAVE error:&e];
        error("a header as wav", h != nil, e);

        /* --- copying the samples --- */
        NSURL *whole = in_folder(@"whole.mov");
        AVMutableMovie *w = [AVMutableMovie movieWithSettingsFromMovie:plain options:nil error:&e];
        w.defaultMediaDataStorage = [[AVMediaDataStorage alloc] initWithURL:whole options:nil];
        e = nil;
        ok = [w insertTimeRange:SEC(100, 300) ofAsset:asset atTime:kCMTimeZero copySampleData:YES error:&e];
        error("copied", ok, e);
        show("copied", w);
        show_header("the storage", [NSData dataWithContentsOfURL:whole], nil, NO);
        e = nil;
        ok = [w writeMovieHeaderToURL:whole fileType:AVFileTypeQuickTimeMovie options:AVMovieWritingAddMovieHeaderToDestination error:&e];
        error("its header written", ok, e);
        show_header("the file", [NSData dataWithContentsOfURL:whole], nil, bytes);
        back = [AVURLAsset URLAssetWithURL:whole options:nil];
        printf("read back: %s, own %d\n", t(back.duration), [back tracksWithMediaType:AVMediaTypeVideo].firstObject.selfContained);
        reads("read back", back);
        ok = [w writeMovieHeaderToURL:whole fileType:AVFileTypeQuickTimeMovie options:AVMovieWritingAddMovieHeaderToDestination error:&e];
        show_header("written again", [NSData dataWithContentsOfURL:whole], nil, NO);
        e = nil;
        ok = [w writeMovieHeaderToURL:in_folder(@"only.mov") fileType:AVFileTypeQuickTimeMovie
                              options:AVMovieWritingTruncateDestinationToMovieHeaderOnly error:&e];
        error("only its header", ok, e);
        reads("only its header", [AVURLAsset URLAssetWithURL:in_folder(@"only.mov") options:nil]);

        /* --- tracks --- */
        AVMutableMovie *k = [AVMutableMovie movieWithSettingsFromMovie:nil options:nil error:&e];
        AVMutableMovieTrack *a = [k addMutableTrackWithMediaType:AVMediaTypeVideo copySettingsFromTrack:nil options:nil];
        AVMutableMovieTrack *b = [k addMutableTrackWithMediaType:AVMediaTypeVideo copySettingsFromTrack:video options:nil];
        AVMutableMovieTrack *c = [k addMutableTrackWithMediaType:AVMediaTypeAudio copySettingsFromTrack:sound options:nil];
        show("three new tracks", k);
        printf("scale %d %d %d chunk %ld %s %ld, storage %d base %d protected %d modified %d\n", a.timescale, b.timescale, c.timescale,
               (long)a.preferredMediaChunkSize, t(a.preferredMediaChunkDuration), (long)a.preferredMediaChunkAlignment,
               a.mediaDataStorage != nil, a.sampleReferenceBaseURL != nil, a.hasProtectedContent, a.modified);
        throws("another type's settings", ^{ [k addMutableTrackWithMediaType:AVMediaTypeAudio copySettingsFromTrack:video options:nil]; });
        printf("takes video: %d, takes sound: %d\n", [k mutableTrackCompatibleWithTrack:video].trackID, [k mutableTrackCompatibleWithTrack:sound].trackID);
        k.modified = NO;
        a.naturalSize = CGSizeMake(320, 240);
        printf("modified by a size: movie %d track %d other %d\n", k.modified, a.modified, b.modified);
        a.preferredTransform = CGAffineTransformMake(0, 1, -1, 0, 240, 0);
        a.layer = -3;
        a.enabled = NO;
        a.languageCode = @"fra";
        a.cleanApertureDimensions = CGSizeMake(318, 238);
        a.productionApertureDimensions = CGSizeMake(320, 238);
        a.encodedPixelsDimensions = CGSizeMake(322, 242);
        c.preferredVolume = 0.5f;
        c.extendedLanguageTag = @"en-GB";
        k.preferredRate = 2;
        k.preferredVolume = 0.25f;
        k.preferredTransform = CGAffineTransformMakeTranslation(5, 6);
        [a addTrackAssociationToTrack:c type:AVTrackAssociationTypeTimecode];
        printf("associated: %lu, types %s\n", (unsigned long)[a associatedTracksOfType:AVTrackAssociationTypeTimecode].count,
               [a.availableTrackAssociationTypes componentsJoinedByString:@","].UTF8String);
        /* (macOS puts what is inserted in a track without a time scale, or in a group, in another, new track) */
        a.timescale = 600;
        e = nil;
        ok = [a insertTimeRange:SEC(0, 600) ofTrack:video atTime:kCMTimeZero copySampleData:NO error:&e];
        error("into a track", ok, e);
        ok = [a insertTimeRange:SEC(200, 100) ofTrack:video atTime:CMTimeMake(900, 600) copySampleData:NO error:&e];
        error("beyond its end", ok, e);
        a.alternateGroupID = 2;
        ok = [c insertTimeRange:SEC(300, 150) ofTrack:sound atTime:kCMTimeZero copySampleData:NO error:&e];
        error("sound", ok, e);
        show("set", k);
        printf("apertures %g %g, %g %g, %g %g\n", a.cleanApertureDimensions.width, a.cleanApertureDimensions.height,
               a.productionApertureDimensions.width, a.productionApertureDimensions.height, a.encodedPixelsDimensions.width,
               a.encodedPixelsDimensions.height);
        [a insertEmptyTimeRange:SEC(150, 50)];
        show_track("empty in the middle", a);
        [a scaleTimeRange:SEC(0, 100) toDuration:CMTimeMake(50, 600)];
        show_track("scaled", a);
        [a removeTimeRange:SEC(0, 100)];
        show_track("cut", a);
        printf("takes video: %d, takes sound: %d\n", [k mutableTrackCompatibleWithTrack:video].trackID, [k mutableTrackCompatibleWithTrack:sound].trackID);
        throws("a negative chunk", ^{ a.preferredMediaChunkSize = -1; });
        throws("a negative alignment", ^{ a.preferredMediaChunkAlignment = -1; });
        throws("a bad chunk duration", ^{ a.preferredMediaChunkDuration = kCMTimeInvalid; });
        k.metadata = @[ ({ AVMutableMetadataItem *i = [AVMutableMetadataItem new]; i.keySpace = AVMetadataKeySpaceQuickTimeMetadata;
                           i.key = AVMetadataQuickTimeMetadataKeyTitle; i.value = @"Edited"; i; }),
                        ({ AVMutableMetadataItem *i = [AVMutableMetadataItem new]; i.identifier = AVMetadataIdentifierQuickTimeUserDataFullName;
                           i.value = @"A name"; i; }) ];
        a.metadata = @[ ({ AVMutableMetadataItem *i = [AVMutableMetadataItem new]; i.identifier = AVMetadataIdentifierQuickTimeUserDataTrackName;
                           i.value = @"The track"; i.extendedLanguageTag = @"fr"; i; }) ];
        printf("metadata %lu, of the track %lu\n", (unsigned long)k.metadata.count, (unsigned long)a.metadata.count);
        e = nil;
        h = [k movieHeaderWithFileType:AVFileTypeQuickTimeMovie error:&e];
        show_header("everything set", h, e, bytes);
        AVMutableMovie *again = [AVMutableMovie movieWithData:h options:nil error:&e];
        show("and read", again);
        AVMutableMovieTrack *a2 = again.tracks.firstObject;
        printf("apertures %g %g, %g %g, %g %g\n", a2.cleanApertureDimensions.width, a2.cleanApertureDimensions.height,
               a2.productionApertureDimensions.width, a2.productionApertureDimensions.height, a2.encodedPixelsDimensions.width,
               a2.encodedPixelsDimensions.height);
        for (AVMetadataItem *i in again.metadata)
            printf("  %s = %s, %s\n", i.identifier.UTF8String, i.stringValue.UTF8String, i.extendedLanguageTag.UTF8String);
        for (AVMetadataItem *i in a2.metadata)
            printf("  track %s = %s, %s\n", i.identifier.UTF8String, i.stringValue.UTF8String, i.extendedLanguageTag.UTF8String);
        printf("associated: %lu\n", (unsigned long)[a2 associatedTracksOfType:AVTrackAssociationTypeTimecode].count);
        [a removeTrackAssociationToTrack:c type:AVTrackAssociationTypeTimecode];
        printf("no more: %lu\n", (unsigned long)[a associatedTracksOfType:AVTrackAssociationTypeTimecode].count);
        [k removeTrack:b];
        printf("removed: %lu tracks\n", (unsigned long)k.tracks.count);
        throws("another movie's track", ^{ [k removeTrack:m.tracks[0]]; });
        printf("  %lu tracks\n", (unsigned long)k.tracks.count);
        NSArray *added = [k addMutableTracksCopyingSettingsFromTracks:asset.tracks options:nil];
        printf("copied settings of %lu\n", (unsigned long)added.count);
        for (AVMutableMovieTrack *x in added)
            show_track("copied", x);

        /* --- appending samples --- */
        NSURL *into = in_folder(@"appended.mov");
        AVMutableMovie *p = [AVMutableMovie movieWithSettingsFromMovie:nil options:nil error:&e];
        AVMutableMovieTrack *pv = [p addMutableTrackWithMediaType:AVMediaTypeVideo copySettingsFromTrack:video options:nil];
        AVMutableMovieTrack *ps = [p addMutableTrackWithMediaType:AVMediaTypeAudio copySettingsFromTrack:sound options:nil];
        for (int storage = 0; storage < 3; storage++) {
            if (storage == 2)
                [NSData.data writeToURL:into atomically:YES]; /* (the file has to be there) */
            if (storage)
                p.defaultMediaDataStorage = [[AVMediaDataStorage alloc] initWithURL:into options:nil];
            AVAssetReader *r = [AVAssetReader assetReaderWithAsset:asset error:&e];
            AVAssetReaderTrackOutput *vo = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:video outputSettings:nil];
            AVAssetReaderTrackOutput *so = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:sound outputSettings:nil];
            [r addOutput:vo], [r addOutput:so];
            [r startReading];
            CMSampleBufferRef s;
            int count = 0;
            while ((s = [vo copyNextSampleBuffer])) {
                CMTime dt = kCMTimeInvalid, pt = kCMTimeInvalid;
                e = nil;
                ok = YES;
                if (CMSampleBufferGetNumSamples(s)) {
                    ok = [pv appendSampleBuffer:s decodeTime:&dt presentationTime:&pt error:&e];
                    if (count++ < 2 || !ok)
                        printf("appended %d %ld at %s %s\n", ok, (long)e.code, t(dt), t(pt));
                }
                CFRelease(s);
                if (!ok)
                    break;
            }
            while (storage == 2 && (s = [so copyNextSampleBuffer])) {
                if (CMSampleBufferGetNumSamples(s) && ![ps appendSampleBuffer:s decodeTime:NULL presentationTime:NULL error:&e])
                    error("sound appended", NO, e);
                CFRelease(s);
            }
        }
        show("appended", p);
        printf("mapped %d", [pv insertMediaTimeRange:pv.mediaPresentationTimeRange intoTimeRange:CMTimeRangeMake(kCMTimeInvalid, CMTimeMake(600, 600))]);
        printf(" %d", [ps insertMediaTimeRange:ps.mediaPresentationTimeRange intoTimeRange:SEC(0, 1200)]);
        printf(" %d\n", [ps insertMediaTimeRange:SEC(0, 300) intoTimeRange:CMTimeRangeMake(kCMTimeInvalid, CMTimeMake(300, 600))]);
        show("mapped", p);
        e = nil;
        ok = [p writeMovieHeaderToURL:into fileType:AVFileTypeQuickTimeMovie options:0 error:&e];
        error("written", ok, e);
        show_header("the file", [NSData dataWithContentsOfURL:into], nil, NO);
        reads("read back", [AVURLAsset URLAssetWithURL:into options:nil]);

        /* --- which tracks take another's --- */
        const char *changes[] = {"nothing", "scale", "size", "transform", "layer", "group", "disabled", "language", "tag", "clean aperture", "volume", "metadata", "content"};
        for (int i = 0; i < 26; i++) {
            AVAssetTrack *from = i % 2 ? sound : video;
            AVMutableMovie *one = [AVMutableMovie movieWithSettingsFromMovie:nil options:nil error:&e];
            AVMutableMovieTrack *x = [one addMutableTrackWithMediaType:from.mediaType copySettingsFromTrack:nil options:nil];
            x.timescale = from.naturalTimeScale;
            switch (i / 2) {
            case 1: x.timescale = 1000; break;
            case 2: x.naturalSize = CGSizeMake(320, 240); break;
            case 3: x.preferredTransform = CGAffineTransformMake(0, 1, -1, 0, 5, 0); break;
            case 4: x.layer = 2; break;
            case 5: x.alternateGroupID = 3; break;
            case 6: x.enabled = NO; break;
            case 7: x.languageCode = @"fra"; break;
            case 8: x.extendedLanguageTag = @"en-GB"; break;
            case 9: x.cleanApertureDimensions = CGSizeMake(10, 10); break;
            case 10: x.preferredVolume = 0.5f; break;
            case 11: x.metadata = m.metadata; break;
            case 12: [x insertTimeRange:SEC(0, 100) ofTrack:from atTime:kCMTimeZero copySampleData:NO error:&e]; break;
            }
            printf("takes %s, %s: %d\n", i % 2 ? "sound" : "video", changes[i / 2], [one mutableTrackCompatibleWithTrack:from] == x);
        }

        /* --- edges --- */
        AVMutableMovie *q = [AVMutableMovie movieWithURL:source options:nil error:&e];
        AVMutableMovieTrack *qv = q.tracks[0];
#define EDGE(what, ...) do { q.modified = NO, qv.modified = NO; __VA_ARGS__; \
            printf("%s: movie modified %d, track %d, durations %s %s, segments %lu\n", what, q.modified, qv.modified, t(q.duration), \
                   t(qv.timeRange.duration), (unsigned long)qv.segments.count); } while (0)
        EDGE("empty at the end", [q insertEmptyTimeRange:SEC(600, 60)]);
        EDGE("empty at the start", [q insertEmptyTimeRange:SEC(0, 60)]);
        EDGE("no time inserted", [q insertEmptyTimeRange:SEC(100, 0)]);
        EDGE("no time removed", [q removeTimeRange:SEC(100, 0)]);
        EDGE("part of one empty", [q removeTimeRange:SEC(0, 30)]);
        EDGE("a track cut", [qv removeTimeRange:SEC(0, 30)]);
        EDGE("scaled past the end", [q scaleTimeRange:SEC(570, 120) toDuration:CMTimeMake(60, 600)]);
        EDGE("scaled to nothing", [q scaleTimeRange:SEC(100, 100) toDuration:kCMTimeZero]);
        EDGE("everything removed", [q removeTimeRange:SEC(0, 100000)]);
        EDGE("metadata", q.metadata = @[]);
        EDGE("a rate", q.preferredRate = 1.5f);
        EDGE("a storage", q.defaultMediaDataStorage = [[AVMediaDataStorage alloc] initWithURL:into options:nil]);
        EDGE("a period", q.interleavingPeriod = CMTimeMake(1, 1));
        EDGE("a chunk size", qv.preferredMediaChunkSize = 1000);
        EDGE("a base", qv.sampleReferenceBaseURL = folder);
        EDGE("more than there is", ok = [q insertTimeRange:SEC(300, 3000) ofAsset:asset atTime:kCMTimeZero copySampleData:NO error:&e]; printf("%d ", ok));
        EDGE("from after the end", ok = [q insertTimeRange:SEC(3000, 300) ofAsset:asset atTime:kCMTimeZero copySampleData:NO error:&e]; printf("%d ", ok));
        EDGE("of no length", ok = [q insertTimeRange:SEC(300, 0) ofAsset:asset atTime:kCMTimeZero copySampleData:NO error:&e]; printf("%d ", ok));
        EDGE("at no time", ok = [q insertTimeRange:SEC(0, 300) ofAsset:asset atTime:kCMTimeInvalid copySampleData:NO error:&e]; printf("%d ", ok));
        EDGE("another scale", q.timescale = 1000);
        n = [AVMutableMovie movieWithSettingsFromMovie:nil options:nil error:&e];
        n.timescale = 1000;
        printf("scale of a new one %d, modified %d\n", n.timescale, n.modified);
        EDGE("another scale of a track", qv.timescale = 1000);
        printf("scales %d %d\n", q.timescale, qv.timescale);
        reads("edited", q);
        AVMovie *fixed = [q copy];
        printf("a copy: %s, same %d, %s\n", NSStringFromClass(fixed.class).UTF8String, fixed == q, t(fixed.duration));
        e = nil;
        ok = [plain writeMovieHeaderToURL:in_folder(@"plain.mov") fileType:AVFileTypeQuickTimeMovie options:0 error:&e];
        error("a movie's header", ok, e);
        reads("a movie's header", [AVURLAsset URLAssetWithURL:in_folder(@"plain.mov") options:nil]);

        /* --- a format replaced --- */
        CMFormatDescriptionRef was = (__bridge CMFormatDescriptionRef)pv.formatDescriptions[0], other = NULL, tone = (__bridge CMFormatDescriptionRef)ps.formatDescriptions[0];
        CMVideoFormatDescriptionCreate(NULL, kCMVideoCodecType_JPEG, 64, 48, (__bridge CFDictionaryRef)@{(id)kCMFormatDescriptionExtension_FormatName : @"Other"}, &other);
        [pv replaceFormatDescription:was withFormatDescription:other];
        printf("replaced %d of %lu\n", CFEqual((__bridge CFTypeRef)pv.formatDescriptions[0], other), (unsigned long)pv.formatDescriptions.count);
        throws("by a sound format", ^{ [pv replaceFormatDescription:other withFormatDescription:tone]; });
        [NSFileManager.defaultManager removeItemAtURL:folder error:NULL];
    }
    return 0;
}
