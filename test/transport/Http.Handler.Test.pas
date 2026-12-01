{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: http_handler_tests
notes:
  - this checks HTTP sessions, identity, limits, and detached responses
---
}
unit Http.Handler.Test;
{$mode delphi}{$H+}{$interfaces com}
interface
uses fpcunit, testregistry;
type
  THttpHandlerTests = class(TTestCase)
  published
    procedure LegacySessionLifecycleAndToolCall;
    procedure SessionDeleteAndOriginPolicy;
    procedure ModernJsonToolCall;
    procedure InvalidModernIdDoesNotDetach;
    procedure InFlightLimitRejectsSecondRequest;
    procedure DetachedLimitRejectsSecondStream;
    procedure ModernSseRetriesFullQueue;
    procedure ClosedSseDoesNotRetry;
    procedure FullSseAbortsAtDeadline;
    procedure BodyLimitAndShutdown;
    procedure HttpFactoryMapsLimitsAndDefaults;
    procedure HttpFactorySetsTlsAndMtls;
    procedure RuntimeSameOriginPolicyMatchesRequestOrigin;
  end;
implementation
uses Classes, SysUtils, fpjson, Tls.TestFiles, Http2.Common.Tls.Types, Http2.Server, Http2.Server.Duplex,
  Opc.Core.Interfaces, Opc.Core.Json, Opc.Mcp.Dispatcher, Opc.Transport.Http,
  Http.Mock, Mcp.FakeServices, Opc.Transport.Http.Server;
const FixturePath='test/fixtures/contracts/protocol/2025-11-25.json';
var HeldResponse: IServerResponse;
function Header(const N,V: string): THttpHeaderField;
begin Result.Name:=N; Result.Value:=V; Result.Sensitive:=False; end;
function LegacyHeaders(const Session: string = ''): THeaderBlock;
begin
  SetLength(Result,3); Result[0]:=Header('mcp-protocol-version','2025-11-25');
  Result[1]:=Header('accept','application/json, text/event-stream');
  Result[2]:=Header('content-type','application/json');
  if Session<>'' then begin SetLength(Result,4); Result[3]:=Header('mcp-session-id',Session); end;
end;
function ModernHeaders: THeaderBlock;
begin
  SetLength(Result,5); Result[0]:=Header('mcp-protocol-version','2026-07-28');
  Result[1]:=Header('mcp-method','tools/call'); Result[2]:=Header('accept','application/json, text/event-stream');
  Result[3]:=Header('content-type','application/json'); Result[4]:=Header('mcp-name','search');
end;
function InitializeBody: UTF8String;
begin Result:='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}'; end;
function CallBody(Modern: Boolean): UTF8String;
begin
  if Modern then Result:='{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"search","arguments":{"index":"manual","query":"x"},"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}'
  else Result:='{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"search","arguments":{"index":"manual","query":"x"}}}';
end;
function MakeHandler(Service: TMcpFixtureServices; const Identity: UTF8String;
  var Search: IRetrievalService; var Docs: IDocumentService;
  const Options: THttpTransportOptions): IOpcHttpHandler;
var Dispatcher: TMcpDispatcher; Policy: IHttpRequestPolicy;
begin
  Search:=Service; Docs:=Service; Dispatcher:=TMcpDispatcher.Create(Search,Docs);
  Policy:=TMockPolicy.Create(Identity); Result:=CreateHttpHandler(Dispatcher,Policy,Options);
end;
procedure DoRequest(const Handler: IOpcHttpHandler; const Method: string;
  const Headers: THeaderBlock; const Body: UTF8String; Response: TMockResponse;
  const ReadDelayMilliseconds: Cardinal = 0);
var ReqObj: TMockRequest; Req: IServerRequest; Resp: IServerResponse;
begin
  ReqObj:=TMockRequest.Create(Method,'/mcp',Headers,Body,ReadDelayMilliseconds); Req:=ReqObj;
  HeldResponse:=Response; Resp:=HeldResponse;
  Handler.Handle(Req,Resp); Resp:=nil; Req:=nil;
