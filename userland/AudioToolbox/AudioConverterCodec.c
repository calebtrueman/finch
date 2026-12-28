/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Compressed audio in an AudioConverter: a codec (AudioCodecs.cpp) joined to an ordinary
 * PCM converter, which changes sample format, rate and channels between the codec's PCM and
 * the caller's. As Apple's (macOS 26.4, audiocodec-test.c):
 *   - One side is PCM; compressed to compressed is refused.
 *   - An encoder asks for a packet's frames at a time; no frames and no error ends the
 *     stream, and the last packets follow. An error from the callback leaves what was given
 *     in place, and is returned with what was made.
 *   - A decoder asks for one packet at a time (more may be given: they are used before it
 *     asks again), and gives every frame a packet holds: the
 *     priming frames are the caller's to drop, unless kAudioConverterPrimeInfo is set. No
 *     packets and no error ends its stream too, until it's reset.
 */
#include "AudioConverterCodec.h"
#include <stdlib.h>
#include <string.h>

struct CodedConverter {
    AudioConverterRef owner, inner; /* the PCM side's converter */
    FinchCodec *codec;
    bool encoding;
    AudioStreamBasicDescription coded, plain; /* the caller's two formats */
    AudioStreamBasicDescription pcm;          /* the codec's */
    /* encoding */
    void *block;
    bool ended;
    /* decoding */
    const UInt8 *ready;
    UInt32 readyFrames;
    /* packets given beyond the one asked for: where the next is, or, of a format whose packets vary, the bytes all are in */
    const UInt8 *spare;
    UInt32 sparePackets, spareBytes;
    const AudioStreamPacketDescription *spareDescribed;
    AudioConverterComplexInputDataProc callback;
    void *user;
    AudioConverterPrimeInfo trim;
    SInt64 toDrop, toKeep; /* (toKeep: -1, all) */
    UInt32 rateControl;
    AudioChannelLayoutTag layoutTag;
};

static bool
is_pcm(const AudioStreamBasicDescription *a)
{
    return a->mFormatID == kAudioFormatLinearPCM || a->mFormatID == kAudioFormatULaw || a->mFormatID == kAudioFormatALaw;
}

bool
CodedConverterWanted(const AudioStreamBasicDescription *input, const AudioStreamBasicDescription *output)
{
    return is_pcm(input) != is_pcm(output);
}

OSStatus
CodedConverterNew(AudioConverterRef owner, const AudioStreamBasicDescription *input, const AudioStreamBasicDescription *output,
                  CodedConverter **result)
{
    if (!(is_pcm(input) ? input : output)->mChannelsPerFrame)
        return kAudio_ParamError;
    CodedConverter *c = calloc(1, sizeof *c);
    if (!c)
        return kAudio_MemFullError;
    c->owner = owner;
    c->toKeep = -1;
    c->encoding = is_pcm(input);
    c->coded = c->encoding ? *output : *input;
    c->plain = c->encoding ? *input : *output;
    c->rateControl = kAudioCodecBitRateControlMode_LongTermAverage;
    if (!c->coded.mSampleRate)
        c->coded.mSampleRate = c->plain.mSampleRate;
    if (!c->coded.mChannelsPerFrame)
        c->coded.mChannelsPerFrame = c->plain.mChannelsPerFrame;
    if (c->coded.mFormatID == kAudioFormatOpus)
        c->rateControl = kAudioCodecBitRateControlMode_Variable;
    OSStatus status = kAudioConverterErr_FormatNotSupported;
    if (FinchCodecComplete(&c->coded, c->encoding))
        status = FinchCodecCreate(&c->coded, c->encoding, &c->codec);
    if (!status) {
        FinchCodecGetPCM(c->codec, &c->pcm);
        status = AudioConverterNew(c->encoding ? &c->plain : &c->pcm, c->encoding ? &c->pcm : &c->plain, &c->inner);
    }
    if (!status && c->encoding && !(c->block = malloc((size_t)c->coded.mFramesPerPacket * c->pcm.mBytesPerFrame)))
        status = kAudio_MemFullError;
    if (status) {
        CodedConverterFree(c);
        return status;
    }
    *result = c;
    return noErr;
}

