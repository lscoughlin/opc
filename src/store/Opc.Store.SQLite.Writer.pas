{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: sqlite_writer
notes:
  - this writes deterministic storage records inside one build transaction
  - destruction rolls back an unfinished build
---
}
unit Opc.Store.SQLite.Writer;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  BaseUnix, SysUtils, Opc.Core.Json, Opc.Core.Types, Opc.Store.SQLite.API;

type
  TSQLiteStoreCounts = record
    Sources: QWord;
    Chunks: QWord;
    References: QWord;
    Passages: QWord;
    Vectors: QWord;
  end;

  TSQLiteStoreWriter = class
  private
    FDatabase: ISQLiteDatabase;
    FPath: UTF8String;
    FOwnsPath: Boolean;
    FFinalized: Boolean;
    FTransactionActive: Boolean;
    FInsertSource: ISQLiteStatement;
    FInsertChunk: ISQLiteStatement;
    FInsertReference: ISQLiteStatement;
    FInsertPassage: ISQLiteStatement;
    FInsertFts: ISQLiteStatement;
    FVerifyPassageSource: ISQLiteStatement;
    FVerifyReferenceTarget: ISQLiteStatement;
    procedure RequireOpen;
    procedure PrepareStatements;
    procedure SetMetadataInternal(const AKey, AValue: UTF8String);
    procedure CheckStep(const AStatement: ISQLiteStatement);
    procedure ValidateFrontMatter(AStatus: TOpcFrontMatterStatus;
      const AValue: IOpcJsonValue; const ADiagnostic: TOpcOptionalString);
    procedure ReleaseStatements;
    procedure CheckIntegrity;
    function ScalarCount(const ASql: UTF8String): QWord;
  public
    constructor Create(const ALibrary: ISQLiteLibrary; const APath: UTF8String);
    destructor Destroy; override;
    procedure SetMetadata(const AKey, AValue: UTF8String);
    procedure WriteSource(const ASource: TDocument);
    procedure WriteChunk(const AChunk: TChunk);
    procedure WriteReference(const AReference: TDocumentReference; AOrdinal: QWord);
    procedure WritePassage(const APassage: TPassage);
    function Counts: TSQLiteStoreCounts;
    procedure FinalizeStore;
    property Finalized: Boolean read FFinalized;
  end;

implementation

uses
  fpjson, Opc.Core.Errors, Opc.Core.Hash,
  Opc.Core.Paths, Opc.Core.Utf8, Opc.Store.SQLite.Schema;

function BytesFromUtf8(const AValue: UTF8String): TBytes;
var
  I: SizeInt;
begin
  Result := nil;
  RequireValidUtf8(AValue, 'Stored text');
  SetLength(Result, Length(AValue));
  for I := 1 to Length(AValue) do Result[I - 1] := Byte(Ord(AValue[I]));
end;

function FrontMatterStatusName(AStatus: TOpcFrontMatterStatus): UTF8String;
begin
  case AStatus of
    fmsPresent: Result := 'present';
    fmsAbsent: Result := 'absent';
    fmsInvalid: Result := 'invalid';
  else
    raise EOpcCoreError.Create(cekInvariantViolation, 'Unknown front matter status');
  end;
end;

function ReferenceKindName(AKind: TOpcReferenceKind): UTF8String;
begin
  case AKind of
    drkMarkdownLink: Result := 'markdown_link';
    drkRelatedDoc: Result := 'related_doc';
    drkRootDefault: Result := 'root_default';
  else
    raise EOpcCoreError.Create(cekInvariantViolation, 'Unknown document reference kind');
  end;
end;

function QWordToInt64(AValue: QWord; const ALabel: string): Int64;
begin
  if AValue > QWord(High(Int64)) then
    raise EOpcCoreError.Create(cekArithmeticOverflow, ALabel + ' exceeds SQLite integer range');
  Result := Int64(AValue);
end;

function JsonArray(const AValues: TOpcStringArray): UTF8String;
var
  Data: TJSONArray;
  Value: IOpcJsonValue;
  I: SizeInt;
begin
  Data := TJSONArray.Create;
  try
    for I := 0 to High(AValues) do begin
      RequireValidUtf8(AValues[I], 'Heading');
      Data.Add(AValues[I]);
    end;
    Value := OpcJsonValueFromOwned(Data);
    Data := nil;
    Result := Value.ToJsonUtf8;
  finally
    Data.Free;
  end;
end;

