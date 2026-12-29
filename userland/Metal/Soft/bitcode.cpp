// SPDX-License-Identifier: MIT OR Apache-2.0
// Reads an LLVM bitcode module (https://llvm.org/docs/BitCodeFormat.html) as far as AIR
// goes: types, globals, constants, function bodies and metadata. Debug information,
// attributes and use lists are skipped.
#include "air.h"
#include <algorithm>
#include <cstring>

namespace air {
namespace {

// --- the bit stream: blocks of records, whose layout abbreviations describe ---

struct AbbrevOp { enum { Literal, Fixed, VBR, Array, Char6, Blob } kind; uint64_t value; };
using Abbrev = std::vector<AbbrevOp>;

struct Record {
    uint32_t code = 0;
    std::vector<uint64_t> v;
    const uint8_t *blob = nullptr;
    size_t blobLength = 0;
    size_t size() const { return v.size(); }
    uint64_t operator[](size_t i) const { if (i >= v.size()) throw Error("a record is too short"); return v[i]; }
    std::string text(size_t from = 0) const { return from < v.size() ? std::string(v.begin() + (long)from, v.end()) : std::string(); }
};

class Stream {
public:
    Stream(const uint8_t *bytes, size_t length) : bytes(bytes), end(length * 8) {}
    uint64_t at = 0;

    uint64_t fixed(unsigned n)
    {
        if (at + n > end || n > 64)
            throw Error("the bitcode ends too soon");
        uint64_t v = 0;
        for (unsigned got = 0; got < n;) {
            unsigned bit = at & 7, take = std::min(8 - bit, n - got);
            v |= (uint64_t)((bytes[at >> 3] >> bit) & ((1u << take) - 1)) << got;
            got += take, at += take;
        }
        return v;
    }
    uint64_t vbr(unsigned n)
    {
        uint64_t v = 0;
        for (unsigned shift = 0;; shift += n - 1) {
            uint64_t part = fixed(n);
            if (shift < 64)
                v |= (part & ((1ull << (n - 1)) - 1)) << shift;
            if (!(part >> (n - 1)))
                return v;
        }
    }
    void align() { at = (at + 31) & ~31ull; }
    bool atEnd() const { return at + 32 > end; }

    std::vector<Abbrev> abbrevs;
    unsigned width = 2;

    enum What { End, Block, Rec };
    // The next thing in this block. A block's id is left in the record's code (enter() or skip() it).
    What next(Record &r)
    {
        for (;;) {
            uint64_t id = fixed(width);
            if (id == 0) { align(); return End; }
            if (id == 1) { r.code = (uint32_t)vbr(8); return Block; }
            if (id == 2) { abbrevs.push_back(define()); continue; }
            r.v.clear(), r.blob = nullptr;
            if (id == 3) {
                r.code = (uint32_t)vbr(6);
                uint64_t n = vbr(6);
                if (n > end) throw Error("a record is too long");
                r.v.reserve(n);
                while (n--) r.v.push_back(vbr(6));
                return Rec;
            }
            if (id - 4 >= abbrevs.size()) throw Error("an abbreviation isn't there");
            const Abbrev &a = abbrevs[id - 4];
            bool first = true;
            auto add = [&](uint64_t v) { if (first) r.code = (uint32_t)v, first = false; else r.v.push_back(v); };
            for (size_t i = 0; i < a.size(); i++) {
                if (a[i].kind == AbbrevOp::Array) {
                    uint64_t n = vbr(6);
                    if (n > end || i + 1 >= a.size()) throw Error("an array is too long");
                    r.v.reserve(r.v.size() + n);
                    while (n--) add(scalar(a[i + 1]));
                    break;
                }
                if (a[i].kind == AbbrevOp::Blob) {
                    uint64_t n = vbr(6);
                    align();
                    if (n > (end - at) / 8) throw Error("a blob is too long");
                    r.blob = bytes + at / 8, r.blobLength = n;
                    at += n * 8;
                    align();
                    continue;
                }
                add(scalar(a[i]));
            }
            return Rec;
        }
    }

