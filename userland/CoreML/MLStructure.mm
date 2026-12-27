// SPDX-License-Identifier: MIT OR Apache-2.0
// What models are made of, and where it runs.
#import "ModelFile.h"
#include "engine/layers.h"

using namespace cm;

// Everything here is made by this file only
#define MAKE(name) @interface name () - (instancetype)fcm_init; @end
MAKE(MLModelStructure) MAKE(MLModelStructureNeuralNetwork) MAKE(MLModelStructureNeuralNetworkLayer) MAKE(MLModelStructurePipeline) MAKE(MLModelStructureProgram)
MAKE(MLModelStructureProgramArgument) MAKE(MLModelStructureProgramBinding) MAKE(MLModelStructureProgramBlock) MAKE(MLModelStructureProgramFunction)
MAKE(MLModelStructureProgramNamedValueType) MAKE(MLModelStructureProgramOperation) MAKE(MLModelStructureProgramValue) MAKE(MLModelStructureProgramValueType)
MAKE(MLComputePlan) MAKE(MLComputePlanDeviceUsage)
#undef MAKE
#define INIT - (instancetype)fcm_init { return [super init]; }

@implementation MLModelStructureNeuralNetworkLayer {
@public
    NSString *_name, *_type;
    NSArray<NSString *> *_inputNames, *_outputNames;
}
@synthesize name = _name, type = _type, inputNames = _inputNames, outputNames = _outputNames;
INIT
@end
@implementation MLModelStructureNeuralNetwork {
@public
    NSArray<MLModelStructureNeuralNetworkLayer *> *_layers;
}
@synthesize layers = _layers;
INIT
@end
@implementation MLModelStructurePipeline {
@public
    NSArray<NSString *> *_subModelNames;
    NSArray<MLModelStructure *> *_subModels;
}
@synthesize subModelNames = _subModelNames, subModels = _subModels;
INIT
@end
@implementation MLModelStructureProgramValueType {
@public
    NSString *_text;
}
INIT
- (NSString *)description { return _text; }
@end
@implementation MLModelStructureProgramNamedValueType {
@public
    NSString *_name;
    MLModelStructureProgramValueType *_type;
}
@synthesize name = _name, type = _type;
INIT
@end
@implementation MLModelStructureProgramValue
INIT
@end
@implementation MLModelStructureProgramBinding {
@public
    NSString *_name;
    MLModelStructureProgramValue *_value;
}
@synthesize name = _name, value = _value;
INIT
@end
@implementation MLModelStructureProgramArgument {
@public
    NSArray<MLModelStructureProgramBinding *> *_bindings;
}
@synthesize bindings = _bindings;
INIT
@end
@implementation MLModelStructureProgramOperation {
@public
    NSString *_operatorName;
    NSDictionary<NSString *, MLModelStructureProgramArgument *> *_inputs;
    NSArray<MLModelStructureProgramNamedValueType *> *_outputs;
    NSArray<MLModelStructureProgramBlock *> *_blocks;
}
@synthesize operatorName = _operatorName, inputs = _inputs, outputs = _outputs, blocks = _blocks;
INIT
@end
@implementation MLModelStructureProgramBlock {
@public
    NSArray<MLModelStructureProgramNamedValueType *> *_inputs;
    NSArray<NSString *> *_outputNames;
    NSArray<MLModelStructureProgramOperation *> *_operations;
}
@synthesize inputs = _inputs, outputNames = _outputNames, operations = _operations;
INIT
@end
@implementation MLModelStructureProgramFunction {
@public
    NSArray<MLModelStructureProgramNamedValueType *> *_inputs;
    MLModelStructureProgramBlock *_block;
}
@synthesize inputs = _inputs, block = _block;
INIT
@end
@implementation MLModelStructureProgram {
@public
    NSDictionary<NSString *, MLModelStructureProgramFunction *> *_functions;
}
@synthesize functions = _functions;
INIT
@end

