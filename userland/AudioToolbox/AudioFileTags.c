/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* What files say of themselves: ID3 tags (versions 1, 2.2, 2.3 and 2.4), RIFF's INFO lists, AIFF's text chunks,
 * iTunes' items in MPEG-4 files and FLAC's comments, as AudioFile's info dictionary, its ID3 properties and
 * AudioFormat's give them. */
#include "AudioFileInternal.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* ID3 version 1's genres, by number, with Winamp's. */
static const char *const genres[] = {
    "Blues", "Classic Rock", "Country", "Dance", "Disco", "Funk", "Grunge", "Hip-Hop", "Jazz", "Metal", "New Age", "Oldies", "Other", "Pop",
    "R&B", "Rap", "Reggae", "Rock", "Techno", "Industrial", "Alternative", "Ska", "Death Metal", "Pranks", "Soundtrack", "Euro-Techno",
    "Ambient", "Trip-Hop", "Vocal", "Jazz+Funk", "Fusion", "Trance", "Classical", "Instrumental", "Acid", "House", "Game", "Sound Clip",
    "Gospel", "Noise", "Alternative Rock", "Bass", "Soul", "Punk", "Space", "Meditative", "Instrumental Pop", "Instrumental Rock", "Ethnic",
    "Gothic", "Darkwave", "Techno-Industrial", "Electronic", "Pop-Folk", "Eurodance", "Dream", "Southern Rock", "Comedy", "Cult",
    "Gangsta Rap", "Top 40", "Christian Rap", "Pop/Funk", "Jungle", "Native American", "Cabaret", "New Wave", "Psychedelic", "Rave",
    "Showtunes", "Trailer", "Lo-Fi", "Tribal", "Acid Punk", "Acid Jazz", "Polka", "Retro", "Musical", "Rock & Roll", "Hard Rock", "Folk",
    "Folk/Rock", "National Folk", "Swing", "Fast-Fusion", "Bebob", "Latin", "Revival", "Celtic", "Bluegrass", "Avantgarde", "Gothic Rock",
    "Progressive Rock", "Psychedelic Rock", "Symphonic Rock", "Slow Rock", "Big Band", "Chorus", "Easy Listening", "Acoustic", "Humour",
    "Speech", "Chanson", "Opera", "Chamber Music", "Sonata", "Symphony", "Booty Bass", "Primus", "Porn Groove", "Satire", "Slow Jam",
    "Club", "Tango", "Samba", "Folklore", "Ballad", "Power Ballad", "Rythmic Soul", "Freestyle", "Duet", "Punk Rock", "Drum Solo",
    "A Cappella", "Euro-House", "Dance Hall", "Goa", "Drum & Bass", "Club-House", "Hardcore", "Terror", "Indie", "BritPop", "Negerpunk",
    "Polsk Punk", "Beat", "Christian Gangsta Rap", "Heavy Metal", "Black Metal", "Crossover", "Contemporary Christian", "Christian Rock",
    "Merengue", "Salsa", "Trash Metal", "Anime", "JPop", "Synthpop",
};

static const char *const pictures[] = {
    "Other", "32x32 pixels 'file icon' (PNG only)", "Other file icon", "Cover (front)", "Cover (back)", "Leaflet page",
    "Media (e.g. lable side of CD)", "Lead artist/lead performer/soloist", "Artist/performer", "Conductor", "Band/Orchestra",
    "Composer", "Lyricist/text writer", "Recording Location", "During recording", "During performance",
    "Movie/video screen capture", "A bright coloured fish", "Illustration", "Band/artist logotype", "Publisher/Studio logotype",
};

static CFStringRef
string(const char *text)
{
    return CFStringCreateWithCString(NULL, text, kCFStringEncodingUTF8);
}

static CFStringRef
genre_named(unsigned long number)
{
    return number < sizeof genres / sizeof *genres ? string(genres[number]) : NULL;
}

/* A key gets a value it hasn't got yet, unless it's an empty string. Consumes the value. */
static void
tell(CFMutableDictionaryRef info, CFStringRef key, CFStringRef value)
{
    if (value && CFStringGetLength(value))
        CFDictionaryAddValue(info, key, value);
    if (value)
        CFRelease(value);
}

