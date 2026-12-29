#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# dirhelper in the VM: a user who isn't root gets folders of their own in /var/folders, two processes that ask at once
# get the same ones. (WebKit's processes don't start without them.)
# Build the current image first (tools/vm/mkramdisk.sh).
set -euo pipefail
cd "$(dirname "$0")/../.."
log=build/vm-dirhelper.log
# (the shell in the VM takes a line at a time: what is asked is short, and judged here)
tools/vm/with-vm-lock.sh expect tools/vm/smoke.exp \
    "echo 'getconf DARWIN_USER_CACHE_DIR' > /tmp/c; echo 'getconf DARWIN_USER_TEMP_DIR' > /tmp/t; echo 'getconf DARWIN_USER_DIR' > /tmp/d" \
    "su finchtest -c 'sh /tmp/c > /tmp/c1 & sh /tmp/c > /tmp/c2; wait'; [ -s /tmp/c1 ] && [ \"\$(cat /tmp/c1)\" = \"\$(cat /tmp/c2)\" ]" \
    "d=\$(su finchtest -c 'sh /tmp/d'); stat -f 'MADE %Sp %u:%g' \$d/../.. \$d/.. \$d \$d/../T \$d/../C" \
    "su finchtest -c 'sh /tmp/t; touch \$(sh /tmp/t)mine' && echo MADE a file" \
    "ls -A \$d/../.. | wc -l" \
    > "${log}" 2>&1 < /dev/null || { echo "failed: see ${log}" >&2; exit 1; }
tr -d '\r' < "${log}" | grep -a '^MADE' | tee build/vm-dirhelper.txt | diff - <(cat <<'WANT'
MADE drwxr-xr-x 0:0
MADE drwxr-xr-x 501:20
MADE drwxr-xr-x 501:20
MADE drwx------ 501:20
MADE drwx------ 501:20
MADE a file
WANT
) || { echo "users' folders aren't as they should be" >&2; exit 1; }
echo "dirhelper: ok"
