#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# ForceFeedback: joysticks' and wheels' effects, through the plug-in a device's driver names.
#   userland/ForceFeedback/build.sh -> build/root/System/Library/Frameworks/ForceFeedback.framework
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
# (linked by the SDK's list of IOKit's exports: the plug-in calls are weak, so that the
# framework also loads with an IOKit that doesn't have them)
exec "${FINCH_ROOT}/tools/build-small-framework.sh" \
    /System/Library/Frameworks/ForceFeedback.framework/Versions/A/ForceFeedback 1.0.2 1 \
    com.apple.ForceFeedback 1.0.6 "${FINCH_ROOT}/userland/ForceFeedback/ForceFeedback.c" -- \
    "${SDKROOT}/System/Library/Frameworks/IOKit.framework/IOKit.tbd" -framework CoreFoundation
