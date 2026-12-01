---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: retrieval, search, evidence
scope: ranked_search_and_directory_navigation
primary_types:
  - TSearchRequest
  - TSearchResult
  - TSearchHit
related_docs:
  - ../technical/bundles.md
  - ../technical/catalog.md
  - navigation.md
  - ../technical/vector.md
invariants:
  - authorization and path scope apply before candidate selection
  - every ranked result includes exact bundle and source identity
  - directory navigation does not require an embedding model
---

# Retrieval

Retrieval supports text, vector, and hybrid modes. A request has an index,
query, result count, optional path prefix, and full-text flag. The result count
is between one and fifty. The query limit and response limit come from runtime
configuration.

Text mode ranks passages with SQLite FTS5. Higher scores rank first. Vector
mode embeds the query with the index profile and ranks passages by cosine
distance. The service reports the negated distance as a higher-is-better
score. Hybrid mode combines both rankings with reciprocal rank fusion. The
fusion constant is 60. Candidate ties use passage ID order.

Candidate collection starts at the larger of four times the requested result
count and forty. The candidate limit defaults to two hundred. Search can
increase the limit to that cap when several top passages belong to the same
chunk. It then returns distinct parent chunks in fused rank order. A passage
with the best fused score supplies the evidence text and source-line range for
its chunk. Hybrid search keeps up to twice the per-mode candidate limit for
fusion. A `candidate_limit` warning reports when a saturated candidate cap
may have reduced the number of distinct results.

Authorization scope and an optional path prefix form one effective document
scope. The same passage scope applies to text and vector candidate search.
Path prefixes match the exact canonical name and its descendants at directory
boundaries. Stored canonical names are not percent-decoded again. References
to local documents outside the effective scope do not appear in search
results. External references remain non-fetchable metadata.

An explicit root-relative directory path ending in `/` is a navigation query.
`/` resolves the configured root document. A descendant directory resolves
its default document through the bundle resolver. The result has navigation
mode, no relevance score, a bounded excerpt, source identity, and authorized
references. This path does not collect passages or call the embedding model.
No authorized default produces an empty result with a
`directory_default_not_found` warning.

Vector mode returns a semantic-unavailable error when its model or vector
index is unavailable. Hybrid mode also returns that error by default. A
runtime configuration that allows text-only readiness permits hybrid mode to
use its lexical results when semantic search returns the typed
`semantic_unavailable` error. Other errors, including cancellation,
overload, corrupt bundles, and incompatible bundle versions, remain errors.
The result then reports text as its effective mode and includes a warning.

Search hits include the canonical document name, bundle digest, chunk ID,
heading path, evidence source lines, front matter, and references that the
caller can access. The default evidence excerpt is limited to 1,200 UTF-8
bytes. Its line range belongs to the winning passage. Full-text mode returns
the full parent chunk and the chunk's complete line range when it fits the
response budget. A full-text result that exceeds the budget returns a typed
`response_too_large` error. The service measures the encoded JSON size with
the same escaping rules as the transport encoder and reserves 66,560 bytes for
the protocol envelope.
