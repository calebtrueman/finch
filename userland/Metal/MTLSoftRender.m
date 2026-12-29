/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The software Metal device's render pipelines and their encoders. */
#import "MTLSoft.h"

/* --- pipelines --- */

@implementation FinchMTLRenderPipelineState {
    NSString *_label;
    FinchMTLProgram *_vertex, *_fragment;
    BOOL _indirect;
    MTLRenderPipelineReflection *_reflection;
    FinchMTLLinks *_vertexLinks, *_fragmentLinks;
    MTLRenderPipelineDescriptor *_descriptor;       /* (when functions may be added) */
}
/* A colour attachment's format as errors name it: on the M4, the one it is drawn as, whose components
   are in another order (and for RGBA16Uint, one it isn't). */
static const char *
format_name(unsigned format)
{
    static const struct { MTLPixelFormat format, drawn; } others[] = {
        {MTLPixelFormatABGR4Unorm, MTLPixelFormatA1BGR5Unorm}, {MTLPixelFormatBGR5A1Unorm, MTLPixelFormatA1BGR5Unorm},
        {MTLPixelFormatBGRA8Unorm, MTLPixelFormatRGBA8Unorm}, {MTLPixelFormatBGRA8Unorm_sRGB, MTLPixelFormatRGBA8Unorm_sRGB},
        {MTLPixelFormatBGR10A2Unorm, MTLPixelFormatRGB10A2Unorm}, {MTLPixelFormatRGBA16Uint, MTLPixelFormatRGB10A2Uint},
        {MTLPixelFormatBGR10_XR_sRGB, MTLPixelFormatBGR10_XR}};
    for (size_t i = 0; i < sizeof others / sizeof *others; i++)
        if (others[i].format == format)
            return MTLPixelFormatGetName(others[i].drawn);
    return MTLPixelFormatGetName((MTLPixelFormat)format);
}
static FinchMTLProgram *
program(id<MTLFunction> function, MTLFunctionType type, NSString *name, NSArray *libraries, FinchMTLLinks *links, NSError **error)
{
    FinchMTLFunction *f = (FinchMTLFunction *)function;
    if (f->_type != type) {
        if (error)
            *error = FinchMTLError(MTLLibraryErrorDomain, MTLLibraryErrorUnsupported, [NSString stringWithFormat:@"the function %@ isn't a %@ function", f->_name, name]);
        return nil;
    }
    SoftProgram *p = [f newProgramWithLibraries:libraries links:links error:error];
    if (!p)
        return nil;
    FinchMTLProgram *made = [[FinchMTLProgram alloc] init];
    made->_program = p;
    return made;
}
- (instancetype)initWithDescriptor:(MTLRenderPipelineDescriptor *)d error:(NSError **)error
{
    FinchMTLLinks *vertex = [[FinchMTLLinks alloc] initWithFunctions:d.vertexLinkedFunctions depth:d.maxVertexCallStackDepth error:error];
    FinchMTLLinks *fragment = vertex ? [[FinchMTLLinks alloc] initWithFunctions:d.fragmentLinkedFunctions depth:d.maxFragmentCallStackDepth error:error] : nil;
    return fragment ? [self initWithDescriptor:d vertexLinks:vertex fragmentLinks:fragment error:error] : nil;
}
- (instancetype)initWithDescriptor:(MTLRenderPipelineDescriptor *)d vertexLinks:(FinchMTLLinks *)vertexLinks fragmentLinks:(FinchMTLLinks *)fragmentLinks error:(NSError **)error
{
    if (!(self = [super init]))
        return nil;
    NSString *wrong = nil;
    if (!d.vertexFunction)
        wrong = @"no vertex function was given";
    else if (!d.rasterizationEnabled && soft_meta_count(soft_meta_at(((FinchMTLFunction *)d.vertexFunction)->_node, 1)))
        wrong = @"RasterizationEnabled is false but the vertex shader's return type is not void";
    else if (d.maxVertexAmplificationCount > 1)
        wrong = @"vertex amplification isn't supported";
    if (wrong) {
        if (error)
            *error = FinchMTLError(MTLLibraryErrorDomain, MTLLibraryErrorUnsupported, wrong);
        return nil;
    }
    if (!(_vertex = program(d.vertexFunction, MTLFunctionTypeVertex, @"vertex", d.vertexPreloadedLibraries, vertexLinks, error)))
        return nil;
    if (d.fragmentFunction && !(_fragment = program(d.fragmentFunction, MTLFunctionTypeFragment, @"fragment", d.fragmentPreloadedLibraries, fragmentLinks, error)))
        return nil;
    SoftPipelineInfo info = {.vertex = _vertex->_program, .fragment = _fragment ? _fragment->_program : NULL};
    _samples = MAX(d.rasterSampleCount, 1u);
    info.samples = (uint8_t)_samples;
    info.alpha_to_coverage = d.alphaToCoverageEnabled, info.alpha_to_one = d.alphaToOneEnabled, info.rasterizes = d.rasterizationEnabled;
    info.has_depth = d.depthAttachmentPixelFormat != MTLPixelFormatInvalid;
    info.describes_vertices = d.vertexDescriptor != nil;
    info.format_name = format_name;
    info.patch = (uint8_t)d.vertexFunction.patchType;
    info.partition = (uint8_t)d.tessellationPartitionMode, info.max_factor = (uint8_t)d.maxTessellationFactor, info.factor_step = (uint8_t)d.tessellationFactorStepFunction;
    info.output_winding = (uint8_t)d.tessellationOutputWindingOrder, info.scales_factors = d.tessellationFactorScaleEnabled;
    info.point_index_bytes = d.tessellationControlPointIndexType == MTLTessellationControlPointIndexTypeUInt16 ? 2 : 4;
    for (unsigned i = 0; i < 31; i++) {
        MTLVertexAttributeDescriptor *a = d.vertexDescriptor.attributes[i];
        MTLVertexBufferLayoutDescriptor *l = d.vertexDescriptor.layouts[i];
        if (d.vertexDescriptor && a.bufferIndex < 31)
            info.attributes[i] = (SoftAttribute){(uint8_t)a.format, (uint8_t)a.bufferIndex, (uint32_t)a.offset};
        info.layouts[i] = (SoftLayout){(uint32_t)l.stride, (uint32_t)l.stepFunction, (uint32_t)l.stepRate};
    }
    for (unsigned i = 0; i < 8; i++) {
        MTLRenderPipelineColorAttachmentDescriptor *c = d.colorAttachments[i];
        info.colors[i] = (SoftColor){(uint16_t)c.pixelFormat, c.blendingEnabled, (uint8_t)c.writeMask, (uint8_t)c.rgbBlendOperation, (uint8_t)c.alphaBlendOperation,
                                     (uint8_t)c.sourceRGBBlendFactor, (uint8_t)c.destinationRGBBlendFactor, (uint8_t)c.sourceAlphaBlendFactor,
                                     (uint8_t)c.destinationAlphaBlendFactor};
    }
    char what[512] = "";
    if (!(_pipeline = soft_pipeline_new(&info, what, sizeof what))) {
        if (error)
            *error = FinchMTLError(MTLLibraryErrorDomain, MTLLibraryErrorUnsupported, @(what));
        return nil;
    }
    _vertexLinks = vertexLinks, _fragmentLinks = fragmentLinks;
    if (d.supportAddingVertexBinaryFunctions || d.supportAddingFragmentBinaryFunctions)
        _descriptor = [d copy];
    _label = [d.label copy];
    _indirect = d.supportIndirectCommandBuffers;
    _reflection = [[MTLRenderPipelineReflection alloc] init];
    uint8_t from[31];
    NSUInteger strides[31];
    for (unsigned i = 0; i < 31; i++) {
        MTLVertexAttributeDescriptor *a = d.vertexDescriptor.attributes[i];
        from[i] = d.vertexDescriptor && a.format != MTLVertexFormatInvalid ? (uint8_t)MIN(a.bufferIndex, 31u) : 31, strides[i] = d.vertexDescriptor.layouts[i].stride;
    }
    NSArray *vertex = [FinchMTLFetchedBindings(d.vertexFunction, @"vertexBuffer", from, strides)
        arrayByAddingObjectsFromArray:FinchMTLBindings((FinchMTLFunction *)d.vertexFunction, _vertex->_program)];
    NSArray *fragment = _fragment ? FinchMTLBindings((FinchMTLFunction *)d.fragmentFunction, _fragment->_program) : @[];
    [_reflection setValue:vertex forKey:@"vertexBindings"], [_reflection setValue:vertex forKey:@"vertexArguments"];
    [_reflection setValue:fragment forKey:@"fragmentBindings"], [_reflection setValue:fragment forKey:@"fragmentArguments"];
    if (_indirect && !(FinchMTLOnlyBuffers(vertex) && FinchMTLOnlyBuffers(fragment))) {
        if (error)
            *error = FinchMTLError(MTLLibraryErrorDomain, MTLLibraryErrorCompileFailure,
                                   [NSString stringWithFormat:@"%@ shader cannot be used with indirect command buffers", FinchMTLOnlyBuffers(vertex) ? @"Fragment" : @"Vertex"]);
        return nil;
    }
    if (_indirect)
        _handle = soft_handle_new(SOFT_HANDLE_RENDER_PIPELINE, (__bridge const void *)self);
    return self;
}
- (void)dealloc
{
    soft_handle_free(_handle);
    soft_pipeline_free(_pipeline);
}
- (id<MTLDevice>)device { return FinchMTLDevice.shared; }
- (NSString *)label { return _label; }
- (NSUInteger)allocatedSize { return 0; }
- (MTLRenderPipelineReflection *)reflection { return _reflection; }
- (NSUInteger)maxTotalThreadsPerThreadgroup { return 0; }
- (BOOL)threadgroupSizeMatchesTileSize { return NO; }
- (NSUInteger)imageblockSampleLength { return 0; }
- (NSUInteger)imageblockMemoryLengthForDimensions:(MTLSize)size { return 0; }
- (NSUInteger)maxTotalThreadsPerObjectThreadgroup { return 0; }
- (NSUInteger)maxTotalThreadsPerMeshThreadgroup { return 0; }
- (NSUInteger)objectThreadExecutionWidth { return 0; }
- (NSUInteger)meshThreadExecutionWidth { return 0; }
- (NSUInteger)maxTotalThreadgroupsPerMeshGrid { return 0; }
- (MTLSize)requiredThreadsPerTileThreadgroup { return MTLSizeMake(0, 0, 0); }
- (MTLSize)requiredThreadsPerObjectThreadgroup { return MTLSizeMake(0, 0, 0); }
- (MTLSize)requiredThreadsPerMeshThreadgroup { return MTLSizeMake(0, 0, 0); }
- (BOOL)supportIndirectCommandBuffers { return _indirect; }
- (MTLResourceID)gpuResourceID { return (MTLResourceID){_handle}; }
- (MTLShaderValidation)shaderValidation { return MTLShaderValidationDefault; }
- (id<MTLFunctionHandle>)functionHandleWithFunction:(id<MTLFunction>)function stage:(MTLRenderStages)stage { return [[self linksOf:stage] handleOf:function]; }
- (id<MTLFunctionHandle>)functionHandleWithName:(NSString *)name stage:(MTLRenderStages)stage { return [[self linksOf:stage] handleNamed:name]; }
- (FinchMTLLinks *)linksOf:(MTLRenderStages)stage { return stage == MTLRenderStageVertex ? _vertexLinks : stage == MTLRenderStageFragment ? _fragmentLinks : nil; }
- (id<MTLVisibleFunctionTable>)newVisibleFunctionTableWithDescriptor:(MTLVisibleFunctionTableDescriptor *)d stage:(MTLRenderStages)stage { return [self linksOf:stage] ? FinchMTLVisibleFunctionTableNew(d) : nil; }
- (id<MTLIntersectionFunctionTable>)newIntersectionFunctionTableWithDescriptor:(MTLIntersectionFunctionTableDescriptor *)d stage:(MTLRenderStages)stage { return nil; }
- (id<MTLRenderPipelineState>)newRenderPipelineStateWithAdditionalBinaryFunctions:(MTLRenderPipelineFunctionsDescriptor *)functions error:(NSError **)error
{
    if (!_descriptor || (functions.vertexAdditionalBinaryFunctions.count && !_descriptor.supportAddingVertexBinaryFunctions) ||
        (functions.fragmentAdditionalBinaryFunctions.count && !_descriptor.supportAddingFragmentBinaryFunctions)) {
        if (error)
            *error = FinchMTLError(MTLLibraryErrorDomain, MTLLibraryErrorUnsupported, @"The pipeline wasn't made to have functions added.");
        return nil;
    }
    FinchMTLLinks *vertex = [_vertexLinks with:functions.vertexAdditionalBinaryFunctions error:error];
    FinchMTLLinks *fragment = vertex ? [_fragmentLinks with:functions.fragmentAdditionalBinaryFunctions error:error] : nil;
    return fragment ? [[FinchMTLRenderPipelineState alloc] initWithDescriptor:_descriptor vertexLinks:vertex fragmentLinks:fragment error:error] : nil;
}
@end

