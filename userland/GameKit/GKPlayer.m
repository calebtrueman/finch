/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Players. The local one hasn't signed in and can't: its handler hears that signing in was
 * "canceled or disabled", as on a Mac where the user has declined to.
 */
#import "GK_Finch.h"
#import <CommonCrypto/CommonDigest.h>
#import <SystemConfiguration/SystemConfiguration.h>
#import <netinet/in.h>

#pragma clang diagnostic ignored "-Wobjc-protocol-method-implementation"

@implementation GKBasePlayer
- (NSString *)playerID { return nil; }
- (NSString *)displayName { return nil; }
- (id)copyWithZone:(NSZone *)zone { return [self.class new]; }
@end

@implementation GKCloudPlayer
+ (void)getCurrentSignedInPlayerForContainer:(NSString *)container completionHandler:(void (^)(GKCloudPlayer *, NSError *))handler
{
	if (handler) handler(nil, GKFinchError(GKErrorAPIObsolete));
}
- (NSString *)description { return [NSString stringWithFormat:@"<%@: %p>, id: %@, name: %@", self.class, self, self.playerID, self.displayName]; }
@end

@interface GKPlayer () <NSSecureCoding>
@end

@implementation GKPlayer {
	GKPlayerInternal *_internal;
}

- (instancetype)init { return [self initWithInternalRepresentation:nil]; }

- (instancetype)initWithInternalRepresentation:(GKPlayerInternal *)internal
{
	if ((self = [super init])) _internal = internal ?: [GKPlayerInternal new];
	return self;
}

+ (instancetype)anonymousGuestPlayerWithIdentifier:(NSString *)identifier
{
	GKAnonymousGuestPlayerInternal *guest = [GKAnonymousGuestPlayerInternal new];
	GKPlayerInternal *host = GKLocalPlayer.local.internal;
	guest[@"guestIdentifier"] = identifier;
	guest[@"hostPlayerInternal"] = host;
	/* ("(null)" stands for the host here on macOS too, as long as nobody has signed in) */
	guest[@"playerID"] = [NSString stringWithFormat:@"%@_%@", host[@"playerID"], identifier];
	guest[@"alias"] = [NSString stringWithFormat:@"Guest of %@", host[@"alias"]];
	return [[GKPlayer alloc] initWithInternalRepresentation:guest];
}

+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)initWithCoder:(NSCoder *)coder
{
	return [self initWithInternalRepresentation:[coder decodeObjectOfClasses:[NSSet setWithObjects:GKPlayerInternal.class, GKAnonymousGuestPlayerInternal.class, nil] forKey:@"internal"]];
}
- (void)encodeWithCoder:(NSCoder *)coder { [coder encodeObject:_internal forKey:@"internal"]; }
- (id)copyWithZone:(NSZone *)zone { return [[GKPlayer alloc] initWithInternalRepresentation:[_internal copy]]; }

- (BOOL)isEqual:(id)other
{
	return self == other || ([other isKindOfClass:GKPlayer.class] && [_internal[@"playerID"] isEqual:((GKPlayer *)other)->_internal[@"playerID"]]);
}
- (NSUInteger)hash { return [_internal[@"playerID"] hash]; }

- (GKPlayerInternal *)internal { return _internal; }
- (GKPlayerInternal *)plainRecord
{
	GKPlayerInternal *plain = [GKPlayerInternal new];
	for (NSString *key in GKPlayerInternal.secureCodedPropertyKeys) plain[key] = _internal[key];
	plain[@"alias"] = self.alias;
	return plain;
}
- (BOOL)isLocalPlayer { return self == GKLocalPlayer.local; }
- (NSString *)playerID { return _internal[@"playerID"]; }
- (NSString *)displayName { return _internal[@"alias"]; }
- (NSString *)alias { return _internal[@"alias"] ?: @"Unknown"; }
- (NSString *)guestIdentifier { return _internal[@"guestIdentifier"]; }
- (BOOL)isInvitable { return NO; }
- (BOOL)isFriend { return NO; }

/* Only Game Center knows a player's lasting IDs. Until it has told them, macOS makes some up that hold for this process. */
- (NSString *)passingIDFor:(NSString *)scope
{
	NSString *text = [NSString stringWithFormat:@"%@:%@:%@:%d", scope, self.playerID ?: @"UnknownID", NSBundle.mainBundle.bundleIdentifier, getpid()];
	NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
	uint8_t digest[CC_SHA256_DIGEST_LENGTH];
	CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
	NSMutableString *hex = [NSMutableString string];
	for (size_t i = 0; i < sizeof(digest); i++) [hex appendFormat:@"%02X", digest[i]];
	return hex;
}
- (NSString *)gamePlayerID { return [self passingIDFor:@"game"]; }
- (NSString *)teamPlayerID { return [self passingIDFor:@"team"]; }
- (BOOL)scopedIDsArePersistent { return NO; }

