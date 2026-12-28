/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* What sound files say of themselves: ID3 tags in MP3, WAVE and AIFF files and by AudioFormat's properties, INFO
 * lists, AIFF's text chunks, FLAC's comments and iTunes' items, read and (in CAF and M4A) written. The files are
 * made here. The same lines on macOS and on Finch. (Frames with a group or a length of their own are left out:
 * macOS reads those bytes as text.) */
#include <AudioToolbox/AudioToolbox.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef struct {
    UInt8 *b;
    size_t n;
} Bytes;

static char folder[1024];

static void
put(Bytes *o, const void *p, size_t n)
{
    o->b = realloc(o->b, o->n + n + 1);
    if (p)
        memcpy(o->b + o->n, p, n);
    else
        memset(o->b + o->n, 0, n);
    o->n += n;
}

static void
number(Bytes *o, uint64_t v, int bytes, bool little)
{
    for (int i = 0; i < bytes; i++)
        put(o, &(UInt8){(UInt8)(v >> 8 * (little ? i : bytes - 1 - i))}, 1);
}

/* A frame of a tag of some version. */
static void
frame(Bytes *o, int version, const char *name, const void *body, size_t n, int flags)
{
    put(o, name, version == 2 ? 3 : 4);
    if (version == 2)
        number(o, n, 3, false);
    else if (version == 4 && n < 1 << 14)
        put(o, (UInt8[]){0, 0, (UInt8)(n >> 7), (UInt8)(n & 0x7f)}, 4);
    else
        number(o, n, 4, false);
    if (version > 2)
        number(o, (uint64_t)flags, 2, false);
    put(o, body, n);
}

#define F(o, v, name, literal) frame(o, v, name, literal, sizeof literal - 1, 0)

static Bytes
tag(int version, int flags, size_t padding, Bytes frames)
{
    Bytes o = {0};
    size_t n = frames.n + padding;
    put(&o, "ID3", 3);
    put(&o, (UInt8[]){(UInt8)version, 0, (UInt8)flags, (UInt8)(n >> 21 & 0x7f), (UInt8)(n >> 14 & 0x7f), (UInt8)(n >> 7 & 0x7f), (UInt8)(n & 0x7f)}, 7);
    put(&o, frames.b, frames.n);
    put(&o, NULL, padding);
    return o;
}

static CFComparisonResult
by_key(const void *a, const void *b, void *context)
{
    (void)context;
    return CFStringCompare(a, b, 0);
}

static void
show(CFTypeRef value, int depth)
{
    if (CFGetTypeID(value) == CFDictionaryGetTypeID()) {
        CFIndex n = CFDictionaryGetCount(value);
        const void **keys = malloc(sizeof *keys * (size_t)(n + 1));
        CFDictionaryGetKeysAndValues(value, keys, NULL);
        CFMutableArrayRef sorted = CFArrayCreateMutable(NULL, 0, NULL);
        for (CFIndex i = 0; i < n; i++)
            CFArrayAppendValue(sorted, keys[i]);
        CFArraySortValues(sorted, CFRangeMake(0, n), by_key, NULL);
        puts("");
        for (CFIndex i = 0; i < n; i++) {
            char text[300];
            CFStringRef key = CFArrayGetValueAtIndex(sorted, i);
            CFStringGetCString(key, text, sizeof text, kCFStringEncodingUTF8);
            printf("%*s'%s': ", depth * 2, "", text);
            show(CFDictionaryGetValue(value, key), depth + 1);
        }
        CFRelease(sorted);
        free(keys);
        return;
    }
    char text[1024] = "";
    if (CFGetTypeID(value) == CFStringGetTypeID())
        CFStringGetCString(value, text, sizeof text, kCFStringEncodingUTF8);
    else if (CFGetTypeID(value) == CFURLGetTypeID())
        printf("URL "), CFStringGetCString(CFURLGetString(value), text, sizeof text, kCFStringEncodingUTF8);
    else if (CFGetTypeID(value) == CFDataGetTypeID())
        for (CFIndex i = 0; i < CFDataGetLength(value) && i < 40; i++)
            snprintf(text + i * 2, 3, "%02x", CFDataGetBytePtr(value)[i]);
    printf("%s\n", text);
}

