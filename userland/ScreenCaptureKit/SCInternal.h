/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* ScreenCaptureKit's insides, shared between its files. */
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <CoreVideo/CoreVideo.h>
#include "../WindowServer/FinchWSProtocol.h"

/* (CoreGraphics: the window server's capture request) */
CGImageRef FWSCaptureImage(FWSRect rect, uint32_t options, const uint32_t *windows, uint32_t count);

NSError *SCFinchError(SCStreamErrorCode code, NSString *what);
dispatch_queue_t SCFinchQueue(void);

@interface SCContentFilter (Finch)
/* What's captured, in global points. */
- (CGRect)_finchScreenRect;
/* The window server's capture of the content over rect (global points; CGRectNull: all of
   it), in pixels at the display's scale. */
- (CGImageRef)_finchCopyImageOfRect:(CGRect)rect cursor:(BOOL)cursor shadows:(BOOL)shadows;
/* The process IDs of the programs whose sound is captured, or (allBut) of those left out. */
- (NSArray<NSNumber *> *)_finchPrograms:(BOOL *)allBut;
@end

/* The sound of some programs, or of all but some, as interleaved float frames with the host
   time of the first; nil where there is no audio device. The handler is called on the queue. */
@interface SCFinchSound : NSObject
- (instancetype)initWithPrograms:(NSArray<NSNumber *> *)programs allBut:(BOOL)allBut rate:(double)rate channels:(UInt32)channels
                           queue:(dispatch_queue_t)queue handler:(void (^)(const float *frames, UInt32 count, uint64_t host))handler;
/* Other programs from now on, without a gap. (On the queue.) */
- (void)setPrograms:(NSArray<NSNumber *> *)programs allBut:(BOOL)allBut;
- (void)invalidate; /* on the queue, before the last release */
@end

/* The image drawn into a new pixel buffer of the format, size and placement asked for
   (sourceRect in the image's points, destinationRect in the buffer's pixels; null or empty:
   all of it), in a colour space (NULL: sRGB) and with a YCbCr matrix (NULL: BT.709); NULL if
   the format isn't one Finch makes. */
CVPixelBufferRef SCFinchPixelBuffer(CGImageRef image, CGFloat scale, OSType format, size_t width, size_t height,
                                    CGRect sourceRect, CGRect destinationRect, BOOL scalesToFit, BOOL preservesAspectRatio,
                                    CGColorRef background, CFStringRef spaceName, CFStringRef matrix, CGRect *contentRectOut);
BOOL SCFinchHasFormat(OSType format);
/* The colour space a stream is captured in. */
CFStringRef SCFinchSpaceName(SCStreamConfiguration *c);
/* An image of a BGRA or half float buffer. */
CGImageRef SCFinchImage(CVPixelBufferRef pb, CFStringRef spaceName);

@interface SCRecordingOutput (Finch)
/* Why it can't record a stream so configured, or nil. */
- (NSError *)_finchErrorFor:(SCStreamConfiguration *)c;
- (void)_finchAppend:(CMSampleBufferRef)sample ofType:(SCStreamOutputType)type with:(SCStreamConfiguration *)c;
- (void)_finchEndAt:(CMTime)time;
@end
