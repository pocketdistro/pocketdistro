#!/usr/bin/env python3
"""Status regressions for the simulator runner, without requiring Xcode."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[2] / "scripts/wait-for-simulator.py"


class Status(unittest.TestCase):
    def run_status(self, contents, seconds=0, pid=None):
        with tempfile.TemporaryDirectory() as t:
            path = Path(t) / "status"
            if contents is not None:
                path.write_text(contents)
            return subprocess.run([sys.executable, str(SCRIPT), str(path), "-demo",
                                   str(seconds), str(pid or os.getpid())],
                                  capture_output=True, text=True, timeout=5)

    def test_finished(self):
        self.assertEqual(self.run_status("start -demo\nok\ndone -demo\n").returncode, 0)

    def test_failed_even_if_done(self):
        result = self.run_status("start -demo\nFAILED shell\ndone -demo\n")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("failed", result.stderr)

    def test_missing_partial_or_wrong_mode(self):
        for contents in (None, "", "start -demo\n", "done -demo\n", "start -accel\ndone -accel\n"):
            with self.subTest(contents=contents):
                result = self.run_status(contents)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("timed out", result.stderr)

    def test_app_died(self):
        child = subprocess.Popen([sys.executable, "-c", "pass"])
        child.wait()
        result = self.run_status("start -demo\n", 120, child.pid)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("exited", result.stderr)


if __name__ == "__main__":
    unittest.main()
