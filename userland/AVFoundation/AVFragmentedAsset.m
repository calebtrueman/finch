/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Movies that are being added to: AVFragmentedAsset and AVFragmentedMovie, and the minders that
 * look at their files every so often. When a file has changed it's read again, the asset and its
 * tracks take what it holds now, and what was asked for before is told of as changed.
 */
#import "AVFMovieInternal.h"
#include <sys/stat.h>

@interface AVFMinding : NSObject {
@public
    __weak AVFragmentedAssetMinder *minder;
    struct timespec changed;   /* the file, when it was last read */
    off_t size;
    BOOL seen;
    NSMutableArray<AVFMovie *> *before; /* the last few that were read: they may still be read from */
}
@end
@implementation AVFMinding
@end

/* What a minder asks of an asset. */
@protocol AVFMinded <AVFragmentMinding>
- (AVFMinding *)_finchMinding;
- (AVFMovie *)_finchMovie;
- (NSSet<NSString *> *)_finchLoadedKeys;
- (void)_finchReplaceMovie:(AVFMovie *)movie;
- (BOOL)_finchHasRead;
@end

@interface AVAssetTrack (Minding)
- (AVFTrack *)_finchTrack;
- (void)_finchTakeTrack:(AVFTrack *)track movie:(AVFMovie *)movie;
@end

@interface AVURLAsset (Minding)
+ (Class)_finchTrackClass;
- (AVFMovie *)_finchMovie;
- (NSSet<NSString *> *)_finchLoadedKeys;
- (void)_finchReplaceMovie:(AVFMovie *)movie;
- (BOOL)_finchHasRead;
@end

static void
tell(NSString *name, id object)
{
    [NSNotificationCenter.defaultCenter postNotificationName:name object:object];
}

/* The file as it is now, if it isn't as it was. */
static BOOL
file_changed(AVFMinding *m, NSURL *url, AVFMovie *read)
{
    struct stat s;
    if (stat(url.fileSystemRepresentation, &s))
        return NO;
    BOOL same = m->seen ? s.st_size == m->size && s.st_mtimespec.tv_sec == m->changed.tv_sec && s.st_mtimespec.tv_nsec == m->changed.tv_nsec
                        : read && s.st_size == (off_t)read->data.length;
    m->seen = YES;
    m->size = s.st_size;
    m->changed = s.st_mtimespec;
    return !same;
}

/* Reads a file again that has changed, and tells of it. */
static void
look_again(AVAsset<AVFMinded> *asset)
{
    if (!asset._finchHasRead) /* (nothing is known of it that could change) */
        return;
    AVFMinding *minding = asset._finchMinding;
    NSURL *url = [(AVURLAsset *)asset URL];
    AVFMovie *was = asset._finchMovie;
    if (!was || !file_changed(minding, url, was))
        return;
    NSData *data = [NSData dataWithContentsOfURL:url options:NSDataReadingMappedIfSafe error:NULL];
    AVFMovie *now = data ? [AVFMovie movieWithData:data URL:url error:NULL] : nil;
    if (!now) /* (it's being written) */
        return;
    NSSet<NSString *> *asked = asset._finchLoadedKeys;
    CMTime lasted = was.lasts;
    NSMutableDictionary<NSNumber *, AVFTrack *> *tracks = [NSMutableDictionary dictionary];
    for (AVFTrack *t in was->tracks)
        tracks[@(t->trackID)] = t;
    if (!minding->before)
        minding->before = [NSMutableArray array];
    [minding->before addObject:was];
    if (minding->before.count > 4)
        [minding->before removeObjectAtIndex:0];
    [asset _finchReplaceMovie:now];
    BOOL movie = [asset isKindOfClass:AVFragmentedMovie.class];
    if ([asked containsObject:@"tracks"])
        for (AVAssetTrack *track in asset.tracks) {
            AVFTrack *t = track._finchTrack, *old = tracks[@(t->trackID)];
            if (!old || (old->mediaDuration == t->mediaDuration && old->sampleCount == t->sampleCount && old->duration == t->duration))
                continue;
            tell(AVAssetTrackSegmentsDidChangeNotification, track);
            if (!movie)
                continue;
            tell(AVFragmentedMovieTrackTimeRangeDidChangeNotification, track);
            tell(AVFragmentedMovieTrackSegmentsDidChangeNotification, track);
        }
    if ([asked containsObject:@"duration"] && CMTimeCompare(lasted, now.lasts) != 0) {
        tell(AVAssetDurationDidChangeNotification, asset);
        if (movie)
            tell(AVFragmentedMovieDurationDidChangeNotification, asset);
    }
    if ([asked containsObject:@"canContainFragments"] && was->takesFragments && !now->takesFragments) {
        tell(AVAssetWasDefragmentedNotification, asset);
        if (movie)
            tell(AVFragmentedMovieWasDefragmentedNotification, asset);
    }
    if ([asked containsObject:@"containsFragments"] && !was->fragments != !now->fragments) {
        tell(AVAssetContainsFragmentsDidChangeNotification, asset);
        if (movie)
            tell(AVFragmentedMovieContainsMovieFragmentsDidChangeNotification, asset);
    }
}

