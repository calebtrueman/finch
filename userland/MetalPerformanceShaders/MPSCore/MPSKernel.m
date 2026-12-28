// SPDX-License-Identifier: MIT OR Apache-2.0
// MPSKernel, its unarchiver, command buffers and the memory of temporary objects.
#import "MPSFinch.h"
#import <objc/runtime.h>

void
FinchMPSFail(const char *where, const char *format, ...)
{
    va_list all;
    va_start(all, format);
    fprintf(stderr, "%s: failed assertion `", where);
    vfprintf(stderr, format, all);
    fprintf(stderr, "'\n");
    va_end(all);
    abort();
}

const MTLRegion MPSRectNoClip = {{0, 0, 0}, {(NSUInteger)-1, (NSUInteger)-1, (NSUInteger)-1}};

/* --- memory of temporary objects --- */

@implementation FinchMPSPool {
    NSMutableArray<id<MTLResource>> *_all, *_free;
    NSMutableArray<MTLTextureDescriptor *> *_kinds;      /* of _free: NSNull for buffers */
    NSMapTable<id<MTLResource>, MTLTextureDescriptor *> *_made;
    __weak id<MTLDevice> _device;
}
+ (FinchMPSPool *)poolOf:(id<MTLCommandBuffer>)buffer
{
    static char key;
    @synchronized(buffer) {
        FinchMPSPool *p = objc_getAssociatedObject(buffer, &key);
        if (!p) {
            p = [FinchMPSPool new];
            p->_device = buffer.device;
            objc_setAssociatedObject(buffer, &key, p, OBJC_ASSOCIATION_RETAIN);
            /* (MPSCommandBuffer says so itself, for each of those it goes on with.) */
            if (![buffer isKindOfClass:MPSCommandBuffer.class]) [p keepUntilDone:buffer];
        }
        return p;
    }
}
- (instancetype)init
{
    if ((self = [super init]))
        _all = [NSMutableArray new], _free = [NSMutableArray new], _kinds = [NSMutableArray new], _made = [NSMapTable strongToStrongObjectsMapTable];
    return self;
}
- (void)keepUntilDone:(id<MTLCommandBuffer>)buffer
{
    [buffer addCompletedHandler:^(id<MTLCommandBuffer> done) { (void)self; }];
}
- (id<MTLBuffer>)bufferOfLength:(NSUInteger)length
{
    @synchronized(self) {
        NSUInteger best = NSNotFound;
        for (NSUInteger i = 0; i < _free.count; i++) {
            if (_kinds[i] != (id)NSNull.null) continue;
            NSUInteger n = ((id<MTLBuffer>)_free[i]).length;
            if (n >= length && (best == NSNotFound || n < ((id<MTLBuffer>)_free[best]).length)) best = i;
        }
        if (best != NSNotFound) {
            id<MTLBuffer> b = (id<MTLBuffer>)_free[best];
            [_free removeObjectAtIndex:best], [_kinds removeObjectAtIndex:best];
            return b;
        }
        id<MTLBuffer> b = [_device newBufferWithLength:MAX(length, 1u) options:MTLResourceStorageModePrivate];
        if (b) [_all addObject:b];
        return b;
    }
}
- (id<MTLTexture>)textureOf:(MTLTextureDescriptor *)descriptor
{
    @synchronized(self) {
        for (NSUInteger i = 0; i < _free.count; i++) {
            if (![_kinds[i] isEqual:descriptor]) continue;
            id<MTLTexture> t = (id<MTLTexture>)_free[i];
            [_free removeObjectAtIndex:i], [_kinds removeObjectAtIndex:i];
            return t;
        }
        id<MTLTexture> t = [_device newTextureWithDescriptor:descriptor];
        if (t) [_all addObject:t], [_made setObject:[descriptor copy] forKey:t];
        return t;
    }
}
- (void)giveBack:(id<MTLResource>)resource
{
    if (!resource) return;
    @synchronized(self) {
        [_free addObject:resource], [_kinds addObject:[_made objectForKey:resource] ?: (id)NSNull.null];
    }
}
@end

