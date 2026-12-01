{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: http_transport
notes:
  - the adapter uses only the public Http2.Server facade
  - detached workers retain the handler, dispatcher, and session lease
---
}
unit Opc.Transport.Http;
{$mode delphi}{$H+}{$interfaces com}{$modeswitch advancedrecords}
interface
uses Classes, SysUtils, SyncObjs, Http2.Server, Http2.Common.Body, Opc.Core.Interfaces,
  Opc.Core.Cancellation, Opc.Mcp.Dispatcher, Opc.Transport.Http.Sessions;
type
  IHttpRequestPolicy = interface
    ['{83D33073-53D4-456F-9DC3-16C982BE6392}']
    function Authorize(const Request: IServerRequest): IAuthorizationContext;
  end;
  THttpTransportOptions = record
    MaximumBodyBytes, MaximumInFlight, MaximumDetached, MaximumSseQueueBytes: SizeInt;
    MaximumSessions: SizeInt;
    RequestTimeoutMilliseconds, SessionIdleMilliseconds: QWord;
    SameOriginAllowed: Boolean;
    AllowedOrigins: array of UTF8String;
    class function Defaults: THttpTransportOptions; static;
    procedure Validate;
  end;
  IOpcHttpHandler = interface(IHttp2Handler)
    ['{9BE704D4-622D-441A-B7FC-04A80DB87967}']
    procedure Stop;
    function ActiveRequests: SizeInt;
  end;
{ The factory takes ownership of Dispatcher, including failure paths. }
function CreateHttpHandler(Dispatcher: TMcpDispatcher; const Policy: IHttpRequestPolicy;
  const Options: THttpTransportOptions): IOpcHttpHandler;
implementation
uses fpjson, URIParser, Opc.Core.Errors, Opc.Core.Json, Opc.Transport.Http.Protocol,
  Opc.Transport.Http.Cancellation, Opc.Transport.Http.Response;
type
  THttpHandler = class;
  TSseWorker = class(TThread)
    FOwner: IOpcHttpHandler;
    FHandler: THttpHandler;
    FStream: ISseStream;
    FChannel: IDuplexChannel;
    FSession: IHttpSessionLease;
    FAuth: IAuthorizationContext;
    FToken: IOpcCancellationToken;
    FBody: UTF8String;
    procedure Execute; override;
  end;
  THttpHandler = class(TInterfacedObject, IHttp2Handler, IOpcHttpHandler)
  private
    FDispatcher: TMcpDispatcher;
    FPolicy: IHttpRequestPolicy;
    FOptions: THttpTransportOptions;
    FSessions: THttpSessionRegistry;
    FLock: TCriticalSection;
    FActive, FDetached: SizeInt;
    FStop: IOpcCancellationSource;
    FStopToken: IOpcCancellationToken;
    procedure Admit;
    procedure Complete(Detached: Boolean);
    procedure CheckOrigin(const Request: IServerRequest);
    function ReadBody(const Request: IServerRequest; const Token: IOpcCancellationToken): UTF8String;
    procedure Send(const Response: IServerResponse; Status: Integer; const Body: UTF8String;
      const SessionID: UTF8String = '');
  public
    constructor Create(Dispatcher: TMcpDispatcher; const Policy: IHttpRequestPolicy;
      const Options: THttpTransportOptions);
    destructor Destroy; override;
    procedure Handle(const Request: IServerRequest; const AResponse: IServerResponse);
    procedure Stop;
    function ActiveRequests: SizeInt;
  end;
class function THttpTransportOptions.Defaults: THttpTransportOptions;
begin
  Result := Default(THttpTransportOptions);
  Result.MaximumBodyBytes := 1048576; Result.MaximumInFlight := 16;
  Result.MaximumDetached := 8; Result.MaximumSseQueueBytes := 8388640;
  Result.MaximumSessions := 128; Result.RequestTimeoutMilliseconds := 30000;
  Result.SessionIdleMilliseconds := 1800000;
end;
function OriginKey(const AOrigin: string; out AKey: string): Boolean;
var
  U: TURI;
  Sep, I, EndAt, CloseAt, ColonAt: SizeInt;
  Authority, PortText: string;
  Port: LongInt;