end;
function HeaderValue(const Headers: THeaderBlock; const Name: string): string;
var I: SizeInt;
begin Result:=''; for I:=0 to High(Headers) do if SameText(Headers[I].Name,Name) then Exit(Headers[I].Value); end;
function BytesText(const Bytes: TBytes): UTF8String;
begin SetLength(Result,Length(Bytes)); if Length(Bytes)>0 then Move(Bytes[0],Result[1],Length(Bytes)); end;
procedure THttpHandlerTests.LegacySessionLifecycleAndToolCall;
var S: TMcpFixtureServices; Search: IRetrievalService; Docs: IDocumentService;
  H: IOpcHttpHandler; O: THttpTransportOptions; C: TMockChannel; R: TMockResponse;
  SessionID: string; J: TJSONData;
begin
  S:=TMcpFixtureServices.Create(FixturePath); O:=THttpTransportOptions.Defaults; O.MaximumDetached:=0;
  H:=MakeHandler(S,'alice',Search,Docs,O); C:=TMockChannel.Create; R:=TMockResponse.Create(C);
  DoRequest(H,'POST',LegacyHeaders,InitializeBody,R);
  AssertEquals(R.Body,200,R.Status); SessionID:=HeaderValue(R.HeadersValue,'mcp-session-id'); AssertEquals(R.Body,64,Length(SessionID));
  R:=TMockResponse.Create(C); DoRequest(H,'POST',LegacyHeaders(SessionID),
    '{"jsonrpc":"2.0","method":"notifications/initialized"}',R);
  AssertEquals('notification has no response body',0,Length(R.Body));
  R:=TMockResponse.Create(C); DoRequest(H,'POST',LegacyHeaders(SessionID),CallBody(False),R);
  AssertEquals(200,R.Status); AssertTrue(R.Body,R.Body<>''); J:=ParseOpcJson(R.Body).CloneData;
  try AssertNotNull(J.FindPath('result.structuredContent')); finally J.Free; end;
  H.Stop; H:=nil; Search:=nil; Docs:=nil;
end;
procedure THttpHandlerTests.SessionDeleteAndOriginPolicy;
var S: TMcpFixtureServices; Search: IRetrievalService; Docs: IDocumentService;
  H: IOpcHttpHandler; O: THttpTransportOptions; C: TMockChannel; R: TMockResponse;
  SessionID: string; Headers: THeaderBlock;
begin
  S:=TMcpFixtureServices.Create(FixturePath); O:=THttpTransportOptions.Defaults; O.MaximumDetached:=0;
  O.AllowedOrigins:=['https://allowed.example']; H:=MakeHandler(S,'alice',Search,Docs,O); C:=TMockChannel.Create;
  Headers:=LegacyHeaders; SetLength(Headers,4); Headers[3]:=Header('origin','https://bad.example');
  R:=TMockResponse.Create(C); DoRequest(H,'POST',Headers,InitializeBody,R); AssertEquals('origin denied',403,R.Status);
  R:=TMockResponse.Create(C); DoRequest(H,'POST',LegacyHeaders,InitializeBody,R);
  SessionID:=HeaderValue(R.HeadersValue,'mcp-session-id'); AssertEquals(R.Body,64,Length(SessionID));
  Headers:=LegacyHeaders(SessionID); R:=TMockResponse.Create(C); DoRequest(H,'DELETE',Headers,'',R);
  AssertEquals('session deleted',200,R.Status);
  R:=TMockResponse.Create(C); DoRequest(H,'POST',LegacyHeaders(SessionID),CallBody(False),R);
  AssertEquals('deleted session is absent',404,R.Status);
  H.Stop; H:=nil; Search:=nil; Docs:=nil;
end;
procedure THttpHandlerTests.ModernJsonToolCall;
var S: TMcpFixtureServices; Search: IRetrievalService; Docs: IDocumentService;
  H: IOpcHttpHandler; O: THttpTransportOptions; C: TMockChannel; R: TMockResponse;
  J: TJSONData;
begin
  S:=TMcpFixtureServices.Create(FixturePath); O:=THttpTransportOptions.Defaults;
  O.MaximumDetached:=0; H:=MakeHandler(S,'alice',Search,Docs,O); C:=TMockChannel.Create;
  R:=TMockResponse.Create(C); DoRequest(H,'POST',ModernHeaders,CallBody(True),R);
  AssertEquals('modern JSON response status',200,R.Status);
  AssertEquals('stateless response has no session ID','',HeaderValue(R.HeadersValue,'mcp-session-id'));
  J:=ParseOpcJson(R.Body).CloneData;
  try
    AssertNotNull('modern JSON returns structured content',J.FindPath('result.structuredContent'));
    AssertEquals('modern JSON keeps the request ID','9',J.FindPath('id').AsString);
  finally J.Free; end;
  H.Stop; H:=nil; Search:=nil; Docs:=nil;
