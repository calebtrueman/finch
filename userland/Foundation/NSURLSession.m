/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The URL loading system: NSURLRequest and NSMutableURLRequest, NSURLResponse and
 * NSHTTPURLResponse, and NSURLSession with its configuration and data and download
 * tasks. Apple's is CFNetwork's, re-exported by Foundation; Finch's lives in
 * Foundation itself and loads:
 *   - file: URLs, by reading the file;
 *   - data: URLs (RFC 2397), base64 or percent-encoded;
 *   - http: and https: URLs over HTTP/1.1, and HTTP/2 where the server has it
 *     (NSURLSessionHTTP2.m) (TLS through OpenSSL, linked privately,
 *     verifying the server against /etc/ssl/cert.pem), following redirects, with
 *     chunked and length-delimited bodies.
 * Tasks run on a private queue; completion handlers and delegate calls go to the
 * session's delegate queue. Responses are cached and custom protocols answer requests
 * through NSURLCache.m. Cookies are sent and kept through the session's cookie storage
 * (NSHTTPCookie.m). Basic, Digest, NTLM (NSURLSessionNTLM.m) and server-trust
 * authentication challenges work; background sessions aren't there yet. WebSocket and stream tasks are in
 * NSURLSessionSockets.m, over the connections here (NSURLSession_Finch.h).
 */
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import "NSURLSessionNTLM_Finch.h"
#include <arpa/inet.h>
#include <netdb.h>
#include <fcntl.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <os/lock.h>
#include <pthread.h>
#include <sys/stat.h>
#include <openssl/err.h>
#include <openssl/md5.h>
#include <openssl/ssl.h>
#include <openssl/x509v3.h>
#include <sys/socket.h>
#include <unistd.h>

#include "FinchSocketWait.h"
#include "NSURLSession_Finch.h"
#import "NSURLSessionCoding_Finch.h"
#import "NSURLSessionHTTP1_Finch.h"
#import "NSURLSessionProxy_Finch.h"
#import "NSHSTSStorage_Finch.h"
#import "NSHTTPAlternativeServices_Finch.h"
#import <objc/runtime.h>
#include "NSURLSessionHTTP2_Finch.h"
#include "NSURLSessionHTTP3_Finch.h"

const int64_t NSURLSessionTransferSizeUnknown = -1;
const float NSURLSessionTaskPriorityDefault = 0.5f;
const float NSURLSessionTaskPriorityLow = 0.25f;
const float NSURLSessionTaskPriorityHigh = 0.75f;
NSString *const NSURLSessionDownloadTaskResumeData = @"NSURLSessionDownloadTaskResumeData";
NSString *const NSURLSessionUploadTaskResumeData = @"NSURLSessionUploadTaskResumeData";

#pragma mark - NSURLRequest

@implementation NSURLRequest {
  @protected
    NSURL *_URL;
    NSURLRequestCachePolicy _cachePolicy;
    NSTimeInterval _timeout;
    NSURL *_mainDocumentURL;
    NSURLRequestNetworkServiceType _serviceType;
    BOOL _allowsCellular, _allowsExpensive, _allowsConstrained, _allowsUltraConstrained, _handlesCookies, _pipelining, _assumesHTTP3, _requiresDNSSEC;
    NSString *_method;
    NSMutableDictionary<NSString *, NSString *> *_headers;
    NSData *_body;
    NSInputStream *_bodyStream;
    NSURLRequestAttribution _attribution;
    NSMutableDictionary *_properties; /* (NSURLProtocol's, carried by copies) */
}

+ (BOOL)supportsSecureCoding { return YES; }
static _Atomic(double) default_timeout = 60;
+ (void)setDefaultTimeoutInterval:(NSTimeInterval)seconds { default_timeout = seconds; }
+ (NSTimeInterval)defaultTimeoutInterval { return default_timeout; }
+ (instancetype)requestWithURL:(NSURL *)URL { return [[[self alloc] initWithURL:URL] autorelease]; }
+ (instancetype)requestWithURL:(NSURL *)URL cachePolicy:(NSURLRequestCachePolicy)cachePolicy timeoutInterval:(NSTimeInterval)timeout
{
    return [[[self alloc] initWithURL:URL cachePolicy:cachePolicy timeoutInterval:timeout] autorelease];
}

- (instancetype)init { return [self initWithURL:(NSURL *_Nonnull)nil]; }
- (instancetype)initWithURL:(NSURL *)URL { return [self initWithURL:URL cachePolicy:NSURLRequestUseProtocolCachePolicy timeoutInterval:default_timeout]; }

- (instancetype)initWithURL:(NSURL *)URL cachePolicy:(NSURLRequestCachePolicy)cachePolicy timeoutInterval:(NSTimeInterval)timeout
{
    if ((self = [super init])) {
        _URL = [URL copy];
        _cachePolicy = cachePolicy;
        _timeout = timeout;
        _allowsCellular = _allowsExpensive = _allowsConstrained = _handlesCookies = YES;
        _method = @"GET";
        _headers = [NSMutableDictionary new];
    }
    return self;
}

- (void)dealloc
{
    [_URL release];
    [_mainDocumentURL release];
    [_method release];
    [_headers release];
    [_body release];
    [_bodyStream release];
    [_properties release];
    [super dealloc];
}

- (id)_finchPropertyForKey:(NSString *)key
{
    @synchronized(self) {
        return [[[_properties objectForKey:key] retain] autorelease];
    }
}

- (void)_finchSetProperty:(id)value forKey:(NSString *)key
{
    @synchronized(self) {
        if (!_properties)
            _properties = [NSMutableDictionary new];
        [_properties setObject:value forKey:key];
    }
}

- (void)_finchRemovePropertyForKey:(NSString *)key
{
    @synchronized(self) {
        [_properties removeObjectForKey:key];
    }
}

/* What programs have put there, as far as it can go into a property list. */
- (NSDictionary *)_finchProtocolProperties
{
    NSMutableDictionary *all = [NSMutableDictionary dictionary];
    @synchronized(self) {
        for (NSString *key in _properties)
            if (![key hasPrefix:@"_Finch"] &&
                [NSPropertyListSerialization propertyList:_properties[key] isValidForFormat:NSPropertyListBinaryFormat_v1_0])
                all[key] = _properties[key];
    }
    return all;
}

- (void)_finchCopyTo:(NSURLRequest *)r
{
    r->_URL = [_URL copy];
    r->_cachePolicy = _cachePolicy;
    r->_timeout = _timeout;
    r->_mainDocumentURL = [_mainDocumentURL copy];
    r->_serviceType = _serviceType;
    r->_allowsCellular = _allowsCellular, r->_allowsExpensive = _allowsExpensive, r->_allowsConstrained = _allowsConstrained;
    r->_allowsUltraConstrained = _allowsUltraConstrained, r->_requiresDNSSEC = _requiresDNSSEC;
    r->_handlesCookies = _handlesCookies, r->_pipelining = _pipelining, r->_assumesHTTP3 = _assumesHTTP3;
    r->_method = [_method copy];
    r->_headers = [_headers mutableCopy];
    r->_body = [_body copy];
    r->_bodyStream = [_bodyStream retain];
    r->_attribution = _attribution;
    r->_properties = [_properties mutableCopy];
}

/* Becomes what `r` is (for an init that wraps it). */
- (void)_finchAdopt:(NSURLRequest *)r
{
    [_URL release];
    [_mainDocumentURL release];
    [_method release];
    [_headers release];
    [_body release];
    [_bodyStream release];
    [_properties release];
    [r _finchCopyTo:self];
}

- (id)copyWithZone:(NSZone *)zone
{
    if ([self class] == [NSURLRequest class])
        return [self retain];
    NSURLRequest *r = [[NSURLRequest allocWithZone:zone] init];
    [r->_headers release];
    [r->_method release];
    [self _finchCopyTo:r];
    return r;
}

- (id)mutableCopyWithZone:(NSZone *)zone
{
    NSMutableURLRequest *r = [[NSMutableURLRequest allocWithZone:zone] init];
    [((NSURLRequest *)r)->_headers release];
    [((NSURLRequest *)r)->_method release];
    [self _finchCopyTo:r];
    return r;
}

- (NSURL *)URL { return _URL; }
- (NSURLRequestCachePolicy)cachePolicy { return _cachePolicy; }
- (NSTimeInterval)timeoutInterval { return _timeout; }
- (NSURL *)mainDocumentURL { return _mainDocumentURL; }
- (NSURLRequestNetworkServiceType)networkServiceType { return _serviceType; }
- (BOOL)allowsCellularAccess { return _allowsCellular; }
- (BOOL)allowsExpensiveNetworkAccess { return _allowsExpensive; }
- (BOOL)allowsConstrainedNetworkAccess { return _allowsConstrained; }
- (BOOL)allowsUltraConstrainedNetworkAccess { return _allowsUltraConstrained; }
- (BOOL)assumesHTTP3Capable { return _assumesHTTP3; }
- (NSURLRequestAttribution)attribution { return _attribution; }
- (BOOL)requiresDNSSECValidation { return _requiresDNSSEC; }
- (BOOL)allowsPersistentDNS { return NO; }
- (NSString *)cookiePartitionIdentifier { return nil; }
- (NSString *)HTTPMethod { return _method; }
- (NSDictionary<NSString *, NSString *> *)allHTTPHeaderFields { return [_headers count] ? [[_headers copy] autorelease] : nil; }
- (NSData *)HTTPBody { return _body; }
- (NSInputStream *)HTTPBodyStream { return _bodyStream; }
- (BOOL)HTTPShouldHandleCookies { return _handlesCookies; }
- (BOOL)HTTPShouldUsePipelining { return _pipelining; }

/* Header names compare without case. */
- (NSString *)valueForHTTPHeaderField:(NSString *)field
{
    for (NSString *k in _headers)
        if ([k caseInsensitiveCompare:field] == NSOrderedSame)
            return _headers[k];
    return nil;
}

- (BOOL)isEqual:(id)other
{
    if (other == self)
        return YES;
    if (![other isKindOfClass:[NSURLRequest class]])
        return NO;
    NSURLRequest *o = other;
    /* (the timeout, the body and the service type don't count, as in Apple's) */
    return (_URL == o->_URL || [_URL isEqual:o->_URL]) && [_method isEqual:o->_method] && [_headers isEqual:o->_headers] &&
           (_mainDocumentURL == o->_mainDocumentURL || [_mainDocumentURL isEqual:o->_mainDocumentURL]) &&
           _cachePolicy == o->_cachePolicy && _allowsCellular == o->_allowsCellular && _allowsExpensive == o->_allowsExpensive &&
           _allowsConstrained == o->_allowsConstrained && _allowsUltraConstrained == o->_allowsUltraConstrained &&
           _handlesCookies == o->_handlesCookies && _assumesHTTP3 == o->_assumesHTTP3 &&
           _requiresDNSSEC == o->_requiresDNSSEC && _attribution == o->_attribution;
}

- (NSUInteger)hash { return [_URL hash] ^ (NSUInteger)_cachePolicy; }

- (NSString *)description { return [NSString stringWithFormat:@"<%@: %p> { URL: %@ }", [self class], self, _URL]; }

- (void)encodeWithCoder:(NSCoder *)coder
{
    [coder encodeObject:_URL forKey:@"URL"];
    [coder encodeInteger:(NSInteger)_cachePolicy forKey:@"cachePolicy"];
    [coder encodeDouble:_timeout forKey:@"timeoutInterval"];
    [coder encodeObject:_method forKey:@"HTTPMethod"];
    [coder encodeObject:_headers forKey:@"headers"];
    [coder encodeObject:_body forKey:@"HTTPBody"];
    [coder encodeObject:_mainDocumentURL forKey:@"mainDocumentURL"];
    [coder encodeInteger:(NSInteger)_serviceType forKey:@"networkServiceType"];
    [coder encodeInteger:(NSInteger)_attribution forKey:@"attribution"];
    [coder encodeBool:_allowsCellular forKey:@"allowsCellularAccess"];
    [coder encodeBool:_allowsExpensive forKey:@"allowsExpensiveNetworkAccess"];
    [coder encodeBool:_allowsConstrained forKey:@"allowsConstrainedNetworkAccess"];
    [coder encodeBool:_allowsUltraConstrained forKey:@"allowsUltraConstrainedNetworkAccess"];
    [coder encodeBool:_handlesCookies forKey:@"HTTPShouldHandleCookies"];
    [coder encodeBool:_assumesHTTP3 forKey:@"assumesHTTP3Capable"];
    [coder encodeBool:_requiresDNSSEC forKey:@"requiresDNSSECValidation"];
}

- (instancetype)initWithCoder:(NSCoder *)coder
{
    NSURL *u = [coder decodeObjectOfClass:[NSURL class] forKey:@"URL"];
    if ((self = [self initWithURL:u cachePolicy:(NSURLRequestCachePolicy)[coder decodeIntegerForKey:@"cachePolicy"]
                  timeoutInterval:[coder decodeDoubleForKey:@"timeoutInterval"]])) {
        NSString *m = [coder decodeObjectOfClass:[NSString class] forKey:@"HTTPMethod"];
        if (m) {
            [_method release];
            _method = [m copy];
        }
        NSDictionary *h = [coder decodeObjectOfClasses:[NSSet setWithObjects:[NSDictionary class], [NSString class], nil]
                                                forKey:@"headers"];
        if (h)
            [_headers setDictionary:h];
        _body = [[coder decodeObjectOfClass:[NSData class] forKey:@"HTTPBody"] copy];
        if ([coder containsValueForKey:@"allowsCellularAccess"]) {
            _mainDocumentURL = [[coder decodeObjectOfClass:[NSURL class] forKey:@"mainDocumentURL"] copy];
            _serviceType = (NSURLRequestNetworkServiceType)[coder decodeIntegerForKey:@"networkServiceType"];
            _attribution = (NSURLRequestAttribution)[coder decodeIntegerForKey:@"attribution"];
            _allowsCellular = [coder decodeBoolForKey:@"allowsCellularAccess"];
            _allowsExpensive = [coder decodeBoolForKey:@"allowsExpensiveNetworkAccess"];
            _allowsConstrained = [coder decodeBoolForKey:@"allowsConstrainedNetworkAccess"];
            _allowsUltraConstrained = [coder decodeBoolForKey:@"allowsUltraConstrainedNetworkAccess"];
            _handlesCookies = [coder decodeBoolForKey:@"HTTPShouldHandleCookies"];
            _assumesHTTP3 = [coder decodeBoolForKey:@"assumesHTTP3Capable"];
            _requiresDNSSEC = [coder decodeBoolForKey:@"requiresDNSSECValidation"];
        }
    }
    return self;
}

@end

@implementation NSMutableURLRequest

- (void)setURL:(NSURL *)URL
{
    [_URL autorelease];
    _URL = [URL copy];
}
- (void)setCachePolicy:(NSURLRequestCachePolicy)p { _cachePolicy = p; }
- (void)setTimeoutInterval:(NSTimeInterval)t { _timeout = t; }
- (void)setMainDocumentURL:(NSURL *)u
{
    [_mainDocumentURL autorelease];
    _mainDocumentURL = [u copy];
}
- (void)setNetworkServiceType:(NSURLRequestNetworkServiceType)t { _serviceType = t; }
- (void)setAllowsCellularAccess:(BOOL)f { _allowsCellular = f; }
- (void)setAllowsExpensiveNetworkAccess:(BOOL)f { _allowsExpensive = f; }
- (void)setAllowsConstrainedNetworkAccess:(BOOL)f { _allowsConstrained = f; }
- (void)setAllowsUltraConstrainedNetworkAccess:(BOOL)f { _allowsUltraConstrained = f; }
- (void)setAssumesHTTP3Capable:(BOOL)f { _assumesHTTP3 = f; }
- (void)setAttribution:(NSURLRequestAttribution)a { _attribution = a; }
- (void)setRequiresDNSSECValidation:(BOOL)f { _requiresDNSSEC = f; }
- (void)setAllowsPersistentDNS:(BOOL)f {}
- (void)setCookiePartitionIdentifier:(NSString *)s {}
- (void)setHTTPMethod:(NSString *)m
{
    [_method autorelease];
    _method = [(m ?: @"GET") copy];
}
- (void)setAllHTTPHeaderFields:(NSDictionary<NSString *, NSString *> *)fields
{
    [_headers removeAllObjects];
    for (NSString *k in fields)
        [self setValue:fields[k] forHTTPHeaderField:k];
}
- (void)setValue:(NSString *)value forHTTPHeaderField:(NSString *)field
{
    for (NSString *k in [_headers allKeys])
        if ([k caseInsensitiveCompare:field] == NSOrderedSame)
            [_headers removeObjectForKey:k];
    if (value)
        _headers[field] = value;
}
- (void)addValue:(NSString *)value forHTTPHeaderField:(NSString *)field
{
    NSString *old = [self valueForHTTPHeaderField:field];
    [self setValue:old ? [NSString stringWithFormat:@"%@,%@", old, value] : value forHTTPHeaderField:field];
}
- (void)setHTTPBody:(NSData *)body
{
    /* (a request has a body or a stream, not both) */
    [_body autorelease];
    _body = [body copy];
    [_bodyStream autorelease];
    _bodyStream = nil;
}
- (void)setHTTPBodyStream:(NSInputStream *)s
{
    [_bodyStream autorelease];
    _bodyStream = [s retain];
    [_body autorelease];
    _body = nil;
}
- (void)setHTTPShouldHandleCookies:(BOOL)f { _handlesCookies = f; }
- (void)setHTTPShouldUsePipelining:(BOOL)f { _pipelining = f; }

- (id)copyWithZone:(NSZone *)zone
{
    NSMutableURLRequest *r = [[NSMutableURLRequest allocWithZone:zone] init];
    [((NSURLRequest *)r)->_headers release];
    [((NSURLRequest *)r)->_method release];
    [self _finchCopyTo:r];
    return r;
}

@end

#pragma mark - NSURLResponse

/* The extensions of a MIME type's files, for suggested file names: first the one to add to a name
   without a fitting one, then the others that fit (*: any does). */
static NSArray *
extensions_for_mime(NSString *type)
{
    static NSDictionary *exts;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      exts = [@{
                @"text/plain" : @"txt text c h m mm cc cpp cxx hpp swift php py rb pl sh bash zsh csh command js mjs ts md markdown csv tsv log tex java kt go rs lua sql r s patch diff",
                @"text/html" : @"html htm shtml", @"text/css" : @"css", @"text/javascript" : @"js mjs",
                @"text/xml" : @"xml xhtml xht plist svg svgz rss mobileconfig",
                @"application/xml" : @"xml xhtml xht plist svg svgz rss mobileconfig", @"application/xhtml+xml" : @"xhtml xht",
                @"text/csv" : @"csv", @"text/markdown" : @"md markdown", @"text/rtf" : @"rtf", @"text/calendar" : @"ics",
                @"text/vcard" : @"vcf vcard", @"text/x-vcard" : @"vcf vcard", @"application/json" : @"json",
                @"application/pdf" : @"pdf", @"application/postscript" : @"ps eps", @"application/zip" : @"zip *",
                @"application/gzip" : @"gz *", @"application/x-gzip" : @"gz *", @"application/x-tar" : @"tar *",
                @"application/x-bzip2" : @"bz2 *", @"application/x-7z-compressed" : @"7z *", @"application/msword" : @"doc",
                @"application/vnd.openxmlformats-officedocument.wordprocessingml.document" : @"docx",
                @"application/vnd.ms-excel" : @"xls",
                @"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet" : @"xlsx",
                @"application/vnd.ms-powerpoint" : @"ppt",
                @"application/vnd.openxmlformats-officedocument.presentationml.presentation" : @"pptx",
                @"application/epub+zip" : @"epub", @"application/java-archive" : @"jar *",
                @"application/x-apple-diskimage" : @"dmg *", @"application/rss+xml" : @"rss", @"image/png" : @"png",
                @"image/jpeg" : @"jpeg jpg jpe", @"image/jpg" : @"jpeg jpg jpe", @"image/gif" : @"gif",
                @"image/tiff" : @"tiff tif", @"image/bmp" : @"bmp dib", @"image/webp" : @"webp", @"image/heic" : @"heic",
                @"image/heif" : @"heif", @"image/avif" : @"avif", @"image/svg+xml" : @"svg svgz",
                @"image/vnd.microsoft.icon" : @"ico", @"image/vnd.adobe.photoshop" : @"psd", @"audio/mpeg" : @"mp3",
                @"audio/mp3" : @"mp3", @"audio/mp4" : @"mp4 m4a", @"audio/x-m4a" : @"m4a", @"audio/aac" : @"aac",
                @"audio/wav" : @"wav wave", @"audio/x-wav" : @"wav wave", @"audio/aiff" : @"aiff aif",
                @"audio/x-aiff" : @"aiff aif", @"audio/flac" : @"flac", @"audio/ogg" : @"ogg oga", @"audio/midi" : @"midi mid",
                @"video/mp4" : @"mp4 m4v", @"video/quicktime" : @"mov qt", @"video/x-m4v" : @"m4v",
                @"video/mpeg" : @"mpg mpeg", @"video/webm" : @"webm", @"video/x-msvideo" : @"avi", @"video/3gpp" : @"3gp",
                @"font/ttf" : @"ttf", @"font/otf" : @"otf"} retain];
    });
    return type ? [exts[[type lowercaseString]] componentsSeparatedByString:@" "] : nil;
}

@implementation NSURLResponse {
  @protected
    NSURL *_URL;
    NSString *_MIMEType, *_encoding;
    long long _length;
}

+ (BOOL)supportsSecureCoding { return YES; }

- (instancetype)initWithURL:(NSURL *)URL MIMEType:(NSString *)MIMEType expectedContentLength:(NSInteger)length
           textEncodingName:(NSString *)name
{
    if ((self = [super init])) {
        _URL = [URL copy];
        _MIMEType = [MIMEType copy];
        _length = length;
        _encoding = [name copy];
    }
    return self;
}

- (void)dealloc
{
    [_URL release];
    [_MIMEType release];
    [_encoding release];
    [super dealloc];
}

- (id)copyWithZone:(NSZone *)zone { return [self retain]; }
- (NSURL *)URL { return _URL; }
- (NSString *)MIMEType { return _MIMEType; }
- (void)_finchSetMIMEType:(NSString *)type
{
    [_MIMEType autorelease];
    _MIMEType = [type copy];
}
- (void)_finchSetExpectedContentLength:(long long)length { _length = length; }
- (long long)expectedContentLength { return _length; }
- (NSString *)textEncodingName { return _encoding; }

- (NSString *)suggestedFilename
{
    NSString *name = [[_URL path] lastPathComponent];
    if (![name length] || [name isEqualToString:@"/"])
        name = [_URL host] ?: @"Unknown";
    if ([name isEqualToString:@"Unknown"])
        return name;
    NSArray *extensions = extensions_for_mime(_MIMEType);
    NSString *own = [[name pathExtension] lowercaseString];
    if (extensions && ![extensions containsObject:own] && !([own length] && [extensions containsObject:@"*"]))
        name = [name stringByAppendingPathExtension:extensions[0]];
    return name;
}

- (void)encodeWithCoder:(NSCoder *)coder
{
    [coder encodeObject:_URL forKey:@"URL"];
    [coder encodeObject:_MIMEType forKey:@"MIMEType"];
    [coder encodeInt64:_length forKey:@"expectedContentLength"];
    [coder encodeObject:_encoding forKey:@"textEncodingName"];
}

- (instancetype)initWithCoder:(NSCoder *)coder
{
    return [self initWithURL:[coder decodeObjectOfClass:[NSURL class] forKey:@"URL"]
                    MIMEType:[coder decodeObjectOfClass:[NSString class] forKey:@"MIMEType"]
       expectedContentLength:(NSInteger)[coder decodeInt64ForKey:@"expectedContentLength"]
            textEncodingName:[coder decodeObjectOfClass:[NSString class] forKey:@"textEncodingName"]];
}

@end

@interface NSHTTPURLResponse (FinchServerTrust)
- (SecTrustRef)_finchServerTrust;
- (void)_finchSetServerTrust:(SecTrustRef)trust;
@end

@implementation NSHTTPURLResponse {
    NSInteger _status;
    NSDictionary *_fields;
    SecTrustRef _trust;
}

/* The certificates of the server it came from, for CFNetwork (not archived). */
- (SecTrustRef)_finchServerTrust { return _trust; }
- (void)_finchSetServerTrust:(SecTrustRef)trust
{
    if (trust)
        CFRetain(trust);
    if (_trust)
        CFRelease(_trust);
    _trust = trust;
}

