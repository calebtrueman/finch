/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Decoders as audio components ('adec'), for programs that look for one or feed it themselves with the AudioCodec calls: Opus
 * and Vorbis, over the codecs the converter uses (AudioCodecs.h). They work as macOS's do: one packet goes in, all of its sound
 * comes out (32-bit floats, interleaved), and a decoder's cookie says what the stream is, whatever format is given beside it.
 * AudioCodec calls also reach the codecs a program registers itself (AudioComponentRegister), by their selectors.
 *
 * Where macOS loses the packet it holds (too little room for the largest packet's sound, or another packet offered before the
 * last one was decoded), Finch keeps it, and says so in the first case (kAudioCodecNotEnoughBufferSpaceError).
 */
#include "AudioCodecs.h"
#include "AudioComponents.h"
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

enum { kLargestCookie = 1 << 20 };

typedef struct {
    AudioComponentPlugInInterface interface; /* first: what the component calls know an instance by */
    pthread_mutex_t lock;
    UInt32 formatID;
    AudioStreamBasicDescription in, out;
    UInt8 *cookie;
    UInt32 cookieSize;
    FinchCodec *codec; /* NULL until it's initialized */
    Boolean primed;    /* `priming` was asked for, and the cookie's doesn't count */
    UInt32 priming, drop;
    UInt8 packet[4096];
    UInt32 packetSize;
    Boolean holds;
} Decoder;

static UInt32
largest_packet(const Decoder *d)
{
    return d->formatID == kAudioFormatOpus ? 3008 : 4096;
}

static UInt32
packet_frames(const Decoder *d)
{
    if (d->formatID != kAudioFormatOpus)
        return 8192;
    return d->in.mFramesPerPacket ? d->in.mFramesPerPacket : 5760;
}

static AudioStreamBasicDescription
floats(Float64 rate, UInt32 channels)
{
    return (AudioStreamBasicDescription){rate, kAudioFormatLinearPCM, kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, 4 * channels, 1, 4 * channels, channels, 32, 0};
}

#pragma mark - The formats

static const Float64 opus_rates[] = {8000, 12000, 16000, 24000, 48000};
static const UInt32 opus_lengths[] = {25, 50, 100, 200, 400, 600, 0}; /* in tenths of a millisecond */
static const UInt32 vorbis_lengths[] = {0, 64, 128, 256, 512, 1024, 2048, 4096};
static const AudioChannelLayoutTag layouts[] = {kAudioChannelLayoutTag_Mono, kAudioChannelLayoutTag_Stereo, kAudioChannelLayoutTag_Ogg_3_0,
    kAudioChannelLayoutTag_WAVE_4_0_B, kAudioChannelLayoutTag_Ogg_5_0, kAudioChannelLayoutTag_Ogg_5_1, kAudioChannelLayoutTag_Ogg_6_1, kAudioChannelLayoutTag_Ogg_7_1};
#define COUNT(a) (sizeof(a) / sizeof *(a))

static UInt32
most_channels(const Decoder *d)
{
    return d->formatID == kAudioFormatOpus ? 2 : 8;
}

static size_t
list_inputs(const Decoder *d, AudioStreamBasicDescription *list)
{
    size_t n = 0;
    for (UInt32 channels = 1; channels <= most_channels(d); channels++) {
        if (d->formatID != kAudioFormatOpus) {
            for (size_t i = 0; i < COUNT(vorbis_lengths); i++)
                list[n++] = (AudioStreamBasicDescription){0, d->formatID, 0, 0, vorbis_lengths[i], 0, channels, 0, 0};
            continue;
        }
        for (size_t r = 0; r < COUNT(opus_rates); r++)
            for (size_t i = 0; i < COUNT(opus_lengths); i++)
                list[n++] = (AudioStreamBasicDescription){opus_rates[r], d->formatID, 0, 0, (UInt32)opus_rates[r] / 1000 * opus_lengths[i] / 10, 0, channels, 0, 0};
    }
    return n;
}

