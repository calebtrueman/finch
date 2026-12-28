// SPDX-License-Identifier: MIT OR Apache-2.0
// MPSNDArray: descriptors, layouts in memory, views (orders, slices, other shapes and types, strides), copies to and from buffers and
// images with conversions, bytes read and written, temporary arrays. On macOS's device and Finch's; the first line differs.
#import <MetalPerformanceShaders/MetalPerformanceShaders.h>

static id<MTLDevice> dev;
static id<MTLCommandQueue> queue;
static id<MTLBuffer> out;

static void
run(void (^f)(id<MTLCommandBuffer>))
{
    id<MTLCommandBuffer> c = [queue commandBuffer];
    f(c), [c commit], [c waitUntilCompleted];
    if (c.error) printf("ERROR %s\n", c.error.localizedDescription.UTF8String);
}
#define OF(type, ...) ({ NSUInteger all_[] = {__VA_ARGS__}; [MPSNDArrayDescriptor descriptorWithDataType:type dimensionCount:sizeof all_ / sizeof *all_ dimensionSizes:all_]; })
#define FLOATS(...) OF(MPSDataTypeFloat32, __VA_ARGS__)

static void
descriptor(const char *what, MPSNDArrayDescriptor *d)
{
    printf("%s: type %x, %lu dimensions", what, (unsigned)d.dataType, d.numberOfDimensions);
    for (NSUInteger i = 0; i < 5; i++) {
        MPSDimensionSlice s = [d sliceRangeForDimension:i];
        printf(" %lu(%lu+%lu)", [d lengthOfDimension:i], s.start, s.length);
    }
    vector_uchar16 o = [d dimensionOrder];
    printf(", order");
    for (int i = 0; i < 16; i++) printf(" %d", o[i]);
    printf(", shape %s, packed %d\n", [[d getShape] componentsJoinedByString:@"x"].UTF8String, d.preferPackedRows);
}
/* (After a reshape macOS's numberOfDimensions and getShape are still the old ones, though views have the new.) */
static void
reshaped(const char *what, MPSNDArrayDescriptor *d)
{
    printf("%s: %lu %lu %lu, packed %d\n", what, [d lengthOfDimension:0], [d lengthOfDimension:1], [d lengthOfDimension:2], d.preferPackedRows);
}
static NSUInteger
numbers(MPSNDArray *a)
{
    NSUInteger n = 1;
    for (NSNumber *each in [[a descriptor] getShape]) n *= each.unsignedIntegerValue;
    return n;
}
static void
print(const void *p, MPSDataType type, NSUInteger n)
{
    for (NSUInteger i = 0; i < n; i++) switch ((unsigned)type) {
        case MPSDataTypeFloat32: printf(" %g", ((const float *)p)[i]); break;
        case MPSDataTypeFloat16: printf(" %g", ((const __fp16 *)p)[i]); break;
        case MPSDataTypeInt32: printf(" %d", ((const int *)p)[i]); break;
        case MPSDataTypeUInt32: printf(" %u", ((const unsigned *)p)[i]); break;
        case MPSDataTypeInt16: printf(" %d", ((const short *)p)[i]); break;
        case MPSDataTypeUInt16: case MPSDataTypeBFloat16: printf(" %u", ((const unsigned short *)p)[i]); break;
        case MPSDataTypeUInt8: printf(" %u", ((const unsigned char *)p)[i]); break;
        default: printf(" %d", ((const signed char *)p)[i]);
        }
    puts("");
}
static void
array(const char *what, MPSNDArray *a)
{
    if (!a) {
        printf("%s: nil\n", what);
        return;
    }
    printf("%s: type %x of %zu, %lu dimensions", what, (unsigned)a.dataType, a.dataTypeSize, a.numberOfDimensions);
    for (NSUInteger i = 0; i < 4; i++) printf(" %lu", [a lengthOfDimension:i]);
    if (!a.parent) printf(", resource %lu", a.resourceSize);
    printf(", parent %d, user's %d, shape %s:", a.parent != nil, a.userBuffer != nil, [[[a descriptor] getShape] componentsJoinedByString:@"x"].UTF8String);
    char bytes[2048] = {0};
    [a readBytes:bytes strideBytes:nil];
    print(bytes, a.dataType, numbers(a));
}
static MPSNDArray *
counting(MPSNDArrayDescriptor *d)
{
    MPSNDArray *a = [[MPSNDArray alloc] initWithDevice:dev descriptor:d];
    float v[512];
    for (int i = 0; i < 512; i++) v[i] = i;
    [a writeBytes:v strideBytes:nil];
    return a;
}
static void
clear(void)
{
    memset(out.contents, 0x55, out.length);
}

