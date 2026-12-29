/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* What AudioFile.c and AudioFileCompressed.c share: a file, its bytes, and building headers. */
#ifndef FINCH_AUDIO_FILE_INTERNAL_H
#define FINCH_AUDIO_FILE_INTERNAL_H
#include <AudioToolbox/AudioToolbox.h>
#include <AudioToolbox/AudioFileStream.h>
#include <CoreServices/CoreServices.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define FINCH_AUDIO_FILE_ALIGN 4096

enum { kFinchAudioFileOggType = 'Oggf' }; /* (macOS has it without a name in the headers) */

struct OpaqueAudioFileID {
    AudioFileTypeID type;
    int fd;
    void *client;
    AudioFile_ReadProc read;
    AudioFile_WriteProc write;
    AudioFile_GetSizeProc getSize;
    AudioFile_SetSizeProc setSize;
    bool soundless; /* no chunk with sound: a file of nothing, but a stream's may still come */
    bool writable, creating, deferSizes, dirty, packetsWritten;
    bool unaligned; /* no filler before the audio */
    AudioStreamBasicDescription format;
    SInt64 dataOffset, dataSize;
    SInt64 headerDataSizeAt; /* (where the data chunk's size is, to rewrite it) */
    AudioChannelLayout *layout;
    UInt32 layoutSize;
    CFDataRef cookie;
    /* (packets of formats whose packets vary in size, as CAF's 'pakt' lists them) */
    AudioStreamPacketDescription *packets;
    SInt64 packetCount, packetCapacity;
    UInt32 maxPacketSize;
    AudioFilePacketTableInfo packetInfo;
    CFMutableDictionaryRef info;
    /* (the rest: AudioFileCompressed.c's) */
    bool havePacketInfo, framed; /* a framed file's packets have their own headers, among the audio's bytes */
    UInt32 packetUpperBound, headerSize, bitRate;
    SInt64 scanned; /* how far a framed file's packets have been found */
    CFStringRef encoder;
    SInt64 tagOffset; /* an ID3 tag's (AudioFileTags.c's) */
    UInt32 tagSize;
    bool tagged;
    CFDataRef artwork;
    struct FinchOgg *ogg; /* (AudioFileOgg.c's: its packets' bytes aren't together in the file) */
};

/* --- the bytes underneath --- */

static inline OSStatus
raw_read(AudioFileID f, SInt64 at, UInt32 size, void *out, UInt32 *got)
{
    if (f->read)
        return f->read(f->client, at, size, out, got);
    ssize_t n = pread(f->fd, out, size, at);
    if (n < 0)
        return kAudioFileUnspecifiedError;
    *got = (UInt32)n;
    return noErr;
}

/* As much as there is room for: *size is what was written. */
static inline OSStatus
raw_write_some(AudioFileID f, SInt64 at, UInt32 *size, const void *in)
{
    UInt32 asked = *size;
    ssize_t n;
    if (f->write) {
        UInt32 wrote = 0;
        OSStatus e = f->write(f->client, at, asked, in, &wrote);
        *size = 0;
        if (!e && wrote != asked)
            return kAudioFileUnspecifiedError;
        *size = e ? 0 : wrote;
        return e;
    }
    n = pwrite(f->fd, in, asked, at);
    *size = n > 0 ? (UInt32)n : 0;
    return n < 0 ? kAudioFilePositionError : noErr;
}

static inline OSStatus
raw_write(AudioFileID f, SInt64 at, UInt32 size, const void *in)
{
    UInt32 wrote = size;
    OSStatus e = raw_write_some(f, at, &wrote, in);
    return e ? e : wrote == size ? noErr : kAudioFilePositionError;
}

static inline SInt64
raw_size(AudioFileID f)
{
    if (f->getSize)
        return f->getSize(f->client);
    struct stat st;
    return fstat(f->fd, &st) ? 0 : st.st_size;
}

static inline void
raw_truncate(AudioFileID f, SInt64 size)
{
    if (f->setSize)
        f->setSize(f->client, size);
    else if (f->fd >= 0)
        ftruncate(f->fd, size);
}

/* Reads exactly size bytes at at; false if the file ends first. */
static inline bool
read_exact(AudioFileID f, SInt64 at, UInt32 size, void *out)
{
    UInt32 got = 0;
    return !raw_read(f, at, size, out, &got) && got == size;
}

static inline uint16_t
be16(const UInt8 *p)
{
    return (uint16_t)(p[0] << 8 | p[1]);
}

static inline uint32_t
be32(const UInt8 *p)
{
    return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
}

static inline uint64_t
be64(const UInt8 *p)
{
    return (uint64_t)be32(p) << 32 | be32(p + 4);
}

static inline uint16_t
le16(const UInt8 *p)
{
    return (uint16_t)(p[0] | p[1] << 8);
}

static inline uint32_t
le32(const UInt8 *p)
{
    return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24;
}

/* --- building headers --- */

typedef struct {
    UInt8 *b;
    size_t n, cap;
} Buf;

static inline void
put(Buf *o, const void *p, size_t n)
{
    if (o->n + n > o->cap) {
        o->cap = (o->n + n) * 2 + 64;
        o->b = realloc(o->b, o->cap);
    }
    memcpy(o->b + o->n, p, n);
    o->n += n;
}

static inline void
put_be16(Buf *o, uint32_t v)
{
    UInt8 b[2] = {(UInt8)(v >> 8), (UInt8)v};
    put(o, b, 2);
}

static inline void
put_be32(Buf *o, uint32_t v)
{
    UInt8 b[4] = {(UInt8)(v >> 24), (UInt8)(v >> 16), (UInt8)(v >> 8), (UInt8)v};
    put(o, b, 4);
}

