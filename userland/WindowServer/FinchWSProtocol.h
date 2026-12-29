/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The window server's wire protocol (docs/design/WINDOWSERVER.md): fixed
 * headers and bodies over a Unix-domain stream socket; window buffers are
 * shared memory passed as file descriptors. Shared by the server and the
 * client library in CoreGraphics.
 */
#ifndef FINCH_WS_PROTOCOL_H
#define FINCH_WS_PROTOCOL_H

#include <stdint.h>

#define FWS_SOCKET_DEFAULT "/tmp/finch-windowserver"
#define FWS_SOCKET_ENV "FINCH_WINDOWSERVER_SOCKET"
#define FWS_PROTOCOL_VERSION 1

enum {
    /* client -> server */
    FWS_HELLO = 1,
    FWS_CREATE_WINDOW,
    FWS_DESTROY_WINDOW,
    FWS_SET_FRAME,      /* moving keeps the buffer; resizing replies with a new one */
    FWS_ORDER,
    FWS_SET_LEVEL,
    FWS_SET_ALPHA,
    FWS_SET_FLAGS,
    FWS_SET_TITLE,
    FWS_FLUSH,
    FWS_SET_CURSOR,
    FWS_WARP_CURSOR,
    FWS_SET_CURSOR_VISIBLE,
    FWS_MAKE_KEY,          /* nothing, or FWSInt 1: key again, as its app was brought forward (FWS_ACTIVATED 2) */
    FWS_WINDOW_LIST,
    FWS_POST_EVENT,
    FWS_SNAPSHOT,       /* the composited screen, for tests: replies an FWSBuffer and its fd */
    FWS_INPUT_STATE,    /* replies an FWSInputState */
    FWS_REGISTER_HOTKEY,   /* FWSHotKey: the key goes to this client, whichever window is key */
    FWS_UNREGISTER_HOTKEY, /* FWSHotKey (its id) */
    FWS_DRAG,              /* an FWSEvent: a drag message to a window's owner, or a reply (below) */
    FWS_CAPTURE,           /* an FWSCapture and its windows: replies an FWSBuffer and its fd */
    FWS_ACTIVATE_APP,      /* FWSInt, a pid: its ordinary windows come to the front, and it becomes active */
    FWS_WATCH_WINDOWS,     /* FWSInt: whether this client hears FWS_EVENT_WINDOWS_CHANGED */
    FWS_SET_GUIDES,        /* FWSGuides follow: lines and zones over the windows while one is dragged (none: gone) */
    FWS_CLAIM_ROLE,        /* FWSInt, a part of the desktop (FWS_ROLE_*): replies an FWSInt, 1 if it's this client's now */
    FWS_SET_INSTRUMENTS,   /* FWSInstruments, from the Instrument Bar: the ends of the menu bar it draws */
    FWS_SET_SESSION,       /* FWSSession, from the login window: someone has logged in, or out */
    FWS_SESSION_REQUEST,   /* FWSInt (FWS_SESSION_*), from the Instrument Bar: the login window is asked for it */
    FWS_SECURE_INPUT,      /* FWSInt: whether this client is taking a password */
    FWS_UNLOCK,            /* from the login window: the screen is the session's again (FWS_SESSION_LOCK) */
    FWS_SET_NIGHT,         /* FWSInt, from the desktop's own processes: Day or Night, for what the server draws */
    FWS_SET_KEY_LAYOUT,    /* a keyboard layout's identifier, UTF-8: what the keyboard's keys type from now on */
    FWS_LIST_CLIENTS,      /* replies the clients' pids (int32_t), in the order they connected */
    FWS_SET_RESIZING,      /* FWSResizing: which of a window's edges the user can drag, and how far */
    FWS_RESIZED,           /* FWSResized: the app has dealt with an FWS_EVENT_RESIZE */
    /* server -> client */
    FWS_REPLY = 100,
    FWS_EVENT,
    FWS_WINDOW_MOVED,
    FWS_ACTIVATED,
    FWS_DISPLAY_CHANGED,
};

