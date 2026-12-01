{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: http_process_fixture
notes:
  - this loopback test executable injects typed fixture services
---
}
program opc_http_fixture;
{$mode delphi}{$H+}{$interfaces com}
uses cthreads, SysUtils, Http2.Server, Opc.Core.Types, Opc.Core.Interfaces,
  Opc.Mcp.Dispatcher, Opc.Transport.Http, Opc.Transport.Http.Server, Mcp.FakeServices;
type
  TFixtureIdentity = class(TInterfacedObject, IAuthorizationContext)
    function Identity: UTF8String;
    function CanReadIndex(const Name: UTF8String): Boolean;
    function DocumentScope(const Name: UTF8String): TDocumentScope;
  end;
  TFixturePolicy = class(TInterfacedObject, IHttpRequestPolicy)
    function Authorize(const Request: IServerRequest): IAuthorizationContext;
  end;
function TFixtureIdentity.Identity: UTF8String;
begin Result := 'fixture'; end;
function TFixtureIdentity.CanReadIndex(const Name: UTF8String): Boolean;
begin Result := True; end;
function TFixtureIdentity.DocumentScope(const Name: UTF8String): TDocumentScope;
begin Result := Default(TDocumentScope); end;
function TFixturePolicy.Authorize(const Request: IServerRequest): IAuthorizationContext;
begin Result := TFixtureIdentity.Create; end;
var Service: TMcpFixtureServices; Search: IRetrievalService; Documents: IDocumentService;
  Handler: IOpcHttpHandler; Policy: IHttpRequestPolicy; Server: IHttp2Server;
  Options: THttpTransportOptions; Listener: THttpListenerOptions; I: Integer;
  Line: string; Deadline: QWord;
begin
  try
    Service := TMcpFixtureServices.Create('test/fixtures/contracts/protocol/2025-11-25.json');
    Search := Service; Documents := Service; Policy := TFixturePolicy.Create;
    Options := THttpTransportOptions.Defaults; Listener := THttpListenerOptions.Defaults;
    Listener.Port := 0;
    for I := 1 to ParamCount do
      if ParamStr(I)='--json' then Options.MaximumDetached := 0
      else if ParamStr(I)='--wait' then Service.WaitForCancellation := True
      else if ParamStr(I)='--short' then Options.RequestTimeoutMilliseconds := 100
      else if ParamStr(I)='--large' then Service.LargeText := StringOfChar('x',2000000)
      else raise EArgumentException.Create('Unknown HTTP fixture option');
    Handler := CreateHttpHandler(TMcpDispatcher.Create(Search,Documents),Policy,Options);
    Server := HttpServerFactory(Handler,Options,Listener).Build;
    Server.Start;
    WriteLn('{"port":',Server.Port,'}'); Flush(Output);
    ReadLn(Line);
    Handler.Stop; Deadline := GetTickCount64+5000;
    while (Handler.ActiveRequests>0) and (GetTickCount64<Deadline) do Sleep(5);
    Server.Stop; Server := nil; Handler := nil;
  except on E: Exception do begin WriteLn(StdErr,E.ClassName,': ',E.Message); Halt(1); end; end;
end.
