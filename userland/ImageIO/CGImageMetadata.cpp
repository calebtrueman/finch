/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * CGImageMetadata: tags held as trees of Core Foundation values, and the paths
 * that name them ("dc:creator[0]", "exif:Flash.Fired", "dc:title[x-default]",
 * "dc:title[fr]?xml:lang"). IIOXMP.cpp reads and writes them as XMP, and
 * IIOMetadata.cpp has the map to the image property dictionaries.
 */
#include "IIOMetadata.h"
#include <algorithm>
#include <libxml/tree.h>

static CFTypeID metadata_type_id, tag_type_id;

static CFStringRef copy_metadata_description(CFTypeRef cf);
static CFStringRef copy_tag_description(CFTypeRef cf);

static void
metadata_finalize(CFTypeRef cf)
{
    CGImageMetadataRef m = (CGImageMetadataRef)cf;
    for (CFTypeRef part : {(CFTypeRef)m->tags, (CFTypeRef)m->index, (CFTypeRef)m->namespaces, (CFTypeRef)m->registered})
        if (part)
            CFRelease(part);
}

static void
tag_finalize(CFTypeRef cf)
{
    CGImageMetadataTagRef t = (CGImageMetadataTagRef)cf;
    for (CFTypeRef part : {(CFTypeRef)t->xmlns, (CFTypeRef)t->prefix, (CFTypeRef)t->name, t->value, (CFTypeRef)t->qualifiers})
        if (part)
            CFRelease(part);
}

static const IIORuntimeClass metadata_class = {
    0, "CGImageMetadata", NULL, NULL, metadata_finalize, NULL, NULL, NULL, copy_metadata_description, NULL, NULL, 0,
};

static const IIORuntimeClass tag_class = {
    0, "CGImageMetadataTag", NULL, NULL, tag_finalize, NULL, NULL, NULL, copy_tag_description, NULL, NULL, 0,
};

CFTypeID
CGImageMetadataGetTypeID(void)
{
    return IIOTypeRegister(&metadata_class, &metadata_type_id);
}

CFTypeID
CGImageMetadataTagGetTypeID(void)
{
    return IIOTypeRegister(&tag_class, &tag_type_id);
}

/* ---- values -------------------------------------------------------------- */

static bool
is_a(CFTypeRef v, CFTypeID type)
{
    return v && CFGetTypeID(v) == type;
}

static bool is_string(CFTypeRef v) { return is_a(v, CFStringGetTypeID()); }
static bool is_array(CFTypeRef v) { return is_a(v, CFArrayGetTypeID()); }
static bool is_dict(CFTypeRef v) { return is_a(v, CFDictionaryGetTypeID()); }
static bool is_tag(CFTypeRef v) { return is_a(v, CGImageMetadataTagGetTypeID()); }

std::string
IIOUTF8(CFStringRef s)
{
    std::string out;
    if (!s)
        return out;
    CFRange all = CFRangeMake(0, CFStringGetLength(s));
    CFIndex used = 0;
    CFStringGetBytes(s, all, kCFStringEncodingUTF8, '?', false, NULL, 0, &used);
    out.resize((size_t)used);
    CFStringGetBytes(s, all, kCFStringEncodingUTF8, '?', false, (UInt8 *)&out[0], used, &used);
    return out;
}

static CFStringRef
cfstring(const std::string &s)
{
    return CFStringCreateWithBytes(NULL, (const UInt8 *)s.data(), (CFIndex)s.size(), kCFStringEncodingUTF8, false);
}

/* The keys of a structure, in order: a dictionary has none of its own. */
static std::vector<CFStringRef>
sorted_keys(CFDictionaryRef d)
{
    CFIndex n = CFDictionaryGetCount(d);
    std::vector<const void *> keys((size_t)n);
    CFDictionaryGetKeysAndValues(d, keys.data(), NULL);
    std::vector<CFStringRef> out;
    for (const void *k : keys)
        if (is_string(k))
            out.push_back((CFStringRef)k);
    std::sort(out.begin(), out.end(), [](CFStringRef a, CFStringRef b) { return CFStringCompare(a, b, 0) == kCFCompareLessThan; });
    return out;
}

/* ---- tags ---------------------------------------------------------------- */

static const struct {
    const char *prefix, *uri;
} known[] = {
    {"exif", "http://ns.adobe.com/exif/1.0/"},
    {"dc", "http://purl.org/dc/elements/1.1/"},
    {"iio", "http://ns.apple.com/ImageIO/1.0/"},
    {"tiff", "http://ns.adobe.com/tiff/1.0/"},
    {"xmpRights", "http://ns.adobe.com/xap/1.0/rights/"},
    {"exifEX", "http://cipa.jp/exif/1.0/"},
    {"aux", "http://ns.adobe.com/exif/1.0/aux/"},
    {"crs", "http://ns.adobe.com/camera-raw-settings/1.0/"},
    {"Iptc4xmpExt", "http://iptc.org/std/Iptc4xmpExt/2008-02-29/"},
    {"Iptc4xmpCore", "http://iptc.org/std/Iptc4xmpCore/1.0/xmlns/"},
    {"photoshop", "http://ns.adobe.com/photoshop/1.0/"},
    {"xmp", "http://ns.adobe.com/xap/1.0/"},
    {"xml", "http://www.w3.org/XML/1998/namespace"},
    {"mwg-rs", "http://www.metadataworkinggroup.com/schemas/regions/"},
};
static const size_t nknown = sizeof known / sizeof *known;

