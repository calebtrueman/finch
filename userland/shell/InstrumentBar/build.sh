#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Build InstrumentBar.app, the ends of the bar along the top of the screen (docs/design/FIELDWORK.md).
#   userland/shell/InstrumentBar/build.sh -> build/root/System/Library/CoreServices/InstrumentBar.app
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
FINCH_ROOT="$(cd "${HERE}/../../.." && pwd)"
APP="${FINCH_ROOT}/build/root/System/Library/CoreServices/InstrumentBar.app"
rm -rf "${APP}" && mkdir -p "${APP}/Contents/MacOS" "${APP}/Contents/Resources"
xcrun -sdk macosx clang -arch arm64e -mmacosx-version-min=26.0 -O2 -fobjc-arc -Wall -Wextra -Werror \
    -Wno-unused-parameter -o "${APP}/Contents/MacOS/InstrumentBar" "${HERE}/main.m" "${HERE}/Session.m" -framework Cocoa -framework Carbon -framework IOKit -framework SystemConfiguration \
    "${FINCH_ROOT}/build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics"
cp "${HERE}/Info.plist" "${APP}/Contents/Info.plist"
# the Finch mark (branding/ui, made by tools/mkbrand.py)
cp "${FINCH_ROOT}"/branding/ui/{wordmark,symbol}*.png "${APP}/Contents/Resources/"
printf 'APPL????' > "${APP}/Contents/PkgInfo"
codesign -f -s - "${APP}" 2>/dev/null
echo "built ${APP#"${FINCH_ROOT}/"}"
