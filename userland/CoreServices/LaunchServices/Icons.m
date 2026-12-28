/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * IconRefs (IconsCore.h): what an icon is of - an icon family's data, an item, a type, or
 * two icons on each other. HIServices draws them (Icons.m there), over IconServices.
 *
 * Icons that programs register stay in the process, as nobody else draws them. An icon by
 * creator and type is one object while anybody has it.
 */
#import "LaunchServices_Finch.h"
#include <dlfcn.h>
#include <pthread.h>
#include <sys/xattr.h>

typedef enum { kIconOfType, kIconOfItem, kIconOfFamily, kIconComposite } IconKind;

struct OpaqueIconRef {
    IconKind kind;
    CFTypeRef value; /* a type identifier, a URL or an icon family's data */
    OSType creator, type;
    bool named; /* found by its creator and type */
    UInt32 owners;
    IconRef back, front, override;
    IconRef next;
};

static IconRef icons; /* all there are */
static pthread_mutex_t lock = PTHREAD_RECURSIVE_MUTEX_INITIALIZER;

/* Called with the lock. */
static bool
known(IconRef icon)
{
    IconRef each = icons;
    while (each && each != icon)
        each = each->next;
    return icon && each;
}

static IconRef
make(IconKind kind, CFTypeRef value)
{
    IconRef icon = calloc(1, sizeof *icon);
    icon->kind = kind;
    icon->value = value ? CFRetain(value) : NULL;
    icon->owners = 1;
    pthread_mutex_lock(&lock);
    icon->next = icons;
    icons = icon;
    pthread_mutex_unlock(&lock);
    return icon;
}

OSErr
AcquireIconRef(IconRef icon)
{
    pthread_mutex_lock(&lock);
    bool found = known(icon);
    if (found)
        icon->owners++;
    pthread_mutex_unlock(&lock);
    return found ? noErr : paramErr;
}

OSErr
ReleaseIconRef(IconRef icon)
{
    pthread_mutex_lock(&lock);
    if (known(icon) && !--icon->owners) {
        IconRef *link = &icons;
        while (*link != icon)
            link = &(*link)->next;
        *link = icon->next;
        ReleaseIconRef(icon->back);
        ReleaseIconRef(icon->front);
        ReleaseIconRef(icon->override);
        if (icon->value)
            CFRelease(icon->value);
        free(icon);
    }
    pthread_mutex_unlock(&lock);
    return noErr;
}

/* (besides who made it, as macOS counts) */
OSErr
GetIconRefOwners(IconRef icon, UInt16 *owners)
{
    if (!owners)
        return paramErr;
    pthread_mutex_lock(&lock);
    *owners = known(icon) ? (UInt16)(icon->owners - 1) : 0;
    pthread_mutex_unlock(&lock);
    return noErr;
}

Boolean
IsValidIconRef(IconRef icon)
{
    pthread_mutex_lock(&lock);
    bool found = known(icon);
    pthread_mutex_unlock(&lock);
    return found;
}

/* What HIServices draws: the kind, the value and the two halves, which the icon keeps. */
FINCH_EXPORT int
_FinchIconRefGet(IconRef icon, CFTypeRef *value, IconRef *back, IconRef *front)
{
    pthread_mutex_lock(&lock);
    int kind = -1;
    if (known(icon)) {
        if (icon->override)
            icon = icon->override;
        kind = icon->kind;
        *value = icon->value;
        *back = icon->back;
        *front = icon->front;
    }
    pthread_mutex_unlock(&lock);
    return kind;
}

#pragma mark - Finding icons

