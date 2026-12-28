/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Constants, errors, and the records behind the objects, with the names macOS's archives have. */
#import "GK_Finch.h"

NSString *GKErrorDomain = @"GKErrorDomain";
NSString *GKGameSessionErrorDomain = @"GKGameSessionErrorDomain";
NSString *const GKSessionErrorDomain = @"com.apple.gamekit.GKSessionErrorDomain";
NSString *const GKVoiceChatServiceErrorDomain = @"GKVoiceChatServiceErrorDomain";
NSString *const GKPlayerIDNoLongerAvailable = @"playerID is no longer available";
NSNotificationName GKPlayerDidChangeNotificationName = @"GKPlayerDidChangeNotificationName";
NSNotificationName GKPlayerAuthenticationDidChangeNotificationName = @"GKPlayerAuthenticationDidChangeNotificationName";
NSTimeInterval GKTurnTimeoutDefault = 604800, GKTurnTimeoutNone = 0;
NSTimeInterval GKExchangeTimeoutDefault = 604800, GKExchangeTimeoutNone = 0;

NSError *GKFinchError(GKErrorCode code)
{
	static NSDictionary<NSNumber *, NSString *> *texts;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
#define NOT @"The requested operation could not be completed "
		texts = @{
			@(GKErrorCancelled): @"The requested operation has been canceled or disabled by the user.",
			@(GKErrorCommunicationsFailure): NOT @"due to an error communicating with the server.",
			@(GKErrorNotAuthenticated): NOT @"because local player has not been authenticated.",
			@(GKErrorMatchRequestInvalid): NOT @"because the match request is invalid.",
			@(GKErrorInvalidParameter): @"The requested operations could not be completed because one or more parameters are invalid.",
			@(GKErrorUbiquityContainerUnavailable): NOT @"because you are not signed in to iCloud or have not enabled iCloud Drive.",
			@(GKErrorRestrictedToAutomatch): NOT @"because the match request has been configured for automatch only.",
			@(GKErrorAPIObsolete): @"The requested API is obsolete and does nothing",
			@(GKErrorFriendListDescriptionMissing): @"Your app will be assumed not to support access to Game Center friend list if NSGKFriendListUsageDescription is missing from your app’s info.plist.",
			@(GKErrorFriendRequestNotAvailable): @"Creating a friend request is not available at this time for this user on this device",
		};
	});
	return [NSError errorWithDomain:GKErrorDomain code:code userInfo:@{ NSLocalizedDescriptionKey: texts[@(code)] ?: NOT @"due to an unknown error." }];
}

void GKFinchLater(dispatch_block_t block)
{
	dispatch_async(dispatch_get_main_queue(), block);
}

@implementation GKInternalRepresentation {
	NSMutableDictionary<NSString *, id> *_values;
}

+ (instancetype)internalRepresentation { return [self new]; }
+ (NSDictionary *)secureCodedPropertyKeys { return @{}; }
+ (NSDictionary *)firstValues { return @{}; }
+ (BOOL)supportsSecureCoding { return YES; }

- (instancetype)init
{
	if ((self = [super init])) _values = [[self.class firstValues] mutableCopy];
	return self;
}

- (instancetype)initWithCoder:(NSCoder *)coder
{
	if (!(self = [self init])) return nil;
	[[self.class secureCodedPropertyKeys] enumerateKeysAndObjectsUsingBlock:^(NSString *key, id classes, BOOL *stop) {
		id value = [coder decodeObjectOfClasses:[classes isKindOfClass:NSSet.class] ? classes : [NSSet setWithObject:classes] forKey:key];
		if (value) self->_values[key] = value;
	}];
	return self;
}

- (void)encodeWithCoder:(NSCoder *)coder
{
	for (NSString *key in [self.class secureCodedPropertyKeys]) if (_values[key]) [coder encodeObject:_values[key] forKey:key];
}

