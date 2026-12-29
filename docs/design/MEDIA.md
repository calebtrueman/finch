# Media: Finch's audio and video stack

Apple keeps its media frameworks closed, so Finch writes its own, bottom up, each
checked against Apple's with a comparison test (`tools/host-tests.sh`) before the next
is built on it.

```
AVKit                          playback views
AVFoundation                   assets, players, readers and writers, capture, metadata
AVFAudio                       formats, buffers, files, players, the engine graph, units, speech
VideoToolbox                    decode, encode, pixel transfer, rotation
AudioToolbox                   formats, files, converters, queues, audio units
AudioUnit.framework            re-exports AudioToolbox
CoreMIDI                       local virtual ports and endpoints, no hardware
OpenAL                         not built: Finch has no audio output device
CoreMedia / CoreVideo          times, buffers, format descriptions, pixel buffers  (done)
CoreAudio (HAL)                devices: none until Finch has an audio driver
```

## What's done

- CoreVideo: pixel buffers laid out byte for byte as Apple's, pools, attachments, the
  pixel format table, color spaces from 'nclc' profiles.
- CoreMedia: times, block buffers, format descriptions (and from H.264/HEVC parameter
  sets, and to and from QuickTime/ISO image descriptions), sample buffers, clocks and
  timebases, queues, memory pools, metadata, tags.
- VideoToolbox: Finch's own pixel conversion, scaling and VTPixelRotationSession,
  H.264 encoding and decoding through OpenH264, VP8/VP9 decoding through libvpx, and
  AV1 decoding through dav1d. HEVC decoding needs the optional module in `userland/HEVC`
  (built with `FINCH_HEVC=1`; `docs/LICENSING.md`): 4:2:0 and monochrome, 8 and 10 bits,
  into the same buffers as the other codecs. Without it there is no HEVC decoder, as
  far as the framework says. The framework reports that hardware decoding is unavailable.
  The public SDK has VTPixelRotationSession but no VTImageRotation API, so Finch does not
  invent a private ABI for it.
  A session gives a picture for each frame in decoding order, with the frame's own time,
  B-frames included (OpenH264 is patched not to hold pictures back); the encoder drops no
  frames. Pixels go through the matrix their buffer names, with macOS's defaults without
  one (709 from R'G'B'; for decoded video by the picture's size), and a session scales to
  the size its attributes ask for (2026-12-27).
- **The web's video codecs** (2026-12-28): AV1 always decodes; VP9 once the process calls
  `VTRegisterSupplementalVideoDecoderIfAvailable`, as on macOS (until then a session is refused with -12906 and
  AVFoundation calls such a file not playable). VP8 comes with the same call for 'vp08', which macOS has no decoder
  for; its description needs nothing but a size, and may carry the `vpcC` atom web engines give it. VP9 needs its
  `vpcC` and AV1 its `av1C` (else -8971). 4:2:0 (and AV1's luma alone), 8 and 10 bits, the pictures bit for bit
  macOS's, in its formats: 420v or 420f by the record's range bit, L008/L010, and for ten bits the packed
  'p420'/'pf20'. x420, xf20, planar 4:2:0, BGRA, ARGB, half floats and l10r come when asked for. 4:4:4, 4:2:2 and 12
  bits are refused as on macOS. A sample whose format doesn't suit the session (another size, depth, range or colours)
  is refused with -12916; damage goes to the callback, and pictures come back with the next key frame. The same rules
  hold for H.264 and HEVC. Missing colours are guessed as macOS does and tagged with `ColorInfoGuessedBy`.
  libvpx (with its high bit depths) and dav1d are built with their arm64 assembly.
  Sample descriptions carry `vpcC`, `av1C` (whose sequence header gives the colours when no `colr` box does), and the
  HDR boxes `mdcv`, `clli`, `amve` and `cclv`, both ways. `videotoolbox-web-test` compares all of this with macOS;
  `videotoolbox-vp8-test` holds VP8 against FFmpeg's decoder. Differences: Finch decodes before the call returns (macOS's
  hardware may answer later); pictures of odd sizes decode; a damaged AV1 frame says -12909, not -12911; an H.264 sample
  with an `avcC` decodes in a session made without one. Open: 4:2:2 and 4:4:4 output formats, 10-bit pictures in
  Core Image and in layers' surfaces (ask for BGRA or RGhA), and the properties for per-frame HDR metadata.
- `AudioUnit.framework` is a small compatibility image that re-exports AudioToolbox,
  the same framework that owns most of Apple's AudioUnit API.
- CoreMIDI keeps clients, ports and virtual sources or destinations in a local
  process graph. Virtual endpoints exchange MIDI 1.0 packets and MIDI 2.0 event lists;
  Finch has no hardware devices or system-wide MIDI service.
- OpenAL is not built. CoreAudio has no output device, and Finch has no honest playback
  path for OpenAL to use.

