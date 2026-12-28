/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The compressed formats AudioToolbox converts to and from PCM, each behind the same small
 * interface: AAC Low Complexity (decoded by AACDecoder.c, encoded by vo-aacenc), High-Efficiency AAC
 * (decoded only, AACReplication.c), Apple
 * Lossless (Apple's open release), FLAC and Opus (Xiph's libraries), and MPEG-1/2 audio
 * layers I to III, decoding only (minimp3), Vorbis, decoding only (libvorbis), and IMA 4:1 ADPCM, written here. What the packets hold, the priming frames, the
 * default rates and the magic cookies are Apple's converters' (macOS 26.4,
 * audiocodec-test.c). AAC-LD/ELD, xHE-AAC, AC-3 and iLBC have no codec here.
 */
#include "AudioCodecs.h"
extern "C" {
#include "AACDecoder.h"
#include "cmnMemory.h"
#include "voAAC.h"
}
#include "ALACBitUtilities.h"
#include "ALACDecoder.h"
#include "ALACEncoder.h"
#include <FLAC/stream_decoder.h>
#include <FLAC/stream_encoder.h>
#include <opus.h>
#include <vorbis/codec.h>
#include <deque>
#include <math.h>
#include <new>
#include <stdlib.h>
#include <string.h>
#include <vector>

#define MINIMP3_IMPLEMENTATION
#define MINIMP3_FLOAT_OUTPUT
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Weverything"
#include "minimp3.h"
#pragma clang diagnostic pop

static constexpr OSStatus BadData = kAudioCodecBadDataError;
static constexpr OSStatus Unsupported = kAudioConverterErr_FormatNotSupported;
static constexpr OSStatus NoSuchProperty = kAudioConverterErr_PropertyNotSupported;
static constexpr OSStatus BadProperty = '!dat';

struct Packet {
    std::vector<UInt8> bytes;
    UInt32 frames; /* 0 unless the packet is a format's whose packets vary */
};

struct FinchCodec {
    AudioStreamBasicDescription format = {}, pcm = {};
    std::deque<Packet> packets;
    std::vector<UInt8> out;
    AudioConverterPrimeInfo prime = {0, 0};
    UInt64 taken = 0;

    virtual ~FinchCodec() {}
    virtual OSStatus reset() = 0;
    virtual OSStatus decode(const UInt8 *, UInt32, UInt32 *) { return Unsupported; }
    virtual OSStatus drain(UInt32 *) { return noErr; }
    virtual OSStatus setCookie(const UInt8 *, UInt32) { return noErr; }
    virtual OSStatus encode(const void *, UInt32) { return Unsupported; }
    virtual OSStatus finish() { return Unsupported; }
    virtual UInt32 maximumPacket() = 0;
    virtual UInt32 cookie(UInt8 *) { return 0; }
    virtual bool rateRange(UInt32 *, UInt32 *) { return false; }
    virtual SInt32 bitRate() { return 0; }
    virtual OSStatus setBitRate(SInt32) { return NoSuchProperty; }
    virtual UInt32 quality() { return 0; }
    virtual OSStatus setQuality(UInt32) { return NoSuchProperty; }

    void setPCM(UInt32 bits, bool isFloat)
    {
        UInt32 channels = format.mChannelsPerFrame;
        pcm = {format.mSampleRate, kAudioFormatLinearPCM, 0, 4 * channels, 1, 4 * channels, channels, bits, 0};
        pcm.mFormatFlags = isFloat ? kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked
                           : kAudioFormatFlagIsSignedInteger | (bits == 32 ? kAudioFormatFlagIsPacked : kAudioFormatFlagIsAlignedHigh);
    }
    /* Room for some frames of 32-bit samples. */
    void *room(UInt32 frames)
    {
        out.resize((size_t)frames * 4 * format.mChannelsPerFrame);
        return out.data();
    }
};

static UInt32
source_depth(UInt32 flags)
{
    switch (flags) {
    case kAppleLosslessFormatFlag_20BitSourceData: return 20;
    case kAppleLosslessFormatFlag_24BitSourceData: return 24;
    case kAppleLosslessFormatFlag_32BitSourceData: return 32;
    default: return 16;
    }
}

static void
put32(UInt8 *p, UInt32 v)
{
    p[0] = (UInt8)(v >> 24), p[1] = (UInt8)(v >> 16), p[2] = (UInt8)(v >> 8), p[3] = (UInt8)v;
}

#pragma mark - AAC

static const struct {
    double rate;
    UInt32 mono[3], stereo[3]; /* least, most, usual */
} aac_rates[] = {
    {8000, {8000, 24000, 16000}, {16000, 48000, 32000}},
    {11025, {8000, 32000, 20000}, {16000, 64000, 40000}},
    {12000, {12000, 32000, 20000}, {24000, 64000, 40000}},
    {16000, {12000, 48000, 24000}, {24000, 96000, 48000}},
    {22050, {16000, 64000, 32000}, {32000, 128000, 64000}},
    {24000, {16000, 64000, 32000}, {32000, 128000, 64000}},
    {32000, {24000, 96000, 48000}, {48000, 192000, 96000}},
    /* (Apple's goes to 256000 for one channel; this encoder stops at 160000) */
    {44100, {32000, 160000, 64000}, {64000, 320000, 128000}},
    {48000, {32000, 160000, 64000}, {64000, 320000, 128000}},
};

static const UInt32 *
aac_rate_row(double rate, UInt32 channels)
{
    for (const auto &row : aac_rates)
        if (row.rate == rate)
            return channels == 1 ? row.mono : channels == 2 ? row.stereo : NULL;
    return NULL;
}

static UInt8 *
descriptor(UInt8 *p, UInt8 tag, UInt32 size)
{
    *p++ = tag;
    *p++ = 0x80, *p++ = 0x80, *p++ = 0x80;
    *p++ = (UInt8)size;
    return p;
}

UInt32
FinchAACMakeCookie(const UInt8 *config, UInt32 configSize, UInt32 maximumPacket, UInt32 peakRate, UInt32 rate, UInt8 out[256])
{
    UInt8 *p = out;
    if (configSize > 64)
        return 0;
    p = descriptor(p, 3, 3 + 5 + 13 + 5 + configSize + 5 + 1);
    *p++ = 0, *p++ = 0, *p++ = 0;
    p = descriptor(p, 4, 13 + 5 + configSize);
    *p++ = 0x40, *p++ = 0x14;
    *p++ = (UInt8)(maximumPacket * 4 >> 16), *p++ = (UInt8)(maximumPacket * 4 >> 8), *p++ = (UInt8)(maximumPacket * 4);
    put32(p, peakRate), p += 4;
    put32(p, rate), p += 4;
    p = descriptor(p, 5, configSize);
    memcpy(p, config, configSize), p += configSize;
    p = descriptor(p, 6, 1);
    *p++ = 2;
    return (UInt32)(p - out);
}

/* Low Complexity, or High Efficiency: the format's rate is then twice the core's, and in version 2
   two channels come from the core's one. Replication makes the sound 962 frames late, which are left
   out at the start, as Apple's decoder does; as many silent ones make up for them at the end. */
struct AACDecode : FinchCodec {
    enum { Late = 962 };
    AACDecoder *decoder = NULL;
    AACConfig config = {};
    UInt32 late = 0;

