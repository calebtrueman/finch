# SPDX-License-Identifier: MIT OR Apache-2.0
# Finch userland tests, installed into the VM image as /usr/local/bin/finch-*.
OUT     ?= ../../build/userland
CC      := xcrun -sdk macosx clang
CFLAGS  := -arch arm64e -mmacosx-version-min=26.0 -O2 -Wall -Wextra -Werror
CXX     := xcrun -sdk macosx clang++
include ../../tools/constants/frameworks.mk
SDKROOT := $(shell xcrun --sdk macosx --show-sdk-path)
CONSTANT_TEST_LINKS := $(foreach path,$(CONSTANT_TEST_FRAMEWORK_SEARCH_PATHS),-F$(SDKROOT)/$(path)) \
	$(foreach framework,$(CONSTANT_TEST_FRAMEWORKS),-framework $(framework))

all: $(OUT)/finch-ca-webkit-test $(OUT)/finch-constants-test
all: $(OUT)/finch-foundation-private-test
all: $(OUT)/finch-javascriptcore-test $(OUT)/finch-javascriptcore-swift-test
all: $(OUT)/finch-cf-usernotification-test
all: $(OUT)/finch-foundation-old-test $(OUT)/finch-foundation-data-errors-test
all: $(OUT)/finch-swift-text-test
all: $(OUT)/finch-swift-values-test
all: $(OUT)/finch-swift-messages-test
all: $(OUT)/finch-foundation-values-test
all: $(OUT)/finch-swift-predicate-test
all: $(OUT)/finch-predicate-options-test
all: $(OUT)/finch-coreservices-additions-test
all: $(OUT)/finch-coreservices-locales-test
all: $(OUT)/finch-coreservices-threads-test
all: $(OUT)/finch-coreservices-time-manager-test
all: $(OUT)/finch-coreservices-mp-timers-test
all: $(OUT)/finch-coreservices-identity-test
all: $(OUT)/finch-media-player-test $(OUT)/finch-media-accessibility-test
all: $(OUT)/finch-corebluetooth-test $(OUT)/finch-corebluetooth-unsupported-test
all: $(OUT)/finch-libsandbox-test $(OUT)/finch-quarantine-process-test $(OUT)/finch-socket-wait-test
all: $(OUT)/finch-sandbox-enforcement-proof-test $(OUT)/finch-sandbox-profile-test
all: $(OUT)/finch-notify-access-test $(OUT)/finch-sandbox-request-test
all: $(OUT)/finch-notify-path-access-test
all: $(OUT)/finch-notify-restart-test
all: $(OUT)/finch-notify-path-lifecycle-test
all: $(OUT)/finch-notify-path-direct-test
all: $(OUT)/finch-notify-path-cancel-test
all: $(OUT)/finch-notify-path-permission-test
all: $(OUT)/finch-bootstrap-failure-test
all: $(OUT)/finch-cryptotokenkit-test $(OUT)/finch-cryptotokenkit-empty-test
all: $(OUT)/finch-widgetkit-test
all: $(OUT)/finch-avcapture-test $(OUT)/finch-coreaudio-hal-test $(OUT)/finch-avcomposition-test $(OUT)/finch-avcompose-test $(OUT)/finch-avexport-media-test $(OUT)/finch-appkit-screenrecord-test $(OUT)/finch-avaudiomix-test $(OUT)/finch-avmetadata-group-test $(OUT)/finch-avaudiomix-output-test $(OUT)/finch-avvideocomposition-test $(OUT)/finch-avmedia-selection-test $(OUT)/finch-avwriter-media-test $(OUT)/finch-avmovie-test $(OUT)/finch-avmutable-movie-test $(OUT)/finch-avrender-sync-test $(OUT)/finch-avasset-compat-test $(OUT)/finch-avvariant-test $(OUT)/finch-avmusic-event-test $(OUT)/finch-avaudio-recorder-test $(OUT)/finch-avaudio-sequencer-test $(OUT)/finch-avaudio-midi-player-test $(OUT)/finch-avcaption-test $(OUT)/finch-avcaption-group-test $(OUT)/finch-avcaption-conformer-test $(OUT)/finch-avcaption-validator-test $(OUT)/finch-avcaption-renderer-test $(OUT)/finch-avsample-cursor-test $(OUT)/finch-avsample-buffer-generator-test $(OUT)/finch-avsample-buffer-layer-test $(OUT)/finch-avsample-reference-test $(OUT)/finch-avvideo-composition-reader-test $(OUT)/finch-avtext-style-test $(OUT)/finch-avdownload-values-test $(OUT)/finch-avtimeformatter-test $(OUT)/finch-avmedia-data-collector-test $(OUT)/finch-avcontent-auth-test $(OUT)/finch-avaudio-renderer-test

$(OUT)/finch-constants-test: constants-test.m ../../tools/constants/frameworks.mk
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -o $@ $< -framework Foundation $(CONSTANT_TEST_LINKS)

$(OUT)/finch-javascriptcore-test: javascriptcore-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework Foundation -framework JavaScriptCore -framework CoreGraphics
$(OUT)/finch-javascriptcore-swift-test: javascriptcore-swift-test.swift
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -swift-version 5 -O -warnings-as-errors -parse-as-library -o $@ $<
$(OUT)/finch-media-player-test: media-player-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -fblocks -Wno-availability -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework MediaPlayer
$(OUT)/finch-media-accessibility-test: media-accessibility-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-availability -Wno-deprecated-declarations -o $@ $< -framework MediaAccessibility -framework CoreGraphics -framework CoreFoundation -framework Foundation
$(OUT)/finch-corebluetooth-test: corebluetooth-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-availability -Wno-deprecated-declarations -o $@ $< -framework CoreBluetooth
$(OUT)/finch-corebluetooth-unsupported-test: corebluetooth-unsupported-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-availability -Wno-deprecated-declarations -o $@ $< -framework CoreBluetooth
$(OUT)/finch-libsandbox-test: libsandbox-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -o $@ $< -lsandbox
$(OUT)/finch-socket-wait-test: socket-wait-test.c ../Foundation/FinchSocketWait.h
	$(CC) $(CFLAGS) -o $@ $<

$(OUT)/finch-quarantine-process-test: quarantine-process-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $<
$(OUT)/finch-cryptotokenkit-test: cryptotokenkit-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-availability -Wno-deprecated-declarations -o $@ $< -framework CryptoTokenKit
$(OUT)/finch-cryptotokenkit-empty-test: cryptotokenkit-empty-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -fblocks -Wno-availability -Wno-deprecated-declarations -o $@ $< -framework CryptoTokenKit
$(OUT)/finch-widgetkit-test: widgetkit-test.swift
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -parse-as-library -O -o $@ $< -framework WidgetKit

all: $(OUT)/finch-appkit-keyboard-window-test $(OUT)/finch-appkit-resize-window-test $(OUT)/finch-appkit-cursor-window-test $(OUT)/finch-appkit-tooltip-window-test $(OUT)/finch-appkit-titlebar-window-test $(OUT)/finch-appkit-pointer-test $(OUT)/finch-appkit-titlebar-test $(OUT)/finch-imagekit-views-test $(OUT)/finch-markdown-test $(OUT)/finch-security-import-test $(OUT)/finch-security-legacy-test $(OUT)/finch-security-revocation-test $(OUT)/finch-network-c-test $(OUT)/finch-pasteboard-rich-test $(OUT)/finch-filewrapper-rtfd-test $(OUT)/finch-coredata-binary-test $(OUT)/finch-appkit-classes-test $(OUT)/finch-coredata-xml-test $(OUT)/finch-do-test $(OUT)/finch-coredata-hash-test $(OUT)/finch-coredata-classes-test $(OUT)/finch-coredata-migration-test $(OUT)/finch-coredata-stores-test $(OUT)/finch-appkit-edges-test $(OUT)/finch-foundation-edges-test $(OUT)/finch-websocket-test $(OUT)/finch-new-classes-test $(OUT)/finch-file-replace-test $(OUT)/finch-distnotify-test $(OUT)/finch-coresymbolication-test $(OUT)/finch-cf-classes-test $(OUT)/finch-cf-associated-test $(OUT)/finch-appkit-containers2-test $(OUT)/finch-appkit-misc2-test $(OUT)/finch-swift-runtime-test $(OUT)/finch-coreservices-test $(OUT)/finch-security-core-test $(OUT)/finch-security-roots-test $(OUT)/finch-sysconfig-core-test $(OUT)/finch-appkit-gestures-test $(OUT)/finch-appkit-controls2-test $(OUT)/finch-libsystem-test $(OUT)/finch-xpc-service-test $(OUT)/finch-launch-bench $(OUT)/finch-cxx-test $(OUT)/finch-objc-test $(OUT)/finch-crypto-test $(OUT)/finch-log-test $(OUT)/finch-hardened-test $(OUT)/finch-debuggee $(OUT)/finch-introspect-test $(OUT)/finch-socket-test $(OUT)/finch-cf-test $(OUT)/finch-swift-hello $(OUT)/finch-dlopen $(OUT)/finch-pam-test $(OUT)/finch-compression-test $(OUT)/finch-bridge-test $(OUT)/finch-forward-test $(OUT)/finch-foundation-test $(OUT)/finch-runtime-test $(OUT)/finch-files-test $(OUT)/finch-intl-test $(OUT)/finch-kvc-test $(OUT)/finch-data-test $(OUT)/finch-archive-test $(OUT)/finch-collections-test $(OUT)/finch-misc-test $(OUT)/finch-streams-test $(OUT)/finch-predicate-test $(OUT)/finch-documents-test $(OUT)/finch-cg-test $(OUT)/finch-cg-overlay-test $(OUT)/finch-foundation-overlay-test $(OUT)/finch-cg-draw-test $(OUT)/finch-ct-test $(OUT)/finch-ct-layout-test $(OUT)/finch-ct-fonts-test $(OUT)/finch-ctfonts-test $(OUT)/finch-font-replacements-test $(OUT)/finch-ws-test $(OUT)/finch-appkit-core-test $(OUT)/finch-appkit-window-test $(OUT)/finch-nib-test $(OUT)/finch-appkit-document-test $(OUT)/finch-uti-test $(OUT)/finch-quartzcore-test $(OUT)/finch-calayer-test $(OUT)/finch-cfnotify-test $(OUT)/finch-l10n-test $(OUT)/finch-appkit-containers-test $(OUT)/finch-app-test $(OUT)/apps/Hello.app/Contents/MacOS/Hello $(OUT)/finch-measurement-test $(OUT)/finch-xmlparser-test $(OUT)/finch-imageio-test $(OUT)/finch-cgpdf-test $(OUT)/finch-uifoundation-test $(OUT)/finch-appkit-draw-test $(OUT)/finch-appkit-menu-test $(OUT)/finch-appkit-menu-window-test $(OUT)/finch-appkit-controls-test $(OUT)/finch-appkit-controls-window-test $(OUT)/finch-appkit-fieldwork-controls-test $(OUT)/finch-appkit-fieldwork-windows-test $(OUT)/finch-rail-test $(OUT)/finch-instrumentbar-test $(OUT)/finch-filemanager-test $(OUT)/finch-ws-input-test $(OUT)/finch-ws-session-test $(OUT)/finch-loginwindow-test $(OUT)/finch-login-driver $(OUT)/finch-appkit-secure-window-test $(OUT)/finch-system-display-test $(OUT)/finch-appkit-text-test $(OUT)/finch-appkit-text-window-test $(OUT)/finch-textkit2-test $(OUT)/finch-appkit-bindings-test $(OUT)/finch-appkit-layout-test $(OUT)/finch-appkit-panels-test $(OUT)/finch-appkit-panels-window-test $(OUT)/apps/FinchXPCTest.app/Contents/MacOS/finch-nsxpc-test $(OUT)/finch-imagekit-test $(OUT)/apps/AssetsTest.app/Contents/MacOS/finch-assets-test $(OUT)/finch-appkit-tables-test $(OUT)/finch-appkit-tables-window-test $(OUT)/finch-swift-overlay-test $(OUT)/finch-rtf-test $(OUT)/finch-filecoordinator-test $(OUT)/finch-textfinder-test $(OUT)/finch-ruler-test $(OUT)/finch-textblock-test $(OUT)/finch-combine-test $(OUT)/finch-cftokenizer-test $(OUT)/finch-urlsession-test $(OUT)/finch-security-test $(OUT)/finch-sysconfig-test $(OUT)/finch-typedstream-test $(OUT)/finch-tiff-test $(OUT)/finch-colorsync-test $(OUT)/finch-colorsync-devices-test $(OUT)/finch-iconservices-test $(OUT)/finch-smallprivate-test $(OUT)/finch-quicklook-test $(OUT)/finch-exports-test $(OUT)/finch-cookies-test $(OUT)/finch-foundation-more-test $(OUT)/finch-appkit-values-test $(OUT)/finch-hiservices-test $(OUT)/finch-scripting-test $(OUT)/finch-cfnetwork-test $(OUT)/finch-coreimage-test $(OUT)/finch-cgevent-test $(OUT)/finch-keylayout-test $(OUT)/finch-appkit-statusbar-test $(OUT)/finch-contacts-test $(OUT)/finch-accounts-test $(OUT)/finch-metal-test $(OUT)/finch-iosurface-test $(OUT)/finch-gss-test $(OUT)/finch-cfurl-test $(OUT)/finch-pasteboard-test $(OUT)/finch-coremedia-test $(OUT)/finch-corevideo-test $(OUT)/finch-audiotoolbox-test $(OUT)/finch-audioconverter-test $(OUT)/finch-applescript-test $(OUT)/finch-fileversion-test $(OUT)/finch-textformats-test $(OUT)/finch-worddoc-test $(OUT)/finch-security-import-keychain-test $(OUT)/finch-security-preferences-test $(OUT)/finch-keylayouts-test $(OUT)/finch-settings-system-test

all: $(OUT)/finch-appkit-containers2-render-test $(OUT)/finch-appkit-controls2-render-test $(OUT)/finch-appkit-color-browser-render-test
all: $(OUT)/finch-console-policy-test
all: $(OUT)/finch-cg-api-test $(OUT)/finch-cg-hdr-test $(OUT)/finch-cg-private-test $(OUT)/finch-cg-region-test $(OUT)/finch-coreservices-option-keys-test
all: $(OUT)/finch-cfxml-test
all: $(OUT)/finch-cf-bundle-arch-test
all: $(OUT)/finch-cf-preferences-container-test
all: $(OUT)/finch-appkit-gaps-test
all: $(OUT)/finch-urlsession-private-test $(OUT)/finch-urlsession-become-test
all: $(OUT)/finch-urlsession-trust-test
all: $(OUT)/finch-network-test $(OUT)/finch-network-loopback-test $(OUT)/finch-network-stress-test $(OUT)/finch-network-tls-listener-test $(OUT)/finch-network-tls-metadata-test $(OUT)/finch-network-listener-port-test $(OUT)/finch-network-interface-test $(OUT)/finch-network-datagrams-test $(OUT)/finch-network-quic-test $(OUT)/finch-network-dtls-test $(OUT)/finch-network-relay-test $(OUT)/finch-network-relay-refusal-test $(OUT)/finch-urlsession-relay-test $(OUT)/finch-network-proxy-test $(OUT)/finch-network-proxy-auth-test $(OUT)/finch-urlsession-proxy-test $(OUT)/finch-urlsession-proxy-auth-test $(OUT)/finch-network-websocket-test $(OUT)/finch-network-framer-test $(OUT)/finch-network-structured-test $(OUT)/finch-network-c-protocols-test
all: $(OUT)/finch-accelerate-test $(OUT)/finch-vdsp-test $(OUT)/finch-vmisc-test $(OUT)/finch-blas-test $(OUT)/finch-vimage-test $(OUT)/finch-quadrature-test $(OUT)/finch-linearalgebra-test $(OUT)/finch-sparseblas-test $(OUT)/finch-sparse-test
all: $(OUT)/finch-urlsession-http2-test $(OUT)/finch-urlsession-http3-test $(OUT)/finch-urlsession-coding-test $(OUT)/finch-urlsession-keepalive-test $(OUT)/finch-defaults-arguments-test $(OUT)/finch-bootstrap-register-test $(OUT)/finch-data-detector-test $(OUT)/finch-content-types-test
all: $(OUT)/finch-blas-args-test
all: $(OUT)/finch-lapack-test $(OUT)/finch-lapack-qz-test
all: $(OUT)/finch-bnns-test
all: $(OUT)/finch-videotoolbox-test
all: $(OUT)/finch-contacts-search-links-test
all: $(OUT)/finch-contacts-search-links-fetch-test
all: $(OUT)/finch-contacts-search-links-swift-test
all: $(OUT)/finch-opendirectory-objects-test

$(OUT)/finch-opendirectory-objects-test: opendirectory-objects-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fno-objc-arc -o $@ $< -framework OpenDirectory -framework Foundation

# ContactsUI, CoreSpotlight and LinkPresentation against the local Contacts store,
# Finch's searchable index and Finch Foundation's URL loader.
$(OUT)/finch-contacts-search-links-test: contacts-search-links-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< \
	    -framework ContactsUI -framework Contacts -framework CoreSpotlight -framework LinkPresentation -framework AppKit -framework Foundation

# Finch-only URL loading check. Apple's provider waits on its metadata service in a plain
# command-line process, so the comparison run covers the stable link-card API instead.
$(OUT)/finch-contacts-search-links-fetch-test: $(OUT)/finch-contacts-search-links-test
	ln -sf finch-contacts-search-links-test $@

# CoreSpotlight's Swift async search sequence, compared with Apple's overlay.
$(OUT)/finch-contacts-search-links-swift-test: contacts-search-links-swift-test.swift
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -parse-as-library -O -o $@ $< \
	    -framework CoreSpotlight -framework Foundation
	codesign -f -s - -i org.finch.test.contacts-search-links-swift $@

all: $(OUT)/finch-avfoundation-overlay-test $(OUT)/finch-avfoundation-async-test $(OUT)/finch-avcomposition-overlay-test $(OUT)/finch-avmedia-modes-test

# The umbrella's vDSP, vImage, vForce, BLAS and LAPACK calls, compared with Apple's.
$(OUT)/finch-accelerate-test: accelerate-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -o $@ $< -framework Accelerate -framework CoreGraphics
	codesign -f -s - -i org.finch.test.accelerate $@

# vDSP across its families (diff Apple's and Finch's).
$(OUT)/finch-vdsp-test: vdsp-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -o $@ $< -framework Accelerate

# Quadrature's integrators (diff Apple's and Finch's).
$(OUT)/finch-quadrature-test: quadrature-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $< -framework Accelerate

# LinearAlgebra's objects, statuses and results (diff Apple's and Finch's).
$(OUT)/finch-linearalgebra-test: linearalgebra-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $< -framework Accelerate -lobjc

# Sparse BLAS for all four scalar types (diff Apple's and Finch's).
$(OUT)/finch-sparseblas-test: sparseblas-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $< -framework Accelerate

# libSparse conversion, multiplication and iterative solvers (diff Apple's and Finch's).
$(OUT)/finch-sparse-test: sparse-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -w -o $@ $< -framework Accelerate

# What every BLAS routine does with bad arguments (diff Apple's and Finch's).
$(OUT)/blas-args.c: blas-args.py
	@mkdir -p $(OUT)
	./blas-args.py "$$(xcrun --sdk macosx --show-sdk-path)/System/Library/Frameworks/Accelerate.framework/Versions/A/Frameworks/vecLib.framework/Versions/A/Headers" > $@

$(OUT)/finch-blas-args-test: blas-args-test.c $(OUT)/blas-args.c
	$(CC) $(CFLAGS) -w -I$(OUT) -o $@ $< -framework Accelerate

# LAPACK's drivers in four types, tuning tables, the CLAPACK interface and every routine's argument
# checks (diff Apple's and Finch's); and the large QZ problems that crash macOS's (Finch only).
$(OUT)/lapack-args.c: lapack-args.py
	@mkdir -p $(OUT)
	./lapack-args.py "$$(xcrun --sdk macosx --show-sdk-path)/System/Library/Frameworks/Accelerate.framework/Versions/A/Frameworks/vecLib.framework/Versions/A/Headers" > $@

$(OUT)/finch-lapack-test: lapack-test.c lapack-numeric.inc $(OUT)/lapack-args.c
	$(CC) $(CFLAGS) -w -I$(OUT) -o $@ $< -framework Accelerate

$(OUT)/finch-lapack-qz-test: lapack-test.c lapack-numeric.inc $(OUT)/lapack-args.c
	$(CC) $(CFLAGS) -w -DLAPACK_QZ -I$(OUT) -o $@ $< -framework Accelerate

# BNNS against Apple's, results and return codes (diff Apple's and Finch's).
$(OUT)/finch-bnns-test: bnns-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -w -o $@ $< -framework Accelerate

# vImage function by function, hashed outputs (diff Apple's and Finch's).
$(OUT)/finch-vimage-test: vimage-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -o $@ $< -framework Accelerate -framework CoreGraphics -framework CoreVideo -framework CoreFoundation

# BLAS levels 1-3 through CBLAS, Fortran, legacy and ILP64 (diff Apple's and Finch's).
$(OUT)/finch-blas-test: blas-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -o $@ $< -framework Accelerate

# vecLib's libvMisc: vForce, vfp, vBasicOps, vBigNum, vectorOps (diff Apple's and Finch's).
$(OUT)/finch-vmisc-test: vmisc-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -o $@ $< -framework Accelerate

# VideoToolbox's software encode/decode, pixel transfer and rotation against Apple's.
$(OUT)/finch-videotoolbox-test: videotoolbox-test.c videotoolbox-bframes.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $< -framework VideoToolbox -framework CoreMedia -framework CoreVideo -framework CoreGraphics -framework CoreFoundation

all: $(OUT)/finch-videotoolbox-vp8-test
$(OUT)/finch-videotoolbox-vp8-test: videotoolbox-vp8-test.c webvideo-vp8.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-four-char-constants -o $@ $< -framework VideoToolbox -framework CoreMedia -framework CoreVideo -framework CoreGraphics -framework CoreFoundation

all: $(OUT)/finch-cloudkit-test $(OUT)/finch-cloudkit-unavailable-test $(OUT)/finch-coredata-test
all: $(OUT)/finch-text-metrics-test
all: $(OUT)/finch-appkit-button-metrics-test
all: $(OUT)/finch-pdfkit-test $(OUT)/finch-pdfkit-annotations-test $(OUT)/finch-pdfkit-text-test $(OUT)/finch-pdfkit-view-test $(OUT)/finch-avkit-test
all: $(OUT)/finch-intents-test

# Intents value objects, secure coding, Siri's unavailable state and Finch's local store.
$(OUT)/finch-intents-test: intents-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-availability -o $@ $< -framework Intents -framework Foundation

all: $(OUT)/finch-gamepads-test
$(OUT)/finch-gamepads-test: gamepads-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-comparison -o $@ $< -framework GameController -framework Foundation

all: $(OUT)/finch-gamecontroller-test
all: $(OUT)/finch-vision-test

# GameController snapshot profiles and the framework image loaded by each run.
$(OUT)/finch-gamecontroller-test: gamecontroller-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fno-objc-arc -Wno-deprecated-declarations -o $@ $< -framework GameController -framework Foundation

# Vision's deterministic geometry, barcode, horizon, registration and model errors.
$(OUT)/finch-vision-test: vision-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fno-objc-arc -Wno-deprecated-declarations -Wno-availability -o $@ $< \
	    -framework Vision -framework CoreImage -framework CoreGraphics -framework CoreMedia -framework CoreVideo -framework ImageIO -framework Foundation

# CoreML: the data classes and errors; and little models of each operation, layer and simple kind
# (written by the scripts in coreml/), compiled, loaded and run, for tools/coreml_comparison.py.
all: $(OUT)/finch-coreml-test $(OUT)/finch-coreml-models-test $(OUT)/coreml-models/.made
$(OUT)/finch-coreml-test: coreml-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-nonnull -o $@ $< \
	    -framework CoreML -framework CoreVideo -framework CoreGraphics -framework ImageIO -framework Foundation
$(OUT)/finch-coreml-models-test: coreml-models-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework CoreML -framework CoreVideo -framework Foundation
$(OUT)/coreml-models/.made: coreml/ops.py coreml/kinds.py coreml/milwriter.py
	@mkdir -p $(OUT)/coreml-models
	python3 coreml/ops.py $(OUT)/coreml-models
	python3 coreml/kinds.py $(OUT)/coreml-models
	@touch $@

# CloudKit's offline record, sharing, subscription and sync data models.
$(OUT)/finch-cloudkit-test: cloudkit-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -o $@ $< -framework CloudKit -framework Foundation

# Finch's no-account response for local CloudKit requests.
$(OUT)/finch-cloudkit-unavailable-test: cloudkit-unavailable-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -o $@ $< -framework CloudKit -framework Foundation

