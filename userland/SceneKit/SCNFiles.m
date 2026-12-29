/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SceneKit: scenes in files. .scn is a keyed archive of a scene, .scnz the same as a raw deflate stream. What is read may come
 * from anywhere: only SceneKit's own classes and plain values are decoded, a stream can't grow without end, and a scene that
 * refers to itself is loaded once. Formats that macOS reads through ModelIO give an error.
 */
#import "SCN_Finch.h"
#include <zlib.h>

#pragma clang diagnostic ignored "-Wobjc-protocol-method-implementation"    /* (the classes themselves are in other files) */
#pragma clang diagnostic ignored "-Wobjc-designated-initializers"           /* (a node reads itself through -init) */

NSString * const SCNSceneSourceAssetContributorsKey = @"contributors";
NSString * const SCNSceneSourceAssetCreatedDateKey = @"created";
NSString * const SCNSceneSourceAssetModifiedDateKey = @"modified";
NSString * const SCNSceneSourceAssetUpAxisKey = @"up_axis";
NSString * const SCNSceneSourceAssetUnitKey = @"unit";
NSString * const SCNSceneSourceAssetAuthoringToolKey = @"authoring_tool";
NSString * const SCNSceneSourceAssetAuthorKey = @"author";
NSString * const SCNSceneSourceAssetUnitNameKey = @"unitName";
NSString * const SCNSceneSourceAssetUnitMeterKey = @"unitMeter";
NSString * const SCNSceneSourceCreateNormalsIfAbsentKey = @"kSceneSourceCreateNormalsIfAbsent";
NSString * const SCNSceneSourceCheckConsistencyKey = @"kSceneSourceCheckConsistency";
NSString * const SCNSceneSourceFlattenSceneKey = @"kSceneSourceFlattenScene";
NSString * const SCNSceneSourceUseSafeModeKey = @"kSceneSourceUseSafeMode";
NSString * const SCNSceneSourceAssetDirectoryURLsKey = @"kSceneSourceAssetDirectoryURLs";
NSString * const SCNSceneSourceOverrideAssetURLsKey = @"kSceneSourceOverrideAssetURLs";
NSString * const SCNSceneSourceStrictConformanceKey = @"kSceneSourceStrictConformanceKey";
NSString * const SCNSceneSourceConvertUnitsToMetersKey = @"kSceneSourceConvertToUnit";
NSString * const SCNSceneSourceConvertToYUpKey = @"kSceneSourceConvertToYUpIfNeeded";
NSString * const SCNSceneSourceAnimationImportPolicyKey = @"kSceneSourceAnimationLoadingMode";
NSString * const SCNSceneSourceLoadingOptionPreserveOriginalTopology = @"kSceneSourcePreserveOriginalTopology";
NSString * const SCNSceneSourceAnimationImportPolicyPlay = @"playOnce";
NSString * const SCNSceneSourceAnimationImportPolicyPlayRepeatedly = @"playRepeatedly";
NSString * const SCNSceneSourceAnimationImportPolicyDoNotPlay = @"keepSeparate";
NSString * const SCNSceneSourceAnimationImportPolicyPlayUsingSceneTimeBase = @"playUsingSceneTime";
NSString * const SCNDetailedErrorsKey = @"SCNDetailedErrorsKey";
NSString * const SCNConsistencyElementIDErrorKey = @"SCNConsistencyElementIDErrorKey";
NSString * const SCNConsistencyElementTypeErrorKey = @"SCNConsistencyElementTypeErrorKey";
NSString * const SCNConsistencyLineNumberErrorKey = @"SCNConsistencyLineNumberErrorKey";

#pragma mark - Errors

/* (the document's name as macOS has it in this text) */
static NSError *Unopened(NSURL *url, NSInteger code, NSString *why)
{
    NSMutableDictionary *info = [NSMutableDictionary new];
    info[NSLocalizedDescriptionKey] = url ? [NSString stringWithFormat:@"The document “%@” could not be opened.", url.lastPathComponent] : @"Could not load the scene";
    info[NSURLErrorKey] = url;
    info[NSLocalizedRecoverySuggestionErrorKey] = why;
    return [NSError errorWithDomain:NSCocoaErrorDomain code:code userInfo:info];
}

#pragma mark - Archives

/* (its name stands in what it writes, as macOS's does) */
@interface SCNKeyedArchiver : NSKeyedArchiver @end
@implementation SCNKeyedArchiver @end

