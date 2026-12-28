/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Movie headers written from what AVFMovie.m read or AVMutableMovie.m edited, as macOS writes
 * them (avmutable-movie-test): tracks without media are left out, a sample description for each
 * format and file, chunks as the samples lie in their files, and 'url ' references for the files
 * that aren't the movie's own. A movie file being made starts with a small 'mdat' that makes room
 * for its 'ftyp', which comes with the header.
 */
#import "AVFMovieInternal.h"
#import <AudioToolbox/AudioToolbox.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

BOOL
AVFSameFile(NSURL *a, NSURL *b)
{
    if (!a.isFileURL || !b.isFileURL)
        return NO;
    return [a.URLByResolvingSymlinksInPath.path isEqualToString:b.URLByResolvingSymlinksInPath.path];
}

BOOL
AVFMovieFitsMPEG4(AVFMovie *movie)
{
    static const FourCharCode fit[] = {'avc1', 'avc3', 'hvc1', 'hev1', 'mp4v', 'av01', 'mp4a', 'aac ', 'alac', 'ac-3', 'ec-3', 'fLaC'};
    for (AVFTrack *t in movie->tracks)
        for (id each in t->formatDescriptions) {
            FourCharCode code = CMFormatDescriptionGetMediaSubType((__bridge CMFormatDescriptionRef)each);
            BOOL fits = NO;
            for (size_t i = 0; i < sizeof fit / sizeof *fit; i++)
                fits |= code == fit[i];
            if (!fits)
                return NO;
        }
    return YES;
}

/* --- a track --- */

/* A sample entry, with a data reference. */
static NSData *
sample_entry(AVFTrack *t, uint32_t description, uint32_t reference, BOOL stored, BOOL quickTime)
{
    NSMutableData *d = nil;
    id kept = description < t->storedDescriptions.count ? t->storedDescriptions[description] : nil;
    BOOL other = t->handler != 'vide' && t->handler != 'soun';
    if ([kept isKindOfClass:NSData.class] && (stored || other)) {
        d = [kept mutableCopy];
    } else if (description < t->formatDescriptions.count) {
        CMFormatDescriptionRef format = (__bridge CMFormatDescriptionRef)t->formatDescriptions[description];
        CMBlockBufferRef bytes = NULL;
        if (t->handler == 'vide') {
            CMVideoFormatDescriptionCopyAsBigEndianImageDescriptionBlockBuffer(NULL, format, kCFStringEncodingUTF8,
                quickTime ? NULL : kCMImageDescriptionFlavor_ISOFamily, &bytes);
        } else if (t->handler == 'soun') {
            const AudioStreamBasicDescription *a = CMAudioFormatDescriptionGetStreamBasicDescription(format);
            BOOL pcm = a && a->mFormatID == kAudioFormatLinearPCM;
            CMAudioFormatDescriptionCopyAsBigEndianSoundDescriptionBlockBuffer(NULL, format,
                !quickTime ? kCMSoundDescriptionFlavor_ISOFamily : pcm ? kCMSoundDescriptionFlavor_QuickTimeMovieV2 : NULL, &bytes);
        }
        if (bytes) {
            d = [NSMutableData dataWithLength:CMBlockBufferGetDataLength(bytes)];
            CMBlockBufferCopyDataBytes(bytes, 0, d.length, d.mutableBytes);
            CFRelease(bytes);
        }
    }
    if (d.length < 16)
        return nil;
    uint8_t *p = d.mutableBytes;
    p[14] = (uint8_t)(reference >> 8), p[15] = (uint8_t)reference;
    return d;
}

/* A table of runs of the same value: 'stts' and 'ctts'. */
static NSData *
runs(uint32_t type, const AVFTrack *t, uint32_t (^value)(const AVFSample *))
{
    NSMutableData *body = [NSMutableData data];
    uint32_t count = 0, last = 0, entries = 0;
    for (size_t i = 0; i < t->sampleCount; i++) {
        uint32_t v = value(&t->samples[i]);
        if (count && v != last) {
            w32(body, count), w32(body, last);
            entries++;
            count = 0;
        }
        last = v;
        count++;
    }
    if (count) {
        w32(body, count), w32(body, last);
        entries++;
    }
    return full_box(type, 0, ^(NSMutableData *d) {
        w32(d, entries);
        [d appendData:body];
    });
}

