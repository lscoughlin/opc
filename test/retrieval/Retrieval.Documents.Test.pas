{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: document_service_tests
notes:
  - this tests bundle-only document access and authorization checks
---
}
unit Retrieval.Documents.Test;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses fpcunit, testregistry;

type
  TRetrievalDocumentTests = class(TTestCase)
  published
    procedure TestFrontMatterUsesMetadataWithoutReadingBody;
    procedure TestDeniedDocumentDoesNotReadBody;
    procedure TestDigestMismatchPrecedesBodyRead;
    procedure TestInvalidNameUsesTypedArgumentError;
    procedure TestChunkDigestSyntaxIsCheckedBeforeLookup;
    procedure TestFetchReturnsCompleteSourceText;
    procedure TestChunkFetchChecksDigestAndReturnsPackagedText;
    procedure TestDeniedLocalReferencesAreOmitted;
    procedure TestInvalidStoredReferenceDoesNotFailUnscopedFetch;
    procedure TestRootFetchPrefersReadme;
    procedure TestRootFetchFallsBackToLlmText;
    procedure TestMissingRootDocumentIsTyped;
    procedure TestInvalidFrontMatterIsTyped;
    procedure TestOversizedDocumentIsRejectedBeforeBodyRead;
    procedure TestResponseBudgetUsesEncodedSize;
    procedure TestScopeIntersectionPreservesLiteralPercentNames;
    procedure TestRootPrefixIncludesAllNames;
    procedure TestCanonicalAuthPrefixDropsTrailingSeparator;
  end;

implementation

uses
  SysUtils, Opc.Core.Cancellation, Opc.Core.Errors, Opc.Core.Interfaces,
  Opc.Core.Paths, Opc.Core.Types, Opc.Retrieval.Documents, Opc.Retrieval.Scope,
  Opc.Runtime.Lifecycle, Core.TestDoubles;

type
  TResolverReader = class(TFakeBundleReader, IDocumentResolver)
  public
    function ResolveName(const AName: UTF8String): TResolvedDocumentName;
    function ResolveLinkTarget(const ASourceCanonicalName,
      ARawTarget: UTF8String): TDocumentReference;
    function ResolveRootName: TResolvedDocumentName;
  end;

  TTestLease = class(TInterfacedObject, IRuntimeRequestLease)
  private
    FCatalog: ICatalogGeneration;
    FToken: IOpcCancellationToken;
  public
    constructor Create(const ACatalog: ICatalogGeneration);
    function Catalog: ICatalogGeneration;
    function CancellationToken: IOpcCancellationToken;
    function TryAcquireInference: Boolean;
    procedure ReleaseInference;
  end;

  TTestLifecycle = class(TInterfacedObject, IRuntimeLifecycle)
  private
    FCatalog: ICatalogGeneration;
  public
    constructor Create(const ACatalog: ICatalogGeneration);
    function AcquireRequest(const ARequestCancellation: IOpcCancellationToken = nil): IRuntimeRequestLease;
    procedure Shutdown;
    function WaitForDrain(ATimeoutMs: QWord = 0): Boolean;
    function IsLive: Boolean;
    function IsReady: Boolean;
    function CurrentGeneration: ICatalogGeneration;
  end;

  TTestAuthorization = class(TInterfacedObject, IAuthorizationContext)
  private
    FAllowed: Boolean;
    FScope: TDocumentScope;
  public
    constructor Create(AAllowed: Boolean; const AScope: TDocumentScope);
    function Identity: UTF8String;
    function CanReadIndex(const AIndexName: UTF8String): Boolean;
    function DocumentScope(const AIndexName: UTF8String): TDocumentScope;
  end;

function TResolverReader.ResolveName(const AName: UTF8String): TResolvedDocumentName;
var
  Canonical: UTF8String;
  IsDirectory: Boolean;
begin
  if AName = 'alias.md' then
    Result := ReadDocumentIdentity('guide.md')
  else begin
    Canonical := NormalizeDocumentName(AName, IsDirectory);
    if IsDirectory then begin
      if DocumentExists(Canonical + '/index.md') then
        Exit(ReadDocumentIdentity(Canonical + '/index.md'));
      if DocumentExists(Canonical + '/README.md') then
        Exit(ReadDocumentIdentity(Canonical + '/README.md'));
      if DocumentExists(Canonical + '/llm.txt') then
        Exit(ReadDocumentIdentity(Canonical + '/llm.txt'));
      raise EOpcServiceError.Create(secDocumentNotFound,
        'The directory has no default document');
    end;
    Result := ReadDocumentIdentity(Canonical);
  end;
