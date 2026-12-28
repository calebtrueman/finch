/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The software Metal device's indirect command buffers: draws and dispatches encoded ahead, by the CPU
   here or by shaders (Soft/commands.cpp), which the render and compute encoders run. */
#import "MTLSoft.h"

void
FinchMTLSetCommandBuffers(SoftArguments *to, const SoftCommandBinding *from, unsigned count)
{
    for (unsigned i = 0; i < count; i++)
        to->buffers[i] = to->starts[i] = from[i].address, to->strides[i] = from[i].stride;
}

NSRange (^FinchMTLRangeIn(FinchMTLCommandBuffer *owner, id<MTLBuffer> buffer, NSUInteger offset))(void)
{
    FinchMTLBuffer *b = (FinchMTLBuffer *)buffer;
    if (!b || offset + sizeof(MTLIndirectCommandBufferExecutionRange) > b->_size)
        return nil;
    [owner keep:b];
    return ^{
      MTLIndirectCommandBufferExecutionRange r;
      memcpy(&r, b->_base + offset, sizeof r);
      return NSMakeRange(r.location, r.length);
    };
}

BOOL
FinchMTLOnlyBuffers(NSArray *bindings)
{
    for (id<MTLBinding> b in bindings)
        if (b.used && (b.type == MTLBindingTypeTexture || b.type == MTLBindingTypeSampler))
            return NO;
    return YES;
}

/* --- one command, as the CPU encodes it --- */

@interface FinchMTLCommand : NSObject {
@public
    FinchMTLCommands *_owner;
    SoftCommand *_c;
    NSUInteger _index;
}
@end
@implementation FinchMTLCommand
- (void)reset { soft_command_reset(&_owner->_commands, _index); }
/* (Commands run one after another.) */
- (void)setBarrier {}
- (void)clearBarrier {}
- (void)set:(id<MTLBuffer>)buffer offset:(NSUInteger)offset stride:(NSUInteger)stride at:(NSUInteger)index of:(NSUInteger)most from:(NSUInteger)first
{
    if (index < most)
        soft_command_buffers(_c)[first + index] =
            (SoftCommandBinding){buffer ? buffer.gpuAddress + offset : 0, stride == MTLAttributeStrideStatic ? ~0u : (uint32_t)stride};
}
@end

