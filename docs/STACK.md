# Finch software stack

What runs on Finch today and where each piece comes from, bottom to top.
[ARCHITECTURE.md](ARCHITECTURE.md) explains the layers, [ROADMAP.md](ROADMAP.md) what
comes next and where the release stands, and the design notes in `docs/design/` each
component's details and limits. Every commit that adds, replaces or removes a component
updates this page; `tools/render-stack.sh` checks that the diagrams render.

**As of 2026-12-27:** Accelerate is laid out as Apple's and has all of vDSP, vMisc
(vForce, vfp, vBasicOps, vBigNum), BLAS, LAPACK (built from OpenBLAS's C sources), Quadrature, LinearAlgebra, Sparse BLAS, the sparse solvers, BNNS (without its model compiler) and all of vImage; Network has its C API, WebSocket, framers and the structured concurrency API; CoreData reads
and writes macOS's XML and binary stores; Symbols describes symbol effects and AppKit animates them; DataDetection finds links, addresses, dates, phone numbers, money, flights, parcels and measurements; ImageIO reads AVIF, over dav1d.
CoreAudio, CoreMedia, CoreMIDI, Metal, Compression, CoreLocation, VideoToolbox, Intents and QuickLookUI have their Swift overlays, and CoreVideo and CloudKit their Swift halves.
Daemons and tools can show alerts (CFUserNotification), and ImageIO and VideoToolbox read HEIC and HEVC when the optional module is built (`FINCH_HEVC=1`).
QuartzCore plays layer animations. Network speaks QUIC and
DTLS and goes through proxies, and URL loading has HTTP/3. JavaScriptCore is Apple's own, built from its published
WebKit with every tier of its JIT, and so is the rest of WebKit: `WebView` draws pages in the app, and `WKWebView` in processes of their own, so far with pages from local servers ([design](design/WEBKIT.md)).
IOKit has Apple's own HID library for devices, elements, queues and managers (its event system isn't published), and libcups is Apple's CUPS.
ForceFeedback, CoreHaptics' patterns, CoreMediaIO (no cameras yet) and SafariServices are Finch's, SpriteKit has nodes, actions, scenes and a view that draws on the CPU, with physics on Box2D and particles, and Security signs code ad hoc.
Apple events go between processes, whose ports finch-appleeventsd hands out.
A process can show another's layers (`CAContext`, `CALayerHost`), through the window server.
CoreML reads, compiles and runs models on the CPU.

## Layers

