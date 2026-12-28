#!/usr/bin/env python3
"""Writes one of the scripts the app puts into a distribution (Distros.swift) to a file, for tests.
    python3 tools/guest-script.py pocket-x OUT"""
import re, sys
s = open("lxios/LxTerm/Distros.swift", encoding="utf-8").read()
m = re.search(r'\(\("' + re.escape(sys.argv[1]) + r'", """\n(.*?)\n( *)"""\)\)', s, re.S)
text = "\n".join(l[len(m.group(2)):] for l in m.group(1).split("\n")) + "\n"
out = re.sub(r"\\(.)", lambda e: {"n": "\n", "t": "\t"}.get(e.group(1), e.group(1)), text)
open(sys.argv[2], "w", encoding="utf-8", newline="\n").write(out)
