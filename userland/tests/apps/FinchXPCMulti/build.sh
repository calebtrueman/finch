#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Build FinchXPCMulti.app, and FinchXPCOuter.framework next to it, for
# finch-xpc-multi-test: one client, and one service program in several bundles.
#
#   build.sh DIR FLAG...     (clang flags; run from userland/tests)
set -euo pipefail
OUT="$1"; shift
CC=(xcrun -sdk macosx clang "$@" -fblocks -Wno-unused-result -Wno-deprecated-declarations)
APP="${OUT}/FinchXPCMulti.app/Contents"
OUTER="${OUT}/FinchXPCOuter.framework"
rm -rf "${OUT}/FinchXPCMulti.app" "${OUTER}"
mkdir -p "${APP}/MacOS"

plist() { # file, then key and XML value pairs
    local file="$1"; shift
    { echo '<?xml version="1.0" encoding="UTF-8"?>'
      echo '<plist version="1.0"><dict>'
      while (($#)); do echo "<key>$1</key>$2"; shift 2; done
      echo '</dict></plist>'; } > "${file}"
}
bundle() { # plist file, identifier, executable, type, further pairs
    local file="$1" id="$2" exe="$3" type="$4"; shift 4
    plist "${file}" CFBundleIdentifier "<string>${id}</string>" CFBundleExecutable "<string>${exe}</string>" \
        CFBundleName "<string>${exe}</string>" CFBundlePackageType "<string>${type}</string>" \
        CFBundleInfoDictionaryVersion '<string>6.0</string>' CFBundleVersion '<string>1</string>' "$@"
}
service() { # XPCServices folder, identifier, the XPCService dictionary's contents
    local dir="$1/$2.xpc/Contents"
    mkdir -p "${dir}/MacOS"
    cp "${OUT}/multi-service" "${dir}/MacOS/$2"
    bundle "${dir}/Info.plist" "$2" "$2" 'XPC!' XPCService "<dict>$3</dict>"
    codesign -f -s - -i "$2" "$1/$2.xpc"
}
framework() { # path, identifier (its XPCServices are there already)
    local name; name="$(basename "$1" .framework)"
    mkdir -p "$1/Versions/A/Resources"
    echo 'int finch_multi_framework = 1;' | "${CC[@]}" -x c - -dynamiclib -install_name "@rpath/${name}.framework/Versions/A/${name}" \
        -o "$1/Versions/A/${name}"
    bundle "$1/Versions/A/Resources/Info.plist" "$2" "${name}" FMWK
    ln -sfn A "$1/Versions/Current"
    for i in "${name}" Resources XPCServices; do ln -sfn "Versions/Current/$i" "$1/$i"; done
    codesign -f -s - -i "$2" "$1"
}
TYPE='<key>ServiceType</key><string>Application</string>'
MULTIPLE="${TYPE}<key>_MultipleInstances</key><true/><key>JoinExistingSession</key><true/>"

"${CC[@]}" -fno-objc-arc -o "${OUT}/multi-service" xpc-multi-service.m -framework Foundation
service "${APP}/XPCServices" org.finch.test.multi.app "${MULTIPLE}<key>RunLoopType</key><string>NSRunLoop</string>"
service "${APP}/XPCServices" org.finch.test.multi.plain "${TYPE}"
service "${APP}/Frameworks/Inner.framework/Versions/A/XPCServices" org.finch.test.multi.inner "${MULTIPLE}"
framework "${APP}/Frameworks/Inner.framework" org.finch.test.multi.inner-framework
service "${OUTER}/Versions/A/XPCServices" org.finch.test.multi.outer "${MULTIPLE}"
framework "${OUTER}" org.finch.test.multi.outer-framework
service "${APP}/Frameworks/Extra.framework/Versions/A/XPCServices" org.finch.test.multi.extra "${MULTIPLE}"
framework "${APP}/Frameworks/Extra.framework" org.finch.test.multi.extra-framework
"${CC[@]}" -o "${APP}/MacOS/FinchXPCMulti" xpc-multi-test.c
bundle "${APP}/Info.plist" org.finch.test.multi FinchXPCMulti APPL LSBackgroundOnly '<true/>'
codesign -f -s - -i org.finch.test.multi "${OUT}/FinchXPCMulti.app"
rm "${OUT}/multi-service"
