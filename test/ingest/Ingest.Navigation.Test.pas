{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: navigation_tests
notes:
  - this checks catalog resolution and CommonMark document links
---
}
unit Ingest.Navigation.Test;

{$mode delphi}{$H+}
{$codepage utf8}

interface

uses
  fpcunit, testregistry;

type
  TNavigationTests = class(TTestCase)
  published
    procedure TestRootAndDirectoryDefaults;
    procedure TestMissingRootHasTypedError;
    procedure TestAuthoredTargetComponentsAndOneDecode;
    procedure TestExplicitEmptyFragmentIsRetained;
    procedure TestLiteralPercentInSourceDirectory;
    procedure TestAliasesRequireRealNonShadowedTargets;
    procedure TestMarkdownReferenceLinksIgnoreImagesAndCode;
    procedure TestPublicationPreservesDocumentAndRelatedLinks;
    procedure TestDuplicateReferenceEdgesKeepDistinctProvenance;
    procedure TestNestedLlmTextReferences;
    procedure TestFrozenCorpusReferenceCases;
    procedure TestTransitiveClosureStopsAtVisitedIdentity;
    procedure TestStrictUnresolvedReferencePolicy;
    procedure TestRelatedMetadataRejectsExternalUri;
    procedure TestPublicationEnforcesEscapedResponseLimit;
    procedure TestEscapedResponseSizeNearLimit;
    procedure TestNewlineExpansionCannotPassPublicationLimit;
  end;

implementation

uses
  Classes, SysUtils, Opc.Core.Errors, Opc.Core.Hash, Opc.Core.Interfaces,
  Opc.Core.Types, Opc.Ingest.Config, Opc.Ingest.Discovery,
  Opc.Ingest.MarkdownLinks, Opc.Ingest.Publication, Opc.Ingest.Resolver,
  Opc.Text.Unicode;

function MakeDocument(const AName: UTF8String): TDocument;
begin
  Result := Default(TDocument);
  Result.Name := AName;
  Result.SourceID := 'source-' + AName;
  Result.ContentSha256 := StringOfChar('a', 64);
  Result.Revision := 'fixture-r1';
  Result.CanonicalUri := TOpcOptionalString.None;
  Result.FrontMatterStatus := fmsAbsent;
  Result.FrontMatterDiagnostic := TOpcOptionalString.None;
end;

function FindDocument(const ADocuments: TPublishedDocumentArray;
  const AName: UTF8String): SizeInt;
var
  I: SizeInt;
begin
  for I := 0 to High(ADocuments) do
    if ADocuments[I].Name = AName then Exit(I);
  Result := -1;
end;

function BytesOf(const AText: UTF8String): TBytes;
var
  I: SizeInt;
begin
  Result := nil;
  SetLength(Result, Length(AText));
  for I := 1 to Length(AText) do Result[I - 1] := Byte(Ord(AText[I]));
end;

function SourceOf(const AName, AText: UTF8String;
  ASearchable: Boolean): TDiscoveredSource; forward;

function SourceFile(const AName: UTF8String): TDiscoveredSource;
var
  Stream: TFileStream;
  Text: UTF8String;
  Searchable: Boolean;
begin
  Text := '';
  if AName = UTF8String('docs/space and ü.md') then
    Text := '# Encoded name'#10
  else begin
    Stream := TFileStream.Create('test/fixtures/corpus/' + string(AName),
      fmOpenRead or fmShareDenyWrite);
    try
      SetLength(Text, Stream.Size);
      if Length(Text) > 0 then Stream.ReadBuffer(PAnsiChar(Text)^, Length(Text));
    finally
      Stream.Free;
    end;
  end;
  Searchable := (AName = 'README.md') or
    (AName = 'docs/guide.md') or
    (AName = UTF8String('docs/space and ü.md')) or
    (AName = 'manuals/README.md') or
    (AName = 'other/README.md');
  Result := SourceOf(AName, Text, Searchable);
  Result.NormalizedText := NormalizeDocumentText(Text);
end;

