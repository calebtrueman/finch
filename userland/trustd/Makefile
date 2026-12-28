# SPDX-License-Identifier: MIT OR Apache-2.0
# trustd: Security's trust evaluation for processes whose sandbox refuses the system's roots
# Its signing identifier is Finch's own: the kernel refuses com.apple.trustd to anyone but Apple.
# (after Security and libsandbox; its jobs and profile go in through the overlays).
FINCH := $(abspath ../..)
ROOT  ?= $(FINCH)/build/root
CC    := xcrun -sdk macosx clang
CFLAGS := -arch arm64e -mmacosx-version-min=26.4 -O2 -Wall -Wextra -Werror -fblocks -Wno-deprecated-declarations
SBPLC := $(FINCH)/build/obj/libsandbox/sbplc

all: $(ROOT)/usr/libexec/trustd

$(ROOT)/usr/libexec/trustd: trustd.c ../Security/SecTrustService.h com.apple.trustd.sb
	@mkdir -p $(dir $@)
	[ -x $(SBPLC) ] || $(MAKE) -C ../libsandbox sbplc
	$(SBPLC) -I ../sandbox-profiles -D HOME=/Users/check -D LIBRARY=/Library $(CURDIR)/com.apple.trustd.sb > /dev/null
	$(CC) $(CFLAGS) -DOS_OBJECT_USE_OBJC=0 -o $@ trustd.c -Wl,-F$(ROOT)/System/Library/Frameworks -framework Security -framework CoreFoundation
	codesign -f -s - -i org.finch.trustd $@

.PHONY: all
