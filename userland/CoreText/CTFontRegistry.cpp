/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The fonts CoreText knows: those registered in this process (CTFontManager,
 * and fonts made from CGFonts), the app's own (ATSApplicationFontsPath), and the
 * installed ones under the system, local and user font directories (or
 * FINCH_FONT_DIRS), indexed once by
 * PostScript, full and family name. Apple's font names that match no font
 * resolve to the open fonts Finch ships (../fonts/FinchFonts.h).
 */
#include "CTRegistry.h"
#include "../fonts/FinchFonts.h"
#include <objc/runtime.h>
#include <algorithm>
#include <dirent.h>
#include <limits.h>
#include <math.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#include <map>

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static std::map<std::string, CGFontRef> *registered;  /* PostScript name -> font */
static std::map<std::string, std::string> *registered_full, *registered_family; /* name -> PostScript name */
static std::vector<CTInstalledFont> *installed;
static std::map<std::string, std::string> *registered_path; /* PostScript name -> file, registered from a URL */

static std::string
utf8(CFStringRef s)
{
    char buf[512];
    return s && CFStringGetCString(s, buf, sizeof buf, kCFStringEncodingUTF8) ? buf : "";
}

/* A string from a font's name table, in English where the font has it: Windows US English,
   Unicode, Mac English (Roman), then another language (fonts list theirs in any order). */
static std::string
name_from_table(const uint8_t *t, size_t len, uint16_t want)
{
    if (len < 6)
        return "";
    uint16_t records = ct_be16(t + 2), storage = ct_be16(t + 4);
    std::string best;
    int best_rank = -1;
    for (uint16_t r = 0; r < records && 6 + 12 * (size_t)(r + 1) <= len; r++) {
        const uint8_t *e = t + 6 + 12 * r;
        if (ct_be16(e + 6) != want)
            continue;
        size_t length = ct_be16(e + 8), offset = ct_be16(e + 10);
        if (storage + offset + length > len)
            continue;
        uint16_t platform = ct_be16(e), encoding = ct_be16(e + 2), language = ct_be16(e + 4);
        int rank = platform == 3 ? (language == 0x0409 ? 4 : 1) : platform == 0 ? 3
                 : platform == 1 && encoding == 0 ? (language == 0 ? 2 : 0) : -1;
        if (rank <= best_rank)
            continue;
        const uint8_t *s = t + storage + offset;
        std::string out;
        if (platform == 1) {
            out.assign((const char *)s, length);
        } else {
            for (size_t k = 0; k + 1 < length; k += 2)
                out += s[k] ? '?' : (char)s[k + 1];
        }
        best = out, best_rank = rank;
    }
    return best;
}

/* A name-table string of a face of a font file's bytes. */
static std::string
name_from_bytes(const uint8_t *d, size_t n, uint32_t face, uint16_t want)
{
    size_t base = finch_font_face_offset(d, n, face);
    if (base == SIZE_MAX)
        return "";
    uint16_t count = ct_be16(d + base + 4);
    for (uint16_t i = 0; i < count && base + 12 + 16 * (size_t)(i + 1) <= n; i++) {
        const uint8_t *rec = d + base + 12 + 16 * i;
        if (ct_be32(rec) != 'name')
            continue;
        size_t off = ct_be32(rec + 8), len = ct_be32(rec + 12);
        if (off + len > n || len < 6)
            return "";
        return name_from_table(d + off, len, want);
    }
    return "";
}

static void
scan(const std::string &dir, int depth)
{
    DIR *d = opendir(dir.c_str());
    if (!d)
        return;
    while (struct dirent *e = readdir(d)) {
        if (e->d_name[0] == '.')
            continue;
        std::string path = dir + "/" + e->d_name;
        struct stat st;
        if (stat(path.c_str(), &st))
            continue;
        if (S_ISDIR(st.st_mode)) {
            if (depth < 3)
                scan(path, depth + 1);
            continue;
        }
        const char *dot = strrchr(e->d_name, '.');
        if (!dot || (strcasecmp(dot, ".ttf") && strcasecmp(dot, ".otf") && strcasecmp(dot, ".ttc")))
            continue;
        int fd = open(path.c_str(), O_RDONLY | O_CLOEXEC);
        if (fd < 0)
            continue;
        /* mapped whole: a collection's later faces keep their names anywhere in the file */
        void *map = st.st_size > 0 ? mmap(NULL, (size_t)st.st_size, PROT_READ, MAP_PRIVATE, fd, 0) : MAP_FAILED;
        close(fd);
        if (map == MAP_FAILED)
            continue;
        const uint8_t *buf = (const uint8_t *)map;
        size_t got = (size_t)st.st_size;
        uint32_t faces = finch_font_face_count(buf, got);
        for (uint32_t i = 0; i < faces; i++) {
            CTInstalledFont f;
            f.path = path;
            f.face = i;
            f.postscript = name_from_bytes(buf, got, i, 6);
            f.full = name_from_bytes(buf, got, i, 4);
            f.family = name_from_bytes(buf, got, i, 16);
            if (f.family.empty())
                f.family = name_from_bytes(buf, got, i, 1);
            f.style = name_from_bytes(buf, got, i, 17);
            if (f.style.empty())
                f.style = name_from_bytes(buf, got, i, 2);
            if (!f.postscript.empty())
                installed->push_back(f);
        }
        munmap(map, got);
    }
    closedir(d);
}

