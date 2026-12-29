/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-windowserver: Finch's window server (docs/design/WINDOWSERVER.md).
 * It keeps the windows apps create, composites their shared buffers into
 * the screen with Skia, draws the cursor, and routes input to the right
 * app. Frames go to a backend: the host viewer over TCP (input comes back
 * the same way), or none (headless, for tests: FWS_SNAPSHOT).
 *
 *   finch-windowserver [--size WxH] [--scale S] [--socket PATH] [--viewer PORT | --viewer-tty PATH | --headless]
 */
#define __STDC_WANT_LIB_EXT1__ 1 /* memset_s */
#include "FinchWSProtocol.h"
#include "../KeyLayouts/KeyLayouts.c"
#include "include/core/SkCanvas.h"
#include "include/core/SkImage.h"
#include "include/core/SkBlurTypes.h"
#include "include/core/SkMaskFilter.h"
#include "include/core/SkPaint.h"
#include "include/core/SkPath.h"
#include "include/core/SkPathBuilder.h"
#include "include/core/SkPixmap.h"
#include "include/core/SkRRect.h"
#include "system-display.h"
#include <pthread.h>
#include <strings.h>
#include <sys/stat.h>
#include <termios.h>
#include <zlib.h>
#include "include/core/SkSurface.h"
#include <algorithm>
#include <arpa/inet.h>
#include <deque>
#include <errno.h>
#include <stdarg.h>
#include <fcntl.h>
#include <map>
#include <math.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <string>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>
#include <vector>

static void
logf(const char *fmt, ...) __attribute__((format(printf, 1, 2)));

static void
logf(const char *fmt, ...)
{
    va_list ap;
    va_start(ap, fmt);
    fprintf(stderr, "finch-windowserver: ");
    vfprintf(stderr, fmt, ap);
    fprintf(stderr, "\n");
    va_end(ap);
}

/* Layer contexts shown by other processes: a thread of its own (contexts.cpp). */
void contexts_start(const char *socket_path);

/* Who may connect (system-display.h); the contexts' thread asks too. */
static struct finch_server_access access_now;
static pthread_mutex_t access_lock = PTHREAD_MUTEX_INITIALIZER;

bool
server_admits(uid_t uid)
{
    pthread_mutex_lock(&access_lock);
    bool ok = finch_server_admits(&access_now, uid);
    pthread_mutex_unlock(&access_lock);
    return ok;
}

/* Bytes that may be a password's keys are cleared when they're done with. */
namespace {
template <class T> struct Wiping {
    typedef T value_type;
    Wiping() = default;
    template <class U> Wiping(const Wiping<U> &) {}
    T *allocate(size_t n) { return (T *)malloc(n * sizeof(T)); }
    void deallocate(T *p, size_t n) { memset_s(p, n * sizeof(T), 0, n * sizeof(T)), free(p); }
    template <class U> bool operator==(const Wiping<U> &) const { return true; }
};
typedef std::vector<uint8_t, Wiping<uint8_t>> Bytes;
}  // namespace

/* The first `n` bytes are done with. */
static void
consume(Bytes &b, size_t n)
{
    size_t left = b.size() - n;
    memmove(b.data(), b.data() + n, left);
    if (n)
        memset_s(b.data() + left, n, 0, n);
    b.resize(left);
}

/* Seconds since the start of the system, less its sleep: the clock of NSProcessInfo's systemUptime,
   which events' timestamps are read against. */
static double
now(void)
{
    return (double)clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9;
}

#pragma mark - Shared memory

namespace {
struct Shm {
    int fd = -1;
    void *ptr = nullptr;
    size_t length = 0;
};
}  // namespace

static Shm
shm_create(size_t length)
{
    Shm s;
    char name[64];
    static unsigned counter;
    snprintf(name, sizeof name, "/fws.%d.%u", getpid(), counter++);
    s.fd = shm_open(name, O_RDWR | O_CREAT | O_EXCL, 0600);
    if (s.fd < 0)
        return s;
    shm_unlink(name);
    if (ftruncate(s.fd, (off_t)length) < 0) {
        close(s.fd);
        s.fd = -1;
        return s;
    }
    s.ptr = mmap(nullptr, length, PROT_READ | PROT_WRITE, MAP_SHARED, s.fd, 0);
    if (s.ptr == MAP_FAILED) {
        close(s.fd);
        s.fd = -1;
        s.ptr = nullptr;
        return s;
    }
    s.length = length; /* (new memory is clear) */
    return s;
}

static void
shm_free(Shm &s)
{
    if (s.ptr)
        munmap(s.ptr, s.length);
    if (s.fd >= 0)
        close(s.fd);
    s = Shm();
}

#pragma mark - State

namespace {
struct Client;

struct Window {
    uint32_t id;
    Client *owner;
    FWSRect frame;  /* points, global display coordinates */
    int32_t level = 0;
    uint32_t flags = 0;
    double alpha = 1;
    bool ordered = false;
    uint64_t order = 0;  /* higher is nearer the front within a level */
    std::string title;
    Shm buffer;          /* two frames, and which is whose (FWSFrames) */
    uint32_t pw = 0, ph = 0, bpr = 0;
    uint32_t told = 0;   /* the last frame the client's flushes told of */
    uint32_t taken = 0;  /* the frame being drawn from, between take_frame and leave_frame */

    FWSFrames *frames() const { return FWSWindowFrames(buffer.ptr, bpr, ph); }

    /* what the window had when it was resized, to show until the app has drawn the new size */
    Shm held;
    uint32_t held_pw = 0, held_ph = 0, held_bpr = 0, held_half = 0;

    /* an edge being dragged (FWS_SET_RESIZING) */
    FWSResizing limits = {};
    bool resizing = false;       /* until the app has answered the last of it */
    bool released = false, ended = false;  /* the button is up; and the app has been told */
    bool live = false;           /* the app is late: the screen shows `wanted`, not `frame` */
    uint32_t edges = 0;
    FWSRect wanted, asked_for;
    uint64_t resize_modifiers = 0;
    uint32_t asked = 0, answered = 0;
    double asked_at = 0;

    const FWSRect &shown() const { return live ? wanted : frame; }
};

struct Client {
    int fd;
    int32_t pid = 0;
    uid_t uid = 0;
    std::string name;
    uint32_t id;
    Bytes in;
    bool secure = false;   /* FWS_SECURE_INPUT */
    bool watches = false;  /* FWS_WATCH_WINDOWS */
    uint32_t roles = 0;    /* bits: 1 << FWS_ROLE_* */
    int32_t cursor = FWS_CURSOR_ARROW;
    sk_sp<SkImage> cursor_image;  /* FWS_CURSOR_IMAGE */
    double hot_x = 0, hot_y = 0;  /* its hot spot, points */
    bool cursor_hidden = false, hidden_until_moved = false;
};
}  // namespace

static uint32_t display_id = 1;
static double screen_w = 1280, screen_h = 800, scale = 2, refresh = 60;
static uint32_t pixel_w, pixel_h;
static std::map<uint32_t, Window *> windows;
static std::vector<Client *> clients;
static uint32_t next_window = FWS_DESKTOP_WINDOW + 1, next_client = 1;
static uint64_t order_counter = 1;
static Shm screen;  /* the composited frame, BGRA premultiplied */
static sk_sp<SkSurface> surface;
static SkIRect damage = SkIRect::MakeEmpty();
static double cursor_x = 100, cursor_y = 100;
static uint32_t capture_window, key_window, pointer_window;
static uint32_t resize_window;     /* the one whose edge is held */
static uint32_t edges_under;       /* the edges a press would take hold of here */
static uint32_t key_before;       /* what was key when a nonactivating panel took the keyboard */
static bool windows_changed;       /* for the clients that watch */
static std::vector<FWSGuide> guides;  /* over the windows, while one is dragged */
static Client *guides_owner;
static FWSInstruments instruments;    /* the Instrument Bar's ends of the menu bar */
static int32_t active_pid;
static uint64_t buttons_down;
static double last_click_time, last_click_x, last_click_y;
static uint32_t click_count;
static int viewer_listen = -1, viewer_fd = -1;
/* the viewer on a serial line (--viewer-tty): frames go out only once it has attached, deflated */
static bool viewer_tty = false, viewer_attached = true;

static void
damage_points(const FWSRect &r)
{
    SkRect pr = SkRect::MakeXYWH((float)(r.x * scale), (float)(r.y * scale), (float)(r.width * scale),
                                 (float)(r.height * scale));
    pr.outset(24 * (float)scale, 24 * (float)scale);  /* shadows */
    damage.join(pr.roundOut());
    damage.intersect(SkIRect::MakeWH((int)pixel_w, (int)pixel_h));
}

static void
damage_all(void)
{
    damage = SkIRect::MakeWH((int)pixel_w, (int)pixel_h);
}

/* The screen is locked: only the lock's own process has windows on it, and gets input. */
static bool locked;

static bool
is_lock(const Client *c)
{
    return c->roles & 1u << FWS_ROLE_LOCK;
}

/* Whose cursor it is: the client's whose window has the pointer (or had it when a button went down), or the
   active one's. */
static Client *
cursor_client(void)
{
    if (locked) {
        for (Client *c : clients)
            if (is_lock(c))
                return c;
        return nullptr;
    }
    auto w = windows.find(capture_window);
    if (w == windows.end())
        w = windows.find(pointer_window);
    if (w != windows.end())
        return w->second->owner;
    for (Client *c : clients)
        if (c->pid == active_pid)
            return c;
    return nullptr;
}

/* (24 points beyond this are damaged as well, for shadows: more than the shapes need) */
static void
damage_cursor(void)
{
    FWSRect r = {cursor_x, cursor_y, 1, 1};
    if (Client *c = cursor_client(); c && c->cursor == FWS_CURSOR_IMAGE && c->cursor_image) {
        r = {cursor_x - c->hot_x, cursor_y - c->hot_y, c->cursor_image->width() / scale, c->cursor_image->height() / scale};
        damage_points({cursor_x, cursor_y, 1, 1}); /* (over an edge it is an arrow) */
    }
    damage_points(r);
}

/* Windows from the back to the front. */
static std::vector<Window *>
stacking(void)
{
    std::vector<Window *> out;
    for (auto &kv : windows)
        if (kv.second->ordered)
            out.push_back(kv.second);
    std::sort(out.begin(), out.end(), [](Window *a, Window *b) {
        return a->level != b->level ? a->level < b->level : a->order < b->order;
    });
    return out;
}

#pragma mark - Compositing

static int32_t
edge_cursor(uint32_t edges)
{
    bool left = edges & FWS_EDGE_LEFT, right = edges & FWS_EDGE_RIGHT, top = edges & FWS_EDGE_TOP, bottom = edges & FWS_EDGE_BOTTOM;
    if ((left && top) || (right && bottom))
        return FWS_CURSOR_RESIZE_DOWN_RIGHT;
    if ((right && top) || (left && bottom))
        return FWS_CURSOR_RESIZE_UP_RIGHT;
    return left || right ? FWS_CURSOR_RESIZE_LEFT_RIGHT : FWS_CURSOR_RESIZE_UP_DOWN;
}

/* A cursor's outline in black on white, or filled; in points, its hot spot at the origin. */
static void
cursor_line(SkCanvas *c, const SkPath &p, float width = 1.2f)
{
    SkPaint paint;
    paint.setAntiAlias(true);
    paint.setStyle(SkPaint::kStroke_Style);
    paint.setStrokeCap(SkPaint::kRound_Cap);
    paint.setStrokeJoin(SkPaint::kRound_Join);
    paint.setStrokeWidth(width + 1.8f);
    paint.setColor(SK_ColorWHITE);
    c->drawPath(p, paint);
    paint.setStrokeWidth(width);
    paint.setColor(SK_ColorBLACK);
    c->drawPath(p, paint);
}

static void
cursor_shape(SkCanvas *c, const SkPath &p, SkColor inside, SkColor outside, float width)
{
    SkPaint paint;
    paint.setAntiAlias(true);
    paint.setStyle(SkPaint::kStroke_Style);
    paint.setStrokeJoin(SkPaint::kRound_Join);
    paint.setStrokeWidth(2 * width);
    paint.setColor(outside);
    c->drawPath(p, paint);
    paint.setStyle(SkPaint::kFill_Style);
    paint.setColor(inside);
    c->drawPath(p, paint);
}

