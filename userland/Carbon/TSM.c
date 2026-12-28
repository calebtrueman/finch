/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * HIToolbox's raw key translation, as Terminal (and others) use it:
 * TSMProcessRawKeyCode() takes a keyboard Carbon event (a raw key down,
 * repeat or up with kEventParamKeyCode and kEventParamKeyModifiers) and adds
 * what the key types in the current layout: kEventParamKeyUnicodes and,
 * when they fit Mac Roman, kEventParamKeyMacCharCodes. Dead keys are kept
 * between calls (TSMGetDeadKeyState / TSMSetDeadKeyState, as Apple's private
 * calls are). The layout is the session's (KeyLayouts, TextInputSources.c).
 */
#include <Carbon/Carbon.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include "../KeyLayouts/KeyLayouts.c"
#include "CarbonEvents_Finch.h"

OSStatus TSMProcessRawKeyCode(EventRef inEvent);
UInt32 TSMGetDeadKeyState(void);
UInt32 TSMSetDeadKeyState(UInt32 inState);

/* (in Apple's numbering of the dead states) */
static UInt32 dead_state;

UInt32 TSMGetDeadKeyState(void) { return dead_state; }

UInt32
TSMSetDeadKeyState(UInt32 inState)
{
    UInt32 old = dead_state;
    dead_state = inState;
    return old;
}

/* Secure keyboard entry, which CoreGraphics counts; an app can only take back its own. */
extern CGError CGSSetSecureEventInput(int cid, bool enabled);
extern bool FWSSecureEventInputEnabled(void);

static _Atomic int secure_count;

OSStatus
EnableSecureEventInput(void)
{
    secure_count++;
    return CGSSetSecureEventInput(0, true);
}

OSStatus
DisableSecureEventInput(void)
{
    if (secure_count-- > 0)
        return CGSSetSecureEventInput(0, false);
    secure_count++;
    return paramErr;
}

Boolean IsSecureEventInputEnabled(void) { return FWSSecureEventInputEnabled(); }

/* What text documents say about themselves (the input sources a field takes, ...), by the document and
 * a tag; document 0 is the one in use. */
static struct Property {
    struct Property *next;
    TSMDocumentID document;
    OSType tag;
    UInt32 size;
    UInt8 bytes[];
} *properties;
static pthread_mutex_t properties_lock = PTHREAD_MUTEX_INITIALIZER;

static struct Property **
find_property(TSMDocumentID document, OSType tag)
{
    struct Property **p = &properties;
    while (*p && ((*p)->document != document || (*p)->tag != tag))
        p = &(*p)->next;
    return p;
}

OSStatus
TSMSetDocumentProperty(TSMDocumentID document, TSMDocumentPropertyTag tag, UInt32 size, void *data)
{
    if (size && !data)
        return paramErr;
    struct Property *new = malloc(sizeof *new + size);
    if (!new)
        return memFullErr;
    *new = (struct Property){NULL, document, tag, size};
    memcpy(new->bytes, data, size);
    pthread_mutex_lock(&properties_lock);
    struct Property **p = find_property(document, tag), *old = *p;
    new->next = old ? old->next : NULL;
    *p = new;
    pthread_mutex_unlock(&properties_lock);
    free(old);
    return noErr;
}

OSStatus
TSMGetDocumentProperty(TSMDocumentID document, TSMDocumentPropertyTag tag, UInt32 size, UInt32 *actual, void *data)
{
    pthread_mutex_lock(&properties_lock);
    struct Property *p = *find_property(document, tag);
    OSStatus status = p ? noErr : tsmDocPropertyNotFoundErr;
    if (p) {
        if (actual)
            *actual = p->size;
        if (data && size >= p->size)
            memcpy(data, p->bytes, p->size);
        else if (data)
            status = tsmDocPropertyBufferTooSmallErr;
    }
    pthread_mutex_unlock(&properties_lock);
    return status;
}