static NSArray<NSString *> *strings(const std::vector<std::string> &v) {
    NSMutableArray *a = [NSMutableArray new];
    for (auto &s : v) [a addObject:FCMString(s)];
    return a;
}
static NSArray *named(const std::vector<mil::NamedType> &v) {
    NSMutableArray *a = [NSMutableArray new];
    for (auto &n : v) {
        auto *t = [[MLModelStructureProgramNamedValueType alloc] fcm_init];
        t->_name = FCMString(n.name);
        t->_type = [[MLModelStructureProgramValueType alloc] fcm_init];
        t->_type->_text = FCMString(n.type.describe());
        [a addObject:t];
    }
    return a;
}
// An operation is named with the operation set that last defined it, among those the program may
// use: ios17.add in a program for ios17, but only pad, which is as ios15 had it.
static NSString *operatorName(const std::string &type, const std::string &opset) {
    static const struct { std::vector<int> sets; std::string names; } defined[] = {
        {{16, 17, 18}, " abs acos add asin atan atanh batch_norm cast ceil clamped_relu clip conv conv_transpose cos cosh crop_resize elu equal "
         "exp exp2 floor floor_div greater greater_equal gru instance_norm inverse l2_norm layer_norm leaky_relu less less_equal "
         "linear linear_activation local_response_norm log logical_and logical_not logical_or logical_xor lstm matmul maximum "
         "minimum mod mul non_maximum_suppression not_equal pow prelu real_div resample reshape rnn round rsqrt scaled_tanh "
         "sigmoid_hard sign sin sinh softplus_parametric sqrt square sub tan tanh threshold thresholded_relu "},
        {{16, 18}, " affine avg_pool constexpr_lut_to_dense constexpr_sparse_to_dense erf gelu l2_pool max_pool relu relu6 sigmoid silu "
         "softmax softplus softsign "},
        {{17, 18}, " concat dequantize expand_dims gather gather_along_axis gather_nd quantize reduce_argmax reduce_argmin resize reverse "
         "reverse_sequence scatter scatter_along_axis scatter_nd slice_by_index slice_by_size sliding_windows squeeze topk "
         "transpose "},
        {{16}, " constexpr_affine_dequantize cumsum einsum fill_like pixel_unshuffle reduce_l1_norm reduce_l2_norm reduce_log_sum "
         "reduce_log_sum_exp reduce_max reduce_mean reduce_min reduce_prod reduce_sum reduce_sum_square resize_bilinear "
         "upsample_bilinear "},
        {{18}, " constexpr_blockwise_shift_scale read_state scaled_dot_product_attention slice_update write_state "},
    };
    int most = opset == "CoreML5" || opset == "ios15" ? 15 : opset == "CoreML6" || opset == "ios16" ? 16 : opset == "CoreML7" || opset == "ios17" ? 17 : 18;
    for (auto &d : defined) {
        if (d.names.find(" " + type + " ") == std::string::npos) continue;
        int last = 0;
        for (int s : d.sets) if (s <= most) last = s;
        if (last) return [NSString stringWithFormat:@"ios%d.%s", last, type.c_str()];
    }
    return FCMString(type);
}
static MLModelStructureProgramBlock *blockOf(const mil::Block &b, const std::string &opset) {
    auto *block = [[MLModelStructureProgramBlock alloc] fcm_init];
    block->_inputs = named(b.inputs);
    block->_outputNames = strings(b.outputs);
    NSMutableArray *operations = [NSMutableArray new];
    for (auto &o : b.operations) {
        auto *op = [[MLModelStructureProgramOperation alloc] fcm_init];
        op->_operatorName = operatorName(o.type, opset);
        op->_outputs = named(o.outputs);
        NSMutableDictionary *inputs = [NSMutableDictionary new];
        for (auto &[name, list] : o.inputs) {
            NSMutableArray *bindings = [NSMutableArray new];
            for (auto &from : list) {
                auto *binding = [[MLModelStructureProgramBinding alloc] fcm_init];
                if (from.value) binding->_value = [[MLModelStructureProgramValue alloc] fcm_init]; else binding->_name = FCMString(from.name);
                [bindings addObject:binding];
            }
            auto *argument = [[MLModelStructureProgramArgument alloc] fcm_init];
            argument->_bindings = bindings;
            inputs[FCMString(name)] = argument;
        }
        op->_inputs = inputs;
        NSMutableArray *blocks = [NSMutableArray new];
        for (auto &inner : o.blocks) [blocks addObject:blockOf(inner, opset)];
        op->_blocks = blocks;
        [operations addObject:op];
    }
    block->_operations = operations;
    return block;
}

