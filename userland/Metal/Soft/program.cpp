// SPDX-License-Identifier: MIT OR Apache-2.0
// Makes a function of an AIR module into a Program (program.h): calls are inlined, vectors
// come apart into components (so that taking one out or putting vectors together costs nothing),
// blocks are put in an order that keeps loops together, and values get places in the register file.
#include "program.h"
#include <algorithm>
#include <cstring>
#include <set>
#include <unordered_map>

namespace air {

Element
elementOf(const Type *t)
{
    switch (t->kind) {
    case Type::Half: return F16;
    case Type::Float: return F32;
    case Type::Pointer: return I64;
    case Type::Int:
        if (t->bits <= 64)
            return t->bits == 1 ? I1 : t->bits <= 8 ? I8 : t->bits <= 16 ? I16 : t->bits <= 32 ? I32 : I64;
        throw Error("integers of more than 64 bits aren't supported");
    case Type::BFloat: throw Error("bfloat isn't supported");
    case Type::Double: throw Error("double isn't supported");
    default: throw Error("a value of a type that isn't supported is used");
    }
}

Program::~Program()
{
    for (uint64_t h : samplers)
        soft_handle_free(h);
}

namespace {

// One component of a value: in a register, or a constant.
struct Ref {
    int32_t reg = -1;                // -1: a constant
    uint32_t offset = 0;
    uint64_t bits = 0;
    Element element = I32;
    bool constant() const { return reg < 0; }
    bool operator==(const Ref &o) const { return reg == o.reg && offset == o.offset && bits == o.bits && element == o.element; }
};
using Refs = std::vector<Ref>;

// Where an operand is: in a register, or (-1) in the constants; -2 is none.
struct Place { int32_t reg = -1; uint32_t offset = 0; };
constexpr Place Nowhere{-2, 0};

struct Part { uint32_t offset, bytes, size; };       // of what an instruction writes

struct Low {                                         // an instruction, before registers have places
    Instr i{};
    Place d = Nowhere, a = Nowhere, b = Nowhere, c = Nowhere;
    std::vector<Part> parts;
    std::vector<Place> list;
    bool masked = false;                             // writes only for the running threads
};
struct LowEdge { uint32_t to; std::vector<Low> code; };
struct LowBlock {
    std::vector<Low> code;
    Code::End end = Code::Stop;
    Place cond = Nowhere;
    uint8_t condSize = 0;
    bool writes = false;
    std::vector<LowEdge> edges;
    std::vector<uint64_t> cases;
};
struct Register {
    uint32_t bytes = 0;
    bool pinned = false;
    uint32_t place = 0;
};

struct Leaf { Element element; uint32_t count; uint64_t offset; };

uint32_t log2of(uint32_t size) { return size == 8 ? 3 : size / 2; }

// What a program's functions share: its constants' memory and samplers.
struct Memory {
    std::map<const Global *, uint64_t> places;       // addresses; threadgroup: offsets
    std::map<uint64_t, bool> defined;                // function constants, by address
    std::map<const Global *, uint64_t> samplers;
    std::map<const Function *, const Function *> links;   // the bodies of what modules only name
    std::vector<const Function *> callables;         // pointers to functions are their numbers here, from 1 on
    unsigned levels = 1;                             // of calls through pointers
    uint64_t pointer(const Function *f) const
    {
        if (auto at = links.find(f); at != links.end()) f = at->second;
        auto at = std::find(callables.begin(), callables.end(), f);
        return at == callables.end() ? 0 : (uint64_t)(at - callables.begin()) + 1;
    }
};

// How a module names what it calls in another: AIR marks those that are [[visible]].
const std::string mark = ".MTL_VISIBLE_FN_REF";
std::string
symbol(const std::string &name)
{
    return name.size() > mark.size() && !name.compare(name.size() - mark.size(), mark.size(), mark) ? name.substr(0, name.size() - mark.size()) : name;
}

bool
starts(const std::string &s, const char *with)
{
    return s.compare(0, strlen(with), with) == 0;
}

const Value *
withoutCasts(const Value *v)
{
    while (v && v->kind == Value::Expression) v = v->instruction->operands[0];
    return v;
}

class Lower {
public:
    Lower(Program &p, Memory &m) : program(p), memory(m) {}

    void function(const Function *f, const Metadata *node);
    std::set<std::string> undefined, notLoaded;      // what it calls and isn't anywhere; those of them that are [[visible]]

private:
    Program &program;
    Memory &memory;
    std::vector<LowBlock> blocks;
    std::vector<Register> registers;
    std::map<std::vector<uint64_t>, uint32_t> pool;
    std::vector<std::pair<Refs, Place>> packed;      // vectors put together in this block
    uint32_t current = 0;
    int depth = 0;
    unsigned level = 0, inlined = 0;                 // calls through pointers: how deep this is in them, and how many bodies they've brought
    using Values = std::unordered_map<const Value *, Refs>;
    Values *values = nullptr;

    // --- registers and constants ---

    int32_t newRegister(uint32_t bytes)
    {
        registers.push_back({(bytes + 31) & ~31u});
        if (registers.size() > 2000000) throw Error("the function is too large");
        return (int32_t)registers.size() - 1;
    }
    static Refs refsTo(int32_t reg, Element e, uint32_t count, uint32_t offset = 0)
    {
        Refs r(count);
        for (uint32_t i = 0; i < count; i++) r[i] = {reg, offset + i * Lanes * elementSizes[e], 0, e};
        return r;
    }
    static Ref constant(Element e, uint64_t bits)
    {
        uint32_t size = elementSizes[e] * 8;
        if (e == I1) bits &= 1;
        else if (size < 64) bits &= (1ull << size) - 1;
        return {-1, 0, bits, e};
    }
    Place inPool(const Ref *r, size_t count)
    {
        uint32_t size = elementSizes[r->element];
        std::vector<uint64_t> key{size};
        for (size_t i = 0; i < count; i++) key.push_back(r[i].bits);
        auto [at, isNew] = pool.try_emplace(key, (uint32_t)program.constants.size());
        if (isNew) {
            size_t start = program.constants.size();
            program.constants.resize((start + count * Lanes * size + 31) & ~31ull);
            for (size_t i = 0; i < count; i++)
                for (uint32_t l = 0; l < Lanes; l++)
                    memcpy(&program.constants[start + (i * Lanes + l) * size], &r[i].bits, size);
        }
        return {-1, at->second};
    }
    // The components one after another.
    Place place(const Ref *r, size_t count)
    {
        if (!count) return Nowhere;
        uint32_t step = Lanes * elementSizes[r->element];
        bool constants = true, together = true;
        for (size_t i = 0; i < count; i++) {
            if (!r[i].constant()) constants = false;
            if (r[i].reg != r->reg || r[i].offset != r->offset + i * step) together = false;
        }
        if (constants) return inPool(r, count);
        if (together) return {r->reg, r->offset};
        for (auto &[key, at] : packed)
            if (key.size() == count && std::equal(key.begin(), key.end(), r)) return at;
        Place to{newRegister((uint32_t)count * step), 0};
        copy(code(), to, r, count, false);
        packed.push_back({Refs(r, r + count), to});
        return to;
    }
    Place place(const Refs &r) { return place(r.data(), r.size()); }
    std::vector<Low> &code() { return blocks[current].code; }

    void copy(std::vector<Low> &into, Place to, const Ref *r, size_t count, bool masked)
    {
        uint32_t size = elementSizes[r->element], step = Lanes * size;
        for (size_t i = 0; i < count;) {
            size_t n = 1;
            while (i + n < count && !r[i].constant() && r[i + n].reg == r[i].reg && r[i + n].offset == r[i].offset + n * step) n++;
            Low l;
            l.d = {to.reg, to.offset + (uint32_t)i * step};
            l.a = r[i].constant() ? inPool(&r[i], 1) : Place{r[i].reg, r[i].offset};
            l.i.run = masked ? moveHandler(size) : copyBytes;
            l.i.n = masked ? (uint32_t)n * Lanes : (uint32_t)n * step;
            l.masked = masked;
            l.parts = {{0, (uint32_t)n * step, size}};
            into.push_back(std::move(l));
            i += n;
        }
    }

    Low &emit(Handler run, Place d, uint32_t n, std::vector<Part> parts, Place a = Nowhere, Place b = Nowhere, Place c = Nowhere)
    {
        if (!run) throw Error("an instruction isn't supported for its type");
        Low l;
        l.i.run = run, l.i.n = n, l.d = d, l.a = a, l.b = b, l.c = c, l.parts = std::move(parts);
        code().push_back(std::move(l));
        return code().back();
    }
    // An instruction whose result is a vector of its own.
    Refs result(Handler run, Element e, size_t count, uint32_t n, Place a = Nowhere, Place b = Nowhere, Place c = Nowhere, Low **made = nullptr)
    {
        uint32_t bytes = (uint32_t)count * Lanes * elementSizes[e];
        int32_t reg = newRegister(bytes);
        Low &l = emit(run, {reg, 0}, n, {{0, bytes, elementSizes[e]}}, a, b, c);
        if (made) *made = &l;
        return refsTo(reg, e, (uint32_t)count);
    }

    // --- types ---

    static void leaves(const Type *t, uint64_t at, std::vector<Leaf> &out, int level = 0)
    {
        if (out.size() > 65536 || level > 100) throw Error("a value is too large");
        switch (t->kind) {
        case Type::Vector: out.push_back({elementOf(t->elements[0]), (uint32_t)t->count, at}); break;
        case Type::Array:
            for (uint64_t i = 0; i < t->count; i++) leaves(t->elements[0], at + i * t->elements[0]->size, out, level + 1);
            break;
        case Type::Struct:
            for (size_t i = 0; i < t->elements.size(); i++) leaves(t->elements[i], at + t->offsets[i], out, level + 1);
            break;
        case Type::Void: break;
        default: out.push_back({elementOf(t), 1, at});
        }
    }
    static std::vector<Leaf> leaves(const Type *t) { std::vector<Leaf> l; leaves(t, 0, l); return l; }
    static size_t components(const Type *t)
    {
        size_t n = 0;
        for (auto &l : leaves(t)) n += l.count;
        return n;
    }
    static Refs zeros(const Type *t)
    {
        Refs r;
        for (auto &l : leaves(t)) r.insert(r.end(), l.count, constant(l.element, 0));
        return r;
    }
    // Registers for a value.
    Refs reserve(const Type *t)
    {
        Refs r;
        uint32_t bytes = 0;
        for (auto &l : leaves(t)) {
            uint32_t size = Lanes * elementSizes[l.element];
            bytes = (bytes + size - 1) / size * size;
            for (uint32_t i = 0; i < l.count; i++, bytes += size) r.push_back({0, bytes, 0, l.element});
        }
        int32_t reg = newRegister(bytes);
        for (Ref &x : r) x.reg = reg;
        return r;
    }
    // Calls f(from, count) for each run of components of the same kind.
    template <class F> static void runs(const Refs &r, F f)
    {
        for (size_t i = 0; i < r.size();) {
            size_t n = 1;
            while (i + n < r.size() && r[i + n].element == r[i].element) n++;
            f(i, n);
            i += n;
        }
    }
    static uint32_t oddBits(const Type *t)           // an integer's width when it isn't a register's
    {
        if (t->kind == Type::Vector) t = t->elements[0];
        return t->kind == Type::Int && t->bits != 1 && t->bits != 8 && t->bits != 16 && t->bits != 32 && t->bits != 64 ? t->bits : 0;
    }

