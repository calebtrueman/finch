// SPDX-License-Identifier: MIT OR Apache-2.0
// CoreML's data side: arrays, feature values and providers, sequences, configurations, keys,
// descriptions and constraints, images, states, structures and errors. The same program runs
// against Apple's framework and Finch's (tools/host-tests.sh).
//   finch-coreml-test <folder of tests/coreml/kinds.py's models>
#import <CoreML/CoreML.h>
#import <CoreVideo/CoreVideo.h>
#import <ImageIO/ImageIO.h>
#import <dlfcn.h>

static NSString *folder;

static NSString *one(NSString *s) {
    s = [s stringByReplacingOccurrencesOfString:@"\\s+" withString:@" " options:NSRegularExpressionSearch range:NSMakeRange(0, s.length)];
    return [s stringByReplacingOccurrencesOfString:@"0x[0-9a-f]+" withString:@"PTR" options:NSRegularExpressionSearch range:NSMakeRange(0, s.length)];
}
static void test(const char *name, id (^block)(void)) {
    @autoreleasepool {
        @try { printf("%s: %s\n", name, one([block() description]).UTF8String); }
        @catch (NSException *e) { printf("%s: raised %s: %s\n", name, e.name.UTF8String, one(e.reason).UTF8String); }
    }
}
#define T(name, ...) test(name, ^id { return (__VA_ARGS__); })
#define F(...) [NSString stringWithFormat:__VA_ARGS__]
#define LET(...) (^id { __VA_ARGS__ }())        // an expression of several statements

static NSString *err(NSError *e) { return e ? F(@"%@ %ld %@", e.domain, (long)e.code, e.localizedDescription) : @"no error"; }
static MLMultiArray *array(NSArray *shape, MLMultiArrayDataType type) {
    NSError *e = nil;
    MLMultiArray *a = [[MLMultiArray alloc] initWithShape:shape dataType:type error:&e];
    if (!a) printf("no array: %s\n", err(e).UTF8String);
    return a;
}
static MLMultiArray *counted(NSArray *shape, MLMultiArrayDataType type, double first, double step) {
    MLMultiArray *a = array(shape, type);
    for (NSInteger i = 0; i < a.count; i++) a[i] = @(first + (double)i * step);
    return a;
}
static id again(id o) {     // through an archive
    NSError *e = nil;
    NSData *d = [NSKeyedArchiver archivedDataWithRootObject:o requiringSecureCoding:YES error:&e];
    id r = d ? [NSKeyedUnarchiver unarchivedObjectOfClass:[o class] fromData:d error:&e] : nil;
    return r ?: err(e);
}
static NSArray *sorted(NSArray *a) { return [a sortedArrayUsingSelector:@selector(compare:)]; }
static id pixels(size_t w, size_t h, OSType format) {
    CVPixelBufferRef b = NULL;
    CVPixelBufferCreate(NULL, w, h, format, (__bridge CFDictionaryRef)@{(id)kCVPixelBufferIOSurfacePropertiesKey: @{}}, &b);
    return CFBridgingRelease(b);
}

