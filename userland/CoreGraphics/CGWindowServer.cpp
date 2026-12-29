/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The window server's client side (docs/design/WINDOWSERVER.md): Finch's
 * own FWS* functions, which Finch's AppKit uses for windows and events, and
 * CoreGraphics' public display and window-list API built on them.
 */
#define __STDC_WANT_LIB_EXT1__ 1 /* memset_s */
#include "CGInternal.h"
#include "../WindowServer/FinchWSProtocol.h"
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <dispatch/dispatch.h>
#include <mach/mach.h>
#include <sys/event.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <atomic>
#include <dispatch/dispatch.h>
#include <unistd.h>
#include <deque>
#include <map>
#include <vector>

#define FWS_EXPORT extern "C" __attribute__((visibility("default")))

namespace {
/* A window's pixels: the memory shared with the server, which has two frames, and the back
   buffer the app draws into, copied to the frame the server isn't at when the window is
   flushed (so the server never shows a half-drawn frame, or parts of two). */
struct Mapping {
    void *ptr;
    size_t length;
    uint32_t pw, ph, bpr;
    void *back;
};
}  // namespace

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static int ws_fd = -1;
static uint32_t serial = 1;
static FWSDisplayInfo display;
static std::deque<FWSEvent> *pending;
static std::map<uint32_t, Mapping> *buffers;
static std::vector<uint8_t> *inbox;
static void (*event_callback)(const FWSEvent *, void *);
static void *event_info;
static bool active;

#pragma mark - Display reconfiguration callbacks

struct Reconfiguration {
    CGDisplayReconfigurationCallBack callback;
    void *info;
};
static std::vector<Reconfiguration> *reconfigurations; /* (made on first use: no static initializers) */
static pthread_mutex_t reconfiguration_lock = PTHREAD_MUTEX_INITIALIZER;

/* A display changed (its mode, so its size): each callback hears of it on the main
   thread, the beginning and then what changed, as Apple's are told. */
static void
display_reconfigured(CGDirectDisplayID id)
{
    pthread_mutex_lock(&reconfiguration_lock);
    std::vector<Reconfiguration> list;
    if (reconfigurations)
        list = *reconfigurations;
    pthread_mutex_unlock(&reconfiguration_lock);
    if (list.empty())
        return;
    dispatch_async(dispatch_get_main_queue(), ^{
      for (const Reconfiguration &r : list)
          r.callback(id, kCGDisplayBeginConfigurationFlag, r.info);
      for (const Reconfiguration &r : list)
          r.callback(id, kCGDisplaySetModeFlag | kCGDisplayDesktopShapeChangedFlag, r.info);
    });
}

CGError
CGDisplayRegisterReconfigurationCallback(CGDisplayReconfigurationCallBack callback, void *userInfo)
{
    if (!callback)
        return kCGErrorIllegalArgument;
    pthread_mutex_lock(&reconfiguration_lock);
    if (!reconfigurations)
        reconfigurations = new std::vector<Reconfiguration>;
    reconfigurations->push_back({callback, userInfo});
    pthread_mutex_unlock(&reconfiguration_lock);
    return kCGErrorSuccess;
}

CGError
CGDisplayRemoveReconfigurationCallback(CGDisplayReconfigurationCallBack callback, void *userInfo)
{
    pthread_mutex_lock(&reconfiguration_lock);
    for (auto it = reconfigurations ? reconfigurations->begin() : std::vector<Reconfiguration>::iterator();
         reconfigurations && it != reconfigurations->end(); ++it)
        if (it->callback == callback && it->info == userInfo) {
            reconfigurations->erase(it);
            break;
        }
    pthread_mutex_unlock(&reconfiguration_lock);
    return kCGErrorSuccess;
}

#pragma mark - Transport

static bool
write_all(const void *buf, size_t len)
{
    const char *p = (const char *)buf;
    while (len) {
        ssize_t n = write(ws_fd, p, len);
        if (n < 0 && errno == EINTR)
            continue;
        if (n <= 0)
            return false;
        p += n, len -= (size_t)n;
    }
    return true;
}

static uint32_t
send_request(uint32_t type, uint32_t window, const void *body, size_t size, bool want_reply)
{
    uint32_t s = want_reply ? serial++ : 0;
    FWSHeader h = {type, (uint32_t)size, s, window};
    std::vector<uint8_t> buf(sizeof h + size);
    memcpy(buf.data(), &h, sizeof h);
    if (size)
        memcpy(buf.data() + sizeof h, body, size);
    write_all(buf.data(), buf.size());
    return s;
}

/* Read more bytes (and any passed fd) into the inbox; without `wait`, only what has already arrived. */
static bool
receive(int *passed_fd, bool wait = true)
{
    uint8_t buf[65536];
    struct msghdr msg = {};
    struct iovec iov = {buf, sizeof buf};
    msg.msg_iov = &iov;
    msg.msg_iovlen = 1;
    char control[CMSG_SPACE(sizeof(int))];
    msg.msg_control = control;
    msg.msg_controllen = sizeof control;
    ssize_t n;
    do
        n = recvmsg(ws_fd, &msg, wait ? 0 : MSG_DONTWAIT);
    while (n < 0 && errno == EINTR);
    if (n <= 0)
        return false;
    for (struct cmsghdr *cm = CMSG_FIRSTHDR(&msg); cm; cm = CMSG_NXTHDR(&msg, cm))
        if (cm->cmsg_level == SOL_SOCKET && cm->cmsg_type == SCM_RIGHTS && passed_fd)
            memcpy(passed_fd, CMSG_DATA(cm), sizeof(int));
    inbox->insert(inbox->end(), buf, buf + n);
    memset_s(buf, sizeof buf, 0, (size_t)n); /* (keys, perhaps a password's) */
    return true;
}

static void
note_event(const FWSHeader &h, const uint8_t *body)
{
    if (h.type == FWS_EVENT && h.size >= sizeof(FWSEvent)) {
        FWSEvent e;
        memcpy(&e, body, sizeof e);
        pending->push_back(e);
    } else if (h.type == FWS_ACTIVATED && h.size >= sizeof(FWSActivated)) {
        active = ((const FWSActivated *)body)->active != 0;
        FWSEvent e = {};
        e.type = active ? FWS_EVENT_APP_ACTIVATED : FWS_EVENT_APP_DEACTIVATED;
        e.button = ((const FWSActivated *)body)->active == 2; /* asked for, not by a click */
        pending->push_back(e);
    } else if (h.type == FWS_WINDOW_MOVED && h.size >= sizeof(FWSMoved)) {
        FWSRect f = ((const FWSMoved *)body)->frame;
        FWSEvent e = {};
        e.type = FWS_EVENT_WINDOW_MOVED;
        e.window = h.window;
        e.x = f.x, e.y = f.y, e.delta_x = f.width, e.delta_y = f.height;
        pending->push_back(e);
    } else if (h.type == FWS_DISPLAY_CHANGED && h.size >= sizeof(FWSDisplayInfo)) {
        memcpy(&display, body, sizeof display);
        display_reconfigured(display.display);
    }
}

