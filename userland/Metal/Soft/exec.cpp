// SPDX-License-Identifier: MIT OR Apache-2.0
// Runs programs (program.h): the loop that takes a wave of threads through its blocks, and the
// instructions, each a loop over the elements of its registers that the compiler makes vectors of.
#include "program.h"
#include "quick.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <string>
#include <type_traits>
#include <unordered_map>
#include <arm_neon.h>

namespace air {

// --- waves ---

void
Wave::prepare(const Shared *s)
{
    shared = s, program = s->program;
    memory.assign(program->registers + 64, 0);
    regs = (uint8_t *)(((uintptr_t)memory.data() + 63) & ~(uintptr_t)63);
    memcpy(regs, program->constants.data(), program->constants.size());
    stackMemory.assign((size_t)program->stack * Lanes + 32, 0);
    stack = (uint8_t *)(((uintptr_t)stackMemory.data() + 15) & ~(uintptr_t)15);
    pending.assign(program->blocks.size(), 0);
    caches.assign(program->caches, {1, 0});
}

void
Wave::begin(uint32_t lanes, uint32_t helper)
{
    live = lanes, helpers = helper, next = 0, turns = 0, began = 0, looks = 0, wrote = false;
    std::fill(pending.begin(), pending.end(), 0);
    waiting.clear();
    pending[0] = lanes;
}

// A GPU ends what doesn't end by itself. Here that's after 10 seconds of a processor's time for the same threads, or sooner when it can be told:
// after a second, by whether everything is as it was at some time before. (What writes to memory in between may be waiting for others to do so.)
bool
Wave::late()
{
    uint64_t now = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID);
    if (!began) began = now;
    if (now - began > 10 * 1000000000ull) shared->stopped = true;
    if (wrote) looks = 0, wrote = false;
    else if (now - began > 1000000000ull && !program->barriers) {
        const size_t masks = pending.size() * sizeof pending[0], all = memory.size() + stackMemory.size() + masks;
        auto same = [&](const void *a, size_t at, size_t n) { return !memcmp(a, before.data() + at, n); };
        if (looks && same(pending.data(), 0, masks) && same(memory.data(), masks, memory.size()) && same(stackMemory.data(), masks + memory.size(), stackMemory.size()))
            shared->stopped = true;
        else if (!(looks & (looks - 1))) {                   // (twice as long between them each time, so that a round of any length fits)
            before.resize(all);
            memcpy(before.data(), pending.data(), masks), memcpy(before.data() + masks, memory.data(), memory.size());
            memcpy(before.data() + masks + memory.size(), stackMemory.data(), stackMemory.size());
        }
        looks++;
    }
    if (!shared->ended()) return false;
    std::fill(pending.begin(), pending.end(), 0);
    waiting.clear();
    return true;
}

static uint32_t
bitsOf(const uint8_t *bools)
{
    uint32_t m = 0;
    for (uint32_t l = 0; l < Lanes; l += 8) {
        uint64_t x;
        memcpy(&x, bools + l, 8);
        m |= (uint32_t)((x * 0x0102040810204080ull) >> 56) << l;
    }
    return m;
}

// Always the first block that has threads waiting, so that those behind catch up with the others where
// their ways meet.
bool
Wave::run()
{
    const Instr *code = program->code.data();
    const Code *blocks = program->blocks.data();
    uint32_t count = (uint32_t)program->blocks.size(), b = next;
    for (;;) {
        while (b < count && !pending[b]) b++;
        if (b == count) break;
        const Code &c = blocks[b];
        uint32_t m = mask = pending[b];
        pending[b] = 0, wrote |= c.writes;
        for (const Instr *i = code + c.start, *end = code + c.finish; i != end; i++) i->run(*this, *i);
        if (program->discards && !(live & ~helpers)) {
            std::fill(pending.begin(), pending.end(), 0);
            waiting.clear();
            return true;
        }
        uint32_t at = b + 1;
        auto go = [&](const Edge &e, uint32_t threads) {
            if (!threads) return;
            mask = threads;
            for (const Instr *i = code + e.start, *end = code + e.end; i != end; i++) i->run(*this, *i);
            pending[e.to] |= threads;
            at = std::min(at, e.to);
        };
        switch (c.end) {
        case Code::Jump: go(c.edges[0], m); break;
        case Code::Branch: {
            uint32_t yes = bitsOf(regs + c.cond);
            go(c.edges[0], m & yes), go(c.edges[1], m & ~yes);
            break;
        }
        case Code::Switch: {
            uint32_t left = m;
            std::vector<uint32_t> to(c.edges.size());
            for (uint32_t l = 0; l < Lanes; l++) {
                if (!(m >> l & 1)) continue;
                uint64_t v = 0;
                memcpy(&v, regs + c.cond + l * c.condSize, c.condSize);
                for (size_t k = 0; k < c.cases.size(); k++)
                    if (c.cases[k] == v) { to[k + 1] |= 1u << l, left &= ~(1u << l); break; }
            }
            to[0] = left;
            for (size_t k = 0; k < to.size(); k++) go(c.edges[k], to[k]);
            break;
        }
        case Code::Barrier: waiting.push_back({c.edges[0].to, m}); break;
        case Code::Stop: break;
        }
        if (at <= b && !(++turns & 1023) && late()) return true;
        b = at;
    }
    next = 0;
    if (waiting.empty() || (!(++turns & 1023) && late())) return true;
    for (auto &[block, threads] : waiting) pending[block] |= threads;
    waiting.clear();
    return false;
}

// Finds the memory a range lies in, and remembers it for the instruction that asked.
bool
Wave::find(RangeCache &c, uint64_t from, uint64_t to)
{
    if (to < from) return false;
    auto in = [&](uint64_t start, uint64_t end) { return from >= start && to <= end && (c = {start, end}, true); };
    if (in((uint64_t)stack, (uint64_t)stack + (uint64_t)program->stack * Lanes) || in((uint64_t)threadgroup, (uint64_t)threadgroup + threadgroupSize) ||
        in(shared->own.start, shared->own.end) || in(shared->arguments.start, shared->arguments.end))
        return true;
    auto &r = shared->ranges;
    auto at = std::upper_bound(r.begin(), r.end(), from, [](uint64_t a, const SoftRange &x) { return a < x.start; });
    return at != r.begin() && in(at[-1].start, at[-1].end);
}

