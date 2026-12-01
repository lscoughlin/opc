{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: core_test_doubles
notes:
  - this provides deterministic core fakes and temporary artifact helpers
---
}
unit Core.TestDoubles;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  Classes, SysUtils, Opc.Core.Cancellation, Opc.Core.Clock,
  Opc.Core.Interfaces, Opc.Core.Types;

type
  TFixedClock = class(TInterfacedObject, IOpcClock)
  private
    FWallTime: TDateTime;
    FMonotonic: QWord;
  public
    constructor Create(AWallTime: TDateTime; AMonotonicMilliseconds: QWord);
    function UtcNow: TDateTime;
    function MonotonicMilliseconds: QWord;
    procedure AdvanceMilliseconds(ADelta: QWord);
  end;

  TFakeEmbedder = class(TInterfacedObject, IEmbedder)
  private
    FProfile: TEmbeddingProfile;
    FLastDocumentInputs: TQueryArray;
    FLastQueries: TQueryArray;
    function VectorFor(const AText: UTF8String): TSingleVector;
  public
    constructor Create(const AProfile: TEmbeddingProfile);
    function Profile: TEmbeddingProfile;
    function EmbedPassages(const AInputs: TEmbeddingInputArray;
      const ACancellation: IOpcCancellationToken): TEmbeddingBatch;
    function EmbedQueries(const AQueries: TQueryArray;
      const ACancellation: IOpcCancellationToken): TEmbeddingBatch;
    function EmbedQuery(const AQuery: UTF8String;
      const ACancellation: IOpcCancellationToken): TSingleVector;
    function LastDocumentInputs: TQueryArray;
    function LastQueries: TQueryArray;
  end;

  TFakeVectorIndex = class(TInterfacedObject, IVectorIndex)
  private
    FDimensions: QWord;
    FCandidates: TVectorCandidateArray;
  public
    constructor Create(ADimensions: QWord; const ACandidates: TVectorCandidateArray);
    function Dimensions: QWord;
    function SearchNearest(const AQuery: TSingleVector;
      const AScope: TPassageScope; ATopK: QWord;
      const ACancellation: IOpcCancellationToken): TVectorCandidateArray;
  end;

  TFakeTextIndex = class(TInterfacedObject, ITextIndex)
  private
    FCandidates: TTextCandidateArray;
  public
    constructor Create(const ACandidates: TTextCandidateArray);
    function SearchCandidates(const AQuery: UTF8String;
      const AScope: TPassageScope; ACandidateLimit: QWord;
      const ACancellation: IOpcCancellationToken): TTextCandidateArray;
  end;

  TFakeDocumentResolver = class(TInterfacedObject, IDocumentResolver)
  private
    FLastName: UTF8String;
    FLastSourceName: UTF8String;
    FLastRawTarget: UTF8String;
  public
    function ResolveName(const AName: UTF8String): TResolvedDocumentName;
    function ResolveLinkTarget(const ASourceCanonicalName,
      ARawTarget: UTF8String): TDocumentReference;
    function ResolveRootName: TResolvedDocumentName;
    property LastName: UTF8String read FLastName;
    property LastSourceName: UTF8String read FLastSourceName;
    property LastRawTarget: UTF8String read FLastRawTarget;
  end;

  TFakeBundleReader = class(TInterfacedObject, IBundleReader)
  private
    FManifest: TBundleManifestData;
    FDocuments: array of TDocument;
    FChunks: array of TChunk;
    FPassages: TPassageArray;
    FTextIndex: ITextIndex;
    FBodyReadCount: QWord;
    function CloneDocument(const ADocument: TDocument): TDocument;
    function CloneChunk(const AChunk: TChunk): TChunk;
    function FindDocumentByName(const AName: UTF8String): SizeInt;
    function FindDocumentByID(const ASourceID: UTF8String): SizeInt;
    function FindChunk(const AChunkID: UTF8String): SizeInt;
  public
    constructor Create(const AManifest: TBundleManifestData;
      const ADocuments: array of TDocument; const AChunks: array of TChunk;
      const APassages: TPassageArray; const ATextIndex: ITextIndex);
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
    function BodyReadCount: QWord;
  end;

  TFakeCatalogGeneration = class(TInterfacedObject, ICatalogGeneration)
  private
    FGeneration: QWord;
    FSummary: TIndexSummary;
    FReader: IBundleReader;
    FVectorIndex: IVectorIndex;
    FEmbedder: IEmbedder;
    FReady: Boolean;
  public
    constructor Create(AGeneration: QWord; const ASummary: TIndexSummary;
      const AReader: IBundleReader; const AVectorIndex: IVectorIndex;
      const AEmbedder: IEmbedder; AReady: Boolean);
    function Generation: QWord;
    function IndexSummaries: TIndexSummaryArray;
    function Reader(const AIndexName: UTF8String): IBundleReader;
    function VectorIndex(const AIndexName: UTF8String): IVectorIndex;
    function EmbedderForIndex(const AIndexName: UTF8String): IEmbedder;
    function IsReadyForSemantic: Boolean;
  end;

  TTemporaryArtifact = class
  private
    FDirectory: string;
    class procedure RemoveTree(const ADirectory: string); static;
  public
    constructor Create;
    destructor Destroy; override;
    function WriteUtf8(const ARelativeName: string; const AText: UTF8String): string;
    function ReadUtf8(const ARelativeName: string): UTF8String;
    property Directory: string read FDirectory;
  end;

