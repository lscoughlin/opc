{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: http_protocol_tests
notes:
  - this checks HTTP metadata and JSON envelope validation
---
}
unit Http.Protocol.Test;
{$mode delphi}{$H+}
interface
uses fpcunit, testregistry;
type
  THttpProtocolTests = class(TTestCase)
  published
    procedure TestLegacyRevisionInitializeAndRequiredHeader;
    procedure TestCurrentRevisionMethodVersionAndName;
    procedure TestHeaderErrorsAndMediaTypes;
    procedure TestUtf8McpNameEncoding;
    procedure TestMalformedJsonAndBatch;
    procedure TestResponseStatusMapping;
  end;
implementation
uses SysUtils, Http2.Server, Opc.Transport.Http.Protocol;

function H(const AName, AValue: string): THttpHeaderField;
begin Result.Name := AName; Result.Value := AValue; Result.Sensitive := False; end;

function CurrentBody(const AMethod, AParams: string): UTF8String;
begin
  Result := '{"jsonrpc":"2.0","id":1,"method":"'+AMethod+'","params":'+AParams+'}';
end;

procedure AssertHttpError(ATest: TTestCase; const Headers: THeaderBlock;
  const Body: UTF8String; ExpectedStatus: Integer);
var Raised: Boolean;
begin
  Raised := False;
  try ValidateHttpEnvelope(Headers, Body);
  except
    on E: EHttpMcpError do begin Raised := True; ATest.AssertEquals('HTTP status',ExpectedStatus,E.Status); end;
  end;
  ATest.AssertTrue('request raises the expected HTTP protocol error',Raised);
end;

procedure THttpProtocolTests.TestLegacyRevisionInitializeAndRequiredHeader;
var Headers: THeaderBlock; E: THttpMcpEnvelope;
begin
  Headers := nil;
  E := ValidateHttpEnvelope(Headers,
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}');
  AssertEquals('missing initialize header selects legacy revision','2025-11-25',string(E.Revision));
  AssertTrue('legacy initialize is marked',E.LegacyInitialize);
  AssertFalse('initialize request is not a notification',E.IsNotification);
  AssertHttpError(Self,Headers,'{"jsonrpc":"2.0","id":1,"method":"tools/list"}',400);
  SetLength(Headers,1); Headers[0] := H('mcp-protocol-version','2025-11-25');
  E := ValidateHttpEnvelope(Headers,'{"jsonrpc":"2.0","id":2,"method":"tools/list"}');
  AssertEquals('explicit legacy revision','2025-11-25',string(E.Revision));
end;

procedure THttpProtocolTests.TestCurrentRevisionMethodVersionAndName;
var Headers: THeaderBlock; E: THttpMcpEnvelope; Body: UTF8String;
begin
  Body := CurrentBody('tools/call',
    '{"name":"search","_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28"}}');
  SetLength(Headers,3);
  Headers[0] := H('mcp-protocol-version','2026-07-28');
  Headers[1] := H('mcp-method','tools/call');
  Headers[2] := H('mcp-name','search');
  E := ValidateHttpEnvelope(Headers,Body);
  AssertEquals('current revision','2026-07-28',string(E.Revision));
  AssertEquals('method copied from body','tools/call',string(E.Method));
  AssertEquals('request id retained','1',string(E.IDToken));
  Headers[1].Value := 'tools/list';
  AssertHttpError(Self,Headers,Body,400);
  Headers[1].Value := 'tools/call'; Headers[2].Value := 'other';
  AssertHttpError(Self,Headers,Body,400);
  Headers[2].Value := 'search';
  Headers[0].Value := '2025-11-25';
  AssertHttpError(Self,Headers,Body,400);
  Headers[0].Value := '2026-07-28';
  AssertHttpError(Self,Headers,
    '{"jsonrpc":"2.0","method":"tools/call","params":{"name":"search",'+
    '"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28"}}}',400);
end;