```mermaid
block-beta
    columns 7
    t7["Apps and<br/>desktop"]
    apps["Unmodified<br/>Mac apps"]
    windowserver["finch-<br/>windowserver"]
    shell["Fieldwork shell<br/>(login window, the Rail,<br/>the Instrument Bar)"]
    space:3
    t6["App<br/>frameworks"]
    appkit["AppKit,<br/>UIFoundation"]
    swiftui["SwiftUI<br/>(OpenSwiftUI)"]
    graphics["CoreGraphics,<br/>CoreText, ImageIO,<br/>QuartzCore, Metal"]
    media["AVFoundation,<br/>CoreMedia,<br/>CoreAudio"]
    accelerate["Accelerate<br/>(vDSP, BLAS,<br/>LAPACK), CoreML"]
    services["CoreServices,<br/>Contacts, PDFKit,<br/>60+ more"]
    space
    jsc["WebKit,<br/>WebCore,<br/>JavaScriptCore"]
    space:5
    t5["Foundation<br/>layer"]
    foundation["Foundation,<br/>CoreFoundation"]
    coredata["CoreData"]
    security["Security,<br/>Network,<br/>SystemConfig"]
    objc["libobjc,<br/>ICU, IOKit"]
    swift["Swift<br/>runtimes"]
    space
    t4["Libraries"]
    finchlibs["libcups (Apple's),<br/>libcompression,<br/>libsandbox, PAM"]
    applelibs["zlib, libxml2,<br/>OpenPAM, ncurses"]
    thirdparty["Skia, SQLite,<br/>Mesa, LLVM, OpenSSL,<br/>open fonts"]
    space:3
    t3["libSystem"]
    libc["Libc, libdispatch,<br/>dyld"]
    finchsys["libxpc,<br/>corecrypto"]
    cxx["libc++,<br/>compiler-rt"]
    space:3
    t2["Processes"]
    init["finch-init, logd,<br/>authd, audiod,<br/>appleeventsd"]
    daemons["notifyd, configd,<br/>cron, shells"]
    space:4
    t1["Kernel"]
    xnu["XNU"]
    sandbox["FinchSandbox"]
    kexts["Platform drivers<br/>(Apple's, from macOS)"]
    space:3
    t0["Machines"]
    qemu["QEMU<br/>darwin-vm"]
    vz["Virtualization<br/>framework"]
    metal["M4 bare metal<br/>(paused)"]
    space:3

    classDef layer fill:#111827,stroke:#111827,color:#ffffff
    classDef apple fill:#dbeafe,stroke:#1d4ed8,color:#0b1b3f
    classDef finch fill:#fde68a,stroke:#b45309,color:#3b2300
    classDef upstream fill:#dcfce7,stroke:#15803d,color:#052e12
    classDef borrowed fill:#fee2e2,stroke:#b91c1c,color:#450a0a
    classDef testapp fill:#ede9fe,stroke:#7c3aed,color:#4c1d95
    classDef planned fill:#f3f4f6,stroke:#9ca3af,color:#6b7280,stroke-dasharray:4 3
    class t7,t6,t5,t4,t3,t2,t1,t0 layer
    class apps testapp
    class windowserver,shell,appkit,graphics,media,accelerate,services,foundation,coredata,security,finchlibs,finchsys,init,sandbox finch
    class swiftui,swift,thirdparty,cxx,qemu upstream
    class jsc,objc,applelibs,libc,daemons,xnu apple
    class kexts,vz borrowed
    class metal planned
```

| Colour | Meaning |
|---|---|
| Yellow | Written by Finch |
| Blue | Apple's open source, built by Finch (pinned tags, `userland/projects.txt`) |
| Green | Third-party open source, built by Finch |
| Red | Apple's binaries used from the user's macOS at run time, never redistributed |
| Purple | Unmodified Mac apps, from macOS, for testing |
| Grey, dashed | Planned |

## How the main libraries link

Load-time links between the main pieces (`otool -L`), simplified: links to
libSystem and libobjc are left out except at the bottom.

