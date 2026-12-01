{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: bundle_manifest
notes:
  - this validates and encodes bundle manifests
---
}
unit Opc.Bundle.Manifest;

{$mode delphi}{$H+}
{$interfaces com}

interface
uses SysUtils, Opc.Core.Types;
function ParseBundleManifest(const AText: UTF8String): TBundleManifestData;
procedure ValidateBundleManifest(const AData: TBundleManifestData);
function ComputeBundleManifestDigest(const AData: TBundleManifestData): UTF8String;
function SerializeBundleManifest(const AData: TBundleManifestData): UTF8String;
implementation
uses fpjson, Opc.Core.Json, Opc.Core.Errors, Opc.Core.Hash,
  Opc.Core.Paths, Opc.Core.Checked;

procedure Bad(const S: string);
begin
  raise EOpcServiceError.Create(secBundleCorrupt, S);
end;

function Get(D: TJSONData; const N: string): TJSONData;
begin
  if (D=nil) or (D.JSONType<>jtObject) then Bad('Expected manifest object');
  Result:=TJSONObject(D).Find(N);
  if Result=nil then Bad('Missing manifest field: '+N);
end;

function GetObject(D:TJSONData; const N:string):TJSONObject;
var V:TJSONData;
begin
  V:=Get(D,N);
  if V.JSONType<>jtObject then Bad('Expected object: '+N);
  Result:=TJSONObject(V);
end;

function GetArray(D:TJSONData; const N:string):TJSONArray;
var V:TJSONData;
begin
  V:=Get(D,N);
  if V.JSONType<>jtArray then Bad('Expected array: '+N);
  Result:=TJSONArray(V);
end;

function AsObject(D:TJSONData; const N:string):TJSONObject;
begin
  if (D=nil) or (D.JSONType<>jtObject) then Bad('Expected object: '+N);
  Result:=TJSONObject(D);
end;

procedure RequireIntegerJson(D:TJSONData);
var I:Integer;
begin
  if D is TJSONFloatNumber then Bad('Manifest numbers must use integer JSON tokens');
  case D.JSONType of
    jtArray: for I:=0 to TJSONArray(D).Count-1 do RequireIntegerJson(TJSONArray(D).Items[I]);
    jtObject: for I:=0 to TJSONObject(D).Count-1 do RequireIntegerJson(TJSONObject(D).Items[I]);
  end;
end;

function RawBundleDigest(D:TJSONObject):UTF8String;
var Clone:TJSONObject; Index:Integer; H:TSha256Bytes;
begin
  if (Get(D,'bundle_digest').JSONType<>jtString) then Bad('Invalid manifest digest');
  Result:=UTF8String(Get(D,'bundle_digest').AsString);
  Clone:=TJSONObject(D.Clone);
  try
    Index:=Clone.IndexOfName('bundle_digest');
    if Index<0 then Bad('Missing manifest digest');
    Clone.Delete(Index);
    H:=Sha256Utf8(CanonicalJsonUtf8(Clone));
    if DigestToHex(H)<>Result then Bad('Manifest raw JSON digest mismatch');
  finally Clone.Free end;
end;

procedure CheckKeys(D:TJSONObject; const A:array of string);
var I,J:Integer; OK:Boolean;
begin
  for I:=0 to D.Count-1 do begin
    OK:=False;
    for J:=Low(A) to High(A) do if D.Names[I]=A[J] then OK:=True;
    if not OK then Bad('Unknown manifest field: '+D.Names[I]);
  end;
end;

function Str(D:TJSONData; const N:string):UTF8String;
var V:TJSONData;
begin
  V:=Get(D,N); if V.JSONType<>jtString then Bad('Invalid string: '+N);
  Result:=UTF8String(V.AsString);
end;

function Num(D:TJSONData; const N:string):QWord;
var V:TJSONData;
begin
  V:=Get(D,N); if (V.JSONType<>jtNumber) or (V.AsInt64<0) or (V.AsInt64>9007199254740991) or
     (V.AsFloat<>V.AsInt64) then Bad('Invalid integer: '+N);
  Result:=QWord(V.AsInt64);
end;

function Bool(D:TJSONData; const N:string):Boolean;
var V:TJSONData;
begin
  V:=Get(D,N); if V.JSONType<>jtBoolean then Bad('Invalid boolean: '+N);
  Result:=V.AsBoolean;
