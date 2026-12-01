{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: real_model_tests
notes:
  - this opt-in suite requires pre-staged model and ONNX Runtime assets
  - it reads a fixed oracle generated from local Python tokenizer and ONNX Runtime
---
}
unit Embed.RealModel.Test;

{$mode delphi}{$H+}
{$interfaces com}

interface

uses
  Classes, SysUtils, fpjson, fpcunit, testregistry, Opc.Core.Types,
  Opc.Embed.Profile, Opc.Embed.ONNX, Opc.Embed.WordPiece;

type
  TRealMiniLmTests = class(TTestCase)
  private
    FAssets: TOpcEmbeddingAssets;
    FEmbedder: TOpcOnnxEmbedder;
    FGolden: TJSONData;
    function JsonArray(AData: TJSONData; const AName: UTF8String): TJSONArray;
    function MakeAssets: TOpcEmbeddingAssets;
    procedure AssertVectorMatches(AActual: TSingleVector; AExpected: TJSONData);
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure GoldenTokensAndVectorsMatch;
    procedure BatchItemsMatchStandaloneVectors;
    procedure CancelledCallDoesNotPoisonNextRun;
    procedure PassageInputIsRejectedWithoutTruncation;
    procedure QueriesUseDeclaredEndTruncation;
    procedure InputBytesAreBounded;
    procedure ProfileDriftIsRejectedBeforeSessionOpen;
    procedure ConstructorFailureKeepsCallerAssetOwnership;
    procedure ConcurrentCallsAreSerialized;
  end;

implementation

uses
  Opc.Core.Cancellation, Opc.Core.Errors, Opc.Core.Hash,
  Opc.Core.Json;

type
  TTrackedAssets = class(TOpcEmbeddingAssets)
    destructor Destroy; override;
  end;

  TEmbedCallThread = class(TThread)
  private
    FEmbedder: TOpcOnnxEmbedder;
    FQuery: UTF8String;
  public
    Vector: TSingleVector;
    ErrorText: UTF8String;
    constructor Create(AEmbedder: TOpcOnnxEmbedder; const AQuery: UTF8String);
    procedure Execute; override;
  end;

var
  TrackedAssetDestructions: Integer;

destructor TTrackedAssets.Destroy;
begin
  Inc(TrackedAssetDestructions);
  inherited Destroy;
end;

procedure CopyAssetFile(const ASource, ADestination: string);
var
  Source, Destination: TFileStream;
begin
  Source := TFileStream.Create(ASource, fmOpenRead or fmShareDenyWrite);
  try
    Destination := TFileStream.Create(ADestination, fmCreate);
    try
      Destination.CopyFrom(Source, 0);
    finally
      Destination.Free;
    end;
  finally
    Source.Free;
  end;
end;

function ReadUtf8File(const APath: UTF8String): UTF8String;
var
  Stream: TFileStream;
begin
  Stream := TFileStream.Create(APath, fmOpenRead or fmShareDenyWrite);
  try
    SetLength(Result, Stream.Size);
    if Length(Result) > 0 then Stream.ReadBuffer(Result[1], Length(Result));
  finally
    Stream.Free;
  end;
end;

constructor TEmbedCallThread.Create(AEmbedder: TOpcOnnxEmbedder;
  const AQuery: UTF8String);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FEmbedder := AEmbedder;
  FQuery := AQuery;
  Start;
end;

procedure TEmbedCallThread.Execute;
begin
  try
    Vector := FEmbedder.EmbedQuery(FQuery, nil);
  except
    on E: Exception do ErrorText := UTF8String(E.ClassName) + ': ' + E.Message;
  end;
end;

function TRealMiniLmTests.MakeAssets: TOpcEmbeddingAssets;
var
  AssetDirectory, RuntimePath: UTF8String;
