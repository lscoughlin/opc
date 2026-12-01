---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: bundle_format
scope: version 1 artifact inventory and compatibility
related_docs:
  - bundles.md
  - storage.md
  - vector.md
  - embedding.md
---

# Bundle format

A bundle is one immutable directory. Its supported format is
`opc.bundle/1`. The [manifest schema](../../schemas/bundle/v1/manifest.schema.json)
and [provenance schema](../../schemas/bundle/v1/provenance.schema.json) define
closed JSON records. [Bundle verification](bundles.md) describes the semantic
checks in addition to these schemas.

| File | Content |
| --- | --- |
| `manifest.json` | Bundle identity, compatibility, embedding and search profiles, counts, root, and payload inventory |
| `documents.sqlite` | Original documents, metadata, references, normalized chunks, passages, FTS5 index, and vector row map |
| `vectors.f32` | Canonical vector matrix and passage keys |
| `provenance.json` | Source identities, content digests, revisions, and publication provenance |
| `vectors.usearch` | Optional HNSW graph for the declared USearch profile |

Model weights and vocabulary files are external assets. A bundle does not
contain them. Its embedding profile declares exact model and tokenizer
hashes, dimensions, normalization, token rules, passage window, overlap,
recipes, and inference policy. A query embedder must match these operational
fields. A logical profile label does not change compatibility.

The bundle digest is SHA-256 over the canonical manifest without its
`bundle_digest` field. Canonical JSON follows
[RFC 8785](https://www.rfc-editor.org/rfc/rfc8785/), checked on 2026-10-28.
The manifest codec accepts integer numeric tokens. It rejects decimal and
exponent spellings before conversion. Payload file lengths and SHA-256 hashes
form part of the manifest identity. Runtime configuration supplies an
independent expected bundle digest.

SQLite schema version 1 stores source bodies as complete original UTF-8
text. The 4 MiB document bound applies before a body read. Stored text and
identities must agree with provenance. References to missing local documents
have no target identity. External references remain non-fetchable metadata.
Canonical names use a logical namespace independent of host filesystem paths.
Aliases do not shadow packaged documents and cannot form chains.

The root is packaged `README.md`, then packaged `llm.txt`, otherwise null.
Directory defaults apply the same precedence. Front matter is present, absent,
or invalid. Absent metadata is an empty object; invalid metadata retains an
explicit diagnostic. The document text remains complete in either case.

Vector rows use little-endian float32 values. Matrix dimensions, row counts,
normalized values, keys, and the SQLite row map must agree. HNSW adds a pinned
USearch serialization contract, cosine metric, float32 values, dimensions,
connectivity, and passage keys. Its expansion settings are declared in the
manifest; the native file does not store those settings. The reader applies
the declared search setting.

Payload files and ancestor paths cannot be symbolic links. SQLite sidecars
are rejected. The reader checks database integrity, schema, foreign keys,
FTS content, source hashes, reference targets, and vector relationships.
Read-only handles retain the opened generation. Publication ownership or
read-only mounts keep all bytes unchanged during use.
