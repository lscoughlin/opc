{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: sqlite_reader
notes:
  - this opens finalized storage through a read-only SQLite connection
  - lexical scope filters apply before ranking and result limits
---
}
unit Opc.Store.SQLite.Reader;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  SysUtils, Opc.Core.Cancellation, Opc.Core.Interfaces, Opc.Core.Json, Opc.Core.Types,
  Opc.Store.SQLite.API;

type
  TStoredFrontMatter = record
    Name: UTF8String;
    SourceID: UTF8String;
    Status: TOpcFrontMatterStatus;
    Value: IOpcJsonValue;
    Diagnostic: TOpcOptionalString;
  end;

  TSQLiteStoreReader = class
  private
    FLibrary: ISQLiteLibrary;
    FDatabase: ISQLiteDatabase;
    FTextIndex: ITextIndex;
    FPath: UTF8String;
    function ReadMetadata(const AKey: UTF8String): UTF8String;
    procedure ValidateStore;
  public
    constructor Create(const ALibrary: ISQLiteLibrary; const APath: UTF8String);
    destructor Destroy; override;
    function Metadata(const AKey: UTF8String): UTF8String;
    function ReadSource(const ACanonicalName: UTF8String): TDocument;
    function ReadSourceByID(const ASourceID: UTF8String): TDocument;
    function ReadSourceIdentityByID(const ASourceID: UTF8String): TResolvedDocumentName;
    function ReadDocumentByteCount(const ACanonicalName: UTF8String): QWord;
    function ReadDocumentIdentity(const ACanonicalName: UTF8String): TResolvedDocumentName;
    function ReadFrontMatter(const ACanonicalName: UTF8String): TStoredFrontMatter;
    function ReadChunk(const AChunkID: UTF8String): TChunk;
    function ReadChunkSourceIdentity(const AChunkID: UTF8String): TResolvedDocumentName;
    function ReadPassage(APassageID: TOpcPassageID): TPassage;
    function ReadPassages(const AChunkID: UTF8String): TPassageArray;
    function ReadReferences(const ASourceID: UTF8String): TDocumentReferenceArray;
    function PassageScope(const AScope: TDocumentScope;
      AMaximumPassageCount: QWord): TPassageScope;
    function TextIndex: ITextIndex;
    property Path: UTF8String read FPath;
  end;

implementation

uses
  fpjson, Math, SyncObjs, Opc.Core.Errors, Opc.Core.Hash, Opc.Core.Paths, Opc.Core.Utf8,
  Opc.Store.SQLite.Schema;

const
  SQLITE_SCOPE_BATCH = 800;
  SQLITE_PROGRESS_OPCODES = 1000;
  MAX_BUNDLED_SOURCE_BYTES = 4 * 1024 * 1024;

type
  TSQLiteProgressState = class
  public
    Token: IOpcCancellationToken;
    Interrupted, CallbackFailed: Boolean;
    constructor Create(const AToken: IOpcCancellationToken);
  end;

  TSQLiteTextIndex = class(TInterfacedObject, ITextIndex)
  private
    FLibrary: ISQLiteLibrary;
    FDatabase: ISQLiteDatabase;
    FSearchLock: TCriticalSection;
    function ValidateScope(const ADatabase: ISQLiteDatabase;
      const AScope: TPassageScope;
      const ACancellation: IOpcCancellationToken): Boolean;
    function SearchBatch(const ADatabase: ISQLiteDatabase;
      const AQuery: UTF8String; const AIDs: TPassageIDArray;
      AStart, ACount: SizeInt; ARestricted: Boolean;
      ALimit: QWord; const ACancellation: IOpcCancellationToken): TTextCandidateArray;
  public
    constructor Create(const ALibrary: ISQLiteLibrary; const APath: UTF8String);
    destructor Destroy; override;
    function SearchCandidates(const AQuery: UTF8String;
      const AScope: TPassageScope; ACandidateLimit: QWord;
      const ACancellation: IOpcCancellationToken): TTextCandidateArray;
  end;

function StatusFromName(const AValue: UTF8String): TOpcFrontMatterStatus;
begin
  if AValue = 'present' then Exit(fmsPresent);
  if AValue = 'absent' then Exit(fmsAbsent);
  if AValue = 'invalid' then Exit(fmsInvalid);
  raise EOpcCoreError.Create(cekInvariantViolation, 'Stored front matter status is unknown');
end;

function ReferenceKindFromName(const AValue: UTF8String): TOpcReferenceKind;
begin
  if AValue = 'markdown_link' then Exit(drkMarkdownLink);
  if AValue = 'related_doc' then Exit(drkRelatedDoc);
  if AValue = 'root_default' then Exit(drkRootDefault);
  raise EOpcCoreError.Create(cekInvariantViolation, 'Stored reference kind is unknown');
end;