@implementation FinchMTLDevice (Render)
- (id<MTLRenderPipelineState>)newRenderPipelineStateWithDescriptor:(MTLRenderPipelineDescriptor *)d options:(MTLPipelineOption)options
                                                        reflection:(MTLAutoreleasedRenderPipelineReflection *)reflection error:(NSError **)error
{
    if (!FinchMTLInArchives(d, options, error))
        return nil;
    FinchMTLRenderPipelineState *p = [[FinchMTLRenderPipelineState alloc] initWithDescriptor:d error:error];
    if (p && reflection)
        *reflection = p.reflection;
    return p;
}
- (id<MTLRenderPipelineState>)newRenderPipelineStateWithDescriptor:(MTLRenderPipelineDescriptor *)d error:(NSError **)error
{
    return [self newRenderPipelineStateWithDescriptor:d options:MTLPipelineOptionNone reflection:NULL error:error];
}
- (void)newRenderPipelineStateWithDescriptor:(MTLRenderPipelineDescriptor *)d options:(MTLPipelineOption)options
                           completionHandler:(MTLNewRenderPipelineStateWithReflectionCompletionHandler)handler
{
    d = [d copy];
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
      NSError *error = nil;
      id<MTLRenderPipelineState> p = [self newRenderPipelineStateWithDescriptor:d options:options reflection:NULL error:&error];
      handler(p, options ? p.reflection : nil, error);
    });
}
- (void)newRenderPipelineStateWithDescriptor:(MTLRenderPipelineDescriptor *)d completionHandler:(MTLNewRenderPipelineStateCompletionHandler)handler
{
    [self newRenderPipelineStateWithDescriptor:d options:MTLPipelineOptionNone
                             completionHandler:^(id<MTLRenderPipelineState> p, MTLRenderPipelineReflection *r, NSError *error) { handler(p, error); }];
}
@end

