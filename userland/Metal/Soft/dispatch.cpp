// SPDX-License-Identifier: MIT OR Apache-2.0
// Modules and programs for the Objective-C side, and kernels over grids of threads.
#include "stages.h"
#include <algorithm>
#include <atomic>
#include <cstring>
#include <dispatch/dispatch.h>
#include <unistd.h>

using namespace air;

struct SoftModule { std::shared_ptr<Module> module; };

static const Metadata *meta(const SoftMeta *m) { return (const Metadata *)m; }

static void
say(char *error, size_t size, const char *what)
{
    if (error && size) strlcpy(error, what, size);
}

SoftModule *
soft_module_new(const void *bytes, size_t length, char *error, size_t size)
{
    try {
        return new SoftModule{std::shared_ptr<Module>(read((const uint8_t *)bytes, length))};
    } catch (const std::exception &e) {
        say(error, size, e.what());
        return nullptr;
    }
}
void soft_module_free(SoftModule *m) { delete m; }

const SoftMeta *
soft_module_named(const SoftModule *m, const char *name, unsigned i)
{
    auto at = m->module->named.find(name);
    return at != m->module->named.end() && i < at->second.size() ? (const SoftMeta *)at->second[i] : nullptr;
}
const char *
soft_module_exported(const SoftModule *m, unsigned i)
{
    for (auto &f : m->module->functions)
        if (f->exported && !i--) return f->name.c_str();
    return nullptr;
}
bool
soft_module_asks(const SoftModule *m, const SoftMeta *constant)
{
    const Metadata *first = meta(constant)->at(0);
    const Value *about = first ? first->value : nullptr;
    if (!about) return false;
    for (auto &f : m->module->functions)
        for (auto &b : f->blocks)
            for (auto *v : b.instructions) {
                auto &i = *v->instruction;
                if (i.op != Instruction::Call || !i.operands.back()->function || i.operands.back()->function->name != "air.is_function_constant_defined") continue;
                const Value *a = i.operands[0];
                while (a->kind == Value::Expression && !a->instruction->operands.empty()) a = a->instruction->operands[0];
                if (a->global && a->global == about->global) return true;
            }
    return false;
}
unsigned soft_meta_count(const SoftMeta *m) { return m ? (unsigned)meta(m)->operands.size() : 0; }
const SoftMeta *soft_meta_at(const SoftMeta *m, unsigned i) { return m ? (const SoftMeta *)meta(m)->at(i) : nullptr; }
const char *soft_meta_text(const SoftMeta *m, unsigned i) { return m ? meta(m)->text(i) : ""; }
const char *
soft_meta_function(const SoftMeta *m)
{
    const Metadata *first = m ? meta(m)->at(0) : nullptr;
    const Value *v = first ? first->value : nullptr;
    while (v && v->kind == Value::Expression && !v->instruction->operands.empty()) v = v->instruction->operands[0];
    return v && v->function ? v->function->name.c_str() : "";
}
int64_t soft_meta_number(const SoftMeta *m, unsigned i) { return m ? meta(m)->number(i) : 0; }

// The kinds of parameters each stage may have.
static const char *const resources[] = {"air.buffer", "air.indirect_buffer", "air.texture", "air.sampler", "air.visible_function_table"};

SoftProgram *
soft_program_new(SoftModule *m, const SoftMeta *function, SoftConstant constant, void *context, SoftLinks *links, char *error, size_t size)
{
    try {
        const Metadata *node = meta(function);
        const Value *f = node && node->at(0) ? node->at(0)->value : nullptr;
        if (!f || f->kind != Value::FunctionRef || f->function->declared) throw Error("the function has no body");
        FunctionConstants constants = [&](const char *name, uint32_t index) {
            FunctionConstant c;
            c.defined = constant && constant(context, name, index, c.bytes);
            return c;
        };
        Modules libraries;
        for (unsigned i = 0; links && i < links->count; i++) libraries.push_back(links->modules[i]->module);
        auto p = std::make_unique<SoftProgram>();
        std::vector<Callable> callables;
        for (unsigned i = 0; links && i < links->callable_count; i++) {
            const SoftCallable &c = links->callables[i];
            const Metadata *n = meta(c.function);
            const Value *v = n && n->at(0) ? n->at(0)->value : nullptr;
            if (!v || v->kind != Value::FunctionRef || v->function->declared) throw Error("a linked function has no body");
            callables.push_back({c.module->module, v->function, c.name, [&c](const char *name, uint32_t index) {
                FunctionConstant k;
                k.defined = c.constant && c.constant(c.context, name, index, k.bytes);
                return k;
            }});
        }
        p->program = compile(m->module, f->function, node, constants, libraries, callables, links && links->depth ? links->depth : 1);
        for (const Argument &a : p->program->arguments) {
            if (!a.node) continue;
            bool known = std::any_of(std::begin(resources), std::end(resources), [&](const char *r) { return !strcmp(a.kind, r); });
            if (known ? a.location + std::max(a.count, 1u) > (strstr(a.kind, "buffer") || strstr(a.kind, "table") ? 31u : strcmp(a.kind, "air.sampler") ? 128u : 16u) : !knownInput(a.kind) && !drawingInput(a.kind) && strcmp(a.kind, "air.stage_in"))
                throw Error(std::string("parameters of the kind ") + a.kind + " aren't supported");
        }
        return p.release();
    } catch (const std::exception &e) {
        if (links) links->undefined = dynamic_cast<const Undefined *>(&e), links->not_loaded = dynamic_cast<const NotLoaded *>(&e);
        say(error, size, e.what());
        return nullptr;
    }
}

