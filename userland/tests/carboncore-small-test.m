/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* CarbonCore's smaller headers: fp.h, Debugging.h, Collections.h, LowMem.h, MacLocales.h and others. */
#import <Foundation/Foundation.h>
#include <CoreServices/CoreServices.h>
#include <dlfcn.h>
#include <math.h>
#include <pthread.h>
#include <sys/xattr.h>
#include <unistd.h>

#define P(...) printf(__VA_ARGS__)

static void
digits(const decimal *d)
{
    P("%d:%.*s:%d", d->sgn, d->sig.length, d->sig.text, d->exp);
}

static void
decimals(void)
{
    static const double values[] = {0, -0.0, 1, 1.5, 2.5, 0.1, 123456.789, 1e10, 1e-10, 9999.5, 99999, 0.05, 0.005, 5e-324, 1.7976931348623157e308, -42, 1.0 / 3, 1e22, INFINITY, -INFINITY, NAN};
    for (size_t i = 0; i < sizeof values / sizeof *values; i++) {
        P("num2dec %g:", values[i]);
        for (int style = 0; style < 2; style++) {
            for (int n = style ? -3 : 0; n < 40; n += n < 6 ? 1 : 11) {
                decform form = {(char)style, 0, (short)n};
                decimal d = {0};
                char text[200] = "";
                num2dec(&form, values[i], &d);
                P(" ");
                digits(&d);
                if (n < 0)
                    continue;
                dec2str(&form, &d, text);
                P("=%s", text);
            }
        }
        P("\n");
    }
    static const char *const strings[] = {"12345", "12355", "9999", "99.95", "0.5", "-7", "1e30", "5000000000", "-5000000000", "1.5", "2.5", "2.7", "-1.5", "32767.4", "40000", "  12", "+3", "abc", "", "-", ".", ".5", "5.", "1e", "1e+", "1e5x", "1.2.3", "00012.500", "000", "0.0", "inf", "-INF", "infinity", "NAN", "nan(5)", "nan(", "1e99999", "1e-99999", "123456789012345678901234567890123456789", "999999999999999999999999999999999999999", "12e-3 7", "1,000"};
    for (size_t i = 0; i < sizeof strings / sizeof *strings; i++) {
        short at = 0, more = 9;
        decimal d;
        str2dec(strings[i], &at, &d, &more);
        P("str2dec \"%s\" %d %d ", strings[i], at, more);
        digits(&d);
        double number = dec2num(&d);
        P(" num %.17g long %.17g s %d l %ld", isnan(number) ? 0 : number, isnan(number) ? 0 : (double)dec2numl(&d), dec2s(&d), dec2l(&d));
        if (fabs(number) < 1e38 && !isnan(number))
            P(" f %.9g", dec2f(&d));
        P("\n");
    }
    short at = 3, more = 0;
    decimal d;
    str2dec("ab 12 c", &at, &d, &more);
    P("from 3: %d %d ", at, more);
    digits(&d);
    P("\n");
    for (size_t i = 0; i < sizeof values / sizeof *values; i++) {
        long double in = values[i], out = 0;
        unsigned char x80[16] = {0};
        ldtox80(&in, (extended80 *)x80);
        P("x80 %g ", values[i]);
        for (int k = 0; k < 10; k++)
            P("%02x", x80[k]);
        x80told((const extended80 *)x80, &out);
        P(" %.17g\n", isnan((double)out) ? 0 : (double)out);
    }
    static const double rates[][2] = {{0.05, 10}, {0, 10}, {0.01, 0}, {-0.5, 3}, {-1, 2}, {-2, 2}, {1e-10, 1e5}, {0.1, -2}};
    for (size_t i = 0; i < sizeof rates / sizeof *rates; i++) {
        double c = compound(rates[i][0], rates[i][1]), a = annuity(rates[i][0], rates[i][1]);
        P("compound %.12g annuity %.12g\n", isnan(c) ? -99 : c, isnan(a) ? -99 : a);
    }
    double seed = 1;
    for (int i = 0; i < 5; i++) {
        double value = randomx(&seed);
        P("random %.0f %.0f\n", value, seed);
    }
    P("relation %d %d %d %d %d\n", relation(1, 2), relation(2, 1), relation(1, 1), relation(NAN, 1), relationl(0.0, -0.0));
}

