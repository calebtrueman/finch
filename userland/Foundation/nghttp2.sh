#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Build nghttp2's library (HTTP/2 framing and HPACK; MIT) as build/obj/nghttp2/libnghttp2.a, with
# its symbols hidden, for Foundation's URL loading and the tests' HTTP/2 server.
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SRC="${FINCH_ROOT}/build/src/nghttp2"
OBJ="${FINCH_ROOT}/build/obj/nghttp2"
"${FINCH_ROOT}/tools/fetch-src.sh" nghttp2
VERSION="$(awk '$1 == "nghttp2" { print substr($2, 2) }' "${FINCH_ROOT}/userland/third-party-projects.txt")"
[[ "$(cat "${OBJ}/version" 2>/dev/null)" == "${VERSION}" && -f "${OBJ}/libnghttp2.a" ]] && exit 0
mkdir -p "${OBJ}/include/nghttp2"
IFS=. read -r major minor patch <<< "${VERSION}"
sed -e "s/@PACKAGE_VERSION@/${VERSION}/" -e "s/@PACKAGE_VERSION_NUM@/$(printf '0x%02x%02x%02x' "${major}" "${minor}" "${patch}")/" \
    "${SRC}/lib/includes/nghttp2/nghttp2ver.h.in" > "${OBJ}/include/nghttp2/nghttp2ver.h"
cp "${SRC}/lib/includes/nghttp2/nghttp2.h" "${OBJ}/include/nghttp2/"
objects=()
for source in "${SRC}"/lib/*.c; do
    object="${OBJ}/$(basename "${source%.c}").o"
    xcrun -sdk macosx clang -arch arm64e -mmacosx-version-min=26.0 -Os -g -fvisibility=hidden -DNGHTTP2_STATICLIB \
        -DHAVE_ARPA_INET_H -DHAVE_NETINET_IN_H -DHAVE_CLOCK_GETTIME -I"${OBJ}/include" -I"${SRC}/lib" -c "${source}" -o "${object}"
    objects+=("${object}")
done
xcrun libtool -static -o "${OBJ}/libnghttp2.a" "${objects[@]}" 2>/dev/null
echo "${VERSION}" > "${OBJ}/version"
