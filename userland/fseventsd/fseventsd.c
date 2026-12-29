/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-fseventsd: tells processes what changes in the file system (FSEvents). The kernel gives root everything that
 * happens on every volume through /dev/fsevents (xnu, bsd/vfs/vfs_fsevents.c); this gives each stream what is under its
 * paths, joined by path, no more often than its latency, and only what its user could have seen by listing folders.
 *
 *   finch-fseventsd [--service NAME] [--source FILE] [--state FOLDER]
 *
 * Events have numbers that only rise, over restarts too, and are kept in chunks (STATE/<volume>/<last number>), so
 * that a stream can ask for what happened since a number. Where that can't be known, because it's too old, or the
 * system went down without a word, or the kernel dropped events, the stream is told to look through everything
 * (MustScanSubDirs). History is kept only for the volumes that this system always has: another could have changed the rest.
 *
 * All state is on one queue. A thread reads the kernel, another takes requests.
 */
#include <bsm/libbsm.h>
#include <CoreServices/CoreServices.h>
#include <dirent.h>
#include <dispatch/dispatch.h>
#include <errno.h>
#include <fcntl.h>
#include <mach/mach.h>
#include <pthread.h>
#include <sandbox.h>
#include <servers/bootstrap.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/attr.h>
#include <sys/event.h>
#include <sys/fsevents.h>
#include <sys/ioctl.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <syslog.h>
#include <time.h>
#include <unistd.h>
#include <uuid/uuid.h>
#include <xpc/xpc.h>

#include "fseventsd.h"

int xpc_pipe_receive(mach_port_t port, xpc_object_t *message);
int xpc_pipe_routine_reply(xpc_object_t reply);
void xpc_dictionary_get_audit_token(xpc_object_t dictionary, audit_token_t *token);
mach_port_t xpc_dictionary_copy_mach_send(xpc_object_t dictionary, const char *key);
/* (as in sandbox/private.h, which the SDK for building on macOS doesn't have) */
enum { SANDBOX_FILTER_NONE = 0, SANDBOX_FILTER_PATH = 1, SANDBOX_CHECK_NO_REPORT = 0x40000000 };
int sandbox_check_by_audit_token(audit_token_t token, const char *operation, int type, ...);

enum {
    MOST_WAITING = 32768,        /* events of a stream that isn't listening */
    CHUNK_EVENTS = 8192,         /* before a chunk is written */
    CHUNK_SECONDS = 30,
    MOST_KEPT = 48 << 20,        /* bytes of a volume's history */
    MESSAGE = 512 << 10,         /* bytes of events in one message */
};
#define JUMP (1ULL << 20) /* over the numbers that a system that went down may have given */

static dispatch_queue_t queue;
static const char *state = "/private/var/db/fseventsd";
static uint64_t last_id;
static bool testing;

#pragma mark - Events, joined by path

struct event {
    struct event *next, *previous, *other;
    uint64_t id, file;
    uint32_t flags, docid, hash;
    uid_t uid;
    pid_t pid;
    bool apart; /* about the root itself: not joined with what happened to the file */
    uint32_t length;
    char path[];
};

struct list {
    struct event *first, *last, **table;
    size_t count, size;
};

static uint32_t
hash_of(const char *s, size_t n)
{
    uint32_t h = 2166136261u;
    for (size_t i = 0; i < n; i++)
        h = (h ^ (unsigned char)s[i]) * 16777619u;
    return h;
}

static void
clear(struct list *l)
{
    for (struct event *e = l->first, *n; e; e = n) {
        n = e->next;
        free(e);
    }
    free(l->table);
    *l = (struct list){0};
}

static void
unlink_event(struct list *l, struct event *e)
{
    *(e->previous ? &e->previous->next : &l->first) = e->next;
    *(e->next ? &e->next->previous : &l->last) = e->previous;
    e->next = e->previous = NULL;
}

static void
append(struct list *l, struct event *e)
{
    e->previous = l->last;
    *(l->last ? &l->last->next : &l->first) = e;
    l->last = e;
}

static struct event *
add(struct list *l, const char *path, size_t n, uint32_t flags, uint64_t id, bool apart)
{
    uint32_t h = hash_of(path, n);
    if (l->count >= l->size) {
        size_t size = l->size ? l->size * 4 : 64;
        struct event **t = calloc(size, sizeof *t);
        for (struct event *e = l->first; e; e = e->next) {
            e->other = t[e->hash % size];
            t[e->hash % size] = e;
        }
        free(l->table);
        l->table = t;
        l->size = size;
    }
    struct event *e;
    for (e = l->table[h % l->size]; e; e = e->other)
        if (e->hash == h && e->length == n && e->apart == apart && !memcmp(e->path, path, n))
            break;
    if (e) {
        unlink_event(l, e); /* (in order of their last change) */
    } else {
        e = calloc(1, sizeof *e + n + 1);
        memcpy(e->path, path, n);
        e->length = (uint32_t)n;
        e->hash = h;
        e->apart = apart;
        e->other = l->table[h % l->size];
        l->table[h % l->size] = e;
        l->count++;
    }
    append(l, e);
    e->flags |= flags;
    e->id = id;
    return e;
}

#pragma mark - Volumes and their history

struct volume {
    struct volume *next;
    dev_t dev;
    char mount[MAXPATHLEN];
    uuid_t uuid;          /* of the history: another when it starts anew */
    bool kept, seen;
    uint64_t from;        /* all that came after this number is known */
    char folder[PATH_MAX];
    struct list chunk;
    uint64_t chunk_from;
    time_t since;         /* when the chunk was begun; 0: it's empty */
};

struct mark { uint64_t id; int64_t time; }; /* the last number at a time */

static struct volume *volumes;
static struct mark *marks;
static size_t mark_count;

/* A file of history: this, and events each as a struct fsd_event with its uid in `pad`. */
struct chunk_head { char magic[8] __attribute__((nonstring)); uint64_t from, last; int64_t begun, ended; };
#define MAGIC "FinchFS1"

static void
mark_now(void)
{
    if (mark_count % 256 == 0)
        marks = realloc(marks, (mark_count + 256) * sizeof *marks);
    marks[mark_count++] = (struct mark){last_id, time(NULL)};
}

static bool
write_whole(const char *path, const void *data, size_t n)
{
    char part[PATH_MAX];
    snprintf(part, sizeof part, "%s.new", path);
    int fd = open(part, O_CREAT | O_TRUNC | O_WRONLY | O_NOFOLLOW, 0600);
    if (fd < 0)
        return false;
    bool ok = write(fd, data, n) == (ssize_t)n && fsync(fd) == 0;
    close(fd);
    return ok && rename(part, path) == 0;
}

