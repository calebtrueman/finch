/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * _NSHTTPAlternativeServicesStorage: which origins said by Alt-Svc (RFC 7838) that they have HTTP/3, and on which port.
 * NSURLSession.m adds to it and asks it. Apple keeps an SQLite file at the path given; Finch a property list beside it.
 */
#import <Foundation/Foundation.h>
#import "NSHTTPAlternativeServices_Finch.h"

@interface _NSHTTPAlternativeServiceEntry ()
@property (copy) NSDate *created;
@end

@implementation _NSHTTPAlternativeServiceEntry

- (instancetype)init
{
    if ((self = [super init]))
        self.expirationDate = [NSDate dateWithTimeIntervalSinceNow:86400];
    return self;
}

- (void)dealloc
{
    [_host release];
    [_alternateHost release];
    [_partition release];
    [_expirationDate release];
    [_created release];
    [super dealloc];
}

- (id)copyWithZone:(NSZone *)zone
{
    _NSHTTPAlternativeServiceEntry *e = [[[self class] allocWithZone:zone] init];
    e.host = self.host;
    e.alternateHost = self.alternateHost;
    e.partition = self.partition;
    e.port = self.port;
    e.alternatePort = self.alternatePort;
    e.serviceType = self.serviceType;
    e.expirationDate = self.expirationDate;
    e.created = self.created;
    return e;
}

- (BOOL)_finchSameOrigin:(_NSHTTPAlternativeServiceEntry *)e
{
    return [self.host isEqualToString:e.host] && self.port == e.port && self.serviceType == e.serviceType &&
           [self.partition ?: @"" isEqualToString:e.partition ?: @""];
}

- (BOOL)isEqual:(id)other
{
    _NSHTTPAlternativeServiceEntry *e = other;
    return [e isKindOfClass:[_NSHTTPAlternativeServiceEntry class]] && [self _finchSameOrigin:e] && self.alternatePort == e.alternatePort &&
           [self.alternateHost ?: @"" isEqualToString:e.alternateHost ?: @""];
}

- (NSUInteger)hash { return self.host.hash ^ (NSUInteger)self.port; }

- (NSString *)description
{
    return [NSString stringWithFormat:@"<%@: %p> %@:%ld at %@:%ld until %@", [self class], self, self.host, (long)self.port, self.alternateHost,
                                      (long)self.alternatePort, self.expirationDate];
}

@end

@implementation _NSHTTPAlternativeServicesFilter

+ (instancetype)emptyFilter { return [[self new] autorelease]; }

- (void)dealloc
{
    [_host release];
    [_partition release];
    [_port release];
    [super dealloc];
}

- (id)copyWithZone:(NSZone *)zone
{
    _NSHTTPAlternativeServicesFilter *f = [[[self class] allocWithZone:zone] init];
    f.host = self.host;
    f.partition = self.partition;
    f.port = self.port;
    return f;
}

@end

@implementation _NSHTTPAlternativeServicesStorage {
    NSURL *_path, *_file;
    NSMutableArray<_NSHTTPAlternativeServiceEntry *> *_entries;
    BOOL _saving;
}

+ (_NSHTTPAlternativeServicesStorage *)sharedPersistentStore
{
    static _NSHTTPAlternativeServicesStorage *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *program = [NSBundle mainBundle].bundleIdentifier ?: [NSProcessInfo processInfo].processName;
        shared = [[self alloc] initPersistentStoreWithURL:[NSURL fileURLWithPathComponents:@[ NSHomeDirectory(), @"Library/HTTPStorages", program,
                                                                                              @"AlternativeService.sqlite" ]]];
    });
    return shared;
}

- (instancetype)init { return [self initPersistentStoreWithURL:nil]; }
- (instancetype)initInMemoryStore { return [self initPersistentStoreWithURL:nil]; }

- (instancetype)initPersistentStoreWithURL:(NSURL *)url
{
    if ((self = [super init])) {
        _path = [url copy];
        _file = [[url.URLByDeletingPathExtension URLByAppendingPathExtension:@"plist"] retain];
        _entries = [NSMutableArray new];
        for (NSDictionary *saved in _file ? [NSArray arrayWithContentsOfURL:_file] : nil) {
            if (![saved isKindOfClass:[NSDictionary class]] || ![saved[@"host"] isKindOfClass:[NSString class]] ||
                ![saved[@"port"] isKindOfClass:[NSNumber class]] || ![saved[@"alternatePort"] isKindOfClass:[NSNumber class]] ||
                ![saved[@"expirationDate"] isKindOfClass:[NSDate class]] || ![saved[@"created"] isKindOfClass:[NSDate class]])
                continue;
            _NSHTTPAlternativeServiceEntry *e = [[_NSHTTPAlternativeServiceEntry new] autorelease];
            e.host = e.alternateHost = saved[@"host"];
            e.port = [saved[@"port"] integerValue];
            e.alternatePort = [saved[@"alternatePort"] integerValue];
            e.serviceType = 1;
            e.expirationDate = saved[@"expirationDate"];
            e.created = saved[@"created"];
            [_entries addObject:e];
        }
    }
    return self;
}

