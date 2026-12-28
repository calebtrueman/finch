/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Format descriptions of timed metadata, time codes, text and closed captions to and from the sample
 * descriptions files have ('stsd' entries), Finch's, laid out as Apple's: sixteen bytes that are alike
 * (the size, the format, six zeros and the data reference index, left 0xffff), then
 *
 *   mebx   a 'keys' box of a box for each key, named by its local ID: 'keyd' (namespace and value),
 *          'dtyp' (data type), 'loca' (language), 'sdpd', 'setu' and 'ctps' (the types its own conforms to)
 *   tmcd   and tc64: flags, time scale, frame duration and frames a second, and 'name', the source's; the
 *          counters are the same formats with a flag of their own
 *   text   QuickTime's text: flags, justification, colours, the box, the first style and the font
 *   tx3g   3GPP's timed text: the same in fewer bytes, and 'ftab', the fonts
 *   c608   and other captions: nothing more
 *
 * A time code's keeps the whole of what it was read from, which is written out again as it was.
 */
#include "CMInternal.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { Header = 16, BadKeys = -12894 };
#define Bad kCMFormatDescriptionBridgeError_InvalidSerializedSampleDescription
#define NotOurs kCMFormatDescriptionBridgeError_InvalidParameter

typedef struct {
    UInt8 *bytes;
    size_t size, room;
} Out;

static void
put(Out *o, const void *p, size_t n)
{
    if (o->size + n > o->room) {
        o->room = (o->size + n) * 2;
        o->bytes = realloc(o->bytes, o->room);
    }
    if (n)
        memcpy(o->bytes + o->size, p, n);
    o->size += n;
}

static void
put_int(Out *o, int64_t v, int bytes)
{
    UInt8 b[8];
    for (int i = 0; i < bytes; i++)
        b[i] = (UInt8)(v >> 8 * (bytes - 1 - i));
    put(o, b, (size_t)bytes);
}

/* A box: begin gives where it starts, for end to write its size. */
static size_t
begin(Out *o, uint32_t type)
{
    size_t at = o->size;
    put_int(o, 0, 4);
    put_int(o, type, 4);
    return at;
}

static void
end(Out *o, size_t at)
{
    for (int i = 0; i < 4; i++)
        o->bytes[at + (size_t)i] = (UInt8)((o->size - at) >> 8 * (3 - i));
}

static size_t
begin_entry(Out *o, uint32_t format)
{
    size_t at = begin(o, format);
    put(o, "\0\0\0\0\0\0\xff\xff", 8);
    return at;
}

static OSStatus
give(CFAllocatorRef allocator, Out *o, OSStatus e, CMBlockBufferRef *out)
{
    CMBlockBufferRef b = NULL;
    if (!e)
        e = CMBlockBufferCreateWithMemoryBlock(allocator, NULL, o->size, allocator, NULL, 0, o->size, kCMBlockBufferAssureMemoryNowFlag, &b);
    if (!e)
        e = CMBlockBufferReplaceDataBytes(o->bytes, b, 0, o->size);
    free(o->bytes);
    if (e && b) {
        CFRelease(b);
        b = NULL;
    }
    *out = b;
    return e;
}

static int64_t
get(const UInt8 *p, int bytes)
{
    int64_t v = (int8_t)p[0];
    for (int i = 1; i < bytes; i++)
        v = v << 8 | p[i];
    return v;
}

static uint32_t
get32(const UInt8 *p)
{
    return (uint32_t)get(p, 4);
}

static CFMutableDictionaryRef
new_dictionary(void)
{
    return CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
}

static void
set(CFMutableDictionaryRef d, CFStringRef key, CFTypeRef value)
{
    if (value) {
        CFDictionarySetValue(d, key, value);
        CFRelease(value);
    }
}

static CFNumberRef
number(int64_t v, int bytes)
{
    int8_t v8 = (int8_t)v;
    int16_t v16 = (int16_t)v;
    int32_t v32 = (int32_t)v;
    return CFNumberCreate(NULL, bytes == 1 ? kCFNumberSInt8Type : bytes == 2 ? kCFNumberSInt16Type : kCFNumberSInt32Type,
                          bytes == 1 ? (void *)&v8 : bytes == 2 ? (void *)&v16 : (void *)&v32);
}

static bool
whole(CFTypeRef v, int64_t *out)
{
    return v && CFGetTypeID(v) == CFNumberGetTypeID() && (CFNumberGetValue(v, kCFNumberSInt64Type, out) || true);
}

static CFTypeRef
typed(CFTypeRef v, CFTypeID type)
{
    return v && CFGetTypeID(v) == type ? v : NULL;
}

/* A block buffer's bytes given to a function that takes them in a row. */
typedef OSStatus (*Reader)(CFAllocatorRef allocator, const uint8_t *data, size_t size, CMMediaType media, CMFormatDescriptionRef *out);

