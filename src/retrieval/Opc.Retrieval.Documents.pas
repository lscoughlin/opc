{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: document_service
notes:
  - document access uses a pinned runtime request lease
  - authorization is checked before source text is read
---
}
unit Opc.Retrieval.Documents;

{$mode delphi}{$H+}
{$interfaces com}

interface

uses
  Opc.Core.Cancellation, Opc.Core.Interfaces, Opc.Core.Types,
  Opc.Runtime.Lifecycle;

type
  TDocumentService = class(TInterfacedObject, IDocumentService)
  private
    FLifecycle: IRuntimeLifecycle;
    FMaximumResponseBytes: SizeInt;
    function OpenAuthorized(const AIndexName: UTF8String;
      const AAuthorization: IAuthorizationContext;
      const ALease: IRuntimeRequestLease; const ABundleDigest: TOpcOptionalString;
      out AReader: IBundleReader; out AResolver: IDocumentResolver;
      out AEffectiveScope: TDocumentScope): UTF8String;
    procedure CheckResponse(const AValue: TDocumentResult); overload;
    procedure CheckResponse(const AValue: TFrontMatterResult); overload;
    procedure CheckResponse(const AValue: TSearchHit); overload;
    procedure CheckResponse(const AValue: TIndexSummaryArray); overload;
    function ScopedReferences(const AReader: IBundleReader;
      const ASourceID: UTF8String; const AEffectiveScope: TDocumentScope): TDocumentReferenceArray;
    function ReadDocument(const AReader: IBundleReader;
      const AResolved: TResolvedDocumentName; const AEffectiveScope: TDocumentScope;
      const ALease: IRuntimeRequestLease): TDocument;
    function ResolveRequestName(const AResolver: IDocumentResolver;
      const ARawName: UTF8String): TResolvedDocumentName;
  public
    constructor Create(const ALifecycle: IRuntimeLifecycle;
      AMaximumResponseBytes: SizeInt = 8388608 - 66560);
    function ListIndexes(const AAuthorization: IAuthorizationContext;
      const ACancellation: IOpcCancellationToken): TIndexSummaryArray;
    function GetChunk(const AIndexName, ABundleDigest, AChunkID: UTF8String;
      const AAuthorization: IAuthorizationContext;
      const ACancellation: IOpcCancellationToken): TSearchHit;
    function FetchDocument(const AIndexName, AName: UTF8String;
      const ABundleDigest: TOpcOptionalString;
      const AAuthorization: IAuthorizationContext;
      const ACancellation: IOpcCancellationToken): TDocumentResult;
    function FetchRootDocument(const AIndexName: UTF8String;
      const ABundleDigest: TOpcOptionalString;
      const AAuthorization: IAuthorizationContext;
      const ACancellation: IOpcCancellationToken): TDocumentResult;
    function FrontMatter(const AIndexName, AName: UTF8String;
      const ABundleDigest: TOpcOptionalString;
      const AAuthorization: IAuthorizationContext;
      const ACancellation: IOpcCancellationToken): TFrontMatterResult;
  end;

implementation

uses
  SysUtils, fpjson, Opc.Core.Errors, Opc.Core.ResultJson,
  Opc.Core.Hash, Opc.Core.Json.Writer, Opc.Retrieval.Scope;

function CanonicalNameAllowed(const AScope: TDocumentScope;
  const ACanonicalName: UTF8String): Boolean; forward;

function IsLowerHex64(const AValue: UTF8String): Boolean;
var
  Digest: TSha256Bytes;
begin
  Result := (AValue = LowerCase(AValue)) and TryHexToDigest(AValue, Digest);
end;

constructor TDocumentService.Create(const ALifecycle: IRuntimeLifecycle;
  AMaximumResponseBytes: SizeInt);
begin
  inherited Create;
  if ALifecycle = nil then
    raise EOpcServiceError.Create(secInvalidArguments,
      'A runtime lifecycle is required');
  if (AMaximumResponseBytes <= 0) or
     (AMaximumResponseBytes > 8388608 - 66560) then
    raise EOpcServiceError.Create(secInvalidArguments,
      'The document response byte limit is invalid');
  FLifecycle := ALifecycle;
  FMaximumResponseBytes := AMaximumResponseBytes;
end;

