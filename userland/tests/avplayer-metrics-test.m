/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What a player tells of its playing: metric events of a film in a file and of one from a server (this test's own, on the
 * loopback interface), which subscriptions get which, and their archives; the access log; the notifications of jumps in
 * time and of ends, in queues too; and a looper that goes on. The film has pictures only: nothing is heard. Compared with macOS.
 *
 * Not compared: macOS tells twice that a film is likely to keep up, and sends nil at the end; which of a seek's changes of
 * rate it tells while playing varies there; its request for a whole film, which it tells of in one run of eight; how often it announces a log entry; and the sizes of the films, which their encoders decide.
 */
#import <AVFoundation/AVFoundation.h>
#include <arpa/inet.h>
#include <dlfcn.h>
#include <netinet/in.h>
#include <sys/socket.h>

static void
run(double seconds)
{
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}

static NSURL *
film(void)
{
    NSURL *url = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-metrics-%d.mp4", getpid()]]];
    AVAssetWriter *writer = [AVAssetWriter assetWriterWithURL:url fileType:AVFileTypeMPEG4 error:NULL];
    AVAssetWriterInput *input = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo
        outputSettings:@{AVVideoCodecKey : AVVideoCodecTypeH264, AVVideoWidthKey : @64, AVVideoHeightKey : @64}];
    AVAssetWriterInputPixelBufferAdaptor *adaptor = [AVAssetWriterInputPixelBufferAdaptor assetWriterInputPixelBufferAdaptorWithAssetWriterInput:input sourcePixelBufferAttributes:nil];
    [writer addInput:input];
    [writer startWriting];
    [writer startSessionAtSourceTime:kCMTimeZero];
    for (int i = 0; i < 10; i++) {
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
    [writer endSessionAtSourceTime:CMTimeMake(1, 1)];
    __block BOOL done = NO;
    [writer finishWritingWithCompletionHandler:^{ done = YES; }];
    while (!done) run(0.01);
    return url;
}

#pragma mark A server of the film

static void
answer(int fd, NSData *film)
{
    char b[4096];
    size_t have = 0;
    ssize_t n;
    while ((n = read(fd, b + have, sizeof b - 1 - have)) > 0) {
        have += (size_t)n;
        b[have] = 0;
        if (!strstr(b, "\r\n\r\n"))
            continue;
        have = 0;
        long from = 0, to = -1;
        char *range = strcasestr(b, "\r\nrange: ");
        if (range)
            sscanf(range + 9, "bytes=%ld-%ld", &from, &to);
        if (to < 0 || to >= (long)film.length)
            to = (long)film.length - 1;
        NSData *d = strstr(b, "/film.mp4") ? [film subdataWithRange:NSMakeRange((NSUInteger)from, (NSUInteger)(to - from + 1))] : nil;
        NSString *head = d ? [NSString stringWithFormat:@"HTTP/1.1 206 Partial Content\r\nAccept-Ranges: bytes\r\nContent-Range: bytes %ld-%ld/%lu\r\n"
                              "Content-Type: video/mp4\r\nContent-Length: %lu\r\n\r\n", from, to, (unsigned long)film.length, (unsigned long)d.length]
                           : @"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n";
        write(fd, head.UTF8String, strlen(head.UTF8String));
        write(fd, d.bytes, d.length);
    }
    close(fd);
}

static int
serve(NSData *film)
{
    int s = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in a = {.sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    socklen_t size = sizeof a;
    if (bind(s, (struct sockaddr *)&a, size) || listen(s, 9) || getsockname(s, (struct sockaddr *)&a, &size))
        return 0;
    dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0);
    dispatch_async(q, ^{
        for (int fd; (fd = accept(s, NULL, NULL)) >= 0;)
            dispatch_async(q, ^{
                @autoreleasepool {
                    answer(fd, film);
                }
            });
    });
    return ntohs(a.sin_port);
}

#pragma mark Events

@interface Subscriber : NSObject <AVMetricEventStreamSubscriber> {
@public
    NSMutableArray<AVMetricEvent *> *all;
    BOOL seeking; /* leave out what varies */
}
@end