implementation

uses
  BaseUnix, UnixType, Opc.Core.Checked, Opc.Core.Errors, Opc.Core.Hash,
  Opc.Core.Utf8;

function RecipeText(const ATemplate, AHeading, ABody: UTF8String): UTF8String;
begin
  Result := UTF8String(StringReplace(string(ATemplate), '{heading}', string(AHeading), [rfReplaceAll]));
  Result := UTF8String(StringReplace(string(Result), '{body}', string(ABody), [rfReplaceAll]));
end;

function QueryRecipeText(const ATemplate, AQuery: UTF8String): UTF8String;
begin
  Result := UTF8String(StringReplace(string(ATemplate), '{query}', string(AQuery), [rfReplaceAll]));
end;

function ContainsPassageID(const AIDs: TPassageIDArray; APassageID: TOpcPassageID): Boolean;
var
  I: SizeInt;
begin
  for I := 0 to High(AIDs) do
    if AIDs[I] = APassageID then Exit(True);
  Result := False;
end;

function NameInScope(const AName: UTF8String; const AScope: TDocumentScope): Boolean;
var
  I: SizeInt;
  Prefix: UTF8String;
begin
  if AScope.IsRestricted then begin
    Result := False;
    for I := 0 to High(AScope.AuthorizedNames) do
      if AScope.AuthorizedNames[I] = AName then begin
        Result := True;
        Break;
      end;
    if not Result then Exit;
  end else
    Result := True;
  if not AScope.PathPrefix.HasValue then Exit;
  Prefix := AScope.PathPrefix.Value;
  if Prefix = '/' then Exit(True);
  while (Length(Prefix) > 0) and (Prefix[Length(Prefix)] = '/') do
    Delete(Prefix, Length(Prefix), 1);
  Result := (AName = Prefix) or
    ((Length(AName) > Length(Prefix)) and
     (Copy(AName, 1, Length(Prefix) + 1) = Prefix + '/'));
end;

constructor TFixedClock.Create(AWallTime: TDateTime; AMonotonicMilliseconds: QWord);
begin
  inherited Create;
  FWallTime := AWallTime;
  FMonotonic := AMonotonicMilliseconds;
end;

function TFixedClock.UtcNow: TDateTime;
begin
  Result := FWallTime;
end;

function TFixedClock.MonotonicMilliseconds: QWord;
begin
  Result := FMonotonic;
end;

procedure TFixedClock.AdvanceMilliseconds(ADelta: QWord);
begin
  FMonotonic := CheckedAddUInt64(FMonotonic, ADelta, 'Fake clock monotonic time');
  FWallTime := FWallTime + (ADelta / 86400000.0);
end;

constructor TFakeEmbedder.Create(const AProfile: TEmbeddingProfile);
begin
  inherited Create;
  FProfile := AProfile;
end;

function TFakeEmbedder.Profile: TEmbeddingProfile;
begin
  Result := FProfile;
