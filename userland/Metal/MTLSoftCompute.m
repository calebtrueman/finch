/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The software Metal device's compute pipelines and their encoder. */
#import "MTLSoft.h"

@implementation FinchMTLProgram
- (void)dealloc { soft_program_free(_program); }
@end

@interface FinchMTLComputePipelineState : NSObject <MTLComputePipelineState> {
@public
    FinchMTLProgram *_program;
    SoftStageIn _stageIn;
    BOOL _hasStageIn;
}
@end

@implementation FinchMTLComputePipelineState {
    NSString *_label;
    NSUInteger _most;
    MTLSize _required;
    BOOL _indirect;
    MTLComputePipelineReflection *_reflection;
}
- (instancetype)initWithDescriptor:(MTLComputePipelineDescriptor *)d error:(NSError **)error
{
    FinchMTLFunction *f = (FinchMTLFunction *)d.computeFunction;
    NSString *wrong = !f ? @"no function was given" : f->_type != MTLFunctionTypeKernel ? @"the function isn't a kernel" : nil;
    if (wrong) {
        if (error)
            *error = FinchMTLError(MTLLibraryErrorDomain, MTLLibraryErrorUnsupported, wrong);
        return nil;
    }
    SoftProgram *p = [f newProgram:error];
    if (!p)
        return nil;
    if (!(self = [super init]))
        return nil;
    _program = [[FinchMTLProgram alloc] init];
    _program->_program = p;
    if (d.stageInputDescriptor) {
        for (unsigned i = 0; i < 31; i++) {
            MTLAttributeDescriptor *a = d.stageInputDescriptor.attributes[i];
            MTLBufferLayoutDescriptor *l = d.stageInputDescriptor.layouts[i];
            _hasStageIn |= a.format != MTLAttributeFormatInvalid;   /* (one that says nothing is none) */
            if (a.bufferIndex < 31)
                _stageIn.attributes[i] = (SoftAttribute){(uint8_t)a.format, (uint8_t)a.bufferIndex, (uint32_t)a.offset};
            _stageIn.layouts[i] = (SoftLayout){(uint32_t)l.stride, (uint32_t)l.stepFunction, (uint32_t)l.stepRate};
        }
        _stageIn.index_bytes = d.stageInputDescriptor.indexType == MTLIndexTypeUInt32 ? 4 : 2;
        _stageIn.index_buffer = (uint8_t)MIN(d.stageInputDescriptor.indexBufferIndex, 30u);
    }
    char what[256] = "";
    if (!soft_program_check_stage_in(p, _hasStageIn ? &_stageIn : NULL, what, sizeof what)) {
        if (error)
            *error = FinchMTLError(MTLLibraryErrorDomain, MTLLibraryErrorUnsupported, @(what));
        return nil;
    }
    _label = [d.label copy];
    _required = d.requiredThreadsPerThreadgroup;
    _indirect = d.supportIndirectCommandBuffers;
    _most = soft_program_max_threads(p) ?: 1024;
    if (d.maxTotalThreadsPerThreadgroup)
        _most = MIN(_most, d.maxTotalThreadsPerThreadgroup);
    _reflection = [[MTLComputePipelineReflection alloc] init];
    NSArray *bindings = FinchMTLBindings(f, p);
    [_reflection setValue:bindings forKey:@"bindings"];
    [_reflection setValue:bindings forKey:@"arguments"];
    return self;
}
- (id<MTLDevice>)device { return FinchMTLDevice.shared; }
- (NSString *)label { return _label; }
- (NSUInteger)allocatedSize { return 0; }
- (NSUInteger)maxTotalThreadsPerThreadgroup { return _most; }
- (NSUInteger)threadExecutionWidth { return SOFT_WAVE; }
- (NSUInteger)staticThreadgroupMemoryLength { return (soft_program_threadgroup_bytes(_program->_program) + 15) & ~15ul; }
- (NSUInteger)imageblockMemoryLengthForDimensions:(MTLSize)size { return 0; }
- (BOOL)supportIndirectCommandBuffers { return _indirect; }
- (MTLResourceID)gpuResourceID { return (MTLResourceID){0}; }
- (MTLShaderValidation)shaderValidation { return MTLShaderValidationDefault; }
- (MTLSize)requiredThreadsPerThreadgroup { return _required; }
- (MTLComputePipelineReflection *)reflection { return _reflection; }
- (id<MTLFunctionHandle>)functionHandleWithFunction:(id<MTLFunction>)function { return nil; }
- (id<MTLFunctionHandle>)functionHandleWithName:(NSString *)name { return nil; }
- (id<MTLVisibleFunctionTable>)newVisibleFunctionTableWithDescriptor:(MTLVisibleFunctionTableDescriptor *)d { return nil; }
- (id<MTLIntersectionFunctionTable>)newIntersectionFunctionTableWithDescriptor:(MTLIntersectionFunctionTableDescriptor *)d { return nil; }
- (id<MTLComputePipelineState>)newComputePipelineStateWithAdditionalBinaryFunctions:(NSArray<id<MTLFunction>> *)functions error:(NSError **)error
{
    if (error)
        *error = FinchMTLUnsupported(@"function pointers");
    return nil;
}
@end

