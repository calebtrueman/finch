/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * XMP packets: RDF/XML to metadata tags and back. The XML is libxml2's to
 * parse, with no entities, DTDs or network; what the RDF means, and the older
 * names of properties ("tiff:Artist" is dc:creator), are read here.
 */
#include "IIOMetadata.h"
#include <libxml/parser.h>
#include <libxml/tree.h>
#include <map>
#include <mutex>

#define RDF_URI "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
#define XML_URI "http://www.w3.org/XML/1998/namespace"

namespace {

/* ---- reading --------------------------------------------------------------- */

/* Properties with another name in the XMP specification; `plain` ones keep the form they came in. */
const struct Alias {
    const char *uri, *name, *prefix, *to;
    bool plain;
} aliases[] = {
    {"http://ns.adobe.com/tiff/1.0/", "Artist", "dc", "creator", false},
    {"http://ns.adobe.com/tiff/1.0/", "Copyright", "dc", "rights", true},
    {"http://ns.adobe.com/tiff/1.0/", "DateTime", "xmp", "ModifyDate", false},
    {"http://ns.adobe.com/tiff/1.0/", "ImageDescription", "dc", "description", false},
    {"http://ns.adobe.com/tiff/1.0/", "Software", "xmp", "CreatorTool", false},
    {"http://ns.adobe.com/exif/1.0/", "DateTimeDigitized", "xmp", "CreateDate", false},
    {"http://ns.adobe.com/photoshop/1.0/", "Author", "dc", "creator", false},
    {"http://ns.adobe.com/photoshop/1.0/", "Caption", "dc", "description", false},
    {"http://ns.adobe.com/photoshop/1.0/", "Copyright", "dc", "rights", false},
    {"http://ns.adobe.com/photoshop/1.0/", "Keywords", "dc", "subject", true},
    {"http://ns.adobe.com/photoshop/1.0/", "Marked", "xmpRights", "Marked", false},
    {"http://ns.adobe.com/photoshop/1.0/", "Title", "dc", "title", false},
    {"http://ns.adobe.com/photoshop/1.0/", "WebStatement", "xmpRights", "WebStatement", false},
    {"http://ns.adobe.com/pdf/1.3/", "Author", "dc", "creator", false},
    {"http://ns.adobe.com/pdf/1.3/", "Title", "dc", "title", false},
    {"http://ns.adobe.com/pdf/1.3/", "Subject", "dc", "description", false},
    {"http://ns.adobe.com/pdf/1.3/", "Creator", "xmp", "CreatorTool", false},
    {"http://ns.adobe.com/pdf/1.3/", "CreationDate", "xmp", "CreateDate", false},
    {"http://ns.adobe.com/xap/1.0/", "Author", "dc", "creator", false},
    {"http://ns.adobe.com/xap/1.0/", "Authors", "dc", "creator", true},
    {"http://ns.adobe.com/xap/1.0/", "Title", "dc", "title", true},
    {"http://ns.adobe.com/xap/1.0/", "Description", "dc", "description", true},
    {"http://ns.adobe.com/xap/1.0/", "Keywords", "dc", "subject", true},
    {"http://ns.adobe.com/xap/1.0/", "Format", "dc", "format", true},
    {"http://ns.adobe.com/xap/1.0/", "Locale", "dc", "language", true},
    {"http://ns.adobe.com/png/1.0/", "Author", "dc", "creator", false},
    {"http://ns.adobe.com/png/1.0/", "Title", "dc", "title", false},
    {"http://ns.adobe.com/png/1.0/", "Software", "xmp", "CreatorTool", false},
    {"http://ns.adobe.com/png/1.0/", "Description", "dc", "description", false},
    {"http://ns.adobe.com/png/1.0/", "Copyright", "dc", "rights", false},
    {"http://ns.adobe.com/png/1.0/", "CreationTime", "xmp", "CreateDate", false},
};

/* Properties that are arrays, even when a packet gives one plain value. */
const struct Shape {
    const char *prefix, *name;
    CGImageMetadataType type;
} shapes[] = {
    {"dc", "contributor", kCGImageMetadataTypeArrayUnordered}, {"dc", "language", kCGImageMetadataTypeArrayUnordered},
    {"dc", "publisher", kCGImageMetadataTypeArrayUnordered},   {"dc", "relation", kCGImageMetadataTypeArrayUnordered},
    {"dc", "subject", kCGImageMetadataTypeArrayUnordered},     {"dc", "type", kCGImageMetadataTypeArrayUnordered},
    {"dc", "creator", kCGImageMetadataTypeArrayOrdered},       {"dc", "date", kCGImageMetadataTypeArrayOrdered},
    {"dc", "title", kCGImageMetadataTypeAlternateText},        {"dc", "description", kCGImageMetadataTypeAlternateText},
    {"dc", "rights", kCGImageMetadataTypeAlternateText},       {"exif", "UserComment", kCGImageMetadataTypeAlternateText},
};

CFStringRef
cfstring(const char *s)
{
    return CFStringCreateWithBytes(NULL, (const UInt8 *)s, (CFIndex)strlen(s), kCFStringEncodingUTF8, false);
}

bool
is_rdf(const xmlNs *ns)
{
    return ns && ns->href && !strcmp((const char *)ns->href, RDF_URI);
}

bool
is_rdf(const xmlNode *n, const char *name)
{
    return n->type == XML_ELEMENT_NODE && is_rdf(n->ns) && !strcmp((const char *)n->name, name);
}

/* An attribute's or element's own text; entity references have none. */
std::string
text_of(const xmlNode *first)
{
    std::string s;
    for (const xmlNode *n = first; n; n = n->next)
        if ((n->type == XML_TEXT_NODE || n->type == XML_CDATA_SECTION_NODE) && n->content)
            s += (const char *)n->content;
    return s;
}

const xmlNode *
first_element(const xmlNode *n)
{
    for (n = n ? n->children : NULL; n && n->type != XML_ELEMENT_NODE; n = n->next)
        ;
    return n;
}

const xmlNode *
next_element(const xmlNode *n)
{
    for (n = n->next; n && n->type != XML_ELEMENT_NODE; n = n->next)
        ;
    return n;
}

/* The prefix tags of a namespace get: the usual one, or the packet's. */
CFStringRef
copy_prefix(const xmlNs *ns, CFStringRef uri)
{
    static const char *const usual[][2] = {
        {"http://ns.adobe.com/xap/1.0/mm/", "xmpMM"},
        {"http://ns.adobe.com/xap/1.0/bj/", "xmpBJ"},
        {"http://ns.adobe.com/xap/1.0/sType/ResourceEvent#", "stEvt"},
        {"http://ns.adobe.com/xap/1.0/sType/ResourceRef#", "stRef"},
        {"http://ns.adobe.com/xap/1.0/sType/Dimensions#", "stDim"},
        {"http://ns.adobe.com/pdf/1.3/", "pdf"},
    };
    CGImageMetadataTagRef t = CGImageMetadataTagCreate(uri, NULL, CFSTR("x"), kCGImageMetadataTypeString, CFSTR(""));
    CFStringRef p = t ? CGImageMetadataTagCopyPrefix(t) : NULL;
    if (t)
        CFRelease(t);
    if (p)
        return p;
    for (auto &u : usual)
        if (!strcmp(u[0], (const char *)ns->href))
            return cfstring(u[1]);
    return cfstring(ns->prefix ? (const char *)ns->prefix : "ns");
}

/* What an element or attribute says a property's value is. */
struct Value {
    CFTypeRef value = NULL;  /* owned */
    CGImageMetadataType type = kCGImageMetadataTypeString;
    CFMutableArrayRef qualifiers = NULL;

