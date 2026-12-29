/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Captions as CEA-608 data has them (AVFClosedCaptions.m), and as WebVTT cues do (AVFWebVTT.m). */
#import "AVFInternal.h"

/* CEA-608 data goes by frames: two bytes in each of 30000/1001 a second. */
enum { AVFCaptionFrame = 1001, AVFCaptionScale = 30000 };

/* Two-byte words for frames one after another. */
@interface AVFCaptionRun : NSObject {
@public
    int64_t frame;
    NSMutableData *words; /* uint16_t, with their parity bits, in the machine's order */
}
- (NSData *)sampleData; /* in a 'cdat' box */
@end

/* Captions in the order they start, made into data. */
@interface AVFCaptionEncoder : NSObject
/* What is ready to be written, or nil and an error: captions that data can't have. */
- (NSArray<AVFCaptionRun *> *)add:(AVCaption *)caption error:(OSStatus *)error;
- (NSArray<AVFCaptionRun *> *)finish;
@end

/* Data made into captions. */
@interface AVFCaptionDecoder : NSObject
- (void)addSampleData:(NSData *)data at:(CMTime)time;
- (NSArray<AVCaptionGroup *> *)groupsFrom:(CMTime)start to:(CMTime)end;
@end

/* The caption groups of a WebVTT sample, with the styles of its file's header. */
NSDictionary *AVFWebVTTStyles(NSString *header);
AVCaptionGroup *AVFWebVTTGroup(NSData *sample, NSDictionary *styles, CMTimeRange range, CMTime start, BOOL *failed);

/* A Scenarist file: the movie it is read as, and the line for a run of data. */
@interface AVFMovie (Scenarist)
+ (BOOL)isScenarist:(NSData *)data;
+ (instancetype)movieWithScenarist:(NSData *)data URL:(NSURL *)url;
@end
extern NSString *const AVFScenaristHeader;
NSString *AVFScenaristLine(int64_t frame, NSData *sample);

/* iTunes Timed Text of captions. */
NSString *AVFTimedText(NSArray<AVCaption *> *captions, NSString *language);

/* What has been said of a region, rather than left as it was. */
typedef NS_OPTIONS(NSUInteger, AVFCaptionRegionSaid) {
    AVFCaptionRegionOrigin = 1, AVFCaptionRegionSize = 2, AVFCaptionRegionAlignment = 4, AVFCaptionRegionWritingMode = 8,
    AVFCaptionRegionPreset = 16 /* one of iTunes Timed Text's own */
};
@interface AVCaptionRegion (FinchSaid)
- (AVFCaptionRegionSaid)_finchSaid;
@end
@interface AVCaption (FinchSaid)
- (BOOL)_finchAligned;
@end

@interface AVCaption (FinchCaption)
- (void)_finchConfigureWithAttributedText:(NSAttributedString *)text timeRange:(CMTimeRange)timeRange region:(AVCaptionRegion *)region alignment:(AVCaptionTextAlignment)alignment animation:(AVCaptionAnimation)animation;
@end
@interface AVCaptionRegion (FinchCaptionRegion)
- (instancetype)initWithFinchIdentifier:(NSString *)identifier origin:(AVCaptionPoint)origin size:(AVCaptionSize)size scroll:(AVCaptionRegionScroll)scroll alignment:(AVCaptionRegionDisplayAlignment)alignment writingMode:(AVCaptionRegionWritingMode)writingMode;
@end
@interface AVCaptionGroup (FinchCaptionGroup)
- (instancetype)initWithFinchCaptions:(NSArray<AVCaption *> *)captions timeRange:(CMTimeRange)timeRange;
@end
