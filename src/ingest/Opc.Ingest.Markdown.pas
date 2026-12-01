{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: markdown_chunks
notes:
  - cmark source positions define section boundaries
  - chunk text keeps source bytes without trimming
---
}
unit Opc.Ingest.Markdown;

{$mode delphi}{$H+}
{$linklib cmark}

interface

uses
  Opc.Core.Types, Opc.Core.Json;

type
  TIngestChunkArray = array of TChunk;

procedure ChunkMarkdown(const ASourceID, AChunkPolicy: UTF8String;
  const ASourceText: UTF8String; out AChunks: TIngestChunkArray;
  out AFrontMatterStatus: TOpcFrontMatterStatus;
  out AFrontMatter: IOpcJsonValue); overload;
procedure ChunkMarkdown(const ASourceID, AChunkPolicy: UTF8String;
  const ASourceText: UTF8String; out AChunks: TIngestChunkArray;
  out AFrontMatterStatus: TOpcFrontMatterStatus;
  out AFrontMatter: IOpcJsonValue;
  out ADiagnostic: TOpcOptionalString); overload;

implementation

uses
  SysUtils, Opc.Core.Errors, Opc.Core.Hash, Opc.Core.Utf8,
  Opc.Text.Unicode, Opc.Ingest.FrontMatter;

type
  TCmarkParser = Pointer;
  PCmarkNode = Pointer;
  TIntArray = array of LongInt;
  THeadingRecord = record
    Line: LongInt;
    Level: LongInt;
    Title: UTF8String;
  end;
  THeadingArray = array of THeadingRecord;

function cmark_parser_new(AOptions: LongInt): TCmarkParser; cdecl; external 'cmark';
procedure cmark_parser_feed(AParser: TCmarkParser; ABuffer: PAnsiChar;
  ALength: SizeUInt); cdecl; external 'cmark';
function cmark_parser_finish(AParser: TCmarkParser): PCmarkNode; cdecl; external 'cmark';
procedure cmark_parser_free(AParser: TCmarkParser); cdecl; external 'cmark';
procedure cmark_node_free(ANode: PCmarkNode); cdecl; external 'cmark';
function cmark_node_get_type(ANode: PCmarkNode): LongInt; cdecl; external 'cmark';
function cmark_node_first_child(ANode: PCmarkNode): PCmarkNode; cdecl; external 'cmark';
function cmark_node_next(ANode: PCmarkNode): PCmarkNode; cdecl; external 'cmark';
function cmark_node_get_literal(ANode: PCmarkNode): PAnsiChar; cdecl; external 'cmark';
function cmark_node_get_heading_level(ANode: PCmarkNode): LongInt; cdecl; external 'cmark';
function cmark_node_get_start_line(ANode: PCmarkNode): LongInt; cdecl; external 'cmark';
function cmark_node_get_end_line(ANode: PCmarkNode): LongInt; cdecl; external 'cmark';

const
  CMarkNodeParagraph = 8;
  CMarkNodeHeading = 9;
  CMarkNodeText = 11;
  CMarkNodeSoftBreak = 12;
  CMarkNodeLineBreak = 13;
  CMarkNodeCode = 14;
  CMarkNodeHtmlInline = 15;
  CMarkNodeEmph = 17;
  CMarkNodeStrong = 18;
  CMarkNodeLink = 19;
  CMarkNodeImage = 20;
  CMarkOptionSourcePos = 1 shl 1;

function HeadingInlineText(ANode: PCmarkNode): UTF8String;
var
  Kind: LongInt;
  Child: PCmarkNode;
  Literal: PAnsiChar;