static void arrays(void) {
    const MLMultiArrayDataType types[] = {MLMultiArrayDataTypeDouble, MLMultiArrayDataTypeFloat32, MLMultiArrayDataTypeFloat16, MLMultiArrayDataTypeInt32, MLMultiArrayDataTypeInt8};
    for (int i = 0; i < 5; i++) {
        MLMultiArray *a = counted(@[@2, @3, @5], types[i], -9.3, .75);
        T("array", a);
        T("array's", F(@"%@ %@ %ld %d %s", a.shape, a.strides, (long)a.count, (int)a.dataType, a[4].objCType));
        T("by key", a[(@[@1, @2, @3])]);
        T("beyond", a[30]);
        T("beyond, by key", a[(@[@1, @3, @3])]);
        T("too few keys", a[(@[@1, @2])]);
        for (NSNumber *n in @[@1e30, @(NAN), @300]) T("set", LET(a[0] = n; return a[0];));
    }
    for (NSArray *shape in @[@[], @[@0], @[@-1], @[@2, @0], @[@1], @[@1, @1, @1, @1, @1, @1, @1], @[@(1LL << 40), @(1LL << 40)], @[@(1LL << 62)], @[@1.5]])
        T("shape", LET(NSError *e = nil; MLMultiArray *a = [[MLMultiArray alloc] initWithShape:shape dataType:MLMultiArrayDataTypeFloat32 error:&e];
                       return a ? F(@"%@ %@ %ld", a.shape, a.strides, (long)a.count) : err(e);));
    for (NSArray *strides in @[@[@8, @2], @[@1, @2], @[@1], @[@-3, @1]])
        T("strides", LET(MLMultiArray *a = [[MLMultiArray alloc] initWithShape:@[@2, @3] dataType:MLMultiArrayDataTypeFloat32 strides:strides];
                         for (int k = 0; k < 6; k++) a[k] = @(k); return F(@"%@ %@ %@", a, a.strides, a[5]);));
    static float numbers[64];
    for (int i = 0; i < 64; i++) numbers[i] = i;
    T("over a pointer", LET(NSError *e = nil;
        MLMultiArray *a = [[MLMultiArray alloc] initWithDataPointer:numbers shape:@[@2, @3] dataType:MLMultiArrayDataTypeFloat32 strides:@[@10, @2]
                                                        deallocator:^(void *b) { printf("freed %d\n", b == numbers); } error:&e];
        __block NSInteger size = 0, more = 0;
        __block NSArray *steps;
        [a getBytesWithHandler:^(const void *b, NSInteger n) { (void)b; size = n; }];
        [a getMutableBytesWithHandler:^(void *b, NSInteger n, NSArray *s) { (void)b; more = n; steps = s; }];
        return F(@"%@ %ld %ld %@ %d", a, (long)size, (long)more, steps, a.dataPointer == numbers);));
    T("strides of another rank", LET(NSError *e = nil; id a = [[MLMultiArray alloc] initWithDataPointer:numbers shape:@[@2, @3] dataType:MLMultiArrayDataTypeFloat32
        strides:@[@10] deallocator:nil error:&e]; return a ?: err(e);));
    MLMultiArray *a = counted(@[@2, @2], MLMultiArrayDataTypeInt32, 0, 1), *b = counted(@[@2, @3], MLMultiArrayDataTypeFloat32, .5, 1);
    T("joined", [MLMultiArray multiArrayByConcatenatingMultiArrays:@[a, b] alongAxis:1 dataType:MLMultiArrayDataTypeFloat32]);
    T("joined by the last axis", [MLMultiArray multiArrayByConcatenatingMultiArrays:@[a, b] alongAxis:-1 dataType:MLMultiArrayDataTypeInt32]);
    T("not joined", [MLMultiArray multiArrayByConcatenatingMultiArrays:@[a, b] alongAxis:0 dataType:MLMultiArrayDataTypeInt32]);
    T("no such axis", [MLMultiArray multiArrayByConcatenatingMultiArrays:@[a, b] alongAxis:5 dataType:MLMultiArrayDataTypeInt32]);
    T("nothing joined", [MLMultiArray multiArrayByConcatenatingMultiArrays:@[] alongAxis:0 dataType:MLMultiArrayDataTypeInt32]);
    T("transferred", LET(MLMultiArray *d = array(@[@2, @3], MLMultiArrayDataTypeInt32); [b transferToMultiArray:d]; return d;));
    T("not transferred", LET(MLMultiArray *d = array(@[@3, @2], MLMultiArrayDataTypeInt32); [b transferToMultiArray:d]; return d;));
    T("equal", F(@"%d %d", [a isEqual:counted(@[@2, @2], MLMultiArrayDataTypeInt32, 0, 1)], [a isEqual:counted(@[@2, @2], MLMultiArrayDataTypeFloat32, 0, 1)]));
    T("archived", again(b));
    for (NSNumber *format in @[@(kCVPixelFormatType_OneComponent16Half), @(kCVPixelFormatType_OneComponent8), @(kCVPixelFormatType_32BGRA)])
        T("over pixels", LET(id p = pixels(6, 4, format.unsignedIntValue);
            MLMultiArray *m = [[MLMultiArray alloc] initWithPixelBuffer:(__bridge CVPixelBufferRef)p shape:@[@2, @2, @6]];
            for (int i = 0; i < 24; i++) m[i] = @(i); return F(@"%@ %@ %d", m, m.strides, m.pixelBuffer == (__bridge CVPixelBufferRef)p);));
    T("pixels of another size", [[MLMultiArray alloc] initWithPixelBuffer:(__bridge CVPixelBufferRef)pixels(6, 4, kCVPixelFormatType_OneComponent16Half) shape:@[@5, @6]]);
    T("large", counted(@[@20, @30], MLMultiArrayDataTypeFloat32, 0, 1 / 7.0));
    T("long", counted(@[@2000], MLMultiArrayDataTypeDouble, 0, 1 / 7.0));
}