static CFURLRef
url_of(const char *name, const Bytes *contents)
{
    char path[1200];
    snprintf(path, sizeof path, "%s/%s", folder, name);
    if (contents) {
        FILE *f = fopen(path, "wb");
        fwrite(contents->b, 1, contents->n, f);
        fclose(f);
    }
    return CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, (CFIndex)strlen(path), false);
}

/* A tag, given to AudioFormat. */
static void
test_tag(const char *name, Bytes t)
{
    UInt32 size = sizeof(UInt32), length = 0;
    OSStatus e = AudioFormatGetProperty(kAudioFormatProperty_ID3TagSize, (UInt32)t.n, t.b, &size, &length);
    printf("tag %s: size %d %u of %zu", name, (int)e, length, t.n);
    CFDictionaryRef d = NULL;
    size = sizeof d;
    e = AudioFormatGetProperty(kAudioFormatProperty_ID3TagToDictionary, (UInt32)t.n, t.b, &size, &d);
    printf(", dictionary %d", (int)e);
    if (d) {
        show(d, 1);
        CFRelease(d);
    } else {
        puts("");
    }
}

static void
test_file(const char *name, CFURLRef url)
{
    AudioFileID f;
    OSStatus e = AudioFileOpenURL(url, kAudioFileReadPermission, 0, &f);
    printf("file %s: %d\n", name, (int)e);
    CFRelease(url);
    if (e)
        return;
    const AudioFilePropertyID properties[] = {kAudioFilePropertyID3Tag, kAudioFilePropertyID3TagOffset, kAudioFilePropertyInfoDictionary, kAudioFilePropertyAlbumArtwork};
    for (int i = 0; i < 4; i++) {
        UInt32 size = 0, writable = 9;
        e = AudioFileGetPropertyInfo(f, properties[i], &size, &writable);
        printf(" %d: %d size %u writable %u", i, (int)e, size, writable);
        UInt8 bytes[4096] = {0};
        size = 2;
        printf(", short %d", (int)AudioFileGetProperty(f, properties[i], &size, bytes));
        size = i == 0 ? sizeof bytes : 8;
        e = AudioFileGetProperty(f, properties[i], &size, bytes);
        printf(", %d", (int)e);
        if (!e && i == 0)
            printf(" %u bytes, %.3s %d", size, bytes, bytes[3]);
        if (!e && i == 1)
            printf(" at %lld", *(SInt64 *)bytes);
        if (!e && i > 1 && *(CFTypeRef *)bytes) {
            show(*(CFTypeRef *)bytes, 1);
            CFRelease(*(CFTypeRef *)bytes);
        } else {
            puts("");
        }
    }
    AudioFileClose(f);
}

static void
test_mp3(const char *name, Bytes before, Bytes after)
{
    Bytes o = {0};
    put(&o, before.b, before.n);
    for (int i = 0; i < 20; i++) { /* (empty frames of 128 kbit/s at 48 kHz) */
        put(&o, (UInt8[]){0xff, 0xfb, 0x94, 0}, 4);
        put(&o, NULL, 380);
    }
    put(&o, after.b, after.n);
    test_file(name, url_of("t.mp3", &o));
    free(o.b);
}

static void
chunk(Bytes *o, const char *name, const void *p, size_t n, bool little)
{
    put(o, name, 4);
    number(o, n, 4, little);
    put(o, p, n);
    if (n & 1)
        put(o, NULL, 1);
}

static void
test_wave(const char *name, Bytes chunks, bool first)
{
    Bytes o = {0}, format = {0};
    number(&format, 1, 2, true), number(&format, 1, 2, true), number(&format, 8000, 4, true);
    number(&format, 16000, 4, true), number(&format, 2, 2, true), number(&format, 16, 2, true);
    put(&o, "RIFF", 4), number(&o, 4 + 24 + 1608 + chunks.n, 4, true), put(&o, "WAVE", 4);
    chunk(&o, "fmt ", format.b, format.n, true);
    if (first)
        put(&o, chunks.b, chunks.n);
    chunk(&o, "data", NULL, 1600, true);
    if (!first)
        put(&o, chunks.b, chunks.n);
    test_file(name, url_of("t.wav", &o));
    free(o.b), free(format.b);
}