    bool open(const AACConfig &wanted)
    {
        AACDecoder *made = AACDecoderCreate(&wanted);
        if (!made)
            return false;
        AACDecoderFree(decoder);
        decoder = made;
        return true;
    }
    bool start()
    {
        UInt32 n = format.mChannelsPerFrame;
        bool high = format.mFormatID != kAudioFormatMPEG4AAC;
        double rate = high ? format.mSampleRate / 2 : format.mSampleRate;
        int index = AACRateIndex(rate);
        if (index < 0 || n < 1 || n > 8 || (high && index < 3))
            return false;
        setPCM(32, true);
        config.objectType = 2, config.rateIndex = (unsigned)index, config.sampleRate = rate;
        config.replicates = high, config.fullRate = high ? format.mSampleRate : 0;
        config.parametric = format.mFormatID == kAudioFormatMPEG4AAC_HE_V2 && n == 2;
        config.channels = config.channelConfig = config.parametric ? 1 : n;
        late = high ? Late : 0;
        return open(config);
    }
    ~AACDecode() override { AACDecoderFree(decoder); }
    OSStatus reset() override
    {
        AACDecoderReset(decoder);
        late = config.replicates ? Late : 0;
        return noErr;
    }
    OSStatus setCookie(const UInt8 *cookie, UInt32 size) override
    {
        UInt32 n = 0;
        const UInt8 *bytes = FinchAACFindConfig(cookie, size, &n);
        AACConfig told;
        if (!bytes || !AACParseConfig(bytes, n, &told))
            return BadProperty;
        if (told.channels != config.channels || (config.replicates && told.sampleRate != config.sampleRate))
            return BadProperty;
        /* (the format says how much of the stream to decode, not the cookie) */
        told.replicates = config.replicates, told.parametric = config.parametric, told.fullRate = config.fullRate;
        return open(told) ? noErr : Unsupported;
    }
    OSStatus decode(const UInt8 *packet, UInt32 size, UInt32 *frames) override
    {
        UInt32 all = AACDecoderFrames(decoder), channels = format.mChannelsPerFrame;
        float *into = (float *)room(all);
        *frames = all - late;
        if (!AACDecoderDecode(decoder, packet, size, into))
            return BadData;
        memmove(into, into + (size_t)late * channels, (size_t)*frames * channels * sizeof *into);
        late = 0;
        return noErr;
    }
    OSStatus drain(UInt32 *frames) override
    {
        if (config.replicates && !late) {
            memset(room(Late), 0, (size_t)Late * format.mChannelsPerFrame * sizeof(float));
            *frames = Late;
        }
        return noErr;
    }
    UInt32 maximumPacket() override { return 1024 * format.mChannelsPerFrame; }
};

struct AACEncode : FinchCodec {
    enum { Delay = 1600, Leading = 2112 };
    VO_AUDIO_CODECAPI api = {};
    VO_HANDLE handle = NULL;
    VO_MEM_OPERATOR memory = {};
    std::vector<short> waiting;
    UInt32 rate = 0, grade = kAudioConverterQuality_Medium;
    UInt64 made = 0, bytes = 0;
    bool done = false;

    bool open()
    {
        if (handle)
            api.Uninit(handle);
        handle = NULL;
        VO_CODEC_INIT_USERDATA user = {VO_IMF_USERMEMOPERATOR, &memory, 0, 0};
        if (api.Init(&handle, VO_AUDIO_CodingAAC, &user) != VO_ERR_NONE)
            return false;
        AACENC_PARAM parameters = {(int)format.mSampleRate, (int)rate, (short)format.mChannelsPerFrame, 0};
        /* The encoder's first packet starts Delay frames early; Apple's starts Leading. */
        waiting.assign((Leading - Delay) * format.mChannelsPerFrame, 0);
        made = taken = bytes = 0;
        done = false;
        packets.clear();
        prime = {Leading, 0};
        return api.SetParam(handle, VO_PID_AAC_ENCPARAM, &parameters) == VO_ERR_NONE;
    }
    bool start()
    {
        const UInt32 *row = aac_rate_row(format.mSampleRate, format.mChannelsPerFrame);
        if (!row)
            return false;
        rate = row[2];
        setPCM(16, false);
        memory.Alloc = cmnMemAlloc, memory.Copy = cmnMemCopy, memory.Free = cmnMemFree;
        memory.Set = cmnMemSet, memory.Check = cmnMemCheck;
        voGetAACEncAPI(&api);
        return open();
    }
    ~AACEncode() override
    {
        if (handle)
            api.Uninit(handle);
    }
    OSStatus reset() override { return open() ? noErr : Unsupported; }
    OSStatus run()
    {
        size_t block = AAC_FRAME * format.mChannelsPerFrame, at = 0;
        for (; waiting.size() - at >= block; at += block) {
            Packet packet = {std::vector<UInt8>(2048 * format.mChannelsPerFrame), 0};
            VO_CODECBUFFER in = {}, result = {};
            VO_AUDIO_OUTPUTINFO info = {};
            in.Buffer = (VO_PBYTE)(waiting.data() + at), in.Length = (VO_U32)(block * sizeof(short));
            result.Buffer = packet.bytes.data(), result.Length = (VO_U32)packet.bytes.size();
            if (api.SetInputData(handle, &in) != VO_ERR_NONE || api.GetOutputData(handle, &result, &info) != VO_ERR_NONE)
                return BadData;
            packet.bytes.resize(result.Length);
            bytes += result.Length;
            packets.push_back(std::move(packet));
            made++;
        }
        waiting.erase(waiting.begin(), waiting.begin() + (long)at);
        return noErr;
    }
    OSStatus encode(const void *samples, UInt32 frames) override
    {
        const SInt32 *in = (const SInt32 *)samples;
        size_t n = (size_t)frames * format.mChannelsPerFrame;
        waiting.reserve(waiting.size() + n);
        for (size_t i = 0; i < n; i++)
            waiting.push_back((short)(in[i] >> 16));
        taken += frames;
        return run();
    }
    OSStatus finish() override
    {
        if (done || !taken)
            return noErr;
        done = true;
        UInt64 all = (taken + Leading + AAC_FRAME - 1) / AAC_FRAME;
        prime.trailingFrames = (UInt32)(all * AAC_FRAME - taken - Leading);
        while (made < all) {
            waiting.resize(AAC_FRAME * format.mChannelsPerFrame, 0);
            OSStatus status = run();
            if (status)
                return status;
        }
        return noErr;
    }
    UInt32 maximumPacket() override { return 768 * format.mChannelsPerFrame; }
    UInt32 cookie(UInt8 *into) override
    {
        UInt8 config[2];
        if (!AACMakeConfig(format.mSampleRate, format.mChannelsPerFrame, config))
            return 0;
        UInt32 average = done && made ? (UInt32)llround((double)bytes * 8 * format.mSampleRate / (double)(made * AAC_FRAME)) : rate;
        return FinchAACMakeCookie(config, 2, 1536, rate, average, into);
    }
    bool rateRange(UInt32 *least, UInt32 *most) override
    {
        const UInt32 *row = aac_rate_row(format.mSampleRate, format.mChannelsPerFrame);
        *least = row[0], *most = row[1];
        return true;
    }
    SInt32 bitRate() override { return (SInt32)rate; }
    OSStatus setBitRate(SInt32 value) override
    {
        UInt32 least, most;
        rateRange(&least, &most);
        if (value < (SInt32)least || value > (SInt32)most)
            return BadProperty;
        rate = (UInt32)value;
        return open() ? noErr : BadProperty;
    }
    /* (advice: the encoder has one way of working) */
    UInt32 quality() override { return grade; }
    OSStatus setQuality(UInt32 value) override
    {
        if (value > kAudioConverterQuality_Max)
            return BadProperty;
        grade = value;
        return noErr;
    }
};

