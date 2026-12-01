{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: identity_tests
notes:
  - this tests published source chunk and passage identity examples
---
}
unit Core.Hash.Test;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  fpcunit, testregistry;

type
  THashCoreTests = class(TTestCase)
  published
    procedure TestSha256KnownVector;
    procedure TestStreamHashBoundsAndCancellation;
    procedure TestSourceIdentityIncludesLogicalName;
    procedure TestChunkAndPassageIdentity;
    procedure TestInvalidIdentityInputs;
  end;

implementation

uses
  Classes, SysUtils, Opc.Core.Errors, Opc.Core.Hash, Opc.Core.Types, Opc.Core.Cancellation;

type
  TShortReadStream = class(TMemoryStream)
    function Read(var Buffer; Count: LongInt): LongInt; override;
  end;
function TShortReadStream.Read(var Buffer; Count: LongInt): LongInt;
begin if Count>997 then Count:=997; Result:=inherited Read(Buffer,Count); end;
procedure THashCoreTests.TestStreamHashBoundsAndCancellation;
var
  Stream: TShortReadStream; Text: UTF8String; Actual: TSha256Bytes;
  Source: IOpcCancellationSource; Token: IOpcCancellationToken;
  Failed: Boolean;
begin
  Text := StringOfChar('x',150000)+'abc';
  Stream := TShortReadStream.Create;
  try
    Stream.WriteBuffer(Text[1],Length(Text)); Stream.Position:=0;
    Actual:=Sha256Stream(Stream,nil,Length(Text));
    AssertEquals(string(DigestToHex(Sha256Utf8(Text))),string(DigestToHex(Actual)));
    AssertEquals(Int64(Length(Text)),Stream.Position);
    Stream.Position:=Length(Text)-3;
    AssertEquals(string(DigestToHex(Sha256Utf8('abc'))),string(DigestToHex(Sha256Stream(Stream))));
    Stream.Position:=0; Failed:=False;
    try Sha256Stream(Stream,nil,Length(Text)-1);
    except on E: EOpcServiceError do begin Failed:=E.Code=secResourceLimitExceeded; end; end;
    AssertTrue('byte limit is enforced',Failed);
    Stream.Position:=0; CreateCancellationSource(Source,Token); Source.Cancel; Failed:=False;
    try Sha256Stream(Stream,Token);
    except on E: EOpcCancelled do Failed:=True; end;
    AssertTrue('cancelled hash stops before reading',Failed);
    AssertEquals(Int64(0),Stream.Position);
  finally Stream.Free; end;
end;

function BytesOf(const AText: UTF8String): TBytes;
var
  I: SizeInt;
begin
  Result := nil;
  SetLength(Result, Length(AText));
  for I := 1 to Length(AText) do Result[I - 1] := Byte(Ord(AText[I]));
end;

procedure THashCoreTests.TestSha256KnownVector;
var
  Empty: TBytes;
  Digest: TSha256Bytes;
begin
  Empty := nil;
  Digest := Sha256Bytes(Empty);
  AssertEquals('e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
    string(DigestToHex(Digest)));
  Digest := Sha256Utf8('abc');
  AssertEquals('ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    string(DigestToHex(Digest)));
end;

procedure THashCoreTests.TestSourceIdentityIncludesLogicalName;
var
  SourceBytes: TBytes;
  AID, BID: UTF8String;
  PercentID, EncodedLookingID, SpaceID: UTF8String;
begin
  SourceBytes := BytesOf('sample'#10);
  AID := ComputeSourceID('a.md', SourceBytes);
  BID := ComputeSourceID('b.md', SourceBytes);
  AssertEquals('f5c2d631989b58cec1205127001f3bd861547b4c735050c958caf009d2d7d66b', string(AID));
  AssertEquals('099a0a606f670e1be1d6a5475d2464c45fa1826d3b5ecce1b342d10372fe9d25', string(BID));
  AssertTrue('Distinct logical names have distinct IDs', AID <> BID);
  PercentID := ComputeSourceID('100%.md', SourceBytes);
  EncodedLookingID := ComputeSourceID('x%20.md', SourceBytes);
  SpaceID := ComputeSourceID('x .md', SourceBytes);
  AssertTrue('A literal percent name remains valid', PercentID <> '');
  AssertTrue('Canonical percent text is not decoded again', EncodedLookingID <> SpaceID);
end;

procedure THashCoreTests.TestChunkAndPassageIdentity;
var
  SourceID, ChunkID: UTF8String;
  EmptyHeadingPath: TOpcStringArray;
  PassageA, PassageB: TOpcPassageID;
begin
  SourceID := 'f5c2d631989b58cec1205127001f3bd861547b4c735050c958caf009d2d7d66b';
  EmptyHeadingPath := nil;
  ChunkID := ComputeChunkID(SourceID, 'md-1', EmptyHeadingPath, 1, 0, 'sample'#10);
  AssertEquals('2bee534295620ef4be5c26885a66298592978f1f6480715a9f0fa4a3628a0115',
    string(ChunkID));
  PassageA := ComputePassageID(ChunkID, 0, 'sample');
  PassageB := ComputePassageID(ChunkID, 1, 'next');
  AssertEquals('759158652089346138', UIntToStr(PassageA));
  AssertEquals('616925963636763797', UIntToStr(PassageB));
  AssertTrue('Different passages in one chunk have distinct IDs', PassageA <> PassageB);
end;

procedure THashCoreTests.TestInvalidIdentityInputs;
var
  Raised: Boolean;
begin
  Raised := False;
  try
    ComputeSourceID('/a.md', BytesOf('x'));
  except
    on E: EOpcCoreError do Raised := E.Kind = cekInvalidName;
  end;
  AssertTrue('Identity requires a canonical relative name', Raised);
  Raised := False;
  try
    ComputeChunkID(StringOfChar('g', 64), 'md-1', nil, 1, 0, 'text');
  except
    on E: EOpcCoreError do Raised := E.Kind = cekInvalidDigest;
  end;
  AssertTrue('Identity rejects malformed source digest', Raised);
  Raised := False;
  try
    ComputePassageID(StringOfChar('a', 64), 0, 'bad'#13#10'line');
  except
    on E: EOpcCoreError do Raised := E.Kind = cekInvalidArgument;
  end;
  AssertTrue('Identity requires LF normalized text', Raised);
end;

initialization
  RegisterTest(THashCoreTests);

end.