static size_t
list_outputs(const Decoder *d, AudioStreamBasicDescription *list)
{
    size_t n = 0;
    for (UInt32 channels = 1; channels <= most_channels(d); channels++) {
        if (d->formatID != kAudioFormatOpus)
            list[n++] = floats(0, channels);
        else
            for (size_t r = 0; r < COUNT(opus_rates); r++)
                list[n++] = floats(opus_rates[r], channels);
    }
    return n;
}

/* The stream is one the decoder lists (a rate of 0 in the list is any). */
static Boolean
takes(const Decoder *d, const AudioStreamBasicDescription *in)
{
    AudioStreamBasicDescription list[128];
    size_t n = list_inputs(d, list);
    for (size_t i = 0; i < n; i++)
        if (in->mFormatID == list[i].mFormatID && in->mChannelsPerFrame == list[i].mChannelsPerFrame && in->mFramesPerPacket == list[i].mFramesPerPacket &&
            (!list[i].mSampleRate || in->mSampleRate == list[i].mSampleRate))
            return true;
    return false;
}

static Boolean
gives(const Decoder *d, const AudioStreamBasicDescription *out)
{
    AudioStreamBasicDescription wanted = floats(out->mSampleRate, out->mChannelsPerFrame);
    return out->mChannelsPerFrame && out->mChannelsPerFrame <= most_channels(d) && out->mFormatID == wanted.mFormatID && out->mFormatFlags == wanted.mFormatFlags &&
        out->mBytesPerFrame == wanted.mBytesPerFrame && out->mBitsPerChannel == wanted.mBitsPerChannel;
}

static void
set_input(Decoder *d, const AudioStreamBasicDescription *in)
{
    d->in = (AudioStreamBasicDescription){in->mSampleRate, d->formatID, 0, 0, in->mFramesPerPacket, 0, in->mChannelsPerFrame, 0, 0};
    d->out = floats(in->mSampleRate, in->mChannelsPerFrame);
}

static UInt32
big32(const UInt8 *p)
{
    return (UInt32)p[0] << 24 | (UInt32)p[1] << 16 | (UInt32)p[2] << 8 | p[3];
}

/* The cookie of an Ogg file ("OpusHead") or of Apple's encoder (big-endian: application, rate, frames, bit rate, channels), or
   Vorbis's three headers as Xiph laces them. It says what comes in, and so what goes out. */
static OSStatus
set_cookie(Decoder *d, const UInt8 *cookie, UInt32 size)
{
    AudioStreamBasicDescription in = {.mFormatID = d->formatID};
    UInt32 priming = 0;
    if (d->formatID == kAudioFormatOpus) {
        if (size >= 19 && !memcmp(cookie, "OpusHead", 8)) {
            in.mSampleRate = 48000;
            in.mChannelsPerFrame = cookie[9];
            priming = cookie[10] | (UInt32)cookie[11] << 8;
        } else if (size == 28) {
            in.mSampleRate = big32(cookie + 4);
            in.mFramesPerPacket = big32(cookie + 8);
            in.mChannelsPerFrame = big32(cookie + 16);
            priming = (UInt32)(in.mSampleRate / 400);
        } else
            return kAudioCodecBadPropertySizeError;
    } else {
        UInt32 at = 1, first = 0;
        for (int i = 0; i < 2; i++) {
            UInt8 b;
            do {
                if (at >= size || size > kLargestCookie || cookie[0] != 2)
                    return kAudioCodecUnsupportedFormatError;
                b = cookie[at++];
                first += i ? 0 : b;
            } while (b == 255);
        }
        if (first < 30 || size - at < first || memcmp(cookie + at, "\1vorbis", 7))
            return kAudioCodecUnsupportedFormatError;
        const UInt8 *head = cookie + at;
        in.mChannelsPerFrame = head[11];
        in.mSampleRate = head[12] | (UInt32)head[13] << 8 | (UInt32)head[14] << 16 | (UInt32)head[15] << 24;
    }
    if (!takes(d, &in))
        return kAudioCodecUnsupportedFormatError;
    UInt8 *copy = malloc(size);
    if (!copy)
        return kAudio_MemFullError;
    memcpy(copy, cookie, size);
    free(d->cookie);
    d->cookie = copy, d->cookieSize = size;
    if (!d->primed)
        d->priming = priming;
    set_input(d, &in);
    return noErr;
}

