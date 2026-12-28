/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Ogg files, read: Opus, Vorbis and FLAC, the three macOS opens.
 *
 * An Ogg file is a run of pages. A page belongs to one stream of the file and holds pieces of its
 * packets: a packet can go on over several pages, so its bytes needn't be together. The audio's
 * bytes are therefore counted as if the packets lay end to end ("the sound's bytes"), as macOS's
 * AudioFile counts them, and the runs below say where in the file each stretch of them is.
 * A page also tells the position in the sound its last whole packet ends at.
 *
 * Only the first stream that is sound is read, until its end; pages' checksums aren't checked. Both
 * are as on macOS.
 */
#include "AudioCodecs.h"
#include "AudioFileInternal.h"
#include <vorbis/codec.h>

/* A page's part of the sound's bytes. */
typedef struct {
    SInt64 start, at; /* among the sound's bytes, and in the file */
    UInt32 size;
} Run;

struct FinchOgg {
    UInt32 serial;
    bool chosen, ended, wants; /* a stream was found, was read to its end, and has a packet to be gone on with */
    Run *runs;
    size_t count, room;
    SInt64 pageAt;    /* where the next page is */
    SInt64 audioPage; /* and the first with sound */
    SInt64 bytes;     /* the sound's, whole packets and the piece of the last */
    SInt64 packetAt;  /* where the packet being put together starts */
    Buf packet;       /* it, while the headers are read; its first bytes only, after */
    UInt32 headers, headersWanted;
    Buf vorbisCookie[3], comments;
    vorbis_info vorbis;
    vorbis_comment comment;
    bool vorbisOpen;
    long lastBlock;
    SInt64 frames, positioned, position; /* all the packets', those up to the last position told, and that position */
    SInt64 start;                        /* the position the sound starts at */
    bool started;
    SInt32 preskip;
    SInt64 flacFrames;
    UInt32 cut;                          /* of the page the file ends in, where the sizes that aren't there start */
    UInt8 page[27 + 255 + 255 * 255];
};

enum {
    MostHeader = 16 << 20,  /* (a picture can be among the comments) */
    FirstVorbisFrames = 128 /* (the first Vorbis packet gives no sound yet, but macOS counts these, whatever its size) */
};

void
ogg_dispose(AudioFileID f)
{
    struct FinchOgg *o = f->ogg;
    if (!o)
        return;
    free(o->runs);
    free(o->packet.b);
    free(o->comments.b);
    for (int i = 0; i < 3; i++)
        free(o->vorbisCookie[i].b);
    if (o->vorbisOpen) {
        vorbis_comment_clear(&o->comment);
        vorbis_info_clear(&o->vorbis);
    }
    free(o);
    f->ogg = NULL;
}

/* --- comments --- */

/* What the info dictionary calls them. */
static CFStringRef
info_key(const char *name, size_t n)
{
    static const struct {
        const char *name;
        CFStringRef key;
    } names[] = {
        {"TITLE", CFSTR(kAFInfoDictionary_Title)},           {"ARTIST", CFSTR(kAFInfoDictionary_Artist)},
        {"ALBUM", CFSTR(kAFInfoDictionary_Album)},           {"COMPOSER", CFSTR(kAFInfoDictionary_Composer)},
        {"GENRE", CFSTR(kAFInfoDictionary_Genre)},           {"DATE", CFSTR(kAFInfoDictionary_RecordedDate)},
        {"COPYRIGHT", CFSTR(kAFInfoDictionary_Copyright)},   {"ISRC", CFSTR(kAFInfoDictionary_ISRC)},
        {"TRACKNUMBER", CFSTR(kAFInfoDictionary_TrackNumber)},
    };
    for (size_t i = 0; i < sizeof names / sizeof *names; i++)
        if (strlen(names[i].name) == n && !strncasecmp(names[i].name, name, n))
            return names[i].key;
    return NULL;
}