/* The types that the system's icons stand for; anything else is a document's. */
static NSString *
system_type(OSType type)
{
    switch (type) {
    case kGenericFolderIcon:
    case kOpenFolderIcon:
    case kSystemFolderIcon:
    case kAppleMenuFolderIcon:
    case kApplicationsFolderIcon:
    case kDocumentsFolderIcon:
    case kDesktopIcon:
    case kUsersFolderIcon:
    case kFontsFolderIcon:
    case kPreferencesFolderIcon:
    case kUtilitiesFolderIcon:
    case kSharedFolderIcon:
        return (NSString *)kUTTypeFolder;
    case kGenericApplicationIcon:
        return (NSString *)kUTTypeApplicationBundle;
    case kGenericHardDiskIcon:
    case kGenericCDROMIcon:
    case kGenericFloppyIcon:
    case kGenericRemovableMediaIcon:
    case kGenericRAMDiskIcon:
    case kGenericFileServerIcon:
        return (NSString *)kUTTypeVolume;
    }
    return (NSString *)kUTTypeData;
}

static NSString *
type_for(CFStringRef tagClass, NSString *tag)
{
    NSString *type = tag.length ? [(NSString *)UTTypeCreatePreferredIdentifierForTag(tagClass, (CFStringRef)tag, NULL) autorelease] : nil;
    return type && ![type hasPrefix:@"dyn."] ? type : nil;
}

static NSString *type_for_code(OSType code) { return code ? type_for(kUTTagClassOSType, [(NSString *)UTCreateStringForOSType(code) autorelease]) : nil; }

/* By creator and type: one that was registered, one that's still held, an app's by its signature, or the type's. */
OSErr
GetIconRef(SInt16 vRefNum, OSType creator, OSType iconType, IconRef *out)
{
    (void)vRefNum;
    if (!out)
        return paramErr;
    pthread_mutex_lock(&lock);
    IconRef icon = icons;
    while (icon && !(icon->named && icon->creator == creator && icon->type == iconType))
        icon = icon->next;
    if (icon) {
        icon->owners++;
    } else {
        @autoreleasepool {
            CFURLRef app = NULL;
            if (iconType == kGenericApplicationIcon && creator && creator != kSystemIconsCreator)
                LSFindApplicationForInfo(creator, NULL, NULL, NULL, &app);
            NSString *type = creator == kSystemIconsCreator ? system_type(iconType) : type_for_code(iconType) ?: system_type(iconType);
            icon = app ? make(kIconOfItem, app) : make(kIconOfType, type);
            if (app)
                CFRelease(app);
            icon->named = true;
            icon->creator = creator;
            icon->type = iconType;
        }
    }
    *out = icon;
    pthread_mutex_unlock(&lock);
    return noErr;
}

OSErr
GetIconRefFromTypeInfo(OSType creator, OSType type, CFStringRef extension, CFStringRef MIMEType, IconServicesUsageFlags flags, IconRef *out)
{
    (void)creator, (void)flags;
    if (!out)
        return paramErr;
    @autoreleasepool {
        NSString *found = type_for(kUTTagClassFilenameExtension, (NSString *)extension) ?: type_for(kUTTagClassMIMEType, (NSString *)MIMEType) ?: type_for_code(type) ?: (NSString *)kUTTypeData;
        *out = make(kIconOfType, found);
    }
    return noErr;
}

/* Of an item, or of what a name and information say about one. */
OSStatus
GetIconRefFromFileInfo(const FSRef *ref, UniCharCount nameLength, const UniChar *name, FSCatalogInfoBitmap which, const FSCatalogInfo *info,
                       IconServicesUsageFlags flags, IconRef *out, SInt16 *label)
{
    if (!out)
        return paramErr;
    FSCatalogInfo own;
    if (label) {
        *label = 0;
        if (!(which & kFSCatInfoFinderInfo) || !info)
            info = ref && !FSGetCatalogInfo(ref, kFSCatInfoFinderInfo, &own, NULL, NULL, NULL) ? &own : NULL;
        if (info)
            *label = (SInt16)((((const FileInfo *)info->finderInfo)->finderFlags & kColor) >> 1);
    }
    CFURLRef url = ref ? CFURLCreateFromFSRef(NULL, ref) : NULL;
    if (url) {
        *out = make(kIconOfItem, url);
        CFRelease(url);
        return noErr;
    }
    @autoreleasepool {
        NSString *text = name ? [NSString stringWithCharacters:name length:nameLength] : nil;
        return GetIconRefFromTypeInfo(0, 0, (CFStringRef)text.pathExtension, NULL, flags, out);
    }
}

