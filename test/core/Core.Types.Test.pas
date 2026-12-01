{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: core_type_tests
notes:
  - this tests nullable values and defensive manifest snapshots
---
}
unit Core.Types.Test;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  fpcunit, testregistry;

type
  TCoreTypesTests = class(TTestCase)
  published
    procedure TestOptionalValuesKeepNullDistinctFromEmpty;
    procedure TestManifestSnapshotCopiesArrays;
    procedure TestSearchDefaults;
  end;

implementation

uses
  Opc.Core.Json, Opc.Core.Types;

procedure TCoreTypesTests.TestOptionalValuesKeepNullDistinctFromEmpty;
var
  Empty, Missing: TOpcOptionalString;
  Doc: TDocument;
begin
  Empty := TOpcOptionalString.Some('');
  Missing := TOpcOptionalString.None;
  AssertTrue(Empty.HasValue);
  AssertFalse(Missing.HasValue);
  AssertEquals('', string(Empty.Value));
  AssertEquals('', string(Missing.Value));

  Doc.FrontMatterStatus := fmsPresent;
  Doc.FrontMatter := ParseOpcJson('{}');
  AssertTrue(Doc.FrontMatter.IsObject);
  AssertEquals('{}', string(Doc.FrontMatter.ToCanonicalUtf8));
  Doc.FrontMatterStatus := fmsAbsent;
  Doc.FrontMatter := ParseOpcJson('{}');
  AssertEquals('{}', string(Doc.FrontMatter.ToCanonicalUtf8));
  Doc.FrontMatterStatus := fmsInvalid;
  Doc.FrontMatter := nil;
  Doc.FrontMatterDiagnostic := TOpcOptionalString.Some('invalid mapping');
  AssertFalse(Doc.FrontMatter <> nil);
  AssertTrue(Doc.FrontMatterDiagnostic.HasValue);
end;

procedure TCoreTypesTests.TestManifestSnapshotCopiesArrays;
var
  Data, Snapshot, ReadAgain: TBundleManifestData;
  Manifest: TBundleManifest;
begin
  Data.Description := TOpcOptionalString.Some('');
  SetLength(Data.Files, 1);
  Data.Files[0].Path := 'documents.sqlite';
  Data.Files[0].SizeBytes := 128;
  Data.Files[0].Sha256 := StringOfChar('a', 64);
  Manifest := TBundleManifest.Create(Data);
  try
    Snapshot := Manifest.Snapshot;
    Snapshot.Files[0].Path := 'mutated.sqlite';
    ReadAgain := Manifest.Data;
    AssertEquals('documents.sqlite', string(ReadAgain.Files[0].Path));
    AssertTrue('An empty description remains present', ReadAgain.Description.HasValue);
    AssertEquals('', string(ReadAgain.Description.Value));

    Data.Description := TOpcOptionalString.None;
    AssertFalse(Data.Description.HasValue);
  finally
    Manifest.Free;
  end;
end;

procedure TCoreTypesTests.TestSearchDefaults;
var
  Request: TSearchRequest;
begin
  Request := DefaultSearchRequest;
  AssertEquals(5, Request.TopN);
  AssertEquals(Ord(smHybrid), Ord(Request.Mode));
  AssertFalse(Request.PathPrefix.HasValue);
  AssertFalse(Request.FullText);
end;

initialization
  RegisterTest(TCoreTypesTests);

end.