static Boolean settings[4];
static void
option(SInt32 number, UInt32 command, Boolean *setting)
{
    P("  callback %d %u", number, command);
    if (command == kSetDebugOption)
        settings[number & 3] = *setting;
    else
        *setting = settings[number & 3];
    P(" %d\n", *setting);
}

static void
asserted(OSType signature, UInt32 options, const char *assertion, const char *exception, const char *error, const char *file, long line, void *value, ConstStr255Param message)
{
    P("  assert %x %x \"%s\" \"%s\" \"%s\" \"%s\" %ld %ld \"%.*s\"\n", signature, options, assertion, exception, error, file, line, (long)value, message[0], message + 1);
}

static void
debugging(void)
{
    P("component %d %d %d %d\n", NewDebugComponent('AAAA', "\pfirst", option), NewDebugComponent('BBBB', "\psecond", option), NewDebugComponent('AAAA', "\pagain", option), NewDebugComponent('CCCC', "\pnone", NULL));
    P("option %d %d %d %d\n", NewDebugOption('AAAA', 1, "\pone"), NewDebugOption('AAAA', 2, "\ptwo"), NewDebugOption('AAAA', 1, "\pone"), NewDebugOption('ZZZZ', 1, "\pone"));
    for (UInt32 i = 0; i < 4; i++) {
        OSType signature = 0;
        Str255 name = "";
        OSStatus error = GetDebugComponentInfo(i, &signature, name);
        P("component %u: %d %x\n", i, error, signature); /* (macOS leaves the name empty) */
        SInt32 number = 0;
        Boolean setting = 0;
        name[0] = 0;
        error = GetDebugOptionInfo(i, 'AAAA', &number, name, &setting);
        P("option %u: %d %d %.*s %d\n", i, error, number, name[0], name + 1, setting);
    }
    P("set %d", SetDebugOptionValue('AAAA', 2, true));
    P(" %d %d\n", SetDebugOptionValue('AAAA', 9, true), SetDebugOptionValue('ZZZZ', 1, true));
    InstallDebugAssertOutputHandler(asserted);
    DebugAssert('AAAA', 0, "a == b", "exc", "err", "file.c", 12, (void *)-43);
    DebugAssert('AAAA', 7, "a == b", NULL, NULL, NULL, 0, NULL);
    DebugAssert('AAAA', 0, "a", NULL, "err", "f", 1, (void *)123456);
    DebugAssert('AAAA', 0, "a", "exc", NULL, NULL, 1, (void *)-50);
    InstallDebugAssertOutputHandler(NULL);
    static const int errors[] = {0, -43, -35, -36, -37, -39, -48, -49, -50, -108, -120, -192, -193, -608, -1701, -1708, -1728, -2094, -8738, -10814, -12345, 1};
    for (size_t i = 0; i < sizeof errors / sizeof *errors - 1; i++)
        P("error %d %s\n", errors[i], GetMacOSStatusErrorString(errors[i]));
}

static OSErr
into(SInt32 size, void *data, void *refCon)
{
    P("  %d", size);
    [(NSMutableData *)refCon appendBytes:data length:(NSUInteger)size];
    return noErr;
}

static OSErr
from(SInt32 size, void *data, void *refCon)
{
    NSMutableData *left = refCon;
    P("  %d", size);
    if (left.length < (NSUInteger)size)
        return eofErr;
    memcpy(data, left.bytes, (size_t)size);
    [left replaceBytesInRange:NSMakeRange(0, (NSUInteger)size) withBytes:NULL length:0];
    return noErr;
}