#pragma mark - Apple Lossless

static AudioFormatDescription
alac_description(const AudioStreamBasicDescription &a, UInt32 bits)
{
    AudioFormatDescription d = {};
    UInt32 bytes = bits == 16 ? 2 : bits == 32 ? 4 : 3;
    d.mSampleRate = a.mSampleRate;
    d.mFormatID = kALACFormatLinearPCM;
    d.mFormatFlags = kALACFormatFlagIsSignedInteger | kALACFormatFlagIsPacked;
    d.mFramesPerPacket = 1;
    d.mBytesPerFrame = d.mBytesPerPacket = bytes * a.mChannelsPerFrame;
    d.mChannelsPerFrame = a.mChannelsPerFrame;
    d.mBitsPerChannel = bits;
    return d;
}

struct ALACDecode : FinchCodec {
    ALACDecoder *decoder = NULL;
    std::vector<UInt8> packed, input;

    bool open(void *cookie, UInt32 size)
    {
        ALACDecoder *made = new (std::nothrow) ALACDecoder;
        if (!made || made->Init(cookie, size)) {
            delete made;
            return false;
        }
        delete decoder;
        decoder = made;
        return true;
    }
    bool start()
    {
        if (format.mChannelsPerFrame > kALACMaxChannels)
            return false;
        setPCM(32, false);
        ALACSpecificConfig c = {};
        c.frameLength = CFSwapInt32HostToBig(format.mFramesPerPacket);
        c.bitDepth = (uint8_t)source_depth(format.mFormatFlags);
        c.pb = 40, c.mb = 10, c.kb = 14;
        c.numChannels = (uint8_t)format.mChannelsPerFrame;
        c.maxRun = CFSwapInt16HostToBig(255);
        c.sampleRate = CFSwapInt32HostToBig((UInt32)format.mSampleRate);
        return open(&c, sizeof c);
    }
    ~ALACDecode() override { delete decoder; }
    OSStatus reset() override { return noErr; }
    OSStatus setCookie(const UInt8 *cookie, UInt32 size) override
    {
        /* (files wrap it: 'frma' and 'alac' boxes, each before its contents) */
        while (size >= 12 && (!memcmp(cookie + 4, "frma", 4) || !memcmp(cookie + 4, "alac", 4)))
            cookie += 12, size -= 12;
        if (size < sizeof(ALACSpecificConfig))
            return BadProperty;
        ALACSpecificConfig c;
        memcpy(&c, cookie, sizeof c);
        UInt32 frames = CFSwapInt32BigToHost(c.frameLength);
        if (c.numChannels != format.mChannelsPerFrame || !frames || frames > 1 << 16 ||
            (c.bitDepth != 16 && c.bitDepth != 20 && c.bitDepth != 24 && c.bitDepth != 32))
            return BadProperty;
        std::vector<UInt8> copy(cookie, cookie + size);
        return open(copy.data(), size) ? noErr : BadProperty;
    }
    OSStatus decode(const UInt8 *packet, UInt32 size, UInt32 *frames) override
    {
        UInt32 most = decoder->mConfig.frameLength, bits = decoder->mConfig.bitDepth, channels = format.mChannelsPerFrame;
        UInt32 width = bits == 16 ? 2 : bits == 32 ? 4 : 3;
        packed.resize((size_t)most * channels * width);
        input.assign(packet, packet + size);
        input.resize(size + 16); /* (the bit reader looks a few bytes ahead) */
        BitBuffer buffer;
        BitBufferInit(&buffer, input.data(), size);
        uint32_t got = 0;
        if (decoder->Decode(&buffer, packed.data(), most, channels, &got) || got > most)
            return BadData;
        SInt32 *into = (SInt32 *)room(got);
        const UInt8 *p = packed.data();
        for (size_t i = 0; i < (size_t)got * channels; i++, p += width)
            into[i] = width == 2   ? (SInt32)((UInt32)p[0] << 16 | (UInt32)p[1] << 24)
                      : width == 3 ? (SInt32)((UInt32)p[0] << 8 | (UInt32)p[1] << 16 | (UInt32)p[2] << 24)
                                   : (SInt32)((UInt32)p[0] | (UInt32)p[1] << 8 | (UInt32)p[2] << 16 | (UInt32)p[3] << 24);
        *frames = got;
        return noErr;
    }
    UInt32 maximumPacket() override { return format.mFramesPerPacket * format.mChannelsPerFrame * 5 + 1; }
};

struct ALACEncode : FinchCodec {
    ALACEncoder *encoder = NULL;
    std::vector<SInt32> waiting;
    UInt32 depth = 16;
    UInt64 bytes = 0;
    bool done = false;

    bool open()
    {
        delete encoder;
        encoder = new (std::nothrow) ALACEncoder;
        if (!encoder)
            return false;
        AudioFormatDescription d = {};
        d.mSampleRate = format.mSampleRate;
        d.mFormatID = kALACFormatAppleLossless;
        d.mFormatFlags = format.mFormatFlags;
        d.mFramesPerPacket = format.mFramesPerPacket;
        d.mChannelsPerFrame = format.mChannelsPerFrame;
        encoder->SetFrameSize(format.mFramesPerPacket);
        waiting.clear(), packets.clear();
        taken = bytes = 0;
        done = false;
        prime = {0, 0};
        return !encoder->InitializeEncoder(d);
    }
    bool start()
    {
        if (format.mChannelsPerFrame > kALACMaxChannels || format.mFormatFlags < 1 || format.mFormatFlags > 4)
            return false;
        depth = source_depth(format.mFormatFlags);
        setPCM(depth, false);
        return open();
    }
    ~ALACEncode() override { delete encoder; }
    OSStatus reset() override { return open() ? noErr : Unsupported; }
    OSStatus packet(const SInt32 *samples, UInt32 frames)
    {
        UInt32 channels = format.mChannelsPerFrame, width = depth == 16 ? 2 : depth == 32 ? 4 : 3;
        std::vector<UInt8> in((size_t)frames * channels * width);
        UInt8 *p = in.data();
        for (size_t i = 0; i < (size_t)frames * channels; i++)
            for (UInt32 b = 4 - width; b < 4; b++)
                *p++ = (UInt8)((UInt32)samples[i] >> (8 * b));
        AudioFormatDescription from = alac_description(format, depth), to = {};
        to.mSampleRate = format.mSampleRate;
        to.mFormatID = kALACFormatAppleLossless;
        to.mFormatFlags = format.mFormatFlags;
        to.mFramesPerPacket = format.mFramesPerPacket;
        to.mChannelsPerFrame = channels;
        Packet made = {std::vector<UInt8>(maximumPacket() + 64 * channels), frames};
        int32_t size = (int32_t)in.size();
        if (encoder->Encode(from, to, in.data(), made.bytes.data(), &size))
            return BadData;
        made.bytes.resize((size_t)size);
        bytes += (UInt32)size;
        packets.push_back(std::move(made));
        return noErr;
    }
    OSStatus run(bool last)
    {
        size_t block = (size_t)format.mFramesPerPacket * format.mChannelsPerFrame, at = 0;
        OSStatus status = noErr;
        for (; !status && waiting.size() - at >= block; at += block)
            status = packet(waiting.data() + at, format.mFramesPerPacket);
        if (!status && last && waiting.size() > at) {
            status = packet(waiting.data() + at, (UInt32)((waiting.size() - at) / format.mChannelsPerFrame));
            at = waiting.size();
        }
        waiting.erase(waiting.begin(), waiting.begin() + (long)at);
        return status;
    }
    OSStatus encode(const void *samples, UInt32 frames) override
    {
        const SInt32 *in = (const SInt32 *)samples;
        waiting.insert(waiting.end(), in, in + (size_t)frames * format.mChannelsPerFrame);
        taken += frames;
        return run(false);
    }
    OSStatus finish() override
    {
        if (done)
            return noErr;
        done = true;
        UInt32 rest = (UInt32)(taken % format.mFramesPerPacket);
        prime.trailingFrames = rest ? format.mFramesPerPacket - rest : 0;
        return run(true);
    }
    UInt32 maximumPacket() override
    {
        return format.mFramesPerPacket * format.mChannelsPerFrame * (depth == 16 ? 2 : depth == 32 ? 4 : 3) + 8;
    }
    UInt32 cookie(UInt8 *into) override
    {
        uint32_t size = 256;
        encoder->GetMagicCookie(into, &size);
        /* (the open encoder leaves the average rate out) */
        if (done && taken && size >= sizeof(ALACSpecificConfig))
            put32(into + 16, (UInt32)((double)bytes * 8 * format.mSampleRate / (double)(taken + prime.trailingFrames)));
        return size;
    }
};