end;

function TFakeEmbedder.VectorFor(const AText: UTF8String): TSingleVector;
var
  Digest: TSha256Bytes;
  I: SizeInt;
  Norm: Double;
begin
  if (FProfile.Dimensions = 0) or (FProfile.Dimensions > High(SizeInt)) then
    raise EOpcCoreError.Create(cekInvalidArgument, 'Fake embedding dimensions are invalid');
  Digest := Sha256Utf8(AText);
  Result := nil;
  SetLength(Result, SizeInt(FProfile.Dimensions));
  Norm := 0;
  for I := 0 to High(Result) do begin
    Result[I] := (Digest[I mod SizeOf(Digest)] + 1) / 256.0;
    Norm := Norm + Sqr(Result[I]);
  end;
  if FProfile.Normalization = 'l2' then begin
    Norm := Sqrt(Norm);
    for I := 0 to High(Result) do Result[I] := Result[I] / Norm;
  end;
end;

function TFakeEmbedder.EmbedPassages(const AInputs: TEmbeddingInputArray;
  const ACancellation: IOpcCancellationToken): TEmbeddingBatch;
var
  I: SizeInt;
  Prepared: UTF8String;
begin
  Result := nil;
  SetLength(Result, Length(AInputs));
  SetLength(FLastDocumentInputs, Length(AInputs));
  for I := 0 to High(AInputs) do begin
    if ACancellation <> nil then ACancellation.ThrowIfCancelled;
    Prepared := RecipeText(FProfile.DocumentRecipe, AInputs[I].Heading, AInputs[I].Text);
    FLastDocumentInputs[I] := Prepared;
    Result[I] := VectorFor(Prepared);
  end;
end;

function TFakeEmbedder.EmbedQueries(const AQueries: TQueryArray;
  const ACancellation: IOpcCancellationToken): TEmbeddingBatch;
var
  I: SizeInt;
  Prepared: UTF8String;
begin
  Result := nil;
  SetLength(Result, Length(AQueries));
  SetLength(FLastQueries, Length(AQueries));
  for I := 0 to High(AQueries) do begin
    if ACancellation <> nil then ACancellation.ThrowIfCancelled;
    Prepared := QueryRecipeText(FProfile.QueryRecipe, AQueries[I]);
    FLastQueries[I] := Prepared;
    Result[I] := VectorFor(Prepared);
  end;
end;

function TFakeEmbedder.EmbedQuery(const AQuery: UTF8String;
  const ACancellation: IOpcCancellationToken): TSingleVector;
var
  Queries: TQueryArray;
  Batch: TEmbeddingBatch;
begin
  Queries := nil;
  SetLength(Queries, 1);
  Queries[0] := AQuery;
  Batch := EmbedQueries(Queries, ACancellation);
  Result := Batch[0];
end;

function TFakeEmbedder.LastDocumentInputs: TQueryArray;
begin
  Result := Copy(FLastDocumentInputs);
end;

function TFakeEmbedder.LastQueries: TQueryArray;
begin
  Result := Copy(FLastQueries);
end;

constructor TFakeVectorIndex.Create(ADimensions: QWord;
  const ACandidates: TVectorCandidateArray);
begin
  inherited Create;
  FDimensions := ADimensions;
  FCandidates := Copy(ACandidates);
end;

function TFakeVectorIndex.Dimensions: QWord;
begin
  Result := FDimensions;
end;

function TFakeVectorIndex.SearchNearest(const AQuery: TSingleVector;
  const AScope: TPassageScope; ATopK: QWord;
  const ACancellation: IOpcCancellationToken): TVectorCandidateArray;
var
  I: SizeInt;
begin
  if Length(AQuery) <> SizeInt(FDimensions) then
    raise EOpcCoreError.Create(cekInvalidArgument, 'Vector query dimension mismatch');
  Result := nil;
  for I := 0 to High(FCandidates) do begin
    if ACancellation <> nil then ACancellation.ThrowIfCancelled;
    if AScope.IsRestricted and not ContainsPassageID(AScope.PassageIDs, FCandidates[I].PassageID) then Continue;
    if QWord(Length(Result)) >= ATopK then Break;
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := FCandidates[I];
  end;
