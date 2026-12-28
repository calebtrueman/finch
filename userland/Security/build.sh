#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Security.framework (docs/design/SECURITY.md): Finch's own implementation,
# with what it takes from Apple's open-source Security (pinned in
# userland/projects.txt):
#   - the public kSec... constants, with the values Apple's source defines
#     (gen-constants.py)
#   - Resources/en.lproj/SecErrorMessages.strings, made by Apple's
#     generateErrStrings.pl from the SDK's headers, for SecCopyErrorMessageString
#   - Resources/authorization.plist, Apple's authorization rights database
# Certificates, keys, trust and CMS use OpenSSL 3.5.9, from Finch's corecrypto
# source, built with DTLS (build/obj/security-openssl), linked statically with its symbols hidden.
# QUIC (SecQUIC_Finch.c, for Network and URL loading) uses ngtcp2 (ngtcp2.sh), linked the same way.
# The keychain client also uses Finch's libxpc to reach the per-user service.
#
# Linked as Apple ships it: install name, current version 61901.100.255.
#   FINCH_OUTPUT_ROOT / FINCH_OBJ_DIR override build/root and build/obj/Security.
#   FINCH_CFLAGS adds flags (sanitizers, for the fuzzers; give it an output root of its own).
#
#   userland/Security/build.sh -> build/root/System/Library/Frameworks/Security.framework
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="$FINCH_ROOT/userland/Security"
SRC="$FINCH_ROOT/build/src/Security"
OBJ="${FINCH_OBJ_DIR:-$FINCH_ROOT/build/obj/Security}"
ROOT="${FINCH_OUTPUT_ROOT:-$FINCH_ROOT/build/root}"
FW="$ROOT/System/Library/Frameworks/Security.framework"
SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
SDKH="$SDKROOT/System/Library/Frameworks/Security.framework/Headers"
OPENSSL="$FINCH_ROOT/build/obj/security-openssl"
NGTCP2="$FINCH_ROOT/build/obj/ngtcp2${FINCH_CFLAGS:+-extra}"
CC="$(xcrun -f clang)"
log() { echo "==> $*"; }

[[ -d "$SRC" ]] || { echo "missing Security (tools/fetch-src.sh Security)" >&2; exit 1; }
[[ -f "$FINCH_ROOT/build/obj/corecrypto-openssl/libcrypto.a" ]] || { echo "build corecrypto first (make -C userland/corecrypto install)" >&2; exit 1; }
[[ -f "$FINCH_ROOT/build/root/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation" ]] \
    || { echo "build CoreFoundation first (userland/CoreFoundation/build.sh)" >&2; exit 1; }

[[ -f "$OPENSSL/libssl.a" ]] || "$FINCH_ROOT/userland/corecrypto/build-openssl.sh" --dtls
FINCH_OBJ_DIR="$NGTCP2" "$HERE/ngtcp2.sh"

log "generating constants and error strings"
rm -rf "$OBJ" && mkdir -p "$OBJ/hdr/CoreFoundation" "$OBJ/o" "$OBJ/res/en.lproj"
sed -E 's/#include "(CF[^"]+)"/#include <CoreFoundation\/\1>/' \
    "$FINCH_ROOT/build/src/swift-corelibs-foundation/Sources/CoreFoundation/include/CFRuntime.h" > "$OBJ/hdr/CoreFoundation/CFRuntime.h"
python3 "$HERE/gen-constants.py" "$SRC" "$SDKH" "$OBJ/SecConstants.c"
# CSSM's errors go by their names where they have no sentence.
grep -ohE '\bCSSMERR_[A-Z0-9_]+ *=' "$SDKH/cssmerr.h" | sed -E 's/ *=//;s/.*/{&, "&"},/' > "$OBJ/hdr/cssm-errors.inc"
perl "$SRC/OSX/lib/generateErrStrings.pl" NO "$OBJ/res" "$OBJ/res/en.lproj/SecErrorMessages.strings" \
    "$SDKH/Authorization.h" "$SDKH/AuthSession.h" "$SDKH/SecureTransport.h" "$SDKH/SecBase.h" \
    "$SDKH/cssmerr.h" "$SDKH/cssmapple.h" "$SDKH/CSCommon.h" \
    "$SRC/OSX/libsecurity_keychain/lib/MacOSErrorStrings.h" > /dev/null

CFLAGS=(-arch arm64e -mmacosx-version-min=26.0 -isysroot "$SDKROOT" -Os -g -fblocks -fno-common
    -Wall -Wextra -Werror -Wno-unused-parameter -Wno-deprecated-declarations -Wno-nonnull
    -I"$HERE" -I"$OBJ/hdr" -I"$OPENSSL/include" -I"$FINCH_ROOT/build/src/openssl/include"
    -I"$NGTCP2/include" -DNGTCP2_STATICLIB ${FINCH_CFLAGS:-})

log "compiling"
objects=()
for source in "$HERE"/*.c "$HERE"/*.m "$OBJ/SecConstants.c"; do
    [[ -f "$source" ]] || continue
    output="$OBJ/o/$(basename "${source%.*}").o"
    "$CC" "${CFLAGS[@]}" -c "$source" -o "$output"
    objects+=("$output")
done

log "linking"
mkdir -p "$FW/Versions/A/Resources/en.lproj"
"$CC" -arch arm64e -mmacosx-version-min=26.0 -isysroot "$SDKROOT" -dynamiclib \
    ${FINCH_CFLAGS:+${FINCH_CFLAGS} -Wl,-not_for_dyld_shared_cache} -install_name /System/Library/Frameworks/Security.framework/Versions/A/Security \
    -current_version 61901.100.255 -compatibility_version 1 \
    "${objects[@]}" "$NGTCP2/libngtcp2.a" "$OPENSSL/libssl.a" "$OPENSSL/libcrypto.a" \
    -F"$FINCH_ROOT/build/root/System/Library/Frameworks" -framework CoreFoundation -lbsm \
    -L"$FINCH_ROOT/build/userland/libxpc" -lxpc \
    -Wl,-exported_symbols_list,"$HERE/exports.txt" -Wl,-no_warn_inits \
    -o "$FW/Versions/A/Security"
ln -sfn A "$FW/Versions/Current"
ln -sfn Versions/Current/Security "$FW/Security"
"$FINCH_ROOT/tools/mkframeworkplist.sh" "$FW" A Security com.apple.security Security 7.0 61901.101.4 English
cp "$OBJ/res/en.lproj/SecErrorMessages.strings" "$FW/Versions/A/Resources/en.lproj/"
cp "$SRC/OSX/authd/authorization.plist" "$FW/Versions/A/Resources/"
codesign -f -s - -i com.apple.security "$FW/Versions/A/Security" 2>/dev/null

# Notices: Apple's (APSL) for the data taken from Security; OpenSSL's and
# ngtcp2's for the code linked in.
LIC="$ROOT/usr/share/finch/licenses/Security"
mkdir -p "$LIC"
cp "$SRC/OSX/APPLE_LICENSE" "$LIC/APPLE_LICENSE"
cp "$FINCH_ROOT/build/src/openssl/LICENSE.txt" "$LIC/OpenSSL-LICENSE.txt"
cp "$FINCH_ROOT/build/src/ngtcp2/COPYING" "$LIC/ngtcp2-COPYING.txt"
log "installed ${FW#"$FINCH_ROOT/"}"
