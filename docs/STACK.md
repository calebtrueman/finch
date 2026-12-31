# Finch's software stack

What runs on Finch today, how the pieces fit, and where each one comes from.
[ROADMAP.md](ROADMAP.md) says what comes next, [ARCHITECTURE.md](ARCHITECTURE.md) why the
layers are cut this way, and the notes in [design/](README.md#design-notes) give each
component's details and limits.

**As of 2026-12-30.** Every commit that adds, replaces or removes a component updates this
page. `tools/render-stack.sh` checks that the diagrams render, and `tools/check-docs.py` that
everything the build makes is named here.

| Colour | Where it comes from |
|---|---|
| 🟨 Yellow | Written by Finch |
| 🟦 Blue | Apple's open source, built by Finch at pinned tags |
| 🟩 Green | Third-party open source, built by Finch |
| 🟥 Red | Apple's own binaries, used from the user's macOS and never redistributed |
| 🟪 Purple | Unmodified Mac apps |
| ⬜ Grey, dashed | Planned |

## The whole system

```mermaid
flowchart TB
    subgraph L6["Apps"]
        direction TB
        macapps["Mac apps,<br/>unmodified"]:::app
        shell["Fieldwork desktop:<br/>login window, the Rail,<br/>the Instrument Bar,<br/>Files, Settings"]:::finch
    end
    subgraph L5["App frameworks"]
        direction TB
        ui["AppKit"]:::finch
        swiftui["SwiftUI<br/>(OpenSwiftUI)"]:::upstream
        gfx["CoreGraphics, CoreText,<br/>QuartzCore, Metal"]:::finch
        media["AVFoundation,<br/>CoreAudio"]:::finch
        web["WebKit,<br/>JavaScriptCore"]:::apple
    end
    subgraph L4["Foundation layer"]
        direction TB
        foundation["Foundation,<br/>CoreFoundation"]:::finch
        net["Network, Security,<br/>SystemConfiguration"]:::finch
        coredata["Core Data"]:::finch
        runtimes["libobjc, ICU,<br/>IOKit"]:::apple
        swift["Swift runtimes"]:::upstream
    end
    subgraph L3["Services"]
        direction TB
        ws["Window server"]:::finch
        audiod["Audio server"]:::finch
        init["finch-init<br/>(launchd's part)"]:::finch
        own["Keychains, logs,<br/>Apple events, alerts"]:::finch
        bsd["configd, notifyd,<br/>mDNSResponder, cron"]:::apple
    end
    subgraph L2["libSystem"]
        direction TB
        libc["Libc, libdispatch,<br/>dyld"]:::apple
        xpc["libxpc,<br/>corecrypto"]:::finch
    end
    subgraph L1["Kernel"]
        direction TB
        xnu["XNU"]:::apple
        sandbox["Finch's sandbox"]:::finch
        kexts["Platform drivers"]:::borrowed
        drivers["Open drivers"]:::planned
    end
    subgraph L0["Machines"]
        direction TB
        qemu["Emulated M4<br/>(QEMU)"]:::upstream
        vz["Virtualization<br/>framework"]:::borrowed
        m4["MacBook Pro M4<br/>(paused)"]:::planned
    end
    L6 --> L5 --> L4 --> L2 --> L1 --> L0
    L5 --> L3 --> L2

    class L0,L1,L2,L3,L4,L5,L6 layer
    classDef layer fill:#f8fafc,stroke:#94a3b8,color:#0f172a
    classDef apple fill:#dbeafe,stroke:#1d4ed8,color:#0b1b3f
    classDef finch fill:#fde68a,stroke:#b45309,color:#3b2300
    classDef upstream fill:#dcfce7,stroke:#15803d,color:#052e12
    classDef borrowed fill:#fee2e2,stroke:#b91c1c,color:#450a0a
    classDef app fill:#ede9fe,stroke:#7c3aed,color:#4c1d95
    classDef planned fill:#f3f4f6,stroke:#9ca3af,color:#4b5563,stroke-dasharray:4 3
```

Above the kernel nothing is closed. In the kernel, only the platform drivers still are.

## From power-on to the desktop

```mermaid
flowchart TB
    iboot["iBoot<br/>(on a Mac)"]:::planned
    qemu["QEMU loads the kernel<br/>and system image"]:::upstream
    xnu["XNU starts, with<br/>Finch's sandbox"]:::apple
    init["finch-init<br/>(process 1)"]:::finch
    daemons["System daemons: configd,<br/>notifyd, mDNSResponder, ..."]:::apple
    ws["Window server"]:::finch
    text["login<br/>(text console)"]:::apple
    lw["Login window"]:::finch
    pam["PAM: password checked,<br/>login keychain unlocked"]:::finch
    session["The user's own services:<br/>securityd, distnoted, panels"]:::finch
    desk["The Rail and<br/>the Instrument Bar"]:::finch
    apps["Apps, in<br/>their sandboxes"]:::app

    iboot -.-> xnu
    qemu --> xnu --> init --> daemons
    init -->|with a display| ws --> lw --> pam
    init -->|without one| text --> pam
    pam --> session
    session -->|graphical login| desk --> apps

    classDef apple fill:#dbeafe,stroke:#1d4ed8,color:#0b1b3f
    classDef finch fill:#fde68a,stroke:#b45309,color:#3b2300
    classDef upstream fill:#dcfce7,stroke:#15803d,color:#052e12
    classDef app fill:#ede9fe,stroke:#7c3aed,color:#4c1d95
    classDef planned fill:#f3f4f6,stroke:#9ca3af,color:#4b5563,stroke-dasharray:4 3
```

Details: [services](design/SERVICES.md), [the login window](design/FIELDWORK.md#logging-in).

## How an app gets onto the screen

```mermaid
flowchart LR
    subgraph process["In the app"]
        direction TB
        swiftui["SwiftUI"]:::upstream
        appkit["AppKit"]:::finch
        qc["QuartzCore<br/>(layers, animation)"]:::finch
        text["CoreText"]:::finch
        cg["CoreGraphics"]:::finch
        skia["Skia, FreeType,<br/>HarfBuzz"]:::upstream
        metal["Metal, OpenGL<br/>(drawn in software)"]:::finch
        mesa["Mesa, LLVM"]:::upstream
        swiftui --> appkit --> qc --> cg --> skia
        appkit --> text --> cg
        metal --> mesa
    end
    other["Another process's layers<br/>(web pages, Electron)"]:::app
    surfaces["Shared memory:<br/>two frames a window"]:::finch
    ws["Window server<br/>puts windows together"]:::finch
    screen["Screen"]:::borrowed
    input["Keyboard and pointer"]:::borrowed

    skia --> surfaces
    mesa --> surfaces
    other --> surfaces
    surfaces --> ws --> screen
    input --> ws -->|events| appkit

    class process layer
    classDef layer fill:#f8fafc,stroke:#94a3b8,color:#0f172a
    classDef finch fill:#fde68a,stroke:#b45309,color:#3b2300
    classDef upstream fill:#dcfce7,stroke:#15803d,color:#052e12
    classDef borrowed fill:#fee2e2,stroke:#b91c1c,color:#450a0a
    classDef app fill:#ede9fe,stroke:#7c3aed,color:#4c1d95
```

No GPU is used yet. Details: [window server](design/WINDOWSERVER.md),
[AppKit](design/APPKIT.md), [CoreGraphics](design/COREGRAPHICS.md), [Metal](design/METAL.md).

## Sound and pictures

```mermaid
flowchart LR
    app["App"]:::app
    avkit["AVKit"]:::finch
    avf["AVFoundation,<br/>AVFAudio"]:::finch
    vt["VideoToolbox"]:::finch
    at["AudioToolbox"]:::finch
    vcodecs["OpenH264,<br/>libvpx, dav1d"]:::upstream
    acodecs["FLAC, Opus, ALAC,<br/>minimp3, vo-aacenc"]:::upstream
    hevc["libhevc<br/>(optional, off)"]:::upstream
    cm["CoreMedia, CoreVideo,<br/>IOSurface"]:::finch
    ca["CoreAudio"]:::finch
    audiod["finch-audiod<br/>(mixes programs)"]:::finch
    out["Output without<br/>hardware"]:::finch
    speaker["Speakers"]:::planned

    app --> avkit --> avf
    avf --> vt --> vcodecs
    vt -.-> hevc
    avf --> at --> acodecs
    avf --> cm
    at --> ca -->|messages and<br/>shared memory| audiod --> out
    audiod -.-> speaker

    classDef finch fill:#fde68a,stroke:#b45309,color:#3b2300
    classDef upstream fill:#dcfce7,stroke:#15803d,color:#052e12
    classDef app fill:#ede9fe,stroke:#7c3aed,color:#4c1d95
    classDef planned fill:#f3f4f6,stroke:#9ca3af,color:#4b5563,stroke-dasharray:4 3
```

Details: [media](design/MEDIA.md), [audio server](design/AUDIO.md),
[why HEVC is optional](LICENSING.md#hevc-is-off-by-default).

## Network and trust

```mermaid
flowchart TB
    app["App"]:::app
    foundation["Foundation:<br/>URL loading"]:::finch
    network["Network: TCP, UDP,<br/>TLS, QUIC, proxies"]:::finch
    cfnet["CFNetwork"]:::finch
    http["nghttp2, nghttp3"]:::upstream
    security["Security: TLS, certificates,<br/>keychains, signatures"]:::finch
    crypto["OpenSSL, ngtcp2"]:::upstream
    keyd["securityd<br/>(holds the user's keys)"]:::finch
    trustd["trustd<br/>(judges certificates for<br/>sandboxed processes)"]:::finch
    roots["Mozilla's root<br/>certificates"]:::upstream
    sc["SystemConfiguration"]:::finch
    configd["configd"]:::apple
    dns["mDNSResponder"]:::apple
    sockets["XNU's sockets"]:::apple

    app --> foundation --> http
    app --> cfnet --> foundation
    app --> network --> http
    foundation --> security
    network --> security --> crypto
    security --> keyd
    security --> roots
    security --> trustd --> roots
    foundation --> sc --> configd
    network --> sc
    network --> dns
    network --> sockets
    foundation --> sockets

    classDef apple fill:#dbeafe,stroke:#1d4ed8,color:#0b1b3f
    classDef finch fill:#fde68a,stroke:#b45309,color:#3b2300
    classDef upstream fill:#dcfce7,stroke:#15803d,color:#052e12
    classDef app fill:#ede9fe,stroke:#7c3aed,color:#4c1d95
```

Details: [network](design/NETWORK.md), [security](design/SECURITY.md).

## Web pages

```mermaid
flowchart LR
    app["App with a<br/>WKWebView"]:::app
    subgraph fw["WebKit's own processes, sandboxed"]
        direction TB
        page["Page: WebCore,<br/>JavaScriptCore"]:::apple
        loader["Networking"]:::apple
        gpu["GPU: draws<br/>the pages"]:::apple
    end
    urls["Foundation's<br/>URL loading"]:::finch
    draw["CoreGraphics"]:::finch
    window["The app's window"]:::app
    ws["Window server"]:::finch

    app -->|XPC| page
    app -->|XPC| loader
    app -->|XPC| gpu
    page --> loader --> urls
    page --> gpu --> draw
    gpu -->|drawn surfaces| window --> ws

    class fw layer
    classDef layer fill:#f8fafc,stroke:#94a3b8,color:#0f172a
    classDef apple fill:#dbeafe,stroke:#1d4ed8,color:#0b1b3f
    classDef finch fill:#fde68a,stroke:#b45309,color:#3b2300
    classDef app fill:#ede9fe,stroke:#7c3aed,color:#4c1d95
```

The older `WebView` draws its pages inside the app instead. Details: [WebKit](design/WEBKIT.md).

## Every component

How much of each framework's public API is there is in [COMPATIBILITY.md](COMPATIBILITY.md).
"Finch" means written for Finch; what follows it is linked in.

### Apps and desktop

| Component | From | What it does today |
|---|---|---|
| Apple's apps: Calculator, TextEdit, Stickies, Terminal, Grapher, Script Editor, Console and more | macOS, for testing | Run sandboxed in the VM on Finch's frameworks ([which ones](APPS.md)) |
| Window server (finch-windowserver, SkyLight) | Finch, Skia | Windows over shared memory, two frames each so none is torn; pointer, input, window capture; passes layers and surfaces between processes ([design](design/WINDOWSERVER.md)) |
| Login window (LoginWindow) | Finch | First account, login, lock, log out, restart, shut down ([design](design/FIELDWORK.md#logging-in)) |
| Files | Finch | The file manager: lists, icons, tabs, tags, copying with progress, a Trash on each volume, ejecting, search by name and by what is in files, Quick Look ([design](design/FIELDWORK.md)) |
| Settings | Finch | Appearance, keyboard, sound, default apps, network, accounts ([design](design/FIELDWORK.md)) |
| The Rail, the Instrument Bar (InstrumentBar) | Finch | Running and pinned apps, workbenches; launcher, menus, network, battery, clock ([design](design/FIELDWORK.md)) |

### Interface and drawing

| Component | From | What it does today |
|---|---|---|
| AppKit, UIFoundation, Cocoa, ApplicationServices, SystemAdministration, IconServices | Finch | Windows, controls, text, nibs and storyboards, Auto Layout, bindings, panels, drag and drop; Fieldwork and Classic themes ([design](design/APPKIT.md)) |
| SwiftUI, SwiftUICore, DeveloperToolsSupport, CoreTransferable, TipKit | OpenSwiftUI, Finch | Windows, forms, lists, tables, navigation, menus, documents, text; AppKit views in SwiftUI and the other way round ([design](design/SWIFTUI.md)) |
| Charts | Finch | Swift Charts, drawn on SwiftUI's canvas ([design](design/CHARTS.md)) |
| Combine | OpenCombine, Finch | [design](design/COMBINE.md) |
| CoreGraphics, CoreText, ImageIO, ColorSync, ATS | Finch, Skia, FreeType, HarfBuzz, dav1d | Drawing, PDF, fonts, image formats, colour profiles, HDR ([design](design/COREGRAPHICS.md)) |
| QuartzCore | Finch | Layers, perspective, transitions, animation, and layers shown in another process ([design](design/QUARTZCORE.md)) |
| CoreImage, Quartz, ImageKit, QuartzFilters, CoreUI | Finch | Filters on the CPU, image views, browser, slide show and picture taker, asset catalogs ([design](design/ASSETS.md)) |
| Metal, MetalKit | Finch, Mesa's texture decoders and tessellator, Clang 20 | A software device: computes, draws, tessellates, runs indirect command buffers, compiles shaders from source, has dynamic libraries and function pointers. Apps get it only on request, as it's slow ([design](design/METAL.md)) |
| MetalPerformanceShaders | Finch | Image filters, matrices and arrays on the software device; no neural networks or ray tracing ([design](design/METAL.md)) |
| OpenGL | Finch, Mesa 25, LLVM 20 | OpenGL 4.5 in software ([design](design/OPENGL.md)) |
| SpriteKit | Finch, Box2D | Scenes, actions, physics, particles, tile maps, scene files, atlases (through CoreUI), warps, the Swift overlay; no shaders or lights yet ([design](design/SPRITEKIT.md)) |
| SceneKit | Finch | 3D scenes as objects: nodes, geometry, text, materials, lights, cameras, `.scn` and COLLADA files, and actions, animations, constraints and sounds on a renderer's clock; nothing is drawn or simulated yet ([design](design/SCENEKIT.md)) |
| PDFKit, QuickLook, Symbols | Finch | PDF viewing, forms and search; previews; symbol effects ([design](design/PDFKIT.md)) |
| Accessibility, libAccessibility, libScreenReader, AXCoreUtilities, HIServices | Finch | The accessibility API and the user's display options; no screen reader |

### Media

| Component | From | What it does today |
|---|---|---|
| AVFoundation, AVFAudio, AVKit, _AVKit_SwiftUI, MediaPlayer | Finch | Playback, editing, reading, writing and export of movies and sound ([design](design/MEDIA.md)) |
| CoreMedia, CoreVideo, IOSurface | Finch | Samples, clocks, pixel buffers, surfaces shared between processes |
| VideoToolbox, MediaToolbox | Finch, OpenH264, libvpx, dav1d | Audio taps; H.264, VP8, VP9 and AV1; HEVC with the optional module |
| AudioToolbox, AudioUnit, CoreAudio, CoreMIDI | Finch, FLAC, Opus, Vorbis, Apple Lossless, minimp3, vo-aacenc, libxaac's tables | Files, conversion, effects, queues; programs play through the audio server |
| ScreenCaptureKit, screencapture | Finch | Streams, screenshots and recordings, with sound |
| HEVC module (libfinch_hevc) | libhevc | HEIC and HEVC; built only with `FINCH_HEVC=1` |
| CoreMediaIO, ImageCaptureCore, ICADevices, CoreHaptics, MediaAccessibility | Finch | Answer as a Mac without cameras or scanners would |

### Web, computing and data

| Component | From | What it does today |
|---|---|---|
| WebKit, WebCore, WebKitLegacy and WebKit's services | Apple's source, tag WebKit-7624.1.16.11.4, three small patches | `WKWebView` in sandboxed processes, `WebView` in the app; no WebGL, WebGPU or WebRTC ([design](design/WEBKIT.md)) |
| JavaScriptCore | Apple's source, same tag | All its compilers, and WebAssembly |
| Accelerate | Finch, LAPACK from OpenBLAS | vDSP, vMisc, vImage, BLAS, LAPACK, sparse solvers, BNNS without its model compiler ([design](design/ACCELERATE.md)) |
| CoreML, Vision | Finch, coremltools' format | Runs models on the CPU; image requests that need no model of Apple's ([CoreML](design/COREML.md), [Vision](design/VISION.md)) |
| Core Data (CoreData), SwiftData, _SwiftData_SwiftUI, _SwiftData_CoreData | Finch, SQLite | Stores, history, migration, fetching ([Core Data](design/COREDATA.md), [SwiftData](design/SWIFTDATA.md)) |

### System frameworks

| Component | From | What it does today |
|---|---|---|
| Foundation, CoreAutoLayout | Finch, cmark-gfm, nghttp2, nghttp3 | Apple's classes one for one; URL loading over HTTP/1.1, 2 and 3 ([design](design/FOUNDATION.md)) |
| CoreFoundation | swift-corelibs-foundation, Finch | [design](design/COREFOUNDATION.md) |
| Security, SecurityFoundation, SecurityInterface, CryptoKit, CryptoTokenKit, corecrypto, GSS, AppleSRP | Finch, OpenSSL, ngtcp2, swift-crypto | Keys, certificates, trust, keychains, code signatures, TLS, DTLS, QUIC ([design](design/SECURITY.md)) |
| Network, NetworkExtension, CFNetwork | Finch | TCP, UDP, TLS, QUIC, WebSocket, Bonjour, proxies, relays; VPN settings, but nothing carries a VPN ([design](design/NETWORK.md)) |
| SystemConfiguration, CoreWLAN, OpenDirectory, ServiceManagement | Finch | Network settings, accounts, login items |
| AuthenticationServices, LocalAuthentication, LocalAuthenticationEmbeddedUI, Accounts | Finch | Answer as a Mac without Touch ID or online accounts |
| CoreServices (with SearchKit and DictionaryServices), UniformTypeIdentifiers, Carbon, PrintCore, OpenScripting, OSAKit | Finch | Finding and opening apps, file types, Apple events, AppleScript, HITheme (drawn with AppKit's cells), printing to PDF ([design](design/CORESERVICES.md)) |
| AppIntents, _AppIntents_AppKit, _AppIntents_SwiftUI, Intents, RelevanceKit, ExtensionFoundation, WidgetKit | Finch | Apps describe and run their own actions; an app can be an extension, not host one ([design](design/APPINTENTS.md)) |
| DataDetection, DataDetectorsCore | Finch | Links, dates, addresses, phone numbers, money, flights and parcels in text |
| EventKit | Finch | Calendars, events, repeats and reminders in a store of the user's own; no accounts, so nothing is synced ([design](design/EVENTKIT.md)) |
| Contacts, ContactsUI, CoreSpotlight, LinkPresentation, CloudKit, StoreKit, GameKit ([design](design/GAMEKIT.md)), UserNotifications, CoreLocation, SafariServices | Finch | Local data where there is any; otherwise as a Mac without the service ([design](design/CONTACTS-SEARCH-LINKS.md)) |
| _StoreKit_SwiftUI | Finch | The store's SwiftUI views; there is no store, so nothing is bought and the views say so ([design](design/STOREKIT.md)) |
| SpeechSynthesis | Finch | The Speech Synthesis Manager, which says that there is no voice ([design](design/CORESERVICES.md)) |
| MetricKit | Finch | Payloads and their archives; nothing is measured yet, so apps hear nothing ([design](design/SMALL-FRAMEWORKS.md)) |
| CoreBluetooth, IOBluetooth, IOBluetoothUI, GameController, ForceFeedback, DiskArbitration | Finch | Answer as a Mac without the devices; disks mount |
| IOKit, IOHIDLib | Apple's source | |
| Small private frameworks that Apple's apps link: SmallPrivate, OnBoardingKit, Calculate, CalculateUI, ConsoleKit, OSAnalytics, CoreAnalytics, AOSKit, CoreSymbolication, MagnifierSupport, MobileAsset, FeatureFlags, RecapPerformanceTesting | Finch | Only what those apps call ([design](design/SMALL-FRAMEWORKS.md)) |

### Runtimes and libraries

| Component | From | |
|---|---|---|
| libobjc (objc4), ICU, dyld with Finch's shared cache | Apple's source | [shared cache](design/DYLD_CACHE.md) |
| Swift runtimes; the frameworks' Swift halves (swift-overlays, swift-framework-shims) | Swift 6.3.1; Finch | |
| Libsystem: Libc, libmalloc, libpthread, libpthread-dyld, libplatform, libsyscall, libc-dyld, libdispatch, libclosure, Libinfo, Libnotify, libdarwin, libmacho, removefile, copyfile, keymgr, collections | Apple's source | |
| libxpc, corecrypto, libsystem-finch (sandbox, trace, quarantine and others), libm | Finch | [XPC](design/XPC.md), [corecrypto](design/CORECRYPTO.md) |
| libsandbox, sandbox-profiles, libcompression, libpmenergy, libsysmon, libMobileGestalt, libDiagnosticMessagesClient | Finch | [sandbox](design/SANDBOX.md) |
| libcups (cups) | Apple's source | There is no print scheduler, so no printers |
| zlib, bzip2, xz, libxml2, libxslt, libedit, libresolv, libiconv, libutil, libmd, libxo, libsbuf, ncurses, terminfo, OpenBSM, OpenPAM | Apple's source and its upstreams | |
| libsqlite3, skia, llvm-runtimes (libc++, compiler-rt), crashreporter, tzdata, ca-certificates, fonts | Third parties | The fonts stand in for Apple's, which can't ship |
| System sounds (sounds) | Finch | |

### Services and commands

| Component | From | What it does today |
|---|---|---|
| finch-init, launchctl | Finch | Process 1; starts and keeps services as launchd does ([design](design/SERVICES.md)) |
| logd, firehose, syslog | Finch; Apple's source | The system log ([design](design/LOGD.md)) |
| securityd, trustd, authd, securityagent, security-tool | Finch | Keychains, certificates judged for sandboxed processes, privileges and their dialogs |
| dirhelper | Finch | Makes each user's own folders for temporary files and caches; doesn't clear old files yet |
| fseventsd | Finch | Tells programs what changed in folders, at any depth, and keeps the history ([design](design/SERVICES.md)) |
| audiod | Finch | The audio server; its one output needs no hardware ([design](design/AUDIO.md)) |
| pboard, pbcopy, distnoted, appleeventsd, openandsavepanel, usernotificationcenter | Finch | Pasteboard, notifications, Apple events, file panels, alerts |
| update, finch-setup, data-volume, provenance | Finch | Signed updates, the first user, the data disk, the record of sources ([design](design/RELEASE.md)) |
| scutil, networksetup, kextload, account-tools | Finch | |
| configd, dnssd (mDNSResponder), diskarbitrationd, cron, trace | Apple's source; Finch for trace | diskarbitrationd also tells programs of mounts, as macOS's KernelEventAgent does |
| pam, pam_modules, pam-keychain, pam-policy | Apple's source, Finch | Passwords, the console user, unlocking the keychain |
| bash, zsh, sh, bc, shell_cmds, file_cmds, text_cmds, adv_cmds, system_cmds, remote_cmds, diskdev_cmds, msdosfs, mount_tmpfs | Apple's source | About 230 commands |

### Kernel and machines

| Component | From | |
|---|---|---|
| XNU, tag xnu-12377.101.15 | Apple's source, with Finch's patches | |
| FinchSandbox | Finch | Enforces sandbox profiles ([design](design/SANDBOX.md)) |
| Platform drivers | Apple's binaries, from the user's macOS | Finch's own are Phase 3 of the [roadmap](ROADMAP.md) |
| Emulated M4 (darwin-vm on QEMU) | Third party | Tier 1, where most work is tested ([DEV_VM.md](DEV_VM.md)) |
| Virtualization.framework guest | Apple's | Tier 2, on Apple's kernel ([design](design/TIER2-VZ.md)) |
| MacBook Pro M4 | | Tier 3, paused ([HARDWARE.md](HARDWARE.md)) |
