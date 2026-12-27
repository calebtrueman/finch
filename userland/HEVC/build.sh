#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# /usr/lib/finch/libfinch_hevc.dylib: the optional HEVC decoder ImageIO reads
# HEIC pixels with (FinchHEVC.h), over libhevc. HEVC is covered by patents that
# libhevc's licence says nothing of, so the module is off by default: this
# script builds it only with FINCH_HEVC=1, and otherwise takes away one built
# before, so that an image only has it when asked for (docs/LICENSING.md).
#
# libhevc is built from its C sources, as its own build does on macOS; its
# arm64 assembly is written for ELF and isn't used. patches/ is applied to
# a copy.
#
#   FINCH_HEVC=1 userland/HEVC/build.sh
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="${FINCH_ROOT}/userland/HEVC"
ROOT="${FINCH_ROOT}/build/root"
GIT="${FINCH_ROOT}/build/src/libhevc"
SRC="${FINCH_ROOT}/build/obj/HEVC/src"
OBJ="${FINCH_ROOT}/build/obj/HEVC"
LIB="${ROOT}/usr/lib/finch/libfinch_hevc.dylib"
NOTICES="${ROOT}/usr/share/finch/licenses/libhevc"
COMMIT=65a2fb5573a848fee460540a3b025c88657cfb87  # what v1.8.8 names

if [[ "${FINCH_HEVC:-0}" != 1 ]]; then
    rm -f "${LIB:?}" "${NOTICES:?}/LICENSE" "${NOTICES:?}/NOTICE"
    rmdir "${NOTICES}" "${ROOT}/usr/lib/finch" 2>/dev/null || true
    echo "==> no HEVC decoder (FINCH_HEVC=1 builds it)"
    exit 0
fi

"${FINCH_ROOT}/tools/fetch-src.sh" libhevc
have="$(git -C "${GIT}" rev-parse HEAD)"
[[ "${have}" == "${COMMIT}" ]] || { echo "libhevc is at ${have}, not ${COMMIT}" >&2; exit 1; }

SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
CC="$(xcrun -f clang)"
FLAGS=(-arch arm64e -mmacosx-version-min=26.0 -isysroot "${SDKROOT}" -std=gnu17 -O3 -DNDEBUG -fvisibility=hidden
    -DARMV8 -DDARWIN -DDEFAULT_ARCH=D_ARCH_ARMV8_GENERIC -DENABLE_MAIN_REXT_PROFILE
    -I"${SRC}/common" -I"${SRC}/decoder" -I"${SRC}/common/arm" -I"${SRC}/common/arm64")

rm -rf "${FINCH_ROOT:?}/build/obj/HEVC"
mkdir -p "${SRC}" "$(dirname "${LIB}")" "${NOTICES}"
cp -R "${GIT}/common" "${GIT}/decoder" "${SRC}/"
for p in "${HERE}"/patches/*.patch; do patch -s -p1 -d "${SRC}" < "${p}"; done
SOURCES=("${SRC}"/common/*.c "${SRC}"/decoder/*.c "${SRC}/decoder/arm/ihevcd_function_selector.c")
OBJECTS=("${OBJ}/FinchHEVC.o")
for f in "${SOURCES[@]}"; do OBJECTS+=("${OBJ}/$(basename "${f}" .c).o"); done
echo "==> compiling libhevc v1.8.8"
export OBJ
printf '%s\0' "${SOURCES[@]}" | xargs -0 -n 1 -P "${FINCH_BUILD_JOBS:-3}" sh -c \
    'for f in "$@"; do :; done; "$0" -w -c "$@" -o "${OBJ}/$(basename "${f}" .c).o"' "${CC}" "${FLAGS[@]}"
"${CC}" "${FLAGS[@]}" -Wall -Wextra -Werror -c "${HERE}/FinchHEVC.c" -o "${OBJ}/FinchHEVC.o"
"${CC}" -arch arm64e -mmacosx-version-min=26.0 -isysroot "${SDKROOT}" -dynamiclib -dead_strip -o "${LIB}" \
    -install_name /usr/lib/finch/libfinch_hevc.dylib "${OBJECTS[@]}"
codesign -f -s - "${LIB}" 2>/dev/null
cp "${GIT}/LICENSE" "${GIT}/NOTICE" "${NOTICES}/"
echo "==> installed ${LIB#"${FINCH_ROOT}/"}"