static void
collections(void)
{
    Collection a = NewCollection(), b = NewCollection();
    AddCollectionItem(a, 'one ', 1, 3, "abc");
    AddCollectionItem(a, 'two ', 2, 5, "defgh");
    NSMutableData *flat = [NSMutableData data];
    P("flatten %d\n", FlattenCollection(a, into, flat));
    NSData *whole = [[flat copy] autorelease];
    P("unflatten %d", UnflattenCollection(b, from, flat));
    P(" items %d left %lu", CountCollectionItems(b), (unsigned long)flat.length);
    char text[8] = "";
    SInt32 size = sizeof text;
    OSErr error = GetCollectionItem(b, 'two ', 2, &size, text);
    P(" two %d %d %.*s\n", error, size, size, text);
    [flat setData:[whole subdataWithRange:NSMakeRange(0, whole.length - 2)]];
    Collection c = NewCollection();
    P("short %d", UnflattenCollection(c, from, flat));
    P(" items %d\n", CountCollectionItems(c));
    P("nothing %d", UnflattenCollection(c, from, [NSMutableData data]));
    P("\n");
}

static void
queues(void)
{
    QElem e[4] = {{0}};
    QHdr q = {0};
    for (int i = 0; i < 4; i++)
        Enqueue(&e[i], &q);
    P("queue %d %d %d %d\n", q.qHead == &e[0], q.qTail == &e[3], e[0].qLink == &e[1], e[3].qLink == NULL);
    P("dequeue %d %d", Dequeue(&e[1], &q), Dequeue(&e[1], &q));
    P(" %d", Dequeue(&e[3], &q));
    P(" tail %d link %d", q.qTail == &e[2], e[0].qLink == &e[2]);
    P(" %d %d", Dequeue(&e[0], &q), Dequeue(&e[2], &q));
    P(" empty %d %d\n", q.qHead == NULL, q.qTail == NULL);
    char text[32];
    long numbers[] = {0, -1, LONG_MAX, LONG_MIN};
    for (int i = 0; i < 4; i++) {
        numtostring(numbers[i], text);
        P("%s ", text);
    }
    P("\n");
}

extern SInt16 LMGetApFontID(void), LMGetSysFontSize(void);
static void
low_memory(void)
{
    P("low %d %d %d %d %d %d\n", LMGetApFontID(), LMGetBootDrive(), LMGetSysFontSize(), LMGetSysMap(), LMGetTmpResLoad(), LMGetIntlSpec() != NULL);
    Ptr international = LMGetIntlSpec();
    LMSetBootDrive(5), LMSetSysFontSize(6), LMSetSysMap(7), LMSetTmpResLoad(8), LMSetIntlSpec((Ptr)9);
    P("low %d %d %d %d %ld\n", LMGetBootDrive(), LMGetSysFontSize(), LMGetSysMap(), LMGetTmpResLoad(), (long)LMGetIntlSpec());
    LMSetIntlSpec(international);
    for (short i = 0; i < 46; i++) {
        if (i == 38) /* a pointer */
            continue;
        long before = GetScriptManagerVariable(i);
        OSErr error = SetScriptManagerVariable(i, 77);
        P("script %d: %ld %d %ld\n", i, i == 2 ? 0 : before, error, GetScriptManagerVariable(i));
        SetScriptManagerVariable(i, before);
    }
    P("handler %d\n", InstallExceptionHandler(NULL) == NULL);
}

static void
text_of(const UniChar *text, UniCharCount length)
{
    P("[%s]", [NSString stringWithCharacters:text length:length].UTF8String);
}

