/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The types and MIME types AVURLAsset reports it can open, as Apple's lists them
 * (macOS 26.4; values as data). The dyn.* identifiers are the dynamic UTIs Apple's type
 * system derives for extensions it has no declaration for.
 */
#import "AVFInternal.h"
#import "AVFResourceLoading.h"
#import <VideoToolbox/VideoToolbox.h>

NSArray<NSString *> *
AVFAudiovisualTypes(void)
{
    return @[
        @"com.apple.coreaudio-format",
        @"com.apple.immersive-video",
        @"com.apple.itunes-timed-text",
        @"com.apple.m4a-audio",
        @"com.apple.m4v-video",
        @"com.apple.mpeg-4-ringtone",
        @"com.apple.music.mp2",
        @"com.apple.protected-mpeg-4-audio",
        @"com.apple.protected-mpeg-4-audio-b",
        @"com.apple.quicktime-audio",
        @"com.apple.quicktime-movie",
        @"com.audible.aa-audiobook",
        @"com.audible.aax-audiobook",
        @"com.microsoft.waveform-audio",
        @"com.scenarist.closed-caption",
        @"com.sony.wave64",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4ge8046bv",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4ge8046db",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4ge8046p0",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4ge804qpb",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4ge804qxb",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4ge80c4p0sy",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4ge80c75c",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4ge80w7dy",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4ge81g23w",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4ge81g25d",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4ge81k7drru",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4ge81q7dy",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4ge81s3pcs34hk",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4ge81u4df",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gk804qxysq",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gk804xnuk6",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gk80c5pws6",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gq80c6durvy0g2pyrf106p50r3wc62pusb0gnpxrsbw0s7pwru",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gq80c6durvy0g2pyrf106p52fz01a3phsz3g2",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gq80c6durvy0g2pyrf106p5rsa4a",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gq80c6durvy0g2pyrf106p5tq7xu",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gq80c6durvy0g2pyrf106p5ysv002n52rz0a",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gq80c7perf1w82pbqr2a",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gq80c7perf1w82prsk01s2u",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gq80c7perf1w85puqe",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gq80c7perf1w85puqzx1n6xq",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gq80c7perf1w865dsb0hg",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gq80c7perf1w87pxqfvu",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gq80c7perf1w88brqru0q",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gq80c7perf1w88brry4ge",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gq80c7perf1w88brry4ha",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gq80c7perf1w88brrz2gn35zsm0a",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gq80c7perf1w88brsrv1a5dx",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gq81k3p2su11g25d",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gq81k3p2su11q7dy",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gq81q4peqz1w83d0",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gq81q4peqz1w85mwsv3u",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gq81q4peqz1w85pugf3u",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gq81q4peqz1w85pugm2a",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gq81q4peqz1w85pugm4a",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gq81q4peqz1w87xsqu1gc7xm",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gq81q4peqz1w88brry3hk62",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gq81q4peqz1w88brrz2dc62",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gq81q4peqz1w88brrz2de6a",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gq81q4peqz1w88brrz2de7a",
        @"dyn.ah62d46dzqm0gw23sqf40k4pts3y1g7pbru00g55ssvw067b4gq81q4peqz1w88brrz2gn33w",
        @"dyn.ah62d46dzqm0gw23ssb0gc8pqrf31ksvxhzu1a6dqrfv0c7dmr71c855hq6",
        @"dyn.ah62d46dzqm0gw23ssb0gc8pqrf31ksvxhzu1a6dqrfv0c7dmr71c88brrz2gn35zsm0a",
        @"dyn.ah62d46dzqm0gw23ssb0gc8pqrf31ksvxhzu1n3dmr61046bx",
        @"dyn.ah62d46dzqm0gw23ssb0gc8pqrf31ksvxhzu1n3dmr61046dfq6",
        @"dyn.ah62d46dzqm0gw23ssb0gc8pqrf31ksvxhzu1n3dmr61046dfq63u",
        @"dyn.ah62d46dzqm0gw23ssb0gc8pqrf31ksvxhzu1n3dmr61046dh",
        @"dyn.ah62d46dzqm0gw23ssb0gc8pqrf31ksvxhzu1n3dmr610835h",
        @"dyn.ah62d46dzqm0gw23ssb0gc8pqrf31ksvxhzu1n3dmr610c2pd",
        @"dyn.ah62d46dzqm0gw23ssb0gc8pqrf31ksvxhzu1n3dmr610c2pdsa",
        @"dyn.ah62d46dzqm0gw23ssb0gc8pqrf31ksvxhzu1n3dmr611g25urv3u",
        @"dyn.ah62d46dzqm0gw23ssb0gc8pqrf31ksvxhzu1n3dmr611upprsa3u",
        @"dyn.ah62d46dzqm0gw23ssb0gc8pqrf31ksvxhzu1n3dmr611upprsbw0s",
        @"dyn.ah62d46dzqm0gw23ssb0gc8pqrf31ksvxhzu1n3dmr611upprsbw0sq2",
        @"dyn.ah62d46dzqm0gw23ssb0gc8pqrf31ksvxhzu1n3dmr611upprsbxu",
        @"org.3gpp.adaptive-multi-rate-audio",
        @"org.videolan.mod",
        @"org.videolan.mpeg-stream",
        @"org.videolan.vob",
        @"org.w3.webvtt",
        @"org.xiph.flac",
        @"org.xiph.ogg-audio",
        @"public.3gpp",
        @"public.3gpp2",
        @"public.aac-audio",
        @"public.ac3-audio",
        @"public.aifc-audio",
        @"public.aiff-audio",
        @"public.au-audio",
        @"public.avchd-mpeg-2-transport-stream",
        @"public.avi",
        @"public.dv-movie",
        @"public.enhanced-ac3-audio",
        @"public.m3u-playlist",
        @"public.mp2",
        @"public.mp3",
        @"public.mp4a-loas",
        @"public.mpeg",
        @"public.mpeg-2-transport-stream",
        @"public.mpeg-2-video",
        @"public.mpeg-4",
        @"public.mpeg-4-audio",
        @"public.pls-playlist",
    ];
}