static id Unarchived(NSData *data, NSSet<Class> *classes)
{
    id root = nil;
    @try {
        NSKeyedUnarchiver *from = [[NSKeyedUnarchiver alloc] initForReadingFromData:data error:NULL];
        from.requiresSecureCoding = YES;
        from.decodingFailurePolicy = NSDecodingFailurePolicySetErrorAndReturn;
        root = [from decodeObjectOfClasses:classes forKey:NSKeyedArchiveRootObjectKey];
        if (from.error) root = nil;
        [from finishDecoding];
    } @catch (NSException *e) { root = nil; }
    return root;
}
static SCNScene *SceneOf(NSData *data)
{
    id root = Unarchived(data, [NSSet setWithObjects:SCNScene.class, SCNNode.class, nil]);
    if ([root isKindOfClass:SCNScene.class]) return root;
    if (![root isKindOfClass:SCNNode.class]) return nil;        /* (strings and numbers pass every list of classes) */
    SCNScene *scene = [SCNScene scene];
    [scene.rootNode addChildNode:root];
    return scene;
}
static BOOL IsArchive(NSData *data) { return data.length > 8 && !memcmp(data.bytes, "bplist", 6); }

/* A raw deflate stream; nil for one that is damaged, or that grows past what a scene can need. */
static NSData *Inflated(NSData *data)
{
    static const size_t most = 1ul << 30, piece = 1 << 16;
    if (!data.length || data.length > most) return nil;
    z_stream z = { .next_in = (Bytef *)data.bytes, .avail_in = (uInt)data.length };
    if (inflateInit2(&z, -MAX_WBITS) != Z_OK) return nil;
    NSMutableData *out = [NSMutableData new], *buffer = [NSMutableData dataWithLength:piece];
    int state = Z_OK;
    while (state == Z_OK && out.length <= most) {
        z.next_out = buffer.mutableBytes;
        z.avail_out = (uInt)piece;
        state = inflate(&z, Z_NO_FLUSH);
        if (state == Z_OK && z.avail_out == piece && !z.avail_in) break;       /* it stops in the middle */
        [out appendBytes:buffer.bytes length:piece - z.avail_out];
    }
    inflateEnd(&z);
    return state == Z_STREAM_END && out.length <= most ? out : nil;
}

#pragma mark - Reading

