{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: mcp_dispatcher_tests
notes:
  - this tests both protocol revisions through typed fixture services
---
}
unit Mcp.Dispatcher.Test;
{$mode delphi}{$H+}
interface
uses Classes, SysUtils, fpcunit, testregistry, fpjson, Opc.Core.Interfaces,
  Opc.Mcp.Dispatcher, Mcp.FakeServices;
type
  TMcpTests = class(TTestCase)
  private
    FService: TMcpFixtureServices;
    FSearch: IRetrievalService;
    FDocs: IDocumentService;
    FDispatcher: TMcpDispatcher;
    FSession: TMcpSession;
    function Send(const Text: UTF8String): TJSONObject;
    function Modern(const Method, Params: UTF8String; const ID: UTF8String = '1'): UTF8String;
    procedure Golden(const Revision: string);
    procedure SameJson(Expected, Actual: TJSONData; const Path: string = '$');
    procedure ProtocolCode(const Request: UTF8String; Expected: Integer);
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure LegacyGolden;
    procedure ModernGolden;
    procedure InvalidEnvelopes;
    procedure ExactRequestIDs;
    procedure VersionAndLifecycle;
    procedure ToolArgumentValidation;
    procedure EmptyAndInvalidResults;
    procedure BoundedResponse;
    procedure CancellationAndAdmission;
    procedure WireEncoding;
    procedure QueryByteLimitAndOptionalArguments;
    procedure BoundedErrors;
  end;
implementation
uses Opc.Core.Json, Opc.Core.Cancellation, Opc.Mcp.Wire;
const FixturePath = 'test/fixtures/contracts/protocol/2025-11-25.json';
type
  TCallThread = class(TThread)
    Dispatcher: TMcpDispatcher;
    Session: TMcpSession;
    Request, Response: UTF8String;
    procedure Execute; override;
  end;
procedure TCallThread.Execute;
begin Response := Dispatcher.Dispatch(Request,Session,nil); end;
procedure TMcpTests.SetUp;
begin
  FService := TMcpFixtureServices.Create(FixturePath);
  FSearch := FService; FDocs := FService;
  FDispatcher := TMcpDispatcher.Create(FSearch,FDocs);
  FSession := TMcpSession.Create(1);
end;
procedure TMcpTests.TearDown;
begin
  FSession.Free; FDispatcher.Free; FSearch := nil; FDocs := nil;
end;
function TMcpTests.Send(const Text: UTF8String): TJSONObject;
var J: IOpcJsonValue; Response: UTF8String;
begin
  Response := FDispatcher.Dispatch(Text,FSession,nil);
  AssertTrue('Response is required',Response <> '');
  J := ParseOpcJson(Response); Result := TJSONObject(J.CloneData);
end;
function TMcpTests.Modern(const Method, Params: UTF8String; const ID: UTF8String): UTF8String;
begin
  Result := '{"jsonrpc":"2.0","id":' + ID + ',"method":"'+ Method + '","params":{' + Params;
  if Params <> '' then Result := Result + ',';
  Result := Result + '"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28",'+
    '"io.modelcontextprotocol/clientCapabilities":{}}}}';
end;
procedure TMcpTests.SameJson(Expected, Actual: TJSONData; const Path: string);
var I: SizeInt; Name: string; A: TJSONData;
begin
  AssertNotNull(Path,Actual);
  AssertEquals(Path+' type',Ord(Expected.JSONType),Ord(Actual.JSONType));
  if Expected.JSONType = jtObject then begin
    AssertEquals(Path+' member count',Expected.Count,Actual.Count);
    for I := 0 to Expected.Count - 1 do begin
      Name := TJSONObject(Expected).Names[I]; A := TJSONObject(Actual).Find(Name);
      SameJson(Expected.Items[I],A,Path+'.'+Name);
    end;
  end else if Expected.JSONType = jtArray then begin
    AssertEquals(Path+' length',Expected.Count,Actual.Count);
    for I := 0 to Expected.Count - 1 do SameJson(Expected.Items[I],Actual.Items[I],Path+'[]');
  end else if Expected.JSONType = jtNumber then AssertEquals(Path,Expected.AsFloat,Actual.AsFloat)
  else AssertEquals(Path,Expected.AsJSON,Actual.AsJSON);