@implementation Subscriber
- (void)publisher:(id<AVMetricEventStreamPublisher>)publisher didReceiveEvent:(AVMetricEvent *)event
{
    if (!event || event.class == AVMetricMediaResourceRequestEvent.class || ([event isKindOfClass:AVMetricPlayerItemLikelyToKeepUpEvent.class] && [all.lastObject isKindOfClass:event.class]))
        return;
    [all addObject:event];
}
- (void)print
{
    for (AVMetricEvent *e in all) {
        BOOL rate = e.class == AVMetricPlayerItemRateChangeEvent.class;
        if (seeking && rate)
            continue;
        printf("    %s at %.1f, session %d, dated %d", NSStringFromClass(e.class).UTF8String + 8, CMTimeGetSeconds(e.mediaTime), e.sessionID != nil, fabs(e.date.timeIntervalSinceNow) < 20);
        if (rate)
            printf(" rate %g from %g variant %d", ((AVMetricPlayerItemRateChangeEvent *)e).rate, ((AVMetricPlayerItemRateChangeEvent *)e).previousRate, ((AVMetricPlayerItemRateChangeEvent *)e).variant != nil);
        else if (e.class == AVMetricPlayerItemSeekEvent.class)
            printf(" rate %g from %g", ((AVMetricPlayerItemSeekEvent *)e).rate, ((AVMetricPlayerItemSeekEvent *)e).previousRate);
        else if ([e isKindOfClass:AVMetricPlayerItemLikelyToKeepUpEvent.class]) {
            AVMetricPlayerItemLikelyToKeepUpEvent *l = (id)e;
            CMTimeRange r = l.loadedTimeRanges.firstObject.CMTimeRangeValue;
            printf(" took %d ranges %lu %.1f-%.1f", l.timeTaken >= 0 && l.timeTaken < 10, (unsigned long)l.loadedTimeRanges.count, CMTimeGetSeconds(r.start), CMTimeGetSeconds(CMTimeRangeGetEnd(r)));
        } else if ([e isKindOfClass:AVMetricPlayerItemPlaybackSummaryEvent.class]) {
            AVMetricPlayerItemPlaybackSummaryEvent *s = (id)e;
            printf(" error %d recovered %ld stalls %ld switches %ld recovering %g start %d rate %d %d", s.errorEvent != nil, (long)s.recoverableErrorCount, (long)s.stallCount,
                   (long)s.variantSwitchCount, s.timeSpentRecoveringFromStall, s.timeSpentInInitialStartup > 0,
                   s.timeWeightedAverageBitrate > 0, s.timeWeightedAverageBitrate == s.timeWeightedPeakBitrate);
        }
        puts("");
    }
    [all removeAllObjects];
}
@end

static AVMetricEventStream *
stream_to(Subscriber *__strong *subscriber)
{
    AVMetricEventStream *stream = [AVMetricEventStream eventStream];
    *subscriber = [Subscriber new];
    (*subscriber)->all = [NSMutableArray array];
    [stream setSubscriber:*subscriber queue:dispatch_get_main_queue()];
    return stream;
}

static void
ready(AVPlayerItem *item)
{
    for (int i = 0; i < 500 && item.status == AVPlayerItemStatusUnknown; i++)
        run(0.02);
    run(0.3);
}

