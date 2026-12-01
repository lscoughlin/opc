{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: markdown_chunk_tests
notes:
  - this checks cmark source-position chunk boundaries
---
}
unit Ingest.Markdown.Test;

{$mode delphi}{$H+}

interface

uses
  fpcunit, testregistry;

type
  TMarkdownIngestTests = class(TTestCase)
  published
    procedure TestFrontMatterPreambleAndHeadingPath;
    procedure TestFencedHeadingIsNotASection;
    procedure TestPassageWindowsRetainTokenBoundaries;
    procedure TestPassageWindowsKeepEqualSourceSpansTogether;
    procedure TestPassageWindowReservesHeadingAndSpecialTokens;
    procedure TestFrozenCorpusMarkdownDocuments;
  end;

implementation

uses
  Classes, SysUtils, Opc.Core.Errors, Opc.Core.Json, Opc.Core.Types,
  Opc.Ingest.Markdown, Opc.Ingest.PassageWindows, Opc.Text.TokenSpans;

function ReadTextFile(const APath: string): UTF8String;
var
  Stream: TFileStream;
begin
  Stream := TFileStream.Create(APath, fmOpenRead or fmShareDenyWrite);
  try
    SetLength(Result, Stream.Size);
    if Length(Result) > 0 then Stream.ReadBuffer(PAnsiChar(Result)^, Length(Result));
  finally
    Stream.Free;
  end;
end;

procedure TMarkdownIngestTests.TestFrontMatterPreambleAndHeadingPath;
var
  Chunks: TIngestChunkArray;
  Status: TOpcFrontMatterStatus;
  FrontMatter: IOpcJsonValue;
  Source: UTF8String;
begin
  Source := '---'#10 +
    'title: Sample'#10 +
    '---'#10 +
    'Preamble'#10#10 +
    '# First'#10 +
    'Body'#10#10 +
    '## Child'#10 +
    '`code`'#10 +
    '# Second'#10;
  ChunkMarkdown(StringOfChar('a', 64), 'md-1', Source,
    Chunks, Status, FrontMatter);
  AssertEquals('preamble and headings form four chunks', 4, Length(Chunks));
  AssertTrue('front matter is present', Status = fmsPresent);
  AssertEquals('preamble starts after front matter', 4, Chunks[0].LineStart);
  AssertEquals('preamble includes its separator line', 5, Chunks[0].LineEnd);
  AssertEquals('preamble bytes remain untrimmed', 'Preamble'#10#10,
    string(Chunks[0].Text));
  AssertEquals('first heading starts at source line 6', 6, Chunks[1].LineStart);
  AssertEquals('first heading path', 'First', string(Chunks[1].HeadingPath[0]));
  AssertEquals('nested heading path has two parts', 2, Length(Chunks[2].HeadingPath));
  AssertEquals('nested heading name', 'Child', string(Chunks[2].HeadingPath[1]));
  AssertEquals('second section replaces heading path', 'Second',
    string(Chunks[3].HeadingPath[0]));
  AssertTrue('chunk ID is computed', Chunks[0].ChunkID <> '');
end;

procedure TMarkdownIngestTests.TestFencedHeadingIsNotASection;
var
  Chunks: TIngestChunkArray;
  Status: TOpcFrontMatterStatus;
  FrontMatter: IOpcJsonValue;
begin
  ChunkMarkdown(StringOfChar('b', 64), 'md-1',
    '```markdown'#10'# not a heading'#10'```'#10'Text'#10,
    Chunks, Status, FrontMatter);
  AssertEquals('a fenced heading stays in one preamble chunk', 1, Length(Chunks));
  AssertEquals('fenced example is retained',
    '```markdown'#10'# not a heading'#10'```'#10'Text'#10,
    string(Chunks[0].Text));
  AssertEquals('fence creates no heading path', 0, Length(Chunks[0].HeadingPath));
end;

procedure TMarkdownIngestTests.TestPassageWindowsRetainTokenBoundaries;
var
  Chunk: TChunk;
  Spans: TTokenSourceSpanArray;
  Passages: TPassageArray;
begin
  FillChar(Chunk, SizeOf(Chunk), 0);
  Chunk.ChunkID := StringOfChar('c', 64);
  Chunk.Text := 'zero one two three four';
  Chunk.LineStart := 4;
  Chunk.LineEnd := 4;
  SetLength(Spans, 5);
  Spans[0].StartByte := 0; Spans[0].EndByte := 4;
  Spans[1].StartByte := 5; Spans[1].EndByte := 8;
  Spans[2].StartByte := 9; Spans[2].EndByte := 12;
  Spans[3].StartByte := 13; Spans[3].EndByte := 18;
  Spans[4].StartByte := 19; Spans[4].EndByte := 23;
  Passages := CreatePassageWindows(Chunk, Spans, 4, 1, 1, 7);
  AssertEquals('effective body capacity creates two passages', 2, Length(Passages));
  AssertEquals('first window keeps its complete leading source region',
    'zero one two three', string(Passages[0].Text));
  AssertEquals('overlap includes the preceding complete token',
    'three four', string(Passages[1].Text));
  AssertEquals('passage ordinal is stable', 1, Passages[1].Ordinal);
  AssertTrue('passage identities differ', Passages[0].PassageID <> Passages[1].PassageID);
