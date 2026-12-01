{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: bundle_verification_tests
notes:
  - this tests digest pinning and rejection before bundle readiness
---
}
unit Bundle.Verify.Test;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}
{$codepage utf8}

interface

uses fpcunit, testregistry;

type
  TBundleVerifyTests = class(TTestCase)
  published
    procedure TestExpectedDigestIsAnExternalPin;
    procedure TestMissingPayloadDoesNotBecomeReady;
    procedure TestSyntheticBundleOpensReadOnly;
    procedure TestPassageScopeStaysOnVerifiedDatabaseHandle;
    procedure TestTamperedManifestRejected;
    procedure TestTruncatedVectorPayloadRejected;
    procedure TestDanglingReferenceRejected;
    procedure TestVectorRowOverflowRejected;
    procedure TestRootSelectionMustExist;
    procedure TestExistingNonDefaultCannotBeRoot;
    procedure TestRootSelectionPrecedence;
    procedure TestFtsContentAndIdentityMustMatchPassages;
    procedure TestDirectoryDefaultCannotBeAnAlias;
    procedure TestDanglingSidecarSymlinkRejected;
    procedure TestSqlSchemaVersionRejected;
    procedure TestFtsIndexVersionRejected;
    procedure TestAnnPassageKeyMismatchRejected;
    procedure TestSymlinkedRootAncestorRejected;
    procedure TestModelAssetsCannotBeBundlePayloads;
    procedure TestRuntimeLinkResolutionMatchesBuildSemantics;
    procedure TestAnnConstructionProfileMismatchRejected;
    procedure TestValidAnnBundleOpens;
  end;

implementation

uses
  Classes, SysUtils, Core.TestDoubles, Store.TestDoubles,
  BaseUnix, Opc.Core.Errors, Opc.Core.Hash, Opc.Core.Interfaces, Opc.Core.Types, Opc.Bundle.Manifest,
  Opc.Bundle.Provenance, Opc.Bundle.Reader, Opc.Bundle.Verify,
  Opc.Store.SQLite.API, Opc.Store.SQLite.Writer, Opc.Vector.Matrix,
  Opc.Vector.Usearch, Opc.Vector.Usearch.API;

function c_realpath(APath, AResolved: PChar): PChar; cdecl; external 'c' name 'realpath';

function ReadFileUtf8(const APath: string): UTF8String;
var
  Stream: TFileStream;
begin
  Stream := TFileStream.Create(APath, fmOpenRead or fmShareDenyWrite);
  try
    SetLength(Result, Stream.Size);
    if Length(Result) > 0 then Stream.ReadBuffer(Result[1], Length(Result));
  finally
    Stream.Free;
  end;
end;

function FixtureManifest: UTF8String;
begin
  Result := ReadFileUtf8('test/fixtures/contracts/config/manifest-v1.json');
end;

function PhysicalPath(const APath: string): string;
var
  Buffer: array[0..4095] of Char;
begin
  if c_realpath(PChar(APath), @Buffer[0]) = nil then
    raise EInOutError.Create('Cannot resolve temporary bundle directory');
  Result := StrPas(@Buffer[0]);
end;

function HashPath(const APath: string): UTF8String;
var
  Stream: TFileStream;
begin
  Stream := TFileStream.Create(APath, fmOpenRead or fmShareDenyWrite);
  try
    Result := DigestToHex(Sha256Stream(Stream));
  finally
    Stream.Free;
  end;
end;

function FileSize(const APath: string): QWord;
var
  Info: TSearchRec;
begin
  if FindFirst(APath, faAnyFile, Info) <> 0 then raise EInOutError.Create('File is missing');
  try Result := QWord(Info.Size); finally FindClose(Info) end;
end;

function CountDirectoryEntries(const APath: string): Integer;
var
  Search: TSearchRec;
begin
  Result := 0;
  if FindFirst(IncludeTrailingPathDelimiter(APath) + '*', faAnyFile, Search) <> 0 then Exit;
  try
    repeat
      if (Search.Name <> '.') and (Search.Name <> '..') then Inc(Result);
    until FindNext(Search) <> 0;
  finally
    FindClose(Search);
  end;
end;

function TestUsearchLibrary: IUsearchAPI; forward;

function PlainDocument(const AName, AText: UTF8String): TDocument;
var
  Bytes: TBytes;
  I: SizeInt;
begin
  Result := Default(TDocument);
  Result.Name := AName;
  Result.Text := AText;
  SetLength(Bytes, Length(AText));
  for I := 1 to Length(AText) do Bytes[I - 1] := Byte(Ord(AText[I]));
  Result.SourceID := ComputeSourceID(AName, Bytes);
  Result.ContentSha256 := DigestToHex(Sha256Bytes(Bytes));
  Result.Revision := 'fixture-target-rev';
  Result.CanonicalUri := TOpcOptionalString.None;
  Result.MediaType := 'text/plain; charset=utf-8';
  Result.ByteCount := Length(Bytes);
  Result.Searchable := False;
  Result.FrontMatterStatus := fmsAbsent;
  Result.FrontMatterDiagnostic := TOpcOptionalString.None;
end;

procedure WriteUtf8(const APath: string; const AText: UTF8String);
var
  Stream: TFileStream;
begin
  Stream := TFileStream.Create(APath, fmCreate);
  try
    if Length(AText) > 0 then Stream.WriteBuffer(AText[1], Length(AText));
  finally
    Stream.Free;
  end;