function ParseOptionalString(const AStatement: ISQLiteStatement;
  AColumn: LongInt): TOpcOptionalString;
begin
  if AStatement.ColumnIsNull(AColumn) then Result := TOpcOptionalString.None
  else Result := TOpcOptionalString.Some(AStatement.ColumnText(AColumn));
end;

function ParseStoredJson(const AStatement: ISQLiteStatement;
  AColumn: LongInt): IOpcJsonValue;
var
  JsonText: UTF8String;
begin
  if AStatement.ColumnIsNull(AColumn) then Exit(nil);
  JsonText := AStatement.ColumnText(AColumn);
  Result := ParseOpcJson(JsonText);
end;

function QWordFromSql(AValue: Int64; const AField: string): QWord;
begin
  if AValue < 0 then
    raise EOpcCoreError.Create(cekInvariantViolation, AField + ' has a negative stored value');
  Result := QWord(AValue);
end;

function SqlForAllowedRows(ACount: SizeInt): UTF8String;
var
  I: SizeInt;
begin
  Result := '(';
  for I := 0 to ACount - 1 do begin
    if I > 0 then Result := Result + ',';
    Result := Result + '?';
  end;
  Result := Result + ')';
end;

function EscapeFtsPhrase(const AQuery: UTF8String): UTF8String;
var
  I: SizeInt;
begin
  Result := '"';
  for I := 1 to Length(AQuery) do begin
    if AQuery[I] = '"' then Result := Result + '""'
    else Result := Result + AQuery[I];
  end;
  Result := Result + '"';
end;

constructor TSQLiteProgressState.Create(const AToken: IOpcCancellationToken);
begin
  inherited Create;
  Token := AToken;
end;

function SQLiteProgressCallback(AContext: Pointer): LongInt; cdecl;
var
  State: TSQLiteProgressState;
begin
  Result := 0;
  State := TSQLiteProgressState(AContext);
  if State = nil then Exit;
  try
    if (State.Token <> nil) and State.Token.IsCancelled then begin
      State.Interrupted := True;
      Result := 1;
    end;
  except
    State.Interrupted := True;
    State.CallbackFailed := True;
    Result := 1;
  end;
end;

function CompareCandidates(const A, B: TTextCandidate): Integer;
begin
  if A.Score > B.Score then Exit(-1);
  if A.Score < B.Score then Exit(1);
  if A.PassageID < B.PassageID then Exit(-1);
  if A.PassageID > B.PassageID then Exit(1);
  Result := 0;
end;

procedure SortCandidates(var AValues: TTextCandidateArray; ALeft, ARight: SizeInt);
var
  I, J: SizeInt;
  Pivot, Temp: TTextCandidate;
begin
  I := ALeft;
  J := ARight;
  Pivot := AValues[(ALeft + ARight) div 2];
  repeat
    while CompareCandidates(AValues[I], Pivot) < 0 do Inc(I);
    while CompareCandidates(AValues[J], Pivot) > 0 do Dec(J);
    if I <= J then begin
      Temp := AValues[I];
      AValues[I] := AValues[J];
      AValues[J] := Temp;
      Inc(I);
      Dec(J);
    end;
  until I > J;
  if ALeft < J then SortCandidates(AValues, ALeft, J);
  if I < ARight then SortCandidates(AValues, I, ARight);
end;

procedure KeepTopCandidates(var AValues: TTextCandidateArray;
  ACandidateLimit: QWord);
var
  I, OutCount: SizeInt;
begin
  if Length(AValues) = 0 then Exit;
  SortCandidates(AValues, 0, High(AValues));
  OutCount := 0;
  for I := 0 to High(AValues) do begin
    if (OutCount > 0) and
       (AValues[I].PassageID = AValues[OutCount - 1].PassageID) then Continue;
    AValues[OutCount] := AValues[I];
    Inc(OutCount);
    if QWord(OutCount) >= ACandidateLimit then Break;
  end;
  SetLength(AValues, OutCount);
end;

constructor TSQLiteStoreReader.Create(const ALibrary: ISQLiteLibrary;
  const APath: UTF8String);
var
  Sidecars: array[0..1] of UTF8String;
  I: SizeInt;
begin
  inherited Create;
  FPath := APath;
  if not FileExists(string(FPath)) then
    raise EOpcCoreError.Create(cekInvalidArgument, 'SQLite store file does not exist');
  Sidecars[0] := FPath + '-wal';
  Sidecars[1] := FPath + '-shm';
  for I := 0 to High(Sidecars) do
    if FileExists(string(Sidecars[I])) then
      raise EOpcCoreError.Create(cekInvariantViolation, 'SQLite store depends on a sidecar file');
  FLibrary := ALibrary;
  FDatabase := OpenSQLiteDatabase(FLibrary, FPath,
    SQLITE_OPEN_READONLY or SQLITE_OPEN_FULLMUTEX);
  try
    FDatabase.Execute('PRAGMA foreign_keys=ON; PRAGMA query_only=ON;');
    ValidateStore;
    FTextIndex := TSQLiteTextIndex.Create(FLibrary, FPath);
  except
    FDatabase.Close;
    FDatabase := nil;
    raise;
  end;