#pragma mark - FLAC

struct FLACDecode : FinchCodec {
    FLAC__StreamDecoder *decoder = NULL;
    std::vector<UInt8> head;
    const UInt8 *next = NULL;
    size_t left = 0;
    UInt32 got = 0;

    static FLAC__StreamDecoderReadStatus read(const FLAC__StreamDecoder *, FLAC__byte buffer[], size_t *bytes, void *me)
    {
        FLACDecode *c = (FLACDecode *)me;
        if (!c->left) {
            *bytes = 0;
            return FLAC__STREAM_DECODER_READ_STATUS_ABORT;
        }
        size_t n = *bytes < c->left ? *bytes : c->left;
        memcpy(buffer, c->next, n);
        c->next += n, c->left -= n, *bytes = n;
        return FLAC__STREAM_DECODER_READ_STATUS_CONTINUE;
    }
    static FLAC__StreamDecoderWriteStatus write(const FLAC__StreamDecoder *, const FLAC__Frame *frame, const FLAC__int32 *const buffer[], void *me)
    {
        FLACDecode *c = (FLACDecode *)me;
        UInt32 channels = c->format.mChannelsPerFrame, n = frame->header.blocksize;
        if (frame->header.channels != channels)
            return FLAC__STREAM_DECODER_WRITE_STATUS_ABORT;
        SInt32 *into = (SInt32 *)c->room(n);
        UInt32 shift = 32 - frame->header.bits_per_sample;
        for (UInt32 i = 0; i < n; i++)
            for (UInt32 k = 0; k < channels; k++)
                into[i * channels + k] = (SInt32)((UInt32)buffer[k][i] << shift);
        c->got = n;
        return FLAC__STREAM_DECODER_WRITE_STATUS_CONTINUE;
    }
    static void failed(const FLAC__StreamDecoder *, FLAC__StreamDecoderErrorStatus, void *) {}

    bool open()
    {
        if (decoder)
            FLAC__stream_decoder_delete(decoder);
        decoder = FLAC__stream_decoder_new();
        if (!decoder ||
            FLAC__stream_decoder_init_stream(decoder, read, NULL, NULL, NULL, NULL, write, NULL, failed, this) != FLAC__STREAM_DECODER_INIT_STATUS_OK)
            return false;
        if (head.empty())
            return true;
        next = head.data(), left = head.size();
        return FLAC__stream_decoder_process_until_end_of_metadata(decoder);
    }
    bool start()
    {
        if (format.mChannelsPerFrame > FLAC__MAX_CHANNELS)
            return false;
        setPCM(32, false);
        return open();
    }
    ~FLACDecode() override
    {
        if (decoder)
            FLAC__stream_decoder_delete(decoder);
    }
    OSStatus reset() override { return open() ? noErr : Unsupported; }
    OSStatus setCookie(const UInt8 *cookie, UInt32 size) override
    {
        /* a 'dfLa' box, a stream's start, or its STREAMINFO block with or without the header */
        if (size >= 12 && !memcmp(cookie + 4, "dfLa", 4))
            cookie += 12, size -= 12;
        else if (size >= 4 && !memcmp(cookie, "fLaC", 4))
            cookie += 4, size -= 4;
        if (size >= 38 && (cookie[0] & 0x7f) == 0)
            cookie += 4, size -= 4;
        if (size < 34)
            return BadProperty;
        static const UInt8 mark[8] = {'f', 'L', 'a', 'C', 0x80, 0, 0, 34};
        std::vector<UInt8> before = head;
        head.assign(mark, mark + 8);
        head.insert(head.end(), cookie, cookie + 34);
        if (open())
            return noErr;
        head = before;
        open();
        return BadProperty;
    }
    OSStatus decode(const UInt8 *packet, UInt32 size, UInt32 *frames) override
    {
        next = packet, left = size, got = 0;
        while (!got && left)
            if (!FLAC__stream_decoder_process_single(decoder))
                break;
        if (!got)
            FLAC__stream_decoder_process_single(decoder);
        FLAC__StreamDecoderState state = FLAC__stream_decoder_get_state(decoder);
        if (!got) {
            if (state == FLAC__STREAM_DECODER_ABORTED)
                open();
            else
                FLAC__stream_decoder_flush(decoder);
            return BadData;
        }
        *frames = got;
        return noErr;
    }
    UInt32 maximumPacket() override
    {
        if (head.size() == 42) {
            UInt32 most = (UInt32)head[8 + 7] << 16 | (UInt32)head[8 + 8] << 8 | head[8 + 9];
            if (most)
                return most;
        }
        return format.mFramesPerPacket * format.mChannelsPerFrame * 4 + 82;
    }
};

struct FLACEncode : FinchCodec {
    FLAC__StreamEncoder *encoder = NULL;
    UInt32 depth = 16, level = 5;
    UInt8 info[34] = {0};
    std::vector<UInt8> partial;
    bool done = false;