- (void)dealloc
{
    [_path release];
    [_file release];
    [_entries release];
    [super dealloc];
}

- (void)_changed
{
    if (!_file || _saving)
        return;
    _saving = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @synchronized(self) {
            _saving = NO;
            NSMutableArray *saved = [NSMutableArray array];
            /* (only HTTP/3 on the same host, which is all Finch learns or uses, outlives the process) */
            for (_NSHTTPAlternativeServiceEntry *e in _entries)
                if (e.serviceType == 1 && !e.partition.length && [e.host isEqualToString:e.alternateHost])
                    [saved addObject:@{@"host" : e.host, @"port" : @(e.port), @"alternatePort" : @(e.alternatePort),
                                       @"expirationDate" : e.expirationDate, @"created" : e.created}];
            [[NSFileManager defaultManager] createDirectoryAtURL:_file.URLByDeletingLastPathComponent withIntermediateDirectories:YES
                                                      attributes:nil error:NULL];
            [saved writeToURL:_file atomically:YES];
        }
    });
}

- (void)storeHTTPServiceEntry:(_NSHTTPAlternativeServiceEntry *)entry
{
    if (!entry.host || !entry.expirationDate)
        return;
    _NSHTTPAlternativeServiceEntry *kept = [[entry copy] autorelease];
    kept.created = [NSDate date];
    @synchronized(self) {
        [self _finchRemove:^BOOL(_NSHTTPAlternativeServiceEntry *e) { return [e _finchSameOrigin:kept]; }];
        [_entries addObject:kept];
        [self _changed];
    }
}

- (void)_finchRemove:(BOOL (^)(_NSHTTPAlternativeServiceEntry *e))which
{
    @synchronized(self) {
        NSIndexSet *gone = [_entries indexesOfObjectsPassingTest:^BOOL(_NSHTTPAlternativeServiceEntry *e, NSUInteger i, BOOL *stop) { return which(e); }];
        if (!gone.count)
            return;
        [_entries removeObjectsAtIndexes:gone];
        [self _changed];
    }
}

- (NSArray<_NSHTTPAlternativeServiceEntry *> *)entries
{
    @synchronized(self) {
        [self _finchRemove:^BOOL(_NSHTTPAlternativeServiceEntry *e) { return e.expirationDate.timeIntervalSinceNow <= 0; }];
        return [[_entries copy] autorelease];
    }
}

- (NSArray<_NSHTTPAlternativeServiceEntry *> *)HTTPServiceEntriesWithFilter:(_NSHTTPAlternativeServicesFilter *)filter
{
    NSMutableArray *found = [NSMutableArray array];
    for (_NSHTTPAlternativeServiceEntry *e in self.entries)
        if ((!filter.host || [filter.host isEqualToString:e.host]) && (!filter.port || filter.port.integerValue == e.port) &&
            (!filter.partition || [filter.partition isEqualToString:e.partition ?: @""]))
            [found addObject:e];
    return found;
}

- (void)removeHTTPAlternativeServiceEntriesWithHost:(NSString *)host port:(NSInteger)port
{
    [self _finchRemove:^BOOL(_NSHTTPAlternativeServiceEntry *e) { return [e.host isEqualToString:host] && e.port == port; }];
}

- (void)removeHTTPAlternativeServiceEntriesWithRegistrableDomain:(NSString *)domain
{
    NSString *under = [@"." stringByAppendingString:domain ?: @""];
    [self _finchRemove:^BOOL(_NSHTTPAlternativeServiceEntry *e) { return [e.host isEqualToString:domain] || [e.host hasSuffix:under]; }];
}

- (void)removeHTTPAlternativeServiceEntriesCreatedAfterDate:(NSDate *)date
{
    [self _finchRemove:^BOOL(_NSHTTPAlternativeServiceEntry *e) { return [e.created compare:date] != NSOrderedAscending; }];
}

- (int)_finchHTTP3PortForHost:(NSString *)host port:(NSInteger)port
{
    for (_NSHTTPAlternativeServiceEntry *e in self.entries)
        if (e.serviceType == 1 && e.port == port && [e.host caseInsensitiveCompare:host] == NSOrderedSame &&
            [e.alternateHost caseInsensitiveCompare:host] == NSOrderedSame)
            return (int)e.alternatePort;
    return 0;
}

@end