/* --- ID3 --- */

typedef struct {
    char name[5];
    const UInt8 *p, *end;
} Frame;

typedef struct {
    UInt8 *bytes; /* (its own, with what kept them from looking like sound undone) */
    const UInt8 *p, *end;
    UInt8 version, flags;
} Tag;

static UInt32
seven_bits(const UInt8 *p)
{
    return (UInt32)(p[0] & 0x7f) << 21 | (UInt32)(p[1] & 0x7f) << 14 | (UInt32)(p[2] & 0x7f) << 7 | (p[3] & 0x7f);
}

/* A zero after 0xff is there only to keep the two from being a sound's sync word. */
static size_t
undo_unsynchronisation(UInt8 *p, size_t n)
{
    size_t kept = 0;
    for (size_t i = 0; i < n; i++) {
        p[kept++] = p[i];
        if (p[i] == 0xff && i + 1 < n && !p[i + 1])
            i++;
    }
    return kept;
}

UInt32
FinchID3TagSize(const UInt8 *p, size_t n)
{
    if (n >= 10 && !memcmp(p, "ID3", 3))
        return 10 + seven_bits(p + 6) + (p[5] & 0x10 ? 10 : 0);
    return n >= 3 && !memcmp(p, "TAG", 3) ? 128 : 0;
}

static bool
open_tag(const UInt8 *p, size_t n, Tag *t)
{
    UInt32 size = FinchID3TagSize(p, n);
    if (!size || size > n || p[0] != 'I' || p[3] < 2 || p[5] & 0x40)
        return false;
    *t = (Tag){.version = p[3] > 4 ? 3 : p[3], .flags = p[5]};
    size_t length = seven_bits(p + 6);
    if (!(t->bytes = malloc(length + 1)))
        return false;
    memcpy(t->bytes, p + 10, length);
    if (t->flags & 0x80 && t->version < 4)
        length = undo_unsynchronisation(t->bytes, length);
    t->p = t->bytes, t->end = t->bytes + length;
    return true;
}

/* The next frame that can be read; false at the end of them. */
static bool
next_frame(Tag *t, Frame *f)
{
    const size_t letters = t->version == 2 ? 3 : 4, head = t->version == 2 ? 6 : 10;
    while ((size_t)(t->end - t->p) > head && *t->p) {
        const UInt8 *p = t->p;
        size_t left = (size_t)(t->end - p) - head;
        size_t size = t->version == 2 ? (size_t)p[3] << 16 | (size_t)p[4] << 8 | p[5]
                      : t->version == 4 && !((p[4] | p[5] | p[6] | p[7]) & 0x80) ? seven_bits(p + 4) : be32(p + 4);
        if (size > left)
            return false;
        t->p += head + size;
        *f = (Frame){.p = p + head, .end = p + head + size};
        memcpy(f->name, p, letters);
        bool coded = false; /* compressed or encrypted */
        if (t->version == 3) {
            coded = p[9] & 0xc0;
            f->p += p[9] & 0x20 && size ? 1 : 0; /* (its group) */
        } else if (t->version == 4) {
            coded = p[9] & 0x0c;
            f->p += p[9] & 0x40 && size ? 1 : 0;
            if (p[9] & 1) /* (its length without what follows) */
                f->p += f->end - f->p < 4 ? f->end - f->p : 4;
            if (p[9] & 2 || t->flags & 0x80)
                f->end = f->p + undo_unsynchronisation(t->bytes + (f->p - t->bytes), (size_t)(f->end - f->p));
        }
        if (!coded && f->p < f->end)
            return true;
    }
    return false;
}

