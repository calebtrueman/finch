#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# What SpriteKit's physics are built on, as build/obj/box2d/libbox2d.a with its symbols hidden:
# Box2D (zlib licence; the tag is in userland/third-party-projects.txt) with patches/box2d.patch,
# and Stefan Gustavson's srdnoise23.c (public domain), the noise of noise and turbulence fields.
# (Its first version: later ones changed the numbers, and macOS has the first.)
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="${FINCH_ROOT}/userland/SpriteKit"
OBJ="${FINCH_ROOT}/build/obj/box2d"
ROOT="${FINCH_OUTPUT_ROOT:-${FINCH_ROOT}/build/root}"
BOX2D_COMMIT=8fd0fbbe42a6d45b6ae117537991bfbcae3e3e66
NOISE_COMMIT=e62e71df93068ff01a513a3b345ba28b66495e37
NOISE_URL="https://raw.githubusercontent.com/stegu/perlin-noise/${NOISE_COMMIT}/src"
DL="${FINCH_ROOT}/build/src/upstream-dl"

"${FINCH_ROOT}/tools/fetch-src.sh" box2d
GIT="${FINCH_ROOT}/build/src/box2d"
have="$(git -C "${GIT}" rev-parse HEAD)"
[[ "${have}" == "${BOX2D_COMMIT}" ]] || { echo "box2d is at ${have}, not ${BOX2D_COMMIT}" >&2; exit 1; }

fetch_noise() {   # fetch_noise <file> <sha256>
    local file="${DL}/$1" temp
    [[ -f "${file}" && "$(shasum -a 256 "${file}" | cut -c1-64)" == "$2" ]] && return
    mkdir -p "${DL}"
    temp="$(mktemp "${DL}/noise.XXXXXX")"
    curl -fsSL --retry 2 "${NOISE_URL}/$1" -o "${temp}"
    if [[ "$(shasum -a 256 "${temp}" | cut -c1-64)" != "$2" ]]; then
        rm -f "${temp}"
        echo "$1: checksum mismatch" >&2
        exit 1
    fi
    mv "${temp}" "${file}"
}
fetch_noise srdnoise23.c 233cd0123b4aa546167fb73c5694ba587b871f687b8701f627a303a0ce6b8a67
fetch_noise srdnoise23.h deb23ca3256776012181332fbd41e8c74a2367452f204844f91bfdec56dcb01a

NOTICES="${ROOT}/usr/share/finch/licenses/Box2D"
mkdir -p "${NOTICES}"
install -m 644 "${GIT}/Box2D/License.txt" "${NOTICES}/License.txt"
printf 'Box2D v2.3.0, changed by Finch: userland/SpriteKit/patches/box2d.patch in its source.\nsrdnoise23.c, by Stefan Gustavson, is in the public domain (Finch wraps its indices left of zero): %s\n' \
    "${NOISE_URL}" > "${NOTICES}/SOURCE.txt"

STAMP="${BOX2D_COMMIT} ${NOISE_COMMIT} $(cat "${HERE}/patches/box2d.patch" "$0" | shasum -a 256 | cut -c1-64)"
[[ "$(cat "${OBJ}/version" 2>/dev/null)" == "${STAMP}" && -f "${OBJ}/libbox2d.a" ]] && exit 0
rm -rf "${OBJ}"
mkdir -p "${OBJ}/include"
cp -R "${GIT}/Box2D/Box2D" "${OBJ}/include/Box2D"
# (its lines end as on Windows; the patch's don't)
find "${OBJ}/include/Box2D" -type f \( -name '*.h' -o -name '*.cpp' \) -print0 | while IFS= read -r -d '' file; do
    LC_ALL=C tr -d '\r' < "${file}" > "${OBJ}/file"
    mv "${OBJ}/file" "${file}"
done
patch -s -p1 -d "${OBJ}/include" < "${HERE}/patches/box2d.patch"
cp "${DL}/srdnoise23.h" "${OBJ}/include/"
# (left of zero, its table would be read before its beginning)
sed -E 's/= ([ijk]) % 256;/= \1 \& 255;/' "${DL}/srdnoise23.c" > "${OBJ}/include/srdnoise23.c"
[[ "$(grep -c '& 255;' "${OBJ}/include/srdnoise23.c")" == 5 ]] || { echo "srdnoise23.c isn't as expected" >&2; exit 1; }
echo "==> compiling Box2D v2.3.0"
FLAGS=(-arch arm64e -mmacosx-version-min=26.0 -O2 -g -DNDEBUG -w -fvisibility=hidden)
objects=("${OBJ}/srdnoise23.o")
xcrun -sdk macosx clang "${FLAGS[@]}" -c "${OBJ}/include/srdnoise23.c" -o "${OBJ}/srdnoise23.o"
# (with products and sums rounded once: whether a fast body is pushed out of a wall twice or three
# times hangs on the last bit)
while IFS= read -r source; do
    object="${OBJ}/$(basename "${source%.cpp}").o"
    xcrun -sdk macosx clang++ "${FLAGS[@]}" -std=c++11 -fno-exceptions -fvisibility-inlines-hidden \
        -ffp-contract=fast        -I"${OBJ}/include" -c "${source}" -o "${object}"
    objects+=("${object}")
done < <(find "${OBJ}/include/Box2D" -name '*.cpp' | sort)
xcrun libtool -static -o "${OBJ}/libbox2d.a" "${objects[@]}" 2>/dev/null
echo "${STAMP}" > "${OBJ}/version"
