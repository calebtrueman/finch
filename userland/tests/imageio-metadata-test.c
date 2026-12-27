/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Metadata: the CGImageMetadata API, XMP packets, the tags and property
 * dictionaries that EXIF, XMP and IPTC become, writing them in each format,
 * and CGImageDestinationCopyImageSource. Run it with macOS's ImageIO and with
 * Finch's and compare. The files are made here; "written, read by macOS" and
 * "macOS's" lines cross the two implementations.
 *
 * Tags are printed sorted: macOS keeps them in hash order.
 */
#include "imageio-dump.h"

#define S(s) CFSTR(s)

static CFComparisonResult
compare_tags(const void *a, const void *b, void *context)
{
    (void)context;
    CFStringRef s[4] = {CGImageMetadataTagCopyPrefix((CGImageMetadataTagRef)a), CGImageMetadataTagCopyPrefix((CGImageMetadataTagRef)b),
                        CGImageMetadataTagCopyName((CGImageMetadataTagRef)a), CGImageMetadataTagCopyName((CGImageMetadataTagRef)b)};
    CFComparisonResult r = CFStringCompare(s[0], s[1], 0);
    if (r == kCFCompareEqualTo)
        r = CFStringCompare(s[2], s[3], 0);
    for (int i = 0; i < 4; i++)
        CFRelease(s[i]);
    return r;
}

static void
print_tags(const char *name, CGImageMetadataRef m)
{
    if (!m) {
        printf("%s: no metadata\n", name);
        return;
    }
    CFArrayRef tags = CGImageMetadataCopyTags(m);
    CFIndex n = tags ? CFArrayGetCount(tags) : 0;
    printf("%s: %ld tags\n", name, (long)n);
    if (!n)
        return;
    CFMutableArrayRef sorted = CFArrayCreateMutableCopy(NULL, 0, tags);
    CFArraySortValues(sorted, CFRangeMake(0, n), compare_tags, NULL);
    for (CFIndex i = 0; i < n; i++) {
        printf("  ");
        print_tag((CGImageMetadataTagRef)CFArrayGetValueAtIndex(sorted, i));
        printf("\n");
    }
    CFRelease(sorted);
    CFRelease(tags);
}

static void
line(const char *name, CFTypeRef v)
{
    printf("%s: ", name);
    print_value(v);
    printf("\n");
}

/* ---- the API ----------------------------------------------------------------- */

static void
set(CGMutableImageMetadataRef m, CFStringRef path, CFTypeRef v)
{
    bool ok = CGImageMetadataSetValueWithPath(m, NULL, path, v);
    print_string(path);
    printf(" set %d\n", ok);
}

static CGMutableImageMetadataRef
sample(void)
{
    CGMutableImageMetadataRef m = CGImageMetadataCreateMutable();
    set(m, S("dc:title[x-default]"), S("Title"));
    set(m, S("dc:title[fr]"), S("Titre"));
    set(m, S("dc:creator[0]"), S("Ann"));
    set(m, S("dc:creator[1]"), S("Bo"));
    set(m, S("dc:creator[3]"), S("gap"));
    set(m, S("xmp:Rating"), whole(4));
    set(m, S("photoshop:City"), S("Troms\u00f8 <&\">"));
    set(m, S("exif:Flash.exif:Fired"), kCFBooleanTrue);
    set(m, S("exif:Flash.Mode"), S("3"));
    set(m, S("exif:ISOSpeedRatings"), list(S("100"), S("200"), NULL));
    set(m, S("tiff:Make"), S("Maker"));
    return m;
}

