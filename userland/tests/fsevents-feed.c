/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-fsevents-feed FOLDER PIPE: for tests of finch-fseventsd on macOS, where only root may read /dev/fsevents. It has
 * macOS's FSEvents say where in a (temporary) folder something happens, looks what that was by comparing the files with
 * how they were, and writes it as the kernel's records, each after its length (fseventsd --source). Its own process is
 * the only one that it can name, so whose doing something is isn't tested by it.
 */
#include <CoreServices/CoreServices.h>
#include <errno.h>
#include <fcntl.h>
#include <fts.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/fsevents.h>
#include <sys/stat.h>
#include <sys/xattr.h>
#include <unistd.h>

struct item {
    struct item *next;
    struct stat st;
    long attributes; /* what they are, summed */
    char path[];
};
static struct item *items;
static int out;

static struct item **
find(const char *path)
{
    struct item **p = &items;
    while (*p && strcmp((*p)->path, path))
        p = &(*p)->next;
    return p;
}

static long
attributes_of(const char *path)
{
    char names[4096], value[4096];
    long sum = 0;
    ssize_t n = listxattr(path, names, sizeof names, XATTR_NOFOLLOW);
    for (char *a = names; n > 0 && a < names + n; a += strlen(a) + 1) {
        if (!strcmp(a, "com.apple.provenance"))
            continue;
        ssize_t k = getxattr(path, a, value, sizeof value, 0, XATTR_NOFOLLOW);
        for (char *c = a; *c; c++)
            sum = sum * 31 + *c;
        for (ssize_t i = 0; i < k; i++)
            sum = sum * 31 + value[i];
        sum++;
    }
    return sum;
}

static void
remember(const char *path, const struct stat *st)
{
    struct item **p = find(path), *i = *p;
    if (!st) {
        if (i) {
            *p = i->next;
            free(i);
        }
        return;
    }
    if (!i) {
        i = calloc(1, sizeof *i + strlen(path) + 1);
        strcpy(i->path, path);
        i->next = items;
        items = i;
    }
    i->st = *st;
    i->attributes = attributes_of(path);
}

static void
argument(char **p, uint16_t kind, const void *data, uint16_t n)
{
    memcpy(*p, &kind, 2);
    memcpy(*p + 2, &n, 2);
    memcpy(*p + 4, data, n);
    *p += 4 + n;
}

static void
record(int32_t type, const char *path, const struct stat *st, const char *second, const struct stat *second_st)
{
    char buffer[8192], *p = buffer + 4;
    int32_t pid = 0;
    memcpy(p, &type, 4);
    memcpy(p + 4, &pid, 4);
    p += 8;
    for (int i = 0; i < 2; i++) {
        const char *s = i ? second : path;
        const struct stat *t = i ? second_st : st;
        if (!s)
            continue;
        argument(&p, FSE_ARG_STRING, s, (uint16_t)(strlen(s) + 1));
        if (t) {
            struct { uint64_t ino; int32_t dev, mode; uint32_t uid, docid; } a = {t->st_ino, t->st_dev, t->st_mode, t->st_uid, 0};
            if (S_ISREG(t->st_mode) && t->st_nlink > 1)
                a.mode |= (int32_t)FSE_MODE_HLINK;
            argument(&p, FSE_ARG_FINFO, &a, sizeof a);
        }
    }
    uint64_t now = 0;
    argument(&p, FSE_ARG_INT64, &now, 8);
    uint16_t done = FSE_ARG_DONE;
    memcpy(p, &done, 2);
    p += 2;
    uint32_t n = (uint32_t)(p - buffer - 4);
    memcpy(buffer, &n, 4);
    write(out, buffer, n + 4);
}

static const char *cloned; /* of the part that is looked at: what was cloned */
static char passing[PATH_MAX]; /* where something was made and renamed from, which is gone by now */

