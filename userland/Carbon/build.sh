#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Carbon.framework: Finch's. An umbrella (version.c) re-exporting ApplicationServices and
# HIToolbox, as Apple's does; so far HIToolbox has Carbon events (CarbonEvents.c), their loops, queues and timers (EventLoop.c) and raw
# key translation with dead keys (TSM.c), Apple events in the event queue (AEInteraction.c),
# objects with event targets (HIObject.c), calls that stand by themselves (Toolbox.m) and the theme (HITheme.m, drawn by HIThemeDraw.m through AppKit's cells); OpenScripting (AppleScript and the OSA calls) is
# built by userland/OpenScripting/build.sh first. Apple's other subframeworks come as apps need them.
#   userland/Carbon/build.sh -> build/root/System/Library/Frameworks/Carbon.framework
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
"${FINCH_ROOT}/userland/OpenScripting/build.sh"
HERE="${FINCH_ROOT}/userland/Carbon"
SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
CARBON=/System/Library/Frameworks/Carbon.framework/Versions/A
CFLAGS="-F${SDKROOT}/System/Library/Frameworks/Carbon.framework/Versions/A/Frameworks" \
"${FINCH_ROOT}/tools/build-small-framework.sh" \
    "${CARBON}/Frameworks/HIToolbox.framework/Versions/A/HIToolbox" 1249.3 1 com.apple.HIToolbox 2.1.1 \
    "${HERE}/CarbonEvents.c" "${HERE}/EventLoop.c" "${HERE}/TSM.c" "${HERE}/EventTargets.c" "${HERE}/TextInputSources.c" "${HERE}/HIConstants.c" "${HERE}/AEInteraction.c" "${HERE}/HIObject.c" "${HERE}/Toolbox.m" "${HERE}/HITheme.m" "${HERE}/HIThemeDraw.m" \
    -- -Wl,-umbrella,Carbon -framework CoreFoundation -framework CoreGraphics -framework CoreText -framework CoreServices -framework ApplicationServices -framework Foundation \
    "${FINCH_ROOT}/build/root/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/AE.framework/Versions/A/AE"  # (its _FinchAE* calls)
"${FINCH_ROOT}/tools/build-small-framework.sh" "${CARBON}/Carbon" 170 2 com.apple.carbonframework 1.6 \
    "${HERE}/version.c" -- -framework ApplicationServices \
    -Wl,-reexport_library,"${FINCH_ROOT}/build/root${CARBON}/Frameworks/HIToolbox.framework/Versions/A/HIToolbox" \
    -Wl,-reexport_library,"${FINCH_ROOT}/build/root${CARBON}/Frameworks/OpenScripting.framework/Versions/A/OpenScripting" \
    -Wl,-reexport_framework,ApplicationServices
ln -sfn Versions/Current/Frameworks "${FINCH_ROOT}/build/root/System/Library/Frameworks/Carbon.framework/Frameworks"
