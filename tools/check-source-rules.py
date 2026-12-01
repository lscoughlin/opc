#!/usr/bin/env python3
"""Check repository source and document rules from AGENTS.md.

Requires PyYAML 6.0.3. This checker validates front matter syntax and selected
repository fields. It does not check Simplified Technical English or Pascal
method length.
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

try:
    import yaml
except ImportError as error:
    raise SystemExit(
        "PyYAML is required; install tools/check-source-rules-requirements.txt"
    ) from error


LICENSE = "LGPL-2.1-only WITH Independent-modules-exception"
COPYRIGHT = re.compile(r"^Copyright \d{4} Liam Seamus Coughlin$")
PAS_EXTENSIONS = {".pas", ".pp", ".lpr"}
PASCAL_INCLUDE_START = re.compile(
    r"^(?:\{\$|\{\*\*|"
    r"(?:unit|program|library|package|interface|implementation|uses|type|"
    r"const|var|threadvar|procedure|function|operator|begin|end|class|record|"
    r"object|resourcestring)\b)",
    re.IGNORECASE,
)


def fail(errors: list[str], path: Path, message: str) -> None:
    errors.append(f"{path}: {message}")


def check_front_matter(path: Path, text: str, errors: list[str], pascal: bool) -> None:
    lines = text.splitlines()
    if pascal:
        if not lines or lines[0] != "{**":
            fail(errors, path, "line 1 must be {**")
            return
        lines = lines[1:]

    if not lines or lines[0] != "---":
        fail(errors, path, "front matter must start with ---")
        return
    try:
        close = lines.index("---", 1)
    except ValueError:
        fail(errors, path, "front matter has no closing ---")
        return

    if len(lines) < 3 or not re.match(r"^license\s*:", lines[1]):
        fail(errors, path, "license must be on line 2 of front matter")
    if pascal and (close + 1 >= len(lines) or lines[close + 1] != "}"):
        fail(errors, path, "the closing } must follow the front matter directly")

    source = "\n".join(lines[1:close])
    try:
        values = yaml.safe_load(source)
    except yaml.YAMLError as error:
        fail(errors, path, f"front matter is not valid YAML: {error.__class__.__name__}")
        return

    if not isinstance(values, dict):
        fail(errors, path, "front matter must be a YAML mapping")
        return
    if not isinstance(values.get("license"), str):
        fail(errors, path, "license must be a YAML string")
    elif values["license"] != LICENSE:
        fail(errors, path, f"license must be {LICENSE}")
    copyright = values.get("copyright")
    if not isinstance(copyright, str):
        fail(errors, path, "copyright must be a YAML string")
    elif not COPYRIGHT.fullmatch(copyright):
        fail(errors, path, "copyright must name Liam Seamus Coughlin and a year")


def check_pascal_source(path: Path, text: str, errors: list[str]) -> None:
    if len(text.splitlines()) >= 1000:
        fail(errors, path, "Pascal file must be shorter than 1000 lines")
    check_front_matter(path, text, errors, pascal=True)


def is_pascal_include(text: str) -> bool:
    """Return true when an .inc file starts with a Pascal construct."""
    for line in text.splitlines():
        stripped = line.lstrip()
        if not stripped:
            continue
        if PASCAL_INCLUDE_START.match(stripped):
            return True
        if stripped.startswith(("//", "(*", "{")):
            continue
        return False
    return False


def check_document(path: Path, text: str, errors: list[str]) -> None:
    check_front_matter(path, text, errors, pascal=False)
    if re.search(r"\bplan/", text, re.IGNORECASE):
        fail(errors, path, "documentation must not refer to plan/")


def check_store_writer_imports(root: Path, errors: list[str]) -> None:
    """Keep the build-only SQLite writer out of serving and shared code."""
    uses_pattern = re.compile(r"\buses\b(.*?);", re.IGNORECASE | re.DOTALL)
    writer_pattern = re.compile(r"\bOpc\.Store\.SQLite\.Writer\b", re.IGNORECASE)
    allowed_apps = {Path("apps/opc-pack.lpr")}
    for base in (root / "apps", root / "src", root / "test"):
        if not base.exists():
            continue
        for path in sorted(base.rglob("*")):
            if not path.is_file() or path.suffix.lower() not in PAS_EXTENSIONS:
                continue
            text = path.read_text(encoding="utf-8")
            imported = any(writer_pattern.search(match.group(1))
                           for match in uses_pattern.finditer(text))
            relative = path.relative_to(root)
            allowed_test = relative.parts[:2] in (("test", "store"), ("test", "bundle"), ("test", "pack"))
            allowed_builder = relative.parts[:2] == ("src", "pack")
            if imported and relative not in allowed_apps and not allowed_test and not allowed_builder:
                fail(errors, relative,
                     "SQLite writer unit is restricted to opc-pack, pack units, and artifact tests")


def check_architecture_imports(root: Path, errors: list[str]) -> None:
    """Keep request handlers independent from storage and transport internals."""
    uses_pattern = re.compile(r"\buses\b(.*?);", re.IGNORECASE | re.DOTALL)
    unit_pattern = re.compile(r"(?<![\w])([A-Za-z][\w]*(?:\.[A-Za-z][\w]*)*)")
    forbidden_mcp = re.compile(
        r"^Opc\.(?:Store|Vector|Embed|Ingest|Bundle|Transport)(?:\.|$)",
        re.IGNORECASE,
    )
    private_http = re.compile(
        r"^Opc\.(?:Core|Retrieval)\.Http(?:\.(?:Private|Internal)|Private|Internal)(?:\.|$)",
        re.IGNORECASE,
    )
    build_only = re.compile(r"^Opc\.(?:Ingest|Pack)(?:\.|$)", re.IGNORECASE)
    serving = ("mcp", "core", "retrieval", "runtime", "bundle", "transport", "vector", "embed")
    for base in (root / "src" / name for name in serving):
        if not base.exists():
            continue
        for path in sorted(base.rglob("*")):
            if not path.is_file() or path.suffix.lower() not in PAS_EXTENSIONS:
                continue
            text = path.read_text(encoding="utf-8")
            relative = path.relative_to(root)
            for match in uses_pattern.finditer(text):
                for unit in unit_pattern.findall(match.group(1)):
                    denied = (relative.parts[:2] == ("src", "mcp") and
                              forbidden_mcp.match(unit)) or private_http.match(unit) or build_only.match(unit)
                    if denied:
                        fail(errors, relative,
                             f"unit import {unit} violates the runtime dependency boundary")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    args = parser.parse_args()
    root = args.root.resolve()
    errors: list[str] = []

    for base in (root / "apps", root / "src", root / "test", root / "native"):
        if not base.exists():
            continue
        for path in sorted(base.rglob("*")):
            if not path.is_file():
                continue
            suffix = path.suffix.lower()
            if suffix not in PAS_EXTENSIONS and suffix != ".inc":
                continue
            text = path.read_text(encoding="utf-8")
            if suffix in PAS_EXTENSIONS or is_pascal_include(text):
                check_pascal_source(path.relative_to(root), text, errors)

    check_store_writer_imports(root, errors)
    check_architecture_imports(root, errors)

    docs = root / "doc"
    if docs.exists():
        for path in sorted(docs.rglob("*.md")):
            check_document(path.relative_to(root), path.read_text(encoding="utf-8"), errors)

    if errors:
        print("Source rule check failed:", file=sys.stderr)
        print("\n".join(f"- {error}" for error in errors), file=sys.stderr)
        return 1
    print("Source and document rules pass.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