/* Take complete messages off the inbox: events are queued; the reply with `want` is returned. */
static bool
drain(uint32_t want, std::vector<uint8_t> *reply)
{
    size_t off = 0;
    bool got = false;
    while (inbox->size() - off >= sizeof(FWSHeader)) {
        FWSHeader h;
        memcpy(&h, inbox->data() + off, sizeof h);
        if (inbox->size() - off < sizeof h + h.size)
            break;
        const uint8_t *body = inbox->data() + off + sizeof h;
        if (h.type == FWS_REPLY && want && h.serial == want && !got) {
            reply->assign(body, body + h.size);
            got = true;
        } else {
            note_event(h, body);
        }
        off += sizeof h + h.size;
    }
    size_t left = inbox->size() - off;
    memmove(inbox->data(), inbox->data() + off, left);
    if (off)
        memset_s(inbox->data() + left, off, 0, off);
    inbox->resize(left);
    return got;
}

static CFRunLoopSourceRef pending_source;  /* delivers events read while waiting for a reply */

static bool
wait_reply(uint32_t s, std::vector<uint8_t> *reply, int *fd)
{
    if (fd)
        *fd = -1;
    for (;;) {
        if (drain(s, reply)) {
            /* Events that came in ahead of the reply won't wake the socket's source again. */
            if (pending_source && !pending->empty()) {
                CFRunLoopSourceSignal(pending_source);
                CFRunLoopWakeUp(CFRunLoopGetMain());
            }
            return true;
        }
        if (!receive(fd))
            return false;
    }
}

/* Chromium's sandboxed processes ask to be kept from the window server for good. */
static std::atomic<bool> connections_denied{false};

extern "C" CGError CGSSetDenyWindowServerConnections(bool deny);
CGError
CGSSetDenyWindowServerConnections(bool deny)
{
    pthread_mutex_lock(&lock);
    bool late = deny && ws_fd >= 0; /* (there's a connection already) */
    if (!late)
        connections_denied = deny;
    pthread_mutex_unlock(&lock);
    return late ? kCGErrorFailure : kCGErrorSuccess;
}

FWS_EXPORT bool FWSConnectionsDenied(void) { return connections_denied; }

static bool
connect_locked(void)
{
    if (ws_fd >= 0)
        return true;
    if (connections_denied)
        return false;
    if (!pending) {
        pending = new std::deque<FWSEvent>();
        buffers = new std::map<uint32_t, Mapping>();
        inbox = new std::vector<uint8_t>();
    }
    const char *path = getenv(FWS_SOCKET_ENV) ? getenv(FWS_SOCKET_ENV) : FWS_SOCKET_DEFAULT;
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    struct sockaddr_un addr = {};
    addr.sun_family = AF_UNIX;
    snprintf(addr.sun_path, sizeof addr.sun_path, "%s", path);
    if (fd < 0 || strlen(path) >= sizeof addr.sun_path || connect(fd, (struct sockaddr *)&addr, sizeof addr) < 0) {
        if (fd >= 0)
            close(fd);
        return false;
    }
    /* A server draws this process's windows and gives it its keys: the system's (root's) or
       one of this user's own, and not one that another user has put there. */
    uid_t server;
    gid_t group;
    if (getpeereid(fd, &server, &group) != 0 || (server != 0 && server != geteuid())) {
        close(fd);
        return false;
    }
    fcntl(fd, F_SETFD, FD_CLOEXEC);
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
    ws_fd = fd;
    FWSHello hello = {FWS_PROTOCOL_VERSION, getpid(), {0}};
    const char *name = getprogname();
    snprintf(hello.name, sizeof hello.name, "%s", name ? name : "");
    std::vector<uint8_t> reply;
    uint32_t s = send_request(FWS_HELLO, 0, &hello, sizeof hello, true);
    if (!wait_reply(s, &reply, NULL) || reply.size() < sizeof display) {
        close(ws_fd);
        ws_fd = -1;
        return false;
    }
    memcpy(&display, reply.data(), sizeof display);
    return true;
}

#pragma mark - Finch's client API

FWS_EXPORT bool
FWSConnect(void)
{
    pthread_mutex_lock(&lock);
    bool ok = connect_locked();
    pthread_mutex_unlock(&lock);
    return ok;
}

FWS_EXPORT int
FWSConnectionFileDescriptor(void)
{
    return FWSConnect() ? ws_fd : -1;
}

FWS_EXPORT bool
FWSGetDisplayInfo(FWSDisplayInfo *out)
{
    if (!FWSConnect())
        return false;
    *out = display;
    return true;
}