end;

procedure RefreshManifest(const ADirectory: string; var AManifest: TBundleManifestData);
var
  I: SizeInt;
  Path: string;
  Text: UTF8String;
begin
  for I := 0 to High(AManifest.Files) do begin
    Path := IncludeTrailingPathDelimiter(ADirectory) + string(AManifest.Files[I].Path);
    AManifest.Files[I].SizeBytes := FileSize(Path);
    AManifest.Files[I].Sha256 := HashPath(Path);
  end;
  AManifest.BundleDigest := ComputeBundleManifestDigest(AManifest);
  Text := SerializeBundleManifest(AManifest);
  WriteUtf8(IncludeTrailingPathDelimiter(ADirectory) + 'manifest.json', Text);
end;

procedure ExecuteDatabaseSql(const ASQLiteLibrary: ISQLiteLibrary;
  const APath: string; const ASql: UTF8String);
var
  DB: ISQLiteDatabase;
begin
  DB := OpenSQLiteDatabase(ASQLiteLibrary, UTF8String(APath),
    SQLITE_OPEN_READWRITE or SQLITE_OPEN_FULLMUTEX);
  try
    DB.Execute(ASql);
  finally
    DB.Close;
  end;
end;

procedure BuildSyntheticBundle(const ADirectory: string;
  const ASQLiteLibrary: ISQLiteLibrary; out AManifest: TBundleManifestData;
  AHnsw: Boolean = False; AIncludeLinkTargets: Boolean = False;
  AWrongAnnProfile: Boolean = False; AIncludeRoots: Boolean = False;
  AWrongAnnKeys: Boolean = False;
  const AAlternateSearchableName: UTF8String = '');
var
  Doc: TDocument;
  Documents: array of TDocument;
  Chunks: TTestChunkArray;
  Passage: TPassage;
  Writer: TSQLiteStoreWriter;
  MatrixIDs: TPassageIDArray;
  Vectors: TEmbeddingBatch;
  Provenance: TBundleProvenanceData;
  VectorPath, DatabasePath, ProvenancePath: string;
  Text: UTF8String;
  UsearchAPI: IUsearchAPI;
  WrongIDs: TPassageIDArray;
  BodyBytes: TBytes;
  WrongMatrix: IVectorMatrix;
  WrongMatrixPath, AnnPath: string;
  BuildAnn: TAnnProfile;
  FileCount, I: SizeInt;