@implementation FinchMTLDevice (Compute)
- (id<MTLComputePipelineState>)newComputePipelineStateWithDescriptor:(MTLComputePipelineDescriptor *)d options:(MTLPipelineOption)options
                                                          reflection:(MTLAutoreleasedComputePipelineReflection *)reflection error:(NSError **)error
{
    FinchMTLComputePipelineState *p = [[FinchMTLComputePipelineState alloc] initWithDescriptor:d error:error];
    if (p && reflection)
        *reflection = p.reflection;
    return p;
}
- (id<MTLComputePipelineState>)newComputePipelineStateWithFunction:(id<MTLFunction>)function options:(MTLPipelineOption)options
                                                        reflection:(MTLAutoreleasedComputePipelineReflection *)reflection error:(NSError **)error
{
    MTLComputePipelineDescriptor *d = [[MTLComputePipelineDescriptor alloc] init];
    d.computeFunction = function;
    return [self newComputePipelineStateWithDescriptor:d options:options reflection:reflection error:error];
}
- (id<MTLComputePipelineState>)newComputePipelineStateWithFunction:(id<MTLFunction>)function error:(NSError **)error
{
    return [self newComputePipelineStateWithFunction:function options:MTLPipelineOptionNone reflection:NULL error:error];
}
- (void)newComputePipelineStateWithDescriptor:(MTLComputePipelineDescriptor *)d options:(MTLPipelineOption)options
                            completionHandler:(MTLNewComputePipelineStateWithReflectionCompletionHandler)handler
{
    d = [d copy];
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
      NSError *error = nil;
      id<MTLComputePipelineState> p = [self newComputePipelineStateWithDescriptor:d options:options reflection:NULL error:&error];
      handler(p, options ? p.reflection : nil, error);
    });
}
- (void)newComputePipelineStateWithFunction:(id<MTLFunction>)function options:(MTLPipelineOption)options
                          completionHandler:(MTLNewComputePipelineStateWithReflectionCompletionHandler)handler
{
    MTLComputePipelineDescriptor *d = [[MTLComputePipelineDescriptor alloc] init];
    d.computeFunction = function;
    [self newComputePipelineStateWithDescriptor:d options:options completionHandler:handler];
}
- (void)newComputePipelineStateWithFunction:(id<MTLFunction>)function completionHandler:(MTLNewComputePipelineStateCompletionHandler)handler
{
    [self newComputePipelineStateWithFunction:function options:MTLPipelineOptionNone
                            completionHandler:^(id<MTLComputePipelineState> p, MTLComputePipelineReflection *r, NSError *error) { handler(p, error); }];
}
@end

/* --- what's set for a stage --- */

void
FinchMTLSetBuffer(SoftArguments *a, FinchMTLCommandBuffer *owner, id<MTLBuffer> buffer, NSUInteger offset, NSUInteger stride, NSUInteger index)
{
    if (index >= 31)
        return;
    a->buffers[index] = buffer ? buffer.gpuAddress + offset : 0;
    a->starts[index] = buffer ? buffer.gpuAddress : 0;
    a->strides[index] = stride == MTLAttributeStrideStatic ? ~0u : (uint32_t)stride;
    [owner keep:buffer];
}
void
FinchMTLSetBytes(SoftArguments *a, FinchMTLCommandBuffer *owner, const void *bytes, NSUInteger length, NSUInteger stride, NSUInteger index)
{
    if (index >= 31)
        return;
    a->starts[index] = a->buffers[index] = (uint64_t)[owner copyBytes:bytes length:length];
    a->strides[index] = stride == MTLAttributeStrideStatic ? ~0u : (uint32_t)stride;
}
void
FinchMTLSetTexture(SoftArguments *a, FinchMTLCommandBuffer *owner, id<MTLTexture> texture, NSUInteger index)
{
    if (index >= 128)
        return;
    a->textures[index] = texture ? ((FinchMTLTexture *)texture)->_handle : 0;
    [owner keep:texture];
}
void
FinchMTLSetSampler(SoftArguments *a, FinchMTLCommandBuffer *owner, id<MTLSamplerState> sampler, NSUInteger index)
{
    if (index >= 16)
        return;
    a->samplers[index] = sampler ? ((FinchMTLSamplerState *)sampler)->_handle : 0;
    [owner keep:sampler];
}

