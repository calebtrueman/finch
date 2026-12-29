/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Pointers to functions: [[visible]] functions linked with a pipeline, their handles, tables of them as arguments and in argument buffers,
 * functions that differ by thread, that call others, that were specialized, and that are added to a pipeline later; what's said when one is missing.
 * No index here is outside its table, and no null is called.
 */
#import "metal-device.h"
#import <Foundation/Foundation.h>
#include <mach-o/getsect.h>
#include <mach-o/ldsyms.h>

static id<MTLDevice> dev;
static id<MTLCommandQueue> queue;
static id<MTLLibrary> lib;

/* A function that isn't there is never put into a table that is used: nothing runs with it. */
static BOOL hollow;
static id<MTLFunctionHandle>
there(id<MTLFunctionHandle> h)
{
    if (!h) hollow = YES, printf("a handle isn't there: what would use it isn't run\n");
    return h;
}

static const char *
said(NSError *e)
{
    if (!e) return "no error";
    NSArray *lines = [e.localizedDescription componentsSeparatedByString:@"\n"];
    /* (a driver has its own domain for what it can't link) */
    if ([lines[0] hasPrefix:@"Undefined symbols"] && lines.count > 1) return [NSString stringWithFormat:@"undefined: %@", lines[1]].UTF8String;
    /* (so has its compiler, and what follows a line isn't always the same) */
    if (e.code == 3 && ([e.domain hasPrefix:@"AGX"] || [e.domain isEqual:MTLLibraryErrorDomain])) return [NSString stringWithFormat:@"the device's compiler: %@", lines[0]].UTF8String;
    return [NSString stringWithFormat:@"%@ %ld: %@", e.domain, (long)e.code, e.localizedDescription].UTF8String;
}
static id<MTLFunction> fn(NSString *name) { return [lib newFunctionWithName:name]; }
static NSArray *
fns(NSString *names)
{
    NSMutableArray *a = [NSMutableArray array];
    for (NSString *n in [names componentsSeparatedByString:@" "]) if (n.length) [a addObject:fn(n)];
    return a;
}
static id<MTLComputePipelineState>
pipeline(NSString *kernel, NSString *linked, NSString *private, NSUInteger depth, MTLComputePipelineReflection **r)
{
    MTLComputePipelineDescriptor *d = [[MTLComputePipelineDescriptor alloc] init];
    d.computeFunction = fn(kernel);
    MTLLinkedFunctions *l = [MTLLinkedFunctions linkedFunctions];
    l.functions = fns(linked), l.privateFunctions = fns(private);
    d.linkedFunctions = l;
    if (depth) d.maxCallStackDepth = depth;
    NSError *e = nil;
    id<MTLComputePipelineState> p = [dev newComputePipelineStateWithDescriptor:d options:r ? MTLPipelineOptionBindingInfo | MTLPipelineOptionBufferTypeInfo : 0 reflection:r error:&e];
    printf("%s with [%s] and private [%s]: %s\n", kernel.UTF8String, linked.UTF8String, private.UTF8String, p ? "made" : "nil");
    if (e) printf("  %s\n", said(e));
    return p;
}
static id<MTLVisibleFunctionTable>
table(id<MTLComputePipelineState> p, NSString *names, NSUInteger count)
{
    MTLVisibleFunctionTableDescriptor *d = [MTLVisibleFunctionTableDescriptor visibleFunctionTableDescriptor];
    d.functionCount = count;
    id<MTLVisibleFunctionTable> t = [p newVisibleFunctionTableWithDescriptor:d];
    NSUInteger i = 0;
    for (id<MTLFunction> f in fns(names)) [t setFunction:there([p functionHandleWithFunction:f]) atIndex:i++];
    return t;
}
typedef void (^Set)(id<MTLComputeCommandEncoder> e);
static void
go(const char *what, id<MTLComputePipelineState> p, NSUInteger values, BOOL whole, Set set)
{
    if (!p || hollow) { hollow = NO; return; }
    id<MTLBuffer> out = [dev newBufferWithLength:1024 options:0];
    id<MTLCommandBuffer> b = [queue commandBuffer];
    id<MTLComputeCommandEncoder> e = [b computeCommandEncoder];
    [e setComputePipelineState:p], [e setBuffer:out offset:0 atIndex:0];
    if (set) set(e);
    [e dispatchThreads:MTLSizeMake(8, 1, 1) threadsPerThreadgroup:MTLSizeMake(8, 1, 1)];
    [e endEncoding], [b commit], [b waitUntilCompleted];
    printf("%s:", what);
    for (NSUInteger i = 0; i < values; i++)
        if (whole) printf(" %u", ((uint32_t *)out.contents)[i]);
        else printf(" %g", ((float *)out.contents)[i]);
    printf(" (%s)\n", said(b.error));
}