    static FLAC__StreamEncoderWriteStatus write(const FLAC__StreamEncoder *, const FLAC__byte buffer[], size_t bytes, uint32_t samples, uint32_t, void *me)
    {
        FLACEncode *c = (FLACEncode *)me;
        if (samples)
            c->packets.push_back({std::vector<UInt8>(buffer, buffer + bytes), samples});
        else if (bytes == 38 && (buffer[0] & 0x7f) == FLAC__METADATA_TYPE_STREAMINFO)
            memcpy(c->info, buffer + 4, 34);
        return FLAC__STREAM_ENCODER_WRITE_STATUS_OK;
    }
    static void metadata(const FLAC__StreamEncoder *, const FLAC__StreamMetadata *m, void *me)
    {
        FLACEncode *c = (FLACEncode *)me;
        const FLAC__StreamMetadata_StreamInfo &s = m->data.stream_info;
        if (m->type != FLAC__METADATA_TYPE_STREAMINFO)
            return;
        c->info[4] = (UInt8)(s.min_framesize >> 16), c->info[5] = (UInt8)(s.min_framesize >> 8), c->info[6] = (UInt8)s.min_framesize;
        c->info[7] = (UInt8)(s.max_framesize >> 16), c->info[8] = (UInt8)(s.max_framesize >> 8), c->info[9] = (UInt8)s.max_framesize;
        c->info[13] = (UInt8)((c->info[13] & 0xf0) | (s.total_samples >> 32 & 15));
        put32(c->info + 14, (UInt32)s.total_samples);
        memcpy(c->info + 18, s.md5sum, 16);
    }
    bool open()
    {
        if (encoder)
            FLAC__stream_encoder_delete(encoder);
        encoder = FLAC__stream_encoder_new();
        packets.clear();
        taken = 0;
        done = false;
        prime = {0, 0};
        if (!encoder)
            return false;
        FLAC__stream_encoder_set_streamable_subset(encoder, false);
        FLAC__stream_encoder_set_channels(encoder, format.mChannelsPerFrame);
        FLAC__stream_encoder_set_bits_per_sample(encoder, depth);
        FLAC__stream_encoder_set_sample_rate(encoder, (UInt32)format.mSampleRate);
        FLAC__stream_encoder_set_compression_level(encoder, level);
        FLAC__stream_encoder_set_blocksize(encoder, format.mFramesPerPacket);
        return FLAC__stream_encoder_init_stream(encoder, write, NULL, NULL, metadata, this) == FLAC__STREAM_ENCODER_INIT_STATUS_OK;
    }
    bool start()
    {
        if (format.mChannelsPerFrame > 2 || format.mFormatFlags < 1 || format.mFormatFlags > 4)
            return false;
        depth = source_depth(format.mFormatFlags);
        setPCM(depth, false);
        return open();
    }
    ~FLACEncode() override
    {
        if (encoder)
            FLAC__stream_encoder_delete(encoder);
    }
    OSStatus reset() override { return open() ? noErr : Unsupported; }
    OSStatus encode(const void *samples, UInt32 frames) override
    {
        const SInt32 *in = (const SInt32 *)samples;
        size_t n = (size_t)frames * format.mChannelsPerFrame;
        std::vector<SInt32> right(n);
        for (size_t i = 0; i < n; i++)
            right[i] = in[i] >> (32 - depth);
        taken += frames;
        return FLAC__stream_encoder_process_interleaved(encoder, right.data(), frames) ? noErr : BadData;
    }
    OSStatus finish() override
    {
        if (done)
            return noErr;
        done = true;
        UInt32 rest = (UInt32)(taken % format.mFramesPerPacket);
        prime.trailingFrames = rest ? format.mFramesPerPacket - rest : 0;
        return FLAC__stream_encoder_finish(encoder) ? noErr : BadData;
    }
    /* A frame of raw samples, and room for its headers. */
    UInt32 maximumPacket() override { return format.mFramesPerPacket * format.mChannelsPerFrame * depth / 8 + 82; }
    UInt32 cookie(UInt8 *into) override
    {
        static const UInt8 start[16] = {0, 0, 0, 50, 'd', 'f', 'L', 'a', 0, 0, 0, 0, 0x80, 0, 0, 34};
        memcpy(into, start, 16);
        memcpy(into + 16, info, 34);
        return 50;
    }
    UInt32 quality() override { return level; }
    OSStatus setQuality(UInt32 value) override
    {
        if (value > 8)
            return BadProperty;
        level = value;
        return open() ? noErr : BadProperty;
    }
};

#pragma mark - Opus

static bool
opus_rate(double rate)
{
    return rate == 8000 || rate == 12000 || rate == 16000 || rate == 24000 || rate == 48000;
}

/* Apple's decoder keeps back the stream's first 2.5 milliseconds, part of the encoder's
   priming: a caller counting its 312 leading frames from Apple's finds the sound there. After a
   reset it gives everything. */
struct OpusDecode : FinchCodec {
    OpusDecoder *decoder = NULL;
    UInt32 hold = 0;

    bool start()
    {
        int error = 0;
        if (!opus_rate(format.mSampleRate) || format.mChannelsPerFrame > 2)
            return false;
        setPCM(32, true);
        decoder = opus_decoder_create((opus_int32)format.mSampleRate, (int)format.mChannelsPerFrame, &error);
        hold = (UInt32)(format.mSampleRate / 400);
        return decoder && !error;
    }
    ~OpusDecode() override
    {
        if (decoder)
            opus_decoder_destroy(decoder);
    }
    OSStatus reset() override
    {
        opus_decoder_ctl(decoder, OPUS_RESET_STATE);
        hold = 0;
        return noErr;
    }
    OSStatus decode(const UInt8 *packet, UInt32 size, UInt32 *frames) override
    {
        UInt32 most = (UInt32)(format.mSampleRate * 0.12);
        int got = opus_decode_float(decoder, packet, (opus_int32)size, (float *)room(most), (int)most, 0);
        if (got < 0)
            return BadData;
        UInt32 drop = hold < (UInt32)got ? hold : (UInt32)got;
        hold -= drop;
        *frames = (UInt32)got - drop;
        memmove(out.data(), out.data() + (size_t)drop * pcm.mBytesPerFrame, (size_t)*frames * pcm.mBytesPerFrame);
        return noErr;
    }
    UInt32 maximumPacket() override { return 3008; }
};

#pragma mark - Vorbis

struct VorbisDecode : FinchCodec {
    vorbis_info info;
    vorbis_comment comment;
    vorbis_dsp_state state;
    vorbis_block block;
    bool open = false;

