{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: document_resolver
notes:
  - the catalog contains packaged document identities only
  - directory defaults use README.md before llm.txt
---
}
unit Opc.Ingest.Resolver;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  Opc.Core.Interfaces, Opc.Core.Types, Opc.Ingest.Config;

type
  TNavigationResolver = class(TInterfacedObject, IDocumentResolver)
  private
    FDocuments: array of TDocument;
    FAliases: TBuildAliasArray;
    FRootName: UTF8String;
    function FindDocument(const AName: UTF8String): SizeInt;
    function FindAlias(const AName: UTF8String): SizeInt;
    function ResolveCanonical(const AName: UTF8String;
      AAllowDirectory: Boolean): SizeInt;
    function FindNormalized(const AName: UTF8String;
      AIsDirectory: Boolean): SizeInt;
    function ResolvedAt(AIndex: SizeInt): TResolvedDocumentName;
  public
    constructor Create(const ADocuments: array of TDocument;
      const AAliases: TBuildAliasArray);
    function ResolveName(const AName: UTF8String): TResolvedDocumentName;
    function ResolveLinkTarget(const ASourceCanonicalName,
      ARawTarget: UTF8String): TDocumentReference;
    function ResolveRootName: TResolvedDocumentName;
  end;

implementation

uses
  SysUtils, Opc.Core.Errors, Opc.Core.Paths, Opc.Core.Utf8;

function IsDefaultName(const AName: UTF8String): Boolean;
var
  Slash: SizeInt;
begin
  Slash := LastDelimiter('/', string(AName));
  Result := (Copy(AName, Slash + 1, MaxInt) = 'README.md') or
    (Copy(AName, Slash + 1, MaxInt) = 'llm.txt');
end;

function IsExternalUri(const AValue: UTF8String): Boolean;
var
  I: SizeInt;
begin
  Result := False;
  if (Length(AValue) < 2) or not (AValue[1] in ['A'..'Z', 'a'..'z']) then Exit;
  I := 2;
  while I <= Length(AValue) do begin
    if AValue[I] = ':' then Exit(True);
    if not (AValue[I] in ['A'..'Z', 'a'..'z', '0'..'9', '+', '.', '-']) then Exit;
    Inc(I);
  end;
end;

function DecodePercent(const AValue: UTF8String): UTF8String;
var
  I, HiNibble, LoNibble: SizeInt;
  C: AnsiChar;
begin
  Result := '';
  I := 1;
  while I <= Length(AValue) do begin
    if AValue[I] <> '%' then begin
      Result := Result + AValue[I];
      Inc(I);
      Continue;
    end;
    if I + 2 > Length(AValue) then
      raise EOpcCoreError.Create(cekInvalidName, 'Reference has an incomplete percent escape');
    HiNibble := StrToIntDef('$' + string(Copy(AValue, I + 1, 1)), -1);
    LoNibble := StrToIntDef('$' + string(Copy(AValue, I + 2, 1)), -1);
    if (HiNibble < 0) or (HiNibble > 15) or (LoNibble < 0) or (LoNibble > 15) then
      raise EOpcCoreError.Create(cekInvalidName, 'Reference has an invalid percent escape');
    C := AnsiChar((HiNibble shl 4) or LoNibble);
    Result := Result + C;
    Inc(I, 3);
  end;
  RequireValidUtf8(Result, 'Reference component');
end;

function SplitTarget(const ARawTarget: UTF8String; out APath,
  AAnchor: UTF8String; out AHasAnchor: Boolean): UTF8String;
var
  HashAt, QueryAt, PathEnd: SizeInt;
begin
  HashAt := Pos('#', string(ARawTarget));
  QueryAt := Pos('?', string(ARawTarget));
  PathEnd := Length(ARawTarget) + 1;
  AHasAnchor := HashAt > 0;
  if HashAt > 0 then begin
    AAnchor := DecodePercent(Copy(ARawTarget, HashAt + 1, MaxInt));
    PathEnd := HashAt;
  end else AAnchor := '';
  if (QueryAt > 0) and (QueryAt < PathEnd) then PathEnd := QueryAt;
  APath := Copy(ARawTarget, 1, PathEnd - 1);
  Result := ARawTarget;
