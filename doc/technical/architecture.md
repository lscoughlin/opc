---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: architecture
scope: implemented component boundaries and process lifetime
related_docs:
  - build.md
  - bundle-format.md
  - ../usage/runtime.md
  - ../usage/usage.md
invariants:
  - the runtime has no source ingestion or bundle writer dependency
  - one request retains one verified catalog generation
  - published bundles and model assets are immutable
---

# Architecture

OPC has two executables. `opc-pack` produces immutable knowledge bundles.
`opc-mcp` serves those bundles through six MCP tools. A runtime deployment
contains the service executable, its native libraries, selected bundle
versions, model assets, and runtime configuration. It needs no corpus source
files and no source checkout.

```mermaid
flowchart LR
  Sources[Source documents] --> Ingest[Discovery and parsing]
  Ingest --> Publish[Document and passage selection]
  Publish --> Embed[Tokenization and embedding]
  Embed --> Writer[SQLite and vector writers]
  Writer --> Stage[Verified sibling stage]
  Stage --> Bundle[Immutable bundle]
  Bundle --> Catalog[Verified runtime catalog]
  Models[External model assets] --> Embed
  Models --> Catalog
  Catalog --> Services[Retrieval and document services]
  Services --> MCP[MCP dispatcher]
  MCP --> Stdio[Stdio adapter]
  MCP --> HTTP[HTTP adapter]
```

## Dependency direction

[Core types and interfaces](../../src/core/Opc.Core.Interfaces.pas) define the
contracts between components. They do not depend on a database, transport,
model engine, or parser. The [MCP dispatcher](../../src/mcp/Opc.Mcp.Dispatcher.pas)
depends on typed retrieval and document interfaces. It does not open bundles,
run inference, or write to a transport. Its tool schemas are compiled from
[the version 1 tool contracts](../../schemas/tools/v1).

The [runtime application](../../src/runtime/Opc.Runtime.Application.pas) connects
configuration, the catalog, services, and transports. The
[catalog](../../src/runtime/Opc.Runtime.Catalog.pas) opens verified bundle readers
and compatible embedding resources. The
[retrieval service](../../src/retrieval/Opc.Retrieval.Service.pas) coordinates
lexical and vector candidates. The
[document service](../../src/retrieval/Opc.Retrieval.Documents.pas) reads document
identities and metadata before it reads authorized text.

[Ingestion](../../src/ingest) and [publication](../../src/pack) belong to the builder.
The runtime dependency graph excludes these units and the SQLite writer.
The source-rule checker checks this boundary. Runtime SQLite connections are
read-only. Bundle directories remain unchanged for the lifetime of a reader.

## Builder data flow

The native builder also produces runtime configuration from a verified bundle.
Its NodePusher 0.3.0 writer emits JSON tokens directly into a string sink.
This path does not construct an intermediate JSON tree.
Bundle operations and serving require no Python. Python tools belong to build
setup and the development test harness.

The builder applies source and publication rules before it produces passages.
Whole documents retain original text. Search chunks and passages contain
normalized text. Reference closure can publish a linked document without
making that document searchable. Directory defaults select `README.md`, then
`llm.txt`. An absent default remains an explicit missing-root state.

A producer tokenizes passages into a bounded queue. One consumer performs
embedding and writes database records and vector rows. The MiniLM profile
uses one sample per native inference call. This preserves the same vector
for an input regardless of the other inputs in the public batch.

The builder owns an exclusive sibling staging directory. Verification checks
all payloads before a no-replace rename publishes the directory. Failure
cleanup removes only the owned stage. Existing published output is preserved.
The [build configuration schema](../../schemas/build/v1/config.schema.json)
and [bundle contract](bundle-format.md) define these inputs and outputs.

## Runtime data flow

Startup parses a closed configuration and verifies each allowed bundle
against its externally configured digest. It checks payload bytes, storage
relationships, vector dimensions, and model compatibility before publication
of the catalog generation. A failed required resource prevents startup.
Explicit text-only policy permits unavailable semantic resources; corrupt
assets do not become a silent fallback.

Each request holds a lifecycle lease and one catalog generation. Admission
limits bound active requests and inference. Compatible indexes share an
embedding resource. The inference session is serialized and observes a
cancellation token. The catalog has no live reload operation. A replacement
process selects a new immutable version.

Authorization and the requested path form an intersection before lexical or
vector candidate search. Candidate passage IDs collapse to distinct parent
chunks before body reads. Hybrid search uses reciprocal rank fusion. Chunk
identity, source identity, and bundle digest remain in evidence and citations.
Document and metadata operations do not invoke embedding. Metadata-only
operations do not materialize the whole document.

## Protocol and transport

The same dispatcher handles MCP `2025-11-25` and `2026-07-28`. The former uses
an initialized session. The latter carries version and capability metadata
in each request. Both expose the same six typed tools. The
[pinned protocol schemas](../../schemas/mcp/upstream.lock.json) record the
version sources and digests.

The stdio adapter owns framing and output writes. Worker references retain
its dispatcher and authorization context until their calls finish. The HTTP
adapter uses the public http2components server facade for HTTP/1.1, HTTP/2, TLS,
and SSE. The OpenSSL provider of that library supplies TLS.
Detached workers retain their session, authorization, and dispatcher state.
Bounded queues apply backpressure. Deadline expiry cancels work and closes a
stalled detached stream.

HTTP access requires a verified client certificate and exactly one distinct
allowed URI subject alternative name. The local stdio process boundary
supplies its identity. Health endpoints use the HTTP identity policy.
Unenforceable HTTP access modes fail at startup.

## Native interfaces and ownership

SQLite supplies FTS5 and read-only catalog queries. USearch supplies HNSW
views; exact search reads the canonical float32 matrix. ONNX Runtime uses a
small C bridge and the official pinned C API. utf8proc supplies Unicode
normalization. The builder also uses cmark for Markdown and LibYAML for front
matter. Native library and model digests are recorded separately from bundle
payload digests.

Reference-counted interfaces retain catalogs, readers, models, sessions, and
request state. Constructors release partial native state on failure. The
embedding constructor takes ownership of validated assets only after complete
initialization. Transport factories take ownership of their dispatcher even
when transport construction fails.

## Failure and shutdown

Typed service errors separate invalid arguments, missing content, denied
access, corrupt bundles, unavailable semantics, cancellation, and resource
limits. The dispatcher gives clients fixed internal-error text. Startup
errors remain operator diagnostics on stderr. Structured HTTP logs omit query
text and identity fields.

Signal handlers set a stop flag. Transport loops stop admission and cancel
active work outside the signal handler. The lifecycle retains resources until
leases drain. Shutdown has a configured time bound. A service that does not
observe cancellation can exceed that bound; the application reports a drain
failure instead of a successful completion.

The configured drain interval bounds each shutdown phase. HTTP server stop
also has a bounded drain interval. A stdio drain can add a 500 ms cancellation
interval. The total process bound can include more than one drain phase.

Successful document responses contain complete text. The shared JSON encoder
counts escaped bytes against the response limit. A response that cannot fit
is an explicit error, not a truncated document.
