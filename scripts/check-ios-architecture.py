#!/usr/bin/env python3
"""Check iOS layer imports, Core transport references and process launch APIs."""

from __future__ import annotations

import re
import sys
from pathlib import Path


IMPORT = re.compile(
    r"(?:^|;)\s*(?:@\w+(?:[ \t]*\([^()]*\))?\s+)*"
    r"(?:(?:private|fileprivate|internal|package|public)\s+)?import\s+"
    r"(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?"
    r"([A-Za-z_][A-Za-z0-9_]*)",
    re.MULTILINE,
)
NON_CODE = re.compile(r'//[^\n]*|/\*|(?P<hashes>#+)?(?P<quote>"""|")')
BLOCK_COMMENT = re.compile(r"/\*|\*/")


def without_comments_and_strings(source: str) -> str:
    parts: list[str] = []
    offset = 0
    while token := NON_CODE.search(source, offset):
        parts.append(source[offset:token.start()])
        offset = token.end()
        if token[0] == "/*":
            depth = 1
            for bracket in BLOCK_COMMENT.finditer(source, offset):
                depth += 1 if bracket[0] == "/*" else -1
                if depth == 0:
                    offset = bracket.end()
                    break
            else:
                offset = len(source)
        elif quote := token["quote"]:
            hashes = token["hashes"] or ""
            terminator = quote + hashes
            string_token = re.compile(r"\\" + hashes + r"[\s\S]|" + re.escape(terminator))
            for candidate in string_token.finditer(source, offset):
                if candidate[0] == terminator:
                    offset = candidate.end()
                    break
            else:
                offset = len(source)
        parts.append(re.sub(r"[^\n]", " ", source[token.start():offset]))
    parts.append(source[offset:])
    return "".join(parts)


def imports(files: list[Path]) -> set[str]:
    return {
        module
        for path in files
        for module in IMPORT.findall(without_comments_and_strings(path.read_text(encoding="utf-8")))
    }


TRANSPORT = re.compile(r"\b(?:URLSession|NSURLConnection|NWConnection|NWListener)\b")
SUBPROCESS = re.compile(r"\b(?:Process|NSTask)\s*[.(]|\b(?:posix_spawnp?|popen|system)\s*\(")


def violations(source: str, core: bool) -> set[str]:
    code = without_comments_and_strings(source)
    blocked = {"UIKit", "SwiftUI", "AppKit", "PI_IOS"}
    if core:
        blocked.update({"PIiOSNet", "Network", "FoundationNetworking", "NetworkExtension", "CFNetwork"})
    problems = {f"must not import {m}" for m in IMPORT.findall(code)
                if m in blocked or (core and m.startswith("NIO"))}
    if core and TRANSPORT.search(code):
        problems.add("move transport to PIiOSNet")
    if SUBPROCESS.search(code):
        problems.add("must not launch system processes")
    return problems


def main(argv: list[str]) -> int:
    root = Path(argv[1] if len(argv) > 1 else ".").resolve()
    sources = root / "apps/ios/PIiOSKit/Sources"
    problems: list[str] = []
    for label in ("PIiOSCore", "PIiOSNet"):
        directory = sources / label
        files = sorted(directory.rglob("*.swift"))
        if not files:
            problems.append(f"{label} has no Swift sources in {directory}")
        for path in files:
            for problem in sorted(violations(path.read_text(), label == "PIiOSCore")):
                problems.append(f"{path.relative_to(root)}: {problem}")
    if problems:
        for problem in problems:
            print(f"iOS architecture violation: {problem}", file=sys.stderr)
        return 1
    print("iOS architecture boundaries passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
