#!/usr/bin/env python3
"""Fail when iOS package layers depend upward or import UI frameworks."""

from __future__ import annotations

import re
import sys
from pathlib import Path


IMPORT = re.compile(r"^\s*import\s+(?:\w+\s+)?([A-Za-z_][A-Za-z0-9_]*)", re.MULTILINE)


def imports(directory: Path) -> set[str]:
    return {
        module
        for path in directory.rglob("*.swift")
        for module in IMPORT.findall(path.read_text(encoding="utf-8"))
    }


def main(argv: list[str]) -> int:
    root = Path(argv[1] if len(argv) > 1 else ".").resolve()
    sources = root / "apps/ios/PIiOSKit/Sources"
    rules = [
        (sources / "PIiOSCore", {"PIiOSNet", "PI_IOS"}, "PIiOSCore"),
        (sources / "PIiOSNet", {"PI_IOS"}, "PIiOSNet"),
    ]
    problems: list[str] = []
    for directory, forbidden_modules, label in rules:
        modules = imports(directory)
        for module in sorted(modules & forbidden_modules):
            problems.append(f"{label} must not import upward module {module}")
        for module in sorted(modules & {"UIKit", "SwiftUI"}):
            problems.append(f"{label} must not import UI framework {module}")
    if problems:
        for problem in problems:
            print(f"iOS architecture violation: {problem}", file=sys.stderr)
        return 1
    print("iOS architecture boundaries passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
