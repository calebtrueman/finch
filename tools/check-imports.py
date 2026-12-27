#!/usr/bin/env python3
# SPDX-License-Identifier: MIT OR Apache-2.0
"""Which of a binary's imports Finch's images don't export yet.

    tools/check-imports.py path/to/binary [--root build/root] [--all]

For each library the binary links (dyld_info -imports), finds Finch's image
of that install name under the root, collects its exports and those of the
libraries it re-exports (recursively), and lists the imported symbols that
none of them export. Weak imports are marked; they don't stop a launch.
Libraries Finch has no image for are listed separately.
"""
import argparse
import collections
import os
import re
import subprocess
import sys

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "build", "root")


class InspectionError(RuntimeError):
    """An unreadable image must not look like an image with no missing imports."""


def run(*args):
    result = subprocess.run(args, capture_output=True, text=True)
    arch = args[2] if args[1:2] == ("-arch",) else "arm64e"
    # Binaries built for the current arm64e ABI report their slice as "arm64e.v1", which
    # "-arch arm64e" doesn't select; a single-slice binary is read without the filter.
    if args[1:2] == ("-arch",) and len(result.stdout.splitlines()) <= 1:
        result = subprocess.run(args[:1] + args[3:], capture_output=True, text=True)
    if result.returncode != 0:
        detail = result.stderr.strip() or f"exit {result.returncode}"
        raise InspectionError(f"cannot inspect {args[-1]}: {detail}")
    # Never mix exports from several slices when trying the versioned-arm64e
    # fallback, or accept a different architecture as Finch's target.
    slices = re.findall(r"^.* \[([^\]]+)\]:\s*$", result.stdout, re.MULTILINE)
    action = args[-2]
    if len(slices) != 1 or not re.fullmatch(re.escape(arch) + r"(?:\.v[0-9]+)?", slices[0]) or \
            not re.search(r"^\s*" + re.escape(action) + r":\s*$", result.stdout, re.MULTILINE):
        raise InspectionError(f"cannot inspect {args[-1]}: no single {arch} {action} result")
    return result.stdout


_overlay = None


def overlay():
    """Install paths of images built outside the root (tools/vm/overlay.txt: source, destination)."""
    global _overlay
    if _overlay is None:
        top = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
        _overlay = {}
        with open(os.path.join(top, "tools", "vm", "overlay.txt")) as f:
            for line in f:
                parts = line.split()
                if len(parts) == 2 and not line.startswith("#"):
                    _overlay[parts[1]] = os.path.join(top, parts[0])
    return _overlay


def image_path(root, install_name):
    p = os.path.join(root, install_name.lstrip("/"))
    if os.path.exists(p):
        return p
    p = overlay().get(install_name)
    return p if p and os.path.exists(p) else None


_exports = {}


def exports_of(root, install_name, seen=None):
    """Symbols an install name provides, following re-exports."""
    cache_key = (os.path.realpath(root), install_name)
    if cache_key in _exports:
        return _exports[cache_key]
    seen = seen or set()
    if install_name in seen:
        return set()
    seen.add(install_name)
    path = image_path(root, install_name)
    syms = set()
    if path:
        for line in run("dyld_info", "-arch", "arm64e", "-exports", path).splitlines():
            m = re.match(r"\s+(?:0x[0-9A-Fa-f]+|\[re-export\])\s+(\S+)", line)
            if m:
                syms.add(m.group(1))
        for line in run("dyld_info", "-arch", "arm64e", "-linked_dylibs", path).splitlines():
            m = re.match(r"\s+re-export\s+(\S+)", line)
            if m:
                syms |= exports_of(root, m.group(1), seen)
    _exports[cache_key] = syms
    return syms


def check(binary, root=ROOT):
    """What a binary imports that Finch's images don't export: (absent, missing_libs, weak),
    absent mapping each library's short name to (missing (symbol, weak) pairs, import count),
    missing_libs listing (short name, install name, import count) for libraries with no image."""
    libs = {}
    weak = set()
    # (an app's own slice: arm64e, as Apple's apps, or plain arm64, as most others; either
    # runs on the arm64e system images, Apple's and Finch's)
    archs = subprocess.run(["lipo", "-archs", binary], capture_output=True, text=True).stdout.split()
    arch = "arm64e" if "arm64e" in archs or not archs else "arm64" if "arm64" in archs else archs[0]
    for line in run("dyld_info", "-arch", arch, "-linked_dylibs", binary).splitlines():
        m = re.match(r"\s+((?:weak-link|upward|re-export|reexport)\s+)*([/@].*?)\s*$", line)
        if m:
            libs[os.path.basename(m.group(2))] = m.group(2)
            if m.group(1) and "weak" in m.group(1):
                weak.add(m.group(2))
    # (libraries the app carries itself, @rpath/... and the like, aren't Finch's to provide)
    bundled = {short for short, install in libs.items() if install.startswith("@")}
    imports = collections.defaultdict(list)
    for line in run("dyld_info", "-arch", arch, "-imports", binary).splitlines():
        # (a binary in the shared cache is listed without addresses)
        m = re.match(r"\s+(?:0x[0-9A-Fa-f]+\s+)?(\S+)\s+(\[weak-import\]\s+)?\(from ([^)]+)\)", line)
        if m:
            # (an import bound with an addend, as a vtable's address point, is "name+0x10")
            imports[m.group(3)].append((re.sub(r"\+0x[0-9A-Fa-f]+$", "", m.group(1)), bool(m.group(2))))
    missing_libs = []
    absent = {}
    for short, syms in sorted(imports.items()):
        install = libs.get(short)
        if install is None:
            # (dyld_info names a library by its file name without the extension: libswiftCore
            # is libswiftCore.dylib, not the longer libswiftCoreFoundation.dylib)
            install = next((v for k, v in libs.items() if os.path.splitext(k)[0] == short), None)
        if install is None:
            install = next((v for k, v in sorted(libs.items(), key=lambda item: -len(item[0]))
                            if k.startswith(short)), None)
        # (bundled libraries, and weak definitions bound wherever they're found)
        if install and install.startswith("@") or short in bundled or short.startswith("<"):
            continue
        if not install or not image_path(root, install):
            missing_libs.append((short, install, len(syms)))
            continue
        have = exports_of(root, install)
        gone = [(s, w) for s, w in syms if s not in have]
        if gone:
            absent[short] = (gone, len(syms))
    imported = {install for _, install, _ in missing_libs}
    for install in libs.values():
        if install not in imported and not install.startswith("@") and not image_path(root, install) and install not in weak:
            missing_libs.append((os.path.basename(install), install, 0))
    return absent, missing_libs, weak


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("binary")
    ap.add_argument("--root", default=ROOT)
    ap.add_argument("--all", action="store_true", help="list every missing symbol, not just counts per library")
    args = ap.parse_args()

    absent, missing_libs, weak = check(args.binary, args.root)
    total = 0
    for short, (gone, count) in absent.items():
        total += len(gone)
        print(f"{short}: {len(gone)} of {count} missing")
        if args.all:
            for s, w in gone:
                print(f"    {s}{'  [weak]' if w else ''}")
    for short, install, n in missing_libs:
        print(f"no image: {install or short} ({n} imports){'  [weak]' if install in weak else ''}")
    print(f"{total} missing symbols, {len(missing_libs)} missing libraries")
    return 1 if total or missing_libs else 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (InspectionError, OSError) as error:
        print(f"import check failed: {error}", file=sys.stderr)
        sys.exit(2)
