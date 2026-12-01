{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: runtime_catalog_tests
notes:
  - this tests atomic catalog creation and request lease lifetime
---
}
unit Runtime.Catalog.Test;

{$mode delphi}{$H+}
{$interfaces com}

interface

uses fpcunit, testregistry;

type
  TRuntimeCatalogTests = class(TTestCase)
  published
    procedure TestEmbedderIsSharedAcrossProfileLabels;
    procedure TestCorruptModelDigestIsNotDegraded;
    procedure TestMissingAssetsPermitConfiguredTextReadiness;
    procedure TestFailedConstructionReleasesPartialReaders;
    procedure TestRequestAndInferenceAdmissionAndShutdown;
    procedure TestCallerCancellationIsCombined;
    procedure TestConfiguredDeadlineAppliesWithoutTransportToken;
    procedure TestConcurrentRequestAndInferenceAdmission;
    procedure TestConfiguredNameAliasesManifestIdentity;
    procedure TestFactoryCannotBypassExternalBundlePin;
    procedure TestDefaultFactoryOpensPinnedBundle;
    procedure TestCatalogRejectsNoAllowedIndexes;
    procedure TestInvalidConfigFailsWithoutDestructorFault;
  end;

implementation

uses
  Classes, Math, SyncObjs, SysUtils, Opc.Core.Cancellation, Opc.Core.Errors, Opc.Core.Interfaces,
  Opc.Core.Types, Opc.Embed.Profile, Opc.Runtime.Catalog,
  Opc.Runtime.Config, Opc.Runtime.Lifecycle, Core.TestDoubles;

var
  DestroyedReaders: Integer;

type
  TAdmissionStats = class
  private
    FLock: TCriticalSection;
    FRequests, FInferences, FMaximumRequests, FMaximumInferences: Integer;
    FOverloads: Integer;
  public
    StartEvent: TEvent;
    constructor Create;
    destructor Destroy; override;
    procedure EnterRequest;
    procedure LeaveRequest;
    procedure EnterInference;
    procedure LeaveInference;
    procedure Overloaded;
    function MaximumRequests: Integer;
    function MaximumInferences: Integer;
    function OverloadCount: Integer;
  end;

  TAdmissionWorker = class(TThread)
  private
    FLifecycle: IRuntimeLifecycle;
    FStats: TAdmissionStats;
    FFailed: Boolean;
  protected
    procedure Execute; override;
  public
    constructor Create(const ALifecycle: IRuntimeLifecycle;
      AStats: TAdmissionStats);
    property Failed: Boolean read FFailed;
  end;

  TTrackedReader = class(TFakeBundleReader, IDocumentResolver)
  public
    destructor Destroy; override;
    function ResolveName(const AName: UTF8String): TResolvedDocumentName;
    function ResolveLinkTarget(const ASourceCanonicalName,
      ARawTarget: UTF8String): TDocumentReference;
    function ResolveRootName: TResolvedDocumentName;
  end;

  TFakeResourceFactory = class(TInterfacedObject, IRuntimeResourceFactory)
  private
    FCreateCount: Integer;
    FFailIndex: UTF8String;
    FManifestIndexOverride: UTF8String;
    FManifestDigestOverride: UTF8String;
    FEmbedderError: TOpcServiceErrorCode;
    FHasEmbedderError: Boolean;
  public
    function OpenBundle(const AIndex: TRuntimeIndex): IBundleReader;
    function OpenVectorIndex(const AReader: IBundleReader): IVectorIndex;
    function CreateEmbedder(const AProfile: TEmbeddingProfile;
      const AModel: TRuntimeModel): IEmbedder;
    property CreateCount: Integer read FCreateCount;
    property FailIndex: UTF8String read FFailIndex write FFailIndex;
    property ManifestIndexOverride: UTF8String read FManifestIndexOverride write FManifestIndexOverride;
    property ManifestDigestOverride: UTF8String read FManifestDigestOverride write FManifestDigestOverride;
    procedure FailEmbedder(ACode: TOpcServiceErrorCode);
  end;

