#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# SpriteKit.framework: Finch's. Nodes, actions, scenes, textures and the view, drawn on the CPU,
# and the physics, on Box2D
# (docs/design/SPRITEKIT.md, which also lists what isn't there yet).
#   userland/SpriteKit/build.sh -> build/root/System/Library/Frameworks/SpriteKit.framework
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="${FINCH_ROOT}/userland/SpriteKit"
# What is missing is left out, not stubbed: the compiler needn't say so.
"${HERE}/physics.sh"
export CFLAGS="${CFLAGS:-} -I${HERE} -isystem${FINCH_ROOT}/build/obj/box2d/include -Wno-nullability-completeness -Wno-incomplete-implementation -Wno-objc-property-implementation -Wno-objc-designated-initializers -O2"
OBJC_ARC=1 "${FINCH_ROOT}/tools/build-small-framework.sh" \
    /System/Library/Frameworks/SpriteKit.framework/Versions/A/SpriteKit 52.4.1 1 com.apple.SpriteKit 1.0 \
    "${HERE}/SKNode.m" "${HERE}/SKNodes.m" "${HERE}/SKTexture.m" "${HERE}/SKAtlas.m" "${HERE}/SKAction.m" "${HERE}/SKScene.m" "${HERE}/SKRaster.m" "${HERE}/SKConstraint.m" \
    "${HERE}/SKField.m" "${HERE}/SKParticles.m" "${HERE}/SKTiles.m" "${HERE}/SKFiles.m" "${HERE}/SKWarp.m" "${HERE}/SKPhysics.mm" "${HERE}/SKOutline.cpp" \
    -- "${FINCH_ROOT}/build/obj/box2d/libbox2d.a" -lc++ -framework Foundation -framework CoreFoundation -framework AppKit -framework CoreGraphics -framework CoreText -framework CoreImage -framework QuartzCore -framework ImageIO -framework CoreUI
