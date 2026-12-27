// SPDX-License-Identifier: MIT OR Apache-2.0
#import "ModelFile.h"
#import <sys/stat.h>

using namespace cm;

NSString *FCMString(const std::string &s) {
    return [[NSString alloc] initWithBytes:s.data() length:s.size() encoding:NSUTF8StringEncoding]
        ?: [[NSString alloc] initWithBytes:s.data() length:s.size() encoding:NSISOLatin1StringEncoding];
}
NSArray<NSNumber *> *FCMShape(const Shape &shape) {
    NSMutableArray *a = [NSMutableArray new];
    for (auto d : shape) [a addObject:@(d)];
    return a;
}
NSArray *FCMLabels(const Tensor &labels) {
    if (!labels) return nil;
    NSMutableArray *a = [NSMutableArray new];
    for (int64_t i = 0; i < labels.count(); i++) [a addObject:labels.type == DT::Str ? FCMString(labels.strs()[static_cast<size_t>(i)]) : @(labels.integer(i))];
    return a;
}

// coremldata.bin: a header, then either the whole model or only its description.
//   0x00 the model's type (its field in Model.proto) and the version, 32 bits each
//   0x1c a string, as 64 bits of length and its characters: "spec" or "generic"
//   0x48 the model, after "spec";  0x4b the description, its length first, after "generic"
static constexpr size_t kKind = 0x1C, kModel = 0x48, kDescription = 0x4B;
template <class T> static T at(Bytes b, size_t offset) {
    T v;
    if (offset > b.n || b.n - offset < sizeof v) fail("the file is too short");
    memcpy(&v, b.p + offset, sizeof v);
    return v;
}

std::shared_ptr<const mil::Program> FCMFile::milProgram() const {
    if (program || !model->mlProgram) return program;
    mil::Blobs b(folder);
    for (auto &[path, blob] : blobs) b.add(path, blob.first, blob.second);
    return mil::fromSpec(*model->mlProgram, b);
}

static Tensor labelsIn(const mil::Block &block) {
    for (auto &op : block.operations) if (op.type == "classify") {
        auto *classes = op.input("classes");
        if (!classes || classes->empty()) return {};
        auto value = (*classes)[0].value;
        if (!value) for (auto &o : block.operations) if (o.type == "const" && !o.outputs.empty() && o.outputs[0].name == (*classes)[0].name) {
            auto v = o.attributes.find("val");
            if (v != o.attributes.end()) value = v->second;
        }
        if (!value) return {};
        if (!value->items.empty()) {
            // A list of scalars
            std::vector<std::string> s;
            std::vector<int64_t> n;
            for (auto &i : value->items) if (i.tensor.type == DT::Str) s.push_back(i.tensor.strs()[0]); else if (i.tensor) n.push_back(i.tensor.integer(0));
            return s.empty() ? Tensor::of<int64_t>({static_cast<int64_t>(n.size())}, n) : Tensor::strings({static_cast<int64_t>(s.size())}, s);
        }
        return value->tensor;
    }
    return {};
}
template <class C> static Tensor labelsOf(const std::unique_ptr<C> &c) {
    if (c && c->stringClassLabels) return Tensor::strings({static_cast<int64_t>(c->stringClassLabels->vector.size())}, c->stringClassLabels->vector);
    if (c && c->int64ClassLabels) return Tensor::of<int64_t>({static_cast<int64_t>(c->int64ClassLabels->vector.size())}, c->int64ClassLabels->vector);
    return {};
}
static Tensor labelsOf(const spec::Model &m) {
    for (auto &t : {labelsOf(m.glmClassifier), labelsOf(m.supportVectorClassifier), labelsOf(m.treeEnsembleClassifier), labelsOf(m.neuralNetworkClassifier),
                    labelsOf(m.kNearestNeighborsClassifier), labelsOf(m.nonMaximumSuppression)}) if (t) return t;
    auto *p = m.pipelineClassifier && m.pipelineClassifier->pipeline ? m.pipelineClassifier->pipeline.get() : nullptr;
    if (p) for (size_t i = p->models.size(); i-- > 0;) if (auto t = labelsOf(p->models[i])) return t;
    return {};
}
Tensor FCMFile::classes() const {
    if (!model->mlProgram && !program) return labelsOf(*model);
    for (auto &[name, f] : milProgram()->functions) if (auto t = labelsIn(f.block)) return t;
    return {};
}

