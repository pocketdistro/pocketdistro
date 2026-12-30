#!/usr/bin/env python3
"""Exercise the app's actual extractor, including OCI order and gzip end checks."""
import gzip
import io
import os
from pathlib import Path
import subprocess
import tarfile
import tempfile
import unittest

APP = Path(__file__).resolve().parents[2] / "lxios/LxTerm"


def archive(entries, fmt=tarfile.PAX_FORMAT):
    data = io.BytesIO()
    with tarfile.open(fileobj=data, mode="w", format=fmt) as tar:
        for name, value in entries:
            info = tarfile.TarInfo(name)
            info.mtime = 1700000000
            if isinstance(value, tuple):
                info.type, info.linkname = value
                tar.addfile(info)
            else:
                info.size = len(value)
                tar.addfile(info, io.BytesIO(value))
    return data.getvalue()


class Extraction(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.work = tempfile.TemporaryDirectory()
        cls.binary = Path(cls.work.name) / "extract"
        source = cls.binary.with_suffix(".c")
        source.write_text(r"""
#include "untar.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
static double last;
static void report(void *ctx, double f) {
    if (f < last || f > 1.0) abort();
    last = f;
}
static int some(void *ctx, const char *name) { (void)ctx; return !strstr(name, "mine"); }
int main(int argc, char **argv) {
    unsigned long count = 0;
    const char *err = *argv[3] == 's' ? aoi_untar_gz_some(argv[1], argv[2], &count, report, some, NULL)
        : *argv[3] == 't' ? aoi_untar_gz(argv[1], argv[2], &count)
        : aoi_untar_layer(argv[1], argv[2], *argv[3] == 'l', &count, report, NULL);
    if (err) { fprintf(stderr, "%s", err); return 1; }
    printf("%lu", count);
    return 0;
}
""")
        subprocess.run([os.getenv("CC", "cc"), "-O2", "-std=c11", "-I", str(APP), str(source),
                        str(APP / "untar.c"), "-lz", "-o", str(cls.binary)], check=True)

    @classmethod
    def tearDownClass(cls):
        cls.work.cleanup()

    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name) / "root"

    def extract(self, data, mode="tar", valid=True):
        src = self.root.parent / "input"
        src.write_bytes(data)
        result = subprocess.run([str(self.binary), str(src), str(self.root), mode], capture_output=True)
        self.assertEqual(result.returncode, 0 if valid else 1, result.stderr)
        if valid:
            return int(result.stdout)

    def test_unwanted_entries_stay(self):
        (self.root / "usr").mkdir(parents=True)
        (self.root / "usr/mine").write_bytes(b"new")
        data = gzip.compress(archive([("usr/mine", b"old"), ("usr/other", b"x"), ("usr/mine-only", b"old")]))
        self.assertEqual(self.extract(data, "some"), 1)
        self.assertEqual((self.root / "usr/mine").read_bytes(), b"new")
        self.assertEqual((self.root / "usr/other").read_bytes(), b"x")
        self.assertFalse((self.root / "usr/mine-only").exists())

    def test_markers_in_either_order(self):
        old = [("a/b/c/bar", b"gone"), ("d/old", b"gone"), ("e", b"gone"), ("keep", b"yes")]
        marks = [("a/.wh..wh..opq", b""), (".wh.d", b""), (".wh.e", b""), ("missing/.wh.x", b"")]
        new = [("./a/b/c/foo", b"new"), ("d/new", b"new"), ("e", b"new")]
        for entries in (marks + new, new + marks):
            self.extract(gzip.compress(archive(old)), "base")
            self.assertEqual(self.extract(gzip.compress(archive(entries)), "layer"), 3)
            self.assertEqual({p.relative_to(self.root).as_posix(): p.read_bytes()
                              for p in self.root.rglob("*") if p.is_file()}, dict(new[1:], keep=b"yes", **{"a/b/c/foo": b"new"}))

    def test_root_opaque_and_many_files(self):
        self.extract(archive([("old", b"old")]), "base")
        files = [(f"many/{i}", b"new") for i in range(400)]
        self.assertEqual(self.extract(gzip.compress(archive(files + [(".wh..wh..opq", b"")])), "layer"), 400)
        self.assertFalse((self.root / "old").exists())
        self.assertEqual(len(list(self.root.rglob("many/*"))), 400)

    def test_plain_tar_and_metadata(self):
        for fmt in (tarfile.PAX_FORMAT, tarfile.GNU_FORMAT):
            name = "nested/" + "x" * 145
            entries = [("nested/", (tarfile.DIRTYPE, "")), (name, b"plain"),
                       ("sym", (tarfile.SYMTYPE, name)), ("hard", (tarfile.LNKTYPE, name)), (".wh.special", b"")]
            self.assertEqual(self.extract(archive(entries, fmt)), 2)
            self.assertTrue((self.root / ".wh.special").exists())
            self.assertEqual((self.root / "hard").stat().st_ino, (self.root / name).stat().st_ino)
            self.assertEqual((self.root / "sym").read_bytes(), b"plain")
            self.assertEqual((self.root / name).stat().st_mtime, 1700000000)

    def test_base_and_type_changes(self):
        self.extract(archive([(".wh.foo", b""), ("a", b"x"), ("b/c", b"x")]), "base")
        self.assertFalse((self.root / ".wh.foo").exists())
        self.extract(archive([("a/", (tarfile.DIRTYPE, "")), ("a/b", b"y"), ("b", b"y")]), "layer")
        self.assertEqual((self.root / "a/b").read_bytes(), b"y")
        self.assertEqual((self.root / "b").read_bytes(), b"y")

    def test_implicit_parent_replaces_file(self):
        self.extract(archive([("was_file", b"old")]), "base")
        self.extract(archive([("was_file/nested", b"new"), ("was_file/.wh..wh..opq", b""),
                              ("was_file/", (tarfile.DIRTYPE, ""))]), "layer")
        self.assertEqual((self.root / "was_file/nested").read_bytes(), b"new")

    def test_reopen_parent_after_replacement(self):
        # Consecutive siblings can share a parent handle only until another
        # entry replaces the parent itself or moves to a different prefix.
        entries = [("a/dir/first", b"gone"), ("a/dir/second", b"gone"),
                   ("a/dir", b"file"), ("a/dir/third", b"new"),
                   ("b/dir/third", b"other"), ("a/dir/fourth", b"again")]
        self.assertEqual(self.extract(gzip.compress(archive(entries)), "layer"), 6)
        contents = {p.relative_to(self.root).as_posix(): p.read_bytes()
                    for p in self.root.rglob("*") if p.is_file()}
        self.assertEqual(contents, dict(entries[-3:]))

    def test_incomplete_and_corrupt(self):
        tar = archive([("one", b"a"), ("two", b"b" * 99)])
        good = gzip.compress(tar)
        self.assertEqual(self.extract(good), 2)
        for cut in (0, 12, 1024, 1100, 1540, 1777, 2048, 2560):
            with self.subTest(cut=cut):
                self.extract(gzip.compress(tar[:cut]), valid=False)
        for bad in (good[:len(good)//2], good[:-8], good[:-1],
                    good[:-8] + bytes([good[-8] ^ 1]) + good[-7:], b"x" + tar[1:]):
            self.extract(bad, valid=False)

    def test_invalid_markers_and_non_directory_parent(self):
        for name in (".wh.", ".wh..", ".wh...", "nested/.."):
            self.extract(archive([(name, b"")]), "layer", valid=False)
        other = self.root.parent / "other"
        other.mkdir()
        (other / "keep").write_bytes(b"keep")
        self.extract(archive([("link", (tarfile.SYMTYPE, str(other)))]), "base")
        self.extract(archive([("link/.wh.keep", b"")]), "layer", valid=False)
        self.extract(archive([("link/keep", b"changed")]), "layer", valid=False)
        self.assertEqual((other / "keep").read_bytes(), b"keep")

    def test_links_inside_the_root(self):
        # A person's own Debian: folders that became links, relative, absolute and in a chain.
        d, link = (tarfile.DIRTYPE, ""), lambda to: (tarfile.SYMTYPE, to)
        self.extract(archive([("usr/lib/old", b"old"), ("lib", link("usr/lib")), ("big/share/x", b"x"),
                              ("usr/share", link("/big/share")), ("var/run", link("../../run")), ("run/y", b"y"),
                              ("chain", link("usr/../lib")), ("doc/real/z", b"z")]))
        self.extract(archive([("lib/", d), ("lib/a", b"a"), ("usr/share/", d), ("usr/share/new/b", b"b"),
                              ("var/run/c", b"c"), ("chain/e", b"e"), ("hard", (tarfile.LNKTYPE, "lib/old")),
                              ("doc/real", link("other"))]))
        for name in ("lib", "usr/share", "var/run", "chain"):
            self.assertTrue((self.root / name).is_symlink(), name)
        for name in ("usr/lib/a", "big/share/new/b", "run/c", "usr/lib/e", "doc/real/z"):
            self.assertEqual((self.root / name).read_bytes(), Path(name).name.encode(), name)
        self.assertEqual((self.root / "hard").read_bytes(), b"old")
        self.extract(archive([("lib/layer", b"layer")]), "layer")
        self.assertEqual((self.root / "usr/lib/layer").read_bytes(), b"layer")

    def test_links_never_leave_the_root(self):
        other = self.root.parent / "other"
        other.mkdir()
        for i, to in enumerate((str(other), "../../other", "../other", "loop0")):
            self.extract(archive([(f"loop{i}", (tarfile.SYMTYPE, to if i < 3 else "loop3"))]))
            self.extract(archive([(f"loop{i}/x", b"x")]), valid=False)
        self.assertEqual(list(other.iterdir()), [])


if __name__ == "__main__":
    unittest.main()
