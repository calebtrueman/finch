/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * An item's own time and its interstitial events, laid out one after the other. As on macOS over a plain film, where the
 * events have their places but don't play: while it plays the time goes from the end of one part of the item to the start of
 * the next, and only a seek stops inside an event. An event takes the duration it was planned to have (none if it wasn't).
 */
#import "AVFInterstitials.h"

@interface AVPlayerItemSegment () {
@public
    AVPlayerItemSegmentType _type;
    CMTimeMapping _mapping;
    NSArray<NSValue *> *_loaded;
    AVPlayerInterstitialEvent *_event;
}
@end

@implementation AVPlayerItemSegment
- (instancetype)_initFinch { return [super init]; }
- (AVPlayerItemSegmentType)segmentType { return _type; }
- (CMTimeMapping)timeMapping { return _mapping; }
- (NSArray<NSValue *> *)loadedTimeRanges { return _loaded; }
- (NSDate *)startDate { return nil; } /* (a film has no dates) */
- (AVPlayerInterstitialEvent *)interstitialEvent { return _event; }
@end

static AVPlayerItemSegment *
segment(AVPlayerItemSegmentType type, CMTimeRange source, CMTimeRange target, AVPlayerInterstitialEvent *event)
{
    AVPlayerItemSegment *s = [[AVPlayerItemSegment alloc] _initFinch];
    s->_type = type;
    s->_mapping = CMTimeMappingMake(source, target);
    s->_loaded = event ? @[] : @[ [NSValue valueWithCMTimeRange:target] ]; /* (a film that is ready is all there) */
    s->_event = event;
    return s;
}

/* The segments of an item with its schedule. */
static NSArray<AVPlayerItemSegment *> *
lay_out(CMTime duration, NSArray<AVPlayerInterstitialEvent *> *schedule)
{
    NSMutableArray<AVPlayerItemSegment *> *segments = [NSMutableArray array];
    NSMutableArray<AVPlayerInterstitialEvent *> *events = [NSMutableArray array];
    NSMapTable *starts = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsObjectPointerPersonality valueOptions:0]; /* (two may be equal) */
    for (AVPlayerInterstitialEvent *e in schedule) {
        CMTime at = [e.cue isEqual:AVPlayerInterstitialEventJoinCue] ? kCMTimeZero : [e.cue isEqual:AVPlayerInterstitialEventLeaveCue] ? duration : e.time;
        if (!CMTIME_IS_NUMERIC(at) || CMTimeCompare(at, duration) > 0) /* (dates are for items that have them) */
            continue;
        [starts setObject:[NSValue valueWithCMTime:CMTimeMaximum(at, kCMTimeZero)] forKey:e];
        [events addObject:e];
    }
    [events sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(AVPlayerInterstitialEvent *a, AVPlayerInterstitialEvent *b) {
        return (NSComparisonResult)CMTimeCompare([[starts objectForKey:a] CMTimeValue], [[starts objectForKey:b] CMTimeValue]);
    }];
    __block CMTime primary = kCMTimeZero, total = kCMTimeZero; /* where the item goes on, and where in the timeline */
    void (^play)(CMTime) = ^(CMTime until) {
        if (CMTimeCompare(until, primary) <= 0)
            return;
        CMTime length = CMTimeSubtract(until, primary);
        [segments addObject:segment(AVPlayerItemSegmentTypePrimary, CMTimeRangeMake(primary, length), CMTimeRangeMake(total, length), nil)];
        total = CMTimeAdd(total, length);
        primary = until;
    };
    for (NSUInteger i = 0; i < events.count; i++) {
        AVPlayerInterstitialEvent *e = events[i];
        CMTime at = [[starts objectForKey:e] CMTimeValue], length = e.plannedDuration, from = kCMTimeZero;
        play(at);
        if (!CMTIME_IS_NUMERIC(length) || CMTimeCompare(length, kCMTimeZero) < 0)
            length = kCMTimeZero;
        if (CMTIME_IS_NUMERIC(e.playoutLimit) && CMTimeCompare(e.playoutLimit, kCMTimeZero) >= 0)
            length = CMTimeMinimum(length, e.playoutLimit);
        CMTime resumes = CMTimeAdd(at, CMTIME_IS_NUMERIC(e.resumptionOffset) ? CMTimeMaximum(e.resumptionOffset, kCMTimeZero) : length);
        if (CMTimeCompare(primary, at) > 0) /* (the one before covers this one's start) */
            from = CMTimeSubtract(primary, at);
        CMTime shown = length;
        if (i + 1 < events.count) { /* the next one cuts this one short, if that lasts past its start */
            CMTime next = [[starts objectForKey:events[i + 1]] CMTimeValue];
            if (CMTimeCompare(next, at) > 0 && CMTimeCompare(next, resumes) < 0)
                shown = CMTimeMinimum(shown, CMTimeSubtract(next, at));
        }
        BOOL fills = e.timelineOccupancy == AVPlayerInterstitialEventTimelineOccupancyFill;
        [segments addObject:segment(AVPlayerItemSegmentTypeInterstitial, CMTimeRangeMake(from, shown), CMTimeRangeMake(total, fills ? shown : kCMTimeZero), e)];
        if (fills)
            total = CMTimeAdd(total, shown);
        primary = resumes;
    }
    play(duration);
    return segments;
}

