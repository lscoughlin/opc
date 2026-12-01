{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: opc_tests
notes:
  - this runs the registered FPCUnit tests
---
}
program opc_tests;

{$mode delphi}{$H+}

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  Classes,
  Consoletestrunner,
  Build.Config.Test,
  Core.Types.Test,
  Core.Paths.Test,
  Core.Checked.Test,
  Core.Utf8.Test,
  Core.Hash.Test,
  Core.Json.Test,
  Core.Cancellation.Test,
  Core.Interfaces.Test,
  Store.Schema.Test,
  Store.RoundTrip.Test,
  Store.Fts.Test,
  Store.ReadOnly.Test,
  Ingest.Navigation.Test,
  Ingest.Documents.Test,
  Ingest.Config.Test,
  Ingest.Discovery.Test,
  Ingest.Unicode.Test,
  Ingest.Yaml.Test,
  Ingest.Markdown.Test,
  Vector.Matrix.Test,
  Vector.Matrix.Writer.Test,
  Vector.Exact.Test,
  Vector.Ann.Test,
  Embed.WordPiece.Test,
  Embed.Stub.Test,
  Bundle.Manifest.Test,
  Bundle.Verify.Test,
  Pack.Builder.Test,
  Pack.RuntimeConfig.Test,
  Runtime.Config.Test,
  Runtime.Catalog.Test,
  Runtime.Access.Test,
  Retrieval.Ranking.Test,
  Retrieval.Service.Test,
  Retrieval.Documents.Test,
  Mcp.Dispatcher.Test,
  Http.Protocol.Test,
  Http.Handler.Test,
  Stdio.Lifetime.Test;

var
  Runner: TTestRunner;
begin
  Runner := TTestRunner.Create(nil);
  try
    Runner.Initialize;
    Runner.Title := 'OPC test runner';
    Runner.Run;
  finally
    Runner.Free;
  end;
end.