static OSStatus
from_block(Reader read, CFAllocatorRef allocator, CMBlockBufferRef block, CMMediaType media, CMFormatDescriptionRef *out)
{
    if (!block || !out)
        return kCMFormatDescriptionBridgeError_InvalidParameter;
    size_t n = CMBlockBufferGetDataLength(block);
    uint8_t *bytes = malloc(n ? n : 1);
    OSStatus e = CMBlockBufferCopyDataBytes(block, 0, n, bytes);
    if (!e)
        e = read(allocator, bytes, n, media, out);
    free(bytes);
    return e;
}

/* --- timed metadata --- */

#define KEY(name) CFSTR("MetadataKey" name)

static void
put_data_type(Out *o, CFDictionaryRef entry)
{
    CFDataRef type = typed(CFDictionaryGetValue(entry, KEY("DataType")), CFDataGetTypeID());
    int64_t space = 0;
    whole(CFDictionaryGetValue(entry, KEY("DataTypeNameSpace")), &space);
    size_t box = begin(o, 'dtyp');
    put_int(o, space, 4);
    if (type)
        put(o, CFDataGetBytePtr(type), (size_t)CFDataGetLength(type));
    end(o, box);
}

static void
put_key(Out *o, CFDictionaryRef entry)
{
    int64_t id = 0, space = 0;
    whole(CFDictionaryGetValue(entry, KEY("LocalID")), &id);
    whole(CFDictionaryGetValue(entry, KEY("Namespace")), &space);
    size_t key = begin(o, (uint32_t)id), box = begin(o, 'keyd');
    put_int(o, space, 4);
    CFTypeRef value = CFDictionaryGetValue(entry, KEY("Value"));
    if (value && CFGetTypeID(value) == CFDataGetTypeID())
        put(o, CFDataGetBytePtr(value), (size_t)CFDataGetLength(value));
    end(o, box);
    put_data_type(o, entry);
    CFStringRef language = typed(CFDictionaryGetValue(entry, KEY("LanguageTag")), CFStringGetTypeID());
    char text[256];
    if (language && CFStringGetCString(language, text, sizeof text, kCFStringEncodingUTF8)) {
        box = begin(o, 'loca');
        put(o, text, strlen(text) + 1);
        end(o, box);
    }
    CFDictionaryRef dependency = typed(CFDictionaryGetValue(entry, KEY("StructuralDependency")), CFDictionaryGetTypeID());
    if (dependency) {
        box = begin(o, 'sdpd');
        CFTypeRef invalid = CFDictionaryGetValue(dependency, kCMMetadataFormatDescription_StructuralDependencyKey_DependencyIsInvalidFlag);
        if (invalid) {
            size_t inner = begin(o, 'sdpi');
            put_int(o, CFEqual(invalid, kCFBooleanTrue), 4);
            end(o, inner);
        }
        end(o, box);
    }
    CFDataRef setup = typed(CFDictionaryGetValue(entry, KEY("SetupData")), CFDataGetTypeID());
    if (setup) {
        box = begin(o, 'setu');
        put(o, CFDataGetBytePtr(setup), (size_t)CFDataGetLength(setup));
        end(o, box);
    }
    CFArrayRef conforming = typed(CFDictionaryGetValue(entry, KEY("ConformingDataTypes")), CFArrayGetTypeID());
    if (conforming) {
        box = begin(o, 'ctps');
        for (CFIndex i = 0; i < CFArrayGetCount(conforming); i++)
            put_data_type(o, CFArrayGetValueAtIndex(conforming, i));
        end(o, box);
    }
    end(o, key);
}

OSStatus
CMMetadataFormatDescriptionCopyAsBigEndianMetadataDescriptionBlockBuffer(CFAllocatorRef allocator, CMMetadataFormatDescriptionRef metadataFormatDescription,
                                                                         CMMetadataDescriptionFlavor flavor, CMBlockBufferRef *blockBufferOut)
{
    (void)flavor;
    if (!metadataFormatDescription || !blockBufferOut)
        return kCMFormatDescriptionBridgeError_InvalidParameter;
    *blockBufferOut = NULL;
    CFDictionaryRef table = typed(CMFormatDescriptionGetExtension(metadataFormatDescription, CFSTR("MetadataKeyTable")), CFDictionaryGetTypeID());
    if (CMFormatDescriptionGetMediaType(metadataFormatDescription) != kCMMediaType_Metadata ||
        CMFormatDescriptionGetMediaSubType(metadataFormatDescription) != kCMMetadataFormatType_Boxed || !table)
        return NotOurs;
    Out o = {0};
    size_t entry = begin_entry(&o, kCMMetadataFormatType_Boxed), keys = begin(&o, 'keys');
    CFIndex n = CFDictionaryGetCount(table);
    const void **values = malloc(sizeof(void *) * (size_t)(n + 1));
    CFDictionaryGetKeysAndValues(table, NULL, values);
    for (CFIndex i = 0; i < n; i++)
        put_key(&o, values[i]);
    free(values);
    end(&o, keys);
    end(&o, entry);
    return give(allocator, &o, noErr, blockBufferOut);
}

/* The next box in p..end; false when there is none, or in *bad when it doesn't fit. */
static bool
next_box(const UInt8 **p, const UInt8 *stop, uint32_t *type, const UInt8 **body, size_t *size, bool *bad)
{
    if (*p == stop)
        return false;
    size_t left = (size_t)(stop - *p), n = left < 8 ? 0 : get32(*p);
    if (n < 8 || n > left) {
        *bad = true;
        return false;
    }
    *type = get32(*p + 4);
    *body = *p + 8;
    *size = n - 8;
    *p += n;
    return true;
}