static void
locales(void)
{
    static const char *const names[] = {"en", "en_US", "fr_FR", "de", "ja_JP", "zh-Hant", "pt_BR", "en_GB_POSIX", "es_MX"}, *const readers[] = {"en", "fr", "de"};
    UniChar text[200];
    UniCharCount length = 0;
    for (size_t i = 0; i < sizeof names / sizeof *names; i++) {
        LocaleRef locale = NULL;
        LocaleRefFromLocaleString(names[i], &locale);
        P("%s", names[i]);
        for (int r = 0; r < 3; r++) {
            LocaleRef reader = NULL;
            LocaleRefFromLocaleString(readers[r], &reader);
            OSStatus error = LocaleGetName(locale, 0, kLocaleNameMask, reader, 200, &length, text);
            P(" %d", error);
            text_of(text, error ? 0 : length);
        }
        ItemCount count = 0;
        OSStatus error = LocaleCountNames(locale, 0, kLocaleNameMask, &count);
        P(" names %d %d\n", error, count > 200);
    }
    static const char *const more[] = {"en_CA", "en_IE", "en_IN", "en_001", "en_SG", "fr", "fr_CA", "fr_CH", "fr_BE", "fr_MA", "de_AT", "de_CH", "de_LU", "it_CH", "nl", "nl_BE", "nl_NL", "es", "es_AR", "es_MX", "es_US", "es_419", "pt", "pt_PT", "pt_AO", "pt_BR", "zh", "zh_CN", "zh_TW", "zh_HK", "zh_Hant", "zh_Hans_SG", "zh_Hant_MY", "az", "az_Cyrl", "sr_RS", "sr_Latn_RS", "ca_FR", "hr_HR", "hr_BA", "ga_GB", "gd_GB", "hi_IN", "hi_Latn_IN", "ur_IN", "ur_PK", "el_CY", "ar_EG", "he_IL", "nb_NO", "nn_NO", "se_NO", "eu_ES", "gl", "vi", "ko_KP", "xx", "haw_US", ""};
    for (size_t i = 0; i < sizeof more / sizeof *more; i++) {
        LangCode language = -9;
        RegionCode region = -9;
        OSStatus error = LocaleStringToLangAndRegionCodes(more[i], &language, &region);
        P("codes %s %d %d %d\n", more[i], error, language, region);
    }
    LocaleRef locale = NULL, reader = NULL;
    LocaleRefFromLocaleString("fr_FR", &locale);
    OSStatus error = LocaleGetIndName(locale, 0, kLocaleNameMask, 0, 200, &length, text, &reader);
    P("first %d", error);
    text_of(text, length);
    char part[32] = "";
    LocaleRefGetPartString(reader, kLocaleLanguageMask, sizeof part, part);
    P(" in %s\n", part);
    length = 9;
    error = LocaleGetName(locale, 0, 1, locale, 2, &length, text);
    P("short %d %lu null %d\n", error, length, LocaleGetName(locale, 0, 1, locale, 200, NULL, text));
    ItemCount count = 0;
    P("operations %d %d %d\n", LocaleOperationGetName('coll', locale, 200, &length, text), LocaleOperationCountNames('coll', &count), LocaleOperationGetIndName('coll', 0, 200, &length, text, &reader));
}

static OSStatus
fallback(UniChar *source, ByteCount length, ByteCount *taken, TextPtr out, ByteCount room, ByteCount *made, LogicalAddress info, ConstUnicodeMappingPtr mapping)
{
    (void)room, (void)mapping;
    P("  fallback %x %lu %ld\n", source[0], length, (long)info);
    if (source[0] == 0x4e01)
        return kTECUnmappableElementErr;
    *taken = length;
    memcpy(out, "<>", 2);
    *made = 2;
    return noErr;
}

