/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Old methods the headers still declare: NSString's in the default C string encoding,
 * NSFileManager's and NSData's from before NSError, NSURL's resource data, the run
 * loop's ordered performs and ports, and what scripting asks of every object.
 *
 * They behave as Apple's where that was measured (tests: foundation-old-test); the quirks
 * kept on purpose are said at each.
 */
#import <Foundation/Foundation.h>
#import <Foundation/NSURLHandle.h>
#include <objc/runtime.h>
#include <sys/stat.h>
#include <sys/xattr.h>
#include "Foundation_Finch.h"

#pragma clang diagnostic ignored "-Wdeprecated-declarations"
#pragma clang diagnostic ignored "-Wdeprecated-implementations"

#pragma mark - Strings in the default C string encoding

static NSStringEncoding
c_encoding(void)
{
    return [NSString defaultCStringEncoding];
}

static NSData *
c_string(NSString *s, BOOL lossy)
{
    return [s dataUsingEncoding:c_encoding() allowLossyConversion:lossy];
}

static void
conversion_failed(NSString *s)
{
    [NSException raise:NSCharacterConversionException format:@"Conversion to cString failed for string \"%@\"", s];
}

/* A file's text: UTF-16 or UTF-8 by its byte-order mark, else the default encoding. */
static NSString *
old_contents(NSData *d)
{
    if (!d) return nil;
    const unsigned char *b = [d bytes];
    NSUInteger n = [d length];
    if (n >= 2 && ((b[0] == 0xFF && b[1] == 0xFE) || (b[0] == 0xFE && b[1] == 0xFF)))
        return [[[NSString alloc] initWithData:d encoding:NSUnicodeStringEncoding] autorelease];
    if (n >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF)
        return [[[NSString alloc] initWithBytes:b + 3 length:n - 3 encoding:NSUTF8StringEncoding] autorelease];
    return [[[NSString alloc] initWithData:d encoding:c_encoding()] autorelease];
}

@implementation NSString (FinchOldMethods)

- (const char *)cString
{
    NSMutableData *d = [[c_string(self, NO) mutableCopy] autorelease];
    if (!d) FinchRaise(NSCharacterConversionException, "Conversion to encoding %lu failed", (unsigned long)c_encoding());
    [d appendBytes:"" length:1];
    return [d bytes];
}

- (const char *)lossyCString
{
    NSMutableData *d = [[c_string(self, YES) mutableCopy] autorelease];
    [d appendBytes:"" length:1];
    return [d bytes];
}

- (NSUInteger)cStringLength { return [c_string(self, NO) length]; }

/* (as Apple's: raises where it doesn't fit, and the length leaves out the final zero) */
- (void)getCString:(char *)bytes maxLength:(NSUInteger)maxLength range:(NSRange)aRange remainingRange:(NSRangePointer)leftoverRange
{
    NSUInteger length = [self length];
    if (aRange.location > length) aRange.location = length;
    if (aRange.length > length - aRange.location) aRange.length = length - aRange.location;
    NSData *d = c_string([self substringWithRange:aRange], NO);
    if (!d || [d length] > maxLength) conversion_failed(self);
    [d getBytes:bytes length:[d length]];
    bytes[[d length]] = 0;
    if (leftoverRange) *leftoverRange = NSMakeRange(NSMaxRange(aRange), 0);
}

- (void)getCString:(char *)bytes maxLength:(NSUInteger)maxLength
{
    [self getCString:bytes maxLength:maxLength range:NSMakeRange(0, [self length]) remainingRange:NULL];
}

- (void)getCString:(char *)bytes { [self getCString:bytes maxLength:NSIntegerMax]; }

- (id)initWithCString:(const char *)bytes length:(NSUInteger)length
{
    return [self initWithBytes:bytes ? bytes : "" length:length encoding:c_encoding()];
}

- (id)initWithCString:(const char *)bytes { return [self initWithCString:bytes encoding:c_encoding()]; }

- (id)initWithCStringNoCopy:(char *)bytes length:(NSUInteger)length freeWhenDone:(BOOL)freeBuffer
{
    return [self initWithBytesNoCopy:bytes length:length encoding:c_encoding() freeWhenDone:freeBuffer];
}

+ (id)stringWithCString:(const char *)bytes
{
    if (!bytes) FinchRaise(NSInvalidArgumentException, "*** +[NSString stringWithCString:]: NULL cString");
    return [[[self alloc] initWithCString:bytes] autorelease];
}

+ (id)stringWithCString:(const char *)bytes length:(NSUInteger)length
{
    return [[[self alloc] initWithCString:bytes length:length] autorelease];
}