void
CodedConverterFree(CodedConverter *c)
{
    if (!c)
        return;
    if (c->inner)
        AudioConverterDispose(c->inner);
    if (c->codec)
        FinchCodecFree(c->codec);
    free(c->block);
    free(c);
}

void
CodedConverterSetRange(CodedConverter *c, SInt64 skip, SInt64 keep)
{
    c->toDrop = skip;
    c->toKeep = keep;
}

OSStatus
CodedConverterReset(CodedConverter *c)
{
    c->ended = false;
    c->readyFrames = c->sparePackets = 0;
    c->toDrop = c->trim.leadingFrames;
    c->toKeep = -1;
    AudioConverterReset(c->inner);
    return FinchCodecReset(c->codec);
}

#pragma mark - Encoding

/* The caller's PCM, asked for on behalf of the converter it made. */
static OSStatus
pass_input(AudioConverterRef inner, UInt32 *packets, AudioBufferList *data, AudioStreamPacketDescription **descriptions, void *user)
{
    CodedConverter *c = user;
    return c->callback(c->owner, packets, data, descriptions, c->user);
}

static OSStatus
encode(CodedConverter *c, UInt32 *packets, AudioBufferList *output, AudioStreamPacketDescription *descriptions)
{
    UInt32 wanted = *packets, room = output->mBuffers[0].mDataByteSize, used = 0, made = 0;
    UInt8 *to = output->mBuffers[0].mData;
    OSStatus status = noErr;
    if (output->mNumberBuffers != 1 || (wanted && !to))
        return kAudio_ParamError;
    while (made < wanted) {
        const void *bytes;
        UInt32 size, frames;
        if (FinchCodecNextPacket(c->codec, &bytes, &size, &frames)) {
            if (size > room - used) {
                if (!made)
                    status = kAudioConverterErr_InvalidOutputSize;
                break;
            }
            memcpy(to + used, bytes, size);
            if (descriptions)
                descriptions[made] = (AudioStreamPacketDescription){used, frames, size};
            used += size;
            made++;
            FinchCodecDropPacket(c->codec);
            continue;
        }
        if (c->ended || status)
            break;
        UInt32 want = c->coded.mFramesPerPacket, got = want;
        AudioBufferList list = {1, {{c->pcm.mChannelsPerFrame, want * c->pcm.mBytesPerFrame, c->block}}};
        status = AudioConverterFillComplexBuffer(c->inner, pass_input, c, &got, &list, NULL);
        OSStatus failed = got ? FinchCodecEncode(c->codec, c->block, got) : noErr;
        if (!failed && !status && got < want) {
            c->ended = true;
            failed = FinchCodecFinish(c->codec);
        }
        if (failed) {
            status = failed;
            break;
        }
    }
    /* (formats whose packets vary have the next description cleared at the end) */
    if (descriptions && c->ended && made < wanted && !c->coded.mBytesPerPacket && c->coded.mFormatID != kAudioFormatMPEG4AAC &&
        c->coded.mFormatID != kAudioFormatOpus)
        descriptions[made] = (AudioStreamPacketDescription){0, 0, 0};
    *packets = made;
    output->mBuffers[0].mDataByteSize = used;
    return status;
}

#pragma mark - Decoding

/* Leaves out the frames that aren't wanted. */
static void
trim_ready(CodedConverter *c)
{
    UInt32 drop = c->toDrop < c->readyFrames ? (UInt32)c->toDrop : c->readyFrames;
    c->toDrop -= drop;
    c->ready += (size_t)drop * c->pcm.mBytesPerFrame;
    c->readyFrames -= drop;
    if (c->toKeep >= 0) {
        if (c->readyFrames > c->toKeep)
            c->readyFrames = (UInt32)c->toKeep;
        c->toKeep -= c->readyFrames;
    }
}

