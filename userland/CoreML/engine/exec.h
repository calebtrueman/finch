// SPDX-License-Identifier: MIT OR Apache-2.0
// Runs ML Programs. Preparing a function checks everything that can be checked before any
// input is known: an operation, parameter or mode that isn't supported is an error then.
#pragma once
#include "kernels.h"
#include "mil.h"
#include <mutex>

namespace cm::mil {

struct Dict { cm::Tensor keys, values; };       // keys: strings or int64; values: numbers
struct StateBox { cm::Tensor value; };          // storage that stays where it is
struct Any {
    cm::Tensor tensor;
    std::shared_ptr<std::vector<cm::Tensor>> list;
    std::shared_ptr<StateBox> state;
    std::shared_ptr<Dict> dict;
};

class Ctx;
struct OpInfo {
    const char *name;
    // The inputs: "x ?axis mode:a|b": ? marks optional ones, and a list after the colon the
    // values that a parameter (which then has to be a constant) may have.
    const char *inputs;
    void (*run)(Ctx &);
};
const OpInfo *findOp(const std::string &name);

struct Ref { int slot = -1; Any constant; };
struct Node;
struct Plan { std::vector<int> inputs; std::vector<Ref> outputs; std::vector<Node> nodes; };
struct Arg { std::string name; std::vector<Ref> refs; cm::Tensor wide; /* a constant as fp32 */ };
struct Node {
    const OpInfo *info = nullptr;
    const Operation *op = nullptr;
    std::vector<Arg> args;
    std::vector<int> outputs;
    std::vector<Type> types;
    std::vector<Plan> blocks;
    std::vector<int> drop;          // slots that nothing reads afterwards
};

class Executable {
public:
    Executable(std::shared_ptr<const Program> program, const std::string &function);
    const Function &function() const { return *function_; }
    // Every operation, in order, for those who ask what a model is made of
    std::vector<Any> run(const std::map<std::string, Any> &inputs) const;

private:
    friend class Ctx;
    using Scope = std::map<std::string, Ref>;
    void prepare(const Block &block, Plan &plan, std::vector<Scope> &scopes, int depth);
    void execute(const Plan &plan, std::vector<Any> &frame) const;
    std::shared_ptr<const Program> program_;
    const Function *function_;
    Plan plan_;
    int slots_ = 0;
};

// What an operation sees of its inputs and results.
class Ctx {
public:
    Ctx(const Executable &e, const Node &n, std::vector<Any> &frame) : exec(e), node(n), frame_(frame) {}
    bool has(const char *name) const { return find(name) != nullptr; }
    const cm::Tensor &in(const char *name) const;           // any type
    cm::Tensor opt(const char *name) const { return has(name) ? in(name) : cm::Tensor(); }
    cm::Tensor f32(const char *name) const;                 // a tensor of numbers as fp32
    cm::Tensor optF32(const char *name) const { return has(name) ? f32(name) : cm::Tensor(); }
    cm::Tensor take(const char *name);                      // to change: a copy unless no one else needs it
    const Any &any(const char *name) const;
    std::vector<cm::Tensor> tensors(const char *name) const;
    std::vector<Any> anys(const char *name) const;
    int64_t i(const char *name, int64_t missing) const;
    double d(const char *name, double missing) const;
    bool b(const char *name, bool missing) const { return i(name, missing) != 0; }
    std::string s(const char *name, const char *missing) const;
    std::vector<int64_t> ints(const char *name, std::vector<int64_t> missing = {}) const;

    size_t outputs() const { return node.outputs.size(); }
    DT want(size_t k = 0) const;                             // the declared element type
    // A result. Numbers computed as fp32 for an fp16 result are rounded here.
    void out(cm::Tensor t, size_t k = 0);
    void outAny(Any a, size_t k = 0);
    std::vector<Any> block(size_t index, const std::vector<Any> &inputs);
    void finish() const;                                     // every result was given

    const Executable &exec;
    const Node &node;

private:
    const Arg *find(const char *name) const;
    const Any &value(const Ref &r) const { return r.slot < 0 ? r.constant : frame_[static_cast<size_t>(r.slot)]; }
    std::vector<Any> &frame_;
};

// Whether a value is what was declared for it; describes the difference otherwise.
std::string mismatch(const Any &value, const Type &type);

}  // namespace cm::mil