NSArray<NSString *> *
AVFAudiovisualMIMETypes(void)
{
    return @[
        @"application/mp4",
        @"application/ogg",
        @"application/ttml+xml",
        @"application/vnd.apple.mpegurl",
        @"application/x-mpegurl",
        @"audio/3gpp",
        @"audio/3gpp2",
        @"audio/aac",
        @"audio/aacp",
        @"audio/aiff",
        @"audio/AMR",
        @"audio/AMR-WB",
        @"audio/basic",
        @"audio/flac",
        @"audio/mp3",
        @"audio/mp4",
        @"audio/mpa",
        @"audio/mpeg",
        @"audio/mpeg3",
        @"audio/mpegurl",
        @"audio/mpg",
        @"audio/ogg",
        @"audio/scpls",
        @"audio/usac",
        @"audio/vnd.wave",
        @"audio/wav",
        @"audio/wave",
        @"audio/x-aac",
        @"audio/x-aiff",
        @"audio/x-caf",
        @"audio/x-m4a",
        @"audio/x-m4b",
        @"audio/x-m4p",
        @"audio/x-m4r",
        @"audio/x-mp3",
        @"audio/x-mpeg",
        @"audio/x-mpeg3",
        @"audio/x-mpegurl",
        @"audio/x-mpg",
        @"audio/x-quicktime",
        @"audio/x-scpls",
        @"audio/x-wav",
        @"text/scc",
        @"text/vtt",
        @"video/3gpp",
        @"video/3gpp2",
        @"video/avi",
        @"video/dv",
        @"video/m2ts",
        @"video/mp1s",
        @"video/mp2p",
        @"video/mp2t",
        @"video/mp4",
        @"video/mpeg",
        @"video/mpeg2",
        @"video/mpg",
        @"video/msvideo",
        @"video/quicktime",
        @"video/vnd.avi",
        @"video/x-dv",
        @"video/x-m2ts",
        @"video/x-m4v",
        @"video/x-mp1s",
        @"video/x-mp2p",
        @"video/x-mp2t",
        @"video/x-mpeg",
        @"video/x-mpeg2",
        @"video/x-mpg",
        @"video/x-msvideo",
    ];
}

#pragma mark - What can be played

static BOOL
decodes_audio(AudioFormatID format)
{
    static NSData *formats;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        UInt32 size = 0;
        if (AudioFormatGetPropertyInfo(kAudioFormatProperty_DecodeFormatIDs, 0, NULL, &size) != noErr)
            return;
        NSMutableData *d = [NSMutableData dataWithLength:size];
        if (AudioFormatGetProperty(kAudioFormatProperty_DecodeFormatIDs, 0, NULL, &size, d.mutableBytes) == noErr)
            formats = d;
    });
    const AudioFormatID *f = formats.bytes;
    for (NSUInteger i = 0; i < formats.length / sizeof *f; i++)
        if (f[i] == format)
            return YES;
    return NO;
}

/* Whether VideoToolbox has a decoder. It has VP9's and VP8's once the program has asked for them, so this isn't kept. A bare
 * description is enough to ask: a decoder that wants a configuration record says that it is missing. */
BOOL
AVFDecodesVideo(CMVideoCodecType codec)
{
    if (codec == kCMVideoCodecType_H264 || codec == kCMVideoCodecType_AV1)
        return YES;
    CMVideoFormatDescriptionRef format = NULL;
    VTDecompressionSessionRef session = NULL;
    if (CMVideoFormatDescriptionCreate(NULL, codec, 64, 64, NULL, &format) != noErr)
        return NO;
    OSStatus status = VTDecompressionSessionCreate(NULL, format, NULL, NULL, NULL, &session);
    if (session) {
        VTDecompressionSessionInvalidate(session);
        CFRelease(session);
    }
    CFRelease(format);
    return status != kVTCouldNotFindVideoDecoderErr;
}

