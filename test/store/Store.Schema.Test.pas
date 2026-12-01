{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: sqlite_schema_tests
notes:
  - this tests versioned schema creation and metadata finalization
---
}
unit Store.Schema.Test;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}
{$codepage utf8}

interface

uses
  fpcunit, testregistry;

type
  TStoreSchemaTests = class(TTestCase)
  published
    procedure TestVersionedSchemaAndMetadata;
    procedure TestWriterRemovesUnfinishedStore;
    procedure TestDocumentReferencesHaveUniqueOrdinals;
    procedure TestExternalReferenceCannotBeFetchable;
    procedure TestFetchableOnlySourceCannotHavePassages;
    procedure TestExistingStoreAndSidecarsSurviveRejectedWriter;
    procedure TestFailedOpenRemovesOnlyReservedPath;
    procedure TestOrphanSidecarsSurviveRejectedWriter;
  end;

implementation

uses
  BaseUnix, Classes, SysUtils, Core.TestDoubles, Store.TestDoubles, Opc.Store.SQLite.API,
  Opc.Core.Errors, Opc.Core.Types, Opc.Store.SQLite.Reader,
  Opc.Store.SQLite.Writer;

function ReadBytes(const APath: string): TBytes;
var
  Stream: TFileStream;
begin
  Result := nil;
  Stream := TFileStream.Create(APath, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, Stream.Size);
    if Length(Result) > 0 then Stream.ReadBuffer(Result[0], Length(Result));
  finally
    Stream.Free;
  end;
end;

function BytesEqual(const ALeft, ARight: TBytes): Boolean;
var
  I: SizeInt;
begin
  if Length(ALeft) <> Length(ARight) then Exit(False);
  for I := 0 to High(ALeft) do
    if ALeft[I] <> ARight[I] then Exit(False);
  Result := True;
end;

procedure WriteBytes(const APath, AValue: string);
var
  Stream: TFileStream;
begin
  Stream := TFileStream.Create(APath, fmCreate);
  try
    if AValue <> '' then Stream.WriteBuffer(AValue[1], Length(AValue));
  finally
    Stream.Free;
  end;
end;

procedure TStoreSchemaTests.TestVersionedSchemaAndMetadata;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Writer: TSQLiteStoreWriter;
  Reader: TSQLiteStoreReader;
  Path: UTF8String;
  Counts: TSQLiteStoreCounts;
begin
  SqlLib := TestSQLiteLibrary;
  Artifact := TTemporaryArtifact.Create;
  try
    Path := UTF8String(IncludeTrailingPathDelimiter(Artifact.Directory) + 'schema.sqlite');
    Writer := TSQLiteStoreWriter.Create(SqlLib, Path);
    try
      Writer.SetMetadata('test_key', 'café');
      Counts := Writer.Counts;
      AssertEquals(QWord(0), Counts.Sources);
      AssertEquals(QWord(0), Counts.Passages);
      Writer.FinalizeStore;
    finally
      Writer.Free;
    end;
    Reader := TSQLiteStoreReader.Create(SqlLib, Path);
    try
      AssertEquals('1', string(Reader.Metadata('schema_version')));
      AssertEquals('1', string(Reader.Metadata('fts_schema_version')));
      AssertEquals('café', string(Reader.Metadata('test_key')));
    finally
      Reader.Free;
    end;
    AssertFalse(FileExists(string(Path + '-wal')));
    AssertFalse(FileExists(string(Path + '-shm')));
    AssertFalse(FileExists(string(Path + '-journal')));
  finally
    Artifact.Free;
  end;
end;

procedure TStoreSchemaTests.TestWriterRemovesUnfinishedStore;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Writer: TSQLiteStoreWriter;
  Path: UTF8String;
begin
  SqlLib := TestSQLiteLibrary;
  Artifact := TTemporaryArtifact.Create;
  try
    Path := UTF8String(IncludeTrailingPathDelimiter(Artifact.Directory) + 'interrupted.sqlite');
    Writer := TSQLiteStoreWriter.Create(SqlLib, Path);
    Writer.SetMetadata('partial', 'value');
    Writer.Free;
    AssertFalse('An unfinished database is removed', FileExists(string(Path)));
    AssertFalse(FileExists(string(Path + '-wal')));
    AssertFalse(FileExists(string(Path + '-journal')));
  finally
    Artifact.Free;
  end;
end;

procedure TStoreSchemaTests.TestDocumentReferencesHaveUniqueOrdinals;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Writer: TSQLiteStoreWriter;
  Document: TDocument;
  Reference: TDocumentReference;
  Path: UTF8String;
  Raised: Boolean;
