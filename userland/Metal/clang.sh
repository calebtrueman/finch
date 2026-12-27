#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Clang (Apache-2.0 with the LLVM exception; docs/LICENSING.md), for Metal's compiler service
# (Compiler/build.sh), which links it statically. The commit is the one OpenGL's LLVM has
# (../OpenGL/llvm.sh), with what the Metal Shading Language adds to C++: Compiler/clang.patch.
# Only the libraries that turn source into LLVM's own code, and no processor's code generator.
# LLVM_JOBS says how many compilers run at once (3). About 400 MB of source, 2 GB while it's
# built, 300 MB when it's done: what was built on the way is deleted.
#
#   userland/Metal/clang.sh          -> build/metal-clang (headers, static libraries)
#   userland/Metal/clang.sh patch    writes Compiler/clang.patch from the source folder
#   KEEP_OBJ=1                       keeps build/obj/metal-clang, to change the patch
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LLVM_COMMIT=87f0227cb60147a26a1eeb4fb06e3b505e9c7261   # llvmorg-20.1.8
PATCH="${FINCH_ROOT}/userland/Metal/Compiler/clang.patch"
SRC="${FINCH_ROOT}/build/src/llvm-20"
OBJ="${FINCH_ROOT}/build/obj/metal-clang"
OUT="${FINCH_ROOT}/build/metal-clang"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
LIBRARIES=(clangCodeGen clangFrontend clangParse clangSema clangAST clangLex clangBasic LLVMPasses LLVMBitWriter)
log() { echo "==> $*"; }

if [[ "${1:-}" == patch ]]; then
    git -C "${SRC}" add -N clang
    git -C "${SRC}" diff --no-color HEAD -- clang > "${PATCH}"
    exit 0
fi
STAMP="${LLVM_COMMIT} $(shasum -a 256 < "${PATCH}" | cut -c1-16)"
[[ "$(cat "${OUT}/COMMIT" 2>/dev/null)" == "${STAMP}" ]] && { log "Clang is built"; exit 0; }
if [[ "$(git -C "${SRC}" rev-parse HEAD 2>/dev/null)" != "${LLVM_COMMIT}" ]]; then
    log "fetching LLVM ${LLVM_COMMIT:0:12}"
    rm -rf "${SRC}" && mkdir -p "${SRC}"
    git -C "${SRC}" init -q
    git -C "${SRC}" remote add origin https://github.com/llvm/llvm-project.git
    git -C "${SRC}" sparse-checkout set --cone cmake llvm/cmake llvm/include llvm/lib llvm/projects llvm/resources \
        llvm/tools/llvm-config llvm/utils third-party/siphash clang/cmake clang/include clang/lib clang/utils clang/runtime clang/examples clang/tools
    git -C "${SRC}" fetch -q --depth 1 --filter=blob:none origin "${LLVM_COMMIT}"
    git -C "${SRC}" -c advice.detachedHead=false checkout -q FETCH_HEAD
fi
if git -C "${SRC}" diff --quiet HEAD -- clang && [[ -z "$(git -C "${SRC}" ls-files -o --exclude-standard clang)" ]]; then
    git -C "${SRC}" apply "${PATCH}"
else
    git -C "${SRC}" add -N clang
    git -C "${SRC}" diff --no-color HEAD -- clang | cmp -s - "${PATCH}" ||
        { echo "${SRC} has other changes than Compiler/clang.patch: write them there (clang.sh patch) or delete the folder" >&2; exit 1; }
fi

log "configuring Clang"
mkdir -p "${OBJ}"
cmake -G Ninja -S "${SRC}/llvm" -B "${OBJ}" \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="${OUT}" \
    -DCMAKE_C_COMPILER="$(xcrun -f clang)" -DCMAKE_CXX_COMPILER="$(xcrun -f clang++)" \
    -DCMAKE_OSX_SYSROOT="${SDK}" -DCMAKE_OSX_ARCHITECTURES=arm64e -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 \
    -DLLVM_HOST_TRIPLE=arm64e-apple-darwin25.4.0 -DLLVM_DEFAULT_TARGET_TRIPLE=arm64e-apple-darwin25.4.0 \
    -DLLVM_ENABLE_PROJECTS=clang -DLLVM_TARGETS_TO_BUILD=AArch64 -DLLVM_ENABLE_ASSERTIONS=OFF \
    -DLLVM_ENABLE_ZLIB=OFF -DLLVM_ENABLE_ZSTD=OFF -DLLVM_ENABLE_LIBXML2=OFF -DLLVM_ENABLE_LIBEDIT=OFF \
    -DLLVM_ENABLE_LIBPFM=OFF -DLLVM_ENABLE_CURL=OFF -DLLVM_ENABLE_HTTPLIB=OFF -DLLVM_ENABLE_BINDINGS=OFF \
    -DLLVM_INCLUDE_TESTS=OFF -DLLVM_INCLUDE_BENCHMARKS=OFF -DLLVM_INCLUDE_EXAMPLES=OFF -DLLVM_INCLUDE_DOCS=OFF \
    -DLLVM_BUILD_TOOLS=OFF -DLLVM_BUILD_UTILS=OFF -DLLVM_INCLUDE_RUNTIMES=OFF -DLLVM_ENABLE_PIC=ON \
    -DCLANG_INCLUDE_TESTS=OFF -DCLANG_INCLUDE_DOCS=OFF -DCLANG_BUILD_TOOLS=OFF -DCLANG_ENABLE_STATIC_ANALYZER=OFF \
    -DCLANG_ENABLE_ARCMT=OFF -DCLANG_ENABLE_LIBXML2=OFF -DCLANG_PLUGIN_SUPPORT=OFF \
    > "${OBJ}.configure.log"

log "building Clang"
nice -n 10 ninja -C "${OBJ}" -j "${LLVM_JOBS:-3}" "${LIBRARIES[@]}" > "${OBJ}.build.log"

rm -rf "${OUT}"
mkdir -p "${OUT}/lib" "${OUT}/include"
cp -c "${OBJ}"/lib/*.a "${OUT}/lib/"
for from in "${SRC}/llvm/include" "${SRC}/clang/include" "${OBJ}/include" "${OBJ}/tools/clang/include"; do
    (cd "${from}" && find . \( -name '*.h' -o -name '*.def' -o -name '*.inc' -o -name '*.gen' \) -print0 | xargs -0 tar cf - ) | tar xf - -C "${OUT}/include"
done
cp "${SRC}/clang/LICENSE.TXT" "${OUT}/LICENSE.TXT"
echo "${STAMP}" > "${OUT}/COMMIT"
[[ -n "${KEEP_OBJ:-}" ]] || rm -rf "${OBJ}"
log "installed ${OUT}"
