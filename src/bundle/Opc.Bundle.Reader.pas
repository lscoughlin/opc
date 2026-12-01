{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: immutable_bundle_reader
notes:
  - this exposes only verified read-only bundle artifacts
  - canonical document reads use packaged identities and references
---
}
unit Opc.Bundle.Reader;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  Opc.Core.Interfaces, Opc.Core.Types, Opc.Store.SQLite.API,
  Opc.Vector.Usearch.API;

type
  IVerifiedBundle = interface(IBundleReader)
    ['{94A469C2-3397-4301-AC3C-12B181AC6924}']
    function VectorIndex: IVectorIndex;
    function DocumentResolver: IDocumentResolver;
  end;

function OpenVerifiedBundle(const ABundlePath: UTF8String;
  const AExpectedDigest: TOpcOptionalString;
  const ASQLiteLibrary: ISQLiteLibrary; const AUsearchAPI: IUsearchAPI;
  AMaximumExactScanRows: QWord): IVerifiedBundle;

implementation

uses
  BaseUnix, Classes, SysUtils, fpjson, Opc.Bundle.Verify, Opc.Core.Errors,
  Opc.Core.Hash, Opc.Core.Json, Opc.Core.Paths, Opc.Core.Utf8, Opc.Store.SQLite.Reader,
  Opc.Vector.Exact, Opc.Vector.Matrix, Opc.Vector.Usearch;

type
  TBundleReader = class(TInterfacedObject, IVerifiedBundle, IBundleReader, IDocumentResolver)
  private
    FManifest: TBundleManifestData;
    FRoot: UTF8String;
    FSQLiteLibrary: ISQLiteLibrary;
    FStore: TSQLiteStoreReader;
    FMatrix: IVectorMatrix;
    FVectorIndex: IVectorIndex;
    FAliases: TJSONObject;
    function FindDocument(const AName: UTF8String): Boolean;
    function AliasTarget(const AName: UTF8String): UTF8String;
    function IsExternalTarget(const AValue: UTF8String): Boolean;
    function EscapePercents(const AValue: UTF8String): UTF8String;
    function DecodePercent(const AValue: UTF8String): UTF8String;
    function LookupName(const AName: UTF8String): TResolvedDocumentName;
    function ReadAliasMap: TJSONObject;
  public
    constructor Create(const ARoot: UTF8String; const AManifest: TBundleManifestData;
      const ASQLiteLibrary: ISQLiteLibrary; const AUsearchAPI: IUsearchAPI;
      AMaximumExactScanRows: QWord);
    destructor Destroy; override;
    function ManifestSnapshot: TBundleManifestData;
    function DocumentExists(const ACanonicalName: UTF8String): Boolean;
    function ReadDocumentIdentity(const ACanonicalName: UTF8String): TResolvedDocumentName;
    function ReadDocument(const ACanonicalName: UTF8String): TDocument;
    function ReadSourceByID(const ASourceID: UTF8String): TDocument;
    function ReadSourceIdentityByID(const ASourceID: UTF8String): TResolvedDocumentName;
    function ReadReferencesBySourceID(const ASourceID: UTF8String): TDocumentReferenceArray;
    function ReadDocumentByteCount(const ACanonicalName: UTF8String): QWord;
    function ReadChunkSourceIdentity(const AChunkID: UTF8String): TResolvedDocumentName;
    function ReadFrontMatter(const ACanonicalName: UTF8String): TFrontMatterResult;
    function ReadChunk(const AChunkID: UTF8String): TChunk;
    function ReadPassage(APassageID: TOpcPassageID): TPassage;
    function ReadPassages(const AChunkID: UTF8String): TPassageArray;
    function PassageScope(const AScope: TDocumentScope;
      AMaximumPassageCount: QWord): TPassageScope;
    function TextIndex: ITextIndex;
    function VectorIndex: IVectorIndex;
    function DocumentResolver: IDocumentResolver;
    function ResolveName(const AName: UTF8String): TResolvedDocumentName;
    function ResolveLinkTarget(const ASourceCanonicalName,
      ARawTarget: UTF8String): TDocumentReference;
    function ResolveRootName: TResolvedDocumentName;
  end;

