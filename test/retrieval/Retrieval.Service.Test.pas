{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: retrieval_service_tests
notes:
  - checks scope enforcement before search and inference
  - checks navigation, semantic fallback, citations, and response bounds
---
}
unit Retrieval.Service.Test;

{$mode delphi}{$H+}
{$interfaces com}

interface

uses
  fpcunit, testregistry;

type
  TRetrievalServiceTests = class(TTestCase)
  published
    procedure TestScopeAppliesBeforeBothSearchLegsAndFiltersReferences;
    procedure TestTextModeSkipsInference;
    procedure TestVectorModeEmbedsAndKeepsEvidenceLines;
    procedure TestCandidateCapReportsPossibleMissingChunks;
    procedure TestLogicalCatalogAliasIsPreserved;
    procedure TestFullTextUsesChunkLines;
    procedure TestCandidateIdentityIsCheckedAfterUntrustedIndexResults;
    procedure TestInvalidPathPrefixIsTyped;
    procedure TestInvalidUtf8QueryIsTyped;
    procedure TestCancelledRequestStopsBeforeSearch;
    procedure TestOverfetchFindsDistinctChunkAfterFortyPassages;
    procedure TestDirectoryNavigationNeedsNoInference;
    procedure TestHybridFallbackRequiresExplicitTextOnlyPolicy;
    procedure TestFullTextResponseLimitIsTyped;
  end;

implementation

uses
  SysUtils, Opc.Core.Cancellation, Opc.Core.Errors, Opc.Core.Interfaces,
  Opc.Core.Types, Opc.Embed.Profile, Opc.Retrieval.Service,
  Opc.Runtime.Config, Opc.Runtime.Lifecycle, Core.TestDoubles;

type
  TInferenceCounters = class
    Attempts, Active: SizeInt;
  end;

  TLeakyTextIndex = class(TInterfacedObject, ITextIndex)
  private
    FCandidates: TTextCandidateArray;
  public
    constructor Create(const ACandidates: TTextCandidateArray);
    function SearchCandidates(const AQuery: UTF8String;
      const AScope: TPassageScope; ACandidateLimit: QWord;
      const ACancellation: IOpcCancellationToken): TTextCandidateArray;
  end;

  TTestLease = class(TInterfacedObject, IRuntimeRequestLease)
  private
    FCatalog: ICatalogGeneration;
    FCounters: TInferenceCounters;
    FToken: IOpcCancellationToken;
  public
    constructor Create(const ACatalog: ICatalogGeneration;
      ACounters: TInferenceCounters; const AToken: IOpcCancellationToken);
    function Catalog: ICatalogGeneration;
    function CancellationToken: IOpcCancellationToken;
    function TryAcquireInference: Boolean;
    procedure ReleaseInference;
  end;

  TTestLifecycle = class(TInterfacedObject, IRuntimeLifecycle)
  private
    FCatalog: ICatalogGeneration;
    FCounters: TInferenceCounters;
  public
    constructor Create(const ACatalog: ICatalogGeneration);
    destructor Destroy; override;
    function AcquireRequest(const ARequestCancellation: IOpcCancellationToken = nil): IRuntimeRequestLease;
    procedure Shutdown;
    function WaitForDrain(ATimeoutMs: QWord = 0): Boolean;
    function IsLive: Boolean;
    function IsReady: Boolean;
    function CurrentGeneration: ICatalogGeneration;
    property Counters: TInferenceCounters read FCounters;
  end;

  TTestReader = class(TFakeBundleReader, IDocumentResolver)
  public
    function ResolveName(const AName: UTF8String): TResolvedDocumentName;
    function ResolveLinkTarget(const ASourceCanonicalName,
      ARawTarget: UTF8String): TDocumentReference;
    function ResolveRootName: TResolvedDocumentName;
  end;

  TTestAuthorization = class(TInterfacedObject, IAuthorizationContext)
  private
    FScope: TDocumentScope;
    FAllowed: Boolean;
  public
    constructor Create(const AScope: TDocumentScope; AAllowed: Boolean = True);
    function Identity: UTF8String;
    function CanReadIndex(const AIndexName: UTF8String): Boolean;
    function DocumentScope(const AIndexName: UTF8String): TDocumentScope;
  end;

