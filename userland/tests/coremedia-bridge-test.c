/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-coremedia-bridge-test: sample descriptions of timed metadata, time codes, text and closed
 * captions, as files have them, from format descriptions and back. Compared with macOS.
 */
#include <CoreMedia/CoreMedia.h>
#include <dlfcn.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef OSStatus (*From)(CFAllocatorRef, const uint8_t *, size_t, CFStringRef, CMFormatDescriptionRef *);
typedef OSStatus (*FromBlock)(CFAllocatorRef, CMBlockBufferRef, CFStringRef, CMFormatDescriptionRef *);
typedef OSStatus (*To)(CFAllocatorRef, CMFormatDescriptionRef, CFStringRef, CMBlockBufferRef *);
typedef OSStatus (*Swap)(uint8_t *, size_t);
/* (text's are asked for a kind of media too: the test's current one) */
static CMMediaType textMedia = kCMMediaType_Text;

static OSStatus
text_from(CFAllocatorRef a, const uint8_t *b, size_t n, CFStringRef flavor, CMFormatDescriptionRef *f)
{
    return CMTextFormatDescriptionCreateFromBigEndianTextDescriptionData(a, b, n, flavor, textMedia, f);
}

static OSStatus
text_from_block(CFAllocatorRef a, CMBlockBufferRef b, CFStringRef flavor, CMFormatDescriptionRef *f)
{
    return CMTextFormatDescriptionCreateFromBigEndianTextDescriptionBlockBuffer(a, b, flavor, textMedia, f);
}

static const struct Kind {
    const char *name;
    From from;
    FromBlock fromBlock;
    To to;
    Swap toHost, toBig;
} metadata = {"metadata", CMMetadataFormatDescriptionCreateFromBigEndianMetadataDescriptionData, CMMetadataFormatDescriptionCreateFromBigEndianMetadataDescriptionBlockBuffer,
              CMMetadataFormatDescriptionCopyAsBigEndianMetadataDescriptionBlockBuffer, CMSwapBigEndianMetadataDescriptionToHost, CMSwapHostEndianMetadataDescriptionToBig},
  timecode = {"time code", CMTimeCodeFormatDescriptionCreateFromBigEndianTimeCodeDescriptionData, CMTimeCodeFormatDescriptionCreateFromBigEndianTimeCodeDescriptionBlockBuffer,
              CMTimeCodeFormatDescriptionCopyAsBigEndianTimeCodeDescriptionBlockBuffer, CMSwapBigEndianTimeCodeDescriptionToHost, CMSwapHostEndianTimeCodeDescriptionToBig},
  text = {"text", text_from, text_from_block,
          CMTextFormatDescriptionCopyAsBigEndianTextDescriptionBlockBuffer, CMSwapBigEndianTextDescriptionToHost, CMSwapHostEndianTextDescriptionToBig},
  caption = {"caption", CMClosedCaptionFormatDescriptionCreateFromBigEndianClosedCaptionDescriptionData, CMClosedCaptionFormatDescriptionCreateFromBigEndianClosedCaptionDescriptionBlockBuffer,
             CMClosedCaptionFormatDescriptionCopyAsBigEndianClosedCaptionDescriptionBlockBuffer, CMSwapBigEndianClosedCaptionDescriptionToHost,
             CMSwapHostEndianClosedCaptionDescriptionToBig};

static int
by_name(const void *a, const void *b)
{
    return (int)CFStringCompare(*(CFStringRef const *)a, *(CFStringRef const *)b, kCFCompareNumerically);
}

static void
print(CFTypeRef v)
{
    char s[1024];
    if (!v) {
        printf("none");
    } else if (CFGetTypeID(v) == CFDictionaryGetTypeID()) {
        CFIndex n = CFDictionaryGetCount(v);
        const void **keys = malloc(sizeof(void *) * (size_t)(n + 1));
        CFDictionaryGetKeysAndValues(v, keys, NULL);
        qsort(keys, (size_t)n, sizeof *keys, by_name);
        printf("{");
        for (CFIndex i = 0; i < n; i++) {
            print(keys[i]);
            printf("=");
            print(CFDictionaryGetValue(v, keys[i]));
            printf(i + 1 < n ? ", " : "");
        }
        printf("}");
        free(keys);
    } else if (CFGetTypeID(v) == CFArrayGetTypeID()) {
        printf("[");
        for (CFIndex i = 0; i < CFArrayGetCount(v); i++) {
            print(CFArrayGetValueAtIndex(v, i));
            printf(" ");
        }
        printf("]");
    } else if (CFGetTypeID(v) == CFDataGetTypeID()) {
        printf("<");
        for (CFIndex i = 0; i < CFDataGetLength(v); i++)
            printf("%02x", CFDataGetBytePtr(v)[i]);
        printf(">");
    } else if (CFGetTypeID(v) == CFNumberGetTypeID()) {
        double d = 0;
        CFNumberGetValue(v, kCFNumberDoubleType, &d);
        printf("%.10g", d);
    } else if (CFGetTypeID(v) == CFStringGetTypeID() && CFStringGetCString(v, s, sizeof s, kCFStringEncodingUTF8)) {
        printf("%s", s);
    } else {
        printf("other");
    }
}

