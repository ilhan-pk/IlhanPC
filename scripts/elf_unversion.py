#!/usr/bin/env python3
"""Turn versioned library names (libfoo.so.1) in the NEEDED and SONAME entries of an ELF file into plain ones (libfoo.so), in place.

Android only installs lib*.so files from an APK, so versioned names cannot be shipped. The new name is shorter, so it is padded
with NUL bytes and nothing in the file moves. Needs `readelf`.

usage: elf_unversion.py <elf-file>
stdout: one line per NEEDED entry after the change:  <new name><TAB><original name>
stderr: what was changed
"""
import re
import subprocess
import sys

VERSIONED = re.compile(r"^(lib.+?\.so)(\.[0-9]+)+$")


def main() -> int:
    path = sys.argv[1]
    dyn = subprocess.run(["readelf", "-d", path], capture_output=True, text=True).stdout
    needed = re.findall(r"\(NEEDED\)\s+Shared library: \[([^\]]+)\]", dyn)
    soname = re.findall(r"\(SONAME\)\s+Library soname: \[([^\]]+)\]", dyn)
    data = open(path, "rb").read()
    changed = []
    for name in dict.fromkeys(needed + soname):
        m = VERSIONED.match(name)
        if not m:
            continue
        base = m.group(1)
        pat = name.encode() + b"\0"
        rep = base.encode() + b"\0" * (len(name) - len(base) + 1)
        if pat in data:
            data = data.replace(pat, rep)
            changed.append(f"{name} -> {base}")
    if changed:
        open(path, "wb").write(data)
        print(f"{path}: " + ", ".join(changed), file=sys.stderr)
    for name in needed:
        m = VERSIONED.match(name)
        print(f"{m.group(1) if m else name}\t{name}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