@interface FinchMTLRenderCommand : FinchMTLCommand <MTLIndirectRenderCommand>
@end
@implementation FinchMTLRenderCommand
- (void)setRenderPipelineState:(id<MTLRenderPipelineState>)state { _c->pipeline = state.gpuResourceID._impl; }
- (void)setVertexBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    [self set:buffer offset:offset stride:MTLAttributeStrideStatic at:index of:_owner->_commands.buffers from:0];
}
- (void)setVertexBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset attributeStride:(NSUInteger)stride atIndex:(NSUInteger)index
{
    [self set:buffer offset:offset stride:stride at:index of:_owner->_commands.buffers from:0];
}
- (void)setFragmentBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    [self set:buffer offset:offset stride:MTLAttributeStrideStatic at:index of:_owner->_commands.fragments from:_owner->_commands.buffers];
}
- (void)drawPrimitives:(MTLPrimitiveType)type vertexStart:(NSUInteger)start vertexCount:(NSUInteger)count instanceCount:(NSUInteger)instances baseInstance:(NSUInteger)base
{
    _c->kind = SOFT_COMMAND_DRAW, _c->primitive = (uint8_t)type;
    _c->start = (uint32_t)start, _c->count = (uint32_t)count, _c->instances = (uint32_t)instances, _c->base_instance = (uint32_t)base;
}
- (void)drawIndexedPrimitives:(MTLPrimitiveType)type indexCount:(NSUInteger)count indexType:(MTLIndexType)indexType indexBuffer:(id<MTLBuffer>)indices
            indexBufferOffset:(NSUInteger)offset instanceCount:(NSUInteger)instances baseVertex:(NSInteger)baseVertex baseInstance:(NSUInteger)base
{
    _c->kind = SOFT_COMMAND_DRAW_INDEXED, _c->primitive = (uint8_t)type;
    _c->indices = indices ? indices.gpuAddress + offset : 0, _c->index_bytes = indexType == MTLIndexTypeUInt16 ? 2 : 4;
    _c->count = (uint32_t)count, _c->instances = (uint32_t)instances, _c->base_vertex = (int32_t)baseVertex, _c->base_instance = (uint32_t)base;
}
- (void)drawPatches:(NSUInteger)points patchStart:(NSUInteger)start patchCount:(NSUInteger)count patchIndexBuffer:(id<MTLBuffer>)indices patchIndexBufferOffset:(NSUInteger)offset
                     instanceCount:(NSUInteger)instances
                      baseInstance:(NSUInteger)base
          tessellationFactorBuffer:(id<MTLBuffer>)factors
    tessellationFactorBufferOffset:(NSUInteger)factorOffset
    tessellationFactorBufferInstanceStride:(NSUInteger)stride
{
    _c->kind = SOFT_COMMAND_DRAW_PATCHES, _c->indices = 0;
    _c->points = (uint32_t)points, _c->start = (uint32_t)start, _c->count = (uint32_t)count, _c->instances = (uint32_t)instances, _c->base_instance = (uint32_t)base;
    _c->patch_indices = indices ? indices.gpuAddress + offset : 0;
    _c->factors = factors ? factors.gpuAddress + factorOffset : 0, _c->factor_stride = (uint32_t)stride, _c->factor_scale = 1;
}
- (void)drawIndexedPatches:(NSUInteger)points patchStart:(NSUInteger)start patchCount:(NSUInteger)count patchIndexBuffer:(id<MTLBuffer>)indices
            patchIndexBufferOffset:(NSUInteger)offset
           controlPointIndexBuffer:(id<MTLBuffer>)pointIndices
     controlPointIndexBufferOffset:(NSUInteger)pointOffset
                     instanceCount:(NSUInteger)instances
                      baseInstance:(NSUInteger)base
          tessellationFactorBuffer:(id<MTLBuffer>)factors
    tessellationFactorBufferOffset:(NSUInteger)factorOffset
    tessellationFactorBufferInstanceStride:(NSUInteger)stride
{
    [self drawPatches:points patchStart:start patchCount:count patchIndexBuffer:indices patchIndexBufferOffset:offset instanceCount:instances baseInstance:base
        tessellationFactorBuffer:factors tessellationFactorBufferOffset:factorOffset tessellationFactorBufferInstanceStride:stride];
    _c->kind = SOFT_COMMAND_DRAW_INDEXED_PATCHES, _c->indices = pointIndices ? pointIndices.gpuAddress + pointOffset : 0;
}
/* What macOS 26 lets commands say of how to draw is for later GPUs: the M4's do this too. */
static void __attribute__((noreturn))
not_supported(void)
{
    @throw [NSException exceptionWithName:@"APINotSupported" reason:@"API is not supported" userInfo:nil];
}
- (void)setDepthStencilState:(id<MTLDepthStencilState>)state { not_supported(); }
- (void)setDepthBias:(float)bias slopeScale:(float)slope clamp:(float)clamp { not_supported(); }
- (void)setDepthClipMode:(MTLDepthClipMode)mode { not_supported(); }
- (void)setCullMode:(MTLCullMode)mode { not_supported(); }
- (void)setFrontFacingWinding:(MTLWinding)winding { not_supported(); }
- (void)setTriangleFillMode:(MTLTriangleFillMode)mode { not_supported(); }
@end

@interface FinchMTLComputeCommand : FinchMTLCommand <MTLIndirectComputeCommand>
@end
@implementation FinchMTLComputeCommand
- (void)setComputePipelineState:(id<MTLComputePipelineState>)state { _c->pipeline = state.gpuResourceID._impl; }
- (void)setKernelBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    [self set:buffer offset:offset stride:MTLAttributeStrideStatic at:index of:_owner->_commands.buffers from:0];
}
- (void)setKernelBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset attributeStride:(NSUInteger)stride atIndex:(NSUInteger)index
{
    [self set:buffer offset:offset stride:stride at:index of:_owner->_commands.buffers from:0];
}
- (void)dispatch:(uint8_t)kind grid:(MTLSize)n group:(MTLSize)g
{
    uint32_t grid[3] = {(uint32_t)n.width, (uint32_t)n.height, (uint32_t)n.depth}, group[3] = {(uint32_t)g.width, (uint32_t)g.height, (uint32_t)g.depth};
    memcpy(_c->grid, grid, sizeof grid), memcpy(_c->group, group, sizeof group);
    _c->kind = kind;
}
- (void)concurrentDispatchThreadgroups:(MTLSize)n threadsPerThreadgroup:(MTLSize)g { [self dispatch:SOFT_COMMAND_THREADGROUPS grid:n group:g]; }
- (void)concurrentDispatchThreads:(MTLSize)n threadsPerThreadgroup:(MTLSize)g { [self dispatch:SOFT_COMMAND_THREADS grid:n group:g]; }
- (void)setThreadgroupMemoryLength:(NSUInteger)length atIndex:(NSUInteger)index
{
    if (index < _owner->_commands.threadgroups)
        soft_command_threadgroups(&_owner->_commands, _c)[index] = (uint32_t)length;
}
- (void)setStageInRegion:(MTLRegion)r
{
    uint32_t v[6] = {(uint32_t)r.origin.x, (uint32_t)r.origin.y, (uint32_t)r.origin.z, (uint32_t)r.size.width, (uint32_t)r.size.height, (uint32_t)r.size.depth};
    memcpy(_c->region, v, sizeof v);
}
@end