end;
procedure THttpHandlerTests.InFlightLimitRejectsSecondRequest;
var S: TMcpFixtureServices; Search: IRetrievalService; Docs: IDocumentService;
  H: IOpcHttpHandler; O: THttpTransportOptions; C1,C2: TMockChannel;
  R1,R2: TMockResponse; Keep1,Keep2: IServerResponse; I: Integer;
begin
  S:=TMcpFixtureServices.Create(FixturePath); S.WaitForCancellation:=True;
  O:=THttpTransportOptions.Defaults; O.MaximumInFlight:=1;
  H:=MakeHandler(S,'alice',Search,Docs,O); C1:=TMockChannel.Create; R1:=TMockResponse.Create(C1); Keep1:=R1;
  DoRequest(H,'POST',ModernHeaders,CallBody(True),R1);
  for I:=0 to 500 do begin if S.CallCount>0 then Break; Sleep(2); end;
  AssertTrue('first detached request reached the service',S.CallCount>0);
  C2:=TMockChannel.Create; R2:=TMockResponse.Create(C2); Keep2:=R2;
  DoRequest(H,'POST',ModernHeaders,CallBody(True),R2);
  AssertEquals('request over the in-flight limit is rejected',429,R2.Status);
  H.Stop;
  for I:=0 to 500 do begin if H.ActiveRequests=0 then Break; Sleep(2); end;
  AssertEquals('shutdown releases the admitted request',0,H.ActiveRequests);
  AssertEquals('shutdown closes the detached stream',1,C1.CloseCount);
  H:=nil; Search:=nil; Docs:=nil;
end;
procedure THttpHandlerTests.DetachedLimitRejectsSecondStream;
var S: TMcpFixtureServices; Search: IRetrievalService; Docs: IDocumentService;
  H: IOpcHttpHandler; O: THttpTransportOptions; C1,C2: TMockChannel;
  R1,R2: TMockResponse; Keep1,Keep2: IServerResponse; I: Integer;
begin
  S:=TMcpFixtureServices.Create(FixturePath); S.WaitForCancellation:=True;
  O:=THttpTransportOptions.Defaults; O.MaximumInFlight:=2; O.MaximumDetached:=1;
  H:=MakeHandler(S,'alice',Search,Docs,O); C1:=TMockChannel.Create; R1:=TMockResponse.Create(C1); Keep1:=R1;
  DoRequest(H,'POST',ModernHeaders,CallBody(True),R1);
  for I:=0 to 500 do begin if S.CallCount>0 then Break; Sleep(2); end;
  AssertTrue('first detached request reached the service',S.CallCount>0);
  C2:=TMockChannel.Create; R2:=TMockResponse.Create(C2); Keep2:=R2;
  DoRequest(H,'POST',ModernHeaders,CallBody(True),R2);
  AssertEquals('detached stream limit returns rate limit',429,R2.Status);
  AssertEquals('rejected stream sends no event',0,C2.SendCount);
  H.Stop;
  for I:=0 to 500 do begin if H.ActiveRequests=0 then Break; Sleep(2); end;
  AssertEquals('shutdown releases the detached request',0,H.ActiveRequests);
  AssertEquals('shutdown closes the accepted stream',1,C1.CloseCount);
  H:=nil; Search:=nil; Docs:=nil;
end;
procedure THttpHandlerTests.InvalidModernIdDoesNotDetach;
var S: TMcpFixtureServices; Search: IRetrievalService; Docs: IDocumentService;
  H: IOpcHttpHandler; O: THttpTransportOptions; C: TMockChannel; R: TMockResponse;
  Body: UTF8String;
