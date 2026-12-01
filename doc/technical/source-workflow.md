---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: development, source_workflow
scope: reproducible local build and six-tool client workflow
related_docs:
  - build.md
  - architecture.md
  - ../usage/runtime.md
  - ../usage/deployment.md
  - integration.md
  - evaluation.md
---

# Source checkout workflow

Bundle creation, verification, configuration, and serving use the native
`opc-pack` and `opc-mcp` executables. These operations require no Python.
The example below uses a prepared arm64 macOS host and the pinned MiniLM
model assets.
The paths below use the repository build outputs. Installed packages expose
the same commands through their `bin/` directories. The working directory for
these source examples is the repository root. Linux build and live HTTP
verification have separate release gates. The example has two small documents
and uses exact vector search.

The optional [Taskfile](tasks.md) coordinates these commands and the
development checks.

## Dependency preparation and build

This section applies to developers who compile the executables. An installed
builder or runtime package does not need these setup tools. The source build
uses FPC 3.2.4-rc2; Python is limited to build setup and test checks.

Dependency preparation accepts local source trees. It does not download
files. A supplied tree must match its tracked manifest. An existing matching
cache needs no source override. The full requirements and versions are in
[build setup](build.md).

```sh
make deps
make build FPC=/usr/local/bin/fpc BUILD_MODE=Release
make test FPC=/usr/local/bin/fpc BUILD_MODE=Release
```

The model directory contains `model_quantized.onnx` and `vocab.txt` from the
pinned model release. The example configuration selects
`assets/models/all-MiniLM-L6-v2/`. The native builder and runtime verify these
files when they load them. The [model asset manifest](../../build/dependencies/model-assets.json)
records the required revision, hashes, and notices.

The optional Lazarus commands use the same compiler and build mode:

```sh
make build-lazarus FPC=/usr/local/bin/fpc BUILD_MODE=Release
make test-lazarus FPC=/usr/local/bin/fpc BUILD_MODE=Release
```

## Corpus and bundle

[The example configuration](../../examples/demo/build.json) selects
`examples/demo/corpus/`, index `manual`, revision `demo-1`, the pinned
384-dimensional MiniLM profile, and exact vector search. Document and search
selection are separate fields. This example includes Markdown documents in
both sets. The full [build schema](../../schemas/build/v1/config.schema.json)
also defines publication closure, aliases, exclusions, and HNSW settings.
Relative paths resolve from the configuration directory.

The following commands produce, verify, and inspect `out/demo-bundle`.
That output path must be absent before the build. A repeat build uses a new
`--output` path. The native SQLite path comes from the prepared dependency
selection.

```sh
export OPC_SQLITE_LIBRARY_PATH="$(tools/native-library-path.sh sqlite)"
out/fpc/aarch64-darwin/Release/opc-pack build --config examples/demo/build.json
out/fpc/aarch64-darwin/Release/opc-pack verify --bundle out/demo-bundle
out/fpc/aarch64-darwin/Release/opc-pack inspect --bundle out/demo-bundle
```

The output inventory contains `manifest.json`, `documents.sqlite`,
`vectors.f32`, and `provenance.json`. The manifest reports two documents and
root `README.md`. The actual bundle digest is an output of the build; it is
not a placeholder supplied by the client. Model weights remain outside the
bundle. The bundle needs no original source files after publication.

## Runtime selection and stdio

The native `runtime-config` command verifies the bundle and writes a stdio
runtime configuration to stdout. The configuration has absolute bundle and
model paths, the exact bundle digest, and its declared embedding hashes.
The runtime checks the selected model files at startup.

```sh
out/fpc/aarch64-darwin/Release/opc-pack runtime-config \
  --bundle out/demo-bundle --model-directory assets/models/all-MiniLM-L6-v2 \
  > out/demo-runtime.json
out/fpc/aarch64-darwin/Release/opc-mcp --config out/demo-runtime.json --transport stdio
```

`--text-only` replaces `--model-directory` for a configuration without a model
mapping. `--inference-limit N` selects the inference admission limit; the
default is two. The command writes configuration only after bundle verification
succeeds. Errors go to stderr and produce a nonzero exit status.

A successful startup writes `Runtime is ready.` to stderr. Stdout contains
only newline-delimited MCP messages. A local MCP client launch setting has
this form; its absolute paths select the installed package and configuration:

```json
{
  "mcpServers": {
    "opc": {
      "command": "/opt/opc/bin/opc-mcp",
      "args": ["--config", "/etc/opc/runtime.json", "--transport", "stdio"]
    }
  }
}
```

The [runtime schema](../../schemas/runtime/v1/config.schema.json) fixes each
bundle digest independently of its manifest. The model mapping selects the
weight hash, vocabulary hash, and asset directory. Required semantic readiness
fails when a needed model is absent. Explicit `text_only_allowed` policy can
serve text and document operations without an available model. Changed model
bytes remain an error.