function TDocumentService.OpenAuthorized(const AIndexName: UTF8String;
  const AAuthorization: IAuthorizationContext;
  const ALease: IRuntimeRequestLease; const ABundleDigest: TOpcOptionalString;
  out AReader: IBundleReader; out AResolver: IDocumentResolver;
  out AEffectiveScope: TDocumentScope): UTF8String;
var
  Catalog: ICatalogGeneration;
  Summaries: TIndexSummaryArray;
  I: SizeInt;
begin
  if ABundleDigest.HasValue and not IsLowerHex64(ABundleDigest.Value) then
    raise EOpcServiceError.Create(secInvalidArguments,
      'The bundle digest must be 64 lower-case hexadecimal characters');
  if AAuthorization = nil then
    raise EOpcServiceError.Create(secAccessDenied, 'Index access is denied');
  if not AAuthorization.CanReadIndex(AIndexName) then
    raise EOpcServiceError.Create(secAccessDenied, 'Index access is denied');
  Catalog := ALease.Catalog;
  Summaries := Catalog.IndexSummaries;
  Result := '';
  for I := 0 to High(Summaries) do
    if Summaries[I].Name = AIndexName then begin
      Result := Summaries[I].BundleDigest;
      Break;
    end;
  if Result = '' then
    raise EOpcServiceError.Create(secIndexNotFound, 'The index does not exist');
  if ABundleDigest.HasValue and (ABundleDigest.Value <> Result) then
    raise EOpcServiceError.Create(secBundleVersionUnavailable,
      'The requested bundle digest is not available');
  AReader := Catalog.Reader(AIndexName);
  if not Supports(AReader, IDocumentResolver, AResolver) then
    raise EOpcServiceError.Create(secInternalError,
      'The bundle reader does not provide document resolution');
  AEffectiveScope := AAuthorization.DocumentScope(AIndexName);
end;

procedure TDocumentService.CheckResponse(const AValue: TDocumentResult);
var
  JSON: TJSONObject;
begin
  JSON := DocumentValue(AValue);
  try JsonEncodedSize(JSON, FMaximumResponseBytes); finally JSON.Free; end;
end;

procedure TDocumentService.CheckResponse(const AValue: TFrontMatterResult);
var
  JSON: TJSONObject;
begin
  JSON := FrontMatterValue(AValue);
  try JsonEncodedSize(JSON, FMaximumResponseBytes); finally JSON.Free; end;
end;

procedure TDocumentService.CheckResponse(const AValue: TSearchHit);
var
  JSON: TJSONObject;
begin
  JSON := ChunkValue(AValue);
  try JsonEncodedSize(JSON, FMaximumResponseBytes); finally JSON.Free; end;
end;

procedure TDocumentService.CheckResponse(const AValue: TIndexSummaryArray);
var
  JSON: TJSONObject;
begin
  JSON := IndexesValue(AValue);
  try JsonEncodedSize(JSON, FMaximumResponseBytes); finally JSON.Free; end;
end;

function TDocumentService.ScopedReferences(const AReader: IBundleReader;
  const ASourceID: UTF8String; const AEffectiveScope: TDocumentScope): TDocumentReferenceArray;
var
  SourceIdentity: TResolvedDocumentName;
  Items: TDocumentReferenceArray;
  EffectiveScope: TEffectiveDocumentScope;
  I, N: SizeInt;
  Keep: Boolean;
begin
  EffectiveScope := IntersectDocumentScope(AEffectiveScope,
    TOpcOptionalString.None);
  Items := AReader.ReadReferencesBySourceID(ASourceID);
  N := 0;
  SetLength(Result, Length(Items));
  for I := 0 to High(Items) do begin
    Keep := True;
    if Items[I].ExternalUri.HasValue then
      Keep := Items[I].ExternalUri.Value <> ''
    else if Items[I].TargetSourceID.HasValue then begin
      try
        SourceIdentity := AReader.ReadSourceIdentityByID(
          Items[I].TargetSourceID.Value);
        Keep := IsReferenceNameInScope(EffectiveScope, SourceIdentity.Name);
      except
        on E: EOpcServiceError do
          if E.Code = secDocumentNotFound then Keep := False else raise;
      end;
    end else begin
      Keep := IsReferenceNameInScope(EffectiveScope, Items[I].Name);
    end;
    if Keep then begin
      Result[N] := Items[I];
      Inc(N);
    end;
  end;
  SetLength(Result, N);
end;

