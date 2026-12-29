#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Build Finch's system layer from source, in dependency order, into
# build/root: Apple's open-source libSystem projects, Finch's own libraries,
# the LLVM runtimes, libobjc and dyld. The kernel (tools/build-kernel.sh) and
# the SDK overlay (tools/mksdk.sh) come first. Then the image is built with
# tools/vm/mkramdisk.sh.
#
#   tools/build-system.sh            # everything
#   tools/build-system.sh libmalloc  # one step (names below)
#   tools/build-system.sh Foundation CFNetwork  # selected steps, in build order
#
# Stops at the first step that fails, and prints where its log is.
set -uo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${FINCH_ROOT}"

oss() {   # oss <project> <targets...>: build, then fail on any compile/link error
    local out status
    out=$(tools/build-oss.sh "$@" 2>&1)
    status=$?
    echo "${out}"
    [[ "${status}" -eq 0 ]] && grep -q "(build exit 0)" <<<"${out}" \
        && ! grep -q "failed in:" <<<"${out}" \
        && ! grep -q "linker command failed" "build/logs/$1.log"
}

# Like oss, for command projects: the tools listed in userland/oss/<project>.deferred
# (userland/INVENTORY.md) may fail; anything else failing stops the build.
oss_cmds() {   # oss_cmds <project> <targets...>
    local out failed allowed f status
    out=$(tools/build-oss.sh "$@" 2>&1)
    status=$?
    echo "${out}"
    [[ "${status}" -eq 0 ]] || return 1
    failed=$(sed -n 's/^  failed in: \(.*\)  (see.*/\1/p' <<<"${out}")
    if ! grep -q "(build exit 0)" <<<"${out}" && [[ -z "${failed}" ]] \
        && ! grep -q "failed only in test targets" <<<"${out}"; then
        echo "error: $1 failed without a known deferred target; see build/logs/$1.log" >&2
        return 1
    fi
    allowed=$(grep -v '^\s*#' "userland/oss/$1.deferred" 2>/dev/null)
    for f in ${failed}; do
        grep -qx "${f}" <<<"${allowed}" || { echo "error: $1: ${f} failed and isn't deferred" >&2; return 1; }
    done
}