end;

destructor TSQLiteStoreReader.Destroy;
begin
  FTextIndex := nil;
  FDatabase := nil;
  FLibrary := nil;
  inherited Destroy;
end;

function TSQLiteStoreReader.ReadMetadata(const AKey: UTF8String): UTF8String;
var
  Statement: ISQLiteStatement;
begin
  Statement := OpenSQLiteStatement(FDatabase,
    'SELECT value FROM metadata WHERE key=?');
  Statement.BindText(1, AKey);
  if Statement.Step <> SQLITE_ROW then
    raise EOpcCoreError.Create(cekInvariantViolation, 'Required store metadata is missing: ' + string(AKey));
  Result := Statement.ColumnText(0);
end;

function TSQLiteStoreReader.Metadata(const AKey: UTF8String): UTF8String;
begin
  Result := ReadMetadata(AKey);
end;

procedure TSQLiteStoreReader.ValidateStore;
var
  Statement: ISQLiteStatement;
begin
  Statement := OpenSQLiteStatement(FDatabase, 'PRAGMA application_id');
  if (Statement.Step <> SQLITE_ROW) or
     (Statement.ColumnInt64(0) <> OPC_STORE_APPLICATION_ID) then
    raise EOpcCoreError.Create(cekInvariantViolation, 'SQLite application ID is invalid');
  Statement := OpenSQLiteStatement(FDatabase, 'PRAGMA user_version');
  if (Statement.Step <> SQLITE_ROW) or
     (Statement.ColumnInt64(0) <> OPC_STORE_SCHEMA_VERSION) then
    raise EOpcCoreError.Create(cekInvariantViolation, 'SQLite store schema version is unsupported');
  if ReadMetadata('schema_version') <> '1' then
    raise EOpcCoreError.Create(cekInvariantViolation, 'SQLite store metadata schema version is unsupported');
  if ReadMetadata('fts_schema_version') <> '1' then
    raise EOpcCoreError.Create(cekInvariantViolation, 'SQLite FTS schema version is unsupported');
  if ReadMetadata('fts_tokenizer') <> OPC_FTS_TOKENIZER then
    raise EOpcCoreError.Create(cekInvariantViolation, 'SQLite FTS tokenizer is unsupported');
end;

function TSQLiteStoreReader.ReadSource(const ACanonicalName: UTF8String): TDocument;
var
  Statement: ISQLiteStatement;
  BodyBytes: TBytes;
  I: SizeInt;
begin
  RequireCanonicalDocumentName(ACanonicalName);
  Statement := OpenSQLiteStatement(FDatabase,
    'SELECT source_id,canonical_name,revision,canonical_uri,content_sha256,media_type,body,byte_count,searchable,front_matter_status,front_matter_json,front_matter_diagnostic FROM sources WHERE canonical_name=?');
  Statement.BindText(1, ACanonicalName);
  if Statement.Step <> SQLITE_ROW then
    raise EOpcServiceError.Create(secDocumentNotFound, 'Document was not found');
  Result.SourceID := Statement.ColumnText(0);
  Result.Name := Statement.ColumnText(1);
  Result.Revision := Statement.ColumnText(2);
  Result.CanonicalUri := ParseOptionalString(Statement, 3);
  Result.ContentSha256 := Statement.ColumnText(4);
  Result.MediaType := Statement.ColumnText(5);
  Result.ByteCount := QWordFromSql(Statement.ColumnInt64(7), 'Document byte count');
  if Result.ByteCount > MAX_BUNDLED_SOURCE_BYTES then
    raise EOpcServiceError.Create(secBundleCorrupt,
      'Stored document exceeds the publishable source limit');
  Result.Text := Statement.ColumnText(6);
  Result.Searchable := Statement.ColumnInt(8) <> 0;
  Result.FrontMatterStatus := StatusFromName(Statement.ColumnText(9));
  Result.FrontMatter := ParseStoredJson(Statement, 10);
  Result.FrontMatterDiagnostic := ParseOptionalString(Statement, 11);
  Statement := nil;
  RequireValidUtf8(Result.Text, 'Stored document body');
  if QWord(Length(Result.Text)) <> Result.ByteCount then
    raise EOpcCoreError.Create(cekInvariantViolation, 'Stored document byte count is inconsistent');
  BodyBytes := nil;
  SetLength(BodyBytes, Length(Result.Text));
  for I := 1 to Length(Result.Text) do BodyBytes[I - 1] := Byte(Ord(Result.Text[I]));
  if DigestToHex(Sha256Bytes(BodyBytes)) <> Result.ContentSha256 then
    raise EOpcCoreError.Create(cekInvariantViolation, 'Stored document content digest is inconsistent');
  if ComputeSourceID(Result.Name, BodyBytes) <> Result.SourceID then
    raise EOpcCoreError.Create(cekInvariantViolation, 'Stored document source ID is inconsistent');
  Result.References := ReadReferences(Result.SourceID);
