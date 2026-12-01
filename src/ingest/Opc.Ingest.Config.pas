{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: build_configuration
notes:
  - this loads closed version 1 build configuration
  - filesystem paths resolve from the configuration directory
---
}
unit Opc.Ingest.Config;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  Opc.Core.Json, Opc.Core.Types,
  Opc.Ingest.Discovery;

type
  TBuildAlias = record
    Name: UTF8String;
    Target: UTF8String;
  end;
  TBuildAliasArray = array of TBuildAlias;

  TBuildCorpus = record
    Name: UTF8String;
    Description: TOpcOptionalString;
    Revision: UTF8String;
    EmbeddingProfileID: UTF8String;
    OutputDirectory: UTF8String;
    RelatedDocsBase: UTF8String;
    LinkedDocuments: UTF8String;
    Discovery: TDiscoveryConfig;
    Aliases: TBuildAliasArray;
    SearchProfile: TOpcSearchProfile;
    Ann: TAnnProfile;
  end;
  TBuildCorpusArray = array of TBuildCorpus;

  TBuildEmbeddingProfile = record
    ID: UTF8String;
    ModelFile: UTF8String;
    TokenizerFile: UTF8String;
    Embedding: TEmbeddingProfile;
  end;
  TBuildEmbeddingProfileArray = array of TBuildEmbeddingProfile;

  TBuildSearchDefaults = record
    DefaultTopN: QWord;
    MaximumTopN: QWord;
    RrfConstant: QWord;
    CandidateFactor: QWord;
    MinimumCandidates: QWord;
    MaximumCandidates: QWord;
  end;

  TBuildLimits = record
    MaximumDocumentBytes: QWord;
    MaximumInputJsonBytes: QWord;
    MaximumQueryBytes: QWord;
    MaximumResponseJsonBytes: QWord;
  end;

  TBuildConfig = record
    SchemaVersion: UTF8String;
    ConfigDirectory: UTF8String;
    Corpora: TBuildCorpusArray;
    EmbeddingProfiles: TBuildEmbeddingProfileArray;
    SearchDefaults: TBuildSearchDefaults;
    Limits: TBuildLimits;
    RequireRootDocument: Boolean;
    UnresolvedReferences: UTF8String;
    Raw: IOpcJsonValue;
  end;

function ParseBuildConfig(const AText, ABaseDirectory: UTF8String): TBuildConfig;
function LoadBuildConfig(const APath: UTF8String): TBuildConfig;

implementation

uses
  Classes, SysUtils, fpjson, Opc.Core.Errors, Opc.Core.Paths,
  Opc.Core.Utf8, Opc.Text.Unicode, Opc.Ingest.Yaml;

const
  DEFAULT_DOCUMENT_EXCLUDES: array[0..5] of UTF8String = (
    '.git/**', 'node_modules/**', 'target/**', 'build/**', '.cache/**', 'out/**');
  OPTIONAL_DOCUMENT_LIMIT = 4 * 1024 * 1024;
  MAX_SAFE_INTEGER = QWord(9007199254740991);

procedure Invalid(const AMessage: string);
begin
  raise EOpcCoreError.Create(cekInvalidArgument, AMessage);
end;

procedure RequireObject(AData: TJSONData; const APath: string);
begin
  if (AData = nil) or (AData.JSONType <> jtObject) then
    Invalid(APath + ' must be a mapping');
end;

procedure RequireArray(AData: TJSONData; const APath: string);
begin
  if (AData = nil) or (AData.JSONType <> jtArray) then
    Invalid(APath + ' must be a sequence');
end;

function RequiredField(AObject: TJSONObject; const AName, APath: string): TJSONData;
begin
  Result := AObject.Find(AName);
  if Result = nil then Invalid(APath + '.' + AName + ' is required');
end;

function OptionalField(AObject: TJSONObject; const AName: string): TJSONData;
begin
  Result := AObject.Find(AName);
end;

function IsAllowedField(const AName: string; const AAllowed: array of string): Boolean;
var
  I: SizeInt;
begin
  for I := 0 to High(AAllowed) do
    if AName = AAllowed[I] then Exit(True);
  Result := False;
end;

function ContainsString(const AValues: TOpcStringArray;
  const AValue: UTF8String): Boolean;
var
  I: SizeInt;
begin
  for I := 0 to High(AValues) do
    if AValues[I] = AValue then Exit(True);
  Result := False;
end;

function IsIdentifier(const AValue: UTF8String): Boolean;
var
  I: SizeInt;
begin
  if (Length(AValue) = 0) or (Length(AValue) > 64) or
     not (AValue[1] in ['a'..'z', 'A'..'Z', '0'..'9']) then Exit(False);
  for I := 2 to Length(AValue) do
    if not (AValue[I] in ['a'..'z', 'A'..'Z', '0'..'9', '.', '_', '-']) then
      Exit(False);
  Result := True;
