/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What Finch's GameKit shares between its files. There is no Game Center on Finch, so nothing here
 * talks to a server: whatever needs one answers as it does on a Mac where nobody has signed in.
 */
#import <GameKit/GameKit.h>

#pragma GCC visibility push(hidden)
/* The error macOS's GameKit makes for a code, with its text. */
NSError *GKFinchError(GKErrorCode code);
/* Calls the block on the main queue, later, as the answers of Game Center's service are. */
void GKFinchLater(dispatch_block_t block);
#define GKFinchAnswer(handler, ...) do { __typeof__(handler) _handler = (handler); if (_handler) GKFinchLater(^{ _handler(__VA_ARGS__); }); } while (0)
#define GKFinchNotSignedIn GKFinchError(GKErrorNotAuthenticated)
#pragma GCC visibility pop

/* The record behind an object: named values, archived under macOS's names. */
@interface GKInternalRepresentation : NSObject <NSSecureCoding, NSCopying>
+ (instancetype)internalRepresentation;
+ (NSDictionary<NSString *, id> *)secureCodedPropertyKeys; /* a class or a set of them */
+ (NSDictionary<NSString *, id> *)firstValues;
- (id)objectForKeyedSubscript:(NSString *)key;
- (void)setObject:(id)value forKeyedSubscript:(NSString *)key;
@end
@interface GKPlayerInternal : GKInternalRepresentation
@end
@interface GKAnonymousGuestPlayerInternal : GKPlayerInternal
@end
@interface GKAchievementInternal : GKInternalRepresentation
@end
@interface GKScoreInternal : GKInternalRepresentation
@end
@interface GKLeaderboardInternal : GKInternalRepresentation
@end
@interface GKLeaderboardSetInternal : GKInternalRepresentation
@end

@interface GKPlayer (Finch)
- (instancetype)initWithInternalRepresentation:(GKPlayerInternal *)internal;
@property (readonly) GKPlayerInternal *internal;
- (GKPlayerInternal *)plainRecord; /* what achievements and scores keep: no guest's extras */
- (BOOL)isLocalPlayer;
- (NSString *)conciseDescription;
@end
@interface GKMatchRequest (Finch) <NSCopying>
- (NSError *)validateForHosted:(BOOL)hosted turnBased:(BOOL)turnBased;
@end
/* What playerID and its like are since macOS 10.15 or so: one text for everybody. */
#define GKFinchNoIDs @[ GKPlayerIDNoLongerAvailable ]
#pragma GCC visibility push(hidden)
/* A controller that says that nobody is signed in, with a button that calls the block. */
NSViewController *GKFinchSignedOutController(void (^done)(NSViewController *controller));
#pragma GCC visibility pop
