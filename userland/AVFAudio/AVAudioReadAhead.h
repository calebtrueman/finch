/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The files a player plays, read before they are heard: the thread that renders never waits for a disk. */
#import <AVFAudio/AVFAudio.h>

/* A stretch of a file. What renders it is one thread at a time. */
@interface FinchFileStretch : NSObject {
@public
    AVAudioFrameCount frames;
    BOOL wants; /* there is something for the reader to do since this was last NO (who renders sets both) */
}
/* Frames from one on, into a buffer of silence at an offset. How many there were: fewer when reading is behind, and
   wait has them read now instead, by whoever asks. What a file doesn't have is silence. */
- (AVAudioFrameCount)copy:(AVAudioFrameCount)count from:(AVAudioFrameCount)at into:(AVAudioPCMBuffer *)out offset:(AVAudioFrameCount)offset wait:(BOOL)wait;
/* It won't be asked for more. (The file is closed on the thread that reads.) */
- (void)finish;
@end

/* Reads for a player, on a queue of its own. */
@interface FinchFileReader : NSObject
- (FinchFileStretch *)stretchOf:(AVAudioFile *)file from:(AVAudioFramePosition)start frames:(AVAudioFrameCount)frames;
/* Waits until the start of what comes next is there. */
- (void)prepare;
/* Goes on reading; neither waits nor allocates. */
- (void)wake;
@end
