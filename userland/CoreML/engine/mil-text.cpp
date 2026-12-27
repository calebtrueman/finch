// SPDX-License-Identifier: MIT OR Apache-2.0
// ML Programs from the text form in compiled models (model.mil):
//
//   program(1.3)
//   [buildInfo = dict<string, string>({{"coremlc-version", "3520.5.1"}})]
//   {
//       func main<ios18>(tensor<fp16, [2, 4]> x) {
//               tensor<fp16, [2, 4]> y = add(x = x, y = x)[name = string("y")];
//           } -> (y);
//   }
#include "mil.h"
#include <cstdlib>

namespace cm::mil {
namespace {

struct Parser {
    const char *p, *end;
    Blobs &blobs;
    int line = 1, depth = 0;

    [[noreturn]] void bad(const char *what) { fail("model.mil line %d: %s", line, what); }
    struct Deeper {
        int &d;
        explicit Deeper(Parser &p) : d(p.depth) { if (++d > 100) p.bad("nested too deeply"); }
        ~Deeper() { d--; }
    };

    void space() {
        for (; p < end; p++) {
            if (*p == '\n') line++;
            else if (*p == '/' && end - p > 1 && p[1] == '/') {
                while (p + 1 < end && p[1] != '\n') p++;
            } else if (*p != ' ' && *p != '\t' && *p != '\r') break;
        }
    }
    bool is(char c) {
        space();
        if (p == end || *p != c) return false;
        p++;
        return true;
    }
    bool peek(char c) {
        space();
        return p < end && *p == c;
    }
    void want(char c) {
        if (is(c)) return;
        char text[] = "expected ' '";
        text[10] = c;
        bad(text);
    }
    static bool letter(char c) {
        return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '.'
            || c == '@' || c == '$' || (c & 0x80);
    }
    std::string word() {
        space();
        const char *at = p;
        while (p < end && letter(*p)) p++;
        if (p == at) bad("expected a name");
        return std::string(at, p);
    }
    std::string quoted() {
        want('"');
        std::string s;
        for (;;) {
            if (p == end) bad("a string isn't closed");
            char c = *p++;
            if (c == '"') return s;
            if (c == '\n') line++;
            if (c != '\\') {
                s += c;
                continue;
            }
            if (p == end) bad("a string isn't closed");
            c = *p++;
            switch (c) {
            case 'n': s += '\n'; break;
            case 't': s += '\t'; break;
            case 'r': s += '\r'; break;
            case 'a': s += '\a'; break;
            case 'b': s += '\b'; break;
            case 'f': s += '\f'; break;
            case 'v': s += '\v'; break;
            case 'x': {
                int v = 0, n = 0;
                for (; n < 2 && p < end && isxdigit(static_cast<unsigned char>(*p)); n++, p++)
                    v = v * 16 + (*p <= '9' ? *p - '0' : (*p | 32) - 'a' + 10);
                if (!n) bad("a bad escape in a string");
                s += static_cast<char>(v);
                break;
            }
            case '0': case '1': case '2': case '3': {
                int v = c - '0';
                for (int n = 0; n < 2 && p < end && *p >= '0' && *p <= '7'; n++, p++) v = v * 8 + (*p - '0');
                s += static_cast<char>(v);
                break;
            }
            default: s += c;
            }
        }
    }

    static bool dataType(const std::string &w, Type &t) {
        static const std::map<std::string, std::pair<DT, int>> types = {
            {"bool", {DT::Bool, 0}}, {"string", {DT::Str, 0}}, {"fp16", {DT::F16, 0}}, {"fp32", {DT::F32, 0}},
            {"fp64", {DT::F64, 0}}, {"int8", {DT::I8, 0}}, {"int16", {DT::I16, 0}}, {"int32", {DT::I32, 0}},
            {"int64", {DT::I64, 0}}, {"uint8", {DT::U8, 0}}, {"uint16", {DT::U16, 0}}, {"uint32", {DT::U32, 0}},
            {"uint64", {DT::U64, 0}}, {"int4", {DT::I8, 4}}, {"uint4", {DT::U8, 4}}, {"uint6", {DT::U8, 6}},
            {"uint3", {DT::U8, 3}}, {"uint2", {DT::U8, 2}}, {"uint1", {DT::U8, 1}}};
        auto found = types.find(w);
        if (found == types.end()) return false;
        t.kind = Type::Tensor;
        t.dt = found->second.first;
        t.bits = found->second.second;
        return true;
    }
    int64_t size() {
        space();
        if (is('?') || is('*')) return kUnknown;
        int64_t v = 0;
        const char *at = p;
        for (; p < end && *p >= '0' && *p <= '9'; p++)
            if (__builtin_mul_overflow(v, 10, &v) || __builtin_add_overflow(v, *p - '0', &v)) bad("a size is too large");
        if (p == at) bad("expected a size");
        return v;
    }
    Type type() {
        Deeper deeper(*this);
        std::string w = word();
        Type t;
        if (dataType(w, t)) return t;
        want('<');
        if (w == "tensor") {
            if (!dataType(word(), t)) bad("a data type that isn't supported");
            want(',');
            want('[');
            while (!is(']')) {
                space();
                if (end - p >= 3 && !memcmp(p, "...", 3)) {
                    p += 3;
                    t.anyRank = true;
                } else t.shape.push_back(size());
                if (!peek(']')) want(',');
            }
        } else if (w == "list") {
            t.kind = Type::List;
            t.inner.push_back(type());
            want(',');
            t.length = size();
        } else if (w == "tuple" || w == "dict" || w == "state") {
            t.kind = w == "tuple" ? Type::Tuple : w == "dict" ? Type::Dictionary : Type::State;
            if (!peek('>')) do t.inner.push_back(type()); while (is(','));
            if ((t.kind == Type::Dictionary && t.inner.size() != 2) || (t.kind == Type::State && t.inner.size() != 1))
                bad("a type has the wrong number of parts");
        } else bad("an unknown type");
        want('>');
        return t;
    }

