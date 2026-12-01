{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: exact_vector_search
notes:
  - this searches canonical normalized vectors by cosine distance
  - restricted passage scopes are mapped before ranking
---
}
unit Opc.Vector.Exact;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  Opc.Core.Cancellation, Opc.Core.Interfaces, Opc.Core.Types,
  Opc.Vector.Matrix;

type
  TExactVectorIndex = class(TInterfacedObject, IVectorIndex)
  private
    FMatrix: IVectorMatrix;
    FMaximumScanRows: QWord;
  public
    constructor Create(const AMatrix: IVectorMatrix; AMaximumScanRows: QWord);
    function Dimensions: QWord;
    function SearchNearest(const AQuery: TSingleVector;
      const AScope: TPassageScope; ATopK: QWord;
      const ACancellation: IOpcCancellationToken): TVectorCandidateArray;
  end;

implementation

uses
  Math, SysUtils, Opc.Core.Errors;

const
  MAX_EXACT_TOP_K = 10000;

type
  TRowArray = array of QWord;

procedure RaiseBadQuery(const AMessage: string);
begin
  raise EOpcServiceError.Create(secInvalidArguments, AMessage);
end;

procedure SiftDown(var AValues: TRowArray; AStart, AFinish: SizeInt);
var
  Root, Child: SizeInt;
  Swap: QWord;
begin
  if AFinish <= 0 then Exit;
  Root := AStart;
  while Root <= (AFinish - 1) div 2 do begin
    Child := Root * 2 + 1;
    if (Child < AFinish) and (AValues[Child] < AValues[Child + 1]) then
      Inc(Child);
    if AValues[Root] >= AValues[Child] then Exit;
    Swap := AValues[Root];
    AValues[Root] := AValues[Child];
    AValues[Child] := Swap;
    Root := Child;
  end;
end;

procedure SortRows(var AValues: TRowArray);
var
  StartAt, Finish: SizeInt;
  Swap: QWord;
begin
  if Length(AValues) < 2 then Exit;
  StartAt := (Length(AValues) - 2) div 2;
  while StartAt >= 0 do begin
    SiftDown(AValues, StartAt, High(AValues));
    Dec(StartAt);
  end;
  Finish := High(AValues);
  while Finish > 0 do begin
    Swap := AValues[0];
    AValues[0] := AValues[Finish];
    AValues[Finish] := Swap;
    Dec(Finish);
    SiftDown(AValues, 0, Finish);
  end;
end;

function Better(const ALeft, ARight: TVectorCandidate): Boolean;
begin
  if ALeft.Distance < ARight.Distance then Exit(True);
  if ALeft.Distance > ARight.Distance then Exit(False);
  Result := ALeft.PassageID < ARight.PassageID;
end;

function Worse(const ALeft, ARight: TVectorCandidate): Boolean;
begin
  if ALeft.Distance > ARight.Distance then Exit(True);
  if ALeft.Distance < ARight.Distance then Exit(False);
  Result := ALeft.PassageID > ARight.PassageID;
end;

procedure SiftDownWorst(var AValues: TVectorCandidateArray;
  AStart, AFinish: SizeInt);
var
  Root, Child: SizeInt;
  Swap: TVectorCandidate;
begin
  if AFinish <= 0 then Exit;
  Root := AStart;
  while Root <= (AFinish - 1) div 2 do begin
    Child := Root * 2 + 1;
    if (Child < AFinish) and Worse(AValues[Child + 1], AValues[Child]) then
      Inc(Child);
    if not Worse(AValues[Child], AValues[Root]) then Exit;
    Swap := AValues[Root];
    AValues[Root] := AValues[Child];
    AValues[Child] := Swap;
    Root := Child;
  end;
end;

procedure SortCandidatesBestFirst(var AValues: TVectorCandidateArray);
var
  Finish: SizeInt;
  Swap: TVectorCandidate;
begin
  Finish := High(AValues);
  while Finish > 0 do begin
    Swap := AValues[0];
    AValues[0] := AValues[Finish];
    AValues[Finish] := Swap;
    Dec(Finish);
    SiftDownWorst(AValues, 0, Finish);
  end;
end;

procedure InsertCandidate(var ACandidates: TVectorCandidateArray;
  const ACandidate: TVectorCandidate; AMaximum: SizeInt);
var
  Position, Parent: SizeInt;
  Swap: TVectorCandidate;
