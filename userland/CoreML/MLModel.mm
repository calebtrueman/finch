// SPDX-License-Identifier: MIT OR Apache-2.0
// Loading models and predicting with them.
#import "ModelFile.h"
#include <objc/runtime.h>
#include <cmath>

using namespace cm;

// Feature values, as the engine's

static MLMultiArrayDataType typeOf(DT t) {
    switch (t) {
    case DT::F32: return MLMultiArrayDataTypeFloat32;
    case DT::F16: return MLMultiArrayDataTypeFloat16;
    case DT::F64: return MLMultiArrayDataTypeDouble;
    case DT::I32: return MLMultiArrayDataTypeInt32;
    case DT::I8: return MLMultiArrayDataTypeInt8;
    default: return (MLMultiArrayDataType)0;
    }
}
static Tensor tensorOf(MLMultiArray *a) {
    Shape shape(a.fcm_shape, a.fcm_shape + a.fcm_rank);
    Tensor t(arrayType((int32_t)a.dataType), shape);
    if (t.count()) [a fcm_copyTo:t.raw()];
    return t;
}
// An array over a tensor's own memory
static MLMultiArray *arrayOver(Tensor t) {
    if (!typeOf(t.type)) t = t.cast(isInt(t.type) || t.type == DT::Bool ? DT::I32 : DT::F32);
    auto *held = new Tensor(t);
    MLMultiArray *a = [[MLMultiArray alloc] initWithDataPointer:held->raw() shape:FCMShape(t.shape) dataType:typeOf(t.type) strides:FCMShape(stridesOf(t.shape))
                                                    deallocator:^(void *) { delete held; } error:NULL];
    return a;
}

// [1, channels, height, width] of 0...255. blueFirst: the order of the channels.
static Tensor imageTensor(CVPixelBufferRef image, bool gray, bool blueFirst) {
    OSType format = CVPixelBufferGetPixelFormatType(image);
    auto w = (int64_t)CVPixelBufferGetWidth(image), h = (int64_t)CVPixelBufferGetHeight(image);
    Tensor t(DT::F32, {1, gray ? 1 : 3, h, w});
    if (CVPixelBufferLockBaseAddress(image, kCVPixelBufferLock_ReadOnly)) fail("the image can't be read");
    auto *base = static_cast<const uint8_t *>(CVPixelBufferGetBaseAddress(image));
    size_t row = CVPixelBufferGetBytesPerRow(image);
    float *to = t.data<float>();
    int first = format == kCVPixelFormatType_32BGRA ? 2 : 1, step = format == kCVPixelFormatType_32BGRA ? -1 : 1;     // of red, and to the next one
    bool known = gray ? format == kCVPixelFormatType_OneComponent8 || format == kCVPixelFormatType_OneComponent16Half
                      : format == kCVPixelFormatType_32BGRA || format == kCVPixelFormatType_32ARGB;
    if (known && base) for (int64_t y = 0; y < h; y++) {
        const uint8_t *p = base + (size_t)y * row;
        if (gray && format == kCVPixelFormatType_OneComponent16Half) for (int64_t x = 0; x < w; x++) to[y * w + x] = (float)((const _Float16 *)p)[x];
        else if (gray) for (int64_t x = 0; x < w; x++) to[y * w + x] = p[x];
        else for (int64_t c = 0; c < 3; c++) {
            int at = first + step * (int)(blueFirst ? 2 - c : c);
            for (int64_t x = 0; x < w; x++) to[(c * h + y) * w + x] = p[x * 4 + at];
        }
    }
    CVPixelBufferUnlockBaseAddress(image, kCVPixelBufferLock_ReadOnly);
    if (!known || !base) fail("the image's pixel format isn't supported");
    return t;
}
static uint8_t level(float v) { return v >= 255 ? 255 : v > 0 ? (uint8_t)lrintf(v) : 0; }
static bool drawTensor(const Tensor &t, CVPixelBufferRef image, bool blueFirst) {
    OSType format = CVPixelBufferGetPixelFormatType(image);
    size_t rank = t.rank();
    int64_t w = t.shape[rank - 1], h = t.shape[rank - 2], channels = t.count() / std::max<int64_t>(1, w * h);
    bool gray = format != kCVPixelFormatType_32BGRA;
    if ((int64_t)CVPixelBufferGetWidth(image) != w || (int64_t)CVPixelBufferGetHeight(image) != h || channels != (gray ? 1 : 3)) return false;
    if (CVPixelBufferLockBaseAddress(image, 0)) return false;
    auto *base = static_cast<uint8_t *>(CVPixelBufferGetBaseAddress(image));
    size_t row = CVPixelBufferGetBytesPerRow(image);
    const float *from = t.data<float>();
    for (int64_t y = 0; base && y < h; y++) {
        uint8_t *p = base + (size_t)y * row;
        if (format == kCVPixelFormatType_OneComponent16Half) for (int64_t x = 0; x < w; x++) ((_Float16 *)p)[x] = (_Float16)from[y * w + x];
        else if (gray) for (int64_t x = 0; x < w; x++) p[x] = level(from[y * w + x]);
        else for (int64_t x = 0; x < w; x++) {
            for (int64_t c = 0; c < 3; c++) p[x * 4 + (blueFirst ? c : 2 - c)] = level(from[(c * h + y) * w + x]);
            p[x * 4 + 3] = 255;
        }
    }
    CVPixelBufferUnlockBaseAddress(image, 0);
    return base != nullptr;
}

