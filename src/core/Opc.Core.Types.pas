{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: opc_core_types
notes:
  - this defines immutable value contracts shared by core services
---
}
unit Opc.Core.Types;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  SysUtils, Opc.Core.Json;

type
  TOpcStringArray = array of UTF8String;
  TOpcPassageID = type QWord;
  TPassageIDArray = array of TOpcPassageID;

  TOpcOptionalString = record
    HasValue: Boolean;
    Value: UTF8String;
    class function None: TOpcOptionalString; static;
    class function Some(const AValue: UTF8String): TOpcOptionalString; static;
  end;

  TOpcOptionalInt64 = record
    HasValue: Boolean;
    Value: Int64;
    class function None: TOpcOptionalInt64; static;
    class function Some(AValue: Int64): TOpcOptionalInt64; static;
  end;

  TOpcFrontMatterStatus = (fmsPresent, fmsAbsent, fmsInvalid);
  TOpcReferenceKind = (drkMarkdownLink, drkRelatedDoc, drkRootDefault);
  TOpcSearchMode = (smText, smVector, smHybrid);
  TOpcEffectiveMode = (emText, emVector, emHybrid, emNavigation);
  TOpcScoreKind = (skText, skVector, skRrf, skNavigation);
  TOpcSearchProfile = (spExact, spHnsw);

  TDocumentScope = record
    IsRestricted: Boolean;
    AuthorizedNames: TOpcStringArray;
    PathPrefix: TOpcOptionalString;
  end;

  TPassageScope = record
    IsRestricted: Boolean;
    PassageIDs: TPassageIDArray;
  end;

  TResolvedDocumentName = record
    Name: UTF8String;
    SourceID: UTF8String;
    CanonicalUri: TOpcOptionalString;
  end;

  TIndexSummary = record
    Name: UTF8String;
    Description: TOpcOptionalString;
    CorpusRevision: UTF8String;
    BundleDigest: UTF8String;
    PackagedDocumentCount: QWord;
    SearchableDocumentCount: QWord;
    ChunkCount: QWord;
    VectorCount: QWord;
    AvailableModes: TOpcStringArray;
  end;
  TIndexSummaryArray = array of TIndexSummary;

  TTextCandidate = record
    PassageID: TOpcPassageID;
    Score: Double;
    Rank: QWord;
  end;
  TTextCandidateArray = array of TTextCandidate;

  TDocumentReference = record
    Kind: TOpcReferenceKind;
    Name: UTF8String;
    OriginalTarget: UTF8String;
    OriginSourceID: UTF8String;
    OriginChunkID: TOpcOptionalString;
    TargetSourceID: TOpcOptionalString;
    LabelText: TOpcOptionalString;
    Anchor: TOpcOptionalString;
    Available: Boolean;
    ExternalUri: TOpcOptionalString;
    AvailabilityReason: TOpcOptionalString;
  end;
  TDocumentReferenceArray = array of TDocumentReference;

  TDocument = record
    SourceID: UTF8String;
    ContentSha256: UTF8String;
    Name: UTF8String;
    CanonicalUri: TOpcOptionalString;
    Revision: UTF8String;
    MediaType: UTF8String;
    Text: UTF8String;
    ByteCount: QWord;
    Searchable: Boolean;
    FrontMatterStatus: TOpcFrontMatterStatus;
    FrontMatter: IOpcJsonValue;
    FrontMatterDiagnostic: TOpcOptionalString;
    References: TDocumentReferenceArray;
  end;

  TChunk = record
    ChunkID: UTF8String;
    SourceID: UTF8String;
    Ordinal: QWord;
    HeadingPath: TOpcStringArray;
    LineStart: QWord;
    LineEnd: QWord;
    Text: UTF8String;
    FrontMatterStatus: TOpcFrontMatterStatus;
    FrontMatter: IOpcJsonValue;
  end;

  TPassage = record
    PassageID: TOpcPassageID;
    ChunkID: UTF8String;
    Ordinal: QWord;
    LineStart: QWord;
    LineEnd: QWord;
    Text: UTF8String;
    VectorRow: TOpcOptionalInt64;
  end;
  TPassageArray = array of TPassage;

  TEmbeddingProfile = record
    ProfileID: UTF8String;
    ModelID: UTF8String;
    ModelSha256: UTF8String;
    TokenizerID: UTF8String;
    TokenizerSha256: UTF8String;
    TokenizerFamily: UTF8String;
    InferenceBatchPolicy: UTF8String;
    Dimensions: QWord;
    TokenLimit: QWord;
    MaximumSequenceLength: QWord;
    Pooling: UTF8String;
    Normalization: UTF8String;
    UnicodeNormalization: UTF8String;
    UnicodeVersion: UTF8String;
    SpecialTokens: IOpcJsonValue;
    Truncation: UTF8String;
    HeadingBodySeparator: UTF8String;
    DocumentRecipe: UTF8String;
    QueryRecipe: UTF8String;
    PassageWindowTokens: QWord;
    PassageOverlapTokens: QWord;
    BatchSize: QWord;
    DoBasicTokenize: Boolean;
    CleanText: Boolean;
    DoLowerCase: Boolean;
    StripAccents: Boolean;
    SplitOnPunctuation: Boolean;
    TokenizeChineseChars: Boolean;
  end;

  TPayloadFile = record
    Path: UTF8String;
    SizeBytes: QWord;
    Sha256: UTF8String;
  end;
  TPayloadFileArray = array of TPayloadFile;

  TBundleCounts = record
    PackagedDocuments: QWord;
    SearchableDocuments: QWord;
    Chunks: QWord;
    Vectors: QWord;
  end;

  TVectorLayout = record
    Path: UTF8String;
    DataType: UTF8String;
    FormatVersion: QWord;
    Rows: QWord;
    Dimensions: QWord;
    RowMap: UTF8String;
    Normalized: Boolean;
  end;

  TTextProfile = record
    Tokenizer: UTF8String;
    FtsSchemaVersion: QWord;
    ChunkingPolicy: UTF8String;
    RrfConstant: QWord;
    CandidateFactor: QWord;
    MinimumCandidateCount: QWord;
    MaximumCandidateCount: QWord;
  end;

  TAnnProfile = record
    Engine: UTF8String;
    Version: UTF8String;
    Metric: UTF8String;
    ScalarType: UTF8String;
    SerializationCompatibility: UTF8String;
    Connectivity: QWord;
    ExpansionAdd: QWord;
    ExpansionSearch: QWord;
  end;

  TBundleManifestData = record
    SchemaVersion: UTF8String;
    IndexName: UTF8String;
    Description: TOpcOptionalString;
    CorpusRevision: UTF8String;
    BuilderVersion: UTF8String;
    MinimumReaderVersion: UTF8String;
    Files: TPayloadFileArray;
    Counts: TBundleCounts;
    VectorLayout: TVectorLayout;
    Embedding: TEmbeddingProfile;
    Text: TTextProfile;
    SearchProfile: TOpcSearchProfile;
    HasAnnProfile: Boolean;
    Ann: TAnnProfile;
    CitationPolicy: UTF8String;
    ProvenancePath: UTF8String;
    ProvenanceSchemaVersion: UTF8String;
    ProvenanceSourceCount: QWord;
    SourceIdentityPolicy: UTF8String;
    RootDocument: TOpcOptionalString;
    RootSelectionPolicy: UTF8String;
    BundleDigest: UTF8String;
  end;

  TBundleManifest = class sealed
  private
    FData: TBundleManifestData;
    function CopyData: TBundleManifestData;
  public
    constructor Create(const AData: TBundleManifestData);
    function Snapshot: TBundleManifestData;
    property Data: TBundleManifestData read CopyData;
  end;

  TSearchRequest = record
    IndexName: UTF8String;
    Query: UTF8String;
    TopN: QWord;
    Mode: TOpcSearchMode;
    PathPrefix: TOpcOptionalString;
    FullText: Boolean;
  end;

  TSearchHit = record
    IndexName: UTF8String;
    BundleDigest: UTF8String;
    ChunkID: TOpcOptionalString;
    SourceID: UTF8String;
    Name: UTF8String;
    HeadingPath: TOpcStringArray;
    LineStart: TOpcOptionalInt64;
    LineEnd: TOpcOptionalInt64;
    CanonicalUri: TOpcOptionalString;
    Text: UTF8String;
    Truncated: Boolean;
    FrontMatterStatus: TOpcFrontMatterStatus;
    FrontMatter: IOpcJsonValue;
    HasScore: Boolean;
    Score: Double;
    ScoreKind: TOpcScoreKind;
    References: TDocumentReferenceArray;
  end;
  TSearchHitArray = array of TSearchHit;

  TOpcWarning = record
    Code: UTF8String;
    Message: UTF8String;
  end;
  TOpcWarningArray = array of TOpcWarning;

  TSearchResult = record
    IndexName: UTF8String;
    BundleDigest: UTF8String;
    EffectiveMode: TOpcEffectiveMode;
    Hits: TSearchHitArray;
    Warnings: TOpcWarningArray;
  end;

  TFrontMatterResult = record
    IndexName: UTF8String;
    BundleDigest: UTF8String;
    Name: UTF8String;
    Status: TOpcFrontMatterStatus;
    Value: IOpcJsonValue;
    Diagnostic: TOpcOptionalString;
  end;

  TDocumentResult = record
    IndexName: UTF8String;
    BundleDigest: UTF8String;
    Document: TDocument;
  end;

  TEmbeddingInput = record
    Heading: UTF8String;
    Text: UTF8String;
  end;
  TEmbeddingInputArray = array of TEmbeddingInput;
  TSingleVector = array of Single;
  TEmbeddingBatch = array of TSingleVector;
  TQueryArray = array of UTF8String;

  TVectorCandidate = record
    PassageID: TOpcPassageID;
    Distance: Single;
  end;
  TVectorCandidateArray = array of TVectorCandidate;

