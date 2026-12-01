{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: sqlite_bundle_validation
notes:
  - this checks immutable database integrity without enabling writes
  - schema and count checks use the frozen storage contract
---
}
unit Opc.Store.SQLite.Validate;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses Opc.Core.Types, Opc.Store.SQLite.API;

procedure ValidateSQLiteBundle(const APath: UTF8String;
  const AManifest: TBundleManifestData; const ALibrary: ISQLiteLibrary);

implementation

uses Opc.Core.Errors, Opc.Store.SQLite.Schema;

procedure Corrupt(const AMessage: string);
begin
  raise EOpcServiceError.Create(secBundleCorrupt, AMessage);
end;

function CountRows(const ADB: ISQLiteDatabase; const ASql: UTF8String): QWord;
var
  Stmt: ISQLiteStatement;
  Value: Int64;
begin
  Stmt := ADB.Prepare(ASql);
  if Stmt.Step <> SQLITE_ROW then Corrupt('SQLite count query failed');
  Value := Stmt.ColumnInt64(0);
  if Value < 0 then Corrupt('SQLite row count is negative');
  Result := QWord(Value);
end;

procedure RequireNoRows(const ADB: ISQLiteDatabase; const ASql: UTF8String;
  const AMessage: string);
var
  Stmt: ISQLiteStatement;
begin
  Stmt := ADB.Prepare(ASql);
  if Stmt.Step = SQLITE_ROW then Corrupt(AMessage);
end;

procedure ValidateSQLiteBundle(const APath: UTF8String;
  const AManifest: TBundleManifestData; const ALibrary: ISQLiteLibrary);
var
  DB: ISQLiteDatabase;
  Stmt: ISQLiteStatement;
  VersionText: ISQLiteStatement;
begin
  DB := OpenSQLiteDatabase(ALibrary, APath,
    SQLITE_OPEN_READONLY or SQLITE_OPEN_FULLMUTEX);
  try
    DB.Execute('PRAGMA query_only=ON; PRAGMA foreign_keys=ON;');
    Stmt := DB.Prepare('PRAGMA application_id');
    if (Stmt.Step <> SQLITE_ROW) or (Stmt.ColumnInt64(0) <> OPC_STORE_APPLICATION_ID) then
      raise EOpcServiceError.Create(secUnsupportedBundleVersion,
        'SQLite application identifier is unsupported');
    Stmt := DB.Prepare('PRAGMA user_version');
    if (Stmt.Step <> SQLITE_ROW) or (Stmt.ColumnInt64(0) <> OPC_STORE_SCHEMA_VERSION) then
      raise EOpcServiceError.Create(secUnsupportedBundleVersion,
        'SQLite schema version is unsupported');
    VersionText := DB.Prepare('SELECT key,value FROM metadata WHERE key IN (''schema_version'',''fts_schema_version'',''fts_tokenizer'') ORDER BY key');
    if VersionText.Step <> SQLITE_ROW then Corrupt('SQLite schema metadata is missing');
    if (VersionText.ColumnText(0) <> 'fts_schema_version') or (VersionText.ColumnText(1) <> '1') then
      raise EOpcServiceError.Create(secUnsupportedBundleVersion,
        'SQLite FTS schema version is unsupported');
    if VersionText.Step <> SQLITE_ROW then Corrupt('SQLite tokenizer metadata is missing');
    if (VersionText.ColumnText(0) <> 'fts_tokenizer') or
       (VersionText.ColumnText(1) <> OPC_FTS_TOKENIZER) then
      raise EOpcServiceError.Create(secUnsupportedBundleVersion,
        'SQLite tokenizer is unsupported');
    if VersionText.Step <> SQLITE_ROW then Corrupt('SQLite schema metadata is missing');
    if (VersionText.ColumnText(0) <> 'schema_version') or (VersionText.ColumnText(1) <> '1') then
      raise EOpcServiceError.Create(secUnsupportedBundleVersion,
        'SQLite metadata schema version is unsupported');
    Stmt := DB.Prepare('PRAGMA integrity_check');
    if (Stmt.Step <> SQLITE_ROW) or (Stmt.ColumnText(0) <> 'ok') then
      Corrupt('SQLite integrity check failed');
    RequireNoRows(DB, 'PRAGMA foreign_key_check', 'SQLite foreign key check failed');
    if CountRows(DB, 'SELECT count(*) FROM sources') <> AManifest.Counts.PackagedDocuments then
      Corrupt('SQLite source count differs from manifest');
    if CountRows(DB, 'SELECT count(*) FROM sources WHERE searchable=1') <> AManifest.Counts.SearchableDocuments then
      Corrupt('SQLite searchable source count differs from manifest');
    if CountRows(DB, 'SELECT count(*) FROM chunks') <> AManifest.Counts.Chunks then
      Corrupt('SQLite chunk count differs from manifest');
    if CountRows(DB, 'SELECT count(*) FROM passages WHERE vector_row IS NOT NULL') <> AManifest.Counts.Vectors then
      Corrupt('SQLite vector count differs from manifest');
  finally
    DB.Close;
  end;
end;

end.