constructor TTestLease.Create(const ACatalog: ICatalogGeneration;
  ACounters: TInferenceCounters; const AToken: IOpcCancellationToken);
begin
  inherited Create;
  FCatalog := ACatalog;
  FCounters := ACounters;
  FToken := AToken;
end;

constructor TLeakyTextIndex.Create(const ACandidates: TTextCandidateArray);
begin
  inherited Create;
  FCandidates := Copy(ACandidates);
end;

function TLeakyTextIndex.SearchCandidates(const AQuery: UTF8String;
  const AScope: TPassageScope; ACandidateLimit: QWord;
  const ACancellation: IOpcCancellationToken): TTextCandidateArray;
var I, Count: SizeInt;
begin
  Result := nil;
  Count := Length(FCandidates);
  if QWord(Count) > ACandidateLimit then Count := SizeInt(ACandidateLimit);
  SetLength(Result, Count);
  for I := 0 to Count - 1 do Result[I] := FCandidates[I];
end;

function TTestLease.Catalog: ICatalogGeneration;
begin
  Result := FCatalog;
end;

function TTestLease.CancellationToken: IOpcCancellationToken;
begin
  Result := FToken;
end;

function TTestLease.TryAcquireInference: Boolean;
begin
  Inc(FCounters.Attempts);
  Inc(FCounters.Active);
  Result := True;
end;

procedure TTestLease.ReleaseInference;
begin
  Dec(FCounters.Active);
end;

constructor TTestLifecycle.Create(const ACatalog: ICatalogGeneration);
begin
  inherited Create;
  FCatalog := ACatalog;
  FCounters := TInferenceCounters.Create;
end;

destructor TTestLifecycle.Destroy;
begin
  FCounters.Free;
  inherited Destroy;
end;

function TTestLifecycle.AcquireRequest(
  const ARequestCancellation: IOpcCancellationToken): IRuntimeRequestLease;
begin
  Result := TTestLease.Create(FCatalog, FCounters, ARequestCancellation);
end;

procedure TTestLifecycle.Shutdown;
begin
end;

function TTestLifecycle.WaitForDrain(ATimeoutMs: QWord): Boolean;
begin
  Result := True;
end;

function TTestLifecycle.IsLive: Boolean;
begin
  Result := True;
end;

function TTestLifecycle.IsReady: Boolean;
begin
  Result := True;
end;

function TTestLifecycle.CurrentGeneration: ICatalogGeneration;
begin
  Result := FCatalog;
end;

function TTestReader.ResolveName(
  const AName: UTF8String): TResolvedDocumentName;
begin
  Result := Default(TResolvedDocumentName);
  Result.Name := AName;
  Result.SourceID := 'source-root';
  Result.CanonicalUri := TOpcOptionalString.None;
end;

function TTestReader.ResolveLinkTarget(const ASourceCanonicalName,
  ARawTarget: UTF8String): TDocumentReference;
begin
  Result := Default(TDocumentReference);
  Result.Name := ARawTarget;
  Result.OriginalTarget := ARawTarget;
  Result.ExternalUri := TOpcOptionalString.None;
end;

function TTestReader.ResolveRootName: TResolvedDocumentName;
begin
  Result := Default(TResolvedDocumentName);
  Result.Name := 'README.md';
  Result.SourceID := 'source-root';
  Result.CanonicalUri := TOpcOptionalString.None;
end;

constructor TTestAuthorization.Create(const AScope: TDocumentScope;
  AAllowed: Boolean);
begin
  inherited Create;
  FScope := AScope;
  FAllowed := AAllowed;
end;

function TTestAuthorization.Identity: UTF8String;
begin
  Result := 'test-identity';
end;

function TTestAuthorization.CanReadIndex(const AIndexName: UTF8String): Boolean;
begin
  Result := FAllowed and ((AIndexName = 'manual') or
    (AIndexName = 'manual-alias'));
end;

function TTestAuthorization.DocumentScope(
  const AIndexName: UTF8String): TDocumentScope;
begin
  Result := FScope;
end;

procedure MakeFixture(AReady: Boolean; AIncludeEmbedder: Boolean;
  ALongText: Boolean; out ALifecycle: IRuntimeLifecycle;
  out AAuthorization: IAuthorizationContext; out AConfig: TRuntimeConfig;
  out ACounters: TInferenceCounters; const AIndexName: UTF8String = 'manual';
  AOverfetch: Boolean = False);
