// SPDX-License-Identifier: MIT OR Apache-2.0
// Drawing: vertices through their function, 32 at a time; primitives clipped, set up and
// shared out to tiles of the target; in each tile, on whichever CPU takes it, primitives in
// their order become quads of pixels, quads go through the fragment function 8 at a time, and what
// comes out is tested, blended and stored.
#include "stages.h"
#include "tessellate.h"
#include "texels.h"
#include <algorithm>
#include <arm_neon.h>
#include <atomic>
#include <memory>
#include <optional>
#include <cmath>
#include <cstring>
#include <set>
#include <unordered_map>

using namespace air;

namespace {

// --- a pipeline ---

// A vertex as its function leaves it: words of 32 bits.
enum { AtPosition = 0, AtSize = 4, AtLayer = 5, AtViewport = 6, AtClip = 8, AtVaryings = 16 };

struct Varying { const Output *from; uint32_t at; };

struct Input {
    enum Kind { Value, Position, FrontFacing, PointCoord, SampleID, SampleMask, PrimitiveID, Barycentric, Target, Layer, Viewport, Lane, LaneInQuad, LaneCount, Zero } kind;
    enum Way { Perspective, Straight, Flat } way = Perspective;
    enum Place { Center, Centroid, Sample } place = Center;
    const Argument *to = nullptr;
    uint32_t at = 0, target = 0;
    bool pull = false;                                       // the function asks for it, where it wants
};

const struct { const char *name; Input::Kind kind; } inputNames[] = {
    {"air.fragment_input", Input::Value}, {"air.position", Input::Position}, {"air.front_facing", Input::FrontFacing}, {"air.point_coord", Input::PointCoord},
    {"air.sample_id", Input::SampleID}, {"air.sample_mask_in", Input::SampleMask}, {"air.primitive_id", Input::PrimitiveID},
    {"air.barycentric_coord", Input::Barycentric}, {"air.render_target", Input::Target}, {"air.render_target_array_index", Input::Layer},
    {"air.viewport_array_index", Input::Viewport}, {"air.amplification_id", Input::Zero},
    {"air.thread_index_in_simdgroup", Input::Lane}, {"air.thread_index_in_quadgroup", Input::LaneInQuad}, {"air.threads_per_simdgroup", Input::LaneCount},
    {"air.thread_execution_width", Input::LaneCount}};
const char *const vertexNames[] = {"air.vertex_id", "air.instance_id", "air.base_vertex", "air.base_instance", "air.vertex_input", "air.amplification_id", "air.amplification_count",
    "air.patch_id", "air.position_in_patch", "air.patch_input", "air.patch_control_point_input"};
enum VertexInput { VertexID, InstanceID, BaseVertex, BaseInstance, Attribute, AmplificationID, AmplificationCount, PatchID, PlaceInPatch, PatchAttribute, ControlPoints };

// What isn't given by the stage but set by the app.
bool
isBound(const char *kind)
{
    return !strcmp(kind, "air.buffer") || !strcmp(kind, "air.indirect_buffer") || !strcmp(kind, "air.texture") || !strcmp(kind, "air.sampler") || !strcmp(kind, "air.visible_function_table");
}

// What follows a word there.
std::string
after(const Metadata *m, const char *word)
{
    for (size_t i = 0; i + 1 < m->operands.size(); i++)
        if (!strcmp(m->text(i), word)) return m->text(i + 1);
    return "";
}

// Where an argument's kind is said: after a function constant, if it has one.
size_t
kindAt(const Metadata *m, const char *kind)
{
    size_t at = 1;
    while (strcmp(m->text(at), kind)) at++;
    return at;
}

}  // namespace

bool
air::says(const Metadata *m, const char *what)
{
    for (size_t i = 0; i < m->operands.size(); i++)
        if (!strcmp(m->text(i), what)) return true;
    return false;
}

bool
air::drawingInput(const char *kind)
{
    for (auto &n : inputNames) if (!strcmp(kind, n.name)) return true;
    for (auto *n : vertexNames) if (!strcmp(kind, n)) return true;
    return false;
}

// Whether anything a function is given is said to be in a raster order group, also in argument buffers.
static bool
ordered(const Metadata *m, std::set<const Metadata *> &seen)
{
    if (!m || m->kind != Metadata::Node || !seen.insert(m).second) return false;
    if (air::says(m, "air.raster_order_group")) return true;
    for (auto *o : m->operands) if (ordered(o, seen)) return true;
    return false;
}

struct SoftPipeline {
    SoftPipelineInfo info;
    const Program *vertex, *fragment = nullptr;
    const Output *position = nullptr, *size = nullptr, *clip = nullptr, *layer = nullptr, *viewport = nullptr;
    std::vector<std::pair<VertexInput, const Argument *>> vertexInputs;
    std::vector<Varying> varyings;
    std::vector<Input> inputs;
    uint32_t record = AtVaryings;                            // words a vertex has
    struct { const Output *color = nullptr, *second = nullptr; } colors[8];
    const Output *depth = nullptr, *stencil = nullptr, *mask = nullptr;
    const SoftFormat *formats[8] = {};
    bool late = false, eachSample = false, reads = false;    // tests after the function; it runs once a sample; what it reads, those before it may have left
};

namespace {

// How many components a function must answer for a colour attachment.
uint32_t
channels(unsigned format)
{
    auto in = [&](unsigned a, unsigned b) { return format >= a && format <= b; };
    if (in(10, 14) || in(20, 26) || in(53, 55)) return 1;
    if (in(30, 34) || in(60, 65) || in(103, 105)) return 2;
    if (format == 40 || format == 92 || format == 93 || format == 554 || format == 555) return 3;
    return 4;
}

// 'u' and 'i' for unsigned and signed integers, 'f' for the rest, by the name of a type or of a format.
char
kindOfType(const std::string &name)
{
    if (!name.compare(0, 4, "uint") || !name.compare(0, 6, "ushort") || !name.compare(0, 5, "uchar")) return 'u';
    return !name.compare(0, 3, "int") || !name.compare(0, 5, "short") || !name.compare(0, 4, "char") ? 'i' : 'f';
}
char
kindOfFormat(const std::string &name)
{
    auto ends = [&](const char *with) { return name.size() > 4 && !name.compare(name.size() - 4, 4, with); };
    return ends("Uint") ? 'u' : ends("Sint") ? 'i' : 'f';
}

// What a colour attachment can't take from the function, in Metal's words.
void
checkColor(const Output &o, unsigned format, const char *(*nameOf)(unsigned))
{
    std::string type = after(o.node, "air.arg_type_name"), name = nameOf(format);
    if (kindOfType(type) != kindOfFormat(name))
        throw Error("output of type " + type + " is not compatible with a " + name + " color attachment.");
    if (format == 1 && o.components < 4)
        throw Error("fragment shader color output requires 4 outputs for pixel format (" + name + ")");
    if (o.components < channels(format))
        throw Error("fragment shader color output does not have enough components for the pixel format (" + name + ")");
}

}  // namespace

SoftPipeline *
soft_pipeline_new(const SoftPipelineInfo *info, char *error, size_t errorSize)
{
    try {
        auto p = std::make_unique<SoftPipeline>();
        p->info = *info;
        p->vertex = info->vertex->program.get();
        if (info->fragment && info->rasterizes) p->fragment = info->fragment->program.get();
        std::map<std::string, const Output *> named;
        for (const Output &o : p->vertex->outputs) {
            const char *kind = o.node ? o.node->text(0) : "";
            if (!strcmp(kind, "air.position")) p->position = &o;
            else if (!strcmp(kind, "air.point_size")) p->size = &o;
            else if (!strcmp(kind, "air.clip_distance")) p->clip = &o;
            else if (!strcmp(kind, "air.render_target_array_index")) p->layer = &o;
            else if (!strcmp(kind, "air.viewport_array_index")) p->viewport = &o;
            else if (!strcmp(kind, "air.vertex_output")) named[o.node->text(1)] = &o;
            else if (*kind) throw Error(std::string("vertex functions that answer ") + kind + " aren't supported");
        }
        if (info->rasterizes && !p->position) throw Error("the vertex function answers no position");
        for (const Argument &a : p->vertex->arguments) {
            if (!a.node) continue;
            for (size_t i = 0; i < std::size(vertexNames); i++) {
                if (strcmp(a.kind, vertexNames[i])) continue;
                bool attributes = i == Attribute || i == PatchAttribute || i == ControlPoints;
                if (attributes && !info->describes_vertices)
                    throw Error("Vertex function has input attributes but no vertex descriptor was set.");
                if (says(a.node, "air.arg_unused")) continue;
                auto described = [&](const Metadata *m, uint32_t location) {
                    if (location >= 31 || !info->attributes[location].format)
                        throw Error("Vertex attribute " + after(m, "air.arg_name") + "(" + std::to_string(location) + ") is missing from the vertex descriptor");
                };
                if (i == ControlPoints) {                    // (the function asks for those itself)
                    for (auto &[f, members] : p->vertex->points)
                        for (auto &m : members) if (m.there && !says(m.node, "air.arg_unused")) described(m.node, m.location);
                    continue;
                }
                if (attributes) described(a.node, a.location);
                p->vertexInputs.push_back({(VertexInput)i, &a});
            }
        }
        for (int i = 0; i < 8; i++)
            if (info->colors[i].format && (!(p->formats[i] = soft_format(info->colors[i].format)) || p->formats[i]->decode)) throw Error("a color attachment's pixel format isn't supported");
        if (p->fragment) {
            bool seen = p->fragment->discards || p->fragment->writes || info->alpha_to_coverage;    // whether what it does shows anywhere
            for (const Output &o : p->fragment->outputs) {
                const char *kind = o.node ? o.node->text(0) : "";
                if (strcmp(kind, "air.render_target")) {
                    seen |= *kind != 0;
                    continue;
                }
                unsigned format = info->colors[o.node->number(1) & 7].format;
                if (format) checkColor(o, format, info->format_name), seen = true;
            }
            for (const Argument &a : p->fragment->arguments)
                if (a.node && !strcmp(a.kind, "air.render_target") && !info->colors[a.node->number(kindAt(a.node, a.kind) + 1) & 7].format)
                    throw Error("Shaders reads from a color attachment whose pixel format is MTLPixelFormatInvalid");
            if (!seen) p->fragment = nullptr;
        }
        if (p->fragment) {
            for (const Argument &a : p->fragment->arguments) {
                if (!a.node || says(a.node, "air.arg_unused")) continue;
                bool known = isBound(a.kind);
                for (auto &n : inputNames) {
                    if (strcmp(a.kind, n.name)) continue;
                    known = true;
                    Input in{n.kind, Input::Perspective, Input::Center, &a};
                    size_t at = kindAt(a.node, n.name);
                    in.way = says(a.node, "air.flat") ? Input::Flat : says(a.node, "air.no_perspective") ? Input::Straight : Input::Perspective;
                    in.place = says(a.node, "air.sample") ? Input::Sample : says(a.node, "air.centroid") ? Input::Centroid : Input::Center;
                    in.pull = in.kind == Input::Value && says(a.node, "air.interpolation_function");
                    if (in.kind == Input::Value) {
                        std::string name = a.node->text(at + 1);
                        auto from = named.find(name);
                        if (from == named.end() || from->second->components < a.components)
                            throw Error("Fragment input(s) `" + name + "` mismatching vertex shader output type(s) or not written by vertex shader");
                        bool there = false;
                        for (auto &v : p->varyings) if (v.from == from->second) in.at = v.at, there = true;
                        if (!there) {
                            in.at = p->record, p->record += from->second->components;
                            p->varyings.push_back({from->second, in.at});
                        }
                    }
                    if (in.kind == Input::Target) in.target = (uint32_t)a.node->number(at + 1) & 7, p->reads = true, p->eachSample = info->samples > 1;     // (each sample has a colour of its own)
                    if (in.kind == Input::SampleID || (in.place == Input::Sample && in.way != Input::Flat)) p->eachSample = info->samples > 1;
                    p->inputs.push_back(in);
                }
                if (!known) throw Error(std::string("fragment functions that take ") + a.kind + " aren't supported");
            }
            for (const Output &o : p->fragment->outputs) {
                const char *kind = o.node ? o.node->text(0) : "";
                if (!strcmp(kind, "air.render_target")) (o.node->number(2) ? p->colors[o.node->number(1) & 7].second : p->colors[o.node->number(1) & 7].color) = &o;
                else if (!strcmp(kind, "air.depth")) p->depth = &o;
                else if (!strcmp(kind, "air.stencil")) p->stencil = &o;
                else if (!strcmp(kind, "air.sample_mask")) p->mask = &o;
                else if (*kind) throw Error(std::string("fragment functions that answer ") + kind + " aren't supported");
            }
            if (p->depth && !info->has_depth) throw Error("depthAttachmentPixelFormat is not valid and shader writes to depth");
            std::set<const Metadata *> looked;
            for (const Argument &a : p->fragment->arguments) p->reads = p->reads || ordered(a.node, looked);
            p->late = !p->fragment->earlyFragmentTests && (p->fragment->discards || p->fragment->writes || p->depth || p->stencil || p->mask || info->alpha_to_coverage);
        }
        return p.release();
    } catch (const std::exception &e) {
        if (error && errorSize) snprintf(error, errorSize, "%s", e.what());
        return nullptr;
    }
}
void soft_pipeline_free(SoftPipeline *p) { delete p; }

