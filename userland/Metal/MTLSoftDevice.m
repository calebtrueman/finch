/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The software Metal device: one that does its work on the CPU (docs/design/METAL.md).
 * What it says of itself is what it can do; what it can't, it refuses with an error.
 */
#import "MTLSoft.h"
#import <mach/mach_time.h>
#import <sys/sysctl.h>

NSError *
FinchMTLUnsupported(NSString *what)
{
    return [NSError errorWithDomain:MTLDeviceErrorDomain code:MTLDeviceErrorNotSupported
                           userInfo:@{NSLocalizedDescriptionKey : [NSString stringWithFormat:@"The software device doesn't support %@.", what]}];
}
#define UNSUPPORTED(what) \
    if (error)            \
        *error = FinchMTLUnsupported(what); \
    return nil

@interface FinchMTLFence : NSObject <MTLFence>
@end
@interface FinchMTLEvent ()
+ (FinchMTLEvent *)eventForHandle:(MTLSharedEventHandle *)handle;
@end

/* --- residency sets: which allocations are in them (all memory is resident) --- */

@interface FinchMTLResidencySet : NSObject <MTLResidencySet>
@end
@implementation FinchMTLResidencySet {
    NSString *_label;
    NSMutableOrderedSet *_pending, *_committed;
}
- (instancetype)initWithDescriptor:(MTLResidencySetDescriptor *)d
{
    if ((self = [super init])) {
        _label = [d.label copy];
        _pending = [NSMutableOrderedSet orderedSet], _committed = [NSMutableOrderedSet orderedSet];
    }
    return self;
}
- (id<MTLDevice>)device { return FinchMTLDevice.shared; }
- (NSString *)label { return _label; }
- (uint64_t)allocatedSize
{
    uint64_t sum = 0;
    @synchronized(self) {
        for (id<MTLAllocation> a in _committed)
            sum += a.allocatedSize;
    }
    return sum;
}
- (void)requestResidency {}
- (void)endResidency {}
- (void)addAllocation:(id<MTLAllocation>)a { @synchronized(self) { [_pending addObject:a]; } }
- (void)addAllocations:(const id<MTLAllocation>[])a count:(NSUInteger)count { @synchronized(self) { [_pending addObjects:a count:count]; } }
- (void)removeAllocation:(id<MTLAllocation>)a { @synchronized(self) { [_pending removeObject:a]; } }
- (void)removeAllocations:(const id<MTLAllocation>[])a count:(NSUInteger)count
{
    @synchronized(self) {
        for (NSUInteger i = 0; i < count; i++)
            [_pending removeObject:a[i]];
    }
}
- (void)removeAllAllocations { @synchronized(self) { [_pending removeAllObjects]; } }
- (BOOL)containsAllocation:(id<MTLAllocation>)a { @synchronized(self) { return [_pending containsObject:a]; } }
- (NSArray<id<MTLAllocation>> *)allAllocations { @synchronized(self) { return _pending.array.copy; } }
/* (until a commit, what's removed counts still) */
- (NSUInteger)allocationCount
{
    @synchronized(self) {
        NSMutableOrderedSet *both = [_pending mutableCopy];
        [both unionOrderedSet:_committed];
        return both.count;
    }
}
- (void)commit { @synchronized(self) { _committed = [_pending mutableCopy]; } }
@end

/* --- the device --- */

@implementation FinchMTLDevice
@synthesize shouldMaximizeConcurrentCompilation = _shouldMaximizeConcurrentCompilation;

+ (FinchMTLDevice *)shared
{
    static FinchMTLDevice *device;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ device = [[self alloc] init]; });
    return device;
}

- (NSString *)name { return @"Finch Software Renderer"; }
- (uint64_t)registryID { return 0x46696e6368; }
- (MTLArchitecture *)architecture
{
    MTLArchitecture *a = [[MTLArchitecture alloc] init];
    [a setValue:@"finch_software" forKey:@"name"];
    return a;
}
- (MTLSize)maxThreadsPerThreadgroup { return MTLSizeMake(1024, 1024, 1024); }
- (BOOL)isLowPower { return NO; }
- (BOOL)isHeadless { return NO; }
- (BOOL)isRemovable { return NO; }
- (BOOL)hasUnifiedMemory { return YES; }
- (uint64_t)physicalMemory
{
    uint64_t bytes = 0;
    size_t size = sizeof bytes;
    sysctlbyname("hw.memsize", &bytes, &size, NULL, 0);
    return bytes;
}
- (uint64_t)recommendedMaxWorkingSetSize { return self.physicalMemory / 2; }
- (NSUInteger)maxBufferLength { return self.physicalMemory / 2; }
- (MTLDeviceLocation)location { return MTLDeviceLocationBuiltIn; }
- (NSUInteger)locationNumber { return 0; }
- (uint64_t)maxTransferRate { return 0; }
- (uint64_t)peerGroupID { return 0; }
- (uint32_t)peerIndex { return 0; }
- (uint32_t)peerCount { return 0; }
- (NSUInteger)currentAllocatedSize { return FinchMTLMemory.currentSize; }
- (NSUInteger)maxThreadgroupMemoryLength { return 32768; }
- (NSUInteger)maxArgumentBufferSamplerCount { return 500000; }
- (NSUInteger)maximumConcurrentCompilationTaskCount { return NSProcessInfo.processInfo.activeProcessorCount; }

