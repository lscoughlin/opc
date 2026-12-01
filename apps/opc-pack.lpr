{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: opc_pack
notes:
  - this is the command line entry point for the offline bundle builder
---
}
program opc_pack;

{$mode delphi}{$H+}

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  Opc.Pack.CLI;

begin
  Halt(RunPackCLI);
end.