static void
handles(void)
{
    MTLComputePipelineReflection *r = nil;
    id<MTLComputePipelineState> p = pipeline(@"each", @"twice plus looped", @"", 0, &r);
    for (id<MTLBinding> b in r.bindings) printf("  binding %s type %ld index %lu access %ld used %d argument %d\n", b.name.UTF8String, (long)b.type, (unsigned long)b.index, (long)b.access, b.used, b.argument);
    for (NSString *n in @[ @"twice", @"plus", @"looped", @"scaled", @"each" ]) {
        id<MTLFunctionHandle> h = [n isEqual:@"scaled"] ? nil : [p functionHandleWithFunction:fn(n)];
        printf("  handle of %s: %s, type %ld, by name %s\n", n.UTF8String, h.name.UTF8String, (long)h.functionType, [p functionHandleWithName:n].name.UTF8String);
        if (h) printf("    device %d, the same again %d, id %d\n", h.device == dev, h == [p functionHandleWithFunction:fn(n)], h.gpuResourceID._impl != 0);
    }
    id<MTLVisibleFunctionTable> t = table(p, @"twice plus looped", 3);
    printf("  table: id %d, device %d, label %s, storage %ld, cpu cache %ld, hazards %ld, heap %d, options %lu, purgeable %ld, aliasable %d\n", t.gpuResourceID._impl != 0, t.device == dev, t.label.UTF8String,
           (long)t.storageMode, (long)t.cpuCacheMode, (long)t.hazardTrackingMode, t.heap != nil, (unsigned long)t.resourceOptions, (long)[t setPurgeableState:MTLPurgeableStateKeepCurrent], t.isAliasable);
    printf("  takes room %d, supports adding %d\n", t.allocatedSize > 0, p.supportIndirectCommandBuffers);
    printf("  of no functions: %d\n", table(p, @"", 0) != nil);
    go("each", p, 8, NO, ^(id<MTLComputeCommandEncoder> e) { [e setVisibleFunctionTable:t atBufferIndex:1]; });
    [t setFunction:there([p functionHandleWithFunction:fn(@"plus")]) atIndex:0];
    go("another first", p, 8, NO, ^(id<MTLComputeCommandEncoder> e) { [e setVisibleFunctionTables:&t withBufferRange:NSMakeRange(1, 1)]; });
    id<MTLFunctionHandle> two[2] = {there([p functionHandleWithFunction:fn(@"looped")]), there([p functionHandleWithFunction:fn(@"twice")])};
    [t setFunctions:two withRange:NSMakeRange(1, 2)];
    go("two others", p, 8, NO, ^(id<MTLComputeCommandEncoder> e) { [e setVisibleFunctionTable:t atBufferIndex:1]; });

    p = pipeline(@"sizes", @"twice", @"", 0, NULL);
    id<MTLVisibleFunctionTable> five = table(p, @"twice", 5);
    [five setFunction:[p functionHandleWithFunction:fn(@"twice")] atIndex:3];
    go("sizes", p, 8, YES, ^(id<MTLComputeCommandEncoder> e) { [e setVisibleFunctionTable:five atBufferIndex:1]; });
    [five setFunction:nil atIndex:3];
    go("one taken out", p, 8, YES, ^(id<MTLComputeCommandEncoder> e) { [e setVisibleFunctionTable:five atBufferIndex:1]; });
}