/* The table's strings, made once. */
static CFStringRef
known_string(size_t i, bool uri)
{
    static CFStringRef strings[nknown][2];
    static dispatch_once_t once;
    dispatch_once_f(&once, NULL, [](void *) {
        for (size_t k = 0; k < nknown; k++) {
            strings[k][0] = CFStringCreateWithCString(NULL, known[k].prefix, kCFStringEncodingASCII);
            strings[k][1] = CFStringCreateWithCString(NULL, known[k].uri, kCFStringEncodingASCII);
        }
    });
    return strings[i][uri];
}

CFStringRef
IIOKnownNamespace(const char *prefix)
{
    for (size_t i = 0; i < nknown; i++)
        if (!strcmp(known[i].prefix, prefix))
            return known_string(i, true);
    return NULL;
}

static CFStringRef
known_prefix(CFStringRef uri)
{
    for (size_t i = 0; i < nknown; i++)
        if (CFEqual(known_string(i, true), uri))
            return known_string(i, false);
    return NULL;
}

static CGImageMetadataTagRef
tag_alloc(CFStringRef xmlns, CFStringRef prefix, CFStringRef name, CGImageMetadataType type)
{
    CGImageMetadataTagRef t = (CGImageMetadataTagRef)IIOTypeCreateInstance(CGImageMetadataTagGetTypeID(),
                                                                           sizeof(struct CGImageMetadataTag));
    if (!t)
        return NULL;
    t->xmlns = xmlns ? CFStringCreateCopy(NULL, xmlns) : NULL;
    t->prefix = prefix ? CFStringCreateCopy(NULL, prefix) : NULL;
    t->name = name ? CFStringCreateCopy(NULL, name) : NULL;
    t->type = type;
    return t;
}

/* Strings inside a container become tags of their own; other values stay as they are. */
static CFTypeRef
copy_value(CFTypeRef value, CFStringRef xmlns, CFStringRef prefix)
{
    if (is_string(value))
        return CFStringCreateCopy(NULL, (CFStringRef)value);
    if (is_a(value, CFBooleanGetTypeID()))
        return CFRetain(CFBooleanGetValue((CFBooleanRef)value) ? CFSTR("True") : CFSTR("False"));
    if (is_a(value, CFNumberGetTypeID()))
        return CFStringCreateWithFormat(NULL, NULL, CFSTR("%@"), value);
    if (is_array(value)) {
        CFIndex n = CFArrayGetCount((CFArrayRef)value);
        CFMutableArrayRef a = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
        for (CFIndex i = 0; i < n; i++) {
            CFTypeRef item = CFArrayGetValueAtIndex((CFArrayRef)value, i);
            if (is_string(item)) {
                CFStringRef name = CFStringCreateWithFormat(NULL, NULL, CFSTR("[%ld]"), (long)i);
                item = IIOTagCreate(xmlns, prefix, name, kCGImageMetadataTypeString, item, NULL);
                CFRelease(name);
                CFArrayAppendValue(a, item);
                CFRelease(item);
            } else {
                CFArrayAppendValue(a, item);
            }
        }
        return a;
    }
    if (is_dict(value)) {
        CFMutableDictionaryRef d = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks,
                                                             &kCFTypeDictionaryValueCallBacks);
        for (CFStringRef key : sorted_keys((CFDictionaryRef)value)) {
            CFTypeRef item = CFDictionaryGetValue((CFDictionaryRef)value, key);
            if (is_string(item)) {
                item = IIOTagCreate(xmlns, prefix, key, kCGImageMetadataTypeString, item, NULL);
                CFDictionarySetValue(d, key, item);
                CFRelease(item);
            } else {
                CFDictionarySetValue(d, key, item);
            }
        }
        return d;
    }
    return NULL;
}