static void
test_aiff(const char *name, Bytes chunks)
{
    Bytes o = {0}, format = {0};
    number(&format, 1, 2, false), number(&format, 800, 4, false), number(&format, 16, 2, false);
    put(&format, "\x40\x0b\xfa\0\0\0\0\0\0\0", 10);
    put(&o, "FORM", 4), number(&o, 4 + 26 + 1616 + chunks.n, 4, false), put(&o, "AIFF", 4);
    chunk(&o, "COMM", format.b, format.n, false);
    put(&o, chunks.b, chunks.n);
    chunk(&o, "SSND", NULL, 1608, false);
    test_file(name, url_of("t.aif", &o));
    free(o.b), free(format.b);
}

static const char png[] = "\x89PNG\r\n\x1a\nxxxx";

static Bytes
common_tag(int version, bool wide)
{
    static const char *const all[][3] = {
        {"TIT2", "TT2", "Title"}, {"TPE1", "TP1", "Artist/Two"}, {"TALB", "TAL", "Album"}, {"TCOM", "TCM", "Composer"}, {"TEXT", "TXT", "Lyricist"},
        {"TCON", "TCO", "(17)Rock"}, {"TRCK", "TRK", "3/12"}, {"TYER", "TYE", "1999"}, {"TDAT", "TDA", "0312"}, {"TCOP", "TCR", "2001 X"},
        {"TKEY", "TKE", "Am"}, {"TBPM", "TBP", "120"}, {"TSRC", "TRC", "ISRC1"}, {"TENC", "TEN", "Encoder"}, {"TSSE", "TSS", "Lame"},
        {"TIT3", "TT3", "Subtitle"}, {"TPE2", "TP2", "Band"}, {"TPOS", "TPA", "1/2"},
    };
    Bytes o = {0};
    for (size_t i = 0; i < sizeof all / sizeof *all; i++) {
        Bytes text = {0};
        put(&text, wide ? "\1\xff\xfe" : version == 4 ? "\3" : "", wide ? 3 : 1);
        for (const char *p = all[i][2]; *p; p++)
            put(&text, (char[]){*p, 0}, wide ? 2 : 1);
        frame(&o, version, all[i][version == 2], text.b, text.n, 0);
        free(text.b);
    }
    if (version == 2) {
        F(&o, 2, "COM", "\0eng\0A comment");
        F(&o, 2, "PIC", "\0PNG\3\0picture");
    } else {
        F(&o, version, "COMM", "\0engwhat\0A comment");
        F(&o, version, "COMM", "\0eng\0Plain comment");
        F(&o, version, "APIC", "\0image/png\0\3cover\0picture");
    }
    return o;
}

static Bytes
old_tag(int genre)
{
    Bytes o = {0};
    put(&o, NULL, 128);
    memcpy(o.b, "TAG", 3);
    memcpy(o.b + 3, "Old title", 9);
    memcpy(o.b + 33, "Old artist                    ", 30);
    memcpy(o.b + 63, "Old \xe4lbum", 9);
    memcpy(o.b + 93, "1977", 4);
    memcpy(o.b + 97, "Old comment", 11);
    o.b[126] = 7, o.b[127] = (UInt8)genre;
    return o;
}

