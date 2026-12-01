{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: retrieval_service
notes:
  - holds one runtime generation for the complete search request
  - applies authorization scope before lexical or vector candidate search
---
}
unit Opc.Retrieval.Service;

{$mode delphi}{$H+}
{$interfaces com}

interface

uses
  Opc.Core.Cancellation, Opc.Core.Interfaces, Opc.Core.Types, Opc.Runtime.Config,
  Opc.Runtime.Lifecycle;

type
  TRetrievalOptions = record
    MaximumQueryBytes: QWord;
    MaximumTopN: QWord;
    CandidateCap: QWord;
    MaximumScopePassages: QWord;
    MaximumResponseBytes: QWord;
    ProtocolEnvelopeReserve: QWord;
    SnippetBytes: QWord;
    class function Defaults: TRetrievalOptions; static;
  end;

function CreateRetrievalService(const ALifecycle: IRuntimeLifecycle;
  const AConfig: TRuntimeConfig): IRetrievalService; overload;
function CreateRetrievalService(const ALifecycle: IRuntimeLifecycle;
  const AConfig: TRuntimeConfig; const AOptions: TRetrievalOptions):
  IRetrievalService; overload;

implementation

uses
  Classes, SysUtils, fpjson, Opc.Core.Errors, Opc.Core.Json.Writer,
  Opc.Core.ResultJson, Opc.Core.Utf8, Opc.Retrieval.Ranking,
  Opc.Retrieval.Scope;

const
  DEFAULT_QUERY_BYTES = 8192;
  DEFAULT_MAXIMUM_TOP_N = 50;
  DEFAULT_CANDIDATE_CAP = 200;
  DEFAULT_MAXIMUM_SCOPE_PASSAGES = 100000;
  DEFAULT_MAXIMUM_RESPONSE_BYTES = 8388608;
  DEFAULT_PROTOCOL_ENVELOPE_RESERVE = 66560;
  DEFAULT_SNIPPET_BYTES = 1200;
  RRF_CONSTANT = 60;

function IsDirectoryQuery(const AQuery: UTF8String): Boolean; forward;

type
  TRetrievalService = class(TInterfacedObject, IRetrievalService)
  private
    FLifecycle: IRuntimeLifecycle;
    FConfig: TRuntimeConfig;
    FOptions: TRetrievalOptions;
    procedure ValidateRequest(const ARequest: TSearchRequest);
    function SearchWithScope(const ARequest: TSearchRequest;
      const AReader: IBundleReader; const AScope: TEffectiveDocumentScope;
      const APassageScope: TPassageScope; const AGeneration: ICatalogGeneration;
      const ALease: IRuntimeRequestLease): TSearchResult;
    function NavigationResult(const ARequest: TSearchRequest;
      const AReader: IBundleReader; const AResolver: IDocumentResolver;
      const AScope: TEffectiveDocumentScope;
      const AToken: IOpcCancellationToken): TSearchResult;
    function BuildHit(const AReader: IBundleReader;
      const AScope: TEffectiveDocumentScope;
      const APassage: TPassage; const AIdentity: TResolvedDocumentName;
      const AIndexName: UTF8String; const ACandidate: TRetrievalCandidate;
      AFullText: Boolean;
      AMode: TOpcSearchMode): TSearchHit;
    function FilterReferences(const AReferences: TDocumentReferenceArray;
      const AScope: TEffectiveDocumentScope): TDocumentReferenceArray;
    function Excerpt(const AText: UTF8String; AMaximumBytes: QWord;
      out ATruncated: Boolean): UTF8String;
    procedure AddWarning(var AResult: TSearchResult;
      const ACode, AMessage: UTF8String);
    function WithinResponseLimit(const AResult: TSearchResult): Boolean;
  public
    constructor Create(const ALifecycle: IRuntimeLifecycle;
      const AConfig: TRuntimeConfig; const AOptions: TRetrievalOptions);
    function Search(const ARequest: TSearchRequest;
      const AAuthorization: IAuthorizationContext;
      const ACancellation: IOpcCancellationToken): TSearchResult;
  end;