static void
test_paths(void)
{
    CGMutableImageMetadataRef m = sample();
    print_tags("sample", m);
    static const char *const paths[] = {
        "dc:title", "dc:title[fr]", "dc:title[FR]", "dc:title[de]", "dc:title[fr]?xml:lang", "dc:creator", "dc:creator[1]", "dc:creator[2]",
        "exif:Flash", "exif:Flash.Fired", "exif:Flash.exif:Mode", "exif:Flash.dc:Mode", "exif:Flash.None", "tiff:Make", "tiff:Make.x",
        "tiff:Make[0]", "Make", "tiff:", ":Make", "", "nope:Make", "exif:ISOSpeedRatings[1]", "dc:creator[", "dc:creator[1]x",
    };
    for (size_t i = 0; i < sizeof paths / sizeof *paths; i++) {
        CFStringRef path = CFStringCreateWithCString(NULL, paths[i], kCFStringEncodingUTF8);
        CGImageMetadataTagRef t = CGImageMetadataCopyTagWithPath(m, NULL, path);
        CFStringRef s = CGImageMetadataCopyStringValueWithPath(m, NULL, path);
        printf("%s -> ", paths[i]);
        if (t)
            print_tag(t);
        else
            printf("none");
        printf(", ");
        print_value(s);
        printf("\n");
    }
    CGImageMetadataTagRef flash = CGImageMetadataCopyTagWithPath(m, NULL, S("exif:Flash"));
    line("below a parent", CGImageMetadataCopyStringValueWithPath(m, flash, S("Mode")));

    static const char *const bad[] = {"", "dc", "dc:", "dc:a b", "dc:9a", "nope:x", "dc:x[*]", "tiff:Make.x", "dc:creator[x]"};
    for (size_t i = 0; i < sizeof bad / sizeof *bad; i++) {
        CFStringRef path = CFStringCreateWithCString(NULL, bad[i], kCFStringEncodingUTF8);
        set(m, path, S("v"));
    }
    printf("remove: %d", CGImageMetadataRemoveTagWithPath(m, NULL, S("xmp:Rating")));
    printf(" %d", CGImageMetadataRemoveTagWithPath(m, NULL, S("xmp:Rating")));
    printf(" %d\n", CGImageMetadataRemoveTagWithPath(m, NULL, S("none:Rating")));
    print_tags("after", m);
    CGMutableImageMetadataRef copy = CGImageMetadataCreateMutableCopy(m);
    CGImageMetadataSetValueWithPath(copy, NULL, S("dc:creator[0]"), S("Cy"));
    line("the original", CGImageMetadataCopyStringValueWithPath(m, NULL, S("dc:creator[0]")));
    line("the copy", CGImageMetadataCopyStringValueWithPath(copy, NULL, S("dc:creator[0]")));

    __block CFMutableArrayRef seen = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    CFDictionaryRef deep = dict(kCGImageMetadataEnumerateRecursively, kCFBooleanTrue, NULL);
    for (int pass = 0; pass < 3; pass++) {
        CFArrayRemoveAllValues(seen);
        CGImageMetadataEnumerateTagsUsingBlock(m, pass == 2 ? S("dc:creator") : NULL, pass ? deep : NULL,
                                               ^bool(CFStringRef path, CGImageMetadataTagRef tag) {
                                                   (void)tag;
                                                   CFArrayAppendValue(seen, path);
                                                   return true;
                                               });
        CFArraySortValues(seen, CFRangeMake(0, CFArrayGetCount(seen)), compare_keys, NULL);
        line(pass == 0 ? "enumerated" : pass == 1 ? "recursively" : "from dc:creator", seen);
    }
}