static bool
read_data_type(CFMutableDictionaryRef into, const UInt8 *b, size_t n)
{
    if (n < 4)
        return false;
    set(into, KEY("DataTypeNameSpace"), number(get32(b), 4));
    set(into, KEY("DataType"), CFDataCreate(NULL, b + 4, (CFIndex)n - 4));
    return true;
}

static CFMutableDictionaryRef
read_key(uint32_t id, const UInt8 *p, size_t size, bool *bad)
{
    CFMutableDictionaryRef entry = new_dictionary();
    const UInt8 *stop = p + size, *b;
    uint32_t type;
    size_t n;
    set(entry, KEY("LocalID"), number(id, 4));
    while (next_box(&p, stop, &type, &b, &n, bad)) {
        if (type == 'keyd') {
            if (n < 4) {
                *bad = true;
                break;
            }
            set(entry, KEY("Namespace"), number(get32(b), 4));
            set(entry, KEY("Value"), CFDataCreate(NULL, b + 4, (CFIndex)n - 4));
        } else if (type == 'dtyp') {
            *bad |= !read_data_type(entry, b, n);
        } else if (type == 'loca') {
            set(entry, KEY("LanguageTag"), CFStringCreateWithBytes(NULL, b, (CFIndex)strnlen((const char *)b, n), kCFStringEncodingUTF8, false));
        } else if (type == 'setu') {
            set(entry, KEY("SetupData"), CFDataCreate(NULL, b, (CFIndex)n));
        } else if (type == 'sdpd') {
            CFMutableDictionaryRef dependency = new_dictionary();
            const UInt8 *in = b, *body;
            while (next_box(&in, b + n, &type, &body, &size, bad))
                if (type == 'sdpi' && size >= 4)
                    CFDictionarySetValue(dependency, kCMMetadataFormatDescription_StructuralDependencyKey_DependencyIsInvalidFlag,
                                         get32(body) ? kCFBooleanTrue : kCFBooleanFalse);
            set(entry, KEY("StructuralDependency"), dependency);
        } else if (type == 'ctps') {
            CFMutableArrayRef types = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
            const UInt8 *in = b, *body;
            while (next_box(&in, b + n, &type, &body, &size, bad)) {
                CFMutableDictionaryRef one = new_dictionary();
                if (type == 'dtyp' && read_data_type(one, body, size))
                    CFArrayAppendValue(types, one);
                CFRelease(one);
            }
            set(entry, KEY("ConformingDataTypes"), types);
        }
    }
    return entry;
}

static OSStatus
read_metadata(CFAllocatorRef allocator, const uint8_t *data, size_t size, CMMediaType media, CMFormatDescriptionRef *out)
{
    if (!data || !out)
        return kCMFormatDescriptionBridgeError_InvalidParameter;
    *out = NULL;
    if (size < Header)
        return Bad;
    const UInt8 *p = data + Header, *stop = data + size, *b;
    uint32_t type;
    size_t n;
    bool bad = false;
    CFMutableDictionaryRef extensions = NULL;
    while (!extensions && next_box(&p, stop, &type, &b, &n, &bad)) {
        if (type != 'keys')
            continue;
        CFMutableDictionaryRef table = new_dictionary();
        const UInt8 *in = b, *body;
        uint32_t id;
        size_t length;
        while (next_box(&in, b + n, &id, &body, &length, &bad)) {
            CFStringRef name = CFStringCreateWithFormat(NULL, NULL, CFSTR("%u"), id);
            set(table, name, read_key(id, body, length, &bad));
            CFRelease(name);
        }
        extensions = new_dictionary();
        set(extensions, CFSTR("MetadataKeyTable"), table);
    }
    OSStatus e = bad ? BadKeys : CMFormatDescriptionCreate(allocator, media, get32(data + 4), extensions, out);
    if (extensions)
        CFRelease(extensions);
    return e;
}

OSStatus
CMMetadataFormatDescriptionCreateFromBigEndianMetadataDescriptionData(CFAllocatorRef allocator, const uint8_t *metadataDescriptionData, size_t size,
                                                                      CMMetadataDescriptionFlavor flavor, CMMetadataFormatDescriptionRef *formatDescriptionOut)
{
    (void)flavor;
    return read_metadata(allocator, metadataDescriptionData, size, kCMMediaType_Metadata, formatDescriptionOut);
}

OSStatus
CMMetadataFormatDescriptionCreateFromBigEndianMetadataDescriptionBlockBuffer(CFAllocatorRef allocator, CMBlockBufferRef metadataDescriptionBlockBuffer,
                                                                             CMMetadataDescriptionFlavor flavor, CMMetadataFormatDescriptionRef *formatDescriptionOut)
{
    (void)flavor;
    return from_block(read_metadata, allocator, metadataDescriptionBlockBuffer, kCMMediaType_Metadata, formatDescriptionOut);
}

