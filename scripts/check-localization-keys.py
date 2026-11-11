#!/usr/bin/env python3
"""Check that localized string literals in Swift sources exist in their catalog.

Two catalogs, both hand-maintained:
  Meercast/Localizable.xcstrings                                   <- Meercast/**/*.swift
  MeercastKit/Sources/MeercastKit/Resources/Localizable.xcstrings  <- MeercastKit/Sources/**/*.swift

Failures (exit 1, one line each, file:line):
  - a checked call uses a key that is not in its catalog
  - a Kit call omits `bundle: .module` (it would look in the wrong bundle)
  - a catalog key matches no string literal at all in its target (stale)

Checked call shapes (the literal must be the first argument, written inline):
  Kit  (MeercastKit/Sources): String(localized: "…", bundle: .module), MeercastError(localized: "…")
  App  (Meercast/):           String(localized: "…"), Text("…"), Button("…"), Label("…", …),
                              Section("…"), ActionLabel(title: "…"), StatusRow(text: "…"),
                              .accessibilityLabel("…"), .accessibilityHint("…"), .navigationTitle("…")
Not checked as missing (data or not a plain literal): Text(verbatim:), variables, ternaries,
`a ?? "b"`, multi-line and raw literals. Their literals still count as references for stale keys.
"""

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

TARGETS = [
    {
        "name": "app",
        "catalog": ROOT / "Meercast/Localizable.xcstrings",
        "sources": ROOT / "Meercast",
        "contexts": [
            r"String\(\s*localized:$",
            r"\bText\($",
            r"\bButton\($",
            r"\bLabel\($",
            r"\bSection\($",
            r"\bActionLabel\(\s*title:$",
            r"\bStatusRow\(\s*text:$",
            r"\.accessibilityLabel\($",
            r"\.accessibilityHint\($",
            r"\.navigationTitle\($",
        ],
        "kit": False,
    },
    {
        "name": "kit",
        "catalog": ROOT / "MeercastKit/Sources/MeercastKit/Resources/Localizable.xcstrings",
        "sources": ROOT / "MeercastKit/Sources",
        "contexts": [r"String\(\s*localized:$", r"MeercastError\(\s*localized:$"],
        "kit": True,
    },
]

SPEC = r"%(?:\d+\$)?(?:@|l*[dfuxXs]|\.\d+f)"
ESCAPES = {"n": "\n", "t": "\t", "r": "\r", "0": "\0", '"': '"', "'": "'", "\\": "\\"}


class Literal:
    def __init__(self, pos, parts, skip):
        self.pos = pos  # offset of the opening quote
        self.end = pos
        self.parts = parts  # str for text, None for an interpolation
        self.skip = skip  # multi-line or raw: never checked for missing

    def regex(self):
        return re.compile("".join(SPEC if p is None else re.escape(p) for p in self.parts), re.S)

    def display(self):
        return "".join("\\(…)" if p is None else p for p in self.parts)


def lex(src):
    """Return every string literal in `src`, including ones nested in interpolations."""
    out = []
    n = len(src)

    def skip_comment(i):
        if src.startswith("//", i):
            j = src.find("\n", i)
            return n if j < 0 else j
        depth, i = 1, i + 2
        while i < n and depth:
            if src.startswith("/*", i):
                depth, i = depth + 1, i + 2
            elif src.startswith("*/", i):
                depth, i = depth - 1, i + 2
            else:
                i += 1
        return i

    def string(i, hashes, multiline):
        """Parse a literal whose opening quote(s) start at i. Return index after it."""
        start = i
        i += 3 if multiline else 1
        close = ('"""' if multiline else '"') + "#" * hashes
        parts, buf = [], []
        lit = Literal(start, parts, multiline or hashes > 0)
        out.append(lit)
        while i < n:
            if src.startswith(close, i):
                i += len(close)
                break
            c = src[i]
            if c == "\\" and src.startswith("\\" + "#" * hashes, i):
                j = i + 1 + hashes
                if src.startswith("(", j):
                    parts.append("".join(buf))
                    buf = []
                    parts.append(None)
                    i = code(j + 1, 1)
                    continue
                if hashes == 0 and j < n:
                    e = src[j]
                    if e == "u" and src.startswith("{", j + 1):
                        k = src.index("}", j)
                        buf.append(chr(int(src[j + 2 : k], 16)))
                        i = k + 1
                        continue
                    buf.append(ESCAPES.get(e, e))
                    i = j + 1
                    continue
            buf.append(c)
            i += 1
        parts.append("".join(buf))
        lit.end = i
        return i

    def code(i, depth):
        """Scan code from i until the paren depth drops to 0 (depth=None: whole file)."""
        while i < n:
            if src.startswith("//", i) or src.startswith("/*", i):
                i = skip_comment(i)
                continue
            c = src[i]
            if c == "#":
                j = i
                while j < n and src[j] == "#":
                    j += 1
                if j < n and src[j] == '"':
                    h = j - i
                    ml = src.startswith('"""', j)
                    i = string(j, h, ml)
                    continue
            if c == '"':
                i = string(i, 0, src.startswith('"""', i))
                continue
            if depth is not None:
                if c == "(":
                    depth += 1
                elif c == ")":
                    depth -= 1
                    if depth == 0:
                        return i + 1
            i += 1
        return i

    code(0, None)
    return out


def line_of(src, pos):
    return src.count("\n", 0, pos) + 1


def main():
    problems = []
    for t in TARGETS:
        catalog = json.loads(t["catalog"].read_text(encoding="utf-8"))["strings"]
        keys = list(catalog)
        referenced = set()
        contexts = [re.compile(c) for c in t["contexts"]]
        rel = lambda p: p.relative_to(ROOT)
        for path in sorted(t["sources"].rglob("*.swift")):
            src = path.read_text(encoding="utf-8")
            for lit in lex(src):
                rx = lit.regex()
                matches = [k for k in keys if rx.fullmatch(k)]
                referenced.update(matches)
                if lit.skip:
                    continue
                before = src[max(0, lit.pos - 200) : lit.pos].rstrip()
                if not any(c.search(before) for c in contexts):
                    continue
                where = f"{rel(path)}:{line_of(src, lit.pos)}"
                if not matches:
                    problems.append(
                        f'{where}: "{lit.display()}" is not in {rel(t["catalog"])}'
                    )
                is_string_localized = re.search(r"String\(\s*localized:$", before) is not None
                if t["kit"] and is_string_localized:
                    after = src[lit.end : lit.end + 200]
                    if not re.match(r"\s*(?:,\s*comment:[^,)]*)?,\s*bundle:\s*\.module", after):
                        problems.append(
                            f'{where}: String(localized: "{lit.display()}") in MeercastKit needs bundle: .module'
                        )
        for k in keys:
            if k not in referenced:
                problems.append(
                    f'{rel(t["catalog"])}: stale key "{k}" matches no string literal in {rel(t["sources"])}'
                )
    for p in problems:
        print(p)
    if problems:
        print(f"{len(problems)} localization problem(s)", file=sys.stderr)
        return 1
    print("localization keys OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
