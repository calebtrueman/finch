#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# SpeechSynthesis.framework, inside ApplicationServices as Apple's is: Finch's (SpeechSynthesis.c).
#   userland/SpeechSynthesis/build.sh
#     -> build/root/System/Library/Frameworks/ApplicationServices.framework/Versions/A/Frameworks/SpeechSynthesis.framework
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
"${FINCH_ROOT}/tools/build-small-framework.sh" \
    /System/Library/Frameworks/ApplicationServices.framework/Versions/A/Frameworks/SpeechSynthesis.framework/Versions/A/SpeechSynthesis \
    1 1 com.apple.speech.synthesis.framework 9.2.22 \
    "${FINCH_ROOT}/userland/SpeechSynthesis/SpeechSynthesis.c" \
    -- -Wl,-umbrella,ApplicationServices -framework CoreFoundation
