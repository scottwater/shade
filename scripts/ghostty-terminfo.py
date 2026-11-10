#!/usr/bin/env python3
"""Print Ghostty's terminfo source, read from a Ghostty checkout.

Usage: scripts/ghostty-terminfo.py GHOSTTY_SOURCE_DIR > ghostty.terminfo

Ghostty generates its terminfo at build time from src/terminfo/ghostty.zig,
which needs zig. This reads the capability list from that file and writes the
same text Source.encode() writes, so update-ghostty-resources.sh can refresh
the terminfo without a zig toolchain. Any capability line it can't parse is an
error, so a format change upstream fails loudly instead of dropping entries.
"""

import re
import sys
from pathlib import Path

STRING_LIT = r'"((?:[^"\\]|\\.)*)"'
CAPABILITY = re.compile(
    r'^\s*\.\{\s*\.name\s*=\s*' + STRING_LIT +
    r'\s*,\s*\.value\s*=\s*\.\{\s*\.(boolean|canceled|numeric|string)\s*=\s*' +
    r'(\{\}|\d+|' + STRING_LIT + r')\s*\}\s*\}\s*,\s*$'
)
ESCAPES = {"\\": "\\", '"': '"', "'": "'", "n": "\n", "r": "\r", "t": "\t"}


def unescape(lit):
    """Decode a Zig string literal body."""
    out, i = [], 0
    while i < len(lit):
        c = lit[i]
        if c != "\\":
            out.append(c)
            i += 1
            continue
        nxt = lit[i + 1]
        if nxt in ESCAPES:
            out.append(ESCAPES[nxt])
            i += 2
        elif nxt == "x":
            out.append(chr(int(lit[i + 2:i + 4], 16)))
            i += 4
        elif nxt == "u":
            end = lit.index("}", i)
            out.append(chr(int(lit[i + 3:end], 16)))
            i = end + 1
        else:
            raise ValueError(f"unknown escape \\{nxt} in {lit!r}")
    return "".join(out)


def strip_comment(line):
    """Drop a trailing // comment that isn't inside a string literal."""
    in_str = False
    i = 0
    while i < len(line):
        c = line[i]
        if in_str:
            if c == "\\":
                i += 2
                continue
            if c == '"':
                in_str = False
        elif c == '"':
            in_str = True
        elif line.startswith("//", i):
            return line[:i]
        i += 1
    return line


def block(lines, start_marker):
    """Lines inside the `&.{ ... }` block that opens on the line containing start_marker."""
    start = next(i for i, l in enumerate(lines) if start_marker in l)
    depth, body = 0, []
    for line in lines[start:]:
        code = strip_comment(line)
        depth += code.count("{") - code.count("}")
        body.append(code)
        if depth == 0:
            return body[1:-1]
    raise ValueError(f"unterminated block after {start_marker!r}")


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__.strip().splitlines()[2])
    path = Path(sys.argv[1]) / "src/terminfo/ghostty.zig"
    lines = path.read_text().splitlines()

    names = []
    for line in block(lines, ".names = &.{"):
        line = line.strip()
        if not line:
            continue
        m = re.fullmatch(STRING_LIT + r"\s*,", line)
        if not m:
            raise ValueError(f"unparsed name line: {line!r}")
        names.append(unescape(m.group(1)))

    out = ["|".join(names) + ","]
    for line in block(lines, ".capabilities = &.{"):
        if not line.strip():
            continue
        m = CAPABILITY.match(line)
        if not m:
            raise ValueError(f"unparsed capability line: {line.strip()!r}")
        name, kind, raw, string = unescape(m.group(1)), m.group(2), m.group(3), m.group(4)
        if kind == "boolean":
            out.append(f"\t{name},")
        elif kind == "canceled":
            out.append(f"\t{name}@,")
        elif kind == "numeric":
            out.append(f"\t{name}#{int(raw)},")
        else:
            out.append(f"\t{name}={unescape(string)},")

    if not names or len(out) < 2:
        raise ValueError(f"no terminfo entry found in {path}")
    sys.stdout.write("\n".join(out) + "\n")


if __name__ == "__main__":
    main()
