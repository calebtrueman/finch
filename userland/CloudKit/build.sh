#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# CloudKit records, sharing, subscriptions, sync state and no-account callbacks; its Swift half
# is Swift 5.2.5's open overlay and Finch's results, async calls and sync engine.
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="${FINCH_ROOT}/userland/CloudKit"
ROOT="${FINCH_ROOT}/build/root"
SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
HEADERS="${SDKROOT}/System/Library/Frameworks/CloudKit.framework/Headers"
OLD52="${FINCH_ROOT}/build/src/swift-darwin-overlays-5.2.5/stdlib/public/Darwin/CloudKit"
GENERATED="${FINCH_ROOT}/build/generated/CloudKitProperties_Generated.m"

[[ -f "${HEADERS}/CloudKit.h" ]] || { echo "CloudKit SDK headers are missing" >&2; exit 1; }
for dependency in Foundation CoreFoundation; do
    [[ -f "${ROOT}/System/Library/Frameworks/${dependency}.framework/${dependency}" ]] || {
        echo "build ${dependency} first" >&2
        exit 1
    }
done

python3 "${HERE}/generate-properties.py" "${HEADERS}" "${GENERATED}"
# Import CloudKit and Foundation's public SDK modules while compiling the overlay.
# Finch's frameworks stay off the compile's search path: their runtime images have
# no headers and would hide the SDK's (linking still finds them).
FINCH_SWIFT_FLAGS="-F${SDKROOT}/System/Library/Frameworks -Xcc -F${SDKROOT}/System/Library/Frameworks" \
FINCH_OBJC_FLAGS="-fobjc-weak -Wno-deprecated-declarations -Wno-incomplete-implementation -Wno-protocol -Wno-nullability -Wno-objc-protocol-method-implementation" \
    "${FINCH_ROOT}/tools/build-swift-framework.sh" CloudKit 2350.34 \
    "${OLD52}"/{CKError,CKFetchRecordZoneChangesOperation,CKRecord,CKRecordValue,CKRecordZone_ID,CKRecord_ID}.swift \
    "${OLD52}"/{CKShare,CKSubscription_NotificationInfo,DefaultParameters,TypealiasStrings}.swift \
    "${HERE}/CloudKitValues.swift" \
    "${HERE}/CloudKitResults.swift" \
    "${HERE}/CloudKitDatabases.swift" \
    "${HERE}/CloudKitSync.swift" \
    "${HERE}/CloudKitConstants.m" \
    "${HERE}/CloudKitModels.m" \
    "${HERE}/CloudKitRecordValues.m" \
    "${HERE}/CloudKitOperations.m" \
    "${HERE}/CloudKitClient.m" \
    "${HERE}/CloudKitSharing.m" \
    "${HERE}/CloudKitSyncEngine.m" \
    "${GENERATED}" \
    -- -framework Foundation -framework CoreFoundation -weak_framework CoreLocation
