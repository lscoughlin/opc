{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: vector_matrix
notes:
  - this reads and writes canonical little-endian float32 vector rows
  - row identifiers come from the SQLite passage mapping
---
}
unit Opc.Vector.Matrix;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  Opc.Core.Cancellation, Opc.Core.Types;

type
  IVectorMatrix = interface
    ['{0B5BCB1A-5A42-4B75-ACB0-4D2F8A782597}']
    function Dimensions: QWord;
    function Rows: QWord;
    function PassageIDAt(ARow: QWord): TOpcPassageID;
    function RowForPassageID(APassageID: TOpcPassageID): QWord;
    procedure ReadRowInto(ARow: QWord; var AVector: TSingleVector);
  end;

procedure WriteCanonicalVectorMatrix(const APath: UTF8String;
  ADimensions: QWord; const APassageIDs: TPassageIDArray;
  const AVectors: TEmbeddingBatch);
function OpenVectorMatrix(const APath: UTF8String; ADimensions: QWord;
  const APassageIDs: TPassageIDArray;
  const ACancellation: IOpcCancellationToken = nil;
  AFormatVersion: QWord = 1): IVectorMatrix;
procedure ValidateUnitVector(const AVector: TSingleVector; ADimensions: QWord;
  const AContext: string; ABundleData: Boolean);

implementation

uses
  BaseUnix, Classes, Math, SysUtils, Unix, Opc.Core.Checked, Opc.Core.Errors;

type
  TRowEntry = record
    PassageID: TOpcPassageID;
    Row: QWord;
  end;
  TRowEntryArray = array of TRowEntry;

  TVectorMatrix = class(TInterfacedObject, IVectorMatrix)
  private
    FPath: UTF8String;
    FDimensions: QWord;
    FPassageIDs: TPassageIDArray;
    FRowsByID: TRowEntryArray;
    FRowBuffer: TBytes;
    FStream: TFileStream;
    FCriticalSection: TRTLCriticalSection;
    procedure BuildLookup;
  public
    constructor Create(const APath: UTF8String; ADimensions: QWord;
      const APassageIDs: TPassageIDArray;
      const ACancellation: IOpcCancellationToken);
    destructor Destroy; override;
    function Dimensions: QWord;
    function Rows: QWord;
    function PassageIDAt(ARow: QWord): TOpcPassageID;
    function RowForPassageID(APassageID: TOpcPassageID): QWord;
    procedure ReadRowInto(ARow: QWord; var AVector: TSingleVector);
  end;

procedure RaiseInput(const AMessage: string);
begin
  raise EOpcCoreError.Create(cekInvalidArgument, AMessage);
end;

procedure RaiseCorrupt(const AMessage: string);
begin
  raise EOpcServiceError.Create(secBundleCorrupt, AMessage);
end;

procedure EncodeSingleLE(AValue: Single; var ABytes: TBytes; AOffset: SizeInt);
var
  Bits: LongWord;
begin
  Move(AValue, Bits, SizeOf(Bits));
  ABytes[AOffset] := Byte(Bits and $ff);
  ABytes[AOffset + 1] := Byte((Bits shr 8) and $ff);
  ABytes[AOffset + 2] := Byte((Bits shr 16) and $ff);
  ABytes[AOffset + 3] := Byte((Bits shr 24) and $ff);
end;

function DecodeSingleLE(const ABytes: TBytes; AOffset: SizeInt): Single;
var
  Bits: LongWord;
begin
  Bits := LongWord(ABytes[AOffset]) or
    (LongWord(ABytes[AOffset + 1]) shl 8) or
    (LongWord(ABytes[AOffset + 2]) shl 16) or
    (LongWord(ABytes[AOffset + 3]) shl 24);
  Move(Bits, Result, SizeOf(Result));
end;

procedure ValidateUnitVector(const AVector: TSingleVector; ADimensions: QWord;
  const AContext: string; ABundleData: Boolean);
