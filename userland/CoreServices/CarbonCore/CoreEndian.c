/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * CoreEndian.h: procedures that turn the numbers in a type of data around. The Resource
 * Manager calls them, as files have resources with the high byte first and programs have
 * them in the processor's order. Some types are known from the start, as on macOS; those
 * that aren't in the table below come as the file has them.
 */
#include "CarbonCore_Finch.h"

#include <pthread.h>

struct flipper {
    OSType domain, type;
    CoreEndianFlipProc procedure;
    void *context;
    struct flipper *next;
};

static struct flipper *flippers;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;

/* An item is a number of 2 or 4 bytes; from "*" on it goes round to the end. */
static const struct {
    OSType type;
    const char *layout;
} known[] = {
    {'thng', "44444" "42424242" "4424" "*4422"}, {'thga', "44444" "42424242" "44444"}, {'thnr', "4*224"},
    {'STR#', "2"}, {'MBAR', "2*2"}, {'vers', "42"}, {'FREF', "42"}, {'SIZE', "244"},
    {'clut', "4*2"}, {'dctb', "4*2"}, {'wctb', "4*2"}, {'actb', "4*2"}, {'cctb', "4*2"}, {'mctb', "2*2"},
    {'STR ', ""}, {'TEXT', ""}, {'PICT', ""}, {'ICN#', ""}, {'ics#', ""}, {'icns', ""}, {'PAT ', ""}, {'dlle', ""}, {'cfrg', ""},
};

static OSStatus
flip(OSType domain, OSType type, SInt16 id, void *data, ByteCount length, Boolean native, void *context)
{
    (void)domain, (void)type, (void)id, (void)native;
    UInt8 *p = data, *end = p + length;
    const char *again = NULL;
    for (const char *item = context;; item++) {
        if (*item == '*')
            again = ++item;
        else if (!*item && again)
            item = again;
        if (!*item || p == end)
            return noErr;
        size_t size = (size_t)(*item - '0');
        if ((size_t)(end - p) < size)
            return errCoreEndianDataTooShortForFormat;
        for (size_t i = 0; i < size / 2; i++) {
            UInt8 byte = p[i];
            p[i] = p[size - 1 - i];
            p[size - 1 - i] = byte;
        }
        p += size;
    }
}

/* Called with the lock. */
static struct flipper *
find(OSType domain, OSType type)
{
    static bool begun;
    if (!begun) {
        begun = true;
        for (size_t i = 0; i < sizeof known / sizeof *known; i++) {
            struct flipper *own = calloc(1, sizeof *own);
            *own = (struct flipper){kCoreEndianResourceManagerDomain, known[i].type, flip, (void *)known[i].layout, flippers};
            flippers = own;
        }
    }
    for (struct flipper *each = flippers; each; each = each->next)
        if (each->domain == domain && each->type == type)
            return each;
    return NULL;
}

OSStatus
CoreEndianInstallFlipper(OSType dataDomain, OSType dataType, CoreEndianFlipProc flipProc, void *refCon)
{
    pthread_mutex_lock(&lock);
    struct flipper *flipper = find(dataDomain, dataType);
    if (!flipper) {
        flipper = calloc(1, sizeof *flipper);
        *flipper = (struct flipper){dataDomain, dataType, NULL, NULL, flippers};
        flippers = flipper;
    }
    flipper->procedure = flipProc;
    flipper->context = refCon;
    pthread_mutex_unlock(&lock);
    return noErr;
}

OSStatus
CoreEndianGetFlipper(OSType dataDomain, OSType dataType, CoreEndianFlipProc *flipProc, void **refCon)
{
    pthread_mutex_lock(&lock);
    struct flipper *flipper = find(dataDomain, dataType);
    bool there = flipper && flipper->procedure;
    if (flipProc)
        *flipProc = there ? flipper->procedure : NULL;
    if (refCon)
        *refCon = there ? flipper->context : NULL;
    pthread_mutex_unlock(&lock);
    return there ? noErr : handlerNotFoundErr;
}

OSStatus
CoreEndianFlipData(OSType dataDomain, OSType dataType, SInt16 id, void *data, ByteCount dataLen, Boolean currentlyNative)
{
    CoreEndianFlipProc procedure = NULL;
    void *context = NULL;
    OSStatus error = CoreEndianGetFlipper(dataDomain, dataType, &procedure, &context);
    return error ? error : procedure(dataDomain, dataType, id, data, dataLen, currentlyNative, context);
}
