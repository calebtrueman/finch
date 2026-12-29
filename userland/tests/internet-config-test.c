/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Internet Config: URLs in a text, tables of files and the profile. The user's preferences are neither read nor written. */
#include <Carbon/Carbon.h>
#include <dlfcn.h>
#include <stdio.h>

#define P(...) printf(__VA_ARGS__)
static ICInstance ic;

static void
parse(const char *hint, const char *text, long from, long to)
{
    Handle url = NewHandle(0);
    long start = from, end = to;
    Str255 h;
    h[0] = (UInt8)strlen(hint);
    memcpy(h + 1, hint, h[0]);
    P("[%s] %ld-%ld \"%s\"", hint, from, to, text);
    P(": %d", ICParseURL(ic, h, text, (long)strlen(text), &start, &end, url));
    P(" %ld-%ld '%.*s'\n", start, end, (int)GetHandleSize(url), *url);
    DisposeHandle(url);
}

static void
show(const char *what, OSStatus error, const ICMapEntry *e)
{
    P("%s: %d", what, error);
    if (!error)
        P(" length %d fixed %d version %d %x %x %x flags %x [%.*s] [%.*s] [%.*s] [%.*s] [%.*s]", e->totalLength, e->fixedLength, e->version, e->fileType, e->fileCreator,
          e->postCreator, e->flags, e->extension[0], e->extension + 1, e->creatorAppName[0], e->creatorAppName + 1, e->postAppName[0], e->postAppName + 1,
          e->MIMEType[0], e->MIMEType + 1, e->entryName[0], e->entryName + 1);
    P("\n");
}

