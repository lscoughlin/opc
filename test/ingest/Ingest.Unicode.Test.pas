{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: unicode_ingest_tests
notes:
  - this checks pinned Unicode normalization and lowercase behavior
---
}
unit Ingest.Unicode.Test;

{$mode delphi}{$H+}

interface

uses
  fpcunit, testregistry;

type
  TUnicodeIngestTests = class(TTestCase)
  published
    procedure TestCanonicalNFC;
    procedure TestCanonicalNFD;
    procedure TestDocumentLineEndingsBeforeNFC;
    procedure TestExplicitLengthPreservesNul;
    procedure TestDefaultFullLowercase;
    procedure TestUnicodeCategoriesAndTokenizerProperties;
    procedure TestTokenizerProjectionMapsUnicodeExpansion;
    procedure TestTokenizerProjectionKeepsExpansionSourceSpan;
    procedure TestTokenizerProjectionCleansAndOrders;
  end;

implementation

uses
  SysUtils, Opc.Text.Unicode;

function RawUtf8(const ABytes: array of Byte): UTF8String;
var
  I: SizeInt;
begin
  SetLength(Result, Length(ABytes));
  for I := 0 to High(ABytes) do Result[I + 1] := AnsiChar(ABytes[I]);
end;

function HexBytes(const AText: UTF8String): string;
var
  I: SizeInt;
begin
  Result := '';
  for I := 1 to Length(AText) do begin
    if Result <> '' then Result := Result + ' ';
    Result := Result + IntToHex(Ord(AText[I]), 2);
  end;
end;

procedure TUnicodeIngestTests.TestCanonicalNFC;
begin
  AssertEquals('e plus acute composes', 'C3 A9',
    HexBytes(NormalizeNFC(RawUtf8([$65, $CC, $81]))));
  AssertEquals('combining marks use canonical order', 'C3 80 CC 95',
    HexBytes(NormalizeNFC(RawUtf8([$41, $CC, $95, $CC, $80]))));
  AssertEquals('Hangul Jamo compose', 'EA B0 81',
    HexBytes(NormalizeNFC(RawUtf8([$E1, $84, $80, $E1, $85, $A1, $E1, $86, $A8]))));
  AssertEquals('composition exclusion remains decomposed', 'CC 88 CC 81',
    HexBytes(NormalizeNFC(RawUtf8([$CD, $84]))));
  AssertEquals('compatibility ligature remains unchanged', 'EF AC 81',
    HexBytes(NormalizeNFC(RawUtf8([$EF, $AC, $81]))));
  AssertEquals('NFC is idempotent', 'C3 A9',
    HexBytes(NormalizeNFC(NormalizeNFC(RawUtf8([$65, $CC, $81])))));
end;

procedure TUnicodeIngestTests.TestCanonicalNFD;
begin
  AssertEquals('NFD decomposes e acute', '65 CC 81',
    HexBytes(NormalizeNFD(RawUtf8([$C3, $A9]))));
end;

