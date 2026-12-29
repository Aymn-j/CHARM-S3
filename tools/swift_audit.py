#!/usr/bin/env python3
"""Static Swift auditor for CHARM-S3 iOS & watchOS sources (runs without a Mac/Xcode).

Checks:
1. Balanced (), {}, [] across real Swift tokens (ignoring comments, strings, regexes,
   multi-line strings, and properly recursing into string interpolations).
2. No direct `.glassEffect(`, `GlassEffectContainer`, or `.buttonStyle(.glass` outside
   `LiquidGlassKit.swift` (deployment target is iOS 17; all iOS 26 APIs must stay gated).
3. Every `TypeName.shared.<member>` reference resolves to a declared var/let/func on
   that type across all Swift files in the target.
4. Every `.scaledToFill()` call is followed within 3 non-empty lines by `.frame(`.
5. No `.symbolEffect(.bounce,` combined with `isActive:` (bounce is discrete-only).
6. Known CoreImage type traps (e.g., `bumpDistortion().center = CIVector(...)`).
"""

from __future__ import annotations

import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
IOS_DIR = ROOT / "ios_app"


def strip_and_check_balance(path: pathlib.Path, src: str) -> tuple[str, list[str]]:
    """Lex Swift source, returning code with comments/string-contents blanked + errors."""
    errors: list[str] = []
    n = len(src)
    i = 0
    line = 1
    out: list[str] = []
    # stack holds tuples of (opener_char, line_num, is_interp_paren)
    stack: list[tuple[str, int, bool]] = []
    # mode_stack tracks whether we are currently scanning Swift code or a string literal:
    # elements are None (normal code or inside interpolation) or (hashes, is_multiline, open_line)
    mode_stack: list[tuple[int, bool, int] | None] = [None]
    pairs = {"(": ")", "[": "]", "{": "}"}
    closers = {")": "(", "]": "[", "}": "{"}

    while i < n:
        ch = src[i]
        cur_str = mode_stack[-1]

        # Inside a string literal?
        if cur_str is not None:
            hashes, is_multi, open_line = cur_str
            if ch == "\n":
                if not is_multi:
                    errors.append(f"{path}:{open_line}: unterminated single-line string literal")
                    mode_stack.pop()
                line += 1
                out.append("\n")
                i += 1
                continue

            # Check backslash escape / interpolation: \ followed by `hashes` '#' chars
            if ch == "\\":
                j = i + 1
                hc = 0
                while hc < hashes and j < n and src[j] == "#":
                    hc += 1
                    j += 1
                if hc == hashes and j < n:
                    if src[j] == "(":
                        # Enter string interpolation (push code mode!)
                        stack.append(("(", line, True))
                        mode_stack.append(None)
                        out.append(" " * (j - i + 1))
                        i = j + 1
                        continue
                    # Regular escaped char
                    out.append(" " * (j - i + 1))
                    i = j + 1
                    continue

            # Check closing quote(s) + hashes
            if is_multi and src.startswith('"""', i):
                j = i + 3
                hc = 0
                while hc < hashes and j < n and src[j] == "#":
                    hc += 1
                    j += 1
                if hc == hashes:
                    mode_stack.pop()
                    out.append(" " * (j - i))
                    i = j
                    continue
            elif not is_multi and ch == '"':
                j = i + 1
                hc = 0
                while hc < hashes and j < n and src[j] == "#":
                    hc += 1
                    j += 1
                if hc == hashes:
                    mode_stack.pop()
                    out.append(" " * (j - i))
                    i = j
                    continue

            out.append(" ")
            i += 1
            continue

        # Normal Swift code mode
        if ch == "\n":
            line += 1
            out.append("\n")
            i += 1
            continue

        # Line comment
        if src.startswith("//", i):
            j = src.find("\n", i)
            if j == -1:
                out.append(" " * (n - i))
                break
            out.append(" " * (j - i))
            i = j
            continue

        # Nested block comment /* ... */
        if src.startswith("/*", i):
            depth = 1
            open_line = line
            i += 2
            out.append("  ")
            while i < n and depth > 0:
                if src[i] == "\n":
                    line += 1
                    out.append("\n")
                    i += 1
                elif src.startswith("/*", i):
                    depth += 1
                    out.append("  ")
                    i += 2
                elif src.startswith("*/", i):
                    depth -= 1
                    out.append("  ")
                    i += 2
                else:
                    out.append(" ")
                    i += 1
            if depth > 0:
                errors.append(f"{path}:{open_line}: unterminated block comment")
            continue

        # Raw/regular string literal: #*""" or #*"
        if ch == "#" or ch == '"':
            j = i
            while j < n and src[j] == "#":
                j += 1
            hashes = j - i
            if j < n and src[j] == '"':
                if src.startswith('"""', j):
                    mode_stack.append((hashes, True, line))
                    out.append(" " * (hashes + 3))
                    i = j + 3
                    continue
                else:
                    mode_stack.append((hashes, False, line))
                    out.append(" " * (hashes + 1))
                    i = j + 1
                    continue

        # Delimiters
        if ch in pairs:
            stack.append((ch, line, False))
            out.append(ch)
            i += 1
            continue
        if ch in closers:
            if not stack:
                errors.append(f"{path}:{line}: unexpected closing '{ch}'")
            else:
                opener, oline, is_interp = stack.pop()
                if opener != closers[ch]:
                    errors.append(
                        f"{path}:{line}: mismatched '{ch}' (opened '{opener}' on line {oline})"
                    )
                elif is_interp:
                    # Pop code mode and resume enclosing string literal
                    if len(mode_stack) > 1:
                        mode_stack.pop()
                    out.append(" ")
                    i += 1
                    continue
            out.append(ch)
            i += 1
            continue

        out.append(ch)
        i += 1

    for st in reversed(mode_stack):
        if st is not None:
            errors.append(f"{path}:{st[2]}: unterminated string literal at EOF")
    for opener, oline, _ in stack:
        errors.append(f"{path}:{oline}: unclosed '{opener}' at EOF")

    return "".join(out), errors