    Value() = default;
    Value(const Value &) = delete;
    Value &operator=(const Value &) = delete;
    ~Value()
    {
        if (value)
            CFRelease(value);
        if (qualifiers)
            CFRelease(qualifiers);
    }
    void qualify(CGImageMetadataTagRef q)
    {
        if (!qualifiers)
            qualifiers = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
        if (q) {
            CFArrayAppendValue(qualifiers, q);
            CFRelease(q);
        }
    }
};

CGImageMetadataTagRef
make_tag(const xmlNs *ns, CFStringRef name, Value &v)
{
    CFStringRef uri = cfstring((const char *)ns->href);
    if (!uri)
        return NULL;
    CFStringRef prefix = copy_prefix(ns, uri);
    CGImageMetadataTagRef t = prefix && name ? IIOTagCreate(uri, prefix, name, v.type, v.value, NULL) : NULL;
    if (t && v.qualifiers)
        t->qualifiers = (CFArrayRef)CFRetain(v.qualifiers);
    if (prefix)
        CFRelease(prefix);
    CFRelease(uri);
    return t;
}

CGImageMetadataTagRef
make_text_tag(const xmlNs *ns, const char *name, const std::string &text)
{
    Value v;
    v.value = cfstring(text.c_str());
    CFStringRef n = cfstring(name);
    CGImageMetadataTagRef t = v.value && n ? make_tag(ns, n, v) : NULL;
    if (n)
        CFRelease(n);
    return t;
}

bool read_value(const xmlNode *n, Value &out, bool item, int depth);

/* The fields of a structure: a node's child elements and its property attributes. */
void
read_fields(const xmlNode *n, Value &out, int depth)
{
    std::vector<CGImageMetadataTagRef> fields;
    CFTypeRef value = NULL;
    for (const xmlAttr *a = n->properties; a; a = a->next) {
        if (!a->ns)
            continue;
        if (is_rdf(a->ns)) {
            if (!strcmp((const char *)a->name, "value") && !value)
                value = cfstring(text_of(a->children).c_str());
            continue;
        }
        if (strcmp((const char *)a->ns->href, XML_URI))
            if (CGImageMetadataTagRef t = make_text_tag(a->ns, (const char *)a->name, text_of(a->children)))
                fields.push_back(t);
    }
    for (const xmlNode *c = first_element(n); c; c = next_element(c)) {
        Value v;
        if (!c->ns || !read_value(c, v, false, depth + 1))
            continue;
        if (is_rdf(c, "value")) {
            if (!value)
                value = CFRetain(v.value), out.type = v.type;
            continue;
        }
        CFStringRef name = cfstring((const char *)c->name);
        if (CGImageMetadataTagRef t = make_tag(c->ns, name, v))
            fields.push_back(t);
        CFRelease(name);
    }
    if (value) {  /* with an rdf:value the rest are its qualifiers */
        out.value = value;
        for (CGImageMetadataTagRef t : fields)
            out.qualify(t);
        return;
    }
    CFMutableDictionaryRef d = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    for (CGImageMetadataTagRef t : fields) {
        CFDictionaryAddValue(d, t->name, t);
        CFRelease(t);
    }
    out.value = d;
    out.type = kCGImageMetadataTypeStructure;
}

void
read_array(const xmlNode *list, Value &out, int depth)
{
    CFMutableArrayRef a = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    bool languages = true;
    for (const xmlNode *li = first_element(list); li; li = next_element(li)) {
        Value v;
        if (!is_rdf(li, "li") || !read_value(li, v, true, depth + 1))
            continue;
        CFStringRef name = CFStringCreateWithFormat(NULL, NULL, CFSTR("[%ld]"), (long)CFArrayGetCount(a));
        /* items have the array's own namespace, which is its element's */
        const xmlNs *ns = list->parent ? list->parent->ns : NULL;
        CGImageMetadataTagRef t = ns ? make_tag(ns, name, v) : NULL;
        CFRelease(name);
        if (!t)
            continue;
        languages &= IIOTagLanguage(t) != NULL;
        CFArrayAppendValue(a, t);
        CFRelease(t);
    }
    out.value = a;
    out.type = is_rdf(list, "Seq")   ? kCGImageMetadataTypeArrayOrdered
               : is_rdf(list, "Bag") ? kCGImageMetadataTypeArrayUnordered
               : languages && CFArrayGetCount(a) ? kCGImageMetadataTypeAlternateText
                                                 : kCGImageMetadataTypeAlternateArray;
}

/* The value of a property element, or of an rdf:li (`item`); false for one macOS leaves out. */
bool
read_value(const xmlNode *n, Value &out, bool item, int depth)
{
    if (depth > 64)
        return false;
    bool resource_type = false, properties = false;
    std::string resource;
    for (const xmlAttr *a = n->properties; a; a = a->next) {
        std::string text = text_of(a->children);
        if (!a->ns)
            continue;
        if (is_rdf(a->ns)) {
            std::string name = (const char *)a->name;
            if (name == "parseType")
                resource_type = text == "Resource";
            else if (name == "resource")
                resource = text;
            else if (name == "value")
                properties = true;
        } else if (!strcmp((const char *)a->ns->href, XML_URI)) {
            if (!strcmp((const char *)a->name, "lang")) {
                CFStringRef s = cfstring(text.c_str());
                out.qualify(s ? IIOTagCreate(IIOKnownNamespace("xml"), CFSTR("xml"), CFSTR("lang"), kCGImageMetadataTypeString, s, NULL)
                              : NULL);
                if (s)
                    CFRelease(s);
            }
        } else {
            properties = true;
        }
    }
    const xmlNode *c = first_element(n);
    if (resource_type) {
        read_fields(n, out, depth);
    } else if (c && (is_rdf(c, "Seq") || is_rdf(c, "Bag") || is_rdf(c, "Alt"))) {
        read_array(c, out, depth);
    } else if (c && is_rdf(c, "Description")) {
        read_fields(c, out, depth);
    } else if (c) {
        return false;
    } else if (properties) {
        if (!text_of(n->children).empty())
            return false;
        read_fields(n, out, depth);
    } else {
        std::string text = resource.empty() ? text_of(n->children) : resource;
        if (text.empty() && !item)
            return false;
        out.value = cfstring(text.c_str());
    }
    return out.value != NULL;
}

const Alias *
find_alias(const xmlNs *ns, const xmlChar *name)
{
    for (const Alias &a : aliases)
        if (!strcmp(a.uri, (const char *)ns->href) && !strcmp(a.name, (const char *)name))
            return &a;
    return NULL;
}

/* A top-level property under its present name and in its usual form. */
void
add_property(CGMutableImageMetadataRef m, const xmlNs *ns, const char *name, Value &v)
{
    const Alias *alias = find_alias(ns, BAD_CAST name);
    std::string prefix;
    xmlNs renamed = {};
    std::string uri;
    if (alias) {
        name = alias->to;
        uri = IIOUTF8(IIOKnownNamespace(alias->prefix));
        renamed.href = BAD_CAST uri.c_str();
        renamed.prefix = BAD_CAST alias->prefix;
        ns = &renamed;
        prefix = alias->prefix;
    } else {
        CFStringRef u = cfstring((const char *)ns->href), p = u ? copy_prefix(ns, u) : NULL;
        prefix = IIOUTF8(p);
        if (p)
            CFRelease(p);
        if (u)
            CFRelease(u);
    }
    if (v.type == kCGImageMetadataTypeString && !(alias && alias->plain)) {
        for (const Shape &s : shapes) {
            if (prefix != s.prefix || strcmp(name, s.name))
                continue;
            bool text = s.type == kCGImageMetadataTypeAlternateText;
            if (text && !v.qualifiers)
                v.qualify(IIOTagCreate(IIOKnownNamespace("xml"), CFSTR("xml"), CFSTR("lang"), kCGImageMetadataTypeString,
                                       CFSTR("x-default"), NULL));
            CGImageMetadataTagRef one = make_tag(ns, CFSTR("[0]"), v);
            if (!one)
                return;
            CFRelease(v.value);
            v.value = CFArrayCreate(NULL, (const void **)&one, 1, &kCFTypeArrayCallBacks);
            CFRelease(one);
            v.type = s.type;
            if (v.qualifiers)
                CFRelease(v.qualifiers), v.qualifiers = NULL;
        }
    }
    CFStringRef n = cfstring(name);
    if (n)
        IIOMetadataPut(m, make_tag(ns, n, v), false);
    if (n)
        CFRelease(n);
}

const xmlNode *
find_rdf(const xmlNode *n)
{
    /* directly, or in x:xmpmeta */
    for (int depth = 0; n && depth < 3; depth++) {
        if (is_rdf(n, "RDF"))
            return n;
        n = first_element(n);
    }
    return NULL;
}

} // namespace

