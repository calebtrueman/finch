# WebKit

WebKit is the framework that blocks the most apps ([APPS.md](../APPS.md)). Apple publishes
its source, so Finch builds Apple's: JavaScriptCore first, which is done, then WebCore and
WebKit, which build but don't run on Finch yet. There is no `WebKit.framework` in the image
until it can load a page: an app that needs it still fails to launch, with dyld naming the
missing library.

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

What they are for:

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
- **`CALayerHost`** in QuartzCore, below.

WebKit links strongly against private frameworks Finch doesn't have: AppServerSupport (1
symbol), ApplePushService (3), AuthKit (1) and RunningBoardServices (5), plus
URLFormatting and UIIntelligenceSupport, from which it takes no symbol. The other missing
libraries are linked weakly: libxslt (Apple publishes it), WebGPU, ANGLE, libwebrtc,
libAccessibility, SceneKit, NetworkExtension, CorePrediction, PowerLog and WritingTools.

WebKit also opens frameworks as it needs them (its `SOFT_LINK` macros), which import lists
don't show. Outside the iOS folders it names 83 that macOS has. Finch has 32 of them. The 51
others are 10 public (ARKit, CompositorServices, CoreHaptics, CoreML, CoreTelephony,
MediaToolbox, NaturalLanguage, SafariServices, ScreenTime, Speech) and 41 private, mostly for
Apple Pay, data detectors, translation, writing tools and content filtering. Most serve one
feature, but not every use checks that the framework loaded, so each needs reading.

### What the processes need

WebKit can't draw a page in the app's own process: `WKWebView` always starts the others.

1. **Services in a framework.** finch-init starts an XPC service only from the calling app's
   own `Contents/XPCServices`, and refuses any other path. WebKit's are in
   `WebKit.framework`.
2. **Several instances of one service.** WebKit asks for a new WebContent process with
   `xpc_connection_set_oneshot_instance`, which Finch's libxpc lacks; its
   `xpc_connection_set_instance` and `xpc_connection_set_bootstrap` do nothing, and
   finch-init runs one job per service and user. Every page would share one process.
3. **Showing another process's layers.** The app shows a page's layers through `CAContext`
   and `CALayerHost`. Finch's contexts have no identifier another process can use, because
   there is no render server. The other route, WebKit's remote layer tree, sends layer
   properties and IOSurfaces instead, and Finch's IOSurfaces do cross processes. It is the
   one to try first.
4. **The sandbox.** WebKit applies its profiles itself. Finch's libsandbox exports the calls
   it uses that were checked, but WebKit's own profiles haven't been compiled with it.
5. **Entitlements.** The JIT in WebContent needs `allow-jit`.

### Building it

`userland/WebKit/build.sh` builds WebCore, WebKitLegacy and WebKit from the same tag, as an
experiment: it installs nothing and the system build doesn't run it. WebGL, WebGPU and WebRTC
are off, so ANGLE and libwebrtc aren't built (WebCore compiles 761 objects without them).
Apple's published tree expects Apple's internal SDK in places. What the public one needed:

- one BSD header from WebKit's own repository, absent from Apple's release, that shows code
  the declarations marked unavailable on macOS;
- the settings that name internal SDK folders pointed at the build folder, and empty
  WebKitAdditions lists;
- one patch of a few lines in seven files, mostly guards for code that assumes one of the
  features that are off;
- material backgrounds off, which use SwiftUI calls only Apple's SDK declares.

| | Result | Symbols Finch lacks |
|---|---|---|
| WebCore | links, 91 MB unstripped | 217, nearly the same list as Apple's |
| WebKitLegacy | links | 23, the same count as Apple's |
| WebKit | links, 53 MB unstripped | 124 |

WebKit's XPC services are separate targets that haven't been built, so its `WKWebView` hasn't
been tried anywhere.

To see that this WebCore works, a test program loaded a local page (CSS grid, Hebrew and
Latin text, a script) in a WebKitLegacy `WebView`, off screen, on the build Mac: with Finch's
builds of JavaScriptCore, WebCore and WebKitLegacy over Apple's other frameworks, the picture
was the same file, byte for byte, as with Apple's WebKit. It can't run on Finch's frameworks
until the missing symbols exist.

### The plan

1. **Fill WebCore's gaps**, in the order a page needs them: CoreText's CSS and shaping calls,
   CoreGraphics' style, state and gradient calls, CFNetwork's cookies, cache and storage
   sessions, then AppKit's scrollers and CoreUI's keys. Build libxslt from Apple's source.
   Anything not implemented stays missing, so it shows in `check-imports.py`.
2. **WebKitLegacy's `WebView` with a local page.** It runs in the app's process, so it needs
   none of the process work below, and it proves WebCore on Finch's frameworks. A host test
   can compare its text, layout and pixels with Apple's.
3. **The process model**: XPC services inside system frameworks, several instances of one,
   and one-shot instances, in finch-init and libxpc.
4. **WebKit's own gaps**, then `WKWebView` with a local page, using the remote layer tree and
   IOSurfaces, and the GPU process off at first if the settings allow it.
5. **The network process** over Finch's CFNetwork and Network, for pages from the web.
6. **The sandbox profiles**, media, then ANGLE for WebGL. WebRTC and WebGPU last: libwebrtc is
   the largest single part, and Finch's Metal has no device yet.

`WebKit.framework` goes into the image at step 4, not before: apps check for its classes, and
one that can't load a page would mislead them.