/* Who wrote the file, then a count and that many of "NAME=value", each after its length. */
static void
read_comments(AudioFileID f, const UInt8 *p, size_t n)
{
    if (n < 8)
        return;
    if (!f->ogg->comments.n)
        put(&f->ogg->comments, p, n);
    size_t at = 4, vendor = le32(p);
    if (vendor > n - 8)
        return;
    if (vendor && !f->encoder)
        f->encoder = CFStringCreateWithBytes(NULL, p + 4, (CFIndex)vendor, kCFStringEncodingUTF8, false);
    at += vendor;
    UInt32 count = le32(p + at);
    at += 4;
    for (UInt32 i = 0; i < count && n - at >= 4; i++) {
        size_t size = le32(p + at);
        at += 4;
        if (size > n - at)
            return;
        const char *text = (const char *)p + at, *equals = memchr(text, '=', size);
        CFStringRef key = equals ? info_key(text, (size_t)(equals - text)) : NULL;
        at += size;
        if (!key)
            continue;
        CFStringRef value = CFStringCreateWithBytes(NULL, (const UInt8 *)equals + 1, (const char *)p + at - equals - 1, kCFStringEncodingUTF8, false);
        if (!value)
            continue;
        if (!f->info)
            f->info = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        CFDictionarySetValue(f->info, key, value);
        CFRelease(value);
    }
}

/* --- the codecs' headers --- */

static void
set_layout(AudioFileID f, UInt32 channels)
{
    static const AudioChannelLayoutTag tags[9] = {0, kAudioChannelLayoutTag_Mono, kAudioChannelLayoutTag_Stereo, kAudioChannelLayoutTag_Ogg_3_0,
        kAudioChannelLayoutTag_Ogg_4_0, kAudioChannelLayoutTag_Ogg_5_0, kAudioChannelLayoutTag_Ogg_5_1, kAudioChannelLayoutTag_Ogg_6_1,
        kAudioChannelLayoutTag_Ogg_7_1};
    f->layout = calloc(1, sizeof(AudioChannelLayout));
    if (!f->layout)
        return;
    f->layoutSize = sizeof(AudioChannelLayout);
    f->layout->mChannelLayoutTag = f->format.mFormatID == kAudioFormatFLAC ? flac_layout(channels) : channels <= 8 ? tags[channels] : (kAudioChannelLayoutTag_Unknown | channels);
}

static OSStatus
vorbis_header(AudioFileID f, UInt32 which, const UInt8 *p, size_t n)
{
    struct FinchOgg *o = f->ogg;
    if (!which) {
        vorbis_info_init(&o->vorbis);
        vorbis_comment_init(&o->comment);
        o->vorbisOpen = true;
    }
    ogg_packet packet = {.packet = (UInt8 *)p, .bytes = (long)n, .b_o_s = !which, .packetno = which};
    if (vorbis_synthesis_headerin(&o->vorbis, &o->comment, &packet))
        return kAudioFileInvalidFileError;
    if (which == 1) { /* (the cookie's has who wrote the file, and no comments) */
        size_t vendor = n >= 15 ? le32(p + 7) : 0;
        if (vendor > n - 15)
            return kAudioFileInvalidFileError;
        put(&o->vorbisCookie[1], p, 11 + vendor);
        put(&o->vorbisCookie[1], "\0\0\0\0\1", 5);
    } else {
        put(&o->vorbisCookie[which], p, n);
    }
    if (!which) {
        if (o->vorbis.channels < 1 || o->vorbis.channels > 255 || o->vorbis.rate < 1)
            return kAudioFileUnsupportedDataFormatError;
        f->format = (AudioStreamBasicDescription){.mSampleRate = o->vorbis.rate, .mFormatID = kFinchAudioFormatVorbis, .mChannelsPerFrame = (UInt32)o->vorbis.channels};
        o->headersWanted = 3;
    } else if (which == 1) {
        read_comments(f, p + 7, n - 7);
    } else {
        /* the cookie: a count, the sizes of all but the last, in Ogg's way, and the three */
        Buf all = {0};
        put(&all, "\2", 1);
        for (int i = 0; i < 2; i++) {
            size_t left = o->vorbisCookie[i].n;
            for (; left >= 255; left -= 255)
                put(&all, "\xff", 1);
            put(&all, &(UInt8){(UInt8)left}, 1);
        }
        for (int i = 0; i < 3; i++)
            put(&all, o->vorbisCookie[i].b, o->vorbisCookie[i].n);
        f->cookie = CFDataCreate(NULL, all.b, (CFIndex)all.n);
        free(all.b);
    }
    return noErr;
}

