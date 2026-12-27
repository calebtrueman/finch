// SPDX-License-Identifier: MIT OR Apache-2.0
// Models of every kind, as something that turns named features into named features.
#pragma once
#include "exec.h"
#include "spec.h"

namespace cm {

struct Feature {
    enum Kind : uint8_t { None, Int, Double, String, Array, Dictionary, Sequence, Image } kind = None;
    int64_t i = 0;
    double d = 0;
    std::string s;
    Tensor t;                 // of an array, a sequence, or an image: fp32 [1, channels, height, width], 0...255
    mil::Dict dict;
    static Feature of(int64_t v) { Feature f; f.kind = Int; f.i = v; return f; }
    static Feature of(double v) { Feature f; f.kind = Double; f.d = v; return f; }
    static Feature of(std::string v) { Feature f; f.kind = String; f.s = std::move(v); return f; }
    static Feature of(Tensor v) { Feature f; f.kind = Array; f.t = std::move(v); return f; }
    static Feature of(mil::Dict v) { Feature f; f.kind = Dictionary; f.dict = std::move(v); return f; }
};
using Features = std::map<std::string, Feature>;
using States = std::map<std::string, std::shared_ptr<mil::StateBox>>;

// What only the framework can do: models written by an app
struct Host {
    virtual ~Host() = default;
    virtual std::unique_ptr<class Runner> custom(const spec::Model &model) = 0;
};

class Runner {
public:
    virtual ~Runner() = default;
    virtual Features run(const Features &in, const States &states) const = 0;
};

// function: the ML Program's one to run, or none for the default one. folder: where the weights are.
std::unique_ptr<Runner> makeRunner(const spec::Model &model, const std::string &folder, const std::string &function, Host *host);
std::unique_ptr<Runner> makeRunner(std::shared_ptr<const mil::Program> program, const spec::ModelDescription &description, const std::string &function);

// The element type of a MLMultiArrayDataType, and of a description's array
DT arrayType(int32_t dataType);

using Labels = Tensor;        // strings or int64

}  // namespace cm