static void
descriptors(void)
{
    puts("--- descriptors");
    MPSNDArrayDescriptor *d = FLOATS(3, 4, 2);
    descriptor("sizes", d);
    descriptor("shape", [MPSNDArrayDescriptor descriptorWithDataType:MPSDataTypeFloat16 shape:@[@2, @4, @3]]);
    descriptor("list", [MPSNDArrayDescriptor descriptorWithDataType:MPSDataTypeInt8 dimensionSizes:3ul, 6ul, 5ul, 32ul, 0ul]);
    NSUInteger none = 0;
    descriptor("scalar", [MPSNDArrayDescriptor descriptorWithDataType:MPSDataTypeFloat32 dimensionCount:0 dimensionSizes:&none]);
    [d transposeDimension:0 withDimension:1], descriptor("transposed", d);
    [d sliceDimension:0 withSubrange:(MPSDimensionSlice){1, 2}], descriptor("sliced", d);
    [d transposeDimension:0 withDimension:2], descriptor("transposed again", d);
    d = FLOATS(3, 4, 2);
    [d permuteWithDimensionOrder:(NSUInteger[]){2, 0, 1}], descriptor("permuted", d);
    [d permuteWithDimensionOrder:(NSUInteger[]){1, 0, 2}], descriptor("permuted again", d);
    d = FLOATS(3, 4, 2), d.preferPackedRows = YES;
    [d reshapeWithDimensionCount:2 dimensionSizes:(NSUInteger[]){12, 2}], reshaped("reshaped", d);
    [d reshapeWithShape:@[@4, @6]], reshaped("reshaped again", d);
    [d reshapeWithShape:@[@2, @3, @2, @2]], reshaped("more dimensions", d);
}

static void
arrays(void)
{
    puts("--- arrays");
    MPSNDArray *a = counting(FLOATS(3, 4, 2));
    array("array", a), descriptor("its", [a descriptor]);
    printf("device %d, label %s", a.device == dev, a.label.UTF8String ?: "none");
    a.label = @"x", printf(", then %s\n", a.label.UTF8String);
    array("new", [[MPSNDArray alloc] initWithDevice:dev descriptor:FLOATS(3)]);
    array("scalar", [[MPSNDArray alloc] initWithDevice:dev scalar:-3.7]);
    MPSDataType types[] = {MPSDataTypeFloat32, MPSDataTypeFloat16, MPSDataTypeInt8};
    for (int t = 0; t < 3; t++)
        for (NSUInteger w = 1; w <= 40; w += 13) {
            MPSNDArrayDescriptor *d = OF(types[t], w, 3);
            printf("%lu wide: %lu", w, [[MPSNDArray alloc] initWithDevice:dev descriptor:d].resourceSize);
            d.preferPackedRows = YES, printf(", packed %lu\n", [[MPSNDArray alloc] initWithDevice:dev descriptor:d].resourceSize);
        }
    id<MTLBuffer> b = [dev newBufferWithLength:4096 options:0];
    for (int i = 0; i < 1024; i++) ((float *)b.contents)[i] = i;
    MPSNDArrayDescriptor *d = FLOATS(4, 3);
    d.preferPackedRows = YES;
    MPSNDArray *on = [[MPSNDArray alloc] initWithBuffer:b offset:16 descriptor:d];
    array("on a buffer", on), printf("the same %d\n", on.userBuffer == b), descriptor("its", [on descriptor]);
    array("strides", [on arrayViewWithShape:nil strides:@[@2, @1]]);
    array("shape and strides", [on arrayViewWithShape:@[@3, @4] strides:@[@4, @1]]);
}