static OSStatus
opus_header(AudioFileID f, UInt32 which, const UInt8 *p, size_t n)
{
    if (which) {
        if (n >= 8 && !memcmp(p, "OpusTags", 8))
            read_comments(f, p + 8, n - 8);
        return noErr;
    }
    /* (channels mapped another way than one or two are aren't opened) */
    if (n < 19 || p[8] >> 4 || !p[9] || p[9] > 2 || p[18])
        return kAudioFileUnsupportedDataFormatError;
    f->format = (AudioStreamBasicDescription){.mSampleRate = 48000, .mFormatID = kAudioFormatOpus, .mChannelsPerFrame = p[9]};
    f->cookie = CFDataCreate(NULL, p, (CFIndex)n);
    f->ogg->preskip = le16(p + 10);
    f->ogg->headersWanted = 2;
    return noErr;
}

static OSStatus
flac_in_ogg_header(AudioFileID f, UInt32 which, const UInt8 *p, size_t n)
{
    if (which) {
        if (n >= 4 && (p[0] & 0x7f) == 4)
            read_comments(f, p + 4, n - 4);
        if (n && p[0] & 0x80)
            f->ogg->headersWanted = which + 1;
        return noErr;
    }
    /* 0x7f "FLAC", a version, how many headers follow (0: not told), "fLaC" and the stream's information */
    if (n < 51 || p[5] != 1 || memcmp(p + 9, "fLaC", 4) || (p[13] & 0x7f))
        return kAudioFileInvalidFileError;
    static const UInt8 front[16] = {0, 0, 0, 50, 'd', 'f', 'L', 'a', 0, 0, 0, 0, 0, 0, 0, 34};
    const UInt8 *s = p + 17;
    UInt8 cookie[50];
    memcpy(cookie, front, 16);
    memcpy(cookie + 16, s, 34);
    f->cookie = CFDataCreate(NULL, cookie, 50);
    UInt32 bits = ((s[12] & 1u) << 4 | s[13] >> 4) + 1, count = be16(p + 7);
    f->format = (AudioStreamBasicDescription){s[10] << 12 | s[11] << 4 | s[12] >> 4, kAudioFormatFLAC,
        bits == 16 ? 1 : bits == 20 ? 2 : bits == 24 ? 3 : bits == 32 ? 4 : 0, 0, be16(s + 2), 0, (s[12] >> 1 & 7) + 1, 0, 0};
    f->ogg->flacFrames = (SInt64)(s[13] & 15) << 32 | be32(s + 14);
    f->ogg->headersWanted = p[13] & 0x80 ? 1 : count ? count + 1 : UINT32_MAX;
    return f->format.mSampleRate > 0 && f->format.mFramesPerPacket ? noErr : kAudioFileInvalidFileError;
}

static bool
is_vorbis(const UInt8 *p, size_t n)
{
    return n >= 7 && !memcmp(p, "\1vorbis", 7);
}

static bool
is_opus(const UInt8 *p, size_t n)
{
    return n >= 8 && !memcmp(p, "OpusHead", 8);
}

static bool
is_flac(const UInt8 *p, size_t n)
{
    return n >= 5 && !memcmp(p, "\177FLAC", 5);
}

static OSStatus
header(AudioFileID f, const UInt8 *p, size_t n)
{
    struct FinchOgg *o = f->ogg;
    UInt32 which = o->headers++;
    if (which ? f->format.mFormatID == kFinchAudioFormatVorbis : is_vorbis(p, n))
        return which < 3 ? vorbis_header(f, which, p, n) : noErr;
    if (which ? f->format.mFormatID == kAudioFormatOpus : is_opus(p, n))
        return opus_header(f, which, p, n);
    return flac_in_ogg_header(f, which, p, n);
}

/* --- packets --- */

static UInt32
opus_frames(const UInt8 *p, size_t n)
{
    if (!n)
        return 0;
    UInt32 kind = p[0] >> 3, each = kind < 12 ? (UInt32[]){480, 960, 1920, 2880}[kind & 3] : kind < 16 ? 480u << (kind & 1) : 120u << (kind & 3);
    UInt32 count = (p[0] & 3) == 0 ? 1 : (p[0] & 3) < 3 ? 2 : n > 1 ? p[1] & 63 : 0;
    return each * count;
}

/* A packet's first bytes say how much sound it adds. Vorbis's overlaps the one before: half of each. */
static UInt32
packet_frames(AudioFileID f, UInt8 *p, size_t n)
{
    struct FinchOgg *o = f->ogg;
    if (f->format.mFormatID == kAudioFormatOpus)
        return opus_frames(p, n);
    if (f->format.mFormatID != kFinchAudioFormatVorbis)
        return f->format.mFramesPerPacket;
    ogg_packet packet = {.packet = p, .bytes = (long)n};
    long block = vorbis_packet_blocksize(&o->vorbis, &packet);
    if (block <= 0)
        return 0;
    long frames = f->packetCount ? (o->lastBlock + block) / 4 : FirstVorbisFrames;
    o->lastBlock = block;
    return (UInt32)frames;
}

