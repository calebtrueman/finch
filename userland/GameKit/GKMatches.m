/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Matches, played at once and by turns; nobody can be found to play with, so none ever starts. */
#import "GK_Finch.h"

@implementation GKMatchRequest
@synthesize minPlayers = _minPlayers, maxPlayers = _maxPlayers, playerGroup = _playerGroup, playerAttributes = _playerAttributes, recipients = _recipients, inviteMessage = _inviteMessage;
@synthesize defaultNumberOfPlayers = _defaultNumberOfPlayers, restrictToAutomatch = _restrictToAutomatch, recipientResponseHandler = _recipientResponseHandler, inviteeResponseHandler = _inviteeResponseHandler;
@synthesize queueName = _queueName, properties = _properties, recipientProperties = _recipientProperties;

enum { mostPlayers = 16, anyGroup = 1 };

- (instancetype)init
{
	if (!(self = [super init])) return nil;
	_minPlayers = _maxPlayers = 2;
	_playerGroup = anyGroup;
	_playerAttributes = UINT32_MAX;
	return self;
}
- (id)copyWithZone:(NSZone *)zone
{
	/* (all but the message, as on macOS) */
	GKMatchRequest *copy = [self.class new];
	copy.minPlayers = _minPlayers, copy.maxPlayers = _maxPlayers, copy.playerGroup = _playerGroup, copy.playerAttributes = _playerAttributes;
	copy.recipients = _recipients, copy.defaultNumberOfPlayers = _defaultNumberOfPlayers, copy.restrictToAutomatch = _restrictToAutomatch;
	copy.recipientResponseHandler = _recipientResponseHandler, copy.inviteeResponseHandler = _inviteeResponseHandler;
	copy.queueName = _queueName, copy.properties = _properties, copy.recipientProperties = _recipientProperties;
	return copy;
}
- (NSArray<NSString *> *)playersToInvite { return GKFinchNoIDs; }
- (void)setPlayersToInvite:(NSArray<NSString *> *)playerIDs {}
+ (NSUInteger)maxPlayersAllowedForMatchOfType:(GKMatchType)type { return type <= GKMatchTypeTurnBased ? mostPlayers : 0; }
- (NSString *)description
{
	return [NSString stringWithFormat:@"<%@ %p - minPlayers:%lu maxPlayers:%lu playerGroup:%lu recipients:%@ defaultNumberOfPlayers:%lu inviteMessage:%@ playerAttributes:0x%X>", self.class, self,
		(unsigned long)_minPlayers, (unsigned long)_maxPlayers, (unsigned long)_playerGroup, [_recipients valueForKey:@"conciseDescription"], (unsigned long)_defaultNumberOfPlayers, _inviteMessage, _playerAttributes];
}

- (NSError *)validateForHosted:(BOOL)hosted turnBased:(BOOL)turnBased
{
	NSMutableArray<NSString *> *wrong = [NSMutableArray array];
	BOOL grouped = _playerGroup != anyGroup || _playerAttributes != UINT32_MAX, described = _properties.count > 0 || _recipientProperties.count > 0;
	if (grouped && (described || _queueName.length > 0)) [wrong addObject:@"A match request can't have player group/attributes with queue name/properties."];
	if (described && _queueName.length == 0) [wrong addObject:@"A queue name must be specified if properties are configured."];
	if (_maxPlayers > mostPlayers) [wrong addObject:[NSString stringWithFormat:@"The maximum number of players must be <= %d", mostPlayers]];
	if (_maxPlayers < _minPlayers) [wrong addObject:@"The maximum number of players can't be less than the minimum number of players."];
	if (_minPlayers <= 1) [wrong addObject:@"The minimum number of players must be >1"];
	if (_defaultNumberOfPlayers != 0 && (_defaultNumberOfPlayers < _minPlayers || _defaultNumberOfPlayers > _maxPlayers)) [wrong addObject:@"The default number of players is invalid"];
	if (_recipients.count >= _maxPlayers) [wrong addObject:@"The number of recipients must be less than the maximum number of players."];
	if (wrong.count == 0) return nil;
	NSMutableArray<NSError *> *errors = [NSMutableArray array];
	for (NSString *text in wrong) [errors addObject:[NSError errorWithDomain:GKErrorDomain code:GKErrorInvalidParameter userInfo:@{ NSLocalizedDescriptionKey: text }]];
	NSMutableDictionary *info = [GKFinchError(GKErrorMatchRequestInvalid).userInfo mutableCopy];
	info[NSMultipleUnderlyingErrorsKey] = errors;
	return [NSError errorWithDomain:GKErrorDomain code:GKErrorMatchRequestInvalid userInfo:info];
}
@end

