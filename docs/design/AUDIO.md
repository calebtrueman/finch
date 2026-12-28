# Audio server

How sound gets from a program to a device. The code is `userland/coreaudiod` (the
server, `finch-audiod`) and `userland/CoreAudio` (the HAL calls programs make).

## Parts

```
program:  AVPlayer, AVAudioPlayer, NSSound, system sounds, AVSampleBufferAudioRenderer
          -> AudioQueue, AVAudioEngine -> output units (AUHAL) -> IOProcs (CoreAudio)
              |  shared memory: float rings and the device's timeline
finch-audiod: mixes every program's ring -> volume and mute -> driver
              |  driver.h
driver:   null (no hardware; discards, or writes a file)      later: virtio-sound, the M4's speaker
```

- **Name.** launchd's job `com.apple.audio.coreaudiod` owns the Mach service
  `com.apple.audio.audiohald`, which the system's sandbox profiles already let programs
  look up. The protocol is Finch's own (`FinchAudioProtocol.h`), not Apple's.
- **Where the client looks.** Only on Finch, told by the job's plist in
  `/System/Library/Finch/LaunchDaemons`, or if `FINCH_AUDIO_SERVICE` names a private
  server. Without either there are no devices. So Finch's CoreAudio, run by a test on
  macOS, never sends macOS's own audio server anything.

## Control

Plain Mach messages, a request and a reply. A connection gives the program a port of its
own, and the server knows who is asking by the port (the pid is the kernel's, from the
connecting message). When the program goes, the port has no senders and everything it had
goes too: its IO, its private aggregate devices and its taps. The server sends property
changes to a port the program gives it, and CoreAudio calls the listeners.

All objects (devices, streams, controls, aggregates, taps, processes) live in the server
and one thread there owns them. A few properties belong to the program, and CoreAudio
keeps them: the IO buffer size, stream usage, whether the device runs in this program.

## IO

Nobody is woken by a message in the steady state. The server and the programs work from
the same timeline: a sample time, the host time it happened at, and the length of a frame.

- A program's IO thread wakes every buffer (512 frames unless it asks otherwise) and calls
  its IOProcs with real time stamps: now; input that ended a safety offset ago; output that
  is due one buffer and a safety offset from now. It adds the IOProcs' sound up and writes
  it to its ring at that sample time.
- The server's thread for the device wakes every 256 frames, adds up all rings for the next
  256, applies volume and mute with a ramp, and hands the result to the driver.
- The safety offset is 512 frames. A program that is late gets a hole, not a stall, and
  hears `kAudioDeviceProcessorOverload`, also for a cycle that began in time and took too long.
  The server never waits for a program.
- A program that takes sound in and gives none (an aggregate of a tap, say, with its output streams
  turned off) can be late without loss: its cycles go on where they were as long as the input ring
  holds what was heard, and wait for the server when that is behind.
- The IO thread lets others at the device between two cycles, so that one whose cycles are all
  late can still be stopped.
- A program can write anything in its ring. The server keeps its own copy of each layout and
  masks every position, so that a bad one is only bad sound.
- When nothing plays, neither side wakes.

Rings are 32-bit float at the device's rate, one ring per program and device. A program's own
rate, channels and sample format are converted in the program, by its output unit, as on macOS.
The server converts rates only where two clocks meet: a tap or an aggregate device
over devices at different rates. It reads the ring at fractional positions through a windowed
sinc, with positions found from host time, so there is no state to drift.

## Devices

- `driver.h` is the seam: a driver describes a device (UID, name, transport, channels, rates,
  latency), starts and stops it, tells the time of its last zero time stamp, and takes blocks of
  float (and gives them, for input). Hardware volume is optional; without it the
  server scales. `audio_device_add` and `audio_device_remove` can be called at any time.
- **The null device** is the only driver now. It is called "No Sound Output (no audio hardware)",
  its transport is virtual, and it follows the host clock at 44.1, 48, 88.2 or 96 kHz.
  It drops what it's given; `--record FILE` makes it write a WAVE file, for tests, from a
  thread of its own so that a busy disk doesn't hold the device up.
- The default device is the user's choice while it is present, else the first hardware device,
  else the null device. Choices, volumes and rates are kept in
  `/Library/Preferences/Audio/org.finch.audiod.plist`.

## Aggregates and taps

An aggregate device has the clock of its main sub-device. Its rings hold the channels of all
sub-devices in order, then those of its taps. A tap is a mix of chosen programs' rings, before the
device's volume, and can mute those programs on the device. A tap can also be read after
the sound was due, so it holds exactly what was played.

## Files

A player node's files are read before they are heard (`AVAudioReadAhead.m`), on a queue of the
player's own: a second or so of the next four stretches, in rings the IO thread empties without
waiting for a disk or a decoder. Scheduling and `play` wait for the first piece, so that playing
begins with sound. When reading falls behind there is silence, and then the rest: nothing is left
out. With manual rendering the file is read while rendering, so that the result is always the same.

## Privacy

Input devices ask TCC for the microphone, and are silent without it. A tap hears other programs,
and can silence them, only where audio capture or screen capture has been granted; its own
program it always may. The mixer looks at this for each program and block, so a tap that is
described anew after it started gains nothing. As on macOS a refusal is silence, not an error.
Finch can't ask the user yet, and what nobody has decided is refused.

## Not there yet

Input of any kind, so recording and the microphone; drivers for hardware; channels beyond the
device's by a layout (more than two are not mixed down); a volume control on aggregates; the IO
thread's workgroup; `AudioDeviceRead`.

## Tests

`finch-audio-playback-test` plays through output units, queues, the engine, the players, NSSound,
system sounds, AVPlayer, the sample buffer renderer and a screen capture, and measures the result.
`finch-coreaudio-server-test` starts its own server (`finch-audiod --service NAME --record FILE`)
under a private name, and checks what reached the file. Nothing is played and macOS's audio server
isn't involved. For the same reason, what Finch's devices answer is written from the SDK's headers
and isn't compared with a Mac's devices.

A part of the playback test that fails while the device reports overloads is tried again, up to four
times: a slow or busy machine (an emulated one) loses sound that no layer dropped. A failure without
an overload counts at once, and nothing but the right sound passes.
