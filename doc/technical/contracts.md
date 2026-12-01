---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: contracts
scope: Versioned bundle, configuration, document, and MCP tool contracts
related_docs: []
invariants:
  - Contract schemas define every public tool field
  - A whole-document response is never truncated
---

# OPC contracts

OPC uses closed version 1 schemas for bundles, build settings, runtime
settings, and tool data. A reader rejects unknown fields and unknown major
versions. A new field or a changed field meaning uses a new major version.

The schemas are in `schemas/`. The bundle manifest schema is
`schemas/bundle/v1/manifest.schema.json`. Build and runtime settings have
separate schemas. Each tool has an input schema and an output schema in
`schemas/tools/v1/`.

## Stable identity

A source ID is the lowercase SHA-256 digest of the UTF-8 domain label
`opc.source/1`, a NUL byte, the canonical logical name, a NUL byte, and the
32-byte SHA-256 digest of the original source bytes. The name is part of the
identity, so two paths with identical bytes have different source IDs.

A chunk ID is the lowercase SHA-256 digest of UTF-8 `opc.chunk/1`, a NUL byte,
the lowercase source ID in ASCII, a NUL byte, the chunking policy ID in UTF-8,
a NUL byte, RFC 8785 bytes for the structural position object, a NUL byte,
and the raw 32-byte SHA-256 digest of normalized chunk text. The position
object has `heading_path`, `line_start`, and zero-based `ordinal` fields.
Chunk text uses NFC Unicode and LF line endings. It has no whitespace trim.
A chunk can contain more than one embedding passage.

A passage ID is the unsigned big-endian integer from the first eight SHA-256
bytes, with the high bit cleared. Its hash input is UTF-8 `opc.passage/1`, a
NUL byte, the lowercase chunk ID in ASCII, a NUL byte, the passage ordinal in
decimal ASCII, a NUL byte, and the raw 32-byte SHA-256 digest of normalized
passage text. Passage text uses the same NFC and LF normalization. A bundle
build rejects a passage ID collision. Passage IDs map to ANN keys and SQLite
rows. They are not tool fields. Search results use chunk IDs.

For the byte string `sample\n`, canonical names `a.md` and `b.md` produce
source IDs `f5c2d631989b58cec1205127001f3bd861547b4c735050c958caf009d2d7d66b`
and `099a0a606f670e1be1d6a5475d2464c45fa1826d3b5ecce1b342d10372fe9d25`.
With chunk policy `md-1` and ordinal zero, the `a.md` chunk ID is
`2bee534295620ef4be5c26885a66298592978f1f6480715a9f0fa4a3628a0115`.
For passage text `sample` and `next`, passage ordinals zero and one in that
chunk have IDs `759158652089346138` and `616925963636763797`.

The bundle digest is SHA-256 over RFC 8785 JSON Canonicalization Scheme bytes
of the manifest object without its `bundle_digest` property. The manifest uses
UTF-8. Object keys sort by UTF-16 code units. Manifest numeric values are
integers. Time and signature data are outside the manifest identity object.
File paths in the manifest are relative and contain no root escape. RFC 8785 is at
https://www.rfc-editor.org/rfc/rfc8785 (checked 2026-10-27).

