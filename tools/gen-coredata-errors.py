#!/usr/bin/env python3
# SPDX-License-Identifier: MIT OR Apache-2.0
"""Writes userland/CoreData/CoreDataErrors_Generated.swift: the names Swift gives CoreData's error
codes, from the SDK's interface (names) and CoreDataErrors.h (values).

    tools/gen-coredata-errors.py > userland/CoreData/CoreDataErrors_Generated.swift
"""
import re, subprocess
sdk = subprocess.check_output(['xcrun', '--show-sdk-path'], text=True).strip()
framework = sdk + '/System/Library/Frameworks/CoreData.framework'
header = open(framework + '/Headers/CoreDataErrors.h', errors='replace').read()
codes = {n.lower(): v for n, v in re.findall(r'\bNS(\w+?)Error\s*=\s*(\d+)', header)}
interface = open(framework + '/Modules/CoreData.swiftmodule/arm64e-apple-macos.swiftinterface').read()
print('// SPDX-License-Identifier: MIT OR Apache-2.0')
print('// Written by tools/gen-coredata-errors.py.')
print('import Foundation')
for name in ('CocoaError.Code', 'CocoaError'):
    print(f'\nextension {name} {{')
    for body in re.findall(r'^extension Foundation\.%s \{\n(.*?)^\}' % re.escape(name), interface, re.S | re.M):
        for note, member in re.findall(r'((?:  @available\(\*, \w+, renamed: "\w+"\)\n)?)  public static var (\w+): Foundation\.CocoaError\.Code', body):
            if 'unavailable' in note or member == 'validationMissingMandatoryProperty' and name.endswith('Code'):
                continue
            key = member.lower()
            value = codes.get(key) or codes[re.sub('error$', '', key)]
            print(f'{note}    public static var {member}: CocoaError.Code {{ CocoaError.Code(rawValue: {value}) }}'.replace('  @av', '    @av'))
    print('}')
