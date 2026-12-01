#!/usr/bin/env python3
"""Build the project documentation and serve it through the real MCP runtime."""

from __future__ import annotations

import json
import os
import platform
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "test/integration"))
import test_agent_workflow as workflow  # noqa: E402

REVISIONS = workflow.REVISIONS
INDEX = "opc-docs"
MODEL_DIR = Path(os.environ.get(
    "OPC_MODEL_DIRECTORY") or ROOT / "assets/models/all-MiniLM-L6-v2")


def default_binary_path(name: str) -> Path:
    machine = platform.machine().lower()
    if platform.system() == "Darwin":
        cpu = "aarch64" if machine in {"arm64", "aarch64"} else machine
        target = f"{cpu}-darwin"
    elif platform.system() == "Linux":
        target = f"{machine}-linux"
    else:
        target = f"{machine}-{platform.system().lower()}"
    mode = os.environ.get("BUILD_MODE") or "Release"
    return ROOT / "out/fpc" / target / mode / name


def binary_path(environment_name: str, executable_name: str) -> Path:
    value = os.environ.get(environment_name)
    if value:
        if value == executable_name:
            located = shutil.which(value)
            if located:
                return Path(located)
            return default_binary_path(executable_name)
        candidate = Path(value)
        if candidate.is_file():
            return candidate
        located = shutil.which(value)
        return Path(located) if located else candidate
    return default_binary_path(executable_name)


class ProjectDocumentationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.app = binary_path("OPC_MCP_BINARY", "opc-mcp")
        cls.pack = binary_path("OPC_PACK_BINARY", "opc-pack")
        cls.config = ROOT / "config/project-docs.build.json"
        for path, description in (
            (cls.app, "opc-mcp executable"),
            (cls.pack, "opc-pack executable"),
            (cls.config, "project documentation build configuration"),
            (MODEL_DIR, "pinned MiniLM model asset directory"),
        ):
            if not path.exists():
                raise AssertionError(f"Required {description} is missing: {path}")
        cls.model_manifest = ROOT / "build/dependencies/model-assets.json"
        if not cls.model_manifest.is_file():
            raise AssertionError(f"Required model asset manifest is missing: {cls.model_manifest}")
        cls.environment = os.environ.copy()
        cls.environment["OPC_MODEL_ASSETS_MANIFEST_PATH"] = str(cls.model_manifest)
        onnx_path = os.environ.get("OPC_ONNXRUNTIME_LIBRARY_PATH")
        if not onnx_path:
            if platform.system() == "Darwin":
                pattern = "libonnxruntime.*.dylib"
            else:
                pattern = "libonnxruntime.so*"
            candidates = sorted((ROOT / "third_party/onnxruntime/lib").glob(pattern))
            if not candidates:
                raise AssertionError("Pinned ONNX Runtime library is missing under "
                                     "third_party/onnxruntime/lib")
            onnx_path = str(candidates[-1])
        cls.environment["OPC_ONNXRUNTIME_LIBRARY_PATH"] = onnx_path
        sqlite_library = os.environ.get("OPC_SQLITE_LIBRARY_PATH") or os.environ.get("SQLITE_LIBRARY_PATH")
        if not sqlite_library:
            located = subprocess.run([str(ROOT / "tools/native-library-path.sh"), "sqlite"],
                cwd=ROOT, env=cls.environment, capture_output=True, text=True, timeout=10)
            if located.returncode:
                raise AssertionError("SQLite library path is not configured:\n" + located.stderr)
            sqlite_library = located.stdout.strip()
        cls.environment["OPC_SQLITE_LIBRARY_PATH"] = sqlite_library
        for key in ("HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY"):
            cls.environment[key] = "http://127.0.0.1:9"
        cls.environment["NO_PROXY"] = "127.0.0.1,localhost"
        cls.environment.pop("http_proxy", None)
        cls.environment.pop("https_proxy", None)
        cls.temp = tempfile.TemporaryDirectory(prefix="opc-project-docs-",
            dir=os.environ.get("OPC_PROJECT_DOCS_TMPDIR",
                               str(Path(tempfile.gettempdir()).resolve())))
        cls.addClassCleanup(cls.temp.cleanup)
        cls.base = Path(cls.temp.name)
        cls.bundle = cls.base / "bundle"
        build = subprocess.run(
            [str(cls.pack), "build", "--config", str(cls.config),
             "--output", str(cls.bundle)],
            cwd=ROOT, env=cls.environment, capture_output=True, text=True,
            timeout=900)
        if build.returncode:
            raise AssertionError(
                "Project documentation bundle build failed:\n" + build.stdout + build.stderr)
        if not (cls.bundle / "manifest.json").is_file():
            raise AssertionError("Bundle build completed without manifest.json")
        cls.manifest = json.loads((cls.bundle / "manifest.json").read_text(encoding="utf-8"))
        cls.bundle_digest = cls.manifest["bundle_digest"]

        verified = subprocess.run(
            [str(cls.pack), "verify", str(cls.bundle)],
            cwd=ROOT, env=cls.environment, capture_output=True, text=True,
            timeout=180)
        if verified.returncode:
            raise AssertionError(
                "Built project documentation bundle failed verification:\n" +
                verified.stdout + verified.stderr)

        configured = subprocess.run(
            [str(cls.pack), "runtime-config", "--bundle", str(cls.bundle),
             "--model-directory", str(MODEL_DIR)],
            cwd=ROOT, env=cls.environment, capture_output=True, text=True,
            timeout=180)
        if configured.returncode:
            raise AssertionError(
                "Runtime configuration generation failed:\n" +
                configured.stdout + configured.stderr)
        cls.runtime_config = cls.base / "runtime.json"
        cls.runtime_config.write_text(configured.stdout, encoding="utf-8")
        runtime = json.loads(configured.stdout)
        indexes = runtime.get("indexes", [])
        if len(indexes) != 1 or indexes[0].get("name") != INDEX:
            raise AssertionError(
                f"Build config must produce one {INDEX!r} index; found "
                f"{[item.get('name') for item in indexes]!r}")
        if indexes[0].get("expected_bundle_digest") != cls.bundle_digest:
            raise AssertionError("Generated runtime config does not pin the built bundle digest")
        cls.expected_documents = {
            str(path.relative_to(ROOT / "doc"))
            for path in (ROOT / "doc").rglob("*.md") if path.is_file()
        }

    def client(self) -> workflow.StdioClient:
        registry = json.loads((ROOT / ".mcp.json").read_text(encoding="utf-8"))
        server = registry["mcpServers"]["opc-docs"]
        command = server["command"]
        arguments = server.get("args", [])
        if not isinstance(command, str) or not isinstance(arguments, list):
            raise AssertionError(".mcp.json opc-docs command or args are invalid")
        environment = self.environment.copy()
        environment.update(server.get("env", {}))
        environment["OPC_MCP_BINARY"] = str(self.app.resolve())
        environment["OPC_RUNTIME_CONFIG"] = str(self.runtime_config.resolve())
        return workflow.StdioClient(
            [command, *arguments], environment)

    @staticmethod
    def tool_value(response: dict) -> dict:
        result = response["result"]
        if result.get("isError"):
            raise AssertionError(f"MCP tool returned an error: {result}")
        if "structuredContent" in result:
            return result["structuredContent"]
        return json.loads(result["content"][0]["text"])

    def invoke(self, client: workflow.StdioClient, revision: str,
               name: str, arguments: dict, request_id: int) -> dict:
        client.send(workflow.tool_call(name, arguments, revision, request_id))
        return self.tool_value(client.read(timeout=90))

    def check_docs(self, revision: str) -> None:
        client = self.client()
        try:
            if revision == "2025-11-25":
                client.send(workflow.rpc("initialize", {
                    "protocolVersion": revision, "capabilities": {},
                    "clientInfo": {"name": "opc-docs-test", "version": "1"}},
                    revision=revision))
                initialized = client.read()
                self.assertEqual(revision, initialized["result"]["protocolVersion"])
                client.send(workflow.rpc("notifications/initialized",
                    request_id=None, revision=revision))
            else:
                client.send(workflow.rpc("server/discover", revision=revision))
                discovered = client.read()
                self.assertIn(revision, discovered["result"]["supportedVersions"])
            listing = self.invoke(client, revision, "list_indexes", {}, 10)
            index_info = next((item for item in listing["indexes"]
                               if item["index"] == INDEX), None)
            self.assertIsNotNone(index_info)
            self.assertEqual(len(self.expected_documents), index_info["document_count"])
            self.assertEqual(self.bundle_digest, index_info["bundle_digest"])
            self.assertIn("text", index_info["available_modes"])
            self.assertIn("hybrid", index_info["available_modes"])

            root_text = (ROOT / "doc/README.md").read_text(encoding="utf-8")
            root = self.invoke(client, revision, "fetch_root_document", {"index": INDEX}, 11)
            self.assertEqual("README.md", root["name"])
            self.assertEqual(root_text, root["text"])
            self.assertEqual(self.bundle_digest, root["bundle_digest"])

            for request_id, directory in enumerate(("functional/", "technical/", "usage/"), 12):
                with self.subTest(revision=revision, directory=directory):
                    document = self.invoke(client, revision, "fetch_document",
                        {"index": INDEX, "name": directory}, request_id)
                    expected_name = directory + "README.md"
                    self.assertEqual(expected_name, document["name"])
                    self.assertEqual(
                        (ROOT / "doc" / expected_name).read_text(encoding="utf-8"),
                        document["text"])
                    self.assertEqual(self.bundle_digest, document["bundle_digest"])

            metadata = self.invoke(client, revision, "front_matter",
                {"index": INDEX, "name": "README.md"}, 15)
            self.assertEqual("present", metadata["status"])
            self.assertEqual(
                "LGPL-2.1-only WITH Independent-modules-exception",
                metadata["front_matter"]["license"])

            for request_id, mode in ((16, "text"), (18, "hybrid")):
                result = self.invoke(client, revision, "search", {
                    "index": INDEX,
                    "query": "immutable",
                    "mode": mode,
                    "top_n": 5,
                }, request_id)
                self.assertEqual(self.bundle_digest, result["bundle_digest"])
                self.assertTrue(result["hits"], f"{mode} search returned no documentation hits")
                hit = result["hits"][0]
                self.assertIn(hit["name"], self.expected_documents)
                chunk = self.invoke(client, revision, "get_chunk", {
                    "index": INDEX,
                    "bundle_digest": self.bundle_digest,
                    "chunk_id": hit["chunk_id"],
                }, request_id + 1)
                self.assertEqual(hit["chunk_id"], chunk["chunk_id"])
                self.assertEqual(hit["source_id"], chunk["source_id"])
                self.assertEqual(hit["name"], chunk["name"])
                self.assertEqual(self.bundle_digest, chunk["bundle_digest"])
                self.assertTrue(chunk["text"])
        finally:
            self.assertEqual(0, client.close())

    def test_project_documentation_corpus_on_both_protocol_revisions(self) -> None:
        for revision in REVISIONS:
            with self.subTest(revision=revision):
                self.check_docs(revision)


if __name__ == "__main__":
    unittest.main(verbosity=2)