/* STATE/state: the last number, and whether that's all there was ("done") or the system is running. */
static void
save_state(bool done)
{
    char path[PATH_MAX], text[64];
    snprintf(path, sizeof path, "%s/state", state);
    int n = snprintf(text, sizeof text, "%llu %s\n", last_id, done ? "done" : "running");
    if (!write_whole(path, text, (size_t)n))
        syslog(LOG_ERR, "can't write %s: %m", path);
}

static int
by_name(const void *a, const void *b)
{
    return strcmp(*(char *const *)a, *(char *const *)b);
}

/* The files of a volume's history, oldest first; the array is NULL-terminated and one allocation per name. */
static char **
chunks(struct volume *v)
{
    char **names = calloc(1, sizeof *names);
    size_t n = 0;
    DIR *d = v->kept ? opendir(v->folder) : NULL;
    for (struct dirent *e; d && (e = readdir(d));)
        if (strlen(e->d_name) == 16 && strspn(e->d_name, "0123456789abcdef") == 16) {
            names = realloc(names, (n + 2) * sizeof *names);
            names[n++] = strdup(e->d_name);
            names[n] = NULL;
        }
    if (d)
        closedir(d);
    qsort(names, n, sizeof *names, by_name);
    return names;
}

static void
free_names(char **names)
{
    for (size_t i = 0; names[i]; i++)
        free(names[i]);
    free(names);
}

/* STATE/<volume>/history: its number as a UUID, and the event after which it's whole. */
static void
save_history(struct volume *v)
{
    char path[PATH_MAX], text[80];
    uuid_string_t u;
    uuid_unparse(v->uuid, u);
    snprintf(path, sizeof path, "%s/history", v->folder);
    int n = snprintf(text, sizeof text, "%s %llu\n", u, v->from);
    if (v->kept && !write_whole(path, text, (size_t)n))
        syslog(LOG_ERR, "can't write %s: %m", path);
}

static void
forget_until(struct volume *v, uint64_t id)
{
    char **names = chunks(v), path[PATH_MAX];
    for (size_t i = 0; names[i]; i++)
        if (strtoull(names[i], NULL, 16) <= id) {
            snprintf(path, sizeof path, "%s/%s", v->folder, names[i]);
            unlink(path);
        }
    free_names(names);
    if (id > v->from) {
        v->from = id;
        save_history(v);
    }
}

static void
write_chunk(struct volume *v)
{
    if (!v->chunk.count)
        return;
    if (!v->kept) { /* it stays in memory, as much as there may be of it */
        if (v->chunk.count >= CHUNK_EVENTS * 4) {
            v->from = v->chunk.last->id;
            clear(&v->chunk);
        }
        return;
    }
    size_t size = sizeof(struct chunk_head);
    for (struct event *e = v->chunk.first; e; e = e->next)
        size += sizeof(struct fsd_event) + ((e->length + 8) & ~7u);
    char *data = calloc(1, size), *p = data + sizeof(struct chunk_head);
    struct chunk_head h = {MAGIC, v->chunk_from, v->chunk.last->id, v->since, time(NULL)};
    memcpy(data, &h, sizeof h);
    for (struct event *e = v->chunk.first; e; e = e->next) {
        struct fsd_event r = {e->id, e->file, e->flags, e->docid, (e->length + 8) & ~7u, e->uid};
        memcpy(p, &r, sizeof r);
        memcpy(p + sizeof r, e->path, e->length);
        p += sizeof r + r.length;
    }
    char path[PATH_MAX];
    snprintf(path, sizeof path, "%s/%016llx", v->folder, h.last);
    if (!write_whole(path, data, size)) {
        syslog(LOG_ERR, "can't keep events in %s: %m", path);
        v->from = h.last; /* (what isn't kept isn't known) */
    }
    free(data);
    clear(&v->chunk);
    v->since = 0;

    /* the oldest go when there's too much */
    char **names = chunks(v);
    size_t n = 0;
    off_t all = 0;
    struct stat st;
    while (names[n])
        n++;
    while (n-- > 0) {
        snprintf(path, sizeof path, "%s/%s", v->folder, names[n]);
        all += stat(path, &st) ? 0 : st.st_size;
        if (all > MOST_KEPT) {
            forget_until(v, strtoull(names[n], NULL, 16));
            break;
        }
    }
    free_names(names);
}

static void
write_all(bool done)
{
    for (struct volume *v = volumes; v; v = v->next)
        write_chunk(v);
    mark_now();
    save_state(done);
}

/* Reads a volume's history from the disk, or begins one. */
static void
open_history(struct volume *v, const uuid_t disk, bool whole)
{
    uuid_string_t u;
    uuid_unparse(disk, u);
    snprintf(v->folder, sizeof v->folder, "%s/%s", state, u);
    mkdir(v->folder, 0700);
    char path[PATH_MAX], text[80] = "", id[40] = "";
    snprintf(path, sizeof path, "%s/history", v->folder);
    int fd = open(path, O_RDONLY | O_NOFOLLOW);
    ssize_t n = fd >= 0 ? read(fd, text, sizeof text - 1) : 0;
    if (fd >= 0)
        close(fd);
    unsigned long long from = 0;
    if (n > 0 && sscanf(text, "%36s %llu", id, &from) == 2 && uuid_parse(id, v->uuid) == 0) {
        v->from = from;
        if (from > last_id) /* (the state was lost) */
            last_id = from;
        if (!whole)
            forget_until(v, last_id);
        return;
    }
    uuid_generate(v->uuid);
    v->from = last_id;
    save_history(v);
}

static bool
same_volume(const char *path, dev_t dev)
{
    struct stat st;
    return stat(path, &st) == 0 && st.st_dev == dev;
}

static bool
uuid_of_disk(const char *mount, uuid_t out)
{
    struct attrlist a = {.bitmapcount = ATTR_BIT_MAP_COUNT, .volattr = ATTR_VOL_INFO | ATTR_VOL_UUID};
    struct { uint32_t length; uuid_t uuid; } __attribute__((packed)) r = {0};
    if (getattrlist(mount, &a, &r, sizeof r, 0) || r.length < sizeof r)
        return false;
    memcpy(out, r.uuid, sizeof(uuid_t));
    return !uuid_is_null(out);
}

static void mounted(const char *path, bool comes);