static CMTime
end_of(NSArray<AVPlayerItemSegment *> *segments)
{
    return segments.count ? CMTimeRangeGetEnd(segments.lastObject->_mapping.target) : kCMTimeInvalid;
}

/* The one a time of the timeline is in, or NSNotFound. */
static NSUInteger
index_at(NSArray<AVPlayerItemSegment *> *segments, CMTime time)
{
    for (NSUInteger i = 0; i < segments.count; i++)
        if (CMTimeRangeContainsTime(segments[i]->_mapping.target, time))
            return i;
    return NSNotFound;
}

/* The part of the item that one of its times is in: past the last one's end that one, between two (an event skips the rest) the next. */
static NSUInteger
primary_index_at(NSArray<AVPlayerItemSegment *> *segments, CMTime time)
{
    NSUInteger last = NSNotFound;
    for (NSUInteger i = 0; i < segments.count; i++) {
        if (segments[i]->_type != AVPlayerItemSegmentTypePrimary)
            continue;
        last = i;
        if (CMTimeCompare(time, CMTimeRangeGetEnd(segments[i]->_mapping.source)) < 0)
            break;
    }
    return last;
}

static CMTime
from_primary(NSArray<AVPlayerItemSegment *> *segments, CMTime time)
{
    NSUInteger i = primary_index_at(segments, time);
    if (i == NSNotFound)
        return segments.count ? kCMTimeZero : time;
    CMTimeMapping m = segments[i]->_mapping;
    CMTime offset = CMTimeClampToRange(time, m.source);
    return CMTimeAdd(m.target.start, CMTimeSubtract(offset, m.source.start));
}

@implementation AVPlayerItemIntegratedTimelineSnapshot {
@public
    NSArray<AVPlayerItemSegment *> *_segments;
    NSUInteger _current;
    CMTime _now;
}
- (instancetype)_initFinch { return [super init]; }
- (CMTime)duration { return end_of(_segments); }
- (AVPlayerItemSegment *)currentSegment { return _current < _segments.count ? _segments[_current] : nil; }
- (NSArray<AVPlayerItemSegment *> *)segments { return _segments; }
- (CMTime)currentTime { return _now; }
- (NSDate *)currentDate { return nil; }
- (void)mapTime:(CMTime)time toSegment:(AVPlayerItemSegment **)segment atSegmentOffset:(CMTime *)offset
{
    NSUInteger i = CMTIME_IS_NUMERIC(time) ? index_at(_segments, time) : NSNotFound;
    if (segment)
        *segment = i == NSNotFound ? nil : _segments[i];
    if (offset)
        *offset = i == NSNotFound ? kCMTimeInvalid : CMTimeSubtract(time, _segments[i]->_mapping.target.start);
}
@end

#pragma mark - The timeline