typedef struct {
    uint32_t type;
    uint32_t size;    /* of the body that follows */
    uint32_t serial;  /* a reply carries its request's */
    uint32_t window;  /* the window concerned, or 0 */
} FWSHeader;

typedef struct {
    double x, y, width, height;
} FWSRect;

/* FWS_HELLO */
typedef struct {
    uint32_t version;
    int32_t pid;
    char name[64];
} FWSHello;

/* reply to FWS_HELLO, and FWS_DISPLAY_CHANGED */
typedef struct {
    uint32_t connection;
    uint32_t display;          /* the main display's ID */
    double width, height;      /* points */
    double scale;              /* pixels per point */
    double refresh;            /* Hz */
} FWSDisplayInfo;

enum {
    FWS_WINDOW_OPAQUE = 1 << 0,
    FWS_WINDOW_SHADOW = 1 << 1,
    FWS_WINDOW_IGNORES_MOUSE = 1 << 2,
    FWS_WINDOW_WRITABLE = 1 << 3,  /* NSWindowSharingReadWrite; only told (kCGWindowSharingState) */
    FWS_WINDOW_TITLED = 1 << 4,    /* a document window: Fieldwork's window silhouette */
    FWS_WINDOW_DESKTOP = 1 << 5,   /* the server's desktop, listed as a window (FWS_DESKTOP_WINDOW) */
    FWS_WINDOW_NONACTIVATING = 1 << 6, /* a click in it leaves the active app active */
    FWS_WINDOW_PRIVATE = 1 << 7,   /* NSWindowSharingNone: on the screen, and in no picture of it */
};

/* FWS_CREATE_WINDOW, FWS_SET_FRAME */
typedef struct {
    FWSRect frame;    /* global display coordinates, points */
    int32_t level;    /* CGWindowLevel */
    uint32_t flags;
} FWSWindowSpec;

/* reply to FWS_CREATE_WINDOW, or to FWS_SET_FRAME with a new size; one fd is passed (a window's
   memory is laid out as below: length is all of it) */
typedef struct {
    uint32_t window;
    uint32_t pixel_width, pixel_height;
    uint32_t bytes_per_row;
    uint64_t length;
} FWSBuffer;

/* FWS_CAPTURE (ScreenCaptureKit, CGWindowListCreateImage): part of the screen composited
   afresh from some of the windows, `count` window IDs following. The reply's pixels are
   the rect at the display's scale, premultiplied BGRA. A private window (FWS_WINDOW_PRIVATE) is
   in none, as if it weren't there, but one that its own client asks for alone. */
enum {
    FWS_CAPTURE_DESKTOP = 1 << 0,   /* the desktop under the windows, whether listed or not */
    FWS_CAPTURE_CURSOR = 1 << 1,
    FWS_CAPTURE_SHADOWS = 1 << 2,
    FWS_CAPTURE_INCLUDE = 1 << 3,   /* only the windows listed (else all but them) */
};
typedef struct {
    FWSRect rect;      /* global display coordinates, points; empty: the whole display */
    uint32_t options;
    uint32_t count;
} FWSCapture;

/* The desktop the server draws under every window is listed as a window, as macOS's
   wallpaper window is: at the desktop level, the whole display, owned by the server. A
   capture draws it when the windows it asks for include it. */
enum { FWS_DESKTOP_WINDOW = 1 };
#define FWS_DESKTOP_LEVEL (-2147483623) /* kCGDesktopWindowLevel */

enum { FWS_ORDER_OUT = 0, FWS_ORDER_ABOVE = 1, FWS_ORDER_BELOW = -1 };

/* FWS_ORDER */
typedef struct {
    int32_t mode;
    uint32_t relative_to;  /* 0: all windows of the level */
} FWSOrder;

/* FWS_SET_LEVEL, FWS_SET_FLAGS */
typedef struct {
    int32_t value;
} FWSInt;

/* FWS_SET_ALPHA */
typedef struct {
    double alpha;
} FWSDouble;

/* FWS_SET_TITLE: UTF-8 follows */

