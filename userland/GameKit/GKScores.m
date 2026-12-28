/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Achievements, leaderboards, scores and challenges. */
#import "GK_Finch.h"

#pragma clang diagnostic ignored "-Wobjc-protocol-method-implementation"

#define TEXT(name) - (NSString *)name { return _internal[@#name]; }
static NSString *const InvalidArgument = @"GKInvalidArgumentException";

/* The compose panel of a challenge: nobody to challenge, and nothing sent. */
static NSViewController *composer(GKChallengeComposeHandler handler, GKChallengeComposeCompletionBlock older)
{
	return GKFinchSignedOutController(^(NSViewController *controller) {
		if (handler) handler(controller, NO, nil);
		if (older) older(controller, NO, nil);
	});
}
#define COMPOSERS \
	- (NSViewController *)challengeComposeControllerWithMessage:(NSString *)message players:(NSArray<GKPlayer *> *)players completion:(GKChallengeComposeHandler)handler { return composer(handler, nil); } \
	- (NSViewController *)challengeComposeControllerWithMessage:(NSString *)message players:(NSArray<GKPlayer *> *)players completionHandler:(GKChallengeComposeCompletionBlock)handler { return composer(nil, handler); }

@interface GKAchievement () <NSCopying>
@end

@implementation GKAchievement {
	GKAchievementInternal *_internal;
	GKPlayer *_player;
	BOOL _showsCompletionBanner;
}

- (instancetype)initWithRecord:(GKAchievementInternal *)internal player:(GKPlayer *)player
{
	if (!(self = [super init])) return nil;
	_internal = internal;
	_player = player;
	_showsCompletionBanner = YES;
	return self;
}
- (instancetype)init { return [self initWithIdentifier:@"*uninitialized achievement identifier*"]; }
- (instancetype)initWithIdentifier:(NSString *)identifier { return [self initWithIdentifier:identifier player:(GKPlayer *_Nonnull)nil]; }
- (instancetype)initWithIdentifier:(NSString *)identifier player:(GKPlayer *)player
{
	GKAchievementInternal *internal = [GKAchievementInternal new];
	internal[@"identifier"] = [identifier copy];
	internal[@"lastReportedDate"] = NSDate.date;
	internal[@"player"] = (player ?: GKLocalPlayer.local).plainRecord;
	return [self initWithRecord:internal player:player];
}
- (instancetype)initWithIdentifier:(NSString *)identifier forPlayer:(NSString *)playerID { return nil; }

+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)initWithCoder:(NSCoder *)coder
{
	GKAchievementInternal *internal = [coder decodeObjectOfClass:GKAchievementInternal.class forKey:@"internal"] ?: [GKAchievementInternal new];
	GKPlayerInternal *player = internal[@"player"];
	if ((self = [self initWithRecord:internal player:player[@"playerID"] ? [[GKPlayer alloc] initWithInternalRepresentation:player] : nil]))
		_showsCompletionBanner = [coder decodeBoolForKey:@"showsCompletionBanner"];
	return self;
}
- (void)encodeWithCoder:(NSCoder *)coder
{
	[coder encodeObject:_internal forKey:@"internal"];
	[coder encodeBool:_showsCompletionBanner forKey:@"showsCompletionBanner"];
}
- (id)copyWithZone:(NSZone *)zone
{
	GKAchievement *copy = [[self.class alloc] initWithRecord:[_internal copy] player:_player];
	copy->_showsCompletionBanner = _showsCompletionBanner;
	return copy;
}

TEXT(identifier)
- (void)setIdentifier:(NSString *)identifier { _internal[@"identifier"] = [identifier copy]; }
- (double)percentComplete { return [_internal[@"percentComplete"] doubleValue]; }
- (void)setPercentComplete:(double)percent { _internal[@"percentComplete"] = @(percent); }
- (BOOL)isCompleted { return self.percentComplete >= 100; }
- (NSDate *)lastReportedDate { return _internal[@"lastReportedDate"]; }
- (BOOL)showsCompletionBanner { return _showsCompletionBanner; }
- (void)setShowsCompletionBanner:(BOOL)shows { _showsCompletionBanner = shows; }
- (GKPlayer *)player { return _player; }
- (BOOL)isHidden { return NO; }
- (NSString *)playerID { return GKPlayerIDNoLongerAvailable; }
- (NSString *)description { return [NSString stringWithFormat:@"<%@: %p>id: %@\t%f", self.class, self, self.identifier, self.percentComplete]; }