function DocumentPath(const ARoot, ARelative: UTF8String): UTF8String;
begin
  Result := IncludeTrailingPathDelimiter(ARoot) + ARelative;
end;

constructor TBundleReader.Create(const ARoot: UTF8String;
  const AManifest: TBundleManifestData; const ASQLiteLibrary: ISQLiteLibrary;
  const AUsearchAPI: IUsearchAPI; AMaximumExactScanRows: QWord);
var
  DB: ISQLiteDatabase;
  Stmt: ISQLiteStatement;
  IDs: TPassageIDArray;
  Count, I: SizeInt;
  MatrixPath: UTF8String;
begin
  inherited Create;
  FRoot := ARoot;
  FManifest := AManifest;
  FManifest.Files := Copy(AManifest.Files);
  FSQLiteLibrary := ASQLiteLibrary;
  FAliases := ReadAliasMap;
  FStore := TSQLiteStoreReader.Create(FSQLiteLibrary,
    DocumentPath(FRoot, 'documents.sqlite'));
  DB := OpenSQLiteDatabase(FSQLiteLibrary, DocumentPath(FRoot, 'documents.sqlite'),
    SQLITE_OPEN_READONLY or SQLITE_OPEN_FULLMUTEX);
  try
    Stmt := DB.Prepare('SELECT passage_id FROM passages WHERE vector_row IS NOT NULL ORDER BY vector_row');
    Count := 0;
    while Stmt.Step = SQLITE_ROW do Inc(Count);
    SetLength(IDs, Count);
    Stmt := DB.Prepare('SELECT passage_id FROM passages WHERE vector_row IS NOT NULL ORDER BY vector_row');
    I := 0;
    while Stmt.Step = SQLITE_ROW do begin
      IDs[I] := TOpcPassageID(Stmt.ColumnInt64(0));
      Inc(I);
    end;
  finally
    DB.Close;
  end;
  MatrixPath := DocumentPath(FRoot, FManifest.VectorLayout.Path);
  FMatrix := OpenVectorMatrix(MatrixPath, FManifest.VectorLayout.Dimensions,
    IDs, nil, FManifest.VectorLayout.FormatVersion);
  if FManifest.SearchProfile = spHnsw then begin
    if AUsearchAPI = nil then
      raise EOpcServiceError.Create(secSemanticUnavailable,
        'The bundle requires its declared USearch compatibility profile');
    FVectorIndex := TUsearchVectorIndex.Create(AUsearchAPI,
      DocumentPath(FRoot, 'vectors.usearch'), FManifest.Ann, FMatrix,
      AMaximumExactScanRows);
  end else
    FVectorIndex := TExactVectorIndex.Create(FMatrix, AMaximumExactScanRows);
end;

destructor TBundleReader.Destroy;
begin
  FVectorIndex := nil;
  FMatrix := nil;
  FStore.Free;
  FAliases.Free;
  FSQLiteLibrary := nil;
  inherited Destroy;
end;

function TBundleReader.ReadAliasMap: TJSONObject;
var
  DB: ISQLiteDatabase;
  Stmt: ISQLiteStatement;
  JsonValue: IOpcJsonValue;
begin
  DB := OpenSQLiteDatabase(FSQLiteLibrary, DocumentPath(FRoot, 'documents.sqlite'),
    SQLITE_OPEN_READONLY or SQLITE_OPEN_FULLMUTEX);
  try
    Stmt := DB.Prepare('SELECT value FROM metadata WHERE key=''document_aliases''');
    if Stmt.Step <> SQLITE_ROW then
      raise EOpcServiceError.Create(secBundleCorrupt, 'Document alias metadata is missing');
    JsonValue := ParseOpcJson(Stmt.ColumnText(0));
    if not JsonValue.IsObject then
      raise EOpcServiceError.Create(secBundleCorrupt, 'Document aliases are not an object');
    Result := TJSONObject(JsonValue.CloneData);
  finally
    DB.Close;
  end;
