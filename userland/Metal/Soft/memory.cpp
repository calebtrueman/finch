// SPDX-License-Identifier: MIT OR Apache-2.0
// What shaders reach on the software Metal device: handles for textures and samplers,
// and the ranges of memory their pointers may go to.
#include "memory.h"
#include <algorithm>
#include <mutex>

namespace {
struct Handle { const void *object; uint32_t kind, generation; };
struct Handles {
    std::shared_mutex lock;
    std::vector<Handle> all{1};          // (index 0 is never given out)
    std::vector<uint32_t> unused;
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
    auto &[handles_lock, handles, free_handles] = table();
    std::unique_lock lock(handles_lock);
    uint32_t i;
    if (free_handles.empty()) {
        i = (uint32_t)handles.size();
        handles.push_back({});
    } else {
        i = free_handles.back();
        free_handles.pop_back();
    }
    handles[i].object = object, handles[i].kind = (uint32_t)kind;
    return (uint64_t)handles[i].generation << 32 | i;
}

void
soft_handle_free(uint64_t handle)
{
    auto &[handles_lock, handles, free_handles] = table();
    std::unique_lock lock(handles_lock);
    uint32_t i = (uint32_t)handle;
    if (!i || i >= handles.size() || handles[i].generation != handle >> 32 || !handles[i].object)
        return;
    handles[i].object = nullptr;
    handles[i].generation++;
    free_handles.push_back(i);
}

const void *
soft_handle_get(uint64_t handle, int kind)
{
    uint32_t i = (uint32_t)handle;
    if (!i)
        return nullptr;
    auto &[handles_lock, handles, free_handles] = table();
    std::shared_lock lock(handles_lock);
    if (i >= handles.size() || handles[i].generation != handle >> 32 || handles[i].kind != (uint32_t)kind)
        return nullptr;
    return handles[i].object;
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

std::vector<SoftRange>
soft_memory_ranges()
{
    auto &[memory_lock, ranges] = memory();
    std::shared_lock lock(memory_lock);
    return ranges;
}