static inline void
put_be64(Buf *o, uint64_t v)
{
    put_be32(o, (uint32_t)(v >> 32));
    put_be32(o, (uint32_t)v);
}

static inline void
put_le16(Buf *o, uint32_t v)
{
    UInt8 b[2] = {(UInt8)v, (UInt8)(v >> 8)};
    put(o, b, 2);
}

static inline void
put_le32(Buf *o, uint32_t v)
{
    UInt8 b[4] = {(UInt8)v, (UInt8)(v >> 8), (UInt8)(v >> 16), (UInt8)(v >> 24)};
    put(o, b, 4);
}

static inline void
put_zeros(Buf *o, size_t n)
{
    while (n--) {
        UInt8 z = 0;
        put(o, &z, 1);
    }
}

/* An 80-bit IEEE extended number (AIFF's sample rate). */
static inline void
put_extended(Buf *o, double v)
{
    UInt8 b[10] = {0};
    if (v > 0) {
        int exp;
        double m = frexp(v, &exp);
        uint64_t mant = (uint64_t)ldexp(m, 64);
        uint16_t e = (uint16_t)(exp - 1 + 16383);
        b[0] = (UInt8)(e >> 8), b[1] = (UInt8)e;
        for (int i = 0; i < 8; i++)
            b[2 + i] = (UInt8)(mant >> (56 - 8 * i));
    }
    put(o, b, 10);
}

static inline double
get_extended(const UInt8 *b)
{
    int e = ((b[0] & 0x7f) << 8) | b[1];
    uint64_t mant = be64(b + 2);
    if (!e && !mant)
        return 0;
    return ldexp((double)mant, e - 16383 - 63);
}

static inline void
put_be_double(Buf *o, double v)
{
    uint64_t bits;
    memcpy(&bits, &v, 8);
    put_be64(o, bits);
}

static inline double
get_be_double(const UInt8 *p)
{
    uint64_t bits = be64(p);
    double v;
    memcpy(&v, &bits, 8);
    return v;
}

bool layout_from_mask(AudioFileID f, uint32_t mask); /* a WAVE channel mask's (AudioFile.c) */

/* --- compressed audio (AudioFileCompressed.c) --- */

bool compressed_type_takes(AudioFileTypeID type, const AudioStreamBasicDescription *a);
AudioFileTypeID compressed_sniff(AudioFileID f);
OSStatus mpeg4_parse(AudioFileID f);
void mpeg4_header(AudioFileID f, Buf *o);
void mpeg4_sizes(AudioFileID f);
OSStatus adts_parse(AudioFileID f);
void adts_header(AudioFileID f, Buf *o);
void framed_sizes(AudioFileID f);
OSStatus flac_parse(AudioFileID f);
AudioChannelLayoutTag flac_layout(UInt32 channels);
void flac_header(AudioFileID f, Buf *o);
void flac_sizes(AudioFileID f);
OSStatus mpeg_parse(AudioFileID f);
void caf_compressed_header(AudioFileID f, Buf *o);
void caf_compressed_sizes(AudioFileID f);
void scan_packets(AudioFileID f, SInt64 size, bool last);
SInt64 packet_byte(AudioFileID f, SInt64 packet);
OSStatus read_varying_packets(AudioFileID f, SInt64 start, UInt32 *packets, UInt32 *bytes, AudioStreamPacketDescription *descriptions, void *out);
OSStatus write_varying_packets(AudioFileID f, UInt32 bytes, const AudioStreamPacketDescription *descriptions, SInt64 start,
                               UInt32 *packets, const void *data);
bool is_partial(AudioFileID f); /* whether more of the file is to come (an AudioFileStream's) */
bool is_mpeg4_type(AudioFileTypeID type);
SInt64 total_frames(AudioFileID f);
bool add_packet(AudioFileID f, SInt64 offset, UInt32 size, UInt32 frames);

/* --- what files say of themselves (AudioFileTags.c) --- */

UInt32 FinchID3TagSize(const UInt8 *p, size_t n); /* 0 for something else */
CFDictionaryRef FinchID3CopyDictionary(const UInt8 *p, size_t n);
void FinchID3Tell(CFMutableDictionaryRef info, const UInt8 *p, size_t n);
void FinchReadID3Tag(AudioFileID f, SInt64 at, UInt32 size);
void FinchReadTextChunk(AudioFileID f, const UInt8 *name, SInt64 at, UInt32 size);
void FinchTellItem(AudioFileID f, UInt32 name, UInt32 kind, const UInt8 *p, size_t n);
void FinchTellComments(AudioFileID f, const UInt8 *p, size_t n);
void FinchReadPicture(AudioFileID f, SInt64 at, UInt32 size);
void FinchPutInfoChunk(AudioFileID f, Buf *o);
OSStatus FinchRewriteInfoChunk(AudioFileID f);
void FinchPutItems(AudioFileID f, Buf *o);

/* --- Ogg (AudioFileOgg.c) --- */

OSStatus ogg_parse(AudioFileID f);
void ogg_scan(AudioFileID f, SInt64 size);
void ogg_dispose(AudioFileID f);
OSStatus ogg_read(AudioFileID f, SInt64 at, UInt32 size, void *out, UInt32 *got);
UInt32 ogg_packets_together(AudioFileID f, SInt64 packet);
Float64 ogg_duration(AudioFileID f);
SInt64 ogg_first_page(AudioFileID f);
SInt64 varying_frame(AudioFileID f, SInt64 packet);
bool varying_packet(AudioFileID f, SInt64 frame, SInt64 *packet, SInt64 *start);

#endif