```mermaid
flowchart TB
    classDef apple fill:#dbeafe,stroke:#1d4ed8,color:#0b1b3f
    classDef finch fill:#fde68a,stroke:#b45309,color:#3b2300
    classDef upstream fill:#dcfce7,stroke:#15803d,color:#052e12

    swiftui["SwiftUI"]:::upstream
    appkit["AppKit"]:::finch
    avfoundation["AVFoundation"]:::finch
    toolboxes["VideoToolbox,<br/>AudioToolbox"]:::finch
    coreaudio["CoreAudio"]:::finch
    audiod["finch-audiod<br/>(Mach messages,<br/>shared memory)"]:::finch
    uif["UIFoundation"]:::finch
    qc["QuartzCore"]:::finch
    coreimage["CoreImage"]:::finch
    coremedia["CoreMedia,<br/>CoreVideo"]:::finch
    iosurface["IOSurface"]:::finch
    coredata["CoreData"]:::finch
    accelerate["Accelerate"]:::finch
    coreml["CoreML"]:::finch
    symbols["Symbols,<br/>DataDetection"]:::finch
    ct["CoreText"]:::finch
    imageio["ImageIO"]:::finch
    colorsync["ColorSync"]:::finch
    cg["CoreGraphics"]:::finch
    foundation["Foundation"]:::finch
    security["Security"]:::finch
    cf["CoreFoundation"]:::finch
    skia["Skia, FreeType,<br/>HarfBuzz"]:::upstream
    sqlite["SQLite"]:::upstream
    openssl["OpenSSL<br/>(static)"]:::upstream
    dav1d["dav1d<br/>(static)"]:::upstream
    libhevc["libfinch_hevc, over libhevc<br/>(optional, off by default)"]:::upstream
    nghttp2["nghttp2, nghttp3<br/>(static)"]:::upstream
    network["Network"]:::finch
    spritekit["SpriteKit"]:::finch
    box2d["Box2D<br/>(static)"]:::upstream
    networkextension["NetworkExtension<br/>(settings only)"]:::finch
    ngtcp2["ngtcp2<br/>(static)"]:::upstream
    icu["ICU"]:::apple
    jsc["JavaScriptCore,<br/>with WTF and bmalloc"]:::apple
    webkit["WebKit, and its<br/>page, network and<br/>GPU services"]:::apple
    webcore["WebCore,<br/>WebKitLegacy"]:::apple
    xslt["libxslt"]:::apple
    objc["libobjc"]:::apple
    xpc["libxpc"]:::finch
    sys["libSystem"]:::apple
    xnu["XNU"]:::apple

    swiftui --> appkit
    swiftui --> coredata
    appkit --> uif --> ct
    appkit --> qc --> coreimage --> cg
    appkit --> symbols --> foundation
    appkit --> foundation
    avfoundation --> coremedia --> foundation
    avfoundation --> qc
    avfoundation --> coreimage --> coremedia
    avfoundation --> toolboxes --> coremedia
    toolboxes --> coreaudio --> foundation
    coreaudio -.-> audiod --> cf
    qc --> iosurface --> foundation
    coremedia --> iosurface
    coredata --> foundation
    coredata --> sqlite
    coreml --> accelerate
    coreml --> imageio
    coreml --> foundation
    accelerate --> cg
    accelerate --> colorsync --> cf
    ct --> cg --> skia
    imageio --> cg
    imageio --> dav1d
    imageio -.-> libhevc
    avfoundation -.-> libhevc
    ct --> cf
    foundation --> cf --> icu
    foundation --> security --> openssl
    foundation --> nghttp2
    spritekit --> appkit
    spritekit --> qc
    spritekit --> coreimage
    spritekit --> ct
    spritekit --> box2d
    networkextension --> network
    networkextension --> foundation
    network --> foundation
    network --> nghttp2
    network --> security --> ngtcp2 --> openssl
    security --> cf
    webkit --> webcore
    webkit --> xpc
    webcore --> jsc
    webcore --> appkit
    webcore --> foundation
    webcore --> xslt
    jsc --> foundation
    jsc --> icu
    jsc --> security
    foundation --> objc
    cf --> sys
    objc --> sys
    xpc --> sys
    sys --> xnu
```

## Components

Per-framework API coverage is in [COMPATIBILITY.md](COMPATIBILITY.md).