    // Reads a block with a function called for each block (which must read or skip it) and record in it.
    template <class B, class R> void block(uint32_t id, B onBlock, R onRecord)
    {
        unsigned outerWidth = width;
        auto outer = std::move(abbrevs);
        width = (unsigned)vbr(4);
        align();
        fixed(32);
        abbrevs = info[id];
        Record r;
        for (;;) {
            What w = next(r);
            if (w == End) break;
            if (w == Block) onBlock(r.code);
            else onRecord(r);
        }
        width = outerWidth, abbrevs = std::move(outer);
    }
    void skip()
    {
        vbr(4);
        align();
        uint64_t words = fixed(32);
        if (words > (end - at) / 32) throw Error("a block is too long");
        at += words * 32;
    }
    // Block 0 gives other blocks abbreviations.
    void blockInfo()
    {
        unsigned outerWidth = width;
        auto outer = std::move(abbrevs);
        width = (unsigned)vbr(4);
        align();
        fixed(32);
        uint64_t about = 0;
        for (;;) {
            uint64_t id = fixed(width);
            if (id == 0) { align(); break; }
            if (id == 2) { info[(uint32_t)about].push_back(define()); continue; }
            if (id != 3) throw Error("a block info block has something else in it");
            uint64_t code = vbr(6), n = vbr(6);
            for (uint64_t i = 0; i < n; i++) {
                uint64_t v = vbr(6);
                if (code == 1 && i == 0) about = v;
            }
        }
        width = outerWidth, abbrevs = std::move(outer);
    }

private:
    const uint8_t *bytes;
    uint64_t end;
    std::map<uint32_t, std::vector<Abbrev>> info;

    uint64_t scalar(const AbbrevOp &o)
    {
        switch (o.kind) {
        case AbbrevOp::Literal: return o.value;
        case AbbrevOp::Fixed: return o.value ? fixed((unsigned)o.value) : 0;
        case AbbrevOp::VBR: return o.value ? vbr((unsigned)o.value) : 0;
        case AbbrevOp::Char6: return (uint8_t) "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._"[fixed(6)];
        default: throw Error("an abbreviation is wrong");
        }
    }
    Abbrev define()
    {
        Abbrev a;
        for (uint64_t n = vbr(5); n--;) {
            if (fixed(1)) { a.push_back({AbbrevOp::Literal, vbr(8)}); continue; }
            switch (fixed(3)) {
            case 1: a.push_back({AbbrevOp::Fixed, vbr(5)}); break;
            case 2: a.push_back({AbbrevOp::VBR, vbr(5)}); break;
            case 3: a.push_back({AbbrevOp::Array, 0}); break;
            case 4: a.push_back({AbbrevOp::Char6, 0}); break;
            case 5: a.push_back({AbbrevOp::Blob, 0}); break;
            default: throw Error("an abbreviation is wrong");
            }
        }
        return a;
    }
};

// Signed numbers have their sign in the lowest bit.
int64_t signedNumber(uint64_t v) { return v & 1 ? (v == 1 ? INT64_MIN : -(int64_t)(v >> 1)) : (int64_t)(v >> 1); }

// --- the module ---

class Reader {
public:
    Reader(const uint8_t *bytes, size_t length) : s(bytes, length), m(new Module) {}

