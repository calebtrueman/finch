/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Interstitial events: what is to play in the middle of an item, and the monitors and controllers of a player's schedule.
 * A schedule belongs to its primary item and goes when that leaves the player; the monitors of a player show its current
 * item's. As on macOS, events play only over HTTP Live Streaming, which Finch has none of: for the films it plays there is
 * never a current event, and the schedule shows in the item's integrated timeline (AVPlayerItemIntegratedTimeline.m).
 */
#import "AVFInterstitials.h"
#import <objc/runtime.h>

/* (the initialisers chain as Apple's headers allow, not as they mark them) */
#pragma clang diagnostic ignored "-Wobjc-designated-initializers"

@implementation AVPlayerInterstitialEvent {
    __weak AVPlayerItem *_primaryItem;
    NSString *_identifier;
    CMTime _time, _resumptionOffset, _playoutLimit, _plannedDuration;
    NSDate *_date;
    NSArray<AVPlayerItem *> *_templateItems;
    AVPlayerInterstitialEventRestrictions _restrictions;
    BOOL _alignsStartWithPrimarySegmentBoundary, _alignsResumptionWithPrimarySegmentBoundary, _willPlayOnce, _supplementsPrimaryContent, _contentMayVary;
    AVPlayerInterstitialEventCue _cue;
    NSDictionary *_userDefinedAttributes;
    AVPlayerInterstitialEventTimelineOccupancy _timelineOccupancy;
    CMTimeRange _skipControlTimeRange;
    NSString *_skipControlLocalizedLabelBundleKey;
}

@synthesize primaryItem = _primaryItem, identifier = _identifier, time = _time, resumptionOffset = _resumptionOffset, playoutLimit = _playoutLimit;
@synthesize date = _date, restrictions = _restrictions, cue = _cue, timelineOccupancy = _timelineOccupancy;
@synthesize alignsStartWithPrimarySegmentBoundary = _alignsStartWithPrimarySegmentBoundary, willPlayOnce = _willPlayOnce;
@synthesize alignsResumptionWithPrimarySegmentBoundary = _alignsResumptionWithPrimarySegmentBoundary, contentMayVary = _contentMayVary;
@synthesize supplementsPrimaryContent = _supplementsPrimaryContent, userDefinedAttributes = _userDefinedAttributes, skipControlTimeRange = _skipControlTimeRange;
@synthesize skipControlLocalizedLabelBundleKey = _skipControlLocalizedLabelBundleKey;

/* (the setters are a category's, which can't be synthesized) */
#define SETS(TYPE, SETTER, VARIABLE) \
    - (void)SETTER:(TYPE)value { VARIABLE = value; }
SETS(AVPlayerItem *, setPrimaryItem, _primaryItem)
SETS(CMTime, setTime, _time)
SETS(CMTime, setResumptionOffset, _resumptionOffset)
SETS(CMTime, setPlayoutLimit, _playoutLimit)
SETS(CMTime, setPlannedDuration, _plannedDuration)
SETS(AVPlayerInterstitialEventRestrictions, setRestrictions, _restrictions)
SETS(AVPlayerInterstitialEventCue, setCue, _cue)
SETS(AVPlayerInterstitialEventTimelineOccupancy, setTimelineOccupancy, _timelineOccupancy)
SETS(CMTimeRange, setSkipControlTimeRange, _skipControlTimeRange)
SETS(BOOL, setAlignsStartWithPrimarySegmentBoundary, _alignsStartWithPrimarySegmentBoundary)
SETS(BOOL, setAlignsResumptionWithPrimarySegmentBoundary, _alignsResumptionWithPrimarySegmentBoundary)
SETS(BOOL, setWillPlayOnce, _willPlayOnce)
SETS(BOOL, setSupplementsPrimaryContent, _supplementsPrimaryContent)
SETS(BOOL, setContentMayVary, _contentMayVary)
- (CMTime)plannedDuration { return _plannedDuration; }
- (void)setIdentifier:(NSString *)identifier { _identifier = [identifier copy]; }
- (void)setDate:(NSDate *)date { _date = [date copy]; }
- (void)setUserDefinedAttributes:(NSDictionary *)attributes { _userDefinedAttributes = [attributes copy] ?: @{}; }
- (void)setSkipControlLocalizedLabelBundleKey:(NSString *)key { _skipControlLocalizedLabelBundleKey = [key copy]; }

- (instancetype)_initWithFinchItem:(AVPlayerItem *)item identifier:(NSString *)identifier time:(CMTime)time date:(NSDate *)date
{
    if (!date && !CMTIME_IS_NUMERIC(time))
        [NSException raise:NSInvalidArgumentException
                    format:@"*** -[AVPlayerInterstitialEvent initWithPrimaryItem:time:date:] invalid parameter not satisfying: date != nil || CMTIME_IS_NUMERIC(time)"];
    if ((self = [super init])) {
        _primaryItem = item;
        _identifier = [identifier copy] ?: NSUUID.UUID.UUIDString;
        _time = date ? kCMTimeInvalid : time;
        _date = [date copy];
        _templateItems = @[];
        _userDefinedAttributes = @{};
        _cue = AVPlayerInterstitialEventNoCue;
        _resumptionOffset = _playoutLimit = _plannedDuration = kCMTimeInvalid;
        _skipControlTimeRange = kCMTimeRangeInvalid;
        _contentMayVary = YES;
    }
    return self;
}