var
  Manifest: TBundleManifestData;
  Documents: array of TDocument;
  Chunks: array of TChunk;
  Passages: TPassageArray;
  TextCandidates: TTextCandidateArray;
  VectorCandidates: TVectorCandidateArray;
  TextIndex: ITextIndex;
  Reader: IBundleReader;
  VectorIndex: IVectorIndex;
  Embedder: IEmbedder;
  Summary: TIndexSummary;
  Catalog: ICatalogGeneration;
  Scope: TDocumentScope;
  Reference: TDocumentReference;
  LifeObject: TTestLifecycle;
  I: SizeInt;
begin
  Manifest := Default(TBundleManifestData);
  Manifest.IndexName := 'manual';
  Manifest.BundleDigest := StringOfChar('a', 64);
  Manifest.Text.RrfConstant := 60;
  Manifest.Text.MaximumCandidateCount := 200;
  Manifest.Embedding := MiniLmEmbeddingProfile;
  SetLength(Documents, 3 + Ord(AOverfetch));
  Documents[0].SourceID := 'source-guide';
  Documents[0].Name := 'guide.md';
  Documents[0].Text := 'Guide body';
  Documents[0].Searchable := True;
  Reference := Default(TDocumentReference);
  Reference.Kind := drkMarkdownLink;
  Reference.Name := 'secret.md';
  Reference.Available := True;
  SetLength(Documents[0].References, 3);
  Documents[0].References[0] := Reference;
  Documents[0].References[1] := Default(TDocumentReference);
  Documents[0].References[1].Available := False;
  Documents[0].References[2] := Default(TDocumentReference);
  Documents[0].References[2].Name := '../unresolved';
  Documents[0].References[2].Available := False;
  Documents[1].SourceID := 'source-secret';
  Documents[1].Name := 'secret.md';
  Documents[1].Text := 'Secret body';
  Documents[1].Searchable := True;
  Documents[2].SourceID := 'source-root';
  Documents[2].Name := 'README.md';
  Documents[2].Text := 'Root body';
  Documents[2].Searchable := False;
  if AOverfetch then begin
    Documents[3].SourceID := 'source-guide-2';
    Documents[3].Name := 'guide-2.md';
    Documents[3].Text := 'Second guide body';
    Documents[3].Searchable := True;
  end;

  SetLength(Chunks, 2 + Ord(AOverfetch));
  Chunks[0].ChunkID := 'chunk-guide';
  Chunks[0].SourceID := 'source-guide';
  Chunks[0].Ordinal := 0;
  Chunks[0].LineStart := 1;
  Chunks[0].LineEnd := 9;
  Chunks[0].Text := 'Guide evidence';
  Chunks[1].ChunkID := 'chunk-secret';
  Chunks[1].SourceID := 'source-secret';
  Chunks[1].Ordinal := 0;
  Chunks[1].LineStart := 1;
  Chunks[1].LineEnd := 1;
  Chunks[1].Text := 'Secret evidence';
  if AOverfetch then begin
    Chunks[2].ChunkID := 'chunk-guide-2';
    Chunks[2].SourceID := 'source-guide-2';
    Chunks[2].Ordinal := 0;
    Chunks[2].LineStart := 1;
    Chunks[2].LineEnd := 1;
    Chunks[2].Text := 'Second guide evidence';
  end;
  if ALongText then begin
    Chunks[0].Text := StringOfChar('x', 20000);
    Documents[0].Text := Chunks[0].Text;
  end;

  SetLength(Passages, 2);
  Passages[0].PassageID := 1;
  Passages[0].ChunkID := 'chunk-guide';
  Passages[0].LineStart := 3;
  Passages[0].LineEnd := 4;
  Passages[0].Text := Chunks[0].Text;
  Passages[1].PassageID := 2;
  Passages[1].ChunkID := 'chunk-secret';
  Passages[1].LineStart := 2;
  Passages[1].LineEnd := 2;
  Passages[1].Text := Chunks[1].Text;
  if AOverfetch then begin
    SetLength(Passages, 43);
    for I := 0 to 39 do begin
      Passages[I + 2].PassageID := 100 + I;
      Passages[I + 2].ChunkID := 'chunk-guide';
      Passages[I + 2].LineStart := 3;
      Passages[I + 2].LineEnd := 4;
      Passages[I + 2].Text := Chunks[0].Text;
    end;
    Passages[42].PassageID := 140;
    Passages[42].ChunkID := 'chunk-guide-2';
    Passages[42].LineStart := 1;
    Passages[42].LineEnd := 1;
    Passages[42].Text := Chunks[2].Text;
  end;
  if AOverfetch then SetLength(TextCandidates, 42)
  else SetLength(TextCandidates, 2);
  if AOverfetch then begin
    for I := 0 to 39 do begin
      TextCandidates[I].PassageID := 100 + I;
      TextCandidates[I].Score := 100 - I;
      TextCandidates[I].Rank := I + 1;
    end;
    TextCandidates[40].PassageID := 2;
    TextCandidates[40].Score := 20;
    TextCandidates[40].Rank := 41;
    TextCandidates[41].PassageID := 140;
    TextCandidates[41].Score := 10;
    TextCandidates[41].Rank := 42;
  end else begin
    TextCandidates[0].PassageID := 2;
    TextCandidates[0].Score := 20;
    TextCandidates[0].Rank := 1;
    TextCandidates[1].PassageID := 1;
    TextCandidates[1].Score := 10;
    TextCandidates[1].Rank := 2;
  end;
  TextIndex := TLeakyTextIndex.Create(TextCandidates);
  Reader := TTestReader.Create(Manifest, Documents, Chunks, Passages,
    TextIndex);
  SetLength(VectorCandidates, 2);
  VectorCandidates[0].PassageID := 2;
  VectorCandidates[0].Distance := 0.01;
  VectorCandidates[1].PassageID := 1;
  VectorCandidates[1].Distance := 0.5;
  VectorIndex := TFakeVectorIndex.Create(Manifest.Embedding.Dimensions,
    VectorCandidates);
  if AIncludeEmbedder then Embedder := TFakeEmbedder.Create(Manifest.Embedding)
  else Embedder := nil;
  Summary := Default(TIndexSummary);
  Summary.Name := AIndexName;
  Summary.BundleDigest := Manifest.BundleDigest;
  Catalog := TFakeCatalogGeneration.Create(1, Summary, Reader, VectorIndex,
    Embedder, AReady);
  LifeObject := TTestLifecycle.Create(Catalog);
  ALifecycle := LifeObject;
  ACounters := LifeObject.Counters;
  Scope := Default(TDocumentScope);
  Scope.IsRestricted := True;
  if AOverfetch then
    Scope.AuthorizedNames := ['guide.md', 'guide-2.md', 'README.md']
  else
    Scope.AuthorizedNames := ['guide.md', 'README.md'];
  AAuthorization := TTestAuthorization.Create(Scope);
  AConfig := Default(TRuntimeConfig);
  AConfig.SemanticReadiness := rsrRequired;
  AConfig.Limits.MaxQueryBytes := 8192;
  AConfig.Limits.MaxResponseJsonBytes := 8388608;
