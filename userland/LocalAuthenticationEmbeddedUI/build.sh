#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# LocalAuthenticationEmbeddedUI.framework: Finch's (LocalAuthenticationEmbeddedUI.m).
#   userland/LocalAuthenticationEmbeddedUI/build.sh -> build/root/System/Library/Frameworks/LocalAuthenticationEmbeddedUI.framework
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OBJC_ARC=1 CFLAGS="-Wno-objc-designated-initializers" "${FINCH_ROOT}/tools/build-small-framework.sh" \
    /System/Library/Frameworks/LocalAuthenticationEmbeddedUI.framework/Versions/A/LocalAuthenticationEmbeddedUI 2005.100.186 1 \
    com.apple.LocalAuthenticationEmbeddedUI 1.0 "${FINCH_ROOT}/userland/LocalAuthenticationEmbeddedUI/LocalAuthenticationEmbeddedUI.m" -- \
    -framework AppKit -framework LocalAuthentication -framework Foundation
