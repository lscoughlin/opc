{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: wordpiece_tokenizer
notes:
  - output spans refer to zero-based half-open offsets in normalized source text
  - special tokens are added by the embedder and are not returned here
---
}
unit Opc.Embed.WordPiece;

{$mode delphi}{$H+}
{$interfaces com}

interface

uses
  Opc.Text.TokenSpans;

type
  TInt64Array = array of Int64;
  TOpcWordPieceResult = record
    TokenIDs: TInt64Array;
    Spans: TTokenSourceSpanArray;
  end;

  TWordPieceTokenizer = class
  private
    FSlots: array of SizeInt;
    FVocabulary: array of UTF8String;
    FDoBasicTokenize, FCleanText, FDoLowerCase, FStripAccents: Boolean;
    FSplitOnPunctuation, FTokenizeChineseChars: Boolean;
    FPadTokenID, FUnknownTokenID, FClassTokenID, FSeparatorTokenID,
      FMaskTokenID: SizeInt;
    function GetVocabularySize: SizeInt;
    function HashToken(const AToken: UTF8String): QWord;
    function FindToken(const AToken: UTF8String): SizeInt;
    procedure AddToken(const AToken: UTF8String; AID: SizeInt);
  public
    constructor Create(const AVocabularyPath, AExpectedSha256: UTF8String;
      ADoBasicTokenize: Boolean = True; ACleanText: Boolean = True;
      ADoLowerCase: Boolean = True; AStripAccents: Boolean = True;
      ASplitOnPunctuation: Boolean = True;
      ATokenizeChineseChars: Boolean = True);
    destructor Destroy; override;
    function Tokenize(const AText: UTF8String): TOpcWordPieceResult;
    function CountTokens(const AText: UTF8String): QWord;
    property VocabularySize: SizeInt read GetVocabularySize;
    property PadTokenID: SizeInt read FPadTokenID;
    property UnknownTokenID: SizeInt read FUnknownTokenID;
    property ClassTokenID: SizeInt read FClassTokenID;
    property SeparatorTokenID: SizeInt read FSeparatorTokenID;
    property MaskTokenID: SizeInt read FMaskTokenID;
  end;

implementation

uses
  Classes, SysUtils, Opc.Core.Errors, Opc.Core.Hash, Opc.Core.Utf8,
  Opc.Text.Unicode;

type
  TIndexArray = array of SizeInt;

const
  MAX_VOCABULARY_BYTES = 16 * 1024 * 1024;

function ReadUtf8File(const APath: UTF8String): UTF8String;
var
  Stream: TFileStream;
begin
  Stream := TFileStream.Create(APath, fmOpenRead or fmShareDenyWrite);
  try
    SetLength(Result, Stream.Size);
    if Length(Result) > 0 then Stream.ReadBuffer(Result[1], Length(Result));
  finally
    Stream.Free;
  end;
end;

function Utf8ProcIterate(ASource: PByte; ALength: SizeInt;
  out ACodePoint: LongInt): SizeInt; cdecl; external 'utf8proc' name 'utf8proc_iterate';
function Utf8ProcEncodeChar(ACodePoint: LongInt; ADestination: PByte): SizeInt;
  cdecl; external 'utf8proc' name 'utf8proc_encode_char';

function HashFile(const APath: UTF8String): UTF8String;
var
  Stream: TFileStream;
  Data: TBytes;
  Digest: TSha256Bytes;
begin
  Stream := TFileStream.Create(APath, fmOpenRead or fmShareDenyWrite);
  try
    if Stream.Size > MAX_VOCABULARY_BYTES then
      raise EOpcServiceError.Create(secResourceLimitExceeded,
        'Tokenizer vocabulary exceeds the size limit');
    SetLength(Data, Stream.Size);
    if Length(Data) > 0 then Stream.ReadBuffer(Data[0], Length(Data));
  finally
    Stream.Free;
  end;
  Digest := Sha256Bytes(Data);
  Result := DigestToHex(Digest);