end;

constructor TFakeTextIndex.Create(const ACandidates: TTextCandidateArray);
begin
  inherited Create;
  FCandidates := Copy(ACandidates);
end;

function TFakeTextIndex.SearchCandidates(const AQuery: UTF8String;
  const AScope: TPassageScope; ACandidateLimit: QWord;
  const ACancellation: IOpcCancellationToken): TTextCandidateArray;
var
  I: SizeInt;
begin
  RequireValidUtf8(AQuery, 'Fake text query');
  Result := nil;
  for I := 0 to High(FCandidates) do begin
    if ACancellation <> nil then ACancellation.ThrowIfCancelled;
    if AScope.IsRestricted and not ContainsPassageID(AScope.PassageIDs, FCandidates[I].PassageID) then Continue;
    if QWord(Length(Result)) >= ACandidateLimit then Break;
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := FCandidates[I];
  end;
end;

function TFakeBundleReader.CloneDocument(const ADocument: TDocument): TDocument;
begin
  Result := ADocument;
  Result.References := Copy(ADocument.References);
end;

function TFakeBundleReader.CloneChunk(const AChunk: TChunk): TChunk;
begin
  Result := AChunk;
  Result.HeadingPath := Copy(AChunk.HeadingPath);
end;

function TFakeBundleReader.FindDocumentByName(const AName: UTF8String): SizeInt;
var
  I: SizeInt;
begin
  for I := 0 to High(FDocuments) do
    if FDocuments[I].Name = AName then Exit(I);
  Result := -1;
end;

function TFakeBundleReader.FindDocumentByID(const ASourceID: UTF8String): SizeInt;
var
  I: SizeInt;
begin
  for I := 0 to High(FDocuments) do
    if FDocuments[I].SourceID = ASourceID then Exit(I);
  Result := -1;
end;

function TFakeBundleReader.FindChunk(const AChunkID: UTF8String): SizeInt;
var
  I: SizeInt;
begin
  for I := 0 to High(FChunks) do
    if FChunks[I].ChunkID = AChunkID then Exit(I);
  Result := -1;
end;

constructor TFakeBundleReader.Create(const AManifest: TBundleManifestData;
  const ADocuments: array of TDocument; const AChunks: array of TChunk;
  const APassages: TPassageArray; const ATextIndex: ITextIndex);
var
  I: SizeInt;
begin
  inherited Create;
  FManifest := AManifest;
  FManifest.Files := Copy(AManifest.Files);
  SetLength(FDocuments, Length(ADocuments));
  for I := 0 to High(ADocuments) do FDocuments[I] := CloneDocument(ADocuments[I]);
  SetLength(FChunks, Length(AChunks));
  for I := 0 to High(AChunks) do FChunks[I] := CloneChunk(AChunks[I]);
  FPassages := Copy(APassages);
  FTextIndex := ATextIndex;
end;

function TFakeBundleReader.ManifestSnapshot: TBundleManifestData;
begin
  Result := FManifest;
  Result.Files := Copy(FManifest.Files);
end;

function TFakeBundleReader.DocumentExists(const ACanonicalName: UTF8String): Boolean;
begin
  Result := FindDocumentByName(ACanonicalName) >= 0;
end;

function TFakeBundleReader.ReadDocumentIdentity(
  const ACanonicalName: UTF8String): TResolvedDocumentName;
var
  I: SizeInt;
begin
  I := FindDocumentByName(ACanonicalName);
  if I < 0 then
    raise EOpcServiceError.Create(secDocumentNotFound, 'Document was not found');
  Result.Name := FDocuments[I].Name;
  Result.SourceID := FDocuments[I].SourceID;
  Result.CanonicalUri := FDocuments[I].CanonicalUri;
end;

function TFakeBundleReader.ReadDocument(const ACanonicalName: UTF8String): TDocument;
var
  I: SizeInt;
begin
  I := FindDocumentByName(ACanonicalName);
  if I < 0 then raise EOpcServiceError.Create(secDocumentNotFound, 'Document was not found');
  Inc(FBodyReadCount);
  Result := CloneDocument(FDocuments[I]);
end;

