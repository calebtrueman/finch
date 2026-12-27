#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# SafariServices: a Mac where Safari has no extensions, content blockers or universal links.
#   userland/SafariServices/build.sh -> build/root/System/Library/Frameworks/SafariServices.framework
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="${FINCH_ROOT}/userland/SafariServices"
OBJC_ARC=1 exec "${FINCH_ROOT}/tools/build-small-framework.sh" \
    /System/Library/Frameworks/SafariServices.framework/Versions/A/SafariServices 624.1.16 535 \
    com.apple.SafariServices.framework 21624 \
    "${HERE}/SFExtensions.m" "${HERE}/SFPages.m" "${HERE}/SFUniversalLink.m" \
    -- -framework AppKit -framework Foundation
