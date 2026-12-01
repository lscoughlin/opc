#!/usr/bin/env python3
"""Stage a manifest-verified local dependency tree in third_party."""

import argparse
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("source", type=Path)
parser.add_argument("destination", type=Path)
parser.add_argument("manifest", type=Path)
args = parser.parse_args()
workspace = Path(__file__).resolve().parent.parent
source = args.source.resolve()
destination = args.destination.absolute()
target_root = workspace / "third_party"
if destination.parent != target_root or destination.name in ("", ".", ".."):
    raise SystemExit("destination must be one direct child of workspace third_party")
if destination.is_symlink():
    raise SystemExit("destination cannot be a symlink")
if source == destination.resolve() if destination.exists() else False:
    raise SystemExit(0)
if source == destination or source in destination.parents or destination in source.parents:
    raise SystemExit("source and destination cannot contain each other")
if not source.is_dir():
    raise SystemExit(f"source directory does not exist: {source}")

checker = workspace / "tools/hash-tree.py"
def verify(path: Path) -> None:
    subprocess.run([sys.executable, str(checker), str(path), "--verify", str(args.manifest)],
                   check=True, stdout=subprocess.DEVNULL)

verify(source)
target_root.mkdir(parents=True, exist_ok=True)
temporary = Path(tempfile.mkdtemp(prefix=f".{destination.name}.stage-", dir=target_root))
backup = target_root / f".{destination.name}.previous-{os.getpid()}"
try:
    temporary.rmdir()
    shutil.copytree(source, temporary, symlinks=True,
                    ignore=shutil.ignore_patterns(".git"))
    verify(temporary)
    if backup.exists():
        shutil.rmtree(backup)
    if destination.exists():
        os.replace(destination, backup)
    try:
        os.replace(temporary, destination)
    except BaseException:
        if backup.exists() and not destination.exists():
            os.replace(backup, destination)
        raise
    if backup.exists():
        shutil.rmtree(backup)
except BaseException:
    if temporary.exists():
        shutil.rmtree(temporary)
    raise