/* Forgets the pieces of a packet whose end isn't there. */
static void
drop_pieces(struct FinchOgg *o)
{
    while (o->count && o->runs[o->count - 1].start >= o->packetAt)
        o->count--;
    if (o->count && o->runs[o->count - 1].start + o->runs[o->count - 1].size > o->packetAt)
        o->runs[o->count - 1].size = (UInt32)(o->packetAt - o->runs[o->count - 1].start);
    o->bytes = o->packetAt;
    o->packet.n = 0;
    o->wants = false;
}

static bool
add_run(struct FinchOgg *o, SInt64 at, UInt32 size)
{
    Run *last = o->count ? o->runs + o->count - 1 : NULL;
    if (last && last->at + last->size == at && last->start + last->size == o->bytes) {
        last->size += size; /* (packets in the same page) */
        o->bytes += size;
        return true;
    }
    if (!size)
        return true;
    if (o->count == o->room) {
        size_t room = o->room ? o->room * 2 : 64;
        Run *grown = realloc(o->runs, room * sizeof *grown);
        if (!grown)
            return false;
        o->runs = grown, o->room = room;
    }
    o->runs[o->count++] = (Run){o->bytes, at, size};
    o->bytes += size;
    return true;
}

/* One page of the stream: its headers go to the codec, its sound's packets are listed. */
static OSStatus
take_page(AudioFileID f, SInt64 at, const UInt8 *page)
{
    struct FinchOgg *o = f->ogg;
    UInt32 segments = page[26];
    const UInt8 *lacing = page + 27, *body = lacing + segments;
    SInt64 bodyAt = at + 27 + segments;
    if (o->cut) /* (the pieces the file has) */
        segments = o->cut - 27;
    bool goesOn = page[5] & 1, sound = o->headers >= o->headersWanted;
    SInt64 position = (SInt64)((UInt64)le32(page + 10) << 32 | le32(page + 6)), before = o->frames;
    UInt32 i = 0, used = 0, ends = 0;
    if (o->wants && !goesOn)
        drop_pieces(o);
    if (goesOn && !o->wants) /* (its start is lost) */
        while (i < segments) {
            used += lacing[i];
            if (lacing[i++] < 255)
                break;
        }
    while (i < segments) {
        UInt32 from = used, size;
        bool whole = false;
        while (i < segments && !whole) {
            used += lacing[i];
            whole = lacing[i++] < 255;
        }
        size = used - from;
        if (!sound) {
            if (o->packet.n + size > MostHeader)
                return kAudioFileInvalidFileError;
            put(&o->packet, body + from, size);
        } else {
            if (!f->dataOffset)
                f->dataOffset = bodyAt + from, o->audioPage = at;
            if (o->packet.n < 2)
                put(&o->packet, body + from, size < 2 ? size : 2);
            if (!add_run(o, bodyAt + from, size))
                return kAudio_MemFullError;
        }
        o->wants = !whole;
        if (!whole)
            break;
        if (sound) {
            UInt32 frames = packet_frames(f, o->packet.b, o->packet.n);
            if (!add_packet(f, o->packetAt, (UInt32)(o->bytes - o->packetAt), frames))
                return kAudio_MemFullError;
            o->frames += frames;
            o->packetAt = o->bytes;
            f->dataSize = o->bytes;
            ends++;
        } else {
            OSStatus e = header(f, o->packet.b, o->packet.n);
            if (e)
                return e;
            sound = o->headers >= o->headersWanted;
        }
        o->packet.n = 0;
    }
    if (o->cut && o->started) /* (as far as what is there goes) */
        position = o->position + o->frames - o->positioned;
    if (ends && position >= 0) {
        if (!o->started)
            o->start = position - (o->frames - before) - (before - o->positioned), o->started = true;
        o->positioned = o->frames;
        o->position = position;
    }
    o->ended |= (page[5] & 4) != 0;
    return noErr;
}

/* Whether a page starts here: the first of one of the kinds of stream that are sound, when it's asked. */
static bool
starts_sound(const UInt8 *page)
{
    const UInt8 *body = page + 27 + page[26];
    UInt32 n = page[26] ? page[27] : 0;
    return (page[5] & 2) && (is_vorbis(body, n) || is_opus(body, n) || is_flac(body, n));
}

