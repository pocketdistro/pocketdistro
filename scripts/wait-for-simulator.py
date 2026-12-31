#!/usr/bin/env python3
"""Wait for a fresh, explicit smoke-test result. Exit nonzero on any failure."""
import os
from pathlib import Path
import sys
import time

path, mode, seconds, pid = sys.argv[1:]
deadline = time.monotonic() + int(seconds)
seen = 0
while True:
    try:
        lines = Path(path).read_text().splitlines()
    except FileNotFoundError:
        lines = []
    for line in lines[seen:]:
        print(line, flush=True)
    seen = len(lines)
    if any("FAILED" in line for line in lines):
        sys.exit(f"{mode} failed")
    if lines and lines[0] == f"start {mode}" and lines[-1] == f"done {mode}":
        break
    if time.monotonic() >= deadline:
        sys.exit(f"{mode} timed out after {seconds} s")
    try:
        os.kill(int(pid), 0)
    except ProcessLookupError:
        sys.exit(f"App exited during {mode}")
    time.sleep(1)