    void close()
    {
        if (open) {
            vorbis_block_clear(&block);
            vorbis_dsp_clear(&state);
            vorbis_comment_clear(&comment);
            vorbis_info_clear(&info);
        }
        open = false;
    }
    bool start()
    {
        setPCM(32, true);
        return true;
    }
    ~VorbisDecode() override { close(); }
    OSStatus reset() override
    {
        if (open)
            vorbis_synthesis_restart(&state);
        return noErr;
    }
    /* the count of headers but one, the sizes of all but the last (each as 255s and a rest), the three headers */
    OSStatus setCookie(const UInt8 *cookie, UInt32 size) override
    {
        UInt32 sizes[3] = {}, at = 1;
        if (size < 1 || cookie[0] != 2)
            return BadProperty;
        for (int i = 0; i < 2; i++) {
            UInt8 b;
            do {
                if (at >= size)
                    return BadProperty;
                sizes[i] += b = cookie[at++];
            } while (b == 255);
        }
        if ((UInt64)sizes[0] + sizes[1] > size - at)
            return BadProperty;
        sizes[2] = size - at - sizes[0] - sizes[1];
        close();
        vorbis_info_init(&info);
        vorbis_comment_init(&comment);
        bool good = true;
        for (int i = 0; good && i < 3; at += sizes[i++]) {
            ogg_packet packet = {};
            packet.packet = const_cast<UInt8 *>(cookie + at), packet.bytes = (long)sizes[i], packet.b_o_s = !i, packet.packetno = i;
            good = !vorbis_synthesis_headerin(&info, &comment, &packet);
        }
        if (!good || info.channels != (int)format.mChannelsPerFrame || vorbis_synthesis_init(&state, &info)) {
            vorbis_comment_clear(&comment);
            vorbis_info_clear(&info);
            return BadProperty;
        }
        vorbis_block_init(&state, &block);
        open = true;
        return noErr;
    }
    /* (the first packet gives nothing yet: each overlaps the one before; without its headers nothing can be told) */
    OSStatus decode(const UInt8 *packet, UInt32 size, UInt32 *frames) override
    {
        if (!open)
            return noErr;
        ogg_packet given = {};
        given.packet = const_cast<UInt8 *>(packet), given.bytes = (long)size;
        if (vorbis_synthesis(&block, &given) || vorbis_synthesis_blockin(&state, &block))
            return noErr;
        float **from;
        int got = vorbis_synthesis_pcmout(&state, &from);
        if (got <= 0)
            return noErr;
        UInt32 channels = format.mChannelsPerFrame;
        float *into = (float *)room((UInt32)got);
        for (int i = 0; i < got; i++)
            for (UInt32 k = 0; k < channels; k++)
                into[(UInt32)i * channels + k] = from[k][i];
        vorbis_synthesis_read(&state, got);
        *frames = (UInt32)got;
        return noErr;
    }
    UInt32 maximumPacket() override { return 4096; }
};

struct OpusEncode : FinchCodec {
    OpusEncoder *encoder = NULL;
    std::vector<float> waiting;
    SInt32 rate = OPUS_AUTO;
    UInt32 effort = 10;
    UInt64 made = 0;
    bool done = false;

    bool open()
    {
        int error = 0;
        if (encoder)
            opus_encoder_destroy(encoder);
        encoder = opus_encoder_create((opus_int32)format.mSampleRate, (int)format.mChannelsPerFrame, OPUS_APPLICATION_VOIP, &error);
        waiting.clear(), packets.clear();
        made = taken = 0;
        done = false;
        if (!encoder || error)
            return false;
        opus_int32 ahead = 0;
        opus_encoder_ctl(encoder, OPUS_GET_LOOKAHEAD(&ahead));
        prime = {(UInt32)ahead, 0};
        opus_encoder_ctl(encoder, OPUS_SET_BITRATE(rate));
        opus_encoder_ctl(encoder, OPUS_SET_COMPLEXITY((int)effort));
        return true;
    }
    bool start()
    {
        if (!opus_rate(format.mSampleRate) || format.mChannelsPerFrame > 2)
            return false;
        /* a packet is 2.5, 5, 10, 20, 40 or 60 milliseconds */
        double length = format.mFramesPerPacket * 400.0 / format.mSampleRate;
        if (length != 1 && length != 2 && length != 4 && length != 8 && length != 16 && length != 24)
            return false;
        setPCM(32, true);
        return open();
    }
    ~OpusEncode() override
    {
        if (encoder)
            opus_encoder_destroy(encoder);
    }
    OSStatus reset() override { return open() ? noErr : Unsupported; }
    OSStatus run()
    {
        size_t block = (size_t)format.mFramesPerPacket * format.mChannelsPerFrame, at = 0;
        OSStatus status = noErr;
        for (; waiting.size() - at >= block; at += block) {
            Packet packet = {std::vector<UInt8>(maximumPacket()), 0};
            opus_int32 size = opus_encode_float(encoder, waiting.data() + at, (int)format.mFramesPerPacket, packet.bytes.data(),
                                                (opus_int32)packet.bytes.size());
            if (size < 0) {
                status = BadData;
                break;
            }
            packet.bytes.resize((size_t)size);
            packets.push_back(std::move(packet));
            made++;
        }
        waiting.erase(waiting.begin(), waiting.begin() + (long)at);
        return status;
    }
    OSStatus encode(const void *samples, UInt32 frames) override
    {
        const float *in = (const float *)samples;
        waiting.insert(waiting.end(), in, in + (size_t)frames * format.mChannelsPerFrame);
        taken += frames;
        return run();
    }
    OSStatus finish() override
    {
        if (done || !taken)
            return noErr;
        done = true;
        UInt32 n = format.mFramesPerPacket;
        UInt64 all = (taken + prime.leadingFrames + n - 1) / n;
        prime.trailingFrames = (UInt32)(all * n - taken - prime.leadingFrames);
        while (made < all) {
            waiting.resize((size_t)n * format.mChannelsPerFrame, 0);
            OSStatus status = run();
            if (status)
                return status;
        }
        return noErr;
    }
    UInt32 maximumPacket() override { return format.mChannelsPerFrame == 1 ? 750 : 1276; }
    UInt32 cookie(UInt8 *into) override
    {
        memset(into, 0, 28);
        put32(into, OPUS_APPLICATION_VOIP);
        put32(into + 4, (UInt32)format.mSampleRate);
        put32(into + 8, format.mFramesPerPacket);
        put32(into + 12, (UInt32)OPUS_AUTO);
        put32(into + 16, format.mChannelsPerFrame);
        return 28;
    }
    bool rateRange(UInt32 *least, UInt32 *most) override
    {
        *least = 6000, *most = 512000;
        return true;
    }
    SInt32 bitRate() override { return rate; }
    OSStatus setBitRate(SInt32 value) override
    {
        if (value <= 0 && value != OPUS_AUTO && value != OPUS_BITRATE_MAX)
            return BadProperty;
        rate = value;
        return opus_encoder_ctl(encoder, OPUS_SET_BITRATE(value)) == OPUS_OK ? noErr : BadProperty;
    }
    UInt32 quality() override { return effort; }
    OSStatus setQuality(UInt32 value) override
    {
        if (value > 10)
            return BadProperty;
        effort = value;
        opus_encoder_ctl(encoder, OPUS_SET_COMPLEXITY((int)value));
        return noErr;
    }
};

#pragma mark - MPEG audio

/* The frames a layer's filters are behind by are held back at the start, as Apple's decoder
   does, and given at the end: the sound is where the encoder had it. */
struct MPEGDecode : FinchCodec {
    mp3dec_t decoder;
    UInt32 delay = 0, hold = 0, lastSize = 0;
    UInt8 last[4] = {0};

