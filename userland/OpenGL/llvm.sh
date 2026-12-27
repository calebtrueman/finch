#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# LLVM (Apache-2.0 with the LLVM exception; docs/LICENSING.md), for what compiles shaders as a
# program runs: Mesa's llvmpipe (mesa.sh) links it statically. Pinned to the llvmorg-20.1.8
# tag's commit, a version Mesa 25.0 knows. Only the libraries, for this processor alone, built
# against the SDK for arm64e. LLVM_JOBS says how many compilers run at once (3).
#
#   userland/OpenGL/llvm.sh   -> build/llvm (headers, static libraries, llvm-config)
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LLVM_COMMIT=87f0227cb60147a26a1eeb4fb06e3b505e9c7261   # llvmorg-20.1.8
SRC="${FINCH_ROOT}/build/src/llvm-project"
OBJ="${FINCH_ROOT}/build/obj/llvm"
OUT="${FINCH_ROOT}/build/llvm"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
log() { echo "==> $*"; }

[[ "$(cat "${OUT}/COMMIT" 2>/dev/null)" == "${LLVM_COMMIT}" ]] && { log "LLVM is built"; exit 0; }
if [[ "$(git -C "${SRC}" rev-parse HEAD 2>/dev/null)" != "${LLVM_COMMIT}" ]]; then
    log "fetching LLVM ${LLVM_COMMIT:0:12}"
    rm -rf "${SRC}" && mkdir -p "${SRC}"
    git -C "${SRC}" init -q
    git -C "${SRC}" remote add origin https://github.com/llvm/llvm-project.git
    git -C "${SRC}" sparse-checkout set --cone cmake llvm/cmake llvm/include llvm/lib llvm/projects llvm/resources llvm/tools/llvm-config llvm/utils third-party/siphash
    git -C "${SRC}" fetch -q --depth 1 --filter=blob:none origin "${LLVM_COMMIT}"
    git -C "${SRC}" -c advice.detachedHead=false checkout -q FETCH_HEAD
fi

log "configuring LLVM"
cmake -G Ninja -S "${SRC}/llvm" -B "${OBJ}" \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="${OUT}" \
    -DCMAKE_C_COMPILER="$(xcrun -f clang)" -DCMAKE_CXX_COMPILER="$(xcrun -f clang++)" \
    -DCMAKE_OSX_SYSROOT="${SDK}" -DCMAKE_OSX_ARCHITECTURES=arm64e -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 \
    -DLLVM_HOST_TRIPLE=arm64e-apple-darwin25.4.0 -DLLVM_DEFAULT_TARGET_TRIPLE=arm64e-apple-darwin25.4.0 \
    -DLLVM_TARGETS_TO_BUILD=AArch64 -DLLVM_ENABLE_RTTI=ON -DLLVM_ENABLE_ASSERTIONS=OFF \
    -DLLVM_ENABLE_ZLIB=OFF -DLLVM_ENABLE_ZSTD=OFF -DLLVM_ENABLE_LIBXML2=OFF -DLLVM_ENABLE_LIBEDIT=OFF \
    -DLLVM_ENABLE_LIBPFM=OFF -DLLVM_ENABLE_CURL=OFF -DLLVM_ENABLE_HTTPLIB=OFF -DLLVM_ENABLE_BINDINGS=OFF \
    -DLLVM_INCLUDE_TESTS=OFF -DLLVM_INCLUDE_BENCHMARKS=OFF -DLLVM_INCLUDE_EXAMPLES=OFF -DLLVM_INCLUDE_DOCS=OFF \
    -DLLVM_BUILD_TOOLS=OFF -DLLVM_BUILD_UTILS=OFF -DLLVM_INCLUDE_RUNTIMES=OFF -DLLVM_ENABLE_PIC=ON \
    > "${OBJ}.configure.log"

log "building LLVM"
ninja -C "${OBJ}" -j "${LLVM_JOBS:-3}" llvm-libraries llvm-headers llvm-config > "${OBJ}.build.log"
rm -rf "${OUT}"
cmake --install "${OBJ}" --component llvm-headers > /dev/null
ninja -C "${OBJ}" install-llvm-libraries > "${OBJ}.install.log"
mkdir -p "${OUT}/bin" && cp "${OBJ}/bin/llvm-config" "${OUT}/bin/"
cp "${SRC}/llvm/LICENSE.TXT" "${OUT}/LICENSE.TXT" 2> /dev/null || git -C "${SRC}" show HEAD:llvm/LICENSE.TXT > "${OUT}/LICENSE.TXT"
echo "${LLVM_COMMIT}" > "${OUT}/COMMIT"
log "installed ${OUT}"
