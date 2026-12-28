/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * _NSHSTSStorage: the hosts that asked for HTTPS alone (RFC 6797, Strict-Transport-Security). NSURLSession.m tells it
 * of the header, asks it before every http request and holds a known host to a certificate that is trusted without
 * the delegate's help. The file is laid out as Apple's HSTS.plist. Finch ships no list of preloaded hosts.
 */
#import <Foundation/Foundation.h>
#import "NSHSTSStorage_Finch.h"

static NSString *const Domain = @"com.apple.CFNetwork.defaultStorageSession", *const Created = @"Create Time", *const Expiry = @"Expiry",
                *const Host = @"HSTS Host", *const Subdomains = @"Include Subdomains";

@implementation _NSHSTSStorage {
    NSURL *_file;
    NSMutableDictionary<NSString *, NSDictionary *> *_hosts;
    NSMutableSet<NSString *> *_overridden;
    BOOL _saving;
}

+ (_NSHSTSStorage *)sharedPersistentStore
{
    static _NSHSTSStorage *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *program = [NSBundle mainBundle].bundleIdentifier ?: [NSProcessInfo processInfo].processName;
        shared = [[self alloc] initPersistentStoreWithURL:[NSURL fileURLWithPathComponents:@[ NSHomeDirectory(), @"Library/HTTPStorages", program ]]];
    });
    return shared;
}

- (instancetype)initInMemoryStore { return [self initPersistentStoreWithURL:nil]; }
- (instancetype)init { return [self initPersistentStoreWithURL:nil]; }

- (instancetype)initPersistentStoreWithURL:(NSURL *)directory
{
    if ((self = [super init])) {
        _file = [[directory URLByAppendingPathComponent:@"HSTS.plist" isDirectory:NO] retain];
        _hosts = [NSMutableDictionary new];
        _overridden = [NSMutableSet new];
        NSDictionary *saved = _file ? [NSDictionary dictionaryWithContentsOfURL:_file][Domain] : nil;
        if ([saved isKindOfClass:[NSDictionary class]])
            for (NSString *host in saved) {
                NSDictionary *entry = saved[host];
                if ([entry isKindOfClass:[NSDictionary class]] && [entry[Expiry] isKindOfClass:[NSNumber class]] &&
                    [entry[Created] isKindOfClass:[NSNumber class]] && [entry[Expiry] doubleValue] > CFAbsoluteTimeGetCurrent())
                    _hosts[host] = entry;
            }
    }
    return self;
}

- (void)dealloc
{
    [_file release];
    [_hosts release];
    [_overridden release];
    [super dealloc];
}

- (NSURL *)path { return _file; }

/* Within a second of the first change, with those that follow it. */
- (void)_changed
{
    if (!_file || _saving)
        return;
    _saving = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @synchronized(self) {
            _saving = NO;
            [[NSFileManager defaultManager] createDirectoryAtURL:_file.URLByDeletingLastPathComponent withIntermediateDirectories:YES
                                                      attributes:nil error:NULL];
            [@{Domain : _hosts} writeToURL:_file atomically:YES];
        }
    });
}

static NSString *
plain_host(NSString *host)
{
    host = host.lowercaseString;
    return [host hasSuffix:@"."] ? [host substringToIndex:host.length - 1] : host;
}