/* FWS_FLUSH: the damaged area, in points relative to the window (empty: all), and the frame
   that was put there */
typedef struct {
    FWSRect rect;
    uint32_t frame;
} FWSFlush;

/*
 * A window's shared memory: two frames of bytes_per_row * pixel_height, then FWSFrames. The
 * client puts frame n in the half n & 1 and then says that n is the last; the server says which
 * half it is reading. So neither reads or writes what the other is at, and a client that is
 * ahead of the screen by a whole frame waits. (Memory that is new has frame 0, which is clear.)
 */
typedef struct {
    uint32_t last;      /* the client's: the last whole frame */
    uint32_t reading;   /* the server's: 1 + the half it reads, 0: none */
} FWSFrames;

static inline uint64_t
FWSWindowMemory(uint32_t bytes_per_row, uint32_t pixel_height)
{
    return 2 * (uint64_t)bytes_per_row * pixel_height + sizeof(FWSFrames);
}

static inline FWSFrames *
FWSWindowFrames(void *memory, uint32_t bytes_per_row, uint32_t pixel_height)
{
    return (FWSFrames *)(void *)((uint8_t *)memory + 2 * (uint64_t)bytes_per_row * pixel_height);
}

/* The server's: takes the last frame to read, and returns it. */
static inline uint32_t
FWSFrameTake(FWSFrames *f)
{
    uint32_t n = __atomic_load_n(&f->last, __ATOMIC_SEQ_CST);
    /* (what became the last meanwhile may have been written over; a client can't keep the server here) */
    for (int i = 0; i < 100; i++) {
        __atomic_store_n(&f->reading, (n & 1) + 1, __ATOMIC_SEQ_CST);
        uint32_t last = __atomic_load_n(&f->last, __ATOMIC_SEQ_CST);
        if (last == n)
            break;
        n = last;
    }
    return n;
}

static inline void
FWSFrameLeave(FWSFrames *f)
{
    __atomic_store_n(&f->reading, 0, __ATOMIC_SEQ_CST);
}

/* The client's: whether the frame after the last can be written, and that it has been. */
static inline int
FWSFrameFree(FWSFrames *f, uint32_t next)
{
    return __atomic_load_n(&f->reading, __ATOMIC_SEQ_CST) != (next & 1) + 1;
}

static inline void
FWSFrameDone(FWSFrames *f, uint32_t next)
{
    __atomic_store_n(&f->last, next, __ATOMIC_SEQ_CST);
}

/* FWS_SET_CURSOR. Each client has a cursor of its own, shown while the pointer is over its windows, or while
   it is the active one and the pointer is over none; so an app in the background doesn't change what
   the user sees. */
enum { FWS_CURSOR_ARROW, FWS_CURSOR_IBEAM, FWS_CURSOR_POINTING_HAND, FWS_CURSOR_RESIZE_LEFT_RIGHT,
       FWS_CURSOR_RESIZE_UP_DOWN, FWS_CURSOR_CROSSHAIR, FWS_CURSOR_CLOSED_HAND, FWS_CURSOR_OPEN_HAND,
       FWS_CURSOR_IMAGE, FWS_CURSOR_RESIZE_DOWN_RIGHT /* and up left */, FWS_CURSOR_RESIZE_UP_RIGHT,
       FWS_CURSOR_NOT_ALLOWED, FWS_CURSOR_DRAG_COPY, FWS_CURSOR_DRAG_LINK, FWS_CURSOR_CONTEXTUAL_MENU,
       FWS_CURSOR_DISAPPEARING, FWS_CURSOR_IBEAM_VERTICAL, FWS_CURSOR_ZOOM_IN, FWS_CURSOR_ZOOM_OUT };
typedef struct {
    int32_t shape;
    double hot_x, hot_y;
    uint32_t pixel_width, pixel_height;  /* FWS_CURSOR_IMAGE: BGRA premultiplied pixels follow, at the display's scale */
} FWSCursor;

#define FWS_CURSOR_MOST_PIXELS 1024 /* each way */

