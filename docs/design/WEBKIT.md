# WebKit

WebKit is the framework that blocks the most apps ([APPS.md](../APPS.md)). Apple publishes
its source, so Finch builds Apple's: JavaScriptCore, then WebCore and WebKitLegacy, whose
`WebView` draws a page in the app's own process, and WebKit, whose `WKWebView` draws it in
others, on Finch's frameworks alone. All of it is in the system's build and works in the VM, with pages from a
local server and in a window on screen, for every user since 2026-12-28: dirhelper makes their folders under
`/private/var/folders`, and the kernel lets WebKit's processes ask about the app they work for. Sites on the internet haven't been
tried ([below](#the-plan)).

## The source

`userland/projects.txt` pins tag `WebKit-7624.1.16.11.4` of Apple's
`apple-oss-distributions/WebKit`, commit `badd14b6a3837bc404f0391ac2e7fc5ece552b81`. It is
the tag Apple's own manifest for macOS 26.4 names, and what the framework of macOS 26.4.1
says it is (bundle version 21624.1.16.11.4, library version 624.1.16).

The whole tree is large, mostly tests, so `tools/fetch-src.sh` makes a sparse checkout
without other history: `userland/oss/WebKit.sparse` lists the folders. JavaScriptCore needs
about 120 MB on disk.

## JavaScriptCore

`userland/JavaScriptCore/build.sh` builds bmalloc, libpas, WTF, JavaScriptCore and the `jsc`
tool with WebKit's own Xcode projects, for arm64e, unpatched. As in Apple's framework, WTF
and bmalloc are inside JavaScriptCore, and ICU is the system's libicucore. It takes about
five to eight minutes with four compilers and leaves a 28 MB library.

The projects' `Production` configuration is used, with Xcode's public SDK, because `Release`
includes a file Apple doesn't publish. `Production` looks for the products of earlier
projects in Apple's internal SDK, so the script points those settings at the build folder.
Two more differences from Apple's build:

- No link-time optimisation, which takes several GB of memory.
- No link to BrowserEngineCore, which the public source never calls.

### What matches Apple's

- Exports: 5,668 of Apple's 5,669 symbol list. Apple's has three that only its internal
  build compiles (`WTF::applicationAuditToken`, `WTF::setApplicationAuditToken` and one of the
  disassembler's); Finch's has one extra (`WTF::Thread::s_key`).
- `finch-javascriptcore-test` (598 lines) and `finch-javascriptcore-swift-test` (24) print the
  same on Apple's framework and on Finch's over Finch's Foundation, CoreFoundation, Security
  and ICU: evaluation, exceptions, conversions both ways, JSExport, blocks, promises, typed
  arrays, garbage collection with JSManagedValue, source URLs, WebAssembly, 16 threads and
  the C API's classes. They print the same with the JIT off (`JSC_useJIT=0`).

The tests found faults in Finch's own frameworks, now fixed: `-[NSInvocation invoke]` didn't
call a block when the signature was a block's, which every block given to JavaScript needs,
and NSNumber compared NaN and large integers with doubles differently from Apple's.

### JIT, PAC and memory

All the tiers are on: the LLInt interpreter, Baseline, DFG and FTL, and WebAssembly's. A
summing loop on the build Mac:

| | Finch's | Apple's |
|---|---|---|
| All tiers | 13 to 14 ms | 13 ms |
| No FTL (`JSC_useFTLJIT=0`) | 58 ms | |
| No DFG (`JSC_useDFGJIT=0`) | 92 ms | |
| No JIT (`JSC_useJIT=0`, or refused) | 228 to 240 ms | 249 to 277 ms |

What the JIT needs from the system:

- **`MAP_JIT` memory.** JavaScriptCore maps one executable region at start. The kernel allows
  that to a process without the hardened runtime, or with
  `com.apple.security.cs.allow-jit`. If the mapping is refused, JavaScriptCore runs in the
  interpreter and everything still works, except that WebAssembly is slow.
- **The sandbox.** Finch's checks `MAP_JIT` as `dynamic-code-generation`, so a sandboxed
  program needs a profile that allows it.
- **A way to write to that region.** On hardware where a thread can switch its own view
  (SPRR, on every Apple silicon Mac), `pthread_jit_write_protect_np`. Where
  `pthread_jit_write_protect_supported_np()` says no, JavaScriptCore maps the region a second
  time, writable, at an address only a generated execute-only copy routine knows.
- **PAC.** The library is arm64e, and signs return addresses, code pointers and JIT code.
- **Address space.** The Gigacage reserves 64 GB of addresses (not memory) for typed arrays'
  contents, plus up to 4 GB of random offset.

Apple's build also asks whether the process has the entitlement before it tries. The public
source leaves that check to the kernel, so on macOS an unhardened, unentitled process gets
the JIT with Finch's framework and only the interpreter with Apple's. `jsc` is signed with
the entitlement.

**In the VM** (2026-12-27) `finch-javascriptcore-test` and `finch-javascriptcore-swift-test`
print the same as Apple's on the build Mac. The darwin-vm has no SPRR, so JavaScriptCore should
take the second-mapping path there; which path it took, and its speed, weren't measured. On the
build Mac, claiming that SPRR is missing crashes with SIGBUS, which proves little, since the
hardware still enforces it. If a JIT fault is suspected, compare with `JSC_useJIT=0`.

## The rest of WebKit

### What Apple ships and publishes

`WebKit.framework` holds WebCore and WebKitLegacy as sub-frameworks and six XPC services:
WebContent (with CaptivePortal, EnhancedSecurity and Development variants), Networking and
GPU. The tag has the source of all of it. Sizes:

| Folder of `Source/` | Source, MB | Compiled files | Apple's code (`__TEXT`), MB |
|---|---|---|---|
| JavaScriptCore, WTF, bmalloc | 84 | 1,810 | 27 |
| WebCore (with PAL) | 114 | 5,322 | 58 |
| WebKit | 46 | 2,558 | 22 |
| WebKitLegacy | 4 | 303 | 2 |
| WebGPU | 2 | 70 | not measured |
| WebInspectorUI | 19 | 1 | not measured |
| ThirdParty/ANGLE (WebGL) | 91 | 1,379 | not measured |
| ThirdParty/libwebrtc | 336 | 1,718 | not measured |

The port to build is Apple's own Mac port (`PLATFORM(MAC)`): apps use its Objective-C and
Swift API and it draws through the frameworks Finch already has. The GTK, WPE and Windows
ports have none of that API.

### What Finch's frameworks lack for it

Apple's macOS 26.4.1 binaries checked against Finch's `build/root` with
`tools/check-imports.py` (symbols they import that Finch doesn't export):

| Library | Missing | Mostly in |
|---|---|---|
| WebCore | 221 | CoreText 50 of 209, CoreGraphics 46 of 293, CFNetwork 37 of 93, CoreUI 33 of 33 (its drawing keys), AppKit 24 of 362, Network 12 of 16 |
| WebKitLegacy | 23 | AppKit 8, CFNetwork 6, Carbon 4 |
| WebKit | 150 | Network 34 of 98 (WebTransport), AppKit 21 of 238, CoreServices 19 of 32, CFNetwork 15 of 45, IOKit 15 of 23 (HID), CoreGraphics 13 of 119, Security 8 |

That was the start. Finch now has every symbol that its own builds of WebCore and WebKitLegacy
import, and those that WebKit's import without a weak link. What WebCore's were for:

- **CFNetwork's C API for cookies, caches and storage sessions** (`CFHTTPCookieStorage*`,
  `CFURLCache*`, `_CFURLStorageSession*`). The Networking process is built on it.
- **CoreText's CSS matching and shaping** (`CTFontDescriptorCreateForCSSFamily`,
  `kCTFontCSSWeightAttribute`, `CTFontShapeGlyphs`, the `kCTFontWeight*` values). No text
  is laid out without them.
- **CoreGraphics' delegate and style contexts** (`CGContextDelegate*`, `CGStyle*`,
  `CGIOSurfaceContext*`, `CGGState*`): recording drawing for the GPU process, shadows and
  blurs, and drawing into shared surfaces.
- **`NSScrollerImp`, elastic scrolling and the kill ring** in AppKit, and CoreUI's control
  drawing, for scroll bars, form controls and editing.
- **`CALayerHost`** in QuartzCore: done, below.

Apple's WebKit links strongly against private frameworks Finch doesn't have: AppServerSupport (1
symbol), ApplePushService (3), AuthKit (1) and RunningBoardServices (5), plus
URLFormatting and UIIntelligenceSupport, from which it takes no symbol. Finch's build does without
them, by a patch and settings. The other missing
libraries are linked weakly: WebGPU, ANGLE, libwebrtc, SceneKit, NetworkExtension,
CorePrediction, PowerLog and WritingTools. libxslt is built from Apple's source, and
libAccessibility has the one setting WebCore asks it for.

WebKit also opens frameworks as it needs them (its `SOFT_LINK` macros), which import lists
don't show. Outside the iOS folders it names 83 that macOS has. Finch has 32 of them. The 51
others are 10 public (ARKit, CompositorServices, CoreHaptics, CoreML, CoreTelephony,
MediaToolbox, NaturalLanguage, SafariServices, ScreenTime, Speech) and 41 private, mostly for
Apple Pay, data detectors, translation, writing tools and content filtering. Most serve one
feature, but not every use checks that the framework loaded, so each needs reading.

### What the processes need

WebKit can't draw a page in the app's own process: `WKWebView` always starts the others.

1. **Services in a framework.** Done: finch-init starts the services of frameworks the app
   has loaded, so `WebKit.framework`'s are found ([XPC.md](XPC.md), "XPC services").
2. **Several instances of one service.** Done: `xpc_connection_set_oneshot_instance`,
   `xpc_connection_set_instance` and `xpc_connection_set_bootstrap` work, with `RunLoopType`
   `NSRunLoop` and `_MultipleInstances` as WebKit's services have them. WebKit's own run
   on them in the VM.
3. **Showing another process's layers.** WebKit sends layer properties and IOSurfaces (its remote
   layer tree), and Finch's IOSurfaces cross processes. Contexts and fences between processes work
   too ([QUARTZCORE.md](QUARTZCORE.md), "Showing another process's layers"); WebKit wants them for
   video, which hasn't been tried.