    // --- values ---

    Refs value(const Value *v)
    {
        switch (v->kind) {
        case Value::Argument: case Value::Result: {
            auto at = values->find(v);
            if (at == values->end()) throw Error("a value is used before it's made");
            return at->second;
        }
        case Value::Integer: {
            uint64_t bits = v->bits;
            if (uint32_t odd = oddBits(v->type)) bits &= (1ull << odd) - 1;
            return {constant(elementOf(v->type), bits)};
        }
        case Value::FloatBits: return {constant(elementOf(v->type), v->bits)};
        case Value::Null: case Value::Undef: return zeros(v->type);
        case Value::Aggregate: {
            Refs r;
            for (auto *e : v->elements) { Refs x = value(e); r.insert(r.end(), x.begin(), x.end()); }
            return r;
        }
        case Value::GlobalRef: {
            auto sampler = memory.samplers.find(v->global);
            if (sampler != memory.samplers.end()) return {constant(I64, sampler->second)};
            auto at = memory.places.find(v->global);
            if (at == memory.places.end()) throw Error("the variable " + v->global->name + " isn't there");
            if (v->global->space != 3) return {constant(I64, at->second)};
            Low *l;
            Refs r = result(threadgroupAddress, I64, 1, Lanes, Nowhere, Nowhere, Nowhere, &l);
            l->i.imm = (int64_t)at->second;
            return r;
        }
        case Value::Expression: return operation(v);
        case Value::FunctionRef: {
            uint64_t p = memory.pointer(v->function);
            if (!p) throw Error("the function " + v->function->name + " is pointed to and isn't linked with the pipeline");
            return {constant(I64, p)};
        }
        case Value::MetadataRef: return {};
        default: throw Error("a value is never made");
        }
    }

    // What an integer's bits past its width mean, for operators that look at its sign.
    Refs signedValue(const Value *v)
    {
        Refs r = value(v);
        if (uint32_t odd = oddBits(v->type)) {
            Element e = r[0].element;
            Low *l;
            Place a = place(r);
            r = result(signExtend, e, r.size(), (uint32_t)r.size() * Lanes, a, Nowhere, Nowhere, &l);
            l->i.imm = odd, l->i.imm2 = elementSizes[e];
        }
        return r;
    }
    Refs withinWidth(Refs r, const Type *t)
    {
        uint32_t odd = oddBits(t);
        if (!odd) return r;
        Refs mask(r.size(), constant(r[0].element, (1ull << odd) - 1));
        return each(binaryHandler(10, r[0].element), r[0].element, r, &mask);
    }
    static int64_t signedBits(const Value *v)
    {
        uint32_t n = v->type->kind == Type::Int ? v->type->bits : 64;
        return n < 64 ? (int64_t)(v->bits << (64 - n)) >> (64 - n) : (int64_t)v->bits;
    }

    Refs each(Handler run, Element to, const Refs &a, const Refs *b = nullptr, const Refs *c = nullptr)
    {
        Place pa = place(a), pb = b ? place(*b) : Nowhere, pc = c ? place(*c) : Nowhere;
        return result(run, to, a.size(), (uint32_t)a.size() * Lanes, pa, pb, pc);
    }

    Refs reinterpreted(const Refs &a, const Type *to)
    {
        auto want = leaves(to);
        size_t count = 0;
        for (auto &l : want) count += l.count;
        if (a.empty() || want.empty()) return zeros(to);
        Element e = want[0].element, from = a[0].element;
        if (count == a.size() && elementSizes[e] == elementSizes[from] && (e == I1) == (from == I1)) {
            Refs r = a;
            for (Ref &x : r) x.element = e;
            return r;
        }
        Low *l;
        Place pa = place(a);
        Refs r = result(reinterpret, e, count, (uint32_t)count, pa, Nowhere, Nowhere, &l);
        // (sizes, a bit's being 0)
        l->i.imm = from == I1 ? 0 : elementSizes[from], l->i.imm2 = e == I1 ? 0 : elementSizes[e], l->i.aux = (uint32_t)a.size();
        return withinWidth(r, to);
    }

    Refs compare(uint32_t predicate, const Value *x, const Value *y)
    {
        bool sign = predicate >= 38;
        Refs a = sign ? signedValue(x) : value(x), b = sign ? signedValue(y) : value(y);
        return each(compareHandler(predicate, a[0].element), I1, a, &b);
    }

    Refs index32(const Refs &at) { return at[0].element == I32 ? at : each(castHandler(elementSizes[at[0].element] > 4 ? 0 : 1, at[0].element, I32), I32, at); }

    // An instruction, or a constant's expression, that has nothing but a result.
    Refs operation(const Value *v)
    {
        const Instruction &i = *v->instruction;
        auto &o = i.operands;
        switch (i.op) {
        case Instruction::Binary: {
            bool sign = i.code == 4 || i.code == 6 || i.code == 9;
            Refs a = sign ? signedValue(o[0]) : value(o[0]), b = sign && i.code != 9 ? signedValue(o[1]) : value(o[1]);
            return withinWidth(each(binaryHandler(i.code, a[0].element), a[0].element, a, &b), v->type);
        }
        case Instruction::Negate: {
            Refs a = value(o[0]);
            return each(mathHandler("fneg", a[0].element, 1), a[0].element, a);
        }
        case Instruction::Cast: {
            bool sign = i.code == 2 || i.code == 6;
            Refs a = sign ? signedValue(o[0]) : value(o[0]);
            if (i.code == 11 || i.code == 12 || ((i.code == 9 || i.code == 10) && elementOf(v->type) == a[0].element)) return reinterpreted(a, v->type);
            Element to = leaves(v->type).at(0).element;
            if (a.size() == 1 && a[0].constant() && i.code <= 2 && to != I1 && a[0].element != I1 && !oddBits(v->type)) {
                uint32_t bits = elementSizes[a[0].element] * 8;
                uint64_t x = i.code == 2 && bits < 64 ? (uint64_t)((int64_t)(a[0].bits << (64 - bits)) >> (64 - bits)) : a[0].bits;
                return {constant(to, x)};
            }
            return withinWidth(each(castHandler(i.code, a[0].element, to), to, a), v->type);
        }
        case Instruction::Freeze: return value(o[0]);
        case Instruction::Compare: return compare(i.code, o[0], o[1]);
        case Instruction::Select: {
            Refs c = value(o[0]), a = value(o[1]), b = value(o[2]), r(a.size());
            if (c.size() == 1 && c[0].constant()) return c[0].bits ? a : b;
            runs(a, [&](size_t at, size_t n) {
                uint32_t log = log2of(elementSizes[a[at].element]);
                bool same = c.size() == 1;
                Place pa = place(&a[at], n), pb = place(&b[at], n), pc = same ? place(c) : place(&c[at], n);
                Refs x = result(same ? selectSame[log] : selectBytes[log], a[at].element, n, (uint32_t)n * Lanes, pc, pa, pb);
                std::copy(x.begin(), x.end(), r.begin() + (long)at);
            });
            return r;
        }
        case Instruction::ExtractElement: {
            Refs a = value(o[0]), at = value(o[1]);
            if (at[0].constant()) return at[0].bits < a.size() ? Refs{a[at[0].bits]} : Refs{constant(a[0].element, 0)};
            Low *l;
            Place pa = place(a), pb = place(index32(at));
            Refs r = result(extractDynamic[log2of(elementSizes[a[0].element])], a[0].element, 1, Lanes, pa, pb, Nowhere, &l);
            l->i.imm = (int64_t)a.size();
            return r;
        }
        case Instruction::InsertElement: {
            Refs a = value(o[0]), x = value(o[1]), at = value(o[2]);
            if (at[0].constant()) {
                if (at[0].bits < a.size()) a[at[0].bits] = x[0];
                return a;
            }
            Place pa = place(a), pb = place(x), pc = place(index32(at));
            return result(insertDynamic[log2of(elementSizes[a[0].element])], a[0].element, a.size(), (uint32_t)a.size() * Lanes, pa, pb, pc);
        }
        case Instruction::Shuffle: {
            Refs a = value(o[0]), b = value(o[1]), order = value(o[2]), r;
            for (Ref &x : order) {
                uint64_t k = x.bits;
                r.push_back(k < a.size() ? a[k] : k - a.size() < b.size() ? b[k - a.size()] : a[0]);
            }
            return r;
        }
        case Instruction::ExtractValue: {
            Refs a = value(o[0]);
            auto [at, n] = member(o[0]->type, i.indices);
            return Refs(a.begin() + (long)at, a.begin() + (long)(at + n));
        }
        case Instruction::InsertValue: {
            Refs a = value(o[0]), b = value(o[1]);
            std::copy(b.begin(), b.end(), a.begin() + (long)member(o[0]->type, i.indices).first);
            return a;
        }
        case Instruction::GEP: return address(i);
        default: throw Error("an instruction isn't supported here");
        }
    }

    // Which of an aggregate's components a member has.
    static std::pair<size_t, size_t> member(const Type *t, const std::vector<uint32_t> &indices)
    {
        size_t at = 0;
        for (uint32_t i : indices) {
            if (t->kind == Type::Struct) {
                for (uint32_t k = 0; k < i; k++) at += components(t->elements.at(k));
                t = t->elements.at(i);
            } else
                t = t->elements.at(0), at += i * components(t);
        }
        return {at, components(t)};
    }