begin
  Doc := SampleDocument;
  if AAlternateSearchableName <> '' then begin
    Doc.Name := AAlternateSearchableName;
    SetLength(BodyBytes, Length(Doc.Text));
    for I := 1 to Length(Doc.Text) do
      BodyBytes[I - 1] := Byte(Ord(Doc.Text[I]));
    Doc.SourceID := ComputeSourceID(Doc.Name, BodyBytes);
  end;
  if AIncludeLinkTargets then begin
    SetLength(Documents, 5);
    Documents[0] := Doc;
    Documents[1] := PlainDocument('guide/x .md', 'space target');
    Documents[2] := PlainDocument('guide/x%20.md', 'literal percent target');
    Documents[3] := PlainDocument('literal%dir/source.md', 'percent directory source');
    Documents[4] := PlainDocument('literal%dir/target.md', 'percent directory target');
  end else begin
    SetLength(Documents, 1);
    Documents[0] := Doc;
  end;
  if AIncludeRoots then begin
    I := Length(Documents);
    SetLength(Documents, I + 2);
    Documents[I] := PlainDocument('README.md', 'root readme');
    Documents[I + 1] := PlainDocument('llm.txt', 'root llm');
  end;
  Chunks := SampleChunks(Doc);
  Passage := Default(TPassage);
  Passage.ChunkID := Chunks[0].ChunkID;
  Passage.Ordinal := 0;
  Passage.LineStart := Chunks[0].LineStart;
  Passage.LineEnd := Chunks[0].LineEnd;
  Passage.Text := 'Tea.';
  Passage.PassageID := ComputePassageID(Passage.ChunkID, 0, Passage.Text);
  Passage.VectorRow := TOpcOptionalInt64.Some(0);
  DatabasePath := IncludeTrailingPathDelimiter(ADirectory) + 'documents.sqlite';
  Writer := TSQLiteStoreWriter.Create(ASQLiteLibrary, UTF8String(DatabasePath));
  try
    Writer.SetMetadata('document_aliases', '{}');
    for I := 0 to High(Documents) do Writer.WriteSource(Documents[I]);
    Writer.WriteChunk(Chunks[0]);
    Writer.WritePassage(Passage);
    Writer.FinalizeStore;
  finally
    Writer.Free;
  end;
  SetLength(MatrixIDs, 1);
  MatrixIDs[0] := Passage.PassageID;
  SetLength(Vectors, 1);
  SetLength(Vectors[0], 1);
  Vectors[0][0] := 1;
  VectorPath := IncludeTrailingPathDelimiter(ADirectory) + 'vectors.f32';
  WriteCanonicalVectorMatrix(UTF8String(VectorPath), 1, MatrixIDs, Vectors);
  if AHnsw then begin
    UsearchAPI := TestUsearchLibrary;
    SetLength(WrongIDs, 1);
    WrongIDs[0] := Passage.PassageID;
    if AWrongAnnKeys then WrongIDs[0] := Passage.PassageID xor 1;
    WrongMatrixPath := IncludeTrailingPathDelimiter(ADirectory) + 'wrong-matrix.f32';
    WriteCanonicalVectorMatrix(UTF8String(WrongMatrixPath), 1, WrongIDs, Vectors);
    WrongMatrix := OpenVectorMatrix(UTF8String(WrongMatrixPath), 1, WrongIDs);
    AnnPath := IncludeTrailingPathDelimiter(ADirectory) + 'vectors.usearch';
    AManifest := ParseBundleManifest(ReadFileUtf8('test/fixtures/contracts/config/manifest-hnsw-v1.json'));
    BuildAnn := AManifest.Ann;
    if AWrongAnnProfile then Inc(BuildAnn.Connectivity);
    BuildUsearchIndex(UsearchAPI, WrongMatrix, UTF8String(AnnPath), BuildAnn);
    WrongMatrix := nil;
    DeleteFile(WrongMatrixPath);
  end;
  Provenance.SchemaVersion := 'opc.provenance/1';
  Provenance.IdentityPolicy := 'opc.source/1';
  SetLength(Provenance.Sources, Length(Documents));
  for I := 0 to High(Documents) do begin
    Provenance.Sources[I].Name := Documents[I].Name;
    Provenance.Sources[I].SourceID := Documents[I].SourceID;
    Provenance.Sources[I].SourceSha256 := Documents[I].ContentSha256;
    Provenance.Sources[I].Revision := Documents[I].Revision;
    Provenance.Sources[I].MediaType := Documents[I].MediaType;
    Provenance.Sources[I].ByteLength := Documents[I].ByteCount;
    Provenance.Sources[I].CanonicalUri := Documents[I].CanonicalUri;
    Provenance.Sources[I].License := TOpcOptionalString.None;
  end;
  ProvenancePath := IncludeTrailingPathDelimiter(ADirectory) + 'provenance.json';
  Text := SerializeBundleProvenance(Provenance);
  with TFileStream.Create(ProvenancePath, fmCreate) do
  try
    if Length(Text) > 0 then WriteBuffer(Text[1], Length(Text));
  finally
    Free;
  end;
  if not AHnsw then AManifest := ParseBundleManifest(FixtureManifest);
  AManifest.Counts.PackagedDocuments := Length(Documents);
  AManifest.Counts.SearchableDocuments := 1;
  AManifest.Counts.Chunks := 1;
  AManifest.Counts.Vectors := 1;
  AManifest.RootDocument := TOpcOptionalString.None;
  if AIncludeRoots then AManifest.RootDocument := TOpcOptionalString.Some('README.md');
  AManifest.ProvenanceSourceCount := Length(Documents);
  AManifest.VectorLayout.Rows := 1;
  AManifest.VectorLayout.Dimensions := 1;
  if AHnsw then FileCount := 4 else FileCount := 3;
  SetLength(AManifest.Files, FileCount);
  AManifest.Files[0].Path := 'documents.sqlite';
  AManifest.Files[1].Path := 'vectors.f32';
  AManifest.Files[2].Path := 'provenance.json';
  if AHnsw then AManifest.Files[3].Path := 'vectors.usearch';
  AManifest.Files[0].SizeBytes := FileSize(DatabasePath);
  AManifest.Files[0].Sha256 := HashPath(DatabasePath);
  AManifest.Files[1].SizeBytes := FileSize(VectorPath);
  AManifest.Files[1].Sha256 := HashPath(VectorPath);
  AManifest.Files[2].SizeBytes := FileSize(ProvenancePath);
  AManifest.Files[2].Sha256 := HashPath(ProvenancePath);
  if AHnsw then begin
    AManifest.Files[3].SizeBytes := FileSize(AnnPath);
    AManifest.Files[3].Sha256 := HashPath(AnnPath);
  end;
  AManifest.BundleDigest := ComputeBundleManifestDigest(AManifest);
  Text := SerializeBundleManifest(AManifest);
  with TFileStream.Create(IncludeTrailingPathDelimiter(ADirectory) + 'manifest.json', fmCreate) do
  try
    if Length(Text) > 0 then WriteBuffer(Text[1], Length(Text));
  finally
    Free;
  end;
end;

function TestUsearchLibrary: IUsearchAPI;
var
  Path: UTF8String;
begin
  Path := UTF8String(GetEnvironmentVariable('USEARCH_LIBRARY_PATH'));
  if Path = '' then raise EInOutError.Create('USEARCH_LIBRARY_PATH is required');
  Result := LoadUsearchLibrary(Path);
end;
procedure TBundleVerifyTests.TestExpectedDigestIsAnExternalPin;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Pin: TOpcOptionalString;
  FailedAsExpected: Boolean;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    Artifact.WriteUtf8('manifest.json', FixtureManifest);
    SqlLib := TestSQLiteLibrary;
    Pin := TOpcOptionalString.Some(StringOfChar('0', 64));
    FailedAsExpected := False;
    try
      VerifyBundle(UTF8String(PhysicalPath(Artifact.Directory)), Pin, SqlLib);
    except
      on E: EOpcServiceError do
        FailedAsExpected := E.Code = secBundleVersionUnavailable;
    end;
    AssertTrue('a different configured digest rejects the bundle', FailedAsExpected);
    AssertTrue('verification creates no database file',
      not FileExists(IncludeTrailingPathDelimiter(PhysicalPath(Artifact.Directory)) + 'documents.sqlite'));
  finally
    Artifact.Free;
  end;