/* "av01.P.LLT.DD…": a profile up to 2, a level up to 17 (6.1) in either tier, 8 or 10 bits, or 12 in the third profile. */
static BOOL
plays_av1(NSArray<NSString *> *parts)
{
    if (parts.count == 1)
        return YES;
    if (parts.count < 4 || parts[1].length != 1 || parts[2].length < 2)
        return NO;
    unichar profile = [parts[1] characterAtIndex:0];
    NSString *level = [parts[2] substringToIndex:parts[2].length - 1], *tier = [parts[2] substringFromIndex:parts[2].length - 1];
    if (profile < '0' || profile > '2' || level.integerValue > 17 || (![tier isEqualToString:@"M"] && ![tier isEqualToString:@"H"]))
        return NO;
    NSInteger depth = parts[3].integerValue;
    if (depth != 8 && depth != 10 && (depth != 12 || profile != '2'))
        return NO;
    return profile != '0' || parts.count < 6 || [parts[5] hasPrefix:@"11"];
}

/* A codec of RFC 6381, in a file of movies' kind. Those are left out that Finch has no decoder for. */
static BOOL
plays_codec(NSString *codec)
{
    NSArray<NSString *> *parts = [codec componentsSeparatedByString:@"."];
    NSString *name = parts[0];
    if ([name isEqualToString:@"avc1"])
        return YES;
    if ([name isEqualToString:@"av01"])
        return plays_av1(parts);
    if ([name isEqualToString:@"vp09"])
        return (parts.count == 1 || parts.count >= 4) && AVFDecodesVideo(kCMVideoCodecType_VP9);
    if ([name isEqualToString:@"hvc1"])
        return AVFDecodesVideo(kCMVideoCodecType_HEVC);
    if ([name isEqualToString:@"mp4a"]) {
        if (parts.count == 2)
            return [parts[1] isEqualToString:@"67"] && decodes_audio(kAudioFormatMPEG4AAC);
        if (parts.count != 3 || ![parts[1] isEqualToString:@"40"])
            return NO;
        switch (parts[2].intValue) {
        /* (High Efficiency too: AudioFormat lists it apart from its core for nobody, here or on macOS) */
        case 2: case 5: case 29: return decodes_audio(kAudioFormatMPEG4AAC);
        }
        return NO;
    }
    return [name isEqualToString:@"alac"] ? decodes_audio(kAudioFormatAppleLossless)
         : [name isEqualToString:@"fLaC"] ? decodes_audio(kAudioFormatFLAC)
         : [name isEqualToString:@"Opus"] ? decodes_audio(kAudioFormatOpus)
         : [name isEqualToString:@"ac-3"] ? decodes_audio(kAudioFormatAC3)
         : [name isEqualToString:@"ec-3"] ? decodes_audio(kAudioFormatEnhancedAC3)
                                          : NO;
}

BOOL
AVFCanPlayExtendedType(NSString *extended)
{
    NSArray<NSString *> *parts = [extended componentsSeparatedByString:@";"];
    NSCharacterSet *spaces = NSCharacterSet.whitespaceCharacterSet;
    NSString *type = [parts.firstObject stringByTrimmingCharactersInSet:spaces].lowercaseString;
    NSString *kind = AVFExtensionForMediaType(type);
    if (!kind) /* (no playlists, transport streams or MPEG-1 and -2) */
        return NO;
    NSString *codecs = nil;
    for (NSString *part in [parts subarrayWithRange:NSMakeRange(1, parts.count - 1)]) {
        NSString *p = [part stringByTrimmingCharactersInSet:spaces];
        if (![p.lowercaseString hasPrefix:@"codecs="])
            return NO;
        codecs = [[p substringFromIndex:7] stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\""]];
    }
    if (!codecs.length)
        return YES;
    for (NSString *part in [codecs componentsSeparatedByString:@","]) {
        NSString *codec = [part stringByTrimmingCharactersInSet:spaces];
        BOOL plays = !kind.length                      ? plays_codec(codec)
                     : [kind isEqualToString:@"wav"]   ? [codec isEqualToString:@"1"]
                     : [kind isEqualToString:@"mp3"]   ? [codec isEqualToString:@"mp3"]
                     : [kind isEqualToString:@"ogg"]   ? ([codec isEqualToString:@"opus"] && decodes_audio(kAudioFormatOpus)) || ([codec isEqualToString:@"flac"] && decodes_audio(kAudioFormatFLAC))
                                                       : NO;
        if (!plays)
            return NO;
    }
    return YES;
}