function TFakeBundleReader.ReadSourceByID(const ASourceID: UTF8String): TDocument;
var
  I: SizeInt;
begin
  I := FindDocumentByID(ASourceID);
  if I < 0 then raise EOpcServiceError.Create(secDocumentNotFound, 'Source was not found');
  Inc(FBodyReadCount);
  Result := CloneDocument(FDocuments[I]);
end;

function TFakeBundleReader.ReadSourceIdentityByID(
  const ASourceID: UTF8String): TResolvedDocumentName;
var
  I: SizeInt;
begin
  I := FindDocumentByID(ASourceID);
  if I < 0 then
    raise EOpcServiceError.Create(secDocumentNotFound, 'Source was not found');
  Result := Default(TResolvedDocumentName);
  Result.Name := FDocuments[I].Name;
  Result.SourceID := FDocuments[I].SourceID;
  Result.CanonicalUri := FDocuments[I].CanonicalUri;
end;

function TFakeBundleReader.ReadReferencesBySourceID(
  const ASourceID: UTF8String): TDocumentReferenceArray;
var
  I: SizeInt;
begin
  I := FindDocumentByID(ASourceID);
  if I < 0 then Exit(nil);
  Result := Copy(FDocuments[I].References);
end;

function TFakeBundleReader.ReadDocumentByteCount(
  const ACanonicalName: UTF8String): QWord;
var
  I: SizeInt;
begin
  I := FindDocumentByName(ACanonicalName);
  if I < 0 then
    raise EOpcServiceError.Create(secDocumentNotFound, 'Document was not found');
  Result := FDocuments[I].ByteCount;
end;

function TFakeBundleReader.ReadChunkSourceIdentity(
  const AChunkID: UTF8String): TResolvedDocumentName;
var
  I, DocumentAt: SizeInt;
begin
  I := FindChunk(AChunkID);
  if I < 0 then raise EOpcServiceError.Create(secChunkNotFound, 'Chunk was not found');
  DocumentAt := FindDocumentByID(FChunks[I].SourceID);
  if DocumentAt < 0 then
    raise EOpcServiceError.Create(secBundleCorrupt, 'Chunk source was not found');
  Result := Default(TResolvedDocumentName);
  Result.Name := FDocuments[DocumentAt].Name;
  Result.SourceID := FDocuments[DocumentAt].SourceID;
  Result.CanonicalUri := FDocuments[DocumentAt].CanonicalUri;
end;

function TFakeBundleReader.ReadFrontMatter(const ACanonicalName: UTF8String): TFrontMatterResult;
var
  I: SizeInt;
begin
  I := FindDocumentByName(ACanonicalName);
  if I < 0 then
    raise EOpcServiceError.Create(secDocumentNotFound, 'Document was not found');
  Result.IndexName := FManifest.IndexName;
  Result.BundleDigest := FManifest.BundleDigest;
  Result.Name := FDocuments[I].Name;
  Result.Status := FDocuments[I].FrontMatterStatus;
  Result.Value := FDocuments[I].FrontMatter;
  Result.Diagnostic := FDocuments[I].FrontMatterDiagnostic;
end;

function TFakeBundleReader.ReadChunk(const AChunkID: UTF8String): TChunk;
var
  I: SizeInt;
begin
  I := FindChunk(AChunkID);
  if I < 0 then raise EOpcServiceError.Create(secChunkNotFound, 'Chunk was not found');
  Result := CloneChunk(FChunks[I]);
end;

function TFakeBundleReader.ReadPassage(APassageID: TOpcPassageID): TPassage;
var
  I: SizeInt;
begin
  for I := 0 to High(FPassages) do
    if FPassages[I].PassageID = APassageID then Exit(FPassages[I]);
  raise EOpcCoreError.Create(cekInvariantViolation, 'Passage mapping was not found');
end;

function TFakeBundleReader.ReadPassages(const AChunkID: UTF8String): TPassageArray;
var
  I: SizeInt;
begin
  Result := nil;
  for I := 0 to High(FPassages) do
    if FPassages[I].ChunkID = AChunkID then begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := FPassages[I];
    end;
end;

