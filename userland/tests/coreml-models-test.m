// SPDX-License-Identifier: MIT OR Apache-2.0
// Core ML's results: every little model of a folder (tests/coreml/ops.py and kinds.py write
// them) compiled, loaded for the CPU and run once, for tools/coreml_comparison.py to compare.
//   finch-coreml-models-test <folder> [names beginning with this]
// The lines of NAME.in are
//   name kind sizes... : values...
// with f16, f32, f64, i32 (arrays), int, double, str, sdict, idict, strs, bgra, gray.
#import <CoreML/CoreML.h>
#import <CoreVideo/CoreVideo.h>
#import <dlfcn.h>

static NSString *line(NSString *s) { return [s stringByReplacingOccurrencesOfString:@"\n" withString:@" "]; }

static id image(OSType format, size_t w, size_t h) {
    CVPixelBufferRef b = NULL;
    CVPixelBufferCreate(NULL, w, h, format, (__bridge CFDictionaryRef)@{(id)kCVPixelBufferIOSurfacePropertiesKey: @{}}, &b);
    CVPixelBufferLockBaseAddress(b, 0);
    size_t n = format == kCVPixelFormatType_32BGRA ? 4 : 1;
    for (size_t y = 0; y < h; y++) {
        uint8_t *p = (uint8_t *)CVPixelBufferGetBaseAddress(b) + y * CVPixelBufferGetBytesPerRow(b);
        for (size_t x = 0; x < w; x++) for (size_t c = 0; c < n; c++) p[x * n + c] = c == 3 ? 255 : (uint8_t)(x * 17 + y * 31 + c * 70);
    }
    CVPixelBufferUnlockBaseAddress(b, 0);
    return CFBridgingRelease(b);
}
static id value(NSString *kind, NSArray<NSString *> *sizes, NSArray<NSString *> *v) {
    if ([kind isEqual:@"int"]) return [MLFeatureValue featureValueWithInt64:v[0].longLongValue];
    if ([kind isEqual:@"double"]) return [MLFeatureValue featureValueWithDouble:v[0].doubleValue];
    if ([kind isEqual:@"str"]) return v[0];
    if ([kind isEqual:@"strs"]) return [MLSequence sequenceWithStringArray:v];
    if ([kind isEqual:@"bgra"] || [kind isEqual:@"gray"])
        return image([kind isEqual:@"gray"] ? kCVPixelFormatType_OneComponent8 : kCVPixelFormatType_32BGRA, (size_t)sizes[0].integerValue, (size_t)sizes[1].integerValue);
    if ([kind hasSuffix:@"dict"]) {
        NSMutableDictionary *d = [NSMutableDictionary new];
        for (NSUInteger i = 0; i + 1 < v.count; i += 2) d[[kind hasPrefix:@"s"] ? v[i] : @(v[i].longLongValue)] = @(v[i + 1].doubleValue);
        return d;
    }
    NSDictionary *types = @{@"f32": @(MLMultiArrayDataTypeFloat32), @"f16": @(MLMultiArrayDataTypeFloat16), @"f64": @(MLMultiArrayDataTypeDouble),
                            @"i32": @(MLMultiArrayDataTypeInt32)};
    NSMutableArray *shape = [NSMutableArray new];
    for (NSString *s in sizes) [shape addObject:@(s.integerValue)];
    MLMultiArray *x = [[MLMultiArray alloc] initWithShape:shape dataType:[types[kind] integerValue] error:NULL];
    for (NSUInteger i = 0; i < v.count; i++) x[(NSInteger)i] = @(strtod(v[i].UTF8String, NULL));
    return x;
}
static void show(NSString *name, MLFeatureValue *v) {
    printf("%s ", name.UTF8String);
    MLMultiArray *y = v.multiArrayValue;
    CVPixelBufferRef b = v.imageBufferValue;
    if (y) {
        printf("t%ld", (long)y.dataType & 0xffff);
        for (NSNumber *d in y.shape) printf(" %ld", d.longValue);
        printf(" :");
        for (NSInteger i = 0; i < y.count; i++) printf(" %.9g", y[i].doubleValue);
    } else if (b) {
        CVPixelBufferLockBaseAddress(b, 1);
        size_t n = CVPixelBufferGetPixelFormatType(b) == kCVPixelFormatType_32BGRA ? 4 : 1;
        printf("p%u %zu %zu :", (unsigned)CVPixelBufferGetPixelFormatType(b), CVPixelBufferGetWidth(b), CVPixelBufferGetHeight(b));
        for (size_t i = 0; i < CVPixelBufferGetHeight(b); i++) for (size_t j = 0; j < CVPixelBufferGetWidth(b) * n; j++)
            printf(" %d", ((uint8_t *)CVPixelBufferGetBaseAddress(b))[i * CVPixelBufferGetBytesPerRow(b) + j]);
        CVPixelBufferUnlockBaseAddress(b, 1);
    } else if (v.type == MLFeatureTypeDouble) printf("double : %.9g", v.doubleValue);
    else if (v.type == MLFeatureTypeDictionary) {
        printf("dict");
        NSArray *keys = [v.dictionaryValue.allKeys sortedArrayUsingSelector:@selector(compare:)];
        for (id k in keys) printf(" %s", [k description].UTF8String);
        printf(" :");
        for (id k in keys) printf(" %.9g", v.dictionaryValue[k].doubleValue);
    } else printf("%s", line(v.description).UTF8String);
    printf("\n");
}

