#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# StoreKit.framework: Finch's. No App Store: payments aren't allowed, requests fail, and nothing is
# ever reported as bought (docs/design/STOREKIT.md). SKConstants.m has Apple's values.
#   userland/StoreKit/build.sh -> build/root/System/Library/Frameworks/StoreKit.framework
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="${FINCH_ROOT}/userland/StoreKit"
FINCH_OBJC_ARC=1 FINCH_OBJC_FLAGS="-Wno-incomplete-implementation -Wno-deprecated-implementations -Wno-deprecated-declarations -Wno-nonnull" \
    "${FINCH_ROOT}/tools/build-swift-framework.sh" StoreKit 815.4.22 \
    "${HERE}"/{Values.swift,Store.swift,SKConstants.m,StoreKit.m} \
    -- -framework Foundation -framework CoreFoundation -framework AppKit -framework CryptoKit
