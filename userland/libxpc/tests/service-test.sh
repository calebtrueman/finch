#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Build and run service-test.c: finch-init's XPC services on the host.
#
#   service-test.sh DIR LIBDIR FLAG...     (LIBDIR has libxpc-finch.dylib)
#
# finch-xpc-multi-test runs twice, with Apple's libxpc and launchd and with Finch's
# libxpc and finch-init's code, and must print the same but for the first line.
# (On Apple's side its services belong to the client process: they end with it.)
set -euo pipefail
cd "$(dirname "$0")/../../tests"
OUT="$1"; LIB="$2"; shift 2
rm -rf "${OUT}"
mkdir -p "${OUT}/apple" "${OUT}/finch"
# (code runs from where it's really at: finch-init resolves paths)
OUT="$(cd "${OUT}" && pwd -P)"
FLAGS=(-arch arm64 -mmacosx-version-min=26.0 -O1 -g)
FINCH=("$@" -L"${LIB}" -lxpc-finch -lobjc -Wl,-rpath,"${LIB}")
quiet() { "$@" 2>&1 | grep -v 'replacing existing signature' || true; return "${PIPESTATUS[0]}"; }
quiet ./apps/FinchXPCMulti/build.sh "${OUT}/apple" "${FLAGS[@]}"
quiet ./apps/FinchXPCMulti/build.sh "${OUT}/finch" "${FLAGS[@]}" "${FINCH[@]}"
xcrun -sdk macosx clang "${FLAGS[@]}" -fblocks -Wall -DJOBS_TESTING -Wno-deprecated-declarations \
    ../libxpc/tests/service-test.c ../finch-init/{services,jobs,triggers,bootstrapd}.c "${FINCH[@]}" -o "${OUT}/service-test"
HOSTILE="${OUT}/finch/Hostile.app/Contents"
mkdir -p "${HOSTILE}/MacOS" "${HOSTILE}/XPCServices/own.xpc/Contents/MacOS"
cp "${OUT}/service-test" "${HOSTILE}/MacOS/hostile"
cp "${OUT}/service-test" "${OUT}/finch/FinchXPCMulti.app/Contents/MacOS/idle"
# a service shared between the user's processes (never on Apple's side: launchd keeps those)
SHARED="${HOSTILE}/XPCServices/org.finch.test.multi.user.xpc/Contents"
cp -R "${OUT}/finch/FinchXPCMulti.app/Contents/XPCServices/org.finch.test.multi.plain.xpc" "${SHARED%/Contents}"
plutil -replace CFBundleIdentifier -string org.finch.test.multi.user "${SHARED}/Info.plist"
plutil -replace XPCService.ServiceType -string User "${SHARED}/Info.plist"
quiet codesign -f -s - "${SHARED%/Contents}"

"${OUT}/service-test" "${OUT}/finch"
"${OUT}/apple/FinchXPCMulti.app/Contents/MacOS/FinchXPCMulti" > "${OUT}/apple/multi.out"
if diff <(tail -n +2 "${OUT}/apple/multi.out") <(tail -n +2 "${OUT}/finch/multi.out"); then
    echo "PASSED: finch-xpc-multi-test prints the same with Apple's libxpc and launchd"
else
    echo "FAILED: finch-xpc-multi-test differs from Apple's (<)"
    exit 1
fi
