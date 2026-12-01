{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: front_matter
notes:
  - this distinguishes absent valid and invalid document metadata
---
}
unit Opc.Ingest.FrontMatter;

{$mode delphi}{$H+}

interface

uses
  Opc.Core.Types, Opc.Core.Json;

procedure ParseDocumentFrontMatter(const AText: UTF8String;
  out AStatus: TOpcFrontMatterStatus; out AFrontMatter: IOpcJsonValue;
  out ABody: UTF8String; out ADiagnostic: TOpcOptionalString);

implementation

uses
  SysUtils, Opc.Core.Errors, Opc.Text.Unicode, Opc.Ingest.Yaml;

function HasLine(const AText: UTF8String; AStart: SizeInt;
  out AEnd, ANext: SizeInt): Boolean;
begin
  if AStart > Length(AText) then begin
    AEnd := AStart - 1;
    ANext := AStart;
    Exit(False);
  end;
  AEnd := AStart;
  while (AEnd <= Length(AText)) and (AText[AEnd] <> #10) do Inc(AEnd);
  if AEnd <= Length(AText) then ANext := AEnd + 1
  else ANext := AEnd;
  Result := True;
end;

function IsYamlWhitespaceOnly(const AText: UTF8String): Boolean;
var
  I: SizeInt;
begin
  for I := 1 to Length(AText) do
    if not (AText[I] in [' ', #9, #10, #13]) then Exit(False);
  Result := True;
end;

procedure ParseDocumentFrontMatter(const AText: UTF8String;
  out AStatus: TOpcFrontMatterStatus; out AFrontMatter: IOpcJsonValue;
  out ABody: UTF8String; out ADiagnostic: TOpcOptionalString);
var
  Text, LineText, YamlText: UTF8String;
  LineStart, LineEnd, NextLine, ClosingEnd, ClosingNext: SizeInt;
  FoundClosing: Boolean;
begin
  Text := NormalizeDocumentText(AText);
  AStatus := fmsAbsent;
  AFrontMatter := nil;
  ABody := Text;
  ADiagnostic := TOpcOptionalString.None;
  if not HasLine(Text, 1, LineEnd, NextLine) then Exit;
  LineText := Copy(Text, 1, LineEnd - 1);
  if LineText <> '---' then Exit;

  LineStart := NextLine;
  FoundClosing := False;
  while HasLine(Text, LineStart, ClosingEnd, ClosingNext) do begin
    LineText := Copy(Text, LineStart, ClosingEnd - LineStart);
    if LineText = '---' then begin
      FoundClosing := True;
      Break;
    end;
    LineStart := ClosingNext;
  end;
  if not FoundClosing then begin
    AStatus := fmsInvalid;
    ADiagnostic := TOpcOptionalString.Some('Front matter has no closing delimiter');
    Exit;
  end;
  YamlText := Copy(Text, NextLine, LineStart - NextLine);
  ABody := Copy(Text, ClosingNext, MaxInt);
  try
    if IsYamlWhitespaceOnly(YamlText) then
      AFrontMatter := ParseYamlMapping('{}')
    else
      AFrontMatter := ParseYamlMapping(YamlText);
    AStatus := fmsPresent;
  except
    on E: Exception do begin
      AStatus := fmsInvalid;
      AFrontMatter := nil;
      ADiagnostic := TOpcOptionalString.Some(UTF8String(E.Message));
    end;
  end;
end;

end.
