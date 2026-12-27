#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# /usr/lib/libAccessibility.dylib: Finch's (Accessibility.c).
#   userland/libAccessibility/build.sh -> build/root/usr/lib/libAccessibility.dylib
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
exec "${FINCH_ROOT}/tools/build-small-framework.sh" /usr/lib/libAccessibility.dylib 1 1 - 1.0 \
    "${FINCH_ROOT}/userland/libAccessibility/Accessibility.c" -- -framework CoreFoundation
