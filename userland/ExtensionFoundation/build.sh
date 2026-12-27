#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# ExtensionFoundation.framework: Finch's, in Swift, to Apple's interface
# (ExtensionFoundation.swift). Built with library evolution, as Apple's is.
#
#   userland/ExtensionFoundation/build.sh
#     -> build/root/System/Library/Frameworks/ExtensionFoundation.framework
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
exec "${FINCH_ROOT}/tools/build-swift-framework.sh" ExtensionFoundation 264.4.8 \
    "${FINCH_ROOT}/userland/ExtensionFoundation/ExtensionFoundation.swift" -- -framework Foundation
