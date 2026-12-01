{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: source_discovery
notes:
  - logical paths use forward slashes
  - discovered source bytes remain unchanged
---
}
unit Opc.Ingest.Discovery;

{$mode delphi}{$H+}

interface

uses
  SysUtils, Opc.Core.Types;

type
  TSourceRoot = record
    Path: UTF8String;
    LogicalPrefix: UTF8String;
  end;
  TSourceRootArray = array of TSourceRoot;

  TDiscoveryConfig = record
    SourceRoots: TSourceRootArray;
    DocumentIncludes: TOpcStringArray;
    DocumentExcludes: TOpcStringArray;
    SearchIncludes: TOpcStringArray;
    SearchExcludes: TOpcStringArray;
    OptionalDocumentIncludes: TOpcStringArray;
    OutputDirectories: TOpcStringArray;
  end;

  TDiscoveredSource = record
    Name: UTF8String;
    AbsolutePath: UTF8String;
    RawBytes: TBytes;
    SourceID: UTF8String;
    ContentSha256: UTF8String;
    NormalizedText: UTF8String;
    Searchable: Boolean;
    Optional: Boolean;
  end;
  TDiscoveredSourceArray = array of TDiscoveredSource;
  TDiscoveryDiagnostic = record
    Name: UTF8String;
    Code: UTF8String;
    MessageText: UTF8String;
  end;
  TDiscoveryDiagnosticArray = array of TDiscoveryDiagnostic;

function GlobMatches(const APattern, APath: UTF8String): Boolean;
procedure ValidateGlob(const APattern: UTF8String);
function DiscoverSources(const AConfig: TDiscoveryConfig;
  out ADiagnostics: TDiscoveryDiagnosticArray;
  AMaximumRetainedBytes: QWord = 536870912): TDiscoveredSourceArray;
function DiscoverRootSources(const AConfig: TDiscoveryConfig;
  AMaximumRetainedBytes: QWord = 536870912): TDiscoveredSourceArray;

implementation

uses
  Classes, BaseUnix, UnixType, Opc.Core.Errors, Opc.Core.Hash,
  Opc.Core.Paths, Opc.Core.Utf8, Opc.Text.Unicode;

{$IFDEF LINUX}
const
  OPC_O_NOFOLLOW = $20000;
{$ELSE}
const
  OPC_O_NOFOLLOW = $0100;
{$ENDIF}

type
  TStringArray = array of UTF8String;
  TFileCandidate = record
    Name: UTF8String;
    Path: UTF8String;
    RelativePath: UTF8String;
  end;
  TFileCandidateArray = array of TFileCandidate;

function Utf8Width(const AText: UTF8String; APosition: SizeInt): SizeInt;
var
  B: Byte;
begin
  if (APosition < 1) or (APosition > Length(AText)) then Exit(0);
  B := Byte(Ord(AText[APosition]));
  if (B and $80) = 0 then Exit(1);
  if (B and $E0) = $C0 then Exit(2);
  if (B and $F0) = $E0 then Exit(3);
  Result := 4;
end;

function MatchSegment(const APattern, AText: UTF8String;
  APatternPos, ATextPos: SizeInt): Boolean;
var
  StarAt, StarText, PatternWidth, TextWidth: SizeInt;
begin
  StarAt := 0;
  StarText := 0;
  while ATextPos <= Length(AText) do begin
    if (APatternPos <= Length(APattern)) and
       ((APattern[APatternPos] = '?') or
        ((APattern[APatternPos] <> '*') and
         (Copy(APattern, APatternPos, Utf8Width(APattern, APatternPos)) =
          Copy(AText, ATextPos, Utf8Width(AText, ATextPos))))) then begin
      if APattern[APatternPos] = '?' then begin
        Inc(APatternPos);
        Inc(ATextPos, Utf8Width(AText, ATextPos));
      end else begin
        PatternWidth := Utf8Width(APattern, APatternPos);
        TextWidth := Utf8Width(AText, ATextPos);
        Inc(APatternPos, PatternWidth);
        Inc(ATextPos, TextWidth);
      end;
    end else if (APatternPos <= Length(APattern)) and
                (APattern[APatternPos] = '*') then begin
      while (APatternPos <= Length(APattern)) and
            (APattern[APatternPos] = '*') do Inc(APatternPos);
      StarAt := APatternPos;
      StarText := ATextPos;
    end else if StarAt > 0 then begin
      Inc(StarText, Utf8Width(AText, StarText));
      ATextPos := StarText;
      APatternPos := StarAt;
    end else
      Exit(False);
  end;
  while (APatternPos <= Length(APattern)) and
        (APattern[APatternPos] = '*') do Inc(APatternPos);
  Result := APatternPos > Length(APattern);
