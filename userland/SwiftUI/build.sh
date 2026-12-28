#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# SwiftUI.framework and SwiftUICore.framework, from OpenSwiftUI (MIT) with its open
# dependencies (OpenAttributeGraph and the rest, MIT), with modules renamed to Apple's
# (adapt.py) and every Apple private framework switched off. docs/design/SWIFTUI.md.
#   userland/SwiftUI/build.sh
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="${FINCH_ROOT}/userland/SwiftUI"
SRC="${FINCH_ROOT}/build/src/OpenSwiftUI"
COMMIT=aefa4e6edc9c37a992a0cf9c6cf317fb670ed305
PKG="${FINCH_ROOT}/build/obj/SwiftUI-pkg"
log() { echo "==> $*"; }

if [[ "$(git -C "${SRC}" rev-parse HEAD 2>/dev/null || true)" != "${COMMIT}" ]]; then
    log "fetching OpenSwiftUI ${COMMIT}"
    rm -rf "${SRC}"
    git clone -q https://github.com/OpenSwiftUIProject/OpenSwiftUI.git "${SRC}"
    git -C "${SRC}" -c advice.detachedHead=false checkout -q "${COMMIT}"
fi
mkdir -p "${PKG}"
rsync -a --delete --exclude .build --exclude .git "${SRC}/" "${PKG}/src/"
python3 "${HERE}/adapt.py" "${PKG}/src"
# Shading's value storage is part of Finch's GraphicsContext.color implementation.
for p in "${HERE}"/patches/OpenSwiftUI*.patch; do
    patch -p1 -i "${p}" -d "${PKG}/src"
done
log "building (SwiftPM)"
cd "${PKG}/src"
# every switch is read as OPENSWIFTUI_<name>, by OpenSwiftUI and its dependencies alike
export OPENSWIFTUI_OPENATTRIBUTESHIMS_ATTRIBUTEGRAPH=0 OPENSWIFTUI_OPENATTRIBUTESHIMS_COMPUTE=1 OPENSWIFTUI_RENDERBOX=0 OPENSWIFTUI_LINK_COREUI=0 \
    OPENSWIFTUI_LINK_CORESVG=0 OPENSWIFTUI_LINK_SFSYMBOLS=0 OPENSWIFTUI_LINK_FEATUREFLAGS=0 \
    OPENSWIFTUI_LINK_BACKLIGHTSERVICES=0 OPENSWIFTUI_LINK_GESTURES=0 OPENSWIFTUI_SYMBOL_LOCATOR=0 \
    OPENSWIFTUI_ENABLE_PRIVATE_IMPORTS=0 OPENSWIFTUI_LIBRARY_EVOLUTION=1
