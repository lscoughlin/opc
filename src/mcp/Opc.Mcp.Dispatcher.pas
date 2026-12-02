{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: mcp_dispatcher
notes:
  - protocol codecs use injected services and no storage or transport units
---
}
unit Opc.Mcp.Dispatcher;
{$mode delphi}{$H+}{$interfaces com}
interface
uses Classes, SysUtils, SyncObjs, fpjson, Opc.Core.Interfaces, Opc.Core.Cancellation;
type
  TMcpSession = class
  private
    FLock: TCriticalSection;
    FRequests: TStringList;
    FInitialized, FReady, FClosed: Boolean;
    FMaximumRequests: SizeInt;
    procedure BeginRequest(const ID: UTF8String; const Outer: IOpcCancellationToken;
      out Token: IOpcCancellationToken);
    procedure EndRequest(const ID: UTF8String);
    procedure CancelRequest(const ID: UTF8String);
  public
    constructor Create(AMaximumRequests: SizeInt = 16);
    destructor Destroy; override;
    procedure Close;
  end;
  TMcpDispatcher = class
  private
    FSearch: IRetrievalService;
    FDocuments: IDocumentService;
    FTools: TJSONArray;
    FMaximumInput, FMaximumResponse: SizeInt;
    function CallTool(Params: TJSONObject; const Authorization: IAuthorizationContext;
      const Cancellation: IOpcCancellationToken; out IsError: Boolean): TJSONObject;
    function Execute(const Method, Revision: UTF8String; Params: TJSONObject;
      Session: TMcpSession; const Authorization: IAuthorizationContext;
      const Cancellation: IOpcCancellationToken): TJSONObject;
  public
    constructor Create(const ASearch: IRetrievalService; const ADocuments: IDocumentService;
      AMaximumInput: SizeInt = 1048576; AMaximumResponse: SizeInt = 8388608);
    destructor Destroy; override;
    function Dispatch(const Request: UTF8String; Session: TMcpSession;
      const Authorization: IAuthorizationContext;
      const Cancellation: IOpcCancellationToken = nil): UTF8String; reintroduce;
  end;
implementation
uses Opc.Core.Types, Opc.Core.Json, Opc.Core.Errors, Opc.Mcp.Assets,
  Opc.Mcp.Schema, Opc.Mcp.Values, Opc.Mcp.Wire, Opc.Mcp.Render;
const
  MCP_2025 = '2025-11-25'; MCP_2026 = '2026-07-28';
  VERSION_KEY = 'io.modelcontextprotocol/protocolVersion';
  CAPS_KEY = 'io.modelcontextprotocol/clientCapabilities';
type
  EProtocol = class(Exception)
    Code: Integer;
    Data: TJSONData;
    constructor Create(ACode: Integer; const Text: string; AData: TJSONData = nil);
    destructor Destroy; override;
  end;
  TActiveRequest = class
    Source: IOpcCancellationSource;
    Token: IOpcCancellationToken;
  end;
  TCombinedToken = class(TInterfacedObject, IOpcCancellationToken)
    Inner, Outer: IOpcCancellationToken;
    function IsCancelled: Boolean;
    procedure ThrowIfCancelled;
  end;
constructor EProtocol.Create(ACode: Integer; const Text: string; AData: TJSONData);
begin inherited Create(Text); Code := ACode; Data := AData; end;
destructor EProtocol.Destroy;
begin Data.Free; inherited Destroy; end;
function TCombinedToken.IsCancelled: Boolean;
begin Result := Inner.IsCancelled or ((Outer <> nil) and Outer.IsCancelled); end;
procedure TCombinedToken.ThrowIfCancelled;
begin
  if Outer <> nil then Outer.ThrowIfCancelled;
  Inner.ThrowIfCancelled;
end;
constructor TMcpSession.Create(AMaximumRequests: SizeInt);
begin
  inherited Create;
  if AMaximumRequests < 1 then raise EArgumentException.Create('Request limit must be positive');
  FLock := TCriticalSection.Create;
  FRequests := TStringList.Create;
  FRequests.CaseSensitive := True;
  FMaximumRequests := AMaximumRequests;
end;
destructor TMcpSession.Destroy;
var I: SizeInt;
begin
  if FLock <> nil then Close;
  if FRequests <> nil then
    for I := 0 to FRequests.Count - 1 do FRequests.Objects[I].Free;
  FRequests.Free; FLock.Free;
  inherited Destroy;