end;
procedure TMcpTests.Golden(const Revision: string);
var Transcript, Frame, Expected, Actual, ResultValue, Tool: TJSONObject;
  Frames: TJSONData; I, J: SizeInt; Request, Response, Method: UTF8String;
  Log: TStringList;
begin
  Transcript := TJSONObject(LoadTestJson('test/fixtures/contracts/protocol/'+Revision+'.json'));
  Log := TStringList.Create;
  try
    Frames := Transcript.Find('frames');
    for I := 0 to Frames.Count - 1 do begin
      Frame := TJSONObject(Frames.Items[I]); Request := Frame.Find('request').AsJSON;
      Response := FDispatcher.Dispatch(Request,FSession,nil);
      if Frame.Find('response') = nil then begin AssertEquals('',Response); Continue; end;
      AssertTrue(Response <> ''); Log.Add(Response);
      Actual := TJSONObject(ParseOpcJson(Response).CloneData);
      try
        Expected := TJSONObject(Frame.Find('response'));
        SameJson(Expected.Find('id'),Actual.Find('id'));
        if Expected.Find('error') <> nil then SameJson(Expected.Find('error'),Actual.Find('error'))
        else begin
          ResultValue := TJSONObject(Actual.Find('result')); AssertNotNull(Response,ResultValue);
          Method := TJSONObject(Frame.Find('request')).Get('method','');
          if Method = 'tools/call' then begin
            SameJson(Expected.FindPath('result.structuredContent'),ResultValue.Find('structuredContent'));
            SameJson(Expected.FindPath('result.isError'),ResultValue.Find('isError'));
            AssertEquals(1,ResultValue.Find('content').Count);
            AssertTrue(ResultValue.FindPath('content[0].text').AsString <> '');
          end else if Method = 'tools/list' then begin
            AssertEquals(6,ResultValue.Find('tools').Count);
            for J := 0 to 5 do begin
              Tool := TJSONObject(ResultValue.Find('tools').Items[J]);
              SameJson(Expected.FindPath('result.tools').Items[J].FindPath('name'),Tool.Find('name'));
              AssertNotNull(Tool.Find('inputSchema')); AssertNotNull(Tool.Find('outputSchema'));
            end;
          end else SameJson(Expected.Find('result'),ResultValue);
          if Revision = '2026-07-28' then AssertEquals('complete',ResultValue.Get('resultType',''))
          else AssertNull(ResultValue.Find('resultType'));
        end;
      finally Actual.Free; end;
    end;
    ForceDirectories('out/mcp-transcripts');
    Log.SaveToFile('out/mcp-transcripts/'+Revision+'.jsonl');
  finally Log.Free; Transcript.Free; end;
end;
procedure TMcpTests.LegacyGolden;
begin Golden('2025-11-25'); end;
procedure TMcpTests.ModernGolden;
begin Golden('2026-07-28'); end;
procedure TMcpTests.ProtocolCode(const Request: UTF8String; Expected: Integer);
var O: TJSONObject;
begin
  O := Send(Request);
  try AssertNotNull(O.AsJSON,O.Find('error')); AssertEquals(Expected,O.FindPath('error.code').AsInteger);
  finally O.Free; end;