bool
IIOMetadataReadXMP(CGMutableImageMetadataRef m, const char *p, size_t n, bool lenient)
{
    static std::once_flag once;
    std::call_once(once, xmlInitParser);
    while (n && !p[n - 1])
        n--;
    size_t skip = 0;  /* white space, which may not come before an XML declaration */
    while (skip < n && strchr(" \t\r\n", p[skip]) && p[skip])
        skip++;
    p += skip, n -= skip;
    if (!n || n > INT_MAX)
        return false;
    xmlParserCtxtPtr ctxt = xmlNewParserCtxt();
    if (!ctxt)
        return false;
    xmlDocPtr doc = xmlCtxtReadMemory(ctxt, p, (int)n, NULL, NULL,
                                      XML_PARSE_NONET | XML_PARSE_NOERROR | XML_PARSE_NOWARNING | (lenient ? XML_PARSE_RECOVER : 0));
    bool good = doc && (lenient || (ctxt->wellFormed && ctxt->nsWellFormed));
    xmlFreeParserCtxt(ctxt);
    const xmlNode *rdf = good ? find_rdf(xmlDocGetRootElement(doc)) : NULL;
    bool any = false;
    /* present names first: they win over older ones */
    for (int older = 0; older < 2; older++) {
        for (const xmlNode *d = first_element(rdf); d; d = next_element(d)) {
            if (!is_rdf(d, "Description"))
                continue;
            for (const xmlAttr *a = d->properties; a; a = a->next) {
                if (!a->ns || is_rdf(a->ns) || !strcmp((const char *)a->ns->href, XML_URI) || (find_alias(a->ns, a->name) != NULL) != older)
                    continue;
                Value v;
                v.value = cfstring(text_of(a->children).c_str());
                if (v.value)
                    add_property(m, a->ns, (const char *)a->name, v), any = true;
            }
            for (const xmlNode *c = first_element(d); c; c = next_element(c)) {
                Value v;
                if (c->ns && !is_rdf(c->ns) && (find_alias(c->ns, c->name) != NULL) == older && read_value(c, v, false, 0))
                    add_property(m, c->ns, (const char *)c->name, v), any = true;
            }
        }
    }
    if (doc)
        xmlFreeDoc(doc);
    /* Photoshop's name for when a picture was taken, unless both are given */
    CGImageMetadataTagRef taken = IIOMetadataFind(m, "exif", "DateTimeOriginal");
    if (taken && !IIOMetadataFind(m, "photoshop", "DateCreated")) {
        IIOMetadataPut(m, CGImageMetadataTagCreate(IIOKnownNamespace("photoshop"), CFSTR("photoshop"), CFSTR("DateCreated"),
                                                   kCGImageMetadataTypeDefault, IIOTagString(taken)), false);
        CGImageMetadataRemoveTagWithPath(m, NULL, CFSTR("exif:DateTimeOriginal"));
    }
    return any;
}

