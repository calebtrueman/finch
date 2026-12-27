#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# A page in a window of the VM: click, type and scroll through the window server, and take its picture.
# (finch-wkwebview-window-test is the app; the image must be built with it.)
#   tools/vm/wkwebview-window.sh OUT.png     -> OUT-1.png (typed, the pointer over the box) and OUT-2.png (scrolled)
set -euo pipefail
cd "$(dirname "$0")/../.."
OUT="${1:?usage: wkwebview-window.sh OUT.png}"
LOG=build/vm-wkwebview-window.log
# Each step waits for the page: WebKit queues clicks and keys apart, so when the page is seconds behind, a key overtakes
# the click before it, and goes to whatever had the focus.
STEPS="'until:loaded ' 'window:Web page' click:70,162 'until:click press' click:240,162 'until:click name' 'type:Finch 26' 'until:typed \"Finch 26\"' \
click:370,162 'until:change check' move:110,250 'until:over the box' wait:5000 screenshot64 scroll:300,300,0,-200 'until:scrolled down' wait:5000 screenshot64"
tools/vm/with-vm-lock.sh expect tools/vm/smoke.exp \
    "finch-app-test /usr/libexec/finch-windowserver /usr/local/bin/finch-wkwebview-window-test ${STEPS}" > "${LOG}" 2>&1 ||
    { echo "failed: see ${LOG}" >&2; grep -a "didn't write\|not found" "${LOG}" >&2; exit 1; }
grep -a -E "^(page: |loaded|failed|the web process)|crash:" "${LOG}" || true
tools/vm/png-from-console.py "${LOG}" "${OUT}"
