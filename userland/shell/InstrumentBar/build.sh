#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Build InstrumentBar.app, the ends of the bar along the top of the screen (docs/design/FIELDWORK.md).
#   userland/shell/InstrumentBar/build.sh -> build/root/System/Library/CoreServices/InstrumentBar.app
#   userland/shell/InstrumentBar/build.sh FILE.c PROGRAM -> only its program, for a test, with FILE.c linked in
#       (functions that it defines stand in for the system's)
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
FINCH_ROOT="$(cd "${HERE}/../../.." && pwd)"
APP="${FINCH_ROOT}/build/root/System/Library/CoreServices/InstrumentBar.app"
program() { # OUTPUT [MORE SOURCES]
    xcrun -sdk macosx clang -arch arm64e -mmacosx-version-min=26.0 -O2 -fobjc-arc -Wall -Wextra -Werror \
        -Wno-unused-parameter -o "$@" "${HERE}/main.m" "${HERE}/Session.m" -framework Cocoa -framework Carbon -framework IOKit -framework SystemConfiguration \
        "${FINCH_ROOT}/build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics"
}
if [[ $# -eq 2 ]]; then
    program "$2" "$1"
    exit
fi
rm -rf "${APP}" && mkdir -p "${APP}/Contents/MacOS" "${APP}/Contents/Resources"
program "${APP}/Contents/MacOS/InstrumentBar"
cp "${HERE}/Info.plist" "${APP}/Contents/Info.plist"
# the Finch mark (branding/ui, made by tools/mkbrand.py)
cp "${FINCH_ROOT}"/branding/ui/{wordmark,symbol}*.png "${APP}/Contents/Resources/"
printf 'APPL????' > "${APP}/Contents/PkgInfo"
codesign -f -s - "${APP}" 2>/dev/null
echo "built ${APP#"${FINCH_ROOT}/"}"