CGImageMetadataRef
CGImageMetadataCreateFromXMPData(CFDataRef data)
{
    if (!data)
        return NULL;
    CGMutableImageMetadataRef m = CGImageMetadataCreateMutable();
    if (m && !IIOMetadataReadXMP(m, (const char *)CFDataGetBytePtr(data), (size_t)CFDataGetLength(data), true)) {
        CFRelease(m);
        return NULL;
    }
    if (m)
        CGImageMetadataSetValueWithPath(m, NULL, CFSTR("iio:hasXMP"), CFSTR("True"));
    return m;
}

/* ---- writing ------------------------------------------------------------------ */

namespace {

std::string
escaped(CFStringRef s, bool attribute)
{
    std::string out;
    for (char c : IIOUTF8(s)) {
        switch (c) {
        case '&': out += "&amp;"; break;
        case '<': out += "&lt;"; break;
        case '>': out += "&gt;"; break;
        case '\r': out += "&#xD;"; break;
        case '"':
            out += attribute ? "&quot;" : "\"";
            break;
        case '\n':
        case '\t':
            if (attribute)
                out += c == '\n' ? "&#xA;" : "&#x9;";
            else
                out += c;
            break;
        default:
            if ((unsigned char)c >= 0x20)  /* XML has no place for other control characters */
                out += c;
        }
    }
    return out;
}

struct XMPWriter {
    std::map<std::string, std::string> prefixes;  /* URI -> the prefix used here */
    std::vector<std::pair<std::string, std::string>> declared;
    std::string out;

