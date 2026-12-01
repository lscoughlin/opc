{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: bundle_verification
notes:
  - this verifies immutable payload hashes before bundle access
  - model assets remain external runtime inputs
---
}
unit Opc.Bundle.Verify;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  Opc.Core.Types, Opc.Store.SQLite.API, Opc.Vector.Usearch.API;

function VerifyBundle(const ABundlePath: UTF8String;
  const AExpectedDigest: TOpcOptionalString;
  const ASQLiteLibrary: ISQLiteLibrary;
  const AUsearchAPI: IUsearchAPI = nil): TBundleManifestData;

implementation

uses
  BaseUnix, Classes, SysUtils, fpjson, Opc.Bundle.Manifest,
  Opc.Bundle.Provenance, Opc.Core.Errors, Opc.Core.Hash, Opc.Core.Json,
  Opc.Core.Paths, Opc.Core.Utf8, Opc.Store.SQLite.Reader,
  Opc.Store.SQLite.Validate, Opc.Vector.Matrix, Opc.Vector.Usearch;

type
  TUtf8Array = array of UTF8String;

procedure Corrupt(const AMessage: string);
begin
  raise EOpcServiceError.Create(secBundleCorrupt, AMessage);
end;

function ReadBytes(const APath: UTF8String; AMaximumBytes: QWord): TBytes;
var
  Stream: TFileStream;
begin
  Stream := TFileStream.Create(string(APath), fmOpenRead or fmShareDenyWrite);
  try
    if (QWord(Stream.Size) > AMaximumBytes) or
       (QWord(Stream.Size) > QWord(High(SizeInt))) then Corrupt('Bundle text file is too large');
    SetLength(Result, SizeInt(Stream.Size));
    if Length(Result) > 0 then Stream.ReadBuffer(Result[0], Length(Result));
  finally
    Stream.Free;
  end;
end;

function HashFile(const APath: UTF8String; AMaximumBytes: QWord): UTF8String;
var
  Stream: TFileStream;
  Digest: TSha256Bytes;
begin
  Stream := TFileStream.Create(string(APath), fmOpenRead or fmShareDenyWrite);
  try
    Digest := Sha256Stream(Stream, nil, AMaximumBytes);
    Result := DigestToHex(Digest);
  finally
    Stream.Free;
  end;
end;

function BytesUtf8(const ABytes: TBytes; const AContext: string): UTF8String;
var
  I: SizeInt;
begin
  SetLength(Result, Length(ABytes));
  for I := 0 to High(ABytes) do Result[I + 1] := AnsiChar(ABytes[I]);
  try
    RequireValidUtf8(Result, AContext);
  except
    on Exception do Corrupt(AContext + ' is not valid UTF-8');
  end;
end;

function SafeRelative(const APath: UTF8String): Boolean;
var
  I, StartAt: SizeInt;
  Part: UTF8String;