function HeadingText(const AValues: TOpcStringArray): UTF8String;
var
  I: SizeInt;
begin
  Result := '';
  for I := 0 to High(AValues) do begin
    if I > 0 then Result := Result + ' ';
    Result := Result + AValues[I];
  end;
end;

procedure BindOptionalText(const AStatement: ISQLiteStatement; AIndex: LongInt;
  const AValue: TOpcOptionalString);
begin
  if AValue.HasValue then AStatement.BindText(AIndex, AValue.Value)
  else AStatement.BindNull(AIndex);
end;

constructor TSQLiteStoreWriter.Create(const ALibrary: ISQLiteLibrary;
  const APath: UTF8String);
const
  SIDECAR_SUFFIXES: array[0..2] of string = ('-wal', '-shm', '-journal');
var
  FileDescriptor: cint;
  SidecarIndex: SizeInt;
  SidecarPath: string;
  PathInfo: TStat;
begin
  inherited Create;
  FOwnsPath := False;
  FPath := APath;
  if (FPath = '') or (Pos(#0, string(FPath)) > 0) then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'SQLite store path is empty or contains NUL');
  if fpLStat(PChar(string(FPath)), PathInfo) = 0 then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'SQLite store path already exists');
  for SidecarIndex := Low(SIDECAR_SUFFIXES) to High(SIDECAR_SUFFIXES) do begin
    SidecarPath := string(FPath) + SIDECAR_SUFFIXES[SidecarIndex];
    if fpLStat(PChar(SidecarPath), PathInfo) = 0 then
      raise EOpcCoreError.Create(cekInvalidArgument,
        'SQLite store sidecar path already exists');
  end;
  FileDescriptor := fpOpen(PChar(string(FPath)), O_CREAT or O_EXCL or O_RDWR,
    S_IRUSR or S_IWUSR);
  if FileDescriptor < 0 then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'Cannot reserve a new SQLite store path');
  FOwnsPath := True;
  if fpClose(FileDescriptor) <> 0 then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'Cannot close the reserved SQLite store path');
  try
    if ALibrary = nil then
      raise EOpcCoreError.Create(cekInvalidArgument,
        'SQLite library interface is not set');
    FDatabase := OpenSQLiteDatabase(ALibrary, FPath,
      SQLITE_OPEN_READWRITE or SQLITE_OPEN_CREATE or SQLITE_OPEN_FULLMUTEX);
    FDatabase.Execute('PRAGMA foreign_keys=ON; PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL;');
    CreateOpcStoreSchema(FDatabase);
    FDatabase.Execute('BEGIN IMMEDIATE;');
    FTransactionActive := True;
    SetMetadataInternal('schema_version', '1');
    SetMetadataInternal('fts_schema_version', '1');
    SetMetadataInternal('fts_tokenizer', OPC_FTS_TOKENIZER);
    PrepareStatements;
  except
    if FTransactionActive then begin
      try FDatabase.Execute('ROLLBACK;') except end;
      FTransactionActive := False;
    end;
    ReleaseStatements;
    if FDatabase <> nil then
      try FDatabase.Close except end;
    FDatabase := nil;
    if FOwnsPath then DeleteFile(string(FPath));
    raise;
  end;
end;

destructor TSQLiteStoreWriter.Destroy;
begin
  ReleaseStatements;
  if (FDatabase <> nil) and FTransactionActive then begin
    try FDatabase.Execute('ROLLBACK;') except end;
    FTransactionActive := False;
  end;
  if FOwnsPath and not FFinalized then begin
    if FDatabase <> nil then
      try FDatabase.Close except end;
    DeleteFile(string(FPath));
    DeleteFile(string(FPath + '-wal'));
    DeleteFile(string(FPath + '-shm'));
    DeleteFile(string(FPath + '-journal'));
  end;
  FDatabase := nil;
  inherited Destroy;
end;

procedure TSQLiteStoreWriter.RequireOpen;
begin
  if FFinalized or (FDatabase = nil) or not FTransactionActive then
    raise EOpcCoreError.Create(cekInvariantViolation, 'SQLite store writer is not active');
end;

