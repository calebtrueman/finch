#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# IOHIDLib.plugin, from Apple's IOHIDFamily (pinned in userland/projects.txt): what
# IOCreatePlugInInterfaceForService() and IOHIDDevice load to talk to a HID device's user
# client. The kernel's IOHIDFamily names it in the device's IOCFPlugInTypes.
#
# Left out, because Apple doesn't publish what they need: the fast path to event services
# and UPS devices (patches/0001).
#
#   userland/IOKit/hidlib/build.sh
#     -> build/root/System/Library/Extensions/IOHIDFamily.kext/Contents/PlugIns/IOHIDLib.plugin
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
HERE="${FINCH_ROOT}/userland/IOKit/hidlib"
SRC="${FINCH_ROOT}/build/src/IOHIDFamily"
H="${FINCH_ROOT}/build/obj/IOKit/hdr"   # IOKit's build made it
OBJ="${FINCH_ROOT}/build/obj/IOHIDLib"
ROOT="${FINCH_ROOT}/build/root"
SDK="${FINCH_ROOT}/build/sdk"
SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
CC="$(xcrun -f clang)"
PLUGIN="${ROOT}/System/Library/Extensions/IOHIDFamily.kext/Contents/PlugIns/IOHIDLib.plugin/Contents"
VERSION="$(awk '$1 == "IOHIDFamily" { sub("IOHIDFamily-", "", $2); print $2 }' "${FINCH_ROOT}/userland/projects.txt")"

[[ -d "${SRC}" ]] || { echo "missing IOHIDFamily (tools/fetch-src.sh IOHIDFamily)" >&2; exit 1; }
[[ -f "${H}/IOKit/hid/IOHIDLibPrivate.h" ]] || { echo "build IOKit first (userland/IOKit/build.sh)" >&2; exit 1; }
for p in "${HERE}"/patches/*.patch; do
    git -C "${SRC}" apply -R --check "$p" 2>/dev/null || { echo "==> applying $(basename "$p")"; git -C "${SRC}" apply "$p"; }
done

rm -rf "${OBJ}" "${PLUGIN%/Contents}"
mkdir -p "${OBJ}" "${PLUGIN}/MacOS"
echo "==> compiling IOHIDLib"
/usr/sbin/dtrace -h -s "${SRC}/IOHIDLib/IOHIDFamilyProbe.d" -o "${OBJ}/IOHIDFamilyProbe.h"
for f in HIDLibElement.m IOHIDDeviceClass.m IOHIDGamePolicySupport.m IOHIDIUnknown.cpp IOHIDIUnknown2.m IOHIDLibFactory.mm \
    IOHIDObsoleteDeviceClass.m IOHIDQueueClass.mm IOHIDTransactionClass.m; do
    arc=(); [[ "$f" == *.cpp ]] || arc=(-fobjc-arc)
    "${CC}" -arch arm64e -mmacosx-version-min=26.0 -isysroot "${SDKROOT}" -Os -fblocks "${arc[@]+"${arc[@]}"}" \
        -Wno-everything -Werror=implicit-function-declaration -DFINCH_NO_HID_EVENTS \
        -include "${FINCH_ROOT}/userland/IOKit/include/hid/prefix.h" -include "${HERE}/include/unpublished-keys.h" -I"${FINCH_ROOT}/userland/IOKit/include/hid" \
        -I"${OBJ}" -I"${HERE}/include" -I"${H}" -I"${SRC}/IOHIDLib" -I"${SRC}/IOHIDFamily" -I"${SRC}/IOHIDSystem/IOKit/hidsystem" \
        -I"${SDK}/include" -idirafter "${SDK}/override" -idirafter "${SDK}/availability" \
        -DIOKIT_SERVER_VERSION=20150101 -D__APPLE_API_PRIVATE -DPRIVATE \
        -D__ASSERT_MACROS_DEFINE_VERSIONS_WITHOUT_UNDERSCORES=1 \
        -c "${SRC}/IOHIDLib/$f" -o "${OBJ}/$f.o"
done
echo "==> linking"
"${CC}" -arch arm64e -mmacosx-version-min=26.0 -isysroot "${SDKROOT}" -bundle "${OBJ}"/*.o \
    -F"${ROOT}/System/Library/Frameworks" -L"${ROOT}/usr/lib" -framework Foundation -framework IOKit \
    -framework CoreFoundation -F"${ROOT}/System/Library/PrivateFrameworks" -framework CoreAnalytics -lobjc -lc++ -o "${PLUGIN}/MacOS/IOHIDLib"
sed -e 's/\$(PRODUCT_BUNDLE_IDENTIFIER)/com.apple.iokit.IOHIDLib/' -e "s/\\\$(IOHIDFAMILY_VERSION)/${VERSION}/" \
    -e 's/\$(IOHIDFAMILY_COPYRIGHT)//' "${SRC}/IOHIDLib/Info-IOHIDLib.plist" > "${PLUGIN}/Info.plist"
for type in 40A57A4E-26A0-11D8-9295-000A958A2C78 0B842ADD-C395-4352-95F6-6585EB515623; do   # UPS, fast path
    plutil -remove "CFPlugInTypes.${type}" "${PLUGIN}/Info.plist"
done
codesign -f -s - "${PLUGIN%/Contents}" 2>/dev/null
echo "==> installed ${PLUGIN#"${FINCH_ROOT}/"}"
