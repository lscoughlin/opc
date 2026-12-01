{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: opc_mcp
notes:
  - this is the command line entry point for the MCP service
---
}
program opc_mcp;

{$mode delphi}{$H+}

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  Opc.Core.Types, Opc.Runtime.Application;
var
  Arguments: TOpcStringArray;
  I, Status: Integer;
begin
  SetLength(Arguments,ParamCount);
  for I := 1 to ParamCount do Arguments[I-1] := UTF8String(ParamStr(I));
  Status := RunRuntimeApplication(Arguments);
  Arguments := nil;
  Halt(Status);
end.
