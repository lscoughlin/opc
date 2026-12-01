{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: usearch_vector_index
notes:
  - this creates and reads the pinned USearch serialized index
  - restricted scopes use exact search over the canonical matrix
---
}
unit Opc.Vector.Usearch;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  Opc.Core.Cancellation, Opc.Core.Interfaces, Opc.Core.Types,
  Opc.Vector.Matrix, Opc.Vector.Usearch.API;

const
  OPC_USEARCH_SERIALIZATION_COMPATIBILITY = 'usearch-c-api-2.21.0-f32-cosine-v1';

type
  TUsearchVectorIndex = class(TInterfacedObject, IVectorIndex)
  private
    FAPI: IUsearchAPI;
    FIndex: TUsearchHandle;
    FMatrix: IVectorMatrix;
    FExactFallback: IVectorIndex;
    FCriticalSection: TRTLCriticalSection;
    procedure CheckProfile(const AProfile: TAnnProfile);
    procedure VerifyKeys(const ACancellation: IOpcCancellationToken);
  public
    constructor Create(const AAPI: IUsearchAPI; const APath: UTF8String;
      const AProfile: TAnnProfile; const AMatrix: IVectorMatrix;
      AMaximumExactScanRows: QWord;
      const ACancellation: IOpcCancellationToken = nil);
    destructor Destroy; override;
    function Dimensions: QWord;
    function SearchNearest(const AQuery: TSingleVector;
      const AScope: TPassageScope; ATopK: QWord;
      const ACancellation: IOpcCancellationToken): TVectorCandidateArray;
  end;

procedure BuildUsearchIndex(const AAPI: IUsearchAPI;
  const AMatrix: IVectorMatrix; const APath: UTF8String;
  const AProfile: TAnnProfile;
  const ACancellation: IOpcCancellationToken = nil);

implementation

uses
  BaseUnix, Classes, Math, SysUtils, Unix, Opc.Core.Errors, Opc.Vector.Exact;

const
  MAX_USEARCH_TOP_K = 10000;

type
  TKeyedCandidate = record
    Candidate: TVectorCandidate;
    Row: QWord;
  end;
  TKeyedCandidateArray = array of TKeyedCandidate;

procedure ValidateProfile(const AProfile: TAnnProfile; const AAPI: IUsearchAPI;
  ADimensions: QWord);
begin
  if AAPI = nil then
    raise EOpcCoreError.Create(cekInvalidArgument, 'USearch API is not set');
  if AProfile.Engine <> 'usearch' then
    raise EOpcCoreError.Create(cekInvalidArgument, 'ANN engine must be usearch');
  if AProfile.Version <> '2.21.0' then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'ANN version must be the pinned USearch 2.21.0');
  if AAPI.Version <> AProfile.Version then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'Loaded USearch version differs from the ANN profile');
  if AProfile.Metric <> 'cosine' then
    raise EOpcCoreError.Create(cekInvalidArgument, 'ANN metric must be cosine');
  if AProfile.ScalarType <> 'float32' then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'ANN scalar type must be float32');
  if AProfile.SerializationCompatibility <>
     OPC_USEARCH_SERIALIZATION_COMPATIBILITY then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'ANN serialization compatibility marker is unsupported');
  if (AProfile.Connectivity < 2) or (AProfile.Connectivity > 128) or
     (AProfile.ExpansionAdd = 0) or (AProfile.ExpansionAdd > 65536) or
     (AProfile.ExpansionSearch > 65536) or
     (AProfile.ExpansionAdd < AProfile.Connectivity) or
     (AProfile.ExpansionSearch = 0) then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'ANN construction settings are invalid');
  if ADimensions = 0 then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'ANN vector dimensions are zero');
end;

function Better(const ALeft, ARight: TVectorCandidate): Boolean;
begin
  if ALeft.Distance < ARight.Distance then Exit(True);
  if ALeft.Distance > ARight.Distance then Exit(False);
  Result := ALeft.PassageID < ARight.PassageID;
end;

procedure SortCandidates(var AValues: TKeyedCandidateArray);
var
  I, J: SizeInt;
  Value: TKeyedCandidate;
begin
  for I := 1 to High(AValues) do begin
    Value := AValues[I];
    J := I - 1;
    while (J >= 0) and Better(Value.Candidate, AValues[J].Candidate) do begin
      AValues[J + 1] := AValues[J];
      Dec(J);
    end;
    AValues[J + 1] := Value;
  end;
