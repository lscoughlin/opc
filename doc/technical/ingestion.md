---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: ingestion, discovery, markdown, yaml, passages
scope: build-time source configuration and text ingestion
primary_types: TBuildConfig, TDiscoveredSource, TChunk, TPassage
related_docs:
  - build.md
  - core.md
invariants:
  - source identity uses original source bytes
  - chunk and passage text uses LF and NFC normalized text
  - searchable documents are a subset of publishable documents
---

# Source ingestion

Source ingestion reads configured corpus files and prepares their identities,
text, metadata, chunks, and passages. Publication selection and search
selection are separate. A publishable document can have no search chunks.

## Build configuration

The build configuration is YAML converted to the OPC JSON value subset. It has
a closed versioned schema. Relative filesystem paths resolve from the
configuration directory. A corpus declares source roots, document include and
exclude patterns, search include and exclude patterns, a revision, and an
embedding profile. The corpus also declares linked-document closure, aliases,
and the base for front matter `related_docs` names.

Each source root has a physical path and a logical prefix. The logical prefix
is empty or a canonical root-relative document name. Source names use forward
slashes. The source roots cannot repeat the same path and prefix pair.

Document include patterns are required. If document exclusions are absent,
the default exclusions are `.git/**`, `node_modules/**`, `target/**`,
`build/**`, `.cache/**`, and `out/**`. An explicit exclusion list replaces
these defaults. Optional source patterns must match exact document include
patterns. `symlink_policy` accepts only `reject`.

Search include patterns are required. A search match outside the publishable
document set is an error. Search exclusions remove matches from the searchable
set. `linked_documents` is `explicit` by default. Explicit mode publishes all
selected documents and the root README.md and llm.txt files when present.
Transitive mode starts with searchable documents, root candidates, and alias
targets. It follows available local references inside the publishable
catalog. Unreached source files are not published in transitive mode.
`related_docs_base` is `repository_root` by default and can be
`document_relative`.

Glob matching is case-sensitive. `*` and `?` match within one path segment;
`**` matches across path segments. Source discovery validates each pattern.
Every required document include pattern has at least one source match.
Optional include patterns can have no match.

The configuration can require a root document. Root selection checks
`README.md`, then `llm.txt`. When neither file is present, the build has a
diagnostic; the required-root setting makes the missing root an error. The
unresolved-reference policy is `warn` by default and can be `error`.

## Source discovery and identity

Discovery walks each source root in sorted logical-name order. It rejects a
symbolic link in a source path, including links in excluded paths. Configured
output directories are excluded from discovery. Candidate names that map to
the same logical name are grouped. Identical source bytes deduplicate to one
document; different bytes for one logical name are an error.

The input bytes remain available as `RawBytes`. The SHA-256 content digest and
source ID use those original bytes. A source ID also includes the canonical
logical name. The normalized text is a separate value. It must be valid UTF-8;
CRLF and CR become LF, then Unicode NFC normalization is applied.

An optional source can be skipped when reading, UTF-8 validation, or
normalization fails. Discovery returns an `optional_source_skipped`
diagnostic for that source. These diagnostics are distinct from a successful
document result. Required source failures stop discovery.

The searchable flag is true only when a name matches a search include, does
not match a search exclusion, and remains publishable. Source discovery does
not add a document because another document links to it. Navigation closure
and alias validation are handled after discovery.

## YAML and front matter

The YAML bridge parses one document and exposes scalar tags, styles, and
implicit-tag flags to the Pascal converter. The converter accepts the declared
YAML 1.2 Core JSON-compatible subset and returns an immutable JSON value.
Mapping keys are strings. Duplicate keys, unsupported tags, invalid tag and
value combinations, and non-mapping roots are errors. Alias cycles and
configured alias, depth, expanded-value, and expanded-scalar-byte limit
violations are errors. This strict converter is used for configuration and
metadata values.

Markdown front matter is recognized only when the first line is exactly
`---`. A later line exactly equal to `---` closes the block. A valid mapping
has status `present`; a whitespace-only block is a present empty mapping.
Invalid YAML or a missing closing delimiter has status `invalid`, no JSON
value, and a diagnostic. Text without an opening delimiter has status
`absent`. The body remains available when metadata is invalid.

The build configuration names the recognized `related_docs` and `related docs`
keys and selects their path base. Their resolution belongs to document
navigation. A valid front matter mapping stays separate from the source body.
Whole-file YAML documents use a separate adapter. It retains their UTF-8 text
and one whole-file chunk without applying the strict configuration converter.
Invalid YAML syntax is therefore document content, not a build configuration
error. The plain UTF-8 text adapter has the same whole-file chunk boundary and
does not interpret Markdown heading markers. Invalid UTF-8 fails either
adapter. Their media types are `application/yaml` and
`text/plain; charset=utf-8`.

Both adapters derive the source identity and content digest from the canonical
document name and exact source bytes. The stored whole-document text retains
its original line endings. The chunk text uses LF line endings and NFC
normalization, has no heading path, and records the complete source line range.
Both adapters set front matter to `absent` and retain the searchable flag.

## Markdown chunks

Markdown input is normalized before parsing. cmark parses source positions.
Front matter bytes are replaced with spaces in the parser input while their
line positions remain fixed. Each CommonMark heading starts a section. Content
before the first heading is a preamble section. Heading paths contain the
active parent headings. A heading-like line inside a fenced code block does
not start a section.

Chunk text is a source slice from normalized Markdown. The slice is not
trimmed. Each chunk stores its source ID, ordinal, heading path, source line
range, front matter state and value, and stable chunk ID. Chunk identity uses
the source identity, chunking policy, structural position, and normalized
chunk content. An empty slice does not create a chunk.

The Markdown chunker uses cmark for section boundaries and collects headings.
A separate cmark-based extractor collects inline and reference-style links
for document navigation. It ignores images, code, and front matter.

## Passage windows

Passages are ordered windows over tokenizer spans in the canonical chunk
text. A span uses zero-based, half-open byte offsets. A window keeps complete
tokens and can overlap the previous window. The effective body capacity is
the maximum sequence length minus the special tokens and heading or recipe
prefix tokens. A requested window is reduced when that capacity is smaller.

The window builder rejects empty or unordered spans, spans outside the chunk,
invalid overlap, and sequence budgets without room for a body token. Repeated
token spans for a source scalar are kept together when they fit the window.
Each passage stores its chunk ID, ordinal, source line range, text, and numeric
passage ID. The complete chunk remains separate from its passages. A chunk
with no token spans produces one passage containing the complete chunk text.

The tokenizer supplies token spans. Passage windows do not perform tokenization
or modify chunk text. Stable parent mapping comes from the stored chunk ID.

## Verification status

Focused tests cover Unicode normalization, YAML conversion, front matter,
Markdown chunking, passage windows, and whole-file adapters. The native
Unicode normalization probe covers the pinned Unicode 18.0.0 corpus. The S03
gate passed on four macOS compiler and build paths. Linux verification remains
outstanding.