end;

constructor TNavigationResolver.Create(const ADocuments: array of TDocument;
  const AAliases: TBuildAliasArray);
var
  I, J, TargetIndex, RootIndex: SizeInt;
  Name: UTF8String;
begin
  inherited Create;
  SetLength(FDocuments, Length(ADocuments));
  for I := 0 to High(ADocuments) do begin
    RequireCanonicalDocumentName(ADocuments[I].Name);
    for J := 0 to I - 1 do
      if ADocuments[J].Name = ADocuments[I].Name then
        raise EOpcCoreError.Create(cekInvalidArgument,
          'The document catalog has a duplicate canonical name');
    FDocuments[I] := ADocuments[I];
  end;
  FAliases := Copy(AAliases);
  for I := 0 to High(FAliases) do begin
    Name := FAliases[I].Name;
    RequireCanonicalDocumentName(Name);
    RequireCanonicalDocumentName(FAliases[I].Target);
    if FindDocument(Name) >= 0 then
      raise EOpcCoreError.Create(cekInvalidArgument, 'An alias shadows a document name');
    if IsDefaultName(Name) then
      raise EOpcCoreError.Create(cekInvalidArgument, 'An alias shadows a directory default');
    for J := 0 to I - 1 do
      if FAliases[J].Name = Name then
        raise EOpcCoreError.Create(cekInvalidArgument, 'The alias catalog has a duplicate name');
    for J := 0 to High(FAliases) do
      if FAliases[J].Name = FAliases[I].Target then
        raise EOpcCoreError.Create(cekInvalidArgument, 'Alias chains are not allowed');
    TargetIndex := FindDocument(FAliases[I].Target);
    if TargetIndex < 0 then
      raise EOpcCoreError.Create(cekInvalidArgument, 'An alias target is not publishable');
  end;

  RootIndex := FindDocument('README.md');
  if RootIndex >= 0 then FRootName := 'README.md'
  else begin
    RootIndex := FindDocument('llm.txt');
    if RootIndex >= 0 then FRootName := 'llm.txt'
    else FRootName := '';
  end;
end;

function TNavigationResolver.FindDocument(const AName: UTF8String): SizeInt;
var
  I: SizeInt;
begin
  for I := 0 to High(FDocuments) do
    if FDocuments[I].Name = AName then Exit(I);
  Result := -1;
end;

function TNavigationResolver.FindAlias(const AName: UTF8String): SizeInt;
var
  I: SizeInt;
begin
  for I := 0 to High(FAliases) do
    if FAliases[I].Name = AName then Exit(I);
  Result := -1;
end;

function TNavigationResolver.ResolveCanonical(const AName: UTF8String;
  AAllowDirectory: Boolean): SizeInt;
var
  Name: UTF8String;
  IsDirectory: Boolean;
begin
  Result := FindDocument(AName);
  if Result >= 0 then Exit;
  Result := FindAlias(AName);
  if Result >= 0 then Exit(FindDocument(FAliases[Result].Target));
  Name := NormalizeDocumentName(AName, IsDirectory);
  if IsDirectory and not AAllowDirectory then Exit(-1);
  Result := FindNormalized(Name, IsDirectory);
end;

function TNavigationResolver.FindNormalized(const AName: UTF8String;
  AIsDirectory: Boolean): SizeInt;
var
  DirectoryName: UTF8String;
begin
  if AIsDirectory then begin
    DirectoryName := AName;
    if DirectoryName = '/' then DirectoryName := ''
    else if (DirectoryName <> '') and
      (DirectoryName[Length(DirectoryName)] = '/') then
      Delete(DirectoryName, Length(DirectoryName), 1);
    if DirectoryName = '' then Result := FindDocument('README.md')
    else Result := FindDocument(DirectoryName + '/README.md');
    if Result < 0 then begin
      if DirectoryName = '' then Result := FindDocument('llm.txt')
      else Result := FindDocument(DirectoryName + '/llm.txt');
    end;
    Exit;
  end;
  Result := FindDocument(AName);
  if Result < 0 then begin
    Result := FindAlias(AName);
    if Result >= 0 then Result := FindDocument(FAliases[Result].Target);
  end;
end;

