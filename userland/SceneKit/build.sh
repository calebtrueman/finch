#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# SceneKit.framework: Finch's. Nodes, geometry, materials, lights, cameras, scenes, their archives
# actions, animations and constraints at work so far (docs/design/SCENEKIT.md, which also lists what isn't there yet).
#   userland/SceneKit/build.sh -> build/root/System/Library/Frameworks/SceneKit.framework
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="${FINCH_ROOT}/userland/SceneKit"
# What is missing is left out, not stubbed: the compiler needn't say so.
export CFLAGS="${CFLAGS:-} -I${HERE} -I$(xcrun --show-sdk-path)/usr/include/libxml2 -Wno-nullability-completeness -Wno-incomplete-implementation -Wno-objc-property-implementation -Wno-objc-designated-initializers -Wno-protocol -Wno-objc-protocol-property-synthesis -O2"
OBJC_ARC=1 "${FINCH_ROOT}/tools/build-small-framework.sh" \
    /System/Library/Frameworks/SceneKit.framework/Versions/A/SceneKit 608.255 1 com.apple.SceneKit 1.0 \
    "${HERE}/SCNMath.m" "${HERE}/SCNTransaction.m" "${HERE}/SCNNode.m" "${HERE}/SCNGeometry.m" "${HERE}/SCNShapes.m" "${HERE}/SCNExtrusion.m" "${HERE}/SCNConstraint.m" \
    "${HERE}/SCNDeform.m" "${HERE}/SCNMaterial.m" "${HERE}/SCNLight.m" "${HERE}/SCNScene.m" "${HERE}/SCNAction.m" "${HERE}/SCNAnimation.m" "${HERE}/SCNPlaying.m" "${HERE}/SCNAnimationArchive.m" "${HERE}/SCNFiles.m" "${HERE}/SCNColladaReader.m" "${HERE}/SCNColladaWriter.m" "${HERE}/SCNSolver.m" "${HERE}/SCNAudio.m" "${HERE}/SCNRenderer.m" \
    -- -framework Foundation -framework CoreFoundation -framework AppKit -framework CoreGraphics -framework CoreText -framework CoreImage -framework QuartzCore -framework AVFAudio -lz -L"${FINCH_ROOT}/build/root/usr/lib" -lxml2
