"""Live HTTP/1.1 and HTTP/2 checks with the independent curl client."""
import contextlib
import json
import os
from pathlib import Path
import selectors
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
FIXTURE = os.environ.get("OPC_HTTP_FIXTURE", str(ROOT / "out/fpc/aarch64-darwin/Debug/opc-http-fixture"))


@contextlib.contextmanager
def server(*options):
    with tempfile.TemporaryFile() as errors:
        process = subprocess.Popen([FIXTURE, *options], cwd=ROOT, stdin=subprocess.PIPE,
                                   stdout=subprocess.PIPE, stderr=errors)
        try:
            with selectors.DefaultSelector() as selector:
                selector.register(process.stdout, selectors.EVENT_READ)
                if not selector.select(15):
                    raise AssertionError("HTTP fixture did not report a port")
                line = process.stdout.readline()
            if not line:
                errors.seek(0)
                raise AssertionError("HTTP fixture failed: " + errors.read().decode(errors="replace"))
            yield f"http://127.0.0.1:{json.loads(line)['port']}/mcp"
        finally:
            if process.poll() is None:
                try:
                    process.communicate(b"stop\n", timeout=10)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.communicate()
            else:
                process.communicate()


def call(url, request, revision, http2=False, session=None, method="POST"):
    with tempfile.TemporaryDirectory() as directory:
        headers_path = Path(directory) / "headers"
        body_path = Path(directory) / "body"
        command = ["curl", "--silent", "--show-error", "--max-time", "10",
                   "--http2-prior-knowledge" if http2 else "--http1.1",
                   "--request", method, "--dump-header", str(headers_path),
                   "--output", str(body_path), "--write-out", "%{http_version} %{http_code}",
                   "--header", "Accept: application/json, text/event-stream",
                   "--header", "Content-Type: application/json",
                   "--header", f"MCP-Protocol-Version: {revision}"]
        if session:
            command += ["--header", f"Mcp-Session-Id: {session}"]
        if revision == "2026-07-28" and request is not None:
            command += ["--header", "Mcp-Method: " + request["method"]]
            if request["method"] == "tools/call":
                command += ["--header", "Mcp-Name: " + request["params"]["name"]]
        data = json.dumps(request).encode() if request is not None else b""
        command += ["--data-binary", "@-", url]
        result = subprocess.run(command, input=data, capture_output=True, timeout=12, check=True)
        protocol, status = result.stdout.decode().split()
        expected_protocol = "2" if http2 else "1.1"
        if protocol != expected_protocol:
            raise AssertionError(f"Expected HTTP/{expected_protocol}, received HTTP/{protocol}")
        headers = {}
        for line in headers_path.read_text().splitlines():
            if ":" in line:
                name, value = line.split(":", 1)
                headers[name.lower()] = value.strip()
        body = body_path.read_text()
        if headers.get("content-type") == "text/event-stream":
            events = [line[5:].strip() for line in body.splitlines() if line.startswith("data:")]
            if len(events) != 1:
                raise AssertionError("Expected one complete SSE result")
            body = events[0]
        return int(status), headers, json.loads(body) if body else None


class HttpLiveTests(unittest.TestCase):
    def exercise(self, revision, http2, sse):
        transcript = json.loads((ROOT / f"test/fixtures/contracts/protocol/{revision}.json").read_text())
        with server(*([] if sse else ["--json"])) as url:
            session = None
            if revision == "2025-11-25":
                initial = next(f["request"] for f in transcript["frames"] if f["request"]["method"] == "initialize")
                status, headers, result = call(url, initial, revision, http2)
                self.assertEqual(status, 200)
                session = headers["mcp-session-id"]
                self.assertRegex(session, r"^[0-9a-f]{64}$")
                status, _, result = call(url, {"jsonrpc": "2.0", "method": "notifications/initialized"}, revision, http2, session)
                self.assertEqual((status, result), (202, None))
            tools_seen = set()
            for frame in transcript["frames"]:
                if "tool" not in frame or frame.get("response", {}).get("result", {}).get("isError"):
                    continue
                tools_seen.add(frame["tool"])
                status, headers, result = call(url, frame["request"], revision, http2, session)
                self.assertEqual(status, 200)
                self.assertEqual(result["id"], frame["request"]["id"])
                self.assertEqual(result["result"]["structuredContent"], frame["response"]["result"]["structuredContent"])
                self.assertEqual(headers["content-type"], "text/event-stream" if sse else "application/json")
            self.assertEqual(tools_seen, {"search", "list_indexes", "get_chunk",
                                           "fetch_document", "fetch_root_document", "front_matter"})
            if session:
                status, _, _ = call(url, None, revision, http2, session, "DELETE")
                self.assertEqual(status, 200)

    def test_both_revisions_and_transports(self):
        for revision in ["2025-11-25", "2026-07-28"]:
            for http2 in [False, True]:
                for sse in [False, True]:
                    with self.subTest(revision=revision, http2=http2, sse=sse):
                        self.exercise(revision, http2, sse)


if __name__ == "__main__":
    unittest.main()