constructor TAdmissionStats.Create;
begin
  inherited Create;
  FLock := TCriticalSection.Create;
  StartEvent := TEvent.Create(nil, True, False, '');
end;

destructor TAdmissionStats.Destroy;
begin
  StartEvent.Free;
  FLock.Free;
  inherited Destroy;
end;

procedure TAdmissionStats.EnterRequest;
begin
  FLock.Acquire;
  try
    Inc(FRequests);
    if FRequests > FMaximumRequests then FMaximumRequests := FRequests;
  finally FLock.Release end;
end;

procedure TAdmissionStats.LeaveRequest;
begin
  FLock.Acquire;
  try Dec(FRequests) finally FLock.Release end;
end;

procedure TAdmissionStats.EnterInference;
begin
  FLock.Acquire;
  try
    Inc(FInferences);
    if FInferences > FMaximumInferences then
      FMaximumInferences := FInferences;
  finally FLock.Release end;
end;

procedure TAdmissionStats.LeaveInference;
begin
  FLock.Acquire;
  try Dec(FInferences) finally FLock.Release end;
end;

procedure TAdmissionStats.Overloaded;
begin
  FLock.Acquire;
  try Inc(FOverloads) finally FLock.Release end;
end;

function TAdmissionStats.MaximumRequests: Integer;
begin FLock.Acquire; try Result := FMaximumRequests finally FLock.Release end end;

function TAdmissionStats.MaximumInferences: Integer;
begin FLock.Acquire; try Result := FMaximumInferences finally FLock.Release end end;

function TAdmissionStats.OverloadCount: Integer;
begin FLock.Acquire; try Result := FOverloads finally FLock.Release end end;

constructor TAdmissionWorker.Create(const ALifecycle: IRuntimeLifecycle;
  AStats: TAdmissionStats);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FLifecycle := ALifecycle;
  FStats := AStats;
end;

procedure TAdmissionWorker.Execute;
var
  I: Integer;
  Lease: IRuntimeRequestLease;
  EnteredInference: Boolean;
begin
  FStats.StartEvent.WaitFor(INFINITE);
  for I := 1 to 50 do begin
    Lease := nil;
    try
      try
        Lease := FLifecycle.AcquireRequest;
      except
        on E: EOpcServiceError do begin
          if E.Code <> secOverloaded then FFailed := True
          else FStats.Overloaded;
          Continue;
        end;
      end;
      FStats.EnterRequest;
      try
        EnteredInference := Lease.TryAcquireInference;
        if EnteredInference then FStats.EnterInference;
        Sleep(2);
        if EnteredInference then begin
          FStats.LeaveInference;
          Lease.ReleaseInference;
        end;
      finally
        FStats.LeaveRequest;
        Lease := nil;
      end;
    except
      FFailed := True;
    end;
  end;
end;

destructor TTrackedReader.Destroy;
begin
  Inc(DestroyedReaders);
  inherited Destroy;
end;

function TTrackedReader.ResolveName(const AName: UTF8String): TResolvedDocumentName;
begin
  Result := Default(TResolvedDocumentName);
  Result.Name := AName;
end;

function TTrackedReader.ResolveLinkTarget(const ASourceCanonicalName,
  ARawTarget: UTF8String): TDocumentReference;
begin
  Result := Default(TDocumentReference);
  Result.OriginalTarget := ARawTarget;
end;

function TTrackedReader.ResolveRootName: TResolvedDocumentName;
begin Result := Default(TResolvedDocumentName) end;

function TFakeResourceFactory.OpenBundle(const AIndex: TRuntimeIndex): IBundleReader;
var
  Manifest: TBundleManifestData;
  Profile: TEmbeddingProfile;
  ReaderValue: TTrackedReader;