#pragma mark - The calls

#define DECODER(self) Decoder *d = (Decoder *)(self)
#define LOCKED(expression)                       \
    do {                                         \
        pthread_mutex_lock(&d->lock);            \
        OSStatus result_ = (expression);         \
        pthread_mutex_unlock(&d->lock);          \
        return result_;                          \
    } while (0)

typedef struct { AudioCodecPropertyID property; UInt32 size; Boolean writable; } Property;

/* What macOS's decoders answer to. */
static Boolean
find_property(const Decoder *d, AudioCodecPropertyID property, Property *found)
{
    Boolean opus = d->formatID == kAudioFormatOpus;
    const UInt32 format = sizeof(AudioStreamBasicDescription), layout = sizeof(AudioChannelLayout);
    AudioStreamBasicDescription list[128];
    const UInt32 inputs = (UInt32)list_inputs(d, list) * format, outputs = (UInt32)list_outputs(d, list) * format, counts = 4 * most_channels(d);
    const Property all[] = {
        {kAudioCodecPropertyNameCFString, sizeof(CFStringRef), false}, {kAudioCodecPropertyManufacturerCFString, sizeof(CFStringRef), false},
        {kAudioCodecPropertyFormatCFString, sizeof(CFStringRef), false}, {kAudioCodecPropertySupportedInputFormats, inputs, false},
        {kAudioCodecPropertySupportedOutputFormats, outputs, false}, {kAudioCodecPropertyMinimumNumberInputPackets, 4, false},
        {kAudioCodecPropertyMinimumNumberOutputPackets, 4, false}, {kAudioCodecPropertyAvailableNumberChannels, counts, false},
        {kAudioCodecPropertyDoesSampleRateConversion, 4, false}, {kAudioCodecPropertyAvailableInputChannelLayoutTags, counts, false},
        {kAudioCodecPropertyAvailableOutputChannelLayoutTags, counts, false}, {kAudioCodecPropertyInputFormatsForOutputFormat, inputs, false},
        {kAudioCodecPropertyOutputFormatsForInputFormat, outputs, false}, {kAudioCodecPropertyFormatInfo, sizeof(AudioFormatInfo), false},
        {kAudioCodecPropertyInputBufferSize, 4, false}, {kAudioCodecPropertyPacketFrameSize, 4, false},
        {kAudioCodecPropertyHasVariablePacketByteSizes, 4, false}, {kAudioCodecPropertyMaximumPacketByteSize, 4, false},
        {kAudioCodecPropertyCurrentInputFormat, format, true}, {kAudioCodecPropertyCurrentOutputFormat, format, true},
        {kAudioCodecPropertyMagicCookie, d->cookie || !opus ? d->cookieSize : 28, true}, {kAudioCodecPropertyUsedInputBufferSize, 4, false},
        {kAudioCodecPropertyIsInitialized, 4, false}, {kAudioCodecPropertyCurrentInputSampleRate, 8, true},
        {kAudioCodecPropertyCurrentOutputSampleRate, 8, !opus}, {kAudioCodecPropertyPrimeMethod, 4, false},
        {kAudioCodecPropertyPrimeInfo, sizeof(AudioCodecPrimeInfo), true}, {kAudioCodecPropertyCurrentInputChannelLayout, layout, opus},
        {kAudioCodecPropertyCurrentOutputChannelLayout, layout, false}, {kAudioCodecPropertyRequiresPacketDescription, 4, false},
    };
    for (size_t i = 0; i < COUNT(all); i++)
        if (all[i].property == property) {
            *found = all[i];
            return true;
        }
    return false;
}

static OSStatus
get_info(Decoder *d, AudioCodecPropertyID property, UInt32 *size, Boolean *writable)
{
    Property p;
    if (!find_property(d, property, &p))
        return kAudioCodecUnknownPropertyError;
    if (size) *size = p.size;
    if (writable) *writable = p.writable;
    return noErr;
}

