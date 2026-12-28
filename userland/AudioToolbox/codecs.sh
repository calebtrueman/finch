#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# The open codecs AudioToolbox converts compressed audio with, as one static library with
# hidden symbols: FLAC, Opus and Vorbis (Xiph, BSD-3-Clause; Vorbis only to decode), Apple Lossless (Apple's own release,
# Apache-2.0) and vo-aacenc's AAC Low Complexity encoder (Apache-2.0). Of libxaac (Apache-2.0)
# only three files of tables are built, for AACReplication.c: none of its code. AAC is decoded by
# Finch's AACDecoder.c and AACReplication.c, and MP3 by minimp3.h, which AudioCodecs.cpp includes. The sources are
# pinned in userland/third-party-projects.txt and built unchanged.
#   userland/AudioToolbox/codecs.sh -> build/obj/AudioToolboxCodecs/libcodecs.a
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SRC="${FINCH_ROOT}/build/src"
OBJ="${FINCH_ROOT}/build/obj/AudioToolboxCodecs"
LIB="${OBJ}/libcodecs.a"
JOBS="${FINCH_BUILD_JOBS:-$(sysctl -n hw.ncpu)}"
PROJECTS="flac opus libogg libvorbis vo-aacenc alac minimp3 libxaac"

# shellcheck disable=SC2086
"${FINCH_ROOT}/tools/fetch-src.sh" ${PROJECTS}
stamp="$(shasum "$0" | cut -d' ' -f1)"
for project in ${PROJECTS}; do stamp+=" $(git -C "${SRC}/${project}" rev-parse HEAD)"; done
if [[ -s "${LIB}" && "$(cat "${OBJ}/stamp" 2>/dev/null)" == "${stamp}" ]]; then exit 0; fi

rm -rf "${OBJ}" && mkdir -p "${OBJ}"
SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
FLAGS="-arch arm64e -mmacosx-version-min=26.0 -isysroot ${SDKROOT} -O2 -DNDEBUG -fvisibility=hidden -w"
commands="${OBJ}/commands"
: >"${commands}"

compile() { # compile PROJECT "FLAGS" SOURCE...
    local project="$1" flags="$2" source object compiler
    shift 2
    for source in "$@"; do
        object="${OBJ}/${project}-$(basename "${source%.*}").o"
        compiler=clang
        [[ "${source}" == *.cpp ]] && compiler="clang++ -std=c++17 -fno-exceptions -fno-rtti"
        echo "xcrun ${compiler} ${FLAGS} ${flags} -c '${SRC}/${project}/${source}' -o '${object}'" >>"${commands}"
    done
}

# The sources a list in one of Opus's makefile fragments names.
opus_list() {
    sed -e ':a' -e '/\\$/{' -e 'N' -e 's/\\\n/ /' -e 'ba' -e '}' "${SRC}/opus/$1" | sed -n "s/^$2 *= *//p"
}

compile flac "-DFLAC__NO_DLL -DFLAC__NO_ASM -DFLAC__HAS_OGG=0 -DHAVE_STDINT_H -DHAVE_INTTYPES_H -DHAVE_LROUND -DHAVE_FSEEKO \
    -DHAVE_PTHREAD -DCPU_IS_BIG_ENDIAN=0 -DCPU_IS_LITTLE_ENDIAN=1 -DENABLE_64_BIT_WORDS=1 '-DPACKAGE_VERSION=\"1.5.0\"' \
    -I'${SRC}/flac/include' -I'${SRC}/flac/src/libFLAC/include'" \
    src/libFLAC/{bitmath,bitreader,bitwriter,cpu,crc,fixed,float,format,lpc,md5,memory,metadata_object,stream_decoder,stream_encoder,stream_encoder_framing,window}.c
# shellcheck disable=SC2046
compile opus "-DOPUS_BUILD -DUSE_ALLOCA -DHAVE_LRINT -DHAVE_LRINTF -DHAVE_STDINT_H '-DPACKAGE_VERSION=\"1.6.1\"' -I'${SRC}/opus/include' \
    -I'${SRC}/opus/celt' -I'${SRC}/opus/silk' -I'${SRC}/opus/silk/float' -I'${SRC}/opus' -I'${SRC}/opus/src'" \
    $(opus_list celt_sources.mk CELT_SOURCES) $(opus_list silk_sources.mk SILK_SOURCES) \
    $(opus_list silk_sources.mk SILK_SOURCES_FLOAT) $(opus_list opus_sources.mk OPUS_SOURCES) \
    $(opus_list opus_sources.mk OPUS_SOURCES_FLOAT)
compile libogg "-I'${SRC}/libogg/include'" src/bitwise.c
compile libvorbis "-I'${SRC}/libogg/include' -I'${SRC}/libvorbis/include' -I'${SRC}/libvorbis/lib'" \
    lib/{analysis,bitrate,block,codebook,envelope,floor0,floor1,info,lookup,lpc,lsp,mapping0,mdct,psy,registry,res0,sharedbook,smallft,synthesis,window}.c
compile vo-aacenc "-I'${SRC}/vo-aacenc/common/include' -I'${SRC}/vo-aacenc/aacenc/inc' -I'${SRC}/vo-aacenc/aacenc/basic_op'" \
    $(cd "${SRC}/vo-aacenc" && ls aacenc/src/*.c aacenc/basic_op/*.c) common/cmnMemory.c
compile alac "-I'${SRC}/alac/codec'" codec/{ag_dec,ag_enc,dp_dec,dp_enc,matrix_dec,matrix_enc,ALACBitUtilities,EndianPortable}.c \
    codec/{ALACDecoder,ALACEncoder}.cpp
compile libxaac "-I'${SRC}/libxaac/encoder' -I'${SRC}/libxaac/common'" encoder/ixheaace_sbr_rom.c common/ixheaac_esbr_rom.c
compile libxaac "-I'${SRC}/libxaac/decoder' -I'${SRC}/libxaac/common'" decoder/ixheaacd_sbr_rom.c

echo "==> building FLAC, Opus, Vorbis, vo-aacenc and ALAC as a static library"
tr '\n' '\0' <"${commands}" | xargs -0 -n 1 -P "${JOBS}" bash -c
ar rcs "${LIB}" "${OBJ}"/*.o 2>/dev/null
echo "${stamp}" >"${OBJ}/stamp"
