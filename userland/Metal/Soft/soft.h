/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Finch's software Metal device, the C interface of its engine (docs/design/METAL.md):
 * pixel formats and textures as they lie in memory, what shaders may reach, AIR
 * modules and the programs made from them, and running those over a grid of threads.
 * The Objective-C objects apps see (../MTLSoft*.m) sit on top of it.
 */
#ifndef FINCH_METAL_SOFT_H
#define FINCH_METAL_SOFT_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

/* --- pixel formats (formats.cpp) --- */

enum { SOFT_KIND_NONE, SOFT_KIND_FLOAT, SOFT_KIND_UINT, SOFT_KIND_SINT, SOFT_KIND_DEPTH, SOFT_KIND_STENCIL, SOFT_KIND_DEPTH_STENCIL };

/* A texel in the four 32-bit channels shaders see: floats, or integers for the integer kinds. */
typedef union { float f[4]; uint32_t u[4]; int32_t i[4]; } SoftTexel;

typedef struct {
    uint16_t format;             /* MTLPixelFormat */
    uint8_t kind, bytes, srgb;   /* bytes a texel, or a block */
    void (*load)(const uint8_t *from, SoftTexel *to);
    void (*store)(uint8_t *to, const SoftTexel *from);
    /* Compressed ones (compressed.cpp) have these, and neither of the two above. */
    uint8_t block_width, block_height;
    void (*decode)(const uint8_t *block, SoftTexel *texels);
} SoftFormat;

/* NULL for a format the software device doesn't have. */
const SoftFormat *soft_format(unsigned format);
/* A texel of a compressed format's block. */
void soft_compressed_texel(const SoftFormat *format, const uint8_t *block, unsigned x, unsigned y, SoftTexel *to);
/* How many blocks (or texels) a length has, whole or not. */
static inline uint32_t soft_columns(const SoftFormat *f, uint32_t width) { return f->block_width ? (width + f->block_width - 1) / f->block_width : width; }
static inline uint32_t soft_rows(const SoftFormat *f, uint32_t height) { return f->block_height ? (height + f->block_height - 1) / f->block_height : height; }

/* --- textures --- */

#define SOFT_MAX_LEVELS 15
typedef struct {
    uint64_t offset;             /* from the start of a slice */
    uint64_t row_bytes, image_bytes;
    uint32_t width, height, depth;
} SoftLevel;

typedef struct {
    uint8_t *base;               /* the first slice; NULL has nothing behind it */
    const SoftFormat *format;
    uint8_t type, samples;       /* MTLTextureType */
    uint8_t swizzle[4];          /* MTLTextureSwizzle */
    bool swizzled;
    uint32_t levels, slices;     /* slices: faces counted, for cubes */
    uint64_t slice_bytes;
    SoftLevel level[SOFT_MAX_LEVELS];
} SoftTexture;

/* Lays out the levels a texture has (type, samples, levels, slices and format set) from the size of
   its first; answers its bytes. */
uint64_t soft_texture_layout(SoftTexture *t, uint32_t width, uint32_t height, uint32_t depth);

/* (in a compressed texture x and y count blocks) */
static inline uint8_t *
soft_texel(const SoftTexture *t, uint32_t level, uint32_t slice, uint32_t x, uint32_t y, uint32_t z, uint32_t sample)
{
    const SoftLevel *l = &t->level[level];
    return t->base + slice * t->slice_bytes + l->offset + z * l->image_bytes + y * l->row_bytes +
           ((uint64_t)x * t->samples + sample) * t->format->bytes;
}

/* What a shader reads at a texel, of any format. */
static inline void
soft_load(const SoftTexture *t, uint32_t level, uint32_t slice, uint32_t x, uint32_t y, uint32_t z, uint32_t sample, SoftTexel *to)
{
    const SoftFormat *f = t->format;
    if (!f->decode)
        f->load(soft_texel(t, level, slice, x, y, z, sample), to);
    else
        soft_compressed_texel(f, soft_texel(t, level, slice, x / f->block_width, y / f->block_height, z, 0), x % f->block_width, y % f->block_height, to);
}

/* Each level after the first from the one before it, filtered. */
void soft_generate_mipmaps(const SoftTexture *t);

/* --- samplers --- */

