#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# AudioToolbox.framework: Finch's. System sounds (AudioServices.c); AudioFormat's properties (AudioFormat.c, over AudioFormatTables.c:
# Apple's values, tools/audiotoolbox/gen-audio-format.sh); audio files, read and written
# as Apple's writes them (AudioFile.c), and PCM/G.711 sample conversion (AudioConverter.c).
# Compressed audio (AudioConverterCodec.c, AudioCodecs.cpp): AAC Low Complexity, Apple
# Lossless, FLAC, Opus, Vorbis and MP3, over Finch's AAC decoder (AACDecoder.c, and AACReplication.c for High Efficiency) and the open codecs
# codecs.sh builds.
# Audio units (AudioUnit.c): output (over CoreAudio's devices: AudioOutputUnit.c), converter and mixer, and the effect, time and
# instrument units (AudioUnitEffects.c, over AudioUnitEffectTables.c: Apple's parameters
# and presets, tools/audiotoolbox/gen-effect-tables.sh).
#   userland/AudioToolbox/build.sh -> build/root/System/Library/Frameworks/AudioToolbox.framework
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CODECS="${FINCH_ROOT}/build/obj/AudioToolboxCodecs/libcodecs.a"
SRC="${FINCH_ROOT}/build/src"
"${FINCH_ROOT}/userland/AudioToolbox/codecs.sh"
CFLAGS="-I${SRC}/flac/include -DFLAC__NO_DLL -I${SRC}/opus/include -I${SRC}/libogg/include -I${SRC}/libvorbis/include -I${SRC}/vo-aacenc/common/include -I${SRC}/alac/codec -I${SRC}/minimp3 ${CFLAGS:-}" \
    "${FINCH_ROOT}/tools/build-small-framework.sh" \
    /System/Library/Frameworks/AudioToolbox.framework/Versions/A/AudioToolbox 1000 1 com.apple.audio.toolbox.AudioToolbox 1.14 \
    "${FINCH_ROOT}/userland/AudioToolbox/AudioServices.c" "${FINCH_ROOT}/userland/AudioToolbox/AudioFormat.c" \
    "${FINCH_ROOT}/userland/AudioToolbox/AudioConverter.c" \
    "${FINCH_ROOT}/userland/AudioToolbox/AudioConverterCodec.c" "${FINCH_ROOT}/userland/AudioToolbox/AudioCodecs.cpp" "${FINCH_ROOT}/userland/AudioToolbox/AudioCodecComponents.c" \
    "${FINCH_ROOT}/userland/AudioToolbox/AACConfig.c" "${FINCH_ROOT}/userland/AudioToolbox/AACDecoder.c" "${FINCH_ROOT}/userland/AudioToolbox/AACReplication.c" "${FINCH_ROOT}/userland/AudioToolbox/AudioFileCompressed.c" \
    "${FINCH_ROOT}/userland/AudioToolbox/AudioFileOgg.c" "${FINCH_ROOT}/userland/AudioToolbox/AudioFileTags.c" \
    "${FINCH_ROOT}/userland/AudioToolbox/ExtendedAudioFile.c" "${FINCH_ROOT}/userland/AudioToolbox/AudioUnit.c" \
    "${FINCH_ROOT}/userland/AudioToolbox/AudioOutputUnit.c" \
    "${FINCH_ROOT}/userland/AudioToolbox/AudioQueue.c" "${FINCH_ROOT}/userland/AudioToolbox/AudioUnitEffects.c" \
    "${FINCH_ROOT}/userland/AudioToolbox/MusicSequence.c" \
    "${FINCH_ROOT}/userland/AudioToolbox/AUGraph_Finch.c" \
    "${FINCH_ROOT}/userland/AudioToolbox/CoreAudioClock.c" \
    "${FINCH_ROOT}/userland/AudioToolbox/AudioHardwareService_Finch.c" \
    "${FINCH_ROOT}/userland/AudioToolbox/AudioUnitUtilities_Finch.c" \
    "${FINCH_ROOT}/userland/AudioToolbox/AudioUnitEffectTables.c" \
    "${FINCH_ROOT}/userland/AudioToolbox/AudioFormatTables.c" "${FINCH_ROOT}/userland/AudioToolbox/AudioFile.c" \
    -- "${CODECS}" -Wl,-unexported_symbols_list,"${FINCH_ROOT}/userland/AudioToolbox/codecs.unexported" -lc++ \
    -framework CoreFoundation -framework CoreAudio -framework CoreServices

for spec in flac:COPYING.Xiph opus:COPYING libogg:COPYING libvorbis:COPYING vo-aacenc:COPYING vo-aacenc:NOTICE alac:LICENSE minimp3:LICENSE libxaac:LICENSE libxaac:NOTICE; do
    notices="${FINCH_ROOT}/build/root/usr/share/finch/licenses/${spec%%:*}"
    mkdir -p "${notices}"
    cp "${SRC}/${spec%%:*}/${spec#*:}" "${notices}/${spec#*:}"
done