+ (void)loadAchievementsWithCompletionHandler:(void (^)(NSArray<GKAchievement *> *, NSError *))handler { GKFinchAnswer(handler, nil, GKFinchNotSignedIn); }
+ (void)resetAchievementsWithCompletionHandler:(void (^)(NSError *))handler { GKFinchAnswer(handler, GKFinchNotSignedIn); }
+ (void)reportAchievements:(NSArray<GKAchievement *> *)achievements withCompletionHandler:(void (^)(NSError *))handler { [self reportAchievements:achievements withEligibleChallenges:@[] withCompletionHandler:handler]; }
+ (void)reportAchievements:(NSArray<GKAchievement *> *)achievements withEligibleChallenges:(NSArray<GKChallenge *> *)challenges withCompletionHandler:(void (^)(NSError *))handler
{
	NSError *error = GKFinchNotSignedIn;
	for (GKAchievement *achievement in achievements) {
		if (!achievement.player || achievement.player.isLocalPlayer) continue;
		NSMutableDictionary *info = [GKFinchError(GKErrorInvalidParameter).userInfo mutableCopy];
		info[@"description"] = @"A GKAchievement for another player can only be submitted when ending a turn-based match.";
		info[@"achievement"] = achievement;
		error = [NSError errorWithDomain:GKErrorDomain code:GKErrorInvalidParameter userInfo:info];
		break;
	}
	GKFinchAnswer(handler, error);
}
- (void)reportAchievementWithCompletionHandler:(void (^)(NSError *))handler { [self.class reportAchievements:@[ self ] withCompletionHandler:handler]; }
- (void)selectChallengeablePlayers:(NSArray<GKPlayer *> *)players withCompletionHandler:(void (^)(NSArray<GKPlayer *> *, NSError *))handler { GKFinchAnswer(handler, nil, GKFinchNotSignedIn); }
- (void)selectChallengeablePlayerIDs:(NSArray<NSString *> *)playerIDs withCompletionHandler:(void (^)(NSArray<NSString *> *, NSError *))handler { if (handler) handler(nil, GKFinchError(GKErrorAPIObsolete)); }
- (void)issueChallengeToPlayers:(NSArray<NSString *> *)playerIDs message:(NSString *)message {}
COMPOSERS
- (NSViewController *)challengeComposeControllerWithPlayers:(NSArray<NSString *> *)playerIDs message:(NSString *)message completionHandler:(GKChallengeComposeCompletionBlock)handler { return nil; }
@end

@implementation GKAchievementDescription {
	GKAchievementInternal *_internal;
}
- (instancetype)init
{
	if ((self = [super init])) _internal = [GKAchievementInternal new];
	return self;
}
+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)initWithCoder:(NSCoder *)coder
{
	if ((self = [self init])) _internal = [coder decodeObjectOfClass:GKAchievementInternal.class forKey:@"internal"] ?: _internal;
	return self;
}
- (void)encodeWithCoder:(NSCoder *)coder { [coder encodeObject:_internal forKey:@"internal"]; }

+ (void)loadAchievementDescriptionsWithCompletionHandler:(void (^)(NSArray<GKAchievementDescription *> *, NSError *))handler { GKFinchAnswer(handler, nil, GKFinchNotSignedIn); }

TEXT(identifier) TEXT(groupIdentifier) TEXT(title) TEXT(achievedDescription) TEXT(unachievedDescription) TEXT(activityIdentifier)
- (NSInteger)maximumPoints { return 0; }
- (BOOL)isHidden { return NO; }
- (BOOL)isReplayable { return NO; }
- (NSNumber *)rarityPercent { return _internal[@"rarityPercent"]; }
- (GKReleaseState)releaseState { return [_internal[@"releaseState"] unsignedIntegerValue]; }
- (NSDictionary<NSString *, NSString *> *)activityProperties { return _internal[@"activityProperties"]; }
- (NSString *)description { return [NSString stringWithFormat:@"<%@: %p>id: %@\t%@\tvisible\t%@", self.class, self, self.identifier, self.title, self.achievedDescription]; }

- (NSImage *)image { return nil; }
- (void)loadImageWithCompletionHandler:(void (^)(NSImage *, NSError *))handler { if (handler) handler(nil, [NSError errorWithDomain:GKErrorDomain code:GKErrorUnknown userInfo:nil]); }
+ (NSImage *)incompleteAchievementImage { return [NSImage imageWithSystemSymbolName:@"lock.fill" accessibilityDescription:nil]; }
+ (NSImage *)placeholderCompletedAchievementImage { return [NSImage imageWithSystemSymbolName:@"list.portrait.on.rectangle.portrait.angled.fill" accessibilityDescription:nil]; }
@end