static void parseModel(FCMFile &f, Bytes b) {
    f.model = std::make_unique<spec::Model>();
    Wire w(b.p, b.n);
    spec::parse(w, *f.model);
    if (!f.model->description) fail("the model has no description");
}

FCMFileRef FCMOpen(NSURL *url, NSError **error) {
    NSString *path = url.path;
    if (!url.isFileURL || !path.length || ![NSFileManager.defaultManager fileExistsAtPath:path]) {
        FCMFail(error, MLModelErrorGeneric, @"The model is not found at URL: %@", url);
        return nullptr;
    }
    NSString *data = [path stringByAppendingPathComponent:@"coremldata.bin"];
    if (![NSFileManager.defaultManager fileExistsAtPath:data]) {
        if (error) *error = [NSError errorWithDomain:MLModelErrorDomain code:MLModelErrorGeneric userInfo:@{
            NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Unable to load model: %@. Compile the model with Xcode or `MLModel.compileModel(at:)`. ", url.absoluteString],
            NSUnderlyingErrorKey: FCMError(MLModelErrorIO, @"Failed to open file: %@. It is not a valid .mlmodelc file.", data)}];
        return nullptr;
    }
    try {
        auto f = std::make_shared<FCMFile>();
        f->folder = path.fileSystemRepresentation;
        Bytes b = mil::mapFile(data.fileSystemRepresentation, f->owner);
        uint32_t type = at<uint32_t>(b, 0);
        uint64_t length = at<uint64_t>(b, kKind);
        // (a pipeline's names the kinds of its models too)
        if (type >= spec::Model::kPipelineClassifier && type <= spec::Model::kPipeline && length > 16) fail("it is a pipeline that was compiled by another Core ML. Its .mlmodel or .mlpackage can be compiled here");
        if (length > 16 || b.n < kKind + 8 + length) fail("coremldata.bin has an unknown layout");
        std::string kind(reinterpret_cast<const char *>(b.p) + kKind + 8, length);
        if (kind == "spec" && b.n >= kModel) {
            parseModel(*f, {b.p + kModel, b.n - kModel});
            if (static_cast<uint32_t>(f->model->Type_case) != type) fail("coremldata.bin contradicts itself about the model's type");
        } else if (kind == "generic") {
            uint64_t n = at<uint64_t>(b, kDescription);
            if (n > b.n - kDescription - 8) fail("coremldata.bin is too short");
            f->model = std::make_unique<spec::Model>();
            f->model->specificationVersion = at<int32_t>(b, 4);
            f->model->description = std::make_unique<spec::ModelDescription>();
            Wire w(b.p + kDescription + 8, static_cast<size_t>(n));
            spec::parse(w, *f->model->description);
            std::string text = f->folder + "/model.mil";
            struct stat st;
            if (type != spec::Model::kMlProgram || stat(text.c_str(), &st))
                fail("it was compiled by another Core ML, in a form that only that one can read (type %u). Its .mlmodel or .mlpackage can be compiled here", type);
            std::shared_ptr<const void> owner;
            Bytes t = mil::mapFile(text, owner);
            mil::Blobs blobs(f->folder);
            f->program = mil::fromText(reinterpret_cast<const char *>(t.p), t.n, blobs);
        } else fail("coremldata.bin has an unknown layout");
        return f;
    } catch (const std::exception &e) {
        FCMFail(error, MLModelErrorIO, @"Unable to load model: %@. %s.", url.absoluteString, e.what());
        return nullptr;
    }
}

FCMFileRef FCMOpenData(NSData *data, NSDictionary<NSURL *, NSData *> *blobs, NSError **error) {
    try {
        auto f = std::make_shared<FCMFile>();
        NSData *copy = [data copy];
        f->owner = std::shared_ptr<const void>(CFBridgingRetain(copy), [](const void *p) { CFRelease(p); });
        try {
            parseModel(*f, {static_cast<const uint8_t *>(copy.bytes), copy.length});
        } catch (const std::exception &) {
            FCMFail(error, MLModelErrorIO, @"Error reading protobuf spec. validator error: unable to deserialize object");
            return nullptr;
        }
        for (NSURL *url in blobs) {
            NSData *blob = [blobs[url] copy];
            std::shared_ptr<const void> owner(CFBridgingRetain(blob), [](const void *p) { CFRelease(p); });
            // By the path in the program: "@model_path/weights/weight.bin", as a file's or a relative URL's
            NSString *path = url.relativePath ?: @"";
            NSRange weights = [path rangeOfString:@"@model_path/"];
            if (weights.length) path = [path substringFromIndex:weights.location];
            f->blobs[path.UTF8String] = {Bytes{static_cast<const uint8_t *>(blob.bytes), blob.length}, owner};
        }
        return f;
    } catch (const std::exception &e) {
        FCMFail(error, MLModelErrorIO, @"%s", e.what());
        return nullptr;
    }
}