end;

procedure RaiseCorrupt(const AMessage: string);
begin
  raise EOpcServiceError.Create(secBundleCorrupt, AMessage);
end;

procedure BuildUsearchIndex(const AAPI: IUsearchAPI;
  const AMatrix: IVectorMatrix; const APath: UTF8String;
  const AProfile: TAnnProfile;
  const ACancellation: IOpcCancellationToken);
var
  Index: TUsearchHandle;
  Vector: TSingleVector;
  Row: QWord;
  PathInfo: Stat;
  FileDescriptor: cint;
  OwnsPath: Boolean;
begin
  if AMatrix = nil then
    raise EOpcCoreError.Create(cekInvalidArgument, 'Vector matrix is not set');
  if (APath = '') or (Pos(#0, string(APath)) <> 0) then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'USearch output path is empty or contains NUL');
  ValidateProfile(AProfile, AAPI, AMatrix.Dimensions);
  if fpLStat(PChar(string(APath)), PathInfo) = 0 then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'USearch output path already exists');
  FileDescriptor := fpOpen(PChar(string(APath)), O_CREAT or O_EXCL or O_WRONLY,
    &600);
  if FileDescriptor < 0 then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'Cannot reserve USearch output path');
  fpClose(FileDescriptor);
  OwnsPath := True;
  Index := nil;
  try
    try
      try
        Index := AAPI.Initialize(AMatrix.Dimensions, AProfile.Connectivity,
          AProfile.ExpansionAdd, AProfile.ExpansionSearch);
        AAPI.Reserve(Index, AMatrix.Rows);
        Vector := nil;
        SetLength(Vector, SizeInt(AMatrix.Dimensions));
        Row := 0;
        while Row < AMatrix.Rows do begin
          if ACancellation <> nil then ACancellation.ThrowIfCancelled;
          AMatrix.ReadRowInto(Row, Vector);
          AAPI.Add(Index, AMatrix.PassageIDAt(Row), Vector);
          Inc(Row);
        end;
        if ACancellation <> nil then ACancellation.ThrowIfCancelled;
        AAPI.Save(Index, APath);
      except
        on E: EOpcUsearchError do
          raise EOpcCoreError.Create(cekInvariantViolation,
            'USearch index creation failed: ' + E.Message);
      end;
    except
      if OwnsPath then DeleteFile(string(APath));
      raise;
    end;
  finally
    if Index <> nil then begin
      try AAPI.FreeIndex(Index) except end;
    end;
  end;
end;

constructor TUsearchVectorIndex.Create(const AAPI: IUsearchAPI;
  const APath: UTF8String; const AProfile: TAnnProfile;
  const AMatrix: IVectorMatrix; AMaximumExactScanRows: QWord;
  const ACancellation: IOpcCancellationToken);
var
  DimensionsValue, Connectivity, ExpansionAdd, ExpansionSearch: QWord;
  Metric, Scalar: LongInt;
begin
  inherited Create;
  FIndex := nil;
  FAPI := AAPI;
  FMatrix := AMatrix;
  InitCriticalSection(FCriticalSection);
  try
    if FMatrix = nil then RaiseCorrupt('ANN canonical matrix is not available');
    try
      ValidateProfile(AProfile, FAPI, FMatrix.Dimensions);
      FAPI.Metadata(APath, DimensionsValue, Connectivity, ExpansionAdd,
        ExpansionSearch, Metric, Scalar);
      FAPI.ValidateSerialized(APath, FMatrix.Dimensions, FMatrix.Rows);
      if (DimensionsValue <> FMatrix.Dimensions) or
         (Metric <> USEARCH_METRIC_COSINE) or
         (Scalar <> USEARCH_SCALAR_FLOAT32) then
        RaiseCorrupt('USearch metadata differs from the declared ANN profile');
      FIndex := FAPI.Initialize(FMatrix.Dimensions, AProfile.Connectivity,
        AProfile.ExpansionAdd, AProfile.ExpansionSearch);
      FAPI.View(FIndex, APath);
      if FAPI.Connectivity(FIndex) <> AProfile.Connectivity then
        RaiseCorrupt('USearch serialized connectivity differs from the ANN profile');
      if FAPI.Dimensions(FIndex) <> FMatrix.Dimensions then
        RaiseCorrupt('USearch index dimensions differ from the canonical matrix');
      if FAPI.Size(FIndex) <> FMatrix.Rows then
        RaiseCorrupt('USearch key count differs from the canonical matrix');
      VerifyKeys(ACancellation);
      FExactFallback := TExactVectorIndex.Create(FMatrix,
        AMaximumExactScanRows);
    except
      on E: EOpcUsearchError do
        RaiseCorrupt('USearch index is unsupported or corrupt: ' + E.Message);
      on E: EOpcCoreError do
        RaiseCorrupt('USearch profile is incompatible: ' + E.Message);
    end;
  except
    if FIndex <> nil then begin
      try FAPI.FreeIndex(FIndex) except end;
      FIndex := nil;
    end;
    raise;
  end;
