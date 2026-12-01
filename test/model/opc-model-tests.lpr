{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: real_model_test_runner
notes:
  - this opt-in runner loads only pre-staged local model assets
---
}
program opc_model_tests;

{$mode delphi}{$H+}

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  Classes,
  Consoletestrunner,
  Embed.RealModel.Test;

var
  Runner: TTestRunner;
begin
  Runner := TTestRunner.Create(nil);
  try
    Runner.Initialize;
    Runner.Title := 'OPC real model tests';
    Runner.Run;
  finally
    Runner.Free;
  end;
end.