class function TRetrievalOptions.Defaults: TRetrievalOptions;
begin
  Result.MaximumQueryBytes := DEFAULT_QUERY_BYTES;
  Result.MaximumTopN := DEFAULT_MAXIMUM_TOP_N;
  Result.CandidateCap := DEFAULT_CANDIDATE_CAP;
  Result.MaximumScopePassages := DEFAULT_MAXIMUM_SCOPE_PASSAGES;
  Result.MaximumResponseBytes := DEFAULT_MAXIMUM_RESPONSE_BYTES;
  Result.ProtocolEnvelopeReserve := DEFAULT_PROTOCOL_ENVELOPE_RESERVE;
  Result.SnippetBytes := DEFAULT_SNIPPET_BYTES;
end;

constructor TRetrievalService.Create(const ALifecycle: IRuntimeLifecycle;
  const AConfig: TRuntimeConfig; const AOptions: TRetrievalOptions);
begin
  inherited Create;
  if ALifecycle = nil then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'Runtime lifecycle is required');
  if (AOptions.MaximumQueryBytes = 0) or (AOptions.MaximumTopN = 0) or
     (AOptions.MaximumTopN > DEFAULT_MAXIMUM_TOP_N) or
     (AOptions.CandidateCap = 0) or (AOptions.CandidateCap > 200) or
     (AOptions.MaximumScopePassages = 0) or
     (AOptions.MaximumResponseBytes <= AOptions.ProtocolEnvelopeReserve) or
     (AOptions.MaximumResponseBytes > QWord(High(SizeInt))) or
     (AOptions.ProtocolEnvelopeReserve < DEFAULT_PROTOCOL_ENVELOPE_RESERVE) or
     (AOptions.SnippetBytes = 0) then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'Retrieval limits are outside the supported range');
  FLifecycle := ALifecycle;
  FConfig := AConfig;
  FOptions := AOptions;
  if (FConfig.Limits.MaxQueryBytes > 0) and
     (FOptions.MaximumQueryBytes > FConfig.Limits.MaxQueryBytes) then
    FOptions.MaximumQueryBytes := FConfig.Limits.MaxQueryBytes;
  if (FConfig.Limits.MaxResponseJsonBytes > 0) and
     (FOptions.MaximumResponseBytes > FConfig.Limits.MaxResponseJsonBytes) then
    FOptions.MaximumResponseBytes := FConfig.Limits.MaxResponseJsonBytes;
  if FOptions.MaximumResponseBytes <= FOptions.ProtocolEnvelopeReserve then
    raise EOpcCoreError.Create(cekInvalidArgument,
      'Retrieval response limit is smaller than the protocol envelope reserve');
end;

