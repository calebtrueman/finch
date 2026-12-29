# SPDX-License-Identifier: MIT OR Apache-2.0
# finch-fseventsd: tells processes what changes in the file system (fseventsd.c); its LaunchDaemon goes in
# through the overlays. <sys/fsevents.h>, the kernel's interface, comes from Finch's SDK, built from xnu (APSL).
FINCH := $(abspath ../..)
ROOT  ?= $(FINCH)/build/root
CC    := xcrun -sdk macosx clang
CFLAGS := -arch arm64e -mmacosx-version-min=26.4 -O2 -Wall -Wextra -Werror -fblocks -Wno-unused-parameter \
          -DOS_OBJECT_USE_OBJC=0 -idirafter $(FINCH)/build/sdk/include

all: $(ROOT)/usr/libexec/finch-fseventsd

$(ROOT)/usr/libexec/finch-fseventsd: fseventsd.c fseventsd.h fseventsd.entitlements
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -o $@ fseventsd.c -lbsm -lsandbox -framework CoreFoundation
	codesign -f -s - -i org.finch.fseventsd --entitlements fseventsd.entitlements $@

.PHONY: all