#pragma mark - Assets

@implementation AVFragmentedAssetTrack
@end

@implementation AVFragmentedAsset {
    AVFMinding *_minding;
}

@dynamic tracks;

+ (instancetype)fragmentedAssetWithURL:(NSURL *)URL options:(NSDictionary<NSString *, id> *)options { return [[self alloc] initWithURL:URL options:options]; }
+ (Class)_finchTrackClass { return AVFragmentedAssetTrack.class; }

- (instancetype)initWithURL:(NSURL *)URL options:(NSDictionary<NSString *, id> *)options
{
    if ((self = [super initWithURL:URL options:options]))
        _minding = [AVFMinding new];
    return self;
}

- (AVFMinding *)_finchMinding { return _minding; }
- (BOOL)isAssociatedWithFragmentMinder { return _minding->minder != nil; }

#define SAME(name, argument) \
    - (NSArray *)name:(id)argument { return [super name:argument]; }
- (AVFragmentedAssetTrack *)trackWithTrackID:(CMPersistentTrackID)trackID { return (AVFragmentedAssetTrack *)[super trackWithTrackID:trackID]; }
SAME(tracksWithMediaType, mediaType)
SAME(tracksWithMediaCharacteristic, mediaCharacteristic)
- (void)loadTrackWithTrackID:(CMPersistentTrackID)trackID completionHandler:(void (^)(AVFragmentedAssetTrack *, NSError *))handler
{
    [super loadTrackWithTrackID:trackID completionHandler:(void (^)(AVAssetTrack *, NSError *))handler];
}
- (void)loadTracksWithMediaType:(AVMediaType)mediaType completionHandler:(void (^)(NSArray<AVFragmentedAssetTrack *> *, NSError *))handler
{
    [super loadTracksWithMediaType:mediaType completionHandler:(void (^)(NSArray<AVAssetTrack *> *, NSError *))handler];
}
- (void)loadTracksWithMediaCharacteristic:(AVMediaCharacteristic)characteristic
                        completionHandler:(void (^)(NSArray<AVFragmentedAssetTrack *> *, NSError *))handler
{
    [super loadTracksWithMediaCharacteristic:characteristic completionHandler:(void (^)(NSArray<AVAssetTrack *> *, NSError *))handler];
}

@end

#pragma mark - Movies

@implementation AVFragmentedMovieTrack
@end

@implementation AVFragmentedMovie {
    AVFMinding *_minding;
    NSMutableSet<NSString *> *_asked;
}

@dynamic tracks;

+ (Class)_finchTrackClass { return AVFragmentedMovieTrack.class; }