static void
test_tags(void)
{
    const Bytes none = {0};
    test_tag("2.3", tag(3, 0, 20, common_tag(3, false)));
    test_tag("2.3 wide", tag(3, 0, 20, common_tag(3, true)));
    test_tag("2.4", tag(4, 0, 20, common_tag(4, false)));
    test_tag("2.2", tag(2, 0, 20, common_tag(2, false)));
    test_mp3("2.3", tag(3, 0, 20, common_tag(3, false)), none);
    test_mp3("2.3 wide", tag(3, 0, 20, common_tag(3, true)), none);
    test_mp3("2.4", tag(4, 0, 0, common_tag(4, false)), none);
    test_mp3("2.2", tag(2, 0, 20, common_tag(2, false)), none);
    test_mp3("without", none, none);
    test_mp3("1", none, old_tag(17));
    test_mp3("1, no genre", none, old_tag(255));
    test_tag("1", old_tag(4));

    Bytes f = {0};
    F(&f, 3, "TXXX", "\0one\0First"), F(&f, 3, "TXXX", "\0two\0Second"), F(&f, 3, "WXXX", "\0site\0http://a.b/c"), F(&f, 3, "WCOM", "http://shop");
    F(&f, 3, "WOAR", "http://artist\0more"), F(&f, 3, "USLT", "\0engwhat\0La la"), F(&f, 3, "PRIV", "own.er\0\1\2\3"), F(&f, 3, "UFID", "http://id\0abc");
    F(&f, 3, "GEOB", "\0text/plain\0file.txt\0what\0data"), F(&f, 3, "PCNT", "\0\0\0\115"), F(&f, 3, "TZZZ", "\0unknown"), F(&f, 3, "XYZW", "unknown");
    F(&f, 3, "TIT2", "\0One"), F(&f, 3, "TIT2", "\0Two"), F(&f, 3, "COMM", "\0eng\0First"), F(&f, 3, "COMM", "\0fra\0Second");
    test_tag("of many kinds", tag(3, 0, 20, f));
    test_mp3("twice the same", tag(3, 0, 20, f), none);
    f = (Bytes){0};
    F(&f, 4, "TXXX", "\3k\0v"), F(&f, 4, "TDRC", "\0032004-05"), F(&f, 4, "TPE1", "\3A\0B\0C"), F(&f, 4, "TIT2", "\2\0H\0i"), F(&f, 4, "TCON", "\00317\0Rock");
    test_tag("2.4 lists", tag(4, 0, 0, f));
    test_mp3("2.4 lists", tag(4, 0x10, 0, f), old_tag(1));
    f = (Bytes){0};
    F(&f, 3, "TIT2", "\5other coding"), F(&f, 3, "TALB", "\1\xfe\xff\0H\0i"), F(&f, 3, "TPE1", "\1H\0i\0"), F(&f, 3, "TPE3", "\3caf\xc3\xa9");
    F(&f, 3, "TCOM", "\1\xff\xfeH\0i\0\0\0X\0"), F(&f, 3, "TEXT", "\0a\0b"), F(&f, 3, "TKEY", "\0"), F(&f, 3, "TSSE", "\0spaces  ");
    test_tag("codings", tag(3, 0, 3, f));
    f = (Bytes){0};
    F(&f, 3, "COMM", "\0engiTunNORM\0 0001"), F(&f, 3, "COMM", "\0engzz\0Said"), F(&f, 3, "COMM", "\0eng\0Later");
    test_mp3("iTunes' comments", tag(3, 0, 0, f), none);
    f = (Bytes){0};
    F(&f, 3, "TIT2", "\0Kept apart"), F(&f, 3, "PRIV", "o\0\xff\0\xe0\0");
    test_tag("unsynchronised", tag(3, 0x80, 20, f));

    test_tag("empty", tag(3, 0, 20, none));
    test_tag("of a version to come", tag(5, 0, 0, common_tag(3, false)));
    Bytes cut = tag(3, 0, 20, common_tag(3, false));
    cut.n = 100;
    test_tag("cut short", cut);
    test_tag("not one", (Bytes){(UInt8 *)"RIFFxxxxWAVEfmt ", 16});
    test_tag("too short", (Bytes){(UInt8 *)"ID3\3\0", 5});

    static const char *const genres[] = {"17", "(17)", "(17)Mine", "(17)(18)", "((17)", "(17", "Weird", "(148)", "(RX)", "147", " 17", "(0)"};
    for (size_t i = 0; i < 148 + sizeof genres / sizeof *genres; i++) {
        char text[40] = "";
        int n = i < 148 ? snprintf(text + 1, 38, "(%zu)", i) : snprintf(text + 1, 38, "%s", genres[i - 148]);
        f = (Bytes){0};
        frame(&f, 3, "TCON", text, (size_t)n + 1, 0);
        Bytes t = tag(3, 0, 4, f);
        CFDictionaryRef d = NULL;
        UInt32 size = sizeof d;
        AudioFormatGetProperty(kAudioFormatProperty_ID3TagToDictionary, (UInt32)t.n, t.b, &size, &d);
        printf("genre %s: ", text + 1);
        if (d)
            show(CFDictionaryGetValue(d, CFSTR("TCON")), 0);
        else
            puts("none");
    }
    for (int kind = 0; kind < 23; kind++) {
        f = (Bytes){0};
        frame(&f, 3, "APIC", (char[]){0, 'x', 0, (char)kind, 0, 'p'}, 6, 0);
        Bytes t = tag(3, 0, 4, f);
        CFDictionaryRef d = NULL;
        UInt32 size = sizeof d;
        AudioFormatGetProperty(kAudioFormatProperty_ID3TagToDictionary, (UInt32)t.n, t.b, &size, &d);
        show(CFDictionaryGetValue(CFDictionaryGetValue(CFDictionaryGetValue(d, CFSTR("APIC")), CFSTR("")), CFSTR("picturetype")), 0);
    }
}