/* An app's own fonts: the folder its Info.plist names under ATSApplicationFontsPath,
   relative to its Resources, which macOS makes available to the app alone. */
static std::string
app_fonts_dir(void)
{
    CFBundleRef main = CFBundleGetMainBundle();
    CFTypeRef rel = main ? CFBundleGetValueForInfoDictionaryKey(main, CFSTR("ATSApplicationFontsPath")) : NULL;
    if (!rel || CFGetTypeID(rel) != CFStringGetTypeID())
        return "";
    CFURLRef resources = CFBundleCopyResourcesDirectoryURL(main);
    if (!resources)
        return "";
    char base[1024];
    bool ok = CFURLGetFileSystemRepresentation(resources, true, (UInt8 *)base, sizeof base);
    CFRelease(resources);
    std::string r = utf8((CFStringRef)rel);
    if (!ok || r.empty())
        return "";
    return r[0] == '/' ? r : std::string(base) + "/" + r;
}

static void
index_installed(void)
{
    installed = new std::vector<CTInstalledFont>();
    std::string app = app_fonts_dir();
    if (!app.empty())
        scan(app, 0);
    for (const std::string &dir : finch_font_dirs())
        scan(dir, 0);
}

const std::vector<CTInstalledFont> &
CTInstalledFonts(void)
{
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, index_installed);
    return *installed;
}

void
CTFontRegistryAddGraphicsFont(CGFontRef font)
{
    CFStringRef ps = CGFontCopyPostScriptName(font);
    std::string name = utf8(ps);
    if (ps)
        CFRelease(ps);
    if (name.empty())
        return;
    /* Its full and family names too, as installed fonts are found by them. */
    std::string full, family;
    if (CFDataRef t = CGFontCopyTableForTag(font, 'name')) {
        full = name_from_table(CFDataGetBytePtr(t), (size_t)CFDataGetLength(t), 4);
        family = name_from_table(CFDataGetBytePtr(t), (size_t)CFDataGetLength(t), 16);
        if (family.empty())
            family = name_from_table(CFDataGetBytePtr(t), (size_t)CFDataGetLength(t), 1);
        CFRelease(t);
    }
    pthread_mutex_lock(&lock);
    if (!registered) {
        registered = new std::map<std::string, CGFontRef>();
        registered_full = new std::map<std::string, std::string>();
        registered_family = new std::map<std::string, std::string>();
    }
    if (!registered->count(name))
        (*registered)[name] = (CGFontRef)CFRetain(font);
    if (!full.empty() && !registered_full->count(full))
        (*registered_full)[full] = name;
    if (!family.empty() && !registered_family->count(family))
        (*registered_family)[family] = name;
    pthread_mutex_unlock(&lock);
}

bool
CTFontRegistryRemoveGraphicsFont(CGFontRef font)
{
    CFStringRef ps = CGFontCopyPostScriptName(font);
    std::string name = utf8(ps);
    if (ps)
        CFRelease(ps);
    pthread_mutex_lock(&lock);
    bool found = false;
    if (registered) {
        auto it = registered->find(name);
        if (it != registered->end()) {
            CFRelease(it->second);
            registered->erase(it);
            found = true;
        }
    }
    pthread_mutex_unlock(&lock);
    return found;
}

void
CTFontRegistrySetURL(CGFontRef font, CFURLRef url)
{
    char path[PATH_MAX];
    CFStringRef ps = font ? CGFontCopyPostScriptName(font) : NULL;
    std::string name = utf8(ps);
    if (ps)
        CFRelease(ps);
    if (name.empty() || !url || !CFURLGetFileSystemRepresentation(url, true, (UInt8 *)path, sizeof(path)))
        return;
    pthread_mutex_lock(&lock);
    if (!registered_path)
        registered_path = new std::map<std::string, std::string>();
    (*registered_path)[name] = path;
    pthread_mutex_unlock(&lock);
}