/* --- a pass: what's drawn on, and what's done to it before and after --- */

typedef struct {
    SoftTarget target, resolve;
    SoftTexel clear;
    MTLLoadAction load;
    MTLStoreAction store;
    int filter;
} Attachment;

typedef struct { NSUInteger offset; uint64_t *count; BOOL counts; } Counter;

@interface FinchMTLRenderPass : NSObject {
@public
    Attachment _colors[8], _depth, _stencil;
    SoftTargets *_targets;
    SoftDraws *_draws;
    __unsafe_unretained FinchMTLCommandBuffer *_buffer;      /* (which runs it) */
    FinchMTLBuffer *_visible;
    BOOL _accumulates;
    NSMutableData *_counters;
}
@end

@implementation FinchMTLRenderPass
/* Stencil as if it were a texture of its own. */
static const SoftTexture *
stencil_of(FinchMTLCommandBuffer *b, const SoftTexture *t)
{
    if (t->format->format != 260)
        return t;
    SoftTexture *copy = [b copyBytes:t length:sizeof *t];
    copy->format = soft_format(261);
    return copy;
}
static Attachment
attachment(FinchMTLCommandBuffer *b, MTLRenderPassAttachmentDescriptor *a, BOOL stencil)
{
    Attachment to = {.load = a.loadAction, .store = a.storeAction};
    FinchMTLTexture *t = (FinchMTLTexture *)a.texture, *r = (FinchMTLTexture *)a.resolveTexture;
    t = t && t->_t.format->decode ? nil : t, r = r && r->_t.format->decode ? nil : r;     /* (nothing can be drawn into blocks) */
    if (t) {
        to.target = (SoftTarget){stencil ? stencil_of(b, &t->_t) : &t->_t, (uint32_t)a.level, (uint32_t)a.slice, (uint32_t)a.depthPlane};
        [b keep:t];
    }
    if (r) {
        to.resolve = (SoftTarget){stencil ? stencil_of(b, &r->_t) : &r->_t, (uint32_t)a.resolveLevel, (uint32_t)a.resolveSlice, (uint32_t)a.resolveDepthPlane};
        [b keep:r];
    }
    return to;
}
- (instancetype)initWithDescriptor:(MTLRenderPassDescriptor *)d buffer:(FinchMTLCommandBuffer *)b
{
    if (!(self = [super init]))
        return nil;
    SoftTargets t = {.width = ~0u, .height = ~0u, .layers = (uint32_t)MAX(d.renderTargetArrayLength, 1u), .samples = (uint32_t)MAX(d.defaultRasterSampleCount, 1u)};
    for (unsigned i = 0; i < 8; i++) {
        MTLRenderPassColorAttachmentDescriptor *c = d.colorAttachments[i];
        _colors[i] = attachment(b, c, NO);
        if (!_colors[i].target.texture)
            continue;
        MTLClearColor v = c.clearColor;
        const double from[4] = {v.red, v.green, v.blue, v.alpha};
        for (int k = 0; k < 4; k++)
            switch (_colors[i].target.texture->format->kind) {
            case SOFT_KIND_UINT: _colors[i].clear.u[k] = (uint32_t)MAX(from[k], 0); break;
            case SOFT_KIND_SINT: _colors[i].clear.i[k] = (int32_t)from[k]; break;
            default: _colors[i].clear.f[k] = (float)from[k];
            }
        t.colors[i] = _colors[i].target;
    }
    _depth = attachment(b, d.depthAttachment, NO), _stencil = attachment(b, d.stencilAttachment, YES);
    _depth.clear.f[0] = (float)d.depthAttachment.clearDepth, _depth.filter = (int)d.depthAttachment.depthResolveFilter;
    _stencil.clear.u[0] = d.stencilAttachment.clearStencil & 255;
    _stencil.filter = d.stencilAttachment.stencilResolveFilter == MTLMultisampleStencilResolveFilterDepthResolvedSample && _depth.target.texture ? _depth.filter : 0;
    t.depth = _depth.target, t.stencil = _stencil.target;
    for (unsigned i = 0; i < 10; i++) {
        const SoftTarget *a = i < 8 ? &t.colors[i] : i == 8 ? &t.depth : &t.stencil;
        if (!a->texture || a->level >= a->texture->levels)
            continue;
        t.width = MIN(t.width, a->texture->level[a->level].width), t.height = MIN(t.height, a->texture->level[a->level].height);
        t.samples = a->texture->samples;
        t.layers = MIN(t.layers, MAX(a->texture->type == MTLTextureType3D ? 1 : a->texture->slices - a->slice, 1u));
    }
    if (d.renderTargetWidth && d.renderTargetHeight)
        t.width = MIN(t.width, (uint32_t)d.renderTargetWidth), t.height = MIN(t.height, (uint32_t)d.renderTargetHeight);
    if (t.width == ~0u)
        t.width = t.height = 0;
    MTLSamplePosition places[4];
    if (t.samples > 1 && t.samples <= 4 && [d getSamplePositions:NULL count:0] == t.samples) {
        [d getSamplePositions:places count:t.samples];
        t.placed = true;
        for (unsigned i = 0; i < t.samples; i++)
            for (int k = 0; k < 2; k++)
                t.places[i][k] = (uint8_t)MAX(0, MIN(15, floorf((k ? places[i].y : places[i].x) * 16 + .5f)));
    }
    _targets = [b copyBytes:&t length:sizeof t], _draws = soft_draws_new(_targets), _buffer = b;
    _visible = (FinchMTLBuffer *)d.visibilityResultBuffer;
    _accumulates = d.visibilityResultType == MTLVisibilityResultTypeAccumulate;
    _counters = [NSMutableData data];
    if (_visible)
        [b keep:_visible];
    return self;
}
- (void)dealloc { soft_draws_free(_draws); }
/* All that was drawn until now is there. */
- (void)settle
{
    if (!soft_draws_finish(_draws))
        [_buffer failTimedOut];
}
- (Attachment *)at:(unsigned)i { return i < 8 ? &_colors[i] : i == 8 ? &_depth : &_stencil; }
- (void)start
{
    for (unsigned i = 0; i < 10; i++) {
        Attachment *a = [self at:i];
        if (a->target.texture && a->load == MTLLoadActionClear)
            soft_clear(&a->target, _targets->width, _targets->height, _targets->layers, &a->clear);
    }
}
- (void)finish
{
    [self settle];
    for (unsigned i = 0; i < 10; i++) {
        Attachment *a = [self at:i];
        if (a->target.texture && a->resolve.texture && (a->store == MTLStoreActionMultisampleResolve || a->store == MTLStoreActionStoreAndMultisampleResolve))
            soft_resolve(&a->target, &a->resolve, _targets->width, _targets->height, _targets->layers, a->filter, a == &_stencil && a->filter ? &_depth.target : NULL);
    }
    const Counter *c = _counters.bytes;
    for (NSUInteger i = 0; i < _counters.length / sizeof *c; i++)
        if (c[i].offset + 8 <= _visible->_size) {
            uint64_t v = *c[i].count, was;
            memcpy(&was, _visible->_base + c[i].offset, 8);
            if (!c[i].counts)
                v = v != 0;
            if (_accumulates)
                v = c[i].counts ? v + was : v | was;
            memcpy(_visible->_base + c[i].offset, &v, 8);
        }
}
/* Where the samples for a place in the result buffer are counted while the pass runs. */
- (uint64_t *)counterAt:(NSUInteger)offset counting:(BOOL)counts buffer:(FinchMTLCommandBuffer *)b
{
    @synchronized(self) {
        const Counter *c = _counters.bytes;
        for (NSUInteger i = 0; i < _counters.length / sizeof *c; i++)
            if (c[i].offset == offset)
                return c[i].count;
        uint64_t zero = 0;
        Counter made = {offset, [b copyBytes:&zero length:8], counts};
        [_counters appendBytes:&made length:sizeof made];
        return made.count;
    }
}
@end