static NSData *
sample_table(AVFTrack *t, NSArray<NSNumber *> *references, BOOL stored, BOOL quickTime)
{
    const AVFSample *s = t->samples;
    size_t n = t->sampleCount;
    /* a sample entry for each description and file */
    NSMutableDictionary<NSNumber *, NSNumber *> *entryOf = [NSMutableDictionary dictionary];
    NSMutableData *entries = [NSMutableData data], *offsets = [NSMutableData data], *chunks = [NSMutableData data];
    uint32_t chunkCount = 0, chunkEntries = 0, lastPer = 0, lastEntry = 0;
    BOOL wide = NO, uniform = YES, allSync = YES, reordered = NO;
    int64_t least = 0, most = 0, end = 0;
    for (size_t i = 0; i < n;) {
        NSNumber *key = @((uint64_t)s[i].description << 16 | s[i].file);
        if (!entryOf[key]) {
            NSData *e = sample_entry(t, s[i].description, references[s[i].file].unsignedIntValue, stored, quickTime);
            if (!e)
                return nil;
            [entries appendData:e];
            entryOf[key] = @(entryOf.count + 1);
        }
        uint32_t entry = entryOf[key].unsignedIntValue, per = 0;
        uint64_t at = s[i].offset;
        size_t j = i;
        for (; j < n && s[j].chunkIndex == s[i].chunkIndex && s[j].file == s[i].file && s[j].description == s[i].description && s[j].offset == at; j++) {
            at += s[j].size;
            per++;
            int64_t offset = s[j].compositionOffset;
            uniform &= s[j].size == s[0].size;
            allSync &= s[j].sync;
            reordered |= offset != 0;
            least = MIN(least, offset), most = MAX(most, offset);
            end = MAX(end, s[j].decodeTime + offset + s[j].duration);
        }
        chunkCount++;
        uint64_t offset = s[i].offset;
        [offsets appendBytes:&offset length:8];
        wide |= offset > UINT32_MAX;
        if (per != lastPer || entry != lastEntry) {
            w32(chunks, chunkCount), w32(chunks, per), w32(chunks, entry);
            chunkEntries++;
            lastPer = per, lastEntry = entry;
        }
        i = j;
    }
    NSMutableArray *parts = [NSMutableArray arrayWithObject:full_box('stsd', 0, ^(NSMutableData *d) {
        w32(d, (uint32_t)entryOf.count);
        [d appendData:entries];
    })];
    const AudioStreamBasicDescription *a = t->handler == 'soun' && t->formatDescriptions.count ?
        CMAudioFormatDescriptionGetStreamBasicDescription((__bridge CMAudioFormatDescriptionRef)t->formatDescriptions[0]) : NULL;
    if (a && a->mFormatID == kAudioFormatMPEG4AAC) { /* (every packet needs the one before it) */
        [parts addObject:full_box('sgpd', 0x01000000, ^(NSMutableData *d) {
            w32(d, 'roll'), w32(d, 2), w32(d, 1), w16(d, 0xffff);
        })];
        [parts addObject:full_box('sbgp', 0, ^(NSMutableData *d) {
            w32(d, 'roll'), w32(d, 1), w32(d, (uint32_t)n), w32(d, 1);
        })];
    }
    [parts addObject:runs('stts', t, ^(const AVFSample *x) { return x->duration; })];
    if (reordered) {
        [parts addObject:runs('ctts', t, ^(const AVFSample *x) { return (uint32_t)x->compositionOffset; })];
        if (quickTime)
            [parts addObject:full_box('cslg', 0, ^(NSMutableData *d) {
                w32(d, (uint32_t)-least), w32(d, (uint32_t)(int32_t)least), w32(d, (uint32_t)most), w32(d, 0), w32(d, (uint32_t)end);
            })];
    }
    if (!allSync)
        [parts addObject:full_box('stss', 0, ^(NSMutableData *d) {
            uint32_t k = 0;
            for (size_t i = 0; i < n; i++)
                k += s[i].sync;
            w32(d, k);
            for (size_t i = 0; i < n; i++)
                if (s[i].sync)
                    w32(d, (uint32_t)i + 1);
        })];
    if (t->hasDependencies)
        [parts addObject:full_box('sdtp', 0, ^(NSMutableData *d) {
            for (size_t i = 0; i < n; i++)
                w8(d, s[i].dependency);
        })];
    [parts addObject:full_box('stsc', 0, ^(NSMutableData *d) {
        w32(d, chunkEntries);
        [d appendData:chunks];
    })];
    [parts addObject:full_box('stsz', 0, ^(NSMutableData *d) {
        w32(d, uniform ? s[0].size : 0), w32(d, (uint32_t)n);
        for (size_t i = 0; i < n && !uniform; i++)
            w32(d, s[i].size);
    })];
    const uint64_t *at = offsets.bytes;
    [parts addObject:full_box(wide ? 'co64' : 'stco', 0, ^(NSMutableData *d) {
        w32(d, chunkCount);
        for (uint32_t i = 0; i < chunkCount; i++)
            if (wide)
                w64(d, at[i]);
            else
                w32(d, (uint32_t)at[i]);
    })];
    return boxes('stbl', parts);
}