/* What an arrow carries at its lower right: a disc of a colour with a sign. */
static void
cursor_badge(SkCanvas *c, SkColor colour, const SkPath &sign)
{
    SkPaint paint;
    paint.setAntiAlias(true);
    paint.setColor(SK_ColorWHITE);
    c->drawCircle(17, 17, 6.6f, paint);
    paint.setColor(colour);
    c->drawCircle(17, 17, 5.6f, paint);
    paint.setStyle(SkPaint::kStroke_Style);
    paint.setStrokeCap(SkPaint::kRound_Cap);
    paint.setStrokeWidth(1.5f);
    paint.setColor(SK_ColorWHITE);
    c->drawPath(sign, paint);
}

static void
draw_shape(SkCanvas *c, int32_t shape)
{
    SkPathBuilder b;
    switch (shape) {
    case FWS_CURSOR_IBEAM_VERTICAL:
        c->rotate(90);
        [[fallthrough]];
    case FWS_CURSOR_IBEAM:
        b.moveTo(-3, -8).lineTo(3, -8).moveTo(0, -8).lineTo(0, 8).moveTo(-3, 8).lineTo(3, 8);
        cursor_line(c, b.snapshot());
        return;
    case FWS_CURSOR_CROSSHAIR:
        b.moveTo(-9, 0).lineTo(9, 0).moveTo(0, -9).lineTo(0, 9);
        cursor_line(c, b.snapshot(), 1);
        return;
    case FWS_CURSOR_RESIZE_LEFT_RIGHT:
    case FWS_CURSOR_RESIZE_UP_DOWN:
    case FWS_CURSOR_RESIZE_DOWN_RIGHT:
    case FWS_CURSOR_RESIZE_UP_RIGHT:
        /* two arrow heads on a shaft, turned */
        c->rotate(shape == FWS_CURSOR_RESIZE_LEFT_RIGHT ? 0 : shape == FWS_CURSOR_RESIZE_UP_DOWN ? 90
                  : shape == FWS_CURSOR_RESIZE_DOWN_RIGHT ? 45 : -45);
        b.moveTo(-9, 0).lineTo(-4, -4.5f).lineTo(-4, -1).lineTo(4, -1).lineTo(4, -4.5f).lineTo(9, 0).lineTo(4, 4.5f)
            .lineTo(4, 1).lineTo(-4, 1).lineTo(-4, 4.5f).close();
        cursor_shape(c, b.snapshot(), SK_ColorBLACK, SK_ColorWHITE, 1.2f);
        return;
    case FWS_CURSOR_ZOOM_IN:
    case FWS_CURSOR_ZOOM_OUT: {
        SkPaint glass;
        glass.setAntiAlias(true);
        glass.setColor(SkColorSetARGB(0x90, 0xff, 0xff, 0xff));
        c->drawCircle(0, 0, 6.5f, glass);
        b.addCircle(0, 0, 6.5f).moveTo(4.8f, 4.8f).lineTo(10, 10);
        cursor_line(c, b.detach(), 1.8f);
        b.moveTo(-3, 0).lineTo(3, 0);
        if (shape == FWS_CURSOR_ZOOM_IN)
            b.moveTo(0, -3).lineTo(0, 3);
        cursor_line(c, b.snapshot(), 1.2f);
        return;
    }
    case FWS_CURSOR_POINTING_HAND:
        /* the forefinger's tip is the hot spot */
        b.moveTo(-1.8f, 1.5f).quadTo(-1.8f, -0.4f, 0, -0.4f).quadTo(1.8f, -0.4f, 1.8f, 1.5f).lineTo(1.8f, 7)
            .quadTo(3.6f, 5.8f, 5, 7.4f).quadTo(6.8f, 6.6f, 8, 8.2f).quadTo(10.6f, 7.8f, 10.6f, 10.4f).lineTo(10.6f, 13)
            .quadTo(10.4f, 16, 8.6f, 18.4f).lineTo(0.2f, 18.4f).quadTo(-2.4f, 15, -5.6f, 11.4f).quadTo(-6, 9, -3.6f, 9.6f)
            .lineTo(-1.8f, 11).close();
        cursor_shape(c, b.snapshot(), SK_ColorWHITE, SK_ColorBLACK, 0.9f);
        return;
    case FWS_CURSOR_OPEN_HAND:
        for (int i = 0; i < 4; i++) {
            static const float top[4] = {-6.5f, -8.5f, -8.2f, -6};
            b.addRRect(SkRRect::MakeRectXY(SkRect::MakeLTRB(-5.2f + 3 * i, top[i], -2.4f + 3 * i, 3), 1.4f, 1.4f));
        }
        b.moveTo(-5.2f, 0).lineTo(6.6f, 0).lineTo(6.4f, 5).quadTo(5.6f, 9, 2.6f, 9).lineTo(-1.6f, 9).quadTo(-4, 8, -8.6f, 1.6f)
            .quadTo(-8.4f, -0.4f, -6.4f, 0.4f).lineTo(-5.2f, 1.6f).close();
        cursor_shape(c, b.snapshot(), SK_ColorWHITE, SK_ColorBLACK, 0.9f);
        return;
    case FWS_CURSOR_CLOSED_HAND:
        b.addRRect(SkRRect::MakeRectXY(SkRect::MakeLTRB(-6.6f, -4, 6.6f, 8), 3.2f, 3.2f));
        cursor_shape(c, b.detach(), SK_ColorWHITE, SK_ColorBLACK, 0.9f);
        b.moveTo(-3, -3.4f).lineTo(-3, 0).moveTo(0, -3.4f).lineTo(0, 0).moveTo(3, -3.4f).lineTo(3, 0);
        {
            SkPaint knuckles;
            knuckles.setAntiAlias(true);
            knuckles.setStyle(SkPaint::kStroke_Style);
            knuckles.setStrokeWidth(0.9f);
            c->drawPath(b.snapshot(), knuckles);
        }
        return;
    default:
        break;
    }
    /* the arrow, and what it may carry */
    b.moveTo(0, 0).lineTo(0, 17).lineTo(4.2f, 13).lineTo(7, 19.5f).lineTo(9.5f, 18.5f).lineTo(6.8f, 12.2f).lineTo(12, 12).close();
    SkPath arrow = b.detach();
    SkPaint p;
    p.setAntiAlias(true);
    p.setColor(SK_ColorBLACK);
    c->drawPath(arrow, p);
    p.setStyle(SkPaint::kStroke_Style);
    p.setStrokeWidth(1.2f);
    p.setColor(SK_ColorWHITE);
    c->drawPath(arrow, p);
    if (shape == FWS_CURSOR_DRAG_COPY) {
        b.moveTo(14, 17).lineTo(20, 17).moveTo(17, 14).lineTo(17, 20);
        cursor_badge(c, SkColorSetRGB(0x3d, 0x70, 0x58), b.snapshot());
    } else if (shape == FWS_CURSOR_DRAG_LINK) {
        b.moveTo(14.4f, 19.4f).quadTo(14.4f, 15.4f, 19.4f, 15.4f).moveTo(17.4f, 13.4f).lineTo(19.6f, 15.4f).lineTo(17.4f, 17.4f);
        cursor_badge(c, SkColorSetRGB(0x24, 0x29, 0x25), b.snapshot());
    } else if (shape == FWS_CURSOR_NOT_ALLOWED) {
        b.addCircle(17, 17, 3.4f).moveTo(14.6f, 14.6f).lineTo(19.4f, 19.4f);
        cursor_badge(c, SkColorSetRGB(0xa8, 0x3a, 0x32), b.snapshot());
    } else if (shape == FWS_CURSOR_DISAPPEARING) {
        b.moveTo(14.8f, 14.8f).lineTo(19.2f, 19.2f).moveTo(19.2f, 14.8f).lineTo(14.8f, 19.2f);
        cursor_badge(c, SkColorSetRGB(0x6b, 0x70, 0x6b), b.snapshot());
    } else if (shape == FWS_CURSOR_CONTEXTUAL_MENU) {
        SkRect r = SkRect::MakeXYWH(13, 8, 10, 12);
        p.setStyle(SkPaint::kFill_Style);
        c->drawRoundRect(r, 1.5f, 1.5f, p);
        p.setStyle(SkPaint::kStroke_Style);
        p.setStrokeWidth(1);
        p.setColor(SK_ColorBLACK);
        c->drawRoundRect(r, 1.5f, 1.5f, p);
        for (float y = 11; y < 19; y += 3)
            c->drawLine(15, y, 21, y, p);
    }
}

static void
draw_cursor(SkCanvas *c)
{
    /* over an edge that can be dragged, or dragging one, the pointer says which way it goes */
    auto held = windows.find(resize_window);
    uint32_t edges = held != windows.end() ? held->second->edges : edges_under;
    Client *whose = cursor_client();
    if (!edges && whose && (whose->cursor_hidden || whose->hidden_until_moved))
        return;
    int32_t shape = edges ? edge_cursor(edges) : whose ? whose->cursor : FWS_CURSOR_ARROW;
    if (shape == FWS_CURSOR_IMAGE && whose->cursor_image) {
        c->drawImage(whose->cursor_image, (float)round((cursor_x - whose->hot_x) * scale), (float)round((cursor_y - whose->hot_y) * scale));
        return;
    }
    c->save();
    c->scale((float)scale, (float)scale);
    c->translate((float)cursor_x, (float)cursor_y);
    draw_shape(c, shape);
    c->restore();
}

/*
 * Fieldwork (docs/design/FIELDWORK.md), unless FINCH_THEME is Classic: a chalk
 * desktop, and windows with 6-point top corners and 2-point bottom ones, a
 * structural outline, and a shallow shadow (about two millimetres above the desk).
 */
static bool
fieldwork(void)
{
    static int on = -1;
    if (on < 0) {
        const char *t = getenv("FINCH_THEME");
        on = !(t && !strcasecmp(t, "Classic"));
    }
    return on;
}

/* Night: as the login window and the Instrument Bar say (the user's AppleInterfaceStyle); until
   then, FINCH_APPEARANCE. */
static int night_now = -1;

static bool
night(void)
{
    if (night_now < 0) {
        const char *a = getenv("FINCH_APPEARANCE");
        night_now = a && !strcasecmp(a, "Night");
    }
    return night_now;
}

static SkRRect
window_shape(const SkRect &r, uint32_t flags)
{
    float s = (float)scale;
    float top = (flags & FWS_WINDOW_TITLED) ? 6 * s : 4 * s, bottom = (flags & FWS_WINDOW_TITLED) ? 2 * s : 4 * s;
    SkVector radii[4] = {{top, top}, {top, top}, {bottom, bottom}, {bottom, bottom}};
    SkRRect rr;
    rr.setRectRadii(r, radii);
    return rr;
}

/* Writes all of a buffer to a file (the viewer's serial line: not a socket). */
static bool
write_all(int fd, const void *buf, size_t len)
{
    size_t done = 0;
    while (done < len) {
        ssize_t n = write(fd, (const char *)buf + done, len - done);
        if (n < 0 && (errno == EINTR || errno == EAGAIN))
            continue;
        if (n <= 0)
            return false;
        done += (size_t)n;
    }
    return true;
}

/* A damaged rect to the viewer on a serial line: its rows deflated, written in full. */
static void
send_deflated_frame(SkIRect rect)
{
    size_t stride = (size_t)pixel_w * 4, row = (size_t)rect.width() * 4;
    std::vector<uint8_t> raw(row * (size_t)rect.height());
    for (int y = 0; y < rect.height(); y++)
        memcpy(raw.data() + (size_t)y * row, (uint8_t *)screen.ptr + (size_t)(rect.y() + y) * stride + (size_t)rect.x() * 4,
               row);
    z_stream z = {};
    if (deflateInit2(&z, 1, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY) != Z_OK)
        return;
    std::vector<uint8_t> packed(deflateBound(&z, (uLong)raw.size()));
    z.next_in = raw.data(), z.avail_in = (uInt)raw.size();
    z.next_out = packed.data(), z.avail_out = (uInt)packed.size();
    deflate(&z, Z_FINISH);
    size_t size = packed.size() - z.avail_out;
    deflateEnd(&z);
    FWSViewerHeader h = {FWS_VIEWER_FRAME_DEFLATED, (uint32_t)(sizeof(FWSViewerFrame) + size)};
    FWSViewerFrame f = {(uint32_t)rect.x(), (uint32_t)rect.y(), (uint32_t)rect.width(), (uint32_t)rect.height()};
    write_all(viewer_fd, &h, sizeof h);
    write_all(viewer_fd, &f, sizeof f);
    write_all(viewer_fd, packed.data(), size);
}

