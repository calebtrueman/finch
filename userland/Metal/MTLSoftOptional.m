/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What belongs to features the software device says it hasn't: function tables, ray tracing, tile and mesh functions, tensors, Metal 4,
 * counters. Making one of their objects fails, with the error Metal has for a device without the feature where the call can give one; so what
 * an encoder is asked to set of them is never there, and setting it does nothing. Work that can't be done fails its command buffer: no picture
 * lacks something without a word. (Metal's own encoders end the process there.) A feature that comes moves out of here.
 */
#import "MTLSoft.h"

#define NOT_METAL4(error) \
    if (error)            \
        *error = FinchMTLError(MTLDeviceErrorDomain, MTLDeviceErrorNotSupported, @"Device does not support Metal 4."); \
    return nil

@implementation FinchMTLDevice (Optional)

- (void)newRenderPipelineStateWithTileDescriptor:(MTLTileRenderPipelineDescriptor *)d options:(MTLPipelineOption)options
                               completionHandler:(MTLNewRenderPipelineStateWithReflectionCompletionHandler)handler
{
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
      NSError *error = nil;
      id<MTLRenderPipelineState> p = [self newRenderPipelineStateWithTileDescriptor:d options:options reflection:NULL error:&error];
      handler(p, nil, error);
    });
}
- (void)newRenderPipelineStateWithMeshDescriptor:(MTLMeshRenderPipelineDescriptor *)d options:(MTLPipelineOption)options
                               completionHandler:(MTLNewRenderPipelineStateWithReflectionCompletionHandler)handler
{
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
      NSError *error = nil;
      id<MTLRenderPipelineState> p = [self newRenderPipelineStateWithMeshDescriptor:d options:options reflection:NULL error:&error];
      handler(p, nil, error);
    });
}

- (MTLSize)sparseTileSizeWithTextureType:(MTLTextureType)type pixelFormat:(MTLPixelFormat)format sampleCount:(NSUInteger)samples { return MTLSizeMake(0, 0, 0); }
- (MTLSize)sparseTileSizeWithTextureType:(MTLTextureType)type pixelFormat:(MTLPixelFormat)format sampleCount:(NSUInteger)samples sparsePageSize:(MTLSparsePageSize)size
{
    return MTLSizeMake(0, 0, 0);
}
- (void)convertSparsePixelRegions:(const MTLRegion[])pixels toTileRegions:(MTLRegion[])tiles withTileSize:(MTLSize)size
                    alignmentMode:(MTLSparseTextureRegionAlignmentMode)mode numRegions:(NSUInteger)count
{
    memset(tiles, 0, count * sizeof *tiles);
}
- (void)convertSparseTileRegions:(const MTLRegion[])tiles toPixelRegions:(MTLRegion[])pixels withTileSize:(MTLSize)size numRegions:(NSUInteger)count
{
    memset(pixels, 0, count * sizeof *pixels);
}
- (id<MTLBuffer>)newBufferWithLength:(NSUInteger)length options:(MTLResourceOptions)options placementSparsePageSize:(MTLSparsePageSize)size { return nil; }

- (MTLAccelerationStructureSizes)accelerationStructureSizesWithDescriptor:(MTLAccelerationStructureDescriptor *)d { return (MTLAccelerationStructureSizes){0}; }
- (id<MTLAccelerationStructure>)newAccelerationStructureWithSize:(NSUInteger)size { return nil; }
- (id<MTLAccelerationStructure>)newAccelerationStructureWithDescriptor:(MTLAccelerationStructureDescriptor *)d { return nil; }
- (MTLSizeAndAlign)heapAccelerationStructureSizeAndAlignWithSize:(NSUInteger)size { return (MTLSizeAndAlign){0}; }
- (MTLSizeAndAlign)heapAccelerationStructureSizeAndAlignWithDescriptor:(MTLAccelerationStructureDescriptor *)d { return (MTLSizeAndAlign){0}; }
- (id<MTLFunctionHandle>)functionHandleWithFunction:(id<MTLFunction>)function { return nil; }
- (id<MTLFunctionHandle>)functionHandleWithBinaryFunction:(id<MTL4BinaryFunction>)function { return nil; }

