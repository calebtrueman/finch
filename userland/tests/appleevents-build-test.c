/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-appleevents-build-test: descriptors and Apple events made from a format (AEBuildDesc, AEBuildParameters,
 * AEBuildAppleEvent) and written piece by piece (AEStream): what is made, and what each mistake is called and where.
 */
#include <CoreServices/CoreServices.h>
#include <dlfcn.h>
#include <stdio.h>
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

static void show(const AEDesc *desc)
{
    Handle text = NULL;
    OSStatus status = AEPrintDescToHandle(desc, &text);
    if (status)
        printf("(print %d)", (int)status);
    else
        printf("%s", *text);
    if (text)
        DisposeHandle(text);
}

static void bytes(const AEDesc *desc)
{
    Size size = AEGetDescDataSize(desc);
    UInt32 type = CFSwapInt32HostToBig(desc->descriptorType);
    UInt8 data[256];
    printf(" '%.4s'", (char *)&type);
    if (size > 0 && size <= (Size)sizeof data && !AECheckIsRecord(desc) && desc->descriptorType != typeAEList && !AEGetDescData(desc, data, size)) {
        printf(" %ld:", (long)size);
        for (Size i = 0; i < size; i++)
            printf("%02x", data[i]);
    }
}

static void report(OSStatus status, const AEBuildError *error, AEDesc *desc)
{
    printf("%d", (int)status);
    if (error->fError || status)
        printf(" error %u at %u", (unsigned)error->fError, (unsigned)error->fErrorPos);
    if (!status) {
        printf(" ");
        show(desc);
        bytes(desc);
        AEDisposeDesc(desc);
    }
    printf("\n");
}

static void build(const char *format, ...)
{
    AEDesc desc = {typeNull, NULL};
    AEBuildError error = {99, 99};
    va_list args;
    va_start(args, format);
    OSStatus status = vAEBuildDesc(&desc, &error, format, args);
    va_end(args);
    printf("%s -> ", format);
    report(status, &error, &desc);
}

static void formats(void)
{
    /* numbers, types and strings */
    static const char *const plain[] = {
        "1", "-1", "0", "2147483647", "2147483648", "-2147483648", "4294967296", "99999999999", " 12 ", "+5", "1.5", "- 5", "-",
        "abcd", "ab", "a", "abcde", "'abcd'", "'ab'", "'a b '", "'abcde'", "''", "'ab", "a1_b", "_abc", "null", "null()", "true", "bool(1)",
        "\xD2hello\xD3", "\xD2\xD3", "\xD2open", "\"hello\"", "\"\"", "\"it's\"", "\"open", "TEXT(\"abc\")", "TEXT('abcd')", "utxt(\"abc\")", "utf8(\"abc\")",
        "long(5)", "shor(5)", "shor(70000)", "shor(-5)", "comp(5)", "magn(5)", "doub(5)", "sing(5)", "enum(abcd)", "type(abcd)", "type('ab')", "long(abcd)",
        "long(\"12\")", "long(\"x\")", "TEXT(5)", "abcd(5)", "abcd()", "null(5)", "TEXT()", "long()", "'long'(5)", "long (5)", "long(5", "long(5))", "long(5 6)",
        "$00112233$", "abcd($0011$)", "abcd($00 11 aB$)", "abcd($001$)", "abcd($00", "abcd($0g$)", "abcd(\xC7" "0011\xC8)", "\xC7" "0011\xC8", "abcd($$)", "abcd(\xC7" "0011$)", "abcd(\xC7" "0011",
        "", " ", ")", "]", "}", ",", ":", "#", "5 6", "5,", "abcd abcd", "\xE9" "bc", "1abc", "0x12",
        /* lists */
        "\"a\\\"b\\\\c\"", "utxt(\"a\\\"b\")", "ut16(\"ab\")", "utxt(\"caf\xC3\xA9\")", "'a\\'b'", "(5)", "(abcd)", "(\"x\")", "()", "($00$)", "a~b", "a.b", "a-b", "5abc", "\t5\n", "-abc", "long(-5)", "long(-)",
        "[]", "[1]", "[1,2,3]", "[1, abcd, \"x\", [2]]", "[1,]", "[,1]", "[1", "[1 2]", "[", "[1}", "[ ]", "abcd([1,2])", "list([1])", "abcd[1]", "TEXT([1])", "[1,2] ",
        /* records */
        "{}", "{abcd:1}", "{abcd:1, efgh:\"x\"}", "{'ab':1}", "{ab:1}", "{abcd:1", "{abcd 1}", "{abcd}", "{:1}", "{1:1}", "{abcd:}", "{abcd:1,}", "{", "{abcd:1]", "{ }",
        "rcrd{abcd:1}", "rcrd({abcd:1})", "rcrd { abcd : 1 }", "abcd({})", "abcd{}", "{abcd:{efgh:1}}", "{abcd:1,abcd:2}", "{~abcd:1}",
        "obj {want:type(cwin), from:null(), form:indx, seld:1}", "obj {want:type('docu'),from:'null'(),form:name,seld:\"x\"}", "long({abcd:1})",
        "reco{abcd:1}", "[{abcd:1},{abcd:2}]",
    };
    for (size_t i = 0; i < sizeof plain / sizeof *plain; i++) {
        AEDesc desc = {typeNull, NULL};
        AEBuildError error = {99, 99};
        OSStatus status = AEBuildDesc(&desc, &error, plain[i]);
        for (const char *p = plain[i]; *p; p++)
            printf(*p & 0x80 ? "\\x%02X" : "%c", *p & 0xff);
        printf(" -> ");
        report(status, &error, &desc);
    }
}