- (id)copyWithZone:(NSZone *)zone
{
	GKInternalRepresentation *copy = [self.class new];
	[copy->_values setDictionary:_values];
	return copy;
}

- (id)objectForKeyedSubscript:(NSString *)key { return _values[key]; }
- (void)setObject:(id)value forKeyedSubscript:(NSString *)key { _values[key] = value; }
@end

#define STRING NSString.class
#define NUMBER NSNumber.class
#define DATE NSDate.class

@implementation GKPlayerInternal
+ (NSDictionary *)firstValues
{
	static NSMutableDictionary *values;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		values = [NSMutableDictionary dictionary];
		for (NSString *key in @[ @"achievementsVisibility", @"contactsIntegrationConsent", @"flags", @"friendsVisibility", @"gamesPlayedVisibility",
			@"globalFriendListAccess", @"numberOfAchievementPoints", @"numberOfAchievements", @"numberOfFriends", @"numberOfFriendsInCommon", @"numberOfGames", @"numberOfGamesInCommon" ]) values[key] = @0;
		for (NSString *key in @[ @"isArcadeSubscriber", @"isChallengeable", @"isInContacts", @"supportsMultiplayerActivities" ]) values[key] = @NO;
	});
	return values;
}
+ (NSDictionary *)secureCodedPropertyKeys
{
	NSMutableDictionary *keys = [NSMutableDictionary dictionaryWithObjects:@[ STRING, STRING ] forKeys:@[ @"playerID", @"alias" ]];
	for (NSString *key in GKPlayerInternal.firstValues) keys[key] = NUMBER;
	return keys;
}
@end

@implementation GKAnonymousGuestPlayerInternal
+ (NSDictionary *)secureCodedPropertyKeys
{
	NSMutableDictionary *keys = [super.secureCodedPropertyKeys mutableCopy];
	keys[@"guestIdentifier"] = STRING;
	keys[@"hostPlayerInternal"] = GKPlayerInternal.class;
	return keys;
}
@end

@implementation GKAchievementInternal
+ (NSDictionary *)firstValues { return @{ @"attributes": @0, @"percentComplete": @0.0, @"releaseState": @0 }; }
+ (NSDictionary *)secureCodedPropertyKeys
{
	return @{ @"identifier": STRING, @"groupIdentifier": STRING, @"title": STRING, @"achievedDescription": STRING, @"unachievedDescription": STRING, @"activityIdentifier": STRING,
		@"activityProperties": [NSSet setWithObjects:NSDictionary.class, STRING, nil], @"attributes": NUMBER, @"percentComplete": NUMBER, @"rarityPercent": NUMBER,
		@"releaseState": NUMBER, @"lastReportedDate": DATE, @"player": GKPlayerInternal.class };
}
- (void)encodeWithCoder:(NSCoder *)coder
{
	[super encodeWithCoder:coder];
	/* (for readers that only know a player's ID) */
	[coder encodeObject:self[@"player"][@"playerID"] forKey:@"playerID"];
	[coder encodeObject:@YES forKey:@"hasFullPlayer"];
}
@end

@implementation GKScoreInternal
+ (NSDictionary *)firstValues { return @{ @"context": @0ULL, @"value": @0LL, @"rank": @0, @"valueSet": @NO }; }
+ (NSDictionary *)secureCodedPropertyKeys
{
	return @{ @"context": NSValue.class, @"value": NSValue.class, @"rank": NUMBER, @"valueSet": NUMBER, @"date": DATE, @"formattedValue": STRING,
		@"leaderboardIdentifier": STRING, @"groupLeaderboardIdentifier": STRING, @"player": GKPlayerInternal.class };
}
@end

@implementation GKLeaderboardInternal
@end

@implementation GKLeaderboardSetInternal
+ (NSDictionary *)secureCodedPropertyKeys { return @{ @"identifier": STRING, @"groupIdentifier": STRING, @"title": STRING }; }
@end
