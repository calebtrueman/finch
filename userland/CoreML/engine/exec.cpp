// SPDX-License-Identifier: MIT OR Apache-2.0
#include "exec.h"
#include <algorithm>
#include <set>

namespace cm::mil {

std::string mismatch(const Any &v, const Type &type) {
    switch (type.kind) {
    case Type::Tensor: {
        const cm::Tensor &t = v.tensor;
        if (!t) return "isn't a tensor";
        if (t.type != type.dt) return std::string("has the type ") + nameOf(t.type) + ", not " + nameOf(type.dt);
        if (type.anyRank) return "";
        bool same = t.rank() == type.shape.size();
        for (size_t i = 0; same && i < t.rank(); i++) same = type.shape[i] == kUnknown || type.shape[i] == t.shape[i];
        return same ? "" : "has the shape [" + cm::describe(t.shape) + "], not that of " + type.describe();
    }
    case Type::List: return v.list ? "" : "isn't a list";
    case Type::State: return v.state ? mismatch({v.state->value, {}, {}, {}}, type.inner.at(0)) : "isn't a state";
    case Type::Dictionary: return v.dict ? "" : "isn't a dictionary";
    default: return "has a type that isn't supported";
    }
}

// The parameters that an operation accepts, from its description
struct Input { std::string name; bool optional; std::set<std::string> allowed; };
static std::vector<Input> parseInputs(const char *p) {
    std::vector<Input> inputs;
    while (*p) {
        while (*p == ' ') p++;
        if (!*p) break;
        Input i{};
        if (*p == '?') i.optional = true, p++;
        while (*p && *p != ' ' && *p != ':') i.name += *p++;
        while (*p == ':' || *p == '|') {
            p++;
            std::string v;
            while (*p && *p != ' ' && *p != '|') v += *p++;
            i.allowed.insert(v);
        }
        inputs.push_back(i);
    }
    return inputs;
}

static Any fromValue(const Value &v) {
    if (v.type.kind != Type::Tensor) {
        if (v.type.kind == Type::Tuple || v.type.kind == Type::List) {
            Any a;
            a.list = std::make_shared<std::vector<cm::Tensor>>();
            for (auto &i : v.items) a.list->push_back(i.tensor);
            return a;
        }
        fail("a constant of the type %s isn't supported", v.type.describe().c_str());
    }
    return {v.tensor, {}, {}, {}};
}

Executable::Executable(std::shared_ptr<const Program> program, const std::string &name) : program_(std::move(program)) {
    auto f = program_->functions.find(name);
    if (f == program_->functions.end()) fail("the program has no function '%s'", name.c_str());
    function_ = &f->second;
    std::vector<Scope> scopes(1);
    for (auto &i : function_->inputs) {
        if (i.type.kind != Type::Tensor && i.type.kind != Type::State) fail("the input '%s' has a type that isn't supported", i.name.c_str());
        plan_.inputs.push_back(slots_);
        if (!scopes[0].emplace(i.name, Ref{slots_++, {}}).second) fail("two inputs are named '%s'", i.name.c_str());
    }
    prepare(function_->block, plan_, scopes, 0);
}

// Slots that a block reads
static void uses(const Plan &plan, std::set<int> &out) {
    for (auto &n : plan.nodes) {
        for (auto &a : n.args) for (auto &r : a.refs) if (r.slot >= 0) out.insert(r.slot);
        for (auto &b : n.blocks) uses(b, out);
    }
    for (auto &r : plan.outputs) if (r.slot >= 0) out.insert(r.slot);
}

void Executable::prepare(const Block &block, Plan &plan, std::vector<Scope> &scopes, int depth) {
    if (depth > 32) fail("blocks are nested too deeply");
    auto lookup = [&](const std::string &name) -> const Ref & {
        for (size_t i = scopes.size(); i-- > 0;) {
            auto found = scopes[i].find(name);
            if (found != scopes[i].end()) return found->second;
        }
        fail("nothing is named '%s'", name.c_str());
    };
    std::set<int> own;
    for (auto &op : block.operations) {
        const std::string label = op.outputs.empty() ? op.type : op.type + " '" + op.outputs[0].name + "'";
        if (op.type == "const") {
            auto v = op.attributes.find("val");
            if (v == op.attributes.end() || !v->second || op.outputs.size() != 1) fail("%s has no value", label.c_str());
            Any a = fromValue(*v->second);
            if (a.tensor) {
                std::string wrong = mismatch(a, op.outputs[0].type);
                if (!wrong.empty()) fail("%s %s", label.c_str(), wrong.c_str());
            }
            scopes.back()[op.outputs[0].name] = Ref{-1, a};
            continue;
        }
        const OpInfo *info = findOp(op.type);
        if (!info) fail("the operation '%s' isn't supported", op.type.c_str());
        Node node;
        node.info = info;
        node.op = &op;
        std::vector<Input> known = parseInputs(info->inputs);
        auto accept = [&](const std::string &name, std::vector<Ref> refs) {
            auto k = std::find_if(known.begin(), known.end(), [&](const Input &i) { return i.name == name; });
            if (k == known.end()) fail("%s has the parameter '%s', which isn't supported", label.c_str(), name.c_str());
            if (!k->allowed.empty()) {
                if (refs.size() != 1 || refs[0].slot >= 0 || refs[0].constant.tensor.type != DT::Str || refs[0].constant.tensor.count() != 1)
                    fail("the parameter '%s' of %s isn't a constant string", name.c_str(), label.c_str());
                const std::string &v = refs[0].constant.tensor.strs()[0];
                if (!k->allowed.count(v)) fail("%s has '%s' for '%s', which isn't supported", label.c_str(), v.c_str(), name.c_str());
            }
            for (auto &a : node.args) if (a.name == name) fail("%s has two of the parameter '%s'", label.c_str(), name.c_str());
            node.args.push_back({name, std::move(refs), {}});
        };
        for (auto &[name, bindings] : op.inputs) {
            std::vector<Ref> refs;
            for (auto &b : bindings) refs.push_back(b.value ? Ref{-1, fromValue(*b.value)} : lookup(b.name));
            accept(name, refs);
        }
        for (auto &[name, value] : op.attributes) {
            // (older constexpr operations keep their inputs in attributes)
            bool input = std::any_of(known.begin(), known.end(), [&, n = &name](const Input &i) { return i.name == *n; });
            if (input && value && !op.input(name)) accept(name, {Ref{-1, fromValue(*value)}});
        }
        for (auto &k : known) if (!k.optional && std::none_of(node.args.begin(), node.args.end(), [&](const Arg &a) { return a.name == k.name; }))
            fail("%s has no '%s'", label.c_str(), k.name.c_str());
        for (auto &a : node.args) if (a.refs.size() == 1 && a.refs[0].slot < 0 && a.refs[0].constant.tensor
            && (a.refs[0].constant.tensor.type == DT::F16)) a.wide = a.refs[0].constant.tensor.cast(DT::F32);

        for (auto &b : op.blocks) {
            scopes.emplace_back();
            Plan inner;
            for (auto &i : b.inputs) {
                inner.inputs.push_back(slots_);
                scopes.back()[i.name] = Ref{slots_++, {}};
            }
            prepare(b, inner, scopes, depth + 1);
            scopes.pop_back();
            node.blocks.push_back(std::move(inner));
        }
        size_t blocks = op.type == "cond" || op.type == "while_loop" ? 2 : 0;
        if (node.blocks.size() != blocks) fail("%s has %zu blocks", label.c_str(), node.blocks.size());

        for (auto &o : op.outputs) node.types.push_back(o.type);
        if (op.type.compare(0, 10, "constexpr_") == 0) {
            // Worked out once
            std::vector<Any> frame(op.outputs.size());
            for (size_t k = 0; k < op.outputs.size(); k++) node.outputs.push_back(static_cast<int>(k));
            for (auto &a : node.args) for (auto &r : a.refs) if (r.slot >= 0) fail("%s has an input that isn't constant", label.c_str());
            Ctx ctx(*this, node, frame);
            info->run(ctx);
            ctx.finish();
            for (size_t k = 0; k < frame.size(); k++) scopes.back()[op.outputs[k].name] = Ref{-1, frame[k]};
            continue;
        }
        for (auto &o : op.outputs) {
            node.outputs.push_back(slots_);
            own.insert(slots_);
            scopes.back()[o.name] = Ref{slots_++, {}};
        }
        plan.nodes.push_back(std::move(node));
        if (slots_ > 10000000) fail("the program is too large");
    }
    for (auto &o : block.outputs) plan.outputs.push_back(lookup(o));
    // Which values each node uses last: only this block's own
    for (int s : plan.inputs) own.insert(s);
    std::set<int> later;
    for (auto &r : plan.outputs) if (r.slot >= 0) later.insert(r.slot);
    for (size_t i = plan.nodes.size(); i-- > 0;) {
        Node &n = plan.nodes[i];
        std::set<int> now(n.outputs.begin(), n.outputs.end());
        for (auto &a : n.args) for (auto &r : a.refs) if (r.slot >= 0) now.insert(r.slot);
        for (auto &b : n.blocks) uses(b, now);
        for (int s : now) if (own.count(s) && later.insert(s).second) n.drop.push_back(s);
    }
}

void Executable::execute(const Plan &plan, std::vector<Any> &frame) const {
    for (auto &n : plan.nodes) {
        Ctx ctx(*this, n, frame);
        try {
            n.info->run(ctx);
            ctx.finish();
        } catch (const Error &e) {
            fail("%s%s%s%s: %s", n.op->type.c_str(), n.op->outputs.empty() ? "" : " '",
                 n.op->outputs.empty() ? "" : n.op->outputs[0].name.c_str(), n.op->outputs.empty() ? "" : "'", e.what());
        }
        for (int s : n.drop) frame[static_cast<size_t>(s)] = {};
    }
}

std::vector<Any> Executable::run(const std::map<std::string, Any> &inputs) const {
    std::vector<Any> frame(static_cast<size_t>(slots_));
    for (size_t i = 0; i < function_->inputs.size(); i++) {
        auto &want = function_->inputs[i];
        auto v = inputs.find(want.name);
        if (v == inputs.end()) fail("the input '%s' is missing", want.name.c_str());
        std::string wrong = mismatch(v->second, want.type);
        if (!wrong.empty()) fail("the input '%s' %s", want.name.c_str(), wrong.c_str());
        frame[static_cast<size_t>(plan_.inputs[i])] = v->second;
    }
    execute(plan_, frame);
    std::vector<Any> out;
    for (auto &r : plan_.outputs) out.push_back(r.slot < 0 ? r.constant : frame[static_cast<size_t>(r.slot)]);
    return out;
}

const Arg *Ctx::find(const char *name) const {
    for (auto &a : node.args) if (a.name == name) return &a;
    return nullptr;
}
const Any &Ctx::any(const char *name) const {
    const Arg *a = find(name);
    if (!a || a->refs.size() != 1) fail("the parameter '%s' is missing", name);
    return value(a->refs[0]);
}
const cm::Tensor &Ctx::in(const char *name) const {
    const Any &a = any(name);
    if (!a.tensor) fail("the parameter '%s' isn't a tensor", name);
    return a.tensor;
}
cm::Tensor Ctx::f32(const char *name) const {
    const Arg *a = find(name);
    if (a && a->wide) return a->wide;
    return in(name).cast(DT::F32);
}
cm::Tensor Ctx::take(const char *name) {
    const Arg *a = find(name);
    cm::Tensor t = in(name);
    if (a && a->refs[0].slot >= 0) {
        int slot = a->refs[0].slot, seen = 0;
        for (auto &o : node.args) for (auto &r : o.refs) seen += r.slot == slot;
        if (seen == 1 && std::find(node.drop.begin(), node.drop.end(), slot) != node.drop.end()) {
            frame_[static_cast<size_t>(slot)] = {};
            if (t.sole()) return t;
        }
    }
    return t.copy();
}
std::vector<Any> Ctx::anys(const char *name) const {
    const Arg *a = find(name);
    if (!a) fail("the parameter '%s' is missing", name);
    std::vector<Any> out;
    if (a->refs.size() == 1 && value(a->refs[0]).list) {
        for (auto &t : *value(a->refs[0]).list) out.push_back({t, {}, {}, {}});
        return out;
    }
    for (auto &r : a->refs) out.push_back(value(r));
    return out;
}
std::vector<cm::Tensor> Ctx::tensors(const char *name) const {
    std::vector<cm::Tensor> out;
    for (auto &a : anys(name)) {
        if (!a.tensor) fail("the parameter '%s' has something that isn't a tensor", name);
        out.push_back(a.tensor);
    }
    return out;
}
// Sizes, offsets and counts: held to 32 bits, so that products of two of them can't overflow
static int64_t moderate(int64_t v, const char *name) {
    if (v > (int64_t(1) << 31) || v < -(int64_t(1) << 31)) fail("the parameter '%s' is out of range", name);
    return v;
}
int64_t Ctx::i(const char *name, int64_t missing) const {
    if (!has(name)) return missing;
    const cm::Tensor &t = in(name);
    if (t.count() != 1) fail("the parameter '%s' isn't a single value", name);
    return moderate(t.integer(0), name);
}
double Ctx::d(const char *name, double missing) const {
    if (!has(name)) return missing;
    const cm::Tensor &t = in(name);
    if (t.count() != 1) fail("the parameter '%s' isn't a single value", name);
    return t.number(0);
}
std::string Ctx::s(const char *name, const char *missing) const {
    if (!has(name)) return missing;
    const cm::Tensor &t = in(name);
    if (t.type != DT::Str || t.count() != 1) fail("the parameter '%s' isn't a string", name);
    return t.strs()[0];
}
std::vector<int64_t> Ctx::ints(const char *name, std::vector<int64_t> missing) const {
    if (!has(name)) return missing;
    std::vector<int64_t> all;
    for (auto &t : tensors(name)) for (auto v : t.integers()) all.push_back(moderate(v, name));
    return all;
}

DT Ctx::want(size_t k) const {
    if (k >= node.types.size()) fail("there are fewer results than expected");
    const Type &t = node.types[k];
    return t.kind == Type::Tensor ? t.dt : DT::Invalid;
}
void Ctx::out(cm::Tensor t, size_t k) {
    if ((want(k) == DT::F16 && t.type == DT::F32) || node.types[k].loose) t = t.cast(want(k));
    outAny({std::move(t), {}, {}, {}}, k);
}
void Ctx::outAny(Any a, size_t k) {
    if (k >= node.outputs.size()) fail("there are fewer results than expected");
    std::string wrong = mismatch(a, node.types[k]);
    if (!wrong.empty()) fail("the result %s", wrong.c_str());
    frame_[static_cast<size_t>(node.outputs[k])] = std::move(a);
}
void Ctx::finish() const {
    for (int s : node.outputs) {
        const Any &a = frame_[static_cast<size_t>(s)];
        if (!a.tensor && !a.list && !a.state && !a.dict) fail("there are more results than expected");
    }
}
std::vector<Any> Ctx::block(size_t index, const std::vector<Any> &inputs) {
    const Plan &p = node.blocks.at(index);
    if (inputs.size() != p.inputs.size()) fail("a block has %zu inputs, not %zu", p.inputs.size(), inputs.size());
    for (size_t k = 0; k < inputs.size(); k++) frame_[static_cast<size_t>(p.inputs[k])] = inputs[k];
    exec.execute(p, frame_);
    std::vector<Any> out;
    for (auto &r : p.outputs) out.push_back(value(r));
    return out;
}

}  // namespace cm::mil
