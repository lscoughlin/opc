{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: passage_windows
notes:
  - windows use complete tokenizer spans from canonical chunk text
  - parent chunks remain intact
---
}
unit Opc.Ingest.PassageWindows;

{$mode delphi}{$H+}

interface

uses
  Opc.Core.Types, Opc.Text.TokenSpans;

function CreatePassageWindows(const AChunk: TChunk;
  const ATokenSpans: TTokenSourceSpanArray; AWindowTokens,
  AOverlapTokens, ARecipePrefixTokens, AMaximumSequenceLength: QWord): TPassageArray;

implementation

uses
  SysUtils, Opc.Core.Errors, Opc.Core.Hash;

function LineAtByteOffset(const AText: UTF8String; ABaseLine: QWord;
  AOffset: QWord): QWord;
var
  I, Limit: SizeInt;
begin
  Limit := AOffset;
  if Limit > Length(AText) then Limit := Length(AText);
  Result := ABaseLine;
  for I := 1 to Limit do if AText[I] = #10 then Inc(Result);
end;

function CreatePassageWindows(const AChunk: TChunk;
  const ATokenSpans: TTokenSourceSpanArray; AWindowTokens,
  AOverlapTokens, ARecipePrefixTokens, AMaximumSequenceLength: QWord): TPassageArray;
var
  Count, StartToken, EndToken, Step, BodyCapacity, EffectiveWindow: QWord;
  PreviousStart, NextStart: QWord;
  StartByte, EndByte: QWord;
  I: SizeInt;
  Passage: TPassage;
  SeenIDs: array of TOpcPassageID;
  J: SizeInt;
