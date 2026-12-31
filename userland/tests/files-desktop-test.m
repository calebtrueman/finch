/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What Files does besides showing folders (userland/shell/Files): what is on the desktop, volumes, each with a Trash
 * of its own, that come and are ejected, and tags as places. In a temporary home, on a headless
 * window server. The volume is a disk image of the test's that no one else is shown, or, in the VM, one in memory.
 *
 *   finch-files-desktop-test SERVER FILES.APP APPLEEVENTSD [FOLDER-FOR-PICTURES]
 */
#import "files-desk.h"
#include <libproc.h>
#include <sys/mount.h>

static NSString *disk;

static BOOL
run(NSArray<NSString *> *command)
{
    NSTask *t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:command[0]];
    t.arguments = [command subarrayWithRange:NSMakeRange(1, command.count - 1)];
    t.standardOutput = t.standardError = NSFileHandle.fileHandleWithNullDevice;
    /* (not with the desktop's surroundings: it's the system's own tool) */
    t.environment = @{@"PATH" : @"/usr/bin:/bin:/usr/sbin:/sbin"};
    if (![t launchAndReturnError:NULL])
        return NO;
    [t waitUntilExit];
    return t.terminationStatus == 0;
}

static BOOL
mounted(void)
{
    struct statfs fs;
    return statfs(disk.fileSystemRepresentation, &fs) == 0 && !strcmp(fs.f_mntonname, disk.fileSystemRepresentation);
}

/* Says on stderr who has what of the disk's open, for when it can't be ejected. */
static void
holders(const char *when)
{
    const char *at = disk.fileSystemRepresentation;
    size_t n = strlen(at);
    pid_t pids[2048];
    int count = proc_listallpids(pids, sizeof pids);
    fprintf(stderr, "in use %s:\n", when);
    for (int i = 0; i < count; i++) {
        char name[64] = "";
        proc_name(pids[i], name, sizeof name);
        struct proc_fdinfo fds[1024];
        int size = proc_pidinfo(pids[i], PROC_PIDLISTFDS, 0, fds, sizeof fds);
        for (int k = 0; k < size / (int)sizeof fds[0]; k++) {
            struct vnode_fdinfowithpath v;
            if (fds[k].proc_fdtype == PROX_FDTYPE_VNODE && proc_pidfdinfo(pids[i], fds[k].proc_fd, PROC_PIDFDVNODEPATHINFO, &v, sizeof v) == (int)sizeof v &&
                !strncmp(v.pvip.vip_path, at, n))
                fprintf(stderr, "  %s (%d): file %d, flags %#x, %s\n", name, pids[i], fds[k].proc_fd, v.pfi.fi_openflags, v.pvip.vip_path + n);
        }
        struct proc_vnodepathinfo d;
        if (proc_pidinfo(pids[i], PROC_PIDVNODEPATHINFO, 0, &d, sizeof d) == (int)sizeof d && !strncmp(d.pvi_cdir.vip_path, at, n))
            fprintf(stderr, "  %s (%d): its folder, %s\n", name, pids[i], d.pvi_cdir.vip_path + n);
        struct proc_regionwithpathinfo m;
        for (uint64_t a = 0; proc_pidinfo(pids[i], PROC_PIDREGIONPATHINFO, a, &m, sizeof m) == (int)sizeof m; a = m.prp_prinfo.pri_address + m.prp_prinfo.pri_size)
            if (!strncmp(m.prp_vip.vip_path, at, n))
                fprintf(stderr, "  %s (%d): mapped, %s\n", name, pids[i], m.prp_vip.vip_path + n);
    }
}

static BOOL
insert(void)
{
    [NSFileManager.defaultManager createDirectoryAtPath:disk withIntermediateDirectories:YES attributes:nil error:NULL];
    if (access("/usr/bin/hdiutil", X_OK) != 0)
        return run(@[ @"/sbin/mount_tmpfs", @"-s", @"20m", disk ]) && mounted();
    NSString *image = [home stringByAppendingPathComponent:@"disk.dmg"];
    if (access(image.fileSystemRepresentation, F_OK) != 0 &&
        !run(@[ @"/usr/bin/hdiutil", @"create", @"-quiet", @"-size", @"20m", @"-fs", @"HFS+", @"-volname", @"Disk", image ]))
        return NO;
    return run(@[ @"/usr/bin/hdiutil", @"attach", @"-quiet", @"-nobrowse", @"-mountpoint", disk, image ]) && mounted();
}

static BOOL
in_home(NSString *path)
{
    struct stat st;
    return lstat([home stringByAppendingPathComponent:path].fileSystemRepresentation, &st) == 0;
}

static BOOL
comes_home(NSString *path) { return until(^BOOL { return in_home(path); }); }
static BOOL
goes_home(NSString *path) { return until(^BOOL { return !in_home(path); }); }