Build settings use separate `documents.include` and `search.include` glob
sets. The resolved search set is a subset of the resolved publishable set.
Search patterns do not add documents. A source root has a logical prefix.
`documents.optional_sources` contains exact patterns from
`documents.include`. Every source root remains required. An optional pattern
can match no files. A source that matches any required include remains
required, even if it also matches an optional include. An invalid source that
matches only optional includes can be skipped with an
`optional_source_skipped` diagnostic.
Identical bytes that map to one logical name deduplicate. Different bytes at
one logical name fail the build. Symlinks are rejected. The default excluded
directories are `.git`, `node_modules`, `target`, `build`, `.cache`, and `out`.
Aliases are explicit maps from canonical logical file names to canonical
publishable file names. An alias does not add a document or search permission.
An alias cannot shadow a document or a `README.md` or `llm.txt` directory
default. Alias targets are real documents. Alias chains are invalid.
Each corpus declares a vector index profile. The exact profile has no
construction settings. The HNSW profile declares `connectivity`,
`expansion_add`, and `expansion_search`. HNSW `expansion_add` is at least
`connectivity`. The starting settings are 16, 128, and 64. These are explicit
settings, not implicit defaults.
The vector layout uses format version 1. It stores normalized IEEE 754
float32 values in little-endian order without a file header. Passage rows in
SQLite define the row mapping.
An embedding profile names local model and tokenizer files with SHA-256
digests. A WordPiece profile records `do_basic_tokenize`, `clean_text`,
`do_lower_case`, `strip_accents`, `split_on_punctuation`, and
`tokenize_chinese_chars` as explicit Boolean values. Special-token values are
never split. These fields do not use tokenizer library defaults. The profile
also records the Unicode data version with its normalization algorithm. The
pinned utf8proc 2.12.0 data uses Unicode 18.0.0. Lowercasing uses full default
Unicode lowercase mappings, including context-sensitive mappings and mappings
that produce more than one code point. Simple lowercase and case folding are
different operations. The pinned
Xenova MiniLM tokenizer configuration sets lowercasing and Chinese character
splitting to true. It leaves accent stripping null; its tokenizer behavior
uses the lowercasing setting for accent stripping, so the profile records true
explicitly. The tokenizer config at [Xenova all-MiniLM-L6-v2 revision
08a308f](https://huggingface.co/Xenova/all-MiniLM-L6-v2/blob/08a308f628bc9d6774b7922f319eb1b65afa1a82/tokenizer_config.json)
was checked 2026-10-27. Runtime configuration maps approved bundle digests
and model digest pairs to mounted directories. It also declares transport,
access, queue, and timeout limits. Mutual TLS settings include a server
certificate, private key, and client CA. Trusted ingress settings include
trusted CIDRs and an identity header.

## Names and document defaults

A document name is a UTF-8 logical path from the corpus root. The name keeps
case. One leading slash marks the logical root. Repeated leading slashes and
an empty name are invalid. Internal repeated slashes normalize to one slash.
Percent escapes decode once. Dot segments normalize once. A path that escapes the root, a malformed
escape, a backslash, a NUL, or a query component is invalid. A trailing slash
means directory resolution. The resolver checks `README.md`, then `llm.txt`.
It does not search child directories or match a basename.
Direct tool names first match an exact canonical catalog name. This preserves
literal percent characters in stored names. A non-matching direct name is
normalized once. An authored Markdown target is split into path, query, and
fragment before its path is decoded once. Its query does not become a file
name. The fragment is retained as an anchor. External URI targets remain
metadata and are never fetchable documents.

Packaging considers only the logical-root names `README.md` and `llm.txt` for
automatic root-document publication. Missing files are allowed. An existing
candidate matched by `documents.exclude` is a build configuration error. A
candidate in a configured output directory remains excluded. Root-document
publication does not grant search permission. A symbolic link or unreadable
root candidate is a build error. At runtime, `README.md` is preferred when
both root files are packaged. Otherwise `llm.txt` is selected. If neither is
packaged, the bundle records a null root name and root fetch returns
`root_document_not_found`.

## Front matter and references

Front matter has one of three stored states: `present`, `absent`, or `invalid`.
An empty but valid mapping is `present` with an empty object. The
`front_matter` tool returns `present` or `absent`. An invalid front matter
value is a tool error with status `invalid`; it has no fabricated mapping.
An empty or whitespace-only block between the opening and closing delimiters
is a present empty mapping. Explicit YAML `null` is invalid front matter.

Front matter and build configuration contain one YAML document with a mapping
at the root. The parser uses the JSON-compatible part of the YAML 1.2 Core
schema. It supports null, Boolean, integer, finite number, string, sequence,
and mapping values. It treats an untagged date-like scalar as a string. An
explicit `!!int` or `!!float` value follows the matching YAML 1.2 Core lexical
rule. It rejects unknown tags, including an explicit timestamp tag, non-string
mapping keys, duplicate mapping keys, NaN, and positive or negative infinity.
Explicit JSON type tags are valid only when their values match that type. The
parser rejects alias cycles and extra YAML documents. The root mapping counts
as nesting level 1. Each nested mapping or sequence adds one level. Scalars do
not add a level. The limit is 64 levels. The expanded-value count includes the
root mapping, nested mappings and sequences, and scalar values. It excludes
mapping keys. Each alias use counts as the values in its expansion; the alias
count is limited to 64. The expanded-value limit is 100,000.
The expanded scalar text limit is 8 MiB of UTF-8 bytes. Mapping keys do not
count. Each alias use adds the scalar text bytes in its expansion.
Invalid front matter keeps the original document text and has invalid status.
Invalid build configuration stops the build.

A reference record identifies its kind, logical name, optional label and
anchor, availability, and optional external URI. External links are metadata
only. They do not cause a network fetch. Unavailable local references do not
expose document text.

## Tools

`search` returns evidence hits and the exact bundle digest. Each hit carries a
source and chunk ID, logical name, line range, heading path, text, score kind,
front matter, and references. `get_chunk` requires an exact bundle digest.
`fetch_document` resolves a file name or directory name. `fetch_root_document`
uses the root selection. `front_matter` returns metadata without body text.
`list_indexes` shows authorized indexes only.

Application errors use the error codes in the tool schemas. A missing file is
`document_not_found`; a missing chunk is `chunk_not_found`; a missing root
entry is `root_document_not_found`. A requested digest that is not loaded is
`bundle_version_unavailable`. An unsupported bundle schema major is
`unsupported_bundle_version`. Invalid front matter is `front_matter_invalid`
with status `invalid` and a diagnostic. A missing or mismatched configured
model is `semantic_unavailable`; an internally inconsistent or damaged bundle
is `bundle_corrupt`. A canceled operation is `cancelled`; an expired deadline
is `deadline_exceeded`; a bounded scan or resource budget failure is
`resource_limit_exceeded`; and full admission capacity is `overloaded`.
Malformed JSON-RPC and unknown methods use JSON-RPC errors. Empty search
results are successful results.

## Limits

The query limit is 8,192 UTF-8 bytes. The request JSON limit is 1 MiB. The
response JSON limit is 8 MiB. A publishable document is at most 4 MiB of UTF-8
text. `search.top_n` defaults to 5 and has a maximum of 50. The JSON Schema
character limit does not replace the runtime UTF-8 byte check. Runtime
configuration requires `max_sse_queue_bytes` to be at least 8,388,640 when
detached SSE is enabled. This holds one complete 8 MiB JSON response and 32
bytes of SSE framing in the queue.
The builder checks that a complete document and its metadata fit within the response limit
after JSON escaping. A successful fetch always contains the complete document.
Initial capacity checks use 10,000 and 100,000 passages at 384 dimensions.
Hybrid ranking uses RRF `k = 60`. Each ranking leg starts with
`max(4 * top_n, 40)` candidates. The configured candidate limit is at least
200.

Semantic assets are required for semantic readiness by default. A configured
text-only or degraded service can answer text search and navigation calls.
Vector search returns `semantic_unavailable` when the required model is
absent. Hybrid search can use text search only when the degraded policy is
enabled. That result reports `effective_mode: text` and a warning. The runtime
does not download model assets. Navigation search reports
`effective_mode: navigation`, `score_kind: navigation`, and a null score.

Application errors use the common error object in
`schemas/tools/v1/error.schema.json`, in a tool result with `isError: true`.
The same error object is carried in `structuredContent`. The JSON-RPC error
envelope is for protocol and dispatch failures. Empty search results are
successful tool results.

The protocol profiles cover MCP `2025-11-25` and `2026-07-28`. The earlier
revision uses initialization and negotiated protocol data. The later revision
uses required version metadata on each request. The same tool schemas and
internal handler results apply to both revisions. The protocol adapters keep
the revision-specific envelopes separate.

The full upstream schema snapshots are in
`schemas/mcp/2025-11-25/upstream.schema.json` and
`schemas/mcp/2026-07-28/upstream.schema.json`. The lock file records each
official release tag, full Git commit, byte length, Git blob ID, and SHA-256
digest. The contract checker verifies each snapshot against the lock and
validates golden request and response frames against its upstream definitions.
The local profile schemas define fields used by OPC.

The 2025 revision uses `initialize` and then `notifications/initialized`. The
2026 revision uses `server/discover` and request metadata on each request. A
tool handler receives the tool name, validated argument object, request ID,
authorization identity, cancellation token, and response budget. It returns
an object that matches the tool output schema, or an error object that matches
the common tool error schema. The protocol adapter retains the request ID type
and creates the revision-specific envelope. A successful result also includes
the serialized structured object in a text content item. A tool error sets
`isError` to true. A protocol error uses a JSON-RPC error response.

Protocol error codes follow the pinned MCP schemas: `-32700` parse error,
`-32600` invalid request, `-32601` unknown method, `-32602` invalid params, and
`-32603` internal error. The 2026 revision also uses `-32022` for an
unsupported protocol version. An unknown tool name is `-32602`. Invalid tool
arguments are actionable tool errors with `isError: true`. Application error
codes are in `schemas/tools/v1/error.schema.json`.