static uint32_t
seconds_now(void)
{
    return (uint32_t)([NSDate.date timeIntervalSince1970] + 2082844800.0);
}

/* The files a track's samples are in, as 'dref' has them; references gets each file's number there. */
static NSData *
data_references(AVFTrack *t, NSURL *destination, BOOL quickTime, NSMutableArray<NSNumber *> *references)
{
    NSMutableData *list = [NSMutableData data];
    uint32_t count = 0, own = 0;
    for (NSUInteger i = 0; i <= t->files.count; i++)
        [references addObject:@0];
    for (size_t i = 0; i < t->sampleCount; i++) {
        uint16_t file = t->samples[i].file;
        if (file > t->files.count)
            return nil;
        if (references[file].unsignedIntValue)
            continue;
        AVFMediaFile *f = file ? t->files[file - 1u] : nil;
        NSURL *url = f ? f->url : t->url;
        BOOL here = destination ? AVFSameFile(url, destination) || (!f && !url) : !f && !url;
        if (here) {
            if (!own) {
                [list appendData:full_box(quickTime ? 'alis' : 'url ', 1, ^(NSMutableData *d) { })];
                own = ++count;
            }
            references[file] = @(own);
            continue;
        }
        NSData *location = [f && f->location ? f->location : url.absoluteString dataUsingEncoding:NSUTF8StringEncoding];
        if (!location.length || !quickTime)
            return nil;
        [list appendData:full_box('url ', 0, ^(NSMutableData *d) {
            [d appendData:location];
            w8(d, 0);
        })];
        references[file] = @(++count);
    }
    return boxes('dinf', @[ full_box('dref', 0, ^(NSMutableData *d) {
        w32(d, count);
        [d appendData:list];
    }) ]);
}