procedure TSQLiteStoreWriter.PrepareStatements;
begin
  FInsertSource := OpenSQLiteStatement(FDatabase,
    'INSERT INTO sources(source_id,canonical_name,revision,canonical_uri,content_sha256,media_type,body,byte_count,searchable,front_matter_status,front_matter_json,front_matter_diagnostic) VALUES(?,?,?,?,?,?,?,?,?,?,?,?)');
  FInsertChunk := OpenSQLiteStatement(FDatabase,
    'INSERT INTO chunks(chunk_id,source_id,ordinal,heading_path_json,heading_text,line_start,line_end,body,front_matter_status,front_matter_json) VALUES(?,?,?,?,?,?,?,?,?,?)');
  FInsertReference := OpenSQLiteStatement(FDatabase,
    'INSERT INTO document_references(origin_source_id,origin_chunk_id,ordinal,kind,name,original_target,target_source_id,label_text,anchor,available,external_uri,availability_reason) VALUES(?,?,?,?,?,?,?,?,?,?,?,?)');
  FInsertPassage := OpenSQLiteStatement(FDatabase,
    'INSERT INTO passages(passage_id,chunk_id,ordinal,line_start,line_end,body,vector_row) VALUES(?,?,?,?,?,?,?)');
  FInsertFts := OpenSQLiteStatement(FDatabase,
    'INSERT INTO passages_fts(rowid,heading,body) SELECT ?,heading_text,? FROM chunks WHERE chunk_id=?');
  FVerifyPassageSource := OpenSQLiteStatement(FDatabase,
    'SELECT sources.searchable FROM chunks JOIN sources USING(source_id) WHERE chunks.chunk_id=?');
  FVerifyReferenceTarget := OpenSQLiteStatement(FDatabase,
    'SELECT canonical_name FROM sources WHERE source_id=?');
end;

procedure TSQLiteStoreWriter.ReleaseStatements;
begin
  FInsertSource := nil;
  FInsertChunk := nil;
  FInsertReference := nil;
  FInsertPassage := nil;
  FInsertFts := nil;
  FVerifyPassageSource := nil;
  FVerifyReferenceTarget := nil;
end;

procedure TSQLiteStoreWriter.CheckStep(const AStatement: ISQLiteStatement);
begin
  if AStatement.Step <> SQLITE_DONE then
    raise EOpcCoreError.Create(cekInvariantViolation, 'SQLite write did not complete');
  AStatement.Reset;
end;

procedure TSQLiteStoreWriter.SetMetadataInternal(const AKey, AValue: UTF8String);
var
  Statement: ISQLiteStatement;
begin
  Statement := OpenSQLiteStatement(FDatabase,
    'INSERT INTO metadata(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value');
  Statement.BindText(1, AKey);
  Statement.BindText(2, AValue);
  CheckStep(Statement);
end;

procedure TSQLiteStoreWriter.SetMetadata(const AKey, AValue: UTF8String);
begin
  RequireOpen;
  if AKey = '' then
    raise EOpcCoreError.Create(cekInvalidArgument, 'Store metadata key is empty');
  RequireValidUtf8(AKey, 'Store metadata key');
  RequireValidUtf8(AValue, 'Store metadata value');
  SetMetadataInternal(AKey, AValue);
end;

procedure TSQLiteStoreWriter.ValidateFrontMatter(AStatus: TOpcFrontMatterStatus;
  const AValue: IOpcJsonValue; const ADiagnostic: TOpcOptionalString);
begin
  case AStatus of
    fmsPresent:
      if (AValue = nil) or not AValue.IsObject or ADiagnostic.HasValue then
        raise EOpcCoreError.Create(cekInvariantViolation,
          'Present front matter needs an object and no diagnostic');
    fmsAbsent:
      if (AValue <> nil) or ADiagnostic.HasValue then
        raise EOpcCoreError.Create(cekInvariantViolation,
          'Absent front matter has no value or diagnostic');
    fmsInvalid:
      if (AValue <> nil) or not ADiagnostic.HasValue or (ADiagnostic.Value = '') then
        raise EOpcCoreError.Create(cekInvariantViolation,
          'Invalid front matter needs a diagnostic and no value');
  end;
end;

procedure TSQLiteStoreWriter.WriteSource(const ASource: TDocument);
var
  SourceBytes: TBytes;
  Digest: UTF8String;
  FrontMatterJson: UTF8String;
  CanonicalName: UTF8String;