- (id)initWithContentsOfFile:(NSString *)path
{
    NSString *s = path ? old_contents([NSData dataWithContentsOfFile:path]) : nil;
    if (!s) {
        [self release];
        return nil;
    }
    return [self initWithString:s];
}

- (id)initWithContentsOfURL:(NSURL *)url
{
    NSString *s = url ? old_contents([NSData dataWithContentsOfURL:url]) : nil;
    if (!s) {
        [self release];
        return nil;
    }
    return [self initWithString:s];
}

+ (id)stringWithContentsOfFile:(NSString *)path { return [[[self alloc] initWithContentsOfFile:path] autorelease]; }
+ (id)stringWithContentsOfURL:(NSURL *)url { return [[[self alloc] initWithContentsOfURL:url] autorelease]; }

/* In the default encoding if it holds the text, else UTF-16; the file says which. */
- (BOOL)writeToFile:(NSString *)path atomically:(BOOL)useAuxiliaryFile
{
    NSStringEncoding encoding = c_encoding();
    if (![self canBeConvertedToEncoding:encoding]) encoding = NSUnicodeStringEncoding;
    if (!path || ![self writeToFile:path atomically:useAuxiliaryFile encoding:encoding error:NULL]) return NO;
    CFStringEncoding cf = CFStringConvertNSStringEncodingToEncoding(encoding);
    NSString *tag = [NSString stringWithFormat:@"%@;%u", [(NSString *)CFStringConvertEncodingToIANACharSetName(cf) lowercaseString], (unsigned)cf];
    const char *value = [tag UTF8String];
    setxattr([path fileSystemRepresentation], "com.apple.TextEncoding", value, strlen(value), 0, 0);
    return YES;
}

- (BOOL)writeToURL:(NSURL *)url atomically:(BOOL)atomically
{
    return [url isFileURL] && [self writeToFile:[url path] atomically:atomically];
}

@end

#pragma mark - Files and data

@implementation NSFileManager (FinchOldMethods)

- (NSDictionary *)fileAttributesAtPath:(NSString *)path traverseLink:(BOOL)yorn
{
    if (!path) return nil;
    struct stat st;
    if (yorn && stat([path fileSystemRepresentation], &st) < 0) return nil;
    return [self attributesOfItemAtPath:yorn ? [path stringByResolvingSymlinksInPath] : path error:NULL];
}

- (BOOL)changeFileAttributes:(NSDictionary *)attributes atPath:(NSString *)path
{
    return path && [self setAttributes:attributes ? attributes : @{} ofItemAtPath:path error:NULL];
}

- (NSArray *)directoryContentsAtPath:(NSString *)path { return path ? [self contentsOfDirectoryAtPath:path error:NULL] : nil; }
- (NSDictionary *)fileSystemAttributesAtPath:(NSString *)path { return path ? [self attributesOfFileSystemForPath:path error:NULL] : nil; }
- (NSString *)pathContentOfSymbolicLinkAtPath:(NSString *)path { return path ? [self destinationOfSymbolicLinkAtPath:path error:NULL] : nil; }

- (BOOL)createSymbolicLinkAtPath:(NSString *)path pathContent:(NSString *)otherpath
{
    return path && symlink(otherpath ? [otherpath fileSystemRepresentation] : "", [path fileSystemRepresentation]) == 0;
}

- (BOOL)createDirectoryAtPath:(NSString *)path attributes:(NSDictionary *)attributes
{
    return path && [self createDirectoryAtPath:path withIntermediateDirectories:NO attributes:attributes error:NULL];
}

@end

@implementation NSData (FinchOldMethods)

- (void)getBytes:(void *)buffer { [self getBytes:buffer length:[self length]]; }

+ (id)dataWithContentsOfMappedFile:(NSString *)path { return [[[self alloc] initWithContentsOfMappedFile:path] autorelease]; }
- (id)initWithContentsOfMappedFile:(NSString *)path { return [self initWithContentsOfFile:path options:NSDataReadingMappedAlways error:NULL]; }

/* (as Apple's, unlike the newer initializer: what isn't base64 is skipped, and the text
   ends at its padding) */
- (id)initWithBase64Encoding:(NSString *)base64String
{
    if (!base64String) FinchRaise(NSInvalidArgumentException, "*** -[%s initWithBase64Encoding:]: nil string argument", object_getClassName(self));
    NSMutableString *digits = [NSMutableString string];
    NSUInteger padding = 0;
    for (NSUInteger i = 0; i < [base64String length]; i++) {
        unichar c = [base64String characterAtIndex:i];
        if (c == '=') padding++;
        else if (padding) break;
        else if (c < 128 && (isalnum(c) || c == '+' || c == '/')) [digits appendFormat:@"%C", c];
    }
    while ([digits length] % 4 && padding--) [digits appendString:@"="];
    return [self initWithBase64EncodedString:digits options:0];
}