@interface GKScore () <NSCopying>
@end

@implementation GKScore {
	GKScoreInternal *_internal;
	GKPlayer *_player;
}
@synthesize shouldSetDefaultLeaderboard = _shouldSetDefaultLeaderboard;

- (instancetype)initWithRecord:(GKScoreInternal *)internal player:(GKPlayer *)player
{
	if (!(self = [super init])) return nil;
	_internal = internal;
	_player = player;
	return self;
}
- (instancetype)init { return [self initWithLeaderboardIdentifier:(NSString *_Nonnull)nil]; }
- (instancetype)initWithLeaderboardIdentifier:(NSString *)identifier { return [self initWithLeaderboardIdentifier:identifier player:(GKPlayer *_Nonnull)nil]; }
- (instancetype)initWithLeaderboardIdentifier:(NSString *)identifier player:(GKPlayer *)player
{
	GKScoreInternal *internal = [GKScoreInternal new];
	internal[@"leaderboardIdentifier"] = [identifier copy];
	internal[@"date"] = NSDate.date;
	internal[@"player"] = player.plainRecord;
	return [self initWithRecord:internal player:player];
}
- (instancetype)initWithCategory:(NSString *)category { return [self initWithLeaderboardIdentifier:category]; }
- (instancetype)initWithLeaderboardIdentifier:(NSString *)identifier forPlayer:(NSString *)playerID { return nil; }

+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)initWithCoder:(NSCoder *)coder
{
	GKScoreInternal *internal = [coder decodeObjectOfClass:GKScoreInternal.class forKey:@"internal"] ?: [GKScoreInternal new];
	GKPlayerInternal *player = internal[@"player"];
	return [self initWithRecord:internal player:player ? [[GKPlayer alloc] initWithInternalRepresentation:player] : nil];
}
- (void)encodeWithCoder:(NSCoder *)coder { [coder encodeObject:_internal forKey:@"internal"]; }
- (id)copyWithZone:(NSZone *)zone { return [[self.class alloc] initWithRecord:[_internal copy] player:_player]; }

- (int64_t)value { return [_internal[@"value"] longLongValue]; }
- (void)setValue:(int64_t)value { _internal[@"value"] = @(value); _internal[@"valueSet"] = @YES; }
TEXT(formattedValue) TEXT(leaderboardIdentifier)
- (void)setLeaderboardIdentifier:(NSString *)identifier { _internal[@"leaderboardIdentifier"] = [identifier copy]; }
- (NSString *)category { return self.leaderboardIdentifier; }
- (void)setCategory:(NSString *)category { self.leaderboardIdentifier = (NSString *_Nonnull)category; }
- (uint64_t)context { return [_internal[@"context"] unsignedLongLongValue]; }
- (void)setContext:(uint64_t)context { _internal[@"context"] = @(context); }
- (NSDate *)date { return _internal[@"date"]; }
- (GKPlayer *)player { return _player; }
- (NSString *)playerID { return _player.playerID; }
- (NSInteger)rank { return [_internal[@"rank"] integerValue]; }
- (NSString *)description
{
	return [NSString stringWithFormat:@"<%@: %p>player:%@ rank:%ld date:%@ value:%lld formattedValue:%@ context:0x%llx leaderboard:%@ group:%@", self.class, self, _player.conciseDescription,
		(long)self.rank, self.date, self.value, self.formattedValue, self.context, self.leaderboardIdentifier, _internal[@"groupLeaderboardIdentifier"]];
}