end;
procedure TBundleVerifyTests.TestMissingPayloadDoesNotBecomeReady;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  FailedAsExpected: Boolean;
  Search: TSearchRec;
  Count: Integer;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    Artifact.WriteUtf8('manifest.json', FixtureManifest);
    SqlLib := TestSQLiteLibrary;
    FailedAsExpected := False;
    try
      VerifyBundle(UTF8String(PhysicalPath(Artifact.Directory)), TOpcOptionalString.None, SqlLib);
    except
      on E: EOpcServiceError do FailedAsExpected := E.Code = secBundleCorrupt;
    end;
    AssertTrue('missing payload rejects the bundle', FailedAsExpected);
    Count := 0;
    if FindFirst(IncludeTrailingPathDelimiter(PhysicalPath(Artifact.Directory)) + '*', faAnyFile, Search) = 0 then
      repeat
        if (Search.Name <> '.') and (Search.Name <> '..') then Inc(Count);
      until FindNext(Search) <> 0;
    FindClose(Search);
    AssertEquals('manifest is the only artifact', 1, Count);
  finally
    Artifact.Free;
  end;
end;
procedure TBundleVerifyTests.TestSyntheticBundleOpensReadOnly;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Manifest: TBundleManifestData;
  OriginalManifest: TBundleManifestData;
  Snapshot: TBundleManifestData;
  Reader: IVerifiedBundle;
  Resolved: TResolvedDocumentName;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    SqlLib := TestSQLiteLibrary;
    BuildSyntheticBundle(PhysicalPath(Artifact.Directory), SqlLib, Manifest);
    Reader := OpenVerifiedBundle(UTF8String(PhysicalPath(Artifact.Directory)),
      TOpcOptionalString.Some(Manifest.BundleDigest), SqlLib, nil, 100);
    Resolved := Reader.ReadDocumentIdentity('guide/café.md');
    AssertEquals('guide/café.md', string(Resolved.Name));
    AssertEquals('manifest digest is retained', string(Manifest.BundleDigest),
      string(Reader.ManifestSnapshot.BundleDigest));
    Snapshot := Reader.ManifestSnapshot;
    Snapshot.Files[0].Path := 'changed.json';
    AssertEquals('manifest file inventory is copied', 'documents.sqlite',
      string(Reader.ManifestSnapshot.Files[0].Path));
    AssertEquals('read-only opening adds no payloads', 4,
      CountDirectoryEntries(PhysicalPath(Artifact.Directory)));
    AssertFalse('model assets remain external to the bundle',
      FileExists(IncludeTrailingPathDelimiter(PhysicalPath(Artifact.Directory)) + 'model.onnx'));
  finally
    Reader := nil;
    Artifact.Free;
  end;
end;
procedure TBundleVerifyTests.TestPassageScopeStaysOnVerifiedDatabaseHandle;
var
  Original, Replacement: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Manifest, OriginalManifest: TBundleManifestData;
  Reader: IVerifiedBundle;
  Scope: TDocumentScope;
  ScopeValue: TPassageScope;
  OriginalPath, ReplacementPath, BackupPath: string;
  Swapped: Boolean;
begin
  Original := TTemporaryArtifact.Create; Replacement := TTemporaryArtifact.Create;
  Reader := nil; Swapped := False;
  OriginalPath := PhysicalPath(Original.Directory);
  ReplacementPath := PhysicalPath(Replacement.Directory);
  BackupPath := OriginalPath + '.backup';
  try
    SqlLib := TestSQLiteLibrary;
    BuildSyntheticBundle(OriginalPath, SqlLib, Manifest); OriginalManifest := Manifest;
    BuildSyntheticBundle(ReplacementPath, SqlLib, Manifest, False, False, False,
      False, False, 'replacement.md');
    Reader := OpenVerifiedBundle(UTF8String(OriginalPath),
      TOpcOptionalString.Some(OriginalManifest.BundleDigest), SqlLib, nil, 100);
    Scope := Default(TDocumentScope); Scope.IsRestricted := True;
    Scope.PathPrefix := TOpcOptionalString.Some('guide');
    ScopeValue := Reader.PassageScope(Scope, 20);
    AssertEquals('original database has the guide passage', 1,
      Length(ScopeValue.PassageIDs));
    AssertTrue(RenameFile(OriginalPath, BackupPath));
    AssertTrue(RenameFile(ReplacementPath, OriginalPath)); Swapped := True;
    ScopeValue := Reader.PassageScope(Scope, 20);
    AssertEquals('reader retains the verified database handle', 1,
      Length(ScopeValue.PassageIDs));
    Scope.PathPrefix := TOpcOptionalString.Some('replacement');
    ScopeValue := Reader.PassageScope(Scope, 20);
    AssertEquals('reader does not query the replacement database', 0,
      Length(ScopeValue.PassageIDs));
  finally
    Reader := nil;
    if Swapped then begin RenameFile(OriginalPath, ReplacementPath);
      RenameFile(BackupPath, OriginalPath); end;
    Replacement.Free; Original.Free;
  end;