begin
  S:=TMcpFixtureServices.Create(FixturePath); O:=THttpTransportOptions.Defaults;
  H:=MakeHandler(S,'alice',Search,Docs,O); C:=TMockChannel.Create; R:=TMockResponse.Create(C);
  Body:=StringReplace(CallBody(True),'"id":9','"id":[]',[]);
  DoRequest(H,'POST',ModernHeaders,Body,R);
  AssertEquals('invalid JSON-RPC ID is rejected before stream detach',400,R.Status);
  AssertEquals('invalid ID does not send an event',0,C.SendCount);
  H.Stop; H:=nil; Search:=nil; Docs:=nil;
end;
procedure THttpHandlerTests.ModernSseRetriesFullQueue;
var S: TMcpFixtureServices; Search: IRetrievalService; Docs: IDocumentService;
  H: IOpcHttpHandler; O: THttpTransportOptions; C: TMockChannel; R: TMockResponse; I: Integer;
begin
  S:=TMcpFixtureServices.Create(FixturePath); O:=THttpTransportOptions.Defaults;
  H:=MakeHandler(S,'alice',Search,Docs,O); C:=TMockChannel.Create;
  SetLength(C.SendResults,2); C.SendResults[0]:=srFull; C.SendResults[1]:=srQueued;
  R:=TMockResponse.Create(C); DoRequest(H,'POST',ModernHeaders,CallBody(True),R);
  for I:=0 to 500 do begin if C.CloseCount>0 then Break; Sleep(2); end;
  AssertEquals('full stream queue is retried',2,C.SendCount);
  AssertTrue(string(BytesText(C.LastEventBytes)),Pos('"structuredContent"',string(BytesText(C.LastEventBytes)))>0);
  AssertEquals('event stream status',200,C.ResponseStatus);
  AssertEquals('event stream media type','text/event-stream',HeaderValue(C.ResponseHeaders,'content-type'));
  H.Stop; H:=nil; Search:=nil; Docs:=nil;
end;
procedure THttpHandlerTests.ClosedSseDoesNotRetry;
var S: TMcpFixtureServices; Search: IRetrievalService; Docs: IDocumentService;
  H: IOpcHttpHandler; O: THttpTransportOptions; C: TMockChannel; R: TMockResponse; I: Integer;
begin
  S:=TMcpFixtureServices.Create(FixturePath); O:=THttpTransportOptions.Defaults;
  H:=MakeHandler(S,'alice',Search,Docs,O); C:=TMockChannel.Create; SetLength(C.SendResults,1); C.SendResults[0]:=srClosed;
  R:=TMockResponse.Create(C); DoRequest(H,'POST',ModernHeaders,CallBody(True),R);
  for I:=0 to 500 do begin if C.CloseCount>0 then Break; Sleep(2); end;
  AssertEquals('closed stream is not retried',1,C.SendCount);
  AssertEquals('closed stream receives no partial JSON',0,Length(C.LastEventBytes));
  H.Stop; H:=nil; Search:=nil; Docs:=nil;
end;
procedure THttpHandlerTests.FullSseAbortsAtDeadline;
var S: TMcpFixtureServices; Search: IRetrievalService; Docs: IDocumentService;
  H: IOpcHttpHandler; O: THttpTransportOptions; C: TMockChannel; R: TMockResponse; I: Integer;
begin
  S:=TMcpFixtureServices.Create(FixturePath); O:=THttpTransportOptions.Defaults;
  O.RequestTimeoutMilliseconds:=100; H:=MakeHandler(S,'alice',Search,Docs,O);
  C:=TMockChannel.Create; C.AlwaysFull:=True; R:=TMockResponse.Create(C);
  DoRequest(H,'POST',ModernHeaders,CallBody(True),R);
  for I:=0 to 500 do begin if C.CloseCount>0 then Break; Sleep(2); end;
  AssertTrue('full queue is retried until the deadline',C.SendCount>1);
  AssertEquals('deadline aborts the detached stream',1,C.CloseCount);
  AssertEquals('deadline uses abort close mode',Ord(ccAbort),Ord(C.LastCloseMode));
  AssertEquals('deadline releases the request lease',0,H.ActiveRequests);
  H:=nil; Search:=nil; Docs:=nil;
end;
procedure THttpHandlerTests.BodyLimitAndShutdown;
var S: TMcpFixtureServices; Search: IRetrievalService; Docs: IDocumentService;
  H: IOpcHttpHandler; O: THttpTransportOptions; C: TMockChannel; R: TMockResponse;
  Headers: THeaderBlock; I: Integer;