/* The desktop's colour. */
static void
draw_desktop(SkCanvas *c)
{
    SkPaint bg;
    bg.setColor(!fieldwork() ? SkColorSetRGB(0x2b, 0x3a, 0x4a)
                : night() ? SkColorSetRGB(0x18, 0x1d, 0x1c) : SkColorSetRGB(0xf0, 0xef, 0xe9));
    c->drawPaint(bg);
}

static bool
in_reach(const Window *w)
{
    return !locked || is_lock(w->owner);
}

/* A window's last frame is the server's to read until it leaves it. */
static void
take_frame(Window *w)
{
    if (!w->buffer.ptr)
        return;
    w->taken = FWSFrameTake(w->frames());
    if (w->taken)
        shm_free(w->held);
}

static void
leave_frame(Window *w)
{
    if (w->buffer.ptr)
        FWSFrameLeave(w->frames());
}

/* A window (its frame taken) at its place on the screen (pixels), with its shadow unless asked
   not to; only if it reaches the region (pixels) that's being drawn. */
static void
draw_window(SkCanvas *c, Window *w, SkIRect region, bool shadow = true)
{
    if (!w->buffer.ptr)
        return;
    /* the last picture there is; on the way to another size, it may not be the window's size */
    bool held = w->held.ptr && !w->taken;
    uint32_t pw = held ? w->held_pw : w->pw, ph = held ? w->held_ph : w->ph, bpr = held ? w->held_bpr : w->bpr;
    const uint8_t *pixels = held ? (const uint8_t *)w->held.ptr + (size_t)w->held_half * bpr * ph
                                 : (const uint8_t *)w->buffer.ptr + (size_t)(w->taken & 1) * bpr * ph;
    const FWSRect &f = w->shown();
    bool other_size = held || w->live;
    SkRect dst = SkRect::MakeXYWH((float)(f.x * scale), (float)(f.y * scale),
                                  other_size ? (float)ceil(f.width * scale) : (float)pw,
                                  other_size ? (float)ceil(f.height * scale) : (float)ph);
    if (!SkRect::Make(region).intersects(dst.makeOutset(40, 40)))
        return;
    bool shaped = fieldwork() && (w->flags & FWS_WINDOW_SHADOW);
    if (shaped && shadow) {
        /* a close contact shadow and a soft ambient one */
        SkRRect shape = window_shape(dst, w->flags);
        SkPaint ambient;
        ambient.setColor(SkColorSetARGB((U8CPU)(34 * w->alpha), 0x24, 0x29, 0x25));
        ambient.setMaskFilter(SkMaskFilter::MakeBlur(kNormal_SkBlurStyle, 8 * (float)scale));
        SkRRect a = shape;
        a.offset(0, 3 * (float)scale);
        c->drawRRect(a, ambient);
        SkPaint contact;
        contact.setColor(SkColorSetARGB((U8CPU)(46 * w->alpha), 0x24, 0x29, 0x25));
        contact.setMaskFilter(SkMaskFilter::MakeBlur(kNormal_SkBlurStyle, 1.5f * (float)scale));
        SkRRect k = shape;
        k.offset(0, 1 * (float)scale);
        c->drawRRect(k, contact);
    } else if ((w->flags & FWS_WINDOW_SHADOW) && shadow) {
        SkPaint sp;
        sp.setColor(SkColorSetARGB((U8CPU)(90 * w->alpha), 0, 0, 0));
        sp.setMaskFilter(SkMaskFilter::MakeBlur(kNormal_SkBlurStyle, 9 * (float)scale));
        c->drawRRect(SkRRect::MakeRectXY(dst.makeOffset(0, 6 * (float)scale), 10 * (float)scale, 10 * (float)scale), sp);
    }
    SkImageInfo info = SkImageInfo::Make((int)pw, (int)ph, kBGRA_8888_SkColorType,
                                         (w->flags & FWS_WINDOW_OPAQUE) ? kOpaque_SkAlphaType : kPremul_SkAlphaType);
    sk_sp<SkImage> img = SkImages::RasterFromPixmap(SkPixmap(info, pixels, bpr), nullptr, nullptr);
    SkPaint wp;
    wp.setAlphaf((float)w->alpha);
    auto picture = [&] {
        if (other_size && (w->flags & FWS_WINDOW_OPAQUE) && (dst.width() > (float)pw || dst.height() > (float)ph)) {
            /* what the app hasn't drawn yet, in the colour it has near its bottom right corner */
            uint32_t inset = std::min({(uint32_t)(8 * scale), pw - 1, ph - 1});
            const uint8_t *p = pixels + (size_t)(ph - 1 - inset) * bpr + (size_t)(pw - 1 - inset) * 4;
            SkPaint fill;
            fill.setColor(SkColorSetARGB((U8CPU)(255 * w->alpha), p[2], p[1], p[0]));
            c->save();
            c->clipRect(SkRect::MakeXYWH(dst.x(), dst.y(), (float)pw, (float)ph), SkClipOp::kDifference);
            c->drawRect(dst, fill);
            c->restore();
            /* (beside it, each row goes on as it ends: the title bar is one) */
            float beside = dst.width() - (float)pw;
            if (beside > 0)
                c->drawImageRect(img, SkRect::MakeXYWH((float)pw - 1, 0, 1, (float)ph),
                                 SkRect::MakeXYWH(dst.x() + (float)pw, dst.y(), beside, (float)ph), SkSamplingOptions(), &wp,
                                 SkCanvas::kStrict_SrcRectConstraint);
        }
        c->drawImage(img, dst.x(), dst.y(), SkSamplingOptions(), &wp);
    };
    if (shaped) {
        SkRRect shape = window_shape(dst, w->flags);
        c->save();
        c->clipRRect(shape, true);
        picture();
        c->restore();
        /* the structural outline: one device pixel, just inside the edge */
        SkPaint outline;
        outline.setAntiAlias(true);
        outline.setStyle(SkPaint::kStroke_Style);
        outline.setStrokeWidth(1);
        outline.setColor(night() ? SkColorSetARGB((U8CPU)(0xa0 * w->alpha), 0, 0, 0)
                                 : SkColorSetARGB((U8CPU)(0x40 * w->alpha), 0x24, 0x29, 0x25));
        SkRRect in = shape;
        in.inset(0.5f, 0.5f);
        c->drawRRect(in, outline);
    } else {
        c->save();
        c->clipRect(dst);
        picture();
        c->restore();
    }
}

/* Alignment guides (a hairline in the accent) and layout zones (outlined; the one a window
   would take is filled). */
static void
draw_guides(SkCanvas *c)
{
    SkColor accent = night() ? SkColorSetRGB(0x8d, 0xd5, 0xa0) : SkColorSetRGB(0x3d, 0x70, 0x58);
    float s = (float)scale;
    for (const FWSGuide &g : guides) {
        SkRect r = SkRect::MakeXYWH((float)g.rect.x * s, (float)g.rect.y * s, (float)g.rect.width * s, (float)g.rect.height * s);
        SkPaint p;
        p.setAntiAlias(true);
        if (g.kind == FWS_GUIDE_LINE) {
            p.setColor(accent);
            c->drawRect(r, p);
            continue;
        }
        bool lit = g.kind == FWS_GUIDE_ZONE_LIT;
        SkRRect rr = SkRRect::MakeRectXY(r, 3 * s, 3 * s);
        p.setColor(SkColorSetA(accent, lit ? 0x40 : 0x10));
        c->drawRRect(rr, p);
        p.setStyle(SkPaint::kStroke_Style);
        p.setStrokeWidth((lit ? 2 : 1) * s);
        p.setColor(SkColorSetA(accent, lit ? 0xff : 0x90));
        rr.inset(p.getStrokeWidth() / 2, p.getStrokeWidth() / 2);
        c->drawRRect(rr, p);
    }
}

static void
damage_guides(void)
{
    for (const FWSGuide &g : guides)
        damage_points(g.rect);
}

/* What the screen shows, in part of it (pixels); a picture of it leaves the private windows out. */
static void
draw_screen(SkCanvas *c, SkIRect part, bool secrets)
{
    draw_desktop(c);
    for (Window *w : stacking()) {
        if (!in_reach(w) || (!secrets && (w->flags & FWS_WINDOW_PRIVATE)))
            continue;
        /* (composite has taken the frames that are for the screen, to know what changed) */
        if (!secrets)
            take_frame(w);
        draw_window(c, w, part);
        leave_frame(w);
    }
    if (!locked)
        draw_guides(c);
    draw_cursor(c);
}

static void
composite(void)
{
    if (damage.isEmpty())
        return;
    std::vector<Window *> shown = stacking();
    for (Window *w : shown) {
        take_frame(w);
        /* a frame whose flush is still to be read: what it changed isn't known, and part of it
           would show next to the last one's */
        if (w->buffer.ptr && w->taken != w->told)
            damage_points(w->shown());
    }
    SkCanvas *c = surface->getCanvas();
    c->save();
    c->clipRect(SkRect::Make(damage));
    draw_screen(c, damage, true);
    for (Window *w : shown)
        leave_frame(w);
    c->restore();
    /* to the viewer */
    if (viewer_fd >= 0 && viewer_attached && viewer_tty) {
        send_deflated_frame(damage);
    } else if (viewer_fd >= 0 && viewer_attached) {
        FWSViewerHeader h = {FWS_VIEWER_FRAME, (uint32_t)(sizeof(FWSViewerFrame) + 4 * damage.width() * damage.height())};
        FWSViewerFrame f = {(uint32_t)damage.x(), (uint32_t)damage.y(), (uint32_t)damage.width(), (uint32_t)damage.height()};
        std::vector<uint8_t> out(sizeof h + h.length);
        memcpy(out.data(), &h, sizeof h);
        memcpy(out.data() + sizeof h, &f, sizeof f);
        uint8_t *rows = out.data() + sizeof h + sizeof f;
        size_t stride = (size_t)pixel_w * 4;
        for (int y = 0; y < damage.height(); y++)
            memcpy(rows + (size_t)y * damage.width() * 4,
                   (uint8_t *)screen.ptr + (size_t)(damage.y() + y) * stride + (size_t)damage.x() * 4,
                   (size_t)damage.width() * 4);
        size_t sent = 0;
        while (sent < out.size()) {
            ssize_t n = write(viewer_fd, out.data() + sent, out.size() - sent);
            if (n <= 0) {
                if (n < 0 && errno == EINTR)
                    continue;
                logf("viewer gone");
                close(viewer_fd);
                viewer_fd = -1;
                break;
            }
            sent += (size_t)n;
        }
    }
    damage = SkIRect::MakeEmpty();
}

#pragma mark - Sending

static bool
send_all(int fd, const void *buf, size_t len, int pass_fd = -1)
{
    struct msghdr msg = {};
    struct iovec iov = {(void *)buf, len};
    msg.msg_iov = &iov;
    msg.msg_iovlen = 1;
    char control[CMSG_SPACE(sizeof(int))];
    if (pass_fd >= 0) {
        memset(control, 0, sizeof control);
        msg.msg_control = control;
        msg.msg_controllen = sizeof control;
        struct cmsghdr *cm = CMSG_FIRSTHDR(&msg);
        cm->cmsg_level = SOL_SOCKET;
        cm->cmsg_type = SCM_RIGHTS;
        cm->cmsg_len = CMSG_LEN(sizeof(int));
        memcpy(CMSG_DATA(cm), &pass_fd, sizeof(int));
    }
    size_t done = 0;
    while (done < len) {
        ssize_t n = sendmsg(fd, &msg, 0);
        if (n < 0 && errno == EINTR)
            continue;
        if (n <= 0)
            return false;
        done += (size_t)n;
        iov.iov_base = (char *)buf + done;
        iov.iov_len = len - done;
        msg.msg_control = nullptr;
        msg.msg_controllen = 0;
    }
    return true;
}