end;
procedure TMcpTests.InvalidEnvelopes;
begin
  ProtocolCode('{',-32700);
  ProtocolCode('{"jsonrpc":"2.0","id":1,"id":2,"method":"ping"}',-32700);
  ProtocolCode('[]',-32600);
  ProtocolCode('{"jsonrpc":"2.0","id":null,"method":"ping"}',-32600);
  ProtocolCode('{"jsonrpc":"2.0","id":true,"method":"ping"}',-32600);
  ProtocolCode('{"jsonrpc":"2.0","id":1,"method":2}',-32600);
  ProtocolCode('{"jsonrpc":"2.0","id":1,"method":"ping","params":[]}',-32602);
  ProtocolCode(Modern('unknown/method',''),-32601);
  AssertEquals('',FDispatcher.Dispatch('{"jsonrpc":"2.0","method":"notifications/unknown"}',FSession,nil));
  AssertEquals(0,FService.CallCount);
end;
procedure TMcpTests.ExactRequestIDs;
var ID, Response: UTF8String;
begin
  for ID in ['9007199254740993','18446744073709551615','1.234567890123456789','-0.00e+2','"a\u0062"'] do begin
    Response := FDispatcher.Dispatch(Modern('unknown/method','',ID),FSession,nil);
    AssertTrue(Response,Pos('"id":'+ID+',',Response)>0);
  end;
  AssertEquals(IDTokenKey('100.00'),IDTokenKey('1e2'));
  AssertEquals(IDTokenKey('"ab"'),IDTokenKey('"a\u0062"'));
  AssertTrue(IDTokenKey('9007199254740993')<>IDTokenKey('9007199254740992'));
end;
procedure TMcpTests.VersionAndLifecycle;
var O: TJSONObject;
begin
  ProtocolCode('{"jsonrpc":"2.0","id":1,"method":"tools/list"}',-32600);
  ProtocolCode('{"jsonrpc":"2.0","id":1,"method":"server/discover"}',-32602);
  ProtocolCode('{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{"_meta":'+
    '{"io.modelcontextprotocol/protocolVersion":"2099-01-01","io.modelcontextprotocol/clientCapabilities":{}}}}',-32022);
  ProtocolCode('{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{"_meta":'+
    '{"io.modelcontextprotocol/protocolVersion":"2026-07-28"}}}',-32602);
  O := Send(Modern('tools/list','')); O.Free;
  ProtocolCode('{"jsonrpc":"2.0","id":1,"method":"tools/list"}',-32600);
  O := Send('{"jsonrpc":"2.0","id":2,"method":"initialize","params":'+
    '{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"legacy","version":"1"}}}');
  try AssertEquals('2025-11-25',O.FindPath('result.protocolVersion').AsString);
  finally O.Free; end;
end;
procedure TMcpTests.ToolArgumentValidation;
var Args: UTF8String; O: TJSONObject;
begin
  for Args in ['{"index":"manual","query":"x","top_n":1.5}',
    '{"index":"manual","query":"x","top_n":true}',
    '{"index":"manual","query":"x","extra":true}',
    '{"index":"manual","query":"x","full_text":null}',
    '{"index":"manual","query":""}'] do begin
    O := Send(Modern('tools/call','"name":"search","arguments":'+Args));
    try AssertEquals('invalid_arguments',O.FindPath('result.structuredContent.code').AsString);
    finally O.Free; end;
  end;
  AssertEquals(0,FService.CallCount);
  ProtocolCode(Modern('tools/call','"name":"absent","arguments":{}'),-32602);
end;
procedure TMcpTests.EmptyAndInvalidResults;
var O: TJSONObject;
begin
  FService.ReturnEmptySearch := True;
  O := Send(Modern('tools/call','"name":"search","arguments":{"index":"manual","query":"x"}'));
  try AssertEquals(0,O.FindPath('result.structuredContent.hits').Count);
    AssertFalse(O.FindPath('result.isError').AsBoolean);
  finally O.Free; end;
  FService.ReturnEmptySearch := False; FService.InvalidOutput := True;
  O := Send(Modern('tools/call','"name":"search","arguments":{"index":"manual","query":"x"}'));
  try AssertEquals('internal_error',O.FindPath('result.structuredContent.code').AsString);
  finally O.Free; end;