static void
test_chunks(void)
{
    Bytes id3 = tag(3, 0, 20, common_tag(3, false)), o = {0}, list = {0};
    chunk(&o, "id3 ", id3.b, id3.n, true);
    test_wave("id3", o, false);
    o = (Bytes){0};
    chunk(&o, "ID3 ", id3.b, id3.n, true);
    test_wave("ID3", o, true);
    static const char *const items[][2] = {{"INAM", "Title"}, {"INAM", "Again"}, {"IART", "Artist"}, {"IPRD", "Product"}, {"ICMT", "Comm\xe9nt"}, {"ICRD", "2005"},
        {"IGNR", "Genre"}, {"ICOP", "Copyright"}, {"ISFT", "Soft "}, {"ITRK", "7"}, {"IENG", "Engineer"}, {"ISRC", "Source"}, {"ISBJ", ""}};
    put(&list, "INFO", 4);
    for (size_t i = 0; i < sizeof items / sizeof *items; i++)
        chunk(&list, items[i][0], items[i][1], strlen(items[i][1]) + (i != 1), true);
    o = (Bytes){0};
    chunk(&o, "LIST", list.b, list.n, true);
    test_wave("INFO", o, true);
    chunk(&o, "id3 ", id3.b, id3.n, true);
    test_wave("INFO and id3", o, false);
    o = (Bytes){0};
    chunk(&o, "ID3 ", id3.b, id3.n, false);
    test_aiff("ID3", o);
    o = (Bytes){0};
    chunk(&o, "id3 ", id3.b, id3.n, false);
    test_aiff("id3", o);
    o = (Bytes){0};
    chunk(&o, "NAME", "Name", 4, false), chunk(&o, "AUTH", "Author", 6, false), chunk(&o, "(c) ", "Copyright", 9, false), chunk(&o, "ANNO", "Note", 4, false);
    chunk(&o, "ANNO", "Other", 5, false);
    test_aiff("text chunks", o);
}

static Bytes
contents(CFURLRef url)
{
    Bytes o = {0};
    char path[1200];
    CFURLGetFileSystemRepresentation(url, true, (UInt8 *)path, sizeof path);
    FILE *f = fopen(path, "rb");
    UInt8 b[4096];
    for (size_t n; f && (n = fread(b, 1, sizeof b, f));)
        put(&o, b, n);
    if (f)
        fclose(f);
    return o;
}