    bool start()
    {
        if (format.mChannelsPerFrame > 2)
            return false;
        setPCM(32, true);
        delay = format.mFormatID == kAudioFormatMPEGLayer3 ? 529 : 241;
        reset();
        return true;
    }
    OSStatus reset() override
    {
        mp3dec_init(&decoder);
        hold = delay;
        last[0] = 0;
        return noErr;
    }
    OSStatus drain(UInt32 *frames) override
    {
        /* a packet of silence brings out what's left */
        std::vector<UInt8> silence(lastSize);
        if (!last[0] || hold)
            return noErr;
        memcpy(silence.data(), last, 4);
        silence[1] |= 1; /* (no checksum) */
        OSStatus status = decode(silence.data(), lastSize, frames);
        last[0] = 0;
        if (*frames > delay)
            *frames = delay;
        return status;
    }
    OSStatus decode(const UInt8 *packet, UInt32 size, UInt32 *frames) override
    {
        float samples[MINIMP3_MAX_SAMPLES_PER_FRAME];
        mp3dec_frame_info_t info = {};
        int got = mp3dec_decode_frame(&decoder, packet, (int)size, samples, &info);
        if (!info.frame_bytes || !info.channels)
            return BadData;
        UInt32 channels = format.mChannelsPerFrame, n = got > 0 ? (UInt32)got : format.mFramesPerPacket;
        float *into = (float *)room(n);
        /* (a packet whose data starts in packets that weren't given is silence) */
        for (UInt32 i = 0; i < n; i++)
            for (UInt32 k = 0; k < channels; k++)
                into[i * channels + k] = got > 0 ? samples[i * (UInt32)info.channels + (k < (UInt32)info.channels ? k : 0)] : 0;
        memcpy(last, packet, 4);
        lastSize = (UInt32)info.frame_bytes;
        UInt32 drop = hold < n ? hold : n;
        hold -= drop;
        *frames = n - drop;
        memmove(into, into + (size_t)drop * channels, (size_t)*frames * channels * sizeof *into);
        return noErr;
    }
    UInt32 maximumPacket() override { return 4096 * format.mChannelsPerFrame; }
};

#pragma mark - IMA 4:1

/*
 * A packet is 34 bytes for each channel in turn: the predictor's upper nine bits and the step's
 * index, then 64 four-bit differences, the lower half of a byte first. What a header leaves out
 * of the predictor is taken from the packet before, when the two fit together.
 */
static const SInt16 ima_steps[89] = {
    7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97, 107, 118,
    130, 143, 157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658, 724, 796, 876, 963, 1060, 1166,
    1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358, 5894, 6484, 7132, 7845,
    8630, 9493, 10442, 11487, 12635, 13899, 15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767};

struct IMAState {
    int value = 0, index = 0;

    void apply(UInt32 code)
    {
        static const int moves[8] = {-1, -1, -1, -1, 2, 4, 6, 8};
        int step = ima_steps[index], change = step >> 3;
        if (code & 4)
            change += step;
        if (code & 2)
            change += step >> 1;
        if (code & 1)
            change += step >> 2;
        value += code & 8 ? -change : change;
        value = value > 32767 ? 32767 : value < -32768 ? -32768 : value;
        index += moves[code & 7];
        index = index < 0 ? 0 : index > 88 ? 88 : index;
    }
    UInt32 choose(int sample) const
    {
        int step = ima_steps[index], off = sample - value;
        UInt32 code = off < 0 ? 8 : 0;
        off = off < 0 ? -off : off;
        if (off >= step)
            code |= 4, off -= step;
        if (off >= step >> 1)
            code |= 2, off -= step >> 1;
        if (off >= step >> 2)
            code |= 1;
        return code;
    }
};

struct IMACodec : FinchCodec {
    enum { Frames = 64, Bytes = 34 };
    IMAState states[2];

    bool start()
    {
        UInt32 channels = format.mChannelsPerFrame;
        if (channels > 2)
            return false;
        pcm = {format.mSampleRate, kAudioFormatLinearPCM, kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, 2 * channels, 1,
               2 * channels, channels, 16, 0};
        return true;
    }
    OSStatus reset() override
    {
        states[0] = states[1] = IMAState();
        prime.trailingFrames = 0;
        packets.clear();
        return noErr;
    }
    UInt32 maximumPacket() override { return Bytes * format.mChannelsPerFrame; }
};

struct IMADecode : IMACodec {
    OSStatus decode(const UInt8 *packet, UInt32 size, UInt32 *frames) override
    {
        UInt32 channels = format.mChannelsPerFrame;
        if (size < maximumPacket())
            return BadData;
        SInt16 *to = (SInt16 *)room(Frames);
        for (UInt32 c = 0; c < channels; c++, packet += Bytes) {
            IMAState &s = states[c];
            int value = (SInt16)(packet[0] << 8 | (packet[1] & 0x80)), index = packet[1] & 0x7f;
            index = index > 88 ? 88 : index;
            if (index != s.index || abs(value - s.value) > 0x7f)
                s.value = value, s.index = index;
            for (UInt32 i = 0; i < Frames; i++) {
                s.apply(packet[2 + i / 2] >> (i & 1 ? 4 : 0) & 15);
                to[i * channels + c] = (SInt16)s.value;
            }
        }
        *frames = Frames;
        return noErr;
    }
};

struct IMAEncode : IMACodec {
    std::vector<SInt16> held; /* less than a packet, until more comes */

    void write(const SInt16 *from)
    {
        UInt32 channels = format.mChannelsPerFrame;
        Packet p;
        p.frames = 0;
        for (UInt32 c = 0; c < channels; c++) {
            IMAState &s = states[c];
            p.bytes.push_back((UInt8)(s.value >> 8));
            p.bytes.push_back((UInt8)((s.value & 0x80) | s.index));
            for (UInt32 i = 0, low = 0; i < Frames; i++) {
                UInt32 code = s.choose(from[i * channels + c]);
                s.apply(code);
                if (i & 1)
                    p.bytes.push_back((UInt8)(low | code << 4));
                low = code;
            }
        }
        packets.push_back(p);
    }
    OSStatus encode(const void *data, UInt32 frames) override
    {
        const SInt16 *from = (const SInt16 *)data;
        size_t whole = Frames * format.mChannelsPerFrame, at = 0;
        held.insert(held.end(), from, from + frames * format.mChannelsPerFrame);
        for (; held.size() - at >= whole; at += whole)
            write(&held[at]);
        held.erase(held.begin(), held.begin() + (long)at);
        return noErr;
    }
    OSStatus finish() override
    {
        if (held.empty())
            return noErr;
        prime.trailingFrames = Frames - (UInt32)held.size() / format.mChannelsPerFrame;
        held.resize(Frames * format.mChannelsPerFrame);
        write(held.data());
        held.clear();
        return noErr;
    }
    OSStatus reset() override
    {
        held.clear();
        return IMACodec::reset();
    }
};

#pragma mark - The interface

bool
FinchCodecSupports(UInt32 id, bool encoding)
{
    switch (id) {
    case kAudioFormatMPEG4AAC:
    case kAudioFormatAppleLossless:
    case kAudioFormatFLAC:
    case kAudioFormatAppleIMA4:
    case kAudioFormatOpus: return true;
    case kAudioFormatMPEG4AAC_HE:
    case kAudioFormatMPEG4AAC_HE_V2:
    case kFinchAudioFormatVorbis:
    case kAudioFormatMPEGLayer1:
    case kAudioFormatMPEGLayer2:
    case kAudioFormatMPEGLayer3: return !encoding;
    default: return false;
    }
}