/* Decoded PCM for the caller's converter, a packet at a time. */
static OSStatus
supply_decoded(AudioConverterRef inner, UInt32 *packets, AudioBufferList *data, AudioStreamPacketDescription **descriptions, void *user)
{
    CodedConverter *c = user;
    while (!c->readyFrames) {
        if (c->ended || !c->toKeep) {
            *packets = 0;
            return noErr;
        }
        AudioBufferList list = {1, {{c->coded.mChannelsPerFrame, 0, NULL}}};
        AudioStreamPacketDescription *described = NULL;
        UInt32 count = 1, alike = c->coded.mBytesPerPacket;
        OSStatus status = noErr;
        const void *pcm;
        if (c->sparePackets) {
            list.mBuffers[0].mData = (void *)c->spare, list.mBuffers[0].mDataByteSize = alike ? alike * c->sparePackets : c->spareBytes;
            described = (AudioStreamPacketDescription *)c->spareDescribed, count = c->sparePackets;
        } else
            status = c->callback(c->owner, &count, &list, &described, c->user);
        if (status || !count) {
            c->ended = !status;
            if (c->ended && !FinchCodecDecode(c->codec, NULL, 0, &pcm, &c->readyFrames) && c->readyFrames) {
                c->ready = pcm;
                trim_ready(c);
                continue;
            }
            *packets = 0;
            return status;
        }
        const UInt8 *bytes = list.mBuffers[0].mData;
        UInt32 size = list.mBuffers[0].mDataByteSize;
        if (alike) {
            if (!bytes || size / alike < count)
                return kAudioConverterErr_InvalidInputSize;
            c->sparePackets = count - 1;
            c->spare = bytes + alike;
            size = alike, count = 1;
        } else if (described) {
            c->sparePackets = count - 1;
            c->spare = bytes, c->spareBytes = size, c->spareDescribed = described + 1;
            count = 1;
            if (described->mStartOffset < 0 || described->mStartOffset + described->mDataByteSize > size)
                return kAudioConverterErr_InvalidInputSize;
            bytes += described->mStartOffset;
            size = described->mDataByteSize;
        }
        if (count != 1 || !bytes || !size)
            return kAudioConverterErr_InvalidInputSize;
        status = FinchCodecDecode(c->codec, bytes, size, &pcm, &c->readyFrames);
        if (status) {
            c->readyFrames = 0;
            *packets = 0;
            return status;
        }
        c->ready = pcm;
        trim_ready(c);
    }
    UInt32 frames = *packets < c->readyFrames ? *packets : c->readyFrames;
    data->mBuffers[0] = (AudioBuffer){c->pcm.mChannelsPerFrame, frames * c->pcm.mBytesPerFrame, (void *)c->ready};
    c->ready += (size_t)frames * c->pcm.mBytesPerFrame;
    c->readyFrames -= frames;
    *packets = frames;
    return noErr;
}

OSStatus
CodedConverterFill(CodedConverter *c, AudioConverterComplexInputDataProc callback, void *user, UInt32 *packets,
                   AudioBufferList *output, AudioStreamPacketDescription *descriptions)
{
    c->callback = callback;
    c->user = user;
    OSStatus status = c->encoding ? encode(c, packets, output, descriptions)
                                  : AudioConverterFillComplexBuffer(c->inner, supply_decoded, c, packets, output, descriptions);
    c->callback = NULL;
    return status;
}

#pragma mark - Properties

/* The layouts Apple's converter says an encoder takes. */
static UInt32
layout_tags(CodedConverter *c, const AudioChannelLayoutTag **tags)
{
    static const AudioChannelLayoutTag aac[] = {kAudioChannelLayoutTag_Mono, kAudioChannelLayoutTag_Stereo};
    static const AudioChannelLayoutTag lossless[] = {kAudioChannelLayoutTag_Mono, kAudioChannelLayoutTag_Stereo, kAudioChannelLayoutTag_AAC_3_0,
        kAudioChannelLayoutTag_AAC_4_0, kAudioChannelLayoutTag_AAC_5_0, kAudioChannelLayoutTag_AAC_5_1, kAudioChannelLayoutTag_AAC_6_1,
        kAudioChannelLayoutTag_AAC_7_1_B};
    bool all = c->coded.mFormatID == kAudioFormatAppleLossless;
    *tags = all ? lossless : aac;
    return all ? 8 : 2;
}