static void
send_message(Client *c, uint32_t type, uint32_t serial, uint32_t window, const void *body, size_t size, int pass_fd = -1)
{
    Bytes buf(sizeof(FWSHeader) + size);
    FWSHeader h = {type, (uint32_t)size, serial, window};
    memcpy(buf.data(), &h, sizeof h);
    if (size)
        memcpy(buf.data() + sizeof h, body, size);
    send_all(c->fd, buf.data(), buf.size(), pass_fd);
}

static void
send_buffer(Client *c, uint32_t serial, Window *w)
{
    FWSBuffer b = {w->id, w->pw, w->ph, w->bpr, w->buffer.length};
    send_message(c, FWS_REPLY, serial, w->id, &b, sizeof b, w->buffer.fd);
}

static FWSDisplayInfo
display_info(Client *c)
{
    FWSDisplayInfo d = {c ? c->id : 0, display_id, screen_w, screen_h, scale, refresh};
    return d;
}

#pragma mark - Windows

static bool
allocate_buffer(Window *w)
{
    uint32_t pw = (uint32_t)std::max(1.0, ceil(w->frame.width * scale));
    uint32_t ph = (uint32_t)std::max(1.0, ceil(w->frame.height * scale));
    uint32_t bpr = (pw * 4 + 63) & ~63u;
    Shm s = shm_create((size_t)FWSWindowMemory(bpr, ph));
    if (!s.ptr)
        return false;
    if (w->ordered && w->buffer.ptr && w->frames()->last) {
        shm_free(w->held);
        w->held = w->buffer;
        w->held_pw = w->pw, w->held_ph = w->ph, w->held_bpr = w->bpr, w->held_half = w->frames()->last & 1;
        w->buffer = Shm();
    }
    shm_free(w->buffer);
    w->buffer = s;
    w->pw = pw, w->ph = ph, w->bpr = bpr, w->told = 0;
    return true;
}

/* The key window goes: after a nonactivating panel, the keyboard is the active app's window's again. */
static void
give_key_back(Window *w)
{
    if (key_window != w->id)
        return;
    key_window = (w->flags & FWS_WINDOW_NONACTIVATING) && key_before != w->id && windows.count(key_before) ? key_before : 0;
}

static void
destroy_window(Window *w)
{
    if (w->ordered)
        damage_points(w->shown());
    if (capture_window == w->id)
        capture_window = 0;
    give_key_back(w);
    if (pointer_window == w->id)
        pointer_window = 0;
    if (resize_window == w->id)
        resize_window = 0;
    windows_changed |= w->ordered;
    shm_free(w->buffer);
    shm_free(w->held);
    windows.erase(w->id);
    delete w;
}

static Window *
find_window(Client *c, uint32_t id)
{
    auto it = windows.find(id);
    return it != windows.end() && it->second->owner == c ? it->second : nullptr;
}

/* (asked: by FWS_ACTIVATE_APP, not by a click or a key window) */
static void
set_active(int32_t pid, bool asked = false)
{
    if (pid == active_pid && !asked)
        return;
    windows_changed = true;
    for (Client *c : clients) {
        if (c->pid == active_pid || c->pid == pid) {
            FWSActivated a = {c->pid != pid ? 0 : asked ? 2 : 1};
            send_message(c, FWS_ACTIVATED, 0, 0, &a, sizeof a);
        }
    }
    active_pid = pid;
}

#pragma mark - Input

static Window *
window_at(double x, double y)
{
    std::vector<Window *> s = stacking();
    for (auto it = s.rbegin(); it != s.rend(); ++it) {
        Window *w = *it;
        if ((w->flags & FWS_WINDOW_IGNORES_MOUSE) || !in_reach(w))
            continue;
        const FWSRect &f = w->shown();
        if (x >= f.x && x < f.x + f.width && y >= f.y && y < f.y + f.height)
            return w;
    }
    return nullptr;
}

static void
deliver(Window *w, FWSEvent e)
{
    if (!w || !in_reach(w))
        return;
    e.window = w->id;
    e.x = e.screen_x - w->shown().x;
    e.y = e.screen_y - w->shown().y;
    send_message(w->owner, FWS_EVENT, 0, w->id, &e, sizeof e);
}

/*
 * Resizing by the edges. An edge can be taken hold of a few points outside the window and just
 * inside it; a corner is both its edges.
 */
static const double EDGE_OUT = 4, EDGE_IN = 3, CORNER = 14;
static const double LATE = 0.1; /* how long an app may take before its window goes on without it */

static uint32_t
edges_at(const Window *w, double x, double y)
{
    const FWSRect &f = w->shown();
    double l = x - f.x, r = f.x + f.width - x, t = y - f.y, b = f.y + f.height - y;
    if (l < -EDGE_OUT || r <= -EDGE_OUT || t < -EDGE_OUT || b <= -EDGE_OUT || !w->limits.edges)
        return 0;
    if (l >= EDGE_IN && r > EDGE_IN && t >= EDGE_IN && b > EDGE_IN)
        return 0;
    uint32_t e = 0;
    if (l < CORNER || r <= CORNER)
        e |= l < r ? FWS_EDGE_LEFT : FWS_EDGE_RIGHT;
    if (t < CORNER || b <= CORNER)
        e |= t < b ? FWS_EDGE_TOP : FWS_EDGE_BOTTOM;
    return e & w->limits.edges;
}

/* The window whose edge a press here takes hold of, or null: what's in front of it comes first. */
static Window *
edge_window(double x, double y, uint32_t *edges)
{
    std::vector<Window *> s = stacking();
    for (auto it = s.rbegin(); it != s.rend(); ++it) {
        Window *w = *it;
        if ((w->flags & FWS_WINDOW_IGNORES_MOUSE) || !in_reach(w))
            continue;
        if ((*edges = edges_at(w, x, y)))
            return w;
        const FWSRect &f = w->shown();
        if (x >= f.x && x < f.x + f.width && y >= f.y && y < f.y + f.height)
            return nullptr;
    }
    return nullptr;
}

static FWSRect resize_start;   /* the held window's frame, and the pointer, when it was taken hold of */
static double resize_x, resize_y;

/* The frame for the pointer's place. Option moves the opposite edge as well, Shift keeps the proportions. */
static FWSRect
resized_frame(const Window *w, uint64_t modifiers)
{
    const FWSRect &s = resize_start;
    const FWSResizing &l = w->limits;
    bool both = modifiers & 0x80000, same = modifiers & 0x20000;
    double dx = cursor_x - resize_x, dy = cursor_y - resize_y;
    if (w->edges & FWS_EDGE_LEFT)
        dx = -dx;
    if (w->edges & FWS_EDGE_TOP)
        dy = -dy;
    bool across = w->edges & (FWS_EDGE_LEFT | FWS_EDGE_RIGHT), up = w->edges & (FWS_EDGE_TOP | FWS_EDGE_BOTTOM);
    double width = s.width + (across ? dx * (both ? 2 : 1) : 0), height = s.height + (up ? dy * (both ? 2 : 1) : 0);
    double max_width = l.max_width > 0 ? std::max(l.max_width, l.min_width) : INFINITY;
    double max_height = l.max_height > 0 ? std::max(l.max_height, l.min_height) : INFINITY;
    if (w->edges & FWS_EDGE_TOP)
        max_height = std::min(max_height, std::max(s.height, s.height + (s.y - l.top) * (both ? 2 : 1)));
    auto fit_width = [&](double v) { return std::max({1.0, l.min_width, std::min(v, max_width)}); };
    auto fit_height = [&](double v) { return std::max({1.0, l.min_height, std::min(v, max_height)}); };
    width = fit_width(width), height = fit_height(height);
    double rw = l.ratio_width, rh = l.ratio_height, iw = l.inset_width, ih = l.inset_height;
    if (!(rw > 0 && rh > 0) && same)
        rw = s.width, rh = s.height, iw = ih = 0;
    if (rw > 0 && rh > 0) {
        /* the edge that's held says how large; at a corner, the one that asks for more */
        bool by_width = across && (!up || (width - iw) / rw >= (height - ih) / rh);
        if (by_width) {
            height = fit_height((width - iw) * rh / rw + ih);
            width = fit_width((height - ih) * rw / rh + iw);
        } else {
            width = fit_width((height - ih) * rw / rh + iw);
            height = fit_height((width - iw) * rh / rw + ih);
        }
    } else {
        auto step = [](double v, double from, double by, double least, double most) {
            if (!(by > 1))
                return v;
            double r = from + trunc((v - from) / by) * by;
            return r < least ? r + by : r > most ? r - by : r;
        };
        width = step(width, s.width, l.step_width, l.min_width, max_width);
        height = step(height, s.height, l.step_height, l.min_height, max_height);
    }
    width = round(width), height = round(height);
    FWSRect r = {s.x, s.y, width, height};
    if (both)
        r.x = round(s.x + (s.width - width) / 2), r.y = round(s.y + (s.height - height) / 2);
    else {
        if (w->edges & FWS_EDGE_LEFT)
            r.x = s.x + s.width - width;
        if (w->edges & FWS_EDGE_TOP)
            r.y = s.y + s.height - height;
    }
    return r;
}

static bool
same_rect(const FWSRect &a, const FWSRect &b)
{
    return a.x == b.x && a.y == b.y && a.width == b.width && a.height == b.height;
}

static void
ask_resize(Window *w, uint32_t phase)
{
    FWSEvent e = {};
    e.type = FWS_EVENT_RESIZE;
    e.window = w->id;
    e.timestamp = now();
    e.key_code = phase;
    e.button = w->edges;
    e.click_count = ++w->asked;
    e.modifiers = w->resize_modifiers;
    e.screen_x = cursor_x, e.screen_y = cursor_y;
    e.x = w->wanted.x, e.y = w->wanted.y, e.delta_x = w->wanted.width, e.delta_y = w->wanted.height;
    w->asked_for = w->wanted;
    w->asked_at = now();
    w->ended = phase == FWS_RESIZE_END;
    send_message(w->owner, FWS_EVENT, 0, w->id, &e, sizeof e);
}

/* The next thing to ask of an app that has answered the last; nothing when there's no more. */
static void
go_on_resizing(Window *w)
{
    if (!w->resizing || w->asked != w->answered)
        return;
    if (w->ended) {
        damage_points(w->shown());
        w->resizing = w->live = false;
        damage_points(w->shown());
        windows_changed = true;
    } else if (w->released)
        ask_resize(w, FWS_RESIZE_END);
    else if (!same_rect(w->wanted, w->asked_for))
        ask_resize(w, FWS_RESIZE_CHANGE);
    else if (w->live) {
        /* it has caught up */
        damage_points(w->shown());
        w->live = false;
        damage_points(w->shown());
    }
}

/* Seconds until a window goes on without its app, or a negative number; `go`: those due do now. */
static double
late_resizes(bool go)
{
    double next = -1;
    for (auto &kv : windows) {
        Window *w = kv.second;
        if (!w->resizing || w->live || w->asked == w->answered)
            continue;
        double left = w->asked_at + LATE - now();
        if (left <= 0 && go) {
            damage_points(w->shown());
            w->live = true;
            damage_points(w->shown());
        } else
            next = next < 0 ? std::max(0.0, left) : std::min(next, std::max(0.0, left));
    }
    return next;
}

static void
begin_resize(Window *w, uint32_t edges, uint64_t modifiers)
{
    resize_window = w->id;
    resize_start = w->shown();
    resize_x = cursor_x, resize_y = cursor_y;
    w->edges = edges;
    w->resize_modifiers = modifiers;
    w->wanted = resize_start;
    w->resizing = true;
    w->released = w->ended = false;
    ask_resize(w, FWS_RESIZE_BEGIN);
}

/* The pointer has moved, or a modifier has changed, with an edge held. */
static void
move_resize(uint64_t modifiers)
{
    auto it = windows.find(resize_window);
    if (it == windows.end())
        return;
    Window *w = it->second;
    FWSRect r = resized_frame(w, modifiers);
    w->resize_modifiers = modifiers;
    if (same_rect(r, w->wanted))
        return;
    if (w->live)
        damage_points(w->wanted);
    w->wanted = r;
    if (w->live)
        damage_points(w->wanted);
    go_on_resizing(w);
}

static void
end_resize(void)
{
    auto it = windows.find(resize_window);
    resize_window = 0;
    if (it == windows.end())
        return;
    it->second->released = true;
    go_on_resizing(it->second);
}

/* Drags between apps: a message goes to the target window's owner; its reply goes back to
   the client that sent the message (remembered by the receiving client and message id).
   A message for a window that's gone is answered at once, with no operation. */