end;

function SearchRequest(AMode: TOpcSearchMode): TSearchRequest;
begin
  Result := DefaultSearchRequest;
  Result.IndexName := 'manual';
  Result.Query := 'guide query';
  Result.TopN := 5;
  Result.Mode := AMode;
end;

procedure TRetrievalServiceTests.TestScopeAppliesBeforeBothSearchLegsAndFiltersReferences;
var
  Life: IRuntimeLifecycle;
  Auth: IAuthorizationContext;
  Config: TRuntimeConfig;
  Service: IRetrievalService;
  ResultValue: TSearchResult;
  Request: TSearchRequest;
  Counters: TInferenceCounters;
begin
  MakeFixture(True, True, False, Life, Auth, Config, Counters);
  Service := CreateRetrievalService(Life, Config);
  Request := SearchRequest(smHybrid);
  ResultValue := Service.Search(Request, Auth, nil);
  AssertEquals('only the in-scope passage is returned', 1,
    Length(ResultValue.Hits));
  AssertEquals('the hit belongs to the authorized source', 'guide.md',
    string(ResultValue.Hits[0].Name));
  AssertEquals('the cited evidence keeps passage source lines', 3,
    ResultValue.Hits[0].LineStart.Value);
  AssertEquals('a denied target is not advertised as a reference', 0,
    Length(ResultValue.Hits[0].References));
  AssertEquals('one query embedding was admitted', 1, Counters.Attempts);
  AssertEquals('inference admission was released', 0, Counters.Active);
