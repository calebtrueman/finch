/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * InternetConfig.h: preferences that all programs share, by name, in the domain
 * com.apple.internetconfig; finding and opening URLs in a text; and which types of file a
 * name's end stands for.
 *
 * There is one profile. The helper of a scheme ("Helper" and a bullet before it) is what
 * Launch Services says. The table of files has what Uniform Type Identifiers knows of the
 * common ones; it names no programs.
 */
#import <ApplicationServices/ApplicationServices.h>
#import <Foundation/Foundation.h>
#include <os/lock.h>

struct OpaqueICInstance {
    OSType signature;
    ICPerm permission;
    int begun;
    struct OpaqueICInstance *next;
};

static struct OpaqueICInstance *instances;
static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;

static bool
known(ICInstance ic)
{
    os_unfair_lock_lock(&lock);
    struct OpaqueICInstance *each = instances;
    while (each && each != ic)
        each = each->next;
    os_unfair_lock_unlock(&lock);
    return ic && each;
}

OSStatus
ICStart(ICInstance *inst, OSType signature)
{
    if (!inst)
        return paramErr;
    ICInstance ic = calloc(1, sizeof *ic);
    ic->signature = signature;
    os_unfair_lock_lock(&lock);
    ic->next = instances;
    instances = ic;
    os_unfair_lock_unlock(&lock);
    *inst = ic;
    return noErr;
}

OSStatus
ICStop(ICInstance inst)
{
    if (!known(inst))
        return paramErr;
    os_unfair_lock_lock(&lock);
    struct OpaqueICInstance **link = &instances;
    while (*link != inst)
        link = &(*link)->next;
    *link = inst->next;
    os_unfair_lock_unlock(&lock);
    free(inst);
    return noErr;
}

OSStatus
ICGetVersion(ICInstance inst, long whichVersion, UInt32 *version)
{
    if (!known(inst) || !version || (whichVersion != kICComponentVersion && whichVersion != kICNumVersion))
        return paramErr;
    *version = whichVersion == kICComponentVersion ? kICComponentInterfaceVersion4 : 0x00805002; /* 2.5, a NumVersion */
    return noErr;
}

static void
put_string(NSString *string, StringPtr out)
{
    if (!CFStringGetPascalString((CFStringRef)(string ?: @""), out, 256, kCFStringEncodingMacRoman))
        out[0] = 0;
}

static NSString *take_string(ConstStr255Param s) { return [(NSString *)CFStringCreateWithPascalString(NULL, s, kCFStringEncodingMacRoman) autorelease]; }

OSStatus
ICGetConfigName(ICInstance inst, Boolean longname, Str255 name)
{
    (void)longname;
    if (!known(inst) || !name)
        return paramErr;
    put_string(@"untitled", name);
    return noErr;
}

#pragma mark - Preferences

#define PREFERENCES CFSTR("com.apple.internetconfig")
#define STORE @"Preferences"
#define HELPER @"Helper\u2022"

static NSDictionary *
stored(void)
{
    id all = [(id)CFPreferencesCopyAppValue((CFStringRef)STORE, PREFERENCES) autorelease];
    return [all isKindOfClass:[NSDictionary class]] ? all : @{};
}

static OSStatus
store(NSString *key, NSDictionary *value)
{
    NSMutableDictionary *all = [NSMutableDictionary dictionaryWithDictionary:stored()];
    all[key] = value;
    NSInteger seed = CFPreferencesGetAppIntegerValue(CFSTR("Seed"), PREFERENCES, NULL);
    CFPreferencesSetAppValue((CFStringRef)STORE, all, PREFERENCES);
    CFPreferencesSetAppValue(CFSTR("Seed"), (CFNumberRef) @(seed + 1), PREFERENCES);
    return CFPreferencesAppSynchronize(PREFERENCES) ? noErr : icPermErr;
}

OSStatus
ICGetSeed(ICInstance inst, long *seed)
{
    if (!known(inst) || !seed)
        return paramErr;
    CFPreferencesAppSynchronize(PREFERENCES);
    *seed = CFPreferencesGetAppIntegerValue(CFSTR("Seed"), PREFERENCES, NULL) + 1;
    return noErr;
}