- (MTLSizeAndAlign)tensorSizeAndAlignWithDescriptor:(MTLTensorDescriptor *)d { return (MTLSizeAndAlign){0}; }
- (id<MTL4CommandAllocator>)newCommandAllocator { return nil; }
- (id<MTL4CommandAllocator>)newCommandAllocatorWithDescriptor:(MTL4CommandAllocatorDescriptor *)d error:(NSError **)error { NOT_METAL4(error); }
- (id<MTL4CommandBuffer>)newCommandBuffer { return nil; }
- (id<MTL4ArgumentTable>)newArgumentTableWithDescriptor:(MTL4ArgumentTableDescriptor *)d error:(NSError **)error { NOT_METAL4(error); }
- (id<MTLTextureViewPool>)newTextureViewPoolWithDescriptor:(MTLResourceViewPoolDescriptor *)d error:(NSError **)error { NOT_METAL4(error); }
- (id<MTL4Archive>)newArchiveWithURL:(NSURL *)url error:(NSError **)error { NOT_METAL4(error); }
- (id<MTL4PipelineDataSetSerializer>)newPipelineDataSetSerializerWithDescriptor:(MTL4PipelineDataSetSerializerDescriptor *)d { return nil; }
- (id<MTL4CounterHeap>)newCounterHeapWithDescriptor:(MTL4CounterHeapDescriptor *)d error:(NSError **)error { NOT_METAL4(error); }
- (NSUInteger)sizeOfCounterHeapEntry:(MTL4CounterHeapType)type { return 0; }
- (id<MTLTensor>)newTensorWithDescriptor:(MTLTensorDescriptor *)d error:(NSError **)error { NOT_METAL4(error); }
- (id<MTL4CommandQueue>)newMTL4CommandQueue { return nil; }
- (id<MTL4CommandQueue>)newMTL4CommandQueueWithDescriptor:(MTL4CommandQueueDescriptor *)d error:(NSError **)error { NOT_METAL4(error); }
- (id<MTL4Compiler>)newCompilerWithDescriptor:(MTL4CompilerDescriptor *)d error:(NSError **)error { NOT_METAL4(error); }

@end

@implementation FinchMTLBuffer (Optional)
- (id<MTLTensor>)newTensorWithDescriptor:(MTLTensorDescriptor *)d offset:(NSUInteger)offset error:(NSError **)error { NOT_METAL4(error); }
@end

@implementation FinchMTLCommandBuffer (Optional)
- (id<MTLAccelerationStructureCommandEncoder>)accelerationStructureCommandEncoderWithDescriptor:(MTLAccelerationStructurePassDescriptor *)d { return nil; }
@end

@implementation FinchMTLComputePipelineState (Optional)
- (id<MTLFunctionHandle>)functionHandleWithBinaryFunction:(id<MTL4BinaryFunction>)function { return nil; }
- (id<MTLComputePipelineState>)newComputePipelineStateWithBinaryFunctions:(NSArray<id<MTL4BinaryFunction>> *)functions error:(NSError **)error { NOT_METAL4(error); }
@end

@implementation FinchMTLRenderPipelineState (Optional)
- (id<MTLFunctionHandle>)functionHandleWithName:(NSString *)name stage:(MTLRenderStages)stage { return nil; }
- (id<MTLFunctionHandle>)functionHandleWithBinaryFunction:(id<MTL4BinaryFunction>)function stage:(MTLRenderStages)stage { return nil; }
- (id<MTLRenderPipelineState>)newRenderPipelineStateWithBinaryFunctions:(MTL4RenderPipelineBinaryFunctionsDescriptor *)functions error:(NSError **)error { NOT_METAL4(error); }
- (MTL4PipelineDescriptor *)newRenderPipelineDescriptorForSpecialization { return nil; }
@end

/* The tables and structures of a stage. */
#define TABLES(Stage)                                                                                                                          \
    -(void)set##Stage##VisibleFunctionTable : (id<MTLVisibleFunctionTable>)table atBufferIndex : (NSUInteger)index {}                          \
    -(void)set##Stage##VisibleFunctionTables : (const id<MTLVisibleFunctionTable>[])tables withBufferRange : (NSRange)range {}                 \
    -(void)set##Stage##IntersectionFunctionTable : (id<MTLIntersectionFunctionTable>)table atBufferIndex : (NSUInteger)index {}                \
    -(void)set##Stage##IntersectionFunctionTables : (const id<MTLIntersectionFunctionTable>[])tables withBufferRange : (NSRange)range {}       \
    -(void)set##Stage##AccelerationStructure : (id<MTLAccelerationStructure>)structure atBufferIndex : (NSUInteger)index {}

