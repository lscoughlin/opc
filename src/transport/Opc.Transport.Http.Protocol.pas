{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: http_mcp_protocol
notes:
  - this validates revision-specific HTTP metadata before dispatch
---
}
unit Opc.Transport.Http.Protocol;
{$mode delphi}{$H+}
interface
uses SysUtils, fpjson, Http2.Server, Opc.Core.Types;
type
  EHttpMcpError = class(Exception)
    Status, RpcCode: Integer;
    Data: TJSONData;
    constructor Create(AStatus, ACode: Integer; const MessageText: string; AData: TJSONData = nil);
    destructor Destroy; override;
  end;
  THttpMcpEnvelope = record
    Revision, Method, IDToken: UTF8String;
    IsNotification, LegacyInitialize: Boolean;
  end;
function HttpHeader(const Headers: THeaderBlock; const Name: string): UTF8String;
function HasHttpHeader(const Headers: THeaderBlock; const Name: string): Boolean;
procedure ValidateHttpMedia(const Headers: THeaderBlock);
function ValidateHttpEnvelope(const Headers: THeaderBlock; const Body: UTF8String): THttpMcpEnvelope;
function HttpRpcError(const Body: UTF8String; Code: Integer; const MessageText: UTF8String;
  Data: TJSONData = nil): UTF8String;
function ResponseHttpStatus(const Revision, Response: UTF8String): Integer;
function DecodeMcpHeaderValue(const Value: UTF8String): UTF8String;
implementation
uses Opc.Core.Json, Opc.Core.Utf8, Opc.Mcp.Wire;
const VERSION_KEY = 'io.modelcontextprotocol/protocolVersion';
constructor EHttpMcpError.Create(AStatus, ACode: Integer; const MessageText: string; AData: TJSONData);
begin inherited Create(MessageText); Status := AStatus; RpcCode := ACode; Data := AData; end;
destructor EHttpMcpError.Destroy;
begin Data.Free; inherited Destroy; end;
function HasHttpHeader(const Headers: THeaderBlock; const Name: string): Boolean;
var I: SizeInt;
begin
  for I := 0 to High(Headers) do if SameText(Headers[I].Name,Name) then Exit(True);
  Result := False;
end;
function HttpHeader(const Headers: THeaderBlock; const Name: string): UTF8String;
var I: SizeInt; Seen: Boolean;
begin
  Result := ''; Seen := False;
  for I := 0 to High(Headers) do
    if SameText(Headers[I].Name,Name) then begin
      if Seen then raise EHttpMcpError.Create(400,-32020,'Duplicate HTTP field: '+Name);
      Result := UTF8String(Headers[I].Value); Seen := True;
    end;
end;
function HasMedia(const Accept, Wanted: UTF8String): Boolean;
var Values, Parameters: TStringArray; I, J: SizeInt; Part, Q: UTF8String; Quality: Double;
  FS: TFormatSettings;
begin
  Result := False;
  Values := string(Accept).Split(','); FS := DefaultFormatSettings; FS.DecimalSeparator := '.';
  for I := 0 to High(Values) do begin
    Parameters := Values[I].Split(';');
    Part := LowerCase(Trim(Parameters[0])); Quality := 1;
    for J := 1 to High(Parameters) do begin
      Q := LowerCase(Trim(Parameters[J]));
      if Copy(Q,1,2)='q=' then begin
        if not TryStrToFloat(Copy(Q,3,MaxInt),Quality,FS) or (Quality<0) or (Quality>1) then
          raise EHttpMcpError.Create(406,-32600,'Invalid Accept quality');
      end;
    end;
    if (Part=Wanted) and (Quality>0) then Result := True;
  end;
end;
procedure ValidateHttpMedia(const Headers: THeaderBlock);
var Accept, ContentType, Encoding: UTF8String; P: SizeInt;
begin
  Accept := HttpHeader(Headers,'accept');
  if not HasMedia(Accept,'application/json') or not HasMedia(Accept,'text/event-stream') then
    raise EHttpMcpError.Create(406,-32600,'Accept must permit application/json and text/event-stream');
  ContentType := LowerCase(Trim(HttpHeader(Headers,'content-type')));
  P := Pos(';',ContentType); if P>0 then SetLength(ContentType,P-1);
  if Trim(ContentType)<>'application/json' then
    raise EHttpMcpError.Create(415,-32600,'Content-Type must be application/json');
  Encoding := LowerCase(Trim(HttpHeader(Headers,'content-encoding')));
  if (Encoding<>'') and (Encoding<>'identity') then
    raise EHttpMcpError.Create(415,-32600,'Content encoding is not supported');
