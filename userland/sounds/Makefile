# SPDX-License-Identifier: MIT OR Apache-2.0
# Finch's sounds (mksound.py, made here), where macOS keeps its system sounds: its alert
# sound, and one for each name apps know from macOS.
FINCH := $(abspath ../..)
ROOT  ?= $(FINCH)/build/root
SOUNDS := $(ROOT)/System/Library/Sounds

all: $(SOUNDS)/Tink.aiff

# (one run makes them all)
$(SOUNDS)/Tink.aiff: mksound.py
	python3 mksound.py $(SOUNDS)

.PHONY: all
