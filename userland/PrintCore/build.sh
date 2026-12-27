#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# PrintCore.framework, inside ApplicationServices as Apple's is: Finch's (PrintCore.c).
#   userland/PrintCore/build.sh
#     -> build/root/System/Library/Frameworks/ApplicationServices.framework/Versions/A/Frameworks/PrintCore.framework
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="${FINCH_ROOT}/userland/PrintCore"
AS=/System/Library/Frameworks/ApplicationServices.framework
"${FINCH_ROOT}/tools/build-small-framework.sh" \
    "${AS}/Versions/A/Frameworks/PrintCore.framework/Versions/A/PrintCore" 1 1 com.apple.print.framework.PrintCore 18.0 \
    "${HERE}/PrintCore.c" \
    -- -Wl,-umbrella,ApplicationServices -framework CoreFoundation -framework CoreGraphics
ln -sfn Versions/Current/Frameworks "${FINCH_ROOT}/build/root${AS}/Frameworks"

# libcups takes its messages from here: CUPS's own translations (Apache 2.0).
CUPS="${FINCH_ROOT}/build/src/cups/cups"
[[ -d "${CUPS}/locale" ]] || { echo "missing cups (tools/fetch-src.sh cups)" >&2; exit 1; }
PC="${FINCH_ROOT}/build/root${AS}/Versions/A/Frameworks/PrintCore.framework"
"${HERE}/cups-strings.py" "${CUPS}/locale" "${PC}/Versions/A/Resources"
codesign -f -s - "${PC}" 2>/dev/null