function TFakeBundleReader.PassageScope(const AScope: TDocumentScope;
  AMaximumPassageCount: QWord): TPassageScope;
var
  I, J, SourceIndex: SizeInt;
  IncludePassage: Boolean;
begin
  Result.PassageIDs := nil;
  Result.IsRestricted := AScope.IsRestricted or AScope.PathPrefix.HasValue;
  for I := 0 to High(FPassages) do begin
    IncludePassage := False;
    for J := 0 to High(FChunks) do
      if FChunks[J].ChunkID = FPassages[I].ChunkID then begin
        SourceIndex := FindDocumentByID(FChunks[J].SourceID);
        if SourceIndex >= 0 then IncludePassage := NameInScope(FDocuments[SourceIndex].Name, AScope);
        Break;
      end;
    if not IncludePassage then Continue;
    if QWord(Length(Result.PassageIDs)) >= AMaximumPassageCount then
      raise EOpcServiceError.Create(secResourceLimitExceeded, 'Passage scope exceeds its limit');
    SetLength(Result.PassageIDs, Length(Result.PassageIDs) + 1);
    Result.PassageIDs[High(Result.PassageIDs)] := FPassages[I].PassageID;
  end;
end;

function TFakeBundleReader.TextIndex: ITextIndex;
begin
  Result := FTextIndex;
end;

function TFakeBundleReader.BodyReadCount: QWord;
begin
  Result := FBodyReadCount;
end;

constructor TFakeCatalogGeneration.Create(AGeneration: QWord;
  const ASummary: TIndexSummary; const AReader: IBundleReader;
  const AVectorIndex: IVectorIndex; const AEmbedder: IEmbedder; AReady: Boolean);
begin
  inherited Create;
  FGeneration := AGeneration;
  FSummary := ASummary;
  FSummary.AvailableModes := Copy(ASummary.AvailableModes);
  FReader := AReader;
  FVectorIndex := AVectorIndex;
  FEmbedder := AEmbedder;
  FReady := AReady;
end;

function TFakeCatalogGeneration.Generation: QWord;
begin
  Result := FGeneration;
end;

function TFakeCatalogGeneration.IndexSummaries: TIndexSummaryArray;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0] := FSummary;
  Result[0].AvailableModes := Copy(FSummary.AvailableModes);
end;

function TFakeCatalogGeneration.Reader(const AIndexName: UTF8String): IBundleReader;
begin
  if AIndexName <> FSummary.Name then
    raise EOpcServiceError.Create(secIndexNotFound, 'Index was not found');
  Result := FReader;
end;

function TFakeCatalogGeneration.VectorIndex(const AIndexName: UTF8String): IVectorIndex;
begin
  if AIndexName <> FSummary.Name then
    raise EOpcServiceError.Create(secIndexNotFound, 'Index was not found');
  Result := FVectorIndex;
end;

function TFakeCatalogGeneration.EmbedderForIndex(const AIndexName: UTF8String): IEmbedder;
begin
  if AIndexName <> FSummary.Name then
    raise EOpcServiceError.Create(secIndexNotFound, 'Index was not found');
  if FEmbedder = nil then
    raise EOpcServiceError.Create(secSemanticUnavailable, 'Embedding profile is not available');
  Result := FEmbedder;
end;

function TFakeCatalogGeneration.IsReadyForSemantic: Boolean;
begin
  Result := FReady;
end;

function TFakeDocumentResolver.ResolveName(
  const AName: UTF8String): TResolvedDocumentName;
begin
  FLastName := AName;
  Result.Name := AName;
  Result.SourceID := 'fake-source';
  Result.CanonicalUri := TOpcOptionalString.None;
end;

function TFakeDocumentResolver.ResolveLinkTarget(
  const ASourceCanonicalName, ARawTarget: UTF8String): TDocumentReference;
begin
  FLastSourceName := ASourceCanonicalName;
  FLastRawTarget := ARawTarget;
  Result.OriginSourceID := 'fake-source';
  Result.OriginalTarget := ARawTarget;
  Result.Name := ARawTarget;
  Result.Available := False;
  Result.TargetSourceID := TOpcOptionalString.None;
  Result.ExternalUri := TOpcOptionalString.None;
  Result.AvailabilityReason := TOpcOptionalString.Some('unresolved');