// What Apple's compiler calls the layer it makes of one (or the most telling, where it makes several;
// here every layer is one)
static NSString *layerType(const spec::NeuralNetworkLayer &l, const std::string &kind) {
    static const std::map<std::string, const char *> names = {
        {"activation", "activation"}, {"gelu", "activation"}, {"Erf", "activation"}, {"argSort", "argsort"}, {"batchedMatmul", "batch_matmul"},
        {"broadcastToLike", "broadcast"}, {"broadcastToStatic", "broadcast"}, {"broadcastToDynamic", "broadcast"}, {"convolution3d", "conv3d"},
        {"resizeBilinear", "crop_and_resize"}, {"cropResize", "crop_and_resize"}, {"unary", "elementwise"}, {"average", "elementwise"},
        {"add", "elementwise"}, {"addBroadcastable", "elementwise"}, {"multiply", "elementwise"}, {"multiplyBroadcastable", "elementwise"},
        {"max", "elementwise"}, {"maxBroadcastable", "elementwise"}, {"min", "elementwise"}, {"minBroadcastable", "elementwise"}, {"dot", "elementwise"},
        {"bias", "elementwise"}, {"scale", "elementwise"}, {"clip", "elementwise"}, {"Acos", "elementwise"}, {"acosh", "elementwise"},
        {"Asin", "elementwise"}, {"asinh", "elementwise"}, {"Atan", "elementwise"}, {"Atanh", "elementwise"}, {"Ceil", "elementwise"}, {"Cos", "elementwise"},
        {"Cosh", "elementwise"}, {"divideBroadcastable", "elementwise"}, {"equal", "elementwise"}, {"notEqual", "elementwise"}, {"lessThan", "elementwise"},
        {"lessEqual", "elementwise"}, {"greaterThan", "elementwise"}, {"greaterEqual", "elementwise"}, {"Exp2", "elementwise"}, {"Floor", "elementwise"},
        {"floorDivBroadcastable", "elementwise"}, {"logicalAnd", "elementwise"}, {"logicalOr", "elementwise"}, {"logicalXor", "elementwise"},
        {"logicalNot", "elementwise"}, {"modBroadcastable", "elementwise"}, {"powBroadcastable", "elementwise"}, {"subtractBroadcastable", "elementwise"},
        {"Round", "elementwise"}, {"Sign", "elementwise"}, {"Sin", "elementwise"}, {"Sinh", "elementwise"}, {"Tan", "elementwise"}, {"Tanh", "elementwise"},
        {"whereBroadcastable", "elementwise"}, {"clampedReLU", "elementwise"}, {"expandDims", "expand_dims"}, {"fillLike", "fill"}, {"fillStatic", "fill"},
        {"fillDynamic", "fill"}, {"flattenTo2D", "flatten"}, {"gather", "gather_nd"}, {"gatherAlongAxis", "gather_nd"}, {"gatherND", "gather_nd"},
        {"concatND", "general_concat"}, {"padding", "general_padding"}, {"constantPad", "general_padding"}, {"reverse", "general_slice"},
        {"sliceDynamic", "general_slice"}, {"sliceStatic", "general_slice"}, {"GetShape", "get_shape"}, {"innerProduct", "inner_product"},
        {"embedding", "inner_product"}, {"embeddingND", "inner_product"}, {"l2normalize", "l2_normalize"}, {"mvn", "l2_normalize"}, {"cumSum", "cumsum"},
        {"loadConstant", "load_constant"}, {"loadConstantND", "load_constant"}, {"matrixBandPart", "matrix_band_part"},
        {"lowerTriangular", "matrix_band_part"}, {"upperTriangular", "matrix_band_part"}, {"NonMaximumSuppression", "non_maximum_suppression"},
        {"WhereNonZero", "nonzero"}, {"oneHot", "one_hot"}, {"pooling", "pool"}, {"pooling3d", "pool3d"}, {"globalPooling3d", "pool3d"},
        {"rangeStatic", "range"}, {"rangeDynamic", "range"}, {"reduceL1", "reduce"}, {"reduceL2", "reduce"}, {"reduceMax", "reduce"}, {"reduceMin", "reduce"},
        {"reduceSum", "reduce"}, {"reduceProd", "reduce"}, {"reduceMean", "reduce"}, {"reduceLogSum", "reduce"}, {"reduceSumSquare", "reduce"},
        {"reduceLogSumExp", "reduce"}, {"layerNormalization", "reduce"}, {"rankPreservingReshape", "reshape"}, {"reshapeDynamic", "reshape"},
        {"reshapeLike", "reshape"}, {"reshapeStatic", "reshape"}, {"reverseSeq", "reverse_seq"}, {"simpleRecurrent", "rnn_arch"}, {"gru", "rnn_arch"},
        {"uniDirectionalLSTM", "rnn_arch"}, {"biDirectionalLSTM", "rnn_arch"}, {"scatter", "scatter_nd"}, {"scatterAlongAxis", "scatter_nd"},
        {"scatterND", "scatter_nd"}, {"sequenceRepeat", "sequence_repeat"}, {"sliceBySize", "slice"}, {"slidingWindows", "sliding_windows"},
        {"softmaxND", "softmax_nd"}, {"reorganizeData", "space_to_depth"}, {"splitND", "split_nd"}, {"stack", "stack_nd"}, {"argMax", "topk"},
        {"argMin", "topk"}, {"topK", "topk"}, {"permute", "transpose"},
    };
    if (l.convolution && l.convolution->isDeconvolution) return @"deconvolution";
    if (l.concat && l.concat->sequenceConcat) return @"sequence_concat";
    auto n = names.find(kind);
    return n == names.end() ? FCMString(kind) : @(n->second);
}

