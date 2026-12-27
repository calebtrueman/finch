// SPDX-License-Identifier: MIT OR Apache-2.0
#include "layers.h"
#include "spec.h"
#include <cmath>
#include <set>

namespace cm {

using mil::Binding;
using mil::Operation;
using T_ = Tensor;
using Ints = std::vector<int64_t>;

static mil::ValueRef value(T_ t) {
    auto v = std::make_shared<mil::Value>();
    v->type.kind = mil::Type::Tensor;
    v->type.dt = t.type;
    v->type.shape = t.shape;
    v->tensor = std::move(t);
    return v;
}

// A parameter: something by name, a constant, or several things
struct Param {
    std::vector<Binding> bindings;
    Param(const std::string &name) : bindings{{name, nullptr}} {}
    Param(const std::vector<std::string> &names) { for (auto &n : names) bindings.push_back({n, nullptr}); }
    Param(T_ t) : bindings{{"", value(std::move(t))}} {}
    Param(bool v) : Param(T_::scalar(static_cast<uint8_t>(v)).cast(DT::Bool)) {}
    Param(int v) : Param(T_::scalar(static_cast<int32_t>(v))) {}
    Param(int64_t v) : Param(T_::scalar(v)) {}
    Param(uint64_t v) : Param(T_::scalar(v)) {}
    Param(float v) : Param(T_::scalar(v)) {}
    Param(const Ints &v) : Param(T_::of<int64_t>({static_cast<int64_t>(v.size())}, v)) {}
    Param(const char *s) : Param(T_::strings({}, {s})) {}
};
using Params = std::vector<std::pair<std::string, Param>>;

static Ints ints(const std::vector<uint64_t> &v) {
    Ints out;
    for (auto i : v) {
        if (i > INT64_MAX) fail("a layer's parameter is out of range");
        out.push_back(static_cast<int64_t>(i));
    }
    return out;
}
template <class T> static Ints ints(const std::vector<T> &v) { return Ints(v.begin(), v.end()); }     // (booleans)
static Ints orElse(Ints v, Ints missing) { return v.empty() ? missing : v; }
static float orElse(float v, float missing) { return v == 0 ? missing : v; }

// A layer's numbers. perChannel: along which axis there are separate scales.
static T_ weights(const std::unique_ptr<spec::WeightParams> &w, Shape shape, size_t channelAxis = 0) {
    int64_t n = countOf(shape);
    if (!w) fail("a layer has no weights");
    auto un = static_cast<size_t>(n);
    if (!w->floatValue.empty()) {
        if (w->floatValue.size() != un) fail("a layer has %zu weights instead of %lld", w->floatValue.size(), n);
        return T_::of<float>(shape, w->floatValue);
    }
    if (w->float16Value.n) {
        if (w->float16Value.n != un * 2) fail("a layer has the wrong number of weights");
        return T_::view(DT::F16, shape, w->float16Value.p, w->float16Value.n, nullptr).cast(DT::F32).copy();
    }
    if (w->int8RawValue.n) fail("weights for dynamic quantization aren't supported");
    if (!w->rawValue.n || !w->quantization) fail("a layer has no weights");
    auto bits = w->quantization->numberOfBits;
    if (bits < 1 || bits > 8 || n > INT64_MAX / 8 || w->rawValue.n != (un * bits + 7) / 8) fail("a layer's quantized weights have the wrong size");
    T_ out(DT::F32, shape);
    float *q = out.data<float>();
    // Packed with the most significant bit first
    auto at = [&](size_t i) {
        uint32_t v = 0;
        for (size_t b = i * bits; b < (i + 1) * bits; b++) v = v << 1 | (w->rawValue.p[b / 8] >> (7 - b % 8) & 1);
        return v;
    };
    if (auto &t = w->quantization->lookupTableQuantization) {
        if (t->floatValue.size() < size_t(1) << bits) fail("a layer's table is too short");
        for (size_t i = 0; i < un; i++) q[i] = t->floatValue[at(i)];
    } else if (auto &l = w->quantization->linearQuantization) {
        int64_t channels = shape.empty() ? 1 : shape[channelAxis], inner = 1;
        for (size_t i = channelAxis + 1; i < shape.size(); i++) inner *= shape[i];
        auto each = [&](const std::vector<float> &v, float missing, int64_t c) {
            if (v.empty()) return missing;
            if (v.size() != 1 && static_cast<int64_t>(v.size()) != channels) fail("a layer's quantization has the wrong length");
            return v[v.size() == 1 ? 0 : static_cast<size_t>(c)];
        };
        for (size_t i = 0; i < un; i++) {
            int64_t c = static_cast<int64_t>(i) / inner % channels;
            q[i] = static_cast<float>(at(i)) * each(l->scale, 1, c) + each(l->bias, 0, c);
        }
    } else fail("a layer's weights are quantized in a way that isn't supported");
    return out;
}
static T_ matrix(const std::unique_ptr<spec::WeightParams> &w, uint64_t rows, uint64_t columns) {
    return weights(w, {static_cast<int64_t>(rows), static_cast<int64_t>(columns)});
}
static T_ row(const std::unique_ptr<spec::WeightParams> &w, uint64_t n) { return weights(w, {static_cast<int64_t>(n)}); }
static T_ stacked(const std::vector<T_> &parts) {
    Shape s = parts[0].shape;
    s[0] *= static_cast<int64_t>(parts.size());
    T_ out(DT::F32, s);
    size_t at = 0;
    for (auto &p : parts) {
        if (p.bytes()) memcpy(static_cast<char *>(out.raw()) + at, p.raw(), p.bytes());
        at += p.bytes();
    }
    return out;
}

class Translator {
public:
    mil::Block block;
    std::vector<std::string> kinds;
    int next = 0;

    std::string fresh() { return "@" + std::to_string(next++); }
    // Adds an operation. Results that nobody named get a name.
    std::string op(const char *type, Params params, std::vector<std::string> names = {}, DT result = DT::F32) {
        Operation o;
        o.type = type;
        for (auto &[k, p] : params) o.inputs.push_back({k, p.bindings});
        if (names.empty()) names.push_back(fresh());
        for (auto &n : names) {
            mil::Type t;
            t.kind = mil::Type::Tensor;
            t.dt = result;
            t.anyRank = t.loose = true;
            o.outputs.push_back({n.empty() ? fresh() : n, t});
        }
        std::string first = o.outputs[0].name;
        block.operations.push_back(std::move(o));
        return first;
    }
    std::string flag(const std::string &x) { return op("cast", {{"x", x}, {"dtype", "bool"}}, {}, DT::Bool); }

