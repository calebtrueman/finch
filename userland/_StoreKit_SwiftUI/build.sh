#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# The store's views and modifiers for SwiftUI, with no store behind them (docs/design/STOREKIT.md).
# Needs userland/SwiftUI/build.sh and userland/StoreKit/build.sh.
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SWIFTUI_MODULES="${FINCH_ROOT}/build/obj/SwiftUI-pkg/build/arm64e-apple-macosx/release/Modules"
SWIFTUI_BUILD="${FINCH_ROOT}/build/obj/SwiftUI-pkg/build/arm64e-apple-macosx/release"
SWIFTUI_SRC="${FINCH_ROOT}/build/obj/SwiftUI-pkg/src/Sources"
CHECKOUTS="${FINCH_ROOT}/build/obj/SwiftUI-pkg/build/checkouts"
BRIDGE_FLAGS="-no-verify-emitted-module-interface -I ${SWIFTUI_MODULES} \
    -Xcc -fmodule-map-file=${SWIFTUI_BUILD}/COpenSwiftUI.build/module.modulemap -Xcc -I${SWIFTUI_SRC}/COpenSwiftUI \
    -Xcc -fmodule-map-file=${SWIFTUI_BUILD}/OpenObservationCxx.build/module.modulemap -Xcc -I${CHECKOUTS}/OpenObservation/Sources/OpenObservationCxx/include \
    -Xcc -fmodule-map-file=${CHECKOUTS}/Compute/Sources/ComputeCxx/include/module.modulemap -Xcc -I${CHECKOUTS}/Compute/Sources/ComputeCxx/include \
    -Xcc -fmodule-map-file=${CHECKOUTS}/OpenRenderBox/Sources/OpenRenderBoxCxx/include/module.modulemap -Xcc -I${CHECKOUTS}/OpenRenderBox/Sources/OpenRenderBoxCxx/include \
    -Xcc -fmodule-map-file=${CHECKOUTS}/OpenRenderBox/Sources/OpenRenderBoxShimsCxx/include/OpenRenderBox/module.modulemap -Xcc -I${CHECKOUTS}/OpenRenderBox/Sources/OpenRenderBoxShimsCxx/include/OpenRenderBox \
    -Xcc -fmodule-map-file=${CHECKOUTS}/Compute/Sources/Utilities/include/module.modulemap -Xcc -I${CHECKOUTS}/Compute/Sources/Utilities/include \
    -Xcc -fmodule-map-file=${CHECKOUTS}/Compute/Sources/Platform/include/module.modulemap -Xcc -I${CHECKOUTS}/Compute/Sources/Platform/include \
    -Xcc -fmodule-map-file=${SWIFTUI_SRC}/OpenSwiftUI_SPI/module.modulemap -Xcc -I${SWIFTUI_SRC}/OpenSwiftUI_SPI \
    -Xcc -fmodule-map-file=${CHECKOUTS}/swift-numerics/Sources/_NumericsShims/include/module.modulemap -Xcc -I${CHECKOUTS}/swift-numerics/Sources/_NumericsShims/include"
HERE="${FINCH_ROOT}/userland/_StoreKit_SwiftUI"
FINCH_SWIFT_FLAGS="${BRIDGE_FLAGS}" "${FINCH_ROOT}/tools/build-swift-framework.sh" _StoreKit_SwiftUI 815.4.22 \
    "${HERE}"/{Products.swift,Subscriptions.swift} -- -framework SwiftUI -framework SwiftUICore -framework StoreKit
