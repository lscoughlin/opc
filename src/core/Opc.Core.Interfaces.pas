{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: core_interfaces
notes:
  - these seams have no transport or index writer dependencies
  - returned arrays and records belong to the caller
---
}
unit Opc.Core.Interfaces;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  Opc.Core.Cancellation, Opc.Core.Types;

type
  IEmbedder = interface
    ['{D676DE8D-30A7-41BD-9094-7E9EAAB1F14F}']
    function Profile: TEmbeddingProfile;
    function EmbedPassages(const AInputs: TEmbeddingInputArray;
      const ACancellation: IOpcCancellationToken): TEmbeddingBatch;
    function EmbedQueries(const AQueries: TQueryArray;
      const ACancellation: IOpcCancellationToken): TEmbeddingBatch;
    function EmbedQuery(const AQuery: UTF8String;
      const ACancellation: IOpcCancellationToken): TSingleVector;
  end;

  IVectorIndex = interface
    ['{4DF58AF2-88AF-4FD3-82E8-983BF19B4EB0}']
    function Dimensions: QWord;
    function SearchNearest(const AQuery: TSingleVector;
      const AScope: TPassageScope; ATopK: QWord;
      const ACancellation: IOpcCancellationToken): TVectorCandidateArray;
  end;

  ITextIndex = interface
    ['{FB335A69-38A7-461C-A62F-F2C9354517A3}']
    function SearchCandidates(const AQuery: UTF8String;
      const AScope: TPassageScope; ACandidateLimit: QWord;
      const ACancellation: IOpcCancellationToken): TTextCandidateArray;
  end;

  IBundleReader = interface
    ['{1C149B37-788B-42A1-A7D2-EE53644770BE}']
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
  end;

  IDocumentResolver = interface
    ['{56C38D4A-1F64-43E7-A3CB-9C3A8AB3D97C}']
    function ResolveName(const AName: UTF8String): TResolvedDocumentName;
    function ResolveLinkTarget(const ASourceCanonicalName,
      ARawTarget: UTF8String): TDocumentReference;
    function ResolveRootName: TResolvedDocumentName;
  end;

  IAuthorizationContext = interface
    ['{504F3C16-CB50-4A24-91B3-34453A69CCF8}']
    function Identity: UTF8String;
    function CanReadIndex(const AIndexName: UTF8String): Boolean;
    function DocumentScope(const AIndexName: UTF8String): TDocumentScope;
  end;

  IRetrievalService = interface
    ['{6FD5ED72-D679-4C07-A02C-27D12BEF4E63}']
    function Search(const ARequest: TSearchRequest;
      const AAuthorization: IAuthorizationContext;
      const ACancellation: IOpcCancellationToken): TSearchResult;
  end;

  IDocumentService = interface
    ['{A0FE9F50-48A2-4F69-9E57-A1DFF41C068B}']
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

  ICatalogGeneration = interface
    ['{F52B9BEA-20C1-4E68-8669-4AFA49229B5F}']
    function Generation: QWord;
    function IndexSummaries: TIndexSummaryArray;
    function Reader(const AIndexName: UTF8String): IBundleReader;
    function VectorIndex(const AIndexName: UTF8String): IVectorIndex;
    function EmbedderForIndex(const AIndexName: UTF8String): IEmbedder;
    function IsReadyForSemantic: Boolean;
  end;

implementation

end.
