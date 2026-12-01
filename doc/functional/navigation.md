---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: document_navigation, references, publication
scope: build-time document publication and reference resolution
primary_types: TDocument, TDocumentReference, TNavigationResolver, TPublicationResult
related_docs:
  - ../technical/core.md
  - ../technical/ingestion.md
invariants:
  - reference targets resolve only from the packaged document catalog
  - external URI targets do not cause document reads
  - source identity remains separate from search selection
---

# Document navigation

Document navigation preserves complete publishable documents and resolves
their links against a canonical document catalog. The build-time publication
unit uses discovered source records and optional root-document records. It
returns full document records, search chunks, the selected root name, and
publication diagnostics.

## Document catalog

The catalog uses case-sensitive root-relative names. A direct name first
matches an exact canonical name or an explicit alias. A non-matching name uses
the shared logical-name normalizer. A leading slash marks the corpus root.
Percent escapes decode once. Dot segments normalize within the corpus root.
Escapes above the root, malformed percent escapes, backslashes, NUL, and query
components in direct names are invalid.

A trailing slash selects directory resolution. The catalog checks
README.md, then llm.txt in that directory. The root uses the same order.
Resolution does not search child directories or use a basename. A missing
exact file name does not select a directory default.

Aliases map explicit canonical names to publishable documents. An alias does
not create a document or change its search selection. The catalog rejects
duplicate aliases, aliases without a publishable target, alias chains, aliases
that shadow document names, and aliases that shadow a directory default.

## Markdown references

The Markdown reference extractor uses cmark link nodes. It includes inline and
reference-style links. It ignores images, fenced code, inline code, and front
matter text. The label, destination, and source line come from the CommonMark
tree. A source line maps to a search chunk when the document has search chunks.
Fetch-only documents retain references without a chunk identity.

An authored target is split into its path, query, and fragment before path
normalization. The query does not become part of the file name. A fragment-only
target names its source document. An explicit empty fragment remains distinct
from an absent fragment. Relative paths use the containing document directory.
A leading slash uses the corpus root. A directory path selects the ordered
directory default.

External URI schemes remain reference metadata. They are unavailable as local
documents and do not cause file or network reads. Invalid local targets and
unpublished targets remain unavailable references with diagnostics. The
unresolved-reference policy is warn by default and error for strict builds.

Reference links use the same resolver as direct document names and root
resolution. Identical edges deduplicate when their kind, origin, target,
spelling, label, anchor, and availability data match. Edges with different
labels, fragments, source chunks, or original targets remain separate.

## Related documents

Valid Markdown front matter can define related_docs or related docs. The
value is a list of non-empty strings. The configured base is repository_root
by default or document_relative. External URI values, non-list values,
non-string entries, and simultaneous use of both keys are invalid metadata.

Related-document references use the same target resolver as Markdown links.
They have kind related_doc, no label, and no source chunk. A missing local
target remains unavailable. The strict unresolved-reference policy applies to
these references.

## Publication and closure

The publishable set is separate from the searchable set. All selected
documents are published in explicit mode. Search selection is retained on
each document and does not follow links.

Root README.md and llm.txt candidates are included when present, even when
they are not selected for search. README.md is the preferred root. llm.txt
is the fallback. A missing root produces a diagnostic and is an error when the
configuration requires a root document. Nested directory defaults remain
subject to document inclusion rules.

In transitive mode, searchable documents, both root candidates, and alias
targets are the closure seeds. Available local references add targets from
the publishable catalog. Source IDs form the visited set, so cycles terminate.
An allowed but unreached document is not published in this mode. A link never
adds a source file to the allowed set.

Whole-document text and front matter remain on every published document.
Markdown source text keeps its original line endings, while search chunks use
normalized LF and NFC text. Fetch-only documents have no search chunks. Plain
text files such as llm.txt retain one complete-file text chunk only when they
are selected for search, and their Markdown-style links are still extracted.

## Fetch-size limits

Each published document is limited to 4 MiB of source bytes. The response
bound uses JSON serialization of the complete document response fields,
including front matter and all reference metadata. The bound uses maximum
index and bundle-digest field lengths and reserves additional space for the
MCP wrapper, identity, and text preview.

## Implementation status

The publication units resolve references against the packaged document
catalog. Runtime catalog readers expose the same resolver to the document and
retrieval services. The S04 gate passed on four macOS compiler and build
paths. Linux verification remains outstanding.
