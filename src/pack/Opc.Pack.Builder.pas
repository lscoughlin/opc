{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: bundle_builder
notes:
  - builds immutable bundles in an owned sibling staging directory
  - vector rows and embedding batches have finite memory bounds
---
}
unit Opc.Pack.Builder;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  Opc.Core.Types, Opc.Ingest.Config, Opc.Store.SQLite.API;

type
  IBuildFaultInjector = interface
    ['{6F846C0B-2E1A-4096-8451-3FC276B55846}']
    procedure Checkpoint(const AName: UTF8String);
  end;

  TPackBuildOptions = record
    OutputDirectory: UTF8String;
    FaultInjector: IBuildFaultInjector;
  end;

procedure BuildCorpusBundle(const AConfig: TBuildConfig;
  const ACorpus: TBuildCorpus; const AOptions: TPackBuildOptions;
  const ASQLiteLibrary: ISQLiteLibrary);
procedure ValidateBuildEmbeddingProfile(const AConfig: TBuildConfig;
  const ACorpus: TBuildCorpus);

implementation

uses
  BaseUnix, Classes, SysUtils, fpjson, Opc.Bundle.Manifest,
  Opc.Bundle.Provenance, Opc.Bundle.Verify,
  Opc.Core.Checked, Opc.Core.Errors, Opc.Core.Hash, Opc.Core.Interfaces,
  Opc.Core.Json,
  Opc.Embed.ONNX, Opc.Embed.Profile, Opc.Embed.WordPiece,
  Opc.Ingest.Discovery, Opc.Ingest.PassageWindows, Opc.Ingest.Publication,
  Opc.Pack.PassageQueue,
  Opc.Store.SQLite.Writer, Opc.Vector.Matrix,
  Opc.Vector.Matrix.Writer, Opc.Vector.Usearch, Opc.Vector.Usearch.API;

const
  MAX_BUILD_TEXT_BYTES = QWord(512) * 1024 * 1024;
  MAX_ANN_BUILD_BYTES = QWord(512) * 1024 * 1024;
  MAX_BATCH_TEXT_BYTES = QWord(4) * 1024 * 1024;
  MAX_PASSAGE_WORKER_RESERVE = MAX_BATCH_TEXT_BYTES * 4 + 80 * 1024 * 1024;
  BUILDER_VERSION = '1.0.0';
  BUNDLE_SCHEMA_VERSION = 'opc.bundle/1';
  PROVENANCE_SCHEMA_VERSION = 'opc.provenance/1';
  SOURCE_IDENTITY_POLICY = 'opc.source/1';
  ROOT_SELECTION_POLICY = 'opc.root/1';

type
  TPassageProducer = class(TThread)
  private
    FChunks: TPublishedChunkArray;
    FReferences: TPassageReferenceArray;
    FTokenizer: TWordPieceTokenizer;
    FProfile: TEmbeddingProfile;
    FQueue: TPassageWorkQueue;
    procedure Produce;
  protected
    procedure Execute; override;
  public
    constructor Create(const AChunks: TPublishedChunkArray;
      const AReferences: TPassageReferenceArray;
      ATokenizer: TWordPieceTokenizer; const AProfile: TEmbeddingProfile;
      AQueue: TPassageWorkQueue);
  end;

function PosixFsync(AFileDescriptor: LongInt): LongInt; cdecl;
  external 'c' name 'fsync';

{$IFDEF DARWIN}
function PosixRenameNoReplace(ADirectory1: LongInt; APath1: PAnsiChar;
  ADirectory2: LongInt; APath2: PAnsiChar; AFlags: LongWord): LongInt; cdecl;
  external 'c' name 'renameatx_np';
const
  OPC_AT_FDCWD = -2;
  OPC_RENAME_EXCL = 4;
{$ELSE}
function PosixRenameNoReplace(ADirectory1: LongInt; APath1: PAnsiChar;
  ADirectory2: LongInt; APath2: PAnsiChar; AFlags: LongWord): LongInt; cdecl;
  external 'c' name 'renameat2';
const
  OPC_AT_FDCWD = -100;
  OPC_RENAME_EXCL = 1;
{$ENDIF}

function Utf8Bytes(const AValue: UTF8String): TBytes;
var
  I: SizeInt;
begin
  Result := nil;
  SetLength(Result, Length(AValue));
  for I := 1 to Length(AValue) do Result[I - 1] := Byte(Ord(AValue[I]));
end;

function FileDigest(const APath: UTF8String; out ASize: QWord): UTF8String;
var
  Stream: TFileStream;
  Digest: TSha256Bytes;
begin
  Stream := TFileStream.Create(string(APath), fmOpenRead or fmShareDenyWrite);
  try
    ASize := Stream.Size;
    Digest := Sha256Stream(Stream);
    Result := DigestToHex(Digest);
  finally
    Stream.Free;
  end;
end;

procedure Checkpoint(const AOptions: TPackBuildOptions; const AName: UTF8String);
begin
  if AOptions.FaultInjector <> nil then
    AOptions.FaultInjector.Checkpoint(AName);
