{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: whole_file_documents
notes:
  - YAML and plain UTF-8 documents retain one whole-file chunk
  - document text preserves source bytes and chunk text uses canonical text
---
}
unit Opc.Ingest.Documents;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  SysUtils, Opc.Core.Types;

type
  TIngestedWholeDocument = record
    Document: TDocument;
    Chunks: array of TChunk;
  end;

function IngestYamlDocument(const ACanonicalName, ARevision,
  AChunkPolicy: UTF8String; const ARawBytes: TBytes;
  ASearchable: Boolean): TIngestedWholeDocument;
function IngestPlainTextDocument(const ACanonicalName, ARevision,
  AChunkPolicy: UTF8String; const ARawBytes: TBytes;
  ASearchable: Boolean): TIngestedWholeDocument;

implementation

uses
  Opc.Core.Errors, Opc.Core.Hash, Opc.Core.Paths,
  Opc.Core.Utf8, Opc.Text.Unicode;

const
  YAML_MEDIA_TYPE = 'application/yaml';
  TEXT_MEDIA_TYPE = 'text/plain; charset=utf-8';

function RawBytesAsUtf8(const ABytes: TBytes): UTF8String;
var
  I: SizeInt;
begin
  SetLength(Result, Length(ABytes));
  for I := 0 to High(ABytes) do Result[I + 1] := AnsiChar(ABytes[I]);
  RequireValidUtf8(Result, 'Whole-file document');
end;

function SourceLineCount(const AText: UTF8String): QWord;
var
  I: SizeInt;
begin
  Result := 0;
  for I := 1 to Length(AText) do
    if AText[I] = #10 then Inc(Result);
  if (Length(AText) = 0) or (AText[Length(AText)] <> #10) then Inc(Result);
  if Result = 0 then Result := 1;
end;

function IngestWholeFile(const ACanonicalName, ARevision, AChunkPolicy,
  AMediaType: UTF8String; const ARawBytes: TBytes;
  ASearchable: Boolean): TIngestedWholeDocument;
var
  CanonicalText, NormalizedText: UTF8String;
  Chunk: TChunk;
begin
  RequireCanonicalDocumentName(ACanonicalName);
  if (AChunkPolicy = '') or (Pos(#0, AChunkPolicy) > 0) then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'Whole-file chunk policy is empty or contains NUL');
  CanonicalText := RawBytesAsUtf8(ARawBytes);
  NormalizedText := NormalizeDocumentText(CanonicalText);
  Result.Chunks := nil;
  Result.Document.SourceID := ComputeSourceID(ACanonicalName, ARawBytes);
  Result.Document.ContentSha256 := DigestToHex(Sha256Bytes(ARawBytes));
  Result.Document.Name := ACanonicalName;
  Result.Document.CanonicalUri := TOpcOptionalString.None;
  Result.Document.Revision := ARevision;
  Result.Document.MediaType := AMediaType;
  Result.Document.Text := CanonicalText;
  Result.Document.ByteCount := Length(ARawBytes);
  Result.Document.Searchable := ASearchable;
  Result.Document.FrontMatterStatus := fmsAbsent;
  Result.Document.FrontMatter := nil;
  Result.Document.FrontMatterDiagnostic := TOpcOptionalString.None;
  Result.Document.References := nil;

  { A whole-file format has no Markdown heading structure. }
  Chunk := Default(TChunk);
  Chunk.SourceID := Result.Document.SourceID;
  Chunk.Ordinal := 0;
  Chunk.HeadingPath := nil;
  Chunk.LineStart := 1;
  Chunk.LineEnd := SourceLineCount(NormalizedText);
  Chunk.Text := NormalizedText;
  Chunk.FrontMatterStatus := fmsAbsent;
  Chunk.FrontMatter := nil;
  Chunk.ChunkID := ComputeChunkID(Chunk.SourceID, AChunkPolicy,
    Chunk.HeadingPath, Chunk.LineStart, Chunk.Ordinal, Chunk.Text);
  SetLength(Result.Chunks, 1);
  Result.Chunks[0] := Chunk;
end;

function IngestYamlDocument(const ACanonicalName, ARevision,
  AChunkPolicy: UTF8String; const ARawBytes: TBytes;
  ASearchable: Boolean): TIngestedWholeDocument;
begin
  Result := IngestWholeFile(ACanonicalName, ARevision, AChunkPolicy,
    YAML_MEDIA_TYPE, ARawBytes, ASearchable);
end;

function IngestPlainTextDocument(const ACanonicalName, ARevision,
  AChunkPolicy: UTF8String; const ARawBytes: TBytes;
  ASearchable: Boolean): TIngestedWholeDocument;
begin
  Result := IngestWholeFile(ACanonicalName, ARevision, AChunkPolicy,
    TEXT_MEDIA_TYPE, ARawBytes, ASearchable);
end;

end.
