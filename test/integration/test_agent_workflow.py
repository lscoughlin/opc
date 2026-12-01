#!/usr/bin/env python3
"""Run MCP tool calls against the packaged service process."""

from __future__ import annotations

import copy
import hashlib
import http.client
import json
import os
from pathlib import Path
import re
import shutil
import socket
import ssl
import subprocess
import tempfile
import time
import unittest
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[2]
REVISIONS = ("2025-11-25", "2026-07-28")
MAX_RESPONSE = 8 * 1024 * 1024
ENVELOPE_RESERVE = 66560


def digest(path: Path) -> str:
    value = hashlib.sha256()
    with path.open("rb") as stream:
        for part in iter(lambda: stream.read(1024 * 1024), b""):
            value.update(part)
    return value.hexdigest()


def tree_digests(path: Path) -> dict[str, str]:
    return {str(item.relative_to(path)): digest(item)
            for item in sorted(path.rglob("*")) if item.is_file()}


def make_read_only(path: Path) -> None:
    for item in sorted(path.rglob("*"), key=lambda value: len(value.parts), reverse=True):
        item.chmod(0o444 if item.is_file() else 0o555)
    path.chmod(0o555)


def rpc(method: str, params: dict | None = None, request_id: int | None = 1,
        revision: str = "2025-11-25") -> dict:
    frame = {"jsonrpc": "2.0", "method": method}
    if request_id is not None:
        frame["id"] = request_id
    values = dict(params or {})
    if revision == "2026-07-28":
        values["_meta"] = {
            "io.modelcontextprotocol/protocolVersion": revision,
            "io.modelcontextprotocol/clientCapabilities": {},
            "io.modelcontextprotocol/clientInfo": {"name": "opc-e2e", "version": "1"},
        }
    frame["params"] = values
    return frame


def tool_call(name: str, arguments: dict, revision: str,
              request_id: int = 1) -> dict:
    return rpc("tools/call", {"name": name, "arguments": arguments},
               request_id, revision)


class StdioClient:
    def __init__(self, command: list[str], environment: dict[str, str]):
        self.error_file = tempfile.TemporaryFile()
        self.process = subprocess.Popen(command, cwd=ROOT, env=environment,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self.error_file,
            bufsize=0)
        self.pending = b""

    def send(self, value: dict) -> None:
        assert self.process.stdin is not None
        self.process.stdin.write(json.dumps(value, ensure_ascii=False).encode() + b"\n")
        self.process.stdin.flush()

    def read(self, timeout: float = 20) -> dict:
        import select
        assert self.process.stdout is not None
        limit = time.monotonic() + timeout
        while b"\n" not in self.pending:
            remaining = limit - time.monotonic()
            if remaining <= 0 or not select.select([self.process.stdout], [], [], remaining)[0]:
                raise AssertionError("MCP process did not return a complete frame")
            part = os.read(self.process.stdout.fileno(), 65536)
            if not part:
                raise AssertionError("MCP process closed stdout before a response")
            self.pending += part
        line, self.pending = self.pending.split(b"\n", 1)
        return json.loads(line)

    def close(self, signal_process: bool = False) -> int:
        if self.process.poll() is None:
            if signal_process:
                self.process.terminate()
            elif self.process.stdin and not self.process.stdin.closed:
                self.process.stdin.close()
            return_code = self.process.wait(timeout=15)
        else:
            return_code = self.process.returncode
        self.error_file.seek(0)
        self.stderr = self.error_file.read().decode(errors="replace")
        self.error_file.close()
        self.stdout_tail = b""
        if self.process.stdout and not self.process.stdout.closed:
            self.stdout_tail = self.process.stdout.read()
        for stream in (self.process.stdin, self.process.stdout):
            if stream and not stream.closed:
                stream.close()
        return return_code

    def kill(self) -> None:
        if self.process.poll() is None:
            self.process.kill()
            self.process.wait(timeout=5)
        self.error_file.close()