/* --- all of them --- */

@implementation FinchMTLCommands
- (instancetype)initWithDescriptor:(MTLIndirectCommandBufferDescriptor *)d count:(NSUInteger)count options:(MTLResourceOptions)options
{
    if (!(self = [super init]) || count > UINT32_MAX)
        return nil;
    BOOL computes = d.commandTypes & (MTLIndirectCommandTypeConcurrentDispatch | MTLIndirectCommandTypeConcurrentDispatchThreads);
    _inheritsPipeline = d.inheritPipelineState, _inheritsBuffers = d.inheritBuffers;
    _commands.count = (uint32_t)count;
    if (!_inheritsBuffers) {
        _commands.buffers = (uint32_t)MIN(computes ? d.maxKernelBufferBindCount : d.maxVertexBufferBindCount, 31u);
        _commands.fragments = computes ? 0 : (uint32_t)MIN(d.maxFragmentBufferBindCount, 31u);
    }
    _commands.threadgroups = computes ? (uint32_t)MIN(d.maxKernelThreadgroupMemoryBindCount, 31u) : 0;
    _commands.stride = (uint32_t)(sizeof(SoftCommand) + sizeof(SoftCommandBinding) * (_commands.buffers + _commands.fragments) + 4 * _commands.threadgroups + 7) & ~7u;
    _size = (count * _commands.stride + 16383) & ~16383ul;
    if (!(_memory = [[FinchMTLMemory alloc] initWithLength:MAX(_size, 16384u)]))
        return nil;
    _commands.base = _base = _memory->_bytes;
    _options = options & (MTLResourceCPUCacheModeMask | MTLResourceStorageModeMask | MTLResourceHazardTrackingModeMask);
    if (!(_options & MTLResourceHazardTrackingModeMask))
        _options |= MTLResourceHazardTrackingModeTracked;
    _handle = soft_handle_new(SOFT_HANDLE_COMMANDS, &_commands);
    return self;
}
- (void)dealloc { soft_handle_free(_handle); }
- (NSUInteger)size { return _commands.count; }
- (MTLResourceID)gpuResourceID { return (MTLResourceID){_handle}; }
- (void)resetWithRange:(NSRange)range
{
    range = NSIntersectionRange(range, NSMakeRange(0, _commands.count));
    for (NSUInteger i = range.location; i < NSMaxRange(range); i++)
        soft_command_reset(&_commands, i);
}
- (id)command:(Class)kind at:(NSUInteger)index
{
    if (index >= _commands.count)
        return nil;
    FinchMTLCommand *c = [[kind alloc] init];
    c->_owner = self, c->_c = soft_command(&_commands, index), c->_index = index;
    return c;
}
- (id<MTLIndirectRenderCommand>)indirectRenderCommandAtIndex:(NSUInteger)index { return [self command:FinchMTLRenderCommand.class at:index]; }
- (id<MTLIndirectComputeCommand>)indirectComputeCommandAtIndex:(NSUInteger)index { return [self command:FinchMTLComputeCommand.class at:index]; }
@end

@implementation FinchMTLDevice (Indirect)
- (id<MTLIndirectCommandBuffer>)newIndirectCommandBufferWithDescriptor:(MTLIndirectCommandBufferDescriptor *)d
                                                       maxCommandCount:(NSUInteger)count options:(MTLResourceOptions)options
{
    return [[FinchMTLCommands alloc] initWithDescriptor:d count:count options:options];
}
@end