begin
  RequireOpen;
  RequireCanonicalDocumentName(ASource.Name);
  CanonicalName := ASource.Name;
  ValidateFrontMatter(ASource.FrontMatterStatus, ASource.FrontMatter,
    ASource.FrontMatterDiagnostic);
  RequireValidUtf8(ASource.Text, 'Document body');
  SourceBytes := BytesFromUtf8(ASource.Text);
  if QWord(Length(SourceBytes)) <> ASource.ByteCount then
    raise EOpcCoreError.Create(cekInvariantViolation, 'Document byte count does not match its body');
  Digest := DigestToHex(Sha256Bytes(SourceBytes));
  if Digest <> ASource.ContentSha256 then
    raise EOpcCoreError.Create(cekInvariantViolation, 'Document content digest does not match its body');
  if ComputeSourceID(CanonicalName, SourceBytes) <> ASource.SourceID then
    raise EOpcCoreError.Create(cekInvariantViolation, 'Document source ID does not match its name and bytes');
  if ASource.FrontMatterStatus = fmsPresent then
    FrontMatterJson := ASource.FrontMatter.ToJsonUtf8
  else
    FrontMatterJson := '';

  FInsertSource.BindText(1, ASource.SourceID);
  FInsertSource.BindText(2, ASource.Name);
  FInsertSource.BindText(3, ASource.Revision);
  BindOptionalText(FInsertSource, 4, ASource.CanonicalUri);
  FInsertSource.BindText(5, ASource.ContentSha256);
  FInsertSource.BindText(6, ASource.MediaType);
  FInsertSource.BindText(7, ASource.Text);
  FInsertSource.BindInt64(8, QWordToInt64(ASource.ByteCount, 'Document byte count'));
  FInsertSource.BindInt(9, Ord(ASource.Searchable));
  FInsertSource.BindText(10, FrontMatterStatusName(ASource.FrontMatterStatus));
  if ASource.FrontMatterStatus = fmsPresent then FInsertSource.BindText(11, FrontMatterJson)
  else FInsertSource.BindNull(11);
  BindOptionalText(FInsertSource, 12, ASource.FrontMatterDiagnostic);
  CheckStep(FInsertSource);
end;

procedure TSQLiteStoreWriter.WriteChunk(const AChunk: TChunk);
var
  FrontMatterJson: UTF8String;
  SourceDigest: TSha256Bytes;
begin
  RequireOpen;
  if not TryHexToDigest(AChunk.SourceID, SourceDigest) then
    raise EOpcCoreError.Create(cekInvalidDigest, 'Chunk source ID is malformed');
  if not TryHexToDigest(AChunk.ChunkID, SourceDigest) then
    raise EOpcCoreError.Create(cekInvalidDigest, 'Chunk ID is malformed');
  if (AChunk.LineStart = 0) or (AChunk.LineEnd < AChunk.LineStart) then
    raise EOpcCoreError.Create(cekInvalidArgument, 'Chunk line range is invalid');
  RequireValidUtf8(AChunk.Text, 'Chunk text');
  if (AChunk.FrontMatterStatus = fmsPresent) and
     ((AChunk.FrontMatter = nil) or not AChunk.FrontMatter.IsObject) then
    raise EOpcCoreError.Create(cekInvariantViolation,
      'Present chunk front matter needs an object');
  if (AChunk.FrontMatterStatus <> fmsPresent) and (AChunk.FrontMatter <> nil) then
    raise EOpcCoreError.Create(cekInvariantViolation,
      'Non-present chunk front matter has a value');
  if AChunk.FrontMatterStatus = fmsPresent then
    FrontMatterJson := AChunk.FrontMatter.ToJsonUtf8
  else
    FrontMatterJson := '';

  FInsertChunk.BindText(1, AChunk.ChunkID);
  FInsertChunk.BindText(2, AChunk.SourceID);
  FInsertChunk.BindInt64(3, QWordToInt64(AChunk.Ordinal, 'Chunk ordinal'));
  FInsertChunk.BindText(4, JsonArray(AChunk.HeadingPath));
  FInsertChunk.BindText(5, HeadingText(AChunk.HeadingPath));
  FInsertChunk.BindInt64(6, QWordToInt64(AChunk.LineStart, 'Chunk start line'));
  FInsertChunk.BindInt64(7, QWordToInt64(AChunk.LineEnd, 'Chunk end line'));
  FInsertChunk.BindText(8, AChunk.Text);
  FInsertChunk.BindText(9, FrontMatterStatusName(AChunk.FrontMatterStatus));
  if AChunk.FrontMatterStatus = fmsPresent then FInsertChunk.BindText(10, FrontMatterJson)
  else FInsertChunk.BindNull(10);
  CheckStep(FInsertChunk);
