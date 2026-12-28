#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# MetricKit.framework: Finch's (docs/design/SMALL-FRAMEWORKS.md).
#   userland/MetricKit/build.sh -> build/root/System/Library/Frameworks/MetricKit.framework
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="${FINCH_ROOT}/userland/MetricKit"
SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
FINCH_SWIFT_FLAGS="-F${SDKROOT}/System/Library/Frameworks -Xcc -F${SDKROOT}/System/Library/Frameworks" \
FINCH_OBJC_ARC=1 FINCH_OBJC_FLAGS="-fobjc-weak -Wno-deprecated-declarations -Wno-deprecated-implementations -Wno-nullability -Wno-nullability-completeness -Wno-nonnull" \
    "${FINCH_ROOT}/tools/build-swift-framework.sh" MetricKit 297.101.1 \
    "${HERE}"/{MetricKit.swift,MXPayloads.m,MXMetricManager.m} -- -framework Foundation -framework CoreFoundation
# (what Swift apps built for older systems link)
ln -sfn ../../../System/Library/Frameworks/MetricKit.framework/Versions/A/MetricKit "${FINCH_ROOT}/build/root/usr/lib/swift/libswiftMetricKit.dylib"