    std::unique_ptr<Module> read()
    {
        if (s.fixed(32) != 0xdec04342)
            throw Error("this isn't bitcode");
        // The names come after the module that uses them, so they're looked for first.
        uint64_t start = s.at;
        scan([&](uint32_t id) {
            if (id != 23) { s.skip(); return; }
            s.block(id, [&](uint32_t) { s.skip(); }, [&](Record &r) { if (r.code == 1 && r.blob) names.assign((const char *)r.blob, r.blobLength); });
        });
        s.at = start;
        bool found = false;
        scan([&](uint32_t id) {
            if (id != 8 || found) { s.skip(); return; }
            found = true;
            module();
        });
        if (!found)
            throw Error("there's no module in the bitcode");
        return std::move(m);
    }

private:
    Stream s;
    std::unique_ptr<Module> m;
    std::string names;
    uint64_t version = 0;
    std::vector<Type *> types;
    std::vector<Value *> values;             // by number: globals, constants, then a function's own
    std::vector<std::pair<Global *, uint64_t>> initials;
    std::vector<Function *> bodies;
    size_t nextBody = 0;
    std::vector<Metadata *> metadata;

    template <class F> void scan(F f)
    {
        s.width = 2, s.abbrevs.clear();
        while (!s.atEnd()) {
            if (s.fixed(2) != 1)
                break;                       // (padding)
            uint32_t id = (uint32_t)s.vbr(8);
            f(id);
        }
    }

    Type *type(uint64_t id)
    {
        if (id >= types.size() || !types[id]) throw Error("a type isn't there");
        return types[id];
    }
    Type *newType(Type::Kind kind) { m->types.emplace_back(new Type); m->types.back()->kind = kind; return m->types.back().get(); }
    Value *newValue(Value::Kind kind, Type *t)
    {
        m->values.emplace_back(new Value);
        m->values.back()->kind = kind, m->values.back()->type = t;
        return m->values.back().get();
    }
    std::string name(const Record &r) const
    {
        uint64_t from = r[0], n = r[1];
        return from <= names.size() && n <= names.size() - from ? names.substr(from, n) : std::string();
    }
    // One that's used before it's made is a placeholder, filled in later.
    Value *value(uint64_t id, Type *t = nullptr)
    {
        if (id > values.size() + (1 << 24)) throw Error("a value isn't there");
        if (id >= values.size()) values.resize(id + 1);
        if (!values[id]) values[id] = newValue(Value::Placeholder, t);
        return values[id];
    }
    // The value with a number is this one.
    void define(uint64_t id, Value *v)
    {
        if (id >= values.size()) values.resize(id + 1);
        if (Value *p = values[id]) {
            // (what refers to the placeholder keeps doing so: it takes on what the value is)
            Type *t = v->type;
            p->kind = v->kind, p->type = t, p->bits = v->bits, p->elements = std::move(v->elements);
            p->instruction = std::move(v->instruction), p->global = v->global, p->function = v->function;
        } else
            values[id] = v;
    }

    void module()
    {
        std::vector<Type *> named;
        s.block(8, [&](uint32_t id) {
            switch (id) {
            case 0: s.blockInfo(); break;
            case 17: readTypes(); break;
            case 11: readConstants(); break;
            case 15: readMetadata(); break;
            case 14: readSymbols(); break;
            case 12: readFunction(); break;
            default: s.skip();
            } }, [&](Record &r) {
            switch (r.code) {
            case 1: version = r[0]; break;
            case 2: m->triple = r.text(); break;
            case 7: readGlobal(r); break;
            case 8: readFunctionHeader(r); break;
            case 14: throw Error("aliases aren't read");
            } });
        for (auto &[g, id] : initials)
            g->initial = value(id);
    }

    // --- types ---

