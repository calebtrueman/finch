/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-file-operations-test: FSCopyObjectSync and its family, FSFileOperation, FSReplaceObject, what volumes and open
 * forks say of themselves. Everything is made in a folder of its own; nothing goes to the Trash, nothing is mounted.
 */
#import <Foundation/Foundation.h>
#include <CoreServices/CoreServices.h>
#include <dlfcn.h>
#include <sys/stat.h>
#include <sys/xattr.h>

static NSString *root;

static const char *at(NSString *path) { return [root stringByAppendingPathComponent:path].fileSystemRepresentation; }
static void put(NSString *path) { [path writeToFile:@(at(path)) atomically:NO encoding:NSUTF8StringEncoding error:NULL]; }

static NSString *
tree(void)
{
    NSMutableArray *all = [NSMutableArray array];
    for (NSString *path in [[NSFileManager.defaultManager subpathsAtPath:root] sortedArrayUsingSelector:@selector(compare:)]) {
        struct stat st;
        lstat(at(path), &st);
        [all addObject:S_ISDIR(st.st_mode) ? [path stringByAppendingString:@"/"] : S_ISLNK(st.st_mode) ? [path stringByAppendingString:@"@"] : [NSString stringWithFormat:@"%@(%lld)", path, st.st_size]];
    }
    return [all componentsJoinedByString:@" "];
}

static void
reset(void)
{
    NSFileManager *manager = NSFileManager.defaultManager;
    [manager removeItemAtPath:root error:NULL];
    for (NSString *folder in @[@"src/sub", @"dst", @"dst2/src"])
        [manager createDirectoryAtPath:@(at(folder)) withIntermediateDirectories:YES attributes:nil error:NULL];
    [@"hello" writeToFile:@(at(@"a.txt")) atomically:NO encoding:NSUTF8StringEncoding error:NULL];
    [@"other!!" writeToFile:@(at(@"b.txt")) atomically:NO encoding:NSUTF8StringEncoding error:NULL];
    [@"in" writeToFile:@(at(@"src/sub/in.txt")) atomically:NO encoding:NSUTF8StringEncoding error:NULL];
    symlink("a.txt", at(@"link"));
    setxattr(at(@"a.txt"), "user.x", "v", 1, 0, 0);
    chmod(at(@"a.txt"), 0640);
}

static const char *
below(const char *path)
{
    const char *found = path ? strstr(path, root.lastPathComponent.UTF8String) : "none";
    return path && found ? found + root.lastPathComponent.length : found ?: "elsewhere";
}

static void
show(const char *what, OSStatus status, char *target)
{
    printf("%s: %d %s | %s\n", what, (int)status, status ? "" : below(target), tree().UTF8String);
    free(target);
}

#define CASE(what, call)              \
    do {                              \
        reset();                      \
        target = NULL;                \
        OSStatus status = (call);     \
        show(what, status, target);   \
        target = NULL;                \
    } while (0)

static FSFileOperationStage last;
static BOOL backwards;

static void
told(FSFileOperationRef op __unused, const char *item, FSFileOperationStage stage, OSStatus error, CFDictionaryRef status, void *info)
{
    backwards = backwards || stage < last;
    last = stage;
    if (stage != kFSOperationStageComplete)
        return;
    printf("  complete: %s, error %d, %s, %s\n", below(item), (int)error, (char *)info, [[[(NSDictionary *)status allKeys] sortedArrayUsingSelector:@selector(compare:)] containsObject:(id)kFSOperationBytesCompleteKey] ? "counts" : "no counts");
    CFRunLoopStop(CFRunLoopGetCurrent());
}