static OSStatus
get_list(const void *list, size_t element, size_t count, UInt32 *size, void *data)
{
    size_t fits = *size / element;
    *size = (UInt32)((fits < count ? fits : count) * element);
    memcpy(data, list, *size);
    return noErr;
}

static OSStatus
get(Decoder *d, AudioCodecPropertyID property, UInt32 *size, void *data)
{
    Property p;
    Boolean opus = d->formatID == kAudioFormatOpus;
    AudioStreamBasicDescription list[128];
    if (!find_property(d, property, &p))
        return kAudioCodecUnknownPropertyError;
    if (!size || !data)
        return kAudio_ParamError;
    switch (property) { /* the lists: as much as there is room for */
    case kAudioCodecPropertySupportedInputFormats:
    case kAudioCodecPropertyInputFormatsForOutputFormat: return get_list(list, sizeof *list, list_inputs(d, list), size, data);
    case kAudioCodecPropertySupportedOutputFormats: return get_list(list, sizeof *list, list_outputs(d, list), size, data);
    case kAudioCodecPropertyOutputFormatsForInputFormat: {
        AudioStreamBasicDescription in;
        if (*size < p.size)
            return kAudioCodecBadPropertySizeError;
        memcpy(&in, data, sizeof in);
        if (!takes(d, &in))
            return kAudioCodecUnsupportedFormatError;
        in = floats(in.mSampleRate, in.mChannelsPerFrame);
        return get_list(&in, sizeof in, 1, size, data);
    }
    case kAudioCodecPropertyMagicCookie:
        if (!d->cookie) {
            if (opus)
                return kAudioCodecStateError;
            *size = 0;
            return noErr;
        }
        if (*size < d->cookieSize)
            return kAudioCodecBadPropertySizeError;
        return get_list(d->cookie, d->cookieSize, 1, size, data);
    }
    if (*size != p.size)
        return kAudioCodecBadPropertySizeError;
    UInt32 number = 0;
    switch (property) {
    case kAudioCodecPropertyAvailableNumberChannels:
        for (UInt32 i = 0; i < most_channels(d); i++) ((UInt32 *)data)[i] = i + 1;
        return noErr;
    case kAudioCodecPropertyAvailableInputChannelLayoutTags:
    case kAudioCodecPropertyAvailableOutputChannelLayoutTags: memcpy(data, layouts, p.size); return noErr;
    case kAudioCodecPropertyNameCFString: *(CFStringRef *)data = opus ? CFSTR("Opus Decoder") : CFSTR("Vorbis Decoder"); return noErr;
    case kAudioCodecPropertyManufacturerCFString: *(CFStringRef *)data = CFSTR("Finch"); return noErr;
    case kAudioCodecPropertyFormatCFString: *(CFStringRef *)data = opus ? CFSTR("Opus") : CFSTR("Vorbis Decoder"); return noErr;
    case kAudioCodecPropertyFormatInfo: {
        AudioFormatInfo info;
        memcpy(&info, data, sizeof info);
        if (info.mASBD.mFormatID != d->formatID) {
            if (!opus)
                return kAudioCodecUnsupportedFormatError;
            list_inputs(d, list);
            info.mASBD = list[0];
            memcpy(data, &info, sizeof info);
        }
        return noErr;
    }
    case kAudioCodecPropertyCurrentInputFormat: memcpy(data, &d->in, sizeof d->in); return noErr;
    case kAudioCodecPropertyCurrentOutputFormat: memcpy(data, &d->out, sizeof d->out); return noErr;
    case kAudioCodecPropertyCurrentInputSampleRate: memcpy(data, &d->in.mSampleRate, 8); return noErr;
    case kAudioCodecPropertyCurrentOutputSampleRate: memcpy(data, &d->out.mSampleRate, 8); return noErr;
    case kAudioCodecPropertyPrimeInfo: memset(data, 0, p.size); return noErr;
    case kAudioCodecPropertyCurrentInputChannelLayout:
    case kAudioCodecPropertyCurrentOutputChannelLayout: {
        UInt32 channels = property == kAudioCodecPropertyCurrentInputChannelLayout ? d->in.mChannelsPerFrame : d->out.mChannelsPerFrame;
        AudioChannelLayout layout = {.mChannelLayoutTag = layouts[channels - 1]};
        memcpy(data, &layout, sizeof layout);
        return noErr;
    }
    case kAudioCodecPropertyMinimumNumberInputPackets:
    case kAudioCodecPropertyMinimumNumberOutputPackets:
    case kAudioCodecPropertyHasVariablePacketByteSizes: number = 1; break;
    case kAudioCodecPropertyInputBufferSize:
    case kAudioCodecPropertyMaximumPacketByteSize: number = largest_packet(d); break;
    case kAudioCodecPropertyPacketFrameSize: number = packet_frames(d); break;
    case kAudioCodecPropertyUsedInputBufferSize: number = d->holds ? d->packetSize : 0; break;
    case kAudioCodecPropertyIsInitialized: number = d->codec != NULL; break;
    case kAudioCodecPropertyPrimeMethod: number = kAudioCodecPrimeMethod_None; break;
    }
    memcpy(data, &number, 4);
    return noErr;
}

