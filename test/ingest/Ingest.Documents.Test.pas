{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: whole_file_document_tests
notes:
  - this checks YAML and UTF-8 document adapters
---
}
unit Ingest.Documents.Test;

{$mode delphi}{$H+}

interface

uses
  fpcunit, testregistry;

type
  TWholeFileDocumentTests = class(TTestCase)
  published
    procedure TestYamlDocumentRetainsUnparsedWholeFile;
    procedure TestPlainTextDoesNotUseMarkdownHeadings;
    procedure TestInvalidUtf8Fails;
  end;

implementation

uses
  SysUtils, Opc.Core.Errors, Opc.Core.Hash, Opc.Core.Types,
  Opc.Text.Unicode, Opc.Ingest.Documents;

function Utf8Bytes(const AText: UTF8String): TBytes;
var
  I: SizeInt;
begin
  SetLength(Result, Length(AText));
  for I := 1 to Length(AText) do Result[I - 1] := Byte(Ord(AText[I]));
end;

procedure TWholeFileDocumentTests.TestYamlDocumentRetainsUnparsedWholeFile;
const
  Source = 'not: [valid YAML';
var
  Bytes: TBytes;
  Ingested: TIngestedWholeDocument;
begin
  Bytes := Utf8Bytes(Source);
  Ingested := IngestYamlDocument('config.yaml', 'r1', 'whole-file/1',
    Bytes, True);
  AssertEquals('one complete-file chunk', 1, Length(Ingested.Chunks));
  AssertEquals('YAML MIME type', 'application/yaml',
    string(Ingested.Document.MediaType));
  AssertEquals('the body remains the original source text', string(Source),
    string(Ingested.Document.Text));
  AssertEquals('invalid YAML stays a document', string(Source),
    string(Ingested.Chunks[0].Text));
  AssertEquals('no front matter parser is applied', Ord(fmsAbsent),
    Ord(Ingested.Document.FrontMatterStatus));
  AssertEquals('document and chunk share the source identity',
    string(Ingested.Document.SourceID), string(Ingested.Chunks[0].SourceID));
  AssertEquals('source identity uses the canonical name and exact bytes',
    string(ComputeSourceID('config.yaml', Bytes)),
    string(Ingested.Document.SourceID));
  AssertEquals('source byte count', Length(Bytes),
    SizeInt(Ingested.Document.ByteCount));
  AssertEquals('whole file spans its first source line', 1,
    Ingested.Chunks[0].LineStart);
  AssertEquals('whole file spans its last source line', 1,
    Ingested.Chunks[0].LineEnd);
end;

procedure TWholeFileDocumentTests.TestPlainTextDoesNotUseMarkdownHeadings;
const
  Source = '# heading'#13#10'body'#13#10;
var
  Bytes: TBytes;
  Ingested: TIngestedWholeDocument;
begin
  Bytes := Utf8Bytes(Source);
  Ingested := IngestPlainTextDocument('llm.txt', 'r2', 'whole-file/1',
    Bytes, False);
  AssertEquals('one complete-file chunk', 1, Length(Ingested.Chunks));
  AssertEquals('plain text MIME type', 'text/plain; charset=utf-8',
    string(Ingested.Document.MediaType));
  AssertEquals('original line endings remain on the document', string(Source),
    string(Ingested.Document.Text));
  AssertEquals('plain text chunk keeps the heading marker',
    '# heading'#10'body'#10, string(Ingested.Chunks[0].Text));
  AssertEquals('whole file has no Markdown heading path', 0,
    Length(Ingested.Chunks[0].HeadingPath));
  AssertEquals('source span ends on the final content line', 2,
    Ingested.Chunks[0].LineEnd);
  AssertFalse('search selection is retained', Ingested.Document.Searchable);
  AssertEquals('document and chunk share the stable chunk identity',
    string(ComputeChunkID(Ingested.Document.SourceID, 'whole-file/1', nil,
      1, 0, NormalizeDocumentText(Source))),
    string(Ingested.Chunks[0].ChunkID));
end;

procedure TWholeFileDocumentTests.TestInvalidUtf8Fails;
var
  Bytes: TBytes;
  Ingested: TIngestedWholeDocument;
begin
  SetLength(Bytes, 2);
  Bytes[0] := $C0;
  Bytes[1] := $AF;
  try
    Ingested := IngestPlainTextDocument('llm.txt', 'r1', 'whole-file/1',
      Bytes, True);
  except
    on E: EOpcCoreError do Exit;
  end;
  Fail('invalid UTF-8 was accepted');
end;

initialization
  RegisterTest(TWholeFileDocumentTests);

end.
