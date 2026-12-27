#!/usr/bin/env python3
# SPDX-License-Identifier: MIT OR Apache-2.0
"""Compare vision-test's output: a rectangle's corners may be 0.015 off and its confidence
0.03, a barcode's box and confidence 0.005; everything else must be the same."""
import re
import sys
from pathlib import Path

NUMBER = re.compile(r'-?[0-9]+\.[0-9]+')
BARCODE = re.compile(r'(barcode\.value=\S+ symbology=\S+) confidence=[0-9.]+ box=[0-9.,-]+')


def close(left, right, count, tolerance):
    a, b = [[float(n) for n in NUMBER.findall(s)] for s in (left, right)]
    return len(a) == len(b) == count and all(abs(x - y) <= tolerance(i) for i, (x, y) in enumerate(zip(a, b)))


def difference(expected, actual):
    """What differs beyond the tolerances, or None."""
    left, right = expected.splitlines(), actual.splitlines()
    if not left or len(left) != len(right):
        return 'line counts differ: %d / %d' % (len(left), len(right))
    for number, (a, b) in enumerate(zip(left, right), 1):
        if a.startswith('rectangles.box=') and b.startswith('rectangles.box='):
            same = close(a, b, 13, lambda i: 0.03 if i == 12 else 0.015)
        elif a.startswith('barcode.value=') and b.startswith('barcode.value='):
            am, bm = BARCODE.fullmatch(a), BARCODE.fullmatch(b)
            same = bool(am and bm) and am.group(1) == bm.group(1) and close(
                a[am.end(1):], b[bm.end(1):], 5, lambda i: 0.005)
        else:
            same = a == b
        if not same:
            return 'line %d: %s / %s' % (number, a, b)
    return None


def matches(expected, actual):
    return difference(expected, actual) is None


if __name__ == '__main__':
    found = difference(Path(sys.argv[1]).read_text(), Path(sys.argv[2]).read_text())
    if found:
        raise SystemExit('Vision output differs at ' + found)
