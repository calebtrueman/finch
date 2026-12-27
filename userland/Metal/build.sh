#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Metal.framework: Finch's. No GPU is driven yet: the one device is a software one
# (MTLSoft*.m over Soft/, docs/design/METAL.md), handed out only when asked for with
# FINCH_METAL_SOFTWARE=1. Descriptors are values with Apple's defaults
# (MTLDescriptors.m, generated); MTLConstants.m has Apple's values; MTLIOCompressor.m
# writes asset files.
#   userland/Metal/build.sh -> build/root/System/Library/Frameworks/Metal.framework
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="${FINCH_ROOT}/userland/Metal"
OBJC_ARC=1 CFLAGS="-O3 -Wno-incomplete-implementation -Wno-protocol -Wno-objc-designated-initializers -Wno-deprecated-declarations -Wno-deprecated-implementations -Wno-objc-property-synthesis -Wno-unguarded-availability-new -Wno-objc-protocol-method-implementation" \
    "${FINCH_ROOT}/tools/build-small-framework.sh" \
    /System/Library/Frameworks/Metal.framework/Versions/A/Metal 372.16.0 1 com.apple.Metal 372.16 \
    "${HERE}/MTLConstants.m" "${HERE}/MTLRuntime.m" "${HERE}/MTLDescriptors.m" "${HERE}/MTLMethods.m" \
    "${HERE}/MTLIOCompressor.m" "${HERE}"/MTLSoft*.m "${HERE}"/Soft/*.cpp \
    -- -framework Foundation -framework IOSurface -lcompression -lc++

# The notices of what's Mesa's: each file's first comment.
NOTICES="${FINCH_ROOT}/build/root/usr/share/finch/licenses/Metal"
mkdir -p "${NOTICES}"
for f in astc bptc etc2; do
    sed '/\*\//q' "${HERE}/Soft/mesa/${f}.h" > "${NOTICES}/mesa-${f}.txt"
done