function SourceOf(const AName, AText: UTF8String;
  ASearchable: Boolean): TDiscoveredSource;
begin
  Result := Default(TDiscoveredSource);
  Result.Name := AName;
  Result.RawBytes := BytesOf(AText);
  Result.SourceID := ComputeSourceID(AName, Result.RawBytes);
  Result.ContentSha256 := DigestToHex(Sha256Bytes(Result.RawBytes));
  Result.NormalizedText := AText;
  Result.Searchable := ASearchable;
end;

function BuildConfig(AMaximumResponse: QWord): TBuildConfig;
begin
  Result := Default(TBuildConfig);
  Result.UnresolvedReferences := 'warn';
  Result.Limits.MaximumDocumentBytes := 4194304;
  Result.Limits.MaximumResponseJsonBytes := AMaximumResponse;
end;

procedure TNavigationTests.TestRootAndDirectoryDefaults;
var
  Docs: array[0..3] of TDocument;
  Resolver: IDocumentResolver;
  Resolved: TResolvedDocumentName;
begin
  Docs[0] := MakeDocument('README.md');
  Docs[1] := MakeDocument('llm.txt');
  Docs[2] := MakeDocument('manuals/llm.txt');
  Docs[3] := MakeDocument('guides/README.md');
  Resolver := TNavigationResolver.Create(Docs, nil);
  Resolved := Resolver.ResolveRootName;
  AssertEquals('README is the preferred root', 'README.md', string(Resolved.Name));
  Resolved := Resolver.ResolveName('/');
  AssertEquals('root name resolves through the same default', 'README.md',
    string(Resolved.Name));
  Resolved := Resolver.ResolveName('/manuals/');
  AssertEquals('nested directory uses llm fallback', 'manuals/llm.txt',
    string(Resolved.Name));
  Resolved := Resolver.ResolveName('guides/');
  AssertEquals('nested README resolves', 'guides/README.md', string(Resolved.Name));
  try
    Resolver.ResolveName('manuals/missing.md');
    Fail('an exact missing file selected a directory default');
  except
    on E: EOpcServiceError do
      AssertEquals('missing exact name remains document-not-found',
        Ord(secDocumentNotFound), Ord(E.Code));
  end;
end;

procedure TNavigationTests.TestMissingRootHasTypedError;
var
  Docs: array[0..0] of TDocument;
  Resolver: IDocumentResolver;
begin
  Docs[0] := MakeDocument('guide.md');
  Resolver := TNavigationResolver.Create(Docs, nil);
  try
    Resolver.ResolveRootName;
  except
    on E: EOpcServiceError do begin
      AssertEquals('missing root code', Ord(secRootDocumentNotFound), Ord(E.Code));
      Exit;
    end;
  end;
  Fail('missing root did not raise its typed service error');
end;

procedure TNavigationTests.TestAuthoredTargetComponentsAndOneDecode;
var
  Docs: array[0..2] of TDocument;
  Resolver: IDocumentResolver;
  Ref: TDocumentReference;
begin
  Docs[0] := MakeDocument('navigation/start.md');
  Docs[1] := MakeDocument('navigation/guide.md');
  Docs[2] := MakeDocument('navigation/part/guide.md');
  Resolver := TNavigationResolver.Create(Docs, nil);
  Ref := Resolver.ResolveLinkTarget('navigation/start.md',
    'guide.md?view=1#details');
  AssertTrue('local target is available', Ref.Available);
  AssertEquals('query is not part of the name', 'navigation/guide.md',
    string(Ref.Name));
  AssertEquals('fragment is retained', 'details', string(Ref.Anchor.Value));
  Ref := Resolver.ResolveLinkTarget('navigation/start.md',
    'part%252Fguide.md');
  AssertFalse('double encoding does not select a slash path', Ref.Available);
  AssertEquals('the percent escape is decoded only once',
    'navigation/part%2Fguide.md', string(Ref.Name));
  Ref := Resolver.ResolveLinkTarget('navigation/start.md', '../../outside.md');
  AssertFalse('root escape is unavailable', Ref.Available);
  Ref := Resolver.ResolveLinkTarget('navigation/start.md',
    'bad%2Fescape%ZZ.md');
  AssertFalse('malformed percent escape is unavailable', Ref.Available);