OSStatus
ICGetPerm(ICInstance inst, ICPerm *perm)
{
    if (!known(inst) || !perm)
        return paramErr;
    *perm = inst->permission;
    return noErr;
}

OSStatus
ICBegin(ICInstance inst, ICPerm perm)
{
    if (!known(inst) || (perm != icReadOnlyPerm && perm != icReadWritePerm))
        return paramErr;
    inst->permission = perm;
    inst->begun++;
    return noErr;
}

OSStatus
ICEnd(ICInstance inst)
{
    if (!known(inst) || !inst->begun)
        return paramErr;
    if (!--inst->begun)
        inst->permission = icNoPerm;
    return noErr;
}

static NSData *default_mapping(void);

/* An ICAppSpec: the signature and the name of the program for a scheme. */
static NSData *
helper(NSString *scheme)
{
    NSURL *url = [NSURL URLWithString:[scheme stringByAppendingString:@":"]];
    NSURL *app = url ? [(NSURL *)LSCopyDefaultApplicationURLForURL((CFURLRef)url, kLSRolesAll, NULL) autorelease] : nil;
    if (!app)
        return nil;
    NSString *signature = [NSBundle bundleWithURL:app].infoDictionary[@"CFBundleSignature"], *name = nil;
    LSCopyDisplayNameForURL((CFURLRef)app, (CFStringRef *)&name);
    ICAppSpec spec;
    memset(&spec, 0, sizeof spec);
    spec.fCreator = signature.length == 4 ? UTGetOSTypeFromString((CFStringRef)signature) : kUnknownType;
    CFStringGetPascalString((CFStringRef)([name autorelease] ?: app.URLByDeletingPathExtension.lastPathComponent), spec.name, sizeof spec.name, kCFStringEncodingMacRoman);
    return [NSData dataWithBytes:&spec length:sizeof spec];
}

static NSData *
preference(NSString *key, ICAttr *attr)
{
    NSDictionary *own = stored()[key];
    if (attr)
        *attr = (ICAttr)[own[@"Attributes"] unsignedIntValue];
    if (own)
        return own[@"Data"];
    NSData *made = [key isEqualToString:@"Mapping"] ? default_mapping() : [key hasPrefix:HELPER] ? helper([key substringFromIndex:HELPER.length]) : nil;
    if (!made && attr)
        *attr = kICAttrNoChange;
    return made;
}

/* `size` is the buffer's before and the preference's after, also when it's more. */
OSStatus
ICGetPref(ICInstance inst, ConstStr255Param key, ICAttr *attr, void *buf, long *size)
{
    if (!known(inst) || !key || !key[0] || !size)
        return paramErr;
    @autoreleasepool {
        NSData *data = preference(take_string(key), attr);
        long room = buf ? *size : 0;
        *size = (long)data.length;
        if (!data)
            return icPrefNotFoundErr;
        if (buf)
            memcpy(buf, data.bytes, MIN((size_t)MAX(room, 0), data.length));
        return buf && room < (long)data.length ? icTruncatedErr : noErr;
    }
}

OSStatus
ICFindPrefHandle(ICInstance inst, ConstStr255Param key, ICAttr *attr, Handle prefh)
{
    if (!known(inst) || !key || !key[0] || !prefh)
        return paramErr;
    @autoreleasepool {
        NSData *data = preference(take_string(key), attr);
        return data ? PtrToXHand(data.bytes, prefh, (Size)data.length) : icPrefNotFoundErr;
    }
}

/* (one that isn't there is empty, and no error) */
OSStatus
ICGetPrefHandle(ICInstance inst, ConstStr255Param key, ICAttr *attr, Handle *prefh)
{
    if (!prefh)
        return paramErr;
    *prefh = NewHandle(0);
    OSStatus error = ICFindPrefHandle(inst, key, attr, *prefh);
    if (error && error != icPrefNotFoundErr) {
        DisposeHandle(*prefh);
        *prefh = NULL;
        return error;
    }
    return noErr;
}