/* The middle of an icon on the desktop: columns from the right, rows from the top. */
static NSPoint
cell(int column, int row)
{
    FWSWindowInfo d = {0};
    find(^BOOL(const FWSWindowInfo *x) { return x->level == (int)CGWindowLevelForKey(kCGDesktopIconWindowLevelKey); }, &d);
    return NSMakePoint(d.frame.x + d.frame.width - 4 - 120 * column - 62, d.frame.y + 6 + 120 * row + 44);
}

/* A place in the sidebar, by its row (headings too). */
static NSPoint
place(FWSWindowInfo w, int row)
{
    return NSMakePoint(w.frame.x + 80, w.frame.y + 52 + 2 + 26 * row + 13);
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        if ([NSBundle.mainBundle.bundleIdentifier hasPrefix:@"org.finch.desktoptest."])
            return app();
    }
    if (argc < 4)
        return 2;
    setvbuf(stdout, NULL, _IOLBF, 0);
    @autoreleasepool {
        folder = argc > 4 ? @(argv[4]) : nil;
        start_files(argv);
        NSFileManager *fm = NSFileManager.defaultManager;
        NSWorkspace *ws = NSWorkspace.sharedWorkspace;
        NSString *shelf = [home stringByAppendingPathComponent:@"Volumes"];
        setenv("FINCH_FILES_VOLUMES", shelf.fileSystemRepresentation, 1);
        disk = [shelf stringByAppendingPathComponent:@"Disk"];
        [fm createDirectoryAtPath:shelf withIntermediateDirectories:YES attributes:nil error:NULL];
        write_file(@"list.txt", @"a list");
        write_file(@"plan.txt", @"a plan");
        write_file(@"../Desktop/Box/inside.txt", @"inside");
        write_file(@"../Desktop/note.txt", @"a note");
        write_file(@"../Desktop/zebra.txt", @"a zebra");

        printf("-- on the desktop\n");
        [ws openURL:[NSURL fileURLWithPath:docs isDirectory:YES]];
        shown(@"Documents");
        settle();
        FWSWindowInfo w = window(@"Documents");
        picture(@"2026-12-28-fieldwork-desktop.png");
        press(13, 'w', CMD);
        closed(@"Documents");
        settle();
        /* Box, note, zebra: from the top right down */
        NSPoint p = cell(0, 0);
        click(p.x, p.y);
        click(p.x, p.y);
        printf("a double click opens a folder in a window: %d\n", shown(@"Box"));
        settle();
        press(13, 'w', CMD);
        closed(@"Box");
        p = cell(0, 1);
        click(p.x, p.y);
        settle();
        picture(@"2026-12-28-fieldwork-desktop-chosen.png");
        RETURN;
        type("memo");
        RETURN;
        printf("Return renames: %d\n", comes_home(@"Desktop/memo.txt") && !in_home(@"Desktop/note.txt"));
        settle();
        drag(cell(0, 1), cell(2, 2), 0);
        settle();
        printf("dragged elsewhere it's still there: %d", in_home(@"Desktop/memo.txt"));
        p = cell(3, 3);
        click(p.x, p.y);
        p = cell(2, 2);
        click(p.x, p.y);
        press(2, 'd', CMD);
        printf(", and stands there: %d\n", comes_home(@"Desktop/memo copy.txt"));
        settle();
        picture(@"2026-12-28-fieldwork-desktop-moved.png");
        p = cell(3, 3);
        click(p.x, p.y);
        press(45, 'n', CMD | SHIFT);
        comes_home(@"Desktop/New Folder");
        settle();
        type("Bin");
        RETURN;
        printf("a new folder: %d\n", comes_home(@"Desktop/Bin"));
        settle();
        drag(cell(0, 2), cell(0, 0), 0);
        printf("dropped on a folder: %d\n", comes_home(@"Desktop/Box/zebra.txt"));
        settle();
        press(6, 'z', CMD);
        printf("undone: %d\n", comes_home(@"Desktop/zebra.txt"));
        settle();
        [ws openURL:[NSURL fileURLWithPath:docs isDirectory:YES]];
        shown(@"Documents");
        settle();
        w = window(@"Documents");
        /* (pushed aside, so that the desktop shows) */
        drag(NSMakePoint(w.frame.x + 270, w.frame.y + 8), NSMakePoint(w.frame.x + 60, w.frame.y + 8), 0);
        settle();
        w = window(@"Documents");
        p = cell(1, 1);
        drag(row(w, 0), p, 0);
        printf("dropped from a window: %d %d\n", comes_home(@"Desktop/list.txt"), !there(@"list.txt"));
        settle();
        picture(@"2026-12-28-fieldwork-desktop-window.png");

        drag(NSMakePoint(w.frame.x + 270, w.frame.y + 8), NSMakePoint(w.frame.x + 480, w.frame.y + 8), 0);
        settle();

        printf("-- a volume\n");
        printf("one comes: %d\n", insert());
        settle();
        w = window(@"Documents");
        picture(@"2026-12-28-fieldwork-volume.png");
        /* PLACES Home Desktop Documents Downloads Pictures Applications Trash VOLUMES the system's, Disk */
        p = place(w, 10);
        click(p.x, p.y);
        printf("it's among the places, and is shown: %d\n", shown(@"Disk"));
        settle();
        [@"on the disk" writeToFile:[disk stringByAppendingPathComponent:@"page.txt"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        settle();
        w = window(@"Disk");
        p = row(w, 0);
        click(p.x, p.y);
        settle();
        press(51, NSDeleteCharacter, CMD);
        NSString *thrown = [NSString stringWithFormat:@"Volumes/Disk/.Trashes/%u/page.txt", getuid()];
        printf("what is thrown away stays on it: %d, and isn't at home: %d\n", comes_home(thrown), !in_home(@".Trash/page.txt"));
        settle();
        p = place(w, 7);
        click(p.x, p.y);
        shown(@"Trash");
        settle();
        picture(@"2026-12-28-fieldwork-volume-trash.png");
        w = window(@"Trash");
        p = row(w, 0);
        click(p.x, p.y);
        press(51, NSDeleteCharacter, CMD);
        printf("the Trash shows it, and puts it back: %d %d\n", comes_home(@"Volumes/Disk/page.txt"), goes_home(thrown));
        settle();
        int busy = open([disk stringByAppendingPathComponent:@"page.txt"].fileSystemRepresentation, O_RDONLY);
        p = place(w, 10);
        click(p.x, p.y);
        shown(@"Disk");
        settle();
        press(14, 'e', CMD);
        printf("one in use can't be ejected: %d", asks());
        settle();
        picture(@"2026-12-28-fieldwork-volume-busy.png");
        RETURN;
        settle();
        picture(@"2026-12-31-volume-answered.png");
        printf(" %d\n", mounted());
        holders("before it is closed");
        close(busy);
        click(w.frame.x + 160 - 15, place(w, 10).y);
        BOOL gone = until(^BOOL { return !mounted(); });
        if (!gone)
            holders("still");
        printf("then its button does: %d, and its window is at home: %d\n", gone, shown(@"Home"));
        settle();
        picture(@"2026-12-28-fieldwork-volume-gone.png");

        printf("-- tags as places\n");
        [ws selectFile:at(@"plan.txt") inFileViewerRootedAtPath:@""];
        shown(@"Documents");
        settle();
        w = window(@"Documents");
        void (^tag)(void) = ^{
            NSPoint q = row(w, 0);
            post(FWS_EVENT_RIGHT_DOWN, q.x, q.y);
            post(FWS_EVENT_RIGHT_UP, q.x, q.y);
            usleep(400000);
            type("tags");
            press(124, NSRightArrowFunctionKey, 0);
            usleep(300000);
            type("blue");
            RETURN;
        };
        tag();
        printf("a tag is given: %d", tagged(@"plan.txt", @"Blue"));
        settle();
        press(6, 'z', CMD);
        printf(", undone: %d", tagged(@"plan.txt", @"none"));
        settle();
        press(6, 'z', CMD | SHIFT);
        printf(", redone: %d\n", tagged(@"plan.txt", @"Blue"));
        settle();
        drag(row(w, 0), place(w, 10), 0);
        settle();
        /* PLACES ... VOLUMES the system's TAGS Blue */
        write_file(@"../Pictures/view.txt", @"a view");
        [ws selectFile:[home stringByAppendingPathComponent:@"Pictures/view.txt"] inFileViewerRootedAtPath:@""];
        shown(@"Pictures");
        settle();
        w = window(@"Pictures");
        drag(row(w, 0), place(w, 11), 0);
        printf("a file dropped on the tag has it: %d, and stays: %d\n", tagged(@"../Pictures/view.txt", @"Blue"), in_home(@"Pictures/view.txt"));
        settle();
        p = place(w, 11);
        click(p.x, p.y);
        shown(@"Home");
        settle();
        picture(@"2026-12-28-fieldwork-tag-place.png");
        w = window(@"Home");
        press(48, '\t', 0);
        press(0, 'a', CMD);
        press(2, 'd', CMD);
        printf("the tag shows all that have it: %d %d\n", comes(@"plan copy.txt"), comes_home(@"Pictures/view copy.txt"));
        settle();
        if (mounted())
            run(@[ @"/usr/bin/hdiutil", @"detach", @"-quiet", disk ]);
        end_files();
    }
    return 0;
}