static NSData *
track_box(AVFMovie *m, AVFTrack *t, NSURL *destination, BOOL quickTime, NSArray<NSData *> *metadata)
{
    BOOL video = t->handler == 'vide', sound = t->handler == 'soun';
    NSMutableArray<NSNumber *> *references = [NSMutableArray array];
    NSData *dinf = data_references(t, destination, quickTime, references);
    NSData *stbl = dinf ? sample_table(t, references, m->quickTime == quickTime, quickTime) : nil;
    if (!stbl)
        return nil;
    uint32_t now = seconds_now();
    BOOL longTimes = t->duration > UINT32_MAX || t->mediaDuration > UINT32_MAX;
    uint32_t version = longTimes ? 0x01000000 : 0;
    void (^time)(NSMutableData *, uint64_t) = ^(NSMutableData *d, uint64_t v) {
        if (longTimes)
            w64(d, v);
        else
            w32(d, (uint32_t)v);
    };
    NSMutableArray *trak = [NSMutableArray array];
    [trak addObject:full_box('tkhd', version | (quickTime ? 0xE : 0) | (t->flags & 1), ^(NSMutableData *d) {
        time(d, now), time(d, now);
        w32(d, t->trackID), w32(d, 0);
        time(d, t->duration);
        w32(d, 0), w32(d, 0);
        w16(d, (uint16_t)t->layer), w16(d, (uint16_t)t->alternateGroup);
        w16(d, (uint32_t)lround(t->volume * 256)), w16(d, 0);
        matrix(d, t->matrix);
        w32(d, (uint32_t)lround(t->dimensions.width * 65536)), w32(d, (uint32_t)lround(t->dimensions.height * 65536));
    })];
    if (quickTime && video) {
        const CGSize sizes[] = {t->cleanAperture, t->productionAperture, t->encodedPixels};
        const uint32_t kinds[] = {'clef', 'prof', 'enof'};
        NSMutableArray *tapt = [NSMutableArray array];
        for (int i = 0; i < 3; i++) {
            CGSize size = CGSizeEqualToSize(sizes[i], CGSizeZero) ? t->dimensions : sizes[i];
            [tapt addObject:full_box(kinds[i], 0, ^(NSMutableData *d) {
                w32(d, (uint32_t)lround(size.width * 65536)), w32(d, (uint32_t)lround(size.height * 65536));
            })];
        }
        [trak addObject:boxes('tapt', tapt)];
    }
    if (t->editCount)
        [trak addObject:boxes('edts', @[ full_box('elst', version, ^(NSMutableData *d) {
            w32(d, (uint32_t)t->editCount);
            for (size_t i = 0; i < t->editCount; i++) {
                time(d, (uint64_t)t->edits[i].duration), time(d, (uint64_t)t->edits[i].mediaTime);
                w32(d, (uint32_t)lround((t->edits[i].mediaTime < 0 ? 1 : t->edits[i].rate) * 65536));
            }
        }) ])];
    NSMutableArray *tref = [NSMutableArray array];
    for (NSString *type in t->trackAssociationTypes) {
        NSMutableData *ids = [NSMutableData data];
        for (NSNumber *other in t->trackReferences[type])
            for (AVFTrack *x in m->tracks)
                if (x->trackID == other.unsignedIntValue && x->sampleCount)
                    w32(ids, x->trackID);
        const char *c = type.length == 4 ? type.UTF8String : NULL;
        if (ids.length && c && strlen(c) == 4)
            [tref addObject:box((uint32_t)(uint8_t)c[0] << 24 | (uint32_t)(uint8_t)c[1] << 16 | (uint32_t)(uint8_t)c[2] << 8 | (uint8_t)c[3], ids)];
    }
    if (tref.count)
        [trak addObject:boxes('tref', tref)];
    NSMutableArray *mdia = [NSMutableArray array];
    [mdia addObject:full_box('mdhd', version, ^(NSMutableData *d) {
        time(d, now), time(d, now);
        w32(d, t->timescale), time(d, t->mediaDuration);
        w16(d, writer_language_code(t->language)), w16(d, 0);
    })];
    if (t->extendedLanguage)
        [mdia addObject:full_box('elng', 0, ^(NSMutableData *d) {
            [d appendData:[t->extendedLanguage dataUsingEncoding:NSUTF8StringEncoding]];
            w8(d, 0);
        })];
    NSString *name = video ? @"Core Media Video" : sound ? @"Core Media Audio" : t->handler == 'tmcd' ? @"Core Media Time Code"
        : t->handler == 'meta' ? @"Core Media Metadata" : t->handler == 'text' ? @"Core Media Text" : @"Core Media Data";
    [mdia addObject:hdlr_box(quickTime, 'mhlr', t->handler, name)];
    NSData *mediaHeader = sound ? full_box('smhd', 0, ^(NSMutableData *d) { w32(d, 0); })
        : video ? full_box('vmhd', 1, ^(NSMutableData *d) {
            w16(d, quickTime ? 0x40 : 0);
            for (int k = 0; k < 3; k++)
                w16(d, quickTime ? 0x8000 : 0);
        }) : t->mediaHeader ?: !quickTime ? full_box('nmhd', 0, ^(NSMutableData *d) { })
        : boxes('gmhd', @[ full_box('gmin', 0, ^(NSMutableData *d) {
            w16(d, 0x40), w16(d, 0x8000), w16(d, 0x8000), w16(d, 0x8000), w16(d, 0), w16(d, 0);
        }) ]);
    NSMutableArray *minf = [NSMutableArray arrayWithObject:mediaHeader];
    if (quickTime)
        [minf addObject:hdlr_box(YES, 'dhlr', 'alis', @"Core Media Data Handler")];
    [minf addObjectsFromArray:@[ dinf, stbl ]];
    [mdia addObject:boxes('minf', minf)];
    [trak addObject:boxes('mdia', mdia)];
    [trak addObjectsFromArray:metadata];
    return boxes('trak', trak);
}