end;

procedure SplitPath(const APath: UTF8String; out ASegments: TStringArray);
var
  I, StartAt, Count: SizeInt;
begin
  ASegments := nil;
  StartAt := 1;
  Count := 0;
  for I := 1 to Length(APath) do
    if APath[I] = '/' then begin
      SetLength(ASegments, Count + 1);
      ASegments[Count] := Copy(APath, StartAt, I - StartAt);
      Inc(Count);
      StartAt := I + 1;
    end;
  SetLength(ASegments, Count + 1);
  ASegments[Count] := Copy(APath, StartAt, Length(APath) - StartAt + 1);
end;

function MatchSegments(const APattern, APath: TStringArray;
  APatternIndex, APathIndex: SizeInt): Boolean;
var
  Current, Next: array of Boolean;
  PatternIndex, PathIndex: SizeInt;
begin
  SetLength(Current, Length(APath) + 1);
  SetLength(Next, Length(APath) + 1);
  Current[APathIndex] := True;
  for PatternIndex := APatternIndex to High(APattern) do begin
    FillChar(Next[0], Length(Next) * SizeOf(Boolean), 0);
    if APattern[PatternIndex] = '**' then begin
      Next[APathIndex] := Current[APathIndex];
      for PathIndex := APathIndex + 1 to High(APath) + 1 do
        Next[PathIndex] := Current[PathIndex] or Next[PathIndex - 1];
    end else begin
      for PathIndex := APathIndex + 1 to High(APath) + 1 do
        Next[PathIndex] := Current[PathIndex - 1] and
          MatchSegment(APattern[PatternIndex], APath[PathIndex - 1], 1, 1);
    end;
    Current := Copy(Next);
    APathIndex := 0;
  end;
  Result := Current[Length(APath)];
end;

function GlobMatches(const APattern, APath: UTF8String): Boolean;
var
  PatternParts, PathParts: TStringArray;