namespace {

using half = _Float16;

#define EACH_LANE(m, l) for (uint32_t left_ = (m), l; left_ && (l = (uint32_t)__builtin_ctz(left_), true); left_ &= left_ - 1)

template <class T> using Unsigned = std::make_unsigned_t<T>;
template <class T> using Signed = std::make_signed_t<T>;

// --- one, two or three operands ---

template <class To, class A, auto F> void
un(Wave &w, const Instr &i)
{
    To *__restrict d = w.reg<To>(i.dst);
    const A *a = w.reg<A>(i.a);
    for (uint32_t k = 0, n = i.n; k < n; k++) d[k] = F(a[k]);
}
template <class To, class A, class B, auto F> void
bin(Wave &w, const Instr &i)
{
    To *__restrict d = w.reg<To>(i.dst);
    const A *a = w.reg<A>(i.a);
    const B *b = w.reg<B>(i.b);
    for (uint32_t k = 0, n = i.n; k < n; k++) d[k] = F(a[k], b[k]);
}
template <class To, class A, class B, class C, auto F> void
tern(Wave &w, const Instr &i)
{
    To *__restrict d = w.reg<To>(i.dst);
    const A *a = w.reg<A>(i.a);
    const B *b = w.reg<B>(i.b);
    const C *c = w.reg<C>(i.c);
    for (uint32_t k = 0, n = i.n; k < n; k++) d[k] = F(a[k], b[k], c[k]);
}

template <class T> Handler
intBinary(uint32_t code)
{
    using U = Unsigned<T>;
    using S = Signed<T>;
    constexpr U bits = sizeof(T) * 8 - 1;
    switch (code) {
    case 0: return bin<U, U, U, [](U a, U b) { return (U)(a + b); }>;
    case 1: return bin<U, U, U, [](U a, U b) { return (U)(a - b); }>;
    case 2: return bin<U, U, U, [](U a, U b) { return (U)((uint64_t)a * b); }>;
    // (Metal leaves what's divided by 0 open; these are the M4's answers)
    case 3: return bin<U, U, U, [](U a, U b) { return (U)(b ? a / b : a && sizeof(T) < 8 ? ~(U)0 : 0); }>;
    case 4: return bin<S, S, S, [](S a, S b) { return (S)(b == 0 ? (sizeof(T) < 8 ? (a < 0) - (a > 0) : 0) : b == -1 ? (S)(0 - (U)a) : a / b); }>;
    case 5: return bin<U, U, U, [](U a, U b) { return (U)(b ? a % b : a); }>;
    case 6: return bin<S, S, S, [](S a, S b) { return (S)(b == 0 ? a : b == -1 ? 0 : a % b); }>;
    case 7: return bin<U, U, U, [](U a, U b) { return (U)(a << (b & bits)); }>;
    case 8: return bin<U, U, U, [](U a, U b) { return (U)(a >> (b & bits)); }>;
    case 9: return bin<S, S, U, [](S a, U b) { return (S)(a >> (b & bits)); }>;
    case 10: return bin<U, U, U, [](U a, U b) { return (U)(a & b); }>;
    case 11: return bin<U, U, U, [](U a, U b) { return (U)(a | b); }>;
    case 12: return bin<U, U, U, [](U a, U b) { return (U)(a ^ b); }>;
    }
    return nullptr;
}
template <class T> Handler
floatBinary(uint32_t code)
{
    switch (code) {
    case 0: return bin<T, T, T, [](T a, T b) { return (T)(a + b); }>;
    case 1: return bin<T, T, T, [](T a, T b) { return (T)(a - b); }>;
    case 2: return bin<T, T, T, [](T a, T b) { return (T)(a * b); }>;
    case 3: case 4: return bin<T, T, T, [](T a, T b) { return (T)(a / b); }>;
    case 6: return bin<T, T, T, [](T a, T b) { return (T)fmodf(a, b); }>;
    }
    return nullptr;
}

template <class T> Handler
intCompare(uint32_t predicate)
{
    using U = Unsigned<T>;
    using S = Signed<T>;
    switch (predicate) {
    case 32: return bin<uint8_t, U, U, [](U a, U b) { return (uint8_t)(a == b); }>;
    case 33: return bin<uint8_t, U, U, [](U a, U b) { return (uint8_t)(a != b); }>;
    case 34: return bin<uint8_t, U, U, [](U a, U b) { return (uint8_t)(a > b); }>;
    case 35: return bin<uint8_t, U, U, [](U a, U b) { return (uint8_t)(a >= b); }>;
    case 36: return bin<uint8_t, U, U, [](U a, U b) { return (uint8_t)(a < b); }>;
    case 37: return bin<uint8_t, U, U, [](U a, U b) { return (uint8_t)(a <= b); }>;
    case 38: return bin<uint8_t, S, S, [](S a, S b) { return (uint8_t)(a > b); }>;
    case 39: return bin<uint8_t, S, S, [](S a, S b) { return (uint8_t)(a >= b); }>;
    case 40: return bin<uint8_t, S, S, [](S a, S b) { return (uint8_t)(a < b); }>;
    case 41: return bin<uint8_t, S, S, [](S a, S b) { return (uint8_t)(a <= b); }>;
    }
    return nullptr;
}
template <class T> Handler
floatCompare(uint32_t predicate)
{
    switch (predicate) {
    case 0: return bin<uint8_t, T, T, [](T, T) { return (uint8_t)0; }>;
    case 1: return bin<uint8_t, T, T, [](T a, T b) { return (uint8_t)(a == b); }>;
    case 2: return bin<uint8_t, T, T, [](T a, T b) { return (uint8_t)(a > b); }>;
    case 3: return bin<uint8_t, T, T, [](T a, T b) { return (uint8_t)(a >= b); }>;
    case 4: return bin<uint8_t, T, T, [](T a, T b) { return (uint8_t)(a < b); }>;
    case 5: return bin<uint8_t, T, T, [](T a, T b) { return (uint8_t)(a <= b); }>;
    case 6: return bin<uint8_t, T, T, [](T a, T b) { return (uint8_t)(a < b || a > b); }>;
    case 7: return bin<uint8_t, T, T, [](T a, T b) { return (uint8_t)(a == a && b == b); }>;
    case 8: return bin<uint8_t, T, T, [](T a, T b) { return (uint8_t)(a != a || b != b); }>;
    case 9: return bin<uint8_t, T, T, [](T a, T b) { return (uint8_t)(!(a < b || a > b)); }>;
    case 10: return bin<uint8_t, T, T, [](T a, T b) { return (uint8_t)(!(a <= b)); }>;
    case 11: return bin<uint8_t, T, T, [](T a, T b) { return (uint8_t)(!(a < b)); }>;
    case 12: return bin<uint8_t, T, T, [](T a, T b) { return (uint8_t)(!(a >= b)); }>;
    case 13: return bin<uint8_t, T, T, [](T a, T b) { return (uint8_t)(!(a > b)); }>;
    case 14: return bin<uint8_t, T, T, [](T a, T b) { return (uint8_t)(a != b); }>;
    case 15: return bin<uint8_t, T, T, [](T, T) { return (uint8_t)1; }>;
    }
    return nullptr;
}

// --- conversions ---

// (what's out of range goes to the nearest there is, and not a number to 0, as the CPU's own conversions have it)
template <class To, class From> inline To
toInt(From x)
{
    float f = (float)x;
    using Wide = std::conditional_t<sizeof(To) == 8, To, std::conditional_t<std::is_signed_v<To>, int32_t, uint32_t>>;
    if constexpr (sizeof(To) == 8)
        return std::is_signed_v<To> ? (To)vcvtd_s64_f64((double)f) : (To)vcvtd_u64_f64((double)f);
    else {
        constexpr float low = (float)std::numeric_limits<To>::min(), high = (float)std::numeric_limits<To>::max();
        if constexpr (sizeof(To) == 4)
            return (To)(Wide)(f != f ? 0 : f <= low ? low : f >= high ? 0 : f) + (f >= high ? std::numeric_limits<To>::max() : 0);
        else
            return (To)(Wide)(f != f ? 0 : f < low ? low : f > high ? high : f);
    }
}

template <class To, class From> Handler conversion() { return un<To, From, [](From x) { return (To)x; }>; }
template <class To, class From> Handler toInteger() { return un<To, From, [](From x) { return toInt<To, From>(x); }>; }
template <class From> Handler toBool() { return un<uint8_t, From, [](From x) { return (uint8_t)(x != 0); }>; }

template <class From> Handler
fromInteger(Element to)                          // (From has the sign that counts)
{
    switch (to) {
    case I1: return un<uint8_t, From, [](From x) { return (uint8_t)(x & 1); }>;
    case I8: return conversion<uint8_t, From>();
    case I16: return conversion<uint16_t, From>();
    case I32: return conversion<uint32_t, From>();
    case I64: return conversion<uint64_t, From>();
    case F16: return conversion<half, From>();
    case F32: return conversion<float, From>();
    default: return nullptr;
    }
}
Handler
fromSigned(Element from, Element to)
{
    switch (from) {
    case I8: return fromInteger<int8_t>(to);
    case I16: return fromInteger<int16_t>(to);
    case I32: return fromInteger<int32_t>(to);
    case I64: return fromInteger<int64_t>(to);
    case I1:                                     // (true is -1)
        switch (to) {
        case I8: return un<int8_t, uint8_t, [](uint8_t x) { return (int8_t)-x; }>;
        case I16: return un<int16_t, uint8_t, [](uint8_t x) { return (int16_t)-x; }>;
        case I32: return un<int32_t, uint8_t, [](uint8_t x) { return -(int32_t)x; }>;
        case I64: return un<int64_t, uint8_t, [](uint8_t x) { return -(int64_t)x; }>;
        case F16: return un<half, uint8_t, [](uint8_t x) { return (half)(x ? -1 : 0); }>;
        case F32: return un<float, uint8_t, [](uint8_t x) { return x ? -1.f : 0.f; }>;
        default: return un<uint8_t, uint8_t, [](uint8_t x) { return x; }>;
        }
    default: return nullptr;
    }
}
Handler
fromUnsigned(Element from, Element to)
{
    switch (from) {
    case I1: case I8: return fromInteger<uint8_t>(to);
    case I16: return fromInteger<uint16_t>(to);
    case I32: return fromInteger<uint32_t>(to);
    case I64: return fromInteger<uint64_t>(to);
    default: return nullptr;
    }
}
template <class From> Handler
fromFloat(bool sign, Element to)
{
    switch (to) {
    case I1: return toBool<From>();
    case I8: return sign ? toInteger<int8_t, From>() : toInteger<uint8_t, From>();
    case I16: return sign ? toInteger<int16_t, From>() : toInteger<uint16_t, From>();
    case I32: return sign ? toInteger<int32_t, From>() : toInteger<uint32_t, From>();
    case I64: return sign ? toInteger<int64_t, From>() : toInteger<uint64_t, From>();
    case F16: return conversion<half, From>();
    case F32: return conversion<float, From>();
    default: return nullptr;
    }
}

}  // namespace

Handler
binaryHandler(uint32_t code, Element e)
{
    switch (e) {
    case I1:                                     // (adding and taking away are the same as telling apart, and times is and)
        if (code == 0 || code == 1) code = 12;
        if (code == 2) code = 10;
        return code >= 10 ? intBinary<uint8_t>(code) : nullptr;
    case I8: return intBinary<uint8_t>(code);
    case I16: return intBinary<uint16_t>(code);
    case I32: return intBinary<uint32_t>(code);
    case I64: return intBinary<uint64_t>(code);
    case F16: return floatBinary<half>(code);
    case F32: return floatBinary<float>(code);
    default: return nullptr;
    }
}

Handler
castHandler(uint32_t code, Element from, Element to)
{
    bool fromReal = from == F16 || from == F32;
    switch (code) {
    case 0: case 1: case 5: case 9: case 10: return fromReal ? nullptr : fromUnsigned(from, to);
    case 2: case 6: return fromReal ? nullptr : fromSigned(from, to);
    case 3: case 4: case 7: case 8:
        return from == F16 ? fromFloat<half>(code == 4, to) : from == F32 ? fromFloat<float>(code == 4, to) : nullptr;
    }
    return nullptr;
}

