{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: runtime_health
notes:
  - health endpoints use the same verified identity policy as MCP
---
}
unit Opc.Runtime.Health;
{$mode delphi}{$H+}{$interfaces com}
interface
uses Http2.Server, Opc.Runtime.Lifecycle, Opc.Transport.Http;
function CreateRuntimeHealthHandler(const Handler: IOpcHttpHandler;
  const Policy: IHttpRequestPolicy; const Lifecycle: IRuntimeLifecycle): IOpcHttpHandler;
implementation
uses SysUtils, Opc.Core.Interfaces, Opc.Core.Errors;
type
  THealthHandler = class(TInterfacedObject, IHttp2Handler, IOpcHttpHandler)
  private
    FHandler: IOpcHttpHandler;
    FPolicy: IHttpRequestPolicy;
    FLifecycle: IRuntimeLifecycle;
  public
    constructor Create(const Handler: IOpcHttpHandler;
      const Policy: IHttpRequestPolicy; const Lifecycle: IRuntimeLifecycle);
    procedure Handle(const Request: IServerRequest; const Response: IServerResponse);
    procedure Stop;
    function ActiveRequests: SizeInt;
  end;
constructor THealthHandler.Create(const Handler: IOpcHttpHandler;
  const Policy: IHttpRequestPolicy; const Lifecycle: IRuntimeLifecycle);
begin
  inherited Create;
  if (Handler=nil) or (Policy=nil) or (Lifecycle=nil) then
    raise EArgumentException.Create('Health handler dependencies are required');
  FHandler := Handler; FPolicy := Policy; FLifecycle := Lifecycle;
end;
procedure THealthHandler.Handle(const Request: IServerRequest; const Response: IServerResponse);
var Auth: IAuthorizationContext; Status: Integer; Body: UTF8String; Headers: THeaderBlock;
begin
  if (Request.Path<>'/live') and (Request.Path<>'/ready') then begin
    FHandler.Handle(Request,Response); Exit;
  end;
  Status := 200; Body := '{"status":"ok"}';
  try Auth := FPolicy.Authorize(Request);
  except
    on E: EOpcServiceError do begin
      if E.Code=secSemanticUnavailable then begin
        Status := 503; Body := '{"status":"unavailable"}';
      end else begin Status := 403; Body := '{"status":"denied"}'; end;
    end;
    on E: Exception do begin Status := 403; Body := '{"status":"denied"}'; end;
  end;
  if (Status=200) and (Auth=nil) then begin Status := 403; Body := '{"status":"denied"}'; end;
  if Status=200 then begin
    if Request.Method<>'GET' then begin Status := 405; Body := '{"status":"method_not_allowed"}'; end
    else if ((Request.Path='/live') and not FLifecycle.IsLive) or
      ((Request.Path='/ready') and not FLifecycle.IsReady) then begin
      Status := 503; Body := '{"status":"unavailable"}';
    end;
  end;
  SetLength(Headers,3);
  Headers[0].Name := 'content-type'; Headers[0].Value := 'application/json';
  Headers[1].Name := 'cache-control'; Headers[1].Value := 'no-store';
  Headers[2].Name := 'content-length'; Headers[2].Value := IntToStr(Length(Body));
  if Status=405 then begin SetLength(Headers,4); Headers[3].Name := 'allow'; Headers[3].Value := 'GET'; end;
  Response.SendHeaders(Status,Headers,False);
  Response.Write(Body[1],Length(Body)); Response.Finish;
end;
procedure THealthHandler.Stop;
begin FHandler.Stop; end;
function THealthHandler.ActiveRequests: SizeInt;
begin Result := FHandler.ActiveRequests; end;
function CreateRuntimeHealthHandler(const Handler: IOpcHttpHandler;
  const Policy: IHttpRequestPolicy; const Lifecycle: IRuntimeLifecycle): IOpcHttpHandler;
begin Result := THealthHandler.Create(Handler,Policy,Lifecycle); end;
end.