end;

procedure TRetrievalServiceTests.TestDirectoryNavigationNeedsNoInference;
var
  Life: IRuntimeLifecycle;
  Auth: IAuthorizationContext;
  Config: TRuntimeConfig;
  Service: IRetrievalService;
  ResultValue: TSearchResult;
  Request: TSearchRequest;
  Counters: TInferenceCounters;
begin
  MakeFixture(False, False, False, Life, Auth, Config, Counters);
  Config.SemanticReadiness := rsrTextOnlyAllowed;
  Service := CreateRetrievalService(Life, Config);
  Request := SearchRequest(smVector);
  Request.Query := '/';
  ResultValue := Service.Search(Request, Auth, nil);
  AssertEquals('root query uses navigation mode', Ord(emNavigation),
    Ord(ResultValue.EffectiveMode));
  AssertEquals('packaged unsearchable root document is returned',
    'README.md', string(ResultValue.Hits[0].Name));
  AssertFalse('navigation has no relevance score',
    ResultValue.Hits[0].HasScore);
  AssertEquals('directory navigation does not request inference', 0,
    Counters.Attempts);
end;

procedure TRetrievalServiceTests.TestTextModeSkipsInference;
var
  Life: IRuntimeLifecycle;
  Auth: IAuthorizationContext;
  Config: TRuntimeConfig;
  Service: IRetrievalService;
  ResultValue: TSearchResult;
  Counters: TInferenceCounters;
begin
  MakeFixture(False, False, False, Life, Auth, Config, Counters);
  Service := CreateRetrievalService(Life, Config);
  ResultValue := Service.Search(SearchRequest(smText), Auth, nil);
  AssertEquals('text retrieval returns the scoped document', 'guide.md',
    string(ResultValue.Hits[0].Name));
  AssertEquals('text mode does not request inference', 0,
    Counters.Attempts);
end;

procedure TRetrievalServiceTests.TestVectorModeEmbedsAndKeepsEvidenceLines;
var
  Life: IRuntimeLifecycle;
  Auth: IAuthorizationContext;
  Config: TRuntimeConfig;
  Service: IRetrievalService;
  ResultValue: TSearchResult;
  Counters: TInferenceCounters;
begin
  MakeFixture(True, True, False, Life, Auth, Config, Counters);
  Service := CreateRetrievalService(Life, Config);
  ResultValue := Service.Search(SearchRequest(smVector), Auth, nil);
  AssertEquals('vector retrieval returns authorized evidence', 'guide.md',
    string(ResultValue.Hits[0].Name));
  AssertEquals('vector result records vector score kind', Ord(skVector),
    Ord(ResultValue.Hits[0].ScoreKind));
  AssertEquals('vector evidence keeps passage line start', 3,
    ResultValue.Hits[0].LineStart.Value);
  AssertEquals('vector mode requests one query embedding', 1,
    Counters.Attempts);
end;

procedure TRetrievalServiceTests.TestCandidateCapReportsPossibleMissingChunks;
var
  Life: IRuntimeLifecycle;
  Auth: IAuthorizationContext;
  Config: TRuntimeConfig;
  Service: IRetrievalService;
  ResultValue: TSearchResult;
  Options: TRetrievalOptions;
  Counters: TInferenceCounters;
begin
  MakeFixture(False, False, False, Life, Auth, Config, Counters);
  Options := TRetrievalOptions.Defaults;
  Options.CandidateCap := 1;
  Service := CreateRetrievalService(Life, Config, Options);
  ResultValue := Service.Search(SearchRequest(smText), Auth, nil);
  AssertEquals('candidate cap is surfaced as a warning', 'candidate_limit',
    string(ResultValue.Warnings[0].Code));
end;

procedure TRetrievalServiceTests.TestLogicalCatalogAliasIsPreserved;
var
  Life: IRuntimeLifecycle;
  Auth: IAuthorizationContext;
  Config: TRuntimeConfig;
  Service: IRetrievalService;
  Request: TSearchRequest;
  ResultValue: TSearchResult;
  Counters: TInferenceCounters;