end;

function ScalarUtf8(ACodePoint: Cardinal): UTF8String;
var
  Buffer: array[0..3] of Byte;
  Count: SizeInt;
begin
  Count := Utf8ProcEncodeChar(LongInt(ACodePoint), @Buffer[0]);
  if Count <= 0 then
    raise EOpcCoreError.Create(cekInvariantViolation, 'Invalid tokenizer code point');
  SetLength(Result, Count);
  Move(Buffer[0], Result[1], Count);
end;

function IsPunctuation(ACodePoint: Cardinal): Boolean;
var
  Category: TOpcUnicodeCategory;
begin
  if ((ACodePoint >= 33) and (ACodePoint <= 47)) or
     ((ACodePoint >= 58) and (ACodePoint <= 64)) or
     ((ACodePoint >= 91) and (ACodePoint <= 96)) or
     ((ACodePoint >= 123) and (ACodePoint <= 126)) then Exit(True);
  Category := UnicodeCategory(ACodePoint);
  Result := Category in [oucConnectorPunctuation, oucDashPunctuation,
    oucOpenPunctuation, oucClosePunctuation, oucInitialPunctuation,
    oucFinalPunctuation, oucOtherPunctuation];
end;

constructor TWordPieceTokenizer.Create(const AVocabularyPath,
  AExpectedSha256: UTF8String; ADoBasicTokenize, ACleanText,
  ADoLowerCase, AStripAccents, ASplitOnPunctuation,
  ATokenizeChineseChars: Boolean);
var
  I, SlotCount, StartAt, NextAt, VocabCapacity, TokenCount: SizeInt;
  Token, VocabText: UTF8String;
  ExpectedDigest: TSha256Bytes;