end;

function TResolverReader.ResolveLinkTarget(const ASourceCanonicalName,
  ARawTarget: UTF8String): TDocumentReference;
begin
  Result := Default(TDocumentReference);
  Result.OriginalTarget := ARawTarget;
end;

function TResolverReader.ResolveRootName: TResolvedDocumentName;
begin
  if DocumentExists('README.md') then Exit(ReadDocumentIdentity('README.md'));
  if DocumentExists('llm.txt') then Exit(ReadDocumentIdentity('llm.txt'));
  raise EOpcServiceError.Create(secRootDocumentNotFound,
    'The bundle has no root document');
end;

constructor TTestLease.Create(const ACatalog: ICatalogGeneration);
var
  Source: IOpcCancellationSource;
begin
  inherited Create;
  FCatalog := ACatalog;
  CreateCancellationSource(Source, FToken);
end;

function TTestLease.Catalog: ICatalogGeneration;
begin Result := FCatalog end;
function TTestLease.CancellationToken: IOpcCancellationToken;
begin Result := FToken end;
function TTestLease.TryAcquireInference: Boolean;
begin Result := False end;
procedure TTestLease.ReleaseInference;
begin end;

constructor TTestLifecycle.Create(const ACatalog: ICatalogGeneration);
begin inherited Create; FCatalog := ACatalog end;
function TTestLifecycle.AcquireRequest(
  const ARequestCancellation: IOpcCancellationToken): IRuntimeRequestLease;
begin Result := TTestLease.Create(FCatalog) end;
procedure TTestLifecycle.Shutdown;
begin end;
function TTestLifecycle.WaitForDrain(ATimeoutMs: QWord): Boolean;
begin Result := True end;
function TTestLifecycle.IsLive: Boolean;
begin Result := True end;
function TTestLifecycle.IsReady: Boolean;
begin Result := True end;
function TTestLifecycle.CurrentGeneration: ICatalogGeneration;
begin Result := FCatalog end;

constructor TTestAuthorization.Create(AAllowed: Boolean;
  const AScope: TDocumentScope);
begin inherited Create; FAllowed := AAllowed; FScope := AScope end;
function TTestAuthorization.Identity: UTF8String;
begin Result := 'test' end;
function TTestAuthorization.CanReadIndex(const AIndexName: UTF8String): Boolean;
begin Result := FAllowed and (AIndexName = 'docs') end;
function TTestAuthorization.DocumentScope(
  const AIndexName: UTF8String): TDocumentScope;
begin Result := FScope end;

procedure MakeService(out AService: IDocumentService;
  out AReader: TFakeBundleReader;
  AFrontMatterStatus: TOpcFrontMatterStatus = fmsAbsent;
  AByteCount: QWord = 0; AResponseLimit: SizeInt = 8388608 - 66560;
  AIncludeReadme: Boolean = True; AIncludeLlm: Boolean = True);
var
  Manifest: TBundleManifestData;
  Documents: array of TDocument;
  Summary: TIndexSummary;
  Chunks: array of TChunk;
  Passages: TPassageArray;
  BundleReader: IBundleReader;
  Catalog: ICatalogGeneration;
  Lifecycle: IRuntimeLifecycle;
  N: SizeInt;