/* --- the encoder --- */

@interface FinchMTLParallelEncoder : FinchMTLEncoder <MTLParallelRenderCommandEncoder>
@end

@implementation FinchMTLRenderEncoder {
    SoftArguments _vertexSet, _fragmentSet;
    SoftDrawState _state;
    /* Copies the last draw made, which the next can use while nothing has changed. */
    const SoftArguments *_vertexCopy, *_fragmentCopy;
    const SoftDrawState *_stateCopy;
    FinchMTLRenderPipelineState *_pipeline;
    uint64_t _factors;                                       /* of patches */
    uint32_t _factorStride;
    float _factorScale;
}
- (instancetype)initWithBuffer:(FinchMTLCommandBuffer *)buffer pass:(FinchMTLRenderPass *)pass
{
    if (!(self = [super initWithBuffer:buffer]))
        return nil;
    _pass = pass;
    _work = [NSMutableArray array];
    const SoftTargets *t = pass->_targets;
    double view[6] = {0, 0, t->width, t->height, 0, 1};
    uint32_t cut[4] = {0, 0, t->width, t->height};
    memcpy(_state.viewports[0], view, sizeof view), memcpy(_state.scissors[0], cut, sizeof cut);
    _state.viewport_count = _state.scissor_count = 1;
    _state.depth_stencil.compare = MTLCompareFunctionAlways;
    _factorScale = 1;
    return self;
}
- (void)endEncoding
{
    if (_ended)
        return;
    if (!_parent) {
        FinchMTLRenderPass *pass = _pass;
        [_buffer encode:^{ [pass start]; }];
        for (void (^work)(void) in _work)
            [_buffer encode:work];
        [_buffer encode:^{ [pass finish]; }];
    }
    [super endEncoding];
}
- (void)failUnsupported:(NSString *)what
{
    __unsafe_unretained FinchMTLCommandBuffer *buffer = _buffer;     /* (which runs this) */
    [_work addObject:^{ [buffer failWith:FinchMTLError(MTLCommandBufferErrorDomain, MTLCommandBufferErrorNotPermitted, FinchMTLUnsupported(what).localizedDescription)]; }];
}
/* (Tile functions aren't there, nor what they'd work on.) */
- (NSUInteger)tileWidth { return 0; }
- (NSUInteger)tileHeight { return 0; }
- (void)setRenderPipelineState:(id<MTLRenderPipelineState>)state
{
    _pipeline = (FinchMTLRenderPipelineState *)state;
    [_buffer keep:state];
}