end;

function Payload(const APath, ARelative: UTF8String): TPayloadFile;
begin
  Result.Path := ARelative;
  Result.Sha256 := FileDigest(APath, Result.SizeBytes);
end;

function JsonAliases(const ACorpus: TBuildCorpus): UTF8String;
var
  Obj: TJSONObject;
  I: SizeInt;
begin
  Obj := TJSONObject.Create;
  try
    for I := 0 to High(ACorpus.Aliases) do
      Obj.Add(string(ACorpus.Aliases[I].Name), string(ACorpus.Aliases[I].Target));
    Result := CanonicalJsonUtf8(Obj);
  finally
    Obj.Free;
  end;
end;

function FindProfile(const AConfig: TBuildConfig;
  const AID: UTF8String): TBuildEmbeddingProfile;
var
  I: SizeInt;
begin
  for I := 0 to High(AConfig.EmbeddingProfiles) do
    if AConfig.EmbeddingProfiles[I].ID = AID then Exit(AConfig.EmbeddingProfiles[I]);
  raise EOpcCoreError.Create(cekInvalidArgument, 'Corpus embedding profile is missing');
end;

procedure RequireSupportedProfile(const ABuild: TBuildEmbeddingProfile);
var
  Pinned: TEmbeddingProfile;
begin
  Pinned := MiniLmEmbeddingProfile;
  if (ABuild.ID = '') or not EmbeddingProfilesEqual(ABuild.Embedding, Pinned) or
     (ExtractFileName(string(ABuild.ModelFile)) <> 'model_quantized.onnx') or
     (ExtractFileName(string(ABuild.TokenizerFile)) <> 'vocab.txt') or
     (ExpandFileName(ExtractFileDir(string(ABuild.ModelFile))) <>
      ExpandFileName(ExtractFileDir(string(ABuild.TokenizerFile)))) then
    raise EOpcServiceError.Create(secSemanticUnavailable,
      'The configured embedding profile is not supported by this builder');
end;

procedure ValidateBuildEmbeddingProfile(const AConfig: TBuildConfig;
  const ACorpus: TBuildCorpus);
begin
  RequireSupportedProfile(FindProfile(AConfig, ACorpus.EmbeddingProfileID));
end;

function ProfileForBuilder(const ABuild: TBuildEmbeddingProfile): TEmbeddingProfile;
begin
  RequireSupportedProfile(ABuild);
  Result := MiniLmEmbeddingProfile;
  Result.ProfileID := ABuild.ID;
end;

function HeadingText(const AChunk: TChunk): UTF8String;
var
  I: SizeInt;
begin
  Result := '';
  for I := 0 to High(AChunk.HeadingPath) do begin
    if I > 0 then Result := Result + ' / ';
    Result := Result + AChunk.HeadingPath[I];
  end;
end;

function PrefixTokenCount(ATokenizer: TWordPieceTokenizer;
  const AChunk: TChunk; const AProfile: TEmbeddingProfile): QWord;
var
  Heading: UTF8String;
begin
  Heading := HeadingText(AChunk);
  if Heading <> '' then Heading := Heading + AProfile.HeadingBodySeparator;
  Result := ATokenizer.CountTokens(Heading);
end;

function PassagesForChunk(const AChunk: TChunk;
  ATokenizer: TWordPieceTokenizer; const AProfile: TEmbeddingProfile): TPassageArray;
var
  Tokens: TOpcWordPieceResult;
  Prefix: QWord;
begin
  Tokens := ATokenizer.Tokenize(AChunk.Text);
  Prefix := PrefixTokenCount(ATokenizer, AChunk, AProfile);
  Result := CreatePassageWindows(AChunk, Tokens.Spans,
    AProfile.PassageWindowTokens, AProfile.PassageOverlapTokens, Prefix,
    AProfile.MaximumSequenceLength);
end;

procedure CollectPassageReferences(const AChunks: TPublishedChunkArray;
  ATokenizer: TWordPieceTokenizer; const AProfile: TEmbeddingProfile;
  AMaximumReferenceBytes: QWord; out AReferences: TPassageReferenceArray);
var
  I: SizeInt;
  J, Count, Capacity, NextCapacity: SizeInt;
  Passages: TPassageArray;
begin
  AReferences := nil;
  Count := 0;
  Capacity := 0;
  for I := 0 to High(AChunks) do begin
    Passages := PassagesForChunk(AChunks[I], ATokenizer, AProfile);
    for J := 0 to High(Passages) do begin
      if Count = Capacity then begin
        if Capacity = 0 then NextCapacity := 1
        else if Capacity > High(SizeInt) div 2 then NextCapacity := High(SizeInt)
        else NextCapacity := Capacity * 2;
        if (NextCapacity <= Capacity) or
           (QWord(NextCapacity) > AMaximumReferenceBytes div
             SizeOf(TPassageReference)) then
          raise EOpcServiceError.Create(secResourceLimitExceeded,
            'Passage mapping exceeds the builder memory budget');
        Capacity := NextCapacity;
        SetLength(AReferences, Capacity);
      end;
      AReferences[Count].PassageID := Passages[J].PassageID;
      AReferences[Count].ChunkIndex := I;
      AReferences[Count].Ordinal := Passages[J].Ordinal;
      Inc(Count);
    end;
  end;
  SetLength(AReferences, Count);
