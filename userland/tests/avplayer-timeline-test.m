/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Interstitial events, the schedules of players, and the integrated timelines that lay both out: over a film in a file, where
 * events have their places but aren't played, as on macOS. The film has pictures only: nothing is heard. Compared with macOS.
 *
 * Not compared: which thread is told, and how often (macOS tells of a change of segment a time more when playing or when the
 * first event comes); an event with the identifier and time of the one before it (macOS keeps the old one's plans); how
 * macOS has loaded the items of an event at the end; observers that were taken away, which macOS goes on
 * telling; and the first multiple of an interval after an event, which macOS may tell late.
 */
#import <AVFoundation/AVFoundation.h>
#include <dlfcn.h>

#pragma clang diagnostic ignored "-Wunguarded-availability-new" /* (some of it is new in 26.4) */

#define T(seconds) CMTimeMakeWithSeconds(seconds, 600)
static AVPlayerItem *item;
static NSURL *url;

static void
run(double seconds)
{
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}

static const char *
tm(CMTime t)
{
    return CMTIME_IS_NUMERIC(t) ? [NSString stringWithFormat:@"%.2f", CMTimeGetSeconds(t)].UTF8String
        : CMTIME_IS_INVALID(t) ? "invalid" : CMTIME_IS_INDEFINITE(t) ? "indefinite" : "infinite";
}

static NSURL *
film(void)
{
    NSURL *url = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-timeline-%d.mp4", getpid()]]];
    AVAssetWriter *writer = [AVAssetWriter assetWriterWithURL:url fileType:AVFileTypeMPEG4 error:NULL];
    AVAssetWriterInput *input = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo
        outputSettings:@{AVVideoCodecKey : AVVideoCodecTypeH264, AVVideoWidthKey : @64, AVVideoHeightKey : @64}];
    AVAssetWriterInputPixelBufferAdaptor *adaptor = [AVAssetWriterInputPixelBufferAdaptor assetWriterInputPixelBufferAdaptorWithAssetWriterInput:input sourcePixelBufferAttributes:nil];
    [writer addInput:input];
    [writer startWriting];
    [writer startSessionAtSourceTime:kCMTimeZero];
    for (int i = 0; i < 20; i++) {
        CVPixelBufferRef buffer = NULL;
        CVPixelBufferCreate(NULL, 64, 64, kCVPixelFormatType_32BGRA, NULL, &buffer);
        CVPixelBufferLockBaseAddress(buffer, 0);
        memset(CVPixelBufferGetBaseAddress(buffer), i * 10, 64 * CVPixelBufferGetBytesPerRow(buffer));
        CVPixelBufferUnlockBaseAddress(buffer, 0);
        while (!input.readyForMoreMediaData) run(0.005);
        [adaptor appendPixelBuffer:buffer withPresentationTime:CMTimeMake(i, 10)];
        CVPixelBufferRelease(buffer);
    }
    [input markAsFinished];
    [writer endSessionAtSourceTime:CMTimeMake(2, 1)];
    __block BOOL done = NO;
    [writer finishWritingWithCompletionHandler:^{ done = YES; }];
    while (!done) run(0.01);
    return url;
}

#pragma mark Events

static void
print_event(const char *what, AVPlayerInterstitialEvent *e)
{
    printf("%s: %s item %d time %s date %s templates %lu restrictions %lu resumes %s limit %s aligns %d %d cue %s once %d attributes %lu\n", what,
           e.identifier.length == 36 ? "UUID" : e.identifier.UTF8String, e.primaryItem == item, tm(e.time), e.date.description.UTF8String, (unsigned long)e.templateItems.count,
           (unsigned long)e.restrictions, tm(e.resumptionOffset), tm(e.playoutLimit), e.alignsStartWithPrimarySegmentBoundary, e.alignsResumptionWithPrimarySegmentBoundary, e.cue.UTF8String,
           e.willPlayOnce, (unsigned long)e.userDefinedAttributes.count);
    printf("  list %d schedule %d occupies %ld supplements %d varies %d planned %s skip %s %s label %s\n", e.assetListResponse != nil, e.scheduleIdentifier != nil, (long)e.timelineOccupancy,
           e.supplementsPrimaryContent, e.contentMayVary, tm(e.plannedDuration), tm(e.skipControlTimeRange.start), tm(e.skipControlTimeRange.duration), e.skipControlLocalizedLabelBundleKey.UTF8String);
}