/* Text up to where it ends or a zero, and past that. */
static CFStringRef
take_text(Frame *f, UInt8 coding)
{
    const UInt8 *start = f->p, *stop = start;
    CFStringEncoding encoding = kCFStringEncodingISOLatin1;
    if (coding == 1 || coding == 2) {
        while (f->end - stop >= 2 && (stop[0] || stop[1]))
            stop += 2;
        f->p = f->end - stop >= 2 ? stop + 2 : f->end;
        encoding = coding == 2 ? kCFStringEncodingUTF16BE : kCFStringEncodingUTF16LE;
        if (stop - start >= 2 && ((start[0] == 0xff && start[1] == 0xfe) || (start[0] == 0xfe && start[1] == 0xff))) {
            encoding = start[0] == 0xff ? kCFStringEncodingUTF16LE : kCFStringEncodingUTF16BE;
            start += 2;
        }
    } else {
        while (stop < f->end && *stop)
            stop++;
        f->p = stop < f->end ? stop + 1 : stop;
        if (coding == 3)
            encoding = kCFStringEncodingUTF8;
    }
    return CFStringCreateWithBytes(NULL, start, stop - start, encoding, false);
}

/* A text frame's text; a genre's name, for one given by its number in bytes. */
static CFStringRef
frame_text(Frame f)
{
    UInt8 coding = *f.p++;
    CFStringRef text = take_text(&f, coding);
    if (text && coding != 1 && coding != 2 && (!strcmp(f.name, "TCON") || !strcmp(f.name, "TCO")) && CFStringHasPrefix(text, CFSTR("("))) {
        char number[32] = "";
        CFStringGetBytes(text, CFRangeMake(0, CFStringGetLength(text) < 31 ? CFStringGetLength(text) : 31), kCFStringEncodingISOLatin1, '?', false,
                         (UInt8 *)number, 31, NULL);
        CFRelease(text);
        const char *digits = number + strspn(number, "(");
        return *digits >= '0' && *digits <= '9' ? genre_named(strtoul(digits, NULL, 10)) : NULL;
    }
    return text;
}

static bool
is_any(const char *name, const char *newer, const char *older)
{
    return !strcmp(name, newer) || !strcmp(name, older);
}

/* What version 1 has: fields of a fixed width, with spaces or zeros after them. */
static CFStringRef
field(const UInt8 *p, size_t n)
{
    size_t length = 0;
    while (length < n && p[length])
        length++;
    while (length && p[length - 1] == ' ')
        length--;
    return length ? CFStringCreateWithBytes(NULL, p, (CFIndex)length, kCFStringEncodingISOLatin1, false) : NULL;
}

static CFStringRef
old_track(const UInt8 *p)
{
    return !p[125] && p[126] ? CFStringCreateWithFormat(NULL, NULL, CFSTR("%u"), p[126]) : NULL;
}

void
FinchID3Tell(CFMutableDictionaryRef info, const UInt8 *p, size_t n)
{
    if (n >= 128 && !memcmp(p, "TAG", 3)) {
        tell(info, CFSTR(kAFInfoDictionary_Title), field(p + 3, 30));
        tell(info, CFSTR(kAFInfoDictionary_Artist), field(p + 33, 30));
        tell(info, CFSTR(kAFInfoDictionary_Album), field(p + 63, 30));
        tell(info, CFSTR(kAFInfoDictionary_Year), field(p + 93, 4));
        tell(info, CFSTR(kAFInfoDictionary_Comments), field(p + 97, 30));
        tell(info, CFSTR(kAFInfoDictionary_TrackNumber), old_track(p));
        tell(info, CFSTR(kAFInfoDictionary_Genre), genre_named(p[127]));
        return;
    }
    static const struct {
        const char *name, *older;
        CFStringRef key;
    } names[] = {
        {"TIT2", "TT2", CFSTR(kAFInfoDictionary_Title)},      {"TPE1", "TP1", CFSTR(kAFInfoDictionary_Artist)},
        {"TALB", "TAL", CFSTR(kAFInfoDictionary_Album)},      {"TCOM", "TCM", CFSTR(kAFInfoDictionary_Composer)},
        {"TEXT", "TXT", CFSTR(kAFInfoDictionary_Lyricist)},   {"TCON", "TCO", CFSTR(kAFInfoDictionary_Genre)},
        {"TRCK", "TRK", CFSTR(kAFInfoDictionary_TrackNumber)}, {"TYER", "TYE", CFSTR(kAFInfoDictionary_Year)},
        {"TCOP", "TCR", CFSTR(kAFInfoDictionary_Copyright)},  {"TKEY", "TKE", CFSTR(kAFInfoDictionary_KeySignature)},
        {"TBPM", "TBP", CFSTR(kAFInfoDictionary_Tempo)},      {"TENC", "TEN", CFSTR(kAFInfoDictionary_EncodingApplication)},
    };
    Tag t;
    Frame f;
    if (!open_tag(p, n, &t))
        return;
    while (next_frame(&t, &f)) {
        if (is_any(f.name, "COMM", "COM") && f.end - f.p > 4) {
            Frame in = f;
            in.p += 4;
            CFStringRef what = take_text(&in, *f.p);
            if (!what || !CFStringHasPrefix(what, CFSTR("iTun"))) /* (iTunes' own notes) */
                tell(info, CFSTR(kAFInfoDictionary_Comments), take_text(&in, *f.p));
            if (what)
                CFRelease(what);
        }
        for (size_t i = 0; i < sizeof names / sizeof *names; i++)
            if (is_any(f.name, names[i].name, names[i].older))
                tell(info, names[i].key, frame_text(f));
    }
    free(t.bytes);
}

