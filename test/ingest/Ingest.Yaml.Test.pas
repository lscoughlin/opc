{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: yaml_ingest_tests
notes:
  - this checks the frozen YAML 1.2 JSON-compatible subset
---
}
unit Ingest.Yaml.Test;

{$mode delphi}{$H+}

interface

uses
  fpcunit, testregistry;

type
  TYamlIngestTests = class(TTestCase)
  published
    procedure TestCoreScalarsAndTimestampString;
    procedure TestNestedAndAliases;
    procedure TestRejectsDuplicateAndNonStringKeys;
    procedure TestRejectsTagsAndExtraDocuments;
    procedure TestRejectsAliasCyclesAndLimits;
    procedure TestDepthAndExpandedValueBounds;
    procedure TestFrontMatterStates;
    procedure TestYamlFixtureCorpus;
  end;

implementation

uses
  Classes, SysUtils, fpjson, Opc.Core.Json, Opc.Core.Errors, Opc.Core.Types,
  Opc.Ingest.Yaml, Opc.Ingest.FrontMatter;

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

procedure RequireInvalidYaml(const AText: UTF8String);
var
  Value: IOpcJsonValue;
begin
  Value := nil;
  try
    Value := ParseYamlMapping(AText);
  except
    on E: EOpcCoreError do Exit;
  end;
  Value := nil;
  raise Exception.Create('invalid YAML input was accepted');
end;

procedure TYamlIngestTests.TestCoreScalarsAndTimestampString;
var
  Value: IOpcJsonValue;
  JsonText: UTF8String;
  Data: TJSONData;
  EmptyObject: TJSONData;