OSStatus
ICSetPref(ICInstance inst, ConstStr255Param key, ICAttr attr, const void *buf, long size)
{
    if (!known(inst) || !key || !key[0] || size < 0)
        return paramErr;
    @autoreleasepool {
        NSString *name = take_string(key);
        ICAttr old = 0;
        NSData *data = preference(name, &old);
        if (old != kICAttrNoChange && old & kICAttrLockedMask && (attr == kICAttrNoChange || attr & kICAttrLockedMask))
            return icPermErr;
        if (buf)
            data = [NSData dataWithBytes:buf length:(NSUInteger)size];
        if (buf && size >= (long)sizeof(OSType) && [name hasPrefix:HELPER]) { /* Launch Services keeps these */
            CFURLRef app = NULL;
            OSStatus error = LSFindApplicationForInfo(((const ICAppSpec *)buf)->fCreator, NULL, NULL, NULL, &app);
            if (error)
                return error;
            NSString *identifier = [NSBundle bundleWithURL:[(NSURL *)app autorelease]].bundleIdentifier;
            return identifier ? LSSetDefaultHandlerForURLScheme((CFStringRef)[name substringFromIndex:HELPER.length], (CFStringRef)identifier) : icPrefDataErr;
        }
        return store(name, @{@"Data" : data ?: [NSData data], @"Attributes" : @(attr != kICAttrNoChange ? attr : old != kICAttrNoChange ? old : 0)});
    }
}

OSStatus
ICSetPrefHandle(ICInstance inst, ConstStr255Param key, ICAttr attr, Handle prefh)
{
    return ICSetPref(inst, key, attr, prefh ? *prefh : NULL, prefh ? GetHandleSize(prefh) : 0);
}

static NSArray *
names(void)
{
    NSMutableSet *all = [NSMutableSet setWithArray:stored().allKeys];
    [all addObject:@"Mapping"];
    return [all.allObjects sortedArrayUsingSelector:@selector(compare:)];
}

OSStatus
ICCountPref(ICInstance inst, long *count)
{
    if (!known(inst) || !count)
        return paramErr;
    @autoreleasepool {
        *count = (long)names().count;
    }
    return noErr;
}

OSStatus
ICGetIndPref(ICInstance inst, long index, Str255 key)
{
    if (!known(inst) || !key)
        return paramErr;
    @autoreleasepool {
        NSArray *all = names();
        if (index < 1 || index > (long)all.count)
            return paramErr;
        put_string(all[(NSUInteger)index - 1], key);
    }
    return noErr;
}

OSStatus
ICDeletePref(ICInstance inst, ConstStr255Param key)
{
    if (!known(inst) || !key || !key[0])
        return paramErr;
    @autoreleasepool {
        NSString *name = take_string(key);
        return stored()[name] ? store(name, nil) : icPrefNotFoundErr;
    }
}

OSStatus
ICGetDefaultPref(ICInstance inst, ConstStr255Param key, Handle prefH)
{
    if (!known(inst) || !key || !key[0] || !prefH)
        return paramErr;
    @autoreleasepool {
        NSData *data = [take_string(key) isEqualToString:@"Mapping"] ? default_mapping() : nil;
        return data ? PtrToXHand(data.bytes, prefH, (Size)data.length) : icPrefNotFoundErr;
    }
}

