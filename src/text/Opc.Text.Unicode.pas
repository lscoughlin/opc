{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: unicode_text
notes:
  - this uses pinned utf8proc Unicode 18.0.0 data
  - document text uses LF normalization followed by NFC
---
}
unit Opc.Text.Unicode;

{$mode delphi}{$H+}
{$linklib utf8proc}

interface

type
  TTokenProjectionScalar = record
    CodePoint: Cardinal;
    SourceByteStart: QWord;
    SourceByteEnd: QWord;
  end;
  TTokenProjectionScalarArray = array of TTokenProjectionScalar;

  TOpcUnicodeCategory = (
    oucUnassigned,
    oucUppercaseLetter,
    oucLowercaseLetter,
    oucTitlecaseLetter,
    oucModifierLetter,
    oucOtherLetter,
    oucNonspacingMark,
    oucSpacingCombiningMark,
    oucEnclosingMark,
    oucDecimalNumber,
    oucLetterNumber,
    oucOtherNumber,
    oucConnectorPunctuation,
    oucDashPunctuation,
    oucOpenPunctuation,
    oucClosePunctuation,
    oucInitialPunctuation,
    oucFinalPunctuation,
    oucOtherPunctuation,
    oucMathSymbol,
    oucCurrencySymbol,
    oucModifierSymbol,
    oucOtherSymbol,
    oucSpaceSeparator,
    oucLineSeparator,
    oucParagraphSeparator,
    oucControl,
    oucFormat,
    oucSurrogate,
    oucPrivateUse
  );

function NormalizeNFC(const AText: UTF8String): UTF8String;
function NormalizeNFD(const AText: UTF8String): UTF8String;
function NormalizeDocumentText(const AText: UTF8String): UTF8String;
function UnicodeCategory(ACodePoint: Cardinal): TOpcUnicodeCategory;
function UnicodeSimpleLowercase(ACodePoint: Cardinal): Cardinal;
function UnicodeLowercase(const AText: UTF8String): UTF8String;
function ProjectTokenizerText(const AText: UTF8String; ACleanText,
  ADoLowerCase, AStripAccents: Boolean; out AProjectedText: UTF8String;
  out AScalars: TTokenProjectionScalarArray): Boolean;
function UnicodeIsCased(ACodePoint: Cardinal): Boolean;
function UnicodeIsCaseIgnorable(ACodePoint: Cardinal): Boolean;
function UnicodeIsWhitespace(ACodePoint: Cardinal): Boolean;
function UnicodeIsControl(ACodePoint: Cardinal): Boolean;
function UnicodeIsCJK(ACodePoint: Cardinal): Boolean;
function UnicodeVersion: UTF8String;

implementation

uses
  SysUtils, Opc.Core.Errors, Opc.Core.Utf8,
  Opc.Text.CaseProperties, Opc.Text.SpecialCasing;

type
  PByteArray = ^TByteArray;
  TByteArray = array[0..0] of Byte;
  PPUtf8ProcByte = ^PUtf8ProcByte;
  PUtf8ProcByte = ^Byte;

function Utf8ProcMap(ASource: PByte; ALength: SizeInt;
  out ADestination: PUtf8ProcByte; AOptions: Cardinal): SizeInt; cdecl;
  external 'utf8proc' name 'utf8proc_map';
procedure Utf8ProcFree(APointer: PUtf8ProcByte); cdecl;
  external 'utf8proc' name 'utf8proc_free';
function Utf8ProcIterate(ASource: PByte; ALength: SizeInt;
  out ACodePoint: LongInt): SizeInt; cdecl;
  external 'utf8proc' name 'utf8proc_iterate';
function Utf8ProcEncodeChar(ACodePoint: LongInt; ADestination: PByte): SizeInt;
  cdecl; external 'utf8proc' name 'utf8proc_encode_char';
function Utf8ProcToLower(ACodePoint: LongInt): LongInt; cdecl;
  external 'utf8proc' name 'utf8proc_tolower';
function Utf8ProcToUpper(ACodePoint: LongInt): LongInt; cdecl;
  external 'utf8proc' name 'utf8proc_toupper';
function Utf8ProcIsLower(ACodePoint: LongInt): LongInt; cdecl;
  external 'utf8proc' name 'utf8proc_islower';
function Utf8ProcIsUpper(ACodePoint: LongInt): LongInt; cdecl;
  external 'utf8proc' name 'utf8proc_isupper';