@implementation GKInvite
- (GKPlayer *)sender { return [GKPlayer new]; }
- (BOOL)isHosted { return NO; }
- (NSUInteger)playerGroup { return anyGroup; }
- (uint32_t)playerAttributes { return UINT32_MAX; }
- (NSString *)inviter { return @"UnknownID"; }
@end

@implementation GKMatchedPlayers
- (GKMatchProperties *)properties { return nil; }
- (NSArray<GKPlayer *> *)players { return (NSArray *_Nonnull)nil; }
- (NSDictionary<GKPlayer *, GKMatchProperties *> *)playerProperties { return nil; }
@end

@implementation GKMatch
@synthesize delegate = _delegate;
- (NSArray<GKPlayer *> *)players { return @[]; }
- (NSArray<NSString *> *)playerIDs { return GKFinchNoIDs; }
- (NSUInteger)expectedPlayerCount { return 0; }
- (GKMatchProperties *)properties { return nil; }
- (NSDictionary<GKPlayer *, GKMatchProperties *> *)playerProperties { return nil; }
- (BOOL)sendData:(NSData *)data toPlayers:(NSArray<GKPlayer *> *)players dataMode:(GKMatchSendDataMode)mode error:(NSError **)error { return NO; }
- (BOOL)sendDataToAllPlayers:(NSData *)data withDataMode:(GKMatchSendDataMode)mode error:(NSError **)error { return NO; }
- (BOOL)sendData:(NSData *)data toPlayers:(NSArray<NSString *> *)playerIDs withDataMode:(GKMatchSendDataMode)mode error:(NSError **)error
{
	if (error) *error = GKFinchError(GKErrorAPIObsolete);
	return NO;
}
- (void)disconnect {}
- (void)chooseBestHostingPlayerWithCompletionHandler:(void (^)(GKPlayer *))handler { GKFinchAnswer(handler, nil); }
- (void)chooseBestHostPlayerWithCompletionHandler:(void (^)(NSString *))handler { GKFinchAnswer(handler, nil); }
- (void)rematchWithCompletionHandler:(void (^)(GKMatch *, NSError *))handler { if (handler) handler(nil, GKFinchError(GKErrorMatchRequestInvalid)); }
- (GKVoiceChat *)voiceChatWithName:(NSString *)name { return nil; }
@end