- (NSString *)conciseDescription { return [NSString stringWithFormat:@"playerID:%@ alias:%@", self.playerID, _internal[@"alias"]]; }
- (NSString *)description { return [NSString stringWithFormat:@"<%@: %p>(alias:%@ name:%@)", self.class, self, self.alias, self.displayName]; }

- (void)loadPhotoForSize:(GKPhotoSize)size withCompletionHandler:(void (^)(NSImage *, NSError *))handler { GKFinchAnswer(handler, nil, GKFinchNotSignedIn); }

+ (void)loadPlayersForIdentifiers:(NSArray<NSString *> *)identifiers withCompletionHandler:(void (^)(NSArray<GKPlayer *> *, NSError *))handler
{
	GKFinchAnswer(handler, nil, GKFinchNotSignedIn);
}
@end

@implementation GKLocalPlayer {
	void (^_authenticateHandler)(NSViewController *, NSError *);
	NSHashTable *_listeners;
}

+ (GKLocalPlayer *)local
{
	static GKLocalPlayer *player;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ player = [[GKLocalPlayer alloc] initWithInternalRepresentation:nil]; });
	return player;
}
+ (GKLocalPlayer *)localPlayer { return self.local; }

- (BOOL)isAuthenticated { return NO; }
- (BOOL)isUnderage { return NO; }
- (BOOL)isMultiplayerGamingRestricted { return NO; }
- (BOOL)isPersonalizedCommunicationRestricted { return NO; }
- (NSArray<NSString *> *)friends { return GKFinchNoIDs; }

- (void (^)(NSViewController *, NSError *))authenticateHandler { @synchronized (self) { return _authenticateHandler; } }
- (void)setAuthenticateHandler:(void (^)(NSViewController *, NSError *))handler
{
	handler = [handler copy];
	@synchronized (self) { _authenticateHandler = handler; }
	GKFinchAnswer(handler, nil, GKFinchError(GKErrorCancelled));
}
- (void)authenticateWithCompletionHandler:(void (^)(NSError *))handler { GKFinchAnswer(handler, GKFinchError(GKErrorCancelled)); }

- (void)registerListener:(id<GKLocalPlayerListener>)listener
{
	@synchronized (self) {
		if (!_listeners) _listeners = [NSHashTable weakObjectsHashTable];
		if (listener) [_listeners addObject:listener];
	}
}
- (void)unregisterListener:(id<GKLocalPlayerListener>)listener { @synchronized (self) { [_listeners removeObject:listener]; } }
- (void)unregisterAllListeners { @synchronized (self) { [_listeners removeAllObjects]; } }

- (void)loadRecentPlayersWithCompletionHandler:(void (^)(NSArray<GKPlayer *> *, NSError *))handler { GKFinchAnswer(handler, nil, GKFinchNotSignedIn); }
- (void)loadFriendPlayersWithCompletionHandler:(void (^)(NSArray<GKPlayer *> *, NSError *))handler { [self loadRecentPlayersWithCompletionHandler:handler]; }
- (void)loadChallengableFriendsWithCompletionHandler:(void (^)(NSArray<GKPlayer *> *, NSError *))handler { GKFinchAnswer(handler, nil, GKFinchNotSignedIn); }
- (void)loadFriendsWithCompletionHandler:(void (^)(NSArray<NSString *> *, NSError *))handler { if (handler) handler(nil, GKFinchError(GKErrorAPIObsolete)); }

- (void)fetchItemsForIdentityVerificationSignature:(void (^)(NSURL *, NSData *, NSData *, uint64_t, NSError *))handler { GKFinchAnswer(handler, nil, nil, nil, 0, GKFinchNotSignedIn); }
- (void)generateIdentityVerificationSignatureWithCompletionHandler:(void (^)(NSURL *, NSData *, NSData *, uint64_t, NSError *))handler { [self fetchItemsForIdentityVerificationSignature:handler]; }

