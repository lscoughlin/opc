---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: process_integration, mcp, offline_runtime
scope: process_level_tool_workflow
primary_types:
  - MCP JSON-RPC tools
  - immutable bundle artifacts
  - runtime model assets
invariants:
  - runtime tests use published bundle and model files
  - fixture source trees are unavailable before runtime starts
---

# Process integration

The [project documentation test](project-docs.md) also builds the real `doc/`
tree and serves it through MCP. It is separate from the fixture tests below
and from the active project documentation corpus.

The process integration harness is `test/integration/test_agent_workflow.py`.
It uses the `opc-pack` and `opc-mcp` executables. It builds temporary bundles
from copies of the document fixtures. The runtime starts after those source
copies are removed. The runtime configuration points to the packaged bundles
and to a copied model snapshot.

The main bundle contains a root README, a root `llm.txt`, aliases, directory
defaults, valid and invalid front matter, and linked navigation documents. Its
navigation chain includes a cycle, a missing target and an external target.
Navigation and metadata paths are excluded from search. The second bundle
contains only `llm.txt` as a root default and a separate guide document. These
bundles exercise README preference and the `llm.txt` fallback.

The harness runs independent stdio and HTTP clients for protocol revisions
`2025-11-25` and `2026-07-28`. It checks the advertised input schemas and all
six tools: `search`, `list_indexes`, `get_chunk`, `fetch_document`,
`fetch_root_document` and `front_matter`. It checks returned data against the
tool output schemas. It checks complete source text, bundle digests, aliases,
directory defaults, front matter, references, fetchable-only documents and
typed errors. The HTTP harness checks `/live` and `/ready` before it sends
tool requests.

The HTTP test configuration uses generated server and client certificates.
The client certificate has an allow-listed URI identity. The HTTP/2 test uses
curl and checks its negotiated protocol after TLS ALPN. The runtime test
environment sets proxy variables to a local closed port. The service has no
model download or source checkout step. Bundle and model file digests are
measured before and after tool calls. A changed bundle payload and a changed
tokenizer asset each produce a startup failure with status 78. The stdio
shutdown tests send `SIGTERM` during a vector query and while the input pipe
remains open. They check bounded process exit. A separate stdio test sends an
MCP cancellation notification during vector search for both protocol
revisions. The stdio output-disconnect case closes the output pipe during a
request. The HTTP disconnect case closes a client socket during a query and
checks that the service still answers a later request.

Builder publication fault injection is covered by
`TPackBuilderTests.TestRealModelPublicationFaultMatrix` and
`TPackBuilderTests.TestRealModelPassageBatchFailureCleanup` in
`test/pack/Pack.Builder.Test.pas`. These tests cover injected publication
failures and passage-batch cleanup.

## Execution and evidence

The harness uses `OPC_MCP_BINARY`, `OPC_PACK_BINARY` and, when needed,
`OPC_MODEL_DIRECTORY` to select prepared local artifacts. `OPC_SQLITE_LIBRARY_PATH`
selects the SQLite library. `OPC_ONNXRUNTIME_LIBRARY_PATH` selects the runtime
library. If the Python environment has `jsonschema`, the harness also runs the
full JSON Schema validator. No dependency download occurs during this test.

On 2026-10-28, the fixture bundles built successfully. The harness passed on
the FPC Debug, Lazarus Debug, FPC Release and Lazarus Release executables. Each
run reported 10 test methods: seven passed and three HTTP methods were
skipped. One HTTP method has two revision cases, so the runner reported four
skipped HTTP scenarios.
The stdio workflow passed for both protocol revisions. It included
output-schema, complete-document and digest assertions. Model and bundle
hashes remained unchanged. Corrupt bundle and model startup tests passed. MCP
cancellation, active-query and idle `SIGTERM` tests passed. The stdio
output-disconnect test passed. HTTP/1.1, HTTP/2 and HTTP disconnect tests are
present, but local listener sockets were blocked in this execution
environment. HTTP behavior is therefore unverified here. The four run logs are
`/tmp/opc-s18-fpc-debug.log`, `/tmp/opc-s18-laz-debug.log`,
`/tmp/opc-s18-fpc-release.log` and `/tmp/opc-s18-laz-release.log`.
Publication failure injection is covered by the pack builder tests above.
