{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: utf8_tests
notes:
  - this tests strict UTF-8 validation and UTF-16 key ordering units
---
}
unit Core.Utf8.Test;

{$mode delphi}{$H+}
{$codepage utf8}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  fpcunit, testregistry;

type
  TUtf8CoreTests = class(TTestCase)
  published
    procedure TestValidUtf8CountsCodePoints;
    procedure TestUtf16UnitsForSupplementaryCharacters;
    procedure TestInvalidUtf8Forms;
  end;

implementation

uses
  SysUtils, Opc.Core.Errors, Opc.Core.Utf8;

procedure TUtf8CoreTests.TestValidUtf8CountsCodePoints;
begin
  AssertTrue(IsValidUtf8(UTF8String('plain ASCII')));
  AssertEquals('4', UIntToStr(Utf8CodePointCount(UTF8String('café'))));
  AssertEquals('2', UIntToStr(Utf8CodePointCount(UTF8String('é😀'))));
end;

procedure TUtf8CoreTests.TestUtf16UnitsForSupplementaryCharacters;
var
  Units: TUInt16Array;
begin
  Units := Utf8ToUtf16Units(UTF8String('A😀'));
  AssertEquals(3, Length(Units));
  AssertEquals($0041, Units[0]);
  AssertEquals($D83D, Units[1]);
  AssertEquals($DE00, Units[2]);
end;

procedure TUtf8CoreTests.TestInvalidUtf8Forms;
var
  Invalid: array[0..4] of UTF8String;
  I: SizeInt;
begin
  Invalid[0] := UTF8String(#$C0#$AF);             { overlong slash }
  Invalid[1] := UTF8String(#$80);                { isolated continuation }
  Invalid[2] := UTF8String(#$ED#$A0#$80);        { encoded surrogate }
  Invalid[3] := UTF8String(#$F4#$90#$80#$80);    { above U+10FFFF }
  Invalid[4] := UTF8String(#$E2#$82);             { truncated sequence }
  for I := Low(Invalid) to High(Invalid) do begin
    AssertFalse('Invalid UTF-8 must fail validation', IsValidUtf8(Invalid[I]));
    try
      RequireValidUtf8(Invalid[I], 'fixture');
      Fail('Invalid UTF-8 must raise a typed error');
    except
      on E: EOpcCoreError do AssertEquals(Ord(cekInvalidUtf8), Ord(E.Kind));
    end;
  end;
end;

initialization
  RegisterTest(TUtf8CoreTests);

end.
