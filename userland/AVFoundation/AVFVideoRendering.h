/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* What AVSampleBufferDisplayLayer and its AVSampleBufferVideoRenderer ask of each other. */
#import <AVFoundation/AVSampleBufferDisplayLayer.h>
#import <AVFoundation/AVSampleBufferRenderSynchronizer.h>
#import <AVFoundation/AVSampleBufferVideoRenderer.h>
#import <AVFoundation/AVVideoPerformanceMetrics.h>

@interface AVSampleBufferVideoRenderer (Finch)
- (void)_finchSetLayer:(AVSampleBufferDisplayLayer *)layer;
- (void)_finchSetRenderSynchronizer:(AVSampleBufferRenderSynchronizer *)synchronizer;
- (AVVideoPerformanceMetrics *)videoPerformanceMetrics;
@end

@interface AVSampleBufferDisplayLayer (Finch)
/* Puts up a picture, now; NO if it is of a kind that can't be shown. On the main thread. */
- (BOOL)_finchShow:(CVPixelBufferRef)pixels;
- (void)_finchShowNothing;
@end
