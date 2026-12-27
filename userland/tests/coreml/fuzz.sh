#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Builds fuzz.cpp and Core ML's engine for this Mac with ASan and UBSan, over the host's
# Accelerate:  fuzz.sh <folder to build in>. The framework has to have been built (for spec.cpp).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ENGINE="${HERE}/../../CoreML/engine"
GEN="${HERE}/../../../build/generated/CoreML"
OUT="$1"
mkdir -p "${OUT}"
flags=(-std=c++20 -O1 -g -arch arm64 -mmacosx-version-min=26.0 -Wno-deprecated-declarations -I"${ENGINE}" -I"${GEN}"
       -fsanitize=address,undefined,float-cast-overflow -fno-sanitize-recover=all)
printf '%s\n' "${ENGINE}"/*.cpp "${GEN}/spec.cpp" "${HERE}/fuzz.cpp" |
    xargs -P "${FINCH_JOBS:-3}" -I{} sh -c 'f=$1; out=$2; shift 2; exec xcrun clang++ "$@" -c "$f" -o "$out/$(basename "$f" .cpp).o"' sh {} "${OUT}" "${flags[@]}"
xcrun clang++ "${flags[@]}" "${OUT}"/*.o -framework Accelerate -framework CoreFoundation -o "${OUT}/fuzz"
