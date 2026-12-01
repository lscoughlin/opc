{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: source_discovery_tests
notes:
  - this checks glob matching and stable source discovery
---
}
unit Ingest.Discovery.Test;

{$mode delphi}{$H+}

interface

uses
  fpcunit, testregistry;

type
  TSourceDiscoveryTests = class(TTestCase)
  published
    procedure TestGlobRules;
    procedure TestDiscoveryPreservesBytesAndSeparatesSearchSelection;
    procedure TestDuplicateLogicalNameWithSameBytesIsDeduplicated;
    procedure TestDuplicateLogicalNameWithDifferentBytesFails;
    procedure TestOptionalSourcePatternMustBeAnExactInclude;
    procedure TestOptionalInvalidSourceIsReportedAndSkipped;
    procedure TestUnmatchedOptionalIncludeIsAllowed;
    procedure TestRequiredIncludeMustFindAFile;
    procedure TestRetainedByteBudgetRejectsBeforeAddingSource;
    procedure TestSearchSelectionCannotPublishAnExcludedFile;
    procedure TestSymlinkAncestorsAndDanglingLinksAreRejected;
    procedure TestRootDiscoverySelectsOnlyExactLogicalRootNames;
    procedure TestRootDiscoveryAllowsMissingNames;
    procedure TestRootDiscoveryRejectsExplicitDocumentExclusion;
    procedure TestRootDiscoveryPreservesOutputExclusion;
    procedure TestRootDiscoveryRejectsInvalidAndLinkedFiles;
  end;

implementation

uses
  Classes, SysUtils, BaseUnix, Opc.Core.Errors, Opc.Ingest.Discovery,
  Opc.Core.Hash, Core.TestDoubles;

function PosixUnlink(APath: PChar): LongInt; cdecl; external 'c' name 'unlink';

function BytesToUtf8(const ABytes: TBytes): UTF8String;
var
  I: SizeInt;
begin
  SetLength(Result, Length(ABytes));
  for I := 0 to High(ABytes) do Result[I + 1] := AnsiChar(ABytes[I]);
end;

procedure WriteRawBytes(const APath: string; const ABytes: array of Byte);
var
  Stream: TFileStream;
begin
  ForceDirectories(ExtractFileDir(APath));
  Stream := TFileStream.Create(APath, fmCreate);
  try
    if Length(ABytes) > 0 then Stream.WriteBuffer(ABytes[0], Length(ABytes));
  finally
    Stream.Free;
  end;
end;

function TestPath(const APath: UTF8String): UTF8String;
begin
  Result := APath;
  {$IFDEF DARWIN}
  if Copy(Result, 1, 5) = '/var/' then Result := '/private' + Result;
  {$ENDIF}
end;

function ConfigFor(const ARoot: UTF8String): TDiscoveryConfig;
begin
  Result.SourceRoots := nil;
  SetLength(Result.SourceRoots, 1);
  Result.SourceRoots[0].Path := TestPath(ARoot);
  Result.SourceRoots[0].LogicalPrefix := '';
  Result.DocumentIncludes := nil;
  SetLength(Result.DocumentIncludes, 1);
  Result.DocumentIncludes[0] := '**/*.md';
  Result.DocumentExcludes := nil;
  Result.SearchIncludes := nil;
  SetLength(Result.SearchIncludes, 1);
  Result.SearchIncludes[0] := 'search/*.md';
  Result.SearchExcludes := nil;
  Result.OptionalDocumentIncludes := nil;
  Result.OutputDirectories := nil;
end;

procedure RequireDiscoveryFailure(const AConfig: TDiscoveryConfig);
var
  Sources: TDiscoveredSourceArray;
  Diagnostics: TDiscoveryDiagnosticArray;
begin
  try
    Sources := DiscoverSources(AConfig, Diagnostics);
  except
    on E: EOpcCoreError do Exit;
  end;
  raise Exception.Create('Invalid discovery configuration was accepted');
end;

procedure RequireRootDiscoveryFailure(const AConfig: TDiscoveryConfig);
var
  Sources: TDiscoveredSourceArray;