end;

destructor TUsearchVectorIndex.Destroy;
begin
  if FIndex <> nil then begin
    try FAPI.FreeIndex(FIndex) except end;
    FIndex := nil;
  end;
  DoneCriticalSection(FCriticalSection);
  inherited Destroy;
end;

procedure TUsearchVectorIndex.CheckProfile(const AProfile: TAnnProfile);
begin
  ValidateProfile(AProfile, FAPI, FMatrix.Dimensions);
end;

procedure TUsearchVectorIndex.VerifyKeys(
  const ACancellation: IOpcCancellationToken);
var
  Row: QWord;
  PassageID: TOpcPassageID;
begin
  Row := 0;
  while Row < FMatrix.Rows do begin
    if ACancellation <> nil then ACancellation.ThrowIfCancelled;
    PassageID := FMatrix.PassageIDAt(Row);
    try
      if not FAPI.Contains(FIndex, PassageID) then
        RaiseCorrupt('USearch index is missing a canonical passage key');
    except
      on E: EOpcUsearchError do
        RaiseCorrupt('USearch key verification failed: ' + E.Message);
    end;
    Inc(Row);
  end;
end;

function TUsearchVectorIndex.Dimensions: QWord;
begin
  Result := FMatrix.Dimensions;
end;

function TUsearchVectorIndex.SearchNearest(const AQuery: TSingleVector;
  const AScope: TPassageScope; ATopK: QWord;
  const ACancellation: IOpcCancellationToken): TVectorCandidateArray;
var
  Keys: TUsearchKeyArray;
  Distances: TUsearchDistanceArray;
  Items: TKeyedCandidateArray;
  Row: QWord;
  I, Count: SizeInt;
begin
  Result := nil;
  if ATopK = 0 then Exit;
  if ATopK > MAX_USEARCH_TOP_K then
    raise EOpcServiceError.Create(secResourceLimitExceeded,
      'USearch result limit exceeds the configured bound');
  try
    ValidateUnitVector(AQuery, FMatrix.Dimensions, 'Query vector', False);
  except
    on E: EOpcCoreError do
      raise EOpcServiceError.Create(secInvalidArguments, E.Message);
  end;
  if AScope.IsRestricted then
    Exit(FExactFallback.SearchNearest(AQuery, AScope, ATopK, ACancellation));
  if ACancellation <> nil then ACancellation.ThrowIfCancelled;
  if ATopK > FMatrix.Rows then ATopK := FMatrix.Rows;
  if ATopK = 0 then Exit;
  EnterCriticalSection(FCriticalSection);
  try
    try
      Count := SizeInt(FAPI.Search(FIndex, AQuery, ATopK, Keys, Distances));
    except
      on E: EOpcUsearchError do
        RaiseCorrupt('USearch query failed: ' + E.Message);
    end;
  finally
    LeaveCriticalSection(FCriticalSection);
  end;
  if ACancellation <> nil then ACancellation.ThrowIfCancelled;
  SetLength(Items, Count);
  for I := 0 to Count - 1 do begin
    if IsNan(Distances[I]) or IsInfinite(Distances[I]) then
      RaiseCorrupt('USearch returned a non-finite distance');
    try
      Row := FMatrix.RowForPassageID(Keys[I]);
    except
      on E: EOpcServiceError do
        RaiseCorrupt('USearch returned a key outside the canonical matrix');
    end;
    Items[I].Candidate.PassageID := Keys[I];
    Items[I].Candidate.Distance := Distances[I];
    Items[I].Row := Row;
  end;
  SortCandidates(Items);
  SetLength(Result, Count);
  for I := 0 to Count - 1 do Result[I] := Items[I].Candidate;
end;

end.