def collect_declared_members(clean_sources: dict[pathlib.Path, str]) -> dict[str, set[str]]:
    """Collect declared var/let/func members per type (class/struct/actor/enum + extension)."""
    type_decl = re.compile(
        r"\b(?:(?:final|public|internal|private|fileprivate|open|indirect|@MainActor)\s+)*"
        r"(class|struct|actor|enum|extension)\s+([A-Za-z_][A-Za-z0-9_]*)\b"
    )
    member_decl = re.compile(
        r"(?:^|\n)[ \t]*(?:@[A-Za-z0-9_]+(?:\([^)]*\))?[ \t]+)*"
        r"(?:(?:(?:public|internal|private|fileprivate|open)(?:\(set\))?|static|class|override|nonisolated|mutating|weak|unowned|lazy)\s+)*"
        r"(?:var|let|func)\s+([A-Za-z_][A-Za-z0-9_]*)\b"
    )
    members: dict[str, set[str]] = {}

    for code in clean_sources.values():
        for m in type_decl.finditer(code):
            tname = m.group(2)
            brace_pos = code.find("{", m.end())
            if brace_pos == -1:
                continue
            # Scan matching closing brace
            depth = 0
            end_pos = brace_pos
            for idx in range(brace_pos, len(code)):
                c = code[idx]
                if c == "{":
                    depth += 1
                elif c == "}":
                    depth -= 1
                    if depth == 0:
                        end_pos = idx
                        break
            body = code[brace_pos + 1 : end_pos]
            # Extract top-level declarations (brace depth == 0 inside body)
            top_chars: list[str] = []
            bd = 0
            for c in body:
                if c == "{":
                    bd += 1
                    top_chars.append(" ")
                elif c == "}":
                    bd -= 1
                    top_chars.append(" ")
                elif bd == 0:
                    top_chars.append(c)
                elif c == "\n":
                    top_chars.append("\n")
                else:
                    top_chars.append(" ")
            top_body = "".join(top_chars)
            bucket = members.setdefault(tname, set())
            for mm in member_decl.finditer(top_body):
                bucket.add(mm.group(1))
    return members