begin
  if AIndex.Name = FFailIndex then
    raise EOpcServiceError.Create(secBundleCorrupt, 'Synthetic bundle verification failure');
  Profile := MiniLmEmbeddingProfile;
  if AIndex.Name = 'index2' then Profile.ProfileID := 'minilm-pinned';
  Manifest := Default(TBundleManifestData);
  Manifest.IndexName := AIndex.Name;
  if FManifestIndexOverride <> '' then
    Manifest.IndexName := FManifestIndexOverride;
  Manifest.BundleDigest := AIndex.ExpectedBundleDigest;
  if FManifestDigestOverride <> '' then
    Manifest.BundleDigest := FManifestDigestOverride;
  Manifest.CorpusRevision := 'test-revision';
  Manifest.Embedding := Profile;
  ReaderValue := TTrackedReader.Create(Manifest, [], [], nil, nil);
  Result := ReaderValue;
end;

function TFakeResourceFactory.OpenVectorIndex(const AReader: IBundleReader): IVectorIndex;
begin
  Result := TFakeVectorIndex.Create(MiniLmEmbeddingProfile.Dimensions, nil);
end;

function TFakeResourceFactory.CreateEmbedder(const AProfile: TEmbeddingProfile;
  const AModel: TRuntimeModel): IEmbedder;
begin
  Inc(FCreateCount);
  if FHasEmbedderError then
    raise EOpcServiceError.Create(FEmbedderError, 'Synthetic model initialization failure');
  Result := TFakeEmbedder.Create(AProfile);
end;

procedure TFakeResourceFactory.FailEmbedder(ACode: TOpcServiceErrorCode);
begin
  FHasEmbedderError := True;
  FEmbedderError := ACode;
end;

function RuntimeConfig(AIndexCount: Integer;
  AReadiness: TRuntimeSemanticReadiness): TRuntimeConfig;
var
  Profile: TEmbeddingProfile;
  I: Integer;
begin
  Result := Default(TRuntimeConfig);
  Result.SchemaVersion := 'opc.runtime/1';
  Result.ConfigDirectory := '/tmp/opc-runtime';
  Result.SemanticReadiness := AReadiness;
  Result.Limits.MaxQueryBytes := 8192;
  Result.Limits.MaxInputJsonBytes := 1048576;
  Result.Limits.MaxResponseJsonBytes := 8388608;
  Result.Limits.MaxInFlight := 1;
  Result.Limits.MaxInferenceInFlight := 1;
  Result.Limits.MaxSseQueueBytes := 8388640;
  Result.Limits.RequestTimeoutMs := 30000;
  Result.Limits.ShutdownDrainTimeoutMs := 25;
  SetLength(Result.Indexes, AIndexCount);
  for I := 0 to AIndexCount - 1 do begin
    Result.Indexes[I].Name := UTF8String('index' + IntToStr(I + 1));
    Result.Indexes[I].BundleDirectory := UTF8String('/bundle/' + IntToStr(I + 1));
    Result.Indexes[I].ExpectedBundleDigest := StringOfChar('a', 64);
    Result.Indexes[I].Allowed := True;
  end;
  Profile := MiniLmEmbeddingProfile;
  SetLength(Result.Models, 1);
  Result.Models[0].ModelSha256 := Profile.ModelSha256;
  Result.Models[0].TokenizerSha256 := Profile.TokenizerSha256;
  Result.Models[0].Directory := '/model';
end;

procedure TRuntimeCatalogTests.TestEmbedderIsSharedAcrossProfileLabels;
var
  Config: TRuntimeConfig;
  FactoryObject: TFakeResourceFactory;
  Factory: IRuntimeResourceFactory;
  Catalog: ICatalogGeneration;
  Summaries: TIndexSummaryArray;