- (instancetype)_finchWithItems:(NSArray<AVPlayerItem *> *)items restrictions:(AVPlayerInterstitialEventRestrictions)restrictions
               resumptionOffset:(CMTime)offset playoutLimit:(CMTime)limit attributes:(NSDictionary *)attributes
{
    self.templateItems = items;
    _restrictions = restrictions;
    _resumptionOffset = offset;
    _playoutLimit = limit;
    _userDefinedAttributes = [attributes copy] ?: @{};
    return self;
}

+ (instancetype)interstitialEventWithPrimaryItem:(AVPlayerItem *)primaryItem identifier:(NSString *)identifier time:(CMTime)time
                                   templateItems:(NSArray<AVPlayerItem *> *)templateItems restrictions:(AVPlayerInterstitialEventRestrictions)restrictions
                                resumptionOffset:(CMTime)resumptionOffset playoutLimit:(CMTime)playoutLimit userDefinedAttributes:(NSDictionary *)attributes
{
    return [[[self alloc] _initWithFinchItem:primaryItem identifier:identifier time:time date:nil]
        _finchWithItems:templateItems restrictions:restrictions resumptionOffset:resumptionOffset playoutLimit:playoutLimit attributes:attributes];
}

+ (instancetype)interstitialEventWithPrimaryItem:(AVPlayerItem *)primaryItem identifier:(NSString *)identifier date:(NSDate *)date
                                   templateItems:(NSArray<AVPlayerItem *> *)templateItems restrictions:(AVPlayerInterstitialEventRestrictions)restrictions
                                resumptionOffset:(CMTime)resumptionOffset playoutLimit:(CMTime)playoutLimit userDefinedAttributes:(NSDictionary *)attributes
{
    return [[[self alloc] _initWithFinchItem:primaryItem identifier:identifier time:kCMTimeInvalid date:date]
        _finchWithItems:templateItems restrictions:restrictions resumptionOffset:resumptionOffset playoutLimit:playoutLimit attributes:attributes];
}

+ (instancetype)interstitialEventWithPrimaryItem:(AVPlayerItem *)primaryItem time:(CMTime)time
{
    return [[self alloc] _initWithFinchItem:primaryItem identifier:nil time:time date:nil];
}

+ (instancetype)interstitialEventWithPrimaryItem:(AVPlayerItem *)primaryItem date:(NSDate *)date
{
    return [[self alloc] _initWithFinchItem:primaryItem identifier:nil time:kCMTimeInvalid date:date];
}

/* (the templates are copies: an item can be in one player only) */
- (NSArray<AVPlayerItem *> *)templateItems { return _templateItems; }
- (void)setTemplateItems:(NSArray<AVPlayerItem *> *)items { _templateItems = [[NSArray alloc] initWithArray:items ?: @[] copyItems:YES]; }

- (NSDictionary *)assetListResponse { return nil; } /* (a playlist's) */
- (NSString *)scheduleIdentifier { return nil; }

- (id)copyWithZone:(NSZone *)zone
{
    AVPlayerInterstitialEvent *c = [[self.class allocWithZone:zone] init];
    c->_primaryItem = _primaryItem;
    c->_identifier = _identifier;
    c->_time = _time;
    c->_date = _date;
    c->_templateItems = _templateItems;
    c->_restrictions = _restrictions;
    c->_resumptionOffset = _resumptionOffset;
    c->_playoutLimit = _playoutLimit;
    c->_plannedDuration = _plannedDuration;
    c->_alignsStartWithPrimarySegmentBoundary = _alignsStartWithPrimarySegmentBoundary;
    c->_alignsResumptionWithPrimarySegmentBoundary = _alignsResumptionWithPrimarySegmentBoundary;
    c->_willPlayOnce = _willPlayOnce;
    c->_supplementsPrimaryContent = _supplementsPrimaryContent;
    c->_contentMayVary = _contentMayVary;
    c->_cue = _cue;
    c->_userDefinedAttributes = _userDefinedAttributes;
    c->_timelineOccupancy = _timelineOccupancy;
    c->_skipControlTimeRange = _skipControlTimeRange;
    c->_skipControlLocalizedLabelBundleKey = _skipControlLocalizedLabelBundleKey;
    return c;
}

/* (which event it is, not how it plays) */
- (BOOL)isEqual:(id)object
{
    if (object == self)
        return YES;
    AVPlayerInterstitialEvent *o = object;
    AVPlayerItem *mine = _primaryItem;
    if (![object isKindOfClass:AVPlayerInterstitialEvent.class] || !mine || o->_primaryItem != mine || o->_templateItems.count != _templateItems.count)
        return NO;
    for (NSUInteger i = 0; i < _templateItems.count; i++)
        if (![_templateItems[i].asset isEqual:o->_templateItems[i].asset])
            return NO;
    return (o->_identifier == _identifier || [o->_identifier isEqual:_identifier]) && (o->_date == _date || [o->_date isEqual:_date]) &&
           CMTIME_IS_VALID(_time) == CMTIME_IS_VALID(o->_time) && (!CMTIME_IS_VALID(_time) || CMTimeCompare(_time, o->_time) == 0);
}
- (NSUInteger)hash { return _identifier.hash; }