    void readTypes()
    {
        std::string pending;
        auto add = [&](Type *t) { types.push_back(t); };
        s.block(17, [&](uint32_t) { s.skip(); }, [&](Record &r) {
            Type *t = nullptr;
            switch (r.code) {
            case 1: return;
            case 2: t = newType(Type::Void); break;
            case 3: t = newType(Type::Float); break;
            case 4: t = newType(Type::Double); break;
            case 5: t = newType(Type::Label); break;
            case 6: t = newType(Type::Opaque); t->name = std::move(pending); pending.clear(); break;
            case 7: t = newType(Type::Int); t->bits = (uint32_t)r[0]; break;
            // (what a pointer points to may come later: its number is kept, and looked up at the end)
            case 8: t = newType(Type::Pointer); t->space = r.size() > 1 ? (uint32_t)r[1] : 0; t->count = r[0] + 1; break;
            case 10: t = newType(Type::Half); break;
            case 23: t = newType(Type::BFloat); break;
            case 11: case 12:
                t = newType(r.code == 11 ? Type::Array : Type::Vector);
                t->count = r[0], t->elements = {nullptr}, t->offsets = {r[1]};
                break;
            case 16: t = newType(Type::Metadata); break;
            case 22: t = newType(Type::Token); break;
            case 19: pending = r.text(); return;
            case 18: case 20:
                t = newType(Type::Struct);
                t->packed = r[0];
                t->offsets.assign(r.v.begin() + 1, r.v.end());
                if (r.code == 20) t->name = std::move(pending), pending.clear();
                break;
            case 21: t = newType(Type::Function); t->offsets.assign(r.v.begin() + 1, r.v.end()); break;
            case 25: t = newType(Type::Pointer); t->space = (uint32_t)r[0]; break;
            default: throw Error("a type isn't known (" + std::to_string(r.code) + ")");
            }
            add(t);
        });
        for (Type *t : types) {
            if (t->kind == Type::Pointer) {
                if (t->count) t->elements = {type(t->count - 1)};
                t->count = 0;
            } else if (t->kind == Type::Array || t->kind == Type::Vector || t->kind == Type::Struct || t->kind == Type::Function) {
                t->elements.clear();
                for (uint64_t id : t->offsets) t->elements.push_back(type(id));
                t->offsets.clear();
            }
        }
        for (Type *t : types)
            layOut(t, 0);
    }

    // Sizes and alignments, as AIR's data layout has them: vectors are as aligned as they're long, those of 3 as 4.
    static void layOut(Type *t, int depth)
    {
        if (t->sized) return;
        if (depth > 200) throw Error("a type contains itself");
        t->sized = true;
        switch (t->kind) {
        case Type::Half: case Type::BFloat: t->size = t->align = 2; break;
        case Type::Float: t->size = t->align = 4; break;
        case Type::Double: case Type::Pointer: t->size = t->align = 8; break;
        case Type::Int: t->size = t->align = t->bits <= 8 ? 1 : t->bits <= 16 ? 2 : t->bits <= 32 ? 4 : 8; break;
        case Type::Array:
            layOut(t->elements[0], depth + 1);
            t->align = t->elements[0]->align, t->size = t->elements[0]->size * t->count;
            break;
        case Type::Vector: {
            layOut(t->elements[0], depth + 1);
            uint64_t bytes = t->elements[0]->size * t->count;
            t->align = 1;
            while (t->align < bytes) t->align *= 2;
            t->size = t->align;
            break;
        }
        case Type::Struct: {
            uint64_t at = 0;
            t->align = 1;
            for (Type *e : t->elements) {
                layOut(e, depth + 1);
                uint64_t align = t->packed ? 1 : e->align;
                at = (at + align - 1) / align * align;
                t->offsets.push_back(at);
                at += e->size;
                t->align = std::max(t->align, align);
            }
            t->size = (at + t->align - 1) / t->align * t->align;
            break;
        }
        default: break;
        }
    }
    Type *pointerTo(uint32_t space)
    {
        for (auto &t : m->types)
            if (t->kind == Type::Pointer && t->space == space && t->elements.empty()) return t.get();
        Type *t = newType(Type::Pointer);
        t->space = space, t->size = t->align = 8, t->sized = true;
        return t;
    }

    // --- globals and functions ---