static void
views(void)
{
    puts("--- views");
    MPSNDArray *a = counting(FLOATS(3, 4, 2)), *v;
    MPSNDArrayDescriptor *d = [a descriptor];
    [d sliceDimension:0 withSubrange:(MPSDimensionSlice){1, 2}], [d sliceDimension:1 withSubrange:(MPSDimensionSlice){2, 2}];
    array("slice", v = [a arrayViewWithDescriptor:d]), descriptor("its", [v descriptor]);
    d = [a descriptor], [d permuteWithDimensionOrder:(NSUInteger[]){2, 0, 1}];
    array("permuted", v = [a arrayViewWithDescriptor:d]), descriptor("its", [v descriptor]);
    d = [a descriptor], [d sliceDimension:0 withSubrange:(MPSDimensionSlice){1, 2}], [d transposeDimension:0 withDimension:2];
    array("both", v = [a arrayViewWithDescriptor:d]);
    d = [v descriptor], [d sliceDimension:0 withSubrange:(MPSDimensionSlice){1, 1}];
    MPSNDArray *of = [v arrayViewWithDescriptor:d];
    array("view of the view", of), printf("its parent is the view %d\n", of.parent == v);
    for (int k = 0; k < 4; k++) {
        d = [a descriptor], [d transposeDimension:0 withDimension:1];
        __block MPSNDArray *x;
        run(^(id<MTLCommandBuffer> c) { x = [a arrayViewWithCommandBuffer:c descriptor:d aliasing:(MPSAliasingStrategy)k]; });
        printf("strategy %d, ", k), array("transposed", x);
        if (x) descriptor("its", [x descriptor]);
    }
    static const NSUInteger shapes[6][4] = {{12, 2}, {4, 6}, {24}, {2, 2, 3, 2}, {3, 4, 2}, {8, 3}};
    static const int count[] = {2, 2, 1, 4, 3, 2};
    for (int p = 0; p < 3; p++) {
        MPSNDArray *b = counting(p == 1 ? FLOATS(3, 4, 2) : FLOATS(4, 3, 2));
        if (p == 2) d = [b descriptor], [d transposeDimension:0 withDimension:1], b = [b arrayViewWithDescriptor:d];
        for (int i = 0; i < 6; i++) {
            MPSNDArrayDescriptor *r = [b descriptor];
            [r reshapeWithDimensionCount:count[i] dimensionSizes:(NSUInteger *)shapes[i]];
            printf("%d ", p), array("reshaped", [b arrayViewWithDescriptor:r]);
            __block MPSNDArray *x;
            run(^(id<MTLCommandBuffer> c) { x = [b arrayViewWithCommandBuffer:c descriptor:r aliasing:MPSAliasingStrategyDefault]; });
            array("  or copied", x);
        }
    }
    float more[30];
    for (int i = 0; i < 30; i++) more[i] = 200 + i;
    MPSNDArray *b = counting(FLOATS(5, 3, 2));
    d = [b descriptor], [d transposeDimension:0 withDimension:1];
    [[b arrayViewWithDescriptor:d] writeBytes:more strideBytes:nil], array("written through a view", b);
}

