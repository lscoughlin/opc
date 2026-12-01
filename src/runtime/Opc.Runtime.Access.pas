{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: runtime_access_policy
notes:
  - HTTP identities match verified client certificate URI subject alternative names
  - authorization contexts retain one immutable catalog generation
  - stdio identity represents the local process boundary
---
}
unit Opc.Runtime.Access;

{$mode delphi}{$H+}{$interfaces com}

interface

uses
  Http2.Server, Opc.Core.Interfaces, Opc.Runtime.Config,
  Opc.Runtime.Lifecycle, Opc.Transport.Http;

type
  TAccessFailureSnapshot = record
    Authorized, MissingCertificate, IdentityNotAllowed, AmbiguousIdentity,
      CatalogUnavailable: QWord;
  end;

  IRuntimeAccessDiagnostics = interface
    ['{EAD0B66F-584E-4B69-AFD0-12E9A5D2BE06}']
    function Snapshot: TAccessFailureSnapshot;
  end;

function CreateHttpRuntimePolicy(const AConfig: TRuntimeConfig;
  const ALifecycle: IRuntimeLifecycle;
  out ADiagnostics: IRuntimeAccessDiagnostics): IHttpRequestPolicy;
function CreateStdioAuthorizationContext(const AConfig: TRuntimeConfig;
  const ALifecycle: IRuntimeLifecycle): IAuthorizationContext;
function CreateStderrAccessLogWriter: IAccessLogWriter;
function FormatRuntimeAccessLog(const ARecord: TAccessLogRecord): UTF8String;

implementation

uses
  Classes, SysUtils, SyncObjs, fpjson, Opc.Core.Errors,
  Opc.Core.Types;

type
  TAuthorizationContext = class(TInterfacedObject, IAuthorizationContext)
  private
    FIdentity: UTF8String;
    FCatalog: ICatalogGeneration;
    FIndexes: array of UTF8String;
  public
    constructor Create(const AIdentity: UTF8String;
      const ACatalog: ICatalogGeneration; const AAllowedIndexes: TOpcStringArray);
    function Identity: UTF8String;
    function CanReadIndex(const AIndexName: UTF8String): Boolean;
    function DocumentScope(const AIndexName: UTF8String): TDocumentScope;
  end;

  THttpRuntimePolicy = class(TInterfacedObject, IHttpRequestPolicy,
    IRuntimeAccessDiagnostics)
  private
    FLock: TCriticalSection;
    FLifecycle: IRuntimeLifecycle;
    FAllowed: array of UTF8String;
    FAllowedIndexes: TOpcStringArray;
    FCounts: TAccessFailureSnapshot;
    procedure CountFailure(AKind: Integer);
  public
    constructor Create(const AConfig: TRuntimeConfig;
      const ALifecycle: IRuntimeLifecycle);
    destructor Destroy; override;
    function Authorize(const Request: IServerRequest): IAuthorizationContext;
    function Snapshot: TAccessFailureSnapshot;
  end;

  TStderrAccessLogWriter = class(TInterfacedObject, IAccessLogWriter)
  private
    FLock: TCriticalSection;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Write(const ARecord: TAccessLogRecord);
  end;

constructor TAuthorizationContext.Create(const AIdentity: UTF8String;
  const ACatalog: ICatalogGeneration; const AAllowedIndexes: TOpcStringArray);
var
  Summaries: TIndexSummaryArray;
  I, J, N: SizeInt;
  Found: Boolean;
begin
  inherited Create;
  FIdentity := AIdentity;
  FCatalog := ACatalog;
  if FCatalog = nil then Exit;
  Summaries := FCatalog.IndexSummaries;
  for I := 0 to High(AAllowedIndexes) do begin
    Found := False;
    for J := 0 to High(Summaries) do
      if Summaries[J].Name = AAllowedIndexes[I] then begin
        Found := True;
        Break;
      end;
    if Found then begin
      N := Length(FIndexes);
      SetLength(FIndexes, N + 1);
      FIndexes[N] := AAllowedIndexes[I];
    end;
  end;
