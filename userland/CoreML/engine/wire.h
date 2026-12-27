// SPDX-License-Identifier: MIT OR Apache-2.0
// A bounds-checked reader for protobuf's wire format, for untrusted model files. Every
// failure throws cm::Error; nothing outside the given bytes is read.
#pragma once
#include <bit>
#include <cstdint>
#include <cstring>
#include <memory>
#include <stdexcept>
#include <string>
#include <type_traits>
#include <utility>
#include <vector>

namespace cm {

// What went wrong, in words for the MLModelError it becomes.
struct Error : std::runtime_error {
    using std::runtime_error::runtime_error;
};
[[noreturn]] void fail(const char *format, ...) __attribute__((format(printf, 1, 2)));

struct Bytes {
    const uint8_t *p = nullptr;
    size_t n = 0;
};

class Wire {
public:
    Wire(const uint8_t *p, size_t n, int depth = 0) : p_(p), end_(p + n), depth_(depth) {
        if (depth > 100) fail("the model's messages are nested too deeply");
    }
    bool next() {
        if (p_ == end_) return false;
        uint64_t tag = varint();
        number_ = tag >> 3;
        type_ = tag & 7;
        if (number_ == 0 || number_ > 0x1fffffff) fail("the model has a bad field number");
        return true;
    }
    uint64_t field() const { return number_; }
    void skip() {
        switch (type_) {
        case 0: varint(); break;
        case 1: take(8); break;
        case 2: bytes(); break;
        case 5: take(4); break;
        default: fail("field number %llu has wire type %d, which is not supported", number_, type_);
        }
    }
    template <class T> void message(T &m) {
        Bytes b = bytes();
        Wire inner(b.p, b.n, depth_ + 1);
        parse(inner, m);
    }
    template <class T> void scalar(T &v) {
        if constexpr (std::is_same_v<T, Bytes>) v = bytes();
        else if constexpr (std::is_same_v<T, std::string>) {
            Bytes b = bytes();
            v.assign(reinterpret_cast<const char *>(b.p), b.n);
        } else {
            expect(wireType<T>());
            v = number<T>();
        }
    }
    // A repeated number: packed or one at a time.
    template <class T, class V> void repeated(V &values) {
        if (type_ != 2) {
            expect(wireType<T>());
            values.push_back(number<T>());
            return;
        }
        Bytes b = bytes();
        Wire inner(b.p, b.n, depth_ + 1);
        if constexpr (std::is_floating_point_v<T>) {
            if (b.n % sizeof(T)) fail("a packed field has a bad length");
            size_t at = values.size(), count = b.n / sizeof(T);
            values.resize(at + count);
            if (count) memcpy(values.data() + at, b.p, b.n);
        } else {
            while (inner.p_ != inner.end_) values.push_back(inner.number<T>());
        }
    }
    template <class V, class K, class R> void entry(V &map, K key, R value) {
        Bytes b = bytes();
        Wire inner(b.p, b.n, depth_ + 1);
        auto &e = map.emplace_back();
        while (inner.next()) {
            if (inner.number_ == 1) key(inner, e);
            else if (inner.number_ == 2) value(inner, e);
            else inner.skip();
        }
    }

private:
    template <class T> static constexpr int wireType() {
        return std::is_same_v<T, double> ? 1 : std::is_same_v<T, float> ? 5 : 0;
    }
    template <class T> T number() {
        if constexpr (std::is_floating_point_v<T>) {
            T v;
            memcpy(&v, take(sizeof(T)), sizeof(T));
            return v;
        } else if constexpr (std::is_same_v<T, bool>) return varint() != 0;
        else return static_cast<T>(varint());
    }
    void expect(int type) {
        if (type_ != type) fail("field number %llu has wire type %d instead of %d", number_, type_, type);
    }
    const uint8_t *take(size_t n) {
        if (n > static_cast<size_t>(end_ - p_)) fail("the model file ends too early");
        const uint8_t *at = p_;
        p_ += n;
        return at;
    }
    Bytes bytes() {
        expect(2);
        uint64_t n = varint();
        if (n > static_cast<uint64_t>(end_ - p_)) fail("the model file ends too early");
        return {take(n), static_cast<size_t>(n)};
    }
    uint64_t varint() {
        uint64_t v = 0;
        for (int shift = 0; shift < 70; shift += 7) {
            uint8_t b = *take(1);
            v |= shift < 64 ? static_cast<uint64_t>(b & 127) << shift : 0;
            if (!(b & 128)) return v;
        }
        fail("the model has an overlong number");
    }
    const uint8_t *p_, *end_;
    uint64_t number_ = 0;
    int type_ = 0, depth_;
};

}  // namespace cm