static void
look_at_volumes(bool first, bool whole)
{
    struct statfs *m;
    int n = getmntinfo_r_np(&m, MNT_NOWAIT);
    for (struct volume *v = volumes; v; v = v->next)
        v->seen = false;
    for (int i = 0; i < n; i++) {
        if (!strcmp(m[i].f_fstypename, "devfs") || !strcmp(m[i].f_fstypename, "autofs"))
            continue;
        struct volume *v;
        dev_t dev = m[i].f_fsid.val[0];
        for (v = volumes; v && !(v->dev == dev && !strcmp(v->mount, m[i].f_mntonname)); v = v->next)
            ;
        if (!v) {
            v = calloc(1, sizeof *v);
            v->dev = dev;
            strlcpy(v->mount, m[i].f_mntonname, sizeof v->mount);
            v->next = volumes;
            volumes = v;
            uuid_t disk = {0};
            /* (the system's own volume, and the one that this state is on, have no other system to change them; the
               state goes with the latter, so that one needs no number of its own) */
            v->kept = first && ((uuid_of_disk(v->mount, disk) && same_volume("/", dev)) || same_volume(state, dev));
            if (v->kept) {
                open_history(v, disk, whole);
            } else {
                uuid_generate(v->uuid);
                v->from = last_id;
            }
            if (!first)
                mounted(v->mount, true);
        }
        v->seen = true;
    }
    if (n > 0)
        free(m);
    for (struct volume **p = &volumes; n > 0 && *p;) {
        struct volume *v = *p;
        if (v->seen) {
            p = &v->next;
            continue;
        }
        *p = v->next;
        mounted(v->mount, false);
        clear(&v->chunk);
        free(v);
    }
}

static struct volume *
volume_of(dev_t dev)
{
    for (int again = 0; again < 2; again++) {
        for (struct volume *v = volumes; v; v = v->next)
            if (v->dev == dev)
                return v;
        if (!again)
            look_at_volumes(false, false);
    }
    return NULL;
}

#pragma mark - Streams

struct root {
    char *path, *given;
    size_t length; /* 0 for "/" */
};

struct stream {
    struct stream *next;
    uint64_t number;
    pid_t pid;
    uid_t uid;
    gid_t gid;
    audit_token_t who;
    bool boxed; /* it has a sandbox */
    mach_port_t port;
    dispatch_source_t death, timer;
    struct root *roots;
    size_t root_count;
    char **except;
    size_t except_count;
    dev_t device;
    uint32_t flags;
    double latency, sent; /* when it was last told, by the monotonic clock */
    struct list waiting;
    uint64_t history_done; /* the number to say so with; 0: nothing to say */
    uint64_t messages;
    bool busy;   /* the client hasn't taken in the last message */
    bool ready;  /* there's something new since */
    bool now;    /* without waiting for the latency */
};

static struct stream *streams;
static uint64_t stream_number;

static double
seconds(void)
{
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9;
}

/* Who could list which folder: asked of the file system as that user, and remembered for a while. What was known
   of a folder that has gone since is still right for what was in it. */
struct answer {
    uid_t uid;
    pid_t boxed; /* only this one, for its sandbox; 0: anyone of the user's */
    bool may, used;
    double when;
    char *folder;
};
static struct answer answers[1024];

enum { MAY, MAY_NOT, GONE };

