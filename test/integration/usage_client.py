#!/usr/bin/env python3
"""Run the six-tool usage example through an independent stdio client."""
import argparse
import json
import selectors
import subprocess


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("executable")
    parser.add_argument("config")
    parser.add_argument("--revision", choices=["2025-11-25", "2026-07-28"], default="2026-07-28")
    args = parser.parse_args()
    process = subprocess.Popen([args.executable, "--config", args.config, "--transport", "stdio"],
                               stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    selection = selectors.DefaultSelector()
    selection.register(process.stdout, selectors.EVENT_READ)
    request_id = 0
    modern = args.revision == "2026-07-28"

    def send(method, params, notification=False):
        nonlocal request_id
        if modern and not notification:
            params = dict(params, _meta={"io.modelcontextprotocol/protocolVersion": args.revision,
                                        "io.modelcontextprotocol/clientCapabilities": {}})
        request = {"jsonrpc": "2.0", "method": method, "params": params}
        if not notification:
            request_id += 1
            request["id"] = request_id
        process.stdin.write(json.dumps(request) + "\n")
        process.stdin.flush()
        if notification:
            return
        if not selection.select(timeout=45):
            raise RuntimeError("The example request exceeded 45 seconds")
        line = process.stdout.readline()
        if not line:
            raise RuntimeError("The service closed its output")
        response = json.loads(line)
        assert response["id"] == request_id, response
        assert "error" not in response, response
        return response["result"]

    def tool(name, arguments):
        result = send("tools/call", {"name": name, "arguments": arguments})
        assert not result.get("isError", False), result
        value = result["structuredContent"]
        print(json.dumps({"tool": name, "result": value}, ensure_ascii=False))
        return value

    try:
        if modern:
            send("server/discover", {})
        else:
            send("initialize", {"protocolVersion": args.revision, "capabilities": {},
                                "clientInfo": {"name": "opc-usage-example", "version": "1"}})
            send("notifications/initialized", {}, notification=True)
        indexes = tool("list_indexes", {})
        index = indexes["indexes"][0]["index"]
        digest = indexes["indexes"][0]["bundle_digest"]
        root = tool("fetch_root_document", {"index": index})
        assert root["name"] == "README.md"
        assert root["text"].endswith("The [guide](guides/) describes immutable bundle deployment.\n")
        document = tool("fetch_document", {"index": index, "name": "/guides/", "bundle_digest": digest})
        assert document["name"] == "guides/README.md"
        assert document["text"] == ("# Deployment guide\n\n"
                                    "A replacement process selects a versioned bundle by its digest.\n"
                                    "The previous bundle remains available for rollback.\n")
        metadata = tool("front_matter", {"index": index, "name": "README.md"})
        assert metadata["status"] == "present"
        assert metadata["front_matter"]["title"] == "Example manual"
        hits = tool("search", {"index": index, "query": "rollback", "mode": "hybrid", "top_n": 5})
        assert hits["hits"]
        hit = hits["hits"][0]
        chunk = tool("get_chunk", {"index": index, "bundle_digest": digest, "chunk_id": hit["chunk_id"]})
        assert "rollback" in chunk["text"]
        for value in (root, document, metadata, hits, chunk):
            assert value["bundle_digest"] == digest
        process.stdin.close()
        assert process.wait(timeout=15) == 0
    finally:
        selection.close()
        if process.poll() is None:
            process.kill()
            process.wait(timeout=5)
        process.stdout.close()


if __name__ == "__main__":
    main()
