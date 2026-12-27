// SPDX-License-Identifier: MIT OR Apache-2.0
// ML Programs from the protobuf form.
#include "mil.h"
#include "spec.h"

namespace cm::mil {

std::string Type::describe() const {
    switch (kind) {
    case Tensor: return std::string(nameOf(dt)) + " " + (anyRank ? "of any shape" : cm::describe(shape));
    case List: return "list of " + (inner.empty() ? "?" : inner[0].describe());
    case Tuple: return "tuple";
    case Dictionary: return "dictionary";
    case State: return "state of " + (inner.empty() ? "?" : inner[0].describe());
    default: return "nothing";
    }
}

namespace {

struct Reader {
    Blobs &blobs;
    int depth = 0;
    struct Deeper {
        int &d;
        explicit Deeper(int &depth) : d(depth) { if (++d > 100) fail("the model is nested too deeply"); }
        ~Deeper() { d--; }
    };

    Type type(const spec::ValueType *t) {
        Deeper deeper(depth);
        Type out;
        if (!t) return out;
        switch (t->type_case) {
        case spec::ValueType::kTensorType: {
            auto &s = *t->tensorType;
            out.kind = Type::Tensor;
            switch (s.dataType) {
            case spec::DataType_BOOL: out.dt = DT::Bool; break;
            case spec::DataType_STRING: out.dt = DT::Str; break;
            case spec::DataType_FLOAT16: out.dt = DT::F16; break;
            case spec::DataType_FLOAT32: out.dt = DT::F32; break;
            case spec::DataType_FLOAT64: out.dt = DT::F64; break;
            case spec::DataType_INT8: out.dt = DT::I8; break;
            case spec::DataType_INT16: out.dt = DT::I16; break;
            case spec::DataType_INT32: out.dt = DT::I32; break;
            case spec::DataType_INT64: out.dt = DT::I64; break;
            case spec::DataType_UINT8: out.dt = DT::U8; break;
            case spec::DataType_UINT16: out.dt = DT::U16; break;
            case spec::DataType_UINT32: out.dt = DT::U32; break;
            case spec::DataType_UINT64: out.dt = DT::U64; break;
            case spec::DataType_INT4: out.dt = DT::I8; out.bits = 4; break;
            case spec::DataType_UINT4: out.dt = DT::U8; out.bits = 4; break;
            case spec::DataType_UINT6: out.dt = DT::U8; out.bits = 6; break;
            case spec::DataType_UINT3: out.dt = DT::U8; out.bits = 3; break;
            case spec::DataType_UINT2: out.dt = DT::U8; out.bits = 2; break;
            case spec::DataType_UINT1: out.dt = DT::U8; out.bits = 1; break;
            default: fail("values of MIL data type %d aren't supported", s.dataType);
            }
            if (s.rank < 0) out.anyRank = true;
            for (auto &d : s.dimensions) {
                if (d.dimension_case == spec::Dimension::kConstant) {
                    if (d.constant->size > INT64_MAX) fail("a dimension is too large");
                    out.shape.push_back(static_cast<int64_t>(d.constant->size));
                } else {
                    if (d.unknown && d.unknown->variadic) out.anyRank = true;
                    out.shape.push_back(kUnknown);
                }
            }
            if (!out.anyRank && s.rank != static_cast<int64_t>(out.shape.size())) fail("a tensor type's rank is wrong");
            break;
        }
        case spec::ValueType::kListType:
            out.kind = Type::List;
            out.inner.push_back(type(t->listType->type.get()));
            if (auto &n = t->listType->length; n && n->constant && n->constant->size <= INT64_MAX)
                out.length = static_cast<int64_t>(n->constant->size);
            break;
        case spec::ValueType::kTupleType:
            out.kind = Type::Tuple;
            for (auto &i : t->tupleType->types) out.inner.push_back(type(&i));
            break;
        case spec::ValueType::kDictionaryType:
            out.kind = Type::Dictionary;
            out.inner = {type(t->dictionaryType->keyType.get()), type(t->dictionaryType->valueType.get())};
            break;
        case spec::ValueType::kStateType:
            out.kind = Type::State;
            out.inner.push_back(type(t->stateType->wrappedType.get()));
            break;
        default: fail("a value has no type");
        }
        return out;
    }

    template <class T, class V> static Tensor numbers(const Type &t, const V &values) {
        Tensor out(t.dt, t.shape);
        if (static_cast<int64_t>(values.size()) != out.count()) fail("a constant has the wrong number of values");
        withType(t.dt, [&](auto type) {
            auto *q = out.data<decltype(type)>();
            for (size_t i = 0; i < values.size(); i++) q[i] = convert<decltype(type)>(static_cast<T>(values[i]));
        });
        return out;
    }

