#!/usr/bin/env python3
# SPDX-License-Identifier: MIT OR Apache-2.0
"""The alias list (ld -alias_list) giving SwiftUI's extensions of SwiftUICore's structs, enums
and classes Apple's names as well as the Swift compiler's.
    extension-aliases.py OBJECT... > aliases.txt
    extension-aliases.py --core OBJECT... > core-aliases.txt
SwiftUICore's types are named in SwiftUI's module (@_originallyDefinedIn). For a member SwiftUI
adds to one (EnvironmentValues.dismiss), Swift mangles the extension context in
(_$s7SwiftUI17EnvironmentValuesVAAE7dismiss...), Apple's SwiftUI mostly leaves it out
(_$s7SwiftUI17EnvironmentValuesV7dismiss...), and apps import that name. Both are exported.
Protocol extensions (View, Scene) keep the context in Apple's names too. Types within types
(Text.LineStyle) are treated alike.
With --core it's the other way round, for the few extensions in SwiftUICore itself whose members
Apple's names have the context in: those that never were SwiftUI's (CORE).
"""
import re
import subprocess
import sys

PREFIX = '_$s7SwiftUI'


def identifier_end(name, i):
    """Where the mangled identifier at i ends: a length and its text, or (after a 0) words
    already seen, as letters, among such texts. None if there is no identifier."""
    if not name[i:i + 1].isdigit():
        return None
    words = name[i] == '0'
    i += words
    while True:
        while words and name[i:i + 1].isalpha():
            words = name[i].islower()
            i += 1
        length = re.match(r'\d+', name[i:])
        if not length:
            return None
        if length[0][0] == '0':
            return i + 1
        i += len(length[0]) + int(length[0])
        if not words:
            return i


CORE = re.compile(r"""_\$s7SwiftUI(10EdgeInsetsV(?=5round|7rounded|12approximates)
    |7ForEachV(?=6create_2id)
    |4TextV(?=_6format(AcA14TimeDataSource|\w*10Foundation0E5Style\w*16AttributedString))
    |18LocalizedStringKeyV0D13InterpolationV(?=06appendF0_6formatyAA14TimeDataSource))""", re.X)

core = sys.argv[1] == '--core'
names = set()
for obj in sys.argv[1 + core:]:
    out = subprocess.run(['nm', '-gUj', obj], capture_output=True, text=True).stdout
    names.update(out.split())
for name in sorted(names):
    if core:
        if match := CORE.match(name):
            print(name, match[0] + 'AAE' + name[match.end():])
        continue
    if not name.startswith(PREFIX):
        continue
    end = identifier_end(name, len(PREFIX))
    while end and name[end:end + 1] in ('V', 'O', 'C'):
        end += 1
        if name[end:end + 3] == 'AAE':
            # (a type of the same extension, named after it, is one of the type itself then)
            alias = name[:end] + name[end + 3:].replace('AcAE', 'AC')
            if alias not in names:
                print(name, alias)
            break
        end = identifier_end(name, end)