/* What's set for each of the two stages. */
#define STAGE(Name, SET, COPY)                                                                                                                         \
    -(void)set##Name##Bytes : (const void *)bytes length : (NSUInteger)length atIndex : (NSUInteger)index                                              \
    {                                                                                                                                                  \
        FinchMTLSetBytes(&SET, _buffer, bytes, length, MTLAttributeStrideStatic, index), COPY = NULL;                                                   \
    }                                                                                                                                                  \
    -(void)set##Name##Buffer : (id<MTLBuffer>)buffer offset : (NSUInteger)offset atIndex : (NSUInteger)index                                           \
    {                                                                                                                                                  \
        FinchMTLSetBuffer(&SET, _buffer, buffer, offset, MTLAttributeStrideStatic, index), COPY = NULL;                                                 \
    }                                                                                                                                                  \
    -(void)set##Name##BufferOffset : (NSUInteger)offset atIndex : (NSUInteger)index                                                                    \
    {                                                                                                                                                  \
        if (index < 31 && SET.starts[index])                                                                                                           \
            SET.buffers[index] = SET.starts[index] + offset, COPY = NULL;                                                                              \
    }                                                                                                                                                  \
    -(void)set##Name##Buffers : (const id<MTLBuffer>[])buffers offsets : (const NSUInteger[])offsets withRange : (NSRange)range                        \
    {                                                                                                                                                  \
        for (NSUInteger i = 0; i < range.length; i++)                                                                                                  \
            [self set##Name##Buffer:buffers[i] offset:offsets[i] atIndex:range.location + i];                                                          \
    }                                                                                                                                                  \
    -(void)set##Name##Texture : (id<MTLTexture>)texture atIndex : (NSUInteger)index { FinchMTLSetTexture(&SET, _buffer, texture, index), COPY = NULL; } \
    -(void)set##Name##Textures : (const id<MTLTexture>[])textures withRange : (NSRange)range                                                           \
    {                                                                                                                                                  \
        for (NSUInteger i = 0; i < range.length; i++)                                                                                                  \
            [self set##Name##Texture:textures[i] atIndex:range.location + i];                                                                          \
    }                                                                                                                                                  \
    -(void)set##Name##SamplerState : (id<MTLSamplerState>)sampler atIndex : (NSUInteger)index                                                          \
    {                                                                                                                                                  \
        FinchMTLSetSampler(&SET, _buffer, sampler, index), COPY = NULL;                                                                                \
    }                                                                                                                                                  \
    -(void)set##Name##SamplerStates : (const id<MTLSamplerState>[])samplers withRange : (NSRange)range                                                 \
    {                                                                                                                                                  \
        for (NSUInteger i = 0; i < range.length; i++)                                                                                                  \
            [self set##Name##SamplerState:samplers[i] atIndex:range.location + i];                                                                     \
    }                                                                                                                                                  \
    -(void)set##Name##SamplerState : (id<MTLSamplerState>)sampler lodMinClamp : (float)low lodMaxClamp : (float)high atIndex : (NSUInteger)index       \
    {                                                                                                                                                  \
        [self set##Name##SamplerState:[(FinchMTLSamplerState *)sampler withMinClamp:low maxClamp:high] atIndex:index];                                 \
    }                                                                                                                                                  \
    -(void)set##Name##SamplerStates : (const id<MTLSamplerState>[])samplers lodMinClamps : (const float[])lows lodMaxClamps : (const float[])highs     \
        withRange : (NSRange)range                                                                                                                     \
    {                                                                                                                                                  \
        for (NSUInteger i = 0; i < range.length; i++)                                                                                                  \
            [self set##Name##SamplerState:samplers[i] lodMinClamp:lows[i] lodMaxClamp:highs[i] atIndex:range.location + i];                            \
    }
STAGE(Vertex, _vertexSet, _vertexCopy)
STAGE(Fragment, _fragmentSet, _fragmentCopy)
#define FUNCTIONS(Name, SET, COPY)                                                                                                                     \
    -(void)set##Name##VisibleFunctionTable : (id<MTLVisibleFunctionTable>)table atBufferIndex : (NSUInteger)index                                      \
    {                                                                                                                                                  \
        FinchMTLSetTable(&SET, _buffer, table, index), COPY = NULL;                                                                                    \
    }                                                                                                                                                  \
    -(void)set##Name##VisibleFunctionTables : (const id<MTLVisibleFunctionTable>[])tables withBufferRange : (NSRange)range                             \
    {                                                                                                                                                  \
        for (NSUInteger i = 0; i < range.length; i++)                                                                                                  \
            [self set##Name##VisibleFunctionTable:tables[i] atBufferIndex:range.location + i];                                                         \
    }
FUNCTIONS(Vertex, _vertexSet, _vertexCopy)
FUNCTIONS(Fragment, _fragmentSet, _fragmentCopy)

- (void)setVertexBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset attributeStride:(NSUInteger)stride atIndex:(NSUInteger)index
{
    FinchMTLSetBuffer(&_vertexSet, _buffer, buffer, offset, stride, index), _vertexCopy = NULL;
}
- (void)setVertexBuffers:(const id<MTLBuffer>[])buffers offsets:(const NSUInteger[])offsets attributeStrides:(const NSUInteger[])strides withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++)
        [self setVertexBuffer:buffers[i] offset:offsets[i] attributeStride:strides[i] atIndex:range.location + i];
}
- (void)setVertexBufferOffset:(NSUInteger)offset attributeStride:(NSUInteger)stride atIndex:(NSUInteger)index
{
    [self setVertexBufferOffset:offset atIndex:index];
    if (index < 31)
        _vertexSet.strides[index] = (uint32_t)stride, _vertexCopy = NULL;
}
- (void)setVertexBytes:(const void *)bytes length:(NSUInteger)length attributeStride:(NSUInteger)stride atIndex:(NSUInteger)index
{
    FinchMTLSetBytes(&_vertexSet, _buffer, bytes, length, stride, index), _vertexCopy = NULL;
}

- (void)setViewport:(MTLViewport)v { [self setViewports:&v count:1]; }
- (void)setViewports:(const MTLViewport[])v count:(NSUInteger)count
{
    _state.viewport_count = (uint32_t)MIN(count, 16u), _stateCopy = NULL;
    for (uint32_t i = 0; i < _state.viewport_count; i++) {
        double to[6] = {v[i].originX, v[i].originY, v[i].width, v[i].height, v[i].znear, v[i].zfar};
        memcpy(_state.viewports[i], to, sizeof to);
    }
}
- (void)setScissorRect:(MTLScissorRect)r { [self setScissorRects:&r count:1]; }
- (void)setScissorRects:(const MTLScissorRect[])r count:(NSUInteger)count
{
    _state.scissor_count = (uint32_t)MIN(count, 16u), _stateCopy = NULL;
    for (uint32_t i = 0; i < _state.scissor_count; i++) {
        uint32_t to[4] = {(uint32_t)MIN(r[i].x, 1u << 20), (uint32_t)MIN(r[i].y, 1u << 20), (uint32_t)MIN(r[i].width, 1u << 20), (uint32_t)MIN(r[i].height, 1u << 20)};
        memcpy(_state.scissors[i], to, sizeof to);
    }
}
- (void)setFrontFacingWinding:(MTLWinding)w { _state.winding = (uint8_t)w, _stateCopy = NULL; }
- (void)setCullMode:(MTLCullMode)m { _state.cull = (uint8_t)m, _stateCopy = NULL; }
- (void)setDepthClipMode:(MTLDepthClipMode)m { _state.depth_clip = (uint8_t)m, _stateCopy = NULL; }
- (void)setTriangleFillMode:(MTLTriangleFillMode)m { _state.fill = (uint8_t)m, _stateCopy = NULL; }
- (void)setDepthBias:(float)bias slopeScale:(float)slope clamp:(float)clamp
{
    _state.bias = bias, _state.slope = slope, _state.bias_clamp = clamp, _stateCopy = NULL;
}
- (void)setDepthTestMinBound:(float)low maxBound:(float)high { _state.depth_bounds[0] = low, _state.depth_bounds[1] = high, _stateCopy = NULL; }
- (void)setBlendColorRed:(float)r green:(float)g blue:(float)b alpha:(float)a
{
    _state.blend[0] = r, _state.blend[1] = g, _state.blend[2] = b, _state.blend[3] = a, _stateCopy = NULL;
}
- (void)setDepthStencilState:(id<MTLDepthStencilState>)state
{
    MTLDepthStencilDescriptor *d = ((FinchMTLDepthStencilState *)state).descriptor;
    _state.depth_stencil = (SoftDepthStencil){.compare = d ? (uint8_t)d.depthCompareFunction : MTLCompareFunctionAlways, .write = d.depthWriteEnabled};
    MTLStencilDescriptor *sides[2] = {d.frontFaceStencil, d.backFaceStencil};
    SoftStencil *to[2] = {&_state.depth_stencil.front, &_state.depth_stencil.back};
    /* (one that always passes and keeps what's there is as good as none) */
    for (int i = 0; i < 2; i++)
        _state.depth_stencil.stencils |= sides[i] && (sides[i].stencilCompareFunction != MTLCompareFunctionAlways || sides[i].depthFailureOperation || sides[i].depthStencilPassOperation);
    for (int i = 0; i < 2; i++)
        *to[i] = sides[i] ? (SoftStencil){(uint8_t)sides[i].stencilCompareFunction, (uint8_t)sides[i].stencilFailureOperation, (uint8_t)sides[i].depthFailureOperation,
                                          (uint8_t)sides[i].depthStencilPassOperation, sides[i].readMask, sides[i].writeMask}
                          : (SoftStencil){.compare = MTLCompareFunctionAlways};
    _stateCopy = NULL;
}
- (void)setStencilReferenceValue:(uint32_t)v { [self setStencilFrontReferenceValue:v backReferenceValue:v]; }
- (void)setStencilFrontReferenceValue:(uint32_t)front backReferenceValue:(uint32_t)back
{
    _state.references[0] = front, _state.references[1] = back, _stateCopy = NULL;
}
- (void)setVisibilityResultMode:(MTLVisibilityResultMode)mode offset:(NSUInteger)offset
{
    _state.visible = mode == MTLVisibilityResultModeDisabled || !_pass->_visible ? NULL
                                                                                 : [_pass counterAt:offset counting:mode == MTLVisibilityResultModeCounting buffer:_buffer];
    _stateCopy = NULL;
}
- (void)setVertexAmplificationCount:(NSUInteger)count viewMappings:(const MTLVertexAmplificationViewMapping *)mappings {}
- (void)setColorStoreAction:(MTLStoreAction)action atIndex:(NSUInteger)index
{
    if (index < 8)
        _pass->_colors[index].store = action;
}
- (void)setDepthStoreAction:(MTLStoreAction)action { _pass->_depth.store = action; }
- (void)setStencilStoreAction:(MTLStoreAction)action { _pass->_stencil.store = action; }
/* (There are no custom sample positions to keep.) */
- (void)setColorStoreActionOptions:(MTLStoreActionOptions)options atIndex:(NSUInteger)index {}
- (void)setDepthStoreActionOptions:(MTLStoreActionOptions)options {}
- (void)setStencilStoreActionOptions:(MTLStoreActionOptions)options {}

/* What's drawn is worked out when the buffer runs: it may be in a buffer that's written until then. */
- (void)draw:(MTLPrimitiveType)type indexed:(id<MTLBuffer>)indices offset:(NSUInteger)offset type:(MTLIndexType)indexType call:(void (^)(SoftDrawCall *call))fill
{
    if (!_pipeline)
        return;
    _vertexCopy = _vertexCopy ?: [_buffer copyBytes:&_vertexSet length:sizeof _vertexSet];
    _fragmentCopy = _fragmentCopy ?: [_buffer copyBytes:&_fragmentSet length:sizeof _fragmentSet];
    _stateCopy = _stateCopy ?: [_buffer copyBytes:&_state length:sizeof _state];
    const SoftArguments *vertex = _vertexCopy, *fragment = _fragmentCopy;
    const SoftDrawState *state = _stateCopy;
    FinchMTLRenderPipelineState *pipeline = _pipeline;
    FinchMTLBuffer *from = (FinchMTLBuffer *)indices;
    FinchMTLRenderPass *pass = _pass;
    __unsafe_unretained FinchMTLCommandBuffer *buffer = _buffer;     /* (which runs this) */
    [_buffer keep:from];
    [_work addObject:^{
      SoftDrawCall c = {.primitive = (uint8_t)type, .instances = 1};
      fill(&c);
      if (from) {
          c.index_bytes = indexType == MTLIndexTypeUInt16 ? 2 : 4;
          NSUInteger at = offset + (NSUInteger)c.start * c.index_bytes, there = at < from->_size ? (from->_size - at) / c.index_bytes : 0;
          c.indices = from->_base + at, c.start = 0;
          c.count = (uint32_t)MIN(c.count, there);
      }
      if (!soft_draws_add(pass->_draws, pipeline->_pipeline, state, vertex, fragment, &c, true))
          [buffer failTimedOut];
    }];
}
- (void)drawPrimitives:(MTLPrimitiveType)type vertexStart:(NSUInteger)start vertexCount:(NSUInteger)count instanceCount:(NSUInteger)instances baseInstance:(NSUInteger)base
{
    [self draw:type indexed:nil offset:0 type:0
          call:^(SoftDrawCall *c) { c->start = (uint32_t)start, c->count = (uint32_t)count, c->instances = (uint32_t)instances, c->base_instance = (uint32_t)base; }];
}
- (void)drawPrimitives:(MTLPrimitiveType)type vertexStart:(NSUInteger)start vertexCount:(NSUInteger)count instanceCount:(NSUInteger)instances
{
    [self drawPrimitives:type vertexStart:start vertexCount:count instanceCount:instances baseInstance:0];
}
- (void)drawPrimitives:(MTLPrimitiveType)type vertexStart:(NSUInteger)start vertexCount:(NSUInteger)count
{
    [self drawPrimitives:type vertexStart:start vertexCount:count instanceCount:1 baseInstance:0];
}
- (void)drawIndexedPrimitives:(MTLPrimitiveType)type indexCount:(NSUInteger)count indexType:(MTLIndexType)indexType indexBuffer:(id<MTLBuffer>)indices
            indexBufferOffset:(NSUInteger)offset instanceCount:(NSUInteger)instances baseVertex:(NSInteger)baseVertex baseInstance:(NSUInteger)base
{
    if (!indices)
        return;
    [self draw:type indexed:indices offset:offset type:indexType
          call:^(SoftDrawCall *c) {
            c->count = (uint32_t)count, c->instances = (uint32_t)instances, c->base_vertex = (int32_t)baseVertex, c->base_instance = (uint32_t)base;
          }];
}
- (void)drawIndexedPrimitives:(MTLPrimitiveType)type indexCount:(NSUInteger)count indexType:(MTLIndexType)indexType indexBuffer:(id<MTLBuffer>)indices
            indexBufferOffset:(NSUInteger)offset instanceCount:(NSUInteger)instances
{
    [self drawIndexedPrimitives:type indexCount:count indexType:indexType indexBuffer:indices indexBufferOffset:offset instanceCount:instances baseVertex:0 baseInstance:0];
}
- (void)drawIndexedPrimitives:(MTLPrimitiveType)type indexCount:(NSUInteger)count indexType:(MTLIndexType)indexType indexBuffer:(id<MTLBuffer>)indices
            indexBufferOffset:(NSUInteger)offset
{
    [self drawIndexedPrimitives:type indexCount:count indexType:indexType indexBuffer:indices indexBufferOffset:offset instanceCount:1 baseVertex:0 baseInstance:0];
}
- (void)drawPrimitives:(MTLPrimitiveType)type indirectBuffer:(id<MTLBuffer>)buffer indirectBufferOffset:(NSUInteger)offset
{
    FinchMTLBuffer *b = (FinchMTLBuffer *)buffer;
    if (!b || offset + sizeof(MTLDrawPrimitivesIndirectArguments) > b->_size)
        return;
    [_buffer keep:b];
    [self draw:type indexed:nil offset:0 type:0
          call:^(SoftDrawCall *c) {
            MTLDrawPrimitivesIndirectArguments a;
            memcpy(&a, b->_base + offset, sizeof a);
            c->start = a.vertexStart, c->count = a.vertexCount, c->instances = a.instanceCount, c->base_instance = a.baseInstance;
          }];
}
- (void)drawIndexedPrimitives:(MTLPrimitiveType)type indexType:(MTLIndexType)indexType indexBuffer:(id<MTLBuffer>)indices indexBufferOffset:(NSUInteger)indexOffset
               indirectBuffer:(id<MTLBuffer>)buffer indirectBufferOffset:(NSUInteger)offset
{
    FinchMTLBuffer *b = (FinchMTLBuffer *)buffer;
    if (!indices || !b || offset + sizeof(MTLDrawIndexedPrimitivesIndirectArguments) > b->_size)
        return;
    [_buffer keep:b];
    [self draw:type indexed:indices offset:indexOffset type:indexType
          call:^(SoftDrawCall *c) {
            MTLDrawIndexedPrimitivesIndirectArguments a;
            memcpy(&a, b->_base + offset, sizeof a);
            c->start = a.indexStart, c->count = a.indexCount, c->instances = a.instanceCount, c->base_vertex = a.baseVertex, c->base_instance = a.baseInstance;
          }];
}

/* Patches. */
- (void)setTessellationFactorBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset instanceStride:(NSUInteger)stride
{
    _factors = buffer ? buffer.gpuAddress + offset : 0, _factorStride = (uint32_t)stride;
    [_buffer keep:buffer];
}
- (void)setTessellationFactorScale:(float)scale { _factorScale = scale; }
- (void)drawPatches:(NSUInteger)points indices:(id<MTLBuffer>)indices offset:(NSUInteger)offset points:(id<MTLBuffer>)pointIndices offset:(NSUInteger)pointOffset
               call:(void (^)(SoftDrawCall *call))fill
{
    uint64_t factors = _factors, patches = indices ? indices.gpuAddress + offset : 0, which = pointIndices ? pointIndices.gpuAddress + pointOffset : 0;
    uint32_t stride = _factorStride;
    float scale = _factorScale;
    [_buffer keep:indices], [_buffer keep:pointIndices];
    [self draw:MTLPrimitiveTypeTriangle indexed:nil offset:0 type:0
          call:^(SoftDrawCall *c) {
            c->factors = factors, c->factor_stride = stride, c->factor_scale = scale, c->patch_indices = patches, c->point_indices = which, c->points = (uint32_t)points;
            fill(c);
          }];
}
static void (^patches(NSUInteger start, NSUInteger count, NSUInteger instances, NSUInteger base))(SoftDrawCall *)
{
    return ^(SoftDrawCall *c) { c->start = (uint32_t)start, c->count = (uint32_t)count, c->instances = (uint32_t)instances, c->base_instance = (uint32_t)base; };
}
- (void (^)(SoftDrawCall *))patchesIn:(id<MTLBuffer>)buffer offset:(NSUInteger)offset
{
    FinchMTLBuffer *b = (FinchMTLBuffer *)buffer;
    if (!b || offset + sizeof(MTLDrawPatchIndirectArguments) > b->_size)
        return nil;
    [_buffer keep:b];
    return ^(SoftDrawCall *c) {
      MTLDrawPatchIndirectArguments a;
      memcpy(&a, b->_base + offset, sizeof a);
      c->start = a.patchStart, c->count = a.patchCount, c->instances = a.instanceCount, c->base_instance = a.baseInstance;
    };
}
- (void)drawPatches:(NSUInteger)points patchStart:(NSUInteger)start patchCount:(NSUInteger)count patchIndexBuffer:(id<MTLBuffer>)indices patchIndexBufferOffset:(NSUInteger)offset
      instanceCount:(NSUInteger)instances baseInstance:(NSUInteger)base
{
    [self drawPatches:points indices:indices offset:offset points:nil offset:0 call:patches(start, count, instances, base)];
}
- (void)drawPatches:(NSUInteger)points patchIndexBuffer:(id<MTLBuffer>)indices patchIndexBufferOffset:(NSUInteger)offset
     indirectBuffer:(id<MTLBuffer>)buffer indirectBufferOffset:(NSUInteger)at
{
    void (^call)(SoftDrawCall *) = [self patchesIn:buffer offset:at];
    if (call)
        [self drawPatches:points indices:indices offset:offset points:nil offset:0 call:call];
}
- (void)drawIndexedPatches:(NSUInteger)points patchStart:(NSUInteger)start patchCount:(NSUInteger)count patchIndexBuffer:(id<MTLBuffer>)indices
    patchIndexBufferOffset:(NSUInteger)offset controlPointIndexBuffer:(id<MTLBuffer>)pointIndices controlPointIndexBufferOffset:(NSUInteger)pointOffset
             instanceCount:(NSUInteger)instances baseInstance:(NSUInteger)base
{
    if (pointIndices)
        [self drawPatches:points indices:indices offset:offset points:pointIndices offset:pointOffset call:patches(start, count, instances, base)];
}
- (void)drawIndexedPatches:(NSUInteger)points patchIndexBuffer:(id<MTLBuffer>)indices patchIndexBufferOffset:(NSUInteger)offset
    controlPointIndexBuffer:(id<MTLBuffer>)pointIndices controlPointIndexBufferOffset:(NSUInteger)pointOffset
             indirectBuffer:(id<MTLBuffer>)buffer indirectBufferOffset:(NSUInteger)at
{
    void (^call)(SoftDrawCall *) = [self patchesIn:buffer offset:at];
    if (call && pointIndices)
        [self drawPatches:points indices:indices offset:offset points:pointIndices offset:pointOffset call:call];
}

/* What was encoded ahead. */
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
    const SoftArguments *vertex = _vertexCopy = _vertexCopy ?: [_buffer copyBytes:&_vertexSet length:sizeof _vertexSet];
    const SoftArguments *fragment = _fragmentCopy = _fragmentCopy ?: [_buffer copyBytes:&_fragmentSet length:sizeof _fragmentSet];
    const SoftDrawState *state = _stateCopy = _stateCopy ?: [_buffer copyBytes:&_state length:sizeof _state];
    FinchMTLRenderPipelineState *own = _pipeline;
    FinchMTLRenderPass *pass = _pass;
    __unsafe_unretained FinchMTLCommandBuffer *buffer = _buffer;     /* (which runs this) */
    [_buffer keep:all];
    [_work addObject:^{
      const SoftCommands *list = &all->_commands;
      NSRange r = NSIntersectionRange(range(), NSMakeRange(0, list->count));
      for (NSUInteger i = r.location; i < NSMaxRange(r); i++) {
          SoftCommand *c = soft_command(list, i);
          FinchMTLRenderPipelineState *p = all->_inheritsPipeline ? own : (__bridge FinchMTLRenderPipelineState *)soft_handle_get(c->pipeline, SOFT_HANDLE_RENDER_PIPELINE);
          BOOL patches = c->kind == SOFT_COMMAND_DRAW_PATCHES || c->kind == SOFT_COMMAND_DRAW_INDEXED_PATCHES;
          if (!p || (c->kind != SOFT_COMMAND_DRAW && c->kind != SOFT_COMMAND_DRAW_INDEXED && !patches))
              continue;
          SoftArguments v = {}, f = {};
          if (!all->_inheritsBuffers) {
              FinchMTLSetCommandBuffers(&v, soft_command_buffers(c), list->buffers);
              FinchMTLSetCommandBuffers(&f, soft_command_buffers(c) + list->buffers, list->fragments);
          }
          SoftDrawCall d = {.primitive = c->primitive, .count = c->count, .instances = c->instances, .start = c->start, .base_instance = c->base_instance};
          if (c->kind == SOFT_COMMAND_DRAW_INDEXED) {
              d.index_bytes = c->index_bytes, d.indices = (const uint8_t *)c->indices, d.start = 0, d.base_vertex = c->base_vertex;
              d.count = (uint32_t)MIN(d.count, soft_memory_left(c->indices) / c->index_bytes);
          }
          if (patches) {
              d.factors = c->factors, d.factor_stride = c->factor_stride, d.factor_scale = c->factor_scale, d.points = c->points;
              d.patch_indices = c->patch_indices, d.point_indices = c->indices;
          }
          if (!soft_draws_add(pass->_draws, p->_pipeline, state, all->_inheritsBuffers ? vertex : &v, all->_inheritsBuffers ? fragment : &f, &d, all->_inheritsBuffers))
              return [buffer failTimedOut];
      }
    }];
}

/* (Draws that write to memory run one after another; others see what was drawn before them only from here on.) */
- (void)textureBarrier
{
    FinchMTLRenderPass *pass = _pass;
    [_work addObject:^{ [pass settle]; }];
}
- (void)memoryBarrierWithScope:(MTLBarrierScope)scope afterStages:(MTLRenderStages)after beforeStages:(MTLRenderStages)before { [self textureBarrier]; }
- (void)memoryBarrierWithResources:(const id<MTLResource>[])resources count:(NSUInteger)count afterStages:(MTLRenderStages)after beforeStages:(MTLRenderStages)before
{
    [self textureBarrier];
}
- (void)updateFence:(id<MTLFence>)fence afterStages:(MTLRenderStages)stages {}
- (void)waitForFence:(id<MTLFence>)fence beforeStages:(MTLRenderStages)stages {}
- (void)useResource:(id<MTLResource>)resource usage:(MTLResourceUsage)usage { [_buffer keep:resource]; }
- (void)useResource:(id<MTLResource>)resource usage:(MTLResourceUsage)usage stages:(MTLRenderStages)stages { [_buffer keep:resource]; }
- (void)useResources:(const id<MTLResource>[])resources count:(NSUInteger)count usage:(MTLResourceUsage)usage
{
    for (NSUInteger i = 0; i < count; i++)
        [_buffer keep:resources[i]];
}
- (void)useResources:(const id<MTLResource>[])resources count:(NSUInteger)count usage:(MTLResourceUsage)usage stages:(MTLRenderStages)stages
{
    [self useResources:resources count:count usage:usage];
}
- (void)useHeap:(id<MTLHeap>)heap { [_buffer keep:heap]; }
- (void)useHeap:(id<MTLHeap>)heap stages:(MTLRenderStages)stages { [_buffer keep:heap]; }
- (void)useHeaps:(const id<MTLHeap>[])heaps count:(NSUInteger)count
{
    for (NSUInteger i = 0; i < count; i++)
        [_buffer keep:heaps[i]];
}
- (void)useHeaps:(const id<MTLHeap>[])heaps count:(NSUInteger)count stages:(MTLRenderStages)stages { [self useHeaps:heaps count:count]; }
@end

/* Encoders that several threads fill, which run in the order they were made. */
@implementation FinchMTLParallelEncoder {
@public
    FinchMTLRenderPass *_pass;
    NSMutableArray<FinchMTLRenderEncoder *> *_parts;
}
- (id<MTLRenderCommandEncoder>)renderCommandEncoder
{
    FinchMTLRenderEncoder *e = [[FinchMTLRenderEncoder alloc] initWithBuffer:_buffer pass:_pass];
    e->_parent = self;
    @synchronized(self) {
        _parts = _parts ?: [NSMutableArray array];
        [_parts addObject:e];
    }
    return e;
}
- (void)endEncoding
{
    if (_ended)
        return;
    FinchMTLRenderPass *pass = _pass;
    [_buffer encode:^{ [pass start]; }];
    for (FinchMTLRenderEncoder *e in _parts) {
        for (void (^work)(void) in e->_work)
            [_buffer encode:work];
        e->_parent = nil;
        e->_ended = YES;
    }
    [_buffer encode:^{ [pass finish]; }];
    [super endEncoding];
}
- (void)setColorStoreAction:(MTLStoreAction)action atIndex:(NSUInteger)index
{
    if (index < 8)
        _pass->_colors[index].store = action;
}
- (void)setDepthStoreAction:(MTLStoreAction)action { _pass->_depth.store = action; }
- (void)setStencilStoreAction:(MTLStoreAction)action { _pass->_stencil.store = action; }
- (void)setColorStoreActionOptions:(MTLStoreActionOptions)options atIndex:(NSUInteger)index {}
- (void)setDepthStoreActionOptions:(MTLStoreActionOptions)options {}
- (void)setStencilStoreActionOptions:(MTLStoreActionOptions)options {}
@end

@implementation FinchMTLCommandBuffer (Render)
- (id<MTLRenderCommandEncoder>)renderCommandEncoderWithDescriptor:(MTLRenderPassDescriptor *)d
{
    if (!d)
        return nil;
    return [self begin:[[FinchMTLRenderEncoder alloc] initWithBuffer:self pass:[[FinchMTLRenderPass alloc] initWithDescriptor:d buffer:self]]];
}
- (id<MTLParallelRenderCommandEncoder>)parallelRenderCommandEncoderWithDescriptor:(MTLRenderPassDescriptor *)d
{
    if (!d)
        return nil;
    FinchMTLParallelEncoder *e = [[FinchMTLParallelEncoder alloc] initWithBuffer:self];
    e->_pass = [[FinchMTLRenderPass alloc] initWithDescriptor:d buffer:self];
    return [self begin:e];
}
@end