- (instancetype)initWithURL:(NSURL *)url statusCode:(NSInteger)statusCode HTTPVersion:(NSString *)version
               headerFields:(NSDictionary<NSString *, NSString *> *)fields
{
    NSString *type = nil, *charset = nil;
    NSString *ct = nil;
    for (NSString *k in fields)
        if ([k caseInsensitiveCompare:@"Content-Type"] == NSOrderedSame)
            ct = fields[k];
    if (ct) {
        NSArray *parts = [ct componentsSeparatedByString:@";"];
        type = [[parts[0] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] lowercaseString];
        for (NSString *p in parts) {
            NSString *t = [p stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            if ([[t lowercaseString] hasPrefix:@"charset="])
                charset = [[t substringFromIndex:8] lowercaseString];
        }
    }
    long long length = -1;
    for (NSString *k in fields)
        if ([k caseInsensitiveCompare:@"Content-Length"] == NSOrderedSame)
            length = [fields[k] longLongValue];
    if ((self = [super initWithURL:url MIMEType:type expectedContentLength:(NSInteger)length textEncodingName:charset])) {
        _status = statusCode;
        _fields = [fields copy] ?: [NSDictionary new];
    }
    return self;
}

- (void)dealloc
{
    [_fields release];
    if (_trust)
        CFRelease(_trust);
    [super dealloc];
}

- (void)encodeWithCoder:(NSCoder *)coder
{
    [super encodeWithCoder:coder];
    [coder encodeInteger:_status forKey:@"statusCode"];
    [coder encodeObject:_fields forKey:@"allHeaderFields"];
}

- (instancetype)initWithCoder:(NSCoder *)coder
{
    if ((self = [super initWithCoder:coder])) {
        _status = [coder decodeIntegerForKey:@"statusCode"];
        _fields = [[coder decodeObjectOfClasses:[NSSet setWithObjects:[NSDictionary class], [NSString class], nil] forKey:@"allHeaderFields"] copy]
                      ?: [NSDictionary new];
    }
    return self;
}

- (NSInteger)statusCode { return _status; }

/* A Content-Disposition filename, if the server gave one. */
- (NSString *)suggestedFilename
{
    NSString *cd = [self valueForHTTPHeaderField:@"Content-Disposition"];
    for (NSString *part in [cd componentsSeparatedByString:@";"]) {
        NSString *t = [part stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if ([[t lowercaseString] hasPrefix:@"filename="]) {
            NSString *name = [[t substringFromIndex:9] stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\""]];
            name = [name lastPathComponent];
            if ([name length])
                return name;
        }
    }
    return [super suggestedFilename];
}
- (NSDictionary *)allHeaderFields { return _fields; }

- (NSString *)valueForHTTPHeaderField:(NSString *)field
{
    for (NSString *k in _fields)
        if ([k caseInsensitiveCompare:field] == NSOrderedSame)
            return _fields[k];
    return nil;
}

+ (NSString *)localizedStringForStatusCode:(NSInteger)code
{
    switch (code) {
    case 200: return @"no error";
    case 201: return @"created";
    case 204: return @"no content";
    case 301: return @"moved permanently";
    case 302: return @"found";
    case 304: return @"not modified";
    case 400: return @"bad request";
    case 401: return @"unauthorized";
    case 403: return @"forbidden";
    case 404: return @"not found";
    case 500: return @"internal server error";
    case 503: return @"service unavailable";
    }
    return code < 200 ? @"informational" : code < 300 ? @"success" : code < 400 ? @"redirected" : code < 500 ? @"client error" : @"server error";
}

@end

#pragma mark - Loading

typedef NS_ENUM(NSUInteger, FinchMetricDateField) {
    FinchMetricFetchStart,
    FinchMetricDomainLookupStart,
    FinchMetricDomainLookupEnd,
    FinchMetricConnectStart,
    FinchMetricConnectEnd,
    FinchMetricSecureConnectionStart,
    FinchMetricSecureConnectionEnd,
    FinchMetricRequestStart,
    FinchMetricRequestEnd,
    FinchMetricResponseStart,
    FinchMetricResponseEnd,
};

@interface NSURLResponse (Finch)
- (void)_finchSetMIMEType:(NSString *)type;
- (void)_finchSetExpectedContentLength:(long long)length;
@end

@interface NSURLSessionTaskTransactionMetrics (Finch)
- (instancetype)_finchInitWithRequest:(NSURLRequest *)request;
- (void)_finchSetDate:(NSDate *)date field:(FinchMetricDateField)field;
- (void)_finchSetResponse:(NSURLResponse *)response;
- (void)_finchSetNetworkProtocolName:(NSString *)name;
- (void)_finchSetResourceFetchType:(NSURLSessionTaskMetricsResourceFetchType)type;
- (void)_finchSetRequestHeaderBytes:(int64_t)bytes bodyBytes:(int64_t)bodyBytes;
- (void)_finchSetResponseHeaderBytes:(int64_t)headerBytes bodyBytes:(int64_t)bodyBytes decodedBytes:(int64_t)decodedBytes;
- (void)_finchSetAddressesWithSocket:(int)fd;
- (void)_finchSetConnection:(const Connection *)c; /* its addresses, and whether they're a proxy's */
- (void)_finchForgetConnection;
- (void)_finchSetTLSVersion:(uint16_t)version cipherSuite:(uint16_t)cipherSuite;
- (void)_finchSetReusedConnection:(BOOL)reused;
@end

@interface NSURLSessionTaskMetrics (Finch)
- (instancetype)_finchInitWithStartDate:(NSDate *)startDate endDate:(NSDate *)endDate
                      transactionMetrics:(NSArray *)transactionMetrics redirectCount:(NSUInteger)redirectCount;
@end

@interface FinchURLTaskMetricsCollector : NSObject
- (instancetype)initWithTaskStartDate:(NSDate *)startDate;
- (NSURLSessionTaskTransactionMetrics *)beginTransactionForRequest:(NSURLRequest *)request;
- (void)recordRedirect;
- (NSURLSessionTaskMetrics *)metricsForEndDate:(NSDate *)endDate request:(NSURLRequest *)request response:(NSURLResponse *)response;
@end

@implementation NSURLSessionTaskTransactionMetrics {
    NSURLRequest *_request;
    NSURLResponse *_response;
    BOOL _reusedConnection, _proxyConnection;
    NSDate *_fetchStartDate, *_domainLookupStartDate, *_domainLookupEndDate, *_connectStartDate, *_connectEndDate;
    NSDate *_secureConnectionStartDate, *_secureConnectionEndDate, *_requestStartDate, *_requestEndDate;
    NSDate *_responseStartDate, *_responseEndDate;
    NSString *_networkProtocolName, *_localAddress, *_remoteAddress;
    NSNumber *_localPort, *_remotePort, *_negotiatedTLSProtocolVersion, *_negotiatedTLSCipherSuite;
    NSURLSessionTaskMetricsResourceFetchType _resourceFetchType;
    int64_t _requestHeaderBytes, _requestBodyBytes, _responseHeaderBytes, _responseBodyBytes, _decodedBodyBytes;
    NSURLSessionTaskMetricsDomainResolutionProtocol _domainResolutionProtocol;
}

- (instancetype)_finchInitWithRequest:(NSURLRequest *)request
{
    if ((self = [super init])) {
        _request = [request copy];
        _fetchStartDate = [[NSDate date] retain];
        _resourceFetchType = NSURLSessionTaskMetricsResourceFetchTypeUnknown;
        _domainResolutionProtocol = NSURLSessionTaskMetricsDomainResolutionProtocolUnknown;
    }
    return self;
}

- (instancetype)init
{
    @throw [NSException exceptionWithName:NSInvalidArgumentException reason:@"NSURLSessionTaskTransactionMetrics cannot be initialized directly" userInfo:nil];
}

- (void)dealloc
{
    [_request release];
    [_response release];
    [_fetchStartDate release];
    [_domainLookupStartDate release];
    [_domainLookupEndDate release];
    [_connectStartDate release];
    [_connectEndDate release];
    [_secureConnectionStartDate release];
    [_secureConnectionEndDate release];
    [_requestStartDate release];
    [_requestEndDate release];
    [_responseStartDate release];
    [_responseEndDate release];
    [_networkProtocolName release];
    [_localAddress release];
    [_remoteAddress release];
    [_localPort release];
    [_remotePort release];
    [_negotiatedTLSProtocolVersion release];
    [_negotiatedTLSCipherSuite release];
    [super dealloc];
}

- (NSURLRequest *)request { return _request; }
- (NSURLResponse *)response { return _response; }
- (NSDate *)fetchStartDate { return _fetchStartDate; }
- (NSDate *)domainLookupStartDate { return _domainLookupStartDate; }
- (NSDate *)domainLookupEndDate { return _domainLookupEndDate; }
- (NSDate *)connectStartDate { return _connectStartDate; }
- (NSDate *)connectEndDate { return _connectEndDate; }
- (NSDate *)secureConnectionStartDate { return _secureConnectionStartDate; }
- (NSDate *)secureConnectionEndDate { return _secureConnectionEndDate; }
- (NSDate *)requestStartDate { return _requestStartDate; }
- (NSDate *)requestEndDate { return _requestEndDate; }
- (NSDate *)responseStartDate { return _responseStartDate; }
- (NSDate *)responseEndDate { return _responseEndDate; }
- (NSString *)networkProtocolName { return _networkProtocolName; }
- (BOOL)isProxyConnection { return _proxyConnection; }
- (BOOL)isReusedConnection { return _reusedConnection; }
- (void)_finchSetReusedConnection:(BOOL)reused { _reusedConnection = reused; }
- (NSURLSessionTaskMetricsResourceFetchType)resourceFetchType { return _resourceFetchType; }
- (int64_t)countOfRequestHeaderBytesSent { return _requestHeaderBytes; }
- (int64_t)countOfRequestBodyBytesSent { return _requestBodyBytes; }
- (int64_t)countOfRequestBodyBytesBeforeEncoding { return [_request.HTTPBody length]; }
- (int64_t)countOfResponseHeaderBytesReceived { return _responseHeaderBytes; }
- (int64_t)countOfResponseBodyBytesReceived { return _responseBodyBytes; }
- (int64_t)countOfResponseBodyBytesAfterDecoding { return _decodedBodyBytes; }
- (NSInteger)_requestHeaderBytesSent { return (NSInteger)_requestHeaderBytes; }
- (NSInteger)_responseHeaderBytesReceived { return (NSInteger)_responseHeaderBytes; }
- (int64_t)_responseBodyBytesReceived { return _responseBodyBytes; }
- (int64_t)_responseBodyBytesDecoded { return _decodedBodyBytes; }
- (NSString *)_remoteAddressAndPort { return _remoteAddress ? [NSString stringWithFormat:@"%@:%@", _remoteAddress, _remotePort] : nil; }
- (int)_privacyStance { return _remoteAddress ? 1 : 0; } /* (nw_connection_privacy_stance_direct: Finch has no relays) */
- (id)_establishmentReport { return nil; } /* (these connections aren't Network.framework's, which would have one) */
- (SSLProtocol)_negotiatedTLSProtocol
{
    switch ([_negotiatedTLSProtocolVersion intValue]) {
    case tls_protocol_version_TLSv13: return kTLSProtocol13;
    case tls_protocol_version_TLSv12: return kTLSProtocol12;
    default: return _remoteAddress ? kSSLProtocolUnknown + 1 : kSSLProtocolUnknown;
    }
}
- (SSLCipherSuite)_negotiatedTLSCipher { return (SSLCipherSuite)[_negotiatedTLSCipherSuite unsignedIntValue]; }

/* One for each connection: by its two ends, which no other has at the time. */
- (NSUUID *)_connectionIdentifier
{
    static NSCache *identifiers;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ identifiers = [NSCache new]; });
    if (!_remoteAddress || !_localPort)
        return nil;
    NSString *ends = [NSString stringWithFormat:@"%@ %@ %@ %@", _localAddress, _localPort, _remoteAddress, _remotePort];
    @synchronized(identifiers) {
        NSUUID *known = [identifiers objectForKey:ends];
        if (!known || (!_reusedConnection && _connectEndDate && ![objc_getAssociatedObject(known, identifiers) isEqual:_connectEndDate])) {
            known = [NSUUID UUID];
            objc_setAssociatedObject(known, identifiers, _connectEndDate, OBJC_ASSOCIATION_RETAIN);
            [identifiers setObject:known forKey:ends];
        }
        return known;
    }
}
- (NSString *)localAddress { return _localAddress; }
- (NSNumber *)localPort { return _localPort; }
- (NSString *)remoteAddress { return _remoteAddress; }
- (NSNumber *)remotePort { return _remotePort; }
- (NSNumber *)negotiatedTLSProtocolVersion { return _negotiatedTLSProtocolVersion; }
- (NSNumber *)negotiatedTLSCipherSuite { return _negotiatedTLSCipherSuite; }
- (BOOL)isCellular { return NO; }
- (BOOL)isExpensive { return NO; }
- (BOOL)isConstrained { return NO; }
- (BOOL)isMultipath { return NO; }
- (NSURLSessionTaskMetricsDomainResolutionProtocol)domainResolutionProtocol { return _domainResolutionProtocol; }

- (void)_finchSetDate:(NSDate *)date field:(FinchMetricDateField)field
{
    NSDate **slot = NULL;
    switch (field) {
    case FinchMetricFetchStart: slot = &_fetchStartDate; break;
    case FinchMetricDomainLookupStart: slot = &_domainLookupStartDate; break;
    case FinchMetricDomainLookupEnd: slot = &_domainLookupEndDate; break;
    case FinchMetricConnectStart: slot = &_connectStartDate; break;
    case FinchMetricConnectEnd: slot = &_connectEndDate; break;
    case FinchMetricSecureConnectionStart: slot = &_secureConnectionStartDate; break;
    case FinchMetricSecureConnectionEnd: slot = &_secureConnectionEndDate; break;
    case FinchMetricRequestStart: slot = &_requestStartDate; break;
    case FinchMetricRequestEnd: slot = &_requestEndDate; break;
    case FinchMetricResponseStart: slot = &_responseStartDate; break;
    case FinchMetricResponseEnd: slot = &_responseEndDate; break;
    }
    [*slot release];
    *slot = [date copy];
}

- (void)_finchSetResponse:(NSURLResponse *)response
{
    [_response release];
    _response = [response copy];
}

- (void)_finchSetNetworkProtocolName:(NSString *)name
{
    [_networkProtocolName release];
    _networkProtocolName = [name copy];
}

- (void)_finchSetResourceFetchType:(NSURLSessionTaskMetricsResourceFetchType)type { _resourceFetchType = type; }
- (void)_finchSetRequestHeaderBytes:(int64_t)bytes bodyBytes:(int64_t)bodyBytes
{
    _requestHeaderBytes = bytes;
    _requestBodyBytes = bodyBytes;
}
- (void)_finchSetResponseHeaderBytes:(int64_t)headerBytes bodyBytes:(int64_t)bodyBytes decodedBytes:(int64_t)decodedBytes
{
    _responseHeaderBytes = headerBytes;
    _responseBodyBytes = bodyBytes;
    _decodedBodyBytes = decodedBytes;
}

- (void)_finchSetConnection:(const Connection *)c
{
    /* (as macOS's: a request that goes to an HTTP proxy itself isn't said to go through one) */
    _proxyConnection = c->tunnelled;
    if (!c->peer[0]) {
        [self _finchSetAddressesWithSocket:c->fd];
        return;
    }
    [_remoteAddress release];
    _remoteAddress = [[NSString alloc] initWithUTF8String:c->peer];
    [_remotePort release];
    _remotePort = [[NSNumber alloc] initWithUnsignedShort:c->peerPort];
}

/* (one that was never open, as macOS's says nothing of) */
- (void)_finchForgetConnection
{
    NSDate **dates[] = {&_domainLookupStartDate, &_domainLookupEndDate, &_connectStartDate, &_connectEndDate,
                        &_secureConnectionStartDate, &_secureConnectionEndDate};
    for (size_t i = 0; i < sizeof dates / sizeof dates[0]; i++) {
        [*dates[i] release];
        *dates[i] = nil;
    }
    [_localAddress release];
    [_localPort release];
    [_remoteAddress release];
    [_remotePort release];
    _localAddress = _remoteAddress = nil;
    _localPort = _remotePort = nil;
    _proxyConnection = NO;
}

- (void)_finchSetAddressesWithSocket:(int)fd
{
    struct sockaddr_storage address;
    socklen_t length = sizeof(address);
    char text[INET6_ADDRSTRLEN];
    if (getsockname(fd, (struct sockaddr *)&address, &length) == 0 && address.ss_family != AF_UNIX) {
        const void *bytes = address.ss_family == AF_INET ? (const void *)&((struct sockaddr_in *)&address)->sin_addr :
                                                            (const void *)&((struct sockaddr_in6 *)&address)->sin6_addr;
        if (inet_ntop(address.ss_family, bytes, text, sizeof(text))) {
            [_localAddress release];
            _localAddress = [[NSString alloc] initWithUTF8String:text];
        }
        uint16_t port = address.ss_family == AF_INET ? ntohs(((struct sockaddr_in *)&address)->sin_port) :
                                                        ntohs(((struct sockaddr_in6 *)&address)->sin6_port);
        [_localPort release];
        _localPort = [[NSNumber alloc] initWithUnsignedShort:port];
    }
    length = sizeof(address);
    if (getpeername(fd, (struct sockaddr *)&address, &length) == 0 && address.ss_family != AF_UNIX) {
        const void *bytes = address.ss_family == AF_INET ? (const void *)&((struct sockaddr_in *)&address)->sin_addr :
                                                            (const void *)&((struct sockaddr_in6 *)&address)->sin6_addr;
        if (inet_ntop(address.ss_family, bytes, text, sizeof(text))) {
            [_remoteAddress release];
            _remoteAddress = [[NSString alloc] initWithUTF8String:text];
        }
        uint16_t port = address.ss_family == AF_INET ? ntohs(((struct sockaddr_in *)&address)->sin_port) :
                                                        ntohs(((struct sockaddr_in6 *)&address)->sin6_port);
        [_remotePort release];
        _remotePort = [[NSNumber alloc] initWithUnsignedShort:port];
    }
}

- (void)_finchSetTLSVersion:(uint16_t)version cipherSuite:(uint16_t)cipherSuite
{
    [_negotiatedTLSProtocolVersion release];
    [_negotiatedTLSCipherSuite release];
    _negotiatedTLSProtocolVersion = [[NSNumber alloc] initWithUnsignedShort:version];
    _negotiatedTLSCipherSuite = [[NSNumber alloc] initWithUnsignedShort:cipherSuite];
}

@end

@implementation NSURLSessionTaskMetrics {
    NSArray *_transactionMetrics;
    NSDateInterval *_taskInterval;
    NSUInteger _redirectCount;
}

- (instancetype)_finchInitWithStartDate:(NSDate *)startDate endDate:(NSDate *)endDate
                      transactionMetrics:(NSArray *)transactionMetrics redirectCount:(NSUInteger)redirectCount
{
    if ((self = [super init])) {
        _transactionMetrics = [transactionMetrics copy];
        _taskInterval = [[NSDateInterval alloc] initWithStartDate:startDate endDate:endDate];
        _redirectCount = redirectCount;
    }
    return self;
}

- (instancetype)init
{
    @throw [NSException exceptionWithName:NSInvalidArgumentException reason:@"NSURLSessionTaskMetrics cannot be initialized directly" userInfo:nil];
}

- (void)dealloc
{
    [_transactionMetrics release];
    [_taskInterval release];
    [super dealloc];
}

- (NSArray *)transactionMetrics { return _transactionMetrics; }
- (NSDateInterval *)taskInterval { return _taskInterval; }
- (NSUInteger)redirectCount { return _redirectCount; }

@end

@implementation FinchURLTaskMetricsCollector {
    NSDate *_taskStartDate;
    NSMutableArray *_transactionMetrics;
    NSUInteger _redirectCount;
}

- (instancetype)initWithTaskStartDate:(NSDate *)startDate
{
    if ((self = [super init])) {
        _taskStartDate = [startDate copy];
        _transactionMetrics = [NSMutableArray new];
    }
    return self;
}

- (void)dealloc
{
    [_taskStartDate release];
    [_transactionMetrics release];
    [super dealloc];
}

- (NSURLSessionTaskTransactionMetrics *)beginTransactionForRequest:(NSURLRequest *)request
{
    NSURLSessionTaskTransactionMetrics *metrics = [[NSURLSessionTaskTransactionMetrics alloc] _finchInitWithRequest:request];
    @synchronized(self) {
        [_transactionMetrics addObject:metrics];
    }
    return [metrics autorelease];
}

- (void)recordRedirect
{
    @synchronized(self) { _redirectCount++; }
}

- (NSURLSessionTaskMetrics *)metricsForEndDate:(NSDate *)endDate request:(NSURLRequest *)request response:(NSURLResponse *)response
{
    NSArray *transactions;
    NSUInteger redirects;
    @synchronized(self) {
        if (![_transactionMetrics count] && response && request) {
            NSURLSessionTaskTransactionMetrics *metrics = [[NSURLSessionTaskTransactionMetrics alloc] _finchInitWithRequest:request];
            [metrics _finchSetDate:_taskStartDate field:FinchMetricFetchStart];
            [metrics _finchSetResponse:response];
            [metrics _finchSetDate:endDate field:FinchMetricResponseEnd];
            [_transactionMetrics addObject:metrics];
            [metrics autorelease];
        }
        transactions = [_transactionMetrics copy];
        redirects = _redirectCount;
    }
    NSURLSessionTaskMetrics *metrics = [[NSURLSessionTaskMetrics alloc] _finchInitWithStartDate:_taskStartDate endDate:endDate
                                                                           transactionMetrics:transactions redirectCount:redirects];
    [transactions release];
    return [metrics autorelease];
}

@end

static __thread FinchURLTaskMetricsCollector *current_metrics_collector;
static __thread NSURLSessionTaskTransactionMetrics *current_transaction_metrics;

static NSDate *metric_now(void) { return [NSDate date]; }

/* The class of the errors URL loading makes: WebKit sends them between processes by it. */
@interface NSURLError : NSError
@end
@implementation NSURLError
@end

NSError *
url_error(NSInteger code, NSURL *url, NSString *description)
{
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    if (url) {
        info[NSURLErrorFailingURLErrorKey] = url;
        info[NSURLErrorFailingURLStringErrorKey] = [url absoluteString];
    }
    if (description)
        info[NSLocalizedDescriptionKey] = description;
    if (code > 0)
        return [NSError errorWithDomain:@"kCFErrorDomainCFNetwork" code:code userInfo:info];
    return [NSURLError errorWithDomain:NSURLErrorDomain code:code userInfo:info];
}

/* data:[<mediatype>][;base64],<data> */
static NSData *
load_data_url(NSURL *url, NSURLResponse **response)
{
    NSString *s = [url resourceSpecifier];
    NSRange comma = [s rangeOfString:@","];
    if (comma.location == NSNotFound)
        return nil;
    NSString *meta = [s substringToIndex:comma.location], *payload = [s substringFromIndex:NSMaxRange(comma)];
    BOOL base64 = [meta hasSuffix:@";base64"];
    if (base64)
        meta = [meta substringToIndex:[meta length] - 7];
    NSData *d = base64 ? [[[NSData alloc] initWithBase64EncodedString:[payload stringByRemovingPercentEncoding] ?: payload
                                                              options:NSDataBase64DecodingIgnoreUnknownCharacters] autorelease]
                       : [[payload stringByRemovingPercentEncoding] dataUsingEncoding:NSUTF8StringEncoding];
    NSArray *parts = [meta componentsSeparatedByString:@";"];
    NSString *type = [parts[0] length] ? parts[0] : @"text/plain";
    NSString *charset = nil;
    for (NSString *p in parts)
        if ([p hasPrefix:@"charset="])
            charset = [p substringFromIndex:8];
    *response = [[[NSURLResponse alloc] initWithURL:url MIMEType:type expectedContentLength:(NSInteger)[d length]
                                   textEncodingName:charset] autorelease];
    return d;
}

static NSString *
mime_for_extension(NSString *ext)
{
    static NSDictionary *types;
    if (!types)
        types = [@{@"html" : @"text/html", @"htm" : @"text/html", @"txt" : @"text/plain", @"json" : @"application/json",
                   @"png" : @"image/png", @"jpg" : @"image/jpeg", @"jpeg" : @"image/jpeg", @"gif" : @"image/gif",
                   @"pdf" : @"application/pdf", @"xml" : @"text/xml", @"css" : @"text/css", @"js" : @"text/javascript",
                   @"rtf" : @"text/rtf", @"svg" : @"image/svg+xml", @"heic" : @"image/heic"} retain];
    return types[[ext lowercaseString]] ?: @"application/octet-stream";
}

static NSInteger conn_server_trust(Connection *c, NSURL *url);

/* (an address isn't a server's name: RFC 6066, 3) */
static void
set_server_name(SSL *ssl, NSString *host)
{
    struct in6_addr address;
    const char *name = [host UTF8String];
    if (name && inet_pton(AF_INET, name, &address) != 1 && inet_pton(AF_INET6, name, &address) != 1)
        SSL_set_tlsext_host_name(ssl, name);
}
static NSInteger judge_trust(SecTrustRef trust, NSURL *url);

static void
socket_timeout(int fd, NSTimeInterval timeout)
{
    struct timeval tv = {(time_t)timeout, 0};
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof tv);
}

ssize_t
conn_read(Connection *c, void *buf, size_t n)
{
    return c->ssl ? SSL_read(c->ssl, buf, (int)n) : read(c->fd, buf, n);
}

BOOL
conn_write(Connection *c, const void *buf, size_t n)
{
    const char *p = buf;
    while (n) {
        ssize_t w = c->ssl ? SSL_write(c->ssl, p, (int)n) : write(c->fd, p, n);
        if (w <= 0)
            return NO;
        c->bytesWritten += (uint64_t)w;
        p += w;
        n -= (size_t)w;
    }
    return YES;
}

void
conn_close(Connection *c)
{
    if (c->ssl) {
        SSL_shutdown(c->ssl);
        SSL_free(c->ssl);
    }
    if (c->ctx)
        SSL_CTX_free(c->ctx);
    if (c->fd >= 0)
        close(c->fd);
    c->ssl = NULL; /* (nothing of it is left to close again) */
    c->ctx = NULL;
    c->fd = -1;
}

/* OpenSSL is built without sockets (no-sock), so TLS runs over a BIO of our own on the
 * connected descriptor. */
static int
fd_bio_write(BIO *b, const char *buf, int n)
{
    ssize_t w = write((int)(intptr_t)BIO_get_data(b), buf, (size_t)n);
    BIO_clear_retry_flags(b);
    if (w < 0 && (errno == EAGAIN || errno == EINTR))
        BIO_set_retry_write(b);
    return (int)w;
}

static int
fd_bio_read(BIO *b, char *buf, int n)
{
    ssize_t r = read((int)(intptr_t)BIO_get_data(b), buf, (size_t)n);
    BIO_clear_retry_flags(b);
    if (r < 0 && (errno == EAGAIN || errno == EINTR))
        BIO_set_retry_read(b);
    return (int)r;
}

static long
fd_bio_ctrl(BIO *b, int cmd, long num, void *ptr)
{
    return cmd == BIO_CTRL_FLUSH ? 1 : 0;
}

static BIO_METHOD *
fd_bio_method(void)
{
    static BIO_METHOD *m;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      m = BIO_meth_new(BIO_get_new_index() | BIO_TYPE_SOURCE_SINK, "finch fd");
      BIO_meth_set_write(m, fd_bio_write);
      BIO_meth_set_read(m, fd_bio_read);
      BIO_meth_set_ctrl(m, fd_bio_ctrl);
    });
    return m;
}

static void
record_tls(const Connection *c)
{
    const SSL_CIPHER *cipher = SSL_get_current_cipher(c->ssl);
    [current_transaction_metrics _finchSetTLSVersion:(uint16_t)SSL_version(c->ssl)
                                           cipherSuite:cipher ? SSL_CIPHER_get_protocol_id(cipher) : 0];
}

static BOOL load_cancelled(void);

/* A socket connected to one of the addresses, or -1 (*late: because the time was over). As RFC 8305 has it, and macOS
   does: the two families in turn, the next address a quarter of a second after the last or once that has failed, the
   earlier ones still being tried, and the first to connect is taken. */
static int
connect_any(const struct addrinfo *addresses, NSTimeInterval timeout, BOOL *late)
{
    enum { MOST = 16 };
    const struct addrinfo *order[MOST], *same = addresses, *other = addresses;
    int count = 0, next = 0, waiting = 0, found = -1;
    int family = addresses->ai_family;
    while (count < MOST && (same || other)) {
        while (same && same->ai_family != family)
            same = same->ai_next;
        if (same)
            order[count++] = same, same = same->ai_next;
        while (other && other->ai_family == family)
            other = other->ai_next;
        if (other && count < MOST)
            order[count++] = other, other = other->ai_next;
    }
    struct pollfd tried[MOST];
    CFAbsoluteTime (^clock)(void) = ^{ return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9; };
    CFAbsoluteTime end = clock() + (timeout > 0 ? timeout : 60), turn = 0;
    *late = NO;
    while (found < 0 && (next < count || waiting)) {
        CFAbsoluteTime t = clock();
        if (t >= end || load_cancelled()) {
            *late = t >= end;
            break;
        }
        if (next < count && (!waiting || t >= turn)) {
            const struct addrinfo *a = order[next++];
            int fd = socket(a->ai_family, a->ai_socktype, a->ai_protocol);
            if (fd < 0)
                continue;
            fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK);
            if (connect(fd, a->ai_addr, a->ai_addrlen) == 0)
                found = fd;
            else if (errno == EINPROGRESS)
                tried[waiting++] = (struct pollfd){fd, POLLOUT, 0};
            else
                close(fd);
            turn = t + 0.25;
            continue;
        }
        /* (a quarter of a second at most, to see a cancel) */
        CFAbsoluteTime until = MIN(end, next < count ? turn : t + 0.25);
        int ready = socket_wait(tried, (unsigned)waiting, (int)ceil((until - t) * 1000));
        if (ready < 0 && errno != EINTR)
            break;
        if (ready <= 0)
            continue;
        for (int i = 0; i < waiting && found < 0;) {
            if (!tried[i].revents) {
                i++;
                continue;
            }
            int fd = tried[i].fd, error = 0;
            socklen_t length = sizeof error;
            tried[i] = tried[--waiting];
            if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) == 0 && !error)
                found = fd;
            else
                close(fd);
        }
    }
    while (waiting)
        close(tried[--waiting].fd);
    if (found >= 0)
        fcntl(found, F_SETFL, fcntl(found, F_GETFL) & ~O_NONBLOCK);
    return found;
}