static std::map<std::pair<Client *, uint32_t>, Client *> drag_senders;

static void
relay_drag(Client *from, FWSEvent e)
{
    if (e.type == FWS_EVENT_DRAG) {
        auto it = windows.find(e.window);
        if (it == windows.end() || !in_reach(it->second)) {
            FWSEvent r = e;
            r.type = FWS_EVENT_DRAG_REPLY;
            r.modifiers = 0;
            send_message(from, FWS_EVENT, 0, 0, &r, sizeof r);
            return;
        }
        drag_senders[{it->second->owner, e.click_count}] = from;
        deliver(it->second, e);
    } else if (e.type == FWS_EVENT_DRAG_REPLY) {
        auto it = drag_senders.find({from, e.click_count});
        if (it == drag_senders.end())
            return;
        Client *to = it->second;
        drag_senders.erase(it);
        if (std::find(clients.begin(), clients.end(), to) != clients.end())
            send_message(to, FWS_EVENT, 0, 0, &e, sizeof e);
    }
}

/* Every app lays its menu bar out again. */
static void
set_instruments(FWSInstruments i)
{
    if (i.left == instruments.left && i.right == instruments.right)
        return;
    instruments = i;
    FWSEvent e = {};
    e.type = FWS_EVENT_INSTRUMENTS_CHANGED;
    for (Client *c : clients)
        send_message(c, FWS_EVENT, 0, 0, &e, sizeof e);
}

/* An app's ordinary windows to the front, in their order, and the app active. */
static void
activate_app(int32_t pid)
{
    bool known = false;
    for (Client *c : clients)
        known |= c->pid == pid;
    if (!known)
        return;
    for (Window *w : stacking())
        if (w->owner->pid == pid && w->level == 0) {
            w->order = (order_counter += 2);
            damage_points(w->shown());
        }
    set_active(pid, true);
}

/* The window the pointer was over hears that it has gone. */
static void
pointer_over(Window *w, const FWSEvent &e)
{
    uint32_t id = w ? w->id : 0;
    if (id == pointer_window)
        return;
    auto it = windows.find(pointer_window);
    damage_cursor();
    pointer_window = id;
    damage_cursor();
    if (it == windows.end())
        return;
    FWSEvent left = e;
    left.type = FWS_EVENT_POINTER_LEFT;
    left.button = left.click_count = 0;
    deliver(it->second, left);
}

/* Tell clients showing a menu that a button went down elsewhere. */
static void
down_outside(Window *hit, const FWSEvent &e)
{
    std::vector<Client *> told;
    for (Window *w : stacking())
        if (w->level == 101 /* kCGPopUpMenuWindowLevel */ && !(hit && hit->owner == w->owner) &&
            std::find(told.begin(), told.end(), w->owner) == told.end())
            told.push_back(w->owner);
    FWSEvent out = e;
    out.type = FWS_EVENT_DOWN_OUTSIDE;
    out.window = 0;
    for (Client *c : told)
        send_message(c, FWS_EVENT, 0, 0, &out, sizeof out);
}

/* Hot keys, by client: a key with its modifiers goes to the client that registered it. */
/* Whether the keyboard goes to a client that's taking a password. */
static bool
secure_input(void)
{
    auto key = windows.find(key_window);
    return locked || (key != windows.end() && key->second->owner->secure);
}

struct HotKey {
    Client *client;
    FWSHotKey key;
};
static std::vector<HotKey> hotkeys;
static const uint64_t kHotKeyModifiers = 0x100000 | 0x20000 | 0x80000 | 0x40000; /* Command, Shift, Option, Control */

/* A key event that's a registered hot key: sent to its client; true if it was. */
static bool
hotkey(const FWSEvent &e)
{
    if ((e.type != FWS_EVENT_KEY_DOWN && e.type != FWS_EVENT_KEY_UP) || locked)
        return false;
    if (secure_input() && !(e.modifiers & (0x100000 | 0x40000)))
        return false;   /* (a key of a password's) */
    for (const HotKey &h : hotkeys)
        if (h.key.key_code == e.key_code && (e.modifiers & kHotKeyModifiers) == (h.key.modifiers & kHotKeyModifiers)) {
            FWSEvent he = e;
            he.type = e.type == FWS_EVENT_KEY_DOWN ? FWS_EVENT_HOTKEY_DOWN : FWS_EVENT_HOTKEY_UP;
            he.button = h.key.id;
            he.window = 0;
            send_message(h.client, FWS_EVENT, 0, 0, &he, sizeof he);
            return true;
        }
    return false;
}

/* What's held down, for FWS_INPUT_STATE (CGEventSource's state). */
static uint64_t modifiers_down;
static uint8_t keys_down[16];
static double last_input;
static uint32_t input_counts[32];

/* What is typed at a locked screen before the lock has a window to take it: that window's, once it's
   key, and nobody's if the lock ends first. */
static std::deque<FWSEvent> held_keys;

static void
forget_held_keys(void)
{
    for (FWSEvent &e : held_keys)
        memset_s(&e, sizeof e, 0, sizeof e);
    held_keys.clear();
}

static void
hold_key(FWSEvent e)
{
    if (held_keys.size() < 512)
        held_keys.push_back(e);
    memset_s(&e, sizeof e, 0, sizeof e);
}

/* The session's keyboard layout (userland/KeyLayouts). */
static const FinchKeyLayout *key_layout = FinchKeyLayoutAt(0);

static void
set_key_layout(const FinchKeyLayout *layout)
{
    if (!layout || layout == key_layout)
        return;
    key_layout = layout;
    FWSEvent e = {};
    e.type = FWS_EVENT_KEY_LAYOUT_CHANGED;
    for (Client *c : clients)
        send_message(c, FWS_EVENT, 0, 0, &e, sizeof e);
}

/* A key of the keyboard types what the layout says. (Return, the arrows and the like type the same in all.) */
static void
type_by_layout(FWSEvent &e)
{
    if ((e.type != FWS_EVENT_KEY_DOWN && e.type != FWS_EVENT_KEY_UP) || !FinchKeyTypes(e.key_code))
        return;
    uint32_t dead = 0;
    e.length = (uint32_t)FinchKeyLayoutType(key_layout, e.key_code, FinchKeyModifiers(e.modifiers), &dead, e.characters);
    /* without the modifiers but Shift; a dead key is its accent there */
    memset(e.unmodified, 0, sizeof e.unmodified);
    FinchKeyLayoutType(key_layout, e.key_code, FinchKeyModifiers(e.modifiers & 0x20000), nullptr, e.unmodified);
}

static void
handle_input(FWSEvent e)
{
    if (e.length == FWS_KEY_BY_LAYOUT) {
        e.length = 0;
        type_by_layout(e);
    }
    /* The event's own time, from where it was made (FWSPostEvent, read_viewer), so that a server
       that gets to it late still sees a double click; never one still to come. */
    double at = now();
    if (!(e.timestamp > 0 && e.timestamp < at))
        e.timestamp = at;
    last_input = std::max(last_input, e.timestamp);
    bool key = e.type == FWS_EVENT_KEY_DOWN || e.type == FWS_EVENT_KEY_UP;
    bool unrecorded = key && secure_input();
    if (e.type < 32 && !unrecorded)
        input_counts[e.type]++;
    if (e.type == FWS_EVENT_KEY_DOWN || e.type == FWS_EVENT_KEY_UP || e.type == FWS_EVENT_FLAGS_CHANGED)
        modifiers_down = e.modifiers & ~(uint64_t)0x20000100; /* the modifiers, not the event's own marks */
    if (key && e.key_code < 128) {
        if (e.type == FWS_EVENT_KEY_DOWN && !unrecorded)
            keys_down[e.key_code / 8] |= (uint8_t)(1u << (e.key_code % 8));
        else
            keys_down[e.key_code / 8] &= (uint8_t) ~(1u << (e.key_code % 8));
    }
    bool mouse = e.type == FWS_EVENT_MOUSE_MOVED || e.type == FWS_EVENT_LEFT_DRAGGED ||
                 e.type == FWS_EVENT_RIGHT_DRAGGED || e.type == FWS_EVENT_OTHER_DRAGGED ||
                 e.type == FWS_EVENT_LEFT_DOWN || e.type == FWS_EVENT_LEFT_UP || e.type == FWS_EVENT_RIGHT_DOWN ||
                 e.type == FWS_EVENT_RIGHT_UP || e.type == FWS_EVENT_OTHER_DOWN || e.type == FWS_EVENT_OTHER_UP ||
                 e.type == FWS_EVENT_SCROLL;
    if (mouse) {
        damage_cursor();
        if (e.screen_x != cursor_x || e.screen_y != cursor_y)
            for (Client *c : clients)
                c->hidden_until_moved = false;
        cursor_x = std::min(screen_w - 1, std::max(0.0, e.screen_x));
        cursor_y = std::min(screen_h - 1, std::max(0.0, e.screen_y));
        e.screen_x = cursor_x, e.screen_y = cursor_y;
        damage_cursor();
    }
    bool down = e.type == FWS_EVENT_LEFT_DOWN || e.type == FWS_EVENT_RIGHT_DOWN || e.type == FWS_EVENT_OTHER_DOWN;
    bool up = e.type == FWS_EVENT_LEFT_UP || e.type == FWS_EVENT_RIGHT_UP || e.type == FWS_EVENT_OTHER_UP;
    if (down) {
        double t = e.timestamp;
        if (fabs(t - last_click_time) < 0.5 && fabs(e.screen_x - last_click_x) < 4 && fabs(e.screen_y - last_click_y) < 4)
            click_count++;
        else
            click_count = 1;
        last_click_time = t, last_click_x = e.screen_x, last_click_y = e.screen_y;
        e.click_count = click_count;
        uint32_t edges = 0;
        Window *edge = e.type == FWS_EVENT_LEFT_DOWN && !buttons_down && !(e.modifiers & 0x40000)
                           ? edge_window(e.screen_x, e.screen_y, &edges) : nullptr;
        if (edge) {
            buttons_down |= 1ull << e.button;
            down_outside(edge, e);
            if (!(edge->flags & FWS_WINDOW_NONACTIVATING) && !(e.modifiers & 0x100000))
                set_active(edge->owner->pid);
            begin_resize(edge, edges, e.modifiers);
            return;
        }
        if (resize_window)
            return;
        Window *w = window_at(e.screen_x, e.screen_y);
        capture_window = w ? w->id : 0;
        buttons_down |= 1ull << e.button;
        down_outside(w, e);
        if (w && !(w->flags & FWS_WINDOW_NONACTIVATING))
            set_active(w->owner->pid);
        deliver(w, e);
        return;
    }
    if (up && resize_window) {
        if (e.type == FWS_EVENT_LEFT_UP) {
            buttons_down &= ~(1ull << e.button);
            move_resize(e.modifiers);
            end_resize();
        }
        return;
    }
    if (up) {
        e.click_count = click_count;
        Window *w = capture_window && windows.count(capture_window) ? windows[capture_window] : window_at(e.screen_x, e.screen_y);
        buttons_down &= ~(1ull << e.button);
        if (!buttons_down)
            capture_window = 0;
        deliver(w, e);
        if (!buttons_down)
            pointer_over(window_at(e.screen_x, e.screen_y), e);
        return;
    }
    if (mouse && resize_window) {
        if (e.type != FWS_EVENT_SCROLL)
            move_resize(e.modifiers);
        return;
    }
    if (e.type == FWS_EVENT_FLAGS_CHANGED && resize_window)
        move_resize(e.modifiers);
    if (mouse) {
        uint32_t edges = 0;
        if (!buttons_down)
            edge_window(e.screen_x, e.screen_y, &edges);
        edges_under = edges;
        Window *w = capture_window && windows.count(capture_window) ? windows[capture_window] : window_at(e.screen_x, e.screen_y);
        if (!capture_window)
            pointer_over(w, e);
        deliver(w, e);
        return;
    }
    /* keys: a hot key to its client, the rest to the key window */
    if (hotkey(e))
        return;
    /* Escape gives up a drag, though the window dragged from may not take the keyboard (the Rail) */
    if (e.type == FWS_EVENT_KEY_DOWN && e.key_code == 53 && buttons_down && windows.count(capture_window)) {
        deliver(windows[capture_window], e);
        return;
    }
    if (key_window && windows.count(key_window))
        deliver(windows[key_window], e);
    else if (locked && e.type != FWS_EVENT_FLAGS_CHANGED)
        hold_key(e);
}