static void
copies(void)
{
    puts("--- copies");
    MPSNDArray *a = counting(FLOATS(5, 3, 2));
    static const MPSDataType types[] = {MPSDataTypeFloat32, MPSDataTypeFloat16, MPSDataTypeInt32, MPSDataTypeInt16, MPSDataTypeInt8, MPSDataTypeUInt32, MPSDataTypeUInt16, MPSDataTypeUInt8, MPSDataTypeBFloat16};
    /* (Without strides numbers stay as far apart as the array's are.) */
    for (int t = 0; t < 9; t++) {
        clear();
        run(^(id<MTLCommandBuffer> c) { [a exportDataWithCommandBuffer:c toBuffer:out destinationDataType:types[t] offset:16 rowStrides:nil]; });
        printf("to %x:", (unsigned)types[t]), print(out.contents, MPSDataTypeInt32, 36);
    }
    static NSInteger strides[] = {8, 48, 160};
    clear();
    run(^(id<MTLCommandBuffer> c) { [a exportDataWithCommandBuffer:c toBuffer:out destinationDataType:MPSDataTypeInt32 offset:0 rowStrides:strides]; });
    printf("with strides:"), print(out.contents, MPSDataTypeInt32, 80);
    MPSNDArrayDescriptor *d = [a descriptor];
    [d sliceDimension:0 withSubrange:(MPSDimensionSlice){1, 3}], [d transposeDimension:0 withDimension:2];
    MPSNDArray *v = [a arrayViewWithDescriptor:d];
    clear();
    run(^(id<MTLCommandBuffer> c) { [v exportDataWithCommandBuffer:c toBuffer:out destinationDataType:MPSDataTypeInt32 offset:0 rowStrides:nil]; });
    printf("of a view:"), print(out.contents, MPSDataTypeInt32, 20);
    for (int t = 0; t < 2; t++) {
        for (int i = 0; i < 64; i++) ((int *)out.contents)[i] = 1000 + i;
        MPSNDArray *to = counting(FLOATS(5, 3, 2)), *into = t ? [to arrayViewWithDescriptor:d] : to;
        run(^(id<MTLCommandBuffer> c) { [into importDataWithCommandBuffer:c fromBuffer:out sourceDataType:MPSDataTypeInt32 offset:32 rowStrides:nil]; });
        array(t ? "imported into a view" : "imported", to);
    }
    /* Conversions, of what every type can hold and of what none can. */
    float odd[] = {-1.5, -.5, .5, 1.5, 2.5, 126.99, 1e-9};
    MPSNDArray *o = [[MPSNDArray alloc] initWithDevice:dev descriptor:FLOATS(7)];
    [o writeBytes:odd strideBytes:nil];
    for (int t = 0; t < 9; t++) {
        clear();
        run(^(id<MTLCommandBuffer> c) { [o exportDataWithCommandBuffer:c toBuffer:out destinationDataType:types[t] offset:0 rowStrides:nil]; });
        printf("fractions to %x:", (unsigned)types[t]);
        for (int i = 0; i < 7; i++) printf(" %08x", ((unsigned *)out.contents)[i]);
        puts("");
        signed char small[] = {1, 2, 3, 0x3c, 0x40, 0x11, 5, 0x3e};
        for (int i = 0; i < 64; i++) ((char *)out.contents)[i] = small[i % 8];
        MPSNDArray *in = [[MPSNDArray alloc] initWithDevice:dev descriptor:FLOATS(4)];
        run(^(id<MTLCommandBuffer> c) { [in importDataWithCommandBuffer:c fromBuffer:out sourceDataType:types[t] offset:0 rowStrides:nil]; });
        array("  from", in);
    }
    float v2[128];
    for (int i = 0; i < 128; i++) v2[i] = -1;
    [a readBytes:v2 strideBytes:strides], printf("read with strides:"), print(v2, MPSDataTypeFloat32, 80);
}

