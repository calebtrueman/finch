// SPDX-License-Identifier: MIT OR Apache-2.0
// Reading Swift type metadata for ReflectionInternal: the public ABI's nominal type
// descriptors (docs/ABI/TypeMetadata.rst in Swift's source), with arm64e's signing.
#pragma once
#include <ptrauth.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// The runtime's discriminator for a signed context descriptor.
#define FINCH_CONTEXT_DISCRIMINATOR 0xb5e3

typedef struct {
    uint16_t params, requirements, keyArguments, flags;
} FinchGenericHeader;

static inline const void *_Nullable finch_strip_data(const void *_Nullable pointer) {
    return ptrauth_strip(pointer, ptrauth_key_process_independent_data);
}
static inline const void *_Nonnull finch_sign_context(const void *_Nonnull context) {
    return ptrauth_sign_unauthenticated(context, ptrauth_key_process_independent_data, FINCH_CONTEXT_DISCRIMINATOR);
}
static inline const void *_Nullable finch_relative(const void *_Nonnull base, size_t word) {
    const int32_t *field = (const int32_t *)base + word;
    return *field ? (const char *)field + *field : NULL;
}
static inline uint32_t finch_context_flags(const void *_Nonnull context) { return *(const uint32_t *)context; }
static inline bool finch_context_is_class(const void *_Nonnull context) { return (finch_context_flags(context) & 0x1f) == 16; }
// (classes, structs and enums; the only contexts types come from)
static inline bool finch_context_is_nominal(const void *_Nonnull context) {
    uint32_t kind = finch_context_flags(context) & 0x1f;
    return kind >= 16 && kind <= 18;
}
static inline bool finch_context_is_generic(const void *_Nonnull context) { return finch_context_flags(context) & 0x80; }
static inline const char *_Nonnull finch_context_name(const void *_Nonnull context) {
    return (const char *)finch_relative(context, 2);
}

// The generic header follows the descriptor's own words and two of instantiation data.
static inline const FinchGenericHeader *_Nonnull finch_generic_header(const void *_Nonnull context) {
    return (const FinchGenericHeader *)((const uint32_t *)context + (finch_context_is_class(context) ? 11 : 7) + 2);
}
// A byte per parameter: its kind (0 a type, 1 a pack, 2 a value), and 0x80 when it is an argument.
static inline const uint8_t *_Nonnull finch_generic_params(const void *_Nonnull context) {
    return (const uint8_t *)(finch_generic_header(context) + 1);
}
// {packs, shape classes}, then {kind, argument index, shape class, unused} per pack; null without packs.
static inline const uint16_t *_Nullable finch_pack_shapes(const void *_Nonnull context) {
    const FinchGenericHeader *header = finch_generic_header(context);
    if (!(header->flags & 1)) return NULL;
    const uint8_t *params = finch_generic_params(context);
    return (const uint16_t *)(params + ((header->params + 3u) & ~3u) + 12u * header->requirements);
}
// Where a type's generic arguments start in its metadata.
static inline const uintptr_t *_Nonnull finch_generic_arguments(const void *_Nonnull metadata, const void *_Nonnull context) {
    ptrdiff_t offset = 2;
    if (finch_context_is_class(context)) {
        const uint32_t *words = (const uint32_t *)context;
        uint32_t flags = words[0] >> 16;
        if (flags & (1 << 13))        // a resilient superclass: the offset is computed when the class is made
            offset = *(const ptrdiff_t *)finch_relative(context, 6) / (ptrdiff_t)sizeof(void *);
        else if (flags & (1 << 12))
            offset = -(ptrdiff_t)words[6];
        else
            offset = (ptrdiff_t)words[7] - (ptrdiff_t)words[8];
    }
    return (const uintptr_t *)metadata + offset;
}
// The metadata of a type that isn't generic.
static inline const void *_Nullable finch_plain_metadata(const void *_Nonnull context) {
    typedef struct { const void *metadata; size_t state; } Response;
    const void *code = finch_relative(context, 3);
    if (!code) return NULL;
    Response (*accessor)(size_t) = (Response (*)(size_t))ptrauth_sign_unauthenticated(code, ptrauth_key_function_pointer, 0);
    return accessor(0).metadata;
}
