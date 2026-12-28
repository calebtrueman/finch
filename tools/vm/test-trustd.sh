#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# trustd, on the persistent VM (whose /Library is writable): once the administrator trusts a root, a process whose
# sandbox refuses the system's certificates judges servers, and chains of the shapes large sites send, as one without a
# sandbox does, and WKWebView loads pages
# of an HTTPS server under such a root without its app accepting them.
#
#   tools/vm/mkramdisk.sh && tools/vm/mkpersistent.sh && tools/vm/test-trustd.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
out="${PWD}/build/vm-persistent"
[[ -f "${out}/data-empty.img" ]] || { echo "no empty data disk; run tools/vm/mkpersistent.sh" >&2; exit 2; }
disk="${out}/test-trustd.img"
rm -f "${disk}"
cp -c "${out}/data-empty.img" "${disk}"
trap 'rm -f "${disk}"' EXIT
export FINCH_DATA_IMAGE="${disk}" FINCH_PERSISTENT=1
log=build/vm-trustd.log
f=/usr/local/share/finch/trust-settings
c=/usr/local/share/finch/trust-chains
tools/vm/with-vm-lock.sh expect tools/vm/smoke.exp \
    "security add-trusted-cert -d -r trustRoot $f/root.pem" \
    "finch-trustd-test $f/root.pem $f/server.pem" \
    "security add-trusted-cert -d -r trustRoot $c/old.root; security add-trusted-cert -d -r trustRoot $c/new.root" \
    "finch-trust-chains-test $c --system > /tmp/here; finch-trust-chains-test $c --service > /tmp/service" \
    "grep -c 'as sent: trusted 1' /tmp/here | sed 's/^/CHAINS trusted /'" \
    "[ \"\$(cat /tmp/here)\" = \"\$(cat /tmp/service)\" ] && echo CHAINS the same through trustd || { echo CHAINS differ; cat /tmp/here /tmp/service; }" \
    "finch-wkwebview-test trusted" > "${log}" 2>&1 < /dev/null && r=0 || r=$?
# (without what the kernel and init say in between)
tr -d '\r' < "${log}" | grep -a -v 'Sandbox: \|triggered unnest\|^AMFI: \|^finch-init: ' | sed -n '/^a server under a root/,/^[0-9]* failures/p;/^trusted$/,/^done$/p' | tee build/vm-trustd.txt
[[ $r = 0 ]] || { echo "failed: see ${log}" >&2; exit 1; }
sed -n '/^trusted$/,/^done$/p' build/vm-trustd.txt | diff userland/tests/wkwebview-trusted.expected - ||
    { echo "WKWebView's lines aren't those expected (userland/tests/wkwebview-trusted.expected)" >&2; exit 1; }
said=$(tr -d '\r' < "${log}" | grep -a '^CHAINS ' || true)
[[ "${said}" == $'CHAINS trusted 3\nCHAINS the same through trustd' ]] || { echo "chains: ${said}" >&2; exit 1; }
echo "trustd: ok"
