{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: runtime_access_tests
notes:
  - this checks certificate identity, index policy, and generation retention
---
}
unit Runtime.Access.Test;

{$mode delphi}{$H+}{$interfaces com}

interface

uses fpcunit, testregistry;

type
  TRuntimeAccessTests = class(TTestCase)
  published
    procedure TestVerifiedUriIdentityAndConfiguredIndexSet;
    procedure TestMissingUnknownAndAmbiguousCertificateIdentity;
    procedure TestStdioContextRetainsCatalogSnapshot;
    procedure TestRuntimeFactoryRequiresMtlsAndMapsLimits;
    procedure TestHttpFactoryRejectsUnenforceableModes;
    procedure TestUnavailableCatalogIsCountedAndRejected;
    procedure TestAccessLogOmitsQueryAndIdentityFields;
    procedure TestHealthEndpointsRequireIdentityAndReportReadiness;
  end;

implementation

uses
  Classes, SysUtils, Http2Server, Http2Server.ClientCert, Http.Mock,
  Opc.Core.Cancellation, Opc.Core.Errors, Opc.Core.Interfaces, Opc.Core.Types,
  Opc.Runtime.Access, Opc.Runtime.Config, Opc.Runtime.Lifecycle,
  Opc.Runtime.HttpConfig, Opc.Runtime.Health, Opc.Transport.Http, Opc.Transport.Http.Server;

type
  TFakeCatalog = class(TInterfacedObject, ICatalogGeneration)
  private
    FGeneration: QWord;
    FNames: TOpcStringArray;
  public
    destructor Destroy; override;
    function Generation: QWord;
    function IndexSummaries: TIndexSummaryArray;
    function Reader(const AIndexName: UTF8String): IBundleReader;
    function VectorIndex(const AIndexName: UTF8String): IVectorIndex;
    function EmbedderForIndex(const AIndexName: UTF8String): IEmbedder;
    function IsReadyForSemantic: Boolean;
    constructor Create(AGeneration: QWord; const ANames: TOpcStringArray);
  end;

  TFakeLifecycle = class(TInterfacedObject, IRuntimeLifecycle)
  private
    FCurrent: ICatalogGeneration;
  public
    constructor Create(const ACatalog: ICatalogGeneration);
    function AcquireRequest(const ARequestCancellation: IOpcCancellationToken = nil): IRuntimeRequestLease;
    procedure Shutdown;
    function WaitForDrain(ATimeoutMs: QWord = 0): Boolean;
    function IsLive: Boolean;
    function IsReady: Boolean;
    function CurrentGeneration: ICatalogGeneration;
  end;

  TNoopHttpHandler = class(TInterfacedObject, IOpcHttpHandler)
  public
    procedure Handle(const ARequest: IServerRequest; const AResponse: IServerResponse);
    procedure Stop;
    function ActiveRequests: SizeInt;
  end;

var
  CatalogDestroyed: Integer;
  LifecycleAcquireCalls: Integer;

function FixtureText(const AName: string): UTF8String;
var F: TFileStream; B: TBytes;
begin
  F := TFileStream.Create('test/fixtures/contracts/config/' + AName,
    fmOpenRead or fmShareDenyNone);
  try
    SetLength(B, F.Size);
    if Length(B) > 0 then F.ReadBuffer(B[0], Length(B));
    SetLength(Result, Length(B));
    if Length(B) > 0 then Move(B[0], Result[1], Length(B));
  finally F.Free end;
end;

function MakeConfig(const AName: string): TRuntimeConfig;
begin
  Result := ParseRuntimeConfig(FixtureText(AName), '/tmp/opc-access-test');
end;

procedure Touch(const APath: string);
var F: TFileStream;
begin
  F := TFileStream.Create(APath, fmCreate);
  F.Free;
end;

function MakeCatalog: ICatalogGeneration;
var Names: TOpcStringArray;
begin
  SetLength(Names, 2);
  Names[0] := 'manual';
  Names[1] := 'unconfigured';
  Result := TFakeCatalog.Create(17, Names);
end;

function MakeLifecycle(const ACatalog: ICatalogGeneration): IRuntimeLifecycle;
begin
  Result := TFakeLifecycle.Create(ACatalog);
end;

function MakeCertificate(const AUris: array of string): IClientCertificate;
var D: TClientCertificateData; I: SizeInt;
begin
  D := Default(TClientCertificateData);
  SetLength(D.SanUri, Length(AUris));
  for I := 0 to High(AUris) do D.SanUri[I] := AUris[I];
  D.Sha256 := StringOfChar('a', 64);
  Result := NewClientCertificate(D);
end;