@implementation SCNSceneSource {
    NSDictionary *_options;
    FSCNCollada *_collada;
    BOOL _parsed;
}
@synthesize url = _url, data = _data;
+ (instancetype)sceneSourceWithURL:(NSURL *)url options:(NSDictionary *)options { return [[self alloc] initWithURL:url options:options]; }
+ (instancetype)sceneSourceWithData:(NSData *)data options:(NSDictionary *)options { return [[self alloc] initWithData:data options:options]; }
- (instancetype)initWithURL:(NSURL *)url options:(NSDictionary *)options
{
    if (!url || !(self = [super init])) return nil;
    _url = [url copy];
    _options = [options copy];
    return self;
}
- (instancetype)initWithData:(NSData *)data options:(NSDictionary *)options
{
    if (!data || !(self = [super init])) return nil;
    _data = [data copy];
    _options = [options copy];
    return self;
}
- (NSString *)description
{
    return _url ? [NSString stringWithFormat:@"<%@: %p | URL='%@'>", self.class, self, _url] : [NSString stringWithFormat:@"<%@: %p | data=%lu bytes>", self.class, self, (unsigned long)_data.length];
}
/* The file's bytes, as they are. */
- (NSData *)_finchBytes:(NSError **)error
{
    if (_data) return _data;
    NSError *unread = nil;
    NSData *data = [NSData dataWithContentsOfURL:_url options:NSDataReadingMappedIfSafe error:&unread];
    if (data) return data;
    NSMutableDictionary *info = [unread.userInfo mutableCopy] ?: [NSMutableDictionary new];
    info[NSURLErrorKey] = _url;
    if (error) *error = [NSError errorWithDomain:unread.domain ?: NSCocoaErrorDomain code:unread ? unread.code : NSFileReadUnknownError userInfo:info];
    return nil;
}
/* The COLLADA file that this is; nil if it isn't one. It is parsed once, for its scenes, properties and entries. */
- (FSCNCollada *)_finchCollada
{
    @synchronized (self) {
        if (_parsed) return _collada;
        NSData *data = _url && ![_url.pathExtension.lowercaseString isEqualToString:@"dae"] ? nil : [self _finchBytes:NULL];
        if (data && !IsArchive(data)) _collada = [[FSCNCollada alloc] initWithData:data url:_url options:nil];
        _parsed = data != nil;
        return _collada;
    }
}
- (SCNScene *)_finchScene:(NSDictionary *)options error:(NSError **)error
{
    NSString *kind = _url.pathExtension.lowercaseString;
    BOOL packed = [kind isEqualToString:@"scnz"];
    NSData *data = [self _finchBytes:error];
    if (!data) return nil;
    if (_url ? [kind isEqualToString:@"dae"] : !IsArchive(data)) {
        FSCNCollada *file = self._finchCollada;
        if (!file) {
            *error = Unopened(_url, NSFileReadNoSuchFileError, @"The file isn't a COLLADA document that SceneKit can read.");
            return nil;
        }
        SCNScene *scene;
        @synchronized (file) { scene = [file sceneWithOptions:options]; }
        if (!scene) *error = Unopened(_url, NSFileReadCorruptFileError, @"The file has no scene.");
        return scene;
    }
    if (packed) data = Inflated(data);
    else if (_url && ![kind isEqualToString:@"scn"]) {
        *error = Unopened(_url, IsArchive(data) ? NSFileReadCorruptFileError : NSCoderReadCorruptError, @"SceneKit can't read files of this kind.");
        return nil;
    }
    SCNScene *scene = IsArchive(data) ? SceneOf(data) : nil;
    if (!scene) *error = _url ? Unopened(_url, data.length || packed ? NSFileReadCorruptFileError : NSCoderReadCorruptError, IsArchive(data) ? nil : @"Unknown or missing file") : Unopened(nil, NSFileReadNoSuchFileError, @"The data isn't a scene that SceneKit can read.");
    return scene;
}
- (SCNScene *)sceneWithOptions:(NSDictionary *)options error:(NSError **)error
{
    NSError *own = nil;
    SCNScene *scene = [self _finchScene:options error:&own];
    if (error) *error = scene ? nil : own;
    return scene;
}
- (SCNScene *)sceneWithOptions:(NSDictionary *)options statusHandler:(SCNSceneSourceStatusHandler)handler
{
    NSError *error = nil;
    __block BOOL stop = NO;
    BOOL told = handler && (_url ? [_url.pathExtension.lowercaseString isEqualToString:@"dae"] : !IsArchive(_data));
    void (^tell)(float, SCNSceneSourceStatus) = ^(float progress, SCNSceneSourceStatus status) { if (told && !stop) handler(progress, status, nil, &stop); };
    tell(0, SCNSceneSourceStatusParsing);
    tell(0, SCNSceneSourceStatusParsing);
    if (stop) return nil;
    SCNScene *scene = [self _finchScene:options error:&error];
    if (!scene) {
        if (handler) handler(told ? 0 : 1, SCNSceneSourceStatusError, error, &stop);
        return nil;
    }
    tell(.5, SCNSceneSourceStatusProcessing);
    tell(.7f, SCNSceneSourceStatusProcessing);
    tell(1, SCNSceneSourceStatusComplete);
    return stop ? nil : scene;
}
/* (an archive of a scene has no asset and no library: macOS finds nothing there either) */
- (id)propertyForKey:(NSString *)key { return key ? [self._finchCollada propertyForKey:key] : nil; }
- (id)entryWithIdentifier:(NSString *)uid withClass:(Class)entryClass
{
    FSCNCollada *file = uid ? self._finchCollada : nil;
    @synchronized (file) { return [file entry:uid of:entryClass]; }
}
- (NSArray<NSString *> *)identifiersOfEntriesWithClass:(Class)entryClass
{
    FSCNCollada *file = self._finchCollada;
    @synchronized (file) { return [file identifiersOf:entryClass] ?: @[]; }
}
- (NSArray *)entriesPassingTest:(BOOL (NS_NOESCAPE ^)(id, NSString *, BOOL *))predicate
{
    FSCNCollada *file = self._finchCollada;
    @synchronized (file) { return [file entriesPassing:predicate] ?: @[]; }
}
@end

#pragma mark - Scenes

@implementation SCNScene (FinchFiles)
+ (instancetype)sceneWithURL:(NSURL *)url options:(NSDictionary *)options error:(NSError **)error { return [[SCNSceneSource sceneSourceWithURL:url options:options] sceneWithOptions:nil error:error]; }
+ (instancetype)sceneNamed:(NSString *)name { return [self sceneNamed:name inDirectory:nil options:nil]; }
+ (instancetype)sceneNamed:(NSString *)name inDirectory:(NSString *)directory options:(NSDictionary *)options
{
    if (!name.length) return nil;
    NSURL *url = [NSBundle.mainBundle URLForResource:name.stringByDeletingPathExtension withExtension:name.pathExtension subdirectory:directory];
    return url ? [self sceneWithURL:url options:options error:NULL] : nil;
}
- (BOOL)writeToURL:(NSURL *)url options:(NSDictionary *)options delegate:(id<SCNSceneExportDelegate>)delegate progressHandler:(SCNSceneExportProgressHandler)handler
{
    NSError *error = nil;
    NSString *kind = url.pathExtension.lowercaseString;
    BOOL packed = [kind isEqualToString:@"scnz"], stop = NO, written = NO;
    if ([kind isEqualToString:@"dae"]) return FSCNWriteCollada(self, url, options, delegate, handler);
    if (packed || [kind isEqualToString:@"scn"]) {
        SCNKeyedArchiver *to = [[SCNKeyedArchiver alloc] initRequiringSecureCoding:NO];
        [to encodeObject:self forKey:NSKeyedArchiveRootObjectKey];
        NSData *data = to.encodedData;
        if (packed) data = [data compressedDataUsingAlgorithm:NSDataCompressionAlgorithmZlib error:&error];
        written = [data writeToURL:url options:NSDataWritingAtomic error:&error];
    } else error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteUnknownError
                                   userInfo:@{ NSLocalizedDescriptionKey: @"SceneKit can't write files of this kind.", NSURLErrorKey: url ?: NSNull.null }];
    if (handler) handler(1, written ? nil : error, &stop);
    return written;
}
@end