end;

procedure WriteBatch(const AInputs: TEmbeddingInputArray;
  const APassages: TPassageBatch; const AEmbedder: IEmbedder;
  const AWriter: TCanonicalVectorMatrixWriter;
  const AStore: TSQLiteStoreWriter; var ARow: QWord;
  const AOptions: TPackBuildOptions);
var
  Vectors: TEmbeddingBatch;
  I: SizeInt;
  Passage: TPassage;
begin
  if Length(AInputs) = 0 then Exit;
  Checkpoint(AOptions, 'before-passage-embed');
  Vectors := AEmbedder.EmbedPassages(AInputs, nil);
  if Length(Vectors) <> Length(AInputs) then
    raise EOpcServiceError.Create(secInternalError,
      'Embedder returned a different vector count');
  for I := 0 to High(Vectors) do begin
    AWriter.AppendRow(Vectors[I]);
    if I = 0 then
      Checkpoint(AOptions, 'after-first-vector-row-before-sqlite');
    Passage := APassages[I];
    Passage.VectorRow := TOpcOptionalInt64.Some(Int64(ARow));
    AStore.WritePassage(Passage);
    Inc(ARow);
  end;
end;

constructor TPassageProducer.Create(const AChunks: TPublishedChunkArray;
  const AReferences: TPassageReferenceArray; ATokenizer: TWordPieceTokenizer;
  const AProfile: TEmbeddingProfile; AQueue: TPassageWorkQueue);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FChunks := AChunks;
  FReferences := AReferences;
  FTokenizer := ATokenizer;
  FProfile := AProfile;
  FQueue := AQueue;
end;

procedure TPassageProducer.Produce;
var
  Passages: TPassageArray;
  I, J: SizeInt;
  CachedChunkIndex: QWord;
  Bytes, InputBytes: QWord;
  Heading: UTF8String;
  Item: TPassageWorkItem;
begin
  Bytes := 0;
  CachedChunkIndex := High(QWord);
  Passages := nil;
  Item := Default(TPassageWorkItem);
  for I := 0 to High(FReferences) do begin
    if FReferences[I].ChunkIndex <> CachedChunkIndex then begin
      CachedChunkIndex := FReferences[I].ChunkIndex;
      Passages := PassagesForChunk(FChunks[SizeInt(CachedChunkIndex)],
        FTokenizer, FProfile);
    end;
    J := SizeInt(FReferences[I].Ordinal);
    if (J < 0) or (J >= Length(Passages)) or
       (Passages[J].PassageID <> FReferences[I].PassageID) then
      raise EOpcCoreError.Create(cekInvariantViolation,
        'Passage reference no longer matches its source chunk');
    Heading := HeadingText(FChunks[SizeInt(CachedChunkIndex)]);
    InputBytes := QWord(Length(Heading)) +
      QWord(Length(FProfile.HeadingBodySeparator)) +
      QWord(Length(Passages[J].Text));
    if InputBytes > MAX_BATCH_TEXT_BYTES then
      raise EOpcServiceError.Create(secResourceLimitExceeded,
        'One passage embedding input exceeds the memory budget');
    if (Length(Item.Inputs) > 0) and
       ((QWord(Length(Item.Inputs)) >= FProfile.BatchSize) or
        (Bytes + InputBytes > MAX_BATCH_TEXT_BYTES)) then begin
      if not FQueue.Push(Item) then Exit;
      Item := Default(TPassageWorkItem);
      Bytes := 0;
    end;
    SetLength(Item.Inputs, Length(Item.Inputs) + 1);
    Item.Inputs[High(Item.Inputs)].Heading := Heading;
    Item.Inputs[High(Item.Inputs)].Text := Passages[J].Text;
    SetLength(Item.Passages, Length(Item.Passages) + 1);
    Item.Passages[High(Item.Passages)] := Passages[J];
    Inc(Bytes, InputBytes);
  end;
  if Length(Item.Inputs) > 0 then FQueue.Push(Item);
end;

procedure TPassageProducer.Execute;
begin
  try
    try
      Produce;
      FQueue.Complete;
    except
      on E: EOpcServiceError do FQueue.Fail(E.Code, UTF8String(E.Message));
      on E: Exception do FQueue.Fail(secInternalError, UTF8String(E.Message));
    end;
  except
    { Thread exceptions are carried through the queue. }
  end;
end;