function TDocumentService.ReadDocument(const AReader: IBundleReader;
  const AResolved: TResolvedDocumentName; const AEffectiveScope: TDocumentScope;
  const ALease: IRuntimeRequestLease): TDocument;
const MAX_DOCUMENT_BYTES = 4 * 1024 * 1024;
var
  Size: QWord;
begin
  ALease.CancellationToken.ThrowIfCancelled;
  if not CanonicalNameAllowed(AEffectiveScope, AResolved.Name) then
    raise EOpcServiceError.Create(secAccessDenied, 'Document access is denied');
  Size := AReader.ReadDocumentByteCount(AResolved.Name);
  if Size > MAX_DOCUMENT_BYTES then
    raise EOpcServiceError.Create(secResponseTooLarge,
      'The document exceeds the supported byte limit');
  Result := AReader.ReadDocument(AResolved.Name);
  ALease.CancellationToken.ThrowIfCancelled;
  Result.References := ScopedReferences(AReader, Result.SourceID, AEffectiveScope);
end;

function CanonicalNameAllowed(const AScope: TDocumentScope;
  const ACanonicalName: UTF8String): Boolean;
var
  Effective: TEffectiveDocumentScope;
begin
  Effective := IntersectDocumentScope(AScope, TOpcOptionalString.None);
  Result := IsCanonicalNameInScope(Effective, ACanonicalName);
end;

function TDocumentService.ResolveRequestName(const AResolver: IDocumentResolver;
  const ARawName: UTF8String): TResolvedDocumentName;
begin
  try
    Result := AResolver.ResolveName(ARawName);
  except
    on E: EOpcCoreError do
      if E.Kind in [cekInvalidName, cekInvalidUtf8, cekInvalidArgument] then
        raise EOpcServiceError.Create(secInvalidArguments,
          'The document name is invalid')
      else raise;
  end;
end;

function TDocumentService.ListIndexes(const AAuthorization: IAuthorizationContext;
  const ACancellation: IOpcCancellationToken): TIndexSummaryArray;
var
  Lease: IRuntimeRequestLease;
  All: TIndexSummaryArray;
  I, N: SizeInt;
begin
  Lease := FLifecycle.AcquireRequest(ACancellation);
  Lease.CancellationToken.ThrowIfCancelled;
  if AAuthorization = nil then
    raise EOpcServiceError.Create(secAccessDenied, 'Index access is denied');
  All := Lease.Catalog.IndexSummaries;
  N := 0;
  SetLength(Result, Length(All));
  for I := 0 to High(All) do
    if (AAuthorization <> nil) and AAuthorization.CanReadIndex(All[I].Name) then begin
      Result[N] := All[I];
      Inc(N);
    end;
  SetLength(Result, N);
  Lease.CancellationToken.ThrowIfCancelled;
  CheckResponse(Result);
  Lease.CancellationToken.ThrowIfCancelled;
end;

function TDocumentService.GetChunk(const AIndexName, ABundleDigest,
  AChunkID: UTF8String; const AAuthorization: IAuthorizationContext;
  const ACancellation: IOpcCancellationToken): TSearchHit;
var
  Lease: IRuntimeRequestLease;
  Reader: IBundleReader;
  Resolver: IDocumentResolver;
  Scope: TDocumentScope;
  Digest: UTF8String;
  Identity: TResolvedDocumentName;
  Chunk: TChunk;
begin
  if not IsLowerHex64(ABundleDigest) then
    raise EOpcServiceError.Create(secInvalidArguments,
      'The bundle digest must be 64 lower-case hexadecimal characters');
  if not IsLowerHex64(AChunkID) then
    raise EOpcServiceError.Create(secInvalidArguments,
      'The chunk ID must be 64 lower-case hexadecimal characters');
  Lease := FLifecycle.AcquireRequest(ACancellation);
  Lease.CancellationToken.ThrowIfCancelled;
  Digest := OpenAuthorized(AIndexName, AAuthorization, Lease,
    TOpcOptionalString.Some(ABundleDigest), Reader, Resolver, Scope);
  Identity := Reader.ReadChunkSourceIdentity(AChunkID);
  if not CanonicalNameAllowed(Scope, Identity.Name) then
    raise EOpcServiceError.Create(secAccessDenied, 'Chunk access is denied');
  Chunk := Reader.ReadChunk(AChunkID);
  Lease.CancellationToken.ThrowIfCancelled;
  Result := Default(TSearchHit);
  Result.IndexName := AIndexName;
  Result.BundleDigest := Digest;
  Result.ChunkID := TOpcOptionalString.Some(Chunk.ChunkID);
  Result.SourceID := Chunk.SourceID;
  Result.Name := Identity.Name;
  Result.HeadingPath := Chunk.HeadingPath;
  Result.LineStart := TOpcOptionalInt64.Some(Chunk.LineStart);
  Result.LineEnd := TOpcOptionalInt64.Some(Chunk.LineEnd);
  Result.CanonicalUri := Identity.CanonicalUri;
  Result.Text := Chunk.Text;
  Result.References := ScopedReferences(Reader, Chunk.SourceID, Scope);
  Lease.CancellationToken.ThrowIfCancelled;
  CheckResponse(Result);