/* A socket to a host, or -1 and the NSURLError code. */
static int
dial(NSString *host, int port, NSTimeInterval timeout, NSInteger *error)
{
    struct addrinfo hints = {0}, *res = NULL;
    hints.ai_socktype = SOCK_STREAM;
    char portStr[8];
    snprintf(portStr, sizeof portStr, "%d", port);
    NSURLSessionTaskTransactionMetrics *metrics = current_transaction_metrics;
    [metrics _finchSetDate:metric_now() field:FinchMetricDomainLookupStart];
    *error = NSURLErrorCannotFindHost;
    if (getaddrinfo([host UTF8String], portStr, &hints, &res) != 0 || !res)
        return -1;
    [metrics _finchSetDate:metric_now() field:FinchMetricDomainLookupEnd];
    [metrics _finchSetDate:metric_now() field:FinchMetricConnectStart];
    BOOL late = NO;
    int fd = connect_any(res, timeout, &late);
    freeaddrinfo(res);
    if (fd >= 0) {
        socket_timeout(fd, timeout);
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &(int){1}, sizeof(int));
    }
    *error = fd >= 0 ? 0 : late ? NSURLErrorTimedOut : NSURLErrorCannotConnectToHost;
    return fd;
}

/* What a proxy asks for a password before it opens a tunnel (proxy_tunnel's `answer`). */
static NSString *proxy_password(NSHTTPURLResponse *response, NSString *type, NSString *method, NSString *uri, NSInteger *error);

/* A connection to the URL's server, by the first of the routes that works. raw: not HTTP's, and without TLS.
   http2: offer the server HTTP/2 (conn_http2 says whether it took it). */
static NSInteger
conn_open_offering(Connection *c, NSURL *url, NSArray<FinchRoute *> *routes, NSString *proxyAuthorization, NSTimeInterval timeout, BOOL raw, BOOL http2)
{
    *c = (Connection){.fd = -1};
    BOOL tls = !raw && [[[url scheme] lowercaseString] isEqualToString:@"https"];
    NSString *host = [url host];
    if (![host length])
        return NSURLErrorBadURL;
    int port = [url port] ? [[url port] intValue] : tls ? 443 : 80;
    NSInteger error = NSURLErrorCannotConnectToHost;
    for (FinchRoute *route in routes) {
        c->fallback = route != routes[0];
        c->forward = c->tunnelled = NO;
        if (route.kind == FinchRouteDirect) {
            c->fd = dial(host, port, timeout, &error);
        } else {
            [current_transaction_metrics _finchSetDate:metric_now() field:FinchMetricDomainLookupStart];
            [current_transaction_metrics _finchSetDate:metric_now() field:FinchMetricDomainLookupEnd];
            [current_transaction_metrics _finchSetDate:metric_now() field:FinchMetricConnectStart];
            NSString *uri = [NSString stringWithFormat:@"%@:%d", host, port];
            FinchTunnel tunnel = proxy_tunnel(route, host, port, timeout, proxyAuthorization, ^(FinchRoute *r) {
                NSInteger unused;
                return dial(r.host, r.port, timeout, &unused);
            }, ^(NSHTTPURLResponse *response, NSInteger *ended) {
                return proxy_password(response, NSURLProtectionSpaceHTTPSProxy, @"CONNECT", uri, ended);
            });
            c->fd = tunnel.fd;
            c->forward = route.kind == FinchRouteForward;
            c->tunnelled = !c->forward;
            c->peerPort = tunnel.peerPort;
            strlcpy(c->peer, tunnel.peer, sizeof c->peer);
            error = tunnel.error;
        }
        if (c->fd >= 0)
            break;
        [current_transaction_metrics _finchForgetConnection];
        if (error == NSURLErrorCancelled || load_cancelled())
            break;
    }
    if (c->fd < 0)
        return error;
    [current_transaction_metrics _finchSetDate:metric_now() field:FinchMetricConnectEnd];
    [current_transaction_metrics _finchSetConnection:c];
    if (!tls)
        return 0;
    c->ctx = SSL_CTX_new(TLS_client_method());
    SSL_CTX_set_min_proto_version(c->ctx, TLS1_2_VERSION);
    /* Security evaluates the peer chain after the handshake so a delegate can accept it. */
    SSL_CTX_set_verify(c->ctx, SSL_VERIFY_NONE, NULL);
    c->ssl = SSL_new(c->ctx);
    set_server_name(c->ssl, host);
    if (http2) {
        static const unsigned char protocols[] = "\x02h2\x08http/1.1";
        SSL_set_alpn_protos(c->ssl, protocols, sizeof protocols - 1);
    }
    BIO *bio = BIO_new(fd_bio_method());
    BIO_set_data(bio, (void *)(intptr_t)c->fd);
    BIO_set_init(bio, 1);
    SSL_set_bio(c->ssl, bio, bio);
    if (current_transaction_metrics)
        [current_transaction_metrics _finchSetDate:metric_now() field:FinchMetricSecureConnectionStart];
    if (SSL_connect(c->ssl) != 1)
        return NSURLErrorSecureConnectionFailed;
    if (current_transaction_metrics) {
        [current_transaction_metrics _finchSetDate:metric_now() field:FinchMetricSecureConnectionEnd];
        record_tls(c);
    }
    return 0;
}

static BOOL
conn_http2(const Connection *c)
{
    const unsigned char *protocol = NULL;
    unsigned int length = 0;
    if (c->ssl)
        SSL_get0_alpn_selected(c->ssl, &protocol, &length);
    return length == 2 && !memcmp(protocol, "h2", 2);
}

/* The cookie storage of the session loading on this thread (set around each load; nil when
   the session doesn't set cookies). Without a session, the shared storage, as on macOS. */
static __thread NSHTTPCookieStorage *current_cookies;
static __thread BOOL current_cookies_set;

static NSHTTPCookieStorage *
cookie_store(void)
{
    return current_cookies_set ? current_cookies : [NSHTTPCookieStorage sharedHTTPCookieStorage];
}

/* A task's load while it's on the network, set on the loading thread around it: the socket or
   stream it's using, kept so that a cancel can end it, and the session's connections. */
typedef struct {
    os_unfair_lock lock;
    int sock; /* (-1: none) */
    HTTP2Stream *stream;
    BOOL cancelled;
    HTTP2Pool *pool;
    HTTP1Pool *http1;
    float priority;
    BOOL whole; /* nobody hears of the body before it's all there */
    BOOL connectOnly; /* _preconnect: a connection for others to use, and no request */
    int64_t perSecond; /* bytes of the body, at most (0: no limit) */
    BOOL unanswered; /* the last request's connection ended with nothing of a response read */
} Transfer;
static __thread Transfer *current_transfer;

/* An NTLM sign-in, set on the loading thread around its two requests: they go over one HTTP/1.1
   connection, which is the task's own and isn't used again after them (as macOS does; what it is
   signed in as is the connection's, not the request's). */
typedef struct {
    Connection connection;
    BOOL held; /* the connection waits for the second request */
} Handshake;
static __thread Handshake *current_handshake;

/* What the load uses now (-1, NULL: nothing). */
static void
transfer_use(Transfer *t, int sock, HTTP2Stream *stream)
{
    if (!t)
        return;
    os_unfair_lock_lock(&t->lock);
    t->sock = sock;
    t->stream = stream;
    if (t->cancelled && sock >= 0)
        shutdown(sock, SHUT_RDWR);
    if (t->cancelled && stream)
        http2_cancel(stream);
    os_unfair_lock_unlock(&t->lock);
}

static void
transfer_cancel(Transfer *t)
{
    os_unfair_lock_lock(&t->lock);
    t->cancelled = YES;
    if (t->sock >= 0)
        shutdown(t->sock, SHUT_RDWR);
    if (t->stream)
        http2_cancel(t->stream);
    os_unfair_lock_unlock(&t->lock);
}

static BOOL
transfer_cancelled(Transfer *t)
{
    if (!t)
        return NO;
    os_unfair_lock_lock(&t->lock);
    BOOL cancelled = t->cancelled;
    os_unfair_lock_unlock(&t->lock);
    return cancelled;
}

static BOOL
load_cancelled(void)
{
    return transfer_cancelled(current_transfer);
}

/* A download task's file, which a successful response's body streams into (a resumed one's
   206 response appending to what's there), set on the loading thread around its load. */
typedef struct {
    int fd;
    int64_t offset;   /* bytes in the file from before, by the resume data (0 for a new download) */
    int64_t written;  /* bytes in it now */
    int64_t expected; /* the whole size, when the response says */
    NSHTTPURLResponse *response; /* (retained) the response whose body went into the file */
    void (^progress)(void);
    void (^resumed)(void); /* (a 206 continuing the file) */
    NSURLSessionTask *task; /* for a data task that became a download: that download, and its file */
    NSString *path;
} Download;
static __thread Download *current_download;

/* What a task's delegate takes part in, set on the loading thread around the task's load:
   redirects and password challenges, and, for a data task with a delegate, the final
   response and its body as it arrives (delivered set once the response has gone). */
typedef struct {
    NSURLRequest *(^redirect)(NSHTTPURLResponse *response, NSURLRequest *proposed); /* nil: stop at the redirect */
    NSURLRequest *(^upgraded)(NSURLRequest *proposed); /* http made https by HSTS */
    void (^current)(NSURLRequest *request); /* what the task loads now */
    NSDictionary *(^site)(void); /* for which site's sake, by the cookies' SameSite rules; nil: not said */
    NSString *(^partition)(void);
    NSString *(^sessionAuthorization)(void); /* the Authorization among the session's own headers */
    void (^trusted)(SecTrustRef trust, NSString *origin); /* a server's certificates were accepted */
    SecTrustRef (^trust)(NSString *origin); /* the last accepted for it, or NULL */
    NSArray<NSHTTPCookie *> *(^cookies)(NSArray<NSHTTPCookie *> *set); /* those of a response that are kept, perhaps changed */
    NSURLSessionAuthChallengeDisposition (^challenge)(NSURLAuthenticationChallenge *challenge, NSURLCredential **credential);
    BOOL (^response)(NSURLResponse *response); /* NO: cancel the task */
    NSCachedURLResponse *(^keep)(NSCachedURLResponse *proposed); /* what the cache keeps; nil: nothing */
    void (^data)(NSData *data);
    BOOL delivered;
    Download *download; /* set once the data task has become a download: its body's file */
} Hooks;
static __thread Hooks *current_hooks;
static __thread NSURLCredentialStorage *current_credentials;
static __thread BOOL current_credentials_set;
static __thread _NSHSTSStorage *current_hsts;
static __thread BOOL current_hsts_untrusted; /* _allowsHSTSWithUntrustedRootCertificate */
static __thread BOOL current_cookies_refused; /* policy: never. Those the storage has still go out. */
static __thread _NSHTTPAlternativeServicesStorage *current_alternatives;
static __thread BOOL current_no_http3; /* not _allowsHTTP3 */
static __thread NSSet *current_suppressed; /* _suppressedAutoAddedHTTPHeaders */
static __thread NSURLSessionConfiguration *current_configuration; /* (for its proxies) */
static __thread NSURLCache *current_cache; /* a load's, unless it goes into a file */
static __thread NSURLRequestCachePolicy current_cache_policy;
static __thread BOOL current_asks; /* whether what the cache has still counts: a 304 is load()'s */

/* HTTP's caching (NSURLCache.m) */
typedef NS_ENUM(int, FinchCacheUse) { FinchCacheNothing, FinchCacheAnswers, FinchCacheAsk, FinchCacheMissing };
FinchCacheUse _FinchCacheLook(NSURLCache *cache, NSURLRequest *request, NSURLRequestCachePolicy policy, NSCachedURLResponse **found, NSDictionary **validators);
NSHTTPCookie *_FinchCookieOfLine(NSString *line, NSURL *url); /* NSHTTPCookie.m */
void _FinchCacheKeep(NSURLCache *cache, NSURLRequest *request, NSHTTPURLResponse *response, NSData *body, NSCachedURLResponse *(^ask)(NSCachedURLResponse *));
NSCachedURLResponse *_FinchCacheRenewed(NSURLCache *cache, NSURLRequest *request, NSCachedURLResponse *entry, NSHTTPURLResponse *said);

/* A load's dealings with proxies that want a password. */
static __thread struct {
    NSURLCredential *used; /* retained, as the others */
    NSURLProtectionSpace *space;
    NSString *authorization; /* what the next request to an HTTP proxy, or for a tunnel, says */
    BOOL once;               /* (good for that one alone) */
    NSInteger failures;
    BOOL forwarded;          /* the last request went to an HTTP proxy itself: a 407 is that one's */
} current_proxy;

static void
proxy_forget(void)
{
    [current_proxy.used release];
    [current_proxy.space release];
    [current_proxy.authorization release];
    memset(&current_proxy, 0, sizeof current_proxy);
}

/* The Proxy-Authorization a request takes, if any. */
static NSString *
proxy_authorization(NSURLRequest *request)
{
    NSString *value = [[current_proxy.authorization retain] autorelease];
    if (current_proxy.once) {
        [current_proxy.authorization release];
        current_proxy.authorization = nil;
        current_proxy.once = NO;
    }
    return value ?: [request valueForHTTPHeaderField:@"Proxy-Authorization"];
}

/* Where an earlier session learned that the origin has HTTP/3, or 0. */
static int
stored_http3_port(NSURL *url)
{
    return [current_alternatives _finchHTTP3PortForHost:[url host] port:[url port] ? [[url port] integerValue] : 443];
}


/* A response load() answers itself: a redirect it follows, or a password challenge. */
static NSDictionary *http_authentication_parameters(NSHTTPURLResponse *r, NSString *scheme);
static BOOL
answered_by_load(NSHTTPURLResponse *r)
{
    NSInteger s = [r statusCode];
    return (s == 304 && current_asks) || ((s == 301 || s == 302 || s == 303 || s == 307 || s == 308) && [r valueForHTTPHeaderField:@"Location"]) ||
           ((s == 401 || (s == 407 && current_proxy.forwarded && http_authentication_parameters(r, @"NTLM") == nil)) &&
            (http_authentication_parameters(r, @"NTLM") || http_authentication_parameters(r, @"Digest") || http_authentication_parameters(r, @"Basic")));
}

/* A response body as it arrives: by its length, chunked, or to the end of the connection; its
   coding undone, and put into memory or a download's file. */
typedef struct {
    BOOL chunked, done, failed;
    BOOL ended; /* nothing of it, or past it, is left on the connection */
    int64_t length, got; /* (length -1: to the connection's end) */
    int state;           /* chunked: 0 the size line, 1 its data, 2 the line end after it, 3 trailers */
    uint64_t remaining;
    char line[64];
    int lineLength;
    BodyDecoder *decoder;
    BOOL undecodable;
    NSMutableData *held; /* (while set, what has come out waits here for the response to be shown) */
    NSMutableData *memory;
    Download *download;
    Hooks *hooks; /* (the delegate gets the body as it comes, and memory keeps it for the cache) */
} Body;

static void
body_put(Body *b, const char *p, size_t n)
{
    if (!n || b->failed)
        return;
    if (current_transfer && current_transfer->perSecond > 0) /* (reading waits, and so the sender) */
        usleep((useconds_t)MIN(1e6, n * 1e6 / current_transfer->perSecond));
    if (b->held) {
        [b->held appendBytes:p length:n];
        return;
    }
    if (!b->download) {
        [b->memory appendBytes:p length:n];
        if (b->hooks)
            b->hooks->data([NSData dataWithBytes:p length:n]);
        return;
    }
    while (n) {
        ssize_t w = write(b->download->fd, p, n);
        if (w <= 0) {
            b->failed = YES;
            return;
        }
        p += w;
        n -= (size_t)w;
        b->download->written += w;
    }
    if (b->download->progress)
        b->download->progress();
}

static void
body_emit(Body *b, const char *p, size_t n)
{
    if (!b->decoder)
        body_put(b, p, n);
    else if (!b->undecodable && !body_decoder_feed(b->decoder, p, n, ^(const void *out, size_t length) {
                 body_put(b, out, length);
             }))
        b->undecodable = YES;
}

static void
body_feed(Body *b, const char *p, size_t n)
{
    if (!b->chunked) {
        size_t take = b->length < 0 ? n : (size_t)MIN((int64_t)n, b->length - b->got);
        body_emit(b, p, take);
        b->got += (int64_t)take;
        b->done = b->length >= 0 && b->got == b->length;
        b->ended = b->done && take == n;
        return;
    }
    if (b->ended && n)
        b->ended = NO;
    while (n && !b->ended) {
        if (b->state == 1) {
            size_t take = (size_t)MIN((uint64_t)n, b->remaining);
            body_emit(b, p, take);
            p += take;
            n -= take;
            if (!(b->remaining -= take))
                b->state = 2;
            continue;
        }
        char ch = *p++;
        n--;
        if (ch != '\n') {
            if ((b->state == 0 || (b->state == 3 && ch != '\r')) && b->lineLength < (int)sizeof b->line - 1)
                b->line[b->lineLength++] = ch;
            continue;
        }
        if (b->state == 3) {
            /* (trailers are read past, up to the empty line that ends them) */
            if (!b->lineLength) {
                b->ended = !n;
                return;
            }
            b->lineLength = 0;
            continue;
        }
        if (b->state == 2) {
            b->state = 0;
            continue;
        }
        b->line[b->lineLength] = 0;
        b->lineLength = 0;
        b->remaining = strtoull(b->line, NULL, 16);
        if (b->remaining)
            b->state = 1;
        else
            b->done = YES, b->state = 3;
    }
}

/* A response's body goes into the download's file from here on. Returns an NSURLError, or 0. */
static NSInteger
download_begin(Download *download, NSHTTPURLResponse *response, Body *b)
{
    NSInteger code = [response statusCode];
    if (download->fd < 0)
        return NSURLErrorCannotCreateFile;
    /* a 206 continues the file where the resume data left it; anything else starts it again */
    NSString *range = [response valueForHTTPHeaderField:@"Content-Range"];
    long long start = -1;
    if (code == 206 && !(range && sscanf([range UTF8String], "bytes %lld-", &start) == 1 && start == download->offset && !(start && b->decoder)))
        return NSURLErrorBadServerResponse;
    if (code != 206)
        download->offset = 0;
    if (ftruncate(download->fd, download->offset) < 0 || lseek(download->fd, download->offset, SEEK_SET) < 0)
        return NSURLErrorCannotWriteToFile;
    download->written = download->offset;
    int64_t whole = !b->decoder ? b->length : b->done ? (int64_t)[b->held length] : -1;
    download->expected = whole >= 0 ? download->offset + whole : -1;
    if (download->offset > 0 && download->resumed)
        download->resumed();
    [download->response release];
    download->response = [response retain];
    b->download = download;
    return 0;
}

/* Header names macOS shows capitalized in a response over HTTP/2, where they travel in lower case. */
static NSString *
http2_header_name(const char *name)
{
    static NSDictionary *known;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      NSMutableDictionary *d = [NSMutableDictionary dictionary];
      for (NSString *n in @[
               @"Accept", @"Accept-Encoding", @"Accept-Language", @"Accept-Ranges", @"Access-Control-Allow-Origin", @"Age", @"Alt-Svc",
               @"Authentication-Info", @"Authorization", @"Cache-Control", @"Connection", @"Content-Disposition", @"Content-Encoding",
               @"Content-Language", @"Content-Length", @"Content-Location", @"Content-Range", @"Content-Type", @"Cookie", @"Date",
               @"Etag", @"Expect", @"Expires", @"Host", @"If-Modified-Since", @"If-None-Match", @"If-Range", @"Last-Modified", @"Link",
               @"Location", @"Origin", @"Pragma", @"Priority", @"Proxy-Authenticate", @"Proxy-Authorization", @"Range", @"Referer",
               @"Server", @"Set-Cookie", @"Set-Cookie2", @"Strict-Transport-Security", @"User-Agent", @"Vary", @"Via",
               @"Www-Authenticate"
           ])
          d[[n lowercaseString]] = n;
      known = [d copy];
    });
    NSString *n = [[[NSString alloc] initWithBytes:name length:strlen(name) encoding:NSISOLatin1StringEncoding] autorelease];
    return known[n] ?: n;
}

/* The urgency in HTTP/2's priority header for a task's priority, as macOS maps them. */
static int
http2_urgency(float priority)
{
    if (priority < 0.4f)
        return priority < 0.1f ? 7 : priority < 0.2f ? 6 : priority < 0.3f ? 5 : 4;
    return priority <= 0.55f ? 3 : priority <= 0.7f ? 2 : priority < 0.85f ? 1 : 0;
}

/* A request ready to send: its target, headers (name, value) and body. */
typedef struct {
    NSString *target, *authority;
    NSMutableArray<NSArray<NSString *> *> *fields;
    NSData *body;
} Outgoing;

static NSString *
outgoing_authority(NSURL *url)
{
    return [url port] ? [NSString stringWithFormat:@"%@:%@", [url host], [url port]] : [url host];
}

static Outgoing
outgoing_request(NSURLRequest *request, NSURL *url)
{
    Outgoing o = {.fields = [NSMutableArray array], .body = [request HTTPBody]};
    NSString *path = [(NSString *)CFURLCopyPath((CFURLRef)url) autorelease];
    if (![path length])
        path = @"/";
    NSString *query = [url query];
    o.target = query ? [NSString stringWithFormat:@"%@?%@", path, query] : path;
    o.authority = outgoing_authority(url);
    NSDictionary *fields = [request allHTTPHeaderFields] ?: @{};
    BOOL hasUA = NO, hasAccept = NO, hasType = NO, hasEncoding = NO, hasLanguage = NO;
    for (NSString *k in fields) {
        /* (a proxy's password is for the proxy: http1_exchange gives it to one. macOS tells the server as well) */
        if ([k caseInsensitiveCompare:@"Proxy-Authorization"] == NSOrderedSame)
            continue;
        [o.fields addObject:@[ k, fields[k] ]];
        hasUA |= [k caseInsensitiveCompare:@"User-Agent"] == NSOrderedSame;
        hasAccept |= [k caseInsensitiveCompare:@"Accept"] == NSOrderedSame;
        hasType |= [k caseInsensitiveCompare:@"Content-Type"] == NSOrderedSame;
        hasEncoding |= [k caseInsensitiveCompare:@"Accept-Encoding"] == NSOrderedSame;
        hasLanguage |= [k caseInsensitiveCompare:@"Accept-Language"] == NSOrderedSame;
    }
    for (NSString *k in current_suppressed) {
        hasUA |= [k caseInsensitiveCompare:@"User-Agent"] == NSOrderedSame;
        hasAccept |= [k caseInsensitiveCompare:@"Accept"] == NSOrderedSame;
        hasType |= [k caseInsensitiveCompare:@"Content-Type"] == NSOrderedSame;
        hasEncoding |= [k caseInsensitiveCompare:@"Accept-Encoding"] == NSOrderedSame;
        hasLanguage |= [k caseInsensitiveCompare:@"Accept-Language"] == NSOrderedSame;
    }
    if (!hasUA)
        [o.fields addObject:@[ @"User-Agent", [NSString stringWithFormat:@"%@ (Finch)", [[NSProcessInfo processInfo] processName]] ]];
    if (!hasAccept)
        [o.fields addObject:@[ @"Accept", @"*/*" ]];
    if (!hasLanguage)
        [o.fields addObject:@[ @"Accept-Language", accept_language() ]];
    if (!hasEncoding) /* (Brotli only over TLS, as proxies have mangled it) */
        [o.fields addObject:@[ @"Accept-Encoding",
            [[url scheme] caseInsensitiveCompare:@"https"] == NSOrderedSame ? @"gzip, deflate, br" : @"gzip, deflate" ]];
    if (!hasType && [o.body length] && [[request HTTPMethod] isEqualToString:@"POST"])
        [o.fields addObject:@[ @"Content-Type", @"application/x-www-form-urlencoded" ]];
    NSURL *uploadFile = [NSURLProtocol propertyForKey:@"_FinchUploadFile" inRequest:request];
    if (!o.body && uploadFile)
        o.body = [NSData dataWithContentsOfURL:uploadFile] ?: [NSData data];
    if (!o.body && [request HTTPBodyStream]) {
        /* (a body stream is read whole and sent with its length) */
        NSInputStream *in = [request HTTPBodyStream];
        NSMutableData *all = [NSMutableData data];
        uint8_t buf[16384];
        NSInteger n;
        [in open];
        while ((n = [in read:buf maxLength:sizeof buf]) > 0)
            [all appendBytes:buf length:(NSUInteger)n];
        [in close];
        o.body = all;
    }
    if (o.body || ![[request HTTPMethod] isEqualToString:@"GET"])
        [o.fields addObject:@[ @"Content-Length", [NSString stringWithFormat:@"%lu", (unsigned long)[o.body length]] ]];
    return o;
}

/* A response's status line and headers as they came. */
typedef struct {
    NSInteger status;
    NSString *version, *protocol; /* for the response, and for the metrics */
    NSMutableDictionary *fields;
    int64_t bytes; /* the head's, on the wire */
    NSData *rest;  /* what was read past it, of the body */
} Incoming;

static void
incoming_field(Incoming *in, NSString *name, NSString *value, NSMutableArray *setCookies)
{
    if ([name caseInsensitiveCompare:@"Set-Cookie"] == NSOrderedSame)
        [setCookies addObject:value];
    in->fields[name] = in->fields[name] ? [NSString stringWithFormat:@"%@, %@", in->fields[name], value] : value;
}

/* Send a request over HTTP/1.1, and read the response's head. keep: ask for the connection to stay
   open after it. 0, or an NSURLError code. */
