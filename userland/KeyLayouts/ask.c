/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Writes Tables.h: asks UCKeyTranslate on this Mac what every key of some layouts types, with every
 * combination of modifiers and after every dead key. It reads no layout file, and selects nothing.
 *
 *   clang -o /tmp/ask ask.c -framework Carbon && /tmp/ask > Tables.h
 *
 * It says on stderr where an answer doesn't fit KeyLayouts.c's way of putting it: once, for the U.S. layout's
 * acute accent before a J made by Caps Lock, which Apple's leaves uncombined though it combines Shift's.
 */
#include <Carbon/Carbon.h>
#include <stdio.h>
#include <string.h>

/* com.apple.keylayout.* */
static const char *const wanted[] = {"US", "British", "French", "German", "Spanish-ISO", "Italian-Pro", "Swedish-Pro", "Dvorak"};
enum { COUNT = sizeof wanted / sizeof *wanted, DEAD = 0xE000, NOTHING = 0xFFFF };

static const UCKeyboardLayout *data;

static int
ask(unsigned key, unsigned mods, OptionBits options, UInt32 *dead, UniChar out[8])
{
    UniCharCount n = 0;
    memset(out, 0, 8 * sizeof *out);
    return UCKeyTranslate(data, (UInt16)key, kUCKeyActionDown, mods, 40, options, dead, 8, &n, out) == noErr ? (int)n : -1;
}