/* The settings are the system's own. */
OSStatus
ICEditPreferences(ICInstance inst, ConstStr255Param key)
{
    (void)key;
    if (!known(inst))
        return paramErr;
    return LSOpenCFURLRef((CFURLRef)[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.network"], NULL);
}

#pragma mark - URLs

/* Where the URL is that has the place `at` in it, with any brackets around it. False if a "<" or ">" has no other. */
static bool
around(NSString *text, NSUInteger at, NSRange *found)
{
    NSUInteger length = text.length;
    at = MIN(at, length);
    NSCharacterSet *angles = [NSCharacterSet characterSetWithCharactersInString:@"<>"], *blanks = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    NSRange before = [text rangeOfCharacterFromSet:angles options:NSBackwardsSearch range:NSMakeRange(0, at)];
    NSRange after = [text rangeOfCharacterFromSet:angles options:0 range:NSMakeRange(at, length - at)];
    bool opened = before.length && [text characterAtIndex:before.location] == '<', closed = after.length && [text characterAtIndex:after.location] == '>';
    if (opened && closed) {
        *found = NSMakeRange(before.location, after.location + 1 - before.location);
        return true;
    }
    before = [text rangeOfCharacterFromSet:blanks options:NSBackwardsSearch range:NSMakeRange(0, at)];
    after = [text rangeOfCharacterFromSet:blanks options:0 range:NSMakeRange(at, length - at)];
    NSUInteger start = before.length ? NSMaxRange(before) : 0, end = after.length ? after.location : length;
    *found = NSMakeRange(start, end - start);
    return !opened && !closed;
}

/* A selection of nothing grows to the URL it's in. What's without a scheme gets the hint's. */
OSStatus
ICParseURL(ICInstance inst, ConstStr255Param hint, const void *data, long len, long *selStart, long *selEnd, Handle url)
{
    if (!known(inst) || !data || len < 0 || !selStart || !selEnd || !url)
        return paramErr;
    if (*selStart < 0 || *selEnd < *selStart || *selEnd > len)
        return icNoURLErr;
    @autoreleasepool {
        NSString *text = [[[NSString alloc] initWithBytes:data length:(NSUInteger)len encoding:NSISOLatin1StringEncoding] autorelease]; /* (a character a byte) */
        NSRange range = NSMakeRange((NSUInteger)*selStart, (NSUInteger)(*selEnd - *selStart));
        bool whole = true;
        if (!range.length)
            whole = around(text, range.location, &range);
        NSCharacterSet *blanks = NSCharacterSet.whitespaceAndNewlineCharacterSet;
        while (range.length && [blanks characterIsMember:[text characterAtIndex:range.location]])
            range.location++, range.length--;
        while (range.length && [blanks characterIsMember:[text characterAtIndex:NSMaxRange(range) - 1]])
            range.length--;
        *selStart = (long)range.location;
        *selEnd = (long)NSMaxRange(range);
        NSString *found = whole ? [text substringWithRange:range] : @"";
        for (NSString *pair in @[ @"<>", @"()", @"[]", @"{}", @"''", @"\"\"" ])
            if (found.length >= 2 && [found characterAtIndex:0] == [pair characterAtIndex:0] && [found characterAtIndex:found.length - 1] == [pair characterAtIndex:1]) {
                found = [found substringWithRange:NSMakeRange(1, found.length - 2)];
                break;
            }
        if ([found hasPrefix:@"URL:"])
            found = [found substringFromIndex:4];
        NSString *scheme = hint ? [[take_string(hint) componentsSeparatedByString:@":"] objectAtIndex:0] : @"";
        bool is_url = [found rangeOfString:@":"].length;
        if (!is_url && found.length && ([found hasPrefix:@"www."] || scheme.length)) {
            found = [found hasPrefix:@"www."] ? [@"http://" stringByAppendingString:found] : [NSString stringWithFormat:@"%@:%@", scheme, found];
            is_url = true;
        }
        NSData *bytes = [found dataUsingEncoding:NSISOLatin1StringEncoding];
        OSStatus error = PtrToXHand(bytes.bytes, url, (Size)bytes.length);
        return error ? error : is_url ? noErr : icNoURLErr;
    }
}

OSStatus
ICLaunchURL(ICInstance inst, ConstStr255Param hint, const void *data, long len, long *selStart, long *selEnd)
{
    Handle found = NewHandle(0);
    OSStatus error = ICParseURL(inst, hint, data, len, selStart, selEnd, found);
    if (!error) {
        CFURLRef url = CFURLCreateWithBytes(NULL, (const UInt8 *)*found, GetHandleSize(found), kCFStringEncodingUTF8, NULL);
        error = url ? LSOpenCFURLRef(url, NULL) : icNoURLErr;
        if (url)
            CFRelease(url);
    }
    DisposeHandle(found);
    return error;
}

OSStatus
ICCreateGURLEvent(ICInstance inst, OSType helperCreator, Handle urlH, AppleEvent *theEvent)
{
    if (!known(inst) || !theEvent)
        return paramErr;
    if (!urlH)
        return nilHandleErr;
    AEAddressDesc target;
    OSStatus error = AECreateDesc(typeApplSignature, &helperCreator, sizeof helperCreator, &target);
    if (!error) {
        error = AECreateAppleEvent(kInternetEventClass, kAEGetURL, &target, kAutoGenerateReturnID, kAnyTransactionID, theEvent);
        AEDisposeDesc(&target);
    }
    return error ? error : AEPutParamPtr(theEvent, keyDirectObject, typeChar, *urlH, GetHandleSize(urlH));
}

OSStatus
ICSendGURLEvent(ICInstance inst, AppleEvent *theEvent)
{
    return known(inst) && theEvent ? AESendMessage(theEvent, NULL, kAENoReply, kAEDefaultTimeout) : paramErr;
}

#pragma mark - Files by the end of their name

/* An entry is packed: its length, that of what comes before the strings, and the strings one after the other. */
enum { kFixed = kICMapFixedLength };

static NSData *
pack(const ICMapEntry *entry)
{
    NSMutableData *data = [NSMutableData dataWithLength:kFixed];
    const UInt8 *strings[] = {entry->extension, entry->creatorAppName, entry->postAppName, entry->MIMEType, entry->entryName};
    for (int i = 0; i < 5; i++)
        [data appendBytes:strings[i] length:1 + (NSUInteger)strings[i][0]];
    UInt8 *p = data.mutableBytes;
    SInt16 length = (SInt16)data.length, fixed = kFixed;
    memcpy(p, &length, 2);
    memcpy(p + 2, &fixed, 2);
    memcpy(p + 4, &entry->version, 2);
    memcpy(p + 6, &entry->fileType, 4);
    memcpy(p + 10, &entry->fileCreator, 4);
    memcpy(p + 14, &entry->postCreator, 4);
    memcpy(p + 18, &entry->flags, 4);
    return data;
}

/* The length of the entry at a place; 0 if there's none. */
static long
unpack(Handle entries, long pos, ICMapEntry *entry)
{
    long size = entries ? GetHandleSize(entries) : 0;
    if (pos < 0 || pos + kFixed > size)
        return 0;
    const UInt8 *p = (const UInt8 *)*entries + pos;
    ICMapEntry read;
    memset(&read, 0, sizeof read);
    memcpy(&read.totalLength, p, 2);
    memcpy(&read.fixedLength, p + 2, 2);
    memcpy(&read.version, p + 4, 2);
    memcpy(&read.fileType, p + 6, 4);
    memcpy(&read.fileCreator, p + 10, 4);
    memcpy(&read.postCreator, p + 14, 4);
    memcpy(&read.flags, p + 18, 4);
    if (read.fixedLength < kFixed || read.totalLength < read.fixedLength || pos + read.totalLength > size)
        return 0;
    UInt8 *strings[] = {read.extension, read.creatorAppName, read.postAppName, read.MIMEType, read.entryName};
    long at = read.fixedLength;
    for (int i = 0; i < 5 && at < read.totalLength; i++) {
        if (at + 1 + p[at] > read.totalLength)
            return 0;
        memcpy(strings[i], p + at, 1 + (size_t)p[at]);
        at += 1 + p[at];
    }
    if (entry)
        *entry = read;
    return read.totalLength;
}

static NSData *
default_mapping(void)
{
    static NSData *mapping;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableData *all = [NSMutableData data];
        NSString *common = @"txt text html htm css js json xml csv rtf rtfd md c h m mm cc cpp hpp swift java py rb pl php sh pdf ps eps doc docx xls xlsx ppt pptx pages key numbers odt "
                            "png jpg jpeg gif tif tiff bmp ico icns heic webp psd svg pict mp3 m4a aac aif aiff wav au caf mid midi flac mov mp4 m4v avi mpg mpeg 3gp ts "
                            "zip gz tgz tar bz2 xz 7z rar sit hqx bin dmg iso jar app pkg ttf otf ttc dfont eml vcf ics plist url webloc epub";
        for (NSString *extension in [common componentsSeparatedByString:@" "]) {
            NSString *type = [(NSString *)UTTypeCreatePreferredIdentifierForTag(kUTTagClassFilenameExtension, (CFStringRef)extension, NULL) autorelease];
            if (!type || [type hasPrefix:@"dyn."])
                continue;
            NSString *code = [(NSString *)UTTypeCopyPreferredTagWithClass((CFStringRef)type, kUTTagClassOSType) autorelease];
            bool is_text = UTTypeConformsTo((CFStringRef)type, kUTTypeText);
            ICMapEntry entry;
            memset(&entry, 0, sizeof entry);
            entry.fileType = code.length == 4 ? UTGetOSTypeFromString((CFStringRef)code) : is_text ? 'TEXT' : kUnknownType;
            entry.fileCreator = entry.postCreator = kUnknownType;
            entry.flags = kICMapDataForkMask | (is_text ? 0 : kICMapBinaryMask);
            put_string([@"." stringByAppendingString:extension], entry.extension);
            put_string([(NSString *)UTTypeCopyPreferredTagWithClass((CFStringRef)type, kUTTagClassMIMEType) autorelease], entry.MIMEType);
            put_string([(NSString *)UTTypeCopyDescription((CFStringRef)type) autorelease], entry.entryName);
            [all appendData:pack(&entry)];
        }
        mapping = [all copy];
    });
    return mapping;
}