begin
  Config := RuntimeConfig(2, rsrRequired);
  FactoryObject := TFakeResourceFactory.Create;
  Factory := FactoryObject;
  Catalog := BuildCatalogGeneration(Config, 7, Factory);
  AssertEquals(1, FactoryObject.CreateCount);
  AssertTrue(Catalog.IsReadyForSemantic);
  AssertEquals(2, Length(Catalog.IndexSummaries));
  AssertTrue(Catalog.EmbedderForIndex('index1') =
    Catalog.EmbedderForIndex('index2'));
  Summaries := Catalog.IndexSummaries;
  Summaries[0].AvailableModes[0] := 'changed';
  AssertEquals('text', string(Catalog.IndexSummaries[0].AvailableModes[0]));
end;

procedure TRuntimeCatalogTests.TestCatalogRejectsNoAllowedIndexes;
var
  Config: TRuntimeConfig;
  Failed: Boolean;
begin
  Config := RuntimeConfig(1, rsrTextOnlyAllowed);
  Config.Indexes[0].Allowed := False;
  Failed := False;
  try BuildCatalogGeneration(Config, 1, nil)
  except on E: EOpcCoreError do Failed := E.Kind = cekInvalidArgument end;
  AssertTrue(Failed);
end;

procedure TRuntimeCatalogTests.TestInvalidConfigFailsWithoutDestructorFault;
var
  Config: TRuntimeConfig;
  Failed: Boolean;
begin
  Config := Default(TRuntimeConfig);
  Failed := False;
  try CreateRuntimeLifecycle(Config, nil)
  except on E: EOpcCoreError do Failed := E.Kind = cekInvalidArgument end;
  AssertTrue(Failed);
end;

procedure TRuntimeCatalogTests.TestCorruptModelDigestIsNotDegraded;
var
  Config: TRuntimeConfig;
  FactoryObject: TFakeResourceFactory;
  Factory: IRuntimeResourceFactory;
  Failed: Boolean;
begin
  Config := RuntimeConfig(1, rsrTextOnlyAllowed);
  FactoryObject := TFakeResourceFactory.Create;
  FactoryObject.FailEmbedder(secBundleCorrupt);
  Factory := FactoryObject;
  Failed := False;
  try BuildCatalogGeneration(Config, 1, Factory)
  except on E: EOpcServiceError do Failed := E.Code = secBundleCorrupt end;
  AssertTrue('A corrupt pinned model must fail catalog construction', Failed);
end;

procedure TRuntimeCatalogTests.TestMissingAssetsPermitConfiguredTextReadiness;
var
  Config: TRuntimeConfig;
  FactoryObject: TFakeResourceFactory;
  Factory: IRuntimeResourceFactory;
  Catalog: ICatalogGeneration;
begin
  Config := RuntimeConfig(1, rsrTextOnlyAllowed);
  FactoryObject := TFakeResourceFactory.Create;
  FactoryObject.FailEmbedder(secSemanticUnavailable);
  Factory := FactoryObject;
  Catalog := BuildCatalogGeneration(Config, 2, Factory);
  AssertFalse(Catalog.IsReadyForSemantic);
  AssertEquals('text', string(Catalog.IndexSummaries[0].AvailableModes[0]));
end;

procedure TRuntimeCatalogTests.TestFailedConstructionReleasesPartialReaders;
var
  Config: TRuntimeConfig;
  FactoryObject: TFakeResourceFactory;
  Factory: IRuntimeResourceFactory;
  Failed: Boolean;
begin
  DestroyedReaders := 0;
  Config := RuntimeConfig(2, rsrRequired);
  FactoryObject := TFakeResourceFactory.Create;
  FactoryObject.FailIndex := 'index2';
  Factory := FactoryObject;
  Failed := False;
  try CreateRuntimeLifecycle(Config, Factory)
  except on E: EOpcServiceError do Failed := E.Code = secBundleCorrupt end;
  AssertTrue(Failed);
  AssertEquals(1, DestroyedReaders);
end;