static void
test_tags(void)
{
    struct {
        const char *name;
        CGImageMetadataType type;
        CFTypeRef value;
    } t[] = {
        {"string", kCGImageMetadataTypeDefault, S("v")},
        {"number", kCGImageMetadataTypeDefault, real(2.5)},
        {"boolean", kCGImageMetadataTypeString, kCFBooleanFalse},
        {"array", kCGImageMetadataTypeDefault, list(S("a"), S("b"), NULL)},
        {"bag", kCGImageMetadataTypeArrayUnordered, list(S("a"), NULL)},
        {"structure", kCGImageMetadataTypeDefault, dict(S("k"), S("v"), NULL)},
        {"invalid", kCGImageMetadataTypeInvalid, S("v")},
    };
    for (size_t i = 0; i < sizeof t / sizeof *t; i++) {
        CFStringRef name = CFStringCreateWithCString(NULL, t[i].name, kCFStringEncodingUTF8);
        CGImageMetadataTagRef tag = CGImageMetadataTagCreate(kCGImageMetadataNamespaceXMPBasic, kCGImageMetadataPrefixXMPBasic, name,
                                                             t[i].type, t[i].value);
        printf("tag ");
        if (tag)
            print_tag(tag);
        else
            printf("%s: none", t[i].name);
        printf("\n");
    }
    CGMutableImageMetadataRef m = CGImageMetadataCreateMutable();
    struct {
        CFStringRef uri, prefix;
    } r[] = {{S("http://x/"), S("xx")}, {S("http://x/"), S("xx")}, {S("http://x/"), S("yy")}, {S("http://y/"), S("yy")}};
    for (size_t i = 0; i < sizeof r / sizeof *r; i++) {
        CFErrorRef e = NULL;
        bool ok = CGImageMetadataRegisterNamespaceForPrefix(m, r[i].uri, r[i].prefix, &e);
        printf("register %zu: %d", i, ok);
        if (e) {
            printf(" ");
            print_value(CFErrorGetDomain(e));
            printf(" %ld ", (long)CFErrorGetCode(e));
            print_value(CFErrorCopyUserInfo(e));
        }
        printf("\n");
    }
    set(m, S("xx:A"), S("1"));
    set(m, S("zz:A"), S("1"));
    print_tags("registered", m);

    m = CGImageMetadataCreateMutable();
    printf("image property set: %d", CGImageMetadataSetValueMatchingImageProperty(m, kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFModel, S("Mo")));
    printf(" %d", CGImageMetadataSetValueMatchingImageProperty(m, kCGImagePropertyExifDictionary, kCGImagePropertyExifExposureTime, S("1/50")));
    printf(" %d\n", CGImageMetadataSetValueMatchingImageProperty(m, kCGImagePropertyTIFFDictionary, S("Nothing"), S("x")));
    CGImageMetadataTagRef tag = CGImageMetadataCopyTagMatchingImageProperty(m, kCGImagePropertyExifDictionary, kCGImagePropertyExifExposureTime);
    if (tag)
        print_tag(tag);
    printf("\n");
}

/* ---- XMP --------------------------------------------------------------------- */

/* macOS looks for the first of these with its double quotes */
#define RDF "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf='http://www.w3.org/1999/02/22-rdf-syntax-ns#'>"
#define END "</rdf:RDF></x:xmpmeta>"
#define XMLNS                                                                                                                \
    " xmlns:dc='http://purl.org/dc/elements/1.1/' xmlns:xmp='http://ns.adobe.com/xap/1.0/' xmlns:q='http://example.com/q/'" \
    " xmlns:exif='http://ns.adobe.com/exif/1.0/' xmlns:photoshop='http://ns.adobe.com/photoshop/1.0/'"

