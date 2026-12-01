#!/usr/bin/env python3
"""Write or check a deterministic file manifest for a prepared dependency tree."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import stat
import sys
from pathlib import Path


def tree_manifest(root: Path) -> bytes:
    records = []
    for directory, dirnames, filenames in os.walk(root, followlinks=False):
        base = Path(directory)
        dirnames[:] = sorted(name for name in dirnames if name != ".git")
        for name in sorted(dirnames + filenames):
            path = base / name
            relative = path.relative_to(root).as_posix()
            metadata = path.lstat()
            record = {"path": relative, "mode": stat.S_IMODE(metadata.st_mode)}
            if stat.S_ISLNK(metadata.st_mode):
                record["type"] = "symlink"
                record["target"] = os.readlink(path)
            elif stat.S_ISREG(metadata.st_mode):
                record["type"] = "file"
                record["sha256"] = hashlib.sha256(path.read_bytes()).hexdigest()
            else:
                continue
            records.append(record)
    records.sort(key=lambda item: item["path"])
    return (json.dumps(records, ensure_ascii=False, separators=(",", ":")) + "\n").encode("utf-8")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--write", type=Path)
    group.add_argument("--verify", type=Path)
    args = parser.parse_args()
    manifest = tree_manifest(args.root)
    digest = hashlib.sha256(manifest).hexdigest()
    if args.write:
        args.write.write_bytes(manifest)
    elif args.verify and args.verify.read_bytes() != manifest:
        print(f"tree manifest mismatch: {args.root}", file=sys.stderr)
        return 1
    print(digest)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
