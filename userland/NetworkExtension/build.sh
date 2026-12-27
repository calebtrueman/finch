#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# NetworkExtension.framework: Finch's. The settings of VPNs, with macOS's coding, copying and checks;
# nothing keeps or runs a configuration (docs/design/NETWORK.md). Providers are left out.
#   userland/NetworkExtension/build.sh -> build/root/System/Library/Frameworks/NetworkExtension.framework
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="${FINCH_ROOT}/userland/NetworkExtension"
OBJC_ARC=1 "${FINCH_ROOT}/tools/build-small-framework.sh" \
    /System/Library/Frameworks/NetworkExtension.framework/Versions/A/NetworkExtension 1 1 com.apple.NetworkExtension 1.0 \
    "${HERE}/NESettings.m" "${HERE}/NEVPNProtocol.m" "${HERE}/NEOnDemandRule.m" "${HERE}/NENetworkSettings.m" "${HERE}/NEVPNManager.m" \
    -- -Wl,-reexport_framework,Network -framework Foundation -framework CoreFoundation
