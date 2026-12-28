/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What becomes of metadata items that AVAssetWriter is given, for a movie and for its track, by the type of the file:
 * every identifier of the SDK with a text in no language, English and French, and with data, numbers and dates; then
 * the types of values, languages with countries, and items that say the same. What AVURLAsset reads back is printed.
 *
 * Not printed, as Finch keeps what macOS loses or garbles: whole numbers as ratings between key spaces, dates in
 * MPEG-4 files under other keys than their own, user data that isn't Macintosh text (question marks on macOS), places
 * without any numbers; and one key that macOS takes for tracks only.
 */
#import <AVFoundation/AVFoundation.h>
#include <dlfcn.h>
#include <stdio.h>
#include <unistd.h>

static NSString *folder;
static CMSampleBufferRef pcm, packets;

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

/* a file with a little sound */
static NSURL *
file(NSString *name, AVFileType type, BOOL encode, NSArray<AVMetadataItem *> *movie, NSArray<AVMetadataItem *> *track)
{
    NSURL *url = [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:name]];
    unlink(url.fileSystemRepresentation);
    AVAssetWriter *w = [AVAssetWriter assetWriterWithURL:url fileType:type error:NULL];
    AVAssetWriterInput *in = encode
        ? [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeAudio
                                             outputSettings:@{AVFormatIDKey : @(kAudioFormatMPEG4AAC), AVSampleRateKey : @44100, AVNumberOfChannelsKey : @1}]
        : [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeAudio outputSettings:nil sourceFormatHint:CMSampleBufferGetFormatDescription(packets)];
    if (movie)
        w.metadata = movie;
    if (track)
        in.metadata = track;
    [w addInput:in];
    [w startWriting];
    [w startSessionAtSourceTime:kCMTimeZero];
    while (!in.readyForMoreMediaData)
        usleep(500);
    [in appendSampleBuffer:encode ? pcm : packets];
    [in markAsFinished];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [w finishWritingWithCompletionHandler:^{ dispatch_semaphore_signal(done); }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    if (w.error)
        printf("%s: error %ld\n", name.UTF8String, (long)w.error.code);
    return url;
}

static NSString *
shown(id asset)
{
    NSMutableArray *all = [NSMutableArray array];
    for (AVMetadataItem *m in [asset metadata]) {
        if ([m.identifier hasSuffix:@"iTunSMPB"]) /* (the encoder's; Finch writes an edit) */
            continue;
        id v = m.value;
        NSString *what = [v isKindOfClass:NSData.class] ? [v base64EncodedStringWithOptions:0] : [v description];
        id length = m.extraAttributes[@"dataLength"];
        [all addObject:[NSString stringWithFormat:@"%@ = %s'%@'%@ (%@%@)", m.identifier, [v isKindOfClass:NSData.class] ? "data " : [v isKindOfClass:NSNumber.class] ? "number " : "",
            what, m.extendedLanguageTag ? [@" " stringByAppendingString:m.extendedLanguageTag] : @"", m.extraAttributes[@"dataType"], length ? [NSString stringWithFormat:@", %@", length] : @""]];
    }
    [all sortUsingSelector:@selector(compare:)]; /* (macOS's order is that of a hash table) */
    return [all componentsJoinedByString:@"; "];
}

static const struct {
    const char *extension;
    __unsafe_unretained AVFileType const *type;
} types[] = {{"m4a", &AVFileTypeAppleM4A}, {"mov", &AVFileTypeQuickTimeMovie}, {"mp4", &AVFileTypeMPEG4}, {"3gp", &AVFileType3GPP}};

/* in which files: a letter for each type, from "aqm3" */
static void
write_items(NSString *label, NSArray<AVMetadataItem *> *items, const char *which)
{
    for (int i = 0; i < 4; i++) {
        if (!strchr(which, "aqm3"[i]))
            continue;
        @autoreleasepool {
            NSURL *url = file([@"written." stringByAppendingString:@(types[i].extension)], *types[i].type, NO, items, items);
            AVURLAsset *asset = [AVURLAsset URLAssetWithURL:url options:nil];
            NSString *movie = shown(asset), *track = shown([asset tracks].firstObject);
            if (movie.length)
                printf("%s %s: %s\n", label.UTF8String, types[i].extension, movie.UTF8String);
            if (track.length)
                printf("%s %s track: %s\n", label.UTF8String, types[i].extension, [track isEqualToString:movie] ? "the same" : track.UTF8String);
        }
    }
}