    void readGlobal(Record &r)
    {
        size_t o = version >= 2 ? 2 : 0;
        m->globals.emplace_back(new Global);
        Global *g = m->globals.back().get();
        if (o) g->name = name(r);
        Type *t = type(r[o]);
        uint64_t flags = r[o + 1];
        if (flags & 2)
            g->space = (uint32_t)(flags >> 2);
        else {
            if (t->kind != Type::Pointer || !t->element()) throw Error("a global's type is wrong");
            g->space = t->space, t = t->element();
        }
        g->type = t;
        if (r[o + 2]) initials.push_back({g, r[o + 2] - 1});
        if (r.size() > o + 4 && r[o + 4]) g->align = 1u << (r[o + 4] - 1);
        Value *v = newValue(Value::GlobalRef, pointerTo(g->space));
        v->global = g;
        define(values.size(), v);
    }

    void readFunctionHeader(Record &r)
    {
        size_t o = version >= 2 ? 2 : 0;
        m->functions.emplace_back(new Function);
        Function *f = m->functions.back().get();
        if (o) f->name = name(r);
        f->type = type(r[o]);
        if (f->type->kind == Type::Pointer) f->type = f->type->element();
        if (!f->type || f->type->kind != Type::Function) throw Error("a function's type is wrong");
        f->declared = r[o + 2];
        f->exported = !f->declared && r[o + 3] != 3 && r[o + 3] != 9;   // (internal, private)
        if (!f->declared) bodies.push_back(f);
        Value *v = newValue(Value::FunctionRef, pointerTo(0));
        v->function = f;
        define(values.size(), v);
    }

    // Names of globals and functions, in modules from before there was a string table.
    void readSymbols()
    {
        s.block(14, [&](uint32_t) { s.skip(); }, [&](Record &r) {
            if (version >= 2 || (r.code != 1 && r.code != 3)) return;
            Value *v = r[0] < values.size() ? values[r[0]] : nullptr;
            std::string n = r.text(r.code == 3 ? 2 : 1);
            if (v && v->kind == Value::FunctionRef) v->function->name = n;
            else if (v && v->kind == Value::GlobalRef) v->global->name = n;
        });
    }

    // --- constants ---

    void readConstants()
    {
        Type *t = nullptr;
        s.block(11, [&](uint32_t) { s.skip(); }, [&](Record &r) {
            Value *v = nullptr;
            auto expression = [&](Instruction::Op op, uint32_t code) {
                v = newValue(Value::Expression, t);
                v->instruction.reset(new Instruction{op, code, {}, {}, {}, nullptr, 0});
                return v->instruction.get();
            };
            auto number = [&](Type *e, uint64_t bits) {
                Value *n = newValue(e->isFloat() ? Value::FloatBits : Value::Integer, e);
                n->bits = bits;
                return n;
            };
            switch (r.code) {
            case 1: t = type(r[0]); return;
            case 2: v = newValue(Value::Null, t); break;
            case 3: case 26: v = newValue(Value::Undef, t); break;
            case 4: v = number(t, (uint64_t)signedNumber(r[0])); break;
            case 5: throw Error("integers of more than 64 bits aren't read");
            case 6: v = number(t, r[0]); break;
            case 7:
                v = newValue(Value::Aggregate, t);
                for (uint64_t id : r.v) v->elements.push_back(value(id));
                break;
            case 8: case 9: case 22:
                v = newValue(Value::Aggregate, t);
                for (uint64_t bits : r.v) v->elements.push_back(number(t->element(), bits));
                if (r.code == 9) v->elements.push_back(number(t->element(), 0));
                break;
            case 10: { auto *i = expression(Instruction::Binary, (uint32_t)r[0]); i->operands = {value(r[1]), value(r[2])}; break; }
            case 11: { auto *i = expression(Instruction::Cast, (uint32_t)r[0]); i->operands = {value(r[2], type(r[1]))}; break; }
            case 12: case 20: case 24: case 32: {
                auto *i = expression(Instruction::GEP, 0);
                size_t at = 0;
                if (r.code == 32) i->type = type(r[at++]), at++;     // (LLVM 19 and later: always a type, and flags)
                else if (r.code == 24 || r.size() % 2) i->type = type(r[at++]);
                if (r.code == 24) at++;
                for (; at + 1 < r.size(); at += 2) i->operands.push_back(value(r[at + 1], type(r[at])));
                if (!i->type) i->type = i->operands.at(0)->type->element();
                break;
            }
            case 13: { auto *i = expression(Instruction::Select, 0); i->operands = {value(r[0]), value(r[1]), value(r[2])}; break; }
            case 17: { auto *i = expression(Instruction::Compare, (uint32_t)r[3]); i->operands = {value(r[1]), value(r[2])}; break; }
            default: throw Error("a constant isn't known (" + std::to_string(r.code) + ")");
            }
            define(nextValue(), v);
        });
    }
    // Where the next value goes: after the last one that isn't a placeholder.
    uint64_t defined = 0;
    uint64_t nextValue()
    {
        defined = std::max<uint64_t>(defined, m->globals.size() + m->functions.size());
        return defined++;
    }