end;
procedure TBundleVerifyTests.TestTamperedManifestRejected;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Text: UTF8String;
  Raised: Boolean;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    Text := FixtureManifest;
    Text := StringReplace(Text, 'Fixture bundle', 'Changed bundle', []);
    Artifact.WriteUtf8('manifest.json', Text);
    SqlLib := TestSQLiteLibrary;
    Raised := False;
    try
      VerifyBundle(UTF8String(PhysicalPath(Artifact.Directory)), TOpcOptionalString.None, SqlLib);
    except
      on E: EOpcServiceError do Raised := E.Code = secBundleCorrupt;
    end;
    AssertTrue('manifest edits without a new digest are rejected', Raised);
  finally
    Artifact.Free;
  end;
end;
procedure TBundleVerifyTests.TestTruncatedVectorPayloadRejected;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Manifest: TBundleManifestData;
  Stream: TFileStream;
  Raised: Boolean;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    SqlLib := TestSQLiteLibrary;
    BuildSyntheticBundle(PhysicalPath(Artifact.Directory), SqlLib, Manifest);
    Stream := TFileStream.Create(IncludeTrailingPathDelimiter(PhysicalPath(Artifact.Directory)) + 'vectors.f32', fmOpenReadWrite);
    try Stream.Size := 2; finally Stream.Free end;
    Raised := False;
    try
      VerifyBundle(UTF8String(PhysicalPath(Artifact.Directory)), TOpcOptionalString.Some(Manifest.BundleDigest), SqlLib);
    except
      on E: EOpcServiceError do Raised := E.Code = secBundleCorrupt;
    end;
    AssertTrue('truncated vector bytes are rejected', Raised);
  finally
    Artifact.Free;
  end;
end;
procedure TBundleVerifyTests.TestDanglingReferenceRejected;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Manifest: TBundleManifestData;
  Doc: TDocument;
  Raised: Boolean;
  Sql: UTF8String;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    SqlLib := TestSQLiteLibrary;
    BuildSyntheticBundle(PhysicalPath(Artifact.Directory), SqlLib, Manifest);
    Doc := SampleDocument;
    Sql := 'PRAGMA foreign_keys=OFF; DROP TRIGGER document_references_target_name_insert; ' +
      'DROP TRIGGER document_references_target_name_update; ' +
      'INSERT INTO document_references(origin_source_id,origin_chunk_id,ordinal,kind,name,original_target,target_source_id,label_text,anchor,available,external_uri,availability_reason) VALUES(''' +
      Doc.SourceID + ''',NULL,0,''markdown_link'',''missing.md'',''missing.md'',''' +
      StringOfChar('f',64) + ''',NULL,NULL,1,NULL,NULL);';
    ExecuteDatabaseSql(SqlLib, IncludeTrailingPathDelimiter(PhysicalPath(Artifact.Directory)) + 'documents.sqlite', Sql);
    RefreshManifest(PhysicalPath(Artifact.Directory), Manifest);
    Raised := False;
    try
      VerifyBundle(UTF8String(PhysicalPath(Artifact.Directory)), TOpcOptionalString.Some(Manifest.BundleDigest), SqlLib);
    except
      on E: EOpcServiceError do Raised := E.Code = secBundleCorrupt;
    end;
    AssertTrue('dangling reference identities are rejected', Raised);
  finally
    Artifact.Free;
  end;
end;
procedure TBundleVerifyTests.TestVectorRowOverflowRejected;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Manifest: TBundleManifestData;
  Raised: Boolean;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    SqlLib := TestSQLiteLibrary;
    BuildSyntheticBundle(PhysicalPath(Artifact.Directory), SqlLib, Manifest);
    ExecuteDatabaseSql(SqlLib, IncludeTrailingPathDelimiter(PhysicalPath(Artifact.Directory)) + 'documents.sqlite',
      'UPDATE passages SET vector_row=9223372036854775807');
    RefreshManifest(PhysicalPath(Artifact.Directory), Manifest);
    Raised := False;
    try
      VerifyBundle(UTF8String(PhysicalPath(Artifact.Directory)), TOpcOptionalString.Some(Manifest.BundleDigest), SqlLib);
    except
      on E: EOpcServiceError do Raised := E.Code = secBundleCorrupt;
    end;
    AssertTrue('overflow and non-contiguous vector rows are rejected', Raised);
  finally
    Artifact.Free;
  end;
end;
procedure TBundleVerifyTests.TestRootSelectionMustExist;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Manifest: TBundleManifestData;
  Raised: Boolean;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    SqlLib := TestSQLiteLibrary;
    BuildSyntheticBundle(PhysicalPath(Artifact.Directory), SqlLib, Manifest);
    Manifest.RootDocument := TOpcOptionalString.Some('missing-root.md');
    Manifest.BundleDigest := ComputeBundleManifestDigest(Manifest);
    WriteUtf8(IncludeTrailingPathDelimiter(PhysicalPath(Artifact.Directory)) + 'manifest.json',
      SerializeBundleManifest(Manifest));
    Raised := False;
    try
      VerifyBundle(UTF8String(PhysicalPath(Artifact.Directory)), TOpcOptionalString.Some(Manifest.BundleDigest), SqlLib);
    except
      on E: EOpcServiceError do Raised := E.Code = secBundleCorrupt;
    end;
    AssertTrue('a configured root name must identify a packaged document', Raised);
  finally
    Artifact.Free;
  end;
end;
procedure TBundleVerifyTests.TestDirectoryDefaultCannotBeAnAlias;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Manifest: TBundleManifestData;
  Raised: Boolean;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    SqlLib := TestSQLiteLibrary;
    BuildSyntheticBundle(PhysicalPath(Artifact.Directory), SqlLib, Manifest);
    ExecuteDatabaseSql(SqlLib, IncludeTrailingPathDelimiter(PhysicalPath(Artifact.Directory)) + 'documents.sqlite',
      'UPDATE metadata SET value=''{"docs/README.md":"guide/café.md"}'' WHERE key=''document_aliases''');
    RefreshManifest(PhysicalPath(Artifact.Directory), Manifest);
    Raised := False;
    try
      VerifyBundle(UTF8String(PhysicalPath(Artifact.Directory)), TOpcOptionalString.Some(Manifest.BundleDigest), SqlLib);
    except
      on E: EOpcServiceError do Raised := E.Code = secBundleCorrupt;
    end;
    AssertTrue('README.md is reserved for directory default resolution', Raised);
  finally
    Artifact.Free;
  end;
