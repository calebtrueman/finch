#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# CoreHaptics: haptic patterns as objects, dictionaries and AHAP files; the engine answers
# as Apple's does on a Mac, which has no haptic hardware for it.
#   userland/CoreHaptics/build.sh -> build/root/System/Library/Frameworks/CoreHaptics.framework
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="${FINCH_ROOT}/userland/CoreHaptics"
OBJC_ARC=1 exec "${FINCH_ROOT}/tools/build-small-framework.sh" \
    /System/Library/Frameworks/CoreHaptics.framework/Versions/A/CoreHaptics 1 1 com.apple.CoreHaptics 1.0 \
    "${HERE}/CHConstants.m" "${HERE}/CHHapticEvent.m" "${HERE}/CHHapticPattern.m" "${HERE}/CHHapticEngine.m" \
    -- -framework AudioToolbox -framework Foundation