/* --- time codes --- */

enum { TimeCodeSize = 34, CounterFlag = 1 << 3 };

OSStatus
CMTimeCodeFormatDescriptionCopyAsBigEndianTimeCodeDescriptionBlockBuffer(CFAllocatorRef allocator, CMTimeCodeFormatDescriptionRef timeCodeFormatDescription,
                                                                         CMTimeCodeDescriptionFlavor flavor, CMBlockBufferRef *blockBufferOut)
{
    (void)flavor;
    if (!timeCodeFormatDescription || !blockBufferOut)
        return kCMFormatDescriptionBridgeError_InvalidParameter;
    *blockBufferOut = NULL;
    if (CMFormatDescriptionGetMediaType(timeCodeFormatDescription) != kCMMediaType_TimeCode)
        return NotOurs;
    Out o = {0};
    CFDataRef verbatim = typed(CMFormatDescriptionGetExtension(timeCodeFormatDescription, kCMFormatDescriptionExtension_VerbatimSampleDescription), CFDataGetTypeID());
    if (verbatim) {
        put(&o, CFDataGetBytePtr(verbatim), (size_t)CFDataGetLength(verbatim));
        return give(allocator, &o, noErr, blockBufferOut);
    }
    CMTime frame = CMTimeCodeFormatDescriptionGetFrameDuration(timeCodeFormatDescription);
    FourCharCode format = CMFormatDescriptionGetMediaSubType(timeCodeFormatDescription);
    bool counter = format == kCMTimeCodeFormatType_Counter32 || format == kCMTimeCodeFormatType_Counter64;
    if (counter)
        format = format == kCMTimeCodeFormatType_Counter32 ? kCMTimeCodeFormatType_TimeCode32 : kCMTimeCodeFormatType_TimeCode64;
    size_t entry = begin_entry(&o, format);
    put_int(&o, 0, 4);
    put_int(&o, CMTimeCodeFormatDescriptionGetTimeCodeFlags(timeCodeFormatDescription) | (counter ? CounterFlag : 0), 4);
    put_int(&o, frame.timescale, 4);
    put_int(&o, frame.value, 4);
    put_int(&o, CMTimeCodeFormatDescriptionGetFrameQuanta(timeCodeFormatDescription), 1);
    put_int(&o, 0, 1);
    CFDictionaryRef source = typed(CMFormatDescriptionGetExtension(timeCodeFormatDescription, kCMTimeCodeFormatDescriptionExtension_SourceReferenceName),
                                   CFDictionaryGetTypeID());
    CFStringRef name = source ? typed(CFDictionaryGetValue(source, kCMTimeCodeFormatDescriptionKey_Value), CFStringGetTypeID()) : NULL;
    if (name) {
        int64_t language = 0;
        whole(CFDictionaryGetValue(source, kCMTimeCodeFormatDescriptionKey_LangCode), &language);
        CFDataRef text = CFStringCreateExternalRepresentation(NULL, name, kCFStringEncodingUTF8, '?');
        size_t box = begin(&o, 'name');
        put_int(&o, CFDataGetLength(text), 2);
        put_int(&o, language, 2);
        put(&o, CFDataGetBytePtr(text), (size_t)CFDataGetLength(text));
        end(&o, box);
        CFRelease(text);
    }
    end(&o, entry);
    return give(allocator, &o, noErr, blockBufferOut);
}

static OSStatus
read_timecode(CFAllocatorRef allocator, const uint8_t *data, size_t size, CMMediaType media, CMFormatDescriptionRef *out)
{
    (void)media;
    if (!data || !out || size < TimeCodeSize)
        return kCMFormatDescriptionBridgeError_InvalidParameter;
    *out = NULL;
    CFMutableDictionaryRef extensions = new_dictionary();
    set(extensions, kCMFormatDescriptionExtension_VerbatimSampleDescription, CFDataCreate(NULL, data, (CFIndex)size));
    const UInt8 *p = data + TimeCodeSize, *b;
    uint32_t type;
    size_t n;
    bool bad = false;
    while (size - (size_t)(p - data) >= 8 && next_box(&p, data + size, &type, &b, &n, &bad))
        if (type == 'name' && n >= 4 && (size_t)(get32(b) >> 16) <= n - 4) {
            CFMutableDictionaryRef name = new_dictionary();
            set(name, kCMTimeCodeFormatDescriptionKey_Value, CFStringCreateWithBytes(NULL, b + 4, (CFIndex)(get32(b) >> 16), kCFStringEncodingUTF8, false));
            set(name, kCMTimeCodeFormatDescriptionKey_LangCode, number(get(b + 2, 2), 4));
            set(extensions, kCMTimeCodeFormatDescriptionExtension_SourceReferenceName, name);
        }
    FourCharCode format = get32(data + 4);
    uint32_t flags = get32(data + 20);
    if (flags & CounterFlag)
        format = format == kCMTimeCodeFormatType_TimeCode32 ? kCMTimeCodeFormatType_Counter32 : format == kCMTimeCodeFormatType_TimeCode64 ? kCMTimeCodeFormatType_Counter64 : format;
    OSStatus e = bad ? Bad : CMTimeCodeFormatDescriptionCreate(allocator, format, CMTimeMake(get32(data + 28), (int32_t)get32(data + 24)), data[32],
                                                               flags & ~(uint32_t)CounterFlag, extensions, out);
    CFRelease(extensions);
    return e;
}

