{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: json_tests
notes:
  - this tests strict JSON parsing, immutable values, and canonical encoding
---
}
unit Core.Json.Test;

{$mode delphi}{$H+}
{$codepage utf8}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  fpcunit, testregistry;

type
  TJsonCoreTests = class(TTestCase)
  private
    procedure AssertInvalidJson(const AText: UTF8String);
  published
    procedure TestCanonicalUtf16PropertyOrdering;
    procedure TestStrictSurrogateHandling;
    procedure TestRejectMalformedAndAmbiguousJson;
    procedure TestJsonInterfaceOwnsImmutableData;
    procedure TestCanonicalManifestNumberRules;
    procedure TestMeasuredSizeUsesWireEscaping;
  end;

implementation

uses
  SysUtils, fpjson, Opc.Core.Errors, Opc.Core.Json, Opc.Core.Json.Writer;

procedure TJsonCoreTests.AssertInvalidJson(const AText: UTF8String);
var
  Raised: Boolean;
  Value: IOpcJsonValue;
begin
  Raised := False;
  try
    Value := ParseOpcJson(AText);
    Value := nil;
  except
    on E: EOpcCoreError do Raised := E.Kind = cekInvalidJson;
  end;
  AssertTrue('Invalid JSON must fail closed: ' + string(AText), Raised);
end;

procedure TJsonCoreTests.TestCanonicalUtf16PropertyOrdering;
var
  Value: IOpcJsonValue;
begin
  Value := ParseOpcJson('{"":1,"𐀀":2}');
  AssertEquals('{"𐀀":2,"":1}', string(Value.ToCanonicalUtf8));
  AssertTrue('Parsed JSON object is identified as an object', Value.IsObject);
end;

procedure TJsonCoreTests.TestStrictSurrogateHandling;
var
  Value: IOpcJsonValue;
  Canonical: UTF8String;
begin
  Value := ParseOpcJson('"\uD83D\uDE00"');
  Canonical := Value.ToCanonicalUtf8;
  AssertEquals(6, Length(Canonical));
  AssertEquals(Ord('"'), Ord(Canonical[1]));
  AssertEquals($F0, Ord(Canonical[2]));
  AssertEquals($9F, Ord(Canonical[3]));
  AssertEquals($98, Ord(Canonical[4]));
  AssertEquals($80, Ord(Canonical[5]));
  AssertEquals(Ord('"'), Ord(Canonical[6]));
  AssertInvalidJson('"\uD800"');
  AssertInvalidJson('"\uDC00"');
  AssertInvalidJson('"\uD800\u0041"');
end;

procedure TJsonCoreTests.TestRejectMalformedAndAmbiguousJson;
begin
  AssertInvalidJson('{"x":1,"x":2}');
  AssertInvalidJson('{"a":1,"\u0061":2}');
  AssertInvalidJson('{} trailing');
  AssertInvalidJson('{}{}');
  AssertInvalidJson('NaN');
  AssertInvalidJson('Infinity');
  AssertInvalidJson('-Infinity');
  AssertInvalidJson('1e999');
  AssertInvalidJson('01');
  AssertInvalidJson('1.');
  AssertInvalidJson('1e');
  AssertInvalidJson('[1,]');
  AssertInvalidJson('{x:1}');
  AssertInvalidJson('"line' + #10 + 'break"');
end;

procedure TJsonCoreTests.TestJsonInterfaceOwnsImmutableData;
var
  Value: IOpcJsonValue;
  Clone: TJSONData;
begin
  Value := ParseOpcJson('{"key":"original"}');
  Clone := Value.CloneData;
  try
    TJSONObject(Clone).Strings['key'] := 'changed';
    AssertEquals('{"key":"original"}', string(Value.ToCanonicalUtf8));
    AssertEquals('{"key":"changed"}', string(CanonicalJsonUtf8(Clone)));
  finally
    Clone.Free;
  end;
end;

procedure TJsonCoreTests.TestCanonicalManifestNumberRules;
var
  Value: IOpcJsonValue;
  Raised: Boolean;
begin
  Value := ParseOpcJson('{"n":9007199254740991}');
  AssertEquals('{"n":9007199254740991}', string(Value.ToCanonicalUtf8));
  Value := ParseOpcJson('{"n":9007199254740992}');
  Raised := False;
  try
    Value.ToCanonicalUtf8;
  except
    on E: EOpcCoreError do Raised := E.Kind = cekUnsupportedCanonicalValue;
  end;
  AssertTrue('Unsafe integers cannot enter canonical identity', Raised);
  Value := ParseOpcJson('{"n":1.5}');
  Raised := False;
  try
    Value.ToCanonicalUtf8;
  except
    on E: EOpcCoreError do Raised := E.Kind = cekUnsupportedCanonicalValue;
  end;
  AssertTrue('Manifest identity rejects floating-point values', Raised);
end;

procedure TJsonCoreTests.TestMeasuredSizeUsesWireEscaping;
var
  Value: TJSONObject;
  Encoded: UTF8String;
  Measured: QWord;
  Raised: Boolean;
begin
  Value := TJSONObject.Create;
  try
    Value.Add('line', 'a'#10'b'#9'c'#0'"' + UTF8String('café'));
    Encoded := BoundedJson(Value, 1024);
    Measured := JsonEncodedSize(Value, 1024);
    AssertEquals(QWord(Length(Encoded)), Measured);
    AssertTrue('newline uses the same six-byte escape as protocol output',
      Pos('\u000a', string(Encoded)) > 0);
    AssertEquals(Measured, JsonEncodedSize(Value, SizeInt(Measured)));
    Raised := False;
    try
      JsonEncodedSize(Value, SizeInt(Measured) - 1);
    except
      on E: EOpcServiceError do Raised := E.Code = secResponseTooLarge;
    end;
    AssertTrue('counting rejects an output one byte over its limit', Raised);
  finally
    Value.Free;
  end;
end;

initialization
  RegisterTest(TJsonCoreTests);

end.