/* Consumes the value. */
static void
set(CFMutableDictionaryRef d, CFStringRef key, CFTypeRef value)
{
    if (value) {
        CFDictionarySetValue(d, key, value);
        CFRelease(value);
    }
}

static CFMutableDictionaryRef
dictionary(void)
{
    return CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
}

static CFURLRef
take_link(Frame *f)
{
    CFStringRef text = take_text(f, 0);
    CFURLRef link = text ? CFURLCreateWithString(NULL, text, NULL) : NULL;
    if (text)
        CFRelease(text);
    return link;
}

/* What a frame there can be several of has, each under what tells it from the others; NULL for another frame. */
static CFMutableDictionaryRef
parts_of(Frame f)
{
    const bool picture = !strcmp(f.name, "APIC"), oldPicture = !strcmp(f.name, "PIC"), file = is_any(f.name, "GEOB", "GEO");
    const bool said = is_any(f.name, "COMM", "COM") || is_any(f.name, "USLT", "ULT"), link = is_any(f.name, "WXXX", "WXX");
    if (!picture && !oldPicture && !file && !said && !link && !is_any(f.name, "TXXX", "TXX") && strcmp(f.name, "PRIV"))
        return NULL;
    CFMutableDictionaryRef d = dictionary();
    UInt8 coding = strcmp(f.name, "PRIV") ? *f.p++ : 0;
    if (said || oldPicture) {
        CFIndex n = f.end - f.p < 3 ? f.end - f.p : 3;
        set(d, said ? CFSTR("language") : CFSTR("MIME"), CFStringCreateWithBytes(NULL, f.p, n, kCFStringEncodingISOLatin1, false));
        f.p += n;
    }
    if (picture || file)
        set(d, CFSTR("MIME"), take_text(&f, 0));
    if ((picture || oldPicture) && f.p < f.end) {
        UInt8 kind = *f.p++;
        set(d, CFSTR("picturetype"), string(pictures[kind < sizeof pictures / sizeof *pictures ? kind : 0]));
    }
    if (file)
        set(d, CFSTR("filename"), take_text(&f, coding));
    set(d, CFSTR("identifier"), take_text(&f, coding));
    if (picture || oldPicture || file || !strcmp(f.name, "PRIV"))
        set(d, CFSTR("data"), CFDataCreate(NULL, f.p, f.end - f.p));
    else if (link)
        set(d, CFSTR("text"), take_link(&f));
    else
        set(d, CFSTR("text"), take_text(&f, coding));
    return d;
}

