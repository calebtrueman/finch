// SPDX-License-Identifier: MIT OR Apache-2.0
// Shaders as the software device runs them. A function of an AIR module, with its
// function constants given, becomes a list of instructions (program.cpp), each a C++ function
// that works on 32 threads at once: a wave (exec.cpp, sample.cpp). Threads that went another way are
// masked out and catch up at the first block all of them get to.
//
// A register is an array: for each component of a value, 32 elements, one a thread. Constants
// are registers too, filled when a register file is made. Pointers are plain addresses, and
// each load and store is checked against the memory shaders may reach.
#pragma once
#include "air.h"
#include "memory.h"
#include <atomic>
#include <functional>

namespace air {

constexpr uint32_t Lanes = 32;
constexpr uint32_t AllLanes = 0xffffffff;

enum Element : uint8_t { I1, I8, I16, I32, I64, F16, F32, ElementCount };
constexpr uint32_t elementSizes[ElementCount] = {1, 1, 2, 4, 8, 2, 4};
Element elementOf(const Type *t);

struct Wave;
struct Instr;
using Handler = void (*)(Wave &, const Instr &);

struct Instr {
    Handler run;
    uint32_t dst, a, b, c;           // where in the register file
    uint32_t n;                      // elements to work on (components × 32), or bytes
    uint32_t aux;                    // a memory cache's number, or where in the program's lists more is
    int64_t imm, imm2;
};

struct Edge { uint32_t to; uint32_t start, end; };           // the instructions to run on the way

struct Code {
    enum End : uint8_t { Jump, Branch, Switch, Stop, Barrier } end = Stop;
    uint8_t condSize = 0;
    bool writes = false;             // to memory other threads may read
    uint32_t start = 0, finish = 0;  // instructions
    uint32_t cond = 0;
    std::vector<Edge> edges;         // Branch: when true, then when false; Switch: the default first
    std::vector<uint64_t> cases;
};

struct Argument {
    const char *kind;                // as AIR's metadata names it: "air.buffer", "air.thread_position_in_grid"...
    const Metadata *node;            // null: a function constant turned it off
    uint32_t location = 0, count = 1, space = 0;
    uint32_t reg = 0, components = 0;
    Element element = I32;
    bool array = false;              // of textures or samplers
};
// What a control point has, of a structure's that a vertex function of patches takes.
struct PointMember { const Metadata *node; uint32_t location; bool there; };
struct Output {
    const Metadata *node;
    uint32_t reg = 0, components = 0;
    Element element = F32;
};

// How an instruction works on a texture: which of its operands are there, in the program's lists.
struct TextureOp {
    enum Kind : uint8_t { Sample, Compare, Gather, GatherCompare, Read, Write, Atomic, Width, Height, Depth, Levels, Samples, Slices, IsNull, LOD } kind;
    uint8_t dimensions = 2;          // of coordinates
    bool array = false, cube = false, multisampled = false, depth = false, buffer = false;
    bool gradient = false, clamped = false;
    char atomic = 0;
    Element element = F32;           // of texels
    uint32_t components = 4;
    static constexpr uint32_t None = ~0u;
    uint32_t texture = None, sampler = None, coord = None, slice = None, face = None, offset = None, reference = None, explicitLevel = None, level = None,
             minLod = None, dx = None, dy = None, expected = None, component = None, sample = None, value = None, value2 = None;
};

struct FunctionConstant { bool defined = false; uint8_t bytes[32] = {}; };
using FunctionConstants = std::function<FunctionConstant(const char *name, uint32_t index)>;

struct Program {
    std::vector<Instr> code;
    std::vector<Code> blocks;
    std::vector<uint32_t> lists;
    std::vector<TextureOp> textures;
    std::vector<Argument> arguments;
    std::vector<Output> outputs;     // (nothing said of those a function constant leaves out)
    std::vector<std::unique_ptr<Metadata>> made;
    std::map<const Function *, std::vector<PointMember>> points;     // by the function that answers one
    std::vector<uint8_t> constants;  // the start of each register file
    uint32_t registers = 0;          // bytes in a register file
    uint32_t caches = 0;
    uint32_t stack = 0;              // bytes a thread has for its variables
    uint32_t threadgroup = 0;        // bytes of threadgroup variables
    std::vector<uint64_t> globals;   // the memory of constants and program variables
    std::vector<uint64_t> samplers;  // handles
    std::vector<std::unique_ptr<SoftSampler>> samplerStates;
    bool barriers = false, discards = false, derivatives = false, writes = false, simd = false;
    bool earlyFragmentTests = false;
    uint32_t requiredThreads[3] = {0, 0, 0}, maxThreads = 0;
    const Metadata *node = nullptr;
    std::shared_ptr<Module> module;
    std::vector<std::shared_ptr<Module>> linked;     // the modules of libraries that it uses
    ~Program();
};

using Modules = std::vector<std::shared_ptr<Module>>;
// A [[visible]] function linked with a pipeline. A pointer to one is its number in the pipeline's list, from 1 on. One with constants of its own has a module of its own.
struct Callable {
    std::shared_ptr<Module> module;
    const Function *function;
    std::string name;
    FunctionConstants constants;
};
// A function calls some that no library has.
struct Undefined : Error { using Error::Error; };
// The same for [[visible]] ones.
struct NotLoaded : Error { using Error::Error; };
// Throws Error for what can't be run, and says what that is. What the function's module only names is looked for in the
// libraries, the first that has it.
std::unique_ptr<Program> compile(std::shared_ptr<Module> module, const Function *function, const Metadata *node, const FunctionConstants &constants, const Modules &libraries = {},
                                 const std::vector<Callable> &callables = {}, unsigned depth = 1 /* of calls through pointers */);

// --- running ---

struct RangeCache { uint64_t start, end; };

// What waves of one dispatch or draw share.
struct Shared {
    const Program *program;
    std::vector<SoftRange> ranges;   // sorted
    SoftRange own;                   // the program's constants and variables
    SoftRange arguments{};           // (arrays of textures are read from there)
    mutable std::atomic<bool> stopped{false};                // something ran for too long: the rest isn't run
    SoftRun *run = running();                                // (it may have a limit)
    static SoftRun *running();
    // Looked at between waves.
    bool ended() const
    {
        if (!stopped && run && soft_run_over(run)) stopped = true;
        return stopped;
    }
    Shared(const Program *p) : program(p), ranges(soft_memory_ranges()),
                               own{(uint64_t)p->globals.data(), (uint64_t)(p->globals.data() + p->globals.size())} {}
};

// What a wave of pixels can ask while it runs.
struct Wave;
struct Pixels {
    uint32_t samples = 1;
    const float (*places)[2] = nullptr;                      // of samples in a pixel
    // Values between the vertices, at the middle ('c'), a covered place ('d'), samples ('s') or offsets ('o').
    virtual void interpolate(const Wave &w, const uint64_t *inputs, char where, bool straight, const void *at, uint32_t components, float *out) = 0;
protected:
    ~Pixels() = default;
};

// What a wave of a patch's vertices can ask: a member of a control point, or how many points there are.
struct Patches {
    virtual void point(Wave &w, const Instr &i) = 0;
    uint32_t points = 0;
protected:
    ~Patches() = default;
};

struct Wave {
    const Program *program;
    const Shared *shared;
    uint8_t *regs;
    uint32_t mask = 0;               // the threads running this block
    uint32_t live = 0;               // the threads there are
    uint32_t helpers = 0;            // of those, the ones that write nothing
    Pixels *pixels = nullptr;
    Patches *patches = nullptr;
    bool quads = false;              // threads are in quads, and derivatives make sense
    uint8_t *stack = nullptr, *threadgroup = nullptr;
    uint64_t threadgroupSize = 0;
    std::vector<uint32_t> pending;   // a mask for each block
    std::vector<RangeCache> caches;
    std::vector<uint8_t> memory, stackMemory;
    uint32_t next = 0, turns = 0;    // (loops gone around, by which the time is looked at)
    uint64_t began = 0, looks = 0;   // (and how often it was)
    bool wrote = false;              // since then
    std::vector<uint8_t> before;     // what all registers were then
    bool late();