static void
forget_answers(void) /* a folder's owner, permissions or name changed */
{
    for (size_t i = 0; i < sizeof answers / sizeof *answers; i++)
        answers[i].when = 0;
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations" /* (a thread as the user: what the check is about) */
static int
may_list(struct stream *s, const char *folder)
{
    uid_t uid = s->uid;
    pid_t boxed = s->boxed ? s->pid : 0;
    if (uid == 0 && !boxed)
        return MAY;
    struct answer *a = &answers[(hash_of(folder, strlen(folder)) ^ uid * 31 ^ (uint32_t)boxed * 131) % (sizeof answers / sizeof *answers)];
    bool same = a->used && a->uid == uid && a->boxed == boxed && !strcmp(a->folder, folder);
    double now = seconds();
    if (same && a->when && now - a->when < 2)
        return a->may ? MAY : MAY_NOT;
    bool other = geteuid() == 0 && uid != 0;
    if (other && pthread_setugid_np(uid, s->gid) != 0)
        return MAY_NOT;
    int e = faccessat(AT_FDCWD, folder, R_OK, AT_EACCESS) ? errno : 0;
    if (other && pthread_setugid_np(KAUTH_UID_NONE, KAUTH_GID_NONE) != 0) {
        syslog(LOG_CRIT, "can't be root again: %m");
        abort();
    }
    if (e == ENOENT || e == ENOTDIR)
        return same ? (a->may ? MAY : MAY_NOT) : GONE;
    if (!same) {
        free(a->folder);
        a->folder = strdup(folder);
        a->uid = uid;
        a->boxed = boxed;
        a->used = true;
    }
    a->may = e == 0 && (!boxed || sandbox_check_by_audit_token(s->who, "file-read-data", SANDBOX_FILTER_PATH | SANDBOX_CHECK_NO_REPORT, folder) == 0);
    a->when = now;
    return a->may ? MAY : MAY_NOT;
}
#pragma clang diagnostic pop

static size_t
parent(const char *path, size_t n) /* its length; 0 for "/" */
{
    while (n && path[n - 1] != '/')
        n--;
    return n ? n - 1 : 0;
}

/* Whether a stream's user may know that there is this path; if that can't be known any more, `n` is cut to the nearest
   folder that is there, which the user is to look through. */
static int
may_know(struct stream *s, struct root *r, const char *path, size_t *n, uid_t owner)
{
    char folder[MAXPATHLEN];
    if (*n <= r->length || (s->uid == 0 && !s->boxed))
        return MAY;
    size_t up = parent(path, *n);
    snprintf(folder, sizeof folder, "%.*s", up ? (int)up : 1, path);
    int may = may_list(s, folder);
    if (may != GONE || owner == s->uid)
        return may == MAY_NOT ? MAY_NOT : MAY;
    while (up > r->length) {
        size_t above = parent(path, up);
        snprintf(folder, sizeof folder, "%.*s", above ? (int)above : 1, path);
        int m = may_list(s, folder);
        if (m == MAY_NOT)
            return MAY_NOT;
        if (m == MAY) {
            *n = above > r->length ? above : r->length;
            return GONE;
        }
        up = above;
    }
    *n = r->length;
    return GONE;
}

static bool
is_under(const char *path, size_t n, const char *top, size_t length)
{
    return n >= length && !memcmp(path, top, length) && (n == length || path[length] == '/');
}

static struct event *
tell(struct stream *s, const char *path, size_t n, uint32_t flags, uint64_t id, bool apart)
{
    if (s->waiting.count >= MOST_WAITING) { /* (the rest is less than looking for oneself) */
        clear(&s->waiting);
        for (size_t i = 0; i < s->root_count; i++)
            tell(s, s->roots[i].length ? s->roots[i].path : "/", s->roots[i].length ?: 1,
                 kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped, id, false);
    }
    s->ready = true;
    return add(&s->waiting, n ? path : "/", n ?: 1, flags, id, apart);
}

struct change {
    const char *path;
    size_t length;
    uint32_t flags, docid;
    uint64_t id, file;
    dev_t dev;
    uid_t uid;
    pid_t pid;
};

/* A folder is told of with a slash at its end. */
static struct event *
tell_folder(struct stream *s, const char *path, size_t n, uint32_t flags, uint64_t id)
{
    char folder[MAXPATHLEN + 1];
    int k = snprintf(folder, sizeof folder, "%.*s/", (int)n, path);
    return tell(s, folder, (size_t)k, flags, id, false);
}

static void
offer(struct stream *s, const struct change *c)
{
    enum { SCAN = kFSEventStreamEventFlagMustScanSubDirs };
    if (s->flags & kFSEventStreamCreateFlagWatchRoot &&
        c->flags & (kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemCreated))
        for (size_t i = 0; i < s->root_count; i++)
            if (is_under(s->roots[i].path, s->roots[i].length, c->path, c->length))
                tell(s, s->roots[i].given, strlen(s->roots[i].given), kFSEventStreamEventFlagRootChanged, 0, true);
    if (s->device && c->dev && s->device != c->dev)
        return;
    if (s->flags & kFSEventStreamCreateFlagIgnoreSelf && c->pid == s->pid)
        return;
    for (size_t i = 0; i < s->except_count; i++)
        if (is_under(c->path, c->length, s->except[i], strlen(s->except[i])))
            return;
    for (size_t i = 0; i < s->root_count; i++) {
        struct root *r = &s->roots[i];
        size_t n = c->length;
        if (!is_under(c->path, n, r->path, r->length)) {
            /* what must be looked through may be above what is watched */
            if (c->flags & SCAN && is_under(r->path, r->length, c->path, n))
                tell_folder(s, r->path, r->length, c->flags, c->id);
            continue;
        }
        int may = may_know(s, r, c->path, &n, c->uid);
        if (may == MAY_NOT)
            return;
        if (may == GONE) {
            tell_folder(s, c->path, n, SCAN, c->id);
            return;
        }
        if (c->flags & SCAN) {
            tell_folder(s, c->path, n, c->flags, c->id);
            return;
        }
        if (s->flags & kFSEventStreamCreateFlagFileEvents || c->flags & (kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount)) {
            struct event *e = tell(s, c->path, n, c->flags, c->id, false);
            e->file = c->file;
            e->docid = c->docid;
            if (s->flags & kFSEventStreamCreateFlagMarkSelf && c->pid == s->pid)
                e->flags |= kFSEventStreamEventFlagOwnEvent;
            return;
        }
        /* the folder it's in, if that may be known; what happens to the root itself happens in a folder that isn't watched */
        if (n == r->length)
            return;
        n = parent(c->path, n);
        may = may_know(s, r, c->path, &n, c->uid);
        if (may != MAY_NOT)
            tell_folder(s, c->path, n, may == GONE ? SCAN : 0, c->id);
        return;
    }
}

#pragma mark Sending

struct bytes { char *data; size_t n, size; };

/* What is waiting, packed; to be freed. */
static struct bytes
pack(struct stream *s, bool all)
{
    struct bytes out = {0};
    while (s->waiting.first && (all || out.n < MESSAGE)) {
        struct event *e = s->waiting.first;
        struct fsd_event r = {e->id, e->file, e->flags, e->docid, (e->length + 8) & ~7u, 0};
        if (out.n + sizeof r + r.length > out.size)
            out.data = realloc(out.data, out.size = out.size * 2 + sizeof r + r.length + 4096);
        memcpy(out.data + out.n, &r, sizeof r);
        memset(out.data + out.n + sizeof r, 0, r.length);
        memcpy(out.data + out.n + sizeof r, e->path, e->length);
        out.n += sizeof r + r.length;
        struct event **p = &s->waiting.table[e->hash % s->waiting.size];
        while (*p != e)
            p = &(*p)->other;
        *p = e->other;
        unlink_event(&s->waiting, e);
        s->waiting.count--;
        free(e);
    }
    if (!s->waiting.first && s->history_done) {
        const char *given = s->roots[0].given;
        size_t length = strlen(given);
        struct fsd_event r = {s->history_done, 0, kFSEventStreamEventFlagHistoryDone, 0, (length + 8) & ~7u, 0};
        out.data = realloc(out.data, out.n + sizeof r + r.length);
        memcpy(out.data + out.n, &r, sizeof r);
        memset(out.data + out.n + sizeof r, 0, r.length);
        memcpy(out.data + out.n + sizeof r, given, length);
        out.n += sizeof r + r.length;
        s->history_done = 0;
    }
    return out;
}

static void
drop(struct stream *s)
{
    for (struct stream **p = &streams; *p; p = &(*p)->next)
        if (*p == s) {
            *p = s->next;
            break;
        }
    dispatch_source_cancel(s->death);
    dispatch_release(s->death);
    if (s->timer) {
        dispatch_source_cancel(s->timer);
        dispatch_release(s->timer);
    }
    mach_port_deallocate(mach_task_self(), s->port);
    clear(&s->waiting);
    for (size_t i = 0; i < s->root_count; i++) {
        free(s->roots[i].path);
        free(s->roots[i].given);
    }
    for (size_t i = 0; i < s->except_count; i++)
        free(s->except[i]);
    free(s->roots);
    free(s->except);
    free(s);
}

static void
send_waiting(struct stream *s)
{
    if (s->busy || (!s->waiting.first && !s->history_done))
        return;
    double now = seconds(), due = s->sent + s->latency;
    if (!s->now && !s->history_done && now < due) {
        if (!s->timer) {
            s->timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
            dispatch_source_set_event_handler(s->timer, ^{
                dispatch_source_set_timer(s->timer, DISPATCH_TIME_FOREVER, DISPATCH_TIME_FOREVER, 0);
                send_waiting(s);
            });
            dispatch_source_set_timer(s->timer, DISPATCH_TIME_FOREVER, DISPATCH_TIME_FOREVER, 0);
            dispatch_resume(s->timer);
        }
        dispatch_source_set_timer(s->timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)((due - now) * 1e9)), DISPATCH_TIME_FOREVER,
                                  (uint64_t)(s->latency * 1e8));
        return;
    }
    struct bytes out = pack(s, false);
    struct fsd_message m = {
        .header = {.msgh_bits = MACH_MSGH_BITS_SET(MACH_MSG_TYPE_COPY_SEND, 0, 0, MACH_MSGH_BITS_COMPLEX), .msgh_size = sizeof m, .msgh_remote_port = s->port, .msgh_id = FSD_MESSAGE},
        .body = {1},
        .data = {.address = out.data, .size = (mach_msg_size_t)out.n, .copy = MACH_MSG_VIRTUAL_COPY, .type = MACH_MSG_OOL_DESCRIPTOR},
        .number = ++s->messages,
    };
    s->busy = true;
    s->sent = now;
    s->ready = false;
    s->now = s->now && s->waiting.first;
    /* (one that has died is heard of by its port; one whose port is full doesn't keep to this, and gets nothing more) */
    mach_msg(&m.header, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof m, 0, MACH_PORT_NULL, 0, MACH_PORT_NULL);
    free(out.data);
}

static void
send_all(void)
{
    for (struct stream *s = streams, *next; s; s = next) {
        next = s->next;
        if (s->ready)
            send_waiting(s);
    }
}

