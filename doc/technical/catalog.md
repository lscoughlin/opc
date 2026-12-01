---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: runtime_catalog
scope: runtime catalog loading, readiness and lifecycle
primary_types:
  - TRuntimeConfig
  - ICatalogGeneration
  - IRuntimeLifecycle
  - IRuntimeRequestLease
invariants:
  - only bundles that match configured external digests enter a generation
  - a generation is visible only after all allowed indexes open successfully
  - each request lease keeps its generation alive until the lease is released
---

# Runtime catalog

The runtime configuration defines the index set, model mapping, limits and
readiness policy. The configuration parser validates the closed version 1
format before catalog loading. Relative configuration paths resolve from the
configuration directory.

## Catalog generations

The catalog loader skips indexes whose `allowed` value is false. It opens each
allowed bundle through the verified bundle reader. The configured bundle digest
is an external pin. A bundle with a different digest cannot enter the
generation. At least one configured index is allowed.

Each index summary includes the configured index name, corpus revision, bundle
digest and document, chunk and vector counts. The summary lists text search as
available. It also lists vector and hybrid search when the matching local model
is ready.

The configured index name is the runtime logical name. It can differ from the
index name in the bundle manifest. The bundle reader implements both
`IBundleReader` and `IDocumentResolver`. The verified reader owns its read-only
database and vector resources.

The loader builds a candidate generation before it publishes that generation.
If any allowed bundle fails verification or opening, the candidate fails. The
runtime lifecycle has no live reload operation in version 1. A new generation
starts in a new runtime process.

## Local models and readiness

Model mappings match a bundle by its model and tokenizer digests. The runtime
uses local model files and does not download model files. The ONNX asset checker
validates the model, vocabulary, runtime library and model asset manifest
against pinned values. `OPC_ONNXRUNTIME_LIBRARY_PATH` selects the ONNX Runtime
library. `OPC_MODEL_ASSETS_MANIFEST_PATH` selects the model asset manifest. The
default manifest path is `build/dependencies/model-assets.json` for a source
checkout. An installed package launcher sets the manifest path to
`share/opc/model-assets.json` in its own package directory. The launcher also
sets package paths for SQLite, USearch, and ONNX Runtime. Its HTTP profile sets
`OPENSSL_LIBPATH` to the package library directory.

One embedder instance is shared when all operational embedding profile fields
match, including special-token data. The profile identifier is a logical label
and does not change session compatibility. The absence of a matching runtime
mapping is semantic unavailability. A text-only policy can accept that state.
An incompatible bundle profile or model asset bytes that differ from their
pinned digests are bundle corruption and cannot be used.

With required semantic readiness, a missing model mapping or unavailable local
model prevents catalog creation. With text-only readiness allowed, an
unavailable local model permits a catalog without vector or hybrid modes. The
catalog records that semantic readiness is false. Other errors still fail
catalog creation.

## Admission and request lifetime

The lifecycle admits requests up to `max_in_flight`. Requests above this limit
receive an overload error. A request lease holds the catalog generation used
for that request. It also holds the shared shutdown cancellation token. A
request cancellation token is combined with the shutdown token. A detached
response retains the same lease until its work and response lifetime end.

The lease admits inference up to `max_inference_in_flight`. An inference slot
remains held until the lease releases it or the lease ends. This is a bounded,
non-blocking admission check.

Shutdown stops new request admission and cancels the shared token. Existing
leases keep their catalog resources alive. `WaitForDrain` reports whether all
request and inference leases have ended. A zero timeout uses the configured
`shutdown_drain_timeout_ms`; a timeout does not release outstanding leases.
Liveness is false after shutdown starts. Readiness requires a published
generation and, when semantic readiness is required, a ready semantic model.

## Local runtime libraries

`OPC_SQLITE_LIBRARY_PATH` selects the SQLite library. `SQLITE_LIBRARY_PATH` is
the fallback environment name. If both are absent, the runtime uses the
platform SQLite library name. `OPC_USEARCH_LIBRARY_PATH`
selects the USearch library. Its default is the local build output path for the
current platform. An installed package launcher sets the SQLite and USearch
paths to files in the package. `OPC_MAX_EXACT_SCAN_ROWS` sets the maximum exact
vector scan size. Model assets remain local deployment inputs and are never
downloaded.
