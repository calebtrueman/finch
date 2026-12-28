/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * GameKit's objects, constants and refusals, without anybody's Game Center: the same output on
 * macOS and on Finch. Nothing here signs in or asks a server. Before macOS's GameKit is loaded
 * the test gives up the network and nearly every service for itself, and does nothing if it can't,
 * so GameKit is not linked but loaded afterwards.
 */
#import <GameKit/GameKit.h>
#include <dlfcn.h>
#include <sandbox.h>
#include <objc/runtime.h>
#include <unistd.h>

#define GK(name) ((Class)classNamed(#name))
#define CONSTANT(type, name) (*(type __unsafe_unretained *)constantNamed(#name))
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
#pragma clang diagnostic ignored "-Wnonnull"
#pragma clang diagnostic ignored "-Wignored-qualifiers"

static void *gameKit;
static Class classNamed(const char *name)
{
	Class class = objc_getClass(name);
	if (!class) printf("no class %s\n", name), exit(1);
	return class;
}
static void *constantNamed(const char *name)
{
	void *found = dlsym(gameKit, name);
	if (!found) printf("no constant %s\n", name), exit(1);
	return found;
}
static const char *text(id value)
{
	NSString *string = value ? [value description] : @"nil";
	string = [string stringByReplacingOccurrencesOfString:@"0x[0-9a-f]{6,}" withString:@"0x" options:NSRegularExpressionSearch range:NSMakeRange(0, string.length)];
	return string.UTF8String;
}
static void show(const char *what, id object, NSString *keys)
{
	printf("%s:", what);
	for (NSString *key in [keys componentsSeparatedByString:@" "]) printf(" %s=%s", key.UTF8String, text([object valueForKey:key]));
	printf("\n");
}
static void raised(const char *what, void (^block)(void))
{
	@try { block(); printf("%s: fine\n", what); }
	@catch (NSException *e) { printf("%s: %s, %s\n", what, e.name.UTF8String, text(e.reason)); }
}
static void failed(const char *what, NSError *error) { printf("%s: %s %ld %s\n", what, text(error.domain), (long)error.code, text(error.localizedDescription)); }

