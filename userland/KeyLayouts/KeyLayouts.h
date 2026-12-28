/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Keyboard layouts: what each key types in each layer, and what dead keys make of the key that
 * follows. The window server types with them (server.cpp), CoreGraphics makes key events with them,
 * AppKit combines dead keys, and HIToolbox serves them as input sources with 'uchr' data (TSM.c,
 * TextInputSources.c). Compiled into each; the server has which one is in use (FWSCopyKeyLayout).
 *
 * Tables.h is written by ask.c, which asks UCKeyTranslate on a Mac what every key types.
 */
#ifndef FINCH_KEY_LAYOUTS_H
#define FINCH_KEY_LAYOUTS_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif
#pragma GCC visibility push(hidden)

/* A cell of a table: a character, nothing, or a dead key (its state, from 1). */
enum { kFinchKeyNothing = 0xFFFF, kFinchKeyDead = 0xE000, kFinchKeyDeadLast = 0xE01F };
#define FINCH_KEY_IS_DEAD(cell) ((cell) > kFinchKeyDead && (cell) <= kFinchKeyDeadLast)

typedef struct {
    uint16_t state, cell, types[2]; /* with this dead key before it, that cell types this (0: only one character) */
} FinchKeyCombination;

typedef struct {
    const char *identifier;     /* com.apple.keylayout.US */
    const char *name;           /* U.S. */
    const char *language;       /* en */
    const uint8_t *table_of;    /* 256: by the modifiers, as UCKeyTranslate has them (EventModifiers >> 8) */
    const uint16_t (*tables)[128];
    uint16_t table_count, state_count, combination_count;
    const uint16_t *alone;      /* each dead key's accent, from state 1 */
    const FinchKeyCombination *combinations;
} FinchKeyLayout;

/* In the order they are listed in; the U.S. one first. NULL past the last. */
const FinchKeyLayout *FinchKeyLayoutAt(int i);
/* By identifier; NULL: there is none. */
const FinchKeyLayout *FinchKeyLayoutNamed(const char *identifier);

uint16_t FinchKeyLayoutCell(const FinchKeyLayout *layout, unsigned key, unsigned modifiers);

/* What a key press types: the number of characters, two at most (0: nothing, or a dead key, whose state is then in *dead).
   With a NULL `dead` a dead key types its accent. */
int FinchKeyLayoutType(const FinchKeyLayout *layout, unsigned key, unsigned modifiers, uint32_t *dead, uint16_t out[2]);

/* CGEventFlags as UCKeyTranslate's modifiers. */
unsigned FinchKeyModifiers(uint64_t flags);

/* Whether a key is one a layout decides on, rather than Return, an arrow or a function key. */
bool FinchKeyTypes(unsigned key);

#pragma GCC visibility pop
#ifdef __cplusplus
}
#endif
#endif