begin
  ValidateGlob(APattern);
  if (APath = '') or (Pos('\', APath) > 0) or (APath[1] = '/') then Exit(False);
  RequireValidUtf8(APath, 'Glob path');
  SplitPath(APattern, PatternParts);
  SplitPath(APath, PathParts);
  Result := MatchSegments(PatternParts, PathParts, 0, 0);
end;

procedure ValidateGlob(const APattern: UTF8String);
var
  Parts: TStringArray;
  I: SizeInt;
begin
  RequireValidUtf8(APattern, 'Glob pattern');
  if (APattern = '') or (APattern[1] = '/') or (Pos('\', APattern) > 0) or
     (Pos(#0, APattern) > 0) then
    raise EOpcCoreError.Create(cekInvalidArgument, 'Glob pattern is empty or not root relative');
  SplitPath(APattern, Parts);
  for I := 0 to High(Parts) do
    if (Parts[I] = '') or (Parts[I] = '.') or (Parts[I] = '..') then
      raise EOpcCoreError.Create(cekInvalidArgument,
        'Glob pattern has an empty or escaping path component');
end;

function MatchesAny(const APatterns: TOpcStringArray; const APath: UTF8String): Boolean;
var
  I: SizeInt;
begin
  for I := 0 to High(APatterns) do
    if GlobMatches(APatterns[I], APath) then Exit(True);
  Result := False;
end;

function MatchesSourcePath(const APatterns: TOpcStringArray;
  const ALogicalName: UTF8String): Boolean;
begin
  Result := MatchesAny(APatterns, ALogicalName);
end;

function HasPattern(const APatterns: TOpcStringArray; const APattern: UTF8String): Boolean;
var
  I: SizeInt;
begin
  for I := 0 to High(APatterns) do
    if APatterns[I] = APattern then Exit(True);
  Result := False;
end;

function IsSymlink(const APath: UTF8String): Boolean;
var
  StatBuffer: Stat;
begin
  if fpLStat(PChar(APath), StatBuffer) <> 0 then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'Unable to inspect a source path: ' + string(APath));
  Result := fps_ISLNK(StatBuffer.st_mode);
end;

procedure RejectSymlinkPath(const APath: UTF8String);
var
  Path, Part: UTF8String;
  I: SizeInt;
begin
  { Inspect each existing component. lstat also finds dangling links. }
  Path := UTF8String(ExpandFileName(string(APath)));
  if (Path = '') or (Path[1] <> '/') then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'A source path is not absolute: ' + string(APath));
  Part := '/';
  I := 2;
  while I <= Length(Path) do begin
    while (I <= Length(Path)) and (Path[I] = '/') do Inc(I);
    if I > Length(Path) then Break;
    while (I <= Length(Path)) and (Path[I] <> '/') do begin
      Part := Part + Path[I];
      Inc(I);
    end;
    if IsSymlink(Part) then
      raise EOpcCoreError.Create(cekInvalidArgument,
        'A source path has a symbolic link component: ' + string(Part));
    Part := IncludeTrailingPathDelimiter(string(Part));
  end;
end;

function IsWithinPath(const APath, ADirectory: UTF8String): Boolean;
var
  Prefix: UTF8String;
begin
  Prefix := ExcludeTrailingPathDelimiter(ExpandFileName(string(ADirectory)));
  Result := (APath = Prefix) or
    ((Length(APath) > Length(Prefix)) and
     (Copy(APath, 1, Length(Prefix)) = Prefix) and
     (APath[Length(Prefix) + 1] = PathDelim));
end;

procedure AddCandidate(var AItems: TFileCandidateArray; var ACount,
  ACapacity: SizeInt; const AName, APath, ARelativePath: UTF8String;
  var AUsedBytes: QWord; AMaximumBytes: QWord);
begin
  if AUsedBytes > AMaximumBytes then
    raise EOpcServiceError.Create(secResourceLimitExceeded,
      'Source path records exceed the discovery memory budget');
  if QWord(Length(AName)) + QWord(Length(APath)) +
     QWord(Length(ARelativePath)) + 512 > AMaximumBytes - AUsedBytes then
    raise EOpcServiceError.Create(secResourceLimitExceeded,
      'Source path records exceed the discovery memory budget');
  if ACount = ACapacity then begin
    if ACapacity = 0 then ACapacity := 1 else ACapacity := ACapacity * 2;
    SetLength(AItems, ACapacity);
  end;
  AItems[ACount].Name := AName;
  AItems[ACount].Path := APath;
  AItems[ACount].RelativePath := ARelativePath;
  Inc(ACount);
  Inc(AUsedBytes, QWord(Length(AName)) + QWord(Length(APath)) +
    QWord(Length(ARelativePath)) + 512);
end;

function JoinLogical(const APrefix, ARelative: UTF8String): UTF8String;
var
  Combined: UTF8String;
begin
  if APrefix = '' then Combined := ARelative
  else if ARelative = '' then Combined := APrefix
  else Combined := APrefix + '/' + ARelative;
  Result := NormalizeNFC(Combined);
  RequireCanonicalDocumentName(Result);
end;

procedure WalkRoot(const ARootPath, ALogicalPrefix, ARelative: UTF8String;
  const AConfig: TDiscoveryConfig; var AItems: TFileCandidateArray;
  var ACount, ACapacity: SizeInt; var AUsedBytes: QWord;
  AMaximumBytes: QWord);
var
  Search: TSearchRec;
  Directory, ChildPath, RelativePath, LogicalName: UTF8String;
  FindResult: LongInt;
  I: SizeInt;
  Excluded: Boolean;
begin
  if ARelative = '' then Directory := ARootPath
  else Directory := IncludeTrailingPathDelimiter(string(ARootPath)) + string(ARelative);
  FindResult := FindFirst(IncludeTrailingPathDelimiter(string(Directory)) + '*',
    faAnyFile or faSymLink, Search);
  if FindResult <> 0 then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'Unable to read a source directory: ' + string(Directory));
  try
    repeat
      if (Search.Name = '.') or (Search.Name = '..') then Continue;
      if ARelative = '' then RelativePath := UTF8String(Search.Name)
      else RelativePath := ARelative + '/' + UTF8String(Search.Name);
      ChildPath := IncludeTrailingPathDelimiter(string(Directory)) + UTF8String(Search.Name);
      LogicalName := JoinLogical(ALogicalPrefix, RelativePath);
      { The policy applies to excluded paths too. }
      if IsSymlink(ChildPath) then
        raise EOpcCoreError.Create(cekInvalidArgument,
          'Source roots contain a symbolic link: ' + string(RelativePath));
      Excluded := MatchesSourcePath(AConfig.DocumentExcludes, LogicalName);
      if Excluded then Continue;
      for I := 0 to High(AConfig.OutputDirectories) do
        if IsWithinPath(ExpandFileName(string(ChildPath)),
          AConfig.OutputDirectories[I]) then begin
          Excluded := True;
          Break;
        end;
      if Excluded then Continue;
      if (Search.Attr and faDirectory) <> 0 then
        WalkRoot(ARootPath, ALogicalPrefix, RelativePath, AConfig,
          AItems, ACount, ACapacity, AUsedBytes, AMaximumBytes)
      else begin
        if MatchesSourcePath(AConfig.SearchIncludes, LogicalName) and
           not MatchesSourcePath(AConfig.DocumentIncludes, LogicalName) then
          raise EOpcCoreError.Create(cekInvalidArgument,
            'A search pattern selects a document excluded from publication');
        if MatchesSourcePath(AConfig.DocumentIncludes, LogicalName) then
          AddCandidate(AItems, ACount, ACapacity, LogicalName,
            UTF8String(ExpandFileName(string(ChildPath))), RelativePath,
            AUsedBytes, AMaximumBytes);
      end;
    until FindNext(Search) <> 0;
  finally
    FindClose(Search);
  end;
end;

function CandidateLess(const ALeft, ARight: TFileCandidate): Boolean;
begin
  Result := (ALeft.Name < ARight.Name) or
    ((ALeft.Name = ARight.Name) and (ALeft.Path < ARight.Path));
end;

procedure QuickSortCandidates(var AItems: TFileCandidateArray;
  ALeft, ARight: SizeInt);
var
  I, J: SizeInt;
  Pivot, Value: TFileCandidate;
begin
  I := ALeft;
  J := ARight;
  Pivot := AItems[(ALeft + ARight) div 2];
  repeat
    while CandidateLess(AItems[I], Pivot) do Inc(I);
    while CandidateLess(Pivot, AItems[J]) do Dec(J);
    if I <= J then begin
      Value := AItems[I];
      AItems[I] := AItems[J];
      AItems[J] := Value;
      Inc(I);
      Dec(J);
    end;
  until I > J;
  if ALeft < J then QuickSortCandidates(AItems, ALeft, J);
  if I < ARight then QuickSortCandidates(AItems, I, ARight);
end;

procedure SortCandidates(var AItems: TFileCandidateArray; ACount: SizeInt);
begin
  if ACount > 1 then QuickSortCandidates(AItems, 0, ACount - 1);
end;

function SameBytes(const ALeft, ARight: TBytes): Boolean;
begin
  if Length(ALeft) <> Length(ARight) then Exit(False);
  if Length(ALeft) = 0 then Exit(True);
  Result := CompareByte(ALeft[0], ARight[0], Length(ALeft)) = 0;
end;

function ReadBytes(const APath: UTF8String): TBytes;
var
  FileDescriptor, BytesRead: cint;
  FileStat, PathStat: Stat;
  Offset, Size: SizeInt;
begin
  if fpLStat(PChar(APath), PathStat) <> 0 then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'A source path changed before it was opened: ' + string(APath));
  if not fps_ISREG(PathStat.st_mode) then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'A source path is not a regular file: ' + string(APath));
  FileDescriptor := fpOpen(PChar(APath), O_RDONLY or OPC_O_NOFOLLOW);
  if FileDescriptor < 0 then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'Cannot open a source file without following links: ' + string(APath));
  try
    if (fpFStat(FileDescriptor, FileStat) <> 0) or
       not fps_ISREG(FileStat.st_mode) then
      raise EOpcCoreError.Create(cekInvalidArgument,
        'A source path is not a regular file: ' + string(APath));
    if (PathStat.st_dev <> FileStat.st_dev) or
       (PathStat.st_ino <> FileStat.st_ino) then
      raise EOpcCoreError.Create(cekInvalidArgument,
        'A source path changed while it was opened: ' + string(APath));
    if FileStat.st_size > 4 * 1024 * 1024 then
      raise EOpcCoreError.Create(cekInvalidArgument,
        'A source document exceeds the 4 MiB limit: ' + string(APath));
    if (FileStat.st_size < 0) or (FileStat.st_size > High(SizeInt)) then
      raise EOpcCoreError.Create(cekInvalidArgument, 'A source document has an invalid size');
    Size := SizeInt(FileStat.st_size);
    SetLength(Result, Size);
    Offset := 0;
    while Offset < Size do begin
      BytesRead := fpRead(FileDescriptor, Result[Offset], Size - Offset);
      if BytesRead < 0 then begin
        if fpgeterrno = ESysEINTR then Continue;
        raise EOpcCoreError.Create(cekInvalidArgument,
          'A source document could not be read: ' + string(APath));
      end;
      if BytesRead = 0 then
        raise EOpcCoreError.Create(cekInvalidArgument,
          'A source document changed while it was read: ' + string(APath));
      Inc(Offset, BytesRead);
    end;
  finally
    fpClose(FileDescriptor);
  end;
