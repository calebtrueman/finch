// SPDX-License-Identifier: MIT OR Apache-2.0
// What running kernels, vertex functions and fragment functions have in common.
#pragma once
#include "program.h"

struct SoftProgram { std::unique_ptr<air::Program> program; };

namespace air {

bool knownInput(const char *kind);
bool drawingInput(const char *kind);                         // (draw.cpp)
// The same number for all threads, in one component of a parameter.
void splat(Wave &w, const Argument &a, uint32_t component, uint64_t v);
// A thread's attribute, from an address or, when nothing can be read there, as if there were zeroes. (draw.cpp)
void fetch(Wave &w, RangeCache &c, const Argument &a, uint32_t lane, uint8_t format, uint64_t place, bool there);
bool says(const Metadata *m, const char *what);
void bind(Wave &w, const SoftArguments &from, const uint64_t *threadgroupOffsets);

// GPUs take numbers too small to have all their digits for 0. While one of these is there, so does this thread.
struct FlushDenormals {
    uint64_t before;
    FlushDenormals();
    ~FlushDenormals();
};

// Runs work on as many CPUs as there are; it's given a function that answers which part to do next, until there's none.
void inParallel(size_t count, const std::function<void(const std::function<bool(size_t &)> &)> &work);

}  // namespace air
