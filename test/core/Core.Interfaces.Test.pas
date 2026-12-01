{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: core_interface_tests
notes:
  - this tests the shared core service seams with deterministic fakes
---
}
unit Core.Interfaces.Test;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}
{$codepage utf8}

interface

uses
  fpcunit, testregistry;

type
  TCoreInterfaceTests = class(TTestCase)
  published
    procedure TestEmbedderUsesSeparateBatchRecipes;
    procedure TestRestrictedPassageScopeFiltersBothIndexes;
    procedure TestReaderReturnsSourceAndFrontMatterMetadata;
    procedure TestDirectAndAuthoredResolverInputsStayDistinct;
    procedure TestCatalogReturnsGenerationResources;
    procedure TestClockAdvancesMonotonicTime;
    procedure TestTemporaryArtifactRoundTrip;
  end;

implementation

uses
  SysUtils, Opc.Core.Errors, Opc.Core.Interfaces,
  Opc.Core.Types, Core.TestDoubles;

procedure TCoreInterfaceTests.TestEmbedderUsesSeparateBatchRecipes;
var
  Profile: TEmbeddingProfile;
  Embedder: IEmbedder;
  Fake: TFakeEmbedder;
  Inputs: TEmbeddingInputArray;
  Queries: TQueryArray;
  Batch: TEmbeddingBatch;
begin
  Inputs := nil;
  Profile.Dimensions := 4;
  Profile.Normalization := 'l2';
  Profile.DocumentRecipe := 'passage: {heading} | {body}';
  Profile.QueryRecipe := 'query: {query}';
  Fake := TFakeEmbedder.Create(Profile);
  Embedder := Fake;
  SetLength(Inputs, 1);
  Inputs[0].Heading := 'Guide';
  Inputs[0].Text := 'Body';
  Batch := Embedder.EmbedPassages(Inputs, nil);
  AssertEquals(1, Length(Batch));
  AssertEquals(4, Length(Batch[0]));
  AssertEquals('passage: Guide | Body', string(Fake.LastDocumentInputs[0]));
  Queries := nil;
  SetLength(Queries, 1);
  Queries[0] := 'find';
  Batch := Embedder.EmbedQueries(Queries, nil);
  AssertEquals(1, Length(Batch));
  AssertEquals('query: find', string(Fake.LastQueries[0]));
end;

procedure TCoreInterfaceTests.TestRestrictedPassageScopeFiltersBothIndexes;
var
  Scope: TPassageScope;
  TextIndex: ITextIndex;
  VectorIndex: IVectorIndex;
  TextItems: TTextCandidateArray;
  VectorItems: TVectorCandidateArray;
  Candidates: TTextCandidateArray;
  Vectors: TVectorCandidateArray;
  Vector: TSingleVector;
begin
  Scope.IsRestricted := True;
  Scope.PassageIDs := nil;
  SetLength(Scope.PassageIDs, 1);
  Scope.PassageIDs[0] := 42;
  Candidates := nil;
  SetLength(Candidates, 2);
  Candidates[0].PassageID := 42;
  Candidates[1].PassageID := 43;
  TextIndex := TFakeTextIndex.Create(Candidates);
  TextItems := TextIndex.SearchCandidates('q', Scope, 8, nil);
  AssertEquals(1, Length(TextItems));
  AssertEquals(QWord(42), QWord(TextItems[0].PassageID));

  Vectors := nil;
  SetLength(Vectors, 2);
  Vectors[0].PassageID := 42;
  Vectors[1].PassageID := 43;
  VectorIndex := TFakeVectorIndex.Create(2, Vectors);
  Vector := nil;
  SetLength(Vector, 2);
  VectorItems := VectorIndex.SearchNearest(Vector, Scope, 8, nil);
  AssertEquals(1, Length(VectorItems));
  AssertEquals(QWord(42), QWord(VectorItems[0].PassageID));
end;

procedure TCoreInterfaceTests.TestReaderReturnsSourceAndFrontMatterMetadata;
var
  Manifest: TBundleManifestData;
  Doc: TDocument;
  Docs: array[0..0] of TDocument;
  Chunks: array of TChunk;
  Passages: TPassageArray;
  Reader: IBundleReader;
  FakeReader: TFakeBundleReader;
  Identity: TResolvedDocumentName;
  References: TDocumentReferenceArray;
  Front: TFrontMatterResult;
