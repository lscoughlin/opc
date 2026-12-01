{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: usearch_api
notes:
  - this binds only the pinned USearch 2.21.0 C API
  - the index handle and C options layout remain private
---
}
unit Opc.Vector.Usearch.API;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  SysUtils;

type
  TUsearchHandle = Pointer;
  TUsearchKey = QWord;
  TUsearchDistance = Single;
  TUsearchScalarKind = LongInt;
  TUsearchKeyArray = array of TUsearchKey;
  TUsearchDistanceArray = array of TUsearchDistance;

  EOpcUsearchError = class(Exception);

  IUsearchAPI = interface
    ['{EC7FE6A5-53E6-4DB1-9DA5-665492B15D08}']
    function Version: UTF8String;
    function Initialize(ADimensions, AConnectivity, AExpansionAdd,
      AExpansionSearch: QWord): TUsearchHandle;
    procedure FreeIndex(AIndex: TUsearchHandle);
    procedure Reserve(AIndex: TUsearchHandle; ACapacity: QWord);
    procedure Add(AIndex: TUsearchHandle; AKey: TUsearchKey;
      const AVector: array of Single);
    procedure Save(AIndex: TUsearchHandle; const APath: UTF8String);
    procedure Load(AIndex: TUsearchHandle; const APath: UTF8String);
    procedure View(AIndex: TUsearchHandle; const APath: UTF8String);
    procedure ValidateSerialized(const APath: UTF8String;
      ADimensions, ACount: QWord);
    function Metadata(const APath: UTF8String; out ADimensions,
      AConnectivity, AExpansionAdd, AExpansionSearch: QWord;
      out AMetric, AScalar: LongInt): Boolean;
    function Size(AIndex: TUsearchHandle): QWord;
    function Dimensions(AIndex: TUsearchHandle): QWord;
    function Connectivity(AIndex: TUsearchHandle): QWord;
    function Contains(AIndex: TUsearchHandle; AKey: TUsearchKey): Boolean;
    function Search(AIndex: TUsearchHandle; const AQuery: array of Single;
      ACount: QWord; out AKeys: TUsearchKeyArray;
      out ADistances: TUsearchDistanceArray): QWord;
  end;

function LoadUsearchLibrary(const APath: UTF8String): IUsearchAPI;

const
  USEARCH_METRIC_COSINE = 1;
  USEARCH_SCALAR_FLOAT32 = 1;

implementation

uses
  Classes, DynLibs;

const
  USEARCH_C_API_VERSION = '2.21.0';

{$PACKRECORDS C}
type
  TUsearchMetric = function(A, B: Pointer): Single; cdecl;
  TUsearchOptions = record
    MetricKind: LongInt;
    Metric: TUsearchMetric;
    Quantization: LongInt;
    Dimensions: SizeUInt;
    Connectivity: SizeUInt;
    ExpansionAdd: SizeUInt;
    ExpansionSearch: SizeUInt;
    Multi: Boolean;
  end;
{$PACKRECORDS DEFAULT}