var
  Value: Single;
  NormSquared: Double;
  I: SizeInt;
begin
  if ADimensions = 0 then begin
    if ABundleData then RaiseCorrupt(AContext + ' has zero dimensions')
    else RaiseInput(AContext + ' has zero dimensions');
  end;
  if QWord(Length(AVector)) <> ADimensions then begin
    if ABundleData then RaiseCorrupt(AContext + ' has a wrong vector length')
    else RaiseInput(AContext + ' has a wrong vector length');
  end;
  NormSquared := 0.0;
  for I := 0 to High(AVector) do begin
    Value := AVector[I];
    if IsNan(Value) or IsInfinite(Value) then begin
      if ABundleData then RaiseCorrupt(AContext + ' has a non-finite vector value')
      else RaiseInput(AContext + ' has a non-finite vector value');
    end;
    NormSquared := NormSquared + (Value * 1.0) * Value;
  end;
  if IsNan(NormSquared) or IsInfinite(NormSquared) or
     (Abs(Sqrt(NormSquared) - 1.0) > 0.0001) then begin
    if ABundleData then RaiseCorrupt(AContext + ' is not L2 normalized')
    else RaiseInput(AContext + ' is not L2 normalized');
  end;
end;

procedure SiftDown(var AValues: TRowEntryArray; AStart, AFinish: SizeInt);
var
  Root, Child: SizeInt;
  Swap: TRowEntry;
begin
  if AFinish <= 0 then Exit;
  Root := AStart;
  while (Root <= (AFinish - 1) div 2) do begin
    Child := Root * 2 + 1;
    if (Child < AFinish) and
       (AValues[Child].PassageID < AValues[Child + 1].PassageID) then
      Inc(Child);
    if AValues[Root].PassageID >= AValues[Child].PassageID then Exit;
    Swap := AValues[Root];
    AValues[Root] := AValues[Child];
    AValues[Child] := Swap;
    Root := Child;
  end;
end;

procedure SortRowsByID(var AValues: TRowEntryArray);
var
  StartAt, Finish: SizeInt;
  Swap: TRowEntry;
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

procedure WriteCanonicalVectorMatrix(const APath: UTF8String;
  ADimensions: QWord; const APassageIDs: TPassageIDArray;
  const AVectors: TEmbeddingBatch);
var
  OutputStream: THandleStream;
  Seen: TRowEntryArray;
  PathInfo: Stat;
  FileDescriptor: cint;
  OwnsPath: Boolean;
  BytesNeeded: QWord;
  RowByteCount: QWord;
  RowBytes: TBytes;
  I, J: SizeInt;
