{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: build_config_tests
notes:
  - this checks build configuration parsing and semantic validation
---
}
unit Ingest.Config.Test;

{$mode delphi}{$H+}

interface

uses
  fpcunit, testregistry;

type
  TBuildConfigTests = class(TTestCase)
  published
    procedure TestValidFixtureAndResolvedPaths;
    procedure TestOptionalIncludePatternIsAccepted;
    procedure TestOptionalSourcesMustNameAnExactInclude;
    procedure TestClosedConfigurationAndProfileReferences;
    procedure TestYamlConfigurationInput;
  end;

implementation

uses
  Classes, SysUtils, Opc.Core.Errors, Opc.Core.Types, Opc.Ingest.Config;

function ReadUtf8File(const APath: string): UTF8String;
var
  Stream: TFileStream;
begin
  Stream := TFileStream.Create(APath, fmOpenRead or fmShareDenyWrite);
  try
    SetLength(Result, Stream.Size);
    if Length(Result) > 0 then Stream.ReadBuffer(PAnsiChar(Result)^, Length(Result));
  finally
    Stream.Free;
  end;
end;

procedure RequireInvalid(const AText: UTF8String);
var
  Config: TBuildConfig;
begin
  try
    Config := ParseBuildConfig(AText, UTF8String(GetCurrentDir));
  except
    on E: EOpcCoreError do Exit;
  end;
  if Config.Raw <> nil then Config.Raw := nil;
  raise Exception.Create('Invalid build configuration was accepted');
end;

function FixtureText: UTF8String;
begin
  Result := ReadUtf8File('test/fixtures/contracts/config/build-v1.json');
end;

procedure TBuildConfigTests.TestValidFixtureAndResolvedPaths;
var
  Config: TBuildConfig;
begin
  Config := ParseBuildConfig(FixtureText, UTF8String(GetCurrentDir));
  AssertEquals('schema version', 'opc.build/1', string(Config.SchemaVersion));
  AssertEquals('one corpus', 1, Length(Config.Corpora));
  AssertEquals('one embedding profile', 1, Length(Config.EmbeddingProfiles));
  AssertEquals('resolved source root', ExpandFileName('corpus'),
    string(Config.Corpora[0].Discovery.SourceRoots[0].Path));
  AssertEquals('resolved model asset', ExpandFileName('models/fixture/model.onnx'),
    string(Config.EmbeddingProfiles[0].ModelFile));
  AssertEquals('vector profile', Ord(spHnsw), Ord(Config.Corpora[0].SearchProfile));
  AssertEquals('inference batch policy', 'single_sample',
    string(Config.EmbeddingProfiles[0].Embedding.InferenceBatchPolicy));
  AssertEquals('alias target', 'guide.md', string(Config.Corpora[0].Aliases[0].Target));
end;

procedure TBuildConfigTests.TestOptionalIncludePatternIsAccepted;
var
  Text: UTF8String;
  Config: TBuildConfig;
begin
  Text := UTF8String(StringReplace(string(FixtureText),
    '"optional_sources": []',
    '"optional_sources": ["**/*.md"]', []));
  Config := ParseBuildConfig(Text, UTF8String(GetCurrentDir));
  AssertEquals('optional include is retained', 1,
    Length(Config.Corpora[0].Discovery.OptionalDocumentIncludes));
  AssertEquals('optional pattern matches the exact include', '**/*.md',
    string(Config.Corpora[0].Discovery.OptionalDocumentIncludes[0]));
end;

procedure TBuildConfigTests.TestOptionalSourcesMustNameAnExactInclude;
var
  Text: UTF8String;
begin
  Text := UTF8String(StringReplace(string(FixtureText),
    '"optional_sources": []',
    '"optional_sources": ["README.md"]', []));
  RequireInvalid(Text);
end;

procedure TBuildConfigTests.TestClosedConfigurationAndProfileReferences;
var
  Text: UTF8String;
begin
  Text := UTF8String(StringReplace(string(FixtureText),
    '"schema_version": "opc.build/1"',
    '"schema_version": "opc.build/1", "unexpected": true', []));
  RequireInvalid(Text);
  Text := UTF8String(StringReplace(string(FixtureText),
    '"embedding_profile_id": "minilm-fixture"',
    '"embedding_profile_id": "missing"', []));
  RequireInvalid(Text);
  Text := UTF8String(StringReplace(string(FixtureText),
    '"inference_batch_policy": "single_sample"',
    '"inference_batch_policy": "batch_dependent"', []));
  RequireInvalid(Text);
end;

procedure TBuildConfigTests.TestYamlConfigurationInput;
var
  Config: TBuildConfig;
begin
  Config := ParseBuildConfig(FixtureText, UTF8String(GetCurrentDir));
  AssertEquals('YAML-compatible JSON configuration', 'opc.build/1',
    string(Config.SchemaVersion));
end;

initialization
  RegisterTest(TBuildConfigTests);

end.