4. **The sandbox.** WebKit applies its profiles itself, and keeps them compiled in a file named by
   `SANDBOX_BUILD_ID`. Finch's libsandbox compiles them and Finch's kernel enforces them, unchanged
   ([SANDBOX.md](SANDBOX.md)). Each process also quarantines itself, which Apple's kernel
   extension still handles: Finch needs a policy of its own before that can go. Extensions
   for IOKit classes aren't supported yet, so the ones WebKit asks for fail; they are for GPU drivers.
5. **Entitlements.** The JIT in WebContent needs `allow-jit`. The processes hand each other XPC
   endpoints, which they take only from one with `com.apple.private.webkit.use-xpc-endpoint`.

### WebView on Finch

`webview-test` loads a page in a WebKitLegacy `WebView`, off screen, once with Apple's frameworks
and once with Finch's, both with Finch's fonts. What it prints has to be the same: the text, the
box of every element, styles, fonts, images and a canvas's pixels. Each part of the picture has
to be close to Apple's:

| Part of the page | Mean difference, of 255 | Pixels in 1000 off by more than 48 |
|---|---|---|
| Latin text | 3.0 | 23 |
| Hebrew text | 1.8 | 12 |
| Heading, grid, canvas, SVG, table and list | under 1 | up to 7 |
| Form controls | 0.9 | 3 |
| Filters, conic gradient, clip, mask and a frame | 0.6 | 0 |
| Boxes, borders, shadows, images | 0.1 | 0 |

