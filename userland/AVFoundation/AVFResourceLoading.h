/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* How AVURLAsset gets media that isn't in a file (AVAssetResourceLoader.m). */
#import "AVFPlaybackLog.h"

/* What was loaded: the media's bytes, or an error for the asset's own. */
@interface AVFLoaded : NSObject {
@public
    NSData *data;
    NSString *type;        /* a MIME type or a uniform type identifier, or nil */
    NSURL *resolved;       /* where it was in the end */
    NSError *error;
    AVFTransfer *transfer; /* how it came, from a server */
}
@end

@interface AVAssetResourceLoader (FinchLoading)
- (instancetype)initWithFinchAsset:(AVURLAsset *)asset options:(NSDictionary *)options;
/* Load the asset's URL, once; every handler is called, on a queue of the loader's. */
- (void)_finchLoad:(void (^)(AVFLoaded *))handler;
/* Give up what is being loaded; the handlers are called with nil. NO: nothing was. */
- (BOOL)_finchCancel;
@end

/* The extension of the kind of sound file a type names; @"" for media that isn't a sound file; nil when it doesn't tell. */
NSString *AVFExtensionForMediaType(NSString *type);

/* Whether what a "type/subtype; codecs=..." names can be played (AVFTypes.m). */
BOOL AVFCanPlayExtendedType(NSString *type);
BOOL AVFDecodesVideo(CMVideoCodecType codec);