/* --- the encoder --- */

@implementation FinchMTLComputeEncoder {
    SoftArguments _set;
    FinchMTLComputePipelineState *_pipeline;
    uint32_t _region[6];
}
@synthesize dispatchType = _dispatchType;
- (void)setComputePipelineState:(id<MTLComputePipelineState>)state
{
    _pipeline = (FinchMTLComputePipelineState *)state;
    [_buffer keep:state];
}
- (void)setBytes:(const void *)bytes length:(NSUInteger)length atIndex:(NSUInteger)index
{
    FinchMTLSetBytes(&_set, _buffer, bytes, length, MTLAttributeStrideStatic, index);
}
- (void)setBytes:(const void *)bytes length:(NSUInteger)length attributeStride:(NSUInteger)stride atIndex:(NSUInteger)index
{
    FinchMTLSetBytes(&_set, _buffer, bytes, length, stride, index);
}
- (void)setBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    FinchMTLSetBuffer(&_set, _buffer, buffer, offset, MTLAttributeStrideStatic, index);
}
- (void)setBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset attributeStride:(NSUInteger)stride atIndex:(NSUInteger)index
{
    FinchMTLSetBuffer(&_set, _buffer, buffer, offset, stride, index);
}
- (void)setBufferOffset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    if (index < 31 && _set.starts[index])
        _set.buffers[index] = _set.starts[index] + offset;
}
- (void)setBufferOffset:(NSUInteger)offset attributeStride:(NSUInteger)stride atIndex:(NSUInteger)index
{
    [self setBufferOffset:offset atIndex:index];
    if (index < 31)
        _set.strides[index] = (uint32_t)stride;
}
- (void)setBuffers:(const id<MTLBuffer>[])buffers offsets:(const NSUInteger[])offsets withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++)
        [self setBuffer:buffers[i] offset:offsets[i] atIndex:range.location + i];
}
- (void)setBuffers:(const id<MTLBuffer>[])buffers offsets:(const NSUInteger[])offsets attributeStrides:(const NSUInteger[])strides withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++)
        [self setBuffer:buffers[i] offset:offsets[i] attributeStride:strides[i] atIndex:range.location + i];
}
- (void)setTexture:(id<MTLTexture>)texture atIndex:(NSUInteger)index { FinchMTLSetTexture(&_set, _buffer, texture, index); }
- (void)setTextures:(const id<MTLTexture>[])textures withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++)
        [self setTexture:textures[i] atIndex:range.location + i];
}
- (void)setSamplerState:(id<MTLSamplerState>)sampler atIndex:(NSUInteger)index { FinchMTLSetSampler(&_set, _buffer, sampler, index); }
- (void)setSamplerStates:(const id<MTLSamplerState>[])samplers withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++)
        [self setSamplerState:samplers[i] atIndex:range.location + i];
}
- (void)setSamplerState:(id<MTLSamplerState>)sampler lodMinClamp:(float)low lodMaxClamp:(float)high atIndex:(NSUInteger)index
{
    [self setSamplerState:[(FinchMTLSamplerState *)sampler withMinClamp:low maxClamp:high] atIndex:index];
}
- (void)setSamplerStates:(const id<MTLSamplerState>[])samplers lodMinClamps:(const float[])lows lodMaxClamps:(const float[])highs withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++)
        [self setSamplerState:samplers[i] lodMinClamp:lows[i] lodMaxClamp:highs[i] atIndex:range.location + i];
}
- (void)setThreadgroupMemoryLength:(NSUInteger)length atIndex:(NSUInteger)index
{
    if (index < 31)
        _set.threadgroup[index] = (uint32_t)length;
}
- (void)setStageInRegion:(MTLRegion)r
{
    uint32_t v[6] = {(uint32_t)r.origin.x, (uint32_t)r.origin.y, (uint32_t)r.origin.z, (uint32_t)r.size.width, (uint32_t)r.size.height, (uint32_t)r.size.depth};
    memcpy(_region, v, sizeof v);
}