bool
soft_program_check_stage_in(const SoftProgram *p, const SoftStageIn *in, char *error, size_t size)
{
    for (const Argument &a : p->program->arguments) {
        if (!a.node || strcmp(a.kind, "air.stage_in") || says(a.node, "air.arg_unused")) continue;
        if (in && a.location < 31 && in->attributes[a.location].format) continue;
        say(error, size, in ? ("Vertex attribute " + std::to_string(a.location) + " is not defined in the vertex descriptor.").c_str()
                            : "Function requires stage_in attributes but no descriptor was set.");
        return false;
    }
    return true;
}
void soft_program_free(SoftProgram *p) { delete p; }
bool soft_program_has_argument(const SoftProgram *p, unsigned i) { return i < p->program->arguments.size() && p->program->arguments[i].node; }
unsigned soft_program_threadgroup_bytes(const SoftProgram *p) { return p->program->threadgroup; }
unsigned soft_program_max_threads(const SoftProgram *p) { return p->program->maxThreads; }

namespace air {

// What a thread is told of itself, in a kernel.
static const char *const kernelInputs[] = {
    "air.thread_position_in_grid", "air.thread_position_in_threadgroup", "air.thread_index_in_threadgroup", "air.threadgroup_position_in_grid",
    "air.thread_index_in_simdgroup", "air.thread_index_in_quadgroup", "air.simdgroup_index_in_threadgroup", "air.quadgroup_index_in_threadgroup",
    "air.threads_per_grid", "air.threadgroups_per_grid", "air.threads_per_threadgroup", "air.dispatch_threads_per_threadgroup",
    "air.simdgroups_per_threadgroup", "air.dispatch_simdgroups_per_threadgroup", "air.quadgroups_per_threadgroup",
    "air.dispatch_quadgroups_per_threadgroup", "air.threads_per_simdgroup", "air.thread_execution_width", "air.grid_origin", "air.grid_size"};
enum { PositionInGrid, PositionInGroup, IndexInGroup, GroupPosition, IndexInWave, IndexInQuad, WaveIndex, QuadIndex, FirstUniform };

int
kernelInput(const char *kind)
{
    for (size_t i = 0; i < std::size(kernelInputs); i++)
        if (!strcmp(kind, kernelInputs[i])) return (int)i;
    return -1;
}
bool knownInput(const char *kind) { return kernelInput(kind) >= 0; }

FlushDenormals::FlushDenormals()
{
    __asm__("mrs %0, fpcr" : "=r"(before));
    uint64_t now = before | 1 << 24;
    __asm__("msr fpcr, %0" : : "r"(now));
}
FlushDenormals::~FlushDenormals() { __asm__("msr fpcr, %0" : : "r"(before)); }

void
splat(Wave &w, const Argument &a, uint32_t component, uint64_t v)
{
    uint32_t size = elementSizes[a.element];
    uint8_t *to = w.regs + a.reg + component * Lanes * size;
    for (uint32_t l = 0; l < Lanes; l++) memcpy(to + l * size, &v, size);
}

// Buffers, textures and samplers: the same for every thread.
void
bind(Wave &w, const SoftArguments &from, const uint64_t *threadgroupOffsets)
{
    for (const Argument &a : w.program->arguments) {
        if (!a.node) continue;
        uint64_t v;
        if (!strcmp(a.kind, "air.buffer") || !strcmp(a.kind, "air.indirect_buffer") || !strcmp(a.kind, "air.visible_function_table"))
            v = a.space == 3 && threadgroupOffsets ? (uint64_t)w.threadgroup + threadgroupOffsets[a.location] : from.buffers[a.location];
        // (an array of them is an address of the first)
        else if (!strcmp(a.kind, "air.texture")) v = a.array ? (uint64_t)&from.textures[a.location] : from.textures[a.location];
        else if (!strcmp(a.kind, "air.sampler")) v = a.array ? (uint64_t)&from.samplers[a.location] : from.samplers[a.location];
        else continue;
        splat(w, a, 0, v);
    }
}

static thread_local SoftRun *current;
SoftRun *Shared::running() { return current; }

void
inParallel(size_t count, const std::function<void(const std::function<bool(size_t &)> &)> &work)
{
    size_t cpus = (size_t)std::max(sysconf(_SC_NPROCESSORS_ONLN), 1l), workers = std::min(count, cpus);
    // (some at a time, but few enough that no CPU is left with a lot when the others are done)
    size_t step = std::max<size_t>(count / (workers ? workers * 8 : 1), 1);
    std::atomic<size_t> next{0}, *shared = &next;
    auto *run = &work;
    SoftRun *under = current;
    auto body = ^(size_t) {
      SoftRun *was = current;
      current = under;
      size_t at = 0, end = 0;
      FlushDenormals flush;
      (*run)([&](size_t &i) {
          if (at == end) {
              at = shared->fetch_add(step);
              end = std::min(at + step, count);
              if (at >= count) return at = end = 0, false;
          }
          i = at++;
          return true;
      });
      current = was;
    };
    if (workers <= 1) { if (count) body(0); return; }
    dispatch_apply(workers, under && under->threads ? (dispatch_queue_t)under->threads : DISPATCH_APPLY_AUTO, body);
}

}  // namespace air