/* A second of a tone, coded. */
static CFURLRef
make(const char *name, AudioFileTypeID type, UInt32 codec, UInt32 flags)
{
    CFURLRef url = url_of(name, NULL);
    AudioStreamBasicDescription coded = {44100, codec, flags, 0, 0, 0, 1, 0, 0}, pcm = {44100, kAudioFormatLinearPCM, 12, 2, 1, 2, 1, 16, 0};
    ExtAudioFileRef f = NULL;
    OSStatus e = ExtAudioFileCreateWithURL(url, type, &coded, NULL, kAudioFileFlags_EraseFile, &f);
    if (!e)
        e = ExtAudioFileSetProperty(f, kExtAudioFileProperty_ClientDataFormat, sizeof pcm, &pcm);
    static SInt16 frames[44100];
    for (int i = 0; i < 44100; i++)
        frames[i] = (SInt16)(i % 100 * 200);
    AudioBufferList list = {1, {{1, sizeof frames, frames}}};
    if (!e)
        e = ExtAudioFileWrite(f, 44100, &list);
    if (f)
        ExtAudioFileDispose(f);
    if (e)
        printf("made %s: %d\n", name, (int)e);
    return url;
}

static UInt32
be32(const UInt8 *p)
{
    return (UInt32)p[0] << 24 | (UInt32)p[1] << 16 | (UInt32)p[2] << 8 | p[3];
}

static void
box(Bytes *o, const char *name, Bytes in)
{
    number(o, in.n + 8, 4, false);
    put(o, name, 4);
    put(o, in.b, in.n);
}

static void
item(Bytes *o, const char *name, UInt32 kind, const void *p, size_t n)
{
    Bytes in = {0}, data = {0};
    number(&in, kind, 4, false), number(&in, 0, 4, false), put(&in, p, n);
    box(&data, "data", in);
    box(o, name, data);
    free(in.b), free(data.b);
}

#define I(o, name, literal) item(o, name, 1, literal, sizeof literal - 1)

/* The file with other items: its old moov is made a free space, and one with them follows. */
static void
test_items(const char *name, Bytes file, Bytes items)
{
    Bytes o = {0}, movie = {0}, meta = {0}, user = {0}, handler = {0};
    put(&handler, NULL, 8), put(&handler, "mdirappl", 8), put(&handler, NULL, 9);
    put(&meta, NULL, 4), box(&meta, "hdlr", handler), box(&meta, "ilst", items);
    box(&user, "meta", meta);
    for (size_t at = 0; at + 8 <= file.n;) {
        size_t n = be32(file.b + at);
        n = n < 8 || n > file.n - at ? file.n - at : n;
        if (!memcmp(file.b + at + 4, "moov", 4)) {
            for (size_t k = at + 8; k + 8 <= at + n; k += be32(file.b + k))
                if (memcmp(file.b + k + 4, "udta", 4))
                    put(&movie, file.b + k, be32(file.b + k));
            put(&o, file.b + at, 4), put(&o, "free", 4), put(&o, file.b + at + 8, n - 8);
        } else {
            put(&o, file.b + at, n);
        }
        at += n;
    }
    box(&movie, "udta", user);
    box(&o, "moov", movie);
    test_file(name, url_of("items.m4a", &o));
}

