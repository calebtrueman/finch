#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Build nghttp3's library (HTTP/3 framing and QPACK; MIT) as build/obj/nghttp3/libnghttp3.a, with
# its symbols hidden, for Foundation's URL loading and the tests' HTTP/3 server.
#   FINCH_OBJ_DIR / FINCH_CFLAGS: another place and more flags (the fuzzers' sanitizers).
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SRC="${FINCH_ROOT}/build/src/nghttp3"
OBJ="${FINCH_OBJ_DIR:-${FINCH_ROOT}/build/obj/nghttp3}"
"${FINCH_ROOT}/tools/fetch-src.sh" nghttp3
# sfparse (structured header fields; MIT) is a submodule, at the commit the tag names.
[[ -f "${SRC}/lib/sfparse/sfparse.c" ]] || git -C "${SRC}" submodule --quiet update --init --depth 1 lib/sfparse
VERSION="$(awk '$1 == "nghttp3" { print substr($2, 2) }' "${FINCH_ROOT}/userland/third-party-projects.txt")"
STAMP="${VERSION} ${FINCH_CFLAGS:-}"
[[ "$(cat "${OBJ}/version" 2>/dev/null)" == "${STAMP}" && -f "${OBJ}/libnghttp3.a" ]] && exit 0
rm -rf "${OBJ}"
mkdir -p "${OBJ}/include/nghttp3"
IFS=. read -r major minor patch <<< "${VERSION}"
sed -e "s/@PACKAGE_VERSION@/${VERSION}/" -e "s/@PACKAGE_VERSION_NUM@/$(printf '0x%02x%02x%02x' "${major}" "${minor}" "${patch}")/" \
    "${SRC}/lib/includes/nghttp3/version.h.in" > "${OBJ}/include/nghttp3/version.h"
cp "${SRC}/lib/includes/nghttp3/nghttp3.h" "${OBJ}/include/nghttp3/"
objects=()
# shellcheck disable=SC2086
for source in "${SRC}"/lib/*.c "${SRC}/lib/sfparse/sfparse.c"; do
    object="${OBJ}/$(basename "${source%.c}").o"
    xcrun -sdk macosx clang -arch arm64e -mmacosx-version-min=26.0 -Os -g -fvisibility=hidden -DNGHTTP3_STATICLIB \
        -DHAVE_ARPA_INET_H -DHAVE_UNISTD_H -DHAVE_CLOCK_GETTIME -DHAVE_DECL_CLOCK_MONOTONIC=1 ${FINCH_CFLAGS:-} \
        -I"${OBJ}/include" -I"${SRC}/lib" -I"${SRC}/lib/sfparse" -c "${source}" -o "${object}"
    objects+=("${object}")
done
xcrun libtool -static -o "${OBJ}/libnghttp3.a" "${objects[@]}" 2>/dev/null
echo "${STAMP}" > "${OBJ}/version"