static void
linking(void)
{
    go("direct", pipeline(@"direct", @"", @"", 0, NULL), 8, NO, nil);
    pipeline(@"direct", @"twice calls", @"", 0, NULL);
    id<MTLLibrary> more = [dev newLibraryWithSource:@"[[visible]] float outer(float v, uint i) { return v * 3; }" options:nil error:NULL];
    for (int private = 0; private < 2; private++) {
        MTLComputePipelineDescriptor *d = [[MTLComputePipelineDescriptor alloc] init];
        d.computeFunction = fn(@"direct");
        MTLLinkedFunctions *l = [[MTLLinkedFunctions alloc] init];
        NSArray *all = @[ fn(@"twice"), fn(@"calls"), [more newFunctionWithName:@"outer"] ];
        if (private) l.privateFunctions = all;
        else l.functions = all;
        d.linkedFunctions = l;
        NSError *e = nil;
        id<MTLComputePipelineState> p = [dev newComputePipelineStateWithDescriptor:d options:0 reflection:nil error:&e];
        printf("direct, all linked%s: %s, %s; handle %d\n", private ? " as private" : "", p ? "made" : "nil", said(e), [p functionHandleWithFunction:fn(@"twice")] != nil);
        go("  direct", p, 8, NO, nil);
    }
    printf("types: %ld %ld\n", (long)fn(@"twice").functionType, (long)fn(@"each").functionType);
    /* (in no order) */
    for (NSString *n in [lib.functionNames sortedArrayUsingSelector:@selector(compare:)]) printf(" %s", n.UTF8String);
    printf("\n");
    pipeline(@"each", @"twice twice", @"", 0, NULL);
    pipeline(@"each", @"sizes", @"", 0, NULL);
}

static void
others(void)
{
    /* functions of other types, tables passed on, and textures */
    id<MTLComputePipelineState> p = pipeline(@"many", @"twice plus counted turned through looked", @"", 2, NULL);
    id<MTLVisibleFunctionTable> t = table(p, @"twice plus", 2);
    id<MTLBuffer> n = [dev newBufferWithLength:4 options:0];
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Float width:8 height:1 mipmapped:NO];
    id<MTLTexture> x = [dev newTextureWithDescriptor:td];
    [x replaceRegion:MTLRegionMake2D(0, 0, 8, 1) mipmapLevel:0 withBytes:(float[8]){1, 2, 4, 8, 16, 32, 64, 128} bytesPerRow:32];
    MTLSamplerDescriptor *sd = [[MTLSamplerDescriptor alloc] init];
    sd.minFilter = sd.magFilter = MTLSamplerMinMagFilterLinear;
    id<MTLSamplerState> s = [dev newSamplerStateWithDescriptor:sd];
    go("many", p, 32, NO, ^(id<MTLComputeCommandEncoder> e) {
      [e setVisibleFunctionTable:t atBufferIndex:1], [e setVisibleFunctionTable:table(p, @"counted", 1) atBufferIndex:2], [e setVisibleFunctionTable:table(p, @"turned", 1) atBufferIndex:3];
      [e setVisibleFunctionTable:table(p, @"through", 1) atBufferIndex:4], [e setVisibleFunctionTable:table(p, @"looked", 1) atBufferIndex:5], [e setBuffer:n offset:0 atIndex:6], [e setTexture:x atIndex:0], [e setSamplerState:s atIndex:0];
    });
    printf("counted %u\n", *(uint32_t *)n.contents);
}