end;
procedure TMcpSession.Close;
var I: SizeInt;
begin
  FLock.Acquire;
  try
    FClosed := True;
    for I := 0 to FRequests.Count - 1 do TActiveRequest(FRequests.Objects[I]).Source.Cancel;
  finally FLock.Release; end;
end;
procedure TMcpSession.BeginRequest(const ID: UTF8String; const Outer: IOpcCancellationToken;
  out Token: IOpcCancellationToken);
var A: TActiveRequest; C: TCombinedToken;
begin
  FLock.Acquire;
  try
    if FClosed then raise EProtocol.Create(-32600, 'Session is closed');
    if FRequests.IndexOf(ID) >= 0 then raise EProtocol.Create(-32600, 'Request ID is already active');
    if FRequests.Count >= FMaximumRequests then raise EProtocol.Create(-32000, 'Request limit reached');
    A := TActiveRequest.Create;
    try
      CreateCancellationSource(A.Source, A.Token);
      C := TCombinedToken.Create;
      C.Inner := A.Token; C.Outer := Outer;
      Token := C;
      FRequests.AddObject(ID, A);
    except A.Free; raise; end;
  finally FLock.Release; end;
end;
procedure TMcpSession.EndRequest(const ID: UTF8String);
var I: SizeInt;
begin
  FLock.Acquire;
  try
    I := FRequests.IndexOf(ID);
    if I >= 0 then begin FRequests.Objects[I].Free; FRequests.Delete(I); end;
  finally FLock.Release; end;
end;
procedure TMcpSession.CancelRequest(const ID: UTF8String);
var I: SizeInt;
begin
  FLock.Acquire;
  try
    I := FRequests.IndexOf(ID);
    if I >= 0 then TActiveRequest(FRequests.Objects[I]).Source.Cancel;
  finally FLock.Release; end;
end;
function RequireObject(V: TJSONData; const Field: string): TJSONObject;
begin
  if (V = nil) or (V.JSONType <> jtObject) then
    raise EProtocol.Create(-32602, Field + ' must be an object');
  Result := TJSONObject(V);
end;
function RequireText(O: TJSONObject; const Field: string): UTF8String;
var V: TJSONData;
begin
  V := O.Find(Field);
  if (V = nil) or (V.JSONType <> jtString) then
    raise EProtocol.Create(-32602, Field + ' must be a string');
  Result := V.AsString;
end;
function OptionalDigest(O: TJSONObject): TOpcOptionalString;
var V: TJSONData;
begin
  V := O.Find('bundle_digest');
  if V = nil then Result := TOpcOptionalString.None
  else Result := TOpcOptionalString.Some(V.AsString);
end;
constructor TMcpDispatcher.Create(const ASearch: IRetrievalService;
  const ADocuments: IDocumentService; AMaximumInput: SizeInt; AMaximumResponse: SizeInt);
var J: IOpcJsonValue;
begin
  inherited Create;
  if (AMaximumInput < 256) or (AMaximumInput > 1048576) or
     (AMaximumResponse < 1024) or (AMaximumResponse > 8388608) then
    raise EArgumentException.Create('MCP byte limits are outside the supported range');
  FMaximumInput := AMaximumInput; FMaximumResponse := AMaximumResponse;
  FSearch := ASearch; FDocuments := ADocuments;
  J := ParseOpcJson(ToolAssetsJson);
  FTools := TJSONArray(J.CloneData);
end;
destructor TMcpDispatcher.Destroy;
begin FTools.Free; inherited Destroy; end;
function TMcpDispatcher.CallTool(Params: TJSONObject;
  const Authorization: IAuthorizationContext; const Cancellation: IOpcCancellationToken;
  out IsError: Boolean): TJSONObject;
var Name, Error, Mode: UTF8String; Definition, Args: TJSONObject;
  I: SizeInt; V: TJSONData; Request: TSearchRequest;
