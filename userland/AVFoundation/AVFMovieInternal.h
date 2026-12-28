/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* What AVMovie, AVMutableMovie and the writing of their headers share. */
#import "AVFBoxes.h"
#import "AVFInternal.h"

@interface AVAssetTrack (AVMovieFinch)
- (AVFTrack *)_finchTrack;
- (AVFMovie *)_finchTrackMovie;
- (void)_finchTakeTrack:(AVFTrack *)track movie:(AVFMovie *)movie;
- (instancetype)initWithFinchTrack:(AVFTrack *)track movie:(AVFMovie *)movie asset:(AVAsset *)asset;
@end

@interface AVMovie (Finch)
+ (Class)_finchTrackClass;
- (instancetype)initWithFinchMovie:(AVFMovie *)movie URL:(NSURL *)url data:(NSData *)data;
- (AVFMovie *)_finchMovie;
- (void)_finchSetData:(NSData *)data;
- (void)_finchTakeMovie:(AVFMovie *)movie;
/* keeping: its tracks stay the ones they are, and take what the new one holds. */
- (void)_finchTakeMovie:(AVFMovie *)movie keeping:(BOOL)keeping;
- (NSError *)_finchError;
- (NSMutableArray *)_finchTracks;
@end

/* A movie of its own, that can be edited. */
AVFMovie *AVFCopyMovie(AVFMovie *movie, BOOL metadata) NS_RETURNS_RETAINED;
/* Puts a header in a file: in place of the one it has, after its media; or alone. */
BOOL AVFWriteMovieHeader(NSData *header, NSURL *url, BOOL alone, NSError **error);

/* A file that samples are being added to: its media data goes on at the end. */
@interface AVFMediaWriter : NSObject
/* make: the file is made when there is none; else that's an error. */
+ (instancetype)writerForURL:(NSURL *)url make:(BOOL)make error:(NSError **)error;
- (BOOL)write:(const void *)bytes length:(size_t)length offset:(uint64_t *)offset;
- (BOOL)align:(NSInteger)boundary;
- (BOOL)finish:(NSError **)error; /* sets the media data's size */
@end