namespace {

// --- vertices ---

struct VertexFormat { char kind; uint8_t bytes, count; };    // kind: u, i, U and I (to 0..1 and -1..1), h, f, and packed ones

VertexFormat
vertexFormat(uint8_t f)
{
    static const VertexFormat formats[56] = {{},
        {'u', 1, 2}, {'u', 1, 3}, {'u', 1, 4}, {'i', 1, 2}, {'i', 1, 3}, {'i', 1, 4}, {'U', 1, 2}, {'U', 1, 3}, {'U', 1, 4}, {'I', 1, 2}, {'I', 1, 3}, {'I', 1, 4},
        {'u', 2, 2}, {'u', 2, 3}, {'u', 2, 4}, {'i', 2, 2}, {'i', 2, 3}, {'i', 2, 4}, {'U', 2, 2}, {'U', 2, 3}, {'U', 2, 4}, {'I', 2, 2}, {'I', 2, 3}, {'I', 2, 4},
        {'h', 2, 2}, {'h', 2, 3}, {'h', 2, 4}, {'f', 4, 1}, {'f', 4, 2}, {'f', 4, 3}, {'f', 4, 4}, {'i', 4, 1}, {'i', 4, 2}, {'i', 4, 3}, {'i', 4, 4},
        {'u', 4, 1}, {'u', 4, 2}, {'u', 4, 3}, {'u', 4, 4}, {'s', 4, 1}, {'t', 4, 1}, {'b', 4, 1}, {}, {},
        {'u', 1, 1}, {'i', 1, 1}, {'U', 1, 1}, {'I', 1, 1}, {'u', 2, 1}, {'i', 2, 1}, {'U', 2, 1}, {'I', 2, 1}, {'h', 2, 1}, {'r', 4, 1}, {'e', 4, 1}};
    return f < 56 ? formats[f] : VertexFormat{};
}

// (integers are answered as such)
bool
readAttribute(VertexFormat f, const uint8_t *p, SoftTexel &to)
{
    bool real = f.kind != 'u' && f.kind != 'i';
    if (real) to = {{0, 0, 0, 1}}; else to.u[0] = to.u[1] = to.u[2] = 0, to.u[3] = 1;
    uint32_t v;
    switch (f.kind) {
    case 's': case 't':
        memcpy(&v, p, 4);
        for (int c = 0; c < 4; c++) {
            int bits = c == 3 ? 2 : 10;
            uint32_t x = v >> (c * 10) & ((1u << bits) - 1);
            to.f[c] = f.kind == 't' ? (float)x / (float)((1 << bits) - 1) : fmaxf((float)((int32_t)(x << (32 - bits)) >> (32 - bits)) / (float)((1 << (bits - 1)) - 1), -1);
        }
        return true;
    case 'b': soft_format(80)->load(p, &to); return true;
    case 'r': soft_format(92)->load(p, &to); return true;
    case 'e': soft_format(93)->load(p, &to); return true;
    default: break;
    }
    for (int c = 0; c < f.count; c++, p += f.bytes) {
        uint32_t x = 0;
        memcpy(&x, p, f.bytes);
        int32_t i = f.bytes == 4 ? (int32_t)x : (int32_t)(x << (32 - f.bytes * 8)) >> (32 - f.bytes * 8);
        float top = (float)((1u << (f.bytes * 8 - 1) % 32) - 1);
        switch (f.kind) {
        case 'u': to.u[c] = x; break;
        case 'i': to.i[c] = i; break;
        case 'U': to.f[c] = (float)x / (top * 2 + 1); break;
        case 'I': to.f[c] = fmaxf((float)i / top, -1); break;
        case 'h': { __fp16 h; memcpy(&h, p, 2); to.f[c] = (float)h; break; }
        default: memcpy(&to.f[c], p, 4); break;
        }
    }
    return real;
}

void
put(Wave &w, const Argument &a, uint32_t c, uint32_t lane, const SoftTexel &v, uint32_t from, bool real)
{
    uint32_t i = c * Lanes + lane;
    switch (a.element) {
    case F32: w.reg<float>(a.reg)[i] = real ? v.f[from] : (float)v.i[from]; break;
    case F16: w.reg<__fp16>(a.reg)[i] = (__fp16)(real ? v.f[from] : (float)v.i[from]); break;
    case I32: w.reg<uint32_t>(a.reg)[i] = v.u[from]; break;
    case I16: w.reg<uint16_t>(a.reg)[i] = (uint16_t)v.u[from]; break;
    case I1: case I8: w.reg<uint8_t>(a.reg)[i] = (uint8_t)v.u[from]; break;
    default: w.reg<uint64_t>(a.reg)[i] = v.u[from]; break;
    }
}
void put(Wave &w, const Argument &a, uint32_t c, uint32_t lane, uint32_t v) { SoftTexel t; t.u[0] = v; put(w, a, c, lane, t, 0, a.element != F32 && a.element != F16); }

}  // namespace

void
air::fetch(Wave &w, RangeCache &c, const Argument &a, uint32_t lane, uint8_t format, uint64_t place, bool there)
{
    static const uint8_t nothing[16] = {};
    VertexFormat f = vertexFormat(format);
    uint64_t end = place + (uint64_t)f.bytes * f.count;
    there = there && ((place >= c.start && end <= c.end) || w.find(c, place, end));
    SoftTexel t;
    bool real = readAttribute(f, there ? (const uint8_t *)place : nothing, t);
    for (uint32_t k = 0; k < a.components && k < 4; k++) put(w, a, k, lane, t, k, real);
}

namespace {

// Component c of an output: a float's bits, or an integer.
uint32_t
get(const Wave &w, const Output &o, uint32_t c, uint32_t lane)
{
    uint32_t i = c * Lanes + lane, bits;
    float f;
    switch (o.element) {
    case F32: case I32: return w.reg<uint32_t>(o.reg)[i];
    case F16: f = (float)w.reg<__fp16>(o.reg)[i]; memcpy(&bits, &f, 4); return bits;
    case I16: return w.reg<uint16_t>(o.reg)[i];
    default: return w.reg<uint8_t>(o.reg)[i];
    }
}

struct Vertex { uint32_t index, instance; };

struct Primitive { uint32_t v[3], id; };

// --- primitives, ready for the tiles ---

struct Shape {
    const uint32_t *v[3];                                    // the vertices they came from
    // Inside, at a place in 1/256 of a pixel: every a·x + b·y + c is 0 or more.
    struct { int64_t a, b, c; } edges[4];
    uint32_t edgeCount;
    int32_t left, top, right, bottom;                        // of pixels; the last two aren't in it
    float x, y, l1x, l1y, l2x, l2y;                          // the second and third vertex's share, from the first's place
    float z, dz1, dz2;
    float w[3];                                              // one over each vertex's
    float share[3][3];                                       // what clipping left: each corner's share of the vertices
    bool level, clipped, front, point, thin;                 // level: all w's are the same
    uint32_t id, layer, viewport;
    float size;                                              // of a point
    // A thin line, a pixel wide: along the longer way.
    float from[2], to[2];
};

struct Corner { float p[4], share[3], clip[8]; };

struct Drawing;
void paint(const std::vector<Drawing *> &draws, const SoftTargets &targets);

struct Drawing {
    const SoftPipeline &p;
    const SoftTargets &targets;
    const SoftDrawState &state;
    const SoftArguments &vertexArguments, *fragmentArguments;
    const SoftDrawCall &call;
    Shared vertexShared, fragmentShared;
    std::vector<Vertex> vertices = {};
    std::vector<Tessellated::Place> places = {};             // of a patch's vertices, in it; their index is the patch
    std::vector<Primitive> primitives = {};
    std::vector<uint32_t> records = {};
    std::vector<Shape> shapes = {};
    std::atomic<uint64_t> visible{0};
    bool lines = false, points = false, waits = false;       // (what waits is painted with others)
    uint32_t clipCount = 0;

    Drawing(const SoftPipeline &p, const SoftTargets &targets, const SoftDrawState &state, const SoftArguments &vertex, const SoftArguments *fragment,
            const SoftDrawCall &call, const Program *vertexProgram, const Program *fragmentProgram)
        : p(p), targets(targets), state(state), vertexArguments(vertex), fragmentArguments(fragment), call(call), vertexShared(vertexProgram), fragmentShared(fragmentProgram) {}
    void shade();
    void setUp(const Primitive &p, std::vector<Shape> &to) const;
    void polygon(const Corner *c, size_t n, const Primitive &p, std::vector<Shape> &to) const;
    void line(const Corner *c, const Primitive &p, std::vector<Shape> &to) const;
    void stroke(Shape &s, const float *from, const float *to) const;
    bool place(Shape &s, const Corner *c, size_t n, const Primitive &p) const;
    void flush();
    void run();
    void runPatches();

