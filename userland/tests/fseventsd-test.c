/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-fseventsd-test DAEMON: Finch's fseventsd by itself, with a pipe of the test's in the kernel's place, so what
 * the kernel says is exactly known: each kind of record, whose it is, what was dropped, clients that don't listen, and
 * what is remembered over restarts, orderly and not. (fsevents-test compares the ordinary things with macOS's.)
 */
#include <CoreServices/CoreServices.h>
#include <pthread.h>
#include <sys/fsevents.h>

#include "fsevents-host.h"

static char base[1024], state[1100], fifo[1100], name[64];
static const char *daemon_path;
static int kernel;
static struct stat st;
static dispatch_queue_t q;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;

struct heard { int count; struct { char path[256]; unsigned flags; uint64_t id; int64_t doc; } e[64]; };

static const char *
shorter(const char *p)
{
    size_t n = strlen(base);
    return strncmp(p, base, n) ? p : p[n] ? p + n + 1 : ".";
}

static void
called(ConstFSEventStreamRef s, void *info, size_t n, void *paths, const FSEventStreamEventFlags f[], const FSEventStreamEventId ids[])
{
    struct heard *h = info;
    pthread_mutex_lock(&lock);
    for (size_t i = 0; i < n; i++, h->count++) {
        if (h->count >= 64)
            continue;
        CFTypeRef d = CFArrayGetValueAtIndex(paths, (CFIndex)i);
        int64_t doc = 0;
        CFStringRef p = d;
        if (CFGetTypeID(d) == CFDictionaryGetTypeID()) {
            p = CFDictionaryGetValue(d, kFSEventStreamEventExtendedDataPathKey);
            CFNumberRef number = CFDictionaryGetValue(d, kFSEventStreamEventExtendedDocIDKey);
            if (number)
                CFNumberGetValue(number, kCFNumberSInt64Type, &doc);
        }
        char path[1024];
        CFStringGetFileSystemRepresentation(p, path, sizeof path);
        strlcpy(h->e[h->count].path, shorter(path), 256);
        h->e[h->count].flags = f[i];
        h->e[h->count].id = ids[i];
        h->e[h->count].doc = doc;
    }
    pthread_mutex_unlock(&lock);
}

static void
tell(const char *title, struct heard *h)
{
    static const char *const names[] = {"MustScan", "UserDropped", "KernelDropped", "Wrapped", "HistoryDone", "RootChanged", "Mount", "Unmount", "Created", "Removed", "InodeMeta", "Renamed",
                                        "Modified", "FinderInfo", "Owner", "Xattr", "File", "Dir", "Symlink", "Own", "Hardlink", "LastHardlink", "Cloned"};
    pthread_mutex_lock(&lock);
    printf("%s:%s\n", title, h->count ? "" : " nothing");
    for (int i = 0; i < h->count && i < 64; i++) {
        printf("    %s ", h->e[i].path);
        for (int b = 0; b < 23; b++)
            if (h->e[i].flags >> b & 1)
                printf(" %s", names[b]);
        if (!h->e[i].flags)
            printf(" none");
        if (h->e[i].doc)
            printf(" document %lld", h->e[i].doc);
        printf("\n");
    }
    h->count = 0;
    pthread_mutex_unlock(&lock);
}

/* One record of the kernel's. A path is within the folder, unless it begins with a slash. */
static void
argument(char **p, uint16_t kind, const void *data, uint16_t n)
{
    memcpy(*p, &kind, 2);
    memcpy(*p + 2, &n, 2);
    memcpy(*p + 4, data, n);
    *p += 4 + n;
}

static void
happens(int type, int pid, const char *path, unsigned mode, const char *second)
{
    static char buffer[8192];
    char *p = buffer + 4;
    memcpy(p, &type, 4);
    memcpy(p + 4, &pid, 4);
    p += 8;
    for (int i = 0; i < 2 && path; i++, path = second) {
        char whole[2048];
        if (i && !second)
            break;
        if (*path == '/')
            strlcpy(whole, path, sizeof whole);
        else
            snprintf(whole, sizeof whole, "%s%s%s", base, *path ? "/" : "", path);
        argument(&p, FSE_ARG_STRING, whole, (uint16_t)(strlen(whole) + 1));
        struct { uint64_t ino; int32_t dev; uint32_t mode, uid, docid; } a = {42, st.st_dev, mode, getuid(), 7};
        argument(&p, FSE_ARG_FINFO, &a, sizeof a);
    }
    uint64_t now = 0;
    argument(&p, FSE_ARG_INT64, &now, 8);
    uint16_t done = FSE_ARG_DONE;
    memcpy(p, &done, 2);
    p += 2;
    uint32_t n = (uint32_t)(p - buffer - 4);
    memcpy(buffer, &n, 4);
    write(kernel, buffer, n + 4);
}

enum { FILES = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes, REG = S_IFREG | 0644, DIR_ = S_IFDIR | 0755 };

static FSEventStreamRef
listen_to(struct heard *h, const char *sub, uint64_t since, double latency, unsigned flags)
{
    char path[2048];
    snprintf(path, sizeof path, "%s%s%s", base, *sub ? "/" : "", sub);
    CFStringRef p = CFStringCreateWithFileSystemRepresentation(NULL, path);
    CFArrayRef a = CFArrayCreate(NULL, (const void **)&p, 1, &kCFTypeArrayCallBacks);
    FSEventStreamContext c = {0, h, NULL, NULL, NULL};
    FSEventStreamRef s = FSEventStreamCreate(NULL, called, &c, a, since, latency, flags | kFSEventStreamCreateFlagUseCFTypes);
    FSEventStreamSetDispatchQueue(s, q);
    if (!FSEventStreamStart(s))
        printf("a stream doesn't start\n");
    CFRelease(a);
    CFRelease(p);
    return s;
}

static void
flush(FSEventStreamRef s)
{
    FSEventStreamFlushSync(s);
    dispatch_sync(q, ^{});
}

static void
end(FSEventStreamRef s)
{
    FSEventStreamStop(s);
    FSEventStreamInvalidate(s);
    FSEventStreamRelease(s);
}

static void
stop_daemon(int how)
{
    int status;
    kill(fsevents_host_pids[0], how);
    waitpid(fsevents_host_pids[0], &status, 0);
    fsevents_host_pids[0] = 0;
    if (how == SIGTERM)
        printf("asked to end: %s\n", WIFEXITED(status) && !WEXITSTATUS(status) ? "it did" : "it broke");
}

static void
start_daemon(void)
{
    if (!fsevents_host_daemon(daemon_path, state, fifo, name)) {
        printf("no fseventsd\n");
        exit(1);
    }
}

/* What a new stream is told that asks for all since a number. */
static void
since(const char *title, uint64_t id, unsigned flags)
{
    struct heard h = {0};
    FSEventStreamRef s = listen_to(&h, "", id, 0, flags);
    flush(s);
    end(s);
    dispatch_sync(q, ^{});
    tell(title, &h);
}

int
main(int argc, char **argv)
{
    if (argc != 2)
        return 2;
    setvbuf(stdout, NULL, _IOLBF, 0);
    daemon_path = argv[1];
    char *made = fsevents_host_folder;
    snprintf(made, sizeof fsevents_host_folder, "%s/finch-fseventsd-XXXXXX", getenv("TMPDIR") ?: "/tmp");
    char watched[1100];
    if (!mkdtemp(made))
        return 1;
    atexit(fsevents_host_end);
    snprintf(watched, sizeof watched, "%s/watched", made);
    snprintf(state, sizeof state, "%s/state", made);
    snprintf(fifo, sizeof fifo, "%s/pipe", made);
    snprintf(name, sizeof name, "org.finch.fseventsd-test.%d", getpid());
    mkdir(watched, 0755);
    realpath(watched, base);
    stat(base, &st);
    mkfifo(fifo, 0600);
    kernel = open(fifo, O_RDWR);
    fcntl(kernel, F_SETFD, FD_CLOEXEC);
    q = dispatch_queue_create("heard", NULL);
    start_daemon();
    struct stat ss;
    printf("its folder is its own: %d\n", stat(state, &ss) == 0 && (ss.st_mode & 0777) == 0700);
    __block struct heard h = {0};
    struct heard *hp = &h;

    printf("-- each kind of record\n");
    FSEventStreamRef s = listen_to(hp, "", kFSEventStreamEventIdSinceNow, 0, FILES);
    static const struct { int type; const char *is; unsigned mode; const char *second; } kinds[] = {
        {FSE_CREATE_FILE, "create", REG, NULL}, {FSE_DELETE, "delete", REG, NULL}, {FSE_STAT_CHANGED, "stat", REG, NULL}, {FSE_RENAME, "rename", REG, "new"},
        {FSE_CONTENT_MODIFIED, "content", REG, NULL}, {FSE_EXCHANGE, "exchange", REG, "other"}, {FSE_FINDER_INFO_CHANGED, "finder", REG, NULL}, {FSE_CREATE_DIR, "folder", DIR_, NULL},
        {FSE_CHOWN, "owner", DIR_, NULL}, {FSE_XATTR_MODIFIED, "attribute", REG, NULL}, {FSE_XATTR_REMOVED, "less", S_IFLNK | 0755, NULL}, {FSE_CLONE, "source", REG, "clone"},
        {FSE_CREATE_FILE, "hard", REG | FSE_MODE_HLINK, NULL}, {FSE_DELETE, "last", REG | FSE_MODE_LAST_HLINK, NULL},
    };
    for (size_t i = 0; i < sizeof kinds / sizeof *kinds; i++)
        happens(kinds[i].type, 0, kinds[i].is, kinds[i].mode, kinds[i].second);
    flush(s);
    tell("files", hp);
    end(s);
    s = listen_to(hp, "", kFSEventStreamEventIdSinceNow, 20, FILES);
    happens(FSE_CREATE_FILE, 0, "at once", REG, NULL); /* (and the next only after twenty seconds) */
    sleep(1);
    tell("after a quiet time", hp);
    happens(FSE_CREATE_FILE, 0, "a", REG, NULL);
    happens(FSE_CREATE_FILE, 0, "b", REG, NULL);
    happens(FSE_CONTENT_MODIFIED, 0, "a", REG, NULL);
    happens(FSE_CREATE_FILE, 0, "/private/elsewhere", REG, NULL);
    flush(s);
    tell("a path's are joined, by its last", hp);
    end(s);

    printf("-- what the kernel dropped\n");
    s = listen_to(hp, "", kFSEventStreamEventIdSinceNow, 0, FILES);
    happens(FSE_EVENTS_DROPPED, 0, NULL, 0, NULL);
    flush(s);
    tell("some", hp);
    happens(FSE_CONTENT_MODIFIED, 0, "long", DIR_ | FSE_TRUNCATED_PATH, NULL);
    flush(s);
    tell("the end of a path", hp);
    happens(FSE_CONTENT_MODIFIED | FSE_CONTAINS_DROPPED_EVENTS << FSE_FLAG_SHIFT, 0, "joined", DIR_, NULL);
    flush(s);
    tell("some in a folder", hp);
    end(s);
    char deep[1200];
    snprintf(deep, sizeof deep, "%s/deep", base);
    mkdir(deep, 0755);
    s = listen_to(hp, "deep", kFSEventStreamEventIdSinceNow, 0, FILES);
    happens(FSE_CONTENT_MODIFIED | FSE_CONTAINS_DROPPED_EVENTS << FSE_FLAG_SHIFT, 0, "", DIR_, NULL);
    flush(s);
    tell("some above it", hp);
    end(s);

    printf("-- whose\n");
    s = listen_to(hp, "", kFSEventStreamEventIdSinceNow, 0, FILES | kFSEventStreamCreateFlagIgnoreSelf);
    happens(FSE_CREATE_FILE, getpid(), "mine", REG, NULL);
    happens(FSE_CREATE_FILE, 1, "theirs", REG, NULL);
    flush(s);
    tell("without one's own", hp);
    end(s);
    s = listen_to(hp, "", kFSEventStreamEventIdSinceNow, 0, FILES | kFSEventStreamCreateFlagMarkSelf);
    happens(FSE_CREATE_FILE, getpid(), "mine", REG, NULL);
    happens(FSE_CREATE_FILE, 1, "theirs", REG, NULL);
    flush(s);
    tell("marked", hp);
    end(s);
    s = listen_to(hp, "", kFSEventStreamEventIdSinceNow, 0, FILES | kFSEventStreamCreateFlagUseExtendedData | kFSEventStreamCreateWithDocID);
    happens(FSE_CONTENT_MODIFIED, 0, "document", REG, NULL);
    flush(s);
    tell("with the document's number", hp);
    end(s);

    printf("-- one that doesn't listen\n");
    s = listen_to(hp, "", kFSEventStreamEventIdSinceNow, 0, FILES);
    dispatch_suspend(q);
    happens(FSE_CREATE_FILE, 0, "first", REG, NULL);
    usleep(300000);
    for (int i = 0; i < 40000; i++) {
        char p[32];
        snprintf(p, sizeof p, "many/%d", i);
        happens(FSE_CREATE_FILE, 0, p, REG, NULL);
    }
    FSEventsGetCurrentEventId();
    usleep(500000);
    dispatch_resume(q);
    sleep(1);
    flush(s);
    pthread_mutex_lock(&lock);
    printf("it hears %s, then that it's to look for itself: %d, and the rest: %d\n", hp->e[0].path,
           hp->e[1].flags == (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped), hp->count > 1000 && hp->count < 32768);
    hp->count = 0;
    pthread_mutex_unlock(&lock);
    end(s);

    printf("-- over a restart\n");
    uint64_t then = FSEventsGetCurrentEventId();
    CFUUIDRef uuid = FSEventsCopyUUIDForDevice(st.st_dev), again;
    s = listen_to(hp, "", kFSEventStreamEventIdSinceNow, 0, FILES);
    happens(FSE_CREATE_FILE, 0, "before", REG, NULL);
    flush(s);
    uint64_t second = FSEventsGetCurrentEventId();
    stop_daemon(SIGTERM);
    happens(FSE_CREATE_FILE, 0, "meanwhile", REG, NULL);
    start_daemon();
    again = FSEventsCopyUUIDForDevice(st.st_dev);
    printf("the same history: %d, the numbers go on: %d\n", uuid && again && CFEqual(uuid, again), FSEventsGetCurrentEventId() >= second && FSEventsGetCurrentEventId() < second + 1000);
    since("since before it", then, FILES);
    since("since the last", second, FILES);
    since("in folders", then, 0);
    sleep(1);
    happens(FSE_CREATE_FILE, 0, "after", REG, NULL);
    sleep(1);
    flush(s);
    tell("a stream that was there all the time", hp);
    uint64_t third = FSEventsGetCurrentEventId();
    stop_daemon(SIGKILL);
    start_daemon();
    CFUUIDRef later = FSEventsCopyUUIDForDevice(st.st_dev);
    printf("killed: the same history: %d, the numbers rise: %d\n", later && CFEqual(uuid, later), FSEventsGetCurrentEventId() > third);
    since("since before that", then, FILES);
    sleep(1);
    tell("and the old stream", hp);
    end(s);

    printf("-- numbers\n");
    since("one that never was", FSEventsGetCurrentEventId() + 1000000, FILES);
    then = FSEventsGetCurrentEventId();
    happens(FSE_CREATE_FILE, 0, "one", REG, NULL);
    usleep(200000);
    second = FSEventsGetCurrentEventId();
    happens(FSE_CREATE_FILE, 0, "two", REG, NULL);
    usleep(200000);
    since("two", then, FILES);
    printf("forgotten up to the first: %d", FSEventsPurgeEventsForDeviceUpToEventId(st.st_dev, second));
    printf(", up to one that isn't: %d\n", FSEventsPurgeEventsForDeviceUpToEventId(st.st_dev, second + 1000000));
    since("since before that", then, FILES);
    since("since the first", second, FILES);
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    uint64_t was = FSEventsGetLastEventIdForDeviceBeforeTime(st.st_dev, now + 5);
    printf("the last by now: %d, a year ago: %llu, of no volume: %llu\n", was >= second && was <= FSEventsGetCurrentEventId(), FSEventsGetLastEventIdForDeviceBeforeTime(st.st_dev, now - 31536000),
           FSEventsGetLastEventIdForDeviceBeforeTime(0x7ffffff, now));
    return 0;
}