OSStatus
CMTimeCodeFormatDescriptionCreateFromBigEndianTimeCodeDescriptionData(CFAllocatorRef allocator, const uint8_t *timeCodeDescriptionData, size_t size,
                                                                      CMTimeCodeDescriptionFlavor flavor, CMTimeCodeFormatDescriptionRef *formatDescriptionOut)
{
    (void)flavor;
    return read_timecode(allocator, timeCodeDescriptionData, size, kCMMediaType_TimeCode, formatDescriptionOut);
}

OSStatus
CMTimeCodeFormatDescriptionCreateFromBigEndianTimeCodeDescriptionBlockBuffer(CFAllocatorRef allocator, CMBlockBufferRef timeCodeDescriptionBlockBuffer,
                                                                             CMTimeCodeDescriptionFlavor flavor, CMTimeCodeFormatDescriptionRef *formatDescriptionOut)
{
    (void)flavor;
    return from_block(read_timecode, allocator, timeCodeDescriptionBlockBuffer, kCMMediaType_TimeCode, formatDescriptionOut);
}

/* --- text --- */

/* A field: how many bytes, and its key, which for one in a dictionary follows the dictionary's. */
struct Field {
    const CFStringRef *in, *key;
    int bytes;
};
#define T(name) &kCMTextFormatDescription##name
#define COLOUR(in, n) {in, T(Color_Red), n}, {in, T(Color_Green), n}, {in, T(Color_Blue), n}
#define BOX {T(Extension_DefaultTextBox), T(Rect_Top), 2}, {T(Extension_DefaultTextBox), T(Rect_Left), 2}, {T(Extension_DefaultTextBox), T(Rect_Bottom), 2}, \
            {T(Extension_DefaultTextBox), T(Rect_Right), 2}
#define STYLE(name, n) {T(Extension_DefaultStyle), T(Style_##name), n}
/* (the colour in the style is a dictionary in a dictionary: its fields' `in` is the colour's own key) */
static const struct Field quicktime[] = {
    {NULL, T(Extension_DisplayFlags), 4}, {NULL, T(Extension_TextJustification), 4}, COLOUR(T(Extension_BackgroundColor), 2), BOX,
    STYLE(StartChar, 4), STYLE(Height, 2), STYLE(Ascent, 2), STYLE(Font, 2), STYLE(FontFace, 1), {NULL, NULL, 1}, STYLE(FontSize, 2),
    COLOUR(T(Style_ForegroundColor), 2),
}, mobile[] = {
    {NULL, T(Extension_DisplayFlags), 4}, {NULL, T(Extension_HorizontalJustification), 1}, {NULL, T(Extension_VerticalJustification), 1},
    COLOUR(T(Extension_BackgroundColor), 1), {T(Extension_BackgroundColor), T(Color_Alpha), 1}, BOX,
    STYLE(StartChar, 2), STYLE(EndChar, 2), STYLE(Font, 2), STYLE(FontFace, 1), STYLE(FontSize, 1),
    COLOUR(T(Style_ForegroundColor), 1), {T(Style_ForegroundColor), T(Color_Alpha), 1},
};
#define COUNT(a) (sizeof(a) / sizeof *(a))

static const struct Field *
fields_of(FourCharCode format, size_t *count)
{
    *count = format == kCMTextFormatType_QTText ? COUNT(quicktime) : format == kCMTextFormatType_3GText ? COUNT(mobile) : 0;
    return format == kCMTextFormatType_QTText ? quicktime : mobile;
}

static size_t
fields_size(FourCharCode format)
{
    size_t count, size = 0;
    const struct Field *f = fields_of(format, &count);
    for (size_t i = 0; i < count; i++)
        size += (size_t)f[i].bytes;
    return size;
}

static bool
is_text(CMMediaType media)
{
    return media == kCMMediaType_Text || media == kCMMediaType_Subtitle;
}

static CFComparisonResult
in_order(const void *a, const void *b, void *context)
{
    (void)context;
    return CFStringCompare(a, b, 0);
}

/* The boxes at the end of an entry, by name. */
static void
put_atoms(Out *o, CFDictionaryRef atoms)
{
    CFIndex n = atoms ? CFDictionaryGetCount(atoms) : 0;
    const void **keys = calloc((size_t)n + 1, sizeof *keys);
    if (n)
        CFDictionaryGetKeysAndValues(atoms, keys, NULL);
    CFMutableArrayRef sorted = CFArrayCreateMutable(NULL, 0, NULL);
    for (CFIndex i = 0; i < n; i++)
        CFArrayAppendValue(sorted, keys[i]);
    CFArraySortValues(sorted, CFRangeMake(0, n), in_order, NULL);
    for (CFIndex i = 0; i < n; i++) {
        CFStringRef key = CFArrayGetValueAtIndex(sorted, i);
        CFDataRef data = typed(CFDictionaryGetValue(atoms, key), CFDataGetTypeID());
        UInt8 type[5];
        if (!data || !CFStringGetCString(key, (char *)type, sizeof type, kCFStringEncodingMacRoman) || strlen((char *)type) != 4)
            continue;
        size_t box = begin(o, get32(type));
        put(o, CFDataGetBytePtr(data), (size_t)CFDataGetLength(data));
        end(o, box);
    }
    CFRelease(sorted);
    free(keys);
}