begin
  if AMaximumSequenceLength < 2 then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'Maximum sequence length must reserve CLS and SEP tokens');
  if ARecipePrefixTokens > AMaximumSequenceLength - 2 then
    raise EOpcServiceError.Create(secResourceLimitExceeded,
      'Heading and recipe prefix leave no room for a body token');
  BodyCapacity := AMaximumSequenceLength - 2 - ARecipePrefixTokens;
  if BodyCapacity = 0 then
    raise EOpcServiceError.Create(secResourceLimitExceeded,
      'Heading and recipe prefix leave no room for a body token');
  if AWindowTokens = 0 then
    raise EOpcCoreError.Create(cekInvalidArgument, 'Passage window size must be positive');
  EffectiveWindow := AWindowTokens;
  if EffectiveWindow > BodyCapacity then EffectiveWindow := BodyCapacity;
  if AOverlapTokens >= EffectiveWindow then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'Passage overlap must be smaller than the window');
  Count := Length(ATokenSpans);
  for I := 0 to High(ATokenSpans) do begin
    if (ATokenSpans[I].StartByte >= ATokenSpans[I].EndByte) or
       (ATokenSpans[I].EndByte > QWord(Length(AChunk.Text))) then
      raise EOpcCoreError.Create(cekInvalidArgument,
        'Token span is empty or outside the parent chunk');
    if (I > 0) and (ATokenSpans[I].StartByte < ATokenSpans[I - 1].StartByte) then
      raise EOpcCoreError.Create(cekInvalidArgument, 'Token spans are not ordered');
    if (I > 0) and (ATokenSpans[I].EndByte < ATokenSpans[I - 1].EndByte) then
      raise EOpcCoreError.Create(cekInvalidArgument,
        'Token span ends are not ordered');
  end;
  Result := nil;
  if Count = 0 then begin
    SetLength(Result, 1);
    FillChar(Passage, SizeOf(Passage), 0);
    Passage.ChunkID := AChunk.ChunkID;
    Passage.Ordinal := 0;
    Passage.LineStart := AChunk.LineStart;
    Passage.LineEnd := AChunk.LineEnd;
    Passage.Text := AChunk.Text;
    Passage.PassageID := ComputePassageID(AChunk.ChunkID, 0, Passage.Text);
    Result[0] := Passage;
    Exit;
  end;
  if Count <= EffectiveWindow then begin
    SetLength(Result, 1);
    FillChar(Passage, SizeOf(Passage), 0);
    Passage.ChunkID := AChunk.ChunkID;
    Passage.Ordinal := 0;
    Passage.LineStart := AChunk.LineStart;
    Passage.LineEnd := AChunk.LineEnd;
    Passage.Text := AChunk.Text;
    Passage.PassageID := ComputePassageID(AChunk.ChunkID, 0, Passage.Text);
    Result[0] := Passage;
    Exit;
  end;
  Step := EffectiveWindow - AOverlapTokens;
  StartToken := 0;
  while StartToken < Count do begin
    EndToken := StartToken + EffectiveWindow;
    if EndToken > Count then EndToken := Count;
    if (EndToken < Count) and
       (ATokenSpans[EndToken - 1].StartByte = ATokenSpans[EndToken].StartByte) and
       (ATokenSpans[EndToken - 1].EndByte = ATokenSpans[EndToken].EndByte) then begin
      J := EndToken;
      while (J > StartToken) and
        (ATokenSpans[J - 1].StartByte = ATokenSpans[J].StartByte) and
        (ATokenSpans[J - 1].EndByte = ATokenSpans[J].EndByte) do Dec(J);
      I := EndToken + 1;
      while (I < Count) and
        (ATokenSpans[I - 1].StartByte = ATokenSpans[I].StartByte) and
        (ATokenSpans[I - 1].EndByte = ATokenSpans[I].EndByte) do Inc(I);
      if QWord(I) - StartToken <= EffectiveWindow then
        EndToken := I
      else if QWord(J) > StartToken then
        EndToken := J
      else
        raise EOpcServiceError.Create(secResourceLimitExceeded,
          'One source span exceeds the passage token window');
    end;
    if EndToken <= StartToken then
      raise EOpcCoreError.Create(cekInvariantViolation,
        'Passage window made no token progress');
    StartByte := ATokenSpans[StartToken].StartByte;
    EndByte := ATokenSpans[EndToken - 1].EndByte;
    if StartToken = 0 then StartByte := 0;
    if EndToken = Count then EndByte := Length(AChunk.Text);
    FillChar(Passage, SizeOf(Passage), 0);
    Passage.ChunkID := AChunk.ChunkID;
    Passage.Ordinal := Length(Result);
    if StartToken = 0 then Passage.LineStart := AChunk.LineStart
    else Passage.LineStart := LineAtByteOffset(AChunk.Text, AChunk.LineStart, StartByte);
    if EndToken = Count then Passage.LineEnd := AChunk.LineEnd
    else begin
      I := EndByte - 1;
      if (I >= 0) and (I < Length(AChunk.Text)) and (AChunk.Text[I + 1] = #10) then Dec(I);
      if I < 0 then I := 0;
      Passage.LineEnd := LineAtByteOffset(AChunk.Text, AChunk.LineStart, I);
    end;
    Passage.Text := Copy(AChunk.Text, StartByte + 1, EndByte - StartByte);
    Passage.PassageID := ComputePassageID(AChunk.ChunkID, Passage.Ordinal, Passage.Text);
    for J := 0 to High(SeenIDs) do
      if SeenIDs[J] = Passage.PassageID then
        raise EOpcCoreError.Create(cekInvariantViolation,
          'Passage ID collision within a parent chunk');
    SetLength(SeenIDs, Length(SeenIDs) + 1);
    SeenIDs[High(SeenIDs)] := Passage.PassageID;
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := Passage;
    if EndToken = Count then Break;
    PreviousStart := StartToken;
    NextStart := StartToken + Step;
    if NextStart > EndToken then NextStart := EndToken;
    while (NextStart > 0) and (NextStart < Count) and
      (ATokenSpans[NextStart - 1].StartByte = ATokenSpans[NextStart].StartByte) and
      (ATokenSpans[NextStart - 1].EndByte = ATokenSpans[NextStart].EndByte) do
      Dec(NextStart);
    if NextStart <= PreviousStart then NextStart := EndToken;
    StartToken := NextStart;
  end;
end;

end.
