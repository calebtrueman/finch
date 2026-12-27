#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# The public suffix list (publicsuffix.org, MPL 2.0), pinned to a commit and its
# checksum, as a sorted table for NSPublicSuffix.m:
#   userland/Foundation/publicsuffix.sh OUT.inc
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
ROOT="${FINCH_OUTPUT_ROOT:-${FINCH_ROOT}/build/root}"
COMMIT=fb7b2f6c14cfb03225337305b59adbc9a0fadc1e
SHA256=7ecd6f01abce58910eafb7c4c6995ef2110c2bb1c492e25744cc0c9f4546d041
URL="https://raw.githubusercontent.com/publicsuffix/list/${COMMIT}/public_suffix_list.dat"
DL="${FINCH_ROOT}/build/src/upstream-dl"
LIST="${DL}/public_suffix_list-${COMMIT}.dat"
mkdir -p "${DL}"
if [[ ! -f "${LIST}" || "$(shasum -a 256 "${LIST}" | cut -c1-64)" != "${SHA256}" ]]; then
    temp="$(mktemp "${DL}/psl.XXXXXX")"
    trap 'rm -f "${temp}"' EXIT
    curl -fsSL --retry 2 "${URL}" -o "${temp}"
    [[ "$(shasum -a 256 "${temp}" | cut -c1-64)" == "${SHA256}" ]] || { echo "public suffix list: checksum mismatch" >&2; exit 1; }
    mv "${temp}" "${LIST}"
    trap - EXIT
fi
python3 -I "${FINCH_ROOT}/userland/Foundation/publicsuffix.py" "${LIST}" "$1"
NOTICES="${ROOT}/usr/share/finch/licenses/public-suffix-list"
mkdir -p "${NOTICES}"
install -m 644 "${FINCH_ROOT}/userland/certificates/MPL-2.0.txt" "${NOTICES}/MPL-2.0.txt"
printf 'Public suffix list, commit %s\nSource: %s\nSHA-256: %s\nLicense: MPL-2.0\n' \
    "${COMMIT}" "${URL}" "${SHA256}" > "${NOTICES}/SOURCE.txt"