procedure WritePassages(const AChunks: TPublishedChunkArray;
  const AReferences: TPassageReferenceArray;
  ATokenizer: TWordPieceTokenizer; const AProfile: TEmbeddingProfile;
  const AEmbedder: IEmbedder; const AWriter: TCanonicalVectorMatrixWriter;
  const AStore: TSQLiteStoreWriter; var ARow: QWord;
  const AOptions: TPackBuildOptions);
var
  Queue: TPassageWorkQueue;
  Producer: TPassageProducer;
  Item: TPassageWorkItem;
begin
  Queue := TPassageWorkQueue.Create;
  Producer := nil;
  try
    Producer := TPassageProducer.Create(AChunks, AReferences, ATokenizer,
      AProfile, Queue);
    Producer.Start;
    try
      while Queue.Pop(Item) do
        WriteBatch(Item.Inputs, Item.Passages, AEmbedder, AWriter, AStore,
          ARow, AOptions);
      Queue.RaiseProducerError;
    except
      Queue.Abort;
      Producer.WaitFor;
      raise;
    end;
    Producer.WaitFor;
    Queue.RaiseProducerError;
  finally
    FreeAndNil(Producer);
    Queue.Free;
  end;
end;

function CountSearchable(const ADocuments: TPublishedDocumentArray): QWord;
var I: SizeInt;
begin
  Result := 0;
  for I := 0 to High(ADocuments) do if ADocuments[I].Searchable then Inc(Result);
end;

function EstimateDiscoveredBytes(const ASources: TDiscoveredSourceArray): QWord;
var
  I: SizeInt;
begin
  Result := 0;
  for I := 0 to High(ASources) do
    Inc(Result, QWord(Length(ASources[I].RawBytes)) +
      QWord(Length(ASources[I].NormalizedText)) + 512);
end;

function EstimatePublicationBytes(const APublication: TPublicationResult): QWord;
var
  I, J: SizeInt;
begin
  Result := 0;
  for I := 0 to High(APublication.Documents) do begin
    { Count document text plus a matching bound for retained parsed metadata. }
    Inc(Result, QWord(Length(APublication.Documents[I].Text)) * 2 + 4096);
    for J := 0 to High(APublication.Documents[I].References) do
      Inc(Result, QWord(Length(APublication.Documents[I].References[J].Name)) +
        QWord(Length(APublication.Documents[I].References[J].OriginalTarget)) + 1024);
  end;
  for I := 0 to High(APublication.Chunks) do
    Inc(Result, QWord(Length(APublication.Chunks[I].Text)) + 1024);
end;

function ReadVectorPassageIDs(const ALibrary: ISQLiteLibrary;
  const ADatabasePath: UTF8String): TPassageIDArray;
var
  DB: ISQLiteDatabase;
  Stmt: ISQLiteStatement;
  Count: SizeInt;
begin
  DB := OpenSQLiteDatabase(ALibrary, ADatabasePath, SQLITE_OPEN_READONLY);
  try
    Stmt := DB.Prepare('SELECT passage_id FROM passages WHERE vector_row IS NOT NULL ORDER BY vector_row');
    Result := nil;
    while Stmt.Step = SQLITE_ROW do begin
      Count := Length(Result);
      SetLength(Result, Count + 1);
      Result[Count] := TOpcPassageID(Stmt.ColumnInt64(0));
    end;
  finally
    DB.Close;
  end;
end;

procedure CheckAnnMemoryBudget(ARows, ADimensions,
  AConnectivity: QWord);
var
  PerRow, Bytes: QWord;
begin
  PerRow := CheckedMultiplyUInt64(ADimensions, 8,
    'ANN vector working bytes');
  PerRow := CheckedAddUInt64(PerRow,
    CheckedMultiplyUInt64(AConnectivity, 16, 'ANN graph edge bytes'),
    'ANN row working bytes');
  PerRow := CheckedAddUInt64(PerRow, 256, 'ANN row metadata bytes');
  Bytes := CheckedMultiplyUInt64(ARows, PerRow, 'ANN working set bytes');
  if Bytes > MAX_ANN_BUILD_BYTES then
    raise EOpcServiceError.Create(secResourceLimitExceeded,
      'ANN index estimate exceeds the builder memory limit');
end;

procedure WriteSourcesAndChunks(const APublication: TPublicationResult;
  const AStore: TSQLiteStoreWriter);
var
  I, J: SizeInt;
begin
  for I := 0 to High(APublication.Documents) do
    AStore.WriteSource(APublication.Documents[I]);
  for I := 0 to High(APublication.Chunks) do
    AStore.WriteChunk(APublication.Chunks[I]);
  for I := 0 to High(APublication.Documents) do
    for J := 0 to High(APublication.Documents[I].References) do
      AStore.WriteReference(APublication.Documents[I].References[J], J);
end;

procedure ReportDiagnostics(const ADiagnostics: TDiscoveryDiagnosticArray;
  const APubDiagnostics: TPublicationDiagnosticArray);
var
  I: SizeInt;