+ (void)reportScores:(NSArray<GKScore *> *)scores withCompletionHandler:(void (^)(NSError *))handler { [self reportScores:scores withEligibleChallenges:@[] withCompletionHandler:handler]; }
+ (void)reportScores:(NSArray<GKScore *> *)scores withEligibleChallenges:(NSArray<GKChallenge *> *)challenges withCompletionHandler:(void (^)(NSError *))handler
{
	for (GKScore *score in scores) {
		if (!score.leaderboardIdentifier) [NSException raise:InvalidArgument format:@"A GKScore must specify a leaderboard."];
		if (![score->_internal[@"valueSet"] boolValue]) [NSException raise:InvalidArgument format:@"A GKScore must contain an initialized value."];
		if (score.player && !score.player.isLocalPlayer)
			[NSException raise:InvalidArgument format:@"A GKScore can only be submitted for another player when ending a turn-based match (trying to submit score for %@)", score.player.conciseDescription];
	}
	GKFinchAnswer(handler, GKFinchNotSignedIn);
}
+ (void)reportLeaderboardScores:(NSArray<GKLeaderboardScore *> *)scores withEligibleChallenges:(NSArray<GKChallenge *> *)challenges withCompletionHandler:(void (^)(NSError *))handler { GKFinchAnswer(handler, GKFinchNotSignedIn); }
- (void)reportScoreWithCompletionHandler:(void (^)(NSError *))handler { [self.class reportScores:@[ self ] withCompletionHandler:handler]; }
- (void)issueChallengeToPlayers:(NSArray<NSString *> *)playerIDs message:(NSString *)message {}
COMPOSERS
- (NSViewController *)challengeComposeControllerWithPlayers:(NSArray<NSString *> *)playerIDs message:(NSString *)message completionHandler:(GKChallengeComposeCompletionBlock)handler { return nil; }
@end

/* The places 1 to 100 can be asked for, at most 100 of them. */
static void checkRange(NSRange range)
{
	if (range.location < 1 || range.length > 100)
		[NSException raise:NSRangeException format:@"Leaderboard range {%ld,%ld} must have a location >= 1 and a range <= 100", (long)range.location, (long)range.length];
}

@implementation GKLeaderboard {
	GKLeaderboardInternal *_internal;
	NSArray<GKPlayer *> *_players;
	NSRange _range;
	int _loading;
	GKLeaderboardTimeScope _timeScope;
	GKLeaderboardPlayerScope _playerScope;
}

- (instancetype)init { return [self initWithPlayers:(NSArray *_Nonnull)nil]; }
- (instancetype)initWithPlayers:(NSArray<GKPlayer *> *)players
{
	if (!(self = [super init])) return nil;
	_internal = [GKLeaderboardInternal new];
	_players = [players copy];
	_timeScope = GKLeaderboardTimeScopeAllTime;
	_range = NSMakeRange(1, 25);
	return self;
}
- (instancetype)initWithPlayerIDs:(NSArray<NSString *> *)playerIDs { return [self init]; }

TEXT(title) TEXT(groupIdentifier) TEXT(baseLeaderboardID) TEXT(leaderboardDescription) TEXT(activityIdentifier) TEXT(identifier)
- (void)setIdentifier:(NSString *)identifier { _internal[@"identifier"] = [identifier copy]; }
- (NSString *)category { return self.identifier; }
- (void)setCategory:(NSString *)category { self.identifier = category; }
- (GKLeaderboardType)type { return GKLeaderboardTypeClassic; }
- (NSDate *)startDate { return nil; }
- (NSDate *)nextStartDate { return nil; }
- (NSTimeInterval)duration { return 0; }
- (GKReleaseState)releaseState { return GKReleaseStateUnknown; }
- (NSDictionary<NSString *, NSString *> *)activityProperties { return (NSDictionary *_Nonnull)_internal[@"activityProperties"]; }
- (BOOL)isHidden { return NO; }
- (NSRange)range { return _range; }
- (void)setRange:(NSRange)range
{
	/* (a board of chosen players has no places to choose) */
	if (_players) return;
	checkRange(range);
	_range = range;
}
- (GKLeaderboardTimeScope)timeScope { return _timeScope; }
- (void)setTimeScope:(GKLeaderboardTimeScope)scope { _timeScope = scope; }
- (GKLeaderboardPlayerScope)playerScope { return _playerScope; }
- (void)setPlayerScope:(GKLeaderboardPlayerScope)scope { _playerScope = scope; }
- (NSArray<GKScore *> *)scores { return nil; }
- (NSUInteger)maxRange { return 0; }
- (GKScore *)localPlayerScore { return nil; }
- (BOOL)isLoading { @synchronized (self) { return _loading > 0; } }
- (NSString *)description
{
	return [NSString stringWithFormat:@"<%@: %p> baseLeaderboardID:%@ title:%@ type:%ld startDate:%@ nextStartDate:%@ duration:%g", self.class, self, self.baseLeaderboardID, self.title,
		(long)self.type, self.startDate, self.nextStartDate, self.duration];
}