static void
look(const char *path, FSEventStreamEventFlags f)
{
    struct stat st, was;
    static struct stat unknown;
    bool there = lstat(path, &st) == 0;
    struct item *i = *find(path);
    bool before = i != NULL;
    if (before)
        was = i->st;
    if (before && there && was.st_ino == st.st_ino) {
        if (was.st_mode != st.st_mode || was.st_uid != st.st_uid || was.st_gid != st.st_gid)
            record(FSE_CHOWN, path, &st, NULL, NULL);
        if (was.st_flags != st.st_flags)
            record(FSE_STAT_CHANGED, path, &st, NULL, NULL);
        if (i->attributes != attributes_of(path))
            record(FSE_XATTR_MODIFIED, path, &st, NULL, NULL);
        if (!S_ISDIR(st.st_mode) && (was.st_size != st.st_size || memcmp(&was.st_mtimespec, &st.st_mtimespec, sizeof st.st_mtimespec)))
            record(was.st_size == st.st_size ? FSE_STAT_CHANGED : FSE_CONTENT_MODIFIED, path, &st, NULL, NULL); /* (as well as can be known) */
        if (S_ISDIR(st.st_mode) && was.st_mode == st.st_mode && f & kFSEventStreamEventFlagItemInodeMetaMod)
            record(FSE_STAT_CHANGED, path, &st, NULL, NULL);
    } else if (there) {
        /* it came from another place, or is new */
        struct item *from = NULL;
        struct stat now;
        for (struct item *o = items; o; o = o->next)
            if (o->st.st_ino == st.st_ino && strcmp(o->path, path) && (lstat(o->path, &now) || now.st_ino != st.st_ino))
                from = o;
        if (from) {
            char old[PATH_MAX];
            strlcpy(old, from->path, sizeof old);
            if (before && lstat(old, &now) == 0 && now.st_ino == was.st_ino) {
                record(FSE_EXCHANGE, path, &st, old, &now);
                remember(old, &now);
            } else {
                record(FSE_RENAME, old, &st, path, before ? &was : NULL);
                size_t n = strlen(old);
                for (struct item *o = items, *next; o; o = next) { /* with all that is in it */
                    next = o->next;
                    if (!strncmp(o->path, old, n) && (!o->path[n] || o->path[n] == '/')) {
                        char new[PATH_MAX], gone[PATH_MAX];
                        struct stat s = o->st;
                        strlcpy(gone, o->path, sizeof gone);
                        snprintf(new, sizeof new, "%s%s", path, o->path + n);
                        remember(gone, NULL);
                        remember(new, &s);
                        next = items;
                    }
                }
            }
        } else if (f & kFSEventStreamEventFlagItemCloned && cloned && *find(cloned)) {
            struct stat first = (*find(cloned))->st;
            record(FSE_CLONE, cloned, &first, path, &st);
        } else {
            record(S_ISDIR(st.st_mode) ? FSE_CREATE_DIR : FSE_CREATE_FILE, path, &st, NULL, NULL);
            if (S_ISREG(st.st_mode) && st.st_size && st.st_nlink == 1)
                record(FSE_CONTENT_MODIFIED, path, &st, NULL, NULL);
        }
    } else if (before) {
        struct item *to = NULL; /* its new place is told of too, unless that's elsewhere */
        struct stat now;
        for (struct item *o = items; o && !to; o = o->next)
            to = o->st.st_ino == was.st_ino && strcmp(o->path, path) && !lstat(o->path, &now) && now.st_ino == was.st_ino && was.st_nlink == 1 ? o : NULL;
        if (f & kFSEventStreamEventFlagItemRenamed && !(f & kFSEventStreamEventFlagItemRemoved)) {
            errno = 0;
            return; /* (looked at again when all of this part have been) */
        }
        if (!to)
            record(FSE_DELETE, path, &was, NULL, NULL);
    } else if ((f & (kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemRemoved)) ==
               (kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRenamed)) {
        strlcpy(passing, path, sizeof passing);
    } else if (f & kFSEventStreamEventFlagItemRemoved && f & (kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRenamed)) {
        was = unknown;
        was.st_dev = items->st.st_dev;
        was.st_uid = getuid();
        was.st_nlink = 1;
        was.st_mode = f & kFSEventStreamEventFlagItemIsDir ? S_IFDIR | 0755 : f & kFSEventStreamEventFlagItemIsSymlink ? S_IFLNK | 0755 : S_IFREG | 0644;
        record(f & kFSEventStreamEventFlagItemIsDir ? FSE_CREATE_DIR : FSE_CREATE_FILE, *passing ? passing : path, &was, NULL, NULL);
        if (*passing)
            record(FSE_RENAME, passing, &was, path, NULL);
        *passing = 0;
        record(FSE_DELETE, path, &was, NULL, NULL);
    }
    remember(path, there ? &st : NULL);
}

static void
called(ConstFSEventStreamRef s, void *info, size_t n, void *paths, const FSEventStreamEventFlags f[], const FSEventStreamEventId ids[])
{
    cloned = NULL;
    for (size_t i = 0; i < n; i++)
        if (f[i] & kFSEventStreamEventFlagItemCloned && *find(((char **)paths)[i]))
            cloned = ((char **)paths)[i];
    for (size_t i = 0; i < n; i++)
        look(((char **)paths)[i], f[i]);
    /* one renamed to a place that isn't watched */
    struct stat st;
    for (size_t i = 0; i < n; i++) {
        struct item *it = *find(((char **)paths)[i]);
        if (it && lstat(it->path, &st)) {
            struct stat was = it->st;
            record(FSE_RENAME, it->path, &was, "/private/elsewhere", NULL);
            remember(((char **)paths)[i], NULL);
        }
    }
}

int
main(int argc, char **argv)
{
    if (argc != 3 || (out = open(argv[2], O_WRONLY)) < 0)
        return 1;
    char folder[PATH_MAX], *roots[] = {folder, NULL};
    if (!realpath(argv[1], folder))
        return 1;
    CFStringRef path = CFStringCreateWithFileSystemRepresentation(NULL, folder);
    CFArrayRef paths = CFArrayCreate(NULL, (const void **)&path, 1, &kCFTypeArrayCallBacks);
    FTS *t = fts_open(roots, FTS_PHYSICAL | FTS_NOCHDIR, NULL);
    for (FTSENT *e; (e = fts_read(t));)
        if (e->fts_info != FTS_DP && e->fts_info != FTS_NS)
            remember(e->fts_path, e->fts_statp);
    fts_close(t);
    FSEventStreamRef s = FSEventStreamCreate(NULL, called, NULL, paths, kFSEventStreamEventIdSinceNow, 0, kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer);
    FSEventStreamSetDispatchQueue(s, dispatch_get_main_queue());
    if (!FSEventStreamStart(s))
        return 1;
    printf("ready\n");
    fflush(stdout);
    dispatch_main();
}