end;

function TSQLiteStoreReader.ReadSourceByID(const ASourceID: UTF8String): TDocument;
var
  Statement: ISQLiteStatement;
begin
  Statement := OpenSQLiteStatement(FDatabase,
    'SELECT canonical_name FROM sources WHERE source_id=?');
  Statement.BindText(1, ASourceID);
  if Statement.Step <> SQLITE_ROW then
    raise EOpcServiceError.Create(secDocumentNotFound, 'Source was not found');
  Result := ReadSource(Statement.ColumnText(0));
end;

function TSQLiteStoreReader.ReadSourceIdentityByID(
  const ASourceID: UTF8String): TResolvedDocumentName;
var
  Statement: ISQLiteStatement;
begin
  Statement := OpenSQLiteStatement(FDatabase,
    'SELECT canonical_name,source_id,canonical_uri FROM sources WHERE source_id=?');
  Statement.BindText(1, ASourceID);
  if Statement.Step <> SQLITE_ROW then
    raise EOpcServiceError.Create(secDocumentNotFound, 'Source was not found');
  Result.Name := Statement.ColumnText(0);
  Result.SourceID := Statement.ColumnText(1);
  Result.CanonicalUri := ParseOptionalString(Statement, 2);
end;

function TSQLiteStoreReader.ReadDocumentByteCount(
  const ACanonicalName: UTF8String): QWord;
var
  Statement: ISQLiteStatement;
begin
  RequireCanonicalDocumentName(ACanonicalName);
  Statement := OpenSQLiteStatement(FDatabase,
    'SELECT byte_count FROM sources WHERE canonical_name=?');
  Statement.BindText(1, ACanonicalName);
  if Statement.Step <> SQLITE_ROW then
    raise EOpcServiceError.Create(secDocumentNotFound, 'Document was not found');
  Result := QWordFromSql(Statement.ColumnInt64(0), 'Document byte count');
end;

function TSQLiteStoreReader.ReadDocumentIdentity(
  const ACanonicalName: UTF8String): TResolvedDocumentName;
var
  Statement: ISQLiteStatement;
begin
  RequireCanonicalDocumentName(ACanonicalName);
  Statement := OpenSQLiteStatement(FDatabase,
    'SELECT canonical_name,source_id,canonical_uri FROM sources WHERE canonical_name=?');
  Statement.BindText(1, ACanonicalName);
  if Statement.Step <> SQLITE_ROW then
    raise EOpcServiceError.Create(secDocumentNotFound, 'Document was not found');
  Result.Name := Statement.ColumnText(0);
  Result.SourceID := Statement.ColumnText(1);
  Result.CanonicalUri := ParseOptionalString(Statement, 2);
end;

function TSQLiteStoreReader.ReadFrontMatter(
  const ACanonicalName: UTF8String): TStoredFrontMatter;
var
  Statement: ISQLiteStatement;
begin
  RequireCanonicalDocumentName(ACanonicalName);
  Statement := OpenSQLiteStatement(FDatabase,
    'SELECT canonical_name,source_id,front_matter_status,front_matter_json,front_matter_diagnostic FROM sources WHERE canonical_name=?');
  Statement.BindText(1, ACanonicalName);
  if Statement.Step <> SQLITE_ROW then
    raise EOpcServiceError.Create(secDocumentNotFound, 'Document was not found');
  Result.Name := Statement.ColumnText(0);
  Result.SourceID := Statement.ColumnText(1);
  Result.Status := StatusFromName(Statement.ColumnText(2));
  Result.Value := ParseStoredJson(Statement, 3);
  Result.Diagnostic := ParseOptionalString(Statement, 4);
end;

function TSQLiteStoreReader.ReadChunk(const AChunkID: UTF8String): TChunk;
var
  Statement: ISQLiteStatement;
  HeadingData: IOpcJsonValue;
  JsonData: TJSONData;
  I: SizeInt;
