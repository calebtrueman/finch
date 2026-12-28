/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What a game hears from Finch's GameKit, where nobody is signed in to Game Center. macOS's is
 * never asked (that would be somebody's account): what it answers is written here as it was read
 * from it, and the test does nothing with macOS's own.
 */
#import <GameKit/GameKit.h>
#include <dlfcn.h>
#include <objc/runtime.h>
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
#pragma clang diagnostic ignored "-Wnonnull"

static int checks, failures, waiting;
static void check(BOOL good, const char *what)
{
	checks++;
	if (!good) failures++, printf("FAILED: %s\n", what);
}
static BOOL is(NSError *error, NSInteger code) { return [error.domain isEqual:GKErrorDomain] && error.code == code && error.localizedDescription.length > 0; }

/* Each is asked, must not answer before the asking returns, and answers once on the main thread. */
static BOOL asking;
static void heard(const char *what, NSInteger code, id result, NSError *error)
{
	waiting--;
	if (asking || !NSThread.isMainThread) check(NO, [NSString stringWithFormat:@"%s: too early or on another thread", what].UTF8String);
	check(!result && (code < 0 ? error == nil : is(error, code)), [NSString stringWithFormat:@"%s: %@ %@", what, result, error].UTF8String);
}
#define ASK(code, ...) ({ waiting++; asking = YES; __VA_ARGS__; asking = NO; })
#define WITH(what, code) ^(id result, NSError *error) { heard(what, code, result, error); }
#define JUST(what, code) ^(NSError *error) { heard(what, code, nil, error); }

@interface Delegate : NSObject <GKGameCenterControllerDelegate, GKMatchmakerViewControllerDelegate, GKLocalPlayerListener>
@property int finished, cancelled;
@end
@implementation Delegate
- (void)gameCenterViewControllerDidFinish:(GKGameCenterViewController *)controller { self.finished++; }
- (void)matchmakerViewControllerWasCancelled:(GKMatchmakerViewController *)controller { self.cancelled++; }
- (void)matchmakerViewController:(GKMatchmakerViewController *)controller didFailWithError:(NSError *)error {}
@end

static void press(NSView *view)
{
	for (NSView *each in view.subviews) if ([each isKindOfClass:NSButton.class]) [(NSButton *)each performClick:nil];
}

int main(void)
{
	Dl_info info;
	dladdr((__bridge void *)GKPlayer.class, &info);
	if (strstr(info.dli_fname, "GameCenterFoundation")) { printf("macOS's own GameKit: not asked\n"); return 0; }
	@autoreleasepool {
		GKLocalPlayer *me = GKLocalPlayer.local;
		check(me == GKLocalPlayer.localPlayer, "one local player");
		check(!me.authenticated && !me.underage && !me.multiplayerGamingRestricted && !me.personalizedCommunicationRestricted, "nobody, and nothing restricted");
		check(!me.displayName && [me.alias isEqual:@"Unknown"] && !me.scopedIDsArePersistent, "no name");
		check([GKGameCenterViewController new] == nil, "no panel for a game that hasn't asked for a player");

		__block int changes = 0;
		[NSNotificationCenter.defaultCenter addObserverForName:GKPlayerAuthenticationDidChangeNotificationName object:nil queue:nil usingBlock:^(NSNotification *note) { changes++; }];
		ASK(2, me.authenticateHandler = ^(NSViewController *panel, NSError *error) { heard("sign in", GKErrorCancelled, panel, error); });
		check(me.authenticateHandler != nil, "the handler stays");
		ASK(2, [me authenticateWithCompletionHandler:JUST("sign in, the old way", 2)]);
		Delegate *delegate = [Delegate new];
		[me registerListener:delegate];
		[me unregisterListener:delegate];
		[me unregisterAllListeners];

		ASK(6, [me loadRecentPlayersWithCompletionHandler:WITH("recent players", 6)]);
		ASK(6, [me loadChallengableFriendsWithCompletionHandler:WITH("challengeable friends", 6)]);
		ASK(6, [me loadPhotoForSize:GKPhotoSizeSmall withCompletionHandler:WITH("photo", 6)]);
		ASK(6, [me fetchItemsForIdentityVerificationSignature:^(NSURL *url, NSData *signature, NSData *salt, uint64_t time, NSError *error) { heard("identity", 6, url ?: signature ?: salt, error); }]);
		ASK(6, [me loadDefaultLeaderboardIdentifierWithCompletionHandler:WITH("default leaderboard", 6)]);
		ASK(6, [me setDefaultLeaderboardIdentifier:@"b" completionHandler:JUST("set default leaderboard", 6)]);
		ASK(27, [me fetchSavedGamesWithCompletionHandler:WITH("saved games", 27)]);
		ASK(27, [me saveGameData:NSData.data withName:@"x" completionHandler:WITH("save a game", 27)]);
		ASK(-1, [me deleteSavedGamesWithName:@"x" completionHandler:JUST("delete a game", -1)]);
		/* (100 without the reason in Info.plist, 3 without a network) */
		ASK(100, [me loadFriends:^(NSArray *friends, NSError *error) { heard("friends", error.code == 3 ? 3 : 100, friends, error); }]);
		ASK(0, [me loadFriendsAuthorizationStatus:^(GKFriendsAuthorizationStatus status, NSError *error) { heard("friends' status", error ? 3 : -1, status ? @(status) : nil, error); }]);
		NSError *error = nil;
		check(![me presentFriendRequestCreatorFromWindow:nil error:&error] && is(error, GKErrorFriendRequestNotAvailable), "no friend requests");

		GKAchievement *achievement = [[GKAchievement alloc] initWithIdentifier:@"a"];
		ASK(6, [GKAchievement loadAchievementsWithCompletionHandler:WITH("achievements", 6)]);
		ASK(6, [GKAchievement reportAchievements:@[ achievement ] withCompletionHandler:JUST("report achievements", 6)]);
		ASK(6, [GKAchievement resetAchievementsWithCompletionHandler:JUST("reset achievements", 6)]);
		ASK(6, [GKAchievementDescription loadAchievementDescriptionsWithCompletionHandler:WITH("achievement descriptions", 6)]);
		GKPlayer *guest = [GKPlayer anonymousGuestPlayerWithIdentifier:@"g"];
		ASK(17, [GKAchievement reportAchievements:@[ [[GKAchievement alloc] initWithIdentifier:@"a" player:guest] ] withCompletionHandler:JUST("a guest's achievement", 17)]);

		GKScore *score = [[GKScore alloc] initWithLeaderboardIdentifier:@"b"];
		score.value = 3;
		ASK(6, [GKScore reportScores:@[ score ] withCompletionHandler:JUST("report scores", 6)]);
		ASK(6, [GKLeaderboard loadLeaderboardsWithIDs:nil completionHandler:WITH("leaderboards", 6)]);
		ASK(6, [GKLeaderboard submitScore:1 context:0 player:me leaderboardIDs:@[ @"b" ] completionHandler:JUST("submit", 6)]);
		GKLeaderboard *board = [GKLeaderboard new];
		ASK(6, [board loadScoresWithCompletionHandler:WITH("scores", 6)]);
		check(board.loading, "loading while it loads");
		ASK(6, [board loadEntriesForPlayerScope:0 timeScope:2 range:NSMakeRange(1, 10) completionHandler:^(GKLeaderboardEntry *mine, NSArray *entries, NSInteger count, NSError *error) { heard("entries", 6, mine ?: entries, error); }]);
		ASK(3, [board loadImageWithCompletionHandler:WITH("leaderboard image", 3)]);
		ASK(6, [GKLeaderboardSet loadLeaderboardSetsWithCompletionHandler:WITH("leaderboard sets", 6)]);
		ASK(6, [GKChallenge loadReceivedChallengesWithCompletionHandler:WITH("challenges", 6)]);
		ASK(6, [GKGameActivityDefinition loadGameActivityDefinitionsWithCompletionHandler:WITH("activities", 6)]);
		ASK(-1, [GKGameActivity checkPendingGameActivityExistenceWithCompletionHandler:^(BOOL exists) { heard("pending activity", -1, exists ? @1 : nil, nil); }]);

		GKMatchmaker *maker = GKMatchmaker.sharedMatchmaker;
		GKMatchRequest *request = [GKMatchRequest new];
		ASK(6, [maker findMatchForRequest:request withCompletionHandler:WITH("match", 6)]);
		ASK(6, [maker findPlayersForHostedRequest:request withCompletionHandler:WITH("hosted match", 6)]);
		ASK(6, [maker queryActivityWithCompletionHandler:^(NSInteger activity, NSError *error) { heard("activity", 6, activity ? @1 : nil, error); }]);
		ASK(2, [maker matchForInvite:nil completionHandler:WITH("match for no invite", 2)]);
		ASK(6, [GKTurnBasedMatch loadMatchesWithCompletionHandler:WITH("turn-based matches", 6)]);
		ASK(6, [GKTurnBasedMatch findMatchForRequest:request withCompletionHandler:WITH("turn-based match", 6)]);
		request.minPlayers = 1;
		request.maxPlayers = 99;
		ASK(13, [GKTurnBasedMatch findMatchForRequest:request withCompletionHandler:^(GKTurnBasedMatch *match, NSError *error) {
			heard("bad request", 13, match, error);
			check([error.userInfo[NSMultipleUnderlyingErrorsKey] count] == 2, "both of what's wrong with the request");
		}]);

		/* (on macOS a Mac that forbids multiplayer games says so here instead) */
		GKTurnBasedMatch *turns = [GKTurnBasedMatch new];
		for (int data = 0; data < 2; data++) {
			NSString *reason = nil;
			@try { [turns endTurnWithNextParticipants:@[] turnTimeout:0 matchData:data ? NSData.data : nil completionHandler:nil]; }
			@catch (NSException *e) { reason = e.reason; }
			check([reason isEqual:data ? @"invalid list of nextParticipants" : @"nil matchData"], "a turn for nobody");
		}

		/* Panels: made, and their button tells the delegate. No window is shown. */
		GKGameCenterViewController *panel = [GKGameCenterViewController new];
		panel.gameCenterDelegate = delegate;
		press(panel.view);
		GKMatchmakerViewController *matches = [[GKMatchmakerViewController alloc] initWithMatchRequest:[GKMatchRequest new]];
		matches.matchmakerDelegate = delegate;
		press(matches.view);
		check(delegate.finished == 1 && delegate.cancelled == 1, "the panels' buttons");
		__block int composed = 0;
		press([achievement challengeComposeControllerWithMessage:@"m" players:nil completion:^(NSViewController *controller, BOOL issued, NSArray *ids) { composed += !issued; }].view);
		check(composed == 1, "the challenge panel's button");
		GKAccessPoint.shared.active = YES;
		check(GKAccessPoint.shared.active && !GKAccessPoint.shared.visible, "the access point is never seen");

		NSDate *end = [NSDate dateWithTimeIntervalSinceNow:20];
		while (waiting > 0 && end.timeIntervalSinceNow > 0) [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
		check(waiting == 0, "everything answered");
		check(changes == 0 && !me.authenticated, "still nobody");
	}
	printf("%d checks, %d failed\n", checks, failures);
	return failures != 0;
}