static OSStatus
set(Decoder *d, AudioCodecPropertyID property, UInt32 size, const void *data)
{
    Property p;
    if (d->codec)
        return kAudioCodecStateError;
    if (!find_property(d, property, &p))
        return kAudioCodecUnknownPropertyError;
    if (!data)
        return kAudio_ParamError;
    Boolean opus = d->formatID == kAudioFormatOpus;
    if (property == kAudioCodecPropertyMagicCookie)
        return set_cookie(d, data, size);
    if (!opus && (property == kAudioCodecPropertyCurrentInputChannelLayout || property == kAudioCodecPropertyCurrentOutputChannelLayout))
        return kAudioCodecUnknownPropertyError;
    if (!p.writable || property == kAudioCodecPropertyCurrentOutputSampleRate)
        return kAudioCodecIllegalOperationError;
    if (property == kAudioCodecPropertyCurrentInputChannelLayout ? size < p.size : size != p.size)
        return kAudioCodecBadPropertySizeError;
    switch (property) {
    case kAudioCodecPropertyCurrentInputFormat: {
        AudioStreamBasicDescription in;
        memcpy(&in, data, sizeof in);
        if (!takes(d, &in))
            return kAudioCodecUnsupportedFormatError;
        set_input(d, &in);
        return noErr;
    }
    case kAudioCodecPropertyCurrentOutputFormat: {
        AudioStreamBasicDescription out;
        memcpy(&out, data, sizeof out);
        if (!gives(d, &out))
            return kAudioCodecUnsupportedFormatError;
        d->out = floats(out.mSampleRate, out.mChannelsPerFrame);
        return noErr;
    }
    case kAudioCodecPropertyCurrentInputSampleRate:
        memcpy(&d->in.mSampleRate, data, 8);
        d->out.mSampleRate = d->in.mSampleRate;
        return noErr;
    case kAudioCodecPropertyPrimeInfo: {
        AudioCodecPrimeInfo info;
        memcpy(&info, data, sizeof info);
        d->primed = true;
        d->priming = info.leadingFrames;
        return noErr;
    }
    default: { /* the input's layout: its channels */
        AudioChannelLayout layout;
        memcpy(&layout, data, sizeof layout);
        UInt32 channels = AudioChannelLayoutTag_GetNumberOfChannels(layout.mChannelLayoutTag);
        if (!channels || channels > most_channels(d) || layout.mChannelLayoutTag != layouts[channels - 1])
            return kAudioCodecUnsupportedFormatError;
        d->in.mChannelsPerFrame = channels;
        return noErr;
    }
    }
}

