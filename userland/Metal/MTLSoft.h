/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The software Metal device's objects (docs/design/METAL.md), shared between MTLSoft*.m. */
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <os/lock.h>
#import "Soft/soft.h"

/* What one of the calls this device can't carry out answers. */
NSError *FinchMTLUnsupported(NSString *what);

@interface FinchMTLDevice : NSObject <MTLDevice>
+ (FinchMTLDevice *)shared;
@end

/* Memory of the device's: what buffers, textures and heaps lie in. */
@interface FinchMTLMemory : NSObject {
@public
    uint8_t *_bytes;
    size_t _length;
    void (^_deallocator)(void *, NSUInteger);
    BOOL _mapped, _counted;
}
- (instancetype)initWithLength:(size_t)length;
- (instancetype)initWithBytesNoCopy:(void *)bytes length:(size_t)length deallocator:(void (^)(void *, NSUInteger))deallocator;
+ (NSUInteger)currentSize;
@end

@class FinchMTLHeap;

@interface FinchMTLResource : NSObject <MTLResource> {
@public
    FinchMTLMemory *_memory;
    uint8_t *_base;              /* in the memory */
    NSUInteger _size;
    MTLResourceOptions _options;
    FinchMTLHeap *_heap;
    NSUInteger _heapOffset;
    BOOL _aliasable;
}
@end

@interface FinchMTLBuffer : FinchMTLResource <MTLBuffer>
@end

@interface FinchMTLTexture : FinchMTLResource <MTLTexture> {
@public
    SoftTexture _t;              /* as shaders and copies see it */
    uint64_t _handle;
}
@end

@interface FinchMTLTexture ()
- (void)finishWithDescriptor:(MTLTextureDescriptor *)d;
- (void)setBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset bytesPerRow:(NSUInteger)bytesPerRow;
@end

/* Buffers and textures in memory of their own (a texture: or at a place in some); nil for
   what the device can't have. FinchMTLTextureLayout answers the bytes one takes, or 0. */
FinchMTLBuffer *FinchMTLBufferNew(FinchMTLMemory *memory, NSUInteger length, MTLResourceOptions options);
FinchMTLTexture *FinchMTLTextureNew(MTLTextureDescriptor *d, FinchMTLMemory *memory, uint8_t *base);
FinchMTLTexture *FinchMTLTextureOnSurface(MTLTextureDescriptor *d, IOSurfaceRef surface, NSUInteger plane);
uint64_t FinchMTLTextureLayout(MTLTextureDescriptor *d, SoftTexture *t);
void FinchMTLBlocks(const SoftFormat *f, MTLOrigin *o, NSUInteger *width, NSUInteger *height);
/* (MTLSoftFiles.m) */
id<MTLIOFileHandle> FinchMTLFileNew(NSURL *url, BOOL compressed, MTLIOCompressionMethod method, NSError **error);
id<MTLIOCommandQueue> FinchMTLFileQueueNew(MTLIOCommandQueueDescriptor *d);
/* (MTLRuntime.m) */
const char *MTLPixelFormatGetName(MTLPixelFormat format);

@interface FinchMTLHeap : NSObject <MTLHeap>
- (instancetype)initWithDescriptor:(MTLHeapDescriptor *)d;
- (void)releaseRange:(NSUInteger)offset;
@end

@interface FinchMTLSamplerState : NSObject <MTLSamplerState> {
@public
    SoftSampler _s;
    uint64_t _handle;
}
- (instancetype)initWithDescriptor:(MTLSamplerDescriptor *)d;
- (FinchMTLSamplerState *)withMinClamp:(float)low maxClamp:(float)high;
@end

@interface FinchMTLDepthStencilState : NSObject <MTLDepthStencilState>
- (instancetype)initWithDescriptor:(MTLDepthStencilDescriptor *)d;
@property (readonly) MTLDepthStencilDescriptor *descriptor;
@end

@interface FinchMTLEvent : NSObject <MTLSharedEvent>
- (void)waitFor:(uint64_t)value;
@end

@interface FinchMTLCommandQueue : NSObject <MTLCommandQueue>
- (instancetype)initWithLimit:(NSUInteger)limit;
@end

@class FinchMTLEncoder;