- AudioToolbox: format properties and audio files (WAVE, AIFF/AIFC, CAF and
  NeXT/Sun). `AudioConverter` handles packed and unpacked integer PCM, float
  PCM, both byte orders, planar channels, channel maps and G.711 A-law/mu-law.
  Callback conversion can change sample rates with Finch's own filter. It asks for
  the input of a whole request at once (4096 frames at most, as macOS's does), and filters are kept
  for the next converter between the same rates, so that none is worked out in a device's cycle. Output
  is stable across callback chunk sizes and resets; filtering passes DC, tone
  and alias-rejection checks. Its samples are not bit-for-bit copies of Apple's
  filter, and fractional-duration output may differ by one frame.
  The converter also supports dithering, buffer-size queries and preallocated
  PCM callback conversion. Its 76-line host comparison passes (2026-10-11),
  including all 65,536 signed 16-bit values through both G.711 encoders and all
  256 codes through both decoders. The test also passes in QEMU. Compressed
  formats go through the codecs described [below](#2026-12-27-compressed-audio);
  minimum-phase filtering is open. Unsupported minimum-phase requests return an error.
- `ExtAudioFile` reads and writes PCM, G.711 and [compressed](#2026-12-27-compressed-audio) files, converts client PCM,
  seeks and flushes buffered sample-rate conversion when a file closes. The
  default host comparison passes in 59 lines; separate rate checks cover final
  samples, resets, chunk stability, bounds and errors. Both pass in QEMU.
- Software `AudioUnit` components provide callback-driven PCM conversion and
  multichannel mixing, with volume, pan and input enable controls. Tests cover
  integer/float inputs, changing sample rates, timestamps across render calls,
  resets and malformed callbacks. The host and QEMU runs pass. The Default,
  System and HAL Output components play through the audio server ([AUDIO.md](AUDIO.md)).
  Generic Output and the remaining unit properties are not implemented yet.
- Effect, time and instrument units under Apple's component descriptions:
  AUDelay, AUDistortion, AUNBandEQ, AUMatrixReverb, AUReverb2, the lowpass,
  highpass, bandpass, shelf and parametric filters, AUPeakLimiter,
  AUDynamicsProcessor, AUSampleDelay, AUNewTimePitch, AUNewPitch, AUVarispeed
  and AUSampler (sine voices or loaded audio files, played over MIDI). Their
  parameters, ranges and factory presets are Apple's, taken as data
  (`tools/audiotoolbox/gen-effect-tables.sh`); the signal processing is Finch's
  own (`AudioUnitEffects.c`) and is not a sample-for-sample copy. The comparison
  test checks what the units describe, and what they do in coarse terms: a filter
  cuts, a band gains 12 dB, a delay lands on its frame, time-pitch keeps the pitch
  at twice the rate. Sound banks (SF2/DLS), `.aupreset` instruments and saved unit
  state (`ClassInfo`) are open.
- `AudioQueue` owns PCM buffers and renders queued audio into memory through
  `AudioConverter`. Completed buffers can be queued again by the callback.
  Offline output requires interleaved PCM with the same rate and channel count;
  sample encoding can change. Started, an output queue plays through the audio server:
  PCM and compressed formats, parameters and ramps, rate and pitch, trims, start times,
  metering and processing taps. An input queue records from an input device, of which there
  are none yet. Channel assignments, mixing more than two channels down by their layout, and
  processing taps on input queues remain open. The focused host check covers partial
  reads, callback requeueing, ownership, reset and timeline state; it also passes
  with address and undefined-behavior checks enabled.
- AVFAudio now has format, channel-layout and PCM-buffer objects, including
  typed sample access, copies, caller-owned storage and secure archives.
  Ordinary paths match Apple's in the host test. Finch deliberately rejects
  truncated layouts and undersized PCM frames rather than accepting unsafe
  storage. `AVAudioFile` now reads and writes PCM/G.711 through ExtAudioFile,
  with seeking, short reads and format checks. `AVAudioConverter` wraps the
  software converter for PCM/G.711, including sample-rate conversion and reset.
  Both new checks match Apple's output on the host, in QEMU and in the VZ
  guest (2026-10-11). The engine graph (players, the mixer, source and sink
  nodes, taps, offline rendering), `AVAudioPlayer`, the session, speech timing
  and `AVAudioUnit` with every named unit (delay, distortion, EQ, reverb,
  time-pitch, varispeed, sampler) followed; `avaudio-unit-test` matches Apple's
  output, as do unit components and their manager. `AUAudioUnit` (the version 3
  interface), the sequencer and MIDI player, and the recorder remain open. The
  environment node places mono sources by equal power, distance and obstruction as
  macOS does (`avaudio-environment-test`); the renderings that model a head (HRTF,
  spherical head, sound field) are open, and its reverb is Finch's own. `AVAudioCompressedBuffer` now owns packet bytes
  and packet descriptions; its comparison test matches Apple's.

- CoreMedia's sound descriptions: audio format descriptions to and from QuickTime
  version 0, 1 and 2 sound descriptions and ISO audio sample entries, byte for byte as
  Apple's writes them (`sounddesc-test`), with each description keeping its original to
  write back verbatim.
- AVFoundation's first stage: Finch's own QuickTime/ISO reader (`AVFMovie.m`) under
  AVAsset, AVURLAsset, AVAssetTrack, AVAssetTrackSegment and AVMetadataItem. The test
  writes its own movie (JPEG frames and PCM audio with user data) so both systems read
  the same bytes, and the assets, tracks, format descriptions, metadata, loading and
  errors match Apple's (`avasset-test`, 2026-10-12).
- AVFoundation's second stage: AVAssetReader gives stored samples with the marker buffers
  Apple's does (EditBoundary, ResetDecoderBeforeDecoding, DrainAfterDecoding,
  PostNotificationWhenConsumed, EmptyMedia), JPEG frames decoded through ImageIO and PCM
  converted by AudioToolbox in 8192-frame buffers; AVAssetWriter writes QuickTime and
  MPEG-4 with Finch's own muxer (JPEG through ImageIO, PCM, stored samples, metadata);
  AVAssetImageGenerator picks the frame on screen at a time. `AVAssetExportSession` now
  passes through QuickTime and MPEG-4 files using those reader and writer paths. Its Swift
  async call and image generation call use the same Finch code. These paths do not claim
  video or audio re-encoding. `avreader-test`, `avwriter-test`, `avimage-test` and the
  export and Swift-overlay comparisons match Apple's, and Apple's AVFoundation reads what
  Finch writes.
- Playback: AVPlayer, AVPlayerItem, AVQueuePlayer, AVPlayerLooper, AVPlayerItemVideoOutput
  and AVPlayerLayer, driven by the host clock and a 60 Hz main-thread timer (status and
  timeControlStatus as Apple's, seeks, time observers, the end notification); the layer
  shows decoded frames as its contents, so they reach the window server like any layer.
  `avplayer-test` matches Apple's; `appkit-avplayer-test` checks the screen. Audio waits
  for a device.
- AVKit: `AVPlayerView` shows an `AVPlayerLayer`, a play or pause button, a menu of
  playback speeds and an optional full-screen button. SwiftUI's `VideoPlayer` (`_AVKit_SwiftUI`) is one. Its control style, player, video gravity and basic view settings
  work. `AVRoutePickerView` has no route service to open; its button is drawn disabled
  and its accessibility label says no playback routes are available. Picture in Picture
  is unsupported because Finch has no separate video window service, so its support
  query returns false and its initializers return nil. The host comparison covers the
  view state and calls the support query. The API audit finds 66 of 136 public items;
  capture views, route menus, trimming, chapter controls, PiP and other AVKit APIs remain
  unavailable.

The converter, extended-file, software-unit, queue and AVFAudio buffer checks
pass on the host, in QEMU and in the VZ guest (2026-10-11). These checks exercise
audio stored in memory and files; hardware playback and recording remain open.

## The order from here

1. **AudioToolbox**: continue the remaining audio-file component calls, codec plug-ins
   and hardware-backed services. Recording waits for a driver with an input.
2. **AVFAudio**: the sequencer, MIDI player and recorder now have stateful paths. Add
   `AUAudioUnit` when its processing and device behavior can be matched, and head
   models for the environment node.
3. **VideoToolbox**: the first software codec path is in place. Add 10-bit and 4:2:2
   `AUAudioUnit` and the environment node when their processing and device behavior
   can be matched.
3. **VideoToolbox**: the software codecs are in place, in 8 and 10 bits. Add 4:2:2
   buffers, HEVC encoding and wider public API coverage after the owner decides whether
   Finch should distribute its
   source-built H.264 implementation.
4. **AVFoundation**: composition, media selection and no-device capture behavior are
   in place. The main open services are downloads, asset collections and FairPlay keys.
5. **AVKit**: the first playback views are in place. Add more controls only when their
   player state or system service can be matched honestly.

## Codecs

Finch's own code does containers and PCM. Compressed formats come from open libraries,
dynamically linked where their licence asks for it (see `docs/LICENSING.md`):
H.264 (openh264 v2.6.0, BSD-2), AV1 (dav1d 1.5.4, BSD-2), VP8/VP9 (libvpx v1.17.0, BSD-3), Opus (v1.6.1) and
FLAC (1.5.0; both BSD), Apple Lossless (Apple's own release, Apache 2.0), MP1 to MP3
(minimp3, CC0); AAC Low Complexity encoded by vo-aacenc v0.1.3 (Apache 2.0) and decoded by
Finch's own decoder; HEVC (libhevc v1.8.8, Apache 2.0) only in the optional module.
Each is pinned to an exact release, or a commit where the project has none.

AAC was to come from an LGPL decoder, linked dynamically. A Low Complexity decoder turned out
small enough to write (`userland/AudioToolbox/AACDecoder.c`, within 135 dB of Apple's), so there
is no LGPL library to ship. High-Efficiency AAC (spectral band replication and parametric stereo) is
decoded by Finch's own code too (`AACReplication.c`, 95 to 131 dB from Apple's). libxaac (Apache 2.0) has
a decoder, but its build ties it to USAC, which is still patented; only three of its files of tables
(Huffman codes, the noise table, the filter prototype) are built.

**Patent question for the project owner:** Cisco's H.264 patent license covers Cisco-built
openh264 binaries, not Finch's builds from source. The owner must decide whether Finch
should distribute source-built H.264 support; this note records the choice to be made and
does not make it.

**And for AAC:** vo-aacenc's notice says it grants no patent rights. The Low Complexity
patents date from the 1990s (distributions such as Fedora ship LC and leave HE-AAC out), but
whether Finch distributes it is the owner's decision too. High-Efficiency AAC is newer (1997 to 2004), and
its patents haven't been looked into here: that is part of the same decision. It is all in
`AACReplication.c`; without it such streams play their core, at half the rate. The last MP3
patents ran out in 2017, and Opus and Apple Lossless come with patent grants. Without vo-aacenc in `codecs.sh`, only AAC goes.

## 2026-10-15: CoreVideo and CoreMedia C APIs

CoreVideo now formats printable FourCC values and uses decimal text for control
codes. CoreMedia now builds summary PCM descriptions and reads text display flags,
justification, boxes, styles and font names from format extensions. The CoreVideo
and CoreMedia comparison tests match Apple's. The API audits report 270 of 302
CoreVideo declarations and 717 of 738 CoreMedia declarations exported. Remaining
CoreVideo gaps are OpenGL and Metal buffer APIs; CoreMedia still lacks multiview
HEVC tag extraction and the specialized big-endian text, timecode, metadata and
closed-caption bridge functions.

## 2026-10-15: AudioToolbox C API follow-up

AudioToolbox now creates built-in components through its asynchronous API, reports unit
property changes, and calls render notifications around each render. `AudioConverterPrepare`
builds and keeps a filter table for the common 44.1-to-48 kHz float PCM conversion; later
converters reuse it. AudioFile global queries now report supported file types, their names,
and their extensions. The comparison tests cover these calls and match Apple's. The audit
now reports 127 of 365 public functions and variables exported, up from 119.

The remaining gaps include audio-device services Finch cannot provide yet, old component
and graph APIs, codec plug-ins, and MIDI sequence/player support. The MIDI APIs need a real
track, event, tempo and playback model; Finch does not have that model yet, so those calls
remain absent rather than returning pretend success. MP3 and MPEG-4 audio reading also
waits for the open decoders listed above.

## 2026-10-15: AVFAudio buffers and AVFoundation app imports

AVFAudio now exports `AVAudioCompressedBuffer`, including packet storage and packet
descriptions. AVFoundation now exports a pass-through `AVAssetExportSession` and Finch's
Swift overlay for the async asset properties, export call and one-image request used by
installed apps. The comparison tests cover those paths and the existing asset, reader,
writer, image and player behavior.

The app sweep moved AVFoundation from 23 apps and 58 missing symbols (196 app-symbol
imports) to 23 apps and 57 symbols (190 imports). AVFAudio moved from one app and one
missing symbol to none. `libswiftAVFoundation.dylib` moved from no Finch image for eight
apps to five missing symbols across two apps. Most remaining imports need camera hardware,
media composition, route or download services, content-key/DRM services, or data models
Finch does not yet provide. The full symbol-to-app list and exact before/after counts are in
[the AVFoundation import audit](AVFOUNDATION-IMPORT-AUDIT.md).

## 2026-10-16: CoreVideo and AudioToolbox C API work

CoreVideo now exports all 302 public C entries in the 26.4 SDK audit. Its host
comparison matches Apple's in 347 lines. Metal buffer types and the legacy OpenGL
texture cache are available. On this Apple Silicon host, Apple's `CVOpenGLBuffer`
creation calls return `kCVReturnError`, so Finch returns the same error. The software
OpenGL path uploads BGRA IOSurface pixels into a texture; it does not share the surface
with the GPU as Apple's hardware path can.

AudioToolbox now exports 302 of 365 public C entries. `MusicSequence` stores tracks,
events, tempos and time markers, and reads and writes standard MIDI files. The graph
APIs keep real node and connection state and can render between Finch's software audio
units. CoreAudio clock conversion, audio-unit listeners and parameter helpers,
AudioHardwareService wrappers, and the PCM WAV `AudioFileStream` path are also covered.
The host comparisons pass for `audiotoolbox-test` (172 lines), `extaudiofile-test`
(60), and its source-check mode (1).

The MusicPlayer exposes time, play-rate and start/stop state, but it does not schedule
sequence events during playback. `AudioFileStream` has only been checked with fixed-size
PCM WAV packets; variable packet formats and partial-header callback timing remain open.
The AudioHardwareService calls answer as the HAL does. AudioToolbox still lacks 63 public C entries,
including codec plug-ins, many audio-file component calls, and hardware or daemon-backed
services.

## 2026-10-17: AVFoundation, AVFAudio and CoreAudio app imports

CoreAudio now exports the app-used HAL calls for starting and stopping devices, creating
and destroying I/O procedures, aggregate devices and process taps, legacy device property
queries and writes, ducking, and host-time conversion. `CATapDescription` stores the
process and tap settings it receives. With Finch's current device-less audio path, the
HAL calls return Apple's errors for unknown devices and processes. The host comparison
uses only bogus IDs and other device-independent calls. The app sweep went from 13 apps,
76 imports and 15 missing symbols to no missing CoreAudio app imports.

AVFoundation now models capture on a Mac with no camera or microphone: discovery is
empty, there is no default device, authorization follows Apple's no-device result, and
sessions accept outputs and report their start/stop state. Photo settings remain real
value objects; with no camera, the only supported flash mode is Off. `AVCaptureSession`
errors and callbacks are limited to cases Apple produces on the same no-device path.

The media work adds editable compositions with real QuickTime track timing, audio volume
ramps applied to supported PCM in reader and export paths, mutable video-composition
values and ramps, media selection, timed metadata, writer input groups, asset variants,
sample cursors and sample-reference buffers, sample generation, display-layer state,
render synchronization, caption conversion and rendering, and `AVTimeFormatter`.
`AVSampleBufferAudioRenderer` plays linear and compressed buffers on its synchronizer's clock, and
`AVSampleBufferVideoRenderer` shows pictures on it (below, "Pictures and films in pieces"). Movies are read,
edited and rewritten (below, "Movies that are edited").

The AVFoundation API audit now reports 2,440 of 2,681 entries and AVFAudio reports 638
of 670. That is 300 more entries than the starting audit, which had 573 missing between
the two frameworks. The audit records 107 AVFAudio behaviors verified; it records no
AVFoundation behaviors, even though the host comparison suite checks the paths listed
above. These counts measure different things and are both kept here.

The final app sweep has 9 AVFoundation symbols left across 7 apps and 13 imports, down
from 57 symbols across 25 apps and 192 imports. The Swift AVFoundation overlay now has
all 5 imported symbols. The remaining Objective-C symbols are `AVAssetDownloadURLSession`,
`AVAssetDownloadTask` and `AVAggregateAssetDownloadTask` (no session-backed download task
or HLS offline writer); `AVAssetCollection` (no collection catalog model);
`AVContentKeySession` and `AVContentKeyResponse` (FairPlay key delivery is unavailable);
and `AVPlayerItemAccessLogEvent` (the local player has no network playback statistics).
Plain HTTP(S) asset-download tasks are not implemented yet. The download value and
configuration objects are present, but do not write downloaded assets.

The AudioToolbox, AVFAudio, AVFoundation and CoreAudio build scripts passed. The host
suite then passed all 61 selected AV, audio, CoreAudio and constants comparisons. The
Swift overlay build and its async-property and flash-mode comparison also passed. The Mac
has camera and audio hardware, so the capture and HAL comparison tests only assert
device-independent values and bogus-device error paths.

## 2026-12-27: compressed audio

`AudioConverter`, `ExtAudioFile`, `AudioFile`, `AudioFileStream`, `AVAudioConverter` and
`AVAudioFile` work with compressed audio, as on macOS:

| Format | Decode | Encode | Files |
|---|---|---|---|
| AAC Low Complexity | yes | 1 or 2 channels, to 48 kHz and 160 kbit/s a channel | M4A, M4B, MP4, 3GP, 3G2, ADTS, CAF |
| High-Efficiency AAC, versions 1 and 2 | yes | no (macOS does) | the same |
| Apple Lossless | yes | yes | M4A, M4B, MP4, CAF |
| FLAC | yes | 1 or 2 channels | FLAC, MP4, CAF; Ogg, read only |
| Opus | yes | yes | CAF; Ogg, read only |
| Vorbis | yes, to 8 channels | no (nor does macOS) | Ogg, read only |
| MPEG layers 1 to 3 | yes | no (nor does macOS) | read only |
| IMA 4:1 | yes | yes, both to the bit | AIFC, CAF |

Encoder delay, packet tables, magic cookies, priming, bit-rate lists and the order in which
`AudioFileStream` announces properties are Apple's; `audiocodec-test` and `avaudio-codec-test`
compare them, and check that the sound comes back where it was. The bytes of lossy encoders
differ, being other encoders. Each system reads the files the other writes: AAC decodes to within
137 dB of Apple's, Apple Lossless and FLAC to the bit, Opus 141 dB, MP3 88 dB.

Known differences: an Opus file read after a seek starts from a shorter pre-roll than Apple's
(both are right by the format); the last few frames of an MP3 differ; FLAC in MP4 reports the
length that was written, where Apple's rounds it up oddly; `AVAudioConverter` decodes Apple
Lossless packets it made, where Apple's gives an error for the test's.

A High-Efficiency file says it is its Low Complexity core, at half the rate, and lists the fuller formats
(`kAudioFilePropertyFormatList`); `ExtAudioFile` and `AVAudioFile` read the fullest. ADTS headers don't tell,
so the first packet is looked into; one channel is then taken to be parametric stereo, as on macOS
(`audiocodec-he-test`). After a seek the replicated half may differ from Apple's, as noise does.

Open: encoding HE-AAC; xHE-AAC; more than two channels in AAC encoding; mono AAC above 160 kbit/s; AAC
encoding at 88.2 and 96 kHz; Opus, MP3 and PCM inside MPEG-4; AC-3 and
iLBC; `ExtAudioFileWriteAsync`.

### What files say of themselves

`userland/AudioToolbox/AudioFileTags.c` reads ID3 tags (1, 2.2, 2.3, 2.4) in MP3 files and in
WAVE's and AIFF's chunks, RIFF's INFO lists, AIFF's text chunks, FLAC's comments and picture
and iTunes' items. They fill the info dictionary, `kAudioFilePropertyID3Tag`, its offset and
the album artwork; `kAudioFormatProperty_ID3TagToDictionary` and `…ID3TagSize` read a tag in
memory. The info dictionary can be set in CAF files (also ones that exist, when there is room
before the sound) and in M4A and M4B files while they are made, there with artwork.

Different on purpose: a tag's frames with a group or a length of their own are read right
(macOS takes those bytes for text). `audiofile-tags-test` (884 lines) compares the rest.

AVFoundation tells the same as metadata items: every frame of an ID3 tag, version 2.2's under their
own names, and what the info dictionary has for other sound files. Movies' user data is read in both
forms: QuickTime's texts (in the Macintosh encodings that CoreFoundation has) and ISO's and 3GPP's
(titles, authors, places, years, ratings). iTunes' items come first, then user data, then QuickTime's
metadata. In an MPEG-4 file a track whose sound is described as only QuickTime does it is left out,
as on macOS. `avmetadata-files-test` (788 lines) compares it with files made byte by byte. Not read:
texts in the Japanese, Korean, Chinese, Hebrew and Arabic Macintosh encodings.

`AVAssetWriter` writes a movie's and its tracks' items (`AVFMetadataWriting.m`). A QuickTime file has
iTunes' items, QuickTime's metadata and its user data; an MPEG-4 or 3GPP file has ISO's user data; an
M4A file has the movie's in iTunes' list if they are in English or no language, else in ISO's user
data, and its tracks' there. An item of another kind goes under the key that says the same, and is
left out if there is none: the tables are what macOS 26.4 does, for every identifier in the SDK.
`avwriter-metadata-test` compares them. Different on purpose, where macOS loses something: whole
numbers stay ratings, dates given as `NSDate` reach MPEG-4 files, and user data that isn't Macintosh
text is written in UTF-8 (question marks on macOS). Not written: artwork as 3GPP's thumbnail. The
encoder's delay is in an edit list, without iTunes' `iTunSMPB` item.

## 2026-12-27: Ogg files

macOS 26.4 opens Ogg files of Vorbis, Opus (mapping family 0: one or two channels) and FLAC, so Finch reads those
three and no others, everywhere: `AudioFile` and `AudioFileStream` (type `Oggf`), `ExtAudioFile`, `AudioConverter`
(format `vorb`), `AVAudioFile`, `AVURLAsset` and `AVAssetReader`. The reader of pages is Finch's
(`AudioFileOgg.c`); libvorbis decodes. The sound's bytes are its packets laid end to end; a packet has its own
length in frames. Titles, artists and the like come from the comments. Only the first stream of a file is read, and
pages' checksums aren't checked, as on macOS. `ogg-test` compares it all, with samples made for it.

A decoder's input callback may give several packets at once, in every format; before, only packets of one size
could come so. Sound of more than two channels is read as PCM by `AVAssetReader`, and mixed to two or one by its
layout, as on macOS. FLAC files of more than two channels say which they are. An Opus decoder that was reset gives all of its
first packet.

Different on purpose, as macOS falls short of the files:

The Opus and Vorbis decoders are also audio components (`AudioCodecComponents.c`, 2026-12-28): 'adec' made by 'appl', as web
engines look for them, fed with the `AudioCodec` calls, which reach a codec a program registers itself too. One packet goes in
and all its sound comes out, as on macOS (`audio-decoder-component-test`). Where macOS loses the packet it holds (another is
offered, or there is too little room), Finch keeps it. Opus takes one or two channels, macOS's four too. The other decoders and
the encoders of macOS aren't components in Finch yet; `AudioConverter` has those the table lists.

- macOS leaves out the first 128 frames that count of a Vorbis file, and its seeks land some 900 frames off.
- Of FLAC in Ogg whose header gives no length macOS reads the first page only; Finch reads it all.
- A file that ends in the middle of a page has no sound on macOS; here it has the packets that are whole.
- macOS says Ogg files can be written, and then can't write a packet; Finch refuses to make one.
- One comment without a `=` makes macOS drop all of them. Its byte positions count pages' headers from the second
  page on, though the size of the sound doesn't.
- The guessed length of a Vorbis file may be a frame off macOS's. A stream tells its largest packet and bit rate,
  where macOS says 0, and doesn't send two properties that no header names.

## 2026-12-27: sound files as assets

`AVURLAsset` opens WAVE, AIFF, AIFC, CAF, NeXT/Sun, MP3, FLAC and ADTS files (`AVFSoundFile.m`, over
AudioToolbox), chosen by the extension with the kind told from the bytes, as on macOS: one track whose
samples are the packets in the file, exact durations or not (`AVURLAssetPreferPreciseDurationAndTimingKey`),
ID3 tags, FLAC's comments or AudioToolbox's facts as metadata, and stored reading in the same batches with
the same markers. iTunes' note of the priming is kept in M4A files, and High-Efficiency AAC is described
with all its formats and decoded as the fullest. A property that was asked for is loaded from then on
(`statusOfValueForKey:error:`). `avsoundfile-test` compares all of it.

`AudioFile` keeps channel layouts in AIFF and AIFC files, reads CAF's info strings, and answers every
global property for the types it has (`audiofile-ima-test`).

Different on purpose: macOS doesn't say where a stream's packets are in the file, Finch does. Open:
AC-3 and AMR files; a movie under an unknown extension opens here and fails on macOS.

## 2026-12-27: compositions that play

`AVFTimeline.m` holds what readers, players, image generators and exports share: a track as
segments (from an edit list or a composition), and sources that give the picture or the sound at
a time in it. `AVFCompositor.m` puts pictures together. On them, as on macOS:

- `AVMutableComposition`'s edits, down to each segment's times: inserting assets, tracks and other
  compositions' tracks, gaps, removing and scaling. Tracks are reused when their media is the same.
- `AVAssetReader` reads compositions: stored samples with their edit, trim and decoder marks,
  decoded frames and sound, slower and faster, with silence and black in gaps.
- Video compositions with any number of layers: opacity, transform and crop, still or in ramps, and
  background colours; custom compositors with their render context and requests; Core Image
  filters. `AVAssetImageGenerator` and `AVPlayer` show them too.
- Audio mixes over any number of tracks, with volume ramps.
- Core Image takes pixel buffers and IOSurfaces, and renders into them (BGRA, ARGB, half floats,
  8-bit 4:2:0 and 4:2:2, gray; sRGB, 709, SMPTE C, EBU, P3 and 2020 primaries). PQ and HLG are open.
- `CMTime` ranges map one another with Apple's precision.

`avcompose-test` makes clips, edits them, reads them back and compares the lot. Sound played slower
or faster has exactly the length it should; macOS's comes out up to 1% short.

Open: metadata tracks, tagged buffers and render hints in custom compositors, sample references
from compositions, the Core Animation tool, audio taps.

## 2026-12-27: writing and exporting

`AVAssetWriter` encodes: H.264 through VideoToolbox and JPEG; AAC, Apple Lossless, FLAC and linear
PCM through AudioToolbox, with the encoder's priming left out by an edit, as in Apple's files. It
writes MOV, MP4, M4V, M4A and 3GP, with several sample descriptions in a track, edit lists for
media that starts late or is cut by the session, composition offsets, roll groups and sample
dependencies. Stored samples go through as they are. Settings that macOS refuses raise its
exceptions. CoreMedia's sound descriptions cover Apple Lossless, FLAC, Opus and AC-3 to the byte.
Descriptions of timed metadata ('mebx'), time codes, text (QuickTime's and 3GPP's) and closed
captions go to and from files' form too (`CMOtherDescriptions.c`, `coremedia-bridge-test`).

Timed metadata, time codes, text, subtitles and closed captions are written as they are given and read
back (`avtimed-metadata-test`: the files' boxes are the same as macOS's). `AVFTimedMetadata.m` has the
form of timed metadata: groups go in through `AVAssetWriterInputMetadataAdaptor` and come out through
`AVAssetReaderOutputMetadataAdaptor` or `initWithSampleBuffer:`, for every base data type. Differences:
macOS throws an unrecognized selector, or an exception from inside its writer, for some values that
aren't points, sizes, rectangles or lines, where Finch says the value isn't compatible with the type.

`AVAssetExportSession` has passthrough and the 16 presets that make H.264 and AAC. Compositions,
video compositions, audio mixes, time ranges, transforms, frame-rate limits, length limits and
metadata all go in. H.264 and AAC that fit a preset are kept as they are, as macOS keeps them.

`avexport-media-test` writes, composes, exports and reads back: tracks, timing, every picture's time
and which picture it is, and how loud the sound is are the same on macOS and Finch.

Differences from macOS: no B-frames, so media times start at 0 and files differ in size; JPEG
pictures keep the colours they were given, where macOS moves them a little; the last frames of
an M4A exported again stay.

Open: the HEVC and ProRes presets (they aren't listed as compatible; asked for, they fail with
"encoder not found"), the animation tool in exports, AMR files from the writer.

### Sound files from the writer

`AVAssetWriter` writes WAVE, AIFF (as AIFC, which is what macOS puts in one), AIFC and CAF
(`AVFSoundOutput.m`, over AudioToolbox): one track, whose buffers are joined end to end whatever their
times, without metadata. The files are macOS's to the byte for PCM and the telephone laws. IMA 4:1, Opus, FLAC and the
laws also go into QuickTime files, Opus into MPEG-4 (with its `dOps` box, read back too). What each kind of
file takes, applied or as it comes, is macOS's list for the codecs Finch encodes.

More channels than were asked for are mixed, not dropped, by AudioFormat's `MatrixMixMap`, which now
exists; ambisonic layouts have their channels. `AudioFile` keeps the layouts a WAVE mask can say and
refuses the others, reads masks into the layouts macOS reads, writes `in24` and `in32`, RF64 files that
grow past 4 GB, and audio that isn't page-aligned. `avwriter-sound-test` and `audiofile-layout-test` compare it.
Writes that a file has no room for say `kAudioFilePositionError`, and partial ones how much was written, as on
macOS. The files past 4 GB are `audiofile-far-test`, on the host only: the VM's HFS+ disk has no sparse files.

`AVPlayer` reads and queues the sound before its clock starts, however long that takes, so that the clock doesn't
run ahead of what is heard on a slow system.

Different on purpose: a CAF file of coded sound says how much of it is lead-in and tail, where macOS's
packet table counts that as sound; six channels nobody laid out go to stereo as the first two, where
macOS puts them all on the left. Open: AMR, HE-AAC encoding.

### Movies in fragments

Movies whose samples are in `moof` boxes are read (`AVFMovie.m`) as macOS reads them: fragments count
until one is out of order, names a track that isn't there or comes after a second `moov`; a movie with
`mvex` but no defaults for a track isn't a movie. A track lasts as long as its fragments make it, and
one with sound says so after what its encoder added. `AVFragmentedAsset`, `AVFragmentedMovie`, their
tracks and their minders (`AVFragmentedAsset.m`) look at the file again at an interval and post what
changed. AAC without a roll group counts its edits from after the 2112 frames an encoder adds.

`AVAssetWriter` writes them (`AVFFragments.m`). With a `movieFragmentInterval` the file is a movie from
the first interval on, and in the end one movie without fragments. A writer made for a content type gives
its delegate segments, for HTTP Live Streaming or as CMAF, at an interval (its encoder starts a segment
with a key frame) or when flushed, with reports of what's in them. Stored pictures come out in the same
bytes as on macOS; `avfragment-test` compares that, the reports, the reading, the minders and every
refusal.

Different on purpose: a minded asset's tracks take on the new length, where macOS's keep the old one
until they're asked for again. How sound is divided into chunks beside pictures is Finch's own. Stored
AAC in an M4A has an edit list, where macOS writes iTunes' note of the frames before and after.

## 2026-12-27: Movies that are edited

`AVMutableMovie` and `AVMutableMovieTrack` (`AVMutableMovie.m`) edit a movie of their own: ranges
are inserted, removed and scaled, tracks added and set, sample buffers appended and media put in the
track's time. `AVFMovieHeader.m` writes the headers, for `AVMovie` too: into a file after its media, in
place of the header it had, or alone, as a reference movie. Samples stay where they are, in whatever
file that is, or are copied to the movie's or the track's storage in interleaved chunks. The reader
follows a movie's references to other files (`url ` ones; an alias record isn't resolved, and its
samples fail to read), and everything that reads samples goes through `AVFDataOfSample`.

`avmutable-movie-test` compares it with macOS: edits, segments, media, settings, what is modified by
what, errors, the boxes of the headers, and what comes out of files written and read again.

Differences from macOS: what is inserted in a track without a time scale or in an alternate group
goes into it, where macOS uses a track that isn't shown; a movie made from data that is in no file
can't be referred to (macOS says yes and then reads nothing); copying without storage gives an error
with its NO; sound is copied to the sample, not by the quarter of a second.

Open: samples and codecs that MPEG-4 can't hold aren't converted.

## 2026-12-28: reading and writing with Swift's concurrency

`AVAssetImageGenerator.images(for:)`, the readers' providers (samples and metadata, with
random access) and the writers' receivers (samples, metadata and pixel buffers, with passes)
are in the Swift overlay, over the Objective-C classes. The file that has them
(`userland/swift/overlays/AVFoundation/ReadersAndWriters.swift`) is compiled as `AVFoundation`
over its headers alone, since types nested in Objective-C classes are ambiguous beside the
SDK's Swift half.

- `supportsRandomAccess` works for every reader output: what is asked for with
  `resetForReadingTimeRanges:` is read with macOS's marks between and after the ranges, and
  the reader is done only after `markConfigurationAsFinal`.
- `performsMultiPassEncodingIfSupported` and the pass calls are there; Finch's encoders do with
  one pass, so `canPerformMultiplePasses` is NO once writing starts (as for JPEG on macOS;
  H.264 there takes two).
- An adaptor's pool gives what its encoder likes best: 420f for JPEG, 420v for H.264.

Differences: `images(for: [])` ends at once (never on macOS); a pixel buffer receiver has a
pool also when attributes were given; `append` after `cancelWriting` throws (it waits for ever
there); several ranges at once don't stop the reader now and then. Still open: receivers of
tagged pixel buffers.

`avfoundation-async-test` (88 lines) and `avmedia-modes-test` (756) compare both.

## 2026-12-27: ScreenCaptureKit records

`SCRecordingOutput` writes a stream to MP4 or MOV through `AVAssetWriter`: frames as H.264, sound as
AAC, from the first frame until it's removed, the stream stops or its configuration changes. A
screen that doesn't change lasts as long as it did. The delegate hears of the start, the end and
failures.

Frames come in BGRA, 10-bit RGB, half floats, and YCbCr of 8 and 10 bits, in the configuration's
colour space and matrix. SDR white is where Core Graphics puts it on macOS: 203 cd/m2 in PQ, 75% in
HLG. The window server composites 8-bit sRGB, so an HDR capture holds nothing brighter than that.

A stream's sound comes in macOS's format (960 float frames a buffer, a buffer per channel). It is a
tap of the programs that the filter takes in (`SCSound.m`), by application, with the stream's own
program left out if asked. Without an audio device it is silence. Asking for the microphone fails with "failed to start microphone".

Sound isn't lost when the system can't keep up: a program that only listens takes what it missed from
the ring when it gets to run again (up to a third of a second), and what nobody heard is silence of the
same length, so time stamps always follow one another. A recording waits for the sound that was heard
before its end, at most five seconds, and the rest is silence.

`appkit-screenrecord-test` records a window of a headless server and reads the movie back. Its
colours are checked against numbers from Core Graphics on macOS; the captures themselves can't be
compared with Apple's, which asks the user for the screen. The 960 frames are from what's known of
macOS, not measured here.

Open: sound of real programs, HEVC and HDR recording (HEVC isn't among the codecs offered), windows
brighter than white, idle frames.

## 2026-12-28: media for WebKit

What WebKit's `<video>` and `<audio>` ask of AVFoundation:

- **Assets that aren't files.** `AVURLAsset` takes HTTP URLs, and other schemes through `AVAssetResourceLoader`'s
  delegate, asked as macOS asks it: two bytes with the content's information, then the rest. The session a client
  sets on the loader (WebKit's) is used for the requests. A server without ranges, a missing file and bytes that aren't
  media fail with macOS's errors. A cancelled value stays cancelled, and the delegate isn't told, as measured on macOS.
- **Which types play.** `+isPlayableExtendedMIMEType:` answers for the codecs Finch decodes, so it says no where
  macOS says yes: HEVC, AC-3, E-AC-3, MPEG-4 Part 2, ProRes, Vorbis, AMR, playlists and transport streams.
  macOS says yes: HEVC, HE-AAC, AC-3, E-AC-3, MPEG-4 Part 2, ProRes, Vorbis, AMR, playlists and transport streams.
- **Time observers** (2026-12-28). `AVPlayer`'s periodic observers are told at their interval's multiples on the film's
  own time, by a timer for the next of them, and when the clock starts, stops, turns or jumps; boundary ones as they are
  passed, forwards or back. At the end they see the player still running, then the rate goes to zero, the end is posted,
  and it says it's paused; played backwards it ends at zero. `avplayer-observers-test` compares this with macOS on a film
  without sound. Open: playing on past the end when `actionAtItemEnd` is none, and playing again from the end, where
  macOS tells the time twice.
- **Outputs.** `AVPlayerItemVideoOutput` tells its delegate of new pictures and of jumps in time, and
  the item has a `timebase` others can read.
- **Metric events** (`AVMetrics.m`, Swift's `Metrics.swift`) are told by an item to its event streams: ready to play, a change of
  rate, a seek and its end, and a summary at the end or when the item leaves. A subscription is for exactly the class named
  (`AVMetricEvent` itself gives nothing), and in Swift a merge asks every publisher for every class in it, as on macOS. Events archive with macOS's keys. The classes for HLS, stalls and
  downloads are there, but nothing produces them; `AVMetricContentKeyRequestEvent` waits for content keys. macOS tells twice that a
  film is likely to keep up, Finch once; and macOS now and then tells of the request for a whole film, Finch never.
- **Access logs** (`AVPlayerItemLogs.m`) are kept for films over HTTP only: an entry when it's ready, and one for each seek and
  when the item leaves the player, with what was transferred and watched. The error log is nil: macOS has one for HLS only.
- `AVPlayerItemTimeJumpedNotification` comes when an item is ready and after each seek.
- **Interstitial events** (`AVPlayerInterstitials.m`): events, monitors and controllers. A schedule belongs to its primary
  item and is dropped when that leaves its player. On macOS events play only over HTTP Live Streaming; over a plain film they
  have places in the timeline and are never the current event. Finch has no HLS, so that's all it does. macOS keeps the old
  event when a new one has the same identifier and time, whatever else differs; Finch takes the new one.
- **Integrated timelines** (`AVPlayerItemIntegratedTimeline.m`) lay a film and its events out as macOS does: planned durations,
  limits, resumption offsets, points and fills, events that cut each other short. A seek can stop inside an event; playing goes
  past it. An event's duration is the planned one, where macOS loads a near event's items and takes theirs. Differences: a removed
  observer is quiet (macOS goes on telling it), the first multiple of an interval after an event isn't late, and
  Swift's `segmentAndOffsetIntoSegment(forTimelineTime:)` works (it traps on macOS 26.4, whatever the time).
- A queue's item tells of its end while it's still the current one. When the last has ended the queue keeps its rate and waits
  with no item, so one that is added plays, and a looper goes round for as long as it's asked to.
- **Tagged frames.** `AVPlayerVideoOutput` (`AVPlayerVideoOutput.m`) gives a player's pictures by host time as tagged
  buffer groups. A request for video fits any film unless it is for an eye; with a single request the
  group is tagged "video, no eye, channel 1", and with a choice of them with everything known (track, codec,
  projection, packing), as on macOS. Without settings the pictures have the decoder's format. Times are in
  90,000ths. A host time in the past gives the picture on screen now. Finch decodes on request, so a picture any time ahead can
  be had, where macOS stops at the few it has ready; and after a seek the new picture is there at once. Stereo video
  isn't decoded, so a request for both eyes alone gives nothing. `AVAssetWriterInputTaggedPixelBufferGroupAdaptor` is left
  out: it is for multiview HEVC, which Finch can't encode.
- **Audio processing taps.** `MediaToolbox.framework` (`userland/MediaToolbox`) has `MTAudioProcessingTap` and the
  names of media types and codecs. `AVAssetReaderAudioMixOutput` and the player run taps before or after the
  volume. `MTRegisterProfessionalVideoWorkflowFormatReaders` is missing: Finch has no such readers.
- **What the decoders can do** (`VTCapabilities.c`): `VTCopyAV1DecoderCapabilitiesDictionary` and its kin, private, which
  WebKit's MediaCapabilities asks. The answers are Finch's: software, AV1's main profile only (4:2:0 and
  monochrome, 8 and 10 bits), HEVC only with the optional module, no Dolby Vision, and nothing for VP9, as on macOS.
  Playback levels are from decoding clips made for this on an M4 with a load of 50 to 60 from other work, pictures a
  second: AV1 in 8 bits 140 at 1080p and 40 at 4K (so level 5.0), in 10 bits 16 at 4K (4.1 for HDR); H.264
  70 at 1080p and 10 at 4K (4.2); HEVC 45 to 65 at 1080p, 26 to 37 in 10 bits (4.0). WebKit has one level for all AV1 that
  isn't HDR, so 4K in 10 bits without HDR is called smooth and isn't. VP9 was not measured.
- **VideoToolbox** has `VTPixelBufferConformer`, private, which WebKit uses to have pictures in one format.

`avloading-test` compares loaders, HTTP, types, taps and names with macOS's. The media step of `wkwebview-test` plays
through WebKit.

What differs or is missing: an asset is held in memory whole and nothing plays before all of it has come; no HTTP live
streams or WebM; a seek takes effect at once, where macOS answers later;
an item loads before it is given to a player; at the end, observers hear of the last time after the rate is 0, not
before; a player without a sound device doesn't run its taps, and one that has a device restarts them on a seek and
feeds them 48 kHz. A dropped connection gives macOS's error without the same error beneath it. FairPlay keys, AirPlay,
picture in picture and coordinated playback are missing. `AVPlayerItemLegibleOutput` and the metadata
output are untested.

## Pictures and films in pieces

`AVSampleBufferVideoRenderer` is what `AVSampleBufferDisplayLayer` shows its pictures with, whichever of the two is
given them. It decodes a few pictures ahead with VideoToolbox and shows each at its time, by the clock of the
synchronizer, or of the layer's `controlTimebase`, or else its own, which runs with the host's. `DisplayImmediately` and
`DoNotDisplay` hold. It asks for more until it has about a second of pictures. Who doesn't ask can enqueue 600 that
nobody shows; later ones are dropped up to a key frame there is room for, where macOS keeps them all. `status` and
`error` are announced for the layer and the renderer, and each only when it changes: WebKit takes any notice of `error`
for a failure.

The time observers of `AVSampleBufferRenderSynchronizer` are told what macOS's are: a boundary each time playing crosses
it, not when a jump passes it or playing starts on it; those who ask for intervals also of jumps and changes of rate.

`AVStreamDataParser`, private and used by WebKit, takes an MPEG-4 or QuickTime movie in fragments, cut anywhere, and
gives its tracks and samples. H.264, AAC (High Efficiency too), Opus and FLAC are tested; other codecs that Finch plays
from files should work, and aren't tried. H.264 may have its parameter sets among the samples (`avc3`): the samples are
described with the sets found last. Missing: HEVC and Dolby's sound (no decoders), transport streams, bare MP3 and AAC,
WebVTT, and films protected by keys. It says no to them, where macOS says yes. Also missing: showing one renderer's pictures in several
layers.

`avstreamparser-test` and `avrender-sync-test` compare with macOS. `avvideo-renderer-test` runs on Finch only, against
answers from the SDK's headers: macOS gives the picture only of a layer in a visible window.

## 2026-12-28: video compositions, their layers and their Swift values

`AVVideoCompositionCoreAnimationTool` puts the composed frames in Core Animation layers, or is a track of
its own. Its layers aren't shown anywhere: QuartzCore draws them at the video's time
(`FinchCALayerSetOffline`), so animations don't end because the clock passed them. Readers, image
generators and exports take a tool; an `AVPlayerItem` refuses one, as on macOS. Custom compositors get
the sample buffers and timed metadata of the tracks that the composition and its instruction name.

The Swift side is in `userland/swift/overlays/AVFoundation/Compositions.swift` (the `Configuration`s of
compositions, instructions, layers and tools, ramps as values, `init(applyingFiltersTo:applier:)`,
spatial configurations, what a compositor is asked and gives) and `Additions.swift`
(`AVAssetExportSession.states`, `AVMutableMovieTrack.append`, players' read-only frames, tags for video
outputs, formats and rates of variants).

- A value that is only set in a layer instruction lasts until the next ramp, or for ever.
- `[AVMutableVideoComposition copy]` is an `AVVideoComposition` that later changes don't reach.
- `[AVMutableMovie new]` is an empty movie.
- JPEG video takes colours as they are, whatever the alpha of the picture.
- A file that can't be made gives `NSURLErrorCannotCreateFile`, one that isn't allowed Cocoa's 513.

Differences: an image generator gives the compositor's own error (macOS sometimes says that there is no
image); a spatial configuration is attached to a pixel buffer under the names of the format
description's extensions (macOS keeps an identifier of its own); an export's progress moves in smaller steps.

Open: tagged buffers, since there is no MV-HEVC encoder or decoder: a composition that gives them fails
as it does on macOS with a plain output, and `TaggedPixelBufferGroupReceiver` and
`AVAssetWriterInputTaggedPixelBufferGroupAdaptor` are missing. So are the classes behind the rest of the
Swift overlay: `AVSampleBufferVideoRenderer`, `AVRenderedCaptionImage`,
`AVAnnotation`, `AVDepthData`, `AVCaptureDevice.Format` and the capture controls.

`avanimationtool-test` (86 lines) and `avcomposition-overlay-test` compare both; `avplayer-metrics-test` compares events, logs and queues, `avplayer-timeline-test` interstitials and timelines.

## 2026-12-28: captions written and read

`AVAssetWriterInputCaptionAdaptor` and `AVAssetReaderOutputCaptionAdaptor` are there, and what Swift
has around them: caption receivers and providers, and the looks of a caption at a `String.Index`.

- **Closed captions** (`AVFClosedCaptions.m`, CEA-608) are written into QuickTime movies and
  Scenarist's files (`AVFileTypeSCC`), each code on the frame macOS puts it on: captions that pop on
  are loaded just before they show (or while there is room before the last one goes), rolled and
  painted ones start on their frame, colours, italics, underlines, backgrounds and places as codes.
- **Reading** takes every kind of code into groups, from movies and from Scenarist files, which open
  as assets with a track for each channel.
- **WebVTT** samples (`AVFWebVTT.m`) are read with their settings, tags, colour classes, ruby and entities.
- **Style sheets** in the header of a WebVTT file (`STYLE`, in the format description's `vttC` box) apply as on
  macOS: `color`, `font-weight`, `font-style`, `text-decoration` and `text-combine-upright`, for `::cue`, one of
  the tags `b`, `i`, `u` and `v`, `:lang()` or one class of `<c>`. Of several rules for the same, the first that says
  something counts. Backgrounds, `rgb()` in percent, short hexadecimal colours and other selectors do nothing.
- `AVCaption`, `AVCaptionRegion` and `AVCaptionGroup` refuse what macOS's do, with its words. A look
  for characters beyond the text is ignored whole.
- Tracks that are neither sound nor pictures take the timescale of their first sample, 600 at least.

Differences: a caption followed by a group that touches it is written with the group (macOS loses
both); vertical WebVTT has a writing mode (macOS raises when it is asked). A movie whose closed
captions are cut by the session at the start has another `nominalFrameRate`. Style sheets with CR LF at the
end of lines are taken too, and `beige` is beige (macOS's has almost no blue). Open: reading iTunes Timed Text, and writing WebVTT from
captions (macOS fails to write that too).

**iTunes Timed Text** (`AVFTimedText.m`, `AVFileTypeAppleiTT`) is written from captions at the end of writing, as
macOS writes it to the byte: an input for text with empty output settings and a language, in frames of 23.976 a
second. What all runs of a caption, all captions of the body or (alignment) all captions of a region say of a look
is said once, for the most frequent value. Regions that change while the file plays have `<set>` elements. A region
knows which of its properties were said, and a caption whether its alignment was, since only those are written.
`avtimed-text-test` compares it. Different on purpose: a run combining a set number of digits keeps its colour and
other looks, and a caption with several rubies the alignment of each, which macOS drops; a look said twice for
neighbouring text is one `<span>`, where macOS at times writes two; and with
`shouldOptimizeForNetworkUse` the file is the same, where macOS's starts with an empty line and can't be read.

`avcaption-adaptor-test` (7615 lines) compares both, with 154 Scenarist files; the Swift side is in
`avfoundation-async-test` and `avfoundation-overlay-test`.