end;
function Base64Digit(C: AnsiChar): Integer;
begin
  case C of
    'A'..'Z': Result := Ord(C)-Ord('A');
    'a'..'z': Result := Ord(C)-Ord('a')+26;
    '0'..'9': Result := Ord(C)-Ord('0')+52;
    '+': Result := 62;
    '/': Result := 63;
  else Result := -1;
  end;
end;
function DecodeMcpHeaderValue(const Value: UTF8String): UTF8String;
var Encoded: UTF8String; I, N, A, B, C, D: SizeInt;
  procedure Bad;
  begin raise EHttpMcpError.Create(400,-32020,'Invalid encoded MCP header value'); end;
begin
  if (Copy(Value,1,9)='=?base64?') then begin
    if Copy(Value,Length(Value)-1,2)<>'?=' then Bad;
    Encoded := Copy(Value,10,Length(Value)-11);
    if (Length(Encoded) mod 4)<>0 then Bad;
    Result := ''; I := 1;
    while I<=Length(Encoded) do begin
      A := Base64Digit(Encoded[I]); B := Base64Digit(Encoded[I+1]);
      C := Base64Digit(Encoded[I+2]); D := Base64Digit(Encoded[I+3]);
      if (A<0) or (B<0) then Bad;
      N := 3;
      if Encoded[I+3]='=' then begin D := 0; N := 2; end;
      if Encoded[I+2]='=' then begin
        if N<>2 then Bad; C := 0; N := 1;
      end;
      if (C<0) or (D<0) or ((N<3) and (I+3<>Length(Encoded))) then Bad;
      if ((N=1) and ((B and 15)<>0)) or ((N=2) and ((C and 3)<>0)) then Bad;
      Result := Result+AnsiChar((A shl 2) or (B shr 4));
      if N>1 then Result := Result+AnsiChar(((B and 15) shl 4) or (C shr 2));
      if N>2 then Result := Result+AnsiChar(((C and 3) shl 6) or D);
      Inc(I,4);
    end;
    try RequireValidUtf8(Result,'MCP header'); except Bad; end;
  end else begin
    if Value<>Trim(Value) then Bad;
    for I := 1 to Length(Value) do
      if not ((Ord(Value[I]) in [32..126]) or (Value[I]=#9)) then Bad;
    Result := Value;
  end;
end;
function SafeID(const Body: UTF8String): UTF8String;
var J: IOpcJsonValue; V, ID: TJSONData;
begin
  Result := 'null';
  try
    J := ParseOpcJson(Body); V := J.CloneData;
    try
      if V.JSONType=jtObject then begin
        ID := TJSONObject(V).Find('id');
        if (ID<>nil) and (ID.JSONType in [jtString,jtNumber]) then Result := RequestIDToken(Body);
      end;
    finally V.Free; end;
  except end;
  if Length(Result)>1024 then Result := 'null';
end;
function HttpRpcError(const Body: UTF8String; Code: Integer; const MessageText: UTF8String;
  Data: TJSONData): UTF8String;
var E: TJSONObject;
begin
  E := TJSONObject.Create(['code',Code,'message',MessageText]);
  try
    if Data<>nil then E.Add('data',Data.Clone);
    Result := '{"jsonrpc":"2.0","id":'+SafeID(Body)+',"error":'+BoundedJson(E,1048576)+'}';
  finally E.Free; end;
end;
function ObjectField(O: TJSONObject; const Name: string): TJSONObject;
var V: TJSONData;
begin
  V := O.Find(Name);
  if (V=nil) or (V.JSONType<>jtObject) then
    raise EHttpMcpError.Create(400,-32602,Name+' must be an object');
  Result := TJSONObject(V);
end;
function TextField(O: TJSONObject; const Name: string): UTF8String;
var V: TJSONData;
begin
  V := O.Find(Name);
  if (V=nil) or (V.JSONType<>jtString) then
    raise EHttpMcpError.Create(400,-32602,Name+' must be a string');
  Result := V.AsString;
end;
function ValidateHttpEnvelope(const Headers: THeaderBlock; const Body: UTF8String): THttpMcpEnvelope;
var J: IOpcJsonValue; V, ID: TJSONData; O, Params, Meta: TJSONObject; HeaderVersion, Name: UTF8String; I: SizeInt;
begin
  Result := Default(THttpMcpEnvelope);
  try J := ParseOpcJson(Body);
  except raise EHttpMcpError.Create(400,-32700,'Parse error'); end;
  V := J.CloneData;
  try
    if V.JSONType<>jtObject then raise EHttpMcpError.Create(400,-32600,'Invalid Request');
    O := TJSONObject(V);
    if TextField(O,'jsonrpc')<>'2.0' then raise EHttpMcpError.Create(400,-32600,'Invalid Request');
    Result.Method := TextField(O,'method');
    if Result.Method='' then raise EHttpMcpError.Create(400,-32600,'Invalid Request');
    ID := O.Find('id');
    if ID<>nil then begin
      if not (ID.JSONType in [jtString,jtNumber]) then
        raise EHttpMcpError.Create(400,-32600,'Invalid request ID');
      if Length(RequestIDToken(Body))>1024 then
        raise EHttpMcpError.Create(400,-32600,'Request ID exceeds the byte limit');
    end;
    for I := 0 to O.Count-1 do
      if (O.Names[I]<>'jsonrpc') and (O.Names[I]<>'id') and
        (O.Names[I]<>'method') and (O.Names[I]<>'params') then
        raise EHttpMcpError.Create(400,-32600,'Unknown request member');
    if (O.Find('params')<>nil) and (O.Find('params').JSONType<>jtObject) then
      raise EHttpMcpError.Create(400,-32602,'params must be an object');
    Result.IsNotification := O.Find('id')=nil; Result.IDToken := SafeID(Body);
    HeaderVersion := HttpHeader(Headers,'mcp-protocol-version');
    if HeaderVersion='' then begin
      if Result.Method='initialize' then HeaderVersion := '2025-11-25'
      else raise EHttpMcpError.Create(400,-32020,'MCP-Protocol-Version is required');
    end;
    if (HeaderVersion<>'2025-11-25') and (HeaderVersion<>'2026-07-28') then
      raise EHttpMcpError.Create(400,-32022,'Unsupported protocol version',
        TJSONObject.Create(['requested',HeaderVersion,'supported',
          TJSONArray.Create(['2026-07-28','2025-11-25'])]));
    Result.Revision := HeaderVersion;
    Result.LegacyInitialize := (Result.Revision='2025-11-25') and (Result.Method='initialize');
    if Result.Revision='2026-07-28' then begin
      if Result.IsNotification then
        raise EHttpMcpError.Create(400,-32600,'This protocol revision has no HTTP notifications');
      Params := ObjectField(O,'params'); Meta := ObjectField(Params,'_meta');
      if TextField(Meta,VERSION_KEY)<>HeaderVersion then
        raise EHttpMcpError.Create(400,-32020,'Protocol header and body differ');
      if HttpHeader(Headers,'mcp-method')<>Result.Method then
        raise EHttpMcpError.Create(400,-32020,'Mcp-Method is missing or differs from the body');
      if (Result.Method='tools/call') or (Result.Method='prompts/get') or (Result.Method='resources/read') then begin
        if Result.Method='resources/read' then Name := TextField(Params,'uri')
        else Name := TextField(Params,'name');
        if not HasHttpHeader(Headers,'mcp-name') or
          (DecodeMcpHeaderValue(HttpHeader(Headers,'mcp-name'))<>Name) then
          raise EHttpMcpError.Create(400,-32020,'Mcp-Name is missing or differs from the body');
      end;
    end else if (O.Find('params')<>nil) and (O.Find('params').JSONType=jtObject) then begin
      Params := TJSONObject(O.Find('params'));
      if Params.Find('_meta')<>nil then begin
        Meta := ObjectField(Params,'_meta');
        if Meta.Find(VERSION_KEY)<>nil then
          if TextField(Meta,VERSION_KEY)<>HeaderVersion then
            raise EHttpMcpError.Create(400,-32020,'Protocol header and body differ');
      end;
    end;
  finally V.Free; end;
end;
function ResponseHttpStatus(const Revision, Response: UTF8String): Integer;
var J: IOpcJsonValue; V, Code: TJSONData;
begin
  Result := 200;
  if Response='' then Exit(202);
  J := ParseOpcJson(Response); V := J.CloneData;
  try
    Code := V.FindPath('error.code');
    if Code=nil then Exit;
    if (Revision='2026-07-28') and (Code.AsInteger=-32601) then Exit(404);
    if Code.AsInteger=-32603 then Exit(500);
    if Code.AsInteger=-32000 then Exit(429);
    Result := 400;
  finally V.Free; end;
end;
end.