OSStatus
CMTextFormatDescriptionCopyAsBigEndianTextDescriptionBlockBuffer(CFAllocatorRef allocator, CMTextFormatDescriptionRef textFormatDescription,
                                                                 CMTextDescriptionFlavor flavor, CMBlockBufferRef *blockBufferOut)
{
    (void)flavor;
    if (!textFormatDescription || !blockBufferOut)
        return kCMFormatDescriptionBridgeError_InvalidParameter;
    *blockBufferOut = NULL;
    if (!is_text(CMFormatDescriptionGetMediaType(textFormatDescription)))
        return NotOurs;
    FourCharCode format = CMFormatDescriptionGetMediaSubType(textFormatDescription);
    OSStatus missing = CMFormatDescriptionGetExtensions(textFormatDescription) ? kCMFormatDescriptionBridgeError_InvalidFormatDescription : NotOurs;
    if (format != kCMTextFormatType_QTText && format != kCMTextFormatType_3GText && format != kCMSubtitleFormatType_WebVTT)
        return missing;
    size_t count;
    const struct Field *fields = fields_of(format, &count);
    CFDictionaryRef style = typed(CMFormatDescriptionGetExtension(textFormatDescription, kCMTextFormatDescriptionExtension_DefaultStyle), CFDictionaryGetTypeID());
    OSStatus e = noErr;
    Out o = {0};
    size_t entry = begin_entry(&o, format);
    for (size_t i = 0; i < count; i++) {
        const struct Field *f = fields + i;
        CFTypeRef from = NULL, value = NULL;
        if (!f->key) {
            put_int(&o, 0, f->bytes);
            continue;
        }
        if (!f->in)
            value = CMFormatDescriptionGetExtension(textFormatDescription, *f->key);
        else if (f->in == T(Style_ForegroundColor))
            from = style ? CFDictionaryGetValue(style, *f->in) : NULL;
        else
            from = CMFormatDescriptionGetExtension(textFormatDescription, *f->in);
        if (typed(from, CFDictionaryGetTypeID()))
            value = CFDictionaryGetValue(from, *f->key);
        int64_t v = 0;
        if (!whole(value, &v))
            e = missing;
        put_int(&o, v, f->bytes);
    }
    if (format == kCMTextFormatType_QTText) {
        CFStringRef font = typed(CMFormatDescriptionGetExtension(textFormatDescription, kCMTextFormatDescriptionExtension_DefaultFontName), CFStringGetTypeID());
        UInt8 name[256] = {0};
        CFIndex used = 0;
        if (font)
            CFStringGetBytes(font, CFRangeMake(0, CFStringGetLength(font)), kCFStringEncodingMacRoman, '?', false, name + 1, 255, &used);
        name[0] = (UInt8)used;
        put(&o, name, (size_t)used + 1);
    } else if (format == kCMTextFormatType_3GText) {
        CFDictionaryRef fonts = typed(CMFormatDescriptionGetExtension(textFormatDescription, kCMTextFormatDescriptionExtension_FontTable), CFDictionaryGetTypeID());
        if (fonts) {
            CFIndex n = CFDictionaryGetCount(fonts);
            const void **keys = malloc(sizeof(void *) * (size_t)(2 * n + 1)), **names = keys + n;
            CFDictionaryGetKeysAndValues(fonts, keys, names);
            size_t box = begin(&o, 'ftab');
            put_int(&o, n, 2);
            for (CFIndex i = 0; i < n; i++) {
                UInt8 name[255];
                CFIndex used = 0;
                CFStringGetBytes(names[i], CFRangeMake(0, CFStringGetLength(names[i])), kCFStringEncodingUTF8, '?', false, name, sizeof name, &used);
                put_int(&o, CFStringGetIntValue(keys[i]), 2);
                put_int(&o, used, 1);
                put(&o, name, (size_t)used);
            }
            end(&o, box);
            free(keys);
        }
    }
    if (format != kCMTextFormatType_QTText)
        put_atoms(&o, typed(CMFormatDescriptionGetExtension(textFormatDescription, kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms), CFDictionaryGetTypeID()));
    end(&o, entry);
    return give(allocator, &o, e, blockBufferOut);
}

static CFMutableDictionaryRef
inner(CFMutableDictionaryRef d, CFStringRef key)
{
    CFMutableDictionaryRef found = (CFMutableDictionaryRef)CFDictionaryGetValue(d, key);
    if (!found) {
        found = new_dictionary();
        CFDictionarySetValue(d, key, found);
        CFRelease(found);
    }
    return found;
}