begin
  for I := 0 to High(ADiagnostics) do
    WriteLn(ErrOutput, ADiagnostics[I].Code, ': ', ADiagnostics[I].Name,
      ': ', ADiagnostics[I].MessageText);
  for I := 0 to High(APubDiagnostics) do
    WriteLn(ErrOutput, APubDiagnostics[I].Code, ': ', APubDiagnostics[I].Name,
      ': ', APubDiagnostics[I].MessageText);
end;

function BuildManifest(const ACorpus: TBuildCorpus;
  const AConfig: TBuildConfig; const AProfile: TEmbeddingProfile;
  ASearchableCount: QWord; const ARootDocument: TOpcOptionalString;
  const ACounts: TSQLiteStoreCounts; const AFiles: TPayloadFileArray): TBundleManifestData;
begin
  Result := Default(TBundleManifestData);
  Result.SchemaVersion := BUNDLE_SCHEMA_VERSION;
  Result.IndexName := ACorpus.Name;
  Result.Description := ACorpus.Description;
  Result.CorpusRevision := ACorpus.Revision;
  Result.BuilderVersion := BUILDER_VERSION;
  Result.MinimumReaderVersion := '1.0.0';
  Result.Files := AFiles;
  Result.Counts.PackagedDocuments := ACounts.Sources;
  Result.Counts.SearchableDocuments := ASearchableCount;
  Result.Counts.Chunks := ACounts.Chunks;
  Result.Counts.Vectors := ACounts.Vectors;
  Result.VectorLayout.Path := 'vectors.f32';
  Result.VectorLayout.DataType := 'float32-le';
  Result.VectorLayout.FormatVersion := 1;
  Result.VectorLayout.Rows := ACounts.Vectors;
  Result.VectorLayout.Dimensions := AProfile.Dimensions;
  Result.VectorLayout.RowMap := 'sqlite:passages.vector_row';
  Result.VectorLayout.Normalized := True;
  Result.Embedding := AProfile;
  Result.Text.Tokenizer := 'unicode61';
  Result.Text.FtsSchemaVersion := 1;
  Result.Text.ChunkingPolicy := 'md-1';
  Result.Text.RrfConstant := AConfig.SearchDefaults.RrfConstant;
  Result.Text.CandidateFactor := AConfig.SearchDefaults.CandidateFactor;
  Result.Text.MinimumCandidateCount := AConfig.SearchDefaults.MinimumCandidates;
  Result.Text.MaximumCandidateCount := AConfig.SearchDefaults.MaximumCandidates;
  Result.SearchProfile := ACorpus.SearchProfile;
  Result.HasAnnProfile := ACorpus.SearchProfile = spHnsw;
  Result.Ann := ACorpus.Ann;
  Result.CitationPolicy := 'repository_relative';
  Result.ProvenancePath := 'provenance.json';
  Result.ProvenanceSchemaVersion := PROVENANCE_SCHEMA_VERSION;
  Result.ProvenanceSourceCount := ACounts.Sources;
  Result.SourceIdentityPolicy := SOURCE_IDENTITY_POLICY;
  Result.RootDocument := ARootDocument;
  Result.RootSelectionPolicy := ROOT_SELECTION_POLICY;
end;

function BuildProvenance(const ADocuments: TPublishedDocumentArray): TBundleProvenanceData;
var
  I: SizeInt;
  Source: TBundleProvenanceSource;
begin
  Result.SchemaVersion := PROVENANCE_SCHEMA_VERSION;
  Result.IdentityPolicy := SOURCE_IDENTITY_POLICY;
  SetLength(Result.Sources, Length(ADocuments));
  for I := 0 to High(ADocuments) do begin
    Source.Name := ADocuments[I].Name;
    Source.SourceID := ADocuments[I].SourceID;
    Source.SourceSha256 := ADocuments[I].ContentSha256;
    Source.Revision := ADocuments[I].Revision;
    Source.MediaType := ADocuments[I].MediaType;
    Source.ByteLength := ADocuments[I].ByteCount;
    Source.CanonicalUri := ADocuments[I].CanonicalUri;
    Source.License := TOpcOptionalString.None;
    Result.Sources[I] := Source;
  end;
end;

procedure WriteTextFileExclusive(const APath, AText: UTF8String);
var
  Data: TBytes;
  FD: cint;
  Offset, Written: SizeInt;
begin
  Data := Utf8Bytes(AText);
  FD := fpOpen(PChar(string(APath)), O_CREAT or O_EXCL or O_WRONLY,
    S_IRUSR or S_IWUSR);
  if FD < 0 then
    raise EOpcCoreError.Create(cekInvalidArgument, 'Cannot reserve a bundle metadata file');
  try
    Offset := 0;
    while Offset < Length(Data) do begin
      Written := fpWrite(FD, Data[Offset], Length(Data) - Offset);
      if (Written < 0) and (fpgeterrno = ESysEINTR) then Continue;
      if Written <= 0 then
        raise EOpcCoreError.Create(cekInvalidArgument, 'Cannot write a bundle metadata file');
      Inc(Offset, Written);
    end;
    if PosixFsync(FD) <> 0 then
      raise EOpcCoreError.Create(cekInvalidArgument, 'Cannot sync a bundle metadata file');
    if fpClose(FD) <> 0 then begin
      FD := -1;
      raise EOpcCoreError.Create(cekInvalidArgument,
        'Cannot close a bundle metadata file');
    end;
    FD := -1;
  finally
    if FD >= 0 then fpClose(FD);
  end;