- (AVFMinding *)_finchMinding
{
    @synchronized(self) {
        if (!_minding)
            _minding = [AVFMinding new];
        return _minding;
    }
}
- (BOOL)isAssociatedWithFragmentMinder { return self._finchMinding->minder != nil; }
- (BOOL)_finchHasRead { return YES; }

- (void)_finchAsk:(NSString *)key
{
    @synchronized(self) {
        if (!_asked)
            _asked = [NSMutableSet set];
        [_asked addObject:key];
    }
}
- (NSSet<NSString *> *)_finchLoadedKeys
{
    @synchronized(self) {
        return [_asked copy] ?: [NSSet set];
    }
}

- (CMTime)duration { [self _finchAsk:@"duration"]; return [super duration]; }
- (NSArray *)tracks { [self _finchAsk:@"tracks"]; return [super tracks]; }
- (BOOL)canContainFragments { [self _finchAsk:@"canContainFragments"]; return [super canContainFragments]; }
- (BOOL)containsFragments { [self _finchAsk:@"containsFragments"]; return [super containsFragments]; }
- (BOOL)canContainMovieFragments { return self.canContainFragments; }
- (BOOL)containsMovieFragments { return self.containsFragments; }

- (void)_finchReplaceMovie:(AVFMovie *)movie
{
    @synchronized(self) {
        [self _finchTakeMovie:movie keeping:YES];
    }
}

- (AVFragmentedMovieTrack *)trackWithTrackID:(CMPersistentTrackID)trackID { return (AVFragmentedMovieTrack *)[super trackWithTrackID:trackID]; }
SAME(tracksWithMediaType, mediaType)
SAME(tracksWithMediaCharacteristic, mediaCharacteristic)
- (void)loadTrackWithTrackID:(CMPersistentTrackID)trackID completionHandler:(void (^)(AVFragmentedMovieTrack *, NSError *))handler
{
    [super loadTrackWithTrackID:trackID completionHandler:(void (^)(AVMovieTrack *, NSError *))handler];
}
- (void)loadTracksWithMediaType:(AVMediaType)mediaType completionHandler:(void (^)(NSArray<AVFragmentedMovieTrack *> *, NSError *))handler
{
    [super loadTracksWithMediaType:mediaType completionHandler:(void (^)(NSArray *, NSError *))handler];
}
- (void)loadTracksWithMediaCharacteristic:(AVMediaCharacteristic)characteristic
                        completionHandler:(void (^)(NSArray<AVFragmentedMovieTrack *> *, NSError *))handler
{
    [super loadTracksWithMediaCharacteristic:characteristic completionHandler:(void (^)(NSArray *, NSError *))handler];
}

@end

#pragma mark - Minders

@implementation AVFragmentedAssetMinder {
    NSMutableArray *_minded;
    NSTimeInterval _interval;
    dispatch_queue_t _queue;
    dispatch_source_t _timer;
}

+ (instancetype)fragmentedAssetMinderWithAsset:(AVAsset<AVFragmentMinding> *)asset mindingInterval:(NSTimeInterval)mindingInterval
{
    return [[self alloc] initWithAsset:asset mindingInterval:mindingInterval];
}

