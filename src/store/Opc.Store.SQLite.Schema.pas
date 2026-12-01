{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: sqlite_schema
notes:
  - this creates the version 1 read-only bundle storage schema
  - passages_fts stores content and uses the Unicode61 tokenizer
---
}
unit Opc.Store.SQLite.Schema;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  Opc.Store.SQLite.API;

const
  OPC_STORE_SCHEMA_VERSION = 1;
  OPC_STORE_APPLICATION_ID = 1330660145;
  OPC_FTS_TOKENIZER = 'unicode61 remove_diacritics 0';
  OPC_FTS_HEADING_WEIGHT = 2.0;

procedure CreateOpcStoreSchema(const ADatabase: ISQLiteDatabase);

implementation

procedure CreateOpcStoreSchema(const ADatabase: ISQLiteDatabase);
begin
  ADatabase.Execute(
    'CREATE TABLE metadata (' +
    ' key TEXT PRIMARY KEY NOT NULL,' +
    ' value TEXT NOT NULL' +
    ') WITHOUT ROWID;' +
    'CREATE TABLE sources (' +
    ' source_id TEXT PRIMARY KEY NOT NULL CHECK(length(source_id)=64),' +
    ' canonical_name TEXT NOT NULL UNIQUE,' +
    ' revision TEXT NOT NULL,' +
    ' canonical_uri TEXT,' +
    ' content_sha256 TEXT NOT NULL CHECK(length(content_sha256)=64),' +
    ' media_type TEXT NOT NULL,' +
    ' body TEXT NOT NULL,' +
    ' byte_count INTEGER NOT NULL CHECK(byte_count>=0),' +
    ' searchable INTEGER NOT NULL CHECK(searchable IN (0,1)),' +
    ' front_matter_status TEXT NOT NULL CHECK(front_matter_status IN (''present'',''absent'',''invalid'')),' +
    ' front_matter_json TEXT,' +
    ' front_matter_diagnostic TEXT,' +
    ' CHECK((front_matter_status=''present'' AND front_matter_json IS NOT NULL AND front_matter_diagnostic IS NULL)' +
    ' OR (front_matter_status=''absent'' AND front_matter_json IS NULL AND front_matter_diagnostic IS NULL)' +
    ' OR (front_matter_status=''invalid'' AND front_matter_json IS NULL AND front_matter_diagnostic IS NOT NULL))' +
    ');' +
    'CREATE TABLE chunks (' +
    ' chunk_id TEXT PRIMARY KEY NOT NULL CHECK(length(chunk_id)=64),' +
    ' source_id TEXT NOT NULL REFERENCES sources(source_id) ON DELETE CASCADE,' +
    ' ordinal INTEGER NOT NULL CHECK(ordinal>=0),' +
    ' heading_path_json TEXT NOT NULL,' +
    ' heading_text TEXT NOT NULL,' +
    ' line_start INTEGER NOT NULL CHECK(line_start>=1),' +
    ' line_end INTEGER NOT NULL CHECK(line_end>=line_start),' +
    ' body TEXT NOT NULL,' +
    ' front_matter_status TEXT NOT NULL CHECK(front_matter_status IN (''present'',''absent'',''invalid'')),' +
    ' front_matter_json TEXT,' +
    ' UNIQUE(source_id,ordinal),' +
    ' UNIQUE(chunk_id,source_id),' +
    ' CHECK((front_matter_status=''present'' AND front_matter_json IS NOT NULL)' +
    ' OR (front_matter_status IN (''absent'',''invalid'') AND front_matter_json IS NULL))' +
    ');' +
    'CREATE TABLE document_references (' +
    ' reference_id INTEGER PRIMARY KEY,' +
    ' origin_source_id TEXT NOT NULL REFERENCES sources(source_id) ON DELETE CASCADE,' +
    ' origin_chunk_id TEXT,' +
    ' ordinal INTEGER NOT NULL CHECK(ordinal>=0),' +
    ' kind TEXT NOT NULL CHECK(kind IN (''markdown_link'',''related_doc'',''root_default'')),' +
    ' name TEXT NOT NULL,' +
    ' original_target TEXT NOT NULL,' +
    ' target_source_id TEXT REFERENCES sources(source_id),' +
    ' label_text TEXT,' +
    ' anchor TEXT,' +
    ' available INTEGER NOT NULL CHECK(available IN (0,1)),' +
    ' external_uri TEXT,' +
    ' availability_reason TEXT,' +
    ' FOREIGN KEY(origin_chunk_id,origin_source_id) REFERENCES chunks(chunk_id,source_id),' +
    ' UNIQUE(origin_source_id,origin_chunk_id,ordinal),' +
    ' CHECK((available=1 AND (target_source_id IS NOT NULL OR external_uri IS NOT NULL))' +
    ' OR (available=0 AND availability_reason IS NOT NULL)),' +
    ' CHECK(external_uri IS NULL OR (available=0 AND target_source_id IS NULL))' +
    ');' +
    'CREATE INDEX document_references_origin ON document_references(origin_source_id,origin_chunk_id,ordinal);' +
    'CREATE UNIQUE INDEX document_references_document_ordinal ON document_references(origin_source_id,ordinal) WHERE origin_chunk_id IS NULL;' +
    'CREATE TRIGGER document_references_target_name_insert BEFORE INSERT ON document_references' +
    ' WHEN NEW.target_source_id IS NOT NULL AND NOT EXISTS' +
    ' (SELECT 1 FROM sources WHERE source_id=NEW.target_source_id AND canonical_name=NEW.name)' +
    ' BEGIN SELECT RAISE(ABORT,''reference target source and name differ''); END;' +
    'CREATE TRIGGER document_references_target_name_update BEFORE UPDATE OF target_source_id,name ON document_references' +
    ' WHEN NEW.target_source_id IS NOT NULL AND NOT EXISTS' +
    ' (SELECT 1 FROM sources WHERE source_id=NEW.target_source_id AND canonical_name=NEW.name)' +
    ' BEGIN SELECT RAISE(ABORT,''reference target source and name differ''); END;' +
    'CREATE TABLE passages (' +
    ' passage_id INTEGER PRIMARY KEY CHECK(passage_id>=0),' +
    ' chunk_id TEXT NOT NULL REFERENCES chunks(chunk_id) ON DELETE CASCADE,' +
    ' ordinal INTEGER NOT NULL CHECK(ordinal>=0),' +
    ' line_start INTEGER NOT NULL CHECK(line_start>=1),' +
    ' line_end INTEGER NOT NULL CHECK(line_end>=line_start),' +
    ' body TEXT NOT NULL,' +
    ' vector_row INTEGER UNIQUE CHECK(vector_row IS NULL OR vector_row>=0),' +
    ' UNIQUE(chunk_id,ordinal)' +
    ');' +
    'CREATE INDEX passages_chunk_order ON passages(chunk_id,ordinal);' +
    'CREATE VIRTUAL TABLE passages_fts USING fts5(heading,body,' +
    ' tokenize=''unicode61 remove_diacritics 0'');' +
    'PRAGMA application_id=1330660145;' +
    'PRAGMA user_version=1;'
  );
end;

end.