function MakeRequest(const ACertificate: IClientCertificate): IServerRequest;
var R: TMockRequest;
begin
  R := TMockRequest.Create('POST', '/mcp', nil);
  R.ClientCertificateValue := ACertificate;
  Result := R;
end;

procedure AssertAccessDenied(const Policy: IHttpRequestPolicy;
  const Request: IServerRequest);
var Failed: Boolean;
begin
  Failed := False;
  try Policy.Authorize(Request)
  except
    on E: EOpcServiceError do Failed := E.Code = secAccessDenied;
  end;
  if not Failed then raise Exception.Create('request must be denied');
end;

constructor TFakeCatalog.Create(AGeneration: QWord; const ANames: TOpcStringArray);
begin
  inherited Create;
  FGeneration := AGeneration;
  FNames := Copy(ANames);
end;

destructor TFakeCatalog.Destroy;
begin
  Inc(CatalogDestroyed);
  inherited Destroy;
end;

function TFakeCatalog.Generation: QWord;
begin Result := FGeneration end;

function TFakeCatalog.IndexSummaries: TIndexSummaryArray;
var I: SizeInt;
begin
  SetLength(Result, Length(FNames));
  for I := 0 to High(FNames) do Result[I].Name := FNames[I];
end;

function TFakeCatalog.Reader(const AIndexName: UTF8String): IBundleReader;
begin Result := nil end;
function TFakeCatalog.VectorIndex(const AIndexName: UTF8String): IVectorIndex;
begin Result := nil end;
function TFakeCatalog.EmbedderForIndex(const AIndexName: UTF8String): IEmbedder;
begin Result := nil end;
function TFakeCatalog.IsReadyForSemantic: Boolean;
begin Result := True end;

constructor TFakeLifecycle.Create(const ACatalog: ICatalogGeneration);
begin inherited Create; FCurrent := ACatalog end;
function TFakeLifecycle.AcquireRequest(
  const ARequestCancellation: IOpcCancellationToken): IRuntimeRequestLease;
begin
  Inc(LifecycleAcquireCalls);
  raise EOpcServiceError.Create(secOverloaded, 'unused test operation');
end;
procedure TFakeLifecycle.Shutdown;
begin FCurrent := nil end;
function TFakeLifecycle.WaitForDrain(ATimeoutMs: QWord): Boolean;
begin Result := True end;
function TFakeLifecycle.IsLive: Boolean;
begin Result := FCurrent <> nil end;
function TFakeLifecycle.IsReady: Boolean;
begin Result := FCurrent <> nil end;
function TFakeLifecycle.CurrentGeneration: ICatalogGeneration;
begin Result := FCurrent end;

procedure TNoopHttpHandler.Handle(const ARequest: IServerRequest;
  const AResponse: IServerResponse);
begin end;
procedure TNoopHttpHandler.Stop;
begin end;
function TNoopHttpHandler.ActiveRequests: SizeInt;
begin Result := 0 end;

procedure TRuntimeAccessTests.TestVerifiedUriIdentityAndConfiguredIndexSet;
var
  C: TRuntimeConfig;
  CatalogValue: ICatalogGeneration;
  Lifecycle: IRuntimeLifecycle;
  Policy: IHttpRequestPolicy;
  Diagnostics: IRuntimeAccessDiagnostics;
  Request: IServerRequest;
  Auth: IAuthorizationContext;
  Counts: TAccessFailureSnapshot;
  Scope: TDocumentScope;
begin
  C := MakeConfig('runtime-http-mtls-v1.json');
  CatalogDestroyed := 0;
  CatalogValue := MakeCatalog;
  Lifecycle := MakeLifecycle(CatalogValue);
  CatalogValue := nil;
  Policy := CreateHttpRuntimePolicy(C, Lifecycle, Diagnostics);
  LifecycleAcquireCalls := 0;
  Request := MakeRequest(MakeCertificate([
    'spiffe://opc/agent/test', 'spiffe://opc/agent/test']));
  Auth := Policy.Authorize(Request);
  AssertEquals('spiffe://opc/agent/test', string(Auth.Identity));
  AssertTrue(Auth.CanReadIndex('manual'));
  AssertFalse(Auth.CanReadIndex('private'));
  AssertFalse(Auth.CanReadIndex('unconfigured'));
  Scope := Auth.DocumentScope('private');
  AssertTrue(Scope.IsRestricted);
  Lifecycle.Shutdown;
  Lifecycle := nil;
  AssertEquals('HTTP auth context retains its catalog snapshot', 0, CatalogDestroyed);
  AssertEquals('authorization takes no second admission lease', 0, LifecycleAcquireCalls);
  Counts := Diagnostics.Snapshot;
  AssertEquals(1, Int64(Counts.Authorized));
  Auth := nil;
