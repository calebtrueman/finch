/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Compare the sample-buffer synchronizer's real CoreMedia timebase behavior. */
#import <AVFoundation/AVFoundation.h>
#import <Foundation/Foundation.h>

static NSString *
time_text(CMTime time)
{
    if (!CMTIME_IS_NUMERIC(time))
        return @"invalid";
    time = CMTimeConvertScale(time, 600, kCMTimeRoundingMethod_RoundHalfAwayFromZero);
    return [NSString stringWithFormat:@"%lld/%d", time.value, time.timescale];
}

static NSMutableArray<NSString *> *told;

static void
say(const char *what)
{
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.15]];
    printf("%s: %s\n", what, [told componentsJoinedByString:@" "].UTF8String);
    [told removeAllObjects];
}

/* Observers are told in tenths, and only that they were when the moment isn't exact. */
static void
observers(AVSampleBufferRenderSynchronizer *y)
{
    told = [NSMutableArray array];
    NSMutableArray *times = [NSMutableArray array];
    for (NSNumber *n in @[ @0, @1, @1.2 ])
        [times addObject:[NSValue valueWithCMTime:CMTimeMakeWithSeconds(n.doubleValue, 1000)]];
    __block int crossed = 0;
    [y setRate:0 time:kCMTimeZero];
    id boundary = [y addBoundaryTimeObserverForTimes:times queue:nil usingBlock:^{ [told addObject:@(++crossed).stringValue]; }];
    say("boundaries, standing on one");
    [y setRate:0 time:CMTimeMake(1, 1)];
    say("a jump to one");
    [y setRate:1 time:CMTimeMake(1, 1)];
    y.rate = 0;
    say("played from one");
    for (int i = 0; i < 2; i++) {
        [y setRate:1 time:CMTimeMake(9, 10)];
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.5]];
        y.rate = 0;
        say("played over two");
    }
    [y setRate:0 time:CMTimeMake(5, 1)];
    say("jumped over all");
    [y removeTimeObserver:boundary];
    @try {
        [y removeTimeObserver:boundary];
    } @catch (NSException *e) {
        printf("removed again: %s\n", e.name.UTF8String);
    }

    id hourly = [y addPeriodicTimeObserverForInterval:CMTimeMake(3600, 1) queue:nil usingBlock:^(CMTime t) { [told addObject:[NSString stringWithFormat:@"%.1f", CMTimeGetSeconds(t)]]; }];
    say("hourly");
    [y setRate:0 time:CMTimeMake(2, 1)];
    say("a jump");
    [y setRate:0 time:CMTimeMake(2, 1)];
    say("the same again");
    y.rate = 1;
    say("starts");
    y.rate = 0;
    say("stops");
    y.rate = 0;
    say("stops again");
    [y setRate:1 time:CMTimeMake(7, 1)];
    say("jumps and starts");
    [y setRate:0 time:CMTimeMake(3, 1)];
    say("jumps and stops");
    [y removeTimeObserver:hourly];

    __block int tenths = 0;
    id often = [y addPeriodicTimeObserverForInterval:CMTimeMake(1, 10) queue:nil usingBlock:^(CMTime t) { tenths++; }];
    [y setRate:1 time:CMTimeMakeWithSeconds(2.05, 1000)];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]];
    y.rate = 0;
    [y removeTimeObserver:often];
    printf("ten a second: %d\n", tenths > 8 && tenths < 16);

    CMTime odd[] = {kCMTimeInvalid, kCMTimeIndefinite, kCMTimePositiveInfinity, CMTimeMake(-1, 1), kCMTimeZero};
    for (int i = 0; i < 5; i++) {
        BOOL takes = YES, takesPeriod = YES;
        @try {
            [y removeTimeObserver:[y addBoundaryTimeObserverForTimes:@[ [NSValue valueWithCMTime:odd[i]] ] queue:nil usingBlock:^{}]];
        } @catch (NSException *e) {
            takes = NO;
        }
        @try {
            [y removeTimeObserver:[y addPeriodicTimeObserverForInterval:odd[i] queue:nil usingBlock:^(CMTime t) {}]];
        } @catch (NSException *e) {
            takesPeriod = NO;
        }
        printf("odd time %d: boundary %d period %d\n", i, takes, takesPeriod);
    }
}

int
main(void)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IONBF, 0);
        AVSampleBufferRenderSynchronizer *synchronizer = [[AVSampleBufferRenderSynchronizer alloc] init];
        puts("AVSampleBufferRenderSynchronizer timebase checks");
        printf("initial timebase %d rate %.2f time %s delayed %d\n", synchronizer.timebase != NULL,
               synchronizer.rate, time_text(synchronizer.currentTime).UTF8String,
               synchronizer.delaysRateChangeUntilHasSufficientMediaData);
        [synchronizer setRate:0 time:CMTimeMake(5, 1)];
        synchronizer.delaysRateChangeUntilHasSufficientMediaData = NO;
        printf("stopped time %s rate %.2f delayed %d\n", time_text(synchronizer.currentTime).UTF8String,
               synchronizer.rate, synchronizer.delaysRateChangeUntilHasSufficientMediaData);
        observers(synchronizer);
    }
    return 0;
}