static void arguments(void)
{
    puts("== arguments");
    AEDesc five = {typeNull, NULL}, list = {typeNull, NULL}, back = {typeNull, NULL};
    SInt32 value = 5;
    AECreateDesc(typeSInt32, &value, 4, &five);
    AECreateList(NULL, 0, false, &list);
    AEPutDesc(&list, 0, &five);
    build("@", &five);
    build("@", &list);
    build("[@,@]", &five, &list);
    build("{abcd:@}", &five);
    build("TEXT(@)", "a string");
    build("TEXT(@)", "");
    build("(@)", &five);
    build("long(@)", 7);
    build("magn(@)", 7u);
    build("enum(@)", 'abcd');
    build("type(@)", 'abcd');
    build("shor(@)", 70007);
    build("ushr(@)", 7);
    build("comp(@)", (SInt64)1 << 40);
    build("ucom(@)", (UInt64)1 << 40);
    build("bool(@)", 1);
    build("bool(@)", 0);
    build("sing(@)", 1.5);
    build("doub(@)", 1.5);
    build("utf8(@)", 3, "a string"); /* any other type: a length and a pointer */
    build("null(@)", 0, "");
    build("[long(@), utf8(@), @]", 9, 2, "ab", &five);
    Handle handle = NewHandle(3);
    memcpy(*handle, "xyz", 3);
    build("TEXT(@@)", handle);
    build("abcd(@@)", handle);
    build("abcd(@@", handle);
    build("@@", handle);
    build("abcd(@", 1, "x");
    build("abcd(@ 1)", 1, "x");
    DisposeHandle(handle);
    /* no error asked for, and one without the other */
    printf("no error record: %d\n", (int)AEBuildDesc(&back, NULL, "["));
    printf("no error record, fine: %d\n", (int)AEBuildDesc(&back, NULL, "1"));
    AEDisposeDesc(&back);
    AEDisposeDesc(&five);
    AEDisposeDesc(&list);
}

static void event(const char *format, ...)
{
    AppleEvent made = {typeNull, NULL};
    AEBuildError error = {99, 99};
    SInt32 pid = 1;
    va_list args;
    va_start(args, format);
    OSStatus status = vAEBuildAppleEvent('abcd', 'efgh', typeKernelProcessID, &pid, sizeof pid, 7, 9, &made, &error, format, args);
    va_end(args);
    printf("event %s -> ", format);
    report(status, &error, &made);
}