static void features(void) {
    MLMultiArray *a = counted(@[@2], MLMultiArrayDataTypeInt32, 1, 1);
    MLFeatureValue *i = [MLFeatureValue featureValueWithInt64:5], *d = [MLFeatureValue featureValueWithDouble:5.5];
    T("int", i);
    T("double", d);
    T("string", [MLFeatureValue featureValueWithString:@"h\u00e9"]);
    T("array", [MLFeatureValue featureValueWithMultiArray:a]);
    for (int t = 0; t < 9; t++)
        T("undefined", LET(MLFeatureValue *v = [MLFeatureValue undefinedFeatureValueWithType:t];
            return F(@"%d %@ %d %lld %g %@ %@ %@ %@", (int)v.type, v, v.undefined, v.int64Value, v.doubleValue, v.stringValue, v.multiArrayValue, v.dictionaryValue, v.sequenceValue);));
    T("other kinds", F(@"%g %@ %@ %@ %@ %lld", i.doubleValue, i.stringValue, i.dictionaryValue, i.multiArrayValue, i.sequenceValue, d.int64Value));
    for (NSDictionary *x in @[@{@"b": @1}, @{@3: @1}, @{@3: @1, @"a": @2.5}, @{@3.5: @1}, @{}, @{@"a": @"x"}, @{[NSDate dateWithTimeIntervalSince1970:0]: @1}])
        T("dictionary", LET(NSError *e = nil; id v = [MLFeatureValue featureValueWithDictionary:x error:&e]; return v ?: err(e);));
    T("equal", F(@"%d %d %d", [i isEqual:[MLFeatureValue featureValueWithInt64:5]], [i isEqualToFeatureValue:d],
                 [[MLFeatureValue undefinedFeatureValueWithType:1] isEqual:[MLFeatureValue featureValueWithInt64:0]]));
    for (id v in @[i, d, [MLFeatureValue featureValueWithString:@"q"], [MLFeatureValue featureValueWithMultiArray:a], [MLFeatureValue undefinedFeatureValueWithType:3]])
        T("archived", again(v));
    MLSequence *s = [MLSequence sequenceWithStringArray:@[@"a", @"b"]], *n = [MLSequence sequenceWithInt64Array:@[@1, @2]];
    T("sequences", F(@"%d %@ %@ %d %@ %@", (int)s.type, s.stringValues, s.int64Values, (int)n.type, n.stringValues, n.int64Values));
    T("empty", [MLSequence emptySequenceWithType:MLFeatureTypeInt64].int64Values);
    T("of a wrong type", [MLSequence emptySequenceWithType:MLFeatureTypeDouble]);
    T("equal", @([s isEqual:[MLSequence sequenceWithStringArray:@[@"a", @"b"]]]));
    T("archived", [again(s) stringValues]);
    T("provider", LET(NSError *e = nil;
        MLDictionaryFeatureProvider *p = [[MLDictionaryFeatureProvider alloc] initWithDictionary:@{@"a": @1, @"b": @2.5, @"c": @"s", @"d": a, @"e": @{@"x": @1}, @"f": i, @"h": @YES} error:&e];
        NSMutableArray *o = [NSMutableArray new];
        for (NSString *k in sorted(p.featureNames.allObjects)) [o addObject:F(@"%@ %d %@", k, (int)[p featureValueForName:k].type, p[k])];
        return F(@"%@ %@", o, p[@"zz"]);));
    for (id bad in @[@[@1], @[@"a", @"b"], @[], @{@"a": @"b"}])
        T("provider of", LET(NSError *e = nil; id p = [[MLDictionaryFeatureProvider alloc] initWithDictionary:@{@"a": bad} error:&e]; return p ?: err(e);));
    MLDictionaryFeatureProvider *p = [[MLDictionaryFeatureProvider alloc] initWithDictionary:@{@"a": @1} error:NULL];
    T("provider archived", again(p));
    T("batch", LET(MLArrayBatchProvider *b = [[MLArrayBatchProvider alloc] initWithFeatureProviderArray:@[p, p]]; return F(@"%ld %d", (long)b.count, [b featuresAtIndex:1] == p);));
    for (NSDictionary *x in @[@{@"a": @[@1, @2], @"b": @[@"x", @"y"]}, @{@"a": @[@1, @2], @"b": @[@"x"]}, @{@"a": @[@1, NSNull.null]}, @{@"a": @[@1, @"x"]}, @{}])
        T("batch of", LET(NSError *e = nil; MLArrayBatchProvider *b = [[MLArrayBatchProvider alloc] initWithDictionary:x error:&e];
                          return b ? F(@"%ld %@", (long)b.count, b.count ? [[b featuresAtIndex:1] featureValueForName:@"b"] : nil) : err(e);));
}