typedef struct {
    uint8_t min, mag, mip;       /* MTLSamplerMinMagFilter, MTLSamplerMipFilter */
    uint8_t s, t, r;             /* MTLSamplerAddressMode */
    uint8_t border, compare, reduction, anisotropy;
    bool normalized, compares;
    float lod_min, lod_max, lod_bias;
} SoftSampler;

/* --- what shaders reach --- */

/* Handles, for textures, samplers and other objects: what an argument buffer stores
   and gpuResourceID answers. Never 0; one that isn't live is nothing (NULL). */
enum { SOFT_HANDLE_TEXTURE = 1, SOFT_HANDLE_SAMPLER, SOFT_HANDLE_DEPTH_STENCIL, SOFT_HANDLE_COMMANDS, SOFT_HANDLE_RENDER_PIPELINE, SOFT_HANDLE_COMPUTE_PIPELINE };
uint64_t soft_handle_new(int kind, const void *object);
void soft_handle_free(uint64_t handle);
const void *soft_handle_get(uint64_t handle, int kind);

/* What an encoder has set for a shader's stage, by index: addresses of buffers, handles
   of textures and samplers, lengths of threadgroup memory. */
typedef struct {
    uint64_t buffers[31], textures[128], samplers[16];
    uint64_t starts[31];         /* buffers without their offsets */
    uint32_t strides[31];        /* a vertex buffer's own stride, or ~0 for its layout's */
    uint32_t threadgroup[31];
} SoftArguments;

/* The memory shaders may read and write through pointers (buffers' addresses are their
   GPU addresses). Outside of it, reads give 0 and writes do nothing. */
void soft_memory_add(const void *start, size_t length);
void soft_memory_remove(const void *start);
/* How many bytes they may reach from an address on. */
uint64_t soft_memory_left(uint64_t address);

/* --- shaders (bitcode.cpp, program.cpp) --- */

/* An AIR module, and what its metadata says: a tree of nodes, strings and numbers. */
typedef struct SoftModule SoftModule;
typedef struct SoftMeta SoftMeta;
SoftModule *soft_module_new(const void *air, size_t length, char *error, size_t error_size);
void soft_module_free(SoftModule *module);
/* What's listed under a name ("air.kernel"), or NULL past its end. */
/* Whether some function asks if a function constant has a value: it can do without. */
bool soft_module_asks(const SoftModule *module, const SoftMeta *constant);
/* The names of functions other modules may call; NULL after the last. */
const char *soft_module_exported(const SoftModule *module, unsigned i);
const SoftMeta *soft_module_named(const SoftModule *module, const char *name, unsigned i);
unsigned soft_meta_count(const SoftMeta *node);
const SoftMeta *soft_meta_at(const SoftMeta *node, unsigned i);   /* or NULL */
const char *soft_meta_text(const SoftMeta *node, unsigned i);     /* "" when that isn't a string */
/* The name of the function a node is about, or "". */
const char *soft_meta_function(const SoftMeta *node);
int64_t soft_meta_number(const SoftMeta *node, unsigned i);       /* 0 when that isn't a number */

/* A function made ready to run, with the values of its function constants (which may be left undefined:
   the answer is false). NULL, and what's wrong, when there's something it can't run. */
typedef struct SoftProgram SoftProgram;
typedef bool (*SoftConstant)(void *context, const char *name, unsigned index, uint8_t value[32]);
/* Functions the module only names are looked for in libraries, in their order. Answers whether any is missing everywhere. */
typedef struct SoftCallable {        /* a [[visible]] function that's linked with a pipeline */
    SoftModule *module;
    const SoftMeta *function;
    const char *name;            /* what it's called by */
    SoftConstant constant;
    void *context;
} SoftCallable;
typedef struct SoftLinks {
    SoftModule *const *modules;
    unsigned count;
    const SoftCallable *callables;   /* what a table holds is a function's number here, from 1 on; 0 is none */
    unsigned callable_count, depth;  /* (of calls through pointers) */
    bool undefined, not_loaded;      /* (written) */
} SoftLinks;
SoftProgram *soft_program_new(SoftModule *module, const SoftMeta *function, SoftConstant constant, void *context, SoftLinks *links, char *error, size_t error_size);
void soft_program_free(SoftProgram *program);
/* Whether a parameter is there: those that depend on a function constant may not be. */
bool soft_program_has_argument(const SoftProgram *program, unsigned i);
unsigned soft_program_threadgroup_bytes(const SoftProgram *program);
unsigned soft_program_max_threads(const SoftProgram *program);    /* 0: it doesn't say */

