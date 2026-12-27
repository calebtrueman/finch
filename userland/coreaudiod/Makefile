# SPDX-License-Identifier: MIT OR Apache-2.0
# finch-audiod, the audio server (docs/design/AUDIO.md); its LaunchDaemon goes in through tools/vm/overlay.txt.
FINCH := $(abspath ../..)
ROOT  ?= $(FINCH)/build/root
CC    := xcrun -sdk macosx clang
CFLAGS := -arch arm64e -mmacosx-version-min=26.4 -O2 -g -Wall -Wextra -Werror -fblocks -Wno-unused-parameter
SOURCES := server.c mixer.c null.c

all: $(ROOT)/usr/libexec/finch-audiod

$(ROOT)/usr/libexec/finch-audiod: $(SOURCES) internal.h driver.h FinchAudioProtocol.h Makefile
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -o $@ $(SOURCES) -framework CoreFoundation -lbsm
	rm -rf $@.dSYM
	codesign -f -s - -i com.apple.audio.coreaudiod $@

.PHONY: all