static AVPlayerInterstitialEvent *
event(AVPlayerItem *i, NSString *identifier, double at)
{
    return [AVPlayerInterstitialEvent interstitialEventWithPrimaryItem:i identifier:identifier time:T(at) templateItems:@[ [AVPlayerItem playerItemWithURL:url] ] restrictions:0
                                                      resumptionOffset:kCMTimeZero playoutLimit:kCMTimeInvalid userDefinedAttributes:nil];
}

static void
events(void)
{
    AVPlayerItem *ad = [AVPlayerItem playerItemWithURL:url];
    print_event("by time", [AVPlayerInterstitialEvent interstitialEventWithPrimaryItem:item time:T(1)]);
    print_event("by date", [AVPlayerInterstitialEvent interstitialEventWithPrimaryItem:item date:[NSDate dateWithTimeIntervalSince1970:0]]);
    AVPlayerInterstitialEvent *(^whole)(void) = ^{
        return [AVPlayerInterstitialEvent interstitialEventWithPrimaryItem:item identifier:@"x" time:T(1) templateItems:@[ ad ] restrictions:AVPlayerInterstitialEventRestrictionRequiresPlaybackAtPreferredRateForAdvancement
                                                          resumptionOffset:T(.5) playoutLimit:T(1) userDefinedAttributes:@{@"X-A" : @1}];
    };
    AVPlayerInterstitialEvent *e = whole();
    print_event("whole", e);
    printf("the template itself %d, its film %d\n", e.templateItems[0] == ad, e.templateItems[0].asset == ad.asset);
    e.date = [NSDate dateWithTimeIntervalSince1970:0];
    e.time = T(2);
    print_event("both", e);
    e.date = nil;
    e.cue = AVPlayerInterstitialEventJoinCue;
    e.skipControlTimeRange = CMTimeRangeMake(T(0), T(1));
    e.skipControlLocalizedLabelBundleKey = @"k";
    e.plannedDuration = T(3);
    e.timelineOccupancy = AVPlayerInterstitialEventTimelineOccupancyFill;
    e.supplementsPrimaryContent = e.willPlayOnce = e.alignsStartWithPrimarySegmentBoundary = e.alignsResumptionWithPrimarySegmentBoundary = YES;
    e.contentMayVary = NO;
    AVPlayerInterstitialEvent *copy = [e copy];
    print_event("copy", copy);
    printf("the same %d, equal %d\n", copy == e, [copy isEqual:e]);
#define EQUAL(CHANGE) { AVPlayerInterstitialEvent *c = whole(); c.CHANGE; printf("  equal with another %s: %d\n", #CHANGE, [c isEqual:whole()]); }
    EQUAL(identifier = @"y") EQUAL(time = T(3)) EQUAL(date = NSDate.date) EQUAL(templateItems = @[]) EQUAL(restrictions = 0) EQUAL(resumptionOffset = T(1)) EQUAL(playoutLimit = T(2))
    EQUAL(cue = AVPlayerInterstitialEventLeaveCue) EQUAL(plannedDuration = T(1)) EQUAL(primaryItem = ad)
#define THROWS(CALL) @try { CALL; puts("nothing thrown"); } @catch (NSException *x) { printf("%s: %s\n", x.name.UTF8String, x.reason.UTF8String); }
    THROWS([AVPlayerInterstitialEvent interstitialEventWithPrimaryItem:item time:kCMTimeIndefinite])
    AVPlayer *no = nil;
    THROWS([AVPlayerInterstitialEventMonitor interstitialEventMonitorWithPrimaryPlayer:no])
}

#pragma mark Schedules

static int changes;

static void
print_schedule(const char *what, AVPlayerInterstitialEventMonitor *m)
{
    run(0.2);
    printf("%s:", what);
    for (AVPlayerInterstitialEvent *e in m.events)
        printf(" %s at %s", e.identifier.length == 36 ? "UUID" : e.identifier.UTF8String, tm(e.time));
    printf("; told %d\n", changes > 0);
    changes = 0;
}