procedure TUnicodeIngestTests.TestDocumentLineEndingsBeforeNFC;
begin
  AssertEquals('CRLF and CR become LF before normalization',
    'a'#10'b'#10'c', string(NormalizeDocumentText('a'#13#10'b'#13'c')));
end;

procedure TUnicodeIngestTests.TestExplicitLengthPreservesNul;
begin
  AssertEquals('embedded NUL does not truncate normalization', '65 00 CC 81',
    HexBytes(NormalizeNFC(RawUtf8([$65, $00, $CC, $81]))));
end;

procedure TUnicodeIngestTests.TestDefaultFullLowercase;
begin
  AssertEquals('U+0130 uses its full default lowercase mapping', '69 CC 87',
    HexBytes(UnicodeLowercase(RawUtf8([$C4, $B0]))));
  AssertEquals('Greek sigma is final at the end of a cased word', 'CE BF CF 82',
    HexBytes(UnicodeLowercase(RawUtf8([$CE, $9F, $CE, $A3]))));
  AssertEquals('Greek sigma is not final before a cased letter', 'CE BF CF 83 CE B1',
    HexBytes(UnicodeLowercase(RawUtf8([$CE, $9F, $CE, $A3, $CE, $91]))));
  AssertEquals('case-ignorable marks do not block final sigma', 'CE BF CF 82 CC 81',
    HexBytes(UnicodeLowercase(RawUtf8([$CE, $9F, $CE, $A3, $CC, $81]))));
  AssertEquals('apostrophe context keeps sigma non-final before a cased letter',
    'CE BF 27 CF 83 CE B1',
    HexBytes(UnicodeLowercase(RawUtf8([$CE, $9F, $27, $CE, $A3, $CE, $91]))));
end;

procedure TUnicodeIngestTests.TestUnicodeCategoriesAndTokenizerProperties;
begin
  AssertEquals('Unicode data version', '18.0.0', string(UnicodeVersion));
  AssertTrue('uppercase category', UnicodeCategory(Ord('A')) = oucUppercaseLetter);
  AssertTrue('nonspacing mark category', UnicodeCategory($0301) = oucNonspacingMark);
  AssertTrue('decimal number category', UnicodeCategory(Ord('7')) = oucDecimalNumber);
  AssertTrue('space separator is whitespace', UnicodeIsWhitespace($00A0));
  AssertTrue('tab is whitespace', UnicodeIsWhitespace($0009));
  AssertTrue('vertical tab is not BERT basic whitespace', not UnicodeIsWhitespace($000B));
  AssertTrue('NEL is not BERT basic whitespace', not UnicodeIsWhitespace($0085));
  AssertTrue('format control', UnicodeIsControl($200D));
  AssertTrue('tab is not removed as a control', not UnicodeIsControl($0009));
  AssertTrue('supplementary CJK character', UnicodeIsCJK($20000));
  AssertTrue('Kana is split as CJK', UnicodeIsCJK($3042));
  AssertTrue('Hangul is split as CJK', UnicodeIsCJK($AC00));
  AssertTrue('Latin letter is not CJK', not UnicodeIsCJK(Ord('A')));
end;

procedure TUnicodeIngestTests.TestTokenizerProjectionMapsUnicodeExpansion;
var
  Projected: UTF8String;
  Scalars: TTokenProjectionScalarArray;
begin
  AssertTrue('projection succeeds', ProjectTokenizerText(
    RawUtf8([$C4, $B0]), False, True, True, Projected, Scalars));
  AssertEquals('accent mark is removed after full lowercase', 'i', string(Projected));
  AssertEquals('one scalar remains', 1, Length(Scalars));
  AssertEquals('source start includes the full original scalar', QWord(0),
    Scalars[0].SourceByteStart);
  AssertEquals('source end includes the full original scalar', QWord(2),
    Scalars[0].SourceByteEnd);
end;

procedure TUnicodeIngestTests.TestTokenizerProjectionKeepsExpansionSourceSpan;
var
  Projected: UTF8String;
  Scalars: TTokenProjectionScalarArray;
begin
  AssertTrue('projection succeeds', ProjectTokenizerText(
    RawUtf8([$C4, $B0]), False, True, False, Projected, Scalars));
  AssertEquals('full lowercase keeps the decomposed dot when accents stay on',
    'i'#$CC#$87, string(Projected));
  AssertEquals('lowercase expansion yields two projected scalars', 2,
    Length(Scalars));
  AssertEquals('first expansion scalar starts at the source scalar', QWord(0),
    Scalars[0].SourceByteStart);
  AssertEquals('second expansion scalar starts at the source scalar', QWord(0),
    Scalars[1].SourceByteStart);
  AssertEquals('both expansion scalars keep the source end', QWord(2),
    Scalars[0].SourceByteEnd);
  AssertEquals('second expansion scalar keeps the source end', QWord(2),
    Scalars[1].SourceByteEnd);
end;

procedure TUnicodeIngestTests.TestTokenizerProjectionCleansAndOrders;
var
  Projected: UTF8String;
  Scalars: TTokenProjectionScalarArray;
begin
  AssertTrue('projection succeeds', ProjectTokenizerText(
    RawUtf8([$41, $09, $E2, $80, $8D, $42, $CC, $95, $CC, $80]),
    True, True, False, Projected, Scalars));
  AssertEquals('controls are removed and whitespace becomes ASCII space',
    'a b'#$CC#$80#$CC#$95, string(Projected));
  AssertEquals('later scalar is canonically ordered', Cardinal($0300),
    Scalars[3].CodePoint);
  AssertEquals('first combining mark follows the source mapping', QWord(8),
    Scalars[3].SourceByteStart);
end;

initialization
  RegisterTest(TUnicodeIngestTests);

end.
