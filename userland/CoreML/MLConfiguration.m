// SPDX-License-Identifier: MIT OR Apache-2.0
// Constants, keys, options and devices.
#import "CoreMLInternal.h"
#import <Metal/Metal.h>

NSString *const MLModelErrorDomain = @"com.apple.CoreML";
MLModelMetadataKey const MLModelDescriptionKey = @"MLModelDescriptionKey";
MLModelMetadataKey const MLModelVersionStringKey = @"MLModelVersionStringKey";
MLModelMetadataKey const MLModelAuthorKey = @"MLModelAuthorKey";
MLModelMetadataKey const MLModelLicenseKey = @"MLModelLicenseKey";
MLModelMetadataKey const MLModelCreatorDefinedKey = @"MLModelCreatorDefinedKey";

@implementation MLKey
@synthesize name = _name, scope = _scope;
- (instancetype)initWithName:(NSString *)name scope:(NSString *)scope {
    if ((self = [super init])) {
        _name = [name copy];
        _scope = [scope copy];
    }
    return self;
}
- (id)copyWithZone:(NSZone *)zone { return [[self.class allocWithZone:zone] initWithName:_name scope:_scope]; }
- (BOOL)isEqual:(id)object {
    if (self == object) return YES;
    if (![object isMemberOfClass:self.class]) return NO;
    MLKey *k = object;
    return (_name == k->_name || [_name isEqual:k->_name]) && (_scope == k->_scope || [_scope isEqual:k->_scope]);
}
- (NSUInteger)hash { return _name.hash ^ _scope.hash; }
- (NSString *)description { return _scope ? [NSString stringWithFormat:@"%@.%@", _scope, _name] : [NSString stringWithFormat:@"%@", _name]; }
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeObject:_name forKey:@"MLKeyName"];
    [coder encodeObject:_scope forKey:@"MLKeyScope"];
}
- (instancetype)initWithCoder:(NSCoder *)coder {
    NSString *name = [coder decodeObjectOfClass:NSString.class forKey:@"MLKeyName"];
    return name ? [self initWithName:name scope:[coder decodeObjectOfClass:NSString.class forKey:@"MLKeyScope"]] : nil;
}
@end

#define KEY(x) + (instancetype)x { return [[self alloc] initWithName:@#x scope:nil]; }
@implementation MLMetricKey
KEY(lossValue) KEY(epochIndex) KEY(miniBatchIndex)
@end
@implementation MLParameterKey
KEY(learningRate) KEY(momentum) KEY(miniBatchSize) KEY(beta1) KEY(beta2) KEY(eps) KEY(epochs) KEY(shuffle) KEY(seed) KEY(numberOfNeighbors)
KEY(linkedModelFileName) KEY(linkedModelSearchPath) KEY(weights) KEY(biases)
- (MLParameterKey *)scopedTo:(NSString *)scope {
    return [[MLParameterKey alloc] initWithName:self.name scope:self.scope ? [NSString stringWithFormat:@"%@.%@", self.scope, scope] : scope];
}
@end

@implementation MLPredictionOptions
@synthesize usesCPUOnly = _usesCPUOnly, outputBackings = _outputBackings;
- (instancetype)init {
    if ((self = [super init])) _outputBackings = @{};
    return self;
}
@end

@implementation MLOptimizationHints
@synthesize reshapeFrequency = _reshapeFrequency, specializationStrategy = _specializationStrategy;
- (id)copyWithZone:(NSZone *)zone {
    MLOptimizationHints *h = [[MLOptimizationHints allocWithZone:zone] init];
    h.reshapeFrequency = _reshapeFrequency;
    h.specializationStrategy = _specializationStrategy;
    return h;
}
- (BOOL)isEqual:(id)object {
    if (![object isKindOfClass:MLOptimizationHints.class]) return NO;
    MLOptimizationHints *h = object;
    return h->_reshapeFrequency == _reshapeFrequency && h->_specializationStrategy == _specializationStrategy;
}
- (NSUInteger)hash { return (NSUInteger)(_reshapeFrequency * 2 + _specializationStrategy); }
- (NSString *)description {
    return [NSString stringWithFormat:@"MLOptimizationHints:\n  reshapeFrequency %@\n  hotHandDuration 1.00 seconds\n  specializationStrategy %@ ",
            _reshapeFrequency ? @"Infrequent" : @"Frequent", _specializationStrategy ? @"FastPrediction" : @"Default"];
}
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeInteger:_reshapeFrequency forKey:@"reshapeFrequency"];
    [coder encodeInteger:_specializationStrategy forKey:@"specializationStrategy"];
}
- (instancetype)initWithCoder:(NSCoder *)coder {
    if ((self = [super init])) {
        _reshapeFrequency = [coder decodeIntegerForKey:@"reshapeFrequency"];
        _specializationStrategy = [coder decodeIntegerForKey:@"specializationStrategy"];
    }
    return self;
}
@end

