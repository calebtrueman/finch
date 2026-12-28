/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What MPEG-4 AAC's descriptions say: an AudioSpecificConfig (ISO/IEC 14496-3), the magic cookie
 * around one, and the formats such a stream can be decoded as. CoreMedia builds this file too.
 */
#include "AACBits.h"
#include "AACConfig.h"
#include <string.h>

static const double rates[13] = {96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350};

int
AACRateIndex(double rate)
{
    for (int i = 0; i < 13; i++)
        if (rates[i] == rate)
            return i;
    return -1;
}

bool
AACMakeConfig(double rate, unsigned channels, uint8_t out[2])
{
    int index = AACRateIndex(rate);
    if (index < 0 || !channels || channels > 8 || channels == 7)
        return false;
    unsigned config = channels == 8 ? 7 : channels;
    out[0] = (uint8_t)(2 << 3 | index >> 1);
    out[1] = (uint8_t)((index & 1) << 7 | config << 3);
    return true;
}

/* A program config element; its channel count. */
unsigned
AACReadProgramConfig(Bits *b)
{
    get(b, 4 + 2 + 4);
    unsigned front = get(b, 4), side = get(b, 4), back = get(b, 4), lfe = get(b, 2), data = get(b, 3), coupling = get(b, 4);
    if (get(b, 1))
        get(b, 4);
    if (get(b, 1))
        get(b, 4);
    if (get(b, 1))
        get(b, 3);
    unsigned channels = lfe;
    for (unsigned i = 0; i < front + side + back; i++) {
        channels += get(b, 1) ? 2 : 1;
        get(b, 4);
    }
    get(b, lfe * 4 > 32 ? 32 : lfe * 4);
    for (unsigned i = 0; i < data; i++)
        get(b, 4);
    for (unsigned i = 0; i < coupling; i++)
        get(b, 5);
    b->at = (b->at + 7) & ~(size_t)7;
    if (b->at > b->bits)
        b->over = true;
    unsigned comment = get(b, 8);
    for (unsigned i = 0; i < comment; i++)
        get(b, 8);
    return channels;
}

static double
read_rate(Bits *b)
{
    unsigned index = get(b, 4);
    return index == 15 ? get(b, 24) : index < 13 ? rates[index] : 0;
}

bool
AACParseConfig(const uint8_t *bytes, size_t size, AACConfig *config)
{
    Bits b = {bytes, size * 8, 0, false};
    memset(config, 0, sizeof *config);
    config->objectType = get(&b, 5);
    if (config->objectType == 31)
        config->objectType = 32 + get(&b, 6);
    config->rateIndex = get(&b, 4);
    if (config->rateIndex == 15) {
        config->sampleRate = get(&b, 24);
        int index = AACRateIndex(config->sampleRate);
        config->rateIndex = index < 0 ? 15 : (unsigned)index;
    } else if (config->rateIndex < 13) {
        config->sampleRate = rates[config->rateIndex];
    }
    config->channelConfig = get(&b, 4);
    if (config->objectType == 5 || config->objectType == 29) { /* High Efficiency, said first */
        config->replicates = true;
        config->parametric = config->objectType == 29;
        config->fullRate = read_rate(&b);
        config->objectType = get(&b, 5);
    }
    config->channels = config->channelConfig == 7 ? 8 : config->channelConfig;
    bool shortFrames = get(&b, 1);
    if (get(&b, 1))
        get(&b, 14);
    get(&b, 1);
    if (config->objectType == 2 && !config->channelConfig)
        config->channels = AACReadProgramConfig(&b);
    if (shortFrames)
        config->objectType = 0;
    if (b.over || !(config->sampleRate > 0))
        return false;
    /* High Efficiency said after the core's description, for decoders that don't know it */
    if (!config->replicates && b.bits - b.at >= 16 && get(&b, 11) == 0x2b7 && get(&b, 5) == 5 && get(&b, 1)) {
        config->replicates = true;
        config->fullRate = read_rate(&b);
        if (b.bits - b.at >= 12 && get(&b, 11) == 0x548)
            config->parametric = get(&b, 1);
    }
    return true;
}

const UInt8 *
FinchAACFindConfig(const void *cookie, UInt32 size, UInt32 *configSize)
{
    const UInt8 *p = (const UInt8 *)cookie, *end = p + size;
    if (size >= 12 && !memcmp(p + 4, "esds", 4))
        p += 12;
    if (p == end || *p != 3) {
        *configSize = (UInt32)(end - p);
        return p; /* the bare configuration */
    }
    while (end - p >= 2) {
        UInt8 tag = *p++;
        UInt32 length = 0;
        for (int i = 0; i < 4 && p < end; i++) {
            UInt8 b = *p++;
            length = length << 7 | (b & 0x7f);
            if (!(b & 0x80))
                break;
        }
        if (length > (UInt32)(end - p))
            return NULL;
        if (tag == 5) {
            *configSize = length;
            return p;
        }
        if (tag == 3) {
            if (end - p < 3)
                return NULL;
            UInt8 flags = p[2];
            p += 3;
            if (flags & 0x80)
                p += 2;
            if (flags & 0x40 && p < end)
                p += 1 + *p;
            if (flags & 0x20)
                p += 2;
            if (p > end)
                return NULL;
        } else if (tag == 4) {
            if (length < 13)
                return NULL;
            p += 13;
        } else {
            p += length;
        }
    }
    return NULL;
}

static AudioFormatListItem
list_item(UInt32 format, double rate, UInt32 channels)
{
    return (AudioFormatListItem){
        {rate, format, 0, 0, format == kAudioFormatMPEG4AAC ? 1024 : 2048, 0, channels, 0, 0},
        channels == 1 ? kAudioChannelLayoutTag_Mono : channels == 2 ? kAudioChannelLayoutTag_Stereo : (kAudioChannelLayoutTag_Unknown | channels)
    };
}

UInt32
FinchAACListFormats(const void *cookie, UInt32 size, AudioFormatListItem list[3])
{
    UInt32 n = 0, count = 0;
    const UInt8 *bytes = FinchAACFindConfig(cookie, size, &n);
    AACConfig config;
    if (!bytes || !AACParseConfig(bytes, n, &config) || config.objectType != 2 || !config.channels)
        return 0;
    if (config.replicates && config.parametric && config.channels == 1)
        list[count++] = list_item(kAudioFormatMPEG4AAC_HE_V2, config.fullRate, 2);
    if (config.replicates)
        list[count++] = list_item(kAudioFormatMPEG4AAC_HE, config.fullRate, config.channels);
    list[count++] = list_item(kAudioFormatMPEG4AAC, config.sampleRate, config.channels);
    return count;
}