static void
test_xmp(void)
{
    static const char *const packets[][2] = {
        {"attributes", RDF "<rdf:Description rdf:about='' " XMLNS " xmp:Rating='3' q:Own='&lt;x&gt; &#233;'/>" END},
        {"elements", RDF "<rdf:Description rdf:about=''" XMLNS "><xmp:Label>L</xmp:Label><q:Empty/><dc:subject><rdf:Bag><rdf:li>a</rdf:li>"
                         "<rdf:li>b</rdf:li></rdf:Bag></dc:subject></rdf:Description>" END},
        {"alternatives", RDF "<rdf:Description rdf:about=''" XMLNS "><dc:title><rdf:Alt><rdf:li xml:lang='x-default'>T</rdf:li></rdf:Alt>"
                             "</dc:title><dc:description>plain</dc:description></rdf:Description>" END},
        {"structures", RDF "<rdf:Description rdf:about=''" XMLNS "><q:A rdf:parseType='Resource'><q:B>1</q:B><q:C>2</q:C></q:A>"
                           "<q:D><rdf:Description q:E='5'/></q:D><q:F q:G='7'/></rdf:Description>" END},
        {"two descriptions", RDF "<rdf:Description rdf:about=''" XMLNS " xmp:Rating='1'/><rdf:Description rdf:about=''" XMLNS " xmp:Label='z'/>" END},
        {"creator as text", RDF "<rdf:Description rdf:about=''" XMLNS " dc:creator='One'/>" END},
        {"nothing", RDF END},
        {"mismatched", RDF "<rdf:Description rdf:about=''" XMLNS "><xmp:Rating>3</xmp:Label></rdf:Description>" END},
        {"not XML", "hello"},
        {"an unknown prefix", RDF "<rdf:Description rdf:about='' zz:A='3'/>" END},
    };
    for (size_t i = 0; i < sizeof packets / sizeof *packets; i++) {
        CFDataRef d = CFDataCreate(NULL, (const UInt8 *)packets[i][1], (CFIndex)strlen(packets[i][1]));
        print_tags(packets[i][0], CGImageMetadataCreateFromXMPData(d));
    }
    CGMutableImageMetadataRef m = sample();
    CGImageMetadataRemoveTagWithPath(m, NULL, S("dc:title"));  /* macOS reads each language as the first */
    CFDataRef d = CGImageMetadataCreateXMPData(m, NULL);
    printf("serialized: %d\n", d != NULL);
    print_tags("read back", d ? CGImageMetadataCreateFromXMPData(d) : NULL);
    line("of nothing", CGImageMetadataCreateXMPData(CGImageMetadataCreateMutable(), NULL));
}

/* ---- files ------------------------------------------------------------------- */

static CGImageRef
image(void)
{
    uint8_t px[8 * 8 * 4];
    for (int i = 0; i < 64; i++)
        px[4 * i] = px[4 * i + 1] = px[4 * i + 2] = (uint8_t)(i * 4), px[4 * i + 3] = 255;
    CFDataRef d = CFDataCreate(NULL, px, sizeof px);
    CGDataProviderRef p = CGDataProviderCreateWithCFData(d);
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    return CGImageCreate(8, 8, 8, 32, 32, cs, kCGImageAlphaNoneSkipLast, p, NULL, false, kCGRenderingIntentDefault);
}

static CFDataRef
encoded(CFStringRef type, CFDictionaryRef props, CGImageMetadataRef m)
{
    CFMutableDataRef d = CFDataCreateMutable(NULL, 0);
    CGImageDestinationRef dst = CGImageDestinationCreateWithData(d, type, 1, NULL);
    if (m)
        CGImageDestinationAddImageAndMetadata(dst, image(), m, props);
    else
        CGImageDestinationAddImage(dst, image(), props);
    if (!CGImageDestinationFinalize(dst))
        printf("not written\n");
    CFRelease(dst);
    return d;
}

/* Only what is metadata: how the pixels are stored is imageio-test's. */
static void
print_file(const char *name, CFDataRef d, bool tags)
{
    CGImageSourceRef src = CGImageSourceCreateWithData(d, NULL);
    CFDictionaryRef p = CGImageSourceCopyPropertiesAtIndex(src, 0, NULL);
    const CFStringRef keys[] = {
        kCGImagePropertyOrientation, kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight, kCGImagePropertyTIFFDictionary,
        kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary, kCGImagePropertyExifAuxDictionary,
    };
    for (size_t i = 0; i < sizeof keys / sizeof *keys; i++) {
        CFTypeRef v = p ? CFDictionaryGetValue(p, keys[i]) : NULL;
        if (!v)
            continue;
        printf("%s ", name);
        print_string(keys[i]);
        printf(" ");
        print_value(v);
        printf("\n");
    }
    if (tags)
        print_tags(name, CGImageSourceCopyMetadataAtIndex(src, 0, NULL));
}