begin
  MakeFixture(False, False, False, Life, Auth, Config, Counters,
    'manual-alias');
  Service := CreateRetrievalService(Life, Config);
  Request := SearchRequest(smText);
  Request.IndexName := 'manual-alias';
  ResultValue := Service.Search(Request, Auth, nil);
  AssertEquals('result reports requested catalog alias', 'manual-alias',
    string(ResultValue.IndexName));
  AssertEquals('hit reports requested catalog alias', 'manual-alias',
    string(ResultValue.Hits[0].IndexName));
end;

procedure TRetrievalServiceTests.TestFullTextUsesChunkLines;
var
  Life: IRuntimeLifecycle;
  Auth: IAuthorizationContext;
  Config: TRuntimeConfig;
  Service: IRetrievalService;
  Request: TSearchRequest;
  ResultValue: TSearchResult;
  Counters: TInferenceCounters;
begin
  MakeFixture(True, False, False, Life, Auth, Config, Counters);
  Service := CreateRetrievalService(Life, Config);
  Request := SearchRequest(smText);
  Request.FullText := True;
  ResultValue := Service.Search(Request, Auth, nil);
  AssertEquals('full text starts at the parent chunk line', 1,
    ResultValue.Hits[0].LineStart.Value);
  AssertEquals('full text ends at the parent chunk line', 9,
    ResultValue.Hits[0].LineEnd.Value);
end;

procedure TRetrievalServiceTests.TestCandidateIdentityIsCheckedAfterUntrustedIndexResults;
var
  Life: IRuntimeLifecycle;
  Auth: IAuthorizationContext;
  Config: TRuntimeConfig;
  Service: IRetrievalService;
  ResultValue: TSearchResult;
  Counters: TInferenceCounters;
begin
  MakeFixture(False, False, False, Life, Auth, Config, Counters);
  Service := CreateRetrievalService(Life, Config);
  ResultValue := Service.Search(SearchRequest(smText), Auth, nil);
  AssertEquals('unauthorized candidate is never returned', 1,
    Length(ResultValue.Hits));
  AssertEquals('authorized candidate is returned', 'guide.md',
    string(ResultValue.Hits[0].Name));
end;

procedure TRetrievalServiceTests.TestInvalidPathPrefixIsTyped;
var
  Life: IRuntimeLifecycle;
  Auth: IAuthorizationContext;
  Config: TRuntimeConfig;
  Service: IRetrievalService;
  Request: TSearchRequest;
  Raised: Boolean;
  Counters: TInferenceCounters;
begin
  MakeFixture(False, False, False, Life, Auth, Config, Counters);
  Service := CreateRetrievalService(Life, Config);
  Request := SearchRequest(smText);
  Request.PathPrefix := TOpcOptionalString.Some('/../secret/');
  Raised := False;
  try
    Service.Search(Request, Auth, nil);
  except
    on E: EOpcServiceError do begin
      Raised := True;
      AssertEquals('invalid path has typed argument error',
        Ord(secInvalidArguments), Ord(E.Code));
    end;
  end;
  AssertTrue('invalid path prefix is rejected', Raised);
end;

procedure TRetrievalServiceTests.TestInvalidUtf8QueryIsTyped;
var
  Life: IRuntimeLifecycle;
  Auth: IAuthorizationContext;
  Config: TRuntimeConfig;
  Service: IRetrievalService;
  Request: TSearchRequest;
  Raised: Boolean;
  Counters: TInferenceCounters;
begin
  MakeFixture(False, False, False, Life, Auth, Config, Counters);
  Service := CreateRetrievalService(Life, Config);
  Request := SearchRequest(smText);
  SetLength(Request.Query, 2);
  Request.Query[1] := AnsiChar($C3);
  Request.Query[2] := AnsiChar($28);
  Raised := False;
  try
    Service.Search(Request, Auth, nil);
  except
    on E: EOpcServiceError do begin
      Raised := True;
      AssertEquals('invalid UTF-8 query has typed argument error',
        Ord(secInvalidArguments), Ord(E.Code));
    end;
  end;
  AssertTrue('invalid query is rejected', Raised);
end;

