#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# CoreMediaIO: the camera system object for a machine without cameras, its sample buffer
# and stream clock helpers, and the classes a camera extension is written with.
#   userland/CoreMediaIO/build.sh -> build/root/System/Library/Frameworks/CoreMediaIO.framework
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="${FINCH_ROOT}/userland/CoreMediaIO"
OBJC_ARC=1 exec "${FINCH_ROOT}/tools/build-small-framework.sh" \
    /System/Library/Frameworks/CoreMediaIO.framework/Versions/A/CoreMediaIO 0 0 com.apple.CoreMediaIO 1000.0 \
    "${HERE}/CMIOHardware.m" "${HERE}/CMIOSampleBuffer.c" "${HERE}/CMIOStreamClock.c" \
    "${HERE}/CMIOExtensionValues.m" "${HERE}/CMIOExtensionProperties.m" "${HERE}/CMIOExtensionProvider.m" \
    -- -framework CoreMedia -framework CoreVideo -framework CoreFoundation -framework Foundation
