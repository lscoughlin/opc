---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: retrieval_evaluation, capacity, resource_measurements
scope: measured_retrieval_quality_and_resource_use
primary_types:
  - TSearchRequest
  - TSearchResult
related_docs:
  - ../functional/retrieval.md
  - bundles.md
  - catalog.md
invariants:
  - each result refers to one measured bundle digest and model profile
  - capacity claims do not exceed the measured passage count
---

# Retrieval evaluation

This report records an evaluation on 2026-10-28. The host was an Apple M4
MacBook Air with 10 CPU cores and 16 GB of memory. The operating system was
macOS 27.0.1. The compiler was Free Pascal 3.2.4-rc2 for aarch64-darwin. The
evaluation used the pinned quantized all-MiniLM-L6-v2 model and its pinned
WordPiece tokenizer.

## Evaluation input

The checked-in evaluation corpus has three documents: `README.md`, `guide.md`,
and a long Markdown document in `test/evaluation/corpus/long.md`. The judged
query set covers lexical, semantic, mixed, heading-only, long-document,
path-scoped, and root-navigation cases. Each query declares its relevant
documents and the search modes under test. Each query mode has two warmup
runs followed by ten measured repeats.

The exact bundle digest is
`ac7fc7eafd28c5827a084fcb53cd163264bfb8ce55f8d35b2efea8ede81ceb0f`. The
HNSW bundle digest is
`2dc80cb83157b9d176b500082304af43e3736b8065189dc72b3e40a9b47ee546`. Each
bundle contains 3 packaged documents, 4 chunks, and 14 vectors at 384
dimensions. The exact bundle payload and manifest total 205,201 bytes. The
HNSW bundle totals 229,211 bytes, including its 23,632-byte graph file.

## Retrieval quality

Exact cosine and HNSW return the same passage IDs in the top ten for every
tested vector query. Measured ANN recall@10 is 1.0 for the unfiltered and
path-scoped query cases. This result applies to the 14-passage bundle only.

The semantic query has zero lexical recall and full vector and hybrid recall
for its two judged documents. The hybrid result has nDCG@10 of 1.0 on that
case. The lexical verification query has recall@10 and nDCG@10 of 1.0 in both
text and hybrid modes. The mixed overview, heading-only, long-document, and
scoped cases also have recall@10 of 1.0 in their tested modes. The heading
query over the single long document returns two chunks from that document,
which gives document diversity of 0.5 for that result set. Search returns
distinct chunks; document diversity can be lower when one document supplies
several relevant chunks.

The passage window and overlap remain fixed at 192 and 32 tokens. The
evaluation did not compare other chunking settings.

## Resource measurements

Fresh exact and HNSW builds took 1.68 seconds and 1.50 seconds on this host.
Five `opc-pack verify` runs had median durations of 8.56 milliseconds for
the exact bundle and 9.29 milliseconds for the HNSW bundle. These verify
durations do not include model creation.

Five text-only catalog startups had median durations of 8.91 milliseconds
for the exact bundle and 13.44 milliseconds for the HNSW bundle. Five
model-enabled startup samples had medians of 482.00 milliseconds and 474.05
milliseconds. Model-enabled startup includes bundle verification, catalog
construction, asset checks, and ONNX session creation. The difference from
text-only startup is an approximate model-startup cost, not a separately
instrumented ONNX phase.

With a four-request inference admission limit, warm single-request p95 values
were 0.07–0.63 milliseconds for text mode, 91.4–133.9 milliseconds for vector
mode, and 82.6–142.9 milliseconds for hybrid mode across the judged cases.
Root navigation had a p95 of 0.07 milliseconds. Ten root document reads took
1.067 milliseconds in total, and ten front matter reads took 0.415
milliseconds. Root navigation and front matter use document metadata and
reader paths that do not call the embedder. The document tests also verify
that front matter reads do not materialize the document body.

The evaluator's full run with the four-request inference limit had a measured
maximum resident set of 182,386,688 bytes (174.0 MiB). The measurement used
Darwin child-process resource accounting and covered this small catalog only.