static CFDictionaryRef
properties(void)
{
    return dict(
        kCGImagePropertyOrientation, whole(6), kCGImagePropertyDPIWidth, whole(144), kCGImagePropertyDPIHeight, whole(144),
        kCGImagePropertyTIFFDictionary,
        dict(kCGImagePropertyTIFFMake, S("Mk"), kCGImagePropertyTIFFModel, S("Mo"), kCGImagePropertyTIFFSoftware, S("Sw"),
             kCGImagePropertyTIFFDateTime, S("2020:01:02 03:04:05"), kCGImagePropertyTIFFArtist, S("Art"), kCGImagePropertyTIFFCopyright,
             S("Copy"), kCGImagePropertyTIFFImageDescription, S("D\u00e9sc"), NULL),
        kCGImagePropertyExifDictionary,
        dict(kCGImagePropertyExifExposureTime, real(0.008), kCGImagePropertyExifFNumber, real(2.8), kCGImagePropertyExifISOSpeedRatings,
             list(whole(200), NULL), kCGImagePropertyExifDateTimeOriginal, S("2019:12:31 23:59:58"), kCGImagePropertyExifSubsecTimeOriginal,
             S("12"), kCGImagePropertyExifUserComment, S("Hello"), kCGImagePropertyExifFlash, whole(25), kCGImagePropertyExifLensModel,
             S("Lens"), kCGImagePropertyExifExposureBiasValue, real(-0.33333), kCGImagePropertyExifSubjectArea,
             list(whole(1), whole(2), whole(3), whole(4), NULL), NULL),
        kCGImagePropertyGPSDictionary,
        dict(kCGImagePropertyGPSLatitude, real(59.91273), kCGImagePropertyGPSLatitudeRef, S("N"), kCGImagePropertyGPSLongitude, real(10.74609),
             kCGImagePropertyGPSLongitudeRef, S("W"), kCGImagePropertyGPSAltitude, real(23.5), NULL),
        kCGImagePropertyIPTCDictionary,
        dict(kCGImagePropertyIPTCObjectName, S("Obj"), kCGImagePropertyIPTCKeywords, list(S("k1"), S("k2"), NULL),
             kCGImagePropertyIPTCCaptionAbstract, S("Cap\u00e9"), kCGImagePropertyIPTCByline, list(S("By"), NULL), kCGImagePropertyIPTCCity,
             S("Oslo"), NULL),
        NULL);
}

static CGMutableImageMetadataRef
tags(void)
{
    CGMutableImageMetadataRef m = CGImageMetadataCreateMutable();
    CGImageMetadataSetValueWithPath(m, NULL, S("dc:title"), S("XT"));
    CGImageMetadataSetValueWithPath(m, NULL, S("dc:creator[0]"), S("XC1"));
    CGImageMetadataSetValueWithPath(m, NULL, S("dc:creator[1]"), S("XC2"));
    CGImageMetadataSetValueWithPath(m, NULL, S("tiff:Make"), S("XMk"));
    CGImageMetadataSetValueWithPath(m, NULL, S("exif:ExposureTime"), S("1/60"));
    CGImageMetadataSetValueWithPath(m, NULL, S("photoshop:City"), S("Bergen"));
    CGImageMetadataSetValueWithPath(m, NULL, S("xmp:Rating"), whole(4));
    CGImageMetadataSetValueWithPath(m, NULL, S("exif:GPSLatitude"), S("59,54.7638N"));
    CGImageMetadataSetValueWithPath(m, NULL, S("exif:GPSLongitude"), S("10,44.7654W"));
    CGImageMetadataSetValueWithPath(m, NULL, S("exif:Flash.exif:Fired"), S("True"));
    return m;
}

static const struct {
    const char *name;
    CFStringRef type;
    bool tags;  /* macOS adds or renames some in the others */
} formats[] = {
    {"jpeg", CFSTR("public.jpeg"), true},
    {"tiff", CFSTR("public.tiff"), true},
    {"png", CFSTR("public.png"), false},
    {"gif", CFSTR("com.compuserve.gif"), false},
};

static CFDataRef
make(int format, int what)
{
    if (format == 3)  /* its XMP has no EXIF to come from; macOS keeps other spellings there */
        return what ? encoded(formats[3].type, NULL, tags())
                    : encoded(formats[3].type, dict(kCGImagePropertyIPTCDictionary, CFDictionaryGetValue(properties(), kCGImagePropertyIPTCDictionary),
                                                    kCGImagePropertyTIFFDictionary, dict(kCGImagePropertyTIFFMake, S("Mk"), NULL), NULL), NULL);
    return encoded(formats[format].type, what == 1 ? NULL : properties(), what ? tags() : NULL);
}