    Refs address(const Instruction &i)
    {
        Refs base = value(i.operands[0]);
        const Type *t = i.type;
        int64_t fixed = 0;
        auto add = [&](const Refs &index, int64_t scale) {
            Low *l;
            Place pa = place(base), pb = place(index);
            base = result(addressOf, I64, 1, Lanes, pa, pb, Nowhere, &l);
            l->i.imm = scale, l->i.imm2 = fixed;
            fixed = 0;
        };
        for (size_t k = 1; k < i.operands.size(); k++) {
            const Value *x = i.operands[k];
            int64_t scale;
            if (k == 1) scale = (int64_t)t->size;
            else if (t->kind == Type::Struct) {
                uint64_t m = value(x).at(0).bits;
                fixed += (int64_t)t->offsets.at(m), t = t->elements.at(m);
                continue;
            } else {
                t = t->element();
                if (!t) throw Error("an address goes into something without members");
                scale = (int64_t)t->size;
            }
            if (x->kind == Value::Integer) { fixed += signedBits(x) * scale; continue; }
            Refs index = signedValue(x);
            if (index[0].element != I64) index = each(castHandler(2, index[0].element, I64), I64, index);
            if (index[0].constant()) { fixed += (int64_t)index[0].bits * scale; continue; }
            add(index, scale);
        }
        if (fixed) {
            if (base[0].constant()) return {constant(I64, base[0].bits + (uint64_t)fixed)};
            add({constant(I64, 0)}, 0);
        }
        return base;
    }

    // --- memory ---

    // (vectors of single bits lie in memory packed: the optimiser makes them of bytes. Metal's own bools are bytes)
    static bool isPacked(const Type *t) { return t->kind == Type::Vector && t->elements[0]->kind == Type::Int && t->elements[0]->bits == 1; }

    Refs load(const Type *t, const Refs &pointer)
    {
        Refs r;
        Place p = place(pointer);
        if (isPacked(t)) {
            if (t->count % 8) throw Error("a vector of bits isn't whole bytes");
            Low *made;
            uint32_t bytes = (uint32_t)t->count / 8;
            r = result(loadHandler(1), I8, bytes, bytes, p, Nowhere, Nowhere, &made);
            made->i.aux = program.caches++;
            return reinterpreted(r, t);
        }
        for (auto &l : leaves(t)) {
            Low *made;
            Refs x = result(loadHandler(elementSizes[l.element]), l.element, l.count, l.count, p, Nowhere, Nowhere, &made);
            made->i.imm = (int64_t)l.offset, made->i.aux = program.caches++;
            r.insert(r.end(), x.begin(), x.end());
        }
        return r;
    }
    // What other threads could see, or wait for.
    void writes() { program.writes = blocks[current].writes = true; }
    void store(const Type *t, const Refs &pointer, const Refs &v, bool own = false)
    {
        size_t at = 0;
        if (isPacked(t)) throw Error("vectors of bits can't be stored");
        Place p = place(pointer);
        if (!own) writes();
        for (auto &l : leaves(t)) {
            Place x = place(&v.at(at), l.count);
            Low &made = emit(storeHandler(elementSizes[l.element]), Nowhere, l.count, {}, p, x);
            made.i.imm = (int64_t)l.offset, made.i.aux = program.caches++;
            at += l.count;
        }
    }

    // --- control flow ---

    uint32_t newBlock() { blocks.emplace_back(); return (uint32_t)blocks.size() - 1; }
    void go(uint32_t to) { current = to, packed.clear(); }

    // Runs a function's body from the current block on; the block it ends in is the current one then.
    Refs body(const Function *f, const std::vector<Refs> &arguments)
    {
        if (++depth > 60) throw Error("functions that call themselves aren't supported");
        Values own, *outer = values;
        values = &own;
        for (size_t i = 0; i < f->arguments.size(); i++) own[f->arguments[i]] = arguments.at(i);
        size_t n = f->blocks.size();
        if (!n) throw Error("a function has nothing in it");

        // In an order that has each block after those it needs.
        std::vector<uint32_t> order;
        std::vector<uint8_t> seen(n);
        std::vector<std::pair<uint32_t, size_t>> stack{{0, 0}};
        seen[0] = 1;
        while (!stack.empty()) {
            uint32_t b = stack.back().first;
            if (f->blocks[b].instructions.empty()) throw Error("a block has nothing in it");
            auto &to = f->blocks[b].instructions.back()->instruction->blocks;
            if (f->blocks[b].instructions.back()->instruction->op != Instruction::Phi && stack.back().second < to.size()) {
                uint32_t t = to[stack.back().second++];
                if (t >= n) throw Error("a block isn't there");
                if (!seen[t]) seen[t] = 1, stack.push_back({t, 0});
            } else
                order.push_back(b), stack.pop_back();
        }
        std::reverse(order.begin(), order.end());

        std::vector<uint32_t> first(n);
        size_t returns = 0;
        for (uint32_t b : order) {
            first[b] = order.size() == 1 ? current : newBlock();
            for (auto *v : f->blocks[b].instructions) {
                if (v->instruction->op == Instruction::Phi) own[v] = reserve(v->type);
                if (v->instruction->op == Instruction::Return) returns++;
            }
        }
        if (order.size() > 1) {
            blocks[current].end = Code::Jump, blocks[current].edges.push_back({first[0], {}});
            go(first[0]);
        }
        Refs answer;
        uint32_t last = 0;
        const Type *type = f->type->elements[0];
        if (returns != 1) answer = returns ? reserve(type) : zeros(type), last = newBlock();
        uint32_t after = last;
        for (uint32_t b : order) {
            if (first[b] != current) go(first[b]);
            auto edge = [&](uint32_t to) {
                LowEdge e{first[to], {}};
                std::vector<std::pair<Refs, Refs>> moves;     // to, from
                for (auto *v : f->blocks[to].instructions) {
                    const Instruction &p = *v->instruction;
                    if (p.op != Instruction::Phi) break;
                    size_t k = 0;
                    while (k < p.blocks.size() && p.blocks[k] != b) k++;
                    if (k == p.blocks.size()) throw Error("a phi doesn't know where it comes from");
                    moves.push_back({own[v], value(p.operands[k])});
                }
                movesOnto(e.code, moves);
                return e;
            };
            for (auto *v : f->blocks[b].instructions) {
                const Instruction &i = *v->instruction;
                switch (i.op) {
                case Instruction::Phi: break;
                case Instruction::Return: {
                    Refs r = i.operands.empty() ? Refs() : value(i.operands[0]);
                    if (returns == 1) { answer = r, last = current; break; }
                    LowEdge e{after, {}};
                    if (!r.empty()) movesOnto(e.code, {{answer, r}});
                    blocks[current].end = Code::Jump, blocks[current].edges.push_back(std::move(e));
                    break;
                }
                case Instruction::Unreachable: blocks[current].end = Code::Stop; break;
                case Instruction::Branch: {
                    if (i.blocks.size() == 1) {
                        LowEdge e = edge(i.blocks[0]);
                        blocks[current].end = Code::Jump, blocks[current].edges.push_back(std::move(e));
                        break;
                    }
                    Place c = place(value(i.operands[0]));
                    LowEdge yes = edge(i.blocks[0]), no = edge(i.blocks[1]);
                    blocks[current].end = Code::Branch, blocks[current].cond = c;
                    blocks[current].edges.push_back(std::move(yes)), blocks[current].edges.push_back(std::move(no));
                    break;
                }
                case Instruction::Switch: {
                    Refs c = value(i.operands[0]);
                    Place at = place(c);
                    std::vector<LowEdge> edges;
                    for (uint32_t to : i.blocks) edges.push_back(edge(to));
                    LowBlock &l = blocks[current];
                    l.end = Code::Switch, l.cond = at, l.condSize = (uint8_t)elementSizes[c[0].element], l.edges = std::move(edges);
                    for (size_t k = 1; k < i.operands.size(); k++) l.cases.push_back(value(i.operands[k]).at(0).bits);
                    break;
                }
                case Instruction::Alloca: {
                    uint64_t count = i.operands[0]->kind == Value::Integer ? i.operands[0]->bits : 0;
                    uint64_t align = std::max<uint64_t>({i.align, i.type->align, 1});
                    uint64_t at = (program.stack + align - 1) / align * align;
                    if (!count || at + count * i.type->size > (1 << 20)) throw Error("a variable is too large");
                    program.stack = (uint32_t)(at + count * i.type->size);
                    Low *l;
                    own[v] = result(stackAddress, I64, 1, Lanes, Nowhere, Nowhere, Nowhere, &l);
                    l->i.imm = (int64_t)at;
                    break;
                }
                case Instruction::Load: own[v] = load(v->type, value(i.operands[0])); break;
                case Instruction::Store: { Refs x = value(i.operands[0]); store(i.operands[0]->type, value(i.operands[1]), x, i.operands[1]->type->kind == Type::Pointer && !i.operands[1]->type->space); break; }
                case Instruction::Fence: break;
                case Instruction::Call: { Refs r = call(v); own[v] = std::move(r); break; }
                default: { Refs r = operation(v); own[v] = std::move(r); }
                }
            }
        }
        go(last);
        values = outer;
        depth--;
        return answer;
    }

    // Copies that happen at once, for the threads that go this way. What one of them writes and another
    // reads goes through a register of its own.
    void movesOnto(std::vector<Low> &into, const std::vector<std::pair<Refs, Refs>> &moves)
    {
        auto written = [&](const Ref &r) {
            if (r.constant()) return false;
            for (auto &m : moves)
                if (!m.first.empty() && m.first[0].reg == r.reg) return true;
            return false;
        };
        std::vector<Low> second;
        for (size_t m = 0; m < moves.size(); m++) {
            const Refs &to = moves[m].first, &from = moves[m].second;
            runs(to, [&](size_t at, size_t n) {
                Refs source(from.begin() + (long)at, from.begin() + (long)(at + n));
                bool same = true;
                for (size_t k = 0; k < n; k++) source[k].element = to[at].element, same = same && source[k] == to[at + k];
                if (same) return;
                if (std::any_of(source.begin(), source.end(), written)) {
                    Place t{newRegister((uint32_t)n * Lanes * elementSizes[to[at].element]), 0};
                    copy(into, t, source.data(), n, false);
                    source = refsTo(t.reg, to[at].element, (uint32_t)n);
                }
                copy(second, {to[at].reg, to[at].offset}, source.data(), n, true);
            });
        }
        into.insert(into.end(), std::make_move_iterator(second.begin()), std::make_move_iterator(second.end()));
    }

    // --- calls ---