The four-worker test ran ten rounds of four simultaneous hybrid queries. With
the runtime's inference limit set to two, 20 of 40 requests were admitted and
20 returned `Semantic inference capacity is full`; the p95 latency among
admitted requests was 145.5 milliseconds. With the limit set to four, all 40
requests were admitted, the request p95 was 295.3 milliseconds, and the last
round took 320.0 milliseconds. This four-request setting met the initial
500-millisecond p95 target on this host and corpus. It is a measured setting
for this small profile, not a capacity guarantee for larger bundles.

## Limits and tuning work

The measured operating envelope is one MiniLM profile, three documents, 14
passages, and four simultaneous hybrid requests with the inference limit set
to four. This scope reduction leaves the planned 10,000- and 100,000-passage
sizes and a larger stress corpus unmeasured. The 100,000-passage 2 GiB memory
target remains unverified. Those scales remain open capacity and tuning tasks.
Passage-window and overlap tuning, large-catalog build throughput, and
concurrent memory at target corpus sizes also remain open measurements.

The tested exact and HNSW bundles have identical source and vector inputs,
and their file-level digests are recorded above. This small test does not
establish bitwise reproducibility across hardware or library versions.

## Reproduction

The evaluation JSON, corpus, and build configurations are in
`test/evaluation/`. The native `opc-pack runtime-config` command verifies the
bundle and pins a runtime configuration to its digest and model hashes. The following commands
show a fresh build and a quality evaluation. Output directories are unique
because bundle publication does not replace an existing directory.

```sh
export OPC_SQLITE_LIBRARY_PATH="$(tools/native-library-path.sh sqlite)"
export OPC_USEARCH_LIBRARY_PATH="$(tools/native-library-path.sh usearch)"

out/fpc/aarch64-darwin/Debug/opc-pack build \
  --config test/evaluation/build-exact.json --corpus evaluation \
  --output /private/tmp/opc-eval-exact

out/fpc/aarch64-darwin/Debug/opc-pack build \
  --config test/evaluation/build-hnsw.json --corpus evaluation \
  --output /private/tmp/opc-eval-hnsw

mkdir -p /private/tmp/opc-evaluation
out/fpc/aarch64-darwin/Debug/opc-pack runtime-config \
  --bundle /private/tmp/opc-eval-exact \
  --model-directory assets/models/all-MiniLM-L6-v2 --inference-limit 4 \
  > /private/tmp/opc-evaluation/runtime-exact.json
out/fpc/aarch64-darwin/Debug/opc-pack runtime-config \
  --bundle /private/tmp/opc-eval-hnsw \
  --model-directory assets/models/all-MiniLM-L6-v2 \
  > /private/tmp/opc-evaluation/runtime-hnsw.json

make -o native-test-libs build-evaluation BUILD_MODE=Debug

out/fpc/aarch64-darwin/Debug/opc-retrieval-evaluation \
  --config /private/tmp/opc-evaluation/runtime-exact.json \
  --ann-config /private/tmp/opc-evaluation/runtime-hnsw.json \
  --queries test/evaluation/queries.json --warmups 2 --repeats 10

python3 test/evaluation/measure.py \
  --executable out/fpc/aarch64-darwin/Debug/opc-retrieval-evaluation \
  --config /private/tmp/opc-evaluation/runtime-exact.json \
  --queries test/evaluation/queries.json --warmups 2 --repeats 10 \
  --output /private/tmp/opc-evaluation/limit4.jsonl
```

The evaluation executable is built from
`test/evaluation/opc-retrieval-evaluation.lpr` with the repository's Debug
FPC options. `--startup-only` isolates catalog startup. The `--text-only`
option of `opc-pack runtime-config` creates a catalog-only
comparison configuration. The native command accepts `--inference-limit N` for
admission-limit measurements. Five startup samples per mode and five bundle
verification runs produced the reported medians. The runner emits JSON lines
with judged quality, latency, ANN passage recall, and concurrent admission
results.