begin
  Name := RequireText(Params, 'name');
  Definition := nil;
  for I := 0 to FTools.Count - 1 do
    if TJSONObject(FTools.Items[I]).Get('name', '') = Name then
      Definition := TJSONObject(FTools.Items[I]);
  if Definition = nil then raise EProtocol.Create(-32602, 'Unknown tool');
  IsError := False;
  try
    V := Params.Find('arguments');
    if V = nil then begin V := TJSONObject.Create; Params.Add('arguments', V); end;
    if (V = nil) or (V.JSONType <> jtObject) then
      raise EOpcServiceError.Create(secInvalidArguments, 'arguments must be an object');
    Args := TJSONObject(V);
    if Name = 'search' then begin
      V := Args.Find('query');
      if (V <> nil) and (V.JSONType = jtString) and (Length(V.AsString) > 8192) then
        raise EOpcServiceError.Create(secQueryTooLong, 'The query exceeds 8192 UTF-8 bytes.');
    end;
    if (Name = 'search') and (Args.Find('top_n') <> nil) then begin
      V := Args.Find('top_n');
      if (V.JSONType <> jtNumber) or (V.AsFloat < 1) or (V.AsFloat > 50) then
        raise EOpcServiceError.Create(secInvalidArguments, 'top_n must be between 1 and 50');
    end;
    if not ValidateToolValue(Args, Definition.Find('inputSchema'), Error) then
      raise EOpcServiceError.Create(secInvalidArguments, Error);
    Cancellation.ThrowIfCancelled;
    if Name = 'search' then begin
      Request := DefaultSearchRequest;
      Request.IndexName := Args.Get('index', ''); Request.Query := Args.Get('query', '');
      if Length(Request.Query) > 8192 then
        raise EOpcServiceError.Create(secQueryTooLong, 'The query exceeds 8192 UTF-8 bytes.');
      Request.TopN := Args.Get('top_n', 5); Request.FullText := Args.Get('full_text', False);
      Mode := Args.Get('mode', 'hybrid');
      if Mode = 'text' then Request.Mode := smText
      else if Mode = 'vector' then Request.Mode := smVector;
      if Args.Find('path_prefix') <> nil then
        Request.PathPrefix := TOpcOptionalString.Some(Args.Get('path_prefix', ''));
      if FSearch = nil then raise EOpcServiceError.Create(secSemanticUnavailable, 'Search is unavailable.');
      Result := SearchValue(FSearch.Search(Request, Authorization, Cancellation));
    end else begin
      if FDocuments = nil then raise EOpcServiceError.Create(secInternalError, 'Document service is unavailable.');
      if Name = 'list_indexes' then Result := IndexesValue(FDocuments.ListIndexes(Authorization, Cancellation))
      else if Name = 'get_chunk' then Result := ChunkValue(FDocuments.GetChunk(
        Args.Get('index',''), Args.Get('bundle_digest',''), Args.Get('chunk_id',''), Authorization, Cancellation))
      else if Name = 'fetch_document' then Result := DocumentValue(FDocuments.FetchDocument(
        Args.Get('index',''), Args.Get('name',''), OptionalDigest(Args), Authorization, Cancellation))
      else if Name = 'fetch_root_document' then Result := DocumentValue(FDocuments.FetchRootDocument(
        Args.Get('index',''), OptionalDigest(Args), Authorization, Cancellation))
      else Result := FrontMatterValue(FDocuments.FrontMatter(Args.Get('index',''),
        Args.Get('name',''), OptionalDigest(Args), Authorization, Cancellation));
    end;
    try
      Cancellation.ThrowIfCancelled;
      if not ValidateToolValue(Result, Definition.Find('outputSchema'), Error) then
        raise EOpcServiceError.Create(secInternalError, 'The service result does not match the tool schema.');
    except Result.Free; raise; end;
  except
    on E: EOpcServiceError do begin IsError := True; Result := ErrorValue(E); end;
    on E: Exception do begin
      IsError := True;
      Result := TJSONObject.Create(['code','internal_error','message','The service request failed.']);
    end;
  end;
end;
function TMcpDispatcher.Execute(const Method, Revision: UTF8String; Params: TJSONObject;
  Session: TMcpSession; const Authorization: IAuthorizationContext;
  const Cancellation: IOpcCancellationToken): TJSONObject;
var Content: TJSONArray; Value: TJSONObject; Failed: Boolean; Summary: UTF8String;
  Client: TJSONObject;