/* The next page that has come whole, from pageAt on: its size, 0 for none. Of one the file ends in, what is there. */
static UInt32
next_page(AudioFileID f, SInt64 size)
{
    struct FinchOgg *o = f->ogg;
    while (size - o->pageAt >= 27) {
        UInt32 got = 0, body = 0;
        if (raw_read(f, o->pageAt, 27 + 255, o->page, &got) || got < 27)
            return 0;
        if (memcmp(o->page, "OggS", 4) || o->page[4]) {
            /* (something else is between two pages) */
            UInt8 *next = got > 4 ? memmem(o->page + 1, got - 1, "OggS", 4) : NULL;
            o->pageAt += next ? next - o->page : got - 3;
            continue;
        }
        UInt32 head = 27 + (UInt32)o->page[26];
        if (got < head)
            return 0;
        for (UInt32 i = 27; i < head; i++)
            body += o->page[i];
        if (o->pageAt + head + body > size && !is_partial(f)) {
            SInt64 left = size - o->pageAt - head;
            UInt32 i = 27;
            for (body = 0; i < head && (SInt64)body + o->page[i] <= left; i++)
                body += o->page[i];
            memset(o->page + 6, 0xff, 8); /* (the position is the end's) */
            o->page[5] &= (UInt8)~4;
            o->cut = i;
        }
        if (o->pageAt + head + body > size || (body && !read_exact(f, o->pageAt + head, body, o->page + head)))
            return 0;
        return head + body;
    }
    return 0;
}

/* Reads on through the pages there are; the headers' only, or the sound's too. */
static OSStatus
read_pages(AudioFileID f, SInt64 size, bool sound)
{
    struct FinchOgg *o = f->ogg;
    UInt32 n;
    while (!o->ended && (sound || o->headers < o->headersWanted) && (n = next_page(f, size))) {
        SInt64 at = o->pageAt;
        o->pageAt += n;
        if (!o->chosen) {
            if (!starts_sound(o->page))
                continue;
            o->chosen = true;
            o->serial = le32(o->page + 14);
        } else if (le32(o->page + 14) != o->serial) {
            continue;
        }
        OSStatus e = take_page(f, at, o->page);
        if (e)
            return e;
    }
    return noErr;
}

/* The frames that count: Opus's header tells how many come first that don't, and the pages' positions the rest. */
static void
count_frames(AudioFileID f)
{
    struct FinchOgg *o = f->ogg;
    AudioFilePacketTableInfo *info = &f->packetInfo;
    SInt64 after = o->started ? o->frames - (o->position - o->start) : 0;
    memset(info, 0, sizeof *info);
    if (f->format.mFormatID == kAudioFormatFLAC) {
        if (o->flacFrames) {
            info->mNumberValidFrames = o->flacFrames;
            info->mRemainderFrames = (SInt32)((is_partial(f) ? (o->flacFrames + f->format.mFramesPerPacket - 1) / f->format.mFramesPerPacket * f->format.mFramesPerPacket
                                                             : total_frames(f)) - o->flacFrames);
        }
    } else if (f->packetCount) {
        bool opus = f->format.mFormatID == kAudioFormatOpus;
        info->mPrimingFrames = opus ? o->preskip : o->start < 0 ? (SInt32)-o->start : (SInt32)f->packets[0].mVariableFramesInPacket;
        info->mRemainderFrames = after > 0 ? (SInt32)after : 0;
        info->mNumberValidFrames = opus && o->started ? o->position - o->preskip - (o->start > 0 ? o->start : 0)
                                                      : o->frames - info->mPrimingFrames - info->mRemainderFrames;
        if (info->mNumberValidFrames < 0)
            info->mNumberValidFrames = 0;
    }
    f->havePacketInfo = f->format.mFormatID != kAudioFormatFLAC || o->flacFrames;
}

void
ogg_scan(AudioFileID f, SInt64 size)
{
    read_pages(f, size, true);
    count_frames(f);
}

OSStatus
ogg_parse(AudioFileID f)
{
    struct FinchOgg *o = f->ogg = calloc(1, sizeof *o);
    if (!o)
        return kAudio_MemFullError;
    o->headersWanted = 1;
    SInt64 size = raw_size(f);
    OSStatus e = read_pages(f, size, false);
    if (e)
        return e;
    if (o->headers < o->headersWanted) {
        /* (all that came was read, and more of a stream may still come) */
        return o->chosen || is_partial(f) ? kAudioFileInvalidFileError : kAudioFileUnsupportedDataFormatError;
    }
    set_layout(f, f->format.mChannelsPerFrame);
    if (is_partial(f) && !next_page(f, size)) /* (the sound's first page tells where it starts) */
        return kAudioFileInvalidFileError;
    ogg_scan(f, size);
    if (!f->dataOffset)
        f->dataOffset = o->pageAt;
    return noErr;
}