Handler
convertHandler(char fromKind, Element from, char toKind, Element to)
{
    if (from == F16) return fromFloat<half>(toKind == 's', to);
    if (from == F32) return fromFloat<float>(toKind == 's', to);
    if (to == I1) return from == I8 || from == I1 ? toBool<uint8_t>() : from == I16 ? toBool<uint16_t>() : from == I32 ? toBool<uint32_t>() : toBool<uint64_t>();
    return fromKind == 's' ? fromSigned(from, to) : fromUnsigned(from, to);
}

Handler
compareHandler(uint32_t predicate, Element e)
{
    switch (e) {
    case I1: case I8: return intCompare<uint8_t>(predicate);
    case I16: return intCompare<uint16_t>(predicate);
    case I32: return intCompare<uint32_t>(predicate);
    case I64: return intCompare<uint64_t>(predicate);
    case F16: return floatCompare<half>(predicate);
    case F32: return floatCompare<float>(predicate);
    default: return nullptr;
    }
}

namespace {

// --- moving things ---

// Registers are 32 elements a component, so what's copied is always a multiple of 32 bytes, and mostly few of them.
[[gnu::always_inline]] inline void
copyRegisters(void *to, const void *from, size_t bytes)
{
    uint8_t *__restrict d = (uint8_t *)to;
    const uint8_t *a = (const uint8_t *)from, *end = a + bytes;
    do {
        uint8x16x2_t v = vld1q_u8_x2(a);
        vst1q_u8_x2(d, v);
        a += 32, d += 32;
    } while (a < end);
}
void doCopy(Wave &w, const Instr &i) { copyRegisters(w.regs + i.dst, w.regs + i.a, i.n); }

template <class T> void
doMove(Wave &w, const Instr &i)
{
    T *__restrict d = w.reg<T>(i.dst);
    const T *a = w.reg<T>(i.a);
    if (w.mask == AllLanes) return copyRegisters(d, a, i.n * sizeof(T));
    T keep[Lanes];
    for (uint32_t l = 0; l < Lanes; l++) keep[l] = (T)(w.mask >> l & 1 ? ~(T)0 : 0);
    for (uint32_t k = 0; k < i.n; k += Lanes)
        for (uint32_t l = 0; l < Lanes; l++) d[k + l] = (T)((a[k + l] & keep[l]) | (d[k + l] & ~keep[l]));
}

template <class T> void
doSelect(Wave &w, const Instr &i)
{
    T *__restrict d = w.reg<T>(i.dst);
    const uint8_t *c = w.reg<uint8_t>(i.a);
    const T *a = w.reg<T>(i.b), *b = w.reg<T>(i.c);
    for (uint32_t k = 0; k < i.n; k++) d[k] = c[k] ? a[k] : b[k];
}
template <class T> void
doSelectSame(Wave &w, const Instr &i)
{
    T *__restrict d = w.reg<T>(i.dst);
    const uint8_t *c = w.reg<uint8_t>(i.a);
    const T *a = w.reg<T>(i.b), *b = w.reg<T>(i.c);
    for (uint32_t k = 0; k < i.n; k += Lanes)
        for (uint32_t l = 0; l < Lanes; l++) d[k + l] = c[l] ? a[k + l] : b[k + l];
}
template <class T> void
doExtract(Wave &w, const Instr &i)
{
    T *d = w.reg<T>(i.dst);
    const T *a = w.reg<T>(i.a);
    const uint32_t *at = w.reg<uint32_t>(i.b);
    for (uint32_t l = 0; l < Lanes; l++) d[l] = at[l] < (uint64_t)i.imm ? a[at[l] * Lanes + l] : (T)0;
}
template <class T> void
doInsert(Wave &w, const Instr &i)
{
    T *d = w.reg<T>(i.dst);
    const T *b = w.reg<T>(i.b);
    const uint32_t *at = w.reg<uint32_t>(i.c);
    memcpy(d, w.reg<T>(i.a), i.n * sizeof(T));
    for (uint32_t l = 0; l < Lanes; l++)
        if (at[l] < i.n / Lanes) d[at[l] * Lanes + l] = b[l];
}

// A thread's components seen as others of another size (a size of 0: single bits).
void
doReinterpret(Wave &w, const Instr &i)
{
    uint8_t bytes[1024];
    uint32_t from = (uint32_t)i.imm, to = (uint32_t)i.imm2;
    if (std::max(i.aux * std::max(from, 1u), i.n * std::max(to, 1u)) > sizeof bytes) return;
    for (uint32_t l = 0; l < Lanes; l++) {
        memset(bytes, 0, 16);
        for (uint32_t k = 0; k < i.aux; k++) {
            if (from) memcpy(bytes + k * from, w.regs + i.a + (k * Lanes + l) * from, from);
            else bytes[k / 8] |= (uint8_t)((w.regs[i.a + k * Lanes + l] & 1) << (k % 8));
        }
        for (uint32_t k = 0; k < i.n; k++) {
            if (to) memcpy(w.regs + i.dst + (k * Lanes + l) * to, bytes + k * to, to);
            else w.regs[i.dst + k * Lanes + l] = bytes[k / 8] >> (k % 8) & 1;
        }
    }
}

void
doSignExtend(Wave &w, const Instr &i)
{
    uint32_t size = (uint32_t)i.imm2, shift = 64 - (uint32_t)i.imm;
    for (uint32_t k = 0; k < i.n; k++) {
        uint64_t v = 0;
        memcpy(&v, w.regs + i.a + k * size, size);
        v = (uint64_t)((int64_t)(v << shift) >> shift);
        memcpy(w.regs + i.dst + k * size, &v, size);
    }
}

// --- memory ---

void
doAddress(Wave &w, const Instr &i)
{
    uint64_t *__restrict d = w.reg<uint64_t>(i.dst);
    const uint64_t *a = w.reg<uint64_t>(i.a), *b = w.reg<uint64_t>(i.b);
    uint64_t scale = (uint64_t)i.imm, more = (uint64_t)i.imm2;
    for (uint32_t l = 0; l < Lanes; l++) d[l] = a[l] + b[l] * scale + more;
}
void
doThreadgroupAddress(Wave &w, const Instr &i)
{
    uint64_t *d = w.reg<uint64_t>(i.dst);
    for (uint32_t l = 0; l < Lanes; l++) d[l] = (uint64_t)w.threadgroup + (uint64_t)i.imm;
}
void
doStackAddress(Wave &w, const Instr &i)
{
    uint64_t *d = w.reg<uint64_t>(i.dst);
    for (uint32_t l = 0; l < Lanes; l++) d[l] = (uint64_t)w.stack + l * (uint64_t)w.program->stack + (uint64_t)i.imm;
}

struct Bounds { uint64_t low, high; };
inline Bounds
bounds(const uint64_t *a, uint32_t mask)
{
    uint64_t low = ~0ull, high = 0;
    if (mask == AllLanes)
        for (uint32_t l = 0; l < Lanes; l++) low = std::min(low, a[l]), high = std::max(high, a[l]);
    else
        EACH_LANE(mask, l) low = std::min(low, a[l]), high = std::max(high, a[l]);
    return {low, high};
}

template <class T> void
doLoad(Wave &w, const Instr &i)
{
    T *__restrict d = w.reg<T>(i.dst);
    const uint64_t *a = w.reg<uint64_t>(i.a);
    uint32_t n = i.n, m = w.mask;
    uint64_t more = (uint64_t)i.imm, bytes = n * sizeof(T);
    auto [low, high] = bounds(a, m);
    auto get = [](uint64_t at) { T v; memcpy(&v, (const void *)at, sizeof v); return v; };
    if (w.reach(i.aux, low + more, high + more + bytes) && high - low < (1ull << 40)) {
        if (low == high) {
            for (uint32_t c = 0; c < n; c++) {
                T v = get(low + more + c * sizeof(T));
                for (uint32_t l = 0; l < Lanes; l++) d[c * Lanes + l] = v;
            }
        } else if (m == AllLanes) {
            for (uint32_t c = 0; c < n; c++)
                for (uint32_t l = 0; l < Lanes; l++) d[c * Lanes + l] = get(a[l] + more + c * sizeof(T));
        } else
            EACH_LANE(m, l) for (uint32_t c = 0; c < n; c++) d[c * Lanes + l] = get(a[l] + more + c * sizeof(T));
        return;
    }
    EACH_LANE(m, l) {
        bool there = w.reach(i.aux, a[l] + more, a[l] + more + bytes);
        for (uint32_t c = 0; c < n; c++) d[c * Lanes + l] = there ? get(a[l] + more + c * sizeof(T)) : (T)0;
    }
}

template <class T> void
doStore(Wave &w, const Instr &i)
{
    const uint64_t *a = w.reg<uint64_t>(i.a);
    const T *v = w.reg<T>(i.b);
    uint32_t n = i.n, m = w.mask;
    // (threads that are only there to help write to nothing but their own variables)
    if (w.helpers & m) {
        uint64_t low = (uint64_t)w.stack, high = low + (uint64_t)w.program->stack * Lanes;
        EACH_LANE(w.helpers & m, l) if (a[l] < low || a[l] >= high) m &= ~(1u << l);
    }
    if (!m) return;
    uint64_t more = (uint64_t)i.imm, bytes = n * sizeof(T);
    auto [low, high] = bounds(a, m);
    bool all = w.reach(i.aux, low + more, high + more + bytes) && high - low < (1ull << 40);
    EACH_LANE(m, l)
        if (all || w.reach(i.aux, a[l] + more, a[l] + more + bytes))
            for (uint32_t c = 0; c < n; c++) memcpy((void *)(a[l] + more + c * sizeof(T)), &v[c * Lanes + l], sizeof(T));
}

void
doCopyMemory(Wave &w, const Instr &i)
{
    const uint64_t *to = w.reg<uint64_t>(i.a), *from = w.reg<uint64_t>(i.b), *length = w.reg<uint64_t>(i.c);
    EACH_LANE(w.mask, l) {
        uint64_t n = length[l];
        bool own = to[l] - (uint64_t)w.stack < (uint64_t)w.program->stack * Lanes;
        if (!n || ((w.helpers >> l & 1) && !own) || !w.reach(i.aux, to[l], to[l] + n)) continue;
        if (w.reach(i.aux + 1, from[l], from[l] + n)) memmove((void *)to[l], (const void *)from[l], n);
        else memset((void *)to[l], 0, n);
    }
}
void
doFillMemory(Wave &w, const Instr &i)
{
    const uint64_t *to = w.reg<uint64_t>(i.a), *length = w.reg<uint64_t>(i.c);
    const uint8_t *v = w.reg<uint8_t>(i.b);
    EACH_LANE(w.mask, l) {
        uint64_t n = length[l];
        bool own = to[l] - (uint64_t)w.stack < (uint64_t)w.program->stack * Lanes;
        if (n && (!(w.helpers >> l & 1) || own) && w.reach(i.aux, to[l], to[l] + n)) memset((void *)to[l], v[l], n);
    }
}

// --- atomics: between waves too, which run on other CPUs ---

template <class T, auto F> void
doAtomic(Wave &w, const Instr &i)
{
    const uint64_t *a = w.reg<uint64_t>(i.a);
    const T *b = w.reg<T>(i.b), *c = w.reg<T>(i.c);
    T *d = w.reg<T>(i.dst);
    EACH_LANE(w.mask, l) {
        if ((w.helpers >> l & 1) || a[l] % sizeof(T) || !w.reach(i.aux, a[l], a[l] + sizeof(T))) { d[l] = 0; continue; }
        T x = b[l], y = c[l];
        d[l] = F((T *)a[l], x, y);
    }
}
template <class T, auto F> void
doAtomicFloat(Wave &w, const Instr &i)
{
    doAtomic<T, [](T *p, T x, T) {
        T old;
        __atomic_load(p, &old, __ATOMIC_RELAXED);
        for (;;) {
            T now = F(old, x);
            if (__atomic_compare_exchange(p, &old, &now, true, __ATOMIC_RELAXED, __ATOMIC_RELAXED)) return old;
        }
    }>(w, i);
}
void doFence(Wave &, const Instr &) { __atomic_thread_fence(__ATOMIC_SEQ_CST); }

template <class U> Handler
intAtomic(const std::string &op)
{
    using S = Signed<U>;
    if (op == "add") return doAtomic<U, [](U *p, U x, U) { return __atomic_fetch_add(p, x, __ATOMIC_RELAXED); }>;
    if (op == "sub") return doAtomic<U, [](U *p, U x, U) { return __atomic_fetch_sub(p, x, __ATOMIC_RELAXED); }>;
    if (op == "and") return doAtomic<U, [](U *p, U x, U) { return __atomic_fetch_and(p, x, __ATOMIC_RELAXED); }>;
    if (op == "or") return doAtomic<U, [](U *p, U x, U) { return __atomic_fetch_or(p, x, __ATOMIC_RELAXED); }>;
    if (op == "xor") return doAtomic<U, [](U *p, U x, U) { return __atomic_fetch_xor(p, x, __ATOMIC_RELAXED); }>;
    if (op == "xchg") return doAtomic<U, [](U *p, U x, U) { return __atomic_exchange_n(p, x, __ATOMIC_RELAXED); }>;
    if (op == "min.u") return doAtomic<U, [](U *p, U x, U) { return __atomic_fetch_min(p, x, __ATOMIC_RELAXED); }>;
    if (op == "max.u") return doAtomic<U, [](U *p, U x, U) { return __atomic_fetch_max(p, x, __ATOMIC_RELAXED); }>;
    if (op == "min.s") return doAtomic<S, [](S *p, S x, S) { return __atomic_fetch_min(p, x, __ATOMIC_RELAXED); }>;
    if (op == "max.s") return doAtomic<S, [](S *p, S x, S) { return __atomic_fetch_max(p, x, __ATOMIC_RELAXED); }>;
    if (op == "load") return doAtomic<U, [](U *p, U, U) { return __atomic_load_n(p, __ATOMIC_RELAXED); }>;
    if (op == "store") return doAtomic<U, [](U *p, U x, U) { __atomic_store_n(p, x, __ATOMIC_RELAXED); return x; }>;
    if (op == "cmpxchg")
        return doAtomic<U, [](U *p, U x, U expected) {
            __atomic_compare_exchange_n(p, &expected, x, false, __ATOMIC_RELAXED, __ATOMIC_RELAXED);
            return expected;
        }>;
    return nullptr;
}

// --- what threads next to each other tell each other ---

// The change from a thread to the one beside or below it, in each row or column of a quad.
template <class T, int Way> void
doDerivative(Wave &w, const Instr &i)
{
    T *__restrict d = w.reg<T>(i.dst);
    const T *a = w.reg<T>(i.a);
    if (!w.quads) { memset(d, 0, i.n * sizeof(T)); return; }
    for (uint32_t k = 0; k < i.n; k += 4)
        for (uint32_t q = 0; q < 4; q++) {
            T x = a[k + (q | 1)] - a[k + (q & 2)], y = a[k + (q | 2)] - a[k + (q & 1)];
            d[k + q] = Way == 0 ? x : Way == 1 ? y : (T)(fabsf((float)x) + fabsf((float)y));
        }
}

template <class T> void
doDot(Wave &w, const Instr &i)
{
    T *__restrict d = w.reg<T>(i.dst);
    const T *a = w.reg<T>(i.a), *b = w.reg<T>(i.b);
    for (uint32_t l = 0; l < Lanes; l++) d[l] = a[l] * b[l];
    for (uint32_t c = 1; c < (uint64_t)i.imm; c++)
        for (uint32_t l = 0; l < Lanes; l++) d[l] += a[c * Lanes + l] * b[c * Lanes + l];
}
// A matrix of 8 × 8 is spread over a SIMD group: each thread has two numbers next to each other in a row
// (the first two of its 64), and these threads the ones of these rows and columns.
inline uint32_t rowOf(uint32_t l) { return (l >> 1 & 1) | (l >> 1 & 2) | (l >> 2 & 4); }
inline uint32_t columnOf(uint32_t l) { return (l & 1) << 1 | (l >> 1 & 4); }
template <class T, class A, class B> void        // a × b + c
doMatrix(Wave &w, const Instr &i)
{
    float a[8][8], b[8][8];
    using Sum = std::conditional_t<std::is_same_v<A, T> && std::is_same_v<B, T>, T, float>;
    const A *from = w.reg<A>(i.a);
    const B *with = w.reg<B>(i.b);
    const T *more = w.reg<T>(i.c);
    for (uint32_t l = 0; l < Lanes; l++)
        for (uint32_t e = 0; e < 2; e++) a[rowOf(l)][columnOf(l) + e] = (float)from[e * Lanes + l], b[rowOf(l)][columnOf(l) + e] = (float)with[e * Lanes + l];
    T *d = w.reg<T>(i.dst);
    for (uint32_t l = 0; l < Lanes; l++)
        for (uint32_t e = 0; e < 2; e++) {
            Sum sum = more[e * Lanes + l];
            for (uint32_t k = 0; k < 8; k++) sum += (Sum)a[rowOf(l)][k] * (Sum)b[k][columnOf(l) + e];
            d[e * Lanes + l] = (T)sum;
        }
    memset(d + 2 * Lanes, 0, 62 * Lanes * sizeof(T));
}
template <class T> void
doMatrixDiagonal(Wave &w, const Instr &i)
{
    T *d = w.reg<T>(i.dst);
    const T *a = w.reg<T>(i.a);
    for (uint32_t l = 0; l < Lanes; l++)
        for (uint32_t e = 0; e < 64; e++) d[e * Lanes + l] = e < 2 && rowOf(l) == columnOf(l) + e ? a[l] : (T)0;
}
// c: how far apart columns and rows are, and where the matrix starts in them (two and two numbers of 64 bits).
template <class T, bool Store> void
doMatrixMemory(Wave &w, const Instr &i)
{
    const uint64_t *a = w.reg<uint64_t>(i.a);
    const int64_t *shape = w.reg<int64_t>(i.c);
    T *v = w.reg<T>(Store ? i.b : i.dst);
    if constexpr (!Store) memset(v, 0, 64 * Lanes * sizeof(T));
    EACH_LANE(Store ? w.writers() : w.mask, l) {
        int64_t across = shape[l], down = shape[Lanes + l];
        for (uint32_t e = 0; e < 2; e++) {
            int64_t from = (shape[2 * Lanes + l] + columnOf(l) + e) * across + (shape[3 * Lanes + l] + rowOf(l)) * down;
            uint64_t at = a[l] + (uint64_t)from * sizeof(T);
            if (!w.reach(i.aux, at, at + sizeof(T))) continue;
            if constexpr (Store) memcpy((void *)at, &v[e * Lanes + l], sizeof(T));
            else memcpy(&v[e * Lanes + l], (const void *)at, sizeof(T));
        }
    }
}
template <bool All> void
doAnyAll(Wave &w, const Instr &i)
{
    uint8_t *__restrict d = w.reg<uint8_t>(i.dst);
    const uint8_t *a = w.reg<uint8_t>(i.a);
    uint8x16x2_t all = vld1q_u8_x2(a);
    for (uint32_t c = 1; c < (uint64_t)i.imm; c++) {
        uint8x16x2_t v = vld1q_u8_x2(a + c * Lanes);
        for (int k = 0; k < 2; k++) all.val[k] = All ? vandq_u8(all.val[k], v.val[k]) : vorrq_u8(all.val[k], v.val[k]);
    }
    vst1q_u8_x2(d, all);
}

// A call through a pointer from as deep as the pipeline allows.
void
doTooDeep(Wave &w, const Instr &)
{
    if (SoftRun *run = w.shared->run) __atomic_store_n(&run->deep, true, __ATOMIC_RELAXED), __atomic_store_n(&run->over, true, __ATOMIC_RELAXED);
    w.shared->stopped = true;
}

void doDiscard(Wave &w, const Instr &) { w.helpers |= w.mask; }
void
doHelper(Wave &w, const Instr &i)
{
    uint8_t *d = w.reg<uint8_t>(i.dst);
    for (uint32_t l = 0; l < Lanes; l++) d[l] = w.helpers >> l & 1;
}

void
doSampleCount(Wave &w, const Instr &i)
{
    std::fill_n(w.reg<uint32_t>(i.dst), Lanes, w.pixels ? w.pixels->samples : 1);
}
void
doSamplePlace(Wave &w, const Instr &i)
{
    float *d = w.reg<float>(i.dst);
    const uint32_t *a = w.reg<uint32_t>(i.a);
    for (uint32_t l = 0; l < Lanes; l++)
        for (uint32_t k = 0; k < 2; k++) d[k * Lanes + l] = w.pixels && a[l] < w.pixels->samples ? w.pixels->places[a[l]][k] : .5f;
}
// imm: where; imm2: straight, and whether the answer is of halves.
void
doInterpolate(Wave &w, const Instr &i)
{
    float v[4 * Lanes] = {};
    uint32_t n = i.n / Lanes;
    if (w.pixels) w.pixels->interpolate(w, w.reg<uint64_t>(i.a), (char)i.imm, i.imm2 & 1, w.regs + i.b, n, v);
    if (i.imm2 & 2) for (uint32_t k = 0; k < i.n; k++) w.reg<half>(i.dst)[k] = (half)v[k];
    else memcpy(w.regs + i.dst, v, i.n * 4);
}

// A control point's member: imm says which attribute, imm2 what its elements are.
void
doControlPoint(Wave &w, const Instr &i)
{
    if (w.patches) w.patches->point(w, i);
}
void
doControlPoints(Wave &w, const Instr &i)
{
    for (uint32_t l = 0; l < Lanes; l++) w.reg<uint16_t>(i.dst)[l] = (uint16_t)(w.patches ? w.patches->points : 0);
}

// All of a group's threads taken together, or those before each. G threads are a group.
template <class T, uint32_t G, auto F, auto Start, int Kind> void
doReduce(Wave &w, const Instr &i)
{
    T *d = w.reg<T>(i.dst);
    const T *a = w.reg<T>(i.a);
    uint32_t m = w.mask;                                     // (helpers count, too)
    for (uint32_t k = 0; k < i.n; k += Lanes)
        for (uint32_t g = 0; g < Lanes; g += G) {
            T sum = (T)Start();
            for (uint32_t l = g; l < g + G; l++) {
                bool on = m >> l & 1;
                if (Kind == 1) d[k + l] = sum;
                if (on) sum = (T)F(sum, a[k + l]);
                if (Kind == 2) d[k + l] = sum;
            }
            if (Kind == 0) for (uint32_t l = g; l < g + G; l++) d[k + l] = sum;
        }
}

enum Way { Broadcast, First, Shuffle, Xor, Up, Down, RotateUp, RotateDown, FillUp, FillDown };
template <class T, uint32_t G, Way W> void
doShuffle(Wave &w, const Instr &i)
{
    T *d = w.reg<T>(i.dst);
    const T *a = w.reg<T>(i.a);
    const uint32_t *list = &w.program->lists[i.aux];
    const uint16_t *b = w.reg<uint16_t>(W == FillUp || W == FillDown ? list[2] : i.b);
    const T *fill = w.reg<T>(i.b);
    const uint16_t *modulo = w.reg<uint16_t>(list[3]);
    uint32_t m = w.mask;
    for (uint32_t k = 0; k < i.n; k += Lanes)
        for (uint32_t l = 0; l < Lanes; l++) {
            uint32_t g = l / G * G, in = l % G, from = 0;
            const T *source = a;
            switch (W) {
            case First: { uint32_t on = m >> g & (G == 32 ? ~0u : (1u << (G % 32)) - 1); from = on ? (uint32_t)__builtin_ctz(on) : 0; break; }
            case Broadcast: case Shuffle: from = b[l]; break;
            case Xor: from = in ^ b[l]; break;
            case Up: from = in - b[l]; break;
            case Down: from = in + b[l]; break;
            case RotateUp: from = (in - b[l]) % G; break;
            case RotateDown: from = (in + b[l]) % G; break;
            case FillUp: case FillDown: {
                uint32_t size = modulo[l] && modulo[l] <= G ? modulo[l] : G, part = in / size * size, at = in - part, by = b[l] % size;
                if (W == FillUp) { if (at < by) source = fill, at += size; from = part + at - by; }
                else { at += by; if (at >= size) source = fill, at -= size; from = part + at; }
                break;
            }
            }
            d[k + l] = from < G ? source[k + g + from] : (T)0;
        }
}

template <uint32_t G> uint32_t
groupMask(uint32_t m, uint32_t l)
{
    return G == 32 ? m : m >> (l / G * G) & ((1u << (G % 32)) - 1);
}
template <uint32_t G, int Kind> void             // votes
doVote(Wave &w, const Instr &i)
{
    const uint8_t *a = w.reg<uint8_t>(i.a);
    uint32_t m = w.mask, yes = Kind < 3 ? bitsOf(a) & m : 0;
    for (uint32_t l = 0; l < Lanes; l++) {
        uint32_t on = groupMask<G>(m, l), y = groupMask<G>(yes, l);
        if (Kind == 0) w.reg<uint8_t>(i.dst)[l] = y != 0;
        if (Kind == 1) w.reg<uint8_t>(i.dst)[l] = y == on;
        if (Kind == 2) w.reg<uint64_t>(i.dst)[l] = y;
        if (Kind == 3) w.reg<uint64_t>(i.dst)[l] = on;
        if (Kind == 4) w.reg<uint8_t>(i.dst)[l] = on && l % G == (uint32_t)__builtin_ctz(on);
        // (of a ballot that was taken before)
        if (Kind == 5) w.reg<uint8_t>(i.dst)[l] = w.reg<uint64_t>(i.a)[l] != 0;
        if (Kind == 6) w.reg<uint8_t>(i.dst)[l] = (w.reg<uint64_t>(i.a)[l] & on) == on;
    }
}

template <class T, uint32_t G> Handler
groupOf(const std::string &op)
{
    constexpr auto plus = [](T a, T b) { return a + b; };
    constexpr auto times = [](T a, T b) { return a * b; };
    constexpr auto least = [](T a, T b) { return b < a ? b : a; };
    constexpr auto most = [](T a, T b) { return b > a ? b : a; };
    constexpr auto zero = [] { return std::is_integral_v<T> ? 0 : -0.0; };       // (what added to anything leaves it as it is)
    constexpr auto one = [] { return 1; };
    constexpr auto top = [] { return std::is_integral_v<T> ? std::numeric_limits<T>::max() : (T)INFINITY; };
    constexpr auto bottom = [] { return std::is_integral_v<T> ? std::numeric_limits<T>::min() : (T)-INFINITY; };
    if (op == "sum") return doReduce<T, G, plus, zero, 0>;
    if (op == "prefix_exclusive_sum") return doReduce<T, G, plus, zero, 1>;
    if (op == "prefix_inclusive_sum") return doReduce<T, G, plus, zero, 2>;
    if (op == "product") return doReduce<T, G, times, one, 0>;
    if (op == "prefix_exclusive_product") return doReduce<T, G, times, one, 1>;
    if (op == "prefix_inclusive_product") return doReduce<T, G, times, one, 2>;
    if (op == "min") return doReduce<T, G, least, top, 0>;
    if (op == "max") return doReduce<T, G, most, bottom, 0>;
    if constexpr (std::is_integral_v<T>) {
        if (op == "and") return doReduce<T, G, [](T a, T b) { return a & b; }, [] { return (T)~(T)0; }, 0>;
        if (op == "or") return doReduce<T, G, [](T a, T b) { return a | b; }, zero, 0>;
        if (op == "xor") return doReduce<T, G, [](T a, T b) { return a ^ b; }, zero, 0>;
    }
    if (op == "broadcast") return doShuffle<T, G, Broadcast>;
    if (op == "broadcast_first") return doShuffle<T, G, First>;
    if (op == "shuffle") return doShuffle<T, G, Shuffle>;
    if (op == "shuffle_xor") return doShuffle<T, G, Xor>;
    if (op == "shuffle_up") return doShuffle<T, G, Up>;
    if (op == "shuffle_down") return doShuffle<T, G, Down>;
    if (op == "shuffle_rotate_up") return doShuffle<T, G, RotateUp>;
    if (op == "shuffle_rotate_down") return doShuffle<T, G, RotateDown>;
    if (op == "shuffle_and_fill_up") return doShuffle<T, G, FillUp>;
    if (op == "shuffle_and_fill_down") return doShuffle<T, G, FillDown>;
    return nullptr;
}
template <uint32_t G> Handler
groupAny(std::string op, Element e)
{
    if (op == "any") return doVote<G, 0>;
    if (op == "all") return doVote<G, 1>;
    if (op == "ballot") return doVote<G, 2>;
    if (op == "active_threads_mask") return doVote<G, 3>;
    if (op == "is_first") return doVote<G, 4>;
    if (op == "vote_any") return doVote<G, 5>;
    if (op == "vote_all") return doVote<G, 6>;
    bool sign = op.size() > 2 && op.compare(op.size() - 2, 2, ".s") == 0;
    if (sign || (op.size() > 2 && op.compare(op.size() - 2, 2, ".u") == 0)) op.resize(op.size() - 2);
    switch (e) {
    case I8: return sign ? groupOf<int8_t, G>(op) : groupOf<uint8_t, G>(op);
    case I16: return sign ? groupOf<int16_t, G>(op) : groupOf<uint16_t, G>(op);
    case I32: return sign ? groupOf<int32_t, G>(op) : groupOf<uint32_t, G>(op);
    case I64: return sign ? groupOf<int64_t, G>(op) : groupOf<uint64_t, G>(op);
    case F16: return groupOf<half, G>(op);
    case F32: return groupOf<float, G>(op);
    default: return nullptr;
    }
}

// --- numbers packed into fewer bits ---

struct Packing { const char *name; uint32_t count; uint64_t (*pack)(const float *); void (*unpack)(uint64_t, float *); };

template <uint32_t Count, uint32_t Bits, bool Sign> uint64_t
packNorm(const float *f)
{
    uint64_t v = 0;
    constexpr float top = (float)((1u << (Bits - Sign)) - 1);
    for (uint32_t k = 0; k < Count; k++) {
        float x = fminf(fmaxf(f[k], Sign ? -1.f : 0.f), 1.f);
        v |= ((uint64_t)(int64_t)rint((double)x * top) & ((1u << Bits) - 1)) << (k * Bits);
    }
    return v;
}
template <uint32_t Count, uint32_t Bits, bool Sign> void
unpackNorm(uint64_t v, float *f)
{
    constexpr float top = (float)((1u << (Bits - Sign)) - 1);
    for (uint32_t k = 0; k < Count; k++) {
        uint32_t x = (uint32_t)(v >> (k * Bits)) & ((1u << Bits) - 1);
        f[k] = Sign ? fmaxf((float)((int32_t)(x << (32 - Bits)) >> (32 - Bits)) / top, -1.f) : (float)x / top;
    }
}
template <unsigned Format> uint64_t              // (as a texel of the format is)
packTexel(const float *f)
{
    SoftTexel t = {{f[0], f[1], f[2], f[3]}};
    uint64_t v = 0;
    soft_format(Format)->store((uint8_t *)&v, &t);
    return v;
}
template <unsigned Format> void
unpackTexel(uint64_t v, float *f)
{
    SoftTexel t;
    soft_format(Format)->load((const uint8_t *)&v, &t);
    memcpy(f, t.f, sizeof t.f);
}
uint64_t
packSigned10(const float *f)
{
    uint64_t v = 0;
    for (int k = 0; k < 4; k++) {
        float top = k == 3 ? 1 : 511;
        v |= (uint64_t)((uint32_t)(int32_t)rint((double)fminf(fmaxf(f[k], -1), 1) * top) & (k == 3 ? 3 : 1023)) << (k * 10);
    }
    return v;
}
void
unpackSigned10(uint64_t v, float *f)
{
    for (int k = 0; k < 3; k++) f[k] = fmaxf((float)((int32_t)((uint32_t)(v >> (k * 10)) << 22) >> 22) / 511, -1);
    f[3] = fmaxf((float)((int32_t)(uint32_t)v >> 30), -1);
}
uint64_t                                         // (red lowest, unlike the pixel format's)
pack565(const float *f)
{
    auto of = [](float x, int top) { return (uint64_t)rint((double)fminf(fmaxf(x, 0), 1) * top); };
    return of(f[0], 31) | of(f[1], 63) << 5 | of(f[2], 31) << 11;
}
void unpack565(uint64_t v, float *f) { f[0] = (float)(v & 31) / 31, f[1] = (float)(v >> 5 & 63) / 63, f[2] = (float)(v >> 11 & 31) / 31; }
const Packing packings[] = {
    {"unorm4x8", 4, packNorm<4, 8, false>, unpackNorm<4, 8, false>}, {"snorm4x8", 4, packNorm<4, 8, true>, unpackNorm<4, 8, true>},
    {"unorm2x8", 2, packNorm<2, 8, false>, unpackNorm<2, 8, false>}, {"snorm2x8", 2, packNorm<2, 8, true>, unpackNorm<2, 8, true>},
    {"unorm1x8", 1, packNorm<1, 8, false>, unpackNorm<1, 8, false>}, {"snorm1x8", 1, packNorm<1, 8, true>, unpackNorm<1, 8, true>},
    {"unorm4x16", 4, packNorm<4, 16, false>, unpackNorm<4, 16, false>}, {"snorm4x16", 4, packNorm<4, 16, true>, unpackNorm<4, 16, true>},
    {"unorm2x16", 2, packNorm<2, 16, false>, unpackNorm<2, 16, false>}, {"snorm2x16", 2, packNorm<2, 16, true>, unpackNorm<2, 16, true>},
    {"unorm1x16", 1, packNorm<1, 16, false>, unpackNorm<1, 16, false>}, {"snorm1x16", 1, packNorm<1, 16, true>, unpackNorm<1, 16, true>},
    {"unorm4x8.srgb", 4, packTexel<71>, unpackTexel<71>}, {"unorm.rgb10a2", 4, packTexel<90>, unpackTexel<90>},
    {"unorm.rgb565", 3, pack565, unpack565}, {"snorm.rgb10a2", 4, packSigned10, unpackSigned10},
    {"unorm.rg11b10f", 3, packTexel<92>, unpackTexel<92>}, {"unorm.rgb9e5", 3, packTexel<93>, unpackTexel<93>},
};
template <const Packing *P, class T, bool Pack> void
doPack(Wave &w, const Instr &i)
{
    float f[4] = {0, 0, 0, 1};
    uint32_t count = std::min<uint32_t>((uint32_t)i.imm, 4), size = (uint32_t)i.imm2;
    for (uint32_t l = 0; l < Lanes; l++) {
        uint64_t v = 0;
        if (Pack) {
            for (uint32_t c = 0; c < count; c++) f[c] = (float)w.reg<T>(i.a)[c * Lanes + l];
            v = P->pack(f);
            memcpy(w.regs + i.dst + l * size, &v, size);
        } else {
            memcpy(&v, w.regs + i.a + l * size, size);
            P->unpack(v, f);
            for (uint32_t c = 0; c < count; c++) w.reg<T>(i.dst)[c * Lanes + l] = (T)f[c];
        }
    }
}
template <size_t... I> Handler
packing(const std::string &name, bool pack, Element e, std::index_sequence<I...>)
{
    Handler h = nullptr;
    ((name == packings[I].name ? (void)(h = e == F32 ? (pack ? doPack<&packings[I], float, true> : doPack<&packings[I], float, false>)
                                              : (pack ? doPack<&packings[I], half, true> : doPack<&packings[I], half, false>)) : (void)0), ...);
    return h;
}

// --- mathematics ---

using Handlers = std::array<Handler, ElementCount>;

template <auto F> Handlers
real1()
{
    Handlers h{};
    h[F32] = un<float, float, [](float a) { return (float)F(a); }>;
    h[F16] = un<half, half, [](half a) { return (half)F((float)a); }>;
    return h;
}
// The same by a quicker way when it's for all the numbers there are (quick.h). Both loops have no calls or branches, so that the compiler makes vectors of them.
template <class T, auto Fits, auto Quick, auto F> void
unQuick(Wave &w, const Instr &i)
{
    T *__restrict d = w.reg<T>(i.dst);
    const T *a = w.reg<T>(i.a);
    uint32_t all = 1;
    for (uint32_t k = 0, n = i.n; k < n; k++) all &= Fits((float)a[k]);
    if (all) for (uint32_t k = 0, n = i.n; k < n; k++) d[k] = (T)Quick((float)a[k]);
    else for (uint32_t k = 0, n = i.n; k < n; k++) d[k] = (T)F((float)a[k]);
}
template <auto Fits, auto Quick, auto F> Handlers
quick1()
{
    Handlers h{};
    h[F32] = unQuick<float, Fits, Quick, F>, h[F16] = unQuick<half, Fits, Quick, F>;
    return h;
}
template <class T, auto F> void
powers(Wave &w, const Instr &i)
{
    T *__restrict d = w.reg<T>(i.dst);
    const T *a = w.reg<T>(i.a), *b = w.reg<T>(i.b);
    uint32_t all = 1;
    for (uint32_t k = 0, n = i.n; k < n; k++) all &= quick::power((float)a[k], (float)b[k]);
    if (all) for (uint32_t k = 0, n = i.n; k < n; k++) d[k] = (T)quick::powf((float)a[k], (float)b[k]);
    else for (uint32_t k = 0, n = i.n; k < n; k++) d[k] = (T)F((float)a[k], (float)b[k]);
}
template <auto F> Handlers
real2()
{
    Handlers h{};
    h[F32] = bin<float, float, float, [](float a, float b) { return (float)F(a, b); }>;
    h[F16] = bin<half, half, half, [](half a, half b) { return (half)F((float)a, (float)b); }>;
    return h;
}
template <auto F> Handlers
real3()
{
    Handlers h{};
    h[F32] = tern<float, float, float, float, [](float a, float b, float c) { return (float)F(a, b, c); }>;
    h[F16] = tern<half, half, half, half, [](half a, half b, half c) { return (half)F((float)a, (float)b, (float)c); }>;
    return h;
}
template <bool Sign, class U> using Int = std::conditional_t<Sign, Signed<U>, U>;
template <bool Sign, auto F> Handlers
int1()
{
    auto of = []<class T>(T) -> Handler { return un<T, T, [](T a) { return (T)F(a); }>; };
    return {nullptr, of(Int<Sign, uint8_t>()), of(Int<Sign, uint16_t>()), of(Int<Sign, uint32_t>()), of(Int<Sign, uint64_t>()), nullptr, nullptr};
}
template <bool Sign, auto F> Handlers
int2()
{
    auto of = []<class T>(T) -> Handler { return bin<T, T, T, [](T a, T b) { return (T)F(a, b); }>; };
    return {nullptr, of(Int<Sign, uint8_t>()), of(Int<Sign, uint16_t>()), of(Int<Sign, uint32_t>()), of(Int<Sign, uint64_t>()), nullptr, nullptr};
}
template <bool Sign, auto F> Handlers
int3()
{
    auto of = []<class T>(T) -> Handler { return tern<T, T, T, T, [](T a, T b, T c) { return (T)F(a, b, c); }>; };
    return {nullptr, of(Int<Sign, uint8_t>()), of(Int<Sign, uint16_t>()), of(Int<Sign, uint32_t>()), of(Int<Sign, uint64_t>()), nullptr, nullptr};
}

template <class T> using Wide = std::conditional_t<sizeof(T) == 8, std::conditional_t<std::is_signed_v<T>, __int128, unsigned __int128>,
                                                   std::conditional_t<std::is_signed_v<T>, int64_t, uint64_t>>;
template <class T> inline T
saturated(Wide<T> x)
{
    constexpr Wide<T> low = std::numeric_limits<T>::min(), high = std::numeric_limits<T>::max();
    return (T)(x < low ? low : x > high ? high : x);
}

// (offsets and counts are 32-bit whatever the number is)
template <class T> void
doExtractBits(Wave &w, const Instr &i)
{
    const uint32_t *offset = w.reg<uint32_t>(i.b), *count = w.reg<uint32_t>(i.c);
    constexpr uint32_t bits = sizeof(T) * 8;
    for (uint32_t k = 0; k < i.n; k++) {
        uint32_t n = std::min(count[k], bits), o = offset[k];
        T a = w.reg<T>(i.a)[k];
        w.reg<T>(i.dst)[k] = !n || o >= bits ? (T)0 : n + o >= bits ? (T)(a >> o) : (T)((T)((Unsigned<T>)a << (bits - n - o)) >> (bits - n));
    }
}
template <class T> void
doInsertBits(Wave &w, const Instr &i)
{
    const uint32_t *offset = w.reg<uint32_t>(i.c), *count = w.reg<uint32_t>(w.program->lists[i.aux]);
    constexpr uint32_t bits = sizeof(T) * 8;
    for (uint32_t k = 0; k < i.n; k++) {
        uint32_t n = std::min(count[k], bits), o = offset[k];
        T mask = o >= bits ? (T)0 : (T)((n >= bits ? (T)~(T)0 : (T)(((uint64_t)1 << n) - 1)) << o);
        w.reg<T>(i.dst)[k] = (T)((w.reg<T>(i.a)[k] & ~mask) | ((o >= bits ? 0 : w.reg<T>(i.b)[k] << o) & mask));
    }
}

inline float signOf(float x) { return x > 0 ? 1.f : x < 0 ? -1.f : x == 0 ? x : 0.f; }
inline float clampTo(float x, float a, float b) { return fminf(fmaxf(x, a), b); }
inline float sinpi(float x) { return __sinpif(x); }
inline float cospi(float x) { return __cospif(x); }
inline float tanpi(float x) { return __tanpif(x); }

const std::unordered_map<std::string, Handlers> &
table()
{
    static const std::unordered_map<std::string, Handlers> *t = [] {
        auto *m = new std::unordered_map<std::string, Handlers>;
        auto &h = *m;
#define R1(name, expr) h[name] = real1<[](float a) { return expr; }>()
#define Q1(name, fits, way, exact) h[name] = quick1<quick::fits, quick::way, [](float a) { return exact(a); }>()
#define R2(name, expr) h[name] = real2<[](float a, float b) { return expr; }>()
#define R3(name, expr) h[name] = real3<[](float a, float b, float c) { return expr; }>()
        R1("fneg", -a); R1("fabs", fabsf(a)); R1("ceil", ceilf(a)); R1("floor", floorf(a)); R1("trunc", truncf(a)); R1("rint", rintf(a)); R1("round", roundf(a));
        R1("nearbyint", rintf(a)); R1("sqrt", sqrtf(a)); R1("rsqrt", 1.f / sqrtf(a)); R1("fract", fminf(a - floorf(a), 0x1.fffffep-1f)); R1("sign", signOf(a));
        R1("saturate", clampTo(a, 0.f, 1.f)); Q1("sin", angle, sine, sinf); Q1("cos", angle, cosine, cosf); R1("tan", tanf(a)); R1("asin", asinf(a)); R1("acos", acosf(a));
        R1("atan", atanf(a)); R1("sinh", sinhf(a)); R1("cosh", coshf(a)); R1("tanh", tanhf(a)); R1("asinh", asinhf(a)); R1("acosh", acoshf(a)); R1("atanh", atanhf(a));
        R1("sinpi", sinpi(a)); R1("cospi", cospi(a)); R1("tanpi", tanpi(a)); Q1("exp", small, expf, expf); Q1("exp2", small, exp2f, exp2f); R1("exp10", __exp10f(a));
        Q1("log", positive, logf, logf); Q1("log2", positive, log2f, log2f); R1("log10", log10f(a)); R1("cbrt", cbrtf(a));
        R1("frexp", ([](float x) { int e; return frexpf(x, &e); })(a));
        for (const char *name : {"pow", "powr"}) h[name][F32] = powers<float, [](float a, float b) { return powf(a, b); }>, h[name][F16] = powers<half, [](float a, float b) { return powf(a, b); }>;
        R2("fmin", fminf(a, b)); R2("fmax", fmaxf(a, b)); R2("fmod", a - b * truncf(a / b)); R2("atan2", atan2f(a, b));
        R2("copysign", copysignf(a, b)); R2("fdim", fdimf(a, b)); R2("divide", a / b); R2("hypot", hypotf(a, b));
        R3("fma", fmaf(a, b, c)); R3("mad", a * b + c); R3("clamp", clampTo(a, b, c)); R3("mix", a + (b - a) * c); R3("fmin3", fminf(a, fminf(b, c)));
        R3("fmax3", fmaxf(a, fmaxf(b, c))); R3("fmedian3", fmaxf(fminf(a, b), fminf(fmaxf(a, b), c)));
        h["min"] = h["fmin"], h["max"] = h["fmax"];
        // (rounded once: in halves, not from a float)
        h["fma"][F16] = tern<half, half, half, half, [](half a, half b, half c) { return (half)((double)a * (double)b + (double)c); }>;
        h["nextafter"][F32] = bin<float, float, float, [](float a, float b) { return nextafterf(a, b); }>;
        h["ldexp"][F32] = bin<float, float, int32_t, [](float a, int32_t b) { return ldexpf(a, b); }>;
        h["ldexp"][F16] = bin<half, half, int32_t, [](half a, int32_t b) { return (half)ldexpf((float)a, b); }>;
        h["exponent"][F32] = un<int32_t, float, [](float a) { int e; frexpf(a, &e); return (int32_t)e; }>;
        h["exponent"][F16] = un<int32_t, half, [](half a) { int e; frexpf((float)a, &e); return (int32_t)e; }>;
        h["ilogb"][F32] = un<int32_t, float, [](float a) { return (int32_t)ilogbf(a); }>;
        h["ilogb"][F16] = un<int32_t, half, [](half a) { return (int32_t)ilogbf((float)a); }>;
        h["dfdx"][F32] = doDerivative<float, 0>, h["dfdx"][F16] = doDerivative<half, 0>;
        h["dfdy"][F32] = doDerivative<float, 1>, h["dfdy"][F16] = doDerivative<half, 1>;
        h["fwidth"][F32] = doDerivative<float, 2>, h["fwidth"][F16] = doDerivative<half, 2>;
#define I1OP(name, expr) h[name ".s"] = int1<true, [](auto a) { using T = decltype(a); (void)sizeof(T); return expr; }>(); \
        h[name ".u"] = int1<false, [](auto a) { using T = decltype(a); (void)sizeof(T); return expr; }>()
#define I2OP(name, expr) h[name ".s"] = int2<true, [](auto a, auto b) { using T = decltype(a); (void)sizeof(T); return expr; }>(); \
        h[name ".u"] = int2<false, [](auto a, auto b) { using T = decltype(a); (void)sizeof(T); return expr; }>()
#define I3OP(name, expr) h[name ".s"] = int3<true, [](auto a, auto b, auto c) { using T = decltype(a); (void)sizeof(T); return expr; }>(); \
        h[name ".u"] = int3<false, [](auto a, auto b, auto c) { using T = decltype(a); (void)sizeof(T); return expr; }>()
        I1OP("abs", a < 0 ? (T)(0 - (Unsigned<T>)a) : a);
        I2OP("min", b < a ? b : a); I2OP("max", b > a ? b : a);
        I2OP("abs_diff", a > b ? (T)((Unsigned<T>)a - (Unsigned<T>)b) : (T)((Unsigned<T>)b - (Unsigned<T>)a));
        I2OP("add_sat", saturated<T>((Wide<T>)a + b));
        I2OP("sub_sat", (std::is_signed_v<T> ? saturated<T>((Wide<T>)a - b) : (T)(a > b ? a - b : 0)));
        I2OP("hadd", (T)(((Wide<T>)a + b) >> 1)); I2OP("rhadd", (T)(((Wide<T>)a + b + 1) >> 1));
        I2OP("mul_hi", (T)(((Wide<T>)a * b) >> (sizeof(T) * 8))); I2OP("mul24", (T)((Wide<T>)a * b));
        I3OP("mad24", (T)((Wide<T>)a * b + c)); I3OP("mad_hi", (T)((((Wide<T>)a * b) >> (sizeof(T) * 8)) + c)); I3OP("mad_sat", saturated<T>((Wide<T>)a * b + c));
        I3OP("clamp", std::min<T>(std::max<T>(a, b), c)); I3OP("min3", std::min<T>(a, std::min<T>(b, c))); I3OP("max3", std::max<T>(a, std::max<T>(b, c)));
        I3OP("median3", std::max<T>(std::min<T>(a, b), std::min<T>(std::max<T>(a, b), c)));
        h["popcount"] = int1<false, [](auto a) { return __builtin_popcountll(a); }>();
        h["clz"] = int1<false, [](auto a) { return a ? __builtin_clzll(a) - (64 - (int)sizeof(a) * 8) : (int)sizeof(a) * 8; }>();
        h["ctz"] = int1<false, [](auto a) { return a ? __builtin_ctzll(a) : (int)sizeof(a) * 8; }>();
        h["reverse_bits"] = int1<false, [](auto a) { return __builtin_bitreverse64(a) >> (64 - sizeof(a) * 8); }>();
        h["bswap"] = int1<false, [](auto a) { return __builtin_bswap64(a) >> (64 - sizeof(a) * 8); }>();
        h["rotate"] = int2<false, [](auto a, auto b) {
            using T = decltype(a);
            uint32_t n = b % (sizeof(T) * 8);
            return n ? (T)(a << n | a >> (sizeof(T) * 8 - n)) : a;
        }>();
        h["fshl"] = int3<false, [](auto a, auto b, auto c) {
            using T = decltype(a);
            uint32_t n = c % (sizeof(T) * 8);
            return n ? (T)(a << n | b >> (sizeof(T) * 8 - n)) : a;
        }>();
        h["fshr"] = int3<false, [](auto a, auto b, auto c) {
            using T = decltype(a);
            uint32_t n = c % (sizeof(T) * 8);
            return n ? (T)(a << (sizeof(T) * 8 - n) | b >> n) : b;
        }>();
        h["extract_bits.u"] = {nullptr, doExtractBits<uint8_t>, doExtractBits<uint16_t>, doExtractBits<uint32_t>, doExtractBits<uint64_t>, nullptr, nullptr};
        h["extract_bits.s"] = {nullptr, doExtractBits<int8_t>, doExtractBits<int16_t>, doExtractBits<int32_t>, doExtractBits<int64_t>, nullptr, nullptr};
        h["insert_bits"] = {nullptr, doInsertBits<uint8_t>, doInsertBits<uint16_t>, doInsertBits<uint32_t>, doInsertBits<uint64_t>, nullptr, nullptr};
        h["insert_bits.s"] = h["insert_bits.u"] = h["insert_bits"];
        return m;
    }();
    return *t;
}

}  // namespace

