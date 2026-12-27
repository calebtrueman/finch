# SPDX-License-Identifier: MIT OR Apache-2.0
"""publicsuffix.py LIST OUT.inc: the list's rules as a sorted C table.

Each rule is its name (lower case, both in Unicode and in Punycode) with a letter for each kind it is before
it: '=' the name itself, '*' any label under it, '!' an exception to that."""
import sys

rules = {}
for line in open(sys.argv[1], encoding='utf-8'):
    rule = line.split('//')[0].strip() if line.startswith('//') else line.split()[0] if line.split() else ''
    if not rule:
        continue
    kind = '='
    if rule.startswith('*.'):
        kind, rule = '*', rule[2:]
    elif rule.startswith('!'):
        kind, rule = '!', rule[1:]
    names = {rule.lower()}
    if not rule.isascii():
        names.add('.'.join('xn--' + label.encode('punycode').decode() if not label.isascii() else label
                           for label in rule.lower().split('.')))
    for name in names:
        rules.setdefault(name.encode('utf-8'), set()).add(kind)

text, offsets, at = [], [], 0
for name in sorted(rules):
    entry = ''.join(sorted(rules[name])).encode() + b' ' + name
    offsets.append(at)
    text.append(entry)
    at += len(entry) + 1
with open(sys.argv[2], 'w') as out:
    out.write('/* Made by publicsuffix.py from the public suffix list (MPL 2.0). */\nstatic const char suffix_text[] =\n')
    for entry in text:
        out.write('    "' + ''.join(chr(b) if 32 <= b < 127 else '\\%03o' % b for b in entry) + '\\0"\n')
    out.write(';\nstatic const uint32_t suffix_offsets[] = {\n')
    for i in range(0, len(offsets), 16):
        out.write('    ' + ', '.join(map(str, offsets[i:i + 16])) + ',\n')
    out.write('};\n')