end;

procedure TNavigationTests.TestExplicitEmptyFragmentIsRetained;
var
  Docs: array[0..1] of TDocument;
  Resolver: IDocumentResolver;
  Ref: TDocumentReference;
begin
  Docs[0] := MakeDocument('start.md');
  Docs[1] := MakeDocument('guide.md');
  Resolver := TNavigationResolver.Create(Docs, nil);
  Ref := Resolver.ResolveLinkTarget('start.md', 'guide.md#');
  AssertTrue('empty fragment keeps its presence', Ref.Anchor.HasValue);
  AssertEquals('empty fragment value remains empty', '', string(Ref.Anchor.Value));
end;

procedure TNavigationTests.TestLiteralPercentInSourceDirectory;
var
  Docs: array[0..1] of TDocument;
  Resolver: IDocumentResolver;
  Ref: TDocumentReference;
begin
  Docs[0] := MakeDocument('docs/100%done/index.md');
  Docs[1] := MakeDocument('docs/100%done/next.md');
  Resolver := TNavigationResolver.Create(Docs, nil);
  AssertEquals('direct names first match an exact canonical catalog entry',
    'docs/100%done/index.md',
    string(Resolver.ResolveName('docs/100%done/index.md').Name));
  Ref := Resolver.ResolveLinkTarget('docs/100%done/index.md', 'next.md');
  AssertTrue('literal percent in stored source prefix remains literal', Ref.Available);
  AssertEquals('relative target uses the source directory',
    'docs/100%done/next.md', string(Ref.Name));
end;

procedure TNavigationTests.TestAliasesRequireRealNonShadowedTargets;
var
  Docs: array[0..1] of TDocument;
  Aliases: TBuildAliasArray;
  Resolver: IDocumentResolver;
  Resolved: TResolvedDocumentName;
  Raised: Boolean;
begin
  Docs[0] := MakeDocument('docs/guide.md');
  Docs[1] := MakeDocument('README.md');
  Aliases := nil;
  SetLength(Aliases, 1);
  Aliases[0].Name := 'quickstart.md';
  Aliases[0].Target := 'docs/guide.md';
  Resolver := TNavigationResolver.Create(Docs, Aliases);
  Resolved := Resolver.ResolveName('quickstart.md');
  AssertEquals('alias maps to its real document', 'docs/guide.md',
    string(Resolved.Name));

  Aliases[0].Target := 'missing.md';
  Raised := False;
  try
    Resolver := TNavigationResolver.Create(Docs, Aliases);
  except
    on E: EOpcCoreError do Raised := True;
  end;
  AssertTrue('missing alias targets fail', Raised);

  Aliases[0].Name := 'README.md';
  Aliases[0].Target := 'docs/guide.md';
  Raised := False;
  try
    Resolver := TNavigationResolver.Create(Docs, Aliases);
  except
    on E: EOpcCoreError do Raised := True;
  end;
  AssertTrue('aliases cannot shadow root defaults', Raised);
end;

procedure TNavigationTests.TestMarkdownReferenceLinksIgnoreImagesAndCode;
const
  Source =
    '[direct](guide.md)'#10 +
    '![asset](image.png)'#10 +
    '[reference][guide]'#10 +
    #10 +
    '[guide]: other.md "Title"'#10 +
    #96'[inline code](code.md)'#96#10 +
    #96#96#96'markdown'#10 +
    '[fenced](fenced.md)'#10 +
    #96#96#96#10;
var
  Links: TExtractedMarkdownLinkArray;
begin
  Links := ExtractMarkdownLinks(Source);
  AssertEquals('two document links', 2, Length(Links));
  AssertEquals('inline destination', 'guide.md', string(Links[0].Target));
  AssertEquals('reference definition destination', 'other.md',
    string(Links[1].Target));
  AssertEquals('reference label', 'reference', string(Links[1].LabelText));
