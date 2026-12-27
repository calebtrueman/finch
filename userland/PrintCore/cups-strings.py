#!/usr/bin/env python3
# SPDX-License-Identifier: MIT OR Apache-2.0
"""CUPS's own translations (cups/locale/cups_LANG.po) as LANG.lproj/cups.strings, where
libcups looks for them. Only what is translated: libcups shows the rest as it is.

    cups-strings.py LOCALE-FOLDER RESOURCES-FOLDER"""
import ast, glob, os, plistlib, re, sys

def messages(path):
    entry, field, fuzzy = {}, None, False
    for line in open(path, encoding='utf-8'):
        line = line.strip()
        if line.startswith('#, ') and 'fuzzy' in line:
            fuzzy = True
        m = re.match(r'(msgid|msgstr)\s+(".*")$', line)
        if m and m[1] == 'msgid':
            if 'msgstr' in entry:
                yield entry
            entry = {'fuzzy': fuzzy}
            fuzzy = False
        if m:
            field = m[1]
            entry[field] = ast.literal_eval(m[2])
        elif line.startswith('"') and field:
            entry[field] += ast.literal_eval(line)
    if 'msgstr' in entry:
        yield entry

source, resources = sys.argv[1:]
files = sorted(glob.glob(os.path.join(source, 'cups_*.po')))
if len(files) < 5:
    sys.exit('no translations in ' + source)
for path in files:
    language = os.path.basename(path)[5:-3]
    table = {e['msgid']: e['msgstr'] for e in messages(path) if e['msgid'] and e['msgstr'] and not e['fuzzy']}
    folder = os.path.join(resources, language + '.lproj')
    os.makedirs(folder, exist_ok=True)
    with open(os.path.join(folder, 'cups.strings'), 'wb') as f:
        plistlib.dump(table, f, fmt=plistlib.FMT_BINARY)
    print(f'    {language}: {len(table)} messages')