static CFDictionaryRef
read_fonts(const UInt8 *b, size_t n)
{
    if (n < 2)
        return NULL;
    CFMutableDictionaryRef fonts = new_dictionary();
    size_t at = 2;
    for (int64_t left = get(b, 2) & 0xffff; left > 0; left--) {
        if (at + 3 > n || at + 3 + b[at + 2] > n) {
            CFRelease(fonts);
            return NULL;
        }
        CFStringRef id = CFStringCreateWithFormat(NULL, NULL, CFSTR("%d"), (int)(get(b + at, 2) & 0xffff));
        set(fonts, id, CFStringCreateWithBytes(NULL, b + at + 3, b[at + 2], kCFStringEncodingUTF8, false));
        CFRelease(id);
        at += 3 + (size_t)b[at + 2];
    }
    return fonts;
}

static OSStatus
read_text(CFAllocatorRef allocator, const uint8_t *data, size_t size, CMMediaType media, CMFormatDescriptionRef *out)
{
    if (!data || !out)
        return kCMFormatDescriptionBridgeError_InvalidParameter;
    *out = NULL;
    FourCharCode format = size < Header ? 0 : get32(data + 4);
    if (size >= Header && format != kCMTextFormatType_QTText && format != kCMTextFormatType_3GText && format != kCMSubtitleFormatType_WebVTT)
        return format == 'stpp' ? Bad : kCMFormatDescriptionBridgeError_UnsupportedSampleDescriptionFlavor;
    size_t count, at = Header;
    const struct Field *fields = fields_of(format, &count);
    if (size < Header + fields_size(format))
        return Bad;
    CFMutableDictionaryRef extensions = new_dictionary();
    OSStatus e = noErr;
    for (size_t i = 0; i < count; at += (size_t)fields[i++].bytes) {
        const struct Field *f = fields + i;
        if (!f->key)
            continue;
        CFMutableDictionaryRef into = !f->in ? extensions : f->in == T(Style_ForegroundColor)
                                          ? inner(inner(extensions, kCMTextFormatDescriptionExtension_DefaultStyle), *f->in) : inner(extensions, *f->in);
        set(into, *f->key, number(get(data + at, f->bytes), f->bytes));
    }
    if (format == kCMTextFormatType_QTText && at < size) {
        if (at + 1 + data[at] > size)
            e = Bad;
        else
            set(extensions, kCMTextFormatDescriptionExtension_DefaultFontName, CFStringCreateWithBytes(NULL, data + at + 1, data[at], kCFStringEncodingMacRoman, false));
    } else {
        const UInt8 *p = data + at, *b;
        uint32_t type;
        size_t n;
        bool bad = false; /* (fonts that don't fit are left out) */
        while (next_box(&p, data + size, &type, &b, &n, &bad))
            if (type == 'ftab' && format == kCMTextFormatType_3GText)
                set(extensions, kCMTextFormatDescriptionExtension_FontTable, read_fonts(b, n));
            else if (type && n) {
                CFMutableDictionaryRef atoms = inner(extensions, kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms);
                CFStringRef key = CFStringCreateWithBytes(NULL, (UInt8[]){type >> 24, type >> 16 & 255, type >> 8 & 255, type & 255}, 4, kCFStringEncodingMacRoman, false);
                if (!CFDictionaryContainsKey(atoms, key)) /* (the first of a kind) */
                    set(atoms, key, CFDataCreate(NULL, b, (CFIndex)n));
                CFRelease(key);
            }
    }
    if (!e)
        e = CMFormatDescriptionCreate(allocator, media, format, extensions, out);
    CFRelease(extensions);
    return e;
}

OSStatus
CMTextFormatDescriptionCreateFromBigEndianTextDescriptionData(CFAllocatorRef allocator, const uint8_t *textDescriptionData, size_t size,
                                                              CMTextDescriptionFlavor flavor, CMMediaType mediaType, CMTextFormatDescriptionRef *formatDescriptionOut)
{
    (void)flavor;
    return read_text(allocator, textDescriptionData, size, mediaType, formatDescriptionOut);
}

OSStatus
CMTextFormatDescriptionCreateFromBigEndianTextDescriptionBlockBuffer(CFAllocatorRef allocator, CMBlockBufferRef textDescriptionBlockBuffer,
                                                                     CMTextDescriptionFlavor flavor, CMMediaType mediaType,
                                                                     CMTextFormatDescriptionRef *formatDescriptionOut)
{
    (void)flavor;
    return from_block(read_text, allocator, textDescriptionBlockBuffer, mediaType, formatDescriptionOut);
}

/* --- closed captions --- */

OSStatus
CMClosedCaptionFormatDescriptionCopyAsBigEndianClosedCaptionDescriptionBlockBuffer(CFAllocatorRef allocator,
    CMClosedCaptionFormatDescriptionRef closedCaptionFormatDescription, CMClosedCaptionDescriptionFlavor flavor, CMBlockBufferRef *blockBufferOut)
{
    (void)flavor;
    if (!closedCaptionFormatDescription || !blockBufferOut)
        return kCMFormatDescriptionBridgeError_InvalidParameter;
    *blockBufferOut = NULL;
    if (CMFormatDescriptionGetMediaType(closedCaptionFormatDescription) != kCMMediaType_ClosedCaption)
        return NotOurs;
    Out o = {0};
    end(&o, begin_entry(&o, CMFormatDescriptionGetMediaSubType(closedCaptionFormatDescription)));
    return give(allocator, &o, noErr, blockBufferOut);
}

