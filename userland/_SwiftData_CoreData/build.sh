#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# _SwiftData_CoreData.framework: Core Data's model of a SwiftData schema (docs/design/SWIFTDATA.md).
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
exec "${FINCH_ROOT}/tools/build-swift-framework.sh" _SwiftData_CoreData 1 \
    "${FINCH_ROOT}/userland/_SwiftData_CoreData/_SwiftData_CoreData.swift" -- -framework CoreData -framework SwiftData
