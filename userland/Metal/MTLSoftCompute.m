/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The software Metal device's compute pipelines and their encoder. */
#import "MTLSoft.h"

@implementation FinchMTLProgram
- (void)dealloc { soft_program_free(_program); }
@end

@implementation FinchMTLComputePipelineState {
    NSString *_label;
    NSUInteger _most;
    MTLSize _required;
    BOOL _indirect;
    MTLComputePipelineReflection *_reflection;
    FinchMTLLinks *_links;
    MTLComputePipelineDescriptor *_descriptor;      /* (when functions may be added) */
}
- (instancetype)initWithDescriptor:(MTLComputePipelineDescriptor *)d error:(NSError **)error
{
    FinchMTLLinks *links = [[FinchMTLLinks alloc] initWithFunctions:d.linkedFunctions depth:d.maxCallStackDepth error:error];
    return links ? [self initWithDescriptor:d links:links error:error] : nil;
}
- (instancetype)initWithDescriptor:(MTLComputePipelineDescriptor *)d links:(FinchMTLLinks *)links error:(NSError **)error
{
    FinchMTLFunction *f = (FinchMTLFunction *)d.computeFunction;
    NSString *wrong = !f ? @"no function was given" : f->_type != MTLFunctionTypeKernel ? @"the function isn't a kernel" : nil;
    if (wrong) {
        if (error)
            *error = FinchMTLError(MTLLibraryErrorDomain, MTLLibraryErrorUnsupported, wrong);
        return nil;
    }
    SoftProgram *p = [f newProgramWithLibraries:[d.preloadedLibraries ?: @[] arrayByAddingObjectsFromArray:d.insertLibraries ?: @[]] links:links error:error];
    if (!p)
        return nil;
    if (!(self = [super init]))
        return nil;
    _links = links;
    if (d.supportAddingBinaryFunctions)
        _descriptor = [d copy];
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
    uint8_t from[31];
    NSUInteger strides[31];
    for (unsigned i = 0; i < 31; i++) {
        MTLAttributeDescriptor *a = d.stageInputDescriptor.attributes[i];
        from[i] = d.stageInputDescriptor && a.format != MTLAttributeFormatInvalid ? (uint8_t)MIN(a.bufferIndex, 31u) : 31, strides[i] = d.stageInputDescriptor.layouts[i].stride;
    }
    NSArray *bindings = [FinchMTLFetchedBindings(f, @"stageInBuffer", from, strides) arrayByAddingObjectsFromArray:FinchMTLBindings(f, p)];
    [_reflection setValue:bindings forKey:@"bindings"];
    [_reflection setValue:bindings forKey:@"arguments"];
    if (_indirect && !FinchMTLOnlyBuffers(bindings)) {
        if (error)
            *error = FinchMTLError(MTLLibraryErrorDomain, MTLLibraryErrorCompileFailure, @"Compute function cannot be used with indirect command buffers");
        return nil;
    }
    if (_indirect)
        _handle = soft_handle_new(SOFT_HANDLE_COMPUTE_PIPELINE, (__bridge const void *)self);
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
- (MTLResourceID)gpuResourceID { return (MTLResourceID){_handle}; }
- (void)dealloc { soft_handle_free(_handle); }
- (MTLShaderValidation)shaderValidation { return MTLShaderValidationDefault; }
- (MTLSize)requiredThreadsPerThreadgroup { return _required; }
- (MTLComputePipelineReflection *)reflection { return _reflection; }
- (id<MTLFunctionHandle>)functionHandleWithFunction:(id<MTLFunction>)function { return [_links handleOf:function]; }
- (id<MTLFunctionHandle>)functionHandleWithName:(NSString *)name { return [_links handleNamed:name]; }
- (id<MTLVisibleFunctionTable>)newVisibleFunctionTableWithDescriptor:(MTLVisibleFunctionTableDescriptor *)d { return FinchMTLVisibleFunctionTableNew(d); }
- (id<MTLIntersectionFunctionTable>)newIntersectionFunctionTableWithDescriptor:(MTLIntersectionFunctionTableDescriptor *)d { return nil; }
- (id<MTLComputePipelineState>)newComputePipelineStateWithAdditionalBinaryFunctions:(NSArray<id<MTLFunction>> *)functions error:(NSError **)error
{
    if (!_descriptor) {
        if (error)
            *error = FinchMTLError(MTLLibraryErrorDomain, MTLLibraryErrorUnsupported, @"The pipeline wasn't made with supportAddingBinaryFunctions.");
        return nil;
    }
    FinchMTLLinks *links = [_links with:functions error:error];
    return links ? [[FinchMTLComputePipelineState alloc] initWithDescriptor:_descriptor links:links error:error] : nil;
}
@end

@implementation FinchMTLDevice (Compute)
- (id<MTLComputePipelineState>)newComputePipelineStateWithDescriptor:(MTLComputePipelineDescriptor *)d options:(MTLPipelineOption)options
                                                          reflection:(MTLAutoreleasedComputePipelineReflection *)reflection error:(NSError **)error
{
    if (!FinchMTLInArchives(d, options, error))
        return nil;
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
    const uint8_t *_regionFrom;      /* or where it will be */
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
- (void)setVisibleFunctionTable:(id<MTLVisibleFunctionTable>)table atBufferIndex:(NSUInteger)index { FinchMTLSetTable(&_set, _buffer, table, index); }
- (void)setVisibleFunctionTables:(const id<MTLVisibleFunctionTable>[])tables withBufferRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++)
        [self setVisibleFunctionTable:tables[i] atBufferIndex:range.location + i];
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
    _regionFrom = NULL;
}
- (void)setStageInRegionWithIndirectBuffer:(id<MTLBuffer>)buffer indirectBufferOffset:(NSUInteger)offset
{
    FinchMTLBuffer *b = (FinchMTLBuffer *)buffer;
    if (!b || offset > b->_size || b->_size - offset < sizeof _region)
        return;
    [_buffer keep:b];
    _regionFrom = b->_base + offset;
}

