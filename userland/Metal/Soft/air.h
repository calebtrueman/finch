// SPDX-License-Identifier: MIT OR Apache-2.0
// AIR, the form Metal's compiler leaves shaders in: an LLVM bitcode module, read into
// memory (bitcode.cpp). Only what that compiler writes is read; anything else is an error.
#pragma once
#include <cstdint>
#include <map>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>

namespace air {

struct Error : std::runtime_error { using std::runtime_error::runtime_error; };

struct Type {
    enum Kind { Void, Half, BFloat, Float, Double, Int, Pointer, Array, Vector, Struct, Function, Label, Metadata, Token, Opaque } kind = Void;
    uint32_t bits = 0;               // Int
    uint32_t space = 0;              // Pointer
    uint64_t count = 0;              // Array, Vector
    bool packed = false;             // Struct
    std::vector<Type *> elements;    // Array and Vector: one; Pointer: one or none; Function: the result, then the parameters
    std::string name;
    // In memory, as AIR's data layout has it.
    uint64_t size = 0, align = 1;    // (size: with the padding at its end)
    std::vector<uint64_t> offsets;   // Struct
    bool sized = false;

    bool isFloat() const { return kind == Half || kind == BFloat || kind == Float || kind == Double; }
    Type *element() const { return elements.empty() ? nullptr : elements[0]; }
};

struct Function;
struct Global;
struct Value;

struct Instruction {
    enum Op { Binary, Negate, Cast, GEP, Select, ExtractElement, InsertElement, Shuffle, Compare, Return, Branch, Switch, Unreachable, Phi, Alloca,
              Load, Store, ExtractValue, InsertValue, Call, Freeze, Fence } op;
    uint32_t code = 0;               // the operator, cast or predicate, as bitcode numbers them
    std::vector<Value *> operands;   // Call: the callee last
    std::vector<uint32_t> blocks;    // Branch, Switch: where to; Phi: where each operand comes from
    std::vector<uint32_t> indices;   // ExtractValue, InsertValue
    Type *type = nullptr;            // GEP: what it indexes; Alloca: what it makes room for
    uint32_t align = 0;
};

struct Value {
    enum Kind { Argument, Result, Integer, FloatBits, Null, Undef, Aggregate, Expression, GlobalRef, FunctionRef, MetadataRef, Placeholder } kind = Undef;
    Type *type = nullptr;
    uint64_t bits = 0;               // Integer, FloatBits (in the type's own format); Argument: which
    std::vector<Value *> elements;   // Aggregate
    std::unique_ptr<Instruction> instruction;   // Result, Expression
    Global *global = nullptr;
    Function *function = nullptr;
};

struct Block { std::vector<Value *> instructions; };

struct Function {
    std::string name;
    Type *type = nullptr;
    bool declared = false, exported = false;     // (exported: other modules may call it by its name)
    std::vector<Value *> arguments;
    std::vector<Block> blocks;
};

struct Global {
    std::string name;
    Type *type = nullptr;            // of what it holds
    uint32_t space = 0, align = 0;
    Value *initial = nullptr;
};

struct Metadata {
    enum Kind { None, String, Node, Constant } kind = None;
    std::string string;
    std::vector<Metadata *> operands;   // (null where there's none)
    Value *value = nullptr;
    // What a node says, asked for by place; nothing, 0 or "" where it doesn't say.
    const Metadata *at(size_t i) const { return i < operands.size() ? operands[i] : nullptr; }
    const char *text(size_t i) const { auto *m = at(i); return m && m->kind == String ? m->string.c_str() : ""; }
    int64_t number(size_t i) const { auto *m = at(i); return m && m->kind == Constant && m->value && m->value->kind == Value::Integer ? (int64_t)m->value->bits : 0; }
};

struct Module {
    std::vector<std::unique_ptr<Type>> types;
    std::vector<std::unique_ptr<Value>> values;
    std::vector<std::unique_ptr<Function>> functions;
    std::vector<std::unique_ptr<Global>> globals;
    std::vector<std::unique_ptr<Metadata>> metadata;
    std::map<std::string, std::vector<Metadata *>> named;
    std::string triple;
    Type *pointer = nullptr;
};

std::unique_ptr<Module> read(const uint8_t *bytes, size_t length);

}  // namespace air