static AVMetadataItem *
item(NSString *identifier, id value, NSString *language, CFStringRef type)
{
    AVMutableMetadataItem *m = [AVMutableMetadataItem metadataItem];
    m.identifier = identifier;
    m.value = value;
    m.extendedLanguageTag = language;
    m.dataType = (__bridge NSString *)type;
    return m;
}

static NSArray<NSString *> *
identifiers(void)
{
    NSString *all[] = {
        AVMetadataCommonIdentifierAccessibilityDescription, AVMetadataCommonIdentifierAlbumName, AVMetadataCommonIdentifierArtist,
        AVMetadataCommonIdentifierArtwork, AVMetadataCommonIdentifierAssetIdentifier, AVMetadataCommonIdentifierAuthor,
        AVMetadataCommonIdentifierContributor, AVMetadataCommonIdentifierCopyrights, AVMetadataCommonIdentifierCreationDate,
        AVMetadataCommonIdentifierCreator, AVMetadataCommonIdentifierDescription, AVMetadataCommonIdentifierFormat, AVMetadataCommonIdentifierLanguage,
        AVMetadataCommonIdentifierLastModifiedDate, AVMetadataCommonIdentifierLocation, AVMetadataCommonIdentifierMake, AVMetadataCommonIdentifierModel,
        AVMetadataCommonIdentifierPublisher, AVMetadataCommonIdentifierRelation, AVMetadataCommonIdentifierSoftware, AVMetadataCommonIdentifierSource,
        AVMetadataCommonIdentifierSubject, AVMetadataCommonIdentifierTitle, AVMetadataCommonIdentifierType, AVMetadataIdentifier3GPUserDataAlbumAndTrack,
        AVMetadataIdentifier3GPUserDataAuthor, AVMetadataIdentifier3GPUserDataCollection, AVMetadataIdentifier3GPUserDataCopyright,
        AVMetadataIdentifier3GPUserDataDescription, AVMetadataIdentifier3GPUserDataGenre, AVMetadataIdentifier3GPUserDataKeywordList,
        AVMetadataIdentifier3GPUserDataLocation, AVMetadataIdentifier3GPUserDataMediaClassification, AVMetadataIdentifier3GPUserDataMediaRating,
        AVMetadataIdentifier3GPUserDataPerformer, AVMetadataIdentifier3GPUserDataRecordingYear, AVMetadataIdentifier3GPUserDataThumbnail,
        AVMetadataIdentifier3GPUserDataTitle, AVMetadataIdentifier3GPUserDataUserRating, AVMetadataIdentifierISOUserDataAccessibilityDescription,
        AVMetadataIdentifierISOUserDataCopyright, AVMetadataIdentifierISOUserDataDate, AVMetadataIdentifierISOUserDataTaggedCharacteristic,
        AVMetadataIdentifieriTunesMetadataAccountKind, AVMetadataIdentifieriTunesMetadataAcknowledgement, AVMetadataIdentifieriTunesMetadataAlbum,
        AVMetadataIdentifieriTunesMetadataAlbumArtist, AVMetadataIdentifieriTunesMetadataAppleID, AVMetadataIdentifieriTunesMetadataArranger,
        AVMetadataIdentifieriTunesMetadataArtDirector, AVMetadataIdentifieriTunesMetadataArtist, AVMetadataIdentifieriTunesMetadataArtistID,
        AVMetadataIdentifieriTunesMetadataAuthor, AVMetadataIdentifieriTunesMetadataBeatsPerMin, AVMetadataIdentifieriTunesMetadataComposer,
        AVMetadataIdentifieriTunesMetadataConductor, AVMetadataIdentifieriTunesMetadataContentRating, AVMetadataIdentifieriTunesMetadataCopyright,
        AVMetadataIdentifieriTunesMetadataCoverArt, AVMetadataIdentifieriTunesMetadataCredits, AVMetadataIdentifieriTunesMetadataDescription,
        AVMetadataIdentifieriTunesMetadataDirector, AVMetadataIdentifieriTunesMetadataDiscCompilation, AVMetadataIdentifieriTunesMetadataDiscNumber,
        AVMetadataIdentifieriTunesMetadataEncodedBy, AVMetadataIdentifieriTunesMetadataEncodingTool, AVMetadataIdentifieriTunesMetadataEQ,
        AVMetadataIdentifieriTunesMetadataExecProducer, AVMetadataIdentifieriTunesMetadataGenreID, AVMetadataIdentifieriTunesMetadataGrouping,
        AVMetadataIdentifieriTunesMetadataLinerNotes, AVMetadataIdentifieriTunesMetadataLyrics, AVMetadataIdentifieriTunesMetadataOnlineExtras,
        AVMetadataIdentifieriTunesMetadataOriginalArtist, AVMetadataIdentifieriTunesMetadataPerformer, AVMetadataIdentifieriTunesMetadataPhonogramRights,
        AVMetadataIdentifieriTunesMetadataPlaylistID, AVMetadataIdentifieriTunesMetadataPredefinedGenre, AVMetadataIdentifieriTunesMetadataProducer,
        AVMetadataIdentifieriTunesMetadataPublisher, AVMetadataIdentifieriTunesMetadataRecordCompany, AVMetadataIdentifieriTunesMetadataReleaseDate,
        AVMetadataIdentifieriTunesMetadataSoloist, AVMetadataIdentifieriTunesMetadataSongID, AVMetadataIdentifieriTunesMetadataSongName,
        AVMetadataIdentifieriTunesMetadataSoundEngineer, AVMetadataIdentifieriTunesMetadataThanks, AVMetadataIdentifieriTunesMetadataTrackNumber,
        AVMetadataIdentifieriTunesMetadataTrackSubTitle, AVMetadataIdentifieriTunesMetadataUserComment, AVMetadataIdentifieriTunesMetadataUserGenre,
        AVMetadataIdentifierQuickTimeMetadataAccessibilityDescription, AVMetadataIdentifierQuickTimeMetadataAIMEData,
        AVMetadataIdentifierQuickTimeMetadataAlbum, AVMetadataIdentifierQuickTimeMetadataArranger, AVMetadataIdentifierQuickTimeMetadataArtist,
        AVMetadataIdentifierQuickTimeMetadataArtwork, AVMetadataIdentifierQuickTimeMetadataAuthor, AVMetadataIdentifierQuickTimeMetadataAutoLivePhoto,
        AVMetadataIdentifierQuickTimeMetadataCameraFocalLength35mmEquivalent, AVMetadataIdentifierQuickTimeMetadataCameraFrameReadoutTime,
        AVMetadataIdentifierQuickTimeMetadataCameraIdentifier, AVMetadataIdentifierQuickTimeMetadataCameraISOSensitivity,
        AVMetadataIdentifierQuickTimeMetadataCameraLensIrisFNumber, AVMetadataIdentifierQuickTimeMetadataCameraLensModel,
        AVMetadataIdentifierQuickTimeMetadataCameraShutterSpeedAngle, AVMetadataIdentifierQuickTimeMetadataCameraShutterSpeedTime,
        AVMetadataIdentifierQuickTimeMetadataCameraWhiteBalance, AVMetadataIdentifierQuickTimeMetadataCinematicVideoIntent,
        AVMetadataIdentifierQuickTimeMetadataCollectionUser, AVMetadataIdentifierQuickTimeMetadataComment, AVMetadataIdentifierQuickTimeMetadataComposer,
        AVMetadataIdentifierQuickTimeMetadataContentIdentifier, AVMetadataIdentifierQuickTimeMetadataCopyright,
        AVMetadataIdentifierQuickTimeMetadataCreationDate, AVMetadataIdentifierQuickTimeMetadataCredits, AVMetadataIdentifierQuickTimeMetadataDescription,
        AVMetadataIdentifierQuickTimeMetadataDetectedCatBody, AVMetadataIdentifierQuickTimeMetadataDetectedDogBody,
        AVMetadataIdentifierQuickTimeMetadataDetectedFace, AVMetadataIdentifierQuickTimeMetadataDetectedHumanBody,
        AVMetadataIdentifierQuickTimeMetadataDetectedSalientObject, AVMetadataIdentifierQuickTimeMetadataDirectionFacing,
        AVMetadataIdentifierQuickTimeMetadataDirectionMotion, AVMetadataIdentifierQuickTimeMetadataDirector,
        AVMetadataIdentifierQuickTimeMetadataDisplayName, AVMetadataIdentifierQuickTimeMetadataEncodedBy,
        AVMetadataIdentifierQuickTimeMetadataFullFrameRatePlaybackIntent, AVMetadataIdentifierQuickTimeMetadataGenre,
        AVMetadataIdentifierQuickTimeMetadataInformation, AVMetadataIdentifierQuickTimeMetadataIsMontage, AVMetadataIdentifierQuickTimeMetadataiXML,
        AVMetadataIdentifierQuickTimeMetadataKeywords, AVMetadataIdentifierQuickTimeMetadataLivePhotoVitalityScore,
        AVMetadataIdentifierQuickTimeMetadataLivePhotoVitalityScoringVersion, AVMetadataIdentifierQuickTimeMetadataLocationBody,
        AVMetadataIdentifierQuickTimeMetadataLocationDate, AVMetadataIdentifierQuickTimeMetadataLocationHorizontalAccuracyInMeters,
        AVMetadataIdentifierQuickTimeMetadataLocationISO6709, AVMetadataIdentifierQuickTimeMetadataLocationName,
        AVMetadataIdentifierQuickTimeMetadataLocationNote, AVMetadataIdentifierQuickTimeMetadataLocationRole, AVMetadataIdentifierQuickTimeMetadataMake,
        AVMetadataIdentifierQuickTimeMetadataModel, AVMetadataIdentifierQuickTimeMetadataOriginalArtist, AVMetadataIdentifierQuickTimeMetadataPerformer,
        AVMetadataIdentifierQuickTimeMetadataPhonogramRights, AVMetadataIdentifierQuickTimeMetadataPreferredAffineTransform,
        AVMetadataIdentifierQuickTimeMetadataPresentationImmersiveMedia, AVMetadataIdentifierQuickTimeMetadataProducer,
        AVMetadataIdentifierQuickTimeMetadataPublisher, AVMetadataIdentifierQuickTimeMetadataRatingUser, AVMetadataIdentifierQuickTimeMetadataSoftware,
        AVMetadataIdentifierQuickTimeMetadataSpatialOverCaptureQualityScore, AVMetadataIdentifierQuickTimeMetadataSpatialOverCaptureQualityScoringVersion,
        AVMetadataIdentifierQuickTimeMetadataTitle, AVMetadataIdentifierQuickTimeMetadataVideoOrientation,
        AVMetadataIdentifierQuickTimeMetadataWhiteBalanceByCCTColorMatrices, AVMetadataIdentifierQuickTimeMetadataWhiteBalanceByCCTWhiteBalanceFactors,
        AVMetadataIdentifierQuickTimeMetadataYear, AVMetadataIdentifierQuickTimeUserDataAccessibilityDescription,
        AVMetadataIdentifierQuickTimeUserDataAlbum, AVMetadataIdentifierQuickTimeUserDataArranger, AVMetadataIdentifierQuickTimeUserDataArtist,
        AVMetadataIdentifierQuickTimeUserDataAuthor, AVMetadataIdentifierQuickTimeUserDataChapter, AVMetadataIdentifierQuickTimeUserDataComment,
        AVMetadataIdentifierQuickTimeUserDataComposer, AVMetadataIdentifierQuickTimeUserDataCopyright, AVMetadataIdentifierQuickTimeUserDataCreationDate,
        AVMetadataIdentifierQuickTimeUserDataCredits, AVMetadataIdentifierQuickTimeUserDataDescription, AVMetadataIdentifierQuickTimeUserDataDirector,
        AVMetadataIdentifierQuickTimeUserDataDisclaimer, AVMetadataIdentifierQuickTimeUserDataEncodedBy, AVMetadataIdentifierQuickTimeUserDataFullName,
        AVMetadataIdentifierQuickTimeUserDataGenre, AVMetadataIdentifierQuickTimeUserDataHostComputer, AVMetadataIdentifierQuickTimeUserDataInformation,
        AVMetadataIdentifierQuickTimeUserDataKeywords, AVMetadataIdentifierQuickTimeUserDataLocationISO6709, AVMetadataIdentifierQuickTimeUserDataMake,
        AVMetadataIdentifierQuickTimeUserDataModel, AVMetadataIdentifierQuickTimeUserDataOriginalArtist,
        AVMetadataIdentifierQuickTimeUserDataOriginalFormat, AVMetadataIdentifierQuickTimeUserDataOriginalSource,
        AVMetadataIdentifierQuickTimeUserDataPerformers, AVMetadataIdentifierQuickTimeUserDataPhonogramRights,
        AVMetadataIdentifierQuickTimeUserDataProducer, AVMetadataIdentifierQuickTimeUserDataProduct, AVMetadataIdentifierQuickTimeUserDataPublisher,
        AVMetadataIdentifierQuickTimeUserDataSoftware, AVMetadataIdentifierQuickTimeUserDataSpecialPlaybackRequirements,
        AVMetadataIdentifierQuickTimeUserDataTaggedCharacteristic, AVMetadataIdentifierQuickTimeUserDataTrack,
        AVMetadataIdentifierQuickTimeUserDataTrackName, AVMetadataIdentifierQuickTimeUserDataURLLink, AVMetadataIdentifierQuickTimeUserDataWarning,
        AVMetadataIdentifierQuickTimeUserDataWriter,
        @"itsk/%A9xyz", @"itlk/com.apple.iTunes.OWN", @"mdta/com.own", @"udta/zzzz", @"uiso/zzzz", @"udta/%A9zzz", @"id3/TIT2", @"caaf/info-title", @"vorb/TITLE",
    };
    return [NSArray arrayWithObjects:all count:sizeof all / sizeof *all];
}

