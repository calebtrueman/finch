/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * High-Efficiency AAC through the sample buffer sound renderer, into a private server that writes a file: its packets
 * are described as their core, at half the rate, and must be heard with the replicated half of the spectrum too. What is
 * heard is measured against the same file decoded whole.
 */
#include <mach/mach.h>
#include <servers/bootstrap.h>
#include "audiocodec-he.h"
#include "audioserver.h"
#import <AVFoundation/AVFoundation.h>

static CMSampleBufferRef
next_buffer(AVAssetReaderTrackOutput *o) CF_RETURNS_RETAINED
{
    return [o copyNextSampleBuffer];
}

static AVAssetReaderTrackOutput *
output(NSString *path, NSDictionary *settings, AVAssetReader **keep)
{
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:path] options:nil];
    AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:NULL];
    AVAssetReaderTrackOutput *o = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:asset.tracks.firstObject outputSettings:settings];
    [reader addOutput:o];
    [reader startReading];
    *keep = reader;
    return o;
}

/* How strong a channel is between two frequencies, over some frames. */
static double
band(const float *p, size_t from, size_t frames, int channel, double low, double high, double rate)
{
    double sum = 0;
    for (double f = low; f < high; f += 25)
        sum += pow(tone(p + 2 * from, frames, 2, channel, f, rate), 2);
    return sqrt(sum);
}

int
main(void)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IONBF, 0);
        audio_server_start();
        static const struct { const char *name; const short *packed; size_t count; } files[] = {
            {"version 1", wide_m4a, sizeof wide_m4a / sizeof *wide_m4a}, {"version 2", parametric_m4a, sizeof parametric_m4a / sizeof *parametric_m4a}};
        (void)mono_aac;
        for (int i = 0; i < 2; i++) {
            NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-he-%d.m4a", getpid()]];
            NSMutableData *file = [NSMutableData data];
            for (size_t k = 0; k < files[i].count; k++) {
                if (files[i].packed[k] < 0)
                    file.length += (NSUInteger)files[i].packed[++k];
                else
                    [file appendBytes:&(uint8_t){(uint8_t)files[i].packed[k]} length:1];
            }
            [file writeToFile:path atomically:NO];
            NSDictionary *pcm = @{ AVFormatIDKey : @(kAudioFormatLinearPCM), AVLinearPCMBitDepthKey : @32, AVLinearPCMIsFloatKey : @YES,
                                   AVLinearPCMIsNonInterleaved : @NO, AVLinearPCMIsBigEndianKey : @NO, AVSampleRateKey : @44100, AVNumberOfChannelsKey : @2 };
            AVAssetReader *keep;
            AVAssetReaderTrackOutput *o = output(path, pcm, &keep);
            NSMutableData *whole = [NSMutableData data];
            for (CMSampleBufferRef s; (s = next_buffer(o)); CFRelease(s)) {
                CMBlockBufferRef b = CMSampleBufferGetDataBuffer(s);
                size_t n = CMBlockBufferGetDataLength(b), at = whole.length;
                whole.length += n;
                CMBlockBufferCopyDataBytes(b, 0, n, (char *)whole.mutableBytes + at);
            }

            AVSampleBufferAudioRenderer *r = [AVSampleBufferAudioRenderer new];
            AVSampleBufferRenderSynchronizer *y = [AVSampleBufferRenderSynchronizer new];
            y.delaysRateChangeUntilHasSufficientMediaData = NO;
            [y addRenderer:r];
            o = output(path, nil, &keep);
            double stored = 0;
            for (CMSampleBufferRef s; (s = next_buffer(o)); CFRelease(s)) {
                stored = stored ?: CMAudioFormatDescriptionGetStreamBasicDescription(CMSampleBufferGetFormatDescription(s))->mSampleRate;
                [r enqueueSampleBuffer:s];
            }
            size_t before = 0;
            free(audio_played(&before, NULL));
            [y setRate:1 time:CMTimeMake(-3, 10)]; /* (so that it is ready when the sound begins) */
            double lasts = (double)whole.length / 8 / 44100;
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:lasts + 1]];
            y.rate = 0;
            audio_settle();
            size_t frames = 0, from, to, wholeFrom, wholeTo;
            double rate = 0;
            float *all = audio_played(&frames, &rate), *heard = all + 2 * before;
            const float *sent = whole.bytes;
            sounding(heard, frames - before, 2, &from, &to);
            sounding(sent, whole.length / 8, 2, &wholeFrom, &wholeTo);
            double length = (to - from) / rate, wanted = (wholeTo - wholeFrom) / 44100.;
            fprintf(stderr, "%s: %.3f s of %.3f, gap %zu\n", files[i].name, length, wanted, longest_gap(heard, from, to, 2));
            printf("%s: described at %g Hz, status %ld, the right length %d\n", files[i].name, stored, (long)r.status, fabs(length - wanted) < 0.02);
            for (int channel = 0; channel < 2; channel++)
                for (int k = 0; k < 2; k++) {
                    double low = k ? 12000 : 200, high = k ? 15000 : 10000;
                    double h = band(heard, from + (size_t)(0.05 * rate), (size_t)(0.3 * rate), channel, low, high, rate);
                    double w = band(sent, wholeFrom + (size_t)(0.05 * 44100), (size_t)(0.3 * 44100), channel, low, high, 44100);
                    fprintf(stderr, "  channel %d, %g to %g Hz: %.5f of %.5f\n", channel, low, high, h, w);
                    printf("  channel %d, %g to %g Hz: there %d, as strong %d\n", channel, low, high, w > 1e-4, fabs(20 * log10(h / w)) < 1);
                }
            free(all);
            unlink(path.fileSystemRepresentation);
        }
    }
    return 0;
}