/* The file a font by this PostScript name comes from: registered from a URL, or installed. */
CFURLRef
CTFontRegistryCopyURL(CFStringRef postscriptName)
{
    std::string n = utf8(postscriptName), path;
    if (n.empty())
        return NULL;
    pthread_mutex_lock(&lock);
    if (registered_path) {
        auto it = registered_path->find(n);
        if (it != registered_path->end())
            path = it->second;
    }
    pthread_mutex_unlock(&lock);
    if (path.empty())
        for (auto &f : CTInstalledFonts())
            if (f.postscript == n) {
                path = f.path;
                break;
            }
    return path.empty() ? NULL
                        : CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path.c_str(), (CFIndex)path.size(), false);
}

std::vector<std::string>
CTFontRegistryRegisteredNames(void)
{
    std::vector<std::string> out;
    pthread_mutex_lock(&lock);
    if (registered)
        for (auto &kv : *registered)
            out.push_back(kv.first);
    pthread_mutex_unlock(&lock);
    return out;
}

/* An installed face: its file, or for a collection's later face that face as a file of its own. */
static char installed_key;

bool
CTFontRegistryIsInstalledFont(CGFontRef font)
{
    return font && objc_getAssociatedObject((id)font, &installed_key);
}

static CGFontRef
load_font_at(const CTInstalledFont &face)
{
    CGDataProviderRef p = CGDataProviderCreateWithFilename(face.path.c_str());
    if (p && face.face) {
        CFDataRef all = CGDataProviderCopyData(p);
        CFRelease(p);
        p = NULL;
        std::vector<uint8_t> one = all ? finch_font_face_file(CFDataGetBytePtr(all), (size_t)CFDataGetLength(all), face.face)
                                       : std::vector<uint8_t>();
        if (all)
            CFRelease(all);
        if (!one.empty()) {
            CFDataRef data = CFDataCreate(NULL, one.data(), (CFIndex)one.size());
            p = CGDataProviderCreateWithCFData(data);
            CFRelease(data);
        }
    }
    CGFontRef f = p ? CGFontCreateWithDataProvider(p) : NULL;
    if (p)
        CFRelease(p);
    return f;
}

/* The same, keeping the fonts used last: programs make the same few again and again, and
   reading a file of megabytes each time is slow. */
static CGFontRef
font_at(const CTInstalledFont &face)
{
    struct Kept {
        std::string path;
        decltype(face.face) index;
        CGFontRef font;
    };
    static pthread_mutex_t kept_lock = PTHREAD_MUTEX_INITIALIZER;
    static std::vector<Kept> *kept = new std::vector<Kept>;   /* the latest at the end */
    pthread_mutex_lock(&kept_lock);
    for (size_t i = 0; i < kept->size(); i++) {
        if ((*kept)[i].index != face.face || (*kept)[i].path != face.path)
            continue;
        std::rotate(kept->begin() + (ptrdiff_t)i, kept->begin() + (ptrdiff_t)i + 1, kept->end());
        CGFontRef f = (CGFontRef)CFRetain(kept->back().font);
        pthread_mutex_unlock(&kept_lock);
        return f;
    }
    pthread_mutex_unlock(&kept_lock);
    CGFontRef f = load_font_at(face);
    if (!f)
        return NULL;
    objc_setAssociatedObject((id)f, &installed_key, (id)kCFBooleanTrue, OBJC_ASSOCIATION_ASSIGN);
    CGFontFinchSetHeights(f, finch_font_heights(face.postscript.c_str(), NULL));
    CGFontRef old = NULL;
    pthread_mutex_lock(&kept_lock);
    if (kept->size() >= 16) {
        old = kept->front().font;
        kept->erase(kept->begin());
    }
    kept->push_back({face.path, face.face, (CGFontRef)CFRetain(f)});
    pthread_mutex_unlock(&kept_lock);
    if (old)
        CFRelease(old);
    return f;
}