static void parameters(const char *format, ...)
{
    AppleEvent made = {typeNull, NULL};
    AEBuildError error = {99, 99};
    SInt32 pid = 1;
    AEAddressDesc target;
    AECreateDesc(typeKernelProcessID, &pid, sizeof pid, &target);
    AECreateAppleEvent('abcd', 'efgh', &target, 7, 9, &made);
    AEPutParamPtr(&made, 'befo', typeSInt32, &pid, 4);
    va_list args;
    va_start(args, format);
    OSStatus status = vAEBuildParameters(&made, &error, format, args);
    va_end(args);
    printf("parameters %s -> %d", format, (int)status);
    if (status || error.fError)
        printf(" error %u at %u", (unsigned)error.fError, (unsigned)error.fErrorPos);
    printf(" ");
    show(&made);
    printf("\n");
    AEDisposeDesc(&made);
    AEDisposeDesc(&target);
}

static void events(void)
{
    puts("== events");
    event("");
    event("'----':1");
    event("----:1");
    event("'----':1, abcd:\"x\"");
    event("'----':[1,2], ~abcd:TEXT(@)", "optional");
    event("~abcd:1, ~efgh:2");
    event("abcd:1, ~efgh:2");
    event("~efgh:2, abcd:1");
    event("'----':1,");
    event("'----' 1");
    event("abcd:1 efgh:2");
    event("{abcd:1}");
    event("subj:null()");
    event("abcd:1, abcd:2");
    event("'----':obj {want:type(prop), from:null(), form:prop, seld:type(pnam)}");
    event("1:1");
    parameters("abcd:1");
    parameters("abcd:@@@", 1);
    parameters("abcd:[");
    parameters("befo:2");
    parameters("");
    parameters("~opti:3, more:4");
    AppleEvent made = {typeNull, NULL};
    AEBuildError error = {99, 99};
    OSStatus status = AEBuildAppleEvent('abcd', 'efgh', typeApplicationBundleID, "com.example.nobody", 18, kAutoGenerateReturnID, kAnyTransactionID, &made,
                                        &error, "'----':long(@)", 3);
    DescType type;
    char target[64] = "";
    Size size = 0;
    printf("by bundle: %d", (int)status);
    if (!status) {
        AEGetAttributePtr(&made, keyAddressAttr, typeWildCard, &type, target, sizeof target, &size);
        printf(" %d %.*s", type == typeApplicationBundleID, (int)size, target);
        AEDisposeDesc(&made);
    }
    status = AEBuildParameters(&made, &error, "abcd:1");
    printf("\nparameters of nothing: %d\n", (int)status);
}

static void closed(const char *what, AEStreamRef s)
{
    AEDesc desc = {typeNull, NULL};
    OSStatus status = AEStreamClose(s, &desc);
    printf("%s: %d ", what, (int)status);
    if (!status) {
        show(&desc);
        bytes(&desc);
        AEDisposeDesc(&desc);
    }
    printf("\n");
}

#define P(call) printf("  %s %d\n", #call, (int)(call))

