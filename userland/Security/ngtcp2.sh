#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Build ngtcp2 (the QUIC transport; MIT) with its helper for OpenSSL's QUIC TLS callbacks as
# build/obj/ngtcp2/libngtcp2.a, with its symbols hidden, for Security's QUIC engine.
#   FINCH_OBJ_DIR / FINCH_CFLAGS: another place and more flags (the fuzzers' sanitizers).
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SRC="${FINCH_ROOT}/build/src/ngtcp2"
OBJ="${FINCH_OBJ_DIR:-${FINCH_ROOT}/build/obj/ngtcp2}"
OPENSSL="${FINCH_ROOT}/build/obj/corecrypto-openssl"
"${FINCH_ROOT}/tools/fetch-src.sh" ngtcp2
VERSION="$(awk '$1 == "ngtcp2" { print substr($2, 2) }' "${FINCH_ROOT}/userland/third-party-projects.txt")"
STAMP="${VERSION} ${FINCH_CFLAGS:-}"
[[ "$(cat "${OBJ}/version" 2>/dev/null)" == "${STAMP}" && -f "${OBJ}/libngtcp2.a" ]] && exit 0
rm -rf "${OBJ}"
mkdir -p "${OBJ}/include/ngtcp2"
IFS=. read -r major minor patch <<< "${VERSION}"
sed -e "s/@PACKAGE_VERSION@/${VERSION}/" -e "s/@PACKAGE_VERSION_NUM@/$(printf '0x%02x%02x%02x' "${major}" "${minor}" "${patch}")/" \
    "${SRC}/lib/includes/ngtcp2/version.h.in" > "${OBJ}/include/ngtcp2/version.h"
cp "${SRC}/lib/includes/ngtcp2/ngtcp2.h" "${SRC}/crypto/includes/ngtcp2/ngtcp2_crypto.h" \
    "${SRC}/crypto/includes/ngtcp2/ngtcp2_crypto_ossl.h" "${OBJ}/include/ngtcp2/"
objects=()
# shellcheck disable=SC2086
for source in "${SRC}"/lib/*.c "${SRC}/crypto/shared.c" "${SRC}/crypto/ossl/ossl.c"; do
    object="${OBJ}/$(basename "${source%.c}").o"
    xcrun -sdk macosx clang -arch arm64e -mmacosx-version-min=26.0 -Os -g -fvisibility=hidden -DNGTCP2_STATICLIB \
        -DHAVE_ARPA_INET_H -DHAVE_NETINET_IN_H -DHAVE_UNISTD_H -DHAVE_MEMSET_S -D__STDC_WANT_LIB_EXT1__=1 ${FINCH_CFLAGS:-} \
        -I"${OBJ}/include" -I"${SRC}/lib" -I"${SRC}/crypto" -I"${OPENSSL}/include" -I"${FINCH_ROOT}/build/src/openssl/include" \
        -c "${source}" -o "${object}"
    objects+=("${object}")
done
xcrun libtool -static -o "${OBJ}/libngtcp2.a" "${objects[@]}" 2>/dev/null
echo "${STAMP}" > "${OBJ}/version"
