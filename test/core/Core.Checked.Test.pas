{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: checked_arithmetic_tests
notes:
  - this tests overflow-safe byte and vector size calculations
---
}
unit Core.Checked.Test;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  fpcunit, testregistry;

type
  TCheckedCoreTests = class(TTestCase)
  published
    procedure TestAddAndMultiply;
    procedure TestOverflowIsReported;
    procedure TestVectorByteCount;
  end;

implementation

uses
  SysUtils, Opc.Core.Checked, Opc.Core.Errors;

procedure TCheckedCoreTests.TestAddAndMultiply;
var
  Value: QWord;
begin
  AssertTrue('Add must fit', TryAddUInt64(40, 2, Value));
  AssertEquals('42', UIntToStr(Value));
  AssertTrue('Multiply must fit', TryMultiplyUInt64(6, 7, Value));
  AssertEquals('42', UIntToStr(Value));
  AssertTrue('Zero multiplication must fit', TryMultiplyUInt64(High(QWord), 0, Value));
  AssertEquals('0', UIntToStr(Value));
end;

procedure TCheckedCoreTests.TestOverflowIsReported;
var
  Value: QWord;
  Raised: Boolean;
begin
  AssertFalse('Addition overflow must fail', TryAddUInt64(High(QWord), 1, Value));
  AssertFalse('Multiplication overflow must fail', TryMultiplyUInt64(High(QWord), 2, Value));
  Raised := False;
  try
    CheckedAddUInt64(High(QWord), 1, 'test size');
  except
    on E: EOpcCoreError do Raised := E.Kind = cekArithmeticOverflow;
  end;
  AssertTrue('Checked addition must raise a typed overflow', Raised);
end;

procedure TCheckedCoreTests.TestVectorByteCount;
begin
  AssertEquals('153600000', UIntToStr(CheckedVectorBytes(100000, 384, 4)));
  try
    CheckedVectorBytes(High(QWord), 384, 4);
    Fail('Vector size overflow must raise');
  except
    on E: EOpcCoreError do AssertEquals(Ord(cekArithmeticOverflow), Ord(E.Kind));
  end;
end;

initialization
  RegisterTest(TCheckedCoreTests);

end.