    Tensor tensor(const Type &t, const spec::TensorValue &v) {
        for (int64_t d : t.shape) if (d < 0) fail("a constant's shape is not fixed");
        using V = spec::TensorValue;
        switch (v.value_case) {
        case V::kStrings: return Tensor::strings(t.shape, v.strings->values);
        case V::kFloats: return numbers<float>(t, v.floats->values);
        case V::kDoubles: return numbers<double>(t, v.doubles->values);
        case V::kInts: return numbers<int32_t>(t, v.ints->values);
        case V::kLongInts: return numbers<int64_t>(t, v.longInts->values);
        case V::kBools: return numbers<bool>(t, v.bools->values);
        case V::kBytes: {
            auto &b = v.bytes->values;
            if (t.dt == DT::Str) fail("a string constant has bytes");
            if (t.bits) return unpack(t.dt, t.bits, t.shape, b.p, b.n);
            Tensor out(t.dt, t.shape);
            if (out.bytes() != b.n) fail("a constant has the wrong number of bytes");
            if (b.n) memcpy(out.raw(), b.p, b.n);
            return out;
        }
        default:
            if (t.dt == DT::Str) return Tensor::strings(t.shape, {});
            Tensor out(t.dt, t.shape);
            if (out.count()) fail("a constant has no value");
            return out;
        }
    }

    ValueRef value(const spec::Value &v) {
        Deeper deeper(depth);
        auto out = std::make_shared<Value>();
        out->type = type(v.type.get());
        if (v.value_case == spec::Value::kBlobFileValue) {
            out->tensor = blobs.load(out->type, v.blobFileValue->fileName, v.blobFileValue->offset);
        } else if (v.value_case == spec::Value::kImmediateValue) {
            auto &i = *v.immediateValue;
            using I = spec::Value_ImmediateValue;
            if (i.value_case == I::kTensor && out->type.kind == Type::Tensor) out->tensor = tensor(out->type, *i.tensor);
            else if (i.value_case == I::kTuple) for (auto &x : i.tuple->values) out->items.push_back(*value(x));
            else if (i.value_case == I::kList) for (auto &x : i.list->values) out->items.push_back(*value(x));
            else if (i.value_case == I::kDictionary) for (auto &x : i.dictionary->values) {
                if (!x.key || !x.value) fail("a dictionary's entry has no key or value");
                out->items.push_back(*value(*x.key));
                out->items.push_back(*value(*x.value));
            } else fail("a constant's value doesn't have its type");
        } else fail("a constant has no value");
        return out;
    }

    NamedType named(const spec::NamedValueType &n) { return {n.name, type(n.type.get())}; }

    Block block(const spec::Block &b) {
        Deeper deeper(depth);
        Block out;
        for (auto &i : b.inputs) out.inputs.push_back(named(i));
        out.outputs = b.outputs;
        out.operations.reserve(b.operations.size());
        for (auto &o : b.operations) {
            Operation &op = out.operations.emplace_back();
            op.type = o.type;
            if (op.type.empty() || op.type[0] == '@') fail("an operation has a bad name");
            for (auto &[name, argument] : o.inputs) {
                auto &bindings = op.inputs.emplace_back(name, std::vector<Binding>()).second;
                for (auto &a : argument.arguments) {
                    Binding &binding = bindings.emplace_back();
                    if (a.binding_case == spec::Argument_Binding::kValue) binding.value = value(*a.value);
                    else binding.name = a.name;
                }
            }
            for (auto &n : o.outputs) op.outputs.push_back(named(n));
            for (auto &n : o.blocks) op.blocks.push_back(block(n));
            for (auto &[name, v] : o.attributes) op.attributes[name] = value(v);
        }
        return out;
    }
};

}  // namespace

std::shared_ptr<Program> fromSpec(const spec::Program &program, Blobs &blobs) {
    Reader reader{blobs};
    auto out = std::make_shared<Program>();
    for (auto &[name, f] : program.functions) {
        Function &function = out->functions[name];
        for (auto &i : f.inputs) function.inputs.push_back(reader.named(i));
        function.opset = f.opset;
        const spec::Block *body = nullptr;
        for (auto &[opset, b] : f.block_specializations) if (opset == f.opset) body = &b;
        if (!body) fail("function '%s' has no block for its opset '%s'", name.c_str(), f.opset.c_str());
        function.block = reader.block(*body);
    }
    if (out->functions.empty()) fail("the ML Program has no functions");
    return out;
}

}  // namespace cm::mil
