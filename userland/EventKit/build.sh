#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# EventKit.framework: Finch's. The user's calendars and reminders in Finch's own store
# (EKEventStore.m), their objects (EKObjects.m), recurrence rules and the dates they make
# (EKRecurrence.m) and the question whether a program may use them (EKAccess.m).
# EventKit.swift is the Swift half, which Apple's framework carries too.
#   userland/EventKit/build.sh -> build/root/System/Library/Frameworks/EventKit.framework
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="${FINCH_ROOT}/userland/EventKit"
OBJ="${FINCH_ROOT}/build/obj/EventKit-swift"
SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
rm -rf "${OBJ}" && mkdir -p "${OBJ}"
"$(xcrun -f swiftc)" -c -wmo -module-name EventKit -import-underlying-module -parse-as-library \
    -enable-library-evolution -target arm64e-apple-macos26.0 -sdk "${SDKROOT}" -Xfrontend -disable-autolink-framework -Xfrontend CoreLocation \
    -swift-version 6 -O "${HERE}/EventKit.swift" -o "${OBJ}/EventKit-swift.o"
OBJC_ARC=1 CFLAGS="-Wno-incomplete-implementation -Wno-objc-designated-initializers -Wno-objc-property-implementation" \
    "${FINCH_ROOT}/tools/build-small-framework.sh" \
    /System/Library/Frameworks/EventKit.framework/Versions/A/EventKit 1934.4.8 1 com.apple.eventkit 3.0 \
    "${HERE}/EKRecurrence.m" "${HERE}/EKObjects.m" "${HERE}/EKAccess.m" "${HERE}/EKVirtualConference.m" "${HERE}/EKEventStore.m" \
    -- "${OBJ}/EventKit-swift.o" -L"${SDKROOT}/usr/lib/swift" -framework Foundation -framework CoreFoundation -framework CoreGraphics -framework CoreLocation