#pragma mark - The session

/* Someone logged in, or out. With the session its clients go: the login window has asked
   their processes to end, and any that's left has no screen to draw on. (Dropped when this
   turn's messages are done, as one of them is being handled.) */
static bool session_ended;

static void
set_session(bool open, uid_t uid)
{
    session_ended |= access_now.session && !open;
    pthread_mutex_lock(&access_lock);
    access_now.session = open, access_now.user = uid;
    pthread_mutex_unlock(&access_lock);
    logf(open ? "session for user %u" : "session of user %u ended", uid);
}

/* The session's keyboard and active app, to have again after the lock. */
static uint32_t key_unlocked;
static int32_t active_unlocked;

static void
tell(uint32_t role, uint32_t type, uint32_t button)
{
    FWSEvent e = {};
    e.type = type;
    e.button = button;
    for (Client *c : clients)
        if (c->roles & 1u << role)
            send_message(c, FWS_EVENT, 0, 0, &e, sizeof e);
}

static void
set_locked(bool on)
{
    if (on == locked)
        return;
    if (on) {
        /* what's under way ends here: a held button is let go, menus close, held keys are forgotten */
        FWSEvent e = {};
        e.timestamp = now();
        e.screen_x = cursor_x, e.screen_y = cursor_y;
        down_outside(nullptr, e);
        for (uint32_t b = 0; b < 32; b++)
            if (buttons_down & 1ull << b && windows.count(capture_window)) {
                e.type = b == 0 ? FWS_EVENT_LEFT_UP : b == 1 ? FWS_EVENT_RIGHT_UP : FWS_EVENT_OTHER_UP;
                e.button = b;
                deliver(windows[capture_window], e);
            }
        end_resize();
        edges_under = 0;
        pointer_over(nullptr, e);
        buttons_down = 0, capture_window = 0;
        memset(keys_down, 0, sizeof keys_down);
        key_unlocked = key_window, active_unlocked = active_pid;
        key_window = 0;
        set_active(0);
        locked = true;
    } else {
        locked = false;
        forget_held_keys();
        capture_window = 0, buttons_down = 0;
        key_window = windows.count(key_unlocked) ? key_unlocked : 0;
        bool there = false;
        for (Client *c : clients)
            there |= c->pid == active_unlocked;
        set_active(there ? active_unlocked : 0, there);
    }
    damage_all();
    tell(FWS_ROLE_INSTRUMENT_BAR, FWS_EVENT_SCREEN_LOCKED, on);
    logf(on ? "the screen is locked" : "the screen is unlocked");
}

#pragma mark - Requests