    // Where an attribute is that's for a vertex, a patch, a control point or an instance.
    uint64_t attribute(uint32_t location, uint32_t index, uint32_t instance, uint8_t &format, bool &there) const
    {
        const SoftAttribute &from = p.info.attributes[location];
        const SoftLayout &layout = p.info.layouts[from.buffer];
        uint64_t base = vertexArguments.buffers[from.buffer], stride = vertexArguments.strides[from.buffer] == ~0u ? layout.stride : vertexArguments.strides[from.buffer];
        // (step functions: constant, a vertex, an instance, a patch, a control point)
        uint64_t which = layout.step == 0 ? 0 : layout.step == 2 ? call.base_instance + (layout.rate ? (instance - call.base_instance) / layout.rate : 0) : index;
        format = from.format, there = base;
        return base + from.offset + which * stride;
    }
};

struct ControlPointsOf : Patches {
    const Drawing &d;
    const Vertex *v = nullptr;
    uint32_t lanes = 0;
    std::vector<RangeCache> caches;
    RangeCache indices{1, 0};
    ControlPointsOf(const Drawing &d) : d(d), caches(31, RangeCache{1, 0}) { points = d.call.points; }
    void point(Wave &w, const Instr &i) override
    {
        Argument to{"", nullptr};
        to.reg = i.dst, to.components = i.n / Lanes, to.element = (Element)i.imm2;
        uint32_t which[Lanes];
        memcpy(which, w.regs + i.a, sizeof which);           // (what comes out may lie where that is)
        for (uint32_t left = w.mask; left; left &= left - 1) {
            uint32_t l = (uint32_t)__builtin_ctz(left), size = d.p.info.point_index_bytes, index = v[l].index * points + which[l];
            if (which[l] >= points) index = v[l].index * points;                // (there are no more)
            if (d.call.point_indices) {
                uint64_t at = d.call.point_indices + (uint64_t)index * size;
                index = 0;
                if ((at >= indices.start && at + size <= indices.end) || w.find(indices, at, at + size)) memcpy(&index, (const void *)at, size);
            }
            uint8_t format;
            bool there;
            uint64_t at = d.attribute((uint32_t)i.imm, index, v[l].instance, format, there);
            fetch(w, caches[(size_t)i.imm], to, l, format, at, there);
        }
    }
};

void
Drawing::shade()
{
    records.resize(vertices.size() * p.record);
    SoftArguments bound = vertexArguments;
    inParallel((vertices.size() + Lanes - 1) / Lanes, [&](const std::function<bool(size_t &)> &next) {
        Wave w;
        w.prepare(&vertexShared);
        bind(w, bound, nullptr);
        std::vector<RangeCache> caches(31, RangeCache{1, 0});
        ControlPointsOf points(*this);
        if (p.info.patch) w.patches = &points;
        size_t at;
        while (!vertexShared.ended() && next(at)) {
            const Vertex *v = &vertices[at * Lanes];
            uint32_t lanes = (uint32_t)std::min<size_t>(vertices.size() - at * Lanes, Lanes);
            points.v = v;
            for (auto &[kind, a] : p.vertexInputs) {
                if (kind == PlaceInPatch) {
                    for (uint32_t l = 0; l < lanes; l++) {
                        Tessellated::Place q = places[at * Lanes + l];
                        SoftTexel t = {{q.u, q.v, 1 - q.u - q.v, 0}};
                        for (uint32_t c = 0; c < a->components; c++) put(w, *a, c, l, t, c, true);
                    }
                    continue;
                }
                if (kind != Attribute && kind != PatchAttribute) {
                    for (uint32_t l = 0; l < lanes; l++)
                        put(w, *a, 0, l, kind == VertexID || kind == PatchID ? v[l].index : kind == InstanceID ? v[l].instance : kind == BaseVertex ? (call.index_bytes ? (uint32_t)call.base_vertex : call.start)
                                         : kind == BaseInstance ? call.base_instance : kind == AmplificationCount);
                    continue;
                }
                for (uint32_t l = 0; l < lanes; l++) {
                    uint8_t format;
                    bool there;
                    uint64_t from = attribute(a->location, v[l].index, v[l].instance, format, there);
                    fetch(w, caches[a->location], *a, l, format, from, there);
                }
            }
            w.begin(lanes == Lanes ? AllLanes : (1u << lanes) - 1);
            w.run();
            if (!p.info.rasterizes) continue;
            for (uint32_t l = 0; l < lanes; l++) {
                uint32_t *r = &records[(at * Lanes + l) * p.record];
                for (uint32_t c = 0; c < 4; c++) r[AtPosition + c] = get(w, *p.position, c, l);
                r[AtSize] = 0x3f800000, r[AtLayer] = r[AtViewport] = 0;
                if (p.size) r[AtSize] = get(w, *p.size, 0, l);
                if (p.layer) r[AtLayer] = get(w, *p.layer, 0, l);
                if (p.viewport) r[AtViewport] = get(w, *p.viewport, 0, l);
                for (uint32_t c = 0; c < clipCount; c++) r[AtClip + c] = get(w, *p.clip, c, l);
                for (auto &o : p.varyings) for (uint32_t c = 0; c < o.from->components; c++) r[o.at + c] = get(w, *o.from, c, l);
            }
        }
    });
}

// Cuts a convex shape to where a distance is 0 or more.
template <class D> void
cut(std::vector<Corner> &corners, bool closed, D distance)
{
    std::vector<Corner> out;
    size_t n = corners.size();
    for (size_t i = 0; i < n; i++) {
        const Corner &a = corners[i];
        float da = distance(a);
        if (da >= 0) out.push_back(a);
        if (!closed && i + 1 == n) break;
        const Corner &b = corners[(i + 1) % n];
        float db = distance(b);
        if ((da >= 0) == (db >= 0)) continue;
        float t = da / (da - db);
        Corner c;
        for (int k = 0; k < 4; k++) c.p[k] = a.p[k] + (b.p[k] - a.p[k]) * t;
        for (int k = 0; k < 3; k++) c.share[k] = a.share[k] + (b.share[k] - a.share[k]) * t;
        for (int k = 0; k < 8; k++) c.clip[k] = a.clip[k] + (b.clip[k] - a.clip[k]) * t;
        out.push_back(c);
    }
    corners = std::move(out);
}

// In 1/256 of a pixel, halves up.
int64_t snapped(double x) { return (int64_t)floor(x * 256 + .5); }

constexpr float Guard = 16;                                  // how far out of the view, in views, shapes may go uncut

void
Drawing::setUp(const Primitive &q, std::vector<Shape> &to) const
{
    size_t n = points ? 1 : lines ? 2 : 3;
    std::vector<Corner> c(n);
    bool inside = true;
    uint32_t outside = ~0u;
    for (size_t i = 0; i < n; i++) {
        const uint32_t *r = &records[q.v[i] * p.record];
        memcpy(c[i].p, r, 16), memcpy(c[i].clip, r + AtClip, 32);
        for (size_t k = 0; k < 3; k++) c[i].share[k] = k == i;
        const float *v = c[i].p;
        uint32_t out = 0;
        if (!(v[3] > 1e-30f)) out |= 1;
        if (v[0] < -v[3]) out |= 2;
        if (v[0] > v[3]) out |= 4;
        if (v[1] < -v[3]) out |= 8;
        if (v[1] > v[3]) out |= 16;
        if (!state.depth_clip && v[2] < 0) out |= 32;
        if (!state.depth_clip && v[2] > v[3]) out |= 64;
        for (uint32_t k = 0; k < clipCount; k++) if (!(c[i].clip[k] >= 0)) out |= 128u << k;
        if (std::isnan(v[0] + v[1] + v[2] + v[3])) return;
        if ((out & ~30u) || fabsf(v[0]) > Guard * v[3] || fabsf(v[1]) > Guard * v[3]) inside = false;
        outside &= out;
    }
    if (outside) return;
    if (!inside) {
        if (points) return;
        bool closed = !lines;
        cut(c, closed, [](const Corner &a) { return a.p[3] - 1e-30f; });
        if (!state.depth_clip) {
            cut(c, closed, [](const Corner &a) { return a.p[2]; });
            cut(c, closed, [](const Corner &a) { return a.p[3] - a.p[2]; });
        }
        for (uint32_t k = 0; k < clipCount; k++) cut(c, closed, [k](const Corner &a) { return a.clip[k]; });
        for (int k = 0; k < 2; k++) {
            cut(c, closed, [k](const Corner &a) { return Guard * a.p[3] - a.p[k]; });
            cut(c, closed, [k](const Corner &a) { return Guard * a.p[3] + a.p[k]; });
        }
        if (c.size() < (closed ? 3 : 2)) return;
    }
    if (lines) line(c.data(), q, to);
    else if (points) {
        Shape s = {};
        if (!place(s, c.data(), 1, q)) return;
        s.point = true, s.front = true;
        memcpy(&s.size, s.v[0] + AtSize, 4);
        if (!(s.size > 0)) return;
        s.size = fminf(s.size, 511);
        int64_t x = snapped(s.x), y = snapped(s.y), half = lrintf(s.size * 128);
        s.edgeCount = 4;
        s.edges[0] = {1, 0, half - x}, s.edges[1] = {-1, 0, x + half - 1}, s.edges[2] = {0, 1, half - y}, s.edges[3] = {0, -1, y + half - 1};
        s.left = std::max(s.left, (int32_t)((x - half) >> 8)), s.right = std::min(s.right, (int32_t)((x + half) >> 8) + 1);
        s.top = std::max(s.top, (int32_t)((y - half) >> 8)), s.bottom = std::min(s.bottom, (int32_t)((y + half) >> 8) + 1);
        if (s.left < s.right && s.top < s.bottom) to.push_back(s);
    } else polygon(c.data(), c.size(), q, to);
}

// A line: with one sample a pixel for each step along the longer way, with more a shape that's a pixel wide across it.
void
Drawing::stroke(Shape &s, const float *from, const float *to) const
{
    if (targets.samples == 1) {
        s.thin = true;
        memcpy(s.from, from, sizeof s.from), memcpy(s.to, to, sizeof s.to);
        return;
    }
    bool steep = fabsf(to[1] - from[1]) > fabsf(to[0] - from[0]);
    float nx = steep ? -.5f : 0, ny = steep ? 0 : .5f;
    if ((steep ? to[1] - from[1] : to[0] - from[0]) < 0) nx = -nx, ny = -ny;   // (so that it always goes round the same way)
    const float corners[4][2] = {{from[0] - nx, from[1] - ny}, {to[0] - nx, to[1] - ny}, {to[0] + nx, to[1] + ny}, {from[0] + nx, from[1] + ny}};
    int64_t x[4], y[4];
    for (int i = 0; i < 4; i++) x[i] = lrintf(corners[i][0] * 256), y[i] = lrintf(corners[i][1] * 256);
    s.edgeCount = 4;
    for (int i = 0; i < 4; i++) {
        int b = (i + 1) & 3;
        int64_t ex = x[b] - x[i], ey = y[b] - y[i];
        bool owns = ey < 0 || (ey == 0 && ex > 0);
        s.edges[i] = {-ey, ex, ey * x[i] - ex * y[i] - !owns};
    }
}

// Where corners are on the target; which vertices, layer and view; and the pixels it may touch.
bool
Drawing::place(Shape &s, const Corner *c, size_t n, const Primitive &q) const
{
    for (int i = 0; i < 3; i++) s.v[i] = &records[q.v[(size_t)i < (points ? 1u : lines ? 2u : 3u) ? i : 0] * p.record];
    s.id = q.id, s.layer = s.v[0][AtLayer], s.viewport = s.v[0][AtViewport];
    if (s.layer >= targets.layers) return false;
    if (s.viewport >= state.viewport_count) s.viewport = 0;
    const double *view = state.viewports[s.viewport];
    const uint32_t *cutTo = state.scissors[s.viewport < state.scissor_count ? s.viewport : 0];
    (void)c, (void)n;
    // (pixels whose middle is in the view)
    auto edge = [](double x, uint32_t top) { return (int32_t)std::min(std::max(ceil(x - .5), 0.), (double)top); };
    s.left = std::max(edge(std::min(view[0], view[0] + view[2]), targets.width), (int32_t)std::min(cutTo[0], targets.width));
    s.right = std::min(edge(std::max(view[0], view[0] + view[2]), targets.width), (int32_t)std::min<uint64_t>((uint64_t)cutTo[0] + cutTo[2], targets.width));
    s.top = std::max(edge(std::min(view[1], view[1] + view[3]), targets.height), (int32_t)std::min(cutTo[1], targets.height));
    s.bottom = std::min(edge(std::max(view[1], view[1] + view[3]), targets.height), (int32_t)std::min<uint64_t>((uint64_t)cutTo[1] + cutTo[3], targets.height));
    if (n == 1) {
        float w = 1 / c[0].p[3];
        s.x = (float)(view[0] + (c[0].p[0] * w + 1) / 2 * view[2]), s.y = (float)(view[1] + (1 - c[0].p[1] * w) / 2 * view[3]);
        s.z = (float)(view[4] + c[0].p[2] * w * (view[5] - view[4]));
        s.w[0] = s.w[1] = s.w[2] = w, s.level = true;
    }
    return s.left < s.right && s.top < s.bottom;
}

// How values go along a line: by the longer way alone.
static void
along(Shape &s, float dx, float dy)
{
    if (fabsf(dy) > fabsf(dx)) s.l1x = 0, s.l1y = 1 / dy;
    else s.l1x = 1 / dx, s.l1y = 0;
}

void
Drawing::polygon(const Corner *c, size_t n, const Primitive &q, std::vector<Shape> &to) const
{
    Shape base = {};
    if (!place(base, c, n, q)) return;
    const double *view = state.viewports[base.viewport];
    std::vector<int64_t> x(n), y(n);
    std::vector<float> z(n), w(n);
    for (size_t i = 0; i < n; i++) {
        w[i] = 1 / c[i].p[3];
        x[i] = snapped(view[0] + ((double)(c[i].p[0] * w[i]) + 1) / 2 * view[2]);
        y[i] = snapped(view[1] + (1 - (double)(c[i].p[1] * w[i])) / 2 * view[3]);
        z[i] = (float)(view[4] + (double)(c[i].p[2] * w[i]) * (view[5] - view[4]));
    }
    for (size_t k = 1; k + 1 < n; k++) {
        size_t o[3] = {0, k, k + 1};
        int64_t dx1 = x[k] - x[0], dy1 = y[k] - y[0], dx2 = x[k + 1] - x[0], dy2 = y[k + 1] - y[0], area = dx1 * dy2 - dy1 * dx2;
        if (!area) continue;
        Shape s = base;
        s.front = (area > 0) == (state.winding == 0);
        if (state.cull && (state.cull == 1) == s.front) return;
        s.clipped = n != 3 || c[0].share[0] != 1 || c[1].share[1] != 1 || c[2].share[2] != 1;
        for (int i = 0; i < 3; i++) s.w[i] = w[o[i]], memcpy(s.share[i], c[o[i]].share, sizeof s.share[i]);
        s.level = s.w[0] == s.w[1] && s.w[1] == s.w[2];
        double over = 256 / (double)area;
        s.x = (float)x[0] / 256, s.y = (float)y[0] / 256;
        s.l1x = (float)((double)dy2 * over), s.l1y = (float)((double)-dx2 * over), s.l2x = (float)((double)-dy1 * over), s.l2y = (float)((double)dx1 * over);
        s.z = z[0], s.dz1 = z[k] - z[0], s.dz2 = z[k + 1] - z[0];
        if (state.bias != 0 || state.slope != 0) {
            float slope = fmaxf(fabsf(s.dz1 * s.l1x + s.dz2 * s.l2x), fabsf(s.dz1 * s.l1y + s.dz2 * s.l2y)), unit = 0;
            const SoftTexture *depth = targets.depth.texture;
            if (depth && depth->format->format == 250) unit = 1.f / 65536;
            else {
                float most = fmaxf(fabsf(z[0]), fmaxf(fabsf(z[k]), fabsf(z[k + 1])));
                int e;
                frexpf(most, &e);
                unit = most > 0 ? ldexpf(1, e - 24) : 0;
            }
            float bias = state.bias * unit + state.slope * slope;
            if (state.bias_clamp > 0) bias = fminf(bias, state.bias_clamp);
            if (state.bias_clamp < 0) bias = fmaxf(bias, state.bias_clamp);
            s.z += bias;
        }
        if (state.fill == 1) {                               // only its sides
            for (int i = 0; i < 3; i++) {
                size_t a = o[i], b = o[(i + 1) % 3];
                if (n > 3 && ((i == 0 && k > 1) || (i == 2 && k + 2 < n))) continue;
                Shape t = s;
                const float from[2] = {(float)x[a] / 256, (float)y[a] / 256}, end[2] = {(float)x[b] / 256, (float)y[b] / 256};
                // (values go along the side: it's a line from its own first corner)
                for (int j = 0; j < 3; j++) t.w[j] = s.w[(i + j) % 3], memcpy(t.share[j], s.share[(i + j) % 3], sizeof t.share[j]);
                float dx = end[0] - from[0], dy = end[1] - from[1];
                if (dx == 0 && dy == 0) continue;
                t.clipped = true, t.x = from[0], t.y = from[1], t.l2x = t.l2y = 0, along(t, dx, dy);
                t.z = z[a] + (s.z - z[0]), t.dz1 = z[b] - z[a], t.dz2 = 0;
                stroke(t, from, end);
                t.left = std::max(t.left, (int32_t)(std::min(x[a], x[b]) >> 8) - 1), t.right = std::min(t.right, (int32_t)(std::max(x[a], x[b]) >> 8) + 2);
                t.top = std::max(t.top, (int32_t)(std::min(y[a], y[b]) >> 8) - 1), t.bottom = std::min(t.bottom, (int32_t)(std::max(y[a], y[b]) >> 8) + 2);
                if (t.left < t.right && t.top < t.bottom) to.push_back(t);
            }
            continue;
        }
        s.edgeCount = 3;
        for (int i = 0; i < 3; i++) {
            size_t a = o[i], b = o[(i + 1) % 3];
            if (area < 0) std::swap(a, b);
            int64_t dx = x[b] - x[a], dy = y[b] - y[a];
            // (a place on a side belongs to the shape when that's a top or a left one)
            bool owns = dy < 0 || (dy == 0 && dx > 0);
            s.edges[i] = {-dy, dx, dy * x[a] - dx * y[a] - !owns};
        }
        s.left = std::max(s.left, (int32_t)(std::min({x[0], x[k], x[k + 1]}) >> 8)), s.right = std::min(s.right, (int32_t)(std::max({x[0], x[k], x[k + 1]}) >> 8) + 1);
        s.top = std::max(s.top, (int32_t)(std::min({y[0], y[k], y[k + 1]}) >> 8)), s.bottom = std::min(s.bottom, (int32_t)(std::max({y[0], y[k], y[k + 1]}) >> 8) + 1);
        if (s.left < s.right && s.top < s.bottom) to.push_back(s);
    }
}

void
Drawing::line(const Corner *c, const Primitive &q, std::vector<Shape> &to) const
{
    Shape s = {};
    if (!place(s, c, 2, q)) return;
    const double *view = state.viewports[s.viewport];
    float at[2][2], z[2];
    for (int i = 0; i < 2; i++) {
        s.w[i] = 1 / c[i].p[3];
        at[i][0] = (float)snapped(view[0] + ((double)(c[i].p[0] * s.w[i]) + 1) / 2 * view[2]) / 256;
        at[i][1] = (float)snapped(view[1] + (1 - (double)(c[i].p[1] * s.w[i])) / 2 * view[3]) / 256;
        z[i] = (float)(view[4] + (double)(c[i].p[2] * s.w[i]) * (view[5] - view[4]));
        memcpy(s.share[i], c[i].share, sizeof s.share[i]);
    }
    s.w[2] = s.w[0];
    s.clipped = c[0].share[0] != 1 || c[1].share[1] != 1;
    s.level = s.w[0] == s.w[1], s.front = true;
    float dx = at[1][0] - at[0][0], dy = at[1][1] - at[0][1];
    if (dx == 0 && dy == 0) return;
    s.x = at[0][0], s.y = at[0][1], along(s, dx, dy);
    s.z = z[0], s.dz1 = z[1] - z[0];
    s.left = std::max(s.left, (int32_t)floorf(fminf(at[0][0], at[1][0])) - 1), s.right = std::min(s.right, (int32_t)floorf(fmaxf(at[0][0], at[1][0])) + 2);
    s.top = std::max(s.top, (int32_t)floorf(fminf(at[0][1], at[1][1])) - 1), s.bottom = std::min(s.bottom, (int32_t)floorf(fmaxf(at[0][1], at[1][1])) + 2);
    if (s.left >= s.right || s.top >= s.bottom) return;
    stroke(s, at[0], at[1]);
    to.push_back(s);
}

// --- a tile ---

constexpr int32_t TileSize = 64;

// Four at a time: the same expressions on them give the same numbers as one by one.
typedef float Float4 __attribute__((ext_vector_type(4)));

struct Quad {
    const Shape *s;
    int32_t x, y;
    uint8_t cover[4];                                        // the samples of each pixel
};

bool
passes(uint8_t compare, float a, float b)
{
    switch (compare) {
    case 0: return false;
    case 1: return a < b;
    case 2: return a == b;
    case 3: return a <= b;
    case 4: return a > b;
    case 5: return a != b;
    case 6: return a >= b;
    default: return true;
    }
}

// Of four at once: a bit for each that does.
uint32_t
passesAll(uint8_t compare, float32x4_t a, float32x4_t b)
{
    uint32x4_t m;
    switch (compare) {
    case 0: return 0;
    case 1: m = vcltq_f32(a, b); break;
    case 2: m = vceqq_f32(a, b); break;
    case 3: m = vcleq_f32(a, b); break;
    case 4: m = vcgtq_f32(a, b); break;
    case 5: m = vmvnq_u32(vceqq_f32(a, b)); break;
    case 6: m = vcgeq_f32(a, b); break;
    default: return 15;
    }
    return vaddvq_u32(vandq_u32(m, (uint32x4_t){1, 2, 4, 8}));
}

struct Tile : Pixels {
    Drawing &d;
    const SoftPipeline &p;
    const SoftDrawState &state;
    int64_t offsets[4][2];                                   // of samples, in 1/256
    float places[4][2];
    float x[Lanes], y[Lanes], cx[Lanes], cy[Lanes];          // of the wave's pixels, the middles and places that are covered
    Wave &wave;                                              // (ready to run, if there's a fragment function)
    Quad quads[Lanes / 4];
    uint32_t count = 0;
    uint64_t visible = 0;
    const SoftTexture *depth, *stencil;
    uint32_t stencilAt;
    bool tests, depthOnly, hides;                                 // depth or stencil matter; only a depth of 32 bits