CGImageMetadataTagRef
IIOTagCreate(CFStringRef xmlns, CFStringRef prefix, CFStringRef name, CGImageMetadataType type, CFTypeRef value, const char *lang)
{
    bool array = is_array(value), dict = is_dict(value);
    if (is_a(value, CFNullGetTypeID()))  /* stands for a tag to be removed */
        return tag_alloc(xmlns, prefix, name, kCGImageMetadataTypeInvalid);
    if (!array && !dict && !is_string(value) && !is_a(value, CFBooleanGetTypeID()) && !is_a(value, CFNumberGetTypeID()))
        return NULL;
    if (type == kCGImageMetadataTypeDefault)
        type = array ? kCGImageMetadataTypeArrayOrdered : dict ? kCGImageMetadataTypeStructure : kCGImageMetadataTypeString;
    CGImageMetadataTagRef t = tag_alloc(xmlns, prefix, name, type);
    if (!t)
        return NULL;
    /* a value the type can't have leaves the tag without one */
    bool fits = type == kCGImageMetadataTypeString ? !array && !dict : type == kCGImageMetadataTypeStructure || array;
    if (fits)
        t->value = copy_value(value, xmlns, prefix);
    if (lang) {
        CFStringRef l = CFStringCreateWithCString(NULL, lang, kCFStringEncodingUTF8);
        if (l) {
            CGImageMetadataTagRef q = IIOTagCreate(IIOKnownNamespace("xml"), CFSTR("xml"), CFSTR("lang"),
                                                   kCGImageMetadataTypeString, l, NULL);
            t->qualifiers = CFArrayCreate(NULL, (const void **)&q, 1, &kCFTypeArrayCallBacks);
            CFRelease(q);
            CFRelease(l);
        }
    }
    return t;
}

CGImageMetadataTagRef
CGImageMetadataTagCreate(CFStringRef xmlns, CFStringRef prefix, CFStringRef name, CGImageMetadataType type, CFTypeRef value)
{
    if (!xmlns || !name || !value || type < kCGImageMetadataTypeDefault || type > kCGImageMetadataTypeStructure)
        return NULL;
    if (!prefix && !(prefix = known_prefix(xmlns)))
        return tag_alloc(NULL, NULL, NULL, kCGImageMetadataTypeInvalid);
    return IIOTagCreate(xmlns, prefix, name, type, value, NULL);
}

static CFTypeRef
retained(CFTypeRef cf)
{
    return cf ? CFRetain(cf) : NULL;
}

CFStringRef
CGImageMetadataTagCopyNamespace(CGImageMetadataTagRef tag)
{
    return tag ? (CFStringRef)retained(tag->xmlns) : NULL;
}

CFStringRef
CGImageMetadataTagCopyPrefix(CGImageMetadataTagRef tag)
{
    return tag ? (CFStringRef)retained(tag->prefix) : NULL;
}

CFStringRef
CGImageMetadataTagCopyName(CGImageMetadataTagRef tag)
{
    return tag ? (CFStringRef)retained(tag->name) : NULL;
}

CFTypeRef
CGImageMetadataTagCopyValue(CGImageMetadataTagRef tag)
{
    return tag ? retained(tag->value) : NULL;
}

CGImageMetadataType
CGImageMetadataTagGetType(CGImageMetadataTagRef tag)
{
    return tag ? tag->type : kCGImageMetadataTypeInvalid;
}

CFArrayRef
CGImageMetadataTagCopyQualifiers(CGImageMetadataTagRef tag)
{
    return tag ? (CFArrayRef)retained(tag->qualifiers) : NULL;
}

CFStringRef
IIOTagLanguage(CGImageMetadataTagRef tag)
{
    if (!tag->qualifiers)
        return NULL;
    for (CFIndex i = 0; i < CFArrayGetCount(tag->qualifiers); i++) {
        CGImageMetadataTagRef q = (CGImageMetadataTagRef)CFArrayGetValueAtIndex(tag->qualifiers, i);
        if (is_tag(q) && CFEqual(q->name, CFSTR("lang")) && CFEqual(q->prefix, CFSTR("xml")) && is_string(q->value))
            return (CFStringRef)q->value;
    }
    return NULL;
}

CFStringRef
IIOTagString(CGImageMetadataTagRef tag)
{
    for (int depth = 0; tag && depth < 8; depth++) {
        if (is_string(tag->value))
            return (CFStringRef)tag->value;
        if (!is_array(tag->value) || !CFArrayGetCount((CFArrayRef)tag->value))
            return NULL;
        CFTypeRef item = CFArrayGetValueAtIndex((CFArrayRef)tag->value, 0);
        for (CFIndex i = 0; tag->type == kCGImageMetadataTypeAlternateText && i < CFArrayGetCount((CFArrayRef)tag->value); i++) {
            CFTypeRef c = CFArrayGetValueAtIndex((CFArrayRef)tag->value, i);
            CFStringRef lang = is_tag(c) ? IIOTagLanguage((CGImageMetadataTagRef)c) : NULL;
            if (lang && CFEqual(lang, CFSTR("x-default"))) {
                item = c;
                break;
            }
        }
        if (is_string(item))
            return (CFStringRef)item;
        tag = is_tag(item) ? (CGImageMetadataTagRef)item : NULL;
    }
    return NULL;
}

/* ---- the set of tags ------------------------------------------------------ */

static CFStringRef
copy_key(CFStringRef prefix, CFStringRef name)
{
    return CFStringCreateWithFormat(NULL, NULL, CFSTR("%@:%@"), prefix, name);
}

static CGImageMetadataTagRef
find_top(CGImageMetadataRef m, CFStringRef prefix, CFStringRef name)
{
    CFStringRef key = copy_key(prefix, name);
    CGImageMetadataTagRef t = (CGImageMetadataTagRef)CFDictionaryGetValue(m->index, key);
    CFRelease(key);
    return t;
}