static CFMutableDictionaryRef
old_dictionary(const UInt8 *p)
{
    CFMutableDictionaryRef d = dictionary();
    set(d, CFSTR("TIT2"), field(p + 3, 30));
    set(d, CFSTR("TPE1"), field(p + 33, 30));
    set(d, CFSTR("TALB"), field(p + 63, 30));
    set(d, CFSTR("TYER"), field(p + 93, 4));
    set(d, CFSTR("TRCK"), old_track(p));
    set(d, CFSTR("TCON"), genre_named(p[127]));
    CFStringRef comment = field(p + 97, 30);
    if (comment) {
        CFMutableDictionaryRef all = dictionary(), one = dictionary();
        set(one, CFSTR("identifier"), string(""));
        set(one, CFSTR("language"), string("eng"));
        set(one, CFSTR("text"), comment);
        set(all, CFSTR(""), one);
        set(d, CFSTR("COMM"), all);
    }
    return d;
}

/* A tag's frames by their names; NULL when there are none to be read. */
CFDictionaryRef
FinchID3CopyDictionary(const UInt8 *p, size_t n)
{
    if (n >= 128 && !memcmp(p, "TAG", 3))
        return old_dictionary(p);
    Tag t;
    Frame f;
    if (!open_tag(p, n, &t))
        return NULL;
    CFMutableDictionaryRef d = dictionary();
    while (next_frame(&t, &f)) {
        CFStringRef name = CFStringCreateWithCString(NULL, f.name, kCFStringEncodingISOLatin1);
        CFMutableDictionaryRef parts = parts_of(f);
        if (parts) {
            CFMutableDictionaryRef all = (CFMutableDictionaryRef)CFDictionaryGetValue(d, name);
            CFStringRef identifier = CFDictionaryGetValue(parts, CFSTR("identifier"));
            if (!all)
                set(d, name, all = dictionary());
            if (identifier)
                CFDictionarySetValue(all, identifier, parts);
            CFRelease(parts);
        } else if (*f.name == 'T') {
            set(d, name, frame_text(f));
        } else if (*f.name == 'W') {
            set(d, name, take_link(&f));
        } else {
            set(d, name, CFDataCreate(NULL, f.p, f.end - f.p));
        }
        CFRelease(name);
    }
    free(t.bytes);
    if (!CFDictionaryGetCount(d)) {
        CFRelease(d);
        return NULL;
    }
    return d;
}

/* --- the other files' --- */

static CFMutableDictionaryRef
info_of(AudioFileID f)
{
    if (!f->info)
        f->info = dictionary();
    return f->info;
}

/* An ID3 tag in a file, instead of what else the file says. */
void
FinchReadID3Tag(AudioFileID f, SInt64 at, UInt32 size)
{
    UInt8 *bytes = size && size < 1 << 28 ? malloc(size) : NULL;
    if (bytes && read_exact(f, at, size, bytes)) {
        f->tagOffset = at, f->tagSize = FinchID3TagSize(bytes, size), f->tagged = true;
        CFMutableDictionaryRef info = dictionary();
        FinchID3Tell(info, bytes, size);
        if (f->info)
            CFRelease(f->info);
        f->info = info;
    }
    free(bytes);
}

/* A chunk of an AIFF or a WAVE file that says something. */
void
FinchReadTextChunk(AudioFileID f, const UInt8 *name, SInt64 at, UInt32 size)
{
    static const struct {
        char name[5];
        CFStringRef key;
    } names[] = {
        {"INAM", CFSTR(kAFInfoDictionary_Title)},     {"IART", CFSTR(kAFInfoDictionary_Artist)},
        {"ICMT", CFSTR(kAFInfoDictionary_Comments)},  {"ICOP", CFSTR(kAFInfoDictionary_Copyright)},
        {"IGNR", CFSTR(kAFInfoDictionary_Genre)},     {"ISFT", CFSTR(kAFInfoDictionary_EncodingApplication)},
        {"NAME", CFSTR(kAFInfoDictionary_Title)},     {"AUTH", CFSTR(kAFInfoDictionary_Artist)},
        {"ANNO", CFSTR(kAFInfoDictionary_Comments)},  {"(c) ", CFSTR(kAFInfoDictionary_Copyright)},
    };
    if (f->tagged || !size || size > 1 << 20)
        return;
    UInt8 *bytes = malloc(size);
    if (bytes && read_exact(f, at, size, bytes)) {
        if (!memcmp(name, "LIST", 4)) {
            if (size >= 4 && !memcmp(bytes, "INFO", 4))
                for (size_t i = 4; i + 8 <= size;) {
                    size_t n = le32(bytes + i + 4);
                    FinchReadTextChunk(f, bytes + i, at + (SInt64)i + 8, (UInt32)(n > size - i - 8 ? size - i - 8 : n));
                    if (n > size - i - 8)
                        break;
                    i += 8 + n + (n & 1);
                }
        } else {
            for (size_t i = 0; i < sizeof names / sizeof *names; i++)
                if (!memcmp(names[i].name, name, 4))
                    tell(info_of(f), names[i].key,
                         CFStringCreateWithBytes(NULL, bytes, (CFIndex)strnlen((char *)bytes, size), kCFStringEncodingISOLatin1, false));
        }
    }
    free(bytes);
}