- (BOOL)isDepth24Stencil8PixelFormatSupported { return NO; }
- (BOOL)supportsBCTextureCompression { return YES; }
- (BOOL)supports32BitFloatFiltering { return YES; }
- (BOOL)supports32BitMSAA { return YES; }
- (BOOL)supportsTextureSampleCount:(NSUInteger)count { return count == 1 || count == 2 || count == 4; }
- (void)getDefaultSamplePositions:(MTLSamplePosition *)positions count:(NSUInteger)count
{
    static const MTLSamplePosition standard[] = {{0.5, 0.5}, {0.75, 0.75}, {0.25, 0.25}, {0.375, 0.125}, {0.875, 0.375}, {0.125, 0.625}, {0.625, 0.875}};
    if (count == 1 || count == 2 || count == 4)
        memcpy(positions, standard + count - 1, count * sizeof *positions);
}
- (NSUInteger)minimumLinearTextureAlignmentForPixelFormat:(MTLPixelFormat)format { return 16; }
- (NSUInteger)minimumTextureBufferAlignmentForPixelFormat:(MTLPixelFormat)format { return 16; }

/* What needs shaders comes with them; until then, no family's features are all there. */
/* A family stands for a list of things. Only those are here for which each thing works and has a test (docs/design/METAL.md). */
- (BOOL)supportsFamily:(MTLGPUFamily)family { return family == MTLGPUFamilyCommon1; }
- (BOOL)supportsFeatureSet:(MTLFeatureSet)set { return NO; }
- (MTLReadWriteTextureTier)readWriteTextureSupport { return MTLReadWriteTextureTier2; }
- (MTLArgumentBuffersTier)argumentBuffersSupport { return MTLArgumentBuffersTier2; }
- (BOOL)areRasterOrderGroupsSupported { return NO; }
- (BOOL)supportsQueryTextureLOD { return YES; }
- (BOOL)supportsPullModelInterpolation { return YES; }
- (BOOL)areBarycentricCoordsSupported { return YES; }
- (BOOL)supportsShaderBarycentricCoordinates { return YES; }
- (BOOL)areProgrammableSamplePositionsSupported { return YES; }
- (BOOL)supportsRasterizationRateMapWithLayerCount:(NSUInteger)count { return NO; }
- (BOOL)supportsVertexAmplificationCount:(NSUInteger)count { return count == 1; }
- (BOOL)supportsCounterSampling:(MTLCounterSamplingPoint)point { return NO; }
- (NSArray<id<MTLCounterSet>> *)counterSets { return nil; }
- (BOOL)supportsDynamicLibraries { return NO; }
- (BOOL)supportsRenderDynamicLibraries { return NO; }
- (NSUInteger)sparseTileSizeInBytes { return 0; }
- (NSUInteger)sparseTileSizeInBytesForSparsePageSize:(MTLSparsePageSize)size { return 0; }
- (BOOL)supportsPlacementSparse { return NO; }
- (BOOL)supportsRaytracing { return NO; }
- (BOOL)supportsRaytracingFromRender { return NO; }
- (BOOL)supportsPrimitiveMotionBlur { return NO; }
- (BOOL)supportsFunctionPointers { return NO; }
- (BOOL)supportsFunctionPointersFromRender { return NO; }

/* --- memory --- */