begin
  Manifest := Default(TBundleManifestData);
  Manifest.IndexName := 'docs';
  Manifest.BundleDigest := StringOfChar('a', 64);
  SetLength(Documents, 1);
  Documents[0] := Default(TDocument);
  Documents[0].SourceID := 'source-1';
  Documents[0].Name := 'guide.md';
  Documents[0].ContentSha256 := StringOfChar('b', 64);
  Documents[0].Text := 'The complete packaged body.';
  Documents[0].ByteCount := Length(Documents[0].Text);
  if AByteCount > 0 then Documents[0].ByteCount := AByteCount;
  Documents[0].FrontMatterStatus := AFrontMatterStatus;
  if AFrontMatterStatus = fmsInvalid then
    Documents[0].FrontMatterDiagnostic := TOpcOptionalString.Some('invalid mapping');
  SetLength(Documents[0].References, 3);
  Documents[0].References[0] := Default(TDocumentReference);
  Documents[0].References[0].Name := 'README.md';
  Documents[0].References[0].TargetSourceID :=
    TOpcOptionalString.Some('source-readme');
  Documents[0].References[0].Available := True;
  Documents[0].References[1] := Default(TDocumentReference);
  Documents[0].References[1].Name := 'https://example.test/remote';
  Documents[0].References[1].ExternalUri :=
    TOpcOptionalString.Some('https://example.test/remote');
  Documents[0].References[2] := Default(TDocumentReference);
  Documents[0].References[2].Available := False;
  SetLength(Chunks, 1);
  Chunks[0] := Default(TChunk);
  Chunks[0].ChunkID := StringOfChar('d', 64);
  Chunks[0].SourceID := Documents[0].SourceID;
  Chunks[0].Text := 'The packaged chunk.';
  Chunks[0].LineStart := 1;
  Chunks[0].LineEnd := 1;
  Chunks[0].FrontMatterStatus := AFrontMatterStatus;
  N := 1;
  if AIncludeReadme then begin
    SetLength(Documents, N + 1);
    Documents[N] := Default(TDocument);
    Documents[N].SourceID := 'source-readme';
    Documents[N].Name := 'README.md';
    Documents[N].Text := 'The root README.';
    Documents[N].ByteCount := Length(Documents[N].Text);
    Documents[N].FrontMatterStatus := fmsAbsent;
    Inc(N);
  end;
  if AIncludeLlm then begin
    SetLength(Documents, N + 1);
    Documents[N] := Default(TDocument);
    Documents[N].SourceID := 'source-llm';
    Documents[N].Name := 'llm.txt';
    Documents[N].Text := 'The root llm document.';
    Documents[N].ByteCount := Length(Documents[N].Text);
  end;
  AReader := TResolverReader.Create(Manifest, Documents, Chunks, Passages, nil);
  BundleReader := AReader;
  Summary := Default(TIndexSummary);
  Summary.Name := 'docs';
  Summary.BundleDigest := Manifest.BundleDigest;
  Catalog := TFakeCatalogGeneration.Create(1, Summary, BundleReader, nil, nil, False);
  Lifecycle := TTestLifecycle.Create(Catalog);
  AService := TDocumentService.Create(Lifecycle, AResponseLimit);
end;

procedure TRetrievalDocumentTests.TestFrontMatterUsesMetadataWithoutReadingBody;
var
  Service: IDocumentService;
  Reader: TFakeBundleReader;
  Names: TOpcStringArray;
  Auth: IAuthorizationContext;
  ResultValue: TFrontMatterResult;
  Scope: TDocumentScope;
begin
  Names := nil;
  SetLength(Names, 1); Names[0] := 'guide.md';
  MakeService(Service, Reader);
  Scope := Default(TDocumentScope);
  Scope.IsRestricted := True; Scope.AuthorizedNames := Names;
  Auth := TTestAuthorization.Create(True, Scope);
  ResultValue := Service.FrontMatter('docs', 'guide.md',
    TOpcOptionalString.None, Auth, nil);
  AssertEquals(Ord(fmsAbsent), Ord(ResultValue.Status));
  AssertEquals(QWord(0), Reader.BodyReadCount);
end;

procedure TRetrievalDocumentTests.TestDeniedDocumentDoesNotReadBody;
var
  Service: IDocumentService;
  Reader: TFakeBundleReader;
  Names, OtherNames: TOpcStringArray;
  Auth: IAuthorizationContext;
  Scope: TDocumentScope;
  Failed: Boolean;
begin
  Names := nil; SetLength(Names, 1); Names[0] := 'guide.md';
  MakeService(Service, Reader);
  OtherNames := nil; SetLength(OtherNames, 1); OtherNames[0] := 'elsewhere.md';
  Scope := Default(TDocumentScope);
  Scope.IsRestricted := True;
  Scope.AuthorizedNames := OtherNames;
  Auth := TTestAuthorization.Create(True, Scope);
  Failed := False;
  try
    Service.FetchDocument('docs', 'guide.md', TOpcOptionalString.None, Auth, nil);
  except
    on E: EOpcServiceError do Failed := E.Code = secAccessDenied;
  end;
  AssertTrue('a document outside the authorization scope is denied', Failed);
  AssertEquals(QWord(0), Reader.BodyReadCount);
end;

procedure TRetrievalDocumentTests.TestDigestMismatchPrecedesBodyRead;
var
  Service: IDocumentService;
  Reader: TFakeBundleReader;
  Names: TOpcStringArray;
  Auth: IAuthorizationContext;
  Scope: TDocumentScope;
  Failed: Boolean;
