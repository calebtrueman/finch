/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The panels of Game Center. Nobody is signed in, so each of them says just that, and its button
 * tells the delegate that the player is done. Banners need no one signed in and are shown.
 */
#import "GK_Finch.h"

static NSString *const signedOut = @"You aren’t signed in to Game Center.";

static NSView *signedOutView(id target, SEL action)
{
	NSView *view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 420, 160)];
	NSTextField *text = [NSTextField labelWithString:signedOut];
	text.alignment = NSTextAlignmentCenter;
	text.frame = NSMakeRect(20, 90, 380, 20);
	text.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin | NSViewMaxYMargin;
	NSButton *done = [NSButton buttonWithTitle:@"Done" target:target action:action];
	done.frame = NSMakeRect(165, 30, 90, 32);
	done.keyEquivalent = @"\r";
	done.autoresizingMask = NSViewMinXMargin | NSViewMaxXMargin | NSViewMaxYMargin;
	[view addSubview:text];
	[view addSubview:done];
	return view;
}
/* The view of a panel, and what its button does. */
#define PANEL(...) \
	- (void)loadView { self.view = signedOutView(self, @selector(finchDone:)); } \
	- (void)finchDone:(id)sender { __VA_ARGS__; }

__attribute__((visibility("hidden")))
@interface GKFinchSignedOut : NSViewController
@property (copy) void (^done)(NSViewController *);
@end
@implementation GKFinchSignedOut
PANEL(if (self.done) self.done(self))
@end

NSViewController *GKFinchSignedOutController(void (^done)(NSViewController *))
{
	GKFinchSignedOut *controller = [GKFinchSignedOut new];
	controller.done = done;
	return controller;
}

@implementation GKDialogController {
	__weak NSWindow *_parentWindow;
}
+ (GKDialogController *)sharedDialogController
{
	static GKDialogController *controller;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ controller = [GKDialogController new]; });
	return controller;
}
- (NSWindow *)parentWindow { return _parentWindow; }
- (void)setParentWindow:(NSWindow *)window { _parentWindow = window; }
/* A panel for a player there isn't stays shut; the user is told why. */
- (BOOL)presentViewController:(NSViewController<GKViewController> *)controller
{
	if (!controller) return NO;
	NSAlert *alert = [NSAlert new];
	alert.messageText = signedOut;
	if (_parentWindow) [alert beginSheetModalForWindow:_parentWindow completionHandler:nil];
	else [alert runModal];
	return NO;
}
- (void)dismiss:(id)sender {}
@end

@implementation GKGameCenterViewController {
	__weak id<GKGameCenterControllerDelegate> _gameCenterDelegate;
	GKGameCenterViewControllerState _viewState;
	GKLeaderboardTimeScope _leaderboardTimeScope;
	NSString *_leaderboardIdentifier;
}
- (GKGameCenterViewControllerState)viewState { return _viewState; }
- (void)setViewState:(GKGameCenterViewControllerState)state { _viewState = state; }
- (GKLeaderboardTimeScope)leaderboardTimeScope { return _leaderboardTimeScope; }
- (void)setLeaderboardTimeScope:(GKLeaderboardTimeScope)scope { _leaderboardTimeScope = scope; }
- (NSString *)leaderboardIdentifier { return _leaderboardIdentifier; }
- (void)setLeaderboardIdentifier:(NSString *)identifier { _leaderboardIdentifier = [identifier copy]; }
/* (macOS makes none for an app that hasn't asked for a player, except for a place it names) */
- (instancetype)init { return GKLocalPlayer.local.authenticateHandler ? [self initWithState:GKGameCenterViewControllerStateDefault] : nil; }
- (instancetype)initWithState:(GKGameCenterViewControllerState)state
{
	if ((self = [super initWithNibName:nil bundle:nil])) _viewState = state, _leaderboardTimeScope = GKLeaderboardTimeScopeAllTime;
	return self;
}
- (instancetype)initForPlaceIn:(GKGameCenterViewControllerState)state
{
	if ((self = [self initWithState:state])) _leaderboardTimeScope = GKLeaderboardTimeScopeToday;
	return self;
}
- (instancetype)initWithLeaderboardID:(NSString *)identifier playerScope:(GKLeaderboardPlayerScope)players timeScope:(GKLeaderboardTimeScope)time
{
	if ((self = [self initWithState:GKGameCenterViewControllerStateLeaderboards])) _leaderboardIdentifier = identifier, _leaderboardTimeScope = time;
	return self;
}
- (instancetype)initWithLeaderboard:(GKLeaderboard *)board playerScope:(GKLeaderboardPlayerScope)players { return [self initWithLeaderboardID:board.baseLeaderboardID playerScope:players timeScope:GKLeaderboardTimeScopeAllTime]; }
- (instancetype)initWithLeaderboardSetID:(NSString *)identifier { return [self initForPlaceIn:GKGameCenterViewControllerStateLeaderboards]; }
- (instancetype)initWithAchievementID:(NSString *)identifier { return [self initForPlaceIn:GKGameCenterViewControllerStateAchievements]; }
- (instancetype)initWithPlayer:(GKPlayer *)player { return [self initForPlaceIn:GKGameCenterViewControllerStateLocalPlayerProfile]; }
- (id<GKGameCenterControllerDelegate>)gameCenterDelegate { return _gameCenterDelegate; }
- (void)setGameCenterDelegate:(id<GKGameCenterControllerDelegate>)delegate { _gameCenterDelegate = delegate; }
- (NSString *)leaderboardCategory { return self.leaderboardIdentifier; }
- (void)setLeaderboardCategory:(NSString *)category { self.leaderboardIdentifier = category; }
PANEL([self.gameCenterDelegate gameCenterViewControllerDidFinish:self])
@end

