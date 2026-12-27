/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Metal's compressed asset files, which a program writes for an MTLIOFileHandle to load.
 * A file is a header, a table of its chunks and the chunks, each compressed by itself so
 * that a load can start at any of them. All numbers are little-endian and 64 bits wide:
 *
 *   header   magic 0xbadc0fee, the chunks' size before compression, their count
 *   table    for each: 1 if it is compressed, 0 if it is as it was; offset; size
 *
 * A chunk is as it was when compressing it wouldn't make it smaller than the chunk size
 * (or, with LZBitmap, always: Finch's libcompression doesn't write that format).
 */
#import <Metal/Metal.h>
#include <compression.h>
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

enum { DefaultChunkSize = 65536 };
static const uint64_t Magic = 0xbadc0fee;

struct Chunk {
    uint64_t compressed, offset, size;
};

struct Context {
    int file;
    bool failed;
    compression_algorithm algorithm;
    size_t chunkSize;
    uint8_t *chunk;       // the chunk being filled
    size_t used;
    size_t empties;       // how many times nothing was appended, since something was
    struct Chunk *chunks; // the finished ones, offsets from the end of the table
    size_t count, room;
    uint8_t *data;        // and what they hold, until the table's size is known
    size_t length, capacity;
};

size_t
MTLIOCompressionContextDefaultChunkSize(void)
{
    return DefaultChunkSize;
}

static bool
algorithm_for(MTLIOCompressionMethod method, compression_algorithm *algorithm)
{
    switch (method) {
    case MTLIOCompressionMethodZlib: *algorithm = COMPRESSION_ZLIB; return true;
    case MTLIOCompressionMethodLZFSE: *algorithm = COMPRESSION_LZFSE; return true;
    case MTLIOCompressionMethodLZ4: *algorithm = COMPRESSION_LZ4_RAW; return true;
    case MTLIOCompressionMethodLZMA: *algorithm = COMPRESSION_LZMA; return true;
    case MTLIOCompressionMethodLZBitmap: *algorithm = COMPRESSION_LZBITMAP; return true;
    }
    return false;
}

static void
context_free(struct Context *context)
{
    if (context->file >= 0)
        close(context->file);
    free(context->chunk);
    free(context->chunks);
    free(context->data);
    free(context);
}

MTLIOCompressionContext
MTLIOCreateCompressionContext(const char *path, MTLIOCompressionMethod type, size_t chunkSize)
{
    compression_algorithm algorithm;
    if (!algorithm_for(type, &algorithm))
        return NULL;
    struct Context *context = calloc(1, sizeof *context);
    if (!context)
        return NULL;
    context->algorithm = algorithm;
    context->chunkSize = chunkSize ? chunkSize : DefaultChunkSize;
    context->file = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0666);
    if (context->file >= 0)
        context->chunk = malloc(context->chunkSize);
    if (!context->chunk) {
        int error = errno;
        context_free(context);
        errno = error;
        return NULL;
    }
    return context;
}

/* Room for more in an array that doubles. */
static bool
reserve(void **array, size_t *room, size_t needed, size_t width)
{
    if (needed <= *room)
        return true;
    size_t larger = *room ? *room : 16;
    while (larger < needed)
        if (__builtin_mul_overflow(larger, 2, &larger))
            return false;
    size_t bytes;
    void *grown = __builtin_mul_overflow(larger, width, &bytes) ? NULL : realloc(*array, bytes);
    if (!grown)
        return false;
    *array = grown;
    *room = larger;
    return true;
}

static void
finish_chunk(struct Context *context)
{
    if (!reserve((void **)&context->data, &context->capacity, context->length + context->chunkSize, 1) ||
        !reserve((void **)&context->chunks, &context->room, context->count + 1, sizeof *context->chunks)) {
        context->failed = true;
        return;
    }
    uint8_t *out = context->data + context->length;
    size_t size = compression_encode_buffer(out, context->chunkSize, context->chunk, context->used, NULL, context->algorithm);
    struct Chunk chunk = { size != 0, context->length, size };
    if (!size) {
        memcpy(out, context->chunk, context->used);
        chunk.size = context->used;
    }
    context->chunks[context->count++] = chunk;
    context->length += chunk.size;
    context->used = 0;
}

void
MTLIOCompressionContextAppendData(MTLIOCompressionContext opaque, const void *data, size_t size)
{
    struct Context *context = opaque;
    const uint8_t *bytes = data;
    context->empties = size ? 0 : context->empties + 1;
    while (size && !context->failed) {
        if (context->used == context->chunkSize) {
            finish_chunk(context);
            continue;
        }
        size_t part = MIN(size, context->chunkSize - context->used);
        memcpy(context->chunk + context->used, bytes, part);
        context->used += part;
        bytes += part;
        size -= part;
    }
}

static bool
write_all(int file, const void *data, size_t size)
{
    const uint8_t *bytes = data;
    while (size) {
        ssize_t written = write(file, bytes, size);
        if (written < 0 && errno == EINTR)
            continue;
        if (written <= 0)
            return false;
        bytes += written;
        size -= (size_t)written;
    }
    return true;
}

MTLIOCompressionStatus
MTLIOFlushAndDestroyCompressionContext(MTLIOCompressionContext opaque)
{
    struct Context *context = opaque;
    // Each empty append at the end is an empty chunk, as in Apple's files. Nothing appended
    // at all is an error.
    if (context->used && !context->failed)
        finish_chunk(context);
    for (; context->empties && !context->failed; context->empties--)
        finish_chunk(context);
    bool done = !context->failed && context->count;
    if (done) {
        uint64_t header[] = { Magic, context->chunkSize, context->count };
        size_t table = context->count * sizeof *context->chunks;
        for (size_t i = 0; i < context->count; i++)
            context->chunks[i].offset += sizeof header + table;
        done = write_all(context->file, header, sizeof header) &&
            write_all(context->file, context->chunks, table) &&
            write_all(context->file, context->data, context->length);
    }
    context_free(context);
    return done ? MTLIOCompressionStatusComplete : MTLIOCompressionStatusError;
}
