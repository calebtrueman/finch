# SPDX-License-Identifier: MIT OR Apache-2.0
# finch-usernotificationcenter: shows CFUserNotification alerts (a per-user agent; its
# job, org.finch.usernotificationcenter.plist, goes in through the overlays).
FINCH := $(abspath ../..)
ROOT  ?= $(FINCH)/build/root
CC    := xcrun -sdk macosx clang
CFLAGS := -arch arm64e -mmacosx-version-min=26.4 -O2 -Wall -Wextra -Werror -fblocks -Wno-unused-parameter

all: $(ROOT)/usr/libexec/finch-usernotificationcenter

$(ROOT)/usr/libexec/finch-usernotificationcenter: usernotificationcenter.m
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ usernotificationcenter.m -framework AppKit -lbsm
	codesign -f -s - -i org.finch.usernotificationcenter $@

.PHONY: all
