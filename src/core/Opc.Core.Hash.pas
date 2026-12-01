{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: sha256_identity
notes:
  - this uses the Free Pascal fcl-hash SHA-256 implementation
  - chunk and passage text inputs must already use NFC and LF line endings
---
}
unit Opc.Core.Hash;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  Classes, SysUtils, Opc.Core.Types, Opc.Core.Cancellation;

type
  TSha256Bytes = array[0..31] of Byte;

function Sha256Bytes(const AData: TBytes): TSha256Bytes;
function Sha256Stream(AStream: TStream; const ACancellation: IOpcCancellationToken = nil;
  AMaximumBytes: QWord = High(QWord)): TSha256Bytes;
function Sha256Utf8(const AText: UTF8String): TSha256Bytes;
function DigestToHex(const ADigest: TSha256Bytes): UTF8String;
function TryHexToDigest(const AHex: UTF8String; out ADigest: TSha256Bytes): Boolean;
function ComputeSourceID(const ACanonicalName: UTF8String; const ASourceBytes: TBytes): UTF8String;
function ComputeChunkID(const ASourceID, AChunkPolicy: UTF8String;
  const AHeadingPath: TOpcStringArray; ALineStart, AOrdinal: QWord;
  const ANormalizedText: UTF8String): UTF8String;
function ComputePassageID(const AChunkID: UTF8String; AOrdinal: QWord;
  const ANormalizedText: UTF8String): TOpcPassageID;

implementation

uses
  fpsha256, fpjson, Opc.Core.Errors, Opc.Core.Json,
  Opc.Core.Paths, Opc.Core.Utf8;

function BytesFromUtf8(const AText: UTF8String): TBytes;
var
  I: SizeInt;
begin
  Result := nil;
  RequireValidUtf8(AText, 'Hash input');
  SetLength(Result, Length(AText));
  for I := 1 to Length(AText) do Result[I - 1] := Byte(Ord(AText[I]));
end;

procedure AppendBytes(var ADest: TBytes; const ASource: TBytes);
var
  OldLength, I: SizeInt;
begin
  OldLength := Length(ADest);
  if Length(ASource) > High(SizeInt) - OldLength then
    raise EOpcCoreError.Create(cekArithmeticOverflow, 'Hash input is too large');
  SetLength(ADest, OldLength + Length(ASource));
  for I := 0 to High(ASource) do ADest[OldLength + I] := ASource[I];
end;

procedure AppendUtf8(var ADest: TBytes; const AText: UTF8String);
begin
  AppendBytes(ADest, BytesFromUtf8(AText));
end;

function Sha256Bytes(const AData: TBytes): TSha256Bytes;
var
  Digest: TBytes;
  I: SizeInt;
begin
  TSHA256.DigestBytes(AData, Digest);
  if Length(Digest) <> SizeOf(Result) then
    raise EOpcCoreError.Create(cekInvariantViolation, 'FPC SHA-256 returned an invalid digest length');
  for I := 0 to High(Result) do Result[I] := Digest[I];
end;

function Sha256Stream(AStream: TStream; const ACancellation: IOpcCancellationToken;
  AMaximumBytes: QWord): TSha256Bytes;
var
  State: TSHA256;
  Buffer: array[0..65535] of Byte;
  Count: LongInt;
  Total: QWord;
begin
  if AStream=nil then
    raise EOpcCoreError.Create(cekInvalidArgument, 'Hash stream is required');
  State.Init; Total := 0;
  repeat
    if ACancellation<>nil then ACancellation.ThrowIfCancelled;
    Count := AStream.Read(Buffer,SizeOf(Buffer));
    if ACancellation<>nil then ACancellation.ThrowIfCancelled;
    if Count<0 then raise EReadError.Create('Hash stream returned a negative byte count');
    if Count=0 then Break;
    if QWord(Count)>AMaximumBytes-Total then
      raise EOpcServiceError.Create(secResourceLimitExceeded,'Hash stream exceeds its byte limit');
    Inc(Total,QWord(Count));
    State.Update(@Buffer[0],LongWord(Count));
  until False;
  State.Final;
  Move(State.Digest,Result,SizeOf(Result));
end;

function Sha256Utf8(const AText: UTF8String): TSha256Bytes;
begin
  Result := Sha256Bytes(BytesFromUtf8(AText));
end;

function DigestToHex(const ADigest: TSha256Bytes): UTF8String;
const
  HexDigits: array[0..15] of AnsiChar = '0123456789abcdef';
var
  I: SizeInt;
begin
  Result := '';
  SetLength(Result, SizeOf(ADigest) * 2);
  for I := 0 to High(ADigest) do begin
    Result[I * 2 + 1] := HexDigits[ADigest[I] shr 4];
    Result[I * 2 + 2] := HexDigits[ADigest[I] and $0F];
  end;
end;

function HexValue(AChar: AnsiChar): Integer; inline;
begin
  case AChar of
    '0'..'9': Result := Ord(AChar) - Ord('0');
    'a'..'f': Result := Ord(AChar) - Ord('a') + 10;
  else
    Result := -1;
  end;
end;

function TryHexToDigest(const AHex: UTF8String; out ADigest: TSha256Bytes): Boolean;
var
  I, HiNibble, LoNibble: SizeInt;
begin
  FillChar(ADigest, SizeOf(ADigest), 0);
  if Length(AHex) <> 64 then Exit(False);
  for I := 0 to 31 do begin
    HiNibble := HexValue(AHex[I * 2 + 1]);
    LoNibble := HexValue(AHex[I * 2 + 2]);
    if (HiNibble < 0) or (LoNibble < 0) then Exit(False);
    ADigest[I] := Byte((HiNibble shl 4) or LoNibble);
  end;
  Result := True;