+ (void)loadLeaderboardsWithIDs:(NSArray<NSString *> *)identifiers completionHandler:(void (^)(NSArray<GKLeaderboard *> *, NSError *))handler { GKFinchAnswer(handler, nil, GKFinchNotSignedIn); }
+ (void)loadLeaderboardsWithCompletionHandler:(void (^)(NSArray<GKLeaderboard *> *, NSError *))handler { GKFinchAnswer(handler, nil, GKFinchNotSignedIn); }
+ (void)loadCategoriesWithCompletionHandler:(void (^)(NSArray<NSString *> *, NSArray<NSString *> *, NSError *))handler { GKFinchAnswer(handler, nil, nil, GKFinchNotSignedIn); }
+ (void)setDefaultLeaderboard:(NSString *)identifier withCompletionHandler:(void (^)(NSError *))handler { GKFinchAnswer(handler, GKFinchNotSignedIn); }
+ (void)submitScore:(NSInteger)score context:(NSUInteger)context player:(GKPlayer *)player leaderboardIDs:(NSArray<NSString *> *)identifiers completionHandler:(void (^)(NSError *))handler { GKFinchAnswer(handler, GKFinchNotSignedIn); }
- (void)submitScore:(NSInteger)score context:(NSUInteger)context player:(GKPlayer *)player completionHandler:(void (^)(NSError *))handler { GKFinchAnswer(handler, GKFinchNotSignedIn); }
- (void)loadPreviousOccurrenceWithCompletionHandler:(void (^)(GKLeaderboard *, NSError *))handler { GKFinchAnswer(handler, nil, GKFinchNotSignedIn); }
- (void)loadEntriesForPlayerScope:(GKLeaderboardPlayerScope)players timeScope:(GKLeaderboardTimeScope)time range:(NSRange)range
	completionHandler:(void (^)(GKLeaderboardEntry *, NSArray<GKLeaderboardEntry *> *, NSInteger, NSError *))handler
{
	checkRange(range);
	GKFinchAnswer(handler, nil, nil, 0, GKFinchNotSignedIn);
}
- (void)loadEntriesForPlayers:(NSArray<GKPlayer *> *)players timeScope:(GKLeaderboardTimeScope)time completionHandler:(void (^)(GKLeaderboardEntry *, NSArray<GKLeaderboardEntry *> *, NSError *))handler { GKFinchAnswer(handler, nil, nil, GKFinchNotSignedIn); }
- (void)loadScoresWithCompletionHandler:(void (^)(NSArray<GKScore *> *, NSError *))handler
{
	@synchronized (self) { _loading++; }
	GKFinchLater(^{
		@synchronized (self) { self->_loading--; }
		if (handler) handler(nil, GKFinchNotSignedIn);
	});
}
- (void)loadImageWithCompletionHandler:(void (^)(NSImage *, NSError *))handler { GKFinchAnswer(handler, nil, GKFinchError(GKErrorCommunicationsFailure)); }
@end

/* Entries only ever come from a board, so there are none. */
@implementation GKLeaderboardEntry
- (GKPlayer *)player { return (GKPlayer *_Nonnull)nil; }
- (NSInteger)rank { return 0; }
- (NSInteger)score { return 0; }
- (NSString *)formattedScore { return (NSString *_Nonnull)nil; }
- (NSUInteger)context { return 0; }
- (NSDate *)date { return (NSDate *_Nonnull)nil; }
COMPOSERS
@end

@implementation GKLeaderboardScore
@end

@implementation GKLeaderboardSet {
	GKLeaderboardSetInternal *_internal;
}
- (instancetype)init
{
	if ((self = [super init])) _internal = [GKLeaderboardSetInternal new];
	return self;
}
+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)initWithCoder:(NSCoder *)coder
{
	if ((self = [self init])) _internal = [coder decodeObjectOfClass:GKLeaderboardSetInternal.class forKey:@"internal"] ?: _internal;
	return self;
}
- (void)encodeWithCoder:(NSCoder *)coder { [coder encodeObject:_internal forKey:@"internal"]; }
TEXT(title) TEXT(groupIdentifier) TEXT(identifier)
- (void)setIdentifier:(NSString *)identifier { _internal[@"identifier"] = [identifier copy]; }
- (NSString *)description { return [NSString stringWithFormat:@"<%@: %p>%@ - %@ ", self.class, self, self.identifier, self.title]; }
+ (void)loadLeaderboardSetsWithCompletionHandler:(void (^)(NSArray<GKLeaderboardSet *> *, NSError *))handler { GKFinchAnswer(handler, nil, GKFinchNotSignedIn); }
- (void)loadLeaderboardsWithHandler:(void (^)(NSArray<GKLeaderboard *> *, NSError *))handler { GKFinchAnswer(handler, nil, GKFinchNotSignedIn); }
- (void)loadLeaderboardsWithCompletionHandler:(void (^)(NSArray<GKLeaderboard *> *, NSError *))handler { GKFinchAnswer(handler, nil, GKFinchNotSignedIn); }
- (void)loadImageWithCompletionHandler:(void (^)(NSImage *, NSError *))handler { GKFinchAnswer(handler, nil, GKFinchError(GKErrorCommunicationsFailure)); }
@end

