{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: bundle_manifest_tests
notes:
  - this tests strict bundle manifest and provenance codecs
---
}
unit Bundle.Manifest.Test;

{$mode delphi}{$H+}
interface
uses fpcunit, testregistry;
type
  TBundleManifestTests = class(TTestCase)
  published
    procedure TestManifestFixturesAndDigestRoundTrip;
    procedure TestManifestRejectsUnknownDuplicateAndUnsafeFields;
    procedure TestManifestRejectsUnsupportedProfile;
    procedure TestManifestRejectsSemanticMismatchWithCurrentDigest;
    procedure TestManifestRejectsNonIntegerNumericToken;
    procedure TestProvenanceFixtureAndNullLicense;
    procedure TestProvenanceRejectsUnknownAndUnsafeValues;
    procedure TestProvenanceRejectsFloatIntegerToken;
  end;
implementation
uses SysUtils, Classes, fpjson, Opc.Core.Errors, Opc.Core.Types, Opc.Bundle.Manifest,
  Opc.Bundle.Provenance, Opc.Core.Json;

function ReadText(const APath:string):UTF8String;
var F:TFileStream; B:TBytes;
begin
  F:=TFileStream.Create(APath,fmOpenRead or fmShareDenyNone);
  try SetLength(B,F.Size); if Length(B)>0 then F.ReadBuffer(B[0],Length(B));
    SetLength(Result,Length(B)); if Length(B)>0 then Move(B[0],Result[1],Length(B));
  finally F.Free end;
end;

function Fixture(const AName:string):UTF8String;
begin
  Result:=ReadText('test/fixtures/contracts/config/'+AName);
end;

procedure ExpectCorrupt(const S:UTF8String);
begin
  try ParseBundleManifest(S); raise Exception.Create('Expected manifest rejection')
  except on E:EOpcServiceError do if E.Code<>secBundleCorrupt then raise end;
end;

procedure TBundleManifestTests.TestManifestFixturesAndDigestRoundTrip;
var D:TBundleManifestData; H:TBundleManifestData; X:UTF8String;
begin
  D:=ParseBundleManifest(Fixture('manifest-v1.json'));
  AssertEquals('fc150ceac4398690c0554a1c0671e71a98fe493d339fc08c704b5ad17799a5f8',string(D.BundleDigest));
  AssertEquals('minilm-fixture',string(D.Embedding.ProfileID));
  AssertEquals('fc150ceac4398690c0554a1c0671e71a98fe493d339fc08c704b5ad17799a5f8',string(ComputeBundleManifestDigest(D)));
  X:=SerializeBundleManifest(D);
  AssertEquals('manifest serialization is canonical',string(X),string(ParseOpcJson(X).ToCanonicalUtf8));
  H:=ParseBundleManifest(X);
  AssertEquals(string(D.BundleDigest),string(H.BundleDigest));
  D:=ParseBundleManifest(Fixture('manifest-hnsw-v1.json'));
  AssertTrue(D.SearchProfile=spHnsw);
  AssertEquals('d20daeed8b2ce5e327d9f9d1e33d35f9c02a40c8acf37256c97b25735dd8ace2',string(ComputeBundleManifestDigest(D)));
end;

procedure TBundleManifestTests.TestManifestRejectsUnknownDuplicateAndUnsafeFields;
var X:UTF8String;
begin
  X:=Fixture('manifest-v1.json'); X:=Copy(X,1,Length(X)-2)+',"unknown":1}'; ExpectCorrupt(X);
  X:=StringReplace(Fixture('manifest-v1.json'),'"index": "manual"','"index": "manual", "index": "other"',[rfReplaceAll]); ExpectCorrupt(X);
  X:=StringReplace(Fixture('manifest-v1.json'),'documents.sqlite','../outside',[rfReplaceAll]); ExpectCorrupt(X);
end;

procedure TBundleManifestTests.TestManifestRejectsUnsupportedProfile;
var X:UTF8String;
begin
  X:=StringReplace(Fixture('manifest-v1.json'),'"pooling": "attention_masked_mean"','"pooling": "max"',[rfReplaceAll]);
  ExpectCorrupt(X);
