// SPDX-License-Identifier: MIT OR Apache-2.0
// ML Programs: MIL's types, values and operations, read from the protobuf form (.mlmodel,
// .mlpackage) or from the text form that compiled models hold (model.mil).
#pragma once
#include "tensor.h"
#include <map>

namespace spec { struct Program; }

namespace cm::mil {

constexpr int64_t kUnknown = -1;

struct Type {
    enum Kind : uint8_t { None, Tensor, List, Tuple, Dictionary, State } kind = None;
    DT dt = DT::Invalid;
    int bits = 0;                 // of a sub-byte integer, which is held in a byte
    Shape shape;                  // kUnknown where a size is flexible
    bool anyRank = false;
    bool loose = false;           // any type: what an operation gives is cast to dt
    std::vector<Type> inner;      // a list's or state's type, a tuple's, a dictionary's two
    int64_t length = kUnknown;    // of a list
    std::string describe() const;
};

struct Value {
    Type type;
    cm::Tensor tensor;
    std::vector<Value> items;     // of a list or tuple; keys and values in turn of a dictionary
};
using ValueRef = std::shared_ptr<const Value>;

struct NamedType { std::string name; Type type; };
struct Binding { std::string name; ValueRef value; };    // one or the other
struct Block;
struct Operation {
    std::string type;
    std::vector<std::pair<std::string, std::vector<Binding>>> inputs;
    std::vector<NamedType> outputs;
    std::vector<Block> blocks;
    std::map<std::string, ValueRef> attributes;
    const std::vector<Binding> *input(const std::string &name) const {
        for (auto &i : inputs) if (i.first == name) return &i.second;
        return nullptr;
    }
};
struct Block {
    std::vector<NamedType> inputs;
    std::vector<std::string> outputs;
    std::vector<Operation> operations;
};
struct Function {
    std::vector<NamedType> inputs;
    std::string opset;
    Block block;
};
struct Program { std::map<std::string, Function> functions; };

// The weight files next to a model ("@model_path/weights/weight.bin"), mapped as asked for.
class Blobs {
public:
    explicit Blobs(std::string folder) : folder_(std::move(folder)) {}
    void add(const std::string &path, Bytes bytes, std::shared_ptr<const void> owner);  // in memory
    cm::Tensor load(const Type &type, const std::string &path, uint64_t offset);
    // Every blob file of a model in memory, by path
private:
    struct File { Bytes bytes; std::shared_ptr<const void> owner; };
    const File &file(const std::string &path);
    std::string folder_;
    std::map<std::string, File> files_;
};

std::shared_ptr<Program> fromSpec(const spec::Program &program, Blobs &blobs);
std::shared_ptr<Program> fromText(const char *text, size_t length, Blobs &blobs);

// Packed bits (least significant first), as values of a byte each.
cm::Tensor unpack(DT into, int bits, const Shape &shape, const uint8_t *p, size_t bytes);

// Reads a whole file, mapped. Throws when it can't be read.
Bytes mapFile(const std::string &path, std::shared_ptr<const void> &owner);

}  // namespace cm::mil