begin
  S:=TMcpFixtureServices.Create(FixturePath); O:=THttpTransportOptions.Defaults;
  O.MaximumDetached:=0; O.MaximumBodyBytes:=256; H:=MakeHandler(S,'alice',Search,Docs,O); C:=TMockChannel.Create;
  Headers:=LegacyHeaders; SetLength(Headers,4); Headers[3]:=Header('content-length','257');
  R:=TMockResponse.Create(C); DoRequest(H,'POST',Headers,StringOfChar('x',257),R);
  AssertEquals('declared body limit is enforced',413,R.Status);
  Headers:=LegacyHeaders; SetLength(Headers,4); Headers[3]:=Header('content-length','256');
  R:=TMockResponse.Create(C); DoRequest(H,'POST',Headers,StringOfChar('x',257),R);
  AssertEquals('streamed body limit is enforced',413,R.Status); H.Stop; H:=nil; Search:=nil; Docs:=nil;
  S:=TMcpFixtureServices.Create(FixturePath); O:=THttpTransportOptions.Defaults; O.RequestTimeoutMilliseconds:=10;
  O.MaximumDetached:=0; H:=MakeHandler(S,'alice',Search,Docs,O); C:=TMockChannel.Create; R:=TMockResponse.Create(C);
  DoRequest(H,'POST',LegacyHeaders,InitializeBody,R,25);
  AssertEquals('body read deadline returns request timeout',408,R.Status); H.Stop; H:=nil; Search:=nil; Docs:=nil;
  S:=TMcpFixtureServices.Create(FixturePath); S.IgnoreCancellationMilliseconds:=150; O:=THttpTransportOptions.Defaults;
  H:=MakeHandler(S,'alice',Search,Docs,O); C:=TMockChannel.Create; R:=TMockResponse.Create(C);
  DoRequest(H,'POST',ModernHeaders,CallBody(True),R); H.Stop;
  for I:=0 to 500 do begin if H.ActiveRequests=0 then Break; Sleep(2); end;
  AssertEquals('worker releases request lease at shutdown',0,H.ActiveRequests);
  AssertEquals('worker closes its stream',1,C.CloseCount); H:=nil; Search:=nil; Docs:=nil;
end;
procedure THttpHandlerTests.HttpFactoryMapsLimitsAndDefaults;
var S: TMcpFixtureServices; Search: IRetrievalService; Docs: IDocumentService;
  H: IOpcHttpHandler; Transport: THttpTransportOptions; Listener: THttpListenerOptions;
  Factory: THttp2ServerFactory; Server: IHttp2Server;
begin
  S:=TMcpFixtureServices.Create(FixturePath); Search:=S; Docs:=S;
  Transport:=THttpTransportOptions.Defaults; Transport.MaximumDetached:=0;
  Transport.MaximumBodyBytes:=65536; Transport.MaximumInFlight:=7;
  Transport.MaximumSseQueueBytes:=8388640; Transport.RequestTimeoutMilliseconds:=1234;
  Listener:=THttpListenerOptions.Defaults; Listener.MaximumHeaderBytes:=12000;
  H:=CreateHttpHandler(TMcpDispatcher.Create(Search,Docs),TMockPolicy.Create('alice'),Transport);
  Factory:=HttpServerFactory(H,Transport,Listener);
  AssertEquals('valid cleartext factory has no problems','',Factory.ProblemText);
  AssertTrue('factory enables HTTP/1.1 fallback',Factory.Http11Fallback);
  AssertTrue('default listener permits cleartext',Factory.ClearTextAllowed);
  AssertEquals('factory keeps detached streams disabled',0,Factory.MaxDetachedStreams);
  AssertEquals('factory maps request queue depth',7,Factory.Queue.Depth);
  AssertEquals('factory maps queue wait deadline',1234,Factory.Queue.MaxWaitMs);
  AssertEquals('factory maps maximum HTTP/2 streams',7,Factory.MaxConcurrentStreams);
  AssertEquals('factory maps channel queue bytes',8388640,Factory.ChannelQueueLimit);
  AssertEquals('factory maps output queue bytes',8388640,Factory.MaxOutputQueueBytes);
  AssertEquals('factory maps channel low water',4194320,Factory.ChannelLowWater);
  AssertEquals('factory maps HTTP/2 header limit',12000,Factory.MaxHeaderListSize);
  AssertEquals('factory maps HTTP/1 header limit',12000,Factory.Http11.MaxHeaderOctets);
  AssertEquals('factory maps HTTP/1 body limit',65536,Factory.Http11.MaxBodySize);
  AssertEquals('factory maps body idle deadline',1234,Factory.Http11.BodyDeadlineMs);
  AssertEquals('factory maps body total deadline',1234,Factory.Http11.BodyTotalMs);
  Server:=Factory.Build;
  AssertNotNull('factory builds without starting a listener',Server);
  Server:=nil; H.Stop; H:=nil; Search:=nil; Docs:=nil;