begin
  if Length(ACandidates) < AMaximum then begin
    SetLength(ACandidates, Length(ACandidates) + 1);
    Position := High(ACandidates);
    ACandidates[Position] := ACandidate;
    while Position > 0 do begin
      Parent := (Position - 1) div 2;
      if not Worse(ACandidates[Position], ACandidates[Parent]) then Break;
      Swap := ACandidates[Position];
      ACandidates[Position] := ACandidates[Parent];
      ACandidates[Parent] := Swap;
      Position := Parent;
    end;
    Exit;
  end;
  if not Better(ACandidate, ACandidates[0]) then Exit;
  ACandidates[0] := ACandidate;
  SiftDownWorst(ACandidates, 0, High(ACandidates));
end;

constructor TExactVectorIndex.Create(const AMatrix: IVectorMatrix;
  AMaximumScanRows: QWord);
begin
  inherited Create;
  if AMatrix = nil then
    raise EOpcCoreError.Create(cekInvalidArgument, 'Vector matrix is not set');
  if AMaximumScanRows = 0 then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'Exact vector scan limit must be greater than zero');
  FMatrix := AMatrix;
  FMaximumScanRows := AMaximumScanRows;
end;

function TExactVectorIndex.Dimensions: QWord;
begin
  Result := FMatrix.Dimensions;
end;

function TExactVectorIndex.SearchNearest(const AQuery: TSingleVector;
  const AScope: TPassageScope; ATopK: QWord;
  const ACancellation: IOpcCancellationToken): TVectorCandidateArray;
var
  RowsToScan: TRowArray;
  Vector: TSingleVector;
  Candidate: TVectorCandidate;
  DotProduct, Distance: Double;
  ScanCount, I, J: SizeInt;
  Row: QWord;
begin
  Result := nil;
  if ATopK = 0 then Exit;
  if ATopK > MAX_EXACT_TOP_K then
    raise EOpcServiceError.Create(secResourceLimitExceeded,
      'Exact vector result limit exceeds the configured bound');
  try
    ValidateUnitVector(AQuery, FMatrix.Dimensions, 'Query vector', False);
  except
    on E: EOpcCoreError do RaiseBadQuery(E.Message);
  end;
  if ACancellation <> nil then ACancellation.ThrowIfCancelled;
  if AScope.IsRestricted then begin
    if Length(AScope.PassageIDs) = 0 then Exit;
    if QWord(Length(AScope.PassageIDs)) > FMaximumScanRows then
      raise EOpcServiceError.Create(secResourceLimitExceeded,
        'Restricted exact vector scope exceeds its configured row budget');
    SetLength(RowsToScan, Length(AScope.PassageIDs));
    for I := 0 to High(AScope.PassageIDs) do begin
      if ACancellation <> nil then ACancellation.ThrowIfCancelled;
      try
        RowsToScan[I] := FMatrix.RowForPassageID(AScope.PassageIDs[I]);
      except
        on E: EOpcServiceError do RaiseBadQuery('Passage scope contains an unknown ID');
      end;
    end;
    SortRows(RowsToScan);
    for I := 1 to High(RowsToScan) do
      if RowsToScan[I - 1] = RowsToScan[I] then
        RaiseBadQuery('Passage scope contains a duplicate ID');
    ScanCount := Length(RowsToScan);
  end else begin
    if FMatrix.Rows > QWord(High(SizeInt)) then
      raise EOpcServiceError.Create(secResourceLimitExceeded,
        'Exact vector row count exceeds the host array range');
    ScanCount := SizeInt(FMatrix.Rows);
  end;
  if QWord(ScanCount) > FMaximumScanRows then
    raise EOpcServiceError.Create(secResourceLimitExceeded,
      'Exact vector scan exceeds its configured row budget');
  if ATopK > QWord(ScanCount) then ATopK := QWord(ScanCount);
  if ATopK > QWord(High(SizeInt)) then
    raise EOpcServiceError.Create(secResourceLimitExceeded,
      'Exact vector result count exceeds the host array range');
  Vector := nil;
  SetLength(Vector, SizeInt(FMatrix.Dimensions));
  SetLength(Result, 0);
  for I := 0 to ScanCount - 1 do begin
    if ACancellation <> nil then ACancellation.ThrowIfCancelled;
    if AScope.IsRestricted then Row := RowsToScan[I] else Row := QWord(I);
    FMatrix.ReadRowInto(Row, Vector);
    DotProduct := 0.0;
    for J := 0 to High(Vector) do
      DotProduct := DotProduct + (AQuery[J] * 1.0) * Vector[J];
    Distance := 1.0 - DotProduct;
    if IsNan(Distance) or IsInfinite(Distance) then
      raise EOpcServiceError.Create(secBundleCorrupt,
        'Exact vector search produced a non-finite distance');
    Candidate.PassageID := FMatrix.PassageIDAt(Row);
    Candidate.Distance := Distance;
    InsertCandidate(Result, Candidate, SizeInt(ATopK));
  end;
  SortCandidatesBestFirst(Result);
end;

end.
