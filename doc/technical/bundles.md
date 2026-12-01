---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: immutable_bundles
scope: verified bundle contents and read behavior
primary_types:
  - TBundleManifestData
  - IBundleReader
related_docs:
  - storage.md
  - vector.md
invariants:
  - a bundle digest identifies one complete payload set
  - published payload files are opened read-only
---

# Bundles

A bundle is an immutable directory for one index generation. The directory
contains `manifest.json`, `documents.sqlite`, a vector matrix, and
`provenance.json`. An HNSW bundle also contains `vectors.usearch`. The model
and tokenizer files are external runtime assets. They are identified by
digests in the declared embedding profile.

## Manifest identity

The manifest declares the bundle format, reader compatibility, search profile,
embedding profile, payload paths, payload sizes, payload hashes, document
counts, and root document name. Its bundle digest is the RFC 8785 canonical
JSON digest of the manifest object without the `bundle_digest` member. The
configured digest is an external pin for the expected bundle generation.

The canonical JSON rule follows [RFC 8785](https://www.rfc-editor.org/rfc/rfc8785/),
checked on 2026-10-28.

The reader accepts only supported schema, reader, storage, vector, tokenizer,
and index versions. The manifest schema has a closed set of fields. Each
payload path is relative to the bundle directory and has no parent traversal
component. Payload files are regular files without symbolic links. Their byte
lengths and SHA-256 digests match the manifest.

## Database records

The SQLite database uses schema version 1. Verification checks its application
identifier, schema metadata, SQLite integrity result, foreign keys, and source,
chunk, and vector counts. Source names are canonical logical names. Each source
body has valid UTF-8, a matching byte count and content digest, and a matching
source identity. Stored front matter states and values agree between source
and chunk records.

Each reference target identity names the same canonical source as its stored
target name. The manifest root is `README.md` when that document is packaged.
Otherwise, it is `llm.txt` when that document is packaged. It is absent when
neither document is packaged. FTS row IDs, bodies, and headings match the
stored passages and chunks.
Provenance records agree with source identities, content digests, revisions,
media types, byte lengths, and canonical URIs. The `document_aliases` metadata
value is canonical JSON. An alias does not shadow a document, and its target
is a packaged canonical document. Alias chains are invalid.

## Vector records

The vector matrix uses little-endian float32 rows. Its dimensions, row count,
format version, and normalized vector values agree with the manifest. SQLite
maps every passage to one unique contiguous matrix row. The matrix passage keys
match the database mapping. An HNSW index uses the declared USearch version,
cosine metric, float32 type, and serialization compatibility marker. Its
dimensions and passage keys match the canonical matrix. The loaded graph's
connectivity matches the manifest. USearch does not store the expansion
settings in its file metadata. The manifest records those settings, and the
reader applies the declared search setting when it opens the index.

## Read behavior

The bundle reader opens SQLite and vector payloads in read-only mode. It keeps
the resolved bundle paths and the underlying readers for the reader lifetime.
The deployment keeps each versioned bundle directory immutable during this
period. A read-only mount or ownership controls preserve the same payload bytes
for the full reader lifetime.
Document identity, front matter, chunks, passages, references, and text search
come from the packaged database. Canonical document reads do not consult source
paths on the host.

The resolver accepts canonical document names and configured aliases. A
directory name selects its packaged `README.md`, then its packaged `llm.txt`.
Relative links resolve from the source document directory. External links
remain external references. A missing local link has no target identity.