# name | command
steps=(
    "sdk|tools/mksdk.sh"
    "crashreporter|make -s -C userland/CrashReporterClient"
    "libsyscall|oss libsyscall"
    "libplatform|oss libplatform"
    "libpthread|oss libpthread libsystem_pthread"
    "libpthread-dyld|oss libpthread 'libpthread dyld'"
    "libmalloc|oss libmalloc libsystem_malloc"
    "Libc|oss Libc libsystem_c.dylib"
    "libdarwin|oss Libc libsystem_darwin.dylib"
    "libc-dyld|oss Libc libc_dyld"
    "collections|oss Libc libsystem_collections"
    "libclosure|oss libclosure Blocks-dynamic"
    # (Xcode 26.4.1 builds the static variants too, as dependencies; they stay out of the image)
    "libdispatch|oss libdispatch libdispatch && rm -f build/root/usr/lib/system/liblibdispatch.a build/root/usr/lib/system/liblibdispatch_debug.a build/root/usr/lib/system/liblibfirehose_server.a"
    "Libinfo|oss Libinfo Libinfo"
    "libxpc|make -s -C userland/libxpc"
    "Libnotify|oss Libnotify libnotify notifyd notifyutil"
    "keymgr|oss keymgr libkeymgr.dylib"
    "removefile|oss removefile removefile"
    "copyfile|oss copyfile copyfile"
    "syslog|oss syslog libsystem_asl syslogd util aslmanager newsyslog"
    "remote_cmds|oss_cmds remote_cmds logger"
    "configd|oss configd libsystem_configuration"
    "dnssd|oss mDNSResponder"
    "libmacho|oss cctools"
    "libiconv|oss libiconv charset libiconv iconv mkesdb mkcsmapper iconv_modules"
    "libutil|oss libutil util"
    "libmd|oss libmd libmd"
    "OpenBSM|oss OpenBSM bsm.0"
    "ncurses|oss ncurses libncurses"
    # its terminfo database, compiled from the same source
    "terminfo|userland/terminfo/build.sh"
    "OpenPAM|oss OpenPAM OpenPAM"
    # (the other pam_modules need closed frameworks: OpenDirectory, Heimdal, LocalAuthentication)
    # ICU (libicucore + data), for CoreFoundation (docs/design/COREFOUNDATION.md)
    "ICU|oss ICU"
    "tzdata|userland/tzdata/build.sh"
    "ca-certificates|userland/certificates/build.sh"
    "CoreFoundation|userland/CoreFoundation/build.sh"
    "SystemConfiguration|userland/SystemConfiguration/build.sh"
    "configd|userland/oss/configd.daemon.build.sh"
    # libxml2, for Foundation's NSXMLParser
    "libxml2|oss libxml2"
    # libxslt, for WebKit's XSLT
    "libxslt|oss libxslt"
    # SQLite's pinned public-domain amalgamation, shared by CoreData.
    "libsqlite3|userland/libsqlite3/build.sh"
    # Auto Layout's private framework, which Foundation re-exports (docs/design/APPKIT.md)
    "CoreAutoLayout|userland/CoreAutoLayout/build.sh"
    # Foundation and CoreData both use the Combine framework's public API.
    "Combine|userland/Combine/build.sh"
    # Finch's Foundation (CF links it upward; docs/design/FOUNDATION.md)
    "Foundation|userland/Foundation/build.sh"
    # CUPS's client library, from Apple's source (no print scheduler).
    "cups|userland/cups/build.sh"
    # Bluetooth values and managers, which report unsupported until Finch has a radio stack.
    "CoreBluetooth|userland/CoreBluetooth/build.sh"
    # Finch's CoreData implementation (models, contexts, SQLite and memory stores).
    "CoreData|userland/CoreData/build.sh"
    # CloudKit local data models, sharing, operations and serialized sync state.
    "CloudKit|userland/CloudKit/build.sh"
    # CFNetwork (HTTP, sockets, hosts, Bonjour, proxies), which CoreServices re-exports
    "CFNetwork|userland/CFNetwork/build.sh"
    "UniformTypeIdentifiers|userland/UniformTypeIdentifiers/build.sh"
    "CoreServices|userland/CoreServices/build.sh"
    # JavaScriptCore, from Apple's WebKit (docs/design/WEBKIT.md)
    "JavaScriptCore|userland/JavaScriptCore/build.sh"
    # WebKit (WebView, WKWebView and its processes), from the same source, with the products the line before leaves
    "WebKit|userland/WebKit/build.sh"
    # CoreSpotlight: a local searchable-item index and query engine over Finch's Metadata layer.
    "CoreSpotlight|userland/CoreSpotlight/build.sh"
    "IOKit|userland/IOKit/build.sh"
    # The plug-in IOKit reaches HID devices through.
    "IOHIDLib|userland/IOKit/hidlib/build.sh"
    # ForceFeedback: joysticks' effects, through their drivers' plug-ins
    "ForceFeedback|userland/ForceFeedback/build.sh"
    # Finch's CoreGraphics over Skia (docs/design/COREGRAPHICS.md)
    "skia|userland/skia/build.sh"
    "CoreGraphics|userland/CoreGraphics/build.sh"
    # SkyLight's SLS calls apps import directly, over CoreGraphics
    "SkyLight|userland/SkyLight/build.sh"
    # The open fonts Finch ships for Apple's (userland/fonts)
    "fonts|userland/fonts/build.sh"
    "CoreText|userland/CoreText/build.sh"
    "WindowServer|userland/WindowServer/build.sh"
    # The HEVC decoder ImageIO and VideoToolbox look for: only with FINCH_HEVC=1
    "HEVC|userland/HEVC/build.sh"
    "ImageIO|userland/ImageIO/build.sh"
    # Caption settings and image-caption metadata over Finch's media frameworks.
    "MediaAccessibility|userland/MediaAccessibility/build.sh"
    # ColorSync (over skcms), which vImage's converters use
    "ColorSync|userland/ColorSync/build.sh"
    # Accelerate (vecLib: all of vDSP; vImage) on the CPU, over CoreGraphics, ColorSync and
    # CoreFoundation.
    "Accelerate|userland/Accelerate/build.sh"
    # CoreVideo: pixel buffers, pools and the display link, with their Swift types
    "CoreVideo|userland/CoreVideo/build.sh"
    # CoreImage: images as recipes, filters rendered on the CPU
    "CoreImage|userland/CoreImage/build.sh"
    # QuartzCore re-exports CoreImage, so link it after that framework is built.
    "QuartzCore|userland/QuartzCore/build.sh"
    # HIServices, which ApplicationServices re-exports (with ColorSync, built above)
    "HIServices|userland/HIServices/build.sh"
    "PrintCore|userland/PrintCore/build.sh"
    # ATS (font validation keys, libFontRegistry) and FontServices (libFontParser): for font managers
    "ATS|userland/ATS/build.sh"
    "SpeechSynthesis|userland/SpeechSynthesis/build.sh"
    "SystemAdministration|userland/SystemAdministration/build.sh"
    # IconServices (private): icons for apps, files and types
    "IconServices|userland/IconServices/build.sh"
    # small private frameworks apps link for a few symbols (SoftLinking, AppSupport, ...)
    "SmallPrivate|userland/SmallPrivate/build.sh"
    # OnBoardingKit (private): welcome and privacy screens, the AppKit side
    "OnBoardingKit|userland/OnBoardingKit/build.sh"
    # Quick Look: thumbnails, the thumbnail generator, the preview panel and view
    "QuickLook|userland/QuickLook/build.sh"
    # AppKit and the frameworks around it (docs/design/APPKIT.md)
    "ApplicationServices|userland/ApplicationServices/build.sh"
    "UIFoundation|userland/UIFoundation/build.sh"
    "CoreUI|userland/CoreUI/build.sh"
    # (the Swift overlay in AppKit makes its images transferable, takes assets' names, and its text
    # attributes take in Accessibility's)
    "CoreTransferable|userland/CoreTransferable/build.sh"
    "Accessibility|userland/Accessibility/build.sh"
    "DeveloperToolsSupport|userland/DeveloperToolsSupport/build.sh"
    # Symbols: symbol effects and their options, as values; AppKit's image views animate them
    "Symbols|userland/Symbols/build.sh"
    # DataDetection: the matches in text, over NSDataDetector; AppKit's pasteboards look for them
    "DataDetection|userland/DataDetection/build.sh"
    "AppKit|userland/AppKit/build.sh"
    # Now-playing values, remote commands and artwork over AppKit.
    "MediaPlayer|userland/MediaPlayer/build.sh"
    # GameController profiles use Finch AppKit input events and Finch IOKit.
    "GameController|userland/GameController/build.sh"
    # PDFKit's document and page objects draw through CoreGraphics and CoreText.
    "PDFKit|userland/PDFKit/build.sh"
    # SwiftUI and the AppIntents bridge need Finch's AppKit and its SwiftUI dependency graph.
    "SwiftUI|userland/SwiftUI/build.sh"
    "RecapPerformanceTesting|userland/RecapPerformanceTesting/build.sh"
    "Cocoa|userland/Cocoa/build.sh"
    # The desktop's own processes (docs/design/FIELDWORK.md)
    "Rail|userland/shell/Rail/build.sh"
    "Files|userland/shell/Files/build.sh"
    "Settings|userland/shell/Settings/build.sh"
    "InstrumentBar|userland/shell/InstrumentBar/build.sh"
    "LoginWindow|userland/shell/LoginWindow/build.sh"
    # OSAnalytics (private): diagnostic reports; ConsoleKit (private): what Console is built on
    "OSAnalytics|userland/OSAnalytics/build.sh"
    "ConsoleKit|userland/ConsoleKit/build.sh"
    # AOSKit (private): iCloud account calls, with no account; AppleSRP (private): SRP-6a client
    "AOSKit|userland/AOSKit/build.sh"
    "AppleSRP|userland/AppleSRP/build.sh"
    # CoreSymbolication (private): the running kernel's symbols, for system_cmds' zprint and zlog
    "CoreSymbolication|userland/CoreSymbolication/build.sh"
    # MagnifierSupport (private): Finch's Magnifier, in SwiftUI (needs userland/SwiftUI/build.sh)
    "MagnifierSupport|userland/MagnifierSupport/build.sh"
    # Charts (Swift Charts): on SwiftUI's public API (needs userland/SwiftUI/build.sh)
    "Charts|userland/Charts/build.sh"
    # Calculate (private): Calculator's engine (keys, evaluation, units)
    "Calculate|userland/Calculate/build.sh"
    # what Calculator links besides: CalculateUI (private: its expression views), SwiftData,
    # TipKit, AppIntents (which gives out RelevanceKit, and has extensions), AXCoreUtilities (private)
    "CalculateUI|userland/CalculateUI/build.sh"
    "SwiftData|userland/SwiftData/build.sh"
    # (what SwiftData has with Core Data, and with SwiftUI, against Finch's SwiftUI modules)
    "_SwiftData_CoreData|userland/_SwiftData_CoreData/build.sh"
    "_SwiftData_SwiftUI|userland/_SwiftData_SwiftUI/build.sh"
    "TipKit|userland/TipKit/build.sh"
    "RelevanceKit|userland/RelevanceKit/build.sh"
    "ExtensionFoundation|userland/ExtensionFoundation/build.sh"
    "AppIntents|userland/AppIntents/build.sh"
    "_AppIntents_AppKit|userland/_AppIntents_AppKit/build.sh"
    "_AppIntents_SwiftUI|userland/_AppIntents_SwiftUI/build.sh"
    # VideoPlayer (SwiftUI and AVKit)
    "_AVKit_SwiftUI|userland/_AVKit_SwiftUI/build.sh"
    "AXCoreUtilities|userland/AXCoreUtilities/build.sh"
    # Network (the path monitor) and MobileAsset (empty asset catalogs): what Font Book links besides
    "Network|userland/Network/build.sh"
    "MobileAsset|userland/MobileAsset/build.sh"
    # libswiftFoundation, libswiftAppKit, libswiftCoreGraphics...: re-exports, for older Swift apps
    "swift-framework-shims|userland/swift/framework-shims.sh Foundation AppKit CoreGraphics System_Foundation CoreData CloudKit"
    # What Terminal links besides: Carbon (HIToolbox, and OpenScripting: Finch's AppleScript
    # and the OSA calls, with osascript), audio, analytics, data detectors
    "Carbon|userland/Carbon/build.sh"
    # OSAKit: scripts, the script view and controller (Script Editor), over OpenScripting
    "OSAKit|userland/OSAKit/build.sh"
    "CoreAudio|userland/CoreAudio/build.sh"
    "AudioToolbox|userland/AudioToolbox/build.sh"
    "AudioUnit|userland/AudioUnit/build.sh"
    "CoreMIDI|userland/CoreMIDI/build.sh"
    "CoreAnalytics|userland/CoreAnalytics/build.sh"
    "libScreenReader|userland/libScreenReader/build.sh"
    "libAccessibility|userland/libAccessibility/build.sh"
    # libpmenergy and libpmsample, which Chromium's helpers link
    "libpmenergy|userland/libpmenergy/build.sh"
    "DataDetectorsCore|userland/DataDetectorsCore/build.sh"
    # Frameworks apps link for services Finch answers as a Mac without them would
    # (no location, biometrics, Wi-Fi, Bluetooth or App Store yet); notifications and
    # login items work in the app and through launchd
    "UserNotifications|userland/UserNotifications/build.sh"
    "CoreLocation|userland/CoreLocation/build.sh"
    "LocalAuthentication|userland/LocalAuthentication/build.sh"
    "ServiceManagement|userland/ServiceManagement/build.sh"
    # the settings of VPNs; nothing carries one (re-exports Network)
    "NetworkExtension|userland/NetworkExtension/build.sh"
    # 2D scenes and games, drawn on the CPU
    "SpriteKit|userland/SpriteKit/build.sh"
    "GameKit|userland/GameKit/build.sh"
    "MetricKit|userland/MetricKit/build.sh"
    "CoreWLAN|userland/CoreWLAN/build.sh"
    "IOBluetooth|userland/IOBluetooth/build.sh"
    "IOBluetoothUI|userland/IOBluetoothUI/build.sh"
    "ScreenCaptureKit|userland/ScreenCaptureKit/build.sh"
    "StoreKit|userland/StoreKit/build.sh"
    # its views (needs SwiftUI and StoreKit)
    "_StoreKit_SwiftUI|userland/_StoreKit_SwiftUI/build.sh"
    "Contacts|userland/Contacts/build.sh"
    # Calendars and reminders, in a store of Finch's own.
    "EventKit|userland/EventKit/build.sh"
    # Intents value objects and local interaction donations; Siri remains unavailable.
    "Intents|userland/Intents/build.sh"
    # Timeline data and the no-host WidgetCenter API.
    "WidgetKit|userland/WidgetKit/build.sh"
    # Contact pickers and cards over Finch Contacts and AppKit.
    "ContactsUI|userland/ContactsUI/build.sh"
    "Accounts|userland/Accounts/build.sh"
    "Metal|userland/Metal/build.sh"
    "MetalKit|userland/MetalKit/build.sh"
    "MetalPerformanceShaders|userland/MetalPerformanceShaders/build.sh"
    "IOSurface|userland/IOSurface/build.sh"
    "GSS|userland/GSS/build.sh"
    "CoreMedia|userland/CoreMedia/build.sh"
    # CoreMediaIO: a machine without cameras, and what camera extensions are written with
    "CoreMediaIO|userland/CoreMediaIO/build.sh"
    # Vision's CPU image requests use CoreGraphics, ImageIO, CoreImage and CoreMedia.
    # CoreML: models read, compiled and run on the CPU, over Accelerate
    "CoreML|userland/CoreML/build.sh"
    "Vision|userland/Vision/build.sh"
    "VideoToolbox|userland/VideoToolbox/build.sh"
    # Audio processing taps and the names of formats
    "MediaToolbox|userland/MediaToolbox/build.sh"
    "AVFAudio|userland/AVFAudio/build.sh"
    # 3D scenes (the objects so far; docs/design/SCENEKIT.md)
    "SceneKit|userland/SceneKit/build.sh"
    "AVFoundation|userland/AVFoundation/build.sh"
    # CoreHaptics: patterns and AHAP files; no Mac has the hardware to play them
    "CoreHaptics|userland/CoreHaptics/build.sh"
    # SafariServices: without a Safari, so nothing has an extension or a universal link
    "SafariServices|userland/SafariServices/build.sh"
    "LocalAuthenticationEmbeddedUI|userland/LocalAuthenticationEmbeddedUI/build.sh"
    # AVKit's player and route views sit on AppKit and AVFoundation.
    "AVKit|userland/AVKit/build.sh"
    # Link metadata fetched by Finch Foundation's URL loader and shown with AppKit.
    "LinkPresentation|userland/LinkPresentation/build.sh"
    "OpenGL|userland/OpenGL/build.sh"
    # Feature flags (os_feature_enabled's Swift face) and the device's answers (libMobileGestalt)
    "FeatureFlags|userland/FeatureFlags/build.sh"
    "libMobileGestalt|userland/libMobileGestalt/build.sh"
    # message tracer messages (built, sent nowhere: Finch collects nothing)
    "libDiagnosticMessagesClient|userland/libDiagnosticMessagesClient/build.sh"
    # Image Capture's frameworks: ImageCaptureCore, ICADevices, and Quartz with ImageKit
    # (docs/design/IMAGECAPTURE.md)
    "ImageCaptureCore|userland/ImageCaptureCore/build.sh"
    "ICADevices|userland/ICADevices/build.sh"
    "Quartz|userland/Quartz/build.sh"
    # Libraries Apple publishes that Finch's commands link (tools/check-closed.py).
    # libedit's generated headers come from its "make lists" target first.
    "zlib|oss zlib libz"
    "bzip2|oss bzip2 All"
    "libedit|oss libedit 'make lists' && oss libedit libedit"
    "libresolv|oss libresolv libresolv"
    # The same from upstream, where Apple doesn't publish its copy for 26.4.
    "xz|userland/xz/build.sh"
    "libxo|userland/libxo/build.sh"
    "libsbuf|userland/libsbuf/build.sh"
    # Closed on macOS; Finch's, over open codecs (needs zlib and xz first).
    "libcompression|userland/libcompression/build.sh"
    # Account checks use CommonCrypto, installed with Finch's corecrypto.
    "corecrypto|make -s -C userland/corecrypto install"
    "account-tools|make -s -C userland/account-tools"
    "OpenDirectory|make -s -C userland/OpenDirectory"
    # The Swift runtime (libobjc links it, as Apple's does)
    "swift|userland/swift/build.sh"
    "swift-overlays|userland/swift/overlays.sh"
    "CryptoKit|userland/CryptoKit/build.sh"
    "pam_modules|oss pam_modules rootok uwtmp self env group nologin sacl launchd"
    "pam|make -s -C userland/pam"
    "libsystem-finch|make -s -C userland/libsystem"
    # Sandbox checks and consumable extensions for Finch's unsandboxed processes.
    "libsandbox|userland/libsandbox/build.sh"
    "libm|make -s -C userland/libm"
    "Security|userland/Security/build.sh"
    # authd: shared authorization rights and credentials (com.apple.authd)
    "authd|make -s -C userland/authd"
    # security: trust settings and certificate checks from the command line
    "security-tool|make -s -C userland/security-tool"
    # kextload: filesystem helpers start their kexts from the boot collection
    "kextload|make -s -C userland/kextload"
    # finch-openandsavepanel: sandboxed apps' open and save panels (after AppKit)
    "openandsavepanel|make -s -C userland/openandsavepanel"
    # finch-distnoted: distributed notifications between processes
    "distnoted|make -s -C userland/distnoted"
    # dirhelper: users' folders in /var/folders
    "dirhelper|make -s -C userland/dirhelper"
    # trustd: certificates judged for processes whose sandbox refuses the system's roots
    "trustd|make -s -C userland/trustd"
    # finch-securityagent: authorization's password dialog
    "securityagent|make -s -C userland/securityagent"
    # finch-usernotificationcenter: CFUserNotification's alerts
    "usernotificationcenter|make -s -C userland/usernotificationcenter"
    "CryptoTokenKit|userland/CryptoTokenKit/build.sh"
    # the re-exports of the frameworks built since the first of them
    "swift-framework-shims-2|userland/swift/framework-shims.sh Contacts Vision CryptoTokenKit CoreML"
    "securityd|userland/securityd/build.sh"
    "pam-keychain|make -s -C userland/pam keychain"
    "SecurityFoundation|userland/SecurityFoundation/build.sh"
    # Certificate, identity, keychain, and authorization panels over AppKit/Security.
    "SecurityInterface|userland/SecurityInterface/build.sh"
    # Web sign-in, Apple ID, and passkey request types; system services report unavailable.
    "AuthenticationServices|userland/AuthenticationServices/build.sh"
    # DiskArbitration's client and daemon, from Apple's source.
    "DiskArbitration|userland/DiskArbitration/build.sh"
    "diskarbitrationd|userland/oss/DiskArbitration.daemon.build.sh"
    "diskdev_cmds|userland/oss/diskdev_cmds.build.sh"
    "msdosfs|userland/oss/msdosfs.build.sh"
    "trace|make -s -C userland/libsystem/trace install"
    "Libsystem|oss Libsystem Libsystem"
    "llvm-runtimes|tools/build-llvm-runtimes.sh"
    "objc4|oss objc4 objc-env objc"
    "dyld|oss dyld dyld libdyld"
    "libsysmon|make -s -C userland/libsysmon"
    # libdispatch's firehose server for finch-logd: a static archive (named by Xcode's
    # lib prefix on its target name), moved out of the image tree.
    "firehose|oss libdispatch libfirehose_server && mkdir -p build/userland/lib && mv -f build/root/usr/lib/system/liblibfirehose_server.a build/userland/lib/libfirehose_server.a"
    "logd|make -s -C userland/logd"
    "pboard|make -s -C userland/pboard"
    # the audio server (CoreAudio's devices)
    "audiod|make -s -C userland/coreaudiod"
    "appleeventsd|make -s -C userland/appleeventsd"
    # what changes in the file system, for FSEvents
    "fseventsd|make -s -C userland/fseventsd"
    # pbcopy and pbpaste (the pasteboard from the command line)
    "pbcopy|make -s -C userland/pbcopy"
    # Finch's sounds (made by userland/sounds/mksound.py)
    "sounds|make -s -C userland/sounds"
    # finch-update (signed updates, checked with Finch's Security)
    "update|make -s -C userland/update"
    # finch-data-volume (rc mounts the configured data volume with it)
    "data-volume|make -s -C userland/data-volume"
    # scutil and networksetup (Finch's own, over its SystemConfiguration)
    "scutil|make -s -C userland/scutil"
    # finch-init is launchd; launchctl talks to it
    "finch-init|make -s -C userland/finch-init"
    "launchctl|make -s -C userland/launchctl"
    # finch-setup: a new system's first account (finch-init runs it before login)
    "finch-setup|make -s -C userland/finch-setup"
    "networksetup|make -s -C userland/networksetup"
    # Finch's sandbox profiles (system.sb; services' own come with them)
    "sandbox-profiles|make -s -C userland/sandbox-profiles"
    # screencapture and its service (Apple's Screenshot app asks the service)
    "screencapture|make -s -C userland/screencapture"
    # Commands (userland/INVENTORY.md lists the deferred ones that don't build yet)
    "file_cmds|oss_cmds file_cmds executables"
    "shell_cmds|oss_cmds shell_cmds All_OSX"
    "text_cmds|oss_cmds text_cmds executables"
    "adv_cmds|oss_cmds adv_cmds Desktop"
    "system_cmds|oss_cmds system_cmds All_MacOSX"
    "bash|oss bash bash"
    "zsh|oss zsh"
    "bc|oss bc"
    "cron|oss cron"
    # Finch's own, after the commands so they're what the image gets
    "sh|make -s -C userland/sh"
    "mount_tmpfs|make -s -C userland/mount_tmpfs"
    # Finch's login rules again: shell_cmds and system_cmds install Apple's su and passwd
    "pam-policy|make -s -C userland/pam policy"
    # Last: every source as pinned, with only Finch's patches, its licence notice
    # installed, and /usr/share/finch/SOURCES.txt recording them.
    "provenance|python3 tools/release/provenance.py"
)

selected="$*"
for requested in "$@"; do
    known=0
    for s in "${steps[@]}"; do
        [[ "${s%%|*}" == "${requested}" ]] && known=1
    done
    if [[ "${known}" -eq 0 ]]; then
        echo "error: unknown build step '${requested}'" >&2
        exit 1
    fi
done
for s in "${steps[@]}"; do
    name="${s%%|*}" cmd="${s#*|}"
    [[ -n "${selected}" && " ${selected} " != *" ${name} "* ]] && continue
    echo "==> ${name}"
    if ! eval "${cmd}"; then
        echo "error: step '${name}' failed (logs in build/logs/)" >&2
        exit 1
    fi
done
echo "==> done; next: tools/vm/mkramdisk.sh"