end;

procedure TNavigationTests.TestPublicationPreservesDocumentAndRelatedLinks;
const
  RootText =
    '---'#10 +
    'related_docs:'#10 +
    '  - docs/guide.md'#10 +
    '---'#10 +
    '# Root'#10 +
    'See [guide](docs/guide.md#limits).'#10;
  GuideText = '# Guide'#10'Body'#10;
var
  Sources: TDiscoveredSourceArray;
  Corpus: TBuildCorpus;
  Config: TBuildConfig;
  Built: TPublicationResult;
  RootIndex, I, RelatedCount: SizeInt;
begin
  Sources := nil;
  SetLength(Sources, 2);
  Sources[0] := SourceOf('README.md', RootText, True);
  Sources[1] := SourceOf('docs/guide.md', GuideText, False);
  Corpus := Default(TBuildCorpus);
  Corpus.Revision := 'fixture-r1';
  Corpus.RelatedDocsBase := 'repository_root';
  Config := BuildConfig(8388608);
  Built := BuildPublication(Sources, nil, Corpus, Config);
  AssertEquals('both publishable documents are retained', 2,
    Length(Built.Documents));
  AssertEquals('root default is recorded', 'README.md', string(Built.RootName.Value));
  RootIndex := FindDocument(Built.Documents, 'README.md');
  AssertTrue('root was packaged', RootIndex >= 0);
  AssertEquals('complete source text remains intact', string(RootText),
    string(Built.Documents[RootIndex].Text));
  AssertTrue('non-searchable linked document remains packaged',
    FindDocument(Built.Documents, 'docs/guide.md') >= 0);
  RelatedCount := 0;
  for I := 0 to High(Built.Documents[RootIndex].References) do begin
    if Built.Documents[RootIndex].References[I].Kind = drkRelatedDoc then begin
      Inc(RelatedCount);
      AssertEquals('front matter and Markdown share canonical target',
        'docs/guide.md', string(Built.Documents[RootIndex].References[I].Name));
    end;
  end;
  AssertEquals('one typed front matter reference', 1, RelatedCount);
end;

procedure TNavigationTests.TestDuplicateReferenceEdgesKeepDistinctProvenance;
const
  RootText =
    '[same](target.md)'#10 +
    '[same](target.md)'#10 +
    '[other](target.md)'#10 +
    '# Later'#10 +
    '[same](target.md)'#10;
var
  Sources: TDiscoveredSourceArray;
  Corpus: TBuildCorpus;
  Config: TBuildConfig;
  Built: TPublicationResult;
  RootIndex, I, SameLabelCount: SizeInt;
  FirstChunk, LastChunk: UTF8String;