static void
schedules(void)
{
    AVPlayer *player = [AVPlayer playerWithPlayerItem:item];
    player.muted = YES;
    AVPlayerInterstitialEventMonitor *m = [AVPlayerInterstitialEventMonitor interstitialEventMonitorWithPrimaryPlayer:player];
    AVPlayerInterstitialEventController *c = [AVPlayerInterstitialEventController interstitialEventControllerWithPrimaryPlayer:player];
    id o = [NSNotificationCenter.defaultCenter addObserverForName:AVPlayerInterstitialEventMonitorEventsDidChangeNotification object:m queue:nil usingBlock:^(NSNotification *n) { changes++; }];
    printf("one interstitial player %d, of the player %d, plays %d, current %d, skippable %ld, label %d\n", m.interstitialPlayer == c.interstitialPlayer, m.primaryPlayer == player,
           m.interstitialPlayer.currentItem != nil, m.currentEvent != nil, (long)m.currentEventSkippableState, m.currentEventSkipControlLabel != nil);
    printf("the item handles them %d, has a template %d, an event %d\n", item.automaticallyHandlesInterstitialEvents, item.templatePlayerItem != nil, item.interstitialEventIdentifier != nil);
    print_schedule("at first", m);
    AVPlayerInterstitialEvent *e = event(item, @"one", 1);
    c.events = @[ e ];
    print_schedule("one", m);
    printf("a copy %d, equal %d\n", m.events[0] != e, [m.events[0] isEqual:e]);
    e.time = T(1.5);
    print_schedule("changed since", m);
    c.events = @[ event(item, @"c", 1.5), event(item, @"a", .5), event(item, @"b", 1) ];
    print_schedule("three", m);
    c.events = @[ event(item, @"past", 9) ];
    print_schedule("past the end", m);
    AVPlayerItem *other = [AVPlayerItem playerItemWithURL:url];
    c.events = @[ event(other, @"other", 1) ];
    print_schedule("another item's", m);
    [player replaceCurrentItemWithPlayerItem:other];
    print_schedule("that item", m);
    [player replaceCurrentItemWithPlayerItem:item];
    print_schedule("the first again", m);
    c.events = @[ event(item, @"i", 1) ];
    print_schedule("again", m);
    item.automaticallyHandlesInterstitialEvents = NO;
    print_schedule("not handled", m);
    item.automaticallyHandlesInterstitialEvents = YES;
    [c cancelCurrentEventWithResumptionOffset:kCMTimeZero];
    [c skipCurrentEvent];
    print_schedule("without one to cancel", m);
    c.events = nil;
    print_schedule("none", m);
    AVPlayerInterstitialEventController *second = [AVPlayerInterstitialEventController interstitialEventControllerWithPrimaryPlayer:player];
    c.events = @[ event(item, @"mine", 1) ];
    second.events = @[ event(item, @"theirs", .5) ];
    print_schedule("of two controllers", m);
    c.events = nil;
    print_schedule("gone", m);
    [NSNotificationCenter.defaultCenter removeObserver:o];
    [player replaceCurrentItemWithPlayerItem:nil];
}

#pragma mark Timelines

static void
print_timeline(const char *what, AVPlayerItemIntegratedTimeline *t)
{
    AVPlayerItemIntegratedTimelineSnapshot *s = t.currentSnapshot;
    printf("%s: at %s (%s) of %s, date %d, segment %ld\n", what, tm(t.currentTime), tm(s.currentTime), tm(s.duration), t.currentDate != nil || s.currentDate != nil,
           s.currentSegment ? (long)[s.segments indexOfObjectIdenticalTo:s.currentSegment] : -1);
    for (AVPlayerItemSegment *g in s.segments) {
        CMTimeMapping m = g.timeMapping;
        printf("  %s %s for %s is at %s for %s, loaded", g.segmentType ? g.interstitialEvent.identifier.UTF8String : "the film", tm(m.source.start), tm(m.source.duration), tm(m.target.start), tm(m.target.duration));
        for (NSValue *r in g.loadedTimeRanges)
            printf(" %s for %s", tm(r.CMTimeRangeValue.start), tm(r.CMTimeRangeValue.duration));
        puts(g.startDate ? " dated" : "");
    }
}