swift package resolve --scratch-path "${PKG}/build"
# OpenAttributeGraph's debug client talks to a debug server over Network.framework, which
# Finch doesn't have; nothing in SwiftUI uses it, so it's left out.
DEBUG_CLIENT="${PKG}/build/checkouts/OpenAttributeGraph/Sources/OpenAttributeGraphShims/DebugClient.swift"
sed -i '' 's/^#if canImport(Darwin)$/#if canImport(Darwin) \&\& FINCH_DEBUG_CLIENT/' "${DEBUG_CLIENT}"
# Finch's patches to the dependencies SwiftPM checked out (read-only), applied once each:
# userland/SwiftUI/patches/<checkout>/*.patch
for dir in "${HERE}"/patches/*/; do
    checkout="${PKG}/build/checkouts/$(basename "${dir}")"
    for p in "${dir}"*.patch; do
        chmod -R u+w "${checkout}/Sources"
        git -C "${checkout}" apply -R --check "${p}" 2>/dev/null && continue
        # not applied, or an earlier version of it is: start from the checkout as it came
        git -C "${checkout}" apply --check "${p}" 2>/dev/null || { git -C "${checkout}" checkout -q -- Sources; git -C "${checkout}" clean -qfd Sources; }
        git -C "${checkout}" apply "${p}"
    done
done
# Compute reads Swift metadata through its own copy of the runtime's headers (release/6.3);
# they get the arm64e pointer signing Finch's Swift runtime is built with
# (userland/swift/patches/0001), or Compute would read signed pointers as plain ones.
HEADERS="${PKG}/build/checkouts/Compute/Submodules/swift-runtime-headers"
SWIFT_PATCH="${FINCH_ROOT}/userland/swift/patches/0001-arm64e-runtime-metadata.patch"
chmod -R u+w "${HEADERS}"
if ! git -C "${HEADERS}" apply -R --check --include='include/*' "${SWIFT_PATCH}" 2>/dev/null; then
    git -C "${HEADERS}" checkout -q -- include   # an earlier version of the patch
    git -C "${HEADERS}" apply --include='include/*' "${SWIFT_PATCH}"
fi
# Observation is the real one, as Apple's SwiftUI uses (apps' @Observable types conform to its
# Observable): Finch's build of it, whose module has the SPI SwiftUI uses (the SDK's doesn't)
OBSERVATION="${FINCH_ROOT}/build/obj/swift-supplemental/Observation"
[[ -d "${OBSERVATION}/Observation.swiftmodule" ]] || { echo "build Finch's Swift runtime first (userland/swift)" >&2; exit 1; }
swift build -c release --jobs "${FINCH_BUILD_JOBS:-4}" --triple arm64e-apple-macosx26.0 --scratch-path "${PKG}/build" --target SwiftUI \
    -Xswiftc -I -Xswiftc "${OBSERVATION}"
# Compute's C++ helpers, which SwiftPM builds only as their own targets
for t in Platform Utilities; do
    swift build -c release --jobs "${FINCH_BUILD_JOBS:-4}" --triple arm64e-apple-macosx26.0 --scratch-path "${PKG}/build" --target "${t}" \
        -Xswiftc -I -Xswiftc "${OBSERVATION}"
done
log "built"

# Link the frameworks: SwiftUICore with its open dependencies inside it, and SwiftUI, which
# re-exports SwiftUICore as Apple's does (apps link SwiftUI alone).
OBJS="${PKG}/build/arm64e-apple-macosx/release"
ROOT="${FINCH_ROOT}/build/root"
SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
FWS="${ROOT}/System/Library/Frameworks"
# a target's objects; a Swift target's only for the sources it has now (its output file map),
# not those of sources since removed (upstream files Finch's replace)
objs() {
    for m in "$@"; do
        local dir="${OBJS}/${m}.build"
        [[ -d "${dir}" ]] || { echo "missing ${m}" >&2; exit 1; }
        python3 - "${dir}" <<'PY'
import json, os, sys
d = sys.argv[1]
current = set()
if os.path.exists(os.path.join(d, 'output-file-map.json')):
    current = {e.get('object') for e in json.load(open(os.path.join(d, 'output-file-map.json'))).values()}
for root, _, files in os.walk(d):
    for f in files:
        path = os.path.join(root, f)
        if f.endswith('.o') and (not f.endswith('.swift.o') or path in current):
            print(path)
PY
    done
}
link() {   # link NAME VERSION objects... -- extra flags
    local name="$1" version="$2"; shift 2
    local fw="${FWS}/${name}.framework" files=() flags=()
    while [[ $# -gt 0 && "$1" != "--" ]]; do files+=("$1"); shift; done
    [[ $# -gt 0 ]] && shift && flags=("$@")
    mkdir -p "${fw}/Versions/A"
    xcrun clang++ -arch arm64e -mmacosx-version-min=26.0 -isysroot "${SDKROOT}" -dynamiclib \
        -install_name "/System/Library/Frameworks/${name}.framework/Versions/A/${name}" \
        -current_version "${version}" -compatibility_version 1 "${files[@]}" -o "${fw}/Versions/A/${name}" \
        -L"${SDKROOT}/usr/lib/swift" -F"${FWS}" -F"${ROOT}/System/Library/PrivateFrameworks" -Wl,-dead_strip_dylibs ${flags[@]+"${flags[@]}"}
    ln -sfn A "${fw}/Versions/Current"
    ln -sfn "Versions/Current/${name}" "${fw}/${name}"
    "${FINCH_ROOT}/tools/mkframeworkplist.sh" "${fw}" A "${name}" "com.apple.${name}" "${name}" 7.4.26 7.4.26 English
    codesign -f -s - -i "com.apple.${name}" "${fw}/Versions/A/${name}" 2>/dev/null
    log "installed ${fw#"${FINCH_ROOT}/"}"
}
log "linking"
xcrun clang -arch arm64e -mmacosx-version-min=26.0 -isysroot "${SDKROOT}" -O2 -fdollars-in-identifiers \
    -c "${HERE}/stubs.c" -o "${PKG}/stubs.o"
xcrun clang++ -arch arm64e -mmacosx-version-min=26.0 -isysroot "${SDKROOT}" -O2 -std=c++17 \
    -c "${HERE}/demangle.cpp" -o "${PKG}/demangle.o"
core=(); while IFS= read -r o; do core+=("$o"); done < <(objs SwiftUICore COpenSwiftUI OpenSwiftUI_SPI Compute ComputeCxx ComputeCxxSwiftSupport Platform Utilities \
    OpenAttributeGraphShims OpenCoreGraphicsShims OpenQuartzCoreShims \
    OpenRenderBox OpenRenderBoxCxx OpenRenderBoxShims OpenRenderBoxShimsCxx)
# SwiftUICore names two of SwiftUI's protocols (Scene, Commands), and SwiftUI links SwiftUICore:
# it's linked once with those left open, and again below with an upward link to SwiftUI, so
# that loading either alone brings the other.
link_core() {
    link SwiftUICore 7.4.26 "${core[@]}" "${PKG}/stubs.o" "${PKG}/demangle.o" -- -Wl,-alias_list,"${PKG}/core-aliases.txt" -Wl,-not_for_dyld_shared_cache "$@" \
        -lz -framework AppKit -framework QuartzCore -framework CoreText \
        -framework Combine -framework CoreGraphics -framework Foundation -lc++ \
        -Wl,-reexport_framework,CoreTransferable -Wl,-reexport_framework,DeveloperToolsSupport
}
python3 "${HERE}/extension-aliases.py" --core "${core[@]}" > "${PKG}/core-aliases.txt"
link_core -Wl,-U,'_$s7SwiftUI5SceneMp' -Wl,-U,'_$s7SwiftUI8CommandsMp'
ui=(); while IFS= read -r o; do ui+=("$o"); done < <(objs SwiftUI)
# Apple's names for SwiftUI's extensions of SwiftUICore's types, as well (extension-aliases.py)
python3 "${HERE}/extension-aliases.py" "${ui[@]}" > "${PKG}/extension-aliases.txt"
link SwiftUI 7.4.26 "${ui[@]}" "${PKG}/stubs.o" -- -Wl,-reexport_framework,SwiftUICore -Wl,-alias_list,"${PKG}/extension-aliases.txt" \
    -framework AppKit -framework QuartzCore \
    -framework Combine -framework Foundation
# What Apple has in SwiftUICore and Finch in SwiftUI (canvases, image renderers, content shapes, ...)
# is found in SwiftUICore too.
nm -gUj "${FWS}/SwiftUI.framework/SwiftUI" | grep -E '^_\$s7SwiftUI(6CanvasV|13ImageRendererC|4ViewPAAE12contentShape_.*6eoFill|14GeometryEffectPAAE15ignoredByLayout|22_IgnoredByLayoutEffect|5ColorV_6bundle)' \
    > "${PKG}/core-reexports.txt"
link_core -Wl,-upward_framework,SwiftUI -Wl,-reexported_symbols_list,"${PKG}/core-reexports.txt"

# Notices for the open code linked in.
NOTICES="${ROOT}/usr/share/finch/licenses"
mkdir -p "${NOTICES}/OpenSwiftUI"
install -m 644 "${SRC}/LICENSE" "${NOTICES}/OpenSwiftUI/"
for d in OpenAttributeGraph Compute OpenObservation OpenRenderBox OpenCoreGraphics; do
    mkdir -p "${NOTICES}/${d}"
    install -m 644 "${PKG}/build/checkouts/${d}/LICENSE"* "${NOTICES}/${d}/"
done