static BOOL
is_address(NSString *host)
{
    return [host rangeOfString:@":"].length || ![host rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789."].invertedSet].length;
}

/* directive *(";" directive), each name [ "=" value ], a value perhaps quoted; one that says max-age twice counts for nothing. */
- (void)handleSTSHeader:(NSString *)header forURL:(NSURL *)url
{
    NSString *host = plain_host(url.host);
    if (!host.length || is_address(host))
        return;
    /* (several headers come joined by commas: the first is the one that counts) */
    header = [header componentsSeparatedByString:@","].firstObject;
    NSCharacterSet *space = [NSCharacterSet whitespaceCharacterSet];
    double age = -1;
    BOOL subdomains = NO;
    for (NSString *directive in [header componentsSeparatedByString:@";"]) {
        NSRange equals = [directive rangeOfString:@"="];
        NSString *name = [equals.length ? [directive substringToIndex:equals.location] : directive stringByTrimmingCharactersInSet:space];
        NSString *value = equals.length ? [[directive substringFromIndex:NSMaxRange(equals)] stringByTrimmingCharactersInSet:space] : nil;
        if ([name caseInsensitiveCompare:@"includeSubDomains"] == NSOrderedSame && !value)
            subdomains = YES;
        if ([name caseInsensitiveCompare:@"max-age"] != NSOrderedSame)
            continue;
        if (value.length > 1 && [value hasPrefix:@"\""] && [value hasSuffix:@"\""])
            value = [value substringWithRange:NSMakeRange(1, value.length - 2)];
        NSCharacterSet *others = [NSCharacterSet characterSetWithCharactersInString:@"0123456789"].invertedSet;
        if (!value.length || [value rangeOfCharacterFromSet:others].length || age >= 0)
            return;
        age = value.doubleValue;
    }
    if (age < 0)
        return;
    @synchronized(self) {
        if (age > 0) {
            CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
            NSMutableDictionary *entry = [NSMutableDictionary dictionaryWithObjectsAndKeys:@(now), Created, @(now + age), Expiry, @YES, Host, nil];
            if (subdomains)
                entry[Subdomains] = @YES;
            _hosts[host] = entry;
        } else {
            [_hosts removeObjectForKey:host];
        }
        [self _changed];
    }
}

- (BOOL)shouldPromoteHostToHTTPS:(NSString *)host { return [self shouldPromoteHostToHTTPS:host isPreload:NULL]; }

- (BOOL)shouldPromoteHostToHTTPS:(NSString *)host isPreload:(BOOL *)preload
{
    if (preload)
        *preload = NO;
    host = plain_host(host);
    if (!host.length || is_address(host))
        return NO;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    @synchronized(self) {
        for (NSString *name = host;;) {
            NSDictionary *entry = _hosts[name];
            if (entry && [entry[Expiry] doubleValue] <= now) {
                [_hosts removeObjectForKey:name];
                entry = nil;
            }
            if (entry && (name == host || [entry[Subdomains] boolValue]))
                return YES;
            NSRange dot = [name rangeOfString:@"."];
            if (!dot.length)
                return NO;
            name = [name substringFromIndex:NSMaxRange(dot)];
        }
    }
}

- (NSArray<NSString *> *)nonPreloadedHosts
{
    @synchronized(self) {
        return _hosts.allKeys;
    }
}

- (void)resetHSTSForHost:(NSString *)host
{
    @synchronized(self) {
        [_hosts removeObjectForKey:plain_host(host) ?: @""];
        [self _changed];
    }
}

- (void)resetHSTSHostsSinceDate:(NSDate *)date
{
    @synchronized(self) {
        NSSet *gone = [_hosts keysOfEntriesPassingTest:^BOOL(NSString *host, NSDictionary *entry, BOOL *stop) {
            return [entry[Created] doubleValue] >= date.timeIntervalSinceReferenceDate;
        }];
        [_hosts removeObjectsForKeys:gone.allObjects];
        [self _changed];
    }
}

/* A header counts only from a server that is trusted by itself (RFC 6797, 8.1). */
- (void)_finchSetHost:(NSString *)host trusted:(BOOL)trusted
{
    host = plain_host(host);
    if (!host)
        return;
    @synchronized(self) {
        if (trusted)
            [_overridden removeObject:host];
        else
            [_overridden addObject:host];
    }
}

- (void)_finchTakeHeader:(NSString *)header forURL:(NSURL *)url
{
    @synchronized(self) {
        if ([_overridden containsObject:plain_host(url.host) ?: @""])
            return;
    }
    [self handleSTSHeader:header forURL:url];
}

@end