end;

procedure TBundleVerifyTests.TestDanglingSidecarSymlinkRejected;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Manifest: TBundleManifestData;
  Raised: Boolean;
  Sidecar: string;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    SqlLib := TestSQLiteLibrary;
    BuildSyntheticBundle(PhysicalPath(Artifact.Directory), SqlLib, Manifest);
    Sidecar := IncludeTrailingPathDelimiter(PhysicalPath(Artifact.Directory)) + 'documents.sqlite-wal';
    if fpSymlink(PChar('/missing-opc-sqlite-sidecar'), PChar(Sidecar)) <> 0 then
      raise EInOutError.Create('Cannot create the dangling sidecar link fixture');
    Raised := False;
    try
      VerifyBundle(UTF8String(PhysicalPath(Artifact.Directory)), TOpcOptionalString.Some(Manifest.BundleDigest), SqlLib);
    except
      on E: EOpcServiceError do Raised := E.Code = secBundleCorrupt;
    end;
    AssertTrue('a dangling SQLite sidecar link is rejected before open', Raised);
  finally
    Artifact.Free;
  end;
end;

procedure TBundleVerifyTests.TestSqlSchemaVersionRejected;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Manifest: TBundleManifestData;
  Raised: Boolean;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    SqlLib := TestSQLiteLibrary;
    BuildSyntheticBundle(PhysicalPath(Artifact.Directory), SqlLib, Manifest);
    ExecuteDatabaseSql(SqlLib, IncludeTrailingPathDelimiter(PhysicalPath(Artifact.Directory)) + 'documents.sqlite',
      'PRAGMA user_version=2');
    RefreshManifest(PhysicalPath(Artifact.Directory), Manifest);
    Raised := False;
    try
      VerifyBundle(UTF8String(PhysicalPath(Artifact.Directory)), TOpcOptionalString.Some(Manifest.BundleDigest), SqlLib);
    except
      on E: EOpcServiceError do Raised := E.Code = secUnsupportedBundleVersion;
    end;
    AssertTrue('unsupported SQLite schema versions are rejected', Raised);
  finally
    Artifact.Free;
  end;
end;

procedure TBundleVerifyTests.TestFtsIndexVersionRejected;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Manifest: TBundleManifestData;
  Raised: Boolean;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    SqlLib := TestSQLiteLibrary;
    BuildSyntheticBundle(PhysicalPath(Artifact.Directory), SqlLib, Manifest);
    ExecuteDatabaseSql(SqlLib, IncludeTrailingPathDelimiter(PhysicalPath(Artifact.Directory)) + 'documents.sqlite',
      'UPDATE metadata SET value=''2'' WHERE key=''fts_schema_version''');
    RefreshManifest(PhysicalPath(Artifact.Directory), Manifest);
    Raised := False;
    try
      VerifyBundle(UTF8String(PhysicalPath(Artifact.Directory)), TOpcOptionalString.Some(Manifest.BundleDigest), SqlLib);
    except
      on E: EOpcServiceError do Raised := E.Code = secUnsupportedBundleVersion;
    end;
    AssertTrue('unsupported FTS index versions are rejected', Raised);
  finally
    Artifact.Free;
  end;
end;

procedure TBundleVerifyTests.TestAnnPassageKeyMismatchRejected;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  UsearchAPI: IUsearchAPI;
  Manifest: TBundleManifestData;
  Raised: Boolean;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    SqlLib := TestSQLiteLibrary;
    UsearchAPI := TestUsearchLibrary;
    BuildSyntheticBundle(PhysicalPath(Artifact.Directory), SqlLib, Manifest,
      True, False, False, False, True);
    Raised := False;
    try
      VerifyBundle(UTF8String(PhysicalPath(Artifact.Directory)),
        TOpcOptionalString.Some(Manifest.BundleDigest), SqlLib, UsearchAPI);
    except
      on E: EOpcServiceError do Raised := E.Code = secBundleCorrupt;
    end;
    AssertTrue('an ANN key that differs from the SQLite passage is rejected', Raised);
  finally
    Artifact.Free;
  end;
end;

