// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "exec.h"

namespace cm::mil {
// The operations, by file
extern const std::vector<OpInfo> mathOps, shapeOps, networkOps, constantOps, layerOps;

// The sizes that a slice's begin, end, strides and masks come to
struct Slice { Shape begin, step, size, squeezed; };
Slice sliceOf(Ctx &c, const Shape &shape);
// The dimensions that an axes parameter names, sorted
std::vector<int64_t> axesOf(const std::vector<int64_t> &axes, size_t rank);
}
