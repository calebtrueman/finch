#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# OpenGL.framework: Finch's CGL (CGL.c) over Mesa's software OpenGL (mesa.sh, in
# Libraries/libGLMesa.dylib; Entries.c makes it Libraries/libGL.dylib) and Finch's own GLU (GLU.c, Libraries/libGLU.dylib); the OpenGL
# binary re-exports both, as Apple's re-exports its libraries. glFlush and glFinish are
# CGL.c's (Mesa's, then a single-buffered context's frame shown).
#   userland/OpenGL/build.sh -> build/root/System/Library/Frameworks/OpenGL.framework
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="${FINCH_ROOT}/userland/OpenGL"
FW="${FINCH_ROOT}/build/root/System/Library/Frameworks/OpenGL.framework/Versions/A"
[[ -f "${FW}/Libraries/libGLMesa.dylib" ]] || "${HERE}/mesa.sh"
"${FINCH_ROOT}/tools/build-small-framework.sh" \
    /System/Library/Frameworks/OpenGL.framework/Versions/A/Libraries/libGL.dylib 1 1 - - \
    "${HERE}/Entries.c" -- -Wl,-reexport_library,"${FW}/Libraries/libGLMesa.dylib"
"${FINCH_ROOT}/tools/build-small-framework.sh" \
    /System/Library/Frameworks/OpenGL.framework/Versions/A/Libraries/libGLU.dylib 1 1 - - \
    "${HERE}/GLU.c" -- "${FW}/Libraries/libGLMesa.dylib"
# (a library inside the framework has no link at the top)
rm -f "${FW}/../../libGLU.dylib" "${FW}/libGLU.dylib" "${FW}/../../libGL.dylib" "${FW}/libGL.dylib"
# (but their folder has: programs, ANGLE among them, open OpenGL.framework/Libraries/libGL.dylib)
ln -sfn Versions/Current/Libraries "${FW}/../../Libraries"
exec "${FINCH_ROOT}/tools/build-small-framework.sh" \
    /System/Library/Frameworks/OpenGL.framework/Versions/A/OpenGL 1 1 com.apple.opengl 1.0 \
    "${HERE}/CGL.c" -- -Wl,-reexport_library,"${FW}/Libraries/libGL.dylib" -Wl,-reexport_library,"${FW}/Libraries/libGLMesa.dylib" \
    -Wl,-reexport_library,"${FW}/Libraries/libGLU.dylib" \
    -framework IOSurface