enum { ITEM_GENRE = 0xa967656e };

static const struct {
    UInt32 name;
    CFStringRef key;
    bool written; /* (macOS doesn't tell it back) */
} items[] = {
    {0xa96e616d, CFSTR(kAFInfoDictionary_Title), false},      {0xa9415254, CFSTR(kAFInfoDictionary_Artist), false},
    {0xa9616c62, CFSTR(kAFInfoDictionary_Album), false},      {0xa9636d74, CFSTR(kAFInfoDictionary_Comments), false},
    {ITEM_GENRE, CFSTR(kAFInfoDictionary_Genre), false},      {0xa9646179, CFSTR(kAFInfoDictionary_Year), false},
    {0xa9777274, CFSTR(kAFInfoDictionary_Composer), false},   {0xa9746f6f, CFSTR(kAFInfoDictionary_EncodingApplication), false},
    {0xa9617574, CFSTR(kAFInfoDictionary_Lyricist), false},   {'cprt', CFSTR(kAFInfoDictionary_Copyright), false},
    {0xa9737433, CFSTR(kAFInfoDictionary_SubTitle), true},    {'isrc', CFSTR(kAFInfoDictionary_ISRC), true},
};

/* One of iTunes' items in an MPEG-4 file: the kind and the bytes of its first value. */
void
FinchTellItem(AudioFileID f, UInt32 name, UInt32 kind, const UInt8 *p, size_t n)
{
    if (name == 'covr') {
        if (!f->artwork && n)
            f->artwork = CFDataCreate(NULL, p, (CFIndex)n);
    } else if (name == 'gnre' && n == 2) {
        tell(info_of(f), CFSTR(kAFInfoDictionary_Genre), be16(p) ? genre_named(be16(p) - 1u) : NULL);
    } else if (name == 'tmpo' && kind == 21 && n == 2) {
        tell(info_of(f), CFSTR(kAFInfoDictionary_Tempo), CFStringCreateWithFormat(NULL, NULL, CFSTR("%u"), be16(p)));
    } else if (name == 'trkn' && n >= 6 && be16(p + 2)) {
        tell(info_of(f), CFSTR(kAFInfoDictionary_TrackNumber),
             be16(p + 4) ? CFStringCreateWithFormat(NULL, NULL, CFSTR("%u/%u"), be16(p + 2), be16(p + 4))
                         : CFStringCreateWithFormat(NULL, NULL, CFSTR("%u"), be16(p + 2)));
    } else if (kind == 1) {
        for (size_t i = 0; i < sizeof items / sizeof *items; i++)
            if (items[i].name == name && !items[i].written)
                tell(info_of(f), items[i].key, CFStringCreateWithBytes(NULL, p, (CFIndex)n, kCFStringEncodingUTF8, false));
    }
}

/* --- writing them --- */

static void
gather_pair(const void *key, const void *value, void *context)
{
    Buf *o = context;
    char text[4096];
    if (CFGetTypeID(key) != CFStringGetTypeID() || CFGetTypeID(value) != CFStringGetTypeID())
        return;
    size_t start = o->n;
    for (int i = 0; i < 2; i++) {
        if (!CFStringGetCString(i ? value : key, text, sizeof text, kCFStringEncodingUTF8)) {
            o->n = start;
            return;
        }
        put(o, text, strlen(text) + 1);
    }
    uint32_t count = be32(o->b) + 1;
    o->b[0] = (UInt8)(count >> 24), o->b[1] = (UInt8)(count >> 16), o->b[2] = (UInt8)(count >> 8), o->b[3] = (UInt8)count;
}

