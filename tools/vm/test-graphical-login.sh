#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# The graphical login on a new system (tools/vm/graphical-login.exp): the first account made in
# the login window, a refused password, a login with its launchd domain, console user and desktop,
# another user kept off the screen, the lock, log out, and shut down from the launcher; then a second boot
# that logs in again and restarts. The window server draws on no display (finch_display=headless); a
# program in the guest types and clicks (userland/tests/login-driver.c). To look at the same
# thing: tools/vm/desktop.sh --login. Uses a fresh copy of the new-system data disk. Build the
# images first:
#
#   tools/vm/mkramdisk.sh && tools/vm/mkpersistent.sh && tools/vm/test-graphical-login.sh
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
out="${root}/build/vm-persistent"
[[ -f "${out}/data-new-system-empty.img" ]] || { echo "no new-system disk; run tools/vm/mkpersistent.sh" >&2; exit 2; }
disk="${out}/test-graphical-login.img"
rm -f "${disk}"
cp -c "${out}/data-new-system-empty.img" "${disk}"
export FINCH_DATA_IMAGE="${disk}"
cd "${root}"
tools/vm/with-vm-lock.sh expect tools/vm/graphical-login.exp first < /dev/null
tools/vm/with-vm-lock.sh expect tools/vm/graphical-login.exp again < /dev/null
rm -f "${disk}"
echo "graphical login: first account, login, log out, shut down, and a login after it passed"
