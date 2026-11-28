#!/usr/bin/env python3
"""Generate libcef.def from the real libcef.dll export table.
Usage: python3 -I gen_def.py <path/to/libcef.dll> > libcef.def
"""
import re, subprocess, sys

out = subprocess.run(["xcrun", "llvm-objdump", "-p", sys.argv[1]],
                     capture_output=True, text=True, check=True).stdout
exports = []
inside = False
for line in out.splitlines():
    if line.startswith("Export Table"):
        inside = True
        continue
    if inside:
        m = re.match(r"\s+(\d+)\s+0x[0-9a-fA-F]+\s+(\S+)\s*$", line)
        if m:
            exports.append((int(m.group(1)), m.group(2)))
        elif exports and not line.strip():
            break
        elif re.match(r"\s+\d+\s+0x[0-9a-fA-F]+\s*$", line):
            sys.exit("unnamed (ordinal-only) export found: " + line)
if not exports:
    sys.exit("no exports parsed")
print("LIBRARY libcef.dll")
print("EXPORTS")
for n, name in exports:
    if name == "cef_initialize":
        print(f"    {name} @{n}")
    else:
        print(f"    {name}=libcef_orig.{name} @{n}")
print(f"    nosmac_cefshim_version @{max(n for n, _ in exports) + 1}")