NSData *
AVFMovieHeader(AVFMovie *m, NSURL *destination, BOOL quickTime, NSArray<NSData *> *metadata,
               NSArray<NSData *> *(^trackMetadata)(AVFTrack *))
{
    uint32_t next = 1;
    NSMutableArray *moov = [NSMutableArray array];
    for (AVFTrack *t in m->tracks) {
        next = MAX(next, t->trackID + 1);
        if (!t->sampleCount)
            continue;
        NSData *track = track_box(m, t, destination, quickTime, trackMetadata(t));
        if (!track)
            return nil;
        [moov addObject:track];
    }
    BOOL longTimes = m->duration > UINT32_MAX;
    uint32_t now = seconds_now();
    [moov insertObject:full_box('mvhd', longTimes ? 0x01000000 : 0, ^(NSMutableData *d) {
        if (longTimes) {
            w64(d, now), w64(d, now), w32(d, m->timescale), w64(d, m->duration);
        } else {
            w32(d, now), w32(d, now), w32(d, m->timescale), w32(d, (uint32_t)m->duration);
        }
        w32(d, (uint32_t)(int32_t)lround(m->rate * 65536)), w16(d, (uint32_t)lround(m->volume * 256));
        w16(d, 0), w32(d, 0), w32(d, 0);
        matrix(d, m->matrix);
        for (int k = 0; k < 6; k++)
            w32(d, 0);
        w32(d, next);
    }) atIndex:0];
    [moov addObjectsFromArray:metadata];
    NSMutableData *type = [NSMutableData data];
    if (quickTime)
        w32(type, 'qt  '), w32(type, 0), w32(type, 'qt  ');
    else
        w32(type, 'mp42'), w32(type, 1), w32(type, 'isom'), w32(type, 'mp41'), w32(type, 'mp42');
    NSMutableData *all = [box('ftyp', type) mutableCopy];
    [all appendData:boxes('moov', moov)];
    return all;
}

#pragma mark - In a file

enum { ROOM = 32 }; /* the 'mdat' kept for the 'ftyp' */

typedef struct {
    uint32_t type;
    off_t at;
    uint64_t size; /* with its header */
    uint32_t header;
} FileBox;

/* The boxes at the top of a file; NO if it isn't made of boxes. */
static BOOL
file_boxes(int fd, off_t length, NSMutableData *out)
{
    off_t at = 0;
    while (at < length) {
        uint8_t h[16] = {0};
        if (length - at < 8 || pread(fd, h, 16, at) < 8)
            return NO;
        FileBox b = {.at = at, .header = 8};
        for (int i = 0; i < 4; i++)
            b.size = b.size << 8 | h[i], b.type = b.type << 8 | h[4 + i];
        if (b.size == 1) {
            b.size = 0, b.header = 16;
            for (int i = 8; i < 16; i++)
                b.size = b.size << 8 | h[i];
        } else if (!b.size) {
            b.size = (uint64_t)(length - at);
        }
        if (b.size < b.header || b.size > (uint64_t)(length - at))
            return NO;
        [out appendBytes:&b length:sizeof b];
        at += (off_t)b.size;
    }
    return YES;
}

