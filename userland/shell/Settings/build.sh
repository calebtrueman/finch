#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Build Settings.app (docs/design/FIELDWORK.md, "Settings").
#   userland/shell/Settings/build.sh -> build/root/System/Applications/Settings.app
#   userland/shell/Settings/build.sh SYSTEM.M PROGRAM -> the program alone, with a test's file in place of System.m
set -euo pipefail
SYSTEM="${1:-$(dirname "$0")/System.m}"
PROGRAM="${2:-}"
HERE="$(cd "$(dirname "$0")" && pwd)"
FINCH_ROOT="$(cd "${HERE}/../../.." && pwd)"
ROOT="${FINCH_ROOT}/build/root"
APP="${ROOT}/System/Applications/Settings.app"
OBJ="${FINCH_ROOT}/build/obj/Settings"
# (Finch's own libraries, for what is private on macOS)
compile() {
    xcrun -sdk macosx clang -arch arm64e -mmacosx-version-min=26.0 -O2 -fobjc-arc -Wall -Wextra -Werror \
        -Wno-unused-parameter -Wno-deprecated-declarations -I "${HERE}" -o "$1" "${HERE}"/{main,Parts,Appearance,Keyboard,Sound,Apps,Network,Accounts}.m "${SYSTEM}" \
        -framework Cocoa -framework Carbon -framework CoreAudio -framework Security -framework SystemConfiguration -framework OpenDirectory \
        "${ROOT}/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight" \
        "${ROOT}/System/Library/Frameworks/ApplicationServices.framework/Versions/A/Frameworks/HIServices.framework/HIServices"
}
if [[ -n "${PROGRAM}" ]]; then
    compile "${PROGRAM}"
    exit
fi
rm -rf "${APP}" "${OBJ}" && mkdir -p "${APP}/Contents/MacOS" "${APP}/Contents/Resources" "${OBJ}/Settings.iconset"
compile "${APP}/Contents/MacOS/Settings"
xcrun -sdk macosx clang -O1 -Wall -Wextra -Werror -DART=FinchArtDial -o "${OBJ}/mkicon" "${HERE}/../Files/mkicon.c" -framework CoreGraphics -framework ImageIO -framework CoreFoundation
"${OBJ}/mkicon" "${OBJ}/Settings.iconset"
iconutil -c icns -o "${APP}/Contents/Resources/Settings.icns" "${OBJ}/Settings.iconset"
cp "${HERE}/Info.plist" "${APP}/Contents/Info.plist"
printf 'APPL????' > "${APP}/Contents/PkgInfo"
codesign -f -s - "${APP}" 2>/dev/null
echo "built ${APP#"${FINCH_ROOT}/"}"