static void streams(void)
{
    puts("== streams");
    SInt32 one = 1, two = 2;
    AEDesc number;
    AECreateDesc(typeSInt32, &two, 4, &number);

    AEStreamRef s = AEStreamOpen();
    printf("open %d\n", s != NULL);
    closed("nothing", s);

    s = AEStreamOpen();
    P(AEStreamWriteDesc(s, typeSInt32, &one, 4));
    closed("one", s);

    s = AEStreamOpen();
    P(AEStreamWriteDesc(s, typeSInt32, &one, 4));
    P(AEStreamWriteDesc(s, typeSInt32, &two, 4));
    closed("two", s);

    s = AEStreamOpen();
    P(AEStreamOpenDesc(s, typeUTF8Text));
    P(AEStreamWriteData(s, "abc", 3));
    P(AEStreamWriteData(s, "", 0));
    P(AEStreamWriteData(s, "defgh", 5));
    P(AEStreamCloseDesc(s));
    closed("in pieces", s);

    s = AEStreamOpen();
    P(AEStreamWriteAEDesc(s, &number));
    closed("a descriptor", s);

    s = AEStreamOpen();
    P(AEStreamOpenList(s));
    P(AEStreamWriteDesc(s, typeSInt32, &one, 4));
    P(AEStreamWriteDesc(s, typeUTF8Text, "x", 1));
    P(AEStreamOpenList(s));
    P(AEStreamCloseList(s));
    P(AEStreamOpenRecord(s, typeAERecord));
    P(AEStreamWriteKeyDesc(s, 'abcd', typeSInt32, &two, 4));
    P(AEStreamCloseRecord(s));
    P(AEStreamWriteAEDesc(s, &number));
    P(AEStreamCloseList(s));
    closed("list", s);

    s = AEStreamOpen();
    P(AEStreamOpenRecord(s, 'rcrd'));
    P(AEStreamWriteKeyDesc(s, 'abcd', typeSInt32, &one, 4));
    P(AEStreamOpenKeyDesc(s, 'text', typeUTF8Text));
    P(AEStreamWriteData(s, "hello", 5));
    P(AEStreamCloseDesc(s));
    P(AEStreamWriteKey(s, 'list'));
    P(AEStreamOpenList(s));
    P(AEStreamCloseList(s));
    P(AEStreamWriteKey(s, 'desc'));
    P(AEStreamWriteAEDesc(s, &number));
    P(AEStreamSetRecordType(s, 'chng'));
    P(AEStreamCloseRecord(s));
    closed("record", s);

    puts("mistakes");
    s = AEStreamOpen();
    P(AEStreamWriteData(s, "x", 1));
    P(AEStreamCloseDesc(s));
    P(AEStreamWriteKey(s, 'abcd'));
    P(AEStreamWriteKeyDesc(s, 'abcd', typeSInt32, &one, 4));
    P(AEStreamOptionalParam(s, 'abcd'));
    closed("without a list or a record", s); /* (closing one that isn't there crashes macOS's) */

    s = AEStreamOpen();
    P(AEStreamOpenDesc(s, typeSInt32));
    P(AEStreamOpenDesc(s, typeSInt32));
    P(AEStreamOpenList(s));
    P(AEStreamCloseList(s));
    P(AEStreamCloseRecord(s));
    P(AEStreamWriteKey(s, 'abcd'));
    closed("a descriptor left open", s);

    s = AEStreamOpen();
    P(AEStreamOpenList(s));
    P(AEStreamWriteKey(s, 'abcd'));
    P(AEStreamCloseRecord(s));
    P(AEStreamCloseDesc(s));
    P(AEStreamSetRecordType(s, 'abcd'));
    closed("a list left open", s);

    s = AEStreamOpen();
    P(AEStreamOpenRecord(s, typeAERecord));
    P(AEStreamWriteDesc(s, typeSInt32, &one, 4));
    P(AEStreamOpenList(s));
    P(AEStreamCloseList(s));
    P(AEStreamWriteKey(s, 'abcd'));
    P(AEStreamWriteKey(s, 'efgh'));
    P(AEStreamCloseRecord(s));
    P(AEStreamWriteDesc(s, typeSInt32, &one, 4));
    P(AEStreamCloseRecord(s));
    closed("a record", s);

    s = AEStreamOpen();
    P(AEStreamWriteDesc(s, typeSInt32, &one, 4));
    printf("closed without a place: %d\n", (int)AEStreamClose(s, NULL));

    puts("events");
    SInt32 pid = 1;
    s = AEStreamCreateEvent('abcd', 'efgh', typeKernelProcessID, &pid, 4, 7, 9);
    printf("create %d\n", s != NULL);
    P(AEStreamWriteKeyDesc(s, '----', typeSInt32, &one, 4));
    P(AEStreamOptionalParam(s, 'opti'));
    P(AEStreamWriteKeyDesc(s, 'opti', typeSInt32, &two, 4));
    P(AEStreamOpenKeyDesc(s, 'text', typeUTF8Text));
    P(AEStreamWriteData(s, "hi", 2));
    P(AEStreamCloseDesc(s));
    P(AEStreamCloseRecord(s));
    closed("event", s);

    AppleEvent made = {typeNull, NULL};
    AEBuildAppleEvent('abcd', 'efgh', typeKernelProcessID, &pid, 4, 7, 9, &made, NULL, "'----':1, ~opti:2");
    s = AEStreamOpenEvent(&made);
    printf("open event %d, the event is %s\n", s != NULL, made.descriptorType == typeNull ? "taken" : "kept");
    if (s) {
        P(AEStreamWriteKeyDesc(s, 'more', typeSInt32, &two, 4));
        P(AEStreamWriteKeyDesc(s, '----', typeSInt32, &two, 4));
        closed("more in it", s);
    }
    AEDisposeDesc(&made);
    printf("open what is no event: %d\n", AEStreamOpenEvent(&number) != NULL);
    AEDisposeDesc(&number);
}