    // Registers of its own, with the constants in them.
    void prepare(const Shared *s);
    void begin(uint32_t lanes, uint32_t helper = 0);
    // Runs until all threads have stopped, or are at a barrier (false).
    bool run();
    template <class T> T *reg(uint32_t at) const { return (T *)(regs + at); }
    std::vector<std::pair<uint32_t, uint32_t>> waiting;      // at barriers: the block after it, and which threads
    // Whether shaders may use a range of memory, looking first where the instruction with this number did last.
    bool reach(uint32_t cache, uint64_t from, uint64_t to)
    {
        RangeCache &c = caches[cache];
        return (from >= c.start && to <= c.end && from <= to) || find(c, from, to);
    }
    bool find(RangeCache &c, uint64_t from, uint64_t to);
    uint32_t writers() const { return mask & ~helpers; }
};

// --- instructions, by what they do ---

Handler binaryHandler(uint32_t code, Element e);
Handler castHandler(uint32_t code, Element from, Element to);
Handler convertHandler(char fromKind, Element from, char toKind, Element to);
Handler compareHandler(uint32_t predicate, Element e);
Handler mathHandler(const std::string &name, Element e, size_t operands);
Handler groupHandler(const std::string &name, Element e, bool quad);
Handler atomicHandler(const std::string &name, Element e);
Handler packHandler(const std::string &name, bool pack, Element e);
Handler textureHandler(const TextureOp &op);
Handler commandHandler(const std::string &name, size_t operands, int64_t &verb);
Handler loadHandler(uint32_t size), storeHandler(uint32_t size);
Handler moveHandler(uint32_t size);                          // for the running threads only
extern const Handler copyBytes, selectBytes[4], selectSame[4], addressOf, threadgroupAddress, stackAddress, reinterpret, dotF16, dotF32, anyOf, allOf,
    discard, tooDeep, helperThread, copyMemory, fillMemory, signExtend, extractDynamic[4], insertDynamic[4], matrixMultiply[2][2][2] /* what comes out, and what goes in: half, float */,
    sampleCount, samplePlace, interpolateAt, controlPoint, controlPoints, matrixDiagonal16, matrixDiagonal32, matrixLoad16, matrixLoad32, matrixStore16, matrixStore32;

// What a sampler's word stands for: a handle, or with the last bit set what a `constexpr sampler` does, as another library's function was given it. Good until the thread has asked for four others.
const SoftSampler *samplerOf(uint64_t word);

}  // namespace air
