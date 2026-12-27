#!/usr/bin/env python3
# SPDX-License-Identifier: MIT OR Apache-2.0
"""Compares two outputs of finch-coreml-models-test (Apple's, Finch's).

Names, shapes, types, labels and which models are refused must be the same. Numbers may differ
by 2e-5 of the larger of 1 and the value; in models that compute with Float16, by 2e-3 of the
largest of 1 and the output's values (Apple's kernels add up in Float16, Finch's in Float32).
Exits 1 if a model differs that isn't in KNOWN, or one in KNOWN no longer does.
"""
import math
import re
import sys

AFTER = "the documented formula, as Apple's result for the last step or in Float16; a whole Float32 sequence is another"
KNOWN = {
    'gru_after': AFTER, 'gru_biases': AFTER,
    'nn_reshape': 'an old reshape under the new shape mapping keeps five axes',
    'nn_reshape_last': 'an old reshape under the new shape mapping keeps five axes',
    'nn_knn_inv': 'no _debugNearest... outputs', 'nn_knn_uni': 'no _debugNearest... outputs',
}
COARSE = {'state': 2e-3, 'nn_convolution_linear8': 2e-3}


def load(path):
    out, now = {}, None
    for line in open(path, errors='replace'):
        line = line.rstrip('\n')
        if line.startswith('= '):
            now = out.setdefault(line[2:], {})
        elif now is not None and line.startswith('!'):
            now['!'] = line
        elif now is not None and line:
            # (Apple's runtime writes remarks of its own before some results, as when its cache is stale)
            line = re.sub(r'^(?:E5RT|Missing E5 bundle).*?(?=y\d+ t\d)', '', line)
            name, _, rest = line.partition(' ')
            now[name] = rest
    return out


def split(text):
    head, colon, values = text.rpartition(' :')
    try:
        return (head, [float(v) for v in values.split()]) if colon else (text, [])
    except ValueError:
        return text, []


def difference(name, apple, finch):
    """'' if they agree, and the largest error"""
    if ('!' in apple) != ('!' in finch):
        return "Apple's %s, Finch's %s" % (apple.get('!', 'runs'), finch.get('!', 'runs')), 0
    if '!' in apple:
        return '', 0
    if apple.keys() != finch.keys():
        return 'outputs %s and %s' % (sorted(apple), sorted(finch)), 0
    half = name.endswith('_f16')
    allowed, worst = COARSE.get(name, 2e-3 if half else 2e-5), 0
    for k in apple:
        (h, a), (g, f) = split(apple[k]), split(finch[k])
        if h != g or len(a) != len(f):
            return '%s: %s and %s' % (k, h[:80], g[:80]), 0
        top = max([1] + [abs(v) for v in a if math.isfinite(v)]) if half else 1
        for x, y in zip(a, f):
            if x == y or (math.isnan(x) and math.isnan(y)):
                continue
            e = abs(x - y) / max(top, abs(x)) if math.isfinite(x) and math.isfinite(y) else math.inf
            worst = max(worst, e)
            if e > allowed:
                return '%s: %.9g and %.9g' % (k, x, y), e
    return '', worst


def main():
    apple, finch = load(sys.argv[1]), load(sys.argv[2])
    bad = same = refused = 0
    worst = {True: (0, '-'), False: (0, '-')}
    for name in apple:
        text, e = difference(name, apple[name], finch.get(name, {'!': 'missing'}))
        if bool(text) != (name in KNOWN):
            bad += 1
            print('%s: %s' % (name, text or 'agrees now, but is listed as different: ' + KNOWN[name]))
        elif not text:
            same += 1
            refused += '!' in apple[name]
            half = name.endswith('_f16') or name in COARSE
            worst[half] = max(worst[half], (e, name))
    print('%d of %d models the same (%d refused by both), %d known to differ; largest error %.2g (%s), Float16 %.2g (%s)'
          % (same, len(apple), refused, len(apple) - same - bad, *worst[False], *worst[True]))
    return bad or not apple


if __name__ == '__main__':
    sys.exit(bool(main()))