    Tile(Drawing &from, Wave &w) : d(from), p(from.p), state(from.state), wave(w)
    {
        samples = from.targets.samples, Pixels::places = places;
        static const uint8_t standard[7][2] = {{8, 8}, {12, 12}, {4, 4}, {6, 2}, {14, 6}, {2, 10}, {10, 14}};
        for (uint32_t i = 0; i < samples && i < 4; i++)
            for (int k = 0; k < 2; k++) {
                uint8_t at = d.targets.placed ? d.targets.places[i][k] : standard[samples - 1 + i][k];
                offsets[i][k] = at * 16, places[i][k] = at / 16.f;
            }
        depth = d.targets.depth.texture, stencil = d.targets.stencil.texture;
        stencilAt = stencil && stencil->format->bytes == 8 ? 4 : 0;
        tests = (depth && (state.depth_stencil.compare != 7 || state.depth_stencil.write)) || (stencil && state.depth_stencil.stencils);
        depthOnly = tests && depth && (depth->format->format == 252 || depth->format->format == 260) && !(stencil && state.depth_stencil.stencils);
        const uint8_t compare = state.depth_stencil.compare;
        hides = depthOnly && p.late && !p.depth && !p.fragment->writes && (compare == 1 || compare == 3 || compare == 4 || compare == 6);
        wave.quads = true, wave.pixels = this;
    }

    static void shares(const Shape &s, float px, float py, uint32_t l, float to[3][Lanes], float plain[3][Lanes]);
    static void quadShares(const Shape &s, Float4 px, Float4 py, uint32_t l, float to[3][Lanes], float plain[3][Lanes]);
    bool outputPlain(const SoftTarget &t, const SoftColor &how, const Output &o, const float *constant, const uint32_t *cover);
    void interpolate(const Wave &w, const uint64_t *inputs, char where, bool straight, const void *at, uint32_t components, float *out);
    float depthAt(const Shape &s, float x, float y) const
    {
        float dx = x - s.x, dy = y - s.y;
        float z = s.point ? s.z : s.z + (dx * s.l1x + dy * s.l1y) * s.dz1 + (dx * s.l2x + dy * s.l2y) * s.dz2;
        const double *view = state.viewports[s.viewport];
        return fminf(fmaxf(z, (float)std::min(view[4], view[5])), (float)std::max(view[4], view[5]));
    }

    uint8_t *texel(const SoftTarget &t, const Shape &s, int32_t x, int32_t y, uint32_t sample) const
    {
        return soft_texel(t.texture, t.level, t.slice + s.layer, (uint32_t)x, (uint32_t)y, t.plane, sample);
    }

    // The depth and stencil tests for one sample; what passes, or doesn't, is written.
    bool test(const Shape &s, int32_t x, int32_t y, uint32_t sample, float z, const uint32_t *reference)
    {
        const SoftDepthStencil &ds = state.depth_stencil;
        const SoftStencil &st = s.front ? ds.front : ds.back;
        uint8_t *to = nullptr;
        uint32_t ref = 0, old = 0;
        auto update = [&](uint8_t op) {
            uint32_t v = old;
            switch (op) {
            case 0: return;
            case 1: v = 0; break;
            case 2: v = ref; break;
            case 3: v = old < 255 ? old + 1 : 255; break;
            case 4: v = old ? old - 1 : 0; break;
            case 5: v = ~old; break;
            case 6: v = old + 1; break;
            default: v = old - 1; break;
            }
            *to = (uint8_t)((old & ~st.write) | (v & st.write));
        };
        bool stencils = stencil && ds.stencils;
        if (stencils) {
            to = texel(d.targets.stencil, s, x, y, sample) + stencilAt;
            old = *to, ref = (reference ? *reference : state.references[!s.front]) & 255;
            if (!passes(st.compare, (float)(ref & st.read), (float)(old & st.read))) return update(st.fail), false;
        }
        if (depth) {
            uint8_t *at = texel(d.targets.depth, s, x, y, sample);
            bool ok;
            if (depth->format->bytes == 2) {
                uint16_t v = (uint16_t)lrint((double)fminf(fmaxf(z, 0), 1) * 65535), was;
                memcpy(&was, at, 2);
                ok = passes(ds.compare, v, was);
                if (ok && ds.write) memcpy(at, &v, 2);
            } else {
                float was;
                memcpy(&was, at, 4);
                ok = passes(ds.compare, z, was);
                if (ok && ds.write) memcpy(at, &z, 4);
            }
            if (!ok) {
                if (stencils) update(st.depth_fail);
                return false;
            }
        }
        if (stencils) update(st.pass);
        return true;
    }