end;

function BytesAsUtf8(const ABytes: TBytes): UTF8String;
var
  I: SizeInt;
begin
  SetLength(Result, Length(ABytes));
  for I := 0 to High(ABytes) do Result[I + 1] := AnsiChar(ABytes[I]);
  RequireValidUtf8(Result, 'Source document');
end;

function IsOutputPath(const APath: UTF8String;
  const AOutputDirectories: TOpcStringArray): Boolean;
var
  I: SizeInt;
begin
  for I := 0 to High(AOutputDirectories) do
    if IsWithinPath(ExpandFileName(string(APath)), AOutputDirectories[I]) then
      Exit(True);
  Result := False;
end;

function DiscoverRootSources(const AConfig: TDiscoveryConfig;
  AMaximumRetainedBytes: QWord): TDiscoveredSourceArray;
const
  ROOT_NAMES: array[0..1] of UTF8String = ('README.md', 'llm.txt');
var
  I, J, K, ExistingIndex: SizeInt;
  RetainedBytes, FileBytes, RemainingBytes: QWord;
  RootPath, CandidatePath: UTF8String;
  RootStat, CandidateStat: Stat;
  Source: TDiscoveredSource;
  CandidateBytes: TBytes;
begin
  Result := nil;
  RetainedBytes := 0;
  for I := 0 to High(AConfig.DocumentExcludes) do
    ValidateGlob(AConfig.DocumentExcludes[I]);
  for I := 0 to High(AConfig.SourceRoots) do begin
    if NormalizeNFC(AConfig.SourceRoots[I].LogicalPrefix) <> '' then Continue;
    RootPath := UTF8String(ExpandFileName(string(AConfig.SourceRoots[I].Path)));
    RejectSymlinkPath(RootPath);
    if fpLStat(PChar(RootPath), RootStat) <> 0 then
      raise EOpcCoreError.Create(cekInvalidArgument,
        'A required source root does not exist: ' + string(AConfig.SourceRoots[I].Path));
    if not fps_ISDIR(RootStat.st_mode) then
      raise EOpcCoreError.Create(cekInvalidArgument,
        'A source root is not a directory: ' + string(AConfig.SourceRoots[I].Path));
    for J := 0 to High(ROOT_NAMES) do begin
      CandidatePath := UTF8String(IncludeTrailingPathDelimiter(string(RootPath)) +
        string(ROOT_NAMES[J]));
      if fpLStat(PChar(CandidatePath), CandidateStat) <> 0 then begin
        if fpgeterrno = ESysENOENT then Continue;
        raise EOpcCoreError.Create(cekInvalidArgument,
          'Unable to inspect a root document: ' + string(CandidatePath));
      end;
      if fps_ISLNK(CandidateStat.st_mode) then
        raise EOpcCoreError.Create(cekInvalidArgument,
          'A root document is a symbolic link: ' + string(CandidatePath));
      if MatchesSourcePath(AConfig.DocumentExcludes, ROOT_NAMES[J]) then
        raise EOpcCoreError.Create(cekInvalidArgument,
          'A required root document is explicitly excluded: ' + string(ROOT_NAMES[J]));
      if IsOutputPath(CandidatePath, AConfig.OutputDirectories) then Continue;
      if (CandidateStat.st_size < 0) or
         (RetainedBytes > AMaximumRetainedBytes) or
         (QWord(CandidateStat.st_size) > AMaximumRetainedBytes - RetainedBytes) then
        raise EOpcServiceError.Create(secResourceLimitExceeded,
          'Root documents exceed the discovery memory budget');
      FileBytes := QWord(CandidateStat.st_size);
      CandidateBytes := ReadBytes(CandidatePath);
      Source.Name := ROOT_NAMES[J];
      Source.AbsolutePath := CandidatePath;
      Source.RawBytes := CandidateBytes;
      Source.NormalizedText := NormalizeDocumentText(BytesAsUtf8(CandidateBytes));
      Source.ContentSha256 := DigestToHex(Sha256Bytes(CandidateBytes));
      Source.SourceID := ComputeSourceID(Source.Name, CandidateBytes);
      Source.Searchable := False;
      Source.Optional := False;
      ExistingIndex := -1;
      for K := 0 to High(Result) do
        if Result[K].Name = Source.Name then begin
          ExistingIndex := K;
          Break;
        end;
      if ExistingIndex >= 0 then begin
        if not SameBytes(Result[ExistingIndex].RawBytes, CandidateBytes) then
          raise EOpcCoreError.Create(cekInvalidArgument,
            'Source roots map different bytes to the same logical root document');
        Continue;
      end;
      if RetainedBytes > AMaximumRetainedBytes then
        raise EOpcServiceError.Create(secResourceLimitExceeded,
          'Root documents exceed the discovery memory budget');
      RemainingBytes := AMaximumRetainedBytes - RetainedBytes;
      if (RemainingBytes < 512) or
         (FileBytes > RemainingBytes - 512) then
        raise EOpcServiceError.Create(secResourceLimitExceeded,
          'Root documents exceed the discovery memory budget');
      Inc(RetainedBytes, FileBytes + QWord(Length(Source.NormalizedText)) + 512);
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Source;
    end;
  end;