class HttpClient:
    def __init__(self, command: list[str], environment: dict[str, str], port: int,
                 certificate_directory: Path):
        self.port = port
        self.context = ssl.create_default_context(cafile=str(certificate_directory / "ca.pem"))
        self.context.load_cert_chain(certificate_directory / "client.crt",
                                     certificate_directory / "client.key")
        self.error_file = tempfile.TemporaryFile()
        self.process = subprocess.Popen(command, cwd=ROOT, env=environment,
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
            stderr=self.error_file, bufsize=0)
        self.session_id: str | None = None
        self.wait_ready()

    def wait_ready(self) -> None:
        deadline = time.monotonic() + 25
        while time.monotonic() < deadline:
            if self.process.poll() is not None:
                raise AssertionError("HTTP service exited during startup: " + self.stderr())
            try:
                ready = True
                for route in ("/live", "/ready"):
                    connection = http.client.HTTPSConnection("127.0.0.1", self.port,
                        timeout=1, context=self.context)
                    connection.request("GET", route)
                    response = connection.getresponse()
                    body = response.read()
                    connection.close()
                    ready = ready and response.status == 200 and json.loads(body).get("status") == "ok"
                if ready:
                    return
            except (OSError, ValueError):
                pass
            time.sleep(0.1)
        raise AssertionError("HTTP service readiness timed out: " + self.stderr())

    def stderr(self) -> str:
        self.error_file.seek(0)
        return self.error_file.read().decode(errors="replace")

    def request(self, frame: dict | None, revision: str,
                method: str = "POST") -> tuple[int, dict, dict | None]:
        headers = {"Accept": "application/json, text/event-stream",
                   "Content-Type": "application/json",
                   "MCP-Protocol-Version": revision}
        if frame is not None and revision == "2026-07-28":
            headers["Mcp-Method"] = frame["method"]
            if frame["method"] == "tools/call":
                headers["Mcp-Name"] = frame["params"]["name"]
        if self.session_id:
            headers["Mcp-Session-Id"] = self.session_id
        body = json.dumps(frame, ensure_ascii=False).encode() if frame else b""
        connection = http.client.HTTPSConnection("127.0.0.1", self.port,
            timeout=30, context=self.context)
        connection.request(method, "/mcp", body=body, headers=headers)
        response = connection.getresponse()
        result_headers = {key.lower(): value for key, value in response.getheaders()}
        if response.getheader("Mcp-Session-Id"):
            self.session_id = response.getheader("Mcp-Session-Id")
        payload = response.read()
        connection.close()
        if result_headers.get("content-type", "").startswith("text/event-stream"):
            data_lines = [line[5:].strip() for line in payload.splitlines()
                          if line.startswith(b"data:")]
            payload = data_lines[0].encode() if len(data_lines) == 1 else b""
        parsed = json.loads(payload) if payload else None
        return response.status, result_headers, parsed

    def close(self) -> int:
        if self.process.poll() is None:
            self.process.terminate()
        return_code = self.process.wait(timeout=15)
        self.error_file.close()
        return return_code


class EndToEndWorkflowTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.app = Path(os.environ.get("OPC_MCP_BINARY", ROOT / "out/fpc/aarch64-darwin/Debug/opc-mcp"))
        cls.pack = Path(os.environ.get("OPC_PACK_BINARY", ROOT / "out/fpc/aarch64-darwin/Debug/opc-pack"))
        cls.model_source = Path(os.environ.get("OPC_MODEL_DIRECTORY", ROOT / "assets/models/all-MiniLM-L6-v2"))
        if not cls.app.is_file() or not cls.pack.is_file() or not cls.model_source.is_dir():
            raise unittest.SkipTest("S18 requires built opc-mcp, opc-pack, and pinned model assets")
        cls.temp = tempfile.TemporaryDirectory(prefix="opc-s18-",
            dir=os.environ.get("OPC_S18_TMPDIR", "/private/tmp"))
        cls.base = Path(cls.temp.name)
        cls.source_main = cls.base / "source-main"
        shutil.copytree(ROOT / "test/fixtures/corpus", cls.source_main)
        root_readme = cls.source_main / "README.md"
        root_readme.write_text(root_readme.read_text(encoding="utf-8") +
            "\nThe [navigation chain](navigation/start.md) is fetchable.\n"
            "The [llm fallback document](llm-only/) is fetchable.\n"
            "Metadata cases: [empty](metadata/empty.md), "
            "[absent](metadata/absent.md), [invalid](metadata/invalid.md).\n",
            encoding="utf-8")
        cls.source_fallback = cls.base / "source-fallback"
        cls.source_fallback.mkdir()
        shutil.copytree(cls.source_main / "profiles/llm-fallback",
                        cls.source_fallback / "llm", dirs_exist_ok=True)
        shutil.copytree(cls.source_main / "profiles/no-root",
                        cls.source_fallback / "guide", dirs_exist_ok=True)

        cls.model_directory = cls.base / "model"
        shutil.copytree(cls.model_source, cls.model_directory)
        cls.model_runtime = cls.base / "onnxruntime.dylib"
        runtime = Path(os.environ.get("OPC_ONNXRUNTIME_LIBRARY_PATH",
            ROOT / "third_party/onnxruntime/lib/libonnxruntime.1.24.4.dylib"))
        shutil.copy2(runtime, cls.model_runtime)
        make_read_only(cls.model_directory)
        cls.model_runtime.chmod(0o444)
        cls.certificates = cls.base / "http-certificates"
        cls.certificates.mkdir()
        cls.create_http_certificates(cls.certificates)

        cls.build_config = cls.base / "build.json"
        build_template = json.loads((ROOT / "test/fixtures/contracts/config/build-v1.json").read_text())
        profile = copy.deepcopy(build_template["embedding_profiles"][0])
        profile.update({
            "batch_size": 64, "id": "minilm-pinned", "dimensions": 384,
            "maximum_sequence_length": 512,
            "model_id": "Xenova/all-MiniLM-L6-v2:quantized@da5f6eac91a9596269707e15ec694e50e25a0d14",
            "model_sha256": "afdb6f1a0e45b715d0bb9b11772f032c399babd23bfc31fed1c170afc848bdb1",
            "normalization": "l2", "token_limit": 512,
            "tokenizer_family": "wordpiece",
            "tokenizer_id": "wordpiece-sha256:07eced375cec144d27c900241f3e339478dec958f92fddbc551f295c992038a3",
            "tokenizer_sha256": "07eced375cec144d27c900241f3e339478dec958f92fddbc551f295c992038a3",
            "unicode_normalization": "NFC", "unicode_version": "18.0.0",
            "inference_batch_policy": "single_sample"})
        profile["model_file"] = str(cls.model_directory / "model_quantized.onnx")
        profile["tokenizer_file"] = str(cls.model_directory / "vocab.txt")
        profile["model_id"] = "Xenova/all-MiniLM-L6-v2:quantized@da5f6eac91a9596269707e15ec694e50e25a0d14"
        profile["tokenizer_id"] = "wordpiece-sha256:07eced375cec144d27c900241f3e339478dec958f92fddbc551f295c992038a3"
        profile["unicode_normalization"] = "NFC"
        profile["unicode_version"] = "18.0.0"
        profile["special_tokens"] = {"pad": "[PAD]", "unk": "[UNK]", "cls": "[CLS]", "sep": "[SEP]", "mask": "[MASK]"}
        build_template["embedding_profiles"] = [profile]
        main = copy.deepcopy(build_template["corpora"][0])
        main.update(name="workflow", output_directory=str(cls.base / "bundle-main"),
                    revision="opc-s18-fixture-1", embedding_profile_id=profile["id"],
                    related_docs_base="repository_root")
        main["source_roots"] = [{"path": str(cls.source_main), "logical_prefix": ""}]
        main["documents"] = {"include": ["**/*.md", "**/*.txt"], "exclude": [],
                             "linked_documents": "transitive", "optional_sources": [],
                             "symlink_policy": "reject"}
        main["search"] = {"include": ["**/*.md"],
                          "exclude": ["navigation/**", "metadata/**", "profiles/**"]}
        main["aliases"] = {"quickstart.md": "docs/guide.md"}
        main["vector_index"] = {"profile": "exact"}

        fallback = copy.deepcopy(main)
        fallback.update(name="fallback", output_directory=str(cls.base / "bundle-fallback"),
                        revision="opc-s18-fallback-1")
        fallback["source_roots"] = [
            {"path": str(cls.source_fallback / "llm"), "logical_prefix": ""},
            {"path": str(cls.source_fallback / "guide"), "logical_prefix": ""}]
        fallback["search"] = {"include": ["**/*.md"], "exclude": []}
        fallback["aliases"] = {}
        build_template["corpora"] = [main, fallback]
        cls.build_config.write_text(json.dumps(build_template, indent=2), encoding="utf-8")
        environment = cls.environment()
        built = subprocess.run([str(cls.pack), "build", "--config", str(cls.build_config)],
            cwd=ROOT, env=environment, capture_output=True, text=True, timeout=900)
        if built.returncode:
            raise AssertionError("fixture package build failed:\n" + built.stdout + built.stderr)

        cls.main_bundle = cls.base / "bundle-main"
        cls.fallback_bundle = cls.base / "bundle-fallback"
        make_read_only(cls.main_bundle)
        make_read_only(cls.fallback_bundle)
        cls.main_manifest = json.loads((cls.main_bundle / "manifest.json").read_text())
        cls.fallback_manifest = json.loads((cls.fallback_bundle / "manifest.json").read_text())
        cls.main_expected = {
            "README.md": (cls.source_main / "README.md").read_text(encoding="utf-8"),
            "docs/guide.md": (cls.source_main / "docs/guide.md").read_text(encoding="utf-8"),
            "navigation/start.md": (cls.source_main / "navigation/start.md").read_text(encoding="utf-8"),
            "navigation/middle.md": (cls.source_main / "navigation/middle.md").read_text(encoding="utf-8"),
        }
        cls.main_digest = cls.main_manifest["bundle_digest"]
        cls.fallback_digest = cls.fallback_manifest["bundle_digest"]
        cls.main_chunk = cls.first_chunk(cls.main_bundle)
        cls.main_before = tree_digests(cls.main_bundle)
        cls.fallback_before = tree_digests(cls.fallback_bundle)
        cls.model_before = tree_digests(cls.model_directory)
        cls.runtime_before = digest(cls.model_runtime)
        cls.runtime_config = cls.base / "runtime.json"
        cls.write_runtime_config(cls.runtime_config, cls.main_bundle,
            cls.main_digest, cls.fallback_bundle, cls.fallback_digest)

        shutil.rmtree(cls.source_main)
        shutil.rmtree(cls.source_fallback)
        if cls.source_main.exists() or cls.source_fallback.exists():
            raise AssertionError("source fixtures remain available after packaging")

    @classmethod
    def tearDownClass(cls) -> None:
        if hasattr(cls, "temp"):
            for item in cls.base.rglob("*"):
                if item.is_dir(): item.chmod(0o755)
            cls.base.chmod(0o755)
            cls.temp.cleanup()

    @classmethod
    def environment(cls) -> dict[str, str]:
        environment = os.environ.copy()
        environment["OPC_MODEL_ASSETS_MANIFEST_PATH"] = str(ROOT / "build/dependencies/model-assets.json")
        environment["OPC_ONNXRUNTIME_LIBRARY_PATH"] = str(cls.model_runtime) if hasattr(cls, "model_runtime") else os.environ.get("OPC_ONNXRUNTIME_LIBRARY_PATH", "")
        environment.setdefault("OPC_SQLITE_LIBRARY_PATH", os.environ.get("SQLITE_LIBRARY_PATH", ""))
        environment["HTTP_PROXY"] = "http://127.0.0.1:9"
        environment["HTTPS_PROXY"] = "http://127.0.0.1:9"
        environment["ALL_PROXY"] = "http://127.0.0.1:9"
        environment["NO_PROXY"] = "127.0.0.1,localhost"
        environment.pop("http_proxy", None); environment.pop("https_proxy", None)
        return environment

    @classmethod
    def create_http_certificates(cls, directory: Path) -> None:
        commands = [
            ["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
             "-keyout", str(directory / "ca.key"), "-out", str(directory / "ca.pem"),
             "-days", "2", "-subj", "/CN=opc-s18-ca",
             "-addext", "basicConstraints=critical,CA:TRUE"],
            ["openssl", "req", "-newkey", "rsa:2048", "-nodes",
             "-keyout", str(directory / "server.key"), "-out", str(directory / "server.csr"),
             "-subj", "/CN=127.0.0.1"],
            ["openssl", "req", "-newkey", "rsa:2048", "-nodes",
             "-keyout", str(directory / "client.key"), "-out", str(directory / "client.csr"),
             "-subj", "/CN=opc-s18-client"],
        ]
        for command in commands:
            subprocess.run(command, check=True, capture_output=True, timeout=20)
        server_extensions = directory / "server.ext"
        server_extensions.write_text(
            "subjectAltName=IP:127.0.0.1,DNS:localhost\n"
            "extendedKeyUsage=serverAuth\n", encoding="ascii")
        client_extensions = directory / "client.ext"
        client_extensions.write_text(
            "subjectAltName=URI:spiffe://opc/s18\n"
            "extendedKeyUsage=clientAuth\n", encoding="ascii")
        for name, extensions in (("server", server_extensions),
                                 ("client", client_extensions)):
            subprocess.run(["openssl", "x509", "-req", "-in", str(directory / f"{name}.csr"),
                "-CA", str(directory / "ca.pem"), "-CAkey", str(directory / "ca.key"),
                "-CAcreateserial", "-out", str(directory / f"{name}.crt"),
                "-days", "2", "-extfile", str(extensions)],
                check=True, capture_output=True, timeout=20)

    @classmethod
    def first_chunk(cls, bundle: Path) -> str:
        import sqlite3
        connection = sqlite3.connect(bundle / "documents.sqlite")
        try:
            return connection.execute("SELECT c.chunk_id FROM chunks c JOIN sources s USING(source_id) ORDER BY s.canonical_name,c.ordinal LIMIT 1").fetchone()[0]
        finally:
            connection.close()

    @classmethod
    def write_runtime_config(cls, path: Path, main: Path, main_digest: str,
                             fallback: Path, fallback_digest: str) -> None:
        value = {
            "schema_version": "opc.runtime/1", "transport": "stdio",
            "semantic_readiness": "required",
            "access_policy": {"mode": "private_network", "allowed_identities": []},
            "indexes": [
                {"name": "workflow", "bundle_directory": str(main),
                 "expected_bundle_digest": main_digest, "allowed": True},
                {"name": "fallback", "bundle_directory": str(fallback),
                 "expected_bundle_digest": fallback_digest, "allowed": True}],
            "models": [{"directory": str(cls.model_directory),
                "model_sha256": "afdb6f1a0e45b715d0bb9b11772f032c399babd23bfc31fed1c170afc848bdb1",
                "tokenizer_sha256": "07eced375cec144d27c900241f3e339478dec958f92fddbc551f295c992038a3"}],
            "limits": {"max_query_bytes": 8192, "max_input_json_bytes": 1048576,
                "max_response_json_bytes": MAX_RESPONSE, "max_in_flight": 8,
                "max_inference_in_flight": 2, "max_detached_sse": 4,
                "max_sse_queue_bytes": 8388640, "request_timeout_ms": 30000,
                "shutdown_drain_timeout_ms": 5000},
            "http": {"bind_address": "127.0.0.1", "port": 8765,
                "max_handlers": 16, "max_body_bytes": 1048576,
                "max_header_bytes": 16384,
                "origin_policy": "same_origin_or_absent"}}
        path.write_text(json.dumps(value, indent=2), encoding="utf-8")

    def make_stdio(self) -> StdioClient:
        return StdioClient([str(self.app), "--config", str(self.runtime_config),
            "--transport", "stdio"], self.environment())

    def make_http(self) -> HttpClient:
        try:
            with socket.socket() as value:
                value.bind(("127.0.0.1", 0)); port = value.getsockname()[1]
        except PermissionError as error:
            raise unittest.SkipTest("HTTP listener sockets are blocked in this environment") from error
        http_config = self.base / "runtime-http.json"
        self.write_runtime_config(http_config, self.main_bundle, self.main_digest,
            self.fallback_bundle, self.fallback_digest)
        value = json.loads(http_config.read_text(encoding="utf-8"))
        value["access_policy"] = {"mode": "mutual_tls",
            "allowed_identities": ["spiffe://opc/s18"]}
        value["http"]["tls"] = {
            "server_certificate_file": str(self.certificates / "server.crt"),
            "private_key_file": str(self.certificates / "server.key"),
            "client_ca_file": str(self.certificates / "ca.pem")}
        http_config.write_text(json.dumps(value, indent=2), encoding="utf-8")
        return HttpClient([str(self.app), "--config", str(http_config),
            "--transport", "http", "--listen", f"127.0.0.1:{port}"],
            self.environment(), port, self.certificates)

    def initialize_stdio(self, client: StdioClient, revision: str) -> int:
        if revision == "2025-11-25":
            client.send(rpc("initialize", {"protocolVersion": revision,
                "capabilities": {}, "clientInfo": {"name": "opc-s18", "version": "1"}}, revision=revision))
            reply = client.read()
            self.assertEqual(revision, reply["result"]["protocolVersion"])
            client.send(rpc("notifications/initialized", request_id=None, revision=revision))
            return 1
        client.send(rpc("server/discover", revision=revision))
        reply = client.read()
        self.assertIn(revision, reply["result"]["supportedVersions"])
        return 1

    def call_stdio(self, client: StdioClient, name: str, arguments: dict,
                   revision: str, request_id: int) -> dict:
        client.send(tool_call(name, arguments, revision, request_id))
        return client.read()

    def call_http(self, client: HttpClient, name: str, arguments: dict,
                  revision: str, request_id: int) -> dict:
        status, _, result = client.request(tool_call(name, arguments, revision, request_id), revision)
        self.assertEqual(200, status)
        return result

    def tool_value(self, response: dict) -> dict:
        result = response["result"]
        if result.get("isError"):
            return result["structuredContent"]
        if "structuredContent" in result:
            return result["structuredContent"]
        return json.loads(result["content"][0]["text"])

    def validate_schema(self, value: object, schema: dict,
                        root: dict | None = None) -> None:
        root = root or schema
        reference = schema.get("$ref")
        if reference:
            if not reference.startswith("#/$defs/"):
                raise AssertionError("unexpected external schema reference")
            schema = root["$defs"][reference.rsplit("/", 1)[1]]
        for child in schema.get("allOf", []):
            self.validate_schema(value, child, root)
        expected = schema.get("type")
        kinds = expected if isinstance(expected, list) else [expected]
        if expected is not None:
            valid = any((kind == "null" and value is None) or
                (kind == "object" and isinstance(value, dict)) or
                (kind == "array" and isinstance(value, list)) or
                (kind == "string" and isinstance(value, str)) or
                (kind == "integer" and isinstance(value, int) and not isinstance(value, bool)) or
                (kind == "number" and isinstance(value, (int, float)) and not isinstance(value, bool)) or
                (kind == "boolean" and isinstance(value, bool)) for kind in kinds)
            self.assertTrue(valid, f"expected schema type {expected}, got {type(value).__name__}")
        if "const" in schema:
            self.assertEqual(schema["const"], value)
        if "enum" in schema:
            self.assertIn(value, schema["enum"])
        if "pattern" in schema:
            self.assertRegex(value, schema["pattern"])
        if isinstance(value, dict):
            self.assertTrue(set(schema.get("required", ())) <= value.keys())
            properties = schema.get("properties", {})
            if schema.get("additionalProperties") is False:
                self.assertTrue(value.keys() <= properties.keys())
            for key, item in value.items():
                if key in properties:
                    self.validate_schema(item, properties[key], root)
        if isinstance(value, list) and "items" in schema:
            for item in value:
                self.validate_schema(item, schema["items"], root)
        condition = schema.get("if")
        if condition and isinstance(value, dict):
            matches = all(k in value for k in condition.get("required", []))
            for key, prop in condition.get("properties", {}).items():
                if "const" in prop and value.get(key) != prop["const"]:
                    matches = False
            if matches and schema.get("then"):
                self.validate_schema(value, schema["then"], root)

    def validate_tool_response(self, name: str, response: dict) -> None:
        result = response["result"]
        structured = result.get("structuredContent")
        if structured is None:
            structured = json.loads(result["content"][0]["text"])
        file_name = "error.schema.json" if result.get("isError") else name + ".output.schema.json"
        schema = json.loads((ROOT / "schemas/tools/v1" / file_name).read_text(encoding="utf-8"))
        self.validate_schema(structured, schema)
        try:
            import jsonschema
        except ImportError:
            return
        jsonschema.validate(structured, schema)

    def run_toolset(self, transport: str, revision: str) -> None:
        client = self.make_stdio() if transport == "stdio" else self.make_http()
        try:
            if transport == "stdio":
                self.initialize_stdio(client, revision)
                invoke = lambda name, args, rid: self.call_stdio(client, name, args, revision, rid)
            else:
                if revision == "2025-11-25":
                    status, _, initialized = client.request(rpc("initialize", {
                        "protocolVersion": revision, "capabilities": {},
                        "clientInfo": {"name": "opc-s18", "version": "1"}}, revision=revision), revision)
                    self.assertEqual(200, status)
                    self.assertEqual(revision, initialized["result"]["protocolVersion"])
                    status, _, _ = client.request(rpc("notifications/initialized", None,
                        None, revision), revision)
                    self.assertIn(status, (200, 202))
                invoke = lambda name, args, rid: self.call_http(client, name, args, revision, rid)

            if transport == "stdio":
                client.send(rpc("tools/list", revision=revision))
                listed = client.read()
            else:
                _, _, listed = client.request(rpc("tools/list", revision=revision), revision)
            tool_definitions = listed["result"]["tools"]
            self.assertEqual({"search", "list_indexes", "get_chunk", "fetch_document",
                "fetch_root_document", "front_matter"},
                {item["name"] for item in tool_definitions})
            for definition in tool_definitions:
                schema_path = ROOT / "schemas/tools/v1" / (definition["name"] + ".input.schema.json")
                self.assertEqual(json.loads(schema_path.read_text(encoding="utf-8")),
                                 definition["inputSchema"])

            raw_invoke = invoke
            def invoke(name: str, arguments: dict, request_id: int) -> dict:
                response = raw_invoke(name, arguments, request_id)
                self.validate_tool_response(name, response)
                return response

            list_reply = invoke("list_indexes", {}, 10)
            indexes = self.tool_value(list_reply)["indexes"]
            self.assertEqual({"workflow", "fallback"}, {item["index"] for item in indexes})
            self.assertEqual(self.main_digest, next(x for x in indexes if x["index"] == "workflow")["bundle_digest"])

            search_reply = invoke("search", {"index": "workflow", "query": "stable heading path",
                "top_n": 5, "mode": "text"}, 11)
            search_result = self.tool_value(search_reply)
            self.assertEqual(self.main_digest, search_result["bundle_digest"])
            self.assertTrue(search_result["hits"])

            chunk_reply = invoke("get_chunk", {"index": "workflow",
                "bundle_digest": self.main_digest, "chunk_id": self.main_chunk}, 12)
            chunk = self.tool_value(chunk_reply)
            self.assertEqual(self.main_digest, chunk["bundle_digest"])
            self.assertEqual(self.main_chunk, chunk["chunk_id"])
            self.assertTrue(chunk["text"])

            full = self.tool_value(invoke("fetch_document", {"index": "workflow",
                "name": "docs/guide.md", "bundle_digest": self.main_digest}, 13))
            self.assertEqual(self.main_digest, full["bundle_digest"])
            self.assertEqual(self.main_expected["docs/guide.md"], full["text"])

            alias = self.tool_value(invoke("fetch_document", {"index": "workflow",
                "name": "quickstart.md"}, 14))
            self.assertEqual(self.main_expected["docs/guide.md"], alias["text"])
            directory = self.tool_value(invoke("fetch_document", {"index": "workflow",
                "name": "/manuals/"}, 15))
            self.assertEqual("manuals/README.md", directory["name"])

            root = self.tool_value(invoke("fetch_root_document", {"index": "workflow"}, 16))
            self.assertEqual("README.md", root["name"])
            self.assertEqual(self.main_expected["README.md"], root["text"])
            fallback = self.tool_value(invoke("fetch_root_document", {"index": "fallback"}, 17))
            self.assertEqual("llm.txt", fallback["name"])

            metadata = self.tool_value(invoke("front_matter", {"index": "workflow",
                "name": "docs/guide.md"}, 18))
            self.assertEqual("present", metadata["status"])
            self.assertEqual("Guide", metadata["front_matter"]["title"])
            invalid = invoke("front_matter", {"index": "workflow",
                "name": "metadata/invalid.md"}, 19)
            self.assertTrue(invalid["result"]["isError"])
            self.assertEqual("front_matter_invalid", self.tool_value(invalid)["code"])

            navigation = self.tool_value(invoke("fetch_document", {"index": "workflow",
                "name": "navigation/start.md"}, 20))
            self.assertEqual(self.main_expected["navigation/start.md"], navigation["text"])
            self.assertTrue(any(ref["name"] == "navigation/middle.md" for ref in navigation["references"]))
            unsearchable = self.tool_value(invoke("search", {"index": "workflow",
                "query": "cycle back navigation fetchable", "path_prefix": "navigation",
                "mode": "text"}, 21))
            self.assertEqual([], unsearchable["hits"])

            wrong_digest = invoke("fetch_document", {"index": "workflow",
                "name": "docs/guide.md", "bundle_digest": "0" * 64}, 22)
            self.assertTrue(wrong_digest["result"]["isError"])
            self.assertEqual("bundle_version_unavailable", self.tool_value(wrong_digest)["code"])
            missing = invoke("fetch_document", {"index": "workflow", "name": "missing.md"}, 23)
            self.assertTrue(missing["result"]["isError"])
            self.assertEqual("document_not_found", self.tool_value(missing)["code"])
        finally:
            status = client.close()
            self.assertIn(status, (0, 124))

    def test_stdio_both_protocol_revisions(self) -> None:
        for revision in REVISIONS:
            with self.subTest(revision=revision): self.run_toolset("stdio", revision)

    def test_http_both_protocol_revisions(self) -> None:
        for revision in REVISIONS:
            with self.subTest(revision=revision): self.run_toolset("http", revision)

    def test_http_client_disconnect_does_not_stop_service(self) -> None:
        client = self.make_http()
        try:
            frame = tool_call("search", {"index": "workflow",
                "query": "stable heading path", "mode": "vector"},
                "2026-07-28", 81)
            body = json.dumps(frame).encode()
            wire = (b"POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                b"Accept: application/json, text/event-stream\r\n"
                b"Content-Type: application/json\r\n"
                b"MCP-Protocol-Version: 2026-07-28\r\n"
                b"Mcp-Method: tools/call\r\nMcp-Name: search\r\n"
                + f"Content-Length: {len(body)}\r\nConnection: close\r\n\r\n".encode()
                + body)
            context = ssl.create_default_context(cafile=str(self.certificates / "ca.pem"))
            context.load_cert_chain(self.certificates / "client.crt",
                                    self.certificates / "client.key")
            with socket.create_connection(("127.0.0.1", client.port), timeout=5) as raw:
                with context.wrap_socket(raw, server_hostname="127.0.0.1") as connection:
                    connection.sendall(wire)
                    connection.shutdown(socket.SHUT_RDWR)
            status, _, listed = client.request(rpc("tools/list", revision="2026-07-28"),
                "2026-07-28")
            self.assertEqual(200, status)
            self.assertEqual(6, len(listed["result"]["tools"]))
        finally:
            self.assertIn(client.close(), (0, 124))

    def test_http2_alpn_and_schema_request(self) -> None:
        curl = shutil.which("curl")
        if not curl:
            self.skipTest("curl is not available")
        client = self.make_http()
        try:
            frame = rpc("tools/list", revision="2026-07-28")
            request_body = json.dumps(frame, ensure_ascii=False).encode()
            body_file = self.base / "http2-response.json"
            command = [curl, "--silent", "--show-error", "--http2", "--noproxy", "*",
                "--cacert", str(self.certificates / "ca.pem"),
                "--cert", str(self.certificates / "client.crt"),
                "--key", str(self.certificates / "client.key"),
                "--header", "Accept: application/json, text/event-stream",
                "--header", "Content-Type: application/json",
                "--header", "MCP-Protocol-Version: 2026-07-28",
                "--header", "Mcp-Method: tools/list",
                "--data-binary", "@-", "--output", str(body_file),
                "--write-out", "%{http_version} %{http_code}",
                f"https://127.0.0.1:{client.port}/mcp"]
            completed = subprocess.run(command, input=request_body, capture_output=True,
                env=self.environment(), text=False, timeout=20)
            self.assertEqual(0, completed.returncode, completed.stderr.decode(errors="replace"))
            protocol, status = completed.stdout.decode().split()
            self.assertEqual("2", protocol)
            self.assertEqual("200", status)
            response = json.loads(body_file.read_text(encoding="utf-8"))
            self.assertEqual(6, len(response["result"]["tools"]))
        finally:
            self.assertIn(client.close(), (0, 124))

    def test_bundle_and_model_snapshots_are_unchanged(self) -> None:
        self.assertEqual(self.main_before, tree_digests(self.main_bundle))
        self.assertEqual(self.fallback_before, tree_digests(self.fallback_bundle))
        self.assertEqual(self.model_before, tree_digests(self.model_directory))
        self.assertEqual(self.runtime_before, digest(self.model_runtime))

    def test_corrupt_bundle_and_model_fail_startup(self) -> None:
        damaged_bundle = self.base / "damaged-bundle"
        shutil.copytree(self.main_bundle, damaged_bundle)
        payload = damaged_bundle / "vectors.f32"
        payload.chmod(0o644)
        payload.write_bytes(payload.read_bytes()[:-1] + bytes([payload.read_bytes()[-1] ^ 1]))
        config = self.base / "damaged-bundle-runtime.json"
        self.write_runtime_config(config, damaged_bundle, self.main_digest,
            self.fallback_bundle, self.fallback_digest)
        client = StdioClient([str(self.app), "--config", str(config), "--transport", "stdio"], self.environment())
        status = client.process.wait(timeout=30)
        client.error_file.seek(0); details = client.error_file.read().decode(errors="replace")
        client.error_file.close()
        for stream in (client.process.stdin, client.process.stdout):
            if stream and not stream.closed: stream.close()
        self.assertEqual(78, status)
        self.assertTrue(details)

        damaged_model = self.base / "damaged-model"
        shutil.copytree(self.model_directory, damaged_model)
        model = damaged_model / "vocab.txt"
        model.chmod(0o644)
        model.write_bytes(model.read_bytes() + b"drift")
        model.chmod(0o444)
        config = self.base / "damaged-model-runtime.json"
        self.write_runtime_config(config, self.main_bundle, self.main_digest,
            self.fallback_bundle, self.fallback_digest)
        value = json.loads(config.read_text())
        value["models"][0]["directory"] = str(damaged_model)
        config.write_text(json.dumps(value), encoding="utf-8")
        client = StdioClient([str(self.app), "--config", str(config), "--transport", "stdio"],
            self.environment())
        status = client.process.wait(timeout=30)
        client.error_file.seek(0); details = client.error_file.read().decode(errors="replace")
        client.error_file.close()
        for stream in (client.process.stdin, client.process.stdout):
            if stream and not stream.closed: stream.close()
        self.assertEqual(78, status)
        self.assertTrue(details)

    def test_sigterm_cancels_active_query_with_bounded_drain(self) -> None:
        client = self.make_stdio()
        self.initialize_stdio(client, "2025-11-25")
        query = "deterministic retrieval navigation " * 200
        client.send(tool_call("search", {"index": "workflow", "query": query,
            "mode": "vector", "top_n": 10}, "2025-11-25", 71))
        started = time.monotonic()
        status = client.close(signal_process=True)
        elapsed = time.monotonic() - started
        self.assertLess(elapsed, 12)
        self.assertIn(status, (0, 124))
        for line in client.stdout_tail.splitlines():
            json.loads(line)

    def test_request_cancellation_both_protocol_revisions(self) -> None:
        for revision in REVISIONS:
            with self.subTest(revision=revision):
                client = self.make_stdio()
                try:
                    self.initialize_stdio(client, revision)
                    query = "cancellation test passage " * 300
                    client.send(tool_call("search", {"index": "workflow",
                        "query": query, "mode": "vector", "top_n": 50}, revision, 83))
                    client.send(rpc("notifications/cancelled", {"requestId": 83},
                        request_id=None, revision=revision))
                    response = client.read(timeout=30)
                    self.assertTrue(response["result"]["isError"])
                    self.assertEqual("cancelled", self.tool_value(response)["code"])
                finally:
                    self.assertIn(client.close(), (0, 124))

    def test_sigterm_on_idle_stdio_with_input_open(self) -> None:
        client = self.make_stdio()
        self.initialize_stdio(client, "2025-11-25")
        started = time.monotonic()
        status = client.close(signal_process=True)
        self.assertLess(time.monotonic() - started, 12)
        self.assertEqual(0, status)
        self.assertEqual(b"", client.stdout_tail)

    def test_stdio_output_disconnect_is_bounded(self) -> None:
        error_file = tempfile.TemporaryFile()
        process = subprocess.Popen([str(self.app), "--config", str(self.runtime_config),
            "--transport", "stdio"], cwd=ROOT, env=self.environment(),
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=error_file,
            bufsize=0)
        try:
            deadline = time.monotonic() + 10
            while time.monotonic() < deadline:
                error_file.seek(0)
                if b"Runtime is ready." in error_file.read():
                    break
                if process.poll() is not None:
                    raise AssertionError("stdio process stopped before readiness")
                time.sleep(0.05)
            else:
                raise AssertionError("stdio readiness timed out")
            request = tool_call("list_indexes", {}, "2025-11-25", 91)
            process.stdin.write(json.dumps(request).encode() + b"\n")
            process.stdin.flush()
            process.stdout.close()
            self.assertEqual(74, process.wait(timeout=12))
        finally:
            if process.poll() is None:
                process.kill(); process.wait(timeout=5)
            if process.stdin and not process.stdin.closed: process.stdin.close()
            error_file.close()


if __name__ == "__main__":
    unittest.main(verbosity=2)