CGFontRef
CTFontRegistryFaceAs(CGFontRef font, const char *asked)
{
    CFStringRef name = CGFontCopyPostScriptName(font);
    std::string postscript = utf8(name);
    if (name)
        CFRelease(name);
    /* (an Inter that an app brought is itself; only the system's stands for SF) */
    const struct FinchFontHeights *heights = postscript.empty() ? NULL
                                             : CTFontRegistryIsInstalledFont(font) ? finch_font_heights(postscript.c_str(), asked)
                                             : asked                               ? finch_apple_font_heights(asked)
                                                                                   : NULL;
    if (!heights || finch_font_same_heights(heights, CGFontFinchGetHeights(font)))
        return font;
    /* a font of its own, made once: only a handful of faces stand for several fonts */
    static pthread_mutex_t made_lock = PTHREAD_MUTEX_INITIALIZER;
    static std::map<std::pair<std::string, const struct FinchFontHeights *>, CGFontRef> *made =
        new std::map<std::pair<std::string, const struct FinchFontHeights *>, CGFontRef>;
    pthread_mutex_lock(&made_lock);
    CGFontRef &as = (*made)[{postscript, heights}];
    if (!as) {
        CFDataRef data = CGFontFinchCopyData(font, NULL, NULL, 0);
        CGDataProviderRef provider = data ? CGDataProviderCreateWithCFData(data) : NULL;
        as = provider ? CGFontCreateWithDataProvider(provider) : NULL;
        if (provider)
            CFRelease(provider);
        if (data)
            CFRelease(data);
        if (as) {
            if (CTFontRegistryIsInstalledFont(font))
                objc_setAssociatedObject((id)as, &installed_key, (id)kCFBooleanTrue, OBJC_ASSOCIATION_ASSIGN);
            CGFontFinchSetHeights(as, heights);
        }
    }
    CGFontRef out = as ? (CGFontRef)CFRetain(as) : NULL;
    pthread_mutex_unlock(&made_lock);
    if (!out)
        return font;
    CFRelease(font);
    return out;
}

/* (CoreText compares font names ignoring case) */
static bool
same_name(const std::string &a, const std::string &b)
{
    return a.size() == b.size() && !strcasecmp(a.c_str(), b.c_str());
}

static CGFontRef copy_named_exactly(const std::string &n, bool (*same)(const std::string &, const std::string &));

/* A registered or installed font by PostScript, full or family name: as it is written, or in another case. */
static CGFontRef
copy_named(const std::string &n)
{
    CGFontRef f = copy_named_exactly(n, [](const std::string &a, const std::string &b) { return a == b; });
    return f ? f : copy_named_exactly(n, same_name);
}

static CGFontRef
copy_named_exactly(const std::string &n, bool (*same)(const std::string &, const std::string &))
{
    pthread_mutex_lock(&lock);
    CGFontRef found = NULL;
    if (registered) {
        for (auto &kv : *registered)
            if (!found && same(kv.first, n))
                found = kv.second;
        for (auto *names : {registered_full, registered_family})
            for (auto &kv : *names) {
                auto it = found || !same(kv.first, n) ? registered->end() : registered->find(kv.second);
                if (it != registered->end())
                    found = it->second;
            }
        if (found)
            CFRetain(found);
    }
    pthread_mutex_unlock(&lock);
    if (found)
        return found;
    const std::vector<CTInstalledFont> &all = CTInstalledFonts();
    for (auto &f : all)
        if (same(f.postscript, n))
            return font_at(f);
    for (auto &f : all)
        if (same(f.full, n))
            return font_at(f);
    /* a family: its regular face if it has one */
    const CTInstalledFont *pick = NULL;
    for (auto &f : all)
        if (same(f.family, n) && (!pick || f.style == "Regular"))
            pick = &f;
    return pick ? font_at(*pick) : NULL;
}

CGFontRef
CTFontRegistryCopyGraphicsFont(CFStringRef name)
{
    std::string n = utf8(name);
    if (n.empty())
        return NULL;
    CGFontRef f = copy_named(n);
    if (!f) {
        if (const char *alias = finch_font_alias(n.c_str()))
            f = copy_named(alias);
        if (f)
            f = CTFontRegistryFaceAs(f, n.c_str());
    }
    return f;
}

std::string
CTFontRegistryFindingName(CGFontRef font)
{
    CFStringRef name = CGFontCopyPostScriptName(font);
    std::string own = utf8(name);
    if (name)
        CFRelease(name);
    return finch_font_name_with_heights(own.c_str(), CGFontFinchGetHeights(font));
}

