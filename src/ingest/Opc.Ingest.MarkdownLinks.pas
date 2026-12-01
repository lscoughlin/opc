{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: markdown_references
notes:
  - CommonMark link nodes provide destinations after reference resolution
  - image subtrees and front matter do not produce document references
---
}
unit Opc.Ingest.MarkdownLinks;

{$mode delphi}{$H+}
{$linklib cmark}

interface

type
  TExtractedMarkdownLink = record
    Target: UTF8String;
    LabelText: UTF8String;
    Line: QWord;
  end;
  TExtractedMarkdownLinkArray = array of TExtractedMarkdownLink;

function ExtractMarkdownLinks(const ASourceText: UTF8String):
  TExtractedMarkdownLinkArray;

implementation

uses
  SysUtils, Opc.Core.Errors, Opc.Core.Utf8, Opc.Text.Unicode;

type
  TCmarkParser = Pointer;
  PCmarkNode = Pointer;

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
function cmark_node_get_url(ANode: PCmarkNode): PAnsiChar; cdecl; external 'cmark';
function cmark_node_get_start_line(ANode: PCmarkNode): LongInt; cdecl; external 'cmark';

const
  CMarkNodeText = 11;
  CMarkNodeSoftBreak = 12;
  CMarkNodeLineBreak = 13;
  CMarkNodeCode = 14;
  CMarkNodeHtmlInline = 15;
  CMarkNodeLink = 19;
  CMarkNodeImage = 20;
  CMarkOptionSourcePos = 1 shl 1;

function InlineText(ANode: PCmarkNode): UTF8String;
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
  if Kind = CMarkNodeImage then Exit;
  Child := cmark_node_first_child(ANode);
  while Child <> nil do begin
    Result := Result + InlineText(Child);
    Child := cmark_node_next(Child);
  end;
end;

procedure AddLink(ANode: PCmarkNode; var ALinks: TExtractedMarkdownLinkArray);
var
  Url: PAnsiChar;
  Count, Line: SizeInt;
begin
  Url := cmark_node_get_url(ANode);
  if Url = nil then Exit;
  Count := Length(ALinks);
  SetLength(ALinks, Count + 1);
  ALinks[Count].Target := UTF8String(Url);
  ALinks[Count].LabelText := InlineText(ANode);
  Line := cmark_node_get_start_line(ANode);
  if Line < 1 then Line := 1;
  ALinks[Count].Line := Line;
end;

procedure WalkNodes(ANode: PCmarkNode; var ALinks: TExtractedMarkdownLinkArray);
var
  Child: PCmarkNode;
  Kind: LongInt;
begin
  Kind := cmark_node_get_type(ANode);
  if Kind = CMarkNodeImage then Exit;
  if Kind = CMarkNodeLink then AddLink(ANode, ALinks);
  Child := cmark_node_first_child(ANode);
  while Child <> nil do begin
    WalkNodes(Child, ALinks);
    Child := cmark_node_next(Child);
  end;
end;

function FrontMatterEnd(const AText: UTF8String): SizeInt;
var
  StartAt, EndAt: SizeInt;
begin
  Result := 1;
  EndAt := 1;
  while (EndAt <= Length(AText)) and (AText[EndAt] <> #10) do Inc(EndAt);
  if Copy(AText, 1, EndAt - 1) <> '---' then Exit;
  if EndAt <= Length(AText) then StartAt := EndAt + 1 else StartAt := EndAt;
  while StartAt <= Length(AText) do begin
    EndAt := StartAt;
    while (EndAt <= Length(AText)) and (AText[EndAt] <> #10) do Inc(EndAt);
    if Copy(AText, StartAt, EndAt - StartAt) = '---' then begin
      if EndAt <= Length(AText) then Result := EndAt + 1
      else Result := EndAt;
      Exit;
    end;
    if EndAt <= Length(AText) then StartAt := EndAt + 1
    else StartAt := EndAt;
  end;
  Result := Length(AText) + 1;
end;

function ExtractMarkdownLinks(const ASourceText: UTF8String):
  TExtractedMarkdownLinkArray;
var
  Text, AstText: UTF8String;
  FrontEnd, I: SizeInt;
  Parser: TCmarkParser;
  Root: PCmarkNode;
begin
  Result := nil;
  RequireValidUtf8(ASourceText, 'Markdown source');
  Text := NormalizeDocumentText(ASourceText);
  AstText := Text;
  if (Copy(AstText, 1, 3) = '---') and
     ((Length(AstText) = 3) or (AstText[4] = #10)) then begin
    FrontEnd := FrontMatterEnd(AstText);
    for I := 1 to FrontEnd - 1 do
      if AstText[I] <> #10 then AstText[I] := ' ';
  end;
  Parser := cmark_parser_new(CMarkOptionSourcePos);
  if Parser = nil then
    raise EOpcCoreError.Create(cekInvariantViolation, 'cmark parser allocation failed');
  try
    if AstText <> '' then cmark_parser_feed(Parser, PAnsiChar(AstText), Length(AstText));
    Root := cmark_parser_finish(Parser);
  finally
    cmark_parser_free(Parser);
  end;
  if Root = nil then
    raise EOpcCoreError.Create(cekInvariantViolation, 'cmark returned no document tree');
  try
    WalkNodes(Root, Result);
  finally
    cmark_node_free(Root);
  end;
end;

end.
