#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# MetalPerformanceShaders: core so far (docs/design/METAL.md).
#   userland/MetalPerformanceShaders/build.sh -> build/root/System/Library/Frameworks/MetalPerformanceShaders.framework
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="${FINCH_ROOT}/userland/MetalPerformanceShaders"
INSIDE=/System/Library/Frameworks/MetalPerformanceShaders.framework/Versions/A
VERSION=129.4.6
SDK="$(xcrun --sdk macosx --show-sdk-path)"
export OBJC_ARC=1
export CFLAGS="-F${SDK}${INSIDE}/Frameworks -I${HERE}/MPSCore"

"${FINCH_ROOT}/tools/build-small-framework.sh" "${INSIDE}/Frameworks/MPSCore.framework/Versions/A/MPSCore" "${VERSION}" 1 com.apple.MetalPerformanceShaders.MPSCore 1.0 \
    "${HERE}"/MPSCore/{MPSKernel,MPSImage,MPSMatrix,MPSState}.m -- -framework Metal -framework Foundation

WHOLE="${FINCH_ROOT}/build/root${INSIDE}"
"${FINCH_ROOT}/tools/build-small-framework.sh" "${INSIDE}/MetalPerformanceShaders" "${VERSION}" 1 com.apple.MetalPerformanceShaders.MetalPerformanceShaders 1.0 \
    "${HERE}/MetalPerformanceShaders.m" -- -framework Metal -framework Foundation -Wl,-reexport_library,"${WHOLE}/Frameworks/MPSCore.framework/Versions/A/MPSCore"
ln -sfn Versions/Current/Frameworks "${WHOLE}/../../Frameworks"
