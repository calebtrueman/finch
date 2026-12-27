#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# /usr/lib/libpmenergy.dylib and libpmsample.dylib: Finch's. Chromium programs link them.
#   userland/libpmenergy/build.sh -> build/root/usr/lib/libpm{energy,sample}.dylib
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="${FINCH_ROOT}/userland/libpmenergy"
# <net/ntstat.h>, the kernel's network statistics, is XNU's, with those it includes; the public
# SDK hasn't got them. The rest of XNU's headers would get in the SDK's way.
INCLUDE="${FINCH_ROOT}/build/libpmenergy/include"
for h in net/ntstat.h net/net_api_stats.h netinet/in_stat.h netinet/tcp.h netinet/tcp_private.h; do
    mkdir -p "$(dirname "${INCLUDE}/${h}")"
    cp "${FINCH_ROOT}/build/sdk/include/${h}" "${INCLUDE}/${h}"
done
"${FINCH_ROOT}/tools/build-small-framework.sh" /usr/lib/libpmenergy.dylib 2 1 - 1.0 \
    "${HERE}/pmenergy.c" -- -framework CoreFoundation -framework IOKit
CFLAGS="-I${INCLUDE}" "${FINCH_ROOT}/tools/build-small-framework.sh" /usr/lib/libpmsample.dylib 2 1 - 1.0 \
    "${HERE}/pmsample.c"
