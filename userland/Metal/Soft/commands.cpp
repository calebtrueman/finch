// SPDX-License-Identifier: MIT OR Apache-2.0
// Commands encoded ahead (MTLIndirectCommandBuffer): what a shader does to them. The CPU's side is ../MTLSoftIndirect.m.
#include "program.h"
#include <cstring>
#include <string>

extern "C" void
soft_command_reset(const SoftCommands *c, uint64_t i)
{
    if (i < c->count) memset(soft_command(c, i), 0, c->stride);
}

extern "C" void
soft_command_copy(const SoftCommands *from, uint64_t i, const SoftCommands *to, uint64_t j)
{
    if (i >= from->count || j >= to->count || (from == to && i == j)) return;
    SoftCommand *a = soft_command(from, i), *b = soft_command(to, j);
    soft_command_reset(to, j);
    *b = *a;
    for (uint32_t k = 0; k < from->buffers && k < to->buffers; k++) soft_command_buffers(b)[k] = soft_command_buffers(a)[k];
    for (uint32_t k = 0; k < from->fragments && k < to->fragments; k++) soft_command_buffers(b)[to->buffers + k] = soft_command_buffers(a)[from->buffers + k];
    for (uint32_t k = 0; k < from->threadgroups && k < to->threadgroups; k++) soft_command_threadgroups(to, b)[k] = soft_command_threadgroups(from, a)[k];
}

namespace air {
namespace {

enum Verb : int64_t { Size, Reset, Copy, Pipeline, VertexBuffer, FragmentBuffer, KernelBuffer, Threadgroup, Draw, DrawIndexed, DrawPatches, DrawIndexedPatches,
                      Groups, Threads, Region, Nothing };
const struct { const char *name; Verb verb; size_t operands; } verbs[] = {
    {"get_size_command_buffer", Size, 1},
    {"reset_render_command", Reset, 2}, {"reset_compute_command", Reset, 2}, {"copy_render_command", Copy, 4}, {"copy_compute_command", Copy, 4},
    {"set_pipeline_state_render_command", Pipeline, 3}, {"set_pipeline_state_compute_command", Pipeline, 3},
    {"set_vertex_buffer_render_command", VertexBuffer, 5}, {"set_fragment_buffer_render_command", FragmentBuffer, 4},
    {"set_kernel_buffer_compute_command", KernelBuffer, 5}, {"set_threadgroup_memory_length_compute_command", Threadgroup, 4},
    {"draw_primitives_render_command", Draw, 7}, {"draw_indexed_primitives_render_command", DrawIndexed, 8},
    {"draw_patches_render_command", DrawPatches, 11}, {"draw_indexed_patches_render_command", DrawIndexedPatches, 12},
    {"concurrent_dispatch_threadgroups_compute_command", Groups, 4}, {"concurrent_dispatch_threads_compute_command", Threads, 4},
    {"set_stage_in_region_compute_command", Region, 4},
    // (commands run one after another)
    {"set_barrier_render_command", Nothing, 2}, {"clear_barrier_render_command", Nothing, 2},
    {"set_barrier_compute_command", Nothing, 2}, {"clear_barrier_compute_command", Nothing, 2}};
// (How to draw, as set_cull_mode says it, isn't there: nor is it on the M4.)

const SoftCommands *commands(uint64_t handle) { return (const SoftCommands *)soft_handle_get(handle, SOFT_HANDLE_COMMANDS); }

void
encode(Wave &w, const Instr &i)
{
    const uint32_t *list = &w.program->lists[i.aux];
    for (uint32_t left = i.imm == Size ? w.mask : w.writers(); left; left &= left - 1) {
        uint32_t l = (uint32_t)__builtin_ctz(left);
        auto word = [&](int k, uint32_t component = 0) { return ((const uint32_t *)(w.regs + list[k]))[component * Lanes + l]; };
        auto wide = [&](int k) { return ((const uint64_t *)(w.regs + list[k]))[l]; };
        const SoftCommands *all = commands(wide(0));
        if (i.imm == Size) { w.reg<uint32_t>(i.dst)[l] = all ? all->count : 0; continue; }
        uint32_t which = word(1);
        if (!all || which >= all->count) continue;
        SoftCommand *c = soft_command(all, which);
        switch ((Verb)i.imm) {
        case Reset: soft_command_reset(all, which); break;
        case Copy: if (auto *from = commands(wide(2))) soft_command_copy(from, word(3), all, which); break;
        case Pipeline: c->pipeline = wide(2); break;
        case VertexBuffer: case KernelBuffer:
            if (word(4) < all->buffers) soft_command_buffers(c)[word(4)] = {wide(2), wide(3) == ~0ull ? ~0u : (uint32_t)wide(3)};
            break;
        case FragmentBuffer: if (word(3) < all->fragments) soft_command_buffers(c)[all->buffers + word(3)] = {wide(2), ~0u}; break;
        case Threadgroup: if (word(3) < all->threadgroups) soft_command_threadgroups(all, c)[word(3)] = word(2); break;
        case Draw:
            c->kind = SOFT_COMMAND_DRAW, c->primitive = (uint8_t)word(2), c->start = word(3), c->count = word(4), c->instances = word(5), c->base_instance = word(6);
            break;
        case DrawIndexed:
            c->kind = SOFT_COMMAND_DRAW_INDEXED, c->primitive = (uint8_t)word(2), c->count = word(3), c->indices = wide(4), c->index_bytes = (uint8_t)i.imm2;
            c->instances = word(5), c->base_vertex = (int32_t)word(6), c->base_instance = word(7);
            break;
        case DrawPatches: case DrawIndexedPatches: {
            int k = i.imm == DrawIndexedPatches;             // (one more, the control points' indices)
            c->kind = k ? SOFT_COMMAND_DRAW_INDEXED_PATCHES : SOFT_COMMAND_DRAW_PATCHES, c->points = word(2), c->start = word(3), c->count = word(4), c->patch_indices = wide(5);
            c->indices = k ? wide(6) : 0, c->instances = word(6 + k), c->base_instance = word(7 + k), c->factors = wide(8 + k), c->factor_stride = word(9 + k);
            uint32_t scale = word(10 + k);
            memcpy(&c->factor_scale, &scale, 4);
            break;
        }
        case Groups: case Threads:
            c->kind = i.imm == Groups ? SOFT_COMMAND_THREADGROUPS : SOFT_COMMAND_THREADS;
            for (uint32_t k = 0; k < 3; k++) c->grid[k] = word(2, k), c->group[k] = word(3, k);
            break;
        case Region: for (uint32_t k = 0; k < 3; k++) c->region[k] = word(2, k), c->region[3 + k] = word(3, k); break;
        default: break;
        }
    }
}

}  // namespace

Handler
commandHandler(const std::string &name, size_t operands, int64_t &verb)
{
    for (auto &v : verbs)
        if (name == v.name && operands == v.operands) return verb = v.verb, encode;
    return nullptr;
}

}  // namespace air