struct FeatureKind { bool image = false, gray = false, blueFirst = false; };
static std::map<std::string, FeatureKind> imagesIn(const std::vector<spec::FeatureDescription> &list) {
    std::map<std::string, FeatureKind> m;
    for (auto &f : list) if (f.type && f.type->imageType) {
        int c = f.type->imageType->colorSpace;
        m[f.name] = {true, c == 10 || c == 40, c == 30};
    }
    return m;
}

static Feature featureOf(MLFeatureValue *v, const FeatureKind *kind) {
    if (!v || v.undefined) return {};
    switch (v.type) {
    case MLFeatureTypeInt64: return Feature::of(v.int64Value);
    case MLFeatureTypeDouble: return Feature::of(v.doubleValue);
    case MLFeatureTypeString: return v.stringValue ? Feature::of(std::string(v.stringValue.UTF8String ?: "")) : Feature{};
    case MLFeatureTypeMultiArray: return v.multiArrayValue ? Feature::of(tensorOf(v.multiArrayValue)) : Feature{};
    case MLFeatureTypeImage: {
        CVPixelBufferRef image = v.imageBufferValue;
        if (!image) return {};
        OSType format = CVPixelBufferGetPixelFormatType(image);
        Feature f;
        f.kind = Feature::Image;
        f.t = imageTensor(image, kind ? kind->gray : format == kCVPixelFormatType_OneComponent8 || format == kCVPixelFormatType_OneComponent16Half, kind && kind->blueFirst);
        return f;
    }
    case MLFeatureTypeDictionary: {
        std::vector<std::string> s;
        std::vector<int64_t> n;
        std::vector<double> values;
        NSDictionary *d = v.dictionaryValue;
        for (id key in d) {
            if ([key isKindOfClass:NSString.class]) s.push_back([key UTF8String] ?: ""); else n.push_back([key longLongValue]);
            if (![d[key] isKindOfClass:NSNumber.class]) fail("a dictionary's value isn't a number");
            values.push_back([d[key] doubleValue]);
        }
        if (!s.empty() && !n.empty()) fail("a dictionary's keys are of different types");
        auto count = (int64_t)values.size();
        return Feature::of(mil::Dict{s.empty() ? Tensor::of<int64_t>({count}, n) : Tensor::strings({count}, s), Tensor::of<double>({count}, values)});
    }
    case MLFeatureTypeSequence: {
        Feature f;
        f.kind = Feature::Sequence;
        MLSequence *q = v.sequenceValue;
        if (q.type == MLFeatureTypeString) {
            std::vector<std::string> s;
            for (NSString *e in q.stringValues) s.push_back(e.UTF8String ?: "");
            f.t = Tensor::strings({(int64_t)s.size()}, s);
        } else {
            std::vector<int64_t> n;
            for (NSNumber *e in q.int64Values) n.push_back(e.longLongValue);
            f.t = Tensor::of<int64_t>({(int64_t)n.size()}, n);
        }
        return f;
    }
    default: return {};
    }
}