static OSStatus
initialize(Decoder *d, const AudioStreamBasicDescription *in, const AudioStreamBasicDescription *out, const void *cookie, UInt32 size)
{
    if (d->codec)
        return kAudioCodecStateError;
    if (cookie && size) {
        OSStatus status = set_cookie(d, cookie, size);
        if (status)
            return status;
    } else {
        if (in) {
            AudioStreamBasicDescription had = d->out;
            if (!takes(d, in))
                return kAudioCodecUnsupportedFormatError;
            set_input(d, in);
            if (out)
                d->out = had;
        }
        if (out) {
            if (!gives(d, out))
                return kAudioCodecUnsupportedFormatError;
            d->out = floats(out->mSampleRate, out->mChannelsPerFrame);
        }
    }
    if (d->in.mSampleRate != d->out.mSampleRate || d->in.mChannelsPerFrame != d->out.mChannelsPerFrame || !takes(d, &d->in))
        return kAudioCodecUnsupportedFormatError;
    AudioStreamBasicDescription format = d->in;
    if (!format.mSampleRate) /* (Vorbis's: it can still come with the cookie, and changes nothing) */
        format.mSampleRate = 48000;
    FinchCodec *codec = NULL;
    if (FinchCodecCreate(&format, false, &codec))
        return kAudioCodecUnsupportedFormatError;
    if (d->formatID != kAudioFormatOpus && d->cookie && FinchCodecSetCookie(codec, d->cookie, d->cookieSize)) {
        FinchCodecFree(codec);
        return kAudioCodecUnsupportedFormatError;
    }
    /* (the frames to pass over are counted here, not by the converter's codec) */
    FinchCodecReset(codec);
    d->codec = codec;
    d->holds = false;
    d->drop = d->primed || d->cookie ? d->priming : d->formatID == kAudioFormatOpus ? (UInt32)(d->in.mSampleRate / 400) : 0;
    return noErr;
}

static OSStatus
uninitialize(Decoder *d)
{
    if (d->codec)
        FinchCodecFree(d->codec);
    d->codec = NULL;
    d->holds = false;
    return noErr;
}

static OSStatus
reset(Decoder *d)
{
    d->holds = false;
    d->drop = 0;
    return d->codec ? FinchCodecReset(d->codec) : noErr;
}

static OSStatus
append(Decoder *d, const void *data, UInt32 *size, UInt32 *packets, const AudioStreamPacketDescription *one)
{
    if (!d->codec)
        return kAudioCodecStateError;
    if (!data || !size || !packets)
        return kAudioCodecIllegalOperationError;
    UInt32 most = *size;
    if (d->holds || !*packets || !one) {
        *size = *packets = 0;
        return noErr;
    }
    if (one->mDataByteSize > largest_packet(d))
        return kAudioCodecNotEnoughBufferSpaceError;
    if (one->mStartOffset < 0 || one->mStartOffset > most || one->mDataByteSize > most - (UInt32)one->mStartOffset)
        return kAudio_ParamError;
    memcpy(d->packet, (const UInt8 *)data + one->mStartOffset, one->mDataByteSize);
    d->packetSize = one->mDataByteSize;
    d->holds = true;
    *size = one->mDataByteSize;
    *packets = 1;
    return noErr;
}

static OSStatus
produce(Decoder *d, void *data, UInt32 *size, UInt32 *packets, UInt32 *outStatus)
{
    if (!d->codec || (d->formatID != kAudioFormatOpus && !d->cookie))
        return kAudioCodecStateError;
    if (!data || !size || !packets || !outStatus)
        return kAudio_ParamError;
    UInt32 room = *size / d->out.mBytesPerFrame;
    if (d->holds && room < packet_frames(d)) {
        *outStatus = kAudioCodecProduceOutputPacketFailure;
        return kAudioCodecNotEnoughBufferSpaceError;
    }
    *size = *packets = 0;
    if (!d->holds) {
        *outStatus = kAudioCodecProduceOutputPacketNeedsMoreInputData;
        return noErr;
    }
    d->holds = false;
    const void *sound = NULL;
    UInt32 frames = 0;
    /* (Vorbis: a packet that is no sound, which its library passes over) */
    if (!d->packetSize || (d->formatID != kAudioFormatOpus && d->packet[0] & 1) || FinchCodecDecode(d->codec, d->packet, d->packetSize, &sound, &frames) ||
        frames > room) {
        *outStatus = kAudioCodecProduceOutputPacketFailure;
        return kAudio_ParamError;
    }
    UInt32 passed = d->drop < frames ? d->drop : frames;
    d->drop -= passed;
    frames -= passed;
    if (frames)
        memcpy(data, (const UInt8 *)sound + (size_t)passed * d->out.mBytesPerFrame, (size_t)frames * d->out.mBytesPerFrame);
    *size = frames * d->out.mBytesPerFrame;
    *packets = frames;
    *outStatus = frames ? kAudioCodecProduceOutputPacketSuccess : kAudioCodecProduceOutputPacketNeedsMoreInputData;
    return noErr;
}