    // --- metadata ---

    Metadata *node(uint64_t id)
    {
        if (id > (1 << 26)) throw Error("metadata isn't there");
        if (id >= metadata.size()) metadata.resize(id + 1);
        if (!metadata[id]) { m->metadata.emplace_back(new Metadata); metadata[id] = m->metadata.back().get(); }
        return metadata[id];
    }
    void readMetadata()
    {
        uint64_t next = 0;
        std::string pending;
        s.block(15, [&](uint32_t) { s.skip(); }, [&](Record &r) {
            switch (r.code) {
            case 1: { Metadata *n = node(next++); n->kind = Metadata::String, n->string = r.text(); break; }
            case 2: { Metadata *n = node(next++); n->kind = Metadata::Constant, n->value = value(r[1], type(r[0])); break; }
            case 3: case 5: {
                Metadata *n = node(next++);
                n->kind = Metadata::Node;
                for (uint64_t id : r.v) n->operands.push_back(id ? node(id - 1) : nullptr);
                break;
            }
            case 4: pending = r.text(); break;
            case 10: {
                auto &list = m->named[pending];
                for (uint64_t id : r.v) list.push_back(node(id));
                break;
            }
            case 35: {
                // (how many, where the characters start; the lengths come first, as a stream of their own)
                uint64_t count = r[0], start = r[1];
                if (!r.blob || start > r.blobLength) throw Error("metadata strings are wrong");
                Stream lengths(r.blob, start);
                const char *p = (const char *)r.blob + start, *end = (const char *)r.blob + r.blobLength;
                while (count--) {
                    uint64_t n = lengths.vbr(6);
                    if (n > (uint64_t)(end - p)) throw Error("metadata strings are wrong");
                    Metadata *x = node(next++);
                    x->kind = Metadata::String, x->string.assign(p, n);
                    p += n;
                }
                break;
            }
            case 6: case 36: case 38: case 39: break;
            default: next++;                 // (debug information: only counted)
            }
        });
    }

    // --- function bodies ---