begin
  Names := nil; SetLength(Names, 1); Names[0] := 'guide.md';
  MakeService(Service, Reader);
  Scope := Default(TDocumentScope); Scope.AuthorizedNames := Names;
  Auth := TTestAuthorization.Create(True, Scope);
  Failed := False;
  try
    Service.FetchDocument('docs', 'guide.md',
      TOpcOptionalString.Some(StringOfChar('c', 64)), Auth, nil);
  except
    on E: EOpcServiceError do
      Failed := E.Code = secBundleVersionUnavailable;
  end;
  AssertTrue('a mismatched digest is rejected', Failed);
  AssertEquals(QWord(0), Reader.BodyReadCount);
end;

procedure TRetrievalDocumentTests.TestInvalidNameUsesTypedArgumentError;
var
  Service: IDocumentService;
  Reader: TFakeBundleReader;
  Names: TOpcStringArray;
  Scope: TDocumentScope;
  Auth: IAuthorizationContext;
  Failed: Boolean;
begin
  Names := nil; SetLength(Names, 1); Names[0] := 'guide.md';
  MakeService(Service, Reader);
  Scope := Default(TDocumentScope); Scope.AuthorizedNames := Names;
  Auth := TTestAuthorization.Create(True, Scope);
  Failed := False;
  try
    Service.FetchDocument('docs', '../guide.md', TOpcOptionalString.None,
      Auth, nil);
  except
    on E: EOpcServiceError do Failed := E.Code = secInvalidArguments;
  end;
  AssertTrue('invalid authored names use invalid_arguments', Failed);
  AssertEquals(QWord(0), Reader.BodyReadCount);
end;

procedure TRetrievalDocumentTests.TestChunkDigestSyntaxIsCheckedBeforeLookup;
var
  Service: IDocumentService;
  Reader: TFakeBundleReader;
  Auth: IAuthorizationContext;
  Failed: Boolean;
begin
  MakeService(Service, Reader);
  Auth := TTestAuthorization.Create(True, Default(TDocumentScope));
  Failed := False;
  try
    Service.GetChunk('docs', 'bad', StringOfChar('d', 64), Auth, nil);
  except
    on E: EOpcServiceError do Failed := E.Code = secInvalidArguments;
  end;
  AssertTrue('malformed digests fail before reader lookup', Failed);
  AssertEquals(QWord(0), Reader.BodyReadCount);
end;

procedure TRetrievalDocumentTests.TestFetchReturnsCompleteSourceText;
var
  Service: IDocumentService;
  Reader: TFakeBundleReader;
  Names: TOpcStringArray;
  Auth: IAuthorizationContext;
  Scope: TDocumentScope;
  Value: TDocumentResult;
begin
  Names := nil; SetLength(Names, 1); Names[0] := 'guide.md';
  MakeService(Service, Reader);
  Scope := Default(TDocumentScope); Scope.IsRestricted := True;
  Scope.AuthorizedNames := Names;
  Auth := TTestAuthorization.Create(True, Scope);
  Value := Service.FetchDocument('docs', 'alias.md', TOpcOptionalString.None,
    Auth, nil);
  AssertEquals('The complete packaged body.', string(Value.Document.Text));
  AssertEquals('guide.md', string(Value.Document.Name));
  AssertEquals(QWord(1), Reader.BodyReadCount);
end;

procedure TRetrievalDocumentTests.TestChunkFetchChecksDigestAndReturnsPackagedText;
var
  Service: IDocumentService;
  Reader: TFakeBundleReader;
  Names: TOpcStringArray;
  Scope: TDocumentScope;
  Auth: IAuthorizationContext;
  Value: TSearchHit;
begin
  Names := nil; SetLength(Names, 1); Names[0] := 'guide.md';
  MakeService(Service, Reader);
  Scope := Default(TDocumentScope); Scope.IsRestricted := True;
  Scope.AuthorizedNames := Names;
  Auth := TTestAuthorization.Create(True, Scope);
  Value := Service.GetChunk('docs', StringOfChar('a', 64),
    StringOfChar('d', 64), Auth, nil);
  AssertEquals('The packaged chunk.', string(Value.Text));
  AssertEquals('guide.md', string(Value.Name));
  AssertEquals(StringOfChar('d', 64), string(Value.ChunkID.Value));
end;

procedure TRetrievalDocumentTests.TestDeniedLocalReferencesAreOmitted;
var
  Service: IDocumentService;
  Reader: TFakeBundleReader;
  Names: TOpcStringArray;
  Scope: TDocumentScope;
  Auth: IAuthorizationContext;
  Value: TDocumentResult;