end;

procedure SyncDirectory(const APath: UTF8String);
var
  FD: cint;
begin
  FD := fpOpen(PChar(string(APath)), O_RDONLY);
  if FD < 0 then raise EOpcCoreError.Create(cekInvalidArgument,
    'Cannot open a bundle directory for synchronization');
  try
    if PosixFsync(FD) <> 0 then
      raise EOpcCoreError.Create(cekInvalidArgument,
        'Cannot synchronize a bundle directory');
  finally
    fpClose(FD);
  end;
end;

procedure SyncFile(const APath: UTF8String);
var
  FD: cint;
begin
  FD := fpOpen(PChar(string(APath)), O_RDONLY);
  if FD < 0 then raise EOpcCoreError.Create(cekInvalidArgument,
    'Cannot open a bundle payload for synchronization');
  try
    if PosixFsync(FD) <> 0 then
      raise EOpcCoreError.Create(cekInvalidArgument,
        'Cannot synchronize a bundle payload');
  finally
    fpClose(FD);
  end;
end;

procedure RemoveOwnedTree(const APath: UTF8String; ADevice, AInode: QWord);
var
  SR: TSearchRec;
  Child: UTF8String;
  Info: Stat;
begin
  if (fpLStat(PChar(string(APath)), Info) <> 0) or
     FPS_ISLNK(Info.st_mode) or not FPS_ISDIR(Info.st_mode) or
     (Info.st_dev <> ADevice) or (Info.st_ino <> AInode) then Exit;
  if FindFirst(string(IncludeTrailingPathDelimiter(APath) + '*'), faAnyFile, SR) = 0 then
  try
    repeat
      if (SR.Name = '.') or (SR.Name = '..') then Continue;
      Child := IncludeTrailingPathDelimiter(APath) + UTF8String(SR.Name);
      if (fpLStat(PChar(string(Child)), Info) = 0) and
         FPS_ISDIR(Info.st_mode) and not FPS_ISLNK(Info.st_mode) then
        RemoveOwnedTree(Child, Info.st_dev, Info.st_ino)
      else DeleteFile(string(Child));
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
  if (fpLStat(PChar(string(APath)), Info) = 0) and
     not FPS_ISLNK(Info.st_mode) and FPS_ISDIR(Info.st_mode) and
     (Info.st_dev = ADevice) and (Info.st_ino = AInode) then
    RemoveDir(string(APath));
end;

function NewStagePath(const AOutput: UTF8String; out ADevice,
  AInode: QWord): UTF8String;
var
  I: SizeInt;
  Candidate: UTF8String;
  Info: Stat;
begin
  for I := 0 to 99 do begin
    Candidate := AOutput + '.stage-' + IntToStr(fpGetPid) + '-' + IntToStr(I);
    if fpMkdir(PChar(string(Candidate)), &700) = 0 then begin
      if fpLStat(PChar(string(Candidate)), Info) = 0 then begin
        ADevice := Info.st_dev;
        AInode := Info.st_ino;
        Exit(Candidate);
      end;
      fpRmdir(PChar(string(Candidate)));
      raise EOpcCoreError.Create(cekInvalidArgument,
        'Cannot inspect the owned staging directory');
    end;
  end;
  raise EOpcServiceError.Create(secResourceLimitExceeded,
    'Cannot create an exclusive staging directory');
end;

function UsearchLibraryPath: UTF8String;
begin
  Result := UTF8String(GetEnvironmentVariable('OPC_USEARCH_LIBRARY_PATH'));
  if Result <> '' then Exit;
  {$IFDEF DARWIN}
  Result := 'out/usearch-build/libusearch.dylib';
  {$ELSE}
  Result := 'out/usearch-build/libusearch.so';
  {$ENDIF}
end;

procedure BuildCorpusBundle(const AConfig: TBuildConfig;
  const ACorpus: TBuildCorpus; const AOptions: TPackBuildOptions;
  const ASQLiteLibrary: ISQLiteLibrary);
