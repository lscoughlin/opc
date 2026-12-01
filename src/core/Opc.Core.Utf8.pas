{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: utf8
notes:
  - this validates UTF-8 without replacing invalid bytes
---
}
unit Opc.Core.Utf8;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  Opc.Core.Errors;

type
  TUInt16Array = array of Word;

function IsValidUtf8(const AText: UTF8String): Boolean;
procedure RequireValidUtf8(const AText: UTF8String; const AContext: string);
function Utf8CodePointCount(const AText: UTF8String): QWord;
function Utf8ToUtf16Units(const AText: UTF8String): TUInt16Array;

implementation

function ByteAt(const AText: UTF8String; AIndex: SizeInt): Byte; inline;
begin
  Result := Byte(Ord(AText[AIndex]));
end;

function DecodeNext(const AText: UTF8String; var AIndex: SizeInt; out ACodePoint: Cardinal): Boolean;
var
  B0, B1, B2, B3: Byte;
  Remaining: SizeInt;
begin
  Result := False;
  Remaining := Length(AText) - AIndex + 1;
  if Remaining <= 0 then Exit;
  B0 := ByteAt(AText, AIndex);
  if B0 <= $7F then begin
    ACodePoint := B0;
    Inc(AIndex);
    Exit(True);
  end;
  if (B0 >= $C2) and (B0 <= $DF) then begin
    if Remaining < 2 then Exit;
    B1 := ByteAt(AText, AIndex + 1);
    if (B1 and $C0) <> $80 then Exit;
    ACodePoint := (Cardinal(B0 and $1F) shl 6) or Cardinal(B1 and $3F);
    Inc(AIndex, 2);
    Exit(True);
  end;
  if (B0 >= $E0) and (B0 <= $EF) then begin
    if Remaining < 3 then Exit;
    B1 := ByteAt(AText, AIndex + 1);
    B2 := ByteAt(AText, AIndex + 2);
    if ((B1 and $C0) <> $80) or ((B2 and $C0) <> $80) then Exit;
    if (B0 = $E0) and (B1 < $A0) then Exit;
    if (B0 = $ED) and (B1 >= $A0) then Exit;
    ACodePoint := (Cardinal(B0 and $0F) shl 12) or
      (Cardinal(B1 and $3F) shl 6) or Cardinal(B2 and $3F);
    Inc(AIndex, 3);
    Exit(True);
  end;
  if (B0 >= $F0) and (B0 <= $F4) then begin
    if Remaining < 4 then Exit;
    B1 := ByteAt(AText, AIndex + 1);
    B2 := ByteAt(AText, AIndex + 2);
    B3 := ByteAt(AText, AIndex + 3);
    if ((B1 and $C0) <> $80) or ((B2 and $C0) <> $80) or
       ((B3 and $C0) <> $80) then Exit;
    if (B0 = $F0) and (B1 < $90) then Exit;
    if (B0 = $F4) and (B1 > $8F) then Exit;
    ACodePoint := (Cardinal(B0 and $07) shl 18) or
      (Cardinal(B1 and $3F) shl 12) or (Cardinal(B2 and $3F) shl 6) or
      Cardinal(B3 and $3F);
    Inc(AIndex, 4);
    Exit(True);
  end;
end;

function IsValidUtf8(const AText: UTF8String): Boolean;
var
  I: SizeInt;
  CodePoint: Cardinal;
begin
  I := 1;
  while I <= Length(AText) do
    if not DecodeNext(AText, I, CodePoint) then Exit(False);
  Result := True;
end;

procedure RequireValidUtf8(const AText: UTF8String; const AContext: string);
begin
  if not IsValidUtf8(AText) then
    raise EOpcCoreError.Create(cekInvalidUtf8, AContext + ' is not valid UTF-8');
end;

function Utf8CodePointCount(const AText: UTF8String): QWord;
var
  I: SizeInt;
  CodePoint: Cardinal;
begin
  RequireValidUtf8(AText, 'Text');
  Result := 0;
  I := 1;
  while I <= Length(AText) do begin
    if not DecodeNext(AText, I, CodePoint) then
      raise EOpcCoreError.Create(cekInvariantViolation, 'UTF-8 decoder rejected validated input');
    Inc(Result);
  end;
end;

function Utf8ToUtf16Units(const AText: UTF8String): TUInt16Array;
var
  I: SizeInt;
  CodePoint: Cardinal;
  HighSurrogate: Word;
begin
  RequireValidUtf8(AText, 'Text');
  Result := nil;
  SetLength(Result, 0);
  I := 1;
  while I <= Length(AText) do begin
    if not DecodeNext(AText, I, CodePoint) then
      raise EOpcCoreError.Create(cekInvariantViolation, 'UTF-8 decoder rejected validated input');
    if CodePoint <= $FFFF then begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Word(CodePoint);
    end else begin
      CodePoint := CodePoint - $10000;
      HighSurrogate := Word($D800 + (CodePoint shr 10));
      SetLength(Result, Length(Result) + 2);
      Result[High(Result) - 1] := HighSurrogate;
      Result[High(Result)] := Word($DC00 + (CodePoint and $3FF));
    end;
  end;
end;

end.
