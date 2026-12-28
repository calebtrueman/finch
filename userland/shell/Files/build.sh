#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Build Files.app, the file manager (docs/design/FIELDWORK.md, "Files").
#   userland/shell/Files/build.sh -> build/root/System/Applications/Files.app
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
FINCH_ROOT="$(cd "${HERE}/../../.." && pwd)"
APP="${FINCH_ROOT}/build/root/System/Applications/Files.app"
OBJ="${FINCH_ROOT}/build/obj/Files"
rm -rf "${APP}" "${OBJ}" && mkdir -p "${APP}/Contents/MacOS" "${APP}/Contents/Resources" "${OBJ}/Files.iconset"
xcrun -sdk macosx clang -arch arm64e -mmacosx-version-min=26.0 -O2 -fobjc-arc -Wall -Wextra -Werror \
    -Wno-unused-parameter -Wno-deprecated-declarations -o "${APP}/Contents/MacOS/Files" "${HERE}"/{main,Browser,Parts,Item,Work,Info,Ask,Desktop}.m \
    -framework Cocoa -framework Carbon -framework QuickLookUI -framework QuickLookThumbnailing -framework UniformTypeIdentifiers
xcrun -sdk macosx clang -O1 -Wall -Wextra -Werror -o "${OBJ}/mkicon" "${HERE}/mkicon.c" -framework CoreGraphics -framework ImageIO -framework CoreFoundation
"${OBJ}/mkicon" "${OBJ}/Files.iconset"
iconutil -c icns -o "${APP}/Contents/Resources/Files.icns" "${OBJ}/Files.iconset"
cp "${HERE}/Info.plist" "${APP}/Contents/Info.plist"
printf 'APPL????' > "${APP}/Contents/PkgInfo"
codesign -f -s - "${APP}" 2>/dev/null
echo "built ${APP#"${FINCH_ROOT}/"}"
