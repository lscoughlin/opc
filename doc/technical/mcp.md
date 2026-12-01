---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: mcp_dispatcher
scope: transport-independent MCP dispatch
primary_types:
  - TMcpDispatcher
  - TMcpSession
  - IRetrievalService
  - IDocumentService
related_docs:
  - contracts.md
invariants:
  - tool handlers have no transport or database dependency
  - successful structured document results contain complete document text
  - response encoding stops at the configured byte limit
---

# MCP dispatch

The dispatcher supports MCP `2025-11-25` and `2026-07-28`. Both versions use
one set of typed service calls. The protocol schemas are pinned in
`schemas/mcp/upstream.lock.json`. The source, commit, retrieval date, and
content digest are recorded for each schema.

The 2025 protocol uses `initialize`, followed by
`notifications/initialized`. Tool requests require that sequence. The
`ping` method is available before initialization. A session rejects a second
initialization request. The initialization result selects `2025-11-25` even
when the client proposes another version. The client can disconnect when it
cannot use the selected version.

The 2026 protocol reads the protocol version and client capabilities from
each request. A prior request does not supply missing metadata. The
`server/discover` result lists both supported versions. Discovery and tool
lists have a private cache scope and a 300000 ms cache lifetime. Every 2026
success result has `resultType: "complete"`. Tasks and subscriptions are not
advertised.

## Services and tools

`TMcpDispatcher` receives an `IRetrievalService` and an `IDocumentService`.
The caller supplies its authorization context and cancellation token for
each request. The service retains responsibility for access checks and the
lifetime of the selected catalog generation.

| Tool | Service result |
| --- | --- |
| `search` | Ranked evidence, citations, effective mode, and warnings |
| `list_indexes` | Authorized index descriptions and bundle identities |
| `get_chunk` | Complete chunk text and citations for the required bundle digest |
| `fetch_document` | Complete document text and its resolved references |
| `fetch_root_document` | Complete selected root document |
| `front_matter` | Document identity, metadata status, and typed metadata |

Input and output schemas are compiled into the executable from
`schemas/tools/v1/`. The runtime does not require the schema source files.
Input validation rejects missing fields, extra fields, wrong types, invalid
digests, invalid modes, and limits outside the tool contract. Output validation
checks the service result before it enters a success envelope.

An empty search result is a success. Invalid front matter is a tool error
with an explicit status and diagnostic. Internal exceptions produce a fixed
error message; they do not expose native exception text or local file paths.
Protocol errors and tool errors use separate envelopes.

## Limits and lifetime

The default request limit is 1048576 bytes. The default response limit is
8388608 bytes. The query limit is 8192 UTF-8 bytes. A request ID has a maximum
encoded length of 1024 bytes; a smaller response budget can reduce this limit.
Numeric IDs retain their original JSON token in the response. Cancellation
uses the numeric value, so `100`, `100.0`, and `1e2` select the same active
request. String IDs remain distinct from numeric IDs.

The session limits active requests and rejects duplicate active IDs. The
default limit is 16 requests. A cancellation notification cancels the matching
active token. A completed or unknown ID has no effect. Session closure cancels
all active tokens. The transport owner waits for active calls to finish before
it releases the session object.

The JSON encoder checks its byte limit during serialization. A response that
exceeds the limit becomes an explicit error. It never becomes a partial JSON
message or a truncated successful document. Structured content contains the
complete typed result. The text view contains a bounded rendering for clients
that display text content. A limited text view states that the complete result
is in structured content.

The dispatcher returns an empty byte string for a notification. It does not
write stdout, stderr, sockets, or files. Transport adapters own framing and
output serialization.

## Verification

The test services return typed records derived from the protocol fixtures.
Both protocol transcripts pass through the native dispatcher. A separate
Python check validates the generated responses against the pinned official
schemas and the current tool schemas. Additional tests cover malformed JSON,
large and fractional IDs, version metadata, lifecycle state, empty results,
invalid service output, UTF-8 byte limits, cancellation, admission limits,
control characters, and bounded error responses.
