#!/usr/bin/env python3
# SPDX-License-Identifier: MIT OR Apache-2.0
"""Finch's sounds, made here (nothing of Apple's), as 16-bit mono AIFF at 44.1 kHz.

    userland/sounds/mksound.py FOLDER

Finch is the alert sound: a short chime, a sine at 880 Hz with a fifth above it. The others
have the names of macOS's alert sounds, which apps ask for (NSSound's soundNamed:, and paths
in /System/Library/Sounds), and are Finch's own idea of each name.
"""
import math
import os
import random
import struct
import sys

RATE = 44100


def tone(seconds, partials, decay, start=0.0, bend=0.0, wobble=(0, 0), attack=64):
    """Sines (frequency, level) dying away; the pitch bends by so many octaves on the way and
    wobbles (times a second, share). Returns (start, samples)."""
    out, phase = [], [0.0] * len(partials)
    for i in range(int(RATE * seconds)):
        t = i / RATE
        shift = 2 ** (bend * t / seconds) * (1 + wobble[1] * math.sin(2 * math.pi * wobble[0] * t))
        v = 0.0
        for k, (frequency, level) in enumerate(partials):
            v += level * math.sin(phase[k])
            phase[k] += 2 * math.pi * frequency * shift / RATE
        out.append(v * math.exp(-t * decay) * min(1, i / attack))
    return start, out


def breath(seconds, low, high, level, start=0.0):
    """Noise through a filter that slides from low to high Hz, swelling and fading."""
    noise, out, y, band = random.Random(1), [], 0.0, 0.0
    count = int(RATE * seconds)
    for i in range(count):
        at = i / count
        f = 2 * math.sin(math.pi * (low + (high - low) * at) / RATE)
        y += f * band
        band += f * (noise.uniform(-1, 1) - y - 0.5 * band)
        out.append(level * band * math.sin(math.pi * at) ** 2)
    return start, out


SOUNDS = {
    'Finch': [tone(0.18, [(880, 0.55), (1320, 0.25)], 22)],
    'Basso': [tone(0.6, [(98, 0.5), (147, 0.25), (196, 0.15)], 6, bend=-0.15)],
    'Blow': [breath(0.9, 500, 1400, 0.5)],
    'Bottle': [tone(0.5, [(330, 0.6), (662, 0.08)], 9, bend=0.1), breath(0.12, 900, 700, 0.25)],
    'Frog': [tone(0.13, [(190, 0.4), (380, 0.25), (570, 0.15)], 9, at, 0.4, (55, 0.12)) for at in (0, 0.2)],
    'Funk': [tone(0.16, [(110, 0.5), (220, 0.25), (330, 0.12)], 14, at, bend) for at, bend in ((0, 0.3), (0.2, -0.5))],
    'Glass': [tone(1.4, [(2093, 0.35), (5274, 0.12), (8870, 0.05)], 4)],
    'Hero': [tone(0.9 - at, [(f, 0.3), (2 * f, 0.08)], 4, at) for at, f in ((0, 392), (0.12, 494), (0.24, 587), (0.36, 784))],
    'Morse': [tone(length, [(700, 0.5)], 0.5, at) for length, at in ((0.06, 0), (0.06, 0.12), (0.18, 0.24))],
    'Ping': [tone(1.2, [(1175, 0.5), (2350, 0.12)], 5)],
    'Pop': [tone(0.09, [(420, 0.8)], 35, bend=1.2)],
    'Purr': [tone(0.6, [(140, 0.35), (280, 0.2)], 3, wobble=(24, 0.08), attack=4000)],
    'Sosumi': [tone(0.7, [(523, 0.3), (659, 0.25), (988, 0.2), (1976, 0.06)], 6)],
    'Submarine': [tone(1.3, [(587, 0.5), (1174, 0.06)], 2.5, bend=-0.04, attack=1500)],
    'Tink': [tone(0.12, [(3136, 0.45), (7300, 0.15)], 45)],
}


def extended(value):
    """An 80-bit IEEE extended float, as AIFF stores its sample rate."""
    exponent = int(math.floor(math.log2(value)))
    mantissa = int(value / 2 ** exponent * 2 ** 63)
    return struct.pack('>HQ', 16383 + exponent, mantissa)


def write(path, parts):
    frames = max(int(start * RATE) + len(samples) for start, samples in parts)
    mix = [0.0] * frames
    for start, samples in parts:
        for i, v in enumerate(samples, int(start * RATE)):
            mix[i] += v
    data = b''.join(struct.pack('>h', int(max(-1, min(1, v)) * 32000)) for v in mix)
    comm = struct.pack('>hIh', 1, frames, 16) + extended(RATE)
    ssnd = struct.pack('>II', 0, 0) + data
    body = b'AIFF' + b'COMM' + struct.pack('>I', len(comm)) + comm + b'SSND' + struct.pack('>I', len(ssnd)) + ssnd
    with open(path, 'wb') as f:
        f.write(b'FORM' + struct.pack('>I', len(body)) + body)


def main():
    os.makedirs(sys.argv[1], exist_ok=True)
    for name, parts in SOUNDS.items():
        write(os.path.join(sys.argv[1], name + '.aiff'), parts)


if __name__ == '__main__':
    main()