@interface FinchMTLCommandBuffer : NSObject <MTLCommandBuffer>
/* Work for when the buffer runs, in the order it was encoded. */
- (void)encode:(void (^)(void))work;
- (void)failTimedOut;
/* A copy of bytes that lives as long as the buffer, which shaders may read. */
- (void *)copyBytes:(const void *)bytes length:(NSUInteger)length;
- (void)failWith:(NSError *)error;
/* Holds on to what the commands use until they've run, when the buffer retains references. */
- (void)keep:(id)object;
- (id)begin:(FinchMTLEncoder *)encoder;
@end

@interface FinchMTLEncoder : NSObject <MTLCommandEncoder> {
@public
    FinchMTLCommandBuffer *_buffer;
    BOOL _ended;
}
- (instancetype)initWithBuffer:(FinchMTLCommandBuffer *)buffer;
@end

@class FinchMTLRenderPass, FinchMTLParallelEncoder;

@interface FinchMTLRenderEncoder : FinchMTLEncoder <MTLRenderCommandEncoder> {
@public
    NSMutableArray<void (^)(void)> *_work;
    FinchMTLRenderPass *_pass;
    FinchMTLParallelEncoder *_parent;
}
- (instancetype)initWithBuffer:(FinchMTLCommandBuffer *)buffer pass:(FinchMTLRenderPass *)pass;
/* The command buffer fails when it gets there. */
- (void)failUnsupported:(NSString *)what;
@end

@interface FinchMTLBlitEncoder : FinchMTLEncoder <MTLBlitCommandEncoder>
@end

@interface FinchMTLComputeEncoder : FinchMTLEncoder <MTLComputeCommandEncoder>
@property (readwrite) MTLDispatchType dispatchType;
@end

/* What's set for a stage, by index. */
void FinchMTLSetBuffer(SoftArguments *a, FinchMTLCommandBuffer *owner, id<MTLBuffer> buffer, NSUInteger offset, NSUInteger stride, NSUInteger index);
void FinchMTLSetBytes(SoftArguments *a, FinchMTLCommandBuffer *owner, const void *bytes, NSUInteger length, NSUInteger stride, NSUInteger index);
void FinchMTLSetTexture(SoftArguments *a, FinchMTLCommandBuffer *owner, id<MTLTexture> texture, NSUInteger index);
void FinchMTLSetSampler(SoftArguments *a, FinchMTLCommandBuffer *owner, id<MTLSamplerState> sampler, NSUInteger index);

/* --- shaders --- */

NSError *FinchMTLError(NSErrorDomain domain, NSInteger code, NSString *what);

@interface FinchMTLModule : NSObject {
@public
    SoftModule *_module;
    NSData *_file;               /* where its bitcode is */
    NSRange _range;
}
@property (readonly) NSString *identity;     /* the same for the same bitcode */
@end
@interface FinchMTLProgram : NSObject {
@public
    SoftProgram *_program;
}
@end

@class FinchMTLLibrary, FinchMTLDynamicLibrary, FinchMTLLinks;

@interface FinchMTLFunction : NSObject <MTLFunction> {
@public
    FinchMTLLibrary *_library;
    FinchMTLModule *_module;
    const SoftMeta *_node;       /* what AIR's metadata says of it */
    NSString *_name;
    MTLFunctionType _type;
    NSDictionary *_values;       /* of function constants */
    MTLFunctionOptions _options;
}
/* With what it calls of dynamic libraries': those given first, then the ones its own library was linked with. And with the functions linked with
   its pipeline, which it calls by their names or through pointers. */
- (SoftProgram *)newProgramWithLibraries:(NSArray<id<MTLDynamicLibrary>> *)preloaded links:(FinchMTLLinks *)links error:(NSError **)error;
/* Its module read once more, for this function alone: the same one can't have two sets of constants in a program. */
- (FinchMTLModule *)ownModule:(const SoftMeta **)node;
@end

@interface FinchMTLRenderPipelineState : NSObject <MTLRenderPipelineState> {
@public
    SoftPipeline *_pipeline;
    NSUInteger _samples;
    uint64_t _handle;            /* 0 unless commands encoded ahead may use it */
}
@end
@interface FinchMTLComputePipelineState : NSObject <MTLComputePipelineState> {
@public
    FinchMTLProgram *_program;
    SoftStageIn _stageIn;
    BOOL _hasStageIn;
    uint64_t _handle;
}
@end

