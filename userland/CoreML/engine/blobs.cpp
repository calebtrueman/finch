// SPDX-License-Identifier: MIT OR Apache-2.0
// Weight files: a 64-byte header, then for each constant a 64-byte record (a mark, its type,
// size and where its data starts) that the model gives the offset of.
#include "mil.h"
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

namespace cm::mil {

Bytes mapFile(const std::string &path, std::shared_ptr<const void> &owner) {
    int fd = open(path.c_str(), O_RDONLY | O_CLOEXEC);
    if (fd < 0) fail("%s can't be opened: %s", path.c_str(), strerror(errno));
    struct stat st;
    if (fstat(fd, &st) || !S_ISREG(st.st_mode)) {
        close(fd);
        fail("%s is not a file", path.c_str());
    }
    auto n = static_cast<size_t>(st.st_size);
    if (n == 0) {
        close(fd);
        return {};
    }
    // (private: a file that is written to later doesn't change what was checked, once read)
    void *p = mmap(nullptr, n, PROT_READ, MAP_PRIVATE, fd, 0);
    close(fd);
    if (p == MAP_FAILED) fail("%s can't be mapped: %s", path.c_str(), strerror(errno));
    owner = std::shared_ptr<const void>(p, [n](const void *q) { munmap(const_cast<void *>(q), n); });
    return {static_cast<const uint8_t *>(p), n};
}

void Blobs::add(const std::string &path, Bytes bytes, std::shared_ptr<const void> owner) {
    files_[path] = {bytes, std::move(owner)};
}

const Blobs::File &Blobs::file(const std::string &path) {
    auto found = files_.find(path);
    if (found != files_.end()) return found->second;
    static const std::string prefix = "@model_path/";
    if (path.compare(0, prefix.size(), prefix) != 0 || folder_.empty()) fail("the weights %s can't be found", path.c_str());
    std::string rest = path.substr(prefix.size());
    // A model names files inside itself only.
    if (rest.find('\0') != std::string::npos || rest.empty() || rest[0] == '/') fail("the weights' path is bad");
    for (size_t at = 0; at <= rest.size();) {
        size_t end = std::min(rest.find('/', at), rest.size());
        if (rest.compare(at, end - at, "..") == 0) fail("the weights %s are outside of the model", path.c_str());
        at = end + 1;
    }
    File f;
    f.bytes = mapFile(folder_ + "/" + rest, f.owner);
    return files_[path] = f;
}

Tensor unpack(DT into, int bits, const Shape &shape, const uint8_t *p, size_t bytes) {
    Tensor t(into, shape);
    if ((static_cast<uint64_t>(t.count()) * static_cast<uint64_t>(bits) + 7) / 8 > bytes)
        fail("a constant's data is shorter than its shape");
    auto *q = static_cast<uint8_t *>(t.raw());
    unsigned mask = (1u << bits) - 1;
    for (int64_t i = 0; i < t.count(); i++) {
        uint64_t at = static_cast<uint64_t>(i) * static_cast<uint64_t>(bits);
        unsigned v = p[at / 8] >> (at % 8);
        if (at % 8 + static_cast<unsigned>(bits) > 8) v |= static_cast<unsigned>(p[at / 8 + 1]) << (8 - at % 8);
        v &= mask;
        if (into == DT::I8 && v >> (bits - 1)) v |= ~mask;
        q[i] = static_cast<uint8_t>(v);
    }
    return t;
}

Tensor Blobs::load(const Type &type, const std::string &path, uint64_t offset) {
    const File &f = file(path);
    struct Record {
        uint32_t mark, kind;
        uint64_t size, offset;
    } r;
    if (offset > f.bytes.n || f.bytes.n - offset < 64) fail("a constant's record is outside of the weight file");
    memcpy(&r, f.bytes.p + offset, sizeof r);
    if (r.mark != 0xDEADBEEF) fail("the weight file has no constant at offset %llu", offset);
    if (r.offset > f.bytes.n || f.bytes.n - r.offset < r.size) fail("a constant's data is outside of the weight file");
    static const struct { DT dt; int bits; } kinds[] = {
        {DT::Invalid, 0}, {DT::F16, 0}, {DT::F32, 0}, {DT::U8, 0}, {DT::I8, 0}, {DT::Invalid, 0}, {DT::I16, 0},
        {DT::U16, 0}, {DT::I8, 4}, {DT::U8, 1}, {DT::U8, 2}, {DT::U8, 4}, {DT::U8, 3}, {DT::U8, 6}, {DT::I32, 0},
        {DT::U32, 0}};
    DT stored = r.kind < std::size(kinds) ? kinds[r.kind].dt : DT::Invalid;
    int bits = r.kind < std::size(kinds) ? kinds[r.kind].bits : 0;
    if (type.kind != Type::Tensor || stored == DT::Invalid) fail("the weight file has a constant of an unknown type");
    if (stored != type.dt || bits != type.bits) fail("a constant's type isn't the one in the weight file");
    for (int64_t d : type.shape) if (d < 0) fail("a constant's shape is not fixed");
    const uint8_t *p = f.bytes.p + r.offset;
    if (bits) return unpack(stored, bits, type.shape, p, r.size);
    return Tensor::view(stored, type.shape, p, r.size, f.owner);
}

}  // namespace cm::mil
