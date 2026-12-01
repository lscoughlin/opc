{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: retrieval_ranking
notes:
  - fuses lexical and vector candidates with reciprocal rank fusion
  - resolves equal scores by passage identity
---
}
unit Opc.Retrieval.Ranking;

{$mode delphi}{$H+}

interface

uses
  Opc.Core.Types;

type
  TRetrievalCandidate = record
    PassageID: TOpcPassageID;
    Score: Double;
    Rank: QWord;
  end;
  TRetrievalCandidateArray = array of TRetrievalCandidate;

function FuseCandidates(const AText: TTextCandidateArray;
  const AVector: TVectorCandidateArray; AMode: TOpcSearchMode;
  ARrfConstant, AMaximumCandidates: QWord): TRetrievalCandidateArray;
function SortCandidates(const ACandidates: TRetrievalCandidateArray):
  TRetrievalCandidateArray;

implementation

uses
  Math, Opc.Core.Errors;

function FindCandidate(const ACandidates: TRetrievalCandidateArray;
  APassageID: TOpcPassageID): SizeInt;
var I: SizeInt;
begin
  for I := 0 to High(ACandidates) do
    if ACandidates[I].PassageID = APassageID then Exit(I);
  Result := -1;
end;

procedure AddCandidate(var ACandidates: TRetrievalCandidateArray;
  APassageID: TOpcPassageID; AScore: Double);
var I: SizeInt;
begin
  if IsNan(AScore) or IsInfinite(AScore) then
    raise EOpcServiceError.Create(secBundleCorrupt,
      'Search index returned a non-finite candidate score');
  I := FindCandidate(ACandidates, APassageID);
  if I >= 0 then begin
    ACandidates[I].Score := ACandidates[I].Score + AScore;
    Exit;
  end;
  SetLength(ACandidates, Length(ACandidates) + 1);
  ACandidates[High(ACandidates)].PassageID := APassageID;
  ACandidates[High(ACandidates)].Score := AScore;
end;

function CandidateBefore(const ALeft, ARight: TRetrievalCandidate): Boolean;
begin
  if ALeft.Score > ARight.Score then Exit(True);
  if ALeft.Score < ARight.Score then Exit(False);
  Result := ALeft.PassageID < ARight.PassageID;
end;

function SortCandidates(const ACandidates: TRetrievalCandidateArray):
  TRetrievalCandidateArray;
var
  I, J: SizeInt;
  Value: TRetrievalCandidate;
begin
  Result := Copy(ACandidates);
  for I := 1 to High(Result) do begin
    Value := Result[I];
    J := I;
    while (J > 0) and CandidateBefore(Value, Result[J - 1]) do begin
      Result[J] := Result[J - 1];
      Dec(J);
    end;
    Result[J] := Value;
  end;
  for I := 0 to High(Result) do Result[I].Rank := QWord(I) + 1;
end;

function FuseCandidates(const AText: TTextCandidateArray;
  const AVector: TVectorCandidateArray; AMode: TOpcSearchMode;
  ARrfConstant, AMaximumCandidates: QWord): TRetrievalCandidateArray;
var
  I: SizeInt;
  Rank: QWord;
  Sorted: TRetrievalCandidateArray;
begin
  if AMaximumCandidates = 0 then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'Retrieval candidate limit must be positive');
  Result := nil;
  if AMode in [smText, smHybrid] then
    for I := 0 to High(AText) do begin
      Rank := QWord(I) + 1;
      if AMode = smHybrid then
        AddCandidate(Result, AText[I].PassageID,
          1.0 / (ARrfConstant + Rank))
      else
        AddCandidate(Result, AText[I].PassageID, AText[I].Score);
    end;
  if AMode in [smVector, smHybrid] then
    for I := 0 to High(AVector) do begin
      if IsNan(AVector[I].Distance) or IsInfinite(AVector[I].Distance) then
        raise EOpcServiceError.Create(secBundleCorrupt,
          'Vector index returned a non-finite distance');
      Rank := QWord(I) + 1;
      if AMode = smHybrid then
        AddCandidate(Result, AVector[I].PassageID,
          1.0 / (ARrfConstant + Rank))
      else
        AddCandidate(Result, AVector[I].PassageID,
          0.0 - AVector[I].Distance);
    end;
  Sorted := SortCandidates(Result);
  if QWord(Length(Sorted)) > AMaximumCandidates then
    SetLength(Sorted, SizeInt(AMaximumCandidates));
  Result := Sorted;
end;

end.