static AudioChannelLayoutTag
usual_layout(CodedConverter *c)
{
    static const AudioChannelLayoutTag tags[9] = {0, kAudioChannelLayoutTag_Mono, kAudioChannelLayoutTag_Stereo, kAudioChannelLayoutTag_AAC_3_0,
        kAudioChannelLayoutTag_AAC_4_0, kAudioChannelLayoutTag_AAC_5_0, kAudioChannelLayoutTag_AAC_5_1, kAudioChannelLayoutTag_AAC_6_1,
        kAudioChannelLayoutTag_AAC_7_1};
    static const AudioChannelLayoutTag vorbis[9] = {0, kAudioChannelLayoutTag_Mono, kAudioChannelLayoutTag_Stereo, kAudioChannelLayoutTag_Ogg_3_0,
        kAudioChannelLayoutTag_Ogg_4_0, kAudioChannelLayoutTag_Ogg_5_0, kAudioChannelLayoutTag_Ogg_5_1, kAudioChannelLayoutTag_Ogg_6_1,
        kAudioChannelLayoutTag_Ogg_7_1};
    if (c->layoutTag)
        return c->layoutTag;
    if (c->coded.mFormatID == kFinchAudioFormatVorbis && c->coded.mChannelsPerFrame <= 8)
        return vorbis[c->coded.mChannelsPerFrame];
    return c->coded.mChannelsPerFrame <= 8 ? tags[c->coded.mChannelsPerFrame] : 0;
}

static OSStatus
rate_list(CodedConverter *c, AudioConverterPropertyID property, AudioValueRange list[64], UInt32 *size)
{
    UInt32 n = property == kAudioConverterApplicableEncodeBitRates || property == kAudioConverterAvailableEncodeBitRates
                   ? FinchCodecListBitRates(c->codec, list, 64) : FinchCodecListSampleRates(c->codec, list, 64);
    *size = n * (UInt32)sizeof *list;
    return n ? noErr : (OSStatus)kAudioCodecUnknownPropertyError;
}

OSStatus
CodedConverterGetPropertyInfo(CodedConverter *c, AudioConverterPropertyID property, UInt32 *size, Boolean *writable)
{
    UInt32 n = sizeof(UInt32), low, high;
    Boolean write = false;
    bool rated = c->encoding && FinchCodecBitRateRange(c->codec, &low, &high);
    bool lossless = c->coded.mFormatID == kAudioFormatAppleLossless || c->coded.mFormatID == kAudioFormatFLAC;
    bool ima = c->coded.mFormatID == kAudioFormatAppleIMA4;
    switch (property) {
    case kAudioConverterPropertyMinimumInputBufferSize:
    case kAudioConverterPropertyMaximumInputPacketSize:
    case kAudioConverterPropertyMaximumOutputPacketSize: break;
    case kAudioConverterPropertyMinimumOutputBufferSize:
        if (c->encoding || !(lossless || c->coded.mFormatID == kAudioFormatMPEGLayer3))
            return kAudioConverterErr_PropertyNotSupported;
        break;
    case kAudioConverterPrimeInfo: n = sizeof(AudioConverterPrimeInfo), write = !c->encoding; break;
    case kAudioConverterCompressionMagicCookie: {
        UInt8 cookie[256];
        if (c->encoding && ima) { /* (there, and empty) */
            n = 0, write = true;
            break;
        }
        if (!c->encoding || !(n = FinchCodecCopyCookie(c->codec, cookie)))
            return kAudioConverterErr_PropertyNotSupported;
        write = true;
        break;
    }
    case kAudioConverterEncodeBitRate:
        if (!rated)
            return kAudioCodecUnknownPropertyError;
        write = true;
        break;
    case kAudioConverterApplicableEncodeBitRates:
    case kAudioConverterAvailableEncodeBitRates:
    case kAudioConverterApplicableEncodeSampleRates:
    case kAudioConverterAvailableEncodeSampleRates: {
        AudioValueRange list[64];
        if (!c->encoding)
            return kAudioConverterErr_PropertyNotSupported;
        if (ima && property == kAudioConverterApplicableEncodeSampleRates)
            return kAudioCodecUnknownPropertyError;
        OSStatus status = rate_list(c, property, list, &n);
        if (status)
            return status;
        break;
    }
    case kAudioConverterCodecQuality:
        if (!c->encoding || ima)
            return kAudioCodecUnknownPropertyError;
        write = true;
        break;
    case kAudioCodecPropertyBitRateControlMode:
        if (!rated)
            return kAudioConverterErr_PropertyNotSupported;
        write = true;
        break;
    case kAudioConverterCurrentInputStreamDescription:
    case kAudioConverterCurrentOutputStreamDescription: n = sizeof(AudioStreamBasicDescription); break;
    case kAudioConverterInputChannelLayout:
    case kAudioConverterOutputChannelLayout: n = sizeof(AudioChannelLayout), write = true; break;
    case kAudioConverterPropertyFormatList:
        if (!c->encoding)
            return kAudioConverterErr_PropertyNotSupported;
        n = sizeof(AudioFormatListItem);
        break;
    case kAudioConverterAvailableEncodeChannelLayoutTags: {
        const AudioChannelLayoutTag *tags;
        if (!c->encoding)
            return kAudioConverterErr_PropertyNotSupported;
        n = layout_tags(c, &tags) * (UInt32)sizeof *tags;
        break;
    }
    case kAudioConverterPrimeMethod: return kAudioConverterErr_PropertyNotSupported;
    default: return AudioConverterGetPropertyInfo(c->inner, property, size, writable);
    }
    if (size)
        *size = n;
    if (writable)
        *writable = write;
    return noErr;
}

