---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: vector_search, float32, usearch
scope: canonical vector matrices and approximate vector search
primary_types: IVectorMatrix, TExactVectorIndex, TUsearchVectorIndex
db_tables: passages
related_docs:
  - contracts.md
  - storage.md
invariants:
  - matrix rows follow the SQLite passage vector_row mapping
  - matrix rows contain normalized finite float32 values in little-endian order
  - ANN keys are passage IDs from the canonical matrix
---

# Vector storage and search

The canonical matrix format has version 1. The matrix has no file header. Its
manifest declares the format version, dimensions, row count, data type, and
row mapping. Each value is an IEEE 754 float32 value in little-endian byte
order. Row order follows `passages.vector_row` in SQLite. Passage IDs are the
keys for ANN search and are not stored in the matrix file.

The matrix reader checks the declared byte count with checked arithmetic. It
checks each row for finite values and L2 normalization. It checks that each
passage ID has one row. The reader uses one row-sized buffer and locks stream
access when several requests share a matrix.

Exact search is the correctness reference. It computes cosine distance from
normalized vectors. Lower distances rank first. Equal distances use ascending
numeric passage IDs. Search keeps a bounded top-k heap and uses a configured
maximum row budget. Restricted searches map allowed passage IDs to rows before
ranking. An empty restricted scope returns no results.

The USearch adapter uses the pinned 2.21.0 C API with cosine distance and
float32 values. The manifest declares the engine, version, construction
settings, and serialization compatibility marker. The runtime checks the
library version and the serialized file version, key and slot types, metric,
scalar type, dimensions, row count, and key set. It rejects unsupported or
damaged ANN files as bundle corruption. The runtime opens the ANN artifact as
a read-only memory mapped view. It does not load or change the artifact.

ANN search uses the canonical matrix for every restricted scope. USearch does
not provide the required stable filter contract for this service. The adapter
serializes concurrent native search calls on one handle. It checks
cancellation before and after each native query. A native query cannot be
interrupted while the C call is running.

The `vectors.f32` matrix remains authoritative. The ANN file is a derived
acceleration structure. An ANN compatibility change requires a rebuild from
the canonical matrix. The runtime does not repair or rewrite bundle files.