begin
  SqlLib := TestSQLiteLibrary;
  Artifact := TTemporaryArtifact.Create;
  try
    Path := UTF8String(IncludeTrailingPathDelimiter(Artifact.Directory) + 'reference-order.sqlite');
    Document := SampleDocument;
    Writer := TSQLiteStoreWriter.Create(SqlLib, Path);
    try
      Writer.WriteSource(Document);
      Reference.Kind := drkRelatedDoc;
      Reference.Name := 'first.md';
      Reference.OriginalTarget := 'first.md';
      Reference.OriginSourceID := Document.SourceID;
      Reference.OriginChunkID := TOpcOptionalString.None;
      Reference.TargetSourceID := TOpcOptionalString.None;
      Reference.LabelText := TOpcOptionalString.None;
      Reference.Anchor := TOpcOptionalString.None;
      Reference.Available := False;
      Reference.ExternalUri := TOpcOptionalString.None;
      Reference.AvailabilityReason := TOpcOptionalString.Some('not packaged');
      Writer.WriteReference(Reference, 7);
      Reference.Name := 'second.md';
      Reference.OriginalTarget := 'second.md';
      Raised := False;
      try
        Writer.WriteReference(Reference, 7);
      except
        on E: Exception do Raised := True;
      end;
      AssertTrue('Document-level references with one ordinal are rejected', Raised);
    finally
      Writer.Free;
    end;
  finally
    Artifact.Free;
  end;
end;

procedure TStoreSchemaTests.TestExternalReferenceCannotBeFetchable;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Writer: TSQLiteStoreWriter;
  Document: TDocument;
  Reference: TDocumentReference;
  Path: UTF8String;
  Raised: Boolean;
begin
  SqlLib := TestSQLiteLibrary;
  Artifact := TTemporaryArtifact.Create;
  try
    Path := UTF8String(IncludeTrailingPathDelimiter(Artifact.Directory) + 'external-reference.sqlite');
    Document := SampleDocument;
    Writer := TSQLiteStoreWriter.Create(SqlLib, Path);
    try
      Writer.WriteSource(Document);
      Reference.Kind := drkMarkdownLink;
      Reference.Name := 'https://example.test/resource';
      Reference.OriginalTarget := Reference.Name;
      Reference.OriginSourceID := Document.SourceID;
      Reference.OriginChunkID := TOpcOptionalString.None;
      Reference.TargetSourceID := TOpcOptionalString.None;
      Reference.LabelText := TOpcOptionalString.None;
      Reference.Anchor := TOpcOptionalString.None;
      Reference.Available := True;
      Reference.ExternalUri := TOpcOptionalString.Some(Reference.Name);
      Reference.AvailabilityReason := TOpcOptionalString.None;
      Raised := False;
      try
        Writer.WriteReference(Reference, 0);
      except
        on E: EOpcCoreError do Raised := True;
      end;
      AssertTrue('External URLs are not fetchable documents', Raised);
    finally
      Writer.Free;
    end;
  finally
    Artifact.Free;
  end;
end;

procedure TStoreSchemaTests.TestFetchableOnlySourceCannotHavePassages;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Writer: TSQLiteStoreWriter;
  Document: TDocument;
  Chunks: TTestChunkArray;
  Passages: TPassageArray;
  Path: UTF8String;
  Raised: Boolean;
begin
  SqlLib := TestSQLiteLibrary;
  Artifact := TTemporaryArtifact.Create;
  try
    Path := UTF8String(IncludeTrailingPathDelimiter(Artifact.Directory) + 'fetchable-only.sqlite');
    Document := SampleDocument;
    Document.Searchable := False;
    Chunks := SampleChunks(Document);
    Passages := SamplePassages(Chunks);
    Writer := TSQLiteStoreWriter.Create(SqlLib, Path);
    try
      Writer.WriteSource(Document);
      Writer.WriteChunk(Chunks[0]);
      Raised := False;
      try
        Writer.WritePassage(Passages[0]);
      except
        on E: EOpcCoreError do Raised := True;
      end;
      AssertTrue('Fetchable-only documents cannot contain passages', Raised);
    finally
      Writer.Free;
    end;
  finally
    Artifact.Free;
  end;
end;

procedure TStoreSchemaTests.TestExistingStoreAndSidecarsSurviveRejectedWriter;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Writer: TSQLiteStoreWriter;
  Path: UTF8String;
  OriginalDB, OriginalWal, OriginalShm, OriginalJournal: TBytes;
  Current: TBytes;
  Raised: Boolean;
