{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: logical_paths
notes:
  - this normalizes root-relative document names without filesystem access
---
}
unit Opc.Core.Paths;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

function NormalizeDocumentName(const ARawName: UTF8String;
  out AIsDirectory: Boolean): UTF8String; overload;
function NormalizeDocumentName(const ARawName: UTF8String): UTF8String; overload;
procedure RequireCanonicalDocumentName(const AName: UTF8String);

implementation

uses
  SysUtils, Opc.Core.Errors, Opc.Core.Utf8;

function HexValue(AChar: AnsiChar): Integer; inline;
begin
  case AChar of
    '0'..'9': Result := Ord(AChar) - Ord('0');
    'a'..'f': Result := Ord(AChar) - Ord('a') + 10;
    'A'..'F': Result := Ord(AChar) - Ord('A') + 10;
  else
    Result := -1;
  end;
end;

function DecodePercentOnce(const AValue: UTF8String): UTF8String;
var
  I: SizeInt;
  HiNibble, LoNibble: Integer;
  B: Byte;
begin
  Result := '';
  I := 1;
  while I <= Length(AValue) do begin
    if AValue[I] = '%' then begin
      if I + 2 > Length(AValue) then
        raise EOpcCoreError.Create(cekInvalidName, 'Document name has an incomplete percent escape');
      HiNibble := HexValue(AValue[I + 1]);
      LoNibble := HexValue(AValue[I + 2]);
      if (HiNibble < 0) or (LoNibble < 0) then
        raise EOpcCoreError.Create(cekInvalidName, 'Document name has an invalid percent escape');
      B := Byte((HiNibble shl 4) or LoNibble);
      Result := Result + AnsiChar(B);
      Inc(I, 3);
    end else begin
      Result := Result + AValue[I];
      Inc(I);
    end;
  end;
  try
    RequireValidUtf8(Result, 'Percent-decoded document name');
  except
    on E: EOpcCoreError do
      raise EOpcCoreError.Create(cekInvalidName, 'Percent escapes do not form valid UTF-8');
  end;
end;

procedure RequireSafeNameBytes(const AName: UTF8String);
var
  I: SizeInt;
begin
  for I := 1 to Length(AName) do
    if (AName[I] = '\') or (AName[I] = '?') or (AName[I] = #0) then
      raise EOpcCoreError.Create(cekInvalidName, 'Document name contains a forbidden byte');
end;

function NormalizeDocumentName(const ARawName: UTF8String;
  out AIsDirectory: Boolean): UTF8String;
var
  Decoded, Component: UTF8String;
  Parts: array of UTF8String;
  StartAt, SlashAt, Count: SizeInt;
  TrailingSlash: Boolean;
begin
  if Length(ARawName) = 0 then
    raise EOpcCoreError.Create(cekInvalidName, 'Document name is empty');
  try
    RequireValidUtf8(ARawName, 'Document name');
  except
    on E: EOpcCoreError do
      raise EOpcCoreError.Create(cekInvalidName, 'Document name is not valid UTF-8');
  end;
  RequireSafeNameBytes(ARawName);
  if (Length(ARawName) > 1) and (ARawName[1] = '/') and (ARawName[2] = '/') then
    raise EOpcCoreError.Create(cekInvalidName, 'Document name has repeated leading slashes');

  Decoded := DecodePercentOnce(ARawName);
  RequireSafeNameBytes(Decoded);
  if (Length(Decoded) > 1) and (Decoded[1] = '/') and (Decoded[2] = '/') then
    raise EOpcCoreError.Create(cekInvalidName, 'Document name has repeated decoded leading slashes');

  TrailingSlash := Decoded[Length(Decoded)] = '/';
  if Decoded[1] = '/' then Delete(Decoded, 1, 1);
  AIsDirectory := TrailingSlash;
  SetLength(Parts, 0);
  StartAt := 1;
  Count := 0;
  while StartAt <= Length(Decoded) + 1 do begin
    SlashAt := Pos('/', Copy(Decoded, StartAt, MaxInt));
    if SlashAt = 0 then begin
      Component := Copy(Decoded, StartAt, MaxInt);
      StartAt := Length(Decoded) + 2;
    end else begin
      Component := Copy(Decoded, StartAt, SlashAt - 1);
      Inc(StartAt, SlashAt);
    end;
    if (Component = '') or (Component = '.') then Continue;
    if Component = '..' then begin
      if Count = 0 then
        raise EOpcCoreError.Create(cekInvalidName, 'Document name escapes the logical root');
      Dec(Count);
      SetLength(Parts, Count);
      Continue;
    end;
    SetLength(Parts, Count + 1);
    Parts[Count] := Component;
    Inc(Count);
  end;

  if Count = 0 then begin
    if not TrailingSlash then
      raise EOpcCoreError.Create(cekInvalidName, 'Document name normalizes to an empty file name');
    Result := '/';
    AIsDirectory := True;
    Exit;
  end;

  Result := '';
  for StartAt := 0 to Count - 1 do begin
    if StartAt > 0 then Result := Result + '/';
    Result := Result + Parts[StartAt];
  end;
  if TrailingSlash then Result := Result + '/';
end;

function NormalizeDocumentName(const ARawName: UTF8String): UTF8String; overload;
var
  IsDirectory: Boolean;
begin
  Result := NormalizeDocumentName(ARawName, IsDirectory);
end;

procedure RequireCanonicalDocumentName(const AName: UTF8String);
var
  I, ComponentStart: SizeInt;
  Component: UTF8String;
begin
  if AName = '' then
    raise EOpcCoreError.Create(cekInvalidName, 'Canonical document name is empty');
  try
    RequireValidUtf8(AName, 'Canonical document name');
  except
    on E: EOpcCoreError do
      raise EOpcCoreError.Create(cekInvalidName, 'Canonical document name is not valid UTF-8');
  end;
  RequireSafeNameBytes(AName);
  if AName = '/' then Exit;
  if (AName[1] = '/') or (AName[Length(AName)] = '/') then
    raise EOpcCoreError.Create(cekInvalidName, 'Canonical file name has an invalid slash');
  ComponentStart := 1;
  for I := 1 to Length(AName) + 1 do
    if (I > Length(AName)) or (AName[I] = '/') then begin
      Component := Copy(AName, ComponentStart, I - ComponentStart);
      if (Component = '') or (Component = '.') or (Component = '..') then
        raise EOpcCoreError.Create(cekInvalidName, 'Canonical name has an invalid component');
      ComponentStart := I + 1;
    end;
end;

end.