static NSInteger
http1_exchange(Connection *c, NSURLRequest *request, NSURL *url, Incoming *in, NSMutableArray *setCookies, BOOL keep)
{
    Outgoing o = outgoing_request(request, url);
    /* (a proxy gets the whole URL) */
    NSMutableString *head = [NSMutableString stringWithFormat:@"%@ %@%@ HTTP/1.1\r\nHost: %@\r\n", [request HTTPMethod],
                                             c->forward ? [@"http://" stringByAppendingString:o.authority] : @"", o.target, o.authority];
    for (NSArray *field in o.fields)
        [head appendFormat:@"%@: %@\r\n", field[0], field[1]];
    current_proxy.forwarded = c->forward;
    if (c->forward) {
        NSString *authorization = proxy_authorization(request);
        if (authorization)
            [head appendFormat:@"Proxy-Authorization: %@\r\n", authorization];
        if (keep)
            [head appendString:@"Proxy-Connection: keep-alive\r\n"];
    }
    [head appendString:keep ? @"Connection: keep-alive\r\n\r\n" : @"Connection: close\r\n\r\n"];
    NSData *headData = [head dataUsingEncoding:NSUTF8StringEncoding];
    if (current_transaction_metrics) {
        [current_transaction_metrics _finchSetDate:metric_now() field:FinchMetricRequestStart];
        [current_transaction_metrics _finchSetRequestHeaderBytes:0 bodyBytes:0];
        [current_transaction_metrics _finchSetNetworkProtocolName:@"http/1.1"];
    }
    BOOL wroteHead = conn_write(c, [headData bytes], [headData length]);
    uint64_t headerBytes = c->bytesWritten;
    BOOL wroteBody = wroteHead && (!o.body || conn_write(c, [o.body bytes], [o.body length]));
    if (current_transaction_metrics)
        [current_transaction_metrics _finchSetRequestHeaderBytes:(int64_t)headerBytes
                                                       bodyBytes:(int64_t)(c->bytesWritten - headerBytes)];
    if (!wroteHead || !wroteBody) {
        if (current_transfer)
            current_transfer->unanswered = YES;
        return NSURLErrorNetworkConnectionLost;
    }
    if (current_transaction_metrics)
        [current_transaction_metrics _finchSetDate:metric_now() field:FinchMetricRequestEnd];
    NSMutableData *all = [NSMutableData data];
    char buf[16384];
    NSUInteger end = 0, from = 0;
    NSArray *lines, *status;
    BOOL recordedResponseStart = NO;
    for (;;) {
        const char *b = [all bytes];
        BOOL found = NO;
        for (; from + 3 < [all length] && !found; from++)
            if (!memcmp(b + from, "\r\n\r\n", 4)) {
                end = from;
                found = YES;
            }
        if (!found) {
            ssize_t n = conn_read(c, buf, sizeof buf);
            if (n <= 0 && [all length])
                return NSURLErrorBadServerResponse;
            if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK))
                return NSURLErrorTimedOut;
            if (n <= 0) {
                if (current_transfer)
                    current_transfer->unanswered = YES;
                return NSURLErrorNetworkConnectionLost;
            }
            if (!recordedResponseStart && current_transaction_metrics)
                [current_transaction_metrics _finchSetDate:metric_now() field:FinchMetricResponseStart];
            recordedResponseStart = YES;
            [all appendBytes:buf length:(NSUInteger)n];
            continue;
        }
        NSString *headerText = [[[NSString alloc] initWithBytes:[all bytes] length:end encoding:NSISOLatin1StringEncoding] autorelease];
        lines = [headerText componentsSeparatedByString:@"\r\n"];
        status = [lines[0] componentsSeparatedByString:@" "];
        if ([status count] < 2)
            return NSURLErrorBadServerResponse;
        in->status = [status[1] integerValue];
        if (in->status < 100 || in->status > 199 || in->status == 101)
            break;
        /* (an interim response: the real one follows it) */
        [all replaceBytesInRange:NSMakeRange(0, end + 4) withBytes:NULL length:0];
        from = 0;
    }
    in->version = status[0];
    NSString *protocol = [status[0] lowercaseString];
    in->protocol = [@"http/" stringByAppendingString:[protocol hasPrefix:@"http/"] ? [protocol substringFromIndex:5] : protocol];
    in->fields = [NSMutableDictionary dictionary];
    for (NSUInteger i = 1; i < [lines count]; i++) {
        NSRange colon = [lines[i] rangeOfString:@":"];
        if (colon.location == NSNotFound)
            continue;
        incoming_field(in, [lines[i] substringToIndex:colon.location],
                       [[lines[i] substringFromIndex:NSMaxRange(colon)]
                           stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]],
                       setCookies);
    }
    in->bytes = (int64_t)(end + 4);
    in->rest = [all subdataWithRange:NSMakeRange(end + 4, [all length] - end - 4)];
    return 0;
}

/* The same over HTTP/2 or 3: *outStream is left with the body to read. retry: the server never
   handled the request. */
static NSInteger
http2_exchange(HTTP2Connection *c, NSURLRequest *request, NSURL *url, Incoming *in, NSMutableArray *setCookies,
               HTTP2Stream **outStream, BOOL *retry)
{
    Outgoing o = outgoing_request(request, url);
    Transfer *transfer = current_transfer;
    NSTimeInterval timeout = [request timeoutInterval] > 0 ? [request timeoutInterval] : 60;
    NSMutableArray<NSArray<NSString *> *> *fields = [NSMutableArray array];
    BOOL hasPriority = NO;
    for (NSArray<NSString *> *field in o.fields) {
        NSString *name = [field[0] lowercaseString];
        if ([name isEqualToString:@"host"]) {
            o.authority = field[1];
        } else if ([name isEqualToString:@"cookie"]) {
            for (NSString *crumb in [field[1] componentsSeparatedByString:@"; "])
                [fields addObject:@[ name, crumb ]];
        } else if (![@[ @"connection", @"keep-alive", @"proxy-connection", @"transfer-encoding", @"upgrade", @"te" ] containsObject:name]) {
            hasPriority |= [name isEqualToString:@"priority"];
            [fields addObject:@[ name, field[1] ]];
        }
    }
    if (!hasPriority)
        [fields addObject:@[ @"priority", [NSString stringWithFormat:transfer && transfer->whole ? @"u=%d" : @"u=%d, i",
                                                               http2_urgency(transfer ? transfer->priority : 0.5f)] ]];
    NSArray *pseudo = @[ @[ @":method", [request HTTPMethod] ], @[ @":scheme", [[url scheme] lowercaseString] ],
                         @[ @":authority", o.authority ], @[ @":path", o.target ] ];
    NSArray<NSArray<NSString *> *> *every = [pseudo arrayByAddingObjectsFromArray:fields];
    HTTP2Field *sent = calloc([every count], sizeof *sent);
    size_t count = 0;
    for (NSArray<NSString *> *field in every)
        sent[count++] = (HTTP2Field){[field[0] UTF8String], [field[1] UTF8String]};
    if (current_transaction_metrics)
        [current_transaction_metrics _finchSetDate:metric_now() field:FinchMetricRequestStart];
    HTTP2Stream *stream = http2_request(c, sent, count, o.body, timeout);
    free(sent);
    *retry = !stream;
    if (!stream)
        return NSURLErrorNetworkConnectionLost;
    transfer_use(transfer, -1, stream);
    in->fields = [NSMutableDictionary dictionary];
    NSInteger error = http2_response(stream, ^(const char *name, const char *value) {
        if (name[0] == ':') {
            in->status = atoi(value);
            return;
        }
        NSString *v = [[[NSString alloc] initWithBytes:value length:strlen(value) encoding:NSISOLatin1StringEncoding] autorelease];
        incoming_field(in, http2_header_name(name), v, setCookies);
    }, retry);
    if (current_transaction_metrics) {
        int64_t headersSent, bodySent;
        http2_counts(stream, &headersSent, &bodySent, &in->bytes);
        [current_transaction_metrics _finchSetRequestHeaderBytes:headersSent bodyBytes:bodySent];
        [current_transaction_metrics _finchSetDate:metric_now() field:FinchMetricRequestEnd];
        if (!error)
            [current_transaction_metrics _finchSetDate:metric_now() field:FinchMetricResponseStart];
    }
    if (error) {
        transfer_use(transfer, -1, NULL);
        http2_finish(stream);
        return error;
    }
    BOOL http3 = http2_connection_http3(c);
    in->version = http3 ? @"HTTP/3" : @"HTTP/2.0";
    in->protocol = http3 ? @"h3" : @"h2";
    in->rest = [NSData data];
    *outStream = stream;
    return 0;
}

/* How long a connection may wait for another request after a response: 0 when it can't be used again. */
static NSTimeInterval
keep_time(const Incoming *in, BOOL handshake)
{
    NSString *connection = @"", *keepAlive = nil;
    for (NSString *name in in->fields) {
        if ([name caseInsensitiveCompare:@"Connection"] == NSOrderedSame)
            connection = [in->fields[name] lowercaseString];
        else if ([name caseInsensitiveCompare:@"Keep-Alive"] == NSOrderedSame)
            keepAlive = [in->fields[name] lowercaseString];
    }
    BOOL old = ![[in->version uppercaseString] isEqualToString:@"HTTP/1.1"];
    if ([connection containsString:@"close"] || (old && ![connection containsString:@"keep-alive"]))
        return 0;
    /* (macOS answers a password challenge on a new connection) */
    if (!handshake && (in->status == 401 || in->status == 407))
        return 0;
    NSRange r = keepAlive ? [keepAlive rangeOfString:@"timeout="] : NSMakeRange(NSNotFound, 0);
    double seconds = r.location == NSNotFound ? 60 : [[keepAlive substringFromIndex:NSMaxRange(r)] doubleValue];
    return MIN(MAX(seconds, 0), 60);
}

static NSString *
https_origin(NSURL *url)
{
    return [NSString stringWithFormat:@"%@:%d", [[url host] lowercaseString], [url port] ? [[url port] intValue] : 443];
}

/* A connection being opened for others to use, until the end of the scope that opens it. */
typedef struct {
    HTTP1Pool *pool;
    NSString *host;
} Preconnecting;

static void
preconnecting_end(Preconnecting *p)
{
    if (p->pool)
        http1_pool_preconnected(p->pool, p->host);
}

/* Begin an HTTP/3 connection, for the metrics too. NULL: the host has no address. */
static HTTP2Connection *
begin_http3(NSURL *url, int port)
{
    NSURLSessionTaskTransactionMetrics *metrics = current_transaction_metrics;
    struct in6_addr address;
    const char *host = [[url host] UTF8String];
    BOOL literal = inet_pton(AF_INET, host, &address) == 1 || inet_pton(AF_INET6, host, &address) == 1;
    if (!literal)
        [metrics _finchSetDate:metric_now() field:FinchMetricDomainLookupStart];
    HTTP2Connection *c = http3_open([url host], port);
    if (!literal)
        [metrics _finchSetDate:metric_now() field:FinchMetricDomainLookupEnd];
    return c;
}

/* Wait some seconds for the connection to get anywhere, and then have the server's certificate
   judged. NO: it hasn't; else *error is 0, and it's ready, or why the certificate was refused. */
static BOOL
settle_http3(HTTP2Connection *c, NSURL *url, NSDate *began, NSTimeInterval seconds, NSTimeInterval timeout, NSInteger *error)
{
    Transfer *transfer = current_transfer;
    BOOL (^cancelled)(void) = ^{ return transfer_cancelled(transfer); };
    HTTP3Progress progress = http3_wait(c, seconds, cancelled);
    *error = 0;
    SecTrustRef trust = progress == HTTP3_JUDGE ? http3_trust(c) : NULL;
    if (trust) {
        *error = judge_trust(trust, url);
        http3_answer(c, !*error);
        if (*error)
            return YES;
        progress = http3_wait(c, timeout, cancelled);
    }
    if (progress != HTTP3_READY)
        return NO;
    NSURLSessionTaskTransactionMetrics *metrics = current_transaction_metrics;
    NSDate *now = metric_now();
    [metrics _finchSetDate:began field:FinchMetricConnectStart];
    [metrics _finchSetDate:began field:FinchMetricSecureConnectionStart];
    [metrics _finchSetDate:now field:FinchMetricConnectEnd];
    [metrics _finchSetDate:now field:FinchMetricSecureConnectionEnd];
    return YES;
}

/* A request that goes by Oblivious HTTP, on a connection made for it. 0, or an NSURLError code: with c open
   if it had begun. */
static NSInteger
oblivious_exchange(NSURLRequest *request, NSURL *url, FinchRoute *route, Connection *c, Incoming *in, NSMutableArray *setCookies, NSTimeInterval timeout)
{
    *c = (Connection){.fd = -1};
    if (current_transfer && current_transfer->connectOnly)
        return 0;
    [current_transaction_metrics _finchSetDate:metric_now() field:FinchMetricConnectStart];
    FinchTunnel tunnel = oblivious_open(route, [[url scheme] lowercaseString], timeout);
    if (tunnel.fd < 0) {
        [current_transaction_metrics _finchForgetConnection];
        return tunnel.error;
    }
    c->fd = tunnel.fd;
    c->tunnelled = c->fallback = YES;
    c->peerPort = tunnel.peerPort;
    strlcpy(c->peer, tunnel.peer, sizeof c->peer);
    [current_transaction_metrics _finchSetDate:metric_now() field:FinchMetricConnectEnd];
    [current_transaction_metrics _finchSetConnection:c];
    transfer_use(current_transfer, c->fd, NULL);
    NSInteger error = http1_exchange(c, request, url, in, setCookies, NO);
    NSInteger known = oblivious_failure(route, c->fd);
    if (error)
        transfer_use(current_transfer, -1, NULL);
    return error == NSURLErrorNetworkConnectionLost && known ? known : error;
}

/* Send the request over the session's HTTP/2 or 3 connection to its origin, or a new connection of
   whichever protocol the server has, and read the response's head. 0 and one of c (open, HTTP/1.1)
   and *stream to read the body from, or an NSURLError code.

   HTTP/3 is tried when the request assumes it or the origin has said that it's there (Alt-Svc). It
   has 0.3 seconds to get an answer before TCP is tried as well, and whichever is there first is used. */
static NSInteger
http_exchange(NSURLRequest *request, NSURL *url, Connection *c, HTTP2Stream **stream, Incoming *in, NSMutableArray *setCookies,
              NSString **turn)
{
    Transfer *transfer = current_transfer;
    NSTimeInterval timeout = [request timeoutInterval] > 0 ? [request timeoutInterval] : 60;
    Handshake *handshake = current_handshake;
    if (handshake && handshake->held) {
        *c = handshake->connection;
        handshake->held = NO;
        c->bytesWritten = 0;
        [current_transaction_metrics _finchSetReusedConnection:YES];
        [current_transaction_metrics _finchSetConnection:c];
        if (c->ssl)
            record_tls(c);
        transfer_use(transfer, c->fd, NULL);
        NSInteger error = http1_exchange(c, request, url, in, setCookies, YES);
        if (error) {
            transfer_use(transfer, -1, NULL);
            conn_close(c);
        }
        return error;
    }
    HTTP2Pool *pool = !handshake && transfer && [[[url scheme] lowercaseString] isEqualToString:@"https"] ? transfer->pool : NULL;
    NSString *origin = https_origin(url);
    BOOL idempotent = ![@[ @"POST", @"PATCH", @"CONNECT" ] containsObject:[request HTTPMethod]];
    NSArray<FinchRoute *> *routes = proxy_routes(current_configuration, url, NO);
    BOOL proxied = [routes count] > 1 || routes[0].kind != FinchRouteDirect;
    current_proxy.forwarded = NO;
    if (routes[0].kind == FinchRouteOblivious) {
        NSInteger error = oblivious_exchange(request, url, routes[0], c, in, setCookies, timeout);
        if (!error || c->fd >= 0 || [routes count] == 1 || transfer_cancelled(transfer)) {
            if (error)
                conn_close(c);
            return error;
        }
        routes = [routes subarrayWithRange:NSMakeRange(1, [routes count] - 1)]; /* (the relay isn't there, and the app allows another way) */
    }
    for (int attempt = 0;; attempt++) {
        if (transfer_cancelled(transfer))
            return NSURLErrorCancelled;
        HTTP2Connection *shared = pool ? http2_pool_find(pool, origin) : NULL;
        BOOL reused = shared != NULL;
        if (reused && current_transaction_metrics) {
            NSURLSessionTaskTransactionMetrics *metrics = current_transaction_metrics;
            [metrics _finchSetReusedConnection:YES];
            http2_connection_inspect(shared, ^(int sock, uint16_t version, uint16_t cipher) {
              [metrics _finchSetAddressesWithSocket:sock];
              [metrics _finchSetTLSVersion:version cipherSuite:cipher];
            });
        }
        /* (QUIC goes through none of the proxies there are here) */
        int port = pool && !shared && !proxied && !current_no_http3 ? http2_pool_http3_port(pool, origin, ![request assumesHTTP3Capable] ? stored_http3_port(url) : [url port] ? [[url port] intValue] : 443) : 0;
        HTTP2Connection *http3 = port ? begin_http3(url, port) : NULL;
        NSDate *began = metric_now();
        NSInteger refused = 0;
        if (http3 && settle_http3(http3, url, began, MIN(timeout, 0.3), timeout, &refused)) {
            http2_pool_adopt(pool, origin, refused ? NULL : http3);
            if (refused) {
                http3_abandon(http3);
                return refused;
            }
            shared = http3;
        }
        if (!shared) {
            HTTP1Pool *http1 = transfer && !handshake ? transfer->http1 : NULL;
            NSString *host = [NSString stringWithFormat:@"%@://%@:%d", [[url scheme] lowercaseString], [[url host] lowercaseString],
                                                        [url port] ? [[url port] intValue] : pool ? 443 : 80];
            if (routes[0].kind == FinchRouteForward) /* (one connection there is for every host) */
                host = [NSString stringWithFormat:@"proxy %@:%d", [routes[0].host lowercaseString], routes[0].port];
            HTTP1Turn next = http1 ? http1_pool_begin(http1, host, c, transfer->connectOnly, ^{ return transfer_cancelled(transfer); }) : HTTP1_CONNECT;
            __attribute__((cleanup(preconnecting_end), unused)) Preconnecting preconnecting = {
                http1 && transfer->connectOnly && next == HTTP1_CONNECT ? http1 : NULL, host};
            NSInteger error = next == HTTP1_CANCELLED ? NSURLErrorCancelled : 0;
            [current_transaction_metrics _finchSetReusedConnection:next == HTTP1_REUSE];
            if (next == HTTP1_REUSE) {
                socket_timeout(c->fd, timeout);
                c->bytesWritten = 0;
                [current_transaction_metrics _finchSetConnection:c];
                if (c->ssl)
                    record_tls(c);
            }
            if (next == HTTP1_CONNECT)
                error = conn_open_offering(c, url, routes, proxied && routes[0].kind != FinchRouteForward ? proxy_authorization(request) : nil, timeout, NO, pool != NULL);
            if (http3 && next == HTTP1_CONNECT && settle_http3(http3, url, began, error ? timeout : 0, timeout, &refused)) {
                http2_pool_adopt(pool, origin, refused ? NULL : http3);
                conn_close(c);
                *c = (Connection){.fd = -1};
                if (http1)
                    http1_pool_end(http1, host, NULL, 0);
                if (refused) {
                    http3_abandon(http3);
                    return refused;
                }
                shared = http3;
                goto connected;
            }
            if (http3) {
                http3_abandon(http3);
                if (!error)
                    http2_pool_avoid_http3(pool, origin);
            }
            if (!error && next == HTTP1_CONNECT)
                error = conn_server_trust(c, url);
            BOOL http2 = !error && conn_http2(c);
            if (pool)
                shared = http2_pool_connected(pool, origin, http2 ? c : NULL, !error && !http2);
            if (error) {
                if (next == HTTP1_CONNECT && c->ssl)
                    [current_transaction_metrics _finchForgetConnection];
                if (next != HTTP1_CANCELLED)
                    conn_close(c);
                if (http1 && next != HTTP1_CANCELLED)
                    http1_pool_end(http1, host, NULL, 0);
                return error;
            }
            if (!http2 && transfer && transfer->connectOnly) {
                if (http1 && !c->fallback)
                    http1_pool_end(http1, host, c, 60);
                else if (http1)
                    conn_close(c), http1_pool_end(http1, host, NULL, 0);
                else
                    conn_close(c);
                *c = (Connection){.fd = -1};
                return 0;
            }
            if (!http2) {
                transfer_use(transfer, c->fd, NULL);
                error = http1_exchange(c, request, url, in, setCookies, http1 != NULL || handshake);
                if (error) {
                    transfer_use(transfer, -1, NULL);
                    conn_close(c);
                    if (http1)
                        http1_pool_end(http1, host, NULL, 0);
                } else if (http1) {
                    *turn = host;
                }
                return error;
            }
            if (http1)
                http1_pool_end(http1, host, NULL, 0); /* (HTTP/2 connections aren't counted) */
            if (!shared)
                return NSURLErrorNetworkConnectionLost;
        }
    connected:
        [current_transaction_metrics _finchSetNetworkProtocolName:http2_connection_http3(shared) ? @"h3" : @"h2"];
        if (http2_connection_http3(shared) && !reused && current_transaction_metrics) {
            NSURLSessionTaskTransactionMetrics *metrics = current_transaction_metrics;
            http2_connection_inspect(shared, ^(int sock, uint16_t version, uint16_t cipher) {
              [metrics _finchSetAddressesWithSocket:sock];
              [metrics _finchSetTLSVersion:version cipherSuite:cipher];
            });
        }
        if (transfer->connectOnly) {
            http2_connection_release(shared);
            return 0;
        }
        BOOL retry = NO;
        NSInteger error = http2_exchange(shared, request, url, in, setCookies, stream, &retry);
        http2_connection_release(shared);
        /* A request the server refused goes again, as does one on a connection that turns out to
           have been closed while it wasn't in use, if doing it twice is harmless. */
        retry |= error == NSURLErrorNetworkConnectionLost && reused && idempotent;
        if (!error || !retry || attempt == 3)
            return error;
    }
}

/* The type of a body that came without one, by its first bytes, as macOS guesses it. */
static NSString *
sniffed_type(const uint8_t *p, size_t n)
{
    static const struct {
        const char *bytes;
        size_t offset, length;
        NSString *type;
    } signatures[] = {
        {"\x89PNG\r\n\x1a\n", 0, 8, @"image/png"},
        {"GIF87a", 0, 6, @"image/gif"},
        {"GIF89a", 0, 6, @"image/gif"},
        {"\xff\xd8\xff", 0, 3, @"image/jpeg"},
        {"BM", 0, 2, @"image/bmp"},
        {"%PDF-", 0, 5, @"application/pdf"},
        {"%!PS-Adobe-", 0, 11, @"application/postscript"},
        {"PK\3\4", 0, 4, @"application/zip"},
        {"\x1f\x8b\x08", 0, 3, @"application/x-gzip"},
        {"ID3", 0, 3, @"audio/mpeg"},
        {"ftypmp4", 4, 7, @"video/mp4"},
        {"<?xml", 0, 5, @"text/xml"},
        {"\xfe\xff", 0, 2, @"text/plain"},
        {"\xff\xfe", 0, 2, @"text/plain"},
        {"\xef\xbb\xbf", 0, 3, @"text/plain"},
    };
    for (size_t i = 0; i < sizeof signatures / sizeof *signatures; i++)
        if (n >= signatures[i].offset + signatures[i].length && !memcmp(p + signatures[i].offset, signatures[i].bytes, signatures[i].length))
            return signatures[i].type;
    size_t at = 0;
    while (at < n && strchr("\t\n\f\r ", p[at]) && p[at])
        at++;
    static const char *const tags[] = {"<!DOCTYPE HTML", "<HTML", "<HEAD", "<SCRIPT", "<IFRAME", "<H1", "<DIV", "<FONT", "<TABLE", "<A",
                                       "<STYLE", "<TITLE", "<B", "<BODY", "<BR", "<P"};
    for (size_t i = 0; i < sizeof tags / sizeof *tags; i++) {
        size_t length = strlen(tags[i]);
        if (n - at > length && !strncasecmp((const char *)p + at, tags[i], length) && (p[at + length] == ' ' || p[at + length] == '>'))
            return @"text/html";
    }
    if (n - at >= 4 && !memcmp(p + at, "<!--", 4))
        return @"text/html";
    for (size_t i = 0; i < MIN(n, (size_t)512); i++)
        if (p[i] <= 0x08 || p[i] == 0x0b || (p[i] >= 0x0e && p[i] <= 0x1a) || (p[i] >= 0x1c && p[i] <= 0x1f))
            return @"application/octet-stream";
    return @"text/plain";
}

/* The origin's Alt-Svc header, for the session and for later ones. */
static void
remember_alternative(HTTP2Pool *pool, NSURL *url, NSString *header)
{
    double seconds = 0;
    NSInteger port = [url port] ? [[url port] integerValue] : 443;
    int http3 = http2_pool_alternative(pool, https_origin(url), [url host], header, &seconds);
    if (!http3 || seconds <= 0) {
        [current_alternatives removeHTTPAlternativeServiceEntriesWithHost:[url host] port:port];
        return;
    }
    _NSHTTPAlternativeServiceEntry *entry = [[_NSHTTPAlternativeServiceEntry new] autorelease];
    entry.host = entry.alternateHost = [url host];
    entry.port = port;
    entry.alternatePort = http3;
    entry.serviceType = 1;
    entry.expirationDate = [NSDate dateWithTimeIntervalSinceNow:seconds];
    [current_alternatives storeHTTPServiceEntry:entry];
}

/* One request and its response, over HTTP/1.1 (the connection closes after it) or HTTP/2. Each
   Set-Cookie line comes back on its own in setCookies (folded together they'd be ambiguous).
   A body cut short is an error (NSURLErrorNetworkConnectionLost). With a download on this
   thread, a successful response's body goes into its file, and nothing comes back. */
static NSData *
load_http_once(NSURLRequest *request, NSURL *url, NSHTTPURLResponse **outResponse, NSInteger *outError, NSMutableArray *setCookies)
{
    if (current_transaction_metrics)
        [current_transaction_metrics _finchSetResourceFetchType:NSURLSessionTaskMetricsResourceFetchTypeNetworkLoad];
    Connection c = {.fd = -1};
    HTTP2Stream *stream = NULL;
    Transfer *transfer = current_transfer;
    Download *download = current_download;
    Incoming in = {0};
    NSString *turn = nil; /* the origin whose turn this load has, by HTTP/1.1 */
    NSInteger err = http_exchange(request, url, &c, &stream, &in, setCookies, &turn);
    if (err || (transfer && transfer->connectOnly)) {
        *outError = err;
        return nil;
    }
    *outResponse = [[[NSHTTPURLResponse alloc] initWithURL:url statusCode:in.status HTTPVersion:in.version headerFields:in.fields] autorelease];
    if (current_hooks && current_hooks->trust && [[url scheme] caseInsensitiveCompare:@"https"] == NSOrderedSame)
        [*outResponse _finchSetServerTrust:current_hooks->trust(https_origin(url))];
    NSString *alternative = transfer && transfer->pool && [[[url scheme] lowercaseString] isEqualToString:@"https"]
                                ? [*outResponse valueForHTTPHeaderField:@"Alt-Svc"] : nil;
    if (alternative)
        remember_alternative(transfer->pool, url, alternative);
    if (current_transaction_metrics) {
        [current_transaction_metrics _finchSetNetworkProtocolName:in.protocol];
        [current_transaction_metrics _finchSetResponse:*outResponse];
        [current_transaction_metrics _finchSetResponseHeaderBytes:in.bytes bodyBytes:0 decodedBytes:0];
    }
    /* the body */
    NSInteger code = [*outResponse statusCode];
    Body rb = {.length = -1, .memory = [NSMutableData data]};
    rb.chunked = !stream && [[[*outResponse valueForHTTPHeaderField:@"Transfer-Encoding"] lowercaseString] containsString:@"chunked"];
    NSString *length = [*outResponse valueForHTTPHeaderField:@"Content-Length"];
    if (!rb.chunked && length)
        rb.length = [length longLongValue];
    if ([[request HTTPMethod] isEqualToString:@"HEAD"] || code == 204 || code == 304 || code < 200)
        rb.length = 0, rb.chunked = NO;
    NSInteger failure = 0;
    char buf[16384];
    ssize_t n = 0;
    BOOL bodiless = !rb.chunked && rb.length == 0;
    NSString *keptType = nil;
    rb.decoder = body_decoder_create(*outResponse, url, &keptType);
    if (keptType)
        [*outResponse _finchSetMIMEType:keptType];
    int64_t responseBodyWireBytes = (int64_t)[in.rest length];
    if (rb.decoder) {
        /* The response tells the decoded body's length when that is known: when the body is short,
           and all here. */
        enum { SHORT_BODY = 16384 };
        rb.held = [NSMutableData data];
        body_feed(&rb, [in.rest bytes], [in.rest length]);
        while (!bodiless && !rb.done && (!responseBodyWireBytes || (rb.length > 0 && rb.length <= SHORT_BODY)) &&
               (n = stream ? http2_read(stream, buf, sizeof buf) : conn_read(&c, buf, sizeof buf)) > 0) {
            responseBodyWireBytes += n;
            body_feed(&rb, buf, (size_t)n);
        }
        BOOL whole = rb.done && !bodiless && [rb.held length] <= SHORT_BODY;
        [*outResponse _finchSetExpectedContentLength:whole ? (long long)[rb.held length] : -1];
        if (rb.undecodable)
            failure = NSURLErrorCannotDecodeRawData;
    }
    if (rb.decoder && ![*outResponse valueForHTTPHeaderField:@"Content-Type"]) {
        [*outResponse _finchSetMIMEType:sniffed_type([rb.held bytes], [rb.held length])];
    } else if (!keptType && ![*outResponse valueForHTTPHeaderField:@"Content-Type"]) {
        if (![in.rest length] && !bodiless && (n = stream ? http2_read(stream, buf, sizeof buf) : conn_read(&c, buf, sizeof buf)) > 0)
            in.rest = [NSData dataWithBytes:buf length:(NSUInteger)n];
        /* (a chunked body's first size line isn't part of it) */
        const uint8_t *first = [in.rest bytes], *line = rb.chunked && [in.rest length] ? memchr(first, '\n', [in.rest length]) : NULL;
        size_t skipped = line ? (size_t)(line + 1 - first) : 0;
        [*outResponse _finchSetMIMEType:sniffed_type(first + skipped, bodiless ? 0 : [in.rest length] - skipped)];
    }
    if (!failure && download && (code >= 200 && code < 300 ? YES : !download->offset && !answered_by_load(*outResponse)))
        failure = download_begin(download, *outResponse, &rb);
    Hooks *hooks = current_hooks;
    if (!failure && !rb.download && hooks && hooks->response && !answered_by_load(*outResponse)) {
        hooks->delivered = YES;
        if (!hooks->response(*outResponse))
            failure = NSURLErrorCancelled;
        else if (hooks->download)
            failure = download_begin(hooks->download, *outResponse, &rb);
        else
            rb.hooks = hooks;
    }
    if (!failure) {
        if (rb.decoder) {
            NSData *held = rb.held;
            rb.held = nil;
            body_put(&rb, [held bytes], [held length]);
        } else {
            responseBodyWireBytes = (int64_t)[in.rest length];
            body_feed(&rb, [in.rest bytes], [in.rest length]);
        }
        while (n >= 0 && !rb.done && !rb.failed && (n = stream ? http2_read(stream, buf, sizeof buf) : conn_read(&c, buf, sizeof buf)) > 0) {
            responseBodyWireBytes += n;
            body_feed(&rb, buf, (size_t)n);
        }
        if (stream && n < 0)
            failure = http2_error(stream) ?: NSURLErrorNetworkConnectionLost;
        if (!failure && rb.undecodable)
            failure = NSURLErrorCannotDecodeRawData;
    }
    body_decoder_free(rb.decoder);
    if (current_transaction_metrics) {
        int64_t decodedBytes = rb.download ? MAX((int64_t)0, rb.download->written - rb.download->offset) : (int64_t)[rb.memory length];
        [current_transaction_metrics _finchSetResponseHeaderBytes:in.bytes bodyBytes:responseBodyWireBytes decodedBytes:decodedBytes];
        /* (a body may end with its stream or connection, rather than by its length) */
        if (rb.done || (!failure && !rb.failed && !rb.chunked && rb.length <= 0))
            [current_transaction_metrics _finchSetDate:metric_now() field:FinchMetricResponseEnd];
    }
    transfer_use(transfer, -1, NULL);
    if (stream) {
        http2_finish(stream);
    } else {
        BOOL clean = !failure && !rb.failed && rb.ended && !transfer_cancelled(transfer) && !(c.ssl && SSL_pending(c.ssl));
        NSTimeInterval idle = turn && clean && !c.fallback ? keep_time(&in, NO) : 0;
        if (current_handshake && clean && code == 401 && keep_time(&in, YES) > 0) {
            current_handshake->connection = c;
            current_handshake->held = YES;
        } else if (!idle)
            conn_close(&c);
        if (turn)
            http1_pool_end(transfer->http1, turn, &c, idle);
    }
    if (!failure && rb.failed)
        failure = NSURLErrorCannotWriteToFile;
    if (!failure && !rb.done && (rb.chunked || rb.length >= 0))
        failure = transfer_cancelled(transfer) ? NSURLErrorCancelled : NSURLErrorNetworkConnectionLost;
    if (failure) {
        *outError = failure;
        return nil;
    }
    return rb.download ? [NSData data] : rb.memory;
}