end;

procedure RequireDigest(const AValue: UTF8String; const APath: string);
var
  I: SizeInt;
begin
  if Length(AValue) <> 64 then Invalid(APath + ' must be a lowercase SHA-256 digest');
  for I := 1 to Length(AValue) do
    if not (AValue[I] in ['0'..'9', 'a'..'f']) then
      Invalid(APath + ' must be a lowercase SHA-256 digest');
end;

procedure RequireUnicodeVersion(const AValue: UTF8String; const APath: string);
var
  I, Dots: SizeInt;
begin
  Dots := 0;
  if AValue = '' then Invalid(APath + ' must be a dotted version');
  for I := 1 to Length(AValue) do
    if AValue[I] = '.' then Inc(Dots)
    else if not (AValue[I] in ['0'..'9']) then Invalid(APath + ' must be a dotted version');
  if Dots <> 2 then Invalid(APath + ' must be a dotted version');
end;

function IsPathInside(const APath, ADirectory: UTF8String): Boolean;
var
  Prefix: UTF8String;
begin
  Prefix := ExcludeTrailingPathDelimiter(string(ADirectory));
  Result := (APath = UTF8String(Prefix)) or
    ((Length(APath) > Length(Prefix)) and
     (Copy(APath, 1, Length(Prefix)) = UTF8String(Prefix)) and
     (APath[Length(Prefix) + 1] = PathDelim));
end;

procedure CheckFields(AObject: TJSONObject; const APath: string;
  const AAllowed: array of string);
var
  I: SizeInt;
  Name: string;
begin
  for I := 0 to AObject.Count - 1 do begin
    Name := AObject.Names[I];
    if not IsAllowedField(Name, AAllowed) then
      Invalid(APath + ' has an unknown field ' + Name);
  end;
end;

function StringValue(AData: TJSONData; const APath: string;
  AAllowEmpty: Boolean = False): UTF8String;