end;

procedure TRuntimeAccessTests.TestMissingUnknownAndAmbiguousCertificateIdentity;
var
  C: TRuntimeConfig;
  Lifecycle: IRuntimeLifecycle;
  Policy: IHttpRequestPolicy;
  Diagnostics: IRuntimeAccessDiagnostics;
  Counts: TAccessFailureSnapshot;
begin
  C := MakeConfig('runtime-http-mtls-v1.json');
  SetLength(C.AccessPolicy.AllowedIdentities, 2);
  C.AccessPolicy.AllowedIdentities[1] := 'spiffe://opc/agent/second';
  Lifecycle := MakeLifecycle(MakeCatalog);
  Policy := CreateHttpRuntimePolicy(C, Lifecycle, Diagnostics);
  AssertAccessDenied(Policy, MakeRequest(nil));
  AssertAccessDenied(Policy, MakeRequest(MakeCertificate(['spiffe://other/agent'])));
  AssertAccessDenied(Policy, MakeRequest(MakeCertificate([
    'spiffe://opc/agent/test', 'spiffe://opc/agent/second'])));
  Counts := Diagnostics.Snapshot;
  AssertEquals(1, Int64(Counts.MissingCertificate));
  AssertEquals(1, Int64(Counts.IdentityNotAllowed));
  AssertEquals(1, Int64(Counts.AmbiguousIdentity));
end;

procedure TRuntimeAccessTests.TestStdioContextRetainsCatalogSnapshot;
var
  C: TRuntimeConfig;
  CatalogValue: ICatalogGeneration;
  Lifecycle: IRuntimeLifecycle;
  Auth: IAuthorizationContext;
begin
  C := MakeConfig('runtime-v1.json');
  CatalogDestroyed := 0;
  CatalogValue := MakeCatalog;
  Lifecycle := MakeLifecycle(CatalogValue);
  CatalogValue := nil;
  Auth := CreateStdioAuthorizationContext(C, Lifecycle);
  AssertEquals('local-stdio', string(Auth.Identity));
  AssertTrue(Auth.CanReadIndex('manual'));
  Lifecycle.Shutdown;
  Lifecycle := nil;
  AssertEquals(0, CatalogDestroyed);
  Auth := nil;
end;

procedure TRuntimeAccessTests.TestRuntimeFactoryRequiresMtlsAndMapsLimits;
var
  C: TRuntimeConfig;
  Transport: THttpTransportOptions;
  Listener: THttpListenerOptions;
  Factory: THttp2ServerFactory;
  Handler: IOpcHttpHandler;
  Problems: TArray<string>;
begin
  C := MakeConfig('runtime-http-mtls-v1.json');
  ForceDirectories('/tmp/opc-access-test/tls');
  Touch('/tmp/opc-access-test/tls/server.crt');
  Touch('/tmp/opc-access-test/tls/server.key');
  Touch('/tmp/opc-access-test/tls/clients.pem');
  Transport := RuntimeHttpTransportOptions(C);
  Listener := RuntimeHttpListenerOptions(C);
  AssertEquals('transport body bytes', 1048576, Transport.MaximumBodyBytes);
  AssertEquals('transport active requests', 8, Transport.MaximumInFlight);
  AssertEquals('transport detached requests', 8, Transport.MaximumDetached);
  AssertEquals('transport queue bytes', 8388640, Transport.MaximumSseQueueBytes);
  AssertFalse('allow-list origin policy is not same-origin', Transport.SameOriginAllowed);
  AssertTrue('listener enables TLS', Listener.UseTls);
  AssertEquals('listener client CA path', '/tmp/opc-access-test/tls/clients.pem', Listener.Tls.ClientCaFile);
  AssertTrue('listener requires a client certificate', Listener.Tls.ClientCertMode = ccmRequired);
  AssertTrue('listener does not use a subject-string principal', Listener.Tls.ClientCertPrincipal = ccpNone);
  Handler := TNoopHttpHandler.Create;
  Factory := RuntimeHttpServerFactory(Handler, C);
  if not Factory.Validate(Problems) then
    raise Exception.Create('runtime factory validation failed: ' + Factory.ProblemText);
  AssertFalse('runtime TLS factory rejects cleartext', Factory.ClearTextAllowed);
  AssertTrue('runtime factory keeps HTTP/1.1 fallback', Factory.Http11Fallback);
  AssertTrue('runtime factory requires a client certificate', Factory.Tls.ClientCertMode = ccmRequired);
  AssertTrue('runtime factory disables subject-string principal', Factory.Tls.ClientCertPrincipal = ccpNone);
end;