// Descriptions
static NSArray *sizesOf(const spec::ImageFeatureType_EnumeratedImageSizes &e) {
    NSMutableArray *a = [NSMutableArray new];
    for (auto &s : e.sizes) [a addObject:[[MLImageSize alloc] initWithWide:(NSInteger)s.width high:(NSInteger)s.height]];
    return a;
}
static NSRange rangeOf(const spec::SizeRange *r) {
    if (!r) return NSMakeRange(0, INT64_MAX);
    if (r->upperBound < 0) return NSMakeRange(r->lowerBound, (NSUInteger)INT64_MAX - r->lowerBound + 1);
    return NSMakeRange(r->lowerBound, (NSUInteger)r->upperBound < r->lowerBound ? 0 : (NSUInteger)r->upperBound - r->lowerBound + 1);
}
static MLImageConstraint *imageOf(const spec::ImageFeatureType &t) {
    OSType format = t.colorSpace == 10 ? kCVPixelFormatType_OneComponent8 : t.colorSpace == 40 ? kCVPixelFormatType_OneComponent16Half : kCVPixelFormatType_32BGRA;
    MLImageSizeConstraint *c;
    if (t.imageSizeRange) {
        c = [[MLImageSizeConstraint alloc] initWithType:MLImageSizeConstraintTypeRange wide:rangeOf(t.imageSizeRange->widthRange.get())
                                                   high:rangeOf(t.imageSizeRange->heightRange.get()) sizes:@[]];
    } else {
        NSArray<MLImageSize *> *sizes = t.enumeratedSizes ? sizesOf(*t.enumeratedSizes) : @[[[MLImageSize alloc] initWithWide:t.width high:t.height]];
        NSInteger w0 = t.width, w1 = t.width, h0 = t.height, h1 = t.height;
        for (MLImageSize *s in sizes) {
            w0 = MIN(w0, s.pixelsWide);
            w1 = MAX(w1, s.pixelsWide);
            h0 = MIN(h0, s.pixelsHigh);
            h1 = MAX(h1, s.pixelsHigh);
        }
        c = [[MLImageSizeConstraint alloc] initWithType:MLImageSizeConstraintTypeEnumerated wide:NSMakeRange((NSUInteger)w0, (NSUInteger)(w1 - w0 + 1))
                                                   high:NSMakeRange((NSUInteger)h0, (NSUInteger)(h1 - h0 + 1)) sizes:sizes];
    }
    return [[MLImageConstraint alloc] initWithWide:t.width high:t.height format:format size:c];
}
static MLMultiArrayConstraint *arrayOf(const spec::ArrayFeatureType &t) {
    NSMutableArray *ranges = [NSMutableArray new], *shapes = [NSMutableArray new];
    MLMultiArrayShapeConstraintType type = MLMultiArrayShapeConstraintTypeEnumerated;
    if (t.shapeRange) {
        type = MLMultiArrayShapeConstraintTypeRange;
        for (auto &r : t.shapeRange->sizeRanges) [ranges addObject:[NSValue valueWithRange:rangeOf(&r)]];
    } else {
        for (auto d : t.shape) [ranges addObject:[NSValue valueWithRange:NSMakeRange((NSUInteger)d, 1)]];
        if (t.enumeratedShapes) for (auto &s : t.enumeratedShapes->shapes) [shapes addObject:FCMShape(s.shape)];
        else [shapes addObject:FCMShape(t.shape)];
    }
    if (!t.shape.size() && !t.shapeRange && !t.enumeratedShapes) type = MLMultiArrayShapeConstraintTypeUnspecified;
    return [[MLMultiArrayConstraint alloc] initWithShape:FCMShape(t.shape) type:(MLMultiArrayDataType)t.dataType
                                              constraint:[[MLMultiArrayShapeConstraint alloc] initWithType:type ranges:ranges shapes:shapes]];
}
static MLFeatureDescription *describe(const spec::FeatureDescription &d) {
    static const spec::FeatureType none;
    auto &t = d.type ? *d.type : none;
    id constraint;
    if (t.imageType) constraint = imageOf(*t.imageType);
    else if (t.multiArrayType) constraint = arrayOf(*t.multiArrayType);
    else if (t.dictionaryType) constraint = [[MLDictionaryConstraint alloc] initWithKeyType:t.dictionaryType->stringKeyType ? MLFeatureTypeString : MLFeatureTypeInt64];
    else if (t.sequenceType) {
        MLFeatureType element = t.sequenceType->stringType ? MLFeatureTypeString : MLFeatureTypeInt64;
        constraint = [[MLSequenceConstraint alloc] initWithDescription:[[MLFeatureDescription alloc] initWithName:@"values" type:element optional:NO constraint:nil]
                                                                 range:rangeOf(t.sequenceType->sizeRange.get())];
    } else if (t.stateType) {
        static const spec::ArrayFeatureType empty;
        auto &a = t.stateType->arrayType ? *t.stateType->arrayType : empty;
        constraint = [[MLStateConstraint alloc] initWithShape:FCMShape(a.shape) type:(MLMultiArrayDataType)a.dataType];
    }
    return [[MLFeatureDescription alloc] initWithName:FCMString(d.name) type:(MLFeatureType)t.Type_case optional:t.isOptional constraint:constraint];
}
static NSDictionary *describe(const std::vector<spec::FeatureDescription> &list) {
    NSMutableDictionary *d = [NSMutableDictionary new];
    for (auto &f : list) d[FCMString(f.name)] = describe(f);
    return d;
}