    void layer(const spec::NeuralNetworkLayer &l);

private:
    void convolution(const spec::ConvolutionLayerParams &p, const std::vector<std::string> &in, const std::string &out);
    void convolution3d(const spec::Convolution3DLayerParams &p, const std::string &in, const std::string &out);
    void pooling(const spec::PoolingLayerParams &p, const std::string &in, const std::string &out);
    void pooling3d(const spec::Pooling3DLayerParams &p, const std::string &in, const std::string &out);
    void activation(const spec::ActivationParams &p, const std::string &in, const std::string &out);
    void unary(const spec::UnaryFunctionLayerParams &p, const std::string &in, const std::string &out);
    void reduce(const spec::ReduceLayerParams &p, const std::string &in, const std::string &out);
    void lstm(const std::vector<const spec::LSTMWeightParams *> &w, const spec::LSTMParams &p, uint64_t in, uint64_t hidden,
              const std::vector<const std::vector<spec::ActivationParams> *> &a, bool reverse, const spec::NeuralNetworkLayer &l);
    void rows(const char *type, const std::vector<std::string> &in, const std::string &out);
};

// [C], [1, H, W] or [C, H, W]: as [C, 1, 1] and so on, to go with the last three dimensions
static Shape lastThree(const std::vector<uint64_t> &shape) {
    Shape s = ints(shape);
    if (s.size() != 1 && s.size() != 3) fail("a layer's shape has %zu dimensions", s.size());
    if (s.size() == 1) s.insert(s.end(), {1, 1});
    return s;
}
static void edges(const spec::BorderAmounts *b, Ints &out) {
    out.assign(4, 0);
    if (!b || b->borderAmounts.empty()) return;
    if (b->borderAmounts.size() != 2) fail("a layer's border has the wrong length");
    for (size_t i = 0; i < 2; i++) {
        Ints e = ints(std::vector<uint64_t>{b->borderAmounts[i].startEdgeSize, b->borderAmounts[i].endEdgeSize});
        out[2 * i] = e[0];
        out[2 * i + 1] = e[1];
    }
}

void Translator::convolution(const spec::ConvolutionLayerParams &p, const std::vector<std::string> &in, const std::string &out) {
    Ints kernel = orElse(ints(p.kernelSize), {3, 3}), pad;
    if (kernel.size() != 2) fail("a convolution's kernel has the wrong length");
    uint64_t groups = p.nGroups ? p.nGroups : 1;
    auto channels = ints(std::vector<uint64_t>{p.outputChannels, p.kernelChannels, groups});
    Params a{{"x", op("@merge", {{"x", in.at(0)}})}, {"strides", orElse(ints(p.stride), {1, 1})}, {"groups", channels[2]},
             {"dilations", orElse(ints(p.dilationFactor), {1, 1})}};
    if (p.isDeconvolution) {
        // Weights of [channels in, channels out / groups, height, width]
        if (channels[0] % channels[2]) fail("a convolution's groups don't divide its channels");
        a.push_back({"weight", weights(p.weights, {channels[1], channels[0] / channels[2], kernel[0], kernel[1]}, 1)});
    } else if (in.size() > 1) a.push_back({"weight", in[1]});
    else a.push_back({"weight", weights(p.weights, {channels[0], channels[1], kernel[0], kernel[1]})});
    if (p.hasBias) a.push_back({"bias", row(p.bias, p.outputChannels)});
    if (p.same) a.push_back({"pad_type", p.same->asymmetryMode ? "same_lower" : "same"});
    else {
        edges(p.valid ? p.valid->paddingAmounts.get() : nullptr, pad);
        a.push_back({"pad_type", "custom"});
        a.push_back({"pad", pad});
    }
    if (p.isDeconvolution && !p.outputShape.empty()) {
        Ints s = ints(p.outputShape);
        if (s.size() != 2) fail("a convolution's output has the wrong length");
        a.push_back({"output_shape", Ints{0, 0, s[0], s[1]}});
    }
    op("@unmerge", {{"x", op(p.isDeconvolution ? "conv_transpose" : "conv", a)}, {"like", in[0]}}, {out});
}
void Translator::convolution3d(const spec::Convolution3DLayerParams &p, const std::string &in, const std::string &out) {
    int64_t groups = p.nGroups ? p.nGroups : 1;
    if (groups < 0 || (p.isDeconvolution && p.outputChannels % groups)) fail("a convolution's groups don't divide its channels");
    Ints kernel{p.kernelDepth, p.kernelHeight, p.kernelWidth};
    Shape w = p.isDeconvolution ? Shape{p.inputChannels, p.outputChannels / groups} : Shape{p.outputChannels, p.inputChannels / groups};
    w.insert(w.end(), kernel.begin(), kernel.end());
    Params a{{"x", in}, {"weight", weights(p.weights, w, p.isDeconvolution)}, {"strides", Ints{p.strideDepth, p.strideHeight, p.strideWidth}},
             {"dilations", Ints{p.dilationDepth, p.dilationHeight, p.dilationWidth}}, {"groups", groups},
             {"pad_type", p.paddingType == 2 ? "same" : p.paddingType == 1 ? "valid" : "custom"},
             {"pad", Ints{p.customPaddingFront, p.customPaddingBack, p.customPaddingTop, p.customPaddingBottom, p.customPaddingLeft, p.customPaddingRight}}};
    if (p.hasBias) a.push_back({"bias", weights(p.bias, {p.outputChannels})});
    if (p.isDeconvolution && !p.outputShape.empty()) {
        Ints s = ints(p.outputShape);
        if (s.size() != 3) fail("a convolution's output has the wrong length");
        s.insert(s.begin(), 2, 0);
        a.push_back({"output_shape", s});
    }
    op(p.isDeconvolution ? "conv_transpose" : "conv", a, {out});
}
void Translator::pooling(const spec::PoolingLayerParams &p, const std::string &in, const std::string &out) {
    if (p.type < 0 || p.type > 2) fail("a pooling layer has an unknown type");
    if (p.globalPooling) {
        const char *how[] = {"reduce_max", "reduce_mean", "reduce_l2_norm"};
        op(how[p.type], {{"x", in}, {"axes", Ints{-2, -1}}, {"keep_dims", true}}, {out});
        return;
    }
    Params a{{"x", op("@merge", {{"x", in}})}, {"kernel_sizes", orElse(ints(p.kernelSize), {3, 3})}, {"strides", orElse(ints(p.stride), {1, 1})}};
    Ints pad;
    if (p.same) a.push_back({"pad_type", p.same->asymmetryMode ? "same_lower" : "same"});
    else {
        if (p.includeLastPixel) {
            pad = orElse(ints(p.includeLastPixel->paddingAmounts), {0, 0});
            if (pad.size() != 2) fail("a pooling layer's padding has the wrong length");
            pad = {pad[0], pad[0], pad[1], pad[1]};
            a.push_back({"ceil_mode", true});
        } else edges(p.valid ? p.valid->paddingAmounts.get() : nullptr, pad);
        a.push_back({"pad_type", "custom"});
        a.push_back({"pad", pad});
    }
    const char *how[] = {"max_pool", "avg_pool", "l2_pool"};
    if (p.type == 1) a.push_back({"exclude_padding_from_average", p.avgPoolExcludePadding});
    op("@unmerge", {{"x", op(how[p.type], a)}, {"like", in}}, {out});
}
void Translator::pooling3d(const spec::Pooling3DLayerParams &p, const std::string &in, const std::string &out) {
    Params a{{"x", in}, {"kernel_sizes", Ints{p.kernelDepth, p.kernelHeight, p.kernelWidth}}, {"strides", Ints{p.strideDepth, p.strideHeight, p.strideWidth}},
             {"pad_type", p.paddingType == 2 ? "same" : p.paddingType == 1 ? "valid" : "custom"},
             {"pad", Ints{p.customPaddingFront, p.customPaddingBack, p.customPaddingTop, p.customPaddingBottom, p.customPaddingLeft, p.customPaddingRight}}};
    if (p.type == 1) a.push_back({"exclude_padding_from_average", p.countExcludePadding});
    op(p.type == 1 ? "avg_pool" : "max_pool", a, {out});
}
void Translator::activation(const spec::ActivationParams &p, const std::string &in, const std::string &out) {
    // A value for each channel, or one for all
    auto perChannel = [](const std::unique_ptr<spec::WeightParams> &w) {
        size_t n = !w ? 0 : !w->floatValue.empty() ? w->floatValue.size() : w->float16Value.n / 2;
        if (!n) fail("an activation has no parameter");
        return weights(w, {static_cast<int64_t>(n)});
    };
    using A = spec::ActivationParams;
    auto two = [&](const char *type, float a, float b) { op(type, {{"x", in}, {"alpha", a}, {"beta", b}}, {out}); };
    auto one = [&](const char *type, float a) { op(type, {{"x", in}, {"alpha", a}}, {out}); };
    switch (p.NonlinearityType_case) {
    case A::kLinear: return two("linear_activation", p.linear->alpha, p.linear->beta);
    case A::kReLU: return void(op("relu", {{"x", in}}, {out}));
    case A::kLeakyReLU: return one("leaky_relu", p.leakyReLU->alpha);
    case A::kThresholdedReLU: return one("thresholded_relu", p.thresholdedReLU->alpha);
    case A::kPReLU: return void(op("@unmerge", {{"x", op("prelu", {{"x", op("@merge", {{"x", in}})}, {"alpha", perChannel(p.PReLU->alpha)}})}, {"like", in}}, {out}));
    case A::kTanh: return void(op("tanh", {{"x", in}}, {out}));
    case A::kScaledTanh: return two("scaled_tanh", p.scaledTanh->alpha, p.scaledTanh->beta);
    case A::kSigmoid: return void(op("sigmoid", {{"x", in}}, {out}));
    case A::kSigmoidHard: return two("sigmoid_hard", p.sigmoidHard->alpha, p.sigmoidHard->beta);
    case A::kELU: return one("elu", p.ELU->alpha);
    case A::kSoftsign: return void(op("softsign", {{"x", in}}, {out}));
    case A::kSoftplus: return void(op("softplus", {{"x", in}}, {out}));
    case A::kParametricSoftplus:
        return void(op("@unmerge", {{"x", op("softplus_parametric", {{"x", op("@merge", {{"x", in}})}, {"alpha", perChannel(p.parametricSoftplus->alpha)},
                                                                       {"beta", perChannel(p.parametricSoftplus->beta)}})}, {"like", in}}, {out}));
    default: fail("an activation isn't supported");
    }
}
void Translator::unary(const spec::UnaryFunctionLayerParams &p, const std::string &in, const std::string &out) {
    std::string x = in;
    float scale = orElse(p.scale, 1.f), e = orElse(p.epsilon, 1e-6f);
    if (scale != 1 || p.shift != 0) x = op("linear_activation", {{"x", x}, {"alpha", scale}, {"beta", p.shift}});
    switch (p.type) {
    case 0: op("sqrt", {{"x", x}}, {out}); break;
    case 1: op("rsqrt", {{"x", x}, {"epsilon", e}}, {out}); break;
    case 2: op("inverse", {{"x", x}, {"epsilon", e}}, {out}); break;
    case 3: op("pow", {{"x", x}, {"y", p.alpha}}, {out}); break;
    case 4: op("exp", {{"x", x}}, {out}); break;
    case 5: op("log", {{"x", x}, {"epsilon", e}}, {out}); break;
    case 6: op("abs", {{"x", x}}, {out}); break;
    case 7: op("threshold", {{"x", x}, {"alpha", p.alpha}}, {out}); break;
    default: fail("a unary function isn't supported");
    }
}
void Translator::reduce(const spec::ReduceLayerParams &p, const std::string &in, const std::string &out) {
    static const Ints axes[] = {{-3, -2, -1}, {-2, -1}, {-3}, {-2}, {-1}};
    static const char *how[] = {"reduce_sum", "reduce_mean", "reduce_prod", "reduce_sum", "reduce_sum_square", "reduce_l1_norm", "reduce_l2_norm",
                                "reduce_max", "reduce_min", "reduce_argmax"};
    if (p.mode < 0 || p.mode > 9 || p.axis < 0 || p.axis > 4) fail("a reduction isn't supported");
    std::string x = in;
    if (p.mode == 3) x = op("log", {{"x", x}, {"epsilon", 0.f}});    // (its epsilon changes nothing in Apple's results)
    if (p.mode == 9) {
        if (axes[p.axis].size() != 1) fail("an index is asked for over several axes");
        op(how[p.mode], {{"x", x}, {"axis", axes[p.axis][0]}, {"keep_dims", true}}, {out});
    } else op(how[p.mode], {{"x", x}, {"axes", axes[p.axis]}, {"keep_dims", true}}, {out});
}

static const char *recurrentActivation(const spec::ActivationParams &a) {
    using A = spec::ActivationParams;
    auto near = [](float x, float y) { return fabsf(x - y) < 0.01f; };
    switch (a.NonlinearityType_case) {
    case A::kSigmoid: return "sigmoid";
    case A::kTanh: return "tanh";
    case A::kReLU: return "relu";
    case A::kLinear: if (a.linear->alpha == 1 && a.linear->beta == 0) return "linear"; break;
    case A::kSigmoidHard: if (near(a.sigmoidHard->alpha, 0.2f) && near(a.sigmoidHard->beta, 0.5f)) return "hard_sigmoid"; break;
    case A::kScaledTanh: if (near(a.scaledTanh->alpha, 1.7159f) && near(a.scaledTanh->beta, 2.f / 3)) return "scaled_tanh"; break;
    default: break;
    }
    fail("a recurrent layer's activation isn't supported");
}
static const char *recurrentActivation(const std::vector<spec::ActivationParams> &a, size_t i, const char *missing) {
    if (a.empty()) return missing;
    if (i >= a.size()) fail("a recurrent layer has too few activations");
    return recurrentActivation(a[i]);
}
void Translator::lstm(const std::vector<const spec::LSTMWeightParams *> &w, const spec::LSTMParams &p, uint64_t in, uint64_t hidden,
                      const std::vector<const std::vector<spec::ActivationParams> *> &a, bool reverse, const spec::NeuralNetworkLayer &l) {
    if (p.coupledInputAndForgetGate) fail("coupled gates aren't supported");
    Params q{{"x", l.input.at(0)}, {"kind", "lstm"}, {"reverse", reverse}, {"sequence", p.sequenceOutput}};
    if (p.cellClipThreshold > 0) q.push_back({"clip", p.cellClipThreshold});
    if (l.input.size() > 1) q.push_back({"states", std::vector<std::string>(l.input.begin() + 1, l.input.end())});
    for (size_t i = 0; i < w.size(); i++) {
        const std::string back = i ? "_back" : "";
        auto &v = *w[i];
        q.push_back({"weight_ih" + back, stacked({matrix(v.inputGateWeightMatrix, hidden, in), matrix(v.forgetGateWeightMatrix, hidden, in),
                                                  matrix(v.outputGateWeightMatrix, hidden, in), matrix(v.blockInputWeightMatrix, hidden, in)})});
        q.push_back({"weight_hh" + back, stacked({matrix(v.inputGateRecursionMatrix, hidden, hidden), matrix(v.forgetGateRecursionMatrix, hidden, hidden),
                                                  matrix(v.outputGateRecursionMatrix, hidden, hidden), matrix(v.blockInputRecursionMatrix, hidden, hidden)})});
        T_ none(DT::F32, {static_cast<int64_t>(hidden)});
        std::vector<T_> bias{none, none, none, none};
        if (p.hasBiasVectors) bias = {row(v.inputGateBiasVector, hidden), row(v.forgetGateBiasVector, hidden), row(v.outputGateBiasVector, hidden),
                                      row(v.blockInputBiasVector, hidden)};
        // (forgetBias changes nothing in Apple's results)
        q.push_back({"bias" + back, stacked(bias)});
        if (p.hasPeepholeVectors) q.push_back({"peephole" + back, stacked({row(v.inputGatePeepholeVector, hidden), row(v.forgetGatePeepholeVector, hidden),
                                                                         row(v.outputGatePeepholeVector, hidden)})});
        q.push_back({"gate" + back, recurrentActivation(*a[i], 0, "sigmoid")});
        q.push_back({"cell" + back, recurrentActivation(*a[i], 1, "tanh")});
        q.push_back({"activation" + back, recurrentActivation(*a[i], 2, "tanh")});
    }
    op("@recurrent", q, l.output);
}
// Any number of inputs, taken two by two
void Translator::rows(const char *type, const std::vector<std::string> &in, const std::string &out) {
    std::string x = in.at(0);
    for (size_t i = 1; i < in.size(); i++) x = op(type, {{"x", x}, {"y", in[i]}}, {i + 1 == in.size() ? out : ""});
}

static const char *scatterMode(int m) {
    static const char *modes[] = {"update", "add", "sub", "mul", "div", "max", "min"};
    if (m < 0 || m > 6) fail("a scatter layer has an unknown mode");
    return modes[m];
}
static const char *samplingMode(const std::unique_ptr<spec::SamplingMode> &m) {
    static const char *modes[] = {"STRICT_ALIGN_CORNERS", "ALIGN_CORNERS", "DEFAULT", "OFFSET_CORNERS"};
    int i = m ? m->samplingMethod : 0;
    if (i < 0 || i > 3) fail("a sampling mode isn't supported");
    return modes[i];
}

void Translator::layer(const spec::NeuralNetworkLayer &l) {
    using L = spec::NeuralNetworkLayer;
    const auto &in = l.input, &out = l.output;
    if (out.empty()) fail("the layer '%s' has no output", l.name.c_str());
    auto need = [&](size_t least, size_t most) {
        if (in.size() < least || in.size() > most) fail("the layer '%s' has %zu inputs", l.name.c_str(), in.size());
    };
    // Layers without parameters, or whose operation is named alike
    auto simple = [&](const char *kind, const char *type, Params more = {}) {
        kinds.push_back(kind);
        need(1, 1);
        more.insert(more.begin(), {"x", in[0]});
        op(type, more, out);
    };
    auto pair = [&](const char *kind, const char *type) {
        kinds.push_back(kind);
        need(2, SIZE_MAX);
        rows(type, in, out[0]);
    };
    auto compare = [&](const char *kind, const char *type, float alpha) {
        kinds.push_back(kind);
        need(1, 2);
        op(type, {{"x", in[0]}, {"y", in.size() > 1 ? Param(in[1]) : Param(alpha)}}, out);
    };
    auto logic = [&](const char *kind, const char *type) {
        kinds.push_back(kind);
        need(2, 2);
        op(type, {{"x", flag(in[0])}, {"y", flag(in[1])}}, out);
    };
    auto reduced = [&](const char *kind, const char *type, const auto &p) {
        Params a{{"keep_dims", p.keepDims}};
        if (!p.reduceAll) a.push_back({"axes", p.axes});
        simple(kind, type, a);
    };
    auto maskedSlice = [&](Param begin, Param end, Param strides, Param noBegin, Param noEnd, Param index) {
        op("slice_by_index", {{"x", in[0]}, {"begin", begin}, {"end", end}, {"stride", strides}, {"begin_mask", noBegin}, {"end_mask", noEnd},
                              {"squeeze_mask", index}}, out);
    };
    switch (l.layer_case) {
    case L::kConvolution: kinds.push_back("convolution"); need(1, 2); return convolution(*l.convolution, in, out[0]);
    case L::kConvolution3d: kinds.push_back("convolution3d"); need(1, 1); return convolution3d(*l.convolution3d, in[0], out[0]);
    case L::kPooling: kinds.push_back("pooling"); need(1, 1); return pooling(*l.pooling, in[0], out[0]);
    case L::kPooling3d: kinds.push_back("pooling3d"); need(1, 1); return pooling3d(*l.pooling3d, in[0], out[0]);
    case L::kGlobalPooling3d:
        return simple("globalPooling3d", l.globalPooling3d->type == 1 ? "reduce_mean" : "reduce_max", {{"axes", Ints{-3, -2, -1}}, {"keep_dims", true}});
    case L::kActivation: kinds.push_back("activation"); need(1, 1); return activation(*l.activation, in[0], out[0]);
    case L::kInnerProduct: {
        auto &p = *l.innerProduct;
        if (p.int8DynamicQuantize) fail("dynamic quantization isn't supported");
        Params a{{"weight", matrix(p.weights, p.outputChannels, p.inputChannels)}};
        if (p.hasBias) a.push_back({"bias", row(p.bias, p.outputChannels)});
        return simple("innerProduct", "@inner_product", a);
    }
    case L::kEmbedding: case L::kEmbeddingND: {
        bool nd = l.layer_case == L::kEmbeddingND;
        uint64_t n = nd ? l.embeddingND->vocabSize : l.embedding->inputDim, size = nd ? l.embeddingND->embeddingSize : l.embedding->outputChannels;
        T_ w = matrix(nd ? l.embeddingND->weights : l.embedding->weights, size, n), turned(DT::F32, {w.shape[1], w.shape[0]});
        for (int64_t i = 0; i < w.shape[0]; i++) for (int64_t j = 0; j < w.shape[1]; j++)
            turned.data<float>()[j * w.shape[0] + i] = w.data<float>()[i * w.shape[1] + j];
        Params a{{"weight", turned}, {"vector", nd}};
        if (nd ? l.embeddingND->hasBias : l.embedding->hasBias) a.push_back({"bias", row(nd ? l.embeddingND->bias : l.embedding->bias, size)});
        return simple(nd ? "embeddingND" : "embedding", "@embedding", a);
    }
    case L::kBatchnorm: {
        auto &p = *l.batchnorm;
        kinds.push_back("batchnorm");
        need(1, 1);
        Params a{{"x", op("@merge", {{"x", in[0]}})}, {"epsilon", orElse(p.epsilon, 1e-5f)}};
        if (p.gamma) a.push_back({"gamma", row(p.gamma, p.channels)});
        if (p.beta) a.push_back({"beta", row(p.beta, p.channels)});
        if (p.computeMeanVar && !p.instanceNormalization) fail("normalizing over a batch isn't supported");
        if (!p.computeMeanVar) {
            a.push_back({"mean", row(p.mean, p.channels)});
            a.push_back({"variance", row(p.variance, p.channels)});
        }
        op("@unmerge", {{"x", op(p.computeMeanVar ? "instance_norm" : "batch_norm", a)}, {"like", in[0]}}, out);
        return;
    }
    case L::kMvn:
        return simple("mvn", "@mean_variance", {{"across", l.mvn->acrossChannels}, {"variance", l.mvn->normalizeVariance}, {"epsilon", orElse(l.mvn->epsilon, 1e-6f)}});
    case L::kL2normalize: return simple("l2normalize", "l2_norm", {{"epsilon", orElse(l.l2normalize->epsilon, 1e-6f)}});
    case L::kSoftmax: return simple("softmax", "@softmax");
    case L::kSoftmaxND: return simple("softmaxND", "softmax", {{"axis", l.softmaxND->axis}});
    case L::kLrn: {
        auto &p = *l.lrn;
        kinds.push_back("lrn");
        need(1, 1);
        std::string y = op("local_response_norm", {{"x", op("@merge", {{"x", in[0]}})}, {"size", p.localSize}, {"alpha", p.alpha}, {"beta", p.beta},
                                                   {"k", orElse(p.k, 1.f)}});
        op("@unmerge", {{"x", y}, {"like", in[0]}}, out);
        return;
    }
    case L::kCrop: {
        kinds.push_back("crop");
        need(1, 2);
        Ints amounts;
        edges(l.crop->cropAmounts.get(), amounts);
        Params a{{"x", in[0]}};
        if (in.size() > 1) {
            a.push_back({"like", in[1]});
            amounts = orElse(ints(l.crop->offset), {0, 0});
        }
        a.push_back({"amounts", amounts});
        op("@crop", a, out);
        return;
    }
    case L::kPadding: {
        auto &p = *l.padding;
        Ints pad;
        edges(p.paddingAmounts.get(), pad);
        return simple("padding", "pad", {{"pad", pad}, {"mode", p.reflection ? "reflect" : p.replication ? "replicate" : "constant"},
                                          {"constant_val", p.constant ? p.constant->value : 0.f}});
    }
    case L::kUpsample: {
        auto &p = *l.upsample;
        Ints by = orElse(ints(p.scalingFactor), {1, 1});
        std::vector<float> f = p.fractionalScalingFactor;
        if (f.empty()) f.assign(by.begin(), by.end());
        if (f.size() != 2 || by.size() != 2) fail("an upsampling layer's factors have the wrong length");
        Params a{{"scale_factor_height", f[0]}, {"scale_factor_width", f[1]}};
        if (p.mode == 0) return simple("upsample", "upsample_nearest_neighbor", a);
        if (p.mode != 1 || p.linearUpsampleMode < 0 || p.linearUpsampleMode > 2) fail("an upsampling mode isn't supported");
        a.push_back({"align_corners", p.linearUpsampleMode == 1});
        a.push_back({"half_pixel_centers", p.linearUpsampleMode == 2});
        return simple("upsample", "upsample_bilinear", a);
    }
    case L::kResizeBilinear: {
        Ints size = orElse(ints(l.resizeBilinear->targetSize), {1, 1});
        if (size.size() != 2) fail("a resize layer's size has the wrong length");
        return simple("resizeBilinear", "resize_bilinear", {{"target_size_height", size[0]}, {"target_size_width", size[1]},
                                                            {"sampling_mode", samplingMode(l.resizeBilinear->mode)}});
    }
    case L::kCropResize: {
        auto &p = *l.cropResize;
        kinds.push_back("cropResize");
        need(2, 2);
        Ints size = orElse(ints(p.targetSize), {1, 1});
        static const char *orders[] = {"CORNERS_HEIGHT_FIRST", "CORNERS_WIDTH_FIRST", "CENTER_SIZE_HEIGHT_FIRST", "CENTER_SIZE_WIDTH_FIRST"};
        int order = p.boxIndicesMode ? p.boxIndicesMode->boxMode : 0;
        if (size.size() != 2 || order < 0 || order > 3) fail("a crop's size or boxes aren't supported");
        op("crop_resize", {{"x", op("@merge", {{"x", in[0]}})}, {"roi", in[1]}, {"target_height", size[0]}, {"target_width", size[1]},
                           {"normalized_coordinates", p.normalizedCoordinates}, {"spatial_scale", orElse(p.spatialScale, 1.f)},
                           {"box_coordinate_mode", orders[order]}, {"sampling_mode", samplingMode(p.mode)}}, out);
        return;
    }
    case L::kUnary: kinds.push_back("unary"); need(1, 1); return unary(*l.unary, in[0], out[0]);
    case L::kAdd: if (in.size() == 1) return simple("add", "linear_activation", {{"alpha", 1.f}, {"beta", l.add->alpha}}); return pair("add", "add");
    case L::kMultiply:
        if (in.size() == 1) return simple("multiply", "linear_activation", {{"alpha", l.multiply->alpha}, {"beta", 0.f}});
        return pair("multiply", "mul");
    case L::kAverage: {
        kinds.push_back("average");
        need(1, SIZE_MAX);
        std::string sum = fresh();
        if (in.size() > 1) rows("add", in, sum);
        op("linear_activation", {{"x", in.size() > 1 ? sum : in[0]}, {"alpha", 1 / static_cast<float>(in.size())}, {"beta", 0.f}}, out);
        return;
    }
    case L::kMax: return pair("max", "maximum");
    case L::kMin: return pair("min", "minimum");
    case L::kScale: {
        auto &p = *l.scale;
        kinds.push_back("scale");
        need(1, 1);
        Shape s = lastThree(p.shapeScale);
        std::string y = op("mul", {{"x", in[0]}, {"y", weights(p.scale, s)}}, {p.hasBias ? "" : out[0]});
        if (p.hasBias) op("add", {{"x", y}, {"y", weights(p.bias, lastThree(p.shapeBias))}}, out);
        return;
    }
    case L::kBias: return simple("bias", "add", {{"y", weights(l.bias->bias, lastThree(l.bias->shape))}});
    case L::kDot: kinds.push_back("dot"); need(2, 2); op("@dot", {{"x", in[0]}, {"y", in[1]}, {"cosine", l.dot->cosineSimilarity}}, out); return;
    case L::kReduce: kinds.push_back("reduce"); need(1, 1); return reduce(*l.reduce, in[0], out[0]);
    case L::kLoadConstant: {
        kinds.push_back("loadConstant");
        Shape s = lastThree(l.loadConstant->shape);
        s.insert(s.begin(), 2, 1);
        op("identity", {{"x", weights(l.loadConstant->data, s)}}, out);
        return;
    }
    case L::kLoadConstantND: kinds.push_back("loadConstantND"); op("identity", {{"x", weights(l.loadConstantND->data, ints(l.loadConstantND->shape))}}, out); return;
    case L::kReshape: return simple("reshape", "@reshape", {{"shape", l.reshape->targetShape}, {"last", l.reshape->mode == 1}});
    case L::kFlatten: return simple("flatten", "@flatten", {{"last", l.flatten->mode == 1}});
    case L::kPermute: {
        // Over [sequence, channel, height, width]: the batch stays
        Ints p = orElse(ints(l.permute->axis), {0, 1, 2, 3});
        if (p.size() != 4) fail("a permutation has the wrong length");
        for (auto &a : p) a = a ? a + 1 : 0;
        p.insert(p.begin() + 1, 1);
        return simple("permute", "transpose", {{"perm", p}});
    }
    case L::kTranspose: return simple("transpose", "transpose", {{"perm", ints(l.transpose->axes)}});
    case L::kConcat: kinds.push_back("concat"); need(1, SIZE_MAX); op("concat", {{"values", in}, {"axis", l.concat->sequenceConcat ? -5 : -3}}, out); return;
    case L::kConcatND: kinds.push_back("concatND"); need(1, SIZE_MAX); op("concat", {{"values", in}, {"axis", l.concatND->axis}, {"interleave", l.concatND->interleave}}, out); return;
    case L::kStack: kinds.push_back("stack"); need(1, SIZE_MAX); op("stack", {{"values", in}, {"axis", l.stack->axis}}, out); return;
    case L::kSplit: return simple("split", "split", {{"num_splits", static_cast<uint64_t>(out.size())}, {"axis", -3}});
    case L::kSplitND: {
        Params a{{"axis", l.splitND->axis}};
        if (l.splitND->splitSizes.empty()) a.push_back({"num_splits", static_cast<uint64_t>(out.size())});
        else a.push_back({"split_sizes", ints(l.splitND->splitSizes)});
        return simple("splitND", "split", a);
    }
    case L::kSequenceRepeat: return simple("sequenceRepeat", "@repeat", {{"count", std::max<uint64_t>(1, l.sequenceRepeat->nRepetitions)}});
    case L::kReorganizeData: {
        static const char *how[] = {"space_to_depth", "depth_to_space", "pixel_shuffle"};
        int m = l.reorganizeData->mode;
        if (m < 0 || m > 2) fail("a layer's mode isn't supported");
        kinds.push_back("reorganizeData");
        need(1, 1);
        std::string y = op(how[m], {{"x", op("@merge", {{"x", in[0]}})}, {m == 2 ? "upscale_factor" : "block_size", l.reorganizeData->blockSize}});
        op("@unmerge", {{"x", y}, {"like", in[0]}}, out);
        return;
    }
    case L::kSlice:
        if (l.slice->axis < 0 || l.slice->axis > 2) fail("a slice's axis isn't supported");
        return simple("slice", "@slice", {{"axis", static_cast<int>(l.slice->axis) - 3}, {"start", l.slice->startIndex}, {"end", l.slice->endIndex},
                                          {"stride", std::max<uint64_t>(1, l.slice->stride)}});
    case L::kSimpleRecurrent: {
        auto &p = *l.simpleRecurrent;
        kinds.push_back("simpleRecurrent");
        need(1, 2);
        Params a{{"x", in[0]}, {"kind", "rnn"}, {"weight_ih", matrix(p.weightMatrix, p.outputVectorSize, p.inputVectorSize)},
                 {"weight_hh", matrix(p.recursionMatrix, p.outputVectorSize, p.outputVectorSize)}, {"reverse", p.reverseInput}, {"sequence", p.sequenceOutput},
                 {"activation", p.activation ? recurrentActivation(*p.activation) : "tanh"}};
        if (p.hasBiasVector) a.push_back({"bias", row(p.biasVector, p.outputVectorSize)});
        if (in.size() > 1) a.push_back({"states", in[1]});
        op("@recurrent", a, out);
        return;
    }
    case L::kGru: {
        auto &p = *l.gru;
        uint64_t n = p.inputVectorSize, h = p.outputVectorSize;
        kinds.push_back("gru");
        need(1, 2);
        Params a{{"x", in[0]}, {"kind", "gru"}, {"reverse", p.reverseInput}, {"sequence", p.sequenceOutput},
                 {"weight_ih", stacked({matrix(p.resetGateWeightMatrix, h, n), matrix(p.outputGateWeightMatrix, h, n), matrix(p.updateGateWeightMatrix, h, n)})},
                 {"weight_hh", stacked({matrix(p.resetGateRecursionMatrix, h, h), matrix(p.outputGateRecursionMatrix, h, h), matrix(p.updateGateRecursionMatrix, h, h)})},
                 {"gate", recurrentActivation(p.activations, 0, "sigmoid")}, {"activation", recurrentActivation(p.activations, 1, "tanh")}};
        if (p.hasBiasVectors) a.push_back({"bias", stacked({row(p.resetGateBiasVector, h), row(p.outputGateBiasVector, h), row(p.updateGateBiasVector, h)})});
        if (in.size() > 1) a.push_back({"states", in[1]});
        op("@recurrent", a, out);
        return;
    }
    case L::kUniDirectionalLSTM: {
        auto &p = *l.uniDirectionalLSTM;
        kinds.push_back("uniDirectionalLSTM");
        if (!p.params || !p.weightParams) fail("an LSTM layer has no parameters");
        return lstm({p.weightParams.get()}, *p.params, p.inputVectorSize, p.outputVectorSize, {&p.activations}, p.reverseInput, l);
    }
    case L::kBiDirectionalLSTM: {
        auto &p = *l.biDirectionalLSTM;
        kinds.push_back("biDirectionalLSTM");
        if (!p.params || p.weightParams.size() != 2) fail("an LSTM layer has no parameters");
        return lstm({&p.weightParams[0], &p.weightParams[1]}, *p.params, p.inputVectorSize, p.outputVectorSize,
                    {&p.activationsForwardLSTM, &p.activationsBackwardLSTM}, false, l);
    }
    case L::kCopy: return simple("copy", "identity");
    case L::kRangeStatic: kinds.push_back("rangeStatic"); op("range_1d", {{"start", l.rangeStatic->startValue}, {"end", l.rangeStatic->endValue}, {"step", l.rangeStatic->stepSizeValue}}, out); return;
    case L::kRangeDynamic:
        kinds.push_back("rangeDynamic");
        need(1, 3);
        op("range_1d", {{"end", in[0]}, {"start", in.size() > 1 ? Param(in[1]) : Param(l.rangeDynamic->startValue)},
                        {"step", in.size() > 2 ? Param(in[2]) : Param(l.rangeDynamic->stepSizeValue)}}, out);
        return;
    case L::kClip: return simple("clip", "clip", {{"alpha", l.clip->minVal}, {"beta", l.clip->maxVal}});
    case L::kClampedReLU: return simple("clampedReLU", "clamped_relu", {{"alpha", l.clampedReLU->alpha}, {"beta", l.clampedReLU->beta}});
    case L::kGelu: {
        static const char *modes[] = {"EXACT", "TANH_APPROXIMATION", "SIGMOID_APPROXIMATION"};
        if (l.gelu->mode < 0 || l.gelu->mode > 2) fail("a layer's mode isn't supported");
        return simple("gelu", "gelu", {{"mode", modes[l.gelu->mode]}});
    }
#define SAME(field, type) case L::k##field: return simple(#field, type);
    SAME(Ceil, "ceil") SAME(Floor, "floor") SAME(Sign, "sign") SAME(Round, "round") SAME(Exp2, "exp2") SAME(Sin, "sin") SAME(Cos, "cos") SAME(Tan, "tan")
    SAME(Asin, "asin") SAME(Acos, "acos") SAME(Atan, "atan") SAME(Sinh, "sinh") SAME(Cosh, "cosh") SAME(Tanh, "tanh") SAME(Atanh, "atanh") SAME(Erf, "erf")
    SAME(GetShape, "shape") SAME(WhereNonZero, "non_zero")
#undef SAME
    case L::kAsinh: return simple("asinh", "@unary", {{"kind", "asinh"}});
    case L::kAcosh: return simple("acosh", "@unary", {{"kind", "acosh"}});
    case L::kEqual: return compare("equal", "equal", l.equal->alpha);
    case L::kNotEqual: return compare("notEqual", "not_equal", l.notEqual->alpha);
    case L::kLessThan: return compare("lessThan", "less", l.lessThan->alpha);
    case L::kLessEqual: return compare("lessEqual", "less_equal", l.lessEqual->alpha);
    case L::kGreaterThan: return compare("greaterThan", "greater", l.greaterThan->alpha);
    case L::kGreaterEqual: return compare("greaterEqual", "greater_equal", l.greaterEqual->alpha);
    case L::kLogicalOr: return logic("logicalOr", "logical_or");
    case L::kLogicalXor: return logic("logicalXor", "logical_xor");
    case L::kLogicalAnd: return logic("logicalAnd", "logical_and");
    case L::kLogicalNot: kinds.push_back("logicalNot"); need(1, 1); op("logical_not", {{"x", flag(in[0])}}, out); return;
    case L::kModBroadcastable: return pair("modBroadcastable", "mod");
    case L::kMinBroadcastable: return pair("minBroadcastable", "minimum");
    case L::kMaxBroadcastable: return pair("maxBroadcastable", "maximum");
    case L::kAddBroadcastable: return pair("addBroadcastable", "add");
    case L::kPowBroadcastable: return pair("powBroadcastable", "pow");
    case L::kDivideBroadcastable: return pair("divideBroadcastable", "real_div");
    case L::kFloorDivBroadcastable: return pair("floorDivBroadcastable", "floor_div");
    case L::kMultiplyBroadcastable: return pair("multiplyBroadcastable", "mul");
    case L::kSubtractBroadcastable: return pair("subtractBroadcastable", "sub");
    case L::kTile: {
        if (in.size() == 2) {
            kinds.push_back("tile");
            op("tile", {{"x", in[0]}, {"reps", in[1]}}, out);
            return;
        }
        return simple("tile", "tile", {{"reps", ints(l.tile->reps)}});
    }
    case L::kGather: kinds.push_back("gather"); need(2, 2); op("gather", {{"x", in[0]}, {"indices", in[1]}, {"axis", l.gather->axis}}, out); return;
    case L::kGatherND: kinds.push_back("gatherND"); need(2, 2); op("gather_nd", {{"x", in[0]}, {"indices", in[1]}}, out); return;
    case L::kGatherAlongAxis: kinds.push_back("gatherAlongAxis"); need(2, 2); op("gather_along_axis", {{"x", in[0]}, {"indices", in[1]}, {"axis", l.gatherAlongAxis->axis}}, out); return;
    case L::kScatter:
        kinds.push_back("scatter");
        need(3, 3);
        op("scatter", {{"data", in[0]}, {"indices", in[1]}, {"updates", in[2]}, {"axis", l.scatter->axis}, {"mode", scatterMode(l.scatter->mode)}}, out);
        return;
    case L::kScatterND:
        kinds.push_back("scatterND");
        need(3, 3);
        op("scatter_nd", {{"data", in[0]}, {"indices", in[1]}, {"updates", in[2]}, {"mode", scatterMode(l.scatterND->mode)}}, out);
        return;
    case L::kScatterAlongAxis:
        kinds.push_back("scatterAlongAxis");
        need(3, 3);
        op("scatter_along_axis", {{"data", in[0]}, {"indices", in[1]}, {"updates", in[2]}, {"axis", l.scatterAlongAxis->axis}, {"mode", scatterMode(l.scatterAlongAxis->mode)}}, out);
        return;
    case L::kReverse: {
        Ints axes;
        for (size_t i = 0; i < l.reverse->reverseDim.size(); i++) if (l.reverse->reverseDim[i]) axes.push_back(static_cast<int64_t>(i));
        return simple("reverse", "reverse", {{"axes", axes}});
    }
    case L::kReverseSeq:
        kinds.push_back("reverseSeq");
        need(2, 2);
        op("reverse_sequence", {{"x", in[0]}, {"lengths", in[1]}, {"seq_axis", l.reverseSeq->sequenceAxis}, {"batch_axis", l.reverseSeq->batchAxis}}, out);
        return;
    case L::kSliceStatic: {
        auto &p = *l.sliceStatic;
        kinds.push_back("sliceStatic");
        need(1, 1);
        Ints none(p.beginIds.size());
        return maskedSlice(p.beginIds, p.endIds, p.strides, orElse(ints(p.beginMasks), none), orElse(ints(p.endMasks), none), orElse(ints(p.squeezeMasks), none));
    }
    case L::kSliceDynamic: {
        auto &p = *l.sliceDynamic;
        kinds.push_back("sliceDynamic");
        need(2, 7);
        // The parameters' lengths are the rank, which is known when any of them is given
        size_t n = std::max({p.endIds.size(), p.strides.size(), p.beginMasks.size(), p.endMasks.size(), p.squeezeMasks.size()});
        Params a{{"x", in[0]}, {"begin", in[1]}, {"end", in.size() > 2 ? Param(in[2]) : Param(p.endIds)}};
        auto more = [&](const char *name, size_t i, Ints given) {
            if (in.size() > i) a.push_back({name, in[i]});
            else if (!given.empty()) {
                if (given.size() != n) fail("a slice's parameters differ in length");
                a.push_back({name, given});
            }
        };
        more("stride", 3, p.strides);
        more("begin_mask", 4, ints(p.beginMasks));
        more("end_mask", 5, ints(p.endMasks));
        more("squeeze_mask", 6, ints(p.squeezeMasks));
        op("slice_by_index", a, out);
        return;
    }
    case L::kSliceBySize:
        kinds.push_back("sliceBySize");
        need(2, 2);
        op("@slice_by_size", {{"x", in[0]}, {"begin", in[1]}, {"size", l.sliceBySize->size}, {"axis", l.sliceBySize->axis}}, out);
        return;
    case L::kSlidingWindows:
        return simple("slidingWindows", "sliding_windows", {{"axis", l.slidingWindows->axis}, {"size", l.slidingWindows->windowSize}, {"stride", std::max<uint64_t>(1, l.slidingWindows->step)}});
    case L::kTopK: {
        kinds.push_back("topK");
        need(1, 2);
        Params a{{"x", in[0]}, {"k", in.size() > 1 ? Param(in[1]) : Param(l.topK->K)}, {"axis", l.topK->axis}, {"ascending", l.topK->useBottomK}};
        if (out.size() == 1) a.push_back({"return_indices", false});
        op("topk", a, out);
        return;
    }
    case L::kArgMax: return simple("argMax", "reduce_argmax", {{"axis", l.argMax->axis}, {"keep_dims", !l.argMax->removeDim}});
    case L::kArgMin: return simple("argMin", "reduce_argmin", {{"axis", l.argMin->axis}, {"keep_dims", !l.argMin->removeDim}});
    case L::kArgSort: return simple("argSort", "argsort", {{"axis", l.argSort->axis}, {"ascending", !l.argSort->descending}});
    case L::kBatchedMatmul: {
        auto &p = *l.batchedMatmul;
        kinds.push_back("batchedMatmul");
        need(1, 2);
        if (p.int8DynamicQuantize) fail("dynamic quantization isn't supported");
        if (in.size() == 2) {
            op("matmul", {{"x", in[0]}, {"y", in[1]}, {"transpose_x", p.transposeA}, {"transpose_y", p.transposeB}}, out);
            return;
        }
        Params a{{"x", in[0]}, {"weight", matrix(p.weights, p.weightMatrixSecondDimension, p.weightMatrixFirstDimension)}, {"flip", p.transposeA}};    // (the weights are stored by the second dimension)
        if (p.hasBias) a.push_back({"bias", row(p.bias, p.weightMatrixSecondDimension)});
        op("@matmul", a, out);
        return;
    }
    case L::kFillLike: kinds.push_back("fillLike"); need(1, 1); op("fill_like", {{"ref_tensor", in[0]}, {"value", l.fillLike->value}}, out); return;
    case L::kFillStatic: kinds.push_back("fillStatic"); op("fill", {{"shape", ints(l.fillStatic->targetShape)}, {"value", l.fillStatic->value}}, out); return;
    case L::kFillDynamic: kinds.push_back("fillDynamic"); need(1, 1); op("fill", {{"shape", in[0]}, {"value", l.fillDynamic->value}}, out); return;
    case L::kBroadcastToLike: kinds.push_back("broadcastToLike"); need(2, 2); op("@broadcast", {{"x", in[0]}, {"like", in[1]}}, out); return;
    case L::kBroadcastToStatic: return simple("broadcastToStatic", "@broadcast", {{"shape", ints(l.broadcastToStatic->targetShape)}});
    case L::kBroadcastToDynamic: kinds.push_back("broadcastToDynamic"); need(2, 2); op("@broadcast", {{"x", in[0]}, {"shape", in[1]}}, out); return;
    case L::kSqueeze: if (l.squeeze->squeezeAll) return simple("squeeze", "squeeze"); return simple("squeeze", "squeeze", {{"axes", l.squeeze->axes}});
    case L::kExpandDims: return simple("expandDims", "expand_dims", {{"axes", l.expandDims->axes}});
    case L::kFlattenTo2D: return simple("flattenTo2D", "flatten2d", {{"axis", l.flattenTo2D->axis}});
    case L::kReshapeLike: kinds.push_back("reshapeLike"); need(2, 2); op("@reshape_like", {{"x", in[0]}, {"like", in[1]}}, out); return;
    case L::kReshapeStatic: return simple("reshapeStatic", "reshape", {{"shape", l.reshapeStatic->targetShape}});
    case L::kRankPreservingReshape: return simple("rankPreservingReshape", "reshape", {{"shape", l.rankPreservingReshape->targetShape}});
    case L::kReshapeDynamic: kinds.push_back("reshapeDynamic"); need(2, 2); op("reshape", {{"x", in[0]}, {"shape", in[1]}}, out); return;
    case L::kConstantPad: {
        auto &p = *l.constantPad;
        kinds.push_back("constantPad");
        need(1, 2);
        op("@pad", {{"x", in[0]}, {"pad", in.size() > 1 ? Param(in[1]) : Param(ints(p.padAmounts))}, {"whole", p.padToGivenOutputSizeMode}, {"value", p.value}}, out);
        return;
    }
    case L::kReduceL1: return reduced("reduceL1", "reduce_l1_norm", *l.reduceL1);
    case L::kReduceL2: return reduced("reduceL2", "reduce_l2_norm", *l.reduceL2);
    case L::kReduceMax: return reduced("reduceMax", "reduce_max", *l.reduceMax);
    case L::kReduceMin: return reduced("reduceMin", "reduce_min", *l.reduceMin);
    case L::kReduceSum: return reduced("reduceSum", "reduce_sum", *l.reduceSum);
    case L::kReduceProd: return reduced("reduceProd", "reduce_prod", *l.reduceProd);
    case L::kReduceMean: return reduced("reduceMean", "reduce_mean", *l.reduceMean);
    case L::kReduceLogSum: return reduced("reduceLogSum", "reduce_log_sum", *l.reduceLogSum);
    case L::kReduceSumSquare: return reduced("reduceSumSquare", "reduce_sum_square", *l.reduceSumSquare);
    case L::kReduceLogSumExp: return reduced("reduceLogSumExp", "reduce_log_sum_exp", *l.reduceLogSumExp);
    case L::kMatrixBandPart: return simple("matrixBandPart", "band_part", {{"lower", l.matrixBandPart->numLower}, {"upper", l.matrixBandPart->numUpper}});
    case L::kLowerTriangular: if (l.lowerTriangular->k < 0) break; return simple("lowerTriangular", "band_part", {{"lower", -1}, {"upper", l.lowerTriangular->k}});
    case L::kUpperTriangular: if (l.upperTriangular->k > 0 || l.upperTriangular->k < INT32_MIN) break; return simple("upperTriangular", "band_part", {{"lower", -l.upperTriangular->k}, {"upper", -1}});
    case L::kWhereBroadcastable: kinds.push_back("whereBroadcastable"); need(3, 3); op("select", {{"cond", flag(in[0])}, {"a", in[1]}, {"b", in[2]}}, out); return;
    case L::kLayerNormalization: {
        auto &p = *l.layerNormalization;
        Ints axes;
        for (size_t i = 0; i < p.normalizedShape.size(); i++) axes.push_back(-static_cast<int64_t>(i) - 1);
        Params a{{"axes", axes}, {"epsilon", p.eps}};
        if (p.gamma) a.push_back({"gamma", weights(p.gamma, p.normalizedShape)});
        if (p.beta) a.push_back({"beta", weights(p.beta, p.normalizedShape)});
        return simple("layerNormalization", "layer_norm", a);
    }
    case L::kNonMaximumSuppression: {
        auto &p = *l.NonMaximumSuppression;
        kinds.push_back("NonMaximumSuppression");
        need(2, 5);
        std::vector<std::string> names = out;
        names.resize(4);
        op("non_maximum_suppression", {{"boxes", in[0]}, {"scores", in[1]}, {"iou_threshold", in.size() > 2 ? Param(in[2]) : Param(p.iouThreshold)},
                                       {"score_threshold", in.size() > 3 ? Param(in[3]) : Param(p.scoreThreshold)},
                                       {"max_boxes", in.size() > 4 ? Param(in[4]) : Param(p.maxBoxes)}, {"per_class_suppression", p.perClassSuppression}}, names);
        return;
    }
    case L::kOneHot:
        kinds.push_back("oneHot");
        need(1, 2);
        op("one_hot", {{"indices", in[0]}, {"one_hot_vector_size", in.size() > 1 ? Param(in[1]) : Param(l.oneHot->oneHotVectorSize)}, {"axis", l.oneHot->axis},
                       {"on_value", l.oneHot->onValue}, {"off_value", l.oneHot->offValue}}, out);
        return;
    case L::kCumSum: return simple("cumSum", "cumsum", {{"axis", l.cumSum->axis}, {"exclusive", l.cumSum->excludeFinalSum}, {"reverse", l.cumSum->reverse}});
    case L::kRandomNormalStatic:
        kinds.push_back("randomNormalStatic");
        op("random_normal", {{"shape", ints(l.randomNormalStatic->outputShape)}, {"mean", l.randomNormalStatic->mean}, {"stddev", l.randomNormalStatic->stdDev},
                             {"seed", l.randomNormalStatic->seed}}, out);
        return;
    case L::kRandomUniformStatic:
        kinds.push_back("randomUniformStatic");
        op("random_uniform", {{"shape", ints(l.randomUniformStatic->outputShape)}, {"low", l.randomUniformStatic->minVal}, {"high", l.randomUniformStatic->maxVal},
                              {"seed", l.randomUniformStatic->seed}}, out);
        return;
    default: break;
    }
    fail("the layer '%s' is of a type (%d) that isn't supported", l.name.c_str(), l.layer_case);
}

Network translate(const std::vector<spec::NeuralNetworkLayer> &layers, const std::vector<spec::NeuralNetworkPreprocessing> &preprocessing,
                  const std::vector<NetworkInput> &inputs, const std::vector<std::string> &outputs) {
    Translator t;
    auto program = std::make_shared<mil::Program>();
    mil::Function &f = program->functions["main"];
    mil::Type any;
    any.kind = mil::Type::Tensor;
    any.dt = DT::F32;
    any.anyRank = true;
    for (auto &i : inputs) f.inputs.push_back({i.name, any});
    for (auto &p : preprocessing) {
        // An empty name means the only image
        const NetworkInput *in = nullptr;
        for (auto &i : inputs) if (p.featureName.empty() ? i.image && !in : i.name == p.featureName) in = &i;
        if (!in) fail("preprocessing is for '%s', which isn't an input", p.featureName.c_str());
        if (!p.scaler) fail("preprocessing with a mean image isn't supported");
        auto &s = *p.scaler;
        T_ bias = in->channels == 1 ? T_::of<float>({1, 1, 1}, {s.grayBias}) : in->channels == 3 ? T_::of<float>({3, 1, 1}, {in->blueFirst ? s.blueBias : s.redBias, s.greenBias, in->blueFirst ? s.redBias : s.blueBias})
                                                                                                    : T_();
        if (!bias) fail("preprocessing is for an input that isn't an image");
        std::string x = t.op("linear_activation", {{"x", in->name}, {"alpha", orElse(s.channelScale, 1.f)}, {"beta", 0.f}});
        t.op("add", {{"x", x}, {"y", bias}}, {in->name});
    }
    for (auto &l : layers) {
        size_t before = t.kinds.size();
        t.layer(l);
        if (t.kinds.size() != before + 1) fail("a layer has no type");
    }
    f.block = std::move(t.block);
    f.block.outputs = outputs;
    return {program, t.kinds};
}

}  // namespace cm