@implementation GKChallenge
+ (BOOL)supportsSecureCoding { return YES; }
/* (nobody sends challenges here, and what an archive has of one from a Mac is not kept) */
- (instancetype)initWithCoder:(NSCoder *)coder { return [self init]; }
- (void)encodeWithCoder:(NSCoder *)coder { [coder encodeObject:nil forKey:@"internal"]; }
- (GKPlayer *)issuingPlayer { return nil; }
- (GKPlayer *)receivingPlayer { return nil; }
- (NSString *)issuingPlayerID { return GKPlayerIDNoLongerAvailable; }
- (NSString *)receivingPlayerID { return GKPlayerIDNoLongerAvailable; }
- (GKChallengeState)state { return GKChallengeStateInvalid; }
- (NSDate *)issueDate { return (NSDate *_Nonnull)nil; }
- (NSDate *)completionDate { return nil; }
- (NSString *)message { return nil; }
- (void)decline {}
+ (void)loadReceivedChallengesWithCompletionHandler:(void (^)(NSArray<GKChallenge *> *, NSError *))handler { GKFinchAnswer(handler, nil, GKFinchNotSignedIn); }
@end
@implementation GKScoreChallenge
- (GKScore *)score { return nil; }
- (GKLeaderboardEntry *)leaderboardEntry { return nil; }
@end
@implementation GKAchievementChallenge
- (GKAchievement *)achievement { return nil; }
@end

@implementation GKChallengeEventHandler
@synthesize delegate = _delegate;
+ (GKChallengeEventHandler *)challengeEventHandler
{
	static GKChallengeEventHandler *handler;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ handler = [GKChallengeEventHandler new]; });
	return handler;
}
@end

@implementation GKChallengeDefinition
+ (void)loadChallengeDefinitionsWithCompletionHandler:(void (^)(NSArray<GKChallengeDefinition *> *, NSError *))handler { GKFinchAnswer(handler, nil, GKFinchNotSignedIn); }
@end
@implementation GKGameActivityDefinition
+ (void)loadGameActivityDefinitionsWithCompletionHandler:(void (^)(NSArray<GKGameActivityDefinition *> *, NSError *))handler { GKFinchAnswer(handler, nil, GKFinchNotSignedIn); }
+ (void)loadGameActivityDefinitionsWithIDs:(NSArray<NSString *> *)identifiers completionHandler:(void (^)(NSArray<GKGameActivityDefinition *> *, NSError *))handler { GKFinchAnswer(handler, nil, GKFinchNotSignedIn); }
@end

/* An activity is made from a definition, which only Game Center has: just what needs none is here. */
@implementation GKGameActivity
static NSString *const alphabet = @"23456789CFGHJMPQRVWX";
+ (NSArray<NSString *> *)validPartyCodeAlphabet
{
	NSMutableArray *letters = [NSMutableArray array];
	for (NSUInteger i = 0; i < alphabet.length; i++) [letters addObject:[alphabet substringWithRange:NSMakeRange(i, 1)]];
	return letters;
}
/* Two halves of the same length, two to six letters each, with a dash between them. */
+ (BOOL)isValidPartyCode:(NSString *)code
{
	NSArray<NSString *> *halves = [code componentsSeparatedByString:@"-"];
	if (halves.count != 2 || halves[0].length != halves[1].length || halves[0].length < 2 || halves[0].length > 6) return NO;
	NSCharacterSet *others = [NSCharacterSet characterSetWithCharactersInString:alphabet].invertedSet;
	return [halves[0] rangeOfCharacterFromSet:others].length == 0 && [halves[1] rangeOfCharacterFromSet:others].length == 0;
}
+ (void)checkPendingGameActivityExistenceWithCompletionHandler:(void (^)(BOOL))handler { GKFinchAnswer(handler, NO); }
@end
