{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: stdio_process_fixture
notes:
  - this test executable injects typed fixture services
---
}
program opc_stdio_fixture;
{$mode delphi}{$H+}
uses cthreads, Classes, SysUtils, Opc.Core.Interfaces, Opc.Mcp.Dispatcher,
  Opc.Transport.Stdio, Mcp.FakeServices;
var Service: TMcpFixtureServices; Search: IRetrievalService; Docs: IDocumentService;
  Dispatcher: TMcpDispatcher; Options: TStdioOptions; I, Status: Integer;
begin
  Service := TMcpFixtureServices.Create('test/fixtures/contracts/protocol/2025-11-25.json');
  Search := Service; Docs := Service;
  Options := TStdioOptions.Defaults;
  for I := 1 to ParamCount do begin
    if ParamStr(I)='--wait' then Service.WaitForCancellation := True
    else if ParamStr(I)='--large' then Service.LargeText := StringOfChar('x',2000000)
    else if ParamStr(I)='--short' then begin Options.DrainMilliseconds := 100; Options.WriteStallMilliseconds := 100; end
    else if ParamStr(I)='--one-worker' then Options.MaximumWorkers := 1
    else if ParamStr(I)='--small-frame' then Options.MaximumFrameBytes := 256
    else begin WriteLn(StdErr,'Unknown fixture option'); Halt(64); end;
  end;
  Dispatcher := TMcpDispatcher.Create(Search,Docs);
  Status := ServeStdio(Dispatcher,nil,Options);
  Search := nil; Docs := nil;
  Halt(Status);
end.
