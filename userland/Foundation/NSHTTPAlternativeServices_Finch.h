/* SPDX-License-Identifier: MIT OR Apache-2.0 */
#import <Foundation/Foundation.h>

@interface _NSHTTPAlternativeServiceEntry : NSObject <NSCopying>
@property (copy) NSString *host, *alternateHost, *partition;
@property NSInteger port, alternatePort, serviceType;
@property (copy) NSDate *expirationDate;
@end

@interface _NSHTTPAlternativeServicesFilter : NSObject <NSCopying>
+ (instancetype)emptyFilter;
@property (copy) NSString *host, *partition;
@property (copy) NSNumber *port;
@end

@interface _NSHTTPAlternativeServicesStorage : NSObject
+ (_NSHTTPAlternativeServicesStorage *)sharedPersistentStore;
- (instancetype)initPersistentStoreWithURL:(NSURL *)url;
- (instancetype)initInMemoryStore;
@property (readonly) NSURL *path;
@property BOOL canSuspendLocked;
- (void)storeHTTPServiceEntry:(_NSHTTPAlternativeServiceEntry *)entry;
- (NSArray<_NSHTTPAlternativeServiceEntry *> *)entries;
- (NSArray<_NSHTTPAlternativeServiceEntry *> *)HTTPServiceEntriesWithFilter:(_NSHTTPAlternativeServicesFilter *)filter;
- (void)removeHTTPAlternativeServiceEntriesWithHost:(NSString *)host port:(NSInteger)port;
- (void)removeHTTPAlternativeServiceEntriesWithRegistrableDomain:(NSString *)domain;
- (void)removeHTTPAlternativeServiceEntriesCreatedAfterDate:(NSDate *)date;
/* Where the origin has HTTP/3, or 0. */
- (int)_finchHTTP3PortForHost:(NSString *)host port:(NSInteger)port;
@end
