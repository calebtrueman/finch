#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Finch's Security fetches the intermediate certificates a server leaves out (userland/tests/security-issuers-test.c).
# Everything is made here for one run: a root, intermediate certificates, servers' certificates that say where their
# issuers are, and a web server for those on the loopback interface. macOS's trustd isn't asked: it would keep them.
set -euo pipefail
cd "$(dirname "$0")/.."
make -s -C userland/tests ../../build/userland/finch-security-issuers-test
work="$(mktemp -d)"
pid=
trap '[[ -z "${pid}" ]] || { kill "${pid}"; wait "${pid}"; } 2> /dev/null || true; rm -rf "${work}"' EXIT
mkdir "${work}/web" "${work}/lib"
python3 -u - "${work}/web" > "${work}/requests" 2>&1 <<'PY' &
import functools, http.server, sys
class Server(http.server.SimpleHTTPRequestHandler):
    def log_message(self, form, *a):
        if form.startswith('"'):
            print(a[0].split()[1], a[1])
s = http.server.ThreadingHTTPServer(('127.0.0.1', 0), functools.partial(Server, directory=sys.argv[1]))
print('port', s.server_port)
s.serve_forever()
PY
pid=$!
for _ in $(seq 50); do grep -q '^port' "${work}/requests" && break; sleep 0.1; done
at="http://127.0.0.1:$(awk '/^port/ { print $2 }' "${work}/requests")"
# make NAME SUBJECT ISSUER EXTENSIONS
make_certificate() {
    openssl ecparam -name prime256v1 -genkey -noout -out "${work}/$1.key"
    openssl req -new -key "${work}/$1.key" -subj "/CN=$2" -out "${work}/$1.csr"
    printf '%b' "$4" > "${work}/$1.ext"
    if [[ "$1" = "$3" ]]; then
        openssl x509 -req -in "${work}/$1.csr" -signkey "${work}/$1.key" -days 30 -extfile "${work}/$1.ext" -out "${work}/$1.pem"
    else
        openssl x509 -req -in "${work}/$1.csr" -CA "${work}/$3.pem" -CAkey "${work}/$3.key" -CAcreateserial -days 30 \
            -extfile "${work}/$1.ext" -out "${work}/$1.pem"
    fi
    openssl x509 -in "${work}/$1.pem" -outform DER -out "${work}/$1.der"
} 2> /dev/null
ca='basicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign,cRLSign\n'
server='subjectAltName=DNS:issuers.finch.test\nextendedKeyUsage=serverAuth\nbasicConstraints=CA:FALSE\n'
from() { printf 'authorityInfoAccess=caIssuers;URI:%s/%s\\n' "${at}" "$1"; }
make_certificate root "Issuers Root" root "${ca}"
for i in first second bagged written; do make_certificate "$i" "Issuer $i" root "${ca}"; done
make_certificate deep "Issuer deep" second "${ca}$(from second.der)"
make_certificate one "one" first "${server}$(from first.der)"
make_certificate two "two" deep "${server}$(from deep.der)"
make_certificate bag "bag" bagged "${server}$(from bagged.p7c)"
make_certificate pem "pem" written "${server}$(from written.pem)"
make_certificate other "Issuer other" root "${ca}"
make_certificate wrong "wrong" other "${server}$(from first.der)"
make_certificate missing "missing" other "${server}$(from none.der)"
make_certificate nowhere "nowhere" other "${server}"
cp "${work}"/{first,second,deep}.der "${work}/written.pem" "${work}/web"
openssl crl2pkcs7 -nocrl -certfile "${work}/first.pem" -certfile "${work}/bagged.pem" -outform DER -out "${work}/web/bagged.p7c"
S=build/root/System/Library
ln -s "${PWD}/build/root/usr/lib/system/libfinchaccount.dylib" "${PWD}/${S}/Frameworks/OpenGL.framework/Versions/A/Libraries/"*.dylib "${work}/lib/"
{
    DYLD_FRAMEWORK_PATH="${S}/Frameworks:${S}/PrivateFrameworks" DYLD_LIBRARY_PATH="${work}/lib" \
        build/userland/finch-security-issuers-test "${work}"
    echo "asked of the server:"
    grep -v '^port' "${work}/requests"
} | diff -u userland/tests/security-issuers-test.expected -
echo "test-issuers: passed"