begin
  AssetDirectory := UTF8String(GetEnvironmentVariable('OPC_MODEL_ASSET_DIR'));
  if AssetDirectory = '' then AssetDirectory := 'assets/models/all-MiniLM-L6-v2';
  RuntimePath := UTF8String(GetEnvironmentVariable('OPC_ONNXRUNTIME_LIBRARY_PATH'));
  Result := TOpcEmbeddingAssets.Create(AssetDirectory,
    'build/dependencies/model-assets.json', RuntimePath);
end;

procedure TRealMiniLmTests.SetUp;
var
  Parsed: IOpcJsonValue;
begin
  inherited SetUp;
  FAssets := MakeAssets;
  try
    FEmbedder := TOpcOnnxEmbedder.Create(FAssets, MiniLmEmbeddingProfile);
    FAssets := nil;
  except
    FreeAndNil(FAssets);
    raise;
  end;
  Parsed := ParseOpcJson(ReadUtf8File('test/model/minilm-golden.json'));
  FGolden := Parsed.CloneData;
end;

procedure TRealMiniLmTests.TearDown;
begin
  FreeAndNil(FGolden);
  FEmbedder.Free;
  FreeAndNil(FAssets);
  inherited TearDown;
end;

function TRealMiniLmTests.JsonArray(AData: TJSONData;
  const AName: UTF8String): TJSONArray;
var
  Value: TJSONData;
begin
  if (AData = nil) or (AData.JSONType <> jtObject) then
    raise EOpcCoreError.Create(cekInvalidJson, 'Golden fixture root must be an object');
  Value := TJSONObject(AData).Find(AName);
  if (Value = nil) or (Value.JSONType <> jtArray) then
    raise EOpcCoreError.Create(cekInvalidJson, 'Golden fixture array is missing');
  Result := TJSONArray(Value);
end;

procedure TRealMiniLmTests.AssertVectorMatches(AActual: TSingleVector;
  AExpected: TJSONData);
var
  I: SizeInt;
begin
  AssertEquals(384, Length(AActual));
  AssertEquals(384, AExpected.Count);
  for I := 0 to 383 do
    AssertEquals(AExpected.Items[I].AsFloat, AActual[I], 0.00002);
end;

procedure TRealMiniLmTests.GoldenTokensAndVectorsMatch;
var
  Tokenizer: TWordPieceTokenizer;
  TokenResult: TOpcWordPieceResult;
  TokenRows, VectorRows: TJSONArray;
  AssetDirectory: UTF8String;
  Queries: TQueryArray;
  Inputs: TEmbeddingInputArray;
  QueryVectors, PassageVectors: TEmbeddingBatch;
  ProfileValue: TEmbeddingProfile;
  I: SizeInt;
