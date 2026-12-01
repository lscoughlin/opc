{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: runtime_configuration_tests
notes:
  - this tests strict version 1 runtime configuration parsing
---
}
unit Runtime.Config.Test;

{$mode delphi}{$H+}

interface

uses fpcunit, testregistry;

type
  TRuntimeConfigTests = class(TTestCase)
  published
    procedure TestRuntimeFixtureAndResolvedMappings;
    procedure TestLoadResolvesPathsFromConfigFile;
    procedure TestHttpMutualTlsAndOriginAllowList;
    procedure TestUnknownDuplicateAndWrongTypeFields;
    procedure TestFixedLimitsAndDetachedQueueMinimum;
    procedure TestDuplicateIndexesAndModelMappings;
    procedure TestReadinessAndTrustedIngressRequirements;
    procedure TestInvalidOriginAndCidr;
    procedure TestOperationalHttpAndTransportBounds;
    procedure TestUriParserEdgeCasesAndPublicValidation;
    procedure TestConfigurationByteLimit;
    procedure TestAtLeastOneIndexMustBeAllowed;
    procedure TestMutualTlsRequiresAllowedIdentity;
    procedure TestMutualTlsIdentitiesMustBeUris;
  end;

implementation

uses SysUtils, Classes, Opc.Core.Errors, Opc.Runtime.Config;

function ReadText(const APath:string):UTF8String;
var F:TFileStream; B:TBytes;
begin
  F:=TFileStream.Create(APath,fmOpenRead or fmShareDenyNone);
  try
    SetLength(B,F.Size); if Length(B)>0 then F.ReadBuffer(B[0],Length(B));
    SetLength(Result,Length(B)); if Length(B)>0 then Move(B[0],Result[1],Length(B));
  finally F.Free end;
end;

function Fixture(const AName:string):UTF8String;
begin Result:=ReadText('test/fixtures/contracts/config/'+AName) end;

procedure ExpectInvalid(const AText:UTF8String);
var Failed:Boolean;
begin
  Failed:=False;
  try ParseRuntimeConfig(AText,'/tmp/opc-runtime-config')
  except on E:EOpcCoreError do Failed:=E.Kind=cekInvalidArgument end;
  if not Failed then raise Exception.Create('Invalid runtime configuration was accepted');
end;

procedure TRuntimeConfigTests.TestRuntimeFixtureAndResolvedMappings;
var C:TRuntimeConfig;
begin
  C:=ParseRuntimeConfig(Fixture('runtime-v1.json'),'/srv/opc/config');
  AssertEquals(1,Length(C.Indexes)); AssertEquals('manual',string(C.Indexes[0].Name));
  AssertEquals('/srv/opc/config/knowledge/manual',string(C.Indexes[0].BundleDirectory));
  AssertTrue(C.Indexes[0].Allowed); AssertEquals('Fixture corpus',string(C.Indexes[0].Description.Value));
  AssertEquals(1,Length(C.Models));
  AssertEquals('/srv/opc/config/models/fixture',string(C.Models[0].Directory));
  AssertEquals(0,FindRuntimeModel(C,C.Models[0].ModelSha256,C.Models[0].TokenizerSha256));
  AssertEquals(-1,FindRuntimeModel(C,'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc',C.Models[0].TokenizerSha256));
  AssertEquals(1048576,Int64(C.Limits.MaxInputJsonBytes));
  AssertTrue(C.Transport=rtStdio); AssertTrue(C.SemanticReadiness=rsrRequired);
end;

procedure TRuntimeConfigTests.TestLoadResolvesPathsFromConfigFile;
var C:TRuntimeConfig; F:TFileStream; S:UTF8String; Path:string;
begin
  Path:=GetTempDir(False)+'opc-runtime-config-load.json'; S:=Fixture('runtime-v1.json');
  F:=TFileStream.Create(Path,fmCreate);
  try F.WriteBuffer(S[1],Length(S)) finally F.Free end;
  try
    C:=LoadRuntimeConfig(UTF8String(Path));
    AssertEquals(ExpandFileName(ExtractFileDir(Path)),string(C.ConfigDirectory));
    AssertEquals(IncludeTrailingPathDelimiter(ExpandFileName(ExtractFileDir(Path)))+'knowledge/manual',string(C.Indexes[0].BundleDirectory));
  finally DeleteFile(Path) end;
end;