end;

function TAuthorizationContext.Identity: UTF8String;
begin
  Result := FIdentity;
end;

function TAuthorizationContext.CanReadIndex(
  const AIndexName: UTF8String): Boolean;
var I: SizeInt;
begin
  for I := 0 to High(FIndexes) do
    if FIndexes[I] = AIndexName then Exit(True);
  Result := False;
end;

function TAuthorizationContext.DocumentScope(
  const AIndexName: UTF8String): TDocumentScope;
begin
  Result := Default(TDocumentScope);
  if not CanReadIndex(AIndexName) then Result.IsRestricted := True;
end;

constructor THttpRuntimePolicy.Create(const AConfig: TRuntimeConfig;
  const ALifecycle: IRuntimeLifecycle);
var I, N: SizeInt;
begin
  inherited Create;
  ValidateRuntimeConfig(AConfig);
  if AConfig.AccessPolicy.Mode <> ramMutualTls then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'HTTP access requires the mutual_tls policy');
  if not (AConfig.Transport in [rtHttp, rtBoth]) then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'HTTP access requires an HTTP transport');
  if Length(AConfig.AccessPolicy.AllowedIdentities) = 0 then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'HTTP access requires an identity allow-list');
  if ALifecycle = nil then
    raise EArgumentException.Create('Runtime lifecycle is required');
  FLock := TCriticalSection.Create;
  FLifecycle := ALifecycle;
  FAllowed := Copy(AConfig.AccessPolicy.AllowedIdentities);
  for I := 0 to High(AConfig.Indexes) do
    if AConfig.Indexes[I].Allowed then begin
      N := Length(FAllowedIndexes);
      SetLength(FAllowedIndexes, N + 1);
      FAllowedIndexes[N] := AConfig.Indexes[I].Name;
    end;
end;

destructor THttpRuntimePolicy.Destroy;
begin
  FLifecycle := nil;
  FLock.Free;
  inherited Destroy;
end;

procedure THttpRuntimePolicy.CountFailure(AKind: Integer);
begin
  FLock.Acquire;
  try
    case AKind of
      0: Inc(FCounts.MissingCertificate);
      1: Inc(FCounts.IdentityNotAllowed);
      2: Inc(FCounts.AmbiguousIdentity);
      3: Inc(FCounts.CatalogUnavailable);
    end;
  finally
    FLock.Release;
  end;
end;

function THttpRuntimePolicy.Authorize(
  const Request: IServerRequest): IAuthorizationContext;
var
  Certificate: IClientCertificate;
  Uris: TArray<string>;
  CatalogValue: ICatalogGeneration;
  Match, Candidate: UTF8String;
  I, J, Matches: SizeInt;
  IsAllowed, AlreadyCounted: Boolean;
begin
  Result := nil;
  if Request = nil then begin
    CountFailure(0);
    raise EOpcServiceError.Create(secAccessDenied,
      'A verified client certificate is required');
  end;
  Certificate := Request.ClientCertificate;
  if Certificate = nil then begin
    CountFailure(0);
    raise EOpcServiceError.Create(secAccessDenied,
      'A verified client certificate is required');
  end;
  Uris := Certificate.SanUri;
  Match := '';
  Matches := 0;
  for I := 0 to High(Uris) do begin
    Candidate := UTF8String(Uris[I]);
    IsAllowed := False;
    for J := 0 to High(FAllowed) do
      if Candidate = FAllowed[J] then begin IsAllowed := True; Break end;
    if not IsAllowed then Continue;
    AlreadyCounted := False;
    for J := 0 to I - 1 do
      if UTF8String(Uris[J]) = Candidate then begin
        AlreadyCounted := True;
        Break;
      end;
    if not AlreadyCounted then begin
      Inc(Matches);
      Match := Candidate;
    end;
  end;
  if Matches = 0 then begin
    CountFailure(1);
    raise EOpcServiceError.Create(secAccessDenied,
      'Client certificate identity is not allowed');
  end;
  if Matches <> 1 then begin
    CountFailure(2);
    raise EOpcServiceError.Create(secAccessDenied,
      'Client certificate has more than one allowed identity');
  end;
  CatalogValue := FLifecycle.CurrentGeneration;
  if CatalogValue = nil then begin
    CountFailure(3);
    raise EOpcServiceError.Create(secSemanticUnavailable,
      'Runtime catalog is unavailable');
  end;
  FLock.Acquire;
  try Inc(FCounts.Authorized) finally FLock.Release end;
  Result := TAuthorizationContext.Create(Match, CatalogValue, FAllowedIndexes);