@implementation GKLeaderboardViewController {
	__weak id<GKLeaderboardViewControllerDelegate> _leaderboardDelegate;
}
- (GKLeaderboardTimeScope)timeScope { return self.leaderboardTimeScope; }
- (void)setTimeScope:(GKLeaderboardTimeScope)scope { self.leaderboardTimeScope = scope; }
- (NSString *)category { return self.leaderboardIdentifier; }
- (void)setCategory:(NSString *)category { self.leaderboardIdentifier = category; }
- (id<GKLeaderboardViewControllerDelegate>)leaderboardDelegate { return _leaderboardDelegate; }
- (void)setLeaderboardDelegate:(id<GKLeaderboardViewControllerDelegate>)delegate { _leaderboardDelegate = delegate; }
PANEL([self.leaderboardDelegate leaderboardViewControllerDidFinish:self])
@end

@implementation GKAchievementViewController
@synthesize achievementDelegate = _achievementDelegate;
PANEL([self.achievementDelegate achievementViewControllerDidFinish:self])
@end

@implementation GKChallengesViewController
@synthesize challengeDelegate = _challengeDelegate;
PANEL([self.challengeDelegate challengesViewControllerDidFinish:self])
@end

@implementation GKFriendRequestComposeViewController {
	__weak id<GKFriendRequestComposeViewControllerDelegate> _composeViewDelegate;
}
+ (NSUInteger)maxNumberOfRecipients { return 3; }
- (void)setMessage:(NSString *)message {}
- (void)addRecipientPlayers:(NSArray<GKPlayer *> *)players {}
- (void)addRecipientsWithPlayerIDs:(NSArray<NSString *> *)playerIDs {}
- (void)addRecipientsWithEmailAddresses:(NSArray<NSString *> *)addresses {}
- (id<GKFriendRequestComposeViewControllerDelegate>)composeViewDelegate { return _composeViewDelegate; }
- (void)setComposeViewDelegate:(id<GKFriendRequestComposeViewControllerDelegate>)delegate { _composeViewDelegate = delegate; }
PANEL([self.composeViewDelegate friendRequestComposeViewControllerDidFinish:self])
@end

@implementation GKMatchmakerViewController
@synthesize matchmakerDelegate = _matchmakerDelegate, matchRequest = _matchRequest, hosted = _hosted, matchmakingMode = _matchmakingMode;
@synthesize canStartWithMinimumPlayers = _canStartWithMinimumPlayers, defaultInvitationMessage = _defaultInvitationMessage;
- (id)initWithMatchRequest:(GKMatchRequest *)request
{
	if (!(self = [super initWithNibName:nil bundle:nil])) return nil;
	_matchRequest = [request copy];
	if (request.restrictToAutomatch) _matchmakingMode = GKMatchmakingModeAutomatchOnly;
	return self;
}
- (id)initWithInvite:(GKInvite *)invite
{
	if ((self = [super initWithNibName:nil bundle:nil])) _hosted = invite.isHosted;
	return self;
}
- (void)addPlayersToMatch:(GKMatch *)match {}
- (void)setHostedPlayer:(GKPlayer *)player didConnect:(BOOL)connected {}
- (void)setHostedPlayer:(NSString *)playerID connected:(BOOL)connected {}
- (void)setHostedPlayerReady:(NSString *)playerID {}
PANEL([self.matchmakerDelegate matchmakerViewControllerWasCancelled:self])
@end

@implementation GKTurnBasedMatchmakerViewController {
	__weak id<GKTurnBasedMatchmakerViewControllerDelegate> _turnBasedMatchmakerDelegate;
	GKMatchRequest *_matchRequest;
	BOOL _showExistingMatches;
	GKMatchmakingMode _matchmakingMode;
}
- (id)initWithMatchRequest:(GKMatchRequest *)request
{
	if ((self = [super initWithNibName:nil bundle:nil])) _matchRequest = [request copy], _showExistingMatches = YES;
	return self;
}
- (id<GKTurnBasedMatchmakerViewControllerDelegate>)turnBasedMatchmakerDelegate { return _turnBasedMatchmakerDelegate; }
- (void)setTurnBasedMatchmakerDelegate:(id<GKTurnBasedMatchmakerViewControllerDelegate>)delegate { _turnBasedMatchmakerDelegate = delegate; }
- (BOOL)showExistingMatches { return _showExistingMatches; }
- (void)setShowExistingMatches:(BOOL)shows { _showExistingMatches = shows; }
- (GKMatchmakingMode)matchmakingMode { return _matchmakingMode; }
- (void)setMatchmakingMode:(GKMatchmakingMode)mode { _matchmakingMode = mode; }
PANEL([self.turnBasedMatchmakerDelegate turnBasedMatchmakerViewControllerWasCancelled:self])
@end