procedure TRuntimeConfigTests.TestHttpMutualTlsAndOriginAllowList;
var C:TRuntimeConfig;
begin
  C:=ParseRuntimeConfig(Fixture('runtime-http-mtls-v1.json'),'/etc/opc');
  AssertTrue(C.Http.IsConfigured); AssertTrue(C.Http.HasTls);
  AssertEquals(8443,Int64(C.Http.Port)); AssertEquals(32,Int64(C.Http.MaxHandlers));
  AssertEquals(16384,Int64(C.Http.MaxHeaderBytes)); AssertTrue(C.Http.OriginPolicy=ropAllowList);
  AssertEquals('https://agent.example',string(C.Http.AllowedOrigins[0]));
  AssertEquals('/etc/opc/tls/server.crt',string(C.Http.Tls.ServerCertificateFile));
  AssertTrue(C.AccessPolicy.Mode=ramMutualTls);
end;

procedure TRuntimeConfigTests.TestUnknownDuplicateAndWrongTypeFields;
var S:UTF8String;
begin
  S:=Fixture('runtime-v1.json'); S:=Copy(S,1,Length(S)-2)+',"unexpected":true}'; ExpectInvalid(S);
  S:=StringReplace(Fixture('runtime-v1.json'),'"transport": "stdio"','"transport": "stdio", "transport": "http"',[rfReplaceAll]); ExpectInvalid(S);
  S:=StringReplace(Fixture('runtime-v1.json'),'"max_in_flight": 8','"max_in_flight": "8"',[rfReplaceAll]); ExpectInvalid(S);
  S:=StringReplace(Fixture('runtime-v1.json'),'"max_in_flight": 8','"max_in_flight": 8.0',[rfReplaceAll]); ExpectInvalid(S);
end;

procedure TRuntimeConfigTests.TestFixedLimitsAndDetachedQueueMinimum;
var S:UTF8String;
begin
  S:=StringReplace(Fixture('runtime-v1.json'),'"max_query_bytes": 8192','"max_query_bytes": 8191',[rfReplaceAll]); ExpectInvalid(S);
  S:=StringReplace(Fixture('runtime-v1.json'),'"max_sse_queue_bytes": 8388640','"max_sse_queue_bytes": 1000',[rfReplaceAll]); ExpectInvalid(S);
end;