    /* The prefix a tag's namespace has in this document, declaring it if need be. */
    std::string prefix(CGImageMetadataTagRef t)
    {
        std::string uri = IIOUTF8(t->xmlns), want = IIOUTF8(t->prefix);
        auto it = prefixes.find(uri);
        if (it != prefixes.end())
            return it->second;
        CGImageMetadataTagRef known = CGImageMetadataTagCreate(t->xmlns, NULL, CFSTR("x"), kCGImageMetadataTypeString, CFSTR(""));
        if (known && known->prefix)
            want = IIOUTF8(known->prefix);
        if (known)
            CFRelease(known);
        if (uri == XML_URI)
            return prefixes[uri] = "xml";
        if (!name_ok(want) || want == "xml" || want == "xmlns" || want == "rdf")
            want = "ns";
        std::string p = want;
        for (int i = 1; taken(p); i++)
            p = want + std::to_string(i);
        declared.push_back({p, uri});
        return prefixes[uri] = p;
    }
    bool taken(const std::string &p) const
    {
        for (auto &d : declared)
            if (d.first == p)
                return true;
        return false;
    }
    static bool name_ok(const std::string &s) { return !s.empty() && !xmlValidateNCName(BAD_CAST s.c_str(), 0); }

    void line(int depth, const std::string &s) { out.append((size_t)depth * 3, ' ').append(s).append("\n"); }