static void settings(void) {
    MLModelConfiguration *c = [MLModelConfiguration new];
    T("configuration", F(@"%@ %ld %d %@ %@ %@", c.modelDisplayName, (long)c.computeUnits, c.allowLowPrecisionAccumulationOnGPU, c.parameters, c.functionName, c.optimizationHints));
    c.modelDisplayName = @"name";
    c.computeUnits = MLComputeUnitsCPUOnly;
    c.functionName = @"f";
    c.optimizationHints.reshapeFrequency = MLReshapeFrequencyHintInfrequent;
    c.optimizationHints.specializationStrategy = MLSpecializationStrategyFastPrediction;
    c.parameters = @{MLParameterKey.learningRate: @.1};
    for (MLModelConfiguration *o in @[[c copy], again(c)])
        T("again", F(@"%@ %ld %@ %@ %@", o.modelDisplayName, (long)o.computeUnits, o.functionName, o.optimizationHints, o.parameters));
    MLPredictionOptions *o = [MLPredictionOptions new];
    T("options", F(@"%d %@", o.usesCPUOnly, o.outputBackings));
    MLParameterKey *k = MLParameterKey.weights;
    T("keys", F(@"%@ %@ %@ %@", k.name, k.scope, [k scopedTo:@"a"].scope, [[k scopedTo:@"a"] scopedTo:@"b"].scope));
    T("keys equal", F(@"%d %d %@", [k isEqual:MLParameterKey.weights], [k isEqual:[k scopedTo:@"a"]], [again([k scopedTo:@"a"]) scope]));
    T("the processor", LET(for (id<MLComputeDeviceProtocol> x in MLAllComputeDevices()) if ([(id)x isKindOfClass:MLCPUComputeDevice.class]) return [(id)x class]; return nil;));
}

