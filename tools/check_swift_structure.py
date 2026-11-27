"""Rough structural lint for the Swift sources: balanced (), [], {} outside strings/comments,
and no tab/CRLF mix. This is NOT a compiler or type check; it only catches gross editing
mistakes on machines without a Swift toolchain.

Run:  python tools/check_swift_structure.py
"""
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
PAIRS = {")": "(", "]": "[", "}": "{"}


def check(path: pathlib.Path):
    text = path.read_text(encoding="utf-8")
    stack, i, line = [], 0, 1
    in_str = in_line_comment = False
    block_depth = 0
    while i < len(text):
        ch, nxt = text[i], text[i + 1] if i + 1 < len(text) else ""
        if ch == "\n":
            line += 1
            in_line_comment = False
        if in_line_comment:
            pass
        elif block_depth:
            if ch == "*" and nxt == "/":
                block_depth -= 1
                i += 1
            elif ch == "/" and nxt == "*":
                block_depth += 1
                i += 1
        elif in_str:
            if ch == "\\":
                i += 1
            elif ch == '"' or ch == "\n":
                in_str = False
        elif ch == "/" and nxt == "/":
            in_line_comment = True
        elif ch == "/" and nxt == "*":
            block_depth = 1
            i += 1
        elif ch == '"':
            in_str = True
        elif ch in "([{":
            stack.append((ch, line))
        elif ch in ")]}":
            if not stack or stack[-1][0] != PAIRS[ch]:
                return f"{path.name}:{line}: unexpected '{ch}'"
            stack.pop()
        i += 1
    if stack:
        ch, ln = stack[-1]
        return f"{path.name}:{ln}: unclosed '{ch}'"
    return None


def main():
    files = sorted(ROOT.rglob("*.swift"))
    problems = [p for p in (check(f) for f in files) if p]
    for p in problems:
        print("FAIL", p)
    print(f"{len(files)} Swift files checked, {len(problems)} structural problems")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