CGImageMetadataTagRef
IIOMetadataFind(CGImageMetadataRef m, const char *prefix, const char *name)
{
    CFStringRef key = CFStringCreateWithFormat(NULL, NULL, CFSTR("%s:%s"), prefix, name);
    CGImageMetadataTagRef t = (CGImageMetadataTagRef)CFDictionaryGetValue(m->index, key);
    CFRelease(key);
    return t;
}

void
IIOMetadataPut(CGMutableImageMetadataRef m, CGImageMetadataTagRef tag, bool replace)
{
    if (!tag)
        return;
    if (tag->prefix && tag->name) {
        CFStringRef key = copy_key(tag->prefix, tag->name);
        CFTypeRef old = CFDictionaryGetValue(m->index, key);
        if (!old) {
            CFArrayAppendValue(m->tags, tag);
            CFDictionarySetValue(m->index, key, tag);
        } else if (replace && old != tag) {
            CFIndex at = CFArrayGetFirstIndexOfValue(m->tags, CFRangeMake(0, CFArrayGetCount(m->tags)), old);
            CFArraySetValueAtIndex(m->tags, at, tag);
            CFDictionarySetValue(m->index, key, tag);
        }
        CFRelease(key);
    }
    CFRelease(tag);
}

static void
remove_top(CGMutableImageMetadataRef m, CGImageMetadataTagRef t)
{
    CFStringRef key = copy_key(t->prefix, t->name);
    CFArrayRemoveValueAtIndex(m->tags, CFArrayGetFirstIndexOfValue(m->tags, CFRangeMake(0, CFArrayGetCount(m->tags)), t));
    CFDictionaryRemoveValue(m->index, key);
    CFRelease(key);
}

void
IIOMergeMetadata(CGMutableImageMetadataRef m, CGImageMetadataRef from)
{
    for (CFIndex i = 0; i < CFArrayGetCount(from->tags); i++) {
        CGImageMetadataTagRef t = (CGImageMetadataTagRef)CFArrayGetValueAtIndex(from->tags, i);
        CGImageMetadataTagRef old = t->value ? NULL : find_top(m, t->prefix, t->name);
        if (t->value)
            IIOMetadataPut(m, (CGImageMetadataTagRef)CFRetain(t), true);
        else if (old)
            remove_top(m, old);
    }
}

CGMutableImageMetadataRef
CGImageMetadataCreateMutable(void)
{
    CGMutableImageMetadataRef m = (CGMutableImageMetadataRef)IIOTypeCreateInstance(CGImageMetadataGetTypeID(),
                                                                                   sizeof(struct CGImageMetadata));
    if (!m)
        return NULL;
    m->tags = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    m->index = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    m->namespaces = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    m->registered = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    for (size_t i = 0; i < nknown; i++)
        CFDictionarySetValue(m->namespaces, known_string(i, false), known_string(i, true));
    return m;
}

/* Tags are changed in place, so a copy needs its own all the way down. */
static CFTypeRef
deep_copy(CFTypeRef v)
{
    if (is_tag(v)) {
        CGImageMetadataTagRef t = (CGImageMetadataTagRef)v, c = tag_alloc(t->xmlns, t->prefix, t->name, t->type);
        c->value = t->value ? deep_copy(t->value) : NULL;
        c->qualifiers = (CFArrayRef)retained(t->qualifiers);
        return c;
    }
    if (is_array(v)) {
        CFMutableArrayRef a = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
        for (CFIndex i = 0; i < CFArrayGetCount((CFArrayRef)v); i++) {
            CFTypeRef item = deep_copy(CFArrayGetValueAtIndex((CFArrayRef)v, i));
            CFArrayAppendValue(a, item);
            CFRelease(item);
        }
        return a;
    }
    if (is_dict(v)) {
        CFMutableDictionaryRef d = CFDictionaryCreateMutableCopy(NULL, 0, (CFDictionaryRef)v);
        for (CFStringRef key : sorted_keys((CFDictionaryRef)v)) {
            CFTypeRef item = deep_copy(CFDictionaryGetValue((CFDictionaryRef)v, key));
            CFDictionarySetValue(d, key, item);
            CFRelease(item);
        }
        return d;
    }
    return CFRetain(v);
}

CGMutableImageMetadataRef
CGImageMetadataCreateMutableCopy(CGImageMetadataRef source)
{
    if (!is_a(source, CGImageMetadataGetTypeID()))
        return NULL;
    CGMutableImageMetadataRef m = CGImageMetadataCreateMutable();
    if (!m)
        return NULL;
    CFRelease(m->namespaces);
    m->namespaces = CFDictionaryCreateMutableCopy(NULL, 0, source->namespaces);
    CFRelease(m->registered);
    m->registered = CFDictionaryCreateMutableCopy(NULL, 0, source->registered);
    for (CFIndex i = 0; i < CFArrayGetCount(source->tags); i++)
        IIOMetadataPut(m, (CGImageMetadataTagRef)deep_copy(CFArrayGetValueAtIndex(source->tags, i)), true);
    return m;
}

