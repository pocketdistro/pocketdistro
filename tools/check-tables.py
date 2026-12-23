#!/usr/bin/env python3
"""Do the translated tables belong to the files that are shipped? A table whose build id matches
no file is dead weight and that library runs untranslated, without any other sign.

check-tables.py [--list] TABLES-DIR ARCHIVE.tar.gz...   (exit 1 if any table matches nothing)"""
import re, struct, sys, tarfile
from pathlib import Path


def build_id(b):
    """NT_GNU_BUILD_ID of an ELF file's first bytes, or None."""
    if b[:5] != b"\x7fELF\x02": return None
    off, = struct.unpack_from("<Q", b, 32)
    size, num = struct.unpack_from("<HH", b, 54)
    for i in range(num):
        p = off + i * size
        if p + 56 > len(b): break
        if struct.unpack_from("<I", b, p)[0] != 4: continue            # PT_NOTE
        o, = struct.unpack_from("<Q", b, p + 8); n, = struct.unpack_from("<Q", b, p + 32)
        e = min(o + n, len(b))
        while o + 12 <= e:
            ns, ds, t = struct.unpack_from("<III", b, o); o += 12
            name = b[o:o + ns]; o += (ns + 3) & ~3
            if t == 3 and name == b"GNU\0": return b[o:o + ds].hex()
            o += (ds + 3) & ~3
    return None


def main():
    args = [a for a in sys.argv[1:] if a != "--list"]
    ids = {}
    for a in args[1:]:
        with tarfile.open(a, "r|gz") as t:
            for m in t:
                if not m.isfile() or m.size < 4096: continue
                b = t.extractfile(m).read(65536)
                i = build_id(b)
                if i: ids.setdefault(i, m.name)
    dead = []
    tables = sorted(Path(args[0]).glob("aot_*.c"))
    for f in tables:
        size = f.stat().st_size
        with open(f, "rb") as h:
            h.seek(max(0, size - 4096)); end = h.read().decode("latin1")
        m = re.search(r'const struct aoi_aot_lib \w+ = \{ "([^"]+)", \{([^}]*)\}', end)
        if not m: continue
        i = bytes(int(x, 16) for x in m.group(2).split(",")).hex()
        if i in ids:
            if "--list" in sys.argv: print(f"   {m.group(1)}: {ids[i]}")
        else: dead.append(m.group(1)); print(f"   {m.group(1)}: matches no shipped file")
    print(f"== {len(tables)} tables, {len(dead)} that match nothing")
    sys.exit(1 if dead or not tables else 0)


if __name__ == "__main__":
    main()
