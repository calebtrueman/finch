#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# MediaToolbox.framework: audio processing taps, which AVFoundation runs, and format names.
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="${FINCH_ROOT}/userland/MediaToolbox"
exec "${FINCH_ROOT}/tools/build-small-framework.sh" \
    /System/Library/Frameworks/MediaToolbox.framework/Versions/A/MediaToolbox \
    3305.24.5 1.0.0 com.apple.MediaToolbox 1.0 \
    "${HERE}/MTAudioProcessingTap.c" "${HERE}/MTFormatNames.c" \
    -- -framework CoreMedia -framework CoreFoundation