/* What an archive holds: each object's class, keys and plain values. */
static id copied(const char *what, id object)
{
	NSError *error = nil;
	NSData *data = [NSKeyedArchiver archivedDataWithRootObject:object requiringSecureCoding:YES error:&error];
	if (!data) { failed(what, error); return nil; }
	NSArray *objects = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL][@"$objects"];
	for (NSString *key in @[ @"$classname" ]) {
		NSMutableArray *names = [NSMutableArray array];
		for (id each in objects) if ([each isKindOfClass:NSDictionary.class] && each[key]) [names addObject:each[key]];
		printf("%s archived: %s\n", what, [[names sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "].UTF8String);
	}
	for (id each in objects)
		if ([each isKindOfClass:NSDictionary.class] && !each[@"$classname"] && !each[@"NS.time"]) printf("  %s\n", [[[each allKeys] sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "].UTF8String);
	id copy = [NSKeyedUnarchiver unarchivedObjectOfClass:[object class] fromData:data error:&error];
	if (!copy) failed(what, error);
	return copy;
}

static void players(void)
{
	NSString *keys = @"playerID displayName alias guestIdentifier isInvitable scopedIDsArePersistent";
	GKPlayer *player = [GK(GKPlayer) new], *guest = [GK(GKPlayer) anonymousGuestPlayerWithIdentifier:@"guest"], *same = [GK(GKPlayer) anonymousGuestPlayerWithIdentifier:@"guest"];
	show("player", player, keys);
	show("guest", guest, keys);
	show("guest copy", copied("guest", guest), keys);
	show("player copy", copied("player", player), keys);
	printf("equal: guests %d, other guest %d, player and itself %d, two new %d, hash %d\n", [guest isEqual:same], [guest isEqual:[GK(GKPlayer) anonymousGuestPlayerWithIdentifier:@"other"]],
		[player isEqual:player], [player isEqual:[GK(GKPlayer) new]], guest.hash == same.hash);
	NSString *game = guest.gamePlayerID, *team = guest.teamPlayerID;
	printf("passing IDs: %lu %lu, same %d, stay %d, of another %d\n", game.length, team.length, [game isEqual:team], [game isEqual:same.gamePlayerID], [game isEqual:player.gamePlayerID]);
}

static void achievements(void)
{
	NSString *keys = @"identifier percentComplete isCompleted showsCompletionBanner isHidden playerID";
	GKPlayer *guest = [GK(GKPlayer) anonymousGuestPlayerWithIdentifier:@"g"];
	show("new achievement", [GK(GKAchievement) new], keys);
	GKAchievement *a = [[GK(GKAchievement) alloc] initWithIdentifier:@"a.b"];
	for (NSNumber *percent in @[ @0, @99.5, @100, @140, @-3 ]) { a.percentComplete = percent.doubleValue; printf("%g: %g completed %d\n", percent.doubleValue, a.percentComplete, a.completed); }
	a.percentComplete = 25;
	a.showsCompletionBanner = NO;
	printf("%s, player %s, for a guest %s, for an ID %s\n", text(a), text(a.player.alias), text(((GKAchievement *)[[GK(GKAchievement) alloc] initWithIdentifier:@"x" player:guest]).player.alias), text([[GK(GKAchievement) alloc] initWithIdentifier:@"x" forPlayer:@"p"]));
	printf("dated now %d, equal %d\n", fabs(a.lastReportedDate.timeIntervalSinceNow) < 5, [a isEqual:[[GK(GKAchievement) alloc] initWithIdentifier:@"a.b"]]);
	show("achievement copy", copied("achievement", a), keys);
	show("description", [GK(GKAchievementDescription) new], @"identifier groupIdentifier title achievedDescription unachievedDescription maximumPoints isHidden isReplayable releaseState rarityPercent");
	copied("achievement description", [GK(GKAchievementDescription) new]);
}

static void scores(void)
{
	NSString *keys = @"value formattedValue leaderboardIdentifier category context rank shouldSetDefaultLeaderboard player";
	GKScore *score = [[GK(GKScore) alloc] initWithLeaderboardIdentifier:@"board"];
	show("new score", score, keys);
	raised("no value", ^{ [GK(GKScore) reportScores:@[ score ] withCompletionHandler:nil]; });
	score.value = 1234567, score.context = 9, score.shouldSetDefaultLeaderboard = YES;
	show("score", score, keys);
	show("score copy", copied("score", score), keys);
	raised("no board", ^{ [GK(GKScore) reportScores:@[ [GK(GKScore) new] ] withCompletionHandler:nil]; });
	show("score by category", [[GK(GKScore) alloc] initWithCategory:@"cat"], keys);
	printf("for an ID %s\n", text([[GK(GKScore) alloc] initWithLeaderboardIdentifier:@"x" forPlayer:@"p"]));
	GKLeaderboard *board = [GK(GKLeaderboard) new];
	NSString *boardKeys = @"timeScope playerScope range identifier category title groupIdentifier scores maxRange localPlayerScore loading type startDate nextStartDate duration baseLeaderboardID";
	show("leaderboard", board, boardKeys);
	board.category = @"c";
	show("leaderboard", board, boardKeys);
	NSRange ranges[] = { { 0, 5 }, { 1, 100 }, { 1, 101 }, { 7, 0 }, { 500, 3 } };
	for (int i = 0; i < 5; i++) {
		NSRange range = ranges[i];
		raised(NSStringFromRange(range).UTF8String, ^{ board.range = range; });
		printf("  now %s\n", NSStringFromRange(board.range).UTF8String);
	}
	GKLeaderboard *ours = [[GK(GKLeaderboard) alloc] initWithPlayers:@[ [GK(GKPlayer) new] ]];
	raised("players' board", ^{ ours.range = NSMakeRange(0, 5); });
	printf("  now %s\n", NSStringFromRange(ours.range).UTF8String);
	show("leaderboard score", [GK(GKLeaderboardScore) new], @"player value context leaderboardID");
	GKLeaderboardSet *set = [GK(GKLeaderboardSet) new];
	set.identifier = @"q";
	printf("%s\n", text(set));
	show("set copy", copied("set", set), @"identifier title groupIdentifier");
}

static void matches(void)
{
	NSString *keys = @"minPlayers maxPlayers playerGroup playerAttributes recipients inviteMessage defaultNumberOfPlayers restrictToAutomatch playersToInvite queueName properties recipientProperties";
	GKMatchRequest *request = [GK(GKMatchRequest) new];
	show("request", request, keys);
	printf("%s\n", text(request));
	request.minPlayers = 0, request.maxPlayers = 99, request.playerGroup = 7, request.playerAttributes = 0xF0, request.defaultNumberOfPlayers = 200, request.inviteMessage = @"play";
	request.playersToInvite = @[ @"p" ], request.queueName = @"queue", request.properties = @{ @"skill": @3 };
	show("request copy", [request copy], keys);
	for (int type = 0; type < 4; type++) printf("type %d: %lu\n", type, [GK(GKMatchRequest) maxPlayersAllowedForMatchOfType:type]);
	GKMatch *match = [GK(GKMatch) new];
	show("match", match, @"players expectedPlayerCount playerIDs properties playerProperties delegate");
	NSError *error = nil;
	BOOL sent = [match sendDataToAllPlayers:NSData.data withDataMode:GKMatchSendDataReliable error:&error];
	printf("sent to all %d %s\n", sent, text(error));
	sent = [match sendData:NSData.data toPlayers:@[ @"p" ] withDataMode:GKMatchSendDataReliable error:&error];
	printf("sent to IDs %d\n", sent), failed("  why", error);
	printf("chat %s, voice allowed %d\n", text([match voiceChatWithName:@"x"]), [GK(GKVoiceChat) isVoIPAllowed]);
	show("voice chat", [GK(GKVoiceChat) new], @"name volume active players playerIDs");

	GKTurnBasedMatch *turns = [GK(GKTurnBasedMatch) new];
	show("turn-based match", turns, @"matchID creationDate participants status currentParticipant matchData message matchDataMaximumSize exchanges activeExchanges completedExchanges exchangeDataMaximumSize exchangeMaxInitiatedExchangesPerPlayer");
	turns.message = @"hello";
	[turns setLocalizableMessageWithKey:@"key" arguments:nil];
	printf("message %s\n", text(turns.message));
	raised("no match ID", ^{ [GK(GKTurnBasedMatch) loadMatchWithID:nil withCompletionHandler:nil]; });
	raised("quit without data", ^{ [turns participantQuitInTurnWithOutcome:GKTurnBasedMatchOutcomeQuit nextParticipants:@[] turnTimeout:0 matchData:nil completionHandler:nil]; });
	raised("quit for nobody", ^{ [turns participantQuitInTurnWithOutcome:GKTurnBasedMatchOutcomeQuit nextParticipants:@[] turnTimeout:0 matchData:NSData.data completionHandler:nil]; });
	raised("no outcome", ^{ [turns participantQuitInTurnWithOutcome:GKTurnBasedMatchOutcomeNone nextParticipants:@[] turnTimeout:0 matchData:NSData.data completionHandler:nil]; });
	raised("no outcome, out of turn", ^{ [turns participantQuitOutOfTurnWithOutcome:GKTurnBasedMatchOutcomeNone withCompletionHandler:nil]; });
	raised("end without data", ^{ [turns endMatchInTurnWithMatchData:nil completionHandler:nil]; });
}

static void gone(void)
{
	/* What was given up answers at once, on every system. */
	[GK(GKGameSession) loadSessionsInContainer:nil completionHandler:^(NSArray *sessions, NSError *error) { failed("sessions", error); }];
	[GK(GKGameSession) loadSessionWithIdentifier:@"x" completionHandler:^(GKGameSession *session, NSError *error) { failed("session", error); }];
	[GK(GKGameSession) removeSessionWithIdentifier:@"x" completionHandler:^(NSError *error) { failed("remove session", error); }];
	[GK(GKCloudPlayer) getCurrentSignedInPlayerForContainer:nil completionHandler:^(GKCloudPlayer *player, NSError *error) { failed("cloud player", error); }];
	GKGameSession *session = [GK(GKGameSession) new];
	show("session", session, @"identifier title owner players lastModifiedDate lastModifiedPlayer maxNumberOfConnectedPlayers badgedPlayers");
	[session saveData:NSData.data completionHandler:^(NSData *data, NSError *error) { failed("save", error); }];
	[session loadDataWithCompletionHandler:^(NSData *data, NSError *error) { failed("load", error); }];
	printf("connected %s\n", text([session playersWithConnectionState:GKConnectionStateConnected]));
	[(GKAchievement *)[GK(GKAchievement) new] selectChallengeablePlayerIDs:nil withCompletionHandler:^(NSArray *players, NSError *error) { failed("challengeable IDs", error); }];
	[(GKAchievementDescription *)[GK(GKAchievementDescription) new] loadImageWithCompletionHandler:^(NSImage *image, NSError *error) { printf("achievement image %s %ld %lu\n", text(error.domain), (long)error.code, error.userInfo.count); }];
}

static void codes(void)
{
	NSArray<NSString *> *alphabet = [GK(GKGameActivity) validPartyCodeAlphabet];
	printf("party codes: %s\n", [alphabet componentsJoinedByString:@""].UTF8String);
	for (NSString *code in @[ @"", @"-", @"2-2", @"22-22", @"CFGH-JMPQ", @"CFGH-JMP", @"CFGHJM-PQRVWX", @"CFGHJMP-QRVWX22", @"cfgh-jmpq", @"ABCD-CFGH", @"CFGHJMPQ", @"CF-GH-JM", @"CFGH JMPQ", @" CFGH-JMPQ" ])
		printf("  '%s' %d\n", code.UTF8String, [GK(GKGameActivity) isValidPartyCode:code]);
}

static void constants(void)
{
#define STRINGS(X) X(GKErrorDomain) X(GKGameSessionErrorDomain) X(GKPlayerIDNoLongerAvailable) X(GKPlayerDidChangeNotificationName) X(GKPlayerAuthenticationDidChangeNotificationName) X(GKSessionErrorDomain) X(GKVoiceChatServiceErrorDomain)
#define PRINT(name) printf("%s = %s\n", #name, text(CONSTANT(NSString *, name)));
	STRINGS(PRINT)
#define NUMBERS(X) X(GKTurnTimeoutDefault) X(GKTurnTimeoutNone) X(GKExchangeTimeoutDefault) X(GKExchangeTimeoutNone)
#define PRINTNUMBER(name) printf("%s = %g\n", #name, *(double *)constantNamed(#name));
	NUMBERS(PRINTNUMBER)
}

static void panels(void)
{
	/* (only made: nothing is shown) */
	GKMatchRequest *request = [GK(GKMatchRequest) new];
	NSString *keys = @"viewState leaderboardIdentifier leaderboardTimeScope";
	show("game center, state", [[GK(GKGameCenterViewController) alloc] initWithState:GKGameCenterViewControllerStateAchievements], keys);
	show("game center, board", [[GK(GKGameCenterViewController) alloc] initWithLeaderboardID:@"b" playerScope:0 timeScope:1], keys);
	show("game center, achievement", [[GK(GKGameCenterViewController) alloc] initWithAchievementID:@"a"], keys);
	show("game center, set", [[GK(GKGameCenterViewController) alloc] initWithLeaderboardSetID:@"s"], keys);
	show("game center, player", [[GK(GKGameCenterViewController) alloc] initWithPlayer:[GK(GKPlayer) new]], keys);
	GKLeaderboard *board = [GK(GKLeaderboard) new];
	board.identifier = @"i";
	show("game center, a board", [[GK(GKGameCenterViewController) alloc] initWithLeaderboard:board playerScope:0], keys);
	printf("without asking for a player: %s\n", text([GK(GKGameCenterViewController) new]));
	GKMatchmakerViewController *maker = [[GK(GKMatchmakerViewController) alloc] initWithMatchRequest:request];
	printf("same request %d\n", maker.matchRequest == request);
	show("matchmaker", maker, @"hosted matchmakingMode canStartWithMinimumPlayers");
	request.restrictToAutomatch = YES;
	show("matchmaker, automatch", [[GK(GKMatchmakerViewController) alloc] initWithMatchRequest:request], @"matchmakingMode");
	show("turn-based matchmaker", [[GK(GKTurnBasedMatchmakerViewController) alloc] initWithMatchRequest:request], @"showExistingMatches matchmakingMode");
	GKAccessPoint *point = [GK(GKAccessPoint) shared];
	show("access point", point, @"active visible isPresentingGameCenter showHighlights location frameInScreenCoordinates parentWindow");
	for (Class class in @[ GK(GKGameCenterViewController), GK(GKMatchmakerViewController), GK(GKTurnBasedMatchmakerViewController), GK(GKAchievementViewController), GK(GKLeaderboardViewController), GK(GKChallengesViewController), GK(GKFriendRequestComposeViewController) ])
		printf("%s: a view controller %d, for the dialog %d\n", class_getName(class), [class isSubclassOfClass:NSViewController.class], [class conformsToProtocol:@protocol(GKViewController)]);
	printf("recipients %lu\n", [GK(GKFriendRequestComposeViewController) maxNumberOfRecipients]);
	printf("one dialog controller %d\n", [GK(GKDialogController) sharedDialogController] == [GK(GKDialogController) sharedDialogController]);
}

int main(void)
{
	setvbuf(stdout, NULL, _IONBF, 0);
	char *why = NULL;
	const char *quiet = "(version 1)(allow default)(deny network*)(deny mach-lookup)(allow mach-lookup (global-name \"com.apple.logd\") (global-name \"com.apple.system.logger\")"
		" (global-name \"com.apple.cfprefsd.agent\") (global-name \"com.apple.cfprefsd.daemon\"))(deny file-write* (subpath \"/Users\"))";
	/* (Finch's has nobody to talk to, and is recognized before it is loaded by where it is) */
	const char *path = getenv("DYLD_FRAMEWORK_PATH");
	BOOL finch = access("/System/Library/PrivateFrameworks/GameCenterFoundation.framework", F_OK) != 0;
	for (NSString *folder in [@(path ?: "") componentsSeparatedByString:@":"]) finch |= access([folder stringByAppendingPathComponent:@"GameKit.framework/GameKit"].fileSystemRepresentation, F_OK) == 0;
	if (!finch && sandbox_init(quiet, 0, &why) != 0) { printf("not sealed: %s\n", why); return 1; }
	gameKit = dlopen("/System/Library/Frameworks/GameKit.framework/GameKit", RTLD_NOW);
	if (!gameKit) { printf("no GameKit: %s\n", dlerror()); return 1; }
	Dl_info info;
	dladdr((__bridge void *)GK(GKPlayer), &info);
	fprintf(stderr, "GKPlayer from %s\n", info.dli_fname);
	@autoreleasepool { constants(); }
	@autoreleasepool { players(); }
	@autoreleasepool { achievements(); }
	@autoreleasepool { scores(); }
	@autoreleasepool { matches(); }
	@autoreleasepool { gone(); }
	@autoreleasepool { codes(); }
	@autoreleasepool { panels(); }
	return 0;
}
