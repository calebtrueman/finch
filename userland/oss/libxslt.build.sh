#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Build recipe for libxslt-21.13: /usr/lib/libxslt.1.dylib and libexslt.0.dylib,
# which WebKit's XSLT is built on (docs/design/WEBKIT.md). Called by
# tools/build-oss.sh (SRC, OBJ, STAGE, SDKROOT, FINCH_SDK_CFLAGS).
#
# As its Xcode project builds them: Apple's pregenerated configuration, versions
# (Configurations/lib{,e}xslt.xcconfig) and export lists, over libxml2.
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SDK="${FINCH_ROOT}/build/sdk"
XML2="${STAGE}/usr/lib/libxml2.2.dylib"
[[ -f "${XML2}" ]] || XML2="${FINCH_ROOT}/build/root/usr/lib/libxml2.2.dylib"
[[ -f "${XML2}" ]] || { echo "build libxml2 first: tools/build-oss.sh libxml2" >&2; exit 1; }
cd "${SRC}"
rm -rf "${OBJ}"; mkdir -p "${OBJ}/xslt" "${OBJ}/exslt" "${STAGE}/usr/lib"

CC="xcrun -sdk macosx clang"
flags=(-arch arm64e -mmacosx-version-min=26.0 -isysroot "${SDKROOT}" -Os -std=gnu99 -fvisibility=hidden
       -DHAVE_CONFIG_H -D_REENTRANT -DNDEBUG
       -I"Pregenerated Files/include" -I"Pregenerated Files/include/libxslt" -Ilibxslt -Ilibxslt/libxslt
       -idirafter "${SDK}/override" -idirafter "${SDK}/availability"
       ${FINCH_SDK_CFLAGS} -ftrivial-auto-var-init=zero -w)
link() {   # link <library> <current> <compatibility> <export list> <objects and libraries...>
    local name="$1" current="$2" compat="$3" exports="$4"; shift 4
    ${CC} -arch arm64e -mmacosx-version-min=26.0 -isysroot "${SDKROOT}" -dynamiclib -dead_strip \
        -install_name "/usr/lib/${name}" -current_version "${current}" -compatibility_version "${compat}" \
        -Wl,-exported_symbols_list,"Pregenerated Files/${exports}" "$@" "${XML2}" -o "${STAGE}/usr/lib/${name}"
    echo "linked ${name}"
}

xslt=()
for f in libxslt/libxslt/*.c; do
    o="${OBJ}/xslt/$(basename "${f}" .c).o"
    ${CC} "${flags[@]}" -c "${f}" -o "${o}"
    xslt+=("${o}")
done
link libxslt.1.dylib 3.26.0 3.0.0 libxslt.exp "${xslt[@]}"

exslt=()
for f in libxslt/libexslt/*.c; do
    o="${OBJ}/exslt/$(basename "${f}" .c).o"
    ${CC} "${flags[@]}" -I"Pregenerated Files/include/libexslt" -Ilibxslt/libexslt -c "${f}" -o "${o}"
    exslt+=("${o}")
done
link libexslt.0.dylib 9.15.0 9.0.0 libexslt.exp "${exslt[@]}" "${STAGE}/usr/lib/libxslt.1.dylib"
ln -sfn libxslt.1.dylib "${STAGE}/usr/lib/libxslt.dylib"
ln -sfn libexslt.0.dylib "${STAGE}/usr/lib/libexslt.dylib"