/* --- what the file tells --- */

Float64
ogg_duration(AudioFileID f)
{
    struct FinchOgg *o = f->ogg;
    if (f->format.mFormatID == kAudioFormatOpus)
        return (Float64)(f->packetInfo.mNumberValidFrames + (f->packetCount ? o->preskip : 0)) / 48000;
    if (f->format.mFormatID == kAudioFormatFLAC)
        return (Float64)(o->started ? o->position : o->flacFrames) / f->format.mSampleRate;
    return (Float64)f->packetInfo.mNumberValidFrames / f->format.mSampleRate;
}

/* Where a stream says the sound starts: at the page, not at the first packet in it. */
SInt64
ogg_first_page(AudioFileID f)
{
    return f->ogg->audioPage;
}

/* The comments as they are in the file, and where its sound's first page is, for AVFoundation. NULL when it isn't Ogg. */
CFDataRef FinchAudioFileCopyOggComments(AudioFileID f, SInt64 *soundAt);

CFDataRef
FinchAudioFileCopyOggComments(AudioFileID f, SInt64 *soundAt)
{
    if (!f || !f->ogg)
        return NULL;
    *soundAt = f->ogg->audioPage;
    return CFDataCreate(NULL, f->ogg->comments.b, (CFIndex)f->ogg->comments.n);
}

/* The run that has a byte of the sound. */
static size_t
run_of(struct FinchOgg *o, SInt64 byte)
{
    size_t low = 0, high = o->count;
    while (low + 1 < high) {
        size_t middle = (low + high) / 2;
        if (o->runs[middle].start <= byte)
            low = middle;
        else
            high = middle;
    }
    return low;
}

/* Reads the sound's bytes, wherever its pages are; how many is less than asked for only at the end. */
OSStatus
ogg_read(AudioFileID f, SInt64 at, UInt32 size, void *out, UInt32 *got)
{
    struct FinchOgg *o = f->ogg;
    UInt8 *to = out;
    *got = 0;
    for (size_t i = run_of(o, at); i < o->count && *got < size; i++) {
        SInt64 into = at + *got - o->runs[i].start;
        if (into < 0 || into >= o->runs[i].size)
            break;
        UInt32 n = o->runs[i].size - (UInt32)into;
        if (n > size - *got)
            n = size - *got;
        if (!read_exact(f, o->runs[i].at + into, n, to + *got))
            return kAudioFileInvalidFileError;
        *got += n;
    }
    return noErr;
}

/* How many packets from one on end in the page the first does; one that began in the page before is by itself. */
UInt32
ogg_packets_together(AudioFileID f, SInt64 packet)
{
    struct FinchOgg *o = f->ogg;
    const AudioStreamPacketDescription *p = f->packets;
    if (packet >= f->packetCount || !o->count)
        return 0;
    SInt64 last = p[packet].mStartOffset + p[packet].mDataByteSize;
    const Run *run = o->runs + run_of(o, last ? last - 1 : 0);
    if (p[packet].mStartOffset < run->start)
        return 1;
    SInt64 end = run->start + run->size;
    UInt32 n = 1;
    while (packet + n < f->packetCount && p[packet + n].mStartOffset + p[packet + n].mDataByteSize <= end)
        n++;
    return n;
}

/* --- packets of varying lengths, and the frames they start at --- */

SInt64
varying_frame(AudioFileID f, SInt64 packet)
{
    SInt64 frames = 0;
    for (SInt64 i = 0; i < packet && i < f->packetCount; i++)
        frames += f->packets[i].mVariableFramesInPacket;
    return frames;
}

/* The packet a frame is in, and where that starts; false past the end. */
bool
varying_packet(AudioFileID f, SInt64 frame, SInt64 *packet, SInt64 *start)
{
    SInt64 at = 0;
    for (SInt64 i = 0; i < f->packetCount; i++) {
        UInt32 n = f->packets[i].mVariableFramesInPacket;
        if (frame < at + n) {
            *packet = i, *start = at;
            return true;
        }
        at += n;
    }
    return false;
}