/* Not what Apple's keeps for itself: the description as the file has it. */
static void
print_extensions(CMFormatDescriptionRef f)
{
    CFDictionaryRef e = CMFormatDescriptionGetExtensions(f);
    if (!e || !CFDictionaryGetCount(e)) {
        printf("none");
        return;
    }
    CFMutableDictionaryRef copy = CFDictionaryCreateMutableCopy(NULL, 0, e);
    CFTypeRef verbatim = CFDictionaryGetValue(copy, CFSTR("VerbatimSampleDescription")), iso = CFDictionaryGetValue(copy, CFSTR("VerbatimISOSampleEntry"));
    printf("(as stored %d, as stored in ISO files %d) ", verbatim != NULL, iso != NULL);
    CFDictionaryRemoveValue(copy, CFSTR("VerbatimSampleDescription"));
    CFDictionaryRemoveValue(copy, CFSTR("VerbatimISOSampleEntry"));
    print(copy);
    CFRelease(copy);
}

static void
four(uint32_t c)
{
    printf("%c%c%c%c", c >> 24, c >> 16, c >> 8, c);
}

static void
hex(const uint8_t *b, size_t n)
{
    for (size_t i = 0; i < n; i++)
        printf("%02x", b[i]);
}

static void
back(const struct Kind *k, const uint8_t *bytes, size_t size, const char *what)
{
    CMFormatDescriptionRef f = NULL;
    OSStatus s = k->from(NULL, bytes, size, NULL, &f);
    printf("  %s: %d", what, (int)s);
    if (f) {
        printf(" ");
        four(CMFormatDescriptionGetMediaType(f));
        printf("/");
        four(CMFormatDescriptionGetMediaSubType(f));
        printf(" ");
        print_extensions(f);
        if (k == &timecode)
            printf(" flags %u, %d frames, each %lld/%d", CMTimeCodeFormatDescriptionGetTimeCodeFlags(f), CMTimeCodeFormatDescriptionGetFrameQuanta(f),
                   CMTimeCodeFormatDescriptionGetFrameDuration(f).value, CMTimeCodeFormatDescriptionGetFrameDuration(f).timescale);
        CMBlockBufferRef again = NULL;
        s = k->to(NULL, f, NULL, &again);
        char *p = NULL;
        size_t n = 0;
        if (again)
            CMBlockBufferGetDataPointer(again, 0, NULL, &n, &p);
        printf("; again %d %s", (int)s, n == size && !memcmp(p, bytes, n) ? "the same" : "");
        if (n && (n != size || memcmp(p, bytes, n)))
            hex((uint8_t *)p, n);
        if (again)
            CFRelease(again);
        CFRelease(f);
    }
    printf("\n");
}

static void
there(const struct Kind *k, CMFormatDescriptionRef f, const char *what)
{
    static const char *flavors[] = {NULL, "ISOFamily", "3GPFamily", "QuickTimeMovie"};
    printf("%s, %s%s\n", k->name, what, f ? "" : ": not made");
    if (!f)
        return;
    textMedia = CMFormatDescriptionGetMediaType(f);
    for (int i = 0; i < 4; i++) {
        CFStringRef flavor = flavors[i] ? CFStringCreateWithCString(NULL, flavors[i], kCFStringEncodingUTF8) : NULL;
        CMBlockBufferRef b = NULL;
        OSStatus s = k->to(NULL, f, flavor, &b);
        size_t n = 0;
        char *p = NULL;
        if (b)
            CMBlockBufferGetDataPointer(b, 0, NULL, &n, &p);
        printf("  as %s: %d %zu ", flavors[i] ? flavors[i] : "any", (int)s, n);
        hex((uint8_t *)p, n);
        printf("\n");
        if (b) {
            CMFormatDescriptionRef r = NULL;
            s = k->fromBlock(NULL, b, flavor, &r);
            /* (six keys read back aren't equal on macOS, where one of each kind is) */
            bool six = !strcmp(what, "six");
            printf("  back from a block: %d %s\n", (int)s, six ? "" : r && CMFormatDescriptionEqual(r, f) ? "equal" : "different");
            if (r)
                CFRelease(r);
            if (!i) {
                uint8_t *copy = malloc(n + 4);
                memcpy(copy, p, n);
                back(k, copy, n, "back");
                copy[14] = 0, copy[15] = 1;
                back(k, copy, n, "with a reference");
                s = k->toHost(copy, n);
                printf("  in the host's order: %d ", (int)s);
                hex(copy, n);
                s = k->toBig(copy, n);
                copy[14] = copy[15] = 0xff;
                printf("\n  and back: %d %s\n", (int)s, memcmp(copy, p, n) ? "different" : "the same");
                back(k, copy, n - 1, "one short");
                back(k, copy, 15, "fifteen bytes");
                back(k, copy, 8, "eight bytes");
                copy[3]++;
                back(k, copy, n, "says one more");
                copy[3] -= 2;
                back(k, copy, n, "says one less");
                free(copy);
            }
            CFRelease(b);
        }
        if (flavor)
            CFRelease(flavor);
    }
}