static void
test_writing(const char *dir)
{
    static const char *const whats[] = {"properties", "tags", "both"};
    for (int f = 0; f < 4; f++)
        for (int w = 0; w < (f == 3 ? 2 : 3); w++) {
            char name[64], path[1024], what[8] = {(char)('0' + f), (char)('0' + w), 0};
            CFDataRef d = make(f, w);
            snprintf(name, sizeof name, "%s, %s", formats[f].name, whats[w]);
            print_file(name, d, formats[f].tags);
            snprintf(path, sizeof path, "%s/%s", dir, what);
            write_file(path, d);
            run_macos("read", what, path);
            run_macos("write", what, path);
            snprintf(name, sizeof name, "macOS's %s, %s", formats[f].name, whats[w]);
            print_file(name, read_file(path), formats[f].tags);
        }
}

/* ---- metadata made by hand ------------------------------------------------------- */

struct bytes {
    uint8_t b[8192];
    size_t n;
};

static void
put(struct bytes *o, const void *p, size_t n)
{
    memcpy(o->b + o->n, p, n);
    o->n += n;
}

static void
put16(struct bytes *o, unsigned v)
{
    put(o, (uint8_t[]){(uint8_t)(v >> 8), (uint8_t)v}, 2);
}

static void
put32(struct bytes *o, unsigned v)
{
    put16(o, v >> 16), put16(o, v & 0xffff);
}

static void
segment(struct bytes *o, uint8_t marker, const void *name, size_t name_length, const struct bytes *b)
{
    put(o, (uint8_t[]){0xff, marker}, 2);
    put16(o, (unsigned)(name_length + b->n + 2));
    put(o, name, name_length);
    put(o, b->b, b->n);
}

static void
dataset(struct bytes *o, int number, const char *s)
{
    put(o, (uint8_t[]){0x1c, 2, (uint8_t)number}, 3);
    put16(o, (unsigned)strlen(s));
    put(o, s, strlen(s));
}

/* EXIF of a make and a date, an XMP packet and IPTC, any of them, in macOS's own JPEG order. */
static CFDataRef
handmade(bool exif, const char *xmp, bool iptc)
{
    CFDataRef plain = encoded(S("public.jpeg"), NULL, NULL);
    struct bytes o = {{0}, 0}, b = {{0}, 0};
    put(&o, "\xff\xd8", 2);
    if (exif) {
        put(&b, "MM\0*\0\0\0\10", 8);
        put16(&b, 2);
        put16(&b, 0x10f), put16(&b, 2), put32(&b, 4), put(&b, "Exi", 4);
        put16(&b, 0x132), put16(&b, 2), put32(&b, 20), put32(&b, 8 + 2 + 24 + 4);
        put32(&b, 0);
        put(&b, "2020:01:02 03:04:05", 20);
        segment(&o, 0xe1, "Exif\0", 6, &b);
    }
    if (xmp) {
        b.n = 0;
        put(&b, xmp, strlen(xmp));
        segment(&o, 0xe1, "http://ns.adobe.com/xap/1.0/", 29, &b);
    }
    if (iptc) {
        struct bytes d = {{0}, 0};
        dataset(&d, 5, "Iptc name"), dataset(&d, 25, "one"), dataset(&d, 25, "two"), dataset(&d, 90, "Iptc city");
        dataset(&d, 55, "20210304"), dataset(&d, 60, "050607+0100");
        b.n = 0;
        put(&b, "8BIM\4\4\0\0", 8);
        put32(&b, (unsigned)d.n);
        put(&b, d.b, d.n + (d.n & 1));
        segment(&o, 0xed, "Photoshop 3.0", 14, &b);
    }
    /* the rest of macOS's or Finch's own, without its metadata */
    const uint8_t *p = CFDataGetBytePtr(plain);
    size_t n = (size_t)CFDataGetLength(plain), at = 2;
    CFMutableDataRef out = CFDataCreateMutable(NULL, 0);
    CFDataAppendBytes(out, o.b, (CFIndex)o.n);
    while (at + 4 < n && p[at + 1] >= 0xe0 && p[at + 1] <= 0xef)
        at += 2 + ((size_t)p[at + 2] << 8 | p[at + 3]);
    CFDataAppendBytes(out, p + at, (CFIndex)(n - at));
    return out;
}

