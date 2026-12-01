{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: stdio_lifetime_test
notes:
  - this checks retained state after a service ignores cancellation
---
}
unit Stdio.Lifetime.Test;
{$mode delphi}{$H+}
interface
uses fpcunit, testregistry;
type
  TStdioLifetimeTests = class(TTestCase)
  published
    procedure WorkerRetainsStateAfterDrainTimeout;
  end;
implementation
uses Classes, SysUtils, Core.TestDoubles, Mcp.FakeServices, Opc.Core.Interfaces,
  Opc.Mcp.Dispatcher, Opc.Transport.Stdio;
procedure TStdioLifetimeTests.WorkerRetainsStateAfterDrainTimeout;
const Request = '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":'+
  '{"name":"search","arguments":{"index":"manual","query":"x"},'+
  '"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28",'+
  '"io.modelcontextprotocol/clientCapabilities":{}}}}'+#10;
var Files: TTemporaryArtifact; Input, Output: TFileStream; Service: TMcpFixtureServices;
  Search: IRetrievalService; Docs: IDocumentService; Dispatcher: TMcpDispatcher;
  Options: TStdioOptions; Before: LongInt; Started: QWord; InputPath, OutputPath: string;
begin
  Before := InterlockedCompareExchange(FixtureServicesDestroyed,0,0);
  Files := TTemporaryArtifact.Create;
  try
    InputPath := Files.WriteUtf8('input.jsonl',Request);
    OutputPath := Files.WriteUtf8('output.jsonl','');
    Input := TFileStream.Create(InputPath,fmOpenRead);
    Output := TFileStream.Create(OutputPath,fmOpenWrite);
    try
      Service := TMcpFixtureServices.Create('test/fixtures/contracts/protocol/2025-11-25.json');
      Service.IgnoreCancellationMilliseconds := 1200;
      Search := Service; Docs := Service;
      Dispatcher := TMcpDispatcher.Create(Search,Docs);
      Search := nil; Docs := nil;
      Options := TStdioOptions.Defaults; Options.DrainMilliseconds := 100;
      Started := GetTickCount64;
      AssertEquals(124,ServeStdio(Dispatcher,nil,Options,Input.Handle,Output.Handle));
      AssertTrue(GetTickCount64-Started<1100);
      AssertEquals(Before,InterlockedCompareExchange(FixtureServicesDestroyed,0,0));
      while (InterlockedCompareExchange(FixtureServicesDestroyed,0,0)=Before) and
            (GetTickCount64-Started<4000) do Sleep(10);
      AssertEquals(Before+1,InterlockedCompareExchange(FixtureServicesDestroyed,0,0));
      AssertEquals(Int64(0),Output.Size);
    finally Output.Free; Input.Free; end;
  finally Files.Free; end;
end;
initialization
  RegisterTest(TStdioLifetimeTests);
end.
