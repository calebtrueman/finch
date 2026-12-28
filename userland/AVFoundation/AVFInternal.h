/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* AVFoundation's insides, shared between its files. */
#import <AVFoundation/AVFoundation.h>
#import "AVFMovie.h"

typedef struct {
    const char *identifier, *keySpace;
    const char *stringKey;  /* or NULL, for a four-character code */
    uint32_t codeKey;
    const char *commonKey;  /* or NULL */
} AVFIdentifierInfo;

extern const AVFIdentifierInfo AVFIdentifierTable[];
extern const size_t AVFIdentifierTableCount;

/* An error in AVFoundation's domain, with Apple's code. */
/* How long a frame of a track lasts by its nominal rate, in 90000ths, as video compositions made for an asset have it. */
CMTime AVFFrameDurationOfTrack(AVAssetTrack *track);
NSError *AVFError(NSInteger code, NSError *underlying);
/* What a file couldn't be written for (an errno), as macOS says it; `making`, when it couldn't be made. */
NSError *AVFFileError(int code, BOOL making);

/* The common key a key in a key space has, as Apple's gives it (or nil). */
NSString *AVFCommonKeyFor(id key, NSString *keySpace);

@interface AVMetadataItem (Finch)
/* A read-only item made from what a movie's user data or metadata holds. */
+ (instancetype)_finchItemWithEntry:(AVFMetadataEntry *)entry;
- (void)_finchTakeFrom:(AVMetadataItem *)other;
@end

/* The common metadata from a list of items: the first item for each common key, in
   Apple's order of common keys. */
NSArray<AVMetadataItem *> *AVFCommonMetadata(NSArray<AVMetadataItem *> *items);
NSArray<NSString *> *AVFMetadataFormats(BOOL hasUserData, BOOL quickTime, NSArray<AVFMetadataEntry *> *metadata);
NSString *AVFMetadataFormatOfKeySpace(NSString *space);
/* A movie's or track's items, in macOS's order. */
NSArray<AVMetadataItem *> *AVFMetadataItems(NSArray<AVFMetadataEntry *> *metadata, NSArray<AVFMetadataEntry *> *userData);
NSArray<AVMetadataItem *> *AVFMetadataOfFormat(NSArray<AVMetadataItem *> *items, NSString *format);

/* Apply an AVAudioMix's volume ramps to a writable, interleaved linear-PCM sample buffer. */
BOOL AVFAudioMixProcessSampleBuffer(AVAudioMix *mix, CMPersistentTrackID trackID, CMSampleBufferRef sampleBuffer);

/* The types and MIME types AVURLAsset opens (AVFTypes.m). */
NSArray<NSString *> *AVFAudiovisualTypes(void);
NSArray<NSString *> *AVFAudiovisualMIMETypes(void);

/* Alternate-track choices read from an asset's movie tracks. */
NSArray<AVMediaCharacteristic> *AVFMediaSelectionAvailableCharacteristics(AVAsset *asset);
AVMediaSelectionGroup *AVFMediaSelectionGroupForCharacteristic(AVAsset *asset, AVMediaCharacteristic characteristic);
AVMediaSelection *AVFMediaSelectionForAsset(AVAsset *asset);
NSArray<AVMediaSelection *> *AVFMediaSelectionsForAsset(AVAsset *asset);

/* Apply an AVAudioMix's volumes for a track to interleaved float frames from a time on. */
void AVFAudioMixApply(AVAudioMix *mix, CMPersistentTrackID trackID, float *frames, size_t count, UInt32 channels, double rate, CMTime time);
/* Sound files AVAssetWriter writes that aren't movies (AVFSoundOutput.m). */
BOOL AVFIsSoundOutputType(AVFileType type);
BOOL AVFSoundOutputTakesFormat(AVFileType type, const AudioStreamBasicDescription *format);
BOOL AVFSoundOutputTakesSettings(AVFileType type, NSDictionary *settings);
@interface AVFSoundOutput : NSObject
- (OSStatus)openURL:(NSURL *)url type:(AVFileType)type format:(CMAudioFormatDescriptionRef)format;
- (OSStatus)writeBytes:(const void *)bytes length:(size_t)length frames:(uint32_t)frames count:(uint32_t)count;
- (OSStatus)closeWithPriming:(int64_t)priming frames:(int64_t)frames;
@end


/* Timed metadata as samples have it (AVFTimedMetadata.m): a group's bytes (nil, and what the matter is, when an item doesn't go
   with the description), a sample's items, and the type an item's value has when it doesn't say. */
NSData *AVFTimedMetadataBytes(AVTimedMetadataGroup *group, CMFormatDescriptionRef description, NSString **problem);
NSArray<AVMetadataItem *> *AVFTimedMetadataItems(CMSampleBufferRef sample, CMTimeRange range);
NSString *AVFMetadataTypeOfItem(AVMetadataItem *item);