static BOOL
put(int fd, const void *bytes, size_t length, off_t at)
{
    const uint8_t *p = bytes;
    while (length) {
        ssize_t n = pwrite(fd, p, MIN(length, 1u << 30), at);
        if (n < 0 && errno == EINTR)
            continue;
        if (n <= 0)
            return NO;
        p += n, at += n, length -= (size_t)n;
    }
    return YES;
}

NSError *
AVFFileError(int e, BOOL making)
{
    if (e == EPERM || e == EACCES || e == EROFS)
        return [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteNoPermissionError
                               userInfo:@{NSUnderlyingErrorKey : [NSError errorWithDomain:NSOSStatusErrorDomain code:-12204 userInfo:nil]}];
    if (e == ENOSPC || e == EDQUOT)
        return AVFError(AVErrorDiskFull, [NSError errorWithDomain:NSPOSIXErrorDomain code:e userInfo:nil]);
    if (making)
        return [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCannotCreateFile
                               userInfo:@{NSUnderlyingErrorKey : [NSError errorWithDomain:NSOSStatusErrorDomain code:-12143 userInfo:nil]}];
    int status = e == ENOTDIR ? -17911 : e == ENAMETOOLONG ? -17912 : e == ENOENT ? -17913 : e == ELOOP ? -17914 : 0;
    return AVFError(AVErrorUnknown, [NSError errorWithDomain:status ? NSOSStatusErrorDomain : NSPOSIXErrorDomain code:status ?: e userInfo:nil]);
}

static NSError *file_error(void) { return AVFFileError(errno, NO); }

BOOL
AVFWriteMovieHeader(NSData *header, NSURL *url, BOOL alone, NSError **error)
{
    int fd = open(url.fileSystemRepresentation, O_RDWR | O_CREAT | O_CLOEXEC, 0644);
    struct stat st;
    if (fd < 0 || fstat(fd, &st)) {
        *error = file_error();
        if (fd >= 0)
            close(fd);
        return NO;
    }
    const uint8_t *h = header.bytes;
    size_t typeSize = (size_t)h[0] << 24 | (size_t)h[1] << 16 | (size_t)h[2] << 8 | h[3];
    BOOL ok;
    if (alone || !st.st_size) {
        ok = !ftruncate(fd, 0) && put(fd, h, header.length, 0);
    } else {
        NSMutableData *list = [NSMutableData data];
        if (!file_boxes(fd, st.st_size, list)) {
            close(fd);
            *error = AVFError(AVErrorFileFormatNotRecognized, nil);
            return NO;
        }
        const FileBox *b = list.bytes;
        size_t n = list.length / sizeof *b;
        off_t end = st.st_size;
        ok = YES;
        /* the headers there were: off the end, or left as free space */
        while (n && b[n - 1].type == 'moov')
            end = b[--n].at;
        for (size_t i = 0; i < n && ok; i++)
            if (b[i].type == 'moov')
                ok = put(fd, "free", 4, b[i].at + 4);
        if (ok && n && !b[0].at && ((b[0].type == 'mdat' && b[0].size == ROOM) || b[0].type == 'ftyp') && b[0].size >= typeSize) {
            /* (what is left of the room is brands of zero) */
            NSMutableData *type = [NSMutableData dataWithBytes:h length:typeSize];
            type.length = (NSUInteger)b[0].size;
            uint8_t *p = type.mutableBytes;
            p[0] = (uint8_t)(b[0].size >> 24), p[1] = (uint8_t)(b[0].size >> 16), p[2] = (uint8_t)(b[0].size >> 8), p[3] = (uint8_t)b[0].size;
            ok = put(fd, p, type.length, 0);
        }
        ok = ok && put(fd, h + typeSize, header.length - typeSize, end) && !ftruncate(fd, end + (off_t)(header.length - typeSize));
    }
    if (!ok)
        *error = file_error();
    close(fd);
    return ok;
}

