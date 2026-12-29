#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Build Settings.app (docs/design/FIELDWORK.md, "Settings").
#   userland/shell/Settings/build.sh -> build/root/System/Applications/Settings.app
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
FINCH_ROOT="$(cd "${HERE}/../../.." && pwd)"
ROOT="${FINCH_ROOT}/build/root"
APP="${ROOT}/System/Applications/Settings.app"
OBJ="${FINCH_ROOT}/build/obj/Settings"
rm -rf "${APP}" "${OBJ}" && mkdir -p "${APP}/Contents/MacOS" "${APP}/Contents/Resources" "${OBJ}/Settings.iconset"
# (Finch's own libraries, for what is private on macOS)
xcrun -sdk macosx clang -arch arm64e -mmacosx-version-min=26.0 -O2 -fobjc-arc -Wall -Wextra -Werror \
    -Wno-unused-parameter -Wno-deprecated-declarations -o "${APP}/Contents/MacOS/Settings" "${HERE}"/{main,Parts,Appearance,Keyboard,Sound,Apps}.m \
    -framework Cocoa -framework Carbon -framework CoreAudio \
    "${ROOT}/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight" \
    "${ROOT}/System/Library/Frameworks/ApplicationServices.framework/Versions/A/Frameworks/HIServices.framework/HIServices"
xcrun -sdk macosx clang -O1 -Wall -Wextra -Werror -DART=FinchArtDial -o "${OBJ}/mkicon" "${HERE}/../Files/mkicon.c" -framework CoreGraphics -framework ImageIO -framework CoreFoundation
"${OBJ}/mkicon" "${OBJ}/Settings.iconset"
iconutil -c icns -o "${APP}/Contents/Resources/Settings.icns" "${OBJ}/Settings.iconset"
cp "${HERE}/Info.plist" "${APP}/Contents/Info.plist"
printf 'APPL????' > "${APP}/Contents/PkgInfo"
codesign -f -s - "${APP}" 2>/dev/null
echo "built ${APP#"${FINCH_ROOT}/"}"