begin
  if (AData = nil) or (AData.JSONType <> jtString) then
    Invalid(APath + ' must be a string');
  Result := UTF8String(AData.AsString);
  RequireValidUtf8(Result, APath);
  if (Result = '') and not AAllowEmpty then Invalid(APath + ' must not be empty');
  if Pos(#0, string(Result)) > 0 then Invalid(APath + ' contains NUL');
end;

function BooleanValue(AData: TJSONData; const APath: string): Boolean;
begin
  if (AData = nil) or (AData.JSONType <> jtBoolean) then
    Invalid(APath + ' must be a Boolean');
  Result := AData.AsBoolean;
end;

function UnsignedValue(AData: TJSONData; const APath: string;
  AMinimum, AMaximum: QWord): QWord;
var
  Lexeme: UTF8String;
  I: SizeInt;
begin
  if (AData = nil) or (AData.JSONType <> jtNumber) then
    Invalid(APath + ' must be an integer');
  if AMaximum > MAX_SAFE_INTEGER then AMaximum := MAX_SAFE_INTEGER;
  Lexeme := UTF8String(AData.AsJSON);
  if (Lexeme = '') or (Length(Lexeme) > 16) then
    Invalid(APath + ' is outside the supported integer range');
  for I := 1 to Length(Lexeme) do
    if not (Lexeme[I] in ['0'..'9']) then
      Invalid(APath + ' must be an unsigned integer');
  if not TryStrToQWord(string(Lexeme), Result) then
    Invalid(APath + ' is outside the supported integer range');
  if (Result < AMinimum) or (Result > AMaximum) then
    Invalid(APath + ' is outside the supported range');
end;

procedure RequireConstString(AObject: TJSONObject; const AName, AExpected,
  APath: string);
begin
  if StringValue(RequiredField(AObject, AName, APath), APath + '.' + AName) <>
     UTF8String(AExpected) then
    Invalid(APath + '.' + AName + ' is not supported');
end;

function StringArray(AData: TJSONData; const APath: string;
  ARequireItem: Boolean): TOpcStringArray;
var
  Values: TJSONArray;
  I: SizeInt;
begin
  RequireArray(AData, APath);
  Values := TJSONArray(AData);
  if ARequireItem and (Values.Count = 0) then Invalid(APath + ' must not be empty');
  SetLength(Result, Values.Count);
  for I := 0 to Values.Count - 1 do
    Result[I] := StringValue(Values.Items[I], APath + '[' + IntToStr(I) + ']');
end;

function ResolvePath(const APath, ABase, ALabel: UTF8String): UTF8String;
var
  Value: string;
begin
  RequireValidUtf8(APath, string(ALabel));
  if (APath = '') or (Pos(#0, string(APath)) > 0) then
    Invalid(string(ALabel) + ' is empty or contains NUL');
  if (APath[1] = '/') or ((Length(APath) >= 3) and
     (APath[2] = ':') and (APath[3] in ['/', '\'])) then Value := string(APath)
  else Value := IncludeTrailingPathDelimiter(string(ABase)) + string(APath);
  Result := UTF8String(ExpandFileName(Value));
  RequireValidUtf8(Result, string(ALabel));
end;

procedure ValidateNamePattern(var APattern: UTF8String; const APath: string);
begin
  APattern := NormalizeNFC(APattern);
  try
    ValidateGlob(APattern);
  except
    on E: EOpcCoreError do Invalid(APath + ': ' + E.Message);
  end;
end;

procedure ReadGlobArray(AData: TJSONData; const APath: string;
  ARequired: Boolean; out AValues: TOpcStringArray);
var
  I: SizeInt;
begin
  AValues := StringArray(AData, APath, ARequired);
  for I := 0 to High(AValues) do
    ValidateNamePattern(AValues[I], APath + '[' + IntToStr(I) + ']');
end;

function ParseSourceRoots(AData: TJSONData; const ABase, APath: string): TSourceRootArray;
var
  Roots: TJSONArray;
  Root: TJSONObject;
  I, J: SizeInt;
begin
  RequireArray(AData, APath);
  Roots := TJSONArray(AData);
  if Roots.Count = 0 then Invalid(APath + ' must not be empty');
  SetLength(Result, Roots.Count);
  for I := 0 to Roots.Count - 1 do begin
    Root := TJSONObject(Roots.Items[I]);
    RequireObject(Root, APath + '[' + IntToStr(I) + ']');
    CheckFields(Root, APath + '[' + IntToStr(I) + ']', ['path', 'logical_prefix']);
    Result[I].Path := ResolvePath(
      StringValue(RequiredField(Root, 'path', APath + '[' + IntToStr(I) + ']'), APath + '.path'),
      ABase, UTF8String(APath + '.path'));
    Result[I].LogicalPrefix := NormalizeNFC(StringValue(
      RequiredField(Root, 'logical_prefix', APath + '[' + IntToStr(I) + ']'),
      APath + '.logical_prefix', True));
    if Result[I].LogicalPrefix <> '' then begin
      try RequireCanonicalDocumentName(Result[I].LogicalPrefix);
      except on E: EOpcCoreError do Invalid(APath + '.logical_prefix: ' + E.Message); end;
      if Result[I].LogicalPrefix = '/' then
        Invalid(APath + '.logical_prefix must be empty or root relative');
    end;
    for J := 0 to I - 1 do
      if (Result[J].Path = Result[I].Path) and
         (Result[J].LogicalPrefix = Result[I].LogicalPrefix) then
        Invalid(APath + ' contains the same source root twice');
  end;
end;

procedure ParseDocuments(ADocument: TJSONObject; const APath: string;
  var ADiscovery: TDiscoveryConfig;
  out ALinkedDocuments: UTF8String);
var
  I: SizeInt;
  Value: TJSONData;
begin
  CheckFields(ADocument, APath, ['include', 'exclude', 'linked_documents',
    'optional_sources', 'symlink_policy']);
  ReadGlobArray(RequiredField(ADocument, 'include', APath), APath + '.include',
    True, ADiscovery.DocumentIncludes);
  Value := OptionalField(ADocument, 'exclude');
  if Value = nil then begin
    SetLength(ADiscovery.DocumentExcludes, Length(DEFAULT_DOCUMENT_EXCLUDES));
    for I := 0 to High(DEFAULT_DOCUMENT_EXCLUDES) do
      ADiscovery.DocumentExcludes[I] := DEFAULT_DOCUMENT_EXCLUDES[I];
  end else
    ReadGlobArray(Value, APath + '.exclude', False, ADiscovery.DocumentExcludes);
  Value := OptionalField(ADocument, 'optional_sources');
  if Value = nil then ADiscovery.OptionalDocumentIncludes := nil
  else ReadGlobArray(Value, APath + '.optional_sources', False,
    ADiscovery.OptionalDocumentIncludes);
  for I := 0 to High(ADiscovery.OptionalDocumentIncludes) do begin
    if not ContainsString(ADiscovery.DocumentIncludes,
      ADiscovery.OptionalDocumentIncludes[I]) then
      Invalid(APath + '.optional_sources must contain exact include patterns');
  end;
  Value := OptionalField(ADocument, 'linked_documents');
  if Value = nil then ALinkedDocuments := 'explicit'
  else begin
    ALinkedDocuments := StringValue(Value, APath + '.linked_documents');
    if (ALinkedDocuments <> 'explicit') and
       (ALinkedDocuments <> 'transitive') then
      Invalid(APath + '.linked_documents has an unsupported value');
  end;
  RequireConstString(ADocument, 'symlink_policy', 'reject', APath);
end;

procedure ParseSearch(TSearch: TJSONObject; const APath: string;
  var ADiscovery: TDiscoveryConfig);
var
  Value: TJSONData;
begin
  CheckFields(TSearch, APath, ['include', 'exclude']);
  ReadGlobArray(RequiredField(TSearch, 'include', APath), APath + '.include',
    True, ADiscovery.SearchIncludes);
  Value := OptionalField(TSearch, 'exclude');
  if Value = nil then ADiscovery.SearchExcludes := nil
  else ReadGlobArray(Value, APath + '.exclude', False, ADiscovery.SearchExcludes);
end;

procedure ParseAliases(AAliases: TJSONData; const APath: string;
  out AResult: TBuildAliasArray);
var
  Obj: TJSONObject;
  I: SizeInt;
  Name, Target: UTF8String;
begin
  if AAliases = nil then begin AResult := nil; Exit; end;
  RequireObject(AAliases, APath);
  Obj := TJSONObject(AAliases);
  SetLength(AResult, Obj.Count);
  for I := 0 to Obj.Count - 1 do begin
    Name := UTF8String(Obj.Names[I]);
    Target := StringValue(Obj.Items[I], APath + '.' + string(Name));
    RequireValidUtf8(Name, APath + ' alias name');
    try
      RequireCanonicalDocumentName(Name);
      RequireCanonicalDocumentName(Target);
    except
      on E: EOpcCoreError do Invalid(APath + ' contains a non-canonical alias: ' + E.Message);
    end;
    if (Name[Length(Name)] = '/') or (Target[Length(Target)] = '/') then
      Invalid(APath + ' aliases must name files');
    AResult[I].Name := Name;
    AResult[I].Target := Target;
  end;
end;

procedure ParseVectorIndex(AData: TJSONData; const APath: string;
  out AProfile: TOpcSearchProfile; out AAnn: TAnnProfile);
var
  Obj, Construction: TJSONObject;
  Kind, Version, Marker: UTF8String;
  Value: TJSONData;
begin
  RequireObject(AData, APath);
  Obj := TJSONObject(AData);
  Value := RequiredField(Obj, 'profile', APath);
  Kind := StringValue(Value, APath + '.profile');
  if Kind = 'exact' then begin
    CheckFields(Obj, APath, ['profile']);
    AProfile := spExact;
    AAnn.Engine := '';
    AAnn.Version := '';
    AAnn.Metric := '';
    AAnn.ScalarType := '';
    AAnn.SerializationCompatibility := '';
    AAnn.Connectivity := 0;
    AAnn.ExpansionAdd := 0;
    AAnn.ExpansionSearch := 0;
    Exit;
  end;
  if Kind <> 'hnsw' then Invalid(APath + '.profile is unsupported');
  CheckFields(Obj, APath, ['profile', 'construction']);
  Value := RequiredField(Obj, 'construction', APath);
  RequireObject(Value, APath + '.construction');
  Construction := TJSONObject(Value);
  CheckFields(Construction, APath + '.construction',
    ['connectivity', 'expansion_add', 'expansion_search']);
  AAnn.Engine := 'usearch';
  Version := '2.21.0';
  Marker := 'usearch-c-api-2.21.0-f32-cosine-v1';
  AAnn.Version := Version;
  AAnn.Metric := 'cosine';
  AAnn.ScalarType := 'float32';
  AAnn.SerializationCompatibility := Marker;
  AAnn.Connectivity := UnsignedValue(RequiredField(Construction, 'connectivity', APath),
    APath + '.construction.connectivity', 2, 128);
  AAnn.ExpansionAdd := UnsignedValue(RequiredField(Construction, 'expansion_add', APath),
    APath + '.construction.expansion_add', 1, 65536);
  AAnn.ExpansionSearch := UnsignedValue(RequiredField(Construction, 'expansion_search', APath),
    APath + '.construction.expansion_search', 1, 65536);
  if AAnn.ExpansionAdd < AAnn.Connectivity then
    Invalid(APath + '.construction.expansion_add must be at least connectivity');
  AProfile := spHnsw;
end;

function ParseCorpus(ACorpus: TJSONData; const ABase: UTF8String;
  const APath: string): TBuildCorpus;
var
  Obj, Docs, Search: TJSONObject;
  Value: TJSONData;
begin
  RequireObject(ACorpus, APath);
  Obj := TJSONObject(ACorpus);
  CheckFields(Obj, APath, ['name', 'description', 'source_roots', 'documents',
    'search', 'revision', 'embedding_profile_id', 'output_directory',
    'related_docs_base', 'aliases', 'vector_index']);
  Result.Name := StringValue(RequiredField(Obj, 'name', APath), APath + '.name');
  if not IsIdentifier(Result.Name) then Invalid(APath + '.name does not match the index-name rule');
  Result.Description := TOpcOptionalString.None;
  Value := OptionalField(Obj, 'description');
  if Value <> nil then Result.Description := TOpcOptionalString.Some(
    StringValue(Value, APath + '.description', True));
  Result.Revision := StringValue(RequiredField(Obj, 'revision', APath), APath + '.revision');
  Result.EmbeddingProfileID := StringValue(
    RequiredField(Obj, 'embedding_profile_id', APath), APath + '.embedding_profile_id');
  Result.OutputDirectory := ResolvePath(
    StringValue(RequiredField(Obj, 'output_directory', APath), APath + '.output_directory'),
    ABase, UTF8String(APath + '.output_directory'));
  Value := OptionalField(Obj, 'related_docs_base');
  if Value = nil then Result.RelatedDocsBase := 'repository_root'
  else begin
    Result.RelatedDocsBase := StringValue(Value, APath + '.related_docs_base');
    if (Result.RelatedDocsBase <> 'repository_root') and
       (Result.RelatedDocsBase <> 'document_relative') then
      Invalid(APath + '.related_docs_base has an unsupported value');
  end;
  Result.Discovery.SourceRoots := ParseSourceRoots(
    RequiredField(Obj, 'source_roots', APath), ABase, APath + '.source_roots');
  Value := RequiredField(Obj, 'documents', APath);
  RequireObject(Value, APath + '.documents');
  Docs := TJSONObject(Value);
  ParseDocuments(Docs, APath + '.documents', Result.Discovery,
    Result.LinkedDocuments);
  Value := RequiredField(Obj, 'search', APath);
  RequireObject(Value, APath + '.search');
  Search := TJSONObject(Value);
  ParseSearch(Search, APath + '.search', Result.Discovery);
  ParseAliases(OptionalField(Obj, 'aliases'), APath + '.aliases', Result.Aliases);
  ParseVectorIndex(RequiredField(Obj, 'vector_index', APath),
    APath + '.vector_index', Result.SearchProfile, Result.Ann);
  Result.Discovery.OutputDirectories := nil;
end;

function ParseEmbeddingProfile(AProfile: TJSONData; const APath: string;
  const ABaseDirectory: UTF8String): TBuildEmbeddingProfile;
var
  Obj, Special: TJSONObject;
  Value: TJSONData;
  I: SizeInt;
  Fields: array[0..29] of string;
begin
  RequireObject(AProfile, APath);
  Obj := TJSONObject(AProfile);
  Fields[0] := 'id'; Fields[1] := 'model_id'; Fields[2] := 'model_file';
  Fields[3] := 'model_sha256'; Fields[4] := 'tokenizer_id'; Fields[5] := 'tokenizer_file';
  Fields[6] := 'tokenizer_sha256'; Fields[7] := 'tokenizer_family';
  Fields[8] := 'do_basic_tokenize'; Fields[9] := 'clean_text';
  Fields[10] := 'do_lower_case'; Fields[11] := 'strip_accents';
  Fields[12] := 'split_on_punctuation'; Fields[13] := 'tokenize_chinese_chars';
  Fields[14] := 'dimensions'; Fields[15] := 'token_limit';
  Fields[16] := 'maximum_sequence_length'; Fields[17] := 'pooling';
  Fields[18] := 'normalization'; Fields[19] := 'unicode_normalization';
  Fields[20] := 'special_tokens'; Fields[21] := 'truncation';
  Fields[22] := 'heading_body_separator'; Fields[23] := 'document_recipe';
  Fields[24] := 'query_recipe'; Fields[25] := 'passage_window_tokens';
  Fields[26] := 'passage_overlap_tokens'; Fields[27] := 'batch_size';
  Fields[28] := 'unicode_version';
  Fields[29] := 'inference_batch_policy';
  CheckFields(Obj, APath, Fields);
  Result.ID := StringValue(RequiredField(Obj, 'id', APath), APath + '.id');
  if not IsIdentifier(Result.ID) then Invalid(APath + '.id does not match the profile-name rule');
  Result.ModelFile := ResolvePath(StringValue(RequiredField(Obj, 'model_file', APath),
    APath + '.model_file'), ABaseDirectory, UTF8String(APath + '.model_file'));
  Result.TokenizerFile := ResolvePath(StringValue(RequiredField(Obj, 'tokenizer_file', APath),
    APath + '.tokenizer_file'), ABaseDirectory, UTF8String(APath + '.tokenizer_file'));
  Result.Embedding.ProfileID := Result.ID;
  Result.Embedding.ModelID := StringValue(RequiredField(Obj, 'model_id', APath), APath + '.model_id');
  Result.Embedding.ModelSha256 := StringValue(RequiredField(Obj, 'model_sha256', APath), APath + '.model_sha256');
  RequireDigest(Result.Embedding.ModelSha256, APath + '.model_sha256');
  Result.Embedding.TokenizerID := StringValue(RequiredField(Obj, 'tokenizer_id', APath), APath + '.tokenizer_id');
  Result.Embedding.TokenizerSha256 := StringValue(RequiredField(Obj, 'tokenizer_sha256', APath), APath + '.tokenizer_sha256');
  RequireDigest(Result.Embedding.TokenizerSha256, APath + '.tokenizer_sha256');
  Result.Embedding.TokenizerFamily := StringValue(RequiredField(Obj, 'tokenizer_family', APath), APath + '.tokenizer_family');
  if Result.Embedding.TokenizerFamily <> 'wordpiece' then Invalid(APath + '.tokenizer_family is unsupported');
  Result.Embedding.InferenceBatchPolicy := StringValue(
    RequiredField(Obj, 'inference_batch_policy', APath),
    APath + '.inference_batch_policy');
  if Result.Embedding.InferenceBatchPolicy <> 'single_sample' then
    Invalid(APath + '.inference_batch_policy is unsupported');
  Result.Embedding.DoBasicTokenize := BooleanValue(RequiredField(Obj, 'do_basic_tokenize', APath), APath + '.do_basic_tokenize');
  Result.Embedding.CleanText := BooleanValue(RequiredField(Obj, 'clean_text', APath), APath + '.clean_text');
  Result.Embedding.DoLowerCase := BooleanValue(RequiredField(Obj, 'do_lower_case', APath), APath + '.do_lower_case');
  Result.Embedding.StripAccents := BooleanValue(RequiredField(Obj, 'strip_accents', APath), APath + '.strip_accents');
  Result.Embedding.SplitOnPunctuation := BooleanValue(RequiredField(Obj, 'split_on_punctuation', APath), APath + '.split_on_punctuation');
  Result.Embedding.TokenizeChineseChars := BooleanValue(RequiredField(Obj, 'tokenize_chinese_chars', APath), APath + '.tokenize_chinese_chars');
  if not Result.Embedding.DoBasicTokenize or not Result.Embedding.CleanText then
    Invalid(APath + ' requires basic tokenization and clean text');
  Result.Embedding.Dimensions := UnsignedValue(RequiredField(Obj, 'dimensions', APath), APath + '.dimensions', 1, 4096);
  Result.Embedding.TokenLimit := UnsignedValue(RequiredField(Obj, 'token_limit', APath), APath + '.token_limit', 1, 8192);
  Result.Embedding.MaximumSequenceLength := UnsignedValue(RequiredField(Obj, 'maximum_sequence_length', APath), APath + '.maximum_sequence_length', 1, 8192);
  if Result.Embedding.TokenLimit > Result.Embedding.MaximumSequenceLength then
    Invalid(APath + '.token_limit exceeds maximum_sequence_length');
  Result.Embedding.Pooling := StringValue(RequiredField(Obj, 'pooling', APath), APath + '.pooling');
  if Result.Embedding.Pooling <> 'attention_masked_mean' then Invalid(APath + '.pooling is unsupported');
  Result.Embedding.Normalization := StringValue(RequiredField(Obj, 'normalization', APath), APath + '.normalization');
  if Result.Embedding.Normalization <> 'l2' then Invalid(APath + '.normalization is unsupported');
  Result.Embedding.UnicodeNormalization := StringValue(RequiredField(Obj, 'unicode_normalization', APath), APath + '.unicode_normalization');
  if (Result.Embedding.UnicodeNormalization <> 'none') and
     (Result.Embedding.UnicodeNormalization <> 'NFC') and
     (Result.Embedding.UnicodeNormalization <> 'NFKC') then Invalid(APath + '.unicode_normalization is unsupported');
  Result.Embedding.UnicodeVersion := StringValue(RequiredField(Obj, 'unicode_version', APath), APath + '.unicode_version');
  RequireUnicodeVersion(Result.Embedding.UnicodeVersion, APath + '.unicode_version');
  Value := RequiredField(Obj, 'special_tokens', APath);
  RequireObject(Value, APath + '.special_tokens');
  Special := TJSONObject(Value);
  for I := 0 to Special.Count - 1 do
    StringValue(Special.Items[I], APath + '.special_tokens.' + Special.Names[I]);
  Result.Embedding.SpecialTokens := OpcJsonValueCopyOf(Special);
  Result.Embedding.Truncation := StringValue(RequiredField(Obj, 'truncation', APath), APath + '.truncation');
  if (Result.Embedding.Truncation <> 'reject') and
     (Result.Embedding.Truncation <> 'truncate_end') then Invalid(APath + '.truncation is unsupported');
  Result.Embedding.HeadingBodySeparator := StringValue(RequiredField(Obj, 'heading_body_separator', APath), APath + '.heading_body_separator', True);
  Result.Embedding.DocumentRecipe := StringValue(RequiredField(Obj, 'document_recipe', APath), APath + '.document_recipe', True);
  Result.Embedding.QueryRecipe := StringValue(RequiredField(Obj, 'query_recipe', APath), APath + '.query_recipe', True);
  Result.Embedding.PassageWindowTokens := UnsignedValue(RequiredField(Obj, 'passage_window_tokens', APath), APath + '.passage_window_tokens', 1, 8192);
  Result.Embedding.PassageOverlapTokens := UnsignedValue(RequiredField(Obj, 'passage_overlap_tokens', APath), APath + '.passage_overlap_tokens', 0, 8192);
  if Result.Embedding.PassageOverlapTokens >= Result.Embedding.PassageWindowTokens then
    Invalid(APath + '.passage_overlap_tokens must be smaller than passage_window_tokens');
  if Result.Embedding.PassageWindowTokens > Result.Embedding.TokenLimit then
    Invalid(APath + '.passage_window_tokens exceeds token_limit');
  Result.Embedding.BatchSize := UnsignedValue(RequiredField(Obj, 'batch_size', APath), APath + '.batch_size', 1, 64);
end;

function ParseSearchDefaults(AData: TJSONData): TBuildSearchDefaults;
var
  Obj: TJSONObject;
begin
  RequireObject(AData, '$.search_defaults');
  Obj := TJSONObject(AData);
  CheckFields(Obj, '$.search_defaults', ['default_top_n', 'maximum_top_n',
    'rrf_constant', 'candidate_factor', 'minimum_candidates', 'maximum_candidates']);
  Result.DefaultTopN := UnsignedValue(RequiredField(Obj, 'default_top_n', '$.search_defaults'), '$.search_defaults.default_top_n', 5, 5);
  Result.MaximumTopN := UnsignedValue(RequiredField(Obj, 'maximum_top_n', '$.search_defaults'), '$.search_defaults.maximum_top_n', 50, 50);
  Result.RrfConstant := UnsignedValue(RequiredField(Obj, 'rrf_constant', '$.search_defaults'), '$.search_defaults.rrf_constant', 60, 60);
  Result.CandidateFactor := UnsignedValue(RequiredField(Obj, 'candidate_factor', '$.search_defaults'), '$.search_defaults.candidate_factor', 4, 4);
  Result.MinimumCandidates := UnsignedValue(RequiredField(Obj, 'minimum_candidates', '$.search_defaults'), '$.search_defaults.minimum_candidates', 40, 40);
  Result.MaximumCandidates := UnsignedValue(RequiredField(Obj, 'maximum_candidates', '$.search_defaults'), '$.search_defaults.maximum_candidates', 200, 1000000);
  if Result.DefaultTopN > Result.MaximumTopN then Invalid('Default top_n exceeds the maximum');
end;

function ParseLimits(AData: TJSONData): TBuildLimits;
var
  Obj: TJSONObject;
begin
  RequireObject(AData, '$.limits');
  Obj := TJSONObject(AData);
  CheckFields(Obj, '$.limits', ['max_document_bytes', 'max_input_json_bytes',
    'max_query_bytes', 'max_response_json_bytes']);
  Result.MaximumDocumentBytes := UnsignedValue(RequiredField(Obj, 'max_document_bytes', '$.limits'), '$.limits.max_document_bytes', 4194304, 4194304);
  Result.MaximumInputJsonBytes := UnsignedValue(RequiredField(Obj, 'max_input_json_bytes', '$.limits'), '$.limits.max_input_json_bytes', 1048576, 1048576);
  Result.MaximumQueryBytes := UnsignedValue(RequiredField(Obj, 'max_query_bytes', '$.limits'), '$.limits.max_query_bytes', 8192, 8192);
  Result.MaximumResponseJsonBytes := UnsignedValue(RequiredField(Obj, 'max_response_json_bytes', '$.limits'), '$.limits.max_response_json_bytes', 8388608, 8388608);
end;

function ParseBuildConfig(const AText, ABaseDirectory: UTF8String): TBuildConfig;
var
  Parsed: IOpcJsonValue;
  Root: TJSONObject;
  CorpusArray, ProfileArray: TJSONArray;
  Value: TJSONData;
  I, J: SizeInt;
  FoundProfile: Boolean;
  Corpus: TBuildCorpus;
  OutputDirs: TOpcStringArray;
  Base: UTF8String;
begin
  if Length(AText) > OPTIONAL_DOCUMENT_LIMIT then
    Invalid('Build configuration exceeds the 4 MiB input limit');
  RequireValidUtf8(AText, 'Build configuration');
  Parsed := ParseYamlMapping(AText);
  Root := TJSONObject(Parsed.CloneData);
  try
    CheckFields(Root, '$', ['schema_version', 'embedding_profiles', 'corpora',
      'search_defaults', 'limits', 'require_root_document', 'unresolved_references']);
    RequireConstString(Root, 'schema_version', 'opc.build/1', '$');
    Result.SchemaVersion := 'opc.build/1';
    if ABaseDirectory = '' then Base := UTF8String(GetCurrentDir)
    else Base := UTF8String(ExpandFileName(string(ABaseDirectory)));
    Result.ConfigDirectory := Base;
    Result.Raw := Parsed;
    Result.SearchDefaults := ParseSearchDefaults(RequiredField(Root,
      'search_defaults', '$'));
    Result.Limits := ParseLimits(RequiredField(Root, 'limits', '$'));
    Value := OptionalField(Root, 'require_root_document');
    if Value = nil then Result.RequireRootDocument := False
    else Result.RequireRootDocument := BooleanValue(Value, '$.require_root_document');
    Value := OptionalField(Root, 'unresolved_references');
    if Value = nil then Result.UnresolvedReferences := 'warn'
    else begin
      Result.UnresolvedReferences := StringValue(Value, '$.unresolved_references');
      if (Result.UnresolvedReferences <> 'warn') and
         (Result.UnresolvedReferences <> 'error') then
        Invalid('$.unresolved_references has an unsupported value');
    end;
    Value := RequiredField(Root, 'embedding_profiles', '$');
    RequireArray(Value, '$.embedding_profiles');
    ProfileArray := TJSONArray(Value);
    if ProfileArray.Count = 0 then Invalid('$.embedding_profiles must not be empty');
    SetLength(Result.EmbeddingProfiles, ProfileArray.Count);
    for I := 0 to ProfileArray.Count - 1 do begin
      Result.EmbeddingProfiles[I] := ParseEmbeddingProfile(ProfileArray.Items[I],
        '$.embedding_profiles[' + IntToStr(I) + ']', Base);
      for J := 0 to I - 1 do
        if Result.EmbeddingProfiles[J].ID = Result.EmbeddingProfiles[I].ID then
          Invalid('Embedding profile IDs must be unique');
    end;
    Value := RequiredField(Root, 'corpora', '$');
    RequireArray(Value, '$.corpora');
    CorpusArray := TJSONArray(Value);
    if CorpusArray.Count = 0 then Invalid('$.corpora must not be empty');
    SetLength(Result.Corpora, CorpusArray.Count);
    SetLength(OutputDirs, CorpusArray.Count);
    for I := 0 to CorpusArray.Count - 1 do begin
      Corpus := ParseCorpus(CorpusArray.Items[I], Base,
        '$.corpora[' + IntToStr(I) + ']');
      for J := 0 to I - 1 do
        if Result.Corpora[J].Name = Corpus.Name then Invalid('Corpus names must be unique');
      FoundProfile := False;
      for J := 0 to High(Result.EmbeddingProfiles) do
        if Result.EmbeddingProfiles[J].ID = Corpus.EmbeddingProfileID then begin
          FoundProfile := True;
          Break;
        end;
      if not FoundProfile then
        Invalid('Corpus references an unknown embedding profile: ' + string(Corpus.EmbeddingProfileID));
      Result.Corpora[I] := Corpus;
      OutputDirs[I] := Corpus.OutputDirectory;
    end;
    for I := 0 to High(Result.Corpora) do begin
      Result.Corpora[I].Discovery.OutputDirectories := Copy(OutputDirs);
      for J := 0 to High(Result.Corpora[I].Discovery.SourceRoots) do
        if IsPathInside(Result.Corpora[I].Discovery.SourceRoots[J].Path,
          Result.Corpora[I].OutputDirectory) then
          Invalid('A source root cannot be inside its corpus output directory');
    end;
  finally
    Root.Free;
  end;
end;

function LoadBuildConfig(const APath: UTF8String): TBuildConfig;
var
  Stream: TFileStream;
  Bytes: TBytes;
  Base: UTF8String;
begin
  if (APath = '') or (Pos(#0, string(APath)) > 0) then
    Invalid('Build configuration path is empty or contains NUL');
  try
    Stream := TFileStream.Create(string(APath), fmOpenRead or fmShareDenyWrite);
  except
    on E: Exception do Invalid('Cannot open build configuration: ' + E.Message);
  end;
  try
    if Stream.Size > OPTIONAL_DOCUMENT_LIMIT then
      Invalid('Build configuration exceeds the 4 MiB input limit');
    SetLength(Bytes, Stream.Size);
    if Length(Bytes) > 0 then Stream.ReadBuffer(Bytes[0], Length(Bytes));
  finally
    Stream.Free;
  end;
  SetLength(Base, Length(Bytes));
  if Length(Bytes) > 0 then Move(Bytes[0], PAnsiChar(Base)^, Length(Bytes));
  Result := ParseBuildConfig(Base, UTF8String(ExtractFileDir(ExpandFileName(string(APath)))));
end;

end.
