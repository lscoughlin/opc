{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: native_runtime_configuration_tests
notes:
  - generated configuration is accepted by the service configuration parser
---
}
unit Pack.RuntimeConfig.Test;
{$mode delphi}{$H+}
interface
uses fpcunit, testregistry;
type
  TPackRuntimeConfigTests = class(TTestCase)
  published
    procedure VerifiedIdentityAndModelMappingRoundTrip;
    procedure TextOnlyNeedsNoModelMapping;
    procedure RejectInvalidOptions;
    procedure UnicodeAndControlCharactersRoundTrip;
  end;
implementation
uses SysUtils, Opc.Core.Types, Opc.Core.Errors, Opc.Runtime.Config,
  Opc.Pack.RuntimeConfig;
function Manifest: TBundleManifestData;
begin
  Result := Default(TBundleManifestData);
  Result.IndexName := 'manual'; Result.BundleDigest := StringOfChar('a',64);
  Result.Embedding.ModelSha256 := StringOfChar('b',64);
  Result.Embedding.TokenizerSha256 := StringOfChar('c',64);
end;
procedure TPackRuntimeConfigTests.VerifiedIdentityAndModelMappingRoundTrip;
var Config: TRuntimeConfig;
begin
  Config := ParseRuntimeConfig(StdioRuntimeConfig(Manifest,
    'bundle with "quotes"','model directory',False,4),'/unrelated');
  AssertEquals('manual',string(Config.Indexes[0].Name));
  AssertEquals(StringOfChar('a',64),string(Config.Indexes[0].ExpectedBundleDigest));
  AssertEquals(ExpandFileName('bundle with "quotes"'),string(Config.Indexes[0].BundleDirectory));
  AssertEquals(ExpandFileName('model directory'),string(Config.Models[0].Directory));
  AssertEquals(StringOfChar('b',64),string(Config.Models[0].ModelSha256));
  AssertEquals(StringOfChar('c',64),string(Config.Models[0].TokenizerSha256));
  AssertEquals(4,Int64(Config.Limits.MaxInferenceInFlight));
  AssertTrue(Config.SemanticReadiness=rsrRequired);
  AssertTrue(Config.Transport=rtStdio);
end;
procedure TPackRuntimeConfigTests.TextOnlyNeedsNoModelMapping;
var Config: TRuntimeConfig;
begin
  Config := ParseRuntimeConfig(StdioRuntimeConfig(Manifest,'bundle','',True),'/unrelated');
  AssertEquals(0,Length(Config.Models));
  AssertTrue(Config.SemanticReadiness=rsrTextOnlyAllowed);
end;
procedure TPackRuntimeConfigTests.UnicodeAndControlCharactersRoundTrip;
var Config: TRuntimeConfig; Data: TBundleManifestData; Path: UTF8String;
begin
  Data := Manifest;
  Path := 'bundle "quoted" '+#$C3#$BC+#10+#9+#1+'\path';
  Config := ParseRuntimeConfig(StdioRuntimeConfig(Data,Path,'models',False),'/unrelated');
  AssertEquals(string(Data.IndexName),string(Config.Indexes[0].Name));
  AssertEquals(ExpandFileName(string(Path)),string(Config.Indexes[0].BundleDirectory));
end;
procedure TPackRuntimeConfigTests.RejectInvalidOptions;
  procedure Invalid(const BundlePath, ModelPath: UTF8String; TextOnly: Boolean; Limit: Integer);
  var Failed: Boolean;
  begin
    Failed := False;
    try StdioRuntimeConfig(Manifest,BundlePath,ModelPath,TextOnly,Limit);
    except on E: EOpcCoreError do Failed := True end;
    AssertTrue('Invalid configuration options must fail',Failed);
  end;
begin
  Invalid('','models',False,2);
  Invalid('bundle','',False,2);
  Invalid('bundle','models',True,2);
  Invalid('bundle','models',False,0);
  Invalid('bundle','models',False,1025);
  Invalid('bundle'+#0,'models',False,2);
end;
initialization
  RegisterTest(TPackRuntimeConfigTests);
end.