@implementation GKMatchmaker {
	void (^_inviteHandler)(GKInvite *, NSArray *);
}
- (void (^)(GKInvite *, NSArray *))inviteHandler { return _inviteHandler; }
- (void)setInviteHandler:(void (^)(GKInvite *, NSArray *))handler { _inviteHandler = [handler copy]; }
+ (GKMatchmaker *)sharedMatchmaker
{
	static GKMatchmaker *maker;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ maker = [GKMatchmaker new]; });
	return maker;
}
- (void)matchForInvite:(GKInvite *)invite completionHandler:(void (^)(GKMatch *, NSError *))handler { GKFinchAnswer(handler, nil, GKFinchError(invite ? GKErrorNotAuthenticated : GKErrorCancelled)); }
- (void)findMatchForRequest:(GKMatchRequest *)request withCompletionHandler:(void (^)(GKMatch *, NSError *))handler { GKFinchAnswer(handler, nil, GKFinchNotSignedIn); }
- (void)findPlayersForHostedRequest:(GKMatchRequest *)request withCompletionHandler:(void (^)(NSArray<GKPlayer *> *, NSError *))handler { GKFinchAnswer(handler, nil, GKFinchNotSignedIn); }
- (void)findPlayersForHostedMatchRequest:(GKMatchRequest *)request withCompletionHandler:(void (^)(NSArray<NSString *> *, NSError *))handler { if (handler) handler(nil, GKFinchError(GKErrorAPIObsolete)); }
- (void)findMatchedPlayers:(GKMatchRequest *)request withCompletionHandler:(void (^)(GKMatchedPlayers *, NSError *))handler { GKFinchAnswer(handler, nil, GKFinchNotSignedIn); }
- (void)addPlayersToMatch:(GKMatch *)match matchRequest:(GKMatchRequest *)request completionHandler:(void (^)(NSError *))handler { GKFinchAnswer(handler, GKFinchNotSignedIn); }
- (void)queryPlayerGroupActivity:(NSUInteger)group withCompletionHandler:(void (^)(NSInteger, NSError *))handler { GKFinchAnswer(handler, 0, GKFinchNotSignedIn); }
- (void)queryActivityWithCompletionHandler:(void (^)(NSInteger, NSError *))handler { GKFinchAnswer(handler, 0, GKFinchNotSignedIn); }
- (void)queryQueueActivity:(NSString *)queue withCompletionHandler:(void (^)(NSInteger, NSError *))handler { GKFinchAnswer(handler, 0, GKFinchNotSignedIn); }
/* Nothing is ever under way that these could end, and nobody is near. */
- (void)cancel {}
- (void)cancelPendingInviteToPlayer:(GKPlayer *)player {}
- (void)cancelInviteToPlayer:(NSString *)playerID {}
- (void)finishMatchmakingForMatch:(GKMatch *)match {}
- (void)startBrowsingForNearbyPlayersWithHandler:(void (^)(GKPlayer *, BOOL))handler {}
- (void)startBrowsingForNearbyPlayersWithReachableHandler:(void (^)(NSString *, BOOL))handler {}
- (void)stopBrowsingForNearbyPlayers {}
- (void)startGroupActivityWithPlayerHandler:(void (^)(GKPlayer *))handler {}
- (void)stopGroupActivity {}
@end

@implementation GKVoiceChat {
	void (^_playerStateUpdateHandler)(NSString *, GKVoiceChatPlayerState);
}
@synthesize playerVoiceChatStateDidChangeHandler = _playerVoiceChatStateDidChangeHandler;
- (void (^)(NSString *, GKVoiceChatPlayerState))playerStateUpdateHandler { return _playerStateUpdateHandler; }
- (void)setPlayerStateUpdateHandler:(void (^)(NSString *, GKVoiceChatPlayerState))handler { _playerStateUpdateHandler = [handler copy]; }
+ (BOOL)isVoIPAllowed { return YES; }
- (NSString *)name { return (NSString *_Nonnull)nil; }
- (NSArray<GKPlayer *> *)players { return (NSArray *_Nonnull)nil; }
- (NSArray<NSString *> *)playerIDs { return GKFinchNoIDs; }
/* (a chat without a match has no sound to set) */
- (BOOL)isActive { return NO; }
- (void)setActive:(BOOL)active {}
- (float)volume { return 0; }
- (void)setVolume:(float)volume {}
- (void)start {}
- (void)stop {}
- (void)setPlayer:(GKPlayer *)player muted:(BOOL)muted {}
- (void)setMute:(BOOL)muted forPlayer:(NSString *)playerID {}
@end

@implementation GKTurnBasedParticipant
@synthesize matchOutcome = _matchOutcome;
- (GKPlayer *)player { return nil; }
- (NSString *)playerID { return nil; }
- (NSDate *)lastTurnDate { return nil; }
- (NSDate *)timeoutDate { return nil; }
- (GKTurnBasedParticipantStatus)status { return GKTurnBasedParticipantStatusUnknown; }
@end