/* A stage without functions. */
#define ARGUMENTS(Stage)                                                                                                                       \
    -(void)set##Stage##Bytes : (const void *)bytes length : (NSUInteger)length atIndex : (NSUInteger)index {}                                  \
    -(void)set##Stage##Buffer : (id<MTLBuffer>)buffer offset : (NSUInteger)offset atIndex : (NSUInteger)index {}                               \
    -(void)set##Stage##BufferOffset : (NSUInteger)offset atIndex : (NSUInteger)index {}                                                        \
    -(void)set##Stage##Buffers : (const id<MTLBuffer>[])buffers offsets : (const NSUInteger[])offsets withRange : (NSRange)range {}            \
    -(void)set##Stage##Texture : (id<MTLTexture>)texture atIndex : (NSUInteger)index {}                                                        \
    -(void)set##Stage##Textures : (const id<MTLTexture>[])textures withRange : (NSRange)range {}                                               \
    -(void)set##Stage##SamplerState : (id<MTLSamplerState>)sampler atIndex : (NSUInteger)index {}                                              \
    -(void)set##Stage##SamplerStates : (const id<MTLSamplerState>[])samplers withRange : (NSRange)range {}                                     \
    -(void)set##Stage##SamplerState : (id<MTLSamplerState>)sampler lodMinClamp : (float)low lodMaxClamp : (float)high atIndex : (NSUInteger)i {} \
    -(void)set##Stage##SamplerStates : (const id<MTLSamplerState>[])samplers lodMinClamps : (const float[])lows lodMaxClamps : (const float[])highs withRange : (NSRange)range {}

@implementation FinchMTLComputeEncoder (Optional)
TABLES()
/* (Only for imageblocks, which no kernel here can have.) */
- (void)setImageblockWidth:(NSUInteger)width height:(NSUInteger)height {}
- (void)sampleCountersInBuffer:(id<MTLCounterSampleBuffer>)to atSampleIndex:(NSUInteger)index withBarrier:(BOOL)barrier {}
@end

@implementation FinchMTLBlitEncoder (Optional)
- (void)sampleCountersInBuffer:(id<MTLCounterSampleBuffer>)to atSampleIndex:(NSUInteger)index withBarrier:(BOOL)barrier {}
- (void)resolveCounters:(id<MTLCounterSampleBuffer>)from inRange:(NSRange)range destinationBuffer:(id<MTLBuffer>)to destinationOffset:(NSUInteger)offset {}
- (void)copyFromTensor:(id<MTLTensor>)from sourceOrigin:(MTLTensorExtents *)origin sourceDimensions:(MTLTensorExtents *)size toTensor:(id<MTLTensor>)to
     destinationOrigin:(MTLTensorExtents *)at destinationDimensions:(MTLTensorExtents *)toSize {}
- (void)getTextureAccessCounters:(id<MTLTexture>)texture region:(MTLRegion)region mipLevel:(NSUInteger)level slice:(NSUInteger)slice resetCounters:(BOOL)reset
                  countersBuffer:(id<MTLBuffer>)to countersBufferOffset:(NSUInteger)offset {}
- (void)resetTextureAccessCounters:(id<MTLTexture>)texture region:(MTLRegion)region mipLevel:(NSUInteger)level slice:(NSUInteger)slice {}
@end

@implementation FinchMTLRenderEncoder (Optional)
TABLES(Vertex)
TABLES(Fragment)
TABLES(Tile)
ARGUMENTS(Object)
ARGUMENTS(Mesh)
ARGUMENTS(Tile)
- (void)setObjectThreadgroupMemoryLength:(NSUInteger)length atIndex:(NSUInteger)index {}
- (void)setThreadgroupMemoryLength:(NSUInteger)length offset:(NSUInteger)offset atIndex:(NSUInteger)index {}
- (void)sampleCountersInBuffer:(id<MTLCounterSampleBuffer>)to atSampleIndex:(NSUInteger)index withBarrier:(BOOL)barrier {}

- (void)drawMeshThreadgroups:(MTLSize)n threadsPerObjectThreadgroup:(MTLSize)object threadsPerMeshThreadgroup:(MTLSize)mesh { [self failUnsupported:@"mesh shaders"]; }
- (void)drawMeshThreads:(MTLSize)n threadsPerObjectThreadgroup:(MTLSize)object threadsPerMeshThreadgroup:(MTLSize)mesh { [self failUnsupported:@"mesh shaders"]; }
- (void)drawMeshThreadgroupsWithIndirectBuffer:(id<MTLBuffer>)buffer indirectBufferOffset:(NSUInteger)offset threadsPerObjectThreadgroup:(MTLSize)object
                     threadsPerMeshThreadgroup:(MTLSize)mesh
{
    [self failUnsupported:@"mesh shaders"];
}
- (void)dispatchThreadsPerTile:(MTLSize)n { [self failUnsupported:@"tile shaders"]; }
- (void)setColorAttachmentMap:(MTLLogicalToPhysicalColorAttachmentMap *)map
{
    if (map)
        [self failUnsupported:@"color attachment maps"];
}
@end