begin
  Result := False;
  AKey := '';
  if (AOrigin = '') or (Pos('@', AOrigin) > 0) or
     (Pos('?', AOrigin) > 0) or (Pos('#', AOrigin) > 0) then Exit;
  try U := ParseURI(AOrigin) except Exit end;
  if ((not SameText(U.Protocol, 'http')) and
      (not SameText(U.Protocol, 'https'))) or
     (U.Username <> '') or (U.Password <> '') or (U.Host = '') or
     not ((U.Path = '') or (U.Path = '/')) or (U.Document <> '') or
     (U.Params <> '') or (U.Bookmark <> '') then Exit;
  Sep := Pos('://', AOrigin);
  if Sep < 2 then Exit;
  Authority := Copy(AOrigin, Sep + 3, MaxInt);
  EndAt := Length(Authority) + 1;
  for I := 1 to Length(Authority) do
    if Authority[I] in ['/', '?', '#'] then begin EndAt := I; Break end;
  Authority := Copy(Authority, 1, EndAt - 1);
  PortText := '';
  if (Authority = '') or (Pos('@', Authority) > 0) then Exit;
  if Authority[1] = '[' then begin
    CloseAt := Pos(']', Authority);
    if CloseAt = 0 then Exit;
    if CloseAt < Length(Authority) then begin
      if Authority[CloseAt + 1] <> ':' then Exit;
      PortText := Copy(Authority, CloseAt + 2, MaxInt);
    end;
  end else begin
    ColonAt := LastDelimiter(':', Authority);
    if ColonAt > 0 then begin
      if Pos(':', Copy(Authority, 1, ColonAt - 1)) > 0 then Exit;
      PortText := Copy(Authority, ColonAt + 1, MaxInt);
    end;
  end;
  if PortText = '' then begin
    if Authority[Length(Authority)] = ':' then Exit;
    if SameText(U.Protocol, 'https') then Port := 443 else Port := 80;
  end else begin
    for I := 1 to Length(PortText) do
      if not (PortText[I] in ['0'..'9']) then Exit;
    if not TryStrToInt(PortText, Port) or (Port < 1) or (Port > 65535) then Exit;
  end;
  AKey := LowerCase(U.Protocol) + '://' + LowerCase(U.Host) + ':' + IntToStr(Port);
  Result := True;
end;

function SameHttpOrigin(const ALeft, ARight: string): Boolean;
var LeftKey, RightKey: string;
begin
  Result := OriginKey(ALeft, LeftKey) and OriginKey(ARight, RightKey) and
    (LeftKey = RightKey);
end;

procedure THttpTransportOptions.Validate;
begin
  if (MaximumBodyBytes<256) or (MaximumBodyBytes>1048576) or
    (MaximumInFlight<1) or (MaximumInFlight>1024) or
    (MaximumDetached<0) or (MaximumDetached>1024) or
    (MaximumSseQueueBytes<1) or (MaximumSseQueueBytes>134217728) or
    ((MaximumDetached>0) and (MaximumSseQueueBytes<8388640)) or
    (MaximumSessions<1) or (MaximumSessions>4096) or
    (RequestTimeoutMilliseconds<1) or (RequestTimeoutMilliseconds>3600000) or
    (SessionIdleMilliseconds<1) or (SessionIdleMilliseconds>86400000) then
    raise EArgumentException.Create('HTTP limits are outside the supported range');
end;
constructor THttpHandler.Create(Dispatcher: TMcpDispatcher; const Policy: IHttpRequestPolicy;
  const Options: THttpTransportOptions);
begin
  inherited Create; FDispatcher := Dispatcher; Options.Validate;
  if (Dispatcher=nil) or (Policy=nil) then raise EArgumentException.Create('HTTP dispatcher and identity policy are required');
  FOptions := Options; FPolicy := Policy; FLock := TCriticalSection.Create;
  FSessions := THttpSessionRegistry.Create(Options.MaximumSessions,Options.MaximumInFlight,Options.SessionIdleMilliseconds);
  CreateCancellationSource(FStop,FStopToken);
end;
destructor THttpHandler.Destroy;
begin
  Stop; FSessions.Free; FDispatcher.Free; FLock.Free; inherited Destroy;
end;
function CreateHttpHandler(Dispatcher: TMcpDispatcher; const Policy: IHttpRequestPolicy;
  const Options: THttpTransportOptions): IOpcHttpHandler;
begin Result := THttpHandler.Create(Dispatcher,Policy,Options); end;
procedure THttpHandler.Stop;
begin if FStop<>nil then FStop.Cancel; if FSessions<>nil then FSessions.Close; end;
function THttpHandler.ActiveRequests: SizeInt;
begin FLock.Acquire; try Result := FActive; finally FLock.Release; end; end;
procedure THttpHandler.Admit;
begin
  FLock.Acquire;
  try
    if FStopToken.IsCancelled then raise EHttpMcpError.Create(503,-32000,'Service is stopping');
    if FActive>=FOptions.MaximumInFlight then raise EHttpMcpError.Create(429,-32000,'Request limit reached');
    Inc(FActive);
  finally FLock.Release; end;