function Utf8ProcCategory(ACodePoint: LongInt): LongInt; cdecl;
  external 'utf8proc' name 'utf8proc_category';
function Utf8ProcCombiningClass(ACodePoint: LongInt): LongInt; cdecl;
  external 'utf8proc' name 'opc_utf8proc_combining_class';
function Utf8ProcDecomposeChar(ACodePoint: LongInt; ADestination: PLongInt;
  ACapacity: SizeInt; AOptions: Cardinal; var ALastBoundClass: LongInt): SizeInt;
  cdecl; external 'utf8proc' name 'utf8proc_decompose_char';

const
  CUtf8ProcCompose = $08;
  CUtf8ProcStable = $02;

type
  TCodePointArray = array of Cardinal;

function BytePointer(const AText: UTF8String): PByte;
begin
  if Length(AText) = 0 then Result := nil
  else Result := PByte(PAnsiChar(AText));
end;

function NormalizeUnicode(const AText: UTF8String; AOptions: Cardinal): UTF8String;
var
  Source: UTF8String;
  Destination: PUtf8ProcByte;
  NormalizedLength: SizeInt;
begin
  RequireValidUtf8(AText, 'NFC input');
  Source := AText;
  if Length(Source) = 0 then Source := #0;
  Destination := nil;
  NormalizedLength := Utf8ProcMap(BytePointer(Source), Length(AText),
    Destination, AOptions or CUtf8ProcStable);
  if NormalizedLength < 0 then
    raise EOpcCoreError.Create(cekInvalidUtf8, 'utf8proc rejected NFC input');
  try
    SetLength(Result, NormalizedLength);
    if NormalizedLength > 0 then
      Move(PByteArray(Destination)^[0], PAnsiChar(Result)^, NormalizedLength);
  finally
    Utf8ProcFree(Destination);
  end;
end;

function NormalizeNFC(const AText: UTF8String): UTF8String;
begin
  Result := NormalizeUnicode(AText, CUtf8ProcCompose);
end;

function NormalizeNFD(const AText: UTF8String): UTF8String;
begin
  Result := NormalizeUnicode(AText, $10);
end;

function NormalizeDocumentText(const AText: UTF8String): UTF8String;
var
  I, OutputLength: SizeInt;