static MLFeatureValue *valueOf(const Feature &f, const FeatureKind *kind) {
    switch (f.kind) {
    case Feature::None: return nil;
    case Feature::Int: return [MLFeatureValue featureValueWithInt64:f.i];
    case Feature::Double: return [MLFeatureValue featureValueWithDouble:f.d];
    case Feature::String: return [MLFeatureValue featureValueWithString:FCMString(f.s)];
    case Feature::Array: return [MLFeatureValue featureValueWithMultiArray:arrayOver(f.t)];
    case Feature::Dictionary: {
        NSArray *keys = FCMLabels(f.dict.keys);
        NSMutableDictionary *d = [NSMutableDictionary dictionaryWithCapacity:keys.count];
        for (NSUInteger i = 0; i < keys.count; i++) d[keys[i]] = @(f.dict.values.number((int64_t)i));
        return [MLFeatureValue featureValueWithDictionary:d error:NULL];
    }
    case Feature::Sequence: {
        NSArray *a = FCMLabels(f.t);
        return [MLFeatureValue featureValueWithSequence:f.t.type == DT::Str ? [MLSequence sequenceWithStringArray:a] : [MLSequence sequenceWithInt64Array:a]];
    }
    case Feature::Image: {
        if (f.t.rank() < 2) fail("an image has no height");
        CVPixelBufferRef image = NULL;
        OSType format = kind && kind->gray ? kCVPixelFormatType_OneComponent8 : kCVPixelFormatType_32BGRA;
        NSDictionary *attributes = @{(__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey: @{}};
        if (CVPixelBufferCreate(NULL, (size_t)f.t.dim(-1), (size_t)f.t.dim(-2), format, (__bridge CFDictionaryRef)attributes, &image)) fail("an image couldn't be created");
        bool ok = drawTensor(f.t, image, kind && kind->blueFirst);
        MLFeatureValue *v = [MLFeatureValue featureValueWithPixelBuffer:image];
        CVPixelBufferRelease(image);
        if (!ok) fail("an image has the wrong number of channels");
        return v;
    }
    }
    return nil;
}

// Models that an app has written: classes that conform to MLCustomModel
struct CustomError : std::runtime_error {
    NSError *error;
    explicit CustomError(NSError *e) : std::runtime_error(e.localizedDescription.UTF8String ?: "?"), error(e) {}
};
struct CustomRunner : Runner {
    id<MLCustomModel> model;
    std::map<std::string, FeatureKind> outputs;
    std::map<std::string, FeatureKind> inputs;
    Features run(const Features &in, const States &) const override {
        NSMutableDictionary *values = [NSMutableDictionary new];
        for (auto &[name, f] : in) {
            auto kind = inputs.find(name);
            values[FCMString(name)] = valueOf(f, kind == inputs.end() ? nullptr : &kind->second);
        }
        NSError *error;
        id<MLFeatureProvider> result = [model predictionFromFeatures:[[MLDictionaryFeatureProvider alloc] initWithValues:values] options:[MLPredictionOptions new] error:&error];
        if (!result) throw CustomError(error ?: FCMError(MLModelErrorCustomModel, @"The custom model gave no prediction."));
        Features out;
        for (NSString *name in result.featureNames) {
            auto kind = outputs.find(name.UTF8String);
            out[name.UTF8String] = featureOf([result featureValueForName:name], kind == outputs.end() ? nullptr : &kind->second);
        }
        return out;
    }
};
struct AppHost : Host {
    std::unique_ptr<Runner> custom(const spec::Model &m) override {
        NSString *name = FCMString(m.customModel->className);
        Class c = NSClassFromString(name);
        // The model names the class: it may be any, even one without NSObject's methods
        Protocol *needed = @protocol(MLCustomModel);
        SEL make = @selector(initWithModelDescription:parameterDictionary:error:), predict = @selector(predictionFromFeatures:options:error:);
        if (!c || !needed || !class_getInstanceMethod(c, make) || !class_getInstanceMethod(c, predict))
            throw CustomError(FCMError(MLModelErrorCustomModel, @"Unable to load custom model ‘%@’ which requires an Objective-C class named ‘%@’. If you have defined this "
                                       "class in Swift you may need to annotate it with @objc(%@) in order to make it visible to the objective-c runtime via the required name.",
                                       name, name, name));
        NSMutableDictionary *parameters = [NSMutableDictionary new];
        for (auto &[key, v] : m.customModel->parameters) {
            using V = std::remove_reference_t<decltype(v)>;
            id value = v.value_case == V::kDoubleValue ? @(v.doubleValue) : v.value_case == V::kStringValue ? FCMString(v.stringValue)
                     : v.value_case == V::kIntValue ? @(v.intValue) : v.value_case == V::kLongValue ? @(v.longValue) : v.value_case == V::kBoolValue ? @(v.boolValue)
                     : v.value_case == V::kBytesValue ? [NSData dataWithBytes:v.bytesValue.p length:v.bytesValue.n] : nil;
            if (value) parameters[FCMString(key)] = value;
        }
        FCMFile f;
        f.model = std::make_unique<spec::Model>();
        std::map<std::string, FeatureKind> in, out;
        NSError *error;
        MLModelDescription *d = description;
        if (m.description) {
            in = imagesIn(m.description->input);
            out = imagesIn(m.description->output);
        }
        id<MLCustomModel> model = [(id<MLCustomModel>)[c alloc] initWithModelDescription:d parameterDictionary:parameters error:&error];
        if (!model) throw CustomError(error ?: FCMError(MLModelErrorCustomModel, @"The custom model ‘%@’ couldn't be created.", name));
        auto r = std::make_unique<CustomRunner>();
        r->model = model;
        r->inputs = in;
        r->outputs = out;
        return r;
    }
    MLModelDescription *description;
};

@implementation MLState {
    NSDictionary<NSString *, MLMultiArray *> *_arrays;
    id _owner;
@public
    States _states;
}
- (instancetype)initWithArrays:(NSDictionary<NSString *, MLMultiArray *> *)arrays owner:(id)owner {
    if ((self = [super init])) {
        _arrays = arrays;
        _owner = owner;
    }
    return self;
}
- (id)fcm_owner { return _owner; }
- (NSArray *)fcm_names { return _arrays.allKeys; }
- (void)getMultiArrayForStateNamed:(NSString *)stateName handler:(void (NS_NOESCAPE ^)(MLMultiArray *))handler {
    MLMultiArray *a = stateName ? _arrays[stateName] : nil;
    if (!a) [NSException raise:NSInvalidArgumentException format:@"The model has no state named '%@'.", stateName];
    @synchronized(self) { handler(a); }
}
- (NSString *)description { return _arrays.count ? _arrays.description : @"{\n}"; }
@end

@interface MLModel ()
- (instancetype)initWithFile:(FCMFileRef)file configuration:(MLModelConfiguration *)configuration error:(NSError **)error;
@end
@implementation MLModel {
    FCMFileRef _file;
    std::unique_ptr<Runner> _runner;
    std::map<std::string, FeatureKind> _images, _outputImages;
    BOOL _exact;         // whether inputs have to be as described
}
@synthesize modelDescription = _description, configuration = _configuration;

- (instancetype)initWithFile:(FCMFileRef)file configuration:(MLModelConfiguration *)configuration error:(NSError **)error {
    if (!file || !(self = [super init])) return nil;
    _file = file;
    _configuration = [configuration copy] ?: [MLModelConfiguration new];
    try {
        auto &m = *file->model;
        _description = FCMDescribe(*file, _configuration.functionName, error);
        if (!_description) return nil;
        std::string function = _configuration.functionName.UTF8String ?: "";
        if (auto program = file->milProgram()) _runner = makeRunner(program, *m.description, function);
        else {
            AppHost host;
            host.description = _description;
            _runner = makeRunner(m, file->folder, function, &host);
        }
        using M = spec::Model;
        _exact = file->program || m.mlProgram || m.Type_case == M::kNeuralNetwork || m.Type_case == M::kNeuralNetworkClassifier || m.Type_case == M::kNeuralNetworkRegressor;
        if (m.description) {
            auto *in = &m.description->input, *out = &m.description->output;
            for (auto &f : m.description->functions) if (f.name == (function.empty() ? m.description->defaultFunctionName : function)) in = &f.input, out = &f.output;
            _images = imagesIn(*in);
            _outputImages = imagesIn(*out);
        }
    } catch (const CustomError &e) {
        if (error) *error = e.error;
        return nil;
    } catch (const std::exception &e) {
        return FCMFail(error, MLModelErrorGeneric, @"Failed to build the model: %s.", e.what());
    }
    return self;
}
+ (instancetype)modelWithContentsOfURL:(NSURL *)url error:(NSError **)error {
    return [self modelWithContentsOfURL:url configuration:[MLModelConfiguration new] error:error];
}
+ (instancetype)modelWithContentsOfURL:(NSURL *)url configuration:(MLModelConfiguration *)configuration error:(NSError **)error {
    return [[self alloc] initWithFile:FCMOpen(url, error) configuration:configuration error:error];
}
static dispatch_queue_t queue(void) { return dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0); }
+ (void)loadContentsOfURL:(NSURL *)url configuration:(MLModelConfiguration *)configuration completionHandler:(void (^)(MLModel *, NSError *))handler {
    MLModelConfiguration *c = [configuration copy];
    dispatch_async(queue(), ^{
        NSError *error;
        MLModel *model = [self modelWithContentsOfURL:url configuration:c error:&error];
        handler(model, model ? nil : error);
    });
}
+ (void)loadModelAsset:(MLModelAsset *)asset configuration:(MLModelConfiguration *)configuration completionHandler:(void (^)(MLModel *, NSError *))handler {
    MLModelConfiguration *c = [configuration copy];
    dispatch_async(queue(), ^{
        NSError *error;
        MLModel *model = [[self alloc] initWithFile:[asset fcm_file:&error] configuration:c error:&error];
        handler(model, model ? nil : error);
    });
}
+ (NSArray<id<MLComputeDeviceProtocol>> *)availableComputeDevices { return MLAllComputeDevices(); }
+ (NSURL *)compileModelAtURL:(NSURL *)modelURL error:(NSError **)error { return FCMCompile(modelURL, error); }
+ (void)compileModelAtURL:(NSURL *)modelURL completionHandler:(void (^)(NSURL *, NSError *))handler {
    dispatch_async(queue(), ^{
        NSError *error;
        NSURL *url = FCMCompile(modelURL, &error);
        handler(url, url ? nil : error);
    });
}