/* CAF's: a count, then keys and values, each ended by a zero. */
void
FinchPutInfoChunk(AudioFileID f, Buf *o)
{
    if (!f->info || !CFDictionaryGetCount(f->info))
        return;
    Buf all = {0};
    put_be32(&all, 0);
    CFDictionaryApplyFunction(f->info, gather_pair, &all);
    put(o, "info", 4);
    put_be64(o, all.n);
    put(o, all.b, all.n);
    free(all.b);
}

/* Puts the info chunk of a CAF file among those before its sound, which stays where it is. */
OSStatus
FinchRewriteInfoChunk(AudioFileID f)
{
    Buf o = {0};
    UInt8 head[12];
    OSStatus e = kAudioFileInvalidFileError;
    SInt64 at = 8;
    if (!read_exact(f, 0, 8, head))
        return e;
    put(&o, head, 8);
    while (read_exact(f, at, 12, head) && memcmp(head, "data", 4)) {
        SInt64 size = (SInt64)be64(head + 4);
        UInt8 *chunk = size >= 0 && size < f->dataOffset ? malloc((size_t)size + 12) : NULL;
        if (!chunk || !read_exact(f, at, (UInt32)size + 12, chunk)) {
            free(chunk), free(o.b);
            return e;
        }
        if (memcmp(head, "free", 4) && memcmp(head, "info", 4))
            put(&o, chunk, (size_t)size + 12);
        free(chunk);
        at += size + 12;
    }
    FinchPutInfoChunk(f, &o);
    if (at + 16 != f->dataOffset || ((SInt64)o.n != at && (SInt64)o.n + 12 > at)) {
        e = kAudioFileNotOptimizedError; /* (no room for it) */
    } else {
        if ((SInt64)o.n < at) {
            put(&o, "free", 4);
            put_be64(&o, (uint64_t)at - o.n - 8);
            put_zeros(&o, (size_t)at - o.n);
        }
        e = raw_write(f, 0, (UInt32)o.n, o.b);
    }
    free(o.b);
    return e;
}

/* One of iTunes' items, with one value. */
static void
put_item(Buf *o, UInt32 name, UInt32 kind, const void *value, size_t n)
{
    put_be32(o, (uint32_t)n + 24);
    put_be32(o, name);
    put_be32(o, (uint32_t)n + 16);
    put(o, "data", 4);
    put_be32(o, kind);
    put_be32(o, 0);
    put(o, value, n);
}

void
FinchPutItems(AudioFileID f, Buf *o)
{
    CFIndex n = f->info ? CFDictionaryGetCount(f->info) : 0;
    for (size_t i = 0; n && i < sizeof items / sizeof *items; i++) {
        char text[4096];
        CFStringRef value = CFDictionaryGetValue(f->info, items[i].key);
        if (!value || CFGetTypeID(value) != CFStringGetTypeID() || !CFStringGetCString(value, text, sizeof text, kCFStringEncodingUTF8) || !*text)
            continue;
        if (items[i].name == ITEM_GENRE)
            for (UInt16 g = 0; g < sizeof genres / sizeof *genres; g++)
                if (!strcmp(genres[g], text)) {
                    put_item(o, 'gnre', 0, (UInt8[]){(UInt8)((g + 1) >> 8), (UInt8)(g + 1)}, 2);
                    *text = 0;
                    break;
                }
        if (*text)
            put_item(o, items[i].name, 1, text, strlen(text));
    }
    CFStringRef tempo = n ? CFDictionaryGetValue(f->info, CFSTR(kAFInfoDictionary_Tempo)) : NULL;
    if (tempo && CFGetTypeID(tempo) == CFStringGetTypeID()) {
        SInt32 beats = CFStringGetIntValue(tempo);
        if (beats > 0 && beats < 1 << 16)
            put_item(o, 'tmpo', 21, (UInt8[]){(UInt8)(beats >> 8), (UInt8)beats}, 2);
    }
    CFStringRef track = n ? CFDictionaryGetValue(f->info, CFSTR(kAFInfoDictionary_TrackNumber)) : NULL;
    char text[64];
    unsigned number = 0, of = 0;
    if (track && CFGetTypeID(track) == CFStringGetTypeID() && CFStringGetCString(track, text, sizeof text, kCFStringEncodingUTF8) &&
        sscanf(text, "%u/%u", &number, &of) >= 1)
        put_item(o, 'trkn', 0, (UInt8[]){0, 0, (UInt8)(number >> 8), (UInt8)number, (UInt8)(of >> 8), (UInt8)of, 0, 0}, 8);
    if (f->artwork) {
        const UInt8 *p = CFDataGetBytePtr(f->artwork);
        CFIndex size = CFDataGetLength(f->artwork);
        put_item(o, 'covr', size > 1 && p[0] == 0xff && p[1] == 0xd8 ? 13 : 14, p, (size_t)size);
    }
}