/* --- compute (dispatch.cpp) --- */

/* Where attributes come from: vertex functions' and kernels'. */
typedef struct { uint8_t format; uint8_t buffer; uint32_t offset; } SoftAttribute;       /* MTLVertexFormat, MTLAttributeFormat; 0: not there */
typedef struct { uint32_t stride, step, rate; } SoftLayout;                              /* MTLVertexStepFunction, MTLStepFunction */
typedef struct {
    SoftAttribute attributes[31];
    SoftLayout layouts[31];
    uint8_t index_bytes, index_buffer;
} SoftStageIn;

#define SOFT_WAVE 32                 /* threads that run together: a SIMD group */
typedef struct {
    uint32_t threads[3];         /* in the whole grid */
    uint32_t group[3];           /* in a threadgroup; those at the grid's end may have fewer */
    uint32_t origin[3], size[3]; /* the stage-in region */
    const SoftStageIn *stage_in; /* or NULL */
} SoftGrid;
/* What's wrong when a kernel gets its attributes from there (NULL: from nowhere): false, and it's said. */
bool soft_program_check_stage_in(const SoftProgram *program, const SoftStageIn *in, char *error, size_t error_size);
/* How long work may go on, and on which threads it's shared out. What a thread starts is under what it was given last. */
typedef struct {
    void *threads;               /* a concurrent dispatch queue; NULL: any */
    uint64_t until;              /* CLOCK_UPTIME_RAW, in ns; 0: there's no limit. (What never ends is found all the same, if it can be.) */
    bool over;                   /* (written) */
    bool deep;                   /* (written) because functions called others through pointers from too deep */
} SoftRun;
void soft_run_in(SoftRun *run);  /* NULL: no longer */
bool soft_run_over(SoftRun *run);
/* Runs a kernel over a grid, on all CPUs; returns when it's done. */
/* False: it ran for too long, and was stopped. */
bool soft_dispatch(const SoftProgram *program, const SoftArguments *arguments, const SoftGrid *grid);

/* --- drawing (draw.cpp) --- */

typedef struct {
    uint16_t format;             /* MTLPixelFormat, 0: no attachment */
    bool blends;
    uint8_t mask, op, alpha_op, from, to, alpha_from, alpha_to;   /* MTLColorWriteMask, MTLBlendOperation, MTLBlendFactor */
} SoftColor;
typedef struct {
    const SoftProgram *vertex, *fragment;                /* no fragment function: only depth and stencil */
    SoftAttribute attributes[31];
    SoftLayout layouts[31];
    SoftColor colors[8];
    uint8_t samples;
    bool alpha_to_coverage, alpha_to_one, rasterizes, has_depth;    /* has_depth: a depth attachment */
    bool describes_vertices;     /* there is a vertex descriptor */
    uint8_t patch;               /* MTLPatchType: 0 has none, and nothing of the rest */
    uint8_t partition, max_factor, factor_step, output_winding;      /* MTLTessellationPartitionMode, MTLTessellationFactorStepFunction, MTLWinding */
    uint8_t point_index_bytes;   /* of indices of control points */
    bool scales_factors;
    const char *(*format_name)(unsigned format);
} SoftPipelineInfo;
typedef struct SoftPipeline SoftPipeline;
/* The programs must live as long as it does. */
SoftPipeline *soft_pipeline_new(const SoftPipelineInfo *info, char *error, size_t error_size);
void soft_pipeline_free(SoftPipeline *pipeline);

typedef struct { const SoftTexture *texture; uint32_t level, slice, plane; } SoftTarget;
typedef struct {
    SoftTarget colors[8], depth, stencil;
    uint32_t width, height, layers, samples;
    bool placed;                 /* samples are where the app wants them: */
    uint8_t places[4][2];        /* in sixteenths of a pixel */
} SoftTargets;

typedef struct { uint8_t compare, fail, depth_fail, pass; uint32_t read, write; } SoftStencil;   /* MTLCompareFunction, MTLStencilOperation */
typedef struct { uint8_t compare; bool write, stencils; SoftStencil front, back; } SoftDepthStencil;