static void
test_reading(void)
{
    const char *xmp = RDF "<rdf:Description rdf:about=''" XMLNS " photoshop:City='Xmp city' xmp:ModifyDate='2019-05-06T07:08:09Z' xmp:Rating='5'>"
                          "<dc:creator><rdf:Seq><rdf:li>A</rdf:li><rdf:li>B</rdf:li></rdf:Seq></dc:creator></rdf:Description>" END;
    print_file("EXIF", handmade(true, NULL, false), true);
    print_file("XMP", handmade(false, xmp, false), true);
    print_file("IPTC", handmade(false, NULL, true), true);
    print_file("EXIF and XMP", handmade(true, xmp, false), true);
    print_file("XMP and IPTC", handmade(false, xmp, true), true);
    print_file("all three", handmade(true, xmp, true), true);
    print_file("bad XMP", handmade(true, "<x:xmpmeta", false), true);
}

/* ---- new metadata, old image ------------------------------------------------------- */

static CFDataRef
pixels(CFDataRef file)
{
    CGImageRef im = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(file, NULL), 0, NULL);
    return im ? CGDataProviderCopyData(CGImageGetDataProvider(im)) : NULL;
}

static void
copy_source(const char *name, CFDataRef file, CFStringRef type, CFDictionaryRef options, bool show)
{
    CFMutableDataRef out = CFDataCreateMutable(NULL, 0);
    CGImageDestinationRef dst = CGImageDestinationCreateWithData(out, type, 1, NULL);
    CFErrorRef e = NULL;
    bool ok = CGImageDestinationCopyImageSource(dst, CGImageSourceCreateWithData(file, NULL), options, &e);
    printf("%s: %d", name, ok);
    if (e) {
        printf(" ");
        print_value(CFErrorGetDomain(e));
        printf(" %ld", (long)CFErrorGetCode(e));
        if (CFEqual(CFErrorGetDomain(e), kCFErrorDomainCGImageMetadata)) {
            printf(" ");
            print_value(CFErrorCopyDescription(e));
        }
    }
    printf("\n");
    if (ok) {
        printf("%s: the same image %d\n", name, CFEqual(pixels(file), pixels(out)));
        if (show)
            print_file(name, out, true);
    }
}