bool
FinchCodecComplete(AudioStreamBasicDescription *a, bool encoding)
{
    if (!FinchCodecSupports(a->mFormatID, encoding) || !a->mChannelsPerFrame || a->mChannelsPerFrame > 8 || !(a->mSampleRate > 0))
        return false;
    UInt32 usual = 0;
    switch (a->mFormatID) {
    case kAudioFormatMPEG4AAC:
        if (a->mFormatFlags && a->mFormatFlags != kMPEG4Object_AAC_LC)
            return false;
        usual = 1024;
        if (a->mFramesPerPacket && a->mFramesPerPacket != usual)
            return false;
        break;
    case kAudioFormatMPEG4AAC_HE:
    case kAudioFormatMPEG4AAC_HE_V2:
        usual = 2048;
        if ((a->mFramesPerPacket && a->mFramesPerPacket != usual) || (a->mFormatID == kAudioFormatMPEG4AAC_HE_V2 && a->mChannelsPerFrame > 2))
            return false;
        break;
    case kAudioFormatAppleLossless: usual = 4096; break;
    case kAudioFormatFLAC: usual = 4608; break;
    case kAudioFormatAppleIMA4:
        usual = 64;
        if (a->mChannelsPerFrame > 2 || (a->mFramesPerPacket && a->mFramesPerPacket != usual))
            return false;
        break;
    case kAudioFormatOpus: usual = (UInt32)(a->mSampleRate / 400); break;
    case kAudioFormatMPEGLayer1: usual = 384; break;
    case kAudioFormatMPEGLayer2: usual = 1152; break;
    case kAudioFormatMPEGLayer3: usual = a->mSampleRate < 32000 ? 576 : 1152; break;
    }
    if (!a->mFramesPerPacket) /* (Vorbis's vary) */
        a->mFramesPerPacket = usual;
    a->mBytesPerPacket = a->mFormatID == kAudioFormatAppleIMA4 ? 34 * a->mChannelsPerFrame : 0;
    a->mBytesPerFrame = a->mBitsPerChannel = 0;
    return a->mFramesPerPacket <= 1 << 16;
}

template <class T> static FinchCodec *
begin(const AudioStreamBasicDescription *format)
{
    T *codec = new (std::nothrow) T;
    if (!codec)
        return NULL;
    codec->format = *format;
    if (codec->start())
        return codec;
    delete codec;
    return NULL;
}

OSStatus
FinchCodecCreate(const AudioStreamBasicDescription *given, bool encoding, FinchCodec **result)
{
    AudioStreamBasicDescription format = *given;
    FinchCodec *codec = NULL;
    if (!FinchCodecComplete(&format, encoding))
        return Unsupported;
    switch (format.mFormatID) {
    case kAudioFormatMPEG4AAC: codec = encoding ? begin<AACEncode>(&format) : begin<AACDecode>(&format); break;
    case kAudioFormatMPEG4AAC_HE:
    case kAudioFormatMPEG4AAC_HE_V2: codec = begin<AACDecode>(&format); break;
    case kAudioFormatAppleLossless: codec = encoding ? begin<ALACEncode>(&format) : begin<ALACDecode>(&format); break;
    case kAudioFormatFLAC: codec = encoding ? begin<FLACEncode>(&format) : begin<FLACDecode>(&format); break;
    case kAudioFormatOpus: codec = encoding ? begin<OpusEncode>(&format) : begin<OpusDecode>(&format); break;
    case kAudioFormatAppleIMA4: codec = encoding ? begin<IMAEncode>(&format) : begin<IMADecode>(&format); break;
    case kFinchAudioFormatVorbis: codec = begin<VorbisDecode>(&format); break;
    default: codec = begin<MPEGDecode>(&format); break;
    }
    *result = codec;
    return codec ? noErr : Unsupported;
}

void FinchCodecFree(FinchCodec *c) { delete c; }
OSStatus FinchCodecReset(FinchCodec *c) { return c->reset(); }
void FinchCodecGetPCM(FinchCodec *c, AudioStreamBasicDescription *pcm) { *pcm = c->pcm; }
UInt32 FinchCodecMaximumPacket(FinchCodec *c) { return c->maximumPacket(); }
void FinchCodecGetPrime(FinchCodec *c, AudioConverterPrimeInfo *info) { *info = c->prime; }
OSStatus FinchCodecSetCookie(FinchCodec *c, const void *cookie, UInt32 size) { return c->setCookie((const UInt8 *)cookie, size); }

OSStatus
FinchCodecDecode(FinchCodec *c, const void *packet, UInt32 size, const void **pcm, UInt32 *frames)
{
    *frames = 0;
    OSStatus status = packet ? c->decode((const UInt8 *)packet, size, frames) : c->drain(frames);
    *pcm = c->out.data();
    return status;
}

OSStatus FinchCodecEncode(FinchCodec *c, const void *pcm, UInt32 frames) { return c->encode(pcm, frames); }
OSStatus FinchCodecFinish(FinchCodec *c) { return c->finish(); }

bool
FinchCodecNextPacket(FinchCodec *c, const void **bytes, UInt32 *size, UInt32 *variableFrames)
{
    if (c->packets.empty())
        return false;
    const Packet &p = c->packets.front();
    *bytes = p.bytes.data(), *size = (UInt32)p.bytes.size(), *variableFrames = p.frames;
    return true;
}

void FinchCodecDropPacket(FinchCodec *c) { c->packets.pop_front(); }
UInt32 FinchCodecCopyCookie(FinchCodec *c, UInt8 out[256]) { return c->cookie(out); }
bool FinchCodecBitRateRange(FinchCodec *c, UInt32 *least, UInt32 *most) { return c->rateRange(least, most); }
SInt32 FinchCodecBitRate(FinchCodec *c) { return c->bitRate(); }
OSStatus FinchCodecSetBitRate(FinchCodec *c, SInt32 rate) { return c->setBitRate(rate); }
UInt32 FinchCodecQuality(FinchCodec *c) { return c->quality(); }
OSStatus FinchCodecSetQuality(FinchCodec *c, UInt32 quality) { return c->setQuality(quality); }

UInt32
FinchCodecListBitRates(FinchCodec *c, AudioValueRange *list, UInt32 most)
{
    static const UInt32 aac[] = {8000, 12000, 16000, 20000, 24000, 28000, 32000, 40000, 48000, 56000, 64000, 72000, 80000, 96000,
                                 112000, 128000, 144000, 160000, 192000, 224000, 256000, 288000, 320000};
    static const UInt32 opus[] = {6000, 7000, 8000, 12000, 16000, 20000, 24000, 28000, 32000, 40000, 50000, 60000, 80000, 100000,
                                  120000, 160000, 256000, 512000};
    bool isOpus = c->format.mFormatID == kAudioFormatOpus;
    const UInt32 *rates = isOpus ? opus : aac;
    UInt32 count = isOpus ? sizeof opus / sizeof *opus : sizeof aac / sizeof *aac, low, high, n = 0;
    if (!c->rateRange(&low, &high))
        return 0;
    for (UInt32 i = 0; i < count; i++)
        if (rates[i] >= low && rates[i] <= high && n < most)
            list[n++] = {(Float64)rates[i], (Float64)rates[i]};
    return n;
}

UInt32
FinchCodecListSampleRates(FinchCodec *c, AudioValueRange *list, UInt32 most)
{
    static const double aac[] = {8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000}, opus[] = {8000, 12000, 16000, 24000, 48000};
    bool isOpus = c->format.mFormatID == kAudioFormatOpus;
    UInt32 low, high, n = 0;
    if (c->format.mFormatID == kAudioFormatAppleIMA4 && most) { /* (any) */
        list[0] = {0, 0};
        return 1;
    }
    if (!c->rateRange(&low, &high))
        return 0;
    for (UInt32 i = 0; i < (isOpus ? 5 : 9) && n < most; i++, n++)
        list[n].mMinimum = list[n].mMaximum = isOpus ? opus[i] : aac[i];
    return n;
}