OSStatus
ICMapEntriesFilename(ICInstance inst, Handle entries, ConstStr255Param filename, ICMapEntry *entry)
{
    if (!known(inst) || !entries || !filename || !entry)
        return paramErr;
    ICMapEntry each;
    int best = 0;
    for (long pos = 0, length; (length = unpack(entries, pos, &each)); pos += length) {
        int n = each.extension[0];
        if (n > best && n <= filename[0] && !(each.flags & kICMapNotIncomingMask) && !strncasecmp((const char *)filename + 1 + filename[0] - n, (const char *)each.extension + 1, (size_t)n)) {
            best = n;
            *entry = each;
        }
    }
    return best ? noErr : icPrefNotFoundErr;
}

/* The type has to be the same; of those, the creator and the name's end say which is best. */
OSStatus
ICMapEntriesTypeCreator(ICInstance inst, Handle entries, OSType fType, OSType fCreator, ConstStr255Param filename, ICMapEntry *entry)
{
    if (!known(inst) || !entries || !entry)
        return paramErr;
    ICMapEntry each;
    int best = 0;
    for (long pos = 0, length; (length = unpack(entries, pos, &each)); pos += length) {
        int n = each.extension[0];
        if (each.fileType != fType || each.flags & kICMapNotOutgoingMask)
            continue;
        bool ends = filename && n && n <= filename[0] && !strncasecmp((const char *)filename + 1 + filename[0] - n, (const char *)each.extension + 1, (size_t)n);
        int score = 1 + 2 * (each.fileCreator == fCreator) + ends;
        if (score > best) {
            best = score;
            *entry = each;
        }
    }
    return best ? noErr : icPrefNotFoundErr;
}

