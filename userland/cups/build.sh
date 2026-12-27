#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# libcups.2.dylib: CUPS's client library (IPP, HTTP, destinations, PPD files), from Apple's
# own cups (Apache 2.0 with CUPS's exceptions; pinned in userland/projects.txt), with the
# configuration Apple publishes for Xcode (cups/xcode/config.h). Only the library is built:
# there is no scheduler (cupsd), so programs that ask for printers find none, as on a Mac
# whose scheduler can't be reached.
#
# Linked as Apple ships it: install name, version 2.14.0, exactly Apple's exports
# (exports.txt). Kerberos is left out: its framework isn't there, and CUPS weakly links it.
#
#   userland/cups/build.sh   -> build/root/usr/lib/libcups.2.dylib
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="${FINCH_ROOT}/userland/cups"
SRC="${FINCH_ROOT}/build/src/cups/cups"
OBJ="${FINCH_ROOT}/build/obj/cups"
ROOT="${FINCH_ROOT}/build/root"
SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
CC="$(xcrun -f clang)"
log() { echo "==> $*"; }

[[ -d "${SRC}" ]] || { echo "missing cups (tools/fetch-src.sh cups)" >&2; exit 1; }
rm -rf "${OBJ}"
mkdir -p "${OBJ}/include" "${ROOT}/usr/lib"
cp "${SRC}/xcode/config.h" "${OBJ}/include/config.h"

# The library's files, as cups/Makefile lists them.
objects() { sed -n "/^$1[[:space:]]*=/,/[^\\\\]\$/p" "${SRC}/cups/Makefile" | grep -oE '[a-z0-9-]+\.o' | sort -u; }
sources=$( { objects COREOBJS; objects DRIVEROBJS; } | sort -u)
[[ $(wc -w <<<"${sources}") -gt 45 ]] || { echo "cups/Makefile's lists weren't found" >&2; exit 1; }

FLAGS=(-arch arm64e -mmacosx-version-min=26.0 -isysroot "${SDKROOT}" -Os -g0 -D_CUPS_SOURCE -D_FORTIFY_SOURCE=2
    -I"${HERE}/include" -I"${OBJ}/include" -I"${SRC}" -Wno-deprecated-declarations -w)
log "compiling $(wc -w <<<"${sources}" | tr -d ' ') files"
for o in ${sources}; do
    "${CC}" "${FLAGS[@]}" -c "${SRC}/cups/${o%.o}.c" -o "${OBJ}/${o}"
done

log "linking"
"${CC}" -arch arm64e -mmacosx-version-min=26.0 -isysroot "${SDKROOT}" -dynamiclib \
    -install_name /usr/lib/libcups.2.dylib -current_version 2.14.0 -compatibility_version 2.0.0 \
    "${OBJ}"/*.o -Wl,-exported_symbols_list,"${HERE}/exports.txt" \
    -F"${ROOT}/System/Library/Frameworks" -L"${ROOT}/usr/lib" \
    -weak_framework GSS -framework SystemConfiguration -framework CoreFoundation -framework Security \
    -lz -lresolv -liconv -o "${ROOT}/usr/lib/libcups.2.dylib"
codesign -f -s - "${ROOT}/usr/lib/libcups.2.dylib" 2>/dev/null
ln -sf libcups.2.dylib "${ROOT}/usr/lib/libcups.dylib"
mkdir -p "${ROOT}/usr/share/finch/licenses/cups"
cp "${SRC}/LICENSE" "${SRC}/NOTICE" "${ROOT}/usr/share/finch/licenses/cups/"
log "installed build/root/usr/lib/libcups.2.dylib"