type
  TUsearchVersionProc = function: PAnsiChar; cdecl;
  TUsearchInitProc = function(var AOptions: TUsearchOptions;
    var AError: PAnsiChar): TUsearchHandle; cdecl;
  TUsearchFreeProc = procedure(AIndex: TUsearchHandle;
    var AError: PAnsiChar); cdecl;
  TUsearchReserveProc = procedure(AIndex: TUsearchHandle; ACapacity: SizeUInt;
    var AError: PAnsiChar); cdecl;
  TUsearchAddProc = procedure(AIndex: TUsearchHandle; AKey: TUsearchKey;
    AVector: Pointer; AScalar: LongInt; var AError: PAnsiChar); cdecl;
  TUsearchPathProc = procedure(AIndex: TUsearchHandle; APath: PAnsiChar;
    var AError: PAnsiChar); cdecl;
  TUsearchMetadataProc = procedure(APath: PAnsiChar;
    var AOptions: TUsearchOptions; var AError: PAnsiChar); cdecl;
  TUsearchCountProc = function(AIndex: TUsearchHandle;
    var AError: PAnsiChar): SizeUInt; cdecl;
  TUsearchContainsProc = function(AIndex: TUsearchHandle; AKey: TUsearchKey;
    var AError: PAnsiChar): Boolean; cdecl;
  TUsearchSearchProc = function(AIndex: TUsearchHandle; AQuery: Pointer;
    AScalar: LongInt; ACount: SizeUInt; AKeys: Pointer; ADistances: Pointer;
    var AError: PAnsiChar): SizeUInt; cdecl;

  TUsearchLibrary = class(TInterfacedObject, IUsearchAPI)
  private
    FLibrary: TLibHandle;
    FVersion: UTF8String;
    FVersionProc: TUsearchVersionProc;
    FInitProc: TUsearchInitProc;
    FFreeProc: TUsearchFreeProc;
    FReserveProc: TUsearchReserveProc;
    FAddProc: TUsearchAddProc;
    FSaveProc: TUsearchPathProc;
    FLoadProc: TUsearchPathProc;
    FViewProc: TUsearchPathProc;
    FMetadataProc: TUsearchMetadataProc;
    FSizeProc: TUsearchCountProc;
    FDimensionsProc: TUsearchCountProc;
    FConnectivityProc: TUsearchCountProc;
    FContainsProc: TUsearchContainsProc;
    FSearchProc: TUsearchSearchProc;
    procedure LoadSymbols;
    procedure LoadSymbol(var ATarget; const AName: PAnsiChar);
    procedure CheckError(const AOperation: string; AError: PAnsiChar);
  public
    constructor Create(const APath: UTF8String);
    destructor Destroy; override;
    function Version: UTF8String;
    function Initialize(ADimensions, AConnectivity, AExpansionAdd,
      AExpansionSearch: QWord): TUsearchHandle;
    procedure FreeIndex(AIndex: TUsearchHandle);
    procedure Reserve(AIndex: TUsearchHandle; ACapacity: QWord);
    procedure Add(AIndex: TUsearchHandle; AKey: TUsearchKey;
      const AVector: array of Single);
    procedure Save(AIndex: TUsearchHandle; const APath: UTF8String);
    procedure Load(AIndex: TUsearchHandle; const APath: UTF8String);
    procedure View(AIndex: TUsearchHandle; const APath: UTF8String);
    procedure ValidateSerialized(const APath: UTF8String;
      ADimensions, ACount: QWord);
    function Metadata(const APath: UTF8String; out ADimensions,
      AConnectivity, AExpansionAdd, AExpansionSearch: QWord;
      out AMetric, AScalar: LongInt): Boolean;
    function Size(AIndex: TUsearchHandle): QWord;
    function Dimensions(AIndex: TUsearchHandle): QWord;
    function Connectivity(AIndex: TUsearchHandle): QWord;
    function Contains(AIndex: TUsearchHandle; AKey: TUsearchKey): Boolean;
    function Search(AIndex: TUsearchHandle; const AQuery: array of Single;
      ACount: QWord; out AKeys: TUsearchKeyArray;
      out ADistances: TUsearchDistanceArray): QWord;
  end;

procedure RequirePointer(AValue: Pointer; const AName: string);
begin
  if AValue = nil then
    raise EOpcUsearchError.Create('USearch did not provide ' + AName);
end;

constructor TUsearchLibrary.Create(const APath: UTF8String);
begin
  inherited Create;
  if APath = '' then
    raise EOpcUsearchError.Create('USEARCH_LIBRARY_PATH is empty');
  FLibrary := LoadLibrary(PChar(string(APath)));
  if FLibrary = NilHandle then
    raise EOpcUsearchError.Create('Cannot load pinned USearch library: ' + string(APath));
  try
    LoadSymbols;
    FVersion := UTF8String(FVersionProc());
    if FVersion <> USEARCH_C_API_VERSION then
      raise EOpcUsearchError.Create('USearch version does not match 2.21.0');
  except
    UnloadLibrary(FLibrary);
    FLibrary := NilHandle;
    raise;
  end;