static void
handle(Client *c, const FWSHeader &h, const uint8_t *body)
{
    auto want = [&](size_t n) { return h.size >= n; };
    switch (h.type) {
    case FWS_HELLO: {
        if (!want(sizeof(FWSHello)))
            return;
        const FWSHello *m = (const FWSHello *)body;
        c->pid = m->pid;
        pid_t pid;
        socklen_t length = sizeof pid;
        if (access_now.system && getsockopt(c->fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) == 0)
            c->pid = pid;   /* (what it says is only its word) */
        c->name.assign(m->name, strnlen(m->name, sizeof m->name));
        FWSDisplayInfo d = display_info(c);
        send_message(c, FWS_REPLY, h.serial, 0, &d, sizeof d);
        if (!active_pid && !locked)
            set_active(c->pid);
        break;
    }
    case FWS_CREATE_WINDOW: {
        if (!want(sizeof(FWSWindowSpec)))
            return;
        const FWSWindowSpec *m = (const FWSWindowSpec *)body;
        Window *w = new Window();
        w->id = next_window++;
        w->owner = c;
        w->frame = m->frame;
        w->level = m->level;
        w->flags = m->flags;
        if (!allocate_buffer(w)) {
            delete w;
            FWSBuffer none = {};
            send_message(c, FWS_REPLY, h.serial, 0, &none, sizeof none);
            return;
        }
        windows[w->id] = w;
        send_buffer(c, h.serial, w);
        break;
    }
    case FWS_DESTROY_WINDOW:
        if (Window *w = find_window(c, h.window))
            destroy_window(w);
        break;
    case FWS_SET_FRAME: {
        Window *w = find_window(c, h.window);
        if (!w || !want(sizeof(FWSWindowSpec)))
            return;
        const FWSWindowSpec *m = (const FWSWindowSpec *)body;
        if (w->ordered)
            damage_points(w->shown());
        bool resized = m->frame.width != w->frame.width || m->frame.height != w->frame.height;
        windows_changed |= w->ordered && (resized || m->frame.x != w->frame.x || m->frame.y != w->frame.y);
        w->frame = m->frame;
        if (w->ordered)
            damage_points(w->shown());
        if (resized) {
            allocate_buffer(w);
            send_buffer(c, h.serial, w);
        } else if (h.serial) {
            FWSBuffer b = {w->id, w->pw, w->ph, w->bpr, 0};
            send_message(c, FWS_REPLY, h.serial, w->id, &b, sizeof b);
        }
        break;
    }
    case FWS_SET_RESIZING:
        if (Window *w = find_window(c, h.window); w && want(sizeof(FWSResizing)))
            memcpy(&w->limits, body, sizeof w->limits);
        break;
    case FWS_RESIZED:
        if (Window *w = find_window(c, h.window); w && want(sizeof(FWSResized))) {
            const FWSResized *m = (const FWSResized *)body;
            if (!w->resizing || m->number != w->asked)
                break;
            w->answered = m->number;
            if (m->refused) {
                if (resize_window == w->id)
                    resize_window = 0;
                w->ended = true;
            }
            go_on_resizing(w);
        }
        break;
    case FWS_ORDER: {
        Window *w = find_window(c, h.window);
        if (!w || !want(sizeof(FWSOrder)))
            return;
        const FWSOrder *m = (const FWSOrder *)body;
        windows_changed |= w->ordered || m->mode != FWS_ORDER_OUT;
        if (m->mode == FWS_ORDER_OUT) {
            w->ordered = false;
            if (w->flags & FWS_WINDOW_NONACTIVATING)
                give_key_back(w);
        } else {
            w->ordered = true;
            auto rel = windows.find(m->relative_to);
            if (m->relative_to && rel != windows.end()) {
                /* just above or below the other window: renumber around it */
                uint64_t base = rel->second->order;
                for (auto &kv : windows)
                    if (kv.second != w && kv.second->order > base)
                        kv.second->order += 2;
                w->order = m->mode == FWS_ORDER_ABOVE ? base + 1 : base;
                if (m->mode == FWS_ORDER_BELOW)
                    rel->second->order = base + 1;
            } else {
                w->order = m->mode == FWS_ORDER_ABOVE ? (order_counter += 2) : 0;
            }
        }
        damage_points(w->shown());
        break;
    }
    case FWS_SET_LEVEL:
        if (Window *w = find_window(c, h.window); w && want(sizeof(FWSInt))) {
            w->level = ((const FWSInt *)body)->value;
            damage_points(w->shown());
        }
        break;
    case FWS_SET_ALPHA:
        if (Window *w = find_window(c, h.window); w && want(sizeof(FWSDouble))) {
            w->alpha = std::min(1.0, std::max(0.0, ((const FWSDouble *)body)->alpha));
            damage_points(w->shown());
        }
        break;
    case FWS_SET_FLAGS:
        if (Window *w = find_window(c, h.window); w && want(sizeof(FWSInt))) {
            w->flags = (uint32_t)((const FWSInt *)body)->value;
            damage_points(w->shown());
        }
        break;
    case FWS_SET_TITLE:
        if (Window *w = find_window(c, h.window))
            w->title.assign((const char *)body, h.size);
        break;
    case FWS_FLUSH:
        if (Window *w = find_window(c, h.window); w) {
            FWSRect r = w->frame;
            if (want(sizeof(FWSFlush))) {
                const FWSRect &d = ((const FWSFlush *)body)->rect;
                w->told = ((const FWSFlush *)body)->frame;
                if (d.width > 0 && d.height > 0)
                    r = {w->frame.x + d.x, w->frame.y + d.y, d.width, d.height};
            }
            if (w->ordered)
                damage_points(r);
        }
        break;
    case FWS_SET_CURSOR:
        if (want(sizeof(FWSCursor))) {
            FWSCursor m;
            memcpy(&m, body, sizeof m);
            bool image = m.shape == FWS_CURSOR_IMAGE;
            if (image && (!m.pixel_width || !m.pixel_height || m.pixel_width > FWS_CURSOR_MOST_PIXELS ||
                          m.pixel_height > FWS_CURSOR_MOST_PIXELS || !want(sizeof m + (size_t)4 * m.pixel_width * m.pixel_height)))
                break;
            damage_cursor();
            c->cursor = m.shape;
            c->cursor_image = nullptr;
            if (image) {
                SkImageInfo info = SkImageInfo::Make((int)m.pixel_width, (int)m.pixel_height, kBGRA_8888_SkColorType, kPremul_SkAlphaType);
                c->cursor_image = SkImages::RasterFromPixmapCopy(SkPixmap(info, body + sizeof m, (size_t)4 * m.pixel_width));
                c->hot_x = m.hot_x, c->hot_y = m.hot_y;
            }
            damage_cursor();
        }
        break;
    case FWS_WARP_CURSOR:
        if (want(sizeof(FWSPoint)) && (!locked || is_lock(c))) {
            damage_cursor();
            cursor_x = ((const FWSPoint *)body)->x;
            cursor_y = ((const FWSPoint *)body)->y;
            damage_cursor();
        }
        break;
    case FWS_SET_CURSOR_VISIBLE:
        if (want(sizeof(FWSInt))) {
            int32_t v = ((const FWSInt *)body)->value;
            if (v == FWS_CURSOR_HIDDEN_UNTIL_MOVED)
                c->hidden_until_moved = true;
            else
                c->cursor_hidden = v == FWS_CURSOR_HIDDEN;
            damage_cursor();
        }
        break;
    case FWS_MAKE_KEY:
        if (Window *w = find_window(c, h.window)) {
            if (!in_reach(w)) {
                /* (for when the screen is unlocked) */
                key_unlocked = w->id;
                if (!(w->flags & FWS_WINDOW_NONACTIVATING))
                    active_unlocked = c->pid;
                break;
            }
            if (h.size >= sizeof(FWSInt) && ((const FWSInt *)body)->value) {
                /* An app may get to this late. If another is active by now, or a panel has the keyboard
                   (the launcher), it isn't taken away from them; after the panel it's this window's. */
                if (active_pid != c->pid)
                    break;
                auto key = windows.find(key_window);
                if (key != windows.end() && key->second->owner != c && (key->second->flags & FWS_WINDOW_NONACTIVATING)) {
                    key_before = w->id;
                    break;
                }
            }
            if ((w->flags & FWS_WINDOW_NONACTIVATING) && key_window != w->id)
                key_before = key_window;
            key_window = w->id;
            /* (as on macOS, a nonactivating panel takes the keyboard and leaves the app active) */
            if (!(w->flags & FWS_WINDOW_NONACTIVATING))
                set_active(c->pid);
            for (const FWSEvent &e : held_keys)
                deliver(w, e);
            forget_held_keys();
        }
        break;
    case FWS_ACTIVATE_APP:
        if (want(sizeof(FWSInt)) && locked)
            active_unlocked = ((const FWSInt *)body)->value;
        else if (want(sizeof(FWSInt)))
            activate_app(((const FWSInt *)body)->value);
        break;
    case FWS_CLAIM_ROLE: {
        uint32_t role = want(sizeof(FWSInt)) ? (uint32_t)((const FWSInt *)body)->value : 0;
        FWSInt got = {role == FWS_ROLE_INSTRUMENT_BAR || role == FWS_ROLE_RAIL ||
                      ((role == FWS_ROLE_LOGIN_WINDOW || (role == FWS_ROLE_LOCK && locked)) &&
                       (!access_now.system || c->uid == 0))};
        for (Client *o : clients)
            if (o != c && got.value && (o->roles & 1u << role))
                got.value = 0;
        if (got.value)
            c->roles |= 1u << role;
        send_message(c, FWS_REPLY, h.serial, 0, &got, sizeof got);
        break;
    }
    case FWS_SET_INSTRUMENTS:
        if (want(sizeof(FWSInstruments)) && (c->roles & 1u << FWS_ROLE_INSTRUMENT_BAR))
            set_instruments(*(const FWSInstruments *)body);
        break;
    case FWS_SET_SESSION:
        if (want(sizeof(FWSSession)) && (c->roles & 1u << FWS_ROLE_LOGIN_WINDOW)) {
            const FWSSession *s = (const FWSSession *)body;
            set_session(s->open != 0, s->uid);
        }
        break;
    case FWS_SESSION_REQUEST:
        if (want(sizeof(FWSInt)) && (c->roles & 1u << FWS_ROLE_INSTRUMENT_BAR) && access_now.session) {
            uint32_t request = (uint32_t)((const FWSInt *)body)->value;
            if (request == FWS_SESSION_LOCK && locked)
                break;
            if (request == FWS_SESSION_LOCK)
                set_locked(true);
            tell(FWS_ROLE_LOGIN_WINDOW, FWS_EVENT_SESSION_REQUEST, request);
        }
        break;
    case FWS_UNLOCK:
        if (c->roles & 1u << FWS_ROLE_LOGIN_WINDOW)
            set_locked(false);
        break;
    case FWS_SET_NIGHT:
        if (want(sizeof(FWSInt)) && (c->roles & (1u << FWS_ROLE_LOGIN_WINDOW | 1u << FWS_ROLE_LOCK | 1u << FWS_ROLE_INSTRUMENT_BAR)) &&
            night() != (((const FWSInt *)body)->value != 0)) {
            night_now = !night_now;
            damage_all();
        }
        break;
    case FWS_SET_KEY_LAYOUT:
        /* (as for posting events: not while someone is asked for their password) */
        if (!(locked && access_now.system && c->uid != 0))
            set_key_layout(FinchKeyLayoutNamed(std::string((const char *)body, h.size).c_str()));
        break;
    case FWS_LIST_CLIENTS: {
        std::vector<int32_t> pids;
        for (Client *o : clients)
            pids.push_back(o->pid);
        send_message(c, FWS_REPLY, h.serial, 0, pids.data(), pids.size() * sizeof(int32_t));
        break;
    }
    case FWS_SECURE_INPUT:
        if (want(sizeof(FWSInt)))
            c->secure = ((const FWSInt *)body)->value != 0;
        break;
    case FWS_WATCH_WINDOWS:
        if (want(sizeof(FWSInt)))
            c->watches = ((const FWSInt *)body)->value != 0;
        break;
    case FWS_SET_GUIDES: {
        damage_guides();
        guides.resize(std::min<size_t>(h.size / sizeof(FWSGuide), 64));
        if (!guides.empty())
            memcpy(guides.data(), body, guides.size() * sizeof(FWSGuide));
        guides_owner = c;
        damage_guides();
        break;
    }
    case FWS_WINDOW_LIST: {
        std::vector<Window *> s = stacking();
        std::vector<FWSWindowInfo> list;
        for (auto it = s.rbegin(); it != s.rend(); ++it) {
            Window *w = *it;
            FWSWindowInfo i = {};
            i.window = w->id, i.pid = w->owner->pid, i.level = w->level, i.flags = w->flags, i.on_screen = 1;
            i.alpha = w->alpha, i.frame = w->shown();
            snprintf(i.owner, sizeof i.owner, "%s", w->owner->name.c_str());
            snprintf(i.title, sizeof i.title, "%s", w->title.c_str());
            list.push_back(i);
        }
        {
            /* the desktop, below every window */
            FWSWindowInfo i = {};
            i.window = FWS_DESKTOP_WINDOW, i.pid = getpid(), i.level = FWS_DESKTOP_LEVEL;
            i.flags = FWS_WINDOW_DESKTOP | FWS_WINDOW_OPAQUE, i.on_screen = 1, i.alpha = 1;
            i.frame = {0, 0, screen_w, screen_h};
            snprintf(i.owner, sizeof i.owner, "WindowServer");
            snprintf(i.title, sizeof i.title, "Desktop");
            list.push_back(i);
        }
        for (auto &kv : windows)
            if (!kv.second->ordered) {
                Window *w = kv.second;
                FWSWindowInfo i = {};
                i.window = w->id, i.pid = w->owner->pid, i.level = w->level, i.flags = w->flags, i.on_screen = 0;
                i.alpha = w->alpha, i.frame = w->shown();
                snprintf(i.owner, sizeof i.owner, "%s", w->owner->name.c_str());
                snprintf(i.title, sizeof i.title, "%s", w->title.c_str());
                list.push_back(i);
            }
        std::vector<uint8_t> out(4 + list.size() * sizeof(FWSWindowInfo));
        uint32_t n = (uint32_t)list.size();
        memcpy(out.data(), &n, 4);
        if (n)
            memcpy(out.data() + 4, list.data(), list.size() * sizeof(FWSWindowInfo));
        send_message(c, FWS_REPLY, h.serial, 0, out.data(), out.size());
        break;
    }
    case FWS_POST_EVENT:
        /* (nobody in the session types or clicks for its user while the screen is locked) */
        if (want(sizeof(FWSEvent)) && !(locked && access_now.system && c->uid != 0))
            handle_input(*(const FWSEvent *)body);
        break;
    case FWS_DRAG:
        if (want(sizeof(FWSEvent)))
            relay_drag(c, *(const FWSEvent *)body);
        break;
    case FWS_REGISTER_HOTKEY:
        if (want(sizeof(FWSHotKey))) {
            const FWSHotKey *k = (const FWSHotKey *)body;
            hotkeys.erase(std::remove_if(hotkeys.begin(), hotkeys.end(),
                                         [&](const HotKey &h) { return h.client == c && h.key.id == k->id; }),
                          hotkeys.end());
            hotkeys.push_back({c, *k});
        }
        break;
    case FWS_UNREGISTER_HOTKEY:
        if (want(sizeof(FWSHotKey))) {
            uint32_t id = ((const FWSHotKey *)body)->id;
            hotkeys.erase(std::remove_if(hotkeys.begin(), hotkeys.end(),
                                         [&](const HotKey &h) { return h.client == c && h.key.id == id; }),
                          hotkeys.end());
        }
        break;
    case FWS_INPUT_STATE: {
        FWSInputState st = {};
        st.x = cursor_x, st.y = cursor_y;
        st.modifiers = modifiers_down;
        st.buttons = buttons_down;
        memcpy(st.keys, keys_down, sizeof st.keys);
        st.last_event = last_input;
        memcpy(st.counts, input_counts, sizeof st.counts);
        st.active_pid = active_pid;
        st.flags = (secure_input() ? FWS_INPUT_SECURE : 0) | (access_now.session ? FWS_INPUT_SESSION : 0) |
                   (locked ? FWS_INPUT_LOCKED : 0);
        st.instruments = instruments;
        strlcpy(st.key_layout, key_layout->identifier, sizeof st.key_layout);
        send_message(c, FWS_REPLY, h.serial, 0, &st, sizeof st, -1);
        break;
    }
    case FWS_CAPTURE: {
        FWSCapture cap = {};
        if (h.size < sizeof cap) {
            FWSBuffer none = {};
            send_message(c, FWS_REPLY, h.serial, 0, &none, sizeof none, -1);
            break;
        }
        memcpy(&cap, body, sizeof cap);
        size_t n = std::min<size_t>(cap.count, (h.size - sizeof cap) / sizeof(uint32_t));
        std::vector<uint32_t> listed(n);
        if (n)
            memcpy(listed.data(), body + sizeof cap, n * sizeof(uint32_t));
        SkIRect all = SkIRect::MakeWH((int)pixel_w, (int)pixel_h), area = all;
        if (cap.rect.width > 0 && cap.rect.height > 0)
            area = SkRect::MakeXYWH((float)(cap.rect.x * scale), (float)(cap.rect.y * scale), (float)(cap.rect.width * scale),
                                    (float)(cap.rect.height * scale))
                       .round();
        if (area.isEmpty()) {
            FWSBuffer none = {};
            send_message(c, FWS_REPLY, h.serial, 0, &none, sizeof none, -1);
            break;
        }
        size_t bpr = (size_t)area.width() * 4, len = bpr * (size_t)area.height();
        Shm out = shm_create(len);
        if (out.ptr) {
            memset(out.ptr, 0, len);
            SkImageInfo info = SkImageInfo::Make(area.width(), area.height(), kBGRA_8888_SkColorType, kPremul_SkAlphaType);
            std::unique_ptr<SkCanvas> canvas = SkCanvas::MakeRasterDirect(info, out.ptr, bpr);
            canvas->translate((float)-area.x(), (float)-area.y());
            bool desktop_listed = std::find(listed.begin(), listed.end(), (uint32_t)FWS_DESKTOP_WINDOW) != listed.end();
            if ((cap.options & FWS_CAPTURE_DESKTOP) || desktop_listed == !!(cap.options & FWS_CAPTURE_INCLUDE))
                draw_desktop(canvas.get());
            for (Window *w : stacking()) {
                bool in = std::find(listed.begin(), listed.end(), w->id) != listed.end();
                /* (locked, a process sees its own windows, and never the lock) */
                bool mine = w->owner == c, asked = n == 1 && in && (cap.options & FWS_CAPTURE_INCLUDE);
                if ((w->flags & FWS_WINDOW_PRIVATE) && !(mine && asked))
                    continue;
                if (in == !!(cap.options & FWS_CAPTURE_INCLUDE) && (!locked || mine)) {
                    take_frame(w);
                    draw_window(canvas.get(), w, area, cap.options & FWS_CAPTURE_SHADOWS);
                    leave_frame(w);
                }
            }
            if (cap.options & FWS_CAPTURE_CURSOR)
                draw_cursor(canvas.get());
        }
        FWSBuffer b = {0, (uint32_t)area.width(), (uint32_t)area.height(), (uint32_t)bpr, out.ptr ? len : 0};
        send_message(c, FWS_REPLY, h.serial, 0, &b, sizeof b, out.fd);
        shm_free(out);
        break;
    }
    case FWS_SNAPSHOT: {
        composite();
        size_t len = (size_t)pixel_w * pixel_h * 4;
        Shm copy = shm_create(len);
        if (copy.ptr && !(locked && access_now.system && c->uid != 0)) {
            bool secrets = false;
            for (Window *w : stacking())
                secrets |= (w->flags & FWS_WINDOW_PRIVATE) != 0;
            if (secrets) {
                /* the screen as it would be without them */
                SkImageInfo info = SkImageInfo::Make((int)pixel_w, (int)pixel_h, kBGRA_8888_SkColorType, kPremul_SkAlphaType);
                std::unique_ptr<SkCanvas> canvas = SkCanvas::MakeRasterDirect(info, copy.ptr, (size_t)pixel_w * 4);
                draw_screen(canvas.get(), SkIRect::MakeWH((int)pixel_w, (int)pixel_h), false);
            } else
                memcpy(copy.ptr, screen.ptr, len);
        }
        FWSBuffer b = {0, pixel_w, pixel_h, pixel_w * 4, copy.ptr ? len : 0};
        send_message(c, FWS_REPLY, h.serial, 0, &b, sizeof b, copy.fd);
        shm_free(copy);
        break;
    }
    default:
        logf("unknown request %u from %s", h.type, c->name.c_str());
        break;
    }
}

static void
drop_client(Client *c)
{
    std::vector<Window *> mine;
    for (auto &kv : windows)
        if (kv.second->owner == c)
            mine.push_back(kv.second);
    for (Window *w : mine)
        destroy_window(w);
    if (guides_owner == c) {
        damage_guides();
        guides.clear();
        guides_owner = nullptr;
    }
    close(c->fd);
    hotkeys.erase(std::remove_if(hotkeys.begin(), hotkeys.end(), [&](const HotKey &h) { return h.client == c; }), hotkeys.end());
    for (auto it = drag_senders.begin(); it != drag_senders.end();)
        it = it->first.first == c || it->second == c ? drag_senders.erase(it) : std::next(it);
    clients.erase(std::find(clients.begin(), clients.end(), c));
    if (active_pid == c->pid)
        active_pid = 0;
    windows_changed = true;
    if (c->roles & 1u << FWS_ROLE_INSTRUMENT_BAR)
        set_instruments({0, 0});
    if ((c->roles & 1u << FWS_ROLE_LOGIN_WINDOW) && access_now.session)
        set_session(false, access_now.user);
    delete c;
}

