#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# GameKit.framework: Finch's. Its types as macOS's, and the answers of a Mac on which nobody has
# signed in to Game Center (docs/design/GAMEKIT.md, which also lists what isn't there).
#   userland/GameKit/build.sh -> build/root/System/Library/Frameworks/GameKit.framework
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="${FINCH_ROOT}/userland/GameKit"
SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
# What is missing is left out, not stubbed: the compiler needn't say so.
FINCH_SWIFT_FLAGS="-F${SDKROOT}/System/Library/Frameworks -Xcc -F${SDKROOT}/System/Library/Frameworks" \
FINCH_OBJC_ARC=1 FINCH_OBJC_FLAGS="-fobjc-weak -Wno-deprecated-declarations -Wno-deprecated-implementations -Wno-incomplete-implementation -Wno-protocol -Wno-nullability -Wno-nullability-completeness -Wno-nonnull -Wno-objc-property-implementation -Wno-objc-designated-initializers -Wno-objc-protocol-method-implementation" \
    "${FINCH_ROOT}/tools/build-swift-framework.sh" GameKit 820.4.21 \
    "${HERE}"/{GameKit.swift,GKRecords.m,GKPlayer.m,GKScores.m,GKMatches.m,GKControllers.m} \
    -- -framework Foundation -framework CoreFoundation -framework AppKit -framework SystemConfiguration