int
main(void)
{
    setvbuf(stdout, NULL, _IOLBF, 0);
    Dl_info info;
    dladdr((void *)ICParseURL, &info);
    P("%s\n", info.dli_fname);
    P("start %d", ICStart(&ic, 'Fnch'));
    P(" %d, nowhere %d\n", ic != NULL, ICStart(NULL, 'Fnch'));
    UInt32 version = 0;
    P("version %d", ICGetVersion(ic, kICComponentVersion, &version));
    P(" %x", version);
    P(" %d", ICGetVersion(ic, kICNumVersion, &version));
    P(" %x other %d\n", version, ICGetVersion(ic, 2, &version));
    ICPerm permission = 9;
    P("permission %d", ICGetPerm(ic, &permission));
    P(" %d end %d\n", permission, ICEnd(ic));
    P("begin %d again %d with another %d", ICBegin(ic, icReadOnlyPerm), ICBegin(ic, icReadOnlyPerm), ICBegin(ic, 7));
    ICGetPerm(ic, &permission);
    P(" permission %d", permission);
    P(" end %d %d\n", ICEnd(ic), ICEnd(ic));
    ICProfileID profile = 99;
    long n = 0;
    P("profile %d", ICGetCurrentProfile(ic, &profile));
    P(" %d", profile);
    P(" count %d", ICCountProfiles(ic, &n));
    P(" %ld first %d", n, ICGetIndProfile(ic, 1, &profile));
    P(" %d second %d\n", profile, ICGetIndProfile(ic, 2, &profile));

    parse("", "<http://a.b/x>", 0, 14);
    parse("", "(a:b)", 0, 5);
    parse("", "a (http://b/) c", 5, 5);
    parse("", "[http://b/]", 3, 3);
    parse("", "{http://b/}", 3, 3);
    parse("", "'http://b/'", 3, 3);
    parse("", "\"http://b/\"", 3, 3);
    parse("", "x<http://b/>y", 5, 5);
    parse("", "a <b http://b/> c", 7, 7);
    parse("ftp", "a.b/x", 0, 5);
    parse("news", "comp.x", 1, 1);
    parse("http", "joe@a.b", 1, 1);
    parse("mailto", "a:b", 1, 1);
    parse("mailto", "joe@a.b", 0, 7);
    parse("http", "www.a.b", 0, 7);
    parse("", "www.a.b", 2, 2);
    parse("", "WWW.a.b", 1, 1);
    parse("", "  http://b/  ", 0, 13);
    parse("", "url:http://b", 0, 12);
    parse("", "URL:http://a.b", 6, 6);
    parse("", "<URL:http://a.b/x>", 8, 8);
    parse("", "<http://a.b/\n c>", 3, 3);
    parse("", "<http://a.b", 3, 3);
    parse("", "http://a.b>", 3, 3);
    parse("", "http://b/", 9, 9);
    parse("http:", "a.b", 0, 3);
    parse("", "a http://b/ c", 11, 11);
    parse("", "a http://b/ c", 2, 2);
    parse("telnet", "a.b", 0, 3);
    parse("", "see http://a.b/c?d=1, ok", 0, 24);
    parse("", "see http://a.b/c?d=1, ok", 8, 8);
    parse("", "see http://a.b/c?d=1, ok", 1, 1);
    parse("", "joe@a.b", 0, 7);
    parse("", "ftp.a.b/x", 0, 9);
    parse("", "nothing here", 0, 12);
    parse("", "http://a.b/\r\n c", 5, 5);
    parse("", "foo:bar", 2, 2);
    parse("", "", 0, 0);
    parse("", "http://a b", 0, 10);
    parse("", "file:///x/y", 2, 2);

    Handle url = NULL, text = NULL;
    AppleEvent event = {typeNull, NULL};
    P("an event without a URL %d\n", ICCreateGURLEvent(ic, 'Fnch', NULL, &event));
    PtrToHand("http://a.b/", &url, 11);
    P("an event %d", ICCreateGURLEvent(ic, 'Fnch', url, &event));
    AEPrintDescToHandle(&event, &text);
    P(" %s\n", *text);

    Handle entries = NewHandle(0);
    ICMapEntry e;
    long at = 0;
    P("empty: count %d", ICCountMapEntries(ic, entries, &n));
    P(" %ld first %d at 0 %d delete %d set %d", n, ICGetIndMapEntry(ic, entries, 1, &at, &e), ICGetMapEntry(ic, entries, 0, &e), ICDeleteMapEntry(ic, entries, 0),
      ICSetMapEntry(ic, entries, 0, &e));
    P(" by name %d by type %d\n", ICMapEntriesFilename(ic, entries, "\pa.b", &e), ICMapEntriesTypeCreator(ic, entries, 'a', 'b', "\p", &e));
    memset(&e, 0, sizeof e);
    e.fixedLength = kICMapFixedLength;
    e.fileType = 'AAAA', e.fileCreator = 'BBBB', e.postCreator = 'CCCC';
    e.flags = kICMapBinaryMask | kICMapDataForkMask;
    memcpy(e.extension, "\p.fnch", 6);
    memcpy(e.creatorAppName, "\pApp", 4);
    memcpy(e.postAppName, "\pPost", 5);
    memcpy(e.MIMEType, "\pa/b", 4);
    memcpy(e.entryName, "\pEntry", 6);
    P("add %d:", ICAddMapEntry(ic, entries, &e));
    for (Size i = 0; i < GetHandleSize(entries); i++)
        P(" %02x", (UInt8)(*entries)[i]);
    memcpy(e.extension, "\p.tar.fnch", 10);
    e.fileType = 'DDDD';
    P("\nadd %d", ICAddMapEntry(ic, entries, &e));
    ICCountMapEntries(ic, entries, &n);
    P(" count %ld\n", n);
    show("a.fnch", ICMapEntriesFilename(ic, entries, "\pa.fnch", &e), &e);
    show("a.tar.FNCH", ICMapEntriesFilename(ic, entries, "\pa.tar.FNCH", &e), &e);
    show("a.none", ICMapEntriesFilename(ic, entries, "\pa.none", &e), &e);
    show("by type", ICMapEntriesTypeCreator(ic, entries, 'AAAA', 'BBBB', "\pq", &e), &e);
    show("type of one, name of the other", ICMapEntriesTypeCreator(ic, entries, 'AAAA', 'ZZZZ', "\pq.tar.fnch", &e), &e);
    show("no such type", ICMapEntriesTypeCreator(ic, entries, 'ZZZZ', 'BBBB', "\pq.fnch", &e), &e);
    show("second", ICGetIndMapEntry(ic, entries, 2, &at, &e), &e);
    P("at %ld\n", at);
    show("outside", ICGetMapEntry(ic, entries, 5000, &e), &e);
    ICGetMapEntry(ic, entries, 0, &e);
    memcpy(e.entryName, "\pLonger entry", 13);
    P("set %d size %ld\n", ICSetMapEntry(ic, entries, 0, &e), GetHandleSize(entries));
    show("first", ICGetMapEntry(ic, entries, 0, &e), &e);
    P("delete %d size %ld\n", ICDeleteMapEntry(ic, entries, 0), GetHandleSize(entries));
    show("first", ICGetMapEntry(ic, entries, 0, &e), &e);
    P("stop %d", ICStop(ic));
    P(" again %d; none %d\n", ICStop(ic), ICStop(NULL));
    return 0;
}
