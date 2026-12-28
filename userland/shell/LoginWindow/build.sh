#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Build loginwindow.app, the login window and the keeper of graphical logins (docs/design/FIELDWORK.md).
#   userland/shell/LoginWindow/build.sh -> build/root/System/Library/CoreServices/loginwindow.app
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
FINCH_ROOT="$(cd "${HERE}/../../.." && pwd)"
ROOT="${FINCH_ROOT}/build/root"
APP="${ROOT}/System/Library/CoreServices/loginwindow.app"
rm -rf "${APP}" && mkdir -p "${APP}/Contents/MacOS" "${APP}/Contents/Resources"
xcrun -sdk macosx clang -arch arm64e -mmacosx-version-min=26.0 -O2 -fobjc-arc -Wall -Wextra -Werror \
    -Wno-unused-parameter -Wno-deprecated-declarations -I"${FINCH_ROOT}/userland/account-tools" \
    -idirafter "${FINCH_ROOT}/build/src/OpenPAM/openpam/include" \
    -o "${APP}/Contents/MacOS/loginwindow" "${HERE}"/{main,system,LoginWindow,SecretField}.m \
    "${FINCH_ROOT}/userland/finch-setup/first_account.c" -framework Cocoa -framework Carbon \
    -Wl,-F"${ROOT}/System/Library/Frameworks" -framework SystemConfiguration \
    -L"${ROOT}/usr/lib/system" -lfinchaccount -L"${ROOT}/usr/lib" -lpam -lbsm -Wl,-U,_reboot3 -Wl,-U,_xpc_dictionary_set_mach_send \
    "${ROOT}/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics"
cp "${HERE}/Info.plist" "${APP}/Contents/Info.plist"
# the Finch mark (branding/ui, made by tools/mkbrand.py)
cp "${FINCH_ROOT}"/branding/ui/wordmark*.png "${APP}/Contents/Resources/"
printf 'APPL????' > "${APP}/Contents/PkgInfo"
codesign -f -s - "${APP}" 2>/dev/null
echo "built ${APP#"${FINCH_ROOT}/"}"