begin
  Statement := OpenSQLiteStatement(FDatabase,
    'SELECT chunk_id,source_id,ordinal,heading_path_json,line_start,line_end,body,front_matter_status,front_matter_json FROM chunks WHERE chunk_id=?');
  Statement.BindText(1, AChunkID);
  if Statement.Step <> SQLITE_ROW then
    raise EOpcServiceError.Create(secChunkNotFound, 'Chunk was not found');
  Result.ChunkID := Statement.ColumnText(0);
  Result.SourceID := Statement.ColumnText(1);
  Result.Ordinal := QWordFromSql(Statement.ColumnInt64(2), 'Chunk ordinal');
  HeadingData := ParseOpcJson(Statement.ColumnText(3));
  JsonData := HeadingData.CloneData;
  try
    if not (JsonData is TJSONArray) then
      raise EOpcCoreError.Create(cekInvariantViolation, 'Stored heading path is not an array');
    SetLength(Result.HeadingPath, TJSONArray(JsonData).Count);
    for I := 0 to High(Result.HeadingPath) do
      Result.HeadingPath[I] := UTF8String(TJSONArray(JsonData).Strings[I]);
  finally
    JsonData.Free;
  end;
  Result.LineStart := QWordFromSql(Statement.ColumnInt64(4), 'Chunk start line');
  Result.LineEnd := QWordFromSql(Statement.ColumnInt64(5), 'Chunk end line');
  Result.Text := Statement.ColumnText(6);
  Result.FrontMatterStatus := StatusFromName(Statement.ColumnText(7));
  Result.FrontMatter := ParseStoredJson(Statement, 8);
end;

function TSQLiteStoreReader.ReadChunkSourceIdentity(
  const AChunkID: UTF8String): TResolvedDocumentName;
var
  Statement: ISQLiteStatement;
begin
  Statement := OpenSQLiteStatement(FDatabase,
    'SELECT s.canonical_name,s.source_id,s.canonical_uri FROM chunks c JOIN sources s USING(source_id) WHERE c.chunk_id=?');
  Statement.BindText(1, AChunkID);
  if Statement.Step <> SQLITE_ROW then
    raise EOpcServiceError.Create(secChunkNotFound, 'Chunk was not found');
  Result.Name := Statement.ColumnText(0);
  Result.SourceID := Statement.ColumnText(1);
  Result.CanonicalUri := ParseOptionalString(Statement, 2);
end;

function TSQLiteStoreReader.ReadPassage(APassageID: TOpcPassageID): TPassage;
var
  Statement: ISQLiteStatement;
begin
  Statement := OpenSQLiteStatement(FDatabase,
    'SELECT passage_id,chunk_id,ordinal,line_start,line_end,body,vector_row FROM passages WHERE passage_id=?');
  if QWord(APassageID) > QWord(High(Int64)) then
    raise EOpcCoreError.Create(cekInvalidArgument, 'Passage ID exceeds SQLite integer range');
  Statement.BindInt64(1, Int64(QWord(APassageID)));
  if Statement.Step <> SQLITE_ROW then
    raise EOpcCoreError.Create(cekInvariantViolation, 'Passage mapping was not found');
  Result.PassageID := TOpcPassageID(Statement.ColumnInt64(0));
  Result.ChunkID := Statement.ColumnText(1);
  Result.Ordinal := QWordFromSql(Statement.ColumnInt64(2), 'Passage ordinal');
  Result.LineStart := QWordFromSql(Statement.ColumnInt64(3), 'Passage start line');
  Result.LineEnd := QWordFromSql(Statement.ColumnInt64(4), 'Passage end line');
  Result.Text := Statement.ColumnText(5);
  if not Statement.ColumnIsNull(6) then
    Result.VectorRow := TOpcOptionalInt64.Some(Statement.ColumnInt64(6))
  else
    Result.VectorRow := TOpcOptionalInt64.None;
end;

function TSQLiteStoreReader.ReadPassages(const AChunkID: UTF8String): TPassageArray;
var
  Statement: ISQLiteStatement;
  Count: SizeInt;
begin
  Result := nil;
  Statement := OpenSQLiteStatement(FDatabase,
    'SELECT passage_id,chunk_id,ordinal,line_start,line_end,body,vector_row FROM passages WHERE chunk_id=? ORDER BY ordinal ASC');
  Statement.BindText(1, AChunkID);
  Count := 0;
  while Statement.Step = SQLITE_ROW do begin
    SetLength(Result, Count + 1);
    Result[Count].PassageID := TOpcPassageID(Statement.ColumnInt64(0));
    Result[Count].ChunkID := Statement.ColumnText(1);
    Result[Count].Ordinal := QWordFromSql(Statement.ColumnInt64(2), 'Passage ordinal');
    Result[Count].LineStart := QWordFromSql(Statement.ColumnInt64(3), 'Passage start line');
    Result[Count].LineEnd := QWordFromSql(Statement.ColumnInt64(4), 'Passage end line');
    Result[Count].Text := Statement.ColumnText(5);
    if not Statement.ColumnIsNull(6) then
      Result[Count].VectorRow := TOpcOptionalInt64.Some(Statement.ColumnInt64(6))
    else
      Result[Count].VectorRow := TOpcOptionalInt64.None;
    Inc(Count);
  end;
end;

function TSQLiteStoreReader.ReadReferences(const ASourceID: UTF8String): TDocumentReferenceArray;
var
  Statement: ISQLiteStatement;
  Count: SizeInt;