- (instancetype)init
{
    if ((self = [super init])) {
        _minded = [NSMutableArray array];
        _interval = 10;
        _queue = dispatch_queue_create("com.apple.avfoundation.fragmentminder", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (instancetype)initWithAsset:(AVAsset<AVFragmentMinding> *)asset mindingInterval:(NSTimeInterval)mindingInterval
{
    if ((self = [self init])) {
        _interval = MAX(mindingInterval, 0);
        [self addFragmentedAsset:asset];
    }
    return self;
}

- (void)dealloc
{
    if (_timer)
        dispatch_source_cancel(_timer);
}

- (NSTimeInterval)mindingInterval
{
    @synchronized(self) {
        return _interval;
    }
}

- (void)setMindingInterval:(NSTimeInterval)mindingInterval
{
    @synchronized(self) {
        _interval = MAX(mindingInterval, 0);
        [self _finchSetTimer];
    }
}

- (NSArray *)assets
{
    @synchronized(self) {
        return [_minded copy];
    }
}

- (void)_finchSetTimer
{
    if (!_minded.count) {
        if (_timer)
            dispatch_source_cancel(_timer);
        _timer = nil;
        return;
    }
    if (!_timer) {
        _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
        __weak AVFragmentedAssetMinder *weakSelf = self;
        dispatch_source_set_event_handler(_timer, ^{
            for (AVAsset<AVFMinded> *asset in weakSelf.assets)
                look_again(asset);
        });
        dispatch_resume(_timer);
    }
    uint64_t every = (uint64_t)(MIN(MAX(_interval, 0.02), 1e6) * NSEC_PER_SEC);
    dispatch_source_set_timer(_timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)every), every, every / 10);
}

- (void)_finchCheck:(id)asset in:(SEL)method
{
    if (![asset isKindOfClass:AVFragmentedAsset.class] && ![asset isKindOfClass:AVFragmentedMovie.class])
        [NSException raise:NSInvalidArgumentException format:@"*** -[%@ %@] An %@ cannot mind instances of %@", self.class,
                           NSStringFromSelector(method), self.class, [asset class]];
}

- (void)addFragmentedAsset:(AVAsset<AVFragmentMinding> *)asset
{
    [self _finchCheck:asset in:_cmd];
    AVFMinding *minding = [(id<AVFMinded>)asset _finchMinding];
    @synchronized(self) {
        if ([_minded indexOfObjectIdenticalTo:asset] != NSNotFound)
            return;
        @synchronized(minding) {
            if (minding->minder && [self isKindOfClass:AVFragmentedMovieMinder.class]) {
                NSLog(@"*** -[%@ %@] specifies an asset that's already associated with a fragment minder. Ignoring.", self.class, NSStringFromSelector(_cmd));
                return;
            }
            if (minding->minder)
                [NSException raise:NSInvalidArgumentException
                            format:@"*** -[AVFragmentedAssetMinder addFragmentedAsset:] AVFragmentedAssetMinder cannot add an %@ that's already "
                                   @"being minded by another fragment minder", asset.class];
            minding->minder = self;
        }
        [_minded addObject:asset];
        [self _finchSetTimer];
    }
}

- (void)removeFragmentedAsset:(AVAsset<AVFragmentMinding> *)asset
{
    [self _finchCheck:asset in:_cmd];
    @synchronized(self) {
        NSUInteger at = [_minded indexOfObjectIdenticalTo:asset];
        if (at == NSNotFound)
            return;
        [(id<AVFMinded>)asset _finchMinding]->minder = nil;
        [_minded removeObjectAtIndex:at];
        [self _finchSetTimer];
    }
}

@end

@implementation AVFragmentedMovieMinder

+ (instancetype)fragmentedMovieMinderWithMovie:(AVFragmentedMovie *)movie mindingInterval:(NSTimeInterval)mindingInterval
{
    return [[self alloc] initWithMovie:movie mindingInterval:mindingInterval];
}
- (instancetype)initWithMovie:(AVFragmentedMovie *)movie mindingInterval:(NSTimeInterval)mindingInterval
{
    return [super initWithAsset:movie mindingInterval:mindingInterval];
}
- (NSTimeInterval)mindingInterval { return [super mindingInterval]; }
- (void)setMindingInterval:(NSTimeInterval)mindingInterval { [super setMindingInterval:mindingInterval]; }
- (NSArray<AVFragmentedMovie *> *)movies { return (NSArray<AVFragmentedMovie *> *)self.assets; }
- (void)addFragmentedMovie:(AVFragmentedMovie *)movie { [self addFragmentedAsset:movie]; }
- (void)removeFragmentedMovie:(AVFragmentedMovie *)movie { [self removeFragmentedAsset:movie]; }

@end