end;

procedure TBundleManifestTests.TestManifestRejectsSemanticMismatchWithCurrentDigest;
var D:TBundleManifestData; O:TJSONObject; Failed:Boolean;
  procedure ExpectInvalid;
  begin
    D.BundleDigest:=ComputeBundleManifestDigest(D); Failed:=False;
    try ValidateBundleManifest(D)
    except on E:EOpcServiceError do Failed:=E.Code=secBundleCorrupt end;
    AssertTrue('semantically invalid manifest is rejected with a current digest',Failed);
  end;
begin
  D:=ParseBundleManifest(Fixture('manifest-v1.json'));
  D.VectorLayout.Rows:=2; ExpectInvalid;
  D:=ParseBundleManifest(Fixture('manifest-v1.json'));
  D.Embedding.DoBasicTokenize:=False; ExpectInvalid;
  D:=ParseBundleManifest(Fixture('manifest-v1.json'));
  O:=TJSONObject(D.Embedding.SpecialTokens.CloneData); O.Delete('cls'); O.Add('cls',1);
  D.Embedding.SpecialTokens:=OpcJsonValueFromOwned(O); ExpectInvalid;
  D:=ParseBundleManifest(Fixture('manifest-hnsw-v1.json'));
  D.Ann.ExpansionAdd:=D.Ann.Connectivity-1; ExpectInvalid;
end;

procedure TBundleManifestTests.TestManifestRejectsNonIntegerNumericToken;
var D:TBundleManifestData; X:UTF8String; Failed:Boolean;
begin
  D:=ParseBundleManifest(Fixture('manifest-v1.json'));
  AssertEquals(string(D.BundleDigest),string(ComputeBundleManifestDigest(D)));
  X:=StringReplace(Fixture('manifest-v1.json'),'"rows": 1','"rows": 1.0',[rfReplaceAll]);
  Failed:=False;
  try ParseBundleManifest(X)
  except on E:EOpcServiceError do Failed:=E.Code=secBundleCorrupt end;
  AssertTrue('decimal token with the same typed digest is rejected',Failed);
end;

procedure TBundleManifestTests.TestProvenanceFixtureAndNullLicense;
var D:TBundleProvenanceData; X:UTF8String;
begin
  D:=ParseBundleProvenance(Fixture('provenance.json'));
  AssertEquals(2,Length(D.Sources)); AssertFalse(D.Sources[0].License.HasValue);
  X:=SerializeBundleProvenance(D); D:=ParseBundleProvenance(X);
  AssertFalse(D.Sources[1].License.HasValue);
end;

procedure TBundleManifestTests.TestProvenanceRejectsUnknownAndUnsafeValues;
var X:UTF8String; Failed:Boolean;
begin
  X:=StringReplace(Fixture('provenance.json'),'"name": "README.md"','"name": "../README.md"',[rfReplaceAll]);
  Failed:=False; try ParseBundleProvenance(X) except on E:EOpcServiceError do Failed:=E.Code=secBundleCorrupt end;
  AssertTrue('unsafe provenance name is rejected',Failed);
  X:=StringReplace(Fixture('provenance.json'),'"identity_policy": "opc.source/1"','"identity_policy": "opc.source/1", "extra": 1',[rfReplaceAll]);
  Failed:=False; try ParseBundleProvenance(X) except on E:EOpcServiceError do Failed:=E.Code=secBundleCorrupt end;
  AssertTrue('unknown provenance field is rejected',Failed);
end;

procedure TBundleManifestTests.TestProvenanceRejectsFloatIntegerToken;
var X:UTF8String; Failed:Boolean;
begin
  X:=StringReplace(Fixture('provenance.json'),'"byte_length": 38','"byte_length": 38.0',[rfReplaceAll]);
  Failed:=False;
  try ParseBundleProvenance(X)
  except on E:EOpcServiceError do Failed:=E.Code=secBundleCorrupt end;
  AssertTrue('decimal integer token is rejected',Failed);
end;

initialization
  RegisterTest(TBundleManifestTests);
end.

