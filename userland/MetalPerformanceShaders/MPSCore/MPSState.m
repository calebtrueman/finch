// SPDX-License-Identifier: MIT OR Apache-2.0
// States: buffers and textures a kernel leaves for another, made when first asked for.
#import "MPSFinch.h"

@implementation MPSStateResourceList {
@package
    NSMutableArray *_wanted;       /* MTLTextureDescriptor, or NSNumber for a buffer's length */
}
+ (instancetype)resourceList { return [self new]; }
- (instancetype)init
{
    if ((self = [super init])) _wanted = [NSMutableArray new];
    return self;
}
+ (instancetype)resourceListWithTextureDescriptors:(MTLTextureDescriptor *)d, ...
{
    MPSStateResourceList *l = [self new];
    va_list all;
    va_start(all, d);
    for (; d; d = va_arg(all, MTLTextureDescriptor *)) [l appendTexture:d];
    va_end(all);
    return l;
}
+ (instancetype)resourceListWithBufferSizes:(NSUInteger)size, ...
{
    MPSStateResourceList *l = [self new];
    va_list all;
    va_start(all, size);
    for (; size; size = va_arg(all, NSUInteger)) [l appendBuffer:size];
    va_end(all);
    return l;
}
/* (The app's own, not a copy: what it changes until the state is made counts, as on macOS.) */
- (void)appendTexture:(MTLTextureDescriptor *)descriptor { [_wanted addObject:descriptor]; }
- (void)appendBuffer:(NSUInteger)size { [_wanted addObject:@(size)]; }
@end

@implementation MPSState {
    NSArray *_wanted;               /* as in a resource list, or the app's resource itself */
    NSMutableArray *_resources;     /* NSNull for what isn't there yet */
    id<MTLDevice> _device;
    FinchMPSPool *_pool;
}
@synthesize readCount = _readCount, isTemporary = _isTemporary, label = _label;
- (instancetype)initWithDevice:(id<MTLDevice>)device pool:(FinchMPSPool *)pool wanted:(NSArray *)wanted
{
    if ((self = [super init])) {
        _device = device, _pool = pool, _isTemporary = pool != nil, _readCount = pool != nil;
        _resources = [NSMutableArray new];
        NSMutableArray *kept = [NSMutableArray new];
        for (id w in wanted) [kept addObject:[w isKindOfClass:MTLTextureDescriptor.class] ? [w copy] : w];
        _wanted = kept;
        for (id w in _wanted) [_resources addObject:[w conformsToProtocol:@protocol(MTLResource)] ? w : NSNull.null];
    }
    return self;
}
+ (instancetype)temporaryStateWithCommandBuffer:(id<MTLCommandBuffer>)buffer wanted:(NSArray *)wanted
{
    return [[self alloc] initWithDevice:buffer.device pool:[FinchMPSPool poolOf:buffer] wanted:wanted];
}
+ (instancetype)temporaryStateWithCommandBuffer:(id<MTLCommandBuffer>)buffer bufferSize:(size_t)size { return [self temporaryStateWithCommandBuffer:buffer wanted:@[@(size)]]; }
+ (instancetype)temporaryStateWithCommandBuffer:(id<MTLCommandBuffer>)buffer textureDescriptor:(MTLTextureDescriptor *)d
{
    return [self temporaryStateWithCommandBuffer:buffer wanted:@[d]];
}
+ (instancetype)temporaryStateWithCommandBuffer:(id<MTLCommandBuffer>)buffer { return [self temporaryStateWithCommandBuffer:buffer wanted:@[]]; }
+ (instancetype)temporaryStateWithCommandBuffer:(id<MTLCommandBuffer>)buffer resourceList:(MPSStateResourceList *)list
{
    return [self temporaryStateWithCommandBuffer:buffer wanted:list->_wanted];
}
- (instancetype)initWithDevice:(id<MTLDevice>)device bufferSize:(size_t)size { return [self initWithDevice:device pool:nil wanted:@[@(size)]]; }
- (instancetype)initWithDevice:(id<MTLDevice>)device textureDescriptor:(MTLTextureDescriptor *)d { return [self initWithDevice:device pool:nil wanted:@[d]]; }
- (instancetype)initWithDevice:(id<MTLDevice>)device resourceList:(MPSStateResourceList *)list { return [self initWithDevice:device pool:nil wanted:list->_wanted]; }
- (instancetype)initWithResource:(id<MTLResource>)resource { return [self initWithResources:resource ? @[resource] : nil]; }
- (instancetype)initWithResources:(NSArray<id<MTLResource>> *)resources { return [self initWithDevice:resources.firstObject.device pool:nil wanted:resources ?: @[]]; }