Handler
mathHandler(const std::string &name, Element e, size_t)
{
    auto at = table().find(name);
    return at == table().end() ? nullptr : at->second[e];
}

Handler groupHandler(const std::string &name, Element e, bool quad) { return quad ? groupAny<4>(name, e) : groupAny<32>(name, e); }

Handler
atomicHandler(const std::string &op, Element e)
{
    if (op == "fence") return doFence;
    if (e == I32) return intAtomic<uint32_t>(op);
    if (e == I64) return intAtomic<uint64_t>(op);
    if (e != F32) return nullptr;
    if (op == "add") return doAtomicFloat<float, [](float a, float b) { return a + b; }>;
    if (op == "sub") return doAtomicFloat<float, [](float a, float b) { return a - b; }>;
    if (op == "min") return doAtomicFloat<float, [](float a, float b) { return fminf(a, b); }>;
    if (op == "max") return doAtomicFloat<float, [](float a, float b) { return fmaxf(a, b); }>;
    return op == "load" || op == "store" || op == "xchg" || op == "cmpxchg" ? intAtomic<uint32_t>(op) : nullptr;
}

Handler packHandler(const std::string &name, bool pack, Element e)
{
    return e == F32 || e == F16 ? packing(name, pack, e, std::make_index_sequence<std::size(packings)>()) : nullptr;
}