procedure TRetrievalServiceTests.TestCancelledRequestStopsBeforeSearch;
var
  Life: IRuntimeLifecycle;
  Auth: IAuthorizationContext;
  Config: TRuntimeConfig;
  Service: IRetrievalService;
  Request: TSearchRequest;
  Counters: TInferenceCounters;
  CancellationSource: IOpcCancellationSource;
  CancellationToken: IOpcCancellationToken;
  Raised: Boolean;
begin
  MakeFixture(False, False, False, Life, Auth, Config, Counters);
  Service := CreateRetrievalService(Life, Config);
  Request := SearchRequest(smText);
  CreateCancellationSource(CancellationSource, CancellationToken);
  CancellationSource.Cancel;
  Raised := False;
  try
    Service.Search(Request, Auth, CancellationToken);
  except
    on E: EOpcCancelled do Raised := True;
  end;
  AssertTrue('cancelled request stops before retrieval', Raised);
end;

procedure TRetrievalServiceTests.TestOverfetchFindsDistinctChunkAfterFortyPassages;
var
  Life: IRuntimeLifecycle;
  Auth: IAuthorizationContext;
  Config: TRuntimeConfig;
  Service: IRetrievalService;
  Request: TSearchRequest;
  ResultValue: TSearchResult;
  Counters: TInferenceCounters;
begin
  MakeFixture(False, False, False, Life, Auth, Config, Counters,
    'manual', True);
  Service := CreateRetrievalService(Life, Config);
  Request := SearchRequest(smText);
  Request.TopN := 2;
  ResultValue := Service.Search(Request, Auth, nil);
  AssertEquals('overfetch returns two distinct chunks', 2,
    Length(ResultValue.Hits));
  AssertEquals('second hit comes from the distinct chunk', 'chunk-guide-2',
    string(ResultValue.Hits[1].ChunkID.Value));
end;

procedure TRetrievalServiceTests.TestHybridFallbackRequiresExplicitTextOnlyPolicy;
var
  Life: IRuntimeLifecycle;
  Auth: IAuthorizationContext;
  Config: TRuntimeConfig;
  Service: IRetrievalService;
  Request: TSearchRequest;
  ResultValue: TSearchResult;
  Raised: Boolean;
  Counters: TInferenceCounters;
begin
  MakeFixture(False, False, False, Life, Auth, Config, Counters);
  Service := CreateRetrievalService(Life, Config);
  Request := SearchRequest(smHybrid);
  Raised := False;
  try
    Service.Search(Request, Auth, nil);
  except
    on E: EOpcServiceError do begin
      Raised := True;
      AssertEquals('required semantic profile remains unavailable',
        Ord(secSemanticUnavailable), Ord(E.Code));
    end;
  end;
  AssertTrue('required semantic error was reported', Raised);

  Config.SemanticReadiness := rsrTextOnlyAllowed;
  Service := CreateRetrievalService(Life, Config);
  ResultValue := Service.Search(Request, Auth, nil);
  AssertEquals('configured fallback reports text mode', Ord(emText),
    Ord(ResultValue.EffectiveMode));
  AssertEquals('fallback warning is returned', 'semantic_unavailable',
    string(ResultValue.Warnings[0].Code));
end;

procedure TRetrievalServiceTests.TestFullTextResponseLimitIsTyped;
var
  Life: IRuntimeLifecycle;
  Auth: IAuthorizationContext;
  Config: TRuntimeConfig;
  Service: IRetrievalService;
  Options: TRetrievalOptions;
  Request: TSearchRequest;
  Raised: Boolean;
  Counters: TInferenceCounters;
begin
  MakeFixture(True, False, True, Life, Auth, Config, Counters);
  Options := TRetrievalOptions.Defaults;
  Options.MaximumResponseBytes := 70000;
  Service := CreateRetrievalService(Life, Config, Options);
  Request := SearchRequest(smText);
  Request.FullText := True;
  Raised := False;
  try
    Service.Search(Request, Auth, nil);
  except
    on E: EOpcServiceError do begin
      Raised := True;
      AssertEquals('oversized full text has a typed error',
        Ord(secResponseTooLarge), Ord(E.Code));
    end;
  end;
  AssertTrue('full-text response limit was enforced', Raised);
end;

initialization
  RegisterTest(TRetrievalServiceTests);

end.
