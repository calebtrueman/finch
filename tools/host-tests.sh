#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Run the host test suite: each comparison test against Apple's frameworks and
# against Finch's (build/root, through DYLD_FRAMEWORK_PATH), comparing all but
# the first line (which names the image used), and each Finch-only window-server
# test against its .expected file. Prints one line per test and a summary;
# exits non-zero if any differ. Machine-dependent output fields are masked in both
# outputs (tools/test-masks.txt); known failures, each with its reason, are listed in
# tools/host-test-exceptions.txt (one that passes again fails the run).
#
#   tools/host-tests.sh [NAME...]     (NAME as in finch-NAME; default: all)
#   FINCH_TRIAL=dir  puts dir first in DYLD_FRAMEWORK_PATH (a trial AppKit, say)
#
# Build the tests first (make -C userland/tests). Run this script directly:
# perl, python and /bin/sh would lose DYLD_* to SIP.
set -uo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${FINCH_ROOT}"
# Finch draws in Classic, AppKit's Aqua-compatible theme, to compare with Apple's (docs/design/FIELDWORK.md).
export FINCH_THEME=Classic
B=build/userland
R=build/root/System/Library
IOS_R=build/root/System/iOSSupport/System/Library
# The private keychain tests verify the exact loaded Security image before any call.
export FINCH_TEST_SECURITY_IMAGE="${FINCH_TRIAL:-${R}/Frameworks}/Security.framework/Security"
# (frameworks nested in umbrellas are found by their own name, so their folders are listed too)
FW="${FINCH_TRIAL:+${FINCH_TRIAL}:}${R}/Frameworks:${IOS_R}/Frameworks:${R}/PrivateFrameworks:${R}/Frameworks/Quartz.framework/Frameworks"
FW="${FW}:${R}/Frameworks/CoreServices.framework/Versions/A/Frameworks:${R}/Frameworks/ApplicationServices.framework/Versions/A/Frameworks"
FW="${FW}:${R}/Frameworks/Carbon.framework/Versions/A/Frameworks"
FW="${FW}:${R}/Frameworks/OpenDirectory.framework/Versions/A/Frameworks:${R}/Frameworks/Accelerate.framework/Versions/A/Frameworks:${R}/Frameworks/MetalPerformanceShaders.framework/Versions/A/Frameworks"
# Without Finch's own frameworks the Mac's would load, and be compared with themselves.
if [[ -n "${FINCH_TRIAL:-}" && ! -d "${FINCH_TRIAL}" ]] || [[ -z "$(ls -A "${R}/Frameworks" 2>/dev/null)" ]]; then
    echo "host-tests: no frameworks in ${FINCH_TRIAL:-${R}/Frameworks}: build them first" >&2
    exit 1
fi
# finch_has NAME: whether the frameworks a Metal test needs are built. (On the Mac's GPU nothing runs but what userland/tests/metal-device.h lists.)
finch_has() {
    case "$1" in
    mps-*) [[ -f "${R}/Frameworks/Metal.framework/Versions/A/Metal" && -f "${R}/Frameworks/MetalPerformanceShaders.framework/Versions/A/MetalPerformanceShaders" ]] ;;
    metal-*) [[ -f "${R}/Frameworks/Metal.framework/Versions/A/Metal" ]] ;;
    esac
}
SERVER=build/root/usr/libexec/finch-windowserver
TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT
# Finch's standalone libraries, alone on the library path (all of build/root/usr/lib would
# swap in its libSystem as well)
mkdir -p "${TMP}/lib"
for l in libMobileGestalt libDiagnosticMessagesClient libcups.2 libAccessibility libxslt.1 libexslt.0; do ln -s "${FINCH_ROOT}/build/root/usr/lib/${l}.dylib" "${TMP}/lib/"; done
ln -s "${FINCH_ROOT}/build/root/usr/lib/system/libfinchaccount.dylib" "${TMP}/lib/"
ln -s "${FINCH_ROOT}/build/root/usr/lib/system/libsystem_dnssd.dylib" "${TMP}/lib/"
ln -s "${FINCH_ROOT}/build/root/usr/lib/libsandbox.1.dylib" "${TMP}/lib/"
# IOKit loads this plug-in by its full path; dyld looks here for its name first. (The
# Mac's own needs HID events, which Finch's IOKit doesn't have.)
ln -s "${FINCH_ROOT}/build/root/System/Library/Extensions/IOHIDFamily.kext/Contents/PlugIns/IOHIDLib.plugin/Contents/MacOS/IOHIDLib" "${TMP}/lib/"
# WebCore links weakly to frameworks Finch doesn't have, and opens others when it needs them. Here the build Mac's
# would load, over Finch's Foundation, and stop the process: copies that look for them where nothing is, as in the image.
if [[ -d "${R}/Frameworks/WebKit.framework/Versions/A/Frameworks" ]]; then
    mkdir "${TMP}/webkit"
    cp -Rc "${R}/Frameworks/WebKit.framework/Versions/A/Frameworks/"*.framework "${TMP}/webkit/"
    for f in WebCore WebKitLegacy; do
        tools/hide-absent.py build/root "${TMP}/webkit/${f}.framework/Versions/A/${f}"
        codesign -f -s - "${TMP}/webkit/${f}.framework/Versions/A/${f}" 2>/dev/null
    done
    FW="${FW}:${TMP}/webkit"