procedure TBundleVerifyTests.TestSymlinkedRootAncestorRejected;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Base, RealRoot, LinkRoot: string;
  Raised: Boolean;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    SqlLib := TestSQLiteLibrary;
    Base := PhysicalPath(Artifact.Directory);
    RealRoot := IncludeTrailingPathDelimiter(Base) + 'real/bundle';
    ForceDirectories(RealRoot);
    WriteUtf8(IncludeTrailingPathDelimiter(RealRoot) + 'manifest.json', FixtureManifest);
    LinkRoot := IncludeTrailingPathDelimiter(Base) + 'linked';
    if fpSymlink(PChar(IncludeTrailingPathDelimiter(Base) + 'real'), PChar(LinkRoot)) <> 0 then
      raise EInOutError.Create('Cannot create the bundle path ancestor link fixture');
    Raised := False;
    try
      VerifyBundle(UTF8String(IncludeTrailingPathDelimiter(LinkRoot) + 'bundle'),
        TOpcOptionalString.None, SqlLib);
    except
      on E: EOpcServiceError do Raised := E.Code = secBundleCorrupt;
    end;
    AssertTrue('every bundle path ancestor must be free of symbolic links', Raised);
  finally
    Artifact.Free;
  end;
end;

procedure TBundleVerifyTests.TestModelAssetsCannotBeBundlePayloads;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Manifest: TBundleManifestData;
  Raised: Boolean;
  ModelPath: string;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    SqlLib := TestSQLiteLibrary;
    BuildSyntheticBundle(PhysicalPath(Artifact.Directory), SqlLib, Manifest);
    ModelPath := IncludeTrailingPathDelimiter(PhysicalPath(Artifact.Directory)) + 'model.onnx';
    WriteUtf8(ModelPath, 'external model asset');
    SetLength(Manifest.Files, Length(Manifest.Files) + 1);
    Manifest.Files[High(Manifest.Files)].Path := 'model.onnx';
    RefreshManifest(PhysicalPath(Artifact.Directory), Manifest);
    Raised := False;
    try
      VerifyBundle(UTF8String(PhysicalPath(Artifact.Directory)),
        TOpcOptionalString.Some(Manifest.BundleDigest), SqlLib);
    except
      on E: EOpcServiceError do Raised := E.Code = secBundleCorrupt;
    end;
    AssertTrue('model and tokenizer assets are not bundle payloads', Raised);
  finally
    Artifact.Free;
  end;
end;

procedure TBundleVerifyTests.TestRuntimeLinkResolutionMatchesBuildSemantics;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Manifest: TBundleManifestData;
  Reader: IVerifiedBundle;
  Resolver: IDocumentResolver;
  Reference: TDocumentReference;
  Source: TDocument;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    SqlLib := TestSQLiteLibrary;
    BuildSyntheticBundle(PhysicalPath(Artifact.Directory), SqlLib, Manifest,
      False, True);
    Reader := OpenVerifiedBundle(UTF8String(PhysicalPath(Artifact.Directory)),
      TOpcOptionalString.Some(Manifest.BundleDigest), SqlLib, nil, 100);
    Resolver := Reader.DocumentResolver;

    Reference := Resolver.ResolveLinkTarget('guide/café.md',
      'x%20.md?view=compact#H%C3%A9');
    AssertTrue('authored path decodes once before lookup', Reference.Available);
    AssertEquals('space path target', 'guide/x .md', string(Reference.Name));
    AssertTrue('fragment is present', Reference.Anchor.HasValue);
    AssertEquals('fragment percent bytes decode', 'Hé', string(Reference.Anchor.Value));

    Reference := Resolver.ResolveLinkTarget('guide/café.md', 'x%2520.md');
    AssertTrue('double-encoded percent maps to one literal percent', Reference.Available);
    AssertEquals('literal percent target', 'guide/x%20.md', string(Reference.Name));

    Source := Reader.ReadDocument('literal%dir/source.md');
    Reference := Resolver.ResolveLinkTarget(Source.Name, '#frag%20one');
    AssertTrue('fragment-only reference keeps its source', Reference.Available);
    AssertEquals('literal percent source path is unchanged', string(Source.Name), string(Reference.Name));
    AssertEquals('fragment-only target identity is exact', string(Source.SourceID),
      string(Reference.TargetSourceID.Value));
    AssertEquals('fragment is percent-decoded', 'frag one', string(Reference.Anchor.Value));

    Reference := Resolver.ResolveLinkTarget(Source.Name, 'target.md?mode=full');
    AssertTrue('relative target preserves percent in source directory', Reference.Available);
    AssertEquals('relative target name', 'literal%dir/target.md', string(Reference.Name));

    Reference := Resolver.ResolveLinkTarget(Source.Name,
      'https://example.test/a.md?x=1#frag%20x');
    AssertFalse('external URI is not a local document', Reference.Available);
    AssertEquals('external URI keeps its complete input',
      'https://example.test/a.md?x=1#frag%20x', string(Reference.ExternalUri.Value));
    AssertFalse('external URI fragment is not split', Reference.Anchor.HasValue);

    Reference := Resolver.ResolveLinkTarget(Source.Name, 'target.md#bad%2');
    AssertFalse('invalid encoded anchor becomes an unavailable reference', Reference.Available);
    AssertEquals('invalid anchor uses the invalid target reason', 'invalid_target',
      string(Reference.AvailabilityReason.Value));
  finally
    Resolver := nil;
    Reader := nil;
    Artifact.Free;
  end;