static void
unicode(void)
{
    static const UniChar texts[][6] = {{'a', 0x4e00, 'b', 0xd83d, 0xde00}, {'a', 0x4e01, 'b'}, {'a', 'b', 0xe9}};
    static const int lengths[] = {5, 3, 3};
    for (int order = -1; order < 4; order++) {
        UnicodeToTextInfo info = NULL;
        CreateUnicodeToTextInfoByEncoding(kTextEncodingMacRoman, &info);
        if (order >= 0)
            P("set %d: %d\n", order, SetFallbackUnicodeToText(info, fallback, (OptionBits)order, (LogicalAddress)5));
        for (int i = 0; i < 3; i++) {
            for (int use = 0; use < 2; use++) {
                char out[40] = "";
                ByteCount read = 0, made = 0;
                OSStatus error = ConvertFromUnicodeToText(info, (ByteCount)lengths[i] * 2, texts[i], use ? kUnicodeUseFallbacksMask : 0, 0, NULL, NULL, NULL, sizeof out, &read, &made, out);
                P("convert %d read %lu ", error, read);
                for (ByteCount k = 0; k < made; k++)
                    P(out[k] < ' ' ? "\\%x" : "%c", out[k] < ' ' ? (unsigned char)out[k] : out[k]);
                P("\n");
            }
        }
        DisposeUnicodeToTextInfo(&info);
    }
    ItemCount count = 0;
    UnicodeMapping want = {CreateTextEncoding(kTextEncodingUnicodeDefault, 0, kUnicode16BitFormat), kTextEncodingMacRoman, kUnicodeUseLatestMapping}, found[2];
    OSStatus error = CountUnicodeMappings(0, NULL, &count);
    P("mappings %d %d", error, count > 100);
    error = CountUnicodeMappings(kUnicodeMatchOtherBaseMask, &want, &count);
    P(" %d %d", error, count > 0);
    error = QueryUnicodeMappings(0, NULL, 2, &count, found);
    P(" %d null %d\n", error, CountUnicodeMappings(0, NULL, NULL));
    for (TextEncoding encoding = 0; encoding < 0x1000; encoding++) {
        TextEncoding best = 9, other = 9;
        error = NearestMacTextEncodings(encoding, &best, &other);
        if (error != kTextUnsupportedEncodingErr && encoding != 0x7e) /* (0x7e has no name) */
            P("nearest %x: %d %x %x\n", encoding, error, best, other);
    }
}

static void *remote(void *parameter) { P("  main %d\n", pthread_main_np()); return parameter; }

static void
others(void)
{
    P("remote %ld\n", (long)MPRemoteCall(remote, (void *)5, kMPOwningProcessRemoteContext));
    P("folder %d", AddFolderDescriptor('fncx', 0, kRelativeFolder, kPreferencesFolderType, 0, 0, "\pFinch", false));
    P(" %d", AddFolderDescriptor('fncx', 0, kRelativeFolder, kPreferencesFolderType, 0, 0, "\pFinch", false));
    P(" %d", AddFolderDescriptor('fncx', 0, kRelativeFolder, kPreferencesFolderType, 0, 0, "\pFinch", true));
    FSRef ref;
    P(" find %d", FSFindFolder(kUserDomain, 'fncx', false, &ref));
    P(" remove %d %d\n", RemoveFolderDescriptor('fncx'), RemoveFolderDescriptor('fncx'));
    P("recovery %d\n", CSDiskSpaceGetRecoveryEstimate((CFURLRef)[NSURL fileURLWithPath:@"/no/such/disk"]) == 0);

    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-small-%d.txt", getpid()]];
    [@"x" writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:NULL];
    NSURL *url = [NSURL fileURLWithPath:path];
    CFURLGetFSRef((CFURLRef)url, &ref);
    unsigned char info[32] = {0};
    for (int i = 0; i < 4; i++) {
        OSStatus error = i < 2 ? LSSetExtensionHiddenForURL((CFURLRef)url, i == 0) : LSSetExtensionHiddenForRef(&ref, i == 2);
        ssize_t size = getxattr(path.fileSystemRepresentation, XATTR_FINDERINFO_NAME, info, sizeof info, 0, 0);
        P("hide %d %ld %x\n", error, (long)size, size > 0 ? info[9] : 0);
    }
    P("attributes %d %d\n", LSSetItemAttribute(&ref, kLSRolesAll, kLSItemDisplayName, CFSTR("a")), LSSetItemAttribute(&ref, kLSRolesAll, kLSItemQuarantineProperties, (CFDictionaryRef) @{(id)kLSQuarantineAgentNameKey : @"finch"}));
    unlink(path.fileSystemRepresentation);
    P("gone %d\n", LSSetExtensionHiddenForURL((CFURLRef)url, true));
}