fi
# WebKit.framework with its processes (userland/WebKit/build.sh install), started by the Mac's launchd: a copy without
# the private entitlements it would refuse, whose sandboxes may read Finch's frameworks where they are (not /System).
WEBKIT=""
if [[ -f "${R}/Frameworks/WebKit.framework/Versions/A/WebKit" ]]; then
    WEBKIT="$(cd "${TMP}" && pwd -P)/wkwebview"
    mkdir "${WEBKIT}"
    cp -Rc "${R}/Frameworks/WebKit.framework" "${WEBKIT}/"
    v="${WEBKIT}/WebKit.framework/Versions/A"
    for f in WebCore WebKitLegacy; do cp -c "${TMP}/webkit/${f}.framework/Versions/A/${f}" "${v}/Frameworks/${f}.framework/Versions/A/${f}"; done
    for f in "${v}"/Resources/*.sb; do
        printf '\n(allow file-read* file-map-executable (subpath "%s") (subpath "%s") (subpath "%s"))\n' "${FINCH_ROOT}/build" "${WEBKIT%/*}" "${v}" >> "${f}"
    done
    /usr/libexec/PlistBuddy -c "Add :com.apple.security.cs.allow-jit bool YES" "${TMP}/jit.entitlements" > /dev/null
    for f in "${v}"/XPCServices/*.xpc; do
        tools/hide-absent.py build/root "${f}/Contents/MacOS/$(basename "${f}" .xpc)"
        codesign -f -s - --entitlements "${TMP}/jit.entitlements" "${f}" 2>/dev/null
    done
    tools/hide-absent.py build/root "${v}/WebKit"
    codesign -f -s - "${v}/WebKit" 2>/dev/null
fi
ln -s "${FINCH_ROOT}/build/root/usr/lib/libpmenergy.dylib" "${FINCH_ROOT}/build/root/usr/lib/libpmsample.dylib" "${TMP}/lib/"
# The optional HEVC decoder, when it was built (userland/HEVC); alone, so that a test can do without
mkdir -p "${TMP}/hevc"
[[ ! -e build/root/usr/lib/finch/libfinch_hevc.dylib ]] || ln -s "${FINCH_ROOT}/build/root/usr/lib/finch/libfinch_hevc.dylib" "${TMP}/hevc/"
LIBS="build/root/usr/lib/swift:${TMP}/lib:${TMP}/hevc:${R}/Frameworks/OpenGL.framework/Versions/A/Libraries:${R}/Frameworks/Accelerate.framework/Versions/A/Frameworks/vecLib.framework/Versions/A"

# name|arguments: comparison tests (arguments are relative to the repo root)
COMPARE=(
    "javascriptcore-test|" "javascriptcore-swift-test|"
    "swiftui-effects-test|userland/tests/swiftui-effects.pixels" "swiftui-canvas-test|userland/tests/swiftui-canvas.pixels" "swiftui-styles-test|userland/tests/swiftui-styles.pixels" "swiftui-keyframes-test|userland/tests/swiftui-keyframes.pixels"
    "swiftui-values-test|userland/tests/swiftui-values.pixels" "swiftui-containers-test|userland/tests/swiftui-containers.pixels"
    "charts-values-test|" "charts-layout-test|userland/tests/charts-layout.pixels" "charts-marks-test|userland/tests/charts-marks.pixels" "charts-selection-test|" "charts-animation-test|" "charts-accessibility-test|userland/tests/charts-accessibility.pixels"
    "swiftui-scrolling-test|userland/tests/swiftui-scrolling.pixels"
    "swiftui-stress-test|" "swiftui-hosting-test|" "swiftui-forms-test|" "swiftui-list-test|"
    "swiftui-modifiers-test|userland/tests/swiftui-modifiers.pixels"
    "swiftui-pieces-test|userland/tests/swiftui-pieces.pixels"
    "swiftui-text-test|userland/tests/swiftui-text.pixels" "swiftui-coredata-test|"
    "swiftui-controls-test|userland/tests/swiftui-controls.pixels"
    "swiftui-accessibility-test|" "swiftui-tables-test|"
    "appkit-misc2-test|" "forward-test|" "runtime-test|"
    # hid-test: the VM runs the last one listed (it has other devices than this Mac).
    "daemon-test|" "carbon-events-test|" "hitoolbox-test|" "hishape-test|" "carbon-theme-test|" "hid-test|devices" "hid-test|" "appleevents-test|" "appleevents-build-test|" "collation-keys-test|" "file-operations-test|" "searchkit-test|" "internet-config-test|" "translation-test|" "web-services-test|" "components-test|" "coreservices-query-test|" "iconref-test|" "carboncore-small-test|" "thread-manager-test|" "speech-synthesis-test|" "metadata-query-test|" "directory-enumerator-test|"
    "iokit-test|" "pdfkit-test|" "pdfkit-annotations-test|" "pdfkit-text-test|" "pdfkit-view-test|" "avkit-test|" "intents-test|" "gamecontroller-test|" "gamepads-test|" "vision-test|" "cloudkit-test|"
    "iokit-test|" "pdfkit-test|" "avkit-test|" "videoplayer-test|" "intents-test|" "gamecontroller-test|" "gamepads-test|" "vision-test|" "cloudkit-test|"
    "coreml-models-test|${B}/coreml-models" "coreml-overlay-test|${B}/coreml-models" "coreml-test|${B}/coreml-models"
    "avcapture-test|" "coreaudio-overlay-test|" "corevideo-overlay-test|" "coremedia-overlay-test|" "coremidi-overlay-test|" "metal-overlay-test|" "compression-overlay-test|" "corelocation-overlay-test|" "videotoolbox-overlay-test|" "intents-overlay-test|" "quicklookui-overlay-test|" "cloudkit-overlay-test|" "avcomposition-test|" "avcompose-test|" "avexport-media-test|" "avaudiomix-test|" "avmetadata-group-test|" "avaudiomix-output-test|" "avvideocomposition-test|" "avmedia-selection-test|" "avwriter-media-test|" "avmovie-test|" "avrender-sync-test|" "avasset-compat-test|" "avvariant-test|" "avmusic-event-test|" "avaudio-recorder-test|" "avaudio-sequencer-test|" "avaudio-midi-player-test|" "avcaption-test|" "avcaption-group-test|" "avcaption-conformer-test|" "avcaption-validator-test|" "avcaption-renderer-test|" "avsample-cursor-test|" "avsample-buffer-generator-test|" "avsample-buffer-layer-test|" "avsample-reference-test|" "avvideo-composition-reader-test|" "avtext-style-test|" "avdownload-values-test|" "avtimeformatter-test|" "avmedia-data-collector-test|" "avcontent-auth-test|" "avaudio-renderer-test|"
    "media-player-test|" "media-accessibility-test|" "corebluetooth-test|" "libsandbox-test|" "quarantine-process-test|" "socket-wait-test|" "cryptotokenkit-test|" "widgetkit-test|"
    "constants-test|" "calculate-test|" "swiftdata-test|" "tipkit-test|" "avaudio-file-test|" "avaudio-compressed-buffer-test|" "avaudio-converter-test|" "avaudio-engine-test|" "avaudio-player-test|" "avaudio-unit-test|" "audiounit-effects-test|" "itemprovider-test|" "formatters2-test|" "string-subclass-test|" "urlsession-privacy-test|" "urlsession-addresses-test|" "urlcache-test|" "appkit-small3-test|" "compositional-test|" "filepromise-test|" "appkit-swift2-test|" "appkit-swift3-test|" "appkit-small4-test|" "private-calls-test|" "mobilegestalt-test|" "utilities-test|" "foundation-audit-test|" "tree-test|" "tree-controller-test|" "controllers-coredata-test|" "browser-bindings-test|" "outline-tree-test|" "persistent-document-test|" "outline-bindings-test|" "typeselect-test|" "screencapturekit-test|" "appkit-compat-test|" "pdf-image-rep-test|" "sounddesc-test|" "avasset-test|" "avexport-test|" "avfoundation-overlay-test|" "avreader-test|" "avwriter-test|" "avimage-test|" "avplayer-test|" "opengl-test|" "opengl-core-test|" "appkit-typedstream-test|" "system-images-test|" "quartzfilters-test|" "printcore-test|" "symbols-test|" "symbol-effects-test|" "symbol-effects-swift-test|" "appkit-symbol-effects-test|" "appkit-symbol-effects-swift-test|" "data-detection-test|" "pasteboard-detection-test|" "xml-test|" "document-more-test|" "textview-more-test|" "windowing-more-test|" "contacts-search-links-test|" "contacts-search-links-swift-test|" "avaudio-codec-test|"
    "cf-test|" "cups-test|" "forcefeedback-test|" "corehaptics-test|" "coremediaio-test|" "safariservices-test|" "codesigner-test|" "pmenergy-test|" "laembeddedui-test|" "foundation-test|" "foundation-gaps-test|" "intl-test|" "misc-test|" "data-test|" "collections-test|" "kvc-test|" "typedstream-test|" "tiff-test|" "colorsync-test|" "colorsync-devices-test|" "iconservices-test|" "smallprivate-test|" "quicklook-test|" "exports-test|" "cookies-test|" "foundation-more-test|" "appkit-values-test|" "hiservices-test|" "scripting-test|" "cfnetwork-test|" "coreimage-test|" "cgevent-test|" "keylayout-test|" "contacts-test|" "accounts-test|" "opendirectory-objects-test|" "metal-test|" "metalkit-test|" "audiounit-framework-test|" "coremidi-test|" "iosurface-test|" "gss-test|" "cfurl-test|" "pasteboard-test|" "coremedia-test|" "corevideo-test|" "audiotoolbox-test|" "audioconverter-test|" "extaudiofile-test|" "extaudiofile-test|--src-check" "applescript-test|" "fileversion-test|" "textformats-test|" "worddoc-test|" "network-test|" "coredata-test|" "coredata-stores-test|" "coredata-classes-test|" "coredata-migration-test|" "coredata-hash-test|" "coredata-xml-test|" "coredata-binary-test|" "filewrapper-rtfd-test|" "pasteboard-rich-test|" "network-c-test|" "cfxml-test|" "cf-bundle-arch-test|" "cf-preferences-container-test|" "videotoolbox-test|" "appintents-test|" "appintents-local-test|" "appintents-swiftui-test|" "network-loopback-test|" "network-c-protocols-test|" "network-websocket-test|" "network-framer-test|" "network-structured-test|" "network-stress-test|" "network-tls-listener-test|" "network-quic-test|" "network-dtls-test|" "network-proxy-test|" "urlsession-proxy-test|" "nsxpc-test|" "xpc-multi-test|" "surface-sharing-test|" "appintents-values-test|" "coredata-entities-test|" "audiocodec-test|" "metal-device-test|" "metal-compute-test|" "network-listener-port-test|" "network-relay-test|" "urlsession-relay-test|" "metal-render-test|" "metal-layer-test|" "metal-compressed-test|" "networkextension-test|" "tls-server-name-test|" "spritekit-node-test|" "spritekit-action-test|" "spritekit-render-test|" "spritekit-scene-test|" "quartzcore-scene-test|" "appkit-suggestions-test|" "appkit-focus-test|" "appkit-small5-test|" "appkit-pointer-test|" "appkit-titlebar-test|" "avmutable-movie-test|" "audiocodec-he-test|" "avsoundfile-test|" "audiofile-ima-test|" "metal-compute-test|source" "metal-render-test|source" "metal-source-test|" "spritekit-physics-test|" "spritekit-joint-test|" "spritekit-field-test|" "network-interface-test|" "spritekit-emitter-test|" "spritekit-tilemap-test|" "spritekit-files-test|" "avwriter-sound-test|" "audiofile-layout-test|" "avfragment-test|" "metal-claims-test|source" "spritekit-atlas-test|" "metal-common-test|source" "spritekit-warp-test|" "spritekit-swift-test|" "metal-indirect-test|source" "gamekit-test|" "metrickit-test|" "appkit-popup-menu-test|" "videotoolbox-web-test|" "avplayer-observers-test|" "avplayer-metrics-test|" "coredata-files-test|" "avplayer-timeline-test|" "eventkit-test|" "eventkit-swift-test|"
    "cf-classes-test|" "cf-associated-test|" "security-import-test|" "security-legacy-test|" "network-tls-metadata-test|" "distnotify-test|" "file-replace-test|" "new-classes-test|" "websocket-test|" "do-test|" "foundation-edges-test|" "appkit-edges-test|" "appkit-classes-test|" "archive-test|" "predicate-test|" "measurement-test|" "bridge-test|" "streams-test|" "documents-test|"
    "files-test|" "xmlparser-test|" "cfnotify-test|" "l10n-test|" "uti-test|" "cg-test|" "cg-overlay-test|" "cg-api-test|" "cg-hdr-test|" "cg-private-test|" "cg-region-test|" "foundation-overlay-test|" "swift-predicate-test|" "predicate-options-test|" "swift-messages-test|" "foundation-values-test|" "swift-text-test|" "swift-values-test|" "foundation-old-test|" "cf-usernotification-test|" "foundation-private-test|" "metal-tessellation-test|source" "print-operation-test|" "avloading-test|" "coredata-sqlite-test|" "coredata-conflicts-test|" "coredata-overlay-test|" "coredata-validation-test|" "coredata-objects-test|" "coreimage-filters-test|" "ogg-test|" "coremedia-bridge-test|" "avtimed-metadata-test|" "avfoundation-async-test|" "avmedia-modes-test|" "audiofile-tags-test|" "audiofile-far-test|" "storekit-test|" "storekit-swift-test|" "keylayouts-test|" "metal-common3-test|source" "metal-mac2-test|source" "swiftdata-schema-test|" "swiftdata-context-test|" "swiftdata-store-test|" "swiftdata-migration-test|" "avmetadata-files-test|" "coreimage-barcode-test|" "mps-core-test|" "mps-image-test|" "mps-image2-test|" "mps-matrix-test|" "mps-conversion-test|" "mps-ndarray-test|" "corevideo-metal-test|" "metal-start-test|source" "metal-files-test|" "metal-dynamic-test|source" "storekit-swiftui-test|" "scenekit-nodes-test|" "scenekit-geometry-test|" "scenekit-shapes-test|" "scenekit-deform-test|" "scenekit-materials-test|" "scenekit-scene-test|" "scenekit-actions-test|" "scenekit-animation-test|" "scenekit-constraints-test|" "avaudio-environment-test|" "scenekit-sound-test|" "foundation-data-errors-test|" "scenekit-files-test|" "scenekit-collada-test|" "avstreamparser-test|" "shared-objects-test|" "cookie-text-test|" "avwriter-metadata-test|" "avcaption-adaptor-test|" "avanimationtool-test|" "avcomposition-overlay-test|" "avtimed-text-test|" "audio-decoder-component-test|" "avplayer-video-output-test|" "swiftdata-swiftui-test|" "metal-functions-test|source" "metal-conversions-test|source"
    "cg-draw-test|userland/tests/cg-draw-reference.bin" "cgpdf-test|" "imageio-test|" "imageio-gif-test|" "imageio-metadata-test|" "imageio-heif-test|" "imageio-heic-test|" "imageio-heic-test|--without" "videotoolbox-hevc-test|" "videotoolbox-hevc-test|--without"
    "ct-test|" "quartzcore-test|" "calayer-test|" "ca-animation-test|" "ca-webkit-test|" "appkit-animator-test|" "uifoundation-test|userland/tests/uifoundation-reference.bin" "text-metrics-test|" "appkit-core-test|" "appkit-gaps-test|" "appkit-draw-test|userland/tests/appkit-draw-reference.bin" "accelerate-test|" "vdsp-test|" "vmisc-test|" "blas-test|" "vimage-test|" "quadrature-test|" "linearalgebra-test|" "sparseblas-test|" "sparse-test|" "lapack-test|" "blas-args-test|" "urlsession-http2-test|" "urlsession-coding-test|" "urlsession-keepalive-test|" "urlsession-ntlm-test|" "defaults-arguments-test|" "bootstrap-register-test|" "data-detector-test|" "content-types-test|" "bnns-test|" "ct-layout-test|" "ct-fonts-test|" "ct-css-test|" "cgstyle-test|" "appkit-flipped-layer-test|" "cfurl-loading-test|" "webkit-calls-test|" "scrollerimp-test|" "webview-test|" "wkwebview-test|" "wkwebview-pages-test|userland/tests/wkwebview-pages-test.js ${R}/Fonts/LiberationSans-Regular.ttf" "urlconnection-test|" "urlsession-http3-test|" "appkit-button-metrics-test|"
    "appkit-containers-test|" "appkit-controls-test|${B}/controls-test.nib" "appkit-menu-test|${B}/menu-test.nib"
    "appkit-text-test|${B}/appkit-text-test.nib" "appkit-document-test|${B}" "nib-test|${B}/nib-test.nib"
    "appkit-layout-test|${B}" "appkit-bindings-test|${B}/appkit-bindings-test.nib" "appkit-panels-test|"
    "textkit2-test|" "appkit-tables-test|" "appkit-containers2-test|" "appkit-controls2-test|" "imagekit-test|" "imagekit-views-test|"
    "coreservices-test|build/coreservices-test" "coreservices-additions-test|" "coreservices-locales-test|--locales" "coreservices-threads-test|--threads" "coreservices-time-manager-test|--time-manager" "coreservices-mp-timers-test|--mp-timers" "coreservices-identity-test|--identity" "coreservices-option-keys-test|--only-option-keys" "security-test|build/userland/apps/SecurityResourceTest.app" "sysconfig-test|" "markdown-test|" "rtf-test|" "filecoordinator-test|" "textfinder-test|" "ruler-test|" "textblock-test|" "combine-test|" "cryptokit-test|" "cftokenizer-test|" "urlsession-trust-test|" "urlsession-private-test|" "ssl-server-auth-test|" "urlsession-test|" "swift-overlay-test|" "swift-runtime-test|" "auth-frameworks-test|" "urlsession-become-test|" "cookie-rules-test|" "urlsession-redirects-test|" "trust-chains-test|userland/tests/trust-chains"
)
# Finch-only window-server tests and their expected output
EXPECT=(window controls-window menu-window text-window panels-window notices-window animation-window tables-window statusbar drag-window screencapture screenrecord avplayer opengl symbol-motion busy-loop layer-surface secure-window keyboard-window fieldwork-controls fieldwork-windows resize-window cursor-window tooltip-window titlebar-window tabs-window)
FINCH_ONLY=("defaults-threads-test|" "coreaudio-hal-test|" "metal-missing-test|" "metal-texels-test|" "metal-draws-test|" "metal-time-test|" "ws-test|${SERVER}" "appleevents-finch-test|${SERVER} build/root/usr/libexec/finch-appleeventsd" "font-replacements-test|" "lapack-qz-test|" "cloudkit-unavailable-test|" "contacts-search-links-fetch-test|--fetch-local" "quartzcore-renderer-test|" "security-core-test|" "security-keychain-encryption-test|" "keychain-crypto-test|" "security-keychain-storage-test|" "security-trust-settings-test|" "security-roots-test|userland/tests/security-https-chain.pem" "audiounit-test|" "audioqueue-test|" "avaudio-buffer-test|" "avaudio-services-test|" "configd-daemon-test|" "configd-dns-test|" "console-policy-test|" "corebluetooth-unsupported-test|" "cryptotokenkit-empty-test|" "quic-engine-test|" "network-proxy-auth-test|" "urlsession-proxy-auth-test|" "layerhost-window-test|${SERVER}" "ws-input-test|${SERVER}" "rail-test|${SERVER} ${R}/CoreServices/Rail.app/Contents/MacOS/Rail" "network-relay-refusal-test|" "metal-window-test|${SERVER}" "networkextension-refusal-test|" "ws-session-test|${SERVER}" "system-display-test|" "loginwindow-test|${SERVER}" "instrumentbar-test|${SERVER} ${R}/CoreServices/InstrumentBar.app/Contents/MacOS/InstrumentBar ${R}/CoreServices/Rail.app/Contents/MacOS/Rail build/root/usr/libexec/finch-appleeventsd" "network-system-proxy-test|" "mdnsd-resolvers-test|" "spritekit-view-test|" "coreaudio-server-test|" "audio-playback-test|" "extension-main-test|" "ws-tear-test|${SERVER}" "network-datagrams-test|" "filemanager-test|${SERVER} build/root/System/Applications/Files.app build/root/usr/libexec/finch-appleeventsd" "gamekit-signedout-test|" "security-import-keychain-test|keychain" "security-preferences-test|preferences" "ogg-test|--finch" "storekit-nostore-test|" "metadata-query-finch-test|" "file-trash-finch-test|" "iconref-finch-test|" "coreservices-query-files-test|--files" "internet-config-finch-test|" "files-desktop-test|${SERVER} build/root/System/Applications/Files.app build/root/usr/libexec/finch-appleeventsd" "fsevents-test|${B}/finch-fseventsd-unentitled ${B}/finch-fsevents-feed" "fseventsd-test|${B}/finch-fseventsd-unentitled" "appearance-change-test|${SERVER}" "settings-test|${SERVER} build/root/System/Applications/Settings.app build/root/usr/libexec/finch-appleeventsd" "storekit-swiftui-nostore-test|" "scenekit-damage-test|" "coreaudio-hal-test|" "urlcache-files-test|" "avvideo-renderer-test|" "avaudio-renderer-he-test|" "videotoolbox-vp8-test|" "audio-decoder-component-test|--finch" "metal-pointers-test|" "eventkit-store-test|")

# (tests that play sound start this audio server under a private name)
export FINCH_AUDIOD="${PWD}/build/root/usr/libexec/finch-audiod"

want() {
    [[ $# -eq 0 || -z "${SELECTED}" ]] && return 0
    [[ " ${SELECTED} " == *" $1 "* ]]
}
SELECTED="$*"
for selected in "$@"; do
    known=0
    for entry in "${COMPARE[@]}" "${FINCH_ONLY[@]}"; do
        [[ "${entry%%|*}" == "${selected}" ]] && known=1
    done
    for name in "${EXPECT[@]}"; do
        [[ "appkit-${name}-test" == "${selected}" ]] && known=1
    done
    case "${selected}" in contacts-store-test|metal-devices-test|metal-limits-test|hello-test|swiftui-desktop-test|swiftui-controls-app-test|swiftui-tables-app-test|swiftui-gestures-test|swiftui-document-app-test) known=1 ;; esac
    case "${selected}" in contacts-store-test|metal-devices-test|hello-test|swiftui-desktop-test|swiftui-controls-app-test|swiftui-windows-app-test|swiftui-tables-app-test|swiftui-gestures-test|swiftui-document-app-test|swiftdata-document-app-test) known=1 ;; esac
    if [[ "${known}" -eq 0 ]]; then
        echo "unknown test: ${selected}" >&2
        exit 1
    fi
done
# Known failures (tools/host-test-exceptions.txt): "test: reason", or "test (1x display):
# reason" for one that fails when this Mac's main display isn't Retina (Apple's AppKit then
# rounds frames to whole points; with a Retina display attached too, its window may land on
# either, so such a test may pass). One that passes fails the run until it's removed, but
# for a display exception.
MAIN_1X=0
system_profiler SPDisplaysDataType 2>/dev/null | awk '/Resolution:/ { r = $0 } /Main Display: Yes/ { print r }' |
    grep -q Retina || MAIN_1X=1
# A nib can restore its window onto an attached 1x display even when the main display is
# Retina. Finch has no display list, so that window's saved screen position cannot match.
ATTACHED_1X=0
if system_profiler SPDisplaysDataType 2>/dev/null | awk '
    /Resolution:/ {
        split($0, size, /[^0-9]+/)
        width = size[2]
        height = size[3]
        matches = 0
    }
    /UI Looks like:/ {
        split($0, size, /[^0-9]+/)
        if (width == size[2] && height == size[3]) matches = 1
    }
    /Online: Yes/ {
        if (matches) found = 1
        matches = 0
    }
    END { exit !found }
'; then
    ATTACHED_1X=1
fi
exception() {
    local line name rest
    while IFS= read -r line; do
        [[ -z "${line}" || "${line}" == \#* ]] && continue
        name="${line%%:*}"
        rest="${line#*:}"
        if [[ "${name}" == "$1 (1x display)" ]]; then
            if [[ "${MAIN_1X}" -eq 1 || "${ATTACHED_1X}" -eq 1 ]]; then
                echo "display:${rest# }"
                return 0
            fi
        fi
        if [[ "${name}" == "$1" ]]; then
            echo "${rest# }"
            return 0
        fi
    done < tools/host-test-exceptions.txt
    return 1
}
# Machine-dependent output fields (tools/test-masks.txt), masked in both outputs
masked() {
    local expr=()
    while read -r test sub; do
        [[ "${test}" == "$1" ]] && expr+=(-e "${sub}")
    done < <(grep -v '^#' tools/test-masks.txt)
    if [[ ${#expr[@]} -gt 0 ]]; then sed -E "${expr[@]}" "$2"; else cat "$2"; fi
}
pass=0
fail=0
skip=0
known=0
excused=""  # set by report: what the last failure is known for
if want vision-test; then rm -f build/compat-results/Vision.json; fi
report() {
    local why
    excused=""
    if why=$(exception "$1"); then
        case "$2" in
        ok*)
            if [[ "${why}" == display:* ]]; then
                printf '%-34s %s\n' "$1" "$2"
                return
            fi
            printf '%-34s %s\n' "$1" "passes now: remove its exception"
            excused="pass"
            ;;
        *)
            printf '%-34s %s\n' "$1" "known: $2 (${why#display:})"
            excused="fail"
            ;;
        esac
        return
    fi
    printf '%-34s %s\n' "$1" "$2"
}
count_fail() {
    if [[ "${excused}" == "fail" ]]; then known=$((known + 1)); else fail=$((fail + 1)); fi
}
count_pass() {
    if [[ "${excused}" == "pass" ]]; then fail=$((fail + 1)); else pass=$((pass + 1)); fi
}

for entry in "${COMPARE[@]}"; do
    name="${entry%%|*}"
    args="${entry#*|}"
    want "${name}" || continue
    bin="${B}/finch-${name}"
    # Metal's source goes to Finch's compiler service: the one in the test's app, by its name (launchd
    # here has Apple's for com.apple.MTLCompilerService), or a process of the framework's own.
    unset FINCH_METAL_COMPILER
    if [[ "${name}" == metal-source-test ]]; then
        bin="${B}/apps/MetalSource.app/Contents/MacOS/finch-metal-source-test"
        export FINCH_METAL_COMPILER=org.finch.test.metalcompiler
    elif [[ "${name}" == metal-* && "${args}" == source ]]; then
        export FINCH_METAL_COMPILER="${FINCH_ROOT}/${B}/metal-compiler/MTLCompilerService.xpc/Contents/MacOS/MTLCompilerService"
        [[ -x "${FINCH_METAL_COMPILER}" ]] || bin=""
    fi
    finch_has "${name}" || bin=""
    if [[ ! -x "${bin}" || ( "${name}" == wkwebview-*test && -z "${WEBKIT}" ) ]]; then
        report "${name}" "not built"
        skip=$((skip + 1))
        continue
    fi
    if [[ "${name}" == coredata-test || "${name}" == coredata-xml-test || "${name}" == coredata-binary-test || "${name}" == coredata-sqlite-test || "${name}" == swiftdata-migration-test || "${name}" == filewrapper-rtfd-test ]]; then
        apple_store="${TMP}/${name}-apple.store"
        finch_store="${TMP}/${name}-finch.store"
        model="${B}/CoreDataTest.momd"
        "${bin}" write "${apple_store}" "${model}" > "${TMP}/apple" 2> "${TMP}/apple.err"
        apple_status=$?
        DYLD_FRAMEWORK_PATH="${FW}" DYLD_LIBRARY_PATH="${LIBS}" "${bin}" read "${apple_store}" "${model}" > "${TMP}/finch" 2> "${TMP}/finch.err"
        finch_status=$?
        if [[ "${apple_status}" -eq 0 && "${finch_status}" -eq 0 ]]; then
            DYLD_FRAMEWORK_PATH="${FW}" DYLD_LIBRARY_PATH="${LIBS}" "${bin}" write "${finch_store}" "${model}" > /dev/null 2> "${TMP}/finch-write.err"
            finch_write_status=$?
            if [[ "${finch_write_status}" -eq 0 ]]; then
                "${bin}" read "${finch_store}" "${model}" > "${TMP}/apple-read" 2> "${TMP}/apple-read.err"
                apple_read_status=$?
                if [[ "${apple_read_status}" -eq 0 ]] && ! diff <(tail -n +2 "${TMP}/finch") <(tail -n +2 "${TMP}/apple-read") > "${TMP}/cross-store.diff"; then
                    apple_read_status=1
                fi
            else
                apple_read_status=1
            fi
            if [[ "${finch_write_status}" -ne 0 || "${apple_read_status}" -ne 0 ]]; then
                printf 'cross-store check failed (Finch write %s, Apple read %s)\n' "${finch_write_status}" "${apple_read_status}" > "${TMP}/finch.err"
                cat "${TMP}/finch-write.err" "${TMP}/apple-read.err" >> "${TMP}/finch.err"
                if [[ -s "${TMP}/cross-store.diff" ]]; then cat "${TMP}/cross-store.diff" >> "${TMP}/finch.err"; fi
                finch_status=1
            fi
        fi
    else
        # shellcheck disable=SC2086
        if [[ "${name}" == cf-preferences-container-test ]]; then
            CFFIXED_USER_HOME="${FINCH_ROOT}/build/cf-pref-test-home" "${bin}" ${args} > "${TMP}/apple" 2> "${TMP}/apple.err"
            apple_status=$?
            CFFIXED_USER_HOME="${FINCH_ROOT}/build/cf-pref-test-home" DYLD_FRAMEWORK_PATH="${FW}" DYLD_LIBRARY_PATH="${LIBS}" \
                FINCH_FILTER_DIRS="build/root/System/Library/Filters" FINCH_FONT_DIRS="${R}/Fonts" "${bin}" ${args} > "${TMP}/finch" 2> "${TMP}/finch.err"
            finch_status=$?
        elif [[ "${name}" == quarantine-process-test ]]; then
            "${bin}" > "${TMP}/apple" 2> "${TMP}/apple.err"
            apple_status=$?
            "${bin}" "${FINCH_ROOT}/build/root/usr/lib/system/libquarantine.dylib" > "${TMP}/finch" 2> "${TMP}/finch.err"
            finch_status=$?
        elif [[ "${name}" == wkwebview-*test ]]; then
            "${bin}" ${args} > "${TMP}/apple" 2> "${TMP}/apple.err"
            apple_status=$?
            # (a profile Finch's libsandbox compiles is for Finch's kernel. WebKit's processes find Finch's fonts by
            # the last variable. They run in Finch's own theme, not Classic: pages look the same in both.)
            mkdir -p "${TMP}/weblib"
            cp -P "${TMP}/lib/"* "${TMP}/weblib/"
            rm "${TMP}/weblib/libsandbox.1.dylib"
            libs="${LIBS/${TMP}\/lib:/${TMP}/weblib:}"
            fw="${WEBKIT}:${WEBKIT}/WebKit.framework/Versions/A/Frameworks:${FW}"
            DYLD_FRAMEWORK_PATH="${fw}" DYLD_LIBRARY_PATH="${libs}" __XPC_DYLD_FRAMEWORK_PATH="${fw//build\/root/${FINCH_ROOT}/build/root}" \
                __XPC_DYLD_LIBRARY_PATH="${libs//build\/root/${FINCH_ROOT}/build/root}" __XPC_FINCH_FONT_DIRS="${FINCH_ROOT}/${R}/Fonts" FINCH_FONT_DIRS="${R}/Fonts" "${bin}" ${args} > "${TMP}/finch" 2> "${TMP}/finch.err"
            finch_status=$?
        else
            "${bin}" ${args} > "${TMP}/apple" 2> "${TMP}/apple.err"
            apple_status=$?
            DYLD_FRAMEWORK_PATH="${FW}" DYLD_LIBRARY_PATH="${LIBS}" FINCH_FILTER_DIRS="build/root/System/Library/Filters" FINCH_FONT_DIRS="${R}/Fonts" "${bin}" ${args} > "${TMP}/finch" 2> "${TMP}/finch.err"
            finch_status=$?
        fi
    fi
    if [[ "${name}" == constants-test ]]; then
        python3 tools/constants/record-results.py "${TMP}/apple" "${TMP}/finch"
    fi
    n=$(tail -n +2 "${TMP}/apple" | wc -l | tr -d ' ')
    tail -n +2 "${TMP}/apple" > "${TMP}/a"
    tail -n +2 "${TMP}/finch" > "${TMP}/f"
    masked "${name}" "${TMP}/a" > "${TMP}/a.masked"
    masked "${name}" "${TMP}/f" > "${TMP}/f.masked"
    if [[ "${name}" == videotoolbox-test ]]; then
        # H.264 is lossy: allow the average RGB channels to differ by up to 16 levels.
        python3 tools/video_comparison.py "${TMP}/a.masked" "${TMP}/f.masked"
        d=$?
        [[ "${d}" -eq 0 ]] && d=0 || d=1
    elif [[ "${name}" == coreml-models-test ]]; then
        # Results within the script's tolerances; the models known to differ are listed there.
        python3 tools/coreml_comparison.py "${TMP}/a.masked" "${TMP}/f.masked"
        d=$?
    elif [[ "${name}" == vision-test ]]; then
        # Rectangle and QR coordinates vary slightly between the two CPU paths;
        # every other Vision field must match exactly.
        python3 tools/vision_comparison.py "${TMP}/a.masked" "${TMP}/f.masked"
        d=$?
        [[ "${d}" -eq 0 ]] && d=0 || d=1
    else
        d=$(diff "${TMP}/a.masked" "${TMP}/f.masked" | grep -c '^[<>]')
    fi
    if [[ "${apple_status}" -ne 0 || "${finch_status}" -ne 0 ]]; then
        report "${name}" "FAILED (Apple exit ${apple_status}, Finch exit ${finch_status})"
        cat "${TMP}/apple.err" "${TMP}/finch.err" >&2
        count_fail
    elif [[ "${n}" -eq 0 ]]; then
        report "${name}" "no output from Apple's run"
        count_fail
    elif [[ "${d}" -eq 0 ]]; then
        report "${name}" "ok (${n} lines)"
        count_pass
        if [[ "${name}" == vision-test && "${excused}" != "pass" ]]; then
            mkdir -p build/compat-results
            cp userland/tests/vision-api-verified.json build/compat-results/Vision.json
        fi
    else
        report "${name}" "DIFFERS (${d} lines of ${n})"
        diff -u "${TMP}/a.masked" "${TMP}/f.masked" | head -80 | cut -c1-1000
        count_fail
    fi
done

for name in "${EXPECT[@]}"; do
    want "appkit-${name}-test" || continue
    bin="${B}/finch-appkit-${name}-test"
    expected="userland/tests/appkit-${name}-test.expected"
    if [[ ! -x "${bin}" || ! -f "${expected}" ]]; then
        report "appkit-${name}-test" "not built"
        skip=$((skip + 1))
        continue
    fi
    DYLD_FRAMEWORK_PATH="${FW}" DYLD_LIBRARY_PATH="${LIBS}" FINCH_FILTER_DIRS="build/root/System/Library/Filters" FINCH_FONT_DIRS="${R}/Fonts" "${bin}" "${SERVER}" > "${TMP}/finch" 2> "${TMP}/finch.err"
    finch_status=$?
    d=$(diff "${TMP}/finch" "${expected}" | grep -c '^[<>]')
    if [[ "${finch_status}" -ne 0 ]]; then
        report "appkit-${name}-test" "FAILED (exit ${finch_status})"
        cat "${TMP}/finch.err" >&2
        count_fail
    elif [[ "${d}" -eq 0 ]]; then
        report "appkit-${name}-test" "ok (expected)"
        count_pass
    else
        report "appkit-${name}-test" "DIFFERS from expected (${d} lines)"
        diff "${expected}" "${TMP}/finch" | head -40
        count_fail
    fi
done

# Once more with every allocation on pages of its own, which go when it's freed: Compute's
# subgraphs are freed in an order that few views have, and what was read afterwards seldom shows.
if want swiftui-containers-test; then
    if [[ ! -x "${B}/finch-swiftui-containers-test" ]]; then
        report "swiftui-containers-test (guarded)" "not built"
        skip=$((skip + 1))
    else
        DYLD_INSERT_LIBRARIES=/usr/lib/libgmalloc.dylib DYLD_FRAMEWORK_PATH="${FW}" DYLD_LIBRARY_PATH="${LIBS}" FINCH_FONT_DIRS="${R}/Fonts" \
            "${B}/finch-swiftui-containers-test" userland/tests/swiftui-containers.pixels > "${TMP}/finch" 2> "${TMP}/finch.err"
        finch_status=$?
        if [[ "${finch_status}" -eq 0 ]]; then
            report "swiftui-containers-test (guarded)" "ok (no freed memory read)"
            count_pass
        else
            report "swiftui-containers-test (guarded)" "FAILED (exit ${finch_status})"
            count_fail
        fi
    fi
fi

for entry in "${FINCH_ONLY[@]}"; do
    name="${entry%%|*}"
    args="${entry#*|}"
    want "${name}" || continue
    bin="${B}/finch-${name}"
    expected="userland/tests/${name}.expected"
    finch_has "${name}" || bin=""
    if [[ ! -x "${bin}" || ! -f "${expected}" ]]; then
        report "${name}" "not built"
        skip=$((skip + 1))
        continue
    fi
    if [[ "${name}" == fsevents-test ]]; then
        # (who made a change is only known from the kernel itself: that part runs in the VM)
        awk "/^-- /{own = /^-- one's own/} !own" "${expected}" > "${TMP}/fsevents.expected"
        expected="${TMP}/fsevents.expected"
    fi
    unset FINCH_METAL_COMPILER
    # (these compile shaders)
    [[ "${name}" == metal-* ]] && export FINCH_METAL_COMPILER="${FINCH_ROOT}/${B}/metal-compiler/MTLCompilerService.xpc/Contents/MacOS/MTLCompilerService"
    # shellcheck disable=SC2086
    DYLD_FRAMEWORK_PATH="${FW}" DYLD_LIBRARY_PATH="${LIBS}" FINCH_FONT_DIRS="${R}/Fonts" "${bin}" ${args} > "${TMP}/finch" 2> "${TMP}/finch.err"
    finch_status=$?
    if [[ "${finch_status}" -ne 0 ]]; then
        report "${name}" "FAILED (exit ${finch_status})"
        cat "${TMP}/finch.err" >&2
        tail -5 "${TMP}/finch"
        count_fail
    elif diff -q "${TMP}/finch" "${expected}" > /dev/null; then
        report "${name}" "ok (expected)"
        count_pass
    else
        report "${name}" "DIFFERS from expected"
        diff "${expected}" "${TMP}/finch" | head -40
        count_fail
    fi
done

if want contacts-store-test; then
    # (Finch-only: Apple's store asks the user for access)
    DYLD_FRAMEWORK_PATH="${FW}" "${B}/finch-contacts-test" store > "${TMP}/raw" 2> "${TMP}/finch.err"
    finch_status=$?
    tail -n +2 "${TMP}/raw" > "${TMP}/finch"
    if [[ "${finch_status}" -eq 0 ]] && diff -q "${TMP}/finch" userland/tests/contacts-store-test.expected > /dev/null; then
        report contacts-store-test "ok (expected)"
        count_pass
    else
        report contacts-store-test "DIFFERS from expected"
        count_fail
    fi
fi

if want metal-limits-test; then
    # (Finch-only: shaders that never end, and sources that end the compiler, are nothing to give to this Mac's GPU)
    finch_has metal-limits-test &&
        FINCH_METAL_COMPILER=org.finch.test.metalcompiler DYLD_FRAMEWORK_PATH="${FW}" "${B}/apps/MetalSource.app/Contents/MacOS/finch-metal-source-test" limits > "${TMP}/raw" 2> "${TMP}/finch.err"
    finch_status=$?
    tail -n +2 "${TMP}/raw" > "${TMP}/finch"
    if [[ "${finch_status}" -eq 0 ]] && diff -q "${TMP}/finch" userland/tests/metal-limits-test.expected > /dev/null; then
        report metal-limits-test "ok (expected)"
        count_pass
    else
        report metal-limits-test "DIFFERS from expected"
        diff "${TMP}/finch" userland/tests/metal-limits-test.expected | head -20
        count_fail
    fi
fi

if want metal-devices-test; then
    # (Finch-only: no GPU is driven yet, so there are no devices)
    finch_has metal-devices-test && DYLD_FRAMEWORK_PATH="${FW}" "${B}/finch-metal-test" devices > "${TMP}/raw" 2> "${TMP}/finch.err"
    finch_status=$?
    tail -n +2 "${TMP}/raw" > "${TMP}/finch"
    if [[ "${finch_status}" -eq 0 ]] && diff -q "${TMP}/finch" userland/tests/metal-devices-test.expected > /dev/null; then
        report metal-devices-test "ok (expected)"
        count_pass
    else
        report metal-devices-test "DIFFERS from expected"
        count_fail
    fi
fi

if want swiftui-desktop-test; then
    # (Finch-only: windows, menus and input. Of the panes' sizes as a divider is dragged, the last)
    DYLD_FRAMEWORK_PATH="${FW}" DYLD_LIBRARY_PATH="${LIBS}" FINCH_FONT_DIRS="${R}/Fonts" "${B}/finch-app-test" "${SERVER}" \
        "${B}/apps/Desktop.app/Contents/MacOS/Desktop" window:Search window:Main wait:2000 frames output click:200,15 wait:500 type:hi wait:300 \
        output key:48,9 wait:200 output drag:200,52,220,52 wait:300 output drag:40,155,40,208 wait:500 output \
        click:40,180 wait:200 key:51,127 wait:300 key:126,63232 wait:200 output cmd:1 wait:300 output \
        click:378,92 wait:600 windows key:36,13 wait:300 output window:Search click:150,15 wait:200 \
        click:180,50 wait:200 type:ab key:36,13 wait:300 output > "${TMP}/raw" 2> "${TMP}/finch.err"
    finch_status=$?
    awk '/ pane: /{ pane[$1] = $0; next } { for (side in pane) if (side == "left") print pane[side]; delete pane } !/^Received geometry/' \
        "${TMP}/raw" > "${TMP}/finch"
    if [[ "${finch_status}" -eq 0 ]] && diff -q "${TMP}/finch" userland/tests/swiftui-desktop-test.expected > /dev/null; then
        report swiftui-desktop-test "ok (expected)"
        count_pass
    else
        report swiftui-desktop-test "DIFFERS from expected"
        diff "${TMP}/finch" userland/tests/swiftui-desktop-test.expected | head -40
        count_fail
    fi
fi

if want swiftui-controls-app-test; then
    # (Finch-only: tabs in a sidebar and a bar, the editable views in them, and a button of each style)
    DYLD_FRAMEWORK_PATH="${FW}" DYLD_LIBRARY_PATH="${LIBS}" FINCH_FONT_DIRS="${R}/Fonts" "${B}/finch-app-test" "${SERVER}" \
        "${B}/apps/Controls.app/Contents/MacOS/Controls" window:Bar window:Side wait:3000 output click:33,262 wait:500 output \
        window:Bar click:200,12 wait:200 click:165,48 wait:500 click:100,48 wait:500 output click:206,129 wait:300 output click:150,174 wait:300 output click:130,212 wait:400 output \
        type:Z wait:200 output click:165,48 wait:500 click:12,78 wait:300 output type:X wait:300 output \
        click:222,48 wait:500 output click:21,82 wait:300 output click:200,106 wait:300 output drag:200,132,200,82 wait:500 output \
        click:200,106 wait:200 key:51,127 wait:300 output click:285,48 wait:300 output click:195,79 wait:300 output \
        click:177,79 wait:600 click:187,113 wait:300 output \
        window:Buttons click:80,43 wait:150 click:80,73 wait:150 click:80,103 wait:150 click:80,133 wait:150 click:80,163 wait:150 \
        click:80,193 wait:150 click:80,223 wait:150 click:80,253 wait:150 click:80,283 wait:300 output > "${TMP}/finch" 2> "${TMP}/finch.err"
    finch_status=$?
    if [[ "${finch_status}" -eq 0 ]] && diff -q "${TMP}/finch" userland/tests/swiftui-controls-app-test.expected > /dev/null; then
        report swiftui-controls-app-test "ok (expected)"
        count_pass
    else
        report swiftui-controls-app-test "DIFFERS from expected"
        diff "${TMP}/finch" userland/tests/swiftui-controls-app-test.expected | head -40
        count_fail
    fi
fi

if want swiftui-windows-app-test; then
    # (Finch-only: windows by their values, sheets and Escape, a drag's source, the edges a window
    # keeps, and what a scene keeps from one launch to the next, in a home of its own)
    mkdir -p "${TMP}/windows-home"
    windows_app() {
        CFFIXED_USER_HOME="${TMP}/windows-home" DYLD_FRAMEWORK_PATH="${FW}" DYLD_LIBRARY_PATH="${LIBS}" FINCH_FONT_DIRS="${R}/Fonts" \
            "${B}/finch-app-test" "${SERVER}" "${B}/apps/Windows.app/Contents/MacOS/Windows" "$@"
    }
    windows_app window:Main window:Tabs window:Drags window:Anchored window:Shrinking wait:1500 \
        click:125,92 wait:600 window:Anchored click:125,92 wait:600 frames output \
        window:Drags click:50,80 wait:300 drag:50,80,150,80 wait:900 output window:Tabs click:35,262 wait:800 output \
        window:Main click:100,167 wait:600 click:100,197 wait:800 output key:53,27 wait:800 output \
        click:100,227 wait:900 output key:53,27 wait:800 output > "${TMP}/raw" 2> "${TMP}/finch.err" &&
    windows_app window:Main window:Tabs wait:1500 output \
        window:Main click:100,47 "window:Number 1" wait:500 output window:Main click:100,47 wait:600 output windows \
        window:Main click:100,77 "window:Number 2" wait:500 click:110,62 "window:Number 12" wait:400 output \
        window:Main click:100,107 "window:Words*" wait:400 output window:Main click:100,137 "window:Number none" wait:400 output \
        window:Main click:100,167 wait:700 windows output >> "${TMP}/raw" 2>> "${TMP}/finch.err"
    finch_status=$?
    grep -v '^finch-windowserver' "${TMP}/raw" > "${TMP}/finch"
    if [[ "${finch_status}" -eq 0 ]] && diff -q "${TMP}/finch" userland/tests/swiftui-windows-app-test.expected > /dev/null; then
        report swiftui-windows-app-test "ok (expected)"
        count_pass
    else
        report swiftui-windows-app-test "DIFFERS from expected"
        diff "${TMP}/finch" userland/tests/swiftui-windows-app-test.expected | head -40
        count_fail
    fi
fi

if want swiftui-gestures-test; then
    # (the expected output is Apple's; its windows need no server to be key)
    FINCH_APP_ARGS=--key DYLD_FRAMEWORK_PATH="${FW}" DYLD_LIBRARY_PATH="${LIBS}" FINCH_FONT_DIRS="${R}/Fonts" \
        "${B}/finch-app-test" "${SERVER}" "${B}/finch-swiftui-gestures-test" wait:12000 output > "${TMP}/finch" 2> "${TMP}/finch.err"
    finch_status=$?
    if [[ "${finch_status}" -eq 0 ]] && diff -q "${TMP}/finch" userland/tests/swiftui-gestures-test.expected > /dev/null; then
        report swiftui-gestures-test "ok (expected)"
        count_pass
    else
        report swiftui-gestures-test "DIFFERS from expected"
        diff "${TMP}/finch" userland/tests/swiftui-gestures-test.expected | head -40
        count_fail
    fi
fi

if want swiftui-document-app-test; then
    # (Finch-only: files opened in document groups, edited, undone, saved, and new documents)
    mkdir -p "${TMP}/documents"
    printf hello > "${TMP}/documents/first.txt"
    printf 7 > "${TMP}/documents/tally.json"
    # (a home of its own: recent documents are kept in the app's preferences)
    CFFIXED_USER_HOME="${TMP}/documents" FINCH_APP_ARGS="${TMP}/documents/tally.json ${TMP}/documents/first.txt" \
        DYLD_FRAMEWORK_PATH="${FW}" DYLD_LIBRARY_PATH="${LIBS}" FINCH_FONT_DIRS="${R}/Fonts" "${B}/finch-app-test" "${SERVER}" \
        "${B}/apps/Notes.app/Contents/MacOS/Notes" window:first.txt wait:3000 output click:150,52 wait:500 click:150,92 wait:500 output \
        click:150,92 wait:500 output click:150,172 wait:500 output click:150,212 wait:500 output cmd:s wait:800 output \
        cmd:z wait:7000 output click:150,132 wait:1500 windows output cmd:n wait:1500 windows output cmd:w wait:900 windows \
        > "${TMP}/finch" 2> "${TMP}/finch.err"
    finch_status=$?
    printf 'first.txt is %s\n' "$(cat "${TMP}/documents/first.txt")" >> "${TMP}/finch"
    if [[ "${finch_status}" -eq 0 ]] && diff -q "${TMP}/finch" userland/tests/swiftui-document-app-test.expected > /dev/null; then
        report swiftui-document-app-test "ok (expected)"
        count_pass
    else
        report swiftui-document-app-test "DIFFERS from expected"
        diff "${TMP}/finch" userland/tests/swiftui-document-app-test.expected | head -40
        count_fail
    fi
fi

if want swiftdata-document-app-test; then
    # (Finch-only: documents that are SwiftData's stores, and a scene's container)
    mkdir -p "${TMP}/cards"
    cards() { DYLD_FRAMEWORK_PATH="${FW}" DYLD_LIBRARY_PATH="${LIBS}" "${B}/apps/Cards.app/Contents/MacOS/Cards" "$@"; }
    cards --make "${TMP}/cards/first.rtfd" one two 2> /dev/null
    CFFIXED_USER_HOME="${TMP}/cards" FINCH_APP_ARGS="${TMP}/cards/first.rtfd" \
        DYLD_FRAMEWORK_PATH="${FW}" DYLD_LIBRARY_PATH="${LIBS}" FINCH_FONT_DIRS="${R}/Fonts" "${B}/finch-app-test" "${SERVER}" \
        "${B}/apps/Cards.app/Contents/MacOS/Cards" window:first.rtfd wait:3000 output click:150,92 wait:500 output click:150,132 wait:500 output \
        click:150,172 wait:500 output cmd:s wait:800 output click:150,92 wait:500 click:150,172 wait:500 output \
        click:150,212 wait:1500 windows output click:150,92 wait:500 output click:150,172 wait:500 output cmd:w wait:900 windows \
        click:150,252 wait:1500 windows output > "${TMP}/finch" 2> "${TMP}/finch.err"
    finch_status=$?
    { printf 'first.rtfd has '; cards --list "${TMP}/cards/first.rtfd" 2> /dev/null; } >> "${TMP}/finch"
    if [[ "${finch_status}" -eq 0 ]] && diff -q "${TMP}/finch" userland/tests/swiftdata-document-app-test.expected > /dev/null; then
        report swiftdata-document-app-test "ok (expected)"
        count_pass
    else
        report swiftdata-document-app-test "DIFFERS from expected"
        diff "${TMP}/finch" userland/tests/swiftdata-document-app-test.expected | head -40
        count_fail
    fi
fi

if want swiftui-tables-app-test; then
    # (Finch-only: a table's rows disclosed, selected, hovered, dragged and with a menu)
    DYLD_FRAMEWORK_PATH="${FW}" DYLD_LIBRARY_PATH="${LIBS}" FINCH_FONT_DIRS="${R}/Fonts" "${B}/finch-app-test" "${SERVER}" \
        "${B}/apps/Tables.app/Contents/MacOS/Tables" window:Tables wait:3000 output click:21,79 wait:500 click:33,103 wait:500 output \
        click:100,149 wait:300 output click:100,175 wait:300 output drag:60,245,60,300 wait:700 output \
        rclick:60,269 wait:600 click:100,283 wait:500 output click:380,219 wait:500 output click:380,219 wait:500 output \
        > "${TMP}/finch" 2> "${TMP}/finch.err"
    finch_status=$?
    if [[ "${finch_status}" -eq 0 ]] && diff -q "${TMP}/finch" userland/tests/swiftui-tables-app-test.expected > /dev/null; then
        report swiftui-tables-app-test "ok (expected)"
        count_pass
    else
        report swiftui-tables-app-test "DIFFERS from expected"
        diff "${TMP}/finch" userland/tests/swiftui-tables-app-test.expected | head -40
        count_fail
    fi
fi

if want hello-test; then
    DYLD_FRAMEWORK_PATH="${FW}" DYLD_LIBRARY_PATH="${LIBS}" FINCH_FONT_DIRS="${R}/Fonts" "${B}/finch-app-test" "${SERVER}" \
        "${B}/apps/Hello.app/Contents/MacOS/Hello" "window:Hello, Finch" wait:1500 windows output sample:5,40,content \
        sample:180,16,titlebar click:222,68 type:Finch click:111,99 click:298,132 output move:111,190 wait:200 sample:298,132,button cmd:q \
        output > "${TMP}/finch" 2> "${TMP}/finch.err"
    finch_status=$?
    if [[ "${finch_status}" -eq 0 ]] && diff -q "${TMP}/finch" userland/tests/hello-test.expected > /dev/null; then
        report hello-test "ok (expected)"
        count_pass
    else
        report hello-test "DIFFERS from expected"
        count_fail
    fi
fi

echo "${pass} passed, ${fail} failed, ${known} known failures, ${skip} not built"
[[ "${fail}" -eq 0 && ( $# -eq 0 || "${skip}" -eq 0 ) ]]
