/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-file-trash-finch-test: FSMoveObjectToTrashSync and its family, in a home folder of the test's own. For Finch only:
 * on macOS the Trash is the user's whatever the home folder is said to be.
 */
#include <CoreServices/CoreServices.h>
#include <stdio.h>
#include <sys/stat.h>
#include <unistd.h>

static char root[PATH_MAX];

static const char *
at(const char *name)
{
    static char paths[4][PATH_MAX];
    static int next;
    char *path = paths[next++ & 3];
    snprintf(path, PATH_MAX, "%s/%s", root, name);
    return path;
}

static void
put(const char *name)
{
    FILE *file = fopen(at(name), "w");
    fputs("text", file);
    fclose(file);
}

static void
done(FSFileOperationRef op __unused, const char *item, FSFileOperationStage stage, OSStatus error, CFDictionaryRef status __unused, void *info __unused)
{
    if (stage != kFSOperationStageComplete)
        return;
    printf("later: %d %s\n", (int)error, item + strlen(root));
    CFRunLoopStop(CFRunLoopGetCurrent());
}

int
main(void)
{
    confstr(_CS_DARWIN_USER_TEMP_DIR, root, sizeof root);
    strlcat(root, "finch-trash-XXXXXX", sizeof root);
    if (!mkdtemp(root))
        return 1;
    char real[PATH_MAX];
    strlcpy(root, realpath(root, real), sizeof root);
    setenv("HOME", root, 1);
    setenv("CFFIXED_USER_HOME", root, 1);
    FSRef home;
    UInt8 found[PATH_MAX];
    if (FSFindFolder(kUserDomain, kCurrentUserFolderType, false, &home) || FSRefMakePath(&home, found, sizeof found) || strcmp((char *)found, root)) {
        printf("not in a home folder of its own: nothing done\n");
        return 1;
    }
    for (int i = 0; i < 3; i++) {
        char *target = NULL;
        put("a.txt");
        OSStatus status = FSPathMoveObjectToTrashSync(at("a.txt"), &target, 0);
        printf("trashed: %d %s, gone %d\n", (int)status, target ? target + strlen(root) : "nothing", access(at("a.txt"), F_OK) != 0);
        free(target);
    }
    printf("nothing there: %d\n", (int)FSPathMoveObjectToTrashSync(at("none"), NULL, 0));
    mkdir(at("folder"), 0755);
    put("folder/in");
    FSRef folder, trashed;
    FSPathMakeRef((const UInt8 *)at("folder"), &folder, NULL);
    printf("a folder: %d", (int)FSMoveObjectToTrashSync(&folder, &trashed, 0));
    printf(" %s, whole %d\n", FSRefMakePath(&trashed, found, sizeof found) ? "nothing" : (char *)found + strlen(root), !access(at(".Trash/folder/in"), F_OK));
    put("b");
    FSFileOperationRef op = FSFileOperationCreate(NULL);
    FSFileOperationScheduleWithRunLoop(op, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
    printf("start: %d\n", (int)FSPathMoveObjectToTrashAsync(op, at("b"), 0, done, 0, NULL));
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 10, false);
    CFRelease(op);
    FSRef all;
    FSPathMakeRef((const UInt8 *)root, &all, NULL);
    for (const char *const *each = (const char *const[]){".Trash/a.txt", ".Trash/a 2.txt", ".Trash/a 3.txt", ".Trash/folder/in", ".Trash/folder", ".Trash/b", ".Trash", "", NULL}; *each; each++)
        remove(at(*each));
    printf("cleaned up %d\n", access(root, F_OK) != 0);
    return 0;
}