/* Work out the grid when the buffer runs: it may be in a buffer that's written until then. */
- (void)dispatch:(void (^)(SoftGrid *grid))fill
{
    if (!_pipeline)
        return;
    const SoftArguments *a = [_buffer copyBytes:&_set length:sizeof _set];
    FinchMTLComputePipelineState *pipeline = _pipeline;
    SoftGrid base = {};
    memcpy(base.origin, _region, sizeof _region);
    base.stage_in = pipeline->_hasStageIn ? &pipeline->_stageIn : NULL;
    __unsafe_unretained FinchMTLCommandBuffer *buffer = _buffer;     /* (which runs this) */
    [_buffer encode:^{
      SoftGrid g = base;
      fill(&g);
      if (!soft_dispatch(pipeline->_program->_program, a, &g))
          [buffer failTimedOut];
    }];
}
- (void)dispatchThreads:(MTLSize)t threadsPerThreadgroup:(MTLSize)g
{
    [self dispatch:^(SoftGrid *grid) {
      uint32_t threads[3] = {(uint32_t)t.width, (uint32_t)t.height, (uint32_t)t.depth}, size[3] = {(uint32_t)g.width, (uint32_t)g.height, (uint32_t)g.depth};
      memcpy(grid->threads, threads, sizeof threads);
      memcpy(grid->group, size, sizeof size);
    }];
}
- (void)dispatchThreadgroups:(MTLSize)n threadsPerThreadgroup:(MTLSize)g
{
    [self dispatchThreads:MTLSizeMake(n.width * g.width, n.height * g.height, n.depth * g.depth) threadsPerThreadgroup:g];
}
- (void)dispatchThreadgroupsWithIndirectBuffer:(id<MTLBuffer>)buffer indirectBufferOffset:(NSUInteger)offset threadsPerThreadgroup:(MTLSize)g
{
    FinchMTLBuffer *b = (FinchMTLBuffer *)buffer;
    if (!b || offset + 12 > b->_size)
        return;
    [_buffer keep:b];
    const uint8_t *from = b->_base + offset;
    [self dispatch:^(SoftGrid *grid) {
      uint32_t n[3], size[3] = {(uint32_t)g.width, (uint32_t)g.height, (uint32_t)g.depth};
      memcpy(n, from, sizeof n);
      for (int i = 0; i < 3; i++)
          grid->group[i] = size[i], grid->threads[i] = n[i] * size[i];
    }];
}
/* (Dispatches run one after another, with all of memory there.) */
- (void)memoryBarrierWithScope:(MTLBarrierScope)scope {}
- (void)memoryBarrierWithResources:(const id<MTLResource>[])resources count:(NSUInteger)count {}
- (void)useResource:(id<MTLResource>)resource usage:(MTLResourceUsage)usage { [_buffer keep:resource]; }
- (void)useResources:(const id<MTLResource>[])resources count:(NSUInteger)count usage:(MTLResourceUsage)usage
{
    for (NSUInteger i = 0; i < count; i++)
        [_buffer keep:resources[i]];
}
- (void)useHeap:(id<MTLHeap>)heap { [_buffer keep:heap]; }
- (void)useHeaps:(const id<MTLHeap>[])heaps count:(NSUInteger)count
{
    for (NSUInteger i = 0; i < count; i++)
        [_buffer keep:heaps[i]];
}
@end

@implementation FinchMTLCommandBuffer (Compute)
- (id<MTLComputeCommandEncoder>)computeCommandEncoder { return [self computeCommandEncoderWithDispatchType:MTLDispatchTypeSerial]; }
- (id<MTLComputeCommandEncoder>)computeCommandEncoderWithDispatchType:(MTLDispatchType)type
{
    FinchMTLComputeEncoder *e = [[FinchMTLComputeEncoder alloc] initWithBuffer:self];
    e.dispatchType = type;
    return [self begin:e];
}
- (id<MTLComputeCommandEncoder>)computeCommandEncoderWithDescriptor:(MTLComputePassDescriptor *)d { return [self computeCommandEncoderWithDispatchType:d.dispatchType]; }
@end
