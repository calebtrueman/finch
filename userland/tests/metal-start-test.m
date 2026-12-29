/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* What apps do with Metal as they start, beside drawing: capture scopes, libraries that aren't there, binary archives, argument encoders for a
   binding, the stage-in region from a buffer. */
#import "metal-device.h"
#import <Foundation/Foundation.h>
#import <objc/runtime.h>

static id<MTLDevice> dev;
static id<MTLLibrary> library;

static void
said(const char *what, BOOL yes, NSError *__autoreleasing *error)
{
    NSError *e = *error;
    /* (a driver has its own domain for what isn't in an archive, and says which key it looked for; a file's name differs) */
    NSString *text = [e.localizedDescription componentsSeparatedByString:@"\n"][0] ?: @"";
    if ([text hasPrefix:@"The file "])
        text = [@"The file" stringByAppendingString:[text substringFromIndex:[text rangeOfString:@" has"].location]];
    text = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    BOOL own = [e.domain hasPrefix:@"MTL"] && ![text hasPrefix:@"Unable to find function"];
    printf("%s: %d", what, yes);
    if (e)
        printf(", %s %ld: %s", own ? e.domain.UTF8String : "the driver's", (long)e.code, text.UTF8String);
    printf("\n");
    *error = nil;
}

#ifndef MISSING
static void
scopes(void)
{
    id<MTLCommandQueue> q = [dev newCommandQueue];
    MTLCaptureManager *m = MTLCaptureManager.sharedCaptureManager;
    id<MTLCaptureScope> a = [m newCaptureScopeWithDevice:dev], b = [m newCaptureScopeWithCommandQueue:q];
    printf("a device's scope: %d %d %d, a queue's: %d %d %d\n", a.device == dev, a.commandQueue == nil, a.mtl4CommandQueue == nil, b.device == dev,
           b.commandQueue == q, b.mtl4CommandQueue == nil);
    printf("its label: %d", a.label == nil);
    a.label = @"frame";
    printf(" %s; the default scope: %d", a.label.UTF8String, m.defaultCaptureScope == nil);
    m.defaultCaptureScope = a;
    printf(" %d\n", m.defaultCaptureScope == a);
    [a beginScope];
    printf("capturing: %d", m.isCapturing);
    [a endScope];
    printf(" %d; to a file %d, to the tools %d\n", m.isCapturing, [m supportsDestination:MTLCaptureDestinationGPUTraceDocument],
           [m supportsDestination:MTLCaptureDestinationDeveloperTools]);
    m.defaultCaptureScope = nil;
    MTLCaptureDescriptor *d = [[MTLCaptureDescriptor alloc] init];
    d.captureObject = a;
    NSError *e = nil;
    said("a capture", [m startCaptureWithDescriptor:d error:&e], &e);
}

static void
libraries(void)
{
    NSError *e = nil;
    printf("a default library: %d\n", [dev newDefaultLibrary] != nil);
    said("the program's", [dev newDefaultLibraryWithBundle:NSBundle.mainBundle error:&e] != nil, &e);
    said("a file that isn't there", [dev newLibraryWithURL:[NSURL fileURLWithPath:@"/nonexistent.metallib"] error:&e] != nil, &e);
    e = nil;
    BOOL made = [dev newLibraryWithData:dispatch_data_create("abcdefgh", 8, NULL, DISPATCH_DATA_DESTRUCTOR_DEFAULT) error:&e] != nil;
    printf("data that is none: %d %d\n", made, e != nil);
    printf("a function that isn't there: %d\n", [library newFunctionWithName:@"none"] != nil);
}

#endif