MLModelDescription *FCMDescribe(const FCMFile &file, NSString *function, NSError **error) {
    static const spec::ModelDescription none;
    auto &d = file.model->description ? *file.model->description : none;
    auto *in = &d.input, *out = &d.output, *state = &d.state;
    std::string label = d.predictedFeatureName, probabilities = d.predictedProbabilitiesName;
    std::string name = function ? function.UTF8String : d.defaultFunctionName;
    if (!d.functions.empty()) {
        in = nullptr;
        for (auto &f : d.functions) if (f.name == name) {
            in = &f.input;
            out = &f.output;
            state = &f.state;
            label = f.predictedFeatureName;
            probabilities = f.predictedProbabilitiesName;
        }
        if (!in) return FCMFail(error, MLModelErrorGeneric, @"The model has no function named '%s'.", name.c_str());
    } else if (function && ![function isEqual:@"main"]) return FCMFail(error, MLModelErrorGeneric, @"The model has no function named '%@'.", function);
    static const spec::Metadata plain;
    auto &m = d.metadata ? *d.metadata : plain;
    NSMutableDictionary *user = [NSMutableDictionary new];
    for (auto &[k, v] : m.userDefined) user[FCMString(k)] = FCMString(v);
    NSDictionary *metadata = @{MLModelDescriptionKey: FCMString(m.shortDescription), MLModelVersionStringKey: FCMString(m.versionString),
                               MLModelAuthorKey: FCMString(m.author), MLModelLicenseKey: FCMString(m.license), MLModelCreatorDefinedKey: user};
    NSArray *classes;
    if (!label.empty()) try {
        classes = FCMLabels(file.classes());
    } catch (const std::exception &e) {
        return FCMFail(error, MLModelErrorIO, @"%s", e.what());
    }
    return [[MLModelDescription alloc] initWithInputs:describe(*in) outputs:describe(*out) states:describe(*state) training:describe(d.trainingInput)
                                                label:label.empty() ? nil : FCMString(label) probabilities:probabilities.empty() ? nil : FCMString(probabilities)
                                              classes:classes metadata:metadata updatable:file.model->isUpdatable function:function];
}