#pragma mark - What happens

static void
happened(struct change *c)
{
    c->id = ++last_id;
    struct volume *v = c->dev ? volume_of(c->dev) : NULL;
    if (v) {
        if (!v->since) {
            v->since = time(NULL);
            v->chunk_from = c->id - 1;
        }
        struct event *e = add(&v->chunk, c->path, c->length, c->flags, c->id, false);
        e->file = c->file;
        e->docid = c->docid;
        e->uid = c->uid;
        e->pid = c->pid;
        if (v->chunk.count >= (v->kept ? CHUNK_EVENTS : CHUNK_EVENTS * 4)) {
            write_chunk(v);
            mark_now();
            save_state(false);
        }
    }
    for (struct stream *s = streams; s; s = s->next)
        offer(s, c);
}

static void
mounted(const char *path, bool comes)
{
    struct change c = {.path = path, .length = strcmp(path, "/") ? strlen(path) : 0, .file = 0, .uid = (uid_t)-1, .pid = 0, .dev = 0,
                       .flags = comes ? kFSEventStreamEventFlagMount : kFSEventStreamEventFlagUnmount};
    happened(&c);
}

/* The kernel had more than it could keep. Nobody knows what it was. */
static void
dropped(void)
{
    for (struct volume *v = volumes; v; v = v->next) {
        write_chunk(v);
        clear(&v->chunk);
        v->since = 0;
    }
    struct change c = {.path = "/", .length = 0, .uid = (uid_t)-1,
                       .flags = kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagKernelDropped};
    happened(&c);
    for (struct volume *v = volumes; v; v = v->next)
        forget_until(v, last_id);
}

/* What the kernel says of one file (FSE_ARG_FINFO: an fse_info without its nlink). */
struct about { uint64_t file; int32_t dev; int32_t mode; uint32_t uid, docid; };

struct barrier; /* below */
static void passed(const char *path);

static size_t
real_length(const char *p, size_t n) /* without a 0 or a slash at the end; 0 for "/" */
{
    n = strnlen(p, n);
    while (n && p[n - 1] == '/')
        n--;
    return n;
}

static void
one(int type, int marks_of_kernel, pid_t pid, const char *path, size_t length, const struct about *a, bool second)
{
    static const uint32_t means[FSE_MAX_EVENTS] = {
        [FSE_CREATE_FILE] = kFSEventStreamEventFlagItemCreated,
        [FSE_CREATE_DIR] = kFSEventStreamEventFlagItemCreated,
        [FSE_DELETE] = kFSEventStreamEventFlagItemRemoved,
        [FSE_STAT_CHANGED] = kFSEventStreamEventFlagItemInodeMetaMod,
        [FSE_RENAME] = kFSEventStreamEventFlagItemRenamed,
        [FSE_CONTENT_MODIFIED] = kFSEventStreamEventFlagItemModified,
        [FSE_EXCHANGE] = kFSEventStreamEventFlagItemRenamed,
        [FSE_FINDER_INFO_CHANGED] = kFSEventStreamEventFlagItemFinderInfoMod,
        [FSE_CHOWN] = kFSEventStreamEventFlagItemChangeOwner,
        [FSE_XATTR_MODIFIED] = kFSEventStreamEventFlagItemXattrMod,
        [FSE_XATTR_REMOVED] = kFSEventStreamEventFlagItemXattrMod,
        [FSE_CLONE] = kFSEventStreamEventFlagItemCloned,
    };
    uint32_t f = means[type];
    if (type == FSE_CLONE && second)
        f |= kFSEventStreamEventFlagItemCreated;
    uint32_t mode = (uint32_t)a->mode;
    bool folder = S_ISDIR(mode);
    if (mode)
        f |= folder ? kFSEventStreamEventFlagItemIsDir : S_ISLNK(mode) ? kFSEventStreamEventFlagItemIsSymlink : kFSEventStreamEventFlagItemIsFile;
    if (mode & FSE_MODE_HLINK)
        f |= kFSEventStreamEventFlagItemIsHardlink;
    if (mode & FSE_MODE_LAST_HLINK)
        f |= kFSEventStreamEventFlagItemIsLastHardlink;
    struct change c = {.path = path, .length = real_length(path, length), .flags = f, .docid = a->docid, .file = a->file, .dev = a->dev, .uid = a->uid, .pid = pid};
    if (marks_of_kernel & FSE_CONTAINS_DROPPED_EVENTS || mode & (FSE_TRUNCATED_PATH | FSE_REMOTE_DIR_EVENT)) {
        /* something at or below it, which isn't said */
        if (!folder && !(marks_of_kernel & FSE_CONTAINS_DROPPED_EVENTS))
            c.length = parent(path, c.length);
        c.flags = kFSEventStreamEventFlagMustScanSubDirs | (mode & FSE_REMOTE_DIR_EVENT ? 0 : kFSEventStreamEventFlagKernelDropped);
    }
    if (folder && (type == FSE_CHOWN || type == FSE_RENAME || type == FSE_EXCHANGE || type == FSE_STAT_CHANGED || type == FSE_XATTR_MODIFIED || type == FSE_CREATE_DIR))
        forget_answers();
    happened(&c);
}

/* A buffer of the kernel's records: an int32 type and pid, then arguments, each a type, a length and its bytes. */
static void
take(const char *p, size_t n)
{
    const char *end = p + n;
    while (end - p >= 8) {
        int32_t type, pid;
        memcpy(&type, p, 4);
        memcpy(&pid, p + 4, 4);
        p += 8;
        const char *paths[2] = {0};
        size_t lengths[2] = {0};
        struct about about[2] = {{0}};
        int count = 0;
        bool whole = false;
        while (end - p >= 2) {
            uint16_t kind, length;
            memcpy(&kind, p, 2);
            p += 2;
            if (kind == FSE_ARG_DONE) {
                whole = true;
                break;
            }
            if (end - p < 2)
                break;
            memcpy(&length, p, 2);
            p += 2;
            if (end - p < length)
                break;
            if (kind == FSE_ARG_STRING && count < 2) {
                paths[count] = p;
                lengths[count++] = length;
            } else if (kind == FSE_ARG_FINFO && count && length >= sizeof *about) {
                memcpy(&about[count - 1], p, sizeof *about);
            }
            p += length;
        }
        if (!whole) {
            syslog(LOG_ERR, "a record of the kernel's isn't whole");
            dropped();
            return;
        }
        if ((type & FSE_TYPE_MASK) == FSE_EVENTS_DROPPED) {
            dropped();
            continue;
        }
        int marks_of_kernel = FSE_GET_FLAGS(type);
        type &= FSE_TYPE_MASK;
        if (!count || type >= FSE_MAX_EVENTS)
            continue;
        if (pid == getpid()) { /* (what this writes itself would have it write again) */
            passed(paths[0]);
            continue;
        }
        one(type, marks_of_kernel, pid, paths[0], lengths[0], &about[0], false);
        if (count == 2) /* (after a rename, what is there is the first) */
            one(type, marks_of_kernel, pid, paths[1], lengths[1], type == FSE_RENAME ? &about[0] : &about[1], true);
    }
}