OSStatus
TSMRemoveDocumentProperty(TSMDocumentID document, TSMDocumentPropertyTag tag)
{
    pthread_mutex_lock(&properties_lock);
    struct Property **p = find_property(document, tag), *old = *p;
    if (old)
        *p = old->next;
    pthread_mutex_unlock(&properties_lock);
    free(old);
    return old ? noErr : tsmDocPropertyNotFoundErr;
}

OSStatus
TSMProcessRawKeyCode(EventRef inEvent)
{
    if (GetEventClass(inEvent) != kEventClassKeyboard)
        return eventNotHandledErr;
    UInt32 kind = GetEventKind(inEvent);
    if (kind < kEventRawKeyDown || kind > kEventRawKeyUp)
        return noErr;
    UInt32 code = 0, mods = 0;
    GetEventParameter(inEvent, kEventParamKeyCode, typeUInt32, NULL, sizeof code, NULL, &code);
    GetEventParameter(inEvent, kEventParamKeyModifiers, typeUInt32, NULL, sizeof mods, NULL, &mods);
    UInt32 none = 0; /* (a key that goes up leaves the dead key as it is) */
    UniChar chars[2];
    int n = FinchKeyLayoutType(FinchCurrentKeyLayout(), code, mods >> 8, kind == kEventRawKeyUp ? &none : &dead_state, chars);
    OSStatus err = SetEventParameter(inEvent, kEventParamKeyUnicodes, typeUnicodeText, (ByteCount)n * sizeof(UniChar), chars);
    if (err)
        return err;
    /* the same in Mac Roman, when it can be */
    CFStringRef s = CFStringCreateWithCharactersNoCopy(NULL, chars, n, kCFAllocatorNull);
    char roman[4];
    CFIndex used = 0;
    if (!n || (s && CFStringGetBytes(s, CFRangeMake(0, n), kCFStringEncodingMacRoman, 0, false, (UInt8 *)roman, sizeof roman, &used) == n))
        err = SetEventParameter(inEvent, kEventParamKeyMacCharCodes, typeChar, (ByteCount)used, roman);
    else
        RemoveEventParameter(inEvent, kEventParamKeyMacCharCodes);
    if (s)
        CFRelease(s);
    return err;
}

/* --- the layout as 'uchr' data (UCKeyboardLayout, UnicodeUtilities.h), for Text Input
 * Sources' kTISPropertyUnicodeKeyLayoutData and UCKeyTranslate --- */

static void
put16(CFMutableDataRef d, CFIndex at, UInt16 v)
{
    memcpy(CFDataGetMutableBytePtr(d) + at, &v, 2);
}

static void
put32(CFMutableDataRef d, CFIndex at, UInt32 v)
{
    memcpy(CFDataGetMutableBytePtr(d) + at, &v, 4);
}

static CFIndex
grow(CFMutableDataRef d, CFIndex n)
{
    CFIndex at = CFDataGetLength(d);
    CFDataIncreaseLength(d, n);
    return at;
}