@implementation MLModelStructure
@synthesize neuralNetwork = _neuralNetwork, program = _program, pipeline = _pipeline;
INIT
- (void)fcm_program:(const mil::Program &)program {
    NSMutableDictionary *functions = [NSMutableDictionary new];
    for (auto &[name, f] : program.functions) {
        auto *function = [[MLModelStructureProgramFunction alloc] fcm_init];
        // (in the order of their names)
        function->_inputs = [named(f.inputs) sortedArrayUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES]]];
        function->_block = blockOf(f.block, f.opset);
        functions[FCMString(name)] = function;
    }
    _program = [[MLModelStructureProgram alloc] fcm_init];
    _program->_functions = functions;
}
- (void)fcm_layers:(const std::vector<spec::NeuralNetworkLayer> &)layers {
    NSMutableArray *a = [NSMutableArray new];
    auto kinds = translate(layers, {}, {}, {}).layers;
    for (size_t i = 0; i < layers.size(); i++) {
        auto *l = [[MLModelStructureNeuralNetworkLayer alloc] fcm_init];
        l->_name = FCMString(layers[i].name);
        l->_type = layerType(layers[i], kinds[i]);
        l->_inputNames = strings(layers[i].input);
        l->_outputNames = strings(layers[i].output);
        [a addObject:l];
    }
    _neuralNetwork = [[MLModelStructureNeuralNetwork alloc] fcm_init];
    _neuralNetwork->_layers = a;
}
- (void)fcm_model:(const spec::Model &)m folder:(const std::string &)folder {
    if (m.neuralNetwork) [self fcm_layers:m.neuralNetwork->layers];
    if (m.neuralNetworkClassifier) [self fcm_layers:m.neuralNetworkClassifier->layers];
    if (m.neuralNetworkRegressor) [self fcm_layers:m.neuralNetworkRegressor->layers];
    if (m.mlProgram) {
        mil::Blobs blobs(folder);
        [self fcm_program:*mil::fromSpec(*m.mlProgram, blobs)];
    }
    auto *p = m.pipeline ? m.pipeline.get() : m.pipelineClassifier ? m.pipelineClassifier->pipeline.get() : m.pipelineRegressor ? m.pipelineRegressor->pipeline.get() : nullptr;
    if (!p) return;
    NSMutableArray *models = [NSMutableArray new];
    for (auto &inner : p->models) {
        MLModelStructure *s = [[MLModelStructure alloc] fcm_init];
        [s fcm_model:inner folder:folder];
        [models addObject:s];
    }
    _pipeline = [[MLModelStructurePipeline alloc] fcm_init];
    _pipeline->_subModelNames = strings(p->names);
    _pipeline->_subModels = models;
}
+ (MLModelStructure *)fcm_structureOf:(FCMFileRef)file error:(NSError **)error {
    if (!file) return nil;
    try {
        MLModelStructure *s = [[MLModelStructure alloc] fcm_init];
        if (auto p = file->milProgram()) [s fcm_program:*p];
        else [s fcm_model:*file->model folder:file->folder];
        return s;
    } catch (const std::exception &e) {
        return FCMFail(error, MLModelErrorGeneric, @"Failed to read the model's structure: %s.", e.what());
    }
}
+ (void)loadContentsOfURL:(NSURL *)url completionHandler:(void (^)(MLModelStructure *, NSError *))handler {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error;
        MLModelStructure *s = [self fcm_structureOf:FCMOpen(url, &error) error:&error];
        handler(s, s ? nil : error);
    });
}
+ (void)loadModelAsset:(MLModelAsset *)asset completionHandler:(void (^)(MLModelStructure *, NSError *))handler {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error;
        MLModelStructure *s = [self fcm_structureOf:[asset fcm_file:&error] error:&error];
        handler(s, s ? nil : error);
    });
}
@end

