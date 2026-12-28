#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# FinchExtensionTest.app: extension-main-test.swift with two extensions, and the XPC services that
# become them (see extension-main-launcher.c).
set -euo pipefail
cd "$(dirname "$0")/../.."
APP="$1"
plist() { # plist FILE IDENTIFIER EXECUTABLE TYPE [more]
    cat > "$1" <<END
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$2</string>
<key>CFBundleExecutable</key><string>$3</string>
<key>CFBundleName</key><string>$3</string>
<key>CFBundlePackageType</key><string>$4</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
${5:-}
</dict></plist>
END
}
rm -rf "${APP}"
mkdir -p "${APP}/Contents/MacOS"
plist "${APP}/Contents/Info.plist" org.finch.test.extension-host finch-extension-main-test APPL
for kind in connections sessions; do
    id="org.finch.test.extension.${kind}"
    service="${APP}/Contents/XPCServices/${id}.xpc" extension="${APP}/Contents/Extensions/${id}.appex"
    mkdir -p "${service}/Contents/MacOS" "${extension}/Contents/MacOS"
    plist "${service}/Contents/Info.plist" "${id}" "${id}" 'XPC!' '<key>XPCService</key><dict><key>ServiceType</key><string>Application</string></dict>'
    plist "${extension}/Contents/Info.plist" "${id}" "${id}" 'XPC!' \
        '<key>EXAppExtensionAttributes</key><dict><key>EXExtensionPointIdentifier</key><string>org.finch.test.point</string></dict>'
    xcrun clang -arch arm64e -mmacosx-version-min=26.0 -Wall -o "${service}/Contents/MacOS/${id}" extension-main-launcher.c
    flags=(); [[ "${kind}" == sessions ]] && flags=(-D SESSIONS)
    xcrun swiftc -parse-as-library -swift-version 5 -target arm64e-apple-macos26.0 ${flags[@]+"${flags[@]}"} -o "${extension}/Contents/MacOS/${id}" extension-main-service.swift
    codesign -f -s - -i "${id}" "${extension}" && codesign -f -s - -i "${id}" "${service}"
done
mkdir -p "${APP}/Contents/build"
cp extension-main-test.swift "${APP}/Contents/build/main.swift"
xcrun swiftc -swift-version 5 -target arm64e-apple-macos26.0 -o "${APP}/Contents/MacOS/finch-extension-main-test" "${APP}/Contents/build/main.swift"
rm -r "${APP}/Contents/build"
codesign -f -s - -i org.finch.test.extension-host "${APP}"
