#!/usr/bin/env python3
"""Copy the app's Swift sources and add the @MainActor that Swift 6.2 infers.

The Xcode project builds with SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor, a
Swift 6.2 setting (SE-0466). With it, every declaration in the module that is
not marked otherwise is @MainActor. Swift 6.1 does not have the setting, so
this script writes the attribute out:

  * every struct, class, enum, protocol and extension, at any nesting level;
  * every top-level func, var and let.

These are left as they are, to match what Swift 6.2 does:

  * a declaration that is already `nonisolated`, already has a global actor
    (`@MainActor`, `@SomethingActor`) or is an `actor`;
  * a struct, class or enum that conforms to `Sendable`;
  * anything nested inside one of the types above or a `nonisolated`
    extension.

Usage: add-default-mainactor.py <source dir> <output dir>
The Debug/ folder is skipped: it is compiled only in DEBUG builds.
"""
import os
import re
import shutil
import sys

ATTR = r"@[\w.]+(?:\([^()]*(?:\([^()]*\)[^()]*)*\))?"
MODS = r"(?:(?:public|private|fileprivate|internal|package|open|final|indirect|nonisolated(?:\(unsafe\))?)\s+)*"

TYPE_DECL = re.compile(
    rf"^(?P<indent>\s*)(?P<attrs>(?:{ATTR}\s+)*)(?P<mods>{MODS})"
    r"(?P<kw>struct|class|enum|protocol|extension)\s+(?P<name>[A-Za-z_][\w.]*)"
)
TOP_DECL = re.compile(
    rf"^(?P<indent>)(?P<attrs>(?:{ATTR}\s+)*)(?P<mods>{MODS})(?P<kw>func|var|let)\s"
)
NOT_TYPE_NAMES = {"func", "var", "let", "subscript", "init", "deinit", "case", "static"}
ATTR_ONLY_LINE = re.compile(rf"^\s*(?:{ATTR}\s*)+$")
ACTOR_ATTR = re.compile(r"@(?:\w+\.)?\w*Actor\b")
SENDABLE = re.compile(r"\bSendable\b")
STRING_LITERAL = re.compile(r'"(?:\\.|[^"\\])*"')


def brace_delta(line: str) -> int:
    """Net `{` minus `}` in a line, outside string literals and comments."""
    code = STRING_LITERAL.sub('""', line).split("//", 1)[0]
    return code.count("{") - code.count("}")


def transform(text: str) -> tuple[str, int]:
    out = []
    added = 0
    in_block_comment = False
    in_multiline_string = False
    pending_attrs = ""  # attribute-only lines just above the current line
    depth = 0           # brace depth at the start of the current line
    contexts = []       # (depth inside the body, body is nonisolated)
    pending_body = None  # isolation of the next body opened, after a type line

    for line in text.split("\n"):
        stripped = line.strip()

        if in_block_comment:
            if "*/" in stripped:
                in_block_comment = False
            out.append(line)
            continue
        if in_multiline_string:
            if stripped.count('"""') % 2 == 1:
                in_multiline_string = False
            out.append(line)
            continue
        if stripped.startswith("/*") and "*/" not in stripped:
            in_block_comment = True
            out.append(line)
            continue
        if stripped.count('"""') % 2 == 1:
            in_multiline_string = True
            out.append(line)
            continue
        if not stripped or stripped.startswith("//"):
            out.append(line)
            continue
        if ATTR_ONLY_LINE.match(line):
            pending_attrs += " " + stripped
            out.append(line)
            continue

        inside_nonisolated = bool(contexts) and contexts[-1][1]
        match = TYPE_DECL.match(line)
        if match and match.group("name") in NOT_TYPE_NAMES:
            match = None
        is_type = match is not None
        if match is None and depth == 0:
            match = TOP_DECL.match(line)

        if match:
            attrs = pending_attrs + " " + match.group("attrs")
            explicit_actor = bool(ACTOR_ATTR.search(attrs))
            nonisolated = (
                "nonisolated" in match.group("mods")
                or (inside_nonisolated and not explicit_actor)
                or (match.group("kw") in ("struct", "class", "enum")
                    and not explicit_actor
                    and SENDABLE.search(line[match.end():].split("{", 1)[0]) is not None)
            )
            if not nonisolated and not explicit_actor:
                indent = match.group("indent")
                line = indent + "@MainActor " + line[len(indent):]
                added += 1
            if is_type:
                pending_body = nonisolated

        delta = brace_delta(line)
        if delta > 0:
            if pending_body is not None:
                contexts.append((depth + 1, pending_body))
                pending_body = None
            depth += delta
        elif delta < 0:
            depth += delta
            while contexts and contexts[-1][0] > depth:
                contexts.pop()

        pending_attrs = ""
        out.append(line)

    return "\n".join(out), added


def main() -> None:
    source, output = sys.argv[1], sys.argv[2]
    if os.path.exists(output):
        shutil.rmtree(output)
    total = 0
    for root, dirs, files in os.walk(source):
        dirs[:] = sorted(d for d in dirs if d != "Debug")
        for name in sorted(files):
            if not name.endswith(".swift"):
                continue
            src = os.path.join(root, name)
            dst = os.path.join(output, os.path.relpath(src, source))
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            with open(src, encoding="utf-8") as f:
                text, added = transform(f.read())
            with open(dst, "w", encoding="utf-8") as f:
                f.write(text)
            total += added
    print(f"added @MainActor to {total} declarations")


if __name__ == "__main__":
    main()