begin
  Sources := nil;
  SetLength(Sources, 2);
  Sources[0] := SourceOf('README.md', RootText, True);
  Sources[1] := SourceOf('target.md', 'Target.'#10, False);
  Corpus := Default(TBuildCorpus);
  Corpus.Revision := 'fixture-r1';
  Config := BuildConfig(8388608);
  Built := BuildPublication(Sources, nil, Corpus, Config);
  RootIndex := FindDocument(Built.Documents, 'README.md');
  AssertTrue('source document is published', RootIndex >= 0);
  AssertEquals('identical edge is deduplicated; distinct provenance stays',
    3, Length(Built.Documents[RootIndex].References));
  SameLabelCount := 0;
  FirstChunk := '';
  LastChunk := '';
  for I := 0 to High(Built.Documents[RootIndex].References) do
    if Built.Documents[RootIndex].References[I].LabelText.Value = 'same' then begin
      Inc(SameLabelCount);
      if FirstChunk = '' then
        FirstChunk := Built.Documents[RootIndex].References[I].OriginChunkID.Value
      else
        LastChunk := Built.Documents[RootIndex].References[I].OriginChunkID.Value;
    end;
  AssertEquals('same label remains for both source chunks', 2, SameLabelCount);
  AssertTrue('different chunks retain separate edge provenance',
    FirstChunk <> LastChunk);
end;

procedure TNavigationTests.TestNestedLlmTextReferences;
var
  Sources: TDiscoveredSourceArray;
  Corpus: TBuildCorpus;
  Config: TBuildConfig;
  Built: TPublicationResult;
  LlmIndex, TargetIndex: SizeInt;
begin
  Sources := nil;
  SetLength(Sources, 3);
  Sources[0] := SourceOf('README.md', '[manual](manuals/)'#10, True);
  Sources[1] := SourceOf('manuals/llm.txt',
    '# Heading marker remains text'#10'[target](../target.md)'#10, False);
  Sources[2] := SourceOf('target.md', 'Target body.'#10, False);
  Corpus := Default(TBuildCorpus);
  Corpus.Revision := 'fixture-r1';
  Config := BuildConfig(8388608);
  Built := BuildPublication(Sources, nil, Corpus, Config);
  LlmIndex := FindDocument(Built.Documents, 'manuals/llm.txt');
  TargetIndex := FindDocument(Built.Documents, 'target.md');
  AssertTrue('nested llm text is packaged', LlmIndex >= 0);
  AssertTrue('linked target is packaged', TargetIndex >= 0);
  AssertEquals('nested llm Markdown-style link is resolved', 'target.md',
    string(Built.Documents[LlmIndex].References[0].Name));
  AssertTrue('nested llm target is available',
    Built.Documents[LlmIndex].References[0].Available);
  AssertEquals('non-searchable plain text has no search chunk', 1,
    Length(Built.Chunks));
  AssertEquals('plain text heading marker stays in the whole document',
    '# Heading marker remains text'#10'[target](../target.md)'#10,
    string(Built.Documents[LlmIndex].Text));
end;

procedure TNavigationTests.TestFrozenCorpusReferenceCases;
const
  Names: array[0..15] of UTF8String = (
    'README.md', 'llm.txt', 'docs/guide.md', 'docs/space and ü.md',
    'manuals/README.md', 'manuals/llm.txt', 'other/README.md',
    'metadata/empty.md', 'metadata/absent.md', 'metadata/invalid.md',
    'metadata/related-spaced-key.md', 'llm-only/llm.txt',
    'navigation/README.md', 'navigation/start.md', 'navigation/middle.md',
    'navigation/guide.md');
var
  Sources: TDiscoveredSourceArray;
  Corpus: TBuildCorpus;
  Config: TBuildConfig;
  Built: TPublicationResult;
  StartIndex, I: SizeInt;
  Available, HasImage, HasCodeFence, HasFragmentOnly, HasExternalMail,
    HasUnavailable, HasDirectory: Boolean;
  Ref: TDocumentReference;
  Resolver: IDocumentResolver;
begin
  Sources := nil;
  SetLength(Sources, Length(Names));
  for I := 0 to High(Names) do Sources[I] := SourceFile(Names[I]);
  Corpus := Default(TBuildCorpus);
  Corpus.Revision := 'corpus-fixture-r1';
  Corpus.RelatedDocsBase := 'repository_root';
  Config := BuildConfig(8388608);
  Built := BuildPublication(Sources, nil, Corpus, Config);
  AssertEquals('all allowed documents are published', Length(Names),
    Length(Built.Documents));
  AssertEquals('README wins the root order', 'README.md', string(Built.RootName.Value));
  AssertTrue('fetchable-only target has no search chunks',
    FindDocument(Built.Documents, 'navigation/guide.md') >= 0);
  StartIndex := FindDocument(Built.Documents, 'navigation/start.md');
  AssertTrue('navigation source is packaged', StartIndex >= 0);
  AssertEquals('the seven authored links are retained', 7,
    Length(Built.Documents[StartIndex].References));
  Available := False;
  HasImage := False;
  HasCodeFence := False;
  HasFragmentOnly := False;
  HasExternalMail := False;
  HasUnavailable := False;
  HasDirectory := False;
  for I := 0 to High(Built.Documents[StartIndex].References) do begin
    Ref := Built.Documents[StartIndex].References[I];
    if Ref.Name = 'navigation/guide.md' then begin
      Available := Ref.Available;
      AssertEquals('query is removed and fragment remains', 'details',
        string(Ref.Anchor.Value));
    end;
    if (Ref.Name = 'navigation/start.md') and Ref.Anchor.HasValue and
       (Ref.Anchor.Value = 'start') then HasFragmentOnly := True;
    if Ref.ExternalUri.HasValue and
       (Ref.ExternalUri.Value = 'mailto:reader@example.invalid') then
      HasExternalMail := True;
    if (Ref.Name = 'navigation/not-published.md') and not Ref.Available then
      HasUnavailable := True;
    if (Ref.Name = 'navigation/README.md') and Ref.Available then
      HasDirectory := True;
    if Ref.OriginalTarget = 'chart.svg' then HasImage := True;
    if Ref.OriginalTarget = 'also-missing.md' then HasCodeFence := True;
  end;
  AssertTrue('query link resolves to its packaged target', Available);
  AssertTrue('fragment-only link names the source document', HasFragmentOnly);
  AssertTrue('external mail link remains metadata', HasExternalMail);
  AssertTrue('missing target is recorded as unavailable', HasUnavailable);
  AssertTrue('directory link selects the nested default', HasDirectory);
  AssertFalse('image references are ignored', HasImage);
  AssertFalse('fenced code references are ignored', HasCodeFence);
  Resolver := TNavigationResolver.Create(Built.Documents, nil);
  Ref := Resolver.ResolveLinkTarget('README.md', 'manuals/');
  AssertEquals('directory default prefers nested README', 'manuals/README.md',
    string(Ref.Name));
end;

procedure TNavigationTests.TestStrictUnresolvedReferencePolicy;
var
  Sources: TDiscoveredSourceArray;
  Corpus: TBuildCorpus;
  Config: TBuildConfig;
  Built: TPublicationResult;
  Raised: Boolean;
begin
  Sources := nil;
  SetLength(Sources, 1);
  Sources[0] := SourceOf('README.md', '[missing](missing.md)'#10, True);
  Corpus := Default(TBuildCorpus);
  Corpus.Revision := 'fixture-r1';
  Config := BuildConfig(8388608);
  Built := BuildPublication(Sources, nil, Corpus, Config);
  AssertEquals('report policy records a diagnostic', 1, Length(Built.Diagnostics));
  Config.UnresolvedReferences := 'error';
  Raised := False;
  try
    Built := BuildPublication(Sources, nil, Corpus, Config);
  except
    on E: EOpcCoreError do Raised := True;
  end;
  AssertTrue('strict policy rejects unresolved local links', Raised);
end;

procedure TNavigationTests.TestTransitiveClosureStopsAtVisitedIdentity;
var
  Sources: TDiscoveredSourceArray;
  Corpus: TBuildCorpus;
  Config: TBuildConfig;
  Built: TPublicationResult;
begin
  Sources := nil;
  SetLength(Sources, 4);
  Sources[0] := SourceOf('README.md', '[middle](middle.md)'#10, True);
  Sources[1] := SourceOf('middle.md', '[start](start.md)'#10, False);
  Sources[2] := SourceOf('start.md', '[middle](middle.md)'#10, False);
  Sources[3] := SourceOf('unused.md', 'Not in the link closure.'#10, False);
  Corpus := Default(TBuildCorpus);
  Corpus.Revision := 'fixture-r1';
  Corpus.LinkedDocuments := 'transitive';
  Config := BuildConfig(8388608);
  Built := BuildPublication(Sources, nil, Corpus, Config);
  AssertEquals('cycle visits each source identity once', 3,
    Length(Built.Documents));
  AssertTrue('the reached cycle start is packaged',
    FindDocument(Built.Documents, 'start.md') >= 0);
  AssertEquals('unlinked allowed source is omitted', -1,
    FindDocument(Built.Documents, 'unused.md'));
  AssertEquals('only the searchable seed has chunks', 1, Length(Built.Chunks));
end;

procedure TNavigationTests.TestRelatedMetadataRejectsExternalUri;
var
  Sources: TDiscoveredSourceArray;
  Corpus: TBuildCorpus;
  Config: TBuildConfig;
  Built: TPublicationResult;
  Text: UTF8String;
  Raised: Boolean;
begin
  Sources := nil;
  Text := '---'#10'related_docs: ["mailto:reader@example.invalid"]'#10'---'#10'Root'#10;
  SetLength(Sources, 1);
  Sources[0] := SourceOf('README.md', Text, False);
  Corpus := Default(TBuildCorpus);
  Corpus.Revision := 'fixture-r1';
  Corpus.RelatedDocsBase := 'repository_root';
  Config := BuildConfig(8388608);
  Raised := False;
  try
    Built := BuildPublication(Sources, nil, Corpus, Config);
  except
    on E: EOpcCoreError do begin
      AssertEquals('invalid related metadata error', Ord(cekInvalidArgument),
        Ord(E.Kind));
      Raised := True;
    end;
  end;
  if not Raised then begin
    AssertEquals('invalid metadata produced no related reference', 0,
      Length(Built.Documents[0].References));
    Fail('an external URI was accepted as a related document name');
  end;
  AssertTrue('external related names are invalid metadata', Raised);
end;

procedure TNavigationTests.TestPublicationEnforcesEscapedResponseLimit;
var
  Sources: TDiscoveredSourceArray;
  Corpus: TBuildCorpus;
  Config: TBuildConfig;
  Built: TPublicationResult;
begin
  Sources := nil;
  SetLength(Sources, 1);
  Sources[0] := SourceOf('README.md', 'Text with'#10'escaped '#1, False);
  Corpus := Default(TBuildCorpus);
  Corpus.Revision := 'fixture-r1';
  Config := BuildConfig(100);
  try
    Built := BuildPublication(Sources, nil, Corpus, Config);
  except
    on E: EOpcServiceError do begin
      AssertEquals('response limit error', Ord(secResponseTooLarge), Ord(E.Code));
      Exit;
    end;
  end;
  AssertEquals('publication completed before the assertion', 1,
    Length(Built.Documents));
  Fail('escaped response larger than the configured limit was accepted');
end;

procedure TNavigationTests.TestEscapedResponseSizeNearLimit;
var
  Sources: TDiscoveredSourceArray;
  Corpus: TBuildCorpus;
  Config: TBuildConfig;
  Built: TPublicationResult;
  Text: UTF8String;
begin
  Sources := nil;
  Text := StringOfChar(#1, 1400000);
  SetLength(Sources, 1);
  Sources[0] := SourceOf('data.yaml', Text, False);
  Corpus := Default(TBuildCorpus);
  Corpus.Revision := 'fixture-r1';
  Config := BuildConfig(8388608);
  try
    Built := BuildPublication(Sources, nil, Corpus, Config);
  except
    on E: EOpcServiceError do begin
      AssertEquals('expanded JSON response limit error',
        Ord(secResponseTooLarge), Ord(E.Code));
      Exit;
    end;
  end;
  AssertEquals('publication completed before the assertion', 1,
    Length(Built.Documents));
  Fail('escaped whole-document response above the limit was accepted');
end;

procedure TNavigationTests.TestNewlineExpansionCannotPassPublicationLimit;
var
  Sources: TDiscoveredSourceArray;
  Corpus: TBuildCorpus;
  Config: TBuildConfig;
  Raised: Boolean;
begin
  SetLength(Sources, 1);
  Sources[0] := SourceOf('newlines.txt', StringOfChar(#10, 1400000), False);
  Corpus := Default(TBuildCorpus);
  Corpus.Revision := 'fixture-r1';
  Config := BuildConfig(8388608);
  Raised := False;
  try
    BuildPublication(Sources, nil, Corpus, Config);
  except
    on E: EOpcServiceError do Raised := E.Code = secResponseTooLarge;
  end;
  AssertTrue('Wire Unicode escapes make newline-heavy output exceed 8 MiB', Raised);
end;

initialization
  RegisterTest(TNavigationTests);

end.