@interface FinchTestModel : NSObject <MLCustomModel>
@end
@implementation FinchTestModel
- (instancetype)initWithModelDescription:(MLModelDescription *)d parameterDictionary:(NSDictionary *)p error:(NSError **)e {
    (void)e;
    printf("custom model: %d inputs, %s\n", (int)d.inputDescriptionsByName.count, one(p.description).UTF8String);
    return [super init];
}
- (id<MLFeatureProvider>)predictionFromFeatures:(id<MLFeatureProvider>)in options:(MLPredictionOptions *)o error:(NSError **)e {
    (void)o, (void)e;
    return in;
}
@end

static MLModel *model(NSString *name, NSError **e) {
    NSURL *made = [MLModel compileModelAtURL:[NSURL fileURLWithPath:[folder stringByAppendingPathComponent:name]] error:e];
    if (!made) return nil;
    MLModelConfiguration *c = [MLModelConfiguration new];
    c.computeUnits = MLComputeUnitsCPUOnly;
    MLModel *m = [MLModel modelWithContentsOfURL:made configuration:c error:e];
    [NSFileManager.defaultManager removeItemAtURL:made error:NULL];
    return m;
}
static void descriptions(void) {
    NSError *e = nil;
    MLModel *m = model(@"nn_types.mlmodel", &e);
    if (!m) return (void)printf("no nn_types: %s\n", err(e).UTF8String);
    NSDictionary<NSString *, MLFeatureDescription *> *d = m.modelDescription.inputDescriptionsByName;
    for (NSString *k in sorted(d.allKeys)) {
        MLFeatureDescription *f = d[k];
        T("feature", F(@"%@ %d %@", f, f.optional, [again(f) name]));
        MLImageConstraint *i = f.imageConstraint;
        MLImageSizeConstraint *s = i.sizeConstraint;
        if (i) T("  image", F(@"%@ %ld x %ld %x %ld %@ %@ %@", i, (long)i.pixelsWide, (long)i.pixelsHigh, i.pixelFormatType, (long)s.type, NSStringFromRange(s.pixelsWideRange),
                              NSStringFromRange(s.pixelsHighRange), s.enumeratedImageSizes));
        MLMultiArrayConstraint *a = f.multiArrayConstraint;
        if (a) T("  array", F(@"%@ %@ %ld %ld %@ %@", a, a.shape, (long)a.dataType, (long)a.shapeConstraint.type, a.shapeConstraint.enumeratedShapes, a.shapeConstraint.sizeRangeForDimension));
        if (f.dictionaryConstraint) T("  dictionary", F(@"%@ %ld", f.dictionaryConstraint, (long)f.dictionaryConstraint.keyType));
        MLSequenceConstraint *q = f.sequenceConstraint;
        if (q) T("  sequence", F(@"%@ %@ %@", q, q.valueDescription, NSStringFromRange(q.countRange)));
    }
    NSDictionary<NSString *, NSArray *> *tried = @{
        @"s": @[[MLFeatureValue undefinedFeatureValueWithType:3], @"x", @1], @"i": @[[MLFeatureValue undefinedFeatureValueWithType:1], @1, @1.5], @"d": @[@1, @1.5],
        @"ae": @[array(@[@4, @3], MLMultiArrayDataTypeFloat32), array(@[@3, @3], MLMultiArrayDataTypeFloat32)],
        @"ar": @[array(@[@9, @5], MLMultiArrayDataTypeInt32), array(@[@9, @6], MLMultiArrayDataTypeInt32), array(@[@0, @3], MLMultiArrayDataTypeInt32)],
        @"a": @[array(@[@1, @3], MLMultiArrayDataTypeDouble), array(@[@3], MLMultiArrayDataTypeDouble), array(@[@3], MLMultiArrayDataTypeFloat32)],
        @"ds": @[@{@1: @1}, @{@"a": @1}], @"di": @[@{@1: @1}, @{}],
        @"qi": @[[MLSequence sequenceWithInt64Array:@[]], [MLSequence sequenceWithInt64Array:@[@1]], [MLSequence sequenceWithInt64Array:@[@1, @2, @3, @4]], [MLSequence sequenceWithStringArray:@[@"a"]]]};
    for (NSString *k in sorted(tried.allKeys)) for (id v in tried[k]) {
        id p = [[MLDictionaryFeatureProvider alloc] initWithDictionary:@{@"v": v} error:NULL];
        printf("%s allows %s: %d\n", k.UTF8String, one([[p featureValueForName:@"v"] description]).UTF8String, [d[k] isAllowedValue:[p featureValueForName:@"v"]]);
    }
    for (NSArray<NSNumber *> *q in @[@[@4, @3, @(kCVPixelFormatType_32BGRA)], @[@4, @3, @(kCVPixelFormatType_32ARGB)], @[@5, @3, @(kCVPixelFormatType_32BGRA)],
                                     @[@4, @3, @(kCVPixelFormatType_OneComponent8)], @[@8, @6, @(kCVPixelFormatType_32BGRA)]]) {
        MLFeatureValue *v = [MLFeatureValue featureValueWithPixelBuffer:(__bridge CVPixelBufferRef)pixels(q[0].unsignedLongValue, q[1].unsignedLongValue, q[2].unsignedIntValue)];
        T("allows pixels", F(@"%d %d %d %d", [d[@"img"] isAllowedValue:v], [d[@"imgg"] isAllowedValue:v], [d[@"imge"] isAllowedValue:v], [d[@"imgr"] isAllowedValue:v]));
    }
}