- (void)loadDefaultLeaderboardIdentifierWithCompletionHandler:(void (^)(NSString *, NSError *))handler { GKFinchAnswer(handler, nil, GKFinchNotSignedIn); }
- (void)loadDefaultLeaderboardCategoryIDWithCompletionHandler:(void (^)(NSString *, NSError *))handler { GKFinchAnswer(handler, nil, GKFinchNotSignedIn); }
- (void)setDefaultLeaderboardIdentifier:(NSString *)identifier completionHandler:(void (^)(NSError *))handler { GKFinchAnswer(handler, GKFinchNotSignedIn); }
- (void)setDefaultLeaderboardCategoryID:(NSString *)identifier completionHandler:(void (^)(NSError *))handler { GKFinchAnswer(handler, GKFinchNotSignedIn); }

static BOOL online(void)
{
	struct sockaddr_in any = { .sin_len = sizeof(any), .sin_family = AF_INET };
	SCNetworkReachabilityRef reach = SCNetworkReachabilityCreateWithAddress(NULL, (struct sockaddr *)&any);
	SCNetworkReachabilityFlags flags = 0;
	BOOL yes = reach && SCNetworkReachabilityGetFlags(reach, &flags) && (flags & kSCNetworkReachabilityFlagsReachable) && !(flags & kSCNetworkReachabilityFlagsConnectionRequired);
	if (reach) CFRelease(reach);
	return yes;
}

- (void)loadFriendsAuthorizationStatus:(void (^)(GKFriendsAuthorizationStatus, NSError *))handler
{
	/* (without a player there is no answer from Game Center, which reads as "not determined") */
	NSError *error = online() ? nil : GKFinchError(GKErrorCommunicationsFailure);
	GKFinchAnswer(handler, GKFriendsAuthorizationStatusNotDetermined, error);
}
- (void)loadFriends:(void (^)(NSArray<GKPlayer *> *, NSError *))handler
{
	NSString *why = [NSBundle.mainBundle objectForInfoDictionaryKey:@"NSGKFriendListUsageDescription"];
	NSError *error = GKFinchError(!online() ? GKErrorCommunicationsFailure : why.length == 0 ? GKErrorFriendListDescriptionMissing : GKErrorNotAuthenticated);
	GKFinchAnswer(handler, nil, error);
}
- (void)loadFriendsWithIdentifiers:(NSArray<NSString *> *)identifiers completionHandler:(void (^)(NSArray<GKPlayer *> *, NSError *))handler { [self loadFriends:handler]; }

- (BOOL)isPresentingFriendRequestViewController { return NO; }
- (BOOL)presentFriendRequestCreatorFromWindow:(NSWindow *)window error:(NSError **)error
{
	if (error) *error = GKFinchError(GKErrorFriendRequestNotAvailable);
	return NO;
}
- (BOOL)presentFriendRequestCreatorFromViewController:(NSViewController *)controller error:(NSError **)error { return [self presentFriendRequestCreatorFromWindow:nil error:error]; }

/* Saved games are files in the player's iCloud Drive, which Finch has none of. */
- (void)fetchSavedGamesWithCompletionHandler:(void (^)(NSArray<GKSavedGame *> *, NSError *))handler { GKFinchAnswer(handler, nil, GKFinchError(GKErrorUbiquityContainerUnavailable)); }
- (void)saveGameData:(NSData *)data withName:(NSString *)name completionHandler:(void (^)(GKSavedGame *, NSError *))handler
{
	if (name.length > 0) GKFinchAnswer(handler, nil, GKFinchError(GKErrorUbiquityContainerUnavailable));
	else if (handler) handler(nil, GKFinchError(GKErrorInvalidParameter));
}
/* (what isn't there is as good as deleted) */
- (void)deleteSavedGamesWithName:(NSString *)name completionHandler:(void (^)(NSError *))handler { GKFinchAnswer(handler, nil); }
- (void)resolveConflictingSavedGames:(NSArray<GKSavedGame *> *)games withData:(NSData *)data completionHandler:(void (^)(NSArray<GKSavedGame *> *, NSError *))handler
{
	if (games.firstObject.name) GKFinchAnswer(handler, nil, GKFinchError(GKErrorUbiquityContainerUnavailable));
	else if (handler) handler(nil, GKFinchError(GKErrorInvalidParameter));
}
@end

@implementation GKSavedGame
- (NSString *)name { return nil; }
- (NSString *)deviceName { return nil; }
- (NSDate *)modificationDate { return nil; }
- (id)copyWithZone:(NSZone *)zone { return [self.class new]; }
- (void)loadDataWithCompletionHandler:(void (^)(NSData *, NSError *))handler { GKFinchAnswer(handler, nil, GKFinchError(GKErrorUbiquityContainerUnavailable)); }
- (NSString *)description { return [NSString stringWithFormat:@"<%@: %p>, name = %@, deviceName = %@, modificationDate = %@", self.class, self, self.name, self.deviceName, self.modificationDate]; }
@end