end;

procedure TSQLiteStoreWriter.WriteReference(const AReference: TDocumentReference;
  AOrdinal: QWord);
begin
  RequireOpen;
  RequireValidUtf8(AReference.OriginSourceID, 'Reference origin source ID');
  RequireValidUtf8(AReference.Name, 'Reference name');
  RequireValidUtf8(AReference.OriginalTarget, 'Reference original target');
  if AReference.OriginalTarget = '' then
    raise EOpcCoreError.Create(cekInvalidArgument, 'Reference original target is empty');
  if AReference.ExternalUri.HasValue and
     (AReference.Available or AReference.TargetSourceID.HasValue) then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'External references cannot be available local documents');
  if AReference.TargetSourceID.HasValue then begin
    FVerifyReferenceTarget.BindText(1, AReference.TargetSourceID.Value);
    if FVerifyReferenceTarget.Step <> SQLITE_ROW then
      raise EOpcCoreError.Create(cekInvariantViolation,
        'Reference target source does not exist');
    if FVerifyReferenceTarget.ColumnText(0) <> AReference.Name then begin
      FVerifyReferenceTarget.Reset;
      raise EOpcCoreError.Create(cekInvariantViolation,
        'Reference target source and canonical name differ');
    end;
    FVerifyReferenceTarget.Reset;
  end;
  FInsertReference.BindText(1, AReference.OriginSourceID);
  BindOptionalText(FInsertReference, 2, AReference.OriginChunkID);
  FInsertReference.BindInt64(3, QWordToInt64(AOrdinal, 'Reference ordinal'));
  FInsertReference.BindText(4, ReferenceKindName(AReference.Kind));
  FInsertReference.BindText(5, AReference.Name);
  FInsertReference.BindText(6, AReference.OriginalTarget);
  BindOptionalText(FInsertReference, 7, AReference.TargetSourceID);
  BindOptionalText(FInsertReference, 8, AReference.LabelText);
  BindOptionalText(FInsertReference, 9, AReference.Anchor);
  FInsertReference.BindInt(10, Ord(AReference.Available));
  BindOptionalText(FInsertReference, 11, AReference.ExternalUri);
  BindOptionalText(FInsertReference, 12, AReference.AvailabilityReason);
  CheckStep(FInsertReference);
end;

procedure TSQLiteStoreWriter.WritePassage(const APassage: TPassage);
var
  Rc: TSQLiteResult;
begin
  RequireOpen;
  if (APassage.LineStart = 0) or (APassage.LineEnd < APassage.LineStart) then
    raise EOpcCoreError.Create(cekInvalidArgument, 'Passage line range is invalid');
  RequireValidUtf8(APassage.Text, 'Passage text');
  if ComputePassageID(APassage.ChunkID, APassage.Ordinal, APassage.Text) <>
     APassage.PassageID then
    raise EOpcCoreError.Create(cekInvariantViolation,
      'Passage ID does not match its chunk, ordinal, and normalized text');
  FVerifyPassageSource.BindText(1, APassage.ChunkID);
  Rc := FVerifyPassageSource.Step;
  if Rc <> SQLITE_ROW then begin
    FVerifyPassageSource.Reset;
    raise EOpcCoreError.Create(cekInvariantViolation,
      'Passage chunk does not exist');
  end;
  if FVerifyPassageSource.ColumnInt(0) <> 1 then begin
    FVerifyPassageSource.Reset;
    raise EOpcCoreError.Create(cekInvariantViolation,
      'A fetchable-only source cannot have passages');
  end;
  FVerifyPassageSource.Reset;
  FInsertPassage.BindInt64(1, QWordToInt64(QWord(APassage.PassageID), 'Passage ID'));
  FInsertPassage.BindText(2, APassage.ChunkID);
  FInsertPassage.BindInt64(3, QWordToInt64(APassage.Ordinal, 'Passage ordinal'));
  FInsertPassage.BindInt64(4, QWordToInt64(APassage.LineStart, 'Passage start line'));
  FInsertPassage.BindInt64(5, QWordToInt64(APassage.LineEnd, 'Passage end line'));
  FInsertPassage.BindText(6, APassage.Text);
  if APassage.VectorRow.HasValue then
    FInsertPassage.BindInt64(7, APassage.VectorRow.Value)
  else
    FInsertPassage.BindNull(7);
  CheckStep(FInsertPassage);

  FInsertFts.BindInt64(1, QWordToInt64(QWord(APassage.PassageID), 'Passage ID'));
  FInsertFts.BindText(2, APassage.Text);
  FInsertFts.BindText(3, APassage.ChunkID);
  Rc := FInsertFts.Step;
  if (Rc <> SQLITE_DONE) or (FDatabase.Changes <> 1) then
    raise EOpcCoreError.Create(cekInvariantViolation,
      'FTS passage row has no matching chunk');
  FInsertFts.Reset;
