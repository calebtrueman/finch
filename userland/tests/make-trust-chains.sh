#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Make userland/tests/trust-chains: certificates of the shapes large sites send, under two roots of the test's own.
# Needs OpenSSL 3. The keys are thrown away; the files made are what the tests use, so run it only to change them.
#
#   cross     a server's by an elliptic-curve authority, whose root also comes signed by an older RSA root; a wildcard
#             and 41 names
#   transit   the same with one authority more in between, and P-256 under P-384
#   ev        RSA all the way, with an organization's long name
set -euo pipefail
ssl="${OPENSSL:-openssl}"
out="$(cd "$(dirname "$0")" && pwd)/trust-chains"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
cd "${work}"
from=20261201000000Z leaf=20270301000000Z long=20461201000000Z
ec() { "${ssl}" genpkey -algorithm EC -pkeyopt ec_paramgen_curve:"$2" -out "$1.key" 2>/dev/null; }
rsa() { "${ssl}" genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$1.key" 2>/dev/null; }
# sign NAME KEY SUBJECT ISSUER-CERTIFICATE ISSUER-KEY UNTIL DIGEST EXTENSION...  (an issuer of "-": itself)
sign() {
    local name=$1 key=$2 subject=$3 by=$4 bykey=$5 until=$6 digest=$7
    shift 7
    printf '%s\n' "$@" "subjectKeyIdentifier=hash" > "${name}.ext"
    [[ ${by} == - ]] || echo "authorityKeyIdentifier=keyid" >> "${name}.ext"
    "${ssl}" req -new -key "${key}.key" -subj "${subject}" -out "${name}.csr"
    if [[ ${by} == - ]]; then set -- -signkey "${bykey}.key"; else set -- -CA "${by}.crt" -CAkey "${bykey}.key"; fi
    "${ssl}" x509 -req -in "${name}.csr" "$@" -not_before "${from}" -not_after "${until}" -"${digest}" -extfile "${name}.ext" -out "${name}.crt" 2>/dev/null
}
ca=("basicConstraints=critical,CA:TRUE" "keyUsage=critical,keyCertSign,cRLSign")
under=("basicConstraints=critical,CA:TRUE,pathlen:0" "keyUsage=critical,digitalSignature,keyCertSign,cRLSign" "extendedKeyUsage=serverAuth,clientAuth")
server=("basicConstraints=critical,CA:FALSE" "keyUsage=critical,digitalSignature" "extendedKeyUsage=serverAuth" "certificatePolicies=2.23.140.1.2.1")
rsa old; sign old old "/C=US/O=Finch Test/CN=Finch Test Old Root" - old "${long}" sha256 "${ca[@]}"
ec new P-384; sign new new "/C=US/O=Finch Test/CN=Finch Test New Root" - new "${long}" sha384 "${ca[@]}"
sign new-by-old new "/C=US/O=Finch Test/CN=Finch Test New Root" old old "${long}" sha256 "${ca[@]}"
ec e1 P-384; sign e1 e1 "/C=US/O=Finch Test/CN=E1" new new "${long}" sha384 "${under[@]}"
names="DNS:*.cross.finch.test,DNS:cross.finch.test"
for i in $(seq 39); do names="${names},DNS:*.n${i}.finch.test"; done
ec cross P-256; sign cross cross "/CN=*.cross.finch.test" e1 e1 "${leaf}" sha384 "${server[@]}" "subjectAltName=${names}"
ec transit P-384; sign transit transit "/C=US/O=Finch Test/CN=Transit" new new "${long}" sha384 "${ca[@]}"
ec e2 P-256; sign e2 e2 "/C=US/O=Finch Test/CN=E2" transit transit "${long}" sha384 "${under[@]}"
ec small P-256; sign small small "/CN=transit.finch.test" e2 e2 "${leaf}" sha256 "${server[@]}" "subjectAltName=DNS:transit.finch.test"
rsa r1; sign r1 r1 "/C=US/O=Finch Test/CN=R1" old old "${long}" sha256 "${under[@]}"
rsa ev; sign ev ev "/businessCategory=Private Organization/jurisdictionC=US/serialNumber=C0000000/C=US/ST=California/L=Example/O=Finch Test/CN=ev.finch.test" \
    r1 r1 "${leaf}" sha256 "${server[@]/2.23.140.1.2.1/2.23.140.1.1}" "subjectAltName=DNS:ev.finch.test"
mkdir -p "${out}"
cat old.crt > "${out}/old.root"; cat new.crt > "${out}/new.root"
cat cross.crt e1.crt new-by-old.crt > "${out}/cross.pem"
cat small.crt e2.crt transit.crt new-by-old.crt > "${out}/transit.pem"
cat ev.crt r1.crt > "${out}/ev.pem"
when=1798000000 # 23 December 2026
printf '%s\n' www.cross.finch.test ${when} > "${out}/cross.site"
printf '%s\n' transit.finch.test ${when} > "${out}/transit.site"
printf '%s\n' ev.finch.test ${when} > "${out}/ev.site"
