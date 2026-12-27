#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# CoreML.framework: Finch's own engine (engine/, C++), the Objective-C API over it and the
# Swift half. The reader for .mlmodel files is generated from coremltools' .proto files
# (BSD-3-Clause, pinned in userland/third-party-projects.txt).
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="${FINCH_ROOT}/userland/CoreML"
ROOT="${FINCH_ROOT}/build/root"
OBJ="${FINCH_ROOT}/build/obj/CoreML-native"
GEN="${FINCH_ROOT}/build/generated/CoreML"
PROTO="${FINCH_ROOT}/build/src/coremltools/mlmodel/format"
SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"

[[ -f "${PROTO}/Model.proto" ]] || "${FINCH_ROOT}/tools/fetch-src.sh" coremltools
for dependency in Foundation CoreFoundation CoreGraphics CoreVideo ImageIO Metal Accelerate; do
    [[ -f "${ROOT}/System/Library/Frameworks/${dependency}.framework/${dependency}" ]] || {
        echo "build ${dependency} first" >&2
        exit 1
    }
done

mkdir -p "${OBJ}" "${GEN}"
python3 "${HERE}/gen-spec.py" "${PROTO}" "${GEN}"
flags=(-arch arm64e -mmacosx-version-min=26.0 -isysroot "${SDKROOT}" -g -Wall -Wextra -Werror -Wno-unused-parameter -Wno-deprecated-declarations
       -fvisibility=hidden "-ffile-prefix-map=${FINCH_ROOT}=.")
cxx=("${flags[@]}" -std=c++20 -O2 -fvisibility-inlines-hidden -I"${HERE}/engine" -I"${GEN}")
objc=(-fobjc-arc -fobjc-arc-exceptions -Wno-incomplete-implementation -Wno-protocol -Wno-nullability -Wno-objc-protocol-method-implementation
      -Wno-objc-designated-initializers)
objects=()
jobs=()
compile() {   # compile <source> <compiler and flags>
    local o
    o="${OBJ}/$(basename "$1").o"
    objects+=("${o}")
    xcrun "${@:2}" -c "$1" -o "${o}" &
    jobs+=($!)
    if [[ ${#jobs[@]} -ge ${FINCH_JOBS:-4} ]]; then
        wait "${jobs[0]}"
        jobs=("${jobs[@]:1}")
    fi
}
echo "==> compiling the engine and the Objective-C half"
for f in "${HERE}"/engine/*.cpp "${GEN}/spec.cpp"; do compile "${f}" clang++ "${cxx[@]}"; done
for f in "${HERE}"/*.mm; do compile "${f}" clang++ "${cxx[@]}" "${objc[@]}"; done
for f in "${HERE}"/*.m; do compile "${f}" clang "${flags[@]}" -Os "${objc[@]}"; done
for job in "${jobs[@]}"; do wait "${job}"; done

# The public SDK's modules are imported while compiling the Swift half: Finch's own
# frameworks have no headers.
FINCH_SWIFT_FLAGS="-import-underlying-module -F${SDKROOT}/System/Library/Frameworks -Xcc -F${SDKROOT}/System/Library/Frameworks" \
    "${FINCH_ROOT}/tools/build-swift-framework.sh" CoreML 3520.5.1 "${HERE}"/*.swift \
    -- "${objects[@]}" -lc++ -lobjc -framework Foundation -framework CoreFoundation -framework CoreGraphics -framework CoreVideo \
       -framework ImageIO -framework Metal -framework Accelerate
install -d "${ROOT}/usr/share/finch/licenses/coremltools"
install -m 0644 "${PROTO}/LICENSE.txt" "${ROOT}/usr/share/finch/licenses/coremltools/LICENSE.txt"