    // The same for a quad, when there's only a depth of 32 bits: a sample of the four pixels at a time.
    // Or only looks which would pass now.
    bool testDepths(Quad &q, bool look = false)
    {
        const Shape &s = *q.s;
        const double *view = state.viewports[s.viewport];
        const float32x4_t least = vdupq_n_f32((float)std::min(view[4], view[5])), most = vdupq_n_f32((float)std::max(view[4], view[5]));
        const float left = (float)q.x, right = (float)(q.x + 1), up = (float)q.y, down = (float)(q.y + 1);
        const size_t row = depth->level[d.targets.depth.level].row_bytes, one = depth->format->bytes, pixel = one * samples;
        uint8_t *first = texel(d.targets.depth, s, q.x, q.y, 0);
        const uint32_t any = q.cover[0] | q.cover[1] | q.cover[2] | q.cover[3];
        uint32_t stay = 0;
        for (uint32_t k = 0; k < samples; k++) {
            if (!(any >> k & 1)) continue;
            Float4 x = {left, right, left, right}, y = {up, up, down, down};
            x += places[k][0], y += places[k][1];
            Float4 dx = x - s.x, dy = y - s.y;
            Float4 z = s.z + (dx * s.l1x + dy * s.l1y) * s.dz1 + (dx * s.l2x + dy * s.l2y) * s.dz2;
            z = vminnmq_f32(vmaxnmq_f32(z, least), most);
            uint8_t *at[4] = {first + one * k, first + one * k + pixel, first + one * k + row, first + one * k + row + pixel};
            const uint32_t covers = (q.cover[0] >> k & 1) | (q.cover[1] >> k & 1) << 1 | (q.cover[2] >> k & 1) << 2 | (q.cover[3] >> k & 1) << 3;
            float was[4] = {0, 0, 0, 0}, now[4];
            for (int i = 0; i < 4; i++) if (covers >> i & 1) memcpy(&was[i], at[i], 4);
            const uint32_t pass = covers & passesAll(state.depth_stencil.compare, z, vld1q_f32(was));
            vst1q_f32(now, z);
            for (int i = 0; i < 4; i++) {
                if (!(pass >> i & 1)) q.cover[i] &= (uint8_t)~(1 << k);
                else if (state.depth_stencil.write && !look) memcpy(at[i], &now[i], 4);
            }
            stay += (uint32_t)__builtin_popcount(pass);
        }
        if (!look) visible += stay;
        return stay;
    }

    bool testQuad(Quad &q)
    {
        bool any = false;
        if (!tests && samples == 1) {
            uint32_t n = (uint32_t)q.cover[0] + q.cover[1] + q.cover[2] + q.cover[3];
            visible += n;
            return n;
        }
        if (depthOnly && !q.s->point) return testDepths(q);
        for (int i = 0; i < 4; i++)
            for (uint32_t k = 0; k < samples; k++) {
                if (!(q.cover[i] >> k & 1)) continue;
                int32_t x = q.x + (i & 1), y = q.y + (i >> 1);
                if (tests && !test(*q.s, x, y, k, depthAt(*q.s, (float)x + places[k][0], (float)y + places[k][1]), nullptr)) q.cover[i] &= (uint8_t)~(1 << k);
                else any = true, visible++;
            }
        return any;
    }

    void add(Quad q)
    {
        if (!p.late && !testQuad(q)) return;
        if (!p.fragment) return;
        // (what's behind already won't come before anything by the time its function has run, and that would do nothing else)
        if (hides && !q.s->point) {
            Quad seen = q;
            if (!testDepths(seen, true)) return;
        }
        // (what reads the targets, or has things in raster order groups, has to see what the quads before it left)
        if (p.reads)
            for (uint32_t i = 0; i < count; i++)
                if (quads[i].x == q.x && quads[i].y == q.y && quads[i].s->layer == q.s->layer) { flush(); break; }
        quads[count++] = q;
        if (count == std::size(quads)) flush();
    }

    void flush()
    {
        if (!count) return;
        if (p.eachSample) for (uint32_t k = 0; k < samples; k++) shade(1 << k, (int)k);
        else shade(~0u, -1);
        count = 0;
    }