begin
  try
    Sources := DiscoverRootSources(AConfig);
  except
    on E: EOpcCoreError do Exit;
  end;
  raise Exception.Create('Invalid root document was accepted');
end;

procedure TSourceDiscoveryTests.TestGlobRules;
begin
  AssertTrue('double star matches a root file', GlobMatches('**/*.md', 'README.md'));
  AssertTrue('double star matches nested file', GlobMatches('**/*.md', 'a/b.md'));
  AssertTrue('single star stays within one path component', GlobMatches('a/*.md', 'a/b.md'));
  AssertFalse('single star does not cross a separator', GlobMatches('a/*.md', 'a/b/c.md'));
  AssertTrue('question mark matches one UTF-8 character', GlobMatches('*.md', 'é.md'));
  AssertFalse('pattern cannot match an absolute name', GlobMatches('**/*.md', '/a.md'));
  try
    ValidateGlob('../secret');
  except
    on E: EOpcCoreError do Exit;
  end;
  Fail('escaping glob was accepted');
end;

procedure TSourceDiscoveryTests.TestDiscoveryPreservesBytesAndSeparatesSearchSelection;
var
  Temp: TTemporaryArtifact;
  Config: TDiscoveryConfig;
  Sources: TDiscoveredSourceArray;
  Diagnostics: TDiscoveryDiagnosticArray;