- (BOOL)fcm_check:(id<MLFeatureProvider>)input error:(NSError **)error {
    for (NSString *name in _description.inputDescriptionsByName) {
        MLFeatureDescription *d = _description.inputDescriptionsByName[name];
        MLFeatureValue *v = [input featureValueForName:name];
        if (!v || v.undefined || v.type != d.type) {
            if (d.optional && (!v || v.undefined)) continue;
            FCMFail(error, MLModelErrorFeatureType, @"Feature %@ is required but not specified.", name);
            return NO;
        }
        if (d.type == MLFeatureTypeMultiArray && d.multiArrayConstraint.shape.count | d.multiArrayConstraint.shapeConstraint.sizeRangeForDimension.count) {
            NSArray *shape = v.multiArrayValue.shape, *wanted = d.multiArrayConstraint.shape;
            NSUInteger rank = wanted.count ?: d.multiArrayConstraint.shapeConstraint.sizeRangeForDimension.count;
            if (shape.count != rank) {
                FCMFail(error, MLModelErrorFeatureType, @"According to model description, feature '%@' must be of rank %lu, instead got a multi-array value of rank %lu.",
                        name, (unsigned long)rank, (unsigned long)shape.count);
                return NO;
            }
            if (![d.multiArrayConstraint fcm_allowsShape:shape]) {
                FCMFail(error, MLModelErrorGeneric, @"MultiArray shape (%@) does not match the shape (%@) specified in the model description",
                        [shape componentsJoinedByString:@" x "], [wanted componentsJoinedByString:@" x "]);
                return NO;
            }
        } else if (d.type == MLFeatureTypeImage && ![d isAllowedValue:v]) {
            CVPixelBufferRef image = v.imageBufferValue;
            FCMFail(error, MLModelErrorFeatureType, @"The image for the feature '%@' (%zu x %zu) isn't as the model description says: %@.", name,
                    image ? CVPixelBufferGetWidth(image) : 0, image ? CVPixelBufferGetHeight(image) : 0, d.imageConstraint);
            return NO;
        }
    }
    return YES;
}
- (id<MLFeatureProvider>)fcm_predict:(id<MLFeatureProvider>)input state:(MLState *)state options:(MLPredictionOptions *)options error:(NSError **)error {
    if (_exact && ![self fcm_check:input error:error]) return nil;
    if (_exact && _description.stateDescriptionsByName.count && !state)
        return FCMFail(error, MLModelErrorGeneric, @"The model has states, so a prediction needs one from -newState.");
    if (state && state.fcm_owner != _description) return FCMFail(error, MLModelErrorGeneric, @"The state is another model's.");
    try {
        Features in;
        for (NSString *name in _description.inputDescriptionsByName) {
            auto kind = _images.find(name.UTF8String);
            Feature f = featureOf([input featureValueForName:name], kind == _images.end() ? nullptr : &kind->second);
            if (f.kind) in[name.UTF8String] = std::move(f);
        }
        Features out;
        if (state) @synchronized(state) { out = _runner->run(in, state->_states); }
        else out = _runner->run(in, {});
        NSMutableDictionary *values = [NSMutableDictionary new];
        for (auto &[name, f] : out) {
            NSString *key = FCMString(name);
            auto kind = _outputImages.find(name);
            const FeatureKind *k = kind == _outputImages.end() ? nullptr : &kind->second;
            id backing = options.outputBackings[key];
            if (backing && f.kind == Feature::Array && [backing isKindOfClass:MLMultiArray.class]) {
                MLMultiArray *a = backing;
                if (![a.shape isEqual:FCMShape(f.t.shape)] || a.dataType != typeOf(f.t.type))
                    fail("the output backing for '%s' isn't of the output's shape and type", name.c_str());
                [a fcm_copyFrom:f.t.raw()];
                values[key] = [MLFeatureValue featureValueWithMultiArray:a];
            } else if (backing && f.kind == Feature::Image && FCMIsPixelBuffer(backing)) {
                CVPixelBufferRef image = (__bridge CVPixelBufferRef)backing;
                if (!drawTensor(f.t, image, k && k->blueFirst)) fail("the output backing for '%s' isn't of the output's size and format", name.c_str());
                values[key] = [MLFeatureValue featureValueWithPixelBuffer:image];
            } else if (backing) fail("the output backing for '%s' isn't of the output's kind", name.c_str());
            else values[key] = valueOf(f, k);
        }
        return [[MLDictionaryFeatureProvider alloc] initWithValues:values];
    } catch (const CustomError &e) {
        if (error) *error = e.error;
        return nil;
    } catch (const std::exception &e) {
        return FCMFail(error, MLModelErrorGeneric, @"%s", e.what());
    }
}
- (id<MLFeatureProvider>)predictionFromFeatures:(id<MLFeatureProvider>)input error:(NSError **)error {
    return [self fcm_predict:input state:nil options:nil error:error];
}
- (id<MLFeatureProvider>)predictionFromFeatures:(id<MLFeatureProvider>)input options:(MLPredictionOptions *)options error:(NSError **)error {
    return [self fcm_predict:input state:nil options:options error:error];
}
- (id<MLFeatureProvider>)predictionFromFeatures:(id<MLFeatureProvider>)input usingState:(MLState *)state error:(NSError **)error {
    return [self fcm_predict:input state:state options:nil error:error];
}
- (id<MLFeatureProvider>)predictionFromFeatures:(id<MLFeatureProvider>)input usingState:(MLState *)state options:(MLPredictionOptions *)options error:(NSError **)error {
    return [self fcm_predict:input state:state options:options error:error];
}
- (void)fcm_predict:(id<MLFeatureProvider>)input state:(MLState *)state options:(MLPredictionOptions *)options handler:(void (^)(id<MLFeatureProvider>, NSError *))handler {
    dispatch_async(queue(), ^{
        NSError *error;
        id<MLFeatureProvider> result = [self fcm_predict:input state:state options:options error:&error];
        handler(result, result ? nil : error);
    });
}
- (void)predictionFromFeatures:(id<MLFeatureProvider>)input completionHandler:(void (^)(id<MLFeatureProvider>, NSError *))handler {
    [self fcm_predict:input state:nil options:nil handler:handler];
}
- (void)predictionFromFeatures:(id<MLFeatureProvider>)input options:(MLPredictionOptions *)options completionHandler:(void (^)(id<MLFeatureProvider>, NSError *))handler {
    [self fcm_predict:input state:nil options:options handler:handler];
}
- (void)predictionFromFeatures:(id<MLFeatureProvider>)input usingState:(MLState *)state options:(MLPredictionOptions *)options
             completionHandler:(void (^)(id<MLFeatureProvider>, NSError *))handler {
    [self fcm_predict:input state:state options:options handler:handler];
}
- (id<MLBatchProvider>)predictionsFromBatch:(id<MLBatchProvider>)batch error:(NSError **)error {
    return [self predictionsFromBatch:batch options:[MLPredictionOptions new] error:error];
}
- (id<MLBatchProvider>)predictionsFromBatch:(id<MLBatchProvider>)batch options:(MLPredictionOptions *)options error:(NSError **)error {
    NSMutableArray *results = [NSMutableArray new];
    for (NSInteger i = 0; i < batch.count; i++) @autoreleasepool {
        NSError *e;
        id<MLFeatureProvider> r = [self fcm_predict:[batch featuresAtIndex:i] state:nil options:options error:&e];
        if (!r) {
            if (error) *error = e;
            return nil;
        }
        [results addObject:r];
    }
    return [[MLArrayBatchProvider alloc] initWithFeatureProviderArray:results];
}

