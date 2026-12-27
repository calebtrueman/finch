#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# CoreAudio.framework: Finch's, over its audio server (docs/design/AUDIO.md): the object and
# property API (AudioHardware.c), IO with devices (HALDevice.c), the connection (HALConnection.c).
#   userland/CoreAudio/build.sh -> build/root/System/Library/Frameworks/CoreAudio.framework
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
exec "${FINCH_ROOT}/tools/build-small-framework.sh" \
    /System/Library/Frameworks/CoreAudio.framework/Versions/A/CoreAudio 1 1 com.apple.audio.CoreAudio 5.0 \
    "${FINCH_ROOT}/userland/CoreAudio/AudioHardware.c" "${FINCH_ROOT}/userland/CoreAudio/HALConnection.c" \
    "${FINCH_ROOT}/userland/CoreAudio/HALDevice.c" \
    "${FINCH_ROOT}/userland/CoreAudio/CATapDescription.m" -- -framework Foundation -framework CoreFoundation
