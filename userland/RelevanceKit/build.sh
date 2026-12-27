#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# RelevanceKit.framework: Finch's, in Swift, to Apple's interface
# (RelevanceKit.swift). Built with library evolution, as Apple's is.
#
#   userland/RelevanceKit/build.sh
#     -> build/root/System/Library/Frameworks/RelevanceKit.framework
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
exec "${FINCH_ROOT}/tools/build-swift-framework.sh" RelevanceKit 110 \
    "${FINCH_ROOT}/userland/RelevanceKit/RelevanceKit.swift" -- -framework Foundation -framework CoreLocation