- (NSString *)description { return [NSString stringWithFormat:@"\nmodelDescription: %@,\nconfiguration: %@", _description, _configuration]; }

- (id)parameterValueForKey:(MLParameterKey *)key error:(NSError **)error {
    // Finch doesn't train models, so none has parameters to give
    int kind = _file->model->Type_case;
    using M = spec::Model;
    if (kind == M::kNeuralNetwork || kind == M::kNeuralNetworkClassifier || kind == M::kNeuralNetworkRegressor)
        return FCMFail(error, MLModelErrorParameters, @"This neural network model does not have a parameter for requested key '%@'. Note: only updatable neural network models can "
                       "provide parameter values and these values are only accessible in the context of an MLUpdateTask completion or progress handler.", key);
    return FCMFail(error, MLModelErrorParameters, @"Model does not have a parameter for requested key %@.", key);
}

- (MLState *)newState {
    NSMutableDictionary *arrays = [NSMutableDictionary new];
    States states;
    for (NSString *name in _description.stateDescriptionsByName) {
        MLStateConstraint *c = _description.stateDescriptionsByName[name].stateConstraint;
        Shape shape;
        for (NSNumber *n in c.bufferShape) shape.push_back(n.longLongValue);
        auto box = std::make_shared<mil::StateBox>(mil::StateBox{Tensor(arrayType((int32_t)c.dataType), shape)});
        states[name.UTF8String] = box;
        arrays[name] = arrayOver(box->value);
    }
    MLState *s = [[MLState alloc] initWithArrays:arrays owner:_description];
    s->_states = std::move(states);
    return s;
}
@end

