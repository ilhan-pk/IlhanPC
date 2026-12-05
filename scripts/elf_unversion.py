#!/usr/bin/env python3
"""Make a Termux-built ELF file usable from an APK, in place:
 - versioned library names (libfoo.so.1) in the NEEDED and SONAME entries become plain ones (libfoo.so), because Android only
   installs lib*.so files from an APK;
 - absolute dlopen() paths into the Termux prefix (/data/data/com.termux/files/usr/lib/libEGL.so.1) become bare file names.
The new strings are shorter, so they are padded with NUL bytes and nothing in the file moves. Needs `readelf`.

usage: elf_unversion.py <elf-file>
stdout: one line per NEEDED entry after the change:  <new name><TAB><original name>
stderr: what was changed
"""
import re
import subprocess
import sys

VERSIONED = re.compile(r"^(lib.+?\.so)(\.[0-9]+)+$")
# Termux builds ask dlopen() for libraries by absolute path, e.g. /data/data/com.termux/files/usr/lib/libEGL.so.1 (seen on a device:
# "Couldn't open /data/data/com.termux/files/usr/lib/libEGL.so.1"). That path does not exist in this app. Cut the string down to the bare
# file name (padded with NULs, so nothing moves): dlopen() then searches LD_LIBRARY_PATH, where the app puts ANGLE or the phone's own library.
TERMUX_LIB = re.compile(rb"/data/data/com\.termux/files/usr/lib/(lib[A-Za-z0-9_+.\-]*\.so[0-9.]*)\0")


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
    def bare(m):
        return m.group(1) + b"\0" * (len(m.group(0)) - len(m.group(1)))

    data, n = TERMUX_LIB.subn(bare, data)
    if n:
        changed.append(f"{n} absolute Termux library path(s) -> bare names")
    if changed:
        open(path, "wb").write(data)
        print(f"{path}: " + ", ".join(changed), file=sys.stderr)
    for name in needed:
        m = VERSIONED.match(name)
        print(f"{m.group(1) if m else name}\t{name}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
