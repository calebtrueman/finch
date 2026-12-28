// SPDX-License-Identifier: MIT OR Apache-2.0
// What shaders reach on the software Metal device: handles for textures and samplers,
// and the ranges of memory their pointers may go to.
#include "memory.h"
#include <algorithm>
#include <atomic>
#include <mutex>

namespace {
// Shaders look handles up at every sample: that takes no lock. (Blocks never move or go away.)
struct Handle { std::atomic<const void *> object; std::atomic<uint32_t> kind, generation; };
constexpr uint32_t BlockSize = 4096, MostBlocks = 1 << 14;
struct Handles {
    std::mutex lock;
    std::atomic<Handle *> blocks[MostBlocks];
    uint32_t count = 1;                  // (index 0 is never given out)
    std::vector<uint32_t> unused;
    Handle *at(uint32_t i)
    {
        Handle *b = i / BlockSize < MostBlocks ? blocks[i / BlockSize].load(std::memory_order_acquire) : nullptr;
        return b ? b + i % BlockSize : nullptr;
    }
};
struct Memory {
    std::shared_mutex lock;
    std::vector<SoftRange> ranges;       // sorted by start
};
// (made on first use, and never unmade: objects may outlive exit handlers)
Handles &table() { static Handles *t = new Handles; return *t; }
Memory &memory() { static Memory *m = new Memory; return *m; }
}

// A handle is its index and how many times that index was given out before, so that a stale one is nothing.
uint64_t
soft_handle_new(int kind, const void *object)
{
    Handles &t = table();
    std::lock_guard lock(t.lock);
    uint32_t i;
    if (t.unused.empty()) {
        i = t.count;
        if (i / BlockSize >= MostBlocks) return 0;
        if (!t.blocks[i / BlockSize]) t.blocks[i / BlockSize].store(new Handle[BlockSize](), std::memory_order_release);
        t.count++;
    } else {
        i = t.unused.back();
        t.unused.pop_back();
    }
    Handle &h = *t.at(i);
    h.kind = (uint32_t)kind;
    h.object.store(object, std::memory_order_release);
    return (uint64_t)h.generation << 32 | i;
}

void
soft_handle_free(uint64_t handle)
{
    Handles &t = table();
    std::lock_guard lock(t.lock);
    uint32_t i = (uint32_t)handle;
    Handle *h = i ? t.at(i) : nullptr;
    if (!h || h->generation != handle >> 32 || !h->object) return;
    h->object = nullptr;
    h->generation++;
    t.unused.push_back(i);
}

const void *
soft_handle_get(uint64_t handle, int kind)
{
    uint32_t i = (uint32_t)handle;
    Handle *h = i ? table().at(i) : nullptr;
    if (!h) return nullptr;
    const void *object = h->object.load(std::memory_order_acquire);
    return h->generation.load(std::memory_order_acquire) == handle >> 32 && h->kind.load(std::memory_order_relaxed) == (uint32_t)kind ? object : nullptr;
}

void
soft_memory_add(const void *start, size_t length)
{
    auto &[memory_lock, ranges] = memory();
    std::unique_lock lock(memory_lock);
    SoftRange r = {(uint64_t)start, (uint64_t)start + length};
    ranges.insert(std::upper_bound(ranges.begin(), ranges.end(), r, [](auto &a, auto &b) { return a.start < b.start; }), r);
}

void
soft_memory_remove(const void *start)
{
    auto &[memory_lock, ranges] = memory();
    std::unique_lock lock(memory_lock);
    auto r = std::lower_bound(ranges.begin(), ranges.end(), (uint64_t)start, [](auto &a, uint64_t s) { return a.start < s; });
    if (r != ranges.end() && r->start == (uint64_t)start)
        ranges.erase(r);
}

uint64_t
soft_memory_left(uint64_t address)
{
    auto &[memory_lock, ranges] = memory();
    std::shared_lock lock(memory_lock);
    auto r = std::upper_bound(ranges.begin(), ranges.end(), address, [](uint64_t a, auto &b) { return a < b.start; });
    return r != ranges.begin() && address < (--r)->end ? r->end - address : 0;
}

std::vector<SoftRange>
soft_memory_ranges()
{
    auto &[memory_lock, ranges] = memory();
    std::shared_lock lock(memory_lock);
    return ranges;
}
