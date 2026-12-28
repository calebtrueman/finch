// SPDX-License-Identifier: MIT OR Apache-2.0
// Tessellation: where a patch's vertices are and which make up its triangles, by its factors. The M4's agree to the last bit with
// Direct3D 11's reference (mesa/tessellator.h). The scale it multiplies factors by is a half; what comes of it isn't.
#include "tessellate.h"
#include "mesa/tessellator.h"
#include <algorithm>
#include <cstring>

namespace air {

struct Tessellator::Reference { tessellator::CHWTessellator it; };

Tessellator::Tessellator(const SoftPipelineInfo &info, float scale) : info(info), scale(info.scales_factors ? (float)(__fp16)scale : 1), reference(new Reference)
{
    using namespace tessellator;
    static const PIPE_TESSELLATOR_PARTITIONING ways[] = {PIPE_TESSELLATOR_PARTITIONING_POW2, PIPE_TESSELLATOR_PARTITIONING_INTEGER,
                                                         PIPE_TESSELLATOR_PARTITIONING_FRACTIONAL_ODD, PIPE_TESSELLATOR_PARTITIONING_FRACTIONAL_EVEN};
    reference->it.Init(ways[info.partition & 3]);
}
Tessellator::~Tessellator() = default;

const Tessellated &
Tessellator::patch(const uint8_t *factors)
{
    std::array<uint16_t, 6> key = {};
    size_t count = factorBytes(info) / 2;
    memcpy(key.data(), factors, count * 2);
    auto [at, fresh] = done.try_emplace(key);
    Tessellated &to = at->second;
    if (!fresh) return to;

    float f[6] = {}, most = info.max_factor;
    if (info.partition == 2 && !(info.max_factor & 1)) most--;                 // (fractional odd ones stop at an odd one)
    for (size_t i = 0; i < count; i++) {
        __fp16 half;
        memcpy(&half, &key[i], 2);
        f[i] = (float)half * scale;
        if (f[i] > most) f[i] = most;
        if (info.partition == 0 && f[i] > 0) f[i] = exp2f(ceilf(log2f(std::max(f[i], 1.f))));
    }
    auto &t = reference->it;
    if (info.patch == 2) t.TessellateQuadDomain(f[0], f[1], f[2], f[3], f[4], f[5]);
    else t.TessellateTriDomain(f[0], f[1], f[2], f[3]);
    for (int i = 0; i < t.GetPointCount(); i++) to.places.push_back({t.GetPoints()[i].u, t.GetPoints()[i].v});
    int triangles = t.GetIndexCount() / 3, *order = t.GetOrder();
    std::vector<int> sorted((size_t)triangles);
    for (int i = 0; i < triangles; i++) sorted[(size_t)i] = i;
    std::stable_sort(sorted.begin(), sorted.end(), [&](int a, int b) { return order[a] < order[b]; });
    std::fill(order, order + triangles, 0);
    for (int i : sorted) {
        const int *v = t.GetIndices() + i * 3;
        bool turned = info.output_winding == 0;
        to.triangles.push_back({(uint32_t)v[0], (uint32_t)v[turned ? 2 : 1], (uint32_t)v[turned ? 1 : 2]});
    }
    return to;
}

}  // namespace air