    void shade(uint32_t only, int sample);
    void output(uint32_t lanes, uint32_t only);
    void triangle(const Shape &s, int32_t x0, int32_t y0, int32_t x1, int32_t y1);
    void thin(const Shape &s, int32_t x0, int32_t y0, int32_t x1, int32_t y1);
};

// How much of each vertex is at a place, along the triangle and along the target.
void
Tile::shares(const Shape &s, float px, float py, uint32_t l, float to[3][Lanes], float plain[3][Lanes])
{
    float dx = px - s.x, dy = py - s.y, l1 = dx * s.l1x + dy * s.l1y, l2 = dx * s.l2x + dy * s.l2y, l0 = 1 - l1 - l2;
    if (s.point) l1 = l2 = 0, l0 = 1;
    float b[3] = {l0, l1, l2};
    if (!s.level) {
        float w0 = l0 * s.w[0], w1 = l1 * s.w[1], w2 = l2 * s.w[2], sum = w0 + w1 + w2;
        b[0] = w0 / sum, b[1] = w1 / sum, b[2] = w2 / sum;
    }
    if (!s.clipped) {
        for (int k = 0; k < 3; k++) to[k][l] = b[k];
        plain[0][l] = l0, plain[1][l] = l1, plain[2][l] = l2;
        return;
    }
    // Of the vertices, not the corners clipping made. (Straight over the target: each vertex by its own w.)
    float sum = 0;
    for (int k = 0; k < 3; k++) {
        to[k][l] = b[0] * s.share[0][k] + b[1] * s.share[1][k] + b[2] * s.share[2][k];
        float w;
        memcpy(&w, s.v[k] + AtPosition + 3, 4);
        plain[k][l] = to[k][l] * w, sum += plain[k][l];
    }
    for (int k = 0; k < 3; k++) plain[k][l] /= sum;
}
// The same for a quad's four pixels.
void
Tile::quadShares(const Shape &s, Float4 px, Float4 py, uint32_t l, float to[3][Lanes], float plain[3][Lanes])
{
    if (s.point || s.clipped) {
        for (uint32_t k = 0; k < 4; k++) shares(s, px[k], py[k], l + k, to, plain);
        return;
    }
    Float4 dx = px - s.x, dy = py - s.y, l1 = dx * s.l1x + dy * s.l1y, l2 = dx * s.l2x + dy * s.l2y, l0 = 1 - l1 - l2;
    Float4 b[3] = {l0, l1, l2};
    memcpy(&plain[0][l], &l0, 16), memcpy(&plain[1][l], &l1, 16), memcpy(&plain[2][l], &l2, 16);
    if (!s.level) {
        Float4 w0 = l0 * s.w[0], w1 = l1 * s.w[1], w2 = l2 * s.w[2], sum = w0 + w1 + w2;
        b[0] = w0 / sum, b[1] = w1 / sum, b[2] = w2 / sum;
    }
    for (int k = 0; k < 3; k++) memcpy(&to[k][l], &b[k], 16);
}
void
Tile::interpolate(const Wave &w, const uint64_t *inputs, char where, bool straight, const void *at, uint32_t components, float *out)
{
    float share[3][Lanes], plain[3][Lanes];
    for (uint32_t left = w.mask; left; left &= left - 1) {
        uint32_t l = (uint32_t)__builtin_ctz(left);
        if (l / 4 >= count) break;
        const Shape &s = *quads[l / 4].s;
        float px = x[l], py = y[l];
        if (where == 'd') px = cx[l], py = cy[l];
        else if (where == 's') {
            uint32_t k = ((const uint32_t *)at)[l];
            if (k < samples) px += places[k][0] - .5f, py += places[k][1] - .5f;
        } else if (where == 'o') px += ((const float *)at)[l] - .5f, py += ((const float *)at)[Lanes + l] - .5f;
        shares(s, px, py, l, share, plain);
        auto &from = straight ? plain : share;
        for (uint32_t c = 0; c < components; c++) {
            float f[3];
            for (int k = 0; k < 3; k++) memcpy(&f[k], s.v[k] + inputs[l] + c, 4);
            out[c * Lanes + l] = f[0] + from[1][l] * (f[1] - f[0]) + from[2][l] * (f[2] - f[0]);
        }
    }
}
void
Tile::shade(uint32_t only, int sample)
{
    if (d.fragmentShared.ended()) return;
    uint32_t live = 0, wanted = 0;
    // How much of each vertex is in each pixel, for each place it may be asked for: the middle, a covered place, a sample.
    float mid[3][Lanes], straight[3][Lanes], other[3][Lanes], otherStraight[3][Lanes];
    bool needsOther = false;
    for (auto &in : p.inputs) needsOther = needsOther || in.pull || in.place != Input::Center;
    for (uint32_t i = 0; i < count; i++) {
        const Quad &q = quads[i];
        float left = (float)q.x + .5f, up = (float)q.y + .5f, right = (float)(q.x + 1) + .5f, down = (float)(q.y + 1) + .5f;
        Float4 px = {left, right, left, right}, py = {up, up, down, down};
        memcpy(&x[i * 4], &px, 16), memcpy(&y[i * 4], &py, 16);
        live |= 15u << i * 4;
        quadShares(*q.s, px, py, i * 4, mid, straight);
        for (uint32_t k = 0; k < 4; k++) {
            uint32_t l = i * 4 + k, cover = q.cover[k] & only;
            if (cover) wanted |= 1u << l;
            if (!needsOther) continue;
            cx[l] = x[l], cy[l] = y[l];
            int at = sample >= 0 ? sample : cover && cover != (1u << samples) - 1 && samples > 1 ? __builtin_ctz(cover) : -1;
            if (at >= 0) cx[l] += places[at][0] - .5f, cy[l] += places[at][1] - .5f;
            shares(*q.s, cx[l], cy[l], l, other, otherStraight);
        }
    }
    if (!wanted) return;
    uint32_t lanes = count * 4;
    Wave &w = wave;
    for (auto &in : p.inputs) {
        const Argument &a = *in.to;
        switch (in.kind) {
        case Input::Value: {
            if (in.pull) {
                std::fill_n(w.reg<uint64_t>(a.reg), Lanes, (uint64_t)in.at);
                break;
            }
            bool real = a.element == F32 || a.element == F16;
            for (uint32_t c = 0; c < a.components; c++) {
                float v[Lanes];
                if ((in.way == Input::Flat || !real) && (a.element == F32 || a.element == I32)) {
                    uint32_t *to = w.reg<uint32_t>(a.reg) + c * Lanes;
                    for (uint32_t i = 0; i < count; i++) vst1q_u32(to + i * 4, vdupq_n_u32(quads[i].s->v[0][in.at + c]));
                    continue;
                }
                if (in.way == Input::Flat || !real) {
                    for (uint32_t l = 0; l < lanes; l++) {
                        uint32_t bits = quads[l / 4].s->v[0][in.at + c];
                        SoftTexel t;
                        t.u[0] = bits;
                        put(w, a, c, l, t, 0, real);
                    }
                    continue;
                }
                auto &share = in.place == Input::Center ? (in.way == Input::Perspective ? mid : straight) : (in.way == Input::Perspective ? other : otherStraight);
                for (uint32_t i = 0; i < count; i++) {
                    const Shape &s = *quads[i].s;
                    float f[3];
                    for (int k = 0; k < 3; k++) memcpy(&f[k], s.v[k] + in.at + c, 4);
                    float d1 = f[1] - f[0], d2 = f[2] - f[0];
                    Float4 s1, s2;
                    memcpy(&s1, &share[1][i * 4], 16), memcpy(&s2, &share[2][i * 4], 16);
                    Float4 all = f[0] + s1 * d1 + s2 * d2;
                    memcpy(&v[i * 4], &all, 16);
                }
                if (a.element == F32) memcpy(w.reg<float>(a.reg) + c * Lanes, v, lanes * 4);
                else for (uint32_t l = 0; l < lanes; l++) w.reg<__fp16>(a.reg)[c * Lanes + l] = (__fp16)v[l];
            }
            break;
        }
        case Input::Position:
            for (uint32_t l = 0; l < lanes; l++) {
                const Shape &s = *quads[l / 4].s;
                bool away = in.place != Input::Center;
                float px = away ? cx[l] : x[l], py = away ? cy[l] : y[l], dx = px - s.x, dy = py - s.y;
                float l1 = s.point ? 0 : dx * s.l1x + dy * s.l1y, l2 = s.point ? 0 : dx * s.l2x + dy * s.l2y;
                SoftTexel t = {{px, py, depthAt(s, px, py), s.w[0] + l1 * (s.w[1] - s.w[0]) + l2 * (s.w[2] - s.w[0])}};
                for (uint32_t c = 0; c < a.components; c++) put(w, a, c, l, t, c, true);
            }
            break;
        case Input::PointCoord:
            for (uint32_t l = 0; l < lanes; l++) {
                const Shape &s = *quads[l / 4].s;
                SoftTexel t = {{0, 0, 0, 0}};
                if (s.point) t.f[0] = (x[l] - (float)snapped(s.x) / 256) / s.size + .5f, t.f[1] = (y[l] - (float)snapped(s.y) / 256) / s.size + .5f;
                for (uint32_t c = 0; c < a.components; c++) put(w, a, c, l, t, c, true);
            }
            break;
        case Input::Barycentric:
            for (uint32_t l = 0; l < lanes; l++) {
                auto &share = in.place == Input::Center ? (in.way == Input::Perspective ? mid : straight) : (in.way == Input::Perspective ? other : otherStraight);
                SoftTexel t = {{share[0][l], share[1][l], share[2][l], 0}};
                for (uint32_t c = 0; c < a.components; c++) put(w, a, c, l, t, c, true);
            }
            break;
        case Input::Target: {
            const SoftTarget &t = d.targets.colors[in.target];
            for (uint32_t l = 0; l < lanes; l++) {
                const Quad &q = quads[l / 4];
                uint32_t px = (uint32_t)q.x + (l & 1), py = (uint32_t)q.y + (l >> 1 & 1);
                SoftTexel v = {{0, 0, 0, 0}};
                if (t.texture && px < d.targets.width && py < d.targets.height) t.texture->format->load(texel(t, *q.s, (int32_t)px, (int32_t)py, sample >= 0 ? (uint32_t)sample : 0), &v);
                for (uint32_t c = 0; c < a.components; c++) put(w, a, c, l, v, c, !t.texture || t.texture->format->kind == SOFT_KIND_FLOAT);
            }
            break;
        }
        default:
            for (uint32_t l = 0; l < lanes; l++) {
                const Quad &q = quads[l / 4];
                uint32_t v = 0;
                switch (in.kind) {
                case Input::FrontFacing: v = q.s->front; break;
                case Input::SampleID: v = sample >= 0 ? (uint32_t)sample : 0; break;
                case Input::SampleMask: v = q.cover[l & 3]; break;      // (all it covers, also when run once a sample)
                case Input::PrimitiveID: v = q.s->id; break;
                case Input::Layer: v = q.s->layer; break;
                case Input::Viewport: v = q.s->viewport; break;
                case Input::Lane: v = l; break;
                case Input::LaneInQuad: v = l & 3; break;
                case Input::LaneCount: v = Lanes; break;
                default: break;
                }
                put(w, a, 0, l, v);
            }
        }
    }
    w.begin(live, live & ~wanted);
    w.run();
    output(wanted & ~w.helpers, only);
}

float
factor(uint8_t f, int c, const float *src, const float *dst, const float *second, const float *constant)
{
    switch (f) {
    case 0: return 0;
    case 1: return 1;
    case 2: return src[c];
    case 3: return 1 - src[c];
    case 4: return src[3];
    case 5: return 1 - src[3];
    case 6: return dst[c];
    case 7: return 1 - dst[c];
    case 8: return dst[3];
    case 9: return 1 - dst[3];
    case 10: return c == 3 ? 1 : fminf(src[3], 1 - dst[3]);
    case 11: return constant[c];
    case 12: return 1 - constant[c];
    case 13: return constant[3];
    case 14: return 1 - constant[3];
    case 15: return second[c];
    case 16: return 1 - second[c];
    case 17: return second[3];
    default: return 1 - second[3];
    }
}
float
blend(uint8_t op, float s, float fs, float d, float fd)
{
    switch (op) {
    case 0: return s * fs + d * fd;
    case 1: return s * fs - d * fd;
    case 2: return d * fd - s * fs;
    case 3: return fminf(s, d);
    default: return fmaxf(s, d);
    }
}

// What values a format can hold, for blending: to 0..1, to -1..1, or any.
int
limits(unsigned f)
{
    switch (f) {
    case 12: case 22: case 32: case 62: case 72: case 112: return 2;
    case 25: case 55: case 65: case 92: case 93: case 105: case 115: case 125: case 552: case 553: case 554: case 555: return 0;
    default: return 1;
    }
}

// A channel of four pixels.
[[gnu::always_inline]] inline Float4
factors(uint8_t f, int c, const Float4 *src, const Float4 *dst, const float *constant)
{
    switch (f) {
    case 0: return 0;
    case 1: return 1;
    case 2: return src[c];
    case 3: return 1 - src[c];
    case 4: return src[3];
    case 5: return 1 - src[3];
    case 6: return dst[c];
    case 7: return 1 - dst[c];
    case 8: return dst[3];
    case 9: return 1 - dst[3];
    case 10: return c == 3 ? (Float4)1 : (Float4)vminnmq_f32(src[3], 1 - dst[3]);
    case 11: return constant[c];
    case 12: return 1 - constant[c];
    case 13: return constant[3];
    default: return 1 - constant[3];
    }
}
[[gnu::always_inline]] inline Float4
blendAll(uint8_t op, uint8_t from, uint8_t to, int c, const Float4 *src, const Float4 *dst, const float *constant)
{
    switch (op) {
    case 0: return src[c] * factors(from, c, src, dst, constant) + dst[c] * factors(to, c, src, dst, constant);
    case 1: return src[c] * factors(from, c, src, dst, constant) - dst[c] * factors(to, c, src, dst, constant);
    case 2: return dst[c] * factors(to, c, src, dst, constant) - src[c] * factors(from, c, src, dst, constant);
    case 3: return vminnmq_f32(src[c], dst[c]);
    default: return vmaxnmq_f32(src[c], dst[c]);
    }
}

// Four pixels of four bytes, by channel, and back.
inline void
apart(uint32x4_t v, bool blueFirst, Float4 *to)
{
    const uint32x4_t low = vdupq_n_u32(255);
    const float32x4_t top = vdupq_n_f32(255);
    to[blueFirst ? 2 : 0] = vdivq_f32(vcvtq_f32_u32(vandq_u32(v, low)), top), to[1] = vdivq_f32(vcvtq_f32_u32(vandq_u32(vshrq_n_u32(v, 8), low)), top);
    to[blueFirst ? 0 : 2] = vdivq_f32(vcvtq_f32_u32(vandq_u32(vshrq_n_u32(v, 16), low)), top), to[3] = vdivq_f32(vcvtq_f32_u32(vshrq_n_u32(v, 24)), top);
}
inline uint32x4_t
together(const Float4 *of, bool blueFirst)
{
    uint32x4_t v = vsliq_n_u32(soft_bytes(of[blueFirst ? 2 : 0]), soft_bytes(of[1]), 8);
    return vsliq_n_u32(vsliq_n_u32(v, soft_bytes(of[blueFirst ? 0 : 2]), 16), soft_bytes(of[3]), 24);
}

// What most drawing is, faster, with the general way's numbers: all of a colour into a target of four bytes.
bool
Tile::outputPlain(const SoftTarget &t, const SoftColor &how, const Output &o, const float *constant, const uint32_t *cover)
{
    const unsigned format = t.texture->format->format;
    if ((format != 70 && format != 80) || (o.element != F32 && o.element != F16)) return false;
    const bool blueFirst = format == 80;
    const size_t row = t.texture->level[t.level].row_bytes, pixel = 4 * samples;
    const float32x4_t zero = vdupq_n_f32(0), one = vdupq_n_f32(1);
    for (uint32_t i = 0; i < count; i++) {
        const uint32_t *covered = cover + i * 4;
        const uint32_t any = covered[0] | covered[1] | covered[2] | covered[3];
        if (!any) continue;
        const Quad &q = quads[i];
        Float4 src[4] = {zero, zero, zero, one};
        for (uint32_t c = 0; c < o.components && c < 4; c++)
            src[c] = o.element == F32 ? vld1q_f32(wave.reg<float>(o.reg) + c * Lanes + i * 4) : vcvt_f32_f16(vld1_f16(wave.reg<__fp16>(o.reg) + c * Lanes + i * 4));
        if (p.info.alpha_to_one) src[3] = one;
        for (int c = 0; c < 4; c++) src[c] = vminnmq_f32(vmaxnmq_f32(src[c], zero), one);
        uint32_t bits[4];
        if (!how.blends) vst1q_u32(bits, together(src, blueFirst));
        uint8_t *first = texel(t, *q.s, q.x, q.y, 0);
        for (uint32_t k = 0; k < samples; k++) {
            if (!(any >> k & 1)) continue;
            uint8_t *at[4] = {first + 4 * k, first + 4 * k + pixel, first + 4 * k + row, first + 4 * k + row + pixel};
            if (how.blends) {
                uint32_t old[4] = {};
                for (int n = 0; n < 4; n++) if (covered[n] >> k & 1) memcpy(&old[n], at[n], 4);
                Float4 dst[4], out[4];
                apart(vld1q_u32(old), blueFirst, dst);
                for (int c = 0; c < 3; c++) out[c] = blendAll(how.op, how.from, how.to, c, src, dst, constant);
                out[3] = blendAll(how.alpha_op, how.alpha_from, how.alpha_to, 3, src, dst, constant);
                vst1q_u32(bits, together(out, blueFirst));
            }
            for (int n = 0; n < 4; n++) if (covered[n] >> k & 1) memcpy(at[n], &bits[n], 4);
        }
    }
    return true;
}

void
Tile::output(uint32_t lanes, uint32_t only)
{
    uint32_t cover[Lanes] = {};
    const bool together = p.late && !p.depth && !p.stencil;  // (the tests are what they'd have been before)
    for (uint32_t left = lanes; left; left &= left - 1) {
        uint32_t l = (uint32_t)__builtin_ctz(left);
        const Quad &q = quads[l / 4];
        uint32_t c = q.cover[l & 3] & only;
        if (p.mask) c &= get(wave, *p.mask, 0, l);
        if (p.info.alpha_to_coverage && p.colors[0].color && p.colors[0].color->components == 4) {
            uint32_t bits = get(wave, *p.colors[0].color, 3, l);
            float alpha;
            memcpy(&alpha, &bits, 4);
            uint32_t n = (uint32_t)lrintf(fminf(fmaxf(alpha, 0), 1) * (float)samples);
            c &= (1u << n) - 1;
        }
        if (p.late && c && !together) {
            int32_t x = q.x + (int32_t)(l & 1), y = q.y + (int32_t)(l >> 1 & 1);
            uint32_t reference = p.stencil ? get(wave, *p.stencil, 0, l) : 0;
            for (uint32_t k = 0; k < samples; k++) {
                if (!(c >> k & 1)) continue;
                if (tests) {
                    float z;
                    if (p.depth) {
                        uint32_t bits = get(wave, *p.depth, 0, l);
                        memcpy(&z, &bits, 4);
                        z = fminf(fmaxf(z, 0), 1);
                    } else z = depthAt(*q.s, (float)x + places[k][0], (float)y + places[k][1]);
                    if (!test(*q.s, x, y, k, z, p.stencil ? &reference : nullptr)) { c &= ~(1u << k); continue; }
                }
                visible++;
            }
        }
        cover[l] = c;
    }
    for (uint32_t i = 0; together && i < count; i++) {
        uint32_t *c = cover + i * 4;
        Quad q = quads[i];
        for (int k = 0; k < 4; k++) q.cover[k] = (uint8_t)c[k];
        if (c[0] | c[1] | c[2] | c[3]) testQuad(q);
        for (int k = 0; k < 4; k++) c[k] = q.cover[k];
    }
    for (int i = 0; i < 8; i++) {
        const SoftTarget &t = d.targets.colors[i];
        const SoftColor &how = p.info.colors[i];
        const Output *o = p.colors[i].color;
        if (!t.texture || !o || !how.mask || !p.formats[i]) continue;
        const SoftFormat &f = *t.texture->format;
        bool real = f.kind == SOFT_KIND_FLOAT, blends = how.blends && real, all = (how.mask & 15) == 15;
        int limit = limits(f.format);
        float constant[4];
        for (int c = 0; c < 4; c++) constant[c] = limit == 1 ? fminf(fmaxf(state.blend[c], 0), 1) : state.blend[c];
        if (all && !p.colors[i].second && outputPlain(t, how, *o, constant, cover)) continue;
        for (uint32_t left = lanes; left; left &= left - 1) {
            uint32_t l = (uint32_t)__builtin_ctz(left);
            if (!cover[l]) continue;
            const Quad &q = quads[l / 4];
            SoftTexel src = {{0, 0, 0, 1}}, second = {{0, 0, 0, 1}};
            if (!real) src.u[3] = 1;
            for (uint32_t c = 0; c < o->components && c < 4; c++) src.u[c] = get(wave, *o, c, l);
            if (p.info.alpha_to_one && real) src.f[3] = 1;
            if (blends) {
                if (p.colors[i].second) for (uint32_t c = 0; c < p.colors[i].second->components && c < 4; c++) second.u[c] = get(wave, *p.colors[i].second, c, l);
                if (limit)
                    for (int c = 0; c < 4; c++) {
                        float least = limit == 1 ? 0 : -1;
                        src.f[c] = fminf(fmaxf(src.f[c], least), 1), second.f[c] = fminf(fmaxf(second.f[c], least), 1);
                    }
            }
            for (uint32_t k = 0; k < samples; k++) {
                if (!(cover[l] >> k & 1)) continue;
                uint8_t *at = texel(t, *q.s, q.x + (int32_t)(l & 1), q.y + (int32_t)(l >> 1 & 1), k);
                SoftTexel out = src, old;
                if (blends || !all) f.load(at, &old);
                if (blends)
                    for (int c = 0; c < 4; c++) {
                        uint8_t op = c == 3 ? how.alpha_op : how.op;
                        out.f[c] = blend(op, src.f[c], op > 2 ? 1 : factor(c == 3 ? how.alpha_from : how.from, c, src.f, old.f, second.f, constant), old.f[c],
                                         op > 2 ? 1 : factor(c == 3 ? how.alpha_to : how.to, c, src.f, old.f, second.f, constant));
                    }
                if (!all) for (int c = 0; c < 4; c++) if (!(how.mask >> (3 - c) & 1)) out.u[c] = old.u[c];
                f.store(at, &out);
            }
        }
    }
}

void
Tile::triangle(const Shape &s, int32_t x0, int32_t y0, int32_t x1, int32_t y1)
{
    constexpr int32_t Block = 8;
    const uint32_t n = s.edgeCount;
    const uint8_t full = (uint8_t)((1u << samples) - 1);
    // For each sample of a quad the least that an edge's value at the quad's corner has to be for it to be inside.
    const uint32_t each = samples == 1 ? 4 : 16;             // (four for each pixel; those that aren't there are masked)
    int64_t least[4][16];
    for (uint32_t e = 0; e < n; e++)
        for (uint32_t i = 0; i < each; i++) {
            const uint32_t pixel = samples == 1 ? i : i >> 2, k = samples == 1 ? 0 : std::min(i & 3, samples - 1);
            least[e][i] = -(s.edges[e].a * ((pixel & 1) * 256 + offsets[k][0]) + s.edges[e].b * ((pixel >> 1) * 256 + offsets[k][1]));
        }
    for (int32_t by = y0 & ~(Block - 1); by < y1; by += Block)
        for (int32_t bx = x0 & ~(Block - 1); bx < x1; bx += Block) {
            bool in = bx >= x0 && by >= y0 && bx + Block <= x1 && by + Block <= y1, out = false, whole = true;
            for (uint32_t e = 0; e < n; e++) {
                auto &g = s.edges[e];
                int64_t v = g.a * bx * 256 + g.b * by * 256 + g.c, span = Block * 256;
                if (v + std::max<int64_t>(g.a, 0) * span + std::max<int64_t>(g.b, 0) * span < 0) { out = true; break; }
                if (v + std::min<int64_t>(g.a, 0) * span + std::min<int64_t>(g.b, 0) * span < 0) whole = false;
            }
            if (out) continue;
            for (int32_t y = std::max(by, y0 & ~1); y < std::min(by + Block, y1); y += 2)
                for (int32_t x = std::max(bx, x0 & ~1); x < std::min(bx + Block, x1); x += 2) {
                    Quad q{&s, x, y, {full, full, full, full}};
                    for (int i = 0; i < 4; i++) {
                        int32_t px = x + (i & 1), py = y + (i >> 1);
                        if (!in && (px < x0 || px >= x1 || py < y0 || py >= y1)) q.cover[i] = 0;
                    }
                    if (!whole) {
                        uint64x2_t inside[8];
                        for (uint32_t i = 0; i < each / 2; i++) inside[i] = vdupq_n_u64(~0ull);
                        for (uint32_t e = 0; e < n; e++) {
                            const int64x2_t v = vdupq_n_s64(s.edges[e].a * x * 256 + s.edges[e].b * y * 256 + s.edges[e].c);
                            for (uint32_t i = 0; i < each / 2; i++) inside[i] = vandq_u64(inside[i], vcgeq_s64(v, vld1q_s64(&least[e][i * 2])));
                        }
                        for (uint32_t i = 0; i < 4; i++) {
                            if (samples == 1) { q.cover[i] &= (uint8_t)(i & 1 ? vgetq_lane_u64(inside[i / 2], 1) : vgetq_lane_u64(inside[i / 2], 0)); continue; }
                            const uint32x4_t m = vuzp1q_u32(vreinterpretq_u32_u64(inside[i * 2]), vreinterpretq_u32_u64(inside[i * 2 + 1]));
                            q.cover[i] &= (uint8_t)vaddvq_u32(vandq_u32(m, (uint32x4_t){1, 2, 4, 8}));
                        }
                    }
                    if (q.cover[0] | q.cover[1] | q.cover[2] | q.cover[3]) add(q);
                }
        }
}

// Lines a pixel wide: one pixel for each step along the longer way.
void
Tile::thin(const Shape &s, int32_t x0, int32_t y0, int32_t x1, int32_t y1)
{
    float dx = s.to[0] - s.from[0], dy = s.to[1] - s.from[1];
    bool steep = fabsf(dy) > fabsf(dx);
    int m = steep, o = !steep;                               // the way it goes, and the other
    float a = s.from[m], b = s.to[m], slope = b == a ? 0 : (s.to[o] - s.from[o]) / (b - a);
    int32_t low = steep ? y0 : x0, high = steep ? y1 : x1, otherLow = steep ? x0 : y0, otherHigh = steep ? x1 : y1;
    const uint8_t full = (uint8_t)((1u << samples) - 1);
    int32_t start = (int32_t)floorf(fminf(a, b)), end = (int32_t)floorf(fmaxf(a, b)) + 1;
    for (int32_t i = std::max(start, low) & ~1; i < std::min(end, high); i += 2) {
        int32_t at[2];
        for (int k = 0; k < 2; k++) {
            float middle = (float)(i + k) + .5f;
            float across = s.from[o] + (middle - a) * slope;
            at[k] = (int32_t)ceilf(across) - 1;              // (between two, the one before)
            // It has the pixels whose diamond (what's within half a pixel of the middle, both ways together) it leaves, but not one
            // that it only touches the corner of as it begins.
            float off = across - ((float)at[k] + .5f), way = b > a ? 1 : -1, tilt = fabsf(slope), far = (.5f + fabsf(off)) / (1 + tilt), near = .5f - fabsf(off);
            float leaves = middle + way * (off * slope * way > 0 ? near / (1 + tilt) : tilt < 1 ? fminf(far, near / (1 - tilt)) : far);
            if ((leaves - a) * way < 0 || (leaves == a && off == 0) || (b - leaves) * way < 0) at[k] = INT32_MIN;
            if (at[k] == INT32_MIN || i + k < std::max(start, low) || i + k >= std::min(end, high) || at[k] < otherLow || at[k] >= otherHigh) at[k] = INT32_MIN;
        }
        for (int k = 0; k < 2; k++) {
            if (at[k] == INT32_MIN || (k && at[0] != INT32_MIN && at[0] >> 1 == at[1] >> 1)) continue;
            Quad q{&s, 0, 0, {0, 0, 0, 0}};
            int32_t base = at[k] & ~1;
            (steep ? q.y : q.x) = i, (steep ? q.x : q.y) = base;
            for (int e = 0; e < 2; e++)
                if (at[e] != INT32_MIN && (at[e] & ~1) == base) q.cover[steep ? e * 2 + (at[e] & 1) : (at[e] & 1) * 2 + e] = full;
            add(q);
        }
    }
}

// --- the whole draw ---

// What runs fragment functions on one CPU: a wave for each function, made ready once however many draws it's for.
struct Painter {
    struct Ready { const SoftArguments *bound; Wave wave; };
    std::vector<std::unique_ptr<Ready>> all;
    Wave none;
    Wave &wave(const Drawing &d)
    {
        if (!d.p.fragment) return none;
        Ready *r = nullptr;
        for (auto &other : all) if (other->wave.program == d.fragmentShared.program) r = other.get();
        if (!r) {
            r = all.emplace_back(new Ready{nullptr, {}}).get();
            r->wave.prepare(&d.fragmentShared);
        } else if (r->wave.shared != &d.fragmentShared) {
            r->wave.shared = &d.fragmentShared;
            std::fill(r->wave.caches.begin(), r->wave.caches.end(), RangeCache{1, 0});
        }
        if (r->bound != d.fragmentArguments) bind(r->wave, *(r->bound = d.fragmentArguments), nullptr);
        return r->wave;
    }
};

// The shapes of some draws, in their order: each tile has all of its own from first to last, and tiles are side by side.
void
paint(const std::vector<Drawing *> &draws, const SoftTargets &targets)
{
    struct Part { Drawing *draw; uint32_t shape; };
    uint32_t across = (targets.width + TileSize - 1) / TileSize, down = (targets.height + TileSize - 1) / TileSize;
    std::vector<std::vector<Part>> bins((size_t)across * down * targets.layers);
    std::vector<uint32_t> used;
    for (Drawing *d : draws)
        for (uint32_t i = 0; i < d->shapes.size(); i++) {
            const Shape &s = d->shapes[i];
            for (int32_t y = s.top / TileSize; y <= (s.bottom - 1) / TileSize; y++)
                for (int32_t x = s.left / TileSize; x <= (s.right - 1) / TileSize; x++) {
                    uint32_t b = (s.layer * down + (uint32_t)y) * across + (uint32_t)x;
                    if (bins[b].empty()) used.push_back(b);
                    bins[b].push_back({d, i});
                }
        }
    std::atomic<bool> stopped{false};
    inParallel(used.size(), [&](const std::function<bool(size_t &)> &next) {
        Painter painter;
        std::optional<Tile> tile;
        auto leave = [&] {
            if (!tile) return;
            tile->flush();
            if (tile->state.visible) tile->d.visible += tile->visible;
            if (tile->d.fragmentShared.stopped) stopped = true;
            tile.reset();
        };
        size_t i;
        while (!stopped && next(i)) {
            uint32_t b = used[i];
            int32_t x = (int32_t)(b % across) * TileSize, y = (int32_t)(b / across % down) * TileSize;
            for (const Part &part : bins[b]) {
                if (!tile || &tile->d != part.draw) {
                    leave();
                    if (stopped) break;
                    tile.emplace(*part.draw, painter.wave(*part.draw));
                }
                const Shape &s = part.draw->shapes[part.shape];
                int32_t x0 = std::max(s.left, x), y0 = std::max(s.top, y), x1 = std::min(s.right, x + TileSize), y1 = std::min(s.bottom, y + TileSize);
                if (s.thin) tile->thin(s, x0, y0, x1, y1); else tile->triangle(s, x0, y0, x1, y1);
            }
            if (tile) tile->flush();
        }
        leave();
    });
}

void
Drawing::flush()
{
    if (vertices.empty()) return;
    shade();
    if (p.info.rasterizes && !primitives.empty() && !vertexShared.stopped) {
        // Set up some at a time, side by side, and put together in order.
        constexpr size_t Some = 256;
        std::vector<std::vector<Shape>> parts((primitives.size() + Some - 1) / Some);
        inParallel(parts.size(), [&](const std::function<bool(size_t &)> &next) {
            size_t i;
            while (next(i))
                for (size_t k = i * Some; k < std::min((i + 1) * Some, primitives.size()); k++) setUp(primitives[k], parts[i]);
        });
        shapes.clear();
        for (auto &part : parts) shapes.insert(shapes.end(), part.begin(), part.end());
        if (!waits) paint({this}, targets);
    }
    vertices.clear(), primitives.clear(), places.clear();
}

constexpr size_t MostVertices = 1 << 15;                     // at a time

// Patches: each becomes the triangles its factors ask for.
void
Drawing::runPatches()
{
    Tessellator tessellator(p.info, call.factor_scale);
    // Memory the app has given, or nothing where there's none.
    struct Reader {
        uint64_t start = 1, end = 0;
        const uint8_t *at(uint64_t from, uint64_t n)
        {
            if (from >= start && from + n <= end) return (const uint8_t *)from;
            start = from, end = from + soft_memory_left(from);
            return from && from + n <= end ? (const uint8_t *)from : nullptr;
        }
    } factors, indices;
    size_t bytes = factorBytes(p.info);
    uint8_t step = p.info.factor_step;                       // for all; a patch; an instance; both
    for (uint32_t n = 0; n < call.instances; n++)
        for (uint32_t i = 0; i < call.count; i++) {
            uint32_t which = call.start + i, id = which;
            if (call.patch_indices) {
                const uint8_t *from = indices.at(call.patch_indices + (uint64_t)which * 4, 4);
                if (from) memcpy(&id, from, 4); else id = 0;
            }
            uint64_t from = call.factors + (step == 2 || step == 3 ? (uint64_t)(call.base_instance + n) * call.factor_stride : 0) + (step == 1 || step == 3 ? which * bytes : 0);
            const uint8_t *f = factors.at(from, bytes);
            if (!f) continue;
            const Tessellated &t = tessellator.patch(f);
            uint32_t first = (uint32_t)vertices.size();
            if (!p.info.rasterizes) {
                for (auto &q : t.triangles)
                    for (uint32_t v : q) vertices.push_back({id, call.base_instance + n}), places.push_back(t.places[v]);
            } else {
                for (auto &v : t.places) vertices.push_back({id, call.base_instance + n}), places.push_back(v);
                for (auto &q : t.triangles) primitives.push_back({{first + q[0], first + q[1], first + q[2]}, which});     // (primitive_id counts patches)
            }
            if (vertices.size() >= MostVertices || primitives.size() >= MostVertices) flush();
        }
    flush();
}

// Which vertices make up which primitives.
void
Drawing::run()
{
    if (p.info.patch) return runPatches();
    auto indexAt = [&](uint32_t i, bool &restart) -> uint32_t {
        if (!call.index_bytes) return call.start + i;
        uint32_t v = 0;
        memcpy(&v, call.indices + (size_t)i * call.index_bytes, call.index_bytes);
        restart = v == (call.index_bytes == 2 ? 0xffffu : ~0u);
        return v + (uint32_t)call.base_vertex;
    };
    // An instance's primitives as places in the list of indices; put into batches with each vertex in there once.
    bool strip = call.primitive == 2 || call.primitive == 4;
    std::vector<Primitive> own;
    if (!strip) {
        uint32_t per = points ? 1 : lines ? 2 : 3;
        for (uint32_t i = 0; i + per <= call.count; i += per) own.push_back({{i, i + (per > 1), i + (per > 2) * 2}, i / per});
    } else {
        uint32_t id = 0, since = 0;
        for (uint32_t i = 0; i < call.count; i++) {
            bool restart = false;
            indexAt(i, restart);
            if (restart) { since = 0; continue; }
            since++;
            if (lines && since > 1) own.push_back({{i - 1, i, i}, id++});
            if (!lines && since > 2) {
                bool odd = !(since & 1);                     // (every other one goes round the other way)
                own.push_back({{i - 2, odd ? i : i - 1, odd ? i - 1 : i}, id++});
            }
        }
    }
    bool rasterizes = p.info.rasterizes;
    if (!rasterizes) {
        // Every vertex runs once.
        for (uint32_t n = 0; n < call.instances; n++)
            for (uint32_t i = 0; i < call.count; i++) {
                bool restart = false;
                uint32_t v = indexAt(i, restart);
                if (restart && strip) continue;
                vertices.push_back({v, call.base_instance + n});
                if (vertices.size() >= MostVertices) flush();
            }
        flush();
        return;
    }
    std::unordered_map<uint32_t, uint32_t> seen;
    std::vector<uint32_t> direct;                            // (for indices that lie close together)
    uint32_t least = ~0u, most = 0;
    for (auto &q : own)
        for (int k = 0; k < (points ? 1 : lines ? 2 : 3); k++) {
            bool restart = false;
            q.v[k] = indexAt(q.v[k], restart);
            least = std::min(least, q.v[k]), most = std::max(most, q.v[k]);
        }
    bool close = !own.empty() && most - least < 4 * own.size() + 1024;
    if (close) direct.assign(most - least + 1, ~0u);
    size_t corners = points ? 1 : lines ? 2 : 3;
    for (uint32_t n = 0; n < call.instances; n++) {
        std::vector<uint32_t> touched;
        auto forget = [&]() {
            if (close) for (uint32_t t : touched) direct[t] = ~0u;
            touched.clear(), seen.clear();
        };
        for (auto &q : own) {
            Primitive out{{0, 0, 0}, q.id};
            for (size_t k = 0; k < corners; k++) {
                uint32_t v = q.v[k], *slot = close ? &direct[v - least] : &seen.try_emplace(v, ~0u).first->second;
                if (*slot == ~0u) {
                    *slot = (uint32_t)vertices.size();
                    if (close) touched.push_back(v - least);
                    vertices.push_back({v, call.base_instance + n});
                }
                out.v[k] = *slot;
            }
            primitives.push_back(out);
            if (vertices.size() >= MostVertices || primitives.size() >= MostVertices) flush(), forget();
        }
        forget();
    }
    flush();
}

}  // namespace