static OSStatus
read_caption(CFAllocatorRef allocator, const uint8_t *data, size_t size, CMMediaType media, CMFormatDescriptionRef *out)
{
    if (!data || !out || size < Header)
        return kCMFormatDescriptionBridgeError_InvalidParameter;
    *out = NULL;
    if (get32(data) != size)
        return Bad;
    FourCharCode format = get32(data + 4);
    if (format != kCMClosedCaptionFormatType_CEA608 && format != kCMClosedCaptionFormatType_CEA708 && format != kCMClosedCaptionFormatType_ATSC)
        return kCMFormatDescriptionBridgeError_InvalidParameter;
    return CMFormatDescriptionCreate(allocator, media, format, NULL, out);
}

OSStatus
CMClosedCaptionFormatDescriptionCreateFromBigEndianClosedCaptionDescriptionData(CFAllocatorRef allocator, const uint8_t *closedCaptionDescriptionData, size_t size,
    CMClosedCaptionDescriptionFlavor flavor, CMClosedCaptionFormatDescriptionRef *formatDescriptionOut)
{
    (void)flavor;
    return read_caption(allocator, closedCaptionDescriptionData, size, kCMMediaType_ClosedCaption, formatDescriptionOut);
}

OSStatus
CMClosedCaptionFormatDescriptionCreateFromBigEndianClosedCaptionDescriptionBlockBuffer(CFAllocatorRef allocator, CMBlockBufferRef closedCaptionDescriptionBlockBuffer,
    CMClosedCaptionDescriptionFlavor flavor, CMClosedCaptionFormatDescriptionRef *formatDescriptionOut)
{
    (void)flavor;
    return from_block(read_caption, allocator, closedCaptionDescriptionBlockBuffer, kCMMediaType_ClosedCaption, formatDescriptionOut);
}

/* --- in the host's byte order, in place: the same both ways --- */

static void
turn(uint8_t *p, int bytes)
{
    for (int i = 0; i < bytes / 2; i++) {
        uint8_t b = p[i];
        p[i] = p[bytes - 1 - i];
        p[bytes - 1 - i] = b;
    }
}

static OSStatus
turn_header(uint8_t *data, size_t size)
{
    if (!data || size < Header)
        return kCMFormatDescriptionBridgeError_InvalidParameter;
    turn(data, 4);
    turn(data + 4, 4);
    turn(data + 14, 2);
    return noErr;
}

/* (the boxes after the fields stay as they are) */
static OSStatus
turn_text(uint8_t *data, size_t size, FourCharCode format)
{
    size_t count, at = Header;
    const struct Field *f = fields_of(format, &count);
    if (size < Header + fields_size(format))
        return kCMFormatDescriptionBridgeError_InvalidParameter;
    OSStatus e = turn_header(data, size);
    for (size_t i = 0; !e && i < count; at += (size_t)f[i++].bytes)
        turn(data + at, f[i].bytes);
    return e;
}

static OSStatus
turn_timecode(uint8_t *data, size_t size)
{
    if (size < TimeCodeSize)
        return kCMFormatDescriptionBridgeError_InvalidParameter;
    OSStatus e = turn_header(data, size);
    for (int at = 16; !e && at < 32; at += 4)
        turn(data + at, 4);
    return e;
}

OSStatus
CMSwapBigEndianTextDescriptionToHost(uint8_t *textDescriptionData, size_t textDescriptionSize)
{
    return !textDescriptionData || textDescriptionSize < Header ? kCMFormatDescriptionBridgeError_InvalidParameter
                                                                : turn_text(textDescriptionData, textDescriptionSize, get32(textDescriptionData + 4));
}

OSStatus
CMSwapHostEndianTextDescriptionToBig(uint8_t *textDescriptionData, size_t textDescriptionSize)
{
    return !textDescriptionData || textDescriptionSize < Header ? kCMFormatDescriptionBridgeError_InvalidParameter
                                                                : turn_text(textDescriptionData, textDescriptionSize, CFSwapInt32(get32(textDescriptionData + 4)));
}

OSStatus CMSwapBigEndianClosedCaptionDescriptionToHost(uint8_t *data, size_t size) { return turn_header(data, size); }
OSStatus CMSwapHostEndianClosedCaptionDescriptionToBig(uint8_t *data, size_t size) { return turn_header(data, size); }
OSStatus CMSwapBigEndianMetadataDescriptionToHost(uint8_t *data, size_t size) { return turn_header(data, size); }
OSStatus CMSwapHostEndianMetadataDescriptionToBig(uint8_t *data, size_t size) { return turn_header(data, size); }
OSStatus CMSwapBigEndianTimeCodeDescriptionToHost(uint8_t *data, size_t size) { return turn_timecode(data, size); }
OSStatus CMSwapHostEndianTimeCodeDescriptionToBig(uint8_t *data, size_t size) { return turn_timecode(data, size); }