end;

destructor TUsearchLibrary.Destroy;
begin
  if FLibrary <> NilHandle then UnloadLibrary(FLibrary);
  inherited Destroy;
end;

procedure TUsearchLibrary.LoadSymbol(var ATarget; const AName: PAnsiChar);
var
  Address: Pointer;
begin
  Address := GetProcedureAddress(FLibrary, AName);
  RequirePointer(Address, string(AName));
  Move(Address, ATarget, SizeOf(Address));
end;

procedure TUsearchLibrary.LoadSymbols;
begin
  LoadSymbol(FVersionProc, 'usearch_version');
  LoadSymbol(FInitProc, 'usearch_init');
  LoadSymbol(FFreeProc, 'usearch_free');
  LoadSymbol(FReserveProc, 'usearch_reserve');
  LoadSymbol(FAddProc, 'usearch_add');
  LoadSymbol(FSaveProc, 'usearch_save');
  LoadSymbol(FLoadProc, 'usearch_load');
  LoadSymbol(FViewProc, 'usearch_view');
  LoadSymbol(FMetadataProc, 'usearch_metadata');
  LoadSymbol(FSizeProc, 'usearch_size');
  LoadSymbol(FDimensionsProc, 'usearch_dimensions');
  LoadSymbol(FConnectivityProc, 'usearch_connectivity');
  LoadSymbol(FContainsProc, 'usearch_contains');
  LoadSymbol(FSearchProc, 'usearch_search');
end;

procedure TUsearchLibrary.CheckError(const AOperation: string; AError: PAnsiChar);
begin
  if AError <> nil then
    raise EOpcUsearchError.Create(AOperation + ': ' + string(AnsiString(AError)));
end;

function TUsearchLibrary.Version: UTF8String;
begin
  Result := FVersion;
end;

function TUsearchLibrary.Initialize(ADimensions, AConnectivity, AExpansionAdd,
  AExpansionSearch: QWord): TUsearchHandle;
var
  Options: TUsearchOptions;
  Error: PAnsiChar;
begin
  FillChar(Options, SizeOf(Options), 0);
  Options.MetricKind := USEARCH_METRIC_COSINE;
  Options.Quantization := USEARCH_SCALAR_FLOAT32;
  Options.Dimensions := ADimensions;
  Options.Connectivity := AConnectivity;
  Options.ExpansionAdd := AExpansionAdd;
  Options.ExpansionSearch := AExpansionSearch;
  Error := nil;
  Result := FInitProc(Options, Error);
  CheckError('usearch_init', Error);
  if Result = nil then raise EOpcUsearchError.Create('usearch_init returned no index');
end;

procedure TUsearchLibrary.FreeIndex(AIndex: TUsearchHandle);
var
  Error: PAnsiChar;
begin
  if AIndex = nil then Exit;
  Error := nil;
  FFreeProc(AIndex, Error);
  CheckError('usearch_free', Error);
end;

procedure TUsearchLibrary.Reserve(AIndex: TUsearchHandle; ACapacity: QWord);
var
  Error: PAnsiChar;
begin
  Error := nil;
  FReserveProc(AIndex, ACapacity, Error);
  CheckError('usearch_reserve', Error);
end;

procedure TUsearchLibrary.Add(AIndex: TUsearchHandle; AKey: TUsearchKey;
  const AVector: array of Single);
var
  Error: PAnsiChar;
begin
  Error := nil;
  FAddProc(AIndex, AKey, @AVector[0], USEARCH_SCALAR_FLOAT32, Error);
  CheckError('usearch_add', Error);
end;

procedure TUsearchLibrary.Save(AIndex: TUsearchHandle; const APath: UTF8String);
var
  Error: PAnsiChar;
  Path: UTF8String;
begin
  Path := APath + #0;
  Error := nil;
  FSaveProc(AIndex, PAnsiChar(Path), Error);
  CheckError('usearch_save', Error);