    // A number as it is written, into the raw bytes of one element.
    void number(DT dt, int bits, std::vector<uint8_t> &out) {
        space();
        const char *at = p;
        if (p < end && (*p == '-' || *p == '+')) p++;
        while (p < end && (letter(*p) || ((*p == '-' || *p == '+') && (p[-1] == 'p' || p[-1] == 'e' || p[-1] == 'E')))) p++;
        char text[80];
        auto n = static_cast<size_t>(p - at);
        if (n == 0 || n >= sizeof text) bad("expected a number");
        memcpy(text, at, n);
        text[n] = 0;
        char *stop = nullptr;
        auto put = [&](auto v) {
            size_t was = out.size();
            out.resize(was + sizeof v);
            memcpy(out.data() + was, &v, sizeof v);
        };
        if (dt == DT::Bool) {
            if (!strcmp(text, "true") || !strcmp(text, "1")) return put(true);
            if (!strcmp(text, "false") || !strcmp(text, "0")) return put(false);
            bad("expected true or false");
        }
        if (isFloat(dt)) {
            double v = strtod(text, &stop);
            if (*stop) bad("a bad number");
            if (dt == DT::F16) put(static_cast<_Float16>(v));
            else if (dt == DT::F32) put(strtof(text, nullptr));
            else put(v);
            return;
        }
        errno = 0;
        bool negative = text[0] == '-';
        long long s = negative ? strtoll(text, &stop, 0) : 0;
        unsigned long long u = negative ? 0 : strtoull(text, &stop, 0);
        if (*stop || errno) bad("a bad number");
        withType(dt, [&](auto t) {
            using T = decltype(t);
            if constexpr (std::is_integral_v<T> && !std::is_same_v<T, bool>) {
                __int128 v = negative ? static_cast<__int128>(s) : static_cast<__int128>(u);
                __int128 lo = std::numeric_limits<T>::min(), hi = std::numeric_limits<T>::max();
                if (bits) {
                    hi = std::is_signed_v<T> ? (1 << (bits - 1)) - 1 : (1 << bits) - 1;
                    lo = std::is_signed_v<T> ? -(1 << (bits - 1)) : 0;
                }
                if (v < lo || v > hi) bad("a number is out of its type's range");
                put(static_cast<T>(v));
            }
        });
    }
    void elements(const Type &t, std::vector<uint8_t> &out, std::vector<std::string> &strings) {
        Deeper deeper(*this);
        if (is('[')) {
            if (is(']')) return;
            do elements(t, out, strings); while (is(','));
            want(']');
        } else if (t.dt == DT::Str) strings.push_back(quoted());
        else number(t.dt, t.bits, out);
    }

