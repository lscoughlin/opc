{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: sqlite_test_doubles
notes:
  - this builds a deterministic Unicode document database for storage tests
---
}
unit Store.TestDoubles;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}
{$codepage utf8}

interface

uses
  Opc.Core.Types, Opc.Store.SQLite.API;

type
  TTestChunkArray = array of TChunk;

function TestSQLiteLibrary: ISQLiteLibrary;
procedure BuildSampleStore(const ALibrary: ISQLiteLibrary; const APath: UTF8String;
  out ADocument: TDocument; out AChunks: TTestChunkArray;
  out APassages: TPassageArray);
function SampleDocument: TDocument;
function SampleChunks(const ADocument: TDocument): TTestChunkArray;
function SamplePassages(const AChunks: array of TChunk): TPassageArray;

implementation

uses
  SysUtils, Opc.Core.Hash, Opc.Core.Json, Opc.Store.SQLite.Writer;

function BytesOf(const AText: UTF8String): TBytes;
var
  I: SizeInt;
begin
  Result := nil;
  SetLength(Result, Length(AText));
  for I := 1 to Length(AText) do Result[I - 1] := Byte(Ord(AText[I]));
end;

function TestSQLiteLibrary: ISQLiteLibrary;
var
  FileName: UTF8String;
begin
  FileName := UTF8String(GetEnvironmentVariable('SQLITE_LIBRARY_PATH'));
  if FileName = '' then
    raise EInOutError.Create('SQLITE_LIBRARY_PATH must name the pinned SQLite library');
  Result := LoadSQLiteLibrary(FileName);
end;

function SampleDocument: TDocument;
var
  Bytes: TBytes;
begin
  Result.Name := 'guide/café.md';
  Result.Text := '# Café'#10#10'# Coffee'#10'Tea.'#10#10'# Tea'#10+
    'Coffee AND guide. Tea-red NEAR "quoted".'#10;
  Bytes := BytesOf(Result.Text);
  Result.SourceID := ComputeSourceID(Result.Name, Bytes);
  Result.ContentSha256 := DigestToHex(Sha256Bytes(Bytes));
  Result.Revision := 'fixture-rev-1';
  Result.CanonicalUri := TOpcOptionalString.Some('https://example.test/guide/caf%C3%A9');
  Result.MediaType := 'text/markdown; charset=utf-8';
  Result.ByteCount := Length(Bytes);
  Result.Searchable := True;
  Result.FrontMatterStatus := fmsPresent;
  Result.FrontMatter := ParseOpcJson('{"empty":"","related_docs":["next.md"]}');
  Result.FrontMatterDiagnostic := TOpcOptionalString.None;
end;

function SampleChunks(const ADocument: TDocument): TTestChunkArray;
begin
  SetLength(Result, 2);
  Result[0].SourceID := ADocument.SourceID;
  Result[0].Ordinal := 0;
  SetLength(Result[0].HeadingPath, 1);
  Result[0].HeadingPath[0] := 'Coffee';
  Result[0].LineStart := 3;
  Result[0].LineEnd := 4;
  Result[0].Text := '# Coffee'#10'Tea.';
  Result[0].FrontMatterStatus := ADocument.FrontMatterStatus;
  Result[0].FrontMatter := ADocument.FrontMatter;
  Result[0].ChunkID := ComputeChunkID(ADocument.SourceID, 'markdown-v1',
    Result[0].HeadingPath, Result[0].LineStart, Result[0].Ordinal, Result[0].Text);

  Result[1].SourceID := ADocument.SourceID;
  Result[1].Ordinal := 1;
  SetLength(Result[1].HeadingPath, 1);
  Result[1].HeadingPath[0] := 'Tea';
  Result[1].LineStart := 6;
  Result[1].LineEnd := 7;
  Result[1].Text := '# Tea'#10'Coffee AND guide. Tea-red NEAR "quoted".';
  Result[1].FrontMatterStatus := ADocument.FrontMatterStatus;
  Result[1].FrontMatter := ADocument.FrontMatter;
  Result[1].ChunkID := ComputeChunkID(ADocument.SourceID, 'markdown-v1',
    Result[1].HeadingPath, Result[1].LineStart, Result[1].Ordinal, Result[1].Text);
end;

function SamplePassages(const AChunks: array of TChunk): TPassageArray;
begin
  SetLength(Result, 2);
  Result[0].ChunkID := AChunks[0].ChunkID;
  Result[0].Ordinal := 0;
  Result[0].LineStart := 4;
  Result[0].LineEnd := 4;
  Result[0].Text := 'Tea.';
  Result[0].PassageID := ComputePassageID(Result[0].ChunkID,
    Result[0].Ordinal, Result[0].Text);
  Result[0].VectorRow := TOpcOptionalInt64.Some(0);

  Result[1].ChunkID := AChunks[1].ChunkID;
  Result[1].Ordinal := 0;
  Result[1].LineStart := 7;
  Result[1].LineEnd := 7;
  Result[1].Text := 'Coffee AND guide. Tea-red NEAR "quoted".';
  Result[1].PassageID := ComputePassageID(Result[1].ChunkID,
    Result[1].Ordinal, Result[1].Text);
  Result[1].VectorRow := TOpcOptionalInt64.None;
end;

procedure BuildSampleStore(const ALibrary: ISQLiteLibrary; const APath: UTF8String;
  out ADocument: TDocument; out AChunks: TTestChunkArray;
  out APassages: TPassageArray);
var
  Chunks: TTestChunkArray;
  Writer: TSQLiteStoreWriter;
  Reference: TDocumentReference;
  I: SizeInt;
begin
  ADocument := SampleDocument;
  Chunks := SampleChunks(ADocument);
  AChunks := Copy(Chunks);
  APassages := SamplePassages(Chunks);
  Writer := TSQLiteStoreWriter.Create(ALibrary, APath);
  try
    Writer.SetMetadata('fixture', 's05');
    Writer.WriteSource(ADocument);
    for I := 0 to High(Chunks) do Writer.WriteChunk(Chunks[I]);
    Reference.Kind := drkRelatedDoc;
    Reference.Name := 'missing.md';
    Reference.OriginalTarget := 'missing.md';
    Reference.OriginSourceID := ADocument.SourceID;
    Reference.OriginChunkID := TOpcOptionalString.None;
    Reference.TargetSourceID := TOpcOptionalString.None;
    Reference.LabelText := TOpcOptionalString.Some('missing');
    Reference.Anchor := TOpcOptionalString.None;
    Reference.Available := False;
    Reference.ExternalUri := TOpcOptionalString.None;
    Reference.AvailabilityReason := TOpcOptionalString.Some('not packaged');
    Writer.WriteReference(Reference, 0);
    for I := 0 to High(APassages) do Writer.WritePassage(APassages[I]);
    Writer.FinalizeStore;
  finally
    Writer.Free;
  end;
end;

end.