static ResFileRefNum files[4];
static int
which(ResFileRefNum ref)
{
    for (int i = 0; i < 4; i++)
        if (files[i] && files[i] == ref)
            return i;
    return ref ? 9 : -1;
}

static void
chain(const char *what, OSErr error)
{
    P("%s %d: current %d chain", what, error, which(CurResFile()));
    ResFileRefNum ref = 0;
    OSErr status = GetTopResourceFile(&ref);
    while (!status && ref) {
        if (which(ref) != 9) /* (the system's own may be below) */
            P(" %d", which(ref));
        ResFileRefNum next = 0;
        status = GetNextResourceFile(ref, &next);
        ref = next;
    }
    P("\n");
}

static void
resources(void)
{
    NSString *folder = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-small-%d", getpid()]];
    [[NSFileManager defaultManager] createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
    FSRef parent, refs[4];
    FSPathMakeRef((const UInt8 *)folder.fileSystemRepresentation, &parent, NULL);
    HFSUniStr255 fork;
    FSGetResourceForkName(&fork);
    for (int i = 0; i < 4; i++) {
        UniChar name = (UniChar)('a' + i);
        FSCreateResourceFile(&parent, 1, &name, 0, NULL, fork.length, fork.unicode, &refs[i], NULL);
        if (i == 3)
            break;
        FSOpenResourceFile(&refs[i], fork.length, fork.unicode, fsRdWrPerm, &files[i]);
        AddResource(NewHandle(4), 'TEST', (ResID)i, "\p");
        UpdateResFile(files[i]);
    }
    chain("open", 0);
    chain("detach 1", DetachResourceFile(files[1]));
    chain("again", DetachResourceFile(files[1]));
    Boolean chained = 9;
    ResFileRefNum ref = 0;
    Boolean open = FSResourceFileAlreadyOpen(&refs[1], &chained, &ref);
    P("already %d %d %d\n", open, chained, which(ref));
    UseResFile(files[1]);
    P("use %d\n", ResError());
    chain("insert 1", InsertResourceFile(files[1], kRsrcChainAboveAllMaps));
    chain("insert 0", InsertResourceFile(files[0], kRsrcChainAboveAllMaps));
    chain("insert nobody", InsertResourceFile(12345, kRsrcChainAboveAllMaps));
    chain("insert below the system", InsertResourceFile(12345, kRsrcChainBelowSystemMap));
    chain("orphan", FSOpenOrphanResFile(&refs[3], fsRdWrPerm, &files[3]));
    chained = 9;
    open = FSResourceFileAlreadyOpen(&refs[3], &chained, &ref);
    P("already %d %d %d\n", open, chained, which(ref));
    chain("orphan in the chain", FSOpenOrphanResFile(&refs[0], fsRdWrPerm, &ref));
    chain("detach current", DetachResourceFile(files[0]));
    P("fond %d %d\n", GetNextFOND(NULL) == NULL, ResError());
    [[NSFileManager defaultManager] removeItemAtPath:folder error:NULL];
}

int
main(void)
{
    setvbuf(stdout, NULL, _IOLBF, 0);
    @autoreleasepool {
        Dl_info info;
        dladdr((void *)str2dec, &info);
        P("%s\n", info.dli_fname);
        decimals();
        debugging();
        collections();
        queues();
        low_memory();
        locales();
        unicode();
        others();
        resources();
    }
    return 0;
}