// Compiling: Finch's compiled form is the model as it is, after Apple's kind of header, with
// its weights next to it.
static NSURL *package(NSURL *url, NSMutableArray<NSURL *> *others, NSError **error) {
    NSURL *manifest = [url URLByAppendingPathComponent:@"Manifest.json"];
    NSData *data = [NSData dataWithContentsOfURL:manifest];
    if (!data) return FCMFail(error, MLModelErrorIO, @"Failed to read model package at %@. Error: A valid manifest does not exist at path: %@", url, manifest.path);
    NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    NSDictionary *items = [json isKindOfClass:NSDictionary.class] ? json[@"itemInfoEntries"] : nil;
    NSString *root = [json isKindOfClass:NSDictionary.class] ? json[@"rootModelIdentifier"] : nil;
    NSURL *model;
    if ([items isKindOfClass:NSDictionary.class] && [root isKindOfClass:NSString.class]) for (NSString *key in items) {
        NSDictionary *item = items[key];
        NSString *path = [item isKindOfClass:NSDictionary.class] ? item[@"path"] : nil;
        if (![path isKindOfClass:NSString.class] || path.absolutePath || [path.pathComponents containsObject:@".."])
            return FCMFail(error, MLModelErrorIO, @"Failed to read model package at %@. Error: An item has no valid path.", url);
        NSURL *file = [[url URLByAppendingPathComponent:@"Data"] URLByAppendingPathComponent:path];
        if ([key isEqual:root]) model = file; else [others addObject:file];
    }
    return model ?: FCMFail(error, MLModelErrorIO, @"Failed to read model package at %@. Error: The manifest names no model.", url);
}

NSURL *FCMCompile(NSURL *url, NSError **error) {
    NSFileManager *files = NSFileManager.defaultManager;
    BOOL folder = NO;
    if (!url.isFileURL || ![files fileExistsAtPath:url.path isDirectory:&folder]) return FCMFail(error, MLModelErrorIO, @"Model does not exist at %@", url);
    NSMutableArray<NSURL *> *others = [NSMutableArray new];
    NSURL *model = folder ? package(url, others, error) : url;
    if (!model) return nil;
    NSError *failed;
    NSData *data = [NSData dataWithContentsOfURL:model options:NSDataReadingMappedIfSafe error:&failed];
    if (!data) return FCMFail(error, MLModelErrorIO, @"Failed to read the model at %@. %@", model, failed.localizedDescription);
    FCMFile f;
    if (data.length) try {
        parseModel(f, {static_cast<const uint8_t *>(data.bytes), data.length});
    } catch (const std::exception &e) {
        if (error) *error = [NSError errorWithDomain:@"com.apple.mlassetio" code:1 userInfo:@{
            NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Failed to parse the model specification. Error: %s", e.what()]}];
        return nil;
    }
    if (!f.model || f.model->specificationVersion < 1)
        return FCMFail(error, MLModelErrorIO, @"compiler error: Error reading protobuf spec. validator error: Model specification version field missing or corrupt.");
    if (!f.model->Type_case) return FCMFail(error, MLModelErrorIO, @"compiler error: Error reading protobuf spec. validator error: Model did not specify a valid model-parameter type.");

    NSMutableData *out = [NSMutableData dataWithLength:kModel];
    char *header = (char *)out.mutableBytes;
    uint32_t numbers[] = {(uint32_t)f.model->Type_case, (uint32_t)f.model->specificationVersion};
    uint64_t length = 4;
    memcpy(header, numbers, sizeof numbers);
    memcpy(header + kKind, &length, 8);
    memcpy(header + kKind + 8, "spec", 4);
    memcpy(header + kKind + 12, &numbers[1], 4);
    [out appendData:data];

    NSString *name = url.lastPathComponent.stringByDeletingPathExtension;
    NSURL *temporary = [NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES];
    NSURL *(^place)(NSString *) = ^(NSString *n) { return [temporary URLByAppendingPathComponent:[n stringByAppendingPathExtension:@"mlmodelc"] isDirectory:NO]; };
    NSURL *result = place(name);
    if (![files createDirectoryAtURL:result withIntermediateDirectories:NO attributes:nil error:NULL]) {
        result = place([NSString stringWithFormat:@"%@_%@", name, NSUUID.UUID.UUIDString]);
        if (![files createDirectoryAtURL:result withIntermediateDirectories:YES attributes:nil error:&failed])
            return FCMFail(error, MLModelErrorIO, @"Failed to create the compiled model. %@", failed.localizedDescription);
    }
    BOOL ok = [out writeToURL:[result URLByAppendingPathComponent:@"coremldata.bin"] options:0 error:&failed];
    for (NSURL *other in others) ok = ok && [files copyItemAtURL:other toURL:[result URLByAppendingPathComponent:other.lastPathComponent] error:&failed];
    if (ok) return result;
    [files removeItemAtURL:result error:NULL];
    return FCMFail(error, MLModelErrorIO, @"Failed to write the compiled model. %@", failed.localizedDescription);
}