begin
  RequireValidUtf8(AText, 'Document text');
  SetLength(Result, Length(AText));
  I := 1;
  OutputLength := 0;
  while I <= Length(AText) do begin
    Inc(OutputLength);
    if AText[I] = #13 then begin
      Result[OutputLength] := #10;
      if (I < Length(AText)) and (AText[I + 1] = #10) then Inc(I);
    end else
      Result[OutputLength] := AText[I];
    Inc(I);
  end;
  SetLength(Result, OutputLength);
  Result := NormalizeNFC(Result);
end;

function UnicodeCategory(ACodePoint: Cardinal): TOpcUnicodeCategory;
var
  CategoryValue: LongInt;
begin
  if ACodePoint > $10FFFF then
    raise EOpcCoreError.Create(cekInvalidArgument, 'Unicode code point is out of range');
  CategoryValue := Utf8ProcCategory(LongInt(ACodePoint));
  if (CategoryValue < Ord(Low(TOpcUnicodeCategory))) or
     (CategoryValue > Ord(High(TOpcUnicodeCategory))) then
    raise EOpcCoreError.Create(cekInvariantViolation, 'utf8proc returned an invalid category');
  Result := TOpcUnicodeCategory(CategoryValue);
end;

function UnicodeSimpleLowercase(ACodePoint: Cardinal): Cardinal;
begin
  if ACodePoint > $10FFFF then
    raise EOpcCoreError.Create(cekInvalidArgument, 'Unicode code point is out of range');
  Result := Cardinal(Utf8ProcToLower(LongInt(ACodePoint)));
end;

function UnicodeIsCased(ACodePoint: Cardinal): Boolean;
begin
  Result := IsUnicodeCased(ACodePoint);
end;

function UnicodeIsCaseIgnorable(ACodePoint: Cardinal): Boolean;
begin
  Result := IsUnicodeCaseIgnorable(ACodePoint);
end;

function UnicodeIsWhitespace(ACodePoint: Cardinal): Boolean;
begin
  Result := (ACodePoint = $09) or (ACodePoint = $0A) or (ACodePoint = $0D);
  if Result or (ACodePoint = $20) then Exit(True);
  Result := UnicodeCategory(ACodePoint) = oucSpaceSeparator;
end;

function UnicodeIsControl(ACodePoint: Cardinal): Boolean;
var
  CategoryValue: TOpcUnicodeCategory;
begin
  CategoryValue := UnicodeCategory(ACodePoint);
  Result := (CategoryValue = oucControl) or (CategoryValue = oucFormat);
  if Result and ((ACodePoint = $09) or (ACodePoint = $0A) or
     (ACodePoint = $0D)) then Result := False;
end;

function UnicodeIsCJK(ACodePoint: Cardinal): Boolean;
begin
  Result := ((ACodePoint >= $3400) and (ACodePoint <= $4DBF)) or
    ((ACodePoint >= $4E00) and (ACodePoint <= $9FFF)) or
    ((ACodePoint >= $F900) and (ACodePoint <= $FAFF)) or
    ((ACodePoint >= $20000) and (ACodePoint <= $2A6DF)) or
    ((ACodePoint >= $2A700) and (ACodePoint <= $2B73F)) or
    ((ACodePoint >= $2B740) and (ACodePoint <= $2B81F)) or
    ((ACodePoint >= $2B820) and (ACodePoint <= $2CEAF)) or
    ((ACodePoint >= $2CEB0) and (ACodePoint <= $2EBEF)) or
    ((ACodePoint >= $2EBF0) and (ACodePoint <= $2EE5F)) or
    ((ACodePoint >= $30000) and (ACodePoint <= $3134F)) or
    ((ACodePoint >= $31350) and (ACodePoint <= $323AF)) or
    ((ACodePoint >= $2F800) and (ACodePoint <= $2FA1F)) or
    ((ACodePoint >= $3040) and (ACodePoint <= $30FF)) or
    ((ACodePoint >= $31F0) and (ACodePoint <= $31FF)) or
    ((ACodePoint >= $AC00) and (ACodePoint <= $D7AF));
end;

function DecodeCodePoints(const AText: UTF8String): TCodePointArray;
var
  Position, Count, Consumed: SizeInt;
  CodePoint: LongInt;
begin
  RequireValidUtf8(AText, 'Unicode lowercase input');
  Result := nil;
  Position := 1;
  Count := 0;
  while Position <= Length(AText) do begin
    Consumed := Utf8ProcIterate(PByte(PAnsiChar(AText) + Position - 1),
      Length(AText) - Position + 1, CodePoint);
    if Consumed <= 0 then
      raise EOpcCoreError.Create(cekInvariantViolation, 'utf8proc rejected validated UTF-8');
    SetLength(Result, Count + 1);
    Result[Count] := Cardinal(CodePoint);
    Inc(Count);
    Inc(Position, Consumed);
  end;
end;

function IsFinalSigma(const ACodePoints: TCodePointArray; AIndex: SizeInt): Boolean;
var
  I: SizeInt;
begin
  I := AIndex - 1;
  while (I >= 0) and UnicodeIsCaseIgnorable(ACodePoints[I]) do Dec(I);
  if (I < 0) or not UnicodeIsCased(ACodePoints[I]) then Exit(False);
  I := AIndex + 1;
  while (I < Length(ACodePoints)) and UnicodeIsCaseIgnorable(ACodePoints[I]) do Inc(I);
  Result := (I >= Length(ACodePoints)) or not UnicodeIsCased(ACodePoints[I]);
end;

function UnicodeLowercase(const AText: UTF8String): UTF8String;
var
  CodePoints: TCodePointArray;
  I, ResultOffset, Capacity, EncodedLength: SizeInt;
  Mapping: TOpcCodePointMapping;
  J: Integer;
  Lowered: Cardinal;
  Buffer: array[0..3] of Byte;

  procedure AppendResult(ACodePoint: Cardinal);
  begin
    EncodedLength := Utf8ProcEncodeChar(LongInt(ACodePoint), @Buffer[0]);
    if EncodedLength <= 0 then
      raise EOpcCoreError.Create(cekInvariantViolation,
        'utf8proc could not encode a Unicode code point');
    if EncodedLength > Capacity - ResultOffset then begin
      Capacity := Capacity * 2;
      if Capacity < ResultOffset + EncodedLength then
        Capacity := ResultOffset + EncodedLength;
      SetLength(Result, Capacity);
    end;
    Move(Buffer[0], PAnsiChar(Result)[ResultOffset], EncodedLength);
    Inc(ResultOffset, EncodedLength);
  end;
begin
  CodePoints := DecodeCodePoints(AText);
  if Length(AText) > High(SizeInt) div 3 then
    raise EOpcCoreError.Create(cekArithmeticOverflow,
      'Lowercase output is too large');
  Capacity := Length(AText) * 3;
  if Capacity = 0 then Capacity := 1;
  SetLength(Result, Capacity);
  ResultOffset := 0;
  for I := 0 to High(CodePoints) do begin
    if CodePoints[I] = $03A3 then begin
      if IsFinalSigma(CodePoints, I) then Lowered := $03C2
      else Lowered := $03C3;
      AppendResult(Lowered);
    end else if TryGetSpecialLowercase(CodePoints[I], Mapping) then begin
      for J := 0 to Mapping.Count - 1 do
        AppendResult(Mapping.Values[J]);
    end else begin
      Lowered := UnicodeSimpleLowercase(CodePoints[I]);
      AppendResult(Lowered);
    end;
  end;
  SetLength(Result, ResultOffset);
end;

function ProjectTokenizerText(const AText: UTF8String; ACleanText,
  ADoLowerCase, AStripAccents: Boolean; out AProjectedText: UTF8String;
  out AScalars: TTokenProjectionScalarArray): Boolean;
var
  Input: TCodePointArray;
  SourceStarts, SourceEnds: array of QWord;
  Decomposed, Ordered, OutputScalars, TempRun: TTokenProjectionScalarArray;
  Position, Consumed, I, J, K, RunStart, RunEnd, InputCount: SizeInt;
  DecomposedCount, DecomposedCapacity, OrderedCount, OrderedCapacity: SizeInt;
  OutputCount, OutputCapacity, RunLength, ByteCapacity: SizeInt;
  Cp, Lowered: LongInt;
  SourceStart, SourceEnd: QWord;
  Mapping: TOpcCodePointMapping;
  ClassValue: LongInt;
  BucketCounts, BucketOffsets, BucketNext: array[0..255] of SizeInt;
  Scalar: TTokenProjectionScalar;
  Buffer: array[0..3] of Byte;
  EncodedLength: SizeInt;
  ByteLength: SizeInt;

  procedure AddScalar(var AArray: TTokenProjectionScalarArray;
    var ACount, ACapacity: SizeInt; const AValue: TTokenProjectionScalar);
  begin
    if ACount = ACapacity then begin
      if ACapacity = 0 then ACapacity := 32 else ACapacity := ACapacity * 2;
      SetLength(AArray, ACapacity);
    end;
    AArray[ACount] := AValue;
    Inc(ACount);
  end;

  procedure AddLower(ACodePoint: Cardinal; AStart, AEnd: QWord);
  var
    MapIndex: SizeInt;
    Values: array[0..7] of LongInt;
    DecompositionCount, BoundClass: LongInt;

    procedure AddDecomposed(AScalar: Cardinal);
    var
      DecompositionIndex: LongInt;
    begin
      BoundClass := 0;
      DecompositionCount := Utf8ProcDecomposeChar(LongInt(AScalar),
        @Values[0], Length(Values), CUtf8ProcStable or $10, BoundClass);
      if DecompositionCount < 0 then
        raise EOpcCoreError.Create(cekInvariantViolation,
          'utf8proc could not decompose a tokenizer scalar');
      for DecompositionIndex := 0 to DecompositionCount - 1 do begin
        Scalar.CodePoint := Cardinal(Values[DecompositionIndex]);
        Scalar.SourceByteStart := AStart;
        Scalar.SourceByteEnd := AEnd;
        AddScalar(Decomposed, DecomposedCount, DecomposedCapacity, Scalar);
      end;
    end;
  begin
    if ACodePoint = $03A3 then begin
      if IsFinalSigma(Input, I) then Lowered := $03C2 else Lowered := $03C3;
      if ADoLowerCase then AddDecomposed(Cardinal(Lowered))
      else AddDecomposed(ACodePoint);
    end else if TryGetSpecialLowercase(ACodePoint, Mapping) then begin
      if ADoLowerCase then begin
        for MapIndex := 0 to Mapping.Count - 1 do
          AddDecomposed(Mapping.Values[MapIndex]);
      end else AddDecomposed(ACodePoint);
    end else if ADoLowerCase then
      AddDecomposed(UnicodeSimpleLowercase(ACodePoint))
    else
      AddDecomposed(ACodePoint);
  end;

begin
  Result := False;
  AProjectedText := '';
  AScalars := nil;
  Decomposed := nil;
  Ordered := nil;
  OutputScalars := nil;
  DecomposedCount := 0;
  DecomposedCapacity := 0;
  OrderedCount := 0;
  OrderedCapacity := 0;
  OutputCount := 0;
  OutputCapacity := 0;
  if not IsValidUtf8(AText) then Exit;
  Input := nil;
  SourceStarts := nil;
  SourceEnds := nil;
  SetLength(Input, Length(AText));
  SetLength(SourceStarts, Length(AText));
  SetLength(SourceEnds, Length(AText));
  Position := 1;
  I := 0;
  while Position <= Length(AText) do begin
    Consumed := Utf8ProcIterate(PByte(PAnsiChar(AText) + Position - 1),
      Length(AText) - Position + 1, Cp);
    if Consumed <= 0 then Exit;
    SourceStart := Position - 1;
    SourceEnd := SourceStart + Consumed;
    if not (ACleanText and UnicodeIsControl(Cardinal(Cp))) then begin
      if ACleanText and UnicodeIsWhitespace(Cardinal(Cp)) then Cp := $20;
      Input[I] := Cardinal(Cp);
      SourceStarts[I] := SourceStart;
      SourceEnds[I] := SourceEnd;
      Inc(I);
    end;
    Inc(Position, Consumed);
  end;
  InputCount := I;
  SetLength(Input, InputCount);
  SetLength(SourceStarts, InputCount);
  SetLength(SourceEnds, InputCount);
  for I := 0 to InputCount - 1 do
    AddLower(Input[I], SourceStarts[I], SourceEnds[I]);
  { Canonical-order non-starters with stable counting buckets. }
  I := 0;
  while I < DecomposedCount do begin
    if Utf8ProcCombiningClass(LongInt(Decomposed[I].CodePoint)) = 0 then begin
      AddScalar(Ordered, OrderedCount, OrderedCapacity, Decomposed[I]);
      Inc(I);
    end;
    RunStart := I;
    while (I < DecomposedCount) and
      (Utf8ProcCombiningClass(LongInt(Decomposed[I].CodePoint)) <> 0) do Inc(I);
    RunEnd := I;
    RunLength := RunEnd - RunStart;
    if RunLength > 0 then begin
      FillChar(BucketCounts, SizeOf(BucketCounts), 0);
      for J := RunStart to RunEnd - 1 do begin
        ClassValue := Utf8ProcCombiningClass(LongInt(Decomposed[J].CodePoint));
        Inc(BucketCounts[ClassValue]);
      end;
      BucketOffsets[0] := 0;
      for J := 1 to 255 do BucketOffsets[J] := BucketOffsets[J - 1] + BucketCounts[J - 1];
      BucketNext := BucketOffsets;
      SetLength(TempRun, RunLength);
      for J := RunStart to RunEnd - 1 do begin
        ClassValue := Utf8ProcCombiningClass(LongInt(Decomposed[J].CodePoint));
        TempRun[BucketNext[ClassValue]] := Decomposed[J];
        Inc(BucketNext[ClassValue]);
      end;
      for J := 0 to RunLength - 1 do
        AddScalar(Ordered, OrderedCount, OrderedCapacity, TempRun[J]);
    end;
  end;
  for I := 0 to OrderedCount - 1 do begin
    if AStripAccents and (UnicodeCategory(Ordered[I].CodePoint) = oucNonspacingMark) then
      Continue;
    AddScalar(OutputScalars, OutputCount, OutputCapacity, Ordered[I]);
  end;
  SetLength(AScalars, OutputCount);
  if OutputCount > 0 then Move(OutputScalars[0], AScalars[0],
    OutputCount * SizeOf(TTokenProjectionScalar));
  ByteCapacity := OutputCount * 4;
  SetLength(AProjectedText, ByteCapacity);
  ByteLength := 0;
  for I := 0 to OutputCount - 1 do begin
    EncodedLength := Utf8ProcEncodeChar(LongInt(AScalars[I].CodePoint), @Buffer[0]);
    if EncodedLength <= 0 then Exit;
    Move(Buffer[0], PAnsiChar(AProjectedText)[ByteLength], EncodedLength);
    Inc(ByteLength, EncodedLength);
  end;
  SetLength(AProjectedText, ByteLength);
  Result := True;
end;

function UnicodeVersion: UTF8String;
begin
  Result := '18.0.0';
end;

end.