procedure TRuntimeConfigTests.TestDuplicateIndexesAndModelMappings;
var S:UTF8String;
begin
  { Add a duplicate complete index record through the index array. }
  S:=StringReplace(Fixture('runtime-v1.json'),
    '    }' + #10 + '  ],' + #10 + '  "limits"',
    '    },' + #10 + '    {' + #10 + '      "name": "manual",' + #10 +
    '      "bundle_directory": "other",' + #10 +
    '      "expected_bundle_digest": "f66ab011706420db6b071908fbf7ef1d04ab009b2fd9c75356dc9e9fa32ae17e"' + #10 +
    '    }' + #10 + '  ],' + #10 + '  "limits"',[rfReplaceAll]);
  ExpectInvalid(S);
  S:=Fixture('runtime-v1.json');
  S:=StringReplace(S,'    }' + #10 + '  ],' + #10 + '  "schema_version"',
    '    },' + #10 + '    {' + #10 + '      "directory": "models/other",' + #10 +
    '      "model_sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",' + #10 +
    '      "tokenizer_sha256": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"' + #10 +
    '    }' + #10 + '  ],' + #10 + '  "schema_version"',[rfReplaceAll]);
  ExpectInvalid(S);
end;

procedure TRuntimeConfigTests.TestReadinessAndTrustedIngressRequirements;
var S:UTF8String; C:TRuntimeConfig;
begin
  S:=StringReplace(Fixture('runtime-v1.json'),
    '  "models": [' + #10 + '    {' + #10 +
    '      "directory": "models/fixture",' + #10 +
    '      "model_sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",' + #10 +
    '      "tokenizer_sha256": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"' + #10 +
    '    }' + #10 + '  ]', '  "models": []',[rfReplaceAll]);
  ExpectInvalid(S);
  S:=StringReplace(Fixture('runtime-v1.json'),'"mode": "private_network"','"mode": "trusted_ingress"',[rfReplaceAll]);
  ExpectInvalid(S);
  S:=StringReplace(Fixture('runtime-v1.json'),'"mode": "private_network"','"mode": "trusted_ingress", "trusted_ingress_cidrs": ["127.0.0.1/32"], "identity_header": "X-Identity"',[rfReplaceAll]);
  C:=ParseRuntimeConfig(S,'/tmp/opc-runtime-config');
  AssertTrue(C.AccessPolicy.Mode=ramTrustedIngress);
  S:=StringReplace(S,'127.0.0.1/32','2001:db8::/32',[rfReplaceAll]);
  C:=ParseRuntimeConfig(S,'/tmp/opc-runtime-config');
  AssertEquals('2001:db8::/32',string(C.AccessPolicy.TrustedIngressCidrs[0]));
end;

procedure TRuntimeConfigTests.TestInvalidOriginAndCidr;
var S:UTF8String;
begin
  S:=StringReplace(Fixture('runtime-http-mtls-v1.json'),'https://agent.example','https://agent.example/path',[rfReplaceAll]); ExpectInvalid(S);
  S:=StringReplace(Fixture('runtime-v1.json'),'"mode": "private_network"','"mode": "trusted_ingress", "trusted_ingress_cidrs": ["300.0.0.1/99"], "identity_header": "X-Identity"',[rfReplaceAll]); ExpectInvalid(S);
  S:=StringReplace(Fixture('runtime-v1.json'),'"mode": "private_network"','"mode": "trusted_ingress", "trusted_ingress_cidrs": ["127.0.0.1/32"], "identity_header": "Bad Header"',[rfReplaceAll]); ExpectInvalid(S);
end;

procedure TRuntimeConfigTests.TestOperationalHttpAndTransportBounds;
var S:UTF8String;
begin
  S:=StringReplace(Fixture('runtime-http-mtls-v1.json'),'"max_handlers": 32','"max_handlers": 257',[rfReplaceAll]); ExpectInvalid(S);
  S:=StringReplace(Fixture('runtime-http-mtls-v1.json'),'"max_header_bytes": 16384','"max_header_bytes": 1023',[rfReplaceAll]); ExpectInvalid(S);
  S:=StringReplace(Fixture('runtime-http-mtls-v1.json'),'"max_header_bytes": 16384','"max_header_bytes": 65537',[rfReplaceAll]); ExpectInvalid(S);
  S:=StringReplace(Fixture('runtime-v1.json'),'"max_sse_queue_bytes": 8388640','"max_sse_queue_bytes": 134217729',[rfReplaceAll]); ExpectInvalid(S);
  S:=StringReplace(Fixture('runtime-v1.json'),'"request_timeout_ms": 30000','"request_timeout_ms": 3600001',[rfReplaceAll]); ExpectInvalid(S);
  S:=StringReplace(Fixture('runtime-v1.json'),'"shutdown_drain_timeout_ms": 5000','"shutdown_drain_timeout_ms": 60001',[rfReplaceAll]); ExpectInvalid(S);
end;

procedure TRuntimeConfigTests.TestUriParserEdgeCasesAndPublicValidation;
var S:UTF8String; C:TRuntimeConfig; Failed:Boolean;
begin
  S:=StringReplace(Fixture('runtime-http-mtls-v1.json'),'https://agent.example','https://[2001:db8::1]:8443',[rfReplaceAll]);
  C:=ParseRuntimeConfig(S,'/etc/opc');
  AssertEquals('https://[2001:db8::1]:8443',string(C.Http.AllowedOrigins[0]));
  S:=StringReplace(Fixture('runtime-http-mtls-v1.json'),'https://agent.example','https://user@agent.example',[rfReplaceAll]); ExpectInvalid(S);
  S:=StringReplace(Fixture('runtime-http-mtls-v1.json'),'https://agent.example','https://agent.example?',[rfReplaceAll]); ExpectInvalid(S);
  S:=StringReplace(Fixture('runtime-http-mtls-v1.json'),'https://agent.example','https://agent.example:65536',[rfReplaceAll]); ExpectInvalid(S);
  C:=ParseRuntimeConfig(Fixture('runtime-v1.json'),'/etc/opc');
  C.Limits.MaxInFlight:=0; Failed:=False;
  try ValidateRuntimeConfig(C) except on E:EOpcCoreError do Failed:=E.Kind=cekInvalidArgument end;
  AssertTrue('typed configs cannot bypass validation',Failed);
end;

procedure TRuntimeConfigTests.TestConfigurationByteLimit;
var S:UTF8String;
begin
  SetLength(S,1048577); FillChar(S[1],Length(S),Ord(' '));
  ExpectInvalid(S);
end;

procedure TRuntimeConfigTests.TestAtLeastOneIndexMustBeAllowed;
var S:UTF8String;
begin
  S:=StringReplace(Fixture('runtime-v1.json'), '"allowed": true',
    '"allowed": false',[rfReplaceAll]);
  ExpectInvalid(S);
end;

procedure TRuntimeConfigTests.TestMutualTlsRequiresAllowedIdentity;
var S:UTF8String;
begin
  S:=StringReplace(Fixture('runtime-http-mtls-v1.json'),
    '"allowed_identities": ["spiffe://opc/agent/test"]',
    '"allowed_identities": []',[rfReplaceAll]);
  ExpectInvalid(S);
end;

procedure TRuntimeConfigTests.TestMutualTlsIdentitiesMustBeUris;
var S:UTF8String;
begin
  S:=StringReplace(Fixture('runtime-http-mtls-v1.json'),
    'spiffe://opc/agent/test','agent-name',[rfReplaceAll]);
  ExpectInvalid(S);
end;

initialization
  RegisterTest(TRuntimeConfigTests);
end.