static OSStatus decoder_info(void *self, AudioCodecPropertyID p, UInt32 *size, Boolean *writable) { DECODER(self); LOCKED(get_info(d, p, size, writable)); }
static OSStatus decoder_get(void *self, AudioCodecPropertyID p, UInt32 *size, void *data) { DECODER(self); LOCKED(get(d, p, size, data)); }
static OSStatus decoder_set(void *self, AudioCodecPropertyID p, UInt32 size, const void *data) { DECODER(self); LOCKED(set(d, p, size, data)); }
static OSStatus
decoder_initialize(void *self, const AudioStreamBasicDescription *in, const AudioStreamBasicDescription *out, const void *cookie, UInt32 size)
{
    DECODER(self);
    LOCKED(initialize(d, in, out, cookie, size));
}
static OSStatus decoder_uninitialize(void *self) { DECODER(self); LOCKED(uninitialize(d)); }
static OSStatus decoder_reset(void *self) { DECODER(self); LOCKED(reset(d)); }
static OSStatus
decoder_append(void *self, const void *data, UInt32 *size, UInt32 *packets, const AudioStreamPacketDescription *descriptions)
{
    DECODER(self);
    LOCKED(append(d, data, size, packets, descriptions));
}
static OSStatus
decoder_produce(void *self, void *data, UInt32 *size, UInt32 *packets, AudioStreamPacketDescription *descriptions, UInt32 *status)
{
    DECODER(self);
    (void)descriptions;
    LOCKED(produce(d, data, size, packets, status));
}

static AudioComponentMethod
lookup(SInt16 selector)
{
    switch (selector) {
    case kAudioCodecGetPropertyInfoSelect: return (AudioComponentMethod)(void *)decoder_info;
    case kAudioCodecGetPropertySelect: return (AudioComponentMethod)(void *)decoder_get;
    case kAudioCodecSetPropertySelect: return (AudioComponentMethod)(void *)decoder_set;
    case kAudioCodecInitializeSelect: return (AudioComponentMethod)(void *)decoder_initialize;
    case kAudioCodecUninitializeSelect: return (AudioComponentMethod)(void *)decoder_uninitialize;
    case kAudioCodecAppendInputDataSelect: return (AudioComponentMethod)(void *)decoder_append;
    case kAudioCodecProduceOutputDataSelect: return (AudioComponentMethod)(void *)decoder_produce;
    case kAudioCodecResetSelect: return (AudioComponentMethod)(void *)decoder_reset;
    default: return NULL; /* (macOS's have none for buffer lists either) */
    }
}

static OSStatus
opened(void *self, AudioComponentInstance instance)
{
    (void)self, (void)instance;
    return noErr;
}

static OSStatus
closed(void *self)
{
    DECODER(self);
    uninitialize(d);
    pthread_mutex_destroy(&d->lock);
    free(d->cookie);
    free(d);
    return noErr;
}

static AudioComponentPlugInInterface *
make_decoder(const AudioComponentDescription *description)
{
    Decoder *d = calloc(1, sizeof *d);
    if (!d)
        return NULL;
    d->interface = (AudioComponentPlugInInterface){opened, closed, lookup, NULL};
    d->formatID = description->componentSubType;
    pthread_mutex_init(&d->lock, NULL);
    Boolean opus = d->formatID == kAudioFormatOpus;
    set_input(d, &(AudioStreamBasicDescription){.mSampleRate = opus ? 8000 : 0, .mFramesPerPacket = opus ? 20 : 0, .mChannelsPerFrame = 1});
    return &d->interface;
}

