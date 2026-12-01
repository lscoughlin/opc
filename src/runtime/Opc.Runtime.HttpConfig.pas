{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: runtime_http_configuration
notes:
  - runtime HTTP limits map to the generic transport factory
  - remote runtime HTTP access requires mutual TLS
---
}
unit Opc.Runtime.HttpConfig;

{$mode delphi}{$H+}

interface

uses
  Http2Server, Opc.Runtime.Config, Opc.Transport.Http,
  Opc.Transport.Http.Server;

function RuntimeHttpTransportOptions(const AConfig: TRuntimeConfig): THttpTransportOptions;
function RuntimeHttpListenerOptions(const AConfig: TRuntimeConfig): THttpListenerOptions;
function RuntimeHttpServerFactory(const Handler: IOpcHttpHandler;
  const AConfig: TRuntimeConfig; const AccessLog: IAccessLogWriter = nil): THttp2ServerFactory;

implementation

uses
  SysUtils, Opc.Core.Errors, Opc.Runtime.Access;

function RuntimeHttpTransportOptions(const AConfig: TRuntimeConfig): THttpTransportOptions;
var I: SizeInt;
begin
  ValidateRuntimeConfig(AConfig);
  if not AConfig.Http.IsConfigured or not (AConfig.Transport in [rtHttp, rtBoth]) then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'Runtime config does not enable HTTP');
  if AConfig.AccessPolicy.Mode <> ramMutualTls then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'HTTP server requires an enforceable mutual_tls policy');
  Result := THttpTransportOptions.Defaults;
  Result.MaximumBodyBytes := AConfig.Http.MaxBodyBytes;
  Result.MaximumInFlight := AConfig.Limits.MaxInFlight;
  Result.MaximumDetached := AConfig.Limits.MaxDetachedSse;
  Result.MaximumSseQueueBytes := AConfig.Limits.MaxSseQueueBytes;
  Result.RequestTimeoutMilliseconds := AConfig.Limits.RequestTimeoutMs;
  Result.SameOriginAllowed := AConfig.Http.OriginPolicy = ropSameOriginOrAbsent;
  SetLength(Result.AllowedOrigins, Length(AConfig.Http.AllowedOrigins));
  for I := 0 to High(Result.AllowedOrigins) do
    Result.AllowedOrigins[I] := AConfig.Http.AllowedOrigins[I];
end;

function RuntimeHttpListenerOptions(const AConfig: TRuntimeConfig): THttpListenerOptions;
begin
  ValidateRuntimeConfig(AConfig);
  if not AConfig.Http.IsConfigured or not (AConfig.Transport in [rtHttp, rtBoth]) then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'Runtime config does not enable HTTP');
  if AConfig.AccessPolicy.Mode <> ramMutualTls then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'HTTP server requires an enforceable mutual_tls policy');
  Result := THttpListenerOptions.Defaults;
  Result.BindAddress := string(AConfig.Http.BindAddress);
  Result.Port := AConfig.Http.Port;
  Result.HandlerThreads := AConfig.Http.MaxHandlers;
  Result.MaximumHeaderBytes := AConfig.Http.MaxHeaderBytes;
  Result.ShutdownDrainMilliseconds := AConfig.Limits.ShutdownDrainTimeoutMs;
  Result.UseTls := True;
  Result.Tls := Result.Tls.WithCertificateFile(
    string(AConfig.Http.Tls.ServerCertificateFile))
    .WithKeyFile(string(AConfig.Http.Tls.PrivateKeyFile))
    .WithClientCertMode(ccmRequired)
    .WithClientCaFile(string(AConfig.Http.Tls.ClientCaFile))
    .WithClientCertPrincipal(ccpNone);
end;

function RuntimeHttpServerFactory(const Handler: IOpcHttpHandler;
  const AConfig: TRuntimeConfig; const AccessLog: IAccessLogWriter): THttp2ServerFactory;
var
  LogWriter: IAccessLogWriter;
begin
  LogWriter := AccessLog;
  if LogWriter = nil then LogWriter := CreateStderrAccessLogWriter;
  Result := HttpServerFactory(Handler, RuntimeHttpTransportOptions(AConfig),
    RuntimeHttpListenerOptions(AConfig), LogWriter);
end;

end.