@implementation GKTurnBasedExchange
- (NSString *)exchangeID { return nil; }
- (GKTurnBasedParticipant *)sender { return nil; }
- (NSArray<GKTurnBasedParticipant *> *)recipients { return nil; }
- (GKTurnBasedExchangeStatus)status { return GKTurnBasedExchangeStatusUnknown; }
- (NSString *)message { return nil; }
- (NSData *)data { return nil; }
- (NSDate *)sendDate { return nil; }
- (NSDate *)timeoutDate { return nil; }
- (NSDate *)completionDate { return nil; }
- (NSArray<GKTurnBasedExchangeReply *> *)replies { return nil; }
- (void)cancelWithLocalizableMessageKey:(NSString *)key arguments:(NSArray<NSString *> *)arguments completionHandler:(void (^)(NSError *))handler { GKFinchAnswer(handler, GKFinchNotSignedIn); }
- (void)replyWithLocalizableMessageKey:(NSString *)key arguments:(NSArray<NSString *> *)arguments data:(NSData *)data completionHandler:(void (^)(NSError *))handler { GKFinchAnswer(handler, GKFinchNotSignedIn); }
@end

@implementation GKTurnBasedExchangeReply
- (GKTurnBasedParticipant *)recipient { return nil; }
- (NSString *)message { return nil; }
- (NSData *)data { return nil; }
- (NSDate *)replyDate { return nil; }
@end

@implementation GKTurnBasedEventHandler
@synthesize delegate = _delegate;
+ (GKTurnBasedEventHandler *)sharedTurnBasedEventHandler
{
	static GKTurnBasedEventHandler *handler;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ handler = [GKTurnBasedEventHandler new]; });
	return handler;
}
@end

@implementation GKTurnBasedMatch
@synthesize message = _message;
static void invalid(NSString *reason) { [NSException raise:NSInvalidArgumentException format:@"%@", reason]; }
static void checkEnd(GKTurnBasedMatchOutcome outcome) { if (outcome == GKTurnBasedMatchOutcomeNone) invalid(@"invalid matchOutcome"); }
/* (a match here has no participants, so whoever is to be next isn't one) */
static void strangers(NSString *reason, NSArray *participants) { @throw [NSException exceptionWithName:NSInvalidArgumentException reason:reason userInfo:@{ @"nextParticipants": participants ?: @"nil" }]; }
static void checkData(NSData *data) { if (!data) invalid(@"nil matchData"); }

- (NSString *)matchID { return nil; }
- (NSDate *)creationDate { return nil; }
- (NSArray<GKTurnBasedParticipant *> *)participants { return nil; }
- (GKTurnBasedMatchStatus)status { return GKTurnBasedMatchStatusUnknown; }
- (GKTurnBasedParticipant *)currentParticipant { return nil; }
- (NSData *)matchData { return nil; }
- (NSUInteger)matchDataMaximumSize { return 65536; }
- (NSArray<GKTurnBasedExchange *> *)exchanges { return nil; }
- (NSArray<GKTurnBasedExchange *> *)activeExchanges { return nil; }
- (NSArray<GKTurnBasedExchange *> *)completedExchanges { return nil; }
- (NSUInteger)exchangeDataMaximumSize { return 1024; }
- (NSUInteger)exchangeMaxInitiatedExchangesPerPlayer { return 30; }
/* (Game Center puts such a message into each player's language) */
- (void)setLocalizableMessageWithKey:(NSString *)key arguments:(NSArray<NSString *> *)arguments {}