end;

function Opt(D:TJSONData; const N:string):TOpcOptionalString;
var V:TJSONData;
begin
  V:=Get(D,N); if V.JSONType=jtNull then Exit(TOpcOptionalString.None);
  if V.JSONType<>jtString then Bad('Invalid nullable string: '+N);
  Result:=TOpcOptionalString.Some(UTF8String(V.AsString));
end;

function Hex64(const X:UTF8String):Boolean;
var I:Integer;
begin
  Result:=Length(X)=64;
  for I:=1 to Length(X) do if not (X[I] in ['0'..'9','a'..'f']) then Exit(False);
end;

function HasPayload(const Files:TPayloadFileArray; const Path:UTF8String):Boolean;
var I:Integer;
begin
  for I:=0 to High(Files) do if Files[I].Path=Path then Exit(True);
  Result:=False;
end;

function UnsafePath(const S:UTF8String; AllowLeadingSlash:Boolean):Boolean;
var I,Start:Integer; Part:UTF8String;
begin
  Result:=True;
  if (S='') or (Pos(#0,S)>0) or (Pos('\',S)>0) or
     ((not AllowLeadingSlash) and (S[1]='/')) then Exit;
  Start:=1;
  for I:=1 to Length(S)+1 do
    if (I>Length(S)) or (S[I]='/') then begin
      Part:=Copy(S,Start,I-Start);
      if (Part='..') or (Part='.') or ((Part='') and (Start<>1)) then Exit;
      Start:=I+1;
    end;
  Result:=False;
end;

function ReadManifest(const D:TBundleManifestData; IncludeDigest:Boolean):TJSONObject;
var R,F,C,V,E,T,P,A,Z:TJSONObject; Arr:TJSONArray; I:Integer;
begin
  R:=TJSONObject.Create;
  R.Add('schema_version',D.SchemaVersion);
  if IncludeDigest then R.Add('bundle_digest',D.BundleDigest);
  R.Add('index',D.IndexName);
  if D.Description.HasValue then R.Add('description',D.Description.Value) else R.Add('description',TJSONNull.Create);
  R.Add('corpus_revision',D.CorpusRevision); R.Add('builder_version',D.BuilderVersion);
  R.Add('minimum_reader_version',D.MinimumReaderVersion);
  Arr:=TJSONArray.Create;
  for I:=0 to High(D.Files) do begin
    F:=TJSONObject.Create; F.Add('path',D.Files[I].Path);
    F.Add('size_bytes',Int64(D.Files[I].SizeBytes)); F.Add('sha256',D.Files[I].Sha256); Arr.Add(F);
  end;
  R.Add('files',Arr);
  C:=TJSONObject.Create; C.Add('packaged_documents',Int64(D.Counts.PackagedDocuments));
  C.Add('searchable_documents',Int64(D.Counts.SearchableDocuments)); C.Add('chunks',Int64(D.Counts.Chunks));
  C.Add('vectors',Int64(D.Counts.Vectors)); R.Add('counts',C);
  V:=TJSONObject.Create; V.Add('path',D.VectorLayout.Path); V.Add('dtype',D.VectorLayout.DataType);
  V.Add('dimensions',Int64(D.VectorLayout.Dimensions)); V.Add('rows',Int64(D.VectorLayout.Rows));
  V.Add('normalized',D.VectorLayout.Normalized); V.Add('row_map',D.VectorLayout.RowMap);
  V.Add('format_version',Int64(D.VectorLayout.FormatVersion)); R.Add('vector_layout',V);
  E:=TJSONObject.Create; E.Add('profile_id',D.Embedding.ProfileID);
  E.Add('inference_batch_policy',D.Embedding.InferenceBatchPolicy); E.Add('model_id',D.Embedding.ModelID);
  E.Add('model_sha256',D.Embedding.ModelSha256); E.Add('tokenizer_id',D.Embedding.TokenizerID);
  E.Add('tokenizer_sha256',D.Embedding.TokenizerSha256); E.Add('dimensions',Int64(D.Embedding.Dimensions));
  E.Add('token_limit',Int64(D.Embedding.TokenLimit)); E.Add('maximum_sequence_length',Int64(D.Embedding.MaximumSequenceLength));
  E.Add('pooling',D.Embedding.Pooling); E.Add('normalization',D.Embedding.Normalization);
  E.Add('tokenizer_family',D.Embedding.TokenizerFamily); E.Add('do_basic_tokenize',D.Embedding.DoBasicTokenize);
  E.Add('clean_text',D.Embedding.CleanText); E.Add('do_lower_case',D.Embedding.DoLowerCase);
  E.Add('strip_accents',D.Embedding.StripAccents); E.Add('split_on_punctuation',D.Embedding.SplitOnPunctuation);
  E.Add('tokenize_chinese_chars',D.Embedding.TokenizeChineseChars); E.Add('unicode_normalization',D.Embedding.UnicodeNormalization);
  if D.Embedding.SpecialTokens=nil then E.Add('special_tokens',TJSONObject.Create)
  else E.Add('special_tokens',D.Embedding.SpecialTokens.CloneData);
  E.Add('truncation',D.Embedding.Truncation); E.Add('heading_body_separator',D.Embedding.HeadingBodySeparator);
  E.Add('passage_window_tokens',Int64(D.Embedding.PassageWindowTokens));
  E.Add('passage_overlap_tokens',Int64(D.Embedding.PassageOverlapTokens));
  E.Add('document_recipe',D.Embedding.DocumentRecipe); E.Add('query_recipe',D.Embedding.QueryRecipe);
  E.Add('unicode_version',D.Embedding.UnicodeVersion); R.Add('embedding',E);
  T:=TJSONObject.Create; T.Add('fts_schema_version',Int64(D.Text.FtsSchemaVersion));
  T.Add('tokenizer',D.Text.Tokenizer); T.Add('chunking_policy',D.Text.ChunkingPolicy);
  T.Add('rrf_constant',Int64(D.Text.RrfConstant)); T.Add('candidate_factor',Int64(D.Text.CandidateFactor));
  T.Add('minimum_candidate_count',Int64(D.Text.MinimumCandidateCount));
  T.Add('maximum_candidate_count',Int64(D.Text.MaximumCandidateCount)); R.Add('text',T);
  if D.SearchProfile=spExact then R.Add('search_profile','exact') else R.Add('search_profile','hnsw');
  if D.RootDocument.HasValue then R.Add('root_document',D.RootDocument.Value) else R.Add('root_document',TJSONNull.Create);
  R.Add('root_selection_policy',D.RootSelectionPolicy);
  P:=TJSONObject.Create; P.Add('path',D.ProvenancePath); P.Add('schema_version',D.ProvenanceSchemaVersion);
  P.Add('source_count',Int64(D.ProvenanceSourceCount)); P.Add('source_identity_policy',D.SourceIdentityPolicy); R.Add('provenance',P);
  R.Add('citation_policy',D.CitationPolicy);
  if D.HasAnnProfile then begin
    A:=TJSONObject.Create; A.Add('engine',D.Ann.Engine); A.Add('version',D.Ann.Version);
    A.Add('metric',D.Ann.Metric); A.Add('scalar_type',D.Ann.ScalarType);
    A.Add('serialization_compatibility',D.Ann.SerializationCompatibility); A.Add('path','vectors.usearch');
    Z:=TJSONObject.Create; Z.Add('connectivity',Int64(D.Ann.Connectivity));
    Z.Add('expansion_add',Int64(D.Ann.ExpansionAdd)); Z.Add('expansion_search',Int64(D.Ann.ExpansionSearch));
    A.Add('construction',Z); R.Add('ann',A);
  end;
  Result:=R;
end;

function ComputeBundleManifestDigest(const AData:TBundleManifestData):UTF8String;
var R:TJSONObject; H:TSha256Bytes;
begin
  R:=ReadManifest(AData,False);
  try H:=Sha256Utf8(CanonicalJsonUtf8(R)); Result:=DigestToHex(H) finally R.Free end;
end;

function SerializeBundleManifest(const AData:TBundleManifestData):UTF8String;
var R:TJSONObject;
begin
  ValidateBundleManifest(AData); R:=ReadManifest(AData,True);
  try Result:=CanonicalJsonUtf8(R) finally R.Free end;
end;

function PayloadSize(const Files:TPayloadFileArray; const Path:UTF8String):QWord;
var I:Integer;
begin
  for I:=0 to High(Files) do if Files[I].Path=Path then Exit(Files[I].SizeBytes);
  Bad('Required payload file is missing');
end;

procedure RequireName(const S:UTF8String; const LabelText:string);
begin
  try RequireCanonicalDocumentName(S);
  except on E:Exception do Bad('Invalid '+LabelText+': '+E.Message) end;
end;

function ValidUnicodeVersion(const S:UTF8String):Boolean;
var I, Dots:Integer;
begin
  Dots:=0; Result:=Length(S)>0;
  for I:=1 to Length(S) do begin
    if S[I]='.' then Inc(Dots)
    else if not (S[I] in ['0'..'9']) then Exit(False);
  end;
  Result:=Result and (Dots=2) and (S[1] in ['0'..'9']) and
    (S[Length(S)] in ['0'..'9']);
end;

procedure ValidateBundleManifest(const AData:TBundleManifestData);
var I,J:Integer; F:TPayloadFile; TokenData:TJSONData; TokenObject:TJSONObject;
begin
  if AData.SchemaVersion<>'opc.bundle/1' then raise EOpcServiceError.Create(secUnsupportedBundleVersion,'Unsupported bundle schema');
  if (AData.MinimumReaderVersion<>'1.0.0') then raise EOpcServiceError.Create(secUnsupportedBundleVersion,'Unsupported minimum reader version');
  if (AData.IndexName='') or (AData.BuilderVersion='') or (AData.CorpusRevision='') then Bad('Required manifest string is empty');
  if (AData.VectorLayout.DataType<>'float32-le') or not AData.VectorLayout.Normalized or
     (AData.VectorLayout.RowMap<>'sqlite:passages.vector_row') or (AData.VectorLayout.FormatVersion<>1) then Bad('Unsupported vector layout');
  if UnsafePath(AData.VectorLayout.Path,False) or (AData.VectorLayout.Dimensions=0) then Bad('Invalid vector layout values');
  if (AData.Embedding.Normalization<>'l2') or (AData.Embedding.Pooling<>'attention_masked_mean') or
     (AData.Embedding.TokenizerFamily<>'wordpiece') or (AData.Embedding.InferenceBatchPolicy<>'single_sample') then Bad('Unsupported embedding profile');
  if not Hex64(AData.Embedding.ModelSha256) or not Hex64(AData.Embedding.TokenizerSha256) then Bad('Invalid embedding digest');
  if (AData.Embedding.ProfileID='') or (AData.Embedding.ModelID='') or (AData.Embedding.TokenizerID='') or
     (AData.Embedding.Dimensions=0) or (AData.Embedding.TokenLimit=0) or
     (AData.Embedding.MaximumSequenceLength=0) or (AData.Embedding.PassageWindowTokens=0) or
     not ValidUnicodeVersion(AData.Embedding.UnicodeVersion) or
     not ((AData.Embedding.Truncation='reject') or (AData.Embedding.Truncation='truncate_end')) or
     not ((AData.Embedding.UnicodeNormalization='none') or (AData.Embedding.UnicodeNormalization='NFC') or
          (AData.Embedding.UnicodeNormalization='NFKC')) then Bad('Invalid embedding profile values');
  if not AData.Embedding.DoBasicTokenize or not AData.Embedding.CleanText then
    Bad('Unsupported embedding tokenizer flags');
  if (AData.Text.FtsSchemaVersion<>1) or (AData.Text.CandidateFactor<>4) or (AData.Text.MinimumCandidateCount<>40) or
     (AData.Text.RrfConstant<>60) or (AData.Text.MaximumCandidateCount<200) then Bad('Unsupported text profile');
  if (AData.CitationPolicy<>'public_uri_when_known') and (AData.CitationPolicy<>'repository_relative') then Bad('Invalid citation policy');
  if (AData.ProvenanceSchemaVersion<>'opc.provenance/1') or (AData.ProvenancePath<>'provenance.json') or
     (AData.SourceIdentityPolicy<>'opc.source/1') or (AData.RootSelectionPolicy<>'opc.root/1') then Bad('Unsupported provenance policy');
  if AData.RootDocument.HasValue and UnsafePath(AData.RootDocument.Value,True) then Bad('Invalid root document name');
  if AData.RootDocument.HasValue then RequireName(AData.RootDocument.Value,'root document');
  if AData.Embedding.SpecialTokens=nil then Bad('Embedding special tokens are missing');
  TokenData:=AData.Embedding.SpecialTokens.CloneData;
  try
    if TokenData.JSONType<>jtObject then Bad('Special tokens must be an object');
    TokenObject:=TJSONObject(TokenData);
    for I:=0 to TokenObject.Count-1 do
      if TokenObject.Items[I].JSONType<>jtString then Bad('Special token values must be strings');
  finally TokenData.Free end;
  if (AData.Counts.PackagedDocuments>9007199254740991) or (AData.Counts.SearchableDocuments>9007199254740991) or
     (AData.Counts.Chunks>9007199254740991) or (AData.Counts.Vectors>9007199254740991) or
     (AData.VectorLayout.Dimensions>9007199254740991) or (AData.VectorLayout.Rows>9007199254740991) or
     (AData.ProvenanceSourceCount>9007199254740991) or
     (AData.Embedding.Dimensions>9007199254740991) or (AData.Embedding.TokenLimit>9007199254740991) or
     (AData.Embedding.MaximumSequenceLength>9007199254740991) or
     (AData.Embedding.PassageWindowTokens>9007199254740991) or
     (AData.Embedding.PassageOverlapTokens>9007199254740991) or
     (AData.Text.FtsSchemaVersion>9007199254740991) or (AData.Text.RrfConstant>9007199254740991) or
     (AData.Text.CandidateFactor>9007199254740991) or
     (AData.Text.MinimumCandidateCount>9007199254740991) or
     (AData.Text.MaximumCandidateCount>9007199254740991) then Bad('Manifest integer exceeds the safe JSON range');
  for I:=0 to High(AData.Files) do begin
    F:=AData.Files[I];
    if UnsafePath(F.Path,False) or not Hex64(F.Sha256) or
       (F.SizeBytes>9007199254740991) then Bad('Invalid payload file entry');
    for J:=0 to I-1 do if AData.Files[J].Path=F.Path then Bad('Duplicate payload file path');
  end;
  if Length(AData.Files)=0 then Bad('Empty payload inventory');
  if (not HasPayload(AData.Files,'documents.sqlite')) or (not HasPayload(AData.Files,'vectors.f32')) or
     (not HasPayload(AData.Files,'provenance.json')) then Bad('Required payload file is missing');
  if AData.VectorLayout.Rows<>AData.Counts.Vectors then Bad('Vector rows differ from vector count');
  if AData.VectorLayout.Dimensions<>AData.Embedding.Dimensions then Bad('Vector and embedding dimensions differ');
  if AData.ProvenanceSourceCount<>AData.Counts.PackagedDocuments then Bad('Provenance source count differs from packaged documents');
  if AData.Counts.SearchableDocuments>AData.Counts.PackagedDocuments then Bad('Searchable documents exceed packaged documents');
  try
    if CheckedVectorBytes(AData.VectorLayout.Rows,AData.VectorLayout.Dimensions,4)<>
       PayloadSize(AData.Files,AData.VectorLayout.Path) then Bad('Vector matrix byte count differs from layout');
  except
    on E:EOpcServiceError do raise;
    on E:Exception do Bad('Invalid vector matrix byte count: '+E.Message);
  end;
  if AData.SearchProfile=spHnsw then begin
    if not AData.HasAnnProfile or (AData.Ann.Engine<>'usearch') or (AData.Ann.Version<>'2.21.0') or
       (AData.Ann.Metric<>'cosine') or (AData.Ann.ScalarType<>'float32') or
       (AData.Ann.SerializationCompatibility<>'usearch-c-api-2.21.0-f32-cosine-v1') or
       (AData.Ann.Connectivity<2) or (AData.Ann.Connectivity>128) or (AData.Ann.ExpansionAdd<1) or
       (AData.Ann.ExpansionAdd>65536) or (AData.Ann.ExpansionSearch<1) or (AData.Ann.ExpansionSearch>65536) then Bad('Unsupported ANN profile');
    if AData.Ann.ExpansionAdd<AData.Ann.Connectivity then Bad('ANN add expansion is below connectivity');
    if not HasPayload(AData.Files,'vectors.usearch') then Bad('ANN payload is missing');
  end else begin
    if AData.HasAnnProfile then Bad('Unexpected ANN profile');
    if HasPayload(AData.Files,'vectors.usearch') then Bad('Unexpected ANN payload');
  end;
  if not Hex64(AData.BundleDigest) then Bad('Invalid bundle digest');
  if ComputeBundleManifestDigest(AData)<>AData.BundleDigest then Bad('Manifest digest mismatch');
end;

function ParseBundleManifest(const AText:UTF8String):TBundleManifestData;
var V:IOpcJsonValue; R,X,C:TJSONObject; A:TJSONArray; I:Integer;
begin
  try
    V:=ParseOpcJson(AText);
    if not V.IsObject then Bad('Manifest root must be an object');
    R:=TJSONObject(V.CloneData);
    try
      RequireIntegerJson(R);
      RawBundleDigest(R);
    finally R.Free end;
    R:=TJSONObject(V.CloneData);
    try
      CheckKeys(R,['schema_version','bundle_digest','index','description','corpus_revision','builder_version','minimum_reader_version','files','counts','vector_layout','embedding','text','search_profile','root_document','root_selection_policy','provenance','citation_policy','ann']);
      Result.SchemaVersion:=Str(R,'schema_version'); Result.BundleDigest:=Str(R,'bundle_digest');
      Result.IndexName:=Str(R,'index'); Result.Description:=Opt(R,'description');
      Result.CorpusRevision:=Str(R,'corpus_revision'); Result.BuilderVersion:=Str(R,'builder_version');
      Result.MinimumReaderVersion:=Str(R,'minimum_reader_version'); Result.CitationPolicy:=Str(R,'citation_policy');
      Result.RootDocument:=Opt(R,'root_document'); Result.RootSelectionPolicy:=Str(R,'root_selection_policy');
      A:=GetArray(R,'files'); SetLength(Result.Files,A.Count);
      for I:=0 to A.Count-1 do begin X:=AsObject(A[I],'files item'); CheckKeys(X,['path','size_bytes','sha256']); Result.Files[I].Path:=Str(X,'path'); Result.Files[I].SizeBytes:=Num(X,'size_bytes'); Result.Files[I].Sha256:=Str(X,'sha256') end;
      X:=GetObject(R,'counts'); CheckKeys(X,['packaged_documents','searchable_documents','chunks','vectors']);
      Result.Counts.PackagedDocuments:=Num(X,'packaged_documents'); Result.Counts.SearchableDocuments:=Num(X,'searchable_documents'); Result.Counts.Chunks:=Num(X,'chunks'); Result.Counts.Vectors:=Num(X,'vectors');
      X:=GetObject(R,'vector_layout'); CheckKeys(X,['path','dtype','dimensions','rows','normalized','row_map','format_version']);
      Result.VectorLayout.Path:=Str(X,'path'); Result.VectorLayout.DataType:=Str(X,'dtype'); Result.VectorLayout.Dimensions:=Num(X,'dimensions'); Result.VectorLayout.Rows:=Num(X,'rows'); Result.VectorLayout.Normalized:=Bool(X,'normalized'); Result.VectorLayout.RowMap:=Str(X,'row_map'); Result.VectorLayout.FormatVersion:=Num(X,'format_version');
      X:=GetObject(R,'embedding'); CheckKeys(X,['profile_id','inference_batch_policy','model_id','model_sha256','tokenizer_id','tokenizer_sha256','dimensions','token_limit','maximum_sequence_length','pooling','normalization','tokenizer_family','do_basic_tokenize','clean_text','do_lower_case','strip_accents','split_on_punctuation','tokenize_chinese_chars','unicode_normalization','special_tokens','truncation','heading_body_separator','passage_window_tokens','passage_overlap_tokens','document_recipe','query_recipe','unicode_version']);
      if Get(X,'special_tokens').JSONType<>jtObject then Bad('Special tokens must be an object');
      Result.Embedding.ProfileID:=Str(X,'profile_id'); Result.Embedding.InferenceBatchPolicy:=Str(X,'inference_batch_policy'); Result.Embedding.ModelID:=Str(X,'model_id'); Result.Embedding.ModelSha256:=Str(X,'model_sha256'); Result.Embedding.TokenizerID:=Str(X,'tokenizer_id'); Result.Embedding.TokenizerSha256:=Str(X,'tokenizer_sha256'); Result.Embedding.Dimensions:=Num(X,'dimensions'); Result.Embedding.TokenLimit:=Num(X,'token_limit'); Result.Embedding.MaximumSequenceLength:=Num(X,'maximum_sequence_length'); Result.Embedding.Pooling:=Str(X,'pooling'); Result.Embedding.Normalization:=Str(X,'normalization'); Result.Embedding.TokenizerFamily:=Str(X,'tokenizer_family'); Result.Embedding.DoBasicTokenize:=Bool(X,'do_basic_tokenize'); Result.Embedding.CleanText:=Bool(X,'clean_text'); Result.Embedding.DoLowerCase:=Bool(X,'do_lower_case'); Result.Embedding.StripAccents:=Bool(X,'strip_accents'); Result.Embedding.SplitOnPunctuation:=Bool(X,'split_on_punctuation'); Result.Embedding.TokenizeChineseChars:=Bool(X,'tokenize_chinese_chars'); Result.Embedding.UnicodeNormalization:=Str(X,'unicode_normalization'); Result.Embedding.SpecialTokens:=OpcJsonValueCopyOf(Get(X,'special_tokens')); Result.Embedding.Truncation:=Str(X,'truncation'); Result.Embedding.HeadingBodySeparator:=Str(X,'heading_body_separator'); Result.Embedding.PassageWindowTokens:=Num(X,'passage_window_tokens'); Result.Embedding.PassageOverlapTokens:=Num(X,'passage_overlap_tokens'); Result.Embedding.DocumentRecipe:=Str(X,'document_recipe'); Result.Embedding.QueryRecipe:=Str(X,'query_recipe'); Result.Embedding.UnicodeVersion:=Str(X,'unicode_version');
      Result.Embedding.BatchSize:=64;
      X:=GetObject(R,'text'); CheckKeys(X,['fts_schema_version','tokenizer','chunking_policy','rrf_constant','candidate_factor','minimum_candidate_count','maximum_candidate_count']);
      Result.Text.FtsSchemaVersion:=Num(X,'fts_schema_version'); Result.Text.Tokenizer:=Str(X,'tokenizer'); Result.Text.ChunkingPolicy:=Str(X,'chunking_policy'); Result.Text.RrfConstant:=Num(X,'rrf_constant'); Result.Text.CandidateFactor:=Num(X,'candidate_factor'); Result.Text.MinimumCandidateCount:=Num(X,'minimum_candidate_count'); Result.Text.MaximumCandidateCount:=Num(X,'maximum_candidate_count');
      if Str(R,'search_profile')='exact' then Result.SearchProfile:=spExact else if Str(R,'search_profile')='hnsw' then Result.SearchProfile:=spHnsw else Bad('Invalid search profile');
      X:=GetObject(R,'provenance'); CheckKeys(X,['path','schema_version','source_count','source_identity_policy']); Result.ProvenancePath:=Str(X,'path'); Result.ProvenanceSchemaVersion:=Str(X,'schema_version'); Result.ProvenanceSourceCount:=Num(X,'source_count'); Result.SourceIdentityPolicy:=Str(X,'source_identity_policy');
      Result.HasAnnProfile:=R.Find('ann')<>nil;
      if Result.HasAnnProfile then begin
        X:=AsObject(R.Find('ann'),'ann'); CheckKeys(X,['engine','version','metric','scalar_type','serialization_compatibility','path','construction']);
        if Str(X,'path')<>'vectors.usearch' then Bad('Invalid ANN path');
        Result.Ann.Engine:=Str(X,'engine'); Result.Ann.Version:=Str(X,'version'); Result.Ann.Metric:=Str(X,'metric'); Result.Ann.ScalarType:=Str(X,'scalar_type'); Result.Ann.SerializationCompatibility:=Str(X,'serialization_compatibility');
        C:=GetObject(X,'construction'); CheckKeys(C,['connectivity','expansion_add','expansion_search']); Result.Ann.Connectivity:=Num(C,'connectivity'); Result.Ann.ExpansionAdd:=Num(C,'expansion_add'); Result.Ann.ExpansionSearch:=Num(C,'expansion_search');
      end;
    finally R.Free end;
    ValidateBundleManifest(Result);
  except
    on E:EOpcServiceError do raise;
    on E:Exception do Bad('Invalid manifest JSON: '+E.Message);
  end;
end;
end.

