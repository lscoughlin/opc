"""Tests for pinned tool versions and safe dependency staging."""

import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]


def wrapper(path: Path, text: str) -> None:
    path.write_text("#!/bin/sh\nprintf '%s\\n' '" + text + "'\n")
    path.chmod(0o755)


class ToolchainAndStagingTests(unittest.TestCase):
    def test_toolchain_accepts_locked_versions_and_rejects_wrong_fpc(self):
        with tempfile.TemporaryDirectory() as temporary:
            base = Path(temporary)
            fpc = base / "fpc"
            lazbuild = base / "lazbuild"
            wrapper(fpc, "Free Pascal Compiler version 3.2.4-rc2 [2026/08/26] for aarch64")
            wrapper(lazbuild, "4.0")
            env = dict(os.environ, FPC=str(fpc), LAZBUILD=str(lazbuild))
            self.assertEqual(subprocess.run([ROOT / "tools/check-toolchain.sh", "all"], env=env).returncode, 0)
            wrapper(fpc, "Free Pascal Compiler version 3.2.2 [2024/01/01] for aarch64")
            result = subprocess.run([ROOT / "tools/check-toolchain.sh", "fpc"], env=env,
                                    capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("FPC version mismatch", result.stderr)

    def test_stage_tree_keeps_existing_source_on_bad_manifest_and_rejects_recursion(self):
        with tempfile.TemporaryDirectory(dir=ROOT / "third_party") as temporary:
            base = Path(temporary)
            source = base / "source"
            source.mkdir()
            (source / "value.txt").write_text("locked\n")
            manifest = base / "manifest.json"
            subprocess.run([sys.executable, ROOT / "tools/hash-tree.py", source,
                            "--write", manifest], check=True, capture_output=True)
            destination = ROOT / "third_party" / f"stage-test-{os.getpid()}"
            destination.mkdir()
            (destination / "keep.txt").write_text("good\n")
            try:
                (source / "value.txt").write_text("tampered\n")
                result = subprocess.run([sys.executable, ROOT / "tools/stage-tree.py",
                                         source, destination, manifest], capture_output=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual((destination / "keep.txt").read_text(), "good\n")
                result = subprocess.run([sys.executable, ROOT / "tools/stage-tree.py",
                                         ROOT / "third_party", destination, manifest],
                                        capture_output=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual((destination / "keep.txt").read_text(), "good\n")
            finally:
                import shutil
                shutil.rmtree(destination, ignore_errors=True)


if __name__ == "__main__":
    unittest.main()
