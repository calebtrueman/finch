// SPDX-License-Identifier: MIT OR Apache-2.0
// Neural networks, ML Programs and pipelines. The other kinds are in simple.cpp.
#include "layers.h"
#include "simple.h"

namespace cm {

DT arrayType(int32_t t) {
    switch (t) {
    case 65568: return DT::F32;
    case 65600: return DT::F64;
    case 65552: return DT::F16;
    case 131104: return DT::I32;
    case 131080: return DT::I8;
    default: return DT::Invalid;
    }
}

// A result as its description wants it
Feature conform(Feature f, const spec::FeatureType *type, const std::string &name) {
    if (!type) return f;
    using F = spec::FeatureType;
    auto number = [&] {
        if (f.kind == Feature::Int) return static_cast<double>(f.i);
        if (f.kind == Feature::Double) return f.d;
        if (f.kind == Feature::Array && f.t.count() == 1) return f.t.number(0);
        fail("the output '%s' isn't one number", name.c_str());
    };
    switch (type->Type_case) {
    case F::kDoubleType: return Feature::of(number());
    case F::kInt64Type: return f.kind == Feature::Int ? f : Feature::of(convert<int64_t>(number()));
    case F::kMultiArrayType: {
        DT to = arrayType(type->multiArrayType->dataType);
        if (f.kind == Feature::Int || f.kind == Feature::Double) f = Feature::of(Tensor::of<double>({1}, {number()}));
        if (f.kind != Feature::Array) fail("the output '%s' isn't an array", name.c_str());
        if (!f.t.rank()) f.t = f.t.reshaped({1});
        if (to == DT::Invalid) to = DT::F32;
        f.t = f.t.cast(to);
        return f;
    }
    case F::kImageType:
        if (f.kind == Feature::Array) f.kind = Feature::Image;
        if (f.kind != Feature::Image) fail("the output '%s' isn't an image", name.c_str());
        f.t = f.t.cast(DT::F32);
        return f;
    case F::kStringType:
        if (f.kind != Feature::String) fail("the output '%s' isn't a string", name.c_str());
        return f;
    case F::kDictionaryType:
        if (f.kind != Feature::Dictionary) fail("the output '%s' isn't a dictionary", name.c_str());
        return f;
    default: return f;
    }
}

static const Feature &given(const Features &in, const std::string &name) {
    auto i = in.find(name);
    if (i == in.end() || i->second.kind == Feature::None) fail("Feature %s is required but not specified.", name.c_str());
    return i->second;
}

Feature labelAt(const Labels &labels, int64_t i) {
    if (i < 0 || i >= labels.count()) fail("a class is out of range");
    return labels.type == DT::Str ? Feature::of(labels.strs()[static_cast<size_t>(i)]) : Feature::of(labels.integer(i));
}
void classified(const spec::ModelDescription &d, const Labels &labels, const std::vector<double> &p, Features &out) {
    if (static_cast<int64_t>(p.size()) != labels.count()) fail("there are %zu probabilities for %lld classes", p.size(), labels.count());
    if (p.empty()) fail("a classifier has no classes");
    if (!d.predictedFeatureName.empty()) out[d.predictedFeatureName] = labelAt(labels, std::max_element(p.begin(), p.end()) - p.begin());
    if (!d.predictedProbabilitiesName.empty())
        out[d.predictedProbabilitiesName] = Feature::of(mil::Dict{labels, Tensor::of<double>({labels.count()}, p)});
}

// ML Programs
class ProgramRunner : public Runner {
public:
    ProgramRunner(std::shared_ptr<const mil::Program> p, const std::string &function, const std::vector<spec::FeatureDescription> &out) : exec_(std::move(p), function) {
        for (auto &o : out) outputs_.push_back({o.name, o.type ? o.type->Type_case : 0});
        auto &names = exec_.function().block.outputs;
        for (auto &[name, kind] : outputs_) if (std::find(names.begin(), names.end(), name) == names.end())
            fail("the program doesn't compute the output '%s'", name.c_str());
    }
    Features run(const Features &in, const States &states) const override {
        std::map<std::string, mil::Any> values;
        for (auto &i : exec_.function().inputs) {
            mil::Any &v = values[i.name];
            if (i.type.kind == mil::Type::State) {
                auto s = states.find(i.name);
                if (s == states.end()) fail("The model has a state '%s', so a prediction needs one.", i.name.c_str());
                v.state = s->second;
                continue;
            }
            auto &f = given(in, i.name);
            switch (f.kind) {
            case Feature::Array: case Feature::Image: v.tensor = f.t; break;
            case Feature::Int: v.tensor = Tensor::scalar(f.i); break;
            case Feature::Double: v.tensor = Tensor::scalar(f.d); break;
            default: fail("the input '%s' isn't an array", i.name.c_str());
            }
            // An array of one value for a scalar, and every number as the program declares it
            if (!i.type.anyRank && i.type.shape.empty() && v.tensor.count() == 1) v.tensor = v.tensor.reshaped({});
            if (v.tensor.type != i.type.dt && i.type.kind == mil::Type::Tensor) v.tensor = v.tensor.cast(i.type.dt);
        }
        auto results = exec_.run(values);
        Features out;
        for (size_t k = 0; k < results.size(); k++) {
            auto &r = results[k];
            auto &name = exec_.function().block.outputs[k];
            if (r.dict) out[name] = Feature::of(*r.dict);
            else if (r.tensor.type == DT::Str && r.tensor.count() == 1) out[name] = Feature::of(r.tensor.strs()[0]);
            else if (r.tensor) out[name] = Feature::of(r.tensor);
            else fail("the output '%s' is of a kind that isn't supported", name.c_str());
        }
        return out;
    }

private:
    mil::Executable exec_;
    std::vector<std::pair<std::string, int>> outputs_;
};

// Neural networks
static Labels labels(int which, const std::unique_ptr<spec::StringVector> &s, const std::unique_ptr<spec::Int64Vector> &i) {
    if (which == 100 && s) return Tensor::strings({static_cast<int64_t>(s->vector.size())}, s->vector);
    if (which == 101 && i) return Tensor::of<int64_t>({static_cast<int64_t>(i->vector.size())}, i->vector);
    fail("a classifier has no class labels");
}
class NetworkRunner : public Runner {
public:
    template <class N> NetworkRunner(const N &n, const spec::ModelDescription &d)
        : five_(n.arrayInputShapeMapping == 0), fiveImages_(n.imageInputShapeMapping == 0) {
        for (auto &i : d.input) {
            NetworkInput in{i.name, false, 0, false};
            if (i.type && i.type->imageType) {
                auto c = i.type->imageType->colorSpace;
                in.image = true;
                in.channels = c == 20 || c == 30 ? 3 : 1;
                in.blueFirst = c == 30;
            }
            if (i.type) optional_[i.name] = i.type->isOptional ? defaultOf(*i.type) : Tensor();
            inputs_.push_back(in);
        }
        regressor_ = std::is_same_v<N, spec::NeuralNetworkRegressor>;
        for (auto &o : d.output) {
            if (o.type && o.type->multiArrayType) declared_[o.name] = o.type->multiArrayType->shape;
            if constexpr (std::is_same_v<N, spec::NeuralNetworkClassifier>)
                if (o.name == d.predictedFeatureName || o.name == d.predictedProbabilitiesName) continue;
            outputs_.push_back(o.name);
        }
        if constexpr (std::is_same_v<N, spec::NeuralNetworkClassifier>) {
            labels_ = labels(n.ClassLabels_case, n.stringClassLabels, n.int64ClassLabels);
            std::string from = n.labelProbabilityLayerName;
            if (from.empty() && !n.layers.empty() && !n.layers.back().output.empty()) from = n.layers.back().output[0];
            outputs_.push_back(from);
        }
        auto network = translate(n.layers, n.preprocessing, inputs_, outputs_);
        exec_ = std::make_unique<mil::Executable>(network.program, "main");
        description_ = {d.predictedFeatureName, d.predictedProbabilitiesName};
    }
    Features run(const Features &in, const States &) const override {
        std::map<std::string, mil::Any> values;
        for (auto &i : inputs_) {
            Tensor t;
            auto found = in.find(i.name);
            auto o = optional_.find(i.name);
            if ((found == in.end() || found->second.kind == Feature::None) && o != optional_.end() && o->second) t = o->second;
            else {
                auto &f = given(in, i.name);
                t = f.kind == Feature::Int ? Tensor::scalar(f.i) : f.kind == Feature::Double ? Tensor::scalar(f.d) : f.t;
            }
            if (!t) fail("the input '%s' isn't an array", i.name.c_str());
            t = t.cast(DT::F32);
            if (!t.rank()) t = t.reshaped({1});
            Shape s = t.shape;
            if (i.image ? fiveImages_ && s.size() == 4 : five_ && s.size() == 3) s.insert(s.begin(), 5 - s.size(), 1);
            else if (!i.image && five_ && s.size() == 1) s = {1, 1, s[0], 1, 1};
            values[i.name].tensor = t.reshaped(s);
        }
        auto results = exec_->run(values);
        Features out;
        for (size_t k = 0; k < results.size(); k++) {
            Tensor t = results[k].tensor;
            if (labels_ && k + 1 == results.size()) {
                std::vector<double> p;
                for (int64_t i = 0; i < t.count(); i++) p.push_back(t.number(i));
                spec::ModelDescription d;
                d.predictedFeatureName = description_.first;
                d.predictedProbabilitiesName = description_.second;
                classified(d, labels_, p, out);
                break;
            }
            // Five axes, unless the description names the same ones without some of length 1
            if (five_) {
                Shape s = t.shape;
                if (s.size() < 5) s.insert(s.begin(), 5 - s.size(), 1);
                if (auto d = declared_.find(outputs_[k]); d != declared_.end() && !d->second.empty() && longer(d->second) == longer(s)) s = d->second;
                t = t.reshaped(s);
            }
            // A regressor's number is still an array
            if (regressor_) t = t.cast(DT::F64);
            out[outputs_[k]] = Feature::of(t);
        }
        return out;
    }

private:
    static Shape longer(const Shape &s) {
        Shape r;
        for (auto d : s) if (d != 1) r.push_back(d);
        return r;
    }
    static Tensor defaultOf(const spec::FeatureType &t) {
        if (!t.multiArrayType) fail("an optional input isn't an array");
        auto &a = *t.multiArrayType;
        Tensor v(DT::F32, a.shape);
        double d = a.defaultOptionalValue_case == 41 ? a.intDefaultValue : a.defaultOptionalValue_case == 51 ? static_cast<double>(a.floatDefaultValue)
                                                                                                               : a.doubleDefaultValue;
        for (int64_t i = 0; i < v.count(); i++) v.data<float>()[i] = static_cast<float>(d);
        return v;
    }
    bool five_, fiveImages_, regressor_ = false;
    std::map<std::string, Shape> declared_;
    std::vector<NetworkInput> inputs_;
    std::map<std::string, Tensor> optional_;
    std::vector<std::string> outputs_;
    Labels labels_;
    std::pair<std::string, std::string> description_;
    std::unique_ptr<mil::Executable> exec_;
};

// One model after the other
class PipelineRunner : public Runner {
public:
    PipelineRunner(const spec::Pipeline &p, const std::string &folder, Host *host) {
        if (p.models.empty()) fail("a pipeline has no models");
        for (auto &m : p.models) models_.push_back(makeRunner(m, folder, "", host));
    }
    Features run(const Features &in, const States &states) const override {
        Features all = in;
        for (auto &m : models_) for (auto &[name, f] : m->run(all, states)) all[name] = f;
        return all;
    }
private:
    std::vector<std::unique_ptr<Runner>> models_;
};

// Gives a model's outputs as its description says, and only those
class Described : public Runner {
public:
    Described(std::unique_ptr<Runner> r, std::vector<std::pair<std::string, const spec::FeatureType *>> outputs) : inner_(std::move(r)) {
        for (auto &[name, type] : outputs) {
            spec::FeatureType t;
            if (type) {
                t.Type_case = type->Type_case;
                if (type->multiArrayType) {
                    t.multiArrayType = std::make_unique<spec::ArrayFeatureType>();
                    t.multiArrayType->dataType = type->multiArrayType->dataType;
                }
            }
            outputs_.push_back({name, std::move(t)});
        }
    }
    Features run(const Features &in, const States &states) const override {
        Features from = inner_->run(in, states), out;
        for (auto &[name, type] : outputs_) {
            auto f = from.find(name);
            if (f == from.end()) fail("the model gave no '%s'", name.c_str());
            out[name] = conform(std::move(f->second), &type, name);
        }
        return out;
    }
private:
    std::unique_ptr<Runner> inner_;
    std::vector<std::pair<std::string, spec::FeatureType>> outputs_;
};
static std::unique_ptr<Runner> described(std::unique_ptr<Runner> r, const std::vector<spec::FeatureDescription> &outputs) {
    std::vector<std::pair<std::string, const spec::FeatureType *>> o;
    for (auto &d : outputs) o.push_back({d.name, d.type.get()});
    return std::make_unique<Described>(std::move(r), o);
}

std::unique_ptr<Runner> makeRunner(std::shared_ptr<const mil::Program> program, const spec::ModelDescription &d, const std::string &function) {
    std::string name = function.empty() ? d.defaultFunctionName : function;
    if (name.empty()) name = "main";
    auto *out = &d.output;
    if (!d.functions.empty()) {
        out = nullptr;
        for (auto &f : d.functions) if (f.name == name) out = &f.output;
        if (!out) fail("the model has no function '%s'", name.c_str());
    } else if (!function.empty() && !program->functions.count(name)) fail("the model has no function '%s'", name.c_str());
    if (!program->functions.count(name) && program->functions.size() == 1) name = program->functions.begin()->first;
    return described(std::make_unique<ProgramRunner>(std::move(program), name, *out), *out);
}

std::unique_ptr<Runner> makeRunner(const spec::Model &m, const std::string &folder, const std::string &function, Host *host) {
    static const spec::ModelDescription none;
    auto &d = m.description ? *m.description : none;
    using M = spec::Model;
    std::unique_ptr<Runner> r;
    switch (m.Type_case) {
    case M::kMlProgram: {
        mil::Blobs blobs(folder);
        return makeRunner(mil::fromSpec(*m.mlProgram, blobs), d, function);
    }
    case M::kNeuralNetwork: r = std::make_unique<NetworkRunner>(*m.neuralNetwork, d); break;
    case M::kNeuralNetworkClassifier: r = std::make_unique<NetworkRunner>(*m.neuralNetworkClassifier, d); break;
    case M::kNeuralNetworkRegressor: r = std::make_unique<NetworkRunner>(*m.neuralNetworkRegressor, d); break;
    case M::kPipeline: r = std::make_unique<PipelineRunner>(*m.pipeline, folder, host); break;
    case M::kPipelineClassifier: if (m.pipelineClassifier->pipeline) r = std::make_unique<PipelineRunner>(*m.pipelineClassifier->pipeline, folder, host); break;
    case M::kPipelineRegressor: if (m.pipelineRegressor->pipeline) r = std::make_unique<PipelineRunner>(*m.pipelineRegressor->pipeline, folder, host); break;
    case M::kCustomModel: if (host) return host->custom(m); break;
    default: r = simpleRunner(m); break;
    }
    if (!r) fail("models of this type (%d) aren't supported", m.Type_case);
    // (a regressor's network gives its number as an array)
    if (m.Type_case == M::kNeuralNetworkRegressor) return r;
    return described(std::move(r), d.output);
}

}  // namespace cm