void soft_run_in(SoftRun *run) { air::current = run; }
bool
soft_run_over(SoftRun *run)
{
    if (__atomic_load_n(&run->over, __ATOMIC_RELAXED)) return true;
    if (!run->until || clock_gettime_nsec_np(CLOCK_UPTIME_RAW) < run->until) return false;
    __atomic_store_n(&run->over, true, __ATOMIC_RELAXED);
    return true;
}

// The attributes of a wave's threads, which are at these places in the grid.
static void
stageIn(Wave &w, const SoftArguments &from, const SoftGrid &grid, std::vector<RangeCache> &caches, uint32_t lanes, const uint32_t (*at)[3])
{
    const SoftStageIn &in = *grid.stage_in;
    for (const Argument &a : w.program->arguments) {
        if (!a.node || strcmp(a.kind, "air.stage_in") || a.location >= 31 || !in.attributes[a.location].format) continue;
        const SoftAttribute &attribute = in.attributes[a.location];
        const SoftLayout &layout = in.layouts[attribute.buffer];
        uint64_t base = from.buffers[attribute.buffer], stride = from.strides[attribute.buffer] == ~0u ? layout.stride : from.strides[attribute.buffer];
        enum { AtX = 5, AtY, AtXIndexed, AtYIndexed };       // (MTLStepFunction)
        for (uint32_t l = 0; l < lanes; l++) {
            uint32_t axis = layout.step == AtY || layout.step == AtYIndexed, which = layout.step < AtX ? 0 : at[l][axis];
            if (layout.step >= AtXIndexed) {
                uint64_t place = from.buffers[in.index_buffer] + (uint64_t)which * in.index_bytes;
                which = 0;
                if (from.buffers[in.index_buffer] && w.find(caches[31], place, place + in.index_bytes)) memcpy(&which, (const void *)place, in.index_bytes);
            }
            if (layout.step >= AtX) which += grid.origin[axis];
            fetch(w, caches[a.location], a, l, attribute.format, base + attribute.offset + which * stride, base);
        }
    }
}