end;

function TBundleReader.ManifestSnapshot: TBundleManifestData;
begin
  Result := FManifest;
  Result.Files := Copy(FManifest.Files);
end;

function TBundleReader.FindDocument(const AName: UTF8String): Boolean;
begin
  try
    FStore.ReadDocumentIdentity(AName);
    Result := True;
  except
    on E: EOpcServiceError do begin
      if E.Code <> secDocumentNotFound then raise;
      Result := False;
    end;
    on E: EOpcCoreError do begin
      if (E.Kind <> cekInvalidName) and (E.Kind <> cekInvalidArgument) then raise;
      Result := False;
    end;
  end;
end;

function TBundleReader.AliasTarget(const AName: UTF8String): UTF8String;
var
  Value: TJSONData;
begin
  Value := FAliases.Find(string(AName));
  if (Value = nil) or (Value.JSONType <> jtString) then Exit('');
  Result := UTF8String(Value.AsString);
end;

function TBundleReader.IsExternalTarget(const AValue: UTF8String): Boolean;
var
  Colon, I: SizeInt;
  Scheme: UTF8String;
begin
  Result := False;
  Colon := Pos(':', AValue);
  if Colon < 2 then Exit;
  Scheme := Copy(AValue, 1, Colon - 1);
  if not (Scheme[1] in ['A'..'Z','a'..'z']) then Exit;
  for I := 2 to Length(Scheme) do
    if not (Scheme[I] in ['A'..'Z','a'..'z','0'..'9','+','-','.']) then Exit;
  Result := True;
end;

function TBundleReader.EscapePercents(const AValue: UTF8String): UTF8String;
var
  I: SizeInt;
begin
  Result := '';
  for I := 1 to Length(AValue) do
    if AValue[I] = '%' then Result := Result + '%25'
    else Result := Result + AValue[I];
end;

function TBundleReader.DecodePercent(const AValue: UTF8String): UTF8String;
var
  I, HiNibble, LoNibble: SizeInt;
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
    Result := Result + AnsiChar((HiNibble shl 4) or LoNibble);
    Inc(I, 3);
  end;
  RequireValidUtf8(Result, 'Reference component');
end;

function TBundleReader.LookupName(const AName: UTF8String): TResolvedDocumentName;
var
  Canonical: UTF8String;
  Directory: Boolean;
  Target: UTF8String;
begin
  Canonical := AName;
  Target := AliasTarget(Canonical);
  if Target <> '' then Canonical := Target;
  if not FindDocument(Canonical) then begin
    Canonical := NormalizeDocumentName(AName, Directory);
    if Directory then begin
      if Canonical = '/' then Canonical := 'README.md'
      else begin
        Delete(Canonical, Length(Canonical), 1);
        Canonical := Canonical + '/README.md';
      end;
      if not FindDocument(Canonical) then begin
        if Canonical = 'README.md' then Canonical := 'llm.txt'
        else Canonical := Copy(Canonical, 1, Length(Canonical) - Length('README.md')) + 'llm.txt';
      end;
    end;
    if not FindDocument(Canonical) then begin
      Target := AliasTarget(Canonical);
      if Target <> '' then Canonical := Target;
    end;
  end;
  Result := FStore.ReadDocumentIdentity(Canonical);
end;

function TBundleReader.DocumentExists(const ACanonicalName: UTF8String): Boolean;
begin
  Result := FindDocument(ACanonicalName);
end;

function TBundleReader.ReadDocumentIdentity(const ACanonicalName: UTF8String): TResolvedDocumentName;
begin
  Result := FStore.ReadDocumentIdentity(ACanonicalName);
end;

function TBundleReader.ReadDocument(const ACanonicalName: UTF8String): TDocument;
begin
  Result := FStore.ReadSource(ACanonicalName);
end;