begin
  Result := nil;
  Statement := OpenSQLiteStatement(FDatabase,
    'SELECT kind,name,original_target,origin_source_id,origin_chunk_id,target_source_id,label_text,anchor,available,external_uri,availability_reason FROM document_references WHERE origin_source_id=? ORDER BY CASE WHEN origin_chunk_id IS NULL THEN -1 ELSE (SELECT ordinal FROM chunks WHERE chunk_id=origin_chunk_id) END,ordinal,reference_id');
  Statement.BindText(1, ASourceID);
  Count := 0;
  while Statement.Step = SQLITE_ROW do begin
    SetLength(Result, Count + 1);
    Result[Count].Kind := ReferenceKindFromName(Statement.ColumnText(0));
    Result[Count].Name := Statement.ColumnText(1);
    Result[Count].OriginalTarget := Statement.ColumnText(2);
    Result[Count].OriginSourceID := Statement.ColumnText(3);
    Result[Count].OriginChunkID := ParseOptionalString(Statement, 4);
    Result[Count].TargetSourceID := ParseOptionalString(Statement, 5);
    Result[Count].LabelText := ParseOptionalString(Statement, 6);
    Result[Count].Anchor := ParseOptionalString(Statement, 7);
    Result[Count].Available := Statement.ColumnInt(8) <> 0;
    Result[Count].ExternalUri := ParseOptionalString(Statement, 9);
    Result[Count].AvailabilityReason := ParseOptionalString(Statement, 10);
    Inc(Count);
  end;
end;

function TSQLiteStoreReader.PassageScope(const AScope: TDocumentScope;
  AMaximumPassageCount: QWord): TPassageScope;
var
  Stmt: ISQLiteStatement;
  SQL, Name: UTF8String;
  I, Count: SizeInt;
  HasPathPrefix: Boolean;
begin
  Result := Default(TPassageScope);
  Result.IsRestricted := AScope.IsRestricted or AScope.PathPrefix.HasValue or
    (Length(AScope.AuthorizedNames) > 0);
  if not Result.IsRestricted then Exit;
  if AScope.IsRestricted and (Length(AScope.AuthorizedNames) = 0) and
     not AScope.PathPrefix.HasValue then Exit;
  if Length(AScope.AuthorizedNames) > SQLITE_SCOPE_BATCH then
    raise EOpcServiceError.Create(secResourceLimitExceeded,
      'Authorized document scope exceeds the SQLite binding limit');
  HasPathPrefix := AScope.PathPrefix.HasValue and
    (AScope.PathPrefix.Value <> '/');
  SQL := 'SELECT p.passage_id FROM passages p JOIN chunks c USING(chunk_id) ' +
    'JOIN sources s USING(source_id) WHERE s.searchable=1';
  if HasPathPrefix then
    SQL := SQL + ' AND (s.canonical_name=? OR ' +
      'substr(s.canonical_name,1,length(?)+1)=?||''/'')';
  if Length(AScope.AuthorizedNames) > 0 then begin
    SQL := SQL + ' AND s.canonical_name IN (';
    for I := 0 to High(AScope.AuthorizedNames) do begin
      if I > 0 then SQL := SQL + ',';
      SQL := SQL + '?';
    end;
    SQL := SQL + ')';
  end;
  SQL := SQL + ' ORDER BY p.passage_id';
  Stmt := OpenSQLiteStatement(FDatabase, SQL);
  I := 1;
  if HasPathPrefix then begin
    Stmt.BindText(I, AScope.PathPrefix.Value);
    Inc(I);
    Stmt.BindText(I, AScope.PathPrefix.Value);
    Inc(I);
    Stmt.BindText(I, AScope.PathPrefix.Value);
    Inc(I);
  end;
  for Count := 0 to High(AScope.AuthorizedNames) do begin
    Name := AScope.AuthorizedNames[Count];
    Stmt.BindText(I, Name);
    Inc(I);
  end;
  Count := 0;
  while Stmt.Step = SQLITE_ROW do begin
    if QWord(Count) >= AMaximumPassageCount then
      raise EOpcServiceError.Create(secResourceLimitExceeded,
        'Authorized passage scope is too large');
    SetLength(Result.PassageIDs, Count + 1);
    Result.PassageIDs[Count] := TOpcPassageID(Stmt.ColumnInt64(0));
    Inc(Count);
  end;
end;

function TSQLiteStoreReader.TextIndex: ITextIndex;
begin
  Result := FTextIndex;
end;

constructor TSQLiteTextIndex.Create(const ALibrary: ISQLiteLibrary;
  const APath: UTF8String);
var
  ApplicationID, Version, Metadata: ISQLiteStatement;
  Sidecars: array[0..1] of UTF8String;