#pragma mark - Nodes that stand for a file

@implementation SCNReferenceNode
@synthesize referenceURL = _referenceURL, loadingPolicy = _loadingPolicy, loaded = _loaded;
+ (instancetype)referenceNodeWithURL:(NSURL *)url { return [[self alloc] initWithURL:url]; }
- (instancetype)initWithURL:(NSURL *)url
{
    if ((self = [super init])) _referenceURL = [url copy];
    return self;
}
- (id)copyWithZone:(NSZone *)zone
{
    SCNReferenceNode *c = [super copyWithZone:zone];
    c->_referenceURL = _referenceURL;
    c->_loadingPolicy = _loadingPolicy;
    return c;
}
/* The files that this thread is loading, each inside the one before: one that is there already refers to itself. */
- (void)load
{
    static NSString *const key = @"FinchSceneKitLoading";
    NSMutableDictionary *of = NSThread.currentThread.threadDictionary;
    NSMutableArray<NSString *> *open = of[key] ?: (of[key] = [NSMutableArray new]);
    NSString *file = _referenceURL.isFileURL ? _referenceURL.URLByResolvingSymlinksInPath.path : nil;
    if (_loaded || !file || open.count >= 64) return;
    if ([open containsObject:file]) {
        NSLog(@"SceneKit: %@ refers to itself", file);
        return;
    }
    [open addObject:file];
    SCNScene *scene = [SCNScene sceneWithURL:_referenceURL options:nil error:NULL];
    [open removeLastObject];
    if (!scene) return;
    for (SCNNode *n in scene.rootNode.childNodes) [self addChildNode:n];
    _loaded = YES;
}
- (void)unload
{
    for (SCNNode *n in self.childNodes) [n removeFromParentNode];
    _loaded = NO;
}
- (NSString *)description { return [NSString stringWithFormat:@"<%@: %p url=%@>", self.class, self, _referenceURL]; }
+ (BOOL)supportsSecureCoding { return YES; }
- (BOOL)_finchArchivesChildren { return NO; }
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    [c encodeObject:_referenceURL forKey:@"referenceURL"];
    [c encodeInteger:_loadingPolicy forKey:@"loadingPolicy"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [super initWithCoder:c])) return nil;
    NSURL *url = FSCNTake(c, NSURL.class, @"referenceURL");
    if ([url isKindOfClass:NSURL.class]) _referenceURL = url;
    _loadingPolicy = [c decodeIntegerForKey:@"loadingPolicy"] == SCNReferenceLoadingPolicyOnDemand ? SCNReferenceLoadingPolicyOnDemand : SCNReferenceLoadingPolicyImmediate;
    if (_loadingPolicy == SCNReferenceLoadingPolicyImmediate) [self load];
    return self;
}
@end

#pragma mark - Animations

@implementation SCNAnimation (FinchFiles)
+ (SCNAnimation *)animationWithContentsOfURL:(NSURL *)url
{
    NSData *data = url ? [NSData dataWithContentsOfURL:url options:NSDataReadingMappedIfSafe error:NULL] : nil;
    if (!IsArchive(data)) return nil;
    id root = Unarchived(data, [NSSet setWithObjects:SCNAnimation.class, CAAnimation.class, nil]);
    return [root isKindOfClass:CAAnimation.class] ? [SCNAnimation animationWithCAAnimation:root] : [root isKindOfClass:SCNAnimation.class] ? root : nil;
}
+ (SCNAnimation *)animationNamed:(NSString *)name
{
    if (!name.length) return nil;
    NSURL *url = [NSBundle.mainBundle URLForResource:name.stringByDeletingPathExtension withExtension:name.pathExtension.length ? name.pathExtension : @"caanimation"];
    return url ? [self animationWithContentsOfURL:url] : nil;
}
@end