end;

function ComputeSourceID(const ACanonicalName: UTF8String; const ASourceBytes: TBytes): UTF8String;
var
  RawDigest, ResultDigest: TSha256Bytes;
  Preimage: TBytes;
begin
  RequireCanonicalDocumentName(ACanonicalName);
  RawDigest := Sha256Bytes(ASourceBytes);
  Preimage := BytesFromUtf8('opc.source/1'#0);
  AppendUtf8(Preimage, ACanonicalName);
  AppendBytes(Preimage, [0]);
  SetLength(Preimage, Length(Preimage) + SizeOf(RawDigest));
  Move(RawDigest[0], Preimage[Length(Preimage) - SizeOf(RawDigest)], SizeOf(RawDigest));
  ResultDigest := Sha256Bytes(Preimage);
  Result := DigestToHex(ResultDigest);
end;

function QWordJson(AValue: QWord): TJSONData;
begin
  if AValue > QWord(9007199254740991) then
    raise EOpcCoreError.Create(cekUnsupportedCanonicalValue, 'Identity integer is outside the I-JSON safe range');
  Result := TJSONInt64Number.Create(Int64(AValue));
end;

function StructuralPositionJson(const AHeadingPath: TOpcStringArray;
  ALineStart, AOrdinal: QWord): TJSONData;
var
  Obj: TJSONObject;
  Path: TJSONArray;
  I: SizeInt;
begin
  Obj := TJSONObject.Create;
  try
    Path := TJSONArray.Create;
    for I := 0 to High(AHeadingPath) do Path.Add(UTF8String(AHeadingPath[I]));
    Obj.Add('heading_path', Path);
    Obj.Add('line_start', QWordJson(ALineStart));
    Obj.Add('ordinal', QWordJson(AOrdinal));
    Result := Obj;
  except
    Obj.Free;
    raise;
  end;
end;

function ComputeChunkID(const ASourceID, AChunkPolicy: UTF8String;
  const AHeadingPath: TOpcStringArray; ALineStart, AOrdinal: QWord;
  const ANormalizedText: UTF8String): UTF8String;
var
  SourceDigest, TextDigest, ResultDigest: TSha256Bytes;
  PositionData: TJSONData;
  PositionBytes: UTF8String;
  Preimage, DigestBytes: TBytes;
  I: SizeInt;
begin
  if not TryHexToDigest(ASourceID, SourceDigest) then
    raise EOpcCoreError.Create(cekInvalidDigest, 'Source ID must be 64 lower-case hexadecimal characters');
  if (AChunkPolicy = '') or (Pos(#0, AChunkPolicy) > 0) then
    raise EOpcCoreError.Create(cekInvalidArgument, 'Chunk policy ID is empty or contains NUL');
  RequireValidUtf8(ANormalizedText, 'Normalized chunk text');
  if Pos(#13, ANormalizedText) > 0 then
    raise EOpcCoreError.Create(cekInvalidArgument, 'Normalized chunk text must use LF line endings');
  for I := 0 to High(AHeadingPath) do RequireValidUtf8(AHeadingPath[I], 'Heading');
  PositionData := StructuralPositionJson(AHeadingPath, ALineStart, AOrdinal);
  try
    PositionBytes := CanonicalJsonUtf8(PositionData);
  finally
    PositionData.Free;
  end;
  TextDigest := Sha256Utf8(ANormalizedText);
  Preimage := BytesFromUtf8('opc.chunk/1'#0);
  AppendUtf8(Preimage, ASourceID);
  AppendBytes(Preimage, [0]);
  AppendUtf8(Preimage, AChunkPolicy);
  AppendBytes(Preimage, [0]);
  AppendUtf8(Preimage, PositionBytes);
  AppendBytes(Preimage, [0]);
  SetLength(DigestBytes, SizeOf(TextDigest));
  for I := 0 to High(TextDigest) do DigestBytes[I] := TextDigest[I];
  AppendBytes(Preimage, DigestBytes);
  ResultDigest := Sha256Bytes(Preimage);
  Result := DigestToHex(ResultDigest);
end;

function ComputePassageID(const AChunkID: UTF8String; AOrdinal: QWord;
  const ANormalizedText: UTF8String): TOpcPassageID;
var
  ChunkDigest, TextDigest, ResultDigest: TSha256Bytes;
  Preimage, DigestBytes: TBytes;
  I: SizeInt;
begin
  if not TryHexToDigest(AChunkID, ChunkDigest) then
    raise EOpcCoreError.Create(cekInvalidDigest, 'Chunk ID must be 64 lower-case hexadecimal characters');
  RequireValidUtf8(ANormalizedText, 'Normalized passage text');
  if Pos(#13, ANormalizedText) > 0 then
    raise EOpcCoreError.Create(cekInvalidArgument, 'Normalized passage text must use LF line endings');
  TextDigest := Sha256Utf8(ANormalizedText);
  Preimage := BytesFromUtf8('opc.passage/1'#0);
  AppendUtf8(Preimage, AChunkID);
  AppendBytes(Preimage, [0]);
  AppendUtf8(Preimage, UTF8String(UIntToStr(AOrdinal)));
  AppendBytes(Preimage, [0]);
  SetLength(DigestBytes, SizeOf(TextDigest));
  for I := 0 to High(TextDigest) do DigestBytes[I] := TextDigest[I];
  AppendBytes(Preimage, DigestBytes);
  ResultDigest := Sha256Bytes(Preimage);
  Result := 0;
  for I := 0 to 7 do Result := (Result shl 8) or ResultDigest[I];
  Result := Result and QWord($7FFFFFFFFFFFFFFF);
end;

end.