@implementation MLModelAsset {
    NSURL *_url;
    FCMFileRef _file;
}
- (FCMFileRef)fcm_file:(NSError **)error { return _file ?: FCMOpen(_url, error); }
+ (instancetype)modelAssetWithSpecificationData:(NSData *)data error:(NSError **)error { return [self modelAssetWithSpecificationData:data blobMapping:@{} error:error]; }
+ (instancetype)modelAssetWithSpecificationData:(NSData *)data blobMapping:(NSDictionary<NSURL *, NSData *> *)blobs error:(NSError **)error {
    FCMFileRef file = FCMOpenData(data, blobs, error);
    if (!file) return nil;
    MLModelAsset *a = [[self alloc] fcm_init];
    a->_file = file;
    return a;
}
+ (instancetype)modelAssetWithURL:(NSURL *)url error:(NSError **)error {
    MLModelAsset *a = [[self alloc] fcm_init];
    a->_url = url;
    a->_file = FCMOpen(url, error);
    return a->_file ? a : nil;
}
- (instancetype)fcm_init { return [super init]; }
- (void)fcm_describe:(NSString *)function handler:(void (^)(MLModelDescription *, NSError *))handler {
    dispatch_async(queue(), ^{
        NSError *error;
        MLModelDescription *d = FCMDescribe(*self->_file, function, &error);
        handler(d, d ? nil : error);
    });
}
- (void)modelDescriptionWithCompletionHandler:(void (^)(MLModelDescription *, NSError *))handler { [self fcm_describe:nil handler:handler]; }
- (void)modelDescriptionOfFunctionNamed:(NSString *)name completionHandler:(void (^)(MLModelDescription *, NSError *))handler { [self fcm_describe:name handler:handler]; }
- (void)functionNamesWithCompletionHandler:(void (^)(NSArray<NSString *> *, NSError *))handler {
    dispatch_async(queue(), ^{
        NSMutableArray *names = [NSMutableArray new];
        if (self->_file->model->description) for (auto &f : self->_file->model->description->functions) [names addObject:FCMString(f.name)];
        handler(names, nil);
    });
}
@end
