---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: document_service, document_resolution, front_matter
scope: verified_bundle_document_access
primary_types:
  - IDocumentService
  - TDocumentResult
  - TFrontMatterResult
invariants:
  - authorization and digest checks precede document body reads
  - directory resolution uses packaged names and aliases only
  - returned document text is the complete packaged source text
---

# Document access

The document service reads from the verified bundle attached to the current
runtime request. It does not read source files from the repository. A request
lease keeps one catalog generation available until the request ends. The
combined cancellation token is checked around source reads.

## Names and directories

Document names use root-relative logical paths. The resolver applies the
published name rules once to a request name. It can resolve an exact name, a
published alias, or a directory default. A directory default selects
`README.md`, then `llm.txt`, from that directory when present. Root document
selection uses the recorded root document choice, which prefers `README.md`
and then `llm.txt`.

The resolver uses the bundle's alias and reference metadata. It does not
consult the host filesystem. A missing name produces a typed document error.
An absent root document produces `root_document_not_found`.

## Authorization and bundle identity

The service checks index permission before it opens a reader. An optional
bundle digest must match the digest in the active catalog generation. A
document scope can restrict access to exact canonical names or to a path
prefix. A request path prefix narrows that scope. Canonical names compare as
stored; percent escapes in an already canonical name are not decoded again.

The service checks the resolved canonical name before it reads source text or
front matter. It filters references through the same scope. A reference to a
denied local document is omitted from the result. External references remain
available as external URIs.

## Document and chunk results

`fetch_document` returns the complete packaged document text, source identity,
canonical URI, front matter state and visible references. It does not rebuild
the text from chunks. The service checks the packaged byte count before it
reads the body. The supported source size is 4 MiB. A response is measured
with the same JSON escaping rules as the response writer. The document service
reserves 66,560 bytes for the outer protocol envelope.

`get_chunk` requires the exact bundle digest and chunk identifier. The service
checks the chunk's source identity and scope before it reads chunk text. The
result includes the source name, heading path, line bounds, canonical URI and
references allowed by the caller's document scope.

## Front matter

`front_matter` reads only packaged metadata. It does not read the document
body. A present value is returned as JSON. An absent value has the absent
state. Invalid front matter produces the typed `front_matter_invalid` error,
with its parser diagnostic.

## Index listing

`list_indexes` returns only indexes that the authorization context permits.
The service does not require an embedding model for document, front matter,
chunk or index-list operations. Response size limits apply to these results.