CGFontRef
CTFontRegistryFaceLike(CGFontRef font, CGFontRef like)
{
    if (!font || !like || !CGFontFinchGetHeights(like))
        return font;
    CFStringRef name = CGFontCopyPostScriptName(font);
    std::string own = utf8(name);
    if (name)
        CFRelease(name);
    const char *as = finch_font_name_in_family(own.c_str(), CTFontRegistryFindingName(like).c_str());
    return as ? CTFontRegistryFaceAs(font, as) : font;
}

std::vector<CTFamilyFace>
CTFontRegistryFamilyFaces(const std::string &family)
{
    std::vector<CTFamilyFace> out;
    auto add = [&](const std::string &postscript, CGFontRef cg, const CTInstalledFont *file) {
        for (auto &f : out)
            if (f.postscript == postscript)
                return;
        out.push_back({postscript, cg ? (CGFontRef)CFRetain(cg) : font_at(*file)});
    };
    std::vector<std::pair<std::string, CGFontRef>> own;
    pthread_mutex_lock(&lock);
    if (registered)
        for (auto &kv : *registered)
            own.push_back({kv.first, (CGFontRef)CFRetain(kv.second)});
    pthread_mutex_unlock(&lock);
    for (auto &kv : own) {
        if (CFDataRef t = CGFontCopyTableForTag(kv.second, 'name')) {
            const uint8_t *b = CFDataGetBytePtr(t);
            size_t n = (size_t)CFDataGetLength(t);
            std::string f = name_from_table(b, n, 16);
            if (same_name(f.empty() ? name_from_table(b, n, 1) : f, family))
                add(kv.first, kv.second, NULL);
            CFRelease(t);
        }
        CFRelease(kv.second);
    }
    for (auto &f : CTInstalledFonts())
        if (same_name(f.family, family))
            add(f.postscript, NULL, &f);
    return out;
}

/* Is a style name (name ID 17 or 2) the face with these traits, at the family's regular width and weight? */
static bool
style_is(const std::string &style, bool bold, bool italic)
{
    static const char *plain[] = {"Regular", "Book", "Roman", "Normal", "Plain"};
    static const char *bolds[] = {"Bold"};
    static const char *italics[] = {"Italic", "Oblique"};
    static const char *bold_italics[] = {"Bold Italic", "Bold Oblique", "BoldItalic", "BoldOblique"};
    const char **list = bold && italic ? bold_italics : bold ? bolds : italic ? italics : plain;
    size_t count = bold && italic ? 4 : bold ? 1 : italic ? 2 : 5;
    for (size_t i = 0; i < count; i++)
        if (!strcasecmp(style.c_str(), list[i]))
            return true;
    return false;
}

CGFontRef
CTFontRegistryCopyFamilyFace(CFStringRef family, bool bold, bool italic)
{
    std::string fam = utf8(family);
    for (auto &f : CTInstalledFonts())
        if (f.family == fam && style_is(f.style, bold, italic))
            return font_at(f);
    return NULL;
}

/* A style name's weight, on CoreText's scale (-1 to 1, regular 0), and whether it is italic. */
static CGFloat
style_weight(const std::string &style, bool *italic)
{
    std::string s;
    for (char c : style)
        if (c != ' ' && c != '-')
            s += (char)tolower((unsigned char)c);
    *italic = s.find("italic") != std::string::npos || s.find("oblique") != std::string::npos;
    static const struct {
        const char *word;
        CGFloat weight;
    } weights[] = {
        {"extralight", -0.6}, {"ultralight", -0.8}, {"thin", -0.8},   {"light", -0.4},
        {"semibold", 0.3},    {"demibold", 0.3},    {"extrabold", 0.56}, {"ultrabold", 0.56},
        {"heavy", 0.56},      {"black", 0.62},      {"medium", 0.23},  {"bold", 0.4},
    };
    for (auto &w : weights)
        if (s.find(w.word) != std::string::npos)
            return w.weight;
    return 0;
}

CGFontRef
CTFontRegistryCopyNearestFace(CFStringRef family, CGFloat weight, bool italic, CGFloat *distance)
{
    std::string fam = utf8(family);
    const CTInstalledFont *best = NULL;
    CGFloat bestDistance = 0;
    for (auto &f : CTInstalledFonts()) {
        if (f.family != fam)
            continue;
        bool faceItalic;
        CGFloat d = fabs(style_weight(f.style, &faceItalic) - weight) + (faceItalic != italic ? 10 : 0);
        if (!best || d < bestDistance) {
            best = &f;
            bestDistance = d;
        }
    }
    if (distance)
        *distance = best ? bestDistance : INFINITY;
    return best ? font_at(*best) : NULL;
}