CFArrayRef
CGImageMetadataCopyTags(CGImageMetadataRef m)
{
    return m ? CFArrayCreateCopy(NULL, m->tags) : NULL;
}

bool
CGImageMetadataRegisterNamespaceForPrefix(CGMutableImageMetadataRef m, CFStringRef xmlns, CFStringRef prefix, CFErrorRef *error)
{
    if (error)
        *error = NULL;
    if (!m || !xmlns || !prefix) {
        if (error)
            *error = CFErrorCreate(NULL, kCFErrorDomainCGImageMetadata, kCGImageMetadataErrorBadArgument, NULL);
        return false;
    }
    /* a prefix may move to another namespace, but a namespace registered here has one prefix */
    CFStringRef conflict = (CFStringRef)CFDictionaryGetValue(m->registered, xmlns);
    if (conflict && !CFEqual(conflict, prefix)) {
        if (error) {
            CFStringRef text = CFStringCreateWithFormat(
                NULL, NULL, CFSTR("Error: Cannot register the prefix '%@', '%@' is already associated with the prefix '%@'."),
                prefix, xmlns, conflict);
            CFStringRef key = CFSTR("NSDescription");
            CFDictionaryRef info = CFDictionaryCreate(NULL, (const void **)&key, (const void **)&text, 1,
                                                      &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
            *error = CFErrorCreate(NULL, kCFErrorDomainCGImageMetadata, kCGImageMetadataErrorPrefixConflict, info);
            CFRelease(info);
            CFRelease(text);
        }
        return false;
    }
    CFStringRef p = CFStringCreateCopy(NULL, prefix), u = CFStringCreateCopy(NULL, xmlns);
    CFDictionarySetValue(m->namespaces, p, u);
    if (!known_prefix(u))
        CFDictionaryAddValue(m->registered, u, p);
    CFRelease(p);
    CFRelease(u);
    return true;
}

/* ---- paths ---------------------------------------------------------------- */

namespace {

struct Step {
    enum Kind { Field, Index, Language } kind;
    std::string prefix, name;  /* Field: the prefix may be empty; Language: the name is the language */
    CFIndex index;
};

struct Path {
    std::vector<Step> steps;
    std::string qualifier;
};

bool
valid_name(const std::string &s)
{
    return !s.empty() && !memchr(s.data(), 0, s.size()) && xmlValidateNCName(BAD_CAST s.c_str(), 0) == 0;
}

bool
parse_name(const std::string &s, Step &step)
{
    step.kind = Step::Field;
    size_t colon = s.find(':');
    step.prefix = colon == std::string::npos ? "" : s.substr(0, colon);
    step.name = colon == std::string::npos ? s : s.substr(colon + 1);
    return valid_name(step.name) && (colon == std::string::npos || valid_name(step.prefix));
}

/* field { "[" index or language "]" | "." field } [ "?" qualifier ]; from a parent it may start with "[". */
bool
parse_path(CFStringRef path, bool relative, Path &out)
{
    std::string s = IIOUTF8(path);
    size_t at = 0;
    while (at < s.size()) {
        Step step = {Step::Field, "", "", 0};
        if (s[at] == '?') {
            out.qualifier = s.substr(at + 1);
            Step q;
            return !out.steps.empty() && parse_name(out.qualifier, q);
        }
        if (s[at] == '[') {
            size_t end = s.find(']', at);
            if (end == std::string::npos || end == at + 1 || (out.steps.empty() && !relative))
                return false;
            std::string in = s.substr(at + 1, end - at - 1);
            if (in.find_first_not_of("0123456789") == std::string::npos) {
                if (in.size() > 9)
                    return false;
                step.kind = Step::Index, step.index = atol(in.c_str());
            } else if (isalpha((unsigned char)in[0]) && in.size() > 1 &&
                       in.find_first_not_of("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-") == std::string::npos) {
                step.kind = Step::Language, step.name = in;
            } else {
                return false;
            }
            at = end + 1;
        } else {
            if (!out.steps.empty()) {
                if (s[at] != '.')
                    return false;
                at++;
            }
            size_t end = std::min(s.find_first_of(".[?", at), s.size());
            if (!parse_name(s.substr(at, end - at), step))
                return false;
            at = end;
        }
        out.steps.push_back(step);
        if (out.steps.size() > 64)
            return false;
    }
    return !out.steps.empty() && (relative || !out.steps[0].prefix.empty());
}

/* An item's place in an array of language alternatives, or -1. */
CFIndex
language_index(CFArrayRef a, const std::string &lang)
{
    for (CFIndex i = 0; i < CFArrayGetCount(a); i++) {
        CFTypeRef item = CFArrayGetValueAtIndex(a, i);
        CFStringRef l = is_tag(item) ? IIOTagLanguage((CGImageMetadataTagRef)item) : NULL;
        if (l && IIOUTF8(l) == lang)
            return i;
    }
    return -1;
}

/* One step down from a tag; borrowed. */
CGImageMetadataTagRef
child(CGImageMetadataTagRef t, const Step &step)
{
    CFTypeRef found = NULL;
    if (step.kind == Step::Field && is_dict(t->value)) {
        CFStringRef name = cfstring(step.name);
        found = CFDictionaryGetValue((CFDictionaryRef)t->value, name);  /* whatever prefix the path gives */
        CFRelease(name);
    } else if (step.kind != Step::Field && is_array(t->value)) {
        CFArrayRef a = (CFArrayRef)t->value;
        CFIndex i = step.kind == Step::Index ? step.index : language_index(a, step.name);
        if (i >= 0 && i < CFArrayGetCount(a))
            found = CFArrayGetValueAtIndex(a, i);
    }
    return is_tag(found) ? (CGImageMetadataTagRef)found : NULL;
}

CGImageMetadataTagRef
top_tag(CGImageMetadataRef m, const Step &step)
{
    CFStringRef prefix = cfstring(step.prefix), name = cfstring(step.name);
    CGImageMetadataTagRef t = find_top(m, prefix, name);
    CFRelease(prefix);
    CFRelease(name);
    return t;
}

/* The tag a path leads to, without its qualifier; borrowed. */
CGImageMetadataTagRef
find_path(CGImageMetadataRef m, CGImageMetadataTagRef parent, const Path &path)
{
    CGImageMetadataTagRef t = parent;
    for (size_t i = 0; i < path.steps.size(); i++) {
        t = t ? child(t, path.steps[i]) : top_tag(m, path.steps[i]);
        if (!t)
            return NULL;
    }
    return t;
}

/* What a set puts at the end of a path: a value, or a tag that takes the place's name. */
struct Leaf {
    CFTypeRef value;
    CGImageMetadataTagRef tag;
};

/*
 * The tag at steps[at - 1] with the leaf set below it: `old` changed in place,
 * or a new tag when there was none. NULL if the path doesn't fit. Owned.
 */
CGImageMetadataTagRef
set_below(CGImageMetadataTagRef old, CFStringRef xmlns, CFStringRef prefix, CFStringRef name, const char *lang,
          const std::vector<Step> &steps, size_t at, const Leaf &leaf)
{
    if (at == steps.size()) {
        if (!leaf.tag)
            return IIOTagCreate(xmlns, prefix, name, kCGImageMetadataTypeDefault, leaf.value, lang);
        CGImageMetadataTagRef src = leaf.tag, t = tag_alloc(src->xmlns, src->prefix, name, src->type);
        t->value = src->value ? deep_copy(src->value) : NULL;
        t->qualifiers = (CFArrayRef)retained(src->qualifiers);
        return t;
    }
    const Step &step = steps[at];
    CGImageMetadataTagRef made = NULL;
    if (step.kind == Step::Field) {
        if (old && !is_dict(old->value))
            return NULL;
        CFStringRef field = cfstring(step.name);
        CFTypeRef was = old ? CFDictionaryGetValue((CFDictionaryRef)old->value, field) : NULL;
        CGImageMetadataTagRef item = is_tag(was) ? (CGImageMetadataTagRef)was : NULL;
        made = set_below(item, item ? item->xmlns : xmlns, item ? item->prefix : prefix, field, NULL, steps, at + 1, leaf);
        if (made) {
            CFMutableDictionaryRef d = old ? CFDictionaryCreateMutableCopy(NULL, 0, (CFDictionaryRef)old->value)
                                           : CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks,
                                                                       &kCFTypeDictionaryValueCallBacks);
            CFDictionarySetValue(d, field, made);
            CFRelease(made);
            made = old ? (CGImageMetadataTagRef)CFRetain(old) : tag_alloc(xmlns, prefix, name, kCGImageMetadataTypeStructure);
            if (made->value)
                CFRelease(made->value);
            made->value = d;
        }
        CFRelease(field);
        return made;
    }

    if (old && !is_array(old->value))
        return NULL;
    CFArrayRef items = old ? (CFArrayRef)old->value : NULL;
    CFIndex n = items ? CFArrayGetCount(items) : 0;
    bool by_lang = step.kind == Step::Language;
    if (by_lang && ((old && old->type != kCGImageMetadataTypeAlternateText) || at + 1 != steps.size()))
        return NULL;
    CFIndex i = by_lang ? (items ? language_index(items, step.name) : -1) : step.index;
    if (i < 0)
        i = n;
    if (i > n)
        return NULL;
    CFTypeRef was = i < n ? CFArrayGetValueAtIndex(items, i) : NULL;
    CGImageMetadataTagRef item = is_tag(was) ? (CGImageMetadataTagRef)was : NULL;
    CFStringRef field = cfstring("[" + (by_lang ? step.name : std::to_string(i)) + "]");
    std::string kept = item && IIOTagLanguage(item) ? IIOUTF8(IIOTagLanguage(item)) : "";
    made = set_below(item, item ? item->xmlns : xmlns, item ? item->prefix : prefix, field,
                     by_lang ? step.name.c_str() : kept.empty() ? NULL : kept.c_str(), steps, at + 1, leaf);
    CFRelease(field);
    if (!made)
        return NULL;
    CFMutableArrayRef a = items ? CFArrayCreateMutableCopy(NULL, 0, items) : CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    CFArrayReplaceValues(a, CFRangeMake(i, i < n ? 1 : 0), (const void **)&made, 1);
    CFRelease(made);
    made = old ? (CGImageMetadataTagRef)CFRetain(old)
               : tag_alloc(xmlns, prefix, name, by_lang ? kCGImageMetadataTypeAlternateText : kCGImageMetadataTypeArrayOrdered);
    if (made->value)
        CFRelease(made->value);
    made->value = a;
    return made;
}

bool
set_path(CGMutableImageMetadataRef m, CGImageMetadataTagRef parent, const Path &path, const Leaf &leaf)
{
    if (parent) {
        CGImageMetadataTagRef t = set_below(parent, parent->xmlns, parent->prefix, parent->name, NULL, path.steps, 0, leaf);
        if (t)
            CFRelease(t);
        return t != NULL;
    }
    CFStringRef prefix = cfstring(path.steps[0].prefix), name = cfstring(path.steps[0].name);
    CFStringRef xmlns = (CFStringRef)CFDictionaryGetValue(m->namespaces, prefix);
    CGImageMetadataTagRef t = NULL;
    if (xmlns) {
        CGImageMetadataTagRef old = find_top(m, prefix, name);
        t = set_below(old, old ? old->xmlns : xmlns, prefix, name, NULL, path.steps, 1, leaf);
        if (t) {
            CFRetain(t);
            IIOMetadataPut(m, t, true);
        }
    }
    CFRelease(prefix);
    CFRelease(name);
    if (t)
        CFRelease(t);
    return t != NULL;
}

} // namespace