static void
images(void)
{
    puts("--- images");
    for (NSUInteger channels = 3; channels <= 6; channels += 3) {
        MPSImage *i = [[MPSImage alloc] initWithDevice:dev imageDescriptor:[MPSImageDescriptor imageDescriptorWithChannelFormat:MPSImageFeatureChannelFormatFloat32 width:4 height:3 featureChannels:channels]];
        MPSNDArray *a = counting(FLOATS(channels, 4, 3, 1)), *back = [[MPSNDArray alloc] initWithDevice:dev descriptor:[a descriptor]];
        run(^(id<MTLCommandBuffer> c) { [a exportDataWithCommandBuffer:c toImages:@[i] offset:(MPSImageCoordinate){0, 0, 0}]; });
        float v[72] = {0};
        [i readBytes:v dataLayout:MPSDataLayoutHeightxWidthxFeatureChannels imageIndex:0];
        printf("%lu channels:", channels), print(v, MPSDataTypeFloat32, 12 * channels);
        run(^(id<MTLCommandBuffer> c) { [back importDataWithCommandBuffer:c fromImages:@[i] offset:(MPSImageCoordinate){0, 0, 0}]; });
        array("  back", back);
    }
}

static void
temporaries(void)
{
    puts("--- temporary arrays");
    for (int i = 0; i < 30; i++) ((float *)out.contents)[i] = i * 2;
    run(^(id<MTLCommandBuffer> c) {
      MPSTemporaryNDArray *t = [MPSTemporaryNDArray temporaryNDArrayWithCommandBuffer:c descriptor:FLOATS(5, 3, 2)];
      printf("%lu", t.readCount), t.readCount = 2;
      [t importDataWithCommandBuffer:c fromBuffer:out sourceDataType:MPSDataTypeFloat32 offset:0 rowStrides:nil], printf(" %lu", t.readCount);
      [t exportDataWithCommandBuffer:c toBuffer:out destinationDataType:MPSDataTypeFloat32 offset:1024 rowStrides:nil], printf(" %lu", t.readCount);
      MPSNDArrayDescriptor *d = [t descriptor];
      [d transposeDimension:0 withDimension:1];
      t.readCount = 3;
      MPSNDArray *v = [t arrayViewWithCommandBuffer:c descriptor:d aliasing:MPSAliasingStrategyDefault];
      printf(", with a view %d %lu\n", v != nil, t.readCount);
      t.readCount = 0;
    });
    print((float *)out.contents + 256, MPSDataTypeFloat32, 30);
    MPSImage *i = [[MPSImage alloc] initWithDevice:dev imageDescriptor:[MPSImageDescriptor imageDescriptorWithChannelFormat:MPSImageFeatureChannelFormatFloat32 width:4 height:3 featureChannels:4]];
    run(^(id<MTLCommandBuffer> c) {
      MPSTemporaryNDArray *t = [MPSTemporaryNDArray temporaryNDArrayWithCommandBuffer:c descriptor:FLOATS(4, 4, 3, 1)];
      t.readCount = 2;
      [t importDataWithCommandBuffer:c fromBuffer:out sourceDataType:MPSDataTypeFloat32 offset:0 rowStrides:nil];
      [t exportDataWithCommandBuffer:c toImages:@[i] offset:(MPSImageCoordinate){0, 0, 0}], printf("to an image: %lu\n", t.readCount), t.readCount = 0;
    });
    run(^(id<MTLCommandBuffer> c) {
      MPSNDArray *a = [[MPSNDArray defaultAllocator] arrayForCommandBuffer:c arrayDescriptor:FLOATS(2, 2) kernel:(MPSKernel *_Nonnull)nil];
      MPSTemporaryNDArray *t = (id)[[MPSTemporaryNDArray defaultAllocator] arrayForCommandBuffer:c arrayDescriptor:FLOATS(2, 2) kernel:(MPSKernel *_Nonnull)nil];
      printf("allocators: %s, %s\n", object_getClassName(a), object_getClassName(t)), t.readCount = 0;
    });
}

int
main(void)
{
    @autoreleasepool {
        setenv("FINCH_METAL_SOFTWARE", "1", 1);
        dev = MTLCreateSystemDefaultDevice(), queue = [dev newCommandQueue];
        printf("device %s\n", dev.name.UTF8String);
        out = [dev newBufferWithLength:4096 options:0];
        descriptors(), arrays(), views(), copies(), images(), temporaries();
    }
    return 0;
}
