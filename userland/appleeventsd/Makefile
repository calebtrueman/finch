# SPDX-License-Identifier: MIT OR Apache-2.0
# finch-appleeventsd: where processes find each other's Apple event ports (appleeventsd.c); its
# LaunchDaemon goes in through the overlays.
FINCH := $(abspath ../..)
ROOT  ?= $(FINCH)/build/root
CC    := xcrun -sdk macosx clang
CFLAGS := -arch arm64e -mmacosx-version-min=26.4 -O2 -Wall -Wextra -Werror -fblocks -Wno-unused-parameter \
          -DOS_OBJECT_USE_OBJC=0

all: $(ROOT)/usr/libexec/finch-appleeventsd

$(ROOT)/usr/libexec/finch-appleeventsd: appleeventsd.c appleeventsd.h
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -o $@ appleeventsd.c -lbsm
	codesign -f -s - -i org.finch.appleeventsd $@

.PHONY: all