procedure TRuntimeCatalogTests.TestRequestAndInferenceAdmissionAndShutdown;
var
  Config: TRuntimeConfig;
  Factory: IRuntimeResourceFactory;
  Life: IRuntimeLifecycle;
  Lease, Lease2, Detached: IRuntimeRequestLease;
  Failed: Boolean;
begin
  DestroyedReaders := 0;
  Config := RuntimeConfig(1, rsrRequired);
  Config.Limits.MaxInFlight := 2;
  Factory := TFakeResourceFactory.Create;
  Life := CreateRuntimeLifecycle(Config, Factory);
  AssertTrue(Life.IsLive);
  AssertTrue(Life.IsReady);
  Lease := Life.AcquireRequest;
  AssertTrue(Lease.TryAcquireInference);
  Lease2 := Life.AcquireRequest;
  AssertFalse(Lease2.TryAcquireInference);
  Lease.ReleaseInference;
  AssertTrue(Lease2.TryAcquireInference);
  Failed := False;
  try Life.AcquireRequest
  except on E: EOpcServiceError do Failed := E.Code = secOverloaded end;
  AssertTrue('Request admission is bounded', Failed);
  Detached := Lease;
  Lease := nil;
  Lease2.ReleaseInference;
  Lease2 := nil;
  Life.Shutdown;
  AssertFalse(Life.IsLive);
  AssertTrue(Detached.CancellationToken.IsCancelled);
  AssertEquals('Detached lease retains its generation', 0, DestroyedReaders);
  AssertFalse(Life.WaitForDrain(1));
  Failed := False;
  try Life.AcquireRequest
  except on E: EOpcServiceError do Failed := True end;
  AssertTrue(Failed);
  Detached.ReleaseInference;
  Detached := nil;
  AssertTrue(Life.WaitForDrain(100));
  AssertEquals('Generation is released after the final lease', 1, DestroyedReaders);
end;

procedure TRuntimeCatalogTests.TestCallerCancellationIsCombined;
var
  Config: TRuntimeConfig;
  Factory: IRuntimeResourceFactory;
  Life: IRuntimeLifecycle;
  Source: IOpcCancellationSource;
  RequestToken: IOpcCancellationToken;
  Lease: IRuntimeRequestLease;
begin
  Config := RuntimeConfig(1, rsrRequired);
  Factory := TFakeResourceFactory.Create;
  Life := CreateRuntimeLifecycle(Config, Factory);
  CreateCancellationSource(Source, RequestToken);
  Lease := Life.AcquireRequest(RequestToken);
  AssertFalse(Lease.CancellationToken.IsCancelled);
  Source.Cancel;
  AssertTrue(Lease.CancellationToken.IsCancelled);
  Lease := nil;
  Life.Shutdown;
end;

procedure TRuntimeCatalogTests.TestConfiguredDeadlineAppliesWithoutTransportToken;
var
  Config: TRuntimeConfig;
  Factory: IRuntimeResourceFactory;
  Life: IRuntimeLifecycle;
  Lease: IRuntimeRequestLease;
  Raised: Boolean;
begin
  Config := RuntimeConfig(1, rsrRequired);
  Config.Limits.RequestTimeoutMs := 10;
  Factory := TFakeResourceFactory.Create;
  Life := CreateRuntimeLifecycle(Config, Factory);
  Lease := Life.AcquireRequest;
  Sleep(20);
  AssertTrue('The lease deadline also applies to stdio calls',
    Lease.CancellationToken.IsCancelled);
  Raised := False;
  try
    Lease.TryAcquireInference;
  except
    on E: EOpcServiceError do Raised := E.Code = secDeadlineExceeded;
  end;
  AssertTrue('Expired requests cannot acquire inference capacity', Raised);
  Lease := nil;
  AssertTrue(Life.WaitForDrain(10));
end;

procedure TRuntimeCatalogTests.TestConcurrentRequestAndInferenceAdmission;
const
  WorkerCount = 12;