#pragma mark - Requests

/* A flush waits until what was done before it has come from the kernel: this changes a file of its own and
   waits to hear of that. */
struct barrier {
    struct barrier *next;
    uint64_t number;
    void (^then)(void);
};
static struct barrier *barriers;
static uint64_t barrier_number, barrier_passed;

static void
let_through(uint64_t number)
{
    if (number > barrier_passed)
        barrier_passed = number;
    for (struct barrier **p = &barriers; *p;) {
        struct barrier *b = *p;
        if (b->number > barrier_passed) {
            p = &b->next;
            continue;
        }
        *p = b->next;
        b->then();
        Block_release(b->then);
        free(b);
    }
}

static void
passed(const char *path)
{
    const char *name = strrchr(path, '/');
    if (name && !strncmp(name, "/flush-", 7))
        let_through(strtoull(name + 7, NULL, 10));
}

static void
after_all(void (^then)(void))
{
    struct barrier *b = calloc(1, sizeof *b), **end = &barriers;
    b->number = ++barrier_number;
    b->then = Block_copy(then);
    while (*end)
        end = &(*end)->next;
    *end = b;
    char path[PATH_MAX];
    snprintf(path, sizeof path, "%s/flush-%llu", state, b->number);
    int fd = open(path, O_CREAT | O_WRONLY | O_NOFOLLOW, 0600);
    if (fd >= 0) {
        close(fd);
        unlink(path);
    }
    uint64_t number = b->number;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (testing ? 400 : 250) * NSEC_PER_MSEC), queue, ^{ let_through(number); });
}

static struct stream *
stream_for(xpc_object_t request, pid_t pid)
{
    uint64_t number = xpc_dictionary_get_uint64(request, FSD_STREAM);
    for (struct stream *s = streams; s; s = s->next)
        if (s->number == number && s->pid == pid)
            return s;
    return NULL;
}

/* What a stream asks to be told of the past. */
static void
history(struct stream *s, uint64_t since)
{
    bool wrapped = since > last_id;
    if (wrapped) /* (it's from another system, or another history) */
        since = last_id;
    bool scan[s->root_count ?: 1];
    memset(scan, 0, sizeof scan);
    for (struct volume *v = volumes; v; v = v->next) {
        if (s->device && v->dev != s->device)
            continue;
        for (size_t i = 0; i < s->root_count; i++) {
            struct stat st;
            char path[MAXPATHLEN];
            strlcpy(path, s->roots[i].length ? s->roots[i].path : "/", sizeof path);
            while (stat(path, &st) && strlen(path) > 1) /* (one that isn't there: the folder it would be in) */
                path[parent(path, strlen(path)) ?: 1] = 0;
            if (!wrapped && since >= v->from)
                continue;
            if (st.st_dev == v->dev)
                scan[i] = true;
            else if (is_under(v->mount, strlen(v->mount), s->roots[i].path, s->roots[i].length)) /* a volume in what is watched */
                tell_folder(s, v->mount, strlen(v->mount), kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped, last_id);
        }
        char **names = chunks(v), path[PATH_MAX];
        for (size_t i = 0; names[i]; i++) {
            if (strtoull(names[i], NULL, 16) <= since)
                continue;
            snprintf(path, sizeof path, "%s/%s", v->folder, names[i]);
            int fd = open(path, O_RDONLY | O_NOFOLLOW);
            struct stat st;
            char *data = NULL;
            if (fd >= 0 && fstat(fd, &st) == 0 && st.st_size >= (off_t)sizeof(struct chunk_head) && (data = malloc((size_t)st.st_size)) &&
                read(fd, data, (size_t)st.st_size) == st.st_size && !memcmp(data, MAGIC, 8)) {
                for (char *p = data + sizeof(struct chunk_head), *end = data + st.st_size; end - p > (ptrdiff_t)sizeof(struct fsd_event);) {
                    struct fsd_event r;
                    memcpy(&r, p, sizeof r);
                    p += sizeof r;
                    if (r.length > (size_t)(end - p))
                        break;
                    struct change c = {.path = p, .length = strnlen(p, r.length), .flags = r.flags, .docid = r.docid, .id = r.id, .file = r.file, .dev = v->dev, .uid = r.pad};
                    if (r.id > v->from && (r.id > since || s->flags & kFSEventStreamCreateFlagFullHistory))
                        offer(s, &c);
                    p += r.length;
                }
            } else {
                memset(scan, 1, s->root_count);
            }
            free(data);
            if (fd >= 0)
                close(fd);
        }
        free_names(names);
        for (struct event *e = v->chunk.first; e; e = e->next) {
            struct change c = {.path = e->path, .length = e->length, .flags = e->flags, .docid = e->docid, .id = e->id, .file = e->file, .dev = v->dev, .uid = e->uid, .pid = e->pid};
            if (e->id > v->from && (e->id > since || s->flags & kFSEventStreamCreateFlagFullHistory))
                offer(s, &c);
        }
    }
    for (size_t i = 0; i < s->root_count; i++)
        if (scan[i])
            tell_folder(s, s->roots[i].path, s->roots[i].length,
                        kFSEventStreamEventFlagMustScanSubDirs | (wrapped ? kFSEventStreamEventFlagEventIdsWrapped : kFSEventStreamEventFlagUserDropped), last_id);
    s->history_done = last_id;
}