begin
  Names := nil; SetLength(Names, 1); Names[0] := 'guide.md';
  MakeService(Service, Reader);
  Scope := Default(TDocumentScope); Scope.IsRestricted := True;
  Scope.AuthorizedNames := Names;
  Auth := TTestAuthorization.Create(True, Scope);
  Value := Service.FetchDocument('docs', 'guide.md', TOpcOptionalString.None,
    Auth, nil);
  AssertEquals('only the external reference remains visible', 1,
    Length(Value.Document.References));
  AssertEquals('https://example.test/remote',
    string(Value.Document.References[0].ExternalUri.Value));
  AssertEquals('reference filtering reads metadata only', QWord(1),
    Reader.BodyReadCount);
end;

procedure TRetrievalDocumentTests.TestInvalidStoredReferenceDoesNotFailUnscopedFetch;
var
  Service: IDocumentService;
  Reader: TFakeBundleReader;
  Auth: IAuthorizationContext;
  Value: TDocumentResult;
begin
  MakeService(Service, Reader);
  Auth := TTestAuthorization.Create(True, Default(TDocumentScope));
  Value := Service.FetchDocument('docs', 'guide.md', TOpcOptionalString.None,
    Auth, nil);
  AssertEquals('unavailable malformed reference data is retained when unscoped',
    3, Length(Value.Document.References));
end;

procedure TRetrievalDocumentTests.TestRootFetchPrefersReadme;
var
  Service: IDocumentService;
  Reader: TFakeBundleReader;
  Names: TOpcStringArray;
  Scope: TDocumentScope;
  Auth: IAuthorizationContext;
  Value: TDocumentResult;
begin
  Names := nil; SetLength(Names, 2);
  Names[0] := 'README.md'; Names[1] := 'llm.txt';
  MakeService(Service, Reader);
  Scope := Default(TDocumentScope); Scope.IsRestricted := True;
  Scope.AuthorizedNames := Names;
  Auth := TTestAuthorization.Create(True, Scope);
  Value := Service.FetchRootDocument('docs', TOpcOptionalString.None, Auth, nil);
  AssertEquals('README.md', string(Value.Document.Name));
  AssertEquals('The root README.', string(Value.Document.Text));
end;

procedure TRetrievalDocumentTests.TestRootFetchFallsBackToLlmText;
var
  Service: IDocumentService;
  Reader: TFakeBundleReader;
  Names: TOpcStringArray;
  Scope: TDocumentScope;
  Auth: IAuthorizationContext;
  Value: TDocumentResult;
begin
  Names := nil; SetLength(Names, 1); Names[0] := 'llm.txt';
  MakeService(Service, Reader, fmsAbsent, 0, 8388608 - 66560, False, True);
  Scope := Default(TDocumentScope); Scope.IsRestricted := True;
  Scope.AuthorizedNames := Names;
  Auth := TTestAuthorization.Create(True, Scope);
  Value := Service.FetchRootDocument('docs', TOpcOptionalString.None, Auth, nil);
  AssertEquals('llm.txt', string(Value.Document.Name));
end;

procedure TRetrievalDocumentTests.TestMissingRootDocumentIsTyped;
var
  Service: IDocumentService;
  Reader: TFakeBundleReader;
  Auth: IAuthorizationContext;
  Failed: Boolean;
begin
  MakeService(Service, Reader, fmsAbsent, 0, 8388608 - 66560, False, False);
  Auth := TTestAuthorization.Create(True, Default(TDocumentScope));
  Failed := False;
  try
    Service.FetchRootDocument('docs', TOpcOptionalString.None, Auth, nil);
  except
    on E: EOpcServiceError do Failed := E.Code = secRootDocumentNotFound;
  end;
  AssertTrue('a missing root document uses its typed error', Failed);
  AssertEquals(QWord(0), Reader.BodyReadCount);
end;

procedure TRetrievalDocumentTests.TestInvalidFrontMatterIsTyped;
var
  Service: IDocumentService;
  Reader: TFakeBundleReader;
  Names: TOpcStringArray;
  Scope: TDocumentScope;
  Auth: IAuthorizationContext;
  Failed: Boolean;