- (id<MTLBuffer>)newBufferWithLength:(NSUInteger)length options:(MTLResourceOptions)options
{
    if (!length || length > self.maxBufferLength)
        return nil;
    return FinchMTLBufferNew([[FinchMTLMemory alloc] initWithLength:length], length, options);
}
- (id<MTLBuffer>)newBufferWithBytes:(const void *)bytes length:(NSUInteger)length options:(MTLResourceOptions)options
{
    id<MTLBuffer> b = [self newBufferWithLength:length options:options];
    if (b)
        memcpy(b.contents, bytes, length);
    return b;
}
- (id<MTLBuffer>)newBufferWithBytesNoCopy:(void *)bytes length:(NSUInteger)length options:(MTLResourceOptions)options
                              deallocator:(void (^)(void *, NSUInteger))deallocator
{
    /* (whole pages, as a GPU maps them) */
    if (!bytes || !length || (uintptr_t)bytes % vm_page_size || length % vm_page_size)
        return nil;
    return FinchMTLBufferNew([[FinchMTLMemory alloc] initWithBytesNoCopy:bytes length:length deallocator:deallocator], length, options);
}
- (id<MTLTexture>)newTextureWithDescriptor:(MTLTextureDescriptor *)d { return FinchMTLTextureNew(d, nil, NULL); }
- (id<MTLTexture>)newTextureWithDescriptor:(MTLTextureDescriptor *)d iosurface:(IOSurfaceRef)surface plane:(NSUInteger)plane
{
    return FinchMTLTextureOnSurface(d, surface, plane);
}
- (id<MTLHeap>)newHeapWithDescriptor:(MTLHeapDescriptor *)d
{
    return d.type == MTLHeapTypeAutomatic || d.type == MTLHeapTypePlacement ? [[FinchMTLHeap alloc] initWithDescriptor:d] : nil;
}
- (MTLSizeAndAlign)heapBufferSizeAndAlignWithLength:(NSUInteger)length options:(MTLResourceOptions)options
{
    return (MTLSizeAndAlign){length, 256};
}
- (MTLSizeAndAlign)heapTextureSizeAndAlignWithDescriptor:(MTLTextureDescriptor *)d
{
    SoftTexture t;
    return (MTLSizeAndAlign){FinchMTLTextureLayout(d, &t), 128};
}
/* Equal descriptors have the same state, which the device keeps: argument buffers may name one
 * that nothing else holds. */
- (id<MTLSamplerState>)newSamplerStateWithDescriptor:(MTLSamplerDescriptor *)d
{
    static NSMutableDictionary<NSArray *, FinchMTLSamplerState *> *samplers;
    if (!d)
        return nil;
    NSArray *key = @[ @(d.minFilter), @(d.magFilter), @(d.mipFilter), @(d.sAddressMode), @(d.tAddressMode), @(d.rAddressMode), @(d.borderColor), @(d.compareFunction),
                      @(d.reductionMode), @(d.maxAnisotropy), @(d.normalizedCoordinates), @(d.lodMinClamp), @(d.lodMaxClamp), @(d.lodBias), @(d.lodAverage),
                      @(d.supportArgumentBuffers), d.label ?: @"" ];
    @synchronized(FinchMTLSamplerState.class) {
        samplers = samplers ?: [NSMutableDictionary dictionary];
        return samplers[key] ?: (samplers[key] = [[FinchMTLSamplerState alloc] initWithDescriptor:d]);
    }
}
- (id<MTLDepthStencilState>)newDepthStencilStateWithDescriptor:(MTLDepthStencilDescriptor *)d
{
    return [[FinchMTLDepthStencilState alloc] initWithDescriptor:d];
}
- (id<MTLResidencySet>)newResidencySetWithDescriptor:(MTLResidencySetDescriptor *)d error:(NSError **)error
{
    return [[FinchMTLResidencySet alloc] initWithDescriptor:d];
}

/* --- queues and what orders them --- */

- (id<MTLCommandQueue>)newCommandQueue { return [self newCommandQueueWithMaxCommandBufferCount:64]; }
- (id<MTLCommandQueue>)newCommandQueueWithMaxCommandBufferCount:(NSUInteger)count { return [[FinchMTLCommandQueue alloc] initWithLimit:count]; }
- (id<MTLCommandQueue>)newCommandQueueWithDescriptor:(MTLCommandQueueDescriptor *)d
{
    return [self newCommandQueueWithMaxCommandBufferCount:d.maxCommandBufferCount];
}
- (id<MTLFence>)newFence { return [[FinchMTLFence alloc] init]; }
- (id<MTLEvent>)newEvent { return [[FinchMTLEvent alloc] init]; }
- (id<MTLSharedEvent>)newSharedEvent { return [[FinchMTLEvent alloc] init]; }
- (id<MTLSharedEvent>)newSharedEventWithHandle:(MTLSharedEventHandle *)handle { return [FinchMTLEvent eventForHandle:handle]; }
- (void)sampleTimestamps:(MTLTimestamp *)cpu gpuTimestamp:(MTLTimestamp *)gpu { *cpu = *gpu = mach_absolute_time(); }
- (uint64_t)queryTimestampFrequency
{
    mach_timebase_info_data_t base;
    mach_timebase_info(&base);
    return 1000000000ull * base.denom / base.numer;
}

