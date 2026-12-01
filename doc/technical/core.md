---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: core_types, service_interfaces
scope: transport-independent core contracts
primary_types: TDocument, TChunk, TPassage, TBundleManifestData
invariants:
  - JSON values are immutable through shared interfaces
  - authorization scope records distinguish unrestricted access from an empty restricted set
  - passage IDs identify passages and remain separate from chunk IDs
---

# Core contracts

The core units define transport-independent data types and service interfaces. They do not depend on HTTP, SQLite, a model runtime, or a vector database.

## Values and ownership

Document, chunk, passage, search, and bundle manifest data use records. An optional string has a presence flag. This keeps a missing value distinct from an empty string. A document stores its canonical name, source ID, original content digest, body, front matter state, and reference records.

JSON values use `IOpcJsonValue`. The interface does not expose mutable JSON data. `CloneData` returns a caller-owned copy. Canonical JSON uses sorted object keys and the JSON Canonicalization Scheme number and string constraints used by OPC identity rules. A manifest object copies its file list when it is created and when it returns a snapshot.

Chunk identity and passage identity are separate. A chunk record has a stable string ID and source ID. A passage record has a numeric ID, chunk ID, and per-chunk ordinal. Passage and chunk text supplied to identity helpers is already UTF-8, LF-normalized, and NFC-normalized. The core does not provide an ASCII-only substitute for Unicode normalization.

## Service seams

`IEmbedder` has separate batch calls for passage inputs and query inputs. Its profile contains both recipes, tokenizer behavior fields, Unicode normalization algorithm, and Unicode data version. Vector search and lexical search use the same `TPassageScope` type. A scope has an explicit restriction flag, so an empty restricted set grants no passage access.

`IBundleReader` exposes document existence checks, identity-only reads, full document reads, source-ID lookup, metadata-only front matter reads, chunk and passage reads, passage-scope construction, and a lexical index. `IDocumentResolver` returns a canonical name and identity. It does not require a body read to resolve a name. `ICatalogGeneration` exposes index summaries, per-index vector indexes, and an embedder selected from the index's complete profile. These contracts allow a caller to hold one catalog generation for a complete request.

Authorization uses `TDocumentScope`. An unrestricted scope has `IsRestricted = false`. A restricted scope has `IsRestricted = true`; an empty name list then denies every document. A path prefix further narrows either scope.

## Cancellation and time

Cancellation tokens and sources share one reference-counted state. Cancellation raises `EOpcCancelled`, which carries the service error code `cancelled`. It is not an internal error.

`IOpcClock` supplies UTC wall time and monotonic milliseconds. Deadlines use monotonic milliseconds. The system implementation uses the platform monotonic tick counter. Tests use a fixed clock that advances both time values by an explicit interval.

## Errors

Core validation failures use `EOpcCoreError` with a typed core kind. Service failures use `EOpcServiceError` with a contract error code. Invalid front matter requires both status `invalid` and a non-empty diagnostic. Cancellation has a dedicated `EOpcCancelled` exception. Service error names are defined in the versioned tool schemas and in `OpcServiceErrorCodeName`.