begin
  Names := nil; SetLength(Names, 1); Names[0] := 'guide.md';
  MakeService(Service, Reader, fmsInvalid);
  Scope := Default(TDocumentScope); Scope.AuthorizedNames := Names;
  Auth := TTestAuthorization.Create(True, Scope);
  Failed := False;
  try
    Service.FrontMatter('docs', 'guide.md', TOpcOptionalString.None, Auth, nil);
  except
    on E: EOpcServiceError do
      Failed := (E.Code = secFrontMatterInvalid) and E.HasDiagnostic;
  end;
  AssertTrue('invalid metadata uses its typed error', Failed);
  AssertEquals(QWord(0), Reader.BodyReadCount);
end;

procedure TRetrievalDocumentTests.TestOversizedDocumentIsRejectedBeforeBodyRead;
var
  Service: IDocumentService;
  Reader: TFakeBundleReader;
  Names: TOpcStringArray;
  Scope: TDocumentScope;
  Auth: IAuthorizationContext;
  Failed: Boolean;
begin
  Names := nil; SetLength(Names, 1); Names[0] := 'guide.md';
  MakeService(Service, Reader, fmsAbsent, 4 * 1024 * 1024 + 1);
  Scope := Default(TDocumentScope); Scope.AuthorizedNames := Names;
  Auth := TTestAuthorization.Create(True, Scope);
  Failed := False;
  try
    Service.FetchDocument('docs', 'guide.md', TOpcOptionalString.None, Auth, nil);
  except
    on E: EOpcServiceError do Failed := E.Code = secResponseTooLarge;
  end;
  AssertTrue('oversized source is rejected', Failed);
  AssertEquals(QWord(0), Reader.BodyReadCount);
end;

procedure TRetrievalDocumentTests.TestResponseBudgetUsesEncodedSize;
var
  Service: IDocumentService;
  Reader: TFakeBundleReader;
  Names: TOpcStringArray;
  Scope: TDocumentScope;
  Auth: IAuthorizationContext;
  Failed: Boolean;
begin
  Names := nil; SetLength(Names, 1); Names[0] := 'guide.md';
  MakeService(Service, Reader, fmsAbsent, 0, 40);
  Scope := Default(TDocumentScope); Scope.AuthorizedNames := Names;
  Auth := TTestAuthorization.Create(True, Scope);
  Failed := False;
  try
    Service.FetchDocument('docs', 'guide.md', TOpcOptionalString.None, Auth, nil);
  except
    on E: EOpcServiceError do Failed := E.Code = secResponseTooLarge;
  end;
  AssertTrue('the encoded result must fit the configured byte budget', Failed);
  AssertEquals(QWord(1), Reader.BodyReadCount);
end;

procedure TRetrievalDocumentTests.TestScopeIntersectionPreservesLiteralPercentNames;
var
  Auth, Request: TDocumentScope;
  Prefix: TOpcOptionalString;
  Effective: TEffectiveDocumentScope;
begin
  Auth := Default(TDocumentScope);
  Auth.IsRestricted := True;
  SetLength(Auth.AuthorizedNames, 1);
  Auth.AuthorizedNames[0] := 'literal%dir/guide.md';
  Prefix := TOpcOptionalString.Some('literal%25dir');
  Effective := IntersectDocumentScope(Auth, Prefix);
  AssertFalse(Effective.IsEmpty);
  AssertTrue(IsCanonicalNameInScope(Effective, 'literal%dir/guide.md'));
  AssertFalse(IsCanonicalNameInScope(Effective, 'literal%25dir/guide.md'));
end;

procedure TRetrievalDocumentTests.TestRootPrefixIncludesAllNames;
var
  Scope: TDocumentScope;
  Effective: TEffectiveDocumentScope;
begin
  Scope := Default(TDocumentScope);
  Effective := IntersectDocumentScope(Scope, TOpcOptionalString.Some('/'));
  AssertTrue(IsCanonicalNameInScope(Effective, 'nested/guide.md'));
end;

procedure TRetrievalDocumentTests.TestCanonicalAuthPrefixDropsTrailingSeparator;
var
  Scope: TDocumentScope;
  Effective: TEffectiveDocumentScope;
begin
  Scope := Default(TDocumentScope);
  Scope.IsRestricted := True;
  Scope.PathPrefix := TOpcOptionalString.Some('literal%dir/');
  Effective := IntersectDocumentScope(Scope, TOpcOptionalString.None);
  AssertTrue(IsCanonicalNameInScope(Effective, 'literal%dir/guide.md'));
  AssertFalse(IsCanonicalNameInScope(Effective, 'literal%dirx/guide.md'));
end;

initialization
  RegisterTest(TRetrievalDocumentTests);
end.