begin
  Chunks := nil;
  Passages := nil;
  Manifest.IndexName := 'docs';
  Manifest.BundleDigest := StringOfChar('a', 64);
  Doc.SourceID := 'source-1';
  Doc.Name := 'guide.md';
  Doc.ContentSha256 := StringOfChar('b', 64);
  Doc.FrontMatterStatus := fmsInvalid;
  Doc.FrontMatterDiagnostic := TOpcOptionalString.Some('invalid mapping');
  Docs[0] := Doc;
  FakeReader := TFakeBundleReader.Create(Manifest, Docs, Chunks, Passages, nil);
  Reader := FakeReader;
  AssertTrue(Reader.DocumentExists('guide.md'));
  Identity := Reader.ReadDocumentIdentity('guide.md');
  AssertEquals('source-1', string(Identity.SourceID));
  AssertEquals(QWord(0), FakeReader.BodyReadCount);
  Front := Reader.ReadFrontMatter('guide.md');
  AssertEquals(QWord(0), FakeReader.BodyReadCount);
  Identity := Reader.ReadSourceIdentityByID('source-1');
  References := Reader.ReadReferencesBySourceID('source-1');
  AssertEquals('guide.md', string(Identity.Name));
  AssertEquals(0, Length(References));
  AssertEquals(QWord(0), FakeReader.BodyReadCount);
  AssertEquals('guide.md', string(Reader.ReadSourceByID('source-1').Name));
  AssertEquals(QWord(1), FakeReader.BodyReadCount);
  AssertEquals(Ord(fmsInvalid), Ord(Front.Status));
  AssertTrue(Front.Diagnostic.HasValue);
end;

procedure TCoreInterfaceTests.TestCatalogReturnsGenerationResources;
var
  Summary: TIndexSummary;
  VectorIndex: IVectorIndex;
  Embedder: IEmbedder;
  Catalog: ICatalogGeneration;
  Profile: TEmbeddingProfile;
begin
  Summary.Name := 'docs';
  Profile.Dimensions := 2;
  Embedder := TFakeEmbedder.Create(Profile);
  VectorIndex := TFakeVectorIndex.Create(2, nil);
  Catalog := TFakeCatalogGeneration.Create(9, Summary, nil, VectorIndex, Embedder, True);
  AssertEquals(QWord(9), Catalog.Generation);
  AssertEquals('docs', string(Catalog.IndexSummaries[0].Name));
  AssertTrue(Catalog.IsReadyForSemantic);
  AssertTrue(Catalog.VectorIndex('docs') <> nil);
  AssertTrue(Catalog.EmbedderForIndex('docs') <> nil);
  try
    Catalog.Reader('missing');
    Fail('Missing index must return a typed error');
  except
    on E: EOpcServiceError do AssertEquals(Ord(secIndexNotFound), Ord(E.Code));
  end;
end;

procedure TCoreInterfaceTests.TestDirectAndAuthoredResolverInputsStayDistinct;
var
  Resolver: IDocumentResolver;
  Fake: TFakeDocumentResolver;
  Resolved: TResolvedDocumentName;
  Reference: TDocumentReference;
begin
  Fake := TFakeDocumentResolver.Create;
  Resolver := Fake;
  Resolved := Resolver.ResolveName('docs/%2Fguide.md');
  AssertEquals('docs/%2Fguide.md', string(Fake.LastName));
  AssertEquals('docs/%2Fguide.md', string(Resolved.Name));
  Reference := Resolver.ResolveLinkTarget('docs/index.md', 'guide%252Fpart.md#intro');
  AssertEquals('docs/index.md', string(Fake.LastSourceName));
  AssertEquals('guide%252Fpart.md#intro', string(Fake.LastRawTarget));
  AssertEquals('guide%252Fpart.md#intro', string(Reference.OriginalTarget));
end;

procedure TCoreInterfaceTests.TestClockAdvancesMonotonicTime;
var
  Clock: TFixedClock;
begin
  Clock := TFixedClock.Create(EncodeDate(2026, 1, 1), 10);
  try
    Clock.AdvanceMilliseconds(25);
    AssertEquals(QWord(35), Clock.MonotonicMilliseconds);
    AssertEquals(EncodeDate(2026, 1, 1) + (25 / 86400000.0), Clock.UtcNow, 0.0000001);
  finally
    Clock.Free;
  end;
end;

procedure TCoreInterfaceTests.TestTemporaryArtifactRoundTrip;
var
  Artifact: TTemporaryArtifact;
  FileName: string;
begin
  Artifact := TTemporaryArtifact.Create;
  try
    FileName := Artifact.WriteUtf8('nested/file.txt', 'café');
    AssertTrue(FileExists(FileName));
    AssertEquals('café', string(Artifact.ReadUtf8('nested/file.txt')));
    try
      Artifact.WriteUtf8('../escape.txt', 'bad');
      Fail('Parent path must be rejected');
    except
      on E: EOpcCoreError do AssertEquals(Ord(cekInvalidName), Ord(E.Kind));
    end;
  finally
    Artifact.Free;
  end;
end;

initialization
  RegisterTest(TCoreInterfaceTests);

end.