// How images come to a constraint's size and format
static void images(void) {
    uint8_t bytes[6 * 4 * 4];
    for (int i = 0; i < 24; i++) for (int c = 0; c < 4; c++) bytes[i * 4 + c] = c == 3 ? 255 : (uint8_t)(i % 6 * 40 + i / 6 * 10 + c * 15);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef g = CGBitmapContextCreate(bytes, 6, 4, 8, 24, space, (CGBitmapInfo)kCGImageAlphaNoneSkipLast);
    id image = CFBridgingRelease(CGBitmapContextCreateImage(g));
    CGContextRelease(g);
    CGColorSpaceRelease(space);
    NSArray *options = @[@{}, @{MLFeatureValueImageOptionCropAndScale: @0}, @{MLFeatureValueImageOptionCropAndScale: @1}, @{MLFeatureValueImageOptionCropAndScale: @2},
                         @{MLFeatureValueImageOptionCropRect: [NSValue valueWithRect:NSMakeRect(0, 0, .5, .5)]}];
    for (NSArray<NSNumber *> *size in @[@[@6, @4], @[@3, @2], @[@4, @4]]) for (NSDictionary *o in options) for (NSNumber *turn in @[@1, @3, @6]) {
        if (turn.intValue != 1 && (o.count || size[0].intValue != 6)) continue;
        // (parts scaled by other factors differ by up to 3 levels)
        if (o[MLFeatureValueImageOptionCropRect] && size[0].intValue != 3) continue;
        T("image", LET(NSError *e = nil;
            MLFeatureValue *v = [MLFeatureValue featureValueWithCGImage:(__bridge CGImageRef)image orientation:turn.unsignedIntValue pixelsWide:size[0].integerValue
                pixelsHigh:size[1].integerValue pixelFormatType:kCVPixelFormatType_32BGRA options:o error:&e];
            CVPixelBufferRef b = v.imageBufferValue;
            if (!b) return err(e);
            NSMutableString *s = [NSMutableString stringWithFormat:@"%zu x %zu %x:", CVPixelBufferGetWidth(b), CVPixelBufferGetHeight(b), CVPixelBufferGetPixelFormatType(b)];
            CVPixelBufferLockBaseAddress(b, 1);
            for (size_t y = 0; y < CVPixelBufferGetHeight(b); y++) for (size_t x = 0; x < CVPixelBufferGetWidth(b); x++)
                [s appendFormat:@" %d", ((uint8_t *)CVPixelBufferGetBaseAddress(b))[y * CVPixelBufferGetBytesPerRow(b) + x * 4 + 1]];
            CVPixelBufferUnlockBaseAddress(b, 1);
            return s;));
    }
    T("no file", LET(NSError *e = nil; id v = [MLFeatureValue featureValueWithImageAtURL:[NSURL fileURLWithPath:@"/nope.png"] pixelsWide:4 pixelsHigh:3
        pixelFormatType:kCVPixelFormatType_32BGRA options:nil error:&e]; return v ?: err(e);));
}