end;

function TDocumentService.FetchDocument(const AIndexName, AName: UTF8String;
  const ABundleDigest: TOpcOptionalString;
  const AAuthorization: IAuthorizationContext;
  const ACancellation: IOpcCancellationToken): TDocumentResult;
var
  Lease: IRuntimeRequestLease;
  Reader: IBundleReader;
  Resolver: IDocumentResolver;
  Scope: TDocumentScope;
  Resolved: TResolvedDocumentName;
begin
  Lease := FLifecycle.AcquireRequest(ACancellation);
  Lease.CancellationToken.ThrowIfCancelled;
  Result.BundleDigest := OpenAuthorized(AIndexName, AAuthorization, Lease,
    ABundleDigest, Reader, Resolver, Scope);
  Result.IndexName := AIndexName;
  Resolved := ResolveRequestName(Resolver, AName);
  if not CanonicalNameAllowed(Scope, Resolved.Name) then
    raise EOpcServiceError.Create(secAccessDenied, 'Document access is denied');
  Result.Document := ReadDocument(Reader, Resolved, Scope, Lease);
  CheckResponse(Result);
end;

function TDocumentService.FetchRootDocument(const AIndexName: UTF8String;
  const ABundleDigest: TOpcOptionalString;
  const AAuthorization: IAuthorizationContext;
  const ACancellation: IOpcCancellationToken): TDocumentResult;
var
  Lease: IRuntimeRequestLease;
  Reader: IBundleReader;
  Resolver: IDocumentResolver;
  Scope: TDocumentScope;
  Resolved: TResolvedDocumentName;
begin
  Lease := FLifecycle.AcquireRequest(ACancellation);
  Lease.CancellationToken.ThrowIfCancelled;
  Result.BundleDigest := OpenAuthorized(AIndexName, AAuthorization, Lease,
    ABundleDigest, Reader, Resolver, Scope);
  Result.IndexName := AIndexName;
  Resolved := Resolver.ResolveRootName;
  if not CanonicalNameAllowed(Scope, Resolved.Name) then
    raise EOpcServiceError.Create(secAccessDenied, 'Document access is denied');
  Result.Document := ReadDocument(Reader, Resolved, Scope, Lease);
  CheckResponse(Result);
end;

function TDocumentService.FrontMatter(const AIndexName, AName: UTF8String;
  const ABundleDigest: TOpcOptionalString;
  const AAuthorization: IAuthorizationContext;
  const ACancellation: IOpcCancellationToken): TFrontMatterResult;
var
  Lease: IRuntimeRequestLease;
  Reader: IBundleReader;
  Resolver: IDocumentResolver;
  Scope: TDocumentScope;
  Digest: UTF8String;
  Resolved: TResolvedDocumentName;
begin
  Lease := FLifecycle.AcquireRequest(ACancellation);
  Lease.CancellationToken.ThrowIfCancelled;
  Digest := OpenAuthorized(AIndexName, AAuthorization, Lease,
    ABundleDigest, Reader, Resolver, Scope);
  Resolved := ResolveRequestName(Resolver, AName);
  if not CanonicalNameAllowed(Scope, Resolved.Name) then
    raise EOpcServiceError.Create(secAccessDenied, 'Document access is denied');
  Lease.CancellationToken.ThrowIfCancelled;
  Result := Reader.ReadFrontMatter(Resolved.Name);
  Result.IndexName := AIndexName;
  Result.BundleDigest := Digest;
  Result.Name := Resolved.Name;
  Lease.CancellationToken.ThrowIfCancelled;
  CheckResponse(Result);
end;

end.