/* The base64 part of an NTLM WWW-Authenticate challenge; nil without one. */
static NSString *
ntlm_challenge(NSHTTPURLResponse *r)
{
    for (NSString *part in [[r valueForHTTPHeaderField:@"WWW-Authenticate"] componentsSeparatedByString:@","]) {
        NSString *offer = [part stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([offer length] > 5 && [[offer substringToIndex:5] caseInsensitiveCompare:@"NTLM "] == NSOrderedSame)
            return [[offer substringFromIndex:5] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    }
    return nil;
}

/* Parameters from a Basic or Digest challenge, a server's (401) or a proxy's (407); for NTLM, whether it is offered. */
static NSDictionary *
http_authentication_parameters(NSHTTPURLResponse *r, NSString *scheme)
{
    if ([r statusCode] != 401 && [r statusCode] != 407)
        return nil;
    NSString *header = [r valueForHTTPHeaderField:[r statusCode] == 407 ? @"Proxy-Authenticate" : @"WWW-Authenticate"];
    if (!header)
        return nil;
    NSCharacterSet *space = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSRange search = NSMakeRange(0, [header length]);
    NSRange found = NSMakeRange(NSNotFound, 0);
    while (search.location < [header length]) {
        NSRange candidate = [header rangeOfString:scheme options:NSCaseInsensitiveSearch range:search];
        if (candidate.location == NSNotFound)
            break;
        NSUInteger end = NSMaxRange(candidate);
        BOOL startsScheme = (candidate.location == 0 || [header characterAtIndex:candidate.location - 1] == ',' ||
                             [space characterIsMember:[header characterAtIndex:candidate.location - 1]]) &&
                            (end == [header length] || [header characterAtIndex:end] == ',' ||
                             [space characterIsMember:[header characterAtIndex:end]]);
        if (startsScheme) {
            found = candidate;
            break;
        }
        search.location = end;
    }
    if (found.location == NSNotFound)
        return nil;

    NSMutableDictionary *parameters = [NSMutableDictionary dictionary];
    NSUInteger p = NSMaxRange(found), length = [header length];
    while (p < length) {
        while (p < length && ([space characterIsMember:[header characterAtIndex:p]] || [header characterAtIndex:p] == ','))
            p++;
        if (p == length)
            break;
        NSUInteger start = p;
        while (p < length && [header characterAtIndex:p] != '=' && [header characterAtIndex:p] != ',')
            p++;
        NSString *name = [[header substringWithRange:NSMakeRange(start, p - start)]
            stringByTrimmingCharactersInSet:space];
        if (p == length || [header characterAtIndex:p] != '=') {
            while (p < length && [header characterAtIndex:p] != ',')
                p++;
            continue;
        }
        p++;
        while (p < length && [space characterIsMember:[header characterAtIndex:p]])
            p++;
        NSMutableString *value = [NSMutableString string];
        if (p < length && [header characterAtIndex:p] == '"') {
            p++;
            while (p < length && [header characterAtIndex:p] != '"') {
                unichar c = [header characterAtIndex:p++];
                if (c == '\\' && p < length)
                    c = [header characterAtIndex:p++];
                [value appendFormat:@"%C", c];
            }
            if (p < length)
                p++;
        } else {
            NSUInteger valueStart = p;
            while (p < length && [header characterAtIndex:p] != ',')
                p++;
            [value appendString:[[header substringWithRange:NSMakeRange(valueStart, p - valueStart)]
                stringByTrimmingCharactersInSet:space]];
        }
        if ([name length])
            parameters[[name lowercaseString]] = value;
        while (p < length && [header characterAtIndex:p] != ',')
            p++;
        if (p < length)
            p++;
    }
    parameters[@"scheme"] = scheme;
    return parameters;
}

static NSString *
md5_hex(NSString *text)
{
    NSData *bytes = [text dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[MD5_DIGEST_LENGTH];
    MD5([bytes bytes], [bytes length], digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:MD5_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < MD5_DIGEST_LENGTH; i++)
        [hex appendFormat:@"%02x", digest[i]];
    return hex;
}

static NSString *
digest_quote(NSString *value)
{
    return [NSString stringWithFormat:@"\"%@\"", [[value stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"]
                                                            stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""]];
}

static NSString *
digest_authorization(NSURLCredential *credential, NSString *method, NSString *uri, NSDictionary *challenge)
{
    NSString *realm = challenge[@"realm"], *nonce = challenge[@"nonce"], *qops = challenge[@"qop"];
    NSString *algorithm = challenge[@"algorithm"] ?: @"MD5";
    if (![realm length] || ![nonce length] || ![qops length] || [algorithm caseInsensitiveCompare:@"MD5"] != NSOrderedSame)
        return nil;
    BOOL auth = NO;
    for (NSString *qop in [qops componentsSeparatedByString:@","])
        if ([[qop stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
                caseInsensitiveCompare:@"auth"] == NSOrderedSame)
            auth = YES;
    if (!auth)
        return nil;

    unsigned char random[16];
    arc4random_buf(random, sizeof random);
    NSMutableString *cnonce = [NSMutableString stringWithCapacity:sizeof random * 2];
    for (NSUInteger i = 0; i < sizeof random; i++)
        [cnonce appendFormat:@"%02x", random[i]];
    NSString *nc = @"00000001", *qop = @"auth";
    NSString *ha1 = md5_hex([NSString stringWithFormat:@"%@:%@:%@", [credential user], realm, [credential password]]);
    NSString *ha2 = md5_hex([NSString stringWithFormat:@"%@:%@", method, uri]);
    NSString *response = md5_hex([NSString stringWithFormat:@"%@:%@:%@:%@:%@:%@", ha1, nonce, nc, cnonce, qop, ha2]);
    NSMutableString *header = [NSMutableString stringWithFormat:@"Digest username=%@, realm=%@, nonce=%@, uri=%@, response=%@, "
                                                                "algorithm=MD5, qop=auth, nc=%@, cnonce=%@",
                                digest_quote([credential user]), digest_quote(realm), digest_quote(nonce), digest_quote(uri),
                                digest_quote(response), nc, digest_quote(cnonce)];
    if (challenge[@"opaque"])
        [header appendFormat:@", opaque=%@", digest_quote(challenge[@"opaque"])];
    return header;
}

/* What a request asks of its server: the path and query. */
static NSString *
request_uri(NSURL *url)
{
    NSString *path = [(NSString *)CFURLCopyPath((CFURLRef)url) autorelease];
    if (![path length])
        path = @"/";
    NSString *query = [url query];
    return query ? [NSString stringWithFormat:@"%@?%@", path, query] : path;
}

static NSURLCredentialStorage *
credential_store(void)
{
    return current_credentials_set ? current_credentials : [NSURLCredentialStorage sharedCredentialStorage];
}

/* The challenge's sender, for delegates that answer through it (NSURLConnection's way)
   rather than the completion handler. */
@interface FinchChallengeSender : NSObject <NSURLAuthenticationChallengeSender> {
  @public
    NSURLSessionAuthChallengeDisposition disposition;
    NSURLCredential *credential;
    BOOL answered;
}
@end

@implementation FinchChallengeSender
- (void)dealloc
{
    [credential release];
    [super dealloc];
}
- (void)answer:(NSURLSessionAuthChallengeDisposition)d credential:(NSURLCredential *)c
{
    disposition = d;
    [credential autorelease];
    credential = [c retain];
    answered = YES;
}
- (void)useCredential:(NSURLCredential *)c forAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge
{
    [self answer:NSURLSessionAuthChallengeUseCredential credential:c];
}
- (void)continueWithoutCredentialForAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge
{
    [self answer:NSURLSessionAuthChallengeUseCredential credential:nil];
}
- (void)cancelAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge
{
    [self answer:NSURLSessionAuthChallengeCancelAuthenticationChallenge credential:nil];
}
- (void)performDefaultHandlingForAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge
{
    [self answer:NSURLSessionAuthChallengePerformDefaultHandling credential:nil];
}
- (void)rejectProtectionSpaceAndContinueWithChallenge:(NSURLAuthenticationChallenge *)challenge
{
    [self answer:NSURLSessionAuthChallengeRejectProtectionSpace credential:nil];
}
@end

/* A proxy wants a password: the delegate is asked, or the protection space's default credential is taken.
   The header's value, nil when there is none to give; *error when the load is over. */
static NSString *
proxy_password(NSHTTPURLResponse *response, NSString *type, NSString *method, NSString *uri, NSInteger *error)
{
    NSDictionary *asked = http_authentication_parameters(response, @"Digest") ?: http_authentication_parameters(response, @"Basic");
    if (!asked || current_proxy.failures >= 8)
        return nil;
    BOOL digest = [asked[@"scheme"] isEqualToString:@"Digest"];
    NSURL *proxy = [response URL];
    NSURLProtectionSpace *space = [[[NSURLProtectionSpace alloc]
          initWithProxyHost:[proxy host] ?: @""
                       port:[[proxy port] integerValue]
                       type:type
                      realm:[asked[@"realm"] length] ? asked[@"realm"] : nil
       authenticationMethod:digest ? NSURLAuthenticationMethodHTTPDigest : NSURLAuthenticationMethodHTTPBasic] autorelease];
    NSURLCredential *proposed = current_proxy.used ?: [credential_store() defaultCredentialForProtectionSpace:space], *credential = nil;
    NSURLSessionAuthChallengeDisposition disposition = NSURLSessionAuthChallengePerformDefaultHandling;
    if (current_hooks && current_hooks->challenge) {
        FinchChallengeSender *sender = [[FinchChallengeSender new] autorelease];
        NSURLAuthenticationChallenge *challenge = [[[NSURLAuthenticationChallenge alloc]
            initWithProtectionSpace:space proposedCredential:proposed previousFailureCount:current_proxy.failures
                    failureResponse:response error:nil sender:sender] autorelease];
        disposition = current_hooks->challenge(challenge, &credential);
    }
    if (disposition == NSURLSessionAuthChallengeCancelAuthenticationChallenge) {
        *error = NSURLErrorCancelled;
        return nil;
    }
    if (disposition != NSURLSessionAuthChallengeUseCredential)
        credential = current_proxy.failures || disposition == NSURLSessionAuthChallengeRejectProtectionSpace ? nil : proposed;
    if (![credential user] || ![credential password])
        return nil;
    NSString *value = nil;
    if (digest) {
        value = digest_authorization(credential, method, uri, asked);
    } else {
        NSString *pair = [NSString stringWithFormat:@"%@:%@", [credential user], [credential password]];
        value = [@"Basic " stringByAppendingString:[[pair dataUsingEncoding:NSUTF8StringEncoding] base64EncodedStringWithOptions:0]];
    }
    if (!value)
        return nil;
    current_proxy.failures++;
    [current_proxy.used autorelease];
    current_proxy.used = [credential retain];
    [current_proxy.space autorelease];
    current_proxy.space = [space retain];
    return value;
}

/* The password was taken: it's kept, if its persistence allows. */
static void
proxy_accepted(void)
{
    if (current_proxy.used && [current_proxy.used persistence] != NSURLCredentialPersistenceNone) {
        NSURLCredentialStorage *store = credential_store();
        if (![store defaultCredentialForProtectionSpace:current_proxy.space])
            [store setDefaultCredential:current_proxy.used forProtectionSpace:current_proxy.space];
        else
            [store setCredential:current_proxy.used forProtectionSpace:current_proxy.space];
    }
    current_proxy.failures = 0;
}

@interface NSURLProtectionSpace (FinchServerTrust)
- (void)_finchSetServerTrust:(SecTrustRef)trust;
@end

@interface NSURLCredential (FinchServerTrust)
- (SecTrustRef)_finchTrust;
@end

static SecCertificateRef
certificate_from_x509(X509 *certificate)
{
    unsigned char *bytes = NULL;
    int length = i2d_X509(certificate, &bytes);
    if (length <= 0)
        return NULL;
    CFDataRef data = CFDataCreate(NULL, bytes, length);
    OPENSSL_free(bytes);
    if (!data)
        return NULL;
    SecCertificateRef result = SecCertificateCreateWithData(NULL, data);
    CFRelease(data);
    return result;
}

/* Turn the server's presented chain into the trust object NSURLSession gives its delegate. */
static SecTrustRef
server_trust(Connection *c, NSURL *url)
{
    X509 *leaf = SSL_get1_peer_certificate(c->ssl);
    if (!leaf)
        return NULL;
    CFMutableArrayRef certificates = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    if (!certificates) {
        X509_free(leaf);
        return NULL;
    }
    SecCertificateRef first = certificate_from_x509(leaf);
    if (first) {
        CFArrayAppendValue(certificates, first);
        CFRelease(first);
    }
    STACK_OF(X509) *chain = SSL_get_peer_cert_chain(c->ssl);
    for (int i = 0; chain && i < sk_X509_num(chain); i++) {
        X509 *certificate = sk_X509_value(chain, i);
        if (X509_cmp(certificate, leaf) == 0)
            continue;
        SecCertificateRef item = certificate_from_x509(certificate);
        if (!item) {
            CFRelease(certificates);
            certificates = NULL;
            break;
        }
        CFArrayAppendValue(certificates, item);
        CFRelease(item);
    }
    X509_free(leaf);
    if (!certificates || !CFArrayGetCount(certificates)) {
        if (certificates)
            CFRelease(certificates);
        return NULL;
    }
    SecPolicyRef policy = SecPolicyCreateSSL(true, (CFStringRef)[url host]);
    SecTrustRef trust = NULL;
    if (policy)
        SecTrustCreateWithCertificates(certificates, policy, &trust);
    if (policy)
        CFRelease(policy);
    CFRelease(certificates);
    return trust;
}

static NSInteger
conn_server_trust(Connection *c, NSURL *url)
{
    if (!c->ssl)
        return 0;
    SecTrustRef trust = server_trust(c, url);
    return trust ? judge_trust(trust, url) : NSURLErrorSecureConnectionFailed;
}

/* Whether two trusts are for the same certificates, in the same order. (The one a credential holds may be a copy: a
   web view's app answers for its network process. macOS takes a trust for any other certificate as well; Finch doesn't.) */
static BOOL
same_certificates(SecTrustRef a, SecTrustRef b)
{
    CFArrayRef x = SecTrustCopyCertificateChain(a), y = SecTrustCopyCertificateChain(b);
    BOOL same = x && y && CFArrayGetCount(x) > 0 && CFEqual(x, y);
    if (x)
        CFRelease(x);
    if (y)
        CFRelease(y);
    return same;
}

/* By the delegate, or by itself. Releases trust. */
static NSInteger
judge_trust(SecTrustRef trust, NSURL *url)
{
    BOOL trusted = SecTrustEvaluateWithError(trust, NULL);
    NSURLSessionAuthChallengeDisposition disposition = NSURLSessionAuthChallengePerformDefaultHandling;
    NSURLCredential *credential = nil;
    if (current_hooks && current_hooks->challenge) {
        NSString *scheme = [[url scheme] lowercaseString];
        NSInteger port = [url port] ? [[url port] integerValue] : 443;
        NSURLProtectionSpace *space = [[[NSURLProtectionSpace alloc]
            initWithHost:[url host]
                    port:port
                protocol:scheme
                   realm:nil
      authenticationMethod:NSURLAuthenticationMethodServerTrust] autorelease];
        [space _finchSetServerTrust:trust];
        FinchChallengeSender *sender = [[FinchChallengeSender new] autorelease];
        NSURLAuthenticationChallenge *challenge = [[[NSURLAuthenticationChallenge alloc]
            initWithProtectionSpace:space
                 proposedCredential:nil
               previousFailureCount:0
                    failureResponse:nil
                              error:nil
                             sender:sender] autorelease];
        disposition = current_hooks->challenge(challenge, &credential);
    }
    NSInteger error = 0;
    if (disposition == NSURLSessionAuthChallengeCancelAuthenticationChallenge)
        error = NSURLErrorCancelled;
    else if (disposition == NSURLSessionAuthChallengeRejectProtectionSpace)
        error = NSURLErrorServerCertificateUntrusted;
    else if (disposition == NSURLSessionAuthChallengeUseCredential && !trusted) {
        SecTrustRef credentialTrust = [credential _finchTrust];
        if (!credentialTrust || !(CFEqual(credentialTrust, trust) || same_certificates(credentialTrust, trust)))
            error = NSURLErrorServerCertificateUntrusted;
    } else if (!trusted)
        error = NSURLErrorServerCertificateUntrusted;
    if (!error && current_hooks && current_hooks->trusted)
        current_hooks->trusted(trust, https_origin(url));
    CFRelease(trust);
    /* (a host known to want HTTPS alone has no way around its certificate: RFC 6797, 8.4) */
    if (!error && !trusted && [current_hsts shouldPromoteHostToHTTPS:[url host]])
        error = NSURLErrorSecureConnectionFailed;
    [current_hsts _finchSetHost:[url host] trusted:trusted || current_hsts_untrusted];
    return error;
}

/* http made https, on the same port unless that is http's own. */
static NSURL *
upgraded_url(NSURL *url)
{
    NSURLComponents *parts = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:YES];
    parts.scheme = @"https";
    if ([parts.port integerValue] == 80)
        parts.port = @443;
    return parts.URL;
}

/* A handshake that ends before its second request closes its connection. */
static void
handshake_end(Handshake *h)
{
    if (h->held)
        conn_close(&h->connection);
    h->held = NO;
}

/* Whether two URLs are of one server: scheme, host and port. */
static BOOL
same_server(NSURL *a, NSURL *b)
{
    NSString *scheme = [[a scheme] lowercaseString];
    int usual = [scheme isEqualToString:@"https"] ? 443 : 80;
    return [scheme isEqualToString:[[b scheme] lowercaseString]] && [a host] && [b host] &&
           [[a host] caseInsensitiveCompare:[b host]] == NSOrderedSame &&
           ([a port] ? [[a port] intValue] : usual) == ([b port] ? [[b port] intValue] : usual);
}

/* Load a request, following up to 16 redirects (the delegate may stop one) and answering
   Basic, Digest and NTLM password challenges: the delegate's credential, or by default the
   URL's user and password, then the protection space's default credential in the session's
   storage. A credential that works is kept there, if its persistence allows. */
static NSData *
load(NSURLRequest *request, NSURLResponse **outResponse, NSError **outError)
{
    NSURL *url = [request URL];
    NSString *scheme = [[url scheme] lowercaseString];
    *outResponse = nil;
    *outError = nil;
    if ([url isFileURL]) {
        NSURLSessionTaskTransactionMetrics *metrics = [current_metrics_collector beginTransactionForRequest:request];
        current_transaction_metrics = metrics;
        [metrics _finchSetDate:metric_now() field:FinchMetricRequestStart];
        NSError *e = nil;
        NSData *d = [NSData dataWithContentsOfURL:url options:0 error:&e];
        if (!d) {
            *outError = url_error(NSURLErrorFileDoesNotExist, url, @"The requested URL was not found on this server.");
            current_transaction_metrics = nil;
            return nil;
        }
        [metrics _finchSetDate:metric_now() field:FinchMetricRequestEnd];
        [metrics _finchSetDate:metric_now() field:FinchMetricResponseStart];
        *outResponse = [[[NSURLResponse alloc] initWithURL:url MIMEType:mime_for_extension([url pathExtension])
                                     expectedContentLength:(NSInteger)[d length] textEncodingName:nil] autorelease];
        [metrics _finchSetResponse:*outResponse];
        [metrics _finchSetResponseHeaderBytes:0 bodyBytes:(int64_t)[d length] decodedBytes:(int64_t)[d length]];
        [metrics _finchSetDate:metric_now() field:FinchMetricResponseEnd];
        current_transaction_metrics = nil;
        return d;
    }
    BOOL about = [scheme isEqualToString:@"about"]; /* (always an empty page) */
    if (about || [scheme isEqualToString:@"data"]) {
        NSURLSessionTaskTransactionMetrics *metrics = [current_metrics_collector beginTransactionForRequest:request];
        current_transaction_metrics = metrics;
        [metrics _finchSetDate:metric_now() field:FinchMetricRequestStart];
        NSData *d = about ? [NSData data] : load_data_url(url, outResponse);
        if (about)
            *outResponse = [[[NSURLResponse alloc] initWithURL:url MIMEType:@"text/html" expectedContentLength:0
                                              textEncodingName:nil] autorelease];
        if (!d)
            *outError = url_error(NSURLErrorBadURL, url, @"bad URL");
        [metrics _finchSetDate:metric_now() field:FinchMetricRequestEnd];
        [metrics _finchSetDate:metric_now() field:FinchMetricResponseStart];
        [metrics _finchSetResponse:*outResponse];
        [metrics _finchSetResponseHeaderBytes:0 bodyBytes:(int64_t)[d length] decodedBytes:(int64_t)[d length]];
        [metrics _finchSetDate:metric_now() field:FinchMetricResponseEnd];
        current_transaction_metrics = nil;
        return d;
    }
    if (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"]) {
        *outError = url_error(NSURLErrorUnsupportedURL, url, @"unsupported URL");
        return nil;
    }
    NSMutableURLRequest *r = [[request mutableCopy] autorelease];
    Hooks *hooks = current_hooks;
    NSURLCredential *used = nil;
    NSURLProtectionSpace *usedSpace = nil;
    NSInteger failures = 0;
    int lost = 0;
    /* NTLM: 1 while saying hello (without the request's body), 2 while answering the server */
    int signingIn = 0;
    BOOL declined = NO;
    __attribute__((cleanup(handshake_end))) Handshake handshake = {.connection = {.fd = -1}};
    for (int hops = 0; hops < 16 + 8; hops++) {
        if (current_hsts && [[[r URL] scheme] caseInsensitiveCompare:@"http"] == NSOrderedSame &&
            ![[r _finchPropertyForKey:@"_Finch_ignoreHSTS"] boolValue] && [current_hsts shouldPromoteHostToHTTPS:[[r URL] host]]) {
            NSMutableURLRequest *next = [[r mutableCopy] autorelease];
            [next setURL:upgraded_url([r URL])];
            [next _finchSetProperty:@YES forKey:@"_FinchUpgradedByHSTS"];
            NSURLRequest *chosen = hooks && hooks->upgraded ? hooks->upgraded(next) : next;
            if (!chosen) {
                *outError = url_error(NSURLErrorCancelled, [r URL], @"cancelled");
                return nil;
            }
            r = [[chosen mutableCopy] autorelease];
            if (hooks && hooks->current)
                hooks->current(chosen);
        }
        NSURLSessionTaskTransactionMetrics *metrics = [current_metrics_collector beginTransactionForRequest:r];
        current_transaction_metrics = metrics;
        NSHTTPURLResponse *resp = nil;
        NSInteger code = 0;
        /* (a storage session's, when the request was given one: CFNetwork's _CFURLRequestSetStorageSession) */
        NSHTTPCookieStorage *jar = [r HTTPShouldHandleCookies] ? [r _finchPropertyForKey:@"_FinchCookieStorage"] ?: cookie_store() : nil;
        NSString *ownCookie = [r valueForHTTPHeaderField:@"Cookie"];
        if (jar && !ownCookie) {
            NSDictionary *site = hooks && hooks->site ? hooks->site() : nil;
            __block NSArray *cookies = nil;
            /* (a form another site sends comes without lax cookies, even as the page's own load) */
            if (site && ![@[ @"GET", @"HEAD", @"OPTIONS", @"TRACE" ] containsObject:[[r HTTPMethod] uppercaseString]]) {
                NSMutableDictionary *said = [[site mutableCopy] autorelease];
                said[@"_kCFHTTPCookiePolicyPropertyIsTopLevelNavigation"] = @NO;
                site = said;
            }
            if (site)
                [jar _getCookiesForURL:[r URL] mainDocumentURL:[r mainDocumentURL] partition:hooks->partition() policyProperties:site
                     completionHandler:^(NSArray *found) { cookies = [found retain]; }];
            else
                cookies = [[jar cookiesForURL:[r URL]] retain];
            NSString *cookie = [NSHTTPCookie requestHeaderFieldsWithCookies:[cookies autorelease] ?: @[]][@"Cookie"];
            if (cookie)
                [r setValue:cookie forHTTPHeaderField:@"Cookie"];
        }
        NSMutableArray *setCookies = [NSMutableArray array];
        if (current_transfer)
            current_transfer->unanswered = NO;
        NSURLRequest *sent = r;
        if (signingIn == 1) {
            NSMutableURLRequest *hello = [[r mutableCopy] autorelease];
            if ([r HTTPBody] || [r HTTPBodyStream])
                [hello setHTTPBody:[NSData data]];
            [hello setValue:nil forHTTPHeaderField:@"Content-Length"];
            [hello setValue:ntlm_hello() forHTTPHeaderField:@"Authorization"];
            sent = hello;
        }
        current_handshake = signingIn ? &handshake : NULL;
        /* What is kept may answer, or be asked about. (A Vary may name the cookies: they are in the request by now.) */
        NSURLCache *cache = signingIn || (current_transfer && current_transfer->connectOnly) ? nil : current_cache;
        NSCachedURLResponse *kept = nil;
        NSDictionary *validators = nil;
        FinchCacheUse use = cache ? _FinchCacheLook(cache, r, current_cache_policy, &kept, &validators) : FinchCacheNothing;
        if (use == FinchCacheMissing) {
            current_handshake = NULL;
            current_transaction_metrics = nil;
            *outError = url_error(NSURLErrorResourceUnavailable, [r URL], nil);
            return nil;
        }
        if (use == FinchCacheAsk && [validators count]) {
            NSMutableURLRequest *asking = [[r mutableCopy] autorelease];
            for (NSString *name in validators)
                [asking setValue:validators[name] forHTTPHeaderField:name];
            sent = asking;
        }
        NSData *d = nil;
        if (use == FinchCacheAnswers) {
            [metrics _finchSetResourceFetchType:NSURLSessionTaskMetricsResourceFetchTypeLocalCache];
            resp = (NSHTTPURLResponse *)[kept response];
            d = [kept data];
        } else {
            current_asks = use == FinchCacheAsk;
            d = load_http_once(sent, [r URL], &resp, &code, setCookies);
            current_asks = NO;
            if (use == FinchCacheAsk && !code && [resp statusCode] == 304) {
                kept = _FinchCacheRenewed(cache, r, kept, resp);
                resp = (NSHTTPURLResponse *)[kept response];
                d = [kept data];
            } else if (cache && !code && !(hooks && hooks->download)) {
                _FinchCacheKeep(cache, r, resp, d, hooks ? hooks->keep : nil);
            }
        }
        if (current_transfer && current_transfer->connectOnly) {
            current_handshake = NULL;
            current_transaction_metrics = nil;
            if (code)
                *outError = url_error(code, [r URL], nil);
            return code ? nil : [NSData data];
        }
        current_handshake = NULL;
        [metrics _finchSetResponse:resp];
        current_transaction_metrics = nil;
        if (jar && !code && !current_cookies_refused)
            for (NSString *line in setCookies) {
                NSHTTPCookie *one = _FinchCookieOfLine(line, [r URL]);
                NSArray *said = one ? @[ one ] : @[];
                if (hooks && hooks->cookies)
                    said = hooks->cookies(said);
                NSURL *document = [r mainDocumentURL] ?: [request mainDocumentURL] ?: [r URL];
                NSDictionary *site = hooks && hooks->site ? hooks->site() : nil;
                if (site)
                    [jar _setCookies:said forURL:[r URL] mainDocumentURL:document policyProperties:site];
                else
                    [jar setCookies:said forURL:[r URL] mainDocumentURL:document];
            }
        NSString *strict = code || use == FinchCacheAnswers || [[[r URL] scheme] caseInsensitiveCompare:@"https"] ? nil : [resp valueForHTTPHeaderField:@"Strict-Transport-Security"];
        if (strict && ![[r _finchPropertyForKey:@"_Finch_preventHSTSStorage"] boolValue])
            [current_hsts _finchTakeHeader:strict forURL:[r URL]];
        /* (a redirect's next request gets its own cookies) */
        if (!ownCookie)
            [r setValue:nil forHTTPHeaderField:@"Cookie"];
        /* The server's half of the sign-in: the answer goes back on the same connection. Closed
           instead, the sign-in starts again, twice. */
        if (signingIn == 1 && !code && [resp statusCode] == 401) {
            NSString *answer = ntlm_answer(ntlm_challenge(resp), [used user], [used password]);
            signingIn = 0;
            if (answer && !handshake.held) {
                if (lost++ == 2) {
                    *outError = url_error(NSURLErrorNetworkConnectionLost, [r URL], nil);
                    return nil;
                }
                signingIn = 1;
            } else if (answer) {
                [r setValue:answer forHTTPHeaderField:@"Authorization"];
                signingIn = 2;
            }
            if (!signingIn)
                handshake_end(&handshake);
            continue;
        }
        BOOL answered = signingIn == 2;
        if (answered) {
            handshake_end(&handshake);
            [r setValue:nil forHTTPHeaderField:@"Authorization"]; /* (good once, on that connection) */
            if (code != NSURLErrorNetworkConnectionLost)
                signingIn = 0;
        } else if (!code)
            signingIn = 0;
        /* A request that only reads goes again, twice, when its connection ends without an answer:
           one kept from before may have been closing. */
        if (code == NSURLErrorNetworkConnectionLost && current_transfer && current_transfer->unanswered && lost < 2 &&
            !transfer_cancelled(current_transfer) && [@[ @"GET", @"HEAD" ] containsObject:[r HTTPMethod]]) {
            lost++;
            hops--;
            if (signingIn)
                signingIn = 1;
            continue;
        }
        lost = 0;
        if (code) {
            *outError = url_error(code, [r URL], nil);
            return nil;
        }
        NSInteger s = [resp statusCode];
        NSString *loc = [resp valueForHTTPHeaderField:@"Location"];
        /* (only a proxy's own 407: a server that says so gets nothing) */
        if (s == 407 && current_proxy.forwarded) {
            NSInteger ended = 0;
            NSString *uri = [NSString stringWithFormat:@"http://%@%@", outgoing_authority([r URL]), request_uri([r URL])];
            NSString *value = proxy_password(resp, NSURLProtectionSpaceHTTPProxy, [r HTTPMethod], uri, &ended);
            if (ended) {
                *outError = url_error(ended, [r URL], @"cancelled");
                return nil;
            }
            if (value) {
                [current_proxy.authorization release];
                current_proxy.authorization = [value copy];
                current_proxy.once = [value hasPrefix:@"Digest"];
                continue;
            }
        } else if (current_proxy.used) {
            proxy_accepted();
        }
        if (answered && s != 401)
            failures = 0;
        NSDictionary *auth = s == 407 ? nil : http_authentication_parameters(resp, @"NTLM");
        BOOL ntlm = auth != nil;
        if (!auth && s != 407)
            auth = http_authentication_parameters(resp, @"Digest");
        if (!auth && s != 407)
            auth = http_authentication_parameters(resp, @"Basic");
        if (auth && failures < 8 && !declined) {
            BOOL digest = [auth[@"scheme"] caseInsensitiveCompare:@"Digest"] == NSOrderedSame;
            NSURL *u = [r URL];
            NSString *scheme = [[u scheme] lowercaseString];
            NSInteger port = [u port] ? [[u port] integerValue] : [scheme isEqualToString:@"https"] ? 443 : 80;
            NSURLProtectionSpace *space = [[[NSURLProtectionSpace alloc]
                        initWithHost:[u host]
                                port:port
                            protocol:scheme
                               realm:ntlm ? [u host] : [auth[@"realm"] length] ? auth[@"realm"] : nil
                authenticationMethod:ntlm ? NSURLAuthenticationMethodNTLM : digest ? NSURLAuthenticationMethodHTTPDigest : NSURLAuthenticationMethodHTTPBasic] autorelease];
            NSURLCredential *proposed = used ?: [credential_store() defaultCredentialForProtectionSpace:space];
            FinchChallengeSender *sender = [[FinchChallengeSender new] autorelease];
            NSURLAuthenticationChallenge *challenge = [[[NSURLAuthenticationChallenge alloc]
                initWithProtectionSpace:space
                     proposedCredential:proposed
                   previousFailureCount:failures
                        failureResponse:resp
                                  error:nil
                                 sender:sender] autorelease];
            NSURLCredential *credential = nil;
            NSURLSessionAuthChallengeDisposition disposition = NSURLSessionAuthChallengePerformDefaultHandling;
            /* (one in the URL is used without asking) */
            BOOL named = failures == 0 && [u user];
            if (hooks && hooks->challenge && !named)
                disposition = hooks->challenge(challenge, &credential);
            if (disposition == NSURLSessionAuthChallengeCancelAuthenticationChallenge) {
                *outError = url_error(NSURLErrorCancelled, u, @"cancelled");
                return nil;
            }
            if (disposition != NSURLSessionAuthChallengeUseCredential) {
                credential = nil;
                if (named)
                    credential = [NSURLCredential credentialWithUser:[[u user] stringByRemovingPercentEncoding]
                                                            password:[[u password] stringByRemovingPercentEncoding] ?: @""
                                                         persistence:NSURLCredentialPersistenceForSession];
                else if (failures == 0)
                    credential = proposed;
            }
            if (ntlm) {
                /* (without one the request goes once more as it was, as macOS's does) */
                if ([credential user] && [credential password]) {
                    signingIn = 1;
                    used = credential;
                    usedSpace = space;
                    failures++;
                } else {
                    declined = YES;
                }
                continue;
            }
            if ([credential user] && [credential password]) {
                NSString *value = nil;
                if (digest)
                    value = digest_authorization(credential, [r HTTPMethod], request_uri(u), auth);
                else {
                    NSString *pair = [NSString stringWithFormat:@"%@:%@", [credential user], [credential password]];
                    value = [[pair dataUsingEncoding:NSUTF8StringEncoding] base64EncodedStringWithOptions:0];
                }
                if (value) {
                    [r setValue:digest ? value : [@"Basic " stringByAppendingString:value]
                        forHTTPHeaderField:@"Authorization"];
                    used = credential;
                    usedSpace = space;
                    failures++;
                    continue;
                }
            }
        }
        if (used && s != 401 && [used persistence] != NSURLCredentialPersistenceNone) {
            NSURLCredentialStorage *store = credential_store();
            if (![store defaultCredentialForProtectionSpace:usedSpace])
                [store setDefaultCredential:used forProtectionSpace:usedSpace];
            else
                [store setCredential:used forProtectionSpace:usedSpace];
        }
        if ((s == 301 || s == 302 || s == 303 || s == 307 || s == 308) && [loc length]) {
            NSMutableURLRequest *next = [[r mutableCopy] autorelease];
            [next setURL:[[NSURL URLWithString:loc relativeToURL:[r URL]] absoluteURL]];
            if (s == 303 || ((s == 301 || s == 302) && [[r HTTPMethod] isEqualToString:@"POST"])) {
                [next setHTTPMethod:@"GET"];
                [next setHTTPBody:nil];
                [next setValue:nil forHTTPHeaderField:@"Content-Type"];
                [next setValue:nil forHTTPHeaderField:@"Content-Length"];
            }
            /* No server leads to files. */
            if ([[next URL] isFileURL]) {
                *outError = url_error(NSURLErrorNoPermissionsToReadFile, [next URL], nil);
                return nil;
            }
            /* What was meant for this server isn't for another, and a password starts over: only one that is kept
               goes along to the same server. (The session's own headers go to the same server too. macOS sends
               those, and the request's own Cookie, to every other as well.) */
            BOOL same = same_server([r URL], [next URL]);
            NSString *kept = same && used && failures && [[r valueForHTTPHeaderField:@"Authorization"] hasPrefix:@"Basic "] &&
                                     [used persistence] != NSURLCredentialPersistenceNone
                                 ? [r valueForHTTPHeaderField:@"Authorization"]
                                 : same && hooks && hooks->sessionAuthorization ? hooks->sessionAuthorization() : nil;
            NSURL *left = [r URL];
            [next setValue:nil forHTTPHeaderField:@"Authorization"];
            [next setValue:nil forHTTPHeaderField:@"Proxy-Authorization"];
            if (!same) {
                [next setValue:nil forHTTPHeaderField:@"Cookie"];
                [next setValue:nil forHTTPHeaderField:@"Origin"];
            }
            used = nil;
            usedSpace = nil;
            failures = 0;
            signingIn = 0;
            declined = NO;
            NSURLRequest *chosen = next;
            if (hooks && hooks->redirect)
                chosen = hooks->redirect(resp, next);
            if (chosen) {
                r = [[chosen mutableCopy] autorelease];
                if (hooks && hooks->current)
                    hooks->current(chosen);
                /* (the delegate isn't shown it, and may have chosen another server) */
                if (kept && ![r valueForHTTPHeaderField:@"Authorization"] && same_server(left, [r URL]))
                    [r setValue:kept forHTTPHeaderField:@"Authorization"];
                [current_metrics_collector recordRedirect];
                NSString *to = [[[r URL] scheme] lowercaseString];
                if (![to isEqualToString:@"http"] && ![to isEqualToString:@"https"])
                    return load(r, outResponse, outError); /* (data: and about:, or an error) */
                continue;
            }
        }
        /* a final response the delegate hasn't had yet (a redirect it stopped, a challenge
           left unanswered) */
        if (hooks && hooks->response && !hooks->delivered) {
            hooks->delivered = YES;
            if (!hooks->response(resp)) {
                *outError = url_error(NSURLErrorCancelled, [r URL], @"cancelled");
                return nil;
            }
            if ([d length])
                hooks->data(d);
        }
        *outResponse = resp;
        return d;
    }
    *outError = url_error(NSURLErrorHTTPTooManyRedirects, [r URL], @"too many HTTP redirects");
    return nil;
}

/* The same with nothing to give, or keep in the cache, once the body went into a download's file. */
static NSData *
load_to_keep(NSURLRequest *request, NSURLResponse **outResponse, NSError **outError)
{
    /* (a storage session's, when the request was given one) */
    current_cache = [[request _finchPropertyForKey:@"_FinchURLCache"] ?: [current_configuration URLCache] retain];
    current_cache_policy = [request cachePolicy] != NSURLRequestUseProtocolCachePolicy ? [request cachePolicy] : [current_configuration requestCachePolicy];
    NSData *body = load(request, outResponse, outError);
    [current_cache release];
    current_cache = nil;
    return current_hooks && current_hooks->download ? nil : body;
}

#pragma mark - NSURLSessionConfiguration

/* What WebKit and others set besides the public settings. _hstsStorage, _alternativeServicesStorage, _allowsHSTSWithUntrustedRootCertificate _allowsHTTP3 and
   _suppressedAutoAddedHTTPHeaders are acted on. The rest is kept and given back: Finch has one kind of loader, no
   proxies that sign in, no app single sign-on, and no priorities among an origin's connections to weigh. */
@interface NSURLSessionConfiguration ()
@property (copy) NSArray *proxyConfigurations; /* (Network.framework's header has it) */
@property (retain) _NSHSTSStorage *_hstsStorage;
@property (retain) _NSHTTPAlternativeServicesStorage *_alternativeServicesStorage;
@property BOOL _allowsHSTSWithUntrustedRootCertificate;
@property (copy) NSSet *_suppressedAutoAddedHTTPHeaders;
@property BOOL _allowsHTTP3;
@property NSInteger _timingDataOptions;
@property (copy) NSData *_sourceApplicationAuditTokenData;
@property (copy) NSString *_sourceApplicationBundleIdentifier;
@property (copy) NSString *_sourceApplicationSecondaryIdentifier;
@property (copy) NSString *_attributedBundleIdentifier;
@property BOOL _shouldSkipPreferredClientCertificateLookup;
@property BOOL _preventsSystemHTTPProxyAuthentication;
@property BOOL _requiresSecureHTTPSProxyConnection;
@property BOOL _preventsAppSSO;
@property int _loggingPrivacyLevel;
@property BOOL _usesNWLoader;
@property BOOL _skipsStackTraceCapture;
@property NSInteger _connectionCacheNumPriorityLevels;
@property NSInteger _connectionCacheNumFastLanes;
@property NSInteger _connectionCacheMinimumFastLanePriority;
@property (copy) NSDictionary *_socketStreamProperties;
@end

@implementation NSURLSessionConfiguration {
    NSString *_identifier;
    BOOL _ephemeral;
    _NSHSTSStorage *_hsts;
    _NSHTTPAlternativeServicesStorage *_alternatives;
    NSArray *_proxies;
}

- (NSArray *)proxyConfigurations
{
    @synchronized(self) {
        return [[_proxies retain] autorelease] ?: @[];
    }
}

- (void)setProxyConfigurations:(NSArray *)proxies
{
    @synchronized(self) {
        [_proxies autorelease];
        _proxies = [proxies copy];
    }
}

- (_NSHTTPAlternativeServicesStorage *)_alternativeServicesStorage
{
    @synchronized(self) {
        return [[_alternatives retain] autorelease] ?: [_NSHTTPAlternativeServicesStorage sharedPersistentStore];
    }
}

- (void)set_alternativeServicesStorage:(_NSHTTPAlternativeServicesStorage *)storage
{
    @synchronized(self) {
        [_alternatives autorelease];
        _alternatives = [storage retain];
    }
}

/* (the shared store is opened when a session first needs it) */
- (_NSHSTSStorage *)_hstsStorage
{
    @synchronized(self) {
        return [[_hsts retain] autorelease] ?: [_NSHSTSStorage sharedPersistentStore];
    }
}

- (void)set_hstsStorage:(_NSHSTSStorage *)storage
{
    if (_ephemeral && [storage path])
        [NSException raise:NSInvalidArgumentException format:@"Ephemeral sessions must use ephemeral HSTS storage."];
    @synchronized(self) {
        [_hsts autorelease];
        _hsts = [storage retain];
    }
}

+ (NSURLSessionConfiguration *)defaultSessionConfiguration
{
    NSURLSessionConfiguration *c = [[[self alloc] init] autorelease];
    c.URLCache = [NSURLCache sharedURLCache];
    c.URLCredentialStorage = [NSURLCredentialStorage sharedCredentialStorage];
    c.HTTPCookieStorage = [NSHTTPCookieStorage sharedHTTPCookieStorage];
    return c;
}

/* (its own cache, in memory only) */
+ (NSURLSessionConfiguration *)ephemeralSessionConfiguration
{
    NSURLSessionConfiguration *c = [[[self alloc] init] autorelease];
    c.URLCache = [[[NSURLCache alloc] initWithMemoryCapacity:4 << 20 diskCapacity:0 directoryURL:nil] autorelease];
    c.HTTPCookieStorage = [[[NSHTTPCookieStorage alloc] init] autorelease]; /* (in memory, the session's own) */
    c->_ephemeral = YES;
    c._hstsStorage = [[[_NSHSTSStorage alloc] initInMemoryStore] autorelease];
    c._alternativeServicesStorage = [[[_NSHTTPAlternativeServicesStorage alloc] initInMemoryStore] autorelease];
    c.URLCredentialStorage = [[[NSURLCredentialStorage alloc] init] autorelease];
    return c;
}
+ (NSURLSessionConfiguration *)backgroundSessionConfigurationWithIdentifier:(NSString *)identifier
{
    NSURLSessionConfiguration *c = [[[self alloc] init] autorelease];
    c->_identifier = [identifier copy];
    return c;
}

- (instancetype)init
{
    if ((self = [super init])) {
        self.timeoutIntervalForRequest = 60;
        self.timeoutIntervalForResource = 7 * 24 * 3600;
        self.allowsCellularAccess = YES;
        self.allowsExpensiveNetworkAccess = YES;
        self.allowsConstrainedNetworkAccess = YES;
        self.TLSMinimumSupportedProtocolVersion = tls_protocol_version_TLSv12;
        self.TLSMaximumSupportedProtocolVersion = tls_protocol_version_TLSv13;
        self._allowsHTTP3 = YES;
        self._loggingPrivacyLevel = 3;
        self._connectionCacheNumPriorityLevels = 4;
        self._connectionCacheMinimumFastLanePriority = 1;
        self.HTTPMaximumConnectionsPerHost = 6;
        self.HTTPShouldSetCookies = YES;
        self.HTTPCookieAcceptPolicy = NSHTTPCookieAcceptPolicyOnlyFromMainDocumentDomain;
        self.requestCachePolicy = NSURLRequestUseProtocolCachePolicy;
    }
    return self;
}

- (void)dealloc
{
    [_identifier release];
    [_hsts release];
    [_alternatives release];
    [_proxies release];
    [__suppressedAutoAddedHTTPHeaders release];
    [__sourceApplicationAuditTokenData release];
    [__sourceApplicationBundleIdentifier release];
    [__sourceApplicationSecondaryIdentifier release];
    [__attributedBundleIdentifier release];
    [__socketStreamProperties release];
    [super dealloc];
}

- (NSString *)identifier { return _identifier; }

- (id)copyWithZone:(NSZone *)zone
{
    NSURLSessionConfiguration *c = [[NSURLSessionConfiguration allocWithZone:zone] init];
    c->_identifier = [_identifier copy];
    c.timeoutIntervalForRequest = self.timeoutIntervalForRequest;
    c.timeoutIntervalForResource = self.timeoutIntervalForResource;
    c.HTTPAdditionalHeaders = self.HTTPAdditionalHeaders;
    c.requestCachePolicy = self.requestCachePolicy;
    c.allowsCellularAccess = self.allowsCellularAccess;
    c.URLCache = self.URLCache;
    c.protocolClasses = self.protocolClasses;
    c.HTTPShouldSetCookies = self.HTTPShouldSetCookies;
    c.HTTPCookieStorage = self.HTTPCookieStorage;
    c.HTTPCookieAcceptPolicy = self.HTTPCookieAcceptPolicy;
    c.URLCredentialStorage = self.URLCredentialStorage;
    c.HTTPMaximumConnectionsPerHost = self.HTTPMaximumConnectionsPerHost;
    c.networkServiceType = self.networkServiceType;
    c.allowsExpensiveNetworkAccess = self.allowsExpensiveNetworkAccess;
    c.allowsConstrainedNetworkAccess = self.allowsConstrainedNetworkAccess;
    c.requiresDNSSECValidation = self.requiresDNSSECValidation;
    c.waitsForConnectivity = self.waitsForConnectivity;
    c.discretionary = self.discretionary;
    c.sharedContainerIdentifier = self.sharedContainerIdentifier;
    c.sessionSendsLaunchEvents = self.sessionSendsLaunchEvents;
    c.connectionProxyDictionary = self.connectionProxyDictionary;
    c.proxyConfigurations = self.proxyConfigurations;
    c.TLSMinimumSupportedProtocol = self.TLSMinimumSupportedProtocol;
    c.TLSMaximumSupportedProtocol = self.TLSMaximumSupportedProtocol;
    c.TLSMinimumSupportedProtocolVersion = self.TLSMinimumSupportedProtocolVersion;
    c.TLSMaximumSupportedProtocolVersion = self.TLSMaximumSupportedProtocolVersion;
    c.HTTPShouldUsePipelining = self.HTTPShouldUsePipelining;
    c.shouldUseExtendedBackgroundIdleMode = self.shouldUseExtendedBackgroundIdleMode;
    c._allowsHSTSWithUntrustedRootCertificate = self._allowsHSTSWithUntrustedRootCertificate;
    c._suppressedAutoAddedHTTPHeaders = self._suppressedAutoAddedHTTPHeaders;
    c._allowsHTTP3 = self._allowsHTTP3;
    c._timingDataOptions = self._timingDataOptions;
    c._sourceApplicationAuditTokenData = self._sourceApplicationAuditTokenData;
    c._sourceApplicationBundleIdentifier = self._sourceApplicationBundleIdentifier;
    c._sourceApplicationSecondaryIdentifier = self._sourceApplicationSecondaryIdentifier;
    c._attributedBundleIdentifier = self._attributedBundleIdentifier;
    c._shouldSkipPreferredClientCertificateLookup = self._shouldSkipPreferredClientCertificateLookup;
    c._preventsSystemHTTPProxyAuthentication = self._preventsSystemHTTPProxyAuthentication;
    c._requiresSecureHTTPSProxyConnection = self._requiresSecureHTTPSProxyConnection;
    c._preventsAppSSO = self._preventsAppSSO;
    c._loggingPrivacyLevel = self._loggingPrivacyLevel;
    c._usesNWLoader = self._usesNWLoader;
    c._connectionCacheNumPriorityLevels = self._connectionCacheNumPriorityLevels;
    c._connectionCacheNumFastLanes = self._connectionCacheNumFastLanes;
    c._connectionCacheMinimumFastLanePriority = self._connectionCacheMinimumFastLanePriority;
    c._socketStreamProperties = self._socketStreamProperties;
    c->_ephemeral = _ephemeral;
    c->_hsts = [_hsts retain];
    c->_alternatives = [_alternatives retain];
    return c;
}

@end

#pragma mark - Tasks

NSData *_FinchURLLoad(NSURLSessionConfiguration *configuration, NSURLSessionTask *task, NSURLRequest *request,
    NSURLResponse **outResponse, NSError **outError, NSData *(*plain)(NSURLRequest *, NSURLResponse **, NSError **));

/* Loads block their threads: on the network, on another load's connection, on the delegate's
   answers. They can't do so on dispatch's shared threads, which are few, and which the delegate
   queue needs to answer; so they have their own, up to a number no app should reach. */
enum { LOAD_THREADS = 512, LOAD_THREAD_IDLE_SECONDS = 5 };
static pthread_mutex_t loads_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t loads_changed = PTHREAD_COND_INITIALIZER;
static NSMutableArray *loads_waiting;
static int load_threads, load_threads_idle;

static void *
load_thread(void *unused)
{
    pthread_setname_np("org.finch.urlsession.load");
    pthread_mutex_lock(&loads_lock);
    for (;;) {
        while (![loads_waiting count]) {
            struct timespec limit = {LOAD_THREAD_IDLE_SECONDS, 0};
            load_threads_idle++;
            int error = pthread_cond_timedwait_relative_np(&loads_changed, &loads_lock, &limit);
            load_threads_idle--;
            if (error == ETIMEDOUT && ![loads_waiting count]) {
                load_threads--;
                pthread_mutex_unlock(&loads_lock);
                return NULL;
            }
        }
        void (^block)(void) = [loads_waiting[0] retain];
        [loads_waiting removeObjectAtIndex:0];
        pthread_mutex_unlock(&loads_lock);
        @autoreleasepool {
            block();
            [block release];
        }
        pthread_mutex_lock(&loads_lock);
    }
}

void
_FinchURLLoadAsync(void (^block)(void))
{
    pthread_mutex_lock(&loads_lock);
    if (!loads_waiting)
        loads_waiting = [NSMutableArray new];
    void (^copy)(void) = [block copy];
    [loads_waiting addObject:copy];
    [copy release];
    if ((int)[loads_waiting count] > load_threads_idle && load_threads < LOAD_THREADS) {
        pthread_attr_t attributes;
        pthread_t thread;
        pthread_attr_init(&attributes);
        pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED);
        pthread_attr_set_qos_class_np(&attributes, QOS_CLASS_USER_INITIATED, 0);
        if (pthread_create(&thread, &attributes, load_thread, NULL) == 0)
            load_threads++;
        pthread_attr_destroy(&attributes);
    }
    pthread_cond_signal(&loads_changed);
    pthread_mutex_unlock(&loads_lock);
}

@interface NSURLSession ()
- (void)_finchSetTrust:(SecTrustRef)trust ofOrigin:(NSString *)origin;
- (SecTrustRef)_finchTrustOfOrigin:(NSString *)origin;
- (HTTP2Pool *)_finchHTTP2Pool;
- (HTTP1Pool *)_finchHTTP1Pool;
@end

@interface NSURLSessionTask ()
- (instancetype)_finchInitWithSession:(NSURLSession *)session request:(NSURLRequest *)request identifier:(NSUInteger)ident
                             download:(BOOL)download
                           completion:(void (^)(id result, NSURLResponse *response, NSError *error))completion;
- (void)_finchSetResumeInfo:(NSDictionary *)info;
- (BOOL)_finchEverResumed;
- (void)_finchHooks:(Hooks *)h dataDelegate:(BOOL)dataDelegate;
- (void)_finchReport:(Download *)dl;
- (void)_finchEndDownload:(Download *)dl to:(NSString *)path request:(NSURLRequest *)request response:(NSURLResponse *)response
                    error:(NSError *)error transfer:(Transfer *)transfer;
- (void)_finchFinishQuietly;
- (void)_finchEnterLoad:(NSURLSessionConfiguration *)configuration hooks:(Hooks *)hooks;
- (void)_finchLeaveLoad;
@end

@interface NSURLSession (FinchBecome)
- (void)_finchReplaceTask:(NSURLSessionTask *)old with:(NSURLSessionTask *)task;
@end

static id resume_unarchive(NSData *data, Class kind);

/* WebKit's network process hears of an upgrade by HSTS, and may take it back. */
@protocol FinchSchemeUpgradeDelegate
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task _schemeUpgraded:(NSURLRequest *)request
    completionHandler:(void (^)(NSURLRequest *))completionHandler;
@end

@implementation NSURLSessionTask {
    NSURLSession *_session; /* retained while running, as Apple's */
    NSURLRequest *_original, *_current;
    NSURLResponse *_response;
    NSError *_error;
    NSUInteger _identifier;
    NSURLSessionTaskState _state;
    BOOL _download;
    int64_t _received, _expected;
    void (^_completion)(id, NSURLResponse *, NSError *);
    NSString *_description;
    float _priority;
    int64_t _sent; /* of the request's body */
    Download *_loading;              /* a download's, while it loads */
    Transfer *_transfer;             /* any load's */
    NSDictionary *_resumeInfo;       /* a resumed download's resume data */
    void (^_resumeHandler)(NSData *); /* cancelByProducingResumeData:'s */
    BOOL _loadsToFile;               /* (an http(s) download, which counts its bytes as it writes) */
    FinchURLTaskMetricsCollector *_metricsCollector;
    NSURLSessionTaskMetrics *_taskMetrics;
    NSURLSessionConfiguration *_adopted;
    NSHTTPCookieStorage *_explicitCookies;
    NSURL *_siteForCookies;
    NSArray *(^_cookieTransform)(NSArray *);
    NSString *_partition, *_downloadPath;
    BOOL _topLevel, _preconnect;
    int64_t _bytesPerSecond;
    BOOL _everResumed, _paused; /* (suspended after starting: the load goes on, the state says suspended) */
}

- (instancetype)_finchInitWithSession:(NSURLSession *)session request:(NSURLRequest *)request identifier:(NSUInteger)ident
                             download:(BOOL)download completion:(void (^)(id, NSURLResponse *, NSError *))completion
{
    if ((self = [super init])) {
        _session = [session retain];
        _original = [request copy];
        _identifier = ident;
        _download = download;
        _completion = [completion copy];
        _state = NSURLSessionTaskStateSuspended;
        _expected = NSURLSessionTransferSizeUnknown;
        _priority = NSURLSessionTaskPriorityDefault;
        _metricsCollector = [[FinchURLTaskMetricsCollector alloc] initWithTaskStartDate:[NSDate date]];
    }
    return self;
}

- (void)dealloc
{
    [_session release];
    [_original release];
    [_current release];
    [_adopted release];
    [_explicitCookies release];
    [_siteForCookies release];
    [_cookieTransform release];
    [_partition release];
    [_downloadPath release];
    [_response release];
    [_error release];
    [_completion release];
    [_description release];
    [_resumeInfo release];
    [_resumeHandler release];
    [_metricsCollector release];
    [_taskMetrics release];
    [super dealloc];
}

- (void)_finchSetResumeInfo:(NSDictionary *)info
{
    [_resumeInfo autorelease];
    _resumeInfo = [info copy];
}

/* What WebKit's network process says of a task. */
- (void)_adoptEffectiveConfiguration:(NSURLSessionConfiguration *)configuration
{
    [_adopted autorelease];
    _adopted = [configuration copy];
}
- (void)_setExplicitCookieStorage:(CFTypeRef)storage
{
    [_explicitCookies autorelease];
    _explicitCookies = [(NSHTTPCookieStorage *)storage retain];
}
- (NSURL *)_siteForCookies
{
    @synchronized(self) {
        return [[_siteForCookies retain] autorelease];
    }
}
- (void)set_siteForCookies:(NSURL *)url
{
    @synchronized(self) {
        [_siteForCookies autorelease];
        _siteForCookies = [url copy];
    }
}
/* (it may change between a redirect and the next request) */
- (NSArray<NSHTTPCookie *> * (^)(NSArray<NSHTTPCookie *> *))_cookieTransformCallback
{
    @synchronized(self) {
        return [[_cookieTransform retain] autorelease];
    }
}
- (void)set_cookieTransformCallback:(NSArray<NSHTTPCookie *> * (^)(NSArray<NSHTTPCookie *> *))transform
{
    @synchronized(self) {
        [_cookieTransform autorelease];
        _cookieTransform = [transform copy];
    }
}
- (NSString *)_storagePartitionIdentifier
{
    @synchronized(self) {
        return [[_partition retain] autorelease];
    }
}
- (void)set_storagePartitionIdentifier:(NSString *)identifier
{
    @synchronized(self) {
        [_partition autorelease];
        _partition = [identifier copy];
    }
}
- (BOOL)_isTopLevelNavigation { return _topLevel; }
- (void)set_isTopLevelNavigation:(BOOL)flag { _topLevel = flag; }
- (NSString *)_pathToDownloadTaskFile { return _downloadPath; }
- (void)set_pathToDownloadTaskFile:(NSString *)path
{
    [_downloadPath autorelease];
    _downloadPath = [path copy];
}
- (BOOL)_preconnect { return _preconnect; }
- (void)set_preconnect:(BOOL)flag { _preconnect = flag; }
- (int64_t)_bytesPerSecondLimit { return _bytesPerSecond; }
- (void)set_bytesPerSecondLimit:(int64_t)limit
{
    @synchronized(self) {
        _bytesPerSecond = limit;
        if (_transfer)
            _transfer->perSecond = limit;
    }
}
- (int64_t)_countOfBytesReceivedEncoded { return _received; }
- (NSArray *)_resolvedCNAMEChain { return nil; } /* (getaddrinfo doesn't tell it) */
- (NSURLSessionTaskMetrics *)_incompleteTaskMetrics
{
    @synchronized(self) {
        if (_taskMetrics)
            return [[_taskMetrics retain] autorelease];
    }
    return [_metricsCollector metricsForEndDate:[NSDate date] request:nil response:nil];
}

- (NSUInteger)taskIdentifier { return _identifier; }
- (NSURLRequest *)originalRequest { return _original; }
- (NSURLRequest *)currentRequest
{
    @synchronized(self) {
        return [[_current retain] autorelease] ?: _original;
    }
}
- (NSURLResponse *)response { return _response; }
- (NSError *)error { return _error; }
- (NSURLSessionTaskState)state
{
    @synchronized(self) {
        return _paused && _state == NSURLSessionTaskStateRunning ? NSURLSessionTaskStateSuspended : _state;
    }
}
- (BOOL)_finchEverResumed { return _everResumed; }
- (int64_t)countOfBytesReceived { return _received; }
- (int64_t)countOfBytesSent { return _sent; }
- (int64_t)countOfBytesExpectedToSend { return 0; }
- (int64_t)countOfBytesExpectedToReceive { return _expected; }
- (NSString *)taskDescription { return _description; }
- (void)setTaskDescription:(NSString *)d
{
    [_description autorelease];
    _description = [d copy];
}
- (float)priority { return _priority; }
- (void)setPriority:(float)p { _priority = p; }
- (NSProgress *)progress { return [NSProgress progressWithTotalUnitCount:_expected > 0 ? _expected : -1]; }

- (void)resume
{
    @synchronized(self) {
        if (_paused) {
            _paused = NO;
            return;
        }
        if (_state != NSURLSessionTaskStateSuspended)
            return;
        _state = NSURLSessionTaskStateRunning;
        _everResumed = YES;
    }
    [self retain];
    NSURLRequest *request = _original;
    if (_adopted.HTTPAdditionalHeaders) {
        NSMutableURLRequest *r = [[request mutableCopy] autorelease];
        for (NSString *k in _adopted.HTTPAdditionalHeaders)
            if (![r valueForHTTPHeaderField:k])
                [r setValue:[_adopted.HTTPAdditionalHeaders[k] description] forHTTPHeaderField:k];
        request = r;
    }
    BOOL download = _download;
    NSURLSessionConfiguration *configuration = [[_adopted ?: _session.configuration retain] autorelease];
    NSString *scheme = [[[request URL] scheme] lowercaseString];
    if (download && ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"])) {
        _loadsToFile = YES;
        _FinchURLLoadAsync(^{
          [self _finchDownload:request configuration:configuration];
          [self release];
        });
        return;
    }
    _FinchURLLoadAsync(^{
      NSURLResponse *response = nil;
      NSError *error = nil;
      Hooks hooks = {0};
      [self _finchHooks:&hooks dataDelegate:!download];
      /* (through the cache and any protocol classes, NSURLCache.m) */
      [self _finchEnterLoad:configuration hooks:&hooks];
      current_metrics_collector = _metricsCollector;
      Transfer transfer = {.lock = OS_UNFAIR_LOCK_INIT, .sock = -1, .pool = [_session _finchHTTP2Pool], .http1 = [_session _finchHTTP1Pool],
                           .priority = _priority, .whole = _completion != nil, .connectOnly = _preconnect, .perSecond = _bytesPerSecond};
      @synchronized(self) {
          _transfer = &transfer;
          transfer.cancelled = _state == NSURLSessionTaskStateCompleted; /* (cancelled before it began) */
      }
      current_transfer = &transfer;
      NSData *data = _FinchURLLoad(configuration, self, request, &response, &error, load_to_keep);
      current_transfer = NULL;
      @synchronized(self) {
          _transfer = NULL;
      }
      current_transaction_metrics = nil;
      current_metrics_collector = nil;
      [self _finchLeaveLoad];
      /* (what the cache or a protocol answered, the delegate gets now) */
      if (data && hooks.response && !hooks.delivered) {
          if (hooks.response(response))
              hooks.data(data);
          else
              data = nil, error = url_error(NSURLErrorCancelled, [request URL], @"cancelled");
          hooks.delivered = YES;
      }
      if (hooks.download) {
          Download *dl = hooks.download;
          [dl->task _finchEndDownload:dl to:dl->path request:request response:response error:error transfer:&transfer];
          [self release];
          return;
      }
      id result = hooks.delivered ? nil : data;
      if (data && download) {
          NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:
                                                      [NSString stringWithFormat:@"CFNetworkDownload_%@.tmp", [[NSUUID UUID] UUIDString]]];
          result = [data writeToFile:tmp atomically:YES] ? [NSURL fileURLWithPath:tmp] : nil;
      }
      [self _finchFinishWithResult:result response:response error:error];
      [self release];
    });
}

/* Wait on the delegate queue for what block, run there, hands to done. */
static void
on_delegate_queue(NSURLSession *session, void (^block)(dispatch_semaphore_t done))
{
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [session.delegateQueue addOperationWithBlock:^{
      block(done);
    }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    dispatch_release(done);
}

/* The hooks for what this task's delegate takes part in (dataDelegate: the response and data,
   for a data task without a completion handler). */
- (void)_finchHooks:(Hooks *)h dataDelegate:(BOOL)dataDelegate
{
    id d = [_session delegate];
    NSURLSession *session = [[_session retain] autorelease];
    h->current = [[^(NSURLRequest *request) {
      @synchronized(self) {
          [_current autorelease];
          _current = [request copy];
      }
    } copy] autorelease];
    h->trusted = [[^(SecTrustRef trust, NSString *origin) { [session _finchSetTrust:trust ofOrigin:origin]; } copy] autorelease];
    h->trust = [[^SecTrustRef(NSString *origin) { return [session _finchTrustOfOrigin:origin]; } copy] autorelease];
    h->cookies = [[^NSArray *(NSArray *set) {
      NSArray *(^transform)(NSArray *) = [self _cookieTransformCallback];
      return transform ? transform(set) ?: @[] : set;
    } copy] autorelease];
    h->sessionAuthorization = [[^NSString *{
        NSDictionary *own = [(self->_adopted ?: self->_session.configuration) HTTPAdditionalHeaders];
        for (NSString *k in own)
            if ([k caseInsensitiveCompare:@"Authorization"] == NSOrderedSame)
                return [own[k] description];
        return nil;
    } copy] autorelease];
    if (_siteForCookies || _topLevel) {
        h->site = [[^NSDictionary *{
          NSURL *site = [self _siteForCookies];
          NSMutableDictionary *said = [NSMutableDictionary dictionaryWithObject:@([self _isTopLevelNavigation])
                                                                         forKey:@"_kCFHTTPCookiePolicyPropertyIsTopLevelNavigation"];
          if (site)
              said[@"_kCFHTTPCookiePolicyPropertySiteForCookies"] = site;
          return said;
        } copy] autorelease];
        h->partition = [[^NSString *{ return [self _storagePartitionIdentifier]; } copy] autorelease];
    }
    if (!d)
        return;
    if ([d respondsToSelector:@selector(URLSession:task:_schemeUpgraded:completionHandler:)])
        h->upgraded = [[^NSURLRequest *(NSURLRequest *proposed) {
          __block NSURLRequest *chosen = nil;
          on_delegate_queue(session, ^(dispatch_semaphore_t done) {
            [(id<FinchSchemeUpgradeDelegate>)d URLSession:session task:self _schemeUpgraded:proposed completionHandler:^(NSURLRequest *r) {
              chosen = [r copy];
              dispatch_semaphore_signal(done);
            }];
          });
          return [chosen autorelease];
        } copy] autorelease];
    if ([d respondsToSelector:@selector(URLSession:task:willPerformHTTPRedirection:newRequest:completionHandler:)])
        h->redirect = [[^NSURLRequest *(NSHTTPURLResponse *response, NSURLRequest *proposed) {
          __block NSURLRequest *chosen = nil;
          on_delegate_queue(session, ^(dispatch_semaphore_t done) {
            [(id<NSURLSessionTaskDelegate>)d URLSession:session task:self willPerformHTTPRedirection:response newRequest:proposed
                                      completionHandler:^(NSURLRequest *r) {
                                        chosen = [r copy];
                                        dispatch_semaphore_signal(done);
                                      }];
          });
          return [chosen autorelease];
        } copy] autorelease];
    /* What is the whole connection's is asked of the session's delegate first; a password for the request
       only of the task's. */
    BOOL taskAnswers = [d respondsToSelector:@selector(URLSession:task:didReceiveChallenge:completionHandler:)];
    BOOL sessionAnswers = [d respondsToSelector:@selector(URLSession:didReceiveChallenge:completionHandler:)];
    if (taskAnswers || sessionAnswers)
        h->challenge = [[^NSURLSessionAuthChallengeDisposition(NSURLAuthenticationChallenge *challenge, NSURLCredential **out) {
          __block NSURLSessionAuthChallengeDisposition disposition = NSURLSessionAuthChallengePerformDefaultHandling;
          __block NSURLCredential *credential = nil;
          NSString *method = challenge.protectionSpace.authenticationMethod;
          BOOL connections = [@[ NSURLAuthenticationMethodServerTrust, NSURLAuthenticationMethodNTLM, NSURLAuthenticationMethodNegotiate,
                                 NSURLAuthenticationMethodClientCertificate ] containsObject:method];
          BOOL taskChallenge = !(connections && sessionAnswers);
          if (taskChallenge && !taskAnswers)
              return disposition;
          dispatch_semaphore_t done = dispatch_semaphore_create(0);
          void (^completion)(NSURLSessionAuthChallengeDisposition, NSURLCredential *) = [[^
              (NSURLSessionAuthChallengeDisposition answer, NSURLCredential *c) {
                  disposition = answer;
                  credential = [c retain];
                  dispatch_semaphore_signal(done);
              } copy] autorelease];
          [session.delegateQueue addOperationWithBlock:^{
            if (taskChallenge)
                [(id<NSURLSessionTaskDelegate>)d URLSession:session task:self didReceiveChallenge:challenge completionHandler:completion];
            else
                [(id<NSURLSessionDelegate>)d URLSession:session didReceiveChallenge:challenge completionHandler:completion];
          }];
          dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
          dispatch_release(done);
          *out = [credential autorelease];
          return disposition;
        } copy] autorelease];
    if (!dataDelegate || _completion)
        return;
    BOOL asks = [d respondsToSelector:@selector(URLSession:dataTask:didReceiveResponse:completionHandler:)];
    h->response = [[^BOOL(NSURLResponse *response) {
      @synchronized(self) {
          [_response autorelease];
          _response = [response retain];
          _expected = [response expectedContentLength];
      }
      /* (the body went before the answer came: told of once, whole) */
      int64_t body = (int64_t)[[self originalRequest] HTTPBody].length;
      if (body && !_sent) {
          _sent = body;
          if ([d respondsToSelector:@selector(URLSession:task:didSendBodyData:totalBytesSent:totalBytesExpectedToSend:)])
              [session.delegateQueue addOperationWithBlock:^{
                [(id<NSURLSessionTaskDelegate>)d URLSession:session task:self didSendBodyData:body totalBytesSent:body
                                   totalBytesExpectedToSend:body];
              }];
      }
      if (!asks)
          return YES;
      __block NSURLSessionResponseDisposition disposition = NSURLSessionResponseAllow;
      on_delegate_queue(session, ^(dispatch_semaphore_t done) {
        [(id<NSURLSessionDataDelegate>)d URLSession:session dataTask:(NSURLSessionDataTask *)self didReceiveResponse:response
                                  completionHandler:^(NSURLSessionResponseDisposition answer) {
                                    disposition = answer;
                                    dispatch_semaphore_signal(done);
                                  }];
      });
      if (disposition == NSURLSessionResponseBecomeDownload)
          h->download = [self _finchBecomeDownload];
      return disposition != NSURLSessionResponseCancel;
    } copy] autorelease];
    if ([d respondsToSelector:@selector(URLSession:dataTask:willCacheResponse:completionHandler:)])
        h->keep = [[^NSCachedURLResponse *(NSCachedURLResponse *proposed) {
          __block NSCachedURLResponse *chosen = nil;
          on_delegate_queue(session, ^(dispatch_semaphore_t done) {
            [(id<NSURLSessionDataDelegate>)d URLSession:session dataTask:(NSURLSessionDataTask *)self willCacheResponse:proposed
                                      completionHandler:^(NSCachedURLResponse *answer) {
                                        chosen = [answer retain];
                                        dispatch_semaphore_signal(done);
                                      }];
          });
          return [chosen autorelease];
        } copy] autorelease];
    BOOL takes = [d respondsToSelector:@selector(URLSession:dataTask:didReceiveData:)];
    h->data = [[^(NSData *data) {
      if (h->download) { /* (a body from the cache, whole) */
          Download *dl = h->download;
          const char *p = [data bytes];
          size_t n = [data length];
          dl->expected = (int64_t)n;
          for (ssize_t w; n && (w = write(dl->fd, p, n)) > 0; p += w, n -= (size_t)w)
              dl->written += w;
          if (dl->written)
              dl->progress();
          return;
      }
      @synchronized(self) {
          _received += (int64_t)[data length];
      }
      if (takes)
          [session.delegateQueue addOperationWithBlock:^{
            [(id<NSURLSessionDataDelegate>)d URLSession:session dataTask:(NSURLSessionDataTask *)self didReceiveData:data];
          }];
    } copy] autorelease];
}

/* The delegate wants a download instead of this data task: another task with its number, request and response, which
   has the load from here on. Returns where the body goes; -_finchEndDownload: ends it. */
- (Download *)_finchBecomeDownload
{
    NSURLSession *session = [[_session retain] autorelease];
    NSURLSessionDownloadTask *task = [[[NSURLSessionDownloadTask alloc] _finchInitWithSession:session request:_original identifier:_identifier
                                                                                     download:YES completion:nil] autorelease];
    NSString *path = _downloadPath ?: [NSTemporaryDirectory() stringByAppendingPathComponent:
                                           [NSString stringWithFormat:@"CFNetworkDownload_%@.tmp", [[NSUUID UUID] UUIDString]]];
    /* (an autoreleased buffer: it lasts as long as the load) */
    Download *dl = [[NSMutableData dataWithLength:sizeof(Download)] mutableBytes];
    dl->fd = open([path fileSystemRepresentation], O_WRONLY | O_CREAT | O_TRUNC, 0600);
    dl->expected = -1;
    dl->task = task;
    dl->path = path;
    NSURLSessionTask *t = task;
    @synchronized(self) {
        t->_current = [_current retain];
        t->_response = [_response retain];
        t->_expected = _expected;
        t->_sent = _sent;
        t->_description = [_description copy];
        t->_priority = _priority;
        t->_downloadPath = [_downloadPath copy];
        t->_adopted = [_adopted retain];
        [t->_metricsCollector release];
        t->_metricsCollector = [_metricsCollector retain];
        t->_bytesPerSecond = _bytesPerSecond;
        t->_loadsToFile = t->_everResumed = YES;
        t->_loading = dl;
        t->_transfer = _transfer;
        _transfer = NULL;
    }
    [t _finchReport:dl];
    [session _finchReplaceTask:self with:task];
    /* (as on macOS both are suspended while the delegate hears of it, and the download then goes on by itself) */
    @synchronized(self) {
        if (_state == NSURLSessionTaskStateRunning)
            _state = NSURLSessionTaskStateSuspended;
    }
    id d = [session delegate];
    if ([d respondsToSelector:@selector(URLSession:dataTask:didBecomeDownloadTask:)])
        on_delegate_queue(session, ^(dispatch_semaphore_t done) {
          [(id<NSURLSessionDataDelegate>)d URLSession:session dataTask:(NSURLSessionDataTask *)self didBecomeDownloadTask:task];
          dispatch_semaphore_signal(done);
        });
    @synchronized(t) {
        if (t->_state == NSURLSessionTaskStateSuspended)
            t->_state = NSURLSessionTaskStateRunning;
    }
    [self _finchFinishQuietly];
    return dl;
}

/* This thread's session state for a load: the cookies, credentials and delegate hooks. */
- (void)_finchEnterLoad:(NSURLSessionConfiguration *)configuration hooks:(Hooks *)hooks
{
    current_cookies = _explicitCookies ?: configuration.HTTPShouldSetCookies ? configuration.HTTPCookieStorage : nil;
    [current_cookies retain];
    current_cookies_refused = ![current_cookies _overrideSessionCookieAcceptPolicy] &&
                              configuration.HTTPCookieAcceptPolicy == NSHTTPCookieAcceptPolicyNever;
    current_cookies_set = YES;
    current_credentials = configuration.URLCredentialStorage;
    current_credentials_set = YES;
    current_hsts = [configuration._hstsStorage retain];
    current_alternatives = [configuration._alternativeServicesStorage retain];
    current_hsts_untrusted = configuration._allowsHSTSWithUntrustedRootCertificate;
    current_no_http3 = !configuration._allowsHTTP3;
    current_suppressed = [configuration._suppressedAutoAddedHTTPHeaders retain];
    current_configuration = [configuration retain];
    proxy_forget();
    current_hooks = hooks;
}

- (void)_finchLeaveLoad
{
    [current_cookies release];
    current_cookies = nil;
    current_cookies_set = NO;
    current_cookies_refused = NO;
    current_credentials = nil;
    current_credentials_set = NO;
    [current_hsts release];
    current_hsts = nil;
    [current_alternatives release];
    current_alternatives = nil;
    [current_suppressed release];
    current_suppressed = nil;
    current_no_http3 = NO;
    [current_configuration release];
    current_configuration = nil;
    proxy_forget();
    current_hooks = NULL;
}

/* An http(s) download: its body streamed into a file in the temporary folder (not through the
   cache) and, when the load fails after a successful response with a validator (ETag or
   Last-Modified), resume data in the error to continue it from where it stopped, with a
   Range request (downloadTaskWithResumeData:). A cancel cuts the connection; with
   cancelByProducingResumeData:, the handler gets the resume data too. */
- (void)_finchDownload:(NSURLRequest *)request configuration:(NSURLSessionConfiguration *)configuration
{
    NSDictionary *resume = _resumeInfo;
    NSString *path = resume[@"NSURLSessionResumeInfoLocalPath"], *temporary = resume[@"NSURLSessionResumeInfoTempFileName"];
    if (!path && temporary) /* (a name: never a path that leads elsewhere) */
        path = [NSTemporaryDirectory() stringByAppendingPathComponent:[temporary lastPathComponent]];
    BOOL named = !path && _downloadPath;
    int64_t offset = [resume[@"NSURLSessionResumeBytesReceived"] longLongValue];
    NSString *validator = resume[@"NSURLSessionResumeEntityTag"] ?: resume[@"NSURLSessionResumeServerDownloadDate"];
    struct stat st;
    if (resume && !(path && stat([path fileSystemRepresentation], &st) == 0 && st.st_size >= offset))
        path = nil, offset = 0; /* (the partial file is gone: start again) */
    if (named)
        path = _downloadPath;
    if (!path)
        path = [NSTemporaryDirectory() stringByAppendingPathComponent:
                                           [NSString stringWithFormat:@"CFNetworkDownload_%@.tmp", [[NSUUID UUID] UUIDString]]];
    Download dl = {.fd = open([path fileSystemRepresentation], O_WRONLY | O_CREAT | (named ? O_TRUNC : 0), 0600), .offset = offset, .expected = -1};
    Transfer transfer = {.lock = OS_UNFAIR_LOCK_INIT, .sock = -1, .pool = [_session _finchHTTP2Pool], .http1 = [_session _finchHTTP1Pool],
                           .priority = _priority, .whole = _completion != nil, .connectOnly = _preconnect, .perSecond = _bytesPerSecond};
    if (dl.fd < 0) {
        [self _finchFinishWithResult:nil response:nil
                               error:url_error(NSURLErrorCannotCreateFile, [request URL], @"cannot create file")];
        return;
    }
    if (offset > 0) {
        NSMutableURLRequest *r = [[request mutableCopy] autorelease];
        [r setValue:[NSString stringWithFormat:@"bytes=%lld-", offset] forHTTPHeaderField:@"Range"];
        if (validator)
            [r setValue:validator forHTTPHeaderField:@"If-Range"];
        request = r;
    }
    [self _finchReport:&dl];
    @synchronized(self) {
        _loading = &dl;
        _transfer = &transfer;
    }
    NSURLResponse *response = nil;
    NSError *error = nil;
    Hooks hooks = {0};
    [self _finchHooks:&hooks dataDelegate:NO];
    [self _finchEnterLoad:configuration hooks:&hooks];
    current_metrics_collector = _metricsCollector;
    current_download = &dl;
    current_transfer = &transfer;
    load(request, &response, &error);
    current_transfer = NULL;
    current_download = NULL;
    current_transaction_metrics = nil;
    current_metrics_collector = nil;
    [self _finchLeaveLoad];
    [self _finchEndDownload:&dl to:path request:request response:response error:error transfer:&transfer];
}

/* What the download tells its delegate while its body comes. */
- (void)_finchReport:(Download *)dl
{
    id delegate = [_session delegate];
    NSURLSession *session = [[_session retain] autorelease];
    BOOL reports = !_completion && [delegate respondsToSelector:@selector(URLSession:downloadTask:didWriteData:totalBytesWritten:totalBytesExpectedToWrite:)];
    __block atomic_bool pending = NO;
    __block int64_t reported = dl->offset;
    dl->progress = [[^{
      @synchronized(self) {
          _received = dl->written;
          _expected = dl->expected;
      }
      /* (one report waiting on the delegate queue at a time, with all written by then) */
      if (reports && !atomic_exchange(&pending, YES))
          [session.delegateQueue addOperationWithBlock:^{
            atomic_store(&pending, NO);
            int64_t written, expected;
            @synchronized(self) {
                written = _received;
                expected = _expected;
            }
            if (written == reported)
                return;
            [(id<NSURLSessionDownloadDelegate>)delegate URLSession:session downloadTask:(NSURLSessionDownloadTask *)self
                                                      didWriteData:written - reported
                                                 totalBytesWritten:written
                                         totalBytesExpectedToWrite:expected];
            reported = written;
          }];
    } copy] autorelease];
    if (!_completion && [delegate respondsToSelector:@selector(URLSession:downloadTask:didResumeAtOffset:expectedTotalBytes:)])
        dl->resumed = [[^{
          int64_t at = dl->offset, total = dl->expected;
          [session.delegateQueue addOperationWithBlock:^{
            [(id<NSURLSessionDownloadDelegate>)delegate URLSession:session downloadTask:(NSURLSessionDownloadTask *)self
                                                 didResumeAtOffset:at
                                                expectedTotalBytes:total];
          }];
        } copy] autorelease];
}

/* Resume data, and the requests in it, are keyed archives with this name for the root, as macOS's: WebKit opens them. */
static NSString *const resume_root = @"NSKeyedArchiveRootObjectKey";

static NSData *
resume_archive(id object)
{
    NSKeyedArchiver *archiver = [[[NSKeyedArchiver alloc] initRequiringSecureCoding:YES] autorelease];
    [archiver encodeObject:object forKey:resume_root];
    [archiver finishEncoding];
    return [archiver encodedData];
}

static id
resume_unarchive(NSData *data, Class kind)
{
    NSKeyedUnarchiver *u = [data isKindOfClass:[NSData class]] ? [[[NSKeyedUnarchiver alloc] initForReadingFromData:data error:NULL] autorelease] : nil;
    [u setDecodingFailurePolicy:NSDecodingFailurePolicySetErrorAndReturn];
    id object = [u decodeObjectOfClasses:[NSSet setWithObjects:[NSDictionary class], [NSArray class], [NSString class], [NSNumber class], [NSData class], [NSURL class],
                                                               [NSURLRequest class], nil] forKey:resume_root];
    [u finishDecoding];
    return [object isKindOfClass:kind] ? object : nil;
}

/* The load is over: the file, or resume data. */
- (void)_finchEndDownload:(Download *)dl to:(NSString *)path request:(NSURLRequest *)request response:(NSURLResponse *)response
                    error:(NSError *)error transfer:(Transfer *)transfer
{
    void (^handler)(NSData *) = nil;
    BOOL finished;
    @synchronized(self) {
        _loading = NULL;
        _transfer = NULL;
        handler = [[_resumeHandler retain] autorelease];
        finished = _state == NSURLSessionTaskStateCompleted;
        _received = dl->written;
        _expected = dl->expected;
    }
    if (dl->fd >= 0)
        close(dl->fd);
    NSHTTPURLResponse *got = [dl->response autorelease];
    NSData *resumeData = nil;
    if (error || transfer->cancelled) {
        NSString *etag = [got valueForHTTPHeaderField:@"ETag"], *date = [got valueForHTTPHeaderField:@"Last-Modified"];
        /* (a decoded file's size isn't a place in what the server sends) */
        BOOL coded = [got valueForHTTPHeaderField:@"Content-Encoding"] != nil;
        if (got && !coded && dl->written > 0 && (etag || date) && [[request HTTPMethod] isEqualToString:@"GET"] && (handler || (!finished && !transfer->cancelled))) {
            NSMutableDictionary *info = [NSMutableDictionary dictionary];
            info[@"NSURLSessionResumeInfoVersion"] = @6;
            info[@"NSURLSessionDownloadURL"] = [[_original URL] absoluteString];
            info[@"NSURLSessionResumeBytesReceived"] = @(dl->written);
            if (_downloadPath)
                info[@"NSURLSessionResumeInfoLocalPath"] = path;
            else
                info[@"NSURLSessionResumeInfoTempFileName"] = [path lastPathComponent];
            if (etag)
                info[@"NSURLSessionResumeEntityTag"] = etag;
            if (date)
                info[@"NSURLSessionResumeServerDownloadDate"] = date;
            info[@"NSURLSessionResumeOriginalRequest"] = resume_archive(_original);
            info[@"NSURLSessionResumeCurrentRequest"] = resume_archive(_current ?: _original);
            info[@"NSURLSessionResumeResponse"] = resume_archive(got);
            resumeData = resume_archive(info);
        } else {
            unlink([path fileSystemRepresentation]);
        }
        if (transfer->cancelled)
            error = url_error(NSURLErrorCancelled, [_original URL], @"cancelled");
        if (resumeData) {
            NSMutableDictionary *userInfo = [[[error userInfo] mutableCopy] autorelease];
            userInfo[NSURLSessionDownloadTaskResumeData] = resumeData;
            error = [NSError errorWithDomain:[error domain] code:[error code] userInfo:userInfo];
        }
        if (handler)
            handler(resumeData);
        [self _finchFinishWithResult:nil response:response error:error];
        return;
    }
    if (finished) {
        unlink([path fileSystemRepresentation]);
        return;
    }
    [self _finchFinishWithResult:[NSURL fileURLWithPath:path] response:response error:nil];
}

/* Cut the load's connection or stream, if there is one; it ends with NSURLErrorCancelled. */
- (void)_finchInterruptLoad
{
    @synchronized(self) {
        if (_transfer)
            transfer_cancel(_transfer);
    }
}

- (void)_finchCancelProducingResumeData:(void (^)(NSData *))handler
{
    @synchronized(self) {
        if (_loading && !_resumeHandler) {
            _resumeHandler = [handler copy];
            [self _finchInterruptLoad];
            return;
        }
    }
    [self cancel];
    if (handler)
        handler(nil);
}

- (void)_finchFinishWithResult:(id)result response:(NSURLResponse *)response error:(NSError *)error
{
    @synchronized(self) {
        if (_state == NSURLSessionTaskStateCompleted)
            return;
        _state = NSURLSessionTaskStateCompleted;
        [_taskMetrics release];
        _taskMetrics = [[_metricsCollector metricsForEndDate:[NSDate date] request:_original response:response] retain];
        if (response) {
            [_response release];
            _response = [response retain];
        }
        _error = [error retain];
        if (result && !_loadsToFile)
            _received = [result isKindOfClass:[NSData class]] ? (int64_t)[result length] : [response expectedContentLength];
    }
    void (^completion)(id, NSURLResponse *, NSError *) = [[_completion retain] autorelease];
    NSURLSession *session = [[_session retain] autorelease];
    [session.delegateQueue addOperationWithBlock:^{
      id d = session.delegate;
      if (completion) {
          if ([d respondsToSelector:@selector(URLSession:task:didFinishCollectingMetrics:)])
              [(id<NSURLSessionTaskDelegate>)d URLSession:session task:self didFinishCollectingMetrics:_taskMetrics];
          completion(result, response, error);
      } else {
          if (result && [result isKindOfClass:[NSData class]] && [d respondsToSelector:@selector(URLSession:dataTask:didReceiveData:)])
              [(id<NSURLSessionDataDelegate>)d URLSession:session dataTask:(NSURLSessionDataTask *)self didReceiveData:result];
          if ([d respondsToSelector:@selector(URLSession:task:didFinishCollectingMetrics:)])
              [(id<NSURLSessionTaskDelegate>)d URLSession:session task:self didFinishCollectingMetrics:_taskMetrics];
          if (result && [result isKindOfClass:[NSURL class]] &&
              [d respondsToSelector:@selector(URLSession:downloadTask:didFinishDownloadingToURL:)])
              [(id<NSURLSessionDownloadDelegate>)d URLSession:session downloadTask:(NSURLSessionDownloadTask *)self
                                    didFinishDownloadingToURL:result];
          if ([d respondsToSelector:@selector(URLSession:task:didCompleteWithError:)])
              [(id<NSURLSessionTaskDelegate>)d URLSession:session task:self didCompleteWithError:error];
      }
      if ([result isKindOfClass:[NSURL class]] && !_downloadPath) /* (a file asked for by name stays) */
          [[NSFileManager defaultManager] removeItemAtURL:result error:NULL];
    }];
    [_session release];
    _session = nil;
}

- (void)cancel
{
    [self _finchInterruptLoad];
    [self _finchFinishWithResult:nil response:nil
                           error:url_error(NSURLErrorCancelled, [_original URL], @"cancelled")];
}

- (void)suspend
{
    @synchronized(self) {
        if (_state == NSURLSessionTaskStateRunning)
            _paused = YES;
    }
}

/* For the socket tasks (NSURLSessionSockets.m). */
- (NSURLSession *)_finchSession { return _session; }

- (void)_finchSetResponse:(NSURLResponse *)response
{
    @synchronized(self) {
        [_response autorelease];
        _response = [response retain];
    }
}

- (BOOL)_finchStartRunning
{
    @synchronized(self) {
        if (_paused) {
            _paused = NO;
            return NO;
        }
        if (_state != NSURLSessionTaskStateSuspended)
            return NO;
        _state = NSURLSessionTaskStateRunning;
        _everResumed = YES;
        return YES;
    }
}

- (void)_finchFinishQuietly
{
    @synchronized(self) {
        if (_state == NSURLSessionTaskStateCompleted)
            return;
        _state = NSURLSessionTaskStateCompleted;
    }
    [_session release];
    _session = nil;
}

@end

/* An http(s) connection for a task, its server trust answered by the task's delegate. */
static NSInteger
task_connect(NSURLSessionTask *task, Connection *c, NSURL *url, NSTimeInterval timeout, BOOL raw)
{
    @autoreleasepool {
        Hooks hooks = {0};
        [task _finchHooks:&hooks dataDelegate:NO];
        NSURLSessionConfiguration *configuration = [task _finchSession].configuration;
        [task _finchEnterLoad:configuration hooks:&hooks];
        NSInteger error = conn_open_offering(c, url, proxy_routes(configuration, url, raw),
                                             [[task originalRequest] valueForHTTPHeaderField:@"Proxy-Authorization"], timeout, raw, NO);
        if (!error)
            error = conn_server_trust(c, url);
        [task _finchLeaveLoad];
        if (error)
            conn_close(c);
        return error;
    }
}

NSInteger
_FinchURLTaskConnect(NSURLSessionTask *task, Connection *c, NSURL *url, NSTimeInterval timeout)
{
    return task_connect(task, c, url, timeout, NO);
}

NSInteger
_FinchURLTaskConnectRaw(NSURLSessionTask *task, Connection *c, NSURL *url, NSTimeInterval timeout)
{
    return task_connect(task, c, url, timeout, YES);
}

NSInteger
_FinchURLTaskStartTLS(NSURLSessionTask *task, Connection *c, NSString *host)
{
    @autoreleasepool {
        c->ctx = SSL_CTX_new(TLS_client_method());
        SSL_CTX_set_min_proto_version(c->ctx, TLS1_2_VERSION);
        SSL_CTX_set_verify(c->ctx, SSL_VERIFY_NONE, NULL);
        c->ssl = SSL_new(c->ctx);
        set_server_name(c->ssl, host);
        BIO *bio = BIO_new(fd_bio_method());
        BIO_set_data(bio, (void *)(intptr_t)c->fd);
        BIO_set_init(bio, 1);
        SSL_set_bio(c->ssl, bio, bio);
        if (SSL_connect(c->ssl) != 1)
            return NSURLErrorSecureConnectionFailed;
        Hooks hooks = {0};
        [task _finchHooks:&hooks dataDelegate:NO];
        current_hooks = &hooks;
        NSURLComponents *u = [[NSURLComponents new] autorelease];
        u.scheme = @"https";
        u.host = host;
        NSInteger error = conn_server_trust(c, u.URL);
        current_hooks = NULL;
        return error;
    }
}

@implementation NSURLSessionDataTask
@end
@implementation NSURLSessionUploadTask
- (void)cancelByProducingResumeData:(void (^)(NSData *))completionHandler
{
    [self _finchCancelProducingResumeData:completionHandler];
}
@end
@implementation NSURLSessionDownloadTask
- (void)cancelByProducingResumeData:(void (^)(NSData *))handler
{
    [self _finchCancelProducingResumeData:handler];
}
@end

#pragma mark - NSURLSession

@implementation NSURLSession (WebKitPrivate)

/* By the certificate alone, with no exception the user made. */
+ (void)_strictTrustEvaluate:(NSURLAuthenticationChallenge *)challenge queue:(dispatch_queue_t)queue
           completionHandler:(void (^)(NSURLAuthenticationChallenge *, OSStatus))handler
{
    SecTrustRef trust = challenge.protectionSpace.serverTrust;
    if (trust)
        CFRetain(trust);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        CFErrorRef error = NULL;
        OSStatus status = !trust ? errSecParam : SecTrustEvaluateWithError(trust, &error) ? errSecSuccess : error ? (OSStatus)CFErrorGetCode(error) : errSecNotTrusted;
        if (error)
            CFRelease(error);
        dispatch_async(queue, ^{
            handler(challenge, status);
            if (trust)
                CFRelease(trust);
        });
    });
}

/* (Finch has no app single sign-on to turn off) */
+ (void)_disableAppSSO { }

@end

@implementation NSURLSession {
    NSURLSessionConfiguration *_configuration;
    id<NSURLSessionDelegate> _delegate;
    NSOperationQueue *_queue;
    NSUInteger _nextIdentifier;
    NSString *_description;
    NSHashTable *_tasks; /* (weak) the tasks made, for -getAllTasksWithCompletionHandler: */
    HTTP2Pool *_http2;
    HTTP1Pool *_http1;
    NSMutableDictionary *_trusts;
}

/* The certificates last accepted from an origin, which its responses then carry: a connection used again isn't asked. */
- (void)_finchSetTrust:(SecTrustRef)trust ofOrigin:(NSString *)origin
{
    @synchronized(_trusts) {
        _trusts[origin] = (id)trust;
    }
}
- (SecTrustRef)_finchTrustOfOrigin:(NSString *)origin
{
    @synchronized(_trusts) {
        return (SecTrustRef)[[_trusts[origin] retain] autorelease];
    }
}

- (HTTP2Pool *)_finchHTTP2Pool { return _http2; }
- (HTTP1Pool *)_finchHTTP1Pool { return _http1; }

+ (NSURLSession *)sharedSession
{
    static NSURLSession *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      shared = [[NSURLSession alloc] _finchInitWithConfiguration:[NSURLSessionConfiguration defaultSessionConfiguration]
                                                        delegate:nil queue:nil];
    });
    return shared;
}