begin
  Result := '';
  Kind := cmark_node_get_type(ANode);
  if (Kind = CMarkNodeText) or (Kind = CMarkNodeCode) or
     (Kind = CMarkNodeHtmlInline) then begin
    Literal := cmark_node_get_literal(ANode);
    if Literal <> nil then Result := UTF8String(Literal);
    Exit;
  end;
  if Kind = CMarkNodeSoftBreak then Exit(' ');
  if Kind = CMarkNodeLineBreak then Exit(#10);
  Child := cmark_node_first_child(ANode);
  while Child <> nil do begin
    Result := Result + HeadingInlineText(Child);
    Child := cmark_node_next(Child);
  end;
end;

procedure AddHeading(var AHeadings: THeadingArray; ANode: PCmarkNode);
var
  Count: SizeInt;
begin
  Count := Length(AHeadings);
  SetLength(AHeadings, Count + 1);
  AHeadings[Count].Line := cmark_node_get_start_line(ANode);
  AHeadings[Count].Level := cmark_node_get_heading_level(ANode);
  AHeadings[Count].Title := HeadingInlineText(ANode);
end;

function LineStarts(const AText: UTF8String): TIntArray;
var
  I, Count, Index: SizeInt;
begin
  Count := 1;
  for I := 1 to Length(AText) do
    if AText[I] = #10 then Inc(Count);
  SetLength(Result, Count);
  Result[0] := 1;
  Index := 1;
  for I := 1 to Length(AText) do
    if AText[I] = #10 then begin
      Result[Index] := I + 1;
      Inc(Index);
    end;
end;

function ByteAtLine(const AStarts: TIntArray; ALine, ATextLength: SizeInt): SizeInt;
begin
  if ALine < 1 then ALine := 1;
  if ALine > Length(AStarts) then Result := ATextLength + 1
  else Result := AStarts[ALine - 1];
end;

function FrontMatterEndByte(const AText: UTF8String): SizeInt;
var
  StartAt, EndAt, NextAt: SizeInt;
  LineText: UTF8String;
begin
  Result := 1;
  StartAt := 1;
  EndAt := 1;
  while (EndAt <= Length(AText)) and (AText[EndAt] <> #10) do Inc(EndAt);
  if Copy(AText, StartAt, EndAt - StartAt) <> '---' then Exit;
  if EndAt <= Length(AText) then NextAt := EndAt + 1 else NextAt := EndAt;
  StartAt := NextAt;
  while StartAt <= Length(AText) do begin
    EndAt := StartAt;
    while (EndAt <= Length(AText)) and (AText[EndAt] <> #10) do Inc(EndAt);
    LineText := Copy(AText, StartAt, EndAt - StartAt);
    if LineText = '---' then begin
      if EndAt <= Length(AText) then Result := EndAt + 1
      else Result := EndAt;
      Exit;
    end;
    if EndAt <= Length(AText) then StartAt := EndAt + 1
    else StartAt := EndAt;
  end;
  { A missing closing delimiter makes the remaining text front matter. }
  Result := Length(AText) + 1;
end;

procedure AppendChunk(const ASourceID, APolicy, AText: UTF8String;
  ALineStart, ALineEnd: QWord; const AHeadingPath: TOpcStringArray;
  AOrdinal: QWord; AFrontMatterStatus: TOpcFrontMatterStatus;
  const AFrontMatter: IOpcJsonValue; var AChunks: TIngestChunkArray);
var
  Chunk: TChunk;
  Count: SizeInt;
begin
  if AText = '' then Exit;
  FillChar(Chunk, SizeOf(Chunk), 0);
  Chunk.SourceID := ASourceID;
  Chunk.Ordinal := AOrdinal;
  Chunk.HeadingPath := Copy(AHeadingPath);
  Chunk.LineStart := ALineStart;
  Chunk.LineEnd := ALineEnd;
  Chunk.Text := AText;
  Chunk.FrontMatterStatus := AFrontMatterStatus;
  Chunk.FrontMatter := AFrontMatter;
  Chunk.ChunkID := ComputeChunkID(ASourceID, APolicy, Chunk.HeadingPath,
    Chunk.LineStart, Chunk.Ordinal, Chunk.Text);
  Count := Length(AChunks);
  SetLength(AChunks, Count + 1);
  AChunks[Count] := Chunk;
end;

procedure ChunkMarkdown(const ASourceID, AChunkPolicy: UTF8String;
  const ASourceText: UTF8String; out AChunks: TIngestChunkArray;
  out AFrontMatterStatus: TOpcFrontMatterStatus;
  out AFrontMatter: IOpcJsonValue);
var
  Diagnostic: TOpcOptionalString;
begin
  ChunkMarkdown(ASourceID, AChunkPolicy, ASourceText, AChunks,
    AFrontMatterStatus, AFrontMatter, Diagnostic);
end;

procedure ChunkMarkdown(const ASourceID, AChunkPolicy: UTF8String;
  const ASourceText: UTF8String; out AChunks: TIngestChunkArray;
  out AFrontMatterStatus: TOpcFrontMatterStatus;
  out AFrontMatter: IOpcJsonValue;
  out ADiagnostic: TOpcOptionalString);
var
  Text, Body: UTF8String;
  Starts: TIntArray;
  Headings: THeadingArray;
  HeadingPath: TOpcStringArray;
  Parser: TCmarkParser;
  Root, Node: PCmarkNode;
  AstText: UTF8String;
  I, FirstHeadingLine, FirstBlockLine, StartLine,
    EndLine, StartByte, EndByte, Ordinal, HeadingIndex,
    LastBlockEndLine: SizeInt;
  FrontMatterEnd: SizeInt;
  BodyStartLine: SizeInt;
  PathCount, Level: SizeInt;
begin
  AChunks := nil;
  RequireValidUtf8(ASourceText, 'Markdown source');
  Text := NormalizeDocumentText(ASourceText);
  ParseDocumentFrontMatter(Text, AFrontMatterStatus, AFrontMatter, Body, ADiagnostic);
  AstText := Text;
  BodyStartLine := 1;
  if AFrontMatterStatus <> fmsAbsent then begin
    FrontMatterEnd := FrontMatterEndByte(AstText);
    for StartByte := 1 to FrontMatterEnd - 1 do begin
      if AstText[StartByte] = #10 then Inc(BodyStartLine);
      if AstText[StartByte] <> #10 then AstText[StartByte] := ' ';
    end;
  end;

  Parser := cmark_parser_new(CMarkOptionSourcePos);
  if Parser = nil then
    raise EOpcCoreError.Create(cekInvariantViolation, 'cmark parser allocation failed');
  try
    if Length(AstText) > 0 then
      cmark_parser_feed(Parser, PAnsiChar(AstText), Length(AstText));
    Root := cmark_parser_finish(Parser);
  finally
    cmark_parser_free(Parser);
  end;
  if Root = nil then
    raise EOpcCoreError.Create(cekInvariantViolation, 'cmark returned no document tree');
  try
    Headings := nil;
    Node := cmark_node_first_child(Root);
    FirstBlockLine := 0;
    FirstHeadingLine := 0;
    LastBlockEndLine := 0;
    while Node <> nil do begin
      if FirstBlockLine = 0 then FirstBlockLine := cmark_node_get_start_line(Node);
      LastBlockEndLine := cmark_node_get_end_line(Node);
      if cmark_node_get_type(Node) = CMarkNodeHeading then begin
        if FirstHeadingLine = 0 then FirstHeadingLine := cmark_node_get_start_line(Node);
        AddHeading(Headings, Node);
      end;
      Node := cmark_node_next(Node);
    end;
  finally
    cmark_node_free(Root);
  end;

  Starts := LineStarts(Text);
  Ordinal := 0;
  if FirstBlockLine > 0 then begin
    if (FirstHeadingLine = 0) or (FirstBlockLine < FirstHeadingLine) then begin
      StartLine := BodyStartLine;
      if FirstHeadingLine > 0 then EndLine := FirstHeadingLine - 1
      else EndLine := LastBlockEndLine;
      StartByte := ByteAtLine(Starts, StartLine, Length(Text));
      if FirstHeadingLine > 0 then
        EndByte := ByteAtLine(Starts, EndLine + 1, Length(Text))
      else EndByte := Length(Text) + 1;
      AppendChunk(ASourceID, AChunkPolicy,
        Copy(Text, StartByte, EndByte - StartByte), StartLine, EndLine,
        nil, Ordinal, AFrontMatterStatus, AFrontMatter, AChunks);
      Inc(Ordinal);
    end;
  end;
  SetLength(HeadingPath, 0);
  for HeadingIndex := 0 to High(Headings) do begin
    Level := Headings[HeadingIndex].Level;
    PathCount := Level - 1;
    if PathCount > Length(HeadingPath) then PathCount := Length(HeadingPath);
    SetLength(HeadingPath, PathCount + 1);
    HeadingPath[PathCount] := Headings[HeadingIndex].Title;
    StartLine := Headings[HeadingIndex].Line;
    if HeadingIndex < High(Headings) then
      EndLine := Headings[HeadingIndex + 1].Line - 1
    else
      EndLine := LastBlockEndLine;
    if EndLine < StartLine then EndLine := StartLine;
    StartByte := ByteAtLine(Starts, StartLine, Length(Text));
    if HeadingIndex < High(Headings) then
      EndByte := ByteAtLine(Starts, EndLine + 1, Length(Text))
    else EndByte := Length(Text) + 1;
    AppendChunk(ASourceID, AChunkPolicy,
      Copy(Text, StartByte, EndByte - StartByte), StartLine, EndLine,
      HeadingPath, Ordinal, AFrontMatterStatus, AFrontMatter, AChunks);
    Inc(Ordinal);
  end;
end;

end.