begin
  if Method = 'initialize' then begin
    if Revision <> MCP_2025 then raise EProtocol.Create(-32601, 'Method not found');
    RequireObject(Params.Find('capabilities'), 'capabilities');
    Client := RequireObject(Params.Find('clientInfo'), 'clientInfo');
    RequireText(Client, 'name'); RequireText(Client, 'version');
    Session.FLock.Acquire;
    try
      if Session.FInitialized then raise EProtocol.Create(-32600, 'Session is already initialized');
      Session.FInitialized := True;
    finally Session.FLock.Release; end;
    Result := TJSONObject.Create(['protocolVersion',MCP_2025,
      'capabilities',TJSONObject.Create(['tools',TJSONObject.Create]),
      'serverInfo',TJSONObject.Create(['name','opc-mcp','version','0.13.0-dev'])]);
    Exit;
  end;
  if Method = 'server/discover' then begin
    if Revision <> MCP_2026 then raise EProtocol.Create(-32601, 'Method not found');
    Exit(TJSONObject.Create(['supportedVersions',TJSONArray.Create([MCP_2026,MCP_2025]),
      'capabilities',TJSONObject.Create(['tools',TJSONObject.Create]),
      'resultType','complete','ttlMs',300000,'cacheScope','private']));
  end;
  if (Method = 'ping') and (Revision = MCP_2025) then Exit(TJSONObject.Create);
  if Revision = MCP_2025 then begin
    Session.FLock.Acquire;
    try if not Session.FReady then raise EProtocol.Create(-32600, 'Session is not initialized');
    finally Session.FLock.Release; end;
  end;
  if Method = 'tools/list' then begin
    if Params.Find('cursor') <> nil then raise EProtocol.Create(-32602, 'Pagination is not supported');
    Result := TJSONObject.Create(['tools',FTools.Clone]);
    if Revision = MCP_2026 then begin
      Result.Add('resultType','complete'); Result.Add('cacheScope','private'); Result.Add('ttlMs',300000);
    end;
    Exit;
  end;
  if Method <> 'tools/call' then raise EProtocol.Create(-32601, 'Method not found');
  if Params.Find('task') <> nil then raise EProtocol.Create(-32602, 'Tasks are not supported');
  Value := CallTool(Params, Authorization, Cancellation, Failed);
  Result := TJSONObject.Create;
  Result.Add('structuredContent', Value);
  Result.Add('isError', Failed);
  Content := TJSONArray.Create;
  Result.Add('content', Content);
  Summary := RenderToolText(Value, Failed);
  Content.Add(TJSONObject.Create(['type','text','text',Summary]));
  if Revision = MCP_2026 then Result.Add('resultType','complete');
end;
function TMcpDispatcher.Dispatch(const Request: UTF8String; Session: TMcpSession;
  const Authorization: IAuthorizationContext;
  const Cancellation: IOpcCancellationToken): UTF8String;
var Parsed: IOpcJsonValue; Root, Value: TJSONData; O, Params, Meta, Response: TJSONObject;
  ID, V: TJSONData; IDToken, IDKey, Method, Revision: UTF8String;
  HasID, Registered: Boolean; Token: IOpcCancellationToken; I: SizeInt;

  function Envelope(const Field: UTF8String; Body: TJSONData): UTF8String;
  var Encoded: UTF8String;
  begin
    Encoded := BoundedJson(Body, FMaximumResponse - Length(IDToken) - 40);
    Result := '{"jsonrpc":"2.0","id":' + IDToken + ',"' + Field + '":' + Encoded + '}';
  end;
  function ProtocolFailure(Code: Integer; const Text: UTF8String; Data: TJSONData = nil): UTF8String;
  var Err: TJSONObject;
  begin
    Err := TJSONObject.Create(['code',Code,'message',Text]);
    try
      if Data <> nil then Err.Add('data',Data.Clone);
      try Result := Envelope('error', Err);
      except on E: EOpcServiceError do begin
        Result := '{"jsonrpc":"2.0","id":' + IDToken +
          ',"error":{"code":-32603,"message":"Error response exceeds the byte limit"}}';
      end; end;
    finally Err.Free; end;
  end;
  procedure UnsupportedVersion;
  begin
    raise EProtocol.Create(-32022, 'Unsupported protocol version',
      TJSONObject.Create(['requested',Revision,'supported',TJSONArray.Create([MCP_2026,MCP_2025])]));
  end;