+ (NSURLSession *)sessionWithConfiguration:(NSURLSessionConfiguration *)configuration
{
    return [self sessionWithConfiguration:configuration delegate:nil delegateQueue:nil];
}

+ (NSURLSession *)sessionWithConfiguration:(NSURLSessionConfiguration *)configuration delegate:(id<NSURLSessionDelegate>)delegate
                             delegateQueue:(NSOperationQueue *)queue
{
    return [[[self alloc] _finchInitWithConfiguration:configuration delegate:delegate queue:queue] autorelease];
}

- (instancetype)_finchInitWithConfiguration:(NSURLSessionConfiguration *)configuration delegate:(id)delegate queue:(NSOperationQueue *)queue
{
    if ((self = [super init])) {
        _configuration = [configuration copy];
        _delegate = [delegate retain]; /* as Apple's: until invalidated */
        if (queue) {
            _queue = [queue retain];
        } else {
            _queue = [NSOperationQueue new];
            _queue.maxConcurrentOperationCount = 1;
        }
        _nextIdentifier = 1;
        _tasks = [[NSHashTable weakObjectsHashTable] retain];
        _trusts = [NSMutableDictionary new];
        _http2 = http2_pool_create();
        _http1 = http1_pool_create([_configuration HTTPMaximumConnectionsPerHost]);
    }
    return self;
}