void
FinchMPSWasRead(id object)
{
    BOOL temporary = [object isKindOfClass:MPSTemporaryImage.class] || [object isKindOfClass:MPSTemporaryMatrix.class] || [object isKindOfClass:MPSTemporaryVector.class] || [object isKindOfClass:NSClassFromString(@"MPSTemporaryNDArray")] ||
        ([object isKindOfClass:MPSState.class] && ((MPSState *)object).isTemporary);
    if (!temporary) return;
    MPSTemporaryImage *t = object;      /* (all of them have it) */
    MPSRequire(t.readCount > 0, "a temporary object was read after its readCount had reached 0");
    t.readCount--;
}

/* --- kernels --- */

@implementation FinchMPSPart
+ (FinchMPSPart *)of:(id<MTLBuffer>)buffer at:(NSUInteger)offset
{
    FinchMPSPart *p = [FinchMPSPart new];
    p->_buffer = buffer, p->_offset = offset;
    return p;
}
@end

@implementation FinchMPSKernels {
    dispatch_data_t _bytes;
    NSMapTable<id<MTLDevice>, NSMutableDictionary<NSString *, id> *> *_made;       /* the pipelines, and the library under "" */
}
- (instancetype)initWithBytes:(const void *)bytes length:(size_t)length
{
    if ((self = [super init])) {
        _bytes = dispatch_data_create(bytes, length, NULL, ^{});
        _made = [NSMapTable strongToStrongObjectsMapTable];
    }
    return self;
}
- (id<MTLComputePipelineState>)pipeline:(NSString *)name on:(id<MTLDevice>)device
{
    @synchronized(self) {
        NSMutableDictionary *of = [_made objectForKey:device];
        if (!of) [_made setObject:of = [NSMutableDictionary new] forKey:device];
        id<MTLComputePipelineState> p = of[name];
        if (p) return p;
        NSError *error = nil;
        id<MTLLibrary> l = of[@""] ?: [device newLibraryWithData:_bytes error:&error];
        if (l) of[@""] = l, p = [device newComputePipelineStateWithFunction:[l newFunctionWithName:name] error:&error];
        MPSRequire(p, "the kernel %s can't run on this device: %s", name.UTF8String, error.localizedDescription.UTF8String);
        return of[name] = p;
    }
}
- (void)run:(NSString *)name on:(id<MTLCommandBuffer>)buffer label:(NSString *)label textures:(NSArray<id<MTLTexture>> *)textures work:(const void *)work length:(size_t)length buffers:(NSArray *)buffers
    sampler:(id<MTLSamplerState>)sampler threads:(MTLSize)threads
{
    if (!threads.width || !threads.height || !threads.depth) return;
    id<MTLComputePipelineState> p = [self pipeline:name on:buffer.device];
    id<MTLComputeCommandEncoder> e = [buffer computeCommandEncoder];
    e.label = label;
    [e setComputePipelineState:p];
    for (NSUInteger i = 0; i < textures.count; i++) [e setTexture:textures[i] atIndex:i];
    [e setBytes:work length:length atIndex:0];
    for (NSUInteger i = 0; i < buffers.count; i++) {
        NSData *d = buffers[i];
        if ([d isKindOfClass:FinchMPSPart.class]) [e setBuffer:((FinchMPSPart *)d).buffer offset:((FinchMPSPart *)d).offset atIndex:i + 1];
        else if (![d isKindOfClass:NSData.class]) [e setBuffer:(id<MTLBuffer>)d offset:0 atIndex:i + 1];
        else if (d.length <= 4096) [e setBytes:d.bytes length:d.length atIndex:i + 1];
        else [e setBuffer:[buffer.device newBufferWithBytes:d.bytes length:d.length options:MTLResourceStorageModeShared] offset:0 atIndex:i + 1];
    }
    if (sampler) [e setSamplerState:sampler atIndex:0];
    NSUInteger w = p.threadExecutionWidth, h = MAX(p.maxTotalThreadsPerThreadgroup / w, 1u);
    [e dispatchThreads:threads threadsPerThreadgroup:MTLSizeMake(w, threads.height > 1 ? MIN(h, 8u) : 1, 1)];
    [e endEncoding];
}
@end