OSStatus
CodedConverterGetProperty(CodedConverter *c, AudioConverterPropertyID property, UInt32 *size, void *data)
{
    UInt32 need = 0;
    bool buffers = property == kAudioConverterPropertyCalculateInputBufferSize || property == kAudioConverterPropertyCalculateOutputBufferSize;
    if (buffers && c->coded.mFormatID == kAudioFormatAppleIMA4)
        return kAudioConverterErr_PropertyNotSupported;
    if (buffers) {
        /* bytes on one side for bytes on the other, whole packets at a time */
        if (*size < sizeof(UInt32))
            return kAudioConverterErr_BadPropertySizeError;
        UInt32 given;
        memcpy(&given, data, sizeof given);
        bool fromPlain = c->encoding == (property == kAudioConverterPropertyCalculateOutputBufferSize);
        UInt64 most = FinchCodecMaximumPacket(c->codec), result;
        double ratio = c->coded.mSampleRate / c->plain.mSampleRate, packet = c->coded.mFramesPerPacket / ratio * c->plain.mBytesPerFrame;
        if (fromPlain)
            result = (UInt64)((given + packet - 1) / packet) * most;
        else
            result = given / most * (UInt64)packet;
        if (result > UINT32_MAX)
            return kAudio_ParamError;
        UInt32 answer = (UInt32)result;
        memcpy(data, &answer, sizeof answer);
        *size = sizeof answer;
        return noErr;
    }
    OSStatus status = CodedConverterGetPropertyInfo(c, property, &need, NULL);
    if (status)
        return status;
    UInt32 value = 0;
    UInt8 bytes[1024];
    const void *from = &value;
    switch (property) {
    case kAudioConverterPropertyMinimumInputBufferSize:
        if (c->encoding && (c->coded.mFormatID == kAudioFormatAppleLossless || c->coded.mFormatID == kAudioFormatFLAC))
            value = c->plain.mBytesPerFrame;
        break;
    case kAudioConverterPropertyMinimumOutputBufferSize: value = c->plain.mBytesPerFrame; break;
    case kAudioConverterPropertyMaximumInputPacketSize:
        value = c->encoding ? c->plain.mBytesPerFrame : FinchCodecMaximumPacket(c->codec);
        break;
    case kAudioConverterPropertyMaximumOutputPacketSize:
        value = c->encoding ? FinchCodecMaximumPacket(c->codec) : c->plain.mBytesPerFrame;
        break;
    case kAudioConverterPrimeInfo: {
        AudioConverterPrimeInfo prime = c->trim;
        if (c->encoding)
            FinchCodecGetPrime(c->codec, &prime);
        memcpy(bytes, &prime, sizeof prime);
        from = bytes;
        break;
    }
    case kAudioConverterCompressionMagicCookie:
        FinchCodecCopyCookie(c->codec, bytes);
        from = bytes;
        break;
    case kAudioConverterEncodeBitRate: value = (UInt32)FinchCodecBitRate(c->codec); break;
    case kAudioConverterCodecQuality: value = FinchCodecQuality(c->codec); break;
    case kAudioCodecPropertyBitRateControlMode: value = c->rateControl; break;
    case kAudioConverterApplicableEncodeBitRates:
    case kAudioConverterAvailableEncodeBitRates:
    case kAudioConverterApplicableEncodeSampleRates:
    case kAudioConverterAvailableEncodeSampleRates:
        rate_list(c, property, (AudioValueRange *)bytes, &need);
        from = bytes;
        break;
    case kAudioConverterCurrentInputStreamDescription: from = c->encoding ? &c->plain : &c->coded; break;
    case kAudioConverterCurrentOutputStreamDescription: from = c->encoding ? &c->coded : &c->plain; break;
    case kAudioConverterInputChannelLayout:
    case kAudioConverterOutputChannelLayout:
        memset(bytes, 0, need);
        ((AudioChannelLayout *)bytes)->mChannelLayoutTag = usual_layout(c);
        from = bytes;
        break;
    case kAudioConverterPropertyFormatList:
        memset(bytes, 0, need);
        ((AudioFormatListItem *)bytes)->mASBD = c->coded;
        ((AudioFormatListItem *)bytes)->mChannelLayoutTag = kAudioChannelLayoutTag_Unknown | c->coded.mChannelsPerFrame;
        from = bytes;
        break;
    case kAudioConverterAvailableEncodeChannelLayoutTags: {
        const AudioChannelLayoutTag *tags;
        layout_tags(c, &tags);
        if (c->coded.mFormatID == kAudioFormatAppleIMA4)
            tags += c->coded.mChannelsPerFrame - 1, need = sizeof *tags; /* (only the one for its channels) */
        from = tags;
        break;
    }
    default: return AudioConverterGetProperty(c->inner, property, size, data);
    }
    if (*size < need)
        return kAudioConverterErr_BadPropertySizeError;
    memcpy(data, from, need);
    *size = need;
    return noErr;
}