@interface AVFTimelineObserver : NSObject <AVPlayerItemIntegratedTimelineObserver> {
@public
    dispatch_queue_t queue;
    double (^next)(double, BOOL);
    void (^block)(CMTime);
    BOOL jumps;                            /* told of these, too */
    dispatch_block_t gone;                 /* told once the event isn't in the timeline any more */
    AVPlayerInterstitialEvent *event;
    __weak AVPlayer *player;
    id told;                               /* the player's observer */
}
@end
@implementation AVFTimelineObserver
- (void)leave
{
    if (told)
        [player removeTimeObserver:told];
    told = nil;
}
- (void)join:(AVPlayer *)other
{
    [self leave];
    player = other;
    if (other && next)
        told = [other _finchObserveTimes:next jumps:jumps queue:queue usingBlock:block];
}
@end

@interface AVPlayerItemIntegratedTimeline ()
@property (atomic, copy) NSArray<AVPlayerItemSegment *> *_finchSegments;
@end

@implementation AVPlayerItemIntegratedTimeline {
    __weak AVPlayerItem *_item;
    NSMutableArray<AVFTimelineObserver *> *_observers;
    AVFTimelineObserver *_follower;        /* follows which segment is the current one */
    NSUInteger _current;
    CMTime _held;                          /* the time sought to inside an event, or invalid */
    BOOL _seeking;                         /* the item's seek is this one's own */
}

- (instancetype)_initWithFinchItem:(AVPlayerItem *)item
{
    if ((self = [super init])) {
        _item = item;
        _observers = [NSMutableArray array];
        _held = kCMTimeInvalid;
        self._finchSegments = item.status == AVPlayerItemStatusReadyToPlay ? lay_out(item.duration, item._finchSchedule) : @[];
        __weak AVPlayerItemIntegratedTimeline *weakSelf = self;
        _follower = [AVFTimelineObserver new];
        _follower->queue = dispatch_get_main_queue();
        _follower->jumps = YES;
        _follower->block = ^(CMTime t) { [weakSelf _finchFollow]; };
        _follower->next = ^double(double after, BOOL forward) { /* (the ends of the item's parts) */
            double found = forward ? INFINITY : -INFINITY;
            for (AVPlayerItemSegment *s in weakSelf._finchSegments) {
                double at = CMTimeGetSeconds(CMTimeRangeGetEnd(s->_mapping.source));
                if (s->_type == AVPlayerItemSegmentTypePrimary && (forward ? at > after + 1e-7 && at < found : at < after - 1e-7 && at > found))
                    found = at;
            }
            return found;
        };
        [self _finchCurrentIn:self._finchSegments index:&_current];
        [_follower join:[item _finchPlayer]];
    }
    return self;
}

- (void)dealloc
{
    [_follower leave];
    [_observers makeObjectsPerformSelector:@selector(leave)];
}

- (CMTime)_finchCurrentIn:(NSArray<AVPlayerItemSegment *> *)segments index:(NSUInteger *)index
{
    CMTime now, held;
    @synchronized(self) {
        held = _held;
    }
    AVPlayerItem *item = _item;
    if (!segments.count) {
        *index = NSNotFound;
        return kCMTimeInvalid;
    }
    if (CMTIME_IS_VALID(held) && [item _finchPlayer].rate == 0) {
        *index = index_at(segments, held);
        if (*index == NSNotFound)
            *index = segments.count - 1;
        return held;
    }
    now = item.currentTime;
    *index = primary_index_at(segments, now);
    if (*index == NSNotFound)
        *index = 0;
    return from_primary(segments, now);
}

- (void)_finchTell:(NSString *)reason
{
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:AVPlayerIntegratedTimelineSnapshotsOutOfSyncNotification object:self
                                                        userInfo:@{AVPlayerIntegratedTimelineSnapshotsOutOfSyncReasonKey : reason}];
    });
}

- (void)_finchFollow
{
    NSUInteger now;
    [self _finchCurrentIn:self._finchSegments index:&now];
    @synchronized(self) {
        if (now == _current)
            return;
        _current = now;
    }
    [self _finchTell:AVPlayerIntegratedTimelineSnapshotsOutOfSyncReasonCurrentSegmentChanged];
}