- (void)dealloc
{
    [_configuration release];
    [_delegate release];
    [_queue release];
    [_description release];
    [_tasks release];
    [_trusts release];
    if (_http2)
        http2_pool_free(_http2);
    if (_http1)
        http1_pool_free(_http1);
    [super dealloc];
}

- (NSURLSessionConfiguration *)configuration { return [[_configuration copy] autorelease]; }
- (id<NSURLSessionDelegate>)delegate { return _delegate; }
- (NSOperationQueue *)delegateQueue { return _queue; }
- (NSString *)sessionDescription { return _description; }
- (void)setSessionDescription:(NSString *)d
{
    [_description autorelease];
    _description = [d copy];
}

/* The request with the configuration's timeout and extra headers. */
- (NSURLRequest *)_finchPrepare:(NSURLRequest *)request
{
    NSMutableURLRequest *r = [[request mutableCopy] autorelease];
    if ([request timeoutInterval] == 60)
        [r setTimeoutInterval:_configuration.timeoutIntervalForRequest];
    NSDictionary *extra = _configuration.HTTPAdditionalHeaders;
    for (NSString *k in extra)
        if (![r valueForHTTPHeaderField:k])
            [r setValue:[extra[k] description] forHTTPHeaderField:k];
    return r;
}

- (id)_finchTask:(Class)cls request:(NSURLRequest *)request download:(BOOL)download completion:(id)completion
{
    NSUInteger ident;
    @synchronized(self) {
        ident = _nextIdentifier++;
    }
    id task = [[[cls alloc] _finchInitWithSession:self request:[self _finchPrepare:request] identifier:ident download:download
                                       completion:completion] autorelease];
    @synchronized(self) {
        [_tasks addObject:task];
    }
    return task;
}

