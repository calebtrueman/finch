# Finch's window server

Apple's WindowServer and SkyLight are closed, so Finch writes its own
window server and compositor (Phase 2, `docs/ROADMAP.md`). Where its output
goes and where its input comes from is `docs/design/WINDOWSERVER-DISPLAY.md`.
This note covers the server itself and how apps talk to it.

## Pieces

- **`finch-windowserver`** (`userland/WindowServer`): a daemon owning the
  screen. It keeps the windows (frame, level, order, alpha, shadow, title,
  owner), composites them into frames, owns the cursor, and routes input to
  the app that should get it.
- **The client library**, in CoreGraphics (`CGWindowServer.cpp`), with
  Finch-private `FWS*` functions. CoreGraphics' public window, display and
  event APIs are built on it (`CGWindowListCopyWindowInfo`, `CGMainDisplayID`,
  `CGDisplayBounds`, `CGEventPost`, `CGWarpMouseCursorPosition`, ...), and
  Finch's AppKit uses it for its windows and events. On macOS the same split
  is SkyLight's `CGS*` API under AppKit.
- **Backends**, chosen when the server starts: where frames go and where
  input comes from. First the host viewer (frames out over TCP to a window
  on the host, input back the same way: `tools/vz/finch-viewer`), and a
  headless one for tests. A direct-display backend comes with bare metal.

## Protocol

A Unix-domain stream socket (`/tmp/finch-windowserver`, or
`FINCH_WINDOWSERVER_SOCKET`). Every message is a fixed header (type, size,
serial) and a body; requests that need an answer get a reply with the same
serial. Window backing stores are shared memory: the server creates each
one and passes its file descriptor to the client (`SCM_RIGHTS`), which maps
it. The client draws into a private back buffer of the same size with a
CGBitmapContext, and a flush copies that to the shared memory before telling
the server. The server composites whenever anything changes on screen, so the
shared memory has two frames and two words that say which is the last whole one
and which the server is reading: the client writes only to the other, and waits
only when it is a whole frame ahead of the screen (at most a second, should the
server have stopped). When the server finds a frame whose flush it hasn't read yet,
it draws all of the window. So no picture has parts of two frames
(`userland/tests/ws-tear-test.c`). The same transport works on
the host, in the Tier 1 and Tier 2 VMs, and on bare metal, and needs no
launchd registration while Finch is developed on macOS.

One thing goes another way: layer trees shown by other processes, and IOSurfaces looked up by
ID (`contexts.cpp`). They need Mach ports, so the server also has a Mach service,
`com.apple.CARenderServer`, on a thread of its own ([QUARTZCORE.md](QUARTZCORE.md), "Showing
another process's layers"). A server on another socket has another name for it.

### The system's server

launchd starts one with the system (`org.finch.windowserver`, `finch-windowserver --system`) if there's a
display for it ([WINDOWSERVER-DISPLAY.md](WINDOWSERVER-DISPLAY.md), "Which display"). It's on the default socket,
which any user can reach, and it decides who gets in by the peer's uid, the kernel's word
(`system-display.h`): root always, and the user of the graphical login while there is one. So a
text login of someone else can't draw on that screen, read its keys or capture it. Layers shown
between processes follow the same rule. A server started by hand admits whoever
reaches its socket, as before. A client in turn only talks to a server that belongs to root or
to its own user, so nobody can put a false one in the default place.

The login window has a role (`FWS_ROLE_LOGIN_WINDOW`; root's only, on the system's server). It says when a
session begins and ends; at the end, or when the login window goes, every other client's
connection closes. The Instrument Bar's request to log out, restart or shut down is passed on to it.

### Secure input

A client that's taking a password says so (`CGSSetSecureEventInput`, Carbon's
`EnableSecureEventInput`; `NSSecureTextField` does while it's edited). While one of its windows has the
keyboard, the server doesn't record which keys are down or count them, so
`CGEventSourceKeyState` and the like tell other processes nothing, and a hot key takes a key only
with Command or Control. `IsSecureEventInputEnabled` is true for everyone then. Unlike macOS's,
it stops when another app's window is key: a process that forgets to turn it off doesn't
keep hot keys from the rest. The server and the client library clear the buffers that keys
went through.

### The lock

`FWS_SESSION_LOCK`, from the Instrument Bar while there is a session, locks the screen in the server itself, before
anyone is asked for a password. From then until the login window's `FWS_UNLOCK` the server draws, and gives
the pointer and the keyboard to, windows of the client with `FWS_ROLE_LOCK` only (root's, on the system's server). If
that client goes, there is just the desktop, and nobody gets the input. Hot keys do nothing, the state of the keys isn't
told, a capture has only the capturer's own windows in it, and the session's processes can't post events. A drag
under way ends without a drop. Apps go on running and drawing; the one that was active is again
afterwards. Should the login window itself go, so does the session, with all its clients. `CGSessionCopyCurrentDictionary`
has `CGSSessionScreenIsLocked` meanwhile, and the bar posts `com.apple.screenIsLocked` and `…Unlocked`.
`ws-session-test` tries the ways round it.

### When events happen

An event's time is when it was made, on `systemUptime`'s clock: `FWSPostEvent` writes it in the posting process, and a
viewer's own times are carried over to the server's clock by the smallest difference seen between the two. Click counts
are counted from those times, so two clicks are a double click however late the server or the app gets to them.

The messages are in `userland/WindowServer/FinchWSProtocol.h`:

- connection: hello (the client's pid and name) and the display's size,
  scale and refresh rate in reply;
- windows: create (frame, level, flags), set frame, order (in, out, above or
  below another), set level, alpha, opacity, shadow, title, flush (a damaged
  rect, after drawing), destroy; a resize sends a new buffer;
- the cursor: set (standard shape or an image), warp, hide and show;
- queries: the window list (for `CGWindowListCopyWindowInfo`), the display;
- captures: part of the screen composited afresh from chosen windows (those
  listed, or all but those listed), with or without shadows and the cursor,
  returned as a shared buffer; ScreenCaptureKit, `CGWindowListCreateImage` and
  SkyLight's window captures use it. The desktop is listed as a window (ID 1,
  at the desktop level, the whole display, owned by the server), as macOS's
  wallpaper window is, so a capture of "every window but mine" includes it and
  `kCGWindowListExcludeDesktopElements` leaves it out;
- events, server to client: mouse (moved, dragged, down, up, for each
  button), scroll, key (down, up, flags changed), with the window and the
  location in it, the screen location, modifiers, key code (macOS virtual
  key codes), characters, click count and timestamp; window moved; app
  activated; display changed.

## The keyboard's layout

The server has the session's keyboard layout (`FWS_SET_KEY_LAYOUT`; `FWSInputState.key_layout` says which,
and every client hears `FWS_EVENT_KEY_LAYOUT_CHANGED`) and gives the keys of the keyboard their
characters by it, whatever the viewer's host made of them. A key that is posted without
characters (`FWS_KEY_BY_LAYOUT`, a `CGEventPost` with no string of its own) gets them the same way; one that has
its own keeps them. Return, the arrows and the function keys are the same in every layout and are
left as they come. While the screen is locked only root's processes may change the layout.