static void
test_others(void)
{
    /* FLAC: its own description, then comments and a picture instead of what else it had */
    CFURLRef url = make("t.flac", kAudioFileFLACType, kAudioFormatFLAC, 1);
    Bytes flac = contents(url), o = {0}, comments = {0}, picture = {0};
    static const char *const said[] = {"TITLE=Title", "artist=Artist", "ALBUM=Album", "COMPOSER=Composer", "GENRE=Genre", "DATE=2001", "YEAR=2002", "COPYRIGHT=C",
        "ISRC=I", "TRACKNUMBER=4", "COMMENT=Comment", "ENCODER=E", "title=Again", "LYRICIST=L"};
    number(&comments, 5, 4, true), put(&comments, "maker", 5), number(&comments, sizeof said / sizeof *said, 4, true);
    for (size_t i = 0; i < sizeof said / sizeof *said; i++)
        number(&comments, strlen(said[i]), 4, true), put(&comments, said[i], strlen(said[i]));
    number(&picture, 3, 4, false), number(&picture, 9, 4, false), put(&picture, "image/png", 9), number(&picture, 0, 4, false), put(&picture, NULL, 16);
    number(&picture, sizeof png - 1, 4, false), put(&picture, png, sizeof png - 1);
    size_t at = 4;
    for (bool last = false; !last && at + 4 < flac.n;) {
        last = flac.b[at] & 0x80;
        at += 4 + (be32(flac.b + at) & 0xffffff);
    }
    put(&o, "fLaC\0", 5), put(&o, flac.b + 5, 37);
    for (int whole = 0; whole < 2; whole++) {
        Bytes f = {0};
        put(&f, o.b, o.n);
        put(&f, whole ? "\4" : "\x84", 1), number(&f, comments.n, 3, false), put(&f, comments.b, comments.n);
        if (whole)
            put(&f, "\x86", 1), number(&f, picture.n, 3, false), put(&f, picture.b, picture.n);
        put(&f, flac.b + at, flac.n - at);
        test_file(whole ? "FLAC with a picture" : "FLAC", url_of("t.flac", &f));
    }
    CFRelease(url);

    url = make("t.m4a", kAudioFileM4AType, kAudioFormatAppleLossless, 1);
    Bytes file = contents(url), items = {0};
    CFRelease(url);
    I(&items, "\xa9nam", "Title"), I(&items, "\xa9" "ART", "Artist"), I(&items, "\xa9" "alb", "Album"), I(&items, "\xa9" "cmt", "Comment"), I(&items, "\xa9gen", "Genre");
    I(&items, "\xa9" "day", "2003"), I(&items, "\xa9wrt", "Writer"), I(&items, "\xa9too", "Tool"), I(&items, "cprt", "C"), I(&items, "\xa9lyr", "La la"), I(&items, "\xa9grp", "Group");
    I(&items, "aART", "Band"), I(&items, "\xa9" "aut", "Author"), I(&items, "desc", "D"), I(&items, "\xa9st3", "Subtitle"), I(&items, "isrc", "I");
    item(&items, "trkn", 0, "\0\0\0\3\0\14\0\0", 8), item(&items, "tmpo", 21, "\0\170", 2), item(&items, "covr", 14, png, sizeof png - 1);
    test_items("M4A", file, items);
    items = (Bytes){0};
    item(&items, "gnre", 0, "\0\22", 2), item(&items, "trkn", 0, "\0\0\0\5\0\0\0\0", 8), I(&items, "\xa9nam", ""), item(&items, "\xa9" "alb", 2, "\0A", 2);
    item(&items, "tmpo", 0, "\0\0\0\120", 4);
    test_items("M4A with others", file, items);
    items = (Bytes){0};
    item(&items, "trkn", 0, "\0\0\0\0\0\0\0\0", 8);
    test_items("M4A with nothing", file, items);
}