/* The corner button of Game Center: there for players who have signed in, so never to be seen. */
@implementation GKAccessPoint {
	__weak NSWindow *_parentWindow;
}
@synthesize active = _active, showHighlights = _showHighlights, location = _location;
+ (GKAccessPoint *)shared
{
	static GKAccessPoint *point;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		point = [GKAccessPoint new];
		point->_showHighlights = YES;
		point->_location = GKAccessPointLocationTopTrailing;
	});
	return point;
}
- (BOOL)isVisible { return NO; }
- (BOOL)isPresentingGameCenter { return NO; }
- (NSRect)frameInScreenCoordinates { return NSZeroRect; }
- (NSWindow *)parentWindow { return _parentWindow; }
- (void)setParentWindow:(NSWindow *)window { _parentWindow = window; }

static void trigger(void (^handler)(void))
{
	GKFinchLater(^{
		NSAlert *alert = [NSAlert new];
		alert.messageText = signedOut;
		[alert runModal];
		if (handler) handler();
	});
}
- (void)triggerAccessPointWithHandler:(void (^)(void))handler { trigger(handler); }
- (void)triggerAccessPointWithState:(GKGameCenterViewControllerState)state handler:(void (^)(void))handler { trigger(handler); }
- (void)triggerAccessPointWithAchievementID:(NSString *)identifier handler:(void (^)(void))handler { trigger(handler); }
- (void)triggerAccessPointWithLeaderboardSetID:(NSString *)identifier handler:(void (^)(void))handler { trigger(handler); }
- (void)triggerAccessPointWithLeaderboardID:(NSString *)identifier playerScope:(GKLeaderboardPlayerScope)players timeScope:(GKLeaderboardTimeScope)time handler:(void (^)(void))handler { trigger(handler); }
- (void)triggerAccessPointWithPlayer:(GKPlayer *)player handler:(void (^)(void))handler { trigger(handler); }
- (void)triggerAccessPointForPlayTogetherWithHandler:(void (^)(void))handler { trigger(handler); }
- (void)triggerAccessPointForChallengesWithHandler:(void (^)(void))handler { trigger(handler); }
- (void)triggerAccessPointForFriendingWithHandler:(void (^)(void))handler { trigger(handler); }
- (void)triggerAccessPointForArcadeWithHandler:(void (^)(void))handler { trigger(handler); }
- (void)triggerAccessPointWithChallengeDefinitionID:(NSString *)identifier handler:(void (^)(void))handler { trigger(handler); }
@end

@implementation GKNotificationBanner
+ (void)showBannerWithTitle:(NSString *)title message:(NSString *)message completionHandler:(void (^)(void))handler { [self showBannerWithTitle:title message:message duration:5 completionHandler:handler]; }
+ (void)showBannerWithTitle:(NSString *)title message:(NSString *)message duration:(NSTimeInterval)duration completionHandler:(void (^)(void))handler
{
	GKFinchLater(^{
		NSRect screen = NSScreen.mainScreen.visibleFrame, frame = NSMakeRect(NSMidX(screen) - 170, NSMaxY(screen) - 74, 340, 60);
		NSPanel *panel = [[NSPanel alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
		panel.releasedWhenClosed = NO;
		panel.level = NSStatusWindowLevel;
		panel.opaque = NO;
		panel.backgroundColor = NSColor.clearColor;
		NSBox *box = [[NSBox alloc] initWithFrame:NSMakeRect(0, 0, 340, 60)];
		box.boxType = NSBoxCustom;
		box.cornerRadius = 14;
		box.borderWidth = 0;
		box.fillColor = NSColor.windowBackgroundColor;
		panel.contentView = box;
		NSArray<NSString *> *lines = @[ title ?: @"", message ?: @"" ];
		for (NSUInteger i = 0; i < 2; i++) {
			NSTextField *line = [NSTextField labelWithString:lines[i]];
			line.font = i == 0 ? [NSFont boldSystemFontOfSize:13] : [NSFont systemFontOfSize:12];
			line.lineBreakMode = NSLineBreakByTruncatingTail;
			line.frame = NSMakeRect(16, i == 0 ? 32 : 12, 308, 18);
			[box addSubview:line];
		}
		[panel orderFrontRegardless];
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(duration, 0) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
			[panel close];
			if (handler) handler();
		});
	});
}
@end