end;

function THttpRuntimePolicy.Snapshot: TAccessFailureSnapshot;
begin
  FLock.Acquire;
  try Result := FCounts finally FLock.Release end;
end;

constructor TStderrAccessLogWriter.Create;
begin
  inherited Create;
  FLock := TCriticalSection.Create;
end;

destructor TStderrAccessLogWriter.Destroy;
begin
  FLock.Free;
  inherited Destroy;
end;

procedure TStderrAccessLogWriter.Write(const ARecord: TAccessLogRecord);
var Line: UTF8String;
begin
  Line := FormatRuntimeAccessLog(ARecord);
  FLock.Acquire;
  try
    WriteLn(ErrOutput, string(Line));
  finally
    FLock.Release;
  end;
end;

function FormatRuntimeAccessLog(const ARecord: TAccessLogRecord): UTF8String;
var O: TJSONObject;
begin
  O := TJSONObject.Create;
  try
    O.Add('event', 'http_request');
    O.Add('method', ARecord.Method);
    O.Add('protocol', ARecord.Protocol);
    O.Add('status', ARecord.Status);
    O.Add('duration_ms', ARecord.DurationMs);
    O.Add('response_bytes', ARecord.BodyOctets);
    O.Add('remote_address', ARecord.RemoteAddress);
    { Target, Principal, User-Agent and Referer can carry user-controlled text. }
    Result := UTF8String(O.AsJSON);
  finally
    O.Free;
  end;
end;

function CreateHttpRuntimePolicy(const AConfig: TRuntimeConfig;
  const ALifecycle: IRuntimeLifecycle;
  out ADiagnostics: IRuntimeAccessDiagnostics): IHttpRequestPolicy;
var
  Policy: THttpRuntimePolicy;
begin
  Policy := THttpRuntimePolicy.Create(AConfig, ALifecycle);
  Result := Policy;
  ADiagnostics := Policy;
end;

function CreateStdioAuthorizationContext(const AConfig: TRuntimeConfig;
  const ALifecycle: IRuntimeLifecycle): IAuthorizationContext;
var CatalogValue: ICatalogGeneration; AllowedIndexes: TOpcStringArray; I, N: SizeInt;
begin
  ValidateRuntimeConfig(AConfig);
  if not (AConfig.Transport in [rtStdio, rtBoth]) then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'Stdio authorization requires a stdio transport');
  if ALifecycle = nil then
    raise EArgumentException.Create('Runtime lifecycle is required');
  CatalogValue := ALifecycle.CurrentGeneration;
  if CatalogValue = nil then
    raise EOpcServiceError.Create(secAccessDenied,
      'Runtime catalog is unavailable');
  for I := 0 to High(AConfig.Indexes) do
    if AConfig.Indexes[I].Allowed then begin
      N := Length(AllowedIndexes);
      SetLength(AllowedIndexes, N + 1);
      AllowedIndexes[N] := AConfig.Indexes[I].Name;
    end;
  Result := TAuthorizationContext.Create('local-stdio', CatalogValue,
    AllowedIndexes);
end;

function CreateStderrAccessLogWriter: IAccessLogWriter;
begin
  Result := TStderrAccessLogWriter.Create;
end;

end.
