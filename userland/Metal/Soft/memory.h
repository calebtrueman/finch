// SPDX-License-Identifier: MIT OR Apache-2.0
// The ranges of memory shaders may reach, as they are when a dispatch or a draw starts.
#pragma once
#include "soft.h"
#include <shared_mutex>
#include <vector>

struct SoftRange { uint64_t start, end; };
std::vector<SoftRange> soft_memory_ranges();