CGImageMetadataTagRef
CGImageMetadataCopyTagWithPath(CGImageMetadataRef m, CGImageMetadataTagRef parent, CFStringRef path)
{
    Path p;
    if (!m || !path || !parse_path(path, parent != NULL, p))
        return NULL;
    CGImageMetadataTagRef t = find_path(m, parent, p);
    if (t && !p.qualifier.empty()) {
        CGImageMetadataTagRef found = NULL;
        for (CFIndex i = 0; t->qualifiers && i < CFArrayGetCount(t->qualifiers); i++) {
            CGImageMetadataTagRef q = (CGImageMetadataTagRef)CFArrayGetValueAtIndex(t->qualifiers, i);
            if (IIOUTF8(q->prefix) + ":" + IIOUTF8(q->name) == p.qualifier)
                found = q;
        }
        t = found;
    }
    return (CGImageMetadataTagRef)retained(t);
}

CFStringRef
CGImageMetadataCopyStringValueWithPath(CGImageMetadataRef m, CGImageMetadataTagRef parent, CFStringRef path)
{
    CGImageMetadataTagRef t = CGImageMetadataCopyTagWithPath(m, parent, path);
    if (!t)
        return NULL;
    CFStringRef s = (CFStringRef)retained(IIOTagString(t));
    CFRelease(t);
    return s;
}