static OSStatus
with_mapping(ICInstance inst, OSStatus (^use)(Handle entries))
{
    Handle entries = NewHandle(0);
    OSStatus error = ICFindPrefHandle(inst, (ConstStr255Param)"\7Mapping", NULL, entries);
    if (!error)
        error = use(entries);
    DisposeHandle(entries);
    return error;
}

OSStatus
ICMapFilename(ICInstance inst, ConstStr255Param filename, ICMapEntry *entry)
{
    return with_mapping(inst, ^(Handle entries) { return ICMapEntriesFilename(inst, entries, filename, entry); });
}

OSStatus
ICMapTypeCreator(ICInstance inst, OSType fType, OSType fCreator, ConstStr255Param filename, ICMapEntry *entry)
{
    return with_mapping(inst, ^(Handle entries) { return ICMapEntriesTypeCreator(inst, entries, fType, fCreator, filename, entry); });
}

OSStatus
ICCountMapEntries(ICInstance inst, Handle entries, long *count)
{
    if (!known(inst) || !entries || !count)
        return paramErr;
    *count = 0;
    for (long pos = 0, length; (length = unpack(entries, pos, NULL)); pos += length)
        ++*count;
    return noErr;
}

OSStatus
ICGetIndMapEntry(ICInstance inst, Handle entries, long index, long *pos, ICMapEntry *entry)
{
    if (!known(inst) || !entries || index < 1 || !pos || !entry)
        return paramErr;
    long at = 0, length;
    while ((length = unpack(entries, at, entry))) {
        if (!--index) {
            *pos = at;
            return noErr;
        }
        at += length;
    }
    return paramErr;
}