begin
  if (APath = '') or (Pos(#0, string(APath)) <> 0) then
    RaiseInput('Vector matrix path is empty or contains NUL');
  if ADimensions = 0 then RaiseInput('Vector matrix dimensions are zero');
  if ADimensions > QWord(High(SizeInt)) then
    raise EOpcCoreError.Create(cekArithmeticOverflow,
      'Vector dimensions exceed the supported array size');
  if Length(APassageIDs) <> Length(AVectors) then
    RaiseInput('Vector row and passage ID counts differ');
  BytesNeeded := CheckedVectorBytes(Length(AVectors), ADimensions, 4);
  RowByteCount := CheckedMultiplyUInt64(ADimensions, 4,
    'Vector row byte count');
  if RowByteCount > QWord(High(SizeInt)) then
    raise EOpcCoreError.Create(cekArithmeticOverflow,
      'Vector row exceeds the supported array size');
  if BytesNeeded > QWord(High(Int64)) then
    raise EOpcCoreError.Create(cekArithmeticOverflow,
      'Vector matrix exceeds the supported stream size');
  Seen := nil;
  SetLength(Seen, Length(APassageIDs));
  for I := 0 to High(APassageIDs) do begin
    if APassageIDs[I] > TOpcPassageID(High(Int64)) then
      RaiseInput('Passage ID exceeds the signed 63-bit range');
    Seen[I].PassageID := APassageIDs[I];
    Seen[I].Row := QWord(I);
    ValidateUnitVector(AVectors[I], ADimensions,
      'Vector row ' + IntToStr(I), False);
  end;
  SortRowsByID(Seen);
  for I := 1 to High(Seen) do
    if Seen[I - 1].PassageID = Seen[I].PassageID then
      RaiseInput('Passage IDs in the vector matrix are not unique');
  if fpLStat(PChar(string(APath)), PathInfo) = 0 then
    RaiseInput('Vector matrix path already exists');
  FileDescriptor := fpOpen(PChar(string(APath)), O_CREAT or O_EXCL or O_WRONLY,
    &600);
  if FileDescriptor < 0 then
    RaiseInput('Cannot reserve vector matrix output path');
  OwnsPath := True;
  OutputStream := nil;
  try
    OutputStream := THandleStream.Create(FileDescriptor);
    RowBytes := nil;
    SetLength(RowBytes, SizeInt(RowByteCount));
    for I := 0 to High(AVectors) do begin
      for J := 0 to High(AVectors[I]) do
        EncodeSingleLE(AVectors[I][J], RowBytes, J * 4);
      if Length(RowBytes) > 0 then
        OutputStream.WriteBuffer(RowBytes[0], Length(RowBytes));
    end;
    if QWord(OutputStream.Size) <> BytesNeeded then
      raise EOpcCoreError.Create(cekInvariantViolation,
        'Vector matrix byte count differs from its declared layout');
  except
    if OutputStream <> nil then OutputStream.Free
    else fpClose(FileDescriptor);
    if OwnsPath then DeleteFile(string(APath));
    raise;
  end;
  OutputStream.Free;
end;

constructor TVectorMatrix.Create(const APath: UTF8String; ADimensions: QWord;
  const APassageIDs: TPassageIDArray;
  const ACancellation: IOpcCancellationToken);
var
  BytesNeeded: QWord;
  Vector: TSingleVector;
  I: SizeInt;
begin
  inherited Create;
  InitCriticalSection(FCriticalSection);
  FPath := APath;
  FDimensions := ADimensions;
  FPassageIDs := Copy(APassageIDs);
  FRowsByID := nil;
  FStream := nil;
  if (FPath = '') or (FDimensions = 0) then
    RaiseInput('Vector matrix path and dimensions must be set');
  if Pos(#0, string(FPath)) <> 0 then
    RaiseInput('Vector matrix path contains NUL');
  if FDimensions > QWord(High(SizeInt)) then
    RaiseCorrupt('Vector dimensions exceed the supported array size');
  BytesNeeded := CheckedMultiplyUInt64(FDimensions, 4, 'Vector row width');
  if BytesNeeded > QWord(High(SizeInt)) then
    RaiseCorrupt('Vector row exceeds the supported array size');
  BytesNeeded := CheckedVectorBytes(Length(FPassageIDs), FDimensions, 4);
  if BytesNeeded > QWord(High(Int64)) then
    RaiseCorrupt('Vector matrix byte count exceeds the supported stream size');
  BuildLookup;
  try
    FStream := TFileStream.Create(string(FPath), fmOpenRead or fmShareDenyNone);
  except
    on E: Exception do
      RaiseCorrupt('Cannot open vector matrix: ' + E.Message);
  end;
  if QWord(FStream.Size) <> BytesNeeded then begin
    FStream.Free;
    FStream := nil;
    RaiseCorrupt('Vector matrix size does not match its declared layout');
  end;
  SetLength(Vector, SizeInt(FDimensions));
  SetLength(FRowBuffer, SizeInt(CheckedMultiplyUInt64(FDimensions, 4,
    'Vector row width')));
  for I := 0 to High(FPassageIDs) do begin
    if FPassageIDs[I] > TOpcPassageID(High(Int64)) then
      RaiseCorrupt('Vector passage ID exceeds the signed 63-bit range');
    if ACancellation <> nil then ACancellation.ThrowIfCancelled;
    ReadRowInto(QWord(I), Vector);
    ValidateUnitVector(Vector, FDimensions,
      'Vector row ' + UIntToStr(QWord(I)), True);
  end;
end;

destructor TVectorMatrix.Destroy;
begin
  FStream.Free;
  DoneCriticalSection(FCriticalSection);
  inherited Destroy;
end;

procedure TVectorMatrix.BuildLookup;
var
  I: SizeInt;
begin
  FRowsByID := nil;
  SetLength(FRowsByID, Length(FPassageIDs));
  for I := 0 to High(FPassageIDs) do begin
    FRowsByID[I].PassageID := FPassageIDs[I];
    FRowsByID[I].Row := QWord(I);
  end;
  SortRowsByID(FRowsByID);
  for I := 1 to High(FRowsByID) do
    if FRowsByID[I - 1].PassageID = FRowsByID[I].PassageID then
      RaiseCorrupt('Vector passage IDs are not unique');
end;

function TVectorMatrix.Dimensions: QWord;
begin
  Result := FDimensions;
end;

function TVectorMatrix.Rows: QWord;
begin
  Result := Length(FPassageIDs);
end;

function TVectorMatrix.PassageIDAt(ARow: QWord): TOpcPassageID;
begin
  if ARow >= QWord(Length(FPassageIDs)) then
    RaiseCorrupt('Vector row is outside the matrix');
  Result := FPassageIDs[SizeInt(ARow)];
end;

function TVectorMatrix.RowForPassageID(APassageID: TOpcPassageID): QWord;
var
  LowAt, HighAt, Mid: SizeInt;
begin
  LowAt := 0;
  HighAt := High(FRowsByID);
  while LowAt <= HighAt do begin
    Mid := LowAt + (HighAt - LowAt) div 2;
    if FRowsByID[Mid].PassageID = APassageID then Exit(FRowsByID[Mid].Row);
    if FRowsByID[Mid].PassageID < APassageID then LowAt := Mid + 1
    else HighAt := Mid - 1;
  end;
  RaiseCorrupt('Passage ID is absent from the canonical vector mapping');
end;

procedure TVectorMatrix.ReadRowInto(ARow: QWord; var AVector: TSingleVector);
var
  ByteOffset: QWord;
  I: SizeInt;
begin
  if ARow >= QWord(Length(FPassageIDs)) then
    RaiseCorrupt('Vector row is outside the matrix');
  if QWord(Length(AVector)) <> FDimensions then
    SetLength(AVector, SizeInt(FDimensions));
  ByteOffset := CheckedMultiplyUInt64(ARow,
    CheckedMultiplyUInt64(FDimensions, 4, 'Vector row width'),
    'Vector row byte offset');
  if ByteOffset > QWord(High(Int64)) then
    RaiseCorrupt('Vector row offset exceeds the supported stream size');
  EnterCriticalSection(FCriticalSection);
  try
    FStream.Position := Int64(ByteOffset);
    if Length(FRowBuffer) > 0 then
      FStream.ReadBuffer(FRowBuffer[0], Length(FRowBuffer));
    for I := 0 to High(AVector) do
      AVector[I] := DecodeSingleLE(FRowBuffer, I * 4);
  finally
    LeaveCriticalSection(FCriticalSection);
  end;
end;

function OpenVectorMatrix(const APath: UTF8String; ADimensions: QWord;
  const APassageIDs: TPassageIDArray;
  const ACancellation: IOpcCancellationToken; AFormatVersion: QWord): IVectorMatrix;
begin
  if AFormatVersion <> 1 then
    RaiseCorrupt('Vector matrix format version is unsupported');
  Result := TVectorMatrix.Create(APath, ADimensions, APassageIDs,
    ACancellation);
end;

end.
