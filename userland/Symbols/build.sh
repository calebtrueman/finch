#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Symbols.framework: Finch's symbol effects, to Apple's ABI. The Objective-C classes
# (NSSymbolEffect.m) and the Swift types (Symbols.swift) are values only; AppKit draws them.
#
#   userland/Symbols/build.sh
#     -> build/root/System/Library/Frameworks/Symbols.framework
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
exec "${FINCH_ROOT}/tools/build-swift-framework.sh" Symbols 190.4 \
    "${FINCH_ROOT}/userland/Symbols/NSSymbolEffect.m" "${FINCH_ROOT}/userland/Symbols/Symbols.swift" -- \
    -framework Foundation -framework CoreFoundation -lobjc