/* Vorbis' "NAME=value", as Ogg and FLAC files have them. */
static void
tell_comment(AudioFileID f, const char *text, size_t n)
{
    static const struct {
        const char *name;
        CFStringRef key;
    } names[] = {
        {"TITLE", CFSTR(kAFInfoDictionary_Title)},         {"ARTIST", CFSTR(kAFInfoDictionary_Artist)},
        {"ALBUM", CFSTR(kAFInfoDictionary_Album)},         {"COMPOSER", CFSTR(kAFInfoDictionary_Composer)},
        {"GENRE", CFSTR(kAFInfoDictionary_Genre)},         {"DATE", CFSTR(kAFInfoDictionary_RecordedDate)},
        {"COPYRIGHT", CFSTR(kAFInfoDictionary_Copyright)}, {"ISRC", CFSTR(kAFInfoDictionary_ISRC)},
        {"TRACKNUMBER", CFSTR(kAFInfoDictionary_TrackNumber)},
    };
    const char *equals = memchr(text, '=', n);
    for (size_t i = 0; equals && i < sizeof names / sizeof *names; i++)
        if (strlen(names[i].name) == (size_t)(equals - text) && !strncasecmp(names[i].name, text, (size_t)(equals - text)))
            tell(info_of(f), names[i].key,
                 CFStringCreateWithBytes(NULL, (const UInt8 *)equals + 1, text + n - equals - 1, kCFStringEncodingUTF8, false));
}

/* Who wrote the file, then a count and that many comments, each after its length. */
void
FinchTellComments(AudioFileID f, const UInt8 *p, size_t n)
{
    if (n < 8)
        return;
    size_t at = 4, vendor = le32(p);
    if (vendor > n - 8)
        return;
    if (vendor && !f->encoder)
        f->encoder = CFStringCreateWithBytes(NULL, p + 4, (CFIndex)vendor, kCFStringEncodingUTF8, false);
    at += vendor;
    UInt32 count = le32(p + at);
    at += 4;
    for (UInt32 i = 0; i < count && n - at >= 4; i++) {
        size_t size = le32(p + at);
        at += 4;
        if (size > n - at)
            return;
        tell_comment(f, (const char *)p + at, size);
        at += size;
    }
}

/* FLAC's picture: its kind, what sort of file it is, a description, four numbers of its size, and its bytes. */
void
FinchReadPicture(AudioFileID f, SInt64 at, UInt32 size)
{
    UInt8 *p = malloc(size);
    if (p && read_exact(f, at, size, p)) {
        size_t i = 4;
        for (int skip = 0; skip < 2 && i + 4 <= size; skip++)
            i += 4 + (size_t)be32(p + i);
        i += 16;
        if (i + 4 <= size && be32(p + i) <= size - i - 4)
            f->artwork = CFDataCreate(NULL, p + i + 4, (CFIndex)be32(p + i));
    }
    free(p);
}