begin
  Result := False;
  if (APath = '') or (APath[1] = '/') or (Pos(#0, APath) > 0) or
     (Pos('\', APath) > 0) then Exit;
  StartAt := 1;
  for I := 1 to Length(APath) + 1 do
    if (I > Length(APath)) or (APath[I] = '/') then begin
      Part := Copy(APath, StartAt, I - StartAt);
      if (Part = '') or (Part = '.') or (Part = '..') then Exit;
      StartAt := I + 1;
    end;
  Result := True;
end;

procedure RequireRegular(const APath: UTF8String);
var
  Info: Stat;
begin
  if fpLStat(PChar(string(APath)), Info) <> 0 then Corrupt('Bundle file is missing');
  if FPS_ISLNK(Info.st_mode) or not FPS_ISREG(Info.st_mode) then
    Corrupt('Bundle path is not a regular file');
end;

procedure RequireNoSymlinkComponents(const ARoot, ARelative: UTF8String);
var
  Current, Part: UTF8String;
  StartAt, SlashAt: SizeInt;
  Info: Stat;
begin
  Current := ARoot;
  if fpLStat(PChar(string(Current)), Info) <> 0 then Corrupt('Bundle directory is missing');
  if FPS_ISLNK(Info.st_mode) or not FPS_ISDIR(Info.st_mode) then
    Corrupt('Bundle directory is not a real directory');
  StartAt := 1;
  while StartAt <= Length(ARelative) do begin
    SlashAt := Pos('/', Copy(ARelative, StartAt, MaxInt));
    if SlashAt = 0 then begin
      Part := Copy(ARelative, StartAt, MaxInt);
      StartAt := Length(ARelative) + 1;
    end else begin
      Part := Copy(ARelative, StartAt, SlashAt - 1);
      Inc(StartAt, SlashAt);
    end;
    Current := IncludeTrailingPathDelimiter(Current) + Part;
    if fpLStat(PChar(string(Current)), Info) <> 0 then Corrupt('Bundle path component is missing');
    if FPS_ISLNK(Info.st_mode) then Corrupt('Bundle path contains a symbolic link');
    if (StartAt <= Length(ARelative)) and not FPS_ISDIR(Info.st_mode) then
      Corrupt('Bundle payload parent is not a directory');
  end;
end;

procedure RequireAbsolutePathNoSymlinks(const APath: UTF8String);
var
  Current, Part: UTF8String;
  StartAt, SlashAt: SizeInt;
  Info: Stat;
begin
  if (APath = '') or (APath[1] <> '/') then Corrupt('Bundle path is not absolute');
  Current := '/';
  StartAt := 2;
  while StartAt <= Length(APath) do begin
    SlashAt := Pos('/', Copy(APath, StartAt, MaxInt));
    if SlashAt = 0 then begin
      Part := Copy(APath, StartAt, MaxInt);
      StartAt := Length(APath) + 1;
    end else begin
      Part := Copy(APath, StartAt, SlashAt - 1);
      Inc(StartAt, SlashAt);
    end;
    if Part = '' then Continue;
    if Current <> '/' then Current := IncludeTrailingPathDelimiter(Current);
    Current := Current + Part;
    if fpLStat(PChar(string(Current)), Info) <> 0 then Corrupt('Bundle path ancestor is missing');
    if FPS_ISLNK(Info.st_mode) then Corrupt('Bundle path ancestor is a symbolic link');
    if (StartAt <= Length(APath)) and not FPS_ISDIR(Info.st_mode) then
      Corrupt('Bundle path ancestor is not a directory');
  end;
end;

procedure VerifyFiles(const ARoot: UTF8String;
  const AManifest: TBundleManifestData);
var
  I: SizeInt;
  Path: UTF8String;
  Info: Stat;
begin
  for I := 0 to High(AManifest.Files) do begin
    if not SafeRelative(AManifest.Files[I].Path) then Corrupt('Manifest payload path is unsafe');
    Path := IncludeTrailingPathDelimiter(ARoot) + AManifest.Files[I].Path;
    RequireNoSymlinkComponents(ARoot, AManifest.Files[I].Path);
    RequireRegular(Path);
    if fpStat(PChar(string(Path)), Info) <> 0 then Corrupt('Payload file cannot be inspected');
    if (Info.st_size < 0) or (QWord(Info.st_size) <> AManifest.Files[I].SizeBytes) then
      Corrupt('Payload size differs from manifest');
    if HashFile(Path, AManifest.Files[I].SizeBytes) <> AManifest.Files[I].Sha256 then
      Corrupt('Payload digest differs from manifest');
  end;
end;

procedure ValidatePayloadInventory(const AManifest: TBundleManifestData);
var
  I: SizeInt;
  ExpectedCount: SizeInt;
  Path: UTF8String;
begin
  if AManifest.VectorLayout.Path <> 'vectors.f32' then
    Corrupt('Bundle vector matrix path is not the canonical payload name');
  ExpectedCount := 3;
  if AManifest.SearchProfile = spHnsw then Inc(ExpectedCount);
  if Length(AManifest.Files) <> ExpectedCount then
    Corrupt('Bundle has an unknown or missing payload file');
  for I := 0 to High(AManifest.Files) do begin
    Path := AManifest.Files[I].Path;
    if (Path <> 'documents.sqlite') and (Path <> 'vectors.f32') and
       (Path <> 'provenance.json') and
       not ((AManifest.SearchProfile = spHnsw) and (Path = 'vectors.usearch')) then
      Corrupt('Bundle contains a payload outside the supported inventory');
  end;
end;

function IsDeclaredFile(const APath: UTF8String;
  const AManifest: TBundleManifestData): Boolean;
var
  I: SizeInt;
begin
  Result := APath = 'manifest.json';
  for I := 0 to High(AManifest.Files) do
    if AManifest.Files[I].Path = APath then Exit(True);
end;

function IsDeclaredDirectory(const APath: UTF8String;
  const AManifest: TBundleManifestData): Boolean;
var
  I: SizeInt;
begin
  Result := False;
  for I := 0 to High(AManifest.Files) do
    if Copy(AManifest.Files[I].Path, 1, Length(APath) + 1) = APath + '/' then
      Exit(True);
end;

procedure CheckDirectory(const ARoot, ARelative: UTF8String;
  const AManifest: TBundleManifestData);
var
  Search: TSearchRec;
  Name, ChildRelative, FullPath: UTF8String;
  Info: Stat;
  IsDirectory: Boolean;
  FindResult: LongInt;
begin
  FullPath := ARoot;
  if ARelative <> '' then FullPath := IncludeTrailingPathDelimiter(ARoot) + ARelative;
  FindResult := FindFirst(string(IncludeTrailingPathDelimiter(FullPath) + '*'), faAnyFile, Search);
  if FindResult = 2 then Exit;
  if FindResult <> 0 then Corrupt('Bundle directory cannot be enumerated');
  try
    repeat
      Name := UTF8String(Search.Name);
      if (Name = '.') or (Name = '..') then Continue;
      if ARelative = '' then ChildRelative := Name
      else ChildRelative := ARelative + '/' + Name;
      FullPath := IncludeTrailingPathDelimiter(ARoot) + ChildRelative;
      if fpLStat(PChar(string(FullPath)), Info) <> 0 then Corrupt('Bundle entry cannot be inspected');
      if FPS_ISLNK(Info.st_mode) then Corrupt('Bundle contains a symbolic link');
      IsDirectory := FPS_ISDIR(Info.st_mode);
      if IsDirectory then begin
        if not IsDeclaredDirectory(ChildRelative, AManifest) then
          Corrupt('Bundle contains an undeclared directory');
        CheckDirectory(ARoot, ChildRelative, AManifest);
      end else begin
        if not FPS_ISREG(Info.st_mode) then Corrupt('Bundle contains a non-regular file');
        if not IsDeclaredFile(ChildRelative, AManifest) then
          Corrupt('Bundle contains an unlisted file');
      end;
    until FindNext(Search) <> 0;
  finally
    FindClose(Search);
  end;
end;

function SqlCount(const ADB: ISQLiteDatabase; const ASql: UTF8String): QWord;
var
  Stmt: ISQLiteStatement;
  Value: Int64;
begin
  Stmt := ADB.Prepare(ASql);
  if Stmt.Step <> SQLITE_ROW then Corrupt('SQLite count query failed');
  Value := Stmt.ColumnInt64(0);
  if Value < 0 then Corrupt('SQLite contains a negative count');
  Result := QWord(Value);
end;

procedure CheckPragmaEmpty(const ADB: ISQLiteDatabase; const ASql: UTF8String;
  const AMessage: string);
var
  Stmt: ISQLiteStatement;
begin
  Stmt := ADB.Prepare(ASql);
  if Stmt.Step = SQLITE_ROW then Corrupt(AMessage);
end;

function ExistsSource(const ADB: ISQLiteDatabase; const AName: UTF8String): Boolean;
var
  Stmt: ISQLiteStatement;
begin
  Stmt := ADB.Prepare('SELECT 1 FROM sources WHERE canonical_name=?');
  Stmt.BindText(1, AName);
  Result := Stmt.Step = SQLITE_ROW;
end;

procedure CheckRootSelection(const ADB: ISQLiteDatabase;
  const AManifest: TBundleManifestData);
var
  Expected: UTF8String;
begin
  Expected := '';
  if ExistsSource(ADB, 'README.md') then Expected := 'README.md'
  else if ExistsSource(ADB, 'llm.txt') then Expected := 'llm.txt';
  if AManifest.RootDocument.HasValue <> (Expected <> '') then
    Corrupt('Manifest root selection differs from packaged defaults');
  if AManifest.RootDocument.HasValue and
     (AManifest.RootDocument.Value <> Expected) then
    Corrupt('Manifest root selection does not follow README-first precedence');
end;

procedure CheckAliases(const ADB: ISQLiteDatabase);
var
  Stmt: ISQLiteStatement;
  JsonValue: IOpcJsonValue;
  Data, Clone: TJSONData;
  Obj: TJSONObject;
  I: SizeInt;
  AliasName, Target: UTF8String;
begin
  Stmt := ADB.Prepare('SELECT value FROM metadata WHERE key=''document_aliases''');
  if Stmt.Step <> SQLITE_ROW then Corrupt('Document alias metadata is missing');
  try
    JsonValue := ParseOpcJson(Stmt.ColumnText(0));
    Data := JsonValue.CloneData;
  except
    on Exception do Corrupt('Document alias metadata is invalid JSON');
  end;
  try
    if not (Data is TJSONObject) then Corrupt('Document aliases are not an object');
    Obj := TJSONObject(Data);
    Clone := Data.Clone;
    try
      if CanonicalJsonUtf8(Clone) <> Stmt.ColumnText(0) then
        Corrupt('Document aliases are not canonical JSON');
    finally
      Clone.Free;
    end;
    for I := 0 to Obj.Count - 1 do begin
      AliasName := UTF8String(Obj.Names[I]);
      RequireCanonicalDocumentName(AliasName);
      if (ExtractFileName(string(AliasName)) = 'README.md') or
         (ExtractFileName(string(AliasName)) = 'llm.txt') then
        Corrupt('Directory-default document names cannot be aliases');
      if ExistsSource(ADB, AliasName) then Corrupt('Document alias shadows a packaged document');
      if Obj.Items[I].JSONType <> jtString then Corrupt('Document alias target is not a string');
      Target := UTF8String(Obj.Items[I].AsString);
      RequireCanonicalDocumentName(Target);
      if not ExistsSource(ADB, Target) then Corrupt('Document alias target is missing');
      if Obj.IndexOfName(string(Target)) >= 0 then Corrupt('Document alias chains are unsupported');
    end;
  finally
    Data.Free;
  end;
end;

procedure CheckProvenanceRows(const ADB: ISQLiteDatabase;
  const AData: TBundleProvenanceData);
var
  Stmt: ISQLiteStatement;
  I: SizeInt;
begin
  if SqlCount(ADB, 'SELECT count(*) FROM sources') <> QWord(Length(AData.Sources)) then
    Corrupt('Provenance and database source counts differ');
  for I := 0 to High(AData.Sources) do begin
    Stmt := ADB.Prepare('SELECT source_id,content_sha256,revision,media_type,byte_count,canonical_uri FROM sources WHERE canonical_name=?');
    Stmt.BindText(1, AData.Sources[I].Name);
    if Stmt.Step <> SQLITE_ROW then Corrupt('Provenance names a missing source');
    if (Stmt.ColumnText(0) <> AData.Sources[I].SourceID) or
       (Stmt.ColumnText(1) <> AData.Sources[I].SourceSha256) or
       (Stmt.ColumnText(2) <> AData.Sources[I].Revision) or
       (Stmt.ColumnText(3) <> AData.Sources[I].MediaType) or
       (Stmt.ColumnInt64(4) < 0) or
       (QWord(Stmt.ColumnInt64(4)) <> AData.Sources[I].ByteLength) then
      Corrupt('Provenance identity differs from the database');
    if Stmt.ColumnIsNull(5) <> not AData.Sources[I].CanonicalUri.HasValue then
      Corrupt('Provenance canonical URI differs from the database');
    if AData.Sources[I].CanonicalUri.HasValue and
       (Stmt.ColumnText(5) <> AData.Sources[I].CanonicalUri.Value) then
      Corrupt('Provenance canonical URI differs from the database');
  end;
end;

function ReadSourceNames(const ADB: ISQLiteDatabase): TUtf8Array;
var
  Stmt: ISQLiteStatement;
  Count: SizeInt;
begin
  Result := nil;
  Count := 0;
  Stmt := ADB.Prepare('SELECT canonical_name FROM sources ORDER BY canonical_name');
  while Stmt.Step = SQLITE_ROW do begin
    SetLength(Result, Count + 1);
    Result[Count] := Stmt.ColumnText(0);
    Inc(Count);
  end;
end;

procedure CheckDatabase(const ARoot: UTF8String; const AManifest: TBundleManifestData;
  const ALibrary: ISQLiteLibrary; const AUsearchAPI: IUsearchAPI);
var
  DB: ISQLiteDatabase;
  Stmt: ISQLiteStatement;
  Names: TUtf8Array;
  I: SizeInt;
  Reader: TSQLiteStoreReader;
  Doc: TDocument;
  RootSeen: Boolean;
  VectorIDs: TPassageIDArray;
  Matrix: IVectorMatrix;
  AnnReader: TUsearchVectorIndex;
  FileName, ProvenanceText, AliasText: UTF8String;
  Provenance: TBundleProvenanceData;
  ExpectedRows: QWord;
  AnnDimensions, Connectivity, ExpansionAdd, ExpansionSearch: QWord;
  Metric, ScalarType: LongInt;
  AnnPath: UTF8String;
  SidecarInfo: Stat;
begin
  FileName := IncludeTrailingPathDelimiter(ARoot) + 'documents.sqlite';
  if (fpLStat(PChar(string(FileName + '-wal')), SidecarInfo) = 0) or
     (fpLStat(PChar(string(FileName + '-shm')), SidecarInfo) = 0) or
     (fpLStat(PChar(string(FileName + '-journal')), SidecarInfo) = 0) then
      Corrupt('SQLite database has a sidecar file');
  ValidateSQLiteBundle(FileName, AManifest, ALibrary);
  DB := OpenSQLiteDatabase(ALibrary, FileName, SQLITE_OPEN_READONLY or SQLITE_OPEN_FULLMUTEX);
  try
    DB.Execute('PRAGMA query_only=ON; PRAGMA foreign_keys=ON;');
    Stmt := DB.Prepare('PRAGMA integrity_check');
    if (Stmt.Step <> SQLITE_ROW) or (Stmt.ColumnText(0) <> 'ok') then
      Corrupt('SQLite integrity check failed');
    CheckPragmaEmpty(DB, 'PRAGMA foreign_key_check', 'SQLite foreign key check failed');
    if SqlCount(DB, 'SELECT count(*) FROM sources') <> AManifest.Counts.PackagedDocuments then
      Corrupt('Packaged document count differs from manifest');
    if SqlCount(DB, 'SELECT count(*) FROM sources WHERE searchable=1') <> AManifest.Counts.SearchableDocuments then
      Corrupt('Searchable document count differs from manifest');
    if SqlCount(DB,
      'SELECT count(*) FROM sources WHERE byte_count<0 OR byte_count>4194304 ' +
      'OR length(CAST(body AS BLOB))>4194304 ' +
      'OR byte_count<>length(CAST(body AS BLOB))') <> 0 then
      Corrupt('A stored source body exceeds its byte limit or has an invalid byte count');
    if SqlCount(DB, 'SELECT count(*) FROM chunks') <> AManifest.Counts.Chunks then
      Corrupt('Chunk count differs from manifest');
    ExpectedRows := SqlCount(DB, 'SELECT count(*) FROM passages WHERE vector_row IS NOT NULL');
    if ExpectedRows <> AManifest.Counts.Vectors then Corrupt('Vector count differs from manifest');
    if ExpectedRows > QWord(High(SizeInt)) then Corrupt('Vector row count exceeds reader limits');
    if SqlCount(DB, 'SELECT count(*) FROM passages WHERE vector_row IS NOT NULL AND vector_row<0') <> 0 then
      Corrupt('Vector row mapping is negative');
    if SqlCount(DB, 'SELECT count(*) FROM passages WHERE vector_row IS NULL') <> 0 then
      Corrupt('A passage has no vector row');
    if ExpectedRows > 0 then begin
      Stmt := DB.Prepare('SELECT min(vector_row),max(vector_row),count(DISTINCT vector_row) FROM passages');
      if (Stmt.Step <> SQLITE_ROW) or (Stmt.ColumnInt64(0) <> 0) or
         (Stmt.ColumnInt64(1) <> Int64(ExpectedRows - 1)) or
         (QWord(Stmt.ColumnInt64(2)) <> ExpectedRows) then
        Corrupt('Vector row mapping is not contiguous');
    end;
    Names := ReadSourceNames(DB);
    CheckRootSelection(DB, AManifest);
    RootSeen := not AManifest.RootDocument.HasValue;
    Reader := TSQLiteStoreReader.Create(ALibrary, FileName);
    try
      for I := 0 to High(Names) do begin
        RequireCanonicalDocumentName(Names[I]);
        Doc := Reader.ReadSource(Names[I]);
        if (I > 0) and (Names[I - 1] = Names[I]) then Corrupt('Duplicate source name in SQLite');
        if AManifest.RootDocument.HasValue and (Doc.Name = AManifest.RootDocument.Value) then RootSeen := True;
      end;
      if not RootSeen then Corrupt('Manifest root document does not exist');
    finally
      Reader.Free;
    end;
    SetLength(VectorIDs, SizeInt(ExpectedRows));
    Stmt := DB.Prepare('SELECT passage_id FROM passages WHERE vector_row IS NOT NULL ORDER BY vector_row');
    I := 0;
    while Stmt.Step = SQLITE_ROW do begin
      if I >= Length(VectorIDs) then Corrupt('Vector passage mapping exceeds row count');
      VectorIDs[I] := TOpcPassageID(Stmt.ColumnInt64(0));
      Inc(I);
    end;
    Matrix := OpenVectorMatrix(IncludeTrailingPathDelimiter(ARoot) + AManifest.VectorLayout.Path,
      AManifest.VectorLayout.Dimensions, VectorIDs, nil, AManifest.VectorLayout.FormatVersion);
    if (Matrix.Rows <> AManifest.VectorLayout.Rows) or (Matrix.Rows <> ExpectedRows) then
      Corrupt('Vector row count differs from manifest');
    if AManifest.SearchProfile = spHnsw then begin
      if AUsearchAPI = nil then
        raise EOpcServiceError.Create(secUnsupportedBundleVersion,
          'USearch is required to verify this HNSW bundle');
      AnnPath := IncludeTrailingPathDelimiter(ARoot) + 'vectors.usearch';
      if not AUsearchAPI.Metadata(AnnPath, AnnDimensions, Connectivity,
        ExpansionAdd, ExpansionSearch, Metric, ScalarType) then
        Corrupt('USearch metadata cannot be read');
      if (AnnDimensions <> AManifest.Embedding.Dimensions) or
         (Metric <> USEARCH_METRIC_COSINE) or
         (ScalarType <> USEARCH_SCALAR_FLOAT32) then
        Corrupt('USearch serialized profile differs from the manifest');
      AnnReader := TUsearchVectorIndex.Create(AUsearchAPI, AnnPath,
        AManifest.Ann, Matrix, High(QWord));
      AnnReader.Free;
    end;
    Stmt := DB.Prepare('SELECT count(*) FROM document_references r LEFT JOIN sources s ON s.source_id=r.target_source_id WHERE r.target_source_id IS NOT NULL AND (s.source_id IS NULL OR s.canonical_name<>r.name)');
    if (Stmt.Step <> SQLITE_ROW) or (Stmt.ColumnInt64(0) <> 0) then Corrupt('Reference target identity is inconsistent');
    CheckAliases(DB);
    if SqlCount(DB, 'SELECT count(*) FROM chunks c JOIN sources s USING(source_id) WHERE c.front_matter_status<>s.front_matter_status OR COALESCE(c.front_matter_json,'''')<>COALESCE(s.front_matter_json,'''')') <> 0 then
      Corrupt('Chunk and source front matter differ');
    if SqlCount(DB, 'SELECT count(*) FROM passages_fts') <> SqlCount(DB, 'SELECT count(*) FROM passages') then
      Corrupt('FTS rows and passage rows differ');
    CheckPragmaEmpty(DB,
      'SELECT 1 FROM passages_fts f LEFT JOIN passages p ON p.passage_id=f.rowid ' +
      'LEFT JOIN chunks c ON c.chunk_id=p.chunk_id WHERE p.passage_id IS NULL ' +
      'OR f.body IS NOT p.body OR f.heading IS NOT c.heading_text LIMIT 1',
      'FTS row identity or indexed text differs from its passage');
    ProvenanceText := BytesUtf8(ReadBytes(
      IncludeTrailingPathDelimiter(ARoot) + AManifest.ProvenancePath,
      128 * 1024 * 1024), 'Provenance');
    Provenance := ParseBundleProvenance(ProvenanceText);
    ValidateBundleProvenance(Provenance);
    if QWord(Length(Provenance.Sources)) <> AManifest.ProvenanceSourceCount then
      Corrupt('Provenance source count differs from manifest');
    CheckProvenanceRows(DB, Provenance);
  finally
    DB.Close;
  end;
end;

function VerifyBundle(const ABundlePath: UTF8String;
  const AExpectedDigest: TOpcOptionalString;
  const ASQLiteLibrary: ISQLiteLibrary;
  const AUsearchAPI: IUsearchAPI): TBundleManifestData;
var
  Root, ManifestPath, ManifestText: UTF8String;
  Bytes: TBytes;
  I: SizeInt;
  HasDatabase: Boolean;
begin
  if ASQLiteLibrary = nil then Corrupt('SQLite library is required');
  Root := ExcludeTrailingPathDelimiter(ExpandFileName(string(ABundlePath)));
  RequireAbsolutePathNoSymlinks(Root);
  ManifestPath := IncludeTrailingPathDelimiter(Root) + 'manifest.json';
  RequireRegular(ManifestPath);
  Bytes := ReadBytes(ManifestPath, 16 * 1024 * 1024);
  ManifestText := BytesUtf8(Bytes, 'Bundle manifest');
  try
    Result := ParseBundleManifest(ManifestText);
  except
    on E: EOpcServiceError do raise;
    on E: Exception do Corrupt('Bundle manifest is invalid: ' + E.Message);
  end;
  if AExpectedDigest.HasValue and (Result.BundleDigest <> AExpectedDigest.Value) then
    raise EOpcServiceError.Create(secBundleVersionUnavailable,
      'Bundle digest differs from the configured digest');
  ValidatePayloadInventory(Result);
  VerifyFiles(Root, Result);
  CheckDirectory(Root, '', Result);
  HasDatabase := False;
  for I := 0 to High(Result.Files) do
    if Result.Files[I].Path = 'documents.sqlite' then HasDatabase := True;
  if not HasDatabase then Corrupt('Bundle does not contain documents.sqlite');
  HasDatabase := False;
  for I := 0 to High(Result.Files) do
    if Result.Files[I].Path = Result.VectorLayout.Path then HasDatabase := True;
  if not HasDatabase then Corrupt('Bundle does not contain its declared vector matrix');
  HasDatabase := False;
  for I := 0 to High(Result.Files) do
    if Result.Files[I].Path = Result.ProvenancePath then HasDatabase := True;
  if not HasDatabase then Corrupt('Bundle does not contain its declared provenance file');
  if Result.HasAnnProfile then begin
    HasDatabase := False;
    for I := 0 to High(Result.Files) do
      if Result.Files[I].Path = 'vectors.usearch' then HasDatabase := True;
    if not HasDatabase then Corrupt('Bundle does not contain its declared ANN payload');
  end;
  try
    CheckDatabase(Root, Result, ASQLiteLibrary, AUsearchAPI);
  except
    on E: EOpcServiceError do raise;
    on E: Exception do Corrupt('Bundle database validation failed: ' + E.Message);
  end;
end;

end.