function EscapeCatalogPercents(const AName: UTF8String): UTF8String;
var
  I: SizeInt;
begin
  Result := '';
  for I := 1 to Length(AName) do begin
    if AName[I] = '%' then Result := Result + '%25'
    else Result := Result + AName[I];
  end;
end;

function TNavigationResolver.ResolvedAt(AIndex: SizeInt): TResolvedDocumentName;
begin
  Result.Name := FDocuments[AIndex].Name;
  Result.SourceID := FDocuments[AIndex].SourceID;
  Result.CanonicalUri := FDocuments[AIndex].CanonicalUri;
end;

function TNavigationResolver.ResolveName(const AName: UTF8String): TResolvedDocumentName;
var
  Index: SizeInt;
begin
  Index := ResolveCanonical(AName, True);
  if Index < 0 then
    raise EOpcServiceError.Create(secDocumentNotFound, 'The document name is not published');
  Result := ResolvedAt(Index);
end;

function TNavigationResolver.ResolveLinkTarget(const ASourceCanonicalName,
  ARawTarget: UTF8String): TDocumentReference;
var
  Path, Anchor, Joined, Canonical: UTF8String;
  SourceIndex, TargetIndex, SlashAt: SizeInt;
  IsDirectory, HasAnchor: Boolean;
begin
  Result := Default(TDocumentReference);
  Result.Kind := drkMarkdownLink;
  Result.OriginalTarget := ARawTarget;
  Result.OriginChunkID := TOpcOptionalString.None;
  Result.TargetSourceID := TOpcOptionalString.None;
  Result.LabelText := TOpcOptionalString.None;
  Result.Anchor := TOpcOptionalString.None;
  Result.ExternalUri := TOpcOptionalString.None;
  Result.AvailabilityReason := TOpcOptionalString.None;
  HasAnchor := False;
  SourceIndex := FindDocument(ASourceCanonicalName);
  if SourceIndex < 0 then
    raise EOpcCoreError.Create(cekInvalidArgument, 'The reference source is not in the catalog');
  Result.OriginSourceID := FDocuments[SourceIndex].SourceID;

  if IsExternalUri(ARawTarget) then begin
    Result.Name := ARawTarget;
    Result.ExternalUri := TOpcOptionalString.Some(ARawTarget);
    Result.AvailabilityReason := TOpcOptionalString.Some('external_uri');
    Exit;
  end;

  try
    Path := ARawTarget;
    SplitTarget(ARawTarget, Path, Anchor, HasAnchor);
    if Path = '' then begin
      Joined := ASourceCanonicalName;
      IsDirectory := False;
      Canonical := ASourceCanonicalName;
      TargetIndex := SourceIndex;
    end
    else if Path[1] = '/' then Joined := Path
    else begin
      SlashAt := LastDelimiter('/', string(ASourceCanonicalName));
      if SlashAt = 0 then Joined := Path
      else Joined := EscapeCatalogPercents(
        Copy(ASourceCanonicalName, 1, SlashAt)) + Path;
    end;
    if Path <> '' then begin
      Canonical := NormalizeDocumentName(Joined, IsDirectory);
      TargetIndex := FindNormalized(Canonical, IsDirectory);
    end;
    Result.Name := Canonical;
    if TargetIndex >= 0 then begin
      Result.Name := FDocuments[TargetIndex].Name;
      Result.TargetSourceID := TOpcOptionalString.Some(FDocuments[TargetIndex].SourceID);
      Result.Available := True;
    end else begin
      Result.Available := False;
      Result.AvailabilityReason := TOpcOptionalString.Some('not_published');
    end;
  except
    on E: EOpcCoreError do begin
      Result.Name := Path;
      Result.Available := False;
      Result.AvailabilityReason := TOpcOptionalString.Some('invalid_target');
    end;
  end;
  if HasAnchor then Result.Anchor := TOpcOptionalString.Some(Anchor);
end;

function TNavigationResolver.ResolveRootName: TResolvedDocumentName;
var
  Index: SizeInt;
begin
  if FRootName = '' then
    raise EOpcServiceError.Create(secRootDocumentNotFound, 'No root document is published');
  Index := FindDocument(FRootName);
  Result := ResolvedAt(Index);
end;

end.
