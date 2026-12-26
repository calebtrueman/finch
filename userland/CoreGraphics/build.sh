#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# CoreGraphics.framework: Finch's CoreGraphics (docs/design/COREGRAPHICS.md),
# Apple's C API over Skia, compiled against the SDK's CoreGraphics headers so
# every function has Apple's signature. Skia and its libraries
# (userland/skia/build.sh) are linked statically.
#
# Linked as Apple ships it: Versions/A, current version 1965.4.5,
# compatibility version 64, exporting only CG symbols.
#
#   userland/CoreGraphics/build.sh
#     -> build/root/System/Library/Frameworks/CoreGraphics.framework
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="${FINCH_ROOT}/userland/CoreGraphics"
OBJ="${FINCH_ROOT}/build/obj/CoreGraphics"
SKIA_OBJ="${FINCH_ROOT}/build/obj/skia"
SKIA_SRC="${FINCH_ROOT}/build/src/skia"
ROOT="${FINCH_ROOT}/build/root"
FW="${ROOT}/System/Library/Frameworks/CoreGraphics.framework"
CFFW="${ROOT}/System/Library/Frameworks/CoreFoundation.framework"
SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
CC="$(xcrun -f clang)"
CXX="$(xcrun -f clang++)"
log() { echo "==> $*"; }

[[ -f "${CFFW}/Versions/A/CoreFoundation" ]] || { echo "build CoreFoundation first: userland/CoreFoundation/build.sh" >&2; exit 1; }
[[ -f "${SKIA_OBJ}/libskia.a" ]] || "${FINCH_ROOT}/userland/skia/build.sh"

COMMON=(-arch arm64e -mmacosx-version-min=26.0 -isysroot "${SDKROOT}" -Os -g -fno-common -fblocks
    -Wall -Wextra -Werror -Wno-unused-parameter -Wno-deprecated-declarations)
CFLAGS=("${COMMON[@]}" -std=c17)
CXXFLAGS=("${COMMON[@]}" -std=c++20 -fno-exceptions -fno-rtti -Wno-missing-field-initializers -I"${SKIA_SRC}"
    -I"${SKIA_SRC}/third_party/freetype2/include" -I"${SKIA_SRC}/third_party/externals/freetype/include"
    "-DFT_CONFIG_MODULES_H=<freetype-android/freetype/config/ftmodule.h>"
    "-DFT_CONFIG_OPTIONS_H=<freetype-android/freetype/config/ftoption.h>"
    $(cd "${SKIA_SRC}" && bin/gn desc "${SKIA_OBJ}" //:skia defines | grep -v SKIA_IMPLEMENTATION | sed 's/^/-D/'))

log "compiling"
rm -rf "${OBJ}" && mkdir -p "${OBJ}"
for f in "${HERE}"/*.c; do
    "${CC}" "${CFLAGS[@]}" -c "$f" -o "${OBJ}/$(basename "${f%.c}").o"
done
for f in "${HERE}"/*.m; do
    [[ -e "$f" ]] || continue
    "${CC}" "${COMMON[@]}" -fno-objc-arc -c "$f" -o "${OBJ}/$(basename "${f%.m}").o"
done
for f in "${HERE}"/*.cpp; do
    [[ -e "$f" ]] || continue
    "${CXX}" "${CXXFLAGS[@]}" -c "$f" -o "${OBJ}/$(basename "${f%.cpp}").o"
done

# The Swift overlay (module CoreGraphics), compiled into CoreGraphics as Apple's is: Swift's historical
# Darwin overlay (Apache 2.0), adapted, and Finch's own additions (swift/). One callback's type names
# Foundation's NSError, so the module is imported, but nothing of it is used: autolinking is off, to
# keep CoreGraphics from depending on Foundation, and the Swift libraries are named below.
"$(xcrun -f swiftc)" -c -wmo -module-name CoreGraphics -import-underlying-module -parse-as-library \
    -enable-library-evolution -module-link-name swiftCoreGraphics -target arm64e-apple-macos26.0 -sdk "${SDKROOT}" \
    -Xfrontend -disable-all-autolinking -Xfrontend -disable-force-load-symbols \
    -swift-version 5 -O -emit-module-interface-path "${OBJ}/CoreGraphics.swiftinterface" \
    -emit-module-path "${OBJ}/CoreGraphics.swiftmodule" "${HERE}"/swift/*.swift -o "${OBJ}/CoreGraphics-swift.o"

# CGFloat moved from CoreGraphics to CoreFoundation's overlay; programs built before macOS 14 still look
# for it here, so its symbols are re-exported, as Apple's CoreGraphics does. (The SDK's list, less the
# static property descriptors and the entries Apple's CoreGraphics doesn't have.)
grep -o '_\$s[A-Za-z0-9_]*12CoreGraphics[A-Za-z0-9_]*' "${SDKROOT}/usr/lib/swift/libswiftCoreFoundation.tbd" \
    | grep -v 'vpZMV$\|Float80\|ACxcSzRzlufC$' | sort -u > "${OBJ}/cgfloat.exp"

log "linking"
mkdir -p "${FW}/Versions/A"
"${CXX}" -arch arm64e -mmacosx-version-min=26.0 -isysroot "${SDKROOT}" -dynamiclib \
    -install_name /System/Library/Frameworks/CoreGraphics.framework/Versions/A/CoreGraphics \
    -current_version 1965.4.5 -compatibility_version 64 \
    "${OBJ}"/*.o -o "${FW}/Versions/A/CoreGraphics" \
    -Wl,-exported_symbols_list,"${HERE}/exports.txt" -Wl,-dead_strip \
    -Wl,-reexported_symbols_list,"${OBJ}/cgfloat.exp" \
    "${SKIA_OBJ}/libskia.a" "${SKIA_OBJ}/libskcms.a" "${SKIA_OBJ}/libfreetype2.a" \
    "${SKIA_OBJ}/libpng.a" "${SKIA_OBJ}/libjpeg.a" "${SKIA_OBJ}/libwebp.a" \
    "${SKIA_OBJ}/libwebp_sse41.a" "${SKIA_OBJ}/libwuffs.a" "${SKIA_OBJ}/libzlib.a" "${SKIA_OBJ}/libharfbuzz.a" \
    -F"${ROOT}/System/Library/Frameworks" -framework CoreFoundation -lz -lc++ -lSystem \
    -L"${SDKROOT}/usr/lib/swift" -lswiftCore -lswiftCoreFoundation -lswift_Builtin_float -lobjc
ln -sfn A "${FW}/Versions/Current"
ln -sfn Versions/Current/CoreGraphics "${FW}/CoreGraphics"
"${FINCH_ROOT}/tools/mkframeworkplist.sh" "${FW}" A CoreGraphics com.apple.CoreGraphics CoreGraphics 2.0 1965.4.5 English
codesign -f -s - -i com.apple.CoreGraphics "${FW}/Versions/A/CoreGraphics" 2>/dev/null
log "installed ${FW#"${FINCH_ROOT}/"}"