procedure TRetrievalService.ValidateRequest(const ARequest: TSearchRequest);
begin
  if ARequest.IndexName = '' then
    raise EOpcServiceError.Create(secInvalidArguments,
      'Search index name is required');
  if not (ARequest.Mode in [smText, smVector, smHybrid]) then
    raise EOpcServiceError.Create(secInvalidArguments,
      'Search mode is unsupported');
  if (ARequest.TopN = 0) or (ARequest.TopN > FOptions.MaximumTopN) then
    raise EOpcServiceError.Create(secInvalidArguments,
      'Search top_n must be between 1 and the configured maximum');
  if QWord(Length(ARequest.Query)) > FOptions.MaximumQueryBytes then
    raise EOpcServiceError.Create(secQueryTooLong,
      'Search query exceeds the byte limit');
  try
    RequireValidUtf8(ARequest.Query, 'Search query');
  except
    on E: EOpcCoreError do
      if E.Kind = cekInvalidUtf8 then
        raise EOpcServiceError.Create(secInvalidArguments,
          'Search query is not valid UTF-8')
      else
        raise;
  end;
  if ARequest.Query = '' then
    raise EOpcServiceError.Create(secInvalidArguments,
      'Search query is empty');
  if Pos(#0, ARequest.Query) > 0 then
    raise EOpcServiceError.Create(secInvalidArguments,
      'Search query contains a NUL byte');
end;

procedure TRetrievalService.AddWarning(var AResult: TSearchResult;
  const ACode, AMessage: UTF8String);
var Count: SizeInt;
begin
  Count := Length(AResult.Warnings);
  SetLength(AResult.Warnings, Count + 1);
  AResult.Warnings[Count].Code := ACode;
  AResult.Warnings[Count].Message := AMessage;
end;

function TRetrievalService.WithinResponseLimit(
  const AResult: TSearchResult): Boolean;
var
  Json: TJSONObject;
  Limit: SizeInt;
begin
  Limit := SizeInt(FOptions.MaximumResponseBytes -
    FOptions.ProtocolEnvelopeReserve);
  Json := SearchValue(AResult);
  try
    try
      Result := JsonEncodedSize(Json, Limit) <= QWord(Limit);
    except
      on E: EOpcServiceError do
        if E.Code = secResponseTooLarge then Exit(False) else raise;
    end;
  finally
    Json.Free;
  end;
end;

function TRetrievalService.Excerpt(const AText: UTF8String;
  AMaximumBytes: QWord; out ATruncated: Boolean): UTF8String;
var Limit: SizeInt;
begin
  ATruncated := QWord(Length(AText)) > AMaximumBytes;
  if not ATruncated then Exit(AText);
  if AMaximumBytes > QWord(High(SizeInt)) then
    Limit := High(SizeInt)
  else
    Limit := SizeInt(AMaximumBytes);
  Result := Copy(AText, 1, Limit);
  while (Result <> '') and not IsValidUtf8(Result) do
    Delete(Result, Length(Result), 1);
end;

function TRetrievalService.FilterReferences(
  const AReferences: TDocumentReferenceArray;
  const AScope: TEffectiveDocumentScope): TDocumentReferenceArray;
var I, Count: SizeInt;
begin
  Result := nil;
  Count := 0;
  for I := 0 to High(AReferences) do begin
    if AReferences[I].ExternalUri.HasValue then begin
      if AReferences[I].ExternalUri.Value = '' then Continue;
      SetLength(Result, Count + 1);
      Result[Count] := AReferences[I];
      Inc(Count);
      Continue;
    end;
    if not IsReferenceNameInScope(AScope, AReferences[I].Name) then Continue;
    SetLength(Result, Count + 1);
    Result[Count] := AReferences[I];
    Inc(Count);
  end;
end;

function TRetrievalService.BuildHit(const AReader: IBundleReader;
  const AScope: TEffectiveDocumentScope;
  const APassage: TPassage; const AIdentity: TResolvedDocumentName;
  const AIndexName: UTF8String; const ACandidate: TRetrievalCandidate;
  AFullText: Boolean;
  AMode: TOpcSearchMode): TSearchHit;
var
  Chunk: TChunk;
  Manifest: TBundleManifestData;
  SourceReferences: TDocumentReferenceArray;
begin
  Chunk := AReader.ReadChunk(APassage.ChunkID);
  SourceReferences := AReader.ReadReferencesBySourceID(Chunk.SourceID);
  Manifest := AReader.ManifestSnapshot;
  Result := Default(TSearchHit);
  Result.IndexName := AIndexName;
  Result.BundleDigest := Manifest.BundleDigest;
  Result.ChunkID := TOpcOptionalString.Some(Chunk.ChunkID);
  Result.SourceID := Chunk.SourceID;
  Result.Name := AIdentity.Name;
  Result.HeadingPath := Copy(Chunk.HeadingPath);
  Result.CanonicalUri := AIdentity.CanonicalUri;
  if AFullText then begin
    Result.Text := Chunk.Text;
    Result.LineStart := TOpcOptionalInt64.Some(Int64(Chunk.LineStart));
    Result.LineEnd := TOpcOptionalInt64.Some(Int64(Chunk.LineEnd));
  end else begin
    Result.Text := Excerpt(APassage.Text, FOptions.SnippetBytes,
      Result.Truncated);
    Result.LineStart := TOpcOptionalInt64.Some(Int64(APassage.LineStart));
    Result.LineEnd := TOpcOptionalInt64.Some(Int64(APassage.LineEnd));
  end;
  Result.FrontMatterStatus := Chunk.FrontMatterStatus;
  Result.FrontMatter := Chunk.FrontMatter;
  Result.HasScore := True;
  Result.Score := ACandidate.Score;
  case AMode of
    smText: Result.ScoreKind := skText;
    smVector: Result.ScoreKind := skVector;
    smHybrid: Result.ScoreKind := skRrf;
  end;
  Result.References := FilterReferences(SourceReferences, AScope);
end;

function TRetrievalService.NavigationResult(const ARequest: TSearchRequest;
  const AReader: IBundleReader; const AResolver: IDocumentResolver;
  const AScope: TEffectiveDocumentScope;
  const AToken: IOpcCancellationToken): TSearchResult;
var
  Resolved: TResolvedDocumentName;
  Document: TDocument;
  ResolverOk: Boolean;
  LineCount, I: SizeInt;
  IsRoot: Boolean;
begin
  Result := Default(TSearchResult);
  Result.IndexName := ARequest.IndexName;
  Result.BundleDigest := AReader.ManifestSnapshot.BundleDigest;
  Result.EffectiveMode := emNavigation;
  if AScope.IsEmpty then Exit;
  IsRoot := ARequest.Query = '/';
  ResolverOk := False;
  try
    if IsRoot then begin
      Resolved := AResolver.ResolveRootName;
      ResolverOk := IsCanonicalNameInScope(AScope, Resolved.Name);
    end else
      ResolverOk := ResolveNameInScope(AResolver, AScope,
        ARequest.Query, Resolved);
  except
    on E: EOpcServiceError do begin
      if E.Code in [secDocumentNotFound, secRootDocumentNotFound] then
        ResolverOk := False
      else
        raise;
    end;
  end;
  if not ResolverOk then begin
    AddWarning(Result, 'directory_default_not_found',
      'No authorized default document exists at this directory path');
    Exit;
  end;
  if AToken <> nil then AToken.ThrowIfCancelled;
  Document := AReader.ReadDocument(Resolved.Name);
  SetLength(Result.Hits, 1);
  Result.Hits[0] := Default(TSearchHit);
  Result.Hits[0].IndexName := Result.IndexName;
  Result.Hits[0].BundleDigest := Result.BundleDigest;
  Result.Hits[0].SourceID := Document.SourceID;
  Result.Hits[0].Name := Document.Name;
  Result.Hits[0].CanonicalUri := Document.CanonicalUri;
  Result.Hits[0].Text := Excerpt(Document.Text, FOptions.SnippetBytes,
    Result.Hits[0].Truncated);
  Result.Hits[0].FrontMatterStatus := Document.FrontMatterStatus;
  Result.Hits[0].FrontMatter := Document.FrontMatter;
  Result.Hits[0].HasScore := False;
  Result.Hits[0].ScoreKind := skNavigation;
  Result.Hits[0].References := FilterReferences(Document.References, AScope);
  LineCount := 1;
  for I := 1 to Length(Document.Text) do
    if Document.Text[I] = #10 then Inc(LineCount);
  Result.Hits[0].LineStart := TOpcOptionalInt64.Some(1);
  Result.Hits[0].LineEnd := TOpcOptionalInt64.Some(LineCount);
  if not WithinResponseLimit(Result) then
    raise EOpcServiceError.Create(secResponseTooLarge,
      'Directory navigation result exceeds the response limit');
end;

function TRetrievalService.SearchWithScope(const ARequest: TSearchRequest;
  const AReader: IBundleReader; const AScope: TEffectiveDocumentScope;
  const APassageScope: TPassageScope; const AGeneration: ICatalogGeneration;
  const ALease: IRuntimeRequestLease): TSearchResult;
var
  Manifest: TBundleManifestData;
  TextIndex: ITextIndex;
  VectorIndex: IVectorIndex;
  Embedder: IEmbedder;
  TextCandidates: TTextCandidateArray;
  VectorCandidates: TVectorCandidateArray;
  Fused: TRetrievalCandidateArray;
  CandidateLimit, CandidateCap, InitialCount: QWord;
  FusionCap: QWord;
  QueryVector: TSingleVector;
  SemanticFallback: Boolean;
  I: SizeInt;
  SeenChunks: TStringList;
  Hit: TSearchHit;
  Resolver: IDocumentResolver;
  CandidateMode: TOpcSearchMode;
  Json: TJSONObject;
  BodyLimit: SizeInt;
  ResponseLimitReached: Boolean;
  AToken: IOpcCancellationToken;
  Passage: TPassage;
  Identity: TResolvedDocumentName;
  TextSaturated, VectorSaturated: Boolean;
begin
  AToken := ALease.CancellationToken;
  Manifest := AReader.ManifestSnapshot;
  Result := Default(TSearchResult);
  Result.IndexName := ARequest.IndexName;
  Result.BundleDigest := Manifest.BundleDigest;
  case ARequest.Mode of
    smText: Result.EffectiveMode := emText;
    smVector: Result.EffectiveMode := emVector;
    smHybrid: Result.EffectiveMode := emHybrid;
  end;

  if IsDirectoryQuery(ARequest.Query) then begin
    if not Supports(AReader, IDocumentResolver, Resolver) then
      raise EOpcServiceError.Create(secInternalError,
        'Verified bundle reader does not provide document resolution');
    Exit(NavigationResult(ARequest, AReader, Resolver, AScope, AToken));
  end;
  if AScope.IsEmpty or (APassageScope.IsRestricted and
     (Length(APassageScope.PassageIDs) = 0)) then Exit;

  TextIndex := AReader.TextIndex;
  CandidateCap := FOptions.CandidateCap;
  if Manifest.Text.MaximumCandidateCount > 0 then
    if CandidateCap > Manifest.Text.MaximumCandidateCount then
      CandidateCap := Manifest.Text.MaximumCandidateCount;
  if CandidateCap = 0 then
    raise EOpcServiceError.Create(secBundleCorrupt,
      'Bundle candidate limit is zero');
  InitialCount := ARequest.TopN * 4;
  if InitialCount < 40 then InitialCount := 40;
  if InitialCount > CandidateCap then InitialCount := CandidateCap;
  CandidateLimit := InitialCount;
  QueryVector := nil;
  SemanticFallback := False;
  if ARequest.Mode in [smVector, smHybrid] then begin
    try
      Embedder := AGeneration.EmbedderForIndex(ARequest.IndexName);
      VectorIndex := AGeneration.VectorIndex(ARequest.IndexName);
      if AToken <> nil then AToken.ThrowIfCancelled;
      if not ALease.TryAcquireInference then
        raise EOpcServiceError.Create(secOverloaded,
          'Semantic inference capacity is full');
      try
        QueryVector := Embedder.EmbedQuery(ARequest.Query, AToken);
      finally
        ALease.ReleaseInference;
      end;
    except
      on E: EOpcServiceError do begin
        if (ARequest.Mode = smHybrid) and
           (FConfig.SemanticReadiness = rsrTextOnlyAllowed) and
           (E.Code = secSemanticUnavailable) then begin
          SemanticFallback := True;
          VectorIndex := nil;
          QueryVector := nil;
        end else
          raise;
      end;
    end;
  end;

  repeat
    ResponseLimitReached := False;
    Result.Hits := nil;
    TextCandidates := nil;
    VectorCandidates := nil;
    if ARequest.Mode in [smText, smHybrid] then
      TextCandidates := TextIndex.SearchCandidates(ARequest.Query,
        APassageScope, CandidateLimit, AToken);
    if (ARequest.Mode = smVector) or
       ((ARequest.Mode = smHybrid) and not SemanticFallback) then begin
      try
        VectorCandidates := VectorIndex.SearchNearest(QueryVector,
          APassageScope, CandidateLimit, AToken);
      except
        on E: EOpcServiceError do begin
          if (ARequest.Mode = smHybrid) and
             (FConfig.SemanticReadiness = rsrTextOnlyAllowed) and
             (E.Code = secSemanticUnavailable) then begin
            SemanticFallback := True;
            VectorCandidates := nil;
          end else
            raise;
        end;
      end;
    end;
    FusionCap := CandidateLimit;
    if (ARequest.Mode = smHybrid) and not SemanticFallback then
      FusionCap := CandidateLimit * 2;
    if SemanticFallback then
      Fused := FuseCandidates(TextCandidates, nil, smText,
        RRF_CONSTANT, FusionCap)
    else
      Fused := FuseCandidates(TextCandidates, VectorCandidates,
        ARequest.Mode, RRF_CONSTANT, FusionCap);
    Fused := SortCandidates(Fused);
    TextSaturated := QWord(Length(TextCandidates)) >= CandidateLimit;
    VectorSaturated := QWord(Length(VectorCandidates)) >= CandidateLimit;
    SeenChunks := TStringList.Create;
    try
      SeenChunks.Sorted := True;
      SeenChunks.CaseSensitive := True;
      SeenChunks.Duplicates := dupIgnore;
      CandidateMode := ARequest.Mode;
      if SemanticFallback then CandidateMode := smText;
      for I := 0 to High(Fused) do begin
        if AToken <> nil then AToken.ThrowIfCancelled;
        Passage := AReader.ReadPassage(Fused[I].PassageID);
        if SeenChunks.IndexOf(string(Passage.ChunkID)) >= 0 then Continue;
        SeenChunks.Add(string(Passage.ChunkID));
        Identity := AReader.ReadChunkSourceIdentity(Passage.ChunkID);
        if not IsCanonicalNameInScope(AScope, Identity.Name) then Continue;
        Hit := BuildHit(AReader, AScope, Passage, Identity,
          ARequest.IndexName, Fused[I], ARequest.FullText, CandidateMode);
        SetLength(Result.Hits, Length(Result.Hits) + 1);
        Result.Hits[High(Result.Hits)] := Hit;
        if not WithinResponseLimit(Result) then begin
          SetLength(Result.Hits, Length(Result.Hits) - 1);
          if ARequest.FullText and (Length(Result.Hits) = 0) then
            raise EOpcServiceError.Create(secResponseTooLarge,
              'Full-text search result exceeds the response limit');
          AddWarning(Result, 'response_limited',
            'Search results were limited by the response byte budget');
          ResponseLimitReached := True;
          Break;
        end;
        if QWord(Length(Result.Hits)) >= ARequest.TopN then Break;
      end;
      if ResponseLimitReached then Break;
      if QWord(Length(Result.Hits)) >= ARequest.TopN then Break;
      if CandidateLimit >= CandidateCap then begin
        if (TextSaturated or VectorSaturated) and
           (QWord(Length(Result.Hits)) < ARequest.TopN) then
          AddWarning(Result, 'candidate_limit',
            'Search reached the candidate cap before it found enough distinct chunks');
        Break;
      end;
      if not TextSaturated and not VectorSaturated then Break;
      CandidateLimit := CandidateLimit * 2;
      if CandidateLimit > CandidateCap then CandidateLimit := CandidateCap;
    finally
      SeenChunks.Free;
    end;
  until False;

  if SemanticFallback then begin
    Result.EffectiveMode := emText;
    AddWarning(Result, 'semantic_unavailable',
      'Hybrid search used text results because semantic search is unavailable');
  end;
  BodyLimit := SizeInt(FOptions.MaximumResponseBytes -
    FOptions.ProtocolEnvelopeReserve);
  Json := SearchValue(Result);
  try
    JsonEncodedSize(Json, BodyLimit);
  finally
    Json.Free;
  end;
end;

function IsDirectoryQuery(const AQuery: UTF8String): Boolean;
begin
  Result := (AQuery <> '') and (AQuery[1] = '/') and
    (AQuery[Length(AQuery)] = '/');
end;

function TRetrievalService.Search(const ARequest: TSearchRequest;
  const AAuthorization: IAuthorizationContext;
  const ACancellation: IOpcCancellationToken): TSearchResult;
var
  Lease: IRuntimeRequestLease;
  Generation: ICatalogGeneration;
  Reader: IBundleReader;
  AuthorizedScope: TDocumentScope;
  EffectiveScope: TEffectiveDocumentScope;
  PassageScope: TPassageScope;
  Resolver: IDocumentResolver;
begin
  ValidateRequest(ARequest);
  if AAuthorization = nil then
    raise EOpcServiceError.Create(secAccessDenied,
      'Index access is not authorized');
  if not AAuthorization.CanReadIndex(ARequest.IndexName) then
    raise EOpcServiceError.Create(secAccessDenied,
      'Index access is not authorized');
  Lease := FLifecycle.AcquireRequest(ACancellation);
  Generation := Lease.Catalog;
  if Generation = nil then
    raise EOpcServiceError.Create(secSemanticUnavailable,
      'Runtime catalog generation is not available');
  Reader := Generation.Reader(ARequest.IndexName);
  AuthorizedScope := AAuthorization.DocumentScope(ARequest.IndexName);
  try
    EffectiveScope := IntersectDocumentScope(AuthorizedScope,
      ARequest.PathPrefix);
  except
    on E: EOpcCoreError do
      if E.Kind in [cekInvalidName, cekInvalidUtf8] then
        raise EOpcServiceError.Create(secInvalidArguments,
          'Search path prefix is invalid')
      else
        raise;
  end;
  Result := Default(TSearchResult);
  if EffectiveScope.IsEmpty then begin
    Result.IndexName := ARequest.IndexName;
    Result.BundleDigest := Reader.ManifestSnapshot.BundleDigest;
    case ARequest.Mode of
      smText: Result.EffectiveMode := emText;
      smVector: Result.EffectiveMode := emVector;
      smHybrid: Result.EffectiveMode := emHybrid;
    end;
    Exit;
  end;
  if IsDirectoryQuery(ARequest.Query) then begin
    if not Supports(Reader, IDocumentResolver, Resolver) then
      raise EOpcServiceError.Create(secInternalError,
        'Verified bundle reader does not provide document resolution');
    Exit(NavigationResult(ARequest, Reader, Resolver, EffectiveScope,
      Lease.CancellationToken));
  end;
  if Lease.CancellationToken <> nil then
    Lease.CancellationToken.ThrowIfCancelled;
  PassageScope := BuildPassageScope(Reader, EffectiveScope,
    FOptions.MaximumScopePassages);
  if Lease.CancellationToken <> nil then
    Lease.CancellationToken.ThrowIfCancelled;
  Result := SearchWithScope(ARequest, Reader, EffectiveScope, PassageScope,
    Generation, Lease);
end;

function CreateRetrievalService(const ALifecycle: IRuntimeLifecycle;
  const AConfig: TRuntimeConfig): IRetrievalService;
begin
  Result := CreateRetrievalService(ALifecycle, AConfig,
    TRetrievalOptions.Defaults);
end;

function CreateRetrievalService(const ALifecycle: IRuntimeLifecycle;
  const AConfig: TRuntimeConfig; const AOptions: TRetrievalOptions):
  IRetrievalService;
var Options: TRetrievalOptions;
begin
  Options := AOptions;
  if Options.MaximumQueryBytes = 0 then Options := TRetrievalOptions.Defaults;
  Result := TRetrievalService.Create(ALifecycle, AConfig, Options);
end;

end.
