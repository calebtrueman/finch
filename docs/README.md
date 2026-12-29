# Finch's documents

## Start here

- [Roadmap](ROADMAP.md): the plan, where things stand, what comes next
- [Stack](STACK.md): what the system is made of, in flowcharts and tables
- [Architecture](ARCHITECTURE.md): the layers, and why they are cut this way
- [Apps](APPS.md): which of Apple's apps work, and what the rest lack
- [API coverage](COMPATIBILITY.md): how much of each framework is there
- [Licensing](LICENSING.md): what code may be used, from whom, and how

## Building and testing

- [Dev VM](DEV_VM.md): the emulated M4, where most work is tested
- [Compatibility tests](COMPATIBILITY-TESTING.md): comparing Finch with Apple's frameworks
- [Hardware](HARDWARE.md): the Mac, and the three tiers of testing
- [Bare metal](BARE_METAL.md): setting up the M4 for Finch (paused)
- [Tier 2 VM](design/TIER2-VZ.md): the Virtualization.framework guest
- [Persistent VM storage](design/PERSISTENT_VM_STORAGE.md): data that outlives a restart

## Design notes

**Desktop and drawing:** [Fieldwork](design/FIELDWORK.md) ·
[window server](design/WINDOWSERVER.md) · [its display and input](design/WINDOWSERVER-DISPLAY.md) ·
[AppKit](design/APPKIT.md) · [SwiftUI](design/SWIFTUI.md) · [Charts](design/CHARTS.md) · [Combine](design/COMBINE.md) ·
[CoreGraphics, CoreText, ImageIO](design/COREGRAPHICS.md) · [QuartzCore](design/QUARTZCORE.md) ·
[Metal](design/METAL.md) · [OpenGL](design/OPENGL.md) · [SpriteKit](design/SPRITEKIT.md) · [SceneKit](design/SCENEKIT.md) ·
[PDFKit](design/PDFKIT.md) · [asset catalogs](design/ASSETS.md)

**Media and web:** [media](design/MEDIA.md) · [audio server](design/AUDIO.md) ·
[AVFoundation import audit](design/AVFOUNDATION-IMPORT-AUDIT.md) ·
[Image Capture](design/IMAGECAPTURE.md) · [WebKit](design/WEBKIT.md)

**Data and computing:** [Foundation](design/FOUNDATION.md) ·
[CoreFoundation](design/COREFOUNDATION.md) · [Core Data](design/COREDATA.md) · [SwiftData](design/SWIFTDATA.md) ·
[Accelerate](design/ACCELERATE.md) · [Core ML](design/COREML.md) · [Vision](design/VISION.md)

**Network and security:** [Network](design/NETWORK.md) · [Security](design/SECURITY.md) ·
[corecrypto](design/CORECRYPTO.md) · [sandbox](design/SANDBOX.md) ·
[hardened processes](design/HARDENED-PROCESS.md)

**What apps ask of the system:** [CoreServices](design/CORESERVICES.md) ·
[AppIntents](design/APPINTENTS.md) · [Intents](design/INTENTS.md) ·
[contacts, search and links](design/CONTACTS-SEARCH-LINKS.md) · [EventKit](design/EVENTKIT.md) · [CloudKit](design/CLOUDKIT.md) ·
[GameController](design/GAMECONTROLLER.md) · [GameKit](design/GAMEKIT.md) · [StoreKit](design/STOREKIT.md) ·
[small frameworks](design/SMALL-FRAMEWORKS.md)

**Under the frameworks:** [services](design/SERVICES.md) · [XPC](design/XPC.md) ·
[XPC's protocol](design/XPC-protocol.md) · [logging](design/LOGD.md) ·
[os_log](design/TRACE.md) · [notify signals](design/NOTIFY_SIGNAL_GRANTS.md) ·
[dyld shared cache](design/DYLD_CACHE.md) · [POSIX](design/POSIX.md) ·
[nothing closed above the kernel](design/PHASE1-EXIT.md) · [releases and updates](design/RELEASE.md)

## History

- [Roadmap log](ROADMAP-LOG.md): what was done when, up to October 2026

## Keeping these current

A batch of work that lands brings its documents along: the [roadmap](ROADMAP.md)'s state and lists, the
[stack](STACK.md) where a component came, went or changed, the front page, and the design note.
Before pushing:

```
python3 tools/check-docs.py    # figures, links, the index, components without a mention
tools/render-stack.sh          # every flowchart renders
```