    /* <name...>value</name>, over as many lines as it needs */
    void element(int depth, const std::string &name, CFTypeRef value, CGImageMetadataType type, CFArrayRef qualifiers)
    {
        if (!value || depth > 200)
            return;
        std::string attrs;
        std::vector<CGImageMetadataTagRef> others;
        for (CFIndex i = 0; qualifiers && i < CFArrayGetCount(qualifiers); i++) {
            CGImageMetadataTagRef q = (CGImageMetadataTagRef)CFArrayGetValueAtIndex(qualifiers, i);
            if (prefix(q) == "xml" && CFEqual(q->name, CFSTR("lang")) && IIOTagString(q))
                attrs += " xml:lang=\"" + escaped(IIOTagString(q), true) + "\"";
            else if (prefix(q) != "xml")
                others.push_back(q);
        }
        if (!others.empty()) {
            line(depth, "<" + name + attrs + " rdf:parseType=\"Resource\">");
            element(depth + 1, "rdf:value", value, type, NULL);
            for (CGImageMetadataTagRef q : others)
                tag(depth + 1, q);
            line(depth, "</" + name + ">");
            return;
        }
        CFTypeID id = CFGetTypeID(value);
        if (id == CFArrayGetTypeID()) {
            const char *list = type == kCGImageMetadataTypeArrayUnordered ? "rdf:Bag"
                               : type == kCGImageMetadataTypeAlternateArray || type == kCGImageMetadataTypeAlternateText ? "rdf:Alt"
                                                                                                                        : "rdf:Seq";
            CFIndex n = CFArrayGetCount((CFArrayRef)value);
            line(depth, "<" + name + attrs + ">");
            line(depth + 1, std::string("<") + list + (n ? ">" : "/>"));
            for (CFIndex i = 0; i < n; i++)
                any(depth + 2, "rdf:li", CFArrayGetValueAtIndex((CFArrayRef)value, i));
            if (n)
                line(depth + 1, std::string("</") + list + ">");
            line(depth, "</" + name + ">");
        } else if (id == CFDictionaryGetTypeID()) {
            CFIndex n = CFDictionaryGetCount((CFDictionaryRef)value);
            std::vector<const void *> items((size_t)n);
            CFDictionaryGetKeysAndValues((CFDictionaryRef)value, NULL, items.data());
            std::map<std::string, CGImageMetadataTagRef> fields;
            for (const void *item : items)
                if (CFGetTypeID(item) == CGImageMetadataTagGetTypeID())
                    fields[IIOUTF8(((CGImageMetadataTagRef)item)->name)] = (CGImageMetadataTagRef)item;
            line(depth, "<" + name + attrs + " rdf:parseType=\"Resource\"" + (fields.empty() ? "/>" : ">"));
            for (auto &f : fields)
                tag(depth + 1, f.second);
            if (!fields.empty())
                line(depth, "</" + name + ">");
        } else {
            CFStringRef s = id == CFStringGetTypeID() ? (CFStringRef)CFRetain(value)
                            : id == CFNumberGetTypeID() || id == CFBooleanGetTypeID()
                                ? CFStringCreateWithFormat(NULL, NULL, CFSTR("%@"), value)
                                : NULL;
            if (!s)
                return;
            std::string text = escaped(s, false);
            line(depth, text.empty() ? "<" + name + attrs + "/>" : "<" + name + attrs + ">" + text + "</" + name + ">");
            CFRelease(s);
        }
    }

