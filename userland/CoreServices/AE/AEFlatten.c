/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Flattened descriptors (AEFlattenDesc, AEUnflattenDesc): the bytes AE sends events to other
 * processes as, and that apps save. The layout is macOS's 'dle2', big-endian, worked out from
 * what AEFlattenDesc writes there:
 *
 *   'dle2' 0, then an item: type, size of the body, body
 *
 *   plain data   the bytes
 *   list         count 0, then the items, each padded to 2 bytes; before that,
 *                when it's not in another item, 0 0 24 'list'
 *   record       the same with 'reco', and each item's keyword before it; one of another
 *                type (coerced: 'obj ' and the like) never has the first part
 *   Apple event  0 0 (where the parameters start) 4 count 0 0 0 class ID (return ID),
 *                zeros, at 128 'aevt' 0x00010001, the attributes, ';;;;', the parameters
 *
 * macOS writes some attributes Finch's events don't have. What's read may come from any
 * process or file, so every length is checked, and nesting is limited.
 */
#include "AE_Finch.h"
#include <libkern/OSByteOrder.h>

#define MAGIC 'dle2'
#define EVENT_VERSION 0x00010001
#define EVENT_ATTRIBUTES 0x88 /* in an event's body, after 'aevt' and the version */
#define ATTRIBUTES_END ';;;;'
#define MAX_DEPTH 64

/* --- writing --- */

struct out {
    unsigned char *p; /* NULL: only count */
    Size size, at;
};

static void
put(struct out *o, const void *bytes, Size n)
{
    if (o->p && o->at + n <= o->size)
        memcpy(o->p + o->at, bytes, n);
    o->at += n;
}

static void
put32(struct out *o, uint32_t v)
{
    v = OSSwapHostToBigInt32(v);
    put(o, &v, 4);
}

static void
set32(struct out *o, Size at, uint32_t v)
{
    v = OSSwapHostToBigInt32(v);
    if (o->p && at + 4 <= o->size)
        memcpy(o->p + at, &v, 4);
}

static void
pad(struct out *o)
{
    if (o->at & 1)
        put(o, "", 1);
}

/*
 * The types macOS writes big-endian, and the sizes of the fields that takes ('.' for a byte
 * that stays); in parentheses, fields that repeat to the end. The rest is left as it is.
 */
static const char *
fields(DescType type)
{
    switch (type) {
    case typeSInt16: case typeUInt16: return "2";
    case typeSInt32: case typeUInt32: case typeIEEE32BitFloatingPoint: case typeType: case typeEnumerated: case typeKeyword:
    case typeProperty: case typeKernelProcessID: case typeMachPort: case typeAbsoluteOrdinal: case typeFixed:
    case typeApplSignature: case 'lfxd': case typeInsertionLoc: case typeLogicalDescriptor: case typeCurrentContainer:
        return "4";
    case typeSInt64: case typeIEEE64BitFloatingPoint: case typeLongDateTime: return "8";
    case typeProcessSerialNumber: case typeFixedPoint: return "44";
    case typeFixedRectangle: return "4444";
    case typeQDPoint: return "22";
    case typeQDRectangle: return "2222";
    case typeRGBColor: return "222";
    case 'exte': return "22222";
    case 'fss ': return "24";
    case typeDecimalStruct: return "..2";
    case typeUnicodeText: return "(2)";
    case typeScrapStyles: return "2(4222..2222)";
    }
    return "";
}

static void
swap(DescType type, unsigned char *p, Size n)
{
    const char *repeat = NULL;
    for (const char *f = fields(type); *f; f++) {
        if (*f == '(') {
            repeat = f;
            continue;
        }
        if (*f == ')') {
            f = repeat;
            continue;
        }
        Size u = *f == '.' ? 1 : *f - '0';
        if (n < u)
            return;
        for (Size i = 0; i < u / 2; i++) {
            unsigned char t = p[i];
            p[i] = p[u - 1 - i];
            p[u - 1 - i] = t;
        }
        p += u;
        n -= u;
    }
}

static void put_item(struct out *o, const AEDesc *d, int depth);

static void
put_items(struct out *o, const struct ae_items *items, bool keys, int depth)
{
    for (long i = 0; i < items->count; i++) {
        if (keys)
            put32(o, items->v[i].key);
        put_item(o, &items->v[i].desc, depth);
        pad(o);
    }
}

/* Lists and records have a header of their own when they're not in another. */
static bool headed(DescType type) { return type == typeAEList || type == typeAERecord; }

/* Attributes that are fields of an event's header. */
static bool
in_header(AEKeyword key)
{
    return key == keyEventClassAttr || key == keyEventIDAttr || key == keyReturnIDAttr;
}

static uint32_t
attribute32(struct ae_store *s, AEKeyword key, DescType type)
{
    struct ae_item *it = ae_find(&s->attrs, key);
    AEDesc d;
    uint32_t v = 0;
    if (it && !ae_coerce(&it->desc, type, &d)) {
        AEGetDescData(&d, &v, sizeof v);
        AEDisposeDesc(&d);
    }
    return v;
}