begin
  inherited Create;
  FLibrary := ALibrary;
  FSearchLock := nil;
  Sidecars[0] := APath + '-wal';
  Sidecars[1] := APath + '-shm';
  if FileExists(string(Sidecars[0])) or FileExists(string(Sidecars[1])) then
    raise EOpcCoreError.Create(cekInvariantViolation, 'SQLite store depends on a sidecar file');
  FDatabase := OpenSQLiteDatabase(ALibrary, APath,
    SQLITE_OPEN_READONLY or SQLITE_OPEN_FULLMUTEX);
  FDatabase.Execute('PRAGMA query_only=ON;');
  ApplicationID := OpenSQLiteStatement(FDatabase, 'PRAGMA application_id');
  Version := OpenSQLiteStatement(FDatabase, 'PRAGMA user_version');
  if (ApplicationID.Step <> SQLITE_ROW) or
     (ApplicationID.ColumnInt64(0) <> OPC_STORE_APPLICATION_ID) or
     (Version.Step <> SQLITE_ROW) or
     (Version.ColumnInt64(0) <> OPC_STORE_SCHEMA_VERSION) then
    raise EOpcCoreError.Create(cekInvariantViolation, 'SQLite text index schema is invalid');
  Metadata := OpenSQLiteStatement(FDatabase,
    'SELECT value FROM metadata WHERE key=''fts_tokenizer''');
  if (Metadata.Step <> SQLITE_ROW) or
     (Metadata.ColumnText(0) <> OPC_FTS_TOKENIZER) then
    raise EOpcCoreError.Create(cekInvariantViolation, 'SQLite text index tokenizer is invalid');
  FSearchLock := TCriticalSection.Create;
end;

destructor TSQLiteTextIndex.Destroy;
begin
  FreeAndNil(FSearchLock);
  FDatabase := nil;
  FLibrary := nil;
  inherited Destroy;
end;

function TSQLiteTextIndex.ValidateScope(const ADatabase: ISQLiteDatabase;
  const AScope: TPassageScope;
  const ACancellation: IOpcCancellationToken): Boolean;
var
  StartAt, Count, I: SizeInt;
  Sql: UTF8String;
  Statement: ISQLiteStatement;
  Found: QWord;
begin
  Result := AScope.IsRestricted;
  if not AScope.IsRestricted then Exit;
  if Length(AScope.PassageIDs) = 0 then Exit;
  StartAt := 0;
  while StartAt < Length(AScope.PassageIDs) do begin
    if ACancellation <> nil then ACancellation.ThrowIfCancelled;
    Count := Length(AScope.PassageIDs) - StartAt;
    if Count > SQLITE_SCOPE_BATCH then Count := SQLITE_SCOPE_BATCH;
    Sql := 'SELECT count(*) FROM passages WHERE passage_id IN ' + SqlForAllowedRows(Count);
    Statement := OpenSQLiteStatement(ADatabase, Sql);
    for I := 0 to Count - 1 do begin
      if (ACancellation <> nil) and ((I mod 64) = 0) then
        ACancellation.ThrowIfCancelled;
      if QWord(AScope.PassageIDs[StartAt + I]) > QWord(High(Int64)) then
        raise EOpcServiceError.Create(secInvalidArguments, 'Passage scope has an invalid row ID');
      Statement.BindInt64(I + 1, Int64(QWord(AScope.PassageIDs[StartAt + I])));
    end;
    if Statement.Step <> SQLITE_ROW then
      raise EOpcCoreError.Create(cekInvariantViolation, 'Passage scope check returned no row');
    Found := QWord(Statement.ColumnInt64(0));
    if Found <> QWord(Count) then
      raise EOpcServiceError.Create(secInvalidArguments, 'Passage scope has a missing or duplicate row ID');
    Inc(StartAt, Count);
    if ACancellation <> nil then ACancellation.ThrowIfCancelled;
  end;
end;

function TSQLiteTextIndex.SearchBatch(const ADatabase: ISQLiteDatabase;
  const AQuery: UTF8String;
  const AIDs: TPassageIDArray; AStart, ACount: SizeInt; ARestricted: Boolean;
  ALimit: QWord; const ACancellation: IOpcCancellationToken): TTextCandidateArray;
var
  Sql: UTF8String;
  Statement: ISQLiteStatement;
  BindIndex, I, Count: SizeInt;
  Score: Double;
  ProgressState: TSQLiteProgressState;
  ProgressInstalled: Boolean;