OSStatus
CodedConverterSetProperty(CodedConverter *c, AudioConverterPropertyID property, UInt32 size, const void *data)
{
    UInt32 value = 0;
    switch (property) {
    case kAudioConverterDecompressionMagicCookie:
        return c->encoding ? (OSStatus)kAudioConverterErr_PropertyNotSupported : FinchCodecSetCookie(c->codec, data, size);
    case kAudioConverterPrimeInfo:
        if (c->encoding)
            return kAudioConverterErr_PropertyNotSupported;
        if (size != sizeof c->trim)
            return kAudioConverterErr_BadPropertySizeError;
        memcpy(&c->trim, data, size);
        c->toDrop = c->trim.leadingFrames;
        return noErr;
    case kAudioConverterEncodeBitRate:
    case kAudioConverterCodecQuality:
    case kAudioCodecPropertyBitRateControlMode: {
        UInt32 need;
        OSStatus status = CodedConverterGetPropertyInfo(c, property, &need, NULL);
        if (status)
            return status;
        if (size != sizeof value)
            return kAudioConverterErr_BadPropertySizeError;
        memcpy(&value, data, sizeof value);
        if (property == kAudioConverterEncodeBitRate)
            return FinchCodecSetBitRate(c->codec, (SInt32)value);
        if (property == kAudioConverterCodecQuality)
            return FinchCodecSetQuality(c->codec, value);
        /* AAC here is always near its rate, so it can't promise quality instead */
        if (value > kAudioCodecBitRateControlMode_Variable ||
            (value == kAudioCodecBitRateControlMode_Variable && c->coded.mFormatID == kAudioFormatMPEG4AAC))
            return kAudio_ParamError;
        c->rateControl = value;
        return noErr;
    }
    case kAudioConverterInputChannelLayout:
    case kAudioConverterOutputChannelLayout: {
        const AudioChannelLayout *layout = data;
        if (size < offsetof(AudioChannelLayout, mChannelDescriptions))
            return kAudioConverterErr_BadPropertySizeError;
        if (layout->mChannelLayoutTag != kAudioChannelLayoutTag_UseChannelDescriptions &&
            layout->mChannelLayoutTag != kAudioChannelLayoutTag_UseChannelBitmap &&
            AudioChannelLayoutTag_GetNumberOfChannels(layout->mChannelLayoutTag) == c->coded.mChannelsPerFrame)
            c->layoutTag = layout->mChannelLayoutTag;
        return noErr;
    }
    default: return AudioConverterSetProperty(c->inner, property, size, data);
    }
}