id<MTLDevice>
FinchMPSDeviceOf(NSCoder *coder)
{
    return [coder respondsToSelector:@selector(mpsMTLDevice)] ? [(id<MPSDeviceProvider>)coder mpsMTLDevice] : MTLCreateSystemDefaultDevice();
}

@implementation MPSKernel
@synthesize options = _options, device = _device, label = _label;
- (instancetype)initWithDevice:(id<MTLDevice>)device
{
    MPSRequire(device, "device may not be nil");
    if ((self = [super init])) _device = device;
    return self;
}
- (instancetype)copyWithZone:(NSZone *)zone { return [self copyWithZone:zone device:nil]; }
- (instancetype)copyWithZone:(NSZone *)zone device:(id<MTLDevice>)device
{
    MPSKernel *k = [[[self class] allocWithZone:zone] initWithDevice:device ?: _device];
    k.options = _options, k.label = self.label;
    return k;
}
+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)initWithCoder:(NSCoder *)coder { return [self initWithCoder:coder device:FinchMPSDeviceOf(coder)]; }
- (instancetype)initWithCoder:(NSCoder *)coder device:(id<MTLDevice>)device
{
    MPSRequire(device, "device may not be nil");
    if ((self = [super init])) {
        _device = device;
        _options = (MPSKernelOptions)[coder decodeIntegerForKey:@"MPSKernel._options"];
        _label = [[coder decodeObjectOfClass:NSString.class forKey:@"MPSKernel._label"] copy];
    }
    return self;
}
/* (The names and versions are macOS's, so that each reads the other's archives.) */
- (void)encodeWithCoder:(NSCoder *)coder
{
    [coder encodeInt:1 forKey:@"MPSKernel._fileVersion"];
    [coder encodeInteger:(NSInteger)_options forKey:@"MPSKernel._options"];
    [coder encodeObject:self.label forKey:@"MPSKernel._label"];
    [coder encodeObject:_device.name forKey:@"MPSKernel.originalDevice"];
    for (NSString *key in @[@"MPSKernel._verbosityLevel", @"MPSKernel._tuningParams", @"MPSKernel._maxTuningParams", @"MPSKernel.tableOptions"]) [coder encodeInt:0 forKey:key];
    [coder encodeBool:NO forKey:@"MPSKernel.enableConcurrency"];
}
@end

@implementation MPSKeyedUnarchiver {
    id<MTLDevice> _device;
}
- (id<MTLDevice>)mpsMTLDevice { return _device; }
- (instancetype)initForReadingFromData:(NSData *)data device:(id<MTLDevice>)device error:(NSError **)error
{
    if ((self = [super initForReadingFromData:data error:error])) _device = device;
    return self;
}
- (instancetype)initForReadingWithData:(NSData *)data device:(id<MTLDevice>)device
{
    if ((self = [super initForReadingWithData:data])) _device = device;
    return self;
}
- (instancetype)initWithDevice:(id<MTLDevice>)device
{
    if ((self = [super init])) _device = device;
    return self;
}
+ (id)unarchivedObjectOfClasses:(NSSet<Class> *)classes fromData:(NSData *)data device:(id<MTLDevice>)device error:(NSError **)error
{
    MPSKeyedUnarchiver *u = [[self alloc] initForReadingFromData:data device:device error:error];
    if (!u) return nil;
    id object = [u decodeTopLevelObjectOfClasses:classes forKey:NSKeyedArchiveRootObjectKey error:error];
    [u finishDecoding];
    return object;
}
+ (id)unarchivedObjectOfClass:(Class)class fromData:(NSData *)data device:(id<MTLDevice>)device error:(NSError **)error
{
    return [self unarchivedObjectOfClasses:[NSSet setWithObject:class] fromData:data device:device error:error];
}
+ (id)unarchiveObjectWithData:(NSData *)data device:(id<MTLDevice>)device
{
    MPSKeyedUnarchiver *u = [[self alloc] initForReadingWithData:data device:device];
    id object = [u decodeObjectForKey:NSKeyedArchiveRootObjectKey];
    [u finishDecoding];
    return object;
}
+ (id)unarchiveTopLevelObjectWithData:(NSData *)data device:(id<MTLDevice>)device error:(NSError **)error
{
    MPSKeyedUnarchiver *u = [[self alloc] initForReadingWithData:data device:device];
    id object = [u decodeTopLevelObjectForKey:NSKeyedArchiveRootObjectKey error:error];
    [u finishDecoding];
    return object;
}
+ (id)unarchiveObjectWithFile:(NSString *)path device:(id<MTLDevice>)device
{
    NSData *data = [NSData dataWithContentsOfFile:path];
    return data ? [self unarchiveObjectWithData:data device:device] : nil;
}
@end