bool
CGImageMetadataSetTagWithPath(CGMutableImageMetadataRef m, CGImageMetadataTagRef parent, CFStringRef path, CGImageMetadataTagRef tag)
{
    Path p;
    if (!m || !path || !tag || !tag->prefix || !parse_path(path, parent != NULL, p) || !p.qualifier.empty())
        return false;
    if (!parent && p.steps.size() == 1) {
        /* at the top a tag has its own prefix, which must be registered */
        CFStringRef name = cfstring(p.steps[0].name);
        bool known = CFDictionaryContainsKey(m->namespaces, tag->prefix);
        if (known)
            IIOMetadataPut(m, set_below(NULL, NULL, NULL, name, NULL, p.steps, 1, {NULL, tag}), true);
        CFRelease(name);
        return known;
    }
    return set_path(m, parent, p, {NULL, tag});
}

bool
CGImageMetadataSetValueWithPath(CGMutableImageMetadataRef m, CGImageMetadataTagRef parent, CFStringRef path, CFTypeRef value)
{
    Path p;
    if (!m || !path || !value || !parse_path(path, parent != NULL, p))
        return false;
    if (!p.qualifier.empty())
        return find_path(m, parent, p) == NULL;  /* never sets a qualifier; macOS only says so of a tag it has */
    if (!is_string(value) && !is_array(value) && !is_dict(value) && !is_a(value, CFBooleanGetTypeID()) &&
        !is_a(value, CFNumberGetTypeID()) && !is_a(value, CFNullGetTypeID()))
        return true;  /* nor other kinds of value */
    return set_path(m, parent, p, {value, NULL});
}