static MTLRenderPipelineDescriptor *
render(id<MTLBinaryArchive> archive)
{
    MTLRenderPipelineDescriptor *d = [[MTLRenderPipelineDescriptor alloc] init];
    d.vertexFunction = [library newFunctionWithName:@"corner"], d.fragmentFunction = [library newFunctionWithName:@"white"];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    d.binaryArchives = archive ? @[ archive ] : nil;
    return d;
}
#ifndef MISSING
static void
found(const char *what, id<MTLBinaryArchive> archive)
{
    const MTLPipelineOption only = MTLPipelineOptionFailOnBinaryArchiveMiss;
    NSError *e = nil;
    printf("-- %s\n", what);
    MTLComputePipelineDescriptor *c = [[MTLComputePipelineDescriptor alloc] init];
    c.binaryArchives = @[ archive ];
    c.computeFunction = [library newFunctionWithName:@"ones"];
    said("a kernel that is in it", [dev newComputePipelineStateWithDescriptor:c options:only reflection:NULL error:&e] != nil, &e);
    c.computeFunction = [library newFunctionWithName:@"twos"];
    said("one that isn't", [dev newComputePipelineStateWithDescriptor:c options:only reflection:NULL error:&e] != nil, &e);
    said("it's compiled then", [dev newComputePipelineStateWithDescriptor:c options:0 reflection:NULL error:&e] != nil, &e);
    MTLRenderPipelineDescriptor *r = render(archive);
    said("a drawing pipeline", [dev newRenderPipelineStateWithDescriptor:r options:only reflection:NULL error:&e] != nil, &e);
    r.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    said("for another format", [dev newRenderPipelineStateWithDescriptor:r options:only reflection:NULL error:&e] != nil, &e);
    r = render(archive), r.rasterSampleCount = 4;
    said("for four samples", [dev newRenderPipelineStateWithDescriptor:r options:only reflection:NULL error:&e] != nil, &e);
    r = render(archive), r.colorAttachments[0].blendingEnabled = YES;
    said("with blending", [dev newRenderPipelineStateWithDescriptor:r options:only reflection:NULL error:&e] != nil, &e);
    r = render(archive), r.fragmentFunction = [library newFunctionWithName:@"grey"];
    said("with another fragment function", [dev newRenderPipelineStateWithDescriptor:r options:only reflection:NULL error:&e] != nil, &e);
    said("without archives", [dev newRenderPipelineStateWithDescriptor:render(nil) options:only reflection:NULL error:&e] != nil, &e);
}
static void
archives(void)
{
    NSError *e = nil;
    MTLBinaryArchiveDescriptor *d = [[MTLBinaryArchiveDescriptor alloc] init];
    NSURL *file = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-metal-start-%d", getpid()]]];
    id<MTLBinaryArchive> made = [dev newBinaryArchiveWithDescriptor:d error:&e];
    said("an archive", made != nil, &e);
    d.url = [NSURL fileURLWithPath:@"/nonexistent"];
    said("from no file", [dev newBinaryArchiveWithDescriptor:d error:&e] != nil, &e);
    d.url = file;
    [[@"hello" dataUsingEncoding:NSUTF8StringEncoding] writeToURL:file atomically:YES];
    said("from another file", [dev newBinaryArchiveWithDescriptor:d error:&e] != nil, &e);
    said("saved empty", [made serializeToURL:file error:&e], &e);
    MTLComputePipelineDescriptor *c = [[MTLComputePipelineDescriptor alloc] init];
    c.computeFunction = [library newFunctionWithName:@"ones"];
    said("a kernel goes in", [made addComputePipelineFunctionsWithDescriptor:c error:&e], &e);
    said("and again", [made addComputePipelineFunctionsWithDescriptor:c error:&e], &e);
    said("a drawing pipeline goes in", [made addRenderPipelineFunctionsWithDescriptor:render(nil) error:&e], &e);
    said("saved nowhere", [made serializeToURL:[NSURL fileURLWithPath:@"/nonexistent/x"] error:&e], &e);
    said("saved", [made serializeToURL:file error:&e], &e);
    found("as made", made);
    id<MTLBinaryArchive> loaded = [dev newBinaryArchiveWithDescriptor:d error:&e];
    said("loaded", loaded != nil, &e);
    if (loaded)
        found("as loaded", loaded);
    [NSFileManager.defaultManager removeItemAtURL:file error:NULL];
}