- (NSUInteger)resourceCount { return _wanted.count; }
- (id<MTLResource>)resourceAtIndex:(NSUInteger)i allocateMemory:(BOOL)allocate
{
    MPSRequire(i < _wanted.count, "there is no resource %lu", i);
    MPSRequire(!_isTemporary || _readCount, "the memory of a temporary object is gone once its readCount is 0");
    @synchronized(self) {
        if (_resources[i] != NSNull.null) return _resources[i];
        if (!allocate) return nil;
        id w = _wanted[i];
        id<MTLResource> r;
        if ([w isKindOfClass:NSNumber.class]) r = _pool ? [_pool bufferOfLength:[w unsignedIntegerValue]] : [_device newBufferWithLength:[w unsignedIntegerValue] options:MTLResourceStorageModeShared];
        else if (_pool) {
            MTLTextureDescriptor *d = [w copy];
            d.storageMode = MTLStorageModePrivate;
            r = [_pool textureOf:d];
        } else r = [_device newTextureWithDescriptor:w];
        if (r) _resources[i] = r;
        return r;
    }
}
- (id<MTLResource>)resource { return _wanted.count ? [self resourceAtIndex:0 allocateMemory:YES] : nil; }
- (void)setReadCount:(NSUInteger)n
{
    if (n == _readCount) return;
    MPSRequire(!_isTemporary || _readCount, "readCount may not change once it is 0");
    _readCount = n;
    if (n || !_isTemporary) return;
    for (NSUInteger i = 0; i < _resources.count; i++)
        if (_resources[i] != NSNull.null) [_pool giveBack:_resources[i]], _resources[i] = NSNull.null;
}
- (MPSStateResourceType)resourceTypeAtIndex:(NSUInteger)i
{
    if (i >= _wanted.count) return MPSStateResourceTypeNone;
    id w = _wanted[i];
    return [w isKindOfClass:NSNumber.class] || [w conformsToProtocol:@protocol(MTLBuffer)] ? MPSStateResourceTypeBuffer : MPSStateResourceTypeTexture;
}
- (NSUInteger)bufferSizeAtIndex:(NSUInteger)i
{
    MPSRequire([self resourceTypeAtIndex:i] == MPSStateResourceTypeBuffer, "resource %lu is not a buffer", i);
    id w = _wanted[i];
    return [w isKindOfClass:NSNumber.class] ? [w unsignedIntegerValue] : ((id<MTLBuffer>)w).length;
}
- (MPSStateTextureInfo)textureInfoAtIndex:(NSUInteger)i
{
    MPSRequire([self resourceTypeAtIndex:i] == MPSStateResourceTypeTexture, "resource %lu is not a texture", i);
    MTLTextureDescriptor *t = _wanted[i];       /* (a texture answers to the same names) */
    return (MPSStateTextureInfo){.width = t.width, .height = t.height, .depth = t.depth, .arrayLength = t.arrayLength, .pixelFormat = t.pixelFormat, .textureType = t.textureType, .usage = t.usage};
}
- (void)synchronizeOnCommandBuffer:(id<MTLCommandBuffer>)buffer
{
    for (id<MTLResource> r in _resources) {
        if ((id)r == NSNull.null || r.storageMode != MTLStorageModeManaged) continue;
        id<MTLBlitCommandEncoder> e = [buffer blitCommandEncoder];
        [e synchronizeResource:r], [e endEncoding];
    }
}
- (NSUInteger)resourceSize
{
    NSUInteger sum = 0;
    for (NSUInteger i = 0; i < _wanted.count; i++) {
        id w = _resources[i] != NSNull.null ? _resources[i] : _wanted[i];
        if ([w conformsToProtocol:@protocol(MTLResource)]) sum += ((id<MTLResource>)w).allocatedSize;
        else if ([w isKindOfClass:NSNumber.class]) sum += [w unsignedIntegerValue];
        else sum += [_device heapTextureSizeAndAlignWithDescriptor:w].size;
    }
    return sum;
}
/* A state that knows better has its own. */
- (MPSImageDescriptor *)destinationImageDescriptorForSourceImages:(NSArray<MPSImage *> *)images sourceStates:(NSArray<MPSState *> *)states forKernel:(MPSKernel *)kernel suggestedDescriptor:(MPSImageDescriptor *)d
{
    return d;
}
@end

NSUInteger
MPSStateBatchIncrementReadCount(MPSStateBatch *batch, NSInteger amount)
{
    NSOrderedSet<MPSState *> *all = [NSOrderedSet orderedSetWithArray:batch ?: @[]];
    for (MPSState *s in all)
        if (s.isTemporary) s.readCount = (NSUInteger)((NSInteger)s.readCount + amount);
    return all.count;
}
void
MPSStateBatchSynchronize(MPSStateBatch *batch, id<MTLCommandBuffer> buffer)
{
    for (MPSState *s in [NSOrderedSet orderedSetWithArray:batch]) [s synchronizeOnCommandBuffer:buffer];
}
NSUInteger
MPSStateBatchResourceSize(MPSStateBatch *batch)
{
    NSUInteger sum = 0;
    for (MPSState *s in [NSOrderedSet orderedSetWithArray:batch ?: @[]]) sum += s.resourceSize;
    return sum;
}
