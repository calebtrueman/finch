# SPDX-License-Identifier: MIT OR Apache-2.0
# dirhelper: users' folders in /var/folders (its job goes in through the overlays).
# Its signing identifier is Finch's own, as trustd's.
FINCH := $(abspath ../..)
ROOT  ?= $(FINCH)/build/root
CC    := xcrun -sdk macosx clang
CFLAGS := -arch arm64e -mmacosx-version-min=26.4 -O2 -Wall -Wextra -Werror -fblocks

all: $(ROOT)/usr/libexec/dirhelper

$(ROOT)/usr/libexec/dirhelper: dirhelper.c ../libsystem/coreservices/dirhelper_priv.h
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -DOS_OBJECT_USE_OBJC=0 -o $@ dirhelper.c -lbsm
	codesign -f -s - -i org.finch.dirhelper $@

.PHONY: all
