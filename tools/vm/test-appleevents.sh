#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Apple events between processes in the VM, through the system's finch-appleeventsd: the
# comparison test against its own expectations, the same processes and app as on the host
# (finch-appleevents-finch-test WINDOWSERVER system), and open.
#
#   tools/vm/mkramdisk.sh && tools/vm/test-appleevents.sh
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$root"
exec tools/vm/with-vm-lock.sh expect tools/vm/smoke.exp \
    "finch-appleevents-test | grep -q 'dies: -609, reply none'" \
    "launchctl list | grep -q org.finch.appleeventsd" \
    "finch-appleevents-finch-test /usr/libexec/finch-windowserver system > /tmp/ae.txt; cat /tmp/ae.txt; [ \"\$(cksum < /tmp/ae.txt)\" = \"$(cksum < userland/tests/appleevents-finch-test.expected)\" ]" \
    "(open -b org.finch.nosuch 2>&1 || true) | grep -q 'Unable to find application'"
