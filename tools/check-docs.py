#!/usr/bin/env python3
# SPDX-License-Identifier: MIT OR Apache-2.0
"""Whether the documents still say what is so. Fails, with what to mend, when

- README.md or docs/ROADMAP.md gives another API coverage than docs/COMPATIBILITY.md
  (--fix writes the figures), or other counts of apps than docs/APPS.md;
- a link to a file of the repository, or to a heading in one, leads nowhere;
- a design note isn't in docs/README.md;
- tools/build-system.sh builds something docs/STACK.md doesn't name;
- the "As of" date of STACK.md, ROADMAP.md or README.md is over a week behind the last
  commit to userland/ or kernel/.

  tools/check-docs.py [--fix]
"""
import datetime
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DATED = ['README.md', 'docs/ROADMAP.md', 'docs/STACK.md']
problems = []


def read(name):
    return (ROOT / name).read_text()


def figures(fix):
    found = re.search(r'Overall: \*\*([\d.]+%)\*\* \([\d,]+ of ([\d,]+)', read('docs/COMPATIBILITY.md'))
    percent, total = found.groups()
    ready, apps = re.search(r'^(\d+) of (\d+) apps have every import', read('docs/APPS.md'), re.M).groups()
    for name in ('README.md', 'docs/ROADMAP.md'):
        old = text = read(name)
        # (the figure stands before the words, in one or the other order)
        text = re.sub(r"[\d.]+%(?= of (?:the Mac's public API|the [\d,]+ public API items))", percent, text)
        text = re.sub(r'(?<=of the )[\d,]+(?= public API items)', total, text)
        if text != old:
            if fix:
                (ROOT / name).write_text(text)
                print('%s: coverage is now %s' % (name, percent))
            else:
                problems.append('%s: API coverage is %s of %s items now (--fix writes it)' % (name, percent, total))
        if percent not in text:
            problems.append('%s: no longer gives the API coverage, %s' % (name, percent))
        if not re.search(r"\b%s of (?:the|Apple's) %s\b" % (ready, apps), text):
            problems.append('%s: %s of %s apps have every import now' % (name, ready, apps))


def anchors(text):
    """The names GitHub gives a page's headings."""
    text = re.sub(r'^```.*?^```', '', text, flags=re.M | re.S)
    names = set()
    for heading in re.findall(r'^#+ +(.*)$', text, re.M):
        heading = re.sub(r'\[([^\]]*)\]\([^)]*\)', r'\1', heading).strip().lower()
        names.add(re.sub(r'[^\w\- ]', '', heading).replace(' ', '-'))
    return names


def links():
    pages = [ROOT / 'README.md'] + sorted((ROOT / 'docs').rglob('*.md'))
    for page in pages:
        text = re.sub(r'^```.*?^```', '', page.read_text(), flags=re.M | re.S)
        for target in re.findall(r'\]\(([^)\s]+)\)', text) + re.findall(r'src="([^"]+)"', text):
            if re.match(r'[a-z]+:', target):
                continue
            path, _, anchor = target.partition('#')
            file = (page.parent / path).resolve() if path else page
            where = page.relative_to(ROOT)
            if not file.exists():
                problems.append('%s: no such file: %s' % (where, target))
            elif anchor and file.suffix == '.md' and anchor not in anchors(file.read_text()):
                problems.append('%s: no such heading: %s' % (where, target))


def index():
    text = read('docs/README.md')
    for note in sorted((ROOT / 'docs').rglob('*.md')):
        name = str(note.relative_to(ROOT / 'docs'))
        if name != 'README.md' and '(%s)' % name not in text:
            problems.append('docs/README.md: no link to %s' % name)


def components():
    stack = read('docs/STACK.md')
    # 'sdk' makes no part of the system, and steps with a number build the rest of one named before
    for step in re.findall(r'^    "([^|"]+)\|', read('tools/build-system.sh'), re.M):
        name = re.sub(r'-\d$', '', step)
        if name != 'sdk' and not re.search(r'(?<![\w-])%s(?![\w-])' % re.escape(name), stack, re.I):
            problems.append('docs/STACK.md: does not name %s, which build-system.sh builds' % name)


def dates():
    last = subprocess.run(['git', 'log', '-1', '--format=%cs', '--', 'userland', 'kernel'], cwd=ROOT,
                          capture_output=True, text=True, check=True).stdout.strip()
    for name in DATED:
        found = re.search(r'\bAs of (\d{4}-\d\d-\d\d)', read(name))
        if not found:
            problems.append('%s: has no "As of" date' % name)
        elif last and (datetime.date.fromisoformat(last) - datetime.date.fromisoformat(found[1])).days > 7:
            problems.append('%s: is as of %s, and the system changed on %s' % (name, found[1], last))


figures('--fix' in sys.argv[1:])
links()
index()
components()
dates()
for problem in problems:
    print(problem)
print('%d to mend' % len(problems) if problems else 'the documents agree with the system')
sys.exit(1 if problems else 0)