/* An argument buffer's encoder by what reflection says of the parameter, and a region that a buffer gives. */
static void
bindings(void)
{
    NSError *e = nil;
    MTLComputePipelineReflection *r = nil;
    id<MTLComputePipelineState> p = [dev newComputePipelineStateWithFunction:[library newFunctionWithName:@"through"] options:MTLPipelineOptionBindingInfo reflection:&r error:&e];
    said("a kernel with an argument buffer", p != nil, &e);
    id<MTLBuffer> out = [dev newBufferWithLength:64 options:0];
    id<MTLArgumentEncoder> a = nil;
    for (id<MTLBinding> b in r.bindings)
        if (b.type == MTLBindingTypeBuffer && b.index == 1)
            a = [dev newArgumentEncoderWithBufferBinding:(id<MTLBufferBinding>)b];
    printf("its encoder: %d, %lu bytes\n", a != nil, (unsigned long)a.encodedLength);
    if (!p || !a)
        return;
    id<MTLBuffer> arguments = [dev newBufferWithLength:a.encodedLength options:0];
    [a setArgumentBuffer:arguments offset:0];
    [a setBuffer:out offset:0 atIndex:0];
    id<MTLCommandBuffer> b = [[dev newCommandQueue] commandBuffer];
    id<MTLComputeCommandEncoder> c = [b computeCommandEncoder];
    [c setComputePipelineState:p];
    [c setBuffer:arguments offset:0 atIndex:1];
    [c useResource:out usage:MTLResourceUsageWrite];
    [c dispatchThreads:MTLSizeMake(4, 1, 1) threadsPerThreadgroup:MTLSizeMake(4, 1, 1)];
    [c endEncoding];
    [b commit], [b waitUntilCompleted];
    const uint32_t *v = out.contents;
    printf("through it: %u %u %u %u\n", v[0], v[1], v[2], v[3]);

    MTLComputePipelineDescriptor *d = [[MTLComputePipelineDescriptor alloc] init];
    d.computeFunction = [library newFunctionWithName:@"fetched"];
    d.stageInputDescriptor = [MTLStageInputOutputDescriptor stageInputOutputDescriptor];
    d.stageInputDescriptor.attributes[0].format = MTLAttributeFormatUInt;
    d.stageInputDescriptor.attributes[0].bufferIndex = 1;
    d.stageInputDescriptor.layouts[1].stride = 4;
    d.stageInputDescriptor.layouts[1].stepFunction = MTLStepFunctionThreadPositionInGridX;
    p = [dev newComputePipelineStateWithDescriptor:d options:0 reflection:NULL error:&e];
    said("a kernel with attributes", p != nil, &e);
    if (!p)
        return;
    uint32_t in[8] = {10, 11, 12, 13, 14, 15, 16, 17};
    MTLStageInRegionIndirectArguments region = {{2, 0, 0}, {4, 1, 1}};
    id<MTLBuffer> where = [dev newBufferWithBytes:&region length:sizeof region options:0];
    b = [[dev newCommandQueue] commandBuffer];
    c = [b computeCommandEncoder];
    [c setComputePipelineState:p];
    [c setBuffer:out offset:0 atIndex:0];
    [c setBytes:in length:sizeof in atIndex:1];
    [c setStageInRegionWithIndirectBuffer:where indirectBufferOffset:0];
    [c dispatchThreads:MTLSizeMake(4, 1, 1) threadsPerThreadgroup:MTLSizeMake(4, 1, 1)];
    [c endEncoding];
    [b commit], [b waitUntilCompleted];
    printf("from a region in a buffer: %u %u %u %u\n", v[0], v[1], v[2], v[3]);
}