var
  Config: TRuntimeConfig;
  Factory: IRuntimeResourceFactory;
  Life: IRuntimeLifecycle;
  Stats: TAdmissionStats;
  Workers: array[0..WorkerCount - 1] of TAdmissionWorker;
  I: Integer;
begin
  Config := RuntimeConfig(1, rsrRequired);
  Config.Limits.MaxInFlight := 4;
  Config.Limits.MaxInferenceInFlight := 2;
  Factory := TFakeResourceFactory.Create;
  Life := CreateRuntimeLifecycle(Config, Factory);
  Stats := TAdmissionStats.Create;
  try
    for I := 0 to WorkerCount - 1 do Workers[I] := nil;
    for I := 0 to WorkerCount - 1 do begin
      Workers[I] := TAdmissionWorker.Create(Life, Stats);
      Workers[I].Start;
    end;
    Stats.StartEvent.SetEvent;
    for I := 0 to WorkerCount - 1 do Workers[I].WaitFor;
    for I := 0 to WorkerCount - 1 do begin
      AssertFalse('Worker raised an unexpected error', Workers[I].Failed);
      Workers[I].Free;
      Workers[I] := nil;
    end;
    AssertTrue(Stats.MaximumRequests <= 4);
    AssertTrue(Stats.MaximumInferences <= 2);
    AssertTrue(Stats.OverloadCount > 0);
  finally
    Stats.StartEvent.SetEvent;
    for I := 0 to WorkerCount - 1 do
      if Workers[I] <> nil then begin
        Workers[I].WaitFor;
        Workers[I].Free;
      end;
    Stats.Free;
    Life.Shutdown;
  end;
end;

procedure TRuntimeCatalogTests.TestConfiguredNameAliasesManifestIdentity;
var
  Config: TRuntimeConfig;
  FactoryObject: TFakeResourceFactory;
  Factory: IRuntimeResourceFactory;
  Catalog: ICatalogGeneration;
  Resolver: IDocumentResolver;
begin
  Config := RuntimeConfig(1, rsrRequired);
  FactoryObject := TFakeResourceFactory.Create;
  FactoryObject.ManifestIndexOverride := 'other-index';
  Factory := FactoryObject;
  Catalog := BuildCatalogGeneration(Config, 1, Factory);
  AssertEquals('index1', string(Catalog.IndexSummaries[0].Name));
  AssertTrue(Supports(Catalog.Reader('index1'), IDocumentResolver, Resolver));
end;

procedure TRuntimeCatalogTests.TestFactoryCannotBypassExternalBundlePin;
var
  Config: TRuntimeConfig;
  FactoryObject: TFakeResourceFactory;
  Factory: IRuntimeResourceFactory;
  Failed: Boolean;
begin
  Config := RuntimeConfig(1, rsrRequired);
  FactoryObject := TFakeResourceFactory.Create;
  FactoryObject.ManifestDigestOverride := StringOfChar('b', 64);
  Factory := FactoryObject;
  Failed := False;
  try BuildCatalogGeneration(Config, 1, Factory)
  except on E: EOpcServiceError do Failed := E.Code = secBundleCorrupt end;
  AssertTrue('The catalog checks the external pin after factory open', Failed);
end;

procedure TRuntimeCatalogTests.TestDefaultFactoryOpensPinnedBundle;
var
  BundlePath, BundleDigest, ModelDirectory: string;
  MissingModelDirectory: UTF8String;
  Config: TRuntimeConfig;
  Catalog: ICatalogGeneration;
  Reader: IBundleReader;
  Resolver: IDocumentResolver;
  Embedder: IEmbedder;
  Factory: IRuntimeResourceFactory;
  Vector: TSingleVector;
  NormSquared: Double;
  I: SizeInt;
  Failed: Boolean;