static void compare(void)
{
    puts("== compare");
    static const char *const pairs[][2] = {
        {"1", "1"}, {"1", "2"}, {"1", "shor(1)"}, {"1", "comp(1)"}, {"\"a\"", "\"a\""}, {"\"a\"", "\"b\""}, {"\"a\"", "\"A\""}, {"[1,2]", "[1,2]"}, {"[1,2]", "[2,1]"},
        {"[1]", "1"}, {"{abcd:1,efgh:2}", "{abcd:1,efgh:2}"}, {"{abcd:1,efgh:2}", "{efgh:2,abcd:1}"}, {"{abcd:1}", "rcrd{abcd:1}"}, {"null()", "null()"},
        {"TEXT(\"a\")", "utf8(\"a\")"}, {"enum(abcd)", "type(abcd)"}, {"doub(1)", "1"},
    };
    for (size_t i = 0; i < sizeof pairs / sizeof *pairs; i++) {
        AEDesc a = {typeNull, NULL}, b = {typeNull, NULL};
        AEBuildDesc(&a, NULL, pairs[i][0]);
        AEBuildDesc(&b, NULL, pairs[i][1]);
        Boolean same = 7;
        OSStatus status = AECompareDesc(&a, &b, &same);
        printf("%s and %s: %d %d\n", pairs[i][0], pairs[i][1], (int)status, same);
        AEDisposeDesc(&a);
        AEDisposeDesc(&b);
    }
}

static void resolved(AERemoteProcessResolverRef resolver, void *info)
{
    CFStreamError error = {9, 9};
    CFArrayRef found = AERemoteProcessResolverGetProcesses(resolver, &error);
    printf("%s: %d, error %ld %d\n", (char *)info, found != NULL, (long)error.domain, (int)error.error);
    CFRunLoopStop(CFRunLoopGetCurrent());
}

static void remote(void)
{
    puts("== remote processes");
    CFURLRef url = CFURLCreateWithString(NULL, CFSTR("eppc://127.0.0.1"), NULL);
    AERemoteProcessResolverRef resolver = AECreateRemoteProcessResolver(NULL, url);
    resolved(resolver, "at once");
    AEDisposeRemoteProcessResolver(resolver);
    resolver = AECreateRemoteProcessResolver(NULL, url);
    AERemoteProcessResolverContext context = {.info = "from the run loop"};
    AERemoteProcessResolverScheduleWithRunLoop(resolver, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode, resolved, &context);
    printf("stopped %d\n", CFRunLoopRunInMode(kCFRunLoopDefaultMode, 10, false) == kCFRunLoopRunStopped);
    AEDisposeRemoteProcessResolver(resolver);
    CFRelease(url);
}

int main(void)
{
    Dl_info info;
    setvbuf(stdout, NULL, _IONBF, 0);
    dladdr((const void *)AEBuildDesc, &info);
    printf("%s\n", info.dli_fname);
    formats();
    arguments();
    events();
    streams();
    compare();
    remote();
    return 0;
}