#else
/* The rest is Finch's alone, as metal-missing-test: features its device says it hasn't. Objects aren't made, and the error is the one Metal has for such a device. */
static void
missing(void)
{
    NSError *e = nil;
    printf("ray tracing %d, function pointers %d, dynamic libraries %d, counters %lu\n", dev.supportsRaytracing, dev.supportsFunctionPointers,
           dev.supportsDynamicLibraries, (unsigned long)dev.counterSets.count);
    said("a tile pipeline", [dev newRenderPipelineStateWithTileDescriptor:[[MTLTileRenderPipelineDescriptor alloc] init] options:0 reflection:NULL error:&e] != nil, &e);
    said("a mesh pipeline", [dev newRenderPipelineStateWithMeshDescriptor:[[MTLMeshRenderPipelineDescriptor alloc] init] options:0 reflection:NULL error:&e] != nil, &e);
    said("a dynamic library", [dev newDynamicLibrary:library error:&e] != nil, &e);
    said("a Metal 4 compiler", [dev newCompilerWithDescriptor:[[MTL4CompilerDescriptor alloc] init] error:&e] != nil, &e);
    said("an argument table", [dev newArgumentTableWithDescriptor:[[MTL4ArgumentTableDescriptor alloc] init] error:&e] != nil, &e);
    printf("a Metal 4 queue %d, an acceleration structure %d\n", [dev newMTL4CommandQueue] != nil, [dev newAccelerationStructureWithSize:1024] != nil);
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [dev newRenderPipelineStateWithMeshDescriptor:[[MTLMeshRenderPipelineDescriptor alloc] init] options:0
                                completionHandler:^(id<MTLRenderPipelineState> p, MTLRenderPipelineReflection *r, NSError *error) {
                                  (void)r;
                                  printf("a mesh pipeline, later: %d %d\n", p != nil, error != nil);
                                  dispatch_semaphore_signal(done);
                                }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);

    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:16 height:16 mipmapped:NO];
    t.usage = MTLTextureUsageRenderTarget;
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = [dev newTextureWithDescriptor:t];
    for (int draws = 0; draws < 2; draws++) {
        id<MTLCommandBuffer> b = [[dev newCommandQueue] commandBuffer];
        id<MTLRenderCommandEncoder> c = [b renderCommandEncoderWithDescriptor:pass];
        [c setMeshBytes:"abc" length:4 atIndex:0];
        [c setTileBuffer:nil offset:0 atIndex:0];
        [c setFragmentAccelerationStructure:nil atBufferIndex:0];
        if (draws)
            [c drawMeshThreadgroups:MTLSizeMake(1, 1, 1) threadsPerObjectThreadgroup:MTLSizeMake(1, 1, 1) threadsPerMeshThreadgroup:MTLSizeMake(1, 1, 1)];
        [c endEncoding];
        [b commit], [b waitUntilCompleted];
        e = b.error;
        said(draws ? "drawing with mesh functions completes" : "setting what isn't there completes", b.status == MTLCommandBufferStatusCompleted, &e);
    }
}

/* Every method a protocol has, the optional ones too where they must be there. */
static void
answers(id object, Protocol *protocol)
{
    if (!object) {
        printf("no object for %s\n", protocol_getName(protocol));
        return;
    }
    unsigned n = 0, lacking = 0;
    struct objc_method_description *all = protocol_copyMethodDescriptionList(protocol, YES, YES, &n);
    for (unsigned i = 0; i < n; i++)
        if (![object respondsToSelector:all[i].name])
            lacking++, printf("%s has no %s\n", protocol_getName(protocol), sel_getName(all[i].name));
    free(all);
    if (!lacking)
        printf("%s: every method is there\n", protocol_getName(protocol));
}
static void
methods(void)
{
    id<MTLCommandQueue> q = [dev newCommandQueue];
    id<MTLCommandBuffer> b = [q commandBuffer];
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:16 height:16 mipmapped:NO];
    t.usage = MTLTextureUsageRenderTarget;
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = [dev newTextureWithDescriptor:t];
    MTLHeapDescriptor *h = [[MTLHeapDescriptor alloc] init];
    h.size = 65536;
    MTLComputePipelineDescriptor *c = [[MTLComputePipelineDescriptor alloc] init];
    c.computeFunction = [library newFunctionWithName:@"ones"];
    answers(dev, @protocol(MTLDevice)), answers(q, @protocol(MTLCommandQueue)), answers(b, @protocol(MTLCommandBuffer));
    answers([dev newBufferWithLength:16 options:0], @protocol(MTLBuffer)), answers(pass.colorAttachments[0].texture, @protocol(MTLTexture));
    answers([dev newHeapWithDescriptor:h], @protocol(MTLHeap)), answers([dev newSharedEvent], @protocol(MTLSharedEvent)), answers(library, @protocol(MTLLibrary));
    answers([library newFunctionWithName:@"ones"], @protocol(MTLFunction));
    answers([dev newComputePipelineStateWithDescriptor:c options:0 reflection:NULL error:NULL], @protocol(MTLComputePipelineState));
    answers([dev newRenderPipelineStateWithDescriptor:render(nil) error:NULL], @protocol(MTLRenderPipelineState));
    answers([dev newBinaryArchiveWithDescriptor:[[MTLBinaryArchiveDescriptor alloc] init] error:NULL], @protocol(MTLBinaryArchive));
    id<MTLCommandEncoder> e = [b computeCommandEncoder];
    answers(e, @protocol(MTLComputeCommandEncoder)), [e endEncoding];
    e = [b blitCommandEncoder];
    answers(e, @protocol(MTLBlitCommandEncoder)), [e endEncoding];
    e = [b renderCommandEncoderWithDescriptor:pass];
    answers(e, @protocol(MTLRenderCommandEncoder)), [e endEncoding];
    e = [b parallelRenderCommandEncoderWithDescriptor:pass];
    answers(e, @protocol(MTLParallelRenderCommandEncoder)), [e endEncoding];
}
#endif