struct SoftDraws {
    struct One {
        SoftDrawCall call;
        std::unique_ptr<SoftArguments[]> arguments;          // copies, if they don't last
        std::optional<Drawing> drawing;
    };
    const SoftTargets &targets;
    std::vector<std::unique_ptr<One>> waiting = {};
    uint64_t vertices = 0;                                   // of those

    bool finish()
    {
        if (waiting.empty()) return true;
        FlushDenormals flush;
        bool well = true;
        inParallel(waiting.size(), [&](const std::function<bool(size_t &)> &next) {
            size_t i;
            while (next(i)) waiting[i]->drawing->run();
        });
        std::vector<Drawing *> all;
        for (auto &one : waiting) all.push_back(&*one->drawing);
        paint(all, targets);
        for (Drawing *d : all) {
            if (d->state.visible) *d->state.visible += d->visible;
            well = well && !d->vertexShared.stopped && !d->fragmentShared.stopped;
        }
        waiting.clear(), vertices = 0;
        return well;
    }
};

SoftDraws *soft_draws_new(const SoftTargets *targets) { return new SoftDraws{*targets}; }
void soft_draws_free(SoftDraws *d) { delete d; }
bool soft_draws_finish(SoftDraws *d) { return d->finish(); }

bool
soft_draws_add(SoftDraws *all, const SoftPipeline *pipeline, const SoftDrawState *state, const SoftArguments *vertex, const SoftArguments *fragment, const SoftDrawCall *call,
               bool lasts)
{
    if (!call->count || !call->instances) return true;
    // Small ones wait for others, to be shared out together. Not those that write to memory, which others may read; nor what's many
    // vertices by itself.
    uint64_t vertices = (uint64_t)call->count * call->instances;
    bool waits = pipeline->info.rasterizes && !pipeline->info.patch && vertices < MostVertices && !pipeline->vertex->writes && !(pipeline->fragment && pipeline->fragment->writes);
    if ((!waits || all->vertices + vertices > 2 * MostVertices) && !all->finish()) return false;
    auto one = std::make_unique<SoftDraws::One>();
    one->call = *call;
    if (waits && !lasts) {
        one->arguments.reset(new SoftArguments[2]{*vertex, *fragment});
        vertex = &one->arguments[0], fragment = &one->arguments[1];
    }
    FlushDenormals flush;
    Drawing &d = one->drawing.emplace(*pipeline, all->targets, *state, *vertex, fragment, one->call, pipeline->vertex, pipeline->fragment ? pipeline->fragment : pipeline->vertex);
    d.vertexShared.arguments = {(uint64_t)vertex, (uint64_t)(vertex + 1)};
    d.fragmentShared.arguments = {(uint64_t)fragment, (uint64_t)(fragment + 1)};
    d.points = !pipeline->info.patch && call->primitive == 0, d.lines = !pipeline->info.patch && (call->primitive == 1 || call->primitive == 2);
    d.clipCount = pipeline->clip ? std::min(pipeline->clip->components, 8u) : 0;
    d.waits = waits;
    if (waits) {
        all->waiting.push_back(std::move(one)), all->vertices += vertices;
        return true;
    }
    d.run();
    if (state->visible) *state->visible += d.visible;
    return !d.vertexShared.stopped && !d.fragmentShared.stopped;
}