end;
procedure THttpHandlerTests.HttpFactorySetsTlsAndMtls;
var S: TMcpFixtureServices; Search: IRetrievalService; Docs: IDocumentService;
  H: IOpcHttpHandler; Transport: THttpTransportOptions; Listener: THttpListenerOptions;
  Factory: THttp2ServerFactory; Server: IHttp2Server; Base: string;
begin
  S:=TMcpFixtureServices.Create(FixturePath); Search:=S; Docs:=S;
  Transport:=THttpTransportOptions.Defaults; Transport.MaximumDetached:=0;
  Listener:=THttpListenerOptions.Defaults; Listener.UseTls:=True;
  Base:=GetTempFileName('', 'opc-tls');
  Listener.CertificateFile:=Base+'.crt'; Listener.KeyFile:=Base+'.key';
  Listener.ClientCaFile:=Listener.CertificateFile; Listener.RequireClientCertificate:=True;
  WriteTestIdentity(Listener.CertificateFile, Listener.KeyFile);
  H:=CreateHttpHandler(TMcpDispatcher.Create(Search,Docs),TMockPolicy.Create('alice'),Transport);
  Factory:=HttpServerFactory(H,Transport,Listener);
  AssertEquals('valid TLS factory has no problems','',Factory.ProblemText);
  AssertFalse('TLS listener rejects cleartext',Factory.ClearTextAllowed);
  AssertTrue('factory has a TLS context',Factory.TlsContext<>nil);
  AssertTrue('factory maps required client certificates',Factory.TlsContext.Info.RequiresClientCertificate);
  AssertEquals('factory disables subject-string principal',Ord(ccpNone),Ord(Factory.ClientCertPrincipal));
  Server:=Factory.Build;
  AssertNotNull('TLS factory builds without starting a listener',Server);
  DeleteFile(Listener.CertificateFile); DeleteFile(Listener.KeyFile);
  Server:=nil; H.Stop; H:=nil; Search:=nil; Docs:=nil;
end;

procedure THttpHandlerTests.RuntimeSameOriginPolicyMatchesRequestOrigin;
var
  S: TMcpFixtureServices;
  Search: IRetrievalService;
  Docs: IDocumentService;
  H: IOpcHttpHandler;
  O: THttpTransportOptions;
  C: TMockChannel;
  R: TMockResponse;
  Headers: THeaderBlock;
begin
  S := TMcpFixtureServices.Create(FixturePath);
  O := THttpTransportOptions.Defaults;
  O.MaximumDetached := 0;
  O.SameOriginAllowed := True;
  H := MakeHandler(S, 'alice', Search, Docs, O);
  C := TMockChannel.Create;
  Headers := LegacyHeaders;
  SetLength(Headers, Length(Headers) + 1);
  Headers[High(Headers)] := Header('origin', 'HTTPS://TEST:443');
  R := TMockResponse.Create(C);
  DoRequest(H, 'POST', Headers, InitializeBody, R);
  AssertEquals('same-origin request is allowed', 200, R.Status);
  Headers[High(Headers)] := Header('origin', 'https://other.example');
  R := TMockResponse.Create(C);
  DoRequest(H, 'POST', Headers, InitializeBody, R);
  AssertEquals('cross-origin request remains denied', 403, R.Status);
  H.Stop;
  H := nil;
  Search := nil;
  Docs := nil;
end;
initialization RegisterTest(THttpHandlerTests);
end.
