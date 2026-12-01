{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: sqlite_roundtrip_tests
notes:
  - this tests document metadata, body, references, chunks, and passages
---
}
unit Store.RoundTrip.Test;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}
{$codepage utf8}

interface

uses
  fpcunit, testregistry;

type
  TStoreRoundTripTests = class(TTestCase)
  published
    procedure TestDocumentMetadataAndBodyRoundTrip;
    procedure TestChunkPassageAndReferenceRoundTrip;
    procedure TestInvalidFrontMatterDiagnosticRoundTrip;
  end;

implementation

uses
  SysUtils, Core.TestDoubles, Store.TestDoubles, Opc.Core.Hash, Opc.Core.Json,
  Opc.Core.Types, Opc.Store.SQLite.API, Opc.Store.SQLite.Reader,
  Opc.Store.SQLite.Writer;

procedure TStoreRoundTripTests.TestDocumentMetadataAndBodyRoundTrip;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Writer: TSQLiteStoreWriter;
  Reader: TSQLiteStoreReader;
  Document, Stored: TDocument;
  Chunks: TTestChunkArray;
  Passages: TPassageArray;
  Path: UTF8String;
  Front: TStoredFrontMatter;
begin
  SqlLib := TestSQLiteLibrary;
  Artifact := TTemporaryArtifact.Create;
  try
    Path := UTF8String(IncludeTrailingPathDelimiter(Artifact.Directory) + 'roundtrip.sqlite');
    Document := SampleDocument;
    Chunks := SampleChunks(Document);
    Passages := SamplePassages(Chunks);
    Writer := TSQLiteStoreWriter.Create(SqlLib, Path);
    try
      Writer.WriteSource(Document);
      Writer.WriteChunk(Chunks[0]);
      Writer.WriteChunk(Chunks[1]);
      Writer.WritePassage(Passages[0]);
      Writer.WritePassage(Passages[1]);
      Writer.FinalizeStore;
    finally
      Writer.Free;
    end;

    Reader := TSQLiteStoreReader.Create(SqlLib, Path);
    try
      Stored := Reader.ReadSource(Document.Name);
      AssertEquals(string(Document.SourceID), string(Stored.SourceID));
      AssertEquals(string(Document.ContentSha256), string(Stored.ContentSha256));
      AssertEquals(string(Document.Text), string(Stored.Text));
      AssertEquals(Document.ByteCount, Stored.ByteCount);
      AssertEquals('guide/café.md', string(Stored.Name));
      AssertEquals('text/markdown; charset=utf-8', string(Stored.MediaType));
      AssertEquals(string(Document.CanonicalUri.Value), string(Stored.CanonicalUri.Value));
      AssertTrue(Stored.Searchable);
      AssertTrue(Stored.FrontMatter.IsObject);
      AssertEquals('{"empty":"","related_docs":["next.md"]}',
        string(Stored.FrontMatter.ToCanonicalUtf8));
      Front := Reader.ReadFrontMatter(Document.Name);
      AssertEquals(Ord(fmsPresent), Ord(Front.Status));
      AssertTrue(Front.Value.IsObject);
      AssertFalse(Front.Diagnostic.HasValue);
      AssertEquals(string(Document.SourceID), string(Reader.ReadDocumentIdentity(Document.Name).SourceID));
    finally
      Reader.Free;
    end;
  finally
    Artifact.Free;
  end;
end;

procedure TStoreRoundTripTests.TestChunkPassageAndReferenceRoundTrip;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Document, StoredDocument: TDocument;
  Chunks: TTestChunkArray;
  StoredChunk: TChunk;
  Passages, StoredPassages: TPassageArray;
  StoredPassage: TPassage;
  Writer: TSQLiteStoreWriter;
  Reader: TSQLiteStoreReader;
  Reference: TDocumentReference;
  Path: UTF8String;