function TBundleReader.ReadSourceByID(const ASourceID: UTF8String): TDocument;
begin
  Result := FStore.ReadSourceByID(ASourceID);
end;

function TBundleReader.ReadSourceIdentityByID(
  const ASourceID: UTF8String): TResolvedDocumentName;
begin
  Result := FStore.ReadSourceIdentityByID(ASourceID);
end;

function TBundleReader.ReadReferencesBySourceID(
  const ASourceID: UTF8String): TDocumentReferenceArray;
begin
  Result := FStore.ReadReferences(ASourceID);
end;

function TBundleReader.ReadDocumentByteCount(
  const ACanonicalName: UTF8String): QWord;
begin
  Result := FStore.ReadDocumentByteCount(ACanonicalName);
end;

function TBundleReader.ReadChunkSourceIdentity(
  const AChunkID: UTF8String): TResolvedDocumentName;
begin
  Result := FStore.ReadChunkSourceIdentity(AChunkID);
end;

function TBundleReader.ReadFrontMatter(const ACanonicalName: UTF8String): TFrontMatterResult;
var
  Stored: TStoredFrontMatter;
begin
  Stored := FStore.ReadFrontMatter(ACanonicalName);
  Result.IndexName := FManifest.IndexName;
  Result.BundleDigest := FManifest.BundleDigest;
  Result.Name := Stored.Name;
  Result.Status := Stored.Status;
  Result.Value := Stored.Value;
  Result.Diagnostic := Stored.Diagnostic;
end;

function TBundleReader.ReadChunk(const AChunkID: UTF8String): TChunk;
begin
  Result := FStore.ReadChunk(AChunkID);
end;

function TBundleReader.ReadPassage(APassageID: TOpcPassageID): TPassage;
begin
  Result := FStore.ReadPassage(APassageID);
end;

function TBundleReader.ReadPassages(const AChunkID: UTF8String): TPassageArray;
begin
  Result := FStore.ReadPassages(AChunkID);
end;

function TBundleReader.PassageScope(const AScope: TDocumentScope;
  AMaximumPassageCount: QWord): TPassageScope;
begin
  Result := FStore.PassageScope(AScope, AMaximumPassageCount);
end;

function TBundleReader.TextIndex: ITextIndex;
begin
  Result := FStore.TextIndex;
end;

function TBundleReader.VectorIndex: IVectorIndex;
begin
  Result := FVectorIndex;
end;

function TBundleReader.DocumentResolver: IDocumentResolver;
begin
  Result := Self as IDocumentResolver;
end;

function TBundleReader.ResolveName(const AName: UTF8String): TResolvedDocumentName;
begin
  Result := LookupName(AName);
end;

function TBundleReader.ResolveLinkTarget(const ASourceCanonicalName,
  ARawTarget: UTF8String): TDocumentReference;
var
  HashAt, QueryAt, PathEnd, SlashAt: SizeInt;
  Path, Anchor, SourceDir, Candidate, Target: UTF8String;
  IsDirectory: Boolean;
  HasAnchor, AnchorParsed: Boolean;
