/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Binary archives. Pipelines are quick to make here and nothing of them is worth keeping, so an archive holds which functions, for which
 * pipelines, were added; that is what an app can see of one: whether a pipeline's functions are in it (MTLPipelineOptionFailOnBinaryArchiveMiss),
 * also after it was saved and loaded. An archive with other devices' code, as apps ship them, has nothing for this one.
 */
#import "MTLSoft.h"
#import <CommonCrypto/CommonDigest.h>

static const char kMagic[8] = {'F', 'i', 'n', 'c', 'h', 'B', 'A', '1'};

static NSError *
wrong(NSInteger code, NSString *what)
{
    return FinchMTLError(MTLBinaryArchiveDomain, code, what);
}
#define FAIL(code, ...)                                             \
    do {                                                            \
        if (error)                                                  \
            *error = wrong(code, [NSString stringWithFormat:__VA_ARGS__]); \
        return 0;                                                   \
    } while (0)

/* A function, its constants' values, and what of the pipeline its code depends on. */
static NSString *
key(id<MTLFunction> function, NSString *rest)
{
    FinchMTLFunction *f = (FinchMTLFunction *)function;
    NSMutableString *all = [NSMutableString stringWithFormat:@"%@\n%@\n%@\n", f->_module.identity, f->_name, rest];
    NSArray *names = [f->_values.allKeys sortedArrayUsingComparator:^(id a, id b) { return [[a description] compare:[b description]]; }];
    for (id name in names)
        [all appendFormat:@"%@=%@ %@\n", name, f->_values[name][0], [f->_values[name][1] base64EncodedStringWithOptions:0]];
    NSData *text = [all dataUsingEncoding:NSUTF8StringEncoding];
    uint8_t sum[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(text.bytes, (CC_LONG)text.length, sum);
    return [[NSData dataWithBytes:sum length:sizeof sum] base64EncodedStringWithOptions:0];
}

static NSDictionary<NSString *, NSString *> *
compute_keys(MTLComputePipelineDescriptor *d)
{
    NSMutableString *in = [NSMutableString stringWithString:@"compute"];
    for (unsigned i = 0; d.stageInputDescriptor && i < 31; i++) {
        MTLAttributeDescriptor *a = d.stageInputDescriptor.attributes[i];
        MTLBufferLayoutDescriptor *l = d.stageInputDescriptor.layouts[i];
        [in appendFormat:@" %lu,%lu,%lu %lu,%lu,%lu", a.format, a.offset, a.bufferIndex, l.stride, l.stepFunction, l.stepRate];
    }
    return d.computeFunction ? @{key(d.computeFunction, in) : d.computeFunction.name} : @{};
}
static NSDictionary<NSString *, NSString *> *
render_keys(MTLRenderPipelineDescriptor *d)
{
    NSMutableString *vertex = [NSMutableString stringWithFormat:@"vertex %d", d.rasterizationEnabled];
    for (unsigned i = 0; d.vertexDescriptor && i < 31; i++) {
        MTLVertexAttributeDescriptor *a = d.vertexDescriptor.attributes[i];
        MTLVertexBufferLayoutDescriptor *l = d.vertexDescriptor.layouts[i];
        [vertex appendFormat:@" %lu,%lu,%lu %lu,%lu,%lu", a.format, a.offset, a.bufferIndex, l.stride, l.stepFunction, l.stepRate];
    }
    NSMutableString *fragment = [NSMutableString stringWithFormat:@"fragment %lu %d %d %lu %lu", d.rasterSampleCount, d.alphaToCoverageEnabled, d.alphaToOneEnabled,
                                                                  d.depthAttachmentPixelFormat, d.stencilAttachmentPixelFormat];
    for (unsigned i = 0; i < 8; i++) {
        MTLRenderPipelineColorAttachmentDescriptor *c = d.colorAttachments[i];
        if (c.pixelFormat == MTLPixelFormatInvalid)
            continue;
        [fragment appendFormat:@" %u:%lu,%lu", i, c.pixelFormat, c.writeMask];
        if (c.blendingEnabled)
            [fragment appendFormat:@",%lu,%lu,%lu,%lu,%lu,%lu", c.rgbBlendOperation, c.alphaBlendOperation, c.sourceRGBBlendFactor, c.destinationRGBBlendFactor,
                                   c.sourceAlphaBlendFactor, c.destinationAlphaBlendFactor];
    }
    NSMutableDictionary *all = [NSMutableDictionary dictionary];
    if (d.vertexFunction)
        all[key(d.vertexFunction, vertex)] = d.vertexFunction.name;
    if (d.fragmentFunction)
        all[key(d.fragmentFunction, fragment)] = d.fragmentFunction.name;
    return all;
}

@interface FinchMTLArchive : NSObject <MTLBinaryArchive>
@end

@implementation FinchMTLArchive {
    NSMutableDictionary<NSString *, NSString *> *_functions;     /* their names, by key */
}
@synthesize label = _label;

- (instancetype)initWithDescriptor:(MTLBinaryArchiveDescriptor *)d error:(NSError **)error
{
    if (!(self = [super init]))
        return nil;
    _functions = [NSMutableDictionary dictionary];
    if (!d.url)
        return self;
    NSData *data = [NSData dataWithContentsOfURL:d.url options:0 error:NULL];
    if (!data)
        FAIL(MTLBinaryArchiveErrorInvalidFile, @"Invalid URL");
    static const uint8_t others[4] = {0xcb, 0xfe, 0xba, 0xbe};
    if (data.length >= sizeof others && !memcmp(data.bytes, others, sizeof others))
        return self;
    NSDictionary *in = data.length > sizeof kMagic && !memcmp(data.bytes, kMagic, sizeof kMagic)
                           ? [NSPropertyListSerialization propertyListWithData:[data subdataWithRange:NSMakeRange(sizeof kMagic, data.length - sizeof kMagic)]
                                                                       options:0 format:NULL error:NULL]
                           : nil;
    if (![in isKindOfClass:NSDictionary.class])
        FAIL(MTLBinaryArchiveErrorInvalidFile, @"The file %@ has an invalid format.", d.url);
    [_functions setDictionary:in];
    return self;
}
- (id<MTLDevice>)device { return FinchMTLDevice.shared; }
- (BOOL)has:(NSString *)function
{
    @synchronized(self) {
        return _functions[function] != nil;
    }
}
- (void)add:(NSDictionary<NSString *, NSString *> *)functions
{
    @synchronized(self) {
        [_functions addEntriesFromDictionary:functions];
    }
}

/* (what couldn't be made into a pipeline isn't added) */
- (BOOL)addComputePipelineFunctionsWithDescriptor:(MTLComputePipelineDescriptor *)d error:(NSError **)error
{
    if (![[FinchMTLComputePipelineState alloc] initWithDescriptor:d error:error])
        return NO;
    [self add:compute_keys(d)];
    return YES;
}
- (BOOL)addRenderPipelineFunctionsWithDescriptor:(MTLRenderPipelineDescriptor *)d error:(NSError **)error
{
    if (![[FinchMTLRenderPipelineState alloc] initWithDescriptor:d error:error])
        return NO;
    [self add:render_keys(d)];
    return YES;
}
/* (it's no pipeline's, so none finds it) */
- (BOOL)addFunctionWithDescriptor:(MTLFunctionDescriptor *)d library:(id<MTLLibrary>)library error:(NSError **)error
{
    id<MTLFunction> f = [library newFunctionWithDescriptor:d error:error];
    if (!f)
        return NO;
    [self add:@{key(f, @"function") : f.name}];
    return YES;
}
- (BOOL)addTileRenderPipelineFunctionsWithDescriptor:(MTLTileRenderPipelineDescriptor *)d error:(NSError **)error
{
    return [FinchMTLDevice.shared newRenderPipelineStateWithTileDescriptor:d options:0 reflection:NULL error:error] != nil;
}
- (BOOL)addMeshRenderPipelineFunctionsWithDescriptor:(MTLMeshRenderPipelineDescriptor *)d error:(NSError **)error
{
    return [FinchMTLDevice.shared newRenderPipelineStateWithMeshDescriptor:d options:0 reflection:NULL error:error] != nil;
}
- (BOOL)addLibraryWithDescriptor:(MTLStitchedLibraryDescriptor *)d error:(NSError **)error
{
    return [FinchMTLDevice.shared newLibraryWithStitchedDescriptor:d error:error] != nil;
}

- (BOOL)serializeToURL:(NSURL *)url error:(NSError **)error
{
    NSMutableData *data = [NSMutableData dataWithBytes:kMagic length:sizeof kMagic];
    @synchronized(self) {
        if (!_functions.count)
            FAIL(MTLBinaryArchiveErrorCompilationFailure, @"Nothing to serialize");
        [data appendData:[NSPropertyListSerialization dataWithPropertyList:_functions format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL]];
    }
    if (![data writeToURL:url options:NSDataWritingAtomic error:NULL])
        FAIL(MTLBinaryArchiveErrorInvalidFile, @"Invalid URL");
    return YES;
}
@end

static BOOL
in_archives(NSArray<id<MTLBinaryArchive>> *archives, NSDictionary<NSString *, NSString *> *functions, NSString *kind, NSError **error)
{
    for (NSString *one in archives.count ? functions : nil) {
        BOOL found = NO;
        for (FinchMTLArchive *a in archives)
            found |= [a has:one];
        if (!found)
            FAIL(MTLBinaryArchiveErrorCompilationFailure, @"Unable to find function \"%@\" (%@ pipeline) in binary archives.", functions[one], kind);
    }
    return YES;
}
BOOL
FinchMTLInArchives(id descriptor, MTLPipelineOption options, NSError **error)
{
    if (!(options & MTLPipelineOptionFailOnBinaryArchiveMiss))
        return YES;
    if ([descriptor isKindOfClass:MTLComputePipelineDescriptor.class])
        return in_archives(((MTLComputePipelineDescriptor *)descriptor).binaryArchives, compute_keys(descriptor), @"compute", error);
    return in_archives(((MTLRenderPipelineDescriptor *)descriptor).binaryArchives, render_keys(descriptor), @"render", error);
}

@implementation FinchMTLDevice (Archives)
- (id<MTLBinaryArchive>)newBinaryArchiveWithDescriptor:(MTLBinaryArchiveDescriptor *)d error:(NSError **)error
{
    if (!d)
        FAIL(MTLBinaryArchiveErrorUnexpectedElement, @"MTLBinaryArchive descriptor must not be nil.");
    return [[FinchMTLArchive alloc] initWithDescriptor:d error:error];
}
@end