OSErr
GetIconRefFromFolder(SInt16 vRefNum, SInt32 parentFolderID, SInt32 folderID, SInt8 attributes, SInt8 accessPrivileges, IconRef *out)
{
    (void)vRefNum, (void)parentFolderID, (void)attributes, (void)accessPrivileges;
    return !out || !folderID ? paramErr : GetIconRef(kOnSystemDisk, kSystemIconsCreator, kGenericFolderIcon, out);
}

OSStatus
GetIconRefFromComponent(Component component, IconRef *out)
{
    return !out || !component ? paramErr : GetIconRef(kOnSystemDisk, kSystemIconsCreator, kGenericComponentIcon, out);
}

#pragma mark - Icon families

static CFDataRef
family_data(const void *bytes, Size size)
{
    const UInt8 *p = bytes;
    if (!p || size < 8 || memcmp(p, "icns", 4))
        return NULL;
    UInt32 length = OSReadBigInt32(p, 4);
    return length >= 8 && length <= (UInt64)size ? CFDataCreate(NULL, p, (CFIndex)length) : NULL;
}

OSStatus
GetIconRefFromIconFamilyPtr(const IconFamilyResource *family, Size size, IconRef *out)
{
    CFDataRef data = family_data(family, size);
    if (!data || !out) {
        if (data)
            CFRelease(data);
        return paramErr;
    }
    *out = make(kIconOfFamily, data);
    CFRelease(data);
    return noErr;
}

static OSStatus
enter(OSType creator, OSType type, IconRef icon, IconRef *out)
{
    UnregisterIconRef(creator, type);
    pthread_mutex_lock(&lock);
    icon->named = true;
    icon->creator = creator;
    icon->type = type;
    icon->owners++; /* the register's, until it's taken out */
    pthread_mutex_unlock(&lock);
    if (out)
        *out = icon;
    else
        ReleaseIconRef(icon);
    return noErr;
}

OSErr
RegisterIconRefFromIconFamily(OSType creator, OSType type, IconFamilyHandle family, IconRef *out)
{
    if (!family || !*family)
        return paramErr;
    IconRef icon = NULL;
    OSStatus error = GetIconRefFromIconFamilyPtr(*family, GetHandleSize((Handle)family), &icon);
    return (OSErr)(error ? error : enter(creator, type, icon, out));
}

OSStatus
RegisterIconRefFromFSRef(OSType creator, OSType type, const FSRef *file, IconRef *out)
{
    IconFamilyHandle family = NULL;
    OSStatus error = file ? ReadIconFromFSRef(file, &family) : paramErr;
    if (!error)
        error = RegisterIconRefFromIconFamily(creator, type, family, out);
    if (family)
        DisposeHandle((Handle)family);
    return error;
}

OSErr
UnregisterIconRef(OSType creator, OSType type)
{
    pthread_mutex_lock(&lock);
    IconRef icon = icons;
    while (icon && !(icon->named && icon->kind == kIconOfFamily && icon->creator == creator && icon->type == type))
        icon = icon->next;
    if (icon) {
        icon->named = false;
        ReleaseIconRef(icon);
    }
    pthread_mutex_unlock(&lock);
    return icon ? noErr : noSuchIconErr;
}

