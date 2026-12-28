/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The audio files that hold compressed packets: MPEG-4 (M4A, M4B, MP4, 3GP), read and
 * written, with AAC, Apple Lossless or FLAC; ADTS and FLAC streams, read and written; MPEG
 * layers I to III, read; and what CAF needs for them. Which type takes which format, where
 * the priming frames are kept (an edit list, or iTunes' iTunSMPB note in M4A files), and
 * what the properties say are Apple's (macOS 26.4, audiocodec-test.c). The packets are
 * written as they come, and the tables when the file is closed: before the audio if they
 * fit in the room left there, else after it. Fragmented MPEG-4 files aren't read.
 */
#include "AACDecoder.h"
#include "AudioCodecs.h"
#include "AudioFileInternal.h"
#include <ctype.h>

bool
is_mpeg4_type(AudioFileTypeID type)
{
    return type == kAudioFileM4AType || type == kAudioFileM4BType || type == kAudioFileMPEG4Type || type == kAudioFile3GPType ||
           type == kAudioFile3GP2Type;
}

bool
compressed_type_takes(AudioFileTypeID type, const AudioStreamBasicDescription *a)
{
    UInt32 id = a->mFormatID;
    switch (type) {
    case kAudioFileM4AType:
    case kAudioFileMPEG4Type: return id == kAudioFormatMPEG4AAC || id == kAudioFormatAppleLossless || id == kAudioFormatFLAC;
    case kAudioFileM4BType:
    case kAudioFile3GPType:
    case kAudioFile3GP2Type:
    case kAudioFileAAC_ADTSType: return id == kAudioFormatMPEG4AAC;
    case kAudioFileFLACType: return id == kAudioFormatFLAC;
    case kAudioFileAIFCType: return id == kAudioFormatAppleIMA4;
    case kFinchAudioFileOggType: return id == kAudioFormatOpus || id == kAudioFormatFLAC || id == kFinchAudioFormatVorbis; /* (read only) */
    case kAudioFileCAFType: return true;
    default: return false;
    }
}

SInt64
total_frames(AudioFileID f)
{
    if (f->format.mFramesPerPacket)
        return f->packetCount * f->format.mFramesPerPacket;
    SInt64 frames = 0;
    for (SInt64 i = 0; i < f->packetCount; i++)
        frames += f->packets[i].mVariableFramesInPacket;
    return frames;
}

/* Where a packet's bytes start, from the start of the audio's. */
SInt64
packet_byte(AudioFileID f, SInt64 packet)
{
    if (packet < f->packetCount)
        return f->packets[packet].mStartOffset;
    return f->packetCount ? f->packets[f->packetCount - 1].mStartOffset + f->packets[f->packetCount - 1].mDataByteSize : 0;
}

bool
add_packet(AudioFileID f, SInt64 offset, UInt32 size, UInt32 frames)
{
    if (f->packetCount == f->packetCapacity) {
        SInt64 capacity = f->packetCapacity ? f->packetCapacity * 2 : 256;
        AudioStreamPacketDescription *grown = realloc(f->packets, (size_t)capacity * sizeof *grown);
        if (!grown)
            return false;
        f->packets = grown, f->packetCapacity = capacity;
    }
    f->packets[f->packetCount++] = (AudioStreamPacketDescription){offset, f->format.mFramesPerPacket ? 0 : frames, size};
    if (size > f->maxPacketSize)
        f->maxPacketSize = size;
    return true;
}

OSStatus
read_varying_packets(AudioFileID f, SInt64 start, UInt32 *packets, UInt32 *bytes, AudioStreamPacketDescription *descriptions, void *out)
{
    UInt32 room = *bytes, n = 0;
    UInt64 used = 0;
    const AudioStreamPacketDescription *p = f->packets + start;
    /* (a framed file's headers come along; the rest is packed, wherever the packets are) */
    for (; n < *packets; n++) {
        UInt64 at = f->framed ? (UInt64)(p[n].mStartOffset - p[0].mStartOffset) : used;
        if (at + p[n].mDataByteSize > room)
            break;
        used = at + p[n].mDataByteSize;
        if (descriptions)
            descriptions[n] = (AudioStreamPacketDescription){(SInt64)at, p[n].mVariableFramesInPacket, p[n].mDataByteSize};
    }
    *packets = n;
    *bytes = (UInt32)used;
    if (!out || !n)
        return noErr;
    if (f->ogg) {
        UInt32 got;
        OSStatus e = ogg_read(f, p[0].mStartOffset, (UInt32)used, out, &got);
        return e ? e : got == used ? noErr : kAudioFileInvalidFileError;
    }
    if (f->framed)
        return read_exact(f, f->dataOffset + p[0].mStartOffset, (UInt32)used, out) ? noErr : kAudioFileInvalidFileError;
    UInt8 *to = out;
    for (UInt32 i = 0, j; i < n; i = j) {
        UInt64 run = p[i].mDataByteSize;
        for (j = i + 1; j < n && p[j].mStartOffset == p[i].mStartOffset + (SInt64)run; j++)
            run += p[j].mDataByteSize;
        if (run && !read_exact(f, f->dataOffset + p[i].mStartOffset, (UInt32)run, to))
            return kAudioFileInvalidFileError;
        to += run;
    }
    return noErr;
}

static UInt32 adts_packet_header(AudioFileID f, UInt32 size, UInt8 h[7]);

/* Packets are added at the end; those already written can't be changed. */
OSStatus
write_varying_packets(AudioFileID f, UInt32 bytes, const AudioStreamPacketDescription *descriptions, SInt64 start, UInt32 *packets, const void *data)
{
    UInt32 count = *packets;
    *packets = 0;
    if (!f->writable)
        return kAudioFilePermissionsError;
    if (!descriptions)
        return kAudio_ParamError;
    if (start != f->packetCount)
        return kAudioFileInvalidPacketOffsetError;
    for (UInt32 i = 0; i < count; i++) {
        const AudioStreamPacketDescription *d = &descriptions[i];
        if (d->mStartOffset < 0 || (UInt64)d->mStartOffset + d->mDataByteSize > bytes)
            return kAudioFileInvalidPacketOffsetError;
        if (f->type == kAudioFileAAC_ADTSType) {
            UInt8 h[7];
            if (!adts_packet_header(f, d->mDataByteSize, h))
                return kAudioFileUnsupportedDataFormatError;
            if (raw_write(f, f->dataOffset + f->dataSize, 7, h))
                return kAudioFileUnspecifiedError;
            f->dataSize += 7;
        }
        OSStatus e = raw_write(f, f->dataOffset + f->dataSize, d->mDataByteSize, (const UInt8 *)data + d->mStartOffset);
        if (e)
            return e;
        if (!add_packet(f, f->dataSize, d->mDataByteSize, d->mVariableFramesInPacket))
            return kAudio_MemFullError;
        f->dataSize += d->mDataByteSize;
        f->dirty = true;
        ++*packets;
    }
    return noErr;
}

/* The frames that count, when nobody said: all of them. */
static AudioFilePacketTableInfo
packet_info(AudioFileID f)
{
    return f->havePacketInfo ? f->packetInfo : (AudioFilePacketTableInfo){total_frames(f), 0, 0};
}

/* --- CAF --- */

static void
put_length(Buf *o, uint64_t v)
{
    UInt8 b[10];
    int n = 0;
    do
        b[n++] = (UInt8)(v & 0x7f);
    while (v >>= 7);
    while (n--)
        put(o, &(UInt8){(UInt8)(b[n] | (n ? 0x80 : 0))}, 1);
}

static void
caf_packets(AudioFileID f, Buf *o)
{
    AudioFilePacketTableInfo info = packet_info(f);
    Buf table = {0};
    for (SInt64 i = 0; i < f->packetCount; i++) {
        put_length(&table, f->packets[i].mDataByteSize);
        if (!f->format.mFramesPerPacket)
            put_length(&table, f->packets[i].mVariableFramesInPacket);
    }
    put(o, "pakt", 4);
    put_be64(o, 24 + table.n);
    put_be64(o, (uint64_t)f->packetCount); /* (none are listed if they're all alike) */
    put_be64(o, (uint64_t)info.mNumberValidFrames);
    put_be32(o, (uint32_t)info.mPrimingFrames);
    put_be32(o, (uint32_t)info.mRemainderFrames);
    if (table.n)
        put(o, table.b, table.n);
    free(table.b);
}

static void
caf_front(AudioFileID f, Buf *o, bool packets)
{
    const AudioStreamBasicDescription *a = &f->format;
    put(o, "caff", 4);
    put_be16(o, 1);
    put_be16(o, 0);
    put(o, "desc", 4);
    put_be64(o, 32);
    put_be_double(o, a->mSampleRate);
    put_be32(o, a->mFormatID);
    put_be32(o, a->mFormatFlags);
    put_be32(o, a->mBytesPerPacket);
    put_be32(o, a->mFramesPerPacket);
    put_be32(o, a->mChannelsPerFrame);
    put_be32(o, a->mBitsPerChannel);
    if (f->cookie) {
        put(o, "kuki", 4);
        put_be64(o, (uint64_t)CFDataGetLength(f->cookie));
        put(o, CFDataGetBytePtr(f->cookie), (size_t)CFDataGetLength(f->cookie));
    }
    AudioChannelLayoutTag tag = a->mBytesPerPacket ? 0 : a->mChannelsPerFrame == 1 ? kAudioChannelLayoutTag_Mono : a->mChannelsPerFrame == 2 ? kAudioChannelLayoutTag_Stereo : 0;
    if (f->layout || tag) {
        UInt32 n = f->layout && f->layout->mChannelLayoutTag == kAudioChannelLayoutTag_UseChannelDescriptions ? f->layout->mNumberChannelDescriptions : 0;
        put(o, "chan", 4);
        put_be64(o, 12 + 20 * n);
        put_be32(o, f->layout ? f->layout->mChannelLayoutTag : tag);
        put_be32(o, f->layout ? f->layout->mChannelBitmap : 0);
        put_be32(o, n);
        for (UInt32 i = 0; i < n; i++) {
            const AudioChannelDescription *d = &f->layout->mChannelDescriptions[i];
            uint32_t at[3];
            memcpy(at, d->mCoordinates, 12);
            put_be32(o, d->mChannelLabel);
            put_be32(o, d->mChannelFlags);
            for (int k = 0; k < 3; k++)
                put_be32(o, at[k]);
        }
    }
    FinchPutInfoChunk(f, o);
    if (packets)
        caf_packets(f, o);
}

enum { CAFRoom = 0x7000 };

static void
caf_fill(AudioFileID f, Buf *o, uint64_t size)
{
    size_t room = (size_t)f->dataOffset - o->n;
    put(o, "free", 4);
    put_be64(o, room - 28);
    put_zeros(o, room - 28);
    put(o, "data", 4);
    f->headerDataSizeAt = (SInt64)o->n;
    put_be64(o, size + 4);
    put_be32(o, size ? 1 : 0); /* (edited once) */
}

void
caf_compressed_header(AudioFileID f, Buf *o)
{
    f->dataOffset = CAFRoom;
    caf_front(f, o, false);
    caf_fill(f, o, 0);
}

void
caf_compressed_sizes(AudioFileID f)
{
    Buf o = {0}, after = {0};
    caf_front(f, &o, true);
    if (o.n + 28 > (size_t)f->dataOffset) {
        o.n = 0;
        caf_front(f, &o, false);
        caf_packets(f, &after);
    }
    if (o.n + 28 <= (size_t)f->dataOffset) {
        caf_fill(f, &o, (uint64_t)f->dataSize);
        raw_write(f, 0, (UInt32)o.n, o.b);
        if (after.n)
            raw_write(f, f->dataOffset + f->dataSize, (UInt32)after.n, after.b);
    }
    free(o.b);
    free(after.b);
}

/* --- MPEG-4 --- */

/* Starts a box, whose size is filled in by its end. */
static size_t
box(Buf *o, const char type[4])
{
    size_t at = o->n;
    put_be32(o, 0);
    put(o, type, 4);
    return at;
}

static void
end_box(Buf *o, size_t at)
{
    uint32_t n = (uint32_t)(o->n - at);
    o->b[at] = (UInt8)(n >> 24), o->b[at + 1] = (UInt8)(n >> 16), o->b[at + 2] = (UInt8)(n >> 8), o->b[at + 3] = (UInt8)n;
}

static void
put_matrix(Buf *o)
{
    static const uint32_t unit[9] = {0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x40000000};
    for (int i = 0; i < 9; i++)
        put_be32(o, unit[i]);
}

static void
mpeg4_brands(AudioFileID f, Buf *o)
{
    size_t ftyp = box(o, "ftyp");
    switch (f->type) {
    case kAudioFileM4AType:
    case kAudioFileM4BType:
        put(o, f->type == kAudioFileM4AType ? "M4A \0\0\0\0M4A " : "M4B \0\0\0\0M4B ", 12);
        put(o, "mp42isom", 8);
        break;
    case kAudioFile3GPType: put(o, "3gp5\0\0\0\0" "3gp43gp5", 16); break;
    case kAudioFile3GP2Type: put(o, "3g2a\0\0\0\0" "3g2aisom", 16); break;
    default: put(o, "mp42\0\0\0\0mp42isom", 16); break;
    }
    end_box(o, ftyp);
}

static void
mpeg4_sample_entry(AudioFileID f, Buf *o)
{
    const AudioStreamBasicDescription *a = &f->format;
    bool aac = a->mFormatID == kAudioFormatMPEG4AAC, flac = a->mFormatID == kAudioFormatFLAC;
    size_t entry = box(o, aac ? "mp4a" : flac ? "fLaC" : "alac");
    put_zeros(o, 6);
    put_be16(o, 1);
    put_zeros(o, 8);
    put_be16(o, a->mChannelsPerFrame);
    put_be16(o, flac ? 0 : 16);
    put_be32(o, 0);
    put_be32(o, a->mSampleRate < 65536 ? (uint32_t)a->mSampleRate << 16 : 0);
    if (f->cookie) {
        const UInt8 *cookie = CFDataGetBytePtr(f->cookie);
        size_t n = (size_t)CFDataGetLength(f->cookie);
        if (flac) {
            put(o, cookie, n); /* (the cookie is the box) */
        } else {
            size_t inner = box(o, aac ? "esds" : "alac");
            put_be32(o, 0);
            put(o, cookie, n);
            end_box(o, inner);
        }
    }
    end_box(o, entry);
}

static void
mpeg4_movie(AudioFileID f, Buf *o)
{
    static const UInt8 zeros[16];
    const AudioStreamBasicDescription *a = &f->format;
    AudioFilePacketTableInfo info = packet_info(f);
    uint32_t scale = (uint32_t)a->mSampleRate, perPacket = a->mFramesPerPacket ? a->mFramesPerPacket : 1, n = (uint32_t)f->packetCount;
    uint32_t date = (uint32_t)(CFAbsoluteTimeGetCurrent() + 3061152000.0); /* (since 1904) */
    bool noted = f->type == kAudioFileM4AType || f->type == kAudioFileM4BType, aac = a->mFormatID == kAudioFormatMPEG4AAC;
    /* A lossless format's last packet is as short as its frames; AAC's packets are all whole. */
    uint32_t last = n && !aac && info.mRemainderFrames > 0 && (uint32_t)info.mRemainderFrames < perPacket ? perPacket - (uint32_t)info.mRemainderFrames : perPacket;
    uint64_t media = n ? (uint64_t)(n - 1) * perPacket + last : 0, shown = noted ? media : (uint64_t)info.mNumberValidFrames;

    size_t moov = box(o, "moov"), at = box(o, "mvhd");
    put_be32(o, 0);
    put_be32(o, date), put_be32(o, date);
    put_be32(o, scale), put_be32(o, (uint32_t)shown);
    put_be32(o, 0x10000), put_be16(o, 0x100);
    put_zeros(o, 10);
    put_matrix(o);
    put_zeros(o, 24);
    put_be32(o, 2);
    end_box(o, at);

    size_t trak = box(o, "trak");
    at = box(o, "tkhd");
    put_be32(o, 7);
    put_be32(o, date), put_be32(o, date);
    put_be32(o, 1), put_be32(o, 0);
    put_be32(o, (uint32_t)shown);
    put_zeros(o, 12);
    put_be16(o, 0x100), put_be16(o, 0);
    put_matrix(o);
    put_zeros(o, 8);
    end_box(o, at);
    if (!noted) {
        size_t edts = box(o, "edts");
        at = box(o, "elst");
        put_be32(o, 0), put_be32(o, 1);
        put_be32(o, (uint32_t)shown), put_be32(o, (uint32_t)info.mPrimingFrames), put_be32(o, 0x10000);
        end_box(o, at);
        end_box(o, edts);
    }
    size_t mdia = box(o, "mdia");
    at = box(o, "mdhd");
    put_be32(o, 0);
    put_be32(o, date), put_be32(o, date);
    put_be32(o, scale), put_be32(o, (uint32_t)media);
    put_be32(o, 0x55c40000); /* (no language) */
    end_box(o, at);
    at = box(o, "hdlr");
    put_zeros(o, 8);
    put(o, "soun", 4);
    put_zeros(o, 14);
    end_box(o, at);
    size_t minf = box(o, "minf");
    at = box(o, "smhd");
    put_zeros(o, 8);
    end_box(o, at);
    size_t dinf = box(o, "dinf");
    at = box(o, "dref");
    put_be32(o, 0), put_be32(o, 1);
    size_t url = box(o, "url ");
    put_be32(o, 1);
    end_box(o, url);
    end_box(o, at);
    end_box(o, dinf);

    size_t stbl = box(o, "stbl");
    at = box(o, "stsd");
    put_be32(o, 0), put_be32(o, 1);
    mpeg4_sample_entry(f, o);
    end_box(o, at);
    if (aac && !noted && n) {
        /* each packet needs the one before it */
        at = box(o, "sgpd");
        put_be32(o, 0x1000000), put(o, "roll", 4), put_be32(o, 2), put_be32(o, 1), put_be16(o, 0xffff);
        end_box(o, at);
        at = box(o, "sbgp");
        put_be32(o, 0), put(o, "roll", 4), put_be32(o, 1), put_be32(o, n), put_be32(o, 1);
        end_box(o, at);
    }
    at = box(o, "stts");
    put_be32(o, 0);
    if (last == perPacket || n < 2) {
        put_be32(o, n ? 1 : 0);
        if (n)
            put_be32(o, n), put_be32(o, last);
    } else {
        put_be32(o, 2);
        put_be32(o, n - 1), put_be32(o, perPacket);
        put_be32(o, 1), put_be32(o, last);
    }
    end_box(o, at);
    /* chunks of half a second */
    uint32_t each = (uint32_t)ceil(a->mSampleRate / 2 / perPacket);
    if (!each)
        each = 1;
    uint32_t chunks = (n + each - 1) / each, rest = n % each;
    at = box(o, "stsc");
    put_be32(o, 0);
    put_be32(o, !n ? 0 : rest && chunks > 1 ? 2 : 1);
    if (n)
        put_be32(o, 1), put_be32(o, chunks > 1 || !rest ? each : rest), put_be32(o, 1);
    if (rest && chunks > 1)
        put_be32(o, chunks), put_be32(o, rest), put_be32(o, 1);
    end_box(o, at);
    at = box(o, "stsz");
    put_be32(o, 0), put_be32(o, 0), put_be32(o, n);
    for (uint32_t i = 0; i < n; i++)
        put_be32(o, f->packets[i].mDataByteSize);
    end_box(o, at);
    bool wide = f->dataOffset + f->dataSize > UINT32_MAX;
    at = box(o, wide ? "co64" : "stco");
    put_be32(o, 0), put_be32(o, chunks);
    for (uint32_t i = 0; i < n; i += each) {
        uint64_t where = (uint64_t)(f->dataOffset + f->packets[i].mStartOffset);
        if (wide)
            put_be64(o, where);
        else
            put_be32(o, (uint32_t)where);
    }
    end_box(o, at);
    end_box(o, stbl);
    end_box(o, minf);
    end_box(o, mdia);
    end_box(o, trak);
    if (noted) {
        char text[128];
        size_t udta = box(o, "udta"), meta = box(o, "meta");
        put_be32(o, 0);
        at = box(o, "hdlr");
        put_zeros(o, 8);
        put(o, "mdirappl", 8);
        put(o, zeros, 10);
        end_box(o, at);
        size_t ilst = box(o, "ilst"), item = box(o, "----");
        at = box(o, "mean");
        put_be32(o, 0), put(o, "com.apple.iTunes", 16);
        end_box(o, at);
        at = box(o, "name");
        put_be32(o, 0), put(o, "iTunSMPB", 8);
        end_box(o, at);
        at = box(o, "data");
        put_be32(o, 1), put_be32(o, 0);
        int length = snprintf(text, sizeof text, " 00000000 %08X %08X %016llX", (unsigned)info.mPrimingFrames, (unsigned)info.mRemainderFrames,
                              (unsigned long long)info.mNumberValidFrames);
        put(o, text, (size_t)length);
        for (int i = 0; i < 8; i++)
            put(o, " 00000000", 9);
        end_box(o, at);
        end_box(o, item);
        FinchPutItems(f, o);
        end_box(o, ilst);
        end_box(o, meta);
        end_box(o, udta);
    }
    end_box(o, moov);
}

/* Fills up to the audio, and starts the box it's in. */
static void
mpeg4_fill(AudioFileID f, Buf *o)
{
    bool wide = f->dataSize + 16 > UINT32_MAX;
    size_t room = (size_t)f->dataOffset - o->n - (wide ? 16 : 8);
    put_be32(o, (uint32_t)room);
    put(o, "free", 4);
    put_zeros(o, room - 8);
    put_be32(o, wide ? 1 : (uint32_t)(f->dataSize + 8));
    put(o, "mdat", 4);
    if (wide)
        put_be64(o, (uint64_t)f->dataSize + 16);
}

void
mpeg4_header(AudioFileID f, Buf *o)
{
    f->dataOffset = f->format.mFormatID == kAudioFormatMPEG4AAC ? 0xe000 : f->format.mFormatID == kAudioFormatFLAC ? 0x4000 : 0x5000;
    mpeg4_brands(f, o);
    mpeg4_fill(f, o);
}

void
mpeg4_sizes(AudioFileID f)
{
    Buf o = {0}, after = {0};
    mpeg4_brands(f, &o);
    mpeg4_movie(f, &o);
    if (o.n + 24 > (size_t)f->dataOffset) {
        o.n = 0;
        mpeg4_brands(f, &o);
        mpeg4_movie(f, &after);
    }
    mpeg4_fill(f, &o);
    raw_write(f, 0, (UInt32)o.n, o.b);
    if (after.n)
        raw_write(f, f->dataOffset + f->dataSize, (UInt32)after.n, after.b);
    free(o.b);
    free(after.b);
}

typedef struct {
    const UInt8 *p, *end;
} Span;

/* The next box of a span: its type (0 at the end) and what's in it. */
static uint32_t
next_box(Span *from, Span *in)
{
    size_t left = (size_t)(from->end - from->p), head = 8;
    if (left < 8)
        return 0;
    uint64_t n = be32(from->p);
    uint32_t type = be32(from->p + 4);
    if (n == 1) {
        if (left < 16)
            return 0;
        n = be64(from->p + 8), head = 16;
    } else if (!n) {
        n = left;
    }
    if (n < head || n > left)
        return 0;
    *in = (Span){from->p + head, from->p + n};
    from->p += n;
    return type;
}

static bool
find_box(Span in, uint32_t type, Span *found)
{
    uint32_t t;
    while ((t = next_box(&in, found)))
        if (t == type)
            return true;
    return false;
}

static size_t
length(Span s)
{
    return (size_t)(s.end - s.p);
}

/* AAC's format is its Low Complexity core's, even if a High-Efficiency decoder makes more of it: the format list says so. */
static bool
aac_format(const UInt8 *bytes, UInt32 size, AudioStreamBasicDescription *a)
{
    AACConfig config;
    if (!AACParseConfig(bytes, size, &config) || config.objectType != 2)
        return false;
    a->mFormatID = kAudioFormatMPEG4AAC;
    a->mFramesPerPacket = 1024;
    a->mSampleRate = config.sampleRate;
    if (config.channels)
        a->mChannelsPerFrame = config.channels;
    return true;
}

static OSStatus
mpeg4_entry(AudioFileID f, Span entry, uint32_t type)
{
    AudioStreamBasicDescription *a = &f->format;
    if (length(entry) < 28)
        return kAudioFileInvalidFileError;
    uint32_t version = be16(entry.p + 8);
    a->mChannelsPerFrame = be16(entry.p + 16);
    a->mSampleRate = be32(entry.p + 24) / 65536.0;
    Span in = {entry.p + 28 + (version == 1 ? 16 : version == 2 ? 36 : 0), entry.end}, extra, wave;
    if (in.p > in.end)
        return kAudioFileInvalidFileError;
    if (type == 'mp4a') {
        if (!find_box(in, 'esds', &extra) && !(find_box(in, 'wave', &wave) && find_box(wave, 'esds', &extra)))
            return kAudioFileInvalidFileError;
        if (length(extra) < 6)
            return kAudioFileInvalidFileError;
        const UInt8 *cookie = extra.p + 4;
        UInt32 size = (UInt32)length(extra) - 4, n = 0;
        const UInt8 *config = FinchAACFindConfig(cookie, size, &n);
        if (!config || !aac_format(config, n, a))
            return kAudioFileUnsupportedDataFormatError;
        f->cookie = CFDataCreate(NULL, cookie, size);
        return noErr;
    }
    if (type == 'alac') {
        if (!find_box(in, 'alac', &extra) && !(find_box(in, 'wave', &wave) && find_box(wave, 'alac', &extra)))
            return kAudioFileInvalidFileError;
        if (length(extra) < 28)
            return kAudioFileInvalidFileError;
        const UInt8 *c = extra.p + 4;
        a->mFormatID = kAudioFormatAppleLossless;
        a->mFramesPerPacket = be32(c);
        a->mFormatFlags = c[5] == 16 ? 1 : c[5] == 20 ? 2 : c[5] == 24 ? 3 : c[5] == 32 ? 4 : 0;
        a->mChannelsPerFrame = c[9];
        a->mSampleRate = be32(c + 20);
        f->cookie = CFDataCreate(NULL, c, (CFIndex)length(extra) - 4);
        return a->mFramesPerPacket ? noErr : kAudioFileInvalidFileError;
    }
    if (type == 'fLaC') {
        if (!find_box(in, 'dfLa', &extra) || length(extra) < 42)
            return kAudioFileInvalidFileError;
        const UInt8 *s = extra.p + 8;
        UInt32 bits = ((s[12] & 1u) << 4 | s[13] >> 4) + 1;
        a->mFormatID = kAudioFormatFLAC;
        a->mFramesPerPacket = be16(s + 2);
        a->mFormatFlags = bits == 16 ? 1 : bits == 20 ? 2 : bits == 24 ? 3 : bits == 32 ? 4 : 0;
        a->mChannelsPerFrame = (s[12] >> 1 & 7) + 1;
        a->mSampleRate = s[10] << 12 | s[11] << 4 | s[12] >> 4;
        f->cookie = CFDataCreate(NULL, extra.p - 8, (CFIndex)length(extra) + 8);
        return noErr;
    }
    return kAudioFileUnsupportedDataFormatError;
}

/* The sample table: every packet's place and size. */
static OSStatus
mpeg4_table(AudioFileID f, Span stbl, uint64_t *duration)
{
    Span sizes, chunks, offsets, times;
    bool wide = false;
    if (!find_box(stbl, 'stsz', &sizes) || !find_box(stbl, 'stsc', &chunks) || !find_box(stbl, 'stts', &times))
        return kAudioFileInvalidFileError;
    if (!find_box(stbl, 'stco', &offsets)) {
        wide = true;
        if (!find_box(stbl, 'co64', &offsets))
            return kAudioFileInvalidFileError;
    }
    if (length(sizes) < 12 || length(chunks) < 8 || length(offsets) < 8 || length(times) < 8)
        return kAudioFileInvalidFileError;
    uint32_t constant = be32(sizes.p + 4), n = be32(sizes.p + 8), runs = be32(chunks.p + 4), count = be32(offsets.p + 4), i = 0;
    if ((!constant && n > (length(sizes) - 12) / 4) || runs > (length(chunks) - 8) / 12 || count > (length(offsets) - 8) / (wide ? 8 : 4))
        return kAudioFileInvalidFileError;
    SInt64 total = 0;
    for (uint32_t chunk = 1, run = 0; chunk <= count && i < n; chunk++) {
        while (run + 1 < runs && be32(chunks.p + 8 + 12 * (run + 1)) <= chunk)
            run++;
        if (run >= runs)
            break;
        const UInt8 *o = offsets.p + 8 + (size_t)(chunk - 1) * (wide ? 8 : 4);
        SInt64 at = (SInt64)(wide ? be64(o) : be32(o));
        if (chunk == 1)
            f->dataOffset = at;
        for (uint32_t k = be32(chunks.p + 8 + 12 * run + 4); k && i < n; k--, i++) {
            uint32_t size = constant ? constant : be32(sizes.p + 12 + 4 * (size_t)i);
            if (!add_packet(f, at - f->dataOffset, size, 0))
                return kAudio_MemFullError;
            at += size, total += size;
        }
    }
    f->dataSize = total;
    *duration = 0;
    uint32_t entries = be32(times.p + 4);
    for (uint32_t k = 0; k < entries && 8 + 8 * ((size_t)k + 1) <= length(times); k++)
        *duration += (uint64_t)be32(times.p + 8 + 8 * (size_t)k) * be32(times.p + 12 + 8 * (size_t)k);
    return i == n ? noErr : kAudioFileInvalidFileError;
}

/* iTunes' note of the priming and remainder frames. */
static bool
read_note(Span moov, AudioFilePacketTableInfo *info)
{
    Span udta, meta, ilst, item, in;
    if (!find_box(moov, 'udta', &udta) || !find_box(udta, 'meta', &meta) || length(meta) < 4)
        return false;
    meta.p += 4;
    if (!find_box(meta, 'ilst', &ilst))
        return false;
    uint32_t type;
    while ((type = next_box(&ilst, &item))) {
        char text[128] = "";
        unsigned zero, priming, remainder;
        unsigned long long valid;
        if (type != '----' || !find_box(item, 'name', &in) || length(in) != 12 || memcmp(in.p + 4, "iTunSMPB", 8) ||
            !find_box(item, 'data', &in) || length(in) < 9)
            continue;
        memcpy(text, in.p + 8, length(in) - 8 < sizeof text - 1 ? length(in) - 8 : sizeof text - 1);
        if (sscanf(text, " %x %x %x %llx", &zero, &priming, &remainder, &valid) != 4)
            return false;
        *info = (AudioFilePacketTableInfo){(SInt64)valid, (SInt32)priming, (SInt32)remainder};
        return true;
    }
    return false;
}

/* iTunes' items that say what the file is. */
static void
read_items(AudioFileID f, Span moov)
{
    Span udta, meta, ilst, item, in;
    if (!find_box(moov, 'udta', &udta) || !find_box(udta, 'meta', &meta) || length(meta) < 4)
        return;
    meta.p += 4;
    if (!find_box(meta, 'ilst', &ilst))
        return;
    uint32_t type;
    while ((type = next_box(&ilst, &item)))
        if (find_box(item, 'data', &in) && length(in) >= 8)
            FinchTellItem(f, type, be32(in.p), in.p + 8, length(in) - 8);
}

OSStatus
mpeg4_parse(AudioFileID f)
{
    SInt64 size = raw_size(f), at = 0;
    UInt8 *bytes = NULL;
    Span moov = {0}, trak, in = {0}, mdia, hdlr, minf, stbl, stsd, entry;
    UInt8 h[16];
    while (at + 8 <= size && !bytes) {
        if (!read_exact(f, at, 8, h))
            break;
        uint64_t n = be32(h);
        SInt64 head = 8;
        if (n == 1) {
            if (!read_exact(f, at + 8, 8, h + 8))
                break;
            n = be64(h + 8), head = 16;
        } else if (!n) {
            n = (uint64_t)(size - at);
        }
        if (n < (uint64_t)head || n > INT64_MAX - (uint64_t)at)
            break;
        if (be32(h + 4) == 'moov') {
            if (n > (uint64_t)(size - at) || n > INT32_MAX || !(bytes = malloc((size_t)n)))
                break;
            if (!read_exact(f, at + head, (UInt32)(n - (uint64_t)head), bytes)) {
                free(bytes);
                return kAudioFileInvalidFileError;
            }
            moov = (Span){bytes, bytes + n - head};
        }
        at += (SInt64)n;
    }
    if (!bytes)
        return kAudioFileInvalidFileError;
    OSStatus status = kAudioFileInvalidFileError;
    in = moov;
    uint32_t type, scale = 0;
    Span mvhd;
    if (find_box(moov, 'mvhd', &mvhd) && length(mvhd) >= 24)
        scale = mvhd.p[0] == 1 && length(mvhd) >= 36 ? be32(mvhd.p + 20) : be32(mvhd.p + 12);
    while (status == kAudioFileInvalidFileError && (type = next_box(&in, &trak))) {
        if (type != 'trak' || !find_box(trak, 'mdia', &mdia) || !find_box(mdia, 'hdlr', &hdlr) || length(hdlr) < 12 || be32(hdlr.p + 8) != 'soun' ||
            !find_box(mdia, 'minf', &minf) || !find_box(minf, 'stbl', &stbl) || !find_box(stbl, 'stsd', &stsd) || length(stsd) < 8)
            continue;
        stsd.p += 8;
        uint32_t kind = next_box(&stsd, &entry);
        status = kind ? mpeg4_entry(f, entry, kind) : kAudioFileInvalidFileError;
        uint64_t duration = 0;
        if (!status)
            status = mpeg4_table(f, stbl, &duration);
        if (status)
            break;
        /* The frames that count: the note's, the edit list's, or all but AAC's usual priming. */
        AudioFilePacketTableInfo info;
        Span edts, elst;
        SInt64 total = f->packetCount * f->format.mFramesPerPacket;
        read_items(f, moov);
        if (read_note(moov, &info)) {
            f->packetInfo = info;
        } else {
            info = (AudioFilePacketTableInfo){(SInt64)duration, 0, 0};
            if (find_box(trak, 'edts', &edts) && find_box(edts, 'elst', &elst) && length(elst) >= 20 && be32(elst.p + 4) && scale) {
                bool wide = elst.p[0] == 1;
                const UInt8 *e = elst.p + 8, *end = elst.end;
                size_t each = wide ? 20 : 12;
                uint32_t edits = be32(elst.p + 4);
                /* (an empty edit first only says when the track starts) */
                if (edits > 1 && (wide ? be64(e + 8) == UINT64_MAX : be32(e + 4) == UINT32_MAX))
                    e += each;
                if ((size_t)(end - e) >= each) {
                    double shown = (double)(wide ? be64(e) : be32(e)) * f->format.mSampleRate / scale;
                    info.mPrimingFrames = (SInt32)(wide ? (SInt64)be64(e + 8) : (SInt32)be32(e + 4));
                    SInt64 most = (SInt64)duration - info.mPrimingFrames;
                    info.mNumberValidFrames = shown > 0 && llround(shown) < most ? llround(shown) : most;
                }
            } else if (f->format.mFormatID == kAudioFormatMPEG4AAC && duration > 2112) {
                info.mPrimingFrames = 2112;
                info.mNumberValidFrames -= 2112;
            }
            info.mRemainderFrames = (SInt32)(total - info.mPrimingFrames - info.mNumberValidFrames);
            f->packetInfo = info;
        }
        f->havePacketInfo = true;
    }
    free(bytes);
    return status;
}

/* --- reading streams of framed packets --- */

/* A part of the file in memory, moved along as it's read. */
typedef struct {
    AudioFileID f;
    SInt64 at, size;
    UInt32 n;
    UInt8 b[1 << 16];
} Window;

/* The bytes at an offset: how many there are, at least the count asked for unless the file ends. */
static UInt32
look(Window *w, SInt64 at, UInt32 want, const UInt8 **p)
{
    if (at < w->at || at + want > w->at + w->n) {
        w->at = at, w->n = 0;
        if (at < w->size)
            raw_read(w->f, at, (UInt32)(w->size - at < (SInt64)sizeof w->b ? w->size - at : (SInt64)sizeof w->b), w->b, &w->n);
    }
    *p = w->b + (at - w->at);
    return (UInt32)(w->at + w->n - at);
}

/* The size of an ID3 tag there, or 0. */
static SInt64
id3_size(Window *w, SInt64 at)
{
    const UInt8 *p;
    if (look(w, at, 10, &p) < 10 || memcmp(p, "ID3", 3))
        return 0;
    return 10 + ((SInt64)(p[6] & 0x7f) << 21 | (p[7] & 0x7f) << 14 | (p[8] & 0x7f) << 7 | (p[9] & 0x7f)) + (p[5] & 0x10 ? 10 : 0);
}

typedef struct {
    double rate;
    UInt32 layer, size, frames, channels, bitRate;
    bool low; /* MPEG-2's lower rates */
} MPEGHeader;

static bool
mpeg_header(const UInt8 *p, MPEGHeader *h)
{
    static const UInt16 rates[2][3][15] = {
        {{0, 32, 64, 96, 128, 160, 192, 224, 256, 288, 320, 352, 384, 416, 448},
         {0, 32, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384},
         {0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320}},
        {{0, 32, 48, 56, 64, 80, 96, 112, 128, 144, 160, 176, 192, 224, 256},
         {0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160},
         {0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160}}};
    static const UInt16 samples[3] = {44100, 48000, 32000};
    UInt32 version = p[1] >> 3 & 3, layer = 4 - (p[1] >> 1 & 3), rate = p[2] >> 4, sample = p[2] >> 2 & 3;
    if (p[0] != 0xff || (p[1] & 0xe0) != 0xe0 || version == 1 || layer == 4 || !rate || rate == 15 || sample == 3)
        return false;
    h->low = version != 3;
    h->layer = layer;
    h->rate = samples[sample] / (version == 3 ? 1 : version == 2 ? 2 : 4);
    h->bitRate = rates[h->low][layer - 1][rate] * 1000u;
    h->channels = p[3] >> 6 == 3 ? 1 : 2;
    h->frames = layer == 1 ? 384 : layer == 3 && h->low ? 576 : 1152;
    UInt32 padding = p[2] >> 1 & 1;
    h->size = layer == 1 ? ((UInt32)(12 * h->bitRate / h->rate) + padding) * 4 : (UInt32)(h->frames / 8 * h->bitRate / h->rate) + padding;
    return h->size > 4;
}

static bool
adts_header_at(const UInt8 *p, UInt32 *head, UInt32 *size)
{
    if (p[0] != 0xff || (p[1] & 0xf6) != 0xf0 || (p[2] >> 2 & 15) > 12)
        return false;
    *head = p[1] & 1 ? 7 : 9;
    *size = (p[3] & 3u) << 11 | (UInt32)p[4] << 3 | p[5] >> 5;
    return *size > *head;
}

static UInt8
crc8(const UInt8 *p, UInt32 n)
{
    UInt8 crc = 0;
    while (n--) {
        crc ^= *p++;
        for (int i = 0; i < 8; i++)
            crc = (UInt8)(crc & 0x80 ? crc << 1 ^ 7 : crc << 1);
    }
    return crc;
}

/* A FLAC frame's header there: its length, or 0; and the frame's (or first sample's) number. */
static UInt32
flac_frame_at(const UInt8 *p, UInt32 n, UInt64 *number, bool *samples)
{
    if (n < 6 || p[0] != 0xff || (p[1] & 0xfe) != 0xf8 || !(p[2] >> 4) || (p[2] & 15) == 15 || p[3] >> 4 > 10 || p[3] & 1)
        return 0;
    UInt32 at = 5, lead = p[4], more = 0;
    while (lead & 0x80 >> more && more < 8)
        more++;
    if (more == 1 || more == 8)
        return 0;
    UInt64 v = more ? lead & (0x7fu >> more) : lead;
    for (UInt32 i = 1; i < more; i++) {
        if (at >= n || (p[at] & 0xc0) != 0x80)
            return 0;
        v = v << 6 | (p[at++] & 0x3f);
    }
    UInt32 block = p[2] >> 4, rate = p[2] & 15;
    at += block == 6 ? 1 : block == 7 ? 2 : 0;
    at += rate == 12 ? 1 : rate == 13 || rate == 14 ? 2 : 0;
    if (at >= n || crc8(p, at) != p[at])
        return 0;
    *number = v, *samples = p[1] & 1;
    return at + 1;
}

/* Finds the packets of a framed file in the bytes there are so far. */
void
scan_packets(AudioFileID f, SInt64 size, bool last)
{
    Window *w = malloc(sizeof *w);
    if (!w)
        return;
    *w = (Window){.f = f, .size = size};
    const UInt8 *p;
    SInt64 at = f->scanned;
    if (f->type == kAudioFileFLACType) {
        /* A frame ends where the next one's header is, with the next number. */
        UInt64 number = 0, next;
        bool samples = false, kind;
        SInt64 search = at + 1;
        bool begun = look(w, at, 16, &p) >= 16 && flac_frame_at(p, 16, &number, &samples);
        while (begun) {
            UInt32 n = look(w, search, 16, &p);
            if (n < 16 && (!last || n < 6)) /* (the last frame may be shorter than the longest header) */
                break;
            const UInt32 starts = n < 16 ? n - 5 : n - 15;
            const UInt8 *mark = memchr(p, 0xff, starts);
            if (!mark) {
                search += starts;
                continue;
            }
            search += mark - p;
            if (flac_frame_at(mark, (UInt32)(p + n - mark), &next, &kind) && kind == samples && (samples ? next > number && next - number <= 65536 : next == number + 1)) {
                add_packet(f, at - f->dataOffset, (UInt32)(search - at), 0);
                at = search, number = next;
            }
            search++;
        }
        if (begun && last && size > at) {
            add_packet(f, at - f->dataOffset, (UInt32)(size - at), 0);
            at = size;
        }
    } else {
        bool adts = f->type == kAudioFileAAC_ADTSType;
        while (look(w, at, 7, &p) >= 7) {
            MPEGHeader h;
            UInt32 head = 0, length = 0;
            bool good = adts ? adts_header_at(p, &head, &length) : mpeg_header(p, &h) && h.rate == f->format.mSampleRate && h.frames == f->format.mFramesPerPacket;
            if (!good) {
                /* (something else among the packets: carry on at the next one, unless it's the end) */
                if (at >= size - 7 || !memcmp(p, "TAG", 3) || !memcmp(p, "APETAGE", 7))
                    break;
                at++;
                continue;
            }
            if (!adts)
                length = h.size;
            if (at + length > size)
                break;
            add_packet(f, at + head - f->dataOffset, length - head, 0);
            at += length;
        }
    }
    f->scanned = at;
    f->dataSize = at - f->dataOffset;
    free(w);
}

AudioFileTypeID
compressed_sniff(AudioFileID f)
{
    Window *w = calloc(1, sizeof *w);
    if (!w)
        return 0;
    w->f = f, w->size = raw_size(f);
    const UInt8 *p;
    AudioFileTypeID type = 0;
    SInt64 at = 0;
    UInt32 n = look(w, 0, 12, &p);
    if (n >= 12 && !memcmp(p + 4, "ftyp", 4)) {
        uint32_t brand = be32(p + 8);
        type = brand == 'M4A ' ? kAudioFileM4AType : brand == 'M4B ' ? kAudioFileM4BType : brand >> 8 == ('3gp ' >> 8) ? kAudioFile3GPType
               : brand >> 8 == ('3g2 ' >> 8) ? kAudioFile3GP2Type : kAudioFileMPEG4Type;
    } else {
        for (SInt64 tag; (tag = id3_size(w, at));)
            at += tag;
        n = look(w, at, 16, &p);
        MPEGHeader h, second;
        UInt32 head, size;
        if (n >= 4 && !memcmp(p, "fLaC", 4)) {
            type = kAudioFileFLACType;
        } else if (n >= 4 && !memcmp(p, "OggS", 4)) {
            type = kFinchAudioFileOggType;
        } else if (n >= 7 && adts_header_at(p, &head, &size)) {
            if ((at + size >= w->size && !is_partial(f)) || (look(w, at + size, 7, &p) >= 7 && adts_header_at(p, &head, &size)))
                type = kAudioFileAAC_ADTSType;
        } else {
            /* (padding is allowed before the first frame) */
            SInt64 stop = at + 4096;
            for (; at < stop && look(w, at, 4, &p) >= 4; at++)
                if (mpeg_header(p, &h) && ((at + h.size >= w->size && !is_partial(f)) ||
                                           (look(w, at + h.size, 4, &p) >= 4 && mpeg_header(p, &second) && second.rate == h.rate && second.layer == h.layer))) {
                    type = h.layer == 1 ? kAudioFileMP1Type : h.layer == 2 ? kAudioFileMP2Type : kAudioFileMP3Type;
                    break;
                }
        }
    }
    free(w);
    return type;
}

/* --- ADTS --- */

static const double adts_rates[13] = {96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350};

static UInt32
adts_packet_header(AudioFileID f, UInt32 size, UInt8 h[7])
{
    UInt32 rate = 0, channels = f->format.mChannelsPerFrame == 8 ? 7 : f->format.mChannelsPerFrame, all = size + 7;
    while (rate < 13 && adts_rates[rate] != f->format.mSampleRate)
        rate++;
    if (rate == 13 || channels > 7 || all > 0x1fff)
        return 0;
    h[0] = 0xff, h[1] = 0xf9;
    h[2] = (UInt8)(1 << 6 | rate << 2 | channels >> 2);
    h[3] = (UInt8)((channels & 3) << 6 | 1 << 5 | all >> 11);
    h[4] = (UInt8)(all >> 3), h[5] = (UInt8)(all << 5), h[6] = 0;
    return 7;
}

void
adts_header(AudioFileID f, Buf *o)
{
    (void)o;
    f->framed = true;
    f->headerSize = 7;
    f->packetUpperBound = 768 * f->format.mChannelsPerFrame;
    f->dataOffset = 0;
}

void
framed_sizes(AudioFileID f)
{
    (void)f; /* (each packet has its own header) */
}

OSStatus
adts_parse(AudioFileID f)
{
    Window *w = calloc(1, sizeof *w);
    if (!w)
        return kAudio_MemFullError;
    w->f = f, w->size = raw_size(f);
    const UInt8 *p;
    SInt64 at = 0;
    for (SInt64 tag; (tag = id3_size(w, at));)
        at += tag;
    UInt32 head, size;
    bool good = look(w, at, 7, &p) >= 7 && adts_header_at(p, &head, &size);
    if (good) {
        UInt32 profile = p[2] >> 6, rate = p[2] >> 2 & 15, channels = (p[2] & 1u) << 2 | p[3] >> 6;
        UInt8 config[2] = {(UInt8)((profile + 1) << 3 | rate >> 1), (UInt8)(rate << 7 | channels << 3)}, cookie[256];
        UInt8 more[7] = {config[0], config[1]};
        UInt32 told = 2;
        f->format = (AudioStreamBasicDescription){adts_rates[rate], kAudioFormatMPEG4AAC, 0, 0, 1024, 0, channels == 7 ? 8 : channels, 0, 0};
        good = profile == 1 && channels;
        /* The header doesn't tell of High Efficiency: the first packet does. One channel may turn out to be two. */
        AACConfig core;
        bool replicates = false, parametric = false;
        if (good && rate >= 3 && AACParseConfig(config, 2, &core) && look(w, at, size, &p) >= size && size > head)
            AACFindReplication(&core, p + head, size - head, &replicates, &parametric);
        if (replicates) {
            UInt32 full = (UInt32)AACRateIndex(core.sampleRate * 2);
            more[2] = 0x56, more[3] = 0xe5, more[4] = (UInt8)(0x80 | full << 3), told = 5;
            if (channels == 1)
                more[4] |= 0x548 >> 8, more[5] = 0x548 & 0xff, more[6] = 0x80, told = 7;
        }
        f->cookie = CFDataCreate(NULL, cookie, (CFIndex)FinchAACMakeCookie(more, told, 1536, 0, 0, cookie));
        f->layoutSize = sizeof(AudioChannelLayout);
        f->layout = calloc(1, f->layoutSize);
        f->layout->mChannelLayoutTag = channels == 1 ? kAudioChannelLayoutTag_Mono : channels == 2 ? kAudioChannelLayoutTag_Stereo
                                       : (kAudioChannelLayoutTag_Unknown | f->format.mChannelsPerFrame);
    }
    free(w);
    if (!good)
        return kAudioFileInvalidFileError;
    f->framed = true;
    f->headerSize = head;
    f->packetUpperBound = 768 * f->format.mChannelsPerFrame;
    f->dataOffset = f->scanned = at;
    scan_packets(f, raw_size(f), !is_partial(f));
    return noErr;
}

/* --- FLAC --- */

void
flac_header(AudioFileID f, Buf *o)
{
    static const char vendor[] = "Finch";
    char mask[64];
    put(o, "fLaC", 4);
    /* the stream's description, which the cookie holds once the packets are written */
    if (f->cookie && CFDataGetLength(f->cookie) >= 50) {
        put_be32(o, 34);
        put(o, CFDataGetBytePtr(f->cookie) + 16, 34);
    } else {
        put_be32(o, 34);
        put_zeros(o, 34);
    }
    int n = snprintf(mask, sizeof mask, "WAVEFORMATEXTENSIBLE_CHANNEL_MASK=0x%X", f->format.mChannelsPerFrame == 1 ? 4u : (1u << f->format.mChannelsPerFrame) - 1);
    put_be32(o, 0x84000000u | (uint32_t)(4 + 5 + 4 + 4 + n));
    put_le32(o, 5);
    put(o, vendor, 5);
    put_le32(o, 1);
    put_le32(o, (uint32_t)n);
    put(o, mask, (size_t)n);
    f->dataOffset = (SInt64)o->n;
}

void
flac_sizes(AudioFileID f)
{
    Buf o = {0};
    flac_header(f, &o); /* (always as long) */
    raw_write(f, 0, (UInt32)o.n, o.b);
    free(o.b);
}

/* The order FLAC's channels, eight at most, have when nothing says another. */
AudioChannelLayoutTag
flac_layout(UInt32 channels)
{
    static const AudioChannelLayoutTag usual[9] = {0, kAudioChannelLayoutTag_Mono, kAudioChannelLayoutTag_Stereo, kAudioChannelLayoutTag_MPEG_3_0_A,
        kAudioChannelLayoutTag_WAVE_4_0_B, kAudioChannelLayoutTag_MPEG_5_0_A, kAudioChannelLayoutTag_MPEG_5_1_A, kAudioChannelLayoutTag_WAVE_6_1,
        kAudioChannelLayoutTag_WAVE_7_1};
    return usual[channels];
}

OSStatus
flac_parse(AudioFileID f)
{
    Window *w = calloc(1, sizeof *w);
    if (!w)
        return kAudio_MemFullError;
    w->f = f, w->size = raw_size(f);
    const UInt8 *p;
    SInt64 at = 0;
    bool have = false, last = false;
    uint32_t mask = 0;
    for (SInt64 tag; (tag = id3_size(w, at));)
        at += tag;
    at += 4;
    while (!last && look(w, at, 4, &p) >= 4) {
        UInt32 type = p[0] & 0x7f, size = (UInt32)p[1] << 16 | (UInt32)p[2] << 8 | p[3];
        last = p[0] & 0x80;
        if (at + 4 + size > w->size) {
            last = false;
            break;
        }
        if (type == 0 && size >= 34 && look(w, at, 38, &p) >= 38) {
            static const UInt8 front[16] = {0, 0, 0, 50, 'd', 'f', 'L', 'a', 0, 0, 0, 0, 0x80, 0, 0, 34};
            const UInt8 *s = p + 4;
            UInt8 cookie[50];
            memcpy(cookie, front, 16);
            memcpy(cookie + 16, s, 34);
            f->cookie = CFDataCreate(NULL, cookie, 50);
            UInt32 bits = ((s[12] & 1u) << 4 | s[13] >> 4) + 1;
            f->format = (AudioStreamBasicDescription){s[10] << 12 | s[11] << 4 | s[12] >> 4, kAudioFormatFLAC,
                bits == 16 ? 1 : bits == 20 ? 2 : bits == 24 ? 3 : bits == 32 ? 4 : 0, 0, be16(s + 2), 0, (s[12] >> 1 & 7) + 1, 0, 0};
            f->packetInfo.mNumberValidFrames = (SInt64)(s[13] & 15) << 32 | be32(s + 14);
            have = f->format.mSampleRate > 0 && f->format.mFramesPerPacket;
        } else if (type == 4 && size >= 4 && look(w, at, 8, &p) >= 8) {
            UInt8 *comments = size < 1 << 24 ? malloc(size) : NULL;
            if (comments && read_exact(f, at + 4, size, comments))
                FinchTellComments(f, comments, size);
            free(comments);
            UInt32 there = look(w, at, size < 4096 ? size + 4 : 4096, &p);
            there = there < size + 4 ? there : size + 4;
            const char *told = memmem(p, there, "WAVEFORMATEXTENSIBLE_CHANNEL_MASK=", 34), *stop = (const char *)p + there;
            if (told) {
                char number[12] = "";
                told += 34;
                for (size_t i = 0; i < sizeof number - 1 && told < stop && isalnum((unsigned char)*told);)
                    number[i++] = *told++;
                mask = (uint32_t)strtoul(number, NULL, 0);
            }
        } else if (type == 6 && size > 32 && !f->artwork) {
            FinchReadPicture(f, at + 4, size);
        }
        at += 4 + size;
    }
    SInt64 size = w->size;
    free(w);
    if (!have || !last)
        return kAudioFileInvalidFileError;
    UInt32 channels = f->format.mChannelsPerFrame;
    /* (a layout of the file's own has room for a description, one that is only supposed hasn't) */
    if (mask)
        layout_from_mask(f, mask);
    if (!f->layout) {
        f->layoutSize = offsetof(AudioChannelLayout, mChannelDescriptions);
        f->layout = calloc(1, sizeof(AudioChannelLayout));
        f->layout->mChannelLayoutTag = flac_layout(channels);
    }
    f->dataOffset = f->scanned = at;
    scan_packets(f, size, !is_partial(f));
    SInt64 all = total_frames(f);
    if (!f->packetInfo.mNumberValidFrames || (f->packetInfo.mNumberValidFrames > all && !is_partial(f)))
        f->packetInfo.mNumberValidFrames = all;
    f->packetInfo.mRemainderFrames = (SInt32)(all - f->packetInfo.mNumberValidFrames);
    f->havePacketInfo = true;
    return noErr;
}

/* --- MPEG layers I to III --- */

OSStatus
mpeg_parse(AudioFileID f)
{
    Window *w = calloc(1, sizeof *w);
    if (!w)
        return kAudio_MemFullError;
    w->f = f, w->size = raw_size(f);
    const UInt8 *p;
    SInt64 at = 0, stop;
    MPEGHeader h = {0};
    for (SInt64 tag; (tag = id3_size(w, at));)
        at += tag;
    if (id3_size(w, 0))
        FinchReadID3Tag(f, 0, (UInt32)id3_size(w, 0));
    else if (w->size >= 128 && look(w, w->size - 128, 3, &p) >= 3 && !memcmp(p, "TAG", 3))
        FinchReadID3Tag(f, w->size - 128, 128);
    for (stop = at + 4096; at < stop; at++)
        if (look(w, at, 4, &p) < 4 || mpeg_header(p, &h))
            break;
    if (!h.size) {
        free(w);
        return kAudioFileInvalidFileError;
    }
    static const UInt32 most[2][3] = {{448000, 384000, 320000}, {256000, 160000, 160000}};
    f->format = (AudioStreamBasicDescription){h.rate, h.layer == 1 ? kAudioFormatMPEGLayer1 : h.layer == 2 ? kAudioFormatMPEGLayer2 : kAudioFormatMPEGLayer3,
        0, 0, h.frames, 0, h.channels, 0, 0};
    f->packetUpperBound = (UInt32)(h.frames / 8 * most[h.low][h.layer - 1] / h.rate) + 8;
    f->bitRate = h.bitRate;
    /* An encoder's first frame may hold a note instead of sound: how many frames it added. */
    UInt32 delay = 0, padding = 0;
    bool noted = false, varies = false;
    if (h.layer == 3 && look(w, at, h.size, &p) >= h.size) {
        UInt32 tag = 4 + (h.low ? (h.channels == 1 ? 9 : 17) : (h.channels == 1 ? 17 : 32));
        if (h.size > tag + 8 && (!memcmp(p + tag, "Xing", 4) || !memcmp(p + tag, "Info", 4))) {
            UInt32 flags = be32(p + tag + 4), from = tag + 8 + (flags & 1 ? 4 : 0) + (flags & 2 ? 4 : 0) + (flags & 4 ? 100 : 0) + (flags & 8 ? 4 : 0);
            varies = p[tag] == 'X';
            if (h.size >= from + 24 && p[from]) {
                delay = (UInt32)p[from + 21] << 4 | p[from + 22] >> 4;
                padding = (p[from + 22] & 15u) << 8 | p[from + 23];
                noted = true;
            }
            if (!is_partial(f)) /* (a stream gives it as a packet) */
                at += h.size;
        }
    }
    SInt64 size = w->size;
    free(w);
    f->framed = true;
    f->dataOffset = f->scanned = at;
    scan_packets(f, size, !is_partial(f));
    SInt64 all = total_frames(f);
    if (varies && all)
        f->bitRate = (UInt32)((double)f->dataSize * 8 * h.rate / (double)all / 1000) * 1000;
    if (noted && all > delay + padding) {
        f->packetInfo = (AudioFilePacketTableInfo){all - delay - padding, (SInt32)delay, (SInt32)padding};
        f->havePacketInfo = true;
    }
    return noErr;
}
