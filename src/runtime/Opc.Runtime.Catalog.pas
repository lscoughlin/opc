{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: runtime_catalog
notes:
  - a generation is published only after every allowed bundle is verified
  - embedding sessions are shared by complete profile identity
---
}
unit Opc.Runtime.Catalog;

{$mode delphi}{$H+}
{$interfaces com}

interface

uses
  Opc.Core.Interfaces, Opc.Core.Types, Opc.Runtime.Config,
  Opc.Store.SQLite.API, Opc.Vector.Usearch.API;

type
  IRuntimeResourceFactory = interface
    ['{C7544AE3-949A-4B2F-AB9F-47BD6BF8F39A}']
    function OpenBundle(const AIndex: TRuntimeIndex): IBundleReader;
    function OpenVectorIndex(const AReader: IBundleReader): IVectorIndex;
    function CreateEmbedder(const AProfile: TEmbeddingProfile;
      const AModel: TRuntimeModel): IEmbedder;
  end;

function CreateDefaultRuntimeResourceFactory: IRuntimeResourceFactory;
function BuildCatalogGeneration(const AConfig: TRuntimeConfig;
  AGeneration: QWord; const AFactory: IRuntimeResourceFactory): ICatalogGeneration;

implementation

uses
  Classes, SysUtils, fpjson, Opc.Bundle.Reader, Opc.Core.Errors,
  Opc.Embed.ONNX, Opc.Embed.Profile;

type
  TDefaultRuntimeResourceFactory = class(TInterfacedObject,
    IRuntimeResourceFactory)
  private
    FSQLite: ISQLiteLibrary;
    FUsearch: IUsearchAPI;
    FMaximumExactRows: QWord;
    FModelManifestPath: UTF8String;
    FRuntimePath: UTF8String;
    procedure EnsureLibraries;
  public
    constructor Create;
    function OpenBundle(const AIndex: TRuntimeIndex): IBundleReader;
    function OpenVectorIndex(const AReader: IBundleReader): IVectorIndex;
    function CreateEmbedder(const AProfile: TEmbeddingProfile;
      const AModel: TRuntimeModel): IEmbedder;
  end;

  TCatalogEntry = record
    Config: TRuntimeIndex;
    ReaderValue: IBundleReader;
    VectorValue: IVectorIndex;
    EmbedderValue: IEmbedder;
    Summary: TIndexSummary;
  end;

  TCatalogGeneration = class(TInterfacedObject, ICatalogGeneration)
  private
    FGeneration: QWord;
    FEntries: array of TCatalogEntry;
    FReadyForSemantic: Boolean;
    function FindIndex(const AName: UTF8String): SizeInt;
  public
    constructor Create(const AConfig: TRuntimeConfig; AGeneration: QWord;
      const AFactory: IRuntimeResourceFactory);
    function Generation: QWord;
    function IndexSummaries: TIndexSummaryArray;
    function Reader(const AIndexName: UTF8String): IBundleReader;
    function VectorIndex(const AIndexName: UTF8String): IVectorIndex;
    function EmbedderForIndex(const AIndexName: UTF8String): IEmbedder;
    function IsReadyForSemantic: Boolean;
  end;

function DefaultSQLitePath: UTF8String;
begin
  Result := UTF8String(GetEnvironmentVariable('OPC_SQLITE_LIBRARY_PATH'));
  if Result = '' then Result := UTF8String(GetEnvironmentVariable('SQLITE_LIBRARY_PATH'));
  if Result <> '' then Exit;
  {$IFDEF DARWIN}
  Result := '/usr/lib/libsqlite3.dylib';
  {$ELSE}
  Result := 'libsqlite3.so.0';
  {$ENDIF}
end;

function Modes(const ATextOnly: Boolean): TOpcStringArray;
begin
  if ATextOnly then begin
    SetLength(Result, 1);
    Result[0] := 'text';
  end else begin
    SetLength(Result, 3);
    Result[0] := 'text';
    Result[1] := 'vector';
    Result[2] := 'hybrid';
  end;
end;

function DefaultUsearchPath: UTF8String;
begin
  Result := UTF8String(GetEnvironmentVariable('OPC_USEARCH_LIBRARY_PATH'));
  if Result <> '' then Exit;
  {$IFDEF DARWIN}
  Result := 'out/usearch-build/libusearch.dylib';
  {$ELSE}
  Result := 'out/usearch-build/libusearch.so';
  {$ENDIF}
end;

constructor TDefaultRuntimeResourceFactory.Create;
var
  Value: UTF8String;