#ifdef MISSING
/* Files compressed with LZBitmap, which Finch hasn't: none is written, and what one holds compressed ends in an error, not in other bytes. */
static void
lzbitmap(void)
{
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-metal-lzbitmap-%d", getpid()]];
    printf("LZBitmap: writing %s", MTLIOCreateCompressionContext(path.fileSystemRepresentation, MTLIOCompressionMethodLZBitmap, 0) ? "begun" : "refused");
    printf(", a file %s\n", access(path.fileSystemRepresentation, F_OK) ? "not made" : "made");
    /* two chunks of 64 bytes: one as it was, one compressed */
    struct { uint64_t head[3], table[2][3]; uint8_t bytes[128]; } made = {{0xbadc0fee, 64, 2}, {{0, 72, 64}, {1, 136, 64}}, {0}};
    memset(made.bytes, 7, 64), memset(made.bytes + 64, 9, 64), memcpy(made.bytes + 64, "ZBM\x09", 4);
    [[NSData dataWithBytes:&made length:sizeof made] writeToFile:path atomically:NO];
    NSError *e = nil;
    id<MTLIOFileHandle> h = [dev newIOFileHandleWithURL:[NSURL fileURLWithPath:path] compressionMethod:MTLIOCompressionMethodLZBitmap error:&e];
    id<MTLIOCommandQueue> q = [dev newIOCommandQueueWithDescriptor:[[MTLIOCommandQueueDescriptor alloc] init] error:NULL];
    for (int n = 0; h && n < 3; n++) {
        uint8_t to[128];
        memset(to, 0xee, sizeof to);
        id<MTLIOCommandBuffer> b = [q commandBuffer];
        [b loadBytes:to size:n == 2 ? 128 : 64 sourceHandle:h sourceHandleOffset:n == 1 ? 64 : 0];
        [b commit], [b waitUntilCompleted];
        printf("  %s: status %ld, %s; %x %x\n", n == 2 ? "both" : n ? "the compressed chunk" : "the plain chunk", (long)b.status, b.error.localizedDescription.UTF8String ?: "no error", to[0], to[n == 2 ? 64 : 63]);
    }
    unlink(path.fileSystemRepresentation);
}
#endif

int
main(void)
{
    @autoreleasepool {
#ifdef MISSING
        dev = TEST_DEVICE_FOR("missing");
#else
        dev = TEST_DEVICE();
#endif
        NSError *e = nil;
        library = [dev newLibraryWithSource:@"#include <metal_stdlib>\n"
                                             "using namespace metal;\n"
                                             "struct Out { device uint *to [[id(0)]]; };\n"
                                             "struct In { uint v [[attribute(0)]]; };\n"
                                             "vertex float4 corner(uint i [[vertex_id]]) { return float4(i & 1, i >> 1, 0, 1); }\n"
                                             "fragment float4 white() { return 1; }\n"
                                             "fragment float4 grey() { return 0.5; }\n"
                                             "kernel void ones(device float *a [[buffer(0)]], uint i [[thread_position_in_grid]]) { a[i & 3] = 1; }\n"
                                             "kernel void twos(device float *a [[buffer(0)]], uint i [[thread_position_in_grid]]) { a[i & 3] = 2; }\n"
                                             "kernel void through(constant Out &out [[buffer(1)]], uint i [[thread_position_in_grid]]) { out.to[i & 3] = i + 5; }\n"
                                             "kernel void fetched(device uint *a [[buffer(0)]], In in [[stage_in]], uint i [[thread_position_in_grid]]) { a[i & 3] = in.v; }\n"
                                    options:nil error:&e];
        if (!library) {
            printf("no library: %s\n", e.localizedDescription.UTF8String);
            return 1;
        }
#ifdef MISSING
        missing(), lzbitmap(), methods();
#else
        scopes(), libraries(), archives(), bindings();
#endif
    }
    return 0;
}