    void readFunction()
    {
        if (nextBody >= bodies.size()) throw Error("a function has no declaration");
        Function *f = bodies[nextBody++];
        size_t outer = nextValue();          // (this one isn't used up)
        defined = outer;
        std::vector<Value *> before(values.begin(), values.begin() + (long)std::min(values.size(), outer));
        values = before;
        for (size_t i = 1; i < f->type->elements.size(); i++) {
            Value *a = newValue(Value::Argument, f->type->elements[i]);
            a->bits = i - 1;
            f->arguments.push_back(a);
            define(defined++, a);
        }
        size_t block = 0;
        auto here = [&]() -> Block & { if (block >= f->blocks.size()) throw Error("a block isn't there"); return f->blocks[block]; };

        s.block(12, [&](uint32_t id) {
            if (id == 11) readConstants();
            else s.skip(); }, [&](Record &r) {
            size_t at = 0;
            // Operands are counted back from here; one not made yet says its type.
            auto operand = [&]() {
                uint64_t back = r[at++], id = defined - (uint32_t)back;
                if ((uint32_t)back > defined) id = defined + (uint32_t)(0 - (uint32_t)back);
                if (id < defined) return value(id);
                return value(id, type(r[at++]));
            };
            auto plain = [&](Type *t) {
                uint32_t back = (uint32_t)r[at++];
                return value(back > defined ? defined + (uint32_t)(0 - back) : defined - back, t);
            };
            Type *t = nullptr;
            auto *i = new Instruction{};
            std::unique_ptr<Instruction> own(i);
            bool ends = false;
            switch (r.code) {
            case 1: f->blocks.resize(std::min<uint64_t>(r[0], 1 << 20)); return;
            case 2: { i->op = Instruction::Binary; Value *a = operand(); i->operands = {a, plain(a->type)}; i->code = (uint32_t)r[at]; t = a->type; break; }
            case 3: { i->op = Instruction::Cast; i->operands = {operand()}; t = type(r[at++]); i->code = (uint32_t)r[at]; break; }
            case 4: case 30: case 43: {
                i->op = Instruction::GEP;
                if (r.code == 43) at++, i->type = type(r[at++]);
                while (at < r.size()) i->operands.push_back(operand());
                if (i->operands.empty()) throw Error("an address has no base");
                if (!i->type) i->type = i->operands[0]->type->element();
                t = i->operands[0]->type;
                for (Value *v : i->operands)
                    if (v->type && v->type->kind == Type::Vector) throw Error("vectors of addresses aren't read");
                break;
            }
            case 5: case 29: {
                i->op = Instruction::Select;
                Value *a = operand(), *b = plain(a->type), *c = r.code == 5 ? plain(nullptr) : operand();
                i->operands = {c, a, b}, t = a->type;
                break;
            }
            case 6: { i->op = Instruction::ExtractElement; Value *a = operand(); i->operands = {a, operand()}; t = a->type->element(); break; }
            case 7: { i->op = Instruction::InsertElement; Value *a = operand(), *b = plain(a->type->element()); i->operands = {a, b, operand()}; t = a->type; break; }
            case 8: {
                i->op = Instruction::Shuffle;
                Value *a = operand(), *b = plain(a->type), *c = operand();
                i->operands = {a, b, c};
                t = vector(a->type->element(), c->type->count);
                break;
            }
            case 9: case 28: {
                i->op = Instruction::Compare;
                Value *a = operand();
                i->operands = {a, plain(a->type)}, i->code = (uint32_t)r[at];
                t = a->type->kind == Type::Vector ? vector(integer(1), a->type->count) : integer(1);
                break;
            }
            case 10: i->op = Instruction::Return; if (r.size()) i->operands = {operand()}; ends = true; break;
            case 11:
                i->op = Instruction::Branch, i->blocks = {(uint32_t)r[0]}, ends = true;
                if (r.size() > 1) i->blocks.push_back((uint32_t)r[1]), at = 2, i->operands = {plain(integer(1))};
                break;
            case 12: {
                i->op = Instruction::Switch, ends = true;
                Type *c = type(r[0]);
                at = 1;
                i->operands = {plain(c)}, i->blocks = {(uint32_t)r[at++]};
                for (; at + 1 < r.size(); at += 2) i->operands.push_back(value(r[at], c)), i->blocks.push_back((uint32_t)r[at + 1]);
                break;
            }
            case 15: i->op = Instruction::Unreachable, ends = true; break;
            case 16:
                i->op = Instruction::Phi, t = type(r[0]);
                for (at = 1; at + 1 < r.size(); at += 2) {
                    i->operands.push_back(value(defined - (uint64_t)signedNumber(r[at]), t));
                    i->blocks.push_back((uint32_t)r[at + 1]);
                }
                break;
            case 19: {
                i->op = Instruction::Alloca;
                i->type = type(r[0]);
                uint64_t flags = r[3];
                if (!(flags & 64)) i->type = i->type->element();
                i->operands = {value(r[2], type(r[1]))};
                i->align = (flags & 31) ? 1u << ((flags & 31) - 1) : 0;
                t = flags & 64 ? pointerTo(0) : type(r[0]);
                break;
            }
            case 20: { i->op = Instruction::Load; Value *p = operand(); i->operands = {p}; t = r.size() - at == 3 ? type(r[at]) : p->type->element(); break; }
            case 24: { i->op = Instruction::Store; Value *p = operand(); i->operands = {plain(p->type->element()), p}; break; }
            case 44: { i->op = Instruction::Store; Value *p = operand(); i->operands = {operand(), p}; break; }
            case 26: {
                i->op = Instruction::ExtractValue;
                i->operands = {operand()}, t = i->operands[0]->type;
                for (; at < r.size(); at++) i->indices.push_back((uint32_t)r[at]), t = member(t, r[at]);
                break;
            }
            case 27: {
                i->op = Instruction::InsertValue;
                Value *a = operand(), *b = operand();
                i->operands = {a, b}, t = a->type;
                for (; at < r.size(); at++) i->indices.push_back((uint32_t)r[at]);
                break;
            }
            case 34: {
                i->op = Instruction::Call;
                uint64_t cc = r[1];
                at = 2;
                if (cc >> 17 & 1) at++;
                Type *ft = cc >> 15 & 1 ? type(r[at++]) : nullptr;
                Value *callee = operand();
                if (!ft && callee->function) ft = callee->function->type;
                if (!ft || ft->kind != Type::Function) throw Error("a call's type is wrong");
                for (size_t k = 1; k < ft->elements.size(); k++) {
                    if (ft->elements[k]->kind == Type::Metadata) { at++; i->operands.push_back(newValue(Value::MetadataRef, ft->elements[k])); }
                    else i->operands.push_back(plain(ft->elements[k]));
                }
                i->operands.push_back(callee);
                t = ft->elements[0];
                break;
            }
            case 36: i->op = Instruction::Fence; break;
            case 56: i->op = Instruction::Negate, i->operands = {operand()}, t = i->operands[0]->type; break;
            case 58: i->op = Instruction::Freeze, i->operands = {operand()}, t = i->operands[0]->type; break;
            case 33: case 35: case 55: return;  // (where in the source it is; operand bundles)
            default: throw Error("an instruction isn't known (" + std::to_string(r.code) + ")");
            }
            Value *v = newValue(Value::Result, t);
            v->instruction = std::move(own);
            if (t && t->kind != Type::Void) {
                define(defined, v);
                v = values[defined++];
            }
            here().instructions.push_back(v);
            if (ends) block++;
        });
        values.resize(outer);
        defined = outer;
    }