static void
test_writing(void)
{
    static const AudioFileTypeID types[] = {kAudioFileCAFType, kAudioFileM4AType, kAudioFileWAVEType, kAudioFileAIFFType};
    static const char *const said[][2] = {{"title", "T\xc3\xa4"}, {"artist", "Artist"}, {"album", "Album"}, {"comments", "Comment"}, {"composer", "Composer"},
        {"genre", "Rock"}, {"year", "1999"}, {"track number", "3/12"}, {"tempo", "120"}, {"copyright", "C"}, {"lyricist", "L"}, {"encoding application", "E"},
        {"own", "O"}, {"ISRC", "I"}, {"key signature", "K"}, {"subtitle", "S"}};
    CFMutableDictionaryRef d = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    for (size_t i = 0; i < sizeof said / sizeof *said; i++) {
        CFStringRef key = CFStringCreateWithCString(NULL, said[i][0], kCFStringEncodingUTF8), value = CFStringCreateWithCString(NULL, said[i][1], kCFStringEncodingUTF8);
        CFDictionarySetValue(d, key, value);
        CFRelease(key), CFRelease(value);
    }
    CFDataRef art = CFDataCreate(NULL, (const UInt8 *)png, sizeof png - 1);
    for (int t = 0; t < 4; t++)
        for (int when = 0; when < 3; when++) { /* before the sound, after it, and in the file opened again */
            if (t == 1 && when == 2)
                continue;
            CFURLRef url = url_of(t == 1 ? "w.m4a" : "w", NULL), from = t == 1 ? make("aac.m4a", kAudioFileM4AType, kAudioFormatMPEG4AAC, 0) : NULL;
            AudioStreamBasicDescription format = {8000, kAudioFormatLinearPCM, t == 3 ? 14 : 12, 2, 1, 2, 1, 16, 0};
            AudioFileID in = NULL, out = NULL;
            UInt8 cookie[256], bytes[1 << 16] = {1};
            UInt32 size = sizeof cookie;
            if (from) {
                AudioFileOpenURL(from, kAudioFileReadPermission, 0, &in);
                AudioFileGetProperty(in, kAudioFilePropertyMagicCookieData, &size, cookie);
                UInt32 n = sizeof format;
                AudioFileGetProperty(in, kAudioFilePropertyDataFormat, &n, &format);
            }
            OSStatus e = AudioFileCreateWithURL(url, types[t], &format, kAudioFileFlags_EraseFile, &out);
            if (in)
                AudioFileSetProperty(out, kAudioFilePropertyMagicCookieData, size, cookie);
            UInt32 writable = 9;
            AudioFileGetPropertyInfo(out, kAudioFilePropertyInfoDictionary, NULL, &writable);
            printf("writing %d %d: %d, writable %u", t, when, (int)e, writable);
            for (int step = 0; step < 2; step++) {
                if (step == when) {
                    printf(", set %d", (int)AudioFileSetProperty(out, kAudioFilePropertyInfoDictionary, sizeof d, &d));
                    printf(", art %d", (int)AudioFileSetProperty(out, kAudioFilePropertyAlbumArtwork, sizeof art, &art));
                }
                if (step == 0 && !in) {
                    size = 2000;
                    AudioFileWriteBytes(out, false, 0, &size, bytes);
                } else if (step == 0) {
                    AudioStreamPacketDescription packets[1];
                    for (SInt64 at = 0;; at++) {
                        UInt32 n = 1;
                        size = sizeof bytes;
                        if (AudioFileReadPacketData(in, false, &size, packets, at, &n, bytes) || !n)
                            break;
                        AudioFileWritePackets(out, false, size, packets, at, &n, bytes);
                    }
                }
            }
            if (in) {
                AudioFilePacketTableInfo frames;
                size = sizeof frames;
                AudioFileGetProperty(in, kAudioFilePropertyPacketTableInfo, &size, &frames);
                AudioFileSetProperty(out, kAudioFilePropertyPacketTableInfo, size, &frames);
            }
            printf(", closed %d", (int)AudioFileClose(out));
            if (in)
                AudioFileClose(in);
            if (when == 2) {
                printf(", again %d", (int)AudioFileOpenURL(url, kAudioFileReadWritePermission, 0, &out));
                printf(", set %d", (int)AudioFileSetProperty(out, kAudioFilePropertyInfoDictionary, sizeof d, &d));
                AudioFileClose(out);
            }
            puts("");
            AudioFileOpenURL(url, kAudioFileReadPermission, 0, &out);
            SInt64 there[2] = {0};
            size = 8, AudioFileGetProperty(out, kAudioFilePropertyDataOffset, &size, there);
            size = 8, AudioFileGetProperty(out, kAudioFilePropertyAudioDataByteCount, &size, there + 1);
            if (!from)
                printf(" sound at %lld, %lld\n", there[0], there[1]);
            AudioFileClose(out);
            test_file("written", url);
        }
}

int
main(void)
{
    Dl_info where;
    if (dladdr((void *)AudioFileOpenURL, &where))
        fprintf(stderr, "%s\n", where.dli_fname);
    snprintf(folder, sizeof folder, "%s/finch-audiofile-tags-XXXXXX", getenv("TMPDIR") ?: "/tmp");
    if (!mkdtemp(folder))
        return 1;
    test_tags();
    test_chunks();
    test_others();
    test_writing();
    static const char *const made[] = {"t.mp3", "t.wav", "t.aif", "t.flac", "t.m4a", "aac.m4a", "items.m4a", "w", "w.m4a"};
    for (size_t i = 0; i < sizeof made / sizeof *made; i++) {
        char path[1200];
        snprintf(path, sizeof path, "%s/%s", folder, made[i]);
        unlink(path);
    }
    rmdir(folder);
    return 0;
}