OSStatus
ICGetMapEntry(ICInstance inst, Handle entries, long pos, ICMapEntry *entry)
{
    return known(inst) && entry && unpack(entries, pos, entry) ? noErr : paramErr;
}

/* Puts `data` where `length` bytes were. */
static OSStatus
replace(Handle entries, long pos, long length, NSData *data)
{
    long size = GetHandleSize(entries);
    NSMutableData *all = [NSMutableData dataWithBytes:*entries length:(NSUInteger)size];
    [all replaceBytesInRange:NSMakeRange((NSUInteger)pos, (NSUInteger)length) withBytes:data.bytes length:data.length];
    return PtrToXHand(all.bytes, entries, (Size)all.length);
}

OSStatus
ICSetMapEntry(ICInstance inst, Handle entries, long pos, const ICMapEntry *entry)
{
    long length = known(inst) && entry ? unpack(entries, pos, NULL) : 0;
    if (!length)
        return paramErr;
    @autoreleasepool {
        return replace(entries, pos, length, pack(entry));
    }
}

OSStatus
ICDeleteMapEntry(ICInstance inst, Handle entries, long pos)
{
    long length = known(inst) ? unpack(entries, pos, NULL) : 0;
    if (!length)
        return paramErr;
    @autoreleasepool {
        return replace(entries, pos, length, nil);
    }
}

OSStatus
ICAddMapEntry(ICInstance inst, Handle entries, const ICMapEntry *entry)
{
    if (!known(inst) || !entries || !entry)
        return paramErr;
    @autoreleasepool {
        return replace(entries, GetHandleSize(entries), 0, pack(entry));
    }
}

#pragma mark - Profiles

enum { kProfile = 1 };

OSStatus
ICGetCurrentProfile(ICInstance inst, ICProfileID *currentID)
{
    if (!known(inst) || !currentID)
        return paramErr;
    *currentID = kProfile;
    return noErr;
}

OSStatus ICSetCurrentProfile(ICInstance inst, ICProfileID newID) { return !known(inst) ? paramErr : newID == kProfile ? noErr : icProfileNotFoundErr; }

OSStatus
ICCountProfiles(ICInstance inst, long *count)
{
    if (!known(inst) || !count)
        return paramErr;
    *count = 1;
    return noErr;
}

OSStatus
ICGetIndProfile(ICInstance inst, long index, ICProfileID *thisID)
{
    if (!known(inst) || index != 1 || !thisID)
        return paramErr;
    *thisID = kProfile;
    return noErr;
}

OSStatus ICGetProfileName(ICInstance inst, ICProfileID thisID, Str255 name) { return thisID == kProfile ? ICGetConfigName(inst, true, name) : known(inst) ? icProfileNotFoundErr : paramErr; }

/* The one profile keeps its name and stays, and there is no room for another. */
OSStatus ICSetProfileName(ICInstance inst, ICProfileID thisID, ConstStr255Param name) { return !known(inst) || !name ? paramErr : thisID == kProfile ? icPermErr : icProfileNotFoundErr; }
OSStatus ICAddProfile(ICInstance inst, ICProfileID prototypeID, ICProfileID *newID) { return !known(inst) || !newID ? paramErr : prototypeID == kICNilProfileID || prototypeID == kProfile ? icTooManyProfilesErr : icProfileNotFoundErr; }
OSStatus ICDeleteProfile(ICInstance inst, ICProfileID thisID) { return !known(inst) ? paramErr : thisID == kProfile ? icPermErr : icProfileNotFoundErr; }