- (void)_finchLayOut
{
    AVPlayerItem *item = _item;
    if (item.status != AVPlayerItemStatusReadyToPlay)
        return;
    NSArray *before = self._finchSegments, *after = lay_out(item.duration, item._finchSchedule);
    if (before.count == 1 && after.count == 1) /* (none of the events has a place in it) */
        return;
    NSUInteger now;
    NSMutableArray<AVFTimelineObserver *> *lost = [NSMutableArray array];
    self._finchSegments = after;
    @synchronized(self) {
        _held = kCMTimeInvalid;
        for (AVFTimelineObserver *o in _observers)
            if (o->event && ![[after valueForKey:@"interstitialEvent"] containsObject:o->event])
                [lost addObject:o];
        [_observers removeObjectsInArray:lost];
    }
    [self _finchCurrentIn:after index:&now];
    @synchronized(self) {
        _current = now;
    }
    for (AVFTimelineObserver *o in lost) {
        [o leave];
        dispatch_async(o->queue, o->gone);
    }
    [[item _finchPlayer] _finchAwaitObservers];
    [self _finchTell:AVPlayerIntegratedTimelineSnapshotsOutOfSyncReasonSegmentsChanged];
}

- (void)_finchPlayerChanged
{
    AVPlayer *player = [_item _finchPlayer];
    [_follower join:player];
    NSArray *all;
    @synchronized(self) {
        all = [_observers copy];
    }
    for (AVFTimelineObserver *o in all)
        [o join:player];
}

- (void)_finchJumped
{
    @synchronized(self) {
        if (_seeking)
            return;
        _held = kCMTimeInvalid;
    }
    [self _finchFollow];
}

- (AVPlayerItemIntegratedTimelineSnapshot *)currentSnapshot
{
    AVPlayerItemIntegratedTimelineSnapshot *s = [[AVPlayerItemIntegratedTimelineSnapshot alloc] _initFinch];
    s->_segments = self._finchSegments;
    s->_now = [self _finchCurrentIn:s->_segments index:&s->_current];
    return s;
}

- (CMTime)currentTime
{
    NSUInteger index;
    return [self _finchCurrentIn:self._finchSegments index:&index];
}

- (NSDate *)currentDate { return nil; }

- (void)seekToTime:(CMTime)time toleranceBefore:(CMTime)before toleranceAfter:(CMTime)after completionHandler:(void (^)(BOOL))handler
{
    AVPlayerItem *item = _item;
    NSArray<AVPlayerItemSegment *> *segments = self._finchSegments;
    if (!item || !CMTIME_IS_NUMERIC(time)) {
        if (handler)
            dispatch_async(dispatch_get_main_queue(), ^{ handler(item != nil); });
        return;
    }
    CMTime inItem = time, held = kCMTimeInvalid;
    if (segments.count) {
        time = CMTimeMaximum(CMTimeMinimum(time, end_of(segments)), kCMTimeZero);
        NSUInteger i = index_at(segments, time);
        if (i == NSNotFound) /* (the end) */
            i = segments.count - 1;
        CMTimeMapping m = segments[i]->_mapping;
        if (segments[i]->_type == AVPlayerItemSegmentTypePrimary)
            inItem = CMTimeAdd(m.source.start, CMTimeSubtract(time, m.target.start));
        else {
            held = time;
            inItem = kCMTimeZero; /* where the part before it ends */
            for (NSUInteger k = 0; k < i; k++)
                if (segments[k]->_type == AVPlayerItemSegmentTypePrimary)
                    inItem = CMTimeRangeGetEnd(segments[k]->_mapping.source);
        }
    }
    @synchronized(self) {
        _held = held;
        _seeking = YES;
    }
    [item seekToTime:inItem toleranceBefore:before toleranceAfter:after completionHandler:handler];
    @synchronized(self) {
        _seeking = NO;
    }
    [self _finchFollow];
}