The layouts are tables in `userland/KeyLayouts`, compiled into what uses them: the server, CoreGraphics
(`CGEventCreateKeyboardEvent`), AppKit (dead keys) and HIToolbox (Text Input Sources, with 'uchr' data made from
the tables). `ask.c` writes them by asking a Mac's `UCKeyTranslate` what each key types; no layout file is
read or copied. A dead key arrives as a key without characters. AppKit shows its accent as marked text
in a text view until the next key, and types what the two make; Delete takes the accent back, and a
command leaves it typed. `TISSelectInputSource` and `NSTextInputContext` choose the layout, and
keep the choice in `com.apple.HIToolbox` as macOS does. Unlike Apple's U.S. layout, Finch's combines an acute accent
with the J of Caps Lock as with Shift's. Only keyboard type 40's (ANSI's) table is there; the ISO keyboards'
types gave the same characters.

## Coordinates and buffers

Window frames are in CG's global display coordinates: the origin at the main
display's top left, y down, in points. Buffers are in pixels at the
display's scale, 8-bit BGRA, premultiplied (`kCGImageAlphaPremultipliedFirst
| kCGBitmapByteOrder32Little`), which Skia draws in place.

## Compositing

The server composites with Skia (the library under Finch's CoreGraphics)
into a frame buffer the size of the display: the desktop, then each
ordered-in window from the back (an image over its shared buffer, with its
alpha and, if it asks, a blurred shadow), then the cursor. It recomposes
only the damaged area, when a window flushes, moves, resizes or changes
order, and hands that rect to the backend.

## Input routing

Mouse events go to the window under the pointer, or, while a button is
held, to the window the press went to. Key events go to the key window: the
last window the active app ordered front and asked to make key. Moving a
window is the app's business (AppKit tracks the drag and sets the frame).

Drags between apps: the app running a drag finds the frontmost window under the
pointer in the window list; when another app owns it, the app sends that window
FWS_DRAG messages (enter, update, exit, drop, end) and the server delivers each to the
window's owner as an FWS_EVENT_DRAG event. The owner answers with FWS_DRAG (an
FWS_EVENT_DRAG_REPLY carrying the operation its destination takes), which the server
routes back to the sender by message id; a message for a window that's gone is answered
at once, with no operation. The drag pasteboard is the pasteboard server's.

## Windows that aren't to be captured

A window whose `sharingType` is `NSWindowSharingNone` (a password manager's, a call's own controls) is on the
screen and in no picture of it: `FWS_CAPTURE` and `FWS_SNAPSHOT` draw what is behind it, so a screenshot,
a recording and `CGWindowListCreateImage` all go without. Its own process can still have its picture by asking for
that window alone. The window list goes on listing it, with `kCGWindowSharingState` 0.

## Cursors

Each client has a cursor of its own: one of the shapes, which the server draws, or
an image with a hot spot (`FWS_CURSOR_IMAGE`, pixels at the display's scale). The one
on the screen is that of the client whose window is under the pointer, or had it when
the button went down, and over no window the active client's. An app in the background
can set, hide or show only its own. Hidden "until the mouse moves" ends with the next
move. Over an edge that can be dragged the server shows which way it goes.

Which cursor an app sets is AppKit's affair (`FinchPointer.m`): the frontmost cursor
rect or cursor-updating tracking area under the pointer has it, cursor rects only in
the key window, and it stays while a button is down. A view whose geometry in the
window has changed gets `updateTrackingAreas`, `discardCursorRects` and
`resetCursorRects`, and its subviews do, with the window's next display.

## Resizing

A window's edges are the server's. The app says which of them the user can drag and within what limits
(`FWS_SET_RESIZING`: least and most size, steps, proportions, how high the top may go). A press within 4
points outside the frame or 3 inside it takes hold of an edge, within 14 of a corner of both; the
pointer shows which way it goes, and what is in front of an edge comes first. The app's views don't hear that press.

The server works out the frame for the pointer (Option moves the opposite edge as well, Shift keeps the
proportions) and asks the app for it with `FWS_EVENT_RESIZE`, one at a time: the next goes out when
the app has answered the last (`FWS_RESIZED`), with wherever the pointer is by then. The app has the last word on
its frame (`windowWillResize:toSize:`), or refuses, as when a modal window is in front. If no answer comes
within a tenth of a second, the window has the new frame on the screen without the app, with what the
app last drew, each row carried on to the side and the rest in one colour, until the app catches up.

After any change of size, the server shows the last picture until the app has flushed one of the new size, so
a window is never seen empty in between.

In AppKit (`FinchWindowResizing.m`) the first question begins a live resize when the app next handles events: the
notifications, `viewWillStartLiveResize`, `viewDidEndLiveResize`, and the run loop in the event tracking mode
in between. `appkit-resize-window-test` has all of it.

## The host viewer

`tools/vz/finch-viewer` (a host-side dev tool, built with
`tools/vz/build-viewer.sh`; it uses the host's AppKit and is not part of
Finch) is the other end of the TCP backend. It connects to the server's
viewer port, retrying until the server is up and again if it goes away,
opens a window the display's size in points, and applies each
`FWS_VIEWER_FRAME` (a damaged rect in pixels and its BGRA rows) to a copy of
the screen drawn at the window's backing scale. Mouse (moved, dragged,
down and up for each button), scroll (points) and key events (down, up,
flags changed: virtual key code, `CGEventFlags`, characters) go back as
`FWS_VIEWER_INPUT` events in display points, y down; the server does click
counts and draws the cursor, so the host's is hidden over the view.

    finch-windowserver --viewer 5901 --size 1280x800 --scale 2   # in the VM or on the host
    tools/vz/finch-viewer [host[:port]]                          # default 127.0.0.1:5901

For tests, `--dump PATH [--frames N]` writes the view's rendering as a PNG
after N frames and exits, and `--test-input X,Y` posts a click, a right
click, a scroll and a shifted key press at X,Y through the view's event
handlers, then exits.

## Status

- 2026-10-08: design; server and client in progress.
- 2026-10-08: `finch-windowserver` and CoreGraphics' client work: windows,
  levels and ordering, alpha, shadows, titles, resizing with a new buffer,
  the cursor, input routing (capture while a button is held, click counts,
  the key window, activation), the window list (`CGWindowListCopyWindowInfo`),
  displays (`CGMainDisplayID`, `CGDisplayBounds`, ...), and a snapshot for
  tests. Backends: headless, and the TCP viewer stream (the host viewer is
  next). `finch-ws-test` (Finch-only, against `ws-test.expected`) passes on
  the host and in the VM.
- 2026-10-08: the host viewer, `tools/vz/finch-viewer`: frames (the full
  screen on connect, then damaged rects) and input (mouse, scroll, keys)
  work end to end against `finch-windowserver --viewer` on the host, with a
  client drawing a window; it waits for the server and reconnects, taking a
  new display size.
- 2026-10-10: the viewer over a serial line (`--viewer-tty PATH`): the emulated M4 has no
  network, so `tools/vm/desktop.sh` puts the window server on the guest's tunnel UART
  (`/dev/cu.qemuport0`, a TCP port on the host through QEMU) and `finch-viewer --line`
  shows it live. Until a viewer attaches the server sends a beacon every two seconds, and
  the viewer sends nothing before it hears one. Bytes sent before the guest opens its end
  are lost, and filling the guest's receive FIFO stalls the line's input. Then ATTACH, a
  sync marker, HELLO and the whole screen. Frames on the line are deflated (raw deflate);
  the line carries about 350 KB/s, so the VM's display is at 1x. The line is opened with
  CLOCAL so a viewer leaving doesn't hang it up.