@implementation MLModelConfiguration {
    _Atomic BOOL _lowPrecision;
    NSDictionary *_parameters;
    id<MTLDevice> _device;
    NSString *_functionName;
}
@synthesize modelDisplayName = _modelDisplayName, computeUnits = _computeUnits, optimizationHints = _optimizationHints;
- (BOOL)allowLowPrecisionAccumulationOnGPU { return _lowPrecision; }
- (void)setAllowLowPrecisionAccumulationOnGPU:(BOOL)allow { _lowPrecision = allow; }
- (NSDictionary<MLParameterKey *, id> *)parameters { return _parameters; }
- (void)setParameters:(NSDictionary<MLParameterKey *, id> *)parameters { _parameters = [parameters copy]; }
- (id<MTLDevice>)preferredMetalDevice { return _device; }
- (void)setPreferredMetalDevice:(id<MTLDevice>)device { _device = device; }
- (NSString *)functionName { return _functionName; }
- (void)setFunctionName:(NSString *)name { _functionName = [name copy]; }
- (instancetype)init {
    if ((self = [super init])) {
        _computeUnits = MLComputeUnitsAll;
        _optimizationHints = [MLOptimizationHints new];
    }
    return self;
}
- (id)copyWithZone:(NSZone *)zone {
    MLModelConfiguration *c = [[MLModelConfiguration allocWithZone:zone] init];
    c.modelDisplayName = self.modelDisplayName;
    c.computeUnits = self.computeUnits;
    c.optimizationHints = _optimizationHints;
    c.parameters = _parameters;
    c.allowLowPrecisionAccumulationOnGPU = self.allowLowPrecisionAccumulationOnGPU;
    c.preferredMetalDevice = _device;
    c.functionName = _functionName;
    return c;
}
- (BOOL)isEqual:(id)object {
    if (self == object) return YES;
    if (![object isKindOfClass:MLModelConfiguration.class]) return NO;
    MLModelConfiguration *c = object;
    BOOL (^same)(id, id) = ^BOOL(id a, id b) { return a == b || [a isEqual:b]; };
    return c.computeUnits == self.computeUnits && c.allowLowPrecisionAccumulationOnGPU == self.allowLowPrecisionAccumulationOnGPU
        && same(c.modelDisplayName, self.modelDisplayName) && same(c->_optimizationHints, _optimizationHints) && same(c->_parameters, _parameters)
        && same(c->_device, _device) && same(c->_functionName, _functionName);
}
- (NSString *)description {
    static NSString *const units[] = {@"CPU Only", @"CPU and GPU", @"All", @"CPU and NeuralEngine"};
    MLComputeUnits u = self.computeUnits;
    return [NSString stringWithFormat:@"\ncomputeUnits: %@,\nallowLowPrecisionAccumulationOnGPU: %@,\npreferredMetalDevice: %@,\nparameters: %@,\nfunctionName: %@,\noptimizationHints: %@",
            u >= 0 && u <= 3 ? units[u] : @(u).description, self.allowLowPrecisionAccumulationOnGPU ? @"YES" : @"NO", _device, _parameters, _functionName, _optimizationHints];
}
- (NSUInteger)hash { return (NSUInteger)self.computeUnits ^ self.modelDisplayName.hash ^ _functionName.hash ^ _parameters.count; }
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeObject:self.modelDisplayName forKey:@"modelName"];
    [coder encodeInteger:self.computeUnits forKey:@"computeUnits"];
    [coder encodeObject:_optimizationHints forKey:@"optimizationHints"];
    [coder encodeObject:_parameters forKey:@"parameters"];
    [coder encodeBool:self.allowLowPrecisionAccumulationOnGPU forKey:@"allowLowPrecisionAccumulationOnGPU"];
    [coder encodeObject:_functionName forKey:@"functionName"];
}
- (instancetype)initWithCoder:(NSCoder *)coder {
    if (!(self = [self init])) return nil;
    _modelDisplayName = [coder decodeObjectOfClass:NSString.class forKey:@"modelName"];
    _computeUnits = [coder decodeIntegerForKey:@"computeUnits"];
    _optimizationHints = [coder decodeObjectOfClass:MLOptimizationHints.class forKey:@"optimizationHints"];
    _parameters = [coder decodeObjectOfClasses:[NSSet setWithObjects:NSDictionary.class, MLParameterKey.class, NSNumber.class, NSString.class, NSURL.class, nil]
                                        forKey:@"parameters"];
    if (_parameters && ![_parameters isKindOfClass:NSDictionary.class]) return nil;
    _lowPrecision = [coder decodeBoolForKey:@"allowLowPrecisionAccumulationOnGPU"];
    _functionName = [coder decodeObjectOfClass:NSString.class forKey:@"functionName"];
    return self;
}
@end

// Finch's Core ML computes on the CPU only, and says so.
@implementation MLCPUComputeDevice
- (instancetype)initDevice { return [super init]; }
- (BOOL)isEqual:(id)object { return [object isKindOfClass:MLCPUComputeDevice.class]; }
- (NSUInteger)hash { return 1; }
@end
@implementation MLGPUComputeDevice
@synthesize metalDevice = _metalDevice;
@end
@implementation MLNeuralEngineComputeDevice
@synthesize totalCoreCount = _totalCoreCount;
@end

id<MLComputeDeviceProtocol> FCMCPUDevice(void) {
    static MLCPUComputeDevice *device;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ device = [[MLCPUComputeDevice alloc] initDevice]; });
    return device;
}
NSArray<id<MLComputeDeviceProtocol>> *MLAllComputeDevices(void) { return @[FCMCPUDevice()]; }