# Entities' classes, their accessors, and fetched results controllers.
all: $(OUT)/finch-coredata-entities-test
$(OUT)/finch-coredata-entities-test: coredata-entities-test.swift
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -O -o $@ $< -framework CoreData
	codesign -f -s - -i org.finch.test.coredata-entities $@

# SQLite stores with every kind of property and history, read by the other CoreData; conflicts.
all: $(OUT)/finch-coredata-sqlite-test $(OUT)/finch-coredata-conflicts-test $(OUT)/finch-coredata-validation-test $(OUT)/finch-coredata-objects-test
$(OUT)/finch-coredata-sqlite-test: coredata-sqlite-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework CoreData -framework Foundation -lsqlite3

$(OUT)/finch-coredata-conflicts-test $(OUT)/finch-coredata-validation-test $(OUT)/finch-coredata-objects-test: $(OUT)/finch-%: %.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework CoreData -framework Foundation

all: $(OUT)/finch-coredata-overlay-test
$(OUT)/finch-coredata-overlay-test: coredata-overlay-test.swift
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -O -module-name overlaytest -o $@ $< -framework CoreData
	codesign -f -s - -i org.finch.test.coredata-overlay $@

# Files replaced, destroyed and moved under those who use them, and who is told of a change.
all: $(OUT)/finch-coredata-files-test
$(OUT)/finch-coredata-files-test: coredata-files-test.swift
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -O -module-name filestest -o $@ $< -framework CoreData
	codesign -f -s - -i org.finch.test.coredata-files $@

# Compiled-model loading, fetches and SQLite stores shared with Apple's CoreData.
$(OUT)/finch-coredata-test: coredata-test.swift $(OUT)/CoreDataTest.momd
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -O -o $@ $< -framework CoreData
	codesign -f -s - -i org.finch.test.coredata $@

$(OUT)/CoreDataTest.momd: CoreDataTest.xcdatamodeld/CoreDataTest.xcdatamodel/contents
	@mkdir -p $(OUT)
	xcrun momc CoreDataTest.xcdatamodeld $@

$(OUT)/finch-console-policy-test: console-policy-test.c ../finch-init/console-policy.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $<

# Guest-only fixed-profile kernel checks; never run this against the host kernel.
$(OUT)/finch-bootstrap-failure-test: FORCE
	$(MAKE) -C ../libxpc guest-bootstrap-failure-test GUEST_BOOTSTRAP_FAILURE_TEST="$(abspath $@)"

.PHONY: FORCE
FORCE:

$(OUT)/finch-sandbox-enforcement-proof-test: sandbox-enforcement-proof-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -idirafter ../../build/sdk/include -o $@ $<

# Guest-only: Finch's compiled profiles end to end (libsandbox, FinchSandbox).
$(OUT)/finch-sandbox-profile-test: sandbox-profile-test.c jit.entitlements
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -idirafter ../../build/sdk/include -o $@ $< -framework IOKit
	codesign -f -s - --entitlements jit.entitlements $@

$(OUT)/finch-sandbox-request-test: sandbox-request-test.c ../../kernel/include/finch_sandbox_abi.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -idirafter ../../build/sdk/include -o $@ $<

$(OUT)/finch-notify-access-test: notify-access-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fblocks -o $@ $<

$(OUT)/finch-notify-path-access-test: notify-path-access-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fblocks -o $@ $<

$(OUT)/finch-notify-restart-test: notify-restart-test.c ../../kernel/include/finch_sandbox_abi.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fblocks -idirafter ../../build/sdk/include -o $@ $<

$(OUT)/finch-notify-path-lifecycle-test: notify-path-lifecycle-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fblocks -o $@ $<

$(OUT)/finch-notify-path-direct-test: notify-path-direct-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fblocks -Wno-deprecated-declarations -idirafter ../../build/sdk/include -o $@ $<

$(OUT)/finch-notify-path-cancel-test: notify-path-cancel-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fblocks -Wno-deprecated-declarations -idirafter ../../build/sdk/include -o $@ $<

$(OUT)/finch-notify-path-permission-test: notify-path-permission-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fblocks -Wno-deprecated-declarations -idirafter ../../build/sdk/include -o $@ $<

# Local application lookup, Apple event values and filesystem services.
$(OUT)/finch-coreservices-test: coreservices-test.m coreservices-uttypes.inc
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework CoreServices -framework Foundation

all: $(OUT)/finch-fsevents-test $(OUT)/finch-fsevents-feed $(OUT)/finch-fseventsd-test
$(OUT)/finch-fseventsd-test: fseventsd-test.c fsevents-host.h $(OUT)/finch-fseventsd-unentitled
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-unused-parameter -Wno-unused-function -Wno-deprecated-declarations -idirafter ../../build/sdk/include -o $@ $< -framework CoreServices

$(OUT)/finch-fsevents-test: fsevents-test.m fsevents-host.h $(OUT)/finch-fsevents-feed $(OUT)/finch-fseventsd-unentitled
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework Foundation -framework CoreServices

