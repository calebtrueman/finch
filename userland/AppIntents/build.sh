#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# AppIntents.framework: Finch's, to Apple's interface. The declarations that come in families
# (typed initializers, units, schema names, builders by number) are written by
# gen-declarations.py from the SDK's module interface.
#
#   userland/AppIntents/build.sh -> build/root/System/Library/Frameworks/AppIntents.framework
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="${FINCH_ROOT}/userland/AppIntents"
SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
GENERATED="${FINCH_ROOT}/build/obj/AppIntents-generated"
mkdir -p "${GENERATED}"
python3 "${HERE}/gen-declarations.py" \
    "${SDKROOT}/System/Library/Frameworks/AppIntents.framework/Modules/AppIntents.swiftmodule/arm64e-apple-macos.swiftinterface" \
    > "${GENERATED}/Generated.swift"
SOURCES=("${HERE}"/{AppIntents,Parameters,Values,Queries,Results,Summaries,Actions,Shortcuts,Schemas,System}.swift "${GENERATED}/Generated.swift")
"${FINCH_ROOT}/tools/build-swift-framework.sh" AppIntents 1 "${SOURCES[@]}" -- \
    -framework Foundation -framework CoreGraphics -framework CoreSpotlight -framework UniformTypeIdentifiers \
    -framework CoreLocation -framework ExtensionFoundation -Wl,-reexport_framework,RelevanceKit
xcrun swiftc -target arm64e-apple-macos26.0 -sdk "${SDKROOT}" -swift-version 5 -O \
    -parse-as-library -enable-library-evolution -emit-module -module-name AppIntents \
    -emit-module-path "${FINCH_ROOT}/build/obj/AppIntents/AppIntents.swiftmodule" \
    "${SOURCES[@]}"