/* --- what it can't do yet --- */

- (id<MTLLogState>)newLogStateWithDescriptor:(MTLLogStateDescriptor *)d error:(NSError **)error { UNSUPPORTED(@"shader logging"); }
- (id<MTLCounterSampleBuffer>)newCounterSampleBufferWithDescriptor:(MTLCounterSampleBufferDescriptor *)d error:(NSError **)error
{
    UNSUPPORTED(@"counter sampling");
}
- (id<MTLDynamicLibrary>)newDynamicLibrary:(id<MTLLibrary>)library error:(NSError **)error { UNSUPPORTED(@"dynamic libraries"); }
- (id<MTLDynamicLibrary>)newDynamicLibraryWithURL:(NSURL *)url error:(NSError **)error { UNSUPPORTED(@"dynamic libraries"); }
- (id<MTLBinaryArchive>)newBinaryArchiveWithDescriptor:(MTLBinaryArchiveDescriptor *)d error:(NSError **)error { UNSUPPORTED(@"binary archives"); }
- (id<MTLTensor>)newTensorWithDescriptor:(MTLTensorDescriptor *)d error:(NSError **)error { UNSUPPORTED(@"tensors"); }
- (id<MTLIOFileHandle>)newIOFileHandleWithURL:(NSURL *)url error:(NSError **)error { UNSUPPORTED(@"file queues"); }
- (id<MTLIOFileHandle>)newIOFileHandleWithURL:(NSURL *)url compressionMethod:(MTLIOCompressionMethod)method error:(NSError **)error
{
    UNSUPPORTED(@"file queues");
}
- (id<MTLIOFileHandle>)newIOHandleWithURL:(NSURL *)url error:(NSError **)error { UNSUPPORTED(@"file queues"); }
- (id<MTLIOFileHandle>)newIOHandleWithURL:(NSURL *)url compressionMethod:(MTLIOCompressionMethod)method error:(NSError **)error
{
    UNSUPPORTED(@"file queues");
}
- (id<MTLIOCommandQueue>)newIOCommandQueueWithDescriptor:(MTLIOCommandQueueDescriptor *)d error:(NSError **)error { UNSUPPORTED(@"file queues"); }
- (id<MTLRenderPipelineState>)newRenderPipelineStateWithTileDescriptor:(MTLTileRenderPipelineDescriptor *)d options:(MTLPipelineOption)options
                                                            reflection:(MTLAutoreleasedRenderPipelineReflection *)reflection
                                                                 error:(NSError **)error
{
    UNSUPPORTED(@"tile shaders");
}
- (id<MTLRenderPipelineState>)newRenderPipelineStateWithMeshDescriptor:(MTLMeshRenderPipelineDescriptor *)d options:(MTLPipelineOption)options
                                                            reflection:(MTLAutoreleasedRenderPipelineReflection *)reflection
                                                                 error:(NSError **)error
{
    UNSUPPORTED(@"mesh shaders");
}
- (id<MTL4CommandQueue>)newMTL4CommandQueue { return nil; }
- (id<MTL4CommandQueue>)newMTL4CommandQueueWithDescriptor:(MTL4CommandQueueDescriptor *)d error:(NSError **)error { UNSUPPORTED(@"Metal 4 queues"); }
- (id<MTL4Compiler>)newCompilerWithDescriptor:(MTL4CompilerDescriptor *)d error:(NSError **)error { UNSUPPORTED(@"Metal 4 compilers"); }
- (id<MTLTexture>)newSharedTextureWithDescriptor:(MTLTextureDescriptor *)d { return nil; }
- (id<MTLTexture>)newSharedTextureWithHandle:(MTLSharedTextureHandle *)handle { return nil; }
- (id<MTLRasterizationRateMap>)newRasterizationRateMapWithDescriptor:(MTLRasterizationRateMapDescriptor *)d { return nil; }
- (id<MTLIndirectCommandBuffer>)newIndirectCommandBufferWithDescriptor:(MTLIndirectCommandBufferDescriptor *)d
                                                       maxCommandCount:(NSUInteger)count options:(MTLResourceOptions)options
{
    return nil;
}
@end