begin
  BundlePath := GetEnvironmentVariable('OPC_RUNTIME_TEST_BUNDLE_PATH');
  BundleDigest := GetEnvironmentVariable('OPC_RUNTIME_TEST_BUNDLE_DIGEST');
  if (BundlePath = '') or (BundleDigest = '') then begin
    Ignore('OPC_RUNTIME_TEST_BUNDLE_PATH and OPC_RUNTIME_TEST_BUNDLE_DIGEST enable the real-bundle smoke test');
    Exit;
  end;
  if not DirectoryExists(BundlePath) then
    Fail('OPC_RUNTIME_TEST_BUNDLE_PATH does not name a bundle directory');
  Config := RuntimeConfig(1, rsrTextOnlyAllowed);
  Config.Indexes[0].Name := 'manual-alias';
  Config.Indexes[0].BundleDirectory := UTF8String(BundlePath);
  Config.Indexes[0].ExpectedBundleDigest := UTF8String(BundleDigest);
  ModelDirectory := GetEnvironmentVariable('OPC_RUNTIME_TEST_MODEL_DIRECTORY');
  if (ModelDirectory <> '') and not DirectoryExists(ModelDirectory) then
    Fail('OPC_RUNTIME_TEST_MODEL_DIRECTORY does not name a model directory');
  Config.SemanticReadiness := rsrTextOnlyAllowed;
  Config.Models := nil;
  Catalog := BuildCatalogGeneration(Config, 1,
    CreateDefaultRuntimeResourceFactory);
  AssertEquals('manual-alias', string(Catalog.IndexSummaries[0].Name));
  Reader := Catalog.Reader('manual-alias');
  AssertEquals(string(BundleDigest), string(Reader.ManifestSnapshot.BundleDigest));
  AssertTrue(Supports(Reader, IDocumentResolver, Resolver));
  AssertTrue(Reader.DocumentExists('README.md'));

  MissingModelDirectory := UTF8String(IncludeTrailingPathDelimiter(BundlePath) +
    '__opc_missing_model_assets_for_test__');
  if DirectoryExists(string(MissingModelDirectory)) then
    Fail('The missing model asset fixture path already exists');
  SetLength(Config.Models, 1);
  Config.Models[0].ModelSha256 := OPC_MINILM_MODEL_SHA256;
  Config.Models[0].TokenizerSha256 := OPC_MINILM_TOKENIZER_SHA256;
  Config.Models[0].Directory := MissingModelDirectory;
  Config.SemanticReadiness := rsrRequired;
  Failed := False;
  Factory := CreateDefaultRuntimeResourceFactory;
  try BuildCatalogGeneration(Config, 2, Factory)
  except on E: EOpcServiceError do Failed := E.Code = secSemanticUnavailable end;
  AssertTrue('Required local assets must block readiness when missing', Failed);

  Config.SemanticReadiness := rsrTextOnlyAllowed;
  Factory := CreateDefaultRuntimeResourceFactory;
  Catalog := BuildCatalogGeneration(Config, 3, Factory);
  AssertFalse(Catalog.IsReadyForSemantic);
  AssertEquals('text', string(Catalog.IndexSummaries[0].AvailableModes[0]));

  if ModelDirectory <> '' then begin
    Config.Models[0].Directory := UTF8String(ModelDirectory);
    Config.SemanticReadiness := rsrRequired;
    Factory := CreateDefaultRuntimeResourceFactory;
    Catalog := BuildCatalogGeneration(Config, 4, Factory);
    AssertTrue(Catalog.IsReadyForSemantic);
    Embedder := Catalog.EmbedderForIndex('manual-alias');
    Vector := Embedder.EmbedQuery('runtime catalog profile smoke', nil);
    AssertEquals(384, Length(Vector));
    NormSquared := 0;
    for I := 0 to High(Vector) do begin
      AssertFalse(IsNan(Vector[I]));
      AssertFalse(IsInfinite(Vector[I]));
      NormSquared := NormSquared + Sqr(Vector[I]);
    end;
    AssertEquals(1.0, Sqrt(NormSquared), 0.0001);
  end;
end;

initialization
  RegisterTest(TRuntimeCatalogTests);
end.