/* FWS_SET_CURSOR_VISIBLE (FWSInt): the client's cursor */
enum { FWS_CURSOR_HIDDEN = 0, FWS_CURSOR_SHOWN = 1, FWS_CURSOR_HIDDEN_UNTIL_MOVED = 2 };

/* FWS_WARP_CURSOR */
typedef struct {
    double x, y;
} FWSPoint;

/* reply to FWS_WINDOW_LIST: a count, then the entries, front to back */
typedef struct {
    uint32_t window;
    int32_t pid;
    int32_t level;
    uint32_t flags;
    uint32_t on_screen;
    double alpha;
    FWSRect frame;
    char owner[64];
    char title[128];
} FWSWindowInfo;

/* event types: CGEventType's values */
enum {
    FWS_EVENT_LEFT_DOWN = 1, FWS_EVENT_LEFT_UP = 2, FWS_EVENT_RIGHT_DOWN = 3, FWS_EVENT_RIGHT_UP = 4,
    FWS_EVENT_MOUSE_MOVED = 5, FWS_EVENT_LEFT_DRAGGED = 6, FWS_EVENT_RIGHT_DRAGGED = 7,
    FWS_EVENT_KEY_DOWN = 10, FWS_EVENT_KEY_UP = 11, FWS_EVENT_FLAGS_CHANGED = 12,
    FWS_EVENT_SCROLL = 22, FWS_EVENT_OTHER_DOWN = 25, FWS_EVENT_OTHER_UP = 26, FWS_EVENT_OTHER_DRAGGED = 27,
    /* queued by the client library, not sent by the server */
    FWS_EVENT_APP_ACTIVATED = 1000,    /* FWS_ACTIVATED with active 1 */
    FWS_EVENT_APP_DEACTIVATED = 1001,  /* FWS_ACTIVATED with active 0 */
    FWS_EVENT_WINDOW_MOVED = 1002,     /* FWS_WINDOW_MOVED: the new frame in x, y, delta_x (width), delta_y (height) */
    /* sent by the server: a registered hot key, pressed or released (its id in button) */
    FWS_EVENT_HOTKEY_DOWN = 1003, FWS_EVENT_HOTKEY_UP = 1004,
    /* drags between apps (FWS_DRAG): a message for the window `window` (key_code the phase,
       button the drag's sequence number, click_count the message's id, modifiers the
       source's operations), delivered to the window's owner with x, y in the window; and
       the owner's reply to message click_count (modifiers the operation it takes),
       delivered to the client that sent the message */
    FWS_EVENT_DRAG = 1005, FWS_EVENT_DRAG_REPLY = 1006,
    /* the pointer went from the window to another client's, or to none */
    FWS_EVENT_POINTER_LEFT = 1007,
    /* windows came, went, moved or changed places, or another app became active (to clients that watch) */
    FWS_EVENT_WINDOWS_CHANGED = 1008,
    /* a button went down in another client's window while this one shows a menu */
    FWS_EVENT_DOWN_OUTSIDE = 1009,
    /* the Instrument Bar came, went or changed its width (FWSInputState has the ends) */
    FWS_EVENT_INSTRUMENTS_CHANGED = 1010,
    /* to the login window: the user asks to log out, restart or shut down (FWS_SESSION_* in button) */
    FWS_EVENT_SESSION_REQUEST = 1011,
    /* to the Instrument Bar: the screen has been locked (button 1) or unlocked (0) */
    FWS_EVENT_SCREEN_LOCKED = 1012,
    /* the keyboard has another layout (FWSInputState has which) */
    FWS_EVENT_KEY_LAYOUT_CHANGED = 1013,
    /* an edge of the window is being dragged (FWS_SET_RESIZING): key_code the phase, button the edges,
       click_count a number to answer with, x, y, delta_x (width) and delta_y (height) the frame it would have */
    FWS_EVENT_RESIZE = 1014,
};

/* FWS_EVENT_RESIZE's phase */
enum { FWS_RESIZE_BEGIN = 1, FWS_RESIZE_CHANGE = 2, FWS_RESIZE_END = 3 };