- (NSString *)base64Encoding { return [self base64EncodedStringWithOptions:0]; }

@end

@implementation NSArray (FinchOldMethods)

- (void)getObjects:(id __unsafe_unretained [])objects { [self getObjects:objects range:NSMakeRange(0, [self count])]; }

@end

NSObject *
NXReadNSObjectFromCoder(NSCoder *decoder)
{
    return [decoder decodeNXObject];
}

#pragma mark - Resources of URLs

@implementation NSURL (FinchOldMethods)

- (NSURLHandle *)URLHandleUsingCache:(BOOL)shouldUseCache
{
    if (shouldUseCache) return [NSURLHandle cachedHandleForURL:self];
    return [[[[NSURLHandle URLHandleClassForURL:self] alloc] initWithURL:self cached:NO] autorelease];
}

- (NSData *)resourceDataUsingCache:(BOOL)shouldUseCache { return [NSData dataWithContentsOfURL:self]; }

/* (a file's properties were never kept: as Apple's, setting one succeeds and leaves nothing) */
- (id)propertyForKey:(NSString *)propertyKey { return nil; }
- (BOOL)setProperty:(id)property forKey:(NSString *)propertyKey { return [self isFileURL]; }
- (BOOL)setResourceData:(NSData *)data { return data && [self isFileURL] && [data writeToURL:self atomically:YES]; }

@end

@implementation NSURLSessionConfiguration (FinchOldMethods)

+ (NSURLSessionConfiguration *)backgroundSessionConfiguration:(NSString *)identifier
{
    return [self backgroundSessionConfigurationWithIdentifier:identifier];
}

@end

@implementation NSUserDefaults (FinchOldMethods)

