/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* BNNSGraph runs Core ML's compiled models. There is no compiler for them here, so compiling
 * reports that and gives an empty graph, as macOS does for a model it can't compile, and whatever
 * is asked of an empty graph or context fails as it does there. Compile options work. */
#include "internal.h"
#include <sys/stat.h>

typedef struct {
    uint32_t magic;
    bool single_thread, debug_info, signposts, sync, preallocate, bound_shapes, validate;
    uint32_t preference, block_size, deduplication, downconvert, upconvert, optimizations, target;
    int output, weights;
    char *path;
    uint32_t mask;
    bnns_graph_compile_message_fn_t log;
    bnns_user_message_data_t *log_data;
} Options;

enum { MAGIC = 0x46474f50, EVERY_LEVEL = 15 };

static Options *options_of(bnns_graph_compile_options_t options) {
    Options *o = options.data;
    return o && options.size == sizeof(Options) && o->magic == MAGIC ? o : NULL;
}

bnns_graph_compile_options_t BNNSGraphCompileOptionsMakeDefault(void) {
    Options *o = malloc(sizeof *o);
    if (!o) return (bnns_graph_compile_options_t){NULL, 0};
    *o = (Options){.magic = MAGIC, .sync = true, .preallocate = true, .validate = true, .deduplication = 1, .target = 10, .output = -1,
        .weights = -1, .mask = EVERY_LEVEL};
    return (bnns_graph_compile_options_t){o, sizeof *o};
}

void BNNSGraphCompileOptionsDestroy(bnns_graph_compile_options_t options) {
    Options *o = options_of(options);
    if (!o) return;
    o->magic = 0;
    free(o->path);
    free(o);
}

#define OPTION(NAME, TYPE, FIELD, NONE) \
    void BNNSGraphCompileOptionsSet##NAME(bnns_graph_compile_options_t options, TYPE value); \
    TYPE BNNSGraphCompileOptionsGet##NAME(bnns_graph_compile_options_t options); \
    void BNNSGraphCompileOptionsSet##NAME(bnns_graph_compile_options_t options, TYPE value) { \
        Options *o = options_of(options); \
        if (o) o->FIELD = value; \
    } \
    TYPE BNNSGraphCompileOptionsGet##NAME(bnns_graph_compile_options_t options) { \
        const Options *o = options_of(options); \
        return o ? o->FIELD : NONE; \
    }

OPTION(TargetSingleThread, bool, single_thread, false)
OPTION(GenerateDebugInfo, bool, debug_info, false)
OPTION(OptimizationPreference, BNNSGraphOptimizationPreference, preference, UINT32_MAX)

/* These are exported by macOS without a declaration. They are kept, and nothing uses them. */
OPTION(CompilationEnableSignposts, bool, signposts, false)
OPTION(FileWriteFSyncBarrier, bool, sync, true)
OPTION(PreallocateOutputFile, bool, preallocate, true)
OPTION(ShapeBounding, bool, bound_shapes, false)
OPTION(ValidateMILFile, bool, validate, false)
OPTION(BlockSize, uint32_t, block_size, 0)
OPTION(DeduplicationMode, uint32_t, deduplication, UINT32_MAX)
OPTION(DownconvertMode, uint32_t, downconvert, UINT32_MAX)
OPTION(UpconvertMode, uint32_t, upconvert, UINT32_MAX)
OPTION(PredefinedOptimizations, uint32_t, optimizations, UINT32_MAX)
OPTION(Target, uint32_t, target, UINT32_MAX)
OPTION(WeightsFD, int, weights, -1)

void BNNSGraphCompileOptionsSetMessageLogCallback(bnns_graph_compile_options_t options, bnns_graph_compile_message_fn_t log_callback,
    bnns_user_message_data_t *additional_logging_arguments) {
    Options *o = options_of(options);
    if (o) o->log = log_callback, o->log_data = additional_logging_arguments;
}

void BNNSGraphCompileOptionsSetMessageLogMask(bnns_graph_compile_options_t options, uint32_t log_level_mask) {
    Options *o = options_of(options);
    if (o) o->mask = log_level_mask;
}

/* Setting a path leaves the descriptor as it is, and the other way round. */
void BNNSGraphCompileOptionsSetOutputPath(bnns_graph_compile_options_t options, const char *path) {
    Options *o = options_of(options);
    if (!o) return;
    free(o->path);
    o->path = path ? strdup(path) : NULL;
}

const char *BNNSGraphCompileOptionsGetOutputPath(bnns_graph_compile_options_t options) {
    const Options *o = options_of(options);
    return o ? o->path : NULL;
}

void BNNSGraphCompileOptionsSetOutputFD(bnns_graph_compile_options_t options, int fd) {
    Options *o = options_of(options);
    if (o) o->output = fd;
}

int BNNSGraphCompileOptionsGetOutputFD(bnns_graph_compile_options_t options) {
    const Options *o = options_of(options);
    return o ? o->output : -1;
}