Text differs because Finch's glyphs are drawn by Skia. The page is loaded from a string and from
a file, and a file that isn't there fails as Apple's does. Then a `WebView` in a window scrolls,
takes clicks, typing and Tab, and follows a link. The window is never shown: the test sends the
events itself.

In the VM (2026-12-27) the test gives the same, but for a text field that is 193 points wide
where Apple's is 194, which moves what follows it on the line. The cause isn't known: on this Mac,
with the same fonts and at either screen scale, Finch gives 194.

Not tried: pages from the web, a page on a real screen, editing beyond a field and a simple
`contenteditable`, media, printing and accessibility. What is known to differ:

- a page printed or saved as PDF should lose its frames (not tried): WebKit draws them there with
  `-displayRectIgnoringOpacity:`, which in Finch draws only in the view's window;
- WOFF 2 fonts aren't read;
- with the system font, controls get slightly other sizes, as Finch's system font isn't Apple's;
- features whose frameworks Finch lacks (WebGL, WebGPU, WebRTC, 3D models) are missing.

On the build Mac, `tools/hide-absent.py` changes the test's copies so that they don't find the
Mac's own frameworks where Finch has none. Those would load over Finch's Foundation and stop the
process; in the image they aren't there.

### WKWebView on Finch's frameworks

`wkwebview-test` runs WebKit with its three processes (pages, network, GPU) on the build Mac, once
with Apple's frameworks and once with Finch's. What it prints is the same:

