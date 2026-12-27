#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# JavaScriptCore.framework from Apple's published WebKit, at the version macOS 26.4 ships,
# with its own Xcode projects: bmalloc and libpas, then WTF, then JavaScriptCore, which has
# all three inside it, as Apple's. Nothing in WebKit is patched. All of the engine's tiers
# are on: LLInt, Baseline, DFG and FTL, and WebAssembly's (docs/design/WEBKIT.md).
#
#   userland/JavaScriptCore/build.sh
#     -> build/root/System/Library/Frameworks/JavaScriptCore.framework, with Helpers/jsc
#
# FINCH_BUILD_JOBS (4) limits the compilers run at once. The object files (about 800 MB)
# are deleted afterwards unless KEEP_OBJECTS=1; the products and headers that the rest of
# WebKit builds against stay in build/obj/WebKit/sym.
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="${FINCH_ROOT}/userland/JavaScriptCore"
ROOT="${FINCH_ROOT}/build/root"
SRC="${FINCH_ROOT}/build/src/WebKit"
OBJ="${FINCH_ROOT}/build/obj/WebKit"
PRODUCTS="${OBJ}/sym/Production"
LOGS="${FINCH_ROOT}/build/logs"
COMMIT=badd14b6a3837bc404f0391ac2e7fc5ece552b81  # what WebKit-7624.1.16.11.4 names
FW="${ROOT}/System/Library/Frameworks/JavaScriptCore.framework"
NOTICES="${ROOT}/usr/share/finch/licenses/WebKit"
log() { echo "==> $*"; }

"${FINCH_ROOT}/tools/fetch-src.sh" WebKit
have="$(git -C "${SRC}" rev-parse HEAD)"
[[ "${have}" == "${COMMIT}" ]] || { echo "WebKit is at ${have}, not ${COMMIT}" >&2; exit 1; }

# WTF's project runs an editor-configuration tool that Apple doesn't publish: an empty one.
mkdir -p "${SRC}/Tools/clangd" "${LOGS}"
printf '#!/bin/sh\n' > "${SRC}/Tools/clangd/update-clangd-config"
chmod +x "${SRC}/Tools/clangd/update-clangd-config"

SETTINGS=(
    SDKROOT=macosx ARCHS=arm64e ONLY_ACTIVE_ARCH=NO MACOSX_DEPLOYMENT_TARGET=26.4
    # Xcode's public SDK, without Apple's WebKitAdditions
    USE_INTERNAL_SDK=NO
    # These check headers against the internal SDK, and nothing here uses the .tbd.
    OVERRIDE_ENABLE_MODULE_VERIFIER=NO ENABLE_WK_LIBRARY_MODULE_VERIFIER= OVERRIDE_SUPPORTS_TEXT_BASED_API=NO
    # Production looks in the internal SDK for what the earlier projects made.
    WTF_ARCHIVE="${PRODUCTS}/libWTF.a" BMALLOC_ARCHIVE="${PRODUCTS}/libbmalloc.a" LIBPAS_ARCHIVE="${PRODUCTS}/libpas.a"
    WTF_BUILD_SCRIPTS_DIR="${PRODUCTS}/usr/local/include/wtf/Scripts"
    # The public build never calls BrowserEngineCore, which Finch doesn't have.
    JSC_SEC_LD_FLAGS=
    # WebKit's settings turn on Xcode's compilation cache, over 1 GB in the user's cache folder.
    COMPILATION_CACHE_ENABLE_CACHING=NO
    # Link-time optimisation takes several GB of memory and disk.
    WK_LTO_MODE=none GCC_GENERATE_DEBUGGING_SYMBOLS=NO DEBUG_INFORMATION_FORMAT=dwarf COMPILER_INDEX_STORE_ENABLE=NO
)
project() {   # project <folder> <target>
    local out="${LOGS}/WebKit-$2.log"
    log "building $2"
    xcodebuild -project "${SRC}/Source/$1/$1.xcodeproj" -target "$2" -configuration Production \
        -jobs "${FINCH_BUILD_JOBS:-4}" SYMROOT="${OBJ}/sym" OBJROOT="${OBJ}/obj" "${SETTINGS[@]}" > "${out}" 2>&1 || {
        grep -E '(^|[^_])error: ' "${out}" | sort -u | head -20 >&2
        echo "$2 failed: see ${out#"${FINCH_ROOT}/"}" >&2
        exit 1
    }
}
project bmalloc bmalloc
project WTF WTF
project JavaScriptCore JavaScriptCore
project JavaScriptCore jsc

log "installing JavaScriptCore.framework"
BUILT="${PRODUCTS}/JavaScriptCore.framework/Versions/A"
rm -rf "${FW:?}"
mkdir -p "${FW}/Versions/A/Resources" "${FW}/Versions/A/Helpers"
cp "${BUILT}/JavaScriptCore" "${FW}/Versions/A/JavaScriptCore"
cp "${BUILT}/Resources/Info.plist" "${BUILT}/Resources/framework.sb" "${FW}/Versions/A/Resources/"
cp "${PRODUCTS}/jsc" "${FW}/Versions/A/Helpers/jsc"
strip -x "${FW}/Versions/A/JavaScriptCore" "${FW}/Versions/A/Helpers/jsc" 2>/dev/null
ln -s A "${FW}/Versions/Current"
ln -s Versions/Current/JavaScriptCore Versions/Current/Resources Versions/Current/Helpers "${FW}/"
codesign -f -s - -i com.apple.jsc --entitlements "${HERE}/jsc.entitlements" "${FW}/Versions/A/Helpers/jsc" 2>/dev/null
codesign -f -s - -i com.apple.JavaScriptCore "${FW}/Versions/A/JavaScriptCore" 2>/dev/null

# The LGPL's text, the vendored parts' licences and every notice in the sources built.
rm -rf "${NOTICES:?}"
mkdir -p "${NOTICES}"
cp "${SRC}/Source/JavaScriptCore/COPYING.LIB" "${SRC}"/Source/WTF/LICENSE-*.txt "${NOTICES}/"
(cd "${SRC}/Source" && find JavaScriptCore WTF/wtf bmalloc \
    \( -name '*.h' -o -name '*.c' -o -name '*.cpp' -o -name '*.m' -o -name '*.mm' -o -name '*.js' -o -name '*.asm' \) \
    -not -path '*/tests/*' -not -path '*/testmem/*' -not -path '*/fuzzilli/*' -print0 | sort -z |
    xargs -0 -n 20000 python3 "${FINCH_ROOT}/tools/collect-notices.py" "WebKit (JavaScriptCore, WTF, bmalloc)" "${NOTICES}/NOTICES.txt") | cut -c1-160

[[ "${KEEP_OBJECTS:-0}" == 1 ]] || rm -rf "${OBJ:?}/obj" "${PRODUCTS}/libJavaScriptCore.a"
log "installed ${FW#"${FINCH_ROOT}/"}"
