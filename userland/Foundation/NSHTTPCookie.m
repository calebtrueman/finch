/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * HTTP cookies (Apple's are CFNetwork's, re-exported by Foundation; Finch's are in
 * Foundation with its URL loading). NSHTTPCookie holds one cookie: made from a
 * properties dictionary (Apple's keys), or parsed from a response's Set-Cookie headers
 * (RFC 6265: Domain, Path, Expires, Max-Age, Secure, HttpOnly, SameSite) with the
 * request URL supplying the defaults; as Apple's, none lives more than 400 days. NSHTTPCookieStorage keeps an app's cookies: it
 * replaces a cookie of the same name, domain and path, drops expired ones, answers which
 * cookies go with a URL (domain-match, path-match, secure only over https), and keeps
 * cookies that outlive the session in ~/Library/HTTPStorages/<bundle id>.cookies (a
 * property list: Finch's own format, not Apple's binary cookies).
 */
#include <ctype.h>
#include <time.h>
#import <Foundation/Foundation.h>

BOOL _FinchHostIsPublicSuffix(NSString *host); /* NSPublicSuffix.m */

@interface NSString (FinchCookieHosts)
- (BOOL)_web_looksLikeIPAddress; /* NSURLPrivate.m */
@end

NSHTTPCookiePropertyKey const NSHTTPCookieName = @"Name";
NSHTTPCookiePropertyKey const NSHTTPCookieValue = @"Value";
NSHTTPCookiePropertyKey const NSHTTPCookieOriginURL = @"OriginURL";
NSHTTPCookiePropertyKey const NSHTTPCookieVersion = @"Version";
NSHTTPCookiePropertyKey const NSHTTPCookieDomain = @"Domain";
NSHTTPCookiePropertyKey const NSHTTPCookiePath = @"Path";
NSHTTPCookiePropertyKey const NSHTTPCookieSecure = @"Secure";
NSHTTPCookiePropertyKey const NSHTTPCookieExpires = @"Expires";
NSHTTPCookiePropertyKey const NSHTTPCookieComment = @"Comment";
NSHTTPCookiePropertyKey const NSHTTPCookieCommentURL = @"CommentURL";
NSHTTPCookiePropertyKey const NSHTTPCookieDiscard = @"Discard";
NSHTTPCookiePropertyKey const NSHTTPCookieMaximumAge = @"Max-Age";
NSHTTPCookiePropertyKey const NSHTTPCookiePort = @"Port";
NSHTTPCookiePropertyKey const NSHTTPCookieSameSitePolicy = @"SameSite";
NSHTTPCookieStringPolicy const NSHTTPCookieSameSiteLax = @"lax";
NSHTTPCookieStringPolicy const NSHTTPCookieSameSiteStrict = @"strict";
NSNotificationName const NSHTTPCookieManagerCookiesChangedNotification = @"NSHTTPCookieManagerCookiesChangedNotification";
NSNotificationName const NSHTTPCookieManagerAcceptPolicyChangedNotification = @"com.apple.Foundation.NSHTTPCookieManagerAcceptPolicyChanged";
static NSString *const kHTTPOnly = @"HttpOnly";

/* Reads up to `most` digits into *n; false when there are none, or more than that. */
static bool
number(const char **s, int most, int *n)
{
    int digits = 0;
    for (*n = 0; isdigit((unsigned char)**s); (*s)++) {
        if (++digits > most)
            return false;
        *n = *n * 10 + (**s - '0');
    }
    return digits > 0;
}

/* The word at *s as the index of its name: whole, or its first three letters. -1 when it's none. */
static int
name(const char **s, const char *const *names, int count, bool any_first)
{
    size_t n = 0;
    while (isalpha((unsigned char)(*s)[n]))
        n++;
    for (int i = 0; i < count && n; i++) {
        bool first = (*s)[0] == names[i][0] || (any_first && toupper((*s)[0]) == names[i][0]);
        if (first && (n == 3 || n == strlen(names[i])) && !strncmp(*s + 1, names[i] + 1, n - 1)) {
            *s += n;
            return i;
        }
    }
    return -1;
}

static void
skip(const char **s, const char *what)
{
    *s += strspn(*s, what);
}

/* h:mm, with or without seconds */
static bool
clock_time(const char **s, struct tm *t)
{
    if (!number(s, 2, &t->tm_hour) || *(*s)++ != ':' || !number(s, 2, &t->tm_min))
        return false;
    if (**s == ':') {
        (*s)++;
        if (!number(s, 2, &t->tm_sec))
            return false;
    }
    return t->tm_hour < 24 && t->tm_min < 60 && t->tm_sec < 60;
}

/* Seconds east of Greenwich. A zone that isn't one of these counts as GMT (as on macOS). */
static int
zone(const char *s)
{
    static const struct { char name[4]; int hours; } zones[] = {
        {"EST", -5}, {"EDT", -4}, {"CST", -6}, {"CDT", -5}, {"MST", -7}, {"MDT", -6}, {"PST", -8}, {"PDT", -7}};
    if (*s == '+' || *s == '-') {
        int d[4] = {0}, n = 0;
        for (const char *c = s + 1; n < 4 && (isdigit((unsigned char)*c) || (*c == ':' && n)); c++)
            if (*c != ':')
                d[n++] = *c - '0';
        int minutes = n == 1 ? d[0] * 60 : (d[0] * 10 + d[1]) * 60 + d[2] * 10 + d[3];
        return *s == '-' ? -minutes * 60 : minutes * 60;
    }
    for (size_t i = 0; i < sizeof(zones) / sizeof(*zones); i++)
        if (!strncmp(s, zones[i].name, 3) && !isalpha((unsigned char)s[3]))
            return zones[i].hours * 3600;
    return 0;
}

/* A cookie's date: "Mon, 01 Feb 2027 10:00:00 GMT", the same with dashes, with two digits of the year or without weekday,
   seconds or zone, and C's "Mon Feb 1 10:00:00 2027". What is read and what isn't is as on macOS. */
static NSDate *
http_date(NSString *said)
{
    static const char *const days[] = {"Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"};
    static const char *const months[] = {"January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"};
    static const char *const space = " \t", *const dash = " \t-";
    const char *s = said.UTF8String;
    if (!s)
        return nil;
    struct tm t = {0};
    int year;
    skip(&s, space);
    bool weekday = isalpha((unsigned char)*s);
    if (weekday) {
        if (name(&s, days, 7, false) < 0)
            return nil;
        skip(&s, space);
        if (*s == ',')
            s++;
        skip(&s, space);
    }
    if (isdigit((unsigned char)*s)) {
        if (!number(&s, 2, &t.tm_mday))
            return nil;
        skip(&s, dash);
        if (isdigit((unsigned char)*s)) {
            if (!number(&s, 2, &t.tm_mon))
                return nil;
            t.tm_mon--;
        } else {
            t.tm_mon = name(&s, months, 12, true);
        }
        skip(&s, dash);
        if (!number(&s, 4, &year))
            return nil;
        skip(&s, space);
        if (!clock_time(&s, &t))
            return nil;
    } else {
        if (!weekday || (t.tm_mon = name(&s, months, 12, true)) < 0)
            return nil;
        skip(&s, space);
        if (!number(&s, 2, &t.tm_mday))
            return nil;
        skip(&s, space);
        if (!clock_time(&s, &t))
            return nil;
        skip(&s, space);
        if (!number(&s, 4, &year))
            return nil;
    }
    year += year < 1 || year > 99 ? 0 : year < 70 ? 2000 : 1900;
    bool leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
    static const int length[] = {31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
    if (year < 1 || t.tm_mon < 0 || t.tm_mon > 11 || t.tm_mday < 1 || t.tm_mday > length[t.tm_mon] + (t.tm_mon == 1 && leap))
        return nil;
    skip(&s, space);
    /* (timegm answers -1 for years long past. Days since 1 March of the year 0, whose leap day comes last:) */
    int y = t.tm_mon < 2 ? year - 1 : year, m = (t.tm_mon + 10) % 12;
    long day = 365L * y + y / 4 - y / 100 + y / 400 + (153 * m + 2) / 5 + t.tm_mday - 1 - 719468;
    return [NSDate dateWithTimeIntervalSince1970:(double)(day * 86400 + t.tm_hour * 3600 + t.tm_min * 60 + t.tm_sec - zone(s))];
}

@implementation NSHTTPCookie {
    NSDictionary *_properties;
    NSDate *_expires;
    @package
    long _made; /* the second it was made in, not kept in files */
}

+ (instancetype)cookieWithProperties:(NSDictionary<NSHTTPCookiePropertyKey, id> *)properties
{
    return [[[self alloc] initWithProperties:properties] autorelease];
}

static NSString *
string_property(NSDictionary *p, NSString *k)
{
    id v = p[k];
    if ([v isKindOfClass:[NSString class]])
        return v;
    if ([v isKindOfClass:[NSNumber class]])
        return [v stringValue];
    return nil;
}

static BOOL
true_property(NSDictionary *p, NSString *k)
{
    id v = p[k];
    if ([v isKindOfClass:[NSString class]])
        return [v caseInsensitiveCompare:@"TRUE"] == NSOrderedSame || [v isEqualToString:@"1"] ||
               [v caseInsensitiveCompare:@"yes"] == NSOrderedSame;
    return [v respondsToSelector:@selector(boolValue)] && [v boolValue];
}

/* As Apple's: a name, a value, a path and a domain (else the origin URL's host) are needed. */
- (instancetype)initWithProperties:(NSDictionary<NSHTTPCookiePropertyKey, id> *)properties
{
    NSMutableDictionary *p = [[properties mutableCopy] autorelease];
    NSString *name = string_property(p, NSHTTPCookieName), *value = string_property(p, NSHTTPCookieValue);
    NSString *path = string_property(p, NSHTTPCookiePath), *domain = string_property(p, NSHTTPCookieDomain);
    if (!domain) {
        id origin = p[NSHTTPCookieOriginURL];
        NSURL *u = [origin isKindOfClass:[NSURL class]] ? origin : [origin isKindOfClass:[NSString class]] ? [NSURL URLWithString:origin] : nil;
        domain = [u host]; /* (as written: Apple's keeps the origin's case) */
    }
    if (!name || !value || !path || !domain || [name length] == 0) {
        [self release];
        return nil;
    }
    if ((self = [super init])) {
        p[NSHTTPCookieName] = name;
        p[NSHTTPCookieValue] = value;
        p[NSHTTPCookiePath] = path;
        p[NSHTTPCookieDomain] = domain;
        id exp = p[NSHTTPCookieExpires];
        if ([exp isKindOfClass:[NSDate class]])
            _expires = [exp retain];
        else if ([exp isKindOfClass:[NSString class]])
            _expires = [http_date(exp) retain];
        NSString *maxAge = string_property(p, NSHTTPCookieMaximumAge);
        if (maxAge)
            _expires = [[NSDate dateWithTimeIntervalSinceNow:[maxAge doubleValue]] retain];
        if (true_property(p, NSHTTPCookieDiscard) && !maxAge) {
            [_expires release];
            _expires = nil;
        }
        /* as Apple's (and RFC 6265bis): no cookie lives more than 400 days from now */
        NSDate *cap = [NSDate dateWithTimeIntervalSinceNow:400 * 86400.0];
        if (_expires && [_expires compare:cap] == NSOrderedDescending) {
            [_expires release];
            _expires = [cap retain];
        }
        if (_expires)
            p[NSHTTPCookieExpires] = _expires;
        _made = time(NULL);
        _properties = [p copy];
    }
    return self;
}

- (void)dealloc
{
    [_properties release];
    [_expires release];
    [super dealloc];
}

- (NSDictionary *)properties { return _properties; }
- (NSUInteger)version { return (NSUInteger)[string_property(_properties, NSHTTPCookieVersion) integerValue]; }
- (NSString *)name { return _properties[NSHTTPCookieName]; }
- (NSString *)value { return _properties[NSHTTPCookieValue]; }
- (NSDate *)expiresDate { return _expires; }
- (BOOL)isSessionOnly { return _expires == nil; }
- (NSString *)domain { return _properties[NSHTTPCookieDomain]; }
- (NSString *)path { return _properties[NSHTTPCookiePath]; }
- (BOOL)isSecure { return true_property(_properties, NSHTTPCookieSecure); }
- (BOOL)isHTTPOnly { return true_property(_properties, kHTTPOnly); }
- (NSString *)comment { return string_property(_properties, NSHTTPCookieComment); }

- (NSURL *)commentURL
{
    id u = _properties[NSHTTPCookieCommentURL];
    return [u isKindOfClass:[NSURL class]] ? u : [u isKindOfClass:[NSString class]] ? [NSURL URLWithString:u] : nil;
}

- (NSArray<NSNumber *> *)portList
{
    NSString *ports = string_property(_properties, NSHTTPCookiePort);
    if (!ports)
        return nil;
    NSMutableArray *a = [NSMutableArray array];
    for (NSString *p in [ports componentsSeparatedByString:@","])
        [a addObject:@([p integerValue])];
    return a;
}

- (NSHTTPCookieStringPolicy)sameSitePolicy
{
    NSString *s = [string_property(_properties, NSHTTPCookieSameSitePolicy) lowercaseString];
    if ([s isEqualToString:@"lax"])
        return NSHTTPCookieSameSiteLax;
    if ([s isEqualToString:@"strict"])
        return NSHTTPCookieSameSiteStrict;
    return nil;
}

- (BOOL)isEqual:(id)o
{
    if (![o isKindOfClass:[NSHTTPCookie class]])
        return NO;
    NSHTTPCookie *c = o;
    return [c.name isEqualToString:self.name] && [c.domain isEqualToString:self.domain] && [c.path isEqualToString:self.path];
}

- (NSUInteger)hash { return self.name.hash ^ self.domain.hash ^ self.path.hash; }

- (NSString *)description
{
    return [NSString stringWithFormat:@"<NSHTTPCookie\n\tversion:%lu\n\tname:%@\n\tvalue:%@\n\texpiresDate:'%@'\n\tcreated:'(null)'\n"
                                      @"\tsessionOnly:%d\n\tdomain:%@\n\tpartition:none\n\tsameSite:%@\n\tpath:%@\n\tisSecure:%d\n"
                                      @"\tisHTTPOnly: %s\n path:\"%@\" isSecure:%s>",
                                      (unsigned long)self.version, self.name, self.value, self.expiresDate, self.sessionOnly, self.domain,
                                      self.sameSitePolicy ?: @"none", self.path, self.secure, self.HTTPOnly ? "YES" : "NO", self.path,
                                      self.secure ? "TRUE" : "FALSE"];
}

/* Whether a header's text ends inside a date: "...; expires=Mon", before the comma after the weekday. */
static BOOL
ends_in_weekday(NSString *text)
{
    NSCharacterSet *space = NSCharacterSet.whitespaceCharacterSet;
    NSRange semicolon = [text rangeOfString:@";" options:NSBackwardsSearch];
    if (semicolon.location == NSNotFound)
        return NO;
    NSString *last = [text substringFromIndex:NSMaxRange(semicolon)];
    NSRange equals = [last rangeOfString:@"="];
    if (equals.location == NSNotFound ||
        [[[last substringToIndex:equals.location] stringByTrimmingCharactersInSet:space] caseInsensitiveCompare:@"expires"] != NSOrderedSame)
        return NO;
    NSString *value = [[last substringFromIndex:NSMaxRange(equals)] stringByTrimmingCharactersInSet:space];
    return value.length && [value rangeOfCharacterFromSet:space].location == NSNotFound;
}

/* Set-Cookie headers, several of which may have been joined with ", ", as one string for each cookie. A comma with no space after it
   belongs to a value, as does any in a value that is quoted (as on macOS). */
static NSArray<NSString *> *
split_set_cookie(NSString *header)
{
    NSMutableArray *out = [NSMutableArray array];
    NSUInteger start = 0, n = header.length;
    if ([header rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].location != NSNotFound)
        return out;
    while (start < n && ([header characterAtIndex:start] == ',' || [header characterAtIndex:start] == ' '))
        start++;
    for (NSUInteger i = start; i + 1 < n; i++) {
        if ([header characterAtIndex:i] == '=' && [header characterAtIndex:i + 1] == '"' &&
            [header rangeOfString:@";" options:0 range:NSMakeRange(start, i - start)].location == NSNotFound) {
            NSRange close = [header rangeOfString:@"\"" options:0 range:NSMakeRange(i + 2, n - i - 2)];
            if (close.location != NSNotFound)
                i = close.location;
            continue;
        }
        if ([header characterAtIndex:i] != ',' || ![NSCharacterSet.whitespaceCharacterSet characterIsMember:[header characterAtIndex:i + 1]])
            continue;
        NSString *before = [header substringWithRange:NSMakeRange(start, i - start)];
        if (ends_in_weekday(before))
            continue;
        [out addObject:before];
        start = i + 1;
    }
    if (start < n)
        [out addObject:[header substringFromIndex:start]];
    return out;
}

static NSString *
default_path(NSURL *url)
{
    NSString *p = [url path];
    if (![p length] || ![p hasPrefix:@"/"])
        return @"/";
    NSRange last = [p rangeOfString:@"/" options:NSBackwardsSearch];
    return last.location == 0 ? @"/" : [p substringToIndex:last.location];
}

/* The domain of a cookie that has one: with a dot before it, which means the domain and what's under it. A host that is an
   address or a name people register domains under (github.io) can only mean itself. */
static NSString *
attribute_domain(NSString *domain, NSString *host)
{
    domain = [domain lowercaseString];
    if ([domain hasPrefix:@"."])
        domain = [domain substringFromIndex:1];
    if ([domain hasSuffix:@"."])
        domain = [domain substringToIndex:[domain length] - 1];
    if (![domain length])
        return @"";
    if ([domain isEqualToString:host] && ([host _web_looksLikeIPAddress] || _FinchHostIsPublicSuffix(host)))
        return host;
    return [@"." stringByAppendingString:domain];
}

/* The cookie a Set-Cookie line stands for, or nil. */
NSHTTPCookie *
_FinchCookieOfLine(NSString *line, NSURL *URL)
{
    NSArray *parts = [line componentsSeparatedByString:@";"];
    NSString *pair = [parts[0] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    NSRange eq = [pair rangeOfString:@"="];
    if (eq.location == NSNotFound)
        return nil;
    NSMutableDictionary *p = [NSMutableDictionary dictionary];
    p[NSHTTPCookieName] = [[pair substringToIndex:eq.location] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    p[NSHTTPCookieValue] = [[pair substringFromIndex:NSMaxRange(eq)] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    p[NSHTTPCookiePath] = default_path(URL);
    p[NSHTTPCookieDomain] = [[URL host] lowercaseString] ?: @"";
    p[NSHTTPCookieOriginURL] = URL;
    for (NSUInteger i = 1; i < [parts count]; i++) {
        NSString *attr = [parts[i] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        NSRange e2 = [attr rangeOfString:@"="];
        NSString *k = e2.location == NSNotFound ? attr : [attr substringToIndex:e2.location];
        NSString *v = e2.location == NSNotFound ? @"" : [attr substringFromIndex:NSMaxRange(e2)];
        k = [k stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if ([k caseInsensitiveCompare:@"domain"] == NSOrderedSame && [v length]) {
            p[NSHTTPCookieDomain] = attribute_domain(v, p[NSHTTPCookieDomain]);
        } else if ([k caseInsensitiveCompare:@"path"] == NSOrderedSame && [v length]) {
            p[NSHTTPCookiePath] = v; /* (one without a slash is kept, and matches nothing, as on macOS) */
        } else if ([k caseInsensitiveCompare:@"expires"] == NSOrderedSame) {
            NSDate *d = http_date(v);
            if (d)
                p[NSHTTPCookieExpires] = d;
        } else if ([k caseInsensitiveCompare:@"max-age"] == NSOrderedSame) {
            p[NSHTTPCookieMaximumAge] = v;
        } else if ([k caseInsensitiveCompare:@"secure"] == NSOrderedSame) {
            p[NSHTTPCookieSecure] = @"TRUE";
        } else if ([k caseInsensitiveCompare:@"httponly"] == NSOrderedSame) {
            p[kHTTPOnly] = @"TRUE";
        } else if ([k caseInsensitiveCompare:@"samesite"] == NSOrderedSame) {
            p[NSHTTPCookieSameSitePolicy] = [v lowercaseString];
        } else if ([k caseInsensitiveCompare:@"version"] == NSOrderedSame) {
            p[NSHTTPCookieVersion] = v;
        } else if ([k caseInsensitiveCompare:@"comment"] == NSOrderedSame) {
            p[NSHTTPCookieComment] = v;
        }
    }
    NSHTTPCookie *c = [NSHTTPCookie cookieWithProperties:p];
    /* (a secure cookie doesn't come over a connection that isn't) */
    return c && (!c.secure || [[URL scheme] caseInsensitiveCompare:@"https"] == NSOrderedSame) ? c : nil;
}

/* One cookie, as a Set-Cookie header (or document.cookie) writes it. */
+ (NSHTTPCookie *)_cookieForSetCookieString:(NSString *)string forURL:(NSURL *)url partition:(NSString *)partition
{
    return string && url ? [[self cookiesWithResponseHeaderFields:@{@"Set-Cookie" : string} forURL:url] firstObject] : nil;
}

+ (NSArray<NSHTTPCookie *> *)cookiesWithResponseHeaderFields:(NSDictionary<NSString *, NSString *> *)headerFields forURL:(NSURL *)URL
{
    NSMutableArray *cookies = [NSMutableArray array];
    for (NSString *key in headerFields) {
        if ([key caseInsensitiveCompare:@"Set-Cookie"] != NSOrderedSame)
            continue;
        for (NSString *line in split_set_cookie(headerFields[key])) {
            NSHTTPCookie *c = _FinchCookieOfLine(line, URL);
            if (c)
                [cookies addObject:c];
        }
    }
    return cookies;
}

+ (NSDictionary<NSString *, NSString *> *)requestHeaderFieldsWithCookies:(NSArray<NSHTTPCookie *> *)cookies
{
    if (![cookies count])
        return @{};
    NSMutableArray *pairs = [NSMutableArray array];
    for (NSHTTPCookie *c in cookies)
        [pairs addObject:[NSString stringWithFormat:@"%@=%@", c.name, c.value]];
    return @{@"Cookie" : [pairs componentsJoinedByString:@"; "]};
}

@end

#pragma mark - Storage

/* WebKit takes a storage's first variable (_internal) and asks it for notifications about that storage's cookies. Finch's storages
 * always post them (-_changed). */
__attribute__((visibility("default")))
@interface NSHTTPCookieStorageInternal : NSObject
@end

@implementation NSHTTPCookieStorageInternal
- (void)registerForPostingNotificationsWithContext:(NSHTTPCookieStorage *)storage {}
@end

@implementation NSHTTPCookieStorage {
    NSMutableArray<NSHTTPCookie *> *_cookies;
    NSHTTPCookieAcceptPolicy _policy;
    NSString *_file;
    /* who hears about the watched domains' cookies, for WebKit */
    void (^_added)(NSArray *, NSString *);
    void (^_removed)(NSArray *, NSString *, BOOL);
    dispatch_queue_t _watchQueue;
    NSSet<NSString *> *_watched;
    BOOL _overridesSession;
}

static BOOL domain_matches(NSString *host, NSString *domain);

/* WebKit's network process works on the cookies of the app it serves. */
static NSHTTPCookieStorage *replaced_storage;
+ (void)_setSharedHTTPCookieStorage:(NSHTTPCookieStorage *)storage
{
    @synchronized(self) {
        [replaced_storage autorelease];
        replaced_storage = [storage retain];
    }
}

+ (NSHTTPCookieStorage *)sharedHTTPCookieStorage
{
    @synchronized(self) {
        if (replaced_storage)
            return [[replaced_storage retain] autorelease];
    }
    static NSHTTPCookieStorage *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *bundle = [[NSBundle mainBundle] bundleIdentifier] ?: [[NSProcessInfo processInfo] processName];
        s = [[self alloc] _initWithFile:[NSHomeDirectory() stringByAppendingPathComponent:
                                                                   [NSString stringWithFormat:@"Library/HTTPStorages/%@.cookies", bundle]]];
    });
    return s;
}

+ (NSHTTPCookieStorage *)sharedCookieStorageForGroupContainerIdentifier:(NSString *)identifier
{
    static NSMutableDictionary *byGroup;
    @synchronized(self) {
        if (!byGroup)
            byGroup = [[NSMutableDictionary alloc] init];
        NSHTTPCookieStorage *s = byGroup[identifier];
        if (!s) {
            s = [[[self alloc] _initWithFile:[NSHomeDirectory() stringByAppendingPathComponent:
                                                                     [NSString stringWithFormat:@"Library/HTTPStorages/group.%@.cookies", identifier]]] autorelease];
            byGroup[identifier] = s;
        }
        return s;
    }
}

/* One storage for a file in a process, however many ask for it: each writes the whole file. */
+ (NSHTTPCookieStorage *)_finchStorageWithFile:(NSString *)file
{
    static NSMapTable *byFile;
    file = file.stringByStandardizingPath;
    if (!file.length)
        return nil;
    if ([file isEqualToString:[self sharedHTTPCookieStorage]->_file.stringByStandardizingPath])
        return [self sharedHTTPCookieStorage];
    @synchronized(self) {
        if (!byFile)
            byFile = [[NSMapTable strongToWeakObjectsMapTable] retain];
        NSHTTPCookieStorage *s = [byFile objectForKey:file];
        if (!s) {
            s = [[[self alloc] _initWithFile:file] autorelease];
            [byFile setObject:s forKey:file];
        }
        return s;
    }
}

- (NSString *)_finchFile { return _file; }

- (instancetype)init
{
    return [self _initWithFile:nil];
}

- (instancetype)_initWithFile:(NSString *)file
{
    if ((self = [super init])) {
        _internal = [[NSHTTPCookieStorageInternal alloc] init];
        _cookies = [[NSMutableArray alloc] init];
        _policy = NSHTTPCookieAcceptPolicyOnlyFromMainDocumentDomain;
        _file = [file copy];
        for (NSDictionary *p in [NSArray arrayWithContentsOfFile:_file]) {
            NSHTTPCookie *c = [NSHTTPCookie cookieWithProperties:p];
            if (c && (!c.expiresDate || [c.expiresDate timeIntervalSinceNow] > 0))
                [_cookies addObject:c];
        }
    }
    return self;
}

- (void)dealloc
{
    [_internal release];
    [_cookies release];
    [_file release];
    [_added release];
    [_removed release];
    [_watched release];
    if (_watchQueue)
        dispatch_release(_watchQueue);
    [super dealloc];
}

/* (cookies that outlive the session, written whenever the store changes) */
- (void)_save
{
    if (!_file)
        return;
    NSMutableArray *keep = [NSMutableArray array];
    for (NSHTTPCookie *c in _cookies)
        if (!c.sessionOnly) {
            NSMutableDictionary *p = [[c.properties mutableCopy] autorelease];
            [p removeObjectForKey:NSHTTPCookieOriginURL];
            [p removeObjectForKey:NSHTTPCookieMaximumAge];
            id cu = p[NSHTTPCookieCommentURL];
            if ([cu isKindOfClass:[NSURL class]])
                p[NSHTTPCookieCommentURL] = [cu absoluteString];
            [keep addObject:p];
        }
    [[NSFileManager defaultManager] createDirectoryAtPath:[_file stringByDeletingLastPathComponent] withIntermediateDirectories:YES
                                               attributes:nil error:NULL];
    [keep writeToFile:_file atomically:YES];
}

- (void)_changed
{
    [self _save];
    [[NSNotificationCenter defaultCenter] postNotificationName:NSHTTPCookieManagerCookiesChangedNotification object:self];
}

- (void)_dropExpired
{
    NSDate *now = [NSDate date];
    NSIndexSet *gone = [_cookies indexesOfObjectsPassingTest:^BOOL(NSHTTPCookie *c, NSUInteger i, BOOL *stop) {
        return c.expiresDate && [c.expiresDate compare:now] != NSOrderedDescending;
    }];
    [_cookies removeObjectsAtIndexes:gone];
}

- (NSArray<NSHTTPCookie *> *)cookies
{
    @synchronized(self) {
        [self _dropExpired];
        return [[_cookies copy] autorelease];
    }
}

/* Whether this storage's policy counts and not a session's (WebKit). */
- (BOOL)_overrideSessionCookieAcceptPolicy { return _overridesSession; }
- (void)set_overrideSessionCookieAcceptPolicy:(BOOL)flag { _overridesSession = flag; }

- (NSHTTPCookieAcceptPolicy)cookieAcceptPolicy { return _policy; }
- (void)setCookieAcceptPolicy:(NSHTTPCookieAcceptPolicy)p { _policy = p; }

- (void)setCookie:(NSHTTPCookie *)cookie
{
    if (![cookie.domain length] || _policy == NSHTTPCookieAcceptPolicyNever)
        return;
    @synchronized(self) {
        [_cookies removeObject:cookie];
        /* an already-expired cookie deletes the one it names */
        if (!cookie.expiresDate || [cookie.expiresDate timeIntervalSinceNow] > 0)
            [_cookies addObject:cookie];
        else
            cookie = nil;
    }
    if (cookie)
        [self _finchTell:_added cookie:cookie];
    [self _changed];
}

- (void)deleteCookie:(NSHTTPCookie *)cookie
{
    @synchronized(self) {
        [_cookies removeObject:cookie];
    }
    if (cookie && _removed) {
        void (^handler)(NSArray *, NSString *, BOOL) = _removed;
        [self _finchTell:^(NSArray *cookies, NSString *domain) { handler(cookies, domain, NO); } cookie:cookie];
    }
    [self _changed];
}

/* Tells a watcher about a cookie, if it's of a domain it asked about. */
- (void)_finchTell:(void (^)(NSArray *, NSString *))handler cookie:(NSHTTPCookie *)cookie
{
    NSString *domain = cookie.domain;
    if ([domain hasPrefix:@"."])
        domain = [domain substringFromIndex:1];
    if (!handler || !_watchQueue)
        return;
    for (NSString *d in _watched)
        if ([domain isEqualToString:d] || [domain hasSuffix:[@"." stringByAppendingString:d]] ||
            [d hasSuffix:[@"." stringByAppendingString:domain]]) {
            dispatch_async(_watchQueue, ^{ handler(@[ cookie ], d); });
            return;
        }
}

- (void)_setCookiesChangedHandler:(void (^)(NSArray<NSHTTPCookie *> *added, NSString *domain))handler onQueue:(dispatch_queue_t)queue
{
    [_added release];
    _added = [handler copy];
    if (queue)
        [self _finchWatchOn:queue];
}

- (void)_setCookiesRemovedHandler:(void (^)(NSArray<NSHTTPCookie *> *removed, NSString *domain, BOOL all))handler onQueue:(dispatch_queue_t)queue
{
    [_removed release];
    _removed = [handler copy];
    if (queue)
        [self _finchWatchOn:queue];
}

- (void)_finchWatchOn:(dispatch_queue_t)queue
{
    dispatch_retain(queue);
    if (_watchQueue)
        dispatch_release(_watchQueue);
    _watchQueue = queue;
}

- (void)_setSubscribedDomainsForCookieChanges:(NSSet<NSString *> *)domains
{
    [_watched autorelease];
    _watched = [domains copy];
}

/* The cookies a host gets, whatever the path or scheme. */
- (NSArray<NSHTTPCookie *> *)_getCookiesForDomain:(NSString *)domain
{
    NSMutableArray *out = [NSMutableArray array];
    for (NSHTTPCookie *c in [self cookies])
        if (domain_matches(domain, c.domain))
            [out addObject:c];
    return out;
}

- (void)removeCookiesSinceDate:(NSDate *)date
{
    /* (Finch doesn't keep creation dates: all of them go, as all are newer than any date before the store) */
    @synchronized(self) {
        [_cookies removeAllObjects];
    }
    if (_removed && _watchQueue) {
        void (^handler)(NSArray *, NSString *, BOOL) = _removed;
        dispatch_async(_watchQueue, ^{ handler(nil, nil, YES); });
    }
    [self _changed];
}

/* RFC 6265's domain and path matches. No cookie is for all that is registered under a public suffix. */
static BOOL
domain_matches(NSString *host, NSString *domain)
{
    host = [host lowercaseString];
    if ([domain hasPrefix:@"."]) {
        NSString *bare = [domain substringFromIndex:1];
        return ([host isEqualToString:bare] || ([host hasSuffix:domain] && ![host _web_looksLikeIPAddress])) && !_FinchHostIsPublicSuffix(bare);
    }
    return [host isEqualToString:domain];
}

static BOOL
path_matches(NSString *path, NSString *cookiePath)
{
    if (![path length])
        path = @"/";
    if ([path isEqualToString:cookiePath])
        return YES;
    if (![path hasPrefix:cookiePath])
        return NO;
    return [cookiePath hasSuffix:@"/"] || [path characterAtIndex:[cookiePath length]] == '/';
}

- (NSArray<NSHTTPCookie *> *)cookiesForURL:(NSURL *)URL
{
    NSString *host = [URL host];
    if (!host)
        return @[];
    BOOL secure = [[[URL scheme] lowercaseString] isEqualToString:@"https"];
    NSMutableArray *out = [NSMutableArray array];
    @synchronized(self) {
        [self _dropExpired];
        for (NSHTTPCookie *c in _cookies)
            if (domain_matches(host, c.domain) && path_matches([URL path], c.path) && (!c.secure || secure))
                [out addObject:c];
    }
    /* as macOS sends them: longer paths first, then newer cookies, then by name */
    [out sortUsingComparator:^NSComparisonResult(NSHTTPCookie *a, NSHTTPCookie *b) {
        return a.path.length > b.path.length ? NSOrderedAscending : a.path.length < b.path.length ? NSOrderedDescending
            : a->_made > b->_made ? NSOrderedAscending : a->_made < b->_made ? NSOrderedDescending : [a.name compare:b.name];
    }];
    return out;
}

/* Whether a host may set the cookie: for itself or a domain it is in, but not for all that is registered under a public
   suffix; and what the prefixes of a cookie's name promise (RFC 6265bis) has to be so. */
static BOOL
may_set(NSString *host, NSHTTPCookie *c)
{
    NSString *domain = c.domain;
    if (!domain_matches(host, domain))
        return NO;
    if ([c.name hasPrefix:@"__Secure-"])
        return c.secure;
    if ([c.name hasPrefix:@"__Host-"])
        return c.secure && [c.path isEqualToString:@"/"] && ![domain hasPrefix:@"."];
    return YES;
}

/* Whether a page that came without TLS would replace, remove or shadow a secure cookie: anyone on the way could have
   written the page. Any path counts, as on macOS. */
- (BOOL)_finchSecureCookieStandsAgainst:(NSHTTPCookie *)c
{
    NSString *(^plain)(NSString *) = ^(NSString *domain) { return [domain hasPrefix:@"."] ? [domain substringFromIndex:1] : domain ?: @""; };
    for (NSHTTPCookie *had in [self cookies])
        if (had.secure && [had.name isEqualToString:c.name] &&
            (domain_matches(plain(had.domain), [@"." stringByAppendingString:plain(c.domain)]) ||
                domain_matches(plain(c.domain), [@"." stringByAppendingString:plain(had.domain)])))
            return YES;
    return NO;
}

- (void)setCookies:(NSArray<NSHTTPCookie *> *)cookies forURL:(NSURL *)URL mainDocumentURL:(NSURL *)mainDocumentURL
{
    if (_policy == NSHTTPCookieAcceptPolicyNever)
        return;
    NSString *host = [URL host];
    NSString *main = [[mainDocumentURL host] lowercaseString];
    for (NSHTTPCookie *c in cookies) {
        if (host && !may_set(host, c))
            continue;
        if ([URL.scheme caseInsensitiveCompare:@"http"] == NSOrderedSame && [self _finchSecureCookieStandsAgainst:c])
            continue;
        /* only from the main document's domain: a cookie for another site is refused */
        if (_policy == NSHTTPCookieAcceptPolicyOnlyFromMainDocumentDomain && main && !domain_matches(main, c.domain) &&
            !domain_matches(c.domain.length && [c.domain hasPrefix:@"."] ? [c.domain substringFromIndex:1] : c.domain, [@"." stringByAppendingString:main]))
            continue;
        [self setCookie:c];
    }
}

- (NSArray<NSHTTPCookie *> *)sortedCookiesUsingDescriptors:(NSArray<NSSortDescriptor *> *)sortOrder
{
    return [[self cookies] sortedArrayUsingDescriptors:sortOrder];
}

- (void)storeCookies:(NSArray<NSHTTPCookie *> *)cookies forTask:(NSURLSessionTask *)task
{
    NSURLRequest *r = task.currentRequest ?: task.originalRequest;
    [self setCookies:cookies forURL:r.URL mainDocumentURL:r.mainDocumentURL ?: r.URL];
}

- (void)getCookiesForTask:(NSURLSessionTask *)task completionHandler:(void (^)(NSArray<NSHTTPCookie *> *))completionHandler
{
    NSURLRequest *r = task.currentRequest ?: task.originalRequest;
    if (completionHandler)
        completionHandler([self cookiesForURL:r.URL]);
}

@end
