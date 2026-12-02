---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: http, mcp, sessions, cancellation
scope: HTTP adapter and resource ownership
related_docs:
  - mcp.md
  - contracts.md
invariants:
  - Identity policy is required for each HTTP request
  - A detached worker retains its dispatcher and session
  - An unsent final event remains owned until delivery or stream abort
---

# HTTP adapter

The HTTP adapter uses the public `Http2.Server` facade from the pinned
http2components development commit 2237028 (version 0.35.0). The listener factory reads the PEM files
and builds an OpenSSL TLS context. One handler serves `/mcp` through HTTP/1.1 and HTTP/2.
The listener factory applies body, header, active-request, and queue limits
to both transports. A policy supplies the authenticated identity for each
request. An absent policy prevents adapter construction.

The protocol follows the
[2025-11-25 transport specification](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports)
and the
[2026-07-28 Streamable HTTP specification](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http),
checked on 2026-10-27.

## Request processing

The adapter checks the route, Origin, identity, media types, and admission
limit before it reads the body. An Origin must match the configured Origin
allow-list or the request's scheme and authority under the same-origin policy.
An absent Origin is permitted. Request chunks are read with a monotonic
deadline and a byte limit. The adapter checks protocol metadata before it
calls the transport-independent dispatcher.

The 2026 revision uses a new dispatcher session for each request. Protocol,
method, and tool-name headers match their JSON fields. Unsafe header values
use the specified UTF-8 base64 representation. Legacy session headers do
not supply state to this revision. GET and DELETE are unsupported for it.

The 2025 revision creates a random 256-bit session identifier after a valid
initialization. Later requests use that identifier. The registry binds each
session to its authenticated identity. A bounded idle lifetime, session
limit, and explicit DELETE operation control registry retention. An active
request holds a reference to its session after registry removal.

## Responses and cancellation

Control requests return ordinary JSON. Tool calls use ordinary JSON when
the detached-stream limit is zero. Otherwise they use a request-scoped SSE
stream. A detached worker owns the complete final event until the channel
accepts it. A full channel queue causes a bounded retry. A closed channel,
deadline, or service shutdown cancels the request. An unsent event ends with
an explicit channel abort. A queued final event closes the stream after
delivery. The adapter provides no replay or resume store.

The maximum JSON response is 8,388,608 bytes. An enabled SSE queue has at
least 8,388,640 bytes for that response and its framing. The active-request
and detached-stream counts bound worker creation. Workers retain the
handler, dispatcher, identity, and session until their final cleanup.
Response state prevents a second header write after an output failure.

The native library controls blocking ordinary-response writes. Its write
timeout also bounds a slow ordinary-response peer. Application deadlines
are checked during body reads, service work, and detached output retries.

## Verification

Protocol and mock-handler tests exercise the adapter without a listening
socket. `make test-http-live` runs an independent curl client against the
native test server. Its cases cover both protocol revisions, HTTP/1.1,
HTTP/2, ordinary JSON, SSE results, and legacy session termination. The live
test requires local socket access and a curl build with HTTP/2 support.
The fixture injects test services and is separate from the production
executable.