@end

#pragma mark - Monitors

static char monitors_key, interstitial_player_key;

/* A player's, weakly. */
static NSHashTable *
monitors_of(AVPlayer *player)
{
    NSHashTable *all;
    @synchronized(player) {
        all = objc_getAssociatedObject(player, &monitors_key);
        if (!all) {
            all = [NSHashTable weakObjectsHashTable];
            objc_setAssociatedObject(player, &monitors_key, all, OBJC_ASSOCIATION_RETAIN);
        }
    }
    return all;
}

void
AVFTellInterstitialMonitors(AVPlayer *player)
{
    if (!player)
        return;
    NSArray *all;
    @synchronized(player) {
        all = monitors_of(player).allObjects;
    }
    for (AVPlayerInterstitialEventMonitor *m in all)
        [NSNotificationCenter.defaultCenter postNotificationName:AVPlayerInterstitialEventMonitorEventsDidChangeNotification object:m];
}

@implementation AVPlayerInterstitialEventMonitor {
    __weak AVPlayer *_primaryPlayer;
    AVQueuePlayer *_interstitialPlayer;
}

@synthesize primaryPlayer = _primaryPlayer, interstitialPlayer = _interstitialPlayer;

+ (instancetype)interstitialEventMonitorWithPrimaryPlayer:(AVPlayer *)primaryPlayer { return [[self alloc] initWithPrimaryPlayer:primaryPlayer]; }

- (instancetype)initWithPrimaryPlayer:(AVPlayer *)primaryPlayer
{
    if (!primaryPlayer)
        [NSException raise:NSObjectNotAvailableException format:@"*** -[AVPlayerInterstitialEventMonitor initWithPrimaryPlayer:] Could not obtain the interstitial player."];
    if ((self = [super init])) {
        _primaryPlayer = primaryPlayer;
        NSHashTable *all = monitors_of(primaryPlayer);
        @synchronized(primaryPlayer) {
            [all addObject:self];
            _interstitialPlayer = objc_getAssociatedObject(primaryPlayer, &interstitial_player_key);
            if (!_interstitialPlayer) { /* (all its monitors have the same one) */
                _interstitialPlayer = [AVQueuePlayer queuePlayerWithItems:@[]];
                objc_setAssociatedObject(primaryPlayer, &interstitial_player_key, _interstitialPlayer, OBJC_ASSOCIATION_RETAIN);
            }
        }
    }
    return self;
}

- (NSArray<AVPlayerInterstitialEvent *> *)events
{
    return [[NSArray alloc] initWithArray:_primaryPlayer.currentItem._finchSchedule ?: @[] copyItems:YES];
}

- (AVPlayerInterstitialEvent *)currentEvent { return nil; } /* (see above) */
- (AVPlayerInterstitialEventSkippableEventState)currentEventSkippableState { return AVPlayerInterstitialEventSkippableEventStateNotSkippable; }
- (NSString *)currentEventSkipControlLabel { return nil; }

@end

@implementation AVPlayerInterstitialEventController {
    NSBundle *_localizedStringsBundle;
    NSString *_localizedStringsTableName;
}

@synthesize localizedStringsBundle = _localizedStringsBundle, localizedStringsTableName = _localizedStringsTableName;
@dynamic events;

+ (instancetype)interstitialEventControllerWithPrimaryPlayer:(AVPlayer *)primaryPlayer { return [[self alloc] initWithPrimaryPlayer:primaryPlayer]; }
- (instancetype)initWithPrimaryPlayer:(AVPlayer *)primaryPlayer { return [super initWithPrimaryPlayer:primaryPlayer]; }

/* Each item named gets its events; without any, the current one loses those it had. */
- (void)setEvents:(NSArray<AVPlayerInterstitialEvent *> *)events
{
    AVPlayer *player = self.primaryPlayer;
    AVPlayerItem *current = player.currentItem;
    NSMapTable<AVPlayerItem *, NSMutableArray *> *schedules = [NSMapTable strongToStrongObjectsMapTable];
    if (!events.count && current._finchSchedule.count)
        [schedules setObject:[NSMutableArray array] forKey:current];
    for (AVPlayerInterstitialEvent *e in events) {
        AVPlayerItem *item = e.primaryItem;
        if (!item)
            continue;
        if (![schedules objectForKey:item])
            [schedules setObject:[NSMutableArray array] forKey:item];
        [[schedules objectForKey:item] addObject:[e copy]];
    }
    for (AVPlayerItem *item in schedules)
        item._finchSchedule = [schedules objectForKey:item];
    if (current && [schedules objectForKey:current])
        AVFTellInterstitialMonitors(player);
}

/* (there's no current event to leave) */
- (void)cancelCurrentEventWithResumptionOffset:(CMTime)resumptionOffset {}
- (void)skipCurrentEvent {}

@end
