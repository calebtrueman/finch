#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# SwiftData.framework: Finch's, to Apple's interface, on Core Data (docs/design/SWIFTDATA.md).
#
#   userland/SwiftData/build.sh -> build/root/System/Library/Frameworks/SwiftData.framework
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
exec "${FINCH_ROOT}/tools/build-swift-framework.sh" SwiftData 1 "${FINCH_ROOT}"/userland/SwiftData/*.swift -- \
    -framework CoreData -framework Foundation