procedure THttpProtocolTests.TestHeaderErrorsAndMediaTypes;
var Headers: THeaderBlock;
begin
  SetLength(Headers,2);
  Headers[0] := H('mcp-protocol-version','2026-07-28');
  Headers[1] := H('MCP-PROTOCOL-VERSION','2026-07-28');
  AssertHttpError(Self,Headers,'{"jsonrpc":"2.0","id":1,"method":"tools/list"}',400);
  SetLength(Headers,1); Headers[0] := H('accept','application/json, text/event-stream');
  try ValidateHttpMedia(Headers); Fail('missing content type is rejected');
  except on E: EHttpMcpError do AssertEquals(415,E.Status); end;
  SetLength(Headers,2);
  Headers[0] := H('accept','application/json, text/event-stream');
  Headers[1] := H('content-type','text/plain');
  try ValidateHttpMedia(Headers); Fail('invalid media type is rejected');
  except on E: EHttpMcpError do AssertEquals(415,E.Status); end;
  Headers[0].Value := 'application/json'; Headers[1].Value := 'application/json';
  try ValidateHttpMedia(Headers); Fail('Accept must permit both response types');
  except on E: EHttpMcpError do AssertEquals(406,E.Status); end;
  Headers[0].Value := 'application/json, text/event-stream';
  Headers[1].Value := 'application/json';
  ValidateHttpMedia(Headers);
  Headers[1].Value := 'application/json'; SetLength(Headers,3);
  Headers[2] := H('content-type','application/json');
  try ValidateHttpMedia(Headers); Fail('duplicate content type is rejected');
  except on E: EHttpMcpError do AssertEquals(400,E.Status); end;
end;

procedure THttpProtocolTests.TestUtf8McpNameEncoding;
var Decoded: UTF8String; Headers: THeaderBlock; Body: UTF8String;
begin
  Decoded := DecodeMcpHeaderValue('=?base64?5pel5pys6Kqe?=');
  AssertEquals('UTF-8 header decodes','日本語',string(Decoded));
  try DecodeMcpHeaderValue('=?base64?YWJj$?='); Fail('invalid base64 is rejected');
  except on E: EHttpMcpError do AssertEquals(400,E.Status); end;
  try DecodeMcpHeaderValue('=?base64?YWJj?=junk'); Fail('bad encoded word ending is rejected');
  except on E: EHttpMcpError do AssertEquals(400,E.Status); end;
  Body := CurrentBody('tools/call',
    '{"name":"日本語","_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28"}}');
  SetLength(Headers,3);
  Headers[0] := H('mcp-protocol-version','2026-07-28');
  Headers[1] := H('mcp-method','tools/call');
  Headers[2] := H('mcp-name','=?base64?5pel5pys6Kqe?=');
  ValidateHttpEnvelope(Headers,Body);
end;

procedure THttpProtocolTests.TestMalformedJsonAndBatch;
var Headers: THeaderBlock;
begin
  SetLength(Headers,1); Headers[0] := H('mcp-protocol-version','2025-11-25');
  AssertHttpError(Self,Headers,'{bad',400);
  AssertHttpError(Self,Headers,
    '[{"jsonrpc":"2.0","id":1,"method":"tools/list"}]',400);
  AssertHttpError(Self,Headers,'{"jsonrpc":"1.0","id":1,"method":"tools/list"}',400);
end;

procedure THttpProtocolTests.TestResponseStatusMapping;
begin
  AssertEquals('notification has accepted status',202,ResponseHttpStatus('2025-11-25',''));
  AssertEquals('successful response',200,ResponseHttpStatus('2026-07-28','{"jsonrpc":"2.0","id":1,"result":{}}'));
  AssertEquals('unknown method on current revision',404,ResponseHttpStatus('2026-07-28','{"error":{"code":-32601}}'));
  AssertEquals('unknown method on legacy revision',400,ResponseHttpStatus('2025-11-25','{"error":{"code":-32601}}'));
  AssertEquals('internal error',500,ResponseHttpStatus('2026-07-28','{"error":{"code":-32603}}'));
  AssertEquals('rate limit error',429,ResponseHttpStatus('2026-07-28','{"error":{"code":-32000}}'));
  AssertEquals('invalid params',400,ResponseHttpStatus('2026-07-28','{"error":{"code":-32602}}'));
end;

initialization
  RegisterTest(THttpProtocolTests);
end.