Handler loadHandler(uint32_t size) { return size == 1 ? doLoad<uint8_t> : size == 2 ? doLoad<uint16_t> : size == 4 ? doLoad<uint32_t> : doLoad<uint64_t>; }
Handler storeHandler(uint32_t size) { return size == 1 ? doStore<uint8_t> : size == 2 ? doStore<uint16_t> : size == 4 ? doStore<uint32_t> : doStore<uint64_t>; }
Handler moveHandler(uint32_t size) { return size == 1 ? doMove<uint8_t> : size == 2 ? doMove<uint16_t> : size == 4 ? doMove<uint32_t> : doMove<uint64_t>; }

#define BY_SIZE(f) {f<uint8_t>, f<uint16_t>, f<uint32_t>, f<uint64_t>}
const Handler copyBytes = doCopy, addressOf = doAddress, threadgroupAddress = doThreadgroupAddress, stackAddress = doStackAddress,
              reinterpret = doReinterpret, dotF16 = doDot<half>, dotF32 = doDot<float>, anyOf = doAnyAll<false>, allOf = doAnyAll<true>,
              discard = doDiscard, tooDeep = doTooDeep, helperThread = doHelper, copyMemory = doCopyMemory, fillMemory = doFillMemory, signExtend = doSignExtend,
              
              sampleCount = doSampleCount, samplePlace = doSamplePlace, interpolateAt = doInterpolate, controlPoint = doControlPoint, controlPoints = doControlPoints,
              matrixDiagonal16 = doMatrixDiagonal<half>, matrixDiagonal32 = doMatrixDiagonal<float>,
              matrixLoad16 = doMatrixMemory<half, false>, matrixLoad32 = doMatrixMemory<float, false>, matrixStore16 = doMatrixMemory<half, true>, matrixStore32 = doMatrixMemory<float, true>;
const Handler matrixMultiply[2][2][2] = {{{doMatrix<half, half, half>, doMatrix<half, half, float>}, {doMatrix<half, float, half>, doMatrix<half, float, float>}},
                                         {{doMatrix<float, half, half>, doMatrix<float, half, float>}, {doMatrix<float, float, half>, doMatrix<float, float, float>}}};
const Handler selectBytes[4] = BY_SIZE(doSelect), selectSame[4] = BY_SIZE(doSelectSame), extractDynamic[4] = BY_SIZE(doExtract), insertDynamic[4] = BY_SIZE(doInsert);

}  // namespace air