void
_FinchRegisterCodecComponents(FinchRegisterComponent add)
{
    AudioComponentDescription description = {kAudioDecoderComponentType, kAudioFormatOpus, 'appl', kAudioComponentFlag_SandboxSafe, 0};
    add(&description, CFSTR("Opus Decoder"), 0x10000, make_decoder);
    description.componentSubType = kFinchAudioFormatVorbis;
    add(&description, CFSTR("Vorbis Decoder"), 0x10000, make_decoder);
}

#pragma mark - AudioCodec

/* The codec's own function for a call. */
#define CODEC_CALL(selector, type, ...)                                                     \
    AudioComponentPlugInInterface *interface = _FinchComponentInterface(codec);             \
    if (!interface)                                                                         \
        return kAudio_ParamError;                                                           \
    OSStatus (*method) type = (OSStatus (*) type)(void *)interface->Lookup(selector);       \
    return method ? method(interface, ##__VA_ARGS__) : kAudio_UnimplementedError

OSStatus
AudioCodecGetPropertyInfo(AudioCodec codec, AudioCodecPropertyID property, UInt32 *size, Boolean *writable)
{
    CODEC_CALL(kAudioCodecGetPropertyInfoSelect, (void *, AudioCodecPropertyID, UInt32 *, Boolean *), property, size, writable);
}

OSStatus
AudioCodecGetProperty(AudioCodec codec, AudioCodecPropertyID property, UInt32 *size, void *data)
{
    CODEC_CALL(kAudioCodecGetPropertySelect, (void *, AudioCodecPropertyID, UInt32 *, void *), property, size, data);
}

OSStatus
AudioCodecSetProperty(AudioCodec codec, AudioCodecPropertyID property, UInt32 size, const void *data)
{
    CODEC_CALL(kAudioCodecSetPropertySelect, (void *, AudioCodecPropertyID, UInt32, const void *), property, size, data);
}

OSStatus
AudioCodecInitialize(AudioCodec codec, const AudioStreamBasicDescription *in, const AudioStreamBasicDescription *out, const void *cookie, UInt32 size)
{
    CODEC_CALL(kAudioCodecInitializeSelect, (void *, const AudioStreamBasicDescription *, const AudioStreamBasicDescription *, const void *, UInt32), in, out, cookie, size);
}

OSStatus
AudioCodecUninitialize(AudioCodec codec)
{
    CODEC_CALL(kAudioCodecUninitializeSelect, (void *));
}

OSStatus
AudioCodecAppendInputData(AudioCodec codec, const void *data, UInt32 *size, UInt32 *packets, const AudioStreamPacketDescription *descriptions)
{
    CODEC_CALL(kAudioCodecAppendInputDataSelect, (void *, const void *, UInt32 *, UInt32 *, const AudioStreamPacketDescription *), data, size, packets, descriptions);
}

OSStatus
AudioCodecProduceOutputPackets(AudioCodec codec, void *data, UInt32 *size, UInt32 *packets, AudioStreamPacketDescription *descriptions, UInt32 *status)
{
    CODEC_CALL(kAudioCodecProduceOutputDataSelect, (void *, void *, UInt32 *, UInt32 *, AudioStreamPacketDescription *, UInt32 *), data, size, packets, descriptions, status);
}

OSStatus
AudioCodecAppendInputBufferList(AudioCodec codec, const AudioBufferList *list, UInt32 *packets, const AudioStreamPacketDescription *descriptions, UInt32 *consumed)
{
    CODEC_CALL(kAudioCodecAppendInputBufferListSelect, (void *, const AudioBufferList *, UInt32 *, const AudioStreamPacketDescription *, UInt32 *), list, packets, descriptions, consumed);
}

OSStatus
AudioCodecProduceOutputBufferList(AudioCodec codec, AudioBufferList *list, UInt32 *packets, AudioStreamPacketDescription *descriptions, UInt32 *status)
{
    CODEC_CALL(kAudioCodecProduceOutputBufferListSelect, (void *, AudioBufferList *, UInt32 *, AudioStreamPacketDescription *, UInt32 *), list, packets, descriptions, status);
}

OSStatus
AudioCodecReset(AudioCodec codec)
{
    CODEC_CALL(kAudioCodecResetSelect, (void *));
}