    Refs call(const Value *v);
    Refs callPointer(const Value *v);
    Refs group(const std::string &full, const std::string &op, const std::string &sign, bool quad, const Value *v);
    Refs atomic(const std::string &full, const std::vector<std::string> &words, const Function *f, const Value *v);
    Refs texture(const std::string &name, const Value *v);
    void finish();
};

Error unsupported(const std::string &full) { return Error("the function " + full + " isn't supported"); }

// air.sample_texture_2d_array.v4f32 and the like.
Refs
Lower::texture(const std::string &full, const Value *v)
{
    auto &o = v->instruction->operands;
    std::string name = full.substr(4, full.find('.', 4) - 4);
    const Function *f = withoutCasts(o.back())->function;
    TextureOp t;
    static const struct { const char *start; TextureOp::Kind kind; } kinds[] = {
        {"sample_compare_", TextureOp::Compare}, {"sample_", TextureOp::Sample}, {"gather_compare_", TextureOp::GatherCompare},
        {"gather_", TextureOp::Gather}, {"read_", TextureOp::Read}, {"write_", TextureOp::Write}, {"get_width_", TextureOp::Width},
        {"get_height_", TextureOp::Height}, {"get_depth_", TextureOp::Depth}, {"get_num_mip_levels_", TextureOp::Levels},
        {"get_num_samples_", TextureOp::Samples}, {"get_array_size_", TextureOp::Slices}, {"is_null_", TextureOp::IsNull},
        {"calculate_clamped_lod_", TextureOp::LOD}, {"calculate_unclamped_lod_", TextureOp::LOD}, {"atomic_", TextureOp::Atomic}};
    size_t k = 0;
    while (k < std::size(kinds) && !starts(name, kinds[k].start)) k++;
    if (k == std::size(kinds)) throw unsupported(full);
    t.kind = kinds[k].kind;
    t.clamped = starts(name, "calculate_clamped");
    std::string rest = name.substr(strlen(kinds[k].start));
    if (t.kind == TextureOp::Atomic) {
        static const struct { const char *name; char op; } atomics[] = {{"load", 'l'}, {"store", 's'}, {"exchange", 'x'}, {"fetch_add", '+'},
            {"fetch_sub", '-'}, {"fetch_min", '<'}, {"fetch_max", '>'}, {"fetch_and", '&'}, {"fetch_or", '|'}, {"fetch_xor", '^'}, {"min", '<'}, {"max", '>'}, {"compare_exchange_weak", '?'}};
        size_t e = rest.find("_explicit_");
        for (auto &a : atomics)
            if (e != std::string::npos && rest.substr(0, e) == a.name) t.atomic = a.op;
        if (!t.atomic) throw unsupported(full);
        rest = rest.substr(e + 10);
    }
    t.depth = starts(rest, "depth_");
    std::string shape = t.depth ? rest.substr(6) : starts(rest, "texture_") ? rest.substr(8) : rest;
    auto drop = [&](const char *end) {
        size_t n = strlen(end);
        bool there = shape.size() >= n && shape.compare(shape.size() - n, n, end) == 0;
        if (there) shape.resize(shape.size() - n);
        return there;
    };
    t.gradient = drop("_grad");
    t.array = drop("_array");
    t.multisampled = drop("_ms");
    if (shape == "1d") t.dimensions = 1;
    else if (shape == "buffer_1d") t.dimensions = 1, t.buffer = true;
    else if (shape == "2d") t.dimensions = 2;
    else if (shape == "3d") t.dimensions = 3;
    else if (shape == "cube") t.dimensions = 3, t.cube = true;
    else throw unsupported(full);

    size_t at = 0;
    std::vector<Refs> a;
    for (size_t i = 0; i + 1 < o.size(); i++) a.push_back(value(o[i]));
    std::vector<Place> list;
    auto take = [&]() {
        if (at >= a.size()) throw Error("the function " + full + " is called wrongly");
        list.push_back(place(a[at++]));
        return (uint32_t)list.size() - 1;
    };
    t.texture = take();
    // (texels of cubes are found by two coordinates and a face)
    if (t.cube && (t.kind == TextureOp::Read || t.kind == TextureOp::Write || t.kind == TextureOp::Atomic)) t.dimensions = 2;
    // What's compiled for systems before macOS 26 reads without a sampler and an offset; before macOS 11
    // it samples without a least level.
    auto isReal = [&]() { return at < a.size() && (a[at][0].element == F32 || a[at][0].element == F16); };
    switch (t.kind) {
    case TextureOp::Sample: case TextureOp::Compare:
        t.sampler = take();
        if (t.depth) at++;
        t.coord = take();
        if (t.array) t.slice = take();
        if (t.kind == TextureOp::Compare) t.reference = take();
        if (t.gradient) t.dx = take(), t.dy = take();
        if (t.gradient && isReal()) t.minLod = take();
        if (!t.cube) at++, t.offset = take();
        if (!t.gradient) t.explicitLevel = take(), t.level = take();
        if (!t.gradient && isReal()) t.minLod = take();
        break;
    case TextureOp::Gather: case TextureOp::GatherCompare:
        t.sampler = take();
        if (t.depth) at++;
        t.coord = take();
        if (t.array) t.slice = take();
        if (t.kind == TextureOp::GatherCompare) t.reference = take();
        if (!t.cube) at++, t.offset = take();
        if (!t.depth) t.component = take();
        break;
    case TextureOp::Read: {
        bool sampler = o[1]->type->kind == Type::Pointer;          // (that says nothing)
        if (sampler) at++;
        if (t.depth) at++;
        t.coord = take();
        if (t.cube) t.face = take();
        if (t.array) t.slice = take();
        if (t.multisampled) t.sample = take();
        else if (!t.buffer) {
            if (sampler && !t.cube && t.dimensions > 1) at++;      // (an offset, always 0)
            t.level = take();
        }
        break;
    }
    case TextureOp::Write:
        if (t.depth) at++;
        t.coord = take();
        if (t.cube) t.face = take();
        if (t.array) t.slice = take();
        t.element = a.at(at)[0].element, t.components = (uint32_t)a[at].size();
        t.value = take();
        if (!t.buffer) t.level = take();
        writes();
        break;
    case TextureOp::Atomic:
        if (t.atomic == 's') t.element = a.at(at)[0].element, t.components = (uint32_t)a[at].size(), t.value = take();     // (the value is first)
        t.coord = take();
        if (t.cube) t.face = take();
        if (t.array) t.slice = take();
        if (t.atomic == '?') {
            // (..., [an offset,] pointer to what's expected, value, ...): what was there is left where the expected value was
            while (at < a.size() && o[at]->type->kind != Type::Pointer) at++;
            const Type *held = f->type->elements.at(at + 2);
            if (at + 1 >= a.size()) throw Error("the function " + full + " is called wrongly");
            if (held->kind != Type::Vector) held = o[at + 1]->type;
            Refs p = a[at], expected = load(held, p);
            at++;
            t.expected = (uint32_t)list.size(), list.push_back(place(expected));
            t.element = a[at][0].element, t.components = (uint32_t)a[at].size(), t.value = take();
            writes();
            Refs old = reserve(held);
            Handler h = textureHandler(t);
            if (!h) throw unsupported(full);
            program.textures.push_back(t);
            uint32_t size = elementSizes[t.element];
            Low &l = emit(h, {old[0].reg, 0}, Lanes, {{old[0].offset, (uint32_t)old.size() * Lanes * size, size}});
            l.list = std::move(list);
            l.i.imm = (int64_t)program.textures.size() - 1;
            store(held, p, old);
            Refs one{old[0]}, other{expected[0]};
            return each(compareHandler(32, t.element), I1, one, &other);
        }
        if (a.size() - at > (t.atomic == 'l' ? 2u : 3u)) at++;     // (from macOS 26 an offset, always 0)
        if (t.atomic != 'l' && t.atomic != 's') t.element = a.at(at)[0].element, t.components = (uint32_t)a[at].size(), t.value = take();
        writes();
        break;
    case TextureOp::Width: case TextureOp::Height: case TextureOp::Depth:
        if (at < a.size()) t.level = take();
        break;
    case TextureOp::LOD:
        t.sampler = take();
        if (t.depth) at++;
        t.coord = take();
        break;
    default: break;
    }
    if (!t.gradient && (t.kind == TextureOp::Sample || t.kind == TextureOp::Compare || t.kind == TextureOp::LOD)) program.derivatives = true;

    std::vector<Part> parts;
    Refs r;
    Place d = Nowhere;
    if (v->type->kind != Type::Void) {
        r = reserve(v->type);
        d = {r[0].reg, 0};
        runs(r, [&](size_t from, size_t n) {
            uint32_t size = elementSizes[r[from].element];
            parts.push_back({r[from].offset, (uint32_t)n * Lanes * size, size});
        });
        if (t.kind != TextureOp::Atomic || t.atomic == 'l') {
            t.element = r[0].element, t.components = 0;
            while (t.components < r.size() && r[t.components].element == t.element) t.components++;
        }
    }
    program.textures.push_back(t);
    Low &l = emit(textureHandler(t), d, Lanes, std::move(parts));
    l.list = std::move(list);
    l.i.imm = (int64_t)program.textures.size() - 1;
    // Whether the texels are resident comes after them: always.
    if (r.size() > t.components && r.back().element == I8)
        std::fill(r.begin() + t.components, r.end(), constant(I8, 1));
    return r;
}

Refs
Lower::atomic(const std::string &full, const std::vector<std::string> &words, const Function *f, const Value *v)
{
    // atomic.global.add.u.i32(pointer, value, order, scope, volatile); atomic.fence
    if (words.size() > 1 && words[1] == "fence") {
        emit(atomicHandler("fence", I32), Nowhere, 1, {});
        return {};
    }
    auto &o = v->instruction->operands;
    if (words.size() < 3 || o.size() < 3) throw unsupported(full);
    const std::string &op = words[2];
    bool sign = words.size() > 3 && words[3] == "s";
    Refs p = value(o[0]);
    Low *l;
    writes();
    if (op == "cmpxchg") {
        // (pointer, pointer to what's expected, value, ...): answers what was there, which is also left where the expected value was
        Refs e = value(o[1]), x = value(o[2]);
        const Type *t = f->type->elements[3];
        Refs expected = load(t, e);
        Place a = place(p), b = place(x), c = place(expected);
        Element el = x[0].element;
        Handler h = atomicHandler("cmpxchg", el);
        if (!h) throw unsupported(full);
        Refs old = result(h, el, 1, Lanes, a, b, c, &l);
        l->i.aux = program.caches++;
        store(t, e, old);
        if (elementOf(v->type) == I1) return each(compareHandler(el == F32 ? 1 : 32, el), I1, old, &expected);
        return old;
    }
    Refs x = op == "load" ? Refs() : value(o[1]);
    Element el = x.empty() ? elementOf(v->type) : x[0].element;
    Handler h = atomicHandler((op == "min" || op == "max") && el != F32 ? op + (sign ? ".s" : ".u") : op, el);
    if (!h) throw unsupported(full);
    Place a = place(p), b = place(x);
    Refs r = result(h, el, 1, Lanes, a, b, Nowhere, &l);
    l->i.aux = program.caches++;
    return v->type->kind == Type::Void ? Refs() : r;
}

// Between the threads of a SIMD group (a wave) or a quad.
Refs
Lower::group(const std::string &full, const std::string &op, const std::string &sign, bool quad, const Value *v)
{
    auto &o = v->instruction->operands;
    size_t count = o.size() - 1;
    program.simd = true;
    Element to = elementOf(v->type->kind == Type::Vector ? v->type->elements[0] : v->type);
    if (op == "is_helper_thread") return result(helperThread, I1, 1, Lanes);
    Refs a = count ? value(o[0]) : Refs();
    Element from = count ? a[0].element : I64;
    Handler h = groupHandler(op + sign, from, quad);
    if (!h) h = groupHandler(op, from, quad);
    if (!h) throw unsupported(full);
    std::vector<Place> list;
    bool fills = op.find("and_fill") != std::string::npos;
    for (size_t i = 0; i < count; i++) {
        Refs x = i ? value(o[i]) : a;
        // (which thread, or how many of them: 16 bits)
        if (i && !(fills && i == 1) && x[0].element != I16) x = each(castHandler(elementSizes[x[0].element] > 2 ? 0 : 1, x[0].element, I16), I16, x);
        list.push_back(place(x));
    }
    if (fills && count < 4) { Ref m = constant(I16, quad ? 4 : Lanes); list.push_back(place(&m, 1)); }
    while (list.size() < 4) list.push_back(Nowhere);
    size_t n = components(v->type);
    Low *l;
    Refs r = result(h, to, n, (uint32_t)n * Lanes, list[0], list[1], list[2], &l);
    l->list = std::move(list);
    return r;
}

// (what pointers point to isn't looked at)
bool
alike(const Type *a, const Type *b)
{
    if (a == b) return true;
    if (a->kind != b->kind || a->bits != b->bits || a->space != b->space) return false;
    if (a->kind == Type::Pointer) return true;
    if (a->count != b->count || a->elements.size() != b->elements.size()) return false;
    for (size_t i = 0; i < a->elements.size(); i++) if (!alike(a->elements[i], b->elements[i])) return false;
    return true;
}

// A call through a pointer goes to one of the functions linked with the pipeline that take and give the same. Each of their bodies is put here; threads
// go to the one they call. What points to none of them gives zeros.
Refs
Lower::callPointer(const Value *v)
{
    auto &o = v->instruction->operands;
    std::vector<uint64_t> to;
    for (size_t i = 0; i < memory.callables.size(); i++) {
        const Function *f = memory.callables[i];
        bool same = f->arguments.size() == o.size() - 1 && alike(f->type->elements[0], v->type);
        for (size_t k = 0; same && k < f->arguments.size(); k++) same = alike(f->arguments[k]->type, o[k]->type);
        if (same) to.push_back(i + 1);
    }
    Refs which = value(o.back());
    std::vector<Refs> a;
    for (size_t i = 0; i + 1 < o.size(); i++) a.push_back(value(o[i]));
    if (to.empty()) return zeros(v->type);
    Refs answer = reserve(v->type);
    LowEdge none{newBlock(), {}};
    if (!answer.empty()) movesOnto(none.code, {{answer, zeros(v->type)}});
    const uint32_t last = none.to;
    blocks[current].end = Code::Switch, blocks[current].cond = Nowhere;
    Place at = place(which);
    std::vector<LowEdge> edges{none};
    const bool deep = level == memory.levels;
    for (size_t i = 0; i < to.size(); i++) edges.push_back({deep && i ? edges[1].to : newBlock(), {}});
    LowBlock &l = blocks[current];
    l.cond = at, l.condSize = 8, l.cases = to;
    std::vector<uint32_t> starts;
    for (size_t i = 1; i < edges.size(); i++) starts.push_back(edges[i].to);
    l.edges = std::move(edges);
    if (deep) {
        go(starts[0]);
        emit(tooDeep, Nowhere, 1, {});
        blocks[current].end = Code::Stop;
        go(last);
        return answer;
    }
    level++;
    const uint32_t stack = program.stack;                    // (only one of them runs at a time for a thread)
    uint32_t most = stack;
    for (size_t i = 0; i < to.size(); i++) {
        if (++inlined > 20000) throw Error("the functions called through pointers are too many for the depth the pipeline allows");
        go(starts[i]);
        program.stack = stack;
        Refs r = body(memory.callables[to[i] - 1], a);
        most = std::max(most, program.stack);
        LowEdge e{last, {}};
        if (!r.empty()) movesOnto(e.code, {{answer, r}});
        blocks[current].end = Code::Jump, blocks[current].edges.push_back(std::move(e));
    }
    program.stack = most, level--;
    go(last);
    return answer;
}

Refs
Lower::call(const Value *v)
{
    auto &o = v->instruction->operands;
    const Value *callee = withoutCasts(o.back());
    size_t count = o.size() - 1;
    if (callee->kind != Value::FunctionRef) return callPointer(v);
    const Function *f = callee->function;
    const std::string &full = f->name;
    auto linked = f->declared ? memory.links.find(f) : memory.links.end();
    if (linked != memory.links.end()) f = linked->second;
    if (!f->declared) {
        std::vector<Refs> a;
        for (size_t i = 0; i < count; i++) a.push_back(value(o[i]));
        if (a.size() != f->arguments.size()) throw Error("the function " + full + " is called wrongly");
        return body(f, a);
    }
    if (!starts(full, "air.") && !starts(full, "llvm.") && !starts(full, "___metal") && !program.points.count(f)) {
        (symbol(full) == full ? undefined : notLoaded).insert(symbol(full));
        return zeros(v->type);
    }
    auto argument = [&](size_t i) { if (i >= count) throw Error("the function " + full + " is called wrongly"); return value(o[i]); };
    const Type *scalar = v->type->kind == Type::Vector ? v->type->elements[0] : v->type;
    Low *l;

    bool llvm = starts(full, "llvm.");
    if (llvm) {
        for (const char *nothing : {"llvm.lifetime", "llvm.assume", "llvm.dbg", "llvm.experimental.noalias", "llvm.invariant"})
            if (starts(full, nothing)) return zeros(v->type);
        if (starts(full, "llvm.memcpy") || starts(full, "llvm.memmove") || starts(full, "llvm.memset")) {
            Refs to = argument(0), from = argument(1), length = argument(2);
            if (length[0].element != I64) length = each(castHandler(1, length[0].element, I64), I64, length);
            Place a = place(to), b = place(from), c = place(length);
            Low &m = emit(starts(full, "llvm.memset") ? fillMemory : copyMemory, Nowhere, Lanes, {}, a, b, c);
            m.i.aux = program.caches, program.caches += 2;
            writes();
            return {};
        }
    } else if (starts(full, "___metal_frexp")) {
        Refs x = argument(0), p = argument(1);
        const Type *t = o[1]->type->element();
        if (!t) throw unsupported(full);
        Element el = x[0].element;
        Refs m = each(mathHandler("frexp", el, 1), el, x), e = each(mathHandler("exponent", el, 1), I32, x);
        store(t, p, e);
        return m;
    } else if (auto p = program.points.find(f); p != program.points.end()) {
        // (its members one by one)
        Place which = place(argument(0));
        Refs all;
        for (size_t i = 0; i < v->type->elements.size(); i++) {
            const Type *t = v->type->elements[i];
            if (i >= p->second.size() || !p->second[i].there) {
                Refs none = zeros(t);
                all.insert(all.end(), none.begin(), none.end());
                continue;
            }
            size_t n = components(t);
            Element e = elementOf(t->kind == Type::Vector ? t->elements[0] : t);
            Refs r = result(controlPoint, e, n, (uint32_t)n * Lanes, which, Nowhere, Nowhere, &l);
            l->i.imm = p->second[i].location, l->i.imm2 = e;
            all.insert(all.end(), r.begin(), r.end());
        }
        return all;
    } else if (!starts(full, "air."))
        throw unsupported(full);

    // The name, without how exact it is, and with whether its integers have signs.
    std::string rest = full.substr(llvm ? 5 : 4);
    for (const char *how : {"fast_", "half_", "native_"})
        if (starts(rest, how)) rest = rest.substr(strlen(how));
    std::vector<std::string> words;
    for (size_t at = 0; at <= rest.size();) {
        size_t dot = std::min(rest.find('.', at), rest.size());
        words.push_back(rest.substr(at, dot - at));
        at = dot + 1;
    }
    std::string name = words[0];
    std::string sign = words.size() > 1 && (words[1] == "s" || words[1] == "u") ? "." + words[1] : "";

    if (name == "convert") {                                 // air.convert.TO.type.FROM.type
        if (words.size() < 5) throw unsupported(full);
        Refs a = argument(0);
        Element to = elementOf(scalar);
        return each(convertHandler(words[3][0], a[0].element, words[1][0], to), to, a);
    }
    if (words.size() > 1 && words[1] == "barrier") {
        if (name == "wg") {
            program.barriers = true;
            uint32_t next = newBlock();
            blocks[current].end = Code::Barrier, blocks[current].edges.push_back({next, {}});
            go(next);
        } else if (name != "simdgroup") throw unsupported(full);
        return {};
    }
    if (name == "simdgroup_barrier") return {};              // (a wave's threads are always together)
    if (name == "atomic") return atomic(full, words, f, v);
    if (name == "discard_fragment") { program.discards = true; emit(discard, Nowhere, 1, {}); return {}; }
    if (name == "is_function_constant_defined") {
        Refs p = argument(0);
        auto at = memory.defined.find(p[0].bits);
        return {constant(I1, p[0].constant() && at != memory.defined.end() && at->second)};
    }
    if (name == "normalize_function_constant_predicate") {
        Refs a = argument(0), zero{constant(a[0].element, 0)};
        Refs c = each(compareHandler(33, a[0].element), I1, a, &zero);
        return each(castHandler(1, I1, a[0].element), a[0].element, c);
    }
    if (name == "is_uniform") return {constant(I1, 0)};     // (whether the compiler knows it's the same for all)
    // (a table is how many functions it has room for, then their pointers: MTLSoftFunctions.m)
    if (name == "get_size_visible_function_table") {
        Low *size;
        Refs r = result(loadHandler(4), I32, 1, 1, place(argument(0)), Nowhere, Nowhere, &size);
        size->i.aux = program.caches++;
        return r;
    }
    if (name == "is_null_visible_function_table") {
        Refs a = argument(0), none{constant(I64, 0)};
        return each(compareHandler(32, I64), I1, a, &none);
    }
    if (name == "get_function_pointer_visible_function_table") {
        Refs table = argument(0), index = argument(1);
        if (index[0].element != I64) index = each(castHandler(1, index[0].element, I64), I64, index);
        Low *l1, *l2;
        Place base = place(table), at = place(index);
        Refs p = result(addressOf, I64, 1, Lanes, base, at, Nowhere, &l1);
        l1->i.imm = 8, l1->i.imm2 = 8;
        Refs r = result(loadHandler(8), I64, 1, 1, place(p), Nowhere, Nowhere, &l2);
        l2->i.aux = program.caches++;
        return r;
    }
    if (name == "get_read_sampler") return {constant(I64, 0)};
    if (name == "get_simdgroup_size") return {constant(elementOf(v->type), Lanes)};
    if (starts(name, "fence_texture")) return {};
    if (words.size() > 1 && words[1] == "device_coherent" && (name == "load" || name == "store")) {      // (all memory is)
        if (name == "load") return load(v->type, argument(0));
        store(o[0]->type, argument(1), argument(0));
        return {};
    }
    if (name == "get_num_patch_control_points") return result(controlPoints, I16, 1, Lanes);
    if (name == "get_num_samples") return result(sampleCount, I32, 1, Lanes);
    if (name == "get_sample_position") return result(samplePlace, F32, 2, Lanes, place(argument(0)));
    if (starts(name, "interpolate_")) {
        std::string where = name.substr(12, name.find('_', 12) - 12);
        Refs a = argument(0), b = count > 1 ? argument(1) : Refs();
        size_t n = components(v->type);
        Element to = elementOf(scalar);
        if (n > 4 || (to != F32 && to != F16)) throw unsupported(full);
        Place pa = place(a), pb = b.empty() ? Nowhere : place(b);
        Refs r = result(interpolateAt, to, n, (uint32_t)n * Lanes, pa, pb, Nowhere, &l);
        l->i.imm = where == "center" ? 'c' : where == "centroid" ? 'd' : where == "sample" ? 's' : 'o';
        l->i.imm2 = (name.find("no_perspective") != std::string::npos) | (to == F16) << 1;
        return r;
    }
    if (name.ends_with("_render_command") || name.ends_with("_compute_command") || name.ends_with("_command_buffer")) {
        int64_t verb = 0;
        Handler h = commandHandler(name, count, verb);
        if (!h) throw unsupported(full);
        std::vector<Place> list;
        for (size_t i = 0; i < count; i++) list.push_back(place(argument(i)));
        Refs r;
        if (v->type->kind != Type::Void) r = result(h, I32, 1, Lanes, Nowhere, Nowhere, Nowhere, &l);
        else l = &emit(h, Nowhere, Lanes, {}), writes();
        l->list = std::move(list);
        l->i.imm = verb, l->i.imm2 = words.back() == "p1i16" || words.back() == "p2i16" ? 2 : 4;
        return r;
    }
    if (name.find("texture_") != std::string::npos || name.find("depth_") != std::string::npos) return texture(full, v);
    if (name == "simdgroup_matrix_8x8_multiply_accumulate") {
        Refs a = argument(0), b = argument(1), c = argument(2);
        auto kind = [&](const Refs &r) { if (r.size() != 64 || (r[0].element != F32 && r[0].element != F16)) throw unsupported(full); return r[0].element == F32; };
        bool ka = kind(a), kb = kind(b), kc = kind(c);
        Place pa = place(a), pb = place(b), pc = place(c);
        return result(matrixMultiply[kc][ka][kb], c[0].element, 64, 64 * Lanes, pa, pb, pc);
    }
    if (starts(name, "simdgroup_matrix_8x8_init_")) {
        Refs a = argument(0);
        if (name.ends_with("filled")) return Refs(64, a[0]);
        if (a[0].element != F32 && a[0].element != F16) throw unsupported(full);
        return result(a[0].element == F16 ? matrixDiagonal16 : matrixDiagonal32, a[0].element, 64, 64 * Lanes, place(a));
    }
    if (name == "simdgroup_matrix_8x8_load" || name == "simdgroup_matrix_8x8_store") {
        bool put = name.ends_with("store");
        Refs m = put ? argument(0) : Refs(), to = argument(put), shape = argument(put + 2), origin = argument(put + 3);
        shape.insert(shape.end(), origin.begin(), origin.end());
        Element e = put ? m[0].element : elementOf(scalar);
        if ((e != F32 && e != F16) || shape.size() != 4 || (put && m.size() != 64)) throw unsupported(full);
        Place pa = place(to), pb = put ? place(m) : Nowhere, pc = place(shape);
        Refs r;
        if (put) writes(), l = &emit(e == F16 ? matrixStore16 : matrixStore32, Nowhere, 64, {}, pa, pb, pc);
        else r = result(e == F16 ? matrixLoad16 : matrixLoad32, e, 64, 64, pa, pb, pc, &l);
        l->i.aux = program.caches++;
        return r;
    }
    if (starts(name, "simd_") || starts(name, "quad_")) return group(full, name.substr(5), sign, name[0] == 'q', v);
    if (name == "dot") {
        Refs a = argument(0), b = argument(1);
        Handler h = a[0].element == F32 ? dotF32 : a[0].element == F16 ? dotF16 : nullptr;
        if (!h) throw unsupported(full);
        Place pa = place(a), pb = place(b);
        Refs r = result(h, a[0].element, 1, Lanes, pa, pb, Nowhere, &l);
        l->i.imm = (int64_t)a.size();
        return r;
    }
    if (name == "any" || name == "all") {
        Refs a = argument(0);
        Place pa = place(a);
        Refs r = result(name == "any" ? anyOf : allOf, I1, 1, Lanes, pa, Nowhere, Nowhere, &l);
        l->i.imm = (int64_t)a.size();
        return r;
    }
    if (name == "sincos") {
        Refs a = argument(0), p = argument(1);
        Element el = a[0].element;
        Refs s = each(mathHandler("sin", el, 1), el, a), c = each(mathHandler("cos", el, 1), el, a);
        store(v->type, p, c);
        return s;
    }
    if (name == "pack" || name == "unpack") {
        Refs a = argument(0);
        bool pack = name == "pack";
        Element to = elementOf(scalar);
        // (unorm4x8, unorm4x8.srgb, unorm.rgb10a2...)
        std::string packing = words.at(1);
        if (words.size() > 2 && (words[2] == "srgb" || words[2][0] == 'r')) packing += "." + words[2];
        Handler h = packHandler(packing, pack, pack ? a[0].element : to);
        if (!h) throw unsupported(full);
        Place pa = place(a);
        size_t n = components(v->type);
        Refs r = result(h, to, n, Lanes, pa, Nowhere, Nowhere, &l);
        l->i.imm = (int64_t)(pack ? a.size() : n), l->i.imm2 = elementSizes[pack ? to : a[0].element];
        return r;
    }
    if (name == "dfdx" || name == "dfdy" || name == "fwidth") program.derivatives = true;

    // The rest work on each component by itself.
    if (count < 1 || count > 4 || v->type->kind == Type::Void) throw unsupported(full);
    std::vector<Refs> a;
    for (size_t i = 0; i < count; i++) a.push_back(argument(i));
    // (abs, clz and ctz may have a bool last, about what of 0)
    if (count == 2 && a[1][0].element == I1 && a[0][0].element != I1) a.pop_back();
    if (llvm) {
        static const struct { const char *from, *to; } names[] = {{"umin", "min.u"}, {"umax", "max.u"}, {"smin", "min.s"}, {"smax", "max.s"}, {"ctpop", "popcount"},
            {"ctlz", "clz"}, {"cttz", "ctz"}, {"minnum", "fmin"}, {"maxnum", "fmax"}, {"bitreverse", "reverse_bits"}, {"abs", "abs.s"}, {"usub", "sub_sat.u"}, {"fmuladd", "fma"}};
        for (auto &n : names) if (name == n.from) { name = n.to; break; }
    }
    Element el = a[0][0].element, to = elementOf(scalar);
    size_t n = components(v->type);
    Handler h = mathHandler(name + sign, el, a.size());
    if (!h) h = mathHandler(name, el, a.size());
    if (!h || a[0].size() != n) throw unsupported(full);
    for (auto &x : a) if (x.size() == 1 && n > 1) x.resize(n, x[0]);     // (one for all of them)
    if (a.size() == 4) {
        Place pa = place(a[0]), pb = place(a[1]), pc = place(a[2]), pd = place(a[3]);
        Refs r = result(h, to, n, (uint32_t)n * Lanes, pa, pb, pc, &l);
        l->list = {pd};
        return r;
    }
    return each(h, to, a[0], a.size() > 1 ? &a[1] : nullptr, a.size() > 2 ? &a[2] : nullptr);
}

// --- the whole ---

void
Lower::function(const Function *f, const Metadata *node)
{
    go(newBlock());
    std::vector<Refs> arguments;
    const Metadata *in = node ? node->at(2) : nullptr;
    // Whether something is there is a variable that has been worked out by now.
    auto there = [&](const Metadata *m, size_t at) {
        const Metadata *c = m->at(at);
        const Value *g = withoutCasts(c && c->at(0) ? c->at(0)->value : nullptr);
        auto found = g && g->global ? memory.places.find(g->global) : memory.places.end();
        return found == memory.places.end() || *(const uint8_t *)found->second;
    };
    for (size_t i = 0; i < f->arguments.size(); i++) {
        Refs r = reserve(f->arguments[i]->type);
        registers[(size_t)r.at(0).reg].pinned = true;
        arguments.push_back(r);
        const Metadata *n = in ? in->at(i) : nullptr;
        Argument a{"", n};
        const Type *t = f->arguments[i]->type;
        a.array = t->kind == Type::Pointer && t->space == 0;
        a.reg = (uint32_t)r[0].reg, a.components = (uint32_t)r.size(), a.element = r[0].element;
        if (n) {
            size_t from = 1;
            if (!strcmp(n->text(1), "air.function_constant")) {
                from = 3;
                if (!there(n, 2)) a.node = nullptr;
            }
            a.kind = n->text(from);
            if (!strcmp(a.kind, "air.patch_control_point_input")) {
                const Metadata *said = n->at(from + 1);
                const Value *g = withoutCasts(said && said->at(1) ? said->at(1)->value : nullptr);
                auto &members = program.points[g ? g->function : nullptr];
                members.clear();
                for (size_t k = from + 2; k < n->operands.size(); k++) {
                    const Metadata *m = n->at(k);
                    if (!m || m->kind != Metadata::Node) continue;
                    bool depends = !strcmp(m->text(0), "air.function_constant");
                    members.push_back({m, (uint32_t)m->number(depends ? 3 : 1), !depends || there(m, 1)});
                }
                if (!g) program.points.erase(nullptr);       // (it's never asked for one)
            }
            for (size_t k = from; k < n->operands.size(); k++) {
                if (!strcmp(n->text(k), "air.location_index")) a.location = (uint32_t)n->number(k + 1), a.count = (uint32_t)n->number(k + 2);
                if (!strcmp(n->text(k), "air.address_space")) a.space = (uint32_t)n->number(k + 1);
            }
        }
        program.arguments.push_back(a);
    }
    Refs r = body(f, arguments);
    const Metadata *out = node ? node->at(1) : nullptr;
    if (!r.empty()) {
        // (kept in registers of their own, by the struct's members)
        const Type *t = f->type->elements[0];
        std::vector<const Type *> members{t};
        if (t->kind == Type::Struct) members.assign(t->elements.begin(), t->elements.end());
        size_t at = 0;
        for (size_t i = 0; i < members.size(); i++) {
            size_t n = components(members[i]);
            int32_t reg = newRegister((uint32_t)n * Lanes * elementSizes[r[at].element]);
            registers.back().pinned = true;
            copy(code(), {reg, 0}, &r[at], n, false);
            const Metadata *said = out ? out->at(i) : nullptr;
            if (said && !strcmp(said->text(0), "air.function_constant")) {
                bool given = there(said, 1);
                program.made.push_back(std::make_unique<Metadata>(*said));
                auto &words = program.made.back()->operands;
                words.erase(words.begin(), words.begin() + 2);
                said = given ? program.made.back().get() : nullptr;
            }
            program.outputs.push_back({said, (uint32_t)reg, (uint32_t)n, r[at].element});
            at += n;
        }
    }
    finish();
}

// Puts the blocks in order and gives registers their places.
void
Lower::finish()
{
    size_t n = blocks.size();
    struct Loop { uint32_t start, end; bool simple; };      // places in the order; one way in and one back
    std::vector<uint32_t> order;
    std::vector<Loop> loops;

    // Of a set of blocks, those that lie on a cycle go together, the one it's entered by first; and among
    // those the same goes for what's left when the ways back to that block are gone.
    std::function<void(const std::vector<uint32_t> &, uint32_t, int)> arrange = [&](const std::vector<uint32_t> &set, uint32_t entry, int level) {
        std::vector<int> index(n, -2), low(n);
        for (uint32_t b : set) index[b] = -1;
        std::vector<uint8_t> onStack(n);
        std::vector<uint32_t> stack;
        std::vector<std::vector<uint32_t>> groups;
        int counter = 0;
        struct Frame { uint32_t block; size_t next; };
        std::vector<Frame> frames{{entry, 0}};
        index[entry] = low[entry] = counter++, stack.push_back(entry), onStack[entry] = 1;
        while (!frames.empty()) {
            uint32_t b = frames.back().block;
            if (frames.back().next < blocks[b].edges.size()) {
                uint32_t to = blocks[b].edges[frames.back().next++].to;
                if (index[to] == -2 || (to == entry && level)) continue;
                if (index[to] == -1) {
                    index[to] = low[to] = counter++, stack.push_back(to), onStack[to] = 1;
                    frames.push_back({to, 0});
                } else if (onStack[to])
                    low[b] = std::min(low[b], index[to]);
                continue;
            }
            if (low[b] == index[b]) {
                groups.emplace_back();
                uint32_t x;
                do { x = stack.back(), stack.pop_back(), onStack[x] = 0, groups.back().push_back(x); } while (x != b);
            }
            frames.pop_back();
            if (!frames.empty()) low[frames.back().block] = std::min(low[frames.back().block], low[b]);
        }
        std::reverse(groups.begin(), groups.end());
        for (auto &g : groups) {
            uint32_t first = g.back();                       // (where the search came into it)
            std::vector<uint8_t> member(n);
            for (uint32_t b : g) member[b] = 1;
            size_t back = 0;
            for (uint32_t b : g)
                for (auto &e : blocks[b].edges) back += e.to == first && !(first == entry && level);
            if (g.size() == 1 && !back) { order.push_back(first); continue; }
            bool simple = back == 1;
            for (uint32_t b = 0; b < n; b++)
                if (!member[b])
                    for (auto &e : blocks[b].edges)
                        if (e.to != first && member[e.to]) simple = false;
            if (level > 200) throw Error("loops are too deep");
            size_t start = order.size(), at = loops.size();
            loops.push_back({});
            arrange(g, first, level + 1);
            loops[at] = {(uint32_t)start, (uint32_t)order.size(), simple};
        }
    };
    std::vector<uint32_t> all(n);
    for (uint32_t i = 0; i < n; i++) all[i] = i;
    arrange(all, 0, 0);
    std::vector<uint32_t> placeOf(n, ~0u);
    for (uint32_t i = 0; i < order.size(); i++) placeOf[order[i]] = i;

    // Where each register is written and read.
    struct Use { uint32_t block, first, last; };
    std::vector<std::vector<Use>> uses;
    std::vector<uint32_t> positions(order.size() + 1);
    auto count = [&]() {
        uint32_t position = 0;
        uses.assign(registers.size(), {});
        for (uint32_t k = 0; k < order.size(); k++) {
            positions[k] = position;
            auto touch = [&](Place p) {
                if (p.reg < 0) return;
                auto &u = uses[(size_t)p.reg];
                if (!u.empty() && u.back().block == k) u.back().last = position;
                else u.push_back({k, position, position});
            };
            auto low = [&](Low &l) {
                touch(l.a), touch(l.b), touch(l.c), touch(l.d);
                for (Place &p : l.list) touch(p);
                position++;
            };
            LowBlock &b = blocks[order[k]];
            for (auto &l : b.code) low(l);
            touch(b.cond);
            // (each way out is run by itself: what one of them needs, the others mustn't write over)
            for (auto &e : b.edges) for (auto &l : e.code) low(l);
            touch(b.cond);
            position++;
        }
        positions[order.size()] = position;
    };
    count();

    // In a loop, a value that's used after it (or over a way back other than the last block's) must
    // stay as it is for the threads that are gone.
    std::vector<int> inner(order.size(), -1);
    std::vector<uint8_t> tangled(order.size());
    for (size_t l = 0; l < loops.size(); l++)               // (outer ones come first)
        for (uint32_t k = loops[l].start; k < loops[l].end; k++) inner[k] = (int)l, tangled[k] |= !loops[l].simple;
    for (uint32_t k = 0; k < order.size(); k++) {
        if (inner[k] < 0) continue;
        const Loop &loop = loops[(size_t)inner[k]];
        std::vector<Low> out;
        auto &code = blocks[order[k]].code;
        for (Low &l : code) {
            bool keep = false;
            if (l.d.reg >= 0 && !l.masked)
                for (auto &x : uses[(size_t)l.d.reg]) keep = keep || (x.block != k && (tangled[k] || x.block < loop.start || x.block >= loop.end));
            if (!keep) { out.push_back(std::move(l)); continue; }
            Place to = l.d, from{newRegister(registers[(size_t)to.reg].bytes), to.offset};
            auto parts = l.parts;
            l.d = from;
            out.push_back(std::move(l));
            for (auto &p : parts) {
                Low m;
                m.i.run = moveHandler(p.size), m.i.n = p.bytes / p.size, m.masked = true;
                m.a = {from.reg, from.offset + p.offset}, m.d = {to.reg, to.offset + p.offset};
                out.push_back(std::move(m));
            }
        }
        code = std::move(out);
    }
    count();

    // From first to last use, and all of each loop it goes into or out of.
    struct Span { uint32_t start, end, reg; };
    std::vector<Span> spans;
    uint32_t last = positions[order.size()];
    for (size_t r = 0; r < registers.size(); r++) {
        auto &u = uses[r];
        if (registers[r].pinned) { spans.push_back({0, last, (uint32_t)r}); continue; }
        if (u.empty()) continue;
        Span s{u[0].first, u[0].last, (uint32_t)r};
        for (auto &x : u) s.start = std::min(s.start, x.first), s.end = std::max(s.end, x.last);
        for (auto &l : loops) {
            bool in = false, out = false;
            for (auto &x : u) (x.block >= l.start && x.block < l.end ? in : out) = true;
            if (in && (out || (!l.simple && u.size() > 1)))
                s.start = std::min(s.start, positions[l.start]), s.end = std::max(s.end, positions[l.end] - 1);
        }
        spans.push_back(s);
    }
    std::sort(spans.begin(), spans.end(), [](const Span &a, const Span &b) { return a.start < b.start; });
    uint32_t top = (uint32_t)program.constants.size();
    std::map<uint32_t, std::vector<uint32_t>> unused;        // by size
    std::multimap<uint32_t, uint32_t> ends;
    for (auto &s : spans) {
        while (!ends.empty() && ends.begin()->first < s.start) {
            Register &r = registers[ends.begin()->second];
            unused[r.bytes].push_back(r.place);
            ends.erase(ends.begin());
        }
        Register &r = registers[s.reg];
        auto at = unused.find(r.bytes);
        if (at != unused.end() && !at->second.empty()) r.place = at->second.back(), at->second.pop_back();
        else r.place = top, top += r.bytes;
        ends.insert({s.end, s.reg});
    }
    program.registers = top + 64;

    // And out it goes.
    auto where = [&](Place p) { return p.reg >= 0 ? registers[(size_t)p.reg].place + p.offset : p.offset; };
    auto put = [&](Low &l) {
        l.i.dst = where(l.d), l.i.a = where(l.a), l.i.b = where(l.b), l.i.c = where(l.c);
        if (!l.list.empty()) {
            l.i.aux = (uint32_t)program.lists.size();
            for (Place &p : l.list) program.lists.push_back(where(p));
        }
        program.code.push_back(l.i);
    };
    program.blocks.resize(order.size());
    for (uint32_t k = 0; k < order.size(); k++) {
        LowBlock &b = blocks[order[k]];
        Code &c = program.blocks[k];
        c.start = (uint32_t)program.code.size();
        for (auto &l : b.code) put(l);
        c.finish = (uint32_t)program.code.size();
        c.end = b.end, c.cond = where(b.cond), c.condSize = b.condSize, c.writes = b.writes, c.cases = std::move(b.cases);
        for (auto &e : b.edges) {
            Edge x{placeOf[e.to], (uint32_t)program.code.size(), 0};
            for (auto &l : e.code) put(l);
            x.end = (uint32_t)program.code.size();
            c.edges.push_back(x);
        }
    }
    for (auto &a : program.arguments) a.reg = registers[a.reg].place;
    for (auto &o : program.outputs) o.reg = registers[o.reg].place;
}

// Writes a constant as it lies in memory.
void
fill(const Value *v, const Type *t, uint8_t *to, const Memory &memory, int depth = 0)
{
    if (depth > 100) throw Error("a constant is too deep");
    switch (v->kind) {
    case Value::Null: case Value::Undef: return;
    case Value::Integer: case Value::FloatBits: memcpy(to, &v->bits, std::min<uint64_t>(t->size, 8)); return;
    case Value::Aggregate:
        for (size_t i = 0; i < v->elements.size(); i++) {
            const Type *e = t->kind == Type::Struct ? t->elements.at(i) : t->elements.at(0);
            fill(v->elements[i], e, to + (t->kind == Type::Struct ? t->offsets.at(i) : i * e->size), memory, depth + 1);
        }
        return;
    case Value::GlobalRef: {
        auto at = memory.places.find(v->global);
        if (at != memory.places.end()) memcpy(to, &at->second, 8);
        return;
    }
    case Value::FunctionRef: {
        uint64_t p = memory.pointer(v->function);
        memcpy(to, &p, sizeof p);
        return;
    }
    case Value::Expression:
        if (v->instruction->op == Instruction::Cast && t->kind == Type::Pointer) return fill(v->instruction->operands[0], t, to, memory, depth + 1);
        break;
    default: break;
    }
    throw Error("a constant isn't supported");
}

// What `constexpr sampler` leaves: two words of bits.
SoftSampler
samplerFrom(uint64_t a, uint64_t b)
{
    static const uint8_t address[8] = {5 /* to a border */, 0, 2, 3, 4, 0, 0, 0};
    static const uint8_t compare[16] = {0, 1, 3, 4, 6, 2, 5, 7, 0};
    auto half = [](uint64_t bits) {
        _Float16 h;
        memcpy(&h, &bits, 2);
        return (float)h;
    };
    if ((a >> 9 & 3) > 1 || (a >> 11 & 3) > 1) throw Error("bicubic filtering isn't supported");
    SoftSampler s = {};
    s.s = address[a & 7], s.t = address[a >> 3 & 7], s.r = address[a >> 6 & 7];
    s.mag = a >> 9 & 3, s.min = a >> 11 & 3, s.mip = a >> 13 & 3;
    s.normalized = !(a >> 15 & 1);
    s.compare = compare[a >> 16 & 15], s.compares = true;
    s.anisotropy = (uint8_t)((a >> 20 & 15) + 1);
    s.lod_min = half(a >> 24), s.lod_max = half(a >> 40), s.lod_bias = half(b);
    s.border = a >> 56 & 3, s.reduction = a >> 58 & 3;
    return s;
}

// The bodies of functions that modules only name, and the libraries' modules that have them.
Modules
link(const std::shared_ptr<Module> &first, const Modules &libraries, const std::vector<Callable> &callables, std::map<const Function *, const Function *> &links)
{
    Modules used, waiting{first};
    if (libraries.empty() && callables.empty()) return used;
    std::map<std::string, std::pair<const Function *, std::shared_ptr<Module>>> known;
    for (auto &c : callables) {
        known.try_emplace(c.name, c.function, c.module);
        if (c.module != first && std::find(used.begin(), used.end(), c.module) == used.end()) used.push_back(c.module), waiting.push_back(c.module);
    }
    for (auto &m : libraries)
        for (auto &f : m->functions)
            if (f->exported) known.try_emplace(f->name, f.get(), m);
    while (!waiting.empty()) {
        std::shared_ptr<Module> m = waiting.back();
        waiting.pop_back();
        for (auto &f : m->functions) {
            if (!f->declared) continue;
            auto at = known.find(symbol(f->name));
            if (at == known.end()) continue;
            links[f.get()] = at->second.first;
            auto &from = at->second.second;
            if (from != first && std::find(used.begin(), used.end(), from) == used.end()) used.push_back(from), waiting.push_back(from);
        }
    }
    return used;
}

}  // namespace

std::unique_ptr<Program>
compile(std::shared_ptr<Module> module, const Function *function, const Metadata *node, const FunctionConstants &constants, const Modules &libraries,
        const std::vector<Callable> &callables, unsigned depth)
{
    std::unique_ptr<Program> p(new Program);
    p->module = module, p->node = node;
    Memory memory;
    p->linked = link(module, libraries, callables, memory.links);
    for (auto &c : callables) memory.callables.push_back(c.function);
    memory.levels = depth;
    Modules modules{module};
    modules.insert(modules.end(), p->linked.begin(), p->linked.end());

    for (auto &m : modules) for (auto *s : m->named["air.sampler_states"]) {
        const Value *g = withoutCasts(s->at(1) ? s->at(1)->value : nullptr);
        if (!g || g->kind != Value::GlobalRef || !g->global->initial) continue;
        const Value *v = g->global->initial;
        uint64_t bits[2] = {0, 0};
        if (v->elements.empty()) bits[0] = v->bits & ~(1ull << 63);     // (before macOS 26: one word, with a mark)
        for (size_t i = 0; i < v->elements.size() && i < 2; i++) bits[i] = v->elements[i]->bits;
        p->samplerStates.emplace_back(new SoftSampler(samplerFrom(bits[0], bits[1])));
        p->samplers.push_back(soft_handle_new(SOFT_HANDLE_SAMPLER, p->samplerStates.back().get()));
        memory.samplers[g->global] = p->samplers.back();
    }

    // Places for variables, then what they start as.
    uint64_t size = 0;
    for (auto &m : modules) for (auto &g : m->globals) {
        if (starts(g->name, "llvm.") || !g->type->size) continue;
        uint64_t align = std::max<uint64_t>({g->align, g->type->align, 1});
        uint64_t at = ((g->space == 3 ? p->threadgroup : size) + align - 1) / align * align;
        memory.places[g.get()] = at;
        at += g->type->size;
        if (at > (64 << 20)) throw Error("the program's variables are too large");
        if (g->space == 3) p->threadgroup = (uint32_t)at; else size = at;
    }
    p->globals.resize(size / 8 + 3);
    uint64_t base = ((uint64_t)p->globals.data() + 15) & ~15ull;
    for (auto &[g, at] : memory.places)
        if (g->space != 3) at += base;
    for (auto &[g, at] : memory.places)
        if (g->space != 3 && g->initial) fill(g->initial, g->type, (uint8_t *)at, memory);

    auto given = [&](const std::shared_ptr<Module> &m, const char *name, uint32_t index) {
        if (m == module) return constants ? constants(name, index) : FunctionConstant();
        for (auto &c : callables) if (c.module == m) return c.constants ? c.constants(name, index) : FunctionConstant();
        return FunctionConstant();
    };
    for (auto &m : modules) for (auto *c : m->named["air.function_constants"]) {
        const Value *g = withoutCasts(c->at(0) ? c->at(0)->value : nullptr);
        if (!g || !g->global || !memory.places.count(g->global)) continue;
        uint64_t at = memory.places[g->global];
        FunctionConstant k = given(m, c->text(2), (uint32_t)c->number(3));
        memory.defined[at] = k.defined;
        if (k.defined) memcpy((void *)at, k.bytes, std::min<uint64_t>(sizeof k.bytes, g->global->type->size));
    }

    // Variables that are worked out from others: what the module's constructors do.
    for (auto &m : modules) for (auto &g : m->globals) {
        if (g->name != "llvm.global_ctors" || !g->initial) continue;
        for (auto *entry : g->initial->elements) {
            const Value *f = withoutCasts(entry->elements.size() > 1 ? entry->elements[1] : nullptr);
            if (!f || !f->function || f->function->declared) continue;
            Program start;
            start.module = m;
            Lower(start, memory).function(f->function, nullptr);
            Shared shared(&start);
            shared.own = {base, base + size};
            Wave w;
            w.prepare(&shared);
            w.begin(1);
            w.run();
            if (shared.stopped) throw Error("a constant takes too long to work out");
        }
    }

    if (node)
        for (size_t i = 3; i < node->operands.size(); i++) {
            const Metadata *m = node->at(i);
            if (!m) continue;
            if (m->kind == Metadata::String && m->string == "early_fragment_tests") p->earlyFragmentTests = true;
            if (!strcmp(m->text(0), "air.max_work_group_size")) p->maxThreads = (uint32_t)m->number(1);
        }
    Lower lower(*p, memory);
    lower.function(function, node);
    if (!lower.notLoaded.empty()) {
        std::string all;
        for (auto &name : lower.notLoaded) all += "error: unresolved visible function reference: " + name + "\n  Reason: visible function not loaded\n";
        throw NotLoaded(all);
    }
    if (!lower.undefined.empty()) {
        std::string all = "Undefined symbols:\n";
        for (auto &name : lower.undefined) all += "  " + name + ", referenced from: " + function->name + "\n";
        throw Undefined(all);
    }
    return p;
}

const SoftSampler *
samplerOf(uint64_t word)
{
    if (!(word >> 63)) return (const SoftSampler *)soft_handle_get(word, SOFT_HANDLE_SAMPLER);
    static thread_local struct { uint64_t word; bool good; SoftSampler sampler; } kept[4];
    static thread_local unsigned next;
    for (auto &k : kept) if (k.word == word) return k.good ? &k.sampler : nullptr;
    auto &k = kept[next++ % 4];
    k.word = word, k.good = true;
    try { k.sampler = samplerFrom(word & ~(1ull << 63), 0); } catch (const std::exception &) { k.good = false; }
    return k.good ? &k.sampler : nullptr;
}

}  // namespace air