static void
argumentBuffers(void)
{
    MTLComputePipelineReflection *r = nil;
    id<MTLComputePipelineState> p = pipeline(@"held", @"twice plus looped", @"", 0, &r);
    for (id<MTLBinding> b in r.bindings)
        if (b.type == MTLBindingTypeBuffer && b.index == 1)
            for (MTLStructMember *m in ((id<MTLBufferBinding>)b).bufferStructType.members)
                printf("  member %s type %ld at %lu index %lu\n", m.name.UTF8String, (long)m.dataType, (unsigned long)m.offset, (unsigned long)m.argumentIndex);
    id<MTLVisibleFunctionTable> t = table(p, @"twice plus looped", 3), u = table(p, @"plus", 1);
    id<MTLArgumentEncoder> a = [fn(@"held") newArgumentEncoderWithBufferIndex:1];
    printf("  encoder: %lu bytes\n", (unsigned long)a.encodedLength);
    id<MTLBuffer> b = [dev newBufferWithLength:a.encodedLength options:0];
    [a setArgumentBuffer:b offset:0], [a setVisibleFunctionTable:t atIndex:0], *(float *)[a constantDataAtIndex:1] = 7;
    id<MTLVisibleFunctionTable> both[2] = {u, nil};
    [a setVisibleFunctionTables:both withRange:NSMakeRange(2, 2)];
    printf("  what's held is the id: %d\n", *(uint64_t *)b.contents == t.gpuResourceID._impl);
    go("held", p, 8, NO, ^(id<MTLComputeCommandEncoder> e) { [e setBuffer:b offset:0 atIndex:1], [e useResource:t usage:MTLResourceUsageRead], [e useResource:u usage:MTLResourceUsageRead]; });
    p = pipeline(@"raw", @"twice plus looped", @"", 0, NULL);
    t = table(p, @"looped twice plus", 3);
    MTLResourceID which = t.gpuResourceID;
    go("by its id", p, 8, NO, ^(id<MTLComputeCommandEncoder> e) { [e setBytes:&which length:sizeof which atIndex:1], [e useResource:t usage:MTLResourceUsageRead]; });
}

static void
specialized(void)
{
    MTLComputePipelineDescriptor *d = [[MTLComputePipelineDescriptor alloc] init];
    d.computeFunction = fn(@"each");
    NSMutableArray *all = [NSMutableArray array];
    NSError *e = nil;
    for (int i = 0; i < 3; i++) {
        MTLFunctionDescriptor *f = [MTLFunctionDescriptor functionDescriptor];
        f.name = @"scaled", f.specializedName = [NSString stringWithFormat:@"by%d", i];
        MTLFunctionConstantValues *v = [[MTLFunctionConstantValues alloc] init];
        [v setConstantValue:&(float){(float)i + 0.5f} type:MTLDataTypeFloat atIndex:0];
        f.constantValues = v;
        id<MTLFunction> one = [lib newFunctionWithDescriptor:f error:&e];
        printf("specialized: %s, %s\n", one.name.UTF8String, said(e));
        [all addObject:one];
    }
    MTLLinkedFunctions *l = [[MTLLinkedFunctions alloc] init];
    l.functions = all, d.linkedFunctions = l;
    id<MTLComputePipelineState> p = [dev newComputePipelineStateWithDescriptor:d options:0 reflection:nil error:&e];
    MTLVisibleFunctionTableDescriptor *td = [[MTLVisibleFunctionTableDescriptor alloc] init];
    td.functionCount = 3;
    id<MTLVisibleFunctionTable> t = [p newVisibleFunctionTableWithDescriptor:td];
    for (NSUInteger i = 0; i < 3; i++) {
        id<MTLFunctionHandle> h = [p functionHandleWithFunction:all[i]];
        printf("  %s", h.name.UTF8String), [t setFunction:there(h) atIndex:i];
    }
    printf("\n");
    go("specialized", p, 8, NO, ^(id<MTLComputeCommandEncoder> c) { [c setVisibleFunctionTable:t atBufferIndex:1]; });
}