end;

procedure TMarkdownIngestTests.TestPassageWindowsKeepEqualSourceSpansTogether;
var
  Chunk: TChunk;
  Spans: TTokenSourceSpanArray;
  Passages: TPassageArray;
begin
  FillChar(Chunk, SizeOf(Chunk), 0);
  Chunk.ChunkID := StringOfChar('f', 64);
  Chunk.Text := 'a bb c';
  Chunk.LineStart := 1;
  Chunk.LineEnd := 1;
  SetLength(Spans, 4);
  Spans[0].StartByte := 0; Spans[0].EndByte := 1;
  Spans[1].StartByte := 2; Spans[1].EndByte := 4;
  Spans[2].StartByte := 2; Spans[2].EndByte := 4;
  Spans[3].StartByte := 5; Spans[3].EndByte := 6;
  Passages := CreatePassageWindows(Chunk, Spans, 2, 0, 0, 4);
  AssertEquals('equal source spans stay within one passage', 3, Length(Passages));
  AssertEquals('short first window ends before the shared source span',
    'a', string(Passages[0].Text));
  AssertEquals('shared source span stays whole', 'bb', string(Passages[1].Text));
  AssertEquals('tokens after the shared source span remain present',
    'c', string(Passages[2].Text));
end;

procedure TMarkdownIngestTests.TestPassageWindowReservesHeadingAndSpecialTokens;
var
  Chunk: TChunk;
  Spans: TTokenSourceSpanArray;
  Passages: TPassageArray;
begin
  FillChar(Chunk, SizeOf(Chunk), 0);
  Chunk.ChunkID := StringOfChar('d', 64);
  Chunk.Text := 'one two';
  SetLength(Spans, 2);
  Spans[0].StartByte := 0; Spans[0].EndByte := 3;
  Spans[1].StartByte := 4; Spans[1].EndByte := 7;
  Passages := CreatePassageWindows(Chunk, Spans, 8, 0, 2, 5);
  AssertEquals('heading and CLS/SEP leave one body token per passage', 2,
    Length(Passages));
  try
    CreatePassageWindows(Chunk, Spans, 8, 0, 3, 5);
    Fail('a heading that leaves no body token must fail');
  except
    on E: EOpcServiceError do
      AssertTrue('budget failure has a typed resource error',
        E.Code = secResourceLimitExceeded);
  end;
end;

procedure TMarkdownIngestTests.TestFrozenCorpusMarkdownDocuments;
const
  Names: array[0..14] of string = (
    'README.md', 'docs/guide.md', 'docs/space and ü.md',
    'manuals/README.md', 'other/README.md', 'metadata/absent.md',
    'metadata/empty.md', 'metadata/invalid.md',
    'metadata/related-spaced-key.md', 'profiles/no-root/guide.md',
    'profiles/readme-preferred/README.md', 'navigation/README.md',
    'navigation/start.md', 'navigation/middle.md', 'navigation/guide.md'
  );
var
  I: SizeInt;
  Source, Original: UTF8String;
  Chunks: TIngestChunkArray;
  Status: TOpcFrontMatterStatus;
  FrontMatter: IOpcJsonValue;
begin
  for I := Low(Names) to High(Names) do begin
    Source := ReadTextFile('test/fixtures/corpus/' + Names[I]);
    Original := Source;
    ChunkMarkdown(StringOfChar('e', 64), 'md-1', Source,
      Chunks, Status, FrontMatter);
    AssertEquals('chunking preserves caller document text: ' + Names[I],
      string(Original), string(Source));
    if Names[I] = 'metadata/absent.md' then
      AssertTrue('absent fixture status', Status = fmsAbsent)
    else if Names[I] = 'metadata/invalid.md' then begin
      AssertTrue('invalid fixture status', Status = fmsInvalid);
      AssertTrue('invalid front matter has no JSON value', FrontMatter = nil);
    end else if (Names[I] = 'metadata/empty.md') or
      (Names[I] = 'metadata/related-spaced-key.md') or
      (Names[I] = 'README.md') or (Names[I] = 'docs/guide.md') or
      (Names[I] = 'manuals/README.md') then begin
      AssertTrue('valid fixture status: ' + Names[I], Status = fmsPresent);
      AssertTrue('valid fixture metadata is a mapping', FrontMatter.IsObject);
    end else
      AssertTrue('other fixture has absent front matter: ' + Names[I],
        Status = fmsAbsent);
    AssertTrue('CommonMark content creates a chunk: ' + Names[I], Length(Chunks) > 0);
  end;
end;

initialization
  RegisterTest(TMarkdownIngestTests);

end.