static int
start(xpc_object_t request, xpc_object_t reply, const audit_token_t *who)
{
    xpc_object_t paths = xpc_dictionary_get_value(request, FSD_PATHS), given = xpc_dictionary_get_value(request, FSD_GIVEN),
                 except = xpc_dictionary_get_value(request, FSD_EXCEPT);
    if (!paths || xpc_get_type(paths) != XPC_TYPE_ARRAY || !given || xpc_get_type(given) != XPC_TYPE_ARRAY || !xpc_array_get_count(paths) ||
        xpc_array_get_count(paths) != xpc_array_get_count(given) || xpc_array_get_count(paths) > 4096)
        return EINVAL;
    for (size_t i = 0; i < xpc_array_get_count(paths); i++)
        if (!xpc_array_get_string(paths, i) || xpc_array_get_string(paths, i)[0] != '/' || strlen(xpc_array_get_string(paths, i)) >= MAXPATHLEN || !xpc_array_get_string(given, i))
            return EINVAL;
    mach_port_t port = xpc_dictionary_copy_mach_send(request, FSD_PORT);
    if (!MACH_PORT_VALID(port))
        return EINVAL;
    struct stream *s = calloc(1, sizeof *s);
    s->number = ++stream_number;
    s->pid = audit_token_to_pid(*who);
    s->uid = audit_token_to_euid(*who);
    s->gid = audit_token_to_egid(*who);
    s->who = *who;
    s->boxed = sandbox_check_by_audit_token(*who, NULL, SANDBOX_FILTER_NONE) != 0;
    s->port = port;
    s->root_count = xpc_array_get_count(paths);
    s->roots = calloc(s->root_count, sizeof *s->roots);
    for (size_t i = 0; i < s->root_count; i++) {
        s->roots[i].path = strdup(xpc_array_get_string(paths, i));
        s->roots[i].given = strdup(xpc_array_get_string(given, i));
        s->roots[i].length = real_length(s->roots[i].path, strlen(s->roots[i].path));
        s->roots[i].path[s->roots[i].length] = 0;
    }
    s->except_count = except && xpc_get_type(except) == XPC_TYPE_ARRAY ? MIN(xpc_array_get_count(except), (size_t)8) : 0;
    s->except = calloc(s->except_count ?: 1, sizeof *s->except);
    for (size_t i = 0; i < s->except_count; i++)
        s->except[i] = strdup(xpc_array_get_string(except, i) ?: "");
    s->device = (dev_t)xpc_dictionary_get_int64(request, FSD_DEVICE);
    s->flags = (uint32_t)xpc_dictionary_get_uint64(request, FSD_FLAGS);
    double latency = xpc_dictionary_get_double(request, FSD_LATENCY);
    s->latency = latency > 0 ? MIN(latency, 86400) : 0;
    s->death = dispatch_source_create(DISPATCH_SOURCE_TYPE_MACH_SEND, port, DISPATCH_MACH_SEND_DEAD, queue);
    dispatch_source_set_event_handler(s->death, ^{ drop(s); });
    dispatch_resume(s->death);
    s->next = streams;
    streams = s;
    xpc_dictionary_set_uint64(reply, FSD_STREAM, s->number);
    xpc_dictionary_set_uint64(reply, FSD_ID, last_id);
    uint64_t since = xpc_dictionary_get_uint64(request, FSD_SINCE);
    if (since != kFSEventStreamEventIdSinceNow) {
        history(s, since);
        dispatch_async(queue, ^{ send_all(); }); /* (after the reply) */
        s->ready = true;
    }
    return 0;
}

static void
answer(xpc_object_t request)
{
    xpc_object_t reply = xpc_dictionary_create_reply(request);
    audit_token_t who;
    xpc_dictionary_get_audit_token(request, &who);
    const char *op = xpc_dictionary_get_string(request, FSD_OP) ?: "";
    pid_t pid = audit_token_to_pid(who);
    int e = 0;
    if (!strcmp(op, FSD_ACK)) {
        struct stream *s = stream_for(request, pid);
        if (s) {
            s->busy = false;
            send_waiting(s);
        }
    } else if (!strcmp(op, FSD_STOP)) {
        struct stream *s = stream_for(request, pid);
        if (s)
            drop(s);
    }
    if (!reply)
        return;
    if (!strcmp(op, FSD_START)) {
        e = start(request, reply, &who);
    } else if (!strcmp(op, FSD_FLUSH)) {
        bool sync = xpc_dictionary_get_bool(request, FSD_SYNC);
        xpc_retain(request);
        after_all(^{
            struct stream *s = stream_for(request, pid);
            xpc_dictionary_set_uint64(reply, FSD_NUMBER, s ? s->messages : 0); /* those before it, which it may still have to take in */
            if (s && sync) {
                struct bytes out = pack(s, true);
                if (out.n) {
                    xpc_dictionary_set_data(reply, FSD_DATA, out.data, out.n);
                    s->sent = seconds();
                }
                free(out.data);
            } else if (s) {
                xpc_dictionary_set_uint64(reply, FSD_ID, s->waiting.last ? s->waiting.last->id : 0);
                s->now = true;
                send_waiting(s);
            }
            xpc_dictionary_set_int64(reply, FSD_ERROR, s ? 0 : ESRCH);
            xpc_pipe_routine_reply(reply);
            xpc_release(reply);
            xpc_release(request);
        });
        return;
    } else if (!strcmp(op, FSD_CURRENT)) {
        xpc_dictionary_set_uint64(reply, FSD_ID, last_id);
    } else if (!strcmp(op, FSD_UUID)) {
        struct volume *v = volume_of((dev_t)xpc_dictionary_get_int64(request, FSD_DEVICE));
        if (v)
            xpc_dictionary_set_uuid(reply, FSD_UUID, v->uuid);
        else
            e = ENOENT;
    } else if (!strcmp(op, FSD_BEFORE)) {
        /* the last number that had been given at that time, or one before it */
        struct volume *v = volume_of((dev_t)xpc_dictionary_get_int64(request, FSD_DEVICE));
        int64_t when = xpc_dictionary_get_int64(request, FSD_TIME);
        uint64_t id = when > time(NULL) ? last_id : 0;
        for (size_t i = 0; i < mark_count; i++)
            if (marks[i].time < when && marks[i].id > id)
                id = marks[i].id;
        xpc_dictionary_set_uint64(reply, FSD_ID, v && id >= v->from ? id : 0);
        e = v ? 0 : ENOENT;
    } else if (!strcmp(op, FSD_PURGE)) {
        struct volume *v = volume_of((dev_t)xpc_dictionary_get_int64(request, FSD_DEVICE));
        uint64_t id = xpc_dictionary_get_uint64(request, FSD_ID);
        e = audit_token_to_euid(who) != 0 && !testing ? EPERM : !v || id > last_id ? EINVAL : 0;
        if (!e) {
            write_chunk(v);
            forget_until(v, id);
        }
    } else if (strcmp(op, FSD_STOP)) {
        e = ENOTSUP;
    }
    xpc_dictionary_set_int64(reply, FSD_ERROR, e);
    xpc_pipe_routine_reply(reply);
    xpc_release(reply);
}

#pragma mark - Starting and ending

static bool
begin_state(void) /* whether all since the last time is known */
{
    char path[PATH_MAX], text[64] = "", how[16] = "";
    mkdir(state, 0700);
    snprintf(path, sizeof path, "%s/state", state);
    int fd = open(path, O_RDONLY | O_NOFOLLOW);
    ssize_t n = fd >= 0 ? read(fd, text, sizeof text - 1) : 0;
    if (fd >= 0)
        close(fd);
    unsigned long long id = 0;
    bool done = n > 0 && sscanf(text, "%llu %15s", &id, how) == 2 && !strcmp(how, "done");
    last_id = done ? id : id ? id + JUMP : (uint64_t)time(NULL) << 8;
    return done;
}

/* The times that numbers were given at, from the chunks that are kept. */
static int
by_id(const void *a, const void *b)
{
    uint64_t x = ((const struct mark *)a)->id, y = ((const struct mark *)b)->id;
    return x < y ? -1 : x > y;
}