begin
  Result := ''; Root := nil; Params := nil; Response := nil;
  IDToken := 'null'; IDKey := ''; Registered := False; HasID := True;
  try
    try
      if Session = nil then raise EProtocol.Create(-32600, 'Session is required');
      if Length(Request) > FMaximumInput then raise EProtocol.Create(-32600, 'Request exceeds the byte limit');
      try Parsed := ParseOpcJson(Request);
      except on E: Exception do raise EProtocol.Create(-32700, 'Parse error'); end;
      Root := Parsed.CloneData;
      if Root.JSONType <> jtObject then raise EProtocol.Create(-32600, 'Invalid Request');
      O := TJSONObject(Root);
      V := O.Find('jsonrpc');
      if (V = nil) or (V.JSONType <> jtString) or (V.AsString <> '2.0') then
        raise EProtocol.Create(-32600, 'Invalid Request');
      V := O.Find('method');
      if (V = nil) or (V.JSONType <> jtString) or (V.AsString = '') then
        raise EProtocol.Create(-32600, 'Invalid Request');
      Method := V.AsString;
      ID := O.Find('id');
      if ID <> nil then begin
        if not (ID.JSONType in [jtString,jtNumber]) then raise EProtocol.Create(-32600, 'Invalid request ID');
        IDToken := RequestIDToken(Request);
        if (Length(IDToken) > 1024) or (Length(IDToken) > FMaximumResponse - 256) then begin
          IDToken := 'null'; raise EProtocol.Create(-32600, 'Request ID exceeds the byte limit');
        end;
        IDKey := IDTokenKey(IDToken);
      end;
      for I := 0 to O.Count - 1 do
        if (O.Names[I] <> 'jsonrpc') and (O.Names[I] <> 'id') and
           (O.Names[I] <> 'method') and (O.Names[I] <> 'params') then
          raise EProtocol.Create(-32600, 'Unknown request member');
      HasID := ID <> nil;
      V := O.Find('params');
      if V = nil then Params := TJSONObject.Create
      else Params := TJSONObject(RequireObject(V, 'params').Clone);
      if not HasID then begin
        if Method = 'notifications/initialized' then begin
          Session.FLock.Acquire;
          try
            if Session.FInitialized then Session.FReady := True;
          finally Session.FLock.Release; end;
        end else if Method = 'notifications/cancelled' then begin
          V := Params.Find('requestId');
          if (V <> nil) and (V.JSONType in [jtString,jtNumber]) then
            Session.CancelRequest(IDTokenKey(MemberToken(MemberToken(Request, 'params'), 'requestId')));
        end;
        Exit('');
      end;
      Revision := '';
      if Method = 'initialize' then begin
        Revision := RequireText(Params, 'protocolVersion');
        if Revision = '' then raise EProtocol.Create(-32602, 'protocolVersion is empty');
        if Params.Find('_meta') <> nil then begin
          Meta := RequireObject(Params.Find('_meta'), '_meta');
          if Meta.Find(VERSION_KEY) <> nil then
            if RequireText(Meta, VERSION_KEY) <> Revision then
              raise EProtocol.Create(-32602, 'Protocol versions disagree');
        end;
        Revision := MCP_2025;
      end else if Params.Find('_meta') <> nil then begin
        Meta := RequireObject(Params.Find('_meta'), '_meta');
        if Meta.Find(VERSION_KEY) <> nil then begin
          Revision := RequireText(Meta, VERSION_KEY);
          if Revision <> MCP_2026 then UnsupportedVersion;
          RequireObject(Meta.Find(CAPS_KEY), CAPS_KEY);
          if Meta.Find('io.modelcontextprotocol/clientInfo') <> nil then begin
            Value := RequireObject(Meta.Find('io.modelcontextprotocol/clientInfo'), 'clientInfo');
            RequireText(TJSONObject(Value), 'name'); RequireText(TJSONObject(Value), 'version');
          end;
        end;
      end;
      if Revision = '' then begin
        if Method = 'server/discover' then raise EProtocol.Create(-32602, 'Protocol metadata is required');
        Revision := MCP_2025;
      end;
      Session.BeginRequest(IDKey, Cancellation, Token); Registered := True;
      Response := Execute(Method, Revision, Params, Session, Authorization, Token);
      try Result := Envelope('result', Response);
      except on E: EOpcServiceError do begin
        FreeAndNil(Response);
        if Method = 'tools/call' then begin
          Response := TJSONObject.Create(['isError',True,'structuredContent',ErrorValue(E),
            'content',TJSONArray.Create([TJSONObject.Create(['type','text','text',E.Message])])]);
          if Revision = MCP_2026 then Response.Add('resultType','complete');
          Result := Envelope('result', Response);
        end else Result := ProtocolFailure(-32603, 'Response exceeds the byte limit');
      end; end;
    except
      on E: EProtocol do if HasID then Result := ProtocolFailure(E.Code, E.Message, E.Data);
      on E: Exception do if HasID then Result := ProtocolFailure(-32603, 'Internal error');
    end;
  finally
    if Registered then Session.EndRequest(IDKey);
    Response.Free; Params.Free; Root.Free;
  end;
end;
end.