begin
  AssertEquals('1.24.4', UTF8String(TJSONObject(FGolden).Get('runtime_version', '')));
  AssertEquals(OPC_MINILM_MODEL_SHA256,
    UTF8String(TJSONObject(FGolden).Get('model_sha256', '')));
  AssertEquals(OPC_MINILM_TOKENIZER_SHA256,
    UTF8String(TJSONObject(FGolden).Get('tokenizer_sha256', '')));
  AssertEquals('single_sample',
    UTF8String(TJSONObject(FGolden).Get('inference_batch_policy', '')));
  ProfileValue := FEmbedder.Profile;
  AssertEquals('single_sample', ProfileValue.InferenceBatchPolicy);
  AssetDirectory := UTF8String(GetEnvironmentVariable('OPC_MODEL_ASSET_DIR'));
  if AssetDirectory = '' then AssetDirectory := 'assets/models/all-MiniLM-L6-v2';
  Tokenizer := TWordPieceTokenizer.Create(
    IncludeTrailingPathDelimiter(AssetDirectory) + 'vocab.txt',
    OPC_MINILM_TOKENIZER_SHA256);
  try
    TokenRows := JsonArray(FGolden, 'token_ids');
    TokenResult := Tokenizer.Tokenize('local search');
    AssertEquals(TokenRows.Items[0].Count - 2, Length(TokenResult.TokenIDs));
    for I := 0 to High(TokenResult.TokenIDs) do
      AssertEquals(TokenRows.Items[0].Items[I + 1].AsInt64, TokenResult.TokenIDs[I]);
    TokenResult := Tokenizer.Tokenize('Installation'#10'Add the package before the first use.');
    AssertEquals(TokenRows.Items[1].Count - 2, Length(TokenResult.TokenIDs));
    for I := 0 to High(TokenResult.TokenIDs) do
      AssertEquals(TokenRows.Items[1].Items[I + 1].AsInt64, TokenResult.TokenIDs[I]);
  finally
    Tokenizer.Free;
  end;
  VectorRows := JsonArray(FGolden, 'vectors');
  SetLength(Queries, 1);
  Queries[0] := 'local search';
  QueryVectors := FEmbedder.EmbedQueries(Queries, nil);
  AssertVectorMatches(QueryVectors[0], VectorRows.Items[0]);
  SetLength(Inputs, 1);
  Inputs[0].Heading := 'Installation';
  Inputs[0].Text := 'Add the package before the first use.';
  PassageVectors := FEmbedder.EmbedPassages(Inputs, nil);
  AssertVectorMatches(PassageVectors[0], VectorRows.Items[1]);
end;

procedure TRealMiniLmTests.BatchItemsMatchStandaloneVectors;
var
  Queries: TQueryArray;
  Batch: TEmbeddingBatch;
  Single: TSingleVector;
  I: SizeInt;
begin
  SetLength(Queries, 2);
  Queries[0] := 'local search';
  Queries[1] := StringOfChar('x', 180) + ' package';
  Batch := FEmbedder.EmbedQueries(Queries, nil);
  Single := FEmbedder.EmbedQuery(Queries[0], nil);
  AssertEquals(384, Length(Batch[0]));
  AssertEquals(384, Length(Single));
  for I := 0 to High(Single) do AssertEquals(Single[I], Batch[0][I], 0.000001);
end;

procedure TRealMiniLmTests.CancelledCallDoesNotPoisonNextRun;
var
  Source: IOpcCancellationSource;
  Token: IOpcCancellationToken;
  Cancelled: Boolean;
  Vector: TSingleVector;
begin
  CreateCancellationSource(Source, Token);
  Source.Cancel;
  Cancelled := False;
  try
    FEmbedder.EmbedQuery('local search', Token);
  except
    on E: EOpcCancelled do Cancelled := True;
  end;
  AssertTrue(Cancelled);
  Vector := FEmbedder.EmbedQuery('local search', nil);
  AssertEquals(384, Length(Vector));
end;

procedure TRealMiniLmTests.PassageInputIsRejectedWithoutTruncation;
var
  Inputs: TEmbeddingInputArray;
  Failed: Boolean;
begin
  SetLength(Inputs, 1);
  Inputs[0].Text := '';
  while Length(Inputs[0].Text) < 1100 do Inputs[0].Text := Inputs[0].Text + 'x ';
  Failed := False;
  try
    FEmbedder.EmbedPassages(Inputs, nil);
  except
    on E: EOpcServiceError do Failed := E.Code = secResourceLimitExceeded;
  end;
  AssertTrue('long input must fail instead of truncating', Failed);
end;

procedure TRealMiniLmTests.QueriesUseDeclaredEndTruncation;
var
  Queries: TQueryArray;
  Batch: TEmbeddingBatch;
begin
  SetLength(Queries, 1);
  Queries[0] := '';
  while Length(Queries[0]) < 1100 do Queries[0] := Queries[0] + 'x ';
  Batch := FEmbedder.EmbedQueries(Queries, nil);
  AssertEquals(1, Length(Batch));
  AssertEquals(384, Length(Batch[0]));
end;

procedure TRealMiniLmTests.InputBytesAreBounded;
var
  Queries: TQueryArray;
  Failed: Boolean;
begin
  SetLength(Queries, 1);
  Queries[0] := StringOfChar('x', 4 * 1024 * 1024 + 1);
  Failed := False;
  try
    FEmbedder.EmbedQueries(Queries, nil);
  except
    on E: EOpcServiceError do Failed := E.Code = secResourceLimitExceeded;
  end;
  AssertTrue('oversized embedding call must fail before tokenization', Failed);
end;

procedure TRealMiniLmTests.ProfileDriftIsRejectedBeforeSessionOpen;
var
  Assets: TOpcEmbeddingAssets;
  Embedder: TOpcOnnxEmbedder;
  ProfileValue: TEmbeddingProfile;
  Failed: Boolean;
begin
  Assets := MakeAssets;
  ProfileValue := MiniLmEmbeddingProfile;
  ProfileValue.TokenLimit := 511;
  Failed := False;
  Embedder := nil;
  try
    Embedder := TOpcOnnxEmbedder.Create(Assets, ProfileValue);
  except
    on E: EOpcServiceError do Failed := E.Code = secBundleCorrupt;
  end;
  if Embedder <> nil then begin
    Embedder.Free;
    Assets := nil;
  end;
  FreeAndNil(Assets);
  AssertTrue('profile drift must fail before native session creation', Failed);
end;

procedure TRealMiniLmTests.ConcurrentCallsAreSerialized;
var
  First, Second: TEmbedCallThread;
begin
  First := TEmbedCallThread.Create(FEmbedder, 'local search');
  Second := TEmbedCallThread.Create(FEmbedder, 'package installation');
  try
    First.WaitFor;
    Second.WaitFor;
    AssertEquals('', First.ErrorText);
    AssertEquals('', Second.ErrorText);
    AssertEquals(384, Length(First.Vector));
    AssertEquals(384, Length(Second.Vector));
  finally
    First.Free;
    Second.Free;
  end;
end;

procedure TRealMiniLmTests.ConstructorFailureKeepsCallerAssetOwnership;
var
  Original: TOpcEmbeddingAssets;
  Assets: TTrackedAssets;
  Embedder: TOpcOnnxEmbedder;
  TempDirectory: string;
  Failed: Boolean;
begin
  Original := MakeAssets;
  Assets := nil;
  Embedder := nil;
  TempDirectory := GetTempFileName(GetTempDir(False), 'opc-assets-');
  DeleteFile(TempDirectory);
  ForceDirectories(TempDirectory);
  TrackedAssetDestructions := 0;
  try
    CopyAssetFile(Original.ModelPath, TempDirectory + '/model_quantized.onnx');
    CopyAssetFile(Original.VocabularyPath, TempDirectory + '/vocab.txt');
    Assets := TTrackedAssets.Create(TempDirectory,
      'build/dependencies/model-assets.json', Original.RuntimePath);
    AssertTrue('test removes only the temporary vocabulary',
      DeleteFile(TempDirectory + '/vocab.txt'));
    Failed := False;
    try
      Embedder := TOpcOnnxEmbedder.Create(Assets, MiniLmEmbeddingProfile);
      Assets := nil;
    except
      on Exception do Failed := True;
    end;
    AssertTrue('tokenizer initialization must fail', Failed);
    AssertEquals('failed construction leaves assets with caller',
      0, TrackedAssetDestructions);
  finally
    Embedder.Free;
    if TrackedAssetDestructions = 0 then Assets.Free;
    Original.Free;
    DeleteFile(TempDirectory + '/vocab.txt');
    DeleteFile(TempDirectory + '/model_quantized.onnx');
    RemoveDir(TempDirectory);
  end;
  AssertEquals('caller releases assets once', 1, TrackedAssetDestructions);
end;

initialization
  RegisterTest(TRealMiniLmTests);

end.
