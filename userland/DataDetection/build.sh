#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# DataDetection.framework: links, addresses, dates, money, flights, parcels and more in text, over
# Foundation's NSDataDetector (DDMatch.m, DataDetection.swift). AppKit's pasteboard
# detection uses it.
#
#   userland/DataDetection/build.sh
#     -> build/root/System/Library/Frameworks/DataDetection.framework
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
exec "${FINCH_ROOT}/tools/build-swift-framework.sh" DataDetection 821.6 \
    "${FINCH_ROOT}/userland/DataDetection/DDMatch.m" "${FINCH_ROOT}/userland/DataDetection/DataDetection.swift" -- \
    -framework Foundation -framework CoreFoundation -lobjc