static void
sought(AVPlayer *player, double time)
{
    [player seekToTime:CMTimeMakeWithSeconds(time, 600) toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
    run(0.3);
}

static NSString *
tenths(double v)
{
    return v < 0 ? @"-1" : [NSString stringWithFormat:@"%.1f", floor(v * 5 + 0.5) / 5]; /* (fifths) */
}

static void
print_log(const char *when, AVPlayerItem *item, NSURL *url, NSUInteger size)
{
    AVPlayerItemAccessLog *log = item.accessLog;
    printf("  log, %s: %d\n", when, log != nil);
    for (AVPlayerItemAccessLogEvent *e in log.events) {
        printf("    from %s watched %s downloaded %s requests %ld %ld bytes %d stalls %ld dropped %ld", tenths(e.playbackStartOffset).UTF8String, tenths(e.durationWatched).UTF8String,
               tenths(e.segmentsDownloadedDuration).UTF8String, (long)e.numberOfMediaRequests, (long)e.numberOfSegmentsDownloaded,
               e.numberOfBytesTransferred == (long long)size ? 1 : (int)e.numberOfBytesTransferred, (long)e.numberOfStalls, (long)e.numberOfDroppedVideoFrames);
        printf(" url %d server %s changes %ld session %d date %d observed %d indicated %d startup %s\n      others %g %g %g %g %ld %g %g %g %s %ld %g\n", [e.URI isEqualToString:url.absoluteString], e.serverAddress.UTF8String,
               (long)e.numberOfServerAddressChanges, [e.playbackSessionID isEqualToString:log.events[0].playbackSessionID], fabs(e.playbackStartDate.timeIntervalSinceNow) < 20,
               e.observedBitrate > 0, fabs(e.indicatedBitrate - size * 8.0) < 1, e.startupTime < 0 ? "unknown" : "known", e.transferDuration, e.indicatedAverageBitrate, e.averageVideoBitrate, e.averageAudioBitrate,
               (long)e.downloadOverdue, e.observedMaxBitrate, e.observedMinBitrate, e.observedBitrateStandardDeviation, e.playbackType.UTF8String, (long)e.mediaRequestsWWAN, e.switchBitrate);
    }
}

static int log_entries;

static void
plays(const char *name, NSURL *url, NSUInteger size)
{
    printf("== %s\n", name);
    AVPlayerItem *item = [AVPlayerItem playerItemWithURL:url];
    __block int jumps = 0, ends = 0;
    log_entries = 0;
    id a = [NSNotificationCenter.defaultCenter addObserverForName:AVPlayerItemTimeJumpedNotification object:item queue:nil usingBlock:^(NSNotification *n) { jumps++; }];
    id b = [NSNotificationCenter.defaultCenter addObserverForName:AVPlayerItemDidPlayToEndTimeNotification object:item queue:nil usingBlock:^(NSNotification *n) { ends++; }];
    id c = [NSNotificationCenter.defaultCenter addObserverForName:AVPlayerItemNewAccessLogEntryNotification object:item queue:nil usingBlock:^(NSNotification *n) { log_entries++; }];
    Subscriber *all, *rates, *seeks, *bases, *late;
    AVMetricEventStream *everything = stream_to(&all), *some = stream_to(&rates), *others = stream_to(&seeks), *base = stream_to(&bases), *after = stream_to(&late);
    [everything subscribeToAllMetricEvents];
    [some subscribeToMetricEvent:AVMetricPlayerItemRateChangeEvent.class];
    [others subscribeToMetricEvents:@[ AVMetricPlayerItemSeekEvent.class, AVMetricPlayerItemPlaybackSummaryEvent.class ]];
    [base subscribeToMetricEvent:AVMetricEvent.class];
    [after subscribeToAllMetricEvents];
    printf("  added %d %d %d %d\n", [everything addPublisher:item], [some addPublisher:item], [others addPublisher:item], [base addPublisher:item]);
    print_log("new", item, url, size);
    AVPlayer *player = [AVPlayer playerWithPlayerItem:item];
    player.muted = YES;
    ready(item);
    printf("  ready %ld, jumps %d\n", (long)item.status, jumps);
    [all print];
    [after addPublisher:item];
    print_log("ready", item, url, size);
    [player play];
    run(0.4);
    puts("  playing");
    [all print];
    AVPlayerItemAccessLog *before = item.accessLog;
    double watched = before.events.firstObject.durationWatched;
    player.rate = 0.5;
    run(0.4);
    printf("  a log stays as it was %d, a new one goes on %d, entries told %d\n", before.events.firstObject.durationWatched == watched,
           item.accessLog.events.firstObject.durationWatched > watched, log_entries > 0);
    player.rate = 0.5;
    [player pause];
    [player pause];
    run(0.2);
    puts("  slower, and paused");
    [all print];
    print_log("paused", item, url, size);
    jumps = 0;
    sought(player, 0.2);
    printf("  sought at rest, jumps %d\n", jumps);
    [all print];
    print_log("sought", item, url, size);
    [player play];
    run(0.3);
    jumps = 0;
    all->seeking = YES;
    sought(player, 0.6);
    printf("  sought playing, jumps %d\n", jumps);
    [all print];
    all->seeking = NO;
    run(1);
    printf("  at the end, ends %d\n", ends);
    [all print];
    print_log("ended", item, url, size);
    for (Subscriber *s in @[ rates, seeks, bases, late ]) {
        NSCountedSet<NSString *> *names = [NSCountedSet set];
        for (AVMetricEvent *e in s->all)
            [names addObject:NSStringFromClass(e.class)];
        printf("  one of the others heard:");
        for (NSString *k in [names.allObjects sortedArrayUsingSelector:@selector(compare:)])
            printf(" %s", k.UTF8String + 8);
        puts("");
    }
    [everything setSubscriber:late queue:dispatch_get_main_queue()];
    [late->all removeAllObjects];
    late->seeking = YES;
    [after setSubscriber:all queue:dispatch_get_main_queue()];
    sought(player, 0.4);
    puts("  another subscriber");
    [late print];
    [player replaceCurrentItemWithPlayerItem:nil];
    run(0.2);
    printf("  error log %d, entries when it's gone %lu\n", item.errorLog != nil, (unsigned long)item.accessLog.events.count);
    AVPlayerItemAccessLog *log = [item.accessLog copy];
    NSArray<NSString *> *lines = [[[NSString alloc] initWithData:log.extendedLogData ?: NSData.data encoding:log.extendedLogDataStringEncoding ?: NSUTF8StringEncoding] componentsSeparatedByString:@"\n"];
    printf("  copied %lu, encoding %lu, lines %lu\n", (unsigned long)log.events.count, (unsigned long)log.extendedLogDataStringEncoding, (unsigned long)lines.count);
    if (log)
        printf("  %s\n  %s\n  %lu fields\n", lines[0].UTF8String, lines[3].UTF8String, (unsigned long)[lines[4] componentsSeparatedByString:@" "].count);
    for (id o in @[ a, b, c ])
        [NSNotificationCenter.defaultCenter removeObserver:o];
}

static void
archives(NSURL *url)
{
    puts("== archives");
    AVPlayerItem *item = [AVPlayerItem playerItemWithURL:url];
    Subscriber *all;
    AVMetricEventStream *stream = stream_to(&all);
    [stream subscribeToAllMetricEvents];
    [stream addPublisher:item];
    AVPlayer *player = [AVPlayer playerWithPlayerItem:item];
    player.muted = YES;
    ready(item);
    sought(player, 0.5);
    [player play];
    run(1);
    for (AVMetricEvent *e in all->all) {
        NSError *error = nil;
        NSData *data = [NSKeyedArchiver archivedDataWithRootObject:e requiringSecureCoding:YES error:&error];
        AVMetricEvent *back = data ? [NSKeyedUnarchiver unarchivedObjectOfClass:AVMetricEvent.class fromData:data error:&error] : nil;
        printf("  %s %d %d %d", NSStringFromClass(e.class).UTF8String, back.class == e.class, [back.date isEqual:e.date], CMTimeCompare(back.mediaTime, e.mediaTime) == 0);
        if ([e isKindOfClass:AVMetricPlayerItemRateChangeEvent.class])
            printf(" %d", ((AVMetricPlayerItemRateChangeEvent *)back).rate == ((AVMetricPlayerItemRateChangeEvent *)e).rate);
        if ([e isKindOfClass:AVMetricPlayerItemPlaybackSummaryEvent.class])
            printf(" %d", ((AVMetricPlayerItemPlaybackSummaryEvent *)back).timeWeightedAverageBitrate == ((AVMetricPlayerItemPlaybackSummaryEvent *)e).timeWeightedAverageBitrate);
        printf(" %s\n", error.description.UTF8String);
    }
    for (Class c in @[ AVMetricErrorEvent.class, AVMetricMediaResourceRequestEvent.class, AVMetricHLSPlaylistRequestEvent.class, AVMetricHLSMediaSegmentRequestEvent.class,
                       AVMetricPlayerItemInitialLikelyToKeepUpEvent.class, AVMetricPlayerItemStallEvent.class, AVMetricPlayerItemVariantSwitchEvent.class, AVMetricPlayerItemVariantSwitchStartEvent.class,
                       AVMetricDownloadSummaryEvent.class, AVMetricMediaRendition.class ])
        printf("  %s: %s, %d\n", NSStringFromClass(c).UTF8String, NSStringFromClass([c superclass]).UTF8String, [c supportsSecureCoding]);
}

static void
queues(NSURL *url)
{
    puts("== a queue");
    AVPlayerItem *first = [AVPlayerItem playerItemWithURL:url], *second = [AVPlayerItem playerItemWithURL:url];
    AVQueuePlayer *queue = [AVQueuePlayer queuePlayerWithItems:@[ first, second ]];
    queue.muted = YES;
    id o = [NSNotificationCenter.defaultCenter addObserverForName:AVPlayerItemDidPlayToEndTimeNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
        printf("  the end of the %s: it's current %d, items %lu, rate %g, time %.1f\n", n.object == first ? "first" : "second", queue.currentItem == n.object, (unsigned long)queue.items.count, queue.rate,
               CMTimeGetSeconds(queue.currentTime));
    }];
    ready(first);
    [queue play];
    run(3);
    printf("  then item %d, rate %g, status %ld %s\n", queue.currentItem != nil, queue.rate, (long)queue.timeControlStatus, queue.reasonForWaitingToPlay.UTF8String);
    [NSNotificationCenter.defaultCenter removeObserver:o];
    puts("== a loop");
    AVQueuePlayer *around = [AVQueuePlayer queuePlayerWithItems:@[]];
    around.muted = YES;
    AVPlayerLooper *looper = [AVPlayerLooper playerLooperWithPlayer:around templateItem:[AVPlayerItem playerItemWithURL:url]];
    around.rate = 2;
    for (int i = 0; i < 150 && looper.loopCount < 5; i++)
        run(0.1);
    printf("  went round five times %d, still playing %d\n", looper.loopCount >= 5, around.rate == 2 && around.currentItem != nil);
    [looper disableLooping];
    [around removeAllItems];
}

int
main(void)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        Dl_info info;
        dladdr((__bridge void *)AVMetricEventStream.class, &info);
        printf("AVFoundation: %s\n", info.dli_fname);
        NSURL *url = film();
        NSData *data = [NSData dataWithContentsOfURL:url];
        int port = serve(data);
        plays("from a file", url, data.length);
        plays("from a server", [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/film.mp4", port]], data.length);
        archives(url);
        queues(url);
        [NSFileManager.defaultManager removeItemAtURL:url error:NULL];
    }
    return 0;
}