| Layer | Component | From | Notes |
|---|---|---|---|
| Apps | Apple's apps (Calculator, TextEdit, Stickies, Terminal, Grapher, Script Editor, Console, ...) | macOS, for testing | Run sandboxed in the VM on Finch's frameworks ([APPS.md](APPS.md)) |
| Desktop | finch-windowserver | Finch | Windows over shared memory, Skia compositor, cursor, input, window capture; hands layer trees and surfaces from process to process ([design](design/WINDOWSERVER.md)) |
| Desktop | loginwindow | Finch | Login window, first account, and the keeper of each graphical login ([design](design/FIELDWORK.md)) |
| Desktop | Fieldwork shell: the Rail, the Instrument Bar | Finch | Pinned and running apps, workbench switcher; app launcher, network, battery, clock ([design](design/FIELDWORK.md)) |
| App frameworks | AppKit, UIFoundation, Cocoa, ApplicationServices | Finch | Windows, views, controls, text (TextKit 1 and 2), nibs and storyboards, Auto Layout, bindings, panels, drag and drop, Fieldwork and Classic themes ([design](design/APPKIT.md)) |
| App frameworks | SwiftUI, SwiftUICore, Combine | OpenSwiftUI, OpenCombine + Finch | First app draws ([design](design/SWIFTUI.md)) |
| App frameworks | CoreGraphics, CoreText, ImageIO, ColorSync | Finch over Skia, FreeType, HarfBuzz; dav1d (static) for AVIF; libhevc in an optional module for HEIC | Drawing, PDF, fonts, image codecs, colour profiles ([design](design/COREGRAPHICS.md)) |
| App frameworks | QuartzCore, CoreImage, Quartz, ImageKit, QuartzFilters, CoreUI | Finch | Layers and their animations, played in the process, and shown in others (`CAContext`, `CALayerHost`); filters on the CPU, asset catalogs |
| App frameworks | SpriteKit | Finch (Box2D static) | Nodes, actions, physics, particles, constraints, scenes, transitions, textures and archives; drawn on the CPU, no tile maps yet ([design](design/SPRITEKIT.md)) |
| App frameworks | OpenGL, Metal, MetalKit | Finch over Mesa | Software OpenGL 4.5 (llvmpipe, which compiles shaders with LLVM; softpipe where a program may not make code); Metal's software device copies, computes and draws, reads compressed textures (Mesa's decoders), with shaders in an interpreter of Finch's own, and shader source compiled by a service of its own (Clang 20.1.8 with Metal's language added); its drawables and MetalKit's view reach the window; apps get it only on request ([design](design/METAL.md)) |
| App frameworks | AVFoundation, AVFAudio, CoreMedia, CoreVideo, IOSurface, CoreAudio, AudioToolbox, AudioUnit, CoreMIDI, VideoToolbox, AVKit (with SwiftUI's `VideoPlayer`), MediaPlayer, ScreenCaptureKit | Finch (OpenH264, libvpx, dav1d static in VideoToolbox; FLAC, Opus, Apple Lossless, minimp3, vo-aacenc and libxaac's tables static in AudioToolbox; HEVC through the optional libhevc module) | Assets, playback, readers and writers, audio files and conversion, software audio units ([media plan](design/MEDIA.md)) |
| App frameworks | Accelerate: vecLib (libvDSP, libvMisc, libBLAS, libLAPACK, libQuadrature, libLinearAlgebra, libSparseBLAS, libSparse, libBNNS) and vImage | Finch; LAPACK 3.12 from OpenBLAS's C sources (BSD-3) | All of vDSP, vMisc, BLAS, LAPACK, Quadrature, LinearAlgebra, Sparse BLAS and sparse solvers; all of vImage; BNNS's declared C API, though BNNSGraph can't compile models ([design](design/ACCELERATE.md)) |
| App frameworks | CoreML | Finch, with a reader generated from coremltools 9.0's format descriptions (BSD-3) | Reads, compiles and runs ML Programs, neural networks and the simple model kinds on the CPU; no training, custom layers or MLTensor ([design](design/COREML.md)) |
| App frameworks | JavaScriptCore (WTF, bmalloc and libpas inside) and its `jsc` tool | Apple open source, WebKit-7624.1.16.11.4 (LGPL 2.1 and BSD), unpatched | Interpreter, three compiling tiers, WebAssembly; the C and Objective-C API ([design](design/WEBKIT.md)) |
| App frameworks | WebKit, with WebCore and WebKitLegacy inside, and its WebContent, Networking and GPU services | Apple open source, WebKit-7624.1.16.11.4 (LGPL 2.1 and BSD), three small patches | `WKWebView` draws pages in processes of their own, in Apple's sandbox profiles; `WebView` in the app's process; no WebGL, WebGPU or WebRTC ([design](design/WEBKIT.md)) |
| App frameworks | CoreServices, UniformTypeIdentifiers, HIServices, Carbon/HIToolbox, PrintCore, OpenScripting, OSAKit | Finch | App lookup and launch, Apple events within and between processes, AppleScript, printing to PDF |
| App frameworks | Contacts, ContactsUI, Intents, CoreSpotlight, CloudKit, LinkPresentation, PDFKit, Quick Look, Vision, GameController, ForceFeedback, CoreHaptics, CoreMediaIO, SafariServices, LocalAuthenticationEmbeddedUI, WidgetKit, AppIntents, RelevanceKit, ExtensionFoundation (the extension's side), CoreBluetooth, CryptoTokenKit, MediaAccessibility, UserNotifications, CoreLocation, ServiceManagement, StoreKit, Accounts, SecurityInterface, AuthenticationServices, ImageCaptureCore, Symbols, DataDetection, and more | Finch | Each answers as a Mac without the service or device would; limits in `docs/design/` |
| Foundation | Foundation, CoreFoundation, CoreAutoLayout | Finch (nghttp2, nghttp3, OpenSSL and cmark-gfm static) | Objective-C, class for class; URL loading over HTTP/1.1, HTTP/2 and HTTP/3 ([design](design/FOUNDATION.md)) |
| Foundation | CoreData | Finch over SQLite | SQLite, XML, binary and custom stores; migration |
| Foundation | Security, SecurityFoundation, CryptoKit | Finch (OpenSSL and ngtcp2 static, swift-crypto) | Keys, certificates, trust, keychains, code signatures, TLS, DTLS and QUIC ([design](design/SECURITY.md)) |
| Foundation | SystemConfiguration, CFNetwork, Network, NetworkExtension, OpenDirectory | Finch (Network has nghttp2 and nghttp3 static) | Settings, URL loading, TCP/UDP/TLS/WebSocket/framers/Bonjour (Swift and C API), proxies and relays, VPN settings (nothing carries a VPN), accounts ([design](design/NETWORK.md)) |
| Foundation | libobjc (objc4), libicucore, IOKit (IOKitUser), IOHIDLib.plugin (IOHIDFamily), GCoreFramework | Apple open source | |
| Foundation | Swift runtimes and overlays, swift-system | Swift 6.3.1; Finch for the frameworks' overlays | The Swift halves of CoreAudio, CoreMedia and others in `userland/swift/overlays` |
| Libraries | libcups (CUPS's client library) | Apple open source, cups-522.3 (Apache 2.0) | IPP, destinations and PPD files; there is no print scheduler, so no printers |
| Libraries | libcompression, libsandbox, libAccessibility (one setting), libpmenergy, libpmsample, pam_unix and Finch's PAM modules, libfinchaccount, libEndpointSecuritySystem | Finch | Sandbox profiles compiled from SBPL |
| Libraries | zlib, bzip2, libxml2, libxslt, libedit, libresolv, libiconv, ncurses, OpenBSM, OpenPAM | Apple open source | |
| Libraries | Skia m155, FreeType, HarfBuzz, libpng, libjpeg-turbo, libwebp, SQLite 3.54.0, Mesa 25.0.7, LLVM 20.1.8, cmark-gfm, lzfse, lz4, brotli, liblzma, tzdata, open fonts | Third-party open source | Fonts in place of Apple's, which can't ship |
| libSystem | Libc, libmalloc, libpthread, libplatform, libdispatch, Libinfo, Libnotify, dyld (with Finch's shared cache) | Apple open source | |
| libSystem | libxpc, libcorecrypto, libsystem_* (sandbox, trace, secinit, ...) | Finch | |
| libSystem | libc++, compiler-rt | LLVM | |
| Processes | finch-init, finch-logd, finch-pboardd, finch-audiod (the audio server, with an output that needs no hardware: [design](design/AUDIO.md)), authd, finch-update, finch-setup, finch-distnoted, finch-appleeventsd (finds processes' Apple event ports), panel, dialog and alert agents (finch-usernotificationcenter shows CFUserNotification's), scutil, networksetup, security, kextload | Finch | |
| Processes | notifyd, syslogd, configd, diskarbitrationd, mDNSResponder, cron, login, su, bash, zsh, file/shell/text/system commands | Apple open source | |
| Kernel | XNU xnu-12377.101.15 | Apple open source | |
| Kernel | FinchSandbox | Finch | Enforces compiled sandbox profiles |
| Kernel | Platform drivers | Apple's, from macOS | Finch's own are Phase 3 |
| Machines | QEMU darwin-vm (Tier 1), Virtualization.framework (Tier 2), M4 (Tier 3, paused) | | [DEV_VM.md](DEV_VM.md), [HARDWARE.md](HARDWARE.md) |