/* A window's edges, for dragging. */
enum { FWS_EDGE_LEFT = 1, FWS_EDGE_RIGHT = 2, FWS_EDGE_TOP = 4, FWS_EDGE_BOTTOM = 8, FWS_EDGE_ALL = 15 };

/*
 * FWS_SET_RESIZING. The server has the pointer near a window's edges, so a drag there is its own: it
 * works out the frame within these limits and asks the app for it (FWS_EVENT_RESIZE), one frame at a
 * time. The app sets the frame it wants to have (FWS_SET_FRAME) and answers (FWS_RESIZED). While an app
 * doesn't answer, the window has the frame on the screen all the same, with what the app last drew.
 */
typedef struct {
    double min_width, min_height, max_width, max_height; /* the frame's */
    double step_width, step_height;     /* the size changes by multiples of these; 0: any */
    double ratio_width, ratio_height;   /* the size less the insets keeps this ratio; 0: none */
    double inset_width, inset_height;
    double top;                         /* the top edge can't be dragged above this (the menu bar) */
    uint32_t edges;                     /* FWS_EDGE_*; 0: not resizable */
    uint32_t reserved;
} FWSResizing;

/* FWS_RESIZED */
typedef struct {
    uint32_t number;   /* the event's click_count */
    uint32_t refused;  /* the window isn't to be resized now (a modal window is in front) */
} FWSResized;

/* A key's `length` when it's posted without characters: the server gives it those of the keyboard's
   layout, as it does the keys of the keyboard itself (which types a dead key as no character). */
#define FWS_KEY_BY_LAYOUT 0xFFFFFFFFu

/* A drag message's phase (FWS_EVENT_DRAG's key_code). */
enum { FWS_DRAG_ENTER = 1, FWS_DRAG_UPDATE = 2, FWS_DRAG_EXIT = 3, FWS_DRAG_DROP = 4, FWS_DRAG_END = 5 };

/* FWS_EVENT, FWS_POST_EVENT */
typedef struct {
    uint32_t type;
    uint32_t window;          /* the window it goes to, or 0 */
    double timestamp;         /* seconds since boot, as systemUptime; posting: when it happened, or 0 */
    double x, y;              /* in the window, points, y down from its top */
    double screen_x, screen_y;
    uint64_t modifiers;       /* CGEventFlags */
    uint32_t button;
    uint32_t click_count;
    double delta_x, delta_y;  /* scrolling, points; or mouse deltas */
    uint32_t key_code;        /* macOS virtual key code */
    uint32_t is_repeat;
    uint32_t length;          /* characters */
    uint16_t characters[8];
    uint16_t unmodified[8];
} FWSEvent;

/* FWS_WINDOW_MOVED (server -> client, when the server moves a window) */
typedef struct {
    FWSRect frame;
} FWSMoved;

/* FWS_SET_GUIDES: Fieldwork's marks while a window is dragged (points, global display coordinates) */
enum { FWS_GUIDE_LINE = 1, FWS_GUIDE_ZONE = 2, FWS_GUIDE_ZONE_LIT = 3 };
typedef struct {
    FWSRect rect;
    uint32_t kind;
    uint32_t reserved;
} FWSGuide;

/* The desktop's own processes: one client has each, until it goes. */
enum { FWS_ROLE_INSTRUMENT_BAR = 1, FWS_ROLE_RAIL = 2, FWS_ROLE_LOGIN_WINDOW = 3, FWS_ROLE_LOCK = 4 };

/* FWS_SET_SESSION. When a session ends (or its login window goes), so does every other
   client's connection. */
typedef struct {
    uint32_t uid;
    uint32_t open;
} FWSSession;

/* FWS_SESSION_REQUEST */
enum { FWS_SESSION_LOG_OUT = 1, FWS_SESSION_RESTART = 2, FWS_SESSION_SHUT_DOWN = 3,
       /* The server locks the screen itself, at once, and then tells the login window, which asks for the
          password in a process with FWS_ROLE_LOCK. Until the login window says FWS_UNLOCK the server draws
          and gives input to that process alone, and to nobody while there is none. */
       FWS_SESSION_LOCK = 4 };

