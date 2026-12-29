#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Metal's compiler service (docs/design/METAL.md): links ../clang.sh's Clang.
#   userland/Metal/Compiler/build.sh  -> build/userland/metal-compiler/MTLCompilerService.xpc
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(cd ../../.. && pwd)"
CLANG="${ROOT}/build/metal-clang"
OBJ="${ROOT}/build/obj/metal-compiler"
OUT="${ROOT}/build/userland/metal-compiler/MTLCompilerService.xpc"
[[ -d "${CLANG}/lib" ]] || ../clang.sh
# (libraries built with another clang.patch pass arguments otherwise than air.cpp takes them)
[[ "$(cut -d' ' -f2 "${CLANG}/COMMIT")" == "$(shasum -a 256 < clang.patch | cut -c1-16)" ]] ||
    { echo "build/metal-clang was built with another clang.patch: run userland/Metal/clang.sh again" >&2; exit 1; }
mkdir -p "${OBJ}" "${OUT}/Contents/MacOS" "${OUT}/Contents/Resources"
FLAGS=(-arch arm64e -mmacosx-version-min=26.0 -isysroot "$(xcrun --sdk macosx --show-sdk-path)")
for f in air compiler main; do
    [[ "${OBJ}/${f}.o" -nt "${f}.cpp" && "${OBJ}/${f}.o" -nt compiler.h && "${OBJ}/${f}.o" -nt air.h && "${OBJ}/${f}.o" -nt wire.h && "${OBJ}/${f}.o" -nt "${CLANG}/COMMIT" ]] && continue
    xcrun clang++ "${FLAGS[@]}" -std=c++17 -O2 -fno-rtti -fno-exceptions -fblocks -Wall -Wextra -Wno-unused-parameter -isystem "${CLANG}/include" -c "${f}.cpp" -o "${OBJ}/${f}.o"
done
xcrun clang++ "${FLAGS[@]}" -Wl,-dead_strip -o "${OUT}/Contents/MacOS/MTLCompilerService" "${OBJ}"/{air,compiler,main}.o "${CLANG}"/lib/*.a
rm -rf "${OUT}/Contents/Resources/include"
python3 headers.py "${OUT}/Contents/Resources/include"
cp Info.plist "${OUT}/Contents/Info.plist"
cp "${CLANG}/LICENSE.TXT" "${OUT}/Contents/Resources/LLVM-LICENSE.txt"
xcrun strip -x "${OUT}/Contents/MacOS/MTLCompilerService"
codesign -f -s - "${OUT}" 2>/dev/null
echo "built ${OUT}"