static void
test_copy_source(void)
{
    CFDataRef file = make(0, 0);
    CFStringRef jpeg = S("public.jpeg");
    CGMutableImageMetadataRef m = CGImageMetadataCreateMutable();
    CGImageMetadataSetValueWithPath(m, NULL, S("dc:title"), S("New"));
    CGImageMetadataSetValueWithPath(m, NULL, S("tiff:Make"), S("New make"));
    CGMutableImageMetadataRef less = CGImageMetadataCreateMutable();
    CGImageMetadataSetValueWithPath(less, NULL, S("tiff:Make"), kCFNull);
    CGImageMetadataSetValueWithPath(less, NULL, S("photoshop:City"), S("New city"));
#define YES kCFBooleanTrue
    copy_source("as it is", file, jpeg, NULL, true);
    copy_source("other tags", file, jpeg, dict(kCGImageDestinationMetadata, m, NULL), true);
    copy_source("merged tags", file, jpeg, dict(kCGImageDestinationMetadata, m, kCGImageDestinationMergeMetadata, YES, NULL), true);
    copy_source("a tag removed", file, jpeg, dict(kCGImageDestinationMetadata, less, kCGImageDestinationMergeMetadata, YES, NULL), true);
    copy_source("no GPS", file, jpeg, dict(kCGImageDestinationMetadata, m, kCGImageDestinationMergeMetadata, YES, kCGImageMetadataShouldExcludeGPS, YES, NULL), true);
    copy_source("no XMP", file, jpeg, dict(kCGImageMetadataShouldExcludeXMP, YES, NULL), true);
    copy_source("turned", file, jpeg, dict(kCGImageDestinationOrientation, whole(8), NULL), true);
    copy_source("turned too far", file, jpeg, dict(kCGImageDestinationOrientation, whole(9), NULL), true);
    copy_source("dated wrong", file, jpeg, dict(kCGImageDestinationDateTime, S("yesterday"), NULL), true);
    copy_source("dated right", file, jpeg, dict(kCGImageDestinationDateTime, S("2021:02:03 04:05:06"), NULL), false);
    copy_source("tags and turned", file, jpeg, dict(kCGImageDestinationMetadata, m, kCGImageDestinationOrientation, whole(8), NULL), true);
    copy_source("tags and dated", file, jpeg, dict(kCGImageDestinationMetadata, m, kCGImageDestinationDateTime, S("2021:02:03 04:05:06"), NULL), true);
    copy_source("merged nothing", file, jpeg, dict(kCGImageDestinationMergeMetadata, YES, kCGImageMetadataShouldExcludeXMP, YES, NULL), true);
    copy_source("no option", file, jpeg, dict(NULL), true);
    copy_source("another format", file, S("public.png"), NULL, true);
    copy_source("GIF", make(3, 0), S("com.compuserve.gif"), dict(kCGImageDestinationOrientation, whole(8), NULL), true);
    copy_source("TIFF turned", make(1, 1), S("public.tiff"), dict(kCGImageDestinationOrientation, whole(8), NULL), false);
    copy_source("PNG turned", make(2, 1), S("public.png"), dict(kCGImageDestinationOrientation, whole(8), NULL), false);

    /* adding from a source: the properties given win over its tags */
    CGImageSourceRef src = CGImageSourceCreateWithData(file, NULL);
    struct {
        const char *name;
        CFDictionaryRef options;
    } t[] = {
        {"added", NULL},
        {"added, new make", dict(kCGImagePropertyTIFFDictionary, dict(kCGImagePropertyTIFFMake, S("New"), NULL), NULL)},
        {"added, no make", dict(kCGImagePropertyTIFFDictionary, dict(kCGImagePropertyTIFFMake, kCFNull, NULL), NULL)},
        {"added, no GPS", dict(kCGImagePropertyGPSDictionary, kCFNull, NULL)},
        {"added, GPS excluded", dict(kCGImageMetadataShouldExcludeGPS, YES, NULL)},
    };
    for (size_t i = 0; i < sizeof t / sizeof *t; i++) {
        CFMutableDataRef out = CFDataCreateMutable(NULL, 0);
        CGImageDestinationRef dst = CGImageDestinationCreateWithData(out, jpeg, 1, NULL);
        CGImageDestinationAddImageFromSource(dst, src, 0, t[i].options);
        CGImageDestinationFinalize(dst);
        print_file(t[i].name, out, true);
    }
}

int
main(int argc, char **argv)
{
    setvbuf(stdout, NULL, _IONBF, 0);
    if (argc == 4) {
        int f = argv[2][0] - '0', w = argv[2][1] - '0';
        if (!strcmp(argv[1], "write")) {
            write_file(argv[3], make(f, w));
        } else {
            char name[64];
            snprintf(name, sizeof name, "%s %d, read by macOS", formats[f].name, w);
            print_file(name, read_file(argv[3]), formats[f].tags);
        }
        return 0;
    }
    print_loaded();
    test_paths();
    test_tags();
    test_xmp();
    test_reading();
    char dir[] = "/tmp/imageio-metadata-XXXXXX";
    if (!mkdtemp(dir))
        return 1;
    test_writing(dir);
    for (int f = 0; f < 4; f++)
        for (int w = 0; w < 3; w++) {
            char path[1024];
            snprintf(path, sizeof path, "%s/%d%d", dir, f, w);
            unlink(path);
        }
    rmdir(dir);
    test_copy_source();
    return 0;
}