    ValueRef value() {
        Type t = type();
        want('(');
        auto v = body(t);
        want(')');
        return v;
    }
    ValueRef body(const Type &t) {
        Deeper deeper(*this);
        auto v = std::make_shared<Value>();
        v->type = t;
        space();
        static const char blob[] = "BLOBFILE";
        if (static_cast<size_t>(end - p) > sizeof blob && !memcmp(p, blob, sizeof blob - 1)) {
            p += sizeof blob - 1;
            want('(');
            std::string path;
            int64_t offset = -1;
            do {
                std::string key = word();
                want('=');
                ValueRef x = value();
                if (key == "path" && x->tensor.count() == 1) path = x->tensor.strs()[0];
                else if (key == "offset") offset = x->tensor.integer(0);
                else bad("an unknown part of BLOBFILE");
            } while (is(','));
            want(')');
            if (offset < 0) bad("BLOBFILE has no offset");
            v->tensor = blobs.load(t, path, static_cast<uint64_t>(offset));
        } else if (t.kind == Type::Tensor) {
            std::vector<uint8_t> raw;
            std::vector<std::string> strings;
            if (!peek(')')) elements(t, raw, strings);
            for (int64_t d : t.shape) if (d < 0) bad("a constant's shape is not fixed");
            if (t.dt == DT::Str) v->tensor = Tensor::strings(t.shape, std::move(strings));
            else {
                v->tensor = Tensor(t.dt, t.shape);
                if (raw.size() != v->tensor.bytes()) bad("a constant has the wrong number of values");
                if (!raw.empty()) memcpy(v->tensor.raw(), raw.data(), raw.size());
            }
        } else if (t.kind == Type::Dictionary) {
            want('{');
            if (!is('}')) {
                do {
                    want('{');
                    v->items.push_back(*item(t.inner[0]));
                    want(',');
                    v->items.push_back(*item(t.inner[1]));
                    want('}');
                } while (is(','));
                want('}');
            }
        } else if (t.kind == Type::List || t.kind == Type::Tuple) {
            char open = peek('[') ? '[' : peek('{') ? '{' : '(', close = open == '[' ? ']' : open == '{' ? '}' : ')';
            want(open);
            if (!is(close)) {
                do {
                    size_t i = t.kind == Type::Tuple ? v->items.size() : 0;
                    if (i >= t.inner.size()) bad("a tuple has too many values");
                    v->items.push_back(*item(t.inner[i]));
                } while (is(','));
                want(close);
            }
        } else bad("a constant of this type isn't supported");
        return v;
    }
    // Inside of another value: bare, or with its type again.
    ValueRef item(const Type &t) {
        space();
        if (p < end && ((*p >= 'a' && *p <= 'z' && t.kind != Type::Tensor) || starts("tensor") || starts("string(")))
            return value();
        return body(t);
    }
    bool starts(const char *w) {
        size_t n = strlen(w);
        return static_cast<size_t>(end - p) > n && !memcmp(p, w, n);
    }

    std::map<std::string, ValueRef> attributes() {
        std::map<std::string, ValueRef> out;
        if (!is('[')) return out;
        if (is(']')) return out;
        do {
            std::string name = word();
            want('=');
            out[name] = value();
        } while (is(','));
        want(']');
        return out;
    }
    std::vector<NamedType> parameters() {
        std::vector<NamedType> out;
        want('(');
        if (is(')')) return out;
        do {
            NamedType n;
            n.type = type();
            n.name = word();
            out.push_back(std::move(n));
        } while (is(','));
        want(')');
        return out;
    }
    Binding binding() {
        // A name, or a constant: a type followed by ( or <
        space();
        const char *was = p;
        int at = line;
        std::string w = word();
        if (peek('(') || peek('<')) {
            p = was;
            line = at;
            return {"", value()};
        }
        return {w, nullptr};
    }
    Block block() {
        Deeper deeper(*this);
        Block b;
        want('{');
        while (!is('}')) b.operations.push_back(operation());
        want('-');
        want('>');
        want('(');
        if (is(')')) return b;
        do b.outputs.push_back(word()); while (is(','));
        want(')');
        return b;
    }
    Operation operation() {
        Operation op;
        // "type name, type name = op(...)", or "op(...)" when there are no results
        space();
        const char *was = p;
        int at = line;
        op.type = word();
        if (op.type[0] == '@') fail("an operation has a bad name");
        if (!peek('(')) {
            p = was;
            line = at;
            do {
                NamedType n;
                n.type = type();
                n.name = word();
                op.outputs.push_back(std::move(n));
            } while (is(','));
            want('=');
            op.type = word();
            if (op.type[0] == '@') fail("an operation has a bad name");
        }
        want('(');
        if (!is(')')) {
            do {
                std::string name = word();
                want('=');
                std::vector<Binding> bindings;
                if (is('(')) {
                    if (!is(')')) {
                        do bindings.push_back(binding()); while (is(','));
                        want(')');
                    }
                } else bindings.push_back(binding());
                op.inputs.emplace_back(name, std::move(bindings));
            } while (is(','));
            want(')');
        }
        op.attributes = attributes();
        while (!is(';')) {
            std::vector<NamedType> inputs;
            if (peek('(')) inputs = parameters();
            Block b = block();
            b.inputs = std::move(inputs);
            op.blocks.push_back(std::move(b));
        }
        return op;
    }

    std::shared_ptr<Program> program() {
        auto out = std::make_shared<Program>();
        if (word() != "program") bad("not an ML Program");
        want('(');
        std::string version = word();
        if (version.compare(0, 2, "1.") != 0) bad("an ML Program of a version that isn't supported");
        want(')');
        attributes();
        want('{');
        while (!is('}')) {
            if (word() != "func") bad("expected a function");
            std::string name = word();
            Function f;
            want('<');
            f.opset = word();
            want('>');
            f.inputs = parameters();
            attributes();
            f.block = block();
            want(';');
            if (!out->functions.emplace(name, std::move(f)).second) bad("two functions have the same name");
        }
        space();
        while (p < end && !*p) p++;
        if (p != end) bad("something follows the program");
        if (out->functions.empty()) bad("the ML Program has no functions");
        return out;
    }
};

}  // namespace

std::shared_ptr<Program> fromText(const char *text, size_t length, Blobs &blobs) {
    Parser parser{text, text + length, blobs};
    return parser.program();
}

}  // namespace cm::mil