begin
  inherited Create;
  FMaximumExactRows := 100000;
  Value := UTF8String(GetEnvironmentVariable('OPC_MAX_EXACT_SCAN_ROWS'));
  if (Value <> '') and
     (not TryStrToQWord(string(Value), FMaximumExactRows) or
      (FMaximumExactRows = 0)) then
    raise EOpcServiceError.Create(secInvalidArguments,
      'OPC_MAX_EXACT_SCAN_ROWS must be an unsigned integer');
  FModelManifestPath := UTF8String(GetEnvironmentVariable(
    'OPC_MODEL_ASSETS_MANIFEST_PATH'));
  if FModelManifestPath = '' then
    FModelManifestPath := 'build/dependencies/model-assets.json';
  FRuntimePath := UTF8String(GetEnvironmentVariable(
    'OPC_ONNXRUNTIME_LIBRARY_PATH'));
end;

procedure TDefaultRuntimeResourceFactory.EnsureLibraries;
begin
  if FSQLite = nil then FSQLite := LoadSQLiteLibrary(DefaultSQLitePath);
  if FUsearch = nil then begin
    try
      FUsearch := LoadUsearchLibrary(DefaultUsearchPath);
    except
      FUsearch := nil;
    end;
  end;
end;

function TDefaultRuntimeResourceFactory.OpenBundle(
  const AIndex: TRuntimeIndex): IBundleReader;
var
  ReaderValue: IVerifiedBundle;
begin
  EnsureLibraries;
  ReaderValue := OpenVerifiedBundle(AIndex.BundleDirectory,
    TOpcOptionalString.Some(AIndex.ExpectedBundleDigest), FSQLite, FUsearch,
    FMaximumExactRows);
  Result := ReaderValue as IBundleReader;
end;

function TDefaultRuntimeResourceFactory.OpenVectorIndex(
  const AReader: IBundleReader): IVectorIndex;
var
  Verified: IVerifiedBundle;
begin
  if not Supports(AReader, IVerifiedBundle, Verified) then
    raise EOpcServiceError.Create(secInternalError,
      'Verified bundle does not expose its vector index');
  Result := Verified.VectorIndex;
end;

function TDefaultRuntimeResourceFactory.CreateEmbedder(
  const AProfile: TEmbeddingProfile; const AModel: TRuntimeModel): IEmbedder;
var
  Assets: TOpcEmbeddingAssets;
begin
  Assets := TOpcEmbeddingAssets.Create(AModel.Directory,
    FModelManifestPath, FRuntimePath);
  try
    Result := TOpcOnnxEmbedder.Create(Assets, AProfile);
  except
    Assets.Free;
    raise;
  end;
end;

function CreateDefaultRuntimeResourceFactory: IRuntimeResourceFactory;
begin
  Result := TDefaultRuntimeResourceFactory.Create;
end;

constructor TCatalogGeneration.Create(const AConfig: TRuntimeConfig;
  AGeneration: QWord; const AFactory: IRuntimeResourceFactory);
var
  I, J, ModelAt: SizeInt;
  Manifest: TBundleManifestData;
  Profile, ModelProfile: TEmbeddingProfile;
  Resolver: IDocumentResolver;
  EmbedderValue: IEmbedder;
  IsDegraded: Boolean;
begin
  inherited Create;
  FGeneration := AGeneration;
  FReadyForSemantic := True;
  IsDegraded := False;
  for I := 0 to High(AConfig.Indexes) do begin
    if not AConfig.Indexes[I].Allowed then Continue;
    SetLength(FEntries, Length(FEntries) + 1);
    J := High(FEntries);
    FEntries[J].Config := AConfig.Indexes[I];
    FEntries[J].ReaderValue := AFactory.OpenBundle(AConfig.Indexes[I]);
    Manifest := FEntries[J].ReaderValue.ManifestSnapshot;
    if Manifest.BundleDigest <> AConfig.Indexes[I].ExpectedBundleDigest then
      raise EOpcServiceError.Create(secBundleCorrupt,
        'Bundle digest differs from its external runtime pin');
    if not Supports(FEntries[J].ReaderValue, IDocumentResolver, Resolver) then
      raise EOpcServiceError.Create(secInternalError,
        'Verified bundle reader does not expose its document resolver');
    FEntries[J].VectorValue := AFactory.OpenVectorIndex(FEntries[J].ReaderValue);
    FEntries[J].Summary.Name := AConfig.Indexes[I].Name;
    FEntries[J].Summary.Description := AConfig.Indexes[I].Description;
    if not FEntries[J].Summary.Description.HasValue then
      FEntries[J].Summary.Description := Manifest.Description;
    FEntries[J].Summary.CorpusRevision := Manifest.CorpusRevision;
    FEntries[J].Summary.BundleDigest := Manifest.BundleDigest;
    FEntries[J].Summary.PackagedDocumentCount := Manifest.Counts.PackagedDocuments;
    FEntries[J].Summary.SearchableDocumentCount := Manifest.Counts.SearchableDocuments;
    FEntries[J].Summary.ChunkCount := Manifest.Counts.Chunks;
    FEntries[J].Summary.VectorCount := Manifest.Counts.Vectors;
    FEntries[J].Summary.AvailableModes := Modes(True);

    Profile := Manifest.Embedding;
    ModelAt := FindRuntimeModel(AConfig, Profile.ModelSha256,
      Profile.TokenizerSha256);
    if ModelAt < 0 then begin
      IsDegraded := True;
      if AConfig.SemanticReadiness = rsrRequired then
        raise EOpcServiceError.Create(secSemanticUnavailable,
          'No runtime model mapping matches an allowed bundle');
      Continue;
    end;
    ModelProfile := MiniLmEmbeddingProfile;
    if not EmbeddingProfilesEqual(Profile, ModelProfile) then
      raise EOpcServiceError.Create(secBundleCorrupt,
        'Bundle embedding profile is incompatible with the local ONNX model');

    EmbedderValue := nil;
    for J := 0 to High(FEntries) - 1 do
      if (FEntries[J].EmbedderValue <> nil) and
         EmbeddingProfilesEqual(FEntries[J].EmbedderValue.Profile, Profile) then begin
        EmbedderValue := FEntries[J].EmbedderValue;
        Break;
      end;
    if EmbedderValue = nil then begin
      try
        EmbedderValue := AFactory.CreateEmbedder(Profile, AConfig.Models[ModelAt]);
      except
        on E: EOpcServiceError do begin
          if (E.Code <> secSemanticUnavailable) or
             (AConfig.SemanticReadiness <> rsrTextOnlyAllowed) then raise;
          IsDegraded := True;
        end;
      end;
    end;
    FEntries[High(FEntries)].EmbedderValue := EmbedderValue;
    if EmbedderValue <> nil then begin
      if not EmbeddingProfilesEqual(EmbedderValue.Profile, Profile) then
        raise EOpcServiceError.Create(secBundleCorrupt,
          'Embedder profile differs from the bundle profile');
      FEntries[High(FEntries)].Summary.AvailableModes := Modes(False);
    end;
  end;
  if IsDegraded then FReadyForSemantic := False;