static int identifiers;

/* An event that takes a time planned (if it is), with what comes after it. */
static AVPlayerInterstitialEvent *
planned(double at, BOOL fills, double length, CMTime resumes, CMTime limit)
{
    AVPlayerInterstitialEvent *e = event(item, [NSString stringWithFormat:@"e%d", ++identifiers], at);
    e.timelineOccupancy = fills ? AVPlayerInterstitialEventTimelineOccupancyFill : AVPlayerInterstitialEventTimelineOccupancySinglePoint;
    if (length >= 0)
        e.plannedDuration = T(length);
    e.resumptionOffset = resumes;
    e.playoutLimit = limit;
    return e;
}

static NSMutableString *ticks;

static void
timelines(void)
{
    item = [AVPlayerItem playerItemWithURL:url];
    AVPlayerItemIntegratedTimeline *t = item.integratedTimeline;
    printf("one timeline %d, before it's ready at %s, %d\n", t == item.integratedTimeline, tm(t.currentTime), t.currentSnapshot.currentSegment != nil);
    __block int laid_out = 0, moved = 0;
    id o = [NSNotificationCenter.defaultCenter addObserverForName:AVPlayerIntegratedTimelineSnapshotsOutOfSyncNotification object:t queue:nil usingBlock:^(NSNotification *n) {
        NSString *why = n.userInfo[AVPlayerIntegratedTimelineSnapshotsOutOfSyncReasonKey];
        laid_out += [why isEqual:AVPlayerIntegratedTimelineSnapshotsOutOfSyncReasonSegmentsChanged];
        moved += [why isEqual:AVPlayerIntegratedTimelineSnapshotsOutOfSyncReasonCurrentSegmentChanged];
    }];
    AVPlayer *player = [AVPlayer playerWithPlayerItem:item];
    player.muted = YES;
    AVPlayerInterstitialEventController *c = [AVPlayerInterstitialEventController interstitialEventControllerWithPrimaryPlayer:player];
    for (int i = 0; i < 500 && item.status == AVPlayerItemStatusUnknown; i++)
        run(0.02);
    run(0.4);
    print_timeline("ready", t);
    printf("told %d\n", laid_out > 0);
    const CMTime Z = kCMTimeZero, N = kCMTimeInvalid, I = kCMTimeIndefinite;
#define LAYS(...) laid_out = 0; c.events = @[ __VA_ARGS__ ]; run(0.3); print_timeline(#__VA_ARGS__, t); printf("told %d\n", laid_out > 0);
    LAYS(planned(1, YES, .5, I, N))
    LAYS(planned(1, YES, .5, N, N))
    LAYS(planned(1, YES, .5, T(.25), N))
    LAYS(planned(1, YES, -1, Z, N))
    LAYS(planned(1, YES, 3, Z, T(1)))
    LAYS(planned(1, NO, 3, I, N))
    LAYS(planned(1, NO, 3, T(.5), N))
    LAYS(planned(1, YES, 1, T(-.5), N))
    LAYS(planned(1, YES, 5, I, N))
    LAYS(planned(0, YES, 1, Z, N))
    LAYS(planned(2, YES, 1, Z, N))
    LAYS(planned(-1, YES, 1, Z, N))
    LAYS(planned(1.5, YES, 1, Z, N), planned(.5, YES, 1, Z, N))
    LAYS(planned(1, YES, 1, Z, N), planned(1, YES, 1, Z, N))
    LAYS(planned(.5, YES, 1, T(1), N), planned(1, YES, 1, Z, N), planned(1.7, YES, 1, Z, N))
    LAYS(planned(.5, NO, 1, Z, N), planned(.5, YES, 1, I, N))
    AVPlayerInterstitialEvent *joins = planned(1, YES, 1, Z, N);
    joins.cue = AVPlayerInterstitialEventJoinCue;
    LAYS(joins)
    LAYS(planned(1, YES, 2, Z, N))
    AVPlayerItemIntegratedTimelineSnapshot *s = t.currentSnapshot;
    for (NSNumber *at in @[ @-1, @0, @.5, @1, @2.5, @3, @3.9, @4, @5 ]) {
        AVPlayerItemSegment *segment = nil;
        CMTime offset = kCMTimeInvalid;
        [s mapTime:T(at.doubleValue) toSegment:&segment atSegmentOffset:&offset];
        printf("%g is in %ld at %s\n", at.doubleValue, segment ? (long)[s.segments indexOfObjectIdenticalTo:segment] : -1, tm(offset));
    }
    for (NSNumber *at in @[ @.5, @1, @2, @2.9, @3, @3.5, @4, @9, @-1 ]) {
        __block int done = -1;
        moved = 0;
        [t seekToTime:T(at.doubleValue) toleranceBefore:Z toleranceAfter:Z completionHandler:^(BOOL f) { done = f; }];
        run(0.3);
        s = t.currentSnapshot;
        printf("sought %g: %d, at %s in %ld, the film at %s\n", at.doubleValue, done, tm(t.currentTime), (long)[s.segments indexOfObjectIdenticalTo:s.currentSegment], tm(player.currentTime));
    }
    __block int done = -1;
    [t seekToDate:NSDate.distantPast completionHandler:^(BOOL f) { done = f; }];
    run(0.3);
    printf("sought a date: %d, at %s\n", done, tm(t.currentTime));
    [player seekToTime:T(1) toleranceBefore:Z toleranceAfter:Z];
    run(0.3);
    printf("the player sought 1: at %s\n", tm(t.currentTime));
    [player seekToTime:T(.2) toleranceBefore:Z toleranceAfter:Z];
    run(0.3);
    ticks = [NSMutableString string];
    NSMutableString *bounds = [NSMutableString string];
    __block int inside = 0, gone = 0;
    s = t.currentSnapshot;
    id<AVPlayerItemIntegratedTimelineObserver> periodic = [t addPeriodicTimeObserverForInterval:T(.5) queue:nil usingBlock:^(CMTime now) {
        NSString *say = [NSString stringWithFormat:@" %.1f", CMTimeGetSeconds(now)];
        if (![ticks hasSuffix:say] && ![say isEqual:@" 1.0"] && ![say isEqual:@" 3.0"]) /* (told once or twice, there on either side of the event) */
            [ticks appendString:say];
    }];
    [t addBoundaryTimeObserverForSegment:s.segments[0] offsetsIntoSegment:@[ [NSValue valueWithCMTime:T(.7)] ] queue:nil usingBlock:^(BOOL f) { [bounds appendFormat:@" first %d", f]; }];
    [t addBoundaryTimeObserverForSegment:s.segments[2] offsetsIntoSegment:@[ [NSValue valueWithCMTime:T(.3)], [NSValue valueWithCMTime:T(.6)] ] queue:nil usingBlock:^(BOOL f) { [bounds appendFormat:@" last %d", f]; }];
    [t addBoundaryTimeObserverForSegment:s.segments[1] offsetsIntoSegment:@[ [NSValue valueWithCMTime:T(.3)] ] queue:nil usingBlock:^(BOOL f) { inside += f; gone += !f; }];
    printf("an observer %d\n", [periodic conformsToProtocol:@protocol(AVPlayerItemIntegratedTimelineObserver)]);
    moved = 0;
    [player play];
    run(2.4);
    printf("played:%s;%s; moved %d; inside %d gone %d\n", ticks.UTF8String, bounds.UTF8String, moved > 0, inside, gone);
    c.events = nil;
    run(0.4);
    print_timeline("without events", t);
    printf("inside %d gone %d\n", inside, gone);
    [player replaceCurrentItemWithPlayerItem:nil];
    run(0.2);
    print_timeline("without its player", t);
    [NSNotificationCenter.defaultCenter removeObserver:o];
}

int
main(void)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        Dl_info info;
        dladdr((__bridge void *)AVPlayerItemIntegratedTimeline.class, &info);
        printf("AVFoundation: %s\n", info.dli_fname);
        url = film();
        item = [AVPlayerItem playerItemWithURL:url];
        events();
        schedules();
        timelines();
        [NSFileManager.defaultManager removeItemAtURL:url error:NULL];
    }
    return 0;
}
