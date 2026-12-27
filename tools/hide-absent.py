#!/usr/bin/env python3
# SPDX-License-Identifier: MIT OR Apache-2.0
"""Make a test's copy of a binary look for absent libraries where nothing is.

    tools/hide-absent.py ROOT BINARY

WebCore links weakly to frameworks, and opens others as it needs them, that Finch doesn't
have. In the image they aren't there and it does without. On the build Mac, Apple's would
load, over Finch's Foundation, and stop the process. Every path under /System/Library or
/usr/lib in BINARY that names a framework or library ROOT lacks gets another first folder
of the same length. Only for copies that tests run: sign it again after.
"""
import os
import re
import sys

root, path = sys.argv[1:]
data = open(path, 'rb').read()
hidden = set()


def hide(match):
    name = match.group(1).decode()
    framework = re.match(r'(.*?\.framework)', name)
    if os.path.lexists(root + (framework.group(1) if framework else name)):
        return match.group(0)
    if name.startswith('/usr/lib/swift/') or name.startswith('/usr/lib/lib') and name.endswith('.B.dylib'):
        return match.group(0)
    hidden.add(name)
    return b'/Missing'[:len(name.split('/')[1]) + 1] + match.group(0)[len(name.split('/')[1]) + 1:]


pattern = rb'(?<=\0)((?:/System/Library/(?:Private)?Frameworks/|/usr/lib/)[^\0]+?(?:\.framework/[^\0]+|\.dylib))(?=\0)'
data = re.sub(pattern, hide, data)
with open(path, 'wb') as f:
    f.write(data)
if '-v' in os.environ.get('HIDE_ABSENT', ''):
    print('\n'.join(sorted(hidden)))