static void
later(const char *what, OSStatus (^start)(FSFileOperationRef op, FSFileOperationClientContext *context))
{
    reset();
    FSFileOperationRef op = FSFileOperationCreate(NULL);
    FSFileOperationClientContext context = {.info = (void *)"context"};
    FSFileOperationScheduleWithRunLoop(op, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
    last = kFSOperationStageUndefined;
    backwards = NO;
    OSStatus status = start(op, &context);
    printf("%s: %d\n", what, (int)status);
    if (!status)
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 10, false);
    char *item = NULL;
    FSFileOperationStage stage = 9;
    OSStatus error = 9;
    CFDictionaryRef about = NULL;
    void *info = NULL;
    FSPathFileOperationCopyStatus(op, &item, &stage, &error, &about, &info);
    printf("  stage %d, error %d, %s, %s, in order %d | %s\n", (int)stage, (int)error, status ? "" : below(item), info ? (char *)info : "none", !backwards, tree().UTF8String);
    FSFileOperationUnscheduleFromRunLoop(op, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
    CFRelease(op);
}

static const char *
path_of(const FSRef *ref)
{
    static UInt8 path[PATH_MAX];
    return FSRefMakePath(ref, path, sizeof path) ? "bad" : below((char *)path);
}

int main(void)
{
    @autoreleasepool {
        Dl_info library;
        dladdr((const void *)FSCopyObjectSync, &library);
        printf("%s\n", library.dli_fname);
        root = [[@(realpath(NSTemporaryDirectory().fileSystemRepresentation, NULL)) stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-fileops-%d", getpid()]] retain];
        char *target = NULL;
        struct stat st;

        CASE("copy file", FSPathCopyObjectSync(at(@"a.txt"), at(@"dst"), NULL, &target, 0));struct stat s;stat(at(@"dst/a.txt"), &s);printf("mode %o xattr %zd\n", s.st_mode&0777, getxattr(at(@"dst/a.txt"), "user.x", 0, 0, 0, 0));
        CASE("copy named", FSPathCopyObjectSync(at(@"a.txt"), at(@"dst"), CFSTR("new"), &target, 0));
        CASE("copy exists", FSPathCopyObjectSync(at(@"a.txt"), at(@"."), CFSTR("b.txt"), &target, 0));
        CASE("copy over", FSPathCopyObjectSync(at(@"a.txt"), at(@"."), CFSTR("b.txt"), &target, kFSFileOperationOverwrite));
        CASE("copy onto self", FSPathCopyObjectSync(at(@"a.txt"), at(@"."), NULL, &target, 0));
        CASE("copy onto self over", FSPathCopyObjectSync(at(@"a.txt"), at(@"."), 0, &target, 1));
        CASE("copy dir", FSPathCopyObjectSync(at(@"src"), at(@"dst"), NULL, &target, 0));
        CASE("copy dir exists", FSPathCopyObjectSync(at(@"src"), at(@"dst2"), NULL, &target, 0));
        CASE("copy dir over", FSPathCopyObjectSync(at(@"src"), at(@"dst2"), 0, &target, 1));
        CASE("copy link", FSPathCopyObjectSync(at(@"link"), at(@"dst"), NULL, &target, 0));
        CASE("copy missing", FSPathCopyObjectSync(at(@"none"), at(@"dst"), NULL, &target, 0));
        CASE("copy to missing", FSPathCopyObjectSync(at(@"a.txt"), at(@"none"), NULL, &target, 0));
        CASE("copy to file", FSPathCopyObjectSync(at(@"a.txt"), at(@"b.txt"), NULL, &target, 0));
        CASE("copy bad name", FSPathCopyObjectSync(at(@"a.txt"), at(@"dst"), CFSTR("x/y"), &target, 0));
        CASE("copy empty name", FSPathCopyObjectSync(at(@"a.txt"), at(@"dst"), CFSTR(""), &target, 0));
        CASE("copy null", FSPathCopyObjectSync(0, at(@"dst"), 0, &target, 0));
        CASE("copy null dst", FSPathCopyObjectSync(at(@"a.txt"), 0, NULL, &target, 0));
        CASE("copy no target", FSPathCopyObjectSync(at(@"a.txt"), at(@"dst"), NULL, NULL, 0));
        CASE("copy flags", FSPathCopyObjectSync(at(@"a.txt"), at(@"dst"), 0, &target, 0x100));
        CASE("move file", FSPathMoveObjectSync(at(@"a.txt"), at(@"dst"), NULL, &target, 0));
        CASE("move named", FSPathMoveObjectSync(at(@"a.txt"), at(@"dst"), CFSTR("new"), &target, 0));
        CASE("move exists", FSPathMoveObjectSync(at(@"a.txt"), at(@"."), CFSTR("b.txt"), &target, 0));
        CASE("move over", FSPathMoveObjectSync(at(@"a.txt"), at(@"."), CFSTR("b.txt"), &target, 1));
        CASE("move onto self", FSPathMoveObjectSync(at(@"a.txt"), at(@"."), NULL, &target, 0));
        CASE("move dir", FSPathMoveObjectSync(at(@"src"), at(@"dst"), NULL, &target, 0));
        CASE("move dir over", FSPathMoveObjectSync(at(@"src"), at(@"dst2"), 0, &target, 1));
        CASE("move dir into self", FSPathMoveObjectSync(at(@"src"), at(@"src/sub"), NULL, &target, 0));
        CASE("move missing", FSPathMoveObjectSync(at(@"none"), at(@"dst"), NULL, &target, 0));
        CASE("replace", FSPathReplaceObject(at(@"a.txt"), at(@"b.txt"), 0, NULL, NULL, 0));
        CASE("replace name", FSPathReplaceObject(at(@"a.txt"), at(@"b.txt"), CFSTR("c.txt"), NULL, NULL, 0));
        CASE("replace name taken", FSPathReplaceObject(at(@"a.txt"), at(@"b.txt"), CFSTR("src"), NULL, NULL, 0));
        CASE("replace missing", FSPathReplaceObject(at(@"none"), at(@"b.txt"), 0, NULL, NULL, 0));
        CASE("replace w missing", FSPathReplaceObject(at(@"a.txt"), at(@"none"), 0, NULL, NULL, 0));
        CASE("replace dir", FSPathReplaceObject(at(@"src"), at(@"dst2"), 0, NULL, NULL, 0));
        CASE("replace dir w file", FSPathReplaceObject(at(@"src"), at(@"a.txt"), 0, NULL, NULL, 0));
        CASE("replace tmp", FSPathReplaceObject(at(@"a.txt"), at(@"b.txt"), 0, CFSTR("tmpname"), at(@"dst"), 0));
        reset();
        put(@"dst2/src/keep");
        show("copy over a full folder", FSPathCopyObjectSync(at(@"src"), at(@"dst2"), NULL, &target, 1), target);
        reset();
        put(@"dst2/src/keep");
        show("move over a full folder", FSPathMoveObjectSync(at(@"src"), at(@"dst2"), NULL, &target, 1), target);
        CASE("file over folder", FSPathCopyObjectSync(at(@"a.txt"), at(@"."), CFSTR("src"), &target, 1));
        CASE("folder over file", FSPathCopyObjectSync(at(@"src"), at(@"."), CFSTR("a.txt"), &target, 1));
        CASE("backup", FSPathReplaceObject(at(@"a.txt"), at(@"b.txt"), NULL, CFSTR("old"), at(@"dst"), kFSReplaceObjectSaveOriginalAsABackup));
        CASE("backup without a name", FSPathReplaceObject(at(@"a.txt"), at(@"b.txt"), NULL, NULL, at(@"dst"), kFSReplaceObjectSaveOriginalAsABackup));
        CASE("backup under its own name", FSPathReplaceObject(at(@"a.txt"), at(@"b.txt"), CFSTR("c.txt"), NULL, at(@"dst"), kFSReplaceObjectSaveOriginalAsABackup));
        CASE("replacement's name", FSPathReplaceObject(at(@"a.txt"), at(@"b.txt"), CFSTR("b.txt"), NULL, NULL, 0));
        CASE("over a third file", FSPathReplaceObject(at(@"a.txt"), at(@"src/sub/in.txt"), CFSTR("b.txt"), NULL, NULL, 0));
        CASE("folder by folder", FSPathReplaceObject(at(@"src"), at(@"dst2"), NULL, CFSTR("temporary"), at(@"dst"), 0));
        CASE("folder by file", FSPathReplaceObject(at(@"src"), at(@"a.txt"), NULL, CFSTR("temporary"), at(@"dst"), 0));
        CASE("file by folder", FSPathReplaceObject(at(@"a.txt"), at(@"src"), NULL, CFSTR("temporary"), at(@"dst"), 0));
        CASE("both permission flags", FSPathReplaceObject(at(@"a.txt"), at(@"b.txt"), NULL, NULL, NULL, 0xc));

        reset();
        FSPathCopyObjectSync(at(@"a.txt"), at(@"dst"), NULL, NULL, 0);
        stat(at(@"dst/a.txt"), &st);
        printf("a copy's mode %o, attribute %zd\n", st.st_mode & 0777, getxattr(at(@"dst/a.txt"), "user.x", NULL, 0, 0, 0));
        for (OptionBits flags = 0; flags <= 0x10; flags = flags ? flags << 1 : 1) {
            if (flags == kFSReplaceObjectSaveOriginalAsABackup)
                continue;
            reset();
            setxattr(at(@"b.txt"), "user.y", "v", 1, 0, 0);
            OSStatus status = FSPathReplaceObject(at(@"a.txt"), at(@"b.txt"), NULL, NULL, NULL, flags);
            stat(at(@"a.txt"), &st);
            printf("replaced with %x: %d, mode %o, old attribute %zd, new %zd\n", (unsigned)flags, (int)status, st.st_mode & 0777, getxattr(at(@"a.txt"), "user.x", NULL, 0, 0, 0), getxattr(at(@"a.txt"), "user.y", NULL, 0, 0, 0));
        }
        reset();
        FSPathReplaceObject(at(@"a.txt"), at(@"src"), NULL, CFSTR("temporary"), at(@"dst"), 0);
        stat(at(@"a.txt"), &st);
        printf("a folder for a file: mode %o\n", st.st_mode & 0777);
        reset();
        FSPathReplaceObject(at(@"src"), at(@"b.txt"), NULL, CFSTR("temporary"), at(@"dst"), 0);
        stat(at(@"src"), &st);
        printf("a file for a folder: mode %o\n", st.st_mode & 0777);
        reset();
        char directory[PATH_MAX];
        printf("temporary folder %d %s, no room %d, for nothing %d\n", (int)FSPathGetTemporaryDirectoryForReplaceObject(at(@"a.txt"), directory, sizeof directory, 0), strrchr(directory, '/'),
               (int)FSPathGetTemporaryDirectoryForReplaceObject(at(@"a.txt"), directory, 3, 0), (int)FSPathGetTemporaryDirectoryForReplaceObject(at(@"none"), directory, sizeof directory, 0));

        FSRef a, b, folder, made;
        FSPathMakeRef((const UInt8 *)at(@"a.txt"), &a, NULL);
        FSPathMakeRef((const UInt8 *)at(@"b.txt"), &b, NULL);
        FSPathMakeRef((const UInt8 *)at(@"dst"), &folder, NULL);
        printf("by ref: copy %d", (int)FSCopyObjectSync(&a, &folder, NULL, &made, 0));
        printf(" %s, move %d", path_of(&made), (int)FSMoveObjectSync(&made, &folder, CFSTR("moved"), &made, 0));
        printf(" %s, replace %d", path_of(&made), (int)FSReplaceObject(&b, &made, NULL, NULL, NULL, 0, &made));
        printf(" %s\n", path_of(&made));

        FSFileOperationRef op = FSFileOperationCreate(NULL);
        FSFileOperationStage stage = 9;
        OSStatus error = 9;
        CFDictionaryRef about = NULL;
        printf("own type %d, status %d", CFGetTypeID(op) == FSFileOperationGetTypeID(), (int)FSPathFileOperationCopyStatus(op, NULL, &stage, &error, &about, NULL));
        printf(" stage %d, error %d, %s\n", (int)stage, (int)error, about ? "counts" : "none");
        printf("schedule %d, cancel %d, unschedule %d, again %d\n", (int)FSFileOperationScheduleWithRunLoop(op, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode), (int)FSFileOperationCancel(op),
               (int)FSFileOperationUnscheduleFromRunLoop(op, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode), (int)FSFileOperationUnscheduleFromRunLoop(op, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode));
        CFRelease(op);
        later("copy a file later", ^(FSFileOperationRef o, FSFileOperationClientContext *c) { return FSPathCopyObjectAsync(o, at(@"a.txt"), at(@"dst"), NULL, 0, told, 0, c); });
        later("copy a folder later", ^(FSFileOperationRef o, FSFileOperationClientContext *c) { return FSPathCopyObjectAsync(o, at(@"src"), at(@"dst"), CFSTR("new"), 0, told, 0, c); });
        later("copy without a look", ^(FSFileOperationRef o, FSFileOperationClientContext *c) { return FSPathCopyObjectAsync(o, at(@"src"), at(@"dst"), NULL, kFSFileOperationSkipPreflight, told, 0, c); });
        later("move a folder later", ^(FSFileOperationRef o, FSFileOperationClientContext *c) { return FSPathMoveObjectAsync(o, at(@"src"), at(@"dst"), NULL, 0, told, 0, c); });
        later("copy nothing later", ^(FSFileOperationRef o, FSFileOperationClientContext *c) { return FSPathCopyObjectAsync(o, at(@"none"), at(@"dst"), NULL, 0, told, 0, c); });
        later("copy onto a file later", ^(FSFileOperationRef o, FSFileOperationClientContext *c) { return FSPathCopyObjectAsync(o, at(@"a.txt"), at(@"."), CFSTR("b.txt"), 0, told, 0, c); });

        /* volumes: only asked */
        reset();
        FSCatalogInfo where;
        FSPathMakeRef((const UInt8 *)at(@"a.txt"), &a, NULL);
        FSPathMakeRef((const UInt8 *)at(@"dst"), &folder, NULL);
        FSGetCatalogInfo(&a, kFSCatInfoVolume, &where, NULL, NULL, NULL);
        CFStringRef disk = NULL;
        FSVolumeRefNum volume = 0;
        printf("disk %d", (int)FSCopyDiskIDForVolume(where.volume, &disk));
        printf(" %d", [(NSString *)disk hasPrefix:@"disk"]);
        printf(", its volume %d", (int)FSGetVolumeForDiskID(disk, &volume));
        printf(" %d; no such disk %d, volume %d\n", volume == where.volume, (int)FSGetVolumeForDiskID(CFSTR("nodisk"), &volume), (int)FSCopyDiskIDForVolume(-9999, &disk));
        GetVolParmsInfoBuffer parameters = {0};
        printf("parameters %d", (int)FSGetVolumeParms(where.volume, &parameters, sizeof parameters));
        printf(" version %d, attributes %x, more %x, grade %d, names %u, a device %d\n", parameters.vMVersion, (unsigned)parameters.vMAttrib, (unsigned)parameters.vMExtendedAttributes, (int)parameters.vMVolumeGrade,
               (unsigned)parameters.vMMaxNameLength, parameters.vMDeviceID && !strncmp(parameters.vMDeviceID, "disk", 4));
        printf("few of them %d, no such volume %d\n", (int)FSGetVolumeParms(where.volume, &parameters, 4), (int)FSGetVolumeParms(-9999, &parameters, sizeof parameters));
        ByteCount size = 0;
        printf("how it was mounted %d\n", (int)FSGetVolumeMountInfoSize(where.volume, &size));
        FSVolumeOperation volumes = NULL;
        FSMountStatus mounting = 9;
        FSUnmountStatus unmounting = 9;
        FSEjectStatus ejecting = 9;
        pid_t who = 0;
        void *data;
        printf("operation %d", (int)FSCreateVolumeOperation(&volumes));
        printf(", mounting %d", (int)FSGetAsyncMountStatus(volumes, &mounting, &error, &volume, &data));
        printf(", unmounting %d", (int)FSGetAsyncUnmountStatus(volumes, &unmounting, &error, &volume, &who, &data));
        printf(", ejecting %d", (int)FSGetAsyncEjectStatus(volumes, &ejecting, &error, &volume, &who, &data));
        printf(", dispose %d\n", (int)FSDisposeVolumeOperation(volumes));
        FSVolumeInfo nothing = {0};
        printf("set nothing %d, of no volume %d; eject no volume %d\n", (int)FSSetVolumeInfo(where.volume, 0, &nothing), (int)FSSetVolumeInfo(-9999, 0, &nothing), (int)FSEjectVolumeSync(-9999, 0, &who));

        /* open forks */
        HFSUniStr255 resource;
        FSGetResourceForkName(&resource);
        for (SInt8 permissions = 0; permissions <= 4; permissions++) {
            FSIORefNum fork = 0, found = 0;
            FSForkInfo info = {0};
            FSRef file;
            HFSUniStr255 name;
            FSOpenFork(&a, 0, NULL, permissions, &fork);
            FSSetForkPosition(fork, fsFromStart, 2);
            printf("fork for %d: %d", permissions, (int)FSGetForkCBInfo(fork, 0, NULL, &found, &info, &file, &name));
            printf(" itself %d, %s, name %d, flags %x, may %d, at %llu of %llu in %llu, volume %d, node %d\n", found == fork, path_of(&file), name.length, info.flags, info.permissions, info.currentPosition, info.logicalEOF,
                   info.physicalEOF, info.volume == where.volume, info.nodeID != 0);
            FSCloseFork(fork);
        }
        FSIORefNum fork = 0, found = 0;
        FSForkInfo info = {0};
        ByteCount written = 0;
        FSOpenFork(&a, resource.length, resource.unicode, fsRdWrPerm, &fork);
        FSWriteFork(fork, fsAtMark, 0, 3, "abc", &written);
        HFSUniStr255 name;
        FSGetForkCBInfo(fork, 0, NULL, &found, &info, NULL, &name);
        printf("resource fork: name %d, flags %x, %llu\n", name.length, info.flags, info.logicalEOF);
        short next = 0;
        int seen = 0;
        while (!(error = FSGetForkCBInfo(0, where.volume, &next, &found, NULL, NULL, NULL)))
            seen += found == fork;
        printf("found among all %d, at the end %d, not open %d, no fork asked %d\n", seen, (int)error, (int)FSGetForkCBInfo(9999, 0, NULL, &found, NULL, NULL, NULL), (int)FSGetForkCBInfo(0, 0, NULL, &found, NULL, NULL, NULL));
        FSCloseFork(fork);
        UniChar plain[] = {'n', 'e', 'w'};
        printf("make and open %d", (int)FSCreateFileAndOpenForkUnicode(&folder, 3, plain, 0, NULL, 0, NULL, fsRdWrPerm, &fork, &made));
        FSWriteFork(fork, fsAtMark, 0, 3, "abc", &written);
        FSCloseFork(fork);
        printf(" %s, again %d | %s\n", path_of(&made), (int)FSCreateFileAndOpenForkUnicode(&folder, 3, plain, 0, NULL, 0, NULL, fsRdWrPerm, &fork, &made), tree().UTF8String);

        FSIterator each;
        FSOpenIterator(&folder, kFSIterateFlat, &each);
        FSSearchParams wanted = {.searchBits = fsSBPartialName, .searchNameLength = 3, .searchName = plain};
        ItemCount count = 0;
        FSRef results[2];
        Boolean changed;
        printf("search a catalog %d\n", (int)FSCatalogSearch(each, &wanted, 2, &count, &changed, 0, NULL, results, NULL, NULL));
        FSCloseIterator(each);
        [NSFileManager.defaultManager removeItemAtPath:root error:NULL];
    }
    return 0;
}
