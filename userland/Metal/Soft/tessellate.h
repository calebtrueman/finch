// SPDX-License-Identifier: MIT OR Apache-2.0
// What patches become (tessellate.cpp).
#pragma once
#include "soft.h"
#include <array>
#include <map>
#include <memory>
#include <vector>

namespace air {

struct Tessellated {
    struct Place { float u, v; };
    std::vector<Place> places;
    std::vector<std::array<uint32_t, 3>> triangles;
};

// The bytes of a patch's factors.
inline size_t factorBytes(const SoftPipelineInfo &info) { return info.patch == 2 ? 12 : 8; }

class Tessellator {
public:
    Tessellator(const SoftPipelineInfo &info, float scale);
    ~Tessellator();
    // By factors as they lie in memory. (Kept: many patches have the same.)
    const Tessellated &patch(const uint8_t *factors);
private:
    struct Reference;
    const SoftPipelineInfo &info;
    float scale;
    std::unique_ptr<Reference> reference;
    std::map<std::array<uint16_t, 6>, Tessellated> done;
};

}  // namespace air
