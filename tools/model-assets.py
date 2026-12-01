#!/usr/bin/env python3
"""Check or stage local embedding assets without network access."""

import argparse
import hashlib
import json
import os
import re
import shutil
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
MANIFEST = ROOT / "build/dependencies/model-assets.json"
TARGET = ROOT / "assets/models/all-MiniLM-L6-v2"
DEFAULT_SOURCE = Path.home() / ".cache/clarity/models/all-MiniLM-L6-v2"


def load_manifest() -> dict:
    lock = (ROOT / "deps.lock").read_text(encoding="utf-8")
    block = re.search(r"(?m)^embedding_model:\n((?:^  .*\n)*)", lock)
    pinned = re.search(r"(?m)^  manifest_sha256: ([0-9a-f]{64})$",
                       block.group(1) if block else "")
    digest = hashlib.sha256(MANIFEST.read_bytes()).hexdigest()
    if pinned is None or digest != pinned.group(1):
        raise ValueError("model asset manifest digest does not match deps.lock")
    manifest = json.loads(MANIFEST.read_text(encoding="utf-8"))
    if manifest.get("inference_batch_policy") != "single_sample":
        raise ValueError("model profile inference batch policy is not pinned")
    oracle = manifest.get("test_oracle", {})
    if oracle != {
        "numpy": "2.4.4",
        "onnxruntime": "1.24.4",
        "tokenizers": "0.22.2",
        "inference_batch_policy": "single_sample",
    }:
        raise ValueError("local model oracle package pins differ from the manifest")
    return manifest


def check_files(folder: Path, manifest: dict) -> None:
    for item in (manifest["model"], manifest["tokenizer"]):
        path = folder / item["path"]
        if not path.is_file() or path.is_symlink():
            raise ValueError(f"asset file is missing or is a symlink: {path}")
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        size = path.stat().st_size
        if digest != item["sha256"] or size != item["size_bytes"]:
            raise ValueError(f"asset does not match the manifest: {path}")


def prepare(source: Path, manifest: dict) -> None:
    source = source.resolve()
    if source == TARGET.resolve():
        check_files(TARGET, manifest)
        return
    check_files(source, manifest)
    TARGET.parent.mkdir(parents=True, exist_ok=True)
    temporary = Path(tempfile.mkdtemp(prefix=".all-MiniLM-L6-v2-", dir=TARGET.parent))
    backup = TARGET.parent / f".all-MiniLM-L6-v2.previous-{os.getpid()}"
    try:
        for item in (manifest["model"], manifest["tokenizer"]):
            shutil.copyfile(source / item["path"], temporary / item["path"])
        check_files(temporary, manifest)
        if backup.exists():
            shutil.rmtree(backup)
        if TARGET.exists():
            if TARGET.is_symlink() or not TARGET.is_dir():
                raise ValueError(f"asset destination is not a directory: {TARGET}")
            os.replace(TARGET, backup)
        try:
            os.replace(temporary, TARGET)
        except BaseException:
            if backup.exists() and not TARGET.exists():
                os.replace(backup, TARGET)
            raise
        if backup.exists():
            shutil.rmtree(backup)
    finally:
        if temporary.exists():
            shutil.rmtree(temporary)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("prepare", "check"))
    parser.add_argument("--source", type=Path,
                        default=Path(os.environ.get("MODEL_ASSET_SOURCE", DEFAULT_SOURCE)))
    args = parser.parse_args()
    manifest = load_manifest()
    try:
        if args.mode == "prepare":
            prepare(args.source, manifest)
            folder = TARGET
        else:
            folder = TARGET
            check_files(folder, manifest)
    except (OSError, ValueError, json.JSONDecodeError) as error:
        parser.error(str(error))
    print(f"Model and tokenizer assets match {MANIFEST.relative_to(ROOT)}.")
    print(f"Asset directory: {folder}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
