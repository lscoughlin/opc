{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: http_server_factory
notes:
  - HTTP/1.1 and HTTP/2 use the same MCP handler and resource limits
---
}
unit Opc.Transport.Http.Server;
{$mode delphi}{$H+}{$modeswitch advancedrecords}
interface
uses Http2.Server, Opc.Transport.Http;
type
  THttpListenerOptions = record
    BindAddress: string;
    Port, HandlerThreads, MaximumHeaderBytes, ShutdownDrainMilliseconds: Integer;
    UseTls, RequireClientCertificate: Boolean;
    CertificateFile, KeyFile, ClientCaFile: string;
    class function Defaults: THttpListenerOptions; static;
  end;
function HttpServerFactory(const Handler: IOpcHttpHandler;
  const Transport: THttpTransportOptions; const Listener: THttpListenerOptions;
  const AccessLog: IAccessLogWriter = nil): THttp2ServerFactory;
implementation
uses SysUtils, Http2.Common.Tls.Types, Http2.Common.Tls.Policy,
  Http2.OpenSSL.Factory, Http2.OpenSSL.Identity;
class function THttpListenerOptions.Defaults: THttpListenerOptions;
begin
  Result := Default(THttpListenerOptions); Result.BindAddress := '127.0.0.1';
  Result.Port := 8080; Result.HandlerThreads := 8;
  Result.MaximumHeaderBytes := 16384; Result.ShutdownDrainMilliseconds := 5000;
end;
function ServerTlsPolicy(const Listener: THttpListenerOptions): TTlsServerPolicy;
begin
  if (Listener.CertificateFile='') or (Listener.KeyFile='') or
    (Listener.RequireClientCertificate and (Listener.ClientCaFile='')) then
    raise EArgumentException.Create('Invalid HTTP TLS settings');
  Result := TTlsServerPolicy.SecureDefault.WithServerIdentity(
    TOpenSSLIdentity.FromPemFiles(Listener.CertificateFile, Listener.KeyFile));
  if Listener.RequireClientCertificate then
    Result := Result.WithTrustAnchors([Listener.ClientCaFile])
      .WithClientAuth(tlsAuthRequire);
end;
function HttpServerFactory(const Handler: IOpcHttpHandler;
  const Transport: THttpTransportOptions; const Listener: THttpListenerOptions;
  const AccessLog: IAccessLogWriter): THttp2ServerFactory;
var Limits: THttp11Limits; Queue: TQueueOptions;
begin
  Transport.Validate;
  if (Handler=nil) or (Listener.BindAddress='') or (Listener.Port<0) or (Listener.Port>65535) or
    (Listener.HandlerThreads<1) or (Listener.HandlerThreads>256) or
    (Listener.MaximumHeaderBytes<1024) or (Listener.MaximumHeaderBytes>65536) or
    (Listener.ShutdownDrainMilliseconds<1) or (Listener.ShutdownDrainMilliseconds>60000) then
    raise EArgumentException.Create('Invalid HTTP listener settings');
  Limits := THttp11Limits.Create.WithMaxHeaderOctets(Listener.MaximumHeaderBytes)
    .WithMaxBodySize(Transport.MaximumBodyBytes)
    .WithBodyDeadlineMs(Transport.RequestTimeoutMilliseconds)
    .WithBodyTotalMs(Transport.RequestTimeoutMilliseconds);
  Queue := TQueueOptions.Create.WithDepth(Transport.MaximumInFlight)
    .WithMaxWaitMs(Transport.RequestTimeoutMilliseconds).WithRefusalMode(rmHttp503);
  Result := THttp2ServerFactory.Create.WithHost(Listener.BindAddress).WithPort(Listener.Port)
    .WithHttp11Fallback(True).WithHttp11Limits(Limits)
    .WithHandlerThreads(Listener.HandlerThreads).WithIOThreads(2).WithStreamPoolSize(2)
    .WithMaxConcurrentStreams(Transport.MaximumInFlight)
    .WithMaxHeaderListSize(Listener.MaximumHeaderBytes)
    .WithMaxDetachedStreams(Transport.MaximumDetached)
    .WithChannelQueueLimit(Transport.MaximumSseQueueBytes)
    .WithChannelLowWater(Transport.MaximumSseQueueBytes div 2)
    .WithMaxOutputQueueBytes(Transport.MaximumSseQueueBytes)
    .WithSseKeepAlive(15000).WithSseStallTimeout(Transport.RequestTimeoutMilliseconds)
    .WithQueue(Queue).WithIdleTimeout(Transport.RequestTimeoutMilliseconds)
    .WithHeaderTimeout(10000).WithGracefulStopTimeout(Listener.ShutdownDrainMilliseconds)
    .WithAccessLogWriter(AccessLog).WithHandler(Handler);
  if Listener.UseTls then
    Result := Result.WithTlsContext(TOpenSSLTlsContextFactory.Create
        .WithServerPolicy(ServerTlsPolicy(Listener))
        .WithHandshakeTimeoutMs(10000).Build)
      .WithClientCertPrincipal(ccpNone).WithClearTextAllowed(False)
  else Result := Result.WithClearTextAllowed(True);
end;
end.