static void
put_item(struct out *o, const AEDesc *d, int depth)
{
    struct ae_store *s = ae_store(d);
    put32(o, d->descriptorType);
    Size size_at = o->at, body = o->at + 4;
    put32(o, 0);
    if (!s)
        return;
    switch (s->kind) {
    case AE_DATA:
        put(o, s + 1, s->size);
        if (o->p && o->at <= o->size)
            swap(d->descriptorType, o->p + body, s->size);
        break;
    case AE_LIST:
    case AE_RECORD:
        if (!depth && headed(d->descriptorType)) {
            put32(o, 0);
            put32(o, 0);
            put32(o, 24);
            put32(o, d->descriptorType);
        }
        put32(o, (uint32_t)s->items.count);
        put32(o, 0);
        put_items(o, &s->items, s->kind == AE_RECORD, depth + 1);
        break;
    case AE_EVENT:
        put32(o, 0);
        put32(o, 0);
        put32(o, 0); /* set below */
        put32(o, 4);
        put32(o, (uint32_t)s->items.count);
        for (int i = 0; i < 3; i++)
            put32(o, 0);
        put32(o, attribute32(s, keyEventClassAttr, typeType));
        put32(o, attribute32(s, keyEventIDAttr, typeType));
        put32(o, attribute32(s, keyReturnIDAttr, typeSInt32));
        while (o->at < body + EVENT_ATTRIBUTES - 8)
            put32(o, 0);
        put32(o, typeAppleEvent);
        put32(o, EVENT_VERSION);
        for (long i = 0; i < s->attrs.count; i++) {
            if (in_header(s->attrs.v[i].key))
                continue;
            put32(o, s->attrs.v[i].key);
            put_item(o, &s->attrs.v[i].desc, depth + 1);
            pad(o);
        }
        put32(o, ATTRIBUTES_END);
        set32(o, body + 8, (uint32_t)(o->at - body));
        put_items(o, &s->items, true, depth + 1);
        break;
    }
    set32(o, size_at, (uint32_t)(o->at - body));
}

static Size
flatten(const AEDesc *d, void *buffer, Size size)
{
    struct out o = {buffer, size, 0};
    put32(&o, MAGIC);
    put32(&o, 0);
    put_item(&o, d, 0);
    return o.at;
}

Size
AESizeOfFlattenedDesc(const AEDesc *theAEDesc)
{
    return theAEDesc ? flatten(theAEDesc, NULL, 0) : 0;
}

OSStatus
AEFlattenDesc(const AEDesc *theAEDesc, Ptr buffer, Size bufferSize, Size *actualSize)
{
    if (!theAEDesc)
        return paramErr;
    Size n = flatten(theAEDesc, NULL, 0);
    if (actualSize)
        *actualSize = n;
    if (n > bufferSize)
        return errAEBufferTooSmall;
    if (buffer)
        flatten(theAEDesc, buffer, n);
    return noErr;
}

/* --- reading --- */

struct in {
    const unsigned char *p;
    Size left;
};

static bool
get32(struct in *in, uint32_t *v)
{
    if (in->left < 4)
        return false;
    memcpy(v, in->p, 4);
    *v = OSSwapBigToHostInt32(*v);
    in->p += 4;
    in->left -= 4;
    return true;
}

/* The next n bytes on their own. */
static bool
sub(struct in *in, Size n, struct in *out)
{
    if (n < 0 || n > in->left)
        return false;
    *out = (struct in){in->p, n};
    in->p += n;
    in->left -= n;
    return true;
}

static OSErr get_item(struct in *in, int depth, AEDesc *out);

static OSErr
get_items(struct in *in, uint32_t count, bool keys, int depth, struct ae_items *items)
{
    const unsigned char *start = in->p;
    for (uint32_t i = 0; i < count; i++) {
        uint32_t key = typeWildCard, end;
        struct in peek = *in;
        if (count == UINT32_MAX && get32(&peek, &end) && end == ATTRIBUTES_END) {
            *in = peek;
            return noErr;
        }
        AEDesc d;
        if (keys && !get32(in, &key))
            return errAECorruptData;
        OSErr e = get_item(in, depth, &d);
        if (e)
            return e;
        if ((in->p - start) & 1 && in->left) {
            in->p++;
            in->left--;
        }
        e = ae_items_append(items, key, &d);
        if (e) {
            AEDisposeDesc(&d);
            return e;
        }
    }
    return count == UINT32_MAX ? errAECorruptData : noErr;
}

static OSErr
put_attribute(struct ae_store *s, AEKeyword key, DescType type, const void *p, Size n)
{
    AEDesc d;
    OSErr e = ae_make_data(type, p, n, &d);
    return e ? e : ae_items_append(&s->attrs, key, &d);
}

