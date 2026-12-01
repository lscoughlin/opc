{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: embedding_profile
notes:
  - the profile identities include immutable model and tokenizer digests
  - the local loader validates files and never downloads missing assets
---
}
unit Opc.Embed.Profile;

{$mode delphi}{$H+}
{$interfaces com}

interface

uses
  Opc.Core.Types;

const
  OPC_MINILM_MODEL_SHA256 =
    'afdb6f1a0e45b715d0bb9b11772f032c399babd23bfc31fed1c170afc848bdb1';
  OPC_MINILM_TOKENIZER_SHA256 =
    '07eced375cec144d27c900241f3e339478dec958f92fddbc551f295c992038a3';

type
  TOpcEmbeddingAssets = class
  private
    FModelPath: UTF8String;
    FVocabularyPath: UTF8String;
    FRuntimePath: UTF8String;
  public
    constructor Create(const AAssetDirectory, AManifestPath,
      ARuntimePath: UTF8String);
    property ModelPath: UTF8String read FModelPath;
    property VocabularyPath: UTF8String read FVocabularyPath;
    property RuntimePath: UTF8String read FRuntimePath;
  end;

function MiniLmEmbeddingProfile: TEmbeddingProfile;
function EmbeddingProfilesEqual(const ALeft, ARight: TEmbeddingProfile): Boolean;

implementation

uses
  Classes, SysUtils, fpjson, Opc.Core.Errors, Opc.Core.Hash,
  Opc.Core.Json;

const
  MODEL_REVISION = 'da5f6eac91a9596269707e15ec694e50e25a0d14';
  MANIFEST_SHA256 =
    '857c488c6179a56f312656d744fdf9ea15b32ce7d544b2b20c09150937366038';
  MODEL_BYTES = 22972370;
  TOKENIZER_BYTES = 231508;
  RUNTIME_BYTES = 27708456;
  MANIFEST_BYTES = 1969;
  MAX_PINNED_FILE_BYTES = 32 * 1024 * 1024;
  RUNTIME_SHA256 =
    'a88607d0b0faa0aa79a3ab37d428abe4f2959b3ed8c0f454707346c05ed4b9c0';

function ReadDigest(const APath: UTF8String; out ASize: QWord): UTF8String;
var
  Stream: TFileStream;
  Data: TBytes;
  Digest: TSha256Bytes;
begin
  Stream := TFileStream.Create(APath, fmOpenRead or fmShareDenyWrite);
  try
    ASize := Stream.Size;
    if ASize > MAX_PINNED_FILE_BYTES then
      raise EOpcServiceError.Create(secResourceLimitExceeded,
        'Embedding file exceeds the size limit');
    if ASize > QWord(High(SizeInt)) then
      raise EOpcServiceError.Create(secResourceLimitExceeded, 'Embedding asset is too large');
    SetLength(Data, SizeInt(ASize));
    if Length(Data) > 0 then Stream.ReadBuffer(Data[0], Length(Data));
  finally
    Stream.Free;
  end;
  Digest := Sha256Bytes(Data);
  Result := DigestToHex(Digest);
end;

procedure RequireAsset(const APath, AExpectedSha: UTF8String;
  AExpectedSize: QWord; const AKind: UTF8String);
var
  ActualSize: QWord;
  ActualSha: UTF8String;
begin
  try
    ActualSha := ReadDigest(APath, ActualSize);
  except
    on E: Exception do
      raise EOpcServiceError.Create(secSemanticUnavailable,
        'Cannot read ' + AKind + ' asset: ' + E.Message);
  end;
  if (ActualSize <> AExpectedSize) or (ActualSha <> AExpectedSha) then
    raise EOpcServiceError.Create(secBundleCorrupt,
      AKind + ' asset does not match its pinned digest and size');
end;

constructor TOpcEmbeddingAssets.Create(const AAssetDirectory, AManifestPath,
  ARuntimePath: UTF8String);
var
  ManifestSha: UTF8String;
  ManifestSize: QWord;
begin
  inherited Create;
  if AAssetDirectory = '' then
    raise EOpcServiceError.Create(secSemanticUnavailable, 'Embedding asset directory is required');
  FModelPath := IncludeTrailingPathDelimiter(AAssetDirectory) + 'model_quantized.onnx';
  FVocabularyPath := IncludeTrailingPathDelimiter(AAssetDirectory) + 'vocab.txt';
  if ARuntimePath = '' then
    FRuntimePath := 'third_party/onnxruntime/lib/libonnxruntime.1.24.4.dylib'
  else FRuntimePath := ARuntimePath;
  RequireAsset(FModelPath, OPC_MINILM_MODEL_SHA256, MODEL_BYTES, 'ONNX model');
  RequireAsset(FVocabularyPath, OPC_MINILM_TOKENIZER_SHA256, TOKENIZER_BYTES,
    'WordPiece vocabulary');
  RequireAsset(FRuntimePath, RUNTIME_SHA256, RUNTIME_BYTES, 'ONNX Runtime');
  if AManifestPath = '' then
    raise EOpcServiceError.Create(secSemanticUnavailable, 'Embedding manifest path is required');
  ManifestSha := ReadDigest(AManifestPath, ManifestSize);
  if (ManifestSize <> MANIFEST_BYTES) or (ManifestSha <> MANIFEST_SHA256) then
    raise EOpcServiceError.Create(secBundleCorrupt,
      'Embedding asset manifest does not match its pinned digest');