begin
  Result := nil;
  Sql := 'SELECT rowid,-bm25(passages_fts,2.0,1.0) FROM passages_fts WHERE passages_fts MATCH ?';
  if ARestricted then Sql := Sql + ' AND rowid IN ' + SqlForAllowedRows(ACount);
  Sql := Sql + ' ORDER BY 2 DESC,rowid ASC LIMIT ?';
  Statement := nil;
  ProgressState := nil;
  ProgressInstalled := False;
  try
    Statement := OpenSQLiteStatement(ADatabase, Sql);
    Statement.BindText(1, EscapeFtsPhrase(AQuery));
    BindIndex := 2;
    if ARestricted then begin
      for I := AStart to AStart + ACount - 1 do begin
        Statement.BindInt64(BindIndex, Int64(QWord(AIDs[I])));
        Inc(BindIndex);
      end;
    end;
    if ALimit > QWord(High(Int64)) then
      raise EOpcCoreError.Create(cekArithmeticOverflow, 'FTS candidate limit is too large');
    Statement.BindInt64(BindIndex, Int64(ALimit));
    Count := 0;
    if ACancellation <> nil then begin
      ProgressState := TSQLiteProgressState.Create(ACancellation);
      ADatabase.SetProgressHandler(SQLITE_PROGRESS_OPCODES,
        @SQLiteProgressCallback, ProgressState);
      ProgressInstalled := True;
    end;
    try
      try
        while Statement.Step = SQLITE_ROW do begin
          if ACancellation <> nil then ACancellation.ThrowIfCancelled;
          Score := Statement.ColumnDouble(1);
          if IsNan(Score) or IsInfinite(Score) then
            raise EOpcCoreError.Create(cekInvariantViolation, 'FTS returned a non-finite score');
          SetLength(Result, Count + 1);
          Result[Count].PassageID := TOpcPassageID(Statement.ColumnInt64(0));
          Result[Count].Score := Score;
          Result[Count].Rank := QWord(Count + 1);
          Inc(Count);
        end;
      except
        on E: ESQLiteError do
          if (ProgressState = nil) or not ProgressState.Interrupted then raise;
      end;
    finally
      try
        if ProgressInstalled then
          ADatabase.SetProgressHandler(0, nil, nil);
      finally
        ProgressInstalled := False;
        Statement := nil;
      end;
    end;
    if (ProgressState <> nil) and ProgressState.Interrupted then begin
      if ProgressState.CallbackFailed then
        raise EOpcServiceError.Create(secInternalError,
          'SQLite cancellation callback failed');
      if ACancellation <> nil then ACancellation.ThrowIfCancelled;
      raise EOpcServiceError.Create(secCancelled,
        'SQLite query was interrupted by cancellation');
    end;
  finally
    if ProgressInstalled then
      ADatabase.SetProgressHandler(0, nil, nil);
    Statement := nil;
    ProgressState.Free;
  end;
end;

function TSQLiteTextIndex.SearchCandidates(const AQuery: UTF8String;
  const AScope: TPassageScope; ACandidateLimit: QWord;
  const ACancellation: IOpcCancellationToken): TTextCandidateArray;
var
  StartAt, Count, I: SizeInt;
  Batch: TTextCandidateArray;
  Entered: Boolean;
begin
  RequireValidUtf8(AQuery, 'FTS query');
  if Pos(#0, AQuery) > 0 then
    raise EOpcServiceError.Create(secInvalidArguments, 'FTS query has a NUL byte');
  Result := nil;
  if (AQuery = '') or (ACandidateLimit = 0) then Exit;
  if ACancellation <> nil then ACancellation.ThrowIfCancelled;
  Entered := False;
  while not Entered do begin
    Entered := FSearchLock.TryEnter;
    if not Entered then begin
      if ACancellation <> nil then ACancellation.ThrowIfCancelled;
      Sleep(1);
    end;
  end;
  try
    if ACancellation <> nil then ACancellation.ThrowIfCancelled;
    if AScope.IsRestricted and (Length(AScope.PassageIDs) = 0) then Exit;
    ValidateScope(FDatabase, AScope, ACancellation);
    if not AScope.IsRestricted then begin
      Result := SearchBatch(FDatabase, AQuery, AScope.PassageIDs, 0, 0, False,
        ACandidateLimit, ACancellation);
    end else begin
      StartAt := 0;
      while StartAt < Length(AScope.PassageIDs) do begin
        if ACancellation <> nil then ACancellation.ThrowIfCancelled;
        Count := Length(AScope.PassageIDs) - StartAt;
        if Count > SQLITE_SCOPE_BATCH then Count := SQLITE_SCOPE_BATCH;
        Batch := SearchBatch(FDatabase, AQuery, AScope.PassageIDs, StartAt, Count,
          True, ACandidateLimit, ACancellation);
        for I := 0 to High(Batch) do begin
          SetLength(Result, Length(Result) + 1);
          Result[High(Result)] := Batch[I];
        end;
        KeepTopCandidates(Result, ACandidateLimit);
        Inc(StartAt, Count);
      end;
    end;
  finally
    FSearchLock.Release;
  end;
  if Length(Result) = 0 then Exit;
  KeepTopCandidates(Result, ACandidateLimit);
  for I := 0 to High(Result) do Result[I].Rank := QWord(I + 1);
end;

end.