/* Read what's there; handle every complete message. False when the client is gone. */
static bool
read_client(Client *c)
{
    uint8_t buf[65536];
    ssize_t n = read(c->fd, buf, sizeof buf);
    if (n <= 0)
        return n < 0 && (errno == EINTR || errno == EAGAIN);
    c->in.insert(c->in.end(), buf, buf + n);
    memset_s(buf, sizeof buf, 0, (size_t)n);
    size_t off = 0;
    while (c->in.size() - off >= sizeof(FWSHeader)) {
        FWSHeader h;
        memcpy(&h, c->in.data() + off, sizeof h);
        if (h.size > (64u << 20))
            return false;
        if (c->in.size() - off < sizeof h + h.size)
            break;
        handle(c, h, c->in.data() + off + sizeof h);
        off += sizeof h + h.size;
    }
    consume(c->in, off);
    return true;
}

#pragma mark - The viewer backend

static Bytes viewer_in;

/* The viewer's clock is the host's, and events can wait in the line or in here. What's
   constant is the difference between the clocks, which the event that waited least shows best. (Both
   may drift: one that seems over two seconds late starts the comparison again.) */
static double viewer_clock = INFINITY;

static double
viewer_time(double theirs)
{
    double at = now();
    if (!(theirs > 0))
        return at;
    if (at - theirs < viewer_clock || at - theirs > viewer_clock + 2)
        viewer_clock = at - theirs;
    return theirs + viewer_clock;
}

static void
viewer_connected(int fd)
{
    if (viewer_fd >= 0)
        close(viewer_fd);
    viewer_fd = fd;
    int one = 1;
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
    FWSViewerHeader h = {FWS_VIEWER_HELLO, sizeof(FWSViewerHello)};
    FWSViewerHello hello = {pixel_w, pixel_h, scale};
    send_all(fd, &h, sizeof h);
    send_all(fd, &hello, sizeof hello);
    viewer_in.clear();
    viewer_clock = INFINITY;
    damage_all();
    logf("viewer connected");
}

static void
read_viewer(void)
{
    uint8_t buf[4096];
    ssize_t n = read(viewer_fd, buf, sizeof buf);
    if (n <= 0) {
        if (n < 0 && (errno == EINTR || errno == EAGAIN))
            return;
        if (viewer_tty)  /* a line stays: the viewer attaches again */
            return;
        close(viewer_fd);
        viewer_fd = -1;
        logf("viewer disconnected");
        return;
    }
    viewer_in.insert(viewer_in.end(), buf, buf + n);
    memset_s(buf, sizeof buf, 0, (size_t)n);
    size_t off = 0;
    while (viewer_in.size() - off >= sizeof(FWSViewerHeader)) {
        FWSViewerHeader h;
        memcpy(&h, viewer_in.data() + off, sizeof h);
        if (viewer_in.size() - off < sizeof h + h.length)
            break;
        if (h.type == FWS_VIEWER_ATTACH && viewer_tty) {
            /* a viewer at the other end of the line: sync, the display, then the whole screen */
            write_all(viewer_fd, FWS_VIEWER_SYNC, strlen(FWS_VIEWER_SYNC));
            FWSViewerHeader hh = {FWS_VIEWER_HELLO, sizeof(FWSViewerHello)};
            FWSViewerHello hello = {pixel_w, pixel_h, scale};
            write_all(viewer_fd, &hh, sizeof hh);
            write_all(viewer_fd, &hello, sizeof hello);
            viewer_attached = true;
            viewer_clock = INFINITY;
            damage_all();
            logf("viewer attached");
        } else if (h.type == FWS_VIEWER_INPUT && h.length >= sizeof(FWSEvent)) {
            FWSEvent e;
            memcpy(&e, viewer_in.data() + off + sizeof h, sizeof e);
            e.timestamp = viewer_time(e.timestamp);
            type_by_layout(e);
            handle_input(e);
            memset_s(&e, sizeof e, 0, sizeof e);
        }
        off += sizeof h + h.length;
    }
    consume(viewer_in, off);
}

#pragma mark - main

int
main(int argc, char **argv)
{
    const char *socket_path = getenv(FWS_SOCKET_ENV) ? getenv(FWS_SOCKET_ENV) : FWS_SOCKET_DEFAULT;
    int viewer_port = FWS_VIEWER_PORT;
    const char *viewer_tty_path = nullptr;
    static struct finch_display display;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--size") && i + 1 < argc)
            sscanf(argv[++i], "%lfx%lf", &screen_w, &screen_h);
        else if (!strcmp(argv[i], "--scale") && i + 1 < argc)
            scale = atof(argv[++i]);
        else if (!strcmp(argv[i], "--socket") && i + 1 < argc)
            socket_path = argv[++i];
        else if (!strcmp(argv[i], "--viewer") && i + 1 < argc)
            viewer_port = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--viewer-tty") && i + 1 < argc)
            viewer_tty_path = argv[++i], viewer_port = 0;
        else if (!strcmp(argv[i], "--headless"))
            viewer_port = 0;
        else if (!strcmp(argv[i], "--system")) {
            /* the system's own, from launchd: a text console is all there is without a display */
            if (!finch_system_display(&display))
                return 0;
            access_now.system = true;
            socket_path = FWS_SOCKET_DEFAULT;
            viewer_port = 0;
            viewer_tty_path = display.tty[0] ? display.tty : nullptr;
            screen_w = display.width, screen_h = display.height, scale = display.scale;
        }
        else {
            fprintf(stderr, "usage: %s [--size WxH] [--scale S] [--socket PATH] [--viewer PORT | --viewer-tty PATH | --headless] | --system\n",
                    argv[0]);
            return 2;
        }
    }
    signal(SIGPIPE, SIG_IGN);
    pixel_w = (uint32_t)ceil(screen_w * scale), pixel_h = (uint32_t)ceil(screen_h * scale);
    screen = shm_create((size_t)pixel_w * pixel_h * 4);
    if (!screen.ptr) {
        logf("can't allocate the screen");
        return 1;
    }
    SkImageInfo info = SkImageInfo::Make((int)pixel_w, (int)pixel_h, kBGRA_8888_SkColorType, kPremul_SkAlphaType);
    surface = SkSurfaces::WrapPixels(info, screen.ptr, (size_t)pixel_w * 4);
    damage_all();
    composite();

    int listen_fd = socket(AF_UNIX, SOCK_STREAM, 0);
    struct sockaddr_un addr = {};
    addr.sun_family = AF_UNIX;
    if (strlen(socket_path) >= sizeof addr.sun_path) {
        logf("socket path too long (at most %zu bytes): %s", sizeof addr.sun_path - 1, socket_path);
        return 1;
    }
    snprintf(addr.sun_path, sizeof addr.sun_path, "%s", socket_path);
    unlink(socket_path);
    /* (every user can reach the system's; who gets in is decided on accepting them) */
    if (bind(listen_fd, (struct sockaddr *)&addr, sizeof addr) < 0 ||
        (access_now.system && chmod(socket_path, 0666) < 0) || listen(listen_fd, 16) < 0) {
        logf("can't listen on %s: %s", socket_path, strerror(errno));
        return 1;
    }
    if (viewer_port) {
        viewer_listen = socket(AF_INET, SOCK_STREAM, 0);
        int one = 1;
        setsockopt(viewer_listen, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
        struct sockaddr_in in = {};
        in.sin_family = AF_INET;
        in.sin_port = htons((uint16_t)viewer_port);
        in.sin_addr.s_addr = htonl(INADDR_ANY);
        if (bind(viewer_listen, (struct sockaddr *)&in, sizeof in) < 0 || listen(viewer_listen, 1) < 0) {
            logf("can't listen for the viewer on port %d: %s", viewer_port, strerror(errno));
            return 1;
        }
    }
    if (viewer_tty_path) {
        viewer_fd = open(viewer_tty_path, O_RDWR | O_NOCTTY | O_NONBLOCK);
        if (viewer_fd >= 0)
            fcntl(viewer_fd, F_SETFL, 0);  /* opened without waiting for carrier; then blocking */
        if (viewer_fd < 0) {
            logf("can't open %s: %s", viewer_tty_path, strerror(errno));
            return 1;
        }
        struct termios t;
        if (tcgetattr(viewer_fd, &t) == 0) {
            cfmakeraw(&t);
            /* the far end comes and goes (a viewer connecting to the VM's port): no modem
               control, or its going away hangs the line up for good */
            t.c_cflag |= CLOCAL | CREAD;
            t.c_cflag &= ~(tcflag_t)HUPCL;
            tcsetattr(viewer_fd, TCSANOW, &t);
        }
        viewer_tty = true;
        viewer_attached = false;
    }
    logf("%gx%g points at %gx on %s%s", screen_w, screen_h, scale, socket_path,
         viewer_tty_path ? ", viewer on the line" : viewer_port ? ", viewer port open" : " (headless)");

    contexts_start(socket_path);

    double frame_interval = 1.0 / refresh, last = 0;
    for (;;) {
        std::vector<struct pollfd> fds;
        fds.push_back({listen_fd, POLLIN, 0});
        if (viewer_listen >= 0)
            fds.push_back({viewer_listen, POLLIN, 0});
        if (viewer_fd >= 0)
            fds.push_back({viewer_fd, POLLIN, 0});
        size_t first_client = fds.size();
        for (Client *c : clients)
            fds.push_back({c->fd, POLLIN, 0});
        int timeout = damage.isEmpty() ? -1 : std::max(0, (int)((last + frame_interval - now()) * 1000));
        double late = late_resizes(true);
        if (!damage.isEmpty() && timeout < 0)
            timeout = 0;
        if (late >= 0) {
            int ms = (int)(late * 1000) + 1;
            timeout = timeout < 0 ? ms : std::min(timeout, ms);
        }
        /* a line with no viewer attached: the beacon, every two seconds */
        if (viewer_tty && !viewer_attached) {
            static double beacon = 0;
            if (now() - beacon >= 2) {
                write_all(viewer_fd, FWS_VIEWER_BEACON, strlen(FWS_VIEWER_BEACON));
                beacon = now();
            }
            timeout = timeout < 0 ? 2000 : std::min(timeout, 2000);
        }
        int n = poll(fds.data(), (nfds_t)fds.size(), timeout);
        if (n < 0 && errno != EINTR)
            break;
        for (size_t i = 0; i < fds.size(); i++) {
            if (!(fds[i].revents & (POLLIN | POLLHUP | POLLERR)))
                continue;
            if (fds[i].fd == listen_fd) {
                int fd = accept(listen_fd, nullptr, nullptr);
                uid_t uid = (uid_t)-1;
                gid_t gid;
                if (fd >= 0 && (getpeereid(fd, &uid, &gid) != 0 || !server_admits(uid))) {
                    if (access_now.system)
                        logf("refused a connection from user %u", uid);
                    close(fd);
                } else if (fd >= 0) {
                    fcntl(fd, F_SETFD, FD_CLOEXEC);
                    Client *c = new Client();
                    c->fd = fd;
                    c->uid = uid;
                    c->id = next_client++;
                    clients.push_back(c);
                }
            } else if (fds[i].fd == viewer_listen) {
                int fd = accept(viewer_listen, nullptr, nullptr);
                if (fd >= 0)
                    viewer_connected(fd);
            } else if (fds[i].fd == viewer_fd) {
                read_viewer();
            } else if (i >= first_client) {
                Client *c = nullptr;
                for (Client *k : clients)
                    if (k->fd == fds[i].fd)
                        c = k;
                if (c && !read_client(c))
                    drop_client(c);
            }
        }
        if (session_ended) {
            session_ended = false;
            for (Client *c : std::vector<Client *>(clients))
                if (!(c->roles & 1u << FWS_ROLE_LOGIN_WINDOW))
                    drop_client(c);
            set_locked(false);
        }
        if (windows_changed) {
            /* (once for all that this turn brought) */
            windows_changed = false;
            FWSEvent e = {};
            e.type = FWS_EVENT_WINDOWS_CHANGED;
            for (Client *c : clients)
                if (c->watches)
                    send_message(c, FWS_EVENT, 0, 0, &e, sizeof e);
        }
        if (!damage.isEmpty() && now() - last >= frame_interval) {
            composite();
            last = now();
        }
    }
    return 0;
}