begin
  SqlLib := TestSQLiteLibrary;
  Artifact := TTemporaryArtifact.Create;
  try
    Path := UTF8String(IncludeTrailingPathDelimiter(Artifact.Directory) + 'records.sqlite');
    Document := SampleDocument;
    Chunks := SampleChunks(Document);
    Passages := SamplePassages(Chunks);
    Writer := TSQLiteStoreWriter.Create(SqlLib, Path);
    try
      Writer.WriteSource(Document);
      Writer.WriteChunk(Chunks[0]);
      Writer.WriteChunk(Chunks[1]);
      Reference.Kind := drkRelatedDoc;
      Reference.Name := 'missing.md';
      Reference.OriginalTarget := 'missing.md';
      Reference.OriginSourceID := Document.SourceID;
      Reference.OriginChunkID := TOpcOptionalString.None;
      Reference.TargetSourceID := TOpcOptionalString.None;
      Reference.LabelText := TOpcOptionalString.Some('missing');
      Reference.Anchor := TOpcOptionalString.None;
      Reference.Available := False;
      Reference.ExternalUri := TOpcOptionalString.None;
      Reference.AvailabilityReason := TOpcOptionalString.Some('not packaged');
      Writer.WriteReference(Reference, 0);
      Writer.WritePassage(Passages[0]);
      Writer.WritePassage(Passages[1]);
      Writer.FinalizeStore;
    finally
      Writer.Free;
    end;
    Reader := TSQLiteStoreReader.Create(SqlLib, Path);
    try
      StoredChunk := Reader.ReadChunk(Chunks[0].ChunkID);
      AssertEquals(string(Chunks[0].SourceID), string(StoredChunk.SourceID));
      AssertEquals('Coffee', string(StoredChunk.HeadingPath[0]));
      AssertEquals(string(Chunks[0].Text), string(StoredChunk.Text));
      AssertEquals(Ord(fmsPresent), Ord(StoredChunk.FrontMatterStatus));
      StoredPassages := Reader.ReadPassages(Chunks[1].ChunkID);
      AssertEquals(1, Length(StoredPassages));
      StoredPassage := Reader.ReadPassage(Passages[1].PassageID);
      AssertEquals(string(Passages[1].Text), string(StoredPassage.Text));
      AssertTrue(StoredPassage.VectorRow.HasValue = False);
      StoredDocument := Reader.ReadSourceByID(Document.SourceID);
      AssertEquals(1, Length(StoredDocument.References));
      AssertFalse(StoredDocument.References[0].Available);
      AssertEquals('missing.md', string(StoredDocument.References[0].Name));
      AssertEquals('not packaged', string(StoredDocument.References[0].AvailabilityReason.Value));
    finally
      Reader.Free;
    end;
  finally
    Artifact.Free;
  end;
end;

procedure TStoreRoundTripTests.TestInvalidFrontMatterDiagnosticRoundTrip;
var
  Artifact: TTemporaryArtifact;
  SqlLib: ISQLiteLibrary;
  Writer: TSQLiteStoreWriter;
  Reader: TSQLiteStoreReader;
  Document: TDocument;
  Bytes: TBytes;
  Front: TStoredFrontMatter;
  Path: UTF8String;
begin
  SqlLib := TestSQLiteLibrary;
  Artifact := TTemporaryArtifact.Create;
  try
    Path := UTF8String(IncludeTrailingPathDelimiter(Artifact.Directory) + 'invalid-front.sqlite');
    Document.Name := 'bad.md';
    Document.Text := '---'#10'bad: ['#10'---'#10'original content';
    Bytes := nil;
    SetLength(Bytes, Length(Document.Text));
    Move(Document.Text[1], Bytes[0], Length(Document.Text));
    Document.SourceID := ComputeSourceID(Document.Name, Bytes);
    Document.ContentSha256 := DigestToHex(Sha256Bytes(Bytes));
    Document.ByteCount := Length(Bytes);
    Document.Revision := 'fixture-rev-2';
    Document.MediaType := 'text/markdown';
    Document.Searchable := False;
    Document.FrontMatterStatus := fmsInvalid;
    Document.FrontMatter := nil;
    Document.FrontMatterDiagnostic := TOpcOptionalString.Some('YAML parse error');
    Writer := TSQLiteStoreWriter.Create(SqlLib, Path);
    try
      Writer.WriteSource(Document);
      Writer.FinalizeStore;
    finally
      Writer.Free;
    end;
    Reader := TSQLiteStoreReader.Create(SqlLib, Path);
    try
      Front := Reader.ReadFrontMatter(Document.Name);
      AssertEquals(Ord(fmsInvalid), Ord(Front.Status));
      AssertFalse(Front.Value <> nil);
      AssertEquals('YAML parse error', string(Front.Diagnostic.Value));
    finally
      Reader.Free;
    end;
  finally
    Artifact.Free;
  end;
end;

initialization
  RegisterTest(TStoreRoundTripTests);

end.
