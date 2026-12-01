---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: sqlite_storage, fts5
scope: version 1 document storage and lexical index
primary_types: TSQLiteStoreWriter, TSQLiteStoreReader, ITextIndex
db_tables: metadata, sources, chunks, document_references, passages, passages_fts
invariants:
  - finalized stores have no WAL, shared-memory, or rollback-journal sidecar
  - a passage row and its FTS row share one passage ID
  - read connections are read-only and query-only
  - each reader holds a separate read-only FTS connection for its lifetime
  - FTS progress callbacks are removed before their statement and state are released
---

# SQLite storage

The storage units use the pinned SQLite 3.54.1 C API through a dynamically loaded library. The loader requires the exact version and FTS5 support. A library path is an explicit input. The database and statement interfaces keep the loaded library alive while native handles are open.

## Version 1 tables

The `metadata` table stores the schema version, FTS schema version, tokenizer, and final record counts. `sources` stores the canonical logical name, source ID, content digest, original body, byte count, searchable state, and front matter state. A source body is stored as UTF-8 text with its original bytes preserved.

`chunks` stores source order, heading path, source lines, full chunk text, and front matter state. `passages` stores a numeric passage ID, chunk ID, per-chunk ordinal, source lines, body, and optional vector row. Unique constraints keep source ordinals, chunk ordinals, passage IDs, and non-null vector rows stable.

`document_references` stores origin, reference kind, original target, resolved name, optional target source ID, label, anchor, availability, and reason. Foreign keys connect origins and available local targets to packaged source rows.
Document-level references have a unique ordinal within their source. A target source ID must name the same canonical document as the reference. External URIs remain non-fetchable metadata.

`passages_fts` is a content-bearing FTS5 table. Its row ID equals the passage ID. It indexes a heading column and passage body with the `unicode61 remove_diacritics 0` tokenizer. The heading weight is `2.0`; the body weight is `1.0`.

## Writing and finalization

The writer creates a new database and rejects an existing path. It uses bound parameters and one immediate transaction for record writes. Source insertion checks canonical names, UTF-8, byte count, SHA-256, source identity, and front matter state. Chunk and passage insertion checks their explicit ranges and normalized identity inputs. Passage insertion also creates the matching FTS row.

Finalization writes stable counts, runs the FTS integrity command, commits, optimizes, checks SQLite integrity and foreign keys, and checks the FTS and passage counts. It closes the database and fails if a WAL, shared-memory, or rollback-journal file remains. Destruction before finalization rolls back and removes the unfinished store and its sidecars.

## Reading and ranking

The reader opens the file read-only and enables SQLite query-only mode. It checks the application ID, schema version, FTS version, and tokenizer. It opens a separate read-only, query-only FTS connection during construction. This connection stays with the reader's text index. Source identity and front matter reads select metadata columns without selecting or materializing the body. Full source reads verify the byte count, content digest, and source ID.

FTS queries use a quoted phrase. A quote inside a query is doubled. Operators such as `AND`, `OR`, `NEAR`, and punctuation remain query text; the caller cannot provide FTS5 syntax. A restricted search uses bound passage IDs in the SQL `WHERE` clause before ranking and limiting. Large scopes are split into groups of at most 800 IDs. Cancellation checks run during ID binding and between groups.

The FTS connection serializes searches. A caller that waits for the search lock checks cancellation during the wait. Each query installs a SQLite progress callback. The callback checks cancellation during SQLite virtual-machine work. It catches callback exceptions and returns an interrupt code; no exception crosses the C boundary. After SQLite returns, the connection removes the callback before it releases the statement and callback state. The original token then reports cancellation or deadline expiry through its typed service error.

Each restricted group returns at most the requested candidate limit. The text index merges one group at a time and trims the combined candidates to the same limit after each group. The temporary combined list holds at most twice the requested limit. The final order is descending score and ascending passage ID, with duplicate IDs removed before the final limit.

FTS5 returns lower-is-better BM25 values. The public score is the negated BM25 value, so a higher score is better. Equal scores use ascending numeric passage IDs. SQLite FTS5 ranking behavior is documented at [SQLite FTS5](https://www.sqlite.org/fts5.html) and was checked on 2026-10-27. The C API is documented at [SQLite C API](https://www.sqlite.org/c3ref/intro.html) and was checked on 2026-10-27.