    /* an array's item: a tag, or a value a caller put there */
    void any(int depth, const std::string &name, CFTypeRef item)
    {
        if (CFGetTypeID(item) == CGImageMetadataTagGetTypeID()) {
            CGImageMetadataTagRef t = (CGImageMetadataTagRef)item;
            element(depth, name, t->value, t->type, t->qualifiers);
        } else {
            element(depth, name, item, kCGImageMetadataTypeDefault, NULL);
        }
    }

    void tag(int depth, CGImageMetadataTagRef t)
    {
        std::string name = IIOUTF8(t->name);
        size_t colon = name.find(':');
        if (colon != std::string::npos)
            name = name.substr(colon + 1);
        if (t->xmlns && name_ok(name))
            element(depth, prefix(t) + ":" + name, t->value, t->type, t->qualifiers);
    }
};

} // namespace

std::string
IIOMetadataWriteXMP(CGImageMetadataRef m, bool packet)
{
    CFIndex n = CFArrayGetCount(m->tags);
    if (!n)
        return "";
    /* properties of one namespace go together, in the order the namespaces came */
    XMPWriter w;
    std::vector<std::string> order;
    std::map<std::string, std::vector<CGImageMetadataTagRef>> groups;
    for (CFIndex i = 0; i < n; i++) {
        CGImageMetadataTagRef t = (CGImageMetadataTagRef)CFArrayGetValueAtIndex(m->tags, i);
        std::string uri = IIOUTF8(t->xmlns);
        if (groups.find(uri) == groups.end())
            order.push_back(uri), w.prefix(t);
        groups[uri].push_back(t);
    }
    for (const std::string &uri : order)
        for (CGImageMetadataTagRef t : groups[uri])
            w.tag(3, t);
    std::string s = "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\" x:xmptk=\"XMP Core 6.0.0\">\n"
                    "   <rdf:RDF xmlns:rdf=\"" RDF_URI "\">\n"
                    "      <rdf:Description rdf:about=\"\"";
    for (auto &d : w.declared) {
        CFStringRef uri = CFStringCreateWithBytes(NULL, (const UInt8 *)d.second.data(), (CFIndex)d.second.size(), kCFStringEncodingUTF8, false);
        s += "\n            xmlns:" + d.first + "=\"" + escaped(uri, true) + "\"";
        CFRelease(uri);
    }
    s += ">\n" + w.out + "      </rdf:Description>\n   </rdf:RDF>\n</x:xmpmeta>\n";
    if (!packet)
        return s;
    /* room for an editor to change the packet where it is */
    std::string padding;
    for (int i = 0; i < 20; i++)
        padding.append(100, ' ').append("\n");
    return "<?xpacket begin=\"\xEF\xBB\xBF\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>\n" + s + padding + "<?xpacket end=\"w\"?>";
}

CFDataRef
CGImageMetadataCreateXMPData(CGImageMetadataRef m, CFDictionaryRef options)
{
    (void)options;
    std::string s = m ? IIOMetadataWriteXMP(m, false) : "";
    return s.empty() ? NULL : CFDataCreate(NULL, (const UInt8 *)s.data(), (CFIndex)s.size());
}