end;

function TCatalogGeneration.FindIndex(const AName: UTF8String): SizeInt;
var I: SizeInt;
begin
  for I := 0 to High(FEntries) do
    if FEntries[I].Config.Name = AName then Exit(I);
  Result := -1;
end;

function TCatalogGeneration.Generation: QWord;
begin Result := FGeneration end;

function TCatalogGeneration.IndexSummaries: TIndexSummaryArray;
var I: SizeInt;
begin
  SetLength(Result, Length(FEntries));
  for I := 0 to High(FEntries) do begin
    Result[I] := FEntries[I].Summary;
    Result[I].AvailableModes := Copy(FEntries[I].Summary.AvailableModes);
  end;
end;

function TCatalogGeneration.Reader(const AIndexName: UTF8String): IBundleReader;
var I: SizeInt;
begin
  I := FindIndex(AIndexName);
  if I < 0 then raise EOpcServiceError.Create(secIndexNotFound,
    'The requested index is not in this catalog generation');
  Result := FEntries[I].ReaderValue;
end;

function TCatalogGeneration.VectorIndex(const AIndexName: UTF8String): IVectorIndex;
var I: SizeInt;
begin
  I := FindIndex(AIndexName);
  if I < 0 then raise EOpcServiceError.Create(secIndexNotFound,
    'The requested index is not in this catalog generation');
  if FEntries[I].VectorValue = nil then raise EOpcServiceError.Create(
    secSemanticUnavailable, 'The index vector search is unavailable');
  Result := FEntries[I].VectorValue;
end;

function TCatalogGeneration.EmbedderForIndex(const AIndexName: UTF8String): IEmbedder;
var I: SizeInt;
begin
  I := FindIndex(AIndexName);
  if I < 0 then raise EOpcServiceError.Create(secIndexNotFound,
    'The requested index is not in this catalog generation');
  if FEntries[I].EmbedderValue = nil then raise EOpcServiceError.Create(
    secSemanticUnavailable, 'The index embedding model is unavailable');
  Result := FEntries[I].EmbedderValue;
end;

function TCatalogGeneration.IsReadyForSemantic: Boolean;
begin Result := FReadyForSemantic end;

function BuildCatalogGeneration(const AConfig: TRuntimeConfig;
  AGeneration: QWord; const AFactory: IRuntimeResourceFactory): ICatalogGeneration;
var
  Factory: IRuntimeResourceFactory;
  I: SizeInt;
  HasAllowedIndex: Boolean;
begin
  ValidateRuntimeConfig(AConfig);
  HasAllowedIndex := False;
  for I := 0 to High(AConfig.Indexes) do
    if AConfig.Indexes[I].Allowed then HasAllowedIndex := True;
  if not HasAllowedIndex then
    raise EOpcServiceError.Create(secInvalidArguments,
      'Runtime catalog has no allowed indexes');
  Factory := AFactory;
  if Factory = nil then Factory := CreateDefaultRuntimeResourceFactory;
  Result := TCatalogGeneration.Create(AConfig, AGeneration, Factory);
end;

end.