/* An icon file's family, or that of the item's icon. */
OSStatus
ReadIconFromFSRef(const FSRef *ref, IconFamilyHandle *out)
{
    CFURLRef url = ref ? CFURLCreateFromFSRef(NULL, ref) : NULL;
    if (!url || !out) {
        if (url)
            CFRelease(url);
        return ref && out ? fnfErr : paramErr;
    }
    OSStatus error = noErr;
    @autoreleasepool {
        NSData *data = [NSData dataWithContentsOfURL:(NSURL *)url];
        CFDataRef family = family_data(data.bytes, (Size)data.length);
        if (family) {
            Handle handle = NewHandle(0);
            error = PtrToHand(CFDataGetBytePtr(family), &handle, CFDataGetLength(family));
            *out = (IconFamilyHandle)handle;
            CFRelease(family);
        } else {
            /* (HIServices makes it, as that takes drawing) */
            OSErr (*to_family)(IconRef, UInt32, IconFamilyHandle *) = dlsym(RTLD_DEFAULT, "IconRefToIconFamily");
            IconRef icon = make(kIconOfItem, url);
            error = to_family ? to_family(icon, 0xffffffff, out) : noIconDataAvailableErr;
            ReleaseIconRef(icon);
        }
    }
    CFRelease(url);
    return error;
}

/* Every icon is drawn at any size, so all sizes of 32 bits and their masks are there. */
Boolean
IsDataAvailableInIconRef(OSType kind, IconRef icon)
{
    static const OSType kinds[] = {kSmall32BitData, kLarge32BitData, kHuge32BitData, kThumbnail32BitData, kSmall8BitMask, kLarge8BitMask, kHuge8BitMask, kThumbnail8BitMask,
                                   kIconServices256PixelDataARGB, kIconServices512PixelDataARGB, kIconServices1024PixelDataARGB, kIconServices16PixelDataARGB,
                                   kIconServices32PixelDataARGB, kIconServices48PixelDataARGB, kIconServices128PixelDataARGB};
    for (size_t i = 0; i < sizeof kinds / sizeof *kinds; i++)
        if (kinds[i] == kind)
            return IsValidIconRef(icon);
    return false;
}

#pragma mark - Combining

OSErr
CompositeIconRef(IconRef back, IconRef front, IconRef *out)
{
    if (!out || !IsValidIconRef(back) || !IsValidIconRef(front))
        return paramErr;
    AcquireIconRef(back);
    AcquireIconRef(front);
    IconRef icon = make(kIconComposite, NULL);
    icon->back = back;
    icon->front = front;
    *out = icon;
    return noErr;
}

/* (the answer is an error for a plain one; the halves are the caller's to release) */
OSErr
IsIconRefComposite(IconRef icon, IconRef *back, IconRef *front)
{
    pthread_mutex_lock(&lock);
    bool composite = known(icon) && icon->kind == kIconComposite;
    if (composite && back) {
        AcquireIconRef(icon->back);
        *back = icon->back;
    }
    if (composite && front) {
        AcquireIconRef(icon->front);
        *front = icon->front;
    }
    pthread_mutex_unlock(&lock);
    return composite ? noErr : paramErr;
}

/* Another's picture for every use of an icon, as the header says. (macOS 26 takes the call and changes nothing.) */
OSErr
OverrideIconRef(IconRef old, IconRef new)
{
    if (!IsValidIconRef(old) || !IsValidIconRef(new) || old == new)
        return paramErr;
    AcquireIconRef(new);
    pthread_mutex_lock(&lock);
    IconRef before = old->override;
    old->override = new;
    pthread_mutex_unlock(&lock);
    if (before)
        ReleaseIconRef(before);
    return noErr;
}

OSErr
RemoveIconRefOverride(IconRef icon)
{
    pthread_mutex_lock(&lock);
    bool found = known(icon);
    IconRef before = found ? icon->override : NULL;
    if (found)
        icon->override = NULL;
    pthread_mutex_unlock(&lock);
    if (before)
        ReleaseIconRef(before);
    return found ? noErr : paramErr;
}

/* These three aren't there any more on macOS either. */
OSErr
UpdateIconRef(IconRef icon)
{
    (void)icon;
    return unimpErr;
}

OSErr
SetCustomIconsEnabled(SInt16 vRefNum, Boolean enable)
{
    (void)vRefNum, (void)enable;
    return unimpErr;
}

OSErr
GetCustomIconsEnabled(SInt16 vRefNum, Boolean *enabled)
{
    (void)vRefNum, (void)enabled;
    return unimpErr;
}