+ (void)findMatchForRequest:(GKMatchRequest *)request withCompletionHandler:(void (^)(GKTurnBasedMatch *, NSError *))handler
{
	NSError *error = [request validateForHosted:NO turnBased:YES];
	if (!error && request.restrictToAutomatch && request.recipients.count > 0) error = GKFinchError(GKErrorRestrictedToAutomatch);
	GKFinchAnswer(handler, nil, error ?: GKFinchNotSignedIn);
}
+ (void)loadMatchesWithCompletionHandler:(void (^)(NSArray<GKTurnBasedMatch *> *, NSError *))handler { GKFinchAnswer(handler, nil, GKFinchNotSignedIn); }
+ (void)loadMatchWithID:(NSString *)identifier withCompletionHandler:(void (^)(GKTurnBasedMatch *, NSError *))handler
{
	if (!identifier) [NSException raise:@"GKInvalidArgumentException" format:@"Must specify a non-nil matchID"];
	GKFinchAnswer(handler, nil, GKFinchNotSignedIn);
}
/* (only a match that has ended, of two at least, is played again) */
- (void)rematchWithCompletionHandler:(void (^)(GKTurnBasedMatch *, NSError *))handler { GKFinchAnswer(handler, nil, GKFinchError(GKErrorMatchRequestInvalid)); }
- (void)acceptInviteWithCompletionHandler:(void (^)(GKTurnBasedMatch *, NSError *))handler { GKFinchAnswer(handler, nil, GKFinchNotSignedIn); }
- (void)declineInviteWithCompletionHandler:(void (^)(NSError *))handler { GKFinchAnswer(handler, GKFinchNotSignedIn); }
- (void)removeWithCompletionHandler:(void (^)(NSError *))handler { GKFinchAnswer(handler, GKFinchNotSignedIn); }
- (void)loadMatchDataWithCompletionHandler:(void (^)(NSData *, NSError *))handler { GKFinchAnswer(handler, nil, GKFinchNotSignedIn); }

- (void)endTurnWithNextParticipants:(NSArray<GKTurnBasedParticipant *> *)participants turnTimeout:(NSTimeInterval)timeout matchData:(NSData *)data completionHandler:(void (^)(NSError *))handler
{
	checkData(data);
	strangers(@"invalid list of nextParticipants", participants);
}
- (void)endTurnWithNextParticipant:(GKTurnBasedParticipant *)participant matchData:(NSData *)data completionHandler:(void (^)(NSError *))handler { [self endTurnWithNextParticipants:@[ participant ] turnTimeout:GKTurnTimeoutDefault matchData:data completionHandler:handler]; }
- (void)participantQuitInTurnWithOutcome:(GKTurnBasedMatchOutcome)outcome nextParticipants:(NSArray<GKTurnBasedParticipant *> *)participants turnTimeout:(NSTimeInterval)timeout matchData:(NSData *)data completionHandler:(void (^)(NSError *))handler
{
	checkData(data);
	checkEnd(outcome);
	strangers(@"invalid nextParticipants", participants);
}
- (void)participantQuitInTurnWithOutcome:(GKTurnBasedMatchOutcome)outcome nextParticipant:(GKTurnBasedParticipant *)participant matchData:(NSData *)data completionHandler:(void (^)(NSError *))handler { [self participantQuitInTurnWithOutcome:outcome nextParticipants:@[ participant ] turnTimeout:GKTurnTimeoutDefault matchData:data completionHandler:handler]; }
- (void)participantQuitOutOfTurnWithOutcome:(GKTurnBasedMatchOutcome)outcome withCompletionHandler:(void (^)(NSError *))handler
{
	checkEnd(outcome);
	GKFinchAnswer(handler, GKFinchNotSignedIn);
}
- (void)endMatchInTurnWithMatchData:(NSData *)data completionHandler:(void (^)(NSError *))handler
{
	checkData(data);
	GKFinchAnswer(handler, GKFinchNotSignedIn);
}
- (void)endMatchInTurnWithMatchData:(NSData *)data scores:(NSArray<GKScore *> *)scores achievements:(NSArray<GKAchievement *> *)achievements completionHandler:(void (^)(NSError *))handler { [self endMatchInTurnWithMatchData:data completionHandler:handler]; }
- (void)endMatchInTurnWithMatchData:(NSData *)data leaderboardScores:(NSArray<GKLeaderboardScore *> *)scores achievements:(NSArray *)achievements completionHandler:(void (^)(NSError *))handler { [self endMatchInTurnWithMatchData:data completionHandler:handler]; }
- (void)saveCurrentTurnWithMatchData:(NSData *)data completionHandler:(void (^)(NSError *))handler { GKFinchAnswer(handler, GKFinchNotSignedIn); }
- (void)saveMergedMatchData:(NSData *)data withResolvedExchanges:(NSArray<GKTurnBasedExchange *> *)exchanges completionHandler:(void (^)(NSError *))handler { GKFinchAnswer(handler, GKFinchNotSignedIn); }
- (void)sendExchangeToParticipants:(NSArray<GKTurnBasedParticipant *> *)participants data:(NSData *)data localizableMessageKey:(NSString *)key arguments:(NSArray<NSString *> *)arguments timeout:(NSTimeInterval)timeout completionHandler:(void (^)(GKTurnBasedExchange *, NSError *))handler { GKFinchAnswer(handler, nil, GKFinchNotSignedIn); }
- (void)sendReminderToParticipants:(NSArray<GKTurnBasedParticipant *> *)participants localizableMessageKey:(NSString *)key arguments:(NSArray<NSString *> *)arguments completionHandler:(void (^)(NSError *))handler { GKFinchAnswer(handler, GKFinchNotSignedIn); }
@end

