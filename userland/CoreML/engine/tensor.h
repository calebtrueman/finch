// SPDX-License-Identifier: MIT OR Apache-2.0
// The engine's tensors: always dense and row-major, sharing storage when copied or reshaped.
#pragma once
#include "wire.h"
#include <functional>
#include <optional>

namespace cm {

enum class DT : uint8_t { Invalid, Bool, Str, F16, F32, F64, I8, I16, I32, I64, U8, U16, U32, U64 };
size_t sizeOf(DT t);
const char *nameOf(DT t);
inline bool isFloat(DT t) { return t == DT::F16 || t == DT::F32 || t == DT::F64; }
inline bool isInt(DT t) { return t >= DT::I8; }

using Shape = std::vector<int64_t>;
int64_t countOf(const Shape &shape);         // throws when it overflows or a size is negative
std::string describe(const Shape &shape);    // "1 x 3 x 8"
Shape stridesOf(const Shape &shape);         // row-major
int64_t axisOf(int64_t axis, size_t rank);   // negative axes from the end; throws out of range

template <class T> constexpr DT dtOf();
template <> constexpr DT dtOf<bool>() { return DT::Bool; }
template <> constexpr DT dtOf<_Float16>() { return DT::F16; }
template <> constexpr DT dtOf<float>() { return DT::F32; }
template <> constexpr DT dtOf<double>() { return DT::F64; }
template <> constexpr DT dtOf<int8_t>() { return DT::I8; }
template <> constexpr DT dtOf<int16_t>() { return DT::I16; }
template <> constexpr DT dtOf<int32_t>() { return DT::I32; }
template <> constexpr DT dtOf<int64_t>() { return DT::I64; }
template <> constexpr DT dtOf<uint8_t>() { return DT::U8; }
template <> constexpr DT dtOf<uint16_t>() { return DT::U16; }
template <> constexpr DT dtOf<uint32_t>() { return DT::U32; }
template <> constexpr DT dtOf<uint64_t>() { return DT::U64; }

class Tensor {
public:
    DT type = DT::Invalid;
    Shape shape;

    Tensor() = default;
    Tensor(DT type, Shape shape);                // zeroed
    // Memory kept alive by owner. It is copied when it isn't aligned for its type.
    static Tensor view(DT type, Shape shape, const void *p, size_t bytes, std::shared_ptr<const void> owner);
    static Tensor strings(Shape shape, std::vector<std::string> values);
    template <class T> static Tensor of(Shape shape, const std::vector<T> &values) {
        Tensor t(dtOf<T>(), std::move(shape));
        if (static_cast<int64_t>(values.size()) != t.count()) fail("a constant has the wrong number of values");
        if (!values.empty()) memcpy(t.raw(), values.data(), values.size() * sizeof(T));
        return t;
    }
    template <class T> static Tensor scalar(T v) { return of<T>({}, {v}); }

    explicit operator bool() const { return type != DT::Invalid; }
    int64_t count() const { return count_; }
    size_t rank() const { return shape.size(); }
    size_t bytes() const { return static_cast<size_t>(count_) * sizeOf(type); }
    int64_t dim(int64_t axis) const { return shape[static_cast<size_t>(axisOf(axis, rank()))]; }

    void *raw() { return p_; }
    const void *raw() const { return p_; }
    template <class T> T *data() {
        check(dtOf<T>());
        return static_cast<T *>(p_);
    }
    template <class T> const T *data() const {
        check(dtOf<T>());
        return static_cast<const T *>(p_);
    }
    const std::vector<std::string> &strs() const;

    Tensor reshaped(Shape to) const;             // the same storage
    Tensor cast(DT to) const;                    // itself when it has the type already
    Tensor copy() const;
    bool sole() const { return owner_.use_count() == 1; }   // no one else has this storage

    double number(int64_t i) const;
    int64_t integer(int64_t i) const;
    std::vector<int64_t> integers() const;

private:
    void check(DT t) const {
        if (t != type) fail("a tensor of %s was used as %s", nameOf(type), nameOf(t));
    }
    int64_t count_ = 0;
    void *p_ = nullptr;
    std::shared_ptr<const void> owner_;
    std::shared_ptr<const std::vector<std::string>> strings_;
};

// Calls fn with a value of the tensor's element type.
template <class F> decltype(auto) withType(DT t, F &&fn) {
    switch (t) {
    case DT::Bool: return fn(bool{});
    case DT::F16: return fn(_Float16{});
    case DT::F32: return fn(float{});
    case DT::F64: return fn(double{});
    case DT::I8: return fn(int8_t{});
    case DT::I16: return fn(int16_t{});
    case DT::I32: return fn(int32_t{});
    case DT::I64: return fn(int64_t{});
    case DT::U8: return fn(uint8_t{});
    case DT::U16: return fn(uint16_t{});
    case DT::U32: return fn(uint32_t{});
    case DT::U64: return fn(uint64_t{});
    default: fail("an operation can't work on %s values", nameOf(t));
    }
}

// C's conversions, but defined for every value: float to integer truncates and saturates.
template <class To, class From> inline To convert(From v) {
    if constexpr (std::is_same_v<To, bool>) return v != 0;
    else if constexpr ((std::is_floating_point_v<From> || std::is_same_v<From, _Float16>)
                       && std::is_integral_v<To>) {
        double d = static_cast<double>(v);
        if (d != d) return 0;
        constexpr double lo = static_cast<double>(std::numeric_limits<To>::min());
        constexpr double hi = static_cast<double>(std::numeric_limits<To>::max());
        return d <= lo ? std::numeric_limits<To>::min() : d >= hi ? std::numeric_limits<To>::max()
                                                                  : static_cast<To>(d);
    } else return static_cast<To>(v);
}

// Runs fn(begin, end) over 0..<n on several threads when n * cost makes it worthwhile.
void parallel(int64_t n, double cost, const std::function<void(int64_t, int64_t)> &fn);

}  // namespace cm