end;

procedure TBundleVerifyTests.TestAnnConstructionProfileMismatchRejected;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  UsearchAPI: IUsearchAPI;
  Manifest: TBundleManifestData;
  Raised: Boolean;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    SqlLib := TestSQLiteLibrary;
    UsearchAPI := TestUsearchLibrary;
    BuildSyntheticBundle(PhysicalPath(Artifact.Directory), SqlLib, Manifest,
      True, False, True);
    Raised := False;
    try
      VerifyBundle(UTF8String(PhysicalPath(Artifact.Directory)),
        TOpcOptionalString.Some(Manifest.BundleDigest), SqlLib, UsearchAPI);
    except
      on E: EOpcServiceError do Raised := E.Code = secBundleCorrupt;
    end;
    AssertTrue('serialized ANN construction settings must match the manifest', Raised);
  finally
    Artifact.Free;
  end;
end;

procedure TBundleVerifyTests.TestValidAnnBundleOpens;
var
  Artifact: TTemporaryArtifact;
  LibraryValue: ISQLiteLibrary;
  Manifest: TBundleManifestData;
  Verified: IVerifiedBundle;
  Reader: IBundleReader;
  Resolver: IDocumentResolver;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    LibraryValue := TestSQLiteLibrary;
    BuildSyntheticBundle(PhysicalPath(Artifact.Directory), LibraryValue, Manifest, True);
    Verified := OpenVerifiedBundle(PhysicalPath(Artifact.Directory),
      TOpcOptionalString.Some(Manifest.BundleDigest), LibraryValue, TestUsearchLibrary, 1000);
    Reader := Verified as IBundleReader;
    Resolver := Reader as IDocumentResolver;
    AssertEquals('guide/café.md', string(Resolver.ResolveName('guide/café.md').Name));
    AssertEquals('native vector index is open', QWord(1), Verified.VectorIndex.Dimensions);
  finally
    Resolver := nil;
    Reader := nil;
    Verified := nil;
    Artifact.Free;
  end;
end;

procedure RequireRejected(const ADirectory: string; const ALibrary: ISQLiteLibrary;
  var AManifest: TBundleManifestData);
var
  Rejected: Boolean;
begin
  RefreshManifest(ADirectory, AManifest);
  Rejected := False;
  try
    VerifyBundle(UTF8String(ADirectory), TOpcOptionalString.Some(AManifest.BundleDigest), ALibrary);
  except
    on E: EOpcServiceError do Rejected := E.Code = secBundleCorrupt;
  end;
  TAssert.AssertTrue('internally inconsistent bundle must be rejected', Rejected);
end;

procedure TBundleVerifyTests.TestExistingNonDefaultCannotBeRoot;
var
  Artifact: TTemporaryArtifact;
  LibraryValue: ISQLiteLibrary;
  Manifest: TBundleManifestData;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    LibraryValue := TestSQLiteLibrary;
    BuildSyntheticBundle(PhysicalPath(Artifact.Directory), LibraryValue, Manifest);
    Manifest.RootDocument := TOpcOptionalString.Some('guide/café.md');
    RequireRejected(PhysicalPath(Artifact.Directory), LibraryValue, Manifest);
  finally
    Artifact.Free;
  end;
end;

procedure TBundleVerifyTests.TestRootSelectionPrecedence;
var
  Artifact: TTemporaryArtifact;
  LibraryValue: ISQLiteLibrary;
  Manifest: TBundleManifestData;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    LibraryValue := TestSQLiteLibrary;
    BuildSyntheticBundle(PhysicalPath(Artifact.Directory), LibraryValue, Manifest,
      False, False, False, True);
    VerifyBundle(PhysicalPath(Artifact.Directory),
      TOpcOptionalString.Some(Manifest.BundleDigest), LibraryValue);
    Manifest.RootDocument := TOpcOptionalString.Some('llm.txt');
    RequireRejected(PhysicalPath(Artifact.Directory), LibraryValue, Manifest);
    Manifest.RootDocument := TOpcOptionalString.None;
    RequireRejected(PhysicalPath(Artifact.Directory), LibraryValue, Manifest);
  finally
    Artifact.Free;
  end;
end;

procedure TBundleVerifyTests.TestFtsContentAndIdentityMustMatchPassages;
const
  Changes: array[0..2] of UTF8String = (
    'UPDATE passages_fts SET body=''unrelated indexed body''',
    'UPDATE passages_fts SET heading=''unrelated indexed heading''',
    'UPDATE passages_fts SET rowid=rowid+1');
var
  Artifact: TTemporaryArtifact;
  LibraryValue: ISQLiteLibrary;
  Manifest: TBundleManifestData;
  I: Integer;
begin
  LibraryValue := TestSQLiteLibrary;
  for I := Low(Changes) to High(Changes) do begin
    Artifact := TTemporaryArtifact.Create;
    try
      BuildSyntheticBundle(PhysicalPath(Artifact.Directory), LibraryValue, Manifest);
      ExecuteDatabaseSql(LibraryValue, PhysicalPath(Artifact.Directory) +
        '/documents.sqlite', Changes[I]);
      RequireRejected(PhysicalPath(Artifact.Directory), LibraryValue, Manifest);
    finally
      Artifact.Free;
    end;
  end;
end;

initialization
  RegisterTest(TBundleVerifyTests);

end.