procedure TRuntimeAccessTests.TestHttpFactoryRejectsUnenforceableModes;
var C: TRuntimeConfig; Failed: Boolean;
begin
  C := MakeConfig('runtime-http-mtls-v1.json');
  C.AccessPolicy.Mode := ramPrivateNetwork;
  Failed := False;
  try RuntimeHttpTransportOptions(C)
  except on E: EOpcCoreError do Failed := E.Kind = cekInvalidArgument end;
  AssertTrue('HTTP private_network has no peer boundary', Failed);
  C.AccessPolicy.Mode := ramTrustedIngress;
  Failed := False;
  try RuntimeHttpTransportOptions(C)
  except on E: EOpcCoreError do Failed := E.Kind = cekInvalidArgument end;
  AssertTrue('HTTP trusted_ingress has no peer boundary', Failed);
end;

procedure TRuntimeAccessTests.TestUnavailableCatalogIsCountedAndRejected;
var
  C: TRuntimeConfig;
  Lifecycle: IRuntimeLifecycle;
  Policy: IHttpRequestPolicy;
  Diagnostics: IRuntimeAccessDiagnostics;
  Failed: Boolean;
  Counts: TAccessFailureSnapshot;
begin
  C := MakeConfig('runtime-http-mtls-v1.json');
  Lifecycle := MakeLifecycle(nil);
  Policy := CreateHttpRuntimePolicy(C, Lifecycle, Diagnostics);
  Failed := False;
  try
    Policy.Authorize(MakeRequest(MakeCertificate(['spiffe://opc/agent/test'])));
  except
    on E: EOpcServiceError do Failed := E.Code = secSemanticUnavailable;
  end;
  AssertTrue('unavailable catalog is a service-unavailable failure', Failed);
  Counts := Diagnostics.Snapshot;
  AssertEquals(1, Int64(Counts.CatalogUnavailable));
end;

procedure TRuntimeAccessTests.TestAccessLogOmitsQueryAndIdentityFields;
var R: TAccessLogRecord; S: UTF8String;
begin
  R := Default(TAccessLogRecord);
  R.Method := 'POST';
  R.Protocol := 'HTTP/2.0';
  R.Target := '/mcp?query=private-text';
  R.Principal := 'spiffe://example/private-identity';
  R.UserAgent := 'private-user-agent';
  R.Referer := 'https://example/private-reference';
  R.Status := 200;
  R.DurationMs := 12;
  R.BodyOctets := 256;
  S := FormatRuntimeAccessLog(R);
  AssertTrue(Pos('http_request', string(S)) > 0);
  AssertTrue(Pos('HTTP/2.0', string(S)) > 0);
  AssertTrue(Pos('200', string(S)) > 0);
  AssertEquals(0, Pos('private-text', string(S)));
  AssertEquals(0, Pos('private-identity', string(S)));
  AssertEquals(0, Pos('private-user-agent', string(S)));
  AssertEquals(0, Pos('private-reference', string(S)));
end;

procedure TRuntimeAccessTests.TestHealthEndpointsRequireIdentityAndReportReadiness;
var Lifecycle: IRuntimeLifecycle; Handler: IOpcHttpHandler;
  Policy: IHttpRequestPolicy; Diagnostics: IRuntimeAccessDiagnostics;
  Request: IServerRequest; Response: IServerResponse;
  R: TMockRequest; S: TMockResponse;
  procedure Call(const Method, Path: string; Verified: Boolean; Expected: Integer);
  begin
    R := TMockRequest.Create(Method,Path,nil); Request := R;
    if Verified then R.ClientCertificateValue := MakeCertificate(['spiffe://opc/agent/test']);
    S := TMockResponse.Create(nil); Response := S;
    Handler.Handle(Request,Response);
    AssertEquals(Expected,S.Status); AssertTrue(S.Finished);
  end;
begin
  Lifecycle := MakeLifecycle(MakeCatalog);
  Policy := CreateHttpRuntimePolicy(MakeConfig('runtime-http-mtls-v1.json'),Lifecycle,Diagnostics);
  Handler := CreateRuntimeHealthHandler(TNoopHttpHandler.Create,Policy,Lifecycle);
  Call('GET','/ready',False,403);
  Call('GET','/ready',True,200);
  AssertEquals('{"status":"ok"}',string(S.Body));
  Call('GET','/live',True,200);
  Call('POST','/ready',True,405);
  { The real policy checks identity before it reports the unavailable catalog. }
  Lifecycle.Shutdown;
  Call('GET','/ready',True,503);
  Call('GET','/live',True,503);
  Call('GET','/ready',False,403);
end;

initialization
  RegisterTest(TRuntimeAccessTests);
end.
