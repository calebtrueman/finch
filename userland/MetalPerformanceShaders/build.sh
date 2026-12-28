#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# MetalPerformanceShaders: core, image filters and matrices so far (docs/design/METAL.md).
#   userland/MetalPerformanceShaders/build.sh -> build/root/System/Library/Frameworks/MetalPerformanceShaders.framework
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="${FINCH_ROOT}/userland/MetalPerformanceShaders"
INSIDE=/System/Library/Frameworks/MetalPerformanceShaders.framework/Versions/A
VERSION=129.4.6
SDK="$(xcrun --sdk macosx --show-sdk-path)"
export OBJC_ARC=1
export CFLAGS="-F${SDK}${INSIDE}/Frameworks -I${HERE}/MPSCore -I${FINCH_ROOT}/userland/CoreGraphics"

WHOLE="${FINCH_ROOT}/build/root${INSIDE}"
CORE="${WHOLE}/Frameworks/MPSCore.framework/Versions/A/MPSCore"
PARTS=(-Wl,-reexport_library,"${CORE}")
# The kernels are compiled now, by Finch's own compiler, and kept in the framework itself.
KERNELS="${FINCH_ROOT}/build/obj/mps-kernels"
COMPILER="${FINCH_ROOT}/build/userland/metal-compiler/MTLCompilerService.xpc/Contents/MacOS/MTLCompilerService"
mkdir -p "${KERNELS}"

# kernels NAME: compiles a framework's.
kernels() {
    local name="$1"
    { cat "${HERE}/MPSCore/MPSKernels.h" "${FINCH_ROOT}/userland/CoreGraphics/CGFinchConversionSteps.h"; grep -v '#include "\(MPSKernels\|CGFinchConversionSteps\).h"' "${HERE}/${name}/${name}.metal"; } > "${KERNELS}/${name}.metal"
    "${COMPILER}" "${KERNELS}/${name}.metal" -o "${KERNELS}/${name}.metallib"
}
# part NAME SOURCE...: one of the frameworks beside the core.
part() {
    local name="$1"
    shift
    kernels "${name}"
    "${FINCH_ROOT}/tools/build-small-framework.sh" "${INSIDE}/Frameworks/${name}.framework/Versions/A/${name}" "${VERSION}" 1 "com.apple.MetalPerformanceShaders.${name}" 1.0 \
        "${@/#/${HERE}/${name}/}" -- -framework Metal -framework Foundation -framework CoreGraphics "${CORE}" -Wl,-sectcreate,__TEXT,__metallib,"${KERNELS}/${name}.metallib"
    PARTS+=(-Wl,-reexport_library,"${WHOLE}/Frameworks/${name}.framework/Versions/A/${name}")
}
CORES=(MPSKernel.m MPSImage.m MPSMatrix.m MPSState.m)
if [[ -x "${COMPILER}" ]]; then
    kernels MPSCore
    CORES+=(MPSNDArray.m -- -framework Metal -framework Foundation -Wl,-sectcreate,__TEXT,__metallib,"${KERNELS}/MPSCore.metallib")
else
    CORES+=(-- -framework Metal -framework Foundation)
fi
(cd "${HERE}/MPSCore" && "${FINCH_ROOT}/tools/build-small-framework.sh" "${INSIDE}/Frameworks/MPSCore.framework/Versions/A/MPSCore" "${VERSION}" 1 com.apple.MetalPerformanceShaders.MPSCore 1.0 \
    "${CORES[@]/#MPS/${HERE}/MPSCore/MPS}")
if [[ -x "${COMPILER}" ]]; then
    part MPSImage MPSImageKernel.m MPSImageFilters.m MPSImageHistogram.m MPSImageMore.m MPSImageConversion.m
    part MPSMatrix MPSMatrixKernels.m MPSMatrixRandom.m
    # (The twister's parameters.)
    mkdir -p "${FINCH_ROOT}/build/root/usr/share/finch/licenses/mtgp"
    sed -n '/^\/\*$/,/^ \*\/$/p' "${HERE}/MPSMatrix/MPSTwisters.h" > "${FINCH_ROOT}/build/root/usr/share/finch/licenses/mtgp/LICENSE.txt"
else
    echo "MetalPerformanceShaders: only its core without arrays, as there is no compiler for the kernels (userland/Metal/clang.sh, then userland/Metal/build.sh)"
fi
"${FINCH_ROOT}/tools/build-small-framework.sh" "${INSIDE}/MetalPerformanceShaders" "${VERSION}" 1 com.apple.MetalPerformanceShaders.MetalPerformanceShaders 1.0 \
    "${HERE}/MetalPerformanceShaders.m" -- -framework Metal -framework Foundation "${PARTS[@]}"
ln -sfn Versions/Current/Frameworks "${WHOLE}/../../Frameworks"