static CFDictionaryRef
dictionary(int n, const void **pairs)
{
    CFMutableDictionaryRef d = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    for (int i = 0; i < n; i++)
        CFDictionarySetValue(d, pairs[2 * i], pairs[2 * i + 1]);
    return d;
}
#define D(...) dictionary((int)(sizeof((const void *[]){__VA_ARGS__}) / sizeof(void *) / 2), (const void *[]){__VA_ARGS__})

static CFNumberRef
N(int v)
{
    return CFNumberCreate(NULL, kCFNumberIntType, &v);
}

int
main(void)
{
    Dl_info where;
    if (dladdr(CMTimeMake, &where))
        printf("%s\n", where.dli_fname);
    CMFormatDescriptionRef f = NULL;

    /* metadata */
#define IDENTIFIER kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier
#define TYPE kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType
    CFStringRef own = CFSTR("org.finch.colour");
    const void *conform[] = {kCMMetadataBaseDataType_UTF8};
    CMMetadataDataTypeRegistryRegisterDataType(own, CFSTR("A colour"), CFArrayCreate(NULL, conform, 1, &kCFTypeArrayCallBacks));
    CFDataRef setup = CFDataCreate(NULL, (const UInt8 *)"set up", 6);
    CFDictionaryRef one = D(IDENTIFIER, CFSTR("mdta/org.finch.one"), TYPE, kCMMetadataBaseDataType_UTF8);
    CFDictionaryRef french = D(IDENTIFIER, CFSTR("mdta/org.finch.two"), TYPE, kCMMetadataBaseDataType_SInt32,
                               kCMMetadataFormatDescriptionMetadataSpecificationKey_ExtendedLanguageTag, CFSTR("fr-CA"));
    CFDictionaryRef colour = D(IDENTIFIER, CFSTR("mdta/org.finch.three"), TYPE, own);
    CFDictionaryRef prepared = D(IDENTIFIER, CFSTR("mdta/org.finch.four"), TYPE, kCMMetadataBaseDataType_RawData,
                                 kCMMetadataFormatDescriptionMetadataSpecificationKey_SetupData, setup);
    CFDictionaryRef structural = D(IDENTIFIER, CFSTR("mdta/org.finch.five"), TYPE, kCMMetadataBaseDataType_RawData,
                                   kCMMetadataFormatDescriptionMetadataSpecificationKey_StructuralDependency,
                                   D(kCMMetadataFormatDescription_StructuralDependencyKey_DependencyIsInvalidFlag, kCFBooleanTrue));
    CFDictionaryRef all = D(IDENTIFIER, CFSTR("mdta/org.finch.six"), TYPE, own, kCMMetadataFormatDescriptionMetadataSpecificationKey_SetupData, setup,
                            kCMMetadataFormatDescriptionMetadataSpecificationKey_ExtendedLanguageTag, CFSTR("de"),
                            kCMMetadataFormatDescriptionMetadataSpecificationKey_StructuralDependency,
                            D(kCMMetadataFormatDescription_StructuralDependencyKey_DependencyIsInvalidFlag, kCFBooleanFalse));
    CFDictionaryRef specifications[] = {one, french, colour, prepared, structural, all};
    const char *names[] = {"text", "a number in French", "a type of its own", "set up", "a dependency", "everything"};
    CFArrayRef many = CFArrayCreate(NULL, (const void **)specifications, 6, &kCFTypeArrayCallBacks);
    printf("six: %d\n", (int)CMMetadataFormatDescriptionCreateWithMetadataSpecifications(NULL, kCMMetadataFormatType_Boxed, many, &f));
    there(&metadata, f, "six");
    for (int i = 0; i < 6; i++) {
        CFArrayRef a = CFArrayCreate(NULL, (const void **)&specifications[i], 1, &kCFTypeArrayCallBacks);
        OSStatus s = CMMetadataFormatDescriptionCreateWithMetadataSpecifications(NULL, kCMMetadataFormatType_Boxed, a, &f);
        if (s)
            printf("%s: %d\n", names[i], (int)s);
        else
            there(&metadata, f, names[i]);
    }
    f = NULL;
    CMMetadataFormatDescriptionCreateWithKeys(NULL, kCMMetadataFormatType_Boxed, CFArrayCreate(NULL, NULL, 0, &kCFTypeArrayCallBacks), &f);
    there(&metadata, f, "no keys");
    f = NULL;
    CMMetadataFormatDescriptionCreateWithKeys(NULL, kCMMetadataFormatType_ICY, NULL, &f);
    there(&metadata, f, "ICY");
    f = NULL;
    CMMetadataFormatDescriptionCreateWithKeys(NULL, kCMMetadataFormatType_EMSG, NULL, &f);
    there(&metadata, f, "EMSG");

    /* time codes */
    static const CMTimeCodeFormatType codes[] = {kCMTimeCodeFormatType_TimeCode32, kCMTimeCodeFormatType_TimeCode64, kCMTimeCodeFormatType_Counter32, kCMTimeCodeFormatType_Counter64};
    CFDictionaryRef source = D(kCMTimeCodeFormatDescriptionExtension_SourceReferenceName,
                               D(kCMTimeCodeFormatDescriptionKey_Value, CFSTR("Reel 1"), kCMTimeCodeFormatDescriptionKey_LangCode, N(0)));
    for (int i = 0; i < 4; i++) {
        CMTimeCodeFormatDescriptionCreate(NULL, codes[i], CMTimeMake(1001, 30000), 30, i ? kCMTimeCodeFlag_24HourMax : kCMTimeCodeFlag_DropFrame | kCMTimeCodeFlag_24HourMax,
                                          i == 1 ? NULL : source, &f);
        there(&timecode, f, "made");
    }

    /* text */
#define COLOUR(r, g, b, a) D(kCMTextFormatDescriptionColor_Red, N(r), kCMTextFormatDescriptionColor_Green, N(g), kCMTextFormatDescriptionColor_Blue, N(b), kCMTextFormatDescriptionColor_Alpha, N(a))
#define RECT(t, l, b, r) D(kCMTextFormatDescriptionRect_Top, N(t), kCMTextFormatDescriptionRect_Left, N(l), kCMTextFormatDescriptionRect_Bottom, N(b), kCMTextFormatDescriptionRect_Right, N(r))
    CFDictionaryRef quick = D(kCMTextFormatDescriptionExtension_DisplayFlags, N(0x2004), kCMTextFormatDescriptionExtension_TextJustification, N(1),
        kCMTextFormatDescriptionExtension_BackgroundColor, D(kCMTextFormatDescriptionColor_Red, N(1000), kCMTextFormatDescriptionColor_Green, N(2000), kCMTextFormatDescriptionColor_Blue, N(-3)),
        kCMTextFormatDescriptionExtension_DefaultTextBox, RECT(1, 2, 30, 400),
        kCMTextFormatDescriptionExtension_DefaultStyle, D(kCMTextFormatDescriptionStyle_StartChar, N(0), kCMTextFormatDescriptionStyle_Height, N(14),
            kCMTextFormatDescriptionStyle_Ascent, N(11), kCMTextFormatDescriptionStyle_Font, N(3), kCMTextFormatDescriptionStyle_FontFace, N(1), kCMTextFormatDescriptionStyle_FontSize, N(12),
            kCMTextFormatDescriptionStyle_ForegroundColor, D(kCMTextFormatDescriptionColor_Red, N(5), kCMTextFormatDescriptionColor_Green, N(6), kCMTextFormatDescriptionColor_Blue, N(7))),
        kCMTextFormatDescriptionExtension_DefaultFontName, CFSTR("Geneva"));
    OSStatus s = CMFormatDescriptionCreate(NULL, kCMMediaType_Text, kCMTextFormatType_QTText, quick, &f);
    printf("QuickTime's text: %d\n", (int)s);
    there(&text, f, "QuickTime's");
    CFDictionaryRef mobile = D(kCMTextFormatDescriptionExtension_DisplayFlags, N(0x40000), kCMTextFormatDescriptionExtension_HorizontalJustification, N(1),
        kCMTextFormatDescriptionExtension_VerticalJustification, N(-1), kCMTextFormatDescriptionExtension_BackgroundColor, COLOUR(1, 2, 3, 4),
        kCMTextFormatDescriptionExtension_DefaultTextBox, RECT(1, 2, 30, 400),
        kCMTextFormatDescriptionExtension_DefaultStyle, D(kCMTextFormatDescriptionStyle_StartChar, N(0), kCMTextFormatDescriptionStyle_EndChar, N(0),
            kCMTextFormatDescriptionStyle_Font, N(1), kCMTextFormatDescriptionStyle_FontFace, N(2), kCMTextFormatDescriptionStyle_FontSize, N(18),
            kCMTextFormatDescriptionStyle_ForegroundColor, COLOUR(-1, -1, -1, -1)),
        kCMTextFormatDescriptionExtension_FontTable, D(CFSTR("1"), CFSTR("Sans-Serif"), CFSTR("2"), CFSTR("Hélvetica")));
    s = CMFormatDescriptionCreate(NULL, kCMMediaType_Text, kCMTextFormatType_3GText, mobile, &f);
    printf("mobile text: %d\n", (int)s);
    there(&text, f, "mobile");
    f = NULL;
    CMFormatDescriptionCreate(NULL, kCMMediaType_Subtitle, kCMTextFormatType_3GText, mobile, &f);
    there(&text, f, "a mobile subtitle");
    f = NULL;
    CMFormatDescriptionCreate(NULL, kCMMediaType_Text, kCMTextFormatType_3GText, NULL, &f);
    there(&text, f, "mobile, nothing said");
    f = NULL;
    CMFormatDescriptionCreate(NULL, kCMMediaType_Text, kCMTextFormatType_QTText, NULL, &f);
    there(&text, f, "QuickTime's, nothing said");
    f = NULL;
    CMFormatDescriptionCreate(NULL, kCMMediaType_Subtitle, 'wvtt', NULL, &f);
    there(&text, f, "WebVTT");
    /* (boxes after the entry, and kinds of text that aren't known) */
#define ENTRY(size, type) "\0\0\0" size type "\0\0\0\0\0\0\0\1"
    static const struct { const char *name, *data; size_t size; } entries[] = {
        {"WebVTT's header", ENTRY("\x2f", "wvtt") "\0\0\0\x0evttCWEBVTT" "\0\0\0\x09vlabx" "\0\0\0\x08zzzz", 47},
        {"two headers", ENTRY("\x22", "wvtt") "\0\0\0\x09vttCa" "\0\0\0\x09vttCb", 34},
        {"a box too long", ENTRY("\x21", "wvtt") "\0\0\0\x09vttCa" "\0\0\0\x40zzzz", 33},
        {"not a box", ENTRY("\x12", "wvtt") "ab", 18},
        {"another kind", ENTRY("\x19", "sbtt") "\0\0\0\x09vttCa", 25},
    };
    for (size_t i = 0; i < sizeof entries / sizeof *entries; i++) {
        f = NULL;
        s = CMTextFormatDescriptionCreateFromBigEndianTextDescriptionData(NULL, (const uint8_t *)entries[i].data, entries[i].size, NULL, kCMMediaType_Text, &f);
        printf("%s: %d ", entries[i].name, (int)s);
        if (f)
            print_extensions(f);
        printf("\n");
        if (f)
            CFRelease(f);
    }
    f = NULL;
    CMFormatDescriptionCreate(NULL, kCMMediaType_Text, 'wvtt', D(CFSTR("SampleDescriptionExtensionAtoms"),
        D(CFSTR("vttC"), CFDataCreate(NULL, (const UInt8 *)"WEBVTT", 6))), &f);
    there(&text, f, "WebVTT with its header");
    f = NULL;
    CMFormatDescriptionCreate(NULL, kCMMediaType_Text, 'zzzz', NULL, &f);
    there(&text, f, "unknown text");

    /* captions */
    static const FourCharCode captions[] = {kCMClosedCaptionFormatType_CEA608, kCMClosedCaptionFormatType_CEA708, kCMClosedCaptionFormatType_ATSC, 'zzzz'};
    for (int i = 0; i < 4; i++) {
        f = NULL;
    CMFormatDescriptionCreate(NULL, kCMMediaType_ClosedCaption, captions[i], NULL, &f);
        there(&caption, f, "made");
    }

    /* one in another's place */
    there(&text, f, "a caption");
    there(&metadata, f, "a caption");
    there(&timecode, f, "a caption");
    return 0;
}
