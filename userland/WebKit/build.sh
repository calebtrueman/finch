#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# WebKit.framework, from the same source as JavaScriptCore (docs/design/WEBKIT.md): WebCore, WebKitLegacy (WebView, in
# the app's own process), and WKWebView with its processes.
#
#   userland/JavaScriptCore/build.sh       # first: its products and headers are used
#   userland/WebKit/build.sh               # everything
#     -> build/root/System/Library/Frameworks/WebKit.framework
#   userland/WebKit/build.sh legacy        # only WebCore and WebKitLegacy, installed as the framework's Frameworks
#   userland/WebKit/build.sh WebKit        # after that: WKWebView and its processes; installs nothing
#     -> build/obj/WebKit/sym/Production/WebKit.framework
#   userland/WebKit/build.sh install       # puts those into the framework
#
# WebGL, WebGPU and WebRTC are off, which leaves out ANGLE and libwebrtc, and so are
# material backgrounds, which use SwiftUI calls that only Apple's SDK has. The patches in
# patches/ are for that and for Xcode's public SDK. They go on a separate work tree, so
# JavaScriptCore's source stays as Apple published it. WebCore takes about 30 minutes with
# four compilers on a free M4 and three times that on a busy one, WebKit about 35, and they
# need about 3 GB. The objects are removed at the end (KEEP_OBJECTS=1 keeps them).
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="${FINCH_ROOT}/userland/WebKit"
if [[ $# -eq 0 ]]; then
    "${HERE}/build.sh" legacy
    "${HERE}/build.sh" WebKit
    exec "${HERE}/build.sh" install
fi
REPO="${FINCH_ROOT}/build/src/WebKit"
SRC="${FINCH_ROOT}/build/obj/WebKit/src"
OBJ="${FINCH_ROOT}/build/obj/WebKit"
PRODUCTS="${OBJ}/sym/Production"
INCLUDE="${PRODUCTS}/usr/local/include"
LOGS="${FINCH_ROOT}/build/logs"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
[[ -d "${PRODUCTS}/JavaScriptCore.framework/PrivateHeaders" ]] ||
    { echo "run userland/JavaScriptCore/build.sh first" >&2; exit 1; }

if [[ ! -d "${SRC}" ]]; then
    git -C "${REPO}" worktree prune
    git -C "${REPO}" worktree add -q --detach --no-checkout "${SRC}" HEAD
    git -C "${SRC}" sparse-checkout set --no-cone '/*' '!/*/' /Configurations/ '/Source/*' '!/Source/*/' \
        /Source/WTF/Scripts/ /Source/WebCore/ /Source/WebKit/ /Source/WebKitLegacy/ /Source/WebGPU/WebGPU/ /WebKitLibraries/ \
        /Source/ThirdParty/libwebrtc/Source/webrtc/webkit_sdk/ \
        /Source/ThirdParty/libwebrtc/Source/third_party/libwebm/ \
        /Source/ThirdParty/libwebrtc/Source/third_party/opus/src/include/
    git -C "${SRC}" checkout -q
fi
# The patches, again when they aren't the ones that are in the tree.
APPLIED="${OBJ}/patches.applied"
if ! cat "${HERE}"/patches/*.patch | cmp -s - "${APPLIED}"; then
    rm -f "${APPLIED}"
    git -C "${SRC}" checkout -q -- .
    git -C "${SRC}" apply "${HERE}"/patches/*.patch
    cat "${HERE}"/patches/*.patch > "${APPLIED}"
fi

# WebKit's repository has a header, missing from Apple's release of it, that lets code see
# the public SDK's declarations marked unavailable on macOS. The SDK's Availability.h includes
# it when it is there. BSD-2-Clause; at the commit the same tag names in that repository.
ADDITIONS="${OBJ}/additions.sdk"
HEADER="${ADDITIONS}/usr/local/include/AvailabilityProhibitedInternal.h"
UPSTREAM=https://raw.githubusercontent.com/WebKit/WebKit/f1c8d9a5a1c38aa3badcf7b8ffb6b19e88b50001/WebKitLibraries/SDKs/macosx26.0-additions.sdk
if [[ ! -f "${HEADER}" ]]; then
    mkdir -p "$(dirname "${HEADER}")"
    curl -fsSL -o "${ADDITIONS}/SDKSettings.plist" "${UPSTREAM}/SDKSettings.plist"
    curl -fsSL -o "${HEADER}.part" "${UPSTREAM}/usr/local/include/AvailabilityProhibitedInternal.h"
    echo "705a2ab8044486d9c7b4807e6cb0d38b112edba90d4aeb583bb12f96a0ac15e5  ${HEADER}.part" | shasum -a 256 -c - > /dev/null
    mv "${HEADER}.part" "${HEADER}"
fi

# Headers where the projects that aren't built would have put them.
WEBRTC="${SRC}/Source/ThirdParty/libwebrtc/Source"
mkdir -p "${INCLUDE}"/{webrtc,webm/webm,WebGPU,WebKitAdditions/WebCore,WebKitAdditions/WebKit} "${PRODUCTS}/DerivedSources/WebKit"
ln -sfn "${WEBRTC}/webrtc/webkit_sdk" "${INCLUDE}/webrtc/webkit_sdk"
ln -sfn "${WEBRTC}/third_party/opus/src/include" "${INCLUDE}/libwebrtc"
ln -sf "${WEBRTC}"/third_party/libwebm/webm_parser/include/webm/*.h "${INCLUDE}/webm/webm/"
ln -sfn "${WEBRTC}/third_party/libwebm/common" "${INCLUDE}/webm/webm/common"
ln -sf "${SRC}"/Source/WebGPU/WebGPU/{WebGPU,WebGPUExt,DDModelTypes}.h "${INCLUDE}/WebGPU/"
# Apple's internal additions: empty lists, and an iOS-only source file.
touch "${INCLUDE}"/WebKitAdditions/{WebCore,WebKit}/DerivedSources-{in,out}put.xcfilelist \
    "${INCLUDE}"/WebKitAdditions/WebKit/AdditionalResources-{in,out}put.xcfilelist \
    "${PRODUCTS}/DerivedSources/WebKit/UIWindowScene+Extras.swift"

DEFINITIONS="WEBRTC_WEBKIT_BUILD=1 ENABLE_WEB_RTC=0 ENABLE_WEBGL=0 ENABLE_WEBGPU=0 HAVE_MATERIAL_HOSTING=0"
SETTINGS=(
    SDKROOT=macosx ARCHS=arm64e ONLY_ACTIVE_ARCH=NO MACOSX_DEPLOYMENT_TARGET=26.4
    USE_INTERNAL_SDK=NO ADDITIONAL_SDKS="${ADDITIONS}"
    WK_GCC_PREPROCESSOR_DEFINITIONS_NO="${DEFINITIONS}"
    OVERRIDE_ENABLE_MODULE_VERIFIER=NO ENABLE_WK_LIBRARY_MODULE_VERIFIER= OVERRIDE_SUPPORTS_TEXT_BASED_API=NO
    # Unset, the projects search the build Mac's own private frameworks.
    WK_PRIVATE_SDK_DIR="${SDK}"
    # Production looks in the internal SDK for what the earlier projects made.
    WTF_BUILD_SCRIPTS_DIR="${INCLUDE}/wtf/Scripts" WK_WEBKITADDITIONS_HEADERS_FOLDER_PATH="${INCLUDE}/WebKitAdditions"
    JAVASCRIPTCORE_PRIVATE_HEADERS_DIR="${PRODUCTS}/JavaScriptCore.framework/PrivateHeaders"
    WEBCORE_PRIVATE_HEADERS_DIR="${PRODUCTS}/WebCore.framework/PrivateHeaders"
    WEBKITLEGACY_PRIVATE_HEADERS_DIR="${PRODUCTS}/WebKitLegacy.framework/PrivateHeaders"
    WEBCORE_TEST_SUPPORT_DIR="${INCLUDE}/WebCoreTestSupport" LIBWEBRTC_HEADER_SEARCH_PATHS="${WEBRTC}"
    JSC_SEC_LD_FLAGS= COMPILATION_CACHE_ENABLE_CACHING=NO COMPILER_INDEX_STORE_ENABLE=NO
    # It takes no symbol from URLFormatting, which Finch doesn't have.
    WK_HAVE_URL_FORMATTING=NO
    WK_LTO_MODE=none GCC_GENERATE_DEBUGGING_SYMBOLS=NO DEBUG_INFORMATION_FORMAT=dwarf
)
# WebKit's own, on top: what needs a system service, a look or a file format's extras that Finch doesn't have. (Those
# WebCore's headers read must be the same for both, so they are above.)
WEBKIT_OFF="HAVE_WEB_TRANSPORT=0 HAVE_NETWORK_RESOLUTION_FAILURE_REPORT=0 HAVE_NWSETTINGS_UNIFIED_HTTP=0 \
HAVE_LOCKDOWN_MODE_PDF_ADDITIONS=0 HAVE_COREGRAPHICS_WITH_PDF_AREA_OF_INTEREST_SUPPORT=0 \
HAVE_LOSSLESS_COMPRESSED_IOSURFACE_CG_SUPPORT=0 HAVE_NSVIEW_CORNER_CONFIGURATION=0 HAVE_LIQUID_GLASS=0 \
ENABLE_CONTENT_INSET_BACKGROUND_FILL=0 HAVE_FULL_FEATURED_USER_NOTIFICATIONS=0 \
ENABLE_DNS_SERVER_FOR_TESTING_IN_NETWORKING_PROCESS=0"
INSTALL=0
if [[ "${1:-}" == install ]]; then
    UMBRELLA="${FINCH_ROOT}/build/root/System/Library/Frameworks/WebKit.framework"
    NOTICES="${FINCH_ROOT}/build/root/usr/share/finch/licenses/WebKit"
    built="${PRODUCTS}/WebKit.framework/Versions/A" to="${UMBRELLA}/Versions/A"
    [[ -d "${to}/Frameworks/WebCore.framework" && -f "${built}/WebKit" ]] ||
        { echo "run userland/WebKit/build.sh, then userland/WebKit/build.sh WebKit first" >&2; exit 1; }
    echo "==> installing WebKit and its processes"
    rm -rf "${to:?}"/{WebKit,Resources,XPCServices}
    mkdir "${to}/XPCServices"
    cp "${built}/WebKit" "${to}/WebKit"
    cp -R "${built}/Resources" "${to}/Resources"
    rm "${to}/Resources/com.apple.WebKit.webpushd.mac.sb"
    strip -x "${to}/WebKit" 2>/dev/null
    # Pages' process may write code. Each may hand another an endpoint, which WebKit checks for by this name.
    for service in WebContent WebContent.CaptivePortal WebContent.Development WebContent.EnhancedSecurity Networking GPU; do
        rights="${OBJ}/${service}.entitlements"
        rm -f "${rights}"
        /usr/libexec/PlistBuddy -c "Add :com.apple.private.webkit.use-xpc-endpoint bool YES" "${rights}" > /dev/null
        case "${service}" in
        WebContent | WebContent.Development) /usr/libexec/PlistBuddy -c "Add :com.apple.security.cs.allow-jit bool YES" "${rights}" ;;
        esac
        cp -R "${PRODUCTS}/com.apple.WebKit.${service}.xpc" "${to}/XPCServices/"
        rm -rf "${to}/XPCServices/com.apple.WebKit.${service}.xpc/Contents/_CodeSignature"
        codesign -f -s - --entitlements "${rights}" "${to}/XPCServices/com.apple.WebKit.${service}.xpc" 2>/dev/null
    done
    for part in WebKit Resources XPCServices; do
        ln -sfn "Versions/Current/${part}" "${UMBRELLA}/${part}"
    done
    codesign -f -s - -i com.apple.WebKit "${to}/WebKit" 2>/dev/null
    (cd "${SRC}/Source" && find WebKit \( -name '*.h' -o -name '*.c' -o -name '*.cpp' -o -name '*.m' -o -name '*.mm' -o -name '*.swift' \
        -o -name '*.js' -o -name '*.css' -o -name '*.sb.in' -o -name '*.messages.in' \) \
        -not -path '*/glib/*' -not -path '*/gtk/*' -not -path '*/win/*' -not -path '*/wpe/*' -not -path '*/ios/*' -print0 | sort -z |
        xargs -0 -n 20000 python3 "${FINCH_ROOT}/tools/collect-notices.py" "WebKit" "${NOTICES}/NOTICES-WebKit.txt") | cut -c1-160
    [[ "${KEEP_OBJECTS:-0}" == 1 ]] || rm -rf "${OBJ:?}/obj"
    echo "==> installed ${to#"${FINCH_ROOT}/"}/WebKit"
    exit 0
fi
[[ "$1" != legacy ]] || { INSTALL=1; set -- WebCore WebKitLegacy; }
for project in "$@"; do
    echo "==> building ${project}"
    MORE=()
    [[ "${project}" != WebKit ]] || MORE=("WK_GCC_PREPROCESSOR_DEFINITIONS_NO=${DEFINITIONS} ${WEBKIT_OFF}" VALID_ARCHS=arm64e
        # Linked, and nothing used: push, passwords and process management are system services' own.
        WK_APPLE_PUSH_SERVICE_LDFLAGS= WK_APPSERVERSUPPORT_LDFLAGS= WK_AUTHKIT_LDFLAGS= WK_RUNNINGBOARD_SERVICES_LDFLAGS=)
    TARGETS=(-target "${project}")
    # WebKit's processes: one for pages (and its variants), one for the network, one that draws and plays.
    [[ "${project}" != WebKit ]] || TARGETS+=(-target WebContent -target WebContent.CaptivePortal -target WebContent.Development
        -target WebContent.EnhancedSecurity -target Networking -target GPU -target "Sandbox Profiles")
    xcodebuild -project "${SRC}/Source/${project}/${project}.xcodeproj" "${TARGETS[@]}" -configuration Production \
        -jobs "${FINCH_BUILD_JOBS:-4}" SYMROOT="${OBJ}/sym" OBJROOT="${OBJ}/obj" "${SETTINGS[@]}" ${MORE[@]+"${MORE[@]}"} \
        -IDEBuildingContinueBuildingAfterErrors=YES > "${LOGS}/WebKit-${project}.log" 2>&1 || {
        { grep -E '(^|[^_A-Z])error: |^ld: ' "${LOGS}/WebKit-${project}.log" || true; } | sort -u | head -40 >&2
        sed -n '/^The following build commands failed/,$p' "${LOGS}/WebKit-${project}.log" | head -20 >&2
        echo "${project} failed: see build/logs/WebKit-${project}.log" >&2
        exit 1
    }
done
[[ "${INSTALL}" == 1 ]] || exit 0

ROOT="${FINCH_ROOT}/build/root"
UMBRELLA="${ROOT}/System/Library/Frameworks/WebKit.framework"
NOTICES="${ROOT}/usr/share/finch/licenses/WebKit"
echo "==> installing WebCore and WebKitLegacy"
rm -rf "${UMBRELLA:?}"
mkdir -p "${UMBRELLA}/Versions/A/Frameworks" "${NOTICES}"
ln -s A "${UMBRELLA}/Versions/Current"
ln -s Versions/Current/Frameworks "${UMBRELLA}/Frameworks"
for name in WebCore WebKitLegacy; do
    built="${PRODUCTS}/${name}.framework/Versions/A" fw="${UMBRELLA}/Versions/A/Frameworks/${name}.framework"
    mkdir -p "${fw}/Versions/A"
    cp "${built}/${name}" "${fw}/Versions/A/${name}"
    cp -R "${built}/Resources" "${fw}/Versions/A/Resources"
    strip -x "${fw}/Versions/A/${name}" 2>/dev/null
    ln -s A "${fw}/Versions/Current"
    ln -s "Versions/Current/${name}" Versions/Current/Resources "${fw}/"
    codesign -f -s - -i "com.apple.${name}" "${fw}/Versions/A/${name}" 2>/dev/null
done
# Every notice in the sources built, beside JavaScriptCore's and the LGPL's text.
cp "${SRC}/Source/WebCore/LICENSE-APPLE" "${SRC}/Source/WebCore/LICENSE-LGPL-2" "${SRC}/Source/WebCore/LICENSE-LGPL-2.1" "${NOTICES}/"
cp "${SRC}/Source/WebKitLegacy/LICENSE" "${NOTICES}/LICENSE-WebKitLegacy"
cp "${WEBRTC}/third_party/libwebm/LICENSE.TXT" "${NOTICES}/LICENSE-libwebm.txt"
(cd "${SRC}/Source" && find WebCore WebKitLegacy ThirdParty/libwebrtc/Source/third_party/libwebm ThirdParty/libwebrtc/Source/third_party/opus \
    \( -name '*.h' -o -name '*.c' -o -name '*.cpp' -o -name '*.m' -o -name '*.mm' -o -name '*.js' -o -name '*.css' -o -name '*.idl' \) \
    -not -path '*/glib/*' -not -path '*/gtk/*' -not -path '*/win/*' -not -path '*/wpe/*' -print0 | sort -z |
    xargs -0 -n 20000 python3 "${FINCH_ROOT}/tools/collect-notices.py" "WebKit (WebCore, WebKitLegacy)" "${NOTICES}/NOTICES-WebCore.txt") | cut -c1-160
[[ "${KEEP_OBJECTS:-0}" == 1 ]] || rm -rf "${OBJ:?}/obj/WebCore.build" "${OBJ:?}/obj/WebKitLegacy.build"
echo "==> installed ${UMBRELLA#"${FINCH_ROOT}/"}/Versions/A/Frameworks/{WebCore,WebKitLegacy}.framework"
