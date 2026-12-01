"""Tests for safe and reproducible package metadata handling."""

import importlib.util
import hashlib
import json
from pathlib import Path
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "package_artifact", ROOT / "tools" / "package-artifact.py")
PACKAGE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(PACKAGE)


class PackageArtifactTests(unittest.TestCase):
    def test_target_parser_rejects_unknown_platforms(self):
        with self.assertRaises(SystemExit):
            PACKAGE.target_platform("x86_64-linx")
        with self.assertRaises(SystemExit):
            PACKAGE.target_platform("aarch64-darwin-extra")

    def test_linux_without_a_verified_runtime_pin_fails_explicitly(self):
        with self.assertRaises(SystemExit):
            PACKAGE.dependency_runtime_entry("x86_64-linux")

    def test_runtime_pin_rejects_parent_paths_and_bad_digests(self):
        valid = {"path": "libonnxruntime.dylib", "size_bytes": 10,
                 "sha256": "a" * 64}
        self.assertEqual(PACKAGE.validate_pin(valid, "test", "runtime"), valid)
        for path in ("../runtime.dylib", "/tmp/runtime.dylib", "dir/runtime.dylib"):
            with self.subTest(path=path), self.assertRaises(SystemExit):
                PACKAGE.validate_pin({**valid, "path": path}, "test", "runtime")
        with self.assertRaises(SystemExit):
            PACKAGE.validate_pin({**valid, "sha256": "A" * 64}, "test", "runtime")

    def test_model_manifest_must_match_lock_digest(self):
        with tempfile.TemporaryDirectory() as temporary:
            base = Path(temporary)
            manifest = base / "model-assets.json"
            data = b'{"schema":1,"model_id":"model","license":"Apache-2.0",' \
                   b'"model":{"path":"model.onnx","size_bytes":4,"sha256":"' + \
                   b"a" * 64 + b'"},"tokenizer":{"path":"vocab.txt",' \
                   b'"size_bytes":4,"sha256":"' + b"b" * 64 + b'"}}'
            manifest.write_bytes(data)
            lock = base / "deps.lock"
            lock.write_text("embedding_model:\n  manifest_sha256: " +
                            hashlib.sha256(data).hexdigest() + "\n")
            PACKAGE.read_model_manifest(manifest, lock)
            manifest.write_bytes(data + b" ")
            with self.assertRaises(SystemExit):
                PACKAGE.read_model_manifest(manifest, lock)

    def test_checked_in_darwin_pin_matches_platform_file(self):
        entry = PACKAGE.dependency_runtime_entry("aarch64-darwin")
        self.assertEqual(entry["path"], "libonnxruntime.1.24.4.dylib")
        libraries = PACKAGE.platform_runtime_libraries("aarch64-darwin")
        self.assertEqual([item["name"] for item in libraries],
                         ["SQLite", "OpenSSL", "OpenSSL Crypto"])

    def test_inventory_and_checksum_output_are_deterministic(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            (directory / "bin").mkdir()
            (directory / "bin" / "opc-mcp").write_bytes(b"service\n")
            (directory / "dependencies.json").write_text("{}\n")
            PACKAGE.inventory(directory, "runtime", "test-target")
            first_inventory = (directory / "inventory.json").read_bytes()
            first_checksums = (directory / "SHA256SUMS").read_bytes()
            PACKAGE.inventory(directory, "runtime", "test-target")
            self.assertEqual((directory / "inventory.json").read_bytes(), first_inventory)
            self.assertEqual((directory / "SHA256SUMS").read_bytes(), first_checksums)
            parsed = json.loads(first_inventory)
            self.assertEqual([item["path"] for item in parsed["files"]],
                             ["bin/opc-mcp", "dependencies.json"])


if __name__ == "__main__":
    unittest.main()