begin
  Temp := TTemporaryArtifact.Create;
  try
    Temp.WriteUtf8('root/search/README.md', 'Title'#13#10#13#10'Body'#13#10);
    Temp.WriteUtf8('root/other.md', 'Other'#10);
    Config := ConfigFor(UTF8String(Temp.Directory + '/root'));
    Sources := DiscoverSources(Config, Diagnostics);
    AssertEquals('two published documents', 2, Length(Sources));
    AssertEquals('canonical sort order', 'other.md', string(Sources[0].Name));
    AssertEquals('next canonical name', 'search/README.md', string(Sources[1].Name));
    AssertEquals('raw CRLF bytes remain exact', 'Title'#13#10#13#10'Body'#13#10,
      string(BytesToUtf8(Sources[1].RawBytes)));
    AssertEquals('normalization is separate', 'Title'#10#10'Body'#10,
      string(Sources[1].NormalizedText));
    AssertFalse('published document can be excluded from search', Sources[0].Searchable);
    AssertTrue('search selection is independent', Sources[1].Searchable);
    AssertEquals('no optional skip diagnostics', 0, Length(Diagnostics));
  finally
    Temp.Free;
  end;
end;

procedure TSourceDiscoveryTests.TestDuplicateLogicalNameWithSameBytesIsDeduplicated;
var
  Temp: TTemporaryArtifact;
  Config: TDiscoveryConfig;
  Sources: TDiscoveredSourceArray;
  Diagnostics: TDiscoveryDiagnosticArray;
begin
  Temp := TTemporaryArtifact.Create;
  try
    Temp.WriteUtf8('one/guide.md', 'same'#10);
    Temp.WriteUtf8('two/guide.md', 'same'#10);
    Config := ConfigFor(UTF8String(Temp.Directory + '/one'));
    SetLength(Config.SourceRoots, 2);
    Config.SourceRoots[1].Path := TestPath(UTF8String(Temp.Directory + '/two'));
    Config.SourceRoots[1].LogicalPrefix := '';
    Sources := DiscoverSources(Config, Diagnostics);
    AssertEquals('identical source roots deduplicate', 1, Length(Sources));
    AssertEquals('logical identity remains stable', 'guide.md', string(Sources[0].Name));
  finally
    Temp.Free;
  end;
end;

procedure TSourceDiscoveryTests.TestDuplicateLogicalNameWithDifferentBytesFails;
var
  Temp: TTemporaryArtifact;
  Config: TDiscoveryConfig;
begin
  Temp := TTemporaryArtifact.Create;
  try
    Temp.WriteUtf8('one/guide.md', 'first'#10);
    Temp.WriteUtf8('two/guide.md', 'second'#10);
    Config := ConfigFor(UTF8String(Temp.Directory + '/one'));
    SetLength(Config.SourceRoots, 2);
    Config.SourceRoots[1].Path := TestPath(UTF8String(Temp.Directory + '/two'));
    Config.SourceRoots[1].LogicalPrefix := '';
    RequireDiscoveryFailure(Config);
  finally
    Temp.Free;
  end;
end;

procedure TSourceDiscoveryTests.TestOptionalSourcePatternMustBeAnExactInclude;
var
  Temp: TTemporaryArtifact;
  Config: TDiscoveryConfig;
begin
  Temp := TTemporaryArtifact.Create;
  try
    Temp.WriteUtf8('root/guide.md', 'guide'#10);
    Config := ConfigFor(UTF8String(Temp.Directory + '/root'));
    SetLength(Config.OptionalDocumentIncludes, 1);
    Config.OptionalDocumentIncludes[0] := 'guide.md';
    RequireDiscoveryFailure(Config);
  finally
    Temp.Free;
  end;
end;

procedure TSourceDiscoveryTests.TestOptionalInvalidSourceIsReportedAndSkipped;
var
  Temp: TTemporaryArtifact;
  Config: TDiscoveryConfig;
  Sources: TDiscoveredSourceArray;
  Diagnostics: TDiscoveryDiagnosticArray;
begin
  Temp := TTemporaryArtifact.Create;
  try
    Temp.WriteUtf8('root/README.md', 'readme'#10);
    WriteRawBytes(Temp.Directory + '/root/optional.md', [$C0, $AF]);
    Config := ConfigFor(UTF8String(Temp.Directory + '/root'));
    SetLength(Config.DocumentIncludes, 2);
    Config.DocumentIncludes[0] := 'README.md';
    Config.DocumentIncludes[1] := 'optional.md';
    SetLength(Config.SearchIncludes, 1);
    Config.SearchIncludes[0] := 'README.md';
    SetLength(Config.OptionalDocumentIncludes, 1);
    Config.OptionalDocumentIncludes[0] := 'optional.md';
    Sources := DiscoverSources(Config, Diagnostics);
    AssertEquals('valid required source is retained', 1, Length(Sources));
    AssertEquals('invalid optional source has one diagnostic', 1, Length(Diagnostics));
    AssertEquals('diagnostic code is stable', 'optional_source_skipped',
      string(Diagnostics[0].Code));
    AssertEquals('diagnostic names the source', 'optional.md', string(Diagnostics[0].Name));
  finally
    Temp.Free;
  end;
end;

procedure TSourceDiscoveryTests.TestUnmatchedOptionalIncludeIsAllowed;
var
  Temp: TTemporaryArtifact;
  Config: TDiscoveryConfig;
  Sources: TDiscoveredSourceArray;
  Diagnostics: TDiscoveryDiagnosticArray;
begin
  Temp := TTemporaryArtifact.Create;
  try
    Temp.WriteUtf8('root/README.md', 'readme'#10);
    Config := ConfigFor(UTF8String(Temp.Directory + '/root'));
    SetLength(Config.DocumentIncludes, 2);
    Config.DocumentIncludes[0] := 'README.md';
    Config.DocumentIncludes[1] := 'optional.md';
    SetLength(Config.SearchIncludes, 1);
    Config.SearchIncludes[0] := 'README.md';
    SetLength(Config.OptionalDocumentIncludes, 1);
    Config.OptionalDocumentIncludes[0] := 'optional.md';
    Sources := DiscoverSources(Config, Diagnostics);
    AssertEquals('required document is retained', 1, Length(Sources));
    AssertEquals('unmatched optional pattern needs no diagnostic', 0,
      Length(Diagnostics));
  finally
    Temp.Free;
  end;
end;

procedure TSourceDiscoveryTests.TestRequiredIncludeMustFindAFile;
var
  Temp: TTemporaryArtifact;
  Config: TDiscoveryConfig;
begin
  Temp := TTemporaryArtifact.Create;
  try
    Temp.WriteUtf8('root/guide.md', 'guide'#10);
    Config := ConfigFor(UTF8String(Temp.Directory + '/root'));
    Config.DocumentIncludes[0] := 'missing/*.md';
    Config.SearchIncludes[0] := 'missing/*.md';
    RequireDiscoveryFailure(Config);
  finally
    Temp.Free;
  end;
end;

procedure TSourceDiscoveryTests.TestRetainedByteBudgetRejectsBeforeAddingSource;
var
  Temp: TTemporaryArtifact;
  Config: TDiscoveryConfig;
  Sources: TDiscoveredSourceArray;
  Diagnostics: TDiscoveryDiagnosticArray;
begin
  Temp := TTemporaryArtifact.Create;
  try
    Temp.WriteUtf8('root/guide.md', 'guide'#10);
    Config := ConfigFor(UTF8String(Temp.Directory + '/root'));
    try
      Sources := DiscoverSources(Config, Diagnostics, 1024);
    except
      on E: EOpcServiceError do begin
        AssertEquals('memory budget uses the typed resource error',
          Ord(secResourceLimitExceeded), Ord(E.Code));
        Exit;
      end;
    end;
    Fail('source was retained above the configured memory budget');
  finally
    Temp.Free;
  end;
end;

procedure TSourceDiscoveryTests.TestSearchSelectionCannotPublishAnExcludedFile;
var
  Temp: TTemporaryArtifact;
  Config: TDiscoveryConfig;
begin
  Temp := TTemporaryArtifact.Create;
  try
    Temp.WriteUtf8('root/guide.md', 'guide'#10);
    Config := ConfigFor(UTF8String(Temp.Directory + '/root'));
    Config.DocumentIncludes[0] := '**/*.txt';
    Config.SearchIncludes[0] := '**/*.md';
    RequireDiscoveryFailure(Config);
  finally
    Temp.Free;
  end;
end;

procedure TSourceDiscoveryTests.TestSymlinkAncestorsAndDanglingLinksAreRejected;
var
  Temp: TTemporaryArtifact;
  Config: TDiscoveryConfig;
begin
  Temp := TTemporaryArtifact.Create;
  try
    Temp.WriteUtf8('root/real/guide.md', 'guide'#10);
    if fpSymlink(PChar(UTF8String(Temp.Directory + '/root/real')),
      PChar(UTF8String(Temp.Directory + '/root/alias'))) <> 0 then
      Fail('cannot create directory symlink');
    Config := ConfigFor(UTF8String(Temp.Directory + '/root'));
    RequireDiscoveryFailure(Config);

    if PosixUnlink(PChar(TestPath(UTF8String(Temp.Directory + '/root/alias')))) <> 0 then
      Fail('cannot remove directory symlink: errno ' + IntToStr(fpgeterrno));
    if fpSymlink(PChar(UTF8String(Temp.Directory + '/missing')),
      PChar(UTF8String(Temp.Directory + '/root/dangling.md'))) <> 0 then
      Fail('cannot create dangling symlink');
    RequireDiscoveryFailure(Config);
    if PosixUnlink(PChar(TestPath(UTF8String(Temp.Directory + '/root/dangling.md')))) <> 0 then
      Fail('cannot remove dangling symlink: errno ' + IntToStr(fpgeterrno));

    if fpSymlink(PChar(UTF8String(Temp.Directory + '/root')),
      PChar(UTF8String(Temp.Directory + '/root-link'))) <> 0 then
      Fail('cannot create source-root ancestor symlink');
    Config := ConfigFor(UTF8String(Temp.Directory + '/root-link/real'));
    RequireDiscoveryFailure(Config);
    if PosixUnlink(PChar(TestPath(UTF8String(Temp.Directory + '/root-link')))) <> 0 then
      Fail('cannot remove source-root symlink: errno ' + IntToStr(fpgeterrno));
  finally
    Temp.Free;
  end;
end;

procedure TSourceDiscoveryTests.TestRootDiscoverySelectsOnlyExactLogicalRootNames;
var
  Temp: TTemporaryArtifact;
  Config: TDiscoveryConfig;
  Sources: TDiscoveredSourceArray;
begin
  Temp := TTemporaryArtifact.Create;
  try
    Temp.WriteUtf8('root/README.md', 'root readme'#10);
    Temp.WriteUtf8('root/llm.txt', 'root guidance'#10);
    Temp.WriteUtf8('root/nested/README.md', 'nested readme'#10);
    Config := ConfigFor(UTF8String(Temp.Directory + '/root'));
    SetLength(Config.SourceRoots, 2);
    Config.SourceRoots[1].Path := TestPath(UTF8String(Temp.Directory + '/root/nested'));
    Config.SourceRoots[1].LogicalPrefix := 'nested';
    Sources := DiscoverRootSources(Config);
    AssertEquals('both exact root files are selected', 2, Length(Sources));
    AssertEquals('README has fixed first order', 'README.md', string(Sources[0].Name));
    AssertEquals('llm is selected second', 'llm.txt', string(Sources[1].Name));
    AssertFalse('root docs do not gain search permission', Sources[0].Searchable);
    AssertFalse('root docs do not gain search permission', Sources[1].Searchable);
    AssertEquals('root source identity is stable',
      string(ComputeSourceID('README.md', Sources[0].RawBytes)),
      string(Sources[0].SourceID));
  finally
    Temp.Free;
  end;
end;

procedure TSourceDiscoveryTests.TestRootDiscoveryAllowsMissingNames;
var
  Temp: TTemporaryArtifact;
  Config: TDiscoveryConfig;
  Sources: TDiscoveredSourceArray;
begin
  Temp := TTemporaryArtifact.Create;
  try
    Temp.WriteUtf8('root/guide.md', 'guide'#10);
    Config := ConfigFor(UTF8String(Temp.Directory + '/root'));
    Sources := DiscoverRootSources(Config);
    AssertEquals('missing root candidates are allowed', 0, Length(Sources));
  finally
    Temp.Free;
  end;
end;

procedure TSourceDiscoveryTests.TestRootDiscoveryRejectsExplicitDocumentExclusion;
var
  Temp: TTemporaryArtifact;
  Config: TDiscoveryConfig;
begin
  Temp := TTemporaryArtifact.Create;
  try
    Temp.WriteUtf8('root/README.md', 'readme'#10);
    Config := ConfigFor(UTF8String(Temp.Directory + '/root'));
    SetLength(Config.DocumentExcludes, 1);
    Config.DocumentExcludes[0] := 'README.md';
    RequireRootDiscoveryFailure(Config);
  finally
    Temp.Free;
  end;
end;

procedure TSourceDiscoveryTests.TestRootDiscoveryPreservesOutputExclusion;
var
  Temp: TTemporaryArtifact;
  Config: TDiscoveryConfig;
  Sources: TDiscoveredSourceArray;
begin
  Temp := TTemporaryArtifact.Create;
  try
    Temp.WriteUtf8('root/README.md', 'readme'#10);
    Config := ConfigFor(UTF8String(Temp.Directory + '/root'));
    SetLength(Config.OutputDirectories, 1);
    Config.OutputDirectories[0] := TestPath(UTF8String(Temp.Directory + '/root'));
    Sources := DiscoverRootSources(Config);
    AssertEquals('output directory root document remains excluded', 0,
      Length(Sources));
  finally
    Temp.Free;
  end;
end;

procedure TSourceDiscoveryTests.TestRootDiscoveryRejectsInvalidAndLinkedFiles;
var
  Temp: TTemporaryArtifact;
  Config: TDiscoveryConfig;
begin
  Temp := TTemporaryArtifact.Create;
  try
    Config := ConfigFor(UTF8String(Temp.Directory + '/root'));
    WriteRawBytes(Temp.Directory + '/root/README.md', [$C0, $AF]);
    RequireRootDiscoveryFailure(Config);
    DeleteFile(Temp.Directory + '/root/README.md');
    Temp.WriteUtf8('outside.md', 'outside'#10);
    if fpSymlink(PChar(UTF8String(Temp.Directory + '/outside.md')),
      PChar(UTF8String(Temp.Directory + '/root/README.md'))) <> 0 then
      Fail('cannot create root-document symlink');
    RequireRootDiscoveryFailure(Config);
  finally
    Temp.Free;
  end;
end;

initialization
  RegisterTest(TSourceDiscoveryTests);

end.