end;
procedure THttpHandler.Complete(Detached: Boolean);
begin FLock.Acquire; try Dec(FActive); if Detached then Dec(FDetached); finally FLock.Release; end; end;
procedure THttpHandler.CheckOrigin(const Request: IServerRequest);
var Origin: UTF8String; I: SizeInt;
begin
  if not HasHttpHeader(Request.Headers,'origin') then Exit;
  Origin := HttpHeader(Request.Headers,'origin');
  for I := 0 to High(FOptions.AllowedOrigins) do
    if SameHttpOrigin(string(Origin), string(FOptions.AllowedOrigins[I])) then Exit;
  if FOptions.SameOriginAllowed and SameHttpOrigin(string(Origin),
      Request.Scheme+'://'+Request.Authority) then Exit;
  raise EHttpMcpError.Create(403,-32001,'Origin is not allowed');
end;
function THttpHandler.ReadBody(const Request: IServerRequest; const Token: IOpcCancellationToken): UTF8String;
var Chunk: TChunkBuffer; N: SizeInt; More: Boolean; LengthText: UTF8String; Declared: Int64;
begin
  Result := ''; LengthText := HttpHeader(Request.Headers,'content-length');
  if LengthText<>'' then begin
    if not TryStrToInt64(LengthText,Declared) or (Declared<0) then
      raise EHttpMcpError.Create(400,-32600,'Invalid Content-Length');
    if Declared>FOptions.MaximumBodyBytes then raise EHttpMcpError.Create(413,-32600,'Request body exceeds the byte limit');
  end;
  Chunk := TChunkBuffer.Create;
  try
    repeat
      Token.ThrowIfCancelled; Chunk.Reset; More := Request.ReadChunk(Chunk);
      if Chunk.Size>FOptions.MaximumBodyBytes-Length(Result) then
        raise EHttpMcpError.Create(413,-32600,'Request body exceeds the byte limit');
      N := Length(Result); SetLength(Result,N+Chunk.Size);
      if Chunk.Size>0 then Move(Chunk.Memory^,Result[N+1],Chunk.Size);
      if not More then Break;
      if Chunk.Size=0 then Sleep(2);
    until False;
  finally
    Chunk.Free;
  end;
  if (LengthText<>'') and (Declared<>Length(Result)) then
    raise EHttpMcpError.Create(400,-32600,'Content-Length differs from the body size');
end;
procedure THttpHandler.Send(const Response: IServerResponse; Status: Integer; const Body: UTF8String;
  const SessionID: UTF8String);
var Headers: THeaderBlock;
begin
  SetLength(Headers,3);
  Headers[0].Name := 'content-type'; Headers[0].Value := 'application/json';
  Headers[1].Name := 'cache-control'; Headers[1].Value := 'no-store';
  Headers[2].Name := 'content-length'; Headers[2].Value := IntToStr(Length(Body));
  if Status=405 then begin
    SetLength(Headers,Length(Headers)+1); Headers[High(Headers)].Name := 'allow'; Headers[High(Headers)].Value := 'POST, DELETE';
  end;
  if Status=429 then begin
    SetLength(Headers,Length(Headers)+1); Headers[High(Headers)].Name := 'retry-after'; Headers[High(Headers)].Value := '1';
  end;
  if SessionID<>'' then begin
    SetLength(Headers,Length(Headers)+1); Headers[High(Headers)].Name := 'mcp-session-id';
    Headers[High(Headers)].Value := SessionID; Headers[High(Headers)].Sensitive := True;
  end;
  Response.SendHeaders(Status,Headers,Body='');
  if Body<>'' then begin Response.Write(Body[1],Length(Body)); Response.Finish; end;
end;
procedure TSseWorker.Execute;
var Reply: UTF8String; Event: TSseEvent; Sent: TSendResult; Delivered: Boolean;
begin
  Delivered := False;
  try
    try
      Reply := FHandler.FDispatcher.Dispatch(FBody,FSession.Session,FAuth,FToken);
      if Reply='' then Exit;
      Event := TSseEvent.Text(Reply); Event.Event := 'message';
      repeat
        if FToken.IsCancelled then Exit;
        Sent := FStream.Send(Event);
        if Sent=srQueued then begin Delivered := True; Break; end;
        if Sent=srClosed then Exit;
        Sleep(2);
      until False;
    except
      { A stream failure ends this request. It does not escape the worker. }
    end;
  finally
    try
      if Delivered then FStream.Close else FChannel.Close(ccAbort);
    finally FHandler.Complete(True); end;
  end;
end;
procedure THttpHandler.Handle(const Request: IServerRequest; const AResponse: IServerResponse);
var Body, Reply, SessionID, Version: UTF8String; Envelope: THttpMcpEnvelope;
  Token: IOpcCancellationToken; Auth: IAuthorizationContext; Lease: IHttpSessionLease;
  Deadline: QWord; Admitted, Detached, Reserved, NewSession: Boolean;
  Stream: ISseStream; Worker: TSseWorker; Status: Integer;
  Guard: THttpResponseGuard; Response: IServerResponse;