begin
  Result := Default(TDocumentReference);
  Result.Kind := drkMarkdownLink;
  Result.OriginalTarget := ARawTarget;
  Result.OriginSourceID := FStore.ReadDocumentIdentity(ASourceCanonicalName).SourceID;
  Result.OriginChunkID := TOpcOptionalString.None;
  Result.TargetSourceID := TOpcOptionalString.None;
  Result.LabelText := TOpcOptionalString.None;
  Result.Anchor := TOpcOptionalString.None;
  Result.ExternalUri := TOpcOptionalString.None;
  Result.AvailabilityReason := TOpcOptionalString.None;
  if IsExternalTarget(ARawTarget) then begin
    Result.Name := ARawTarget;
    Result.ExternalUri := TOpcOptionalString.Some(ARawTarget);
    Result.Available := False;
    Result.AvailabilityReason := TOpcOptionalString.Some('external_uri');
    Exit;
  end;
  Path := ARawTarget;
  Anchor := '';
  HasAnchor := False;
  AnchorParsed := False;
  Candidate := Path;
  try
    HashAt := Pos('#', ARawTarget);
    QueryAt := Pos('?', ARawTarget);
    PathEnd := Length(ARawTarget) + 1;
    HasAnchor := HashAt > 0;
    if HasAnchor then begin
      Anchor := DecodePercent(Copy(ARawTarget, HashAt + 1, MaxInt));
      AnchorParsed := True;
      PathEnd := HashAt;
    end;
    if (QueryAt > 0) and (QueryAt < PathEnd) then PathEnd := QueryAt;
    Path := Copy(ARawTarget, 1, PathEnd - 1);
    if Path = '' then begin
      Candidate := ASourceCanonicalName;
      IsDirectory := False;
    end else begin
      if Path[1] = '/' then Candidate := Path
      else begin
        SlashAt := LastDelimiter('/', string(ASourceCanonicalName));
        SourceDir := Copy(ASourceCanonicalName, 1, SlashAt);
        Candidate := EscapePercents(SourceDir) + Path;
      end;
      Candidate := NormalizeDocumentName(Candidate, IsDirectory);
    end;
    if IsDirectory then
      if Candidate = '/' then Candidate := 'README.md'
      else Candidate := Copy(Candidate, 1, Length(Candidate) - 1) + '/README.md';
    if not FindDocument(Candidate) then begin
      Target := AliasTarget(Candidate);
      if Target = '' then begin
        if IsDirectory then begin
          if Candidate = 'README.md' then Target := 'llm.txt'
          else Target := Copy(Candidate, 1, Length(Candidate) - Length('README.md')) + 'llm.txt';
          if not FindDocument(Target) then Target := '';
        end;
      end;
      if Target = '' then raise EOpcServiceError.Create(secDocumentNotFound, 'Missing link target');
      Candidate := Target;
    end;
    Result.Name := Candidate;
    Result.TargetSourceID := TOpcOptionalString.Some(FStore.ReadDocumentIdentity(Candidate).SourceID);
    Result.Available := True;
    if HasAnchor then Result.Anchor := TOpcOptionalString.Some(Anchor);
  except
    on E: EOpcCoreError do begin
      Result.Name := Path;
      Result.Available := False;
      Result.AvailabilityReason := TOpcOptionalString.Some('invalid_target');
    end;
    on E: EOpcServiceError do begin
      if E.Code <> secDocumentNotFound then raise;
      Result.Name := Candidate;
      Result.Available := False;
      Result.AvailabilityReason := TOpcOptionalString.Some('not_published');
    end;
  end;
  if AnchorParsed and not Result.Available then Result.Anchor := TOpcOptionalString.Some(Anchor);
end;

function TBundleReader.ResolveRootName: TResolvedDocumentName;
begin
  if not FManifest.RootDocument.HasValue then
    raise EOpcServiceError.Create(secRootDocumentNotFound, 'Bundle has no root document');
  Result := FStore.ReadDocumentIdentity(FManifest.RootDocument.Value);
end;

function OpenVerifiedBundle(const ABundlePath: UTF8String;
  const AExpectedDigest: TOpcOptionalString;
  const ASQLiteLibrary: ISQLiteLibrary; const AUsearchAPI: IUsearchAPI;
  AMaximumExactScanRows: QWord): IVerifiedBundle;
var
  Root: UTF8String;
  Manifest: TBundleManifestData;
begin
  Root := ExcludeTrailingPathDelimiter(ExpandFileName(string(ABundlePath)));
  Manifest := VerifyBundle(Root, AExpectedDigest, ASQLiteLibrary, AUsearchAPI);
  Result := TBundleReader.Create(Root, Manifest, ASQLiteLibrary, AUsearchAPI,
    AMaximumExactScanRows);
  { Bundle paths are required to remain immutable for the reader lifetime. }
  VerifyBundle(Root, TOpcOptionalString.Some(Manifest.BundleDigest), ASQLiteLibrary,
    AUsearchAPI);
end;

end.