static id predict(MLModel *m, NSDictionary *in) {
    NSError *e = nil;
    id<MLFeatureProvider> o = [m predictionFromFeatures:[[MLDictionaryFeatureProvider alloc] initWithDictionary:in error:NULL] error:&e];
    if (!o) return err(e);
    NSMutableString *s = [NSMutableString new];
    for (NSString *k in sorted(o.featureNames.allObjects)) [s appendFormat:@"%@ %d ", k, (int)[o featureValueForName:k].type];
    return s;
}
static void models(void) {
    NSError *e = nil;
    MLModel *g = model(@"nn_glm_regressor.mlmodel", &e);
    T("a regressor", g ? @"loaded" : err(e));
    T("  right", predict(g, @{@"x": counted(@[@3], MLMultiArrayDataTypeDouble, 1, 1)}));
    T("  wrong size", predict(g, @{@"x": array(@[@4], MLMultiArrayDataTypeDouble)}));
    T("  a number", predict(g, @{@"x": @1}));
    T("  batch", LET(NSError *x = nil; id<MLBatchProvider> b = [g predictionsFromBatch:[[MLArrayBatchProvider alloc] initWithFeatureProviderArray:@[]] error:&x]; return b ? @(b.count) : err(x);));
    T("  parameter", LET(NSError *x = nil; id p = [g parameterValueForKey:MLParameterKey.learningRate error:&x]; return p ?: err(x);));
    MLModel *p = model(@"conv_same.mlpackage", &e);
    T("a program", p ? @"loaded" : err(e));
    MLMultiArrayConstraint *c = p.modelDescription.inputDescriptionsByName[@"x"].multiArrayConstraint;
    T("  right", predict(p, @{@"x": array(c.shape, c.dataType)}));
    T("  wrong size", predict(p, @{@"x": array(@[@1, @3, @8, @99], c.dataType)}));
    T("  wrong rank", predict(p, @{@"x": array(@[@3], c.dataType)}));
    T("  nothing", predict(p, @{}));
    T("  state", p.newState);
    MLModel *s = model(@"state.mlmodel", &e);
    T("states", LET(MLState *t = s.newState; NSMutableArray *o = [NSMutableArray new];
        for (NSString *k in sorted(s.modelDescription.stateDescriptionsByName.allKeys)) {
            MLStateConstraint *q = s.modelDescription.stateDescriptionsByName[k].stateConstraint;
            [o addObject:F(@"%@ %@ %ld", k, q.bufferShape, (long)q.dataType)];
            [t getMultiArrayForStateNamed:k handler:^(MLMultiArray *a) { [o addObject:F(@"%@ %@", a.shape, a[0])]; }];
        }
        return o;));
    for (NSString *name in @[@"nope.mlmodel", @"nn_scaler.in"])
        T("not compiled", LET(NSError *x = nil; id u = [MLModel compileModelAtURL:[NSURL fileURLWithPath:[folder stringByAppendingPathComponent:name]] error:&x];
                              return u ? @"compiled" : F(@"%@ %ld", x.domain, (long)x.code);));
    T("not loaded", LET(NSError *x = nil; id u = [MLModel modelWithContentsOfURL:[NSURL fileURLWithPath:@"/nope.mlmodelc"] error:&x]; return u ? @"loaded" : err(x);));
}

int main(int argc, char **argv) {
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        folder = @(argc > 1 ? argv[1] : ".");
        Dl_info info;
        dladdr((__bridge void *)MLModel.class, &info);
        printf("CoreML from %s\n", info.dli_fname);
        arrays();
        features();
        settings();
        descriptions();
        images();
        models();
    }
    return 0;
}