/* FWS_SET_INSTRUMENTS: what the active app leaves of the menu bar at its left and right, points */
typedef struct {
    double left, right;
} FWSInstruments;

/* FWS_ACTIVATED: the app became (1) or stopped being (0) the active one; 2: it became active
   by FWS_ACTIVATE_APP, not by a click, so its last key window is key again */
typedef struct {
    int32_t active;
} FWSActivated;

/* FWS_REGISTER_HOTKEY / FWS_UNREGISTER_HOTKEY: a key and the modifiers (CGEventFlags:
   Command, Shift, Option, Control) that must be down with it, exactly */
typedef struct {
    uint32_t id;
    uint32_t key_code;
    uint64_t modifiers;
} FWSHotKey;

/* FWSInputState's flags. While the keyboard goes to a client that's taking a password (its
   window is key, and it has FWS_SECURE_INPUT on), the server keeps no record of the keys
   and gives other clients none: they aren't in FWSInputState, and a hot key needs Command or
   Control. */
enum { FWS_INPUT_SECURE = 1, FWS_INPUT_SESSION = 2 /* there's a login window to log out to */, FWS_INPUT_LOCKED = 4 };

/* reply to FWS_INPUT_STATE: what the user is holding down, and where the cursor is */
typedef struct {
    double x, y;              /* the cursor, points, y down from the top of the display */
    uint64_t modifiers;       /* CGEventFlags */
    uint64_t buttons;         /* bit n: mouse button n is down */
    uint8_t keys[16];         /* bit k: virtual key k is down */
    double last_event;        /* seconds since boot of the last input event */
    uint32_t counts[32];      /* input events seen, by type (FWS_EVENT_*, below 32) */
    int32_t active_pid;       /* the active app, or 0 */
    uint32_t flags;           /* FWS_INPUT_* */
    FWSInstruments instruments; /* the Instrument Bar's ends of the menu bar; 0 without one */
    char key_layout[64];      /* the keyboard layout's identifier (com.apple.keylayout.US) */
} FWSInputState;

/* The viewer backend's stream (TCP): frames out, input in. */
#define FWS_VIEWER_PORT 5901
enum { FWS_VIEWER_FRAME = 1, FWS_VIEWER_INPUT = 2, FWS_VIEWER_HELLO = 3, FWS_VIEWER_FRAME_DEFLATED = 4,
       FWS_VIEWER_ATTACH = 5 };
/* Over a serial line (--viewer-tty; the VM's tunnel UART) the server is silent until the
 * viewer sends FWS_VIEWER_ATTACH (no body), as bytes sent with no viewer at the other end are
 * lost and a viewer may join mid-stream. It answers with FWS_VIEWER_SYNC, then HELLO and
 * the whole screen. Frames on such a line are FWS_VIEWER_FRAME_DEFLATED: the rect, then its
 * rows as raw deflate (RFC 1951). */
#define FWS_VIEWER_SYNC "FWSSYNC1"
/* Until a viewer attaches, the server says it's there every two seconds. The viewer sends
 * nothing before it hears this: bytes sent before the guest opens its end of the line are
 * lost, and filling the guest's receive FIFO then stalls the line's input. */
#define FWS_VIEWER_BEACON "FWSBEACN"
typedef struct {
    uint32_t type;
    uint32_t length;  /* of what follows */
} FWSViewerHeader;
/* FWS_VIEWER_HELLO, server -> viewer */
typedef struct {
    uint32_t pixel_width, pixel_height;
    double scale;
} FWSViewerHello;
/* FWS_VIEWER_FRAME: a damaged rect in pixels, then its BGRA rows */
typedef struct {
    uint32_t x, y, width, height;
} FWSViewerFrame;
/* FWS_VIEWER_INPUT: an FWSEvent with screen coordinates in points (window and x, y unused) */

#endif