## Six-tool workflow

[The optional test client](../../test/integration/usage_client.py) sends all six tools,
checks complete document text, checks bundle identities, and ends the service
with stdio EOF. This Python client belongs to the development test harness;
it is not part of the installed packages or the bundle workflow. A regular
MCP client uses the native service directly. The optional test commands below
use a source checkout and the newly built example:

```sh
python3 test/integration/usage_client.py out/fpc/aarch64-darwin/Release/opc-mcp out/demo-runtime.json
python3 test/integration/usage_client.py out/fpc/aarch64-darwin/Release/opc-mcp out/demo-runtime.json \
  --revision 2025-11-25
```

MCP `2025-11-25` starts with `initialize` and then
`notifications/initialized`. MCP `2026-07-28` carries version and capability
metadata on every request. A complete modern tool request is:

```json
{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"fetch_root_document","arguments":{"index":"manual"},"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}
```

The same envelope accepts the following tool names and argument objects.
`DIGEST` is the exact digest from `list_indexes`. `CHUNK_ID` is a chunk ID
from a search hit. These labels are substitutions, not valid literal hashes.

| Tool | Arguments | Expected example result |
| --- | --- | --- |
| `list_indexes` | `{}` | Index `manual`, its digest and counts, and text/vector/hybrid modes |
| `fetch_root_document` | `{"index":"manual"}` | Complete `README.md`, including original YAML and the guide reference |
| `fetch_document` | `{"index":"manual","name":"/guides/","bundle_digest":"DIGEST"}` | Complete `guides/README.md` |
| `front_matter` | `{"index":"manual","name":"README.md"}` | Status `present`, title `Example manual`, and related document metadata |
| `search` | `{"index":"manual","query":"rollback","mode":"hybrid","top_n":5}` | Ranked evidence that includes the deployment guide |
| `get_chunk` | `{"index":"manual","bundle_digest":"DIGEST","chunk_id":"CHUNK_ID"}` | Complete selected chunk and its citations |

All six input and output contracts are in [tool schemas](../../schemas/tools/v1).
Successful `structuredContent` holds the complete typed result. The text view
is a bounded display representation. Modern success envelopes also carry
`resultType: "complete"`.

Text search uses FTS5. Vector search uses the bundle's query embedding profile.
Hybrid search combines both ranks. `path_prefix` restricts candidate documents;
`full_text: true` requests the complete parent chunk. Evidence includes source
name, heading path, line range, source ID, chunk ID, and exact bundle digest.
The digest and chunk ID preserve the selected version in a later `get_chunk`.

A query `/guides/` selects the directory default without embedding. A query
`/` selects the root default. `README.md` has priority over `llm.txt`.
`fetch_document` also accepts canonical names and configured aliases. Available
local references can become later document requests. Missing local references
remain unavailable; external URLs are metadata and are never fetched by OPC.

Absent front matter has status `absent` and an empty object. Invalid front
matter has an explicit invalid status and diagnostic. `front_matter` reports
that state as a tool error. Whole-document reads still return complete source
text. Missing documents, stale digest pins, denied access, unavailable vector
search, cancellation, and oversized responses are explicit errors. A successful
response never truncates a document to fit its budget.

## HTTP client

[The HTTP configuration example](../../examples/runtime/http-mtls.json) describes
the listener fields. Its bundle digest and deployment paths identify sample
values; a deployment uses the actual selected bundle, models, and certificates.
The server certificate and key identify the listener. The client CA verifies
the client certificate, whose URI subject alternative name matches one allowed
identity. HTTP clients also validate the server certificate and hostname.

```sh
/opt/opc/bin/opc-mcp --config /etc/opc/runtime.json --transport http
curl --http2 --cacert server-ca.pem --cert agent.crt --key agent.key \
  -H 'Content-Type: application/json' \
  -H 'Accept: application/json, text/event-stream' \
  -H 'MCP-Protocol-Version: 2026-07-28' \
  --data-binary @request.json https://opc.example:8443/mcp
```

`request.json` contains the complete modern request shown above. The same
six-tool envelope works over HTTP. A legacy HTTP client retains the
`Mcp-Session-Id` from initialization and supplies it on subsequent requests.
The configured Origin policy checks a supplied Origin header. Detached tool
responses can use SSE; clients read each JSON message from the event data.
The [HTTP contract](http.md) describes session, status, and cancellation rules.

The input limit is 1 MiB, the query limit is 8 KiB, the document limit is
4 MiB, and the encoded response limit is 8 MiB. Admission and deadline limits
are in runtime configuration. SIGTERM and SIGINT request bounded shutdown.
Versioned bundle selection and rollback use replacement processes as described
in [runtime operation](../usage/runtime.md). Packaging and immutable mount examples
are in [deployment](../usage/deployment.md).