begin
  SqlLib := TestSQLiteLibrary;
  Artifact := TTemporaryArtifact.Create;
  try
    Path := UTF8String(IncludeTrailingPathDelimiter(Artifact.Directory) + 'existing.sqlite');
    Writer := TSQLiteStoreWriter.Create(SqlLib, Path);
    try
      Writer.SetMetadata('preserve', 'existing bundle');
      Writer.FinalizeStore;
    finally
      Writer.Free;
    end;
    WriteBytes(string(Path + '-wal'), 'wal sentinel bytes');
    WriteBytes(string(Path + '-shm'), 'shm sentinel bytes');
    WriteBytes(string(Path + '-journal'), 'journal sentinel bytes');
    OriginalDB := ReadBytes(string(Path));
    OriginalWal := ReadBytes(string(Path + '-wal'));
    OriginalShm := ReadBytes(string(Path + '-shm'));
    OriginalJournal := ReadBytes(string(Path + '-journal'));
    Raised := False;
    try
      Writer := TSQLiteStoreWriter.Create(SqlLib, Path);
      Writer.Free;
    except
      on E: Exception do Raised := True;
    end;
    AssertTrue('A second writer is rejected', Raised);
    Current := ReadBytes(string(Path));
    AssertTrue('The existing database remains byte-for-byte intact',
      BytesEqual(OriginalDB, Current));
    Current := ReadBytes(string(Path + '-wal'));
    AssertTrue('The existing WAL sidecar remains intact',
      BytesEqual(OriginalWal, Current));
    Current := ReadBytes(string(Path + '-shm'));
    AssertTrue('The existing shared-memory sidecar remains intact',
      BytesEqual(OriginalShm, Current));
    Current := ReadBytes(string(Path + '-journal'));
    AssertTrue('The existing journal sidecar remains intact',
      BytesEqual(OriginalJournal, Current));
  finally
    Artifact.Free;
  end;
end;

procedure TStoreSchemaTests.TestFailedOpenRemovesOnlyReservedPath;
var
  Artifact: TTemporaryArtifact;
  Writer: TSQLiteStoreWriter;
  Path: UTF8String;
  Raised: Boolean;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    Path := UTF8String(IncludeTrailingPathDelimiter(Artifact.Directory) + 'failed-open.sqlite');
    Raised := False;
    try
      Writer := TSQLiteStoreWriter.Create(nil, Path);
      Writer.Free;
    except
      on E: EOpcCoreError do Raised := True;
    end;
    AssertTrue('An unset SQLite library is rejected', Raised);
    AssertFalse('The failed writer removes its own reserved path',
      FileExists(string(Path)));
  finally
    Artifact.Free;
  end;
end;

procedure TStoreSchemaTests.TestOrphanSidecarsSurviveRejectedWriter;
var
  Artifact: TTemporaryArtifact;
  Writer: TSQLiteStoreWriter;
  Path, Sidecar: UTF8String;
  Expected, Actual: TBytes;
  Raised: Boolean;
  PathInfo: TStat;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    Path := UTF8String(IncludeTrailingPathDelimiter(Artifact.Directory) + 'orphan.sqlite');
    Sidecar := Path + '-wal';
    WriteBytes(string(Sidecar), 'unowned sidecar');
    Expected := ReadBytes(string(Sidecar));
    Raised := False;
    try
      Writer := TSQLiteStoreWriter.Create(nil, Path);
      Writer.Free;
    except
      on E: EOpcCoreError do Raised := True;
    end;
    AssertTrue('A path with an unowned WAL sidecar is rejected', Raised);
    AssertFalse('The rejected main path remains absent', FileExists(string(Path)));
    Actual := ReadBytes(string(Sidecar));
    AssertTrue('The unowned WAL sidecar remains intact', BytesEqual(Expected, Actual));

    Sidecar := Path + '-shm';
    if fpSymlink(PChar('absent-target'), PChar(string(Sidecar))) <> 0 then
      Fail('The dangling sidecar symlink fixture could not be created');
    Raised := False;
    try
      Writer := TSQLiteStoreWriter.Create(nil, Path);
      Writer.Free;
    except
      on E: EOpcCoreError do Raised := True;
    end;
    AssertTrue('A path with a dangling sidecar symlink is rejected', Raised);
    AssertEquals(0, fpLStat(PChar(string(Sidecar)), PathInfo));
    AssertFalse('The rejected main path remains absent', FileExists(string(Path)));
    AssertTrue('The test removes its dangling symlink', DeleteFile(string(Sidecar)));
  finally
    Artifact.Free;
  end;
end;

initialization
  RegisterTest(TStoreSchemaTests);

end.