@implementation MLComputePlanDeviceUsage
INIT
- (NSArray<id<MLComputeDeviceProtocol>> *)supportedComputeDevices { return @[FCMCPUDevice()]; }
- (id<MLComputeDeviceProtocol>)preferredComputeDevice { return FCMCPUDevice(); }
@end
@implementation MLComputePlanCost
@synthesize weight = _weight;
@end

@implementation MLComputePlan
@synthesize modelStructure = _modelStructure;
INIT
+ (void)fcm_load:(FCMFileRef (^)(NSError **))open handler:(void (^)(MLComputePlan *, NSError *))handler {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error;
        MLComputePlan *plan;
        MLModelStructure *s = [MLModelStructure fcm_structureOf:open(&error) error:&error];
        if (s) {
            plan = [[MLComputePlan alloc] fcm_init];
            plan->_modelStructure = s;
        }
        handler(plan, plan ? nil : error);
    });
}
+ (void)loadContentsOfURL:(NSURL *)url configuration:(MLModelConfiguration *)configuration completionHandler:(void (^)(MLComputePlan *, NSError *))handler {
    [self fcm_load:^(NSError **error) { return FCMOpen(url, error); } handler:handler];
}
+ (void)loadModelAsset:(MLModelAsset *)asset configuration:(MLModelConfiguration *)configuration completionHandler:(void (^)(MLComputePlan *, NSError *))handler {
    [self fcm_load:^(NSError **error) { return [asset fcm_file:error]; } handler:handler];
}
// Finch has no measure of what an operation costs, and none is an answer
- (MLComputePlanCost *)estimatedCostOfMLProgramOperation:(MLModelStructureProgramOperation *)operation { return nil; }
- (MLComputePlanDeviceUsage *)computeDeviceUsageForNeuralNetworkLayer:(MLModelStructureNeuralNetworkLayer *)layer { return [[MLComputePlanDeviceUsage alloc] fcm_init]; }
- (MLComputePlanDeviceUsage *)computeDeviceUsageForMLProgramOperation:(MLModelStructureProgramOperation *)operation {
    return [operation.operatorName isEqual:@"const"] ? nil : [[MLComputePlanDeviceUsage alloc] fcm_init];
}
@end