- (void)executeCommandsInBuffer:(id<MTLIndirectCommandBuffer>)commands withRange:(NSRange)range
{
    [self execute:commands range:^{ return range; }];
}
- (void)executeCommandsInBuffer:(id<MTLIndirectCommandBuffer>)commands indirectBuffer:(id<MTLBuffer>)buffer indirectBufferOffset:(NSUInteger)offset
{
    [self execute:commands range:FinchMTLRangeIn(_buffer, buffer, offset)];
}
- (void)execute:(id<MTLIndirectCommandBuffer>)commands range:(NSRange (^)(void))range
{
    FinchMTLCommands *all = (FinchMTLCommands *)commands;
    if (!all || !range)
        return;
    const SoftArguments *set = [_buffer copyBytes:&_set length:sizeof _set];
    FinchMTLComputePipelineState *own = _pipeline;
    [_buffer keep:all];
    __unsafe_unretained FinchMTLCommandBuffer *buffer = _buffer;     /* (which runs this) */
    [_buffer encode:^{
      NSRange r = NSIntersectionRange(range(), NSMakeRange(0, all->_commands.count));
      for (NSUInteger i = r.location; i < NSMaxRange(r); i++) {
          SoftCommand *c = soft_command(&all->_commands, i);
          FinchMTLComputePipelineState *p = all->_inheritsPipeline ? own : (__bridge FinchMTLComputePipelineState *)soft_handle_get(c->pipeline, SOFT_HANDLE_COMPUTE_PIPELINE);
          if (!p || (c->kind != SOFT_COMMAND_THREADGROUPS && c->kind != SOFT_COMMAND_THREADS))
              continue;
          SoftArguments a = {};
          if (all->_inheritsBuffers)
              a = *set;
          else
              FinchMTLSetCommandBuffers(&a, soft_command_buffers(c), all->_commands.buffers);
          for (uint32_t k = 0; k < all->_commands.threadgroups; k++)
              if (soft_command_threadgroups(&all->_commands, c)[k])
                  a.threadgroup[k] = soft_command_threadgroups(&all->_commands, c)[k];
          SoftGrid g = {.stage_in = p->_hasStageIn ? &p->_stageIn : NULL};
          memcpy(g.origin, c->region, sizeof c->region);
          for (int k = 0; k < 3; k++)
              g.group[k] = c->group[k], g.threads[k] = c->grid[k] * (c->kind == SOFT_COMMAND_THREADGROUPS ? c->group[k] : 1);
          if (!soft_dispatch(p->_program->_program, &a, &g))
              return [buffer failTimedOut];
      }
    }];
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
    const uint8_t *region = _regionFrom;
    base.stage_in = pipeline->_hasStageIn ? &pipeline->_stageIn : NULL;
    __unsafe_unretained FinchMTLCommandBuffer *buffer = _buffer;     /* (which runs this) */
    [_buffer encode:^{
      SoftGrid g = base;
      if (region)
          memcpy(g.origin, region, sizeof _region);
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
