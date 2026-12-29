#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# CoreVideo.framework: Finch's CoreVideo. The display link and the host clock
# (CVDisplayLink.c); buffers and their attachments (CVBuffer.c); pixel buffers laid out
# as Apple's are, in memory of their own, an IOSurface's or the caller's
# (CVPixelBuffer.c), and their pools (CVPixelBufferPool.c); pixel format descriptions
# (CVPixelFormatDescription.c over CVPixelFormats.c, Apple's values); color code points
# and Metal texture caches (CVMisc.m and CVMetalBuffer.m); legacy OpenGL buffers,
# pools and textures over CGL and IOSurface (CVOpenGL.c). CVConstants.m has Apple's constants.
# swift/ is the Swift half, which Apple's framework carries too: the pixel buffer types,
# their attributes, pools and format descriptions, CVError and the times.
#
# Linked as Apple ships it: Versions/A, current version 734.4, compatibility version 1.2.
#
#   userland/CoreVideo/build.sh -> build/root/System/Library/Frameworks/CoreVideo.framework
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="${FINCH_ROOT}/userland/CoreVideo"
[[ -f "${FINCH_ROOT}/build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics" ]] || { echo "build CoreGraphics first" >&2; exit 1; }
OBJ="${FINCH_ROOT}/build/obj/CoreVideo-swift"
SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
rm -rf "${OBJ}" && mkdir -p "${OBJ}"
# (the attributes' first names, CVBuffer.CreationAttributes and CVBuffer.Attributes: the same code)
{ sed -e '/^public struct CVPixelBufferCreationAttributes/i\
@available(*, deprecated)\
extension CVBuffer {' -e '/^func sendable/,/^}/d' \
    -e 's/CVPixelBufferCreationAttributes/CreationAttributes/g; s/CVPixelBufferAttributes/Attributes/g' \
    "${HERE}/swift/PixelBufferAttributes.swift"; echo "}"; } > "${OBJ}/BufferAttributes.swift"
"$(xcrun -f swiftc)" -c -wmo -module-name CoreVideo -import-underlying-module -parse-as-library -suppress-warnings \
    -enable-library-evolution -module-link-name swiftCoreVideo -target arm64e-apple-macos26.0 -sdk "${SDKROOT}" \
    $(printf -- '-Xfrontend -disable-autolink-library -Xfrontend %s ' swiftMetal swiftUniformTypeIdentifiers swiftXPC) \
    -swift-version 5 -O "${HERE}"/swift/*.swift "${OBJ}/BufferAttributes.swift" -o "${OBJ}/CoreVideo-swift.o"
OBJC_ARC=1 CFLAGS="-Wno-deprecated-declarations -fblocks" \
    "${FINCH_ROOT}/tools/build-small-framework.sh" \
    /System/Library/Frameworks/CoreVideo.framework/Versions/A/CoreVideo 734.4 1.2 com.apple.CoreVideo 1.8 \
    "${HERE}/CVConstants.m" "${HERE}/CVDisplayLink.c" "${HERE}/CVBuffer.c" "${HERE}/CVPixelBuffer.c" "${HERE}/CVPixelBufferPool.c" \
    "${HERE}/CVPixelFormatDescription.c" "${HERE}/CVPixelFormats.c" "${HERE}/CVMisc.m" \
    "${HERE}/CVOpenGL.c" "${HERE}/CVMetalBuffer.m" "${HERE}/CVMetalTexture.m" \
    -- "${OBJ}/CoreVideo-swift.o" -L"${SDKROOT}/usr/lib/swift" -framework Foundation -framework CoreFoundation -framework CoreGraphics -framework IOSurface -framework OpenGL -framework Metal
