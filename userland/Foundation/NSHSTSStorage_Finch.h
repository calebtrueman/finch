/* SPDX-License-Identifier: MIT OR Apache-2.0 */
#import <Foundation/Foundation.h>

@interface _NSHSTSStorage : NSObject
+ (_NSHSTSStorage *)sharedPersistentStore;
- (instancetype)initPersistentStoreWithURL:(NSURL *)directory;
- (instancetype)initInMemoryStore;
- (NSURL *)path;
- (void)handleSTSHeader:(NSString *)header forURL:(NSURL *)url;
- (BOOL)shouldPromoteHostToHTTPS:(NSString *)host;
- (BOOL)shouldPromoteHostToHTTPS:(NSString *)host isPreload:(BOOL *)preload;
- (NSArray<NSString *> *)nonPreloadedHosts;
- (void)resetHSTSForHost:(NSString *)host;
- (void)resetHSTSHostsSinceDate:(NSDate *)date;
/* Whether the last certificate of a host was trusted without the delegate's word. */
- (void)_finchSetHost:(NSString *)host trusted:(BOOL)trusted;
- (void)_finchTakeHeader:(NSString *)header forURL:(NSURL *)url;
@end
