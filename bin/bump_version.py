#!/usr/bin/env python3
"""Bump the XcodeGen release version and monotonically increase its build number."""

import re
import sys
from pathlib import Path


def main():
    if len(sys.argv) != 2:
        raise SystemExit("usage: bump_version.py patch|minor|major|X.Y.Z")
    path = Path(__file__).resolve().parents[1] / "project.yml"
    text = path.read_text()
    current = re.search(r'MARKETING_VERSION: "(\d+\.\d+\.\d+)"', text)
    build = re.search(r'CURRENT_PROJECT_VERSION: "(\d+)"', text)
    if current is None or build is None:
        raise SystemExit("Missing project version declarations")
    version = [int(value) for value in current[1].split(".")]
    requested = sys.argv[1]
    if requested in ("major", "minor", "patch"):
        index = ("major", "minor", "patch").index(requested)
        version[index] += 1
        version[index + 1 :] = [0] * (2 - index)
    elif re.fullmatch(r"\d+\.\d+\.\d+", requested):
        version = [int(value) for value in requested.split(".")]
    else:
        raise SystemExit("Invalid version")
    if tuple(version) <= tuple(int(value) for value in current[1].split(".")):
        raise SystemExit("Release versions must increase")
    new = ".".join(str(value) for value in version)
    text = text[: current.start(1)] + new + text[current.end(1) :]
    text = re.sub(r'CURRENT_PROJECT_VERSION: "\d+"', f'CURRENT_PROJECT_VERSION: "{int(build[1]) + 1}"', text)
    path.write_text(text)
    print(f"{current[1]} -> {new} ({int(build[1]) + 1})")


if __name__ == "__main__":
    main()