begin
  Guard := THttpResponseGuard.Create(AResponse); Response := Guard;
  Body := ''; Admitted := False; Detached := False; Reserved := False; NewSession := False;
  try
    try
      if Request.Path<>'/mcp' then raise EHttpMcpError.Create(404,-32600,'Endpoint not found');
      CheckOrigin(Request);
      Auth := FPolicy.Authorize(Request);
      if (Auth=nil) or (Auth.Identity='') then raise EHttpMcpError.Create(401,-32001,'Authentication is required');
      Request.Principal := Auth.Identity;
      Version := HttpHeader(Request.Headers,'mcp-protocol-version');
      if Request.Method='DELETE' then begin
        if Version<>'2025-11-25' then raise EHttpMcpError.Create(405,-32600,'Method is not supported');
        SessionID := HttpHeader(Request.Headers,'mcp-session-id');
        if SessionID='' then raise EHttpMcpError.Create(400,-32600,'Mcp-Session-Id is required');
        if not FSessions.Remove(SessionID,Auth.Identity) then raise EHttpMcpError.Create(404,-32600,'Session not found');
        Send(Response,200,''); Exit;
      end;
      if Request.Method<>'POST' then raise EHttpMcpError.Create(405,-32600,'Method is not supported');
      ValidateHttpMedia(Request.Headers);
      Admit; Admitted := True;
      Deadline := GetTickCount64+FOptions.RequestTimeoutMilliseconds;
      Token := THttpCancellation.Create(Request,nil,FStopToken,Deadline);
      Body := ReadBody(Request,Token);
      Envelope := ValidateHttpEnvelope(Request.Headers,Body);
      if Envelope.Revision='2026-07-28' then Lease := NewStatelessSession(FOptions.MaximumInFlight)
      else if Envelope.LegacyInitialize then begin
        Lease := FSessions.Add(Auth.Identity); NewSession := True;
      end else begin
        SessionID := HttpHeader(Request.Headers,'mcp-session-id');
        if SessionID='' then raise EHttpMcpError.Create(400,-32600,'Mcp-Session-Id is required');
        Lease := FSessions.Find(SessionID,Auth.Identity);
        if Lease=nil then raise EHttpMcpError.Create(404,-32600,'Session not found');
      end;
      if (Envelope.Method='tools/call') and (FOptions.MaximumDetached>0) and not Envelope.IsNotification then begin
        FLock.Acquire;
        try
          if FDetached>=FOptions.MaximumDetached then raise EHttpMcpError.Create(429,-32000,'Detached stream limit reached');
          Inc(FDetached); Reserved := True;
        finally FLock.Release; end;
        Stream := StartSse(Request,Response); Detached := True;
        Worker := TSseWorker.Create(True);
        try
          Worker.FreeOnTerminate := True; Worker.FOwner := Self as IOpcHttpHandler;
          Worker.FHandler := Self; Worker.FStream := Stream; Worker.FChannel := Guard.Channel; Worker.FSession := Lease;
          Worker.FAuth := Auth; Worker.FBody := Body;
          Worker.FToken := THttpCancellation.Create(nil,Stream,FStopToken,Deadline);
          Worker.Start;
        except Worker.Free; Stream.Close; raise; end;
        Admitted := False; Reserved := False;
        Exit;
      end;
      Reply := FDispatcher.Dispatch(Body,Lease.Session,Auth,Token);
      Status := ResponseHttpStatus(Envelope.Revision,Reply);
      SessionID := '';
      if NewSession then begin
        if Status=200 then SessionID := Lease.ID
        else FSessions.Remove(Lease.ID,Auth.Identity);
        NewSession := False;
      end;
      if not Request.IsCancelled then Send(Response,Status,Reply,SessionID);
    except
      on E: EHttpMcpError do if not Guard.Started and not Request.IsCancelled then
        Send(Response,E.Status,HttpRpcError(Body,E.RpcCode,E.Message,E.Data));
      on E: EOpcServiceError do if not Guard.Started and not Request.IsCancelled then begin
        case E.Code of
          secDeadlineExceeded: Status := 408;
          secCancelled, secOverloaded: Status := 503;
          secSemanticUnavailable: Status := 503;
          secAccessDenied: Status := 403;
        else Status := 500; end;
        Send(Response,Status,HttpRpcError(Body,-32000,E.Message));
      end;
      on E: Exception do if not Guard.Started and not Request.IsCancelled then
        Send(Response,500,HttpRpcError(Body,-32603,'Internal error'));
    end;
  finally
    try
      try
        if Detached and Admitted and (Guard.Channel<>nil) then Guard.Channel.Close(ccAbort);
      finally
        if NewSession then FSessions.Remove(Lease.ID,Auth.Identity);
      end;
    finally
      if Admitted then Complete(Reserved);
    end;
  end;
end;
end.