/* --- command buffers --- */

@implementation MPSPredicate
@synthesize predicateBuffer = _predicateBuffer, predicateOffset = _predicateOffset;
+ (instancetype)predicateWithBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset { return [[self alloc] initWithBuffer:buffer offset:offset]; }
- (instancetype)initWithBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset
{
    if ((self = [super init])) _predicateBuffer = buffer, _predicateOffset = offset;
    return self;
}
- (instancetype)initWithDevice:(id<MTLDevice>)device
{
    return [self initWithBuffer:[device newBufferWithLength:16 options:MTLResourceStorageModeShared] offset:0];
}
@end

/* Everything but committing goes to the command buffer it wraps at the time. */
#pragma clang diagnostic ignored "-Wprotocol"
#pragma clang diagnostic ignored "-Wincomplete-implementation"
@implementation MPSCommandBuffer
@synthesize commandBuffer = _commandBuffer, predicate = _predicate, heapProvider = _heapProvider;
+ (instancetype)commandBufferWithCommandBuffer:(id<MTLCommandBuffer>)buffer { return [[self alloc] initWithCommandBuffer:buffer]; }
+ (instancetype)commandBufferFromCommandQueue:(id<MTLCommandQueue>)queue { return [[self alloc] initWithCommandBuffer:[queue commandBuffer]]; }
- (instancetype)initWithCommandBuffer:(id<MTLCommandBuffer>)buffer
{
    MPSRequire(buffer, "commandBuffer may not be nil");
    if ((self = [super init])) _commandBuffer = buffer;
    return self;
}
- (id<MTLCommandBuffer>)rootCommandBuffer
{
    id<MTLCommandBuffer> b = _commandBuffer;
    while ([b isKindOfClass:MPSCommandBuffer.class]) b = ((MPSCommandBuffer *)b).commandBuffer;
    return b;
}
- (id)forwardingTargetForSelector:(SEL)selector { return _commandBuffer; }
- (BOOL)respondsToSelector:(SEL)selector { return [super respondsToSelector:selector] || [_commandBuffer respondsToSelector:selector]; }
- (id<MTLDevice>)device { return _commandBuffer.device; }
- (NSString *)label { return _commandBuffer.label; }
- (void)setLabel:(NSString *)label { _commandBuffer.label = label; }
- (void)commit
{
    [[FinchMPSPool poolOf:self] keepUntilDone:_commandBuffer];
    [_commandBuffer commit];
}
- (void)commitAndContinue
{
    if ([_commandBuffer isKindOfClass:MPSCommandBuffer.class]) {
        [[FinchMPSPool poolOf:self] keepUntilDone:_commandBuffer];
        [(MPSCommandBuffer *)_commandBuffer commitAndContinue];
        return;
    }
    id<MTLCommandBuffer> before = _commandBuffer;
    id<MTLCommandBuffer> next = before.retainedReferences ? [before.commandQueue commandBuffer] : [before.commandQueue commandBufferWithUnretainedReferences];
    next.label = before.label;
    [self commit];
    _commandBuffer = next;
}
/* Memory comes from the device as it's asked for: there is nothing to fetch ahead. */
- (void)prefetchHeapForWorkloadSize:(size_t)size {}
@end