end;

procedure TUsearchLibrary.Load(AIndex: TUsearchHandle; const APath: UTF8String);
var
  Error: PAnsiChar;
  Path: UTF8String;
begin
  Path := APath + #0;
  Error := nil;
  FLoadProc(AIndex, PAnsiChar(Path), Error);
  CheckError('usearch_load', Error);
end;

procedure TUsearchLibrary.View(AIndex: TUsearchHandle; const APath: UTF8String);
var
  Error: PAnsiChar;
  Path: UTF8String;
begin
  Path := APath + #0;
  Error := nil;
  FViewProc(AIndex, PAnsiChar(Path), Error);
  CheckError('usearch_view', Error);
end;

function HeaderUInt16(const ABytes: array of Byte; AOffset: SizeInt): QWord;
begin
  Result := QWord(ABytes[AOffset]) or (QWord(ABytes[AOffset + 1]) shl 8);
end;

function HeaderUInt32(const ABytes: array of Byte; AOffset: SizeInt): QWord;
begin
  Result := QWord(ABytes[AOffset]) or (QWord(ABytes[AOffset + 1]) shl 8) or
    (QWord(ABytes[AOffset + 2]) shl 16) or
    (QWord(ABytes[AOffset + 3]) shl 24);
end;

function HeaderUInt64(const ABytes: array of Byte; AOffset: SizeInt): QWord;
var
  I: SizeInt;
begin
  Result := 0;
  for I := 0 to 7 do Result := Result or (QWord(ABytes[AOffset + I]) shl (I * 8));
end;

procedure TUsearchLibrary.ValidateSerialized(const APath: UTF8String;
  ADimensions, ACount: QWord);
var
  Stream: TFileStream;
  Header: array[0..63] of Byte;
  Prefix: array[0..7] of Byte;
  HeaderOffset: QWord;
  VectorBytes: QWord;
begin
  try
    Stream := TFileStream.Create(string(APath), fmOpenRead or fmShareDenyNone);
  except
    on E: Exception do
      raise EOpcUsearchError.Create('Cannot read USearch serialization header: ' + E.Message);
  end;
  try
    if Stream.Size < SizeOf(Prefix) + SizeOf(Header) then
      raise EOpcUsearchError.Create('USearch serialization header is truncated');
    Stream.ReadBuffer(Prefix, SizeOf(Prefix));
    if ADimensions > High(LongWord) div 4 then
      raise EOpcUsearchError.Create('USearch vector dimensions exceed the pinned file format');
    if (HeaderUInt32(Prefix, 0) <> ACount) or
       (HeaderUInt32(Prefix, 4) <> ADimensions * 4) then
      raise EOpcUsearchError.Create('USearch serialized vector matrix dimensions are inconsistent');
    if (ACount <> 0) and (ADimensions > (High(QWord) - 8) div ACount div 4) then
      raise EOpcUsearchError.Create('USearch serialized dimensions overflow');
    VectorBytes := ACount * ADimensions * 4;
    HeaderOffset := 8 + VectorBytes;
    if (HeaderOffset > QWord(Stream.Size)) or
       (QWord(Stream.Size) - HeaderOffset < SizeOf(Header)) then
      raise EOpcUsearchError.Create('USearch serialization header is truncated');
    Stream.Position := Int64(HeaderOffset);
    Stream.ReadBuffer(Header, SizeOf(Header));
  finally
    Stream.Free;
  end;
  if (Header[0] <> Ord('u')) or (Header[1] <> Ord('s')) or
     (Header[2] <> Ord('e')) or (Header[3] <> Ord('a')) or
     (Header[4] <> Ord('r')) or (Header[5] <> Ord('c')) or
     (Header[6] <> Ord('h')) then
    raise EOpcUsearchError.Create('USearch serialization magic is invalid');
  if (HeaderUInt16(Header, 7) <> 2) or (HeaderUInt16(Header, 9) <> 21) or
     (HeaderUInt16(Header, 11) <> 0) then
    raise EOpcUsearchError.Create('USearch serialization version is not 2.21.0');
  if (Header[13] <> Ord('c')) or (Header[14] <> 11) or
     (Header[15] <> 14) or (Header[16] <> 15) then begin
    raise EOpcUsearchError.Create('USearch serialized types are unsupported: ' +
      IntToStr(Header[13]) + '/' + IntToStr(Header[14]) + '/' +
      IntToStr(Header[15]) + '/' + IntToStr(Header[16]));
  end;
  if (HeaderUInt64(Header, 17) <> ACount) or
     (HeaderUInt64(Header, 25) <> 0) or
     (HeaderUInt64(Header, 33) <> ADimensions) then
    raise EOpcUsearchError.Create('USearch serialized counts or dimensions are inconsistent');