/* (without dates every one is past the end) */
- (void)seekToDate:(NSDate *)date completionHandler:(void (^)(BOOL))handler
{
    [self seekToTime:end_of(self._finchSegments) toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero completionHandler:handler];
}

- (id<AVPlayerItemIntegratedTimelineObserver>)_finchAdd:(AVFTimelineObserver *)o
{
    @synchronized(self) {
        [_observers addObject:o];
    }
    [o join:[_item _finchPlayer]];
    return o;
}

- (id<AVPlayerItemIntegratedTimelineObserver>)addPeriodicTimeObserverForInterval:(CMTime)interval queue:(dispatch_queue_t)queue usingBlock:(void (^)(CMTime))block
{
    __weak AVPlayerItemIntegratedTimeline *weakSelf = self;
    AVFTimelineObserver *o = [AVFTimelineObserver new];
    o->queue = queue ?: dispatch_get_main_queue();
    o->jumps = YES;
    o->block = ^(CMTime t) {
        AVPlayerItemIntegratedTimeline *s = weakSelf;
        if (s)
            block(from_primary(s._finchSegments, t));
    };
    double step = CMTIME_IS_NUMERIC(interval) ? CMTimeGetSeconds(interval) : 0;
    if (step > 0)
        o->next = ^double(double after, BOOL forward) { /* the interval's multiples in the timeline, as times of the item */
            NSArray<AVPlayerItemSegment *> *segments = weakSelf._finchSegments;
            double found = forward ? INFINITY : -INFINITY;
            for (AVPlayerItemSegment *s in segments) {
                if (s->_type != AVPlayerItemSegmentTypePrimary)
                    continue;
                double from = CMTimeGetSeconds(s->_mapping.source.start), length = CMTimeGetSeconds(s->_mapping.source.duration);
                double shift = CMTimeGetSeconds(s->_mapping.target.start) - from;
                double at = (forward ? fmax(after, from - 1e-6) : fmin(after, from + length + 1e-6)) + shift;
                double t = step * (forward ? floor(at / step + 1e-7) + 1 : ceil(at / step - 1e-7) - 1) - shift;
                if (t < from - 2e-6 || t > from + length + 2e-6 || (forward ? t <= after + 1e-7 || t >= found : t >= after - 1e-7 || t <= found))
                    continue;
                found = t;
            }
            return found;
        };
    return [self _finchAdd:o];
}

- (id<AVPlayerItemIntegratedTimelineObserver>)addBoundaryTimeObserverForSegment:(AVPlayerItemSegment *)segment offsetsIntoSegment:(NSArray *)offsets
                                                                          queue:(dispatch_queue_t)queue usingBlock:(void (^)(BOOL))block
{
    AVFTimelineObserver *o = [AVFTimelineObserver new];
    o->queue = queue ?: dispatch_get_main_queue();
    if (segment.segmentType == AVPlayerItemSegmentTypeInterstitial) { /* (never played: only told if it goes) */
        o->event = segment.interstitialEvent;
        o->gone = ^{ block(NO); };
        return [self _finchAdd:o];
    }
    NSMutableArray<NSNumber *> *times = [NSMutableArray array];
    for (NSValue *v in offsets)
        [times addObject:@(CMTimeGetSeconds(CMTimeAdd(segment.timeMapping.source.start, v.CMTimeValue)))];
    o->next = ^double(double after, BOOL forward) {
        double found = forward ? INFINITY : -INFINITY;
        for (NSNumber *n in times)
            if (forward ? n.doubleValue > after + 1e-7 && n.doubleValue < found : n.doubleValue < after - 1e-7 && n.doubleValue > found)
                found = n.doubleValue;
        return found;
    };
    o->block = ^(CMTime t) { block(YES); };
    return [self _finchAdd:o];
}

- (void)removeTimeObserver:(id<AVPlayerItemIntegratedTimelineObserver>)observer
{
    @synchronized(self) {
        if (![_observers containsObject:(id)observer])
            return;
        [_observers removeObject:(id)observer];
    }
    [(AVFTimelineObserver *)observer leave];
}

@end