end;

function DiscoverSources(const AConfig: TDiscoveryConfig;
  out ADiagnostics: TDiscoveryDiagnosticArray;
  AMaximumRetainedBytes: QWord): TDiscoveredSourceArray;
var
  Candidates: TFileCandidateArray;
  CandidateCount, CandidateCapacity, I, J, GroupEnd, K: SizeInt;
  RootPath, LogicalPrefix: UTF8String;
  Source: TDiscoveredSource;
  CandidateBytes: TBytes;
  MatchedPattern: Boolean;
  RootStat: Stat;
  CandidateStat: Stat;
  RetainedBytes, FileBytes, RemainingBytes, CandidateBytesUsed: QWord;
  SourceIDs: TStringList;
begin
  if Length(AConfig.SourceRoots) = 0 then
    raise EOpcCoreError.Create(cekInvalidArgument, 'At least one source root is required');
  if Length(AConfig.DocumentIncludes) = 0 then
    raise EOpcCoreError.Create(cekInvalidArgument, 'At least one document include pattern is required');
  if Length(AConfig.SearchIncludes) = 0 then
    raise EOpcCoreError.Create(cekInvalidArgument, 'At least one search include pattern is required');
  for I := 0 to High(AConfig.DocumentIncludes) do ValidateGlob(AConfig.DocumentIncludes[I]);
  for I := 0 to High(AConfig.DocumentExcludes) do ValidateGlob(AConfig.DocumentExcludes[I]);
  for I := 0 to High(AConfig.SearchIncludes) do ValidateGlob(AConfig.SearchIncludes[I]);
  for I := 0 to High(AConfig.SearchExcludes) do ValidateGlob(AConfig.SearchExcludes[I]);
  for I := 0 to High(AConfig.OptionalDocumentIncludes) do begin
    ValidateGlob(AConfig.OptionalDocumentIncludes[I]);
    if not HasPattern(AConfig.DocumentIncludes,
      AConfig.OptionalDocumentIncludes[I]) then
      raise EOpcCoreError.Create(cekInvalidArgument,
        'An optional source pattern is not a document include pattern');
  end;
  Candidates := nil;
  CandidateCount := 0;
  CandidateCapacity := 0;
  CandidateBytesUsed := 0;
  for I := 0 to High(AConfig.SourceRoots) do begin
    RootPath := UTF8String(ExpandFileName(string(AConfig.SourceRoots[I].Path)));
    RejectSymlinkPath(RootPath);
    if fpLStat(PChar(RootPath), RootStat) <> 0 then begin
      raise EOpcCoreError.Create(cekInvalidArgument,
        'A required source root does not exist: ' + string(AConfig.SourceRoots[I].Path));
    end;
    if fps_ISLNK(RootStat.st_mode) then
      raise EOpcCoreError.Create(cekInvalidArgument, 'A source root is a symbolic link');
    if not fps_ISDIR(RootStat.st_mode) then
      raise EOpcCoreError.Create(cekInvalidArgument, 'A source root is not a directory');
    LogicalPrefix := NormalizeNFC(AConfig.SourceRoots[I].LogicalPrefix);
    if LogicalPrefix <> '' then RequireCanonicalDocumentName(LogicalPrefix);
    WalkRoot(RootPath, LogicalPrefix, '', AConfig,
      Candidates, CandidateCount, CandidateCapacity, CandidateBytesUsed,
      AMaximumRetainedBytes);
  end;
  SortCandidates(Candidates, CandidateCount);
  for I := 0 to High(AConfig.DocumentIncludes) do begin
    MatchedPattern := False;
    for J := 0 to CandidateCount - 1 do
      if MatchesSourcePath([AConfig.DocumentIncludes[I]], Candidates[J].Name) then begin
        MatchedPattern := True;
        Break;
      end;
    if not MatchedPattern and not HasPattern(AConfig.OptionalDocumentIncludes,
      AConfig.DocumentIncludes[I]) then
      raise EOpcCoreError.Create(cekInvalidArgument,
        'A required document include pattern has no source files: ' +
        string(AConfig.DocumentIncludes[I]));
  end;
  SetLength(Result, 0);
  ADiagnostics := nil;
  RetainedBytes := CandidateBytesUsed;
  SourceIDs := TStringList.Create;
  try
    SourceIDs.Sorted := True;
    SourceIDs.Duplicates := dupError;
    I := 0;
    while I < CandidateCount do begin
      GroupEnd := I + 1;
      while (GroupEnd < CandidateCount) and
        (Candidates[GroupEnd].Name = Candidates[I].Name) do Inc(GroupEnd);
      Source.Name := Candidates[I].Name;
      Source.AbsolutePath := Candidates[I].Path;
      Source.Optional := False;
      for J := 0 to High(AConfig.OptionalDocumentIncludes) do
        if MatchesSourcePath([AConfig.OptionalDocumentIncludes[J]], Source.Name) then
          Source.Optional := True;
      for J := 0 to High(AConfig.DocumentIncludes) do
        if MatchesSourcePath([AConfig.DocumentIncludes[J]], Source.Name) and
           not HasPattern(AConfig.OptionalDocumentIncludes,
             AConfig.DocumentIncludes[J]) then
          Source.Optional := False;
      MatchedPattern := False;
      for K := I to GroupEnd - 1 do begin
        try
          if (fpLStat(PChar(string(Candidates[K].Path)), CandidateStat) <> 0) or
             not fps_ISREG(CandidateStat.st_mode) or
             (CandidateStat.st_size < 0) then
            raise EOpcCoreError.Create(cekInvalidArgument,
              'A source candidate changed before it was read');
          FileBytes := QWord(CandidateStat.st_size);
          if RetainedBytes > AMaximumRetainedBytes then
            raise EOpcServiceError.Create(secResourceLimitExceeded,
              'Source documents exceed the discovery memory budget');
          RemainingBytes := AMaximumRetainedBytes - RetainedBytes;
          if (RemainingBytes < 512) or
             (FileBytes > RemainingBytes - 512) then
            raise EOpcServiceError.Create(secResourceLimitExceeded,
              'Source documents exceed the discovery memory budget');
          CandidateBytes := ReadBytes(Candidates[K].Path);
          if not MatchedPattern then begin
            Source.RawBytes := CandidateBytes;
            Source.AbsolutePath := Candidates[K].Path;
            MatchedPattern := True;
          end else if not SameBytes(Source.RawBytes, CandidateBytes) then
            raise EOpcCoreError.Create(cekInvalidArgument,
              'Source roots map different bytes to the same logical document name');
        except
          on E: EOpcCoreError do begin
            if not Source.Optional then raise;
            MatchedPattern := False;
            SetLength(ADiagnostics, Length(ADiagnostics) + 1);
            ADiagnostics[High(ADiagnostics)].Name := Source.Name;
            ADiagnostics[High(ADiagnostics)].Code := 'optional_source_skipped';
            ADiagnostics[High(ADiagnostics)].MessageText := UTF8String(E.Message);
            Break;
          end;
          on E: EInOutError do begin
            if not Source.Optional then raise;
            MatchedPattern := False;
            SetLength(ADiagnostics, Length(ADiagnostics) + 1);
            ADiagnostics[High(ADiagnostics)].Name := Source.Name;
            ADiagnostics[High(ADiagnostics)].Code := 'optional_source_skipped';
            ADiagnostics[High(ADiagnostics)].MessageText := UTF8String(E.Message);
            Break;
          end;
        end;
      end;
      if not MatchedPattern then begin
        I := GroupEnd;
        Continue;
      end;
      try
        Source.NormalizedText := NormalizeDocumentText(BytesAsUtf8(Source.RawBytes));
      except
        on E: EOpcCoreError do begin
          if not Source.Optional then raise;
          SetLength(ADiagnostics, Length(ADiagnostics) + 1);
          ADiagnostics[High(ADiagnostics)].Name := Source.Name;
          ADiagnostics[High(ADiagnostics)].Code := 'optional_source_skipped';
          ADiagnostics[High(ADiagnostics)].MessageText := UTF8String(E.Message);
          I := GroupEnd;
          Continue;
        end;
      end;
      FileBytes := QWord(Length(Source.RawBytes));
      if RetainedBytes > AMaximumRetainedBytes then
        raise EOpcServiceError.Create(secResourceLimitExceeded,
          'Source documents exceed the discovery memory budget');
      RemainingBytes := AMaximumRetainedBytes - RetainedBytes;
      if (RemainingBytes < FileBytes + 512) or
         (QWord(Length(Source.NormalizedText)) > RemainingBytes - FileBytes - 512) then
        raise EOpcServiceError.Create(secResourceLimitExceeded,
          'Source documents exceed the discovery memory budget');
      Inc(RetainedBytes, FileBytes + QWord(Length(Source.NormalizedText)) + 512);
      Source.ContentSha256 := DigestToHex(Sha256Bytes(Source.RawBytes));
      Source.SourceID := ComputeSourceID(Source.Name, Source.RawBytes);
      Source.Searchable := MatchesSourcePath(AConfig.SearchIncludes, Source.Name) and
        not MatchesSourcePath(AConfig.SearchExcludes, Source.Name);
      if Source.Searchable and not MatchesSourcePath(AConfig.DocumentIncludes,
        Source.Name) then
        raise EOpcCoreError.Create(cekInvalidArgument,
          'A searchable document is not publishable');
      if SourceIDs.IndexOf(string(Source.SourceID)) >= 0 then
        raise EOpcCoreError.Create(cekInvalidArgument,
          'Two logical documents have the same source identity');
      SourceIDs.Add(string(Source.SourceID));
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Source;
      I := GroupEnd;
    end;
  finally
    SourceIDs.Free;
  end;
end;

end.