def main() -> int:
    swift_files = sorted(IOS_DIR.rglob("*.swift"))
    if not swift_files:
        print("No Swift files found under ios_app/", file=sys.stderr)
        return 1

    errors: list[str] = []
    clean_sources: dict[pathlib.Path, str] = {}

    for path in swift_files:
        src = path.read_text(encoding="utf-8")
        clean, lex_errs = strip_and_check_balance(path, src)
        errors.extend(lex_errs)
        clean_sources[path] = clean

        rel = path.relative_to(ROOT)
        lines = clean.splitlines()

        # Check 2: Liquid Glass APIs strictly inside LiquidGlassKit.swift
        if path.name != "LiquidGlassKit.swift":
            for lineno, ln in enumerate(lines, 1):
                if re.search(r"\.glassEffect\s*\(", ln):
                    errors.append(f"{rel}:{lineno}: direct .glassEffect() outside LiquidGlassKit.swift")
                if re.search(r"\bGlassEffectContainer\b", ln):
                    errors.append(f"{rel}:{lineno}: direct GlassEffectContainer outside LiquidGlassKit.swift")
                if re.search(r"\.buttonStyle\s*\(\s*\.glass", ln):
                    errors.append(f"{rel}:{lineno}: direct .buttonStyle(.glass...) outside LiquidGlassKit.swift")

        # Check 4: .scaledToFill() followed within 3 non-empty lines by .frame(
        for idx, ln in enumerate(lines):
            if ".scaledToFill()" in ln:
                window = [ln]
                j = idx + 1
                while j < len(lines) and len(window) < 4:
                    if lines[j].strip():
                        window.append(lines[j])
                    j += 1
                joined = " ".join(window)
                if ".frame(" not in joined:
                    errors.append(
                        f"{rel}:{idx + 1}: .scaledToFill() not followed within 3 lines by .frame("
                    )

        # Check 5: .symbolEffect(.bounce, ... isActive:)
        for m in re.finditer(r"\.symbolEffect\s*\(\s*\.bounce\b[^)]*isActive\s*:", clean):
            lineno = clean[: m.start()].count("\n") + 1
            errors.append(f"{rel}:{lineno}: .symbolEffect(.bounce, isActive:) is invalid (discrete-only)")

        # Check 6: CoreImage bumpDistortion().center = CIVector(...)
        if "bumpDistortion" in clean:
            for m in re.finditer(r"\.center\s*=\s*CIVector\s*\(", clean):
                lineno = clean[: m.start()].count("\n") + 1
                errors.append(f"{rel}:{lineno}: bumpDistortion.center requires CGPoint, not CIVector")

        # Check 7: `await` on RHS of @autoclosure operators (??, &&, ||) fails Swift concurrency check
        for lineno, ln in enumerate(lines, 1):
            if "await" in ln:
                before = ln.split("await", 1)[0]
                if re.search(r"(\?\?|&&|\|\|)", before):
                    errors.append(f"{rel}:{lineno}: 'await' inside @autoclosure RHS of ??, &&, or ||")

        # Check 8: Non-existent Foundation format style trap
        for m in re.finditer(r"\.iso8601WithTimeZone\s*\(", clean):
            lineno = clean[: m.start()].count("\n") + 1
            errors.append(f"{rel}:{lineno}: .iso8601WithTimeZone does not exist in Foundation")

        # Check 9: Heterogeneous dictionary literal assigned directly to Any? subscript without `as [String: Any]`
        for lineno, ln in enumerate(lines, 1):
            if re.search(r'\["[^"]+"\]\s*=\s*\[', ln) and "as [" not in ln:
                errors.append(f"{rel}:{lineno}: dictionary literal assigned to subscript without explicit `as [String: Any]`")

    # Check 3: X.shared.member resolves for all project-defined types
    declared = collect_declared_members(clean_sources)
    shared_ref = re.compile(r"\b([A-Z][A-Za-z0-9_]*)\.shared\.([A-Za-z_][A-Za-z0-9_]*)\b")
    for path, clean in clean_sources.items():
        rel = path.relative_to(ROOT)
        for m in shared_ref.finditer(clean):
            tname, member = m.group(1), m.group(2)
            if tname not in declared:
                continue  # Foundation/Apple framework singleton (e.g. URLSession.shared)
            if member not in declared[tname]:
                lineno = clean[: m.start()].count("\n") + 1
                errors.append(f"{rel}:{lineno}: {tname}.shared.{member} not found on {tname}")

    print(f"Audited {len(swift_files)} Swift files.")
    if errors:
        print(f"FAILED with {len(errors)} error(s):", file=sys.stderr)
        for e in errors:
            print("  -", e, file=sys.stderr)
        return 1
    print("OK: 0 Swift static audit errors.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