bool
CGImageMetadataRemoveTagWithPath(CGMutableImageMetadataRef m, CGImageMetadataTagRef parent, CFStringRef path)
{
    Path p;
    if (!m || !path || !parse_path(path, parent != NULL, p) || !p.qualifier.empty())
        return false;
    CGImageMetadataTagRef t = find_path(m, parent, p);
    if (!t)
        return false;
    if (!parent && p.steps.size() == 1) {
        remove_top(m, t);
        return true;
    }
    p.steps.pop_back();
    CGImageMetadataTagRef in = p.steps.empty() ? parent : find_path(m, parent, p);
    CFTypeRef value;
    if (is_dict(in->value)) {
        CFMutableDictionaryRef d = CFDictionaryCreateMutableCopy(NULL, 0, (CFDictionaryRef)in->value);
        CFDictionaryRemoveValue(d, t->name);
        value = d;
    } else {
        CFMutableArrayRef a = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
        for (CFIndex i = 0; i < CFArrayGetCount((CFArrayRef)in->value); i++)
            if (CFTypeRef item = CFArrayGetValueAtIndex((CFArrayRef)in->value, i); item != t)
                CFArrayAppendValue(a, item);
        value = a;
    }
    CFRelease(in->value);
    in->value = value;
    return true;
}

/* ---- enumeration ----------------------------------------------------------- */

static bool enumerate_children(CFStringRef path, CGImageMetadataTagRef tag, CGImageMetadataTagBlock block, bool recursive);

static bool
enumerate(CFStringRef path, CGImageMetadataTagRef tag, CGImageMetadataTagBlock block, bool recursive)
{
    return block(path, tag) && (!recursive || enumerate_children(path, tag, block, true));
}

static bool
enumerate_children(CFStringRef path, CGImageMetadataTagRef tag, CGImageMetadataTagBlock block, bool recursive)
{
    CFTypeRef value = tag->value;
    bool go = true;
    if (is_dict(value)) {
        for (CFStringRef key : sorted_keys((CFDictionaryRef)value)) {
            CFTypeRef item = CFDictionaryGetValue((CFDictionaryRef)value, key);
            if (!go || !is_tag(item))
                continue;
            CFStringRef p = CFStringCreateWithFormat(NULL, NULL, CFSTR("%@.%@"), path, key);
            go = enumerate(p, (CGImageMetadataTagRef)item, block, recursive);
            CFRelease(p);
        }
    } else if (is_array(value)) {
        for (CFIndex i = 0; go && i < CFArrayGetCount((CFArrayRef)value); i++) {
            CFTypeRef item = CFArrayGetValueAtIndex((CFArrayRef)value, i);
            if (!is_tag(item))
                continue;
            CFStringRef lang = tag->type == kCGImageMetadataTypeAlternateText ? IIOTagLanguage((CGImageMetadataTagRef)item) : NULL;
            CFStringRef p = lang ? CFStringCreateWithFormat(NULL, NULL, CFSTR("%@[%@]"), path, lang)
                                 : CFStringCreateWithFormat(NULL, NULL, CFSTR("%@[%ld]"), path, (long)i);
            go = enumerate(p, (CGImageMetadataTagRef)item, block, recursive);
            CFRelease(p);
        }
    }
    return go;
}

void
CGImageMetadataEnumerateTagsUsingBlock(CGImageMetadataRef m, CFStringRef root, CFDictionaryRef options, CGImageMetadataTagBlock block)
{
    if (!m || !block)
        return;
    bool recursive = options && IIOGetBool(options, kCGImageMetadataEnumerateRecursively);
    if (root && CFStringGetLength(root)) {
        CGImageMetadataTagRef t = CGImageMetadataCopyTagWithPath(m, NULL, root);
        if (t) {
            enumerate_children(root, t, block, recursive);
            CFRelease(t);
        }
        return;
    }
    CFArrayRef tags = CFArrayCreateCopy(NULL, m->tags);  /* the block may change the set */
    for (CFIndex i = 0; i < CFArrayGetCount(tags); i++) {
        CGImageMetadataTagRef t = (CGImageMetadataTagRef)CFArrayGetValueAtIndex(tags, i);
        CFStringRef path = copy_key(t->prefix, t->name);
        bool go = enumerate(path, t, block, recursive);
        CFRelease(path);
        if (!go)
            break;
    }
    CFRelease(tags);
}

/* ---- descriptions ----------------------------------------------------------- */

static CFStringRef
copy_tag_description(CFTypeRef cf)
{
    CGImageMetadataTagRef t = (CGImageMetadataTagRef)cf;
    return CFStringCreateWithFormat(NULL, NULL, CFSTR("<CGImageMetadataTag %p> %@:%@ = %@"), t, t->prefix, t->name, t->value);
}

static CFStringRef
copy_metadata_description(CFTypeRef cf)
{
    CGImageMetadataRef m = (CGImageMetadataRef)cf;
    CFMutableStringRef s = CFStringCreateMutable(NULL, 0);
    CFStringAppendFormat(s, NULL, CFSTR("<CGImageMetadata %p> (\n"), m);
    for (CFIndex i = 0; i < CFArrayGetCount(m->tags); i++) {
        CGImageMetadataTagRef t = (CGImageMetadataTagRef)CFArrayGetValueAtIndex(m->tags, i);
        CFStringAppendFormat(s, NULL, CFSTR("    %@:%@ = %@\n"), t->prefix, t->name, t->value);
    }
    CFStringAppend(s, CFSTR(")"));
    return s;
}