int
main(void)
{
    static UInt16 cells[256][128], tables[256][128];
    static struct { UInt16 state, cell, types[2]; } combos[4096];
    static char rows[COUNT][512];
    printf("/* SPDX-License-Identifier: MIT OR Apache-2.0 */\n/* Written by ask.c: what UCKeyTranslate answers for each key. Don't edit. */\n");
    for (int w = 0; w < COUNT; w++) {
        CFStringRef identifier = CFStringCreateWithFormat(NULL, NULL, CFSTR("com.apple.keylayout.%s"), wanted[w]);
        const void *k = kTISPropertyInputSourceID, *v = identifier;
        CFDictionaryRef by = CFDictionaryCreate(NULL, &k, &v, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        CFArrayRef found = TISCreateInputSourceList(by, true);
        if (!found || !CFArrayGetCount(found)) {
            fprintf(stderr, "%s: not on this Mac\n", wanted[w]);
            return 1;
        }
        TISInputSourceRef source = (TISInputSourceRef)CFArrayGetValueAtIndex(found, 0);
        data = (const UCKeyboardLayout *)CFDataGetBytePtr(TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData));
        int ntables = 0, ncombos = 0, table_of[256];
        UInt32 states = 0;
        for (unsigned m = 0; m < 256; m++) {
            for (unsigned key = 0; key < 128; key++) {
                UInt32 dead = 0;
                UniChar out[8];
                int n = ask(key, m, 0, &dead, out);
                if (n > 1 || dead > 31 || (n && dead) || (n && out[0] >= DEAD && out[0] < DEAD + 32))
                    fprintf(stderr, "%s: key %u with %02x: %d characters, dead %u\n", wanted[w], key, m, n, (unsigned)dead);
                cells[m][key] = dead ? (UInt16)(DEAD + dead) : n == 1 ? out[0] : NOTHING;
                states = dead > states ? dead : states;
            }
            table_of[m] = -1;
            for (int t = 0; t < ntables && table_of[m] < 0; t++)
                if (!memcmp(tables[t], cells[m], sizeof cells[m]))
                    table_of[m] = t;
            if (table_of[m] < 0) {
                memcpy(tables[ntables], cells[m], sizeof cells[m]);
                table_of[m] = ntables++;
            }
        }
        UInt16 alone[32] = {0};
        for (unsigned m = 0; m < 256; m++)
            for (unsigned key = 0; key < 128; key++)
                if (cells[m][key] > DEAD && cells[m][key] < DEAD + 32) {
                    UInt32 dead = 0;
                    UniChar out[8];
                    UInt16 state = cells[m][key] - DEAD;
                    ask(key, m, kUCKeyTranslateNoDeadKeysMask, &dead, out);
                    if (alone[state] && alone[state] != out[0])
                        fprintf(stderr, "%s: dead key %u alone is %04x and %04x\n", wanted[w], state, alone[state], out[0]);
                    alone[state] = out[0];
                }
        for (UInt32 state = 1; state <= states; state++)
            for (unsigned m = 0; m < 256; m++)
                for (unsigned key = 0; key < 128; key++) {
                    UInt32 dead = state;
                    UniChar out[8];
                    int n = ask(key, m, 0, &dead, out);
                    UInt16 cell = cells[m][key];
                    if (cell == NOTHING) {
                        if (n != 1 || out[0] != alone[state] || (dead & 0xFFFF))
                            fprintf(stderr, "%s: %u then nothing (key %u, %02x): %d %x\n", wanted[w], (unsigned)state, key, m, n, (unsigned)dead);
                        continue;
                    }
                    int is_dead = cell > DEAD && cell < DEAD + 32, had = -1;
                    /* the accent, then the key afresh */
                    int plain = is_dead ? n == 1 && out[0] == alone[state] && dead == (UInt32)(cell - DEAD)
                                        : n == 2 && out[0] == alone[state] && out[1] == cell;
                    for (int c = 0; c < ncombos; c++)
                        if (combos[c].state == state && combos[c].cell == cell)
                            had = c;
                    if (had >= 0 ? out[0] != combos[had].types[0] || out[1] != combos[had].types[1] || (dead & 0xFFFF)
                                 : !plain && (n < 1 || n > 2 || (dead & 0xFFFF)))
                        fprintf(stderr, "%s: %u then %04x (key %u, %02x): %d %04x %04x, dead %x\n", wanted[w], (unsigned)state, cell, key, m,
                                n, out[0], out[1], (unsigned)dead);
                    if (had < 0 && !plain && ncombos < 4096) {
                        combos[ncombos].state = (UInt16)state, combos[ncombos].cell = cell;
                        combos[ncombos].types[0] = out[0], combos[ncombos++].types[1] = out[1];
                    }
                }
        printf("\nstatic const uint8_t table_of_%d[256] = {", w);
        for (int m = 0; m < 256; m++)
            printf("%s%d,", m % 32 ? "" : "\n    ", table_of[m]);
        printf("\n};\nstatic const uint16_t tables_%d[][128] = {\n", w);
        for (int t = 0; t < ntables; t++) {
            printf("    {");
            for (int key = 0; key < 128; key++)
                printf("%s0x%X,", key && key % 16 == 0 ? "\n     " : "", tables[t][key]);
            printf("},\n");
        }
        printf("};\nstatic const uint16_t alone_%d[] = {", w);
        for (UInt32 s = 1; s <= states; s++)
            printf("0x%X,", alone[s]);
        printf("};\nstatic const FinchKeyCombination combinations_%d[] = {", w);
        for (int c = 0; c < ncombos; c++)
            printf("%s{%u,0x%X,{0x%X,0x%X}},", c % 8 ? "" : "\n    ", combos[c].state, combos[c].cell, combos[c].types[0], combos[c].types[1]);
        printf("\n};\n");
        char name[100] = "", language[24] = ""; /* (the first is the layout's own; the rest, all it can write) */
        CFStringGetCString(TISGetInputSourceProperty(source, kTISPropertyLocalizedName), name, sizeof name, kCFStringEncodingUTF8);
        CFArrayRef all = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages);
        if (all && CFArrayGetCount(all))
            CFStringGetCString(CFArrayGetValueAtIndex(all, 0), language, sizeof language, kCFStringEncodingUTF8);
        snprintf(rows[w], sizeof rows[w], "    {\"com.apple.keylayout.%s\", \"%s\", \"%s\", table_of_%d, tables_%d, %d, %u, %d, alone_%d, combinations_%d},",
                 wanted[w], name, language, w, w, ntables, (unsigned)states, ncombos, w, w);
        fprintf(stderr, "%s: %d tables, %u dead keys, %d combinations, ASCII %d\n", wanted[w], ntables, (unsigned)states, ncombos,
                CFBooleanGetValue(TISGetInputSourceProperty(source, kTISPropertyInputSourceIsASCIICapable)));
    }
    printf("\nstatic const FinchKeyLayout layouts[] = {\n");
    for (int w = 0; w < COUNT; w++)
        printf("%s\n", rows[w]);
    printf("};\n");
}