    static Type *member(Type *t, uint64_t i)
    {
        if (t->kind == Type::Struct) { if (i >= t->elements.size()) throw Error("a member isn't there"); return t->elements[i]; }
        if (t->kind != Type::Array && t->kind != Type::Vector) throw Error("a member isn't there");
        return t->elements[0];
    }
    Type *integer(uint32_t bits)
    {
        for (auto &t : m->types)
            if (t->kind == Type::Int && t->bits == bits) return t.get();
        Type *t = newType(Type::Int);
        t->bits = bits;
        layOut(t, 0);
        return t;
    }
    Type *vector(Type *of, uint64_t count)
    {
        for (auto &t : m->types)
            if (t->kind == Type::Vector && t->count == count && t->elements[0] == of) return t.get();
        Type *t = newType(Type::Vector);
        t->count = count, t->elements = {of};
        layOut(t, 0);
        return t;
    }
};

}  // namespace

std::unique_ptr<Module>
read(const uint8_t *bytes, size_t length)
{
    // A wrapper may say where in the file the bitcode is.
    uint32_t head[5];
    if (length >= sizeof head) {
        memcpy(head, bytes, sizeof head);
        if (head[0] == 0x0b17c0de && (uint64_t)head[2] + head[3] <= length)
            bytes += head[2], length = head[3];
    }
    return Reader(bytes, length & ~(size_t)3).read();
}

}  // namespace air
