#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Build Charts.framework: Swift Charts on SwiftUI's public API (docs/design/CHARTS.md).
set -euo pipefail
cd "$(dirname "$0")/../.."
exec tools/build-swift-framework.sh Charts 4.4.4 userland/Charts/*.swift -- -framework Foundation -framework SwiftUI -framework SwiftUICore -framework CoreGraphics -framework AppKit