function DefaultSearchRequest: TSearchRequest;

implementation

class function TOpcOptionalString.None: TOpcOptionalString;
begin
  Result.HasValue := False;
  Result.Value := '';
end;

class function TOpcOptionalString.Some(const AValue: UTF8String): TOpcOptionalString;
begin
  Result.HasValue := True;
  Result.Value := AValue;
end;

class function TOpcOptionalInt64.None: TOpcOptionalInt64;
begin
  Result.HasValue := False;
  Result.Value := 0;
end;

class function TOpcOptionalInt64.Some(AValue: Int64): TOpcOptionalInt64;
begin
  Result.HasValue := True;
  Result.Value := AValue;
end;

constructor TBundleManifest.Create(const AData: TBundleManifestData);
begin
  inherited Create;
  FData := AData;
  FData.Files := Copy(AData.Files);
end;

function TBundleManifest.CopyData: TBundleManifestData;
begin
  Result := FData;
  Result.Files := Copy(FData.Files);
end;

function TBundleManifest.Snapshot: TBundleManifestData;
begin
  Result := CopyData;
end;

function DefaultSearchRequest: TSearchRequest;
begin
  Result.IndexName := '';
  Result.Query := '';
  Result.TopN := 5;
  Result.Mode := smHybrid;
  Result.PathPrefix := TOpcOptionalString.None;
  Result.FullText := False;
end;

end.