begin
  Value := ParseYamlMapping(
    'enabled: true'#10 +
    'number: 42'#10 +
    'hex: 0x2a'#10 +
    'float: 1.25'#10 +
    'quoted: "true"'#10 +
    'date: 2026-10-27'#10 +
    'explicit: !!str 2026-10-27'#10 +
    'empty: {}'#10);
  JsonText := Value.ToJsonUtf8;
  AssertTrue('Boolean stays Boolean', Pos('"enabled" : true', JsonText) > 0);
  AssertTrue('hexadecimal integer becomes decimal JSON', Pos('"hex" : 42', JsonText) > 0);
  AssertTrue('quoted Boolean stays string', Pos('"quoted" : "true"', JsonText) > 0);
  AssertTrue('date-like plain scalar stays string', Pos('"date" : "2026-10-27"', JsonText) > 0);
  Data := Value.CloneData;
  try
    EmptyObject := TJSONObject(Data).Find('empty');
    AssertNotNull('empty mapping exists', EmptyObject);
    AssertEquals('empty mapping remains an object', Ord(jtObject), Ord(EmptyObject.JSONType));
    AssertEquals('empty mapping has no members', 0, TJSONObject(EmptyObject).Count);
  finally
    Data.Free;
  end;
end;

procedure TYamlIngestTests.TestNestedAndAliases;
var
  Value: IOpcJsonValue;
  JsonText: UTF8String;
begin
  Value := ParseYamlMapping(
    'base: &base {name: Ada}'#10 +
    'left: *base'#10 +
    'right: *base'#10);
  JsonText := Value.ToJsonUtf8;
  if Pos('"left" : { "name" : "Ada" }', JsonText) = 0 then Fail(string(JsonText));
  AssertTrue('second alias value expands',
    Pos('"right" : { "name" : "Ada" }', JsonText) > 0);
end;

procedure TYamlIngestTests.TestRejectsDuplicateAndNonStringKeys;
begin
  RequireInvalidYaml('key: one'#10'key: two'#10);
  RequireInvalidYaml('true: value'#10);
end;

procedure TYamlIngestTests.TestRejectsTagsAndExtraDocuments;
begin
  RequireInvalidYaml('date: !!timestamp 2026-10-27'#10);
  RequireInvalidYaml('value: !!custom x'#10);
  RequireInvalidYaml('date: .nan'#10);
  RequireInvalidYaml('date: !!float not-a-number'#10);
  RequireInvalidYaml('value: one'#10'---'#10'value: two'#10);
end;

procedure TYamlIngestTests.TestRejectsAliasCyclesAndLimits;
begin
  RequireInvalidYaml('cycle: &cycle [*cycle]'#10);
  RequireInvalidYaml('[one]'#10);
end;

procedure TYamlIngestTests.TestDepthAndExpandedValueBounds;
var
  Value: IOpcJsonValue;
  Text: UTF8String;
  LargeScalar: UTF8String;
  I, Position: SizeInt;
begin
  Text := 'value: ';
  for I := 1 to 63 do Text := Text + '[';
  Text := Text + '1';
  for I := 1 to 63 do Text := Text + ']';
  Value := ParseYamlMapping(Text);
  AssertTrue('depth 64 is valid', Value.IsObject);
  Text := 'value: ';
  for I := 1 to 64 do Text := Text + '[';
  Text := Text + '1';
  for I := 1 to 64 do Text := Text + ']';
  RequireInvalidYaml(Text);
  Text := 'values: [';
  SetLength(Text, Length(Text) + 200000);
  Position := Length('values: [') + 1;
  for I := 1 to 100000 do begin
    Text[Position] := '0';
    Inc(Position);
    if I < 100000 then begin
      Text[Position] := ',';
      Inc(Position);
    end;
  end;
  Text[Position] := ']';
  RequireInvalidYaml(Text);
  LargeScalar := StringOfChar('a', 3 * 1024 * 1024);
  Text := 'base: &large "' + LargeScalar + '"'#10 +
    'copies: [*large, *large, *large]'#10;
  RequireInvalidYaml(Text);
end;

procedure TYamlIngestTests.TestFrontMatterStates;
var
  Status: TOpcFrontMatterStatus;
  FrontMatter: IOpcJsonValue;
  Body: UTF8String;
  Diagnostic: TOpcOptionalString;
begin
  ParseDocumentFrontMatter('body'#10, Status, FrontMatter, Body, Diagnostic);
  AssertTrue('front matter is absent', Status = fmsAbsent);
  AssertTrue('absent state has no JSON value', FrontMatter = nil);
  AssertEquals('absent state keeps the body', 'body'#10, string(Body));
  ParseDocumentFrontMatter('---'#10' '#9#10'---'#10'body'#10,
    Status, FrontMatter, Body, Diagnostic);
  AssertTrue('blank front matter is a present empty mapping', Status = fmsPresent);
  AssertEquals('blank front matter value is an empty object', '{}',
    string(FrontMatter.ToJsonUtf8));
  ParseDocumentFrontMatter('---'#10'{}'#10'---'#10'body'#10,
    Status, FrontMatter, Body, Diagnostic);
  AssertTrue('empty mapping is present', Status = fmsPresent);
  AssertEquals('valid empty mapping has empty object JSON', '{}',
    string(FrontMatter.ToJsonUtf8));
  AssertEquals('body follows closing delimiter', 'body'#10, string(Body));
  ParseDocumentFrontMatter('---'#10'value: !!custom x'#10'---'#10'body'#10,
    Status, FrontMatter, Body, Diagnostic);
  AssertTrue('invalid front matter is distinct', Status = fmsInvalid);
  AssertTrue('invalid state has no JSON value', FrontMatter = nil);
  AssertTrue('invalid state has a diagnostic', Diagnostic.HasValue);
  ParseDocumentFrontMatter('---'#10'null'#10'---'#10'body'#10,
    Status, FrontMatter, Body, Diagnostic);
  AssertTrue('explicit null is not a mapping', Status = fmsInvalid);
  AssertTrue('explicit null has no JSON object', FrontMatter = nil);
end;

procedure TYamlIngestTests.TestYamlFixtureCorpus;
var
  Search: TSearchRec;
  Path: string;
  Value: IOpcJsonValue;
  FindResult: LongInt;
begin
  FindResult := FindFirst('test/fixtures/yaml/valid/*.yaml', faAnyFile, Search);
  AssertEquals('valid fixture directory is available', 0, FindResult);
  try
    repeat
      Path := 'test/fixtures/yaml/valid/' + Search.Name;
      Value := ParseYamlMapping(ReadUtf8File(Path));
      AssertTrue('valid fixture root is a mapping: ' + Search.Name, Value.IsObject);
    until FindNext(Search) <> 0;
  finally
    FindClose(Search);
  end;
  FindResult := FindFirst('test/fixtures/yaml/invalid/*.yaml', faAnyFile, Search);
  AssertEquals('invalid fixture directory is available', 0, FindResult);
  try
    repeat
      Path := 'test/fixtures/yaml/invalid/' + Search.Name;
      try
        Value := ParseYamlMapping(ReadUtf8File(Path));
      except
        on E: EOpcCoreError do begin
          Value := nil;
          Continue;
        end;
      end;
      Fail('invalid YAML fixture was accepted: ' + Search.Name);
    until FindNext(Search) <> 0;
  finally
    FindClose(Search);
  end;
end;

initialization
  RegisterTest(TYamlIngestTests);

end.
