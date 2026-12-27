// SPDX-License-Identifier: MIT OR Apache-2.0
// Element by element: arithmetic, comparisons, functions and activations.
#include "ops.h"
#include <Accelerate/Accelerate.h>
#include <algorithm>

namespace cm::mil {

const OpInfo *findOp(const std::string &name) {
    static const std::map<std::string, const OpInfo *> all = [] {
        std::map<std::string, const OpInfo *> m;
        for (auto *list : {&mathOps, &shapeOps, &networkOps, &constantOps, &layerOps}) for (auto &o : *list) m[o.name] = &o;
        return m;
    }();
    auto f = all.find(name);
    return f == all.end() ? nullptr : f->second;
}

// Two inputs of one type. f gets floats for every floating type, or the integers.
template <class F> static void arithmetic(Ctx &c, F f) {
    const cm::Tensor &x = c.in("x"), &y = c.in("y");
    if (x.type != y.type) fail("the inputs have the types %s and %s", nameOf(x.type), nameOf(y.type));
    if (x.type == DT::F16 || x.type == DT::F32) return c.out(k::zip<float, float>(c.f32("x"), c.f32("y"), f));
    if (!isInt(x.type)) fail("%s inputs aren't supported", nameOf(x.type));
    withType(x.type, [&](auto t) {
        using T = decltype(t);
        if constexpr (std::is_integral_v<T> && !std::is_same_v<T, bool>) c.out(k::zip<T, T>(x, y, f));
    });
}
template <class F> static void comparison(Ctx &c, F f) {
    const cm::Tensor &x = c.in("x"), &y = c.in("y");
    if (x.type != y.type) fail("the inputs have the types %s and %s", nameOf(x.type), nameOf(y.type));
    if (x.type == DT::F16) return c.out(k::zip<float, bool>(c.f32("x"), c.f32("y"), f));
    withType(x.type, [&](auto t) { c.out(k::zip<decltype(t), bool>(x, y, f)); });
}
template <class F> static void logical(Ctx &c, F f) { c.out(k::zip<bool, bool>(c.in("x"), c.in("y"), f)); }

// Wrapping integer arithmetic
#define WRAP(T, e) static_cast<T>(static_cast<std::make_unsigned_t<T>>(e))
template <class T> static T divide(T a, T b) {
    if (b == 0) fail("an integer was divided by zero");
    if constexpr (std::is_signed_v<T>) if (b == -1) return WRAP(T, 0u - static_cast<std::make_unsigned_t<T>>(a));
    return static_cast<T>(a / b);
}
template <class T> static T divideDown(T a, T b) {
    if (b == 0) fail("an integer was divided by zero");
    if constexpr (std::is_signed_v<T>) if (b == -1) return WRAP(T, 0u - static_cast<std::make_unsigned_t<T>>(a));
    T q = static_cast<T>(a / b);
    if constexpr (std::is_signed_v<T>) if (a % b != 0 && (a < 0) != (b < 0)) q--;
    return q;
}
template <class T> static T power(T base, T e) {
    if constexpr (std::is_signed_v<T>) if (e < 0) return base == 1 ? 1 : base == -1 ? (e % 2 ? T(-1) : T(1)) : T(0);
    uint64_t v = 1, b = static_cast<uint64_t>(base);
    for (auto n = static_cast<uint64_t>(e); n; n >>= 1, b *= b) if (n & 1) v *= b;
    return static_cast<T>(v);
}
#define ARITHMETIC(name, onFloat, onInt) \
    static void name(Ctx &c) { \
        arithmetic(c, [](auto x, auto y) { \
            using T = decltype(x); \
            if constexpr (std::is_same_v<T, float>) return static_cast<float>(onFloat); \
            else return static_cast<T>(onInt); \
        }); \
    }
#define U(v) static_cast<uint64_t>(v)
ARITHMETIC(add, x + y, U(x) + U(y))
ARITHMETIC(sub, x - y, U(x) - U(y))
ARITHMETIC(mul, x * y, U(x) * U(y))
ARITHMETIC(realDiv, x / y, divide<T>(x, y))
ARITHMETIC(floorDiv, floorf(x / y), divideDown<T>(x, y))
// (measured: the remainder has the sign of x, as C's does)
ARITHMETIC(mod, fmodf(x, y), U(x) - U(divide<T>(x, y)) * U(y))
ARITHMETIC(maximum, x != x ? x : y != y ? y : std::max(x, y), std::max(x, y))
ARITHMETIC(minimum, x != x ? x : y != y ? y : std::min(x, y), std::min(x, y))
ARITHMETIC(power, powf(x, y), power<T>(x, y))
#undef U

#define COMPARE(name, op) static void name(Ctx &c) { comparison(c, [](auto x, auto y) { return x op y; }); }
COMPARE(equal, ==)
COMPARE(notEqual, !=)
COMPARE(greater, >)
COMPARE(greaterEqual, >=)
COMPARE(less, <)
COMPARE(lessEqual, <=)
static void both(Ctx &c) { logical(c, [](bool x, bool y) { return x && y; }); }
static void either(Ctx &c) { logical(c, [](bool x, bool y) { return x || y; }); }
static void oneOf(Ctx &c) { logical(c, [](bool x, bool y) { return x != y; }); }
static void negate(Ctx &c) { c.out(k::map<bool>(c.in("x"), 1, [](bool x) { return !x; })); }

// Functions of one number
template <class F> static void function(Ctx &c, double cost, F f) {
    c.out(k::map<float>(c.f32("x"), cost, f));
}
#define FUNCTION(name, cost, e) static void name(Ctx &c) { function(c, cost, [](float x) { return static_cast<float>(e); }); }
// ... and those that vForce has
template <void (*F)(float *, const float *, const int *)> static void vectored(Ctx &c) {
    cm::Tensor x = c.f32("x"), y(DT::F32, x.shape);
    parallel(x.count(), 4, [&](int64_t a, int64_t b) {
        for (; a < b; a += 1 << 20) {
            int n = static_cast<int>(std::min<int64_t>(b - a, 1 << 20));
            F(y.data<float>() + a, x.data<float>() + a, &n);
        }
    });
    c.out(y);
}
FUNCTION(fatanh, 8, atanhf(x))
FUNCTION(ferf, 8, erff(x))
FUNCTION(fround, 1, rintf(x))
FUNCTION(fceil, 1, ceilf(x))
FUNCTION(ffloor, 1, floorf(x))
FUNCTION(fsqrt, 1, sqrtf(x))
FUNCTION(sigmoid, 4, 1 / (1 + expf(-x)))
FUNCTION(silu, 4, x / (1 + expf(-x)))
FUNCTION(relu, 1, x > 0 ? x : 0)
FUNCTION(relu6, 1, std::min(std::max(x, 0.f), 6.f))
FUNCTION(softplus, 8, x > 0 ? x + log1pf(expf(-x)) : log1pf(expf(x)))
FUNCTION(softsign, 1, x / (1 + fabsf(x)))

// abs, sign, square and exp2 work on integers as well
template <class F> static void evenIntegers(Ctx &c, F f) {
    const cm::Tensor &x = c.in("x");
    if (!isInt(x.type)) return function(c, 1, f);
    withType(x.type, [&](auto t) {
        using T = decltype(t);
        if constexpr (std::is_integral_v<T> && !std::is_same_v<T, bool>) c.out(k::map<T>(x, 1, f));
    });
}
static void absolute(Ctx &c) {
    evenIntegers(c, [](auto x) {
        using T = decltype(x);
        if constexpr (std::is_same_v<T, float>) return fabsf(x);
        else return x < 0 ? static_cast<T>(0 - static_cast<uint64_t>(x)) : x;
    });
}
static void sign(Ctx &c) { evenIntegers(c, [](auto x) { return static_cast<decltype(x)>((x > 0) - (x < 0)); }); }
static void square(Ctx &c) {
    evenIntegers(c, [](auto x) {
        using T = decltype(x);
        if constexpr (std::is_same_v<T, float>) return x * x;
        else return static_cast<T>(static_cast<uint64_t>(x) * static_cast<uint64_t>(x));
    });
}
static void exp2(Ctx &c) {
    evenIntegers(c, [](auto x) {
        using T = decltype(x);
        if constexpr (std::is_same_v<T, float>) return exp2f(x);
        else return power<T>(2, x);
    });
}

// Smallest number added so that nothing is divided by zero
static void inverse(Ctx &c) {
    auto e = static_cast<float>(c.d("epsilon", 1e-4));
    function(c, 1, [e](float x) { return 1 / (x + e); });
}
static void logarithm(Ctx &c) {
    auto e = static_cast<float>(c.d("epsilon", 1e-45));
    function(c, 8, [e](float x) { return logf(x + e); });
}
static void rsqrt(Ctx &c) {
    auto e = static_cast<float>(c.d("epsilon", 1e-12));
    function(c, 1, [e](float x) { return 1 / sqrtf(x + e); });
}

// With one or two parameters
template <class F> static void with(Ctx &c, double cost, F f) {
    auto a = static_cast<float>(c.d("alpha", 0)), b = static_cast<float>(c.d("beta", 0));
    function(c, cost, [a, b, f](float x) { return static_cast<float>(f(x, a, b)); });
}
#define WITH(name, cost, e) static void name(Ctx &c) { with(c, cost, [](float x, float a, [[maybe_unused]] float b) { return e; }); }
WITH(leakyRelu, 1, x >= 0 ? x : a * x)
WITH(elu, 4, x >= 0 ? x : a * expm1f(x))
WITH(linearActivation, 1, a * x + b)
WITH(clampedRelu, 1, std::min(x >= 0 ? x : a * x, b))
WITH(scaledTanh, 8, a * tanhf(b * x))
WITH(sigmoidHard, 1, std::min(std::max(a * x + b, 0.f), 1.f))
WITH(thresholdedRelu, 1, x >= a ? x : 0.f)
static void threshold(Ctx &c) {
    if (isInt(c.in("x").type)) {
        cm::Tensor a = c.in("alpha");
        return withType(c.in("x").type, [&](auto t) {
            using T = decltype(t);
            T least = convert<T>(a.number(0));
            c.out(k::map<T>(c.in("x"), 1, [least](T x) { return std::max(x, least); }));
        });
    }
    with(c, 1, [](float x, float a, float) { return std::max(x, a); });
}
static void clip(Ctx &c) {
    const cm::Tensor &x = c.in("x");
    double lo = c.d("alpha", 0), hi = c.d("beta", 0);
    if (!isInt(x.type)) return with(c, 1, [](float v, float a, float b) { return std::min(std::max(v, a), b); });
    withType(x.type, [&](auto t) {
        using T = decltype(t);
        // the bounds are fractions: the integers between them
        T a = convert<T>(ceil(lo)), b = convert<T>(floor(hi));
        c.out(k::map<T>(x, 1, [a, b](T v) { return std::min(std::max(v, a), b); }));
    });
}
static void gelu(Ctx &c) {
    std::string mode = c.s("mode", "EXACT");
    if (mode == "EXACT") function(c, 8, [](float x) { return 0.5f * x * (1 + erff(x * 0.70710678f)); });
    else if (mode == "TANH_APPROXIMATION") function(c, 8, [](float x) { return 0.5f * x * (1 + tanhf(0.79788456f * (x + 0.044715f * x * x * x))); });
    else function(c, 4, [](float x) { return x / (1 + expf(-1.702f * x)); });
}
// A value for each channel
static cm::Tensor channels(Ctx &c, const char *name, const cm::Tensor &x) {
    cm::Tensor a = c.f32(name);
    if (x.rank() < 2) fail("the input has no channels");
    if (a.count() != 1 && a.count() != x.shape[1]) fail("'%s' doesn't have a value for each channel", name);
    Shape s(x.rank(), 1);
    s[1] = a.count();
    return a.reshaped(s);
}
static void prelu(Ctx &c) {
    cm::Tensor x = c.f32("x");
    c.out(k::zip<float, float>(x, channels(c, "alpha", x), [](float v, float a) { return v > 0 ? v : a * v; }));
}
static void softplusParametric(Ctx &c) {
    cm::Tensor x = c.f32("x"), a = channels(c, "alpha", x), b = channels(c, "beta", x);
    cm::Tensor y = k::zip<float, float>(x, b, [](float v, float p) {
        v *= p;
        return v > 0 ? v + log1pf(expf(-v)) : log1pf(expf(v));
    });
    c.out(k::zip<float, float>(y, a, [](float v, float p) { return v * p; }));
}
static void softmax(Ctx &c) { c.out(k::softmax(c.f32("x"), {c.i("axis", -1)})); }

static void cast(Ctx &c) {
    static const std::map<std::string, DT> types = {
        {"bool", DT::Bool}, {"fp16", DT::F16}, {"fp32", DT::F32}, {"int8", DT::I8}, {"int16", DT::I16}, {"int32", DT::I32},
        {"uint8", DT::U8}, {"uint16", DT::U16}, {"uint32", DT::U32}, {"fp64", DT::F64}, {"int64", DT::I64}};
    c.out(c.in("x").cast(types.at(c.s("dtype", ""))));
}

static void select(Ctx &c) {
    cm::Tensor a = c.in("a"), b = c.in("b"), p = c.in("cond");
    if (a.type != b.type) fail("the choices have different types");
    Shape shape = k::broadcastShape(p.shape, k::broadcastShape(a.shape, b.shape));
    a = k::broadcastTo(a, shape);
    b = k::broadcastTo(b, shape);
    p = k::broadcastTo(p, shape);
    cm::Tensor out(a.type, shape);
    const bool *which = p.data<bool>();
    withType(a.type, [&](auto t) {
        using T = decltype(t);
        const T *x = a.data<T>(), *y = b.data<T>();
        T *q = out.data<T>();
        for (int64_t i = 0; i < out.count(); i++) q[i] = which[i] ? x[i] : y[i];
    });
    c.out(out);
}

const std::vector<OpInfo> mathOps = {
    {"add", "x y", add}, {"sub", "x y", sub}, {"mul", "x y", mul}, {"real_div", "x y", realDiv}, {"floor_div", "x y", floorDiv},
    {"mod", "x y", mod}, {"maximum", "x y", maximum}, {"minimum", "x y", minimum}, {"pow", "x y", power},
    {"equal", "x y", equal}, {"not_equal", "x y", notEqual}, {"greater", "x y", greater}, {"greater_equal", "x y", greaterEqual},
    {"less", "x y", less}, {"less_equal", "x y", lessEqual}, {"logical_and", "x y", both}, {"logical_or", "x y", either},
    {"logical_xor", "x y", oneOf}, {"logical_not", "x", negate},
    {"abs", "x", absolute}, {"sign", "x", sign}, {"square", "x", square}, {"exp2", "x", exp2},
    {"acos", "x", vectored<vvacosf>}, {"asin", "x", vectored<vvasinf>}, {"atan", "x", vectored<vvatanf>}, {"atanh", "x", fatanh},
    {"cos", "x", vectored<vvcosf>}, {"cosh", "x", vectored<vvcoshf>}, {"sin", "x", vectored<vvsinf>}, {"sinh", "x", vectored<vvsinhf>},
    {"tan", "x", vectored<vvtanf>}, {"tanh", "x", vectored<vvtanhf>}, {"exp", "x", vectored<vvexpf>}, {"erf", "x", ferf},
    {"round", "x", fround}, {"ceil", "x", fceil}, {"floor", "x", ffloor}, {"sqrt", "x", fsqrt},
    {"inverse", "x ?epsilon", inverse}, {"log", "x ?epsilon", logarithm}, {"rsqrt", "x ?epsilon", rsqrt},
    {"clip", "x alpha beta", clip}, {"threshold", "x alpha", threshold},
    {"cast", "x dtype:bool|fp16|fp32|fp64|int8|int16|int32|int64|uint8|uint16|uint32", cast},
    {"sigmoid", "x", sigmoid}, {"silu", "x", silu}, {"relu", "x", relu}, {"relu6", "x", relu6}, {"softplus", "x", softplus},
    {"softsign", "x", softsign}, {"leaky_relu", "x alpha", leakyRelu}, {"elu", "x alpha", elu}, {"prelu", "x alpha", prelu},
    {"linear_activation", "x alpha beta", linearActivation}, {"clamped_relu", "x alpha beta", clampedRelu},
    {"scaled_tanh", "x alpha beta", scaledTanh}, {"sigmoid_hard", "x alpha beta", sigmoidHard},
    {"thresholded_relu", "x alpha", thresholdedRelu}, {"softplus_parametric", "x alpha beta", softplusParametric},
    {"gelu", "x ?mode:EXACT|TANH_APPROXIMATION|SIGMOID_APPROXIMATION", gelu}, {"softmax", "x ?axis", softmax},
    {"select", "cond a b", select},
};

}  // namespace cm::mil