end;

function TFakeDocumentResolver.ResolveRootName: TResolvedDocumentName;
begin
  Result.Name := 'README.md';
  Result.SourceID := 'fake-source';
  Result.CanonicalUri := TOpcOptionalString.None;
end;

constructor TTemporaryArtifact.Create;
var
  Candidate: string;
  Attempt: Integer;
begin
  inherited Create;
  for Attempt := 0 to 99 do begin
    Candidate := IncludeTrailingPathDelimiter(GetTempDir(False)) +
      'opc-' + IntToStr(GetTickCount64) + '-' + IntToStr(Attempt);
    if CreateDir(Candidate) then begin
      FDirectory := Candidate;
      Exit;
    end;
  end;
  raise EInOutError.Create('Cannot create temporary artifact directory');
end;

class procedure TTemporaryArtifact.RemoveTree(const ADirectory: string);
var
  Search: TSearchRec;
  Child: string;
  FindResult: Integer;
  ChildStat: Stat;
begin
  FindResult := FindFirst(IncludeTrailingPathDelimiter(ADirectory) + '*',
    faAnyFile or faSymLink, Search);
  try
    while FindResult = 0 do begin
      if (Search.Name <> '.') and (Search.Name <> '..') then begin
        Child := IncludeTrailingPathDelimiter(ADirectory) + Search.Name;
        if (fpLStat(PChar(UTF8String(Child)), ChildStat) = 0) and
           fps_ISLNK(ChildStat.st_mode) then begin
          if not DeleteFile(Child) then
            raise EInOutError.Create('Cannot remove temporary artifact link');
        end else if (Search.Attr and faDirectory) <> 0 then RemoveTree(Child)
        else if not DeleteFile(Child) then raise EInOutError.Create('Cannot remove temporary artifact file');
      end;
      FindResult := FindNext(Search);
    end;
  finally
    FindClose(Search);
  end;
  if not RemoveDir(ADirectory) then raise EInOutError.Create('Cannot remove temporary artifact directory');
end;

destructor TTemporaryArtifact.Destroy;
begin
  if (FDirectory <> '') and DirectoryExists(FDirectory) then RemoveTree(FDirectory);
  inherited Destroy;
end;

function TTemporaryArtifact.WriteUtf8(const ARelativeName: string;
  const AText: UTF8String): string;
var
  Stream: TFileStream;
  Bytes: TBytes;
  I: SizeInt;
begin
  if (ARelativeName = '') or (ExtractFileDrive(ARelativeName) <> '') or
     (ARelativeName[1] = '/') or (Pos('..', ARelativeName) > 0) then
    raise EOpcCoreError.Create(cekInvalidName, 'Temporary artifact name must be relative and contained');
  RequireValidUtf8(AText, 'Temporary artifact text');
  Result := IncludeTrailingPathDelimiter(FDirectory) + ARelativeName;
  ForceDirectories(ExtractFileDir(Result));
  Bytes := nil;
  SetLength(Bytes, Length(AText));
  for I := 1 to Length(AText) do Bytes[I - 1] := Byte(Ord(AText[I]));
  Stream := TFileStream.Create(Result, fmCreate);
  try
    if Length(Bytes) > 0 then Stream.WriteBuffer(Bytes[0], Length(Bytes));
  finally
    Stream.Free;
  end;
end;

function TTemporaryArtifact.ReadUtf8(const ARelativeName: string): UTF8String;
var
  Stream: TFileStream;
  Bytes: TBytes;
  I: SizeInt;
  FileName: string;
begin
  Bytes := nil;
  FileName := IncludeTrailingPathDelimiter(FDirectory) + ARelativeName;
  Stream := TFileStream.Create(FileName, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Bytes, Stream.Size);
    if Length(Bytes) > 0 then Stream.ReadBuffer(Bytes[0], Length(Bytes));
  finally
    Stream.Free;
  end;
  Result := '';
  SetLength(Result, Length(Bytes));
  for I := 0 to High(Bytes) do Result[I + 1] := AnsiChar(Bytes[I]);
  RequireValidUtf8(Result, 'Temporary artifact file');
end;

end.