end;

function MiniLmEmbeddingProfile: TEmbeddingProfile;
begin
  Result := Default(TEmbeddingProfile);
  Result.ProfileID := 'all-MiniLM-L6-v2';
  Result.ModelID := 'Xenova/all-MiniLM-L6-v2:quantized@' + MODEL_REVISION;
  Result.ModelSha256 := OPC_MINILM_MODEL_SHA256;
  Result.TokenizerID := 'wordpiece-sha256:' + OPC_MINILM_TOKENIZER_SHA256;
  Result.TokenizerSha256 := OPC_MINILM_TOKENIZER_SHA256;
  Result.TokenizerFamily := 'wordpiece';
  Result.InferenceBatchPolicy := 'single_sample';
  Result.Dimensions := 384;
  Result.TokenLimit := 512;
  Result.MaximumSequenceLength := 512;
  Result.Pooling := 'attention_masked_mean';
  Result.Normalization := 'l2';
  Result.UnicodeNormalization := 'NFC';
  Result.UnicodeVersion := '18.0.0';
  Result.SpecialTokens := ParseOpcJson(
    '{"pad":"[PAD]","unk":"[UNK]","cls":"[CLS]","sep":"[SEP]","mask":"[MASK]"}');
  Result.Truncation := 'truncate_end';
  Result.HeadingBodySeparator := #10;
  Result.DocumentRecipe := '{heading}'#10'{body}';
  Result.QueryRecipe := '{query}';
  Result.PassageWindowTokens := 192;
  Result.PassageOverlapTokens := 32;
  Result.BatchSize := 64;
  Result.DoBasicTokenize := True;
  Result.CleanText := True;
  Result.DoLowerCase := True;
  Result.StripAccents := True;
  Result.SplitOnPunctuation := True;
  Result.TokenizeChineseChars := True;
end;

function EmbeddingProfilesEqual(const ALeft, ARight: TEmbeddingProfile): Boolean;
var
  LeftSpecial, RightSpecial: TJSONData;
begin
  LeftSpecial := nil;
  RightSpecial := nil;
  if ALeft.SpecialTokens <> nil then LeftSpecial := ALeft.SpecialTokens.CloneData;
  if ARight.SpecialTokens <> nil then RightSpecial := ARight.SpecialTokens.CloneData;
  try
    Result := (ALeft.ModelID = ARight.ModelID) and
      (ALeft.ModelSha256 = ARight.ModelSha256) and
      (ALeft.TokenizerID = ARight.TokenizerID) and
      (ALeft.TokenizerSha256 = ARight.TokenizerSha256) and
      (ALeft.TokenizerFamily = ARight.TokenizerFamily) and
      (ALeft.InferenceBatchPolicy = ARight.InferenceBatchPolicy) and
      (ALeft.Dimensions = ARight.Dimensions) and
      (ALeft.TokenLimit = ARight.TokenLimit) and
      (ALeft.MaximumSequenceLength = ARight.MaximumSequenceLength) and
      (ALeft.Pooling = ARight.Pooling) and
      (ALeft.Normalization = ARight.Normalization) and
      (ALeft.UnicodeNormalization = ARight.UnicodeNormalization) and
      (ALeft.UnicodeVersion = ARight.UnicodeVersion) and
      (ALeft.Truncation = ARight.Truncation) and
      (ALeft.HeadingBodySeparator = ARight.HeadingBodySeparator) and
      (ALeft.DocumentRecipe = ARight.DocumentRecipe) and
      (ALeft.QueryRecipe = ARight.QueryRecipe) and
      (ALeft.PassageWindowTokens = ARight.PassageWindowTokens) and
      (ALeft.PassageOverlapTokens = ARight.PassageOverlapTokens) and
      (ALeft.BatchSize = ARight.BatchSize) and
      (ALeft.DoBasicTokenize = ARight.DoBasicTokenize) and
      (ALeft.CleanText = ARight.CleanText) and
      (ALeft.DoLowerCase = ARight.DoLowerCase) and
      (ALeft.StripAccents = ARight.StripAccents) and
      (ALeft.SplitOnPunctuation = ARight.SplitOnPunctuation) and
      (ALeft.TokenizeChineseChars = ARight.TokenizeChineseChars) and
      ((LeftSpecial = nil) = (RightSpecial = nil));
    if Result and (LeftSpecial <> nil) then
      Result := CanonicalJsonUtf8(LeftSpecial) = CanonicalJsonUtf8(RightSpecial);
  finally
    LeftSpecial.Free;
    RightSpecial.Free;
  end;
end;

end.
