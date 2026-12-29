/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The descriptor methods that aren't properties: the texture descriptor's factories,
 * resets back to the defaults, sample positions, function constant values, the
 * rasterization rate descriptors, function stitching nodes, and the capture manager
 * (whose scopes are there, but which captures only with Xcode's tools).
 */
#import "Metal_Finch.h"
#import <objc/runtime.h>

/* (Apple's headers name designated initializers these categories add to) */
#pragma clang diagnostic ignored "-Wobjc-designated-initializers"
#pragma clang diagnostic ignored "-Wnonnull"

static const void *kConstants = &kConstants; // MTLFunctionConstantValues' values

/* Every property back to what a new descriptor has, and nothing at any index. */
static void
reset(id object)
{
    id fresh = [[[object class] alloc] init];
    for (Class c = [object class]; c && c != [NSObject class]; c = class_getSuperclass(c)) {
        unsigned n = 0;
        objc_property_t *props = class_copyPropertyList(c, &n);
        for (unsigned i = 0; i < n; i++) {
            char *ivar = property_copyAttributeValue(props[i], "V");
            if (ivar) {
                NSString *k = @(property_getName(props[i]));
                [object setValue:[fresh valueForKey:k] forKey:k];
                free(ivar);
            }
        }
        free(props);
    }
    FinchMTLArrayClear(object);
    objc_setAssociatedObject(object, kConstants, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

#define RESETS(cls) \
    @implementation cls (FinchReset) \
    -(void)reset { reset(self); } \
    @end
RESETS(MTLRenderPipelineDescriptor)
RESETS(MTLComputePipelineDescriptor)
RESETS(MTLTileRenderPipelineDescriptor)
RESETS(MTLMeshRenderPipelineDescriptor)
RESETS(MTLVertexDescriptor)
RESETS(MTLStageInputOutputDescriptor)
RESETS(MTLFunctionConstantValues)
RESETS(MTL4ComputePipelineDescriptor)
RESETS(MTL4MeshRenderPipelineDescriptor)
RESETS(MTL4RenderPipelineColorAttachmentDescriptor)
RESETS(MTL4RenderPipelineBinaryFunctionsDescriptor)
RESETS(MTL4RenderPipelineDescriptor)
RESETS(MTL4TileRenderPipelineDescriptor)
RESETS(MTL4MachineLearningPipelineDescriptor)
RESETS(MTL4RenderPipelineColorAttachmentDescriptorArray)
RESETS(MTLLogicalToPhysicalColorAttachmentMap)

/* The resource options are the three modes together, set either way. */
#define RESOURCE_OPTIONS(cls) \
    @implementation cls (FinchResourceOptions) \
    -(MTLResourceOptions)resourceOptions \
    { \
        return self.cpuCacheMode << MTLResourceCPUCacheModeShift | self.storageMode << MTLResourceStorageModeShift | \
               self.hazardTrackingMode << MTLResourceHazardTrackingModeShift; \
    } \
    -(void)setResourceOptions : (MTLResourceOptions)options \
    { \
        self.cpuCacheMode = (options & MTLResourceCPUCacheModeMask) >> MTLResourceCPUCacheModeShift; \
        self.storageMode = (options & MTLResourceStorageModeMask) >> MTLResourceStorageModeShift; \
        self.hazardTrackingMode = (options & MTLResourceHazardTrackingModeMask) >> MTLResourceHazardTrackingModeShift; \
    } \
    @end
RESOURCE_OPTIONS(MTLTextureDescriptor)
RESOURCE_OPTIONS(MTLHeapDescriptor)

@implementation MTLTextureDescriptor (FinchFactories)

static NSUInteger
mip_levels(NSUInteger w, NSUInteger h)
{
    NSUInteger m = MAX(w, h), levels = 1;
    while (m > 1) {
        m >>= 1;
        levels++;
    }
    return levels;
}

+ (MTLTextureDescriptor *)texture2DDescriptorWithPixelFormat:(MTLPixelFormat)pixelFormat width:(NSUInteger)width
                                                       height:(NSUInteger)height mipmapped:(BOOL)mipmapped
{
    MTLTextureDescriptor *d = [[MTLTextureDescriptor alloc] init];
    d.textureType = MTLTextureType2D;
    d.pixelFormat = pixelFormat;
    d.width = width;
    d.height = height;
    d.mipmapLevelCount = mipmapped ? mip_levels(width, height) : 1;
    return d;
}

+ (MTLTextureDescriptor *)textureCubeDescriptorWithPixelFormat:(MTLPixelFormat)pixelFormat size:(NSUInteger)size
                                                      mipmapped:(BOOL)mipmapped
{
    MTLTextureDescriptor *d = [[MTLTextureDescriptor alloc] init];
    d.textureType = MTLTextureTypeCube;
    d.pixelFormat = pixelFormat;
    d.width = size;
    d.height = size;
    d.mipmapLevelCount = mipmapped ? mip_levels(size, size) : 1;
    return d;
}

+ (MTLTextureDescriptor *)textureBufferDescriptorWithPixelFormat:(MTLPixelFormat)pixelFormat width:(NSUInteger)width
                                                  resourceOptions:(MTLResourceOptions)resourceOptions
                                                            usage:(MTLTextureUsage)usage
{
    MTLTextureDescriptor *d = [[MTLTextureDescriptor alloc] init];
    d.textureType = MTLTextureTypeTextureBuffer;
    d.pixelFormat = pixelFormat;
    d.width = width;
    d.resourceOptions = resourceOptions;
    d.cpuCacheMode = (MTLCPUCacheMode)(resourceOptions & 0xF);
    d.storageMode = (MTLStorageMode)((resourceOptions >> MTLResourceStorageModeShift) & 0xF);
    d.hazardTrackingMode = (MTLHazardTrackingMode)((resourceOptions >> MTLResourceHazardTrackingModeShift) & 0x3);
    d.usage = usage;
    return d;
}

@end

/* Sample positions, kept with the descriptor. */
static const void *kPositions = &kPositions;

static void
set_positions(id object, const MTLSamplePosition *positions, NSUInteger count)
{
    const char *wrong = NULL;
    char text[160];
    if (count && count != 2 && count != 4 && count != 8)
        snprintf(text, sizeof text, "count (%lu) is not a supported sample count for custom positions.", (unsigned long)count), wrong = text;
    else if (count && !positions)
        snprintf(text, sizeof text, "Non-zero count (%lu) provided with a NULL positions parameter.", (unsigned long)count), wrong = text;
    for (NSUInteger i = 0; i < count && !wrong; i++)
        for (int k = 0; k < 2 && !wrong; k++) {
            float v = k ? positions[i].y : positions[i].x;
            if (!(v >= 0 && v < 1))
                snprintf(text, sizeof text, "Provided sample position %c-coordinate (%f) at index %lu is not within the range [0,1).", "xy"[k], v, (unsigned long)i), wrong = text;
        }
    if (wrong) {
        fprintf(stderr, "setSamplePositions:count:: failed assertion `%s'\n", wrong);
        abort();
    }
    objc_setAssociatedObject(object, kPositions,
                             positions && count ? [NSData dataWithBytes:positions length:count * sizeof *positions] : nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static NSUInteger
get_positions(id object, MTLSamplePosition *positions, NSUInteger count)
{
    NSData *d = objc_getAssociatedObject(object, kPositions);
    NSUInteger have = d.length / sizeof(MTLSamplePosition);
    if (count && count != have) {
        fprintf(stderr, "getSamplePositions:count:: failed assertion `Non-zero count (%lu) does not match the number of programmed custom sample positions (%lu).'\n",
                (unsigned long)count, (unsigned long)have);
        abort();
    }
    if (positions && count)
        memcpy(positions, d.bytes, have * sizeof *positions);
    return have;
}

@implementation MTLRenderPassDescriptor (FinchSamplePositions)
- (void)setSamplePositions:(const MTLSamplePosition *)positions count:(NSUInteger)count { set_positions(self, positions, count); }
- (NSUInteger)getSamplePositions:(MTLSamplePosition *)positions count:(NSUInteger)count { return get_positions(self, positions, count); }
@end

@implementation MTL4RenderPassDescriptor (FinchSamplePositions)
- (void)setSamplePositions:(const MTLSamplePosition *)positions count:(NSUInteger)count { set_positions(self, positions, count); }
- (NSUInteger)getSamplePositions:(MTLSamplePosition *)positions count:(NSUInteger)count { return get_positions(self, positions, count); }
@end

/* --- function constant values: by index and by name, each its type and bytes --- */

static size_t
data_type_size(MTLDataType t)
{
    switch (t) {
    case MTLDataTypeBool: case MTLDataTypeChar: case MTLDataTypeUChar: return 1;
    case MTLDataTypeBool2: case MTLDataTypeChar2: case MTLDataTypeUChar2: case MTLDataTypeShort: case MTLDataTypeUShort:
    case MTLDataTypeHalf: return 2;
    case MTLDataTypeBool3: case MTLDataTypeChar3: case MTLDataTypeUChar3: return 3;
    case MTLDataTypeBool4: case MTLDataTypeChar4: case MTLDataTypeUChar4: case MTLDataTypeShort2: case MTLDataTypeUShort2:
    case MTLDataTypeHalf2: case MTLDataTypeInt: case MTLDataTypeUInt: case MTLDataTypeFloat: return 4;
    case MTLDataTypeShort3: case MTLDataTypeUShort3: case MTLDataTypeHalf3: return 6;
    case MTLDataTypeShort4: case MTLDataTypeUShort4: case MTLDataTypeHalf4: case MTLDataTypeInt2: case MTLDataTypeUInt2:
    case MTLDataTypeFloat2: case MTLDataTypeLong: case MTLDataTypeULong: return 8;
    case MTLDataTypeInt3: case MTLDataTypeUInt3: case MTLDataTypeFloat3: return 12;
    case MTLDataTypeInt4: case MTLDataTypeUInt4: case MTLDataTypeFloat4: case MTLDataTypeLong2: case MTLDataTypeULong2: return 16;
    default: return 0;
    }
}

static NSMutableDictionary *
constants(id object)
{
    NSMutableDictionary *d = objc_getAssociatedObject(object, kConstants);
    if (!d) {
        d = [NSMutableDictionary dictionary];
        objc_setAssociatedObject(object, kConstants, d, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return d;
}

NSDictionary *
FinchMTLConstantValues(MTLFunctionConstantValues *values)
{
    return [constants(values) copy];
}

void
FinchMTLSetConstantValues(MTLFunctionConstantValues *values, NSDictionary *all)
{
    [constants(values) setDictionary:all];
}

@implementation MTLFunctionConstantValues (FinchValues)
- (void)setConstantValue:(const void *)value type:(MTLDataType)type atIndex:(NSUInteger)index
{
    constants(self)[@(index)] = @[ @(type), [NSData dataWithBytes:value length:data_type_size(type)] ];
}
- (void)setConstantValues:(const void *)values type:(MTLDataType)type withRange:(NSRange)range
{
    size_t size = data_type_size(type);
    for (NSUInteger i = 0; i < range.length; i++)
        [self setConstantValue:(const uint8_t *)values + i * size type:type atIndex:range.location + i];
}
- (void)setConstantValue:(const void *)value type:(MTLDataType)type withName:(NSString *)name
{
    constants(self)[name] = @[ @(type), [NSData dataWithBytes:value length:data_type_size(type)] ];
}
@end

/* --- rasterization rates --- */

/* A layer's samples along one axis, in memory the layer gives out pointers to. */
@implementation MTLRasterizationRateSampleArray {
@public
    float *_samples;
    NSUInteger _capacity;
}
static MTLRasterizationRateSampleArray *
sample_array(NSUInteger capacity, const float *values)
{
    MTLRasterizationRateSampleArray *a = [[MTLRasterizationRateSampleArray alloc] init];
    a->_samples = calloc(capacity ? capacity : 1, sizeof(float));
    a->_capacity = a->_samples ? capacity : 0;
    if (values && a->_capacity)
        memcpy(a->_samples, values, capacity * sizeof(float));
    return a;
}
- (void)dealloc { free(_samples); }
- (NSNumber *)objectAtIndexedSubscript:(NSUInteger)i { return @(i < _capacity ? _samples[i] : 0.0f); }
- (void)setObject:(NSNumber *)value atIndexedSubscript:(NSUInteger)i
{
    if (i < _capacity)
        _samples[i] = value.floatValue;
}
@end

@implementation MTLRasterizationRateLayerDescriptor {
    MTLSize _sampleCount, _maxSampleCount;
    MTLRasterizationRateSampleArray *_horizontal, *_vertical;
}
- (instancetype)initWithSampleCount:(MTLSize)sampleCount
{
    return [self initWithSampleCount:sampleCount horizontal:NULL vertical:NULL];
}
- (instancetype)initWithSampleCount:(MTLSize)sampleCount horizontal:(const float *)horizontal vertical:(const float *)vertical
{
    if (!(self = [super init]))
        return nil;
    sampleCount.depth = 0;
    _sampleCount = _maxSampleCount = sampleCount;
    _horizontal = sample_array(sampleCount.width, horizontal);
    _vertical = sample_array(sampleCount.height, vertical);
    return self;
}
- (MTLSize)sampleCount { return _sampleCount; }
- (void)setSampleCount:(MTLSize)count
{
    _sampleCount = MTLSizeMake(MIN(count.width, _maxSampleCount.width), MIN(count.height, _maxSampleCount.height), 0);
}
- (MTLSize)maxSampleCount { return _maxSampleCount; }
- (float *)horizontalSampleStorage { return _horizontal->_samples; }
- (float *)verticalSampleStorage { return _vertical->_samples; }
- (MTLRasterizationRateSampleArray *)horizontal { return _horizontal; }
- (MTLRasterizationRateSampleArray *)vertical { return _vertical; }
- (id)copyWithZone:(NSZone *)zone
{
    MTLRasterizationRateLayerDescriptor *copy =
        [[[self class] alloc] initWithSampleCount:_maxSampleCount horizontal:_horizontal->_samples vertical:_vertical->_samples];
    copy.sampleCount = _sampleCount;
    return copy;
}
- (BOOL)isEqual:(id)other
{
    if (self == other)
        return YES;
    if (![other isKindOfClass:[MTLRasterizationRateLayerDescriptor class]])
        return NO;
    MTLRasterizationRateLayerDescriptor *o = other;
    return _sampleCount.width == o->_sampleCount.width && _sampleCount.height == o->_sampleCount.height &&
           !memcmp(_horizontal->_samples, o->_horizontal->_samples, _sampleCount.width * sizeof(float)) &&
           !memcmp(_vertical->_samples, o->_vertical->_samples, _sampleCount.height * sizeof(float));
}
- (NSUInteger)hash { return _sampleCount.width * 31 + _sampleCount.height; }
@end

@implementation MTLRasterizationRateLayerArray
- (MTLRasterizationRateLayerDescriptor *)objectAtIndexedSubscript:(NSUInteger)i { return FinchMTLArrayPeek(self, i); }
- (void)setObject:(MTLRasterizationRateLayerDescriptor *)layer atIndexedSubscript:(NSUInteger)i { FinchMTLArrayStore(self, i, layer); }
- (BOOL)isEqual:(id)other { return FinchMTLEqual(self, other); }
- (NSUInteger)hash { return FinchMTLHash(self); }
@end

@implementation MTLRasterizationRateMapDescriptor (FinchFactories)
+ (MTLRasterizationRateMapDescriptor *)rasterizationRateMapDescriptorWithScreenSize:(MTLSize)screenSize
{
    MTLRasterizationRateMapDescriptor *d = [[self alloc] init];
    d.screenSize = screenSize;
    return d;
}
+ (MTLRasterizationRateMapDescriptor *)rasterizationRateMapDescriptorWithScreenSize:(MTLSize)screenSize
                                                                               layer:(MTLRasterizationRateLayerDescriptor *)layer
{
    MTLRasterizationRateMapDescriptor *d = [self rasterizationRateMapDescriptorWithScreenSize:screenSize];
    [d setLayer:layer atIndex:0];
    return d;
}
+ (MTLRasterizationRateMapDescriptor *)rasterizationRateMapDescriptorWithScreenSize:(MTLSize)screenSize layerCount:(NSUInteger)layerCount
                                                                              layers:(MTLRasterizationRateLayerDescriptor *const *)layers
{
    MTLRasterizationRateMapDescriptor *d = [self rasterizationRateMapDescriptorWithScreenSize:screenSize];
    for (NSUInteger i = 0; i < layerCount; i++)
        [d setLayer:layers[i] atIndex:i];
    return d;
}
/* Up to the first index without a layer. */
- (NSUInteger)layerCount
{
    NSUInteger count = 0;
    while (self.layers[count])
        count++;
    return count;
}
- (MTLRasterizationRateLayerDescriptor *)layerAtIndex:(NSUInteger)layerIndex
{
    return self.layers[layerIndex];
}
- (void)setLayer:(MTLRasterizationRateLayerDescriptor *)layer atIndex:(NSUInteger)layerIndex { self.layers[layerIndex] = layer; }
@end

/* --- tensors, attachment maps and Metal 4's inputs --- */

@implementation MTLTensorExtents (FinchValues)
- (instancetype)initWithRank:(NSUInteger)rank values:(const NSInteger *)values
{
    if (rank > MTL_TENSOR_MAX_RANK || (rank && !values) || !(self = [super init]))
        return nil;
    [self setValue:@(rank) forKey:@"rank"];
    for (NSUInteger i = 0; i < rank; i++)
        FinchMTLArrayStore(self, i, @(values[i]));
    return self;
}
- (NSInteger)extentAtDimensionIndex:(NSUInteger)index
{
    NSNumber *extent = FinchMTLArrayPeek(self, index);
    return extent ? extent.integerValue : -1;
}
/* (Values that don't change: properties that copy them keep them.) */
- (id)copyWithZone:(NSZone *)zone { return self; }
@end

/* An index maps to itself unless told otherwise. */
@implementation MTLLogicalToPhysicalColorAttachmentMap (FinchValues)
- (void)setPhysicalIndex:(NSUInteger)physical forLogicalIndex:(NSUInteger)logical
{
    FinchMTLArrayStore(self, logical, physical == logical ? nil : @(physical));
}
- (NSUInteger)getPhysicalIndexForLogicalIndex:(NSUInteger)logical
{
    NSNumber *physical = FinchMTLArrayPeek(self, logical);
    return physical ? physical.unsignedIntegerValue : logical;
}
@end

@implementation MTL4MachineLearningPipelineDescriptor (FinchInputs)
- (void)setInputDimensions:(MTLTensorExtents *)dimensions atBufferIndex:(NSInteger)index
{
    FinchMTLArrayStore(self, (NSUInteger)index, (id)dimensions == NSNull.null ? nil : dimensions);
}
- (void)setInputDimensions:(NSArray<MTLTensorExtents *> *)dimensions withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++)
        [self setInputDimensions:dimensions[i] atBufferIndex:(NSInteger)(range.location + i)];
}
- (MTLTensorExtents *)inputDimensionsAtBufferIndex:(NSInteger)index { return FinchMTLArrayPeek(self, (NSUInteger)index); }
@end

/* (No queue calls them: there's no device.) */
@implementation MTL4CommitOptions (FinchFeedback)
- (void)addFeedbackHandler:(MTL4CommitFeedbackHandler)handler
{
    FinchMTLArrayStore(self, FinchMTLArrayCount(self), [handler copy]);
}
@end

#define FACTORY(cls, name) \
    @implementation cls (FinchFactory) \
    +(cls *)name { return [[self alloc] init]; } \
    @end
FACTORY(MTLFunctionDescriptor, functionDescriptor)
FACTORY(MTLIntersectionFunctionTableDescriptor, intersectionFunctionTableDescriptor)
FACTORY(MTLLinkedFunctions, linkedFunctions)
FACTORY(MTLVisibleFunctionTableDescriptor, visibleFunctionTableDescriptor)

/* --- function stitching graphs (values) --- */

@implementation MTLFunctionStitchingInputNode (FinchInit)
- (instancetype)initWithArgumentIndex:(NSUInteger)argument
{
    if ((self = [self init]))
        self.argumentIndex = argument;
    return self;
}
@end

@implementation MTLFunctionStitchingFunctionNode (FinchInit)
- (instancetype)initWithName:(NSString *)name arguments:(NSArray *)arguments controlDependencies:(NSArray *)controlDependencies
{
    if ((self = [self init])) {
        self.name = name;
        self.arguments = arguments;
        self.controlDependencies = controlDependencies;
    }
    return self;
}
@end

@implementation MTLFunctionStitchingGraph (FinchInit)
- (instancetype)initWithFunctionName:(NSString *)functionName nodes:(NSArray *)nodes outputNode:(MTLFunctionStitchingFunctionNode *)outputNode
                          attributes:(NSArray *)attributes
{
    if ((self = [self init])) {
        self.functionName = functionName;
        self.nodes = nodes;
        self.outputNode = outputNode;
        self.attributes = attributes;
    }
    return self;
}
@end

@implementation MTLSharedEventListener (FinchInit)
- (instancetype)init { return [self initWithDispatchQueue:dispatch_queue_create("com.apple.Metal.SharedEventListener", DISPATCH_QUEUE_SERIAL)]; }
- (instancetype)initWithDispatchQueue:(dispatch_queue_t)dispatchQueue
{
    if ((self = [super init]))
        [self setValue:dispatchQueue forKey:@"dispatchQueue"];
    return self;
}
+ (MTLSharedEventListener *)sharedListener
{
    static MTLSharedEventListener *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [[MTLSharedEventListener alloc] init]; });
    return shared;
}
@end

/* --- capture: only with Xcode's layer, which isn't there; scopes are --- */

@interface MTLCaptureScope : NSObject <MTLCaptureScope>
@end
@implementation MTLCaptureScope
@synthesize label = _label, device = _device, commandQueue = _commandQueue, mtl4CommandQueue = _mtl4CommandQueue;
- (instancetype)initWithDevice:(id<MTLDevice>)device queue:(id<MTLCommandQueue>)queue mtl4Queue:(id<MTL4CommandQueue>)mtl4Queue
{
    if ((self = [super init]))
        _device = device, _commandQueue = queue, _mtl4CommandQueue = mtl4Queue;
    return self;
}
- (void)beginScope {}
- (void)endScope {}
@end

@implementation MTLCaptureManager (FinchCapture)

+ (MTLCaptureManager *)sharedCaptureManager
{
    static MTLCaptureManager *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      shared = [[MTLCaptureManager alloc] init];
    });
    return shared;
}

- (id<MTLCaptureScope>)newCaptureScopeWithDevice:(id<MTLDevice>)device { return [[MTLCaptureScope alloc] initWithDevice:device queue:nil mtl4Queue:nil]; }
- (id<MTLCaptureScope>)newCaptureScopeWithCommandQueue:(id<MTLCommandQueue>)commandQueue
{
    return [[MTLCaptureScope alloc] initWithDevice:commandQueue.device queue:commandQueue mtl4Queue:nil];
}
- (id<MTLCaptureScope>)newCaptureScopeWithMTL4CommandQueue:(id<MTL4CommandQueue>)commandQueue
{
    return [[MTLCaptureScope alloc] initWithDevice:commandQueue.device queue:nil mtl4Queue:commandQueue];
}
- (BOOL)supportsDestination:(MTLCaptureDestination)destination { return NO; }

- (BOOL)startCaptureWithDescriptor:(MTLCaptureDescriptor *)descriptor error:(NSError **)error
{
    if (error)
        *error = [NSError errorWithDomain:MTLCaptureErrorDomain code:MTLCaptureErrorNotSupported
                                 userInfo:@{NSLocalizedDescriptionKey : @"Capture layer is not inserted."}];
    return NO;
}

- (void)startCaptureWithDevice:(id<MTLDevice>)device {}
- (void)startCaptureWithCommandQueue:(id<MTLCommandQueue>)commandQueue {}
- (void)startCaptureWithScope:(id<MTLCaptureScope>)captureScope {}
- (void)stopCapture {}

@end