end;

function TSQLiteStoreWriter.ScalarCount(const ASql: UTF8String): QWord;
var
  Statement: ISQLiteStatement;
begin
  Statement := OpenSQLiteStatement(FDatabase, ASql);
  if Statement.Step <> SQLITE_ROW then
    raise EOpcCoreError.Create(cekInvariantViolation, 'SQLite count query returned no row');
  Result := QWord(Statement.ColumnInt64(0));
end;

function TSQLiteStoreWriter.Counts: TSQLiteStoreCounts;
begin
  RequireOpen;
  Result.Sources := ScalarCount('SELECT count(*) FROM sources');
  Result.Chunks := ScalarCount('SELECT count(*) FROM chunks');
  Result.References := ScalarCount('SELECT count(*) FROM document_references');
  Result.Passages := ScalarCount('SELECT count(*) FROM passages');
  Result.Vectors := ScalarCount('SELECT count(*) FROM passages WHERE vector_row IS NOT NULL');
end;

procedure TSQLiteStoreWriter.CheckIntegrity;
var
  Statement: ISQLiteStatement;
  CountsValue: TSQLiteStoreCounts;
begin
  Statement := OpenSQLiteStatement(FDatabase, 'PRAGMA integrity_check');
  if (Statement.Step <> SQLITE_ROW) or (Statement.ColumnText(0) <> 'ok') then
    raise EOpcCoreError.Create(cekInvariantViolation, 'SQLite integrity check failed');
  Statement := OpenSQLiteStatement(FDatabase, 'PRAGMA foreign_key_check');
  if Statement.Step = SQLITE_ROW then
    raise EOpcCoreError.Create(cekInvariantViolation, 'SQLite foreign key check failed');
  CountsValue.Sources := ScalarCount('SELECT count(*) FROM sources');
  CountsValue.Chunks := ScalarCount('SELECT count(*) FROM chunks');
  CountsValue.References := ScalarCount('SELECT count(*) FROM document_references');
  CountsValue.Passages := ScalarCount('SELECT count(*) FROM passages');
  CountsValue.Vectors := ScalarCount('SELECT count(*) FROM passages WHERE vector_row IS NOT NULL');
  if ScalarCount('SELECT count(*) FROM passages_fts') <> CountsValue.Passages then
    raise EOpcCoreError.Create(cekInvariantViolation, 'FTS and passage row counts differ');
end;

procedure TSQLiteStoreWriter.FinalizeStore;
var
  CountsValue: TSQLiteStoreCounts;
  Sidecars: array[0..2] of UTF8String;
  I: SizeInt;
begin
  RequireOpen;
  CountsValue := Counts;
  SetMetadataInternal('source_count', UTF8String(UIntToStr(CountsValue.Sources)));
  SetMetadataInternal('chunk_count', UTF8String(UIntToStr(CountsValue.Chunks)));
  SetMetadataInternal('reference_count', UTF8String(UIntToStr(CountsValue.References)));
  SetMetadataInternal('passage_count', UTF8String(UIntToStr(CountsValue.Passages)));
  SetMetadataInternal('vector_count', UTF8String(UIntToStr(CountsValue.Vectors)));
  FDatabase.Execute('INSERT INTO passages_fts(passages_fts) VALUES(''integrity-check'');');
  FDatabase.Execute('COMMIT;');
  FTransactionActive := False;
  FDatabase.Execute('PRAGMA optimize; PRAGMA journal_mode=DELETE;');
  CheckIntegrity;
  ReleaseStatements;
  FDatabase.Close;
  FDatabase := nil;
  Sidecars[0] := FPath + '-wal';
  Sidecars[1] := FPath + '-shm';
  Sidecars[2] := FPath + '-journal';
  for I := 0 to High(Sidecars) do
    if FileExists(string(Sidecars[I])) then
      raise EOpcCoreError.Create(cekInvariantViolation, 'SQLite store has a sidecar file');
  FFinalized := True;
end;

end.