static void
prepare(void)
{
    AudioStreamBasicDescription d = {44100, kAudioFormatLinearPCM, 12, 2, 1, 2, 1, 16, 0};
    CMFormatDescriptionRef f = NULL;
    CMBlockBufferRef b = NULL;
    CMAudioFormatDescriptionCreate(NULL, &d, 0, NULL, 0, NULL, NULL, &f);
    CMBlockBufferCreateWithMemoryBlock(NULL, NULL, 8192, NULL, NULL, 0, 8192, kCMBlockBufferAssureMemoryNowFlag, &b);
    CMBlockBufferFillDataBytes(0, b, 0, 8192);
    CMAudioSampleBufferCreateReadyWithPacketDescriptions(NULL, b, f, 4096, kCMTimeZero, NULL, &pcm);
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:file(@"source.m4a", AVFileTypeAppleM4A, YES, nil, nil) options:nil];
    AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:NULL];
    AVAssetReaderTrackOutput *output = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:asset.tracks.firstObject outputSettings:nil];
    [reader addOutput:output];
    [reader startReading];
    packets = [output copyNextSampleBuffer];
}

int
main(void)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        Dl_info image;
        dladdr((__bridge void *)[AVAssetWriter class], &image);
        printf("%s\n", image.dli_fname);
        folder = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"avwriter-metadata-%d", getpid()]];
        [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
        prepare();

        NSData *data = [NSData dataWithBytes:"\x89PNG" length:4];
        NSDate *date = [NSDate dateWithTimeIntervalSince1970:86400];
        for (NSString *i in identifiers()) {
            if ([i hasSuffix:@"aime-data"])
                continue;
            write_items([i stringByAppendingString:@" text"], @[ item(i, @"2001", nil, NULL) ], "aqm");
            write_items([i stringByAppendingString:@" en"], @[ item(i, @"2001", @"en", NULL) ], "aqm");
            write_items([i stringByAppendingString:@" fr"], @[ item(i, @"2001", @"fr", NULL) ], "aqm3");
            write_items([i stringByAppendingString:@" data"], @[ item(i, data, nil, NULL) ], "aqm");
            write_items([i stringByAppendingString:@" float"], @[ item(i, @2.5f, nil, NULL) ], "aqm");
            write_items([i stringByAppendingString:@" date"], @[ item(i, date, nil, NULL) ], [@[ @"uiso/date", @"common/creationDate" ] containsObject:i] ? "aqm" : "q");
        }

        const struct {
            const char *name;
            id value;
            CFStringRef type;
        } values[] = {
            {"PNG", data, kCMMetadataBaseDataType_PNG}, {"JPEG", data, kCMMetadataBaseDataType_JPEG}, {"BMP", data, kCMMetadataBaseDataType_BMP}, {"GIF", data, kCMMetadataBaseDataType_GIF},
            {"SInt8", @-3, kCMMetadataBaseDataType_SInt8}, {"SInt16", @-3, kCMMetadataBaseDataType_SInt16}, {"SInt32", @-3, kCMMetadataBaseDataType_SInt32},
            {"SInt64", @-3, kCMMetadataBaseDataType_SInt64}, {"UInt8", @3, kCMMetadataBaseDataType_UInt8}, {"UInt16", @3, kCMMetadataBaseDataType_UInt16},
            {"UInt32", @3, kCMMetadataBaseDataType_UInt32}, {"UInt64", @3, kCMMetadataBaseDataType_UInt64}, {"Float32", @1.5, kCMMetadataBaseDataType_Float32},
            {"Float64", @1.5, kCMMetadataBaseDataType_Float64}, {"int", @-5, NULL}, {"long", @(1ll << 40), NULL}, {"BOOL", @YES, NULL}, {"double", @1.25, NULL},
            {"UTF-8", @"\u00e9", kCMMetadataBaseDataType_UTF8}, {"UTF-16", @"a\u00e9", kCMMetadataBaseDataType_UTF16}, {"Japanese", @"\u65e5\u672c", NULL}, {"no text", @"", NULL},
        };
        for (size_t v = 0; v < sizeof values / sizeof *values; v++)
            for (NSString *i in @[ @"itsk/%A9cmt", @"mdta/com.apple.quicktime.comment", @"udta/tnam", @"uiso/titl" ])
                write_items([NSString stringWithFormat:@"%@ %s", i, values[v].name], @[ item(i, values[v].value, nil, values[v].type) ], "aq");
        for (NSString *i in @[ @"udta/zzzz", @"uiso/zzzz", @"uiso/yrrc" ])
            write_items([i stringByAppendingString:@" value"], @[ item(i, [i hasSuffix:@"yrrc"] ? @1999 : data, nil, NULL) ], "aqm3");
        for (NSString *l in @[ @"en-GB", @"fr-CA", @"zh-Hans", @"zh-Hant-TW", @"de-AT", @"und", @"xx" ])
            for (NSString *i in @[ @"mdta/com.apple.quicktime.title", @"udta/%A9nam", @"uiso/titl" ])
                write_items([NSString stringWithFormat:@"%@ %@", i, l], @[ item(i, @"T", l, NULL) ], "aqm");
        for (NSString *p in @[ @"+48.0+2.5+1/", @"-33.8688+151.2093/", @"+1-2" ])
            write_items([@"place " stringByAppendingString:p], @[ item(AVMetadataIdentifierQuickTimeMetadataLocationISO6709, p, nil, NULL) ], "am");
        write_items(@"several", @[
            item(@"mdta/com.apple.quicktime.title", @"A", @"en", NULL), item(@"mdta/com.apple.quicktime.title", @"B", @"fr", NULL), item(@"mdta/com.own", @"C", nil, NULL),
            item(@"itsk/%A9nam", @"N", nil, NULL), item(@"udta/%A9nam", @"D", @"en", NULL), item(@"udta/%A9nam", @"E", @"fr", NULL), item(@"udta/%A9nam", @"F", @"en", NULL),
        ], "aqm3");
        write_items(@"names", @[ item(@"udta/%A9nam", @"UN", @"en", NULL), item(@"udta/tnam", @"TN", @"en", NULL) ], "aqm");
        [NSFileManager.defaultManager removeItemAtPath:folder error:NULL];
    }
    return 0;
}