/* A data task's place is another's: the download it became. */
- (void)_finchReplaceTask:(NSURLSessionTask *)old with:(NSURLSessionTask *)task
{
    @synchronized(self) {
        [_tasks removeObject:old];
        [_tasks addObject:task];
    }
}

- (NSURLSessionDataTask *)dataTaskWithRequest:(NSURLRequest *)request
{
    return [self _finchTask:[NSURLSessionDataTask class] request:request download:NO completion:nil];
}
- (NSURLSessionDataTask *)dataTaskWithURL:(NSURL *)url { return [self dataTaskWithRequest:[NSURLRequest requestWithURL:url]]; }
- (NSURLSessionDataTask *)dataTaskWithRequest:(NSURLRequest *)request
                            completionHandler:(void (^)(NSData *, NSURLResponse *, NSError *))completionHandler
{
    return [self _finchTask:[NSURLSessionDataTask class] request:request download:NO completion:completionHandler];
}
- (NSURLSessionDataTask *)dataTaskWithURL:(NSURL *)url
                        completionHandler:(void (^)(NSData *, NSURLResponse *, NSError *))completionHandler
{
    return [self dataTaskWithRequest:[NSURLRequest requestWithURL:url] completionHandler:completionHandler];
}
- (NSURLSessionDownloadTask *)downloadTaskWithRequest:(NSURLRequest *)request
{
    return [self _finchTask:[NSURLSessionDownloadTask class] request:request download:YES completion:nil];
}
- (NSURLSessionDownloadTask *)downloadTaskWithURL:(NSURL *)url { return [self downloadTaskWithRequest:[NSURLRequest requestWithURL:url]]; }
- (NSURLSessionDownloadTask *)downloadTaskWithRequest:(NSURLRequest *)request
                                    completionHandler:(void (^)(NSURL *, NSURLResponse *, NSError *))completionHandler
{
    return [self _finchTask:[NSURLSessionDownloadTask class] request:request download:YES completion:completionHandler];
}
- (NSURLSessionDownloadTask *)downloadTaskWithURL:(NSURL *)url
                                completionHandler:(void (^)(NSURL *, NSURLResponse *, NSError *))completionHandler
{
    return [self downloadTaskWithRequest:[NSURLRequest requestWithURL:url] completionHandler:completionHandler];
}
/* (resume data from Finch's downloads; anything else gives a task that fails) */
- (NSURLSessionDownloadTask *)downloadTaskWithResumeData:(NSData *)resumeData
                                       completionHandler:(void (^)(NSURL *, NSURLResponse *, NSError *))completionHandler
{
    id info = resumeData ? [NSPropertyListSerialization propertyListWithData:resumeData options:0 format:NULL error:NULL] : nil;
    if ([info isKindOfClass:[NSDictionary class]] && info[@"$archiver"]) {
        /* (WebKit puts the file's path beside the archive's own keys) */
        NSString *path = info[@"NSURLSessionResumeInfoLocalPath"];
        info = [[(NSDictionary *)resume_unarchive(resumeData, [NSDictionary class]) mutableCopy] autorelease];
        if ([path isKindOfClass:[NSString class]])
            info[@"NSURLSessionResumeInfoLocalPath"] = path;
    }
    NSString *url = [info isKindOfClass:[NSDictionary class]] ? info[@"NSURLSessionDownloadURL"] : nil;
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[url isKindOfClass:[NSString class]] ? url : @"finch-invalid-resume-data:"]];
    NSDictionary *headers = [info isKindOfClass:[NSDictionary class]] ? info[@"NSURLSessionResumeOriginalRequestHeaders"] : nil;
    NSURLRequest *original = [info isKindOfClass:[NSDictionary class]] ? resume_unarchive(info[@"NSURLSessionResumeOriginalRequest"], [NSURLRequest class]) : nil;
    if (original)
        r = [[original mutableCopy] autorelease];
    else if ([headers isKindOfClass:[NSDictionary class]])
        [r setAllHTTPHeaderFields:headers];
    NSURLSessionDownloadTask *task = [self _finchTask:[NSURLSessionDownloadTask class] request:r download:YES completion:completionHandler];
    if (url)
        [(NSURLSessionTask *)task _finchSetResumeInfo:info];
    return task;
}
- (NSURLSessionDownloadTask *)downloadTaskWithResumeData:(NSData *)resumeData
{
    return [self downloadTaskWithResumeData:resumeData completionHandler:(id _Nonnull)nil];
}
- (NSURLSessionUploadTask *)uploadTaskWithRequest:(NSURLRequest *)request fromData:(NSData *)bodyData
                                completionHandler:(void (^)(NSData *, NSURLResponse *, NSError *))completionHandler
{
    NSMutableURLRequest *r = [[request mutableCopy] autorelease];
    [r setHTTPBody:bodyData];
    return [self _finchTask:[NSURLSessionUploadTask class] request:r download:NO completion:completionHandler];
}
- (NSURLSessionUploadTask *)uploadTaskWithRequest:(NSURLRequest *)request fromData:(NSData *)bodyData
{
    return [self uploadTaskWithRequest:request fromData:bodyData completionHandler:(id _Nonnull)nil];
}
- (NSURLSessionUploadTask *)uploadTaskWithRequest:(NSURLRequest *)request fromFile:(NSURL *)fileURL
                                completionHandler:(void (^)(NSData *, NSURLResponse *, NSError *))completionHandler
{
    /* (the file goes with the request privately, as Apple's keeps it out of the request's body) */
    NSMutableURLRequest *r = [[request mutableCopy] autorelease];
    if (fileURL)
        [NSURLProtocol setProperty:fileURL forKey:@"_FinchUploadFile" inRequest:r];
    return [self _finchTask:[NSURLSessionUploadTask class] request:r download:NO completion:completionHandler];
}
- (NSURLSessionUploadTask *)uploadTaskWithRequest:(NSURLRequest *)request fromFile:(NSURL *)fileURL
{
    return [self uploadTaskWithRequest:request fromFile:fileURL completionHandler:(id _Nonnull)nil];
}
/* (the request's body stream; Finch doesn't ask the delegate for another) */
- (NSURLSessionUploadTask *)uploadTaskWithStreamedRequest:(NSURLRequest *)request
{
    return [self _finchTask:[NSURLSessionUploadTask class] request:request download:NO completion:nil];
}
/* (Finch's uploads don't make resume data, so any gives a task that fails) */
- (NSURLSessionUploadTask *)uploadTaskWithResumeData:(NSData *)resumeData
                                   completionHandler:(void (^)(NSData *, NSURLResponse *, NSError *))completionHandler
{
    NSURLRequest *r = [NSURLRequest requestWithURL:[NSURL URLWithString:@"finch-invalid-resume-data:"]];
    return [self _finchTask:[NSURLSessionUploadTask class] request:r download:NO completion:completionHandler];
}
- (NSURLSessionUploadTask *)uploadTaskWithResumeData:(NSData *)resumeData
{
    return [self uploadTaskWithResumeData:resumeData completionHandler:(id _Nonnull)nil];
}

- (void)finishTasksAndInvalidate
{
    http2_pool_close(_http2);
    http1_pool_close(_http1);
    id d = _delegate;
    [_queue addOperationWithBlock:^{
      if ([d respondsToSelector:@selector(URLSession:didBecomeInvalidWithError:)])
          [d URLSession:self didBecomeInvalidWithError:nil];
    }];
}

- (void)invalidateAndCancel
{
    for (NSURLSessionTask *t in [self _finchLiveTasks:NO])
        [t cancel];
    [self finishTasksAndInvalidate];
}

/* The tasks not yet completed, in the order they were made (as Apple's lists them: only
   those that were ever resumed). */
- (NSArray *)_finchLiveTasks:(BOOL)resumedOnly
{
    NSArray *all;
    @synchronized(self) {
        all = [_tasks allObjects];
    }
    NSMutableArray *live = [NSMutableArray array];
    for (NSURLSessionTask *t in all)
        if ([t state] != NSURLSessionTaskStateCompleted && (!resumedOnly || [t _finchEverResumed]))
            [live addObject:t];
    [live sortUsingComparator:^NSComparisonResult(NSURLSessionTask *a, NSURLSessionTask *b) {
      return a.taskIdentifier < b.taskIdentifier ? NSOrderedAscending : a.taskIdentifier > b.taskIdentifier ? NSOrderedDescending : NSOrderedSame;
    }];
    return live;
}

- (void)getTasksWithCompletionHandler:(void (^)(NSArray<NSURLSessionDataTask *> *, NSArray<NSURLSessionUploadTask *> *,
                                          NSArray<NSURLSessionDownloadTask *> *))completionHandler
{
    NSArray *live = [self _finchLiveTasks:YES];
    NSMutableArray *data = [NSMutableArray array], *uploads = [NSMutableArray array], *downloads = [NSMutableArray array];
    for (NSURLSessionTask *t in live) {
        if ([t isKindOfClass:[NSURLSessionUploadTask class]]) [uploads addObject:t];
        else if ([t isKindOfClass:[NSURLSessionDataTask class]]) [data addObject:t];
        else if ([t isKindOfClass:[NSURLSessionDownloadTask class]]) [downloads addObject:t];
    }
    completionHandler = [[completionHandler copy] autorelease];
    [_queue addOperationWithBlock:^{ completionHandler(data, uploads, downloads); }];
}
- (void)resetWithCompletionHandler:(void (^)(void))completionHandler { [_queue addOperationWithBlock:completionHandler]; }
- (void)flushWithCompletionHandler:(void (^)(void))completionHandler { [_queue addOperationWithBlock:completionHandler]; }
- (void)getAllTasksWithCompletionHandler:(void (^)(NSArray<__kindof NSURLSessionTask *> *))completionHandler
{
    NSArray *live = [self _finchLiveTasks:YES];
    completionHandler = [[completionHandler copy] autorelease];
    [_queue addOperationWithBlock:^{ completionHandler(live); }];
}

@end