bool
soft_dispatch(const SoftProgram *program, const SoftArguments *arguments, const SoftGrid *grid)
{
    const Program &p = *program->program;
    uint32_t groups[3];
    size_t count = 1, size = 1;
    for (int i = 0; i < 3; i++) {
        if (!grid->threads[i] || !grid->group[i]) return true;
        groups[i] = (grid->threads[i] + grid->group[i] - 1) / grid->group[i];
        count *= groups[i], size *= grid->group[i];
    }
    Shared shared(&p);
    shared.arguments = {(uint64_t)arguments, (uint64_t)(arguments + 1)};
    uint64_t offsets[31], bytes = (p.threadgroup + 15) & ~15u;
    for (int i = 0; i < 31; i++) offsets[i] = bytes, bytes += (arguments->threadgroup[i] + 15) & ~15u;

    // What the function asks about its threads.
    std::vector<std::pair<const Argument *, int>> own, same;
    for (const Argument &a : p.arguments) {
        int k = a.node ? kernelInput(a.kind) : -1;
        if (k >= 0) (k >= FirstUniform ? same : own).push_back({&a, k});
    }

    inParallel(count, [&](const std::function<bool(size_t &)> &next) {
        std::vector<uint64_t> memory(bytes / 8 + 2);
        std::vector<RangeCache> caches(32, RangeCache{1, 0});
        std::vector<Wave> waves(p.barriers ? (size + Lanes - 1) / Lanes : 1);
        for (Wave &w : waves) {
            w.threadgroup = (uint8_t *)(((uintptr_t)memory.data() + 15) & ~(uintptr_t)15), w.threadgroupSize = bytes;
            w.prepare(&shared);
            bind(w, *arguments, offsets);
        }
        uint32_t lastThreads[3] = {0, 0, 0};
        size_t g;
        while (!shared.ended() && next(g)) {
            uint32_t at[3] = {(uint32_t)(g % groups[0]), (uint32_t)(g / groups[0] % groups[1]), (uint32_t)(g / groups[0] / groups[1])}, here[3];
            for (int i = 0; i < 3; i++) here[i] = std::min(grid->group[i], grid->threads[i] - at[i] * grid->group[i]);
            uint32_t threads = here[0] * here[1] * here[2], waveCount = (threads + Lanes - 1) / Lanes, planned = (uint32_t)size;
            if (memcmp(here, lastThreads, sizeof here)) {
                memcpy(lastThreads, here, sizeof here);
                uint32_t uniform[12][3] = {
                    {grid->threads[0], grid->threads[1], grid->threads[2]}, {groups[0], groups[1], groups[2]}, {here[0], here[1], here[2]},
                    {grid->group[0], grid->group[1], grid->group[2]}, {waveCount}, {(planned + Lanes - 1) / Lanes}, {(threads + 3) / 4}, {(planned + 3) / 4},
                    {Lanes}, {Lanes}, {grid->origin[0], grid->origin[1], grid->origin[2]}, {grid->size[0], grid->size[1], grid->size[2]}};
                for (Wave &w : waves)
                    for (auto &[a, k] : same)
                        for (uint32_t c = 0; c < a->components && c < 3; c++) splat(w, *a, c, uniform[k - FirstUniform][c]);
            }
            auto start = [&](Wave &w, uint32_t wave) {
                uint32_t first = wave * Lanes, lanes = std::min(threads - first, Lanes);
                uint32_t in[3][Lanes], place[3] = {first % here[0], first / here[0] % here[1], first / here[0] / here[1]};
                for (uint32_t l = 0; l < Lanes; l++) {
                    for (int c = 0; c < 3; c++) in[c][l] = place[c];
                    if (++place[0] == here[0] && (place[0] = 0, ++place[1]) == here[1]) place[1] = 0, place[2]++;
                }
                for (auto &[which, k] : own) {
                    const Argument &a = *which;
                    for (uint32_t c = 0; c < a.components && c < 3; c++) {
                        uint32_t v[Lanes];
                        for (uint32_t l = 0; l < Lanes; l++) {
                            uint32_t i = first + l;
                            switch (k) {
                            case PositionInGrid: v[l] = at[c] * grid->group[c] + in[c][l]; break;
                            case PositionInGroup: v[l] = in[c][l]; break;
                            case IndexInGroup: v[l] = i; break;
                            case GroupPosition: v[l] = at[c]; break;
                            case IndexInWave: v[l] = l; break;
                            case IndexInQuad: v[l] = l % 4; break;
                            case WaveIndex: v[l] = wave; break;
                            default: v[l] = i / 4; break;
                            }
                        }
                        if (a.element == I32) memcpy(w.reg<uint32_t>(a.reg) + c * Lanes, v, sizeof v);
                        else for (uint32_t l = 0; l < Lanes; l++) w.reg<uint16_t>(a.reg)[c * Lanes + l] = (uint16_t)v[l];
                    }
                }
                if (grid->stage_in) {
                    uint32_t places[Lanes][3];
                    for (uint32_t l = 0; l < lanes; l++)
                        for (int c = 0; c < 3; c++) places[l][c] = at[c] * grid->group[c] + in[c][l];
                    stageIn(w, *arguments, *grid, caches, lanes, places);
                }
                w.begin(lanes == Lanes ? AllLanes : (1u << lanes) - 1);
            };
            if (!p.barriers) {
                for (uint32_t i = 0; i < waveCount && !shared.ended(); i++) start(waves[0], i), waves[0].run();
                continue;
            }
            for (uint32_t i = 0; i < waveCount; i++) start(waves[i], i);
            for (bool more = true; more;) {
                more = false;
                for (uint32_t i = 0; i < waveCount; i++) more |= !waves[i].run();
            }
        }
    });
    return !shared.stopped;
}