static void run(NSString *base) {
    printf("= %s\n", base.lastPathComponent.UTF8String);
    NSError *e = nil;
    NSFileManager *files = NSFileManager.defaultManager;
    NSURL *url = [NSURL fileURLWithPath:[base stringByAppendingString:@".mlmodelc"]], *made = nil;
    if (![files fileExistsAtPath:url.path]) {
        NSString *package = [base stringByAppendingString:@".mlpackage"];
        url = [NSURL fileURLWithPath:[files fileExistsAtPath:package] ? package : [base stringByAppendingString:@".mlmodel"]];
        url = made = [MLModel compileModelAtURL:url error:&e];
        if (!url) return (void)printf("! compile: %s\n", line(e.localizedDescription).UTF8String);
    }
    MLModelConfiguration *c = [MLModelConfiguration new];
    c.computeUnits = MLComputeUnitsCPUOnly;
    MLModel *m = [MLModel modelWithContentsOfURL:url configuration:c error:&e];
    if (made) [files removeItemAtURL:made error:NULL];
    if (!m) return (void)printf("! load: %s\n", line(e.localizedDescription).UTF8String);
    NSMutableDictionary *in = [NSMutableDictionary new];
    NSString *text = [NSString stringWithContentsOfFile:[base stringByAppendingString:@".in"] encoding:NSUTF8StringEncoding error:NULL];
    for (NSString *l in [text componentsSeparatedByString:@"\n"]) {
        NSArray<NSString *> *w = [l componentsSeparatedByString:@" "];
        NSUInteger colon = [w indexOfObject:@":"];
        if (colon == NSNotFound) continue;
        in[w[0]] = value(w[1], [w subarrayWithRange:NSMakeRange(2, colon - 2)], [w subarrayWithRange:NSMakeRange(colon + 1, w.count - colon - 1)]);
    }
    @try {
        MLDictionaryFeatureProvider *p = [[MLDictionaryFeatureProvider alloc] initWithDictionary:in error:&e];
        id<MLFeatureProvider> r;
        if (m.modelDescription.stateDescriptionsByName.count) {
            // Twice, so that what the first one left matters
            MLState *s = [m newState];
            r = [m predictionFromFeatures:p usingState:s error:&e];
            if (r) r = [m predictionFromFeatures:p usingState:s error:&e];
        } else r = [m predictionFromFeatures:p error:&e];
        if (!r) return (void)printf("! run: %s\n", line(e.localizedDescription).UTF8String);
        for (NSString *n in [r.featureNames.allObjects sortedArrayUsingSelector:@selector(compare:)]) show(n, [r featureValueForName:n]);
    } @catch (NSException *x) { printf("! exception: %s\n", x.reason.UTF8String); }
}

int main(int argc, char **argv) {
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        Dl_info info;
        dladdr((__bridge void *)MLModel.class, &info);
        printf("CoreML from %s\n", info.dli_fname);
        NSString *folder = @(argc > 1 ? argv[1] : ".");
        for (NSString *f in [[NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:NULL] sortedArrayUsingSelector:@selector(compare:)])
            if ([f hasSuffix:@".in"] && (argc < 3 || [f hasPrefix:@(argv[2])]))
                @autoreleasepool { run([folder stringByAppendingPathComponent:f.stringByDeletingPathExtension]); }
    }
    return 0;
}