/* What an encoder's state is when it draws. */
typedef struct {
    double viewports[16][6];     /* x, y, width, height, near, far */
    uint32_t scissors[16][4];
    uint32_t viewport_count, scissor_count;
    uint8_t cull, winding, fill, depth_clip;             /* MTLCullMode, MTLWinding, MTLTriangleFillMode, MTLDepthClipMode */
    float bias, slope, bias_clamp, blend[4], depth_bounds[2];
    uint32_t references[2];      /* front, back */
    SoftDepthStencil depth_stencil;
    uint64_t *visible;           /* counts samples that pass; NULL doesn't */
} SoftDrawState;
typedef struct {
    uint8_t primitive;           /* MTLPrimitiveType */
    uint8_t index_bytes;         /* 0: no indices */
    const uint8_t *indices;
    uint32_t count, instances, start, base_instance;
    int32_t base_vertex;
    /* Of patches (start and count are of those): addresses, of indices 0 for none. */
    uint64_t factors, patch_indices, point_indices;
    uint32_t factor_stride, points;                      /* bytes from an instance's to the next's; control points a patch */
    float factor_scale;
} SoftDrawCall;
/* A pass's draws. Small ones may wait until there are more, or until they're to be finished; it looks as if they had run one after another.
   Everything given lasts until then, except the call, and the arguments if they're said not to. Both answers are false when one ran for too long. */
typedef struct SoftDraws SoftDraws;
SoftDraws *soft_draws_new(const SoftTargets *targets);
bool soft_draws_add(SoftDraws *draws, const SoftPipeline *pipeline, const SoftDrawState *state, const SoftArguments *vertex,
                    const SoftArguments *fragment, const SoftDrawCall *call, bool arguments_last);
bool soft_draws_finish(SoftDraws *draws);
void soft_draws_free(SoftDraws *draws);
/* (Unlike a depth that's drawn, one that's cleared to is rounded down in 16 bits.) */
void soft_clear(const SoftTarget *target, uint32_t width, uint32_t height, uint32_t layers, const SoftTexel *value);
/* One sample from several: the mean for colours; for depth, sample 0, the least or the most (MTLMultisampleDepthResolveFilter); for stencil,
   sample 0, or by a depth target the one that filter takes there. */
void soft_resolve(const SoftTarget *from, const SoftTarget *to, uint32_t width, uint32_t height, uint32_t layers, int filter, const SoftTarget *by);

/* --- commands encoded ahead, by the CPU or by shaders (commands.cpp) --- */

enum { SOFT_COMMAND_NONE, SOFT_COMMAND_DRAW, SOFT_COMMAND_DRAW_INDEXED, SOFT_COMMAND_DRAW_PATCHES, SOFT_COMMAND_DRAW_INDEXED_PATCHES,
       SOFT_COMMAND_THREADGROUPS, SOFT_COMMAND_THREADS };
/* All zeros: nothing's done. After it lie the buffers it sets (a vertex function's or a kernel's, then a fragment
   function's), then lengths of threadgroup memory. */
typedef struct {
    uint8_t kind, primitive, index_bytes;
    uint32_t count, start, instances, base_instance;
    int32_t base_vertex;
    uint32_t grid[3], group[3], region[6];               /* (the grid in threadgroups or threads, by the kind) */
    uint64_t pipeline;                                   /* a handle */
    uint64_t indices;                                    /* an address: of vertices, or of control points */
    uint64_t factors, patch_indices;                     /* (of patches, as SoftDrawCall has them) */
    uint32_t factor_stride, points;
    float factor_scale;
} SoftCommand;
typedef struct { uint64_t address; uint32_t stride; } SoftCommandBinding;       /* (~0: the layout's) */
typedef struct {
    uint8_t *base;
    uint32_t count, stride;                              /* commands, and bytes for each */
    uint32_t buffers, fragments, threadgroups;           /* how many each can set */
} SoftCommands;
static inline SoftCommand *soft_command(const SoftCommands *c, uint64_t i) { return (SoftCommand *)(c->base + i * c->stride); }
static inline SoftCommandBinding *soft_command_buffers(SoftCommand *c) { return (SoftCommandBinding *)(c + 1); }
static inline uint32_t *soft_command_threadgroups(const SoftCommands *all, SoftCommand *c) { return (uint32_t *)(soft_command_buffers(c) + all->buffers + all->fragments); }
void soft_command_reset(const SoftCommands *commands, uint64_t i);
void soft_command_copy(const SoftCommands *from, uint64_t i, const SoftCommands *to, uint64_t j);

#ifdef __cplusplus
}
#endif
#endif