static void
read_marks(void)
{
    for (struct volume *v = volumes; v; v = v->next) {
        char **names = chunks(v), path[PATH_MAX];
        for (size_t i = 0; names[i]; i++) {
            struct chunk_head h;
            snprintf(path, sizeof path, "%s/%s", v->folder, names[i]);
            int fd = open(path, O_RDONLY | O_NOFOLLOW);
            if (fd >= 0 && read(fd, &h, sizeof h) == sizeof h && !memcmp(h.magic, MAGIC, 8)) {
                mark_now();
                marks[mark_count - 1] = (struct mark){h.last, h.ended};
            }
            if (fd >= 0)
                close(fd);
        }
        free_names(names);
    }
    qsort(marks, mark_count, sizeof *marks, by_id);
}

static int
open_kernel(void)
{
    int device = open("/dev/fsevents", O_RDONLY | O_CLOEXEC), fd = -1;
    if (device < 0)
        return -1;
    int8_t wanted[FSE_MAX_EVENTS];
    memset(wanted, FSE_REPORT, sizeof wanted);
    wanted[FSE_DOCID_CREATED] = wanted[FSE_DOCID_CHANGED] = wanted[FSE_UNMOUNT_PENDING] = wanted[FSE_ACTIVITY] = FSE_IGNORE;
    fsevent_clone_args a = {.event_list = wanted, .num_events = sizeof wanted, .event_queue_depth = 65536, .fd = &fd};
    if (ioctl(device, FSEVENTS_CLONE, &a) < 0)
        fd = -1;
    close(device);
    if (fd >= 0 && (ioctl(fd, FSEVENTS_WANT_COMPACT_EVENTS, NULL) < 0 || ioctl(fd, FSEVENTS_WANT_EXTENDED_INFO, NULL) < 0)) {
        close(fd);
        return -1;
    }
    return fd;
}

static void *
read_kernel(void *arg)
{
    int fd = (int)(intptr_t)arg;
    enum { SIZE = 1 << 20 };
    char *buffer = malloc(SIZE);
    size_t kept = 0;
    for (;;) {
        ssize_t n = read(fd, buffer + kept, SIZE - kept);
        if (n < 0 && (errno == EINTR || errno == EAGAIN))
            continue;
        if (n <= 0) {
            if (testing)
                return NULL;
            syslog(LOG_CRIT, "the kernel tells nothing any more: %m");
            exit(1); /* (started again, it says that something may have been missed) */
        }
        size_t have = kept + (size_t)n, use = have;
        if (testing) { /* a pipe may give part of a record: each is said to be so long first */
            use = 0;
            uint32_t length;
            while (have - use >= 4 && (memcpy(&length, buffer + use, 4), have - use - 4 >= length)) {
                char *copy = malloc(length);
                memcpy(copy, buffer + use + 4, length);
                dispatch_async(queue, ^{ take(copy, length); free(copy); });
                use += 4 + length;
            }
        } else {
            char *copy = malloc(use);
            memcpy(copy, buffer, use);
            dispatch_async(queue, ^{ take(copy, use); free(copy); });
        }
        dispatch_async(queue, ^{ send_all(); });
        kept = have - use;
        memmove(buffer, buffer + use, kept);
    }
}

static void *
take_requests(void *arg)
{
    mach_port_t port = (mach_port_t)(uintptr_t)arg;
    for (;;) {
        xpc_object_t request = NULL;
        int e = xpc_pipe_receive(port, &request);
        if (e || !request) {
            if (e == EPIPE)
                exit(1);
            continue;
        }
        if (xpc_get_type(request) == XPC_TYPE_DICTIONARY)
            dispatch_sync(queue, ^{ answer(request); });
        xpc_release(request);
    }
}

int
main(int argc, char **argv)
{
    const char *name = NULL, *source = NULL;
    for (int i = 1; i + 1 < argc; i += 2) {
        if (!strcmp(argv[i], "--service"))
            name = argv[i + 1];
        else if (!strcmp(argv[i], "--source"))
            source = argv[i + 1];
        else if (!strcmp(argv[i], "--state"))
            state = argv[i + 1];
    }
    testing = source != NULL;
    openlog("fseventsd", LOG_PID | (testing ? LOG_PERROR : 0), LOG_DAEMON);
    umask(077);
    signal(SIGPIPE, SIG_IGN);
    signal(SIGTERM, SIG_IGN);
    queue = dispatch_queue_create("org.finch.fseventsd", NULL);

    int fd = source ? open(source, O_RDWR) : open_kernel();
    if (fd < 0) {
        syslog(LOG_ERR, "can't listen to %s: %m", source ?: "/dev/fsevents");
        return 1;
    }
    bool whole = begin_state();
    look_at_volumes(true, whole);
    read_marks();
    mark_now();
    save_state(false);

    mach_port_t port = MACH_PORT_NULL;
    kern_return_t kr;
    if (name) {
        mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &port);
        mach_port_insert_right(mach_task_self(), port, port, MACH_MSG_TYPE_MAKE_SEND);
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        kr = bootstrap_register(bootstrap_port, (char *)name, port);
#pragma clang diagnostic pop
    } else {
        kr = bootstrap_check_in(bootstrap_port, FSD_SERVICE, &port);
    }
    if (kr) {
        syslog(LOG_ERR, "can't get the service's port: %s", bootstrap_strerror(kr));
        return 1;
    }

    dispatch_source_t often = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
    dispatch_source_set_timer(often, dispatch_time(DISPATCH_TIME_NOW, CHUNK_SECONDS * NSEC_PER_SEC), CHUNK_SECONDS * NSEC_PER_SEC, 5 * NSEC_PER_SEC);
    dispatch_source_set_event_handler(often, ^{
        for (struct volume *v = volumes; v; v = v->next)
            if (v->chunk.count) {
                write_all(false);
                break;
            }
    });
    dispatch_resume(often);

    dispatch_source_t ending = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, queue);
    dispatch_source_set_event_handler(ending, ^{
        after_all(^{
            write_all(true);
            exit(0);
        });
    });
    dispatch_resume(ending);

    int kq = kqueue();
    struct kevent k;
    EV_SET(&k, 1, EVFILT_FS, EV_ADD | EV_CLEAR, VQ_MOUNT | VQ_UNMOUNT, 0, 0);
    kevent(kq, &k, 1, NULL, 0, NULL);
    dispatch_source_t mounts = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)kq, 0, queue);
    dispatch_source_set_event_handler(mounts, ^{
        struct kevent got;
        struct timespec none = {0, 0};
        while (kevent(kq, NULL, 0, &got, 1, &none) > 0)
            ;
        look_at_volumes(false, false);
        send_all();
    });
    dispatch_resume(mounts);

    pthread_t t;
    pthread_create(&t, NULL, read_kernel, (void *)(intptr_t)fd);
    pthread_create(&t, NULL, take_requests, (void *)(uintptr_t)port);
    dispatch_main();
}