begin
  inherited Create;
  FDoBasicTokenize := ADoBasicTokenize;
  FCleanText := ACleanText;
  FDoLowerCase := ADoLowerCase;
  FStripAccents := AStripAccents;
  FSplitOnPunctuation := ASplitOnPunctuation;
  FTokenizeChineseChars := ATokenizeChineseChars;
  if not TryHexToDigest(AExpectedSha256, ExpectedDigest) then
    raise EOpcServiceError.Create(secInvalidArguments, 'Tokenizer digest is malformed');
  if HashFile(AVocabularyPath) <> AExpectedSha256 then
    raise EOpcServiceError.Create(secBundleCorrupt,
      'Tokenizer vocabulary digest does not match its profile');
  VocabText := ReadUtf8File(AVocabularyPath);
  if (VocabText = '') or not IsValidUtf8(VocabText) then
    raise EOpcServiceError.Create(secBundleCorrupt,
      'Tokenizer vocabulary is empty or is not valid UTF-8');
  StartAt := 1;
  TokenCount := 0;
  VocabCapacity := 256;
  SetLength(FVocabulary, VocabCapacity);
  while StartAt <= Length(VocabText) do begin
    NextAt := Pos(#10, Copy(VocabText, StartAt, MaxInt));
    if NextAt = 0 then begin
      Token := Copy(VocabText, StartAt, MaxInt);
      NextAt := Length(VocabText) + 1;
    end else begin
      NextAt := StartAt + NextAt - 1;
      Token := Copy(VocabText, StartAt, NextAt - StartAt);
    end;
    if (Token = '') or (Pos(#13, Token) > 0) then
      raise EOpcServiceError.Create(secBundleCorrupt,
        'Tokenizer vocabulary has an empty token or non-LF line ending');
    if TokenCount = VocabCapacity then begin
      VocabCapacity := VocabCapacity * 2;
      SetLength(FVocabulary, VocabCapacity);
    end;
    FVocabulary[TokenCount] := Token;
    Inc(TokenCount);
    StartAt := NextAt + 1;
  end;
  SetLength(FVocabulary, TokenCount);
  SlotCount := 1;
  while SlotCount < Length(FVocabulary) * 2 do SlotCount := SlotCount shl 1;
  SetLength(FSlots, SlotCount);
  for I := 0 to High(FVocabulary) do AddToken(FVocabulary[I], I);
  FPadTokenID := FindToken('[PAD]');
  FUnknownTokenID := FindToken('[UNK]');
  FClassTokenID := FindToken('[CLS]');
  FSeparatorTokenID := FindToken('[SEP]');
  FMaskTokenID := FindToken('[MASK]');
  if (FPadTokenID < 0) or (FUnknownTokenID < 0) or
     (FClassTokenID < 0) or (FSeparatorTokenID < 0) or
     (FMaskTokenID < 0) then
    raise EOpcServiceError.Create(secBundleCorrupt,
      'Tokenizer vocabulary has a missing special token');
end;

function TWordPieceTokenizer.GetVocabularySize: SizeInt;
begin
  Result := Length(FVocabulary);
end;

destructor TWordPieceTokenizer.Destroy;
begin
  FVocabulary := nil;
  inherited Destroy;
end;

{$push}{$Q-}
function TWordPieceTokenizer.HashToken(const AToken: UTF8String): QWord;
var
  I: SizeInt;
begin
  Result := QWord(14695981039346656037);
  for I := 1 to Length(AToken) do begin
    Result := Result xor Byte(AToken[I]);
    Result := Result * QWord(1099511628211);
  end;
end;
{$pop}

function TWordPieceTokenizer.FindToken(const AToken: UTF8String): SizeInt;
var
  Slot, Start: SizeInt;
begin
  if Length(FSlots) = 0 then Exit(-1);
  Slot := HashToken(AToken) and (Length(FSlots) - 1);
  Start := Slot;
  while FSlots[Slot] <> 0 do begin
    Result := FSlots[Slot] - 1;
    if FVocabulary[Result] = AToken then Exit;
    Slot := (Slot + 1) and (Length(FSlots) - 1);
    if Slot = Start then Break;
  end;
  Result := -1;
end;

procedure TWordPieceTokenizer.AddToken(const AToken: UTF8String; AID: SizeInt);
var
  Slot: SizeInt;
begin
  Slot := HashToken(AToken) and (Length(FSlots) - 1);
  while FSlots[Slot] <> 0 do begin
    if FVocabulary[FSlots[Slot] - 1] = AToken then
      raise EOpcServiceError.Create(secBundleCorrupt, 'Tokenizer vocabulary contains duplicate tokens');
    Slot := (Slot + 1) and (Length(FSlots) - 1);
  end;
  FSlots[Slot] := AID + 1;
end;

function TWordPieceTokenizer.Tokenize(const AText: UTF8String): TOpcWordPieceResult;
var
  Projected: UTF8String;
  Scalars: TTokenProjectionScalarArray;
  WordIndices: TIndexArray;
  Position, Consumed, CodePoint: LongInt;
  I, BestEnd, BestID, WordCount, WordCapacity: SizeInt;
  TokenCount, TokenCapacity, SpanCount: SizeInt;
  Piece, Candidate: UTF8String;
  Span: TTokenSourceSpan;
  IsBoundary: Boolean;

  procedure AppendToken(AID, AStart, AEnd: SizeInt);
  var
    SpanIndex: SizeInt;
  begin
    if TokenCount = TokenCapacity then begin
      if TokenCapacity = 0 then TokenCapacity := 16 else TokenCapacity := TokenCapacity * 2;
      SetLength(Result.TokenIDs, TokenCapacity);
      SetLength(Result.Spans, TokenCapacity);
    end;
    Result.TokenIDs[TokenCount] := AID;
    Span.StartByte := Scalars[AStart].SourceByteStart;
    Span.EndByte := Scalars[AStart].SourceByteEnd;
    for SpanIndex := AStart + 1 to AEnd - 1 do begin
      if Scalars[SpanIndex].SourceByteStart < Span.StartByte then
        Span.StartByte := Scalars[SpanIndex].SourceByteStart;
      if Scalars[SpanIndex].SourceByteEnd > Span.EndByte then
        Span.EndByte := Scalars[SpanIndex].SourceByteEnd;
    end;
    Result.Spans[SpanCount] := Span;
    Inc(TokenCount);
    Inc(SpanCount);
  end;

  procedure EncodeWord(AStart, AEnd: SizeInt);
  var
    At, K, SearchEnd: SizeInt;
    Found: Boolean;
  begin
    if AEnd - AStart > 100 then begin
      AppendToken(FindToken('[UNK]'), WordIndices[AStart], WordIndices[AEnd - 1] + 1);
      Exit;
    end;
    At := AStart;
    while At < AEnd do begin
      BestID := -1;
      BestEnd := At;
      Candidate := '';
      for SearchEnd := AEnd downto At + 1 do begin
        Piece := '';
        if At > AStart then Piece := '##';
        for K := At to SearchEnd - 1 do
          Piece := Piece + ScalarUtf8(Scalars[WordIndices[K]].CodePoint);
        Candidate := Piece;
        BestID := FindToken(Candidate);
        if BestID >= 0 then begin
          BestEnd := SearchEnd;
          Break;
        end;
      end;
      Found := BestID >= 0;
      if not Found then begin
        AppendToken(FindToken('[UNK]'), WordIndices[AStart], WordIndices[AEnd - 1] + 1);
        Exit;
      end;
      AppendToken(BestID, WordIndices[At], WordIndices[BestEnd - 1] + 1);
      At := BestEnd;
    end;
  end;

  procedure FlushWord;
  begin
    if WordCount = 0 then Exit;
    EncodeWord(0, WordCount);
    WordCount := 0;
  end;

  procedure AppendWordIndex(AIndex: SizeInt);
  begin
    if WordCount = WordCapacity then begin
      if WordCapacity = 0 then WordCapacity := 32
      else WordCapacity := WordCapacity * 2;
      SetLength(WordIndices, WordCapacity);
    end;
    WordIndices[WordCount] := AIndex;
    Inc(WordCount);
  end;

begin
  Result.TokenIDs := nil;
  Result.Spans := nil;
  if NormalizeNFC(AText) <> AText then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'Tokenizer input must be normalized to NFC');
  if not ProjectTokenizerText(AText, FCleanText, FDoLowerCase,
      FStripAccents, Projected, Scalars) then
    raise EOpcCoreError.Create(cekInvalidUtf8, 'Tokenizer input is not valid UTF-8');
  WordIndices := nil;
  WordCount := 0;
  WordCapacity := 0;
  TokenCount := 0;
  TokenCapacity := 0;
  SpanCount := 0;
  Position := 1;
  I := 0;
  while Position <= Length(Projected) do begin
    Consumed := Utf8ProcIterate(PByte(PAnsiChar(Projected) + Position - 1),
      Length(Projected) - Position + 1, CodePoint);
    if Consumed <= 0 then
      raise EOpcCoreError.Create(cekInvariantViolation, 'Tokenizer projection contains invalid UTF-8');
    if UnicodeIsWhitespace(CodePoint) or
       (FCleanText and UnicodeIsControl(CodePoint)) then
      FlushWord
    else begin
      IsBoundary := (FDoBasicTokenize and FTokenizeChineseChars and
        UnicodeIsCJK(CodePoint)) or
        (FDoBasicTokenize and FSplitOnPunctuation and IsPunctuation(CodePoint));
      if IsBoundary then FlushWord;
      if IsBoundary then begin
        AppendWordIndex(I);
        FlushWord;
      end else begin
        AppendWordIndex(I);
      end;
    end;
    Inc(Position, Consumed);
    Inc(I);
  end;
  FlushWord;
  SetLength(Result.TokenIDs, TokenCount);
  SetLength(Result.Spans, SpanCount);
end;

function TWordPieceTokenizer.CountTokens(const AText: UTF8String): QWord;
begin
  Result := Length(Tokenize(AText).TokenIDs);
end;

end.