end;
procedure TMcpTests.BoundedResponse;
var O: TJSONObject;
begin
  FDispatcher.Free; FDispatcher := TMcpDispatcher.Create(FSearch,FDocs,1048576,2048);
  FService.LargeText := StringOfChar(#1,1000);
  O := Send(Modern('tools/call','"name":"fetch_document","arguments":{"index":"manual","name":"details.md"}'));
  try AssertEquals('response_too_large',O.FindPath('result.structuredContent.code').AsString);
    AssertNull(O.FindPath('result.structuredContent.text'));
  finally O.Free; end;
end;
procedure TMcpTests.CancellationAndAdmission;
var T: TCallThread; Started: QWord; O: TJSONObject;
begin
  FService.WaitForCancellation := True;
  T := TCallThread.Create(True);
  try
    T.Dispatcher := FDispatcher; T.Session := FSession;
    T.Request := Modern('tools/call','"name":"search","arguments":{"index":"manual","query":"x"}','1e2');
    T.Start;
    Started := GetTickCount64;
    while (InterlockedCompareExchange(FService.CallCount,0,0)=0) and (GetTickCount64-Started<5000) do Sleep(1);
    AssertEquals(1,InterlockedCompareExchange(FService.CallCount,0,0));
    ProtocolCode(Modern('tools/list','','100.0'),-32600);
    ProtocolCode(Modern('tools/list','','2'),-32000);
    AssertEquals('',FDispatcher.Dispatch('{"jsonrpc":"2.0","method":"notifications/cancelled",'+
      '"params":{"requestId":100}}',FSession,nil));
    T.WaitFor;
    O := TJSONObject(ParseOpcJson(T.Response).CloneData);
    try AssertEquals('cancelled',O.FindPath('result.structuredContent.code').AsString);
    finally O.Free; end;
  finally FSession.Close; T.WaitFor; T.Free; end;
end;
procedure TMcpTests.WireEncoding;
var O, Parsed: TJSONObject; S: UTF8String;
begin
  O := TJSONObject.Create(['s','a'+#0+#10+'"\'+UTF8String(#$F0#$9F#$98#$80)]);
  try
    S := BoundedJson(O,1024); Parsed := TJSONObject(ParseOpcJson(S).CloneData);
    try SameJson(O,Parsed); finally Parsed.Free; end;
  finally O.Free; end;
end;
procedure TMcpTests.QueryByteLimitAndOptionalArguments;
var O: TJSONObject; Query: UTF8String; I: Integer;
begin
  Query := '';
  for I := 1 to 4097 do Query := Query + UTF8String(#$C3#$A9);
  O := Send(Modern('tools/call','"name":"search","arguments":{"index":"manual","query":"'+Query+'"}'));
  try AssertEquals('query_too_long',O.FindPath('result.structuredContent.code').AsString);
  finally O.Free; end;
  AssertEquals(0,FService.CallCount);
  O := Send(Modern('tools/call','"name":"list_indexes"'));
  try AssertFalse(O.FindPath('result.isError').AsBoolean);
  finally O.Free; end;
end;
procedure TMcpTests.BoundedErrors;
var O: TJSONObject; Request: UTF8String;
begin
  FDispatcher.Free; FDispatcher := TMcpDispatcher.Create(FSearch,FDocs,1048576,1024);
  Request := Modern('tools/list','','"'+StringOfChar('x',1000)+'"');
  O := Send(Request);
  try AssertEquals(-32600,O.FindPath('error.code').AsInteger);
    AssertEquals(Ord(jtNull),Ord(O.Find('id').JSONType));
  finally O.Free; end;
  Request := '{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{"_meta":'+
    '{"io.modelcontextprotocol/protocolVersion":"'+StringOfChar('x',2000)+'",'+
    '"io.modelcontextprotocol/clientCapabilities":{}}}}';
  O := Send(Request);
  try AssertEquals(-32603,O.FindPath('error.code').AsInteger);
  finally O.Free; end;
end;
initialization
  RegisterTest(TMcpTests);
end.