/* Game sessions did their work through iCloud and were given up: each of these is a no since macOS 10.14 or so. */
@implementation GKGameSession
- (NSString *)identifier { return (NSString *_Nonnull)nil; }
- (NSString *)title { return (NSString *_Nonnull)nil; }
- (GKCloudPlayer *)owner { return (GKCloudPlayer *_Nonnull)nil; }
- (NSArray<GKCloudPlayer *> *)players { return (NSArray *_Nonnull)nil; }
- (NSDate *)lastModifiedDate { return (NSDate *_Nonnull)nil; }
- (GKCloudPlayer *)lastModifiedPlayer { return (GKCloudPlayer *_Nonnull)nil; }
- (NSInteger)maxNumberOfConnectedPlayers { return 0; }
- (NSArray<GKCloudPlayer *> *)badgedPlayers { return (NSArray *_Nonnull)nil; }
- (NSArray<GKCloudPlayer *> *)playersWithConnectionState:(GKConnectionState)state { return @[]; }
#define GONE GKFinchError(GKErrorAPIObsolete)
+ (void)createSessionInContainer:(NSString *)container withTitle:(NSString *)title maxConnectedPlayers:(NSInteger)players completionHandler:(void (^)(GKGameSession *, NSError *))handler { if (handler) handler(nil, GONE); }
+ (void)loadSessionsInContainer:(NSString *)container completionHandler:(void (^)(NSArray<GKGameSession *> *, NSError *))handler { if (handler) handler(nil, GONE); }
+ (void)loadSessionWithIdentifier:(NSString *)identifier completionHandler:(void (^)(GKGameSession *, NSError *))handler { if (handler) handler(nil, GONE); }
+ (void)removeSessionWithIdentifier:(NSString *)identifier completionHandler:(void (^)(NSError *))handler { if (handler) handler(GONE); }
- (void)getShareURLWithCompletionHandler:(void (^)(NSURL *, NSError *))handler { if (handler) handler(nil, GONE); }
- (void)loadDataWithCompletionHandler:(void (^)(NSData *, NSError *))handler { if (handler) handler(nil, GONE); }
- (void)saveData:(NSData *)data completionHandler:(void (^)(NSData *, NSError *))handler { if (handler) handler(nil, GONE); }
- (void)setConnectionState:(GKConnectionState)state completionHandler:(void (^)(NSError *))handler { if (handler) handler(GONE); }
- (void)sendData:(NSData *)data withTransportType:(GKTransportType)transport completionHandler:(void (^)(NSError *))handler { if (handler) handler(GONE); }
- (void)sendMessageWithLocalizedFormatKey:(NSString *)key arguments:(NSArray<NSString *> *)arguments data:(NSData *)data toPlayers:(NSArray<GKCloudPlayer *> *)players badgePlayers:(BOOL)badge completionHandler:(void (^)(NSError *))handler { if (handler) handler(GONE); }
- (void)clearBadgeForPlayers:(NSArray<GKCloudPlayer *> *)players completionHandler:(void (^)(NSError *))handler { if (handler) handler(GONE); }
+ (void)addEventListener:(NSObject<GKGameSessionEventListener> *)listener {}
+ (void)removeEventListener:(NSObject<GKGameSessionEventListener> *)listener {}
@end
