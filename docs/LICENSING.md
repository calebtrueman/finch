# Licensing & Provenance

This is not legal advice. Before Finch ships anything publicly, a real lawyer should
review this. The rules below exist to keep us out of trouble until then.

## Finch's own code

Original Finch code is dual-licensed **MIT OR Apache-2.0**, at the user's option (see
`LICENSE-MIT` and `LICENSE-APACHE`). Every source file carries
`SPDX-License-Identifier: MIT OR Apache-2.0`.

- **Why dual:** MIT keeps our code GPL-2.0-compatible, so Asahi Linux and other GPL
  projects can take our driver and hardware work. Apache-2.0 offers an explicit patent
  grant to those who want it. Rust and much of the Asahi ecosystem use the same
  arrangement.
- **Exception: changes to Apple's files.** Patches to XNU or other APSL-licensed files
  (`kernel/patches/`) stay APSL-2.0, as that license requires. New standalone files,
  such as Finch kexts, use MIT OR Apache-2.0.
- **Imported code** keeps its original license and headers.

Contributions are accepted under the same dual license (inbound = outbound).

## Sources

| Source | License | How we use it |
|---|---|---|
| XNU, most Darwin userland | APSL 2.0 | Build and modify. Modifications to APSL files stay APSL and must be published. |
| CF-Lite, libdispatch, swift-corelibs, Swift, LLVM/clang | Apache 2.0 / APSL | Build directly |
| WebKit-7624.1.16.11.4 (JavaScriptCore, WTF, bmalloc with libpas) | LGPL 2.1 (or 2.0) or later and BSD-2/3-Clause, by file; a few files are MIT, Apache 2.0 with LLVM's exception, Boost, CC0, Unicode or NCSA. The date code is offered under MPL 1.1, GPL 2 or LGPL 2.1 and used under the LGPL. No file is GPL-only | Built unpatched as `JavaScriptCore.framework`, a dynamic library that programs link and a user can replace, as the LGPL asks. `COPYING.LIB`, the vendored parts' licences and every notice in the sources built ship at `/usr/share/finch/licenses/WebKit/`; `userland/JavaScriptCore/build.sh` rebuilds it from the public tag. |
| WebKit-7624.1.16.11.4 (WebCore, WebKitLegacy, WebKit) | LGPL 2 or 2.1 or later and BSD-2/3-Clause, by file | Built as dynamic frameworks inside `WebKit.framework`, with the changes in `userland/WebKit/patches`; `userland/WebKit/build.sh` rebuilds them from the public tag. The licences and every notice in the sources built ship beside JavaScriptCore's. |
| WebKit-7624.1.16.11.4's ANGLE (`Source/ThirdParty/ANGLE`), for WebGL; tried, not yet built into the image | BSD-3-Clause, with parts that are BSD-2-Clause (Apple's files, xxHash), Chromium's BSD, MIT or Apache-2.0 (Khronos' headers) and Apache-2.0 (Roboto Mono's glyphs in `Overlay_font_autogen.cpp`). Two parsers and a header are Bison's output: GPL-3 with Bison's exception, under which a program that isn't a parser generator may have any terms. All 815 files that the 341 compiled ones read were checked; none is GPL-only | To be built as WebCore's `libANGLE-shared.dylib` from the public tag. `LICENSE` and every notice in the sources built have to ship beside WebKit's |
| libxslt-21.13 (libxslt 1.1.35, libexslt) | MIT | Built from the pinned source as `libxslt.1.dylib` and `libexslt.0.dylib`; its notice ships in the image. |
| cron-52 | Vixie, BSD and Apple notices as supplied | Built from the pinned source, with Finch patches recorded and the full source licence installed. |
| system_cmds-1042.100.6.0.1 at/atrun | BSD and Apple notices as supplied | Builds one-time jobs without the closed background-task service; source notices travel with the programs. |
| mDNSResponder-2881.100.56.0.1 | Apache 2.0 daemon; BSD-3 client | Builds the DNS-SD client and portable POSIX daemon; keeps source notices. |
| Mozilla CA roots, curl export 2026-09-25 | MPL 2.0 | Dated bundle checked by SHA-256; source record and licence installed beside Finch’s other notices. |
| Public Suffix List (publicsuffix/list, commit fb7b2f6c) | MPL-2.0 | Fetched at that commit and checked by SHA-256 by `userland/Foundation/publicsuffix.sh`; built into a table in Foundation (which domains a cookie can't be for). The list itself isn't in this repository |
| OpenSSL 3.5.9 | Apache 2.0 | Built and linked statically into Finch's libcorecrypto, Security.framework (a second build, with DTLS) and Foundation.framework (TLS for the URL loading system) |
| swift-crypto 5.0.1, with vendored BoringSSL revision `0226f30467f540a3f62ef48d453f93927da199b6` and XKCP revision `11297f5` | Apache 2.0 for Swift Crypto and BoringSSL; XKCP files keep their public-domain notices | Built into CryptoKit.framework with BoringSSL and XKCP linked privately. The upstream `LICENSE.txt`, `NOTICE.txt`, source revisions and collected notices for the built files install under `/usr/share/finch/licenses/swift-crypto/`. |
| cmark-gfm 0.29.0.gfm.13 | BSD-2-Clause; `COPYING` also keeps MIT notices for derived files | Built statically into Foundation for Markdown parsing. The exact tag is pinned in `userland/third-party-projects.txt`; `COPYING` ships at `/usr/share/finch/licenses/cmark-gfm/`. |
| nghttp2 v1.72.0, only its `lib` | MIT | Linked into Foundation, for HTTP/2, and Network, for relays, with hidden symbols. `COPYING` ships at `/usr/share/finch/licenses/nghttp2/`. |
| nghttp3 v1.20.0, only its `lib` and its submodule sfparse (commit `4b313cfd2e1b389ae632b36dcd50402307289af2`) | MIT | Linked into Foundation, for HTTP/3, and Network, for relays, with hidden symbols. Both `COPYING`s ship at `/usr/share/finch/licenses/nghttp3/`. |
| ngtcp2 v1.27.0, only its `lib` and `crypto` (`shared.c` and `ossl`) | MIT | Linked into Security with hidden symbols, for QUIC. `COPYING` ships at `/usr/share/finch/licenses/Security/ngtcp2-COPYING.txt`. |
| Box2D v2.3.0 (commit `8fd0fbbe42a6d45b6ae117537991bfbcae3e3e66`), only its library | zlib, in each file (MIT only from 2.4 on) | Linked into SpriteKit with hidden symbols, for the physics, with `userland/SpriteKit/patches/box2d.patch`. `License.txt` ships at `/usr/share/finch/licenses/Box2D/`, with a note that the source was changed, as zlib asks. |
| srdnoise23.c (stegu/perlin-noise, commit `e62e71df93068ff01a513a3b345ba28b66495e37`) | Public domain, by its author's word in the file ("was GPL licensed until February 2011") | Fetched at that commit and checked by SHA-256; linked into SpriteKit for noise and turbulence fields. |
| OpenBLAS v0.3.34, only its `lapack-netlib` (LAPACK 3.12.0 in C) | BSD-3-Clause | Built into Accelerate's libLAPACK with a small patch; `?laqz*` are translated from the same tree's Fortran at build time. LAPACK's `LICENSE` and OpenBLAS's ship at `/usr/share/finch/licenses/lapack/`. |
| coremltools 9.0, only `mlmodel/format` (the `.proto` files that describe Core ML models) | BSD-3-Clause | CoreML's reader of model files is generated from them at build time; nothing else of coremltools is built. The format's `LICENSE.txt` ships at `/usr/share/finch/licenses/coremltools/`. |
| OpenH264 v2.6.0 | BSD-2-Clause | Built statically into VideoToolbox for H.264 encoding and decoding, from a copy with Finch's patch (`userland/VideoToolbox/patches`). `LICENSE` ships at `/usr/share/finch/licenses/openh264/`. Cisco's separate patent grant applies to Cisco-built binaries, not Finch's source builds; the project owner's decision is recorded in `docs/design/MEDIA.md`. |
| libvpx v1.17.0 | BSD-3-Clause with the WebM patent grant | Built statically into VideoToolbox, with its arm64 assembly, for VP8 and VP9 decoding. `LICENSE` and `PATENTS` ship at `/usr/share/finch/licenses/libvpx/`. |
| dav1d 1.5.4 | BSD-2-Clause | Built statically, with its arm64 assembly, into VideoToolbox for AV1 decoding and into ImageIO for AVIF. `COPYING` ships at `/usr/share/finch/licenses/dav1d/`. |
| FLAC 1.5.0 (libFLAC only) | BSD-3-Clause (Xiph's); the GPL/LGPL programs beside it aren't built | Built statically into AudioToolbox with hidden symbols, for FLAC encoding and decoding. `COPYING.Xiph` ships at `/usr/share/finch/licenses/flac/`. |
| Opus v1.6.1 | BSD-3-Clause, with its authors' patent grants | Built statically into AudioToolbox, for Opus encoding and decoding. `COPYING` ships at `/usr/share/finch/licenses/opus/`. |
| libvorbis v1.3.7 | BSD-3-Clause | Built statically into AudioToolbox with hidden symbols, for Vorbis decoding (the parts of its encoder the decoder links with come along; nothing encodes). `COPYING` ships at `/usr/share/finch/licenses/libvorbis/`. |
| libogg v1.3.6, only its bit reader (`src/bitwise.c`) | BSD-3-Clause | Built into AudioToolbox, as libvorbis needs it; Finch reads Ogg pages itself. `COPYING` ships at `/usr/share/finch/licenses/libogg/`. |
| Apple Lossless (macosforge/alac, commit `c38887c5c5e64a4b31108733bd79ca9b2496d987`), only its `codec` | Apache 2.0 | Apple's open release of the codec, built statically into AudioToolbox. `LICENSE` ships at `/usr/share/finch/licenses/alac/`. |
| minimp3 (commit `43ca0d8b20ff6a03c69de11f355364fc290c0cb7`) | CC0-1.0 | Built into AudioToolbox, for decoding MPEG layers 1 to 3. `LICENSE` ships at `/usr/share/finch/licenses/minimp3/`. |
| vo-aacenc v0.1.3 | Apache 2.0 (its `NOTICE` says it grants no patent rights) | Built statically into AudioToolbox for AAC Low Complexity encoding; Finch's own AAC decoder uses its tables. Its licence and notice ship at `/usr/share/finch/licenses/vo-aacenc/`. The patent question is in `docs/design/MEDIA.md`. |
| libxaac v0.1.9 | Apache 2.0 | Three files of tables, built unchanged into AudioToolbox for Finch's own High-Efficiency AAC decoder; none of its code. Its licence and notice ship at `/usr/share/finch/licenses/libxaac/`. The patent question is in `docs/design/MEDIA.md`. |
| libhevc v1.8.8 (commit `65a2fb5573a848fee460540a3b025c88657cfb87`), only its `common` and `decoder` | Apache 2.0 | **Not built by default.** `FINCH_HEVC=1 userland/HEVC/build.sh` builds it, with a small patch, into `/usr/lib/finch/libfinch_hevc.dylib`, which ImageIO and VideoToolbox load when it is there. `LICENSE` and `NOTICE` ship at `/usr/share/finch/licenses/libhevc/` with it. See [HEVC](#hevc-is-off-by-default). |
| swift-foundation, swift-experimental-string-processing (`swift-6.3.1-RELEASE`), swift-collections 1.1.6 | Apache 2.0, with Swift's Runtime Library Exception where stated | Foundation's Swift value types and private collections; Swift's string and regex libraries. Source notices ship with the image. |
| Swift Darwin overlays (`swift-5.4-RELEASE`, `swift-5.2.5-RELEASE`) | Apache 2.0 with Runtime Library Exception | Historical open Foundation, CoreFoundation, IOKit, simd and Darwin sources, adapted for the current SDK; and as they are, CoreAudio's buffer lists, CoreMedia's times and Metal's first half and Intents' strings, and CloudKit's record values and names; Compression with two algorithms added. Imported files retain their notices. |
| swift-system 1.8.1 | Apache 2.0 with Runtime Library Exception | Built as `/usr/lib/swift/libswiftSystem.dylib` (Swift System: `FilePath`, `FileDescriptor`, `Errno`), with Finch's compatibility entry points (`userland/swift/overlays/System`). |
| objc4-951.7 and libdispatch-1542.100.32 Swift overlays | objc4 project APSL 2.0; Dispatch Swift sources Apache 2.0 with Runtime Library Exception | Built from their pinned source trees. The overlay build installs the project licences and the compiled files' copyright notices in `objc4-swift-overlay` and `libdispatch-swift-overlay`; the Dispatch folder also keeps Swift's licence and exception. |
| configd-1405.100.8 | APSL 2.0 | SystemConfiguration's key helpers and generated schema constants. The build collects the source notices. |
| DiskArbitration-535.100.31 | APSL 2.0 | Client framework and disk daemon from published source. Finch keeps its daemon changes as patches and installs the source licence. |
| LZFSE 1.0, LZ4 1.10.0 (lib), Brotli 1.1.0 | BSD-3 / BSD-2 / MIT | Built and linked statically into Finch's libcompression |
| MTGP (github.com/MersenneTwister-Lab/MTGP, commit `9cea3283dc67d9fc6cfc044b7ae38fe9ef32afb3`), only the first 16 entries of a parameter table | BSD-3-Clause | In `userland/MetalPerformanceShaders/MPSMatrix/MPSTwisters.h`, for `MPSMatrixRandomMTGP32`; the code is Finch's own. The licence ships at `/usr/share/finch/licenses/mtgp/`. |
| IOKitUser-100231.100.18.0.1, IOHIDFamily-2238.100.59 (headers and `IOHIDLib`) | APSL 2.0 | Built from published source. Finch's changes are patches (`userland/IOKit/patches`, `userland/IOKit/hidlib/patches`). |
| cups-522.3 (only `libcups`) | Apache 2.0 with CUPS's exceptions; one MD5 file under zlib's terms, Kerberos parts as-is with attribution | Built directly. `LICENSE` and `NOTICE` ship at `/usr/share/finch/licenses/cups/`. |
| XZ Utils 5.4.3 (liblzma), libxo, libsbuf | 0BSD / BSD | Build directly |
| libxml2 (Apple's libxml2-39.10) | MIT | Build directly (Foundation's NSXMLParser links it) |
| SQLite 3.54.0 amalgamation | Public domain | Built as `/usr/lib/libsqlite3.dylib` for CoreData. The exact download and SHA3-256 pin are in `userland/libsqlite3/build.sh`; the build installs a source and public-domain notice. |
| OpenCombine 0.14.0 | MIT | Adapted and built as Combine.framework (`docs/design/COMBINE.md`) |
| OpenSwiftUI (`aefa4e6`), OpenAttributeGraph, OpenObservation, OpenRenderBox, OpenCoreGraphics (revisions pinned by OpenSwiftUI's `Package.resolved`), Compute 0.6.0 (the attribute graph) | MIT | Adapted and built as SwiftUI.framework and SwiftUICore.framework (`docs/design/SWIFTUI.md`). Notices ship in the image. OpenSwiftUI's DarwinPrivateFrameworks package (headers for Apple's private frameworks) is fetched by SwiftPM but switched off: nothing from it is linked. swift-numerics and swift-syntax (Apache 2.0) are build-time dependencies only. Finch patches Compute for arm64e (`userland/SwiftUI/patches/Compute`). |
| Skia (chrome/m155) | BSD-3 | Built and linked statically into Finch's CoreGraphics |
| FreeType | FTL or GPL-2.0 | Taken under the FTL (BSD-style, with a credit clause), linked statically with Skia |
| HarfBuzz, libpng, libjpeg-turbo, libwebp, wuffs, zlib (Chromium's), skcms | MIT / libpng / BSD-3 + IJG / BSD-3 / Apache 2.0 / Zlib / BSD-3 | Built with Skia, linked statically |
| Open Runde 1.0.1, Fragment Mono 1.21, Inter 4.1, Liberation 2.1.5, Noto Sans / Serif 2.015, Noto Sans Symbols 2.003 / Symbols 2 2.008 / Arabic 2.013 / Hebrew 3.001, Noto Sans CJK 2.004, Noto Color Emoji 2.051 | OFL-1.1 | Shipped unmodified (`userland/fonts/build.sh`, pinned by SHA-256) in place of Apple's fonts, which can't be redistributed. The OFL allows bundling with any software; the fonts may not be sold on their own, and a modified font must drop its Reserved Font Name. Finch doesn't modify them. |
| XCharter 1.26 | Bitstream free font licence | Four unchanged OpenType faces, with the full font licence from the package README. |
| TeX Gyre Pagella 2.501 | GUST Font License | Four unchanged OpenType faces, with `GUST-FONT-LICENSE.txt` and `README-TeX-Gyre-Pagella.txt`. |
| DejaVu Sans Mono 2.37 | Bitstream Vera licence (DejaVu's changes public domain) | Shipped unmodified, as above. Permissive; a modified font must be renamed away from "Bitstream" and "Vera". |
| m1n1 | MIT | Import |
| Mesa 25.0.7 (llvmpipe, softpipe, OSMesa, GLSL compiler, util) | MIT, with some files under BSD/Boost-style licences and Bison's parser-skeleton exception | Built by Finch as OpenGL.framework's libGL (`userland/OpenGL/mesa.sh`, pinned by commit); the build checks that no GPL-only file is compiled in, and the licences ship under `/usr/share/finch/licenses/mesa` |
| LLVM 20.1.8 (libraries for AArch64) | Apache 2.0 with LLVM's exception | Built by Finch and linked statically into OpenGL.framework's libGLMesa.dylib, where llvmpipe compiles shaders with it (`userland/OpenGL/llvm.sh`); its licence is installed with it |
| Mesa 25.0.7's tessellator: `src/gallium/auxiliary/tessellator/tessellator.{hpp,cpp}` (Microsoft) | MIT, checked file by file | A trimmed copy, `userland/Metal/Soft/mesa/tessellator.h`, with its notice, which `userland/Metal/build.sh` installs with those below |
| Mesa 25.0.7's block decoders: `src/util/format/texcompress_bptc_tmp.h` (Intel), `src/mesa/main/texcompress_etc.c` and `src/util/format/texcompress_etc_tmp.h` (LunarG), `src/mesa/main/texcompress_astc.cpp` (Philip Taylor, AMD) | MIT, checked file by file | Trimmed copies in `userland/Metal/Soft/mesa` (from the commit `userland/OpenGL/mesa.sh` pins), with their headers, linked into Metal.framework; `userland/Metal/build.sh` puts the notices in `/usr/share/finch/licenses/Metal` |
| Clang and LLVM 20.1.8 (`87f0227cb601`) | Apache-2.0 with the LLVM exception | Built by `userland/Metal/clang.sh` and linked statically into Metal's compiler service. Finch's changes are `userland/Metal/Compiler/clang.patch`. The licence ships in the service and at `/usr/share/finch/licenses/Metal/clang.txt`. Metal's library, `metal_stdlib`, is Finch's own, written from the public specification. |
| Mesa (incl. asahi driver), for GPU drivers later | MIT | Import |
| Asahi **documentation** (wiki, register notes) | Docs | Use as reference |
| Asahi Linux kernel code, **dual-licensed** files (e.g. `drivers/gpu/drm/asahi`: `GPL-2.0-only OR MIT`) | MIT option | Import under MIT. Keep the SPDX line and copyright. |
| Asahi Linux kernel code, **GPL-only** files | GPL-2.0 | **Reference only, under the clean-room rule** |
| Aurora Silicon kernel, **dual-licensed** files (most of `drivers/gpu/drm/{asahi,apple}`, `drivers/soc/apple`; the Apple device trees) | MIT option | May be imported under MIT, file by file, after the provenance check below. Keep the SPDX line and copyright. |
| Aurora Silicon kernel's **GPL-only** files, and Aura (Aurora's boot loader, `MIT AND GPL-2.0-only`) | GPL-2.0 | **Reference only, under the clean-room rule.** Take the MIT parts of the boot loader from m1n1. |
| GNUstep | LGPL | Case by case. Dynamic linking is fine; avoid copying it into APSL/MIT files. |
| Darling | GPL-3.0 | Ideas and research only. No code. |
| Apple proprietary binaries (kexts, frameworks, firmware) | Apple EULA | **Never committed, never redistributed.** Since 2026-10-08 only the kexts (and firmware) are loaded, from the user's own macOS install at runtime. Closed libraries and frameworks are never loaded. |

## Notices in the image

A third-party licence that requires its notice to travel with binaries (Apache,
MIT, BSD) is installed at `/usr/share/finch/licenses/<project>/`. The component
that embeds the code installs it. For example, `make -C userland/corecrypto
install` installs OpenSSL's `LICENSE.txt` and `AUTHORS.md`. For projects built with
`tools/build-oss.sh`, `userland/oss/<project>.notices` lists the source files to
install (OpenBSM's and OpenPAM's `LICENSE`, ncurses' `COPYING`). libm's build
installs CORE-MATH's and FreeBSD msun's notices. `userland/fonts/build.sh` installs each
font family's licence (`OFL.txt`, `LICENSE`) at `/usr/share/finch/licenses/<family>/`. Where every source file
carries its own notice (CORE-MATH's per-file authors, msun's mix of BSD and Sun
fdlibm notices), `tools/collect-notices.py` collects them from exactly the
files built in, listing each distinct notice once with the files it covers.
The `msdosfs` and `diskdev_cmds` recipes install both Apple's licence and the
notices from their compiled files, including the FAT tools' BSD notices.
For every other pinned project, the system build's last step
(`tools/release/provenance.py`) installs its licence files, or the notices its
source files carry, and records its tag, commit and Finch's patches in
`/usr/share/finch/SOURCES.txt`.

## HEVC is off by default

libhevc's licence covers its copyright, and the patents of those who wrote it. HEVC
itself is covered by many other companies' patents, licensed through several pools, and
no licence of libhevc's gives any right to those. So Finch's decoder for it is a separate
module that is neither built nor put in an image unless whoever builds it sets
`FINCH_HEVC=1`, and whether they may use or pass on such an image is for them to settle.
Without it HEIC files open with their size and properties and no pixels, and VideoToolbox
has no HEVC decoder.

## Clean-room rule for GPL drivers

Check each file's SPDX header first. Much of Asahi's newer Rust code is dual-licensed
`GPL-2.0-only OR MIT`, and we take that code under MIT. The rule below applies only to
GPL-only files.


APSL-2.0 and GPL-2.0 are mutually incompatible, so copying Linux driver code into an XNU
kext produces something nobody can legally distribute.

1. Hardware facts (register offsets, bit meanings, command protocols, firmware message
   formats) are not copyrightable. Write them up in `docs/hw/` in our own words.
2. Kext code is written from those writeups and m1n1/hardware traces, not by translating
   Linux source line by line.
3. When a driver is substantially informed by a specific Linux driver, record that in the
   commit message so provenance is auditable.

### Aurora Silicon

Aurora's [policies](https://aurorasilicon.org/docs/policies/) say its approach to
decompilation differs from Asahi's, and ask that nothing derived from its work go to
upstream projects. So:

1. An `OR MIT` line covers only what its author had the right to license. Before
   importing a file, read its history and comments for signs that it was transcribed
   from decompiled Apple code. If so, or if in doubt, use only the hardware facts and
   write the code ourselves.
2. Never import binary blobs or firmware tables from it.
3. Pin the commit, and record the source file in the commit message.
4. Don't send findings that came from Aurora to Asahi, m1n1 or QEMU.

## Firmware

Some hardware (Wi-Fi, Bluetooth, DCP, GPU, ANS coprocessors) runs Apple firmware that is
loaded at boot. Asahi extracts it from the user's macOS install at install time, and so
will Finch. It is never committed to this repo.

## Trademarks

"Mac", "macOS", "Apple" and the like describe compatibility only. No Apple logos, icons or
artwork go into Finch's UI.