# finch-fseventsd without its entitlement, with which macOS doesn't let it run
$(OUT)/finch-fseventsd-unentitled: $(wildcard ../fseventsd/*)
	@mkdir -p $(OUT)
	$(MAKE) -C ../fseventsd
	cp ../../build/root/usr/libexec/finch-fseventsd $@.new
	codesign -f -s - $@.new
	mv $@.new $@

# (only for tests on macOS, where it stands in for the kernel; it is run with macOS's frameworks)
$(OUT)/finch-fsevents-feed: fsevents-feed.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-unused-parameter -idirafter ../../build/sdk/include -o $@ $< -framework CoreServices

all: $(OUT)/finch-coreservices-query-test $(OUT)/finch-coreservices-query-files-test
$(OUT)/finch-coreservices-query-test: coreservices-query-test.m fsevents-host.h $(OUT)/finch-fsevents-feed $(OUT)/finch-fseventsd-unentitled
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework CoreServices -framework Foundation -framework CoreText -framework CoreGraphics
$(OUT)/finch-coreservices-query-files-test: $(OUT)/finch-coreservices-query-test
	ln -sf finch-coreservices-query-test $@

$(OUT)/finch-coreservices-option-keys-test: coreservices-test.m coreservices-uttypes.inc
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework CoreServices -framework Foundation

$(OUT)/finch-coreservices-additions-test: coreservices-additions-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -F$(SDKROOT)/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks \
	    -Wno-deprecated-declarations -o $@ $< -framework CoreServices

$(OUT)/finch-coreservices-locales-test: $(OUT)/finch-coreservices-additions-test
	ln -sf finch-coreservices-additions-test $@

$(OUT)/finch-coreservices-threads-test: $(OUT)/finch-coreservices-additions-test
	ln -sf finch-coreservices-additions-test $@

$(OUT)/finch-coreservices-time-manager-test: $(OUT)/finch-coreservices-additions-test
	ln -sf finch-coreservices-additions-test $@

$(OUT)/finch-coreservices-mp-timers-test: $(OUT)/finch-coreservices-additions-test
	ln -sf finch-coreservices-additions-test $@

$(OUT)/finch-coreservices-identity-test: $(OUT)/finch-coreservices-additions-test
	ln -sf finch-coreservices-additions-test $@

# Finch's supported keys, certificates and explicit unavailable-service errors.
all: $(OUT)/finch-security-trust-settings-test
# Host-only, with local OCSP and CRL servers (tools/test-revocation.sh).
$(OUT)/finch-security-revocation-test: security-revocation-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -o $@ $< -framework Security -framework CoreFoundation
$(OUT)/finch-security-trust-settings-test: security-trust-settings-test.c security-trust-settings-certs.inc
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -o $@ $< -framework Security -framework CoreFoundation

# (tools/test-issuers.sh)
all: $(OUT)/finch-security-issuers-test
$(OUT)/finch-security-issuers-test: security-issuers-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $< -framework Security -framework CoreFoundation

$(OUT)/finch-security-import-test: security-import-test.c security-import-test.inc
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -Wno-nonnull -Wno-missing-field-initializers -o $@ $< -framework Security -framework CoreFoundation

# (the same programs, for Finch only, with an argument)
$(OUT)/finch-security-import-keychain-test: $(OUT)/finch-security-import-test
	cp $< $@
$(OUT)/finch-security-preferences-test: $(OUT)/finch-security-legacy-test
	cp $< $@

$(OUT)/finch-security-legacy-test: security-legacy-test.c security-import-test.inc
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -Wno-nonnull -Wno-missing-field-initializers -o $@ $< -framework Security -framework CoreFoundation

$(OUT)/finch-security-core-test: security-core-test.c security-test-certs.inc
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -o $@ $< -framework Security -framework CoreFoundation

# Local network state and preferences, without a running configd service.
$(OUT)/finch-sysconfig-core-test: sysconfig-core-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -o $@ $< -framework SystemConfiguration -framework CoreFoundation

# Mouse gestures delivered through the view tree (Finch-only).
$(OUT)/finch-appkit-gestures-test: appkit-gestures-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fno-objc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit

# Animation grouping, Touch Bar state, visual effects and small controls.
$(OUT)/finch-appkit-misc2-test: appkit-misc2-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fno-objc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework QuartzCore

# Search, combo, token, date and path controls, compared with Apple's.
$(OUT)/finch-appkit-controls2-test: appkit-controls2-test.m $(OUT)/appkit-controls2-test.nib
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit

$(OUT)/appkit-controls2-test.nib: appkit-controls2-test.xib
	@mkdir -p $(OUT)
	xcrun ibtool --compile $@ $<

# Grids, pages, drawers, popovers, rule editors, browser and color panel.
$(OUT)/finch-appkit-containers2-test: appkit-containers2-test.m appkit-color-browser-test.inc $(OUT)/appkit-containers2-test.nib $(OUT)/appkit-color-browser-test.nib
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fno-objc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit

$(OUT)/appkit-containers2-test.nib: appkit-containers2-test.xib
	@mkdir -p $(OUT)
	xcrun ibtool --compile $@ $<

$(OUT)/appkit-color-browser-test.nib: appkit-color-browser-test.xib
	@mkdir -p $(OUT)
	xcrun ibtool --compile $@ $<

# Finch's drawn controls and containers, with clicks and keys.
$(OUT)/finch-appkit-controls2-render-test: appkit-controls2-render-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit

$(OUT)/finch-appkit-containers2-render-test: appkit-containers2-render-test.m ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fno-objc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics

$(OUT)/finch-appkit-color-browser-render-test: appkit-color-browser-render-test.m appkit-color-browser-test.inc
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fno-objc-arc -Wno-unused-parameter -Wno-unused-function -Wno-deprecated-declarations -o $@ $< -framework AppKit

$(OUT)/finch-libsystem-test: libsystem-test.c jit.entitlements
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $<
	codesign -f -s - -i org.finch.test.libsystem --entitlements jit.entitlements $@

# On the host, pass Finch's libcompression to check it against Apple's:
#   finch-compression-test build/root/usr/lib/libcompression.dylib
$(OUT)/finch-compression-test: compression-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $< -lcompression

$(OUT)/finch-pam-test: pam-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $< -lpam

$(OUT)/finch-dlopen: dlopen-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $<

# Swift on Finch's own libswiftCore (userland/swift). Built with Xcode's
# swiftc; runs against Finch's runtime in the VM.
$(OUT)/finch-swift-hello: swift-hello.swift
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -O -o $@ $<
	codesign -f -s - -i org.finch.test.swift $@

$(OUT)/finch-swift-runtime-test: swift-runtime-test.swift
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -parse-as-library -O -o $@ $<
	codesign -f -s - -i org.finch.test.swift-runtime $@

# Swift CryptoKit through Finch's CryptoKit.framework, compared with Apple's.
all: $(OUT)/finch-cryptokit-test
$(OUT)/finch-cryptokit-test: cryptokit-test.swift
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -O -o $@ $<
	codesign -f -s - -i org.finch.test.cryptokit $@

# The Swift overlays (Foundation's and AppKit's Swift halves, /usr/lib/swift's
# overlay libraries): same output against Apple's and Finch's. On the host:
#   DYLD_FRAMEWORK_PATH=build/root/System/Library/Frameworks:build/root/System/Library/PrivateFrameworks \
#   DYLD_LIBRARY_PATH=build/root/usr/lib/swift build/userland/finch-swift-overlay-test
# It doesn't link the overlays it doesn't use (import AppKit would weakly link
# Metal's, Spatial's, ...): on the host those would come from Apple's
# cache and bring Apple's frameworks with them.
$(OUT)/finch-swift-overlay-test: swift-overlay-test.swift
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -O -o $@ $< \
	    $(foreach l,Metal Spatial OSLog UniformTypeIdentifiers CoreImage QuartzCore simd,-Xfrontend -disable-autolink-library -Xfrontend swift$(l))
	codesign -f -s - -i org.finch.test.swift-overlay $@

# NSURLSession over HTTP/2 against a server of its own, compared with Apple's.
CRYPTO := ../../build/obj/corecrypto-openssl
all: $(OUT)/finch-urlsession-redirects-test
$(OUT)/finch-urlsession-redirects-test: urlsession-redirects-test.m $(OUT)/finch-urlsession-http2-test
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -I$(CRYPTO)/include -I../../build/src/openssl/include -o $@ urlsession-redirects-test.m \
	    $(OUT)/http2-test-server.o ../../build/obj/nghttp2/libnghttp2.a $(CRYPTO)/libssl.a $(CRYPTO)/libcrypto.a -framework Foundation
	codesign -f -s - $@ 2>/dev/null

$(OUT)/finch-urlsession-http2-test: urlsession-http2-test.m http2-test-server.c ../Foundation/nghttp2.sh $(CRYPTO)/libssl.a
	@mkdir -p $(OUT)
	../Foundation/nghttp2.sh
	$(CC) $(CFLAGS) -Wno-unused-parameter -DNGHTTP2_STATICLIB -I../../build/obj/nghttp2/include -I$(CRYPTO)/include \
	    -I../../build/src/openssl/include -c http2-test-server.c -o $(OUT)/http2-test-server.o
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ urlsession-http2-test.m $(OUT)/http2-test-server.o \
	    ../../build/obj/nghttp2/libnghttp2.a $(CRYPTO)/libssl.a $(CRYPTO)/libcrypto.a -framework Foundation

# The same over HTTP/3, with a server of ngtcp2 and nghttp3.
$(OUT)/finch-urlsession-http3-test: urlsession-http3-test.m http2-test-server.c http3-test-server.c ../Foundation/nghttp2.sh ../Foundation/nghttp3.sh ../Security/ngtcp2.sh $(CRYPTO)/libssl.a
	@mkdir -p $(OUT)/http3
	../Foundation/nghttp2.sh
	../Foundation/nghttp3.sh
	../Security/ngtcp2.sh
	for f in http2-test-server http3-test-server; do \
	    $(CC) $(CFLAGS) -Wno-unused-parameter -Wno-missing-field-initializers -DNGHTTP2_STATICLIB -DNGHTTP3_STATICLIB -DNGTCP2_STATICLIB \
	        -I../../build/obj/nghttp2/include -I../../build/obj/nghttp3/include -I../../build/obj/ngtcp2/include -I$(CRYPTO)/include \
	        -I../../build/src/openssl/include -c $$f.c -o $(OUT)/http3/$$f.o || exit 1; done
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ urlsession-http3-test.m $(OUT)/http3/http2-test-server.o $(OUT)/http3/http3-test-server.o \
	    ../../build/obj/nghttp2/libnghttp2.a ../../build/obj/nghttp3/libnghttp3.a ../../build/obj/ngtcp2/libngtcp2.a \
	    $(CRYPTO)/libssl.a $(CRYPTO)/libcrypto.a -framework Foundation

# Network.framework's Swift API over loopback sockets, compared with Apple's.
$(OUT)/finch-network-test: network-test.swift network-test-tls-server.c ../../build/obj/corecrypto-openssl/libssl.a ../../build/obj/corecrypto-openssl/libcrypto.a
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -I../../build/obj/corecrypto-openssl/include -I../../build/src/openssl/include -c network-test-tls-server.c -o $(OUT)/network-test-tls-server.o
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -O -o $@ network-test.swift $(OUT)/network-test-tls-server.o ../../build/obj/corecrypto-openssl/libssl.a ../../build/obj/corecrypto-openssl/libcrypto.a -framework Network -framework Security
	codesign -f -s - -i org.finch.test.network $@

# Network.framework to this machine itself, with or without a network, and many connections at once: same output against Apple's and Finch's.
$(OUT)/finch-network-loopback-test $(OUT)/finch-network-stress-test: $(OUT)/finch-%: %.swift
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -swift-version 5 -O -o $@ $< -framework Network
	codesign -f -s - -i org.finch.test.$* $@

# WebSocket, framers and the structured connections, with the logs and plain-socket peer they share:
# same output against Apple's and Finch's.
$(OUT)/finch-network-websocket-test $(OUT)/finch-network-framer-test $(OUT)/finch-network-structured-test: $(OUT)/finch-%: %.swift network-test-support.swift
	@mkdir -p $(OUT)/network-main/$*
	cp $*.swift $(OUT)/network-main/$*/main.swift
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.4 -swift-version 5 -O -o $@ $(OUT)/network-main/$*/main.swift network-test-support.swift -framework Network
	codesign -f -s - -i org.finch.test.$* $@

# When a Secure Transport client judges its server.
all: $(OUT)/finch-ssl-server-auth-test
$(OUT)/finch-ssl-server-auth-test: ssl-server-auth-test.c network-test-identity.c ../../build/obj/corecrypto-openssl/libssl.a
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -I../../build/obj/corecrypto-openssl/include -I../../build/src/openssl/include -o $@ ssl-server-auth-test.c network-test-identity.c ../../build/obj/corecrypto-openssl/libssl.a ../../build/obj/corecrypto-openssl/libcrypto.a -framework Security -framework CoreFoundation

# Security's QUIC engine through bad networks; Finch only.
all: $(OUT)/finch-quic-engine-test
$(OUT)/finch-quic-engine-test: quic-engine-test.c network-test-identity.c ../Security/SecQUIC_Finch.h ../../build/obj/corecrypto-openssl/libcrypto.a
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -I../../build/obj/corecrypto-openssl/include -I../../build/src/openssl/include -o $@ quic-engine-test.c network-test-identity.c ../../build/obj/corecrypto-openssl/libcrypto.a -framework Security -framework Network -framework CoreFoundation

# A TLS listener, with an identity made by OpenSSL for the run: same output against Apple's and Finch's.
# QUIC, in this process and with another that has the system's own frameworks: likewise.
$(OUT)/finch-network-datagrams-test: network-datagrams-test.swift network-test-support.swift network-datagrams-late.c
	@mkdir -p $(OUT)/network-main/network-datagrams-test
	cp network-datagrams-test.swift $(OUT)/network-main/network-datagrams-test/main.swift
	$(CC) $(CFLAGS) -dynamiclib -install_name @executable_path/finch-network-datagrams-late.dylib network-datagrams-late.c -o $(OUT)/finch-network-datagrams-late.dylib
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.4 -swift-version 5 -O -o $@ $(OUT)/network-main/network-datagrams-test/main.swift network-test-support.swift $(OUT)/finch-network-datagrams-late.dylib -framework Network

$(OUT)/finch-network-tls-listener-test $(OUT)/finch-network-tls-metadata-test $(OUT)/finch-network-listener-port-test $(OUT)/finch-network-interface-test $(OUT)/finch-tls-server-name-test $(OUT)/finch-network-quic-test $(OUT)/finch-network-dtls-test: $(OUT)/finch-%: %.swift network-test-support.swift network-test-identity.c ../../build/obj/corecrypto-openssl/libcrypto.a
	@mkdir -p $(OUT)/network-main/$*
	cp $*.swift $(OUT)/network-main/$*/main.swift
	$(CC) $(CFLAGS) -I../../build/obj/corecrypto-openssl/include -I../../build/src/openssl/include -c network-test-identity.c -o $(OUT)/network-main/$*/network-test-identity.o
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.4 -swift-version 5 -O -o $@ $(OUT)/network-main/$*/main.swift network-test-support.swift $(OUT)/network-main/$*/network-test-identity.o ../../build/obj/corecrypto-openssl/libcrypto.a -framework Network -framework Security
	codesign -f -s - -i org.finch.test.$* $@

$(OUT)/finch-network-proxy-test $(OUT)/finch-network-proxy-auth-test: $(OUT)/finch-%: %.swift network-proxy-support.swift network-test-support.swift network-test-identity.c ../../build/obj/corecrypto-openssl/libcrypto.a
	@mkdir -p $(OUT)/network-main/$*
	cp $*.swift $(OUT)/network-main/$*/main.swift
	$(CC) $(CFLAGS) -I../../build/obj/corecrypto-openssl/include -I../../build/src/openssl/include -c network-test-identity.c -o $(OUT)/network-main/$*/network-test-identity.o
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.4 -swift-version 5 -O -o $@ $(OUT)/network-main/$*/main.swift network-proxy-support.swift network-test-support.swift $(OUT)/network-main/$*/network-test-identity.o ../../build/obj/corecrypto-openssl/libcrypto.a -framework Network -framework Security
	codesign -f -s - -i org.finch.test.$* $@

all: $(OUT)/finch-tls-server-name-test $(OUT)/finch-network-system-proxy-test
$(OUT)/finch-network-system-proxy-test: network-system-proxy-test.swift system-proxies.c network-proxy-support.swift network-test-support.swift network-test-identity.c ../../build/obj/corecrypto-openssl/libcrypto.a
	@mkdir -p $(OUT)/network-main/network-system-proxy-test
	cp network-system-proxy-test.swift $(OUT)/network-main/network-system-proxy-test/main.swift
	$(CC) $(CFLAGS) -dynamiclib -install_name @executable_path/libfinch-test-system-proxies.dylib system-proxies.c -o $(OUT)/libfinch-test-system-proxies.dylib -framework SystemConfiguration -framework CoreFoundation
	$(CC) $(CFLAGS) -I../../build/obj/corecrypto-openssl/include -I../../build/src/openssl/include -c network-test-identity.c -o $(OUT)/network-main/network-system-proxy-test/network-test-identity.o
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.4 -swift-version 5 -O -o $@ $(OUT)/network-main/network-system-proxy-test/main.swift network-proxy-support.swift network-test-support.swift $(OUT)/libfinch-test-system-proxies.dylib $(OUT)/network-main/network-system-proxy-test/network-test-identity.o ../../build/obj/corecrypto-openssl/libcrypto.a -framework Network -framework Security -framework SystemConfiguration
	codesign -f -s - -i org.finch.test.network-system-proxy-test $@

$(OUT)/finch-urlsession-proxy-test $(OUT)/finch-urlsession-proxy-auth-test: $(OUT)/finch-%: %.swift urlsession-proxy-support.swift network-test-support.swift network-test-identity.c ../../build/obj/corecrypto-openssl/libcrypto.a
	@mkdir -p $(OUT)/network-main/$*
	cp $*.swift $(OUT)/network-main/$*/main.swift
	$(CC) $(CFLAGS) -I../../build/obj/corecrypto-openssl/include -I../../build/src/openssl/include -c network-test-identity.c -o $(OUT)/network-main/$*/network-test-identity.o
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.4 -swift-version 5 -O -o $@ $(OUT)/network-main/$*/main.swift urlsession-proxy-support.swift network-test-support.swift $(OUT)/network-main/$*/network-test-identity.o ../../build/obj/corecrypto-openssl/libcrypto.a -framework Network -framework Security
	codesign -f -s - -i org.finch.test.$* $@

# Relays (MASQUE) and Oblivious HTTP, against relays of the test's own on loopback.
RELAY_LIBS := ../../build/obj/nghttp2/libnghttp2.a ../../build/obj/nghttp3/libnghttp3.a ../../build/obj/ngtcp2/libngtcp2.a $(CRYPTO)/libssl.a $(CRYPTO)/libcrypto.a
$(OUT)/finch-network-relay-test $(OUT)/finch-network-relay-refusal-test $(OUT)/finch-urlsession-relay-test: $(OUT)/finch-%: %.swift network-relay-support.swift network-test-support.swift relay-test-server.c network-test-identity.c $(RELAY_LIBS)
	@mkdir -p $(OUT)/network-main/$*
	cp $*.swift $(OUT)/network-main/$*/main.swift
	for c in relay-test-server network-test-identity; do $(CC) $(CFLAGS) -Wno-unused-parameter -DNGHTTP2_STATICLIB -DNGHTTP3_STATICLIB -DNGTCP2_STATICLIB -I../../build/obj/nghttp2/include -I../../build/obj/nghttp3/include -I../../build/obj/ngtcp2/include -I$(CRYPTO)/include -I../../build/src/openssl/include -c $$c.c -o $(OUT)/network-main/$*/$$c.o || exit 1; done
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.4 -swift-version 5 -O -o $@ $(OUT)/network-main/$*/main.swift network-relay-support.swift network-test-support.swift $(OUT)/network-main/$*/relay-test-server.o $(OUT)/network-main/$*/network-test-identity.o $(RELAY_LIBS) -framework Network -framework Security
	codesign -f -s - -i org.finch.test.$* $@

# Combine (Finch's from OpenCombine, docs/design/COMBINE.md): same output against Apple's and Finch's.
$(OUT)/finch-combine-test: combine-test.swift
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -parse-as-library -O -o $@ $<
	codesign -f -s - -i org.finch.test.combine $@

# CFStringTokenizer (diff Apple's run and Finch's).
$(OUT)/finch-cftokenizer-test: cftokenizer-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $< -framework CoreFoundation

# CoreFoundation (Finch's in the VM, Apple's on the host: diff the two runs).
$(OUT)/finch-cf-test: cf-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fblocks -Wno-deprecated-declarations -o $@ $< -framework CoreFoundation -lobjc   # deprecated API is still API

# CFXML document nodes and tree parsing, compared with Apple's deprecated CFXML API.
$(OUT)/finch-cfxml-test: cfxml-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -o $@ $< -framework CoreFoundation

# The CoreFoundation bundle helper picks this machine's executable architecture.
$(OUT)/finch-cf-bundle-arch-test: cf-bundle-arch-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $< -framework CoreFoundation

# Container-aware private preferences calls use a temporary home in build/.
$(OUT)/finch-cf-preferences-container-test: cf-preferences-container-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $< -framework CoreFoundation

# Toll-free bridging both ways, against CoreFoundation alone (diff host and VM runs).
$(OUT)/finch-bridge-test: bridge-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fno-objc-arc -fblocks -o $@ $< -framework CoreFoundation

# Message forwarding and NSInvocation (diff host and VM runs).
$(OUT)/finch-forward-test: forward-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fno-objc-arc -fblocks -Wno-unused-parameter -o $@ $< -framework CoreFoundation

# Foundation, built as apps are (ARC, literals); diff host and VM runs.
$(OUT)/finch-foundation-test: foundation-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework Foundation

# Threads, run loops, timers, notifications, operation queues (diff host and VM runs).
$(OUT)/finch-runtime-test: runtime-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-but-set-variable -Wno-unused-parameter -o $@ $< -framework Foundation

# URLs, the file manager, bundles (diff host and VM runs).
$(OUT)/finch-files-test: files-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework Foundation

# Locales, time zones, calendars, formatters, defaults (diff host and VM runs).
$(OUT)/finch-intl-test: intl-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework Foundation

# Key-value coding and observing, index sets, geometry (diff host and VM runs).
$(OUT)/finch-kvc-test: kvc-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework Foundation

# TIFF writing and reading through AppKit and ImageIO (diff host and VM runs).
$(OUT)/finch-tiff-test: tiff-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework AppKit -framework ImageIO -lz

# NSArchiver and NSUnarchiver: typedstream bytes and an archive from macOS (diff host and VM runs).
$(OUT)/finch-typedstream-test: typedstream-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework Foundation

# Decimals, scanners, JSON, UUIDs, sort descriptors (diff host and VM runs).
$(OUT)/finch-data-test: data-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework Foundation

# Keyed archiving (diff host and VM runs).
$(OUT)/finch-archive-test: archive-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework Foundation

# Attributed strings, regular expressions, ordered sets, pointer collections, caches.
$(OUT)/finch-collections-test: collections-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework Foundation

# Proxies, assertions, index paths, transforms, undo, notification queues.
$(OUT)/finch-misc-test: misc-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework Foundation

# Streams, ports, file handles, pipes, tasks, hosts.
$(OUT)/finch-streams-test: streams-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework Foundation

# Predicates and expressions.
$(OUT)/finch-predicate-options-test: predicate-options-test.m
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -framework Foundation $< -o $@

$(OUT)/finch-swift-predicate-test: swift-predicate-test.swift
	@mkdir -p $(dir $@)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -swift-version 5 -O -o $@ $<

$(OUT)/finch-foundation-values-test: foundation-values-test.m
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -mmacosx-version-min=26.4 -Wno-deprecated-declarations -framework Foundation $< -o $@

$(OUT)/finch-swift-messages-test: swift-messages-test.swift
	@mkdir -p $(dir $@)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.4 -swift-version 5 -O -o $@ $<

$(OUT)/finch-swift-values-test: swift-values-test.swift
	@mkdir -p $(dir $@)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.4 -swift-version 5 -O -o $@ $<

$(OUT)/finch-swift-text-test: swift-text-test.swift
	@mkdir -p $(dir $@)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.4 -swift-version 5 -O -o $@ $<

$(OUT)/finch-foundation-old-test: foundation-old-test.m
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-nonnull -framework Foundation $< -o $@
$(OUT)/finch-foundation-data-errors-test: foundation-data-errors-test.m
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-nonnull -framework Foundation $< -o $@

# In place of CFUserNotification's agent, so that no alert is shown.
STAND_IN := $(OUT)/libfinch-usernotification-stand-in.dylib
$(STAND_IN): usernotification-stand-in.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -dynamiclib -install_name @executable_path/$(@F) -o $@ $<

# Core Animation's timing and values (as macOS's), and on Finch's screen.
all: $(OUT)/finch-ca-animation-test $(OUT)/finch-appkit-animation-window-test $(OUT)/finch-appkit-animator-test
$(OUT)/finch-appkit-animator-test: appkit-animator-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework AppKit -framework QuartzCore

$(OUT)/finch-ca-webkit-test: ca-webkit-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework Foundation -framework QuartzCore -Wl,-undefined,dynamic_lookup

$(OUT)/finch-ca-animation-test: ca-animation-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -o $@ $< -framework QuartzCore -framework AppKit -framework OpenGL

$(OUT)/finch-appkit-animation-window-test: appkit-animation-window-test.m ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework AppKit -framework QuartzCore ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics

# IOSurfaces shared by two processes, and as layers' contents (compared with Apple's).
all: $(OUT)/finch-surface-sharing-test
$(OUT)/finch-surface-sharing-test: surface-sharing-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework Foundation -framework QuartzCore -framework IOSurface -framework CoreGraphics

# A process's layers in another's window (Finch-only).
all: $(OUT)/finch-layerhost-window-test
$(OUT)/finch-layerhost-window-test: layerhost-window-test.m ../WindowServer/FinchRSProtocol.h ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework QuartzCore -framework IOSurface -framework AVFoundation -framework CoreMedia -framework CoreVideo -lsandbox ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics

# Metal's drawings on a window server's screen (Finch-only).
all: $(OUT)/finch-metal-window-test
$(OUT)/finch-metal-window-test: metal-window-test.m metal-device.h $(OUT)/metal-render-test.metallib ../WindowServer/FinchRSProtocol.h
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -sectcreate __DATA __metallib $(OUT)/metal-render-test.metallib \
		-framework MetalKit -framework Metal -framework AppKit -framework QuartzCore ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics

all: $(OUT)/finch-appkit-notices-window-test
$(OUT)/finch-appkit-notices-window-test: appkit-notices-window-test.m usernotification-stand-in.h ../usernotificationcenter/usernotificationcenter.m $(STAND_IN) ../WindowServer/FinchWSProtocol.h
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< $(STAND_IN) -framework AppKit -lbsm ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics

$(OUT)/finch-cf-usernotification-test: cf-usernotification-test.m usernotification-stand-in.h $(STAND_IN)
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-nonnull -framework Foundation -framework CoreServices $< $(STAND_IN) -o $@

$(OUT)/finch-foundation-private-test: foundation-private-test.m
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-nonnull -framework Foundation $< -o $@

$(OUT)/finch-predicate-test: predicate-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-format-security -o $@ $< -framework Foundation

# Progress, formatters, differences, file wrappers.
$(OUT)/finch-documents-test: documents-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework Foundation

# Units, measurements and the measurement formatter.
$(OUT)/finch-measurement-test: measurement-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-arc-performSelector-leaks -o $@ $< -framework Foundation

# NSXMLParser over libxml2.
$(OUT)/finch-xmlparser-test: xmlparser-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework Foundation

# CoreGraphics with exact answers: geometry, transforms, paths (diff host and VM runs).
$(OUT)/finch-cg-test: cg-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -o $@ $< -framework CoreGraphics -framework CoreFoundation

$(OUT)/finch-cg-overlay-test: cg-overlay-test.swift
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -parse-as-library -target arm64e-apple-macos26.0 -O -o $@ $< -framework CoreGraphics -framework CoreFoundation
	codesign -f -s - -i org.finch.test.cg-overlay $@

# The API beyond drawing: displays, colour conversion, HDR, adaptive contexts, line/path operations,
# tagged PDF and the private classes.
$(OUT)/finch-cg-api-test: cg-api-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework Foundation -framework CoreGraphics

$(OUT)/finch-cg-hdr-test: cg-hdr-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -o $@ $< -framework CoreGraphics -framework CoreFoundation

$(OUT)/finch-cg-private-test: cg-private-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -o $@ $< -framework CoreGraphics -framework CoreFoundation

$(OUT)/finch-cg-region-test: cg-region-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -o $@ $< -framework CoreGraphics -framework CoreFoundation

$(OUT)/finch-foundation-overlay-test: foundation-overlay-test.swift
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -parse-as-library -target arm64e-apple-macos26.0 -O -o $@ $< -framework Foundation
	codesign -f -s - -i org.finch.test.foundation-overlay $@

# CoreGraphics drawing, against reference renders from Apple's CG (cg-draw-reference.bin).
$(OUT)/finch-cg-draw-test: cg-draw-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework CoreGraphics -framework CoreFoundation -lz

# CoreGraphics PDF: writing, reading, scanning and drawing (diff host and VM runs; on the host,
# Finch's with DYLD_FRAMEWORK_PATH), and pages against Apple's renders (cgpdf-reference.bin).
$(OUT)/finch-cgpdf-test: cgpdf-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework CoreGraphics -framework CoreFoundation -lz

# PDFKit documents, page text, links, outlines and page-view navigation.
$(OUT)/finch-pdfkit-test: pdfkit-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fno-objc-arc -Wno-deprecated-declarations -o $@ $< -framework PDFKit -framework AppKit -framework CoreGraphics

# PDFKit's annotations, forms and actions: values, drawing, and what saving keeps.
$(OUT)/finch-pdfkit-annotations-test: pdfkit-annotations-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-arc-performSelector-leaks -o $@ $< -framework PDFKit -framework AppKit -framework CoreGraphics

$(OUT)/finch-pdfkit-text-test: pdfkit-text-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework PDFKit -framework AppKit

$(OUT)/finch-pdfkit-view-test: pdfkit-view-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-format -o $@ $< -framework PDFKit -framework AppKit

# AVKit player and route-picker view state plus the Picture in Picture support query.
$(OUT)/finch-avkit-test: avkit-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fno-objc-arc -Wno-deprecated-declarations -o $@ $< -framework AVKit -framework AVFoundation -framework AppKit

# AppKit's drawing classes: state printed for diffing host and VM runs (on the host,
# Finch's with DYLD_FRAMEWORK_PATH), and scenes against Apple's renders (appkit-draw-reference.bin).
$(OUT)/finch-appkit-draw-test: appkit-draw-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fno-objc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework ImageIO -framework CoreGraphics -framework CoreFoundation -lz

# ImageIO: sources, thumbnails, incremental loading, destinations, property keys
# (diff host and VM runs; on the host, Finch's with DYLD_FRAMEWORK_PATH).
# imageio-*-test: GIFs and metadata, each also read and written by macOS's framework.
all: $(OUT)/finch-imageio-gif-test $(OUT)/finch-imageio-metadata-test $(OUT)/finch-imageio-heif-test

$(OUT)/finch-imageio-gif-test $(OUT)/finch-imageio-metadata-test $(OUT)/finch-imageio-heif-test: $(OUT)/finch-imageio-%-test: imageio-%-test.c imageio-dump.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fblocks -Wno-unused-parameter -Wno-unused-function -Wno-deprecated-declarations -o $@ $< -framework ImageIO -framework CoreGraphics -framework CoreFoundation

# HEIC, and HEVC in VideoToolbox: with the optional decoder (userland/HEVC) and without it.
all: $(OUT)/finch-imageio-heic-test $(OUT)/finch-videotoolbox-hevc-test

$(OUT)/finch-imageio-heic-test: imageio-heic-test.c hevc-test.h imageio-dump.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fblocks -Wno-unused-parameter -Wno-unused-function -Wno-deprecated-declarations -o $@ $< -framework ImageIO -framework CoreGraphics -framework CoreFoundation

$(OUT)/finch-videotoolbox-hevc-test: videotoolbox-hevc-test.c hevc-test.h imageio-dump.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fblocks -Wno-unused-parameter -Wno-unused-function -Wno-deprecated-declarations -o $@ $< -framework VideoToolbox -framework CoreMedia -framework CoreVideo -framework ImageIO -framework CoreGraphics -framework CoreFoundation

$(OUT)/finch-imageio-test: imageio-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fblocks -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework ImageIO -framework CoreGraphics -framework CoreFoundation   # deprecated keys are still API

# CoreText: fonts, lines, runs, frames (diff host and VM runs).
$(OUT)/finch-ct-test: ct-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -o $@ $< -framework CoreText -framework CoreGraphics -framework CoreFoundation

$(OUT)/finch-ct-layout-test: ct-layout-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -o $@ $< -framework CoreText -framework CoreGraphics -framework CoreFoundation

# CFNetwork's C interface to URL loading, as WebKit uses it.
all: $(OUT)/finch-cfurl-loading-test
$(OUT)/finch-cfurl-loading-test: cfurl-loading-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -o $@ $< -framework Foundation -framework CFNetwork
	codesign -f -s - $@ 2>/dev/null

# What WebKit asks of CoreGraphics (styles, delegate contexts, conic shadings, continuous corners).
all: $(OUT)/finch-cgstyle-test
$(OUT)/finch-cgstyle-test: cgstyle-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework Foundation -framework CoreGraphics -framework IOSurface
	codesign -f -s - $@ 2>/dev/null

# What WebKit asks of CoreText (CSS families and weights, web fonts, shaping in place).
all: $(OUT)/finch-ct-css-test
$(OUT)/finch-ct-css-test: ct-css-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -o $@ $< -framework CoreText -framework CoreGraphics -framework Foundation

$(OUT)/finch-ct-fonts-test: ct-fonts-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -o $@ $< -framework CoreText -framework CoreGraphics -framework Foundation

# The sizes and baselines of buttons.
$(OUT)/finch-appkit-button-metrics-test: appkit-button-metrics-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -o $@ $< -framework AppKit

# The heights of lines of text in TextKit 1 and 2 and string drawing, and ink bounds.
$(OUT)/finch-text-metrics-test: text-metrics-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework AppKit -framework CoreText

# UIFoundation (fonts, paragraph styles, string drawing) through AppKit:
# diff host runs against Apple's and Finch's (DYLD_FRAMEWORK_PATH, FINCH_FONT_DIRS),
# drawing against uifoundation-reference.bin.
$(OUT)/finch-uifoundation-test: uifoundation-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework AppKit -framework CoreText -lz

# The fonts Finch ships and Apple's names for them. Finch-only: diff the
# output with ctfonts-expected.txt (on the host, with FINCH_FONT_DIRS set to
# build/root/System/Library/Fonts and DYLD_FRAMEWORK_PATH to build/root's).
$(OUT)/finch-ctfonts-test: ctfonts-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $< -framework CoreText -framework CoreGraphics -framework CoreFoundation

# Finch-only: replacement fonts, real glyph data, system weights and missing-style fallbacks.
$(OUT)/finch-font-replacements-test: font-replacements-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework AppKit -framework CoreText -framework CoreGraphics

# The window server and CoreGraphics' client for it (Finch-only: compare with ws-test.expected).
$(OUT)/finch-ws-test: ws-test.c ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $< ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics -framework CoreFoundation -framework ImageIO -framework IOSurface

# No picture of the screen has parts of two frames of a window (Finch-only).
all: $(OUT)/finch-ws-tear-test
$(OUT)/finch-ws-tear-test: ws-tear-test.c ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $< ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics -framework CoreFoundation

# AppKit's core without a screen: responders, events, views, windows, actions (diff Apple's run and Finch's).
$(OUT)/finch-appkit-core-test: appkit-core-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit

# AppKit on the window server, end to end (Finch-only: compare with appkit-window-test.expected).
$(OUT)/finch-appkit-window-test: appkit-window-test.m ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -o $@ $< -framework AppKit ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics

# AppKit's controls and cells: state, values, actions, and a nib of controls (diff Apple's run and Finch's,
# all but the first line; on the host, Finch's with DYLD_FRAMEWORK_PATH and FINCH_FONT_DIRS).
$(OUT)/finch-appkit-controls-test: appkit-controls-test.m controls-test.xib
	@mkdir -p $(OUT)
	xcrun ibtool --compile $(OUT)/controls-test.nib controls-test.xib
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit

# Controls on the window server: clicks, keys, editing, drawing (Finch-only: compare with
# appkit-controls-window-test.expected).
$(OUT)/finch-appkit-controls-window-test: appkit-controls-window-test.m ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework ImageIO ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics

# Fieldwork's controls in every state, Day and Night (Finch-only: compare with
# appkit-fieldwork-controls-test.expected; a folder as its second argument gets the pictures).
$(OUT)/finch-appkit-fieldwork-controls-test: appkit-fieldwork-controls-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit

# Placing windows in Fieldwork: guides, zones, filling the workbench, full screen (Finch-only, as above).
$(OUT)/finch-appkit-fieldwork-windows-test: appkit-fieldwork-windows-test.m ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework ImageIO ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics
$(OUT)/finch-appkit-tabs-window-test: appkit-tabs-window-test.m ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework ImageIO ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics

$(OUT)/finch-appkit-resize-window-test: appkit-resize-window-test.m ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework ImageIO ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics

$(OUT)/finch-appkit-cursor-window-test: appkit-cursor-window-test.m window-steps.h ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework ImageIO ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics

$(OUT)/finch-appkit-tooltip-window-test: appkit-tooltip-window-test.m window-steps.h ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework ImageIO ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics

$(OUT)/finch-appkit-titlebar-window-test: appkit-titlebar-window-test.m window-steps.h ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework ImageIO ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics

# The Rail (userland/shell/Rail): names, clicks, pinning, retracting (Finch-only, as above).
$(OUT)/finch-rail-test: rail-test.m desktop-test.h ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework ImageIO ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics

# Every click arrives, in order, while the client is busy with the server (Finch-only).
$(OUT)/finch-ws-input-test: ws-input-test.c ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $< -framework CoreFoundation ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics

# What the window server does for a graphical login, and its policy (Finch-only)
$(OUT)/finch-ws-session-test: ws-session-test.c ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $<
$(OUT)/finch-system-display-test: system-display-test.c ../WindowServer/system-display.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $<

# The login window's screen, over a system of the test's own (Finch-only, as above).
LOGINWINDOW := ../shell/LoginWindow/LoginWindow.m ../shell/LoginWindow/SecretField.m
$(OUT)/finch-loginwindow-test: loginwindow-test.m desktop-test.h $(LOGINWINDOW) ../shell/LoginWindow/LoginWindow.h ../shell/LoginWindow/SecretField.h ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-unused-function -Wno-deprecated-declarations -I../account-tools -o $@ $< $(LOGINWINDOW) ../../build/root/System/Library/Frameworks/AppKit.framework/AppKit -framework Cocoa -framework Carbon -framework ImageIO ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics ../../build/root/usr/lib/system/libfinchaccount.dylib

# For tools/vm/test-graphical-login.sh: types, clicks and looks in the guest.
$(OUT)/finch-login-driver: login-driver.c ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $< ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics

# Files, the file manager (userland/shell/Files), by what is on the disk afterwards (Finch-only, as above).
$(OUT)/finch-filemanager-test: filemanager-test.m files-desk.h fsevents-host.h $(OUT)/finch-fsevents-feed $(OUT)/finch-fseventsd-unentitled desktop-test.h ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-unused-function -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework ImageIO ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics
$(OUT)/finch-files-desktop-test: files-desktop-test.m files-desk.h fsevents-host.h $(OUT)/finch-fsevents-feed $(OUT)/finch-fseventsd-unentitled desktop-test.h ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-unused-function -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework ImageIO ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics

# The Instrument Bar's process, its launcher, and Reduce Motion (Finch-only, as above).
# finch-instrumentbar-powerless is the bar, as it is shipped but for the system's power messages, which are the test's.
$(OUT)/finch-instrumentbar-powerless: power-messages.c ../WindowServer/FinchWSProtocol.h $(wildcard ../shell/InstrumentBar/*.[mh]) ../shell/InstrumentBar/build.sh
	@mkdir -p $(OUT)
	../shell/InstrumentBar/build.sh $(abspath $<) $(abspath $@)

$(OUT)/finch-instrumentbar-test: instrumentbar-test.m desktop-test.h $(OUT)/finch-instrumentbar-powerless ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework ImageIO -framework IOKit -framework SystemConfiguration ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics

# Day and Night chosen while an app runs (Finch-only, as above).
$(OUT)/finch-appearance-change-test: appearance-change-test.m desktop-test.h ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-unused-function -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework ImageIO ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics

# Settings, by what the services that own the settings say afterwards (Finch-only, as above).
# finch-settings-fixture is Settings, as it is shipped but for the computer's own settings, which are the test's.
$(OUT)/finch-settings-fixture: settings-system.m $(wildcard ../shell/Settings/*.[mh]) ../shell/Settings/build.sh
	@mkdir -p $(OUT)
	../shell/Settings/build.sh $(abspath $<) $(abspath $@)

# What Settings asks of the computer itself (Finch-only, as root in the VM).
$(OUT)/finch-settings-system-test: settings-system-test.m ../shell/Settings/System.m ../shell/Settings/Settings.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework Cocoa -framework Security -framework SystemConfiguration -framework OpenDirectory

$(OUT)/finch-settings-test: settings-test.m $(OUT)/finch-settings-fixture files-desk.h fsevents-host.h audioserver.h desktop-test.h ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-unused-function -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework Carbon -framework CoreAudio -framework ImageIO ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics

# Text editing and scrolling without a screen, and a scroll view and text view from a nib
# (diff Apple's run and Finch's but the first line; on the host, Finch's with
# DYLD_FRAMEWORK_PATH and FINCH_FONT_DIRS).
$(OUT)/finch-appkit-text-test: appkit-text-test.m appkit-text-test.xib
	@mkdir -p $(OUT)
	xcrun ibtool --compile $(OUT)/appkit-text-test.nib appkit-text-test.xib
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework CoreText

# A text view in a scroll view on the window server (Finch-only: compare with appkit-text-window-test.expected).
$(OUT)/finch-appkit-text-window-test: appkit-text-window-test.m ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework CoreText ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics

# A password typed into a secure text field (Finch-only: compare with appkit-secure-window-test.expected).
$(OUT)/finch-appkit-secure-window-test: appkit-secure-window-test.m ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -o $@ $< -framework AppKit ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics

$(OUT)/finch-appkit-keyboard-window-test: appkit-keyboard-window-test.m desktop-test.h ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-unused-function -Wno-deprecated-declarations -o $@ $< -framework Cocoa -framework Carbon -framework ImageIO ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics

# Alerts, open and save panels, the workspace without a screen (diff Apple's run and Finch's but the
# first line; on the host, Finch's with DYLD_FRAMEWORK_PATH and FINCH_FONT_DIRS).
$(OUT)/finch-appkit-panels-test: appkit-panels-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework UniformTypeIdentifiers

# AppKit APIs with local behavior: text values, printing settings and pasteboards.
$(OUT)/finch-appkit-gaps-test: appkit-gaps-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework CoreImage

# What drawing autoreleases while the run loop never waits (Finch-only: compare with
# appkit-busy-loop-test.expected; without an argument it runs on macOS too).
all: $(OUT)/finch-appkit-busy-loop-test
$(OUT)/finch-appkit-busy-loop-test: appkit-busy-loop-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fno-objc-arc -Wno-unused-parameter -o $@ $< -framework AppKit

all: $(OUT)/finch-appkit-layer-surface-test
$(OUT)/finch-appkit-layer-surface-test: appkit-layer-surface-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fno-objc-arc -Wno-unused-parameter -o $@ $< -framework AppKit -framework QuartzCore -framework IOSurface

# Alerts, sheets, open and save panels and launching on the window server (Finch-only: compare with
# appkit-panels-window-test.expected).
$(OUT)/finch-appkit-panels-window-test: appkit-panels-window-test.m ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework UniformTypeIdentifiers -framework ImageIO ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics

# Tables, outline views, collection views and their bindings without a screen, and a nib of them (diff
# Apple's run and Finch's but the first line; on the host, Finch's with DYLD_FRAMEWORK_PATH, including
# PrivateFrameworks, and FINCH_FONT_DIRS).
$(OUT)/finch-appkit-tables-test: appkit-tables-test.m appkit-tables-test.xib
	@mkdir -p $(OUT)
	xcrun ibtool --compile $(OUT)/appkit-tables-test.nib appkit-tables-test.xib
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit

# Tables, outlines and collection views on the window server: clicks, keys, sorting, resizing, editing,
# drawing (Finch-only: compare with appkit-tables-window-test.expected).
$(OUT)/finch-appkit-tables-window-test: appkit-tables-window-test.m ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework ImageIO ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics

# Cocoa bindings, the controllers and NSFontManager without a screen, and a nib of bound controls (diff
# Apple's run and Finch's but the first line; on the host, Finch's with DYLD_FRAMEWORK_PATH and FINCH_FONT_DIRS).
$(OUT)/finch-appkit-bindings-test: appkit-bindings-test.m appkit-bindings-test.xib
	@mkdir -p $(OUT)
	xcrun ibtool --compile $(OUT)/appkit-bindings-test.nib appkit-bindings-test.xib
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework CoreText

# Auto Layout without a screen, a nib with constraints and a storyboard (diff Apple's run and Finch's
# but the first line; on the host, Finch's with DYLD_FRAMEWORK_PATH, including PrivateFrameworks).
$(OUT)/finch-appkit-layout-test: appkit-layout-test.m layout-test.xib layout-test.storyboard
	@mkdir -p $(OUT)
	xcrun ibtool --compile $(OUT)/layout-test.nib layout-test.xib
	rm -rf $(OUT)/layout-test.storyboardc
	xcrun ibtool --compile $(OUT)/layout-test.storyboardc layout-test.storyboard
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit

# TextKit 2 without a screen: content storage, layout and line fragments, segments, the viewport,
# selection navigation, NSTextView on TextKit 2 and its switch to TextKit 1 (diff Apple's run and
# Finch's but the first line; on the host, Finch's with DYLD_FRAMEWORK_PATH and FINCH_FONT_DIRS).
$(OUT)/finch-textkit2-test: textkit2-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework CoreText

# Loading a nib ibtool compiles (diff Apple's run and Finch's).
$(OUT)/finch-nib-test: nib-test.m nib-test.xib
	@mkdir -p $(OUT)
	xcrun ibtool --compile $(OUT)/nib-test.nib nib-test.xib
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework AppKit

# NSMenu and NSMenuItem without a screen, and a main-menu nib (diff Apple's run and Finch's).
$(OUT)/finch-appkit-menu-test: appkit-menu-test.m menu-test.xib
	@mkdir -p $(OUT)
	xcrun ibtool --compile $(OUT)/menu-test.nib menu-test.xib
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit

# The menu bar, menus, context menus on the window server (Finch-only: compare with appkit-menu-window-test.expected).
$(OUT)/finch-appkit-menu-window-test: appkit-menu-window-test.m ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework ImageIO ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics

# Window and view controllers, documents (diff Apple's run and Finch's).
$(OUT)/finch-appkit-document-test: appkit-document-test.m doc-test.xib vc-test.xib
	@mkdir -p $(OUT)
	xcrun ibtool --compile $(OUT)/doc-test.nib doc-test.xib
	xcrun ibtool --compile $(OUT)/vc-test.nib vc-test.xib
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -o $@ $< -framework AppKit

# UniformTypeIdentifiers and NSURL's resource values (diff Apple's run and Finch's).
$(OUT)/finch-uti-test: uti-test.m uti-constants.inc
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -I. -o $@ $< -framework Foundation -framework UniformTypeIdentifiers

# Asset catalogs through CoreUI and AppKit, run as AssetsTest.app with actool's catalogs of
# assets-test.xcassets (for macOS 26, 10.9 and 10.11) and a nib using them (diff Apple's run and
# Finch's but the first line; on the host, run the executable directly with DYLD_FRAMEWORK_PATH
# including PrivateFrameworks, and FINCH_FONT_DIRS). In the VM: finch-assets-test (assets-test.sh).
ASSETS_APP := $(OUT)/apps/AssetsTest.app/Contents
$(ASSETS_APP)/MacOS/finch-assets-test: assets-test.m apps/AssetsTest/Info.plist apps/AssetsTest/Extra-Info.plist apps/AssetsTest/AssetsTest.xib $(shell find assets-test.xcassets -type f)
	rm -rf $(OUT)/apps/AssetsTest.app $(OUT)/assets-actool
	mkdir -p $(ASSETS_APP)/MacOS $(ASSETS_APP)/Resources/Extra.bundle/Contents/Resources
	for t in 26.0 10.9 10.11; do \
		mkdir -p $(OUT)/assets-actool/$$t && \
		xcrun actool --compile $(OUT)/assets-actool/$$t --platform macosx --minimum-deployment-target $$t \
			--output-format human-readable-text assets-test.xcassets >/dev/null 2>&1 || exit 1; \
	done
	cp $(OUT)/assets-actool/26.0/Assets.car $(ASSETS_APP)/Resources/Assets.car
	cp $(OUT)/assets-actool/10.9/Assets.car $(ASSETS_APP)/Resources/Assets-10.9.car
	cp $(OUT)/assets-actool/10.11/Assets.car $(ASSETS_APP)/Resources/Assets-10.11.car
	cp $(OUT)/assets-actool/26.0/Assets.car $(ASSETS_APP)/Resources/Extra.bundle/Contents/Resources/Assets.car
	cp apps/AssetsTest/Extra-Info.plist $(ASSETS_APP)/Resources/Extra.bundle/Contents/Info.plist
	cp apps/AssetsTest/Info.plist $(ASSETS_APP)/Info.plist
	xcrun ibtool --compile $(ASSETS_APP)/Resources/AssetsTest.nib apps/AssetsTest/AssetsTest.xib
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ assets-test.m -framework AppKit
	codesign -f -s - -i org.finch.test.assets $@

# Runs an app on a headless window server and drives it (Finch-only); hello-test.sh drives Hello.app.
all: $(OUT)/finch-watch
$(OUT)/finch-watch: watch.c crashwatch.c crashwatch.h debugger-vm.entitlements
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ watch.c crashwatch.c
	codesign -f -s - --entitlements debugger-vm.entitlements $@

$(OUT)/finch-app-test: app-test.c crashwatch.c crashwatch.h debugger.entitlements debugger-vm.entitlements ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ app-test.c crashwatch.c ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics -framework CoreFoundation -framework ImageIO
	codesign -f -s - --entitlements debugger.entitlements $@
	cp $@ $@-vm && codesign -f -s - --entitlements debugger-vm.entitlements $@-vm

$(OUT)/apps/Hello.app/Contents/MacOS/Hello: apps/Hello/main.m apps/Hello/AppDelegate.m apps/Hello/MainMenu.xib apps/Hello/Info.plist
	apps/Hello/build.sh

# A SwiftUI app driven on the headless window server: scenes, focus, drags and search.
all: $(OUT)/apps/Desktop.app/Contents/MacOS/Desktop
$(OUT)/apps/Desktop.app/Contents/MacOS/Desktop: swiftui-desktop-app.swift
	@mkdir -p $(@D)
	xcrun swiftc -parse-as-library -target arm64e-apple-macos26.0 -o $@ $<

# Another: windows by their values, sheets and Escape, a drag's source, kept tabs, and anchors.
all: $(OUT)/apps/Windows.app/Contents/MacOS/Windows
$(OUT)/apps/Windows.app/Contents/MacOS/Windows: swiftui-windows-app.swift
	@mkdir -p $(@D)
	xcrun swiftc -parse-as-library -target arm64e-apple-macos26.0 -o $@ $<

# Another: tabs, text selections, editable lists and outlines.
all: $(OUT)/apps/Controls.app/Contents/MacOS/Controls
$(OUT)/apps/Controls.app/Contents/MacOS/Controls: swiftui-controls-app.swift
	@mkdir -p $(@D)
	xcrun swiftc -parse-as-library -target arm64e-apple-macos26.0 -o $@ $<

# Another: a table's rows disclosed, selected, dragged and with menus.
all: $(OUT)/apps/Tables.app/Contents/MacOS/Tables
$(OUT)/apps/Tables.app/Contents/MacOS/Tables: swiftui-tables-app.swift
	@mkdir -p $(@D)
	xcrun swiftc -parse-as-library -target arm64e-apple-macos26.0 -o $@ $<

# Another: text files in a document group.
all: $(OUT)/apps/Notes.app/Contents/MacOS/Notes
$(OUT)/apps/Notes.app/Contents/MacOS/Notes: swiftui-document-app.swift
	@mkdir -p $(@D)
	xcrun swiftc -parse-as-library -target arm64e-apple-macos26.0 -o $@ $<

# And one whose documents are SwiftData's.
all: $(OUT)/apps/Cards.app/Contents/MacOS/Cards
$(OUT)/apps/Cards.app/Contents/MacOS/Cards: swiftdata-document-app.swift
	@mkdir -p $(@D)
	xcrun swiftc -parse-as-library -target arm64e-apple-macos26.0 -o $@ $<

# QuartzCore's transforms and constants (diff Apple's run and Finch's).
$(OUT)/finch-quartzcore-test: quartzcore-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -o $@ $< -framework QuartzCore -framework OpenGL -framework CoreGraphics -framework Foundation

# QuartzCore's CPU CGL path draws layer and renderer pixels through Mesa.
all: $(OUT)/finch-quartzcore-renderer-test
$(OUT)/finch-quartzcore-renderer-test: quartzcore-renderer-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -o $@ $< -framework QuartzCore -framework OpenGL -framework CoreGraphics -framework Foundation

# NSFileCoordinator and file presenters within a process (diff Apple's run and Finch's).
$(OUT)/finch-filecoordinator-test: filecoordinator-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework Foundation

# Security.framework and SystemConfiguration (diff Apple's run and Finch's).
$(OUT)/finch-security-test: security-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-unused-result -Wno-deprecated-declarations -o $@ $< -framework Foundation -framework Security

# A signed test bundle with one plain resource for SecCodeValidateFileResource.
SECURITY_RESOURCE_APP := $(OUT)/apps/SecurityResourceTest.app
SECURITY_RESOURCE_EXEC := $(SECURITY_RESOURCE_APP)/Contents/MacOS/finch-security-test
all: $(SECURITY_RESOURCE_EXEC)
$(SECURITY_RESOURCE_EXEC): $(OUT)/finch-security-test security-resource-fixture/Info.plist security-resource-fixture/marker.txt
	rm -rf $(SECURITY_RESOURCE_APP)
	mkdir -p $(SECURITY_RESOURCE_APP)/Contents/MacOS $(SECURITY_RESOURCE_APP)/Contents/Resources
	cp security-resource-fixture/Info.plist $(SECURITY_RESOURCE_APP)/Contents/Info.plist
	cp security-resource-fixture/marker.txt $(SECURITY_RESOURCE_APP)/Contents/Resources/marker.txt
	ln -s marker.txt $(SECURITY_RESOURCE_APP)/Contents/Resources/link.txt
	cp $(OUT)/finch-security-test $@
	codesign -f -s - -i org.finch.test.security-resource $(SECURITY_RESOURCE_APP)

$(OUT)/finch-sysconfig-test: sysconfig-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-unused-result -Wno-deprecated-declarations -o $@ $< -framework Foundation -framework SystemConfiguration

# The URL loading system against a loopback HTTP server (diff Apple's run and Finch's).
$(OUT)/finch-urlsession-test: urlsession-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-unused-result -Wno-deprecated-declarations -o $@ $< -framework Foundation

# HTTP/1.1 connections used again (diff Apple's and Finch's).
$(OUT)/finch-urlsession-keepalive-test: urlsession-keepalive-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework Foundation

all: $(OUT)/finch-urlsession-ntlm-test
$(OUT)/finch-urlsession-ntlm-test: urlsession-ntlm-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework Foundation

# Files' content types (diff against Apple's Foundation and UniformTypeIdentifiers)
$(OUT)/finch-content-types-test: content-types-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework Foundation -framework UniformTypeIdentifiers

# NSDataDetector's phone numbers and links (diff against Apple's Foundation)
$(OUT)/finch-data-detector-test: data-detector-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework Foundation

# Ports registered with the bootstrap server: launchd's on the host, finch-init's in the VM.
$(OUT)/finch-bootstrap-register-test: bootstrap-register-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $<

# Defaults from the command line (diff Apple's and Finch's).
$(OUT)/finch-defaults-arguments-test: defaults-arguments-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework Foundation

# Compressed bodies and the headers that ask for them (diff Apple's and Finch's).
$(OUT)/finch-urlsession-coding-test: urlsession-coding-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework Foundation -lcompression -lz

# HTTPS server-trust challenges, compared with Apple's using a local TLS server.
all: $(OUT)/finch-cookie-rules-test $(OUT)/finch-urlsession-privacy-test
$(OUT)/finch-cookie-rules-test $(OUT)/finch-urlsession-privacy-test: $(OUT)/finch-%: %.m
all: $(OUT)/finch-urlsession-addresses-test
$(OUT)/finch-urlsession-addresses-test: urlsession-addresses-test.m
all: $(OUT)/finch-urlsession-addresses-test $(OUT)/finch-cookie-rules-test $(OUT)/finch-urlsession-privacy-test $(OUT)/finch-urlcache-files-test
$(OUT)/finch-urlsession-addresses-test $(OUT)/finch-cookie-rules-test $(OUT)/finch-urlsession-privacy-test $(OUT)/finch-urlcache-files-test: $(OUT)/finch-%: %.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework Foundation
	codesign -f -s - $@ 2>/dev/null

$(OUT)/finch-urlsession-become-test: urlsession-become-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework Foundation
	codesign -f -s - $@ 2>/dev/null

$(OUT)/finch-urlsession-private-test: urlsession-private-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-unused-result -Wno-deprecated-declarations -o $@ $< -framework Foundation -framework Security

$(OUT)/finch-urlsession-trust-test: urlsession-trust-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-unused-result -Wno-deprecated-declarations -o $@ $< -framework Foundation -framework Security -framework CFNetwork

# NSTextFinder and the find bar through NSTextView (diff Apple's run and Finch's).
$(OUT)/finch-textfinder-test: textfinder-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework AppKit

# NSRulerView, its markers, and the text view's ruler (diff Apple's run and Finch's).
$(OUT)/finch-ruler-test: ruler-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework AppKit

# Text blocks and tables: the model, archives, and cells side by side (diff Apple's run and Finch's).
$(OUT)/finch-textblock-test: textblock-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework AppKit

# NSAttributedString's document formats: RTF, RTFD, plain text (diff Apple's run and Finch's).
$(OUT)/finch-markdown-test: markdown-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -fblocks -Wno-unused-parameter -o $@ $< -framework Foundation

$(OUT)/finch-rtf-test: rtf-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework AppKit

# Bundle localization: preferred localizations, .strings and .loctable tables (diff Apple's run and Finch's).
$(OUT)/finch-l10n-test: l10n-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework Foundation

# CFNotificationCenter's three centers (diff Apple's run and Finch's).
$(OUT)/finch-cfnotify-test: cfnotify-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework Foundation

# Core Animation's layers, animations and transactions (diff Apple's run and Finch's).
$(OUT)/finch-calayer-test: calayer-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework QuartzCore -framework CoreGraphics -framework Foundation

# ImageCaptureCore, ICADevices and ImageKit (through Quartz) as Image Capture uses them (diff Apple's
# run and Finch's but the first line; on the host, Finch's with DYLD_FRAMEWORK_PATH including
# build/root/System/Library/Frameworks/Quartz.framework/Frameworks, where ImageKit is, and FINCH_FONT_DIRS).
$(OUT)/finch-imagekit-test: imagekit-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework Quartz -framework ImageCaptureCore -framework ICADevices

# ImageKit's views and panels (diff Apple's run and Finch's but the first line).
$(OUT)/finch-imagekit-views-test: imagekit-views-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework Quartz -framework CoreImage -framework ImageIO

# NSSplitView and NSTabView (diff Apple's run and Finch's).
$(OUT)/finch-appkit-containers-test: appkit-containers-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit

# NSXPCConnection: finch-nsxpc-test inside FinchXPCTest.app with its XPC service
# (Contents/XPCServices/org.finch.test.nsxpc.xpc). Run the app's executable: on
# macOS launchd starts the bundled service; in the VM, finch-init does.
# finch-nsxpc-test runs it for the suites.
NSXPC_APP := $(OUT)/apps/FinchXPCTest.app
NSXPC_SVC := $(NSXPC_APP)/Contents/XPCServices/org.finch.test.nsxpc.xpc
$(NSXPC_APP)/Contents/MacOS/finch-nsxpc-test: nsxpc-test.m nsxpc-service.m nsxpc-test.h apps/FinchXPCTest/Info.plist apps/FinchXPCTest/Service-Info.plist
	@mkdir -p $(NSXPC_APP)/Contents/MacOS $(NSXPC_SVC)/Contents/MacOS
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $(NSXPC_SVC)/Contents/MacOS/org.finch.test.nsxpc nsxpc-service.m -framework Foundation
	cp apps/FinchXPCTest/Service-Info.plist $(NSXPC_SVC)/Contents/Info.plist
	codesign -f -s - -i org.finch.test.nsxpc $(NSXPC_SVC)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ nsxpc-test.m -framework Foundation
	cp apps/FinchXPCTest/Info.plist $(NSXPC_APP)/Contents/Info.plist
	codesign -f -s - -i org.finch.test.nsxpc-client $(NSXPC_APP)

# ForceFeedback, with a plug-in library that stands in for IOKit's plug-in calls.
all: $(OUT)/finch-forcefeedback-test
$(OUT)/libforcefeedback-plugin.dylib: forcefeedback-plugin.c forcefeedback-plugin.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-unused-parameter -dynamiclib -install_name @loader_path/libforcefeedback-plugin.dylib -o $@ $< -framework IOKit -framework CoreFoundation
$(OUT)/finch-forcefeedback-test: forcefeedback-test.c $(OUT)/libforcefeedback-plugin.dylib
	$(CC) $(CFLAGS) -o $@ $^ -framework ForceFeedback -framework CoreFoundation

all: $(OUT)/finch-corehaptics-test
$(OUT)/finch-corehaptics-test: corehaptics-test.m
	$(CC) $(CFLAGS) -fobjc-arc $< -framework CoreHaptics -framework Foundation -o $@

all: $(OUT)/finch-coremediaio-test
$(OUT)/finch-coremediaio-test: coremediaio-test.m
	$(CC) $(CFLAGS) -fobjc-arc -Wno-nonnull -Wno-deprecated-declarations $< -framework CoreMediaIO -framework CoreMedia -framework CoreVideo -framework CoreFoundation -framework Foundation -o $@

all: $(OUT)/finch-laembeddedui-test
$(OUT)/finch-laembeddedui-test: laembeddedui-test.m
	$(CC) $(CFLAGS) -fobjc-arc $< -framework AppKit -framework LocalAuthentication -framework LocalAuthenticationEmbeddedUI -o $@

all: $(OUT)/finch-pmenergy-test
$(OUT)/finch-pmenergy-test: pmenergy-test.c ../libpmenergy/pmenergy.h
	$(CC) $(CFLAGS) $< -lpmenergy -lpmsample -o $@

all: $(OUT)/finch-codesigner-test
$(OUT)/finch-codesigner-test: codesigner-test.c
	$(CC) $(CFLAGS) $< -framework Security -framework CoreFoundation -o $@

all: $(OUT)/finch-networkextension-test $(OUT)/finch-networkextension-refusal-test
$(OUT)/finch-networkextension-test $(OUT)/finch-networkextension-refusal-test: $(OUT)/finch-%: %.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework Foundation -framework NetworkExtension

all: $(OUT)/finch-metrickit-test
$(OUT)/finch-metrickit-test: metrickit-test.m sealed.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-unused-parameter -fobjc-arc -o $@ $< -framework Foundation -framework MetricKit

all: $(OUT)/finch-storekit-test $(OUT)/finch-storekit-swift-test $(OUT)/finch-storekit-nostore-test $(OUT)/finch-storekit-swiftui-test $(OUT)/finch-storekit-swiftui-nostore-test
$(OUT)/finch-storekit-test: storekit-test.m sealed.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-unused-parameter -fobjc-arc -o $@ $< -framework AppKit -framework StoreKit
$(OUT)/finch-storekit-swift-test $(OUT)/finch-storekit-nostore-test $(OUT)/finch-storekit-swiftui-test $(OUT)/finch-storekit-swiftui-nostore-test: $(OUT)/finch-%: %.swift sealed.h
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.4 -swift-version 5 -suppress-warnings -import-objc-header sealed.h -o $@ $<

# (gamekit-test loads GameKit itself, once it is sealed)
all: $(OUT)/finch-gamekit-test $(OUT)/finch-gamekit-signedout-test
$(OUT)/finch-gamekit-test: gamekit-test.m sealed.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-unused-parameter -fobjc-arc -o $@ $< -framework AppKit
$(OUT)/finch-gamekit-signedout-test: gamekit-signedout-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-unused-parameter -fobjc-arc -o $@ $< -framework AppKit -framework GameKit

SPRITEKIT_TESTS := $(OUT)/finch-spritekit-node-test $(OUT)/finch-spritekit-action-test $(OUT)/finch-spritekit-render-test $(OUT)/finch-spritekit-scene-test $(OUT)/finch-spritekit-view-test $(OUT)/finch-spritekit-physics-test $(OUT)/finch-spritekit-joint-test $(OUT)/finch-spritekit-field-test $(OUT)/finch-spritekit-emitter-test $(OUT)/finch-spritekit-tilemap-test $(OUT)/finch-spritekit-files-test $(OUT)/finch-spritekit-warp-test
all: $(SPRITEKIT_TESTS) $(OUT)/finch-spritekit-atlas-test $(OUT)/finch-spritekit-swift-test
$(OUT)/finch-spritekit-swift-test: spritekit-swift-test.swift
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.4 -swift-version 5 -O -suppress-warnings -o $@ $<
# (it carries the catalog that actool makes of assets-test.xcassets)
$(OUT)/finch-spritekit-atlas-test: spritekit-atlas-test.m $(ASSETS_APP)/MacOS/finch-assets-test
	$(CC) $(CFLAGS) -Wno-unused-parameter -Wno-nonnull -fobjc-arc -o $@ $< -sectcreate __DATA __catalog $(OUT)/assets-actool/26.0/Assets.car -framework AppKit -framework CoreImage -framework ImageIO -framework SpriteKit
$(SPRITEKIT_TESTS): $(OUT)/finch-%: %.m spritekit-physics.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-unused-parameter -Wno-nonnull -fobjc-arc -o $@ $< -framework AppKit -framework Metal -framework QuartzCore -framework SpriteKit

SCENEKIT_TESTS := $(OUT)/finch-scenekit-nodes-test $(OUT)/finch-scenekit-geometry-test $(OUT)/finch-scenekit-shapes-test $(OUT)/finch-scenekit-deform-test $(OUT)/finch-scenekit-materials-test $(OUT)/finch-scenekit-scene-test $(OUT)/finch-scenekit-actions-test $(OUT)/finch-scenekit-animation-test $(OUT)/finch-scenekit-constraints-test $(OUT)/finch-scenekit-sound-test $(OUT)/finch-scenekit-files-test $(OUT)/finch-scenekit-collada-test $(OUT)/finch-scenekit-damage-test
all: $(SCENEKIT_TESTS)
$(SCENEKIT_TESTS): $(OUT)/finch-%: %.m scenekit-print.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-unused-parameter -Wno-nonnull -fobjc-arc -o $@ $< -framework AppKit -framework AVFAudio -framework Metal -framework QuartzCore -framework SceneKit

all: $(OUT)/finch-safariservices-test
$(OUT)/finch-safariservices-test: safariservices-test.m
	$(CC) $(CFLAGS) -fobjc-arc -Wno-nonnull -Wno-unused-value $< -framework SafariServices -framework AppKit -framework Foundation -o $@

all: $(OUT)/finch-cups-test
$(OUT)/finch-cups-test: cups-test.c
	$(CC) $(CFLAGS) $< -lcups -o $@
	codesign -f -s - -i org.finch.test.cups-test $@

# AppExtension.main() in processes that launchd starts, for an app's connections.
all: $(OUT)/finch-extension-main-test
$(OUT)/apps/FinchExtensionTest.app/Contents/MacOS/finch-extension-main-test: extension-main-test.swift extension-main-service.swift extension-main-launcher.c apps/FinchExtensionTest/build.sh
	apps/FinchExtensionTest/build.sh "$(abspath $(OUT)/apps/FinchExtensionTest.app)"
$(OUT)/finch-extension-main-test: app-exec.c $(OUT)/apps/FinchExtensionTest.app/Contents/MacOS/finch-extension-main-test
	$(CC) $(CFLAGS) -DAPP='"FinchExtensionTest.app/Contents/MacOS/finch-extension-main-test"' -o $@ $<

all: $(OUT)/finch-nsxpc-test $(OUT)/finch-xpc-multi-test
$(OUT)/finch-nsxpc-test: app-exec.c $(NSXPC_APP)/Contents/MacOS/finch-nsxpc-test
	$(CC) $(CFLAGS) -DAPP='"FinchXPCTest.app/Contents/MacOS/finch-nsxpc-test"' -o $@ $<

# XPC services in an app and in frameworks, and instances of them (apps/FinchXPCMulti/build.sh;
# libxpc's `make test` also runs it on the host against finch-init's code).
XPC_MULTI := $(OUT)/apps/FinchXPCMulti.app/Contents/MacOS/FinchXPCMulti
$(XPC_MULTI): xpc-multi-test.c xpc-multi-service.m xpc-multi.h apps/FinchXPCMulti/build.sh
	@mkdir -p $(OUT)/apps
	apps/FinchXPCMulti/build.sh $(OUT)/apps $(CFLAGS)
$(OUT)/finch-xpc-multi-test: app-exec.c $(XPC_MULTI)
	$(CC) $(CFLAGS) -DAPP='"FinchXPCMulti.app/Contents/MacOS/FinchXPCMulti"' -o $@ $<

$(OUT)/finch-xpc-service-test: xpc-service-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fblocks -o $@ $<
	codesign -f -s - -i org.finch.test.xpc-service $@

$(OUT)/finch-launch-bench: launch-bench.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $<
	codesign -f -s - -i org.finch.test.launch-bench $@

$(OUT)/finch-cxx-test: cxx-test.cpp
	@mkdir -p $(OUT)
	$(CXX) $(CFLAGS) -std=c++23 -o $@ $<
	codesign -f -s - -i org.finch.test.cxx $@

$(OUT)/finch-objc-test: objc-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -fobjc-exceptions -Wl,-dead_strip_dylibs -o $@ $<   # drops the implicit (unused) Foundation link
	codesign -f -s - -i org.finch.test.objc $@

$(OUT)/finch-crypto-test: crypto-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $< -L$(shell xcrun --sdk macosx --show-sdk-path)/usr/lib/system -lcorecrypto
	codesign -f -s - -i org.finch.test.crypto $@

$(OUT)/finch-log-test: log-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fblocks -o $@ $<
	codesign -f -s - -i org.finch.test.log $@

$(OUT)/finch-hardened-test: hardened-test.c hardened.entitlements
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fblocks -o $@ $<
	codesign -f -s - -i org.finch.test.hardened --entitlements hardened.entitlements $@

$(OUT)/finch-debuggee: debuggee.c debuggee.entitlements
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $<
	codesign -f -s - -i org.finch.test.debuggee --entitlements debuggee.entitlements $@

$(OUT)/finch-introspect-test: introspect-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fblocks -idirafter ../../build/sdk/include -o $@ $<
	codesign -f -s - -i org.finch.test.introspect $@

$(OUT)/finch-socket-test: socket-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $<
	codesign -f -s - -i org.finch.test.socket $@

clean:
	rm -f $(OUT)/finch-keychain-crypto-test
	rm -f $(OUT)/finch-security-keychain-encryption-test
	rm -f $(OUT)/finch-security-keychain-service-test
	rm -f $(OUT)/finch-security-keychain-storage-test
	rm -f $(OUT)/finch-console-policy-test
	rm -f $(OUT)/finch-audioconverter-test $(OUT)/finch-security-roots-test
	rm -f $(OUT)/finch-extaudiofile-test $(OUT)/finch-audiounit-test $(OUT)/finch-audioqueue-test $(OUT)/finch-avaudio-buffer-test $(OUT)/finch-mdnsd-test
	rm -f $(OUT)/finch-avaudio-file-test $(OUT)/finch-avaudio-converter-test
	rm -f $(OUT)/finch-configd-service-test $(OUT)/finch-diskarbitration-session-test
	rm -f $(OUT)/finch-configd-daemon-test $(OUT)/finch-configd-contained-service $(OUT)/finch-configd-dns-test $(OUT)/finch-dns-configuration-test $(OUT)/finch-mdnsd-resolvers-test
	rm -rf $(OUT)/configd-dns-test.include
	rm -f $(OUT)/finch-account-tools-test
	rm -f $(OUT)/finch-account-login-test
	rm -f $(OUT)/finch-configd-network-test
	rm -f $(OUT)/finch-appkit-containers2-render-test $(OUT)/finch-appkit-controls2-render-test $(OUT)/finch-appkit-color-browser-render-test
	rm -rf $(OUT)/finch-appkit-containers2-test $(OUT)/appkit-containers2-test.nib $(OUT)/appkit-color-browser-test.nib $(OUT)/appkit-controls2-test.nib
	rm -f $(OUT)/finch-appkit-misc2-test
	rm -f $(OUT)/finch-swift-runtime-test
	rm -f $(OUT)/finch-coreservices-test $(OUT)/finch-security-core-test $(OUT)/finch-sysconfig-core-test $(OUT)/finch-appkit-gestures-test $(OUT)/finch-appkit-controls2-test
	rm -rf $(OUT)/apps/Hello.app $(OUT)/apps/FinchXPCTest.app $(OUT)/apps/AssetsTest.app $(OUT)/assets-actool
	rm -rf $(OUT)/finch-network-c-test $(OUT)/finch-pasteboard-rich-test $(OUT)/finch-filewrapper-rtfd-test $(OUT)/finch-coredata-binary-test $(OUT)/finch-appkit-classes-test $(OUT)/finch-coredata-xml-test $(OUT)/finch-do-test $(OUT)/finch-coredata-hash-test $(OUT)/finch-coredata-classes-test $(OUT)/finch-coredata-migration-test $(OUT)/finch-coredata-stores-test $(OUT)/finch-appkit-edges-test $(OUT)/finch-foundation-edges-test $(OUT)/finch-websocket-test $(OUT)/finch-new-classes-test $(OUT)/finch-file-replace-test $(OUT)/finch-distnotify-test $(OUT)/finch-coresymbolication-test $(OUT)/finch-cf-classes-test $(OUT)/finch-cf-associated-test $(OUT)/finch-imagekit-test $(OUT)/finch-appkit-containers-test $(OUT)/finch-quartzcore-test $(OUT)/finch-calayer-test $(OUT)/finch-cfnotify-test $(OUT)/finch-l10n-test $(OUT)/finch-app-test $(OUT)/finch-uti-test $(OUT)/finch-appkit-controls-test $(OUT)/controls-test.nib $(OUT)/finch-appkit-controls-window-test $(OUT)/finch-appkit-fieldwork-controls-test $(OUT)/finch-appkit-fieldwork-windows-test $(OUT)/finch-appkit-tabs-window-test $(OUT)/finch-rail-test $(OUT)/finch-instrumentbar-test $(OUT)/finch-appkit-popup-menu-test $(OUT)/finch-settings-test $(OUT)/finch-appearance-change-test $(OUT)/finch-filemanager-test $(OUT)/finch-files-desktop-test $(OUT)/finch-ws-input-test $(OUT)/finch-ws-session-test $(OUT)/finch-loginwindow-test $(OUT)/finch-login-driver $(OUT)/finch-appkit-secure-window-test $(OUT)/finch-system-display-test $(OUT)/finch-appkit-menu-test $(OUT)/menu-test.nib $(OUT)/finch-appkit-menu-window-test $(OUT)/finch-appkit-document-test $(OUT)/doc-test.nib $(OUT)/vc-test.nib $(OUT)/finch-nib-test $(OUT)/nib-test.nib $(OUT)/finch-appkit-draw-test $(OUT)/finch-appkit-window-test $(OUT)/finch-appkit-core-test $(OUT)/finch-uifoundation-test $(OUT)/finch-cgpdf-test $(OUT)/finch-ws-test $(OUT)/finch-ct-test $(OUT)/finch-ct-layout-test $(OUT)/finch-ct-fonts-test $(OUT)/finch-imageio-test $(OUT)/finch-xmlparser-test $(OUT)/finch-measurement-test $(OUT)/finch-cg-draw-test $(OUT)/finch-cg-test $(OUT)/finch-documents-test $(OUT)/finch-predicate-test $(OUT)/finch-streams-test $(OUT)/finch-misc-test $(OUT)/finch-collections-test $(OUT)/finch-archive-test $(OUT)/finch-data-test $(OUT)/finch-kvc-test $(OUT)/finch-intl-test $(OUT)/finch-files-test $(OUT)/finch-runtime-test $(OUT)/finch-foundation-test $(OUT)/finch-forward-test $(OUT)/finch-bridge-test $(OUT)/finch-compression-test $(OUT)/finch-pam-test $(OUT)/finch-dlopen $(OUT)/finch-swift-hello $(OUT)/finch-cf-test $(OUT)/finch-socket-test $(OUT)/finch-introspect-test $(OUT)/finch-debuggee $(OUT)/finch-libsystem-test $(OUT)/finch-xpc-service-test $(OUT)/finch-launch-bench $(OUT)/finch-cxx-test $(OUT)/finch-objc-test $(OUT)/finch-crypto-test $(OUT)/finch-log-test $(OUT)/finch-hardened-test $(OUT)/finch-appkit-text-test $(OUT)/appkit-text-test.nib $(OUT)/finch-appkit-text-window-test $(OUT)/finch-textkit2-test $(OUT)/finch-appkit-bindings-test $(OUT)/appkit-bindings-test.nib $(OUT)/finch-appkit-layout-test $(OUT)/layout-test.nib $(OUT)/layout-test.storyboardc $(OUT)/finch-appkit-panels-test $(OUT)/finch-appkit-panels-window-test $(OUT)/finch-swift-overlay-test $(OUT)/finch-network-loopback-test $(OUT)/network-main $(OUT)/finch-network-tls-listener-test $(OUT)/finch-network-stress-test $(OUT)/finch-network-structured-test $(OUT)/finch-network-c-protocols-test $(OUT)/finch-network-websocket-test $(OUT)/finch-network-framer-test

	rm -f $(SCENEKIT_TESTS)
	rm -f $(OUT)/finch-storekit-swiftui-test $(OUT)/finch-storekit-swiftui-nostore-test
	rm -f $(OUT)/finch-quartzcore-renderer-test

.PHONY: all clean

$(OUT)/dispatch-watchdog-compare: dispatch-watchdog-compare.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fblocks $< -o $@

check-dispatch-watchdog: $(OUT)/dispatch-watchdog-compare
	$(OUT)/dispatch-watchdog-compare $(abspath ../../build/root/usr/lib/system/libdispatch.dylib)

.PHONY: check-dispatch-watchdog

# ColorSync profiles and transforms (diff host and VM runs).
$(OUT)/finch-colorsync-test: colorsync-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-unused-parameter -Wno-four-char-constants -Wno-multichar -o $@ $< -framework ColorSync -framework CoreFoundation

$(OUT)/finch-cookies-test: cookies-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-unused-result -o $@ $< -framework Foundation

# AppKit's edges: pop-up cells, tab views, button and text cells (diff Apple's and Finch's).
$(OUT)/finch-appkit-edges-test: appkit-edges-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-value -o $@ $< -framework AppKit

# AppKit's typesetters, touches, legacy image reps, Writing Tools and smaller classes
# (diff Apple's and Finch's).
$(OUT)/finch-appkit-classes-test: appkit-classes-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -Wno-nonnull -o $@ $< -framework AppKit -framework CoreData -framework Foundation

# Core Data's XML store through NSPersistentDocument, read across systems.
$(OUT)/finch-coredata-xml-test: coredata-xml-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework CoreData -framework Foundation

# Network's C API, with ARC (diff Apple's and Finch's).
$(OUT)/finch-network-c-test: network-c-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework Network -framework Foundation

$(OUT)/finch-network-c-protocols-test: network-c-protocols-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework Network -framework Foundation

# Rich text and images through the pasteboard (diff Apple's and Finch's).
$(OUT)/finch-pasteboard-rich-test: pasteboard-rich-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework Foundation

# File wrappers' serialized representation (RTFD), read across systems.
$(OUT)/finch-filewrapper-rtfd-test: filewrapper-rtfd-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework Foundation

# The same through Core Data's binary store.
$(OUT)/finch-coredata-binary-test: coredata-xml-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -DCD_BINARY_STORE -o $@ $< -framework AppKit -framework CoreData -framework Foundation

# Distributed Objects between two processes (diff Apple's and Finch's).
$(OUT)/finch-do-test: do-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-result -Wno-unused-parameter -o $@ $< -framework Foundation

# Core Data's version hashes and checksums (diff Apple's and Finch's).
$(OUT)/finch-coredata-hash-test: coredata-hash-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework CoreData -framework Foundation

# Core Data's newer classes: derived and composite attributes, batch inserts,
# fetch expressions, the CloudKit container (diff Apple's and Finch's).
$(OUT)/finch-coredata-classes-test: coredata-classes-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -o $@ $< -framework CoreData -framework Foundation

# Inferred, lightweight and mapping-model migration (diff Apple's and Finch's).
$(OUT)/finch-coredata-migration-test: coredata-migration-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework CoreData -framework Foundation

# Custom persistent stores and the SQLite store's relationships (diff Apple's and Finch's).
$(OUT)/finch-coredata-stores-test: coredata-stores-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-nonnull -o $@ $< -framework CoreData -framework Foundation

# Foundation's edges, section by section (diff Apple's and Finch's).
$(OUT)/finch-foundation-edges-test: foundation-edges-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-nonnull -Wno-unused-variable -Wno-unused-value -Wno-format-security -o $@ $< -framework Foundation

# NSURLSession's WebSocket and stream tasks against servers of its own (diff Apple's and Finch's).
$(OUT)/finch-websocket-test: websocket-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -o $@ $< -framework Foundation

# Foundation's grammar, extension item, protocol checker and purgeable data classes
# (diff Apple's and Finch's).
$(OUT)/finch-new-classes-test: new-classes-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework Foundation

# NSFileManager's item replacement (diff Apple's and Finch's).
$(OUT)/finch-file-replace-test: file-replace-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework Foundation

# NSDistributedNotificationCenter, within the process (diff Apple's and Finch's) and between
# processes (guest: tools/vm/test-distnotify.sh).
$(OUT)/finch-distnotify-test: distnotify-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework Foundation

# CoreFoundation's constant, tagged, block-invocation and shared-key-set classes (diff Apple's and Finch's).
$(OUT)/finch-cf-classes-test: cf-classes-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fno-objc-arc -fblocks -o $@ $< -framework Foundation

$(OUT)/finch-cf-associated-test: cf-associated-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fno-objc-arc -fblocks -o $@ $< -framework Foundation

$(OUT)/finch-foundation-more-test: foundation-more-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework Foundation

all: $(OUT)/finch-foundation-gaps-test
$(OUT)/finch-foundation-gaps-test: foundation-gaps-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -o $@ $< -framework Foundation

$(OUT)/finch-textformats-test: textformats-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework Cocoa

$(OUT)/finch-worddoc-test: worddoc-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework Cocoa

$(OUT)/finch-fileversion-test: fileversion-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework Foundation

$(OUT)/finch-applescript-test: applescript-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework Carbon -framework OSAKit

$(OUT)/finch-appkit-values-test: appkit-values-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework AppKit -framework CoreImage

$(OUT)/finch-exports-test: exports-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework AppKit

$(OUT)/finch-quicklook-test: quicklook-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -o $@ $< -framework AppKit -framework QuickLook -framework QuickLookThumbnailing -framework Quartz -framework QuickLookUI

$(OUT)/finch-smallprivate-test: smallprivate-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework Foundation -framework CoreGraphics -F/System/Library/PrivateFrameworks -framework SoftLinking -framework AppSupport

$(OUT)/finch-iconservices-test: iconservices-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $< -framework Foundation -framework CoreGraphics -F/System/Library/PrivateFrameworks -framework IconServices

$(OUT)/finch-colorsync-devices-test: colorsync-devices-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-unused-parameter -o $@ $< -framework ColorSync -framework CoreFoundation

# HIServices: AXValue, text markers, the Process Manager (diff host and VM runs).
$(OUT)/finch-hiservices-test: hiservices-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework ApplicationServices -framework CoreFoundation

# CFNetwork: HTTP messages and streams against a loopback server, sockets, hosts, proxies (diff host and VM runs).
$(OUT)/finch-cfnetwork-test: cfnetwork-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework CFNetwork -framework CoreFoundation

# CoreImage: colors, vectors, images, contexts and filters' pixels (diff host and VM runs).
$(OUT)/finch-coreimage-test: coreimage-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework CoreImage -framework CoreVideo -framework IOSurface -framework CoreGraphics -framework Foundation
# Each Core Image filter's picture, held against the ones measured on macOS (--record makes the .inc).
all: $(OUT)/finch-coreimage-filters-test
$(OUT)/finch-coreimage-filters-test: coreimage-filters-test.m coreimage-filters-cases.inc coreimage-filters-test.inc
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-missing-field-initializers -o $@ $< -framework CoreImage -framework CoreText -framework CoreGraphics -framework Foundation

# Quartz Event Services: events and sources as values (diff host and VM runs).
$(OUT)/finch-cgevent-test: cgevent-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework ApplicationServices -framework CoreFoundation

# Text Input Sources and UCKeyTranslate on the current layout (diff host and VM runs).
$(OUT)/finch-keylayout-test: keylayout-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework Carbon -framework CoreFoundation

$(OUT)/finch-keylayouts-test: keylayouts-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework Carbon -framework CoreFoundation

# Status items, Carbon hot keys and posted Quartz events, on a headless window server (Finch-only).
$(OUT)/finch-appkit-statusbar-test: appkit-statusbar-test.m ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -Wno-four-char-constants -o $@ $< -framework AppKit -framework Carbon ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics

# Cocoa scripting's specifiers and commands, NSNetService's TXT records (diff host and VM runs).
$(OUT)/finch-scripting-test: scripting-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-four-char-constants -Wno-deprecated-declarations -o $@ $< -framework Foundation

# Contacts: the model, formatters and vCard (diff host and VM runs); with "store", the
# contacts store in a fresh home (Finch-only: contacts-store-test.expected).
$(OUT)/finch-contacts-test: contacts-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework Contacts -framework Foundation

# EventKit: rules and unsaved objects, and the Swift half (diff host and VM runs); the store
# in a fresh home (Finch-only).
all: $(OUT)/finch-eventkit-test $(OUT)/finch-eventkit-swift-test $(OUT)/finch-eventkit-store-test
$(OUT)/finch-eventkit-test: eventkit-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -Wno-objc-method-access -o $@ $< \
	    -framework EventKit -framework CoreLocation -framework CoreGraphics -framework Foundation
$(OUT)/finch-eventkit-store-test: eventkit-store-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework EventKit -framework Foundation
$(OUT)/finch-eventkit-swift-test: eventkit-swift-test.swift
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -swift-version 6 -O -o $@ $<

# Accounts: the store as a Mac with no Internet accounts answers (diff host and VM runs).
$(OUT)/finch-accounts-test: accounts-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework Accounts -framework Foundation

# Metal: descriptors as values (diff host and VM runs); with "devices", the devices.
$(OUT)/finch-metal-test: metal-test.m metal-device.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework Metal -framework Foundation

# Metal's software device without shaders: memory, queues, blits (diff host and VM runs).
all: $(OUT)/finch-metal-device-test
$(OUT)/finch-metal-device-test: metal-device-test.m metal-device.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework Metal -framework IOSurface -framework Foundation

# Compute kernels, compiled into the program by Apple's compiler.
# What's compiled for older systems calls some functions otherwise.
$(OUT)/%.metallib: %.metal
	@mkdir -p $(OUT)
	xcrun -sdk macosx metal -std=metal3.2 -mmacosx-version-min=26.0 -o $@ $<
$(OUT)/%-old.metallib: %.metal
	@mkdir -p $(OUT)
	xcrun -sdk macosx metal -std=metal3.1 -mmacosx-version-min=14.0 -o $@ $<
all: $(OUT)/finch-metal-compute-test
$(OUT)/finch-metal-compute-test: metal-compute-test.m metal-device.h $(OUT)/metal-compute-test.metallib $(OUT)/metal-compute-test-old.metallib metal-compute-test.metal
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -sectcreate __DATA __source metal-compute-test.metal -sectcreate __DATA __metallib $(OUT)/metal-compute-test.metallib -sectcreate __DATA __oldlib $(OUT)/metal-compute-test-old.metallib -framework Metal -framework Foundation

all: $(OUT)/finch-metal-source-test
$(OUT)/finch-metal-source-test: metal-source-test.m metal-device.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework Metal -framework Foundation

all: $(OUT)/finch-metal-claims-test
$(OUT)/finch-metal-claims-test: metal-claims-test.m metal-device.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework Metal -framework Foundation

all: $(OUT)/finch-metal-common-test
$(OUT)/finch-metal-common-test: metal-common-test.m metal-device.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework Metal -framework Foundation
all: $(OUT)/finch-metal-start-test
$(OUT)/finch-metal-start-test: metal-start-test.m metal-device.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework Metal -framework Foundation
all: $(OUT)/finch-metal-missing-test
$(OUT)/finch-metal-missing-test: metal-start-test.m metal-device.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -DMISSING -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework Metal -framework Foundation
all: $(OUT)/finch-metal-files-test
$(OUT)/finch-metal-files-test: metal-files-test.m metal-device.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework Metal -framework Foundation
all: $(OUT)/finch-metal-texels-test
$(OUT)/finch-metal-texels-test: metal-texels-test.m metal-device.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework Metal -framework Foundation
# (how long ordinary frames take: no test)
all: $(OUT)/finch-metal-draws-test
$(OUT)/finch-metal-draws-test: metal-draws-test.m metal-device.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework Metal -framework Foundation
all: $(OUT)/finch-metal-time-test
$(OUT)/finch-metal-time-test: metal-time-test.m metal-device.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework Metal -framework Foundation
all: $(OUT)/finch-metal-bench
$(OUT)/finch-metal-bench: metal-bench.m metal-device.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework Metal -framework MetalPerformanceShaders -framework Foundation
all: $(OUT)/finch-metal-common3-test
$(OUT)/finch-metal-common3-test: metal-common3-test.m metal-device.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework Metal -framework Foundation
all: $(OUT)/finch-metal-mac2-test
$(OUT)/finch-metal-mac2-test: metal-mac2-test.m metal-device.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework Metal -framework Foundation
all: $(OUT)/finch-mps-ndarray-test
$(OUT)/finch-mps-ndarray-test: mps-ndarray-test.m metal-device.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework MetalPerformanceShaders -framework Metal -framework Foundation
all: $(OUT)/finch-mps-core-test
$(OUT)/finch-mps-core-test: mps-core-test.m metal-device.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework MetalPerformanceShaders -framework Metal -framework Foundation
all: $(OUT)/finch-mps-image-test
$(OUT)/finch-mps-image-test: mps-image-test.m metal-device.h mps-image-test.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework MetalPerformanceShaders -framework Metal -framework Foundation
all: $(OUT)/finch-mps-image2-test
$(OUT)/finch-mps-image2-test: mps-image2-test.m metal-device.h mps-image-test.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework MetalPerformanceShaders -framework Metal -framework Foundation
all: $(OUT)/finch-mps-conversion-test
$(OUT)/finch-mps-conversion-test: mps-conversion-test.m metal-device.h mps-image-test.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework MetalPerformanceShaders -framework Metal -framework Foundation -framework CoreGraphics
all: $(OUT)/finch-mps-matrix-test
$(OUT)/finch-mps-matrix-test: mps-matrix-test.m metal-device.h mps-image-test.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework MetalPerformanceShaders -framework Metal -framework Foundation
all: $(OUT)/finch-metal-indirect-test
$(OUT)/finch-metal-indirect-test: metal-indirect-test.m metal-device.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework Metal -framework Foundation
all: $(OUT)/finch-metal-tessellation-test
$(OUT)/finch-metal-tessellation-test: metal-tessellation-test.m metal-device.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework Metal -framework Foundation

# In an app with Metal's compiler service (userland/Metal/build.sh makes it) under another name than
# Apple's, for tools/host-tests.sh. In the VM the framework's own service answers.
METAL_SOURCE := $(OUT)/apps/MetalSource.app/Contents
METAL_COMPILER := $(wildcard $(OUT)/metal-compiler/MTLCompilerService.xpc)
ifneq ($(METAL_COMPILER),)
all: $(METAL_SOURCE)/MacOS/finch-metal-source-test
endif
$(METAL_SOURCE)/MacOS/finch-metal-source-test: $(OUT)/finch-metal-source-test $(METAL_COMPILER)/Contents/MacOS/MTLCompilerService apps/FinchXPCTest/Info.plist
	rm -rf $(METAL_SOURCE)
	mkdir -p $(METAL_SOURCE)/MacOS $(METAL_SOURCE)/XPCServices
	cp -Rc $(METAL_COMPILER) $(METAL_SOURCE)/XPCServices/org.finch.test.metalcompiler.xpc
	plutil -replace CFBundleIdentifier -string org.finch.test.metalcompiler $(METAL_SOURCE)/XPCServices/org.finch.test.metalcompiler.xpc/Contents/Info.plist
	cp apps/FinchXPCTest/Info.plist $(METAL_SOURCE)/Info.plist
	plutil -replace CFBundleExecutable -string finch-metal-source-test $(METAL_SOURCE)/Info.plist
	plutil -replace CFBundleIdentifier -string org.finch.test.metalsource $(METAL_SOURCE)/Info.plist
	cp $< $@
	codesign -f -s - $(METAL_SOURCE)/XPCServices/org.finch.test.metalcompiler.xpc
	codesign -f -s - $(METAL_SOURCE)/..

all: $(OUT)/finch-metal-render-test
$(OUT)/finch-metal-render-test: metal-render-test.m metal-device.h $(OUT)/metal-render-test.metallib metal-render-test.metal
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -sectcreate __DATA __source metal-render-test.metal -sectcreate __DATA __metallib $(OUT)/metal-render-test.metallib -framework Metal -framework Foundation

$(OUT)/metal-compressed-test.metallib: metal-compressed-test.metal
	@mkdir -p $(OUT)
	xcrun -sdk macosx metal -o $@ $<
all: $(OUT)/finch-metal-compressed-test
$(OUT)/finch-metal-compressed-test: metal-compressed-test.m metal-device.h $(OUT)/metal-compressed-test.metallib
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -sectcreate __DATA __metallib $(OUT)/metal-compressed-test.metallib -framework Metal -framework Foundation

all: $(OUT)/finch-metal-layer-test
$(OUT)/finch-metal-layer-test: metal-layer-test.m metal-device.h
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework MetalKit -framework Metal -framework QuartzCore \
		-framework AppKit -framework ImageIO -framework CoreGraphics -framework IOSurface -framework Foundation

# MetalKit: view state and resource errors when no Metal device is available.
all: $(OUT)/finch-metalkit-test
$(OUT)/finch-metalkit-test: metalkit-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-nonnull -Wno-deprecated-declarations -o $@ $< -framework MetalKit -framework Metal -framework AppKit -framework Foundation

# IOSurface: layouts, locks, attachments, use counts, lookups (diff host and VM runs).
$(OUT)/finch-iosurface-test: iosurface-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -Wno-four-char-constants -o $@ $< -framework IOSurface -framework Foundation

# GSS: the GSS-API without Kerberos tickets (diff host and VM runs).
$(OUT)/finch-gss-test: gss-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework GSS

# CFURL resource properties, bookmarks and enumerators (diff host and VM runs).
$(OUT)/finch-cfurl-test: cfurl-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework CoreFoundation

# Pasteboards: NSPasteboard and the Pasteboard Manager on a pasteboard of the test's own
# (diff host and VM runs); with "cross", two processes sharing one (Finch's VM).
$(OUT)/finch-pasteboard-test: pasteboard-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework ApplicationServices

# CoreMedia: times, ranges, mappings, block buffers (diff host and VM runs).
$(OUT)/finch-coremedia-test: coremedia-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework CoreMedia -framework CoreVideo -framework CoreFoundation

# CoreVideo: pixel buffer layouts, attachments, pools, pixel formats (diff host and VM runs).
all: $(OUT)/finch-hitoolbox-test
$(OUT)/finch-hitoolbox-test: hitoolbox-test.c
	$(CC) $(CFLAGS) -Wno-unused-parameter -Wno-missing-field-initializers -Wno-deprecated-declarations -framework Carbon -o $@ $<

all: $(OUT)/finch-carbon-events-test
$(OUT)/finch-carbon-events-test: carbon-events-test.c
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -framework Carbon -o $@ $<

all: $(OUT)/finch-hishape-test
$(OUT)/finch-hishape-test: hishape-test.c
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -framework ApplicationServices -o $@ $<

all: $(OUT)/finch-carbon-theme-test
$(OUT)/finch-carbon-theme-test: carbon-theme-test.m
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -Wno-missing-field-initializers -Wno-unused-parameter -fobjc-arc -framework Carbon -framework AppKit -o $@ $<

all: $(OUT)/finch-daemon-test
$(OUT)/finch-daemon-test: daemon-test.c
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -framework ApplicationServices -framework CoreServices -o $@ $<

# Apple events: flattening, suspending, and between two processes (diff Apple's and Finch's).
all: $(OUT)/finch-appleevents-test
$(OUT)/finch-appleevents-test: appleevents-test.c
	$(CC) $(CFLAGS) -Wno-unused-parameter -Wno-deprecated-declarations -Wno-four-char-constants -framework Carbon -o $@ $<

# Descriptors and events from formats and streams (diff Apple's and Finch's).
all: $(OUT)/finch-appleevents-build-test
$(OUT)/finch-appleevents-build-test: appleevents-build-test.c
	$(CC) $(CFLAGS) -Wno-unused-parameter -Wno-deprecated-declarations -Wno-four-char-constants -framework CoreServices -o $@ $<

# The Speech Synthesis Manager without a voice or a sound (diff Apple's and Finch's).
all: $(OUT)/finch-speech-synthesis-test
$(OUT)/finch-speech-synthesis-test: speech-synthesis-test.c
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -framework ApplicationServices -o $@ $<

# MDQuery, MDSchema and MDLabel without an index (diff Apple's and Finch's).
all: $(OUT)/finch-metadata-query-test
$(OUT)/finch-metadata-query-test: metadata-query-test.m
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -Wno-unused-parameter -Wno-nullability -Wno-nonnull -framework Foundation -framework CoreServices -o $@ $<

# What goes to the Trash (Finch only: file-trash-finch-test.expected).
all: $(OUT)/finch-file-trash-finch-test
$(OUT)/finch-file-trash-finch-test: file-trash-finch-test.c
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -framework CoreServices -o $@ $<

# What MDQuery finds, updates and labels (Finch only: metadata-query-finch-test.expected).
all: $(OUT)/finch-metadata-query-finch-test
$(OUT)/finch-metadata-query-finch-test: metadata-query-finch-test.m
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -Wno-unused-parameter -Wno-nullability -Wno-nonnull -framework Foundation -framework CoreServices -o $@ $<

# -enumeratorAtURL:'s options (diff Apple's and Finch's).
all: $(OUT)/finch-directory-enumerator-test
$(OUT)/finch-directory-enumerator-test: directory-enumerator-test.m
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -Wno-unused-parameter -Wno-nullability -Wno-nonnull -framework Foundation -o $@ $<

# The Thread Manager's cooperative threads (diff Apple's and Finch's).
all: $(OUT)/finch-thread-manager-test
$(OUT)/finch-thread-manager-test: thread-manager-test.c
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -o $@ $< -framework CoreServices

# CarbonCore's smaller headers: decimals, debugging, queues, locales' names, resource chains (diff Apple's and Finch's).
all: $(OUT)/finch-carboncore-small-test
$(OUT)/finch-carboncore-small-test: carboncore-small-test.m
	$(CC) $(CFLAGS) -fpascal-strings -Wno-deprecated-declarations -Wno-four-char-constants -Wno-multichar -framework Foundation -framework CoreServices -o $@ $<

# IconRefs and icon families (diff Apple's and Finch's; the second is Finch's alone, .expected).
all: $(OUT)/finch-iconref-test
$(OUT)/finch-iconref-test: iconref-test.m
	$(CC) $(CFLAGS) -fpascal-strings -Wno-deprecated-declarations -Wno-sign-compare -framework AppKit -framework Carbon -o $@ $<

all: $(OUT)/finch-iconref-finch-test
$(OUT)/finch-iconref-finch-test: iconref-finch-test.m
	$(CC) $(CFLAGS) -fpascal-strings -Wno-deprecated-declarations -Wno-sign-compare -framework AppKit -framework Carbon -o $@ $<

# The Component Manager and Core Endian (diff Apple's and Finch's).
all: $(OUT)/finch-components-test
$(OUT)/finch-components-test: components-test.c
	$(CC) $(CFLAGS) -Wno-unused-parameter -fpascal-strings -Wno-multichar -Wno-four-char-constants -Wno-deprecated-declarations -framework Carbon -o $@ $<

# Internet Config and Translation Services (diff Apple's and Finch's; the preferences are Finch's alone, .expected).
all: $(OUT)/finch-internet-config-test $(OUT)/finch-internet-config-finch-test $(OUT)/finch-translation-test
$(OUT)/finch-internet-config-test: internet-config-test.c
	$(CC) $(CFLAGS) -fpascal-strings -Wno-multichar -Wno-four-char-constants -Wno-deprecated-declarations -framework Carbon -o $@ $<
$(OUT)/finch-internet-config-finch-test: internet-config-finch-test.m
	$(CC) $(CFLAGS) -fobjc-arc -fpascal-strings -Wno-multichar -Wno-four-char-constants -Wno-deprecated-declarations -framework Carbon -framework Foundation -o $@ $<
$(OUT)/finch-translation-test: translation-test.m
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -framework Carbon -framework Foundation -framework ImageIO -o $@ $<

# Web Services Core, with a server of its own on the loopback (diff Apple's and Finch's).
all: $(OUT)/finch-web-services-test
$(OUT)/finch-web-services-test: web-services-test.m
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -framework CoreServices -framework Foundation -o $@ $<

# SearchKit: documents, terms, indexes, queries, summaries (diff Apple's and Finch's).
all: $(OUT)/finch-searchkit-test
$(OUT)/finch-searchkit-test: searchkit-test.m
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -framework Foundation -framework CoreServices -o $@ $<

# FSCopyObjectSync and its family, FSFileOperation, FSReplaceObject, volumes, open forks (diff Apple's and Finch's).
all: $(OUT)/finch-file-operations-test
$(OUT)/finch-file-operations-test: file-operations-test.m
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -framework Foundation -framework CoreServices -o $@ $<

# Collation keys: how they compare, beside the texts themselves (diff Apple's and Finch's).
all: $(OUT)/finch-collation-keys-test
$(OUT)/finch-collation-keys-test: collation-keys-test.c
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -framework CoreServices -o $@ $<

# Apple events through finch-appleeventsd, and the ones Launch Services sends apps (Finch-only:
# appleevents-finch-test.expected; guest: tools/vm/test-appleevents.sh).
all: $(OUT)/finch-appleevents-finch-test
$(OUT)/finch-appleevents-finch-test: appleevents-finch-test.m
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -Wno-four-char-constants -framework AppKit -framework Carbon -o $@ $<

all: $(OUT)/finch-hid-test
$(OUT)/finch-hid-test: hid-test.c
	$(CC) $(CFLAGS) -fblocks -framework IOKit -framework CoreFoundation -o $@ $<

all: $(OUT)/finch-iokit-test
$(OUT)/finch-iokit-test: iokit-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -o $@ $< -framework IOKit -framework CoreFoundation

# CoreVideo: pixel buffer layouts, attachments, pools, pixel formats (diff host and VM runs).
$(OUT)/finch-corevideo-test: corevideo-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-unused-parameter -Wno-deprecated-declarations -Wno-four-char-constants -o $@ $< -framework CoreVideo -framework IOSurface -framework CoreGraphics -framework CoreFoundation -framework OpenGL

# CoreVideo's Metal textures (diff host and VM runs).
all: $(OUT)/finch-corevideo-metal-test
$(OUT)/finch-corevideo-metal-test: corevideo-metal-test.m metal-device.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-four-char-constants -o $@ $< -framework Metal -framework CoreVideo -framework IOSurface -framework Foundation -framework CoreFoundation

# AudioToolbox: AudioFormat's properties (diff host and VM runs).
$(OUT)/finch-audiotoolbox-test: audiotoolbox-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-unused-parameter -Wno-deprecated-declarations -Wno-four-char-constants -o $@ $< -framework AudioToolbox -framework CoreServices -framework CoreFoundation

# AudioUnit: the compatibility framework must re-export AudioToolbox's unit calls.
all: $(OUT)/finch-audiounit-framework-test
$(OUT)/finch-audiounit-framework-test: audiounit-framework-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AudioUnit

# CoreMIDI: virtual endpoints carry real packets in a process-local graph.
all: $(OUT)/finch-coremidi-test
$(OUT)/finch-coremidi-test: coremidi-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fblocks -Wno-unused-parameter -Wno-deprecated-declarations -Wno-nonnull -o $@ $< -framework CoreMIDI -framework CoreFoundation

# AudioConverter: compare samples, channel maps and callback reads with the host.
all: $(OUT)/finch-audiocodec-test
$(OUT)/finch-audiocodec-test: audiocodec-test.c audiocodec-mp3.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -o $@ $< -framework AudioToolbox -framework CoreFoundation

all: $(OUT)/finch-audiofile-ima-test
$(OUT)/finch-audiofile-ima-test: audiofile-ima-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -Wno-four-char-constants -o $@ $< -framework AudioToolbox -framework CoreFoundation

all: $(OUT)/finch-audiofile-layout-test $(OUT)/finch-audiofile-far-test $(OUT)/finch-audiofile-tags-test
$(OUT)/finch-audiofile-layout-test: audiofile-layout-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -Wno-four-char-constants -o $@ $< -framework AudioToolbox -framework CoreFoundation
$(OUT)/finch-audiofile-far-test: audiofile-layout-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -DFAR -Wno-unused-function -Wno-deprecated-declarations -Wno-four-char-constants -o $@ $< -framework AudioToolbox -framework CoreFoundation
$(OUT)/finch-audiofile-tags-test: audiofile-tags-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -Wno-four-char-constants -o $@ $< -framework AudioToolbox -framework CoreFoundation

all: $(OUT)/finch-coremedia-bridge-test
$(OUT)/finch-coremedia-bridge-test: coremedia-bridge-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $< -framework CoreMedia -framework CoreFoundation

all: $(OUT)/finch-avtimed-metadata-test
$(OUT)/finch-avtimed-metadata-test: avtimed-metadata-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework AVFoundation -framework CoreMedia -framework CoreGraphics -framework Foundation

all: $(OUT)/finch-avmetadata-files-test
$(OUT)/finch-avmetadata-files-test: avmetadata-files-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework AVFoundation -framework CoreMedia -framework CoreGraphics -framework Foundation

all: $(OUT)/finch-ogg-test
$(OUT)/finch-ogg-test: ogg-test.m ogg-samples.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -Wno-four-char-constants -o $@ $< -framework AVFoundation -framework AVFAudio -framework AudioToolbox -framework CoreMedia -framework Foundation

all: $(OUT)/finch-audio-decoder-component-test
$(OUT)/finch-audio-decoder-component-test: audio-decoder-component-test.m ogg-samples.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-nonnull -Wno-deprecated-declarations -Wno-four-char-constants -o $@ $< -framework AVFoundation -framework AVFAudio -framework AudioToolbox -framework CoreMedia -framework Foundation

all: $(OUT)/finch-avwriter-sound-test
$(OUT)/finch-avwriter-sound-test: avwriter-sound-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-four-char-constants -o $@ $< -framework AVFoundation -framework AudioToolbox -framework CoreMedia -framework Foundation

all: $(OUT)/finch-avaudio-renderer-he-test
$(OUT)/finch-avaudio-renderer-he-test: avaudio-renderer-he-test.m audiocodec-he.h audioserver.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-function -o $@ $< -framework AVFoundation -framework CoreAudio -framework CoreMedia -framework Foundation

all: $(OUT)/finch-avvideo-renderer-test
$(OUT)/finch-avvideo-renderer-test: avvideo-renderer-test.m audioserver.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-unused-function -Wno-deprecated-declarations -o $@ $< -framework AVFoundation -framework CoreAudio -framework CoreMedia -framework CoreVideo -framework Foundation -framework QuartzCore

all: $(OUT)/finch-avstreamparser-test
$(OUT)/finch-avstreamparser-test: avstreamparser-test.m ../AVFoundation/AVFBoxes.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -Wno-four-char-constants -o $@ $< -framework AVFoundation -framework CoreGraphics -framework CoreMedia -framework Foundation
all: $(OUT)/finch-avwriter-metadata-test
$(OUT)/finch-avwriter-metadata-test: avwriter-metadata-test.m
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-four-char-constants -o $@ $< -framework AVFoundation -framework AudioToolbox -framework CoreMedia -framework Foundation

all: $(OUT)/finch-avcaption-adaptor-test
$(OUT)/finch-avcaption-adaptor-test: avcaption-adaptor-test.m avcaption-scc-cases.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-four-char-constants -o $@ $< -framework AVFoundation -framework CoreGraphics -framework CoreMedia -framework Foundation

all: $(OUT)/finch-avtimed-text-test
$(OUT)/finch-avtimed-text-test: avtimed-text-test.m avcaption-scc-cases.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-four-char-constants -o $@ $< -framework AVFoundation -framework CoreGraphics -framework CoreMedia -framework Foundation

all: $(OUT)/finch-avfragment-test
$(OUT)/finch-avfragment-test: avfragment-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-four-char-constants -o $@ $< -framework AVFoundation -framework CoreMedia -framework Foundation -framework UniformTypeIdentifiers

all: $(OUT)/finch-avplayer-observers-test
$(OUT)/finch-avplayer-observers-test: avplayer-observers-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-arc-retain-cycles -Wno-deprecated-declarations -Wno-four-char-constants -o $@ $< -framework AVFoundation -framework CoreMedia -framework CoreVideo -framework Foundation -framework UniformTypeIdentifiers

all: $(OUT)/finch-avplayer-timeline-test
$(OUT)/finch-avplayer-timeline-test: avplayer-timeline-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-arc-retain-cycles -Wno-deprecated-declarations -Wno-four-char-constants -o $@ $< -framework AVFoundation -framework CoreMedia -framework CoreVideo -framework Foundation -framework UniformTypeIdentifiers

all: $(OUT)/finch-avplayer-metrics-test
$(OUT)/finch-avplayer-metrics-test: avplayer-metrics-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-arc-retain-cycles -Wno-deprecated-declarations -Wno-four-char-constants -o $@ $< -framework AVFoundation -framework CoreMedia -framework CoreVideo -framework Foundation -framework UniformTypeIdentifiers

all: $(OUT)/finch-videotoolbox-web-test
$(OUT)/finch-videotoolbox-web-test: videotoolbox-web-test.m webvideo.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-four-char-constants -Wno-unused-parameter -o $@ $< -framework AVFoundation -framework VideoToolbox -framework CoreVideo -framework CoreMedia -framework Foundation -framework UniformTypeIdentifiers

all: $(OUT)/finch-avsoundfile-test
$(OUT)/finch-avsoundfile-test: avsoundfile-test.m avsoundfile.h audiocodec-he.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-four-char-constants -o $@ $< -framework AVFoundation -framework AudioToolbox -framework CoreMedia -framework Foundation

all: $(OUT)/finch-audiocodec-he-test
$(OUT)/finch-audiocodec-he-test: audiocodec-he-test.c audiocodec-he.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -o $@ $< -framework AudioToolbox -framework CoreFoundation

$(OUT)/finch-audioconverter-test: audioconverter-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fblocks -Wno-deprecated-declarations -o $@ $< -framework AudioToolbox

# Test encrypted bytes without opening any keychain files.
all: $(OUT)/finch-keychain-crypto-test
$(OUT)/finch-keychain-crypto-test: keychain-crypto-test.c ../Security/SecKeychainCrypto.c ../Security/SecKeychainCrypto.h ../../build/obj/corecrypto-openssl/libcrypto.a
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -I../../build/obj/corecrypto-openssl/include -I../../build/src/openssl/include -o $@ keychain-crypto-test.c ../Security/SecKeychainCrypto.c ../../build/obj/corecrypto-openssl/libcrypto.a

# Keychain checks use only an explicit private temporary folder.
all: $(OUT)/finch-security-keychain-storage-test
$(OUT)/finch-security-keychain-storage-test: security-keychain-storage-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -o $@ $< -framework Security -framework Foundation

# Password, locking, and concurrent encrypted keychain writes in a private folder.
all: $(OUT)/finch-security-keychain-encryption-test
$(OUT)/finch-security-keychain-encryption-test: security-keychain-encryption-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -o $@ $< -framework Security -framework Foundation

# Shared keychain state across clients inside a Finch user session.
all: $(OUT)/finch-security-keychain-service-test
$(OUT)/finch-security-keychain-service-test: security-keychain-service-test.m ../Security/SecKeychainServiceProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -fblocks -DOS_OBJECT_USE_OBJC=0 -Wno-deprecated-declarations -o $@ $< -framework Security -framework Foundation

# The login keychain PAM unlocks, run by tools/vm/account-console-smoke.exp as the disposable
# UID 6000 user after a real console login.
all: $(OUT)/finch-security-keychain-login-test
$(OUT)/finch-security-keychain-login-test: security-keychain-login-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -o $@ $< -framework Security -framework Foundation

# Finch's HTTPS root store and caller-selected trust anchors.
$(OUT)/finch-security-roots-test: security-roots-test.c security-test-certs.inc
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -o $@ $< -framework Security -framework CoreFoundation

# Register and find a local service through Finch's running DNS-SD daemon.
all: $(OUT)/finch-mdnsd-test
$(OUT)/finch-mdnsd-test: mdnsd-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $<

# PCM files, format conversion and software audio units.
all: $(OUT)/finch-extaudiofile-test $(OUT)/finch-audiounit-test $(OUT)/finch-avaudio-buffer-test $(OUT)/finch-audioqueue-test
all: $(OUT)/finch-avaudio-file-test $(OUT)/finch-avaudio-converter-test $(OUT)/finch-avaudio-engine-test $(OUT)/finch-avaudio-environment-test $(OUT)/finch-avaudio-player-test $(OUT)/finch-avaudio-services-test $(OUT)/finch-avaudio-compressed-buffer-test
all: $(OUT)/finch-avexport-test
all: $(OUT)/finch-audiounit-effects-test $(OUT)/finch-avaudio-unit-test
all: $(OUT)/finch-itemprovider-test $(OUT)/finch-formatters2-test $(OUT)/finch-urlcache-test $(OUT)/finch-appkit-small3-test $(OUT)/finch-compositional-test $(OUT)/finch-filepromise-test $(OUT)/finch-appkit-swift2-test $(OUT)/finch-private-calls-test $(OUT)/finch-mobilegestalt-test $(OUT)/finch-utilities-test $(OUT)/finch-foundation-audit-test $(OUT)/finch-tree-test $(OUT)/finch-tree-controller-test $(OUT)/finch-controllers-coredata-test $(OUT)/finch-browser-bindings-test $(OUT)/finch-outline-tree-test $(OUT)/finch-persistent-document-test $(OUT)/finch-appkit-swift3-test $(OUT)/finch-appkit-small4-test $(OUT)/finch-xml-test $(OUT)/finch-document-more-test $(OUT)/finch-print-operation-test $(OUT)/finch-textview-more-test $(OUT)/finch-windowing-more-test $(OUT)/finch-appkit-drag-window-test $(OUT)/finch-appkit-drag-apps-test $(OUT)/finch-outline-bindings-test $(OUT)/finch-typeselect-test $(OUT)/finch-screencapturekit-test $(OUT)/finch-appkit-screencapture-test $(OUT)/finch-appkit-compat-test $(OUT)/finch-pdf-image-rep-test $(OUT)/finch-sounddesc-test $(OUT)/finch-avasset-test $(OUT)/finch-avreader-test $(OUT)/finch-avwriter-test $(OUT)/finch-avimage-test $(OUT)/finch-avplayer-test $(OUT)/finch-appkit-avplayer-test $(OUT)/finch-opengl-test $(OUT)/finch-opengl-core-test $(OUT)/finch-appkit-opengl-test $(OUT)/finch-appkit-typedstream-test $(OUT)/finch-system-images-test $(OUT)/finch-quartzfilters-test $(OUT)/finch-printcore-test $(OUT)/finch-symbols-test $(OUT)/finch-symbol-effects-test $(OUT)/finch-symbol-effects-swift-test $(OUT)/finch-appkit-symbol-effects-test $(OUT)/finch-appkit-symbol-motion-test $(OUT)/finch-appkit-symbol-effects-swift-test $(OUT)/finch-data-detection-test $(OUT)/finch-pasteboard-detection-test $(OUT)/finch-quartzcore-scene-test $(OUT)/finch-appkit-suggestions-test $(OUT)/finch-appkit-focus-test $(OUT)/finch-appkit-small5-test
all: $(OUT)/finch-configd-service-test $(OUT)/finch-diskarbitration-session-test
all: $(OUT)/finch-configd-daemon-test $(OUT)/finch-configd-dns-test $(OUT)/finch-mdnsd-resolvers-test $(OUT)/finch-dns-configuration-test
all: $(OUT)/finch-configd-contained-service
all: $(OUT)/finch-account-tools-test
all: $(OUT)/finch-account-login-test
all: $(OUT)/finch-authorization-test $(OUT)/finch-chpass-test $(OUT)/finch-app-sandbox-test
all: $(OUT)/finch-openpanel-test $(OUT)/finch-authorization-dialog-test $(OUT)/finch-settings-notify-test
# Guest-only, on the persistent VM: settings changes reach an ordinary process.
# Guest-only: Finch's CoreSymbolication on the running kernel (tools/vm/test-zprint.sh).
$(OUT)/finch-coresymbolication-test: coresymbolication-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fblocks -I../CoreSymbolication/include -o $@ $< -framework CoreFoundation -framework IOKit \
		-F../../build/root/System/Library/PrivateFrameworks -framework CoreSymbolication
$(OUT)/finch-settings-notify-test: settings-notify-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $< -framework SystemConfiguration -framework CoreFoundation
# Guest-only, on the persistent VM: authorization's password dialog (finch-securityagent).
$(OUT)/finch-authorization-dialog-test: authorization-dialog-test.m ../account-tools/account_tools.h ../../build/root/usr/lib/system/libfinchaccount.dylib ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -I../account-tools -o $@ $< -framework AppKit -framework Security \
	    -L../../build/root/usr/lib/system -lfinchaccount -Wl,-U,_FWSConnect -Wl,-U,_FWSPostEvent -Wl,-U,_FWSCopyWindowList
# Guest-only, on the persistent VM: a sandboxed app's panels through the panel service;
# the same program, signed for the sandbox, is the app.
$(OUT)/finch-openpanel-test: openpanel-test.m ../account-tools/account_tools.h app-sandbox-fixture/openpanel.entitlements ../../build/root/usr/lib/system/libfinchaccount.dylib ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -I../account-tools -o $@ $< -framework AppKit -L../../build/root/usr/lib/system -lfinchaccount \
	    -Wl,-U,_FWSConnect -Wl,-U,_FWSPostEvent -Wl,-U,_FWSCopyWindowList
	dir=$(OUT)/apps/OpenPanelTest.app/Contents; rm -rf $(OUT)/apps/OpenPanelTest.app; mkdir -p $$dir/MacOS; \
	    plutil -create xml1 $$dir/Info.plist; \
	    plutil -insert CFBundleIdentifier -string org.finch.test.openpanel $$dir/Info.plist; \
	    plutil -insert CFBundleExecutable -string OpenPanelTest $$dir/Info.plist; \
	    plutil -insert CFBundlePackageType -string APPL $$dir/Info.plist; \
	    cp $@ $$dir/MacOS/OpenPanelTest; \
	    codesign -f -s - -i org.finch.test.openpanel --entitlements app-sandbox-fixture/openpanel.entitlements \
	        $(OUT)/apps/OpenPanelTest.app
# Guest-only, on the persistent VM: the App Sandbox. The same program, signed with
# the sandbox entitlement, as two apps (app-sandbox-fixture/*.entitlements).
$(OUT)/finch-app-sandbox-test: app-sandbox-test.c ../account-tools/account_tools.h app-sandbox-fixture/plain.entitlements app-sandbox-fixture/net.entitlements ../../build/root/usr/lib/system/libfinchaccount.dylib
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -I../account-tools -o $@ $< -L../../build/root/usr/lib/system -lfinchaccount
	for app in SandboxTest:plain:org.finch.test.sandboxed SandboxNetTest:net:org.finch.test.sandboxed-net; do \
	    name=$${app%%:*}; rest=$${app#*:}; kind=$${rest%%:*}; id=$${rest#*:}; \
	    dir=$(OUT)/apps/$$name.app/Contents; rm -rf $(OUT)/apps/$$name.app; mkdir -p $$dir/MacOS; \
	    plutil -create xml1 $$dir/Info.plist; \
	    plutil -insert CFBundleIdentifier -string $$id $$dir/Info.plist; \
	    plutil -insert CFBundleExecutable -string $$name $$dir/Info.plist; \
	    plutil -insert CFBundlePackageType -string APPL $$dir/Info.plist; \
	    cp $@ $$dir/MacOS/$$name; \
	    codesign -f -s - -i $$id --entitlements app-sandbox-fixture/$$kind.entitlements $(OUT)/apps/$$name.app; \
	done
# Guest-only, on the persistent VM: chpass, chsh and chfn through OpenDirectory.
$(OUT)/finch-chpass-test: chpass-test.c ../account-tools/account_tools.h ../../build/root/usr/lib/system/libfinchaccount.dylib
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -I../account-tools -o $@ $< -L../../build/root/usr/lib/system -lfinchaccount
# Guest-only, on the persistent VM: Authorization Services through authd.
$(OUT)/finch-authorization-test: authorization-test.c ../account-tools/account_tools.h ../../build/root/usr/lib/system/libfinchaccount.dylib
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -I../account-tools -o $@ $< -L../../build/root/usr/lib/system -lfinchaccount -framework Security -framework CoreFoundation
all: $(OUT)/finch-configd-network-test
$(OUT)/finch-configd-network-test: configd-network-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fblocks -Wno-deprecated-declarations -o $@ $< -framework SystemConfiguration -framework CoreFoundation
$(OUT)/finch-account-tools-test: ../account-tools/tests/account_tools_test.c ../account-tools/account_tools.h ../../build/root/usr/lib/system/libfinchaccount.dylib
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $< -L../../build/root/usr/lib/system -lfinchaccount
$(OUT)/finch-account-login-test: account-login-test.c ../account-tools/account_tools.h ../../build/root/usr/lib/system/libfinchaccount.dylib
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -F$(shell xcrun --sdk macosx --show-sdk-path)/System/Library/Frameworks/OpenDirectory.framework/Frameworks -o $@ $< -L../../build/root/usr/lib/system -lfinchaccount -lpam -framework OpenDirectory -framework CoreFoundation
$(OUT)/finch-configd-contained-service: configd-contained-service.c ../oss/configd.daemon.c ../oss/configd.dns.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fblocks -Wno-unused-parameter -Wno-deprecated-declarations -I../../build/src/configd/dnsinfo -o $@ $< ../oss/configd.dns.c -framework CoreFoundation
$(OUT)/finch-configd-dns-test: configd-dns-test.c ../oss/configd.dns.c ../oss/configd.dns.h
	@mkdir -p $(OUT)/configd-dns-test.include/SystemConfiguration
	@: > $(OUT)/configd-dns-test.include/SystemConfiguration/SCPrivate.h # (the reader wants it only for its log)
	$(CC) $(CFLAGS) -fblocks -Wno-deprecated-declarations -Wno-unused-function -Wno-sign-compare -Wno-pointer-arith -I../../build/src/configd/dnsinfo -I$(OUT)/configd-dns-test.include -o $@ $< -framework CoreFoundation
# mdnsd's own objects (tools/build-system.sh dnssd), without its main and its clients
MDNSD := ../../build/src/mDNSResponder
MDNSD_OBJECTS := $(filter-out %/PosixDaemon.c.o %/uds_daemon.c.o %/mDNSPosix.c.o %/dnssd_clientshim.c.o, $(wildcard ../../build/obj/mDNSResponder/mdnsd/objects/*.c.o))
$(OUT)/finch-mdnsd-resolvers-test: mdnsd-resolvers-test.c $(MDNSD)/mDNSPosix/mDNSPosix.c $(MDNSD_OBJECTS)
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -w -I$(MDNSD)/mDNSPosix -I$(MDNSD)/mDNSCore -I$(MDNSD)/mDNSShared -I$(MDNSD)/mDNSShared/utilities -I$(MDNSD)/DSO -idirafter ../../build/sdk/include \
	    -DPOSIX_BUILD -DHAVE_IPV6 -DHAVE_STRLCPY=1 -DTARGET_OS_MAC=1 -D__APPLE_USE_RFC_2292 -DMDNS_NO_STRICT=1 -DMDNS_DEBUGMSGS=0 -DFINCH=1 \
	    -DMDNS_UDS_SERVERPATH=\"/var/run/mDNSResponder\" -o $@ $< $(MDNSD_OBJECTS)
$(OUT)/finch-dns-configuration-test: dns-configuration-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -I../../build/src/configd/dnsinfo -o $@ $< -lresolv
$(OUT)/finch-configd-daemon-test: configd-daemon-test.c ../oss/configd.daemon.c ../oss/configd.dns.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fblocks -Wno-unused-parameter -Wno-deprecated-declarations -I../../build/src/configd/dnsinfo -o $@ $< ../oss/configd.dns.c -framework CoreFoundation
$(OUT)/finch-configd-service-test: configd-service-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fblocks -Wno-deprecated-declarations -o $@ $< -framework SystemConfiguration -framework CoreFoundation
$(OUT)/finch-diskarbitration-session-test: diskarbitration-session-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $< -framework DiskArbitration -framework CoreFoundation
$(OUT)/finch-avaudio-file-test: avaudio-file-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fno-objc-arc -fblocks -Wno-deprecated-declarations -Wno-unused-parameter -o $@ $< -framework AVFAudio -framework AudioToolbox -framework Foundation
all: $(OUT)/finch-avaudio-codec-test
$(OUT)/finch-avaudio-codec-test: avaudio-codec-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -fblocks -o $@ $< -framework AVFAudio -framework AudioToolbox -framework Foundation

$(OUT)/finch-avaudio-converter-test: avaudio-converter-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fno-objc-arc -fblocks -Wno-deprecated-declarations -Wno-unused-parameter -o $@ $< -framework AVFAudio -framework AudioToolbox -framework Foundation
$(OUT)/finch-avaudio-environment-test: avaudio-environment-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-unused-parameter -fobjc-arc -o $@ $< -framework AVFAudio -framework Foundation
$(OUT)/finch-avaudio-engine-test: avaudio-engine-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fno-objc-arc -fblocks -Wno-deprecated-declarations -Wno-unused-parameter -o $@ $< -framework AVFAudio -framework AudioToolbox -framework Foundation
$(OUT)/finch-appkit-swift2-test: appkit-swift2-test.swift
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -parse-as-library -O -Xfrontend -disable-autolink-library -Xfrontend swiftMetal -Xfrontend -disable-autolink-library -Xfrontend swiftSpatial -o $@ $<
	codesign -f -s - -i org.finch.test.appkit-swift2 $@
$(OUT)/finch-appkit-suggestions-test: appkit-suggestions-test.swift
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -swift-version 5 -O -Xfrontend -disable-autolink-library -Xfrontend swiftMetal -Xfrontend -disable-autolink-library -Xfrontend swiftSpatial -o $@ $<
	codesign -f -s - -i org.finch.test.appkit-suggestions $@
$(OUT)/finch-quartzcore-scene-test: quartzcore-scene-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -fblocks -Wno-unused-parameter -Wno-nonnull -Wno-unused-variable -o $@ $< -framework QuartzCore -framework Metal -framework CoreGraphics -framework Foundation
$(OUT)/finch-appkit-popup-menu-test: appkit-popup-menu-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -fblocks -Wno-unused-parameter -o $@ $< -framework AppKit

$(OUT)/finch-appkit-focus-test: appkit-focus-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -fblocks -Wno-unused-parameter -o $@ $< -framework AppKit
$(OUT)/finch-appkit-small5-test: appkit-small5-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -fblocks -Wno-nonnull -Wno-deprecated-declarations -Wno-unused-parameter -o $@ $< -framework AppKit -framework CloudKit
$(OUT)/finch-appkit-pointer-test: appkit-pointer-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -fblocks -Wno-nonnull -Wno-deprecated-declarations -Wno-unused-parameter -o $@ $< -framework AppKit
$(OUT)/finch-appkit-titlebar-test: appkit-titlebar-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -fblocks -Wno-nonnull -Wno-deprecated-declarations -Wno-unused-parameter -o $@ $< -framework AppKit
$(OUT)/finch-appkit-swift3-test: appkit-swift3-test.swift
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -parse-as-library -O -Xfrontend -disable-autolink-library -Xfrontend swiftMetal -Xfrontend -disable-autolink-library -Xfrontend swiftSpatial -o $@ $<
	codesign -f -s - -i org.finch.test.appkit-swift3 $@
$(OUT)/finch-appkit-drag-apps-test: appkit-drag-apps-test.m ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics
$(OUT)/finch-appkit-screencapture-test: appkit-screencapture-test.m ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework ScreenCaptureKit -framework CoreMedia -framework CoreVideo -framework UniformTypeIdentifiers ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics
$(OUT)/finch-appkit-screenrecord-test: appkit-screenrecord-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework ScreenCaptureKit -framework AVFoundation -framework QuartzCore -framework CoreMedia -framework CoreVideo -framework UniformTypeIdentifiers ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics
$(OUT)/finch-appkit-drag-window-test: appkit-drag-window-test.m
$(OUT)/finch-appkit-drag-window-test: appkit-drag-window-test.m ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics
$(OUT)/finch-windowing-more-test: windowing-more-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -o $@ $< -framework AppKit
$(OUT)/finch-textview-more-test: textview-more-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -o $@ $< -framework AppKit
$(OUT)/finch-print-operation-test: print-operation-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -o $@ $< -framework AppKit

$(OUT)/finch-document-more-test: document-more-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -o $@ $< -framework AppKit
$(OUT)/finch-xml-test: xml-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework Foundation
$(OUT)/finch-outline-bindings-test: outline-bindings-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit
$(OUT)/finch-typeselect-test: typeselect-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework AppKit
$(OUT)/finch-screencapturekit-test: screencapturekit-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework ScreenCaptureKit -framework CoreMedia -framework UniformTypeIdentifiers
$(OUT)/finch-appkit-compat-test: appkit-compat-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework AppKit
$(OUT)/finch-pdf-image-rep-test: pdf-image-rep-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit
$(OUT)/finch-appkit-typedstream-test: appkit-typedstream-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit
$(OUT)/finch-system-images-test: system-images-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework AppKit
$(OUT)/finch-quartzfilters-test: quartzfilters-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework Quartz
$(OUT)/finch-printcore-test: printcore-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework ApplicationServices -framework CoreFoundation
$(OUT)/finch-symbols-test: symbols-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework AppKit
$(OUT)/finch-symbol-effects-test: symbol-effects-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fno-objc-arc -Wno-unused-parameter -o $@ $< -framework Symbols -framework Foundation
$(OUT)/finch-symbol-effects-swift-test: symbol-effects-swift-test.swift
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -parse-as-library -O -o $@ $<
	codesign -f -s - -i org.finch.test.symbol-effects-swift $@
$(OUT)/finch-appkit-symbol-effects-test: appkit-symbol-effects-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework AppKit -framework Symbols
$(OUT)/finch-appkit-symbol-motion-test: appkit-symbol-motion-test.m ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework AppKit -framework Symbols -framework QuartzCore ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics
$(OUT)/finch-appkit-symbol-effects-swift-test: appkit-symbol-effects-swift-test.swift
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -parse-as-library -O -Xfrontend -disable-autolink-library -Xfrontend swiftMetal -Xfrontend -disable-autolink-library -Xfrontend swiftSpatial -o $@ $<
	codesign -f -s - -i org.finch.test.appkit-symbol-effects-swift $@
$(OUT)/finch-data-detection-test: data-detection-test.swift
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -parse-as-library -O -o $@ $<
	codesign -f -s - -i org.finch.test.data-detection $@
$(OUT)/finch-pasteboard-detection-test: pasteboard-detection-test.swift
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -parse-as-library -O -Xfrontend -disable-autolink-library -Xfrontend swiftMetal -Xfrontend -disable-autolink-library -Xfrontend swiftSpatial -o $@ $<
	codesign -f -s - -i org.finch.test.pasteboard-detection $@
$(OUT)/finch-sounddesc-test: sounddesc-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-four-char-constants -o $@ $< -framework CoreMedia -framework CoreFoundation
$(OUT)/finch-avasset-test: avasset-test.m avmovie.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -Wno-four-char-constants -Wno-multichar -o $@ $< -framework AVFoundation -framework CoreMedia -framework ImageIO -framework UniformTypeIdentifiers -framework AppKit
$(OUT)/finch-avcapture-test: avcapture-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -o $@ $< -framework AVFoundation -framework CoreMedia -framework CoreVideo
all: $(OUT)/finch-coreaudio-server-test
# Finch's audio server and the HAL over it, with a server of the test's own.
$(OUT)/finch-coreaudio-server-test: coreaudio-server-test.m audioserver.h ../coreaudiod/FinchAudioProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework Foundation -framework CoreAudio

all: $(OUT)/finch-audio-playback-test
# What the layers above the HAL play, as the audio server got it.
$(OUT)/finch-audio-playback-test: audio-playback-test.m audioserver.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework Foundation -framework AppKit -framework CoreAudio -framework AudioToolbox -framework AVFoundation -framework AVFAudio -framework CoreMedia -framework ScreenCaptureKit

$(OUT)/finch-coreaudio-hal-test: coreaudio-hal-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -o $@ $< -framework CoreAudio -framework Foundation
$(OUT)/finch-avcomposition-test: avcomposition-test.m avmovie.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -Wno-four-char-constants -o $@ $< -framework AVFoundation -framework CoreMedia
$(OUT)/finch-avcompose-test: avcompose-test.m avclips.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -Wno-unused-function -o $@ $< -framework AVFoundation -framework CoreMedia -framework CoreVideo -framework CoreImage -framework CoreGraphics

$(OUT)/finch-avexport-media-test: avexport-media-test.m avclips.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -Wno-unused-function -o $@ $< -framework AVFoundation -framework CoreMedia -framework CoreVideo -framework CoreImage -framework CoreGraphics
$(OUT)/finch-avaudiomix-test: avaudiomix-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -o $@ $< -framework AVFoundation -framework CoreMedia
$(OUT)/finch-avmetadata-group-test: avmetadata-group-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -o $@ $< -framework AVFoundation -framework CoreMedia
$(OUT)/finch-avaudiomix-output-test: avaudiomix-output-test.m avmovie.h avframes.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -Wno-four-char-constants -o $@ $< -framework AVFoundation -framework CoreMedia -framework AudioToolbox
$(OUT)/finch-avvideocomposition-test: avvideocomposition-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -o $@ $< -framework AVFoundation -framework CoreMedia -framework CoreGraphics
$(OUT)/finch-avmedia-selection-test: avmedia-selection-test.m avmovie.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -Wno-four-char-constants -o $@ $< -framework AVFoundation -framework CoreMedia
$(OUT)/finch-avwriter-media-test: avwriter-media-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -o $@ $< -framework AVFoundation -framework CoreMedia

$(OUT)/finch-avmutable-movie-test: avmutable-movie-test.m avmovie.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -Wno-availability -Wno-four-char-constants -o $@ $< -framework AVFoundation -framework CoreMedia -framework CoreGraphics

$(OUT)/finch-avmovie-test: avmovie-test.m avmovie.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -Wno-availability -Wno-four-char-constants -o $@ $< -framework AVFoundation -framework CoreMedia

$(OUT)/finch-avrender-sync-test: avrender-sync-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -o $@ $< -framework AVFoundation -framework CoreMedia

$(OUT)/finch-avasset-compat-test: avasset-compat-test.m avmovie.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -Wno-four-char-constants -o $@ $< -framework AVFoundation -framework CoreMedia

$(OUT)/finch-avvariant-test: avvariant-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -Wno-availability -o $@ $< -framework AVFoundation -framework CoreMedia
$(OUT)/finch-avmusic-event-test: avmusic-event-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -Wno-availability -o $@ $< -framework AVFAudio
$(OUT)/finch-avaudio-recorder-test: avaudio-recorder-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -Wno-availability -o $@ $< -framework AVFAudio
$(OUT)/finch-avaudio-sequencer-test: avaudio-sequencer-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -Wno-availability -o $@ $< -framework AVFAudio -framework AudioToolbox
$(OUT)/finch-avaudio-midi-player-test: avaudio-midi-player-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -Wno-availability -o $@ $< -framework AVFAudio -framework AudioToolbox
$(OUT)/finch-avcaption-test: avcaption-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -Wno-availability -o $@ $< -framework AVFoundation -framework CoreMedia -framework CoreGraphics
$(OUT)/finch-avcaption-group-test: avcaption-group-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -Wno-availability -o $@ $< -framework AVFoundation -framework CoreMedia
$(OUT)/finch-avcaption-conformer-test: avcaption-conformer-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -Wno-availability -o $@ $< -framework AVFoundation -framework CoreMedia
$(OUT)/finch-avcaption-validator-test: avcaption-validator-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -Wno-availability -o $@ $< -framework AVFoundation -framework CoreMedia
$(OUT)/finch-avcaption-renderer-test: avcaption-renderer-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -Wno-availability -o $@ $< -framework AVFoundation -framework CoreMedia -framework CoreGraphics -framework CoreText
$(OUT)/finch-avsample-cursor-test: avsample-cursor-test.m avmovie.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -Wno-availability -Wno-four-char-constants -o $@ $< -framework AVFoundation -framework CoreMedia
$(OUT)/finch-avsample-buffer-generator-test: avsample-buffer-generator-test.m avmovie.h avframes.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -Wno-availability -Wno-four-char-constants -Wno-multichar -o $@ $< -framework AVFoundation -framework CoreMedia -framework CoreVideo -framework ImageIO -framework UniformTypeIdentifiers -framework AppKit
$(OUT)/finch-avsample-buffer-layer-test: avsample-buffer-layer-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -Wno-availability -o $@ $< -framework AVFoundation -framework CoreMedia -framework CoreVideo -framework QuartzCore
$(OUT)/finch-avsample-reference-test: avsample-reference-test.m avmovie.h avframes.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -Wno-availability -Wno-four-char-constants -Wno-multichar -o $@ $< -framework AVFoundation -framework CoreMedia -framework ImageIO -framework UniformTypeIdentifiers -framework AppKit
$(OUT)/finch-avvideo-composition-reader-test: avvideo-composition-reader-test.m avmovie.h avframes.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -Wno-availability -Wno-four-char-constants -Wno-multichar -o $@ $< -framework AVFoundation -framework CoreMedia -framework CoreVideo -framework ImageIO -framework UniformTypeIdentifiers -framework AppKit
$(OUT)/finch-avtext-style-test: avtext-style-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -Wno-availability -o $@ $< -framework AVFoundation -framework CoreMedia
$(OUT)/finch-avdownload-values-test: avdownload-values-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -Wno-availability -o $@ $< -framework AVFoundation -framework CoreMedia
$(OUT)/finch-avtimeformatter-test: avtimeformatter-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -Wno-availability -o $@ $< -framework AVFoundation -framework CoreMedia
$(OUT)/finch-avmedia-data-collector-test: avmedia-data-collector-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -Wno-availability -o $@ $< -framework AVFoundation -framework CoreMedia
$(OUT)/finch-avcontent-auth-test: avcontent-auth-test.m avmovie.h avframes.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -Wno-availability -Wno-four-char-constants -o $@ $< -framework AVFoundation -framework CoreMedia
$(OUT)/finch-avaudio-renderer-test: avaudio-renderer-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -Wno-availability -o $@ $< -framework AVFoundation -framework CoreMedia
$(OUT)/finch-avexport-test: avexport-test.m avmovie.h avframes.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -Wno-four-char-constants -Wno-multichar -o $@ $< -framework AVFoundation -framework CoreMedia
$(OUT)/avfoundation-overlay-fixture.o: avfoundation-overlay-fixture.m avmovie.h avframes.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -Wno-four-char-constants -Wno-multichar -c -o $@ $<
$(OUT)/finch-avfoundation-overlay-test: avfoundation-overlay-test.swift avfoundation-overlay-test.h $(OUT)/avfoundation-overlay-fixture.o
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -parse-as-library -O -import-objc-header avfoundation-overlay-test.h -o $@ $< $(OUT)/avfoundation-overlay-fixture.o -framework AVFoundation -framework CoreMedia -framework CoreGraphics -framework ImageIO
	codesign -f -s - -i org.finch.test.avfoundation-overlay $@
$(OUT)/finch-avfoundation-async-test: avfoundation-async-test.swift avfoundation-overlay-test.h $(OUT)/avfoundation-overlay-fixture.o
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -parse-as-library -O -import-objc-header avfoundation-overlay-test.h -o $@ $< $(OUT)/avfoundation-overlay-fixture.o -framework AVFoundation -framework CoreMedia -framework CoreVideo -framework CoreGraphics -framework ImageIO
	codesign -f -s - -i org.finch.test.avfoundation-async $@
$(OUT)/finch-avmedia-modes-test: avmedia-modes-test.m avfoundation-overlay-test.h $(OUT)/avfoundation-overlay-fixture.o
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -o $@ $< $(OUT)/avfoundation-overlay-fixture.o -framework AVFoundation -framework CoreMedia -framework CoreVideo -framework CoreGraphics -framework ImageIO -framework Foundation

all: $(OUT)/finch-avplayer-video-output-test
$(OUT)/finch-avplayer-video-output-test: avplayer-video-output-test.m avfoundation-overlay-test.h $(OUT)/avfoundation-overlay-fixture.o
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-nonnull -Wno-deprecated-declarations -o $@ $< $(OUT)/avfoundation-overlay-fixture.o -framework AVFoundation -framework CoreMedia -framework CoreVideo -framework CoreGraphics -framework ImageIO -framework Foundation

$(OUT)/finch-avcomposition-overlay-test: avcomposition-overlay-test.swift avfoundation-overlay-test.h $(OUT)/avfoundation-overlay-fixture.o
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -parse-as-library -O -import-objc-header avfoundation-overlay-test.h -o $@ $< $(OUT)/avfoundation-overlay-fixture.o -framework AVFoundation -framework CoreMedia -framework CoreVideo -framework CoreGraphics -framework ImageIO
	codesign -f -s - -i org.finch.test.avcomposition-overlay $@
$(OUT)/finch-avmedia-modes-test: avmedia-modes-test.m avfoundation-overlay-test.h $(OUT)/avfoundation-overlay-fixture.o
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -o $@ $< $(OUT)/avfoundation-overlay-fixture.o -framework AVFoundation -framework CoreMedia -framework CoreVideo -framework CoreGraphics -framework ImageIO -framework Foundation

all: $(OUT)/finch-avanimationtool-test
$(OUT)/finch-avanimationtool-test: avanimationtool-test.m avfoundation-overlay-test.h $(OUT)/avfoundation-overlay-fixture.o
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< $(OUT)/avfoundation-overlay-fixture.o -framework AVFoundation -framework CoreMedia -framework CoreVideo -framework CoreGraphics -framework ImageIO -framework QuartzCore -framework Foundation
$(OUT)/finch-avreader-test: avreader-test.m avmovie.h avframes.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -Wno-four-char-constants -Wno-multichar -o $@ $< -framework AVFoundation -framework CoreMedia -framework CoreVideo
$(OUT)/finch-avwriter-test: avwriter-test.m avmovie.h avframes.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -Wno-four-char-constants -Wno-multichar -o $@ $< -framework AVFoundation -framework CoreMedia -framework CoreVideo
$(OUT)/finch-avimage-test: avimage-test.m avmovie.h avframes.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -Wno-four-char-constants -Wno-multichar -o $@ $< -framework AVFoundation -framework CoreMedia -framework CoreVideo -framework CoreGraphics
all: $(OUT)/finch-avloading-test
$(OUT)/finch-avloading-test: avloading-test.m avmovie.h avframes.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -Wno-four-char-constants -Wno-multichar -o $@ $< -framework AVFoundation -framework CoreMedia -framework MediaToolbox
$(OUT)/finch-avplayer-test: avplayer-test.m avmovie.h avframes.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -Wno-four-char-constants -Wno-multichar -o $@ $< -framework AVFoundation -framework CoreMedia -framework CoreVideo -framework QuartzCore -framework AppKit
$(OUT)/finch-appkit-avplayer-test: appkit-avplayer-test.m avmovie.h avframes.h ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -Wno-four-char-constants -Wno-multichar -o $@ $< -framework AppKit -framework AVFoundation -framework CoreMedia ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics
$(OUT)/finch-opengl-test: opengl-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -o $@ $< -framework OpenGL
$(OUT)/finch-opengl-core-test: opengl-core-test.c jit.entitlements
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -o $@ $< -framework OpenGL
	codesign -f -s - --entitlements jit.entitlements $@
$(OUT)/finch-appkit-opengl-test: appkit-opengl-test.m
$(OUT)/finch-appkit-opengl-test: appkit-opengl-test.m ../WindowServer/FinchWSProtocol.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework OpenGL -framework ImageIO ../../build/root/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics
$(OUT)/finch-tree-controller-test: tree-controller-test.m controller-support.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -fblocks -Wno-nonnull -Wno-deprecated-declarations -o $@ $< -framework AppKit
$(OUT)/finch-controllers-coredata-test: controllers-coredata-test.m controller-support.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -fblocks -Wno-nonnull -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework CoreData
$(OUT)/finch-browser-bindings-test: browser-bindings-test.m controller-support.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -fblocks -Wno-nonnull -Wno-deprecated-declarations -o $@ $< -framework AppKit
$(OUT)/finch-outline-tree-test: outline-tree-test.m controller-support.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -fblocks -Wno-nonnull -Wno-deprecated-declarations -o $@ $< -framework AppKit
$(OUT)/finch-persistent-document-test: persistent-document-test.m controller-support.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -fblocks -Wno-nonnull -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework CoreData
$(OUT)/finch-appkit-small4-test: appkit-small4-test.m controller-support.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -fblocks -Wno-nonnull -Wno-deprecated-declarations -Wno-unused-parameter -o $@ $< -framework AppKit -framework CoreImage
$(OUT)/finch-tree-test: tree-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework AppKit
$(OUT)/finch-foundation-audit-test: foundation-audit-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-format-security -Wno-unused-parameter -Wno-format -o $@ $< -framework Foundation
$(OUT)/finch-utilities-test: utilities-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework QuartzCore -framework Security -framework SecurityFoundation -lDiagnosticMessagesClient
$(OUT)/finch-mobilegestalt-test: mobilegestalt-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -o $@ $< -framework CoreFoundation -lMobileGestalt
$(OUT)/finch-private-calls-test: private-calls-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework Foundation -framework QuartzCore -framework CoreGraphics
$(OUT)/finch-filepromise-test: filepromise-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework AppKit
$(OUT)/finch-compositional-test: compositional-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework AppKit
$(OUT)/finch-appkit-small3-test: appkit-small3-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -Wno-unused-parameter -o $@ $< -framework AppKit
$(OUT)/finch-urlcache-test: urlcache-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework Foundation
all: $(OUT)/finch-shared-objects-test
$(OUT)/finch-shared-objects-test: shared-objects-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework AppKit -framework CoreText -framework CoreGraphics -framework Foundation
all: $(OUT)/finch-defaults-threads-test
$(OUT)/finch-defaults-threads-test: defaults-threads-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework Foundation
all: $(OUT)/finch-cookie-text-test
$(OUT)/finch-cookie-text-test: cookie-text-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework Foundation
$(OUT)/finch-formatters2-test: formatters2-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework Foundation
$(OUT)/finch-itemprovider-test: itemprovider-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -fblocks -o $@ $< -framework Foundation -framework UniformTypeIdentifiers
$(OUT)/finch-avaudio-unit-test: avaudio-unit-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -fblocks -Wno-deprecated-declarations -Wno-unused-parameter -o $@ $< -framework AVFAudio -framework AudioToolbox -framework Foundation
$(OUT)/finch-avaudio-player-test: avaudio-player-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fno-objc-arc -fblocks -Wno-deprecated-declarations -Wno-unused-parameter -o $@ $< -framework AVFAudio -framework AudioToolbox -framework Foundation
$(OUT)/finch-avaudio-services-test: avaudio-services-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fno-objc-arc -fblocks -Wno-deprecated-declarations -Wno-unused-parameter -o $@ $< -framework AVFAudio -framework Foundation
$(OUT)/finch-avaudio-buffer-test: avaudio-buffer-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fno-objc-arc -fblocks -Wno-deprecated-declarations -o $@ $< -framework AVFAudio -framework AudioToolbox -framework Foundation -framework CoreMedia
$(OUT)/finch-avaudio-compressed-buffer-test: avaudio-compressed-buffer-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fno-objc-arc -Wno-deprecated-declarations -o $@ $< -framework AVFAudio -framework AudioToolbox -framework Foundation
$(OUT)/finch-audioqueue-test: audioqueue-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -o $@ $< -framework AudioToolbox -framework CoreFoundation
$(OUT)/finch-extaudiofile-test: extaudiofile-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -o $@ $< -framework AudioToolbox -framework CoreServices -framework CoreFoundation
$(OUT)/finch-audiounit-effects-test: audiounit-effects-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fblocks -Wno-deprecated-declarations -o $@ $< -framework AudioToolbox -framework CoreFoundation

$(OUT)/finch-audiounit-test: audiounit-test.c
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -o $@ $< -framework AudioToolbox -framework CoreFoundation

# Calculate (Calculator's engine): compiled against Finch's interface (its header and
# swiftinterface, from userland/Calculate/build.sh), run against Apple's and Finch's.
all: $(OUT)/finch-calculate-test
$(OUT)/finch-calculate-test: calculate-test.swift ../Calculate/include/Calculate.h ../../build/obj/Calculate/Calculate.swiftinterface
	@mkdir -p $(OUT)/calculate-module/Calculate.framework/Headers $(OUT)/calculate-module/Calculate.framework/Modules/Calculate.swiftmodule
	cp ../Calculate/include/Calculate.h $(OUT)/calculate-module/Calculate.framework/Headers/
	printf 'framework module Calculate {\n  umbrella header "Calculate.h"\n  export *\n}\n' > $(OUT)/calculate-module/Calculate.framework/Modules/module.modulemap
	cp ../../build/obj/Calculate/Calculate.swiftinterface $(OUT)/calculate-module/Calculate.framework/Modules/Calculate.swiftmodule/arm64e-apple-macos.swiftinterface
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -O -F $(OUT)/calculate-module -o $@ $< \
	    -Xlinker -F../../build/root/System/Library/PrivateFrameworks -framework Calculate
	codesign -f -s - -i org.finch.test.calculate $@

# SwiftData and TipKit: run against Apple's frameworks and Finch's.
all: $(OUT)/finch-swiftdata-test $(OUT)/finch-tipkit-test
$(OUT)/finch-swiftdata-test: swiftdata-test.swift
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -O -o $@ $<
	codesign -f -s - -i org.finch.test.swiftdata $@
SWIFTDATA_TESTS = swiftdata-schema-test swiftdata-context-test swiftdata-store-test swiftdata-migration-test swiftdata-swiftui-test
all: $(SWIFTDATA_TESTS:%=$(OUT)/finch-%)
$(SWIFTDATA_TESTS:%=$(OUT)/finch-%): $(OUT)/finch-%: %.swift
	@mkdir -p $(OUT)/$*
	cp $< $(OUT)/$*/main.swift
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -O -o $@ $(OUT)/$*/main.swift
	codesign -f -s - -i org.finch.test.$* $@
$(OUT)/finch-tipkit-test: tipkit-test.swift
	@mkdir -p $(OUT)
	cp tipkit-test.swift $(OUT)/main.swift
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -O -o $@ $(OUT)/main.swift
	rm -f $(OUT)/main.swift
	codesign -f -s - -i org.finch.test.tipkit $@

# AppIntents declarations, parameters, queries, shortcuts and in-process execution.
all: $(OUT)/finch-appintents-test $(OUT)/finch-appintents-values-test $(OUT)/finch-appintents-local-test
$(OUT)/finch-appintents-values-test: appintents-values-test.swift
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -parse-as-library -O \
	    -Xfrontend -disable-autolink-library -Xfrontend swiftCoreLocation \
	    -o $@ $< -framework AppIntents -framework CoreSpotlight -framework CoreLocation
	codesign -f -s - -i org.finch.test.appintents.values $@
$(OUT)/finch-appintents-test: appintents-test.swift
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -parse-as-library -O \
	    -Xfrontend -disable-autolink-library -Xfrontend swiftCoreLocation \
	    -o $@ $< -framework AppIntents -framework CoreSpotlight
	codesign -f -s - -i org.finch.test.appintents $@
$(OUT)/finch-appintents-local-test: appintents-local-test.swift ../../build/obj/AppIntents/AppIntents.swiftmodule ../../build/obj/_AppIntents_AppKit/_AppIntents_AppKit.swiftmodule
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -parse-as-library -O \
	    -I ../../build/obj/AppIntents -I ../../build/obj/_AppIntents_AppKit \
	    -Xfrontend -disable-autolink-library -Xfrontend swiftCoreLocation \
	    -Xlinker -undefined -Xlinker dynamic_lookup \
	    -o $@ $< -framework AppKit -framework AppIntents -framework _AppIntents_AppKit
	codesign -f -s - -i org.finch.test.appintents.local $@

# SwiftUI's VideoPlayer (_AVKit_SwiftUI), with no player.
all: $(OUT)/finch-videoplayer-test
$(OUT)/finch-videoplayer-test: videoplayer-test.swift
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -parse-as-library -O -o $@ $< -framework AppKit -framework AVKit -framework SwiftUI
	codesign -f -s - -i org.finch.test.videoplayer $@

all: $(OUT)/finch-appintents-swiftui-test
$(OUT)/finch-appintents-swiftui-test: appintents-swiftui-test.swift
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -parse-as-library -O \
	    -I ../../build/obj/AppIntents -I ../../build/obj/_AppIntents_SwiftUI \
	    -I ../../build/obj/SwiftUI-pkg/build/arm64e-apple-macosx/release/Modules \
	    -module-cache-path ../../build/obj/SwiftUI-pkg/build/arm64e-apple-macosx/release/ModuleCache \
	    -Xcc -fmodule-map-file=../../build/obj/SwiftUI-pkg/build/arm64e-apple-macosx/release/COpenSwiftUI.build/module.modulemap \
	    -Xcc -I../../build/obj/SwiftUI-pkg/src/Sources/COpenSwiftUI \
	    -Xcc -fmodule-map-file=../../build/obj/SwiftUI-pkg/build/arm64e-apple-macosx/release/OpenObservationCxx.build/module.modulemap \
	    -Xcc -I../../build/obj/SwiftUI-pkg/build/checkouts/OpenObservation/Sources/OpenObservationCxx/include \
	    -Xcc -fmodule-map-file=../../build/obj/SwiftUI-pkg/build/checkouts/Compute/Sources/ComputeCxx/include/module.modulemap \
	    -Xcc -I../../build/obj/SwiftUI-pkg/build/checkouts/Compute/Sources/ComputeCxx/include \
	    -Xcc -fmodule-map-file=../../build/obj/SwiftUI-pkg/build/checkouts/OpenRenderBox/Sources/OpenRenderBoxCxx/include/module.modulemap \
	    -Xcc -I../../build/obj/SwiftUI-pkg/build/checkouts/OpenRenderBox/Sources/OpenRenderBoxCxx/include \
	    -Xcc -fmodule-map-file=../../build/obj/SwiftUI-pkg/build/checkouts/OpenRenderBox/Sources/OpenRenderBoxShimsCxx/include/OpenRenderBox/module.modulemap \
	    -Xcc -I../../build/obj/SwiftUI-pkg/build/checkouts/OpenRenderBox/Sources/OpenRenderBoxShimsCxx/include/OpenRenderBox \
	    -Xcc -fmodule-map-file=../../build/obj/SwiftUI-pkg/build/checkouts/Compute/Sources/Utilities/include/module.modulemap \
	    -Xcc -I../../build/obj/SwiftUI-pkg/build/checkouts/Compute/Sources/Utilities/include \
	    -Xcc -fmodule-map-file=../../build/obj/SwiftUI-pkg/build/checkouts/Compute/Sources/Platform/include/module.modulemap \
	    -Xcc -I../../build/obj/SwiftUI-pkg/build/checkouts/Compute/Sources/Platform/include \
	    -Xcc -fmodule-map-file=../../build/obj/SwiftUI-pkg/src/Sources/OpenSwiftUI_SPI/module.modulemap \
	    -Xcc -I../../build/obj/SwiftUI-pkg/src/Sources/OpenSwiftUI_SPI \
	    -Xcc -fmodule-map-file=../../build/obj/SwiftUI-pkg/build/checkouts/swift-numerics/Sources/_NumericsShims/include/module.modulemap \
	    -Xcc -I../../build/obj/SwiftUI-pkg/build/checkouts/swift-numerics/Sources/_NumericsShims/include \
	    -Xfrontend -disable-autolink-library -Xfrontend swiftCoreLocation \
	    -Xlinker -undefined -Xlinker dynamic_lookup \
	    -o $@ $< -framework AppKit -framework AppIntents -framework SwiftUI -framework _AppIntents_SwiftUI
	codesign -f -s - -i org.finch.test.appintents.swiftui $@

# SwiftUI against Apple's SDK: what views, styles and keyframes come to, drawn offscreen and
# compared with Apple's measured values (NAME-test --measure prints them) in the .pixels files.
SWIFTUI_TESTS = effects canvas styles keyframes values containers scrolling modifiers controls accessibility tables gestures pieces text coredata stress hosting forms list
all: $(SWIFTUI_TESTS:%=$(OUT)/finch-swiftui-%-test)
$(SWIFTUI_TESTS:%=$(OUT)/finch-swiftui-%-test): $(OUT)/finch-swiftui-%-test: swiftui-%-test.swift swiftui-test-support.swift
	@mkdir -p $(OUT)/swiftui-$*
	@cp $< $(OUT)/swiftui-$*/main.swift
	xcrun -sdk macosx swiftc -swift-version 5 -target arm64e-apple-macos26.0 -O -o $@ $(OUT)/swiftui-$*/main.swift \
	    swiftui-test-support.swift -framework AppKit -framework SwiftUI
	codesign -f -s - -i org.finch.test.swiftui.$* $@

# Swift Charts, likewise: values, layouts, pictures and selection.
CHARTS_TESTS = values layout marks selection animation accessibility
all: $(CHARTS_TESTS:%=$(OUT)/finch-charts-%-test)
$(CHARTS_TESTS:%=$(OUT)/finch-charts-%-test): $(OUT)/finch-charts-%-test: charts-%-test.swift swiftui-test-support.swift
	@mkdir -p $(OUT)/charts-$*
	@cp $< $(OUT)/charts-$*/main.swift
	xcrun -sdk macosx swiftc -swift-version 5 -target arm64e-apple-macos26.0 -O -o $@ $(OUT)/charts-$*/main.swift \
	    swiftui-test-support.swift -framework AppKit -framework SwiftUI -framework Charts
	codesign -f -s - -i org.finch.test.charts.$* $@

# SecurityInterface and AuthenticationServices request values, checked against Apple's.
all: $(OUT)/finch-auth-frameworks-test
$(OUT)/finch-auth-frameworks-test: auth-frameworks-test.swift
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -O -o $@ $< -framework AppKit -framework SecurityInterface -framework AuthenticationServices
	codesign -f -s - -i org.finch.test.auth-frameworks $@

# The Swift overlays (/usr/lib/swift/libswiftX.dylib), compared with Apple's.
OVERLAY_TESTS = $(OUT)/finch-coreaudio-overlay-test $(OUT)/finch-corevideo-overlay-test $(OUT)/finch-coremedia-overlay-test $(OUT)/finch-coremidi-overlay-test $(OUT)/finch-metal-overlay-test $(OUT)/finch-compression-overlay-test $(OUT)/finch-corelocation-overlay-test $(OUT)/finch-videotoolbox-overlay-test $(OUT)/finch-intents-overlay-test $(OUT)/finch-quicklookui-overlay-test $(OUT)/finch-cloudkit-overlay-test $(OUT)/finch-coreml-overlay-test
all: $(OVERLAY_TESTS)
$(OVERLAY_TESTS): $(OUT)/finch-%: %.swift
	@mkdir -p $(OUT)
	xcrun -sdk macosx swiftc -target arm64e-apple-macos26.0 -parse-as-library -O -o $@ $<
	codesign -f -s - -i org.finch.test.$(patsubst %-test,%,$*) $@

# NSURLConnection's delegate, from a server on this machine, and what WebKit asks of the loading classes.
all: $(OUT)/finch-urlconnection-test
$(OUT)/finch-urlconnection-test: urlconnection-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -o $@ $< -framework Foundation -framework CFNetwork
	codesign -f -s - $@ 2>/dev/null

# WebKit's WebView, off screen: a page's text, layout and picture against Apple's.
all: $(OUT)/finch-webview-test
$(OUT)/finch-webview-test: webview-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -o $@ $< -framework AppKit
	codesign -f -s - $@ 2>/dev/null

# What WebKit asks of AppKit under its scroll bars and editing.
all: $(OUT)/finch-scrollerimp-test
$(OUT)/finch-scrollerimp-test: scrollerimp-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -o $@ $< -framework AppKit
	codesign -f -s - $@ 2>/dev/null

# Calls WebKit makes of the smaller libraries, and XSLT.
all: $(OUT)/finch-webkit-calls-test
$(OUT)/finch-webkit-calls-test: webkit-calls-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-deprecated-declarations -o $@ $< -framework Foundation -framework Carbon -framework AudioToolbox -framework ImageIO -framework Network -framework QuartzCore -I$(SDKROOT)/usr/include/libxml2 -lxslt -lxml2
	codesign -f -s - $@ 2>/dev/null

# WKWebView, whose pages are in processes of their own
all: $(OUT)/finch-wkwebview-test $(OUT)/finch-wkwebview-window-test $(OUT)/finch-appkit-flipped-layer-test
$(OUT)/finch-appkit-flipped-layer-test: appkit-flipped-layer-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework AppKit -framework QuartzCore

# trustd, in the VM (tools/vm/test-trustd.sh)
all: $(OUT)/finch-trustd-test
$(OUT)/finch-trustd-test: trustd-test.c ../Security/SecTrustService.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -DOS_OBJECT_USE_OBJC=0 -o $@ $< -framework Security -framework CoreFoundation
	codesign -f -s - $@ 2>/dev/null



all: $(OUT)/finch-wkwebview-pages-test
$(OUT)/finch-wkwebview-pages-test: wkwebview-pages-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework AVFoundation -framework CoreMedia -framework CoreVideo -framework UniformTypeIdentifiers -framework AppKit -framework WebKit -lz
	codesign -f -s - $@ 2>/dev/null

all: $(OUT)/finch-trust-chains-test
$(OUT)/finch-trust-chains-test: trust-chains-test.c
	$(CC) $(CFLAGS) -Wno-deprecated-declarations -DOS_OBJECT_USE_OBJC=0 -o $@ $< -framework Security -framework CoreFoundation
$(OUT)/finch-wkwebview-window-test: wkwebview-window-test.m
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -Wno-deprecated-declarations -o $@ $< -framework AppKit -framework WebKit
	codesign -f -s - $@ 2>/dev/null

$(OUT)/finch-wkwebview-test: wkwebview-test.m http2-test-server.c ../Foundation/nghttp2.sh $(CRYPTO)/libssl.a
	@mkdir -p $(OUT)/wkwebview
	../Foundation/nghttp2.sh
	$(CC) $(CFLAGS) -Wno-unused-parameter -DNGHTTP2_STATICLIB -I../../build/obj/nghttp2/include -I$(CRYPTO)/include \
	    -I../../build/src/openssl/include -c http2-test-server.c -o $(OUT)/wkwebview/http2-test-server.o
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< $(OUT)/wkwebview/http2-test-server.o \
	    ../../build/obj/nghttp2/libnghttp2.a $(CRYPTO)/libssl.a $(CRYPTO)/libcrypto.a -framework AppKit -framework WebKit \
	    -framework AVFoundation -framework CoreMedia -framework CoreVideo
	codesign -f -s - $@ 2>/dev/null

# Core Image's barcode filters, module by module (diff host and VM runs).
all: $(OUT)/finch-coreimage-barcode-test
$(OUT)/finch-coreimage-barcode-test: coreimage-barcode-test.m coreimage-barcode-cases.inc coreimage-barcode-descriptors.inc
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -o $@ $< -framework CoreImage -framework CoreGraphics -framework Foundation

$(OUT)/metal-dynamic-test-lib.metallib: metal-dynamic-test-lib.metal
	@mkdir -p $(OUT)
	xcrun -sdk macosx metal -std=metal4.0 -mmacosx-version-min=26.0 -dynamiclib -install_name @loader_path/lib.metallib -o $@ $<
$(OUT)/metal-dynamic-test-use.metallib: metal-dynamic-test-use.metal $(OUT)/metal-dynamic-test-lib.metallib
	xcrun -sdk macosx metal -std=metal4.0 -mmacosx-version-min=26.0 -o $@ $^
all: $(OUT)/finch-metal-conversions-test
$(OUT)/finch-metal-conversions-test: metal-conversions-test.m metal-device.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework Metal -framework Foundation
all: $(OUT)/finch-metal-pointers-test
$(OUT)/finch-metal-pointers-test: metal-pointers-test.m metal-device.h
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -framework Metal -framework Foundation
all: $(OUT)/finch-metal-functions-test
$(OUT)/metal-functions-test.metallib: metal-functions-test.metal
	@mkdir -p $(OUT)
	xcrun -sdk macosx metal -std=metal3.2 -mmacosx-version-min=26.0 -o $@ $<
$(OUT)/finch-metal-functions-test: metal-functions-test.m metal-device.h metal-functions-test.metal $(OUT)/metal-functions-test.metallib
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -sectcreate __DATA source metal-functions-test.metal -sectcreate __DATA library $(OUT)/metal-functions-test.metallib -framework Metal -framework Foundation
all: $(OUT)/finch-metal-dynamic-test
$(OUT)/finch-metal-dynamic-test: metal-dynamic-test.m metal-device.h $(OUT)/metal-dynamic-test-lib.metallib $(OUT)/metal-dynamic-test-use.metallib
	$(CC) $(CFLAGS) -fobjc-arc -Wno-unused-parameter -o $@ $< -sectcreate __DATA lib $(OUT)/metal-dynamic-test-lib.metallib -sectcreate __DATA use $(OUT)/metal-dynamic-test-use.metallib -framework Metal -framework Foundation