bnns_graph_t BNNSGraphCompileFromFile(const char *filename, const char *function, bnns_graph_compile_options_t options) {
    const Options *o = options_of(options);
    struct stat st;
    if (o && o->log && o->mask & BNNSGraphMessageLevelError)
        o->log(BNNSGraphMessageLevelError, !filename || stat(filename, &st) ? "there is no model at this path"
            : "Finch can't compile models for BNNSGraph yet", __FILE_NAME__, o->log_data);
    return (bnns_graph_t){NULL, 0};
}

/* No graph exists, so there is nothing to look at in one. */

size_t BNNSGraphGetInputCount(bnns_graph_t graph, const char *function) { return SIZE_MAX; }
size_t BNNSGraphGetOutputCount(bnns_graph_t graph, const char *function) { return SIZE_MAX; }
size_t BNNSGraphGetArgumentCount(bnns_graph_t graph, const char *function) { return SIZE_MAX; }
size_t BNNSGraphGetFunctionCount(bnns_graph_t graph) { return SIZE_MAX; }
size_t BNNSGraphGetArgumentPosition(const bnns_graph_t graph, const char *function, const char *argument) { return SIZE_MAX; }

int BNNSGraphGetInputNames(bnns_graph_t graph, const char *function, size_t input_names_count, const char **input_names) { return BN_FAIL; }
int BNNSGraphGetOutputNames(bnns_graph_t graph, const char *function, size_t output_names_count, const char **output_names) { return BN_FAIL; }
int BNNSGraphGetArgumentNames(bnns_graph_t graph, const char *function, size_t argument_names_count, const char **argument_names) {
    return BN_FAIL;
}
int BNNSGraphGetFunctionNames(bnns_graph_t graph, size_t function_name_count, const char **function_names) { return BN_FAIL; }
int BNNSGraphGetArgumentIntents(bnns_graph_t graph, const char *function, size_t argument_intents_count,
    BNNSGraphArgumentIntent *argument_intents) {
    return BN_FAIL;
}
int BNNSGraphGetArgumentInterleaveFactors(bnns_graph_t graph, const char *function, size_t argument_count, const uint16_t **argument_interleave,
    size_t *argument_interleave_counts) {
    return BN_FAIL;
}
int BNNSGraphTensorFillStrides(bnns_graph_t graph, const char *function, const char *argument, BNNSTensor *tensor) { return BN_FAIL; }

bnns_graph_context_t BNNSGraphContextMake(const bnns_graph_t graph) { return (bnns_graph_context_t){NULL, 0}; }
bnns_graph_context_t BNNSGraphContextMakeStreaming(bnns_graph_t graph, const char *function, size_t initial_states_count,
    const BNNSTensor *initial_states) {
    return (bnns_graph_context_t){NULL, 0};
}
void BNNSGraphContextDestroy(bnns_graph_context_t context) {}

int BNNSGraphContextSetDynamicShapes(bnns_graph_context_t context, const char *function, size_t shapes_count, bnns_graph_shape_t *shapes) {
    return BN_FAIL;
}
int BNNSGraphContextSetBatchSize(bnns_graph_context_t context, const char *function, uint64_t batch_size) { return BN_FAIL; }
int BNNSGraphContextSetArgumentType(bnns_graph_context_t context, BNNSGraphArgumentType argument_type) { return BN_FAIL; }
void BNNSGraphContextEnableNanAndInfChecks(bnns_graph_context_t context, bool enable_check_for_nans_inf) {}
int BNNSGraphContextSetStreamingAdvanceCount(const bnns_graph_context_t context, size_t advance_count) { return BN_FAIL; }

int BNNSGraphContextExecute(bnns_graph_context_t context, const char *function, size_t argument_count, bnns_graph_argument_t *arguments,
    size_t workspace_size, char *workspace) {
    return BN_FAIL;
}
size_t BNNSGraphContextGetWorkspaceSize(bnns_graph_context_t context, const char *function) { return SIZE_MAX; }
int BNNSGraphContextGetTensor(bnns_graph_context_t context, const char *function, const char *argument, bool fill_known_dynamic_shapes,
    BNNSTensor *tensor) {
    return BN_FAIL;
}

int BNNSGraphContextSetWorkspaceAllocationCallback(bnns_graph_context_t context, bnns_graph_realloc_fn_t realloc, bnns_graph_free_all_fn_t free,
    size_t user_memory_context_size, void *user_memory_context) {
    return BN_FAIL;
}
int BNNSGraphContextSetOutputAllocationCallback(bnns_graph_context_t context, bnns_graph_realloc_fn_t realloc, bnns_graph_free_all_fn_t free,
    size_t user_memory_context_size, void *user_memory_context) {
    return BN_FAIL;
}
int BNNSGraphContextSetMessageLogCallback(bnns_graph_context_t context, bnns_graph_execute_message_fn_t log_callback_fn,
    bnns_user_message_data_t *additional_logging_arguments) {
    return BN_FAIL;
}
int BNNSGraphContextSetMessageLogMask(bnns_graph_context_t context, uint32_t log_level_mask) { return BN_FAIL; }
