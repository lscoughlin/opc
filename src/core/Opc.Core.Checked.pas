{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: checked_arithmetic
notes:
  - this checks byte and row size arithmetic before allocation
---
}
unit Opc.Core.Checked;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  Opc.Core.Errors;

function TryAddUInt64(A, B: QWord; out AValue: QWord): Boolean;
function TryMultiplyUInt64(A, B: QWord; out AValue: QWord): Boolean;
function CheckedAddUInt64(A, B: QWord; const AContext: string): QWord;
function CheckedMultiplyUInt64(A, B: QWord; const AContext: string): QWord;
function CheckedVectorBytes(ARows, ADimensions, ABytesPerValue: QWord): QWord;

implementation

function TryAddUInt64(A, B: QWord; out AValue: QWord): Boolean;
begin
  Result := A <= High(QWord) - B;
  if Result then AValue := A + B else AValue := 0;
end;

function TryMultiplyUInt64(A, B: QWord; out AValue: QWord): Boolean;
begin
  Result := (A = 0) or (B <= High(QWord) div A);
  if Result then AValue := A * B else AValue := 0;
end;

function CheckedAddUInt64(A, B: QWord; const AContext: string): QWord;
begin
  if not TryAddUInt64(A, B, Result) then
    raise EOpcCoreError.Create(cekArithmeticOverflow, AContext + ' exceeds UInt64');
end;

function CheckedMultiplyUInt64(A, B: QWord; const AContext: string): QWord;
begin
  if not TryMultiplyUInt64(A, B, Result) then
    raise EOpcCoreError.Create(cekArithmeticOverflow, AContext + ' exceeds UInt64');
end;

function CheckedVectorBytes(ARows, ADimensions, ABytesPerValue: QWord): QWord;
begin
  Result := CheckedMultiplyUInt64(ARows, ADimensions, 'Vector element count');
  Result := CheckedMultiplyUInt64(Result, ABytesPerValue, 'Vector byte count');
end;

end.