- a page from a string and from a file: text, the box of every element, its colours in a snapshot;
- script and its results, exceptions, `callAsyncJavaScript`, user scripts, message handlers;
- a custom URL scheme, the navigation delegate, back and forward, a refused navigation;
- alert, confirm, prompt and `window.open`; snapshots of a part and at another width;
- clicks, a double click, dragging over text, typing, Tab, the scroll wheel, a link to a fragment;
- pages of an HTTP server in the test: style sheet, script and image, cookies (also `HttpOnly`), a
  redirect, 404, Basic sign-in, `fetch`, `XMLHttpRequest`, a posted form;
- pages over TLS from a server in the test with a certificate of its own, over HTTP/2 and HTTP/1.1: refused, and
  loaded once the navigation delegate accepts it, with `serverTrust` set and several requests at once;
- downloads: a response kept as a file, a link with `download`, a blob, one the app starts, and one cancelled half
  way and resumed;
- the file picker's delegate (cancelled, one file, several), what a page reads of the files, and their upload;
- finding text: forwards, backwards, by case, round the end, across elements, and text that isn't there;
- a page as a PDF, and one printed to a file with its print styles and page breaks;
- a WAV sound and an H.264 video from a server: opened, sought, played to the end, pictures drawn to a canvas, and
  `canPlayType`;
- the web process killed, then another page.

It is the same with and without the GPU process. In that run launchd, libxpc, libsandbox and the
kernel are macOS's.

**In the VM** (2026-12-27) the whole test gives the same lines too: there finch-init starts the processes, and
Finch's libxpc, sandbox and kernel run them, with the JIT on. WebKit's sandbox profiles are enforced as they are. It was also
run without the GPU process, before the TLS step was added.

That test never shows its window and gives events to the view directly. `tools/vm/wkwebview-window.sh` shows a page in a
window of the VM instead: it clicks, types, moves the pointer and scrolls through the window server, waits for the page
to tell of each, and takes the screen's picture. When the page is seconds behind, a key can overtake a click: WebKit
queues them apart, on macOS as well.

A page of gradients, shadows, transforms, filters, a canvas, SVG, a frame and a scrolled box was
also compared by eye and by pixel: 1.6% of the pixels are off by more than 24 of 255, mostly at the
edges of text and shapes (Apple's side drew at 2x, Finch's at 1x). A thin double border came out solid,
perhaps for that reason.

What differs or is missing:

- a page that names no colours is black on white in every theme, as in Safari. A dark page
  (`color-scheme: dark`) has the values of Finch's Night theme, not macOS's dark ones;
- a text field is 155 points wide where Apple's is 156, by the system font's digits;
- media plays what Finch's AVFoundation does ([MEDIA.md](MEDIA.md)): H.264, AAC, ALAC, MP3, FLAC and PCM, and not HEVC,
  Dolby's sound, WebM or HTTP live streams. A sound or film that a page names by its address is fetched whole before it
  plays; one that it gives piece by piece (`MediaSource`, below) isn't;
- the print panel offers a PDF only, as elsewhere in Finch;
- not tried: WebSocket, service workers, storage kept on disk, PDFs as pages, full screen, drag and drop, input
  methods, the inspector, web extensions;
- accessibility doesn't cross processes, there is no push and no passkeys, and WebGL, WebGPU, WebRTC and
  3D models are off;
- these stop the process that uses them, as WebKit insists on classes and functions Finch lacks: parts of
  media (FairPlay keys, camera formats, AirPlay), form fields in PDFs and
  turning captured video.

### What its sandbox refuses

These are refusals that Apple's profiles mean, so nothing is missing for them:

- distributed notifications, in the page, network and GPU processes (the app's process gets them, by the names macOS's
  profiles allow);
- the user directory's service (`com.apple.system.opendirectoryd.libinfo`) in the page and GPU processes, unless WebKit
  hands them an extension for it. The network process may use it;
- the root certificates' file, in the network process: trustd judges for it.

### Building it

`userland/WebKit/build.sh`, a step of the system's build, builds WebCore, WebKitLegacy and WebKit with its processes
from the same tag, after JavaScriptCore, and installs them as `WebKit.framework` (87 MB, 26 of them WebKit and its
processes), signed with the entitlements above. With four compilers WebCore takes 30 minutes on a free M4, and WebKit with its
processes 35; on a busy one the whole step took two hours. `build.sh legacy`, `build.sh WebKit` and `build.sh install` do one part each. WebGL, WebGPU and
WebRTC are off, so ANGLE and libwebrtc aren't built (WebCore compiles 761 objects without them).
Apple's published tree expects Apple's internal SDK in places. What the public one needed:

- one BSD header from WebKit's own repository, absent from Apple's release, that shows code
  the declarations marked unavailable on macOS;
- the settings that name internal SDK folders pointed at the build folder, and empty
  WebKitAdditions lists;
- one patch of a few lines in seven files, mostly guards for code that assumes one of the
  features that are off;
- material backgrounds off, which use SwiftUI calls only Apple's SDK declares, and URLFormatting,
  from which nothing is used.

For WebKit there is a second patch, for what needs a system service Finch lacks (push, passwords
kept by the system, process assertions), and settings that turn off WebTransport, Liquid Glass and a few smaller features.

A third patch tells Finch's AppKit when WebCore asks it for a page's colours, so that these don't
follow the theme.

### The plan

1. **Fill WebCore's gaps.** Done.
2. **WebKitLegacy's `WebView` with a local page.** Done, above, and in the VM.
3. **The process model**: XPC services inside system frameworks, several instances of one,
   and one-shot instances, in finch-init and libxpc. Done, also with WebKit in the VM.
4. **WebKit's own gaps**, then `WKWebView` with a local page. Done, also in the VM and in a window there.
5. **The network process** over Finch's CFNetwork, for pages from the web. Done with a local server, also in the VM and
   over TLS, with a certificate the app accepts or one under a root the system trusts. The profile refuses the network
   process the roots, as on macOS, and trustd judges for it ([SECURITY.md](SECURITY.md)).
6. **The sandbox profiles** in Finch's kernel: done. Then media, then ANGLE for WebGL. WebRTC and WebGPU last: libwebrtc is
   the largest single part, and Finch's Metal has no device yet.

## What pages use (2026-12-28)

`wkwebview-pages-test` runs over a hundred small checks in a page with JavaScript on, one for each thing ordinary sites
use: loading, modules, workers, WebAssembly, storage, history, layout, fonts, canvas, SVG, sound, cryptography. The
answers are macOS's. It found that a page with an `<audio>` element ended the app: WebKit takes for granted that some
framework has put `CMTime` into `NSValue`, which is CoreMedia's part in Finch.

What it finds missing is left out of the comparison and runs by name (`missing` in its script). In order of how many
sites it breaks:

1. WebGL: maps, games, 3D. WebKit is built without ANGLE. ANGLE was tried alone (28 December, on the Mac): its 341 files
   build in minutes and it draws on Finch's software Metal device, once it's handed that device and not asked for the
   family Mac2 (`IsMetalRendererAvailable`, `requireGpuFamily2`, and WebKit's own `platformSupportsMetal`). Fifteen
   pictures of what WebGL 1 and 2 pages use (mipmaps, four samples, instances, uniform blocks, several targets, transform
   feedback, shadows, cube, 3D and half-float textures, queries) are the M4's to within 1 or 2 of 255, but for a cube map's
   corners and a noise that hangs on `sin`'s last bits. At 800 by 600 on a busy M4 a frame took 3 ms with one textured
   cube, 15 ms with a noise shader over all of it, 49 ms with a hundred small cubes and 111 ms with those in four samples,
   which is what WebGL asks for by default: many small draws are what is slow.
2. `getUserMedia` and WebRTC: calls and meetings.
3. WebM (VP8, VP9) and HEVC: few sites have no other format. AV1 is there.
4. WebCodecs, WebTransport, WebGPU: sites that use them mostly have another way.

### Films that a page gives in pieces

Video sites fetch a film in segments and give them to `MediaSource`. WebKit has them parsed by AVFoundation's
`AVStreamDataParser`, and shows and plays them through its sample buffer renderers ([MEDIA.md](MEDIA.md)). The checks
named `stream...` make a film of four colours and compare with macOS: what counts as buffered, small and broken pieces,
pieces out of order, removed or moved in time, seeking, playing to the end, and waiting for a piece that comes late.

On a Mac these have pictures only. WebKit's sandbox lets its GPU process at macOS's audio server and no other, so Finch
has no sound device there, its sound renderer fails, and WebKit gives up the film. The checks with sound
(`streamSound...`) run where the audio server is Finch's own.