var
  ProfileBuild: TBuildEmbeddingProfile;
  ProfileValue: TEmbeddingProfile;
  Sources, RootSources: TDiscoveredSourceArray;
  Diagnostics: TDiscoveryDiagnosticArray;
  Publication: TPublicationResult;
  Assets: TOpcEmbeddingAssets;
  Embedder: IEmbedder;
  Tokenizer: TWordPieceTokenizer;
  Store: TSQLiteStoreWriter;
  Matrix: TCanonicalVectorMatrixWriter;
  Usearch: IUsearchAPI;
  MatrixReader: IVectorMatrix;
  Provenance: TBundleProvenanceData;
  Manifest: TBundleManifestData;
  Counts: TSQLiteStoreCounts;
  PayloadFiles: TPayloadFileArray;
  Stage, Output, ModelDirectory, RuntimePath, ManifestPath: UTF8String;
  Row: QWord;
  RetainedBytes: QWord;
  PassageIDs: TPassageIDArray;
  PassageReferences: TPassageReferenceArray;
  PublicationBytes, ReferenceBudget: QWord;
  StageDevice, StageInode: QWord;
  SearchableCount: QWord;
  RootDocument: TOpcOptionalString;
  Published: Boolean;
begin
  Output := AOptions.OutputDirectory;
  if Output = '' then Output := ACorpus.OutputDirectory;
  Output := UTF8String(ExpandFileName(string(Output)));
  ProfileBuild := FindProfile(AConfig, ACorpus.EmbeddingProfileID);
  RequireSupportedProfile(ProfileBuild);
  ProfileValue := ProfileForBuilder(ProfileBuild);
  if ASQLiteLibrary = nil then
    raise EOpcServiceError.Create(secSemanticUnavailable, 'SQLite library is required');
  if not DirectoryExists(ExtractFileDir(string(Output))) then
    raise EOpcCoreError.Create(cekInvalidArgument, 'Output parent directory does not exist');
  if FileExists(string(Output)) or DirectoryExists(string(Output)) then
    raise EOpcCoreError.Create(cekInvalidArgument, 'Output directory already exists');

  Sources := DiscoverSources(ACorpus.Discovery, Diagnostics,
    MAX_BUILD_TEXT_BYTES);
  RetainedBytes := EstimateDiscoveredBytes(Sources);
  if RetainedBytes > MAX_BUILD_TEXT_BYTES then
    raise EOpcServiceError.Create(secResourceLimitExceeded,
      'Discovered sources exceed the builder memory budget');
  RootSources := DiscoverRootSources(ACorpus.Discovery,
    MAX_BUILD_TEXT_BYTES - RetainedBytes);
  Inc(RetainedBytes, EstimateDiscoveredBytes(RootSources));
  if RetainedBytes > MAX_BUILD_TEXT_BYTES then
    raise EOpcServiceError.Create(secResourceLimitExceeded,
      'Root sources exceed the builder memory budget');
  Publication := BuildPublication(Sources, RootSources, ACorpus, AConfig,
    MAX_BUILD_TEXT_BYTES - RetainedBytes);
  PublicationBytes := EstimatePublicationBytes(Publication);
  if RetainedBytes > MAX_BUILD_TEXT_BYTES - MAX_PASSAGE_WORKER_RESERVE then
    raise EOpcServiceError.Create(secResourceLimitExceeded,
      'Source and publication records exceed the builder memory budget');
  if PublicationBytes > MAX_BUILD_TEXT_BYTES - RetainedBytes -
     MAX_PASSAGE_WORKER_RESERVE then
    raise EOpcServiceError.Create(secResourceLimitExceeded,
      'Source and publication records exceed the builder memory budget');
  ReportDiagnostics(Diagnostics, Publication.Diagnostics);
  SearchableCount := CountSearchable(Publication.Documents);
  RootDocument := Publication.RootName;
  Sources := nil;
  RootSources := nil;
  Diagnostics := nil;

  Stage := NewStagePath(Output, StageDevice, StageInode);
  Published := False;
  Store := nil;
  PayloadFiles := nil;
  Matrix := nil;
  Tokenizer := nil;
  Assets := nil;
  try
    Checkpoint(AOptions, 'stage-created');
    Store := TSQLiteStoreWriter.Create(ASQLiteLibrary,
      IncludeTrailingPathDelimiter(Stage) + 'documents.sqlite');
    Checkpoint(AOptions, 'database-created');
    Store.SetMetadata('document_aliases', JsonAliases(ACorpus));
    WriteSourcesAndChunks(Publication, Store);
    Provenance := BuildProvenance(Publication.Documents);
    WriteTextFileExclusive(IncludeTrailingPathDelimiter(Stage) + 'provenance.json',
      SerializeBundleProvenance(Provenance));
    Provenance := Default(TBundleProvenanceData);
    Checkpoint(AOptions, 'after-catalog-write');

    Tokenizer := TWordPieceTokenizer.Create(ProfileBuild.TokenizerFile,
      ProfileValue.TokenizerSha256, ProfileValue.DoBasicTokenize,
      ProfileValue.CleanText, ProfileValue.DoLowerCase, ProfileValue.StripAccents,
      ProfileValue.SplitOnPunctuation, ProfileValue.TokenizeChineseChars);
    ModelDirectory := ExtractFileDir(ProfileBuild.ModelFile);
    RuntimePath := UTF8String(GetEnvironmentVariable('OPC_ONNXRUNTIME_LIBRARY_PATH'));
    ManifestPath := UTF8String(GetEnvironmentVariable(
      'OPC_MODEL_ASSETS_MANIFEST_PATH'));
    if ManifestPath = '' then
      ManifestPath := 'build/dependencies/model-assets.json';
    Assets := TOpcEmbeddingAssets.Create(ModelDirectory,
      ManifestPath, RuntimePath);
    Checkpoint(AOptions, 'before-native-embedder');
    Embedder := TOpcOnnxEmbedder.Create(Assets, ProfileValue);
    Assets := nil;
    ReferenceBudget := MAX_BUILD_TEXT_BYTES - RetainedBytes - PublicationBytes -
      MAX_PASSAGE_WORKER_RESERVE;
    CollectPassageReferences(Publication.Chunks, Tokenizer, ProfileValue,
      ReferenceBudget, PassageReferences);
    Counts.Vectors := Length(PassageReferences);
    Matrix := TCanonicalVectorMatrixWriter.Create(
      IncludeTrailingPathDelimiter(Stage) + 'vectors.f32',
      ProfileValue.Dimensions, Counts.Vectors);
    Checkpoint(AOptions, 'matrix-created');
    Row := 0;
    WritePassages(Publication.Chunks, PassageReferences, Tokenizer, ProfileValue,
      Embedder, Matrix, Store, Row, AOptions);
    PassageReferences := nil;
    Checkpoint(AOptions, 'before-matrix-finalize');
    Matrix.FinalizeMatrix;
    FreeAndNil(Matrix);
    Counts := Store.Counts;
    Store.FinalizeStore;
    FreeAndNil(Store);
    SyncFile(IncludeTrailingPathDelimiter(Stage) + 'documents.sqlite');
    Tokenizer.Free;
    Tokenizer := nil;
    Embedder := nil;
    Publication := Default(TPublicationResult);

    if ACorpus.SearchProfile = spHnsw then begin
      CheckAnnMemoryBudget(Counts.Vectors, ProfileValue.Dimensions,
        ACorpus.Ann.Connectivity);
      Usearch := LoadUsearchLibrary(UsearchLibraryPath);
      { Matrix row identifiers are read from the completed SQLite mapping. }
      PassageIDs := ReadVectorPassageIDs(ASQLiteLibrary,
        IncludeTrailingPathDelimiter(Stage) + 'documents.sqlite');
      MatrixReader := OpenVectorMatrix(IncludeTrailingPathDelimiter(Stage) + 'vectors.f32',
        ProfileValue.Dimensions, PassageIDs);
      BuildUsearchIndex(Usearch, MatrixReader,
        IncludeTrailingPathDelimiter(Stage) + 'vectors.usearch', ACorpus.Ann, nil);
      MatrixReader := nil;
      SyncFile(IncludeTrailingPathDelimiter(Stage) + 'vectors.usearch');
    end;

    SetLength(PayloadFiles, 3);
    PayloadFiles[0] := Payload(IncludeTrailingPathDelimiter(Stage) + 'documents.sqlite', 'documents.sqlite');
    PayloadFiles[1] := Payload(IncludeTrailingPathDelimiter(Stage) + 'vectors.f32', 'vectors.f32');
    PayloadFiles[2] := Payload(IncludeTrailingPathDelimiter(Stage) + 'provenance.json', 'provenance.json');
    if ACorpus.SearchProfile = spHnsw then begin
      SetLength(PayloadFiles, 4);
      PayloadFiles[3] := Payload(IncludeTrailingPathDelimiter(Stage) + 'vectors.usearch', 'vectors.usearch');
    end;
    Manifest := BuildManifest(ACorpus, AConfig, ProfileValue, SearchableCount,
      RootDocument, Counts, PayloadFiles);
    Manifest.BundleDigest := ComputeBundleManifestDigest(Manifest);
    WriteTextFileExclusive(IncludeTrailingPathDelimiter(Stage) + 'manifest.json',
      SerializeBundleManifest(Manifest));
    Checkpoint(AOptions, 'manifest-written');
    VerifyBundle(Stage, TOpcOptionalString.None, ASQLiteLibrary, Usearch);
    Checkpoint(AOptions, 'before-publish');
    SyncDirectory(Stage);
    if PosixRenameNoReplace(OPC_AT_FDCWD, PChar(string(Stage)),
        OPC_AT_FDCWD, PChar(string(Output)), OPC_RENAME_EXCL) <> 0 then
      raise EOpcCoreError.Create(cekInvalidArgument,
        'Cannot publish bundle because the output path is occupied or unavailable');
    Published := True;
    SyncDirectory(UTF8String(ExtractFileDir(string(Output))));
  finally
    Embedder := nil;
    Usearch := nil;
    MatrixReader := nil;
    FreeAndNil(Tokenizer);
    FreeAndNil(Assets);
    FreeAndNil(Matrix);
    FreeAndNil(Store);
    if not Published then RemoveOwnedTree(Stage, StageDevice, StageInode);
  end;
end;

end.