/* --- commands encoded ahead (MTLSoftIndirect.m) --- */

@interface FinchMTLCommands : FinchMTLResource <MTLIndirectCommandBuffer> {
@public
    SoftCommands _commands;
    uint64_t _handle;
    /* what comes from the encoder that runs them */
    BOOL _inheritsPipeline, _inheritsBuffers;
}
@end
void FinchMTLSetCommandBuffers(SoftArguments *to, const SoftCommandBinding *from, unsigned count);
/* Reads which commands to run from a buffer, when it's called; nil where there's no room for that in it. */
NSRange (^FinchMTLRangeIn(FinchMTLCommandBuffer *owner, id<MTLBuffer> buffer, NSUInteger offset))(void);
/* Whether a function takes neither textures nor samplers: then such commands may run it. */
BOOL FinchMTLOnlyBuffers(NSArray *bindings);

@interface FinchMTLRenderPipelineState ()
- (instancetype)initWithDescriptor:(MTLRenderPipelineDescriptor *)d error:(NSError **)error;
@end
@interface FinchMTLComputePipelineState ()
- (instancetype)initWithDescriptor:(MTLComputePipelineDescriptor *)d error:(NSError **)error;
@end
/* Whether a pipeline may be made: not when only what its archives have may be used, and they lack a function (MTLSoftArchive.m). */
BOOL FinchMTLInArchives(id descriptor, MTLPipelineOption options, NSError **error);

@interface FinchMTLLibrary : NSObject <MTLLibrary>
/* From what a .metallib file has, and where that is if it's a file. */
- (instancetype)initWithData:(NSData *)data url:(NSURL *)url error:(NSError **)error;
@property (readonly) NSData *data;
@property (readonly) NSURL *url;
@property (readonly) NSArray<NSString *> *needed;            /* the install names of dynamic libraries */
@property (readonly) NSArray<FinchMTLModule *> *modules;     /* all; those that can't be read are left out */
@end
/* (MTLSoftDynamic.m) */
@interface FinchMTLDynamicLibrary : NSObject <MTLDynamicLibrary>
- (instancetype)initWithLibrary:(FinchMTLLibrary *)library error:(NSError **)error;
@property (readonly) FinchMTLLibrary *library;
@end
/* The modules of the libraries a function may call, in the order they're looked in. When one can't be loaded there are
   none, and the error says which: functions that need nothing of theirs run all the same. */
NSArray<FinchMTLModule *> *FinchMTLLinkedModules(FinchMTLLibrary *library, NSArray<id<MTLDynamicLibrary>> *preloaded, NSError **error);

/* (MTLSoftFunctions.m) The functions linked with a stage of a pipeline; a pointer to one is its place there, from 1 on. nil, and what's wrong, when it can't be. */
@interface FinchMTLLinks : NSObject
- (instancetype)initWithFunctions:(MTLLinkedFunctions *)linked depth:(NSUInteger)depth error:(NSError **)error;
- (FinchMTLLinks *)with:(NSArray<id<MTLFunction>> *)functions error:(NSError **)error;
@property (readonly) NSArray<FinchMTLFunction *> *functions;
@property (readonly) NSUInteger depth;
- (id<MTLFunctionHandle>)handleOf:(id<MTLFunction>)function;
- (id<MTLFunctionHandle>)handleNamed:(NSString *)name;
@end
id<MTLVisibleFunctionTable> FinchMTLVisibleFunctionTableNew(MTLVisibleFunctionTableDescriptor *d);
void FinchMTLSetTable(SoftArguments *a, FinchMTLCommandBuffer *owner, id<MTLVisibleFunctionTable> table, NSUInteger index);

/* The buffers, textures and samplers a function takes (with a program: those its constants leave). */
NSArray *FinchMTLBindings(FinchMTLFunction *function, SoftProgram *program);
NSArray *FinchMTLFetchedBindings(id<MTLFunction> function, NSString *name, const uint8_t from[31], const NSUInteger strides[31]);