- (NSArray *)persistentDomainNames
{
    CFArrayRef names = CFPreferencesCopyApplicationList(kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    NSMutableArray *all = [NSMutableArray array];
    for (NSString *name in (NSArray *)names)
        [all addObject:[name isEqual:(id)kCFPreferencesAnyApplication] ? NSGlobalDomain : name];
    if (names) CFRelease(names);
    if (![all containsObject:NSGlobalDomain]) [all addObject:NSGlobalDomain];
    return all;
}

@end

#pragma mark - Run loops

/* An ordered perform is an observer that fires once, as the loop starts a pass: a mode with
   nothing to wait for doesn't run, and so performs nothing, as Apple's. */
@interface NSFinchPerform : NSObject {
@public
    NSMutableArray *_list;
    CFRunLoopObserverRef _observer;
    id _target, _argument;
    SEL _selector;
}
@end

@implementation NSFinchPerform

- (void)dealloc
{
    [_target release];
    [_argument release];
    if (_observer) CFRelease(_observer);
    [super dealloc];
}

- (void)end
{
    [[self retain] autorelease];
    if (_observer) CFRunLoopObserverInvalidate(_observer);
    @synchronized(_list) {
        [_list removeObjectIdenticalTo:self];
    }
}

@end

static char performs_key;

static NSMutableArray *
performs_of(NSRunLoop *loop)
{
    @synchronized(loop) {
        NSMutableArray *list = objc_getAssociatedObject(loop, &performs_key);
        if (!list) {
            list = [NSMutableArray array];
            objc_setAssociatedObject(loop, &performs_key, list, OBJC_ASSOCIATION_RETAIN);
        }
        return list;
    }
}

static void
cancel_performs(NSRunLoop *loop, BOOL (^which)(NSFinchPerform *))
{
    NSMutableArray *list = performs_of(loop);
    NSArray *all;
    @synchronized(list) {
        all = [[list copy] autorelease];
    }
    for (NSFinchPerform *p in all)
        if (which(p)) [p end];
}

@implementation NSRunLoop (FinchOldMethods)

- (void)performSelector:(SEL)aSelector target:(id)target argument:(id)arg order:(NSUInteger)order modes:(NSArray<NSRunLoopMode> *)modes
{
    if (!target || ![modes count]) return;
    NSMutableArray *list = performs_of(self);
    NSFinchPerform *p = [[[NSFinchPerform alloc] init] autorelease];
    p->_list = list;
    p->_target = [target retain];
    p->_argument = [arg retain];
    p->_selector = aSelector;
    /* (the block doesn't own the perform: the list does until it has run or is cancelled) */
    __block NSFinchPerform *unowned = p;
    p->_observer = CFRunLoopObserverCreateWithHandler(NULL, kCFRunLoopBeforeTimers, false, (CFIndex)MIN(order, (NSUInteger)NSIntegerMax),
        ^(CFRunLoopObserverRef observer, CFRunLoopActivity activity) {
            NSFinchPerform *q = [[unowned retain] autorelease];
            [q end];
            [q->_target performSelector:q->_selector withObject:q->_argument];
        });
    @synchronized(list) {
        [list addObject:p];
    }
    for (NSRunLoopMode mode in modes) CFRunLoopAddObserver([self getCFRunLoop], p->_observer, (CFStringRef)mode);
    /* (a loop that is waiting isn't woken for it, as Apple's isn't) */
}

- (void)cancelPerformSelector:(SEL)aSelector target:(id)target argument:(id)arg
{
    cancel_performs(self, ^BOOL(NSFinchPerform *p) {
        return p->_target == target && sel_isEqual(p->_selector, aSelector) && (p->_argument == arg || [p->_argument isEqual:arg]);
    });
}

- (void)cancelPerformSelectorsWithTarget:(id)target
{
    cancel_performs(self, ^BOOL(NSFinchPerform *p) { return p->_target == target; });
}

- (void)addPort:(NSPort *)aPort forMode:(NSRunLoopMode)mode { [aPort scheduleInRunLoop:self forMode:mode]; }
- (void)removePort:(NSPort *)aPort forMode:(NSRunLoopMode)mode { [aPort removeFromRunLoop:self forMode:mode]; }
- (void)configureAsServer { }

@end

#pragma mark - Scripting

@implementation NSObject (NSScripting)

/* What the object's class description declares; without one, nothing. */
- (NSDictionary *)scriptingProperties
{
    NSMutableDictionary *all = [NSMutableDictionary dictionary];
    for (NSString *key in [[self attributeKeys] arrayByAddingObjectsFromArray:[self toOneRelationshipKeys] ?: @[]]) {
        if ([key isEqualToString:@"scriptingProperties"]) continue;
        all[key] = [self valueForKey:key] ?: [NSNull null];
    }
    return all;
}

- (void)setScriptingProperties:(NSDictionary *)properties
{
    for (NSString *key in properties) [self setValue:[self coerceValue:properties[key] forKey:key] forKey:key];
}

- (id)scriptingValueForSpecifier:(NSScriptObjectSpecifier *)objectSpecifier
{
    if (!objectSpecifier) return nil;
    if (![[self classDescription] isKindOfClass:[NSScriptClassDescription class]]) {
        [objectSpecifier setEvaluationErrorNumber:NSUnknownKeySpecifierError];
        return nil;
    }
    return [objectSpecifier objectsByEvaluatingWithContainers:self];
}

/* (as Apple's: a class without a description of its contents is given the contents as the
   object itself) */
- (id)newScriptingObjectOfClass:(Class)objectClass forValueForKey:(NSString *)key withContentsValue:(id)contentsValue
                     properties:(NSDictionary *)properties
{
    id o = nil;
    if (contentsValue) {
        NSClassDescription *d = [NSClassDescription classDescriptionForClass:objectClass];
        NSString *contents = [d isKindOfClass:[NSScriptClassDescription class]] ? [(NSScriptClassDescription *)d defaultSubcontainerAttributeKey] : nil;
        if (contents) {
            o = [[objectClass alloc] init];
            [o setValue:contentsValue forKey:contents];
        } else {
            o = [contentsValue retain];
        }
    } else {
        o = [[objectClass alloc] init];
        if (!o) NSLog(@"The %@ class returned nil when sent +alloc/-init.", objectClass);
    }
    [o setScriptingProperties:properties ? properties : @{}];
    return o;
}

- (id)copyScriptingValue:(id)value forKey:(NSString *)key withProperties:(NSDictionary *)properties
{
    if ([value isKindOfClass:[NSArray class]]) {
        NSMutableArray *all = [[NSMutableArray alloc] init];
        for (id one in value) {
            id c = [self copyScriptingValue:one forKey:key withProperties:properties];
            if (!c) {
                [all release];
                return nil;
            }
            [all addObject:c];
            [c release];
        }
        return all;
    }
    if (![value respondsToSelector:@selector(copyWithZone:)]) return nil;
    id c = [value copy];
    [c setScriptingProperties:properties ? properties : @{}];
    return c;
}

@end
