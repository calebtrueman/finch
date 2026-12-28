/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What AVAssetWriter writes of sound files that aren't movies: WAVE, AIFF (as AIFC, as macOS
 * does), AIFC and CAF, through AudioToolbox. As on macOS such a file has one track, whose sound
 * is joined end to end: neither the session, gaps between buffers nor metadata go into it.
 */
#import "AVFInternal.h"

static AudioFileTypeID
type_of(AVFileType type)
{
    if ([type isEqualToString:AVFileTypeWAVE])
        return kAudioFileWAVEType;
    if ([type isEqualToString:AVFileTypeAIFF] || [type isEqualToString:AVFileTypeAIFC])
        return kAudioFileAIFCType;
    return [type isEqualToString:AVFileTypeCoreAudioFormat] ? kAudioFileCAFType : 0;
}

BOOL
AVFIsSoundOutputType(AVFileType type)
{
    return type_of(type) != 0;
}

/* Whether a format goes into a type of file as it is. */
BOOL
AVFSoundOutputTakesFormat(AVFileType type, const AudioStreamBasicDescription *a)
{
    AudioFileTypeID kind = type_of(type);
    BOOL big = a->mFormatFlags & kAudioFormatFlagIsBigEndian, whole = a->mFormatFlags & kAudioFormatFlagIsSignedInteger;
    switch (a->mFormatID) {
    case kAudioFormatLinearPCM:
        if (!(a->mFormatFlags & kAudioFormatFlagIsPacked) || a->mFormatFlags & kAudioFormatFlagIsNonInterleaved)
            return NO;
        if (a->mBitsPerChannel == 8)
            return kind == kAudioFileWAVEType ? !whole : whole && big;
        return kind == kAudioFileCAFType || big == (kind == kAudioFileAIFCType);
    case kAudioFormatULaw:
    case kAudioFormatALaw: return kind != kAudioFileCAFType;
    case kAudioFormatAppleIMA4: return kind != kAudioFileWAVEType;
    case kAudioFormatMPEG4AAC:
    case kAudioFormatMPEG4AAC_HE:
    case kAudioFormatAppleLossless:
    case kAudioFormatOpus:
    case kAudioFormatMPEGLayer3: return kind == kAudioFileCAFType;
    default: return NO;
    }
}

/* Whether settings do: the floating point that WAVE and AIFF can hold isn't offered. */
BOOL
AVFSoundOutputTakesSettings(AVFileType type, NSDictionary *settings)
{
    AudioFileTypeID kind = type_of(type);
    BOOL big = [settings[AVLinearPCMIsBigEndianKey] boolValue], isFloat = [settings[AVLinearPCMIsFloatKey] boolValue];
    int bits = [settings[AVLinearPCMBitDepthKey] intValue];
    switch ([settings[AVFormatIDKey] unsignedIntValue]) {
    case kAudioFormatLinearPCM:
        if ([settings[AVLinearPCMIsNonInterleaved] boolValue])
            return NO;
        if (isFloat ? bits != 32 : bits != 8 && bits != 16 && bits != 24 && bits != 32)
            return NO;
        if (kind == kAudioFileCAFType)
            return YES;
        return big == (kind == kAudioFileAIFCType) && (!isFloat || [type isEqualToString:AVFileTypeAIFC]);
    case kAudioFormatULaw:
    case kAudioFormatALaw: return ![type isEqualToString:AVFileTypeAIFF];
    case kAudioFormatAppleIMA4: return kind == kAudioFileCAFType || [type isEqualToString:AVFileTypeAIFC];
    case kAudioFormatMPEG4AAC:
    case kAudioFormatAppleLossless:
    case kAudioFormatFLAC:
    case kAudioFormatOpus: return kind == kAudioFileCAFType;
    default: return NO;
    }
}

@implementation AVFSoundOutput {
    AudioFileID _file;
    SInt64 _packets, _frames;
    AudioStreamBasicDescription _format;
}

- (OSStatus)openURL:(NSURL *)url type:(AVFileType)type format:(CMAudioFormatDescriptionRef)format
{
    const AudioStreamBasicDescription *a = CMAudioFormatDescriptionGetStreamBasicDescription(format);
    if (!a)
        return kAudioFileUnsupportedDataFormatError;
    _format = *a;
    OSStatus status = AudioFileCreateWithURL((__bridge CFURLRef)url, type_of(type) == kAudioFileWAVEType ? kAudioFileRF64Type : type_of(type), &_format, kAudioFileFlags_EraseFile, &_file);
    if (status)
        return status;
    size_t size = 0;
    const void *cookie = CMAudioFormatDescriptionGetMagicCookie(format, &size);
    if (size)
        AudioFileSetProperty(_file, kAudioFilePropertyMagicCookieData, (UInt32)size, cookie);
    const AudioChannelLayout *layout = CMAudioFormatDescriptionGetChannelLayout(format, &size);
    if (size)
        AudioFileSetProperty(_file, kAudioFilePropertyChannelLayout, (UInt32)size, layout); /* (WAVE has no room for some) */
    return noErr;
}

- (OSStatus)writeBytes:(const void *)bytes length:(size_t)length frames:(uint32_t)frames count:(uint32_t)count
{
    AudioStreamPacketDescription packet = {0, frames, (UInt32)length};
    UInt32 packets = _format.mBytesPerPacket ? (UInt32)(length / _format.mBytesPerPacket) : 1;
    BOOL described = !_format.mBytesPerPacket || !_format.mFramesPerPacket;
    if (_format.mFramesPerPacket)
        packet.mVariableFramesInPacket = 0;
    OSStatus status = AudioFileWritePackets(_file, false, (UInt32)length, described ? &packet : NULL, _packets, &packets, bytes);
    _packets += packets;
    _frames += (SInt64)frames * count;
    return status;
}

- (OSStatus)closeWithPriming:(int64_t)priming frames:(int64_t)frames
{
    if (!_file)
        return noErr;
    if (priming > 0 && _format.mFormatID != kAudioFormatLinearPCM && !_format.mBytesPerPacket) {
        AudioFilePacketTableInfo info = {MIN(frames, _frames - priming), (SInt32)priming, 0};
        info.mRemainderFrames = (SInt32)(_frames - priming - info.mNumberValidFrames);
        AudioFileSetProperty(_file, kAudioFilePropertyPacketTableInfo, sizeof info, &info);
    }
    OSStatus status = AudioFileClose(_file);
    _file = NULL;
    return status;
}

- (void)dealloc
{
    if (_file)
        AudioFileClose(_file);
}
@end