void
soft_clear(const SoftTarget *t, uint32_t width, uint32_t height, uint32_t layers, const SoftTexel *value)
{
    const SoftTexture &x = *t->texture;
    uint32_t bytes = x.format->bytes;
    bool combined = bytes == 8 && (x.format->kind == SOFT_KIND_DEPTH_STENCIL || x.format->format == 261 || x.format->kind == SOFT_KIND_STENCIL);
    inParallel((size_t)height * layers, [&](const std::function<bool(size_t &)> &next) {
        size_t i;
        while (next(i)) {
            uint8_t *row = soft_texel(&x, t->level, t->slice + (uint32_t)(i / height), 0, (uint32_t)(i % height), t->plane, 0);
            size_t n = (size_t)width * x.samples;
            if (combined) {                                  // (what's cleared shares its texels with what isn't)
                for (size_t k = 0; k < n; k++) x.format->store(row + k * bytes, value);
                continue;
            }
            x.format->store(row, value);
            if (x.format->format == 250) {
                uint16_t down = (uint16_t)(fminf(fmaxf(value->f[0], 0), 1) * 65535);
                memcpy(row, &down, 2);
            }
            for (size_t done = bytes; done < n * bytes;) {
                size_t more = std::min(done, n * bytes - done);
                memcpy(row + done, row, more);
                done += more;
            }
        }
    });
}

void
soft_resolve(const SoftTarget *from, const SoftTarget *to, uint32_t width, uint32_t height, uint32_t layers, int filter, const SoftTarget *by)
{
    const SoftTexture &a = *from->texture, &b = *to->texture;
    uint8_t kind = a.format->kind;
    const bool plain = a.format == b.format && (a.format->format == 70 || a.format->format == 80) && (a.samples == 2 || a.samples == 4) && !by;
    inParallel((size_t)height * layers, [&](const std::function<bool(size_t &)> &next) {
        size_t i;
        while (next(i)) {
            if (plain) {
                const uint32_t layer = (uint32_t)(i / height), y = (uint32_t)(i % height);
                const uint8_t *in = soft_texel(&a, from->level, from->slice + layer, 0, y, from->plane, 0);
                uint8_t *out = soft_texel(&b, to->level, to->slice + layer, 0, y, to->plane, 0);
                for (uint32_t x = 0; x < width; x++, in += 4 * a.samples, out += 4) {
                    uint32_t v[4] = {};
                    memcpy(v, in, 4 * a.samples);
                    // (samples that are the same stay what they are)
                    if (v[1] == v[0] && (a.samples == 2 || (v[2] == v[0] && v[3] == v[0]))) { memcpy(out, v, 4); continue; }
                    Float4 sum = 0;
                    for (uint32_t k = 0; k < a.samples; k++)
                        sum += (Float4)vdivq_f32(vcvtq_f32_u32(vmovl_u16(vget_low_u16(vmovl_u8(vreinterpret_u8_u32(vdup_n_u32(v[k])))))), vdupq_n_f32(255));
                    uint16x4_t half = vmovn_u32(soft_bytes(sum / (float)a.samples));
                    uint32_t bits = vget_lane_u32(vreinterpret_u32_u8(vmovn_u16(vcombine_u16(half, half))), 0);
                    memcpy(out, &bits, 4);
                }
                continue;
            }
            for (uint32_t x = 0; x < width; x++) {
                uint32_t layer = (uint32_t)(i / height), y = (uint32_t)(i % height);
                SoftTexel sum, v;
                uint32_t which = 0;
                if (by && filter) {                          // (the sample the depth is taken from: of equals the last for the least, the first for the most, as the M4 does)
                    float best = 0;
                    for (uint32_t k = 0; k < a.samples; k++) {
                        by->texture->format->load(soft_texel(by->texture, by->level, by->slice + layer, x, y, by->plane, k), &v);
                        if (!k || (filter == 1 ? v.f[0] <= best : v.f[0] > best)) best = v.f[0], which = k;
                    }
                }
                a.format->load(soft_texel(&a, from->level, from->slice + layer, x, y, from->plane, which), &sum);
                for (uint32_t k = 1; k < a.samples && (kind == SOFT_KIND_FLOAT || (filter && !by)); k++) {
                    a.format->load(soft_texel(&a, from->level, from->slice + layer, x, y, from->plane, k), &v);
                    if (kind == SOFT_KIND_FLOAT) for (int c = 0; c < 4; c++) sum.f[c] += v.f[c];
                    else if (kind == SOFT_KIND_DEPTH || kind == SOFT_KIND_DEPTH_STENCIL) sum.f[0] = filter == 1 ? fminf(sum.f[0], v.f[0]) : fmaxf(sum.f[0], v.f[0]);
                }
                if (kind == SOFT_KIND_FLOAT) for (int c = 0; c < 4; c++) sum.f[c] /= a.samples;
                b.format->store(soft_texel(&b, to->level, to->slice + layer, x, y, to->plane, 0), &sum);
            }
        }
    });
}