@implementation AVFMediaWriter {
    int _fd;
    off_t _mdat;            /* where the 'mdat' is, after a 'wide' */
    BOOL _large;            /* its size is 64 bits, in the place of the 'wide' */
    uint64_t _end;
}

+ (instancetype)writerForURL:(NSURL *)url make:(BOOL)make error:(NSError **)error
{
    AVFMediaWriter *w = [AVFMediaWriter new];
    w->_fd = url.isFileURL ? open(url.fileSystemRepresentation, O_RDWR | O_CLOEXEC | (make ? O_CREAT : 0), 0644) : -1;
    struct stat st;
    if (w->_fd < 0 || fstat(w->_fd, &st)) {
        *error = url.isFileURL && errno == ENOENT && !make ?
            AVFError(AVErrorUnknown, [NSError errorWithDomain:NSOSStatusErrorDomain code:-17913 userInfo:nil]) : file_error();
        return nil;
    }
    NSMutableData *list = [NSMutableData data];
    if (!file_boxes(w->_fd, st.st_size, list)) {
        *error = AVFError(AVErrorFileFormatNotRecognized, nil);
        return nil;
    }
    const FileBox *b = list.bytes;
    size_t n = list.length / sizeof *b;
    w->_end = (uint64_t)st.st_size;
    /* the header that follows the media gives way; another is written when the movie is done */
    while (n > 1 && b[n - 1].type == 'moov')
        w->_end = (uint64_t)b[--n].at;
    if (n > 1 && b[n - 1].type == 'mdat' && b[n - 2].type == 'wide' && b[n - 2].size == 8) {
        w->_mdat = b[n - 1].at;
        return w;
    }
    if (n && b[n - 1].type == 'mdat' && b[n - 1].header == 16) {
        w->_mdat = b[n - 1].at + 8;
        w->_large = YES;
        return w;
    }
    NSMutableData *start = [NSMutableData data];
    if (make && !w->_end)
        [start appendData:box('mdat', [NSMutableData dataWithLength:ROOM - 8])];
    w32(start, 8), w32(start, 'wide'), w32(start, 8), w32(start, 'mdat');
    if (!put(w->_fd, start.bytes, start.length, (off_t)w->_end)) {
        *error = file_error();
        return nil;
    }
    w->_end += start.length;
    w->_mdat = (off_t)w->_end - 8;
    return w;
}

- (void)dealloc
{
    if (_fd >= 0)
        close(_fd);
}

- (BOOL)write:(const void *)bytes length:(size_t)length offset:(uint64_t *)offset
{
    if (!put(_fd, bytes, length, (off_t)_end))
        return NO;
    if (offset)
        *offset = _end;
    _end += length;
    return YES;
}

- (BOOL)align:(NSInteger)boundary
{
    static const uint8_t zeros[4096];
    uint64_t over = boundary > 1 ? _end % (uint64_t)boundary : 0;
    for (uint64_t left = over ? (uint64_t)boundary - over : 0; left;) {
        size_t n = (size_t)MIN(left, sizeof zeros);
        if (![self write:zeros length:n offset:NULL])
            return NO;
        left -= n;
    }
    return YES;
}

- (BOOL)finish:(NSError **)error
{
    uint64_t size = _end - (uint64_t)_mdat;
    NSMutableData *h = [NSMutableData data];
    off_t at = _mdat;
    if (_large || size > UINT32_MAX) {
        w32(h, 1), w32(h, 'mdat'), w64(h, size + 8);
        at -= 8;
    } else {
        w32(h, (uint32_t)size);
    }
    if (put(_fd, h.bytes, h.length, at) && !ftruncate(_fd, (off_t)_end))
        return YES;
    *error = file_error();
    return NO;
}

@end
