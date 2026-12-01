---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: bundle_build
scope: offline_bundle_creation
primary_types:
  - TBuildConfig
  - TBundleManifestData
related_docs:
  - ingestion.md
  - storage.md
  - vector.md
invariants:
  - bundle publication uses a sibling staging directory
  - a published bundle is immutable
  - vector rows use canonical little-endian float32 values
---

# Bundle creation

`opc-pack` creates an immutable bundle from a build configuration. The
configuration selects source roots, document and search rules, one embedding
profile, storage limits, and the final output directory.

The `build` command accepts a configuration path. Without a corpus name, each
configured corpus is built at its configured output path. A corpus name selects
one corpus. An output path override is valid only when one corpus is selected.
The command rejects an output path that already exists.

Each build uses a sibling staging directory on the output filesystem. The
builder writes the SQLite catalog, canonical vector matrix, provenance record,
and manifest into that directory. It verifies the completed stage before the
directory becomes visible at the final output path. An interrupted build
removes only its owned stage. A completed output directory remains unchanged.

The builder retains at most 512 MiB of source and publication text for one
corpus. The retained-byte estimate includes document, reference, and chunk
record overhead. The budget also reserves 80 MiB for one maximum-size
tokenizer working set and four embedding batches: one batch in use, one under
preparation, and at most two queued batches.
During UTF-8 normalization, the current document can add at most one document
limit and its normalization buffer to the retained total. Individual document
limits also apply during discovery. A producer tokenizes passages while the
single embedding consumer writes vector and catalog rows. Vector rows are
streamed to the matrix file. Model and tokenizer assets remain external inputs.
The initial builder profile is the pinned MiniLM profile. Unsupported profiles
fail before the builder creates a stage.

The `verify` command checks the manifest and the integrity of the immutable
payload files. The `inspect` command performs the same checks and reports the
bundle identity, root selection, model and tokenizer requirements, record
counts, unresolved local links, and reader compatibility.

The `runtime-config` command verifies an existing bundle and writes a stdio
runtime configuration as JSON on stdout. NodePusher 0.3.0 writes the
configuration through a streaming string sink with two-space indentation. `--bundle PATH` identifies the
bundle. `--model-directory PATH` selects the local model directory, or
`--text-only` selects an explicit configuration without models. The two
options are mutually exclusive. The output contains absolute paths, the
verified bundle digest, and the declared model and tokenizer hashes. Model
file checks occur when the service loads that configuration.
`--inference-limit N` selects a value from 1 through 1024; its default is two.
The command requires no Python helper.