/* What a descriptor holds of constants is its own copy. */
static void
constants(void)
{
    MTLFunctionConstantValues *v = [[MTLFunctionConstantValues alloc] init], *same = [[MTLFunctionConstantValues alloc] init];
    [v setConstantValue:&(float){3} type:MTLDataTypeFloat atIndex:0], [same setConstantValue:&(float){3} type:MTLDataTypeFloat atIndex:0];
    MTLFunctionConstantValues *copy = [v copy];
    printf("constants: a copy is equal %d, others with the same values %d, others %d\n", [copy isEqual:v], [same isEqual:v], [[[MTLFunctionConstantValues alloc] init] isEqual:v]);
    MTLFunctionDescriptor *d = [MTLFunctionDescriptor functionDescriptor];
    d.name = @"constants", d.constantValues = v;
    [v setConstantValue:&(float){5} type:MTLDataTypeFloat atIndex:0];
    NSError *e = nil;
    id<MTLFunction> f = [lib newFunctionWithDescriptor:d error:&e];
    go("from a descriptor", f ? [dev newComputePipelineStateWithFunction:f error:&e] : nil, 8, NO, nil);
    __block id<MTLFunction> later = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [lib newFunctionWithName:@"constants" constantValues:v completionHandler:^(id<MTLFunction> one, NSError *error) { later = one, dispatch_semaphore_signal(done); }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    go("made meanwhile", later ? [dev newComputePipelineStateWithFunction:later error:&e] : nil, 8, NO, nil);
}

static void
added(void)
{
    MTLComputePipelineDescriptor *d = [[MTLComputePipelineDescriptor alloc] init];
    d.computeFunction = fn(@"first"), d.supportAddingBinaryFunctions = YES;
    NSError *e = nil;
    id<MTLComputePipelineState> p = [dev newComputePipelineStateWithDescriptor:d options:0 reflection:nil error:&e];
    printf("nothing linked yet: %s, %s\n", p ? "made" : "nil", said(e));
    MTLFunctionDescriptor *f = [MTLFunctionDescriptor functionDescriptor];
    f.name = @"looped", f.options = MTLFunctionOptionCompileToBinary;
    id<MTLFunction> binary = [lib newFunctionWithDescriptor:f error:&e];
    printf("binary: %s, options %lu, %s\n", binary.name.UTF8String, (unsigned long)binary.options, said(e));
    id<MTLComputePipelineState> q = [p newComputePipelineStateWithAdditionalBinaryFunctions:@[ binary ] error:&e];
    printf("added: %s, %s; handles %d %d\n", q ? "made" : "nil", said(e), [p functionHandleWithFunction:binary] != nil, [q functionHandleWithFunction:binary] != nil);
    MTLVisibleFunctionTableDescriptor *td = [[MTLVisibleFunctionTableDescriptor alloc] init];
    td.functionCount = 1;
    id<MTLVisibleFunctionTable> t = [q newVisibleFunctionTableWithDescriptor:td];
    [t setFunction:there([q functionHandleWithFunction:binary]) atIndex:0];
    go("added", q, 8, NO, ^(id<MTLComputeCommandEncoder> c) { [c setVisibleFunctionTable:t atBufferIndex:1]; });
    MTLLinkedFunctions *l = [[MTLLinkedFunctions alloc] init];
    l.binaryFunctions = @[ binary ], l.functions = @[ fn(@"plus") ], d.linkedFunctions = l;
    p = [dev newComputePipelineStateWithDescriptor:d options:0 reflection:nil error:&e];
    printf("linked as binary: %s, %s; handles %d %d\n", p ? "made" : "nil", said(e), [p functionHandleWithFunction:binary] != nil, [p functionHandleWithFunction:fn(@"plus")] != nil);
}

static void
drawing(void)
{
    MTLRenderPipelineDescriptor *d = [[MTLRenderPipelineDescriptor alloc] init];
    d.vertexFunction = fn(@"corner"), d.fragmentFunction = fn(@"colour"), d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA32Float;
    MTLLinkedFunctions *v = [[MTLLinkedFunctions alloc] init], *f = [[MTLLinkedFunctions alloc] init];
    v.functions = fns(@"twice"), f.functions = fns(@"plus looped twice");
    d.vertexLinkedFunctions = v, d.fragmentLinkedFunctions = f;
    NSError *e = nil;
    id<MTLRenderPipelineState> p = [dev newRenderPipelineStateWithDescriptor:d error:&e];
    printf("drawing: %s, %s\n", p ? "made" : "nil", said(e));
    if (!p) return;
    printf("  handles: vertex %d %d, fragment %d %d\n", [p functionHandleWithFunction:fn(@"twice") stage:MTLRenderStageVertex] != nil, [p functionHandleWithFunction:fn(@"plus") stage:MTLRenderStageVertex] != nil,
           [p functionHandleWithFunction:fn(@"twice") stage:MTLRenderStageFragment] != nil, [p functionHandleWithFunction:fn(@"plus") stage:MTLRenderStageFragment] != nil);
    MTLVisibleFunctionTableDescriptor *td = [[MTLVisibleFunctionTableDescriptor alloc] init];
    td.functionCount = 3;
    id<MTLVisibleFunctionTable> vt = [p newVisibleFunctionTableWithDescriptor:td stage:MTLRenderStageVertex], ft = [p newVisibleFunctionTableWithDescriptor:td stage:MTLRenderStageFragment];
    [vt setFunction:there([p functionHandleWithFunction:fn(@"twice") stage:MTLRenderStageVertex]) atIndex:0];
    NSUInteger i = 0;
    for (id<MTLFunction> one in f.functions) [ft setFunction:there([p functionHandleWithFunction:one stage:MTLRenderStageFragment]) atIndex:i++];
    if (hollow) { hollow = NO; return; }
    MTLTextureDescriptor *x = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:8 height:2 mipmapped:NO];
    x.usage = MTLTextureUsageRenderTarget;
    id<MTLTexture> to = [dev newTextureWithDescriptor:x];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = to, pass.colorAttachments[0].loadAction = MTLLoadActionClear, pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> b = [queue commandBuffer];
    id<MTLRenderCommandEncoder> c = [b renderCommandEncoderWithDescriptor:pass];
    [c setRenderPipelineState:p], [c setVertexVisibleFunctionTable:vt atBufferIndex:1], [c setFragmentVisibleFunctionTables:&ft withBufferRange:NSMakeRange(2, 1)];
    [c drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3], [c endEncoding], [b commit], [b waitUntilCompleted];
    float got[2][8][4];
    [to getBytes:got bytesPerRow:128 fromRegion:MTLRegionMake2D(0, 0, 8, 2) mipmapLevel:0];
    for (int y = 0; y < 2; y++)
        for (int k = 0; k < 8; k++) printf(" %g,%g", (double)got[y][k][0], (double)got[y][k][1]);
    printf(" (%s)\n", said(b.error));
}

int
main(void)
{
        @autoreleasepool {
        dev = TEST_DEVICE();
        if (!dev) return printf("no device\n"), 1;
        queue = [dev newCommandQueue];
        printf("function pointers %d, in render pipelines %d\n", dev.supportsFunctionPointers, dev.supportsFunctionPointersFromRender);
        NSError *e = nil;
        for (int tools = 0; tools < 2; tools++) {
            unsigned long size = 0;
            const uint8_t *bytes = getsectiondata(&_mh_execute_header, "__DATA", tools ? "library" : "source", &size);
            printf("--- %s\n", tools ? "from Metal's tools" : "from source");
            if (tools) lib = [dev newLibraryWithData:dispatch_data_create(bytes, size, NULL, DISPATCH_DATA_DESTRUCTOR_DEFAULT) error:&e];
            else lib = [dev newLibraryWithSource:[[NSString alloc] initWithBytes:bytes length:size encoding:NSUTF8StringEncoding] options:nil error:&e];
            if (!lib) return printf("%s\n", said(e)), 1;
            handles(), others(), argumentBuffers(), specialized(), constants(), added(), drawing(), linking();
        }
    }
    return 0;
}