static OSErr
get_event(struct in body, int depth, struct ae_store *s)
{
    struct in all = body, head, attributes;
    uint32_t w[11], magic, version;
    if (!sub(&body, EVENT_ATTRIBUTES - 8, &head) || !get32(&body, &magic) || !get32(&body, &version) || magic != typeAppleEvent)
        return errAECorruptData;
    for (int i = 0; i < 11; i++)
        get32(&head, &w[i]);
    if (w[2] < EVENT_ATTRIBUTES || (Size)w[2] > all.left)
        return errAECorruptData;
    OSErr e;
    SInt32 rid = (SInt32)w[10];
    if ((e = put_attribute(s, keyEventClassAttr, typeType, &w[8], 4)) || (e = put_attribute(s, keyEventIDAttr, typeType, &w[9], 4)) ||
        (e = put_attribute(s, keyReturnIDAttr, typeSInt32, &rid, 4)))
        return e;
    sub(&body, (Size)w[2] - EVENT_ATTRIBUTES, &attributes);
    if ((e = get_items(&attributes, UINT32_MAX, true, depth, &s->attrs)))
        return e;
    return w[4] == UINT32_MAX ? errAECorruptData : get_items(&body, w[4], true, depth, &s->items);
}

/* Types of records apps make by coercing them. */
static bool
record_type(DescType type)
{
    return type == typeObjectSpecifier || type == typeCompDescriptor || type == typeLogicalDescriptor || type == typeRangeDescriptor ||
           type == typeInsertionLoc;
}

/* Types that hold text or a value, never a record's items. */
static bool
plain_type(DescType type)
{
    return type == typeNull || type == typeChar || type == typeUTF8Text || type == typeUTF16ExternalRepresentation || type == typeData ||
           type == typeFileURL || type == typeApplicationURL || type == typeApplicationBundleID || type == typeAlias ||
           type == typeBookmarkData || type == typeAuditToken || (*fields(type) && !record_type(type));
}

static OSErr
get_container(struct in body, DescType type, int depth, AEDesc *out)
{
    enum ae_kind kind = type == typeAEList ? AE_LIST : type == typeAppleEvent ? AE_EVENT : AE_RECORD;
    AEDesc d;
    OSErr e = ae_make_container(type, kind, &d);
    if (e)
        return e;
    if (kind == AE_EVENT) {
        e = get_event(body, depth + 1, ae_store(&d));
    } else {
        uint32_t w, count, zero;
        bool head = !depth && headed(type), ok = true;
        for (int i = 0; head && i < 4 && ok; i++)
            ok = get32(&body, &w);
        ok = ok && get32(&body, &count) && get32(&body, &zero) && !zero && count != UINT32_MAX;
        e = ok ? get_items(&body, count, kind == AE_RECORD, depth + 1, &ae_store(&d)->items) : errAECorruptData;
        if (!e && !head && body.left)
            e = errAECorruptData;
    }
    if (e)
        AEDisposeDesc(&d);
    else
        *out = d;
    return e;
}

static OSErr
get_item(struct in *in, int depth, AEDesc *out)
{
    uint32_t type, size, count = 0;
    struct in body, peek;
    AEInitializeDesc(out);
    if (depth > MAX_DEPTH || !get32(in, &type) || !get32(in, &size))
        return errAECorruptData;
    if (!sub(in, (Size)size, &body))
        return depth ? errAECorruptData : memFullErr;
    if (type == typeAEList || type == typeAERecord || type == typeAppleEvent)
        return get_container(body, type, depth, out);
    /* A record of another type isn't marked as one: it's what reads as one to the last byte. */
    peek = body;
    if (!plain_type(type) && get32(&peek, &count) && (count || record_type(type)) && !get_container(body, type, depth, out))
        return noErr;
    OSErr e = ae_make_data(type, body.p, body.left, out);
    if (!e && type != typeNull)
        swap(type, (unsigned char *)(ae_store(out) + 1), body.left);
    return e;
}

OSStatus
AEUnflattenDescFromBytes(const void *buffer, size_t bufferLen, AEDesc *result)
{
    struct in in = {buffer, (Size)bufferLen};
    uint32_t magic, zero;
    if (!result)
        return paramErr;
    AEInitializeDesc(result);
    if (!buffer || !get32(&in, &magic) || !get32(&in, &zero) || magic != MAGIC)
        return paramErr;
    if (bufferLen < 16)
        return memFullErr; /* (as macOS's: cut short before its type and size) */
    return get_item(&in, 0, result);
}

OSStatus
AEUnflattenDesc(const void *buffer, AEDesc *result)
{
    /* (the caller vouches for the buffer: it holds what its header says) */
    uint32_t size;
    if (!buffer)
        return paramErr;
    memcpy(&size, (const char *)buffer + 12, 4);
    return AEUnflattenDescFromBytes(buffer, 16 + (size_t)OSSwapBigToHostInt32(size), result);
}