end;

function TUsearchLibrary.Metadata(const APath: UTF8String; out ADimensions,
  AConnectivity, AExpansionAdd, AExpansionSearch: QWord;
  out AMetric, AScalar: LongInt): Boolean;
var
  Options: TUsearchOptions;
  Error: PAnsiChar;
  Path: UTF8String;
begin
  FillChar(Options, SizeOf(Options), 0);
  Path := APath + #0;
  Error := nil;
  FMetadataProc(PAnsiChar(Path), Options, Error);
  CheckError('usearch_metadata', Error);
  ADimensions := Options.Dimensions;
  AConnectivity := Options.Connectivity;
  AExpansionAdd := Options.ExpansionAdd;
  AExpansionSearch := Options.ExpansionSearch;
  AMetric := Options.MetricKind;
  AScalar := Options.Quantization;
  Result := True;
end;

function TUsearchLibrary.Size(AIndex: TUsearchHandle): QWord;
var
  Error: PAnsiChar;
begin
  Error := nil;
  Result := FSizeProc(AIndex, Error);
  CheckError('usearch_size', Error);
end;

function TUsearchLibrary.Dimensions(AIndex: TUsearchHandle): QWord;
var
  Error: PAnsiChar;
begin
  Error := nil;
  Result := FDimensionsProc(AIndex, Error);
  CheckError('usearch_dimensions', Error);
end;

function TUsearchLibrary.Connectivity(AIndex: TUsearchHandle): QWord;
var
  Error: PAnsiChar;
begin
  Error := nil;
  Result := FConnectivityProc(AIndex, Error);
  CheckError('usearch_connectivity', Error);
end;

function TUsearchLibrary.Contains(AIndex: TUsearchHandle;
  AKey: TUsearchKey): Boolean;
var
  Error: PAnsiChar;
begin
  Error := nil;
  Result := FContainsProc(AIndex, AKey, Error);
  CheckError('usearch_contains', Error);
end;

function TUsearchLibrary.Search(AIndex: TUsearchHandle;
  const AQuery: array of Single; ACount: QWord;
  out AKeys: TUsearchKeyArray;
  out ADistances: TUsearchDistanceArray): QWord;
var
  Error: PAnsiChar;
begin
  if ACount = 0 then begin
    AKeys := nil;
    ADistances := nil;
    Exit(0);
  end;
  if ACount > QWord(High(SizeInt)) then
    raise EOpcUsearchError.Create('USearch result count exceeds the host array range');
  SetLength(AKeys, SizeInt(ACount));
  SetLength(ADistances, SizeInt(ACount));
  Error := nil;
  Result := FSearchProc(AIndex, @AQuery[0], USEARCH_SCALAR_FLOAT32,
    SizeUInt(ACount), @AKeys[0], @ADistances[0], Error);
  CheckError('usearch_search', Error);
  if Result > ACount then
    raise EOpcUsearchError.Create('USearch returned more results than requested');
  SetLength(AKeys, SizeInt(Result));
  SetLength(ADistances, SizeInt(Result));
end;

function LoadUsearchLibrary(const APath: UTF8String): IUsearchAPI;
begin
  Result := TUsearchLibrary.Create(APath);
end;

end.