__attribute__((visibility("hidden"))) CFDataRef
FinchCopyKeyLayoutData(const FinchKeyLayout *l)
{
    enum { KEYS = 128 };
    /* a state record for each dead key, and for each cell that combines with one */
    uint16_t records[256];
    int nrecords = 0;
    for (int t = 0; t < l->table_count; t++)
        for (int code = 0; code < KEYS; code++) {
            uint16_t c = l->tables[t][code];
            Boolean needed = c != kFinchKeyNothing && FINCH_KEY_IS_DEAD(c);
            for (int i = 0; i < l->combination_count; i++)
                needed = needed || l->combinations[i].cell == c;
            for (int r = 0; r < nrecords; r++)
                needed = needed && records[r] != c;
            if (needed && nrecords < 256)
                records[nrecords++] = c;
        }

    CFMutableDataRef d = CFDataCreateMutable(NULL, 0);
    /* header and the one keyboard-type entry (every type) */
    CFIndex header = grow(d, 12 + 28);
    put16(d, header, kUCKeyLayoutHeaderFormat);
    put16(d, header + 2, 0x0100);
    put32(d, header + 4, 0);
    put32(d, header + 8, 1);
    CFIndex type = header + 12;
    put32(d, type, 0);
    put32(d, type + 4, 0);
    /* modifiers to table */
    CFIndex mods = grow(d, 8 + 256);
    put32(d, type + 8, (UInt32)mods);
    put16(d, mods, kUCKeyModifiersToTableNumFormat);
    put16(d, mods + 2, 0);
    put32(d, mods + 4, 256);
    memcpy(CFDataGetMutableBytePtr(d) + mods + 8, l->table_of, 256);
    /* key-to-char tables */
    CFIndex index = grow(d, 8 + 4 * l->table_count);
    put32(d, type + 12, (UInt32)index);
    put16(d, index, kUCKeyToCharTableIndexFormat);
    put16(d, index + 2, KEYS);
    put32(d, index + 4, l->table_count);
    for (int t = 0; t < l->table_count; t++) {
        CFIndex at = grow(d, 2 * KEYS);
        put32(d, index + 8 + 4 * t, (UInt32)at);
        for (int code = 0; code < KEYS; code++) {
            uint16_t c = l->tables[t][code], out = c;
            for (int r = 0; r < nrecords; r++)
                if (records[r] == c)
                    out = (UInt16)(kUCKeyOutputStateIndexMask | r);
            put16(d, at + 2 * code, out);
        }
    }
    /* the state records; two characters are a sequence */
    int nsequences = 0;
    CFIndex sidx = grow(d, 4 + 4 * nrecords);
    put32(d, type + 16, (UInt32)sidx);
    put16(d, sidx, kUCKeyStateRecordsIndexFormat);
    put16(d, sidx + 2, (UInt16)nrecords);
    for (int r = 0; r < nrecords; r++) {
        Boolean dead = FINCH_KEY_IS_DEAD(records[r]);
        CFIndex rec = grow(d, 8);
        put32(d, sidx + 4 + 4 * r, (UInt32)rec);
        put16(d, rec, dead ? 0xFFFF : records[r]);
        put16(d, rec + 2, dead ? (UInt16)(records[r] - kFinchKeyDead) : 0);
        put16(d, rec + 6, kUCKeyStateEntryTerminalFormat);
        UInt16 entries = 0;
        /* (every combination of two characters is counted here in the same order as below) */
        int sequence = 0;
        for (int i = 0; i < l->combination_count; i++) {
            const FinchKeyCombination *c = &l->combinations[i];
            if (c->cell == records[r]) {
                CFIndex e = grow(d, 4);
                put16(d, e, c->state);
                put16(d, e + 2, c->types[1] ? (UInt16)(kUCKeyOutputSequenceIndexMask | sequence) : c->types[0]);
                entries++;
            }
            sequence += c->types[1] != 0;
        }
        nsequences = sequence;
        put16(d, rec + 4, entries);
    }
    /* each dead state's terminator: its accent alone */
    CFIndex term = grow(d, 4 + 2 * ((l->state_count + 1) & ~1));
    put32(d, type + 20, (UInt32)term);
    put16(d, term, kUCKeyStateTerminatorsFormat);
    put16(d, term + 2, l->state_count);
    for (int a = 0; a < l->state_count; a++)
        put16(d, term + 4 + 2 * a, l->alone[a]);
    put32(d, type + 24, 0);
    if (nsequences) {
        CFIndex seq = grow(d, 4 + 2 * (nsequences + 1));
        put32(d, type + 24, (UInt32)seq);
        put16(d, seq, kUCKeySequenceDataIndexFormat);
        put16(d, seq + 2, (UInt16)nsequences);
        int n = 0;
        for (int i = 0; i < l->combination_count; i++)
            if (l->combinations[i].types[1]) {
                CFIndex chars = grow(d, 4);
                put16(d, seq + 4 + 2 * n++, (UInt16)(chars - seq));
                put16(d, chars, l->combinations[i].types[0]);
                put16(d, chars + 2, l->combinations[i].types[1]);
            }
        put16(d, seq + 4 + 2 * n, (UInt16)(CFDataGetLength(d) - seq));
    }
    return d;
}
