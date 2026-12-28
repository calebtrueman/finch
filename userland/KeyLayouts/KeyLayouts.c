/* SPDX-License-Identifier: MIT OR Apache-2.0 */
#include "KeyLayouts.h"
#include <string.h>
#include "Tables.h"

const FinchKeyLayout *
FinchKeyLayoutAt(int i)
{
    return i >= 0 && i < (int)(sizeof layouts / sizeof *layouts) ? &layouts[i] : NULL;
}

const FinchKeyLayout *
FinchKeyLayoutNamed(const char *identifier)
{
    const FinchKeyLayout *l;
    for (int i = 0; identifier && (l = FinchKeyLayoutAt(i)); i++)
        if (!strcmp(l->identifier, identifier))
            return l;
    return NULL;
}

uint16_t
FinchKeyLayoutCell(const FinchKeyLayout *layout, unsigned key, unsigned modifiers)
{
    return key < 128 ? layout->tables[layout->table_of[modifiers & 0xFF]][key] : kFinchKeyNothing;
}

int
FinchKeyLayoutType(const FinchKeyLayout *layout, unsigned key, unsigned modifiers, uint32_t *dead, uint16_t out[2])
{
    uint16_t cell = FinchKeyLayoutCell(layout, key, modifiers);
    uint32_t state = dead ? *dead & 0xFFFF : 0;
    int n = 0;
    if (state && state <= layout->state_count) {
        *dead = 0;
        for (int i = 0; i < layout->combination_count; i++)
            if (layout->combinations[i].state == state && layout->combinations[i].cell == cell) {
                memcpy(out, layout->combinations[i].types, 2 * sizeof *out);
                return out[1] ? 2 : 1;
            }
        out[n++] = layout->alone[state - 1];
    }
    if (cell == kFinchKeyNothing)
        ; /* (it ends the dead key all the same) */
    else if (!FINCH_KEY_IS_DEAD(cell))
        out[n++] = cell;
    else if (dead)
        *dead = cell - kFinchKeyDead;
    else
        out[n++] = layout->alone[cell - kFinchKeyDead - 1];
    return n;
}

unsigned
FinchKeyModifiers(uint64_t flags)
{
    return (flags & 0x100000 ? 0x01 : 0) | (flags & 0x20000 ? 0x02 : 0) | (flags & 0x10000 ? 0x04 : 0) |
           (flags & 0x80000 ? 0x08 : 0) | (flags & 0x40000 ? 0x10 : 0);
}

bool
FinchKeyTypes(unsigned key)
{
    return (key <= 50 && key != 36 && key != 48) || key == 65 || key == 67 || key == 69 || key == 75 || key == 78 ||
           (key >= 81 && key <= 95 && key != 90) || key == 10;
}