static void
map_buffer(const FWSBuffer &b, int fd)
{
    auto it = buffers->find(b.window);
    if (it != buffers->end()) {
        munmap(it->second.ptr, it->second.length);
        free(it->second.back);
        buffers->erase(it);
    }
    if (fd < 0)
        return;
    if (b.length != FWSWindowMemory(b.bytes_per_row, b.pixel_height)) {
        close(fd);
        return;
    }
    void *p = mmap(NULL, (size_t)b.length, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    close(fd);
    if (p == MAP_FAILED)
        return;
    void *back = calloc(b.pixel_height, b.bytes_per_row);   /* (as the window is: clear) */
    if (!back) {
        munmap(p, (size_t)b.length);
        return;
    }
    (*buffers)[b.window] = {p, (size_t)b.length, b.pixel_width, b.pixel_height, b.bytes_per_row, back};
}

FWS_EXPORT uint32_t
FWSCreateWindow(FWSRect frame, int32_t level, uint32_t flags)
{
    pthread_mutex_lock(&lock);
    uint32_t id = 0;
    if (connect_locked()) {
        FWSWindowSpec spec = {frame, level, flags};
        std::vector<uint8_t> reply;
        int fd;
        uint32_t s = send_request(FWS_CREATE_WINDOW, 0, &spec, sizeof spec, true);
        if (wait_reply(s, &reply, &fd) && reply.size() >= sizeof(FWSBuffer)) {
            FWSBuffer b;
            memcpy(&b, reply.data(), sizeof b);
            id = b.window;
            if (id)
                map_buffer(b, fd);
            else if (fd >= 0)
                close(fd);
        }
    }
    pthread_mutex_unlock(&lock);
    return id;
}

/* The window's buffer to draw into (its back buffer; FWSFlushWindow shows it): BGRA
   premultiplied, little-endian 32-bit ((uint32_t)kCGImageAlphaPremultipliedFirst | (uint32_t)kCGBitmapByteOrder32Little). */
FWS_EXPORT void *
FWSWindowBuffer(uint32_t window, uint32_t *pixel_width, uint32_t *pixel_height, uint32_t *bytes_per_row)
{
    pthread_mutex_lock(&lock);
    void *p = NULL;
    if (buffers) {
        auto it = buffers->find(window);
        if (it != buffers->end()) {
            p = it->second.back;
            if (pixel_width)
                *pixel_width = it->second.pw;
            if (pixel_height)
                *pixel_height = it->second.ph;
            if (bytes_per_row)
                *bytes_per_row = it->second.bpr;
        }
    }
    pthread_mutex_unlock(&lock);
    return p;
}

/* A bitmap context over the window's buffer, in points with the origin at the bottom left. */
FWS_EXPORT CGContextRef
FWSCreateWindowContext(uint32_t window)
{
    uint32_t pw, ph, bpr;
    void *p = FWSWindowBuffer(window, &pw, &ph, &bpr);
    if (!p)
        return NULL;
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(p, pw, ph, 8, bpr, srgb,
                                           (uint32_t)kCGImageAlphaPremultipliedFirst | (uint32_t)kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(srgb);
    if (c)
        CGContextScaleCTM(c, display.scale, display.scale);
    return c;
}

FWS_EXPORT void
FWSSetWindowFrame(uint32_t window, FWSRect frame)
{
    pthread_mutex_lock(&lock);
    if (connect_locked()) {
        FWSWindowSpec spec = {frame, 0, 0};
        std::vector<uint8_t> reply;
        int fd;
        uint32_t s = send_request(FWS_SET_FRAME, window, &spec, sizeof spec, true);
        if (wait_reply(s, &reply, &fd) && reply.size() >= sizeof(FWSBuffer)) {
            FWSBuffer b;
            memcpy(&b, reply.data(), sizeof b);
            if (fd >= 0)
                map_buffer(b, fd);
        }
    }
    pthread_mutex_unlock(&lock);
}

static void simple(uint32_t type, uint32_t window, const void *body, size_t size);

/* Which edges the user can drag, and how far; and that an FWS_EVENT_RESIZE has been dealt with. */
FWS_EXPORT void FWSSetWindowResizing(uint32_t w, const FWSResizing *r) { simple(FWS_SET_RESIZING, w, r, sizeof *r); }
FWS_EXPORT void
FWSWindowResized(uint32_t w, uint32_t number, bool refused)
{
    FWSResized r = {number, refused};
    simple(FWS_RESIZED, w, &r, sizeof r);
}

static void
simple(uint32_t type, uint32_t window, const void *body, size_t size)
{
    pthread_mutex_lock(&lock);
    if (connect_locked())
        send_request(type, window, body, size, false);
    pthread_mutex_unlock(&lock);
}

FWS_EXPORT void FWSDestroyWindow(uint32_t w)
{
    simple(FWS_DESTROY_WINDOW, w, NULL, 0);
    pthread_mutex_lock(&lock);
    if (buffers) {
        auto it = buffers->find(w);
        if (it != buffers->end()) {
            munmap(it->second.ptr, it->second.length);
            free(it->second.back);
            buffers->erase(it);
        }
    }
    pthread_mutex_unlock(&lock);
}

FWS_EXPORT void FWSOrderWindow(uint32_t w, int32_t mode, uint32_t relative) { FWSOrder o = {mode, relative}; simple(FWS_ORDER, w, &o, sizeof o); }
FWS_EXPORT void FWSSetWindowLevel(uint32_t w, int32_t level) { FWSInt v = {level}; simple(FWS_SET_LEVEL, w, &v, sizeof v); }
FWS_EXPORT void FWSSetWindowAlpha(uint32_t w, double alpha) { FWSDouble v = {alpha}; simple(FWS_SET_ALPHA, w, &v, sizeof v); }
FWS_EXPORT void FWSSetWindowFlags(uint32_t w, uint32_t flags) { FWSInt v = {(int32_t)flags}; simple(FWS_SET_FLAGS, w, &v, sizeof v); }
FWS_EXPORT void FWSSetWindowTitle(uint32_t w, const char *t) { simple(FWS_SET_TITLE, w, t, t ? strlen(t) : 0); }
/* Show what's been drawn: the back buffer to the frame the server isn't at, then the server
   told. Whoever flushes twice while the server draws the screen once waits for it. */
FWS_EXPORT void
FWSFlushWindow(uint32_t w, FWSRect r)
{
    pthread_mutex_lock(&lock);
    FWSFlush f = {r, 0};
    if (buffers) {
        auto it = buffers->find(w);
        if (it != buffers->end()) {
            const Mapping &m = it->second;
            FWSFrames *frames = FWSWindowFrames(m.ptr, m.bpr, m.ph);
            size_t size = (size_t)m.bpr * m.ph;
            f.frame = frames->last + 1;
            /* (a server that doesn't get on for a second shows nothing whole anyway) */
            for (int i = 0; i < 5000 && !FWSFrameFree(frames, f.frame); i++)
                usleep(200);
            memcpy((uint8_t *)m.ptr + (f.frame & 1) * size, m.back, size);
            FWSFrameDone(frames, f.frame);
        }
    }
    pthread_mutex_unlock(&lock);
    simple(FWS_FLUSH, w, &f, sizeof f);
}
FWS_EXPORT void FWSMakeKeyWindow(uint32_t w) { simple(FWS_MAKE_KEY, w, NULL, 0); }
/* The window that was key, as the app has been brought forward; not if someone else has the keyboard by now. */
FWS_EXPORT void FWSMakeKeyWindowAgain(uint32_t w) { FWSInt v = {1}; simple(FWS_MAKE_KEY, w, &v, sizeof v); }
FWS_EXPORT void FWSWarpCursor(double x, double y) { FWSPoint p = {x, y}; simple(FWS_WARP_CURSOR, 0, &p, sizeof p); }
static std::atomic<bool> cursor_shown{true};
extern "C" CG_PRIVATE bool CGCursorShown(void) { return cursor_shown; }
FWS_EXPORT void
FWSSetCursorVisible(bool v)
{
    cursor_shown = v;
    FWSInt i = {v};
    simple(FWS_SET_CURSOR_VISIBLE, 0, &i, sizeof i);
}
/* (it happens now, unless it says when: the server may be some time getting to it) */
FWS_EXPORT void
FWSPostEvent(const FWSEvent *e)
{
    FWSEvent at = *e;
    if (!(at.timestamp > 0))
        at.timestamp = (double)clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9;
    simple(FWS_POST_EVENT, 0, &at, sizeof at);
    memset_s(&at, sizeof at, 0, sizeof at);
}

/* A drag message to another app's window, or a reply to one (FWS_EVENT_DRAG, _REPLY). */
FWS_EXPORT void FWSSendDrag(const FWSEvent *e) { simple(FWS_DRAG, 0, e, sizeof *e); }
FWS_EXPORT bool FWSIsActive(void) { return active; }

/* Another app's windows to the front, and the app active. */
FWS_EXPORT void FWSActivateApplication(int32_t pid) { FWSInt v = {pid}; simple(FWS_ACTIVATE_APP, 0, &v, sizeof v); }
/* Whether to hear FWS_EVENT_WINDOWS_CHANGED. */
FWS_EXPORT void FWSWatchWindows(bool on) { FWSInt v = {on}; simple(FWS_WATCH_WINDOWS, 0, &v, sizeof v); }
/* Be a part of the desktop (FWS_ROLE_*): false if another process is. */
FWS_EXPORT bool
FWSClaimRole(int32_t role)
{
    bool got = false;
    pthread_mutex_lock(&lock);
    if (connect_locked()) {
        std::vector<uint8_t> reply;
        FWSInt v = {role};
        uint32_t s = send_request(FWS_CLAIM_ROLE, 0, &v, sizeof v, true);
        got = wait_reply(s, &reply, NULL) && reply.size() >= sizeof v && ((const FWSInt *)reply.data())->value;
    }
    pthread_mutex_unlock(&lock);
    return got;
}
/* From the Instrument Bar: the ends of the menu bar it draws, which apps leave to it. */
FWS_EXPORT void FWSSetInstruments(double left, double right) { FWSInstruments i = {left, right}; simple(FWS_SET_INSTRUMENTS, 0, &i, sizeof i); }

/* From the login window: a session is open for this user, or has ended. */
FWS_EXPORT void FWSSetSession(uid_t uid, bool open) { FWSSession s = {uid, open}; simple(FWS_SET_SESSION, 0, &s, sizeof s); }
/* From the Instrument Bar: log out, restart or shut down (FWS_SESSION_*), when the apps have quit. */
FWS_EXPORT void FWSRequestSession(int32_t request) { FWSInt v = {request}; simple(FWS_SESSION_REQUEST, 0, &v, sizeof v); }
/* From the login window: the password was right. */
FWS_EXPORT void FWSUnlock(void) { simple(FWS_UNLOCK, 0, NULL, 0); }
/* From the desktop's own processes: whether the server's desktop and guides are Night's. */
FWS_EXPORT void FWSSetNight(bool on) { FWSInt v = {on}; simple(FWS_SET_NIGHT, 0, &v, sizeof v); }
/* The processes that have a connection, windows or not: how many, and up to `room` of them. */
FWS_EXPORT size_t
FWSListClients(int32_t *pids, size_t room)
{
    size_t n = 0;
    pthread_mutex_lock(&lock);
    if (connect_locked()) {
        std::vector<uint8_t> reply;
        uint32_t s = send_request(FWS_LIST_CLIENTS, 0, NULL, 0, true);
        if (wait_reply(s, &reply, NULL)) {
            n = reply.size() / sizeof(int32_t);
            memcpy(pids, reply.data(), (n < room ? n : room) * sizeof(int32_t));
        }
    }
    pthread_mutex_unlock(&lock);
    return n;
}
/* This process is taking a password, or no longer (CGSSetSecureEventInput). */
FWS_EXPORT void FWSSetSecureInput(bool on) { FWSInt v = {on}; simple(FWS_SECURE_INPUT, 0, &v, sizeof v); }

/* What to do when the window server has gone (the desktop's own processes end with it). */
static void (*gone_callback)(void);
FWS_EXPORT void FWSSetServerGoneHandler(void (*callback)(void)) { gone_callback = callback; }

/* Alignment guides and layout zones, over every window; none takes them away. */
FWS_EXPORT void FWSSetGuides(const FWSGuide *g, uint32_t count) { simple(FWS_SET_GUIDES, 0, g, count * sizeof *g); }

FWS_EXPORT void
FWSSetCursorShape(int32_t shape)
{
    FWSCursor c = {shape, 0, 0, 0, 0};
    simple(FWS_SET_CURSOR, 0, &c, sizeof c);
}

/* A cursor of the app's own: premultiplied BGRA pixels at the display's scale; the hot spot in points. */
FWS_EXPORT void
FWSSetCursorImage(const void *pixels, uint32_t width, uint32_t height, double hot_x, double hot_y)
{
    size_t size = (size_t)4 * width * height;
    FWSCursor c = {FWS_CURSOR_IMAGE, hot_x, hot_y, width, height};
    std::vector<uint8_t> body(sizeof c + size);
    memcpy(body.data(), &c, sizeof c);
    memcpy(body.data() + sizeof c, pixels, size);
    simple(FWS_SET_CURSOR, 0, body.data(), body.size());
}
/* Not shown until the pointer moves. */
FWS_EXPORT void FWSHideCursorUntilMoved(void) { FWSInt i = {FWS_CURSOR_HIDDEN_UNTIL_MOVED}; simple(FWS_SET_CURSOR_VISIBLE, 0, &i, sizeof i); }

/* The window list, front to back; free() the result. */
FWS_EXPORT FWSWindowInfo *
FWSCopyWindowList(uint32_t *count)
{
    *count = 0;
    pthread_mutex_lock(&lock);
    FWSWindowInfo *out = NULL;
    if (connect_locked()) {
        std::vector<uint8_t> reply;
        uint32_t s = send_request(FWS_WINDOW_LIST, 0, NULL, 0, true);
        if (wait_reply(s, &reply, NULL) && reply.size() >= 4) {
            uint32_t n;
            memcpy(&n, reply.data(), 4);
            if (reply.size() >= 4 + (size_t)n * sizeof(FWSWindowInfo)) {
                out = (FWSWindowInfo *)malloc(n * sizeof(FWSWindowInfo) + 1);
                memcpy(out, reply.data() + 4, n * sizeof(FWSWindowInfo));
                *count = n;
            }
        }
    }
    pthread_mutex_unlock(&lock);
    return out;
}

/* Hot keys: the key (with exactly these modifiers) comes to this process as
   FWS_EVENT_HOTKEY_DOWN/UP events, whichever app is active. */
FWS_EXPORT void
FWSRegisterHotKey(uint32_t id, uint32_t key_code, uint64_t modifiers)
{
    FWSHotKey k = {id, key_code, modifiers};
    simple(FWS_REGISTER_HOTKEY, 0, &k, sizeof k);
}

FWS_EXPORT void
FWSUnregisterHotKey(uint32_t id)
{
    FWSHotKey k = {id, 0, 0};
    simple(FWS_UNREGISTER_HOTKEY, 0, &k, sizeof k);
}

/* The user's input state: cursor, modifiers, buttons and keys held down. */
FWS_EXPORT bool
FWSGetInputState(FWSInputState *out)
{
    memset(out, 0, sizeof *out);
    bool ok = false;
    pthread_mutex_lock(&lock);
    if (connect_locked()) {
        std::vector<uint8_t> reply;
        uint32_t s = send_request(FWS_INPUT_STATE, 0, NULL, 0, true);
        if (wait_reply(s, &reply, NULL) && reply.size() >= sizeof *out) {
            memcpy(out, reply.data(), sizeof *out);
            ok = true;
        }
    }
    pthread_mutex_unlock(&lock);
    return ok;
}

/* The keyboard layout the session types with, by its identifier; false without a window server. */
FWS_EXPORT bool
FWSCopyKeyLayout(char identifier[64])
{
    FWSInputState st;
    if (!FWSGetInputState(&st))
        return false;
    strlcpy(identifier, st.key_layout, 64);
    return true;
}
FWS_EXPORT void FWSSetKeyLayout(const char *identifier) { simple(FWS_SET_KEY_LAYOUT, 0, identifier, strlen(identifier)); }

/* An image of a buffer the server sent (premultiplied BGRA). */
static CGImageRef
image_of_reply(const std::vector<uint8_t> &reply, int fd)
{
    if (reply.size() < sizeof(FWSBuffer) || fd < 0) {
        if (fd >= 0)
            close(fd);
        return NULL;
    }
    FWSBuffer b;
    memcpy(&b, reply.data(), sizeof b);
    if (!b.length) {
        close(fd);
        return NULL;
    }
    void *p = mmap(NULL, (size_t)b.length, PROT_READ, MAP_SHARED, fd, 0);
    close(fd);
    if (p == MAP_FAILED)
        return NULL;
    CFDataRef data = CFDataCreate(NULL, (const UInt8 *)p, (CFIndex)b.length);
    munmap(p, (size_t)b.length);
    CGDataProviderRef prov = CGDataProviderCreateWithCFData(data);
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGImageRef im = CGImageCreate(b.pixel_width, b.pixel_height, 8, 32, b.bytes_per_row, srgb,
                                  (uint32_t)kCGImageAlphaPremultipliedFirst | (uint32_t)kCGBitmapByteOrder32Little, prov, NULL,
                                  false, kCGRenderingIntentDefault);
    CFRelease(srgb), CFRelease(prov), CFRelease(data);
    return im;
}

/* The composited screen (tests): an image of the display, in pixels. */
FWS_EXPORT CGImageRef
FWSCopyScreenImage(void)
{
    pthread_mutex_lock(&lock);
    CGImageRef im = NULL;
    if (connect_locked()) {
        std::vector<uint8_t> reply;
        int fd = -1;
        uint32_t s = send_request(FWS_SNAPSHOT, 0, NULL, 0, true);
        if (wait_reply(s, &reply, &fd))
            im = image_of_reply(reply, fd);
    }
    pthread_mutex_unlock(&lock);
    return im;
}

/* Part of the screen composited afresh from some windows (FWSCapture's options): an
   image in pixels, or NULL. */
FWS_EXPORT CGImageRef
FWSCaptureImage(FWSRect rect, uint32_t options, const uint32_t *windows, uint32_t count)
{
    std::vector<uint8_t> body(sizeof(FWSCapture) + count * sizeof(uint32_t));
    FWSCapture cap = {rect, options, count};
    memcpy(body.data(), &cap, sizeof cap);
    if (count)
        memcpy(body.data() + sizeof cap, windows, count * sizeof(uint32_t));
    pthread_mutex_lock(&lock);
    CGImageRef im = NULL;
    if (connect_locked()) {
        std::vector<uint8_t> reply;
        int fd = -1;
        uint32_t s = send_request(FWS_CAPTURE, 0, body.data(), body.size(), true);
        if (wait_reply(s, &reply, &fd))
            im = image_of_reply(reply, fd);
    }
    pthread_mutex_unlock(&lock);
    return im;
}

/* The next event received, without waiting (false if none). */
FWS_EXPORT bool
FWSNextEvent(FWSEvent *out, bool wait)
{
    pthread_mutex_lock(&lock);
    bool got = false;
    if (connect_locked()) {
        for (;;) {
            drain(0, NULL);
            if (!pending->empty()) {
                *out = pending->front();
                memset_s(&pending->front(), sizeof(FWSEvent), 0, sizeof(FWSEvent));
                pending->pop_front();
                got = true;
                break;
            }
            if (!receive(NULL, wait)) /* nothing has arrived, or the server has gone */
                break;
        }
    }
    pthread_mutex_unlock(&lock);
    return got;
}

/* A Mach port that gets an empty message when the window server has sent something, for callers that wait
 * on ports: they take the message, then the events (CGEventCreateNextEvent) until there are none. */
static void *
signal_port(void *info)
{
    mach_port_t port = (mach_port_t)(uintptr_t)info;
    int queue = kqueue();
    struct kevent change;
    pthread_setname_np("com.finch.windowserver.eventport");
    EV_SET(&change, ws_fd, EVFILT_READ, EV_ADD | EV_CLEAR, 0, 0, NULL);
    if (queue < 0 || kevent(queue, &change, 1, NULL, 0, NULL) < 0)
        return NULL;
    for (;;) {
        /* one message waiting is enough: the port's queue holds one */
        mach_msg_header_t m = {MACH_MSGH_BITS(MACH_MSG_TYPE_MAKE_SEND_ONCE, 0), sizeof m, port, MACH_PORT_NULL, MACH_PORT_NULL, 0};
        if (mach_msg(&m, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof m, 0, MACH_PORT_NULL, 0, MACH_PORT_NULL) != KERN_SUCCESS)
            mach_msg_destroy(&m);
        struct kevent event;
        int n;
        while ((n = kevent(queue, NULL, 0, &event, 1, NULL)) < 0 && errno == EINTR)
            ;
        if (n < 1)
            break;
        if (event.flags & EV_EOF)
            break; /* the server has gone */
    }
    close(queue);
    return NULL;
}

extern "C" CGError CGSGetEventPort(int connection, mach_port_t *port);
CGError
CGSGetEventPort(int connection, mach_port_t *port)
{
    static mach_port_t events;
    static dispatch_once_t once;
    if (!port)
        return kCGErrorIllegalArgument;
    if (!FWSConnect())
        return kCGErrorFailure;
    dispatch_once(&once, ^{
        mach_port_options_t options = {.flags = MPO_QLIMIT, .mpl = {.mpl_qlimit = 1}};
        pthread_t thread;
        if (mach_port_construct(mach_task_self(), &options, 0, &events) != KERN_SUCCESS)
            return;
        if (pthread_create(&thread, NULL, signal_port, (void *)(uintptr_t)events) == 0)
            pthread_detach(thread);
    });
    *port = events;
    return events ? kCGErrorSuccess : kCGErrorFailure;
}

/* Deliver events on the main run loop as they arrive. */
static void
deliver_pending(void *info)
{
    FWSEvent e;
    while (FWSNextEvent(&e, false))
        if (event_callback)
            event_callback(&e, event_info);
}

static void
readable(CFFileDescriptorRef fdref, CFOptionFlags flags, void *info)
{
    pthread_mutex_lock(&lock);
    /* A request made since the source fired may have read what woke it: don't block. */
    bool open = ws_fd >= 0;
    if (open) {
        char c;
        ssize_t n = recv(ws_fd, &c, 1, MSG_PEEK | MSG_DONTWAIT);
        open = n != 0;  /* 0: the server has gone */
        if (n > 0 && receive(NULL, false))
            drain(0, NULL);
    }
    pthread_mutex_unlock(&lock);
    deliver_pending(NULL);
    if (open)
        CFFileDescriptorEnableCallBacks(fdref, kCFFileDescriptorReadCallBack);
    else if (gone_callback)
        gone_callback();
}

FWS_EXPORT bool
FWSSetEventHandler(void (*callback)(const FWSEvent *, void *), void *info)
{
    if (!FWSConnect())
        return false;
    event_callback = callback;
    event_info = info;
    static CFFileDescriptorRef source;
    if (!source) {
        source = CFFileDescriptorCreate(NULL, ws_fd, false, readable, NULL);
        CFRunLoopSourceRef rls = CFFileDescriptorCreateRunLoopSource(NULL, source, 0);
        CFRunLoopAddSource(CFRunLoopGetMain(), rls, kCFRunLoopCommonModes);
        CFRelease(rls);
        CFFileDescriptorEnableCallBacks(source, kCFFileDescriptorReadCallBack);
        CFRunLoopSourceContext ctx = {};
        ctx.perform = deliver_pending;
        pending_source = CFRunLoopSourceCreate(NULL, 0, &ctx);
        CFRunLoopAddSource(CFRunLoopGetMain(), pending_source, kCFRunLoopCommonModes);
    }
    return true;
}

#pragma mark - CoreGraphics' display API

CGDirectDisplayID
CGMainDisplayID(void)
{
    FWSDisplayInfo d;
    return FWSGetDisplayInfo(&d) ? d.display : 1;
}

CGError
CGGetActiveDisplayList(uint32_t max, CGDirectDisplayID *displays, uint32_t *count)
{
    FWSDisplayInfo d;
    bool ok = FWSGetDisplayInfo(&d);
    if (count)
        *count = ok ? 1 : 0;
    if (ok && displays && max >= 1)
        displays[0] = d.display;
    return kCGErrorSuccess;
}

CGError
CGGetOnlineDisplayList(uint32_t max, CGDirectDisplayID *displays, uint32_t *count)
{
    return CGGetActiveDisplayList(max, displays, count);
}

CGError
CGGetDisplaysWithPoint(CGPoint point, uint32_t max, CGDirectDisplayID *displays, uint32_t *count)
{
    FWSDisplayInfo d;
    bool in = FWSGetDisplayInfo(&d) && point.x >= 0 && point.y >= 0 && point.x < d.width && point.y < d.height;
    if (count)
        *count = in ? 1 : 0;
    if (in && displays && max)
        displays[0] = d.display;
    return kCGErrorSuccess;
}

CGError
CGGetDisplaysWithRect(CGRect rect, uint32_t max, CGDirectDisplayID *displays, uint32_t *count)
{
    FWSDisplayInfo d;
    bool in = FWSGetDisplayInfo(&d) && CGRectIntersectsRect(rect, CGRectMake(0, 0, d.width, d.height));
    if (count)
        *count = in ? 1 : 0;
    if (in && displays && max)
        displays[0] = d.display;
    return kCGErrorSuccess;
}

CGRect
CGDisplayBounds(CGDirectDisplayID display)
{
    FWSDisplayInfo d;
    if (!FWSGetDisplayInfo(&d) || display != d.display)
        return CGRectZero;
    return CGRectMake(0, 0, d.width, d.height);
}

size_t
CGDisplayPixelsWide(CGDirectDisplayID display)
{
    return (size_t)CGDisplayBounds(display).size.width;
}

size_t
CGDisplayPixelsHigh(CGDirectDisplayID display)
{
    return (size_t)CGDisplayBounds(display).size.height;
}

boolean_t CGDisplayIsMain(CGDirectDisplayID display) { return display == CGMainDisplayID(); }
boolean_t CGDisplayIsActive(CGDirectDisplayID display) { return display == CGMainDisplayID(); }
boolean_t CGDisplayIsOnline(CGDirectDisplayID display) { return display == CGMainDisplayID(); }
boolean_t CGDisplayIsBuiltin(CGDirectDisplayID display) { return display == CGMainDisplayID(); }
uint32_t CGDisplayUnitNumber(CGDirectDisplayID display) { return 0; }
uint32_t CGDisplayVendorNumber(CGDirectDisplayID display) { return 0; }
uint32_t CGDisplayModelNumber(CGDirectDisplayID display) { return 0; }
uint32_t CGDisplaySerialNumber(CGDirectDisplayID display) { return 0; }
double CGDisplayRotation(CGDirectDisplayID display) { return 0; }

CGSize
CGDisplayScreenSize(CGDirectDisplayID display)
{
    /* millimetres, at about 110 points per inch */
    CGRect b = CGDisplayBounds(display);
    return CGSizeMake(b.size.width / 110 * 25.4, b.size.height / 110 * 25.4);
}

CGError
CGDisplayMoveCursorToPoint(CGDirectDisplayID display, CGPoint point)
{
    FWSWarpCursor(point.x, point.y);
    return kCGErrorSuccess;
}

CGError
CGWarpMouseCursorPosition(CGPoint point)
{
    FWSWarpCursor(point.x, point.y);
    return kCGErrorSuccess;
}

CGError CGDisplayHideCursor(CGDirectDisplayID display) { FWSSetCursorVisible(false); return kCGErrorSuccess; }
CGError CGDisplayShowCursor(CGDirectDisplayID display) { FWSSetCursorVisible(true); return kCGErrorSuccess; }
CGError CGAssociateMouseAndMouseCursorPosition(boolean_t connected) { return kCGErrorSuccess; }

#pragma mark - Capturing and fading

/* Capturing a display (for full-screen use): granted. Finch has no shielding window
   yet, so apps draw at the shielding level themselves (CGShieldingWindowLevel). */
static bool captured;

CGError CGDisplayCapture(CGDirectDisplayID display) { captured = true; return kCGErrorSuccess; }
CGError CGDisplayCaptureWithOptions(CGDirectDisplayID display, CGCaptureOptions options) { captured = true; return kCGErrorSuccess; }
CGError CGDisplayRelease(CGDirectDisplayID display) { captured = false; return kCGErrorSuccess; }
CGError CGCaptureAllDisplays(void) { captured = true; return kCGErrorSuccess; }
CGError CGCaptureAllDisplaysWithOptions(CGCaptureOptions options) { captured = true; return kCGErrorSuccess; }
CGError CGReleaseAllDisplays(void) { captured = false; return kCGErrorSuccess; }
boolean_t CGDisplayIsCaptured(CGDirectDisplayID display) { return captured; }
CGWindowLevel CGShieldingWindowLevel(void) { return 2147483628; /* Apple's */ }
uint32_t CGShieldingWindowID(CGDirectDisplayID display) { return 0; }

/* Display fades: the window server doesn't fade the screen, so no reservation is free,
   as Apple's answers when it can't fade; apps go on without the fade. */
CGError
CGAcquireDisplayFadeReservation(CGDisplayReservationInterval seconds, CGDisplayFadeReservationToken *token)
{
    if (token)
        *token = kCGDisplayFadeReservationInvalidToken;
    return kCGErrorNoneAvailable;
}

CGError CGReleaseDisplayFadeReservation(CGDisplayFadeReservationToken token) { return kCGErrorSuccess; }

CGError
CGDisplayFade(CGDisplayFadeReservationToken token, CGDisplayFadeInterval duration, CGDisplayBlendFraction startBlend,
              CGDisplayBlendFraction endBlend, float redBlend, float greenBlend, float blueBlend, boolean_t synchronous)
{
    return token == kCGDisplayFadeReservationInvalidToken ? kCGErrorIllegalArgument : kCGErrorSuccess;
}

boolean_t CGDisplayFadeOperationInProgress(void) { return false; }

/* The configuration the user chose: the display has only ever had it. */
void CGRestorePermanentDisplayConfiguration(void) {}

#pragma mark - Display modes

/* A display's one mode: its size in points and pixels, and its refresh rate. */
struct CGDisplayMode {
    CGRuntimeBase base;
    size_t width, height, pixelWidth, pixelHeight;
    double refresh;
    int32_t ioModeID;
};

static CFStringRef
mode_desc(CFTypeRef cf)
{
    const CGDisplayMode *m = (const CGDisplayMode *)cf;
    return CFStringCreateWithFormat(NULL, NULL, CFSTR("<CGDisplayMode %p> [%zux%zu (%zux%zu pixels) @ %gHz]"), cf, m->width,
                                    m->height, m->pixelWidth, m->pixelHeight, m->refresh);
}

static Boolean
mode_equal(CFTypeRef a, CFTypeRef b)
{
    const CGDisplayMode *x = (const CGDisplayMode *)a, *y = (const CGDisplayMode *)b;
    return x->width == y->width && x->height == y->height && x->pixelWidth == y->pixelWidth &&
           x->pixelHeight == y->pixelHeight && x->refresh == y->refresh;
}

static const CGRuntimeClass mode_class = {
    0, "CGDisplayMode", NULL, NULL, NULL, mode_equal, NULL, NULL, mode_desc, NULL, NULL, 0,
};
static CFTypeID mode_type;

CFTypeID
CGDisplayModeGetTypeID(void)
{
    return CGTypeRegister(&mode_class, &mode_type);
}

CGDisplayModeRef
CGDisplayCopyDisplayMode(CGDirectDisplayID display)
{
    FWSDisplayInfo d;
    if (!FWSGetDisplayInfo(&d) || display != d.display)
        return NULL;
    CGDisplayMode *m = (CGDisplayMode *)CGTypeCreateInstance(CGDisplayModeGetTypeID(), sizeof(CGDisplayMode));
    m->width = (size_t)d.width;
    m->height = (size_t)d.height;
    m->pixelWidth = (size_t)(d.width * d.scale);
    m->pixelHeight = (size_t)(d.height * d.scale);
    m->refresh = d.refresh;
    m->ioModeID = 1;
    return m;
}

CFArrayRef
CGDisplayCopyAllDisplayModes(CGDirectDisplayID display, CFDictionaryRef options)
{
    CGDisplayModeRef m = CGDisplayCopyDisplayMode(display);
    if (!m)
        return NULL;
    CFArrayRef a = CFArrayCreate(NULL, (const void **)&m, 1, &kCFTypeArrayCallBacks);
    CFRelease(m);
    return a;
}

CGError
CGDisplaySetDisplayMode(CGDirectDisplayID display, CGDisplayModeRef mode, CFDictionaryRef options)
{
    CGDisplayModeRef current = CGDisplayCopyDisplayMode(display);
    bool same = current && mode && CFEqual(current, mode);
    if (current)
        CFRelease(current);
    return same ? kCGErrorSuccess : kCGErrorIllegalArgument;
}

CGDisplayModeRef CGDisplayModeRetain(CGDisplayModeRef mode) { return mode ? (CGDisplayModeRef)CFRetain(mode) : NULL; }
void CGDisplayModeRelease(CGDisplayModeRef mode) { if (mode) CFRelease(mode); }
size_t CGDisplayModeGetWidth(CGDisplayModeRef mode) { return mode ? mode->width : 0; }
size_t CGDisplayModeGetHeight(CGDisplayModeRef mode) { return mode ? mode->height : 0; }
size_t CGDisplayModeGetPixelWidth(CGDisplayModeRef mode) { return mode ? mode->pixelWidth : 0; }
size_t CGDisplayModeGetPixelHeight(CGDisplayModeRef mode) { return mode ? mode->pixelHeight : 0; }
double CGDisplayModeGetRefreshRate(CGDisplayModeRef mode) { return mode ? mode->refresh : 0; }
int32_t CGDisplayModeGetIODisplayModeID(CGDisplayModeRef mode) { return mode ? mode->ioModeID : 0; }
uint32_t CGDisplayModeGetIOFlags(CGDisplayModeRef mode) { return mode ? 0x7 /* valid, safe, default */ : 0; }
bool CGDisplayModeIsUsableForDesktopGUI(CGDisplayModeRef mode) { return mode != NULL; }

#pragma mark - The window list

static CFNumberRef
num(int64_t v)
{
    return CFNumberCreate(NULL, kCFNumberSInt64Type, &v);
}

static void
put(CFMutableDictionaryRef d, CFStringRef k, CFTypeRef v)
{
    if (v) {
        CFDictionarySetValue(d, k, v);
        CFRelease(v);
    }
}

CFArrayRef
CGWindowListCopyWindowInfo(CGWindowListOption option, CGWindowID relativeToWindow)
{
    uint32_t n;
    FWSWindowInfo *list = FWSCopyWindowList(&n);
    CFMutableArrayRef out = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    bool after = false, seen_relative = false;
    for (uint32_t i = 0; i < n; i++) {
        FWSWindowInfo &w = list[i];
        if ((option & kCGWindowListOptionOnScreenOnly) && !w.on_screen)
            continue;
        /* (the desktop picture and its icons) */
        if ((option & kCGWindowListExcludeDesktopElements) && w.level <= CGWindowLevelForKey(kCGDesktopIconWindowLevelKey))
            continue;
        if (option & kCGWindowListOptionIncludingWindow) {
            if (w.window != relativeToWindow)
                continue;
        }
        if (option & (kCGWindowListOptionOnScreenAboveWindow | kCGWindowListOptionOnScreenBelowWindow)) {
            if (w.window == relativeToWindow) {
                seen_relative = true;
                after = true;
                continue;
            }
            if ((option & kCGWindowListOptionOnScreenAboveWindow) && seen_relative)
                continue;
            if ((option & kCGWindowListOptionOnScreenBelowWindow) && !after)
                continue;
        }
        CFMutableDictionaryRef d = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks,
                                                             &kCFTypeDictionaryValueCallBacks);
        put(d, kCGWindowNumber, num(w.window));
        put(d, kCGWindowLayer, num(w.level));
        put(d, kCGWindowOwnerPID, num(w.pid));
        put(d, kCGWindowSharingState, num(w.flags & FWS_WINDOW_PRIVATE    ? kCGWindowSharingNone
                                       : w.flags & FWS_WINDOW_WRITABLE ? kCGWindowSharingReadWrite
                                                                       : kCGWindowSharingReadOnly));
        put(d, kCGWindowStoreType, num(kCGBackingStoreBuffered));
        put(d, kCGWindowMemoryUsage, num((int64_t)(w.frame.width * w.frame.height * 4)));
        CFNumberRef alpha = CFNumberCreate(NULL, kCFNumberDoubleType, &w.alpha);
        put(d, kCGWindowAlpha, alpha);
        put(d, kCGWindowBounds,
            CGRectCreateDictionaryRepresentation(CGRectMake(w.frame.x, w.frame.y, w.frame.width, w.frame.height)));
        put(d, kCGWindowOwnerName, CFStringCreateWithCString(NULL, w.owner, kCFStringEncodingUTF8));
        if (w.title[0])
            put(d, kCGWindowName, CFStringCreateWithCString(NULL, w.title, kCFStringEncodingUTF8));
        if (w.on_screen)
            CFDictionarySetValue(d, kCGWindowIsOnscreen, kCFBooleanTrue);
        CFArrayAppendValue(out, d);
        CFRelease(d);
    }
    free(list);
    return out;
}

CFArrayRef
CGWindowListCreate(CGWindowListOption option, CGWindowID relativeToWindow)
{
    CFArrayRef info = CGWindowListCopyWindowInfo(option, relativeToWindow);
    CFMutableArrayRef out = CFArrayCreateMutable(NULL, 0, NULL);
    for (CFIndex i = 0; i < CFArrayGetCount(info); i++) {
        CFNumberRef n = (CFNumberRef)CFDictionaryGetValue((CFDictionaryRef)CFArrayGetValueAtIndex(info, i), kCGWindowNumber);
        int64_t v;
        CFNumberGetValue(n, kCFNumberSInt64Type, &v);
        CFArrayAppendValue(out, (const void *)(uintptr_t)v);
    }
    CFRelease(info);
    return out;
}

CFArrayRef
CGWindowListCreateDescriptionFromArray(CFArrayRef windowArray)
{
    CFArrayRef all = CGWindowListCopyWindowInfo(kCGWindowListOptionAll, kCGNullWindowID);
    CFMutableArrayRef out = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    for (CFIndex i = 0; windowArray && i < CFArrayGetCount(windowArray); i++) {
        uintptr_t want = (uintptr_t)CFArrayGetValueAtIndex(windowArray, i);
        for (CFIndex k = 0; k < CFArrayGetCount(all); k++) {
            CFDictionaryRef d = (CFDictionaryRef)CFArrayGetValueAtIndex(all, k);
            int64_t v;
            CFNumberGetValue((CFNumberRef)CFDictionaryGetValue(d, kCGWindowNumber), kCFNumberSInt64Type, &v);
            if ((uintptr_t)v == want)
                CFArrayAppendValue(out, d);
        }
    }
    CFRelease(all);
    return out;
}

#define KEY(n) const CFStringRef n = CFSTR(#n);
extern "C" {
KEY(kCGWindowNumber)
KEY(kCGWindowStoreType)
KEY(kCGWindowLayer)
KEY(kCGWindowBounds)
KEY(kCGWindowSharingState)
KEY(kCGWindowAlpha)
KEY(kCGWindowOwnerPID)
KEY(kCGWindowMemoryUsage)
KEY(kCGWindowWorkspace)
KEY(kCGWindowOwnerName)
KEY(kCGWindowName)
KEY(kCGWindowIsOnscreen)
KEY(kCGWindowBackingLocationVideoMemory)
}

/* The window levels, by key: Apple's values (macOS 26.4). */
extern "C" CGWindowLevel
CGWindowLevelForKey(CGWindowLevelKey key)
{
    static const int32_t levels[] = {
        INT32_MIN,         /* base */
        -2147483643,       /* minimum */
        -2147483623,       /* desktop */
        -20,               /* backstop menu */
        0,                 /* normal */
        3,                 /* floating */
        3,                 /* torn-off menu */
        20,                /* dock */
        24,                /* main menu */
        25,                /* status */
        8,                 /* modal panel */
        101,               /* pop-up menu */
        500,               /* dragging */
        1000,              /* screen saver */
        2147483631,        /* maximum */
        102,               /* overlay */
        200,               /* help */
        19,                /* utility */
        -2147483603,       /* desktop icon */
        2147483630,        /* cursor */
        1500,              /* assistive tech high */
    };
    if ((int)key < 0 || (size_t)key >= sizeof levels / sizeof levels[0])
        return 999;
    return levels[key];
}
