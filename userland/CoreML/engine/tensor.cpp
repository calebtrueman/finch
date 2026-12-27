// SPDX-License-Identifier: MIT OR Apache-2.0
#include "tensor.h"
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <dispatch/dispatch.h>
#include <exception>
#include <mutex>
#include <sys/sysctl.h>

namespace cm {

void fail(const char *format, ...) {
    char text[1024];
    va_list args;
    va_start(args, format);
    vsnprintf(text, sizeof text, format, args);
    va_end(args);
    throw Error(text);
}

size_t sizeOf(DT t) {
    switch (t) {
    case DT::Bool: case DT::I8: case DT::U8: return 1;
    case DT::F16: case DT::I16: case DT::U16: return 2;
    case DT::F32: case DT::I32: case DT::U32: return 4;
    case DT::F64: case DT::I64: case DT::U64: return 8;
    default: return 0;
    }
}

const char *nameOf(DT t) {
    static const char *const names[] = {"no type", "bool", "string", "fp16", "fp32", "fp64", "int8", "int16",
                                        "int32", "int64", "uint8", "uint16", "uint32", "uint64"};
    return names[static_cast<int>(t)];
}

int64_t countOf(const Shape &shape) {
    int64_t n = 1;
    bool empty = false;
    for (int64_t d : shape) {
        if (d < 0) fail("a tensor's shape has a negative size");
        if (d == 0) empty = true;
        else if (__builtin_mul_overflow(n, d, &n) || n > (int64_t(1) << 48)) fail("a tensor's shape is too large");
    }
    return empty ? 0 : n;
}

std::string describe(const Shape &shape) {
    std::string s;
    for (int64_t d : shape) s += (s.empty() ? "" : " x ") + (d < 0 ? std::string("?") : std::to_string(d));
    return s.empty() ? "scalar" : s;
}

Shape stridesOf(const Shape &shape) {
    Shape s(shape.size());
    int64_t n = 1;
    for (size_t i = shape.size(); i-- > 0;) {
        s[i] = n;
        n *= shape[i];
    }
    return s;
}

int64_t axisOf(int64_t axis, size_t rank) {
    auto r = static_cast<int64_t>(rank);
    if (axis < -r || axis >= r) fail("axis %lld is out of range for rank %lld", axis, r);
    return axis < 0 ? axis + r : axis;
}

// No tensor may be larger than the machine's memory: a hostile model asks for more.
static size_t memoryLimit() {
    static const size_t limit = [] {
        uint64_t size = 0;
        size_t n = sizeof size;
        return sysctlbyname("hw.memsize", &size, &n, nullptr, 0) == 0 && size ? size : size_t(1) << 32;
    }();
    return limit;
}

Tensor::Tensor(DT t, Shape s) : type(t), shape(std::move(s)), count_(countOf(shape)) {
    size_t n = bytes();
    if (n > memoryLimit()) fail("a tensor of %s needs more memory than there is", describe(shape).c_str());
    void *p = calloc(1, n ? n : 1);
    if (!p) fail("out of memory for a tensor of %s", describe(shape).c_str());
    p_ = p;
    owner_ = std::shared_ptr<const void>(p, [](const void *q) { free(const_cast<void *>(q)); });
}

Tensor Tensor::view(DT type, Shape shape, const void *p, size_t bytes, std::shared_ptr<const void> owner) {
    Tensor t;
    t.type = type;
    t.shape = std::move(shape);
    t.count_ = countOf(t.shape);
    if (t.bytes() > bytes) fail("a constant's data is shorter than its shape");
    if (reinterpret_cast<uintptr_t>(p) % sizeOf(type)) {
        Tensor aligned(type, t.shape);
        memcpy(aligned.p_, p, t.bytes());
        return aligned;
    }
    t.p_ = const_cast<void *>(p);
    t.owner_ = std::move(owner);
    return t;
}

Tensor Tensor::strings(Shape shape, std::vector<std::string> values) {
    Tensor t;
    t.type = DT::Str;
    t.shape = std::move(shape);
    t.count_ = countOf(t.shape);
    if (t.count_ != static_cast<int64_t>(values.size())) fail("a constant has the wrong number of strings");
    t.strings_ = std::make_shared<const std::vector<std::string>>(std::move(values));
    return t;
}

const std::vector<std::string> &Tensor::strs() const {
    if (!strings_) fail("a tensor of %s was used as string", nameOf(type));
    return *strings_;
}

Tensor Tensor::reshaped(Shape to) const {
    if (countOf(to) != count_) fail("%s can't be reshaped to %s", describe(shape).c_str(), describe(to).c_str());
    Tensor t = *this;
    t.shape = std::move(to);
    return t;
}

Tensor Tensor::cast(DT to) const {
    if (to == type) return *this;
    if (type == DT::Str || to == DT::Str || to == DT::Invalid) fail("%s can't be cast to %s", nameOf(type), nameOf(to));
    Tensor out(to, shape);
    withType(type, [&](auto from) {
        using F = decltype(from);
        withType(to, [&](auto into) {
            using T = decltype(into);
            const F *p = data<F>();
            T *q = out.data<T>();
            parallel(count_, 1, [&](int64_t a, int64_t b) {
                for (int64_t i = a; i < b; i++) q[i] = convert<T>(p[i]);
            });
        });
    });
    return out;
}

Tensor Tensor::copy() const {
    if (type == DT::Str) return *this;
    Tensor out(type, shape);
    if (count_) memcpy(out.p_, p_, bytes());
    return out;
}

double Tensor::number(int64_t i) const {
    if (i < 0 || i >= count_) fail("a constant has too few values");
    return withType(type, [&](auto t) { return static_cast<double>(data<decltype(t)>()[i]); });
}

int64_t Tensor::integer(int64_t i) const {
    if (i < 0 || i >= count_) fail("a constant has too few values");
    return withType(type, [&](auto t) { return convert<int64_t>(data<decltype(t)>()[i]); });
}

std::vector<int64_t> Tensor::integers() const {
    std::vector<int64_t> v(static_cast<size_t>(count_));
    for (int64_t i = 0; i < count_; i++) v[static_cast<size_t>(i)] = integer(i);
    return v;
}

void parallel(int64_t n, double cost, const std::function<void(int64_t, int64_t)> &fn) {
    if (n <= 0) return;
    static const int64_t cores = [] {
        int count = 0;
        size_t size = sizeof count;
        return sysctlbyname("hw.activecpu", &count, &size, nullptr, 0) == 0 && count > 0 ? count : 1;
    }();
    int64_t pieces = std::min<int64_t>({n, cores * 2, static_cast<int64_t>(static_cast<double>(n) * cost / 65536) + 1});
    if (pieces <= 1 || cores == 1) return fn(0, n);
    struct Job {
        const std::function<void(int64_t, int64_t)> &fn;
        int64_t n, pieces;
        std::exception_ptr error;
        std::mutex lock;
    } job{fn, n, pieces, nullptr, {}};
    // (an exception can't cross libdispatch, so the first one is carried over)
    dispatch_apply_f(static_cast<size_t>(pieces), DISPATCH_APPLY_AUTO, &job, [](void *context, size_t i) {
        auto &j = *static_cast<Job *>(context);
        auto at = static_cast<int64_t>(i);
        try {
            j.fn(j.n * at / j.pieces, j.n * (at + 1) / j.pieces);
        } catch (...) {
            std::lock_guard<std::mutex> hold(j.lock);
            if (!j.error) j.error = std::current_exception();
        }
    });
    if (job.error) std::rethrow_exception(job.error);
}

}  // namespace cm
